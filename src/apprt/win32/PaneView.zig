//! The win32 split tree's leaf type: a pane is EITHER a terminal or a
//! viewer (`docs/design/viewer-panes-windows.md`; T90a §3, T90c).
//!
//! Before this the tree was `SplitTree(Surface)`, which made "leaf" and
//! "terminal" the same word. Retyping it to `SplitTree(PaneView)` is what
//! lets a viewer be a normal tree citizen — it resizes, focuses, zooms,
//! closes and persists through exactly the same code paths, with no
//! per-action bypass (Mac's `BaseTerminalController` needed one; win32's
//! split management is leaf-kind-agnostic pure Zig, so it does not).
//!
//! Ownership. The tree stores `*PaneView` and drives the SplitTree view
//! protocol (`ref`/`unref`/`eql`) against it, so PaneView carries the
//! reference count the tree manipulates and owns the leaf underneath:
//!
//!   * `.terminal` — the PaneView holds ONE reference on the Surface
//!     (taken in `createTerminal`, released when the PaneView's own count
//!     reaches zero). Surface keeps its own counter so its existing
//!     teardown — hide, deinit, destroy — is unchanged.
//!   * `.viewer` — the PaneView owns the ViewerPane outright.
//!
//! Each Surface keeps a back-pointer to its PaneView (`Surface.pane_view`)
//! so the destroy paths that only have a `*Surface` (IPC registry forget)
//! can still name the leaf.
//!
//! Kind-generic accessors below are what the tree call sites use: layout,
//! visibility, z-order healing and close-intent all work on any pane. The
//! terminal-only ones (`surface()`, `terminal()`) make the narrowing
//! explicit at the sites that genuinely need a terminal.
const PaneView = @This();

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;

const w32 = @import("win32.zig");
const occlusion = @import("occlusion.zig");
const RefCount = @import("pane_refcount.zig").RefCount;
const Surface = @import("Surface.zig");
const ViewerPane = @import("ViewerPane.zig");
const HoverTint = @import("HoverTint.zig").HoverTint;
const StripFace = @import("StripFace.zig").StripFace;
const pane_hue = @import("pane_hue.zig");
const pane_elevation = @import("pane_elevation.zig");
const color_math = @import("color_math.zig");
const Window = @import("Window.zig");
const session_disconnect = @import("session_disconnect.zig");
const hero_snap_schedule = @import("hero_snap_schedule.zig");
const pane_stack_slide = @import("pane_stack_slide.zig");
const banner_layout = @import("banner_layout.zig");


pub const Kind = enum { terminal, viewer };

kind: union(Kind) {
    terminal: *Surface,
    viewer: *ViewerPane,
},

/// Reference count for SplitTree ownership. Starts at 0 because
/// `SplitTree.init`/`split` call `ref()` to take the first reference,
/// exactly as `Surface.ref_count` used to. The arithmetic — and the
/// underflow rule that keeps a failed-into-the-tree pane from leaking — lives
/// in `pane_refcount.zig`, which is unit-tested in every lane (T371).
ref_count: RefCount = .{},

/// Non-zero while the pane is stashed out of its tab's layout (T1827): still
/// a leaf of the tree, still running and targetable, just not on screen. The
/// larger the number the more recently it was stashed. `pane_stash.zig` owns
/// the meaning; nothing else should write it.
stash_seq: u64 = 0,

/// Tab group membership (T4276): several panes sharing one place in the
/// layout, one on show. `tab_group` is the group id (0 = no group),
/// `tab_rank` the position in the tab strip, `tab_shown` whether this is the
/// tab on show. `pane_tabs.zig` owns the meaning; nothing else should write
/// them.
tab_group: u32 = 0,
tab_rank: u32 = 0,
tab_shown: bool = false,

/// The rounded window region this pane's child was last cut to in the
/// elevated pane style (T1831): its size and corner shape packed, or 0 for
/// no region. `Window.applyCardRegions` owns it and skips a pane whose key
/// did not change, so a divider drag does not re-cut every pane every frame.
card_region_key: u64 = 0,

/// The pane's window is cut to nothing until the workspace switch that brought
/// it has its picture on screen (T4675, `handoff_veil.zig`).
veil: @import("handoff_veil.zig").Veil = .{},

