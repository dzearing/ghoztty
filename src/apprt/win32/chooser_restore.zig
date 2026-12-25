//! T3390: the machine chooser's contextual Restore - Mac's primary action
//! that reads "Restore" instead of "New Window" when the highlighted machine
//! has relay windows the record says were left open and are not open now
//! (`MachineChooserView.swift` `restorableCount(for:)`, `primaryButtonTitle`,
//! `activate`; `AppDelegate` `.restoreRemote`).
//!
//! The record is `App.relay_manifest` (T3352). Return and a row double-click
//! follow the label the button is showing, exactly as on the Mac: a machine
//! with restorable windows restores them through the same worker the launch
//! restore uses (`RelayWindowRestore.startScoped`), and every other row opens
//! a new window as before. The local row never has any.

const std = @import("std");

const App = @import("App.zig");
const RelayWindowRestore = @import("RelayWindowRestore.zig");
const relay_manifest = @import("relay_manifest.zig");
const w32 = @import("win32.zig");

const log = std.log.scoped(.win32);

/// Mac's label for a machine with nothing to restore.
pub const new_window_label = "New Window";

/// Longest label `label` can produce: "Restore (" + a usize + ")".
pub const max_label = "Restore ()".len + 20;

/// The primary button's caption for a machine with `count` restorable windows:
/// "New Window", "Restore", or "Restore (N)" (Mac `primaryButtonTitle`).
pub fn label(buf: *[max_label]u8, n: usize) []const u8 {
    return switch (n) {
        0 => new_window_label,
        1 => "Restore",
        else => std.fmt.bufPrint(buf, "Restore ({d})", .{n}) catch "Restore",
    };
}

/// How many windows the chooser's Restore would bring back for `device` on
/// `relay_base`. Zero for the local row (pass a null device).
pub fn count(app: *App, relay_base: []const u8, device: ?[]const u8) usize {
    const d = device orelse return 0;
    if (relay_base.len == 0 or d.len == 0) return 0;
    return RelayWindowRestore.restorableCount(app, .{ .relay_base = relay_base, .device = d });
}

/// Re-caption the primary button for the current selection. Called whenever
/// the detail pane follows the selection, so the label is never stale against
/// the machine it acts on.
pub fn sync(app: *App, btn: w32.HWND, relay_base: []const u8, device: ?[]const u8) void {
    var buf: [max_label]u8 = undefined;
    const text = label(&buf, count(app, relay_base, device));
    var wide: [max_label + 1]u16 = undefined;
    const len = std.unicode.utf8ToUtf16Le(wide[0..max_label], text) catch return;
    wide[len] = 0;
    _ = w32.SetWindowTextW(btn, @ptrCast(&wide));
}

/// The primary action for a relay machine: when it has restorable windows,
/// restore only those and return true (the caller dismisses the chooser).
/// False means there is nothing to restore - or the restore could not start -
/// and the caller opens a new window instead.
pub fn restore(app: *App, relay_base: []const u8, device: []const u8) bool {
    if (count(app, relay_base, device) == 0) return false;
    const started = RelayWindowRestore.startScoped(app, .{ .relay_base = relay_base, .device = device });
    if (!started) log.warn("machine chooser: restore did not start device={s}", .{device});
    return started;
}

const testing = std.testing;

test "chooser restore label: New Window, Restore, Restore (N)" {
    var buf: [max_label]u8 = undefined;
    try testing.expectEqualStrings("New Window", label(&buf, 0));
    try testing.expectEqualStrings("Restore", label(&buf, 1));
    try testing.expectEqualStrings("Restore (2)", label(&buf, 2));
    try testing.expectEqualStrings("Restore (37)", label(&buf, 37));
    const huge = label(&buf, std.math.maxInt(usize));
    try testing.expect(std.mem.startsWith(u8, huge, "Restore ("));
}
