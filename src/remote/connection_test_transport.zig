//! connection.zig's increment-1 transport tests (T4471): the handshake,
//! inbound DATA routing, outbound DATA, control-frame dispatch and clean
//! shutdown. Test-only: connection.zig pulls this file into its `test { }`
//! block, and the fakes it drives live in connection_test_harness.zig.

const connection = @import("connection.zig");

const std = @import("std");
const protocol = @import("protocol.zig");
const ring = @import("inbound_ring.zig");
const test_util = @import("test_util.zig");
const test_harness = @import("connection_test_harness.zig");

const Allocator = connection.Allocator;
const Connection = connection.Connection;
const HandshakeAgentCtx = test_harness.HandshakeAgentCtx;
const Loopback = test_harness.Loopback;
const MockAgent = test_harness.MockAgent;
const Pane = connection.Pane;
const agentSendData = test_harness.agentSendData;
const agentSendRepaint = test_harness.agentSendRepaint;
const all_encodings = test_harness.all_encodings;
const drainChannel = test_harness.drainChannel;
const streamPosAfter = connection.streamPosAfter;
const testing = std.testing;

// --- Test 1: handshake --------------------------------------------------------

test "handshake: client negotiates encoding/version, agent sees client HELLO" {
    const alloc = testing.allocator;
    for (all_encodings) |enc| {
        var ctrl_lb = Loopback.init(alloc);
        defer ctrl_lb.deinit();
        var data_lb = Loopback.init(alloc);
        defer data_lb.deinit();

        const hello: protocol.Hello = .{ .transfer_encoding = enc };
        const conn = try Connection.create(
            alloc,
            ctrl_lb.clientStream(),
            data_lb.clientStream(),
            hello,
        );
        defer conn.destroy(alloc);

        var agent = MockAgent.init(alloc, ctrl_lb.agentStream(), enc);
        defer agent.deinit();
        var actx: HandshakeAgentCtx = .{ .agent = &agent };
        const ath = try std.Thread.spawn(.{}, HandshakeAgentCtx.run, .{&actx});
        // T536 audit: without this, a failed start/handshake leaked the agent
        // thread parked on a loopback read — it then wrote its err field into
        // this dead stack frame while the NEXT test owned the memory. Same
        // disarming shape as the inbound-routing test (a second join is UB).
        var ath_joined = false;
        errdefer if (!ath_joined) {
            conn.shutdown();
            ath.join();
        };

        try conn.start();
        const neg = try conn.waitHandshake();
        ath.join();
        ath_joined = true;

        try testing.expectEqual(enc, neg.transfer_encoding);
        try testing.expectEqual(protocol.proto_version, neg.proto_version);
        try testing.expect(actx.err == null);
        try testing.expectEqual(enc, actx.saw_encoding);

        conn.shutdown();
    }
}

const FlavorAgentCtx = struct {
    agent: *MockAgent,
    /// The wire spelling this mock agent reports, or null for an agent too old
    /// to report one.
    flavor: ?[]const u8,
    err: ?anyerror = null,
    fn run(self: *FlavorAgentCtx) void {
        _ = self.agent.handshakeFull(&.{}, self.flavor) catch |e| {
            self.err = e;
        };
    }
};

test "handshake: the agent's pty flavour crosses the wire in both directions (T471)" {
    const alloc = testing.allocator;

    // What the agent says → what a pane on this connection believes its child
    // runs on. The last two are the skew cases: an agent from before the field
    // existed, and one naming a flavour this build has never heard of. Both must
    // land on null, which the guard reads as "assume this machine's" — i.e. the
    // pre-T471 behaviour, never a wrong positive answer.
    const cases = [_]struct { said: ?[]const u8, want: ?protocol.PtyFlavor }{
        .{ .said = "posix", .want = .posix },
        .{ .said = "conpty", .want = .conpty },
        .{ .said = null, .want = null },
        .{ .said = "tty37", .want = null },
    };

    for (cases) |c| {
        var ctrl_lb = Loopback.init(alloc);
        defer ctrl_lb.deinit();
        var data_lb = Loopback.init(alloc);
        defer data_lb.deinit();

        const conn = try Connection.create(
            alloc,
            ctrl_lb.clientStream(),
            data_lb.clientStream(),
            .{ .transfer_encoding = .raw },
        );
        defer conn.destroy(alloc);

        var agent = MockAgent.init(alloc, ctrl_lb.agentStream(), .raw);
        defer agent.deinit();
        var actx: FlavorAgentCtx = .{ .agent = &agent, .flavor = c.said };
        const ath = try std.Thread.spawn(.{}, FlavorAgentCtx.run, .{&actx});
        // T536 audit: disarming errdefer — see the handshake test above.
        var ath_joined = false;
        errdefer if (!ath_joined) {
            conn.shutdown();
            ath.join();
        };

        try conn.start();
        _ = try conn.waitHandshake();
        ath.join();
        ath_joined = true;
        try testing.expect(actx.err == null);

        // The peer's answer, which is what a cross-OS pane hangs its scrollback
        // guard on.
        try testing.expectEqual(c.want, conn.peerPtyFlavor());

        // And the other direction: we report OUR flavour unasked, so an agent
        // that ever wants it does not need a second wire change to get it.
        try testing.expectEqual(protocol.PtyFlavor.local, agent.saw_pty_flavor.?);

        conn.shutdown();
    }
}

