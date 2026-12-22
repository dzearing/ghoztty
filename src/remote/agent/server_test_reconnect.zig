const server = @import("server.zig");

const std = @import("std");
const thread_stack = @import("../../os/thread_stack.zig");
const builtin = @import("builtin");
const protocol = @import("../protocol.zig");
const session = @import("session.zig");
const metrics = @import("metrics.zig");
const proc = @import("proc.zig");
const viewer_grants_mod = @import("viewer_grants.zig");
const web_tunnel_mod = @import("web_tunnel.zig");
const descendants = @import("descendants.zig");
const proc_control = @import("proc_control.zig");
const relay_perf = @import("relay_perf.zig");
const server_io = @import("server_io.zig");
const server_open_attach = @import("server_open_attach.zig");
const server_session_verbs = @import("server_session_verbs.zig");
const server_roster = @import("server_roster.zig");
const server_relaunch = @import("server_relaunch.zig");
const server_pumps = @import("server_pumps.zig");
const server_viewer_proc = @import("server_viewer_proc.zig");
const harness = @import("server_test_harness.zig");

const Allocator = server.Allocator;
const FakeChild = server.FakeChild;
const FakeSpawner = server.FakeSpawner;
const Harness = server.Harness;
const ReConn = server.ReConn;
const TestClock = server.TestClock;
const doOpen = server.doOpen;
const testing = server.testing;
const waitUntil = server.waitUntil;


test "P1: session survives connection drop; reattach replays the ring gap (catch-up)" {
    const alloc = testing.allocator;
    var clock: TestClock = .{ .ms = 1000 };
    var fc: FakeChild = .{ .alloc = alloc };
    defer fc.deinit();
    var kids = [_]*FakeChild{&fc};
    var sp: FakeSpawner = .{ .children = &kids };
    var prng = std.Random.DefaultPrng.init(20);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 4096, prng.random());
    defer h.deinit();
    try h.server.start();
    try h.client.handshake();
    _ = try h.server.waitHandshake();

    // Conn 1: open, see some live output (offsets 0..5), then DROP the connection
    // WITHOUT closing the session (shutdown DETACHes, never terminates).
    const o = try doOpen(&h, .{ .rows = 24, .cols = 80 });
    var id_buf: [32]u8 = o.id;
    h.server.onChildOutput(o.channel, "hello"); // offset 0, S=5
    _ = try h.client.nextData();
    h.server.shutdown(); // laptop close: detach, keep session + ring alive

    // The session must STILL be in the shared store, alive, ringing.
    h.store.mutex.lock();
    const survived = h.store.table.getByChannel(o.channel);
    const survived_alive = if (survived) |sv| sv.alive else false;
    const survived_bound = if (survived) |sv| sv.bound else false;
    h.store.mutex.unlock();
    try testing.expect(survived != null);
    try testing.expect(survived_alive);
    try testing.expect(!survived_bound); // orphaned now

    // While disconnected, the child keeps producing — recorded into the ring even
    // though no connection is bound (offsets 5..16).
    h.server.onChildOutput(o.channel, "WORLD-GAP!!"); // offset 5, S=16

    // Conn 2: reconnect over the SAME store and ATTACH with last_byte_offset=5
    // (everything we'd seen). The agent must replay (5,16] = "WORLD-GAP!!".
    var rc = try ReConn.init(&h, .raw);
    defer rc.deinit();
    try rc.server.start();
    try rc.client.handshake();
    _ = try rc.server.waitHandshake();

    try rc.client.sendControlJson(.attach, protocol.control_channel, protocol.Attach{
        .session_id = id_buf[0..],
        .rows = 24,
        .cols = 80,
        .last_byte_offset = 5,
    });
    const af = try rc.client.waitControl(.attached);
    var ap = try protocol.parseJson(protocol.Attached, alloc, af.payload);
    defer ap.deinit();
    try testing.expectEqual(protocol.Attached.AttachStatus.alive, ap.value.status);
    try testing.expectEqual(@as(u64, 16), ap.value.snapshot_at_offset);

    // The replayed gap arrives as DATA at offset 5 — the bytes produced WHILE GONE.
    const d = try rc.client.nextData();
    const dp = try protocol.DataPayload.decode(d.?.payload);
    try testing.expectEqual(@as(u64, 5), dp.byte_offset);
    try testing.expectEqualSlices(u8, "WORLD-GAP!!", dp.bytes);

    // And live streaming resumes on the NEW connection (offset 16 forward).
    h.server.onChildOutput(o.channel, "+live");
    const d2 = try rc.client.nextData();
    const dp2 = try protocol.DataPayload.decode(d2.?.payload);
    try testing.expectEqual(@as(u64, 16), dp2.byte_offset);
    try testing.expectEqualSlices(u8, "+live", dp2.bytes);
}

