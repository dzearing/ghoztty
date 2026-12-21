//! connection.zig's push-subscription tests (T4474): host-metrics and
//! roster subscriptions, their fan-out to several subscribers, the
//! unsubscribe races against a running handler, and the control handler's
//! clear-while-running contract. Test-only: connection.zig pulls this file
//! into its `test { }` block, and the lifecycle harness it drives lives in
//! connection_test_harness.zig.

const connection = @import("connection.zig");

const std = @import("std");
const protocol = @import("protocol.zig");
const test_util = @import("test_util.zig");
const test_harness = @import("connection_test_harness.zig");

const Connection = connection.Connection;
const LifecycleHarness = test_harness.LifecycleHarness;
const PushKind = connection.PushKind;
const decodeSessions = connection.decodeSessions;
const max_metrics_subscribers = connection.max_metrics_subscribers;
const testing = std.testing;

// --- Host-metrics subscription (§9.3) ----------------------------------------

/// A thread-safe sink for the pushed `HostMetrics`. The handler fires on the
/// connection's control-reader thread, so the count + the last sample + the
/// "got enough" event are shared with the test thread under a mutex / ResetEvent.
const MetricsRec = struct {
    mutex: std.Thread.Mutex = .{},
    count: u32 = 0,
    want: u32 = 0,
    last: protocol.HostMetrics = .{},
    enough: std.Thread.ResetEvent = .{},

    fn handler(ctx: *anyopaque, host: protocol.HostMetrics) void {
        const self: *MetricsRec = @ptrCast(@alignCast(ctx));
        self.mutex.lock();
        self.count += 1;
        self.last = host;
        const reached = self.count >= self.want;
        self.mutex.unlock();
        if (reached) self.enough.set();
    }
};

test "subscribeMetrics: handler receives decodable HostMetrics pushes" {
    const alloc = testing.allocator;
    const h = try LifecycleHarness.create(alloc);
    defer h.destroy();
    const a = h.configure();
    a.metrics_push_count = 2;
    try h.start();

    var rec: MetricsRec = .{ .want = 2 };
    try h.conn.subscribeMetrics(500, &rec, MetricsRec.handler);

    // Wait (bounded) for both pushed frames.
    rec.enough.timedWait(2 * std.time.ns_per_s) catch {};

    rec.mutex.lock();
    const count = rec.count;
    const last = rec.last;
    rec.mutex.unlock();

    try testing.expect(a.saw_metrics_sub.load(.monotonic));
    try testing.expectEqual(@as(u32, 2), count);
    // The second push carries the non-zero delta + the static fields the agent set.
    try testing.expectEqual(@as(f32, 12.5), last.cpu_pct);
    try testing.expectEqual(@as(u64, 8 * 1024 * 1024 * 1024), last.mem_used);
    try testing.expectEqual(@as(u64, 16 * 1024 * 1024 * 1024), last.mem_total);
    try testing.expectEqual(@as(u32, 10), last.ncpu);
    try testing.expectEqual(@as(?u64, 3600), last.uptime_s);
    try testing.expectEqual(@as(?f32, 1.5), last.load1);

    h.conn.unsubscribeMetrics(&rec);
    try testing.expect(a.err == null);
}

