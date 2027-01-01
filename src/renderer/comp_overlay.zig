//! Overlay layers as child visuals of a pane's composition visual (T2467,
//! T2360 step 3).
//!
//! A pane presenting through `gl_comp_present` owns a DirectComposition
//! device whose root visual carries the pane's swap chain. The scrollbar, dim
//! wash, bell border and banner were each a `WS_EX_LAYERED` popup that had to
//! be moved by hand whenever the pane moved. A child visual of that root is
//! pane-local instead: it rides the pane window for free, and DWM composes it
//! over the swap chain in the same frame.
//!
//! Two threads meet here. The renderer thread builds and tears down the
//! presenter; the window thread owns the overlays. They meet through a
//! `Slot` on the apprt surface: the renderer `publish`es AddRef'd pointers to
//! the device, the D3D11 immediate context and the root visual, and
//! `retract`s them before the presenter goes, bumping a generation each time.
//! A `Layer` on the window thread borrows its own references and rebuilds
//! itself whenever the generation moves, so it never touches a tree that was
//! torn down under it. DirectComposition objects are free-threaded; the D3D11
//! immediate context is not, which is why the presenter turns on
//! `ID3D10Multithread` protection before it publishes the context.
//!
//! Vtable slots are from the 10.0.26100 SDK's dcomp.h / d3d11.h, with MSVC's
//! reversed overload order (the `IDCompositionAnimation*` overload sits before
//! the `float` one; mingw's dcomp.h spells that order out for non-MSVC).
const std = @import("std");
const builtin = @import("builtin");

const log = std.log.scoped(.comp_overlay);
const comp_zstack = @import("comp_zstack.zig");
const comp_hold = @import("comp_hold.zig");
pub const Rank = comp_zstack.Rank;

const GUID = std.os.windows.GUID;
/// A Win32 HRESULT is a 32-bit LONG. `std.os.windows.HRESULT` is `c_long`,
/// which is 64 bits on Linux, so the hex `@bitCast`s below (and in the tests
/// the Linux none lane compiles, T3331) only hold with the width spelled out.
const HRESULT = i32;
const HWND = std.os.windows.HWND;
pub const Obj = *anyopaque;

/// Posted to the pane window by the renderer thread after a publish or a
/// retract, so the window thread re-syncs its overlays onto (or off) the new
/// tree. WM_APP + 44; the WM_APP + n registry is spread across the win32
/// modules (App.zig, FrameClock.zig, Window.zig, ...).
pub const WM_APP_COMP_OVERLAY: u32 = 0x8000 + 44;

/// What a presenter shares with the pane's window thread.
pub const Shared = struct {
    dcomp: Obj, // IDCompositionDevice
    context: Obj, // ID3D11DeviceContext, multithread-protected
    root: Obj, // IDCompositionVisual carrying the swap chain
};

/// AddRef/Release, injectable so the slot's bookkeeping is unit-testable
/// without COM.
pub const RefOps = struct {
    add: *const fn (Obj) void,
    release: *const fn (Obj) void,
    /// IDCompositionDevice::Commit (T2606): DComp destroys a released visual
    /// only at the device's next commit.
    commit: *const fn (Obj) void,

    pub const com: RefOps = .{ .add = comAddRef, .release = comRelease, .commit = comCommit };
};

/// The meeting point between a pane's renderer thread and its window thread.
/// The slot owns one reference to each published pointer.
pub const Slot = struct {
    mutex: std.Thread.Mutex = .{},
    shared: ?Shared = null,
    /// Moves on every publish and retract. A layer built on generation g is
    /// stale as soon as this reads anything else.
    generation: u64 = 0,
    /// Window thread only (T2771): which overlay layers hang off the
    /// published root, in their sibling order, so each attaches at its rank.
    z: comp_zstack.ZStack = .{},

    /// Renderer thread: hand over a presenter's tree. Takes its own refs.
    pub fn publish(self: *Slot, s: Shared, ops: RefOps) void {
        ops.add(s.dcomp);
        ops.add(s.context);
        ops.add(s.root);
        self.mutex.lock();
        const old = self.shared;
        self.shared = s;
        self.generation +%= 1;
        self.mutex.unlock();
        if (old) |o| releaseShared(o, ops);
    }

    /// Renderer thread: the presenter is going. Drops the slot's refs; a
    /// layer still holding its own keeps the old objects alive until it next
    /// syncs and lets go. Returns whether anything was published.
    pub fn retract(self: *Slot, ops: RefOps) bool {
        self.mutex.lock();
        const old = self.shared;
        self.shared = null;
        if (old != null) self.generation +%= 1;
        self.mutex.unlock();
        if (old) |o| releaseShared(o, ops);
        return old != null;
    }

    /// Window thread (T2562): retract only if the published tree is the one
    /// rooted at `root`. In pane-tree mode the window publishes its own tree
    /// for the pane's visual; when it lets that visual go it must not take
    /// down a tree the renderer has published since (a fallback presenter).
    pub fn retractRoot(self: *Slot, root: Obj, ops: RefOps) bool {
        self.mutex.lock();
        const old = self.shared;
        const mine = if (old) |o| o.root == root else false;
        if (mine) {
            self.shared = null;
            self.generation +%= 1;
        }
        self.mutex.unlock();
        if (mine) releaseShared(old.?, ops);
        return mine;
    }

    pub const Borrow = struct { generation: u64, shared: ?Shared };

    /// Window thread: the current generation, and - when it differs from
    /// `have` and something is published - the tree with a reference taken
    /// on each pointer for the caller (taken under the lock, so a racing
    /// retract cannot free them first). Same generation: `shared` is null
    /// and nothing was taken.
    pub fn borrow(self: *Slot, have: u64, ops: RefOps) Borrow {
        self.mutex.lock();
        defer self.mutex.unlock();
        if (self.generation == have) return .{ .generation = have, .shared = null };
        const s = self.shared orelse return .{ .generation = self.generation, .shared = null };
        ops.add(s.dcomp);
        ops.add(s.context);
        ops.add(s.root);
        return .{ .generation = self.generation, .shared = s };
    }
};

/// T2606: the root visual carries the pane's swap chain, and whoever lets go
/// of it last - the presenter, the slot or an overlay layer - may be dropping
/// its final reference. DComp frees a released visual only at the device's
/// next Commit, so the commit comes AFTER the root's release and before the
/// device's: committing first (as every caller did) left the root and the
/// swap-chain buffers under it - ~3 MB a window-sized pane - pending on a
/// device nobody committed again, once for every closed window whose overlay
/// layer outlived its presenter.
fn releaseShared(s: Shared, ops: RefOps) void {
    ops.release(s.root);
    ops.commit(s.dcomp);
    ops.release(s.context);
    ops.release(s.dcomp);
}

// --- COM plumbing -----------------------------------------------------------

fn guid(comptime s: []const u8) GUID {
    return GUID.parse("{" ++ s ++ "}");
}

pub const IID_ID3D10Multithread = guid("9b7e4e00-342c-4106-a19f-4f2704f689f0");
const IID_ID3D11Texture2D = guid("6f15aaf2-d208-4e89-9ab4-489535d34f9c");

const DXGI_FORMAT_B8G8R8A8_UNORM: u32 = 87;
const DXGI_ALPHA_MODE_PREMULTIPLIED: u32 = 1;