/// The flat style's mid-slide cut this pane's child was last given, in its own
/// coordinates, or null when it has none (T2415). `Window.applyCardRegions`
/// owns it: a fold only ever shrinks the cut, and a shrinking cut is set
/// without a redraw (`pane_stack_slide.cutNeedsRedraw`).
card_region_cut: ?pane_stack_slide.Rect = null,

/// What of this pane's child its region shows, in its own coordinates, in
/// either style, or null when it has no region (T2485 D14): what a move lands
/// with until the pass's cut follows it. `Window.applyCardRegions` owns it.
card_region_shown: ?pane_stack_slide.Rect = null,

/// How far the last layout pass pulled this folding pane's window back inside
/// its card (T2485 D14, `pane_stack_slide.spillPull`), so its strip face pins
/// the carried frame where the glide has the pane rather than where the pull
/// left the window. `Window.placeGrid` owns it.
fold_pull: [2]i32 = .{ 0, 0 },

/// The desk slice this pane's terminal was last handed as its glass
/// backdrop (T1833): a hash of where the pane sits on which desk, or 0 for
/// none. `Window.syncGlassBackdrops` owns it, so a paint that moved nothing
/// re-sends nothing.
glass_backdrop_key: u64 = 0,

/// While the pane is tucked into a stacked row, the card size it is held at:
/// the size it last had on show (T2105). Null while it is on show.
/// `Window.planStackSlide` owns it; `pane_stack_slide.hold` is the rule.
stack_held: ?pane_stack_slide.Size = null,

/// The tint this pane takes while its sidebar row or tile is hovered (T2278),
/// created on the first hover. Kind-generic - Mac tints viewers too - so it
/// lives here rather than on the leaf, and goes with the PaneView.
hover_tint: ?*HoverTint = null,

/// The strip's face over this pane's card while it glides into or out of
/// its strip (T2288), created on the first such glide. Kind-generic for the
/// same reason as `hover_tint`.
strip_face: ?*StripFace = null,

/// Where this pane's card is in carrying its own picture through a fold
/// (T2457): `waiting` once its renderer has been asked for its last frame,
/// `ready` once that frame is in the surface's snapshot DIB. While `ready`
/// the live pane window is hidden and the strip face draws the whole card -
/// the frame pinned and cut by the narrowing card, faded out over the tween as
/// the strip's name fades in - so no frame shows the live content beside a
/// face moving on another clock, and the terminal is never resized.
/// `Window.planStackSlide` sets it; the glide's end clears it.
glide_snap: enum { none, waiting, ready } = .none,

/// The card carries its picture OUT of its strip (T2458): the pane was
/// placed at its slot's size while hidden, its renderer kept awake, and the
/// face draws the card from the frame it drew at that size, the content
/// fading in as the card widens. The live window is shown only once the card
/// is out, at the size it already has - no resize after the motion starts.
glide_unfold: bool = false,
/// The size the frame for an opening card was last asked for (T2458), so a
/// pane the hand re-sizes mid-glide asks again, once per new size.
glide_snap_want: ?struct { w: i32, h: i32 } = null,
/// `Surface.resizes` once the opening card's pane stood at its new size
/// (T2458): the oracle's count of resizes since is what must stay 0.
glide_resizes_at: u32 = 0,
/// An opening card just landed (T2458): the next pass, after its live window
/// is placed, logs how often it was resized on the way.
glide_landed: bool = false,

/// Wrap an existing Surface as a terminal pane. Takes one reference on the
/// surface, which is released when this PaneView is freed. The surface's
/// back-pointer is set here so `Surface` destroy paths can find the leaf.
pub fn createTerminal(alloc: Allocator, s: *Surface) Allocator.Error!*PaneView {
    const self = try alloc.create(PaneView);
    errdefer alloc.destroy(self);
    self.* = .{ .kind = .{ .terminal = try s.ref(alloc) } };
    s.pane_view = self;
    return self;
}

/// Wrap an existing ViewerPane. Takes ownership outright. The back-pointer is
/// set here for the reason the terminal arm's is: a title arriving at the pane
/// has to name a LEAF to the window (T383).
pub fn createViewer(alloc: Allocator, v: *ViewerPane) Allocator.Error!*PaneView {
    const self = try alloc.create(PaneView);
    self.* = .{ .kind = .{ .viewer = v } };
    v.pane_view = self;
    return self;
}

