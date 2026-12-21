//! connection.zig's increment-3 channel lifecycle tests (T4473): OPEN and the
//! pane it returns, EXIT/DETACHED/META routing onto a pane's ring, RPC reply
//! wake-ups, and the queryCwd/probeSession round trips with their timeouts.
//! Test-only: connection.zig pulls this file into its `test { }` block, and
//! the lifecycle harness it drives lives in connection_test_harness.zig.

const connection = @import("connection.zig");

const std = @import("std");
const protocol = @import("protocol.zig");
const ring = @import("inbound_ring.zig");
const test_util = @import("test_util.zig");
const test_harness = @import("connection_test_harness.zig");

const Connection = connection.Connection;
const LifecycleHarness = test_harness.LifecycleHarness;
const PendingRpc = connection.PendingRpc;
const agentSendData = test_harness.agentSendData;
const drainChannel = test_harness.drainChannel;
const spinUntil = test_harness.spinUntil;
const testing = std.testing;

// =============================================================================
// Increment 3 tests: channel/session lifecycle, resync (§7.3), steal (§5.3),
// FLOW{pause} (§4.3)
// =============================================================================


test "openChannel: returns a pane with the agent's session_id/pid and routes DATA" {
    const alloc = testing.allocator;
    const h = try LifecycleHarness.create(alloc);
    defer h.destroy();
    const a = h.configure();
    a.session_id = "session-abc";
    a.pid = 9001;
    a.tty = "/dev/ttys014";
    try h.start();

    const pane = try h.conn.openChannel(.{ .rows = 24, .cols = 80, .command = "bash" });

    // The agent received a well-formed OPEN on the pane's channel id.
    try test_util.waitEvent(&a.saw_request);
    try testing.expectEqual(pane.id, a.seenChannel());
    // The pane carries the agent-assigned identity (incl. the wp3 tty).
    try testing.expectEqualStrings("session-abc", pane.session_id);
    try testing.expectEqual(@as(i64, 9001), pane.pid);
    try testing.expectEqualStrings("/dev/ttys014", pane.tty.?);

    // Subsequent agent DATA on that channel lands in the pane's ring.
    try agentSendData(&h.data_agent, pane.id, 0, "hello from the agent");
    var got: std.ArrayList(u8) = .empty;
    defer got.deinit(alloc);
    try drainChannel(pane.ring, &got, alloc, "hello from the agent".len);
    try testing.expectEqualStrings("hello from the agent", got.items);

    try testing.expect(a.err == null);
    // Teardown the pane explicitly (consumer has stopped draining: the test owns it).
    h.conn.closeChannel(pane);
}

test "EXIT frame: signals the pane's ring so the consumer can close the pane" {
    const alloc = testing.allocator;
    const h = try LifecycleHarness.create(alloc);
    defer h.destroy();
    const a = h.configure();
    a.session_id = "sess-exit";
    try h.start();

    const pane = try h.conn.openChannel(.{ .rows = 24, .cols = 80, .command = "bash" });
    try test_util.waitEvent(&a.saw_request);

    // Not exited until the agent reports it.
    try testing.expect(!pane.ring.isExited());

    // The agent frames EXIT on the per-session CONTROL channel (the pane's channel
    // id), ordered after any final DATA. The connection's control reader routes it
    // through `handleControlInternal` → `signalExit` on this pane's ring.
    try h.ctrl_agent.sendJson(.exit, pane.id, protocol.Exit{ .code = 137, .runtime_ms = 4242 });

    // The control thread observes the frame asynchronously; spin until it lands.
    const RingWait = struct {
        ring: *ring.Channel,
        fn done(self: *@This()) bool {
            return self.ring.isExited();
        }
    };
    var rw: RingWait = .{ .ring = pane.ring };
    try spinUntil(RingWait, &rw, RingWait.done);

    // The cached code/runtime are visible (acquire/release pairing in signalExit),
    // exactly what the Remote backend's drain coerces into `.child_exited`.
    try testing.expectEqual(@as(i64, 137), pane.ring.exit_code);
    try testing.expectEqual(@as(u64, 4242), pane.ring.runtime_ms);

    try testing.expect(a.err == null);
    h.conn.closeChannel(pane);
}