// IDCompositionDevice (IUnknown 0-2).
const slot_dcomp_commit = 3;
const slot_dcomp_create_visual = 7;
const slot_dcomp_create_surface = 8;
const slot_dcomp_create_effect_group = 23;
const slot_dcomp_create_rectangle_clip = 24;
const slot_dcomp_create_animation = 25;
// IDCompositionRectangleClip (T2798): SetLeft(animation) 3, SetLeft(float) 4,
// SetTop 5/6, SetRight 7/8, SetBottom 9/10 - the same overload order.
const slot_clip_set_left_float = 4;
const slot_clip_set_top_float = 6;
const slot_clip_set_right_float = 8;
const slot_clip_set_bottom_float = 10;
const slot_clip_set_bottom_anim = 9;
// T2801: then the eight corner radii in the same pairs - TopLeftX 11/12,
// TopLeftY 13/14, TopRightX 15/16, TopRightY 17/18, BottomLeftX 19/20,
// BottomLeftY 21/22, BottomRightX 23/24, BottomRightY 25/26.
const slot_clip_first_radius_float = 12;
// IDCompositionAnimation (dcompanimation.h): Reset 3, SetAbsoluteBeginTime 4,
// AddCubic 5, AddSinusoidal 6, AddRepeat 7, End 8.
const slot_anim_set_absolute_begin_time = 4;
const slot_anim_add_cubic = 5;
const slot_anim_add_repeat = 7;
const slot_anim_end = 8;
// IDCompositionVisual. SetOffsetX(animation) 3, SetOffsetX(float) 4,
// SetOffsetY(animation) 5, SetOffsetY(float) 6 - the same overload order as
// SetTransform(transform) 7, SetTransform(matrix) 8.
const slot_visual_set_offset_x_anim = 3;
const slot_visual_set_offset_x_float = 4;
// SetBorderMode 12 (T2801): SOFT antialiases the edges of a visual's clip.
const slot_visual_set_border_mode = 12;
const DCOMPOSITION_BORDER_MODE_SOFT: u32 = 0;
const slot_visual_set_offset_y_anim = 5;
const slot_visual_set_offset_y_float = 6;
const slot_visual_set_transform_matrix = 8;
const slot_visual_set_effect = 10;
const slot_visual_set_bitmap_interpolation_mode = 11;
// SetClip(IDCompositionClip*) 13, SetClip(D2D_RECT_F) 14 (T2798).
const slot_visual_set_clip_obj = 13;
const slot_visual_set_content = 15;
const slot_visual_add_visual = 16;
const slot_visual_remove_visual = 17;
// IDCompositionEffectGroup: SetOpacity(animation) 3, SetOpacity(float) 4.
const slot_effect_set_opacity_anim = 3;
const slot_effect_set_opacity_float = 4;
// IDCompositionSurface.
const slot_surface_begin_draw = 3;
const slot_surface_end_draw = 4;
// ID3D11DeviceContext (ID3D11DeviceChild 3-6, CopyResource 47).
const slot_d3d11_context_update_subresource = 48;
// ID3D10Multithread: Enter 3, Leave 4, SetMultithreadProtected 5.
pub const slot_multithread_set_protected = 5;

pub const D3D11_BOX = extern struct {
    left: u32,
    top: u32,
    front: u32,
    right: u32,
    bottom: u32,
    back: u32,
};

const POINT = extern struct { x: i32, y: i32 };

/// D2D_MATRIX_3X2_F, row-major: (m11 m12; m21 m22; dx dy).
pub const Matrix3x2 = extern struct {
    m11: f32 = 1,
    m12: f32 = 0,
    m21: f32 = 0,
    m22: f32 = 1,
    dx: f32 = 0,
    dy: f32 = 0,

    pub fn scale(sx: f32, sy: f32) Matrix3x2 {
        return .{ .m11 = sx, .m22 = sy };
    }
};

/// DCOMPOSITION_BITMAP_INTERPOLATION_MODE_NEAREST_NEIGHBOR.
const DCOMPOSITION_BITMAP_INTERPOLATION_MODE_NEAREST_NEIGHBOR: u32 = 0;

/// How far a stretched solid layer reaches, in pane pixels (`Layer.cover`):
/// past any pane a window can hold, so the pane window's own bounds are what
/// clip it and no move or resize ever has to touch it.
pub const cover_extent: f32 = 16384;

/// The `cover` stretch, its top-left `lift` px above the origin (T2618). Row
/// vectors (D2D): the scale runs first and the translation after, so the 1x1
/// pixel spans [-lift, cover_extent - lift) in pane pixels.
pub fn coverMatrix(lift: i32) Matrix3x2 {
    var m = Matrix3x2.scale(cover_extent, cover_extent);
    m.dy = -@as(f32, @floatFromInt(lift));
    return m;
}

test "coverMatrix: the stretch reaches lift px above the origin and still covers any pane (T2618)" {
    const m = coverMatrix(48);
    // The pixel's corners, (0,0) and (1,1), through p * M.
    try std.testing.expectEqual(@as(f32, -48), 0 * m.m22 + m.dy);
    try std.testing.expectEqual(cover_extent - 48, 1 * m.m22 + m.dy);
    try std.testing.expectEqual(@as(f32, 0), m.dx);
    try std.testing.expectEqual(@as(f32, 0), coverMatrix(0).dy);
}

pub fn slot(comptime F: type, obj: Obj, index: usize) F {
    const vtbl: *const [*]const *const anyopaque = @ptrCast(@alignCast(obj));
    return @ptrCast(vtbl.*[index]);
}

fn comAddRef(obj: Obj) void {
    _ = slot(*const fn (Obj) callconv(.winapi) u32, obj, 1)(obj);
}

fn comRelease(obj: Obj) void {
    _ = slot(*const fn (Obj) callconv(.winapi) u32, obj, 2)(obj);
}

/// Every commit here goes through this one: on a window's device that holds
/// its commits (T4675) it waits for the hold's own.
fn comCommit(dcomp: Obj) void {
    if (comp_hold.holds.deferred(dcomp)) return;
    _ = slot(*const fn (Obj) callconv(.winapi) HRESULT, dcomp, slot_dcomp_commit)(dcomp);
}

fn ok(hr: HRESULT) bool {
    return hr >= 0;
}

extern "user32" fn PostMessageW(?HWND, u32, usize, isize) callconv(.winapi) i32;

/// Renderer thread: tell the pane window its overlay tree changed.
pub fn notify(hwnd: HWND) void {
    if (comptime builtin.os.tag != .windows) return;
    _ = PostMessageW(hwnd, WM_APP_COMP_OVERLAY, 0, 0);
}

/// The box that places a w x h upload at a surface's BeginDraw offset.
pub fn uploadBox(x: i32, y: i32, w: u32, h: u32) D3D11_BOX {
    const l: u32 = @intCast(@max(x, 0));
    const t: u32 = @intCast(@max(y, 0));
    return .{ .left = l, .top = t, .front = 0, .right = l + w, .bottom = t + h, .back = 1 };
}

/// One `IDCompositionAnimation::AddCubic` segment (T2469): from `begin_s`
/// on, the value is c0 + c1*s + c2*s^2 + c3*s^3, with `s` the seconds since
/// `begin_s`. DirectComposition has no easing curves, only these polynomials,
/// so an ease is handed to it as a run of them (`fitCurve`).
pub const Cubic = struct {
    begin_s: f64,
    c0: f64,
    c1: f64,
    c2: f64,
    c3: f64,

    pub fn at(self: Cubic, t_s: f64) f64 {
        const s = t_s - self.begin_s;
        return self.c0 + s * (self.c1 + s * (self.c2 + s * self.c3));
    }
};

/// How many cubics an ease is cut into: enough that the fitted curve is
/// within a quarter of one 8-bit opacity step of the exact one.
pub const ease_segments = 8;

/// Fit a 0..1 easing curve `curve(t)` (t a 0..1 time fraction) over
/// `duration_s` as `out.len` C1-continuous Hermite cubics, each matching the
/// curve's value and slope at both of its ends.
pub fn fitCurve(curve: *const fn (f64) f64, duration_s: f64, out: []Cubic) void {
    const n: f64 = @floatFromInt(out.len);
    const h = duration_s / n;
    for (out, 0..) |*c, i| {
        const t0 = @as(f64, @floatFromInt(i)) / n;
        const t1 = @as(f64, @floatFromInt(i + 1)) / n;
        const p0 = curve(t0);
        const p1 = curve(t1);
        // Slopes per second: the curve's per-fraction slope over the duration.
        const m0 = slope(curve, t0) / duration_s;
        const m1 = slope(curve, t1) / duration_s;
        c.* = .{
            .begin_s = h * @as(f64, @floatFromInt(i)),
            .c0 = p0,
            .c1 = m0,
            .c2 = (3 * (p1 - p0) / h - 2 * m0 - m1) / h,
            .c3 = (2 * (p0 - p1) / h + m0 + m1) / (h * h),
        };
    }
}

/// How many cubics a follower is cut into (`fitFollower`): over the longest
/// glide on a screen (about 8 time constants) each piece spans half of one,
/// close enough that the fitted path is within half a pixel of the exact one.
pub const follower_segments = 16;

