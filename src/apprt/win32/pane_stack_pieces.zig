//! The pieces of a stacked row (T4576, Mac 9bc4487641 `PaneLayout.extent`,
//! `PaneLayout.pieces`, and the placement inside `layoutStack`).
//!
//! A stacked row is a line of PIECES: each item on show is one piece (a
//! card), and each run of strips is one piece (blades laid side by side, no
//! gap between two of them). A gutter separates every two pieces - that is
//! where the grips live. Strips sit at the row's edges and, in a row the user
//! collapsed, between cards on show where the user left them (`Pin.tucked`).
//!
//! A blade leans toward the card after it - at the leading edge, or in the
//! middle of the row - and only a blade past the run's last card leans back
//! toward it (`leads`). Pure, so its tests run in every app-runtime lane.

const std = @import("std");
const layout = @import("pane_stack_layout.zig");

const testing = std.testing;
const Allocator = std.mem.Allocator;
const Metrics = layout.Metrics;
const Range = layout.Range;
const StackHandle = layout.StackHandle;

/// How many pieces a row of these items is in: each item on show one, each
/// run of strips one.
pub fn pieces(on: []const bool) usize {
    var count: usize = 0;
    for (on, 0..) |o, i| {
        if (o or i == 0 or on[i - 1]) count += 1;
    }
    return count;
}

/// The extent of a row whose items are on show (`on`) at `card`, the rest
/// strips `peek` wide, with no gap between two strips and a gutter between
/// every two of its pieces.
pub fn extent(on: []const bool, card: f64, gap: f64, peek: f64) f64 {
    var cards: usize = 0;
    for (on) |o| {
        if (o) cards += 1;
    }
    const p = pieces(on);
    const gutters: f64 = @floatFromInt(if (p > 0) p - 1 else 0);
    return @as(f64, @floatFromInt(cards)) * card + Metrics.blades(on.len - cards, peek) + gap * gutters;
}

/// Where each item of a stacked row starts, and which run slot sizes it.
pub const Placement = struct {
    offsets: []f64,
    slot_of: []usize,
};

/// Each item's offset along the row, piece by piece - a gutter between every
/// two pieces, none between two blades - and the slot that sizes it: a card
/// its own, a blade the slot of the card it leans toward (the card after it,
/// or, past the run, the last). `slots` holds one size per item on show.
/// Allocated in `a` (the layout's arena).
pub fn place(a: Allocator, on: []const bool, slots: []const f64, gap: f64, blade: f64) Allocator.Error!Placement {
    const n = on.len;
    const offsets = try a.alloc(f64, n);
    const slot_of = try a.alloc(usize, n);
    var x: f64 = 0;
    var slot: usize = 0;
    for (0..n) |i| {
        if (i > 0 and (on[i] or on[i - 1])) x += gap;
        offsets[i] = x;
        if (on[i]) {
            slot_of[i] = slot;
            x += slots[slot];
            slot += 1;
        } else {
            slot_of[i] = @min(slot, slots.len -| 1);
            x += blade;
        }
    }
    return .{ .offsets = offsets, .slot_of = slot_of };
}

/// Whether item `i` leans toward the card after it: every blade but one past
/// the run's last card (`run_hi`), which leans back toward the run.
pub fn leads(i: usize, run_hi: usize) bool {
    return i < run_hi;
}

/// Paint order within the stack: the cards on show on top; blades lower the
/// farther they are from the card they lean toward.
pub fn elevation(on: []const bool, i: usize) i64 {
    const ni: i64 = @intCast(on.len);
    const ii: i64 = @intCast(i);
    if (on[i]) return 2 * ni + ii;
    var hi: usize = 0;
    for (on, 0..) |o, j| {
        if (o) hi = j;
    }
    return if (leads(i, hi)) ii else 2 * ni - 1 - ii;
}

/// Whether blade `i` has another blade between it and the card it leans
/// toward, and so reaches under that one by `Metrics.blade_tuck`.
pub fn reachesUnder(on: []const bool, i: usize, leading: bool) bool {
    return if (leading) i + 1 < on.len and !on[i + 1] else i > 0 and !on[i - 1];
}

/// The grip in the gutter before item `i` (one exists where a card is on
/// either side of it): between two cards, where the run meets its edge
/// strips, or beside a run of blades in the middle of the row. Null where
/// there is no gutter (two blades side by side).
pub fn handleKind(on: []const bool, slot_of: []const usize, run: Range, i: usize) ?StackHandle.Kind {
    if (i == 0 or i >= on.len or !(on[i] or on[i - 1])) return null;
    if (on[i] and on[i - 1]) return .{ .between = slot_of[i - 1] };
    if (i == run.lo) return .{ .expand = .leading };
    if (i - 1 == run.hi) return .{ .expand = .trailing };
    return .{ .beside = i };
}

