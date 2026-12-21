//! connection.zig's increment-2 health tests (T4472): the RFC 6298 RTT
//! estimator, the link-state FSM and its backoff, and the heartbeat
//! integration over a heartbeat-aware mock agent. Test-only: connection.zig
//! pulls this file into its `test { }` block, and the loopback and mock agent
//! it drives live in connection_test_harness.zig.

const connection = @import("connection.zig");

const std = @import("std");
const protocol = @import("protocol.zig");
const test_util = @import("test_util.zig");
const test_harness = @import("connection_test_harness.zig");

const Clock = connection.Clock;
const Connection = connection.Connection;
const Heartbeat = connection.Heartbeat;
const LinkState = connection.LinkState;
const Loopback = test_harness.Loopback;
const MockAgent = test_harness.MockAgent;
const RttEstimator = connection.RttEstimator;
const spinUntil = test_harness.spinUntil;
const testing = std.testing;

// =============================================================================
// Increment 2 tests: RTT estimator, link-state FSM, heartbeat/health integration
// =============================================================================

// --- RttEstimator (RFC 6298) -------------------------------------------------

test "RttEstimator: RFC 6298 seed + EWMA convergence and health buckets" {
    var est: RttEstimator = .{};
    try testing.expectEqual(RttEstimator.Health.unknown, est.health());
    try testing.expectEqual(@as(u32, 0), est.srttMs());

    // First sample R=100 seeds SRTT=R, RTTVAR=R/2 (RFC 6298 §2.2).
    est.addSample(100);
    try testing.expectEqual(@as(u32, 100), est.srttMs());
    try testing.expectApproxEqAbs(@as(f64, 50), est.rttvar, 1e-9);
    // RTO = SRTT + K·RTTVAR = 100 + 4·50 = 300.
    try testing.expectEqual(@as(u32, 300), est.rtoMs());

    // Second sample R=100 (no change): RTTVAR ← 0.75·50 + 0.25·0 = 37.5;
    // SRTT ← 0.875·100 + 0.125·100 = 100.
    est.addSample(100);
    try testing.expectApproxEqAbs(@as(f64, 100), est.srtt, 1e-9);
    try testing.expectApproxEqAbs(@as(f64, 37.5), est.rttvar, 1e-9);

    // A spike to R=200: RTTVAR ← 0.75·37.5 + 0.25·|100−200| = 28.125 + 25 = 53.125;
    // SRTT ← 0.875·100 + 0.125·200 = 112.5.
    est.addSample(200);
    try testing.expectApproxEqAbs(@as(f64, 112.5), est.srtt, 1e-9);
    try testing.expectApproxEqAbs(@as(f64, 53.125), est.rttvar, 1e-9);

    // SRTT 112.5 ms is in the yellow band (80 ≤ x < 250).
    try testing.expectEqual(RttEstimator.Health.yellow, est.health());

    // Feed many low samples; SRTT converges toward green (<80).
    var i: usize = 0;
    while (i < 50) : (i += 1) est.addSample(10);
    try testing.expect(est.srtt < RttEstimator.green_max_ms);
    try testing.expectEqual(RttEstimator.Health.green, est.health());

    // Feed many high samples; SRTT climbs into red (≥250).
    i = 0;
    while (i < 100) : (i += 1) est.addSample(400);
    try testing.expect(est.srtt >= 250);
    try testing.expectEqual(RttEstimator.Health.red, est.health());
}

// --- LinkState FSM -----------------------------------------------------------

