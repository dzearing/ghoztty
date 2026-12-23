//! A row the user collapsed (T4575, Mac 9bc4487641 `PaneLayout.Pin`): which
//! of its items are on show, whether or not the row would fit side by side.
//!
//! `start..start + count` is the stretch from the first item on show to the
//! last (the run's HULL). The items before and after it are strips at the
//! row's edges, and `tucked` holds the ones inside it the user collapsed too:
//! blades in the middle of the row, between panes on show, in tree order.
//! Normalized: the hull's ends are always on show, so `tucked` lies strictly
//! inside it.
//!
//! Bringing a strip out shows that pane and no other (`restoring`): a strip
//! the user made stays a strip until the user brings THAT pane out. A run used
//! to be contiguous, so bringing out the farthest of several blades brought
//! out every blade between it and the run; `restoringContiguous` keeps that
//! old answer for the live callers until the layout and the gestures read
//! `tucked` (T4576, T4577).
//!
//! Pure and allocation-light, so its tests run in every app-runtime lane.
//! Rows longer than `max_items` cannot have blades past that index: they are
//! treated as on show.

const std = @import("std");
const layout = @import("pane_stack_layout.zig");

const testing = std.testing;
const Allocator = std.mem.Allocator;
const Range = layout.Range;
const Restack = layout.Restack;

/// The most items of a row a pin can name individually: far more than fit.
pub const max_items = 64;

/// A set of item indices of one row.
pub const Set = std.bit_set.IntegerBitSet(max_items);

/// The items that gave way to make room, in the order they did.
pub const GaveWay = struct {
    buf: [max_items]usize = undefined,
    len: usize = 0,

    pub fn items(g: *const GaveWay) []const usize {
        return g.buf[0..g.len];
    }
    fn append(g: *GaveWay, i: usize) void {
        if (g.len < max_items) {
            g.buf[g.len] = i;
            g.len += 1;
        }
    }
};

/// What `restoringGivingWay` answers: the new pin (null when every item
/// shows) and the items on show that became blades to make room.
pub const Restored = struct {
    pin: ?Pin,
    gave_way: GaveWay = .{},
};

/// What `makingRoom` answers.
pub const MadeRoom = struct {
    on: Set,
    gave_way: GaveWay = .{},
};

/// What `sweeping` answers: the row's new order as old indices
/// (`order[new] == old`; caller frees) and what shows in it.
pub const Swept = struct {
    order: []usize,
    on: Set,
};

/// Room for at most `most` items on show.
pub const FitsCount = struct {
    most: usize,
    pub fn fits(f: FitsCount, p: Pin) bool {
        return p.shownCount() <= @max(1, f.most);
    }
};

