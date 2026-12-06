//! When and how the IPC listener says a request is stuck on the GUI thread
//! (T2934).
//!
//! The listener hands every request to the GUI thread and waits for it with no
//! timeout, on purpose: a handler that has started must be allowed to finish.
//! But an unbounded wait was also a SILENT one. Twice a floor run's
//! `+new-window` against a freshly auto-launched app was accepted and never
//! answered, the CLI gave up at 30s, and the app's log had nothing to say about
//! where the request was. So the wait stays unbounded and now speaks: after
//! `first_ms` and every `every_ms` after that, one log line names the verb, how
//! long it has waited and which STAGE it is stuck in - still queued (the GUI
//! thread has not picked it up: it is busy somewhere else, or not pumping) or
//! being handled (the handler itself is slow). Those two stages point at
//! different code, which is the whole point of telling them apart.
//!
//! Pure policy, no OS imports, so the none lane tests it.

const std = @import("std");
const builtin = @import("builtin");

/// Test seam (Debug builds only): `GHOZTTY_TEST_IPC_HANDLER_DELAY_MS` makes the
/// GUI thread sleep that long inside every dispatched IPC request, so the
/// acceptance probe (`test\win32\ipc-stall-report.ps1`) can produce a request
/// that is slow in its handler and, behind it, one that is stuck in the queue.
/// Release builds compile it to zero.
pub const test_delay_env = "GHOZTTY_TEST_IPC_HANDLER_DELAY_MS";

/// Never more than this, so a typo cannot wedge a run.
pub const max_test_delay_ms: u32 = 20_000;

pub fn testDelayFromEnv() u32 {
    if (comptime builtin.mode != .Debug) return 0;
    const alloc = std.heap.page_allocator;
    const raw = std.process.getEnvVarOwned(alloc, test_delay_env) catch return 0;
    defer alloc.free(raw);
    return parseTestDelay(raw);
}

/// The pure half of `testDelayFromEnv`: a number, capped; anything else is 0.
pub fn parseTestDelay(raw: []const u8) u32 {
    const n = std.fmt.parseInt(u32, std.mem.trim(u8, raw, " \t"), 10) catch return 0;
    return @min(n, max_test_delay_ms);
}

/// First report. Past the CLI's own 5s "still waiting" notice
/// (`ipc_timeout.notice_ms`), so a normal slow-but-healthy verb stays quiet.
pub const first_ms: u64 = 5_000;

/// Gap between later reports, so a 30s stall leaves three lines, not a flood.
pub const every_ms: u64 = 10_000;

/// Where a stuck request is.
pub const Stage = enum {
    /// Posted, but the GUI thread has not started on it.
    queued,
    /// The GUI thread is running its handler.
    handling,

    pub fn describe(self: Stage) []const u8 {
        return switch (self) {
            .queued => "queued: the GUI thread has not picked it up (busy elsewhere or not pumping messages)",
            .handling => "handling: the GUI thread is inside the verb's handler",
        };
    }
};

pub fn stage(picked_up: bool) Stage {
    return if (picked_up) .handling else .queued;
}

/// The most quit waits for the IPC listeners to come home (T4144). Quit drains
/// every queued request and lets a started handler finish, so this is normally
/// never reached; it exists because one request the drain cannot see (it was
/// lost before the drain began) used to hold its listener - and therefore the
/// whole process - forever. An app that never exits is the worst outcome on
/// the quit-to-install path: the applier gives up after two minutes
/// (`update_install.max_app_wait_ms`) and nothing installs or reopens. So the
/// budget sits well inside that cap, and past it quit stops waiting, says so,
/// and exits with the stuck listener still parked.
pub const shutdown_budget_ms: u64 = 20_000;

/// Has the shutdown drain run out of budget after `elapsed_ms`?
pub fn shutdownGiveUp(elapsed_ms: u64) bool {
    return elapsed_ms >= shutdown_budget_ms;
}

