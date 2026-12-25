//! Blades in the middle of a row ride the saved state additively (T4578,
//! Mac 9bc4487641 `BladeStaysMinimizedTests.midRowBladesRoundTripAdditively`):
//! a newer build writes them as `tucked`, a row saved without it (an older
//! build) has none, and an older build's reader - which knows only the run -
//! still reads a newer one and shows those panes. Lives beside
//! `pane_stack_state.zig` because that file is at its line ceiling.

const std = @import("std");
const testing = std.testing;
const layout = @import("pane_stack_layout.zig");
const pin_mod = @import("pane_stack_pin.zig");
const stack_state = @import("pane_stack_state.zig");
const session_layout = @import("session_layout.zig");

const Id = layout.Id;
const Pin = layout.Pin;
const PaneStackState = stack_state.PaneStackState;
const Persisted = stack_state.Persisted;

fn set(items: []const usize) pin_mod.Set {
    var s: pin_mod.Set = .initEmpty();
    for (items) |i| s.set(i);
    return s;
}

fn expectPin(state: *const PaneStackState, key: []const Id, want: ?Pin) !void {
    const got = state.pin(key);
    if (!Pin.eql(got, want)) {
        std.debug.print("pin for {any}: got {any}, want {any}\n", .{ key, got, want });
        return error.TestExpectedEqual;
    }
}

test "pane_stack_persist: mid-row blades round-trip additively" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();

    const old_ids = [_]Id{ 11, 12, 13, 14 };
    const old_items = [_][]const Id{ old_ids[0..1], old_ids[1..2], old_ids[2..3], old_ids[3..4] };
    var before = PaneStackState.init(testing.allocator);
    defer before.deinit();
    // The whole row's hull on show, its two middle panes blades.
    try before.show(.{ .items = &old_items, .run = .{ .lo = 0, .hi = 3 } }, .{ .lo = 0, .hi = 3 }, set(&.{ 1, 2 }), &.{ 500, 700 });
    try expectPin(&before, &old_ids, Pin.init(0, 4, set(&.{ 1, 2 })));

    const saved = (try before.persisted(a, &old_ids)).?;
    try testing.expectEqual(@as(usize, 1), saved.rows.len);
    try testing.expectEqualSlices(u32, &.{ 1, 2 }, saved.rows[0].tucked.?);
    const json = try std.json.Stringify.valueAlloc(a, saved, .{ .emit_null_optional_fields = false });

    // A relaunch: the same panes under new ids, read back from the bytes.
    const new_ids = [_]Id{ 51, 52, 53, 54 };
    const new_items = [_][]const Id{ new_ids[0..1], new_ids[1..2], new_ids[2..3], new_ids[3..4] };
    const back = try std.json.parseFromSliceLeaky(Persisted, a, json, .{ .ignore_unknown_fields = true });
    var after = PaneStackState.init(testing.allocator);
    defer after.deinit();
    try after.adopt(back, &new_ids);
    try expectPin(&after, &new_ids, Pin.init(0, 4, set(&.{ 1, 2 })));
    try testing.expect(try after.isMinimized(52, &.{&new_items}));
    try testing.expect(try after.isMinimized(53, &.{&new_items}));
    try testing.expect(!try after.isMinimized(51, &.{&new_items}));
    try testing.expect(!try after.isMinimized(54, &.{&new_items}));
    // Nothing changed, so nothing to re-save; and the blades are part of what
    // the fingerprint sees (a row that lost them re-saves).
    var plain = PaneStackState.init(testing.allocator);
    defer plain.deinit();
    try plain.show(.{ .items = &new_items, .run = .{ .lo = 0, .hi = 2 } }, .{ .lo = 0, .hi = 2 }, set(&.{1}), &.{ 1, 1 });
    try testing.expect(plain.collapseStamp() != after.collapseStamp());

    // What an older build reads it with: no `tucked`, so it shows the hull.
    const OlderRow = struct { leaves: []const u32, start: u32, count: u32, shares: ?[]const f64 = null };
    const Older = struct { rows: []const OlderRow, recency: []const u32 = &.{} };
    const older = try std.json.parseFromSliceLeaky(Older, a, json, .{ .ignore_unknown_fields = true });
    try testing.expectEqual(@as(u32, 0), older.rows[0].start);
    try testing.expectEqual(@as(u32, 4), older.rows[0].count);

    // A row an older build saved: no blades between.
    const from_older_json =
        \\{"rows":[{"leaves":[0,1,2,3],"start":0,"count":3}],"recency":[0]}
    ;
    const from_older = try std.json.parseFromSliceLeaky(Persisted, a, from_older_json, .{ .ignore_unknown_fields = true });
    try testing.expect(from_older.rows[0].tucked == null);
    var adopted = PaneStackState.init(testing.allocator);
    defer adopted.deinit();
    try adopted.adopt(from_older, &new_ids);
    try expectPin(&adopted, &new_ids, .{ .start = 0, .count = 3 });
}

test "pane_stack_persist: a row without blades writes no tucked field" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const ids = [_]Id{ 1, 2, 3 };
    const items = [_][]const Id{ ids[0..1], ids[1..2], ids[2..3] };
    var state = PaneStackState.init(testing.allocator);
    defer state.deinit();
    try state.show(.{ .items = &items, .run = .{ .lo = 1, .hi = 2 } }, .{ .lo = 1, .hi = 2 }, .initEmpty(), &.{ 1, 1 });
    const saved = (try state.persisted(a, &ids)).?;
    try testing.expect(saved.rows[0].tucked == null);
    const json = try std.json.Stringify.valueAlloc(a, saved, .{ .emit_null_optional_fields = false });
    try testing.expect(std.mem.indexOf(u8, json, "tucked") == null);
}

test "pane_stack_persist: blades out of range or on the hull's ends are dropped" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const ids = [_]Id{ 1, 2, 3, 4 };
    const text =
        \\{"rows":[{"leaves":[0,1,2,3],"start":0,"count":4,"tucked":[0,2,99,4000000]}]}
    ;
    const p = try std.json.parseFromSliceLeaky(Persisted, a, text, .{ .ignore_unknown_fields = true });
    var state = PaneStackState.init(testing.allocator);
    defer state.deinit();
    try state.adopt(p, &ids);
    // The hull's ends are always on show; only the blade strictly inside stays.
    try expectPin(&state, &ids, Pin.init(0, 4, set(&.{2})));
}

test "pane_stack_persist: the session-layout manifest carries a row's blades" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const rows = [_]session_layout.PaneStack.Collapse{.{ .leaves = &.{ 0, 1, 2, 3 }, .start = 0, .count = 4, .tucked = &.{ 1, 2 } }};
    const ps: session_layout.PaneStack = .{ .rows = &rows, .recency = &.{0} };
    const json = try std.json.Stringify.valueAlloc(a, ps, .{ .emit_null_optional_fields = false });
    const back = try std.json.parseFromSliceLeaky(session_layout.PaneStack, a, json, .{ .ignore_unknown_fields = true });
    try testing.expectEqualSlices(u32, &.{ 1, 2 }, back.rows[0].tucked.?);
}