test "T703: a second viewer's ATTACH takes a still-bound session, silently — no attached_elsewhere, force ignored" {
    const alloc = testing.allocator;
    var clock: TestClock = .{ .ms = 1000 };
    var fc: FakeChild = .{ .alloc = alloc };
    defer fc.deinit();
    var kids = [_]*FakeChild{&fc};
    var sp: FakeSpawner = .{ .children = &kids };
    var prng = std.Random.DefaultPrng.init(37);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 4096, prng.random());
    defer h.deinit();
    try h.server.start();
    try h.client.handshake();
    _ = try h.server.waitHandshake();

    // Viewer 1 opens a session and is BOUND to it — nothing dropped, nothing
    // detached. This is the contended case §5.3 described and no agent has ever
    // produced: somebody is genuinely holding the bridge.
    const o = try doOpen(&h, .{ .rows = 24, .cols = 80 });
    var id_buf: [32]u8 = o.id;
    h.server.onChildOutput(o.channel, "hello"); // offset 0, S=5
    _ = try h.client.nextData();
    {
        h.store.mutex.lock();
        defer h.store.mutex.unlock();
        try testing.expect(h.store.table.getByChannel(o.channel).?.bound);
    }

    // Viewer 2 attaches over the SAME store, with force=false — the flag the
    // §5.3 retry would have set only on a second try.
    var rc = try ReConn.init(&h, .raw);
    defer rc.deinit();
    try rc.server.start();
    try rc.client.handshake();
    _ = try rc.server.waitHandshake();
    try rc.client.sendControlJson(.attach, protocol.control_channel, protocol.Attach{
        .session_id = id_buf[0..],
        .rows = 24,
        .cols = 80,
        .last_byte_offset = 5,
        .force = false,
    });
    const af = try rc.client.waitControl(.attached);
    var ap = try protocol.parseJson(protocol.Attached, alloc, af.payload);
    defer ap.deinit();

    // The answer is an ordinary successful attach: alive, no refusal, and the
    // field the client's dead retry branch waited on is false. THIS is the
    // assertion T703 exists for — it goes red the day the agent starts
    // refusing, which is the day the client needs a capability and a retry.
    try testing.expectEqual(protocol.Attached.AttachStatus.alive, ap.value.status);
    try testing.expect(!ap.value.attached_elsewhere);

    // And the bridge really moved: the session is bound to viewer 2's server,
    // so live output goes THERE. Viewer 1 is not told; its stream simply stops.
    {
        h.store.mutex.lock();
        defer h.store.mutex.unlock();
        const s2 = h.store.table.getByChannel(o.channel).?;
        try testing.expect(s2.bound);
        try testing.expect(s2.bridge_ctx == @as(?*anyopaque, rc.server));
    }
    h.server.onChildOutput(o.channel, "+after");
    const d = try rc.client.nextData();
    const dp = try protocol.DataPayload.decode(d.?.payload);
    try testing.expectEqualSlices(u8, "+after", dp.bytes);

    // Viewer 1 takes it back with force=false as easily as it lost it: `force`
    // is read by nobody, so the two spellings of an ATTACH are one behavior.
    try h.client.sendControlJson(.attach, protocol.control_channel, protocol.Attach{
        .session_id = id_buf[0..],
        .rows = 24,
        .cols = 80,
        .last_byte_offset = dp.byte_offset + dp.bytes.len,
        .force = false,
    });
    const af2 = try h.client.waitControl(.attached);
    var ap2 = try protocol.parseJson(protocol.Attached, alloc, af2.payload);
    defer ap2.deinit();
    try testing.expectEqual(protocol.Attached.AttachStatus.alive, ap2.value.status);
    try testing.expect(!ap2.value.attached_elsewhere);
    {
        h.store.mutex.lock();
        defer h.store.mutex.unlock();
        try testing.expect(h.store.table.getByChannel(o.channel).?.bridge_ctx ==
            @as(?*anyopaque, h.server));
    }
}

