//! T4511: a diagnostic for the held grow's lagging scene. std only, so the
//! none lane tests it.
//!
//! On a bad grow frame the window frame has taken its new width while the
//! whole composed scene (desk, page, terminal) is still drawn at the old one,
//! and two release-timing fixes that moved WHEN the step releases did not
//! change how often it happens (night 2026-12-22). So the question is DWM's
//! side: is the held commit taken late, or does the frame change arrive a
//! compose early?
//!
//! With `GHOZTTY_RESIZE_COMMIT_PROBE=1` (and the resize trace on), the held
//! grow's release waits for DWM to take its commit
//! (`IDCompositionDevice::WaitForCommitCompletion`) and traces where the go
//! (the frame change's moment), the commit and the take fall against the
//! compose clock: `resize trace grow-commit-probe`. The wait blocks the UI
//! thread, which is why it is a knob and never a default.

const std = @import("std");

pub const env_knob = "GHOZTTY_RESIZE_COMMIT_PROBE";

var state: ?bool = null;

/// `GHOZTTY_RESIZE_COMMIT_PROBE=1`, read once.
pub fn on() bool {
    if (state) |v| return v;
    var buf: [8]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const raw = std.process.getEnvVarOwned(fba.allocator(), env_knob) catch null;
    const v = if (raw) |r| std.mem.eql(u8, r, "1") else false;
    state = v;
    return v;
}

/// The compose clock, as `window_resize.composeClock` reads it: a compose
/// at `target`, every `period` ticks.
pub const Clock = struct { target: i64, period: i64 };

/// The first compose at or after `t`.
pub fn composeAtOrAfter(t: i64, c: Clock) i64 {
    if (c.period <= 0) return t;
    const k = std.math.divCeil(i64, t - c.target, c.period) catch 0;
    return c.target + k * c.period;
}

/// Where one held grow's release fell, in QPC ticks.
pub const Sample = struct {
    /// `growLatchGuard`'s go: the frame change leaves right after it.
    go: i64,
    /// The held commit was issued.
    commit: i64,
    /// `WaitForCommitCompletion` returned: DWM has the commit.
    taken: i64,
};

pub const Verdict = struct {
    /// Composes between the one the go aims at and the first one after DWM
    /// took the commit: 0 when the commit is in time for the frame's compose,
    /// 1+ when it is taken late.
    late_composes: i64,
    /// The take's lead on its compose, in ticks (how close the call was).
    taken_lead: i64,
    /// The go's lead on its compose, in ticks.
    go_lead: i64,
};

pub fn judge(s: Sample, c: Clock) Verdict {
    const go_c = composeAtOrAfter(s.go, c);
    const take_c = composeAtOrAfter(s.taken, c);
    const late = if (c.period > 0) @divTrunc(take_c - go_c, c.period) else 0;
    return .{ .late_composes = late, .taken_lead = take_c - s.taken, .go_lead = go_c - s.go };
}

test "composeAtOrAfter: a time on a compose is that compose" {
    const c: Clock = .{ .target = 1000, .period = 100 };
    try std.testing.expectEqual(@as(i64, 1000), composeAtOrAfter(1000, c));
    try std.testing.expectEqual(@as(i64, 1100), composeAtOrAfter(1001, c));
    try std.testing.expectEqual(@as(i64, 900), composeAtOrAfter(850, c));
    try std.testing.expectEqual(@as(i64, 1300), composeAtOrAfter(1250, c));
}

test "judge: a commit taken before the go's compose is in time" {
    const c: Clock = .{ .target = 0, .period = 100 };
    const v = judge(.{ .go = 520, .commit = 530, .taken = 570 }, c);
    try std.testing.expectEqual(@as(i64, 0), v.late_composes);
    try std.testing.expectEqual(@as(i64, 30), v.taken_lead);
    try std.testing.expectEqual(@as(i64, 80), v.go_lead);
}

test "judge: a commit taken after the go's compose is late by one" {
    const c: Clock = .{ .target = 0, .period = 100 };
    const v = judge(.{ .go = 580, .commit = 590, .taken = 610 }, c);
    try std.testing.expectEqual(@as(i64, 1), v.late_composes);
    try std.testing.expectEqual(@as(i64, 90), v.taken_lead);
}

test "judge: no period reads as in time, never divides by zero" {
    const v = judge(.{ .go = 5, .commit = 6, .taken = 7 }, .{ .target = 0, .period = 0 });
    try std.testing.expectEqual(@as(i64, 0), v.late_composes);
}