/// Fit the stack glide's follower (T2572; Mac a81db68f9, `pane_stack_slide`)
/// for a value `dist_px` away from its target: every moment it closes
/// `1 - exp(-dt / tau_s)` of what is left, and snaps once it is within
/// `snap_px`. Its whole path is known up front, so it is handed to the
/// compositor as `out.len` C1 Hermite cubics in 0..1 units of the way, the
/// last one landing exactly on 1 at the snap. Returns the snap time in
/// seconds; 0 (and `out` untouched) for a distance already within the snap.
pub fn fitFollower(dist_px: f64, tau_s: f64, snap_px: f64, out: []Cubic) f64 {
    const d = @abs(dist_px);
    if (d <= snap_px or tau_s <= 0) return 0;
    const span = tau_s * @log(d / snap_px);
    // Scaled so the snap's last half pixel is spread over the way instead
    // of jumping at the end.
    const scale = 1 / (1 - snap_px / d);
    const n: f64 = @floatFromInt(out.len);
    const h = span / n;
    for (out, 0..) |*c, i| {
        const t0 = h * @as(f64, @floatFromInt(i));
        const t1 = h * @as(f64, @floatFromInt(i + 1));
        const p0 = scale * (1 - @exp(-t0 / tau_s));
        const p1 = if (i + 1 == out.len) 1 else scale * (1 - @exp(-t1 / tau_s));
        const m0 = scale * @exp(-t0 / tau_s) / tau_s;
        const m1 = scale * @exp(-t1 / tau_s) / tau_s;
        c.* = .{
            .begin_s = t0,
            .c0 = p0,
            .c1 = m0,
            .c2 = (3 * (p1 - p0) / h - 2 * m0 - m1) / h,
            .c3 = (2 * (p0 - p1) / h + m0 + m1) / (h * h),
        };
    }
    return span;
}

/// Where a follower `fitFollower` declared is, `t_s` after it began, in 0..1
/// units of the way: the exact curve the cubics stand in for, for a glide
/// re-declared mid-way from the value it has reached (T2572).
pub fn followerAt(dist_px: f64, tau_s: f64, snap_px: f64, t_s: f64) f64 {
    const d = @abs(dist_px);
    if (d <= snap_px or tau_s <= 0) return 1;
    const span = tau_s * @log(d / snap_px);
    if (t_s >= span) return 1;
    if (t_s <= 0) return 0;
    return (1 - @exp(-t_s / tau_s)) / (1 - snap_px / d);
}

/// When the follower `followerAt` describes first reaches `f` of the way
/// (T2778): its inverse, so a value that stops part-way along the same path -
/// a fade that has run out before the card lands - is held from that moment.
/// 0 for `f` at or before the start, the snap time for `f` at or past 1.
pub fn followerTimeOf(dist_px: f64, tau_s: f64, snap_px: f64, f: f64) f64 {
    const d = @abs(dist_px);
    if (d <= snap_px or tau_s <= 0 or f <= 0) return 0;
    const span = tau_s * @log(d / snap_px);
    if (f >= 1) return span;
    return @min(span, -tau_s * @log(1 - f * (1 - snap_px / d)));
}

test "followerTimeOf: the inverse of followerAt (T2778)" {
    const tau = 0.045;
    for ([_]f64{ 0.05, 0.25, 0.5, 0.9, 0.999 }) |f| {
        const t = followerTimeOf(300, tau, 0.5, f);
        try std.testing.expectApproxEqAbs(f, followerAt(300, tau, 0.5, t), 1e-9);
    }
    try std.testing.expectEqual(@as(f64, 0), followerTimeOf(300, tau, 0.5, 0));
    try std.testing.expectEqual(tau * @log(300.0 / 0.5), followerTimeOf(300, tau, 0.5, 1));
    // Nothing to travel: no time.
    try std.testing.expectEqual(@as(f64, 0), followerTimeOf(0.2, tau, 0.5, 0.5));
}

/// The part of `curve` from `from_s` on, re-based so it starts at 0 (T2763):
/// what is left of a motion that began `from_s` seconds before it could be
/// declared. The segment `from_s` falls in is re-expanded about that point
/// (an exact Taylor shift of its cubic), the ones after it move earlier by
/// `from_s`, and the ones before it are dropped. Returns the used prefix of
/// `out` (at least as long as `curve`); empty when nothing is left.
pub fn tailOf(curve: []const Cubic, from_s: f64, out: []Cubic) []Cubic {
    if (curve.len == 0) return out[0..0];
    const t = @max(from_s, 0);
    var first: usize = 0;
    for (curve, 0..) |c, i| {
        if (c.begin_s <= t) first = i;
    }
    const n = curve.len - first;
    for (curve[first..], 0..) |c, i| {
        if (i == 0) {
            const s = t - c.begin_s;
            out[0] = .{
                .begin_s = 0,
                .c0 = c.at(t),
                .c1 = c.c1 + s * (2 * c.c2 + 3 * c.c3 * s),
                .c2 = c.c2 + 3 * c.c3 * s,
                .c3 = c.c3,
            };
        } else {
            out[i] = c;
            out[i].begin_s = c.begin_s - t;
        }
    }
    return out[0..n];
}

/// A curve's slope at `t`, one-sided at the ends so it never samples
/// outside 0..1 (where an ease is clamped flat).
fn slope(curve: *const fn (f64) f64, t: f64) f64 {
    const d = 1e-5;
    const lo = @max(t - d, 0);
    const hi = @min(t + d, 1);
    return (curve(hi) - curve(lo)) / (hi - lo);
}

