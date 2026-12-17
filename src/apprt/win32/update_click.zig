//! What an Update click does, as data (T4415).
//!
//! A user reported that clicking Update while sessions were running "just sits
//! there": no dialog, no install, and not one line in the log. Two things made
//! that possible. The "Install and Restart" confirmation hung off the app's
//! FIRST window rather than the one clicked, and the dialog centers on its
//! owner - so with dozens of windows open, the first one minimized (its rect is
//! the -32000 parking spot) or on another monitor, the question opened where
//! nobody could see it, and the owner it disabled was not the window the user
//! was looking at. And every early exit on the click path returned without
//! logging, so the log could not tell any of this from a click that never
//! arrived.
//!
//! This file is the pure half of the fix: which window owns the dialog, and the
//! closed set of outcomes a click can have, each with the one `update-click:`
//! line the log carries. `app_update_check.offerUpdate` is the doing.

const std = @import("std");

/// One open window, as the owner choice sees it.
pub const Candidate = struct {
    /// The window the user is in (`window_active.isActive`).
    active: bool,
    /// Shown at all - a window parked by the close-undo grace is not.
    visible: bool,
    /// Minimized: its rect is the off-screen parking spot.
    iconic: bool,
};

/// The window the update dialog hangs off: the active one; else the first
/// window that is shown and not minimized; else the first shown one (which
/// the caller restores before the dialog centers on it); else the first.
/// Null only when there are no windows.
pub fn pickOwner(cands: []const Candidate) ?usize {
    if (cands.len == 0) return null;
    for (cands, 0..) |c, i| if (c.active and c.visible) return i;
    for (cands, 0..) |c, i| if (c.visible and !c.iconic) return i;
    for (cands, 0..) |c, i| if (c.visible) return i;
    return 0;
}

/// Every way an Update click ends. Each one is visible to the user and each
/// writes exactly one `update-click:` line.
pub const Outcome = enum {
    /// The "Install and Restart" confirmation opened.
    confirm_shown,
    /// A confirmation is already open; it was brought to the front.
    already_open,
    /// The package is still downloading; a balloon says so.
    downloading,
    /// The side-by-side install is already running; a balloon says so.
    installing,
    /// Nothing is known to install; a manual check runs and answers.
    check_instead,
    /// Consent given but no package is staged any more; a dialog says so.
    nothing_staged,

    pub fn text(self: Outcome) []const u8 {
        return switch (self) {
            .confirm_shown => "confirm shown",
            .already_open => "confirm already open; brought forward",
            .downloading => "still downloading; balloon shown",
            .installing => "install already running; balloon shown",
            .check_instead => "nothing to install yet; running a manual check",
            .nothing_staged => "no staged package; dialog shown",
        };
    }
};

/// What a click does, from the state the app holds when it lands. Pure: the
/// order of these checks IS the click's behavior, and the test below pins it.
pub const State = struct {
    have_version: bool,
    have_package: bool,
    prompt_open: bool,
    downloading: bool,
    installing: bool,
};

pub fn decide(s: State) Outcome {
    if (s.prompt_open) return .already_open;
    if (!s.have_version or !s.have_package) return .check_instead;
    if (s.downloading) return .downloading;
    if (s.installing) return .installing;
    return .confirm_shown;
}

test "pickOwner prefers the window the user is in" {
    const c = [_]Candidate{
        .{ .active = false, .visible = true, .iconic = false },
        .{ .active = true, .visible = true, .iconic = false },
    };
    try std.testing.expectEqual(@as(?usize, 1), pickOwner(&c));
}

test "pickOwner skips a minimized first window (the T4415 off-screen dialog)" {
    const c = [_]Candidate{
        .{ .active = false, .visible = true, .iconic = true },
        .{ .active = false, .visible = false, .iconic = false },
        .{ .active = false, .visible = true, .iconic = false },
    };
    try std.testing.expectEqual(@as(?usize, 2), pickOwner(&c));
}

test "pickOwner falls back to a shown minimized window, then the first, then null" {
    const min_only = [_]Candidate{
        .{ .active = false, .visible = false, .iconic = false },
        .{ .active = false, .visible = true, .iconic = true },
    };
    try std.testing.expectEqual(@as(?usize, 1), pickOwner(&min_only));
    const hidden = [_]Candidate{.{ .active = false, .visible = false, .iconic = false }};
    try std.testing.expectEqual(@as(?usize, 0), pickOwner(&hidden));
    try std.testing.expectEqual(@as(?usize, null), pickOwner(&.{}));
}

test "pickOwner ignores an active window that is hidden" {
    const c = [_]Candidate{
        .{ .active = true, .visible = false, .iconic = false },
        .{ .active = false, .visible = true, .iconic = false },
    };
    try std.testing.expectEqual(@as(?usize, 1), pickOwner(&c));
}

test "decide: a second click while the confirm is open never opens another" {
    try std.testing.expectEqual(Outcome.already_open, decide(.{
        .have_version = true,
        .have_package = true,
        .prompt_open = true,
        .downloading = false,
        .installing = false,
    }));
}

test "decide: every state ends in a named outcome" {
    const base: State = .{ .have_version = true, .have_package = true, .prompt_open = false, .downloading = false, .installing = false };
    try std.testing.expectEqual(Outcome.confirm_shown, decide(base));
    var s = base;
    s.have_version = false;
    try std.testing.expectEqual(Outcome.check_instead, decide(s));
    s = base;
    s.have_package = false;
    try std.testing.expectEqual(Outcome.check_instead, decide(s));
    s = base;
    s.downloading = true;
    try std.testing.expectEqual(Outcome.downloading, decide(s));
    s = base;
    s.installing = true;
    try std.testing.expectEqual(Outcome.installing, decide(s));
}

test "every outcome has log text" {
    inline for (std.meta.fields(Outcome)) |f| {
        const o: Outcome = @enumFromInt(f.value);
        try std.testing.expect(o.text().len > 0);
    }
}