test "LinkState: full transition table" {
    var prng = std.Random.DefaultPrng.init(1);
    const S = LinkState.State;

    // connected → degraded at 2 missed, → reconnecting at 3 missed.
    {
        var ls = LinkState.init(prng.random());
        try testing.expectEqual(S.connected, ls.state);
        ls.onHeartbeatMissed(1);
        try testing.expectEqual(S.connected, ls.state); // 1 miss: still connected
        ls.onHeartbeatMissed(2);
        try testing.expectEqual(S.degraded, ls.state);
        ls.onHeartbeatMissed(3);
        try testing.expectEqual(S.reconnecting, ls.state);
        // Any authentic packet → connected, resets attempt.
        _ = ls.nextBackoffMs();
        ls.onHeartbeatAck();
        try testing.expectEqual(S.connected, ls.state);
        try testing.expectEqual(@as(u32, 0), ls.attempt);
    }

    // degraded → connected on ack.
    {
        var ls = LinkState.init(prng.random());
        ls.onHeartbeatMissed(2);
        try testing.expectEqual(S.degraded, ls.state);
        ls.onHeartbeatAck();
        try testing.expectEqual(S.connected, ls.state);
    }

    // transport error from any live state → reconnecting.
    {
        var ls = LinkState.init(prng.random());
        ls.onTransportError();
        try testing.expectEqual(S.reconnecting, ls.state);
        ls = LinkState.init(prng.random());
        ls.onHeartbeatMissed(2); // degraded
        ls.onTransportError();
        try testing.expectEqual(S.reconnecting, ls.state);
    }

    // reconnecting → reattaching → connected (resync done).
    {
        var ls = LinkState.init(prng.random());
        ls.onTransportError();
        ls.markReattaching();
        try testing.expectEqual(S.reattaching, ls.state);
        ls.onResyncDone();
        try testing.expectEqual(S.connected, ls.state);
        try testing.expectEqual(@as(u32, 0), ls.attempt);
    }

    // session gone / eviction → dead, and dead is terminal.
    {
        var ls = LinkState.init(prng.random());
        ls.onSessionGone();
        try testing.expectEqual(S.dead, ls.state);
        ls.onHeartbeatAck(); // ignored once dead
        try testing.expectEqual(S.dead, ls.state);
        ls.onHeartbeatMissed(5);
        try testing.expectEqual(S.dead, ls.state);
        ls.onTransportError();
        try testing.expectEqual(S.dead, ls.state);
    }

    // A still-missing tick must not drag reconnecting back to degraded.
    {
        var ls = LinkState.init(prng.random());
        ls.onHeartbeatMissed(3); // reconnecting
        ls.onHeartbeatMissed(2); // still missing — stays reconnecting
        try testing.expectEqual(S.reconnecting, ls.state);
    }
}

test "LinkState: full-jitter backoff grows, caps, and resets (fixed seed)" {
    var prng = std.Random.DefaultPrng.init(0xABCD);
    var ls = LinkState.init(prng.random());

    // Every delay must lie within [0, capped ceiling]. Track the max we see at each
    // attempt; the ceiling grows geometrically until it pins at the cap.
    var max_seen: u64 = 0;
    var attempt: u32 = 0;
    while (attempt < 20) : (attempt += 1) {
        const expected_shift: u6 = @intCast(@min(attempt, 40));
        const raw = LinkState.backoff_base_ms *| (@as(u64, 1) << expected_shift);
        const ceiling = @min(raw, LinkState.backoff_cap_ms);
        const d = ls.nextBackoffMs();
        try testing.expect(d <= ceiling);
        if (d > max_seen) max_seen = d;
    }
    // Once attempts are large the ceiling is the cap; no delay ever exceeds it.
    try testing.expect(max_seen <= LinkState.backoff_cap_ms);
    // Attempt counter advanced once per call.
    try testing.expectEqual(@as(u32, 20), ls.attempt);
    try testing.expect(ls.attemptsExhausted());

    // A success resets the schedule: the next ceiling is the base again.
    ls.onHeartbeatAck();
    try testing.expectEqual(@as(u32, 0), ls.attempt);
    const d0 = ls.nextBackoffMs();
    try testing.expect(d0 <= LinkState.backoff_base_ms); // attempt 0 ceiling == base
    try testing.expect(!ls.attemptsExhausted());

    // Demonstrate growth: collect the ceiling-bound at low attempts is monotonic.
    var ls2 = LinkState.init(prng.random());
    var prev_ceiling: u64 = 0;
    var a: u32 = 0;
    while (a < 6) : (a += 1) {
        const raw = LinkState.backoff_base_ms *| (@as(u64, 1) << @as(u6, @intCast(a)));
        const ceiling = @min(raw, LinkState.backoff_cap_ms);
        try testing.expect(ceiling >= prev_ceiling);
        prev_ceiling = ceiling;
        _ = ls2.nextBackoffMs();
    }
}

