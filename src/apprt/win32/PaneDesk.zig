//! The HWND half of the elevated pane style (T1831): the window-owned
//! pixels around and between the pane cards - the gradient desk (the
//! "ocean", or the window's own variant - T1832), every card's
//! shadow, its antialiased corners and its rim - painted into the window's DC
//! in one `BitBlt`. The math is `pane_elevation.zig`; this owns the bitmaps.
//!
//! Two cached 32bpp buffers, both the size of the content area:
//!
//!   * `desk` - the gradient alone, in plain memory reused across sizes
//!     (T2520). Rendered at a quarter or an eighth of the size and stretched
//!     (bilinear, `desk_palette.upscaleDesk`): the gradient has no detail to
//!     lose, and it is only redone when the size, the light/dark flavour or
//!     the window's variant changes - which is every step of a window-edge
//!     drag, so it has to be cheap.
//!   * `comp` - a copy of the desk with the cards painted on. A divider drag
//!     moves cards every frame, but only the ones beside the divider: a paint
//!     composes again just the rectangle the moved cards, strips and bar
//!     reach, where they were and where they are (T2454), and the whole
//!     buffer only when the size, the desk or the style changed.
//!
//! The window paints with `WS_CLIPCHILDREN`, so the blit only reaches the
//! pixels no pane child covers: the gutters, the margin, and the rounded
//! corners each child's window region gives back.
//!
//! On a translucent window (`background-opacity` below 1, T1852) a third,
//! `out`, holds what is actually blitted: `comp` premultiplied with the desk
//! at that opacity and every card, shadow and light at its own strength -
//! `comp` keeps each pixel's coverage in its alpha byte for exactly this
//! (`desk_palette.translucentPixel`). The blit then carries its own alpha,
//! which is why the window hands it a DC its marker pass does not resolve.
//!
//! A pane's progress light (T1899) is painted onto `comp` as well, from ring
//! caches kept here: a full paint rebuilds or rebases them and draws the
//! light, and an animation frame (`paintLightFrame`) redraws only the ring
//! pixels and blits only the four strips they lie in.

const PaneDesk = @This();

const std = @import("std");
const w32 = @import("win32.zig");
const resize_trace = @import("resize_trace.zig");
const pane_elevation = @import("pane_elevation.zig");
const desk_palette = @import("desk_palette.zig");
const desk_fade_math = @import("desk_fade.zig");
const busy_light = @import("busy_light.zig");
const color_math = @import("color_math.zig");
const pane_stack_strip = @import("pane_stack_strip.zig");
const blade_shadow = @import("blade_shadow.zig");
const gutter_bar = @import("gutter_bar.zig");
const sheet_workers = @import("sheet_workers.zig");
const stall_probe = @import("stall_probe.zig");

const log = std.log.scoped(.pane_desk);

const Dib = struct {
    dc: w32.HDC,
    bmp: w32.HANDLE,
    old: ?*anyopaque,
    bits: [*]u32,
    w: i32,
    h: i32,

    /// Over `backing`'s section when given (T2529), and then written
    /// through its kept view rather than the one GDI maps for the bitmap.
    fn create(w: i32, h: i32, backing: ?*Backing) ?Dib {
        const bytes = @as(usize, @intCast(w)) * @as(usize, @intCast(h)) * 4;
        const over = if (backing) |b| (if (b.ensure(bytes)) b else null) else null;
        const dc = w32.CreateCompatibleDC(null) orelse return null;
        var bits: ?*anyopaque = null;
        const bmi = w32.BITMAPINFO{ .bmiHeader = .{
            .biWidth = w,
            .biHeight = -h, // top-down
            .biPlanes = 1,
            .biBitCount = 32,
            .biCompression = w32.BI_RGB,
        } };
        const section = if (over) |b| b.section else null;
        const bmp = w32.CreateDIBSection(dc, &bmi, w32.DIB_RGB_COLORS, &bits, section, 0) orelse {
            _ = w32.DeleteDC(dc);
            return null;
        };
        const p = bits orelse {
            _ = w32.DeleteObject(bmp);
            _ = w32.DeleteDC(dc);
            return null;
        };
        return .{
            .dc = dc,
            .bmp = bmp,
            .old = w32.SelectObject(dc, bmp),
            .bits = if (over) |b| b.view.? else @ptrCast(@alignCast(p)),
            .w = w,
            .h = h,
        };
    }

    fn destroy(self: Dib) void {
        _ = w32.SelectObject(self.dc, self.old);
        _ = w32.DeleteObject(self.bmp);
        _ = w32.DeleteDC(self.dc);
    }

    fn pixels(self: Dib) []u32 {
        return self.bits[0..@intCast(self.w * self.h)];
    }
};

/// What `comp` and `out` are created over (T2529): a pagefile-backed
/// section kept at the largest size asked for, and this process's own view
/// of all of it, kept mapped. A window-edge drag needs both bitmaps at a new
/// size on every step, and a fresh DIB section's pages are faulted in - and
/// zeroed - by the first write to each, which was most of what a step's
/// compose cost. Over a kept section the pages are already there, and the
/// compose writes through a view whose pages were touched long ago.
const Backing = struct {
    section: ?w32.HANDLE = null,
    view: ?[*]u32 = null,
    bytes: usize = 0,
    /// Set outside a window-edge drag (T3002): the section is then given
    /// back as soon as it is twice the bitmap, so a maximize and a restore
    /// do not leave the maximized size mapped until the window closes. Under
    /// a drag the quarter rule holds, as before.
    tight: bool = false,

    /// Room for `bytes`, keeping what is there when it fits. Grown with
    /// headroom, so a drag that widens the window does not need a new
    /// section on every step; given back when the window has shrunk to a
    /// quarter of it, so one maximize does not pin its memory for good. A
    /// bitmap over the old section must be gone first.
    fn ensure(self: *Backing, bytes: usize) bool {
        if (self.section != null and (if (self.tight) keepsTight(self.bytes, bytes) else keeps(self.bytes, bytes))) return true;
        self.deinit();
        const want = sizeFor(bytes);
        const s = w32.CreateFileMappingW(
            w32.INVALID_HANDLE_VALUE,
            null,
            w32.PAGE_READWRITE,
            @intCast(want >> 32),
            @truncate(want),
            null,
        ) orelse return false;
        const v = w32.MapViewOfFile(s, w32.FILE_MAP_READ | w32.FILE_MAP_WRITE, 0, 0, want) orelse {
            _ = w32.CloseHandle(s);
            return false;
        };
        self.* = .{ .section = s, .view = @ptrCast(@alignCast(v)), .bytes = want };
        return true;
    }

    /// Whether a section of `have` bytes serves a bitmap of `bytes`.
    fn keeps(have: usize, bytes: usize) bool {
        return bytes <= have and bytes * 4 > have;
    }

    /// Whether a section of `have` bytes serves a bitmap of `bytes` outside
    /// a drag (T3002): no more than twice it, which a fresh section's
    /// half-again headroom always is.
    fn keepsTight(have: usize, bytes: usize) bool {
        return bytes <= have and have <= 2 * bytes;
    }

    /// The section a bitmap of `bytes` gets: half as much again, whole
    /// allocation granules.
    fn sizeFor(bytes: usize) usize {
        return std.mem.alignForward(usize, bytes + bytes / 2, 64 * 1024);
    }

    fn deinit(self: *Backing) void {
        if (self.view) |v| _ = w32.UnmapViewOfFile(v);
        if (self.section) |s| _ = w32.CloseHandle(s);
        self.* = .{};
    }
};

test "a resize step's bitmap reuses the section until it outgrows it or shrinks to a quarter of it" {
    const B = Backing;
    const step0 = 1400 * 770 * 4;
    const have = B.sizeFor(step0);
    try std.testing.expect(have >= step0 + step0 / 2);
    try std.testing.expectEqual(@as(usize, 0), have % (64 * 1024));
    // A drag that widens the window 12 px a step stays in it for many steps.
    var w: usize = 1400;
    var steps: usize = 0;
    while (B.keeps(have, w * 770 * 4)) : (w += 12) steps += 1;
    try std.testing.expect(steps > 30);
    // Shrinking keeps it, until the window is a quarter of it.
    try std.testing.expect(B.keeps(have, 700 * 770 * 4));
    try std.testing.expect(!B.keeps(have, have / 4));
    try std.testing.expect(!B.keeps(have, have + 1));
}

test "T3002: outside a drag a section is given back once it is twice the bitmap" {
    const B = Backing;
    // Maximized at 1920x1080, then restored to 1400x900: the drag rule
    // keeps the maximized section, the tight one does not.
    const have = B.sizeFor(1920 * 1080 * 4);
    try std.testing.expect(B.keeps(have, 1400 * 900 * 4));
    try std.testing.expect(!B.keepsTight(have, 1400 * 900 * 4));
    // A fresh section always keeps its own bitmap, and a small shrink.
    try std.testing.expect(B.keepsTight(have, 1920 * 1080 * 4));
    try std.testing.expect(B.keepsTight(have, 1800 * 1000 * 4));
    try std.testing.expect(!B.keepsTight(have, have + 1));
}

test "a bitmap over a kept section shows what was written through the kept view, at every size" {
    var backing: Backing = .{};
    defer backing.deinit();
    // Every size must be one the first size's section keeps: a size under a
    // quarter of it maps a NEW section, and the handle check below then
    // passes only when Windows hands the just-closed handle value back
    // (64x48 then 70x40 did exactly that, red on 2026-11-01 - T2594).
    const sizes = [_][2]i32{ .{ 128, 96 }, .{ 140, 80 }, .{ 128, 96 } };
    comptime {
        const have = Backing.sizeFor(sizes[0][0] * sizes[0][1] * 4);
        for (sizes) |sz| std.debug.assert(Backing.keeps(have, sz[0] * sz[1] * 4));
    }
    var section: ?w32.HANDLE = null;
    for (sizes, 0..) |sz, i| {
        const d = Dib.create(sz[0], sz[1], &backing) orelse return error.SkipZigTest;
        defer d.destroy();
        // The same section every time: all three fit the first one's.
        if (i == 0) section = backing.section else try std.testing.expectEqual(section, backing.section);
        const px = d.pixels();
        for (px, 0..) |*p, k| p.* = @intCast((k * 2654435761 + i) & 0x00FF_FFFF);
        // GDI reads the bitmap through its own view of the same pages.
        const x: i32 = sz[0] - 3;
        const y: i32 = sz[1] - 2;
        const want = px[@intCast(y * sz[0] + x)];
        const got = w32.GetPixel(d.dc, x, y); // COLORREF is 0x00BBGGRR
        const rgb = ((got & 0xFF) << 16) | (got & 0xFF00) | ((got >> 16) & 0xFF);
        try std.testing.expectEqual(want, rgb);
    }
}

/// The rendered gradient (T2520): plain memory rather than a bitmap, since
/// nothing blits from it - it is read into `comp` and cropped for glass.
/// Its buffer outlives a size, so a window-edge drag, which needs a desk at
/// a new size on every step, writes into memory that is already there
/// instead of faulting in a fresh 4 MB bitmap every time.
const Desk = struct {
    px: []u32,
    w: i32,
    h: i32,

    fn pixels(self: Desk) []u32 {
        return self.px;
    }
};

/// One pane's progress light, as the window hands it over (T1899). `key`
/// identifies the pane across paints (its address; compared, never
/// dereferenced); `card` is in content-area pixels.
/// One frame of the shade crossfade (T3183): the gradient that is leaving
/// (null: the ocean) and how much of it still shows, 255..0.
pub const Fade = struct {
    from: ?desk_palette.Variant,
    keep: u8,
};

pub const Light = struct {
    key: usize,
    card: pane_elevation.Card,
    shape: busy_light.Shape,
    color: color_math.Rgb,
};

/// A hovered or dragged gutter's accent bar (T2253), its core in
/// content-area pixels.
pub const Bar = struct {
    core: gutter_bar.Rect,
    color: color_math.Rgb,
    strength: gutter_bar.Strength,
};

/// More busy panes than this in one tab are drawn without a light; a grid
/// that big has no room for one to read anyway.
pub const MAX_LIGHTS: usize = 16;

/// The caller's hook for laying the strips' names into a paint (T2485).
pub const Names = struct {
    ctx: *anyopaque,
    /// Where the names may draw, in content-area pixels; nothing outside
    /// them is touched.
    rects: []const busy_light.Rect,
    /// Draws the names into `hdc` in window client coordinates.
    draw: *const fn (ctx: *anyopaque, hdc: w32.HDC) void,
    /// Lays the names straight into a picture's pixels (T2871): `px` is
    /// `w` x `h`, whose (0, 0) is window client point (`origin_x`,
    /// `origin_y`), touched only inside `rects`. False when it could not, and
    /// `draw` then puts them out with GDI.
    lay: ?*const fn (ctx: *anyopaque, px: []u32, w: i32, h: i32, origin_x: i32, origin_y: i32, rects: []const busy_light.Rect) bool = null,

    fn layInto(n: Names, d: Dib, origin_x: i32, origin_y: i32) bool {
        const f = n.lay orelse return false;
        // GDI's own work on the picture lands before its pixels are read.
        _ = w32.GdiFlush();
        return f(n.ctx, d.pixels(), d.w, d.h, origin_x, origin_y, n.rects);
    }
};

/// The caller's hook for taking the composed desk somewhere other than the
/// window's DC (T2509).
pub const Sink = struct {
    ctx: *anyopaque,
    /// `px` is the whole composed buffer, `w` x `h`; `rects` the parts of it
    /// that changed since the last upload, in its own pixels (null: all of
    /// it). The sink takes the whole buffer when it holds no picture yet.
    upload: *const fn (ctx: *anyopaque, px: []const u32, w: i32, h: i32, rects: ?[]const busy_light.Rect) void,
    /// The lights' own layer (T2626), for a sink that carries it while
    /// `lights_apart` is set: `px` is the whole `w` x `h` premultiplied
    /// layer, transparent but for the rings, and `rects` what changed (null:
    /// all of it). `w` = 0 takes the layer down: no light is left.
    lights: ?*const fn (ctx: *anyopaque, px: []const u32, w: i32, h: i32, rects: ?[]const busy_light.Rect) void = null,
    /// The sink holds none of this desk's picture (T4640): its surface went
    /// with a scene handed over or a device lost. A paint the memo answers
    /// then still sends the whole buffer - with nothing changed it used to
    /// send nothing, and the desk stayed empty.
    blank: bool = false,
};

/// A light's ring, cached for the geometry it was built for.
const LightCache = struct {
    key: usize = 0,
    card: pane_elevation.Card = .{ .left = 0, .top = 0, .right = 0, .bottom = 0 },
    shape: busy_light.Shape = .ring,
    color: color_math.Rgb = .{ .r = 0, .g = 0, .b = 0 },
    scale: f32 = 0,
    /// The buffer size the ring's indices are for; 0 = not built.
    w: i32 = 0,
    h: i32 = 0,
    px: std.ArrayListUnmanaged(busy_light.RingPx) = .empty,

    fn sameGeometry(self: *const LightCache, l: Light, scale: f32, w: i32, h: i32) bool {
        return self.w == w and self.h == h and self.scale == scale and
            std.meta.eql(self.card, l.card) and std.meta.eql(self.shape, l.shape);
    }
};

const light_alloc = std.heap.page_allocator;

/// `list` resized to `len`, and its slack given back when it holds more than
/// twice that and at least a quarter MB besides (T3002): one maximize used to
/// pin every buffer at the maximized size until the window closed. The slack
/// goes back by reallocating, because the page allocator's in-place shrink
/// keeps it committed (see below; T3124). Moves `list.items`, so take slices
/// of it only after.
fn fitList(list: *std.ArrayListUnmanaged(u32), len: usize) error{OutOfMemory}!void {
    try list.resize(light_alloc, len);
    if (list.capacity <= 2 * len or list.capacity - len < slack_floor) return;
    // A fresh allocation and the old region released, never
    // `shrinkAndFree`: zig 0.15's page allocator shrinks in place with
    // MEM_RESET, which leaves every page committed, and the commit is
    // what the window is charged.
    if (len == 0) return list.clearAndFree(light_alloc);
    const fresh = light_alloc.alloc(u32, len) catch return;
    @memcpy(fresh, list.items[0..len]);
    list.deinit(light_alloc);
    list.* = .{ .items = fresh, .capacity = len };
}

/// Slack below this many pixels is not worth a page-table round trip.
const slack_floor = 64 * 1024;

/// `list` resized to `len`, its capacity kept (T3150). For the focus glow's
/// buffers, which are sized by whichever pane is lit: fitting them there
/// freed the large pane's buffer on every move to a small one and allocated
/// it again - fresh zero pages faulted in on the GUI thread - on the way
/// back. They are fitted where the desk's own buffers are, when the window
/// changes size (`fitGlowBuffers`), so the most they hold is one pane's glow
/// at the window's size.
fn growList(list: *std.ArrayListUnmanaged(u32), len: usize) error{OutOfMemory}!void {
    try list.resize(light_alloc, len);
}

test "T3150: growList keeps a large pane's buffer through a small pane's build" {
    var l: std.ArrayListUnmanaged(u32) = .empty;
    defer l.deinit(light_alloc);
    try growList(&l, 1700 * 1300);
    const big = l.items.ptr;
    // Focus to a small pane and back: no fresh allocation either way.
    try growList(&l, 400 * 300);
    try std.testing.expectEqual(@as(usize, 400 * 300), l.items.len);
    try std.testing.expect(l.capacity >= 1700 * 1300);
    try std.testing.expectEqual(big, l.items.ptr);
    try growList(&l, 1700 * 1300);
    try std.testing.expectEqual(big, l.items.ptr);
    // The window's own resize gives the slack back.
    try fitList(&l, 400 * 300);
    try std.testing.expect(l.capacity < 2 * 400 * 300);
}

test "T3002: fitList gives back a maximized buffer's slack and keeps a small one's" {
    var l: std.ArrayListUnmanaged(u32) = .empty;
    defer l.deinit(light_alloc);
    try fitList(&l, 1920 * 1080);
    for (l.items, 0..) |*p, i| p.* = @truncate(i);
    try fitList(&l, 1400 * 900);
    try std.testing.expectEqual(@as(usize, 1400 * 900), l.items.len);
    try std.testing.expect(l.capacity < 2 * 1400 * 900);
    // What stayed is what was there.
    try std.testing.expectEqual(@as(u32, 1234), l.items[1234]);
    // A small shrink keeps the room.
    try fitList(&l, 1000 * 1000);
    try fitList(&l, 999 * 1000);
    try std.testing.expect(l.capacity >= 1000 * 1000);
    try fitList(&l, 0);
    try std.testing.expectEqual(@as(usize, 0), l.capacity);
}

lights: [MAX_LIGHTS]LightCache = [_]LightCache{.{}} ** MAX_LIGHTS,
light_n: usize = 0,
/// The rings as their own layer over the desk (T2626), not drawn into
/// `comp`: on the compositor the focus glow's layers lie over the desk, and
/// a ring drawn into it sat under them. Changed only by `setLightsApart`.
lights_apart: bool = false,
/// That layer: premultiplied, `lights_w` x `lights_h` (0: not sent yet),
/// zero but where a ring lies; and the strips the last frame laid into it.
lights_px: std.ArrayListUnmanaged(u32) = .empty,
lights_w: i32 = 0,
lights_h: i32 = 0,
lights_laid: ?Memo.Rects = null,

desk: ?Desk = null,
/// What `desk` points into; kept at its largest size.
desk_buf: std.ArrayListUnmanaged(u32) = .empty,
desk_light: bool = false,
desk_variant: ?desk_palette.Variant = null,
/// Single-window mode's shade crossfade (T3183), set by the window for each
/// frame of it: the workspace that left's gradient laid over this one's at
/// `keep`/255 (`desk_fade.zig`). Null outside a fade. `desk_fade` is what
/// `desk` was last rendered with.
fade: ?Fade = null,
desk_fade: ?Fade = null,
/// Desks rendered with a fade laid on, ever (T3183's seam): a fade that
/// never reached the pixels reads 0 here however long its clock ran.
fade_desks: u32 = 0,
/// `ensureDesk`'s second small gradient, the old one, during a fade.
scratch_fade: std.ArrayListUnmanaged(u32) = .empty,
/// Bumped whenever `desk` is re-rendered, so a cache built from it (the
/// pane sidebar's, T1850) can tell it is stale without comparing pixels.
desk_gen: u32 = 0,
/// The canvas a window-edge drag paints on (T2577), zero outside one: the
/// desk and `comp` stay this size while the window moves under it, so a step
/// composes and uploads only the card edges that moved. See `liveResize`.
live: ?[2]i32 = null,
comp: ?Dib = null,
/// `comp` as a translucent window shows it (T1852); only ever created there.
out: ?Dib = null,
/// The opacity every pixel of `out` was last rebuilt at, from `comp` as it now
/// stands (T2541); null when some of it is not. A sink can take the whole of
/// `out` at any upload - a new surface does - so it may never hold stale rows.
out_synced: ?u8 = null,
/// The sections `comp` and `out` are created over (T2529).
comp_backing: Backing = .{},
out_backing: Backing = .{},
/// What `comp` was last composed from (T2448), so a paint asked for the same
/// picture blits it instead of composing it again. The window composes on
/// every layout pass AND on the `WM_PAINT` that pass's invalidation queues,
/// so under a glide every frame used to compose the same desk twice - each
/// a full-window software pass, 28 ms of a 62 ms glide frame in a debug
/// build.
memo: Memo = .{},
/// Paints served from the memo / composed, since the window last read them.
memo_hits: u32 = 0,
memo_misses: u32 = 0,
/// Of the misses, those that composed only the rectangle that changed (T2454).
memo_partial: u32 = 0,
/// Of the misses, those where a card itself had moved or changed (T2793):
/// what a glide that only moves cards riding whole must keep at zero. Never
/// reset by the window - read it as a difference.
memo_card_misses: u32 = 0,
/// Every compose's area in thousandths of the buffer, summed (T2793): a full
/// compose is 1000, a partial its rectangles'. Never reset - a difference.
composed_permille: u64 = 0,
/// Time spent composing and blitting, since the window last read them
/// (T2454): what a glide frame's desk costs, split where it can be cut.
compose_ns: u64 = 0,
blit_ns: u64 = 0,
/// The last `paint`'s phase boundaries on the QPC clock (T2732), for the
/// window's stack trace to split a slow desk paint with: entered, the canvas
/// ready, composed (or the memo hit), the names drawn and laid, returned. Zero where the
/// paint left before that phase.
last_stamps: struct { enter: i64 = 0, ready: i64 = 0, composed: i64 = 0, named: i64 = 0, done: i64 = 0, hit: bool = false, drawn: i64 = 0, area: i64 = 0, rects: u32 = 0 } = .{},
/// T2946: the rects the last partial compose covered, for the vacated
/// trace line; null after a whole compose or a memo hit.
last_rects: ?Memo.Rects = null,
/// What the partial composes covered, in thousandths of the buffer, summed.
partial_permille: u64 = 0,
/// `composePartial`'s buffers, kept between paints: the rectangle being
/// composed, and the desk under it for a glass strip's band.
scratch: std.ArrayListUnmanaged(u32) = .empty,
scratch_desk: std.ArrayListUnmanaged(u32) = .empty,
/// `ensureDesk`'s buffers, kept between desks (T2520): the gradient at a
/// quarter of the size, then the upscale's two widened rows and column taps.
/// A window-edge drag builds a desk on every step.
scratch_grad: std.ArrayListUnmanaged(u32) = .empty,
/// The size of the small gradient at the head of `scratch_grad`, which stays
/// valid until the next `ensureDesk` renders (and bumps `desk_gen`).
small_w: usize = 0,
small_h: usize = 0,
/// The desk at its glass copy's scale (T2947; the desk's own downscale since
/// T2955, `desk_palette.glassCopyDiv`), what glass panes' slices are cropped
/// from; built on first ask for each desk (`glass_copy_gen`).
glass_copy_buf: std.ArrayListUnmanaged(u32) = .empty,
glass_copy_gen: ?u32 = null,
/// Set by the window around a paint whose caller repaints only what moved
/// (a layout pass's or an animation's `GetDC` paint, T2454): a partial
/// compose then blits only what it composed, and the lights. Never set for
/// `WM_PAINT`, whose update region can reach anywhere.
blit_changed_only: bool = false,
/// What else such a paint blits (content-area pixels): the window's invalid
/// region at the time, which the caller validates afterwards - its own
/// rectangles (T2774), not their bounding box: three panes shrinking leave
/// three thin strips whose box is the whole desk, and that box sent the
/// paint, and the band paint after it, into a whole-desk blit.
also_blit: []const busy_light.Rect = &.{},
/// The storage `also_blit` points into.
also_buf: [ALSO_MAX]busy_light.Rect = undefined,
/// What the last paint put on the window when it was not the whole content
/// area (content-area pixels).
last_blit: ?Memo.Rects = null,
/// What the last compose changed, owed to the window again by the next paint
/// that blits only what changed (T2732): the paint that composed it may have
/// been clipped short of it - a layout pass's vacated-strip paint is clipped
/// to the box the panes left - so the band paint after it, a memo hit, puts
/// these out again rather than the whole desk - only what lies outside the
/// clip box when the paint names one (`clip_box`, T2950). `carry_full` is the same debt
/// for a whole-desk blit, which may have been clipped too.
carry: ?Memo.Rects = null,
carry_full: bool = false,
/// Set by the window around a paint whose DC it clipped short of the desk
/// (T2732: the vacated-strip paint), so what it blits stays owed.
clip_short: bool = false,
/// The box such a paint's DC was clipped to, in content-area pixels (T2950):
/// what it blitted inside the box reached the window, so only the rest stays
/// owed. Null keeps the whole blit owed, as before.
clip_box: ?busy_light.Rect = null,
/// The tucked strips' names, laid into `comp` for the blit and lifted off it
/// after (T2485), so a band and its name reach the window in the same
/// `BitBlt`. Drawn after it, as their own GDI pass, the window could be
/// composited in between - and was, for frames at a time, while the panes
/// reflowed under a resting drag: every blade showed its band with no name.
/// Set by the caller around one `paint`. On a translucent window they are
/// laid only for the sink, into `out` (T2541): `comp`'s coverage alpha is not
/// a byte GDI text keeps.
names: ?Names = null,
/// Whether the last `paint` laid `names` (the caller then draws none).
names_laid: bool = false,
/// This paint's names go into `out` as `toSink` sends it (T2541), at this
/// origin, rather than into `comp`; `liftNames` then has nothing to lift.
names_in_out: ?[2]i32 = null,
/// Where the composed pixels go instead of the window's DC (T2509): the
/// window's chrome composition host, carrying the desk as its bottom visual.
/// Set by the caller around one `paint` or `paintLightFrame`. On a translucent
/// window what it is sent is `out`, premultiplied (T2541). Nothing is
/// blitted while it is set.
sink: ?Sink = null,
names_saved: std.ArrayListUnmanaged(u32) = .empty,
/// `glowLayer`'s two pictures, lit and unlit; the first becomes the layer.
glow_px: std.ArrayListUnmanaged(u32) = .empty,
/// The layer being built; swapped with its card's kept one when done.
glow_spare: std.ArrayListUnmanaged(u32) = .empty,
/// The last layer built for each of up to two lit cards, and what it was
/// composed from (T2843), so the next build for that card reuses it.
glow_keep: [2]GlowKeep = .{ .{}, .{} },
glow_clock: u32 = 0,
/// What the last kept build changed (`GlowLayer.dirty`'s storage).
glow_dirty: Memo.Rects = .{ .w = 0, .h = 0 },
/// Whether the last frame build reused its card's kept layer.
glow_kept: bool = false,
/// Whether the last glow build read the unlit picture off `comp` rather than
/// composing it (T2843).
glow_unlit_comp: bool = false,
/// Tests: compose the unlit picture even when `comp` holds it.
glow_unlit_never_comp: bool = false,
/// Under the window's stack trace (T2843): what each piece of the last glow
/// layer cost to compose, lit and unlit, in QPC ticks, and its area.
glow_trace: bool = false,
glow_parts: [4]GlowPart = .{ .{}, .{}, .{}, .{} },
/// Bumped by every paint that composed anything (a memo miss), so a layer
/// built from the picture (`glowLayer`) can tell it may be stale.
compose_gen: u32 = 0,
/// The card style's shadow patch, built once for every compose of the style
/// rather than once a rectangle (T2454).
prepared: ?pane_elevation.Prepared = null,