test "T1506: a DETACHED on a pane's channel marks only that pane taken; the connection stays up" {
    const alloc = testing.allocator;
    const h = try LifecycleHarness.create(alloc);
    defer h.destroy();
    const a = h.configure();
    a.unique_sessions = true;
    a.advertise_session_taken = true;
    try h.start();

    const taken = try h.conn.openChannel(.{ .rows = 24, .cols = 80, .command = "bash" });
    const other = try h.conn.openChannel(.{ .rows = 24, .cols = 80, .command = "bash" });
    try testing.expect(!taken.ring.isTaken());

    try h.ctrl_agent.sendJson(.detached, taken.id, protocol.Detached{});
    const RingWait = struct {
        ring: *ring.Channel,
        fn done(self: *@This()) bool {
            return self.ring.isTaken();
        }
    };
    var rw: RingWait = .{ .ring = taken.ring };
    try spinUntil(RingWait, &rw, RingWait.done);

    // Only that pane: the other pane on the same connection is untouched, and
    // the connection was NOT evicted (the pre-T1506 reading of any DETACHED).
    try testing.expect(!other.ring.isTaken());
    try testing.expect(!h.conn.evicted.load(.monotonic));
    // The other pane still streams.
    try agentSendData(&h.data_agent, other.id, 0, "still here");
    var got: std.ArrayList(u8) = .empty;
    defer got.deinit(alloc);
    try drainChannel(other.ring, &got, alloc, "still here".len);
    try testing.expectEqualStrings("still here", got.items);

    try testing.expect(a.err == null);
    h.conn.closeChannel(taken);
    h.conn.closeChannel(other);
}

test "T1506: without session_taken negotiated, a per-channel DETACHED marks no pane taken" {
    // Skew: an agent that never advertised the capability has no business
    // sending one; if it does, the client does not act on a meaning that was
    // never agreed.
    const alloc = testing.allocator;
    const h = try LifecycleHarness.create(alloc);
    defer h.destroy();
    const a = h.configure();
    a.advertise_session_taken = false;
    try h.start();

    const pane = try h.conn.openChannel(.{ .rows = 24, .cols = 80, .command = "bash" });
    try h.ctrl_agent.sendJson(.detached, pane.id, protocol.Detached{});
    // Then an EXIT on the same control lane: once it lands, the DETACHED
    // before it has been handled.
    try h.ctrl_agent.sendJson(.exit, pane.id, protocol.Exit{ .code = 0 });
    const RingWait = struct {
        ring: *ring.Channel,
        fn done(self: *@This()) bool {
            return self.ring.isExited();
        }
    };
    var rw: RingWait = .{ .ring = pane.ring };
    try spinUntil(RingWait, &rw, RingWait.done);
    try testing.expect(!pane.ring.isTaken());

    try testing.expect(a.err == null);
    h.conn.closeChannel(pane);
}

test "T403: every declared RPC reply wakes a parked caller; nothing else does" {
    // The generalized T96 oracle. T96 was one missing `switch` arm: the reply
    // reached the control reader and stopped there, so every close-by-id burned
    // its caller's full timeout and then reported failure over a session the
    // agent had already killed. Nothing anywhere said which frame types are
    // replies, so nothing could notice.
    //
    // This walks EVERY `FrameType` — not the reply set, the whole enum — parks a
    // caller on it, feeds the control reader a frame of that type, and asserts
    // delivery matches `protocol.isRpcReply` exactly.
    //
    // What it catches is an ARM that shadows the declaration and then forgets
    // to deliver. `.sessions` is that shape today and the only one: it needs
    // its own arm because one frame type carries both the LIST_SESSIONS reply
    // and the roster push, so its delivery is hand-written and can regress
    // independently of the set. Any future dual-purpose reply inherits the
    // same risk and the same coverage here.
    //
    // What it deliberately does NOT claim to catch is a reply removed from the
    // declaration: the reader dispatches FROM that declaration, so the two
    // cannot disagree. That direction is guarded at the other end, by
    // `rpcCall`'s `assert(protocol.isRpcReply(want))` — demote a reply and
    // every test that issues that RPC trips the assert by name.
    const alloc = testing.allocator;
    const h = try LifecycleHarness.create(alloc);
    defer h.destroy();

    inline for (@typeInfo(protocol.FrameType).@"enum".fields, 0..) |field, i| {
        const ftype: protocol.FrameType = @enumFromInt(field.value);
        // A distinct channel per type, and never the control channel: a
        // `sessions` frame there is the roster PUSH, not the LIST_SESSIONS
        // reply, and this test is about answers.
        const channel: u128 = 0x7403_0000 + i;

        var slot: PendingRpc = .{ .want = ftype, .reply_channel = channel };
        h.conn.rpc_mutex.lock();
        try h.conn.pending.put(alloc, channel, &slot);
        h.conn.rpc_mutex.unlock();

        h.conn.handleControlInternal(.{
            .type = ftype,
            .channel = channel,
            .seq = 0,
            .payload = "{}",
        });

        const delivered = slot.done.isSet();

        h.conn.rpc_mutex.lock();
        _ = h.conn.pending.remove(channel);
        h.conn.rpc_mutex.unlock();
        if (delivered) {
            if (slot.result) |owned| alloc.free(owned) else |_| {}
        }

        if (protocol.isRpcReply(ftype) != delivered) {
            std.debug.print(
                "frame type {s}: isRpcReply={}, but the control reader {s} the parked caller\n",
                .{ @tagName(ftype), protocol.isRpcReply(ftype), if (delivered) "woke" else "never woke" },
            );
            return error.RpcReplyDispatchMismatch;
        }
    }
}

