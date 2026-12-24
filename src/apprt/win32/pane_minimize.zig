//! Minimize a pane into a blade from its header (T4281, Mac
//! `PaneHeaderCommands.minimizing` / `minimizePane`, e7db2f5264).
//!
//! A double-click on a pane header - or the ... menu's "Minimize to Blade" -
//! turns the pane into a blade WHERE IT STANDS (T4577, Mac 9bc4487641): at
//! its row's edge from an end of the run on show, between its neighbours from
//! anywhere else (`Restack.minimize`). Any pane on show with another on show
//! beside it can; the last one on show cannot, and there the gesture only
//! focuses and the menu row is disabled.
//!
//! Pure: the caller hands in the rows of the active tab's grid (its dividers'
//! and stack grips' rows) and applies the answer to `PaneStackState`.

const std = @import("std");
const layout = @import("pane_stack_layout.zig");
const PaneStackState = @import("pane_stack_state.zig").PaneStackState;

const Id = layout.Id;
const Row = layout.Row;
const Restack = layout.Restack;
const Pin = layout.Pin;

pub const Minimizing = struct {
    row: Row,
    change: Restack,
};

/// The row `pane` would minimize in, and how: the innermost row (fewest
/// panes) in which the pane is an item of its own, with the pane on show and
/// something else on show beside it. Null when the pane cannot become a
/// blade.
pub fn minimizing(rows: []const Row, pane: Id) ?Minimizing {
    var pick: Pick = .{};
    for (rows) |row| pick.consider(row, pane);
    return pick.decide(pane);
}

/// `minimizing` over a laid-out grid: the rows of its dividers and of its
/// stack grips (Mac `layout.dividers.map(\.row) + layout.stackHandles...`).
pub fn minimizingInGrid(dividers: []const layout.Divider, handles: []const layout.StackHandle, pane: Id) ?Minimizing {
    var pick: Pick = .{};
    for (dividers) |d| pick.consider(d.row, pane);
    for (handles) |h| pick.consider(h.row, pane);
    return pick.decide(pane);
}

/// The innermost candidate row seen so far.
const Pick = struct {
    best: ?Row = null,
    best_n: usize = std.math.maxInt(usize),

    fn consider(self: *Pick, row: Row, pane: Id) void {
        if (soleItemIndex(row, pane) == null) return;
        const n = paneCount(row);
        if (n < self.best_n) {
            self.best = row;
            self.best_n = n;
        }
    }

    fn decide(self: Pick, pane: Id) ?Minimizing {
        return decideRow(self.best orelse return null, pane);
    }
};

fn decideRow(row: Row, pane: Id) ?Minimizing {
    const index = soleItemIndex(row, pane).?;
    const on = Pin.init(row.run.lo, row.run.count(), row.tucked);
    if (!on.shows(index) or on.shownCount() <= 1) return null;
    return .{ .row = row, .change = .{ .minimize = index } };
}

/// Where the caret goes once `pane` has folded away in `m.row`: the nearest
/// item still on show (the earlier on a tie), and within it - a nested
/// column, say - a pane on show there, the one focused last first. Mac
/// `keepFocusOnShow`.
pub fn focusAfter(state: *const PaneStackState, m: Minimizing, pane: Id) ?Id {
    const index = soleItemIndex(m.row, pane) orelse return null;
    const after = Pin.restacking(m.row.run, m.row.tucked, m.row.items.len, m.change) orelse return null;
    const target = after.nearestShown(index);
    if (target == index or target >= m.row.items.len) return null;
    var best: ?Id = null;
    var best_rank: u32 = std.math.maxInt(u32);
    var best_shown = false;
    for (m.row.items[target]) |id| {
        const r = state.rank(id) orelse std.math.maxInt(u32);
        const shown = state.stackMinimizing(id) == null;
        if (best == null or (shown and !best_shown) or (shown == best_shown and r < best_rank)) {
            best = id;
            best_rank = r;
            best_shown = shown;
        }
    }
    return best;
}

/// The index of the item that is `pane` alone, if the row has one.
fn soleItemIndex(row: Row, pane: Id) ?usize {
    for (row.items, 0..) |item, i| {
        if (item.len == 1 and item[0] == pane) return i;
    }
    return null;
}

fn paneCount(row: Row) usize {
    var n: usize = 0;
    for (row.items) |item| n += item.len;
    return n;
}

// -- tests ----------------------------------------------------------------

const testing = std.testing;

test "a pane at either end of a three-pane run becomes a blade at the row's edge" {
    const items = [_][]const Id{ &.{1}, &.{2}, &.{3} };
    const rows = [_]Row{.{ .items = &items, .run = .{ .lo = 0, .hi = 2 } }};
    const first = minimizing(&rows, 1).?;
    try testing.expectEqual(@as(usize, 0), first.change.minimize);
    try testing.expect(Pin.eql(Pin.restacking(rows[0].run, .initEmpty(), 3, first.change), Pin.init(1, 2, .initEmpty())));
    const last = minimizing(&rows, 3).?;
    try testing.expectEqual(@as(usize, 2), last.change.minimize);
    try testing.expect(Pin.eql(Pin.restacking(rows[0].run, .initEmpty(), 3, last.change), Pin.init(0, 2, .initEmpty())));
}

