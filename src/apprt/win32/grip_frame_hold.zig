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
//! `0` or `off`: off - the pass places the cards with no hold.
//!
//! Unset or empty is `moves` (2026-12-15 night A/B on one ReleaseFast
//! build, bars2.py bar-less frames: no hold 20 of 323, `moves` 4 of 316,
//! `desk` 25 of 377). `desk` loses because the new desk under the old cards
//! is the same blink mirrored; `moves` keeps the cards and the desk in one
//! compose on all but the odd step.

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

/// The order every grip drag uses unless the knob says otherwise.
pub const default_mode: Mode = .moves;

/// The mode a knob value names. Unset, empty or unrecognised is the
/// default (`moves`), so a typo keeps the shipped behaviour; only `0` or
/// `off` turns the hold off.
pub fn parse(raw: ?[]const u8) Mode {
    const v = std.mem.trim(u8, raw orelse return default_mode, " \t\r\n");
    if (v.len == 0) return default_mode;
    if (std.ascii.eqlIgnoreCase(v, "0") or std.ascii.eqlIgnoreCase(v, "off")) return .off;
    if (std.ascii.eqlIgnoreCase(v, "1") or std.ascii.eqlIgnoreCase(v, "moves")) return .moves;
    if (std.ascii.eqlIgnoreCase(v, "desk")) return .desk;
    return default_mode;
}

test "grip frame hold: unset and empty are the default, moves" {
    try std.testing.expectEqual(Mode.moves, default_mode);
    try std.testing.expectEqual(Mode.moves, parse(null));
    try std.testing.expectEqual(Mode.moves, parse(""));
    try std.testing.expectEqual(Mode.moves, parse("  "));
    try std.testing.expect(parse(null).holds());
}

test "grip frame hold: 0 and off turn the hold off" {
    try std.testing.expectEqual(Mode.off, parse("0"));
    try std.testing.expectEqual(Mode.off, parse("off"));
    try std.testing.expectEqual(Mode.off, parse(" OFF\r\n"));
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

test "grip frame hold: an unknown value is the default, never a guess" {
    try std.testing.expectEqual(default_mode, parse("2"));
    try std.testing.expectEqual(default_mode, parse("yes"));
    try std.testing.expectEqual(default_mode, parse("desk-first"));
}