// --- Test 2: inbound DATA routing --------------------------------------------

const InboundAgentCtx = struct {
    agent: *MockAgent,
    channel: u128,
    err: ?anyerror = null,
    fn run(self: *InboundAgentCtx) void {
        self.body() catch |e| {
            self.err = e;
        };
    }
    fn body(self: *InboundAgentCtx) !void {
        _ = try self.agent.handshake();
    }
};

test "T739: streamPosAfter — a repaint's bytes never advance the stream position" {
    // The measured attach burst, with the numbers from the T739 report: the
    // client resumes at 1714 (the agent's head), and the agent injects a 169-byte
    // grid-snapshot repaint anchored there. Counting those bytes is what recorded
    // 1883 and made the NEXT attach get clamped back to the head.
    try testing.expectEqual(@as(u64, 1714), streamPosAfter(1714, 1714, 169, true));
    // The same frame as ordinary stream data — the shape an OLDER agent sends,
    // where 1883 is the honest reading of what is on the wire and the client has
    // no way to know better. This is the pre-T739 behavior the skew degrades to.
    try testing.expectEqual(@as(u64, 1883), streamPosAfter(1714, 1714, 169, false));

    // A gap-fill: real stream bytes, anchored where we left off.
    try testing.expectEqual(@as(u64, 1200), streamPosAfter(1000, 1000, 200, false));
    // ...then the repaint at the head leaves it exactly there. That equality is
    // the whole point: the recorded offset now IS the agent's head.
    try testing.expectEqual(@as(u64, 1200), streamPosAfter(1200, 1200, 169, true));
    // ...and live output from the head advances it again.
    try testing.expectEqual(@as(u64, 1250), streamPosAfter(1200, 1200, 50, false));

    // The scrollback-lost marker: anchored at the resume point, which is where
    // we already are, so it moves nothing — and the replay that follows it comes
    // from the ring's base, ABOVE the evicted range, so the position jumps the
    // hole instead of counting bytes across it.
    try testing.expectEqual(@as(u64, 1000), streamPosAfter(1000, 1000, 45, true));
    try testing.expectEqual(@as(u64, 5000), streamPosAfter(1000, 4000, 1000, false));

    // Never backwards: a resync leftover wholly below where we are.
    try testing.expectEqual(@as(u64, 5000), streamPosAfter(5000, 100, 50, false));
    try testing.expectEqual(@as(u64, 5000), streamPosAfter(5000, 100, 50, true));

    // Only the bytes the ring ACCEPTED count. A push the ring had no room for
    // leaves the position short, which replays a byte twice rather than skipping
    // it — the safe direction.
    try testing.expectEqual(@as(u64, 1010), streamPosAfter(1000, 1000, 10, false));
    try testing.expectEqual(@as(u64, 1000), streamPosAfter(1000, 1000, 0, false));
}

