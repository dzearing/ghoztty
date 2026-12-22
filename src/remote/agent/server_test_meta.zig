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
const TestClock = server.TestClock;
const doOpen = server.doOpen;
const testing = server.testing;

test "OPEN/ATTACH carry the child's pid+tty (wp3 getProcessInfo metadata)" {
    const alloc = testing.allocator;
    var clock: TestClock = .{};
    var fc: FakeChild = .{ .alloc = alloc };
    defer fc.deinit();
    var kids = [_]*FakeChild{&fc};
    var sp: FakeSpawner = .{ .children = &kids, .tty = "/dev/ttys014" };
    var prng = std.Random.DefaultPrng.init(41);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 4096, prng.random());
    defer h.deinit();
    try h.server.start();
    try h.client.handshake();
    _ = try h.server.waitHandshake();

    // OPENED carries the spawner-reported tty (and the pid, as before).
    try h.client.sendControlJson(.open, protocol.control_channel, protocol.Open{ .rows = 24, .cols = 80 });
    const of = try h.client.waitControl(.opened);
    var op = try protocol.parseJson(protocol.Opened, alloc, of.payload);
    defer op.deinit();
    try testing.expectEqual(@as(i64, 1001), op.value.pid);
    try testing.expectEqualStrings("/dev/ttys014", op.value.tty.?);
    var id: [32]u8 = undefined;
    @memcpy(&id, op.value.session_id[0..32]);

    // ATTACHED (alive) re-reports pid + tty — the app-relaunch recovery path,
    // where OPENED's metadata died with the previous app process.
    try h.client.sendControlJson(.attach, protocol.control_channel, protocol.Attach{
        .session_id = id[0..],
        .rows = 24,
        .cols = 80,
    });
    const af = try h.client.waitControl(.attached);
    var ap = try protocol.parseJson(protocol.Attached, alloc, af.payload);
    defer ap.deinit();
    try testing.expectEqual(protocol.Attached.AttachStatus.alive, ap.value.status);
    try testing.expectEqual(@as(i64, 1001), ap.value.pid);
    try testing.expectEqualStrings("/dev/ttys014", ap.value.tty.?);
}

test "foreground-pid sampling pushes META on change only (wp3)" {
    const alloc = testing.allocator;
    var clock: TestClock = .{};
    var fc: FakeChild = .{ .alloc = alloc };
    defer fc.deinit();
    var kids = [_]*FakeChild{&fc};
    var sp: FakeSpawner = .{ .children = &kids };
    var prng = std.Random.DefaultPrng.init(43);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 4096, prng.random());
    defer h.deinit();
    try h.server.start();
    try h.client.handshake();
    _ = try h.server.waitHandshake();

    const o = try doOpen(&h, .{ .rows = 24, .cols = 80 });

    // The shell puts a program in the foreground → next tick pushes META.
    fc.mutex.lock();
    fc.fake_fg_pid = 4321;
    fc.mutex.unlock();
    h.server.store.sampleForegroundPids();

    // Unchanged fg on later ticks must NOT re-push; then a change pushes again.
    h.server.store.sampleForegroundPids();
    fc.mutex.lock();
    fc.fake_fg_pid = 4322;
    fc.mutex.unlock();
    h.server.store.sampleForegroundPids();

    // Exactly two METAs arrive, in order (a spurious duplicate would make the
    // second read observe 4321 again — `waitControl` skips nothing here since
    // no other control frames are in flight).
    const m1 = try h.client.waitControl(.meta);
    try testing.expectEqual(o.channel, m1.channel);
    var p1 = try protocol.parseJson(protocol.Meta, alloc, m1.payload);
    defer p1.deinit();
    try testing.expectEqual(@as(i64, 4321), p1.value.foreground_pid.?);

    const m2 = try h.client.waitControl(.meta);
    var p2 = try protocol.parseJson(protocol.Meta, alloc, m2.payload);
    defer p2.deinit();
    try testing.expectEqual(@as(i64, 4322), p2.value.foreground_pid.?);
}

/// A synthetic parent table: `pairs` are `{pid, ppid}`. Lets the descendants
/// push rules be asserted against a KNOWN process tree instead of whatever the
/// test runner's own children happen to be at that instant.
fn parentMap(alloc: Allocator, pairs: []const [2]i64) !descendants.ParentMap {
    var map: descendants.ParentMap = .empty;
    errdefer map.deinit(alloc);
    for (pairs) |p| try map.put(alloc, p[0], p[1]);
    return map;
}

