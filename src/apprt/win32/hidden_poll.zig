//! Pure logic for a poll that pauses while nobody can see it (T2913, port of
//! Mac 68a8344f0 `ViewerView.startWatchingDiff` / `catchUpDiffIfShown`). No
//! OS imports, so its unit tests run in every app-runtime lane.
//!
//! A `git-status:` viewer pane re-runs git every two seconds to follow the
//! working tree. In a window that is minimized or covered, or a tab nobody is
//! looking at, that is a process spawn every two seconds whose answer nobody
//! can read. So a tick that lands while the pane is hidden is SKIPPED and
//! remembered, and the pane asks once - straight away - when it shows again,
//! so what was changed meanwhile is on screen the moment it is, not one
//! interval later.
//!
//! Since T3049 the timer itself stops while the pane is hidden - a skipped
//! tick still woke the app every two seconds to decide to do nothing - so
//! the debt is also measured in time: a pane hidden for at least one poll
//! interval owes the catch-up even though no tick ever landed to record it.
//!
//! Animated images need nothing from here: the viewer draws them in WebView2,
//! and a hidden pane's controller is told `IsVisible = false`, which stops the
//! page producing frames - a GIF holds its frame and goes on when shown.

const std = @import("std");

pub const Gate = struct {
    /// A tick was skipped while hidden: the pane owes one catch-up.
    missed: bool = false,
    /// When the poll was stopped for a hide (T3049), or null while it runs.
    hidden_at_ms: ?i64 = null,

    /// The poll timer fired. True means ask now; false means the pane is
    /// hidden and the tick was skipped (and remembered). With the timer
    /// stopped on hide this is the safety net for a tick already in flight.
    pub fn tick(self: *Gate, shown: bool) bool {
        if (!shown) {
            self.missed = true;
            return false;
        }
        self.missed = false;
        return true;
    }

    /// The pane was hidden and its poll timer stopped (T3049). The first hide
    /// is the one that counts: a second hide report does not restart the clock.
    pub fn hide(self: *Gate, now_ms: i64) void {
        if (self.hidden_at_ms == null) self.hidden_at_ms = now_ms;
    }

    /// The pane was shown. True means it should ask once now: it skipped a
    /// tick, or it was hidden for at least one poll interval, which is a tick
    /// the stopped timer never got to skip. A shorter hide owes nothing - the
    /// re-armed timer asks within an interval anyway. The debt is paid either
    /// way.
    pub fn reveal(self: *Gate, now_ms: i64, interval_ms: u32) bool {
        const since = self.hidden_at_ms;
        self.hidden_at_ms = null;
        const owed = self.missed or
            (if (since) |t| now_ms - t >= @as(i64, interval_ms) else false);
        self.missed = false;
        return owed;
    }

    /// The pane stopped polling (navigated away, or to a fixed diff): a debt
    /// from the old location must not fire a catch-up for the new one.
    pub fn reset(self: *Gate) void {
        self.missed = false;
        self.hidden_at_ms = null;
    }
};

const testing = std.testing;

test "hidden_poll: a shown pane polls on every tick and owes nothing" {
    var g: Gate = .{};
    try testing.expect(g.tick(true));
    try testing.expect(g.tick(true));
    try testing.expect(!g.reveal(0, 2000));
}

test "hidden_poll: a hidden pane skips its ticks and catches up once when shown" {
    var g: Gate = .{};
    try testing.expect(!g.tick(false));
    try testing.expect(!g.tick(false));
    try testing.expect(!g.tick(false));
    // One catch-up, however many ticks were skipped.
    try testing.expect(g.reveal(0, 2000));
    try testing.expect(!g.reveal(0, 2000));
}

test "hidden_poll: a reveal with no skipped tick asks nothing" {
    // Hidden and shown again between two ticks: nothing was missed, so the
    // reveal must not spend a git run the next tick is about to spend anyway.
    var g: Gate = .{};
    try testing.expect(g.tick(true));
    try testing.expect(!g.reveal(0, 2000));
}

test "hidden_poll: a shown tick pays a debt the reveal never collected" {
    var g: Gate = .{};
    try testing.expect(!g.tick(false));
    try testing.expect(g.tick(true));
    try testing.expect(!g.reveal(0, 2000));
}

test "hidden_poll: reset drops a debt from a location the pane left" {
    var g: Gate = .{};
    try testing.expect(!g.tick(false));
    g.reset();
    try testing.expect(!g.reveal(0, 2000));
}

test "hidden_poll: a stopped timer still owes the catch-up after a full interval hidden" {
    // T3049: the hidden pane's timer is killed, so no tick lands to be
    // skipped - the time hidden is what says a change may have been missed.
    var g: Gate = .{};
    g.hide(1_000);
    try testing.expect(g.reveal(3_000, 2000));
    try testing.expect(!g.reveal(9_000, 2000));
}

test "hidden_poll: a hide shorter than the interval owes nothing" {
    var g: Gate = .{};
    g.hide(1_000);
    try testing.expect(!g.reveal(2_999, 2000));
}

test "hidden_poll: a repeated hide keeps the first moment" {
    var g: Gate = .{};
    g.hide(1_000);
    g.hide(2_900);
    try testing.expect(g.reveal(3_000, 2000));
}

test "hidden_poll: reset drops a hide clock from a location the pane left" {
    var g: Gate = .{};
    g.hide(0);
    g.reset();
    try testing.expect(!g.reveal(60_000, 2000));
}
