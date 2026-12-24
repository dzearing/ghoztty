//! The slot shares a collapsed row keeps as it changes, and which items two
//! pins of one row both show (T4577: out of `pane_stack_state.zig`, which sits
//! at its line ceiling). Mac 9bc4487641 `PaneStackState.restack` /
//! `carried` / `intersecting`, over the hull + tucked pin. Pure.

const std = @import("std");
const layout = @import("pane_stack_layout.zig");
const pin_mod = @import("pane_stack_pin.zig");

const testing = std.testing;
const Allocator = std.mem.Allocator;
const Pin = layout.Pin;
const Row = layout.Row;

/// The shares of `row`'s slots once it shows `p`: the panes still on show
/// keep the sizes they had, a pane coming back gets an average slot, all
/// normalised (Mac 9bc4487641 `restack`). Null when the row's sizes do
/// not name its slots. Caller frees.
pub fn restacked(gpa: Allocator, row: Row, p: Pin) Allocator.Error!?[]f64 {
    var was: [pin_mod.max_items]?f64 = @splat(null);
    var k: usize = 0;
    var total: f64 = 0;
    for (row.run.lo..row.run.hi + 1) |i| {
        if (i < pin_mod.max_items and row.tucked.isSet(i)) continue;
        if (k >= row.sizes.len or i >= was.len) return null;
        was[i] = row.sizes[k];
        total += row.sizes[k];
        k += 1;
    }
    if (k == 0 or k != row.sizes.len) return null;
    const average = total / @as(f64, @floatFromInt(k));
    const out = try gpa.alloc(f64, p.shownCount());
    var sum: f64 = 0;
    var it = p.shown().iterator(.{});
    var j: usize = 0;
    while (it.next()) |i| : (j += 1) {
        out[j] = was[i] orelse average;
        sum += out[j];
    }
    if (!(sum > 0) or j != out.len) {
        gpa.free(out);
        return null;
    }
    for (out) |*s| s.* /= sum;
    return out;
}

/// The shares a carried run keeps: the slots on show keep their sizes when
/// they are the same slots; a slot that joined the run shares it out evenly
/// (null), and a slot that became several (a column merged into the row)
/// shares its size out among them.
pub fn carriedShares(a: Allocator, p: Pin, carried: ?Pin, origin: []const ?usize, old_in: ?[]const f64) Allocator.Error!?[]f64 {
    const c = carried orelse return null;
    const old = old_in orelse return null;
    if (old.len != p.shownCount()) return null;
    // Each item on show now: its slot among the items on show before.
    const slots = try a.alloc(usize, c.shownCount());
    var n: usize = 0;
    var it = c.shown().iterator(.{});
    while (it.next()) |i| {
        const o = origin[i] orelse continue;
        if (o >= pin_mod.max_items or !p.shows(o)) continue;
        slots[n] = @intCast(@popCount(p.shown().mask & ((@as(u64, 1) << @intCast(o)) - 1)));
        n += 1;
    }
    if (n != c.shownCount()) return null;
    const sizes = try a.alloc(f64, n);
    var total: f64 = 0;
    for (slots, sizes) |slot, *size| {
        const shared = std.mem.count(usize, slots, &.{slot});
        size.* = old[slot] / @as(f64, @floatFromInt(shared));
        total += size.*;
    }
    if (sizes.len < 2 or !(total > 0)) return null;
    for (sizes) |*size| size.* /= total;
    return sizes;
}

/// The run two pins of a row of `n` both show; null is the whole row. When
/// they share nothing, the first.
pub fn intersecting(a: ?Pin, b: ?Pin, n: usize) ?Pin {
    const all = Pin{ .start = 0, .count = n };
    var on = (a orelse all).shown();
    on.setIntersection((b orelse all).shown());
    const both = Pin.fromShown(on) orelse return a;
    return if (both.showsAll(n)) null else both;
}

test "pane_stack_shares: two pins of one row both show what each shows, blades included" {
    // a b |c| d e and a b c |d| e: what both show is a b and e, c and d
    // blades between.
    var t1: pin_mod.Set = .initEmpty();
    t1.set(2);
    var t2: pin_mod.Set = .initEmpty();
    t2.set(3);
    const both = intersecting(Pin.init(0, 5, t1), Pin.init(0, 5, t2), 5).?;
    var want: pin_mod.Set = .initEmpty();
    want.set(2);
    want.set(3);
    try testing.expect(Pin.eql(both, Pin.init(0, 5, want)));
    // Nothing in common: the first.
    try testing.expect(Pin.eql(intersecting(Pin.init(0, 1, .initEmpty()), Pin.init(3, 2, .initEmpty()), 5), Pin.init(0, 1, .initEmpty())));
    // Both the whole row: no collapse.
    try testing.expect(intersecting(null, null, 4) == null);
}

test "pane_stack_shares: a mid-row minimize keeps the sizes either side, a pane coming back gets an average" {
    const gpa = testing.allocator;
    const items = [_][]const layout.Id{ &.{1}, &.{2}, &.{3} };
    const row: Row = .{ .items = &items, .run = .{ .lo = 0, .hi = 2 }, .sizes = &.{ 200, 400, 600 } };
    var t: pin_mod.Set = .initEmpty();
    t.set(1);
    const out = (try restacked(gpa, row, Pin.init(0, 3, t))).?;
    defer gpa.free(out);
    try testing.expectEqualSlices(f64, &.{ 0.25, 0.75 }, out);
    const back = (try restacked(gpa, .{ .items = &items, .run = .{ .lo = 0, .hi = 2 }, .tucked = t, .sizes = &.{ 300, 300 } }, Pin.init(0, 3, .initEmpty()))).?;
    defer gpa.free(back);
    for (back) |x| try testing.expectApproxEqAbs(1.0 / 3.0, x, 1e-12);
}