test "descendants sampling pushes META{has_descendants} on change only (T356)" {
    const alloc = testing.allocator;
    var clock: TestClock = .{};
    var fc: FakeChild = .{ .alloc = alloc };
    defer fc.deinit();
    var kids = [_]*FakeChild{&fc};
    var sp: FakeSpawner = .{ .children = &kids };
    var prng = std.Random.DefaultPrng.init(356);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 4096, prng.random());
    defer h.deinit();
    try h.server.start();
    // Both sides advertise `session_busy`, so the bridge is installed.
    const caps = [_][]const u8{ protocol.capability.close_session, protocol.capability.session_busy };
    try h.client.handshakeCaps(&caps);
    _ = try h.server.waitHandshake();

    // The fake spawner's first session gets pid 1001 (`pid_base + 0`).
    const o = try doOpen(&h, .{ .rows = 24, .cols = 80 });

    // An idle prompt: the shell is in the table with nothing under it.
    var idle = try parentMap(alloc, &.{.{ 1001, 1 }});
    defer idle.deinit(alloc);
    // Something starts: a child, and a grandchild that the direct child spawned.
    var busy = try parentMap(alloc, &.{ .{ 1001, 1 }, .{ 2001, 1001 }, .{ 3001, 2001 } });
    defer busy.deinit(alloc);
    // The shell is not in the table at all (a failed/partial enumeration).
    var absent = try parentMap(alloc, &.{.{ 9001, 1 }});
    defer absent.deinit(alloc);

    // First sample: idle. Pushed even though "no descendants" is the state the
    // session was born in — the client starts at UNKNOWN and must be told.
    h.server.store.sampleDescendantsIn(&idle);
    // Same answer again: silence.
    h.server.store.sampleDescendantsIn(&idle);
    // Now busy.
    h.server.store.sampleDescendantsIn(&busy);
    // A table that cannot see the shell must not report anything — in
    // particular not `false`, which would skip a close confirmation while a job
    // is running. Runs between the two real transitions so a spurious push
    // would land here and be read as the wrong value below.
    h.server.store.sampleDescendantsIn(&absent);
    // Back to idle.
    h.server.store.sampleDescendantsIn(&idle);

    const want = [_]bool{ false, true, false };
    for (want) |w| {
        const f = try h.client.waitControl(.meta);
        try testing.expectEqual(o.channel, f.channel);
        var p = try protocol.parseJson(protocol.Meta, alloc, f.payload);
        defer p.deinit();
        try testing.expectEqual(w, p.value.has_descendants.?);
    }
}

test "cwd refresh pushes META{cwd} to the bound viewer when the directory moves, and only then (T1583)" {
    const alloc = testing.allocator;
    var clock: TestClock = .{};
    var fc: FakeChild = .{ .alloc = alloc };
    defer fc.deinit();
    var kids = [_]*FakeChild{&fc};
    var sp: FakeSpawner = .{ .children = &kids };
    var prng = std.Random.DefaultPrng.init(1583);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 4096, prng.random());
    defer h.deinit();
    try h.server.start();
    // Ungated: a plain handshake (no new capability) still gets the push.
    try h.client.handshake();
    _ = try h.server.waitHandshake();

    const o = try doOpen(&h, .{ .rows = 24, .cols = 80 });

    // The user `cd`s: the next refresh sees the move and tells the viewer.
    fc.fake_cwd = "C:\\work\\first";
    h.server.store.refreshCwds();
    const m1 = try h.client.waitControl(.meta);
    try testing.expectEqual(o.channel, m1.channel);
    var p1 = try protocol.parseJson(protocol.Meta, alloc, m1.payload);
    defer p1.deinit();
    try testing.expectEqualStrings("C:\\work\\first", p1.value.cwd.?);

    // Nothing moved: the refresh must be silent. Proven by making an unrelated
    // push the NEXT meta frame on the channel — a stray cwd re-push would have
    // been read here instead.
    h.server.store.refreshCwds();
    fc.mutex.lock();
    fc.fake_fg_pid = 4242;
    fc.mutex.unlock();
    h.server.store.sampleForegroundPids();
    const m2 = try h.client.waitControl(.meta);
    var p2 = try protocol.parseJson(protocol.Meta, alloc, m2.payload);
    defer p2.deinit();
    try testing.expect(p2.value.cwd == null);
    try testing.expectEqual(@as(i64, 4242), p2.value.foreground_pid.?);

    // A second `cd` is pushed too — the value tracks, it is not a one-shot.
    fc.fake_cwd = "C:\\work\\second";
    h.server.store.refreshCwds();
    const m3 = try h.client.waitControl(.meta);
    var p3 = try protocol.parseJson(protocol.Meta, alloc, m3.payload);
    defer p3.deinit();
    try testing.expectEqualStrings("C:\\work\\second", p3.value.cwd.?);
}