// -------------------------------------------------------------------------
// SplitTree view protocol
// -------------------------------------------------------------------------

/// SplitTree view protocol: increment reference count.
pub fn ref(self: *PaneView, alloc: Allocator) Allocator.Error!*PaneView {
    _ = alloc;
    self.ref_count.retain();
    return self;
}

/// SplitTree view protocol: decrement reference count, freeing the pane (and
/// the leaf it owns) at zero.
pub fn unref(self: *PaneView, alloc: Allocator) void {
    if (!self.ref_count.release()) return;
    // Before the leaf: its child HWND owns the tint's popup.
    if (self.hover_tint) |t| {
        t.destroy();
        self.hover_tint = null;
    }
    if (self.strip_face) |f| {
        f.destroy();
        self.strip_face = null;
    }
    switch (self.kind) {
        // Surface.unref runs its own hide/deinit/destroy at zero. The
        // back-pointer stays valid across it ON PURPOSE: Surface teardown
        // reaches back into the IPC registry to forget its own name, and
        // that name is keyed on the PaneView. We free ourselves after.
        .terminal => |s| s.unref(alloc),
        .viewer => |v| {
            v.deinit(alloc);
            alloc.destroy(v);
        },
    }
    alloc.destroy(self);
}

/// SplitTree view protocol: identity comparison.
pub fn eql(self: *const PaneView, other: *const PaneView) bool {
    return self == other;
}

/// Free a pane that never made it into a tree — a `SplitTree.init`/`split`
/// that failed after `createTerminal`. The tree's ref/unref pair never ran,
/// so the count is still zero and calling `unref` directly would underflow
/// it to `maxInt(u32)` and leak everything underneath.
pub fn destroyUnowned(self: *PaneView, alloc: Allocator) void {
    self.ref_count.adoptUnowned();
    self.unref(alloc);
}

// -------------------------------------------------------------------------
// Kind-generic accessors (every tree call site uses these)
// -------------------------------------------------------------------------

/// The pane's kind, for switch sites that need to name it.
pub fn paneKind(self: *const PaneView) Kind {
    return std.meta.activeTag(self.kind);
}

pub fn isTerminal(self: *const PaneView) bool {
    return self.kind == .terminal;
}

pub fn isViewer(self: *const PaneView) bool {
    return self.kind == .viewer;
}

/// The pane's child window, if it has been created yet.
pub fn hwnd(self: *const PaneView) ?w32.HWND {
    return switch (self.kind) {
        .terminal => |s| s.hwnd,
        .viewer => |v| v.hwnd,
    };
}

/// The window this pane lives in.
pub fn parentWindow(self: *const PaneView) *Window {
    return switch (self.kind) {
        .terminal => |s| s.parent_window,
        .viewer => |v| v.parent_window,
    };
}

/// Point this pane at the window that now OWNS it (T1538).
///
/// The back-pointer is read by everything a pane does that needs its host —
/// layout, the banner, the menu, the title — so it has to move in the same
/// breath as the HWND re-parent, never separately: a pane whose `hwnd` lives
/// under window B while its `parent_window` still names A reaches through the
/// old window for its own geometry, which is a crash waiting for the first
/// close.
pub fn setParentWindow(self: *PaneView, window: *Window) void {
    switch (self.kind) {
        .terminal => |s| s.parent_window = window,
        .viewer => |v| v.parent_window = window,
    }
}

/// This pane's stable id (T113). Valid for both kinds.
pub fn paneId(self: *const PaneView) []const u8 {
    return switch (self.kind) {
        .terminal => |s| s.paneId(),
        .viewer => |v| v.paneId(),
    };
}

/// The pane's current title, if it has one.
pub fn title(self: *const PaneView) ?[:0]const u8 {
    return switch (self.kind) {
        .terminal => |s| s.title,
        .viewer => |v| v.title,
    };
}

/// The title is one the user set (Change Pane Title, the sidebar's pencil -
/// `Surface.setUserTitle`), which outranks a banner's (T2339). A viewer's
/// title is its page's.
pub fn userTitled(self: *const PaneView) bool {
    return switch (self.kind) {
        .terminal => |s| s.title_from_terminal != null,
        .viewer => false,
    };
}