test "META foreground_pid: routed to the pane's ring; unknown channel dropped (wp3)" {
    const alloc = testing.allocator;
    const h = try LifecycleHarness.create(alloc);
    defer h.destroy();
    const a = h.configure();
    a.session_id = "sess-fg";
    try h.start();

    const pane = try h.conn.openChannel(.{ .rows = 24, .cols = 80, .command = "bash" });
    try test_util.waitEvent(&a.saw_request);
    try testing.expectEqual(@as(i64, 0), pane.ring.foregroundPid());

    // The agent pushes META{foreground_pid} on the session channel when the pty
    // foreground group changes; the control reader signals the pane's ring.
    try h.ctrl_agent.sendJson(.meta, pane.id, protocol.Meta{ .foreground_pid = 7777 });
    const RingWait = struct {
        ring: *ring.Channel,
        fn done(self: *@This()) bool {
            return self.ring.foregroundPid() == 7777;
        }
    };
    var rw: RingWait = .{ .ring = pane.ring };
    try spinUntil(RingWait, &rw, RingWait.done);

    // A META with NO foreground_pid (title/cwd-only, or an older agent) must not
    // disturb the cached value; an unknown channel is dropped silently.
    try h.ctrl_agent.sendJson(.meta, pane.id, protocol.Meta{ .title = "hi" });
    try h.ctrl_agent.sendJson(.meta, 0xDEADBEEF, protocol.Meta{ .foreground_pid = 1 });

    // The link stays healthy: input still round-trips after those frames.
    try testing.expectEqual(@as(i64, 7777), pane.ring.foregroundPid());
    try testing.expect(a.err == null);
    h.conn.closeChannel(pane);
}

test "META cwd: routed to the pane's ring so a moved directory reaches the pane (T1583)" {
    const alloc = testing.allocator;
    const h = try LifecycleHarness.create(alloc);
    defer h.destroy();
    const a = h.configure();
    a.session_id = "sess-cwd";
    try h.start();

    const pane = try h.conn.openChannel(.{ .rows = 24, .cols = 80, .command = "cmd.exe" });
    try test_util.waitEvent(&a.saw_request);

    try h.ctrl_agent.sendJson(.meta, pane.id, protocol.Meta{ .cwd = "C:\\work\\moved" });
    const RingWait = struct {
        ring: *ring.Channel,
        seen: u32 = 0,
        out: [ring.Channel.max_cwd_len]u8 = undefined,
        got: ?[]const u8 = null,
        fn done(self: *@This()) bool {
            if (self.ring.takeCwd(&self.seen, &self.out)) |c| self.got = c;
            return self.got != null;
        }
    };
    var rw: RingWait = .{ .ring = pane.ring };
    try spinUntil(RingWait, &rw, RingWait.done);
    try testing.expectEqualStrings("C:\\work\\moved", rw.got.?);

    // A META carrying only other fields leaves the directory alone.
    try h.ctrl_agent.sendJson(.meta, pane.id, protocol.Meta{ .foreground_pid = 55 });
    const FgWait = struct {
        ring: *ring.Channel,
        fn done(self: *@This()) bool {
            return self.ring.foregroundPid() == 55;
        }
    };
    var fw: FgWait = .{ .ring = pane.ring };
    try spinUntil(FgWait, &fw, FgWait.done);
    try testing.expect(pane.ring.takeCwd(&rw.seen, &rw.out) == null);

    try testing.expect(a.err == null);
    h.conn.closeChannel(pane);
}

test "EXIT frame: an unknown channel id is dropped without crashing" {
    const alloc = testing.allocator;
    const h = try LifecycleHarness.create(alloc);
    defer h.destroy();
    try h.start();

    // No pane is registered for this channel; the control reader must drop the EXIT
    // (late/duplicate after teardown, or hostile id) and keep servicing the link.
    try h.ctrl_agent.sendJson(.exit, 0xDEADBEEF, protocol.Exit{ .code = 1, .runtime_ms = 0 });

    // The link is still healthy afterward: an OPEN still round-trips.
    h.configure().session_id = "still-alive";
    const pane = try h.conn.openChannel(.{ .rows = 24, .cols = 80 });
    try testing.expectEqualStrings("still-alive", pane.session_id);
    h.conn.closeChannel(pane);
}

test "queryCwd: returns the agent's reported path for a session" {
    const alloc = testing.allocator;
    const h = try LifecycleHarness.create(alloc);
    defer h.destroy();
    const a = h.configure();
    a.cwd_reply = "/private/tmp/work";
    try h.start();

    const cwd = try h.conn.queryCwd("sess-1");
    defer alloc.free(cwd);
    try testing.expectEqualStrings("/private/tmp/work", cwd);
}

