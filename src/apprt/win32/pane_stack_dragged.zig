//! What a gutter of a row dragged makes of the row (Mac `PaneLayout.dragged`,
//! a81db68f9; mid-row blades 9bc4487641, T4577). Its own file since T4577:
//! `pane_stack_layout.zig` sits at its line ceiling, and re-exports
//! `dragged` / `Dragged` from here.
//!
//! Any gutter: a divider, a grip between cards on show, a grip where the run
//! meets its strips, a grip beside a run of blades in the middle of the row.
//! The items before the gutter get the space from the row's start to it, the
//! items after it the rest. Each side shows as many of its items as fit at
//! their minimums - of the ones it had on show when the drag began
//! (`start_sizes`: each item's size then, null for a strip), nearest the
//! gutter first, or, all strips then, the one beside the gutter pulled out -
//! and its strips stay strips WHERE THEY ARE: a blade between the gutter and
//! a pane on show stays a blade between them, riding along as the panes
//! across it resize. A side with no room for even one is all strips, the
//! gutter at their edge, the other side taking the rest; strips on both sides
//! of the gutter then lie together, with no gutter between. The item on show
//! nearest the gutter takes up the slack; the others keep their sizes until
//! the space runs out, and then give way nearest first.
//!
//! So a drag only collapses panes and brings out at most one, and dragging
//! back undoes exactly that: the row is a function of where the gutter is,
//! never of how it got there. Pure, so its tests run in every lane.

const std = @import("std");
const layout = @import("pane_stack_layout.zig");
const pin_mod = @import("pane_stack_pin.zig");
const pieces = @import("pane_stack_pieces.zig");

const testing = std.testing;
const Allocator = std.mem.Allocator;
const Id = layout.Id;
const Metrics = layout.Metrics;
const Range = layout.Range;
const Row = layout.Row;
const Side = layout.Side;
const Pin = pin_mod.Pin;

/// What `dragged` makes of a row.
pub const Dragged = struct {
    /// The hull of the items on show; the rest are strips.
    run: Range,
    /// The items inside `run` that are blades, between items on show.
    tucked: pin_mod.Set = .initEmpty(),
    /// The extent of each item on show, in order. The caller's to free.
    sizes: []f64,

    /// Whether every one of a row of `n` items is on show.
    pub fn showsAll(d: Dragged, n: usize) bool {
        return d.run.lo == 0 and d.run.count() >= n and d.tucked.count() == 0;
    }
};

/// What the gutter before item `boundary` of `row`, dragged to `position`
/// (the gutter's centre, from the row's start), makes of the row. Caller
/// frees the sizes.
pub fn dragged(gpa: Allocator, row: Row, boundary: usize, position: f64, start_sizes: []const ?f64) Allocator.Error!Dragged {
    const n = row.items.len;
    const unchanged: Dragged = .{ .run = row.run, .tucked = row.tucked, .sizes = undefined };
    if (boundary == 0 or boundary >= n) return withSizes(gpa, unchanged, row.sizes);
    const g: G = .{ .row = row, .start_sizes = start_sizes, .boundary = boundary };

    // Each side's extent: up to the gutter - or, a side that is all strips,
    // just its strips, the other side taking the rest.
    var left = position - row.gap / 2;
    var right = row.extent - position - row.gap / 2;
    const sized = try gpa.alloc(?f64, n);
    defer gpa.free(sized);
    if (g.fits(.leading, left) == 0) {
        left = Metrics.blades(g.len(.leading), row.peek);
        right = row.extent - left - row.gap;
        @memset(sized, null);
        g.fill(.trailing, right, sized);
        if (sized[g.at(.trailing, 0)] == null) right += row.gap;
    } else if (g.fits(.trailing, right) == 0) {
        right = Metrics.blades(g.len(.trailing), row.peek);
        left = row.extent - right - row.gap;
        @memset(sized, null);
        g.fill(.leading, left, sized);
        if (sized[g.at(.leading, 0)] == null) left += row.gap;
    }

    @memset(sized, null);
    g.fill(.leading, left, sized);
    g.fill(.trailing, right, sized);
    var on: pin_mod.Set = .initEmpty();
    for (sized, 0..) |s, i| if (s != null and i < pin_mod.max_items) on.set(i);
    const pin = Pin.fromShown(on) orelse return withSizes(gpa, unchanged, row.sizes);
    const sizes = try gpa.alloc(f64, on.count());
    var it = on.iterator(.{});
    var k: usize = 0;
    while (it.next()) |i| : (k += 1) sizes[k] = sized[i] orelse g.minimum(i);
    return .{ .run = pin.hull(), .tucked = pin.tucked, .sizes = sizes };
}