/// One overlay as a child visual of a pane's root visual. Window thread only.
/// The visual is pane-local at (0,0); its pixels are premultiplied BGRA rows,
/// the same ones the popup path hands UpdateLayeredWindow.
pub const Layer = struct {
    /// The slot generation this layer is built on; 0 = not built.
    generation: u64 = 0,
    dev: ?Shared = null,
    visual: ?Obj = null,
    effect: ?Obj = null,
    surface: ?Obj = null,
    width: u32 = 0,
    height: u32 = 0,
    attached: bool = false,
    opacity: u8 = 255,
    /// The visual's offset in the pane (`setOffset`); a new visual is at 0,0.
    offset_x: i32 = 0,
    offset_y: i32 = 0,
    /// The transform's vertical shift (`setShiftY`); a new visual has none.
    shift_y: i32 = 0,
    /// How far above the visual's origin a `cover` stretch starts
    /// (`setCoverLift`, T2618).
    cover_lift: i32 = 0,
    /// The visual this layer is a child of (`attachUnder`, T2798), with a
    /// reference of its own; null when it hangs off the root (or nowhere).
    parent_visual: ?Obj = null,
    /// The rectangle clip `animateClipBottom` made (T2798).
    clip: ?Obj = null,
    /// Where `setVisible(true)` puts this layer among the root's children
    /// (T2771); the owner sets it once, in its field default.
    rank: Rank = .back,
    /// The slot's sibling record, while this layer is attached to the root
    /// through it (`attach`); null otherwise.
    zstack: ?*comp_zstack.ZStack = null,
    /// The slot whose tree this layer is built on (`sync`).
    slot_ref: ?*Slot = null,

    /// Bring the layer onto the slot's current tree. False: nothing is
    /// published (the pane presents with SwapBuffers), so the caller uses its
    /// popup. A generation change drops everything built on the old tree, so
    /// the caller must re-upload its pixels (`hasPixels` reads false).
    pub fn sync(self: *Layer, s: *Slot) bool {
        if (comptime builtin.os.tag != .windows) return false;
        const b = s.borrow(self.generation, RefOps.com);
        if (b.generation == self.generation) return self.dev != null;
        self.drop();
        self.generation = b.generation;
        self.slot_ref = s;
        const shared = b.shared orelse return false;
        self.dev = shared;
        self.build() catch {
            log.warn("overlay visual build failed; this overlay stays a popup", .{});
            self.drop();
            self.generation = b.generation;
            return false;
        };
        return true;
    }

    pub fn active(self: *const Layer) bool {
        return self.dev != null;
    }

    pub fn hasPixels(self: *const Layer) bool {
        return self.surface != null;
    }

    fn build(self: *Layer) error{ComFailed}!void {
        const d = self.dev.?;
        var v: ?Obj = null;
        if (!ok(slot(*const fn (Obj, *?Obj) callconv(.winapi) HRESULT, d.dcomp, slot_dcomp_create_visual)(d.dcomp, &v))) return error.ComFailed;
        self.visual = v orelse return error.ComFailed;
        var e: ?Obj = null;
        if (!ok(slot(*const fn (Obj, *?Obj) callconv(.winapi) HRESULT, d.dcomp, slot_dcomp_create_effect_group)(d.dcomp, &e))) return error.ComFailed;
        self.effect = e orelse return error.ComFailed;
        if (!ok(slot(*const fn (Obj, ?Obj) callconv(.winapi) HRESULT, self.visual.?, slot_visual_set_effect)(self.visual.?, self.effect))) return error.ComFailed;
        self.applyOpacity();
    }

    /// Replace the pixels. `px` is `w * h` premultiplied BGRA, row-major.
    pub fn setPixels(self: *Layer, px: []const u32, w: u32, h: u32) bool {
        const d = self.dev orelse return false;
        const vis = self.visual orelse return false;
        if (w == 0 or h == 0 or px.len < @as(usize, w) * h) return false;
        if (self.surface == null or w != self.width or h != self.height) {
            if (self.surface) |old| comRelease(old);
            self.surface = null;
            var sf: ?Obj = null;
            if (!ok(slot(*const fn (Obj, u32, u32, u32, u32, *?Obj) callconv(.winapi) HRESULT, d.dcomp, slot_dcomp_create_surface)(d.dcomp, w, h, DXGI_FORMAT_B8G8R8A8_UNORM, DXGI_ALPHA_MODE_PREMULTIPLIED, &sf))) return false;
            self.surface = sf orelse return false;
            self.width = w;
            self.height = h;
            if (!ok(slot(*const fn (Obj, ?Obj) callconv(.winapi) HRESULT, vis, slot_visual_set_content)(vis, self.surface))) return false;
        }
        const sf = self.surface.?;
        var tex: ?Obj = null;
        var at: POINT = .{ .x = 0, .y = 0 };
        if (!ok(slot(*const fn (Obj, ?*const anyopaque, *const GUID, *?Obj, *POINT) callconv(.winapi) HRESULT, sf, slot_surface_begin_draw)(sf, null, &IID_ID3D11Texture2D, &tex, &at))) return false;
        const t = tex orelse {
            _ = slot(*const fn (Obj) callconv(.winapi) HRESULT, sf, slot_surface_end_draw)(sf);
            return false;
        };
        const box = uploadBox(at.x, at.y, w, h);
        slot(*const fn (Obj, Obj, u32, *const D3D11_BOX, *const anyopaque, u32, u32) callconv(.winapi) void, d.context, slot_d3d11_context_update_subresource)(d.context, t, 0, &box, px.ptr, w * 4, 0);
        comRelease(t);
        if (!ok(slot(*const fn (Obj) callconv(.winapi) HRESULT, sf, slot_surface_end_draw)(sf))) return false;
        self.commit();
        return true;
    }

    /// Fill the whole pane with one premultiplied BGRA colour (T2491): a 1x1
    /// surface stretched, without filtering, to `cover_extent`. The pane
    /// window clips it, so it covers the pane at any size and a move or a
    /// resize is nothing to it - no re-upload, no transform, no commit.
    pub fn cover(self: *Layer, px: u32) bool {
        const vis = self.visual orelse return false;
        if (!self.setPixels(&.{px}, 1, 1)) return false;
        if (!ok(slot(*const fn (Obj, u32) callconv(.winapi) HRESULT, vis, slot_visual_set_bitmap_interpolation_mode)(vis, DCOMPOSITION_BITMAP_INTERPOLATION_MODE_NEAREST_NEIGHBOR))) return false;
        if (!self.applyCover(self.cover_lift)) return false;
        self.commit();
        return true;
    }

    /// Start a `cover` layer `lift` px above the visual it hangs off (T2618):
    /// a pane whose tree root sits at the grid top, below the banner band the
    /// window spans (T2566), gets the band covered too. Carried by the
    /// stretch matrix itself, so the lift is in pane pixels whatever order the
    /// compositor applies an offset and a transform in. Commits only a change.
    pub fn setCoverLift(self: *Layer, lift: i32) bool {
        if (comptime builtin.os.tag != .windows) return false;
        if (lift == self.cover_lift) return true;
        if (self.surface != null and !self.applyCover(lift)) return false;
        self.cover_lift = lift;
        self.commit();
        return true;
    }

    fn applyCover(self: *Layer, lift: i32) bool {
        const vis = self.visual orelse return false;
        const m = coverMatrix(lift);
        return ok(slot(*const fn (Obj, *const Matrix3x2) callconv(.winapi) HRESULT, vis, slot_visual_set_transform_matrix)(vis, &m));
    }

    /// Where the layer's top-left sits in the pane, in pane pixels (T2492):
    /// a layer that is not the whole pane, like the scrollbar strip on the
    /// right edge. Only a pane resize moves it; a pane move never does.
    pub fn setOffset(self: *Layer, x: i32, y: i32) bool {
        const vis = self.visual orelse return false;
        if (x == self.offset_x and y == self.offset_y) return true;
        if (!ok(slot(*const fn (Obj, f32) callconv(.winapi) HRESULT, vis, slot_visual_set_offset_x_float)(vis, @floatFromInt(x)))) return false;
        if (!ok(slot(*const fn (Obj, f32) callconv(.winapi) HRESULT, vis, slot_visual_set_offset_y_float)(vis, @floatFromInt(y)))) return false;
        self.offset_x = x;
        self.offset_y = y;
        self.commit();
        return true;
    }

    /// Hand a whole vertical move to the compositor (T2763): the visual's
    /// offset Y runs `from` -> `to` (pane px) along `curve` (0..1 units, from
    /// `fitCurve`, or a `tailOf` one) over `duration_s`, declared in one
    /// commit and then played by DWM at the display's refresh. The X offset
    /// is left where it is. False: nothing was declared and the caller steps
    /// the move itself with `setOffset`.
    pub fn animateOffsetY(self: *Layer, from: f32, to: f32, curve: []const Cubic, duration_s: f64) bool {
        if (comptime builtin.os.tag != .windows) return false;
        const vis = self.visual orelse return false;
        const anim = self.makeAnim(from, to, curve, duration_s) orelse return false;
        // The visual keeps its own snapshot of the function once it is set.
        defer comRelease(anim);
        if (!ok(slot(*const fn (Obj, Obj) callconv(.winapi) HRESULT, vis, slot_visual_set_offset_y_anim)(vis, anim))) return false;
        // Where the move lands: a later static `setOffset` to it is a no-op.
        self.offset_y = @intFromFloat(@round(to));
        self.commit();
        return true;
    }

    /// The horizontal twin of `animateOffsetY` (T2802): the visual's offset X
    /// runs `from` -> `to` (parent px) along `curve` over `duration_s`, played
    /// by DWM. The Y offset is left where it is. False: nothing was declared.
    pub fn animateOffsetX(self: *Layer, from: f32, to: f32, curve: []const Cubic, duration_s: f64) bool {
        if (comptime builtin.os.tag != .windows) return false;
        const vis = self.visual orelse return false;
        const anim = self.makeAnim(from, to, curve, duration_s) orelse return false;
        defer comRelease(anim);
        if (!ok(slot(*const fn (Obj, Obj) callconv(.winapi) HRESULT, vis, slot_visual_set_offset_x_anim)(vis, anim))) return false;
        self.offset_x = @intFromFloat(@round(to));
        self.commit();
        return true;
    }

    /// An animation running `from` -> `to` along `curve` (0..1 units) over
    /// `duration_s`, holding `to` after it; the caller releases it once it is
    /// set on a property. Null when DirectComposition refused any step.
    fn makeAnim(self: *Layer, from: f32, to: f32, curve: []const Cubic, duration_s: f64) ?Obj {
        const d = self.dev orelse return null;
        var made: ?Obj = null;
        if (!ok(slot(*const fn (Obj, *?Obj) callconv(.winapi) HRESULT, d.dcomp, slot_dcomp_create_animation)(d.dcomp, &made))) return null;
        const anim = made orelse return null;
        const span: f64 = @as(f64, to) - @as(f64, from);
        const add = slot(*const fn (Obj, f64, f32, f32, f32, f32) callconv(.winapi) HRESULT, anim, slot_anim_add_cubic);
        for (curve) |c| {
            if (!ok(add(anim, c.begin_s, @floatCast(@as(f64, from) + span * c.c0), @floatCast(span * c.c1), @floatCast(span * c.c2), @floatCast(span * c.c3)))) {
                comRelease(anim);
                return null;
            }
        }
        if (!ok(slot(*const fn (Obj, f64, f32) callconv(.winapi) HRESULT, anim, slot_anim_end)(anim, @max(duration_s, 0), to))) {
            comRelease(anim);
            return null;
        }
        return anim;
    }

    /// Clip the visual to a rectangle whose bottom edge runs `from` -> `to`
    /// (layer px) along `curve` over `duration_s` (T2798): a card that
    /// shrinks or grows by uncovering less or more of one bitmap, with no
    /// re-upload per frame. Left, top and right are static: 0, `top` and
    /// `right`. False: no clip was set and the caller steps the frames.
    pub fn animateClipBottom(self: *Layer, top: f32, right: f32, from: f32, to: f32, curve: []const Cubic, duration_s: f64) bool {
        if (comptime builtin.os.tag != .windows) return false;
        const d = self.dev orelse return false;
        const vis = self.visual orelse return false;
        if (self.clip == null) {
            var made: ?Obj = null;
            if (!ok(slot(*const fn (Obj, *?Obj) callconv(.winapi) HRESULT, d.dcomp, slot_dcomp_create_rectangle_clip)(d.dcomp, &made))) return false;
            self.clip = made orelse return false;
        }
        const c = self.clip.?;
        const Set = *const fn (Obj, f32) callconv(.winapi) HRESULT;
        if (!ok(slot(Set, c, slot_clip_set_left_float)(c, 0))) return false;
        if (!ok(slot(Set, c, slot_clip_set_top_float)(c, top))) return false;
        if (!ok(slot(Set, c, slot_clip_set_right_float)(c, right))) return false;
        const anim = self.makeAnim(from, to, curve, duration_s) orelse return false;
        defer comRelease(anim);
        if (!ok(slot(*const fn (Obj, Obj) callconv(.winapi) HRESULT, c, slot_clip_set_bottom_anim)(c, anim))) return false;
        if (!ok(slot(*const fn (Obj, ?Obj) callconv(.winapi) HRESULT, vis, slot_visual_set_clip_obj)(vis, c))) return false;
        self.commit();
        return true;
    }

    /// Clip the visual (and everything under it) to a `w` x `h` rectangle
    /// at its origin with every corner rounded to `radius`, its edge
    /// antialiased (T2801): a pill's silhouette for pieces that slide across
    /// it. False: no clip was set.
    pub fn setRoundClip(self: *Layer, w: f32, h: f32, radius: f32) bool {
        if (comptime builtin.os.tag != .windows) return false;
        const d = self.dev orelse return false;
        const vis = self.visual orelse return false;
        if (self.clip == null) {
            var made: ?Obj = null;
            if (!ok(slot(*const fn (Obj, *?Obj) callconv(.winapi) HRESULT, d.dcomp, slot_dcomp_create_rectangle_clip)(d.dcomp, &made))) return false;
            self.clip = made orelse return false;
        }
        const c = self.clip.?;
        const Set = *const fn (Obj, f32) callconv(.winapi) HRESULT;
        if (!ok(slot(Set, c, slot_clip_set_left_float)(c, 0))) return false;
        if (!ok(slot(Set, c, slot_clip_set_top_float)(c, 0))) return false;
        if (!ok(slot(Set, c, slot_clip_set_right_float)(c, w))) return false;
        if (!ok(slot(Set, c, slot_clip_set_bottom_float)(c, h))) return false;
        var k: usize = 0;
        while (k < 8) : (k += 1) {
            if (!ok(slot(Set, c, slot_clip_first_radius_float + 2 * k)(c, radius))) return false;
        }
        if (!ok(slot(*const fn (Obj, ?Obj) callconv(.winapi) HRESULT, vis, slot_visual_set_clip_obj)(vis, c))) return false;
        _ = slot(*const fn (Obj, u32) callconv(.winapi) HRESULT, vis, slot_visual_set_border_mode)(vis, DCOMPOSITION_BORDER_MODE_SOFT);
        self.commit();
        return true;
    }

    /// Hand an endless loop of the visual's X offset to the compositor
    /// (T2801): `segs` (absolute values, pane px, `begin_s` from 0) describe
    /// one `period_s` cycle, repeated for as long as the visual lives, with
    /// the first cycle starting at QueryPerformanceCounter time `begin_qpc` -
    /// so loops declared at different moments share one phase. False:
    /// nothing was declared and the caller steps it.
    pub fn loopOffsetX(self: *Layer, segs: []const Cubic, period_s: f64, begin_qpc: i64) bool {
        if (comptime builtin.os.tag != .windows) return false;
        const d = self.dev orelse return false;
        const vis = self.visual orelse return false;
        if (segs.len == 0 or period_s <= 0) return false;
        var made: ?Obj = null;
        if (!ok(slot(*const fn (Obj, *?Obj) callconv(.winapi) HRESULT, d.dcomp, slot_dcomp_create_animation)(d.dcomp, &made))) return false;
        const anim = made orelse return false;
        defer comRelease(anim);
        if (!ok(slot(*const fn (Obj, i64) callconv(.winapi) HRESULT, anim, slot_anim_set_absolute_begin_time)(anim, begin_qpc))) return false;
        const add = slot(*const fn (Obj, f64, f32, f32, f32, f32) callconv(.winapi) HRESULT, anim, slot_anim_add_cubic);
        for (segs) |c| {
            if (!ok(add(anim, c.begin_s, @floatCast(c.c0), @floatCast(c.c1), @floatCast(c.c2), @floatCast(c.c3)))) return false;
        }
        if (!ok(slot(*const fn (Obj, f64, f64) callconv(.winapi) HRESULT, anim, slot_anim_add_repeat)(anim, period_s, period_s))) return false;
        if (!ok(slot(*const fn (Obj, Obj) callconv(.winapi) HRESULT, vis, slot_visual_set_offset_x_anim)(vis, anim))) return false;
        self.commit();
        return true;
    }

    /// Clip the visual - and every layer hung under it - to a fixed
    /// rectangle in its own pixels (T2802): a band the children slide
    /// through and are cut at, as a clipped list is. False: no clip was set.
    pub fn setClip(self: *Layer, left: f32, top: f32, right: f32, bottom: f32) bool {
        if (comptime builtin.os.tag != .windows) return false;
        const d = self.dev orelse return false;
        const vis = self.visual orelse return false;
        if (self.clip == null) {
            var made: ?Obj = null;
            if (!ok(slot(*const fn (Obj, *?Obj) callconv(.winapi) HRESULT, d.dcomp, slot_dcomp_create_rectangle_clip)(d.dcomp, &made))) return false;
            self.clip = made orelse return false;
        }
        const c = self.clip.?;
        const Set = *const fn (Obj, f32) callconv(.winapi) HRESULT;
        if (!ok(slot(Set, c, slot_clip_set_left_float)(c, left))) return false;
        if (!ok(slot(Set, c, slot_clip_set_top_float)(c, top))) return false;
        if (!ok(slot(Set, c, slot_clip_set_right_float)(c, right))) return false;
        if (!ok(slot(Set, c, slot_clip_set_bottom_float)(c, bottom))) return false;
        var k: usize = 0;
        while (k < 8) : (k += 1) {
            if (!ok(slot(Set, c, slot_clip_first_radius_float + 2 * k)(c, 0))) return false;
        }
        if (!ok(slot(*const fn (Obj, ?Obj) callconv(.winapi) HRESULT, vis, slot_visual_set_clip_obj)(vis, c))) return false;
        self.commit();
        return true;
    }

    /// A static vertical shift on top of the offset (T2763), carried by the
    /// visual's transform so it composes with an `animateOffsetY` in flight
    /// instead of replacing it: a moving copy can hold its place in the
    /// window while its parent moves under it. Not for a `cover` layer, whose
    /// transform is its stretch.
    pub fn setShiftY(self: *Layer, dy: i32) bool {
        if (comptime builtin.os.tag != .windows) return false;
        const vis = self.visual orelse return false;
        if (dy == self.shift_y) return true;
        const m: Matrix3x2 = .{ .dy = @floatFromInt(dy) };
        if (!ok(slot(*const fn (Obj, *const Matrix3x2) callconv(.winapi) HRESULT, vis, slot_visual_set_transform_matrix)(vis, &m))) return false;
        self.shift_y = dy;
        self.commit();
        return true;
    }

    /// Sample the pixels without filtering (T2763): a layer moved by a
    /// fractional offset mid-animation lands on whole pixels instead of
    /// blurring text between two rows.
    pub fn setNearest(self: *Layer) bool {
        if (comptime builtin.os.tag != .windows) return false;
        const vis = self.visual orelse return false;
        return ok(slot(*const fn (Obj, u32) callconv(.winapi) HRESULT, vis, slot_visual_set_bitmap_interpolation_mode)(vis, DCOMPOSITION_BITMAP_INTERPOLATION_MODE_NEAREST_NEIGHBOR));
    }

    /// Whole-layer opacity, the popup path's `SourceConstantAlpha`.
    pub fn setOpacity(self: *Layer, a: u8) void {
        if (a == self.opacity) return;
        self.opacity = a;
        if (self.effect == null) return;
        self.applyOpacity();
        self.commit();
    }

    /// Hand a whole fade to the compositor (T2469): `from` -> `to` along
    /// `curve` (from `fitCurve`, in 0..1 units) over `duration_s`, declared in
    /// one commit and then run by DWM at the display's refresh. No step of it
    /// waits on this thread. False: nothing was declared and the caller steps
    /// the fade itself with `setOpacity`.
    pub fn animateOpacity(self: *Layer, from: u8, to: u8, curve: []const Cubic, duration_s: f64) bool {
        if (comptime builtin.os.tag != .windows) return false;
        const d = self.dev orelse return false;
        const e = self.effect orelse return false;
        var made: ?Obj = null;
        if (!ok(slot(*const fn (Obj, *?Obj) callconv(.winapi) HRESULT, d.dcomp, slot_dcomp_create_animation)(d.dcomp, &made))) return false;
        const anim = made orelse return false;
        // The effect keeps its own snapshot of the function once it is set.
        defer comRelease(anim);
        const f0: f64 = @as(f64, @floatFromInt(from)) / 255.0;
        const span: f64 = (@as(f64, @floatFromInt(to)) - @as(f64, @floatFromInt(from))) / 255.0;
        const add = slot(*const fn (Obj, f64, f32, f32, f32, f32) callconv(.winapi) HRESULT, anim, slot_anim_add_cubic);
        for (curve) |c| {
            if (!ok(add(anim, c.begin_s, @floatCast(f0 + span * c.c0), @floatCast(span * c.c1), @floatCast(span * c.c2), @floatCast(span * c.c3)))) return false;
        }
        const end_v: f32 = @as(f32, @floatFromInt(to)) / 255.0;
        if (!ok(slot(*const fn (Obj, f64, f32) callconv(.winapi) HRESULT, anim, slot_anim_end)(anim, duration_s, end_v))) return false;
        if (!ok(slot(*const fn (Obj, Obj) callconv(.winapi) HRESULT, e, slot_effect_set_opacity_anim)(e, anim))) return false;
        // Where the fade lands: a later static `setOpacity(to)` is a no-op.
        self.opacity = to;
        self.commit();
        return true;
    }

    fn applyOpacity(self: *Layer) void {
        const e = self.effect orelse return;
        const f: f32 = @as(f32, @floatFromInt(self.opacity)) / 255.0;
        _ = slot(*const fn (Obj, f32) callconv(.winapi) HRESULT, e, slot_effect_set_opacity_float)(e, f);
    }

    /// On or off the pane: added to / removed from the root's children, at
    /// this layer's own `rank` (T2771).
    pub fn setVisible(self: *Layer, on: bool) void {
        if (on) self.attach(self.rank) else self.detach();
    }

    /// On the pane at `rank` among the root's other overlay children
    /// (T2771): directly above the topmost attached sibling ranked no higher,
    /// or at the back - under every other overlay and over only the swap
    /// chain the root itself carries - when there is none. So the stack is
    /// the Mac pane's order (`comp_zstack.Rank`) whatever order the overlays
    /// showed up in; before this, `.back` / `.front` were the only places and
    /// the last overlay attached won. A no-op when already attached.
    pub fn attach(self: *Layer, rank: Rank) void {
        const d = self.dev orelse return;
        const vis = self.visual orelse return;
        if (self.attached) return;
        const zs: ?*comp_zstack.ZStack = if (self.slot_ref) |s| &s.z else null;
        const placed: ?comp_zstack.Placement = if (zs) |z| z.insert(self.generation, vis, rank) else null;
        // A full record (never, at today's handful of overlays) falls back to
        // the nearer end rather than refusing to show the overlay.
        const above: i32 = if (placed) |p| p.insertAbove() else addVisualInsertAbove(if (@intFromEnum(rank) >= @intFromEnum(Rank.dim)) .front else .back);
        const reference: ?Obj = if (placed) |p| p.reference else null;
        if (!ok(slot(*const fn (Obj, Obj, i32, ?Obj) callconv(.winapi) HRESULT, d.root, slot_visual_add_visual)(d.root, vis, above, reference))) {
            if (placed != null) zs.?.remove(vis);
            return;
        }
        self.zstack = if (placed != null) zs else null;
        self.attached = true;
        self.commit();
        if (self.zstack) |z| {
            var buf: [160]u8 = undefined;
            log.info("overlay attached rank={s} stack={s}", .{ @tagName(rank), z.describe(&buf) });
        }
    }

    /// On another layer's visual, in front of that layer's own pixels and of
    /// every child it already has (T2798): a part of one overlay that moves
    /// on its own. Takes a reference on the parent visual, so a parent
    /// rebuilt under it cannot leave this layer pointing at a freed one.
    /// A no-op when already attached anywhere.
    pub fn attachUnder(self: *Layer, parent: *const Layer) void {
        const vis = self.visual orelse return;
        const pv = parent.visual orelse return;
        if (self.attached) return;
        if (!ok(slot(*const fn (Obj, Obj, i32, ?Obj) callconv(.winapi) HRESULT, pv, slot_visual_add_visual)(pv, vis, addVisualInsertAbove(.front), null))) return;
        comAddRef(pv);
        self.parent_visual = pv;
        self.attached = true;
        self.commit();
    }

    /// The visual this layer was added to: its parent layer's, or the root.
    fn holder(self: *const Layer) ?Obj {
        if (self.parent_visual) |pv| return pv;
        const d = self.dev orelse return null;
        return d.root;
    }

    fn detach(self: *Layer) void {
        const vis = self.visual orelse return;
        if (!self.attached) return;
        const h = self.holder() orelse return;
        _ = slot(*const fn (Obj, Obj) callconv(.winapi) HRESULT, h, slot_visual_remove_visual)(h, vis);
        self.attached = false;
        self.untrack(vis);
        if (self.parent_visual) |pv| comRelease(pv);
        self.parent_visual = null;
        self.commit();
    }

    /// Off the slot's sibling record (T2771). A record a newer tree has
    /// already reset is left alone: this visual is not in it.
    fn untrack(self: *Layer, vis: Obj) void {
        const z = self.zstack orelse return;
        self.zstack = null;
        if (z.generation == self.generation) z.remove(vis);
    }

    fn commit(self: *Layer) void {
        const d = self.dev orelse return;
        comCommit(d.dcomp);
    }

    /// Let go of everything built on the current tree.
    pub fn drop(self: *Layer) void {
        if (self.attached) if (self.visual) |vis| if (self.holder()) |h| {
            _ = slot(*const fn (Obj, Obj) callconv(.winapi) HRESULT, h, slot_visual_remove_visual)(h, vis);
            self.untrack(vis);
        };
        if (self.parent_visual) |pv| comRelease(pv);
        if (self.clip) |o| comRelease(o);
        if (self.surface) |o| comRelease(o);
        if (self.effect) |o| comRelease(o);
        if (self.visual) |o| comRelease(o);
        if (self.dev) |d| {
            // T2772: the commit comes AFTER the releases. It takes the visual
            // off the pane, and DComp destroys a released object only at the
            // device's next Commit: committing before the releases (as this
            // once did) left the surface, effect and visual pending, and they
            // kept the device - and the pane's whole D3D11 device, ~55 driver
            // threads and its GPU memory - alive after every closed window.
            // `releaseShared` commits after its root release too (T2606), so
            // that one commit covers this layer's objects as well.
            releaseShared(d, RefOps.com);
        }
        self.* = .{ .generation = self.generation, .opacity = self.opacity, .rank = self.rank };
    }

    pub fn deinit(self: *Layer) void {
        self.drop();
        self.generation = 0;
    }
};