test "queryCwd: agent reporting ok=false surfaces CwdUnavailable (no hang)" {
    const alloc = testing.allocator;
    const h = try LifecycleHarness.create(alloc);
    defer h.destroy();
    h.configure().cwd_reply = null; // agent replies CWD{ok=false}
    try h.start();

    try testing.expectError(error.CwdUnavailable, h.conn.queryCwd("sess-1"));
}

test "probeSession: tri-state — ok=true is alive regardless of found" {
    const alloc = testing.allocator;
    const h = try LifecycleHarness.create(alloc);
    defer h.destroy();
    h.configure().cwd_reply = "/private/tmp/work"; // ok=true
    try h.start();

    try testing.expectEqual(
        Connection.SessionProbe.alive,
        h.conn.probeSessionTimeout("sess-1", std.time.ns_per_s),
    );
}

test "probeSession: found=true with a failed cwd read is still alive (attachable)" {
    const alloc = testing.allocator;
    const h = try LifecycleHarness.create(alloc);
    defer h.destroy();
    const a = h.configure();
    a.cwd_reply = null; // ok=false (cwd read failed)…
    a.cwd_found = true; // …but the session exists
    try h.start();

    try testing.expectEqual(
        Connection.SessionProbe.alive,
        h.conn.probeSessionTimeout("sess-1", std.time.ns_per_s),
    );
}

test "probeSession: found=false is POSITIVE dead" {
    const alloc = testing.allocator;
    const h = try LifecycleHarness.create(alloc);
    defer h.destroy();
    const a = h.configure();
    a.cwd_reply = null;
    a.cwd_found = false;
    try h.start();

    try testing.expectEqual(
        Connection.SessionProbe.dead,
        h.conn.probeSessionTimeout("sess-1", std.time.ns_per_s),
    );
}

test "probeSession: an older agent (no found field) is INCONCLUSIVE, never dead" {
    const alloc = testing.allocator;
    const h = try LifecycleHarness.create(alloc);
    defer h.destroy();
    h.configure().cwd_reply = null; // ok=false, found omitted (old agent)
    try h.start();

    try testing.expectEqual(
        Connection.SessionProbe.unknown,
        h.conn.probeSessionTimeout("sess-1", std.time.ns_per_s),
    );
}

test "probeSession: a silent agent times out as unknown (no error, no hang)" {
    const alloc = testing.allocator;
    const h = try LifecycleHarness.createWithTimeout(alloc, 50 * std.time.ns_per_ms);
    defer h.destroy();
    h.configure().silent_cwd = true;
    try h.start();

    try testing.expectEqual(
        Connection.SessionProbe.unknown,
        h.conn.probeSessionTimeout("sess-1", 50 * std.time.ns_per_ms),
    );
}

test "queryCwd: a silent agent (no CWD reply) times out instead of deadlocking" {
    const alloc = testing.allocator;
    const h = try LifecycleHarness.createWithTimeout(alloc, 50 * std.time.ns_per_ms);
    defer h.destroy();
    h.configure().silent_cwd = true;
    try h.start();

    try testing.expectError(error.Timeout, h.conn.queryCwd("sess-1"));
}

test "queryCwdTimeout: explicit bound returns the path on a responsive agent" {
    const alloc = testing.allocator;
    // The connection's DEFAULT RPC timeout is the long production value; this
    // proves the EXPLICIT bound passed by the GUI path still returns the path
    // when the agent replies (a healthy agent answers in ms).
    const h = try LifecycleHarness.create(alloc);
    defer h.destroy();
    h.configure().cwd_reply = "C:\\Windows";
    try h.start();

    const cwd = try h.conn.queryCwdTimeout("sess-1", 1500 * std.time.ns_per_ms);
    defer alloc.free(cwd);
    try testing.expectEqualStrings("C:\\Windows", cwd);
}

test "queryCwdTimeout: a tight bound on a silent agent fails fast (GUI never stalls)" {
    const alloc = testing.allocator;
    // The GUI new-window/tab/split path passes a tight explicit bound so a slow
    // or wedged agent can't beachball. Prove the explicit bound (NOT the
    // connection's 10s default) governs: a silent agent returns error.Timeout
    // well under the default.
    const h = try LifecycleHarness.create(alloc);
    defer h.destroy();
    h.configure().silent_cwd = true;
    try h.start();

    const t = std.time.milliTimestamp();
    try testing.expectError(
        error.Timeout,
        h.conn.queryCwdTimeout("sess-1", 80 * std.time.ns_per_ms),
    );
    const elapsed = std.time.milliTimestamp() - t;
    try testing.expect(elapsed < 5_000);
}