/// Everything a compose reads besides the desk bitmap itself, held by value
/// and compared field by field: a byte compare of these structs would read
/// their padding, which is not the same twice.
const Memo = struct {
    const MAX_CARDS = 64;
    const MAX_STRIPS = 64;
    valid: bool = false,
    w: i32 = 0,
    h: i32 = 0,
    desk_gen: u32 = 0,
    cards: [MAX_CARDS]pane_elevation.Card = undefined,
    cards_len: usize = 0,
    strips: [MAX_STRIPS]pane_stack_strip.Band = undefined,
    strips_len: usize = 0,
    fill: color_math.Rgb = .{ .r = 0, .g = 0, .b = 0 },
    is_light: bool = false,
    scale: f32 = 0,
    glass: bool = false,
    glows: [2]pane_elevation.Glow = undefined,
    glows_len: usize = 0,
    bar: ?Bar = null,
    lights: [MAX_LIGHTS]LightGeometry = undefined,
    lights_len: usize = 0,

    /// What a light's ring is built from; its colour and head are applied
    /// over the composed pixels every paint, so they are not part of it.
    const LightGeometry = struct { key: usize, card: pane_elevation.Card, shape: busy_light.Shape };

    fn matches(
        m: *const Memo,
        w: i32,
        h: i32,
        desk_gen: u32,
        cards: []const pane_elevation.Card,
        strips: []const pane_stack_strip.Band,
        style: pane_elevation.CardStyle,
        bar: ?Bar,
        lights: []const Light,
    ) bool {
        if (!m.sameScene(w, h, desk_gen, cards, strips, style, bar)) return false;
        if (m.lights_len != @min(lights.len, MAX_LIGHTS)) return false;
        for (lights[0..m.lights_len], m.lights[0..m.lights_len]) |a, b| {
            if (a.key != b.key or !std.meta.eql(a.card, b.card) or !std.meta.eql(a.shape, b.shape)) return false;
        }
        return true;
    }

    /// `matches` without the lights: whether a compose of these inputs is
    /// the picture remembered, rings aside (T2843).
    fn sameScene(
        m: *const Memo,
        w: i32,
        h: i32,
        desk_gen: u32,
        cards: []const pane_elevation.Card,
        strips: []const pane_stack_strip.Band,
        style: pane_elevation.CardStyle,
        bar: ?Bar,
    ) bool {
        if (!m.valid or m.w != w or m.h != h or m.desk_gen != desk_gen) return false;
        if (m.cards_len != cards.len or m.strips_len != strips.len) return false;
        if (m.glows_len != style.glows.len) return false;
        if (!std.meta.eql(m.fill, style.fill) or m.is_light != style.is_light or
            m.scale != style.scale or m.glass != style.glass) return false;
        if (!std.meta.eql(m.bar, bar)) return false;
        for (cards, m.cards[0..m.cards_len]) |a, b| if (!std.meta.eql(a, b)) return false;
        for (strips, m.strips[0..m.strips_len]) |a, b| if (!std.meta.eql(a, b)) return false;
        for (style.glows, m.glows[0..m.glows_len]) |a, b| if (!std.meta.eql(a, b)) return false;
        return true;
    }

    /// Whether `cards` are the cards remembered (T2793).
    fn cardsMatch(m: *const Memo, cards: []const pane_elevation.Card) bool {
        if (!m.valid or m.cards_len != cards.len) return false;
        for (cards, m.cards[0..m.cards_len]) |a, b| if (!std.meta.eql(a, b)) return false;
        return true;
    }

    /// What a compose for these inputs has to redo over the one remembered
    /// (T2454): `.full` when anything the whole picture depends on changed
    /// (the size, the desk, the style, how many cards or strips there are) or
    /// the change covers most of it anyway; otherwise the rectangles - clipped
    /// to the buffer, possibly none - holding every pixel a moved card, strip,
    /// glow or bar changed. Lights are not composed and so are not part of it.
    const Partial = union(enum) { full, rects: Rects };

    fn dirty(
        m: *const Memo,
        w: i32,
        h: i32,
        desk_gen: u32,
        cards: []const pane_elevation.Card,
        strips: []const pane_stack_strip.Band,
        style: pane_elevation.CardStyle,
        bar: ?Bar,
    ) Partial {
        full_why = .none;
        full_permille = 0;
        if (!m.valid or m.w != w or m.h != h or m.desk_gen != desk_gen) {
            full_why = .canvas;
            return .full;
        }
        if (!std.meta.eql(m.fill, style.fill) or m.is_light != style.is_light or
            m.scale != style.scale or m.glass != style.glass)
        {
            full_why = .style;
            return .full;
        }
        const old = m.cards[0..m.cards_len];
        const old_strips = m.strips[0..m.strips_len];
        // A card or a strip that came or went (T2732): a fold's first glide
        // frame adds the folding card's strip, its last takes the card away.
        // More than one at once is a different grid, and composed whole.
        const card_extra = Extra.find(pane_elevation.Card, old, cards) orelse {
            full_why = .cards;
            return .full;
        };
        const strip_extra = Extra.find(pane_stack_strip.Band, old_strips, strips) orelse {
            full_why = .strips;
            return .full;
        };
        var out: Rects = .{ .w = w, .h = h };
        const reach = reachPx(style.scale);
        const ri = pane_elevation.radiusPx(style.scale);
        const inner = pane_elevation.edgeInnerPx(style.scale);
        const scene: Scene = .{
            .old_cards = old,
            .new_cards = cards,
            .old_strips = old_strips,
            .new_strips = strips,
            .old_bar = m.bar,
            .new_bar = bar,
            .pad = @max(reach, inner),
            .reach = reach,
            .glass = style.glass,
        };
        var ci = card_extra.pairs(old.len, cards.len);
        while (ci.next()) |p| switch (p) {
            .pair => |ab| if (!std.meta.eql(old[ab[0]], cards[ab[1]])) out.addCard(old[ab[0]], cards[ab[1]], ri, inner, reach, &scene),
            .old => |i| out.addAround(old[i].left, old[i].top, old[i].right, old[i].bottom, reach),
            .new => |i| out.addAround(cards[i].left, cards[i].top, cards[i].right, cards[i].bottom, reach),
        };
        var si = strip_extra.pairs(old_strips.len, strips.len);
        while (si.next()) |p| switch (p) {
            .pair => |ab| if (!std.meta.eql(old_strips[ab[0]], strips[ab[1]])) out.addStrip(old_strips[ab[0]], strips[ab[1]], ri, inner, reach),
            .old => |i| out.addAround(old_strips[i].tab.left, old_strips[i].tab.top, old_strips[i].tab.right, old_strips[i].tab.bottom, reach),
            .new => |i| out.addAround(strips[i].tab.left, strips[i].tab.top, strips[i].tab.right, strips[i].tab.bottom, reach),
        };
        const glows_same = m.glows_len == style.glows.len and for (style.glows, m.glows[0..m.glows_len]) |a, b| {
            if (!std.meta.eql(a, b)) break false;
        } else true;
        // A glow's level moves only the glow, which lies outside its card,
        // and the card's rim, a pixel or two inside its edge (T2370): thin
        // bands round the four edges and a square at each corner - not the
        // whole card. The fade steps this every frame, and redoing the two
        // cards whole cost ~4.4 ms of a 16 ms frame.
        if (!glows_same) {
            // Re-laying a band re-lays everything in it, so it need reach
            // only as far as the glow itself does.
            const glow_reach = pane_elevation.glowReachPx(style.scale) + 1;
            const rim_in = pane_elevation.rimInnerPx(style.scale) + 1;
            for (style.glows) |g| if (g.card < cards.len) {
                out.addGlowBands(cards[g.card], rim_in, ri + rim_in, glow_reach);
            };
            for (m.glows[0..m.glows_len]) |g| if (g.card < old.len) {
                out.addGlowBands(old[g.card], rim_in, ri + rim_in, glow_reach);
            };
        }
        if (!std.meta.eql(m.bar, bar)) {
            if (bar) |b| out.addAround(b.core.left, b.core.top, b.core.right, b.core.bottom, reach);
            if (m.bar) |b| out.addAround(b.core.left, b.core.top, b.core.right, b.core.bottom, reach);
        }
        // Past three quarters of the window, the scratch's two copies cost
        // more than composing in place saves.
        if (out.area() * 4 > @as(i64, w) * h * 3) {
            full_why = .area;
            full_permille = @intCast(@min(@divFloor(out.area() * 1000, @as(i64, w) * h), 65535));
            full_area_rects = out;
            return .full;
        }
        return .{ .rects = out };
    }

    /// How a remembered list became this one when it gained or lost at most
    /// one element (T2732). A compose lays each list in order and a pixel
    /// depends only on the elements whose reach covers it, so pairing the rest
    /// in order keeps every pixel outside the dirty rects what it was: the
    /// extra element is dirty whole, and each pair as `dirty` already treats
    /// it. Which element is the extra one is not known - its neighbours may
    /// have moved in the same frame - so it is the one that leaves the most
    /// pairs equal; any choice would be correct, this one is the cheapest.
    const Extra = struct {
        /// Which list holds the extra element, and where; `none` when the
        /// two are the same length.
        side: enum { none, old, new } = .none,
        at: usize = 0,

        fn find(comptime T: type, old: []const T, new: []const T) ?Extra {
            if (old.len == new.len) return .{};
            const long, const short, const side: @TypeOf(@as(Extra, .{}).side) = if (old.len > new.len)
                .{ old, new, .old }
            else
                .{ new, old, .new };
            if (long.len != short.len + 1) return null;
            var best: usize = 0;
            var best_eq: usize = 0;
            var best_look: usize = 0;
            for (0..long.len) |k| {
                var eq: usize = 0;
                // Then the pairs that only moved (T2941): a fold re-lays the
                // whole row on the tick a card goes, so no pair is equal, and
                // pairing a viewer's card with a terminal's makes both whole.
                var look: usize = 0;
                for (short, 0..) |s, j| {
                    const l = long[if (j < k) j else j + 1];
                    if (std.meta.eql(s, l)) eq += 1;
                    if (T == pane_elevation.Card) {
                        if (sameLook(s, l)) look += 1;
                    }
                }
                if (k == 0 or eq > best_eq or (eq == best_eq and look > best_look)) {
                    best = k;
                    best_eq = eq;
                    best_look = look;
                }
            }
            return .{ .side = side, .at = best };
        }

        const Step = union(enum) {
            /// Indices into the old list and the new one.
            pair: [2]usize,
            old: usize,
            new: usize,
        };

        const Iter = struct {
            e: Extra,
            n: usize,
            i: usize = 0,

            fn next(it: *Iter) ?Step {
                if (it.i >= it.n) return null;
                const i = it.i;
                it.i += 1;
                return switch (it.e.side) {
                    .none => .{ .pair = .{ i, i } },
                    .old => if (i == it.e.at) .{ .old = i } else .{ .pair = .{ i, if (i < it.e.at) i else i - 1 } },
                    .new => if (i == it.e.at) .{ .new = i } else .{ .pair = .{ if (i < it.e.at) i else i - 1, i } },
                };
            }
        };

        /// Every step, over the longer list.
        fn pairs(e: Extra, old_len: usize, new_len: usize) Iter {
            return .{ .e = e, .n = @max(old_len, new_len) };
        }
    };

    /// A few rectangles of a `w` x `h` buffer. They may overlap - each is
    /// composed whole, so a pixel two of them share is laid twice, the same
    /// both times - and two are merged only where their union costs little
    /// more than the pair.
    pub const Rects = struct {
        /// An edge that jumped is kept as up to six rects (T2941), and a fold
        /// re-lays a row of five cards in one tick.
        const MAX = 48;
        w: i32,
        h: i32,
        items: [MAX]busy_light.Rect = undefined,
        len: usize = 0,

        pub fn slice(self: *const Rects) []const busy_light.Rect {
            return self.items[0..self.len];
        }

        pub fn area(self: *const Rects) i64 {
            var a: i64 = 0;
            for (self.slice()) |r| a += areaOf(r);
            return a;
        }

        fn areaOf(r: busy_light.Rect) i64 {
            return @as(i64, r.right - r.left) * (r.bottom - r.top);
        }

        fn add(self: *Rects, l: i32, t: i32, rt: i32, bt: i32) void {
            var r: busy_light.Rect = .{
                .left = std.math.clamp(l, 0, self.w),
                .top = std.math.clamp(t, 0, self.h),
                .right = std.math.clamp(rt, 0, self.w),
                .bottom = std.math.clamp(bt, 0, self.h),
            };
            if (r.right <= r.left or r.bottom <= r.top) return;
            var i: usize = 0;
            while (i < self.len) {
                const o = self.items[i];
                const u = unite(o, r);
                if (areaOf(u) * 4 <= (areaOf(o) + areaOf(r)) * 5) {
                    r = u;
                    self.len -= 1;
                    self.items[i] = self.items[self.len];
                    i = 0;
                } else i += 1;
            }
            if (self.len == MAX) {
                for (self.slice()) |o| r = unite(o, r);
                self.len = 0;
            }
            self.items[self.len] = r;
            self.len += 1;
        }

        /// These rects less `box` (T2950): each one cut into the up to four
        /// pieces that lie outside it - what a paint clipped to `box` kept off.
        fn minus(self: *const Rects, box: busy_light.Rect) Rects {
            var out: Rects = .{ .w = self.w, .h = self.h };
            for (self.slice()) |r| {
                const il = @max(r.left, box.left);
                const it = @max(r.top, box.top);
                const ir = @min(r.right, box.right);
                const ib = @min(r.bottom, box.bottom);
                if (ir <= il or ib <= it) {
                    out.add(r.left, r.top, r.right, r.bottom);
                    continue;
                }
                out.add(r.left, r.top, r.right, it); // above
                out.add(r.left, ib, r.right, r.bottom); // below
                out.add(r.left, it, il, ib); // left
                out.add(ir, it, r.right, ib); // right
            }
            return out;
        }

        fn addAround(self: *Rects, l: i32, t: i32, rt: i32, bt: i32, reach: i32) void {
            if (rt <= l or bt <= t) return;
            self.add(l - reach, t - reach, rt + reach, bt + reach);
        }

        /// What card `a` becoming `b` changed. Everything a compose lays for
        /// a card is a function of the distance to its nearest edge, and of
        /// nothing else once the card is big enough to keep its whole corner
        /// radius and its shadow's corner patch: then an edge that moved
        /// changes only a band from `inner` inside it to `reach` outside it,
        /// where it was and where it is - and a shadow strength that changed,
        /// only such a band round all four, since the shadow lies outside the
        /// card or under its fill. Anything else - a smaller card, a colour, a
        /// head band, a sheet - is the whole card, both places.
        fn addCard(self: *Rects, a: pane_elevation.Card, b: pane_elevation.Card, ri: i32, inner: i32, reach: i32, scene: ?*const Scene) void {
            var same = a;
            same.left = b.left;
            same.top = b.top;
            same.right = b.right;
            same.bottom = b.bottom;
            same.shadow = b.shadow;
            // A sheet is only read on glass (`Card.sheet`, T2941): off it, a
            // pane losing focus thins a sheet nothing draws.
            if (scene) |sc| if (!sc.glass) {
                same.sheet = b.sheet;
            };
            const ok = std.meta.eql(same, b) and big(a.left, a.top, a.right, a.bottom, ri, reach) and
                big(b.left, b.top, b.right, b.bottom, ri, reach);
            if (!ok) {
                self.addAround(a.left, a.top, a.right, a.bottom, reach);
                self.addAround(b.left, b.top, b.right, b.bottom, reach);
                return;
            }
            self.addEdges(.{ a.left, a.top, a.right, a.bottom }, .{ b.left, b.top, b.right, b.bottom }, a.shadow != b.shadow, inner, reach, scene);
        }

        /// What a change of card `c`'s glow level changed (T2370): its glow,
        /// up to `reach` outside its edges, and its rim - within `side` inside
        /// a straight edge, and within `corner` (the radius and the rim) of
        /// both edges round a corner's arc. Four thin bands and four corner
        /// squares; on a card too small for them they overlap into the whole
        /// card, which is still right.
        fn addGlowBands(self: *Rects, c: pane_elevation.Card, side: i32, corner: i32, reach: i32) void {
            if (c.right <= c.left or c.bottom <= c.top) return;
            const l = c.left - reach;
            const t = c.top - reach;
            const rt = c.right + reach;
            const bt = c.bottom + reach;
            // Laid so no two overlap - each is composed whole, and the
            // fade composes them every frame: the top and bottom bands full
            // width, the sides between them, and each corner's square only
            // where those leave it.
            const it = c.top + side;
            const ib = c.bottom - side;
            self.add(l, t, rt, it);
            self.add(l, ib, rt, bt);
            self.add(l, it, c.left + side, ib);
            self.add(c.right - side, it, rt, ib);
            self.add(c.left + side, it, c.left + corner, c.top + corner);
            self.add(c.right - corner, it, c.right - side, c.top + corner);
            self.add(c.left + side, c.bottom - corner, c.left + corner, ib);
            self.add(c.right - corner, c.bottom - corner, c.right - side, ib);
        }

        /// What strip `a` becoming `b` changed. A card gliding into its strip
        /// (`band` false) lays only its blade shadow, outside its rect, so it
        /// is `addCard`'s case with the collapse for the shadow strength: the
        /// glide narrows the rect and deepens the shadow every frame. A strip
        /// at rest that changed is the whole strip, both places.
        fn addStrip(self: *Rects, a: pane_stack_strip.Band, b: pane_stack_strip.Band, ri: i32, inner: i32, reach: i32) void {
            const ta = a.tab;
            const tb = b.tab;
            // A blade shadow that went up or came down (T2796) is the
            // whole strip, both places.
            const ok = !a.band and !b.band and a.axis == b.axis and a.blade == b.blade and
                big(ta.left, ta.top, ta.right, ta.bottom, ri, reach) and big(tb.left, tb.top, tb.right, tb.bottom, ri, reach);
            if (!ok) {
                self.addAround(ta.left, ta.top, ta.right, ta.bottom, reach);
                self.addAround(tb.left, tb.top, tb.right, tb.bottom, reach);
                return;
            }
            self.addEdges(.{ ta.left, ta.top, ta.right, ta.bottom }, .{ tb.left, tb.top, tb.right, tb.bottom }, a.collapse != b.collapse or a.leads != b.leads, inner, reach, null);
        }

        /// Big enough that its corners and its shadow's corner patch are the
        /// full-size ones, and its ends never meet (`addCard`).
        fn big(l: i32, t: i32, rt: i32, bt: i32, ri: i32, reach: i32) bool {
            const min_side = 2 * (ri + reach + 2);
            return rt - l >= min_side and bt - t >= min_side;
        }

        /// The bands round the edges of `a` (left, top, right, bottom) that
        /// moved to `b`'s, or round all four when `all`: each from `inner`
        /// inside the edge (`pane_elevation.edgeInnerPx`) to `reach` outside
        /// it, either place.
        fn addEdges(self: *Rects, a: [4]i32, b: [4]i32, all: bool, inner: i32, reach: i32, scene: ?*const Scene) void {
            const l = @min(a[0], b[0]) - reach;
            const t = @min(a[1], b[1]) - reach;
            const rt = @max(a[2], b[2]) + reach;
            const bt = @max(a[3], b[3]) + reach;
            const keep = reach + inner;
            if (all or a[0] != b[0]) self.addBand(true, l, @max(a[0], b[0]) + inner, t, bt, keep, scene);
            if (all or a[2] != b[2]) self.addBand(true, @min(a[2], b[2]) - inner, rt, t, bt, keep, scene);
            if (all or a[1] != b[1]) self.addBand(false, t, @max(a[1], b[1]) + inner, l, rt, keep, scene);
            if (all or a[3] != b[3]) self.addBand(false, @min(a[3], b[3]) - inner, bt, l, rt, keep, scene);
        }

        /// One edge's band (T2941): `s0`..`s1` across the edge - along x for
        /// a left or right edge (`across_x`), along y otherwise - and `c0`..`c1`
        /// along it. A band is everything an edge moving from one end of it to
        /// the other could change, and that is only near where the edge WAS
        /// and where it IS (`keep` either side): the span it swept between
        /// changed only where it is not deep inside a card in both pictures.
        /// When a pane folds, the row re-lays at once and every card's edges
        /// jump hundreds of pixels; the swept spans then covered ~97% of a 4K
        /// desk, and the fold's tick composed it whole (4-5 ms of a 16.7 ms
        /// frame) to change the bands round the edges.
        fn addBand(self: *Rects, across_x: bool, s0: i32, s1: i32, c0: i32, c1: i32, keep: i32, scene: ?*const Scene) void {
            const rect = struct {
                fn f(ax: bool, a0: i32, a1: i32, b0: i32, b1: i32) busy_light.Rect {
                    return if (ax)
                        .{ .left = a0, .right = a1, .top = b0, .bottom = b1 }
                    else
                        .{ .left = b0, .right = b1, .top = a0, .bottom = a1 };
                }
            }.f;
            if (scene) |sc| if (s1 - s0 > 2 * keep) {
                const mid = rect(across_x, s0 + keep, s1 - keep, c0, c1);
                if (sc.stableCore(mid)) |core| {
                    const lo = rect(across_x, s0, s0 + keep, c0, c1);
                    const hi = rect(across_x, s1 - keep, s1, c0, c1);
                    self.add(lo.left, lo.top, lo.right, lo.bottom);
                    self.add(hi.left, hi.top, hi.right, hi.bottom);
                    // What is left of the middle round the core: above and
                    // below it the middle's full width, beside it its rows.
                    self.add(mid.left, mid.top, mid.right, core.top);
                    self.add(mid.left, core.bottom, mid.right, mid.bottom);
                    self.add(mid.left, core.top, core.left, core.bottom);
                    self.add(core.right, core.top, mid.right, core.bottom);
                    return;
                }
            };
            const r = rect(across_x, s0, s1, c0, c1);
            self.add(r.left, r.top, r.right, r.bottom);
        }

        fn unite(a: busy_light.Rect, b: busy_light.Rect) busy_light.Rect {
            return .{
                .left = @min(a.left, b.left),
                .top = @min(a.top, b.top),
                .right = @max(a.right, b.right),
                .bottom = @max(a.bottom, b.bottom),
            };
        }
    };

    /// Both pictures a partial compose goes between (T2941), for asking
    /// which pixels of an edge's swept span are the same in each.
    const Scene = struct {
        old_cards: []const pane_elevation.Card,
        new_cards: []const pane_elevation.Card,
        old_strips: []const pane_stack_strip.Band,
        new_strips: []const pane_stack_strip.Band,
        old_bar: ?Bar,
        new_bar: ?Bar,
        /// How deep inside a card a pixel is plain card: past its rim, its
        /// corners, and anything of its own or a neighbour's shadow or glow.
        pad: i32,
        reach: i32,
        glass: bool,

        /// The part of `m` that is the same in both pictures, or null when
        /// none can be shown to be. Such a pixel lies `pad` inside one card in
        /// each picture, the two cards look alike (everything but where they
        /// are), and nothing else - another card, a strip, the bar - reaches
        /// it in either. A compose then lays the same pixel there twice: the
        /// desk under it, and the card's fill or sheet over it, depend only on
        /// the pixel's place and the card's look.
        fn stableCore(sc: *const Scene, m: busy_light.Rect) ?busy_light.Rect {
            if (m.right <= m.left or m.bottom <= m.top) return null;
            const cx = m.left + @divFloor(m.right - m.left, 2);
            const cy = m.top + @divFloor(m.bottom - m.top, 2);
            const io = holder(sc.old_cards, cx, cy) orelse return null;
            const in = holder(sc.new_cards, cx, cy) orelse return null;
            const a = sc.old_cards[io];
            const b = sc.new_cards[in];
            // A sheet is only read on glass (`Card.sheet`).
            var a_look = a;
            if (!sc.glass) a_look.sheet = b.sheet;
            if (!sameLook(a_look, b)) return null;
            var core = m;
            shrinkTo(&core, a.left + sc.pad, a.top + sc.pad, a.right - sc.pad, a.bottom - sc.pad);
            shrinkTo(&core, b.left + sc.pad, b.top + sc.pad, b.right - sc.pad, b.bottom - sc.pad);
            if (core.right <= core.left or core.bottom <= core.top) return null;
            for (sc.old_cards, 0..) |c, i| if (i != io and sc.near(core, c.left, c.top, c.right, c.bottom)) return null;
            for (sc.new_cards, 0..) |c, i| if (i != in and sc.near(core, c.left, c.top, c.right, c.bottom)) return null;
            for (sc.old_strips) |s| if (sc.near(core, s.tab.left, s.tab.top, s.tab.right, s.tab.bottom)) return null;
            for (sc.new_strips) |s| if (sc.near(core, s.tab.left, s.tab.top, s.tab.right, s.tab.bottom)) return null;
            if (sc.old_bar) |br| if (sc.near(core, br.core.left, br.core.top, br.core.right, br.core.bottom)) return null;
            if (sc.new_bar) |br| if (sc.near(core, br.core.left, br.core.top, br.core.right, br.core.bottom)) return null;
            return core;
        }

        /// The one card holding pixel (`x`, `y`); null for none, or for more
        /// than one, whose overlap is no plain card.
        fn holder(cards: []const pane_elevation.Card, x: i32, y: i32) ?usize {
            var found: ?usize = null;
            for (cards, 0..) |c, i| {
                if (x < c.left or x >= c.right or y < c.top or y >= c.bottom) continue;
                if (found != null) return null;
                found = i;
            }
            return found;
        }

        /// Whether anything laid for an element with rect `l, t, rt, bt` can
        /// reach `core`.
        fn near(sc: *const Scene, core: busy_light.Rect, l: i32, t: i32, rt: i32, bt: i32) bool {
            if (rt <= l or bt <= t) return false;
            return l - sc.reach < core.right and rt + sc.reach > core.left and
                t - sc.reach < core.bottom and bt + sc.reach > core.top;
        }

        fn shrinkTo(r: *busy_light.Rect, l: i32, t: i32, rt: i32, bt: i32) void {
            r.left = @max(r.left, l);
            r.top = @max(r.top, t);
            r.right = @min(r.right, rt);
            r.bottom = @min(r.bottom, bt);
        }
    };

    /// Whether two cards look the same wherever they are (T2941): every field
    /// but the rect.
    fn sameLook(a: pane_elevation.Card, b: pane_elevation.Card) bool {
        var same = a;
        same.left = b.left;
        same.top = b.top;
        same.right = b.right;
        same.bottom = b.bottom;
        return std.meta.eql(same, b);
    }

    /// Remember a compose's inputs; one that does not fit leaves the memo
    /// invalid, so an oversized grid composes every time as it always did.
    fn store(
        m: *Memo,
        w: i32,
        h: i32,
        desk_gen: u32,
        cards: []const pane_elevation.Card,
        strips: []const pane_stack_strip.Band,
        style: pane_elevation.CardStyle,
        bar: ?Bar,
        lights: []const Light,
    ) void {
        m.valid = false;
        if (cards.len > MAX_CARDS or strips.len > MAX_STRIPS or style.glows.len > m.glows.len) return;
        m.w = w;
        m.h = h;
        m.desk_gen = desk_gen;
        @memcpy(m.cards[0..cards.len], cards);
        m.cards_len = cards.len;
        @memcpy(m.strips[0..strips.len], strips);
        m.strips_len = strips.len;
        m.fill = style.fill;
        m.is_light = style.is_light;
        m.scale = style.scale;
        m.glass = style.glass;
        @memcpy(m.glows[0..style.glows.len], style.glows);
        m.glows_len = style.glows.len;
        m.bar = bar;
        const nl = @min(lights.len, MAX_LIGHTS);
        for (lights[0..nl], 0..) |l, i| m.lights[i] = .{ .key = l.key, .card = l.card, .shape = l.shape };
        m.lights_len = nl;
        m.valid = true;
    }
};

/// The gradient alone, as the pane sidebar paints under itself (T1850): the
/// desk runs under the sidebar's column, and the sidebar is a child window
/// the window's own blit never reaches.
pub const Backdrop = struct {
    pixels: []const u32,
    w: i32,
    h: i32,
    gen: u32,
    /// The same desk at 1/`div` of its size (T2947, T2955), when asked for
    /// (`glassBackdrop`): it spans the whole of `w` x `h`, so desk pixel x
    /// sits at x * glass_copy.w / w in it, and a slice cropped from it is
    /// 1/`div` of its pane too. RGBA texels, not desk pixels
    /// (`desk_palette.deskToRgba`).
    glass_copy: ?GlassCopy = null,

    pub const GlassCopy = struct { pixels: []const u32, w: usize, h: usize, div: usize };

    /// The same desk from row `rows` down: the content area's slice when
    /// the desk also runs up under a glass title bar (T1886).
    pub fn below(self: Backdrop, rows: i32) ?Backdrop {
        if (rows <= 0) return self;
        if (rows >= self.h) return null;
        var out = self;
        out.pixels = self.pixels[@as(usize, @intCast(rows * self.w))..];
        out.h = self.h - rows;
        // Its rows no longer line up with the cut desk's; nobody below a
        // cut crops glass slices.
        out.glass_copy = null;
        return out;
    }
};

/// The desk for a `w` x `h` content area, rendering it if it is not cached.
/// The same bitmap the window's paint uses, so the two cannot disagree.
pub fn backdrop(self: *PaneDesk, area_w: i32, area_h: i32, is_light: bool, variant: ?desk_palette.Variant) ?Backdrop {
    if (area_w <= 0 or area_h <= 0) return null;
    const w, const h = self.canvas(area_w, area_h);
    const d = self.ensureDesk(w, h, is_light, variant) orelse return null;
    return .{ .pixels = d.pixels(), .w = d.w, .h = d.h, .gen = self.desk_gen };
}

/// The desk the last paint rendered, if there is one, rendering nothing
/// (T1923). A glass viewer reads its sheet's desk out of this at paint time;
/// asking `backdrop` from there could lay the desk out again for a size or a
/// light the window is not painting.
pub fn cached(self: *const PaneDesk) ?Backdrop {
    const d = self.desk orelse return null;
    return .{ .pixels = d.pixels(), .w = d.w, .h = d.h, .gen = self.desk_gen };
}

/// `backdrop` with its glass copy (T2947), for the glass panes' slices: a 4K
/// glide re-crops every moved pane's slice each tick, and read out of the full
/// desk that was ~0.35 ms - every slice row walking a whole 4K desk row for
/// one pixel in four. The copy is stretched from the same small gradient the
/// full desk is, once per desk, at that gradient's own scale (T2955: an eighth
/// at 4K, where a quarter sent each glide tick four times the bytes for no
/// more of the gradient), and kept as RGBA texels, so a slice is row copies
/// (`desk_palette.cropCopyRgba`) within a level of the full desk's.
pub fn glassBackdrop(self: *PaneDesk, area_w: i32, area_h: i32, is_light: bool, variant: ?desk_palette.Variant) ?Backdrop {
    var d = self.backdrop(area_w, area_h, is_light, variant) orelse return null;
    d.glass_copy = self.ensureGlassCopy(d);
    return d;
}

fn ensureGlassCopy(self: *PaneDesk, d: Backdrop) ?Backdrop.GlassCopy {
    const uw: usize = @intCast(d.w);
    const uh: usize = @intCast(d.h);
    const div = desk_palette.glassCopyDiv(uw, uh);
    const qw = desk_palette.glassCopySize(uw, div);
    const qh = desk_palette.glassCopySize(uh, div);
    if (self.glass_copy_gen == self.desk_gen and self.glass_copy_buf.items.len == qw * qh)
        return .{ .pixels = self.glass_copy_buf.items, .w = qw, .h = qh, .div = div };
    self.glass_copy_gen = null;
    const sw = self.small_w;
    const sh = self.small_h;
    // `ensureDesk` left the small gradient at the head of the scratch and
    // room for a desk-wide upscale behind it, which a narrower one fits.
    if (sw < 2 or sh < 2 or self.scratch_grad.items.len < sw * sh + 3 * qw) return null;
    fitList(&self.glass_copy_buf, qw * qh) catch return null;
    const small = self.scratch_grad.items[0 .. sw * sh];
    const rest = self.scratch_grad.items[sw * sh ..];
    desk_palette.upscaleDesk(self.glass_copy_buf.items, qw, qh, small, sw, sh, rest[0 .. 2 * qw], rest[2 * qw ..][0..qw]);
    // Kept as the slices' own texels, so a slice is a row copy.
    desk_palette.deskToRgba(self.glass_copy_buf.items);
    self.glass_copy_gen = self.desk_gen;
    return .{ .pixels = self.glass_copy_buf.items, .w = qw, .h = qh, .div = div };
}

/// A window-edge drag starts (`on`) or ends (T2577). In between, the desk is
/// painted on a canvas that does not follow the window: it starts as the desk
/// already cached, so the first step reuses it, and grows with headroom when
/// the window outgrows it. A new size used to be a whole new desk on every
/// step - the gradient rendered, every card composed, the whole bitmap
/// uploaded - about 4 ms of a 120 Hz frame's 8, so the panes' content landed a
/// compose after the frame. On the canvas a step is the memo's partial compose
/// of the edges that moved, and the visual's clip (or the window's DC) keeps
/// what lies past the window off screen. The gradient is laid out for the
/// canvas, so the window's first paint after the drag lays it out for the
/// window again: the caller invalidates the desk when it ends one.
pub fn liveResize(self: *PaneDesk, on: bool) void {
    self.live = if (!on or noCanvas()) null else if (self.desk) |d| .{ d.w, d.h } else .{ 0, 0 };
}

/// `GHOZTTY_DESK_NO_CANVAS`: every drag step lays the desk out for the
/// window, as before T2577 - the A/B control for its film.
fn noCanvas() bool {
    if (no_canvas_state) |v| return v;
    const v = std.process.hasNonEmptyEnvVarConstant("GHOZTTY_DESK_NO_CANVAS");
    no_canvas_state = v;
    return v;
}
var no_canvas_state: ?bool = null;

/// `GHOZTTY_DESK_KEEP_BUFFERS`: the desk's buffers and bitmaps keep their
/// largest size until the window closes, as before T3002 - the negative
/// control of `test\win32\maximize-restore-memory.ps1`.
pub fn keepBuffers() bool {
    if (keep_buffers_state) |v| return v;
    const v = std.process.hasNonEmptyEnvVarConstant("GHOZTTY_DESK_KEEP_BUFFERS");
    keep_buffers_state = v;
    return v;
}
var keep_buffers_state: ?bool = null;

/// The size the desk and `comp` take for a `w` x `h` content area: the area
/// itself, or under a window-edge drag the canvas (`liveResize`).
fn canvas(self: *PaneDesk, w: i32, h: i32) [2]i32 {
    const c = if (self.live) |*c| c else return .{ w, h };
    if (w > c[0]) c[0] = canvasGrow(w);
    if (h > c[1]) c[1] = canvasGrow(h);
    return c.*;
}

/// What a canvas grows to when the window outgrows it: past the window by an
/// eighth, so a drag outwards renders the desk again every few dozen steps
/// rather than on every one.
fn canvasGrow(px: i32) i32 {
    return px + @max(64, @divTrunc(px, 8));
}

pub fn deinit(self: *PaneDesk) void {
    for (&self.lights) |*c| c.px.deinit(light_alloc);
    self.scratch.deinit(light_alloc);
    self.scratch_desk.deinit(light_alloc);
    self.scratch_grad.deinit(light_alloc);
    self.scratch_fade.deinit(light_alloc);
    self.glass_copy_buf.deinit(light_alloc);
    self.names_saved.deinit(light_alloc);
    self.glow_px.deinit(light_alloc);
    self.glow_spare.deinit(light_alloc);
    for (&self.glow_keep) |*k| k.px.deinit(light_alloc);
    self.lights_px.deinit(light_alloc);
    if (self.prepared) |*p| p.deinit();
    self.desk_buf.deinit(light_alloc);
    if (self.comp) |c| c.destroy();
    if (self.out) |o| o.destroy();
    self.comp_backing.deinit();
    self.out_backing.deinit();
    // Keep counting across a reset, so no later desk reuses a generation a
    // sidebar cache may still hold.
    self.* = .{ .desk_gen = self.desk_gen +% 1, .compose_gen = self.compose_gen +% 1 };
}

/// Paint the desk and `cards` (in content-area pixels, i.e. relative to
/// `origin_x`/`origin_y`) into `hdc` over a `w` x `h` content area.
/// The desk's own lines ride the resize trace's ring (T2600), so they keep
/// their place among the pass's stamps and cost what a stamp costs.
fn resizeTraceOn() bool {
    return resize_trace.on();
}

fn qpcFreq() i64 {
    var f: i64 = 0;
    _ = w32.QueryPerformanceFrequency(&f);
    return @max(f, 1);
}

/// Why the last `Memo.dirty` answered `.full` (T2941), for the stack trace:
/// which input forced a whole compose, and for `.area` how much of the desk
/// the rects covered, in thousandths.
pub const FullWhy = enum(u8) { none, canvas, style, cards, strips, area };
pub var full_why: FullWhy = .none;
pub var full_permille: u16 = 0;
/// For `.area`, the rects that covered it (T4026): the compose goes whole,
/// but every pixel outside them is still the one `comp` held, so the sink is
/// sent only these.
var full_area_rects: Memo.Rects = .{ .w = 0, .h = 0 };

