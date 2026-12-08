//! The running agent's live-session count, for Settings > Sessions & Agent
//! (T2687; Mac `AgentStatusModel.refresh` -> `listLocalSessions` ->
//! `aliveSessionCount`, painted as "Running · 3 sessions").
//!
//! Counting sessions takes a `LIST_SESSIONS` round trip, and the Settings
//! page must neither block its GUI thread on one nor be the thing that dials
//! or starts an agent. So the probe:
//!
//!   * asks only the shared connection that is ALREADY live
//!     (`LocalAgent.sharedConnectionIfLive`) - no connection, no question;
//!   * runs the request on a worker thread and posts a message to the window
//!     that asked when the answer lands;
//!   * caches the answer against the connection it came from, so a count from
//!     an agent that has since been replaced is never painted.
//!
//! Lifetime: the shared connection is never freed before `LocalAgent.deinit`
//! (`retire` keeps replaced ones alive), and `deinit` joins the worker before
//! it frees anything, so the worker's borrowed `*Connection` stays valid.
//!
//! The policy (when to re-ask, which cached answer is current, the wording's
//! number) is pure and tested in the `none` lane.
const Probe = @This();

const std = @import("std");
const thread_stack = @import("../../os/thread_stack.zig");
const builtin = @import("builtin");
const connection = @import("../../remote/connection.zig");

const log = std.log.scoped(.win32_agent_session_count);

/// Bound on one `LIST_SESSIONS`. A healthy local agent answers in
/// milliseconds; this only limits how long a wedged one keeps the worker (and
/// `deinit`'s join) waiting.
pub const request_timeout_ns: u64 = 1500 * std.time.ns_per_ms;

/// Minimum gap between two questions. Settings re-lays-out on every
/// keystroke in its search box; the count is not worth a round trip each.
pub const min_gap_ms: i64 = 2000;

mutex: std.Thread.Mutex = .{},
/// The worker, joined before the next one starts and in `deinit`.
thread: ?std.Thread = null,
/// A question is on the wire.
in_flight: bool = false,
/// The connection the last answer came from (identity only, never
/// dereferenced through this field).
answered_conn: ?*const anyopaque = null,
/// The last answer: live sessions, or null when the agent did not say.
count: ?usize = null,
/// When the last question was asked (ms), for the re-ask gap.
asked_ms: ?i64 = null,
/// Who to tell when an answer lands (`setNotify`); cleared before that
/// window is destroyed, under `mutex`, so the post never reaches a dead hwnd.
notify_hwnd: ?*anyopaque = null,
notify_msg: u32 = 0,

/// Whether a new question should go out now (pure).
pub fn shouldAsk(in_flight: bool, asked_ms: ?i64, now_ms: i64) bool {
    if (in_flight) return false;
    const last = asked_ms orelse return true;
    return now_ms - last >= min_gap_ms;
}

/// The count to paint for the connection that is live NOW (pure): an answer
/// is only current for the connection it came from.
pub fn currentFor(live: ?*const anyopaque, answered: ?*const anyopaque, count: ?usize) ?usize {
    const l = live orelse return null;
    const a = answered orelse return null;
    if (l != a) return null;
    return count;
}

/// Live sessions in a roster (Mac `aliveSessionCount`): exited sessions the
/// agent still lists are not counted.
pub fn aliveCount(sessions: []const connection.OwnedSession) usize {
    var n: usize = 0;
    for (sessions) |s| {
        if (s.alive) n += 1;
    }
    return n;
}

/// Route answers to `hwnd` as `msg` (null to stop; call before the window is
/// destroyed).
pub fn setNotify(self: *Probe, hwnd: ?*anyopaque, msg: u32) void {
    self.mutex.lock();
    defer self.mutex.unlock();
    self.notify_hwnd = hwnd;
    self.notify_msg = msg;
}

/// The count for `live` (the connection that is live now), or null when
/// there is none or no current answer.
pub fn current(self: *Probe, live: ?*connection.Connection) ?usize {
    self.mutex.lock();
    defer self.mutex.unlock();
    return currentFor(if (live) |c| @ptrCast(c) else null, self.answered_conn, self.count);
}

/// Ask `conn` for its sessions on a worker, unless a question is already out
/// or the last one was too recent. Never blocks.
pub fn maybeAsk(self: *Probe, conn: *connection.Connection, now_ms: i64) void {
    if (comptime builtin.os.tag != .windows) return;
    self.mutex.lock();
    if (!shouldAsk(self.in_flight, self.asked_ms, now_ms)) {
        self.mutex.unlock();
        return;
    }
    self.in_flight = true;
    self.asked_ms = now_ms;
    const prev = self.thread;
    self.thread = null;
    self.mutex.unlock();
    // The previous worker has finished (in_flight was false), so this join
    // returns at once.
    if (prev) |t| t.join();
    const t = std.Thread.spawn(thread_stack.config, worker, .{ self, conn }) catch |err| {
        log.warn("session count: worker failed to start err={}", .{err});
        self.mutex.lock();
        self.in_flight = false;
        self.mutex.unlock();
        return;
    };
    self.mutex.lock();
    self.thread = t;
    self.mutex.unlock();
}

fn worker(self: *Probe, conn: *connection.Connection) void {
    var n: ?usize = null;
    if (conn.requestSessions(request_timeout_ns)) |roster_const| {
        var roster = roster_const;
        defer roster.deinit();
        n = aliveCount(roster.sessions);
    } else |err| {
        log.info("session count: the agent did not list its sessions err={}", .{err});
    }
    self.mutex.lock();
    defer self.mutex.unlock();
    self.in_flight = false;
    // The gap runs from the answer too: the answer's own repaint re-snaps the
    // page, and a slow agent must not turn that into a question per repaint.
    self.asked_ms = std.time.milliTimestamp();
    self.answered_conn = @ptrCast(conn);
    self.count = n;
    if (self.notify_hwnd) |h| {
        const w32 = @import("win32.zig");
        _ = w32.PostMessageW(@ptrCast(h), self.notify_msg, 0, 0);
    }
}

/// Wait for any question still out. `LocalAgent.deinit` calls this BEFORE
/// it frees the connection the worker borrowed.
pub fn deinit(self: *Probe) void {
    self.mutex.lock();
    self.notify_hwnd = null;
    const t = self.thread;
    self.thread = null;
    self.mutex.unlock();
    if (t) |th| th.join();
}

const testing = std.testing;

test "shouldAsk: one question at a time, and not on every re-layout" {
    try testing.expect(shouldAsk(false, null, 0));
    try testing.expect(!shouldAsk(true, null, 0));
    try testing.expect(!shouldAsk(false, 10_000, 10_000 + min_gap_ms - 1));
    try testing.expect(shouldAsk(false, 10_000, 10_000 + min_gap_ms));
    try testing.expect(!shouldAsk(true, 10_000, 99_000));
}

test "currentFor: an answer is current only for the connection it came from" {
    var a: u8 = 0;
    var b: u8 = 0;
    const pa: *const anyopaque = @ptrCast(&a);
    const pb: *const anyopaque = @ptrCast(&b);
    try testing.expectEqual(@as(?usize, 3), currentFor(pa, pa, 3));
    try testing.expectEqual(@as(?usize, null), currentFor(pb, pa, 3));
    try testing.expectEqual(@as(?usize, null), currentFor(null, pa, 3));
    try testing.expectEqual(@as(?usize, null), currentFor(pa, null, null));
    try testing.expectEqual(@as(?usize, null), currentFor(pa, pa, null));
    try testing.expectEqual(@as(?usize, 0), currentFor(pa, pa, 0));
}