test "T710: decodeSessions owns every string, so a PUSHED roster outlives its frame" {
    // The pushed roster and the LIST_SESSIONS reply are the same `SESSIONS`
    // frame, and since T710 they go through this one function — which is what
    // stops the two from ever meaning different things. The property that makes
    // it usable from the push side is ownership: the reader thread lends the
    // payload only for the length of the callback, so a decode that borrowed it
    // would hand the GUI thread freed bytes.
    const alloc = testing.allocator;
    var payload = std.ArrayList(u8).empty;
    defer payload.deinit(alloc);
    try payload.appendSlice(alloc,
        \\{"sessions":[
        \\{"id":"abc","alive":true,"activity":"busy","pid":42,
        \\ "title":"Release work","cwd":"D:/git/ghoztty","argv":"pwsh"},
        \\{"id":"def","alive":false,"activity":"idle","pid":7,"exit_code":137}
        \\]}
    );

    var owned = try decodeSessions(alloc, payload.items);
    defer owned.deinit();

    // Scribble over the frame the way the transport reuses its read buffer.
    @memset(payload.items, '#');

    try testing.expectEqual(@as(usize, 2), owned.sessions.len);
    try testing.expectEqualStrings("abc", owned.sessions[0].id);
    try testing.expectEqualStrings("busy", owned.sessions[0].activity);
    try testing.expectEqualStrings("Release work", owned.sessions[0].title.?);
    try testing.expectEqualStrings("D:/git/ghoztty", owned.sessions[0].cwd.?);
    try testing.expectEqualStrings("pwsh", owned.sessions[0].argv.?);
    try testing.expect(owned.sessions[0].alive);
    try testing.expectEqual(@as(i64, 42), owned.sessions[0].pid);

    try testing.expectEqualStrings("def", owned.sessions[1].id);
    try testing.expect(!owned.sessions[1].alive);
    try testing.expectEqual(@as(?i64, 137), owned.sessions[1].exit_code);
}

test "T710: a malformed pushed roster is an error, never a half-decoded list" {
    const alloc = testing.allocator;
    try testing.expectError(error.MalformedReply, decodeSessions(alloc, "not json"));
    try testing.expectError(error.MalformedReply, decodeSessions(alloc, "{"));
}

test "unsubscribeMetrics: clears the handler slot (no callback after)" {
    const alloc = testing.allocator;
    const h = try LifecycleHarness.create(alloc);
    defer h.destroy();
    const a = h.configure();
    a.metrics_push_count = 1;
    try h.start();

    var rec: MetricsRec = .{ .want = 1 };
    try h.conn.subscribeMetrics(500, &rec, MetricsRec.handler);
    rec.enough.timedWait(2 * std.time.ns_per_s) catch {};

    // Unsubscribe: the subscriber is removed under the write mutex, so no later
    // push can re-enter `rec` (which is about to leave scope).
    h.conn.unsubscribeMetrics(&rec);
    try testing.expectEqual(@as(usize, 0), h.conn.metricsSubscriberCount());

    // The agent recorded the unsub. On the wall-clock budget (T472), so a
    // loaded box cannot turn a slow round trip into a failure.
    var deadline = test_util.Deadline.start("the agent to record the metrics unsubscribe");
    while (!a.saw_metrics_unsub.load(.monotonic)) deadline.yield() catch break;
    try testing.expect(a.saw_metrics_unsub.load(.monotonic));

    // A second unsubscribe is a harmless no-op (nothing to remove, no frame).
    h.conn.unsubscribeMetrics(&rec);
    try testing.expectEqual(@as(usize, 0), h.conn.metricsSubscriberCount());
    try testing.expect(a.err == null);
}

/// A metrics handler that is still executing when the test unsubscribes —
/// the state the old code had no way to wait for.
const SlowMetricsRec = struct {
    entered: std.Thread.ResetEvent = .{},
    finished: std.atomic.Value(bool) = .{ .raw = false },
    hold_ns: u64 = 250 * std.time.ns_per_ms,

    fn handler(ctx: *anyopaque, host: protocol.HostMetrics) void {
        _ = host;
        const self: *SlowMetricsRec = @ptrCast(@alignCast(ctx));
        self.entered.set();
        std.Thread.sleep(self.hold_ns);
        self.finished.store(true, .release);
    }
};

