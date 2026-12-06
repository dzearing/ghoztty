//! When the GUI thread counts as hung (T4104): the pure half of the Windows
//! freeze watchdog (`apprt/win32/hang_watchdog.zig`).
//!
//! The watchdog probes the GUI thread on a timer by sending it a message and
//! waiting a bounded time for the answer - the same question Windows asks
//! before it paints "(Not Responding)" over a window. This decides, from the
//! sequence of answers, when one episode of not answering has lasted long
//! enough to be worth a report, and makes sure one episode is one report: a
//! thread stuck for ten minutes is one hang, not three hundred.
//!
//! An episode ends the moment the thread answers again. A later episode in
//! the same process is reported again, because it may be a different hang.

const std = @import("std");

/// How long the GUI thread must go without answering before it is a hang.
/// Shorter than the dev box's external freeze watchdog (15 s,
/// `scripts\watchdog-ghoztty-windows.ps1`), so the report is written before
/// that one kills the process; longer than anything the app does on purpose
/// with its message loop stopped.
pub const default_threshold_ms: u64 = 10_000;

pub const Event = union(enum) {
    /// Nothing worth saying.
    none,
    /// The thread has not answered for `hung_ms`: write the report.
    hang: u64,
    /// The thread answered again after an episode that was reported, having
    /// been stuck for this long in total.
    recovered: u64,
};

pub const Detector = struct {
    threshold_ms: u64 = default_threshold_ms,
    /// When the current episode's first unanswered probe was sent.
    hung_since: ?u64 = null,
    /// Whether the current episode has been reported.
    reported: bool = false,

    /// One probe's outcome: sent at `sent_ms`, finished (answered or timed
    /// out) at `done_ms`, on any monotonic millisecond clock.
    pub fn observe(self: *Detector, answered: bool, sent_ms: u64, done_ms: u64) Event {
        if (answered) {
            const since = self.hung_since orelse return .none;
            const was_reported = self.reported;
            self.hung_since = null;
            self.reported = false;
            return if (was_reported) .{ .recovered = done_ms -| since } else .none;
        }
        const since = self.hung_since orelse s: {
            self.hung_since = sent_ms;
            break :s sent_ms;
        };
        const hung = done_ms -| since;
        if (!self.reported and hung >= self.threshold_ms) {
            self.reported = true;
            return .{ .hang = hung };
        }
        return .none;
    }
};

const testing = std.testing;

test "T4104 a thread that keeps answering is never a hang" {
    var d: Detector = .{};
    var t: u64 = 0;
    while (t < 60_000) : (t += 1_000) try testing.expectEqual(Event.none, d.observe(true, t, t + 5));
}

test "T4104 one long episode is reported once, after the threshold, then recovers" {
    var d: Detector = .{ .threshold_ms = 10_000 };
    // Probes time out after 2 s, one a second apart.
    var t: u64 = 1_000;
    var reports: u32 = 0;
    var reported_at: u64 = 0;
    while (t < 40_000) : (t += 3_000) {
        switch (d.observe(false, t, t + 2_000)) {
            .hang => |ms| {
                reports += 1;
                reported_at = t + 2_000;
                try testing.expect(ms >= 10_000);
            },
            .none => {},
            .recovered => return error.TestUnexpectedResult,
        }
    }
    try testing.expectEqual(@as(u32, 1), reports);
    // The first probe was sent at 1 s: not before 11 s.
    try testing.expect(reported_at >= 11_000 and reported_at <= 14_000);
    switch (d.observe(true, 40_000, 40_010)) {
        .recovered => |ms| try testing.expectEqual(@as(u64, 39_010), ms),
        else => return error.TestUnexpectedResult,
    }
}

test "T4104 a stall shorter than the threshold is not reported, and its recovery is silent" {
    var d: Detector = .{ .threshold_ms = 10_000 };
    try testing.expectEqual(Event.none, d.observe(false, 0, 2_000));
    try testing.expectEqual(Event.none, d.observe(false, 3_000, 5_000));
    try testing.expectEqual(Event.none, d.observe(true, 6_000, 6_001));
    // The next stall starts its own clock.
    try testing.expectEqual(Event.none, d.observe(false, 20_000, 22_000));
    try testing.expectEqual(Event.none, d.observe(false, 23_000, 25_000));
}

test "T4104 a second episode in the same process is reported again" {
    var d: Detector = .{ .threshold_ms = 4_000 };
    try testing.expectEqual(Event.none, d.observe(false, 0, 2_000));
    try testing.expect(d.observe(false, 2_000, 4_000) == .hang);
    try testing.expect(d.observe(true, 5_000, 5_001) == .recovered);
    try testing.expectEqual(Event.none, d.observe(false, 10_000, 12_000));
    try testing.expect(d.observe(false, 12_000, 14_000) == .hang);
}