/// T1506 fixture: viewer 1 (the harness client, advertising `v1_caps`) opens TWO
/// sessions; viewer 2 (a second connection, modern caps) then ATTACHes the
/// first. Returns the stolen session's channel and the untouched one's.
const TakenFixture = struct {
    stolen: u128,
    kept: u128,

    fn setUp(h: *Harness, rc: *ReConn, v1_caps: []const []const u8) !TakenFixture {
        try h.server.start();
        try h.client.handshakeCaps(v1_caps);
        _ = try h.server.waitHandshake();
        const o1 = try doOpen(h, .{ .rows = 24, .cols = 80 });
        var id_buf: [32]u8 = o1.id;
        const o2 = try doOpen(h, .{ .rows = 24, .cols = 80 });

        try rc.server.start();
        const v2_caps = [_][]const u8{ protocol.capability.close_session, protocol.capability.session_taken };
        try rc.client.handshakeCaps(&v2_caps);
        _ = try rc.server.waitHandshake();
        try rc.client.sendControlJson(.attach, protocol.control_channel, protocol.Attach{
            .session_id = id_buf[0..],
            .rows = 24,
            .cols = 80,
        });
        const af = try rc.client.waitControl(.attached);
        var ap = try protocol.parseJson(protocol.Attached, h.alloc, af.payload);
        defer ap.deinit();
        try testing.expectEqual(protocol.Attached.AttachStatus.alive, ap.value.status);
        return .{ .stolen = o1.channel, .kept = o2.channel };
    }
};

test "T1506: the viewer a session is taken from gets DETACHED{taken} on that session's channel only" {
    const alloc = testing.allocator;
    var clock: TestClock = .{ .ms = 1000 };
    var fc1: FakeChild = .{ .alloc = alloc };
    defer fc1.deinit();
    var fc2: FakeChild = .{ .alloc = alloc };
    defer fc2.deinit();
    var kids = [_]*FakeChild{ &fc1, &fc2 };
    var sp: FakeSpawner = .{ .children = &kids };
    var prng = std.Random.DefaultPrng.init(15061);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 4096, prng.random());
    defer h.deinit();
    var rc = try ReConn.init(&h, .raw);
    defer rc.deinit();
    const caps = [_][]const u8{ protocol.capability.close_session, protocol.capability.session_taken };
    const fx = try TakenFixture.setUp(&h, &rc, &caps);

    // Viewer 1 is told, on the stolen session's own channel — never the
    // control channel, which an older client reads as "this whole connection
    // is evicted" and would take every other pane down with it.
    const d = try h.client.waitControl(.detached);
    try testing.expectEqual(fx.stolen, d.channel);
    try testing.expect(d.channel != protocol.control_channel);
    var dp = try protocol.parseJson(protocol.Detached, alloc, d.payload);
    defer dp.deinit();
    try testing.expectEqual(protocol.Detached.Reason.taken, dp.value.reason);

    // Viewer 2 attaching the session it already holds tells nobody anything.
    try h.client.sendControlRaw(.ping, protocol.control_channel, "after-steal");
    _ = try h.client.waitControl(.pong);
}

test "T1506: a viewer that predates session_taken is not sent DETACHED when its session is taken" {
    const alloc = testing.allocator;
    var clock: TestClock = .{ .ms = 1000 };
    var fc1: FakeChild = .{ .alloc = alloc };
    defer fc1.deinit();
    var fc2: FakeChild = .{ .alloc = alloc };
    defer fc2.deinit();
    var kids = [_]*FakeChild{ &fc1, &fc2 };
    var sp: FakeSpawner = .{ .children = &kids };
    var prng = std.Random.DefaultPrng.init(15062);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 4096, prng.random());
    defer h.deinit();
    var rc = try ReConn.init(&h, .raw);
    defer rc.deinit();
    // The old app: no session_taken. A DETACHED would be read as a
    // connection-wide eviction and kill the OTHER pane (fx.kept) as well.
    const old_caps = [_][]const u8{protocol.capability.close_session};
    _ = try TakenFixture.setUp(&h, &rc, &old_caps);

    // The bind enqueued anything it was going to send before viewer 2 got its
    // ATTACHED, so a PONG reaching viewer 1 with no DETACHED ahead of it means
    // none was sent.
    try h.client.sendControlRaw(.ping, protocol.control_channel, "old-client");
    while (true) {
        const f = (try h.client.nextControl()) orelse return error.Eof;
        try testing.expect(f.type != .detached);
        if (f.type == .pong) break;
    }
}