/// Whether a sink upload of `rects` beats sending the whole desk (T4026).
/// The surface keeps its pixels, so the cost is the pixels sent, at about
/// 0.66 ns each at 4K: a 755-permille compose sent whole was 5.0 ms where its
/// rects were 3.8. Past nine tenths the rects' overlap and per-rect draws eat
/// what is left, and the whole desk goes. (A window blit keeps the 3/4 rule:
/// there every rect can wait on DWM, T3953.)
fn sinkTakesRects(rects: *const Memo.Rects, w: i32, h: i32) bool {
    return rects.area() * 10 <= @as(i64, w) * h * 9;
}

var whole_shared_off_state: ?bool = null;

/// `GHOZTTY_DESK_WHOLE_SERIAL=1` composes a whole desk on the UI thread alone,
/// as before T4024, for an A/B film of the shared one.
fn wholeSharedOff() bool {
    if (whole_shared_off_state == null)
        whole_shared_off_state = std.process.hasNonEmptyEnvVarConstant("GHOZTTY_DESK_WHOLE_SERIAL");
    return whole_shared_off_state.?;
}

/// More rectangles than this in the window's invalid region and it goes in
/// as its bounding box, as it did before T2774.
pub const ALSO_MAX = 16;

/// The window's invalid region as `also_blit` rects in content-area pixels
/// (T2774): its own rectangles, shifted by `-dx, -dy`, merged where their
/// union costs little more than the pair (`Memo.Rects.add`'s rule: a card's
/// rounded corner is a rect per scanline); with no rects (the region could
/// not be read), the one bounding `box`. When more than `out` holds are
/// left apart, everything is united into one. `R` is any rect with left/
/// top/right/bottom (the region data's `RECT`). Returns how many went into
/// `out`.
pub fn alsoFromRegion(comptime R: type, out: []busy_light.Rect, rects: []const R, box: R, dx: i32, dy: i32) usize {
    if (out.len == 0) return 0;
    const H = struct {
        fn areaOf(r: busy_light.Rect) i64 {
            return @as(i64, r.right - r.left) * (r.bottom - r.top);
        }
        fn join(a: busy_light.Rect, b: busy_light.Rect) busy_light.Rect {
            return .{ .left = @min(a.left, b.left), .top = @min(a.top, b.top), .right = @max(a.right, b.right), .bottom = @max(a.bottom, b.bottom) };
        }
    };
    if (rects.len == 0) {
        if (box.right <= box.left or box.bottom <= box.top) return 0;
        out[0] = .{ .left = box.left - dx, .top = box.top - dy, .right = box.right - dx, .bottom = box.bottom - dy };
        return 1;
    }
    var n: usize = 0;
    for (rects) |q| {
        if (q.right <= q.left or q.bottom <= q.top) continue;
        var r: busy_light.Rect = .{ .left = q.left - dx, .top = q.top - dy, .right = q.right - dx, .bottom = q.bottom - dy };
        var i: usize = 0;
        while (i < n) {
            const u = H.join(out[i], r);
            if (H.areaOf(u) * 4 <= (H.areaOf(out[i]) + H.areaOf(r)) * 5) {
                r = u;
                n -= 1;
                out[i] = out[n];
                i = 0;
            } else i += 1;
        }
        if (n == out.len) {
            // Full: merge the pair, `r` among them, whose union adds the
            // fewest pixels. A rounded corner's scanline rects sit at
            // different x, so the cost rule above keeps them apart, and
            // uniting everything made three thin strips the whole desk.
            var best_i: usize = 0;
            var best_j: usize = n; // n: `r`
            var best: i64 = std.math.maxInt(i64);
            for (0..n) |a| {
                const with_r = H.areaOf(H.join(out[a], r)) - H.areaOf(out[a]) - H.areaOf(r);
                if (with_r < best) {
                    best = with_r;
                    best_i = a;
                    best_j = n;
                }
                for (a + 1..n) |b| {
                    const c = H.areaOf(H.join(out[a], out[b])) - H.areaOf(out[a]) - H.areaOf(out[b]);
                    if (c < best) {
                        best = c;
                        best_i = a;
                        best_j = b;
                    }
                }
            }
            if (best_j == n) {
                out[best_i] = H.join(out[best_i], r);
                continue;
            }
            out[best_i] = H.join(out[best_i], out[best_j]);
            out[best_j] = r;
            continue;
        }
        out[n] = r;
        n += 1;
    }
    return n;
}

test "alsoFromRegion keeps a region's strips apart and falls back to its box" {
    const testing = std.testing;
    const R = struct { left: i32, top: i32, right: i32, bottom: i32 };
    var out: [3]busy_light.Rect = undefined;
    const box: R = .{ .left = 0, .top = 20, .right = 1100, .bottom = 790 };
    // Three panes shrinking: three thin strips, not the desk they span.
    const strips = [_]R{
        .{ .left = 300, .top = 20, .right = 310, .bottom = 790 },
        .{ .left = 700, .top = 20, .right = 710, .bottom = 790 },
        .{ .left = 1090, .top = 20, .right = 1100, .bottom = 790 },
    };
    try testing.expectEqual(@as(usize, 3), alsoFromRegion(R, &out, &strips, box, 10, 20));
    try testing.expectEqual(busy_light.Rect{ .left = 290, .top = 0, .right = 300, .bottom = 770 }, out[0]);
    try testing.expectEqual(busy_light.Rect{ .left = 1080, .top = 0, .right = 1090, .bottom = 770 }, out[2]);
    // More apart than `out` holds: the two nearest are merged, not all three.
    var two: [2]busy_light.Rect = undefined;
    try testing.expectEqual(@as(usize, 2), alsoFromRegion(R, &two, &strips, box, 10, 20));
    try testing.expectEqual(busy_light.Rect{ .left = 290, .top = 0, .right = 300, .bottom = 770 }, two[0]);
    try testing.expectEqual(busy_light.Rect{ .left = 690, .top = 0, .right = 1090, .bottom = 770 }, two[1]);
    // The measured shape (row3 grow, T2774): the chrome band and two vacated
    // card edges, each a curved 2-5 px strip that is a rect per scanline at
    // its corners - 35 rects. It must stay a few thin rects, not the desk.
    var edge: [35]R = undefined;
    edge[0] = .{ .left = 0, .top = 0, .right = 1272, .bottom = 40 };
    for (0..17) |k| {
        const y: i32 = @intCast(k);
        const inset: i32 = @max(0, 13 - y);
        edge[1 + 2 * k] = .{ .left = 391 + inset, .top = 54 + y, .right = 393 + inset, .bottom = 55 + y };
        edge[2 + 2 * k] = .{ .left = 689 + inset, .top = 54 + y, .right = 694 + inset, .bottom = 55 + y };
    }
    edge[33] = .{ .left = 391, .top = 71, .right = 393, .bottom = 764 };
    edge[34] = .{ .left = 689, .top = 71, .right = 694, .bottom = 764 };
    var got: [ALSO_MAX]busy_light.Rect = undefined;
    const ng = alsoFromRegion(R, &got, &edge, .{ .left = 0, .top = 0, .right = 1272, .bottom = 777 }, 0, 0);
    var total: i64 = 0;
    for (got[0..ng]) |g| total += @as(i64, g.right - g.left) * (g.bottom - g.top);
    try testing.expect(ng <= ALSO_MAX);
    // Band 50880 px plus two strips of at most ~20 x 723 each.
    try testing.expect(total < 80_000);
    // A rounded corner's rect per scanline, stepping in: one rect again.
    var corner: [12]R = undefined;
    for (&corner, 0..) |*c, k| {
        const y: i32 = @intCast(k);
        c.* = .{ .left = 300 + @divTrunc(12 - y, 4), .top = 20 + y, .right = 310, .bottom = 21 + y };
    }
    try testing.expectEqual(@as(usize, 1), alsoFromRegion(R, &out, &corner, box, 0, 0));
    try testing.expectEqual(busy_light.Rect{ .left = 300, .top = 20, .right = 310, .bottom = 32 }, out[0]);
    // No rects read (the region data failed): the box too; an empty box is nothing.
    try testing.expectEqual(@as(usize, 1), alsoFromRegion(R, &out, &.{}, box, 0, 0));
    try testing.expectEqual(@as(usize, 0), alsoFromRegion(R, &out, &.{}, R{ .left = 0, .top = 0, .right = 0, .bottom = 0 }, 0, 0));
}

pub fn paint(
    self: *PaneDesk,
    hdc: w32.HDC,
    origin_x: i32,
    origin_y: i32,
    area_w: i32,
    area_h: i32,
    cards: []const pane_elevation.Card,
    /// The strips of the panes tucked into a stack (T2121), bottom first:
    /// laid on the desk with their leading corners rounded like a card's,
    /// each after its blade shadow (T2307) - and a card gliding into or out
    /// of its strip as its shadow alone, at its place in that order.
    strips: []const pane_stack_strip.Band,
    style: pane_elevation.CardStyle,
    variant: ?desk_palette.Variant,
    lights: []const Light,
    head: f32,
    /// The one gutter bar on show, if any (T2253): over the desk and the
    /// strips, under the lights.
    bar: ?Bar,
    /// `background-opacity` as a byte when the window is translucent, null
    /// when it is opaque (T1852).
    opacity: ?u8,
) void {
    self.names_laid = false;
    // An opaque paint composes `comp` without `out` following it.
    if (opacity == null) self.out_synced = null;
    if (area_w <= 0 or area_h <= 0) return;
    const w, const h = self.canvas(area_w, area_h);
    var tq0: i64 = 0;
    _ = w32.QueryPerformanceCounter(&tq0);
    self.last_stamps = .{ .enter = tq0 };
    self.last_rects = null;
    defer _ = w32.QueryPerformanceCounter(&self.last_stamps.done);
    const desk = self.ensureDesk(w, h, style.is_light, variant) orelse return;
    var tq1: i64 = 0;
    _ = w32.QueryPerformanceCounter(&tq1);
    const fresh = self.comp == null or self.comp.?.w != w or self.comp.?.h != h;
    const comp = self.ensureComp(w, h) orelse return;
    var tq2: i64 = 0;
    _ = w32.QueryPerformanceCounter(&tq2);
    // The rest, split (T2529): the compose itself, then the lights, then the
    // names laid for the blit; what is left after that is the blit.
    var tq_compose: i64 = tq2;
    var tq_lights: i64 = tq2;
    var tq_names: i64 = tq2;
    self.last_stamps.ready = tq2;
    // A new size is a whole new desk (T2516): what each part of that costs, on
    // every window-resize step, under `GHOZTTY_RESIZE_TRACE`; and on the canvas
    // of a live one (T2577), what a step costs that is not.
    defer if ((fresh or self.live != null) and resizeTraceOn()) {
        var tq3: i64 = 0;
        _ = w32.QueryPerformanceCounter(&tq3);
        const f = qpcFreq();
        resize_trace.line("desk trace desk_us={d} comp_us={d} rest_us={d} compose_us={d} lights_us={d} names_us={d} blit_us={d}", .{
            @divTrunc((tq1 - tq0) * 1_000_000, f),
            @divTrunc((tq2 - tq1) * 1_000_000, f),
            @divTrunc((tq3 - tq2) * 1_000_000, f),
            @divTrunc((tq_compose - tq2) * 1_000_000, f),
            @divTrunc((tq_lights - tq_compose) * 1_000_000, f),
            @divTrunc((tq_names - tq_lights) * 1_000_000, f),
            @divTrunc((tq3 - tq_names) * 1_000_000, f),
        });
    };
    // The same picture as last time (T2448): the lights' rings are re-drawn
    // over their cached bases at this paint's head, and the composed pixels
    // under them are already right.
    if (!fresh and self.memo.matches(w, h, self.desk_gen, cards, strips, style, bar, lights)) {
        self.memo_hits +|= 1;
        for (self.lights[0..self.light_n], lights[0..self.light_n]) |*c, l| {
            c.color = l.color;
            if (!self.lights_apart) busy_light.apply(comp.pixels(), c.px.items, c.shape, c.color, head);
        }
        self.last_stamps.hit = true;
        _ = w32.QueryPerformanceCounter(&self.last_stamps.composed);
        self.last_blit = null;
        const laid = self.layNames(comp, origin_x, origin_y, opacity);
        defer if (laid) self.liftNames(comp);
        _ = w32.QueryPerformanceCounter(&self.last_stamps.named);
        // A surface keeps its pixels, so only what moved goes up: the rings
        // and the names (T2509).
        if (self.sink) |s| {
            var up: Memo.Rects = .{ .w = w, .h = h };
            // Rings on their own layer (T2626) leave the desk as it was.
            if (!self.lights_apart) self.addLightStrips(&up, comp);
            if (laid) for (self.names.?.rects) |r| up.add(r.left, r.top, r.right, r.bottom);
            // A sink with none of the picture takes all of it (T4640).
            const send: ?[]const busy_light.Rect = if (s.blank) null else up.slice();
            if (self.lights_apart) {
                if (up.len > 0 or s.blank) self.toSink(s, comp, send, opacity);
                return self.sendLights(s, w, h, head);
            }
            return self.toSink(s, comp, send, opacity);
        }
        // The window kept what the last paints put there (T2732): a paint
        // that blits only what changed owes it the rings, the names, its
        // invalid box, and whatever the last compose changed - not the whole
        // desk again, which a layout pass's band paint used to blit on every
        // glide tick (~0.9 ms of a 8.3 ms period at 120 Hz).
        if (self.blit_changed_only) {
            if (self.owedRects(w, h)) |owed| {
                var sh = owed;
                self.addLightStrips(&sh, comp);
                for (self.also_blit) |r| sh.add(r.left, r.top, r.right, r.bottom);
                if (laid) for (self.names.?.rects) |r| sh.add(r.left, r.top, r.right, r.bottom);
                if (sh.area() * 4 <= @as(i64, w) * h * 3) {
                    var timer2 = std.time.Timer.start() catch null;
                    self.blitShown(hdc, origin_x, origin_y, comp, desk, opacity, sh.slice());
                    if (timer2) |*t| self.blit_ns +|= t.read();
                    self.last_blit = sh;
                    self.settleDebt(false, &sh);
                    return;
                }
            }
        }
        self.timedBlit(hdc, origin_x, origin_y, w, h, comp, desk, opacity);
        self.settleDebt(false, null);
        return;
    }
    self.memo_misses +|= 1;
    if (fresh or !self.memo.cardsMatch(cards)) self.memo_card_misses +%= 1;
    self.compose_gen +%= 1;
    var timer = std.time.Timer.start() catch null;
    // Only the cards, strips or bar that moved (T2454): what lies outside
    // their reach is the picture `comp` already holds, so the desk is copied
    // and the cards laid again over just that rectangle. A divider glide moves
    // the two cards beside it, not the whole row.
    if (fresh) full_why = .canvas;
    const partial = if (!fresh) self.memo.dirty(w, h, self.desk_gen, cards, strips, style, bar) else .full;
    const prep = self.preparedFor(style);
    const done = switch (partial) {
        .full => false,
        .rects => |r| self.composePartial(comp, desk, r.slice(), cards, strips, style, bar, prep),
    };
    if (done) self.partial_permille +|= @intCast(@divFloor(partial.rects.area() * 1000, @as(i64, w) * h));
    // T2946: what this compose covered, for the vacated trace line.
    self.last_stamps.area = if (done) partial.rects.area() else @as(i64, w) * h;
    self.last_stamps.rects = if (done) @intCast(partial.rects.len) else 0;
    self.last_rects = if (done) partial.rects else null;
    self.composed_permille +%= if (done) @intCast(@divFloor(partial.rects.area() * 1000, @as(i64, w) * h)) else 1000;
    if (done) self.memo_partial +|= 1 else if (!composeWholeShared(comp.pixels(), desk.pixels(), @intCast(w), @intCast(h), cards, strips, style, bar, prep, if (wholeSharedOff()) .none else .auto))
        compose(comp.pixels(), desk.pixels(), @intCast(w), @intCast(h), cards, strips, style, bar, prep);
    _ = w32.QueryPerformanceCounter(&tq_compose);
    // What changed on the window, for a paint that blits only that: the
    // rectangles composed, and every light's ring before and after - one
    // going out was just lifted off `comp`, and every ring moves anyway.
    var shown: ?Memo.Rects = if (done and (self.blit_changed_only or self.sink != null))
        partial.rects
    else if (!done and !fresh and self.sink != null and full_why == .area and full_area_rects.w == w and full_area_rects.h == h)
        // Composed whole for the area alone (T4026): the sink still needs
        // only the rects that covered it.
        full_area_rects
    else
        null;
    if (shown) |*sh| if (!self.lights_apart) self.addLightStrips(sh, comp);
    self.syncLights(comp, lights, style.scale);
    if (!self.lights_apart) for (self.lights[0..self.light_n]) |*c| busy_light.apply(comp.pixels(), c.px.items, c.shape, c.color, head);
    self.memo.store(w, h, self.desk_gen, cards, strips, style, bar, lights);
    if (timer) |*t| self.compose_ns +|= t.read();
    _ = w32.QueryPerformanceCounter(&tq_lights);
    self.last_blit = null;
    const laid = self.layNames(comp, origin_x, origin_y, opacity);
    defer if (laid) self.liftNames(comp);
    _ = w32.QueryPerformanceCounter(&tq_names);
    self.last_stamps.composed = tq_lights;
    self.last_stamps.named = tq_names;
    // The composition surface (T2509) takes what changed; the window's
    // invalid box is GDI's business and none of its.
    if (self.sink) |s| {
        // The rings' layer goes up after the desk (T2626).
        defer if (self.lights_apart) self.sendLights(s, w, h, head);
        if (shown) |*sh| {
            if (!self.lights_apart) self.addLightStrips(sh, comp);
            if (laid) for (self.names.?.rects) |r| sh.add(r.left, r.top, r.right, r.bottom);
            if (sinkTakesRects(sh, w, h)) return self.toSink(s, comp, sh.slice(), opacity);
        }
        return self.toSink(s, comp, null, opacity);
    }
    if (shown) |*sh| {
        // And whatever an earlier paint was clipped short of (T2732).
        if (self.owedRects(w, h)) |owed| {
            for (owed.slice()) |r| sh.add(r.left, r.top, r.right, r.bottom);
            self.addLightStrips(sh, comp);
            for (self.also_blit) |r| sh.add(r.left, r.top, r.right, r.bottom);
            // Every name goes out with this paint: the window draws none itself.
            if (laid) for (self.names.?.rects) |r| sh.add(r.left, r.top, r.right, r.bottom);
            if (sh.area() * 4 <= @as(i64, w) * h * 3) {
                var timer2 = std.time.Timer.start() catch null;
                self.blitShown(hdc, origin_x, origin_y, comp, desk, opacity, sh.slice());
                if (timer2) |*t| self.blit_ns +|= t.read();
                self.last_blit = sh.*;
                self.settleDebt(true, sh);
                return;
            }
        }
    }
    self.timedBlit(hdc, origin_x, origin_y, w, h, comp, desk, opacity);
    self.settleDebt(true, null);
}

/// What an earlier paint owes the window (T2732), as rects to blit; null when
/// it owes the whole desk (a clipped whole blit, or a canvas that changed size).
fn owedRects(self: *const PaneDesk, w: i32, h: i32) ?Memo.Rects {
    if (self.carry_full) return null;
    const c = self.carry orelse return .{ .w = w, .h = h };
    if (c.w != w or c.h != h) return null;
    return c;
}

/// After a blit of `blitted` (null: the whole desk), record what this paint
/// may have kept off the window (T2732):
/// - a paint that blits only what changed through a DC that reaches the
///   whole desk (a layout pass's band paint) put out everything owed - its
///   `blitted` included it - so nothing is owed after it;
/// - one the window clipped short (`clip_short`: the vacated-strip paint, to
///   the box the panes left) owes what it blitted;
/// - any other paint (`WM_PAINT`, clipped to its update region) owes the
///   whole desk if it composed a new picture, and leaves the debt as it was
///   if it did not.
fn settleDebt(self: *PaneDesk, composed: bool, blitted: ?*const Memo.Rects) void {
    if (self.blit_changed_only and !self.clip_short) {
        self.carry = null;
        self.carry_full = false;
        return;
    }
    if (self.blit_changed_only) {
        if (blitted) |b| self.carry = if (self.clip_box) |cb| b.minus(cb) else b.* else {
            self.carry = null;
            self.carry_full = true;
        }
        return;
    }
    if (composed) {
        self.carry = null;
        self.carry_full = true;
    }
}

/// The strips every cached light's ring lies in, built for `comp`'s size.
fn addLightStrips(self: *const PaneDesk, rects: *Memo.Rects, comp: Dib) void {
    for (self.lights[0..self.light_n]) |*c| {
        if (c.w != comp.w or c.h != comp.h) continue;
        for (busy_light.strips(c.card, c.shape, c.scale, comp.w, comp.h)) |r| rects.add(r.left, r.top, r.right, r.bottom);
    }
}

/// A paint's changed rects go to the window as ONE blit of their bounding
/// box, clipped to their union, not one `StretchDIBits` each (T3953). Every
/// window blit can wait on the redirected surface while DWM is behind, and
/// the wait is per call: a slow 4K fold-glide tick was 11-17 blits, several
/// of them blocking 5-7 ms on ~0.1 ms of CPU. Same ReleaseFast build,
/// interleaved 4K A/B (temp\t3953-ab-*.txt): merged 10 of 10 drags with no
/// tick over 16.7 ms (max 14.4), per rect 9 of 10 with 1-3 (max 19.3); mean
/// tick 4.31 vs 4.57 ms. `GHOZTTY_DESK_BLIT_SPLIT` blits rect by rect again,
/// the A/B control.
fn blitMerge() bool {
    if (blit_merge_state) |v| return v;
    const v = !std.process.hasNonEmptyEnvVarConstant("GHOZTTY_DESK_BLIT_SPLIT");
    blit_merge_state = v;
    return v;
}
var blit_merge_state: ?bool = null;

/// `rects` of `comp` as one clipped blit (`blitMerge`). False when there is
/// nothing to merge or the clip could not be built, and the caller blits
/// rect by rect.
fn blitMerged(hdc: w32.HDC, origin_x: i32, origin_y: i32, comp: Dib, rects: []const busy_light.Rect) bool {
    var box: ?busy_light.Rect = null;
    var n: usize = 0;
    for (rects) |r| {
        const c = clipTo(r, comp.w, comp.h) orelse continue;
        n += 1;
        box = if (box) |b| .{
            .left = @min(b.left, c.left),
            .top = @min(b.top, c.top),
            .right = @max(b.right, c.right),
            .bottom = @max(b.bottom, c.bottom),
        } else c;
    }
    const bb = box orelse return true;
    if (n < 2) return false;
    // The clip is in device units: the rects' place in the DC plus its
    // viewport origin.
    var vp: w32.POINT = .{ .x = 0, .y = 0 };
    _ = w32.GetViewportOrgEx(hdc, &vp);
    const dx = origin_x + vp.x;
    const dy = origin_y + vp.y;
    const rgn = w32.CreateRectRgn(0, 0, 0, 0) orelse return false;
    defer _ = w32.DeleteObject(rgn);
    const one = w32.CreateRectRgn(0, 0, 0, 0) orelse return false;
    defer _ = w32.DeleteObject(one);
    for (rects) |r| {
        const c = clipTo(r, comp.w, comp.h) orelse continue;
        _ = w32.SetRectRgn(one, c.left + dx, c.top + dy, c.right + dx, c.bottom + dy);
        if (w32.CombineRgn(rgn, rgn, one, w32.RGN_OR) == 0) return false;
    }
    const saved = w32.SaveDC(hdc);
    if (saved == 0) return false;
    defer _ = w32.RestoreDC(hdc, saved);
    if (w32.ExtSelectClipRgn(hdc, rgn, w32.RGN_AND) == 0) return false;
    blitPixels(hdc, origin_x, origin_y, comp, bb);
    return true;
}

/// `rects` of `comp` onto the window, through `out` on a translucent one
/// (T2454). There every rect is rebuilt into `out` first and this paint's
/// names laid on them once (T2496: the callers put the names' rects among
/// `rects`), and only then does anything go to the window.
fn blitShown(self: *PaneDesk, hdc: w32.HDC, origin_x: i32, origin_y: i32, comp: Dib, desk: Desk, opacity: ?u8, rects: []const busy_light.Rect) void {
    const o = opacity orelse {
        if (blitMerge() and blitMerged(hdc, origin_x, origin_y, comp, rects)) return;
        for (rects) |r| {
            if (r.right <= r.left or r.bottom <= r.top) continue;
            blitPixels(hdc, origin_x, origin_y, comp, r);
        }
        return;
    };
    const out = self.ensureOut(comp.w, comp.h) orelse return;
    const cw: usize = @intCast(comp.w);
    for (rects) |r| {
        const c = clipTo(r, comp.w, comp.h) orelse continue;
        var y = c.top;
        while (y < c.bottom) : (y += 1) {
            const a: usize = @as(usize, @intCast(y)) * cw + @as(usize, @intCast(c.left));
            const b: usize = a + @as(usize, @intCast(c.right - c.left));
            desk_palette.translucentSpan(out.pixels()[a..b], comp.pixels()[a..b], desk.pixels()[a..b], o);
        }
    }
    if (self.names_in_out) |org| self.layNamesOut(out, org[0], org[1]);
    for (rects) |r| {
        const c = clipTo(r, comp.w, comp.h) orelse continue;
        const lap = stall_probe.blitBegin(.bitblt, c.right - c.left, c.bottom - c.top);
        defer lap.end();
        _ = w32.BitBlt(hdc, origin_x + c.left, origin_y + c.top, c.right - c.left, c.bottom - c.top, out.dc, c.left, c.top, w32.SRCCOPY);
    }
}

/// `comp`, or `rects` of it, to the sink, timed as the blit it replaces.
/// On a translucent window (T2541) the sink is sent `out` instead: just the
/// pixels it is sent re-premultiplied over the desk at `opacity`, the way
/// `blitRect` does for the window, and this paint's names laid on them.
fn toSink(self: *PaneDesk, s: Sink, comp: Dib, rects: ?[]const busy_light.Rect, opacity: ?u8) void {
    var timer = std.time.Timer.start() catch null;
    defer if (timer) |*t| {
        self.blit_ns +|= t.read();
    };
    // Whatever GDI drew into `comp` (the names) is in the pixels first.
    _ = w32.GdiFlush();
    const o = opacity orelse return s.upload(s.ctx, comp.pixels(), comp.w, comp.h, rects);
    const desk = self.desk orelse return;
    if (desk.w != comp.w or desk.h != comp.h) return;
    const out = self.ensureOut(comp.w, comp.h) orelse return;
    const whole = [_]busy_light.Rect{.{ .left = 0, .top = 0, .right = comp.w, .bottom = comp.h }};
    const cw: usize = @intCast(comp.w);
    // Rows `out` never had at this opacity are rebuilt whatever goes up.
    const spans: []const busy_light.Rect = if (self.out_synced == o) (rects orelse &whole) else &whole;
    self.out_synced = o;
    for (spans) |r| {
        const c = clipTo(r, comp.w, comp.h) orelse continue;
        var y = c.top;
        while (y < c.bottom) : (y += 1) {
            const a: usize = @as(usize, @intCast(y)) * cw + @as(usize, @intCast(c.left));
            const b: usize = a + @as(usize, @intCast(c.right - c.left));
            desk_palette.translucentSpan(out.pixels()[a..b], comp.pixels()[a..b], desk.pixels()[a..b], o);
        }
    }
    if (self.names_in_out) |org| self.layNamesOut(out, org[0], org[1]);
    s.upload(s.ctx, out.pixels(), out.w, out.h, rects);
}

/// This paint's names onto `out` (T2541), over the spans `toSink` just
/// rebuilt (the names' rects are always among them). GDI's text leaves the
/// alpha byte at zero where it drew, so each touched pixel takes back the
/// alpha it had - a strip's band is opaque under its name.
fn layNamesOut(self: *PaneDesk, out: Dib, origin_x: i32, origin_y: i32) void {
    const n = self.names orelse return;
    self.names_saved.clearRetainingCapacity();
    saveUnder(out.pixels(), out.w, out.h, n.rects, &self.names_saved) catch return;
    // Laid at the alpha under them already: nothing to take back.
    if (n.layInto(out, origin_x, origin_y)) return;
    const rgn = w32.CreateRectRgn(0, 0, 0, 0) orelse return;
    defer _ = w32.DeleteObject(rgn);
    for (n.rects) |r| {
        const c = clipTo(r, out.w, out.h) orelse continue;
        const one = w32.CreateRectRgn(c.left, c.top, c.right, c.bottom) orelse continue;
        _ = w32.CombineRgn(rgn, rgn, one, w32.RGN_OR);
        _ = w32.DeleteObject(one);
    }
    const saved = w32.SaveDC(out.dc);
    _ = w32.SelectClipRgn(out.dc, rgn);
    _ = w32.SetViewportOrgEx(out.dc, -origin_x, -origin_y, null);
    n.draw(n.ctx, out.dc);
    _ = w32.RestoreDC(out.dc, saved);
    _ = w32.GdiFlush();
    keepAlphaUnder(out.pixels(), out.w, out.h, n.rects, self.names_saved.items);
}

/// Where GDI drew over premultiplied pixels saved by `saveUnder`, give each
/// changed pixel its saved alpha back, its channels held to it.
fn keepAlphaUnder(buf: []u32, w: i32, h: i32, rects: []const busy_light.Rect, saved: []const u32) void {
    const stride: usize = @intCast(w);
    var at: usize = 0;
    for (rects) |r| {
        const c = clipTo(r, w, h) orelse continue;
        const rw: usize = @intCast(c.right - c.left);
        var y: usize = @intCast(c.top);
        while (y < c.bottom) : (y += 1) {
            if (at + rw > saved.len) return;
            const row = buf[y * stride + @as(usize, @intCast(c.left)) ..][0..rw];
            for (row, saved[at..][0..rw]) |*p, before| p.* = keptAlpha(p.*, before);
            at += rw;
        }
    }
}

fn keptAlpha(now: u32, before: u32) u32 {
    if (now == before) return now;
    const a: u32 = before >> 24;
    var px: u32 = a << 24;
    inline for (.{ 16, 8, 0 }) |sh| px |= @min((now >> sh) & 0xFF, a) << sh;
    return px;
}

fn timedBlit(self: *PaneDesk, hdc: w32.HDC, origin_x: i32, origin_y: i32, w: i32, h: i32, comp: Dib, desk: Desk, opacity: ?u8) void {
    var timer = std.time.Timer.start() catch null;
    self.blit(hdc, origin_x, origin_y, w, h, comp, desk, opacity);
    if (timer) |*t| self.blit_ns +|= t.read();
}

/// Lay `names` into `comp` for the blit (T2485), keeping what was under
/// them for `liftNames`. False - and the caller's own pass draws them - on a
/// translucent window, or when there is nothing to lay.
fn layNames(self: *PaneDesk, comp: Dib, origin_x: i32, origin_y: i32, opacity: ?u8) bool {
    self.names_in_out = null;
    const n = self.names orelse return false;
    if (n.rects.len == 0) return false;
    if (opacity != null) {
        // Translucent: into `out` as it goes, after its spans are rebuilt
        // from `comp` - by `toSink` for the compositor (T2541), and by the
        // window's own blit otherwise (T2496), which used to leave the names
        // to an alpha-blended pass of their own after the desk was up.
        self.names_in_out = .{ origin_x, origin_y };
        self.names_laid = true;
        return true;
    }
    self.names_saved.clearRetainingCapacity();
    saveUnder(comp.pixels(), comp.w, comp.h, n.rects, &self.names_saved) catch return false;
    if (n.layInto(comp, origin_x, origin_y)) {
        _ = w32.QueryPerformanceCounter(&self.last_stamps.drawn);
        self.names_laid = true;
        return true;
    }
    const rgn = w32.CreateRectRgn(0, 0, 0, 0) orelse return false;
    defer _ = w32.DeleteObject(rgn);
    for (n.rects) |r| {
        const c = clipTo(r, comp.w, comp.h) orelse continue;
        const one = w32.CreateRectRgn(c.left, c.top, c.right, c.bottom) orelse continue;
        _ = w32.CombineRgn(rgn, rgn, one, w32.RGN_OR);
        _ = w32.DeleteObject(one);
    }
    const saved = w32.SaveDC(comp.dc);
    _ = w32.SelectClipRgn(comp.dc, rgn);
    _ = w32.SetViewportOrgEx(comp.dc, -origin_x, -origin_y, null);
    n.draw(n.ctx, comp.dc);
    _ = w32.QueryPerformanceCounter(&self.last_stamps.drawn);
    _ = w32.RestoreDC(comp.dc, saved);
    // The text is in the pixels before anything reads them.
    _ = w32.GdiFlush();
    self.names_laid = true;
    return true;
}