pub const Pin = struct {
    start: usize,
    count: usize,
    /// Items inside the hull that are blades.
    tucked: Set = .initEmpty(),

    /// The pin `start`/`count` with `tucked` blades, normalized: only blades
    /// strictly inside the hull are kept.
    pub fn init(start: usize, count: usize, tucked: Set) Pin {
        var t = tucked;
        var it = tucked.iterator(.{});
        while (it.next()) |i| {
            if (i <= start or i + 1 >= start + count) t.unset(i);
        }
        return .{ .start = start, .count = count, .tucked = t };
    }

    /// The pin that shows exactly `shown` (item indices) of a row; null when
    /// that is nothing at all.
    pub fn fromShown(on: Set) ?Pin {
        const lower = on.findFirstSet() orelse return null;
        const upper = @as(usize, max_items - 1) - @clz(on.mask);
        var t: Set = .initEmpty();
        for (lower..upper + 1) |i| if (!on.isSet(i)) t.set(i);
        return .{ .start = lower, .count = upper - lower + 1, .tucked = t };
    }

    /// The hull, as a range.
    pub fn hull(p: Pin) Range {
        return .{ .lo = p.start, .hi = p.start + p.count - 1 };
    }

    /// Whether item `index` is on show.
    pub fn shows(p: Pin, index: usize) bool {
        return index >= p.start and index < p.start + p.count and !p.isTucked(index);
    }

    fn isTucked(p: Pin, index: usize) bool {
        return index < max_items and p.tucked.isSet(index);
    }

    /// The items on show, as a set (items past `max_items` are left out).
    pub fn shown(p: Pin) Set {
        var s: Set = .initEmpty();
        for (p.start..@min(p.start + p.count, max_items)) |i| if (!p.isTucked(i)) s.set(i);
        return s;
    }

    /// How many items are on show.
    pub fn shownCount(p: Pin) usize {
        return p.count - p.tucked.count();
    }

    /// Whether it shows every one of a row of `n` items: no collapse at all.
    pub fn showsAll(p: Pin, n: usize) bool {
        return p.start == 0 and p.start + p.count >= n and p.tucked.count() == 0;
    }

    /// The item on show nearest `index` - itself when it is - the earlier one
    /// on a tie.
    pub fn nearestShown(p: Pin, index: usize) usize {
        var best: ?usize = null;
        var best_d: usize = 0;
        for (p.start..p.start + p.count) |i| {
            if (p.isTucked(i)) continue;
            const d = if (i > index) i - index else index - i;
            if (best == null or d < best_d) {
                best = i;
                best_d = d;
            }
        }
        return best orelse p.start;
    }

    /// Bring item `index` on show, and no other: a strip beyond the hull
    /// takes the hull out to it, the strips between staying blades, now in
    /// the middle of the row; a blade inside it comes out where it is. When
    /// the row then has no room (`fits.fits(pin)`), the item on show used
    /// least recently (`ranks[i]`: 0 the focused one, null or missing never)
    /// gives way, and the next, until it fits (`makingRoom`). The items that
    /// gave way are blades where they stood; the state sweeps them to the
    /// row's edge (`sweeping`). The pin is null when every one of `n` shows.
    pub fn restoringGivingWay(p: Pin, index: usize, n: usize, fits: anytype, ranks: []const ?u32) Restored {
        if (p.shows(index)) return .{ .pin = p };
        var on = p.shown();
        if (index < max_items) on.set(index);
        var keep: Set = .initEmpty();
        if (index < max_items) keep.set(index);
        const made = makingRoom(on, keep, fits, ranks);
        const pin = fromShown(made.on);
        return .{
            .pin = if (pin) |q| (if (q.showsAll(n)) null else q) else null,
            .gave_way = made.gave_way,
        };
    }

    /// `restoringGivingWay`, the pin alone, with room for `fits` on show.
    pub fn restoring(p: Pin, index: usize, fits: usize, n: usize, ranks: []const ?u32) ?Pin {
        return p.restoringGivingWay(index, n, FitsCount{ .most = fits }, ranks).pin;
    }

    /// The contiguous run's answer (before Mac 9bc4487641): the run grows to
    /// take item `index` in, every strip between coming out with it, and when
    /// more than `fits` would then be on show, the items at the far end from
    /// it give way. Null when that shows all `n` items. The live callers keep
    /// it until the layout draws mid-row blades (T4576, T4577).
    pub fn restoringContiguous(p: Pin, index: usize, fits: usize, n: usize) ?Pin {
        var lower = @min(p.start, index);
        var upper = @max(p.start + p.count - 1, index);
        const most = @max(1, fits);
        if (upper - lower + 1 > most) {
            if (index < p.start) upper = lower + most - 1 else lower = upper + 1 - most;
        }
        const pin: Pin = .{ .start = lower, .count = upper - lower + 1 };
        return if (pin.count >= n) null else pin;
    }

    /// Room for what the user asked for (`keep`: a pane brought out, a new
    /// pane): while the items `on` show do not fit, the one of them used least
    /// recently gives way - by `ranks`, null (never focused) first; on a tie
    /// the one nearest what is kept, the later on a further tie. Never one of
    /// `keep`, and never the last item on show.
    pub fn makingRoom(on_in: Set, keep: Set, fits: anytype, ranks: []const ?u32) MadeRoom {
        var on = on_in;
        var out: MadeRoom = .{ .on = on };
        while (on.count() > 1) {
            const pin = fromShown(on) orelse break;
            if (fits.fits(pin)) break;
            var lru: ?usize = null;
            var it = on.iterator(.{});
            while (it.next()) |i| {
                if (keep.isSet(i)) continue;
                if (lru == null or givesWayBefore(i, lru.?, keep, ranks)) lru = i;
            }
            const gone = lru orelse break;
            on.unset(gone);
            out.gave_way.append(gone);
        }
        out.on = on;
        return out;
    }

    /// Whether item `a` gives way before item `b`: less recently used, or as
    /// recent and nearer what is kept, or as near and later.
    fn givesWayBefore(a: usize, b: usize, keep: Set, ranks: []const ?u32) bool {
        const ra = rankOf(ranks, a);
        const rb = rankOf(ranks, b);
        if (ra != rb) return ra > rb;
        const da = distance(a, keep);
        const db = distance(b, keep);
        if (da != db) return da < db;
        return a > b;
    }

    fn rankOf(ranks: []const ?u32, i: usize) u32 {
        if (i >= ranks.len) return std.math.maxInt(u32);
        return ranks[i] orelse std.math.maxInt(u32);
    }

    fn distance(i: usize, keep: Set) usize {
        var best: usize = 0;
        var any = false;
        var it = keep.iterator(.{});
        while (it.next()) |k| {
            const d = if (k > i) k - i else i - k;
            if (!any or d < best) best = d;
            any = true;
        }
        return best;
    }

    /// Where the items that gave way to make room go (`makingRoom`): SWEPT to
    /// the row's edge, each beside the items on show - the innermost of that
    /// edge's strips - grouped with the strips already there: to the edge
    /// that has strips, or, when both or neither do, the edge nearer the item.
    /// One already past the panes on show, at an edge, stays where it is.
    /// Only room-making sweeps; a blade the user made stays where they left
    /// it. `on` is what shows in the row's current order, of `n` items.
    pub fn sweeping(gpa: Allocator, gave_way: []const usize, on: Set, n: usize) Allocator.Error!Swept {
        var order = try std.ArrayListUnmanaged(usize).initCapacity(gpa, n);
        errdefer order.deinit(gpa);
        for (0..n) |i| order.appendAssumeCapacity(i);
        const isOn = struct {
            fn f(s: Set, item: usize) bool {
                return item < max_items and s.isSet(item);
            }
        }.f;
        for (gave_way) |item| {
            if (isOn(on, item)) continue;
            const at = std.mem.indexOfScalar(usize, order.items, item) orelse continue;
            var first: ?usize = null;
            var last: ?usize = null;
            for (order.items, 0..) |o, j| if (isOn(on, o)) {
                if (first == null) first = j;
                last = j;
            };
            if (first == null) continue;
            // Already out at an edge, past the panes on show: it stays.
            if (!(at > first.? and at < last.?)) continue;
            _ = order.orderedRemove(at);
            var lower: usize = 0;
            var upper: usize = 0;
            var seen = false;
            for (order.items, 0..) |o, j| if (isOn(on, o)) {
                if (!seen) lower = j;
                upper = j;
                seen = true;
            };
            const leading_strips = lower > 0;
            const trailing_strips = upper < order.items.len - 1;
            const leading = if (leading_strips != trailing_strips) leading_strips else at < n - 1 - at;
            try order.insert(gpa, if (leading) lower else upper + 1, item);
        }
        var shown_now: Set = .initEmpty();
        for (order.items, 0..) |o, j| if (isOn(on, o) and j < max_items) shown_now.set(j);
        return .{ .order = try order.toOwnedSlice(gpa), .on = shown_now };
    }

    /// What is left of the pin when the items at `removed` leave a row of `n`
    /// (a pane closed, stashed, or moved away): the items still on show close
    /// up over the slots the others left, and the tucked ones stay tucked
    /// where they are. When nothing on show is left, the item before the hull
    /// comes on show - where the caret goes after a close - or, with nothing
    /// before it, the one after. Null when what is left all shows, or is no
    /// row at all.
    pub fn removing(p: Pin, gpa: Allocator, removed: []const usize, n: usize) Allocator.Error!?Pin {
        var origin: std.ArrayListUnmanaged(?usize) = .empty;
        defer origin.deinit(gpa);
        for (0..n) |i| {
            if (std.mem.indexOfScalar(usize, removed, i) == null) try origin.append(gpa, i);
        }
        return p.carrying(origin.items);
    }

    /// The pin when items join a row, at `added` of the `n` it has now (a
    /// split, a pane dropped or restored into it): one beside the run or
    /// inside it - a split of a pane on show - is on show with it, and one
    /// among the tucked items is tucked with them. Adding never brings a
    /// tucked item out.
    pub fn adding(p: Pin, gpa: Allocator, added: []const usize, n: usize) Allocator.Error!?Pin {
        const origin = try gpa.alloc(?usize, n);
        defer gpa.free(origin);
        var next: usize = 0;
        for (origin, 0..) |*o, i| {
            if (std.mem.indexOfScalar(usize, added, i) != null) {
                o.* = null;
            } else {
                o.* = next;
                next += 1;
            }
        }
        return p.carrying(origin);
    }

    /// The pin when the row's items become `origin`: each one's index in the
    /// row before, or null for one that joined it. Every item keeps whether
    /// it was on show (`removing`, `adding`); an item that joined beside or
    /// between items on show is on show, and one among strips is a strip. A
    /// reorder keeps the same items on show, and a strip moved between items
    /// on show is a blade there.
    pub fn carrying(p: Pin, origin: []const ?usize) ?Pin {
        if (origin.len <= 1) return null;
        var on: Set = .initEmpty();
        var lower: ?usize = null;
        var upper: usize = 0;
        for (origin, 0..) |o, i| {
            const was = o orelse continue;
            if (p.shows(was) and i < max_items) {
                on.set(i);
                if (lower == null) lower = i;
                upper = i;
            }
        }
        if (lower) |lo| {
            // Joined beside the items on show (or between them), it is on
            // show; out among the strips, a strip.
            var i = lo;
            while (i > 0 and origin[i - 1] == null) : (i -= 1) on.set(i - 1);
            i = upper + 1;
            while (i < origin.len and i < max_items and origin[i] == null) : (i += 1) on.set(i);
            for (lo..upper + 1) |j| if (origin[j] == null) on.set(j);
        } else {
            var before: usize = 0;
            var i = origin.len;
            while (i > 0) {
                i -= 1;
                if (origin[i]) |o| if (o < p.start) {
                    before = i;
                    break;
                };
            }
            if (before < max_items) on.set(before);
        }
        const pin = fromShown(on) orelse return null;
        return if (pin.showsAll(origin.len)) null else pin;
    }

    /// What `change` makes of a row of `n` items showing `run` (with `tucked`
    /// blades inside it); null when it shows the whole row again.
    pub fn restacking(run: Range, tucked: Set, n: usize, change: Restack) ?Pin {
        const same = init(run.lo, run.count(), tucked);
        var on = same.shown();
        switch (change) {
            .collapse => |side| {
                if (on.count() <= 1) return same;
                const item = if (side == .leading) on.findFirstSet().? else @as(usize, max_items - 1) - @clz(on.mask);
                on.unset(item);
            },
            .expand => |side| {
                // At the leading edge already, a leading expand grows the run
                // at its other end (the contiguous run's answer, kept).
                if (side == .leading and run.lo > 0) {
                    on.set(run.lo - 1);
                } else if (run.hi + 1 < n and run.hi + 1 < max_items) {
                    on.set(run.hi + 1);
                }
            },
            .minimize => |item| {
                if (on.count() <= 1 or item >= max_items or !on.isSet(item)) return same;
                on.unset(item);
            },
        }
        const pin = fromShown(on) orelse return null;
        return if (pin.showsAll(n)) null else pin;
    }

    pub fn eql(a: ?Pin, b: ?Pin) bool {
        if (a == null or b == null) return a == null and b == null;
        return a.?.start == b.?.start and a.?.count == b.?.count and a.?.tucked.mask == b.?.tucked.mask;
    }
};