test "descendants sampling is silent for a peer without session_busy (T356)" {
    const alloc = testing.allocator;
    var clock: TestClock = .{};
    var fc: FakeChild = .{ .alloc = alloc };
    defer fc.deinit();
    var kids = [_]*FakeChild{&fc};
    var sp: FakeSpawner = .{ .children = &kids };
    var prng = std.Random.DefaultPrng.init(357);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 4096, prng.random());
    defer h.deinit();
    try h.server.start();
    // An OLDER APP: it never advertises `session_busy`.
    try h.client.handshake();
    _ = try h.server.waitHandshake();

    const o = try doOpen(&h, .{ .rows = 24, .cols = 80 });

    // No bridge was installed, so the whole sampler is a no-op — and the outer
    // `sampleDescendants` never even takes a process snapshot.
    var busy = try parentMap(alloc, &.{ .{ 1001, 1 }, .{ 2001, 1001 } });
    defer busy.deinit(alloc);
    h.server.store.sampleDescendantsIn(&busy);
    h.server.store.sampleDescendants();

    // Prove the silence is the gate, not a dead channel: a foreground-pid push
    // on the SAME channel still arrives, and it is the FIRST meta frame — so a
    // stray `has_descendants` push would have been read here and failed.
    fc.mutex.lock();
    fc.fake_fg_pid = 777;
    fc.mutex.unlock();
    h.server.store.sampleForegroundPids();

    const f = try h.client.waitControl(.meta);
    try testing.expectEqual(o.channel, f.channel);
    var p = try protocol.parseJson(protocol.Meta, alloc, f.payload);
    defer p.deinit();
    try testing.expectEqual(@as(i64, 777), p.value.foreground_pid.?);
    try testing.expect(p.value.has_descendants == null);
}

test "descendants sampling re-pushes to a freshly re-bound viewer (T356)" {
    const alloc = testing.allocator;
    var clock: TestClock = .{};
    var fc: FakeChild = .{ .alloc = alloc };
    defer fc.deinit();
    var kids = [_]*FakeChild{&fc};
    var sp: FakeSpawner = .{ .children = &kids };
    var prng = std.Random.DefaultPrng.init(358);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 4096, prng.random());
    defer h.deinit();
    try h.server.start();
    const caps = [_][]const u8{ protocol.capability.close_session, protocol.capability.session_busy };
    try h.client.handshakeCaps(&caps);
    _ = try h.server.waitHandshake();

    const o = try doOpen(&h, .{ .rows = 24, .cols = 80 });

    var idle = try parentMap(alloc, &.{.{ 1001, 1 }});
    defer idle.deinit(alloc);
    h.server.store.sampleDescendantsIn(&idle);
    const first = try h.client.waitControl(.meta);
    var fp = try protocol.parseJson(protocol.Meta, alloc, first.payload);
    defer fp.deinit();
    try testing.expect(!fp.value.has_descendants.?);

    // Re-ATTACH (the app-relaunch path). The previous viewer's pushes died with
    // its connection, so the agent's record must be cleared and the CURRENT
    // answer re-sent even though it has not changed.
    try h.client.sendControlJson(.attach, protocol.control_channel, protocol.Attach{
        .session_id = o.id[0..],
        .rows = 24,
        .cols = 80,
    });
    _ = try h.client.waitControl(.attached);

    h.server.store.sampleDescendantsIn(&idle);
    const again = try h.client.waitControl(.meta);
    var ap = try protocol.parseJson(protocol.Meta, alloc, again.payload);
    defer ap.deinit();
    try testing.expect(!ap.value.has_descendants.?);
}