/// A rounded-rectangle clip on the slot's ROOT visual - the one carrying the
/// pane's own swap chain (T2933). While a divider drag holds a default-path
/// pane's window region off, this is what gives the pane its card corners: it
/// clips the swap chain and every overlay hung under it, the way the region
/// did. Window thread only.
pub const RootClip = struct {
    generation: u64 = 0,
    dev: ?Shared = null,
    clip: ?Obj = null,
    /// The clip is on the root visual (`apply`), not yet taken off (`clear`).
    on: bool = false,
    /// What was last set, so an unchanged frame commits nothing.
    last: [5]f32 = .{ 0, 0, 0, 0, -1 },
    last_square_top: bool = false,

    /// Clip the root visual to `left,top,right,bottom` (its own pixels) with
    /// every corner rounded to `radius`, or only the bottom two when
    /// `square_top`. False: nothing is published (the pane presents with
    /// SwapBuffers) or DirectComposition refused, and the caller keeps the
    /// window region instead.
    pub fn apply(self: *RootClip, s: *Slot, left: f32, top: f32, right: f32, bottom: f32, radius: f32, square_top: bool) bool {
        if (comptime builtin.os.tag != .windows) return false;
        const b = s.borrow(self.generation, RefOps.com);
        if (b.generation != self.generation) {
            self.drop();
            self.generation = b.generation;
            self.dev = b.shared;
        }
        const d = self.dev orelse return false;
        const want: [5]f32 = .{ left, top, right, bottom, radius };
        if (self.on and std.mem.eql(f32, &self.last, &want) and self.last_square_top == square_top) return true;
        if (self.clip == null) {
            var made: ?Obj = null;
            if (!ok(slot(*const fn (Obj, *?Obj) callconv(.winapi) HRESULT, d.dcomp, slot_dcomp_create_rectangle_clip)(d.dcomp, &made))) return false;
            self.clip = made orelse return false;
        }
        const c = self.clip.?;
        const Set = *const fn (Obj, f32) callconv(.winapi) HRESULT;
        if (!ok(slot(Set, c, slot_clip_set_left_float)(c, left))) return false;
        if (!ok(slot(Set, c, slot_clip_set_top_float)(c, top))) return false;
        if (!ok(slot(Set, c, slot_clip_set_right_float)(c, right))) return false;
        if (!ok(slot(Set, c, slot_clip_set_bottom_float)(c, bottom))) return false;
        // The radii run top-left x/y, top-right x/y, bottom-left x/y,
        // bottom-right x/y.
        var k: usize = 0;
        while (k < 8) : (k += 1) {
            const r: f32 = if (square_top and k < 4) 0 else radius;
            if (!ok(slot(Set, c, slot_clip_first_radius_float + 2 * k)(c, r))) return false;
        }
        if (!self.on) {
            if (!ok(slot(*const fn (Obj, ?Obj) callconv(.winapi) HRESULT, d.root, slot_visual_set_clip_obj)(d.root, c))) return false;
            _ = slot(*const fn (Obj, u32) callconv(.winapi) HRESULT, d.root, slot_visual_set_border_mode)(d.root, DCOMPOSITION_BORDER_MODE_SOFT);
            self.on = true;
        }
        self.last = want;
        self.last_square_top = square_top;
        comCommit(d.dcomp);
        return true;
    }

    /// Take the clip off the root visual again (the window region is back).
    pub fn clear(self: *RootClip) void {
        if (comptime builtin.os.tag != .windows) return;
        if (!self.on) return;
        self.on = false;
        const d = self.dev orelse return;
        _ = slot(*const fn (Obj, ?Obj) callconv(.winapi) HRESULT, d.root, slot_visual_set_clip_obj)(d.root, null);
        // DCOMPOSITION_BORDER_MODE_INHERIT, the visual's default.
        _ = slot(*const fn (Obj, u32) callconv(.winapi) HRESULT, d.root, slot_visual_set_border_mode)(d.root, 0xffff_ffff);
        comCommit(d.dcomp);
    }

    /// Let go of the borrowed tree. A clip left on a root is dropped with it.
    pub fn drop(self: *RootClip) void {
        if (comptime builtin.os.tag != .windows) return;
        self.clear();
        if (self.clip) |o| comRelease(o);
        if (self.dev) |d| releaseShared(d, RefOps.com);
        self.* = .{ .generation = self.generation };
    }

    pub fn deinit(self: *RootClip) void {
        self.drop();
        self.generation = 0;
    }
};

