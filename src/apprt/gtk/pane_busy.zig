//! Which pane sidebar rows sheen as busy on GTK, the pure half (T3824, Linux
//! L10h; docs/reference/pane-sidebar.md "Activity"; Mac `PaneView.isWorking`,
//! `PaneSidebarWindowActivity`, `PaneSidebarWindowHeader.showsBusy`; win32
//! T2279 `PaneSidebar.isWorking` and T2447 `pane_sidebar.headShowsBusy`).
//!
//! A pane is busy while its activity state says so (the agent hooks,
//! `+set-state busy` / OSC 7777) OR a program in it reports progress (OSC
//! 9;4) - what lights a pane's border on the other two platforms - so its
//! icon animates whenever that border would. A report that is not renewed
//! for 15 s lapses (Mac `progressReportTimer`, win32 `busy_light.EXPIRE_MS`),
//! so a program that dies mid-report never leaves a pane busy for good.
//!
//! A window's busy is its panes' rolled up, stashed ones included. Its rail
//! tile always shows it; its header row only while folded - open, the busy
//! pane's own row under it already does.
//!
//! The report rule (`shapeFor`) is win32's `busy_light.zig`, which is the
//! Mac's split draw for draw: a `remove` is not work, every other state is.
//!
//! No GTK imports, so the tests run in the `none` lane.
const std = @import("std");
const testing = std.testing;
const busy_light = @import("../win32/busy_light.zig");

pub const Report = busy_light.Report;
pub const State = busy_light.State;

/// How long a progress report holds a pane busy without being renewed.
pub const EXPIRE_MS: u32 = @intCast(busy_light.EXPIRE_MS);

/// An OSC 9;4 report as the core hands it over (`terminal.osc.Command
/// .ProgressReport`), mirrored by tag name so this module needs nothing from
/// the core. An unknown state reads as `remove`: never busy by accident.
pub fn report(state_name: []const u8, progress: ?u8) Report {
    const s = std.meta.stringToEnum(State, state_name) orelse .remove;
    return .{ .state = s, .progress = progress };
}

/// Working (Mac `PaneView.isWorking`): the activity state says busy, or a
/// live progress report says anything but `remove`. A question (needs input)
/// is not work.
pub fn isWorking(activity_busy: bool, live_report: ?Report) bool {
    if (activity_busy) return true;
    const r = live_report orelse return false;
    return busy_light.shapeFor(r) != null;
}

/// A window's busy rolled up (Mac `PaneSidebarWindowActivity.isBusy`): any
/// of its panes working, stashed ones included.
pub fn windowBusy(panes_working: []const bool) bool {
    for (panes_working) |w| if (w) return true;
    return false;
}

/// What a sidebar row is, as far as the sheen cares.
pub const RowKind = enum {
    /// A pane's row or rail tile.
    pane,
    /// A window's header row in the expanded list.
    window_head,
    /// A window's rail tile in the all-windows rail.
    window_tile,
    /// A project or Ungrouped header, the rail's +, the tray's head.
    other,
};

/// Whether a row sheens. `busy` is the pane's own working state for a pane
/// row, its window's roll-up for a window's header or tile. A window header
/// sheens only while folded (win32 `headShowsBusy`); a project never does.
pub fn rowShowsBusy(kind: RowKind, folded: bool, busy: bool) bool {
    return switch (kind) {
        .pane, .window_tile => busy,
        .window_head => folded and busy,
        .other => false,
    };
}

test "pane busy: the activity state alone makes a pane busy" {
    try testing.expect(isWorking(true, null));
    try testing.expect(isWorking(true, .{ .state = .remove }));
    try testing.expect(!isWorking(false, null));
}

test "pane busy: every live OSC 9;4 report but remove is work" {
    try testing.expect(isWorking(false, report("indeterminate", null)));
    try testing.expect(isWorking(false, report("set", 40)));
    try testing.expect(isWorking(false, report("error", null)));
    try testing.expect(isWorking(false, report("pause", null)));
    try testing.expect(!isWorking(false, report("remove", null)));
    // An unknown state never reads as busy.
    try testing.expect(!isWorking(false, report("bogus", null)));
}

test "pane busy: a report lapses after Mac's 15 s" {
    try testing.expectEqual(@as(u32, 15_000), EXPIRE_MS);
}

test "pane busy: a window is busy while any of its panes is" {
    try testing.expect(!windowBusy(&.{}));
    try testing.expect(!windowBusy(&.{ false, false }));
    try testing.expect(windowBusy(&.{ false, true, false }));
}

test "pane busy: a window header sheens only while folded, its tile always" {
    try testing.expect(rowShowsBusy(.pane, false, true));
    try testing.expect(!rowShowsBusy(.pane, false, false));
    try testing.expect(rowShowsBusy(.window_tile, false, true));
    try testing.expect(rowShowsBusy(.window_head, true, true));
    try testing.expect(!rowShowsBusy(.window_head, false, true));
    try testing.expect(!rowShowsBusy(.window_head, true, false));
    try testing.expect(!rowShowsBusy(.other, true, true));
}
