//! Room for panes that join a row (T4586, Mac 9bc4487641
//! `PaneLayout.Room`, `Result.rooms`, `PaneStackState.makeRoom(forArrivals:)`).
//!
//! The layout notes every row's room as it lays the row out, side by side or
//! stacked (`Room`, `Engine.layout`): how long the row is, how wide a card and
//! a strip are, and the gutter. When panes join a row (a split, an agent's
//! side pane, a restore into it) that had room for what it showed and now
//! has not, what the user asked for is on show, so panes on show give way -
//! the ones used least recently, never the new ones, the focused one or the
//! featured one (`Pin.makingRoom`) - and are swept to the row's edge
//! (`pane_stack_sweep`). A row that did not fit before either (a window too
//! small for it) is the layout's to show, and nobody is collapsed for it.
//!
//! Pure, so its tests run in every app-runtime lane. `arrivals` decides;
//! `PaneStackState.rowsDidChange` applies what it decided.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const layout = @import("pane_stack_layout.zig");
const pieces = @import("pane_stack_pieces.zig");
const pin_mod = @import("pane_stack_pin.zig");
const state_mod = @import("pane_stack_state.zig");

const Id = layout.Id;
const Pin = pin_mod.Pin;
const Set = pin_mod.Set;
const PaneStackState = state_mod.PaneStackState;
const Rows = state_mod.Rows;

/// How much room a row has (Mac `PaneLayout.Room`): whether `items` of it
/// fit with a pin's items on show at `card` and the rest strips.
pub const Room = struct {
    extent: f64,
    card: f64,
    gap: f64,
    peek: f64,
    items: usize,

    /// The room of a row of `n` items, `card` the widest of their minimums,
    /// in `extent`: strips as wide as the row would make them (Mac
    /// `Engine.room`, the same peek `layoutStack` takes).
    pub fn of(extent: f64, card: f64, gap: f64, peek: f64, floor_peek: f64, n: usize) Room {
        const strips: f64 = @floatFromInt(@max(1, n -| 1));
        const gutters: f64 = @as(f64, @floatFromInt(@min(n -| 1, 2))) * gap;
        const p = @max(floor_peek, @min(peek, @floor((extent - card - gutters) / strips)));
        return .{ .extent = extent, .card = card, .gap = gap, .peek = p, .items = n };
    }

    /// The extent the row needs with `p`'s items on show.
    pub fn needs(r: Room, p: Pin) f64 {
        var buf: [pin_mod.max_items]bool = undefined;
        const n = @min(r.items, buf.len);
        for (buf[0..n], 0..) |*o, i| o.* = p.shows(i);
        return pieces.extent(buf[0..n], r.card, r.gap, r.peek);
    }

    pub fn fits(r: Room, p: Pin) bool {
        return r.needs(p) <= r.extent + 0.5;
    }
};

/// One row's room, by the row's key (its panes' ids, sorted).
pub const RoomAt = struct {
    key: []const Id,
    room: Room,
};

/// Every row's room as last laid out (Mac `rowRooms`). Owned.
pub const Rooms = struct {
    arena: ?std.heap.ArenaAllocator = null,
    list: []const RoomAt = &.{},

    pub fn deinit(r: *Rooms) void {
        if (r.arena) |*a| a.deinit();
        r.* = undefined;
    }

    /// The rooms of the rows just laid out, in place of the last ones.
    pub fn note(r: *Rooms, gpa: Allocator, now: []const RoomAt) Allocator.Error!void {
        var arena = std.heap.ArenaAllocator.init(gpa);
        errdefer arena.deinit();
        const a = arena.allocator();
        const copy = try a.alloc(RoomAt, now.len);
        for (now, copy) |src, *dst| dst.* = .{ .key = try a.dupe(Id, src.key), .room = src.room };
        if (r.arena) |*old| old.deinit();
        r.arena = arena;
        r.list = copy;
    }

    pub fn get(r: *const Rooms, key: []const Id) ?Room {
        for (r.list) |at| if (std.mem.eql(Id, at.key, key)) return at.room;
        return null;
    }
};

/// A row's collapse before a tree change, by its key.
pub const PinBefore = struct {
    key: []const Id,
    pin: ?Pin,
};