/// `AddVisual`'s insertAbove for a placement with no reference visual. The
/// flag reads backwards there: TRUE is "above no sibling", i.e. at the back.
pub fn addVisualInsertAbove(place: enum { front, back }) i32 {
    return switch (place) {
        .back => 1,
        .front => 0,
    };
}

test "addVisualInsertAbove: with no reference, TRUE is the back (dcomp.h AddVisual remarks)" {
    try std.testing.expectEqual(@as(i32, 1), addVisualInsertAbove(.back));
    try std.testing.expectEqual(@as(i32, 0), addVisualInsertAbove(.front));
}

// --- tests ------------------------------------------------------------------

const Fake = struct {
    var refs: [3]i32 = .{ 0, 0, 0 };
    var objs: [3]u8 = .{ 0, 0, 0 };
    fn idx(o: Obj) usize {
        const p: *u8 = @ptrCast(o);
        return @intCast((@intFromPtr(p) - @intFromPtr(&objs[0])));
    }
    fn add(o: Obj) void {
        refs[idx(o)] += 1;
    }
    fn rel(o: Obj) void {
        refs[idx(o)] -= 1;
        record(if (idx(o) == 2) 'r' else if (idx(o) == 1) 'x' else 'd');
    }
    fn commit(o: Obj) void {
        _ = o;
        record('C');
    }
    /// The order releases and commits happened in (T2606).
    var trail: [32]u8 = undefined;
    var trail_len: usize = 0;
    fn record(c: u8) void {
        if (trail_len < trail.len) {
            trail[trail_len] = c;
            trail_len += 1;
        }
    }
    const ops: RefOps = .{ .add = add, .release = rel, .commit = commit };
    fn shared() Shared {
        return .{ .dcomp = &objs[0], .context = &objs[1], .root = &objs[2] };
    }
};

