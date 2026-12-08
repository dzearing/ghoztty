//! The text `+read` tails, without formatting the whole scrollback first
//! (T3006, PA-M06).
//!
//! `+read --lines=N` answers the last N lines of the pane's whole screen. It
//! used to format ALL of it - every scrollback row, about 6 MB for a 50k-row
//! pane - on the UI thread under the renderer lock, and then keep 50 lines.
//! An agent polling a busy pane once a second churned hundreds of MB a
//! minute and stalled the window and the pane's renderer each time.
//!
//! This formats only a SUFFIX of the screen that `read_tail.tail` reads
//! exactly as it would read the whole dump:
//!
//! - The dump starts at a row that begins a line (not the continuation of a
//!   soft wrap) and holds text. The formatter's only state that crosses rows
//!   is the newlines it owes for the rows above, and a text row that begins
//!   a line pays those and resets the rest - so the dump from there is the
//!   whole dump with everything before that row cut off. (A blank row or a
//!   wrap continuation would carry blank-cell state the cut-off rows set.)
//! - It starts far enough up to hold more than N lines. A line can span many
//!   rows (soft wraps) and trailing blank rows print nothing, so the first
//!   guess can fall short; a short dump is widened and formatted again,
//!   until it holds the lines or reaches the top of the screen, where it IS
//!   the whole dump.
//!
//! Over `terminal.Screen` only, so the none lane tests it against the full
//! dump directly; `core_terminal.zig` calls it under the renderer lock.

const std = @import("std");
const Allocator = std.mem.Allocator;
const terminal = @import("../../terminal/main.zig");
const read_tail = @import("read_tail.zig");

/// Rows added to the first guess beyond `lines` + the active area, for a few
/// soft wraps among the last lines.
const first_guess_margin: usize = 64;

/// A suffix of the whole-screen plain-text dump (as laid out: unwrapped soft
/// wraps, no TUI reflow, untrimmed) for which `read_tail.tail(_, lines)`
/// equals `read_tail.tail(whole_dump, lines)`. `lines == 0` means everything,
/// as it does for `tail`. `active_rows` is the screen's visible row count:
/// the bottom of the screen is the active area, often mostly blank, so the
/// first guess reaches above it. Null when the screen has no bottom row.
pub fn dump(
    arena: Allocator,
    screen: *terminal.Screen,
    lines: usize,
    active_rows: usize,
) Allocator.Error!?[]const u8 {
    const pages = &screen.pages;
    const top = pages.getTopLeft(.screen);
    const bottom = pages.getBottomRight(.screen) orelse return null;
    if (lines == 0) return try format(arena, screen, top, bottom);

    var back: usize = lines +| active_rows +| first_guess_margin;
    while (true) {
        const start = lineStartAbove(top, bottom, back);
        const text = try format(arena, screen, start, bottom);
        if (start.node == top.node and start.y == top.y) return text;
        if (read_tail.holdsLines(text, lines)) return text;
        back *|= 4;
    }
}

/// The nearest row at or above `back` rows up from `bottom` that begins a
/// line and holds text, at column 0; `top` when there is none.
fn lineStartAbove(top: terminal.Pin, bottom: terminal.Pin, back: usize) terminal.Pin {
    var p = bottom.up(back) orelse return top;
    p.x = 0;
    while (true) {
        const row = p.rowAndCell().row;
        if (!row.wrap_continuation and terminal.Cell.hasTextAny(p.cells(.all))) return p;
        p = p.up(1) orelse return top;
    }
}

fn format(
    arena: Allocator,
    screen: *terminal.Screen,
    start: terminal.Pin,
    bottom: terminal.Pin,
) Allocator.Error![]const u8 {
    // The same options `Surface.dumpTextLocked(_, sel, false)` passes, which
    // is what `+read` formatted with before T3006.
    return try screen.selectionString(arena, .{
        .sel = terminal.Selection.init(start, bottom, false),
        .trim = false,
        .reflow = false,
    });
}