fn set(items: []const usize) Set {
    var s: Set = .initEmpty();
    for (items) |i| s.set(i);
    return s;
}

fn pinOf(start: usize, count: usize, tucked: []const usize) Pin {
    return Pin.init(start, count, set(tucked));
}

test "pane_stack_pin: squeezing a pane tucks the outermost on that side" {
    const none: Set = .initEmpty();
    try testing.expect(Pin.eql(.{ .start = 0, .count = 2 }, Pin.restacking(.{ .lo = 0, .hi = 2 }, none, 3, .{ .collapse = .trailing })));
    try testing.expect(Pin.eql(.{ .start = 1, .count = 2 }, Pin.restacking(.{ .lo = 0, .hi = 2 }, none, 3, .{ .collapse = .leading })));
    // Down to one card on show, never none.
    try testing.expect(Pin.eql(.{ .start = 1, .count = 1 }, Pin.restacking(.{ .lo = 1, .hi = 1 }, none, 3, .{ .collapse = .leading })));
}

test "pane_stack_pin: widened all the way a row is side by side again" {
    const none: Set = .initEmpty();
    try testing.expect(Pin.eql(null, Pin.restacking(.{ .lo = 0, .hi = 1 }, none, 3, .{ .expand = .trailing })));
    try testing.expect(Pin.eql(.{ .start = 0, .count = 2 }, Pin.restacking(.{ .lo = 1, .hi = 1 }, none, 4, .{ .expand = .leading })));
    // At the leading edge, a leading expand grows the other end.
    try testing.expect(Pin.eql(.{ .start = 0, .count = 2 }, Pin.restacking(.{ .lo = 0, .hi = 0 }, none, 4, .{ .expand = .leading })));
}