test "T814: unsubscribeMetrics waits for a handler that is already running" {
    // The whole contract every caller leans on: ActivityMonitor.close and
    // dropProbeLink free the context the handler captures the instant this
    // returns. Clearing the slot alone did not buy that — dispatch reads the
    // slot under the lock, releases it, and only then calls — so a handler past
    // the unlock ran into freed memory. Before the drain this test sees
    // `finished == false`.
    const alloc = testing.allocator;
    const h = try LifecycleHarness.create(alloc);
    defer h.destroy();
    const a = h.configure();
    a.metrics_push_count = 1;
    try h.start();

    var rec: SlowMetricsRec = .{};
    try h.conn.subscribeMetrics(500, &rec, SlowMetricsRec.handler);
    try rec.entered.timedWait(5 * std.time.ns_per_s);

    h.conn.unsubscribeMetrics(&rec);
    try testing.expect(rec.finished.load(.acquire));
    try testing.expectEqual(@as(usize, 0), h.conn.metricsSubscriberCount());
    try testing.expect(a.err == null);
}

/// A handler that unsubscribes its OWN stream — the one case a drain must not
/// wait for, because it would be waiting on the stack frame it is standing on.
const SelfUnsubRec = struct {
    conn: *Connection = undefined,
    returned: std.Thread.ResetEvent = .{},

    fn handler(ctx: *anyopaque, host: protocol.HostMetrics) void {
        _ = host;
        const self: *SelfUnsubRec = @ptrCast(@alignCast(ctx));
        self.conn.unsubscribeMetrics(self);
        self.returned.set();
    }
};

test "T814: a handler may unsubscribe itself without deadlocking" {
    const alloc = testing.allocator;
    const h = try LifecycleHarness.create(alloc);
    defer h.destroy();
    const a = h.configure();
    a.metrics_push_count = 2;
    try h.start();

    var rec: SelfUnsubRec = .{ .conn = h.conn };
    try h.conn.subscribeMetrics(500, &rec, SelfUnsubRec.handler);
    try rec.returned.timedWait(5 * std.time.ns_per_s);

    h.conn.unsubscribeMetrics(&rec);
    try testing.expectEqual(@as(usize, 0), h.conn.metricsSubscriberCount());
    try testing.expect(a.err == null);
}

test "T1632: two subscribers on one connection both receive every push" {
    // The defect: a single handler slot, so the second panel's subscribe
    // overwrote the first's handler and the first panel's host-CPU gauge went
    // flat. Before the fan-out `a1.count` stays at 1 here.
    const alloc = testing.allocator;
    const h = try LifecycleHarness.create(alloc);
    defer h.destroy();
    const a = h.configure();
    a.metrics_push_count = 1; // one push per METRICS_SUB the agent sees
    try h.start();

    var first: MetricsRec = .{ .want = 1 };
    try h.conn.subscribeMetrics(1000, &first, MetricsRec.handler);
    try first.enough.timedWait(5 * std.time.ns_per_s);

    first.mutex.lock();
    first.want = 2;
    first.enough.reset();
    first.mutex.unlock();

    var second: MetricsRec = .{ .want = 1 };
    try h.conn.subscribeMetrics(500, &second, MetricsRec.handler);
    try second.enough.timedWait(5 * std.time.ns_per_s);
    // The push the second subscribe triggered reached the FIRST panel too.
    try first.enough.timedWait(5 * std.time.ns_per_s);
    try testing.expectEqual(@as(usize, 2), h.conn.metricsSubscriberCount());

    // The agent runs one pump per connection, so it is asked for the fastest
    // cadence any subscriber wants.
    try testing.expectEqual(@as(u32, 2), a.metrics_sub_frames.load(.acquire));
    try testing.expectEqual(@as(u32, 500), a.last_metrics_interval_ms.load(.monotonic));

    h.conn.unsubscribeMetrics(&second);
    h.conn.unsubscribeMetrics(&first);
    try testing.expect(a.err == null);
}