fn wholeDump(arena: Allocator, screen: *terminal.Screen) ![]const u8 {
    const pages = &screen.pages;
    return try format(arena, screen, pages.getTopLeft(.screen), pages.getBottomRight(.screen).?);
}

/// Every `lines` from 1 to `max_lines`: the bounded dump tails exactly like
/// the whole dump.
fn expectTailsMatch(screen: *terminal.Screen, active_rows: usize, max_lines: usize) !void {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const whole = try wholeDump(arena, screen);
    for (1..max_lines + 1) |n| {
        const part = (try dump(arena, screen, n, active_rows)).?;
        try std.testing.expectEqualStrings(read_tail.tail(whole, n), read_tail.tail(part, n));
    }
    // lines == 0 is "everything", as for `tail`.
    try std.testing.expectEqualStrings(whole, (try dump(arena, screen, 0, active_rows)).?);
}

test "screen_tail: plain lines tail exactly like the whole dump, from a short dump" {
    var s = try terminal.Screen.init(std.testing.allocator, .{ .cols = 10, .rows = 4, .max_scrollback = 1024 * 1024 });
    defer s.deinit();
    for (0..2000) |i| {
        var buf: [32]u8 = undefined;
        try s.testWriteString(try std.fmt.bufPrint(&buf, "line {d}\n", .{i}));
    }
    try expectTailsMatch(&s, 4, 40);

    // And the point of the task: +read's default 50 lines no longer formats
    // the 2000 rows above them.
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const whole = try wholeDump(arena, &s);
    const part = (try dump(arena, &s, 50, 4)).?;
    try std.testing.expect(part.len * 10 < whole.len);
}

test "screen_tail: soft-wrapped lines, blank lines and a blank active area" {
    var s = try terminal.Screen.init(std.testing.allocator, .{ .cols = 5, .rows = 6, .max_scrollback = 1024 * 1024 });
    defer s.deinit();
    for (0..300) |i| {
        var buf: [96]u8 = undefined;
        // Every few lines: one long enough to wrap many rows, a blank line,
        // and a line of trailing spaces (untrimmed dump keeps them).
        const text = switch (i % 5) {
            0 => try std.fmt.bufPrint(&buf, "wrap{d}-abcdefghijklmnopqrstuvwxyz0123456789\n", .{i}),
            1 => "\n",
            2 => try std.fmt.bufPrint(&buf, "sp{d}  \n", .{i}),
            3 => "\n\n\n",
            else => try std.fmt.bufPrint(&buf, "l{d}\n", .{i}),
        };
        try s.testWriteString(text);
    }
    // active_rows 0 forces the first guess short, so the widening runs.
    try expectTailsMatch(&s, 0, 60);
    try expectTailsMatch(&s, 6, 60);
}

test "screen_tail: one line wrapping across more rows than the first guess" {
    var s = try terminal.Screen.init(std.testing.allocator, .{ .cols = 4, .rows = 3, .max_scrollback = 1024 * 1024 });
    defer s.deinit();
    try s.testWriteString("head\n");
    for (0..2000) |_| try s.testWriteString("x");
    try s.testWriteString("\ntail");
    try expectTailsMatch(&s, 3, 5);
}

test "screen_tail: fewer lines than asked for is the whole dump" {
    var s = try terminal.Screen.init(std.testing.allocator, .{ .cols = 10, .rows = 5, .max_scrollback = 0 });
    defer s.deinit();
    try s.testWriteString("a\nb");
    try expectTailsMatch(&s, 5, 10);
}

test "screen_tail: an empty screen dumps empty" {
    var s = try terminal.Screen.init(std.testing.allocator, .{ .cols = 10, .rows = 5, .max_scrollback = 0 });
    defer s.deinit();
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    try std.testing.expectEqualStrings("", (try dump(arena_state.allocator(), &s, 50, 5)).?);
}