/// Put back what `layNames` drew over, once the blit has read it: `comp` is
/// the cached picture, and the names are not part of it.
fn liftNames(self: *PaneDesk, comp: Dib) void {
    // Laid into `out`, which is rebuilt from `comp` wherever it is sent.
    if (self.names_in_out != null) {
        self.names_in_out = null;
        return;
    }
    {
        // The flush puts out any window blit GDI batched (T2952).
        const lap = stall_probe.blitBegin(.flush, 0, 0);
        defer lap.end();
        _ = w32.GdiFlush();
    }
    const n = self.names orelse return;
    restoreUnder(comp.pixels(), comp.w, comp.h, n.rects, self.names_saved.items);
}

/// Compose and put out the whole picture on the next paint (T2509): the
/// desk is coming back from the compositor to a window DC whose pixels under
/// it were never kept.
pub fn forget(self: *PaneDesk) void {
    self.memo.valid = false;
}

/// Copy the composed desk's `rects` (its own pixels) into `hdc`, whose
/// origin sits at `origin_x, origin_y` in the desk - every rect, whatever the
/// last paint changed (T2933: a dragged pane's corners move every frame, so
/// the picture under them is new even where the desk is not).
pub fn blitRects(self: *PaneDesk, hdc: w32.HDC, origin_x: i32, origin_y: i32, rects: []const busy_light.Rect) void {
    const comp = self.comp orelse return;
    for (rects) |r| {
        const c = clipTo(r, comp.w, comp.h) orelse continue;
        const lap = stall_probe.blitBegin(.bitblt, c.right - c.left, c.bottom - c.top);
        defer lap.end();
        _ = w32.BitBlt(hdc, origin_x + c.left, origin_y + c.top, c.right - c.left, c.bottom - c.top, comp.dc, c.left, c.top, w32.SRCCOPY);
    }
}

/// Lay the composed desk under the panes (T2485 A2): `rects` in the desk's
/// own pixels, through a DC that does not clip them away. A layered pane is
/// composed over the window, so nothing here shows while it stands there;
/// what it holds is what the strip a moving pane leaves shows until the next
/// paint reaches it - the desk, rather than pixels nothing ever painted.
pub fn blitUnder(self: *PaneDesk, hdc: w32.HDC, origin_x: i32, origin_y: i32, rects: []const busy_light.Rect) void {
    const comp = self.comp orelse return;
    var timer = std.time.Timer.start() catch null;
    for (rects) |r| {
        const c = clipTo(r, comp.w, comp.h) orelse continue;
        // After a paint that put up only what changed, only that has changed
        // under the panes either (T2370): a glow's fade moves thin bands
        // round two cards, not the desk under every pane.
        if (self.last_blit) |shown| {
            for (shown.slice()) |s| {
                const l = @max(c.left, s.left);
                const t = @max(c.top, s.top);
                const rt = @min(c.right, s.right);
                const b = @min(c.bottom, s.bottom);
                if (rt > l and b > t) {
                    const lap = stall_probe.blitBegin(.bitblt, rt - l, b - t);
                    defer lap.end();
                    _ = w32.BitBlt(hdc, origin_x + l, origin_y + t, rt - l, b - t, comp.dc, l, t, w32.SRCCOPY);
                }
            }
            continue;
        }
        const lap = stall_probe.blitBegin(.bitblt, c.right - c.left, c.bottom - c.top);
        defer lap.end();
        _ = w32.BitBlt(hdc, origin_x + c.left, origin_y + c.top, c.right - c.left, c.bottom - c.top, comp.dc, c.left, c.top, w32.SRCCOPY);
    }
    if (timer) |*t| self.blit_ns +|= t.read();
}

fn clipTo(r: busy_light.Rect, w: i32, h: i32) ?busy_light.Rect {
    const c: busy_light.Rect = .{
        .left = std.math.clamp(r.left, 0, w),
        .top = std.math.clamp(r.top, 0, h),
        .right = std.math.clamp(r.right, 0, w),
        .bottom = std.math.clamp(r.bottom, 0, h),
    };
    if (c.right <= c.left or c.bottom <= c.top) return null;
    return c;
}

/// Append the pixels of `buf` (`w` x `h`) under each of `rects`, in order.
fn saveUnder(buf: []const u32, w: i32, h: i32, rects: []const busy_light.Rect, out: *std.ArrayListUnmanaged(u32)) !void {
    const stride: usize = @intCast(w);
    for (rects) |r| {
        const c = clipTo(r, w, h) orelse continue;
        const rw: usize = @intCast(c.right - c.left);
        var y: usize = @intCast(c.top);
        while (y < c.bottom) : (y += 1) {
            const a = y * stride + @as(usize, @intCast(c.left));
            try out.appendSlice(light_alloc, buf[a..][0..rw]);
        }
    }
}

/// Undo `saveUnder` over the same `rects`, last first, so where two overlap
/// the pixels from before either was drawn are the ones that stay.
fn restoreUnder(buf: []u32, w: i32, h: i32, rects: []const busy_light.Rect, saved: []const u32) void {
    const stride: usize = @intCast(w);
    var end: usize = saved.len;
    var i: usize = rects.len;
    while (i > 0) {
        i -= 1;
        const c = clipTo(rects[i], w, h) orelse continue;
        const rw: usize = @intCast(c.right - c.left);
        const rh: usize = @intCast(c.bottom - c.top);
        if (end < rw * rh) return;
        var at = end - rw * rh;
        end = at;
        var y: usize = @intCast(c.top);
        while (y < c.bottom) : (y += 1) {
            const a = y * stride + @as(usize, @intCast(c.left));
            @memcpy(buf[a..][0..rw], saved[at..][0..rw]);
            at += rw;
        }
    }
}

test "T2732: a clipped vacated-strip paint owes what it blitted, and the unclipped band paint after it settles the debt" {
    var d: PaneDesk = .{};
    // Nothing owed at first: an empty set, not the whole desk.
    try std.testing.expectEqual(@as(usize, 0), d.owedRects(100, 50).?.len);

    // The vacated-strip paint: changed-only, clipped to the box the panes left.
    var shown: Memo.Rects = .{ .w = 100, .h = 50 };
    shown.add(10, 0, 20, 50);
    d.blit_changed_only = true;
    d.clip_short = true;
    d.settleDebt(true, &shown);
    const owed = d.owedRects(100, 50).?;
    try std.testing.expectEqual(@as(usize, 1), owed.len);
    try std.testing.expectEqual(@as(i32, 10), owed.slice()[0].left);
    // A canvas of another size is owed whole.
    try std.testing.expect(d.owedRects(120, 50) == null);

    // The band paint: changed-only through a DC that reaches the whole desk.
    d.clip_short = false;
    d.settleDebt(false, &owed);
    try std.testing.expectEqual(@as(usize, 0), d.owedRects(100, 50).?.len);

    // A clipped paint that had to blit the whole desk owes the whole desk.
    d.clip_short = true;
    d.settleDebt(true, null);
    try std.testing.expect(d.owedRects(100, 50) == null);
    d.clip_short = false;
    d.settleDebt(false, null);
    try std.testing.expectEqual(@as(usize, 0), d.owedRects(100, 50).?.len);

    // A WM_PAINT (not changed-only) that composed owes the whole desk; one that
    // only re-blitted the cached picture leaves the debt as it was.
    d.blit_changed_only = false;
    d.settleDebt(false, null);
    try std.testing.expectEqual(@as(usize, 0), d.owedRects(100, 50).?.len);
    d.settleDebt(true, null);
    try std.testing.expect(d.owedRects(100, 50) == null);
}

test "T2950: a paint clipped to a box owes only what it blitted outside that box" {
    var d: PaneDesk = .{};
    var shown: Memo.Rects = .{ .w = 100, .h = 50 };
    // One rect wholly inside the box, one straddling its right edge, one
    // wholly outside it.
    shown.add(12, 5, 18, 45);
    shown.add(35, 10, 50, 20);
    shown.add(80, 0, 90, 10);
    d.blit_changed_only = true;
    d.clip_short = true;
    d.clip_box = .{ .left = 10, .top = 0, .right = 40, .bottom = 50 };
    d.settleDebt(true, &shown);
    const owed = d.owedRects(100, 50).?;
    var area: i64 = 0;
    for (owed.slice()) |r| {
        // Nothing owed lies inside the box.
        const inside = r.left >= 10 and r.right <= 40 and r.top >= 0 and r.bottom <= 50;
        try std.testing.expect(!inside);
        area += Memo.Rects.areaOf(r);
    }
    // 40..50 x 10..20 of the straddler, and the outside rect whole.
    try std.testing.expectEqual(@as(i64, 10 * 10 + 10 * 10), area);

    // Without a box the whole blit stays owed, as before (T2732).
    d.clip_box = null;
    d.settleDebt(true, &shown);
    try std.testing.expectEqual(shown.area(), d.owedRects(100, 50).?.area());
}

test "T2950: Rects.minus cuts a rect round a box inside it into the four pieces outside it" {
    var r: Memo.Rects = .{ .w = 100, .h = 100 };
    r.add(0, 0, 100, 100);
    const m = r.minus(.{ .left = 20, .top = 30, .right = 60, .bottom = 70 });
    try std.testing.expectEqual(@as(i64, 100 * 100 - 40 * 40), m.area());
    // A box covering the rect leaves nothing.
    try std.testing.expectEqual(@as(usize, 0), r.minus(.{ .left = -5, .top = -5, .right = 200, .bottom = 200 }).len);
}

test "a name laid for the blit is lifted off the cached picture, overlaps and edges included" {
    const w: i32 = 8;
    const h: i32 = 6;
    var buf: [48]u32 = undefined;
    for (&buf, 0..) |*p, i| p.* = @intCast(i);
    const orig = buf;
    // Two overlapping strips and one hanging off the right and bottom edges.
    const rects = [_]busy_light.Rect{
        .{ .left = 1, .top = 0, .right = 3, .bottom = 6 },
        .{ .left = 2, .top = 1, .right = 5, .bottom = 4 },
        .{ .left = 6, .top = 4, .right = 12, .bottom = 9 },
    };
    var saved: std.ArrayListUnmanaged(u32) = .empty;
    defer saved.deinit(light_alloc);
    try saveUnder(&buf, w, h, &rects, &saved);
    try std.testing.expectEqual(@as(usize, 12 + 9 + 4), saved.items.len);
    // "Draw" over every rect.
    for (rects) |r| {
        const c = clipTo(r, w, h).?;
        var y = c.top;
        while (y < c.bottom) : (y += 1) {
            var x = c.left;
            while (x < c.right) : (x += 1) buf[@intCast(y * w + x)] = 0xFFFF_FFFF;
        }
    }
    restoreUnder(&buf, w, h, &rects, saved.items);
    try std.testing.expectEqualSlices(u32, &orig, &buf);
}

test "a name rect wholly outside the picture saves nothing and restores nothing" {
    var buf = [_]u32{ 1, 2, 3, 4 };
    const rects = [_]busy_light.Rect{.{ .left = 5, .top = 0, .right = 9, .bottom = 2 }};
    var saved: std.ArrayListUnmanaged(u32) = .empty;
    defer saved.deinit(light_alloc);
    try saveUnder(&buf, 2, 2, &rects, &saved);
    try std.testing.expectEqual(@as(usize, 0), saved.items.len);
    restoreUnder(&buf, 2, 2, &rects, saved.items);
    try std.testing.expectEqualSlices(u32, &[_]u32{ 1, 2, 3, 4 }, &buf);
}

/// Lay `cards`, `strips` and `bar` over `buf`, which holds the desk `desk`
/// (both `w` x `h`). Everything is positioned by its own geometry alone, so a
/// window of the buffer composes the same pixels when that geometry is moved
/// into it (`composePartial`).
fn compose(
    buf: []u32,
    desk: []const u32,
    w: usize,
    h: usize,
    cards: []const pane_elevation.Card,
    strips: []const pane_stack_strip.Band,
    style: pane_elevation.CardStyle,
    bar: ?Bar,
    prep: ?*const pane_elevation.Prepared,
) void {
    // Not under a solid card's interior (T2539): the fill covers it unread.
    // Nor under a glass interior's clean runs (T2744): the sheet is laid
    // over those from the desk itself.
    pane_elevation.copyDeskUnderStrided(buf, desk, w, w, h, cards, style, true);
    composeOver(buf, desk, w, h, cards, strips, style, bar, prep, .{ .px = desk, .stride = w });
}

/// `compose` over a buffer that already holds the desk - all but what
/// `copyDeskUnderStrided` leaves out, when `fused` is the desk it read.
fn composeOver(
    buf: []u32,
    desk: []const u32,
    w: usize,
    h: usize,
    cards: []const pane_elevation.Card,
    strips: []const pane_stack_strip.Band,
    style: pane_elevation.CardStyle,
    bar: ?Bar,
    prep: ?*const pane_elevation.Prepared,
    fused: ?pane_elevation.DeskView,
) void {
    pane_elevation.paintCardsFused(buf, w, h, cards, style, prep, fused);
    const radius = pane_elevation.radiusPx(style.scale);
    for (strips) |s| {
        // Each blade's shadow lands on the blade behind it, which is already
        // down (T2307): leaning away from the run, fading out inside its
        // rounded ends (T2410). One that went up as its own layer (T2796)
        // is the compositor's to lay.
        if (s.blade) blade_shadow.paint(buf, w, h, s.tab, s.axis, s.leads, s.collapse, style.is_light, style.scale, radius);
        if (!s.band) continue;
        // On glass the band is the tucked card's sheet, so the desk reads
        // through it (T2160, T2505), edged with the card's rim. Without glass
        // it is the opaque card (T2519), rimmed as `paintCards` rims one.
        if (s.glass) |g|
            pane_stack_strip.paintGlassBand(buf, desk, w, h, s.tab, s.axis, g, radius, pane_stack_strip.Rim.glass(style.is_light, style.scale))
        else
            pane_stack_strip.paintRimmedBand(buf, w, h, s.tab, s.axis, s.rgb, radius, pane_stack_strip.Rim.card(style.is_light, style.scale));
    }
    if (bar) |b| gutter_bar.paint(buf, w, h, b.core, b.color, style.scale, b.strength);
}

/// How far past its own rect anything a compose lays for a card, a strip or
/// the bar can reach: what a repaint of one that moved has to cover.
fn reachPx(scale: f32) i32 {
    return @max(
        @max(pane_elevation.shadowReachPx(scale), pane_elevation.glowReachPx(scale)),
        @max(blade_shadow.reachPx(scale), gutter_bar.glowReach(scale)),
    ) + 2;
}

/// The shadow patch for `style`, built when the style changes (T2454); null
/// when it cannot be, and the painters then build their own.
fn preparedFor(self: *PaneDesk, style: pane_elevation.CardStyle) ?*const pane_elevation.Prepared {
    if (self.prepared) |*p| {
        if (p.fits(style)) return p;
        p.deinit();
        self.prepared = null;
    }
    self.prepared = pane_elevation.prepare(style);
    return &self.prepared.?;
}

/// Compose `comp` again over `rects` alone (T2454), each in a scratch buffer
/// its size with every card, strip and the bar moved into it, then copied in.
/// The lights' rings are lifted off `comp` first, so it is the light-free
/// picture the rings are rebased from afterwards. False when the scratch
/// cannot be had; the caller then composes the whole buffer.
fn composePartial(
    self: *PaneDesk,
    comp: Dib,
    desk: Desk,
    rects: []const busy_light.Rect,
    cards: []const pane_elevation.Card,
    strips: []const pane_stack_strip.Band,
    style: pane_elevation.CardStyle,
    bar: ?Bar,
    prep: ?*const pane_elevation.Prepared,
) bool {
    if (cards.len > Memo.MAX_CARDS or strips.len > Memo.MAX_STRIPS) return false;
    const glass_band = for (strips) |s| {
        if (s.band and s.glass != null) break true;
    } else false;
    return composeRects(
        &self.scratch,
        if (glass_band) &self.scratch_desk else null,
        comp.pixels(),
        desk.pixels(),
        @intCast(comp.w),
        rects,
        cards,
        strips,
        style,
        bar,
        // Rings on their own layer (T2626) were never on `comp`.
        if (self.lights_apart) &.{} else self.lights[0..self.light_n],
        comp.w,
        comp.h,
        prep,
        .auto,
    );
}

/// `composePartial` over plain buffers, so a test can hold it to a whole
/// compose pixel for pixel. `lights` are the ring caches built for a
/// `lw` x `lh` buffer; any other size's are not on `comp`.
fn composeRects(
    scratch: *std.ArrayListUnmanaged(u32),
    scratch_desk: ?*std.ArrayListUnmanaged(u32),
    comp: []u32,
    desk: []const u32,
    stride: usize,
    rects: []const busy_light.Rect,
    cards: []const pane_elevation.Card,
    strips: []const pane_stack_strip.Band,
    style: pane_elevation.CardStyle,
    bar: ?Bar,
    lights: []const LightCache,
    lw: i32,
    lh: i32,
    prep: ?*const pane_elevation.Prepared,
    /// Who shares the work (T2946): `.auto` the process's sheet workers,
    /// `.none` the caller alone, or a pool a test made.
    par_workers: Workers,
) bool {
    for (lights) |*c| if (c.w == lw and c.h == lh) busy_light.restore(comp, c.px.items);
    if (composeRectsShared(scratch, scratch_desk, comp, desk, stride, rects, cards, strips, style, bar, prep, par_workers)) |ok| return ok;
    var most: usize = 0;
    for (rects) |r| most = @max(most, @as(usize, @intCast(r.right - r.left)) * @as(usize, @intCast(r.bottom - r.top)));
    scratch.resize(light_alloc, most) catch return false;
    if (scratch_desk) |d| d.resize(light_alloc, most) catch return false;
    // Each rect less what the ones before it already laid (T2732): they may
    // overlap, and where they do is often a shadow's corner - the costliest
    // pixels a compose works out - so lay each pixel once. A compose is the
    // same function of a pixel's place whichever rect it is laid from.
    for (rects, 0..) |r, i| {
        var pieces: Pieces = .{};
        pieces.items[0] = r;
        pieces.len = 1;
        for (rects[0..i]) |o| if (!pieces.subtract(o)) {
            pieces.items[0] = r;
            pieces.len = 1;
            break;
        };
        for (pieces.slice()) |p| composeRect(scratch.items, if (scratch_desk) |d| d.items else null, comp, desk, stride, p, cards, strips, style, bar, prep);
    }
    return true;
}

/// Who composes a partial compose's pieces beside the caller (T2946).
const Workers = union(enum) {
    /// The caller alone: the serial path.
    none,
    /// The process's shared pool (`sheet_workers.shared`).
    auto,
    /// A given pool and its worker count (the tests').
    pool: struct { pool: *std.Thread.Pool, workers: usize },
};

/// At most this many disjoint pieces, and this many bands of them, go to the
/// workers; a compose cut finer than that runs on the caller.
const MAX_SHARED_PIECES = 128;
const MAX_SHARED_JOBS = 96;

/// One band of a shared partial compose (T2946), and where its scratch lies.
const SharedJob = struct { rect: busy_light.Rect, at: usize };

/// What every band of a shared partial compose reads; only `comp` (each band's
/// own rows of it) and the scratch (each band's own slice) are written.
const SharedCtx = struct {
    scratch: []u32,
    scratch_desk: ?[]u32,
    comp: []u32,
    desk: []const u32,
    stride: usize,
    jobs: []const SharedJob,
    cards: []const pane_elevation.Card,
    strips: []const pane_stack_strip.Band,
    style: pane_elevation.CardStyle,
    bar: ?Bar,
    prep: ?*const pane_elevation.Prepared,

    fn run(ctx: *const SharedCtx, i: usize) void {
        const j = ctx.jobs[i];
        const n: usize = @intCast((j.rect.right - j.rect.left) * (j.rect.bottom - j.rect.top));
        composeRect(
            ctx.scratch[j.at..][0..n],
            if (ctx.scratch_desk) |d| d[j.at..][0..n] else null,
            ctx.comp,
            ctx.desk,
            ctx.stride,
            j.rect,
            ctx.cards,
            ctx.strips,
            ctx.style,
            ctx.bar,
            ctx.prep,
        );
    }
};

/// `composeRects`' pieces shared among the workers (T2946): a 4K fold-glide
/// tick re-lays four full-height columns, ~600-800k px and 2.5-3.9 ms on the
/// caller alone - the largest single piece of the tick. The rects are cut into
/// disjoint pieces (as the serial path lays them), the pieces into row bands,
/// and every band composed into its own slice of the scratch and copied into
/// its own rows of `comp`. A compose is the same function of a pixel's place
/// whichever rect lays it, so the pixels are the serial path's. Null when this
/// compose is the serial path's to do - too small to share, no workers, or
/// pieces that cannot be cut disjoint - and the caller then does it.
fn composeRectsShared(
    scratch: *std.ArrayListUnmanaged(u32),
    scratch_desk: ?*std.ArrayListUnmanaged(u32),
    comp: []u32,
    desk: []const u32,
    stride: usize,
    rects: []const busy_light.Rect,
    cards: []const pane_elevation.Card,
    strips: []const pane_stack_strip.Band,
    style: pane_elevation.CardStyle,
    bar: ?Bar,
    prep: ?*const pane_elevation.Prepared,
    par_workers: Workers,
) ?bool {
    var area: usize = 0;
    for (rects) |r| area += @as(usize, @intCast(r.right - r.left)) * @as(usize, @intCast(r.bottom - r.top));
    // A test's own pool shares whatever it is given, so small cases reach
    // this path too.
    const pool: *std.Thread.Pool, const workers: usize = switch (par_workers) {
        .none => return null,
        .auto => if (area < sheet_workers.min_parallel_px)
            return null
        else if (sheet_workers.shared()) |sh| .{ sh.pool, sh.workers } else return null,
        .pool => |p| .{ p.pool, p.workers },
    };
    if (workers == 0) return null;
    // The disjoint pieces, exactly as the serial path cuts them.
    var pieces: [MAX_SHARED_PIECES]busy_light.Rect = undefined;
    var n_pieces: usize = 0;
    var total: usize = 0;
    for (rects, 0..) |r, i| {
        var p: Pieces = .{};
        p.items[0] = r;
        p.len = 1;
        for (rects[0..i]) |o| if (!p.subtract(o)) return null;
        for (p.slice()) |q| {
            if (q.right <= q.left or q.bottom <= q.top) continue;
            if (n_pieces == pieces.len) return null;
            pieces[n_pieces] = q;
            n_pieces += 1;
            total += @as(usize, @intCast(q.right - q.left)) * @as(usize, @intCast(q.bottom - q.top));
        }
    }
    if (total == 0) return true;
    // Bands of about one size, several a thread, so a thread that wakes late
    // costs at most a small one (`sheet_workers.bands_per_thread`).
    const threads = workers + 1;
    const want = @max(@min(threads * sheet_workers.bands_per_thread, total / sheet_workers.min_band_px), threads);
    const band_px = @max(total / want, 1);
    var jobs: [MAX_SHARED_JOBS]SharedJob = undefined;
    var n_jobs: usize = 0;
    var at: usize = 0;
    for (pieces[0..n_pieces]) |q| {
        const qw: usize = @intCast(q.right - q.left);
        const qh: usize = @intCast(q.bottom - q.top);
        const bands = std.math.clamp((qw * qh + band_px / 2) / band_px, 1, qh);
        for (0..bands) |b| {
            const r0 = sheet_workers.bandRows(qh, bands, b);
            if (r0.end <= r0.start) continue;
            if (n_jobs == jobs.len) return null;
            jobs[n_jobs] = .{
                .rect = .{ .left = q.left, .right = q.right, .top = q.top + @as(i32, @intCast(r0.start)), .bottom = q.top + @as(i32, @intCast(r0.end)) },
                .at = at,
            };
            n_jobs += 1;
            at += qw * (r0.end - r0.start);
        }
    }
    scratch.resize(light_alloc, at) catch return false;
    if (scratch_desk) |d| d.resize(light_alloc, at) catch return false;
    const ctx: SharedCtx = .{
        .scratch = scratch.items,
        .scratch_desk = if (scratch_desk) |d| d.items else null,
        .comp = comp,
        .desk = desk,
        .stride = stride,
        .jobs = jobs[0..n_jobs],
        .cards = cards,
        .strips = strips,
        .style = style,
        .bar = bar,
        .prep = prep,
    };
    var wg: std.Thread.WaitGroup = .{};
    for (1..n_jobs) |i| pool.spawnWg(&wg, SharedCtx.run, .{ &ctx, i });
    ctx.run(0);
    pool.waitAndWork(&wg);
    return true;
}

/// One row band of a shared whole compose (T4024): every band reads the same
/// scene and writes only its own rows of `buf`.
const WholeCtx = struct {
    buf: []u32,
    desk: []const u32,
    w: usize,
    h: usize,
    bands: usize,
    cards: []const pane_elevation.Card,
    strips: []const pane_stack_strip.Band,
    style: pane_elevation.CardStyle,
    bar: ?Bar,
    prep: ?*const pane_elevation.Prepared,

    fn run(ctx: *const WholeCtx, i: usize) void {
        const rows = sheet_workers.bandRows(ctx.h, ctx.bands, i);
        if (rows.end <= rows.start) return;
        const r: busy_light.Rect = .{ .left = 0, .top = @intCast(rows.start), .right = @intCast(ctx.w), .bottom = @intCast(rows.end) };
        // A band the buffer's full width is a run of its rows, so it is
        // composed where it lies - no scratch, no copy.
        composeIn(ctx.buf[rows.start * ctx.w ..][0 .. (rows.end - rows.start) * ctx.w], null, ctx.desk, ctx.w, r, ctx.cards, ctx.strips, ctx.style, ctx.bar, ctx.prep);
    }
};

/// `compose` shared among the sheet workers by row bands (T4024). A whole
/// compose ran on the UI thread alone after T2946 shared the partial one: a
/// blade-open click at 4K re-lays three quarters of the desk, so `dirty` sends
/// it whole, and that was 9.2 ms of the click's 26 ms pass while a partial
/// compose of the next tick ran at well under that per pixel. A compose is the
/// same function of a pixel's place whichever rect lays it, so the pixels are
/// `compose`'s. False when it is the caller's alone to do: too small to
/// share, no workers, more cards or strips than `composeIn` holds, or a glass
/// band, which reads a desk copy a band of the buffer cannot be.
fn composeWholeShared(
    buf: []u32,
    desk: []const u32,
    w: usize,
    h: usize,
    cards: []const pane_elevation.Card,
    strips: []const pane_stack_strip.Band,
    style: pane_elevation.CardStyle,
    bar: ?Bar,
    prep: ?*const pane_elevation.Prepared,
    par_workers: Workers,
) bool {
    if (cards.len > Memo.MAX_CARDS or strips.len > Memo.MAX_STRIPS) return false;
    for (strips) |s| if (s.band and s.glass != null) return false;
    const pool: *std.Thread.Pool, const workers: usize = switch (par_workers) {
        .none => return false,
        .auto => if (w * h < sheet_workers.min_parallel_px)
            return false
        else if (sheet_workers.shared()) |sh| .{ sh.pool, sh.workers } else return false,
        .pool => |p| .{ p.pool, p.workers },
    };
    if (workers == 0 or h < 2) return false;
    const bands = @min(sheet_workers.bandCount(w, h, workers), MAX_SHARED_JOBS);
    if (bands < 2) return false;
    const ctx: WholeCtx = .{
        .buf = buf,
        .desk = desk,
        .w = w,
        .h = h,
        .bands = bands,
        .cards = cards,
        .strips = strips,
        .style = style,
        .bar = bar,
        .prep = prep,
    };
    var wg: std.Thread.WaitGroup = .{};
    for (1..bands) |i| pool.spawnWg(&wg, WholeCtx.run, .{ &ctx, i });
    ctx.run(0);
    pool.waitAndWork(&wg);
    return true;
}

/// What is left of a rect as others are taken out of it (T2732), as a few
/// disjoint rects; `subtract` says false when that needs more than it holds,
/// and the caller then lays the rect whole.
const Pieces = struct {
    const MAX = 32;
    items: [MAX]busy_light.Rect = undefined,
    len: usize = 0,

    fn slice(self: *const Pieces) []const busy_light.Rect {
        return self.items[0..self.len];
    }

    fn subtract(self: *Pieces, o: busy_light.Rect) bool {
        var out: [MAX]busy_light.Rect = undefined;
        var n: usize = 0;
        for (self.slice()) |p| {
            const l = @max(p.left, o.left);
            const t = @max(p.top, o.top);
            const rt = @min(p.right, o.right);
            const b = @min(p.bottom, o.bottom);
            const parts = if (rt <= l or b <= t)
                [4]?busy_light.Rect{ p, null, null, null }
            else
                [4]?busy_light.Rect{
                    // Above and below `o`, the piece's full width; beside it,
                    // only its rows.
                    if (t > p.top) .{ .left = p.left, .top = p.top, .right = p.right, .bottom = t } else null,
                    if (p.bottom > b) .{ .left = p.left, .top = b, .right = p.right, .bottom = p.bottom } else null,
                    if (l > p.left) .{ .left = p.left, .top = t, .right = l, .bottom = b } else null,
                    if (p.right > rt) .{ .left = rt, .top = t, .right = p.right, .bottom = b } else null,
                };
            for (parts) |q| if (q) |x| {
                if (n == MAX) return false;
                out[n] = x;
                n += 1;
            };
        }
        self.items = out;
        self.len = n;
        return true;
    }
};

/// One of `composeRects`' rectangles, through `scratch` (and `sd`, the desk
/// under it, for a glass band), each at least its size.
fn composeRect(
    scratch_buf: []u32,
    sd_buf: ?[]u32,
    comp: []u32,
    desk: []const u32,
    stride: usize,
    r: busy_light.Rect,
    cards: []const pane_elevation.Card,
    strips: []const pane_stack_strip.Band,
    style: pane_elevation.CardStyle,
    bar: ?Bar,
    prep: ?*const pane_elevation.Prepared,
) void {
    const rw: usize = @intCast(r.right - r.left);
    const rh: usize = @intCast(r.bottom - r.top);
    if (rw == 0 or rh == 0) return;
    const sbuf = scratch_buf[0 .. rw * rh];
    composeIn(sbuf, if (sd_buf) |d| d[0 .. rw * rh] else null, desk, stride, r, cards, strips, style, bar, prep);
    const x0: usize = @intCast(r.left);
    const y0: usize = @intCast(r.top);
    for (0..rh) |y| @memcpy(comp[(y0 + y) * stride + x0 ..][0..rw], sbuf[y * rw ..][0..rw]);
}

/// The picture a compose lays over `r` of the desk, into `sbuf` (`r`'s size,
/// rows of its width), with every card, strip and the bar moved into it.
fn composeIn(
    sbuf: []u32,
    sd: ?[]u32,
    desk: []const u32,
    stride: usize,
    r: busy_light.Rect,
    cards: []const pane_elevation.Card,
    strips: []const pane_stack_strip.Band,
    style: pane_elevation.CardStyle,
    bar: ?Bar,
    prep: ?*const pane_elevation.Prepared,
) void {
    const rw: usize = @intCast(r.right - r.left);
    const rh: usize = @intCast(r.bottom - r.top);
    const x0: usize = @intCast(r.left);
    const y0: usize = @intCast(r.top);
    var tc: [Memo.MAX_CARDS]pane_elevation.Card = undefined;
    for (cards, 0..) |c, i| {
        tc[i] = c;
        tc[i].left -= r.left;
        tc[i].right -= r.left;
        tc[i].top -= r.top;
        tc[i].bottom -= r.top;
        tc[i].head_bottom -= r.top;
    }
    var ts: [Memo.MAX_STRIPS]pane_stack_strip.Band = undefined;
    for (strips, 0..) |s, i| {
        ts[i] = s;
        ts[i].tab = .{ .left = s.tab.left - r.left, .top = s.tab.top - r.top, .right = s.tab.right - r.left, .bottom = s.tab.bottom - r.top };
    }
    const tb: ?Bar = if (bar) |b| blk: {
        var m = b;
        m.core = .{ .left = b.core.left - r.left, .top = b.core.top - r.top, .right = b.core.right - r.left, .bottom = b.core.bottom - r.top };
        break :blk m;
    } else null;
    // The desk under `r`, as the scratch's own (only the glass bands read it
    // apart from the copy).
    // A caller may hand `sd` over for strips that have no glass band in them
    // (the tests do); only a glass band reads it.
    const glass_band = for (strips) |s| {
        if (s.band and s.glass != null) break true;
    } else false;
    const sd_used: ?[]u32 = if (glass_band) sd else null;
    const sub_desk: []const u32 = sd_used orelse sbuf;
    const window: pane_elevation.DeskView = .{ .px = desk[y0 * stride + x0 ..], .stride = stride };
    if (sd_used) |d| {
        for (0..rh) |y| {
            const src = desk[(y0 + y) * stride + x0 ..][0..rw];
            @memcpy(sbuf[y * rw ..][0..rw], src);
            @memcpy(d[y * rw ..][0..rw], src);
        }
    } else {
        // Not under a solid card's interior (T2744), as `compose` copies
        // (T2539): the fill covers it unread; nor under a glass interior's
        // clean runs, whose sheet is laid from the desk window itself. The
        // bands then read `sbuf` as the desk only after the cards are down,
        // so a skipped interior is never read as desk either.
        pane_elevation.copyDeskUnderStrided(sbuf, window.px, stride, rw, rh, tc[0..cards.len], style, true);
    }
    composeOver(sbuf, sub_desk, rw, rh, tc[0..cards.len], ts[0..strips.len], style, tb, prep, if (sd_used == null) window else null);
}