test "T1506: input, signals and resizes from the viewer a session was taken from never reach it" {
    const alloc = testing.allocator;
    var clock: TestClock = .{ .ms = 1000 };
    var fc1: FakeChild = .{ .alloc = alloc };
    defer fc1.deinit();
    var fc2: FakeChild = .{ .alloc = alloc };
    defer fc2.deinit();
    var kids = [_]*FakeChild{ &fc1, &fc2 };
    var sp: FakeSpawner = .{ .children = &kids };
    var prng = std.Random.DefaultPrng.init(15063);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 4096, prng.random());
    defer h.deinit();
    var rc = try ReConn.init(&h, .raw);
    defer rc.deinit();
    // The fence needs no capability (it changes nothing on the wire), so it
    // holds for the OLD client too — the case that is never told.
    const old_caps = [_][]const u8{protocol.capability.close_session};
    const fx = try TakenFixture.setUp(&h, &rc, &old_caps);

    // Keystrokes into the stolen session, then a marker into the session viewer
    // 1 still holds, on the same data lane: one reader thread handles them in
    // order, so once the marker lands the stale write has been decided.
    try h.client.sendDataInput(fx.stolen, 0, "stale-keys");
    try h.client.sendDataInput(fx.kept, 0, "marker");
    const P = struct {
        fn sawMarker(c: *FakeChild, a: Allocator) !bool {
            const got = try c.inputCopy(a);
            defer a.free(got);
            return std.mem.eql(u8, got, "marker");
        }
        fn sawNew(c: *FakeChild, a: Allocator) !bool {
            const got = try c.inputCopy(a);
            defer a.free(got);
            return std.mem.eql(u8, got, "new-keys");
        }
    };
    try testing.expect(waitUntil("the kept session to see the marker", P.sawMarker, .{ &fc2, alloc }));
    {
        const got = try fc1.inputCopy(alloc);
        defer alloc.free(got);
        try testing.expectEqual(@as(usize, 0), got.len); // "stale-keys" never landed
    }

    // RESIZE and SIGNAL ride the control lane; a PING after them proves both
    // were handled.
    try h.client.sendControlJson(.resize, fx.stolen, protocol.Resize{ .rows = 51, .cols = 133 });
    try h.client.sendControlJson(.signal, fx.stolen, protocol.Signal{ .name = "INT" });
    try h.client.sendControlRaw(.ping, protocol.control_channel, "fence-sync");
    _ = try h.client.waitControl(.pong);
    if (fc1.lastResize()) |r| try testing.expect(!(r[0] == 51 and r[1] == 133));

    // The viewer that holds it now types straight through.
    try rc.client.sendDataInput(fx.stolen, 0, "new-keys");
    try testing.expect(waitUntil("the new holder's input to land", P.sawNew, .{ &fc1, alloc }));
}

test "P1: explicit DETACH orphans the session (kept alive, unbound, not streaming)" {
    const alloc = testing.allocator;
    var clock: TestClock = .{};
    var fc: FakeChild = .{ .alloc = alloc };
    defer fc.deinit();
    var kids = [_]*FakeChild{&fc};
    var sp: FakeSpawner = .{ .children = &kids };
    var prng = std.Random.DefaultPrng.init(21);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 4096, prng.random());
    defer h.deinit();
    try h.server.start();
    try h.client.handshake();
    _ = try h.server.waitHandshake();

    const o = try doOpen(&h, .{ .rows = 24, .cols = 80 });
    try h.client.sendControlRaw(.detach, o.channel, "");
    const P = struct {
        fn orphaned(st: *session.SessionStore, ch: u128) bool {
            st.mutex.lock();
            defer st.mutex.unlock();
            const s = st.table.getByChannel(ch).?;
            return !s.streaming and !s.bound and s.alive;
        }
    };
    try testing.expect(waitUntil("the session to be orphaned (alive, unbound, not streaming)", P.orphaned, .{ h.store, o.channel }));
    h.store.mutex.lock();
    const s = h.store.table.getByChannel(o.channel).?;
    const s_alive = s.alive;
    const s_streaming = s.streaming;
    const s_bound = s.bound;
    h.store.mutex.unlock();
    try testing.expect(s_alive and !s_streaming and !s_bound);
}