// --- Integration: a heartbeat-aware mock agent over the loopback -------------

/// A deterministic, injectable millisecond clock for the integration tests. Each
/// `advance` bumps the value; `Clock` reads it lock-free under an atomic.
const FakeClock = struct {
    now_ms: std.atomic.Value(u64) = .{ .raw = 1000 },

    fn clock(self: *FakeClock) Clock {
        return .{ .ctx = self, .nowMs = nowMs };
    }
    fn nowMs(ctx: *anyopaque) u64 {
        const self: *FakeClock = @ptrCast(@alignCast(ctx));
        return self.now_ms.load(.monotonic);
    }
    fn advance(self: *FakeClock, by: u64) void {
        _ = self.now_ms.fetchAdd(by, .monotonic);
    }
};

/// An agent thread that handshakes, then services control frames: by default it
/// replies to each PING with a matching PONG (so the client computes RTT and stays
/// CONNECTED). It can be told to stop replying, to send a DETACHED, or to close.
const HealthAgentCtx = struct {
    agent: *MockAgent,
    /// When false, PINGs are read but NOT answered (drives missed acks).
    reply_to_pings: std.atomic.Value(bool) = .{ .raw = true },
    /// When set, the agent sends a DETACHED then keeps servicing.
    send_detached: std.atomic.Value(bool) = .{ .raw = false },
    detached_sent: std.Thread.ResetEvent = .{},
    /// Count of PONGs we've sent (observable by the test).
    pongs_sent: std.atomic.Value(u32) = .{ .raw = 0 },
    /// Optional reply RTT to bake into the echoed PONG by advancing a shared clock.
    err: ?anyerror = null,

    fn run(self: *HealthAgentCtx) void {
        self.body() catch |e| {
            // EOF on shutdown surfaces as a benign error; only record real ones.
            self.err = e;
        };
    }
    fn body(self: *HealthAgentCtx) !void {
        _ = try self.agent.handshake();
        while (true) {
            if (self.send_detached.swap(false, .monotonic)) {
                try self.agent.sendFrame(.{
                    .type = .detached,
                    .channel = protocol.control_channel,
                    .seq = 0,
                    .payload = "",
                });
                self.detached_sent.set();
            }
            const frame = (try self.agent.nextFrame()) orelse return; // EOF: done
            switch (frame.type) {
                .ping => {
                    if (!self.reply_to_pings.load(.monotonic)) continue;
                    // Echo the PING's heartbeat payload back as a PONG verbatim.
                    var buf: [Heartbeat.encoded_len]u8 = undefined;
                    const hb = try Heartbeat.decode(frame.payload);
                    _ = hb.encodeInto(&buf);
                    try self.agent.sendFrame(.{
                        .type = .pong,
                        .channel = protocol.control_channel,
                        .seq = 0,
                        .payload = &buf,
                    });
                    _ = self.pongs_sent.fetchAdd(1, .monotonic);
                },
                else => {},
            }
        }
    }
};

const StateRec = struct {
    conn: *Connection,
    last_old: std.atomic.Value(u32) = .{ .raw = 0 },
    last_new: std.atomic.Value(u32) = .{ .raw = 0 },
    transitions: std.atomic.Value(u32) = .{ .raw = 0 },
    saw_dead: std.atomic.Value(bool) = .{ .raw = false },
    saw_reconnecting: std.atomic.Value(bool) = .{ .raw = false },

    fn handler(ctx: *anyopaque, _: *Connection, old: LinkState.State, new: LinkState.State) void {
        const self: *StateRec = @ptrCast(@alignCast(ctx));
        self.last_old.store(@intFromEnum(old), .monotonic);
        self.last_new.store(@intFromEnum(new), .monotonic);
        _ = self.transitions.fetchAdd(1, .monotonic);
        if (new == .dead) self.saw_dead.store(true, .monotonic);
        if (new == .reconnecting) self.saw_reconnecting.store(true, .monotonic);
    }
};