test "T1632: the first panel to close leaves the stream running for the other" {
    // The other half of the defect: unsubscribe used to send METRICS_UNSUB
    // unconditionally, stopping the agent's pump under every other subscriber.
    const alloc = testing.allocator;
    const h = try LifecycleHarness.create(alloc);
    defer h.destroy();
    const a = h.configure();
    a.metrics_push_count = 1;
    try h.start();

    var slow: MetricsRec = .{ .want = 1 };
    var fast: MetricsRec = .{ .want = 1 };
    try h.conn.subscribeMetrics(1000, &slow, MetricsRec.handler);
    try h.conn.subscribeMetrics(250, &fast, MetricsRec.handler);
    try fast.enough.timedWait(5 * std.time.ns_per_s);

    slow.mutex.lock();
    const before = slow.count;
    slow.want = before + 1;
    slow.enough.reset();
    slow.mutex.unlock();

    // Closing the fast panel: no METRICS_UNSUB, and the agent is re-armed at
    // the cadence the remaining panel asked for.
    h.conn.unsubscribeMetrics(&fast);
    try testing.expectEqual(@as(usize, 1), h.conn.metricsSubscriberCount());
    var deadline = test_util.Deadline.start("the agent to be re-armed at the remaining interval");
    while (a.metrics_sub_frames.load(.acquire) < 3) deadline.yield() catch break;
    try testing.expectEqual(@as(u32, 3), a.metrics_sub_frames.load(.acquire));
    try testing.expectEqual(@as(u32, 1000), a.last_metrics_interval_ms.load(.monotonic));
    try testing.expectEqual(@as(u32, 0), a.metrics_unsub_frames.load(.monotonic));

    // ...and the remaining panel still receives pushes.
    try slow.enough.timedWait(5 * std.time.ns_per_s);

    // The LAST one out stops the stream, exactly once.
    h.conn.unsubscribeMetrics(&slow);
    var deadline2 = test_util.Deadline.start("the agent to record the last metrics unsubscribe");
    while (a.metrics_unsub_frames.load(.monotonic) < 1) deadline2.yield() catch break;
    try testing.expectEqual(@as(u32, 1), a.metrics_unsub_frames.load(.monotonic));
    try testing.expectEqual(@as(usize, 0), h.conn.metricsSubscriberCount());
    try testing.expect(a.err == null);
}

test "T1632: a re-subscribe replaces the entry instead of adding a second one" {
    const alloc = testing.allocator;
    const h = try LifecycleHarness.create(alloc);
    defer h.destroy();
    const a = h.configure();
    a.metrics_push_count = 0;
    try h.start();

    var rec: MetricsRec = .{};
    try h.conn.subscribeMetrics(1000, &rec, MetricsRec.handler);
    try h.conn.subscribeMetrics(200, &rec, MetricsRec.handler);
    try testing.expectEqual(@as(usize, 1), h.conn.metricsSubscriberCount());
    h.conn.unsubscribeMetrics(&rec);
    try testing.expectEqual(@as(usize, 0), h.conn.metricsSubscriberCount());
    try testing.expect(a.err == null);
}

test "T1632: past the subscriber cap, subscribe fails rather than evicting anyone" {
    const alloc = testing.allocator;
    const h = try LifecycleHarness.create(alloc);
    defer h.destroy();
    const a = h.configure();
    a.metrics_push_count = 0;
    try h.start();

    var recs: [max_metrics_subscribers + 1]MetricsRec = @splat(.{});
    for (recs[0..max_metrics_subscribers]) |*r| try h.conn.subscribeMetrics(500, r, MetricsRec.handler);
    try testing.expectError(
        error.TooManySubscribers,
        h.conn.subscribeMetrics(500, &recs[max_metrics_subscribers], MetricsRec.handler),
    );
    try testing.expectEqual(@as(usize, max_metrics_subscribers), h.conn.metricsSubscriberCount());
    for (&recs) |*r| h.conn.unsubscribeMetrics(r);
    try testing.expectEqual(@as(usize, 0), h.conn.metricsSubscriberCount());
    try testing.expect(a.err == null);
}