test "OPEN with a tty-less spawner elides tty (Windows / older-agent shape)" {
    const alloc = testing.allocator;
    var clock: TestClock = .{};
    var fc: FakeChild = .{ .alloc = alloc };
    defer fc.deinit();
    var kids = [_]*FakeChild{&fc};
    var sp: FakeSpawner = .{ .children = &kids }; // tty = null
    var prng = std.Random.DefaultPrng.init(42);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 4096, prng.random());
    defer h.deinit();
    try h.server.start();
    try h.client.handshake();
    _ = try h.server.waitHandshake();

    try h.client.sendControlJson(.open, protocol.control_channel, protocol.Open{ .rows = 24, .cols = 80 });
    const of = try h.client.waitControl(.opened);
    var op = try protocol.parseJson(protocol.Opened, alloc, of.payload);
    defer op.deinit();
    try testing.expect(op.value.tty == null);
}

test "ATTACH gap-fills retained ring bytes in (L, S]" {
    const alloc = testing.allocator;
    var clock: TestClock = .{};
    var fc: FakeChild = .{ .alloc = alloc };
    defer fc.deinit();
    var kids = [_]*FakeChild{&fc};
    var sp: FakeSpawner = .{ .children = &kids };
    var prng = std.Random.DefaultPrng.init(5);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 4096, prng.random());
    defer h.deinit();
    try h.server.start();
    try h.client.handshake();
    _ = try h.server.waitHandshake();

    const o = try doOpen(&h, .{ .rows = 24, .cols = 80 });
    h.server.onChildOutput(o.channel, "ABCDEFGHIJ"); // offsets 0..10, S = 10
    _ = try h.client.nextData(); // drain live

    // Client only saw up to offset 4; expects gap-fill of (4,10] = "EFGHIJ".
    var id_buf: [32]u8 = o.id;
    try h.client.sendControlJson(.attach, protocol.control_channel, protocol.Attach{
        .session_id = id_buf[0..],
        .rows = 24,
        .cols = 80,
        .last_byte_offset = 4,
    });
    _ = try h.client.waitControl(.attached);
    const d = try h.client.nextData();
    const dp = try protocol.DataPayload.decode(d.?.payload);
    try testing.expectEqual(@as(u64, 4), dp.byte_offset);
    try testing.expectEqualSlices(u8, "EFGHIJ", dp.bytes);
}

test "ATTACHED reports the pre-attach capture geometry (replay_rows/cols, T106)" {
    const alloc = testing.allocator;
    var clock: TestClock = .{};
    var fc: FakeChild = .{ .alloc = alloc };
    defer fc.deinit();
    var kids = [_]*FakeChild{&fc};
    var sp: FakeSpawner = .{ .children = &kids };
    var prng = std.Random.DefaultPrng.init(11);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 4096, prng.random());
    defer h.deinit();
    try h.server.start();
    try h.client.handshake();
    _ = try h.server.waitHandshake();

    // Open at 5x20 — the geometry the retained ring bytes are drawn at.
    const o = try doOpen(&h, .{ .rows = 5, .cols = 20 });
    h.server.onChildOutput(o.channel, "hello");
    _ = try h.client.nextData(); // drain live

    // Re-attach with a DIFFERENT seed geometry: `rows`/`cols` echo the new
    // seed (the attach applied it), while `replay_rows`/`replay_cols` carry
    // the pre-attach geometry so the client can replay the geometry-bound
    // ring bytes at the size they were drawn at (T106).
    var id_buf: [32]u8 = o.id;
    try h.client.sendControlJson(.attach, protocol.control_channel, protocol.Attach{
        .session_id = id_buf[0..],
        .rows = 40,
        .cols = 120,
    });
    const af = try h.client.waitControl(.attached);
    var ap = try protocol.parseJson(protocol.Attached, alloc, af.payload);
    defer ap.deinit();
    try testing.expectEqual(protocol.Attached.AttachStatus.alive, ap.value.status);
    try testing.expectEqual(@as(u16, 40), ap.value.rows);
    try testing.expectEqual(@as(u16, 120), ap.value.cols);
    try testing.expectEqual(@as(u16, 5), ap.value.replay_rows);
    try testing.expectEqual(@as(u16, 20), ap.value.replay_cols);
    _ = try h.client.nextData(); // drain the full-ring gap-fill replay
}

