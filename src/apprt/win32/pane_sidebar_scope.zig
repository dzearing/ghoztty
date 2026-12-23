//! The sidebar's "show panes from all windows" scope in single-window mode
//! (T4554, user report 2026-12-22: the button "doesn't even make sense in
//! single window mode").
//!
//! With every pane in one window there is no other window to list, so:
//!
//! - **The scope button is not offered** (`dropScope`): the header keeps
//!   the toggle, the caption and the new-window +, and the + takes the
//!   button's slot at the header's trailing edge. A dropped button has no
//!   width, so it is neither painted (`paintScope` skips an empty rect),
//!   nor hit (`buttonHit` keeps an empty rect empty), nor given a tooltip.
//! - **The list is every workspace's** (`shownScope`): in this mode the
//!   all-windows list IS the workspace switcher (T3205) - the one window's
//!   workspaces, each a window to the list - so it is always the one drawn.
//!   Narrowing it to "only this window" would hide the other workspaces and
//!   leave no way back. A remembered "this window only" choice is kept for
//!   separate-window mode, where it means something.
//!
//! The Mac still shows the button in its single-window mode, where its
//! workspaces count as windows; that half is T4562 (`seat: mac`).
//!
//! No OS imports, so this unit-tests in every app-runtime lane.

const std = @import("std");
const pane_sidebar = @import("pane_sidebar.zig");

/// The scope a sidebar draws: the shared choice, except in single-window
/// mode, where it is always every workspace's.
pub fn shownScope(all_windows: bool, single: bool) bool {
    return all_windows or single;
}

/// Take the scope button out of an expanded header: the + moves into its
/// slot, and the button is left with no width. Every other mode is untouched
/// (the rail's header has neither button).
pub fn dropScope(l: *pane_sidebar.Layout) void {
    if (l.mode != .expanded or l.scope.width() <= 0) return;
    l.add = l.scope;
    l.scope = .{ .left = l.scope.right, .top = l.scope.top, .right = l.scope.right, .bottom = l.scope.top };
}

const testing = std.testing;

fn tm(s: f32) pane_sidebar.TextMetrics {
    return .{ .title_h = pane_sidebar.px(17, s), .caption_h = pane_sidebar.px(15, s) };
}

test "pane_sidebar_scope: single-window mode always draws every workspace's list" {
    try testing.expect(shownScope(true, true));
    try testing.expect(shownScope(false, true));
    try testing.expect(shownScope(true, false));
    try testing.expect(!shownScope(false, false));
}

test "pane_sidebar_scope: the + takes the scope button's slot, and the button is gone" {
    for ([_]f32{ 1.0, 1.25, 1.5, 2.0 }) |s| {
        const sb = pane_sidebar;
        var l = sb.layout(.expanded, sb.px(240, s), sb.px(320, s), &.{}, tm(s), s);
        const was_scope = l.scope;
        const was_add = l.add;
        try testing.expect(was_scope.width() > 0);
        dropScope(&l);
        // The + sits exactly where the scope button sat: the header's edge.
        try testing.expectEqual(was_scope, l.add);
        try testing.expect(l.add.left > was_add.left);
        // Nothing left to paint, hit or tip.
        try testing.expectEqual(@as(i32, 0), l.scope.width());
        try testing.expectEqual(@as(sb.Hit, .add), sb.hitTest(&l, l.add.centerX(), l.add.centerY(), s));
        try testing.expect(std.meta.activeTag(sb.hitTest(&l, was_add.centerX(), was_add.centerY(), s)) != .add);
        for ([_]i32{ was_scope.left, was_scope.centerX(), was_scope.right - 1 }) |x| {
            try testing.expect(std.meta.activeTag(sb.hitTest(&l, x, was_scope.centerY(), s)) != .scope);
        }
        // Idempotent: a second pass moves nothing.
        const once = l;
        dropScope(&l);
        try testing.expectEqual(once.add, l.add);
        try testing.expectEqual(once.scope, l.scope);
    }
}

test "pane_sidebar_scope: the rail and a hidden sidebar are untouched" {
    const s: f32 = 1.0;
    const sb = pane_sidebar;
    for ([_]sb.Mode{ .mini, .hidden }) |m| {
        var l = sb.layout(m, sb.px(240, s), sb.px(320, s), &.{}, tm(s), s);
        const before = l;
        dropScope(&l);
        try testing.expectEqual(before.add, l.add);
        try testing.expectEqual(before.scope, l.scope);
    }
}