/// Occlusion. Terminals park their renderer; viewers just hide.
///
/// A pane whose WINDOW nobody can see stays hidden whatever the caller asks
/// (T2914): every layout pass marks its panes visible, and in a covered or
/// minimized window that used to undo the occlusion until the next poll. The
/// window's reveal (`Window.applyOcclusion`) clears `occluded` before it
/// shows the panes, so it is never held here.
///
/// A PARKED workspace's panes (single-window mode, T3192) are held the same
/// way: the workspace has no window, so nobody can see them, and a layout
/// pass or a `+split` made while it waits must not wake them. Its adoption of
/// the shared window is what shows them again.
pub fn setVisible(self: *PaneView, visible: bool) void {
    const win = self.parentWindow();
    const shows = occlusion.paneShows(visible, win.occluded or win.isParked());
    // Held because the window is hidden: give back its render targets too.
    if (visible and !shows) self.setWindowHidden(true);
    switch (self.kind) {
        .terminal => |s| s.setVisible(shows),
        .viewer => |v| v.setVisible(shows),
    }
}

/// Whether the pane is presenting right now - a terminal whose renderer was
/// last told it is visible (a fresh one, never told, is), or a viewer on
/// show - and whether a terminal has given its render targets back. Read by
/// the debug `workspaces` seam (T3192) so a test can see that a parked
/// workspace draws nothing.
pub fn presenting(self: *const PaneView) bool {
    return switch (self.kind) {
        .terminal => |s| s.reported_visible orelse true,
        .viewer => |v| v.visible,
    };
}

pub fn targetsReleased(self: *const PaneView) bool {
    return switch (self.kind) {
        .terminal => |s| s.window_hidden.load(.acquire),
        .viewer => true,
    };
}

/// How many of this pane's popups are on screen (seam, T3192).
pub fn overlaysShown(self: *const PaneView) usize {
    var n: usize = 0;
    if (self.hover_tint) |t| {
        if (w32.IsWindowVisible(t.hwnd) != 0) n += 1;
    }
    if (self.strip_face) |f| {
        if (w32.IsWindowVisible(f.hwnd) != 0) n += 1;
    }
    switch (self.kind) {
        .terminal => |s| n += s.overlaysShown(),
        .viewer => |v| if (v.dim_overlay) |d| {
            if (w32.IsWindowVisible(d.hwnd) != 0) n += 1;
        },
    }
    return n;
}

/// Hide a pane nothing will read the pixels of while it is hidden - one a
/// zoom is drawn over, or one in the stash (T3104, Mac e15077861) - and give
/// back its render targets, as a hidden window's or background tab's panes do.
/// It redraws in full when it is shown again. Not for a pane whose frame is
/// still read while hidden: a stack card its strip face carries (T2457).
pub fn hideReleasing(self: *PaneView) void {
    self.setWindowHidden(true);
    self.setVisible(false);
}

/// The pane's window was hidden or shown (T2474, `Surface.window_hidden`).
/// Call before `setVisible`. Viewers keep nothing window-sized to give back.
pub fn setWindowHidden(self: *PaneView, hidden: bool) void {
    switch (self.kind) {
        .terminal => |s| s.window_hidden.store(hidden, .release),
        .viewer => {},
    }
}

/// Height reserved above the pane content for a sticky banner (T101).
/// Banners are terminal-only (`+set-banner` rejects viewers), so a viewer
/// reserves nothing.
pub fn bannerLayoutInset(self: *PaneView, slot_w: i32, slot_h: i32) i32 {
    return switch (self.kind) {
        .terminal => |s| s.bannerLayoutInset(slot_w, slot_h),
        .viewer => 0,
    };
}

/// The banner band this pane's last placement reserved, measured at nothing
/// (T3987): for geometry against a rect its window is not being placed at.
pub fn bannerCommittedInset(self: *PaneView) i32 {
    return switch (self.kind) {
        .terminal => |s| s.bannerCommittedInset(),
        .viewer => 0,
    };
}

/// How far the layout moves this pane's window down for a banner band
/// `inset` px tall (T2566): all of it, except on the composition path, where
/// a terminal's window spans the band and its grid starts below it.
pub fn bannerWindowOffset(self: *PaneView, inset: i32) i32 {
    return switch (self.kind) {
        .terminal => |s| s.bannerWindowOffset(inset),
        .viewer => inset,
    };
}