fn withSizes(gpa: Allocator, d: Dragged, sizes: []const f64) Allocator.Error!Dragged {
    var out = d;
    out.sizes = try gpa.dupe(f64, sizes);
    return out;
}

const G = struct {
    row: Row,
    start_sizes: []const ?f64,
    boundary: usize,

    /// An item's floor for this drag: its minimum, or the size the drag
    /// found it at when that is less. The grid snaps sizes to whole pixels,
    /// so a pane at its minimum can be laid out a fraction under it (337 px
    /// against 337.5 at 150%, T2284); measured against the bare minimum it
    /// would not fit where it already is, and a grip pressed and let go
    /// without moving would fold it away.
    fn minimum(g: G, i: usize) f64 {
        const m = if (i < g.row.minimums.len) g.row.minimums[i] else 0;
        return if (g.start(i)) |s| @min(m, s) else m;
    }
    fn start(g: G, i: usize) ?f64 {
        return if (i < g.start_sizes.len) g.start_sizes[i] else null;
    }
    /// How many items lie on `side` of the gutter.
    fn len(g: G, side: Side) usize {
        return if (side == .leading) g.boundary else g.row.items.len - g.boundary;
    }
    /// The row index of the `j`th item on `side`, nearest the gutter first.
    fn at(g: G, side: Side, j: usize) usize {
        return if (side == .leading) g.boundary - 1 - j else g.boundary + j;
    }
    /// How many of `side` may be on show: the ones on show when the drag
    /// began - or, all strips then, the one beside the gutter.
    fn candidates(g: G, side: Side) usize {
        var count: usize = 0;
        for (0..g.len(side)) |j| {
            if (g.start(g.at(side, j)) != null) count += 1;
        }
        return @max(1, count);
    }
    /// The `k`th candidate of `side`, as a distance from the gutter.
    fn candidate(g: G, side: Side, k: usize) usize {
        var seen: usize = 0;
        for (0..g.len(side)) |j| {
            if (g.start(g.at(side, j)) == null) continue;
            if (seen == k) return j;
            seen += 1;
        }
        return 0; // all strips: the one beside the gutter
    }
    /// How many gutters `side` has between its pieces with its first `k`
    /// candidates on show.
    fn gutters(g: G, side: Side, k: usize) f64 {
        var buf: [pin_mod.max_items]bool = undefined;
        const m = @min(g.len(side), buf.len);
        const on = buf[0..m];
        @memset(on, false);
        for (0..k) |c| {
            const j = g.candidate(side, c);
            if (j < m) on[j] = true;
        }
        const p = pieces.pieces(on);
        return @floatFromInt(if (p > 0) p - 1 else 0);
    }
    /// The extent `side` needs with its first `k` candidates on show at
    /// their minimums, the rest strips where they are.
    fn need(g: G, side: Side, k: usize) f64 {
        var total: f64 = 0;
        for (0..k) |c| total += g.minimum(g.at(side, g.candidate(side, c)));
        return total + Metrics.blades(g.len(side) - k, g.row.peek) + g.row.gap * g.gutters(side, k);
    }
    /// How many of `side`'s candidates fit on show in `space`.
    fn fits(g: G, side: Side, space: f64) usize {
        var count: usize = 0;
        while (count < g.candidates(side) and g.need(side, count + 1) <= space) count += 1;
        return count;
    }
    /// One side, in `space`: what is on show, at what size, into `out`.
    fn fill(g: G, side: Side, space: f64, out: []?f64) void {
        const count = g.fits(side, space);
        if (count == 0) return;
        const cards = space - Metrics.blades(g.len(side) - count, g.row.peek) - g.row.gap * g.gutters(side, count);
        var rest: f64 = 0;
        for (1..count) |c| {
            const i = g.at(side, g.candidate(side, c));
            const size = @max(g.start(i) orelse g.minimum(i), g.minimum(i));
            out[i] = size;
            rest += size;
        }
        const first = g.at(side, g.candidate(side, 0));
        var deficit = g.minimum(first) - (cards - rest);
        for (1..count) |c| {
            if (!(deficit > 0)) break;
            const i = g.at(side, g.candidate(side, c));
            const give = @min(deficit, out[i].? - g.minimum(i));
            out[i].? -= give;
            rest -= give;
            deficit -= give;
        }
        out[first] = cards - rest;
    }
};

// ---------------------------------------------------------------------------
// Tests: Mac's PaneLayoutTests numbers (moved from pane_stack_layout.zig).

