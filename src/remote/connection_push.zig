const connection = @import("connection.zig");

const std = @import("std");
const protocol = @import("protocol.zig");

const Connection = connection.Connection;
const LinkState = connection.LinkState;
const MetricsHandler = connection.MetricsHandler;
const MetricsSubscriber = connection.MetricsSubscriber;
const PushKind = connection.PushKind;
const RttEstimator = connection.RttEstimator;
const SessionCpuHandler = connection.SessionCpuHandler;
const SessionsHandler = connection.SessionsHandler;
const StateHandler = connection.StateHandler;
const max_metrics_subscribers = connection.max_metrics_subscribers;

// --- Pushed-stream dispatch accounting (T814) ----------------------------

/// Record that a dispatch of `kind` is about to run. MUST be called with
/// `write_mutex` held, in the same critical section that read the handler
/// slot — that is what makes "the slot was non-null" and "a dispatch is in
/// flight" one indivisible fact, so an unsubscribe can never slip between
/// them and conclude there is nothing to wait for.
pub fn pushEnter(self: *Connection, comptime kind: PushKind) void {
    self.push_inflight[@intFromEnum(kind)] += 1;
}

/// Record that the dispatch returned, waking any parked `drainPush`.
pub fn pushLeave(self: *Connection, comptime kind: PushKind) void {
    self.write_mutex.lock();
    defer self.write_mutex.unlock();
    const i = @intFromEnum(kind);
    self.push_inflight[i] -= 1;
    if (self.push_inflight[i] == 0) self.push_cond.broadcast();
}

/// Wait until no handler of `kind` is executing. MUST be called with
/// `write_mutex` held and AFTER the slot has been nulled — the null is what
/// stops new dispatches, this is what sees off the one already running.
///
/// Two things it deliberately does not do: give up (a bounded wait would
/// hand the caller back the exact guarantee it came here for, minus the
/// guarantee), and wait on itself (a handler that unsubscribes its own
/// stream runs on the control-reader thread, whose frame is on this stack).
pub fn drainPush(self: *Connection, comptime kind: PushKind) void {
    const i = @intFromEnum(kind);
    if (self.push_inflight[i] == 0) return;
    if (self.reader_tid.load(.monotonic) == std.Thread.getCurrentId()) return;

    var warned = false;
    while (self.push_inflight[i] > 0) {
        self.push_cond.timedWait(&self.write_mutex, std.time.ns_per_s) catch {
            if (!warned) {
                warned = true;
                std.log.scoped(.remote_conn).warn(
                    "unsubscribe is waiting on a push handler that has not returned kind={s}",
                    .{@tagName(kind)},
                );
            }
        };
    }
}

// --- Host-metrics subscription (§9.3, activity monitor) ------------------

/// Subscribe `ctx` to the agent's pushed host-metrics stream. The stream is
/// shared (T1632): every subscriber receives every pushed frame, and the
/// agent is asked for the SMALLEST interval any subscriber wants — the agent
/// keeps one pump per connection, and a `METRICS_SUB` while it runs just
/// re-arms that pump's interval. Subscribing a `ctx` that is already
/// subscribed replaces its handler and interval (a re-subscribe).
///
/// The handler fires on the control-reader thread (see `MetricsHandler`). The
/// caller MUST call `unsubscribeMetrics(ctx)` before freeing `ctx`.
/// `error.TooManySubscribers` past `max_metrics_subscribers`.
pub fn subscribeMetrics(
    self: *Connection,
    interval_ms: u32,
    ctx: *anyopaque,
    handler: MetricsHandler,
) !void {
    self.write_mutex.lock();
    defer self.write_mutex.unlock();

    // Publish the subscriber BEFORE the subscription is queued so the first
    // pushed frame is never dropped for lack of a handler. ctx, handler and
    // interval go in one critical section — the reader observes them
    // through the same lock, so it can never pair a new handler with an old
    // ctx.
    const entry: MetricsSubscriber = .{ .ctx = ctx, .handler = handler, .interval_ms = interval_ms };
    if (self.metricsSubIndex(ctx)) |i| {
        self.metrics_subs[i] = entry;
    } else {
        if (self.metrics_sub_count == max_metrics_subscribers) return error.TooManySubscribers;
        self.metrics_subs[self.metrics_sub_count] = entry;
        self.metrics_sub_count += 1;
    }

    // Always (re)send, even when the effective interval did not move: a
    // re-subscribe after the agent restarted its pump must still arm it,
    // and a duplicate METRICS_SUB is an idempotent interval update.
    errdefer _ = self.removeMetricsSub(ctx);
    try self.enqueueMetricsSubLocked(self.metricsEffectiveInterval());
}

