//! Whether a viewer on show still owes the window its page (T4665).
//!
//! A restored workspace's viewers are made while it is parked (T4633), so its
//! first show finds them ready - unless the person switches to it before the
//! browser has answered. The page and its address band then joined the window
//! 10-200 ms after the workspace did. `window_pane_handoff` holds the reveal
//! while this says `pending`, off the UI thread and inside
//! `restore_handoff_gate.viewer_timeout_ms`.
//!
//! The controller only, never the page's load: a slow site must not hold a
//! switch.
const std = @import("std");
const w32 = @import("win32.zig");
const chrome_comp = @import("chrome_comp.zig");
const viewer_comp = @import("viewer_comp.zig");
const ViewerPane = @import("ViewerPane.zig");
const Window = @import("Window.zig");

/// What `owes` reads, so the rule is a pure one.
pub const Facts = struct {
    /// The pane is on show in the workspace being revealed.
    visible: bool,
    state: ViewerPane.State,
    /// Null until the environment has answered.
    hosting: ?viewer_comp.Hosting,
    /// The page is a composition-hosted one (its controller has arrived).
    composed: bool,
    /// ... and hangs in the window's current host.
    attached: bool,
};

/// Is this page still to come? A child-window page draws itself whatever the
/// window's commit does, so there is nothing to hold for; a failed one shows
/// its error card.
pub fn owes(f: Facts) bool {
    if (!f.visible) return false;
    if (f.hosting) |h| if (!h.composed()) return false;
    return switch (f.state) {
        .waiting_env, .creating => true,
        .ready => f.composed and !f.attached,
        .idle, .failed => false,
    };
}

/// `owes` for a live pane. One whose page just joined gets its address band
/// painted now: the band's own paint is what hangs it over the page, and left
/// to the message queue it would come up after the commit this wait is for.
pub fn pending(vp: *ViewerPane, h: *chrome_comp.Host) bool {
    const attached = vp.comp_visual != null and vp.comp_epoch == h.epoch;
    if (owes(.{
        .visible = vp.visible,
        .state = vp.state,
        .hosting = vp.hosting,
        .composed = vp.comp_controller != null,
        .attached = attached,
    })) return true;
    if (vp.visible and attached and !vp.band.failed and !vp.band.live(h)) if (vp.nav) |n| {
        _ = w32.RedrawWindow(n.hwnd, null, null, w32.RDW_INVALIDATE | w32.RDW_UPDATENOW);
    };
    return false;
}

/// The window whose composition host a viewer of `parent` will hang in: its
/// own, or for a workspace with no window the one on show, which it adopts. A
/// workspace closed and waiting for its undo is off the workspace list, but
/// has no window either and comes back the same way.
pub fn hostWindow(parent: *const Window) *const Window {
    if (parent.hwnd != null) return parent;
    return parent.app.workspaces.active orelse parent;
}

test "T4665: a page still being made is owed; a child-window, failed or hidden one is not" {
    const base: Facts = .{ .visible = true, .state = .creating, .hosting = .composition, .composed = false, .attached = false };
    try std.testing.expect(owes(base));
    var f = base;
    f.state = .waiting_env;
    f.hosting = null;
    try std.testing.expect(owes(f));
    f = base;
    f.visible = false;
    try std.testing.expect(!owes(f));
    f = base;
    f.hosting = .window_screen_reader;
    try std.testing.expect(!owes(f));
    f = base;
    f.state = .failed;
    try std.testing.expect(!owes(f));
    // The controller has come: owed until its page hangs in this host.
    f = base;
    f.state = .ready;
    f.composed = true;
    try std.testing.expect(owes(f));
    f.attached = true;
    try std.testing.expect(!owes(f));
    // Fell back to a child window after the composition route failed.
    f.composed = false;
    f.attached = false;
    try std.testing.expect(!owes(f));
}