// ---------------------------------------------------------------------------

test "pane_stack_pieces: a row's pieces are its cards and its runs of strips" {
    try testing.expectEqual(@as(usize, 4), pieces(&.{ true, true, true, true }));
    // a |b|c| d: a, the blades, d.
    try testing.expectEqual(@as(usize, 3), pieces(&.{ true, false, false, true }));
    // |a|b| c d |e|
    try testing.expectEqual(@as(usize, 4), pieces(&.{ false, false, true, true, false }));
    try testing.expectEqual(@as(usize, 1), pieces(&.{ false, false }));
    try testing.expectEqual(@as(usize, 0), pieces(&.{}));
}

test "pane_stack_pieces: the extent puts a gutter between every two pieces and none between two blades" {
    // a |b|c| d at 769pt cards: 2 cards, 2 blades, 2 gutters.
    try testing.expectEqual(@as(f64, 2 * 769 + 72 + 20), extent(&.{ true, false, false, true }, 769, 10, 36));
    // An edge group: 1 gutter.
    try testing.expectEqual(@as(f64, 300 + 108 + 10), extent(&.{ false, false, false, true }, 300, 10, 36));
    // Side by side: n-1 gutters.
    try testing.expectEqual(@as(f64, 3 * 300 + 20), extent(&.{ true, true, true }, 300, 10, 36));
}

test "pane_stack_pieces: blades between cards lie in the gutter run between them and take the next card's slot" {
    const on = [_]bool{ true, false, false, true };
    const p = try place(testing.allocator, &on, &.{ 769, 769 }, 10, 36);
    defer testing.allocator.free(p.offsets);
    defer testing.allocator.free(p.slot_of);
    try testing.expectEqualSlices(f64, &.{ 0, 779, 815, 861 }, p.offsets);
    try testing.expectEqualSlices(usize, &.{ 0, 1, 1, 1 }, p.slot_of);
    // Past the run, a blade takes the last slot.
    const edge = [_]bool{ true, true, false };
    const q = try place(testing.allocator, &edge, &.{ 400, 500 }, 10, 36);
    defer testing.allocator.free(q.offsets);
    defer testing.allocator.free(q.slot_of);
    try testing.expectEqualSlices(f64, &.{ 0, 410, 920 }, q.offsets);
    try testing.expectEqualSlices(usize, &.{ 0, 1, 1 }, q.slot_of);
}

test "pane_stack_pieces: a mid-row group leans toward the card after it; past the run, back toward it" {
    const on = [_]bool{ true, false, false, true, false, false };
    try testing.expect(leads(1, 3) and leads(2, 3));
    try testing.expect(!leads(4, 3) and !leads(5, 3));
    // c over b, d over both; past the run, e over f.
    try testing.expect(elevation(&on, 1) < elevation(&on, 2));
    try testing.expect(elevation(&on, 2) < elevation(&on, 3));
    try testing.expect(elevation(&on, 5) < elevation(&on, 4));
    try testing.expect(elevation(&on, 4) < elevation(&on, 0));
    // b reaches under c; c, beside d, under nothing; f under e.
    try testing.expect(reachesUnder(&on, 1, true));
    try testing.expect(!reachesUnder(&on, 2, true));
    try testing.expect(!reachesUnder(&on, 4, false));
    try testing.expect(reachesUnder(&on, 5, false));
}

test "pane_stack_pieces: a grip sits in every gutter, beside mid-row blades too" {
    const on = [_]bool{ false, true, false, false, true, true, false };
    const slot_of = [_]usize{ 0, 0, 1, 1, 1, 2, 2 };
    const run: Range = .{ .lo = 1, .hi = 5 };
    try testing.expectEqual(StackHandle.Kind{ .expand = .leading }, handleKind(&on, &slot_of, run, 1).?);
    try testing.expectEqual(StackHandle.Kind{ .beside = 2 }, handleKind(&on, &slot_of, run, 2).?);
    try testing.expect(handleKind(&on, &slot_of, run, 3) == null);
    try testing.expectEqual(StackHandle.Kind{ .beside = 4 }, handleKind(&on, &slot_of, run, 4).?);
    try testing.expectEqual(StackHandle.Kind{ .between = 1 }, handleKind(&on, &slot_of, run, 5).?);
    try testing.expectEqual(StackHandle.Kind{ .expand = .trailing }, handleKind(&on, &slot_of, run, 6).?);
}

// Through the layout: Mac PaneLayoutTests' mid-row blade cases, with its
// numbers (a 10 DIP gap, 36 DIP peeks, 300x200 panes).