test "pane_stack_pin: minimizing a pane in the middle of the run leaves a blade where it stands" {
    const none: Set = .initEmpty();
    // a [b c d] e: c minimized is a blade between b and d.
    try testing.expect(Pin.eql(pinOf(1, 3, &.{2}), Pin.restacking(.{ .lo = 1, .hi = 3 }, none, 5, .{ .minimize = 2 })));
    // At an end of the run, an edge strip.
    try testing.expect(Pin.eql(.{ .start = 2, .count = 2 }, Pin.restacking(.{ .lo = 1, .hi = 3 }, none, 5, .{ .minimize = 1 })));
    // The last pane on show never minimizes; a blade cannot minimize again.
    try testing.expect(Pin.eql(.{ .start = 1, .count = 1 }, Pin.restacking(.{ .lo = 1, .hi = 1 }, none, 3, .{ .minimize = 1 })));
    try testing.expect(Pin.eql(pinOf(0, 3, &.{1}), Pin.restacking(.{ .lo = 0, .hi = 2 }, set(&.{1}), 4, .{ .minimize = 1 })));
}

test "pane_stack_pin: the hull's ends are always on show" {
    const p = pinOf(1, 4, &.{ 1, 2, 4 });
    // 1 and 4 are the hull's ends: only 2 stays a blade.
    try testing.expectEqual(@as(usize, 1), p.tucked.count());
    try testing.expect(p.tucked.isSet(2));
    try testing.expect(p.shows(1) and !p.shows(2) and p.shows(3) and p.shows(4));
    try testing.expect(!p.shows(0) and !p.shows(5));
    try testing.expectEqual(@as(usize, 3), p.shownCount());
    try testing.expect(Pin.eql(p, Pin.fromShown(set(&.{ 1, 3, 4 }))));
    try testing.expect(Pin.fromShown(.initEmpty()) == null);
}

