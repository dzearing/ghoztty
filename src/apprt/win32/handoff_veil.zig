//! Arriving terminal windows cut to nothing until their pictures are up
//! (T4675).
//!
//! A terminal on the window's composition tree is a picture in the window's
//! pane layer plus a child window there for input only. On a window with no
//! redirection surface (T2548) that child window composes as a HOLE: the
//! desk and its backstop hang on the target under the children, so where a
//! child has nothing over it the desktop itself shows. At rest the picture
//! covers it. In a workspace switch the children are shown by the layout pass,
//! at once, while the pictures wait for the adoption's one held commit - so
//! for those frames the user saw the desktop in the shape of the arriving
//! panes, on every switch (night film 2027-01-01: 14 of 14, and 0 of 14 with
//! the redirection surface kept).
//!
//! So an arriving terminal's window takes an empty region before it can show,
//! which leaves nothing of it to compose. `applyCardRegions` leaves a veiled
//! pane's region alone, and a short timer after the commit gives every pane
//! the region it should have: by then its picture is on screen over it. The
//! window is shown, placed and focused as ever; only a click in those few
//! frames falls through to the window behind it.
const std = @import("std");
const w32 = @import("win32.zig");
const Window = @import("Window.zig");
const PaneView = @import("PaneView.zig");

const log = std.log.scoped(.handoff_veil);

/// `WM_TIMER` id on the shared window: the adoption's commit is on screen.
pub const timer_id: usize = 0x4856; // 'HV'

/// Two refreshes at 60 Hz: the commit is made before the timer is armed, and
/// DWM takes it at its next compose.
pub const settle_ms: u32 = 34;

/// `PaneView.card_region_key` of a pane whose region was taken off behind
/// `applyCardRegions`' back. Even and not zero, as `glide_region_pending` is,
/// so it equals no real key and the next pass always cuts.
pub const stale_key: u64 = 4;

/// How many ticks a pane whose picture never comes stays veiled: half a
/// second. A cold pane's first frame takes a few tens of ms; one that fell back
/// to presenting on its own window never joins the tree at all.
pub const wait_ticks: u8 = 15;

/// A pane's own veil (`PaneView.veil`).
pub const Veil = struct {
    stage: enum { off, waiting, settling } = .off,
    ticks: u8 = 0,

    pub fn on(self: Veil) bool {
        return self.stage != .off;
    }

    /// One timer tick; `up`: the pane's picture is in the window's tree, or
    /// none is coming. True when the veil lifts now. A picture that went up
    /// since the last tick gets one more, so its commit is on screen first.
    pub fn tick(self: *Veil, up: bool) bool {
        switch (self.stage) {
            .off => return false,
            .settling => {},
            .waiting => {
                self.ticks +|= 1;
                if (up) self.stage = .settling;
                if (up or self.ticks < wait_ticks) return false;
            },
        }
        self.* = .{};
        return true;
    }
};

/// Before the arriving panes come into `self`'s window. Every terminal of a
/// window with no redirection surface: one never shown before has no picture
/// yet, and its window would be a hole until it has. And every viewer: its
/// host window is no hole, but it covered the leaving workspace's header bars
/// from the moment it was shown - longest on a first visit, when its web view
/// is not even made yet.
pub fn veil(self: *Window) void {
    if (!self.noredir) return;
    self.eachPane({}, veilPane);
}

fn veilPane(_: void, view: *PaneView) void {
    const h = view.hwnd() orelse return;
    const none = w32.CreateRectRgn(0, 0, 0, 0) orelse return;
    // The system owns the region once it takes it.
    if (w32.SetWindowRgn(h, none, 0) == 0) {
        _ = w32.DeleteObject(none);
        return;
    }
    view.veil = .{ .stage = .waiting };
    view.card_region_key = stale_key;
}

/// Nothing more to wait for: the picture is in the tree, or the pane is not
/// on show, or the window refused it and it presents on its own.
fn pictureUp(view: *PaneView) bool {
    if (view.viewer()) |vp| if (vp.comp_controller != null and vp.comp_visual == null) return !shown(view);
    const sf = view.surface() orelse return true;
    if (sf.tree_visual != null or sf.comp_tree_slot.refused.load(.acquire)) return true;
    return !shown(view);
}

fn shown(view: *PaneView) bool {
    const h = view.hwnd() orelse return false;
    return w32.GetWindowLongW(h, w32.GWL_STYLE) & w32.WS_VISIBLE_STYLE != 0;
}

/// The adoption's commit is made: lift the veils once it is on screen.
pub fn armLift(self: *Window) void {
    if (!self.noredir) return;
    self.eachPane({}, settleReady);
    if (self.hwnd) |h| _ = w32.SetTimer(h, timer_id, settle_ms, null);
}

fn settleReady(_: void, view: *PaneView) void {
    if (view.veil.stage == .waiting and pictureUp(view)) view.veil.stage = .settling;
}

const Tally = struct { lifted: usize = 0, left: usize = 0 };

/// The timer: every pane whose picture is on screen gets the region its card
/// has now; the rest wait for the next tick.
pub fn lift(self: *Window) void {
    var n: Tally = .{};
    self.eachPane(&n, tickPane);
    if (n.left == 0) if (self.hwnd) |h| {
        _ = w32.KillTimer(h, timer_id);
    };
    if (n.lifted == 0) return;
    self.applyCardRegions(self.applied_pane_style == .elevated, .desk_paints_next);
    log.debug("workspace hand-off veil lifted panes={d} left={d}", .{ n.lifted, n.left });
}

fn tickPane(n: *Tally, view: *PaneView) void {
    if (view.veil.tick(pictureUp(view))) n.lifted += 1;
    if (view.veil.on()) n.left += 1;
}

/// A workspace parked again before its veil lifted: its windows, hidden now,
/// get their whole shape back, so nothing that shows one later finds it empty.
pub fn parkPane(_: void, view: *PaneView) void {
    if (!view.veil.on()) return;
    view.veil = .{};
    view.card_region_key = 0;
    if (view.hwnd()) |h| _ = w32.SetWindowRgn(h, null, 0);
}

test "T4675: a pane with its picture up at the commit lifts on the first tick" {
    var v: Veil = .{ .stage = .settling };
    try std.testing.expect(v.tick(true));
    try std.testing.expect(!v.on());
    // Off, a tick does nothing.
    try std.testing.expect(!v.tick(true));
}

test "T4675: a cold pane waits for its picture, then one tick more" {
    var v: Veil = .{ .stage = .waiting };
    try std.testing.expect(!v.tick(false));
    try std.testing.expect(!v.tick(true));
    try std.testing.expect(v.on());
    try std.testing.expect(v.tick(true));
}

test "T4675: a picture that never comes cannot keep a pane veiled" {
    var v: Veil = .{ .stage = .waiting };
    var n: usize = 0;
    while (!v.tick(false)) n += 1;
    try std.testing.expectEqual(@as(usize, wait_ticks - 1), n);
    try std.testing.expect(!v.on());
}

test "T4675: the veil's key equals no region a pass would cut" {
    const window_card_regions = @import("window_card_regions.zig");
    try std.testing.expect(stale_key != 0);
    try std.testing.expect(stale_key & 1 == 0);
    try std.testing.expect(stale_key != window_card_regions.glide_region_pending);
}