/// Show the unfocused-split dim overlay (T74). Terminal panes only: viewer
/// panes never dim (T1809, user directive 2026-10-10, reversing T380), the
/// same as Mac. `dim_math.shouldDim` already says no for a viewer; this arm
/// is the second lock, so no caller can put a wash over a viewer by asking.
pub fn showDimOverlay(self: *PaneView, color: u32, alpha: u8, batch: ?*?w32.HDWP) void {
    switch (self.kind) {
        .terminal => |s| s.showDimOverlay(color, alpha, batch),
        .viewer => |v| v.hideDimOverlay(),
    }
}

pub fn hideDimOverlay(self: *PaneView) void {
    switch (self.kind) {
        .terminal => |s| s.hideDimOverlay(),
        .viewer => |v| v.hideDimOverlay(),
    }
}

/// A card opening out of its strip whose face draws it (T2458): the live
/// window is hidden at its new size, cut to the card, while the face carries
/// the content. Its banner stays on show over the card all the same (T2661).
pub fn openingCarried(self: *const PaneView) bool {
    return self.glide_unfold and self.glide_snap != .none;
}

/// A card opening out of its strip (above), or one folding into it whose
/// face draws the frame it carries (T2457): either way the live window is
/// hidden under the face, and the banner rides the card on its popup instead
/// of hiding with the window (T2661, T2674). `banner_layout.faceCarried`.
pub fn faceCarried(self: *const PaneView) bool {
    const face_carrying = if (self.strip_face) |f| f.shown and f.carrying else false;
    return banner_layout.faceCarried(
        self.glide_unfold,
        self.glide_snap != .none,
        self.glide_snap == .ready,
        face_carrying,
    );
}

/// Take every layered popup this pane owns off screen now (T2012), for a
/// pane that leaves the layout while staying alive. A viewer's only popup is
/// its dim wash.
pub fn hideOverlays(self: *PaneView) void {
    if (self.hover_tint) |t| t.hide();
    if (self.strip_face) |f| f.hide();
    switch (self.kind) {
        .terminal => |s| s.hideOverlays(),
        .viewer => |v| v.hideDimOverlay(),
    }
}

/// Every popup HWND this pane has made, terminal or viewer (T3202).
fn eachPopup(self: *const PaneView, ctx: anytype, comptime f: fn (@TypeOf(ctx), w32.HWND) void) void {
    if (self.hover_tint) |t| f(ctx, t.hwnd);
    if (self.strip_face) |s| f(ctx, s.hwnd);
    switch (self.kind) {
        .terminal => |s| s.eachPopup(ctx, f),
        .viewer => |v| {
            if (v.dim_overlay) |d| f(ctx, d.hwnd);
            // The toolbar tooltips are owned popups of a child of the pane.
            if (v.nav) |n| if (n.tip) |h| f(ctx, h);
        },
    }
}

/// Hand every popup this pane owns to the top-level window the pane is in NOW
/// (T3202). A popup is owned by the top-level its pane was in when it was made,
/// and `SetParent` does not move that: so every path that takes a pane to
/// another top-level - a cross-window rearrange, a single-window-mode
/// hand-off, a park - calls this after re-parenting, or the popups stay owned
/// by the window the pane left and die when that window is destroyed.
pub fn reownPopups(self: *const PaneView) void {
    const owner = self.hwnd() orelse return;
    var moved: usize = 0;
    const Ctx = struct { owner: w32.HWND, moved: *usize };
    self.eachPopup(Ctx{ .owner = owner, .moved = &moved }, struct {
        fn f(c: Ctx, h: w32.HWND) void {
            if (w32.reownPopup(h, c.owner)) c.moved.* += 1;
        }
    }.f);
    if (moved > 0) std.log.scoped(.win32_pane).debug("pane popups re-owned pane={s} n={d}", .{ self.paneId(), moved });
}