/// A focus glow as a layer of its own (T2574), for the compositor to fade
/// over a desk composed without it: the rectangle round `card` the glow can
/// reach, and its premultiplied BGRA pixels, rows of the rectangle's width.
pub const GlowPart = struct { ticks: i64 = 0, area: u32 = 0 };

pub const GlowLayer = struct {
    /// The rectangle the glow can reach.
    rect: busy_light.Rect,
    /// The pixels' own rectangle, holding `rect` (T2843): a kept layer lives
    /// on a canvas that only grows, so a glide that resizes the lit card
    /// changes neither the layer's stride nor its surface. Transparent
    /// outside `rect`.
    canvas: busy_light.Rect,
    /// `canvas`'s pixels, rows of its width.
    px: []const u32,
    /// The parts of `canvas` (its own coordinates) that differ from what the
    /// same keep returned as build `prev_gen` - none when nothing does; null
    /// when all of it may. Valid until the next build.
    dirty: ?[]const busy_light.Rect = null,
    /// Which kept layer this is, and its build before and after this one:
    /// a surface holding build `prev_gen` of keep `keep` needs only `dirty`.
    keep: u8 = std.math.maxInt(u8),
    prev_gen: u32 = 0,
    gen: u32 = 0,

    /// The layer's pixel at desk `(x, y)`; 0 off the canvas.
    pub fn at(self: GlowLayer, x: i32, y: i32) u32 {
        const c = self.canvas;
        if (x < c.left or x >= c.right or y < c.top or y >= c.bottom) return 0;
        const cw: usize = @intCast(c.right - c.left);
        return self.px[@as(usize, @intCast(y - c.top)) * cw + @as(usize, @intCast(x - c.left))];
    }
};

const GlowKeep = struct {
    memo: Memo = .{},
    card: usize = 0,
    rect: busy_light.Rect = .{ .left = 0, .top = 0, .right = 0, .bottom = 0 },
    canvas: busy_light.Rect = .{ .left = 0, .top = 0, .right = 0, .bottom = 0 },
    /// The pieces of `rect` the last build composed (the frame), so the
    /// next one clears what falls outside its own.
    parts: [4]busy_light.Rect = undefined,
    nparts: usize = 0,
    px: std.ArrayListUnmanaged(u32) = .empty,
    used: u32 = 0,
};

/// Whether `inner` lies inside `outer`.
fn holds(outer: busy_light.Rect, inner: busy_light.Rect) bool {
    return inner.left >= outer.left and inner.top >= outer.top and inner.right <= outer.right and inner.bottom <= outer.bottom;
}

/// The canvas a kept layer grows to when `r` falls outside `c` (T2843):
/// their union, with every side `r` pushed past carried on by the union's
/// own extent on that axis, short of the desk's edge (T4023). So a glide
/// that keeps widening the lit card regrows it a few times a side - the
/// canvas at least doubles each time - rather than every tick. It used to
/// carry the side to the desk's edge: a blade opening at the right of a 4K
/// window moved its left edge a few pixels and the canvas went the whole
/// desk wide, 7.3 Mpx built and uploaded in one 12 ms glide tick for a
/// card 134 px wide.
fn growCanvas(c: busy_light.Rect, r: busy_light.Rect, w: i32, h: i32) busy_light.Rect {
    const uw = @max(c.right, r.right) - @min(c.left, r.left);
    const uh = @max(c.bottom, r.bottom) - @min(c.top, r.top);
    return .{
        .left = if (r.left < c.left) @max(0, r.left - uw) else c.left,
        .top = if (r.top < c.top) @max(0, r.top - uh) else c.top,
        .right = if (r.right > c.right) @min(w, r.right + uw) else c.right,
        .bottom = if (r.bottom > c.bottom) @min(h, r.bottom + uh) else c.bottom,
    };
}

test "T4023: a kept glow canvas grows by its own extent, not to the desk's edge" {
    const testing = std.testing;
    // The 4K film's opening blade: a 69 px layer at the desk's right edge,
    // whose card's left edge then moves left by 66 px.
    const w = 3641;
    const h = 2000;
    const c: busy_light.Rect = .{ .left = 3572, .top = 0, .right = 3641, .bottom = 2000 };
    const r: busy_light.Rect = .{ .left = 3506, .top = 0, .right = 3640, .bottom = 2000 };
    const g = growCanvas(c, r, w, h);
    try testing.expect(holds(g, r) and holds(g, c));
    // Negative control: the rule it replaces made this the whole desk.
    try testing.expect(g.right - g.left < w / 4);
    try testing.expectEqual(@as(i32, 3506 - 135), g.left);
    // Sides `r` did not push past stay where they were.
    try testing.expectEqual(c.right, g.right);
    try testing.expectEqual(c.top, g.top);
    try testing.expectEqual(c.bottom, g.bottom);
    // Clamped to the desk on every side.
    const big = growCanvas(.{ .left = 100, .top = 100, .right = 200, .bottom = 200 }, .{ .left = 0, .top = 0, .right = w, .bottom = h }, w, h);
    try testing.expectEqual(busy_light.Rect{ .left = 0, .top = 0, .right = w, .bottom = h }, big);
    // A whole glide, 69 px out to the 873 px card it opens to (plus reach):
    // every tick's rectangle is held, the canvas regrows only a few times,
    // and it never ends more than twice the widest card wide.
    var cv = c;
    var regrows: usize = 0;
    var left: i32 = 3572;
    while (left > 2731) : (left -= 37) {
        const t: busy_light.Rect = .{ .left = left, .top = 0, .right = 3640, .bottom = 2000 };
        if (!holds(cv, t)) {
            cv = growCanvas(cv, t, w, h);
            regrows += 1;
        }
        try testing.expect(holds(cv, t));
    }
    try testing.expect(regrows <= 4);
    try testing.expect(cv.right - cv.left <= 2 * (3641 - 2731));
}

/// Clear the pixels of `olds` that none of `news` covers, in `canvas`'s
/// buffer `px`, and widen `box` over them. Row by row: on a row the frame
/// covers at most a band or two columns, so each row is a few spans.
fn clearUncovered(px: []u32, cv: busy_light.Rect, olds: []const busy_light.Rect, news: []const busy_light.Rect, out: *Memo.Rects) void {
    const cw: usize = @intCast(cv.right - cv.left);
    for (olds) |o| {
        var bx: ?busy_light.Rect = null;
        const box = &bx;
        defer if (bx) |b| out.add(b.left - cv.left, b.top - cv.top, b.right - cv.left, b.bottom - cv.top);
        var y = o.top;
        while (y < o.bottom) : (y += 1) {
            // The new pieces' spans on this row, in order of left edge.
            var spans: [4][2]i32 = undefined;
            var ns: usize = 0;
            for (news) |n| {
                if (y < n.top or y >= n.bottom or n.right <= o.left or n.left >= o.right) continue;
                var k = ns;
                while (k > 0 and spans[k - 1][0] > n.left) : (k -= 1) spans[k] = spans[k - 1];
                spans[k] = .{ n.left, n.right };
                ns += 1;
            }
            const row = px[@as(usize, @intCast(y - cv.top)) * cw ..][0..cw];
            var x = o.left;
            for (spans[0..ns]) |s| {
                if (s[0] > x) clearSpan(row, cv.left, x, @min(s[0], o.right), y, box);
                x = @max(x, s[1]);
                if (x >= o.right) break;
            }
            if (x < o.right) clearSpan(row, cv.left, x, o.right, y, box);
        }
    }
}

fn clearSpan(row: []u32, x0: i32, l: i32, r: i32, y: i32, box: *?busy_light.Rect) void {
    if (r <= l) return;
    @memset(row[@intCast(l - x0)..@intCast(r - x0)], 0);
    widen(box, .{ .left = l, .top = y, .right = r, .bottom = y + 1 });
}

fn widen(box: *?busy_light.Rect, r: busy_light.Rect) void {
    box.* = if (box.*) |b| .{ .left = @min(b.left, r.left), .top = @min(b.top, r.top), .right = @max(b.right, r.right), .bottom = @max(b.bottom, r.bottom) } else r;
}

/// The rectangle a glow layer for `card` covers, clipped to a `w` x `h`
/// buffer; null when none of it is on it.
pub fn glowRect(card: pane_elevation.Card, scale: f32, w: i32, h: i32) ?busy_light.Rect {
    const reach = pane_elevation.glowReachPx(scale) + 2;
    return clipTo(.{ .left = card.left - reach, .top = card.top - reach, .right = card.right + reach, .bottom = card.bottom + reach }, w, h);
}

/// Build the glow layer of `cards[card]` from the picture `paint` last
/// composed - `style` with no glows - into `self.glow_px` (T2574). Each pixel
/// is what the card lit at full strength (A) takes off the unlit picture (B):
/// the least alpha `a` for which A = P + (1 - a) B with the colour P / a in
/// range. Faded to opacity L by the compositor that shows (1 - L) B + L A,
/// which is the picture the window composes at glow level L - the glow, its
/// rim and anything laid over them are all linear in it. Null when the
/// buffers cannot be had.
pub fn glowLayer(
    self: *PaneDesk,
    cards: []const pane_elevation.Card,
    card: usize,
    strips: []const pane_stack_strip.Band,
    style: pane_elevation.CardStyle,
    bar: ?Bar,
) ?GlowLayer {
    return self.glowLayerOf(cards, card, strips, style, bar, true);
}

/// The part of `card`'s glow rectangle `r` that lighting the card cannot
/// change (T2843): its interior, inside the rim's antialiased band and clear
/// of the rounded corners. Nothing lights the pane itself (`glowAlpha`), and
/// focus moves only the rim (`rimAlpha`), so there the lit and the unlit
/// pictures are the same pixels and the layer is transparent. Null when the
/// card is too small to have one.
fn glowInterior(c: pane_elevation.Card, scale: f32, r: busy_light.Rect) ?busy_light.Rect {
    // One pixel past the band `paintCardsWith` takes per pixel
    // (`interiorEdge`), and the corner rows left out whole.
    const m: i32 = @as(i32, @intFromFloat(@ceil(pane_elevation.RIM_DIP * scale))) + 2;
    const ri = pane_elevation.radiusPx(scale);
    const in: busy_light.Rect = .{
        .left = @max(c.left + m, r.left),
        .top = @max(c.top + ri + m, r.top),
        .right = @min(c.right - m, r.right),
        .bottom = @min(c.bottom - ri - m, r.bottom),
    };
    if (in.right <= in.left or in.bottom <= in.top) return null;
    return in;
}

/// `glowLayer`, composing only the frame round the card's interior when
/// `frame` (T2843), or the whole rectangle. A glide that resizes the lit card
/// rebuilds its layer on every tick, and two composes of the whole rectangle
/// were most of what that tick cost on the compositor arm; the interior they
/// composed twice unblends to nothing.
fn glowLayerOf(
    self: *PaneDesk,
    cards: []const pane_elevation.Card,
    card: usize,
    strips: []const pane_stack_strip.Band,
    style: pane_elevation.CardStyle,
    bar: ?Bar,
    frame: bool,
) ?GlowLayer {
    const desk = self.desk orelse return null;
    if (card >= cards.len or cards.len > Memo.MAX_CARDS or strips.len > Memo.MAX_STRIPS) return null;
    const r = glowRect(cards[card], style.scale, desk.w, desk.h) orelse return null;
    const n: usize = @intCast((r.right - r.left) * (r.bottom - r.top));
    const in: ?busy_light.Rect = if (frame) glowInterior(cards[card], style.scale, r) else null;
    // The pieces composed: the whole rectangle, or the bands above and below
    // the interior and the columns either side of it.
    var parts: [4]busy_light.Rect = undefined;
    var np: usize = 0;
    if (in) |i| {
        for ([_]busy_light.Rect{
            .{ .left = r.left, .top = r.top, .right = r.right, .bottom = i.top },
            .{ .left = r.left, .top = i.bottom, .right = r.right, .bottom = r.bottom },
            .{ .left = r.left, .top = i.top, .right = i.left, .bottom = i.bottom },
            .{ .left = i.right, .top = i.top, .right = r.right, .bottom = i.bottom },
        }) |p| {
            if (p.right <= p.left or p.bottom <= p.top) continue;
            parts[np] = p;
            np += 1;
        }
    } else {
        parts[0] = r;
        np = 1;
    }
    var on = style;
    const one = [_]pane_elevation.Glow{.{ .card = card, .level = 1 }};
    on.glows = &one;
    if (self.glow_trace) self.glow_parts = .{ .{}, .{}, .{}, .{} };
    if (!frame) {
        growList(&self.glow_spare, n) catch return null;
        const layer = self.glow_spare.items[0..n];
        if (!self.composeGlowRects(layer, r, parts[0..np], desk, cards, strips, on, bar)) return null;
        return .{ .rect = r, .canvas = r, .px = layer };
    }
    // The layer this card had last time (T2843): what lies outside every
    // rectangle a moved card, strip or bar changed - and inside the last
    // rectangle - is the pixel it was, so a glide that resizes the lit card
    // composes the band its moving edge sweeps, not the whole frame again.
    const ki: usize = for (self.glow_keep, 0..) |k, i| {
        if (k.memo.valid and k.card == card) break i;
    } else if (self.glow_keep[0].used <= self.glow_keep[1].used) 0 else 1;
    const keep = &self.glow_keep[ki];
    var todo: Memo.Rects = .{ .w = desk.w, .h = desk.h };
    var kept = false;
    const desk_rect: busy_light.Rect = .{ .left = 0, .top = 0, .right = desk.w, .bottom = desk.h };
    if (keep.memo.valid and keep.card == card and holds(desk_rect, keep.canvas)) {
        // The desk paint's trace reads these after it; this is not a paint.
        const why = full_why;
        const permille = full_permille;
        defer {
            full_why = why;
            full_permille = permille;
        }
        switch (keep.memo.dirty(desk.w, desk.h, self.desk_gen, cards, strips, on, bar)) {
            .full => {},
            .rects => |d| {
                kept = true;
                // And what the rectangle grew by, which no layer holds yet.
                var whole: Memo.Rects = .{ .w = desk.w, .h = desk.h };
                whole.add(r.left, r.top, r.right, r.bottom);
                const grown = whole.minus(keep.rect);
                for (parts[0..np]) |p| {
                    for (d.slice()) |q| addMeet(&todo, p, q);
                    for (grown.slice()) |q| addMeet(&todo, p, q);
                }
            },
        }
    }
    if (!kept) for (parts[0..np]) |p| todo.add(p.left, p.top, p.right, p.bottom);
    // The canvas (T2843): a kept layer is updated where it lies, on a canvas
    // that only grows - the frame's old pixels stay put, what the frame no
    // longer covers is cleared, and only those and the composed pieces are
    // new. Before, every build cleared and copied a whole layer the width
    // of the rectangle, and the surface it went up on was remade at each
    // new width.
    var full_upload = !kept;
    var cv = if (kept) keep.canvas else r;
    if (kept and !holds(cv, r)) {
        // Regrown: the old canvas copied into the new one's place.
        cv = growCanvas(cv, r, desk.w, desk.h);
        const cw: usize = @intCast(cv.right - cv.left);
        growList(&self.glow_spare, cw * @as(usize, @intCast(cv.bottom - cv.top))) catch return null;
        @memset(self.glow_spare.items, 0);
        const o = keep.canvas;
        const ow: usize = @intCast(o.right - o.left);
        var y = o.top;
        while (y < o.bottom) : (y += 1) {
            const dst = self.glow_spare.items[@as(usize, @intCast(y - cv.top)) * cw + @as(usize, @intCast(o.left - cv.left)) ..][0..ow];
            @memcpy(dst, keep.px.items[@as(usize, @intCast(y - o.top)) * ow ..][0..ow]);
        }
        std.mem.swap(std.ArrayListUnmanaged(u32), &self.glow_spare, &keep.px);
        full_upload = true;
    } else if (!kept) {
        // Fresh: the interior is transparent, and so is anything not laid.
        growList(&keep.px, n) catch return null;
        @memset(keep.px.items, 0);
    }
    const cn: usize = @as(usize, @intCast(cv.right - cv.left)) * @as(usize, @intCast(cv.bottom - cv.top));
    const layer = keep.px.items[0..cn];
    // What the last frame covered and this one does not goes back to clear;
    // that and the composed pieces are what changed, in cv coordinates.
    self.glow_dirty = .{ .w = cv.right - cv.left, .h = cv.bottom - cv.top };
    if (kept) clearUncovered(layer, cv, keep.parts[0..keep.nparts], parts[0..np], &self.glow_dirty);
    for (todo.slice()) |q| self.glow_dirty.add(q.left - cv.left, q.top - cv.top, q.right - cv.left, q.bottom - cv.top);
    if (!self.composeGlowRects(layer, cv, todo.slice(), desk, cards, strips, on, bar)) {
        keep.memo.valid = false;
        return null;
    }
    const prev_gen = keep.used;
    keep.card = card;
    keep.rect = r;
    keep.canvas = cv;
    keep.parts = parts;
    keep.nparts = np;
    keep.memo.store(desk.w, desk.h, self.desk_gen, cards, strips, on, bar, &.{});
    self.glow_clock +%= 1;
    keep.used = self.glow_clock;
    self.glow_kept = kept;
    const d: ?[]const busy_light.Rect = if (full_upload) null else self.glow_dirty.slice();
    return .{ .rect = r, .canvas = cv, .px = layer, .dirty = d, .keep = @intCast(ki), .prev_gen = prev_gen, .gen = keep.used };
}

/// `a` and `b`'s overlap, if any.
fn meet(a: busy_light.Rect, b: busy_light.Rect) ?busy_light.Rect {
    const o: busy_light.Rect = .{ .left = @max(a.left, b.left), .top = @max(a.top, b.top), .right = @min(a.right, b.right), .bottom = @min(a.bottom, b.bottom) };
    if (o.right <= o.left or o.bottom <= o.top) return null;
    return o;
}

fn addMeet(out: *Memo.Rects, a: busy_light.Rect, b: busy_light.Rect) void {
    const o = meet(a, b) orelse return;
    out.add(o.left, o.top, o.right, o.bottom);
}

/// Compose each of `rects` (inside `r`) lit by `on`'s glow and unlit, and
/// lay the difference into `layer`, rows of `r`'s width. False when the
/// scratch cannot be had.
fn composeGlowRects(
    self: *PaneDesk,
    layer: []u32,
    r: busy_light.Rect,
    rects: []const busy_light.Rect,
    desk: Desk,
    cards: []const pane_elevation.Card,
    strips: []const pane_stack_strip.Band,
    on: pane_elevation.CardStyle,
    bar: ?Bar,
) bool {
    var most: usize = 0;
    for (rects) |p| most = @max(most, @as(usize, @intCast((p.right - p.left) * (p.bottom - p.top))));
    self.glow_unlit_comp = false;
    if (most == 0) return true;
    var dark = on;
    dark.glows = &.{};
    // The unlit picture is the one the last paint composed (T2843), when
    // `comp` holds it as it stands: the same scene with no glow, and no ring
    // laid over it. Then only the lit picture is composed - the swept band
    // of a glide was composed twice a tick, once for nothing.
    const under: ?[]const u32 = self.unlitComp(desk, cards, strips, dark, bar);
    self.glow_unlit_comp = under != null;
    // A lit and an unlit scratch the size of the largest piece.
    growList(&self.glow_px, if (under != null) most else 2 * most) catch return false;
    const glass_band = for (strips) |s| {
        if (s.band and s.glass != null) break true;
    } else false;
    if (glass_band) self.scratch_desk.resize(light_alloc, most) catch return false;
    const prep = self.preparedFor(on);
    const rw: usize = @intCast(r.right - r.left);
    const dw: usize = @intCast(desk.w);
    for (rects, 0..) |p, pi| {
        const pw: usize = @intCast(p.right - p.left);
        const pn: usize = pw * @as(usize, @intCast(p.bottom - p.top));
        const sd: ?[]u32 = if (glass_band) self.scratch_desk.items[0..pn] else null;
        const lit = self.glow_px.items[0..pn];
        const unlit: []u32 = if (under != null) &.{} else self.glow_px.items[most..][0..pn];
        var q0: i64 = 0;
        if (self.glow_trace) _ = w32.QueryPerformanceCounter(&q0);
        if (under == null) composeIn(unlit, sd, desk.pixels(), @intCast(desk.w), p, cards, strips, dark, bar, prep);
        composeIn(lit, sd, desk.pixels(), @intCast(desk.w), p, cards, strips, on, bar, prep);
        if (self.glow_trace) {
            var q1: i64 = 0;
            _ = w32.QueryPerformanceCounter(&q1);
            const k = &self.glow_parts[@min(pi, self.glow_parts.len - 1)];
            k.ticks += q1 - q0;
            k.area += @intCast(pn);
        }
        const ox: usize = @intCast(p.left - r.left);
        const oy: usize = @intCast(p.top - r.top);
        for (0..@as(usize, @intCast(p.bottom - p.top))) |y| {
            const dst = layer[(oy + y) * rw + ox ..][0..pw];
            const below = if (under) |u|
                u[(@as(usize, @intCast(p.top)) + y) * dw + @as(usize, @intCast(p.left)) ..][0..pw]
            else
                unlit[y * pw ..][0..pw];
            for (dst, lit[y * pw ..][0..pw], below) |*d, a, b| d.* = unblend(a, b);
        }
    }
    return true;
}

/// `comp`'s pixels when they are the picture a compose of `dark` lays on
/// `desk` (T2843): the last paint composed that very scene, and laid nothing
/// over it that is still there - no ring (its own layer, or none), and the
/// names are lifted when a paint returns. Null otherwise.
fn unlitComp(
    self: *PaneDesk,
    desk: Desk,
    cards: []const pane_elevation.Card,
    strips: []const pane_stack_strip.Band,
    dark: pane_elevation.CardStyle,
    bar: ?Bar,
) ?[]const u32 {
    if (self.glow_unlit_never_comp) return null;
    const comp = self.comp orelse return null;
    if (comp.w != desk.w or comp.h != desk.h) return null;
    if (!self.lights_apart and self.light_n != 0) return null;
    if (!self.memo.sameScene(desk.w, desk.h, self.desk_gen, cards, strips, dark, bar)) return null;
    return comp.pixels();
}

/// The premultiplied BGRA pixel P, alpha `a`, with P + (1 - a) B = A for the
/// opaque pixels `a_px` (over) and `b_px` (under): the least `a` that keeps
/// every channel of P / a within 0..255.
fn unblend(a_px: u32, b_px: u32) u32 {
    var need: u32 = 0;
    inline for (.{ 0, 8, 16 }) |sh| {
        const a: u32 = (a_px >> sh) & 0xFF;
        const b: u32 = (b_px >> sh) & 0xFF;
        // Brighter than under: the colour can be at most white. Darker: at
        // least black.
        const k: u32 = if (a > b) ((a - b) * 255 + (255 - b) - 1) / (255 - b) else if (a < b) ((b - a) * 255 + b - 1) / b else 0;
        need = @max(need, k);
    }
    if (need == 0) return 0;
    var out: u32 = need << 24;
    inline for (.{ 0, 8, 16 }) |sh| {
        const a: i32 = @intCast((a_px >> sh) & 0xFF);
        const b: i32 = @intCast((b_px >> sh) & 0xFF);
        const p = a - @divTrunc(b * (255 - @as(i32, @intCast(need))) + 127, 255);
        out |= @as(u32, @intCast(std.math.clamp(p, 0, @as(i32, @intCast(need))))) << sh;
    }
    return out;
}

/// `comp` onto the window - through `out` on a translucent one (T1852).
fn blit(self: *PaneDesk, hdc: w32.HDC, origin_x: i32, origin_y: i32, w: i32, h: i32, comp: Dib, desk: Desk, opacity: ?u8) void {
    if (opacity) |o| {
        const out = self.ensureOut(w, h) orelse return;
        desk_palette.translucentSpan(out.pixels(), comp.pixels(), desk.pixels(), o);
        self.out_synced = o;
        // The names go up in this same blit (T2496).
        if (self.names_in_out) |org| self.layNamesOut(out, org[0], org[1]);
        // Through the DC: its alpha is the window's, and a DIB blit from
        // memory is not held to keep that byte.
        _ = w32.BitBlt(hdc, origin_x, origin_y, w, h, out.dc, 0, 0, w32.SRCCOPY);
        return;
    }
    blitPixels(hdc, origin_x, origin_y, comp, .{ .left = 0, .top = 0, .right = w, .bottom = h });
}

/// `r` of `dib` onto the window at its place from `origin`, read from the
/// pixels rather than through the bitmap's DC (T2529). Over a kept section
/// those are the view whose pages were touched long ago; the DC reads
/// through the view GDI mapped for this bitmap, which is new with every
/// size, and faulting its pages in is what the blit of a window-edge drag's
/// step cost. Every row of `r`, so a top-down bitmap's source origin cannot
/// matter.
fn blitPixels(hdc: w32.HDC, origin_x: i32, origin_y: i32, dib: Dib, r: busy_light.Rect) void {
    const c = clipTo(r, dib.w, dib.h) orelse return;
    const h = c.bottom - c.top;
    const bmi = w32.BITMAPINFO{ .bmiHeader = .{
        .biWidth = dib.w,
        .biHeight = -h,
        .biPlanes = 1,
        .biBitCount = 32,
        .biCompression = w32.BI_RGB,
    } };
    const rows = dib.pixels()[@as(usize, @intCast(c.top * dib.w))..];
    // Each window blit on its own clock under the trace (T2952).
    const lap = stall_probe.blitBegin(.stretch, c.right - c.left, h);
    defer lap.end();
    _ = w32.StretchDIBits(
        hdc,
        origin_x + c.left,
        origin_y + c.top,
        c.right - c.left,
        h,
        c.left,
        0,
        c.right - c.left,
        h,
        rows.ptr,
        &bmi,
        w32.DIB_RGB_COLORS,
        w32.SRCCOPY,
    );
}

/// Match the ring caches to `lights` - keeping the ring of a pane whose
/// card has not moved, rebuilding the rest - and re-read the light-free
/// pixels under every ring from `comp`, which was just repainted without
/// them.
fn syncLights(self: *PaneDesk, comp: Dib, lights: []const Light, scale: f32) void {
    const n = @min(lights.len, MAX_LIGHTS);
    var next: [MAX_LIGHTS]LightCache = [_]LightCache{.{}} ** MAX_LIGHTS;
    var claimed = [_]bool{false} ** MAX_LIGHTS;
    var placed = [_]bool{false} ** MAX_LIGHTS;
    // A pane that already had a light keeps its own cache...
    for (lights[0..n], 0..) |l, i| {
        for (self.lights[0..self.light_n], 0..) |c, j| {
            if (claimed[j] or c.key != l.key) continue;
            next[i] = c;
            claimed[j] = true;
            placed[i] = true;
            break;
        }
    }
    // ...a new one reuses a retired cache's buffer, invalidated...
    var spare: usize = 0;
    for (0..n) |i| {
        if (placed[i]) continue;
        while (spare < self.light_n and claimed[spare]) spare += 1;
        if (spare < self.light_n) {
            next[i] = self.lights[spare];
            claimed[spare] = true;
        }
        next[i].w = 0;
    }
    // ...and what nobody took is freed.
    for (self.lights[0..self.light_n], 0..) |*c, j| {
        if (!claimed[j]) c.px.deinit(light_alloc);
    }
    for (lights[0..n], 0..) |l, i| {
        const c = &next[i];
        c.key = l.key;
        c.color = l.color;
        if (!c.sameGeometry(l, scale, comp.w, comp.h)) {
            c.card = l.card;
            c.shape = l.shape;
            c.scale = scale;
            c.w = comp.w;
            c.h = comp.h;
            busy_light.build(light_alloc, &c.px, comp.w, comp.h, l.card, l.shape, scale) catch {
                log.warn("busy light ring build failed", .{});
                c.px.clearRetainingCapacity();
                c.w = 0;
            };
        }
        busy_light.rebase(comp.pixels(), c.px.items);
    }
    self.lights = next;
    self.light_n = n;
}

/// One animation frame of every light (T1899): redraw the ring pixels over
/// their bases in `comp` and blit just the strips they lie in. The window's
/// `WS_CLIPCHILDREN` DC keeps the blit off the panes. A no-op until a full
/// paint has built the caches for the current size.
pub fn paintLightFrame(self: *PaneDesk, hdc: w32.HDC, origin_x: i32, origin_y: i32, head: f32, opacity: ?u8) void {
    const comp = self.comp orelse return;
    // Their own layer (T2626): the desk is not touched at all.
    if (self.lights_apart) {
        if (self.sink) |s| self.sendLights(s, comp.w, comp.h, head);
        return;
    }
    // Translucent (T1852): each strip is re-premultiplied into `out` first,
    // from the desk the last full paint used.
    const tr: ?struct { out: Dib, desk: Desk, o: u8 } = if (opacity) |o| blk: {
        const out = self.out orelse return;
        const desk = self.desk orelse return;
        if (out.w != comp.w or out.h != comp.h or desk.w != comp.w or desk.h != comp.h) return;
        break :blk .{ .out = out, .desk = desk, .o = o };
    } else null;
    // On the compositor (T2509) the strips go up together, after every ring.
    var up: ?Memo.Rects = if (self.sink != null) .{ .w = comp.w, .h = comp.h } else null;
    defer if (up) |*u| self.toSink(self.sink.?, comp, u.slice(), opacity);
    for (self.lights[0..self.light_n]) |*c| {
        if (c.w != comp.w or c.h != comp.h) continue;
        busy_light.apply(comp.pixels(), c.px.items, c.shape, c.color, head);
        for (busy_light.strips(c.card, c.shape, c.scale, comp.w, comp.h)) |r| {
            if (r.right <= r.left or r.bottom <= r.top) continue;
            if (up) |*u| {
                u.add(r.left, r.top, r.right, r.bottom);
                continue;
            }
            const src = if (tr) |t| src: {
                const cw: usize = @intCast(comp.w);
                var y = r.top;
                while (y < r.bottom) : (y += 1) {
                    const a: usize = @as(usize, @intCast(y)) * cw + @as(usize, @intCast(r.left));
                    const b: usize = a + @as(usize, @intCast(r.right - r.left));
                    desk_palette.translucentSpan(t.out.pixels()[a..b], comp.pixels()[a..b], t.desk.pixels()[a..b], t.o);
                }
                break :src t.out.dc;
            } else comp.dc;
            _ = w32.BitBlt(hdc, origin_x + r.left, origin_y + r.top, r.right - r.left, r.bottom - r.top, src, r.left, r.top, w32.SRCCOPY);
        }
    }
}

/// Carry the rings as their own layer (T2626), or back in the desk. A change
/// forgets the composed picture, so the next paint composes the desk whole -
/// without the rings, or with them - and the layer goes up whole the next
/// time it is sent. True when it changed.
pub fn setLightsApart(self: *PaneDesk, on: bool) bool {
    if (self.lights_apart == on) return false;
    self.lights_apart = on;
    self.forget();
    self.lights_w = 0;
    self.lights_h = 0;
    self.lights_laid = null;
    if (!on) fitList(&self.lights_px, 0) catch {};
    return true;
}