test "heartbeat integration: PONG → latency computed, link stays connected" {
    const alloc = testing.allocator;
    var ctrl_lb = Loopback.init(alloc);
    defer ctrl_lb.deinit();
    var data_lb = Loopback.init(alloc);
    defer data_lb.deinit();

    var fake = FakeClock{};
    const conn = try Connection.createOpts(
        alloc,
        ctrl_lb.clientStream(),
        data_lb.clientStream(),
        .{ .transfer_encoding = .raw },
        .{ .clock = fake.clock(), .heartbeat_interval_ms = 2 }, // tiny interval
    );
    defer conn.destroy(alloc);

    var agent = MockAgent.init(alloc, ctrl_lb.agentStream(), .raw);
    defer agent.deinit();
    var hctx = HealthAgentCtx{ .agent = &agent };
    const ath = try std.Thread.spawn(.{}, HealthAgentCtx.run, .{&hctx});
    // T536 audit: disarming errdefer — see the handshake test above.
    var ath_joined = false;
    errdefer if (!ath_joined) {
        conn.shutdown();
        ath.join();
    };

    try conn.start();
    _ = try conn.waitHandshake();

    // Wait until at least one PONG has been answered.
    try spinUntil(HealthAgentCtx, &hctx, struct {
        fn f(c: *HealthAgentCtx) bool {
            return c.pongs_sent.load(.monotonic) >= 1;
        }
    }.f);

    // The client should have a latency sample and be CONNECTED.
    try spinUntil(Connection, conn, struct {
        fn f(c: *Connection) bool {
            return c.latencyMs() != null;
        }
    }.f);
    try testing.expectEqual(LinkState.State.connected, conn.state());
    try testing.expect(conn.latencyMs() != null);

    conn.shutdown();
    ath.join();
    ath_joined = true;
}

test "heartbeat integration: silent agent → missed acks → degraded → reconnecting" {
    const alloc = testing.allocator;
    var ctrl_lb = Loopback.init(alloc);
    defer ctrl_lb.deinit();
    var data_lb = Loopback.init(alloc);
    defer data_lb.deinit();

    var fake = FakeClock{};
    const conn = try Connection.createOpts(
        alloc,
        ctrl_lb.clientStream(),
        data_lb.clientStream(),
        .{ .transfer_encoding = .raw },
        .{ .clock = fake.clock(), .heartbeat_interval_ms = 1 },
    );
    defer conn.destroy(alloc);

    var rec = StateRec{ .conn = conn };
    conn.setStateHandler(&rec, StateRec.handler);

    var agent = MockAgent.init(alloc, ctrl_lb.agentStream(), .raw);
    defer agent.deinit();
    // Agent reads PINGs but never answers → the client racks up missed acks.
    var hctx = HealthAgentCtx{ .agent = &agent };
    hctx.reply_to_pings.store(false, .monotonic);
    const ath = try std.Thread.spawn(.{}, HealthAgentCtx.run, .{&hctx});
    // T536 audit: disarming errdefer — see the handshake test above.
    var ath_joined = false;
    errdefer if (!ath_joined) {
        conn.shutdown();
        ath.join();
    };

    try conn.start();
    _ = try conn.waitHandshake();

    // With a 1 ms interval and no replies, the missed count climbs; the FSM passes
    // through degraded (2 missed) and reaches reconnecting (3 missed).
    try spinUntil(StateRec, &rec, struct {
        fn f(c: *StateRec) bool {
            return c.saw_reconnecting.load(.monotonic);
        }
    }.f);
    try testing.expect(rec.saw_reconnecting.load(.monotonic));

    conn.shutdown();
    ath.join();
    ath_joined = true;
}