/// How many of this pane's popups are owned by a window the pane is not in
/// (seam, T3202). Zero unless a re-parent forgot `reownPopups`.
pub fn popupsMisowned(self: *const PaneView) usize {
    const owner = self.hwnd() orelse return 0;
    var n: usize = 0;
    const Ctx = struct { owner: w32.HWND, n: *usize };
    self.eachPopup(Ctx{ .owner = owner, .n = &n }, struct {
        fn f(c: Ctx, h: w32.HWND) void {
            if (w32.popupMisowned(h, c.owner)) c.n.* += 1;
        }
    }.f);
    return n;
}

/// Re-check the z-order of this pane's layered popups (T142).
pub fn healOverlayZOrders(self: *PaneView) void {
    if (self.hover_tint) |t| if (self.hwnd()) |owner| w32.healOverlayZOrder(t.hwnd, owner);
    if (self.strip_face) |f| if (self.hwnd()) |owner| w32.healOverlayZOrder(f.hwnd, owner);
    switch (self.kind) {
        .terminal => |s| s.healOverlayZOrders(),
        .viewer => |v| v.healOverlayZOrders(),
    }
}

/// Show, glue, fade or hide this pane's sidebar-hover tint (T2278): on while
/// `want` (its sidebar row or tile is under the pointer), in `c`. Follows the
/// pane's card: rounded in the elevated style (`card_region_key` bit 0), with
/// square top corners under a header or banner (bit 1). A pane that was never
/// hovered pays one null test.
pub fn updateHoverTint(self: *PaneView, want: bool, c: color_math.Rgb, scale: f32) void {
    if (!want and self.hover_tint == null) return;
    const owner = self.hwnd() orelse return;
    if (self.hover_tint == null) {
        const app = self.parentWindow().app;
        // A terminal pane's composition tree carries the tint as a child
        // visual (T2762); a viewer has none, so its tint is the popup.
        const slot = switch (self.kind) {
            .terminal => |s| &s.comp_overlay_slot,
            .viewer => null,
        };
        self.hover_tint = HoverTint.create(app.core_app.alloc, owner, app.hinstance, slot) catch |err| {
            std.log.scoped(.win32_hover_tint).warn("hover tint create failed err={}", .{err});
            return;
        };
        switch (self.kind) {
            .terminal => |s| self.hover_tint.?.grid_band = &s.grid_band,
            .viewer => {},
        }
    }
    const t = self.hover_tint.?;
    t.matchOwnerRegion(self.card_region_key);
    const key = self.card_region_key;
    const shape: pane_hue.Shape = if (key & 1 != 0)
        .{ .radius = pane_elevation.childRadiusPx(scale), .square_top = key & 2 != 0 }
    else
        .{};
    t.update(want, c, shape, scale);
    // A tint on an unfocused pane goes under its dim, as on Mac (T2335).
    if (self.surface()) |sf| sf.seatDimOverChrome();
}

/// A pane's most recent hero-mode thumbnail: a 32-bit DIB plus the pixel size
/// it was captured at. Both kinds produce one — a terminal from its renderer
/// thread's GL readback, a viewer from `ICoreWebView2::CapturePreview` — so the
/// carousel never has to ask what kind of leaf it is painting.
pub const HeroSnapshot = struct {
    dib: w32.HANDLE,
    w: i32,
    h: i32,
};

/// The pane's current thumbnail, or null when it has not produced one yet.
///
/// Kind-generic ON PURPOSE (T397). Hero mode used to narrow through
/// `surface()` here, which made a viewer leaf paint *nothing* — the tile slot
/// was still counted, so the strip showed a hole rather than an exclusion.
/// Mac's `HeroModeView` settled the same question the other way round ("every
/// pane participates: terminals and viewers alike"), so the win32 answer is
/// this accessor: every leaf has a tile, and whether it has CONTENT yet is a
/// separate, temporary question that both kinds answer the same way.
pub fn heroSnapshot(self: *const PaneView) ?HeroSnapshot {
    switch (self.kind) {
        .terminal => |s| {
            const dib = s.snap_dib orelse return null;
            if (s.snap_dib_w <= 0 or s.snap_dib_h <= 0) return null;
            return .{ .dib = dib, .w = s.snap_dib_w, .h = s.snap_dib_h };
        },
        .viewer => |v| {
            const dib = v.snap_dib orelse return null;
            if (v.snap_dib_w <= 0 or v.snap_dib_h <= 0) return null;
            return .{ .dib = dib, .w = v.snap_dib_w, .h = v.snap_dib_h };
        },
    }
}