test "T534: unattached_since stamps the detach, resets on re-attach, and rides the roster" {
    const alloc = testing.allocator;
    var clock: TestClock = .{ .ms = 1000 };
    var fc: FakeChild = .{ .alloc = alloc };
    defer fc.deinit();
    var kids = [_]*FakeChild{&fc};
    var sp: FakeSpawner = .{ .children = &kids };
    var prng = std.Random.DefaultPrng.init(53);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 4096, prng.random());
    defer h.deinit();
    try h.server.start();
    try h.client.handshake();
    _ = try h.server.waitHandshake();

    // A LIST_SESSIONS reply echoes on the REQUEST channel; the roster pump
    // pushes byte-identical frames on the control channel whenever the roster
    // changes, so the helper skips pushes by channel rather than by luck.
    const L = struct {
        fn unattachedOf(hh: *Harness, ch: u128, id: []const u8) !?i64 {
            try hh.client.sendControlJson(.list_sessions, ch, protocol.ListSessions{});
            while (true) {
                const f = try hh.client.waitControl(.sessions);
                if (f.channel != ch) continue;
                var p = try protocol.parseJson(protocol.Sessions, testing.allocator, f.payload);
                defer p.deinit();
                for (p.value.sessions) |s| {
                    if (std.mem.eql(u8, s.id, id)) return s.unattached_since;
                }
                return error.SessionMissing;
            }
        }
    };

    // Attached from OPEN: no unattached clock on the wire.
    const o = try doOpen(&h, .{ .rows = 24, .cols = 80 });
    var id_buf: [32]u8 = o.id;
    try testing.expectEqual(@as(?i64, null), try L.unattachedOf(&h, 0x111, id_buf[0..]));

    // DETACH at a known instant: the roster reports exactly that instant.
    clock.ms = 5000;
    try h.client.sendControlRaw(.detach, o.channel, "");
    try h.client.sendControlRaw(.ping, protocol.control_channel, "detach-sync");
    _ = try h.client.waitControl(.pong);
    try testing.expectEqual(@as(?i64, 5000), try L.unattachedOf(&h, 0x222, id_buf[0..]));

    // Re-ATTACH: the clock resets — "continuously unattached since" never
    // survives a viewer having looked at the session.
    clock.ms = 9000;
    try h.client.sendControlJson(.attach, protocol.control_channel, protocol.Attach{
        .session_id = id_buf[0..],
        .rows = 24,
        .cols = 80,
    });
    _ = try h.client.waitControl(.attached);
    try testing.expectEqual(@as(?i64, null), try L.unattachedOf(&h, 0x333, id_buf[0..]));
}

test "WP-D1: stale DETACH from a superseded connection must not silence the new owner" {
    // The reconnect-swap wedge: conn 1 owns a session; conn 2 ATTACHes (the
    // agent rebinds the bridge — implicit steal); THEN conn 1's old surface
    // teardown sends DETACH for the same channel. That stale DETACH must be a
    // no-op: the session keeps streaming to conn 2. Pre-fix it stopped
    // `streaming` unconditionally and the freshly swapped window went silent.
    const alloc = testing.allocator;
    var clock: TestClock = .{ .ms = 1000 };
    var fc: FakeChild = .{ .alloc = alloc };
    defer fc.deinit();
    var kids = [_]*FakeChild{&fc};
    var sp: FakeSpawner = .{ .children = &kids };
    var prng = std.Random.DefaultPrng.init(23);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 4096, prng.random());
    defer h.deinit();
    try h.server.start();
    try h.client.handshake();
    _ = try h.server.waitHandshake();

    // Conn 1: open; some output so the attach below can anchor past it.
    const o = try doOpen(&h, .{ .rows = 24, .cols = 80 });
    var id_buf: [32]u8 = o.id;
    h.server.onChildOutput(o.channel, "hello"); // offsets [0,5)
    _ = try h.client.nextData();

    // Conn 2 over the SAME store: ATTACH rebinds the bridge (conn 1 still open).
    var rc = try ReConn.init(&h, .raw);
    defer rc.deinit();
    try rc.server.start();
    try rc.client.handshake();
    _ = try rc.server.waitHandshake();
    try rc.client.sendControlJson(.attach, protocol.control_channel, protocol.Attach{
        .session_id = id_buf[0..],
        .rows = 24,
        .cols = 80,
        .last_byte_offset = 5,
    });
    const af = try rc.client.waitControl(.attached);
    var ap = try protocol.parseJson(protocol.Attached, alloc, af.payload);
    defer ap.deinit();
    try testing.expectEqual(protocol.Attached.AttachStatus.alive, ap.value.status);

    // Conn 1: the STALE DETACH (the swapped-out surface tearing down). Sync
    // with a PING/PONG on the same control lane so we know it was processed.
    try h.client.sendControlRaw(.detach, o.channel, "");
    try h.client.sendControlRaw(.ping, protocol.control_channel, "stale-detach-sync");
    _ = try h.client.waitControl(.pong);

    // The session must STILL be bound + streaming to conn 2...
    h.store.mutex.lock();
    const s = h.store.table.getByChannel(o.channel).?;
    const s_alive = s.alive;
    const s_bound = s.bound;
    const s_streaming = s.streaming;
    h.store.mutex.unlock();
    try testing.expect(s_alive and s_bound and s_streaming);

    // ...and live output must still reach conn 2.
    h.server.onChildOutput(o.channel, "+live");
    const d = try rc.client.nextData();
    const dp = try protocol.DataPayload.decode(d.?.payload);
    try testing.expectEqual(@as(u64, 5), dp.byte_offset);
    try testing.expectEqualSlices(u8, "+live", dp.bytes);
}