/// The rings at `head` into their own layer and up through `s.lights`
/// (T2626): what the last frame laid is cleared, every ring laid again, and
/// only those strips go up - all of it the first time at a size. With no
/// ring left the layer is taken down and its buffer given back.
fn sendLights(self: *PaneDesk, s: Sink, w: i32, h: i32, head: f32) void {
    const up = s.lights orelse return;
    const live = for (self.lights[0..self.light_n]) |*c| {
        if (c.w == w and c.h == h) break true;
    } else false;
    if (!live or w <= 0 or h <= 0) {
        if (self.lights_w != 0) up(s.ctx, &.{}, 0, 0, null);
        self.lights_w = 0;
        self.lights_h = 0;
        self.lights_laid = null;
        fitList(&self.lights_px, 0) catch {};
        return;
    }
    const n = @as(usize, @intCast(w)) * @as(usize, @intCast(h));
    const whole = self.lights_w != w or self.lights_h != h;
    if (whole) {
        fitList(&self.lights_px, n) catch return;
        @memset(self.lights_px.items[0..n], 0);
        self.lights_w = w;
        self.lights_h = h;
        self.lights_laid = null;
    }
    const px = self.lights_px.items[0..n];
    var changed: Memo.Rects = .{ .w = w, .h = h };
    if (self.lights_laid) |prev| for (prev.slice()) |r| {
        clearLayerRect(px, w, r);
        changed.add(r.left, r.top, r.right, r.bottom);
    };
    var laid: Memo.Rects = .{ .w = w, .h = h };
    for (self.lights[0..self.light_n]) |*c| {
        if (c.w != w or c.h != h) continue;
        busy_light.applyLayer(px, c.px.items, c.shape, c.color, head);
        for (busy_light.strips(c.card, c.shape, c.scale, w, h)) |r| {
            laid.add(r.left, r.top, r.right, r.bottom);
            changed.add(r.left, r.top, r.right, r.bottom);
        }
    }
    self.lights_laid = laid;
    up(s.ctx, px, w, h, if (whole) null else changed.slice());
}

/// `r` of a `w`-wide layer back to transparent.
fn clearLayerRect(px: []u32, w: i32, r: busy_light.Rect) void {
    if (r.right <= r.left or r.bottom <= r.top) return;
    const cw: usize = @intCast(w);
    var y = r.top;
    while (y < r.bottom) : (y += 1) {
        const a: usize = @as(usize, @intCast(y)) * cw + @as(usize, @intCast(r.left));
        @memset(px[a..][0..@intCast(r.right - r.left)], 0);
    }
}

/// How many lights the last full paint drew.
pub fn lightCount(self: *const PaneDesk) usize {
    return self.light_n;
}

/// The smallest content-area rectangle holding every light's strips, or
/// null with no light: what a frame's clip is narrowed to.
pub fn lightBounds(self: *const PaneDesk) ?busy_light.Rect {
    const comp = self.comp orelse return null;
    var out: ?busy_light.Rect = null;
    for (self.lights[0..self.light_n]) |*c| {
        for (busy_light.strips(c.card, c.shape, c.scale, comp.w, comp.h)) |r| {
            if (r.right <= r.left or r.bottom <= r.top) continue;
            out = if (out) |o| .{
                .left = @min(o.left, r.left),
                .top = @min(o.top, r.top),
                .right = @max(o.right, r.right),
                .bottom = @max(o.bottom, r.bottom),
            } else r;
        }
    }
    return out;
}

fn ensureComp(self: *PaneDesk, w: i32, h: i32) ?Dib {
    if (self.comp) |c| {
        if (c.w == w and c.h == h) return c;
        c.destroy();
        self.comp = null;
    }
    self.comp_backing.tight = self.live == null and !noCanvas() and !keepBuffers();
    self.comp = Dib.create(w, h, &self.comp_backing);
    return self.comp;
}

fn ensureOut(self: *PaneDesk, w: i32, h: i32) ?Dib {
    if (self.out) |o| {
        if (o.w == w and o.h == h) return o;
        o.destroy();
        self.out = null;
    }
    self.out_synced = null;
    self.out_backing.tight = self.live == null and !noCanvas() and !keepBuffers();
    self.out = Dib.create(w, h, &self.out_backing);
    return self.out;
}

/// The focus glow's buffers fitted to what they hold now (T3150), once per
/// window size rather than once per focus change. The scratch and the spare
/// are rebuilt by every glow build; a kept layer keeps its pixels.
fn fitGlowBuffers(self: *PaneDesk) void {
    fitList(&self.glow_px, 0) catch {};
    fitList(&self.glow_spare, 0) catch {};
    for (&self.glow_keep) |*k| fitList(&k.px, k.px.items.len) catch {};
}

fn ensureDesk(self: *PaneDesk, w: i32, h: i32, is_light: bool, variant: ?desk_palette.Variant) ?Desk {
    if (self.desk) |d| {
        if (d.w == w and d.h == h and self.desk_light == is_light and
            std.meta.eql(self.desk_variant, variant) and
            std.meta.eql(self.desk_fade, self.fade)) return d;
        self.desk = null;
    }
    var tq: [4]i64 = .{ 0, 0, 0, 0 };
    _ = w32.QueryPerformanceCounter(&tq[0]);
    const uw: usize = @intCast(w);
    const uh: usize = @intCast(h);
    // Grown, never shrunk, under a drag: the next step reuses what this one
    // touched. Outside one the buffers fit the window again (T3002), so a
    // maximize does not pin its size until the window closes.
    const fit = self.live == null and !noCanvas() and !keepBuffers();
    if (resizeTraceOn()) resize_trace.line("desk buffers fit={} live={} desk_cap={d} scratch_cap={d} ({d}x{d})", .{
        fit, self.live != null, self.desk_buf.capacity, self.scratch.capacity, w, h,
    });
    if (fit) {
        fitList(&self.desk_buf, uw * uh) catch return null;
        // `composePartial`'s rectangles and the glow's desk band are built
        // afresh each call and grow back to what the next one needs.
        if (self.scratch.capacity >= slack_floor) self.scratch.clearAndFree(light_alloc);
        if (self.scratch_desk.capacity >= slack_floor) self.scratch_desk.clearAndFree(light_alloc);
        self.fitGlowBuffers();
    } else self.desk_buf.resize(light_alloc, uw * uh) catch return null;
    const full: Desk = .{ .px = self.desk_buf.items, .w = w, .h = h };
    _ = w32.QueryPerformanceCounter(&tq[1]);

    // Rendered small and stretched; `deskDownscale` says how small, and its
    // accuracy test holds the stretch to the exact gradient.
    const ds = desk_palette.deskDownscale(uw, uh);
    const sw: usize = @max(uw / ds, 1) + 1;
    const sh: usize = @max(uh / ds, 1) + 1;
    if (fit) fitList(&self.scratch_grad, sw * sh + 3 * uw) catch return null else self.scratch_grad.resize(light_alloc, sw * sh + 3 * uw) catch return null;
    const small = self.scratch_grad.items[0 .. sw * sh];
    self.small_w = sw;
    self.small_h = sh;
    desk_palette.renderDesk(
        small,
        sw,
        sh,
        @floatFromInt(w),
        @floatFromInt(h),
        desk_palette.Palette.forWindow(variant, is_light),
    );
    // The shade crossfade (T3183): the leaving gradient at the same small
    // size, laid over before the stretch - the stretch is linear, so this is
    // the full-size blend at a sixteenth of its cost.
    if (self.fade) |f| fade: {
        self.scratch_fade.resize(light_alloc, sw * sh) catch break :fade;
        desk_palette.renderDesk(
            self.scratch_fade.items,
            sw,
            sh,
            @floatFromInt(w),
            @floatFromInt(h),
            desk_palette.Palette.forWindow(f.from, is_light),
        );
        desk_fade_math.blend(small, self.scratch_fade.items, f.keep);
        self.fade_desks +%= 1;
    } else if (self.scratch_fade.capacity != 0) self.scratch_fade.clearAndFree(light_alloc);
    _ = w32.QueryPerformanceCounter(&tq[2]);
    // Our own bilinear stretch, with the top byte clear (T2520): GDI's
    // `HALFTONE` into a fresh bitmap, and the alpha pass it needed after,
    // were most of a resize step's desk.
    const rest = self.scratch_grad.items[sw * sh ..];
    desk_palette.upscaleDesk(full.px, uw, uh, small, sw, sh, rest[0 .. 2 * uw], rest[2 * uw ..][0..uw]);
    _ = w32.QueryPerformanceCounter(&tq[3]);
    if (resizeTraceOn()) {
        const f = qpcFreq();
        resize_trace.line("desk build create_us={d} render_us={d} scale_us={d} ({d}x{d})", .{
            @divTrunc((tq[1] - tq[0]) * 1_000_000, f),
            @divTrunc((tq[2] - tq[1]) * 1_000_000, f),
            @divTrunc((tq[3] - tq[2]) * 1_000_000, f),
            w,
            h,
        });
    }
    self.desk_gen +%= 1;
    self.desk = full;
    self.desk_light = is_light;
    self.desk_variant = variant;
    self.desk_fade = self.fade;
    return full;
}

test "T2577: a window-edge drag's canvas holds still, grows with headroom, and goes with the drag" {
    const testing = std.testing;
    var px = [_]u32{0};
    var d: PaneDesk = .{};
    try testing.expectEqual([2]i32{ 800, 600 }, d.canvas(800, 600));
    // The drag starts on the desk already cached, so its first step reuses it.
    d.desk = .{ .px = &px, .w = 800, .h = 600 };
    d.liveResize(true);
    try testing.expectEqual([2]i32{ 800, 600 }, d.canvas(800, 600));
    try testing.expectEqual([2]i32{ 800, 600 }, d.canvas(700, 500));
    // Outgrown: past the window by an eighth (64 px at least), one axis at a time.
    try testing.expectEqual([2]i32{ 812 + 101, 600 }, d.canvas(812, 590));
    try testing.expectEqual([2]i32{ 913, 600 }, d.canvas(900, 600));
    try testing.expectEqual([2]i32{ 913, 601 + 75 }, d.canvas(400, 601));
    try testing.expectEqual(@as(i32, 300 + 64), canvasGrow(300));
    // The drag over, the desk is the window's size again.
    d.liveResize(false);
    try testing.expectEqual([2]i32{ 700, 500 }, d.canvas(700, 500));
    // With nothing cached, the first step lays the canvas out from the window.
    d.desk = null;
    d.liveResize(true);
    try testing.expectEqual([2]i32{ 900, 675 }, d.canvas(800, 600));
}

test "T2448: the desk memo matches the same inputs and nothing else" {
    const testing = std.testing;
    var m: Memo = .{};
    var cards = [_]pane_elevation.Card{
        .{ .left = 0, .top = 0, .right = 100, .bottom = 80 },
        .{ .left = 110, .top = 0, .right = 200, .bottom = 80, .shadow = 0.5 },
    };
    const glows = [_]pane_elevation.Glow{.{ .card = 0, .level = 1 }};
    const style: pane_elevation.CardStyle = .{ .fill = .{ .r = 1, .g = 2, .b = 3 }, .is_light = false, .scale = 1, .glows = &glows };
    const strips = [_]pane_stack_strip.Band{};
    const lights = [_]Light{};

    try testing.expect(!m.matches(300, 100, 1, &cards, &strips, style, null, &lights));
    m.store(300, 100, 1, &cards, &strips, style, null, &lights);
    try testing.expect(m.matches(300, 100, 1, &cards, &strips, style, null, &lights));

    // A card one pixel over, a new desk, another size, a lit bar, a glow
    // mid-fade: each is a different picture.
    var moved = cards;
    moved[1].left += 1;
    try testing.expect(!m.matches(300, 100, 1, &moved, &strips, style, null, &lights));
    try testing.expect(!m.matches(300, 100, 2, &cards, &strips, style, null, &lights));
    try testing.expect(!m.matches(301, 100, 1, &cards, &strips, style, null, &lights));
    const bar: Bar = .{ .core = .{ .left = 100, .top = 0, .right = 110, .bottom = 80 }, .color = .{ .r = 9, .g = 9, .b = 9 }, .strength = .drag };
    try testing.expect(!m.matches(300, 100, 1, &cards, &strips, style, bar, &lights));
    var fading = style;
    const half = [_]pane_elevation.Glow{.{ .card = 0, .level = 0.5 }};
    fading.glows = &half;
    try testing.expect(!m.matches(300, 100, 1, &cards, &strips, fading, null, &lights));

    // A grid too big to remember is composed every time.
    var many: [Memo.MAX_CARDS + 1]pane_elevation.Card = undefined;
    for (&many) |*c| c.* = cards[0];
    m.store(300, 100, 1, &many, &strips, style, null, &lights);
    try testing.expect(!m.matches(300, 100, 1, &many, &strips, style, null, &lights));
}

test "T2454: composing only the rectangle that changed paints exactly what a whole compose does" {
    const testing = std.testing;
    const w = 960;
    const h = 460;
    const desk = try testing.allocator.alloc(u32, w * h);
    defer testing.allocator.free(desk);
    // A desk with detail everywhere, so a misplaced copy cannot hide.
    for (0..h) |y| for (0..w) |x| {
        desk[y * w + x] = @as(u32, @intCast(x % 256)) << 16 | @as(u32, @intCast(y % 256)) << 8 | @as(u32, @intCast((x * 3 + y) % 256));
    };
    const full = try testing.allocator.alloc(u32, w * h);
    defer testing.allocator.free(full);
    const comp = try testing.allocator.alloc(u32, w * h);
    defer testing.allocator.free(comp);
    var scratch: std.ArrayListUnmanaged(u32) = .empty;
    defer scratch.deinit(light_alloc);
    var scratch_desk: std.ArrayListUnmanaged(u32) = .empty;
    defer scratch_desk.deinit(light_alloc);

    const page: color_math.Rgb = .{ .r = 240, .g = 240, .b = 236 };
    const head: color_math.Rgb = .{ .r = 50, .g = 54, .b = 60 };
    const base_cards = [_]pane_elevation.Card{
        // Two big cards either side of the dragged divider, a head band on
        // each (glass on the first)...
        .{ .left = 10, .top = 10, .right = 330, .bottom = 450, .head = head, .head_bottom = 40, .head_glass = true },
        .{ .left = 345, .top = 10, .right = 665, .bottom = 450, .fill = page, .head = head, .head_bottom = 34 },
        // ...a big faded sheet and a strength-faded shadow stacked beside
        // them, and a card too small for its edges alone.
        .{ .left = 680, .top = 10, .right = 870, .bottom = 225, .sheet = .{ .fade = 0.3 } },
        .{ .left = 680, .top = 240, .right = 870, .bottom = 450, .shadow = 0.4 },
        .{ .left = 300, .top = 380, .right = 316, .bottom = 420 },
    };
    const base_strips_all = [_]pane_stack_strip.Band{
        .{ .tab = .{ .left = 880, .top = 10, .right = 900, .bottom = 450 }, .axis = .horizontal, .rgb = .{ .r = 60, .g = 60, .b = 70 }, .leads = false },
        .{ .tab = .{ .left = 902, .top = 10, .right = 920, .bottom = 450 }, .axis = .horizontal, .rgb = .{ .r = 60, .g = 60, .b = 70 }, .leads = false, .glass = .{ .bg = .{ .r = 20, .g = 20, .b = 24 }, .sheet = .{} } },
        // The fourth card gliding into its strip: only its blade shadow.
        .{ .tab = .{ .left = 680, .top = 240, .right = 870, .bottom = 450 }, .axis = .horizontal, .rgb = .{ .r = 60, .g = 60, .b = 70 }, .leads = false, .collapse = 0.5, .band = false },
    };
    const base_bar: Bar = .{ .core = .{ .left = 333, .top = 200, .right = 341, .bottom = 260 }, .color = .{ .r = 90, .g = 140, .b = 250 }, .strength = .drag };
    const glow0 = [_]pane_elevation.Glow{.{ .card = 1, .level = 1 }};
    const glow1 = [_]pane_elevation.Glow{ .{ .card = 2, .level = 0.6 }, .{ .card = 1, .level = 0.4 } };

    const Case = struct {
        name: []const u8,
        dx: i32 = 0,
        dy: i32 = 0,
        slide: i32 = 0,
        small: i32 = 0,
        glow_moves: bool = false,
        bar_moves: bool = false,
        strip_moves: bool = false,
        /// The fourth card a frame further into its strip.
        glides: bool = false,
        /// A page recoloured and a shadow strength mid-glide: the whole card.
        recolor: bool = false,
        /// Whether only edge bands should be redone, not whole cards.
        bands: bool = false,
    };
    const cases = [_]Case{
        .{ .name = "divider dragged", .dx = 9, .bar_moves = true, .bands = true },
        .{ .name = "divider dragged back", .dx = -23, .bands = true },
        .{ .name = "stacked divider dragged", .dy = 14, .bands = true },
        .{ .name = "card slid whole", .slide = 17, .bands = true },
        .{ .name = "small card grows", .small = 6 },
        .{ .name = "page and shadow restyled", .recolor = true },
        .{ .name = "focus fading over", .glow_moves = true, .bands = true },
        .{ .name = "a strip gliding", .strip_moves = true },
        .{ .name = "a card gliding into its strip", .glides = true, .bands = true },
        .{ .name = "card off the left edge", .dx = -340 },
    };
    var partials: usize = 0;
    // With no glass band among the strips, a partial compose copies the desk
    // past the solid interiors (T2744), into a scratch that holds a sentinel
    // there rather than the desk: the fill must cover every such pixel.
    for ([_]bool{ true, false }) |glass_band| for ([_]bool{ false, true }) |glass| for ([_]f32{ 1, 1.5 }) |scale| for (cases) |cs| {
        var base_strips = base_strips_all;
        if (!glass_band) base_strips[1].glass = null;
        try scratch.resize(light_alloc, w * h);
        @memset(scratch.items, 0xDEAD_BEEF);
        const style0: pane_elevation.CardStyle = .{ .fill = .{ .r = 24, .g = 26, .b = 30 }, .is_light = false, .scale = scale, .glass = glass, .glows = &glow0 };
        var style1 = style0;
        if (cs.glow_moves) style1.glows = &glow1;
        var cards1 = base_cards;
        if (cs.dx > -100) {
            cards1[0].right += cs.dx;
            cards1[1].left += cs.dx;
        } else {
            cards1[0].left += cs.dx;
            cards1[0].right += cs.dx;
        }
        cards1[2].bottom += cs.dy;
        cards1[3].top += cs.dy;
        cards1[2].left += cs.slide;
        cards1[2].right += cs.slide;
        cards1[4].right += cs.small;
        if (cs.glides) {
            cards1[3].right -= 15;
            cards1[3].shadow = 0.5;
        }
        if (cs.recolor) {
            cards1[1].fill = .{ .r = 250, .g = 250, .b = 250 };
            cards1[3].shadow = 0.7;
        }
        var strips1 = base_strips;
        if (cs.strip_moves) {
            strips1[0].collapse = 0.5;
            strips1[0].band = false;
            strips1[1].tab.left -= 4;
        }
        if (cs.glides) {
            strips1[2].tab.right -= 15;
            strips1[2].collapse = 0.6;
        }
        var bar1 = base_bar;
        if (cs.bar_moves) {
            bar1.core.left += cs.dx;
            bar1.core.right += cs.dx;
        }

        // The picture before, as the memo remembers it...
        var m: Memo = .{};
        compose(comp, desk, w, h, &base_cards, &base_strips, style0, base_bar, null);
        m.store(w, h, 1, &base_cards, &base_strips, style0, base_bar, &.{});
        // ...the picture after, composed whole...
        compose(full, desk, w, h, &cards1, &strips1, style1, bar1, null);
        // ...and only over what changed.
        const p = m.dirty(w, h, 1, &cards1, &strips1, style1, bar1);
        switch (p) {
            .full => compose(comp, desk, w, h, &cards1, &strips1, style1, bar1, null),
            .rects => |r| {
                partials += 1;
                // Edge bands alone: a quarter of the window at most, where
                // the two whole cards they edge would be most of it.
                if (cs.bands) try testing.expect(r.area() * 4 < @as(i64, w) * h);
                // A glow's fade is thinner still (T2370): the glow and the
                // rim, not the shadow's reach or the corner patch's depth.
                if (cs.glow_moves) try testing.expect(r.area() * 6 < @as(i64, w) * h);
                // Through a prepared patch, as the window composes: the same
                // pixels as the whole compose that built its own.
                var prep = pane_elevation.prepare(style1);
                defer prep.deinit();
                try testing.expect(composeRects(&scratch, &scratch_desk, comp, desk, w, r.slice(), &cards1, &strips1, style1, bar1, &.{}, w, h, &prep, .auto));
            },
        }
        for (full, comp, 0..) |a, b, i| if (a != b) {
            std.debug.print("{s} glass={} scale={d}: first difference at ({d},{d}): {x} vs {x}\n", .{ cs.name, glass, scale, i % w, i / w, a, b });
            return error.TestExpectedEqual;
        };
    };
    // Every case is one a glide makes, and each of them took the partial path.
    try testing.expectEqual(@as(usize, 2 * 2 * 2 * cases.len), partials);

    // What the whole picture depends on is never patched.
    const base_strips = base_strips_all;
    var m: Memo = .{};
    const style: pane_elevation.CardStyle = .{ .fill = .{ .r = 24, .g = 26, .b = 30 }, .is_light = false, .scale = 1 };
    m.store(w, h, 1, &base_cards, &base_strips, style, null, &.{});
    try testing.expect(m.dirty(w, h, 2, &base_cards, &base_strips, style, null) == .full);
    try testing.expect(m.dirty(w, h, 1, base_cards[0..3], &base_strips, style, null) == .full);
    var lit = style;
    lit.is_light = true;
    try testing.expect(m.dirty(w, h, 1, &base_cards, &base_strips, lit, null) == .full);
    // Nothing composed changed (a light moved, say): no rectangle at all.
    const same = m.dirty(w, h, 1, &base_cards, &base_strips, style, null);
    try testing.expect(same == .rects and same.rects.len == 0);
}

test "T2941: a fold that re-lays the whole row patches the bands round the edges, the same as a whole compose" {
    const testing = std.testing;
    // A 4K row's widths, in a short buffer so the test stays quick.
    const w = 3000;
    const h = 320;
    const desk = try testing.allocator.alloc(u32, w * h);
    defer testing.allocator.free(desk);
    for (0..h) |y| for (0..w) |x| {
        desk[y * w + x] = @as(u32, @intCast(x % 256)) << 16 | @as(u32, @intCast(y % 256)) << 8 | @as(u32, @intCast((x * 3 + y * 7) % 256));
    };
    const full = try testing.allocator.alloc(u32, w * h);
    defer testing.allocator.free(full);
    const comp = try testing.allocator.alloc(u32, w * h);
    defer testing.allocator.free(comp);
    var scratch: std.ArrayListUnmanaged(u32) = .empty;
    defer scratch.deinit(light_alloc);
    var scratch_desk: std.ArrayListUnmanaged(u32) = .empty;
    defer scratch_desk.deinit(light_alloc);

    const page: color_math.Rgb = .{ .r = 240, .g = 240, .b = 236 };
    const nav: color_math.Rgb = .{ .r = 200, .g = 200, .b = 205 };
    // terminal | viewer | terminal | terminal | terminal, 15 px gutters.
    const row = [_]pane_elevation.Card{
        .{ .left = 10, .top = 10, .right = 580, .bottom = 310 },
        .{ .left = 595, .top = 10, .right = 1165, .bottom = 310, .fill = page, .head = nav, .head_bottom = 40 },
        .{ .left = 1180, .top = 10, .right = 1750, .bottom = 310 },
        .{ .left = 1765, .top = 10, .right = 2335, .bottom = 310 },
        .{ .left = 2350, .top = 10, .right = 2920, .bottom = 310 },
    };
    // The tick the third card folds: it leaves the row, its blade appears at
    // the far end, and the four left re-lay over the room at once - every
    // edge jumps, the shape that composed a 4K desk whole.
    const relaid = [_]pane_elevation.Card{
        .{ .left = 10, .top = 10, .right = 715, .bottom = 310 },
        .{ .left = 730, .top = 10, .right = 1435, .bottom = 310, .fill = page, .head = nav, .head_bottom = 40 },
        .{ .left = 1450, .top = 10, .right = 2155, .bottom = 310 },
        .{ .left = 2170, .top = 10, .right = 2875, .bottom = 310 },
    };
    const rgb: color_math.Rgb = .{ .r = 60, .g = 60, .b = 70 };
    const blade: pane_stack_strip.Band = .{ .tab = .{ .left = 2885, .top = 10, .right = 2920, .bottom = 310 }, .axis = .horizontal, .rgb = rgb, .leads = false, .collapse = 0.2, .band = false };
    // And a glass sheet that thins on the card that lost focus: that pair is
    // not alike, so its span stays whole - still the same picture.
    var unfocused = relaid;
    unfocused[3].sheet = .{ .t = 0.15 };

    const Case = struct {
        name: []const u8,
        cards1: []const pane_elevation.Card,
        strips1: []const pane_stack_strip.Band,
        /// Off glass, at least: patched over well under half the desk.
        small: bool = true,
        /// On glass too.
        small_on_glass: bool = true,
    };
    const cases = [_]Case{
        .{ .name = "fold re-lays the row", .cards1 = &relaid, .strips1 = &.{blade} },
        // The last card narrowing past its corners is that card whole, both
        // places; the rest is still bands.
        .{ .name = "row re-lays, the last card narrows", .cards1 = &[_]pane_elevation.Card{ relaid[0], relaid[1], relaid[2], relaid[3], .{ .left = 2885, .top = 10, .right = 2990, .bottom = 310 } }, .strips1 = &.{}, .small = false, .small_on_glass = false },
        .{ .name = "a sheet thins as the row re-lays", .cards1 = &unfocused, .strips1 = &.{blade}, .small_on_glass = false },
    };
    for ([_]bool{ false, true }) |glass| for ([_]f32{ 1, 1.5 }) |scale| for (cases) |cs| {
        const glow = [_]pane_elevation.Glow{.{ .card = 0, .level = 1 }};
        const style: pane_elevation.CardStyle = .{ .fill = .{ .r = 24, .g = 26, .b = 30 }, .is_light = false, .scale = scale, .glass = glass, .glows = &glow };
        var m: Memo = .{};
        compose(comp, desk, w, h, &row, &.{}, style, null, null);
        m.store(w, h, 1, &row, &.{}, style, null, &.{});
        compose(full, desk, w, h, cs.cards1, cs.strips1, style, null, null);
        const small = if (glass) cs.small_on_glass else cs.small;
        const r = switch (m.dirty(w, h, 1, cs.cards1, cs.strips1, style, null)) {
            // Whole is still the right picture where a pair changed its look.
            .full => if (small) {
                std.debug.print("{s} glass={} scale={d}: composed whole ({s}, {d}/1000)\n", .{ cs.name, glass, scale, @tagName(full_why), full_permille });
                return error.TestExpectedEqual;
            } else continue,
            .rects => |r| r,
        };
        // Well under half the desk, where the swept spans were nearly all of it.
        if (small) {
            if (r.area() * 2 >= @as(i64, w) * h) {
                std.debug.print("{s} glass={} scale={d}: patched {d} of {d} px\n", .{ cs.name, glass, scale, r.area(), w * h });
                return error.TestExpectedEqual;
            }
        }
        var prep = pane_elevation.prepare(style);
        defer prep.deinit();
        try testing.expect(composeRects(&scratch, &scratch_desk, comp, desk, w, r.slice(), cs.cards1, cs.strips1, style, null, &.{}, w, h, &prep, .auto));
        for (full, comp, 0..) |a, b, i| if (a != b) {
            std.debug.print("{s} glass={} scale={d}: first difference at ({d},{d}): {x} vs {x}\n", .{ cs.name, glass, scale, i % w, i / w, a, b });
            return error.TestExpectedEqual;
        };
    };
}

test "T2732: a card or strip that comes or goes is composed over its own reach, the same as a whole compose" {
    const testing = std.testing;
    const w = 960;
    const h = 460;
    const desk = try testing.allocator.alloc(u32, w * h);
    defer testing.allocator.free(desk);
    for (0..h) |y| for (0..w) |x| {
        desk[y * w + x] = @as(u32, @intCast(x % 256)) << 16 | @as(u32, @intCast(y % 256)) << 8 | @as(u32, @intCast((x * 5 + y) % 256));
    };
    const full = try testing.allocator.alloc(u32, w * h);
    defer testing.allocator.free(full);
    const comp = try testing.allocator.alloc(u32, w * h);
    defer testing.allocator.free(comp);
    var scratch: std.ArrayListUnmanaged(u32) = .empty;
    defer scratch.deinit(light_alloc);
    var scratch_desk: std.ArrayListUnmanaged(u32) = .empty;
    defer scratch_desk.deinit(light_alloc);

    // A row of four cards; the second is folding into a strip at the far end.
    const row = [_]pane_elevation.Card{
        .{ .left = 10, .top = 10, .right = 300, .bottom = 450 },
        .{ .left = 315, .top = 10, .right = 520, .bottom = 450, .fill = .{ .r = 240, .g = 240, .b = 236 } },
        .{ .left = 535, .top = 10, .right = 740, .bottom = 450 },
        .{ .left = 755, .top = 10, .right = 900, .bottom = 450, .shadow = 0.5 },
    };
    const rgb: color_math.Rgb = .{ .r = 60, .g = 60, .b = 70 };
    const at_rest: pane_stack_strip.Band = .{ .tab = .{ .left = 905, .top = 10, .right = 925, .bottom = 450 }, .axis = .horizontal, .rgb = rgb, .leads = false };
    const glass_rest: pane_stack_strip.Band = .{ .tab = .{ .left = 928, .top = 10, .right = 948, .bottom = 450 }, .axis = .horizontal, .rgb = rgb, .leads = false, .glass = .{ .bg = .{ .r = 20, .g = 20, .b = 24 }, .sheet = .{} } };
    const gliding: pane_stack_strip.Band = .{ .tab = .{ .left = 315, .top = 10, .right = 520, .bottom = 450 }, .axis = .horizontal, .rgb = rgb, .leads = false, .collapse = 0.1, .band = false };

    const Case = struct {
        name: []const u8,
        cards0: []const pane_elevation.Card,
        strips0: []const pane_stack_strip.Band,
        cards1: []const pane_elevation.Card,
        strips1: []const pane_stack_strip.Band,
        glows1: []const pane_elevation.Glow = &.{.{ .card = 0, .level = 1 }},
    };
    // A fold's first frame: the strip appears as a blade shadow, and the card
    // that will fold narrows and its neighbour moves up in the same frame.
    var narrowed = row;
    narrowed[1].right -= 12;
    narrowed[1].shadow = 0.9;
    narrowed[2].left -= 12;
    var gliding1 = gliding;
    gliding1.tab.right -= 12;
    // A fold's last frame: the folded card leaves the row, its strip comes
    // to rest, and the glow (on the card after it) shifts index.
    const after = [_]pane_elevation.Card{ row[0], row[2], row[3] };
    var resting = gliding;
    resting.tab = .{ .left = 882, .top = 10, .right = 902, .bottom = 450 };
    resting.band = true;
    resting.collapse = 1;
    const cases = [_]Case{
        .{ .name = "fold starts", .cards0 = &row, .strips0 = &.{ at_rest, glass_rest }, .cards1 = &narrowed, .strips1 = &.{ gliding1, at_rest, glass_rest } },
        .{ .name = "fold ends", .cards0 = &narrowed, .strips0 = &.{ gliding1, at_rest, glass_rest }, .cards1 = &after, .strips1 = &.{ resting, at_rest, glass_rest }, .glows1 = &.{.{ .card = 1, .level = 1 }} },
        .{ .name = "card leaves, nothing else moves", .cards0 = &row, .strips0 = &.{at_rest}, .cards1 = &after, .strips1 = &.{at_rest} },
        .{ .name = "card arrives", .cards0 = &after, .strips0 = &.{}, .cards1 = &row, .strips1 = &.{} },
        .{ .name = "a strip goes away", .cards0 = &row, .strips0 = &.{ at_rest, glass_rest }, .cards1 = &row, .strips1 = &.{glass_rest} },
    };
    for ([_]bool{ false, true }) |glass| for ([_]f32{ 1, 1.5 }) |scale| for (cases) |cs| {
        const glow0 = [_]pane_elevation.Glow{.{ .card = 0, .level = 1 }};
        const style0: pane_elevation.CardStyle = .{ .fill = .{ .r = 24, .g = 26, .b = 30 }, .is_light = false, .scale = scale, .glass = glass, .glows = &glow0 };
        var style1 = style0;
        style1.glows = cs.glows1;
        var m: Memo = .{};
        compose(comp, desk, w, h, cs.cards0, cs.strips0, style0, null, null);
        m.store(w, h, 1, cs.cards0, cs.strips0, style0, null, &.{});
        compose(full, desk, w, h, cs.cards1, cs.strips1, style1, null, null);
        const p = m.dirty(w, h, 1, cs.cards1, cs.strips1, style1, null);
        const r = switch (p) {
            .full => {
                std.debug.print("{s} glass={} scale={d}: composed whole\n", .{ cs.name, glass, scale });
                return error.TestExpectedEqual;
            },
            .rects => |r| r,
        };
        // Patched, not the whole desk again.
        try testing.expect(r.area() * 4 <= @as(i64, w) * h * 3);
        var prep = pane_elevation.prepare(style1);
        defer prep.deinit();
        try testing.expect(composeRects(&scratch, &scratch_desk, comp, desk, w, r.slice(), cs.cards1, cs.strips1, style1, null, &.{}, w, h, &prep, .auto));
        for (full, comp, 0..) |a, b, i| if (a != b) {
            std.debug.print("{s} glass={} scale={d}: first difference at ({d},{d}): {x} vs {x}\n", .{ cs.name, glass, scale, i % w, i / w, a, b });
            return error.TestExpectedEqual;
        };
    };

    // Two at once is a different grid.
    var m: Memo = .{};
    const style: pane_elevation.CardStyle = .{ .fill = .{ .r = 24, .g = 26, .b = 30 }, .is_light = false, .scale = 1 };
    m.store(w, h, 1, &row, &.{}, style, null, &.{});
    try testing.expect(m.dirty(w, h, 1, row[0..2], &.{}, style, null) == .full);
    try testing.expect(m.dirty(w, h, 1, &row, &.{ at_rest, glass_rest }, style, null) == .full);
}

