//! A process-wide "some remote pane finished its bring-up" signal (T3024).
//!
//! `+new-window` and `+split` hold their reply until the new pane's agent
//! session is bound (T1612). That wait runs on the IPC listener thread, and it
//! used to poll readiness through the GUI thread every 15 ms for up to 3 s:
//! about 67 GUI wakeups a second, up to 200 per verb, with the reply quantised
//! to the poll. The bring-up's end is a known moment on the IO thread
//! (`Remote.threadEnter` returning, bound or failed), so that moment now bumps
//! this counter and the listener sleeps on it, checking the GUI thread only
//! when something actually settled.
//!
//! A generation counter, not a per-pane event: the listener reads the
//! generation BEFORE it asks the GUI thread, so a bring-up that finishes
//! between the ask and the sleep has already moved the number and the sleep
//! returns at once. Any pane settling wakes every waiter; a waiter whose own
//! panes are still pending re-checks once and sleeps again, which is one GUI
//! round trip per unrelated settle rather than one every 15 ms.
//!
//! Lock-free: a futex on the counter. Pure enough for the none lane.

const std = @import("std");

var generation: std.atomic.Value(u32) = .init(0);

/// The current generation. Read it before checking readiness, then pass it to
/// `waitPast` so a settle in between is never missed.
pub fn current() u32 {
    return generation.load(.acquire);
}

/// Announce that a bring-up settled (or that a waiter should look again, e.g.
/// on shutdown). Wakes every thread parked in `waitPast`.
pub fn bump() void {
    _ = generation.fetchAdd(1, .acq_rel);
    std.Thread.Futex.wake(&generation, std.math.maxInt(u32));
}

/// Sleep until the generation moves past `seen` or `timeout_ns` elapses.
/// Returns true when it moved (including when it had already moved on entry).
/// Spurious futex wakeups are absorbed here, so a `false` means the whole
/// timeout passed with nothing settling.
pub fn waitPast(seen: u32, timeout_ns: u64) bool {
    var timer = std.time.Timer.start() catch {
        // No monotonic clock: one bounded wait, then report what we see.
        std.Thread.Futex.timedWait(&generation, seen, timeout_ns) catch {};
        return current() != seen;
    };
    while (true) {
        if (current() != seen) return true;
        const elapsed = timer.read();
        if (elapsed >= timeout_ns) return false;
        std.Thread.Futex.timedWait(&generation, seen, timeout_ns - elapsed) catch {};
    }
}

test "waitPast returns at once when the generation already moved" {
    const seen = current();
    bump();
    var timer = try std.time.Timer.start();
    try std.testing.expect(waitPast(seen, 5 * std.time.ns_per_s));
    try std.testing.expect(timer.read() < std.time.ns_per_s);
}

test "waitPast times out when nothing settles" {
    const seen = current();
    var timer = try std.time.Timer.start();
    try std.testing.expect(!waitPast(seen, 20 * std.time.ns_per_ms));
    try std.testing.expect(timer.read() >= 20 * std.time.ns_per_ms);
}

test "a bump from another thread wakes a waiter well before its timeout" {
    const seen = current();
    const Bumper = struct {
        fn run() void {
            std.Thread.sleep(20 * std.time.ns_per_ms);
            bump();
        }
    };
    var timer = try std.time.Timer.start();
    const t = try std.Thread.spawn(.{}, Bumper.run, .{});
    const moved = waitPast(seen, 5 * std.time.ns_per_s);
    t.join();
    try std.testing.expect(moved);
    try std.testing.expect(timer.read() < 2 * std.time.ns_per_s);
}