test "pane_stack_pin: the nearest item on show, the earlier on a tie" {
    const p = pinOf(1, 5, &.{ 2, 3, 4 });
    try testing.expectEqual(@as(usize, 1), p.nearestShown(0));
    try testing.expectEqual(@as(usize, 1), p.nearestShown(2));
    try testing.expectEqual(@as(usize, 1), p.nearestShown(3));
    try testing.expectEqual(@as(usize, 5), p.nearestShown(4));
    try testing.expectEqual(@as(usize, 5), p.nearestShown(7));
}

test "pane_stack_pin: bringing out the farthest blade brings out only it" {
    // A B C [D]: A clicked. A on show, B and C blades between A and D.
    const p: Pin = .{ .start = 3, .count = 1 };
    try testing.expect(Pin.eql(pinOf(0, 4, &.{ 1, 2 }), p.restoring(0, 3, 5, &.{})));
    // The trailing side the same way: [A] B C D E, D clicked.
    const q: Pin = .{ .start = 0, .count = 1 };
    try testing.expect(Pin.eql(pinOf(0, 4, &.{ 1, 2 }), q.restoring(3, 3, 5, &.{})));
    // A blade in the middle comes out where it stands.
    try testing.expect(Pin.eql(pinOf(0, 4, &.{2}), pinOf(0, 4, &.{ 1, 2 }).restoring(1, 3, 5, &.{})));
    // A pane on show changes nothing.
    try testing.expect(Pin.eql(p, p.restoring(3, 3, 5, &.{})));
    // Room for everything: the row is side by side again.
    try testing.expect(Pin.eql(null, (Pin{ .start = 0, .count = 1 }).restoring(1, 2, 2, &.{})));
    try testing.expect(Pin.eql(null, pinOf(0, 3, &.{1}).restoring(1, 3, 3, &.{})));
}