test "T739: an injected repaint is rendered like DATA but advances no offset" {
    const alloc = testing.allocator;
    var ctrl_lb = Loopback.init(alloc);
    defer ctrl_lb.deinit();
    var data_lb = Loopback.init(alloc);
    defer data_lb.deinit();

    const ch_id: u128 = 0x7739;
    var ch = try ring.Channel.init(alloc, ch_id, .{ .capacity = 4096 });
    defer ch.deinit(alloc);

    const conn = try Connection.create(
        alloc,
        ctrl_lb.clientStream(),
        data_lb.clientStream(),
        .{ .transfer_encoding = .raw },
    );
    defer conn.destroy(alloc);
    try conn.registerChannel(&ch);

    var ctrl_agent = MockAgent.init(alloc, ctrl_lb.agentStream(), .raw);
    defer ctrl_agent.deinit();
    var ictx: InboundAgentCtx = .{ .agent = &ctrl_agent, .channel = ch_id };
    const ath = try std.Thread.spawn(.{}, InboundAgentCtx.run, .{&ictx});
    var ath_joined = false;
    errdefer if (!ath_joined) {
        conn.shutdown();
        ath.join();
    };

    try conn.start();
    _ = try conn.waitHandshake();
    ath.join();
    ath_joined = true;

    // A tracked pane is what carries the position; the ring alone cannot.
    const sid = try alloc.dupe(u8, "s739");
    const pane = try alloc.create(Pane);
    pane.* = .{
        .id = ch_id,
        .session_id = sid,
        .pid = 0,
        .ring = &ch,
        .stream_pos = .init(100),
    };
    try conn.trackPane(pane);
    // Untrack + free on EVERY exit, failure included, and BEFORE `conn`'s
    // destroy defer fires (LIFO): a pane still tracked at destroy gets its
    // ring freed with `alloc.destroy(pane.ring)`, and THIS pane's ring is
    // `&ch` — a stack address, so that path is an invalid free, and `ch`'s
    // own deinit defer then double-frees the ring buffer (T536 audit). The
    // remove is under `panes_mutex`, the same lock the data reader's lookup
    // holds, so a live reader never sees the freed pane.
    defer {
        conn.panes_mutex.lock();
        _ = conn.panes.remove(ch_id);
        conn.panes_mutex.unlock();
        alloc.free(sid);
        alloc.destroy(pane);
    }

    var data_agent = MockAgent.init(alloc, data_lb.agentStream(), .raw);
    defer data_agent.deinit();

    // Gap-fill, then the repaint anchored at the head it produced.
    try agentSendData(&data_agent, ch_id, 100, "gap");
    try agentSendRepaint(&data_agent, ch_id, 103, "REPAINT");

    var got: std.ArrayList(u8) = .empty;
    defer got.deinit(alloc);
    try drainChannel(&ch, &got, alloc, "gapREPAINT".len);
    // The repaint is rendered: its bytes reach the pane exactly like DATA's.
    try testing.expectEqualStrings("gapREPAINT", got.items);

    // ...but the position stops at the head. Counting the repaint would say 110,
    // which is past everything the session ever produced.
    // On the budget rather than a spin count (T472): a `break` on the deadline
    // hands the failure to `expectEqual`, which prints both positions.
    var deadline = test_util.Deadline.start("the pane position to settle at the agent's head after a repaint");
    while (pane.streamPos() != 103) deadline.yield() catch break;
    try testing.expectEqual(@as(u64, 103), pane.streamPos());

    // Live output from the head advances it again — the repaint cost nothing.
    try agentSendData(&data_agent, ch_id, 103, "live");
    deadline = test_util.Deadline.start("the pane position to advance again on live output past the repaint");
    while (pane.streamPos() != 107) deadline.yield() catch break;
    try testing.expectEqual(@as(u64, 107), pane.streamPos());

    conn.shutdown();
    // Deregister only after shutdown (the data reader has joined) so the
    // stack-owned ring is safe. `teardownPane` is not usable here — it frees a
    // heap ring this test does not have. The pane itself is untracked and
    // freed by the paired defer above, on success and failure alike.
    conn.deregisterChannel(ch_id);
}

const T1999Wakes = struct {
    n: std.atomic.Value(u32) = .init(0),
    fn wake(ctx: *anyopaque) void {
        const self: *T1999Wakes = @ptrCast(@alignCast(ctx));
        _ = self.n.fetchAdd(1, .seq_cst);
    }
    fn waker(self: *T1999Wakes) ring.Waker {
        return .{ .ctx = self, .wakeFn = wake };
    }
};

test "T1999: a frame between push and publish is not adoptable, and its publish wakes a waiting consumer" {
    const alloc = testing.allocator;
    var wakes: T1999Wakes = .{};
    var ch = try ring.Channel.init(alloc, 0x1999, .{ .capacity = 256, .waker = wakes.waker() });
    defer ch.deinit(alloc);
    var pane: Pane = .{ .id = 0x1999, .session_id = &.{}, .pid = 0, .ring = &ch, .stream_pos = .init(100) };

    try testing.expect(pane.streamSnapshot().settled);

    // The data reader's order: count the frame, push it, publish its position.
    pane.beginRoute();
    _ = ch.push("0123456789abcdef");
    const pushed_wakes = wakes.n.load(.seq_cst);

    // The consumer parses the frame and pops empty BEFORE the publish: that
    // snapshot says 100 while 16 more bytes are parsed — it must not be taken.
    var buf: [64]u8 = undefined;
    const snap = pane.streamSnapshot();
    try testing.expectEqual(@as(usize, 16), ch.pop(&buf).read);
    try testing.expectEqual(@as(usize, 0), ch.pop(&buf).read);
    try testing.expect(!snap.settled);
    try testing.expectEqual(@as(u64, 100), snap.pos);
    // Still in flight, so no retry: wait for the wake.
    try testing.expect(!pane.requestAdoptWake());

    pane.finishRoute(116, true);
    try testing.expectEqual(pushed_wakes + 1, wakes.n.load(.seq_cst));
    const after = pane.streamSnapshot();
    try testing.expect(after.settled);
    try testing.expectEqual(@as(u64, 116), after.pos);

    // Nobody waiting: a publish wakes nobody.
    pane.beginRoute();
    pane.finishRoute(116, true);
    try testing.expectEqual(pushed_wakes + 1, wakes.n.load(.seq_cst));

    // A publish for a frame counted against ANOTHER pane (the channel was
    // re-registered between the push and the publish) leaves this one's own
    // in-flight frame counted.
    pane.beginRoute();
    pane.finishRoute(116, false);
    try testing.expect(!pane.streamSnapshot().settled);
    pane.finishRoute(116, true);
    try testing.expect(pane.streamSnapshot().settled);
    // ...and a stray uncounted publish never wraps the count below zero.
    pane.finishRoute(116, true);
    try testing.expect(pane.streamSnapshot().settled);
}