/// How long the listener should wait before it next checks in, given how long
/// it has waited so far. Lands exactly on `first_ms`, then on each `every_ms`
/// step after it.
pub fn nextWaitMs(elapsed_ms: u64) u64 {
    if (elapsed_ms < first_ms) return first_ms - elapsed_ms;
    const since = elapsed_ms - first_ms;
    return every_ms - (since % every_ms);
}

/// Should a check-in at `elapsed_ms` log, given the last report was at
/// `last_ms` (null = none yet)?
pub fn due(elapsed_ms: u64, last_ms: ?u64) bool {
    if (elapsed_ms < first_ms) return false;
    const last = last_ms orelse return true;
    return elapsed_ms >= last + every_ms;
}

test "nothing is reported before first_ms" {
    try std.testing.expect(!due(0, null));
    try std.testing.expect(!due(first_ms - 1, null));
    try std.testing.expect(due(first_ms, null));
}

test "later reports are every_ms apart" {
    try std.testing.expect(!due(first_ms + every_ms - 1, first_ms));
    try std.testing.expect(due(first_ms + every_ms, first_ms));
}

test "nextWaitMs lands on the report instants" {
    try std.testing.expectEqual(first_ms, nextWaitMs(0));
    try std.testing.expectEqual(@as(u64, 1), nextWaitMs(first_ms - 1));
    try std.testing.expectEqual(every_ms, nextWaitMs(first_ms));
    try std.testing.expectEqual(@as(u64, 1), nextWaitMs(first_ms + every_ms - 1));
    // A late wake (timer slack) still aims at the next step, never a 0 wait.
    try std.testing.expectEqual(every_ms - 300, nextWaitMs(first_ms + 300));
}

test "a 30s stall leaves three reports" {
    var last: ?u64 = null;
    var count: usize = 0;
    var t: u64 = 0;
    while (t <= 30_000) {
        if (due(t, last)) {
            count += 1;
            last = t;
        }
        t += nextWaitMs(t);
    }
    try std.testing.expectEqual(@as(usize, 3), count);
}

test "the stage names which side is stuck" {
    try std.testing.expectEqual(Stage.queued, stage(false));
    try std.testing.expectEqual(Stage.handling, stage(true));
    try std.testing.expect(std.mem.indexOf(u8, stage(false).describe(), "not picked it up") != null);
}

test "the test delay is read, capped, and garbage is none" {
    try std.testing.expectEqual(@as(u32, 7000), parseTestDelay("7000"));
    try std.testing.expectEqual(@as(u32, 7000), parseTestDelay(" 7000 "));
    try std.testing.expectEqual(max_test_delay_ms, parseTestDelay("9999999"));
    try std.testing.expectEqual(@as(u32, 0), parseTestDelay("slow"));
    try std.testing.expectEqual(@as(u32, 0), parseTestDelay("-1"));
}

test "the shutdown drain gives up inside the update applier's wait (T4144)" {
    try std.testing.expect(!shutdownGiveUp(0));
    try std.testing.expect(!shutdownGiveUp(shutdown_budget_ms - 1));
    try std.testing.expect(shutdownGiveUp(shutdown_budget_ms));
    // update_install.max_app_wait_ms is two minutes; quit must be over well
    // before the applier stops waiting for it, with room for the rest of
    // teardown after the drain.
    try std.testing.expect(shutdown_budget_ms * 4 <= 2 * std.time.ms_per_min);
    // And long enough that a slow-but-healthy handler still finishes: past the
    // point where the CLI itself starts calling a request slow.
    const ipc_timeout = @import("../../os/ipc_timeout.zig");
    try std.testing.expect(shutdown_budget_ms >= 2 * ipc_timeout.notice_ms);
}

test "the first report comes after the CLI's own still-waiting notice" {
    const ipc_timeout = @import("../../os/ipc_timeout.zig");
    try std.testing.expect(first_ms >= ipc_timeout.notice_ms);
    try std.testing.expect(first_ms < ipc_timeout.default_ms);
}