test "a pane in the middle of its run becomes a blade between its neighbours" {
    // T4577, Mac 9bc4487641: it used to be refused - a run was contiguous.
    const items = [_][]const Id{ &.{1}, &.{2}, &.{3} };
    const rows = [_]Row{.{ .items = &items, .run = .{ .lo = 0, .hi = 2 } }};
    const m = minimizing(&rows, 2).?;
    try testing.expectEqual(@as(usize, 1), m.change.minimize);
    var t: @import("pane_stack_pin.zig").Set = .initEmpty();
    t.set(1);
    try testing.expect(Pin.eql(Pin.restacking(rows[0].run, .initEmpty(), 3, m.change), Pin.init(0, 3, t)));
}

test "a pane on show between mid-row blades can minimize; one of the blades cannot" {
    // a |b| c d: c minimizes into a second blade beside b.
    const items = [_][]const Id{ &.{1}, &.{2}, &.{3}, &.{4} };
    var t: @import("pane_stack_pin.zig").Set = .initEmpty();
    t.set(1);
    const rows = [_]Row{.{ .items = &items, .run = .{ .lo = 0, .hi = 3 }, .tucked = t }};
    try testing.expectEqual(@as(usize, 2), minimizing(&rows, 3).?.change.minimize);
    try testing.expect(minimizing(&rows, 2) == null);
}

test "the last pane on show cannot minimize, nor a pane already a strip" {
    const items = [_][]const Id{ &.{1}, &.{2}, &.{3} };
    // Run is pane 3 alone: 1 and 2 are strips already.
    const rows = [_]Row{.{ .items = &items, .run = .{ .lo = 2, .hi = 2 } }};
    try testing.expect(minimizing(&rows, 3) == null);
    try testing.expect(minimizing(&rows, 1) == null);
}

test "the edge of a partly collapsed run is the run's edge, not the row's" {
    const items = [_][]const Id{ &.{1}, &.{2}, &.{3}, &.{4} };
    const rows = [_]Row{.{ .items = &items, .run = .{ .lo = 1, .hi = 2 } }};
    try testing.expectEqual(@as(usize, 1), minimizing(&rows, 2).?.change.minimize);
    try testing.expectEqual(@as(usize, 2), minimizing(&rows, 3).?.change.minimize);
}

test "the innermost row the pane is an item of decides" {
    // Outer row: pane 1 beside a column of 2 and 3. Inner column: 2 over 3.
    const outer_items = [_][]const Id{ &.{1}, &.{ 2, 3 } };
    const inner_items = [_][]const Id{ &.{2}, &.{3} };
    const rows = [_]Row{
        .{ .items = &outer_items, .run = .{ .lo = 0, .hi = 1 } },
        .{ .items = &inner_items, .run = .{ .lo = 0, .hi = 1 } },
    };
    // Pane 3 is an item only of the column: it folds there, at its end.
    const m = minimizing(&rows, 3).?;
    try testing.expectEqual(@as(usize, 2), m.row.items.len);
    try testing.expectEqual(@as(Id, 2), m.row.items[0][0]);
    try testing.expectEqual(@as(usize, 1), m.change.minimize);
    // Pane 1 is an item only of the outer row.
    try testing.expectEqual(@as(usize, 0), minimizing(&rows, 1).?.change.minimize);
}

test "a pane in no row (a window's only pane) cannot minimize" {
    try testing.expect(minimizing(&.{}, 7) == null);
}

test "the caret moves to the neighbour still on show, away from the fold" {
    var state = PaneStackState.init(testing.allocator);
    defer state.deinit();
    const items = [_][]const Id{ &.{1}, &.{2}, &.{3} };
    const rows = [_]Row{.{ .items = &items, .run = .{ .lo = 0, .hi = 2 } }};
    try testing.expectEqual(@as(?Id, 2), focusAfter(&state, minimizing(&rows, 1).?, 1));
    try testing.expectEqual(@as(?Id, 2), focusAfter(&state, minimizing(&rows, 3).?, 3));
    // From the middle, the nearest still on show - the earlier on a tie.
    try testing.expectEqual(@as(?Id, 1), focusAfter(&state, minimizing(&rows, 2).?, 2));
}

test "within a neighbouring column the caret goes to the pane focused last" {
    var state = PaneStackState.init(testing.allocator);
    defer state.deinit();
    state.noteFocus(2);
    state.noteFocus(3);
    const items = [_][]const Id{ &.{1}, &.{ 2, 3 } };
    const rows = [_]Row{.{ .items = &items, .run = .{ .lo = 0, .hi = 1 } }};
    try testing.expectEqual(@as(?Id, 3), focusAfter(&state, minimizing(&rows, 1).?, 1));
}