test "ATTACH to unknown session → not_found" {
    const alloc = testing.allocator;
    var clock: TestClock = .{};
    var sp: FakeSpawner = .{ .children = &.{} };
    var prng = std.Random.DefaultPrng.init(6);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 4096, prng.random());
    defer h.deinit();
    try h.server.start();
    try h.client.handshake();
    _ = try h.server.waitHandshake();

    const bogus = "ffffffffffffffffffffffffffffffff";
    try h.client.sendControlJson(.attach, protocol.control_channel, protocol.Attach{
        .session_id = bogus,
        .rows = 24,
        .cols = 80,
    });
    const af = try h.client.waitControl(.attached);
    var ap = try protocol.parseJson(protocol.Attached, alloc, af.payload);
    defer ap.deinit();
    try testing.expectEqual(protocol.Attached.AttachStatus.not_found, ap.value.status);
}

test "child exit emits EXIT after final DATA; reattach → dead+exit_code; CLOSE frees" {
    const alloc = testing.allocator;
    var clock: TestClock = .{ .ms = 500 };
    var fc: FakeChild = .{ .alloc = alloc };
    defer fc.deinit();
    var kids = [_]*FakeChild{&fc};
    var sp: FakeSpawner = .{ .children = &kids };
    var prng = std.Random.DefaultPrng.init(7);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 4096, prng.random());
    defer h.deinit();
    try h.server.start();
    try h.client.handshake();
    _ = try h.server.waitHandshake();

    const o = try doOpen(&h, .{ .rows = 24, .cols = 80 });

    // Final output, THEN the child exits. onChildOutput emits DATA then (reaping)
    // EXIT — so the client must see DATA before EXIT (§4.2 ordering).
    fc.setExit(3);
    clock.ms = 1500; // 1000ms runtime
    h.server.onChildOutput(o.channel, "bye");

    const d = try h.client.nextData();
    const dp = try protocol.DataPayload.decode(d.?.payload);
    try testing.expectEqualSlices(u8, "bye", dp.bytes);

    const ef = try h.client.waitControl(.exit);
    var ep = try protocol.parseJson(protocol.Exit, alloc, ef.payload);
    defer ep.deinit();
    try testing.expectEqual(@as(i64, 3), ep.value.code);
    try testing.expectEqual(@as(u64, 1000), ep.value.runtime_ms);

    // Reattach → tombstone: dead + exit_code.
    var id_buf: [32]u8 = o.id;
    try h.client.sendControlJson(.attach, protocol.control_channel, protocol.Attach{
        .session_id = id_buf[0..],
        .rows = 24,
        .cols = 80,
    });
    const af = try h.client.waitControl(.attached);
    var ap = try protocol.parseJson(protocol.Attached, alloc, af.payload);
    defer ap.deinit();
    try testing.expectEqual(protocol.Attached.AttachStatus.dead, ap.value.status);
    try testing.expectEqual(@as(i64, 3), ap.value.exit_code.?);

    // CLOSE frees the tombstone + terminates the child handle.
    try h.client.sendControlRaw(.close, o.channel, "");
    // Wait for the LAST of CLOSE's two phases (see `FakeChild.waitTerminated`):
    // the unlink lands under the store lock, the terminate after it, so waiting
    // only for the session to vanish would race the terminate assertion below.
    try testing.expect(fc.waitTerminated());
    {
        h.server.store.mutex.lock();
        defer h.server.store.mutex.unlock();
        try testing.expect(h.server.store.table.getByChannel(o.channel) == null);
    }
}