test "stale CLOSE from a superseded connection must not kill the new owner's session" {
    // The 2026-07-21 session-kill incident, at the agent: conn 1 owns a session;
    // conn 2 ATTACHes (the agent rebinds the bridge — the in-place rebuild swap);
    // THEN conn 1's orphaned surface finally deallocates and sends CLOSE for the
    // same channel. Pre-fix that stale CLOSE unlinked the session and terminated
    // the child conn 2 was using, leaving a live-looking pane with nothing behind
    // it. It must be a no-op.
    const alloc = testing.allocator;
    var clock: TestClock = .{ .ms = 1000 };
    var fc: FakeChild = .{ .alloc = alloc };
    defer fc.deinit();
    var kids = [_]*FakeChild{&fc};
    var sp: FakeSpawner = .{ .children = &kids };
    var prng = std.Random.DefaultPrng.init(29);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 4096, prng.random());
    defer h.deinit();
    try h.server.start();
    try h.client.handshake();
    _ = try h.server.waitHandshake();

    const o = try doOpen(&h, .{ .rows = 24, .cols = 80 });
    var id_buf: [32]u8 = o.id;
    h.server.onChildOutput(o.channel, "hello"); // offsets [0,5)
    _ = try h.client.nextData();

    // Conn 2 over the SAME store: ATTACH rebinds the bridge (conn 1 still open).
    var rc = try ReConn.init(&h, .raw);
    defer rc.deinit();
    try rc.server.start();
    try rc.client.handshake();
    _ = try rc.server.waitHandshake();
    try rc.client.sendControlJson(.attach, protocol.control_channel, protocol.Attach{
        .session_id = id_buf[0..],
        .rows = 24,
        .cols = 80,
        .last_byte_offset = 5,
    });
    const af = try rc.client.waitControl(.attached);
    var ap = try protocol.parseJson(protocol.Attached, alloc, af.payload);
    defer ap.deinit();
    try testing.expectEqual(protocol.Attached.AttachStatus.alive, ap.value.status);

    // Conn 1: the STALE CLOSE. Sync with a PING/PONG on the same control lane so
    // we know it was processed before we assert.
    try h.client.sendControlRaw(.close, o.channel, "");
    try h.client.sendControlRaw(.ping, protocol.control_channel, "stale-close-sync");
    _ = try h.client.waitControl(.pong);

    // The session must still exist, still be bound + streaming, and the child
    // must NOT have been terminated.
    h.store.mutex.lock();
    const s = h.store.table.getByChannel(o.channel);
    const s_live = if (s) |sess| sess.alive and sess.bound and sess.streaming else false;
    h.store.mutex.unlock();
    try testing.expect(s != null);
    try testing.expect(s_live);
    try testing.expect(!fc.wasTerminated());

    // ...and live output must still reach conn 2.
    h.server.onChildOutput(o.channel, "+live");
    const d = try rc.client.nextData();
    const dp = try protocol.DataPayload.decode(d.?.payload);
    try testing.expectEqual(@as(u64, 5), dp.byte_offset);
    try testing.expectEqualSlices(u8, "+live", dp.bytes);
}

test "CLOSE from the bridge owner still frees the session (guard is not a blanket refusal)" {
    // The guard's counterpart: a normal user close over the OWNING connection
    // must keep working, and so must a close of an UNBOUND (detached, orphaned)
    // session — nobody owns it, so there is nothing to protect and refusing
    // would only leak it until the idle TTL.
    const alloc = testing.allocator;
    var clock: TestClock = .{ .ms = 1000 };
    var fc: FakeChild = .{ .alloc = alloc };
    defer fc.deinit();
    var fc2: FakeChild = .{ .alloc = alloc };
    defer fc2.deinit();
    var kids = [_]*FakeChild{ &fc, &fc2 };
    var sp: FakeSpawner = .{ .children = &kids };
    var prng = std.Random.DefaultPrng.init(31);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 4096, prng.random());
    defer h.deinit();
    try h.server.start();
    try h.client.handshake();
    _ = try h.server.waitHandshake();

    // 1) Owner closes its own session.
    const owned = try doOpen(&h, .{ .rows = 24, .cols = 80 });
    try h.client.sendControlRaw(.close, owned.channel, "");

    // 2) DETACH first (bridge_ctx → null), THEN close the orphan.
    const orphan = try doOpen(&h, .{ .rows = 24, .cols = 80 });
    try h.client.sendControlRaw(.detach, orphan.channel, "");
    try h.client.sendControlRaw(.close, orphan.channel, "");

    try h.client.sendControlRaw(.ping, protocol.control_channel, "close-sync");
    _ = try h.client.waitControl(.pong);

    // Both terminates land AFTER their unlinks (see `FakeChild.waitTerminated`),
    // so waiting on the terminates covers both phases for both sessions.
    try testing.expect(fc.waitTerminated());
    try testing.expect(fc2.waitTerminated());
    {
        h.store.mutex.lock();
        defer h.store.mutex.unlock();
        try testing.expect(h.store.table.getByChannel(owned.channel) == null);
        try testing.expect(h.store.table.getByChannel(orphan.channel) == null);
    }
}