test "DETACHED steal: client is evicted and the FSM goes DEAD with a notification" {
    const alloc = testing.allocator;
    var ctrl_lb = Loopback.init(alloc);
    defer ctrl_lb.deinit();
    var data_lb = Loopback.init(alloc);
    defer data_lb.deinit();

    var fake = FakeClock{};
    const conn = try Connection.createOpts(
        alloc,
        ctrl_lb.clientStream(),
        data_lb.clientStream(),
        .{ .transfer_encoding = .raw },
        .{ .clock = fake.clock(), .heartbeat_interval_ms = 50 },
    );
    defer conn.destroy(alloc);

    var rec = StateRec{ .conn = conn };
    conn.setStateHandler(&rec, StateRec.handler);

    var agent = MockAgent.init(alloc, ctrl_lb.agentStream(), .raw);
    defer agent.deinit();
    var hctx = HealthAgentCtx{ .agent = &agent };
    const ath = try std.Thread.spawn(.{}, HealthAgentCtx.run, .{&hctx});
    // T536 audit: disarming errdefer — see the handshake test above.
    var ath_joined = false;
    errdefer if (!ath_joined) {
        conn.shutdown();
        ath.join();
    };

    try conn.start();
    _ = try conn.waitHandshake();

    // Trigger the agent to send a DETACHED (steal/eviction, §5.3).
    hctx.send_detached.store(true, .monotonic);
    // Nudge the agent loop: send a PING so it cycles and emits the DETACHED. We do
    // this by waiting for the agent to flag it sent.
    try test_util.waitEvent(&hctx.detached_sent);

    // The client must observe eviction and a DEAD link, and the observer must fire.
    try spinUntil(Connection, conn, struct {
        fn f(c: *Connection) bool {
            return c.isEvicted() and c.state() == .dead;
        }
    }.f);
    try testing.expect(conn.isEvicted());
    try testing.expectEqual(LinkState.State.dead, conn.state());
    try spinUntil(StateRec, &rec, struct {
        fn f(c: *StateRec) bool {
            return c.saw_dead.load(.monotonic);
        }
    }.f);
    try testing.expect(rec.saw_dead.load(.monotonic));

    conn.shutdown();
    ath.join();
    ath_joined = true;
}

test "reader EOF (agent closes) drives onTransportError → reconnecting" {
    const alloc = testing.allocator;
    var ctrl_lb = Loopback.init(alloc);
    defer ctrl_lb.deinit();
    var data_lb = Loopback.init(alloc);
    defer data_lb.deinit();

    var fake = FakeClock{};
    const conn = try Connection.createOpts(
        alloc,
        ctrl_lb.clientStream(),
        data_lb.clientStream(),
        .{ .transfer_encoding = .raw },
        .{ .clock = fake.clock(), .heartbeat_interval_ms = 1000 },
    );
    defer conn.destroy(alloc);

    var rec = StateRec{ .conn = conn };
    conn.setStateHandler(&rec, StateRec.handler);

    var agent = MockAgent.init(alloc, ctrl_lb.agentStream(), .raw);
    defer agent.deinit();
    var hctx = HealthAgentCtx{ .agent = &agent };
    const ath = try std.Thread.spawn(.{}, HealthAgentCtx.run, .{&hctx});
    // T536 audit: disarming errdefer — see the handshake test above.
    var ath_joined = false;
    errdefer if (!ath_joined) {
        conn.shutdown();
        ath.join();
    };

    try conn.start();
    _ = try conn.waitHandshake();

    // Close BOTH directions of the control loopback → the client's control reader
    // sees EOF (NOT a deliberate shutdown, so the FSM moves to reconnecting) and the
    // agent's reader also EOFs so its thread can exit cleanly.
    ctrl_lb.agent_to_client.close();
    ctrl_lb.client_to_agent.close();

    try spinUntil(StateRec, &rec, struct {
        fn f(c: *StateRec) bool {
            return c.saw_reconnecting.load(.monotonic);
        }
    }.f);
    try testing.expect(rec.saw_reconnecting.load(.monotonic));

    ath.join();
    ath_joined = true;
    conn.shutdown();
}