/// Ask this pane for a fresh hero thumbnail sized to `w`x`h` device pixels,
/// if `sched` says one is due for its kind (T1423). Both kinds are
/// asynchronous and both keep their own pacing state, so the carousel's
/// heartbeat can call this on every tick. True when a capture was asked for.
pub fn heroSnapRequest(
    self: *PaneView,
    w: u32,
    h: u32,
    sched: *const hero_snap_schedule.Scheduler,
    now_ms: i64,
) bool {
    return switch (self.kind) {
        .terminal => |s| s.heroSnapTick(w, h, sched, now_ms),
        .viewer => |v| v.heroSnapRequest(w, h, sched, now_ms),
    };
}

/// Ask the pane for its last frame at its full `w`x`h` for a fold to carry,
/// on each kind's hero snapshot path: a terminal's renderer readback (T2457),
/// a viewer's `CapturePreview` (T2460). False when none is on its way, and
/// the fold keeps the live window and the face over it.
pub fn glideSnapRequest(self: *PaneView, w: u32, h: u32) bool {
    switch (self.kind) {
        .terminal => |s| {
            if (!s.core_surface_ready) return false;
            s.heroSnapRequest(w, h);
            return true;
        },
        .viewer => |v| return v.glideSnapRequest(w, h),
    }
}

/// Ask the pane for the first frame it draws at exactly `w`x`h` (T2458): a
/// pane opening out of its strip was just resized to that while hidden, and
/// its card carries that frame. A terminal's renderer draws it unscaled; a
/// viewer's page is captured once it has laid out at that size (T2635).
/// False when nothing was asked, and the next frame asks again.
pub fn glideSnapRequestExact(self: *PaneView, w: u32, h: u32) bool {
    switch (self.kind) {
        .terminal => |s| {
            if (!s.core_surface_ready) return false;
            s.exactSnapRequest(w, h);
            return true;
        },
        .viewer => |v| return v.exactSnapRequest(w, h),
    }
}

/// Whether this pane opens out of its strip carrying its own frame (T2458,
/// T2635): placed at its slot's size while hidden and drawn by its card's
/// face from what it draws there. Every terminal; a viewer whose page is up
/// to be captured.
pub fn opensCarried(self: *const PaneView) bool {
    return switch (self.kind) {
        .terminal => true,
        .viewer => |v| {
            // viewer-unfold-carried.ps1's negative control: the shape before
            // T2635, a viewer opening as its live page under the face.
            if (comptime builtin.mode == .Debug) {
                if (std.process.hasEnvVarConstant("GHOZTTY_TEST_VIEWER_OPEN_LIVE")) return false;
            }
            return v.controller != null;
        },
    };
}

/// Whether the frame in hand is the one an opening card asked for at
/// `w` x `h` (T2458, T2635) - never an older capture that answered late. A
/// terminal's frame is drawn at exactly that size; a viewer's is scaled to
/// it, so the viewer says whether the page it captured was laid out there.
pub fn openingFrameLanded(self: *const PaneView, w: i32, h: i32) bool {
    const fr = self.glideFrame() orelse return false;
    if (fr.w != w or fr.h != h) return false;
    return switch (self.kind) {
        .terminal => true,
        .viewer => |v| v.exact_landed,
    };
}

/// Keep an opening card's pane drawing while it is hidden (T2458, T2635): a
/// terminal's renderer stays awake; a viewer's page renders under its hidden
/// host window, so it can be captured at its new size.
pub fn setOpeningAwake(self: *PaneView) void {
    switch (self.kind) {
        .terminal => self.setVisible(true),
        .viewer => |v| {
            const win = self.parentWindow();
            if (!occlusion.paneShows(true, win.occluded or win.isParked())) return self.setVisible(true);
            v.renderHidden();
        },
    }
}

/// How many times the pane has taken a new size (T2458's oracle, a viewer's
/// since T2635).
pub fn resizeCount(self: *const PaneView) u32 {
    return switch (self.kind) {
        .terminal => |s| s.resizes,
        .viewer => |v| v.resizes,
    };
}