test "slot publish/borrow/retract keeps references balanced and moves the generation" {
    Fake.refs = .{ 0, 0, 0 };
    var s: Slot = .{};
    // Nothing published: a borrow at generation 0 sees nothing new.
    var b = s.borrow(0, Fake.ops);
    try std.testing.expectEqual(@as(u64, 0), b.generation);
    try std.testing.expect(b.shared == null);

    s.publish(Fake.shared(), Fake.ops);
    try std.testing.expectEqual([3]i32{ 1, 1, 1 }, Fake.refs);
    b = s.borrow(0, Fake.ops);
    try std.testing.expectEqual(@as(u64, 1), b.generation);
    try std.testing.expect(b.shared != null);
    try std.testing.expectEqual([3]i32{ 2, 2, 2 }, Fake.refs);

    // Same generation: nothing taken.
    const again = s.borrow(1, Fake.ops);
    try std.testing.expect(again.shared == null);
    try std.testing.expectEqual([3]i32{ 2, 2, 2 }, Fake.refs);

    // Retract drops only the slot's refs; the borrower's survive.
    try std.testing.expect(s.retract(Fake.ops));
    try std.testing.expectEqual(@as(u64, 2), s.generation);
    try std.testing.expectEqual([3]i32{ 1, 1, 1 }, Fake.refs);
    // A stale borrower learns the tree is gone.
    b = s.borrow(1, Fake.ops);
    try std.testing.expectEqual(@as(u64, 2), b.generation);
    try std.testing.expect(b.shared == null);
    releaseShared(Fake.shared(), Fake.ops);
    try std.testing.expectEqual([3]i32{ 0, 0, 0 }, Fake.refs);

    // A second retract is a no-op and does not move the generation.
    try std.testing.expect(!s.retract(Fake.ops));
    try std.testing.expectEqual(@as(u64, 2), s.generation);
}

test "publish over a live publish releases the old tree" {
    Fake.refs = .{ 0, 0, 0 };
    var s: Slot = .{};
    s.publish(Fake.shared(), Fake.ops);
    s.publish(Fake.shared(), Fake.ops);
    try std.testing.expectEqual([3]i32{ 1, 1, 1 }, Fake.refs);
    try std.testing.expectEqual(@as(u64, 2), s.generation);
    _ = s.retract(Fake.ops);
    try std.testing.expectEqual([3]i32{ 0, 0, 0 }, Fake.refs);
}

test "the last holder of a tree commits after the root goes and before the device does (T2606)" {
    Fake.refs = .{ 0, 0, 0 };
    var s: Slot = .{};
    s.publish(Fake.shared(), Fake.ops);
    // An overlay layer borrows the tree, then the presenter retracts it: the
    // layer is the root visual's last holder.
    const b = s.borrow(0, Fake.ops);
    try std.testing.expect(s.retract(Fake.ops));
    Fake.trail_len = 0;
    releaseShared(b.shared.?, Fake.ops);
    // root, commit, context, device: the commit that frees the root (and the
    // swap chain under it) runs while the device is still held.
    try std.testing.expectEqualStrings("rCxd", Fake.trail[0..Fake.trail_len]);
    try std.testing.expectEqual([3]i32{ 0, 0, 0 }, Fake.refs);
}