test "pane_stack_pin: without room the pane on show nearest it minimizes where it stands" {
    // [A B] C D, room for two, D clicked, no focus history: B (nearest D)
    // gives way where it stands, a blade between A and the strips.
    const r = (Pin{ .start = 0, .count = 2 }).restoringGivingWay(3, 4, FitsCount{ .most = 2 }, &.{});
    try testing.expect(Pin.eql(pinOf(0, 4, &.{ 1, 2 }), r.pin));
    try testing.expectEqualSlices(usize, &.{1}, r.gave_way.items());
}

test "pane_stack_pin: without room the least recently used pane on show gives way" {
    // [A B C] D, room for three, D clicked. B was focused last, C before it,
    // A never: A gives way although C is nearer.
    const ranks = [_]?u32{ null, 0, 1, null };
    const r = (Pin{ .start = 0, .count = 3 }).restoringGivingWay(3, 4, FitsCount{ .most = 3 }, &ranks);
    try testing.expect(Pin.eql(.{ .start = 1, .count = 3 }, r.pin));
    try testing.expectEqualSlices(usize, &.{0}, r.gave_way.items());
    // A focused most recently: C, the least recent ranked, gives way.
    const ranks2 = [_]?u32{ 0, 1, 2, null };
    const r2 = (Pin{ .start = 0, .count = 3 }).restoringGivingWay(3, 4, FitsCount{ .most = 3 }, &ranks2);
    try testing.expect(Pin.eql(pinOf(0, 4, &.{2}), r2.pin));
    try testing.expectEqualSlices(usize, &.{2}, r2.gave_way.items());
}

test "pane_stack_pin: making room never takes what was asked for or the last pane on show" {
    // Room for one: only the kept item stays.
    const made = Pin.makingRoom(set(&.{ 0, 1, 2 }), set(&.{2}), FitsCount{ .most = 1 }, &.{});
    try testing.expectEqual(@as(usize, 1), made.on.count());
    try testing.expect(made.on.isSet(2));
    try testing.expectEqualSlices(usize, &.{ 1, 0 }, made.gave_way.items());
    // Nothing kept, room for none: one stays all the same.
    const none = Pin.makingRoom(set(&.{ 0, 1 }), .initEmpty(), FitsCount{ .most = 0 }, &.{});
    try testing.expectEqual(@as(usize, 1), none.on.count());
}

test "pane_stack_pin: a pane that gave way is swept to the edge with the strips" {
    const gpa = testing.allocator;
    // a [b c d] e: c gave way and sits between b and d.
    {
        const s = try Pin.sweeping(gpa, &.{2}, set(&.{ 1, 3 }), 5);
        defer gpa.free(s.order);
        // 0 is a leading strip too: both edges have strips, c (2 of 5) is
        // not nearer the leading edge, so it goes trailing, after d.
        try testing.expectEqualSlices(usize, &.{ 0, 1, 3, 2, 4 }, s.order);
        try testing.expect(s.on.isSet(1) and s.on.isSet(2) and !s.on.isSet(3));
    }
    // Strips only at the leading edge: there, beside the run.
    {
        const s = try Pin.sweeping(gpa, &.{2}, set(&.{ 1, 3 }), 4);
        defer gpa.free(s.order);
        try testing.expectEqualSlices(usize, &.{ 0, 2, 1, 3 }, s.order);
    }
    // Already at an edge: it stays.
    {
        const s = try Pin.sweeping(gpa, &.{0}, set(&.{ 1, 2 }), 4);
        defer gpa.free(s.order);
        try testing.expectEqualSlices(usize, &.{ 0, 1, 2, 3 }, s.order);
    }
    // Neither edge has strips: the edge nearer it.
    {
        const s = try Pin.sweeping(gpa, &.{1}, set(&.{ 0, 2, 3, 4 }), 5);
        defer gpa.free(s.order);
        try testing.expectEqualSlices(usize, &.{ 1, 0, 2, 3, 4 }, s.order);
    }
}