/// The frame `glideSnapRequest` asked for, once published: bottom-up pixels,
/// `w` x `h`. Null before it lands.
pub fn glideFrame(self: *const PaneView) ?struct { pixels: []const u32, w: i32, h: i32 } {
    switch (self.kind) {
        .terminal => |s| {
            const bits = s.snap_dib_bits orelse return null;
            if (s.snap_dib_w <= 0 or s.snap_dib_h <= 0) return null;
            const n: usize = @as(usize, @intCast(s.snap_dib_w)) * @as(usize, @intCast(s.snap_dib_h));
            const px: [*]const u32 = @ptrCast(@alignCast(bits));
            return .{ .pixels = px[0..n], .w = s.snap_dib_w, .h = s.snap_dib_h };
        },
        .viewer => |v| {
            const px = v.glideFrame() orelse return null;
            return .{ .pixels = px, .w = v.snap_dib_w, .h = v.snap_dib_h };
        },
    }
}

/// Give back the pane's snapshot pixels (T3001): called when the glide, drag
/// ghost or hero carousel that asked for them is over. The next request
/// captures afresh.
pub fn releaseSnapshot(self: *PaneView) void {
    switch (self.kind) {
        .terminal => |s| s.releaseSnapshot(),
        .viewer => |v| v.releaseSnapshot(),
    }
}

/// GUI thread, on `WM_APP_HERO_SNAP`: fold whatever the pane captured into its
/// DIB cache. True when the cache actually changed, i.e. the tile needs a
/// repaint.
pub fn heroSnapPublish(self: *PaneView) bool {
    return switch (self.kind) {
        .terminal => |s| s.heroSnapPublish(),
        .viewer => |v| v.heroSnapPublish(),
    };
}

/// Mark this pane to END its agent session rather than detach (T89e).
/// Viewers never own an agent session, so this is a no-op for them.
pub fn setSessionCloseIntent(self: *PaneView, intent: bool) void {
    switch (self.kind) {
        .terminal => |s| s.setSessionCloseIntent(intent),
        .viewer => {},
    }
}

/// Record the user's **Disconnect** for this pane (T1390), so every later
/// CLOSE-on-free marking is refused. A viewer owns no agent session, so there
/// is nothing to keep and nothing to pin.
pub fn pinDetach(self: *PaneView) void {
    switch (self.kind) {
        .terminal => |s| s.pinDetach(),
        .viewer => {},
    }
}

/// Release the Disconnect pin (a `+rearrange` kept this pane, so it is live
/// again and a later close is an ordinary close).
pub fn clearDetachPin(self: *PaneView) void {
    switch (self.kind) {
        .terminal => |s| s.clearDetachPin(),
        .viewer => {},
    }
}

/// The facts `session_disconnect` decides on. A viewer reports `has_surface =
/// false`, which is exactly why it is never counted in a Disconnect offer.
pub fn disconnectFacts(self: *PaneView) session_disconnect.PaneFacts {
    return switch (self.kind) {
        .terminal => |s| s.disconnectFacts(),
        .viewer => .{
            .has_surface = false,
            .process_exited = true,
            .confirm_close_enabled = false,
        },
    };
}

// -------------------------------------------------------------------------
// Terminal narrowing
// -------------------------------------------------------------------------

/// The underlying Surface, or null if this pane is a viewer. Call sites that
/// are terminal-only (`+send-keys`, `+read`, activity state, hero snapshots)
/// narrow through this.
pub fn surface(self: *const PaneView) ?*Surface {
    return switch (self.kind) {
        .terminal => |s| s,
        .viewer => null,
    };
}

/// The underlying ViewerPane, or null if this pane is a terminal.
pub fn viewer(self: *const PaneView) ?*ViewerPane {
    return switch (self.kind) {
        .terminal => null,
        .viewer => |v| v,
    };
}

test "the union carries the kind, so a leaf is never ambiguous" {
    // The point of the retype: `isTerminal`/`isViewer`/`paneKind` all read
    // the SAME tag, so there is no second place for a leaf's kind to live
    // and disagree (that is why `IpcRegistry.Target` keeps two variants
    // rather than growing a third `.viewerPane` one).
    const Payload = @FieldType(PaneView, "kind");
    try std.testing.expectEqual(Kind, @typeInfo(Payload).@"union".tag_type.?);
    try std.testing.expectEqual(@as(usize, 2), @typeInfo(Payload).@"union".fields.len);
}