test "T1999: under a live producer, every adopted position equals the bytes parsed" {
    // The race itself, on two threads: a producer routing 16-byte frames exactly
    // the way `routeInboundData` does, and a consumer draining the way
    // `drainRing` does. Before T1999 the consumer took the position on any empty
    // pop and, on a busy pane, adopted one a frame short of what it had parsed.
    const alloc = testing.allocator;
    var ch = try ring.Channel.init(alloc, 0x1999, .{ .capacity = 4096 });
    defer ch.deinit(alloc);
    var pane: Pane = .{ .id = 0x1999, .session_id = &.{}, .pid = 0, .ring = &ch };

    const frames: u64 = 20_000;
    const frame = "0123456789abcdef";
    const Producer = struct {
        fn run(p: *Pane, c: *ring.Channel) void {
            var pos: u64 = 0;
            var i: u64 = 0;
            while (i < frames) : (i += 1) {
                p.beginRoute();
                const w = c.push(frame).written;
                // Widen the push->publish gap the way a descheduled reader would.
                if (i % 64 == 0) std.Thread.yield() catch {};
                pos = streamPosAfter(pos, pos, w, false);
                p.finishRoute(pos, true);
            }
        }
    };
    const th = try std.Thread.spawn(.{}, Producer.run, .{ &pane, &ch });
    // A failed expectation below returns while the producer still writes to
    // `pane` and `ch` on this frame; join it first. The producer never blocks
    // (a full ring just accepts fewer bytes), so the join always returns.
    var th_joined = false;
    errdefer if (!th_joined) th.join();

    var parsed: u64 = 0;
    var adopted: u64 = 0;
    var buf: [1024]u8 = undefined;
    const total = frames * frame.len;
    var deadline = test_util.Deadline.start("the consumer to drain every frame");
    while (true) {
        const snap = pane.streamSnapshot();
        const read = ch.pop(&buf).read;
        if (read > 0) {
            parsed += read;
            continue;
        }
        if (snap.settled) {
            // The whole fix: an adoptable position is exactly what was parsed.
            try testing.expectEqual(parsed, snap.pos);
            adopted += 1;
            if (parsed == total) break;
        } else _ = pane.requestAdoptWake();
        deadline.yield() catch break;
    }
    th.join();
    th_joined = true;
    try testing.expectEqual(total, parsed);
    try testing.expect(adopted > 0);
}

