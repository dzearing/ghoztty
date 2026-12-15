//! The overall deadline on a quit that something outside this process is
//! waiting for (T4147). Pure policy; the watchdog thread and the stage marks
//! live in `App.zig` (`armQuitDeadline`, `markTeardown`).
//!
//! Why it exists: on a quit-to-install the applier waits for this process to
//! exit, gives up after `update_apply.max_app_wait_ms` and installs nothing.
//! T4144 bounded the one teardown hang seen in the field (the IPC drain), but
//! `App.terminate` joins and waits on a dozen other things - config watchers,
//! the frame clock, viewer and WebView2 teardown, the agent link - and any one
//! of them hanging left the same half-quit: windows up, IPC dead, the update
//! never installed and nothing reopened. So a quit that somebody is waiting on
//! gets ONE deadline for all of it, and past it the process logs the stage it
//! is stuck in and ends itself. Since T4371 EVERY quit arms it: an ordinary
//! quit's waiter is the next launch, which cannot start while a half-quit
//! process holds the IPC endpoint (each one forwarded into it, waited, and
//! exited with no window until the user rebooted). The session handoff is not at risk: the layout
//! manifest is written synchronously at the top of teardown, and the agent
//! reads a dead pipe as a detach, exactly like a clean quit.

const std = @import("std");

/// How long a quit-to-install may take, measured from the moment the quit is
/// asked for. Normal teardown is well under a second; the IPC drain alone may
/// take `ipc_stall_report.shutdown_budget_ms` (20 s) before it gives up, and
/// this must leave that drain room to finish on its own. It must also end the
/// process well before the applier stops waiting (two minutes).
pub const budget_ms: u64 = 30_000;

/// Where teardown is. The watchdog names the stage it found the process in,
/// which is the whole diagnosis of a hang when nobody is attached to it.
pub const Stage = enum(u8) {
    /// The quit was asked for; the run loop has not returned yet.
    run_loop,
    /// Panels, the session-layout flush and the parked-window close.
    flush,
    /// `IpcServer.deinit`: joining the listeners (bounded by T4144).
    ipc_drain,
    /// Joining the config file watchers.
    config_watch,
    /// The frame clock and the message-only window.
    msg_window,
    /// Every terminal window, its panes and its viewers.
    windows,
    /// Closes undo kept parked, then the local agent link.
    agent_link,
    /// Remote machines, registries and the rest of the bookkeeping.
    bookkeeping,
    /// WebView2's shared environment.
    webview,
    /// Window classes and the config.
    finishing,
    /// `App.terminate` returned; the rest of process shutdown.
    after_terminate,

    pub fn text(self: Stage) []const u8 {
        return @tagName(self);
    }

    /// Whether the session layout had been written when teardown reached
    /// this stage.
    pub fn flushed(self: Stage) bool {
        return @intFromEnum(self) > @intFromEnum(Stage.flush);
    }
};

/// Has a quit that began `elapsed_ms` ago run out of time?
pub fn expired(elapsed_ms: u64) bool {
    return elapsed_ms >= budget_ms;
}

/// Debug-only seam (acceptance: `test\win32\quit-deadline.ps1`): name a stage
/// and teardown parks there forever, so the script can prove the deadline -
/// not that stage finishing - is what ends the quit. Read once, when the
/// deadline is armed; compiled out of release builds by the caller.
pub const test_stall_env = "GHOZTTY_TEST_TEARDOWN_STALL";

/// Debug-only negative control: `1` arms no deadline at all, so the same
/// stalled quit can be shown to hang without it.
pub const test_off_env = "GHOZTTY_TEST_QUIT_DEADLINE_OFF";

/// The stage a `test_stall_env` value names, or null for anything else.
pub fn parseTestStall(raw: []const u8) ?Stage {
    const name = std.mem.trim(u8, raw, " \t\r\n");
    return std.meta.stringToEnum(Stage, name);
}

test "the deadline ends the quit at the budget, not before" {
    try std.testing.expect(!expired(0));
    try std.testing.expect(!expired(budget_ms - 1));
    try std.testing.expect(expired(budget_ms));
}

test "the deadline sits between the IPC drain bound and the applier's wait" {
    const ipc_stall_report = @import("ipc_stall_report.zig");
    const update_apply = @import("update_apply.zig");
    // The drain gets to give up on its own first (T4144), with room after it.
    try std.testing.expect(budget_ms >= ipc_stall_report.shutdown_budget_ms + 5_000);
    // And the process is gone with most of the applier's wait still to run.
    try std.testing.expect(budget_ms * 2 <= @as(u64, @intCast(update_apply.max_app_wait_ms)));
}

test "an ordinary quit's deadline ends it while the next launch is still waiting" {
    // T4371: every quit arms the deadline, and the waiter on an ordinary quit
    // is the next launch, which gives a silent owner the orphan wait to free
    // the endpoint before it gives up. The process must be gone well inside it.
    const orphan_endpoint = @import("orphan_endpoint.zig");
    try std.testing.expect(budget_ms * 2 <= @as(u64, @intCast(orphan_endpoint.default_wait_ms)));
}

test "the stall seam names a stage, and garbage is none" {
    try std.testing.expectEqual(Stage.windows, parseTestStall("windows").?);
    try std.testing.expectEqual(Stage.agent_link, parseTestStall(" agent_link\r\n").?);
    try std.testing.expect(parseTestStall("") == null);
    try std.testing.expect(parseTestStall("everything") == null);
}

test "a stage knows whether the layout flush is behind it" {
    try std.testing.expect(!Stage.run_loop.flushed());
    try std.testing.expect(!Stage.flush.flushed());
    try std.testing.expect(Stage.ipc_drain.flushed());
    try std.testing.expect(Stage.after_terminate.flushed());
}