test "P1: idle-TTL reaper evicts an orphaned session once past the TTL" {
    const alloc = testing.allocator;
    var clock: TestClock = .{ .ms = 0 };
    var fc: FakeChild = .{ .alloc = alloc };
    defer fc.deinit();
    var prng = std.Random.DefaultPrng.init(22);

    // Build a store with a SMALL idle TTL (100ms) and no reaper thread; we invoke
    // reapIdle explicitly under the fixed clock.
    const store = try alloc.create(session.SessionStore);
    defer alloc.destroy(store);
    store.* = session.SessionStore.init(alloc, prng.random(), &clock, TestClock.now, 100);
    defer store.deinit();

    // A bound session is NEVER reaped, even past TTL.
    const s = try store.table.create(fc.child(), 1, 24, 80, 1024, 0);
    const channel = s.channel; // capture: `s` becomes dangling once reaped + freed
    s.bound = true;
    s.last_activity_ms = 0;
    clock.ms = 10_000; // way past TTL
    store.reapIdle();
    try testing.expect(store.table.getByChannel(channel) != null); // bound ⇒ kept

    // Orphan it; now it is reaped once last_activity is older than the TTL.
    s.bound = false;
    s.last_activity_ms = 10_000;
    clock.ms = 10_050; // only 50ms idle (< 100ms TTL) ⇒ still kept
    store.reapIdle();
    try testing.expect(store.table.getByChannel(channel) != null);

    clock.ms = 10_200; // 200ms idle (> 100ms TTL) ⇒ reaped + child terminated
    store.reapIdle();
    try testing.expect(store.table.getByChannel(channel) == null);
    try testing.expect(fc.wasTerminated());
}

test "OPEN records the session cwd so a RELAUNCH respawns in it" {
    // `session-relaunch=restore` promises "a shell in the session's recorded
    // working directory", and the recorded cwd is the only thing that can deliver
    // it — `RELAUNCH` carries no cwd, so `handleRelaunch` reads `s.cwd`. That
    // field was never written on `handleOpen`, so it was permanently null and
    // every reboot-floor respawn (this policy and the old re-run alike) landed in
    // whatever cwd the AGENT happened to have.
    const alloc = testing.allocator;
    var clock: TestClock = .{ .ms = 100 };
    var fc0: FakeChild = .{ .alloc = alloc };
    defer fc0.deinit();
    var fc1: FakeChild = .{ .alloc = alloc };
    defer fc1.deinit();
    var kids = [_]*FakeChild{ &fc0, &fc1 };
    var sp: FakeSpawner = .{ .children = &kids };
    var prng = std.Random.DefaultPrng.init(0xC0FFEE);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 4096, prng.random());
    defer h.deinit();
    try h.server.start();
    try h.client.handshake();
    _ = try h.server.waitHandshake();

    try h.client.sendControlJson(.open, protocol.control_channel, protocol.Open{
        .cwd = "/tmp/worktree",
        .command = "cl --resume",
        .rows = 24,
        .cols = 80,
    });
    const of = try h.client.waitControl(.opened);
    var op = try protocol.parseJson(protocol.Opened, alloc, of.payload);
    defer op.deinit();
    try testing.expectEqualStrings("/tmp/worktree", sp.lastCwd().?);

    // Recorded on the session, hence in `sessions.json` and hence survivable
    // across the agent restart the reboot floor exists for.
    h.server.store.mutex.lock();
    const s = h.server.store.table.getByIdStr(op.value.session_id).?;
    const s_cwd = s.cwd;
    // Fake a reboot-materialized tombstone in place: the child is gone but the
    // relaunch metadata is what came back off disk.
    s.alive = false;
    s.relaunchable = true;
    const sid = s.id_str;
    h.server.store.mutex.unlock();
    try testing.expectEqualStrings("/tmp/worktree", s_cwd.?);

    // The `restore` client sends a plain login-shell argv, which nulls the
    // recorded command in the synthesized OPEN. The cwd must survive that.
    const shell_argv = [_][]const u8{ "/bin/zsh", "-li" };
    try h.client.sendControlJson(.relaunch, protocol.control_channel, protocol.Relaunch{
        .session_id = &sid,
        .rows = 24,
        .cols = 80,
        .argv = &shell_argv,
    });
    const rf = try h.client.waitControl(.relaunched);
    var rp = try protocol.parseJson(protocol.Relaunched, alloc, rf.payload);
    defer rp.deinit();
    try testing.expect(rp.value.ok and rp.value.found);
    try testing.expectEqualStrings("/tmp/worktree", sp.lastCwd().?);
}