test "T804: data that lands before the pane is tracked still carries its position" {
    // The ATTACH race, on the accounting side. ATTACHED arrives on the control
    // lane and the gap-fill replay + injected repaint on the data lane, so those
    // frames routinely reach the connection before `trackPane` runs. Their bytes
    // were never lost — `ChannelTable.pending` holds them and `register` flushes
    // them — but the POSITION they imply was, and `.stream_pos = .init(resume_at)`
    // then wrote the pre-attach number over it.
    //
    // Measured on the box (T804) against a peer that does not repaint after an
    // attach: the injected repaint's bytes advanced nothing whether they were
    // LABELLED as a repaint or not, so the whole point of the 0x15 opcode was
    // inert on that path — the right answer for the wrong reason. The same drop
    // applied to the replay, which IS stream data: its position forgotten, the
    // next attach resumes below it and the agent sends it again.
    const alloc = testing.allocator;
    var ctrl_lb = Loopback.init(alloc);
    defer ctrl_lb.deinit();
    var data_lb = Loopback.init(alloc);
    defer data_lb.deinit();

    const ch_id: u128 = 0x804;
    var ch = try ring.Channel.init(alloc, ch_id, .{ .capacity = 4096 });
    defer ch.deinit(alloc);

    const conn = try Connection.create(
        alloc,
        ctrl_lb.clientStream(),
        data_lb.clientStream(),
        .{ .transfer_encoding = .raw },
    );
    defer conn.destroy(alloc);

    var ctrl_agent = MockAgent.init(alloc, ctrl_lb.agentStream(), .raw);
    defer ctrl_agent.deinit();
    var ictx: InboundAgentCtx = .{ .agent = &ctrl_agent, .channel = ch_id };
    const ath = try std.Thread.spawn(.{}, InboundAgentCtx.run, .{&ictx});
    var ath_joined = false;
    errdefer if (!ath_joined) {
        conn.shutdown();
        ath.join();
    };

    try conn.start();
    _ = try conn.waitHandshake();
    ath.join();
    ath_joined = true;

    var data_agent = MockAgent.init(alloc, data_lb.agentStream(), .raw);
    defer data_agent.deinit();

    // Deliberately BEFORE `registerChannel`: these are `.buffered` pushes, which
    // is the whole race. Gap-fill of 3 bytes from 100, then the agent's repaint
    // anchored at the head those bytes produced.
    try agentSendData(&data_agent, ch_id, 100, "gap");
    try agentSendRepaint(&data_agent, ch_id, 103, "REPAINT");

    // The connection has to have SEEN them before the pane exists, or this test
    // would be asserting the ordinary tracked path by accident.
    var deadline = test_util.Deadline.start("the connection to record the pre-pane position for the early gap-fill");
    while (earlyPosFor(conn, ch_id) != 103) deadline.yield() catch break;
    try testing.expectEqual(@as(u64, 103), earlyPosFor(conn, ch_id));

    try conn.registerChannel(&ch);

    // The pane an ATTACH at 100 builds: its own position is the offset the agent
    // honored, which knows nothing about the three bytes already in the buffer.
    const sid = try alloc.dupe(u8, "s804");
    const pane = try alloc.create(Pane);
    pane.* = .{
        .id = ch_id,
        .session_id = sid,
        .pid = 0,
        .ring = &ch,
        .stream_pos = .init(100),
    };
    try conn.trackPane(pane);
    defer {
        conn.panes_mutex.lock();
        _ = conn.panes.remove(ch_id);
        conn.panes_mutex.unlock();
        alloc.free(sid);
        alloc.destroy(pane);
    }

    // Adopted: the replay's bytes counted, the repaint's did not.
    try testing.expectEqual(@as(u64, 103), pane.streamPos());
    // ...and the entry is consumed, so nothing can adopt it twice.
    try testing.expectEqual(@as(u64, 0), earlyPosFor(conn, ch_id));

    // The bytes themselves still arrive, in order, exactly as before.
    var got: std.ArrayList(u8) = .empty;
    defer got.deinit(alloc);
    try drainChannel(&ch, &got, alloc, "gapREPAINT".len);
    try testing.expectEqualStrings("gapREPAINT", got.items);

    conn.shutdown();
    conn.deregisterChannel(ch_id);
}

test "T804: an adopted early position never pulls a pane backwards" {
    // The clamp's direction (T532) has to survive the adoption: a raced-in frame
    // from a stream the attach REJECTED must not drag the pane's position down
    // into it. `trackPane` folds with `@max`, so a pane that resumed above the
    // buffered bytes keeps its own number.
    const alloc = testing.allocator;
    var ctrl_lb = Loopback.init(alloc);
    defer ctrl_lb.deinit();
    var data_lb = Loopback.init(alloc);
    defer data_lb.deinit();

    const ch_id: u128 = 0x8041;
    var ch = try ring.Channel.init(alloc, ch_id, .{ .capacity = 4096 });
    defer ch.deinit(alloc);

    const conn = try Connection.create(
        alloc,
        ctrl_lb.clientStream(),
        data_lb.clientStream(),
        .{ .transfer_encoding = .raw },
    );
    defer conn.destroy(alloc);

    var ctrl_agent = MockAgent.init(alloc, ctrl_lb.agentStream(), .raw);
    defer ctrl_agent.deinit();
    var ictx: InboundAgentCtx = .{ .agent = &ctrl_agent, .channel = ch_id };
    const ath = try std.Thread.spawn(.{}, InboundAgentCtx.run, .{&ictx});
    var ath_joined = false;
    errdefer if (!ath_joined) {
        conn.shutdown();
        ath.join();
    };
    try conn.start();
    _ = try conn.waitHandshake();
    ath.join();
    ath_joined = true;

    var data_agent = MockAgent.init(alloc, data_lb.agentStream(), .raw);
    defer data_agent.deinit();
    try agentSendData(&data_agent, ch_id, 10, "old");

    var deadline = test_util.Deadline.start("the connection to record the pre-pane position for the stale early data");
    while (earlyPosFor(conn, ch_id) != 13) deadline.yield() catch break;
    try testing.expectEqual(@as(u64, 13), earlyPosFor(conn, ch_id));

    try conn.registerChannel(&ch);
    const sid = try alloc.dupe(u8, "s8041");
    const pane = try alloc.create(Pane);
    pane.* = .{
        .id = ch_id,
        .session_id = sid,
        .pid = 0,
        .ring = &ch,
        .stream_pos = .init(900),
    };
    try conn.trackPane(pane);
    defer {
        conn.panes_mutex.lock();
        _ = conn.panes.remove(ch_id);
        conn.panes_mutex.unlock();
        alloc.free(sid);
        alloc.destroy(pane);
    }
    try testing.expectEqual(@as(u64, 900), pane.streamPos());

    conn.shutdown();
    conn.deregisterChannel(ch_id);
}