test "retractRoot takes back only its own tree (T2562)" {
    Fake.refs = .{ 0, 0, 0 };
    var s: Slot = .{};
    // Nothing published: nothing to take, the generation stays.
    try std.testing.expect(!s.retractRoot(&Fake.objs[2], Fake.ops));
    try std.testing.expectEqual(@as(u64, 0), s.generation);

    s.publish(Fake.shared(), Fake.ops);
    // A different root (the renderer's tree, say) is left alone.
    try std.testing.expect(!s.retractRoot(&Fake.objs[0], Fake.ops));
    try std.testing.expectEqual(@as(u64, 1), s.generation);
    try std.testing.expectEqual([3]i32{ 1, 1, 1 }, Fake.refs);

    // Its own root: retracted, refs released, generation moved.
    try std.testing.expect(s.retractRoot(&Fake.objs[2], Fake.ops));
    try std.testing.expectEqual(@as(u64, 2), s.generation);
    try std.testing.expectEqual([3]i32{ 0, 0, 0 }, Fake.refs);
    try std.testing.expect(s.shared == null);
}

test "uploadBox places the pixels at the BeginDraw offset" {
    const b = uploadBox(16, 32, 100, 50);
    try std.testing.expectEqual(D3D11_BOX{ .left = 16, .top = 32, .front = 0, .right = 116, .bottom = 82, .back = 1 }, b);
    try std.testing.expectEqual(@as(usize, 24), @sizeOf(D3D11_BOX));
    try std.testing.expectEqual(@as(u32, 0x8000 + 44), WM_APP_COMP_OVERLAY);
}

fn smoothstep(t: f64) f64 {
    const c = std.math.clamp(t, 0, 1);
    return c * c * (3 - 2 * c);
}

/// The value of a piecewise curve at `t_s`: the last segment begun by then
/// (T4581: also how a declared fade is read back for its log line).
pub fn curveAt(curve: []const Cubic, t_s: f64) f64 {
    var i: usize = 0;
    for (curve, 0..) |c, j| {
        if (c.begin_s <= t_s) i = j;
    }
    return curve[i].at(t_s);
}

test "tailOf: the rest of a curve from a point is the same curve, re-based to 0 (T2763)" {
    var segs: [ease_segments]Cubic = undefined;
    fitCurve(smoothstep, 0.18, &segs);
    var buf: [ease_segments]Cubic = undefined;
    // Mid-segment, on a boundary, at 0 and past the end.
    for ([_]f64{ 0.0, 0.0225, 0.05, 0.1234, 0.17, 0.2 }) |from| {
        const tail = tailOf(&segs, from, &buf);
        try std.testing.expect(tail.len >= 1 and tail.len <= segs.len);
        try std.testing.expectEqual(@as(f64, 0), tail[0].begin_s);
        var k: usize = 0;
        while (k <= 40) : (k += 1) {
            const u = 0.18 * @as(f64, @floatFromInt(k)) / 40.0;
            if (u < from) continue;
            try std.testing.expectApproxEqAbs(curveAt(&segs, u), curveAt(tail, u - from), 1e-9);
        }
    }
    // From the start: the whole curve, untouched.
    try std.testing.expectEqual(segs.len, tailOf(&segs, 0, &buf).len);
    // An empty curve has no tail.
    try std.testing.expectEqual(@as(usize, 0), tailOf(&.{}, 0.1, &buf).len);
}

test "fitCurve: segments tile the duration, are C0 at every joint and land on the curve" {
    var segs: [ease_segments]Cubic = undefined;
    fitCurve(smoothstep, 0.3, &segs);
    try std.testing.expectEqual(@as(f64, 0), segs[0].begin_s);
    try std.testing.expectApproxEqAbs(@as(f64, 0), segs[0].c0, 1e-12);
    for (segs[1..], 1..) |s, i| {
        // Each segment starts where the previous one ends.
        try std.testing.expectApproxEqAbs(segs[i - 1].at(s.begin_s), s.c0, 1e-9);
        try std.testing.expectApproxEqAbs(0.3 * @as(f64, @floatFromInt(i)) / ease_segments, s.begin_s, 1e-12);
    }
    try std.testing.expectApproxEqAbs(@as(f64, 1), segs[ease_segments - 1].at(0.3), 1e-9);
    // A cubic curve is reproduced (up to the slope estimate).
    for (0..301) |k| {
        const t_s = @as(f64, @floatFromInt(k)) / 1000.0;
        const i = @min(@as(usize, @intFromFloat(t_s / 0.3 * ease_segments)), ease_segments - 1);
        try std.testing.expectApproxEqAbs(smoothstep(t_s / 0.3), segs[i].at(t_s), 1e-6);
    }
}

fn easeInOutCubic(t: f64) f64 {
    if (t < 0.5) return 4 * t * t * t;
    const u = -2 * t + 2;
    return 1 - u * u * u / 2;
}

test "fitCurve: the hero slide's ease holds a 2000 px slide within half a pixel and lands exactly (T2573)" {
    var segs: [ease_segments]Cubic = undefined;
    fitCurve(easeInOutCubic, 0.35, &segs);
    try std.testing.expectApproxEqAbs(@as(f64, 0), segs[0].at(0), 1e-12);
    try std.testing.expectApproxEqAbs(@as(f64, 1), segs[ease_segments - 1].at(0.35), 1e-9);
    for (0..3501) |k| {
        const t_s = 0.35 * @as(f64, @floatFromInt(k)) / 3500.0;
        const i = @min(@as(usize, @intFromFloat(t_s / 0.35 * ease_segments)), ease_segments - 1);
        try std.testing.expect(@abs(segs[i].at(t_s) - easeInOutCubic(t_s / 0.35)) * 2000 < 0.5);
    }
}

test "curveAt reads a fitted curve back at its start, middle and end (T4581)" {
    var segs: [ease_segments]Cubic = undefined;
    fitCurve(easeInOutCubic, 0.32, &segs);
    try std.testing.expectApproxEqAbs(@as(f64, 0), curveAt(&segs, 0), 1e-9);
    try std.testing.expectApproxEqAbs(easeInOutCubic(0.3), curveAt(&segs, 0.096), 2e-3);
    try std.testing.expectApproxEqAbs(@as(f64, 0.5), curveAt(&segs, 0.16), 2e-3);
    try std.testing.expectApproxEqAbs(@as(f64, 1), curveAt(&segs, 0.32), 1e-9);
}

test "fitFollower: the cubics track the exact follower within half a pixel and land at the snap (T2572)" {
    var segs: [follower_segments]Cubic = undefined;
    const tau = 0.045;
    // The widest glide a screen holds, and an ordinary one.
    for ([_]f64{ 2400, -900, 40 }) |dist| {
        const span = fitFollower(dist, tau, 0.5, &segs);
        try std.testing.expectApproxEqAbs(tau * @log(@abs(dist) / 0.5), span, 1e-12);
        try std.testing.expectApproxEqAbs(@as(f64, 0), segs[0].c0, 1e-12);
        try std.testing.expectApproxEqAbs(@as(f64, 1), segs[follower_segments - 1].at(span), 1e-9);
        for (segs[1..], 1..) |s, i| try std.testing.expectApproxEqAbs(segs[i - 1].at(s.begin_s), s.c0, 1e-9);
        for (0..1001) |k| {
            const t_s = span * @as(f64, @floatFromInt(k)) / 1000.0;
            const i = @min(@as(usize, @intFromFloat(t_s / span * follower_segments)), follower_segments - 1);
            const exact = followerAt(dist, tau, 0.5, t_s);
            try std.testing.expect(@abs(segs[i].at(t_s) - exact) * @abs(dist) < 0.5);
            // And the exact path is the stepped follower's, within the snap.
            const stepped = 1 - @exp(-t_s / tau);
            try std.testing.expect(@abs(exact - stepped) * @abs(dist) <= 0.5 + 1e-9);
        }
    }
    // Within the snap there is nothing to declare.
    try std.testing.expectEqual(@as(f64, 0), fitFollower(0.4, tau, 0.5, &segs));
    try std.testing.expectEqual(@as(f64, 1), followerAt(0.4, tau, 0.5, 0));
}

test "Matrix3x2 is D2D_MATRIX_3X2_F: six floats, scale on the diagonal" {
    try std.testing.expectEqual(@as(usize, 24), @sizeOf(Matrix3x2));
    const m = Matrix3x2.scale(3, 5);
    try std.testing.expectEqual([6]f32{ 3, 0, 0, 5, 0, 0 }, @as([6]f32, @bitCast(m)));
}