/// Every row of `old`'s collapse, before the change carries them over.
pub fn pinsBefore(a: Allocator, state: *const PaneStackState, old: Rows) Allocator.Error![]PinBefore {
    const out = try a.alloc(PinBefore, old.len);
    for (old, out) |row, *o| {
        const key = try state_mod.keyOf(a, row);
        o.* = .{ .key = key, .pin = state.pin(key) };
    }
    return out;
}

/// A row that panes joined and that made room for them: its items, its key,
/// the collapse it takes, and the items that gave way to it.
pub const Made = struct {
    items: []const []const Id,
    key: []const Id,
    pin: Pin,
    gave_way: pin_mod.GaveWay,
};

/// The rows of `new` that panes joined, that had room for what they showed
/// and have not now (Mac `makeRoom(forArrivalsFrom:to:pinsBefore:)`), each
/// with the collapse that makes room. `before` is `pinsBefore(old)`; the
/// state's pins are the ones carried over the change. Allocated in `a`.
pub fn arrivals(a: Allocator, state: *const PaneStackState, old: Rows, new: Rows, before: []const PinBefore) Allocator.Error![]Made {
    var seen: std.AutoHashMapUnmanaged(Id, void) = .empty;
    for (old) |row| for (row) |item| for (item) |id| try seen.put(a, id, {});
    var out: std.ArrayListUnmanaged(Made) = .empty;
    for (new) |row| {
        if (row.len < 2 or row.len > pin_mod.max_items) continue;
        const key = try state_mod.keyOf(a, row);
        var kept: std.ArrayListUnmanaged(Id) = .empty;
        for (key) |id| if (seen.contains(id)) try kept.append(a, id);
        if (kept.items.len == key.len) continue;
        const room_before = state.rooms.get(kept.items) orelse continue;
        const old_on = for (before) |b| {
            if (std.mem.eql(Id, b.key, kept.items)) break if (b.pin) |p| p.shown() else null;
        } else null;
        const old_pin = Pin.fromShown(old_on orelse all(room_before.items)) orelse continue;
        if (!room_before.fits(old_pin)) continue;
        var room = room_before;
        room.items = row.len;
        const on = if (state.pin(key)) |p| p.shown() else all(row.len);
        const now_pin = Pin.fromShown(on) orelse continue;
        if (room.fits(now_pin)) continue;
        var keep: Set = .initEmpty();
        var ranks: [pin_mod.max_items]?u32 = @splat(null);
        for (row, 0..) |item, i| for (item) |id| {
            if (!seen.contains(id) or id == state.recency.first() or id == state.featured) keep.set(i);
            if (state.rank(id)) |x| ranks[i] = if (ranks[i]) |y| @min(x, y) else x;
        };
        const made = Pin.makingRoom(on, keep, room, ranks[0..row.len]);
        if (made.gave_way.len == 0) continue;
        const pinned = Pin.fromShown(made.on) orelse continue;
        try out.append(a, .{ .items = row, .key = key, .pin = pinned, .gave_way = made.gave_way });
    }
    return out.items;
}

fn all(n: usize) Set {
    var s: Set = .initEmpty();
    for (0..@min(n, pin_mod.max_items)) |i| s.set(i);
    return s;
}

// -- tests ------------------------------------------------------------------

fn shownOf(items: []const usize) Set {
    var s: Set = .initEmpty();
    for (items) |i| s.set(i);
    return s;
}

fn roomFor(extent: f64, n: usize) Room {
    return .{ .extent = extent, .card = 1, .gap = 0, .peek = 0, .items = n };
}

fn noteRoom(state: *PaneStackState, key: []const Id, room: Room) !void {
    try state.noteRooms(&.{.{ .key = key, .room = room }});
}

fn takeOrders(state: *PaneStackState) ![][]usize {
    const gpa = testing.allocator;
    const taken = try state.sweeps.take(gpa);
    defer {
        for (taken) |*s| s.deinit(gpa);
        gpa.free(taken);
    }
    const out = try gpa.alloc([]usize, taken.len);
    for (taken, out) |s, *o| o.* = try gpa.dupe(usize, s.order);
    return out;
}

fn freeOrders(orders: [][]usize) void {
    for (orders) |o| testing.allocator.free(o);
    testing.allocator.free(orders);
}

