//! The window's side of sweeping panes that gave way to the row's edge
//! (T4571, Mac 9bc4487641 `BaseTerminalController.sweepRow`). The stack state
//! decides it while the window lays out (`pane_stack_sweep.Queue`); the tree
//! change is made here, from the message loop, never from inside a layout
//! (Mac dispatches it to the main queue for the same reason). It is not an
//! undo step of its own - it is part of what made room - and a row that has
//! changed since is left alone.

const Window = @import("Window.zig");

const std = @import("std");
const w32 = @import("win32.zig");
const pane_stack_grid = @import("pane_stack_grid.zig");
const pane_stack_sweep = @import("pane_stack_sweep.zig");

const log = Window.log;

/// Posted when the stack state has a sweep queued: the window applies it from
/// its message loop (`apply`).
pub const WM_APP_STACK_SWEEP: u32 = w32.WM_APP + 63;

/// After a layout: ask the message loop to sweep, when there is one to do.
pub fn postIfPending(self: *Window) void {
    if (!self.stackState().sweeps.pending()) return;
    const hwnd = self.hwnd orelse return;
    _ = w32.PostMessageW(hwnd, WM_APP_STACK_SWEEP, 0, 0);
}

/// `WM_APP_STACK_SWEEP`: put each queued row in its new order, in whichever
/// tab holds it, then lay out again. The tree change comes back through the
/// rows (`noteStackRows`), which carries each collapse by its panes.
pub fn apply(self: *Window) void {
    if (!sweepQueued(self)) return;
    log.info("stacked row swept: panes that gave way moved to the row's edge", .{});
    self.noteStackRows();
    self.layoutSplits();
    self.syncPaneSidebar();
    if (self.hwnd) |top| _ = w32.InvalidateRect(top, null, 0);
}

/// A parked workspace is about to be shown (T4626): do its sweeps now, before
/// its first layout. Parked it has no window to post to, so a sweep queued
/// there waited for that layout, and the workspace came up in the old order
/// and jumped to the new one a few frames into the cross-fade. Call it with
/// the window's hwnd and sidebar column in place, never from inside a layout.
pub fn settleBeforeShow(self: *Window) void {
    // Reading the grid notes the focused pane and the rows, which is what
    // queues a sweep the layout would otherwise find for itself.
    if (self.stackGrid()) |grid| {
        var g = grid;
        g.deinit();
    }
    if (!sweepQueued(self)) return;
    log.info("stacked row settled before show: panes that gave way are at the row's edge", .{});
    self.noteStackRows();
}

/// Put every queued row in its new order. True when a tree changed.
fn sweepQueued(self: *Window) bool {
    const gpa = self.app.core_app.alloc;
    const taken = self.stackState().sweeps.take(gpa) catch return false;
    defer {
        for (taken) |*s| s.deinit(gpa);
        gpa.free(taken);
    }
    var any = false;
    for (taken) |sweep| {
        for (0..self.tab_count) |tab| {
            if (sweepTab(self, tab, sweep)) {
                any = true;
                break;
            }
        }
    }
    return any;
}

fn sweepTab(self: *Window, tab: usize, sweep: pane_stack_sweep.Sweep) bool {
    const gpa = self.app.core_app.alloc;
    const tree = &self.tab_trees[tab];
    var built = pane_stack_grid.buildWith(gpa, tree.*, pane_stack_grid.viewId, .visible) catch return false;
    defer built.deinit(gpa);
    pane_stack_grid.applyShadow(&built, tree.*, &self.ratio_shadow);
    const root = built.root orelse return false;
    const items: []const []const pane_stack_grid.Id = @ptrCast(sweep.items);
    for ([_]@import("pane_stack_layout.zig").Direction{ .horizontal, .vertical }) |d| {
        var r = (pane_stack_sweep.reorderingRow(gpa, built.nodes, root, d, items, sweep.order, tree.nodes) catch return false) orelse continue;
        defer r.deinit(gpa);
        const Handle = @TypeOf(tree.*).Node.Handle;
        const spine = gpa.alloc(Handle, r.spine.len) catch return false;
        defer gpa.free(spine);
        const children = gpa.alloc(Handle, r.children.len) catch return false;
        defer gpa.free(children);
        const ratios = gpa.alloc(f16, r.ratios.len) catch return false;
        defer gpa.free(ratios);
        for (r.spine, spine) |x, *h| h.* = @enumFromInt(x);
        for (r.children, children) |x, *h| h.* = @enumFromInt(x);
        for (r.ratios, ratios) |x, *v| v.* = @floatCast(x);
        const swept = tree.rechainRow(gpa, spine, children, ratios) catch return false;
        // Swap-then-release (T1356): never observable holding a freed tree.
        var old = tree.*;
        tree.* = swept;
        old.deinit();
        return true;
    }
    return false;
}