/// Test helper: the pre-pane stream position recorded for `id`, or 0 if none.
fn earlyPosFor(conn: *Connection, id: u128) u64 {
    conn.panes_mutex.lock();
    defer conn.panes_mutex.unlock();
    return conn.early_stream_pos.get(id) orelse 0;
}

test "T811: destroy frees a still-tracked pane's tty too, not just its ring and id" {
    const alloc = testing.allocator;
    var ctrl_lb = Loopback.init(alloc);
    defer ctrl_lb.deinit();
    var data_lb = Loopback.init(alloc);
    defer data_lb.deinit();

    const conn = try Connection.create(
        alloc,
        ctrl_lb.clientStream(),
        data_lb.clientStream(),
        .{ .transfer_encoding = .raw },
    );

    // A pane shaped exactly as `openChannel`/`attachChannel` build one: heap ring,
    // duped session id, duped agent-side tty path. Never closed or detached, so
    // the connection still owns all four allocations when it goes away — the path
    // a dropped link with attached panes takes.
    const ch_id: u128 = 0x811;
    const ch = try alloc.create(ring.Channel);
    ch.* = try ring.Channel.init(alloc, ch_id, .{ .capacity = 256 });
    try conn.registerChannel(ch);

    const pane = try alloc.create(Pane);
    pane.* = .{
        .id = ch_id,
        .session_id = try alloc.dupe(u8, "s811"),
        .pid = 0,
        .tty = try alloc.dupe(u8, "/dev/ttys811"),
        .ring = ch,
    };
    try conn.trackPane(pane);

    // The assertion is the allocator's: `testing.allocator` fails the test if any
    // of the four survives. Before T811 the tty did.
    conn.destroy(alloc);
}

test "inbound DATA routing: bytes land in the right channel; unknown is dropped" {
    const alloc = testing.allocator;
    for (all_encodings) |enc| {
        var ctrl_lb = Loopback.init(alloc);
        defer ctrl_lb.deinit();
        var data_lb = Loopback.init(alloc);
        defer data_lb.deinit();

        // The channel is created BEFORE the connection so its `deinit` defer
        // runs LAST: defers are LIFO, so the connection — whose data reader
        // pushes into this ring — is torn down first. Registered the other way
        // round, an early `return` from the body freed the ring under a live
        // reader thread (T693).
        const ch_id: u128 = 0x1234_5678;
        var ch = try ring.Channel.init(alloc, ch_id, .{ .capacity = 4096 });
        defer ch.deinit(alloc);

        const conn = try Connection.create(
            alloc,
            ctrl_lb.clientStream(),
            data_lb.clientStream(),
            .{ .transfer_encoding = enc },
        );
        defer conn.destroy(alloc);
        try conn.registerChannel(&ch);

        // Agent handshakes on control, then sends DATA on the data stream.
        var ctrl_agent = MockAgent.init(alloc, ctrl_lb.agentStream(), enc);
        defer ctrl_agent.deinit();
        var ictx: InboundAgentCtx = .{ .agent = &ctrl_agent, .channel = ch_id };
        const ath = try std.Thread.spawn(.{}, InboundAgentCtx.run, .{&ictx});
        // On an early failure the agent thread is still parked on its
        // handshake read; `shutdown` closes the loopback under it so the join
        // returns EOF instead of hanging, and it cannot outlive `ctrl_agent`.
        // The flag disarms it once the body has joined — a second join is UB.
        var ath_joined = false;
        errdefer if (!ath_joined) {
            conn.shutdown();
            ath.join();
        };

        try conn.start();
        _ = try conn.waitHandshake();
        ath.join();
        ath_joined = true;
        try testing.expect(ictx.err == null);

        var data_agent = MockAgent.init(alloc, data_lb.agentStream(), enc);
        defer data_agent.deinit();

        // One frame to the known channel.
        try agentSendData(&data_agent, ch_id, 0, "hello world");
        // A frame to an UNKNOWN channel — must be dropped, never crash.
        try agentSendData(&data_agent, 0xDEAD_BEEF, 0, "ignored");
        // Several more frames to the known channel; verify concatenation.
        try agentSendData(&data_agent, ch_id, 11, " more");
        try agentSendData(&data_agent, ch_id, 16, " bytes");

        var got: std.ArrayList(u8) = .empty;
        defer got.deinit(alloc);
        try drainChannel(&ch, &got, alloc, "hello world more bytes".len);
        try testing.expectEqualStrings("hello world more bytes", got.items);

        conn.shutdown();
        // Deregister only after shutdown (data reader joined) so the ring is safe.
        conn.deregisterChannel(ch_id);
    }
}