/// Unsubscribe `ctx` from the pushed host-metrics stream. Removes it from
/// the fan-out under `write_mutex` and then DRAINS: if a dispatch is already
/// inside a metrics handler, this waits for it to return (T814). Both halves
/// are needed for the guarantee callers rely on — the removal stops new
/// calls into `ctx`, the drain sees off the one already running — so on
/// return `ctx` may be freed.
///
/// The stream itself is only stopped (`METRICS_UNSUB`) when the LAST
/// subscriber leaves; while others remain, the agent is re-armed at the
/// smallest interval they still want (T1632 — before this, the first panel
/// to close stopped the stream under every other one on the link).
///
/// Safe to call with a `ctx` that is not subscribed (nothing to remove, no
/// frame sent), and safe to call FROM a handler (a self-unsubscribe does not
/// wait for itself). Queued frames are best-effort — on a closing connection
/// they are simply dropped.
pub fn unsubscribeMetrics(self: *Connection, ctx: *anyopaque) void {
    self.write_mutex.lock();
    defer self.write_mutex.unlock();

    if (self.removeMetricsSub(ctx)) {
        if (self.metrics_sub_count == 0) {
            self.metrics_sent_interval_ms = 0;
            const json = protocol.encodeJson(self.alloc, protocol.MetricsUnsub{}) catch null;
            if (json) |j| self.enqueueOwnedLocked(.control, .metrics_unsub, protocol.control_channel, j) catch {};
        } else {
            const want = self.metricsEffectiveInterval();
            if (want != self.metrics_sent_interval_ms) self.enqueueMetricsSubLocked(want) catch {};
        }
    }
    self.drainPush(.metrics);
}

/// How many metrics subscribers the connection carries. For tests and
/// diagnostics.
pub fn metricsSubscriberCount(self: *Connection) usize {
    self.write_mutex.lock();
    defer self.write_mutex.unlock();
    return self.metrics_sub_count;
}

/// Index of `ctx` in the fan-out. `write_mutex` held.
pub fn metricsSubIndex(self: *Connection, ctx: *anyopaque) ?usize {
    for (self.metrics_subs[0..self.metrics_sub_count], 0..) |s, i| {
        if (s.ctx == ctx) return i;
    }
    return null;
}

/// Remove `ctx` from the fan-out, preserving the others' order. Returns
/// whether it was there. `write_mutex` held.
pub fn removeMetricsSub(self: *Connection, ctx: *anyopaque) bool {
    const i = self.metricsSubIndex(ctx) orelse return false;
    const n = self.metrics_sub_count;
    std.mem.copyForwards(MetricsSubscriber, self.metrics_subs[i .. n - 1], self.metrics_subs[i + 1 .. n]);
    self.metrics_sub_count = n - 1;
    return true;
}

/// The interval to ask the agent for: the smallest any subscriber wants.
/// `write_mutex` held, at least one subscriber.
pub fn metricsEffectiveInterval(self: *Connection) u32 {
    var want: u32 = std.math.maxInt(u32);
    for (self.metrics_subs[0..self.metrics_sub_count]) |s| want = @min(want, s.interval_ms);
    return want;
}