test "pane_stack_room: a room fits what its extent holds, strips and gutters counted" {
    const r: Room = .{ .extent = 1000, .card = 300, .gap = 10, .peek = 20, .items = 4 };
    // Three cards (900) + one strip (20) + three gutters between four pieces.
    try testing.expect(r.fits(Pin.fromShown(shownOf(&.{ 0, 1, 2 })).?));
    try testing.expectEqual(@as(f64, 950), r.needs(Pin.fromShown(shownOf(&.{ 0, 1, 2 })).?));
    try testing.expect(!r.fits(Pin.fromShown(shownOf(&.{ 0, 1, 2, 3 })).?));
    // Strips as wide as the row makes them, never under the floor.
    try testing.expectEqual(@as(f64, 24), Room.of(1000, 300, 10, 24, 6, 4).peek);
    try testing.expectEqual(@as(f64, 6), Room.of(320, 300, 10, 24, 6, 4).peek);
}

test "pane_stack_room: a pane joining a full row makes the least recently used pane give way" {
    // Mac `aPaneJoiningAFullRowMakesTheLeastRecentlyUsedPaneGiveWay`.
    var state = PaneStackState.init(testing.allocator);
    defer state.deinit();
    const a: Id = 1;
    const b: Id = 2;
    const c: Id = 3;
    const s: Id = 4;
    try noteRoom(&state, &.{ a, b, c }, roomFor(3, 3));
    for ([_]Id{ a, c, b }) |id| state.noteFocus(id);
    const before = [_][]const Id{ &.{a}, &.{b}, &.{c} };
    // An agent's side pane, right of b, the caret staying in b.
    const after = [_][]const Id{ &.{a}, &.{b}, &.{s}, &.{c} };
    try state.rowsDidChange(&.{&before}, &.{&after});
    // a gave way: |a| b s c - at the edge already, so nothing is swept.
    try testing.expect(Pin.eql(state.pin(&.{ a, b, c, s }), Pin.fromShown(shownOf(&.{ 1, 2, 3 }))));
    try testing.expect(!state.sweeps.pending());
}

test "pane_stack_room: the pane that gives way in the middle of a row is swept to its edge" {
    var state = PaneStackState.init(testing.allocator);
    defer state.deinit();
    const a: Id = 1;
    const b: Id = 2;
    const c: Id = 3;
    const s: Id = 4;
    try noteRoom(&state, &.{ a, b, c }, roomFor(3, 3));
    // b least recent, then a; c has the caret.
    for ([_]Id{ b, a, c }) |id| state.noteFocus(id);
    const before = [_][]const Id{ &.{a}, &.{b}, &.{c} };
    const after = [_][]const Id{ &.{a}, &.{b}, &.{c}, &.{s} };
    try state.rowsDidChange(&.{&before}, &.{&after});
    // b gave way, never s (new) nor c (focused): a |b| c s ...
    try testing.expect(Pin.eql(state.pin(&.{ a, b, c, s }), Pin.fromShown(shownOf(&.{ 0, 2, 3 }))));
    // ...and is swept to the edge nearer it: |b| a c s.
    const orders = try takeOrders(&state);
    defer freeOrders(orders);
    try testing.expectEqual(@as(usize, 1), orders.len);
    try testing.expectEqualSlices(usize, &.{ 1, 0, 2, 3 }, orders[0]);
}

test "pane_stack_room: a featured side pane and the focused pane both stay on show" {
    var state = PaneStackState.init(testing.allocator);
    defer state.deinit();
    try noteRoom(&state, &.{ 1, 2 }, roomFor(2, 2));
    for ([_]Id{ 1, 2 }) |id| state.noteFocus(id);
    state.feature(3);
    const before = [_][]const Id{ &.{1}, &.{2} };
    const after = [_][]const Id{ &.{1}, &.{2}, &.{3} };
    try state.rowsDidChange(&.{&before}, &.{&after});
    try testing.expect(Pin.eql(state.pin(&.{ 1, 2, 3 }), Pin.fromShown(shownOf(&.{ 1, 2 }))));
}

test "pane_stack_room: a pane joining a row with room collapses nothing" {
    // Mac `aPaneJoiningARowWithRoomCollapsesNothing`.
    var state = PaneStackState.init(testing.allocator);
    defer state.deinit();
    try noteRoom(&state, &.{ 1, 2 }, roomFor(3, 2));
    state.noteFocus(1);
    const before = [_][]const Id{ &.{1}, &.{2} };
    const after = [_][]const Id{ &.{3}, &.{1}, &.{2} };
    try state.rowsDidChange(&.{&before}, &.{&after});
    try testing.expect(state.pin(&.{ 1, 2, 3 }) == null);
    try testing.expect(!state.sweeps.pending());
}

