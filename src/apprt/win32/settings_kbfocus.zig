//! The Settings window's keyboard focus walk (T2678) - the pure half.
//!
//! The window draws its own controls and records each one's rectangle as it
//! paints (`SettingsWindow.Hit`), so there is no child window for Tab to walk.
//! Mac's SwiftUI form gives Tab through every field, the doc button, Reset and
//! each chip's remove button for free; this is the Windows-native equivalent:
//! Tab and Shift+Tab step through the painted controls in reading order (top to
//! bottom, left to right within a line), and when the walk runs off the
//! painted part of the list the window scrolls and asks again.
//!
//! No OS imports, so it is unit tested in every app-runtime lane.
const std = @import("std");

pub const Box = struct {
    x: i32,
    y: i32,
    w: i32,
    h: i32,

    fn cy(self: Box) i32 {
        return self.y + @divTrunc(self.h, 2);
    }
};

/// What one step of the walk answers.
pub const Step = union(enum) {
    /// Focus the stop at this position in the reading order.
    stop: usize,
    /// Nothing further this way: focus goes back to the Search box.
    search,
    /// The next stop is not painted yet: scroll this way and ask again.
    scroll,
};

/// Sort `order` (indices into `boxes`, filled here) into reading order: by
/// vertical centre, and left to right among boxes whose centres sit within
/// `line_tol` px of each other (a row's label, info, Reset and field share a
/// line even though their heights differ).
pub fn readingOrder(boxes: []const Box, order: []usize, line_tol: i32) void {
    std.debug.assert(order.len == boxes.len);
    for (order, 0..) |*o, i| o.* = i;
    // By centre first, then group into lines in one pass, so the line test
    // is anchored on each line's first box and cannot chain down the page.
    std.sort.insertion(usize, order, boxes, byCentre);
    if (boxes.len > max_stops) return;
    var line_of_buf: [max_stops]i32 = undefined;
    const line_of = line_of_buf[0..boxes.len];
    var line: i32 = 0;
    var line_cy: i32 = 0;
    for (order, 0..) |idx, pos| {
        const c = boxes[idx].cy();
        if (pos == 0) line_cy = c else if (c - line_cy > line_tol) {
            line += 1;
            line_cy = c;
        }
        line_of[idx] = line;
    }
    const Ctx = struct { boxes: []const Box, line_of: []const i32 };
    std.sort.insertion(usize, order, Ctx{ .boxes = boxes, .line_of = line_of }, struct {
        fn lt(ctx: Ctx, a: usize, b: usize) bool {
            if (ctx.line_of[a] != ctx.line_of[b]) return ctx.line_of[a] < ctx.line_of[b];
            return ctx.boxes[a].x < ctx.boxes[b].x;
        }
    }.lt);
}

/// More stops than this are left in centre order (no line grouping) - far
/// beyond any page the window lays out, which paints ~60 controls at most.
pub const max_stops = 1024;

fn byCentre(boxes: []const Box, a: usize, b: usize) bool {
    return boxes[a].cy() < boxes[b].cy();
}

/// One Tab (`forward`) or Shift+Tab from `current` - its position in the
/// reading order, or null when focus is on the Search box or the focused
/// control is no longer painted. `anchor_cy` is where the focused control's
/// centre is now (in the same coordinates as `boxes`), used when `current` is
/// null but a control had focus: the walk carries on from that point instead
/// of restarting at the top. `more` says whether the list can scroll further
/// in the walk's direction.
pub fn step(boxes: []const Box, order: []const usize, current: ?usize, anchor_cy: ?i32, forward: bool, more: bool) Step {
    if (current) |pos| {
        if (forward) {
            if (pos + 1 < order.len) return .{ .stop = pos + 1 };
        } else if (pos > 0) return .{ .stop = pos - 1 };
        return if (more) .scroll else .search;
    }
    if (anchor_cy) |a| {
        if (forward) {
            for (order, 0..) |idx, pos| if (boxes[idx].cy() > a) return .{ .stop = pos };
        } else {
            var pos = order.len;
            while (pos > 0) {
                pos -= 1;
                if (boxes[order[pos]].cy() < a) return .{ .stop = pos };
            }
        }
        return if (more) .scroll else .search;
    }
    // From the Search box: Tab enters the list at its first painted control,
    // Shift+Tab at its last.
    if (order.len == 0) return if (more and forward) .scroll else .search;
    return .{ .stop = if (forward) 0 else order.len - 1 };
}

/// How far to scroll so `b` sits inside the viewport `[top, bottom)` with
/// `pad` px to spare; 0 when it already does. Positive scrolls down.
pub fn intoView(b: Box, top: i32, bottom: i32, pad: i32) i32 {
    if (b.y < top + pad) return b.y - (top + pad);
    if (b.y + b.h > bottom - pad) {
        const down = b.y + b.h - (bottom - pad);
        // A box taller than the viewport keeps its top in view.
        return @min(down, b.y - (top + pad));
    }
    return 0;
}