/// a | b | c side by side in 1220 (three 400 panes, 10 gutters).
const three_items = [_][]const Id{ &.{1}, &.{2}, &.{3} };
const three_across: Row = .{
    .items = &three_items,
    .run = .{ .lo = 0, .hi = 2 },
    .sizes = &.{ 400, 400, 400 },
    .start = 0,
    .extent = 1220,
    .minimums = &.{ 300, 300, 300 },
    .gap = 10,
    .peek = 36,
};
const all_400 = [_]?f64{ 400, 400, 400 };
const four_items = [_][]const Id{ &.{1}, &.{2}, &.{3}, &.{4} };

fn expectDragged(want_lo: usize, want_hi: usize, want: []const f64, got: Dragged) !void {
    defer testing.allocator.free(got.sizes);
    try testing.expectEqual(want_lo, got.run.lo);
    try testing.expectEqual(want_hi, got.run.hi);
    try testing.expectEqual(want.len, got.sizes.len);
    for (want, got.sizes) |w, x| try testing.expectApproxEqAbs(w, x, 1e-9);
}

test "pane_stack_dragged: a gutter dragged resizes the two beside it first" {
    // The gutter between a and b (at 405) to 455: a grows by 50, b gives it
    // up, c keeps its size.
    try expectDragged(0, 2, &.{ 450, 350, 400 }, try dragged(testing.allocator, three_across, 1, 455, &all_400));
}

test "pane_stack_dragged: a gutter dragged on tucks panes away one after another" {
    const gpa = testing.allocator;
    // b gives way first; past its minimum c gives way to its own, then -
    // there being no room for both at their minimums - c tucks away (a strip
    // of 36 and its gutter at the end), then b.
    try expectDragged(0, 2, &.{ 495, 305, 400 }, try dragged(gpa, three_across, 1, 500, &all_400));
    try expectDragged(0, 1, &.{ 695, 1220 - 700 - 5 - 46 }, try dragged(gpa, three_across, 1, 700, &all_400));
    // b still fits, at 415 with c's strip.
    const two = try dragged(gpa, three_across, 1, 800, &all_400);
    defer gpa.free(two.sizes);
    try testing.expectEqual(@as(usize, 1), two.run.hi);
    // At the edge b too: its side is all strips - two blades, no gutter
    // between them - and a has the rest.
    try expectDragged(0, 0, &.{1220 - 72 - 10}, try dragged(gpa, three_across, 1, 1210, &all_400));
    // The row never empties: a cannot tuck from this gutter too.
    const zero = try dragged(gpa, three_across, 1, 0, &all_400);
    defer gpa.free(zero.sizes);
    try testing.expect(zero.run.count() >= 1);
}

test "pane_stack_dragged: a gutter dragged never brings strips out on its other side" {
    const gpa = testing.allocator;
    // a b on show, c d strips: the gutter between a and b dragged left tucks
    // a away and grows b; c and d stay strips however far it goes.
    const row: Row = .{
        .items = &four_items,
        .run = .{ .lo = 0, .hi = 1 },
        .sizes = &.{ 554, 554 },
        .extent = 1210,
        .minimums = &.{ 300, 300, 300, 300 },
        .gap = 10,
        .peek = 36,
    };
    const sizes = [_]?f64{ 554, 554, null, null };
    const same = try dragged(gpa, row, 1, 559, &sizes);
    defer gpa.free(same.sizes);
    try testing.expectEqual(Range{ .lo = 0, .hi = 1 }, same.run);
    const left = try dragged(gpa, row, 1, 305, &sizes);
    defer gpa.free(left.sizes);
    try testing.expectEqual(Range{ .lo = 0, .hi = 1 }, left.run);
    try testing.expect(left.sizes[1] > 554);
    const edge = try dragged(gpa, row, 1, 0, &sizes);
    defer gpa.free(edge.sizes);
    try testing.expectEqual(Range{ .lo = 1, .hi = 1 }, edge.run);
}

test "pane_stack_dragged: a strip pulled out brings out its pane alone" {
    const gpa = testing.allocator;
    // s0 s1 strips, a b on show: the grip between s1 and a pulled far right
    // brings out s1 alone - s0 behind it stays a strip - and the panes on the
    // other side tuck away to make room.
    const row: Row = .{
        .items = &four_items,
        .run = .{ .lo = 2, .hi = 3 },
        .sizes = &.{ 554, 554 },
        .extent = 1210,
        .minimums = &.{ 300, 300, 300, 300 },
        .gap = 10,
        .peek = 36,
    };
    const sizes = [_]?f64{ null, null, 554, 554 };
    const pulled = try dragged(gpa, row, 2, 700, &sizes);
    defer gpa.free(pulled.sizes);
    try testing.expectEqual(Range{ .lo = 1, .hi = 2 }, pulled.run);
    try testing.expectApproxEqAbs(@as(f64, 700 - 5 - 46), pulled.sizes[0], 0.001);
    const far = try dragged(gpa, row, 2, 1200, &sizes);
    defer gpa.free(far.sizes);
    try testing.expectEqual(Range{ .lo = 1, .hi = 1 }, far.run);
}

