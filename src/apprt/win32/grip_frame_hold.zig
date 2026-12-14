//! T3973: the grip-drag frame hold's mode, read from
//! `GHOZTTY_GRIP_FRAME_HOLD`. std only, so the none lane tests it.
//!
//! A stack grip drag (a blade fold or unfold) moves the terminal cards with
//! `EndDeferWindowPos` and commits the desk (headers, rims, the divider bar)
//! on the window's composition visual. The night film of 2026-12-14 showed
//! that commit landing one compose after the card moves on 14 of 15 bad
//! frames: the old desk under the new cards, so the bar blinks out. The hold
//! keeps the card moves and the desk commit to the end of the pass and makes
//! them together, in one of two orders, so one build films both:
//!
//! - `moves` (`1` too): the cards move, then the desk commits at once -
//!   T4300's divider-drag order, extended to terminal cards.
//! - `desk`: the desk commits, the UI thread waits for DWM to take it
//!   (`WaitForCommitCompletion`), then the cards move. A compose between the
//!   two shows the new desk under the old cards instead.
//!
//! Unset, empty or `0`: off - the pass places the cards as it always did.

const std = @import("std");

pub const env_knob = "GHOZTTY_GRIP_FRAME_HOLD";

pub const Mode = enum {
    off,
    moves,
    desk,

    pub fn holds(self: Mode) bool {
        return self != .off;
    }
};

/// The mode a knob value names. Anything unrecognised is `off`, so a typo
/// films today's behaviour rather than a guess.
pub fn parse(raw: ?[]const u8) Mode {
    const v = std.mem.trim(u8, raw orelse return .off, " \t\r\n");
    if (v.len == 0) return .off;
    if (std.ascii.eqlIgnoreCase(v, "1") or std.ascii.eqlIgnoreCase(v, "moves")) return .moves;
    if (std.ascii.eqlIgnoreCase(v, "desk")) return .desk;
    return .off;
}

test "grip frame hold: unset, empty and 0 are off" {
    try std.testing.expectEqual(Mode.off, parse(null));
    try std.testing.expectEqual(Mode.off, parse(""));
    try std.testing.expectEqual(Mode.off, parse("  "));
    try std.testing.expectEqual(Mode.off, parse("0"));
    try std.testing.expect(!parse("0").holds());
}

test "grip frame hold: 1 and moves name the moves-first order" {
    try std.testing.expectEqual(Mode.moves, parse("1"));
    try std.testing.expectEqual(Mode.moves, parse("moves"));
    try std.testing.expectEqual(Mode.moves, parse(" MOVES\r\n"));
    try std.testing.expect(parse("moves").holds());
}

test "grip frame hold: desk names the desk-first order" {
    try std.testing.expectEqual(Mode.desk, parse("desk"));
    try std.testing.expectEqual(Mode.desk, parse("Desk"));
    try std.testing.expect(parse("desk").holds());
}

test "grip frame hold: an unknown value is off, never a guess" {
    try std.testing.expectEqual(Mode.off, parse("2"));
    try std.testing.expectEqual(Mode.off, parse("yes"));
    try std.testing.expectEqual(Mode.off, parse("desk-first"));
}