test "pane_stack_room: a row that did not fit before is left to the layout" {
    // Mac `aRowThatDidNotFitBeforeIsLeftToTheLayout`.
    var state = PaneStackState.init(testing.allocator);
    defer state.deinit();
    try noteRoom(&state, &.{ 1, 2, 3 }, roomFor(2, 3));
    state.noteFocus(1);
    const before = [_][]const Id{ &.{1}, &.{2}, &.{3} };
    const after = [_][]const Id{ &.{4}, &.{1}, &.{2}, &.{3} };
    try state.rowsDidChange(&.{&before}, &.{&after});
    try testing.expect(state.pin(&.{ 1, 2, 3, 4 }) == null);
}

test "pane_stack_room: a row never laid out has no room to make" {
    var state = PaneStackState.init(testing.allocator);
    defer state.deinit();
    state.noteFocus(1);
    const before = [_][]const Id{ &.{1}, &.{2} };
    const after = [_][]const Id{ &.{1}, &.{2}, &.{3} };
    try state.rowsDidChange(&.{&before}, &.{&after});
    try testing.expect(state.pin(&.{ 1, 2, 3 }) == null);
}

test "pane_stack_room: a collapsed row that fit what it showed makes room among its cards" {
    // a |b| c d collapsed with b a blade, room for three cards: e joins
    // beside d and the least recent card on show gives way.
    var state = PaneStackState.init(testing.allocator);
    defer state.deinit();
    const items = [_][]const Id{ &.{1}, &.{2}, &.{3}, &.{4} };
    try state.show(.{ .items = &items, .run = .{ .lo = 0, .hi = 3 } }, .{ .lo = 0, .hi = 3 }, shownOf(&.{1}), &.{ 1, 1, 1 });
    try noteRoom(&state, &.{ 1, 2, 3, 4 }, roomFor(3, 4));
    for ([_]Id{ 3, 1, 4 }) |id| state.noteFocus(id);
    const after = [_][]const Id{ &.{1}, &.{2}, &.{3}, &.{4}, &.{5} };
    try state.rowsDidChange(&.{&items}, &.{&after});
    // c (least recent of a, c, d on show) gives way; d keeps the caret.
    try testing.expect(Pin.eql(state.pin(&.{ 1, 2, 3, 4, 5 }), Pin.fromShown(shownOf(&.{ 0, 3, 4 }))));
}

test "pane_stack_room: a restore's half-built rows make no room, the whole tree is noted once" {
    // T4628: P beside one place of three tabs (s1, t2, t1) comes back as
    // P | s1, then s1 | t1, then s1 | t2 before the tabs are grouped.
    var held = PaneStackState.init(testing.allocator);
    defer held.deinit();
    var stepped = PaneStackState.init(testing.allocator);
    defer stepped.deinit();
    const two = [_][]const Id{ &.{1}, &.{2} };
    const three = [_][]const Id{ &.{1}, &.{2}, &.{3} };
    const four = [_][]const Id{ &.{1}, &.{2}, &.{4}, &.{3} };
    const whole = [_][]const Id{ &.{1}, &.{4} };

    held.building = true;
    for ([_]*PaneStackState{ &held, &stepped }) |state| {
        try state.noteRows(&.{&two});
        try noteRoom(state, &.{ 1, 2 }, roomFor(2, 2));
        for ([_]Id{ 1, 2 }) |id| state.noteFocus(id);
        try state.noteRows(&.{&three});
        try noteRoom(state, &.{ 1, 2, 3 }, roomFor(2, 3));
    }
    // Noted step by step, 1 gives way: the defect, and why the hold exists.
    try testing.expect(!stepped.pin(&.{ 1, 2, 3 }).?.shows(0));
    try testing.expect(held.pin(&.{ 1, 2, 3 }) == null);

    try held.noteRows(&.{&four});
    held.building = false;
    try held.noteRows(&.{&whole});
    try testing.expect(held.pin(&.{ 1, 4 }) == null);
    try testing.expect(!held.sweeps.pending());

    // Released, a pane the user opens makes room again.
    try noteRoom(&held, &.{ 1, 4 }, roomFor(2, 2));
    held.noteFocus(4);
    const opened = [_][]const Id{ &.{1}, &.{4}, &.{5} };
    try held.noteRows(&.{&opened});
    try testing.expect(!held.pin(&.{ 1, 4, 5 }).?.shows(0));
}