test "RELAUNCH: the viewer's notice is spliced into the replay, not after it" {
    // Bug-1/bug-2 UX: a client that prints its "session was lost" line locally
    // loses it — the inject lands after the respawned shell owns the screen and
    // the shell's first prompt repaint blanks the line (the agent-baked divider
    // one row up survives, which is what makes the diagnosis unambiguous). So the
    // agent has to put it in the STREAM: after the restored scrollback + divider,
    // and before the child's first byte.
    const ring_snapshot = @import("ring_snapshot.zig");
    const alloc = testing.allocator;
    var clock: TestClock = .{ .ms = 100 };
    var fc: FakeChild = .{ .alloc = alloc };
    defer fc.deinit();
    var kids = [_]*FakeChild{&fc};
    var sp: FakeSpawner = .{ .children = &kids };
    var prng = std.Random.DefaultPrng.init(0xC0DE5);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 1 << 16, prng.random());

    var tmp = testing.tmpDir(.{});
    const dir_path = try tmp.dir.realpathAlloc(alloc, ".");
    const meta = try std.fs.path.join(alloc, &.{ dir_path, "sessions.json" });
    const rings = try std.fs.path.join(alloc, &.{ dir_path, "rings" });
    h.store.meta_path = meta;
    h.store.rings_dir = rings;
    // Same deinit-then-free ordering as the sibling replay test: the store only
    // BORROWS these paths and the reader threads touch them after acking a frame.
    defer {
        h.deinit();
        alloc.free(rings);
        alloc.free(meta);
        alloc.free(dir_path);
        tmp.cleanup();
    }

    const rec_id = "cdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcd";
    const scrollback = "PANE=3 PID=4242\r\ntick-3-0\r\n";
    {
        const recs = [_]@import("session_meta.zig").Record{.{ .id = rec_id, .argv = "cl --resume", .pinned = true, .created_ms = 50 }};
        const body = try @import("session_meta.zig").serialize(alloc, &recs);
        defer alloc.free(body);
        try @import("session_meta.zig").writeAtomic(alloc, meta, body);
        const rp = try ring_snapshot.pathFor(alloc, rings, rec_id);
        defer alloc.free(rp);
        try ring_snapshot.writeAtomic(alloc, rp, 0, 80, 24, scrollback);
    }
    try testing.expectEqual(@as(usize, 1), h.store.loadPersisted(1 << 16));

    try h.server.start();
    try h.client.handshake();
    _ = try h.server.waitHandshake();

    try h.client.sendControlJson(.attach, protocol.control_channel, protocol.Attach{
        .session_id = rec_id,
        .rows = 24,
        .cols = 80,
    });
    _ = try h.client.waitControl(.attached);

    const notice = "\r\n--- previous session was lost ---\r\n";
    try h.client.sendControlJson(.relaunch, protocol.control_channel, protocol.Relaunch{
        .session_id = rec_id,
        .rows = 24,
        .cols = 80,
        .notice = notice,
    });

    const d = try h.client.nextData();
    const dp = try protocol.DataPayload.decode(d.?.payload);
    const idx_back = std.mem.indexOf(u8, dp.bytes, "PANE=3 PID=4242").?;
    const idx_div = std.mem.indexOf(u8, dp.bytes, session.reboot_divider).?;
    const idx_notice = std.mem.indexOf(u8, dp.bytes, notice).?;
    try testing.expect(idx_back < idx_div);
    try testing.expect(idx_div < idx_notice);
    // The notice is the TAIL of the replay, so the respawned child's first output
    // continues immediately after it rather than landing on top of it.
    try testing.expectEqual(dp.bytes.len, idx_notice + notice.len);

    const rf = try h.client.waitControl(.relaunched);
    var rp2 = try protocol.parseJson(protocol.Relaunched, alloc, rf.payload);
    defer rp2.deinit();
    // `replayed` still means "there was a real snapshot" — sampled before the
    // notice was appended — so a notice alone can never make the viewer suppress
    // its own divider.
    try testing.expect(rp2.value.replayed);
}
