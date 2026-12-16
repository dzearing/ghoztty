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
//! - `split` (T3973, 2026-12-15): what `moves` still leaves. The desk target
//!   composes UNDER the pane child windows and the card target OVER them, so
//!   wherever a card's window and its visual disagree the window's own GDI
//!   pixels show - its erase in the config background (`#282c34` on the film,
//!   not the card's colour). A window move reaches the screen a compose
//!   before the composition commit, so a card growing toward the bar showed
//!   that strip over the old bar for a frame (t3973l 279). `split` keeps
//!   every window inside its visual at every compose: the moves that only
//!   shrink a window go first (each stays under its old, larger visual), the
//!   growing cards' visuals are placed at their new rects, the desk and those
//!   visuals commit and DWM takes them, and only then do the growing windows
//!   move - into visuals that already cover them.
//!
//! `0` or `off`: off - the pass places the cards with no hold.
//!
//! Unset or empty is `split` (2026-12-16 night film t3973m, ReleaseFast of
//! ac83cada60, bars2.py bar-less frames: `split` 1 of 328, and that one is
//! the fold release's drag-bar to hover-bar frame with nothing moving, a
//! separate defect; `moves` read 4-5 on the same build's earlier nights,
//! t3973h 4 of 323 and t3973l 5 of 322, every miss an unfold step). Before
//! that it was `moves` (2026-12-15 night A/B: no hold 20 of 323, `moves` 4
//! of 316, `desk` 25 of 377). `desk` loses because the new desk under the
//! old cards is the same blink mirrored. `moves` and `desk` stay reachable
//! through the knob, and `0` turns the hold off.

const std = @import("std");

pub const env_knob = "GHOZTTY_GRIP_FRAME_HOLD";

pub const Mode = enum {
    off,
    moves,
    desk,
    split,

    pub fn holds(self: Mode) bool {
        return self != .off;
    }
};

/// A window rect in its parent's client pixels, `right`/`bottom` exclusive.
pub const Rect = struct { left: i32, top: i32, right: i32, bottom: i32 };

/// Whether moving a window from `old` to `new` puts any of it outside `old`
/// (`split`'s second phase), so it must wait until its visual covers the new
/// rect. A move that only shrinks the window, from any side, stays inside
/// its old visual and goes first. An empty `new` never grows.
pub fn growsOutOf(old: Rect, new: Rect) bool {
    if (new.right <= new.left or new.bottom <= new.top) return false;
    return new.left < old.left or new.top < old.top or
        new.right > old.right or new.bottom > old.bottom;
}

/// The order every grip drag uses unless the knob says otherwise.
pub const default_mode: Mode = .split;

/// The mode a knob value names. Unset, empty or unrecognised is the
/// default (`split`), so a typo keeps the shipped behaviour; only `0` or
/// `off` turns the hold off.
pub fn parse(raw: ?[]const u8) Mode {
    const v = std.mem.trim(u8, raw orelse return default_mode, " \t\r\n");
    if (v.len == 0) return default_mode;
    if (std.ascii.eqlIgnoreCase(v, "0") or std.ascii.eqlIgnoreCase(v, "off")) return .off;
    if (std.ascii.eqlIgnoreCase(v, "1") or std.ascii.eqlIgnoreCase(v, "moves")) return .moves;
    if (std.ascii.eqlIgnoreCase(v, "desk")) return .desk;
    if (std.ascii.eqlIgnoreCase(v, "split")) return .split;
    return default_mode;
}

test "grip frame hold: split names the shrink-commit-grow order" {
    try std.testing.expectEqual(Mode.split, parse("split"));
    try std.testing.expectEqual(Mode.split, parse(" SPLIT\r\n"));
    try std.testing.expect(parse("split").holds());
}

test "grip frame hold: a card growing toward the bar grows out of its old rect" {
    // t3973l's unfold step: the right card moves 19 px left and widens.
    const old: Rect = .{ .left = 1300, .top = 92, .right = 1800, .bottom = 900 };
    try std.testing.expect(growsOutOf(old, .{ .left = 1281, .top = 92, .right = 1800, .bottom = 900 }));
    // Wider to the right, or taller, grows too.
    try std.testing.expect(growsOutOf(old, .{ .left = 1300, .top = 92, .right = 1819, .bottom = 900 }));
    try std.testing.expect(growsOutOf(old, .{ .left = 1300, .top = 80, .right = 1800, .bottom = 900 }));
    // A same-size slide leaves its old rect as well.
    try std.testing.expect(growsOutOf(old, .{ .left = 1299, .top = 92, .right = 1799, .bottom = 900 }));
}

test "grip frame hold: a shrinking or unmoved card stays inside its old rect" {
    // The left card of the same step loses 19 px on its right.
    const old: Rect = .{ .left = 100, .top = 92, .right = 1281, .bottom = 900 };
    try std.testing.expect(!growsOutOf(old, .{ .left = 100, .top = 92, .right = 1262, .bottom = 900 }));
    try std.testing.expect(!growsOutOf(old, .{ .left = 119, .top = 100, .right = 1281, .bottom = 880 }));
    try std.testing.expect(!growsOutOf(old, old));
    // An empty rect has nothing to show.
    try std.testing.expect(!growsOutOf(old, .{ .left = 2000, .top = 0, .right = 2000, .bottom = 10 }));
}

test "grip frame hold: unset and empty are the default, split" {
    try std.testing.expectEqual(Mode.split, default_mode);
    try std.testing.expectEqual(Mode.split, parse(null));
    try std.testing.expectEqual(Mode.split, parse(""));
    try std.testing.expectEqual(Mode.split, parse("  "));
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