test "pane_stack_pin: a pane leaving the run closes up over its slot" {
    const gpa = testing.allocator;
    // a b [c d] e f: c closes. d takes the run alone, between the same strips.
    const pin: Pin = .{ .start = 2, .count = 2 };
    try testing.expect(Pin.eql(.{ .start = 2, .count = 1 }, try pin.removing(gpa, &.{2}, 6)));
    try testing.expect(Pin.eql(.{ .start = 2, .count = 1 }, try pin.removing(gpa, &.{3}, 6)));
    // A strip closes: the run keeps its panes, shifted when it was before them.
    try testing.expect(Pin.eql(.{ .start = 1, .count = 2 }, try pin.removing(gpa, &.{0}, 6)));
    try testing.expect(Pin.eql(.{ .start = 2, .count = 2 }, try pin.removing(gpa, &.{5}, 6)));
    // Everything left fits in the run: side by side again.
    try testing.expect(Pin.eql(null, try (Pin{ .start = 0, .count = 2 }).removing(gpa, &.{2}, 3)));
    // A row of one is no row.
    try testing.expect(Pin.eql(null, try (Pin{ .start = 0, .count = 1 }).removing(gpa, &.{1}, 2)));
}

test "pane_stack_pin: the only pane on show closing brings out its neighbour before" {
    const gpa = testing.allocator;
    try testing.expect(Pin.eql(.{ .start = 1, .count = 1 }, try (Pin{ .start = 2, .count = 1 }).removing(gpa, &.{2}, 5)));
    // Nothing before it: the one after.
    try testing.expect(Pin.eql(.{ .start = 0, .count = 1 }, try (Pin{ .start = 0, .count = 1 }).removing(gpa, &.{0}, 4)));
}

test "pane_stack_pin: a pane joining beside the run comes on show" {
    const gpa = testing.allocator;
    const pin: Pin = .{ .start = 2, .count = 1 };
    try testing.expect(Pin.eql(.{ .start = 2, .count = 2 }, try pin.adding(gpa, &.{3}, 6)));
    try testing.expect(Pin.eql(.{ .start = 2, .count = 2 }, try pin.adding(gpa, &.{2}, 6)));
    // Among the strips, it is one of them.
    try testing.expect(Pin.eql(.{ .start = 3, .count = 1 }, try pin.adding(gpa, &.{0}, 6)));
    try testing.expect(Pin.eql(.{ .start = 2, .count = 1 }, try pin.adding(gpa, &.{5}, 6)));
    // Inside a run of two: between them.
    try testing.expect(Pin.eql(.{ .start = 1, .count = 3 }, try (Pin{ .start = 1, .count = 2 }).adding(gpa, &.{2}, 5)));
}

test "pane_stack_pin: mid-row blades stay blades as the row changes around them" {
    const gpa = testing.allocator;
    // [A b c D] e: b and c blades. e closes: unchanged.
    const pin = pinOf(0, 4, &.{ 1, 2 });
    try testing.expect(Pin.eql(pin, try pin.removing(gpa, &.{4}, 5)));
    // b closes: c is still a blade between A and D.
    try testing.expect(Pin.eql(pinOf(0, 3, &.{1}), try pin.removing(gpa, &.{1}, 5)));
    // A closes: D alone on show, b and c strips at the leading edge.
    try testing.expect(Pin.eql(.{ .start = 2, .count = 1 }, try pin.removing(gpa, &.{0}, 5)));
    // A pane joining inside the hull (a blade's split) comes on show there,
    // the blades either side of it staying blades.
    try testing.expect(Pin.eql(pinOf(0, 5, &.{ 1, 3 }), try pin.adding(gpa, &.{2}, 6)));
    // A split of A (beside it, before the blades) is on show with A.
    try testing.expect(Pin.eql(pinOf(0, 5, &.{ 2, 3 }), try pin.adding(gpa, &.{1}, 6)));
}