const four_row = [_]layout.Node{
    .{ .leaf = 1 },                                                                    .{ .leaf = 2 },
    .{ .leaf = 3 },                                                                    .{ .leaf = 4 },
    .{ .split = .{ .direction = .horizontal, .ratio = 0.5, .left = 2, .right = 3 } },  .{ .split = .{ .direction = .horizontal, .ratio = 1.0 / 3.0, .left = 1, .right = 4 } },
    .{ .split = .{ .direction = .horizontal, .ratio = 0.25, .left = 0, .right = 5 } },
};

/// a |b|c| d pinned, focus on `focus` (null: none).
const BladesBetween = struct {
    focus: ?layout.Id = null,
    fn rank(ctx: ?*const anyopaque, id: layout.Id) ?u32 {
        const self: *const BladesBetween = @ptrCast(@alignCast(ctx.?));
        return if (self.focus == id) 0 else null;
    }
    fn pin(_: ?*const anyopaque, key: []const layout.Id) ?layout.Pin {
        if (key.len != 4) return null;
        var t: @import("pane_stack_pin.zig").Set = .initEmpty();
        t.set(1);
        t.set(2);
        return layout.Pin.init(0, 4, t);
    }
    fn compute(self: *const BladesBetween, width: f64) !layout.Result {
        const m: Metrics = .{ .gap = 10, .peek = 36, .minimum_width = 300, .minimum_height = 200 };
        return layout.compute(testing.allocator, &four_row, 6, .{ .w = width, .h = 600 }, m, .{ .ctx = self, .rank = rank, .pin = pin });
    }
};

test "pane_stack_pieces: blades the user left between panes on show sit between them" {
    const p: BladesBetween = .{};
    var r = try p.compute(1630);
    defer r.deinit();
    const card: f64 = (1630 - 2 * 36 - 2 * 10) / 2;
    const a = r.leaf(1).?;
    const b = r.leaf(2).?;
    const c = r.leaf(3).?;
    const d = r.leaf(4).?;
    try testing.expectEqual(@as(f64, 0), a.frame.x);
    try testing.expectEqual(card, a.frame.w);
    try testing.expectEqual(card + 10, b.frame.x); // a gutter, then the blades
    try testing.expectEqual(card + 10 + 36, c.frame.x); // no gap between two blades
    try testing.expectEqual(card + 10 + 72 + 10, d.frame.x); // a gutter, then d
    try testing.expectEqual(card, d.frame.w);
    try testing.expect(b.is_tucked and c.is_tucked and b.is_sliver and c.is_sliver);
    try testing.expect(!a.is_tucked and !d.is_tucked);
    // A mid-row group leans toward the card after it.
    try testing.expectEqual(@as(?bool, true), b.strip_leads);
    try testing.expectEqual(@as(?bool, true), c.strip_leads);
    try testing.expectEqual(36 + Metrics.blade_tuck, b.tab.?.w); // b reaches under c
    try testing.expectEqual(@as(f64, 36), c.tab.?.w); // c, beside d, under nothing
    // c over b, d over both.
    try testing.expect(std.mem.order(i64, b.elevation, c.elevation) == .lt);
    try testing.expect(std.mem.order(i64, c.elevation, d.elevation) == .lt);
    const stack = r.stacks.items[0];
    try testing.expectEqual(Range{ .lo = 0, .hi = 3 }, stack.run);
    try testing.expect(stack.tucked.isSet(1) and stack.tucked.isSet(2) and stack.tucked.count() == 2);
    // A grip in the gutter either side of the blades.
    try testing.expectEqual(@as(usize, 2), r.stack_handles.items.len);
    try testing.expectEqual(StackHandle.Kind{ .beside = 1 }, r.stack_handles.items[0].kind);
    try testing.expectEqual(StackHandle.Kind{ .beside = 3 }, r.stack_handles.items[1].kind);
    try testing.expectEqualSlices(f64, &.{ card, card }, r.stack_handles.items[0].row.sizes);
    try testing.expectEqual(card + 5, r.stack_handles.items[0].position);
}

test "pane_stack_pieces: a window too small for panes either side of blades shows the focused ones" {
    // Room for one card: the focused one, the rest strips at the edges
    // (minimized for want of room: edge-only).
    const p: BladesBetween = .{ .focus = 4 };
    var narrow = try p.compute(600);
    defer narrow.deinit();
    try testing.expectEqual(Range{ .lo = 3, .hi = 3 }, narrow.stacks.items[0].run);
    try testing.expectEqual(@as(usize, 0), narrow.stacks.items[0].tucked.count());
    try testing.expect(narrow.leaf(4).?.frame.x == 3 * 36 + 10);
    // Room again: both, the blades between.
    var wide = try p.compute(1630);
    defer wide.deinit();
    try testing.expectEqual(Range{ .lo = 0, .hi = 3 }, wide.stacks.items[0].run);
    try testing.expectEqual(@as(usize, 2), wide.stacks.items[0].tucked.count());
}