test "T693: destroy without a prior shutdown joins the threads instead of asserting" {
    const alloc = testing.allocator;

    var ctrl_lb = Loopback.init(alloc);
    defer ctrl_lb.deinit();
    var data_lb = Loopback.init(alloc);
    defer data_lb.deinit();

    const ch_id: u128 = 0x0693;
    var ch = try ring.Channel.init(alloc, ch_id, .{ .capacity = 4096 });
    defer ch.deinit(alloc);

    const conn = try Connection.create(
        alloc,
        ctrl_lb.clientStream(),
        data_lb.clientStream(),
        .{ .transfer_encoding = .raw },
    );
    // No success-path defer — the explicit destroy-with-live-threads below IS
    // the test — but an early failure must still free the connection (T536
    // audit; destroy joining live threads is exactly the behavior under test).
    errdefer conn.destroy(alloc);
    try conn.registerChannel(&ch);

    var ctrl_agent = MockAgent.init(alloc, ctrl_lb.agentStream(), .raw);
    defer ctrl_agent.deinit();
    var ictx: InboundAgentCtx = .{ .agent = &ctrl_agent, .channel = ch_id };
    const ath = try std.Thread.spawn(.{}, InboundAgentCtx.run, .{&ictx});
    // T536 audit: disarming errdefer — see the handshake test above.
    var ath_joined = false;
    errdefer if (!ath_joined) {
        conn.shutdown();
        ath.join();
    };
    try conn.start();
    _ = try conn.waitHandshake();
    ath.join();
    ath_joined = true;

    // The live threads are the point: this is the state an error path leaves
    // behind when it returns before `shutdown`, and the state in which the old
    // `destroy` asserted (Debug) or freed the ring under the data reader
    // (ReleaseFast).
    try testing.expect(conn.threadsLive());

    conn.destroy(alloc);

    // Returning at all is the claim — `destroy` joined every thread rather
    // than tripping its assert — and `testing.allocator` covers the rest: the
    // write queue and pending map are only freed on the path that ran.
}

// --- Test 3: outbound DATA ----------------------------------------------------

const OutboundAgentCtx = struct {
    ctrl_agent: *MockAgent,
    data_agent: *MockAgent,
    alloc: Allocator,
    got_channel: u128 = 0,
    got_offset: u64 = 0,
    got_bytes: std.ArrayList(u8) = .empty,
    err: ?anyerror = null,
    fn run(self: *OutboundAgentCtx) void {
        self.body() catch |e| {
            self.err = e;
        };
    }
    fn body(self: *OutboundAgentCtx) !void {
        _ = try self.ctrl_agent.handshake();
        // Read one DATA frame off the data stream.
        const frame = (try self.data_agent.nextFrame()) orelse return error.NoData;
        try testing.expectEqual(protocol.FrameType.data, frame.type);
        const dp = try protocol.DataPayload.decode(frame.payload);
        self.got_channel = frame.channel;
        self.got_offset = dp.byte_offset;
        try self.got_bytes.appendSlice(self.alloc, dp.bytes);
    }
};

test "outbound DATA: writeData reaches the agent's data stream verbatim" {
    const alloc = testing.allocator;
    for (all_encodings) |enc| {
        var ctrl_lb = Loopback.init(alloc);
        defer ctrl_lb.deinit();
        var data_lb = Loopback.init(alloc);
        defer data_lb.deinit();

        const conn = try Connection.create(
            alloc,
            ctrl_lb.clientStream(),
            data_lb.clientStream(),
            .{ .transfer_encoding = enc },
        );
        defer conn.destroy(alloc);

        var ctrl_agent = MockAgent.init(alloc, ctrl_lb.agentStream(), enc);
        defer ctrl_agent.deinit();
        var data_agent = MockAgent.init(alloc, data_lb.agentStream(), enc);
        defer data_agent.deinit();

        var octx: OutboundAgentCtx = .{
            .ctrl_agent = &ctrl_agent,
            .data_agent = &data_agent,
            .alloc = alloc,
        };
        defer octx.got_bytes.deinit(alloc);
        const ath = try std.Thread.spawn(.{}, OutboundAgentCtx.run, .{&octx});
        // T536 audit: disarming errdefer — see the handshake test above.
        var ath_joined = false;
        errdefer if (!ath_joined) {
            conn.shutdown();
            ath.join();
        };

        try conn.start();
        _ = try conn.waitHandshake();

        const ch_id: u128 = 0xCAFE;
        try conn.writeData(ch_id, 4242, "keystrokes");

        ath.join();
        ath_joined = true;
        try testing.expect(octx.err == null);
        try testing.expectEqual(ch_id, octx.got_channel);
        try testing.expectEqual(@as(u64, 4242), octx.got_offset);
        try testing.expectEqualStrings("keystrokes", octx.got_bytes.items);

        conn.shutdown();
    }
}

// --- Test 4: control frame dispatch ------------------------------------------

const CtrlDispatchAgentCtx = struct {
    agent: *MockAgent,
    payload: []const u8,
    err: ?anyerror = null,
    fn run(self: *CtrlDispatchAgentCtx) void {
        self.body() catch |e| {
            self.err = e;
        };
    }
    fn body(self: *CtrlDispatchAgentCtx) !void {
        _ = try self.agent.handshake();
        try self.agent.sendFrame(.{
            .type = .meta,
            .channel = protocol.control_channel,
            .seq = 1,
            .payload = self.payload,
        });
    }
};