/// A handler that unsubscribes a DIFFERENT subscriber once armed — from the
/// control-reader thread, where the unsubscribe cannot wait for the dispatch.
const CrossUnsubRec = struct {
    conn: *Connection = undefined,
    victim: std.atomic.Value(?*anyopaque) = .{ .raw = null },
    seen: std.Thread.ResetEvent = .{},
    fired: std.Thread.ResetEvent = .{},

    fn handler(ctx: *anyopaque, host: protocol.HostMetrics) void {
        _ = host;
        const self: *CrossUnsubRec = @ptrCast(@alignCast(ctx));
        self.seen.set();
        const v = self.victim.load(.acquire) orelse return;
        self.conn.unsubscribeMetrics(v);
        self.fired.set();
    }
};

test "T1632: a subscriber removed mid-fan-out is never called for that frame" {
    // The reader-thread unsubscribe returns without draining (it would wait on
    // itself), so the fan-out must re-check each subscriber before calling it
    // or it calls into a context the caller has already been told it may free.
    const alloc = testing.allocator;
    const h = try LifecycleHarness.create(alloc);
    defer h.destroy();
    const a = h.configure();
    a.metrics_push_count = 1;
    try h.start();

    var killer: CrossUnsubRec = .{ .conn = h.conn };
    var victim: MetricsRec = .{ .want = 1 };
    try h.conn.subscribeMetrics(500, &killer, CrossUnsubRec.handler);
    // Arm only after the killer's own push has been handled, so the push that
    // does the removing is the one the victim's subscribe triggers.
    try killer.seen.timedWait(5 * std.time.ns_per_s);
    killer.victim.store(&victim, .release);
    // Fan-out order is subscription order: killer runs first, removes victim.
    try h.conn.subscribeMetrics(500, &victim, MetricsRec.handler);
    try killer.fired.timedWait(5 * std.time.ns_per_s);

    // Unsubscribing from THIS thread drains, so the fan-out has finished.
    killer.victim.store(null, .release);
    h.conn.unsubscribeMetrics(&killer);
    victim.mutex.lock();
    const n = victim.count;
    victim.mutex.unlock();
    try testing.expectEqual(@as(u32, 0), n);
    try testing.expect(a.err == null);
}

/// Stands in for the control reader for the two push kinds the fake agent
/// cannot push: it enters a dispatch, parks until released, then leaves.
const FakeDispatch = struct {
    conn: *Connection = undefined,
    kind: PushKind = .session_cpu,
    entered: std.Thread.ResetEvent = .{},
    release: std.Thread.ResetEvent = .{},
    finished: std.atomic.Value(bool) = .{ .raw = false },

    fn run(self: *FakeDispatch) void {
        self.conn.write_mutex.lock();
        switch (self.kind) {
            .session_cpu => self.conn.pushEnter(.session_cpu),
            .sessions => self.conn.pushEnter(.sessions),
            .metrics => self.conn.pushEnter(.metrics),
            .control => self.conn.pushEnter(.control),
        }
        self.conn.write_mutex.unlock();
        self.entered.set();

        self.release.wait();
        self.finished.store(true, .release);
        switch (self.kind) {
            .session_cpu => self.conn.pushLeave(.session_cpu),
            .sessions => self.conn.pushLeave(.sessions),
            .metrics => self.conn.pushLeave(.metrics),
            .control => self.conn.pushLeave(.control),
        }
    }
};