test "T2732: overlapping rects are each laid once, and every pixel of their union is what a whole compose lays" {
    const testing = std.testing;
    const w = 640;
    const h = 360;
    const desk = try testing.allocator.alloc(u32, w * h);
    defer testing.allocator.free(desk);
    for (desk, 0..) |*p, i| p.* = @truncate((i *% 2654435761) & 0x00FF_FFFF);
    const full = try testing.allocator.alloc(u32, w * h);
    defer testing.allocator.free(full);
    const comp = try testing.allocator.alloc(u32, w * h);
    defer testing.allocator.free(comp);
    var scratch: std.ArrayListUnmanaged(u32) = .empty;
    defer scratch.deinit(light_alloc);
    var scratch_desk: std.ArrayListUnmanaged(u32) = .empty;
    defer scratch_desk.deinit(light_alloc);
    const cards = [_]pane_elevation.Card{
        .{ .left = 10, .top = 10, .right = 230, .bottom = 350 },
        .{ .left = 245, .top = 10, .right = 420, .bottom = 350, .shadow = 0.7 },
        .{ .left = 435, .top = 10, .right = 600, .bottom = 350 },
    };
    const rgb: color_math.Rgb = .{ .r = 60, .g = 60, .b = 70 };
    const strips = [_]pane_stack_strip.Band{
        .{ .tab = .{ .left = 245, .top = 10, .right = 420, .bottom = 350 }, .axis = .horizontal, .rgb = rgb, .leads = false, .collapse = 0.4, .band = false },
        .{ .tab = .{ .left = 605, .top = 10, .right = 625, .bottom = 350 }, .axis = .horizontal, .rgb = rgb, .leads = false, .glass = .{ .bg = .{ .r = 20, .g = 20, .b = 24 }, .sheet = .{} } },
    };
    // Two bands crossing at a shadow's corner, one inside another, two the
    // same, two that only touch, and one over the buffer's corner.
    const rects = [_]busy_light.Rect{
        .{ .left = 200, .top = 0, .right = 280, .bottom = 360 },
        .{ .left = 180, .top = 0, .right = 470, .bottom = 40 },
        .{ .left = 220, .top = 5, .right = 260, .bottom = 30 },
        .{ .left = 400, .top = 300, .right = 460, .bottom = 360 },
        .{ .left = 400, .top = 300, .right = 460, .bottom = 360 },
        .{ .left = 460, .top = 300, .right = 500, .bottom = 360 },
        .{ .left = 590, .top = 0, .right = 640, .bottom = 60 },
        .{ .left = 600, .top = 20, .right = 640, .bottom = 360 },
    };
    for ([_]bool{ false, true }) |glass| for ([_]f32{ 1, 1.5 }) |scale| {
        const style: pane_elevation.CardStyle = .{ .fill = .{ .r = 24, .g = 26, .b = 30 }, .is_light = false, .scale = scale, .glass = glass };
        compose(full, desk, w, h, &cards, &strips, style, null, null);
        @memcpy(comp, full);
        for (rects) |r| for (@intCast(r.top)..@intCast(r.bottom)) |y| @memset(comp[y * w + @as(usize, @intCast(r.left)) ..][0..@intCast(r.right - r.left)], 0xDEAD_BEEF);
        var prep = pane_elevation.prepare(style);
        defer prep.deinit();
        try testing.expect(composeRects(&scratch, &scratch_desk, comp, desk, w, &rects, &cards, &strips, style, null, &.{}, w, h, &prep, .none));
        try testing.expectEqualSlices(u32, full, comp);
        // T2946: the same rects shared among workers, banded by rows - one
        // worker and three, so a band per thread and several.
        if (!@import("builtin").single_threaded) for ([_]usize{ 1, 3 }) |nw| {
            var pool: std.Thread.Pool = undefined;
            try pool.init(.{ .allocator = testing.allocator, .n_jobs = nw });
            defer pool.deinit();
            for (rects) |r| for (@intCast(r.top)..@intCast(r.bottom)) |y| @memset(comp[y * w + @as(usize, @intCast(r.left)) ..][0..@intCast(r.right - r.left)], 0xDEAD_BEEF);
            try testing.expect(composeRects(&scratch, &scratch_desk, comp, desk, w, &rects, &cards, &strips, style, null, &.{}, w, h, &prep, .{ .pool = .{ .pool = &pool, .workers = nw } }));
            try testing.expectEqualSlices(u32, full, comp);
        };
    };

    // The pieces of one rect less another are disjoint, inside it, clear of
    // the other, and make up the rest of its area.
    const a: busy_light.Rect = .{ .left = 0, .top = 0, .right = 100, .bottom = 80 };
    for ([_]busy_light.Rect{
        .{ .left = 20, .top = 10, .right = 60, .bottom = 50 },
        .{ .left = -10, .top = 30, .right = 200, .bottom = 40 },
        .{ .left = 100, .top = 0, .right = 150, .bottom = 80 },
        .{ .left = -5, .top = -5, .right = 105, .bottom = 85 },
    }) |o| {
        var p: Pieces = .{};
        p.items[0] = a;
        p.len = 1;
        try testing.expect(p.subtract(o));
        var area: i64 = 0;
        for (p.slice(), 0..) |x, i| {
            try testing.expect(x.left >= a.left and x.right <= a.right and x.top >= a.top and x.bottom <= a.bottom);
            try testing.expect(x.right <= o.left or x.left >= o.right or x.bottom <= o.top or x.top >= o.bottom);
            for (p.slice()[i + 1 ..]) |y| try testing.expect(x.right <= y.left or x.left >= y.right or x.bottom <= y.top or x.top >= y.bottom);
            area += Memo.Rects.areaOf(x);
        }
        const il = @max(a.left, o.left);
        const it = @max(a.top, o.top);
        const ir = @min(a.right, o.right);
        const ib = @min(a.bottom, o.bottom);
        const inter: i64 = if (ir > il and ib > it) @as(i64, ir - il) * (ib - it) else 0;
        try testing.expectEqual(Memo.Rects.areaOf(a) - inter, area);
    }
}

test "T4024: a whole compose shared among workers by row bands is the serial compose, to the bit" {
    const testing = std.testing;
    if (@import("builtin").single_threaded) return error.SkipZigTest;
    // Tall enough to cut into many bands, so a band edge runs through the
    // cards' rounded corners, their shadows, a blade and the bar's glow.
    const w = 640;
    const h = 420;
    const desk = try testing.allocator.alloc(u32, w * h);
    defer testing.allocator.free(desk);
    for (desk, 0..) |*p, i| p.* = @truncate((i *% 2654435761) & 0x00FF_FFFF);
    const full = try testing.allocator.alloc(u32, w * h);
    defer testing.allocator.free(full);
    const comp = try testing.allocator.alloc(u32, w * h);
    defer testing.allocator.free(comp);
    const page: color_math.Rgb = .{ .r = 250, .g = 250, .b = 250 };
    const nav: color_math.Rgb = .{ .r = 230, .g = 232, .b = 236 };
    const cards = [_]pane_elevation.Card{
        .{ .left = 10, .top = 12, .right = 230, .bottom = 200 },
        .{ .left = 245, .top = 12, .right = 420, .bottom = 410, .shadow = 0.7, .fill = page, .head = nav, .head_bottom = 52 },
        .{ .left = 10, .top = 215, .right = 230, .bottom = 410 },
        .{ .left = 435, .top = 12, .right = 600, .bottom = 410 },
    };
    const rgb: color_math.Rgb = .{ .r = 60, .g = 60, .b = 70 };
    const strips = [_]pane_stack_strip.Band{
        .{ .tab = .{ .left = 605, .top = 12, .right = 625, .bottom = 410 }, .axis = .horizontal, .rgb = rgb, .leads = false, .collapse = 0.4 },
    };
    const bar: Bar = .{ .core = .{ .left = 231, .top = 12, .right = 244, .bottom = 410 }, .color = .{ .r = 90, .g = 140, .b = 250 }, .strength = .drag };
    const glow = [_]pane_elevation.Glow{.{ .card = 1, .level = 1 }};
    for ([_]bool{ false, true }) |glass| for ([_]f32{ 1, 1.5 }) |scale| {
        const style: pane_elevation.CardStyle = .{ .fill = .{ .r = 24, .g = 26, .b = 30 }, .is_light = false, .scale = scale, .glass = glass, .glows = &glow };
        var prep = pane_elevation.prepare(style);
        defer prep.deinit();
        compose(full, desk, w, h, &cards, &strips, style, bar, &prep);
        for ([_]usize{ 1, 3 }) |nw| {
            var pool: std.Thread.Pool = undefined;
            try pool.init(.{ .allocator = testing.allocator, .n_jobs = nw });
            defer pool.deinit();
            @memset(comp, 0xDEAD_BEEF);
            try testing.expect(composeWholeShared(comp, desk, w, h, &cards, &strips, style, bar, &prep, .{ .pool = .{ .pool = &pool, .workers = nw } }));
            try testing.expectEqualSlices(u32, full, comp);
        }
    };
    // The caller's alone: no workers, or a glass band (it reads a desk copy).
    try testing.expect(!composeWholeShared(comp, desk, w, h, &cards, &strips, .{ .fill = .{ .r = 24, .g = 26, .b = 30 }, .is_light = false, .scale = 1 }, null, null, .none));
    var pool: std.Thread.Pool = undefined;
    try pool.init(.{ .allocator = testing.allocator, .n_jobs = 2 });
    defer pool.deinit();
    const glassy = [_]pane_stack_strip.Band{
        .{ .tab = .{ .left = 605, .top = 12, .right = 625, .bottom = 410 }, .axis = .horizontal, .rgb = rgb, .leads = false, .glass = .{ .bg = .{ .r = 20, .g = 20, .b = 24 }, .sheet = .{} } },
    };
    try testing.expect(!composeWholeShared(comp, desk, w, h, &cards, &glassy, .{ .fill = .{ .r = 24, .g = 26, .b = 30 }, .is_light = false, .scale = 1, .glass = true }, null, null, .{ .pool = .{ .pool = &pool, .workers = 2 } }));
}

test "T2732: the extra element is the one that leaves the most pairs equal" {
    const testing = std.testing;
    const a = [_]u8{ 1, 2, 3, 4 };
    try testing.expectEqual(Memo.Extra{}, Memo.Extra.find(u8, &a, &a).?);
    // 3 inserted: everything after it pairs again.
    const e = Memo.Extra.find(u8, &a, &.{ 1, 2, 9, 3, 4 }).?;
    try testing.expect(e.side == .new and e.at == 2);
    const g = Memo.Extra.find(u8, &.{ 1, 2, 9, 3, 4 }, &a).?;
    try testing.expect(g.side == .old and g.at == 2);
    var it = g.pairs(5, 4);
    var seen: [5]Memo.Extra.Step = undefined;
    var n: usize = 0;
    while (it.next()) |s| : (n += 1) seen[n] = s;
    try testing.expectEqual(@as(usize, 5), n);
    try testing.expectEqual(Memo.Extra.Step{ .pair = .{ 1, 1 } }, seen[1]);
    try testing.expectEqual(Memo.Extra.Step{ .old = 2 }, seen[2]);
    try testing.expectEqual(Memo.Extra.Step{ .pair = .{ 3, 2 } }, seen[3]);
    try testing.expect(Memo.Extra.find(u8, &a, &.{1}) == null);
}

test "T2454: a partial compose lifts the lights off first, so their rings rebase onto the bare picture" {
    const testing = std.testing;
    const w = 200;
    const h = 120;
    var desk: [w * h]u32 = undefined;
    for (&desk, 0..) |*p, i| p.* = @intCast((i * 2654435761) & 0x00FF_FFFF);
    var comp: [w * h]u32 = undefined;
    var full: [w * h]u32 = undefined;
    var scratch: std.ArrayListUnmanaged(u32) = .empty;
    defer scratch.deinit(light_alloc);
    const style: pane_elevation.CardStyle = .{ .fill = .{ .r = 24, .g = 26, .b = 30 }, .is_light = false, .scale = 1 };
    const cards0 = [_]pane_elevation.Card{
        .{ .left = 10, .top = 10, .right = 90, .bottom = 110 },
        .{ .left = 100, .top = 10, .right = 190, .bottom = 110 },
    };
    compose(&comp, &desk, w, h, &cards0, &.{}, style, null, null);
    // The second card is busy: its ring is built, based and drawn on.
    var lights = [_]LightCache{.{ .card = cards0[1], .shape = .ring, .scale = 1, .w = w, .h = h }};
    defer lights[0].px.deinit(light_alloc);
    try busy_light.build(light_alloc, &lights[0].px, w, h, cards0[1], .ring, 1);
    busy_light.rebase(&comp, lights[0].px.items);
    busy_light.apply(&comp, lights[0].px.items, .ring, .{ .r = 255, .g = 160, .b = 0 }, 0.3);

    // The first card narrows; its rectangle reaches into the ring.
    var cards1 = cards0;
    cards1[0].right -= 6;
    var m: Memo = .{};
    m.store(w, h, 1, &cards0, &.{}, style, null, &.{});
    const r = m.dirty(w, h, 1, &cards1, &.{}, style, null).rects;
    try testing.expect(r.len > 0 and r.items[0].right > cards0[1].left);
    try testing.expect(composeRects(&scratch, null, &comp, &desk, w, r.slice(), &cards1, &.{}, style, null, &lights, w, h, null, .auto));
    compose(&full, &desk, w, h, &cards1, &.{}, style, null, null);
    try testing.expectEqualSlices(u32, &full, &comp);
}

// T2454: a glide frame's compose, whole against partial, at the window the
// task measured. Skipped unless GHOZTTY_BENCH is set; run it under ReleaseFast:
//   GHOZTTY_BENCH=1 zig test src/apprt/win32/PaneDesk.zig -OReleaseFast --test-filter "T2454: bench"
test "T2454: bench - a divider-drag frame's compose, whole and partial" {
    const testing = std.testing;
    if (!(std.process.hasEnvVar(testing.allocator, "GHOZTTY_BENCH") catch false)) return error.SkipZigTest;
    const w: usize = 3800;
    const h: usize = 2050;
    const scale: f32 = 1.25;
    const desk = try testing.allocator.alloc(u32, w * h);
    defer testing.allocator.free(desk);
    @memset(desk, 0x00284060);
    const comp = try testing.allocator.alloc(u32, w * h);
    defer testing.allocator.free(comp);
    var scratch: std.ArrayListUnmanaged(u32) = .empty;
    defer scratch.deinit(light_alloc);
    const m_px = pane_elevation.marginPx(.elevated, scale);
    const g_px = pane_elevation.gapPx(.elevated, scale).?;
    const cw = @divFloor(@as(i32, @intCast(w)) - 2 * m_px - 4 * g_px, 5);
    var cards: [5]pane_elevation.Card = undefined;
    for (&cards, 0..) |*c, i| {
        const l = m_px + @as(i32, @intCast(i)) * (cw + g_px);
        c.* = .{ .left = l, .top = m_px, .right = l + cw, .bottom = @as(i32, @intCast(h)) - m_px };
    }
    cards[1].fill = .{ .r = 240, .g = 240, .b = 236 };
    cards[1].head = .{ .r = 50, .g = 54, .b = 60 };
    cards[1].head_bottom = m_px + 40;
    // The fourth card gliding into its strip: its blade shadow, cast from
    // the card's own rect (T2307), changes with every frame of the glide.
    const glide = [_]pane_stack_strip.Band{.{ .tab = .{ .left = cards[3].left, .top = cards[3].top, .right = cards[3].right, .bottom = cards[3].bottom }, .axis = .horizontal, .rgb = .{ .r = 60, .g = 60, .b = 70 }, .leads = false, .collapse = 0.5, .band = false }};
    // T2946: the caller alone, then shared among the sheet workers.
    for ([_]Workers{ .none, .auto }) |bench_workers| for ([_]bool{ false, true }) |glass| for ([_]bool{ false, true }) |gliding| {
        const style: pane_elevation.CardStyle = .{ .fill = .{ .r = 29, .g = 31, .b = 33 }, .is_light = false, .scale = scale, .glass = glass };
        const strips0: []const pane_stack_strip.Band = if (gliding) &glide else &.{};
        var glide1 = glide;
        glide1[0].collapse = 0.55;
        const strips1: []const pane_stack_strip.Band = if (gliding) &glide1 else &.{};
        var prep = pane_elevation.prepare(style);
        defer prep.deinit();
        var moved = cards;
        moved[0].right += 12;
        moved[1].left += 12;
        // And a second divider, as a 4K fold-glide tick moves (T2946).
        moved[2].right += 8;
        moved[3].left += 8;
        var whole: u64 = std.math.maxInt(u64);
        var part: u64 = std.math.maxInt(u64);
        var area: i64 = 0;
        var n: usize = 0;
        for (0..20) |_| {
            var timer = try std.time.Timer.start();
            compose(comp, desk, w, h, &moved, strips1, style, null, null);
            whole = @min(whole, timer.read());
            compose(comp, desk, w, h, &cards, strips0, style, null, null);
            var m: Memo = .{};
            m.store(@intCast(w), @intCast(h), 1, &cards, strips0, style, null, &.{});
            timer.reset();
            const r = m.dirty(@intCast(w), @intCast(h), 1, &moved, strips1, style, null).rects;
            try testing.expect(composeRects(&scratch, null, comp, desk, w, r.slice(), &moved, strips1, style, null, &.{}, @intCast(w), @intCast(h), &prep, bench_workers));
            part = @min(part, timer.read());
            area = r.area();
            n = r.len;
        }
        std.debug.print("{s} {d}x{d} @{d}x glass={} gliding={}, two dividers: whole {d:.2} ms, partial {d:.2} ms ({d}% of the window, {d} rects)\n", .{
            @tagName(bench_workers),
            w,
            h,
            scale,
            glass,
            gliding,
            @as(f64, @floatFromInt(whole)) / 1e6,
            @as(f64, @floatFromInt(part)) / 1e6,
            @divFloor(area * 100, @as(i64, @intCast(w * h))),
            n,
        });
    };
}

test "T2509: a sink takes the whole desk first, then only what a moved card reaches" {
    const testing = std.testing;
    const Rec = struct {
        calls: u32 = 0,
        whole: u32 = 0,
        area: i64 = 0,
        w: i32 = 0,
        h: i32 = 0,
        fn up(ctx: *anyopaque, px: []const u32, w: i32, h: i32, rects: ?[]const busy_light.Rect) void {
            const r: *@This() = @ptrCast(@alignCast(ctx));
            r.calls += 1;
            r.w = w;
            r.h = h;
            std.debug.assert(px.len == @as(usize, @intCast(w * h)));
            if (rects) |rs| {
                for (rs) |x| r.area += @as(i64, x.right - x.left) * (x.bottom - x.top);
            } else r.whole += 1;
        }
    };
    const w = 800;
    const h = 400;
    var pd: PaneDesk = .{};
    defer pd.deinit();
    var rec: Rec = .{};
    pd.sink = .{ .ctx = &rec, .upload = Rec.up };
    // Nothing is blitted while a sink is set; the DC is never drawn on.
    const dc = w32.CreateCompatibleDC(null) orelse return error.SkipZigTest;
    defer _ = w32.DeleteDC(dc);
    const style: pane_elevation.CardStyle = .{ .fill = .{ .r = 24, .g = 26, .b = 30 }, .is_light = false, .scale = 1 };
    var cards = [_]pane_elevation.Card{
        .{ .left = 20, .top = 20, .right = 390, .bottom = 380 },
        .{ .left = 410, .top = 20, .right = 780, .bottom = 380 },
    };
    pd.paint(dc, 0, 0, w, h, &cards, &.{}, style, null, &.{}, 0, null, null);
    try testing.expectEqual(@as(u32, 1), rec.calls);
    try testing.expectEqual(@as(u32, 1), rec.whole);
    try testing.expectEqual(@as(i32, w), rec.w);
    // The same picture: nothing to send but the (absent) rings.
    pd.paint(dc, 0, 0, w, h, &cards, &.{}, style, null, &.{}, 0, null, null);
    try testing.expectEqual(@as(u32, 2), rec.calls);
    try testing.expectEqual(@as(u32, 1), rec.whole);
    try testing.expectEqual(@as(i64, 0), rec.area);
    // A divider step: the two facing edges move, and only their reach goes up.
    cards[0].right += 12;
    cards[1].left += 12;
    pd.paint(dc, 0, 0, w, h, &cards, &.{}, style, null, &.{}, 0, null, null);
    try testing.expectEqual(@as(u32, 3), rec.calls);
    try testing.expectEqual(@as(u32, 1), rec.whole);
    try testing.expect(rec.area > 0);
    try testing.expect(rec.area * 4 < @as(i64, w) * h);
    // Back on the window (the sink gone), a forgotten memo composes whole.
    pd.sink = null;
    pd.forget();
    try testing.expect(pd.memo.dirty(w, h, pd.desk_gen, &cards, &.{}, style, null) == .full);
}

test "T4026: a compose made whole only by its area sends the sink just its rects" {
    const testing = std.testing;
    const Rec = struct {
        whole: u32 = 0,
        area: i64 = 0,
        fn up(ctx: *anyopaque, px: []const u32, w: i32, h: i32, rects: ?[]const busy_light.Rect) void {
            const r: *@This() = @ptrCast(@alignCast(ctx));
            std.debug.assert(px.len == @as(usize, @intCast(w * h)));
            if (rects) |rs| {
                for (rs) |x| r.area += @as(i64, x.right - x.left) * (x.bottom - x.top);
            } else r.whole += 1;
        }
    };
    const w = 800;
    const h = 400;
    const dc = w32.CreateCompatibleDC(null) orelse return error.SkipZigTest;
    defer _ = w32.DeleteDC(dc);
    const style: pane_elevation.CardStyle = .{ .fill = .{ .r = 24, .g = 26, .b = 30 }, .is_light = false, .scale = 1 };
    // Two cards hanging off either side whose inner edges each sweep far in:
    // the two bands swept are most of the desk, and the gap left between
    // them keeps their rects apart (a union past 5/4 of the two is not
    // merged). Lengthen the sweep until the memo says `.area` with room left
    // under the sink's nine tenths.
    var s: i32 = 150;
    var found = false;
    while (s < 340) : (s += 2) {
        var pd: PaneDesk = .{};
        defer pd.deinit();
        var rec: Rec = .{};
        pd.sink = .{ .ctx = &rec, .upload = Rec.up };
        var cards = [_]pane_elevation.Card{
            .{ .left = -40, .top = 20, .right = 20, .bottom = h - 20 },
            .{ .left = w - 20, .top = 20, .right = w + 40, .bottom = h - 20 },
        };
        pd.paint(dc, 0, 0, w, h, &cards, &.{}, style, null, &.{}, 0, null, null);
        try testing.expectEqual(@as(u32, 1), rec.whole);
        cards[0].right += s;
        cards[1].left -= s;
        if (pd.memo.dirty(w, h, pd.desk_gen, &cards, &.{}, style, null) != .full or full_why != .area) continue;
        if (@as(i64, full_permille) * 10 > 1000 * 9) break;
        const want = full_area_rects.area();
        pd.paint(dc, 0, 0, w, h, &cards, &.{}, style, null, &.{}, 0, null, null);
        // Composed whole, sent in part: exactly the rects that covered it.
        try testing.expectEqual(@as(u32, 1), rec.whole);
        try testing.expectEqual(want, rec.area);
        try testing.expect(rec.area * 4 > @as(i64, w) * h * 3);
        try testing.expect(rec.area * 10 <= @as(i64, w) * h * 9);
        found = true;
        break;
    }
    try testing.expect(found);
    // Past nine tenths the whole desk goes, as before.
    var all: Memo.Rects = .{ .w = w, .h = h };
    all.add(0, 0, w, h - 10);
    try testing.expect(!sinkTakesRects(&all, w, h));
    var most: Memo.Rects = .{ .w = w, .h = h };
    most.add(0, 0, w, h - 80);
    try testing.expect(sinkTakesRects(&most, w, h));
}

test "T2626: rings apart leave the desk unlit, and their layer over it is the desk the window draws with them" {
    const testing = std.testing;
    const Rec = struct {
        desk_calls: u32 = 0,
        light_calls: u32 = 0,
        light_whole: u32 = 0,
        light_area: i64 = 0,
        light_down: u32 = 0,
        fn desk(ctx: *anyopaque, px: []const u32, w: i32, h: i32, rects: ?[]const busy_light.Rect) void {
            _ = px;
            _ = w;
            _ = h;
            _ = rects;
            const r: *@This() = @ptrCast(@alignCast(ctx));
            r.desk_calls += 1;
        }
        fn lights(ctx: *anyopaque, px: []const u32, w: i32, h: i32, rects: ?[]const busy_light.Rect) void {
            const r: *@This() = @ptrCast(@alignCast(ctx));
            if (w == 0) {
                r.light_down += 1;
                return;
            }
            std.debug.assert(px.len == @as(usize, @intCast(w * h)));
            r.light_calls += 1;
            if (rects) |rs| {
                for (rs) |x| r.light_area += @as(i64, x.right - x.left) * (x.bottom - x.top);
            } else r.light_whole += 1;
        }
    };
    const w = 420;
    const h = 260;
    const dc = w32.CreateCompatibleDC(null) orelse return error.SkipZigTest;
    defer _ = w32.DeleteDC(dc);
    const cards = [_]pane_elevation.Card{
        .{ .left = 12, .top = 12, .right = 200, .bottom = 248 },
        .{ .left = 214, .top = 12, .right = 408, .bottom = 248 },
    };
    for ([_]bool{ false, true }) |is_light| for ([_]busy_light.Shape{ .ring, .{ .bar = 40 } }) |shape| {
        const fill: color_math.Rgb = if (is_light) .{ .r = 250, .g = 250, .b = 250 } else .{ .r = 24, .g = 26, .b = 30 };
        const style: pane_elevation.CardStyle = .{ .fill = fill, .is_light = is_light, .scale = 1 };
        const lights = [_]Light{.{ .key = 1, .card = cards[1], .shape = shape, .color = busy_light.lightColor(.indeterminate, is_light) }};
        // What the window draws with the ring in the desk, and without one.
        var ref: PaneDesk = .{};
        defer ref.deinit();
        ref.paint(dc, 0, 0, w, h, &cards, &.{}, style, null, &lights, 0.3, null, null);
        var bare: PaneDesk = .{};
        defer bare.deinit();
        bare.paint(dc, 0, 0, w, h, &cards, &.{}, style, null, &.{}, 0.3, null, null);

        var pd: PaneDesk = .{};
        defer pd.deinit();
        var rec: Rec = .{};
        pd.sink = .{ .ctx = &rec, .upload = Rec.desk, .lights = Rec.lights };
        try testing.expect(pd.setLightsApart(true));
        pd.paint(dc, 0, 0, w, h, &cards, &.{}, style, null, &lights, 0.3, null, null);
        try testing.expectEqual(@as(u32, 1), rec.desk_calls);
        try testing.expectEqual(@as(u32, 1), rec.light_whole);
        const comp = pd.comp.?.pixels()[0 .. w * h];
        const layer = pd.lights_px.items[0 .. w * h];
        var lit = false;
        for (comp, bare.comp.?.pixels()[0 .. w * h], layer, ref.comp.?.pixels()[0 .. w * h]) |c, b, p, want| {
            // The desk never had the ring.
            try testing.expectEqual(b & 0xFFFFFF, c & 0xFFFFFF);
            const pa: i32 = @intCast(p >> 24);
            if (pa != 0) lit = true;
            inline for (.{ 0, 8, 16 }) |sh| {
                const pc: i32 = @intCast((p >> sh) & 0xFF);
                const bc: i32 = @intCast((c >> sh) & 0xFF);
                const wc: i32 = @intCast((want >> sh) & 0xFF);
                try testing.expect(@abs(pc + @divTrunc(bc * (255 - pa) + 127, 255) - wc) <= 2);
            }
        }
        try testing.expect(lit);
        // A frame of the light sends the layer's strips alone; the desk
        // takes nothing.
        pd.paintLightFrame(dc, 0, 0, 0.55, null);
        try testing.expectEqual(@as(u32, 1), rec.desk_calls);
        try testing.expectEqual(@as(u32, 2), rec.light_calls);
        try testing.expect(rec.light_area > 0 and rec.light_area * 4 < @as(i64, w) * h);
        // The last light goes out: the layer comes down.
        pd.paint(dc, 0, 0, w, h, &cards, &.{}, style, null, &.{}, 0.55, null, null);
        try testing.expectEqual(@as(u32, 1), rec.light_down);
        // Back in the desk: the next paint composes it whole, ring and all.
        try testing.expect(pd.setLightsApart(false));
        try testing.expect(!pd.setLightsApart(false));
        pd.paint(dc, 0, 0, w, h, &cards, &.{}, style, null, &lights, 0.3, null, null);
        for (pd.comp.?.pixels()[0 .. w * h], ref.comp.?.pixels()[0 .. w * h]) |c, want| try testing.expectEqual(want & 0xFFFFFF, c & 0xFFFFFF);
    };
}

test "T4640: a memo hit into a sink with none of the picture sends the whole desk" {
    const testing = std.testing;
    const Rec = struct {
        calls: u32 = 0,
        whole: u32 = 0,
        fn desk(ctx: *anyopaque, px: []const u32, w: i32, h: i32, rects: ?[]const busy_light.Rect) void {
            const r: *@This() = @ptrCast(@alignCast(ctx));
            std.debug.assert(px.len >= @as(usize, @intCast(w * h)));
            r.calls += 1;
            if (rects == null) r.whole += 1;
        }
        fn lights(_: *anyopaque, _: []const u32, _: i32, _: i32, _: ?[]const busy_light.Rect) void {}
    };
    const w = 320;
    const h = 200;
    const dc = w32.CreateCompatibleDC(null) orelse return error.SkipZigTest;
    defer _ = w32.DeleteDC(dc);
    const cards = [_]pane_elevation.Card{.{ .left = 12, .top = 12, .right = 300, .bottom = 188 }};
    const style: pane_elevation.CardStyle = .{ .fill = .{ .r = 24, .g = 26, .b = 30 }, .is_light = false, .scale = 1 };
    for ([_]bool{ false, true }) |apart| {
        var pd: PaneDesk = .{};
        defer pd.deinit();
        var rec: Rec = .{};
        pd.sink = .{ .ctx = &rec, .upload = Rec.desk, .lights = Rec.lights };
        _ = pd.setLightsApart(apart);
        // The first paint composes and sends it whole.
        pd.paint(dc, 0, 0, w, h, &cards, &.{}, style, null, &.{}, 0.3, null, null);
        try testing.expectEqual(@as(u32, 1), rec.whole);
        // The same picture into a sink that holds it: nothing more of the
        // desk goes whole (the rings' own layer sends nothing at all).
        const calls_was = rec.calls;
        pd.paint(dc, 0, 0, w, h, &cards, &.{}, style, null, &.{}, 0.3, null, null);
        try testing.expectEqual(@as(u32, 1), rec.whole);
        if (apart) try testing.expectEqual(calls_was, rec.calls);
        // The same picture into a sink whose surface went (the adopt, T4640):
        // a memo hit, and the whole desk goes up all the same.
        const hits_was = pd.memo_hits;
        pd.sink.?.blank = true;
        pd.paint(dc, 0, 0, w, h, &cards, &.{}, style, null, &.{}, 0.3, null, null);
        try testing.expectEqual(hits_was + 1, pd.memo_hits);
        try testing.expectEqual(@as(u32, 2), rec.whole);
    }
}