test "CLOSE_SESSION by id: frees the session + terminates the child; unknown id → found=false" {
    const alloc = testing.allocator;
    var clock: TestClock = .{ .ms = 500 };
    var fc: FakeChild = .{ .alloc = alloc };
    defer fc.deinit();
    var kids = [_]*FakeChild{&fc};
    var sp: FakeSpawner = .{ .children = &kids };
    var prng = std.Random.DefaultPrng.init(11);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 4096, prng.random());
    defer h.deinit();
    try h.server.start();
    try h.client.handshake();

    // The agent advertises the close_session capability; with the mock client also
    // advertising it, the negotiated intersection is true (a new app can gate on it).
    const neg = try h.server.waitHandshake();
    try testing.expect(neg.close_session);

    const o = try doOpen(&h, .{ .rows = 24, .cols = 80 });

    // CLOSE_SESSION addressed BY ID on a distinct request channel (NOT the session
    // channel — this is the chooser's "Kill" of a session with no local pane). The
    // reply rides the request channel.
    const req_channel: u128 = 0xC0FFEE;
    try h.client.sendControlJson(.close_session, req_channel, protocol.CloseSession{
        .session_id = o.id[0..],
    });
    const rf = try h.client.waitControl(.close_session_result);
    try testing.expectEqual(req_channel, rf.channel);
    var rp = try protocol.parseJson(protocol.CloseSessionResult, alloc, rf.payload);
    defer rp.deinit();
    try testing.expect(rp.value.found);
    try testing.expect(rp.value.ok);
    try testing.expectEqualStrings(o.id[0..], rp.value.session_id);

    // The session is gone and the child was terminated (same as a CLOSE) — and
    // the terminate is the LATER of the two, so wait on that one.
    try testing.expect(fc.waitTerminated());
    {
        h.server.store.mutex.lock();
        defer h.server.store.mutex.unlock();
        try testing.expect(h.server.store.table.getByChannel(o.channel) == null);
    }

    // CLOSE_SESSION for an unknown id → found=false, ok=false (definitive answer).
    const bogus = "ffffffffffffffffffffffffffffffff";
    try h.client.sendControlJson(.close_session, req_channel, protocol.CloseSession{
        .session_id = bogus,
    });
    const rf2 = try h.client.waitControl(.close_session_result);
    var rp2 = try protocol.parseJson(protocol.CloseSessionResult, alloc, rf2.payload);
    defer rp2.deinit();
    try testing.expect(!rp2.value.found);
    try testing.expect(!rp2.value.ok);
}

test "CLOSE_SESSION replies BEFORE the child teardown (T326: reply is not gated on terminate)" {
    // Regression guard for the reply-first ordering. handleCloseSession used to
    // terminate the child + persist metadata to disk BEFORE sending
    // CLOSE_SESSION_RESULT, so a Kill of a session with a LIVE child could
    // exceed the client's 5s RPC budget and report error.Timeout for a close
    // that WORKED. The outcome (found/ok) is fully decided by the unlink, so
    // the reply must arrive even while the child's teardown is still in
    // flight — asserted here by gating `terminate` shut and demanding the
    // reply anyway (ordering, not a wall-clock number).
    const alloc = testing.allocator;
    var clock: TestClock = .{ .ms = 500 };
    var term_entered: std.Thread.ResetEvent = .{};
    var term_release: std.Thread.ResetEvent = .{};
    var fc: FakeChild = .{
        .alloc = alloc,
        .term_gate_entered = &term_entered,
        .term_gate_release = &term_release,
    };
    defer fc.deinit();
    var kids = [_]*FakeChild{&fc};
    var sp: FakeSpawner = .{ .children = &kids };
    var prng = std.Random.DefaultPrng.init(23);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 4096, prng.random());
    defer h.deinit(); // runs LAST: joins server threads (gate released below first)
    defer term_release.set(); // runs BEFORE deinit so a blocked terminate can finish
    try h.server.start();
    try h.client.handshake();
    _ = try h.server.waitHandshake();

    const o = try doOpen(&h, .{ .rows = 24, .cols = 80 });

    const req_channel: u128 = 0x326;
    try h.client.sendControlJson(.close_session, req_channel, protocol.CloseSession{
        .session_id = o.id[0..],
    });

    // THE ASSERTION: the reply arrives while terminate is still blocked. The
    // mock client's loopback reads are bounded (T258), so a pre-fix ordering
    // fails red with a read timeout here instead of wedging the lane.
    const rf = try h.client.waitControl(.close_session_result);
    try testing.expectEqual(req_channel, rf.channel);
    var rp = try protocol.parseJson(protocol.CloseSessionResult, alloc, rf.payload);
    defer rp.deinit();
    try testing.expect(rp.value.found);
    try testing.expect(rp.value.ok);
    // The child has NOT been reaped yet: `terminated` only flips after the gate
    // releases, so reply-before-reap is proven by ordering alone.
    try testing.expect(!fc.wasTerminated());
    // But the session is already gone from the table — the unlink, which is
    // what the reply reports on, landed before the reply was sent.
    {
        h.server.store.mutex.lock();
        defer h.server.store.mutex.unlock();
        try testing.expect(h.server.store.table.getByChannel(o.channel) == null);
    }

    // Release the teardown; it must still complete normally.
    term_release.set();
    try testing.expect(fc.waitTerminated());
}