const CtrlSink = struct {
    alloc: Allocator,
    got_type: ?protocol.FrameType = null,
    got_payload: std.ArrayList(u8) = .empty,
    done: std.Thread.ResetEvent = .{},

    fn handler(ctx: *anyopaque, _: *Connection, frame: protocol.Frame) void {
        const self: *CtrlSink = @ptrCast(@alignCast(ctx));
        if (self.got_type != null) return; // capture only the first
        self.got_type = frame.type;
        // Copy the payload out inside the call — it borrows the reader buffer.
        self.got_payload.appendSlice(self.alloc, frame.payload) catch {};
        self.done.set();
    }
};

test "control dispatch: agent control frame invokes the handler with payload" {
    const alloc = testing.allocator;
    for (all_encodings) |enc| {
        var ctrl_lb = Loopback.init(alloc);
        defer ctrl_lb.deinit();
        var data_lb = Loopback.init(alloc);
        defer data_lb.deinit();

        const conn = try Connection.create(
            alloc,
            ctrl_lb.clientStream(),
            data_lb.clientStream(),
            .{ .transfer_encoding = enc },
        );
        defer conn.destroy(alloc);

        var sink: CtrlSink = .{ .alloc = alloc };
        defer sink.got_payload.deinit(alloc);
        conn.setControlHandler(&sink, CtrlSink.handler);

        const json = "{\"title\":\"hi\"}";
        var agent = MockAgent.init(alloc, ctrl_lb.agentStream(), enc);
        defer agent.deinit();
        var cctx: CtrlDispatchAgentCtx = .{ .agent = &agent, .payload = json };
        const ath = try std.Thread.spawn(.{}, CtrlDispatchAgentCtx.run, .{&cctx});
        // T536 audit: disarming errdefer — see the handshake test above.
        var ath_joined = false;
        errdefer if (!ath_joined) {
            conn.shutdown();
            ath.join();
        };

        try conn.start();
        _ = try conn.waitHandshake();

        // Wait for the handler to fire (deterministic; no sleep-as-sync).
        try test_util.waitEvent(&sink.done);
        ath.join();
        ath_joined = true;
        try testing.expect(cctx.err == null);
        try testing.expectEqual(protocol.FrameType.meta, sink.got_type.?);
        try testing.expectEqualStrings(json, sink.got_payload.items);

        conn.shutdown();
    }
}

// --- Test 5: clean shutdown (no deadlock, no leaks) --------------------------

test "clean shutdown joins all threads without hanging" {
    const alloc = testing.allocator;
    for (all_encodings) |enc| {
        var ctrl_lb = Loopback.init(alloc);
        defer ctrl_lb.deinit();
        var data_lb = Loopback.init(alloc);
        defer data_lb.deinit();

        const conn = try Connection.create(
            alloc,
            ctrl_lb.clientStream(),
            data_lb.clientStream(),
            .{ .transfer_encoding = enc },
        );
        defer conn.destroy(alloc);

        var agent = MockAgent.init(alloc, ctrl_lb.agentStream(), enc);
        defer agent.deinit();
        var actx: HandshakeAgentCtx = .{ .agent = &agent };
        const ath = try std.Thread.spawn(.{}, HandshakeAgentCtx.run, .{&actx});
        // T536 audit: disarming errdefer — see the handshake test above.
        var ath_joined = false;
        errdefer if (!ath_joined) {
            conn.shutdown();
            ath.join();
        };

        try conn.start();
        _ = try conn.waitHandshake();
        ath.join();
        ath_joined = true;

        // Enqueue a couple of frames that may or may not flush before shutdown;
        // shutdown must free any unsent payloads under the testing allocator.
        try conn.writeData(0x1, 0, "a");
        try conn.writeControl(.ping, protocol.control_channel, "");

        conn.shutdown();
        // Idempotent: a second shutdown is a no-op and must not hang or double-free.
        conn.shutdown();
    }
}

// Shutdown before the handshake ever completes must not hang `waitHandshake`.
test "shutdown before handshake unblocks waiters" {
    const alloc = testing.allocator;
    var ctrl_lb = Loopback.init(alloc);
    defer ctrl_lb.deinit();
    var data_lb = Loopback.init(alloc);
    defer data_lb.deinit();

    const conn = try Connection.create(
        alloc,
        ctrl_lb.clientStream(),
        data_lb.clientStream(),
        .{ .transfer_encoding = .raw },
    );
    defer conn.destroy(alloc);

    // No agent replies, so the handshake never completes on its own.
    try conn.start();
    conn.shutdown();
    try testing.expectError(error.Incompatible, conn.waitHandshake());
}