test "pane_stack_dragged: T2284 a pane snapped a fraction under its minimum stays on show at its own grip" {
    const gpa = testing.allocator;
    // s0 [b] s2 at 150%: 54 px strips, 15 px gutters, a 337.5 px minimum, and
    // b laid out at 337 - whole pixels. The grip where the run meets s2, at
    // its press, is the row as the drag found it; a step either way still
    // moves it.
    const row: Row = .{
        .items = &three_items,
        .run = .{ .lo = 1, .hi = 1 },
        .sizes = &.{337},
        .extent = 475.5,
        .minimums = &.{ 337.5, 337.5, 337.5 },
        .gap = 15,
        .peek = 54,
    };
    const sizes = [_]?f64{ null, 337, null };
    // The run holds; b takes back the half pixel the snap left.
    try expectDragged(1, 1, &.{337.5}, try dragged(gpa, row, 2, 413.5, &sizes));
    const back = try dragged(gpa, row, 2, 0, &sizes);
    defer gpa.free(back.sizes);
    try testing.expectEqual(Range{ .lo = 2, .hi = 2 }, back.run);
}

test "pane_stack_dragged: a gutter dragged back puts the row back exactly" {
    const gpa = testing.allocator;
    const there = try dragged(gpa, three_across, 1, 1000, &all_400);
    defer gpa.free(there.sizes);
    try testing.expect(there.run.count() != 3);
    try expectDragged(0, 2, &.{ 400, 400, 400 }, try dragged(gpa, three_across, 1, 405, &all_400));
}

/// a |b|c| d in 1630, the cards 769 each (Mac `bladesBetween`).
fn bladesBetween() Row {
    var t: pin_mod.Set = .initEmpty();
    t.set(1);
    t.set(2);
    return .{
        .items = &four_items,
        .run = .{ .lo = 0, .hi = 3 },
        .tucked = t,
        .sizes = &.{ 769, 769 },
        .extent = 1630,
        .minimums = &.{ 300, 300, 300, 300 },
        .gap = 10,
        .peek = 36,
    };
}
const between_sizes = [_]?f64{ 769, null, null, 769 };

fn expectTucked12(d: Dragged) !void {
    try testing.expect(d.tucked.isSet(1) and d.tucked.isSet(2));
    try testing.expectEqual(@as(usize, 2), d.tucked.count());
}

test "pane_stack_dragged: Mac aGutterBeforeMidRowBladesResizesThePanesAcrossThem" {
    const gpa = testing.allocator;
    const row = bladesBetween();
    // Where it is: nothing changes.
    const still = try dragged(gpa, row, 1, 774, &between_sizes);
    try expectTucked12(still);
    try expectDragged(0, 3, &.{ 769, 769 }, still);
    // Right: a grows, the blades ride along, d narrows.
    const right = try dragged(gpa, row, 1, 1000, &between_sizes);
    try expectTucked12(right);
    try expectDragged(0, 3, &.{ 995, 1630 - 1005 - 72 - 10 }, right);
    // Past d's minimum: d tucks into a blade at the edge; b and c never come
    // out.
    try expectDragged(0, 0, &.{1630 - 3 * 36 - 10}, try dragged(gpa, row, 1, 1300, &between_sizes));
    // Left, past a's minimum: a tucks, d has the rest.
    try expectDragged(3, 3, &.{1630 - 3 * 36 - 10}, try dragged(gpa, row, 1, 200, &between_sizes));
    // Back where it began: as it was.
    try expectDragged(0, 3, &.{ 769, 769 }, try dragged(gpa, row, 1, 774, &between_sizes));
}

test "pane_stack_dragged: Mac aGutterAfterMidRowBladesResizesThePanesAcrossThem" {
    const gpa = testing.allocator;
    const row = bladesBetween();
    const gutter: f64 = 769 + 10 + 72 + 5;
    const still = try dragged(gpa, row, 3, gutter, &between_sizes);
    try expectTucked12(still);
    try expectDragged(0, 3, &.{ 769, 769 }, still);
    // Left: d grows, a narrows, the blades ride along.
    const left = try dragged(gpa, row, 3, gutter - 200, &between_sizes);
    try expectTucked12(left);
    try expectDragged(0, 3, &.{ 569, 969 }, left);
    // Past a's minimum: a tucks into a blade at the edge.
    try expectDragged(3, 3, &.{1630 - 3 * 36 - 10}, try dragged(gpa, row, 3, 300, &between_sizes));
    try expectDragged(0, 3, &.{ 769, 769 }, try dragged(gpa, row, 3, gutter, &between_sizes));
}
