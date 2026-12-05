//! When a crash report goes up without anyone typing a command (T4103).
//!
//! `+crash-report --send` (T4090) is the manual send. This is the decision
//! the app makes at launch: send the pending reports in the background, ask
//! the user first, or do nothing. It is pure so both platforms share the one
//! answer and the unit lanes can pin it; the thread, the notice and the
//! dialog live in each frontend (`apprt/win32/crash_auto_send.zig` on
//! Windows).
//!
//! The rules, in order:
//!
//!   never                 nothing, ever, and no notice
//!   nothing pending       nothing (a crash whose report was not written has
//!                         nothing to send; the T2862 notice still speaks)
//!   no collector          nothing - logged as not configured, never a
//!                         notice that offers a send that cannot happen
//!   always                send, on EVERY launch with pending reports, which
//!                         is also how a failed send is retried
//!   ask                   ask, but only on the first launch after a crash:
//!                         the crash-reopen notice is the moment, and a
//!                         question asked on every launch would be a nag

const std = @import("std");

/// The `crash-reports` config value.
pub const Setting = enum {
    ask,
    always,
    never,
};

pub const Action = enum {
    nothing,
    send,
    ask,
};

pub const Inputs = struct {
    setting: Setting,
    /// The run before this one crashed (the exit ledger's verdict, T2862).
    crashed_last_run: bool,
    /// Reports `upload.pendingAuto` returned: unsent and not declined.
    pending: usize,
    /// A collector DSN resolved (`upload.resolveDsn`).
    configured: bool,
};

pub fn decide(in: Inputs) Action {
    if (in.setting == .never) return .nothing;
    if (in.pending == 0) return .nothing;
    if (!in.configured) return .nothing;
    return switch (in.setting) {
        .never => .nothing,
        .always => .send,
        .ask => if (in.crashed_last_run) .ask else .nothing,
    };
}

/// How many times a launch tries one report before leaving it for the next
/// launch.
pub const max_attempts: u32 = 3;

/// How long to wait before attempt `attempt` (0-based) of a report, or null
/// once a launch has tried it `max_attempts` times. The first try waits a
/// little so a launch's own startup work is not competing with an upload;
/// the retries back off so a collector that is briefly down is not hammered.
pub fn backoffMs(attempt: u32) ?u32 {
    return switch (attempt) {
        0 => 3_000,
        1 => 15_000,
        2 => 60_000,
        else => null,
    };
}

test "T4103 decide: never sends and never asks" {
    try std.testing.expectEqual(Action.nothing, decide(.{ .setting = .never, .crashed_last_run = true, .pending = 3, .configured = true }));
}

test "T4103 decide: always sends whenever reports are pending, crash or not" {
    try std.testing.expectEqual(Action.send, decide(.{ .setting = .always, .crashed_last_run = true, .pending = 1, .configured = true }));
    // A launch after a clean exit still retries what an earlier launch could not send.
    try std.testing.expectEqual(Action.send, decide(.{ .setting = .always, .crashed_last_run = false, .pending = 1, .configured = true }));
}

test "T4103 decide: ask asks only on the first launch after a crash" {
    try std.testing.expectEqual(Action.ask, decide(.{ .setting = .ask, .crashed_last_run = true, .pending = 1, .configured = true }));
    try std.testing.expectEqual(Action.nothing, decide(.{ .setting = .ask, .crashed_last_run = false, .pending = 4, .configured = true }));
}

test "T4103 decide: nothing pending or no collector means nothing, whatever the setting" {
    for ([_]Setting{ .ask, .always, .never }) |s| {
        try std.testing.expectEqual(Action.nothing, decide(.{ .setting = s, .crashed_last_run = true, .pending = 0, .configured = true }));
        try std.testing.expectEqual(Action.nothing, decide(.{ .setting = s, .crashed_last_run = true, .pending = 2, .configured = false }));
    }
}

test "T4103 backoffMs grows and then gives up for this launch" {
    var prev: u32 = 0;
    var n: u32 = 0;
    while (backoffMs(n)) |ms| : (n += 1) {
        try std.testing.expect(ms > prev);
        prev = ms;
    }
    try std.testing.expectEqual(max_attempts, n);
}