const testing = std.testing;

fn orderOf(boxes: []const Box) [8]usize {
    var o: [8]usize = undefined;
    readingOrder(boxes, o[0..boxes.len], 4);
    return o;
}

test "reading order: a row's controls left to right, then the next row" {
    // Row 1: field (tall, x=300), info (x=120), reset (x=140) on one line;
    // row 2's info sits 40 px lower.
    const boxes = [_]Box{
        .{ .x = 300, .y = 10, .w = 200, .h = 28 }, // 0 field  cy 24
        .{ .x = 120, .y = 14, .w = 20, .h = 20 }, // 1 info   cy 24
        .{ .x = 140, .y = 13, .w = 20, .h = 20 }, // 2 reset  cy 23
        .{ .x = 120, .y = 54, .w = 20, .h = 20 }, // 3 row 2 info
    };
    const o = orderOf(&boxes);
    try testing.expectEqualSlices(usize, &.{ 1, 2, 0, 3 }, o[0..4]);
}

test "reading order: a line is anchored on its first box, so it cannot chain" {
    // Centres 10, 13, 16: within 4 of the next but 16 is 6 from the first,
    // so 16 starts a new line even though it is left of the others.
    const boxes = [_]Box{
        .{ .x = 50, .y = 0, .w = 10, .h = 20 }, // cy 10
        .{ .x = 60, .y = 3, .w = 10, .h = 20 }, // cy 13
        .{ .x = 0, .y = 6, .w = 10, .h = 20 }, // cy 16 -> line 2
    };
    const o = orderOf(&boxes);
    try testing.expectEqualSlices(usize, &.{ 0, 1, 2 }, o[0..3]);
}

test "step: forward and back through the order, Search at the ends" {
    const boxes = [_]Box{
        .{ .x = 0, .y = 0, .w = 10, .h = 10 },
        .{ .x = 0, .y = 40, .w = 10, .h = 10 },
    };
    const o = [_]usize{ 0, 1 };
    try testing.expectEqual(Step{ .stop = 0 }, step(&boxes, &o, null, null, true, false));
    try testing.expectEqual(Step{ .stop = 1 }, step(&boxes, &o, null, null, false, false));
    try testing.expectEqual(Step{ .stop = 1 }, step(&boxes, &o, 0, null, true, false));
    try testing.expectEqual(Step{ .stop = 0 }, step(&boxes, &o, 1, null, false, false));
    try testing.expectEqual(Step.search, step(&boxes, &o, 1, null, true, false));
    try testing.expectEqual(Step.search, step(&boxes, &o, 0, null, false, false));
}

test "step: off the painted end with more list asks to scroll" {
    const boxes = [_]Box{.{ .x = 0, .y = 0, .w = 10, .h = 10 }};
    const o = [_]usize{0};
    try testing.expectEqual(Step.scroll, step(&boxes, &o, 0, null, true, true));
    try testing.expectEqual(Step.scroll, step(&boxes, &o, 0, null, false, true));
    // Nothing painted at all (a page of headers) still scrolls forward.
    try testing.expectEqual(Step.scroll, step(&boxes, o[0..0], null, null, true, true));
}

test "step: a control that vanished (Reset after a reset) continues from its place" {
    const boxes = [_]Box{
        .{ .x = 0, .y = 0, .w = 10, .h = 10 }, // cy 5
        .{ .x = 0, .y = 40, .w = 10, .h = 10 }, // cy 45
        .{ .x = 0, .y = 80, .w = 10, .h = 10 }, // cy 85
    };
    const o = [_]usize{ 0, 1, 2 };
    try testing.expectEqual(Step{ .stop = 2 }, step(&boxes, &o, null, 60, true, false));
    try testing.expectEqual(Step{ .stop = 1 }, step(&boxes, &o, null, 60, false, false));
    try testing.expectEqual(Step.scroll, step(&boxes, &o, null, 90, true, true));
    try testing.expectEqual(Step.search, step(&boxes, &o, null, 0, false, false));
}

test "intoView: scrolls the least that shows the box with its pad" {
    try testing.expectEqual(@as(i32, 0), intoView(.{ .x = 0, .y = 50, .w = 1, .h = 20 }, 0, 100, 8));
    try testing.expectEqual(@as(i32, -13), intoView(.{ .x = 0, .y = -5, .w = 1, .h = 20 }, 0, 100, 8));
    try testing.expectEqual(@as(i32, 18), intoView(.{ .x = 0, .y = 90, .w = 1, .h = 20 }, 0, 100, 8));
    // Taller than the view: its top lands at the pad.
    try testing.expectEqual(@as(i32, 192), intoView(.{ .x = 0, .y = 200, .w = 1, .h = 300 }, 0, 100, 8));
}