test "T2541: a translucent window's sink is sent the premultiplied picture, the window's own blit through it" {
    const testing = std.testing;
    const Rec = struct {
        calls: u32 = 0,
        whole: u32 = 0,
        /// One bare-desk pixel and one card-centre pixel of the last whole upload.
        bare: u32 = 0,
        card: u32 = 0,
        fn up(ctx: *anyopaque, px: []const u32, w: i32, h: i32, rects: ?[]const busy_light.Rect) void {
            const r: *@This() = @ptrCast(@alignCast(ctx));
            _ = h;
            r.calls += 1;
            if (rects == null) {
                r.whole += 1;
                r.bare = px[2 * @as(usize, @intCast(w)) + 2];
                r.card = px[200 * @as(usize, @intCast(w)) + 200];
            }
        }
    };
    const w = 800;
    const h = 400;
    var pd: PaneDesk = .{};
    defer pd.deinit();
    var rec: Rec = .{};
    pd.sink = .{ .ctx = &rec, .upload = Rec.up };
    const dc = w32.CreateCompatibleDC(null) orelse return error.SkipZigTest;
    defer _ = w32.DeleteDC(dc);
    const style: pane_elevation.CardStyle = .{ .fill = .{ .r = 24, .g = 26, .b = 30 }, .is_light = false, .scale = 1 };
    var cards = [_]pane_elevation.Card{
        .{ .left = 20, .top = 20, .right = 390, .bottom = 380 },
        .{ .left = 410, .top = 20, .right = 780, .bottom = 380 },
    };
    const o: u8 = 204; // background-opacity 0.8
    pd.paint(dc, 0, 0, w, h, &cards, &.{}, style, null, &.{}, 0, null, o);
    try testing.expectEqual(@as(u32, 1), rec.whole);
    // The bare desk goes up at the opacity, premultiplied; a card opaque.
    try testing.expect(rec.bare >> 24 >= o and rec.bare >> 24 < 0xFF);
    inline for (.{ 16, 8, 0 }) |sh| try testing.expect(((rec.bare >> sh) & 0xFF) <= rec.bare >> 24);
    try testing.expectEqual(@as(u32, 0xFF), rec.card >> 24);
    // Exactly the bytes the GDI path blits: `out` is what was sent.
    const comp = pd.comp.?;
    const desk = pd.desk.?;
    const i: usize = 2 * w + 2;
    try testing.expectEqual(desk_palette.translucentPixel(comp.pixels()[i], desk.pixels()[i], o), rec.bare);
    // A divider step still sends only what moved.
    cards[0].right += 12;
    cards[1].left += 12;
    pd.paint(dc, 0, 0, w, h, &cards, &.{}, style, null, &.{}, 0, null, o);
    try testing.expectEqual(@as(u32, 2), rec.calls);
    try testing.expectEqual(@as(u32, 1), rec.whole);
    const j: usize = 200 * w + 395;
    try testing.expectEqual(desk_palette.translucentPixel(comp.pixels()[j], desk.pixels()[j], o), pd.out.?.pixels()[j]);
}

test "T2496: a translucent window's own blit carries the strip names, whole and changed-only" {
    const testing = std.testing;
    const NAME: u32 = 0xFF112233;
    const Hook = struct {
        lays: u32 = 0,
        fn draw(ctx: *anyopaque, hdc: w32.HDC) void {
            _ = ctx;
            _ = hdc;
        }
        fn lay(ctx: *anyopaque, px: []u32, w: i32, h: i32, ox: i32, oy: i32, rects: []const busy_light.Rect) bool {
            const k: *@This() = @ptrCast(@alignCast(ctx));
            _ = h;
            _ = ox;
            _ = oy;
            k.lays += 1;
            for (rects) |r| {
                var y = r.top;
                while (y < r.bottom) : (y += 1) {
                    var x = r.left;
                    while (x < r.right) : (x += 1) px[@as(usize, @intCast(y * w + x))] = NAME;
                }
            }
            return true;
        }
    };
    const w = 800;
    const h = 400;
    var pd: PaneDesk = .{};
    defer pd.deinit();
    // The window: no sink, so the desk goes out through GDI (T1852's path).
    const win = Dib.create(w, h, null) orelse return error.SkipZigTest;
    defer win.destroy();
    var hook: Hook = .{};
    const name_rects = [_]busy_light.Rect{.{ .left = 100, .top = 385, .right = 140, .bottom = 395 }};
    pd.names = .{ .ctx = &hook, .rects = &name_rects, .draw = Hook.draw, .lay = Hook.lay };
    pd.blit_changed_only = true;
    const style: pane_elevation.CardStyle = .{ .fill = .{ .r = 24, .g = 26, .b = 30 }, .is_light = false, .scale = 1 };
    var cards = [_]pane_elevation.Card{
        .{ .left = 20, .top = 20, .right = 390, .bottom = 380 },
        .{ .left = 410, .top = 20, .right = 780, .bottom = 380 },
    };
    const o: u8 = 204; // background-opacity 0.8
    const at: usize = 390 * w + 120;
    // A whole blit: the name is in what reached the window, and laid there by
    // the desk - so the window's own strip pass has nothing left to draw.
    pd.paint(win.dc, 0, 0, w, h, &cards, &.{}, style, null, &.{}, 0, null, o);
    _ = w32.GdiFlush();
    try testing.expect(pd.names_laid);
    try testing.expectEqual(NAME, win.pixels()[at]);
    // The cached picture never keeps it.
    try testing.expect(pd.comp.?.pixels()[at] != NAME);
    // A divider step blits only what changed, and the name goes with it.
    win.pixels()[at] = 0;
    cards[0].right += 12;
    cards[1].left += 12;
    pd.paint(win.dc, 0, 0, w, h, &cards, &.{}, style, null, &.{}, 0, null, o);
    _ = w32.GdiFlush();
    try testing.expect(pd.last_blit != null);
    try testing.expectEqual(NAME, win.pixels()[at]);
    try testing.expect(pd.comp.?.pixels()[at] != NAME);
    // Laid once per paint, however many rects went up.
    try testing.expectEqual(@as(u32, 2), hook.lays);
    // What moved went up premultiplied, as before.
    const j: usize = 200 * w + 395;
    try testing.expectEqual(desk_palette.translucentPixel(pd.comp.?.pixels()[j], pd.desk.?.pixels()[j], o), win.pixels()[j]);
}

test "T2541: a name drawn over premultiplied pixels keeps the alpha it was drawn on" {
    const testing = std.testing;
    // GDI's text zeroes the alpha it touches; untouched pixels stay as they were.
    try testing.expectEqual(@as(u32, 0xCC102030), keptAlpha(0xCC102030, 0xCC102030));
    try testing.expectEqual(@as(u32, 0xFFEEDDCC), keptAlpha(0x00EEDDCC, 0xFF203040));
    // Under a band's antialiased corner a channel never passes its alpha.
    try testing.expectEqual(@as(u32, 0x80808010), keptAlpha(0x00FFFF10, 0x80404040));
    var buf = [_]u32{ 0xFF000000, 0xFF000000, 0x80000000, 0x80000000 };
    var saved: std.ArrayListUnmanaged(u32) = .empty;
    defer saved.deinit(light_alloc);
    const rects = [_]busy_light.Rect{.{ .left = 0, .top = 0, .right = 2, .bottom = 2 }};
    try saveUnder(&buf, 2, 2, &rects, &saved);
    buf = .{ 0x00FFFFFF, 0xFF000000, 0x00FFFFFF, 0x80000000 };
    keepAlphaUnder(&buf, 2, 2, &rects, saved.items);
    try testing.expectEqualSlices(u32, &.{ 0xFFFFFFFF, 0xFF000000, 0x80808080, 0x80000000 }, &buf);
}

test "T2574: unblend gives the least alpha that rebuilds the lit pixel over the unlit one" {
    const testing = std.testing;
    try testing.expectEqual(@as(u32, 0), unblend(0x00336699, 0x00336699));
    // Pure white over black is opaque white; a quarter-strength grey over
    // black is a quarter alpha.
    try testing.expectEqual(@as(u32, 0xFFFFFFFF), unblend(0x00FFFFFF, 0x00000000));
    try testing.expectEqual(@as(u32, 0x40404040), unblend(0x00404040, 0x00000000));
    var seed: u32 = 2574;
    for (0..20000) |_| {
        seed = seed *% 1103515245 +% 12345;
        const a = seed & 0xFFFFFF;
        seed = seed *% 1103515245 +% 12345;
        const b = seed & 0xFFFFFF;
        const p = unblend(a, b);
        const al: i32 = @intCast(p >> 24);
        inline for (.{ 0, 8, 16 }) |sh| {
            const pc: i32 = @intCast((p >> sh) & 0xFF);
            const bc: i32 = @intCast((b >> sh) & 0xFF);
            const ac: i32 = @intCast((a >> sh) & 0xFF);
            try testing.expect(pc <= al);
            const back = pc + @divTrunc(bc * (255 - al) + 127, 255);
            try testing.expect(@abs(back - ac) <= 1);
        }
    }
}

test "T2574: the glow layer faded to L over the unlit desk is the desk composed at glow level L" {
    const testing = std.testing;
    const w = 420;
    const h = 260;
    const dc = w32.CreateCompatibleDC(null) orelse return error.SkipZigTest;
    defer _ = w32.DeleteDC(dc);
    const head: color_math.Rgb = .{ .r = 50, .g = 54, .b = 60 };
    const cards = [_]pane_elevation.Card{
        .{ .left = 12, .top = 12, .right = 200, .bottom = 248, .head = head, .head_bottom = 40, .head_glass = true },
        .{ .left = 214, .top = 12, .right = 408, .bottom = 124 },
        .{ .left = 214, .top = 138, .right = 408, .bottom = 248, .fill = .{ .r = 240, .g = 240, .b = 236 } },
    };
    const strips = [_]pane_stack_strip.Band{
        .{ .tab = .{ .left = 214, .top = 128, .right = 408, .bottom = 136 }, .axis = .vertical, .rgb = .{ .r = 60, .g = 60, .b = 70 }, .leads = false },
    };
    const bar: Bar = .{ .core = .{ .left = 203, .top = 100, .right = 211, .bottom = 160 }, .color = .{ .r = 90, .g = 140, .b = 250 }, .strength = .hover };
    for ([_]bool{ false, true }) |is_light| for ([_]bool{ false, true }) |glass| for ([_]f32{ 1, 1.5 }) |scale| for ([_]usize{ 0, 2 }) |card| {
        var pd: PaneDesk = .{};
        defer pd.deinit();
        const fill: color_math.Rgb = if (is_light) .{ .r = 250, .g = 250, .b = 250 } else .{ .r = 24, .g = 26, .b = 30 };
        const style: pane_elevation.CardStyle = .{ .fill = fill, .is_light = is_light, .scale = scale, .glass = glass };
        // The unlit picture, as the compositor's desk carries it.
        pd.paint(dc, 0, 0, w, h, &cards, &strips, style, null, &.{}, 0, bar, null);
        const unlit = try testing.allocator.dupe(u32, pd.comp.?.pixels()[0 .. w * h]);
        defer testing.allocator.free(unlit);
        const layer = pd.glowLayer(&cards, card, &strips, style, bar) orelse return error.TestUnexpectedResult;
        const lw: usize = @intCast(layer.rect.right - layer.rect.left);
        // The layer reaches as far as the glow does: outside it, lit and
        // unlit are the same picture.
        try testing.expect(layer.rect.left <= cards[card].left - pane_elevation.glowReachPx(scale));
        var lit_somewhere = false;
        for ([_]f32{ 0.25, 0.5, 1 }) |level| {
            const glows = [_]pane_elevation.Glow{.{ .card = card, .level = level }};
            var at = style;
            at.glows = &glows;
            pd.paint(dc, 0, 0, w, h, &cards, &strips, at, null, &.{}, 0, bar, null);
            const want = pd.comp.?.pixels();
            const lv: i32 = @intFromFloat(@round(level * 255));
            for (0..h) |y| for (0..w) |x| {
                const i = y * w + x;
                const inside = x >= layer.rect.left and x < layer.rect.right and y >= layer.rect.top and y < layer.rect.bottom;
                const p: u32 = if (inside) layer.px[(y - @as(usize, @intCast(layer.rect.top))) * lw + (x - @as(usize, @intCast(layer.rect.left)))] else 0;
                const pa: i32 = @intCast(p >> 24);
                if (pa != 0) lit_somewhere = true;
                inline for (.{ 0, 8, 16 }) |sh| {
                    const pc: i32 = @intCast((p >> sh) & 0xFF);
                    const bc: i32 = @intCast((unlit[i] >> sh) & 0xFF);
                    const wc: i32 = @intCast((want[i] >> sh) & 0xFF);
                    // What DirectComposition shows: P L + (1 - a L) B.
                    const got = @divTrunc(pc * lv + 127, 255) + @divTrunc(bc * (255 * 255 - pa * lv) + 255 * 127, 255 * 255);
                    if (@abs(got - wc) > 3) {
                        std.debug.print("light={} glass={} scale={d} card={d} level={d}: ({d},{d}) ch{d} got {d} want {d}\n", .{ is_light, glass, scale, card, level, x, y, sh, got, wc });
                        return error.TestExpectedEqual;
                    }
                }
            };
        }
        try testing.expect(lit_somewhere);
    };
}

test "T2843: the glow layer composed round the card's interior is the whole rectangle's layer, to the bit" {
    const testing = std.testing;
    const w = 420;
    const h = 260;
    const dc = w32.CreateCompatibleDC(null) orelse return error.SkipZigTest;
    defer _ = w32.DeleteDC(dc);
    const head: color_math.Rgb = .{ .r = 50, .g = 54, .b = 60 };
    const cards = [_]pane_elevation.Card{
        .{ .left = 12, .top = 12, .right = 200, .bottom = 248, .head = head, .head_bottom = 40, .head_glass = true },
        .{ .left = 214, .top = 12, .right = 408, .bottom = 124 },
        .{ .left = 214, .top = 138, .right = 408, .bottom = 248, .fill = .{ .r = 240, .g = 240, .b = 236 } },
        // Too short to have an interior: the whole rectangle is composed.
        .{ .left = 2, .top = 250, .right = 60, .bottom = 258 },
    };
    const strips = [_]pane_stack_strip.Band{
        .{ .tab = .{ .left = 214, .top = 128, .right = 408, .bottom = 136 }, .axis = .vertical, .rgb = .{ .r = 60, .g = 60, .b = 70 }, .leads = false },
    };
    const bar: Bar = .{ .core = .{ .left = 203, .top = 100, .right = 211, .bottom = 160 }, .color = .{ .r = 90, .g = 140, .b = 250 }, .strength = .hover };
    var framed: usize = 0;
    for ([_]bool{ false, true }) |is_light| for ([_]bool{ false, true }) |glass| for ([_]f32{ 1, 1.25, 1.5, 2 }) |scale| for ([_]usize{ 0, 1, 2, 3 }) |card| for ([_]bool{ false, true }) |with_bar| {
        var pd: PaneDesk = .{};
        defer pd.deinit();
        const fill: color_math.Rgb = if (is_light) .{ .r = 250, .g = 250, .b = 250 } else .{ .r = 24, .g = 26, .b = 30 };
        const style: pane_elevation.CardStyle = .{ .fill = fill, .is_light = is_light, .scale = scale, .glass = glass };
        const b: ?Bar = if (with_bar) bar else null;
        pd.paint(dc, 0, 0, w, h, &cards, &strips, style, null, &.{}, 0, b, null);
        const whole = pd.glowLayerOf(&cards, card, &strips, style, b, false) orelse return error.TestUnexpectedResult;
        const want = try testing.allocator.dupe(u32, whole.px);
        defer testing.allocator.free(want);
        const got = pd.glowLayerOf(&cards, card, &strips, style, b, true) orelse return error.TestUnexpectedResult;
        try testing.expectEqual(whole.rect, got.rect);
        if (glowInterior(cards[card], scale, got.rect) != null) framed += 1;
        try testing.expectEqualSlices(u32, want, got.px);
    };
    // The interior was really left out for the cards that have one.
    try testing.expect(framed >= 2 * 2 * 4 * 3 * 2);
}

test "T2843: a glow layer rebuilt from its card's last one is the layer built fresh, to the bit" {
    const testing = std.testing;
    const w = 520;
    const h = 300;
    const dc = w32.CreateCompatibleDC(null) orelse return error.SkipZigTest;
    defer _ = w32.DeleteDC(dc);
    const Scene = struct { cards: [3]pane_elevation.Card, bar: ?Bar, strips: [1]pane_stack_strip.Band };
    const head: color_math.Rgb = .{ .r = 50, .g = 54, .b = 60 };
    const blue: color_math.Rgb = .{ .r = 90, .g = 140, .b = 250 };
    const strip: pane_stack_strip.Band = .{ .tab = .{ .left = 400, .top = 140, .right = 508, .bottom = 148 }, .axis = .vertical, .rgb = .{ .r = 60, .g = 60, .b = 70 }, .leads = false };
    const a: Scene = .{
        .cards = .{
            .{ .left = 12, .top = 12, .right = 200, .bottom = 288, .head = head, .head_bottom = 40, .head_glass = true },
            .{ .left = 214, .top = 12, .right = 390, .bottom = 288 },
            .{ .left = 400, .top = 12, .right = 508, .bottom = 136 },
        },
        .bar = .{ .core = .{ .left = 203, .top = 20, .right = 211, .bottom = 280 }, .color = blue, .strength = .hover },
        .strips = .{strip},
    };
    // The divider between the first two dragged on, then back past where it
    // started; the lit card's neighbour, its strip and the bar moved too.
    var b = a;
    b.cards[0].right += 7;
    b.cards[1].left += 7;
    b.bar.?.core.left += 7;
    b.bar.?.core.right += 7;
    var c = b;
    c.cards[0].right -= 19;
    c.cards[1].left -= 19;
    c.bar = null;
    c.strips[0].tab.top += 3;
    var d = c;
    d.cards[0].top += 5;
    d.cards[0].left -= 4;
    // And back: the canvas has grown by now, so these update it in place.
    const steps = [_]Scene{ a, b, c, d, b, c };
    var kept_builds: usize = 0;
    var stale_caught: usize = 0;
    var in_place: usize = 0;
    var dirty_needed: usize = 0;
    const desk_px = w * h;
    const got_d = try testing.allocator.alloc(u32, desk_px);
    defer testing.allocator.free(got_d);
    const want_d = try testing.allocator.alloc(u32, desk_px);
    defer testing.allocator.free(want_d);
    const prev_d = try testing.allocator.alloc(u32, desk_px);
    defer testing.allocator.free(prev_d);
    for ([_]bool{ false, true }) |is_light| for ([_]bool{ false, true }) |glass| for ([_]f32{ 1, 1.25, 2 }) |scale| for ([_]usize{ 0, 1 }) |card| {
        const fill: color_math.Rgb = if (is_light) .{ .r = 250, .g = 250, .b = 250 } else .{ .r = 24, .g = 26, .b = 30 };
        const style: pane_elevation.CardStyle = .{ .fill = fill, .is_light = is_light, .scale = scale, .glass = glass };
        var pd: PaneDesk = .{};
        defer pd.deinit();
        var prev_gen: ?u32 = null;
        for (steps, 0..) |s, si| {
            pd.paint(dc, 0, 0, w, h, &s.cards, &s.strips, style, null, &.{}, 0, s.bar, null);
            const got = pd.glowLayerOf(&s.cards, card, &s.strips, style, s.bar, true) orelse return error.TestUnexpectedResult;
            try testing.expectEqual(si > 0, pd.glow_kept);
            if (pd.glow_kept) kept_builds += 1;
            try testing.expect(holds(got.canvas, got.rect));
            // Every pixel of the desk, the canvas outside the rectangle
            // included: a stale pixel left there shows on the compositor.
            for (0..h) |y| for (0..w) |x| {
                got_d[y * w + x] = got.at(@intCast(x), @intCast(y));
            };
            // The same scene on a desk that never built a layer.
            var fresh: PaneDesk = .{};
            defer fresh.deinit();
            fresh.paint(dc, 0, 0, w, h, &s.cards, &s.strips, style, null, &.{}, 0, s.bar, null);
            const want = fresh.glowLayerOf(&s.cards, card, &s.strips, style, s.bar, true) orelse return error.TestUnexpectedResult;
            try testing.expect(!fresh.glow_kept);
            try testing.expectEqual(want.rect, got.rect);
            for (0..h) |y| for (0..w) |x| {
                want_d[y * w + x] = want.at(@intCast(x), @intCast(y));
            };
            try testing.expectEqualSlices(u32, want_d, got_d);
            if (prev_gen) |pg| {
                // Negative control: the last layer unchanged is NOT this
                // layer, so a reuse that skipped the changed pixels would
                // have been caught above.
                if (!std.mem.eql(u32, prev_d, want_d)) stale_caught += 1;
                // An update in place names every pixel it changed: outside
                // its dirty rects the canvas is the last build's, so a
                // surface holding that build needs only them.
                if (got.dirty) |rects| {
                    in_place += 1;
                    try testing.expectEqual(pg, got.prev_gen);
                    var missed = false;
                    for (0..h) |y| for (0..w) |x| {
                        const xi: i32 = @intCast(x);
                        const yi: i32 = @intCast(y);
                        const named = for (rects) |q| {
                            if (xi >= got.canvas.left + q.left and xi < got.canvas.left + q.right and yi >= got.canvas.top + q.top and yi < got.canvas.top + q.bottom) break true;
                        } else false;
                        if (!named and got_d[y * w + x] != prev_d[y * w + x]) missed = true;
                    };
                    try testing.expect(!missed);
                    // And they were needed: without them a pixel is stale.
                    if (!std.mem.eql(u32, prev_d, got_d)) dirty_needed += 1;
                }
            }
            @memcpy(prev_d, got_d);
            prev_gen = got.gen;
        }
    };
    try testing.expectEqual(@as(usize, 2 * 2 * 3 * 2 * 5), kept_builds);
    try testing.expect(stale_caught >= kept_builds / 2);
    // The back half of the walk updated in place, and changed something.
    try testing.expect(in_place >= 2 * 2 * 3 * 2);
    try testing.expect(dirty_needed >= in_place / 2);
}

test "T2843: a glow layer that reads the unlit picture off the painted desk is the one that composes it, to the bit" {
    const testing = std.testing;
    const w = 420;
    const h = 260;
    const dc = w32.CreateCompatibleDC(null) orelse return error.SkipZigTest;
    defer _ = w32.DeleteDC(dc);
    const head: color_math.Rgb = .{ .r = 50, .g = 54, .b = 60 };
    const cards = [_]pane_elevation.Card{
        .{ .left = 12, .top = 12, .right = 200, .bottom = 248, .head = head, .head_bottom = 40, .head_glass = true },
        .{ .left = 214, .top = 12, .right = 408, .bottom = 124 },
        .{ .left = 214, .top = 138, .right = 408, .bottom = 248, .fill = .{ .r = 240, .g = 240, .b = 236 } },
    };
    var moved = cards;
    moved[0].right += 9;
    moved[1].left += 9;
    moved[2].left += 9;
    const strips = [_]pane_stack_strip.Band{
        .{ .tab = .{ .left = 214, .top = 128, .right = 408, .bottom = 136 }, .axis = .vertical, .rgb = .{ .r = 60, .g = 60, .b = 70 }, .leads = false },
    };
    const bar: Bar = .{ .core = .{ .left = 203, .top = 100, .right = 211, .bottom = 160 }, .color = .{ .r = 90, .g = 140, .b = 250 }, .strength = .hover };
    var read_comp: usize = 0;
    var fell_back: usize = 0;
    var perturbed: usize = 0;
    const got_d = try testing.allocator.alloc(u32, w * h);
    defer testing.allocator.free(got_d);
    const want_d = try testing.allocator.alloc(u32, w * h);
    defer testing.allocator.free(want_d);
    for ([_]bool{ false, true }) |is_light| for ([_]bool{ false, true }) |glass| for ([_]f32{ 1, 1.25, 2 }) |scale| for ([_]usize{ 0, 2 }) |card| for ([_]bool{ false, true }) |frame| for ([_]bool{ false, true }) |stale| {
        const fill: color_math.Rgb = if (is_light) .{ .r = 250, .g = 250, .b = 250 } else .{ .r = 24, .g = 26, .b = 30 };
        const style: pane_elevation.CardStyle = .{ .fill = fill, .is_light = is_light, .scale = scale, .glass = glass };
        // `stale`: the desk last painted the cards before they moved, so
        // `comp` is not the unlit picture of the scene the layer is for.
        const scene = if (stale) &moved else &cards;
        var pd: PaneDesk = .{};
        defer pd.deinit();
        pd.paint(dc, 0, 0, w, h, &cards, &strips, style, null, &.{}, 0, bar, null);
        const got = pd.glowLayerOf(scene, card, &strips, style, bar, frame) orelse return error.TestUnexpectedResult;
        try testing.expectEqual(!stale, pd.glow_unlit_comp);
        if (pd.glow_unlit_comp) read_comp += 1 else fell_back += 1;
        for (0..h) |y| for (0..w) |x| {
            got_d[y * w + x] = got.at(@intCast(x), @intCast(y));
        };
        var ref: PaneDesk = .{ .glow_unlit_never_comp = true };
        defer ref.deinit();
        ref.paint(dc, 0, 0, w, h, &cards, &strips, style, null, &.{}, 0, bar, null);
        const want = ref.glowLayerOf(scene, card, &strips, style, bar, frame) orelse return error.TestUnexpectedResult;
        try testing.expect(!ref.glow_unlit_comp);
        for (0..h) |y| for (0..w) |x| {
            want_d[y * w + x] = want.at(@intCast(x), @intCast(y));
        };
        try testing.expectEqualSlices(u32, want_d, got_d);
        if (stale) continue;
        // Negative control: the layer really reads `comp` - a pixel of the
        // frame changed there changes the layer.
        var neg: PaneDesk = .{};
        defer neg.deinit();
        neg.paint(dc, 0, 0, w, h, &cards, &strips, style, null, &.{}, 0, bar, null);
        const r = glowRect(cards[card], scale, w, h).?;
        const px = neg.comp.?.pixels();
        const at_i: usize = @intCast((r.top + 3) * w + r.left + 1);
        px[at_i] ^= 0x00808080;
        const bad = neg.glowLayerOf(&cards, card, &strips, style, bar, frame) orelse return error.TestUnexpectedResult;
        try testing.expect(neg.glow_unlit_comp);
        if (bad.at(r.left + 1, r.top + 3) != want.at(r.left + 1, r.top + 3)) perturbed += 1;
    };
    try testing.expectEqual(@as(usize, 2 * 2 * 3 * 2 * 2), read_comp);
    try testing.expectEqual(read_comp, fell_back);
    try testing.expectEqual(read_comp, perturbed);
}

test "T2843: clearing what the last frame covered keeps every pixel the new one covers" {
    const testing = std.testing;
    const cv: busy_light.Rect = .{ .left = 10, .top = 20, .right = 50, .bottom = 60 };
    var px = [_]u32{7} ** (40 * 40);
    const olds = [_]busy_light.Rect{.{ .left = 10, .top = 20, .right = 50, .bottom = 60 }};
    const news = [_]busy_light.Rect{
        .{ .left = 12, .top = 22, .right = 48, .bottom = 30 },
        .{ .left = 30, .top = 30, .right = 40, .bottom = 50 },
        .{ .left = 12, .top = 30, .right = 20, .bottom = 50 },
    };
    var out: Memo.Rects = .{ .w = 40, .h = 40 };
    clearUncovered(&px, cv, &olds, &news, &out);
    for (0..40) |yy| for (0..40) |xx| {
        const x: i32 = @as(i32, @intCast(xx)) + 10;
        const y: i32 = @as(i32, @intCast(yy)) + 20;
        const covered = for (news) |n| {
            if (x >= n.left and x < n.right and y >= n.top and y < n.bottom) break true;
        } else false;
        try testing.expectEqual(@as(u32, if (covered) 7 else 0), px[yy * 40 + xx]);
    };
    try testing.expect(out.len > 0);
}

test "T2843: a glow interior keeps clear of the rim band and the corners, and a card too small has none" {
    const testing = std.testing;
    const c: pane_elevation.Card = .{ .left = 100, .top = 50, .right = 400, .bottom = 650 };
    const scale: f32 = 1.25;
    const r = glowRect(c, scale, 2000, 2000).?;
    const in = glowInterior(c, scale, r).?;
    const ri = pane_elevation.radiusPx(scale);
    try testing.expect(in.left > c.left and in.right < c.right);
    try testing.expect(in.top >= c.top + ri and in.bottom <= c.bottom - ri);
    try testing.expect(glowInterior(.{ .left = 0, .top = 0, .right = 8, .bottom = 400 }, scale, r) == null);
    try testing.expect(glowInterior(.{ .left = 0, .top = 0, .right = 400, .bottom = 2 * ri + 4 }, scale, r) == null);
}

test "T1923: a glass viewer's sheet read out of the window's desk is that desk's sheet, near the evaluated one, and cheaper" {
    const alloc = std.testing.allocator;
    var pd: PaneDesk = .{};
    defer pd.deinit();
    const fw: i32 = 1600;
    const fh: i32 = 1000;
    // Nothing rendered yet: nothing to read.
    try std.testing.expect(pd.cached() == null);
    const desk = pd.backdrop(fw, fh, false, null).?;
    const c = pd.cached().?;
    try std.testing.expectEqual(desk.pixels.ptr, c.pixels.ptr);
    try std.testing.expectEqual(desk.gen, c.gen);

    // A viewer pane's client on the right half of the window, sized like the
    // one T1907 timed.
    const rx: i32 = 700;
    const ry: i32 = 40;
    const w: usize = 880;
    const h: usize = 940;
    const tint: color_math.Rgb = .{ .r = 0x1E, .g = 0x22, .b = 0x2A };
    const sheet: pane_elevation.Sheet = .{};
    const pal = desk_palette.Palette.forWindow(null, false);
    const want = try alloc.alloc(u32, w * h);
    defer alloc.free(want);
    const got = try alloc.alloc(u32, w * h);
    defer alloc.free(got);
    const par = try alloc.alloc(u32, w * h);
    defer alloc.free(par);

    var eval_ns: u64 = std.math.maxInt(u64);
    var desk_ns: u64 = std.math.maxInt(u64);
    for (0..3) |_| {
        var t = try std.time.Timer.start();
        pane_elevation.glassSheetRegion(want, w, h, rx, ry, fw, fh, pal, tint, sheet);
        eval_ns = @min(eval_ns, t.read());
        t.reset();
        try std.testing.expect(pane_elevation.glassSheetFromDesk(got, w, h, rx, ry, c.pixels, @intCast(c.w), @intCast(c.h), tint, sheet));
        desk_ns = @min(desk_ns, t.read());
    }
    log.warn("T1923 viewer sheet {d}x{d}: evaluated {d}us, from the desk {d}us", .{ w, h, eval_ns / 1000, desk_ns / 1000 });

    // Every pixel is the sheet over the desk pixel the window paints there -
    // the bitmap its card rims are laid on, so the two meet without a seam.
    const uw: usize = @intCast(c.w);
    for (0..h) |row| for (0..w) |col| {
        const dp = c.pixels[(@as(usize, @intCast(ry)) + row) * uw + @as(usize, @intCast(rx)) + col];
        try std.testing.expectEqual(pane_elevation.sheetMix(dp, tint, sheet), got[row * w + col]);
    };
    // And within the desk's own stretch error of the evaluated gradient.
    var worst: u32 = 0;
    for (want, got) |a, b| {
        inline for (.{ 0, 8, 16 }) |sh| {
            const x: i32 = @intCast((a >> sh) & 0xFF);
            const y: i32 = @intCast((b >> sh) & 0xFF);
            worst = @max(worst, @abs(x - y));
        }
    }
    try std.testing.expect(worst <= 3);
    // A read where the gradient was math: the point of the task.
    try std.testing.expect(desk_ns < eval_ns);

    // The workers lay the same pixels.
    try std.testing.expect(sheet_workers.glassSheetFromDesk(par, w, h, rx, ry, c.pixels, @intCast(c.w), @intCast(c.h), tint, sheet));
    try std.testing.expectEqualSlices(u32, got, par);

    // Off the desk's edge (a pane the desk was not rendered under): false,
    // nothing written, and the caller evaluates.
    @memset(par, 0xDEAD_BEEF);
    try std.testing.expect(!sheet_workers.glassSheetFromDesk(par, w, h, fw - 100, ry, c.pixels, @intCast(c.w), @intCast(c.h), tint, sheet));
    try std.testing.expect(!pane_elevation.glassSheetFromDesk(par, w, h, -1, ry, c.pixels, @intCast(c.w), @intCast(c.h), tint, sheet));
    try std.testing.expect(!pane_elevation.glassSheetFromDesk(par, w, h, rx, fh - 10, c.pixels, @intCast(c.w), @intCast(c.h), tint, sheet));
    try std.testing.expectEqual(@as(u32, 0xDEAD_BEEF), par[0]);
}