/// Deliver one pushed sample to every subscriber. Runs on the control reader.
///
/// The in-flight mark is held across the WHOLE fan-out, which is what makes
/// an `unsubscribeMetrics` from another thread wait for this call instead of
/// returning over the top of it (T814). Each subscriber is re-looked-up
/// under the lock just before its call, because a handler may unsubscribe a
/// DIFFERENT subscriber from this same thread — that unsubscribe cannot wait
/// (it would wait on itself), so skipping the removed entry is the only
/// thing standing between it and a call into freed memory.
pub fn dispatchMetrics(self: *Connection, host: protocol.HostMetrics) void {
    var ctxs: [max_metrics_subscribers]*anyopaque = undefined;
    var n: usize = 0;
    {
        self.write_mutex.lock();
        defer self.write_mutex.unlock();
        n = self.metrics_sub_count;
        if (n == 0) return;
        for (self.metrics_subs[0..n], 0..) |s, i| ctxs[i] = s.ctx;
        self.pushEnter(.metrics);
    }
    defer self.pushLeave(.metrics);

    for (ctxs[0..n]) |ctx| {
        const handler = blk: {
            self.write_mutex.lock();
            defer self.write_mutex.unlock();
            const i = self.metricsSubIndex(ctx) orelse break :blk null;
            break :blk self.metrics_subs[i].handler;
        };
        if (handler) |h| h(ctx, host);
    }
}

/// Queue `METRICS_SUB{interval_ms}` and record it as the interval the agent
/// was asked for. `write_mutex` held.
pub fn enqueueMetricsSubLocked(self: *Connection, interval_ms: u32) !void {
    const json = try protocol.encodeJson(self.alloc, protocol.MetricsSub{ .interval_ms = interval_ms });
    try self.enqueueOwnedLocked(.control, .metrics_sub, protocol.control_channel, json);
    self.metrics_sent_interval_ms = interval_ms;
}

/// Subscribe to the pushed session ROSTER. The agent sends a `sessions`
/// frame immediately and then on every change (create, exit, close, attach,
/// detach) — so the client never polls and can never render a session that
/// has already exited.
///
/// `error.Unsupported` when the peer did not advertise `sessions_push`; the
/// caller then keeps its `LIST_SESSIONS` poll. Never sends the opcode to
/// such a peer (an unknown opcode is a fatal framing error).
pub fn subscribeSessions(
    self: *Connection,
    ctx: *anyopaque,
    handler: SessionsHandler,
) !void {
    if (self.negotiated) |n| {
        if (!n.sessions_push) return error.Unsupported;
    } else |_| return error.Unsupported;

    {
        self.write_mutex.lock();
        defer self.write_mutex.unlock();
        // Both fields under the lock the reader observes them through: the
        // reader reads ctx AND handler in one critical section, so storing
        // ctx outside it left a window where a re-subscribe's new handler
        // could be paired with the old ctx.
        self.sessions_handler_ctx = ctx;
        self.sessions_handler = handler;
    }
    try self.writeControl(.sessions_sub, protocol.control_channel, "{}");
}

/// Stop the pushed roster, clear the handler and DRAIN any dispatch already
/// inside it (T814): no callback fires, or is still running, after this
/// returns. Safe when not subscribed and against an older agent.
pub fn unsubscribeSessions(self: *Connection) void {
    const supported = if (self.negotiated) |n| n.sessions_push else |_| false;
    if (supported) {
        self.writeControl(.sessions_unsub, protocol.control_channel, "{}") catch {};
    }
    self.write_mutex.lock();
    defer self.write_mutex.unlock();
    self.sessions_handler = null;
    self.drainPush(.sessions);
}