test "T814: every push kind drains, and each waits only on its own" {
    const alloc = testing.allocator;
    const h = try LifecycleHarness.create(alloc);
    defer h.destroy();
    _ = h.configure();
    try h.start();

    inline for (.{ PushKind.session_cpu, PushKind.sessions, PushKind.control }) |kind| {
        var fake: FakeDispatch = .{ .conn = h.conn, .kind = kind };
        const t = try std.Thread.spawn(.{}, FakeDispatch.run, .{&fake});
        // Join LAST (defers unwind in reverse) and release FIRST, so an
        // assertion that fails below still lets the fake dispatch finish
        // instead of leaving it parked on `release` with `fake` going away.
        defer t.join();
        defer fake.release.set();
        try fake.entered.timedWait(5 * std.time.ns_per_s);

        // A DIFFERENT kind's unsubscribe must not be held up by this dispatch:
        // a metrics unsubscribe has no business waiting on a roster push.
        h.conn.unsubscribeMetrics(&fake);
        try testing.expect(!fake.finished.load(.acquire));

        fake.release.set();
        switch (kind) {
            .session_cpu => h.conn.unsubscribeSessionCpu(),
            .sessions => h.conn.unsubscribeSessions(),
            .control => h.conn.clearControlHandler(),
            .metrics => unreachable,
        }
        try testing.expect(fake.finished.load(.acquire));
    }
}

/// A control handler that parks inside its FIRST call, so a clear issued while
/// it is parked has a dispatch to wait for. Later calls return at once.
const SlowCtrlRec = struct {
    calls: std.atomic.Value(u32) = .{ .raw = 0 },
    entered: std.Thread.ResetEvent = .{},
    finished: std.atomic.Value(bool) = .{ .raw = false },
    hold_ns: u64 = 200 * std.time.ns_per_ms,

    fn handler(ctx: *anyopaque, conn: *Connection, frame: protocol.Frame) void {
        _ = conn;
        _ = frame;
        const self: *SlowCtrlRec = @ptrCast(@alignCast(ctx));
        if (self.calls.fetchAdd(1, .acq_rel) != 0) return;
        self.entered.set();
        std.Thread.sleep(self.hold_ns);
        self.finished.store(true, .release);
    }
};

test "T1638: clearControlHandler waits for a handler that is already running" {
    // Before T1638 there was no clear at all, and the reader read the slot with
    // no lock, so nothing could promise the registered ctx was safe to free.
    const alloc = testing.allocator;
    const h = try LifecycleHarness.create(alloc);
    defer h.destroy();
    const a = h.configure();
    a.metrics_push_count = 1; // a control frame for the handler to see
    try h.start();

    var rec: SlowCtrlRec = .{};
    h.conn.setControlHandler(&rec, SlowCtrlRec.handler);
    var metrics: MetricsRec = .{};
    try h.conn.subscribeMetrics(500, &metrics, MetricsRec.handler);
    try rec.entered.timedWait(5 * std.time.ns_per_s);

    h.conn.clearControlHandler();
    try testing.expect(rec.finished.load(.acquire));
    h.conn.unsubscribeMetrics(&metrics);
    try testing.expect(a.err == null);
}

/// A control handler that clears ITSELF on the control-reader thread — the
/// one case the drain must not wait for.
const SelfClearCtrlRec = struct {
    returned: std.Thread.ResetEvent = .{},

    fn handler(ctx: *anyopaque, conn: *Connection, frame: protocol.Frame) void {
        _ = frame;
        const self: *SelfClearCtrlRec = @ptrCast(@alignCast(ctx));
        conn.clearControlHandler();
        self.returned.set();
    }
};

test "T1638: a control handler may clear itself without deadlocking" {
    const alloc = testing.allocator;
    const h = try LifecycleHarness.create(alloc);
    defer h.destroy();
    const a = h.configure();
    a.metrics_push_count = 1;
    try h.start();

    var rec: SelfClearCtrlRec = .{};
    h.conn.setControlHandler(&rec, SelfClearCtrlRec.handler);
    var metrics: MetricsRec = .{};
    try h.conn.subscribeMetrics(500, &metrics, MetricsRec.handler);
    try rec.returned.timedWait(5 * std.time.ns_per_s);

    h.conn.clearControlHandler(); // nothing registered any more: a no-op
    h.conn.unsubscribeMetrics(&metrics);
    try testing.expect(a.err == null);
}