/// Subscribe to the pushed per-session CPU stream. `interval_ms` is a HINT —
/// the agent floors it and stretches it under its own load, reporting what it
/// actually used in each callback.
///
/// Returns `error.Unsupported` when the peer did not advertise
/// `capability.session_cpu`. That check is NOT optional politeness: an
/// unknown opcode is a fatal framing error to an older agent, so sending
/// `session_cpu_sub` blind would kill a working connection. Callers treat
/// `Unsupported` as "show no meter".
///
/// The handler fires on the control-reader thread. The caller MUST call
/// `unsubscribeSessionCpu` before freeing `ctx`.
pub fn subscribeSessionCpu(
    self: *Connection,
    interval_ms: u32,
    ctx: *anyopaque,
    handler: SessionCpuHandler,
) !void {
    if (self.negotiated) |n| {
        if (!n.session_cpu) return error.Unsupported;
    } else |_| return error.Unsupported;

    // Publish the handler slot BEFORE subscribing so the first pushed frame
    // is never dropped for lack of a handler.
    {
        self.write_mutex.lock();
        defer self.write_mutex.unlock();
        // Both fields under the lock the reader observes them through: the
        // reader reads ctx AND handler in one critical section, so storing
        // ctx outside it left a window where a re-subscribe's new handler
        // could be paired with the old ctx.
        self.session_cpu_handler_ctx = ctx;
        self.session_cpu_handler = handler;
    }

    const sub: protocol.SessionCpuSub = .{ .interval_ms = interval_ms };
    const json = try protocol.encodeJson(self.alloc, sub);
    defer self.alloc.free(json);
    try self.writeControl(.session_cpu_sub, protocol.control_channel, json);
}

/// Stop the pushed per-session CPU stream, clear the handler slot and DRAIN
/// any dispatch already inside it (T814), so no callback fires — or is still
/// running — after this returns. Safe when not subscribed, and safe against
/// an older agent (we simply never send the gated opcode).
pub fn unsubscribeSessionCpu(self: *Connection) void {
    const supported = if (self.negotiated) |n| n.session_cpu else |_| false;
    if (supported) {
        const json = protocol.encodeJson(self.alloc, protocol.SessionCpuUnsub{}) catch null;
        if (json) |j| {
            defer self.alloc.free(j);
            self.writeControl(.session_cpu_unsub, protocol.control_channel, j) catch {};
        }
    }

    self.write_mutex.lock();
    defer self.write_mutex.unlock();
    self.session_cpu_handler = null;
    self.drainPush(.session_cpu);
}

// --- Observability (increment 2, §6.4) -----------------------------------

/// Register the link-state observer, fired on every FSM transition (§5.1). See
/// `StateHandler`: it runs under `state_mutex`, so it must not re-enter
/// `Connection` methods that take that lock.
pub fn setStateHandler(self: *Connection, ctx: *anyopaque, handler: StateHandler) void {
    self.state_mutex.lock();
    defer self.state_mutex.unlock();
    self.state_handler_ctx = ctx;
    self.state_handler = handler;
}

/// Clear the link-state observer. Takes `state_mutex`, so on return any
/// in-flight handler invocation has completed and no further one can fire —
/// the caller may then free whatever `ctx` pointed at (the teardown-safety
/// counterpart to `setStateHandler`, used by the C-API handle destroy path).
pub fn clearStateHandler(self: *Connection) void {
    self.state_mutex.lock();
    defer self.state_mutex.unlock();
    self.state_handler = null;
}

/// The current link state (§5.1). Thread-safe (takes `state_mutex`).
pub fn state(self: *Connection) LinkState.State {
    self.state_mutex.lock();
    defer self.state_mutex.unlock();
    return self.link.state;
}

/// The current smoothed RTT in ms (§6.4), or null before the first PONG.
/// Lock-free read of the published cache.
pub fn latencyMs(self: *Connection) ?u32 {
    const v = self.latency_ms.load(.monotonic);
    return if (v == 0) null else v;
}

/// The current RTT health badge bucket (§6.4). Thread-safe.
pub fn health(self: *Connection) RttEstimator.Health {
    self.state_mutex.lock();
    defer self.state_mutex.unlock();
    return self.rtt.health();
}

/// True once the agent evicted us (DETACHED steal, §5.3). Lock-free.
pub fn isEvicted(self: *Connection) bool {
    return self.evicted.load(.monotonic);
}
