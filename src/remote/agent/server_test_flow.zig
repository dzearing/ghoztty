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
const Server = server.Server;
const TestClock = server.TestClock;
const catch_up_chunk = server.catch_up_chunk;
const data_queue_high_water = server.data_queue_high_water;
const doOpen = server.doOpen;
const drainLiveData = server.drainLiveData;
const max_coalesced_payload = server.max_coalesced_payload;
const testing = server.testing;
const waitUntil = server.waitUntil;

test "RESIZE and SIGNAL are recorded on the child" {
    const alloc = testing.allocator;
    var clock: TestClock = .{};
    var fc: FakeChild = .{ .alloc = alloc };
    defer fc.deinit();
    var kids = [_]*FakeChild{&fc};
    var sp: FakeSpawner = .{ .children = &kids };
    var prng = std.Random.DefaultPrng.init(8);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 4096, prng.random());
    defer h.deinit();
    try h.server.start();
    try h.client.handshake();
    _ = try h.server.waitHandshake();

    const o = try doOpen(&h, .{ .rows = 24, .cols = 80 });
    try h.client.sendControlJson(.resize, o.channel, protocol.Resize{ .rows = 50, .cols = 120, .px_w = 1, .px_h = 2 });
    try h.client.sendControlJson(.signal, o.channel, protocol.Signal{ .name = "INT" });

    // Wait until both are observed (control reader is async) — and fail HERE,
    // at the wait, if they never are. This bool used to be discarded, so a
    // timed-out wait fell through to a `.?` and the lane's headline was
    // `attempt to use null value` with no hint of what had been awaited (T183).
    const P = struct {
        fn both(c: *FakeChild) bool {
            return c.lastResize() != null and c.lastSignalIs("INT");
        }
    };
    try testing.expect(waitUntil("the child to see both the resize and the signal", P.both, .{&fc}));
    try testing.expectEqual([4]u16{ 50, 120, 1, 2 }, fc.lastResize().?);
    try testing.expect(fc.lastSignalIs("INT"));
    // Session dims updated.
    h.server.store.mutex.lock();
    const s = h.server.store.table.getByChannel(o.channel).?;
    const s_rows = s.rows;
    h.server.store.mutex.unlock();
    try testing.expectEqual(@as(u16, 50), s_rows);
}

test "FLOW pause halts streaming; resume continues from buffered offset" {
    const alloc = testing.allocator;
    var clock: TestClock = .{};
    var fc: FakeChild = .{ .alloc = alloc };
    defer fc.deinit();
    var kids = [_]*FakeChild{&fc};
    var sp: FakeSpawner = .{ .children = &kids };
    var prng = std.Random.DefaultPrng.init(9);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 4096, prng.random());
    defer h.deinit();
    try h.server.start();
    try h.client.handshake();
    _ = try h.server.waitHandshake();

    const o = try doOpen(&h, .{ .rows = 24, .cols = 80 });

    // Pause the channel, then feed output — it must NOT be framed (only ringed).
    try h.client.sendControlRaw(.flow, protocol.control_channel, blk: {
        const fl: protocol.Flow = .{ .channel = o.channel, .op = .pause };
        var buf: [protocol.Flow.encoded_len]u8 = undefined;
        _ = fl.encodeInto(&buf);
        break :blk &buf;
    });
    // Wait until the pause is applied.
    const P = struct {
        fn streaming(s: *Server, ch: u128) bool {
            s.store.mutex.lock();
            defer s.store.mutex.unlock();
            return s.store.table.getByChannel(ch).?.streaming;
        }
        fn paused(s: *Server, ch: u128) bool {
            return !streaming(s, ch);
        }
    };
    try testing.expect(waitUntil("the session to stop streaming (paused)", P.paused, .{ h.server, o.channel }));
    h.server.onChildOutput(o.channel, "PAUSED"); // ringed at offset 0, not sent

    // Resume → the agent first sends what the viewer missed while paused, then
    // output streams live again, contiguous with it.
    try h.client.sendControlRaw(.flow, protocol.control_channel, blk: {
        const fl: protocol.Flow = .{ .channel = o.channel, .op = .@"resume" };
        var buf: [protocol.Flow.encoded_len]u8 = undefined;
        _ = fl.encodeInto(&buf);
        break :blk &buf;
    });
    try testing.expect(waitUntil("the session to resume streaming", P.streaming, .{ h.server, o.channel }));
    h.server.onChildOutput(o.channel, "LIVE"); // streams at offset 6

    // The paused output is NOT lost: it arrives first, from offset 0, and live
    // output continues right after it - no gap, no repeat. Read by BYTES, not
    // by frames (T2685): the catch-up and "LIVE" are enqueued back to back, so
    // the writer hands them over as two frames or, when it is behind (a loaded
    // floor lane), as one coalesced "PAUSEDLIVE" frame (T1464). Either is the
    // same stream; drainLiveData asserts the contiguity that is the promise.
    var got = try drainLiveData(&h.client, alloc, o.channel, 0, "PAUSEDLIVE".len);
    defer got.deinit(alloc);
    try testing.expectEqualSlices(u8, "PAUSEDLIVE", got.items);
}

test "T3148: a catch-up frames one piece per store-lock hold and the writer delivers the rest in order" {
    // PA-I21: a resume used to refill the whole 4 MiB room in one store-lock
    // hold, stalling every session's output appends behind it.
    const alloc = testing.allocator;
    var clock: TestClock = .{};
    var fc: FakeChild = .{ .alloc = alloc };
    defer fc.deinit();
    var kids = [_]*FakeChild{&fc};
    var sp: FakeSpawner = .{ .children = &kids };
    var prng = std.Random.DefaultPrng.init(3148);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 1024 * 1024, prng.random());
    defer h.deinit();
    try h.server.start();
    try h.client.handshake();
    _ = try h.server.waitHandshake();
    const o = try doOpen(&h, .{ .rows = 24, .cols = 80 });

    // Paused: the output is ringed and nothing is framed.
    {
        h.server.store.mutex.lock();
        defer h.server.store.mutex.unlock();
        h.server.store.table.getByChannel(o.channel).?.streaming = false;
    }
    const total = catch_up_chunk * 3 + 1000;
    const printed = try alloc.alloc(u8, total);
    defer alloc.free(printed);
    for (printed, 0..) |*b, i| b.* = @intCast('a' + (i % 26));
    var fed: usize = 0;
    while (fed < total) {
        const n = @min(4096, total - fed);
        h.server.onChildOutput(o.channel, printed[fed .. fed + n]);
        fed += n;
    }

    // Resume and catch up under ONE lock hold: exactly one piece is framed.
    // (The writer cannot move `sent_offset` while this test holds the lock.)
    {
        h.server.store.mutex.lock();
        defer h.server.store.mutex.unlock();
        const s = h.server.store.table.getByChannel(o.channel).?;
        try testing.expectEqual(@as(u64, 0), s.sent_offset);
        s.streaming = true;
        h.server.catchUpLocked(s);
        try testing.expectEqual(@as(u64, catch_up_chunk), s.sent_offset);
    }

    // The writer carries on with the rest, between lock holds: everything
    // arrives, in order, with no gap and no repeat.
    var got = try drainLiveData(&h.client, alloc, o.channel, 0, total);
    defer got.deinit(alloc);
    try testing.expectEqualSlices(u8, printed, got.items);
}

test "a full outbound queue holds output in the ring and delivers it in order when there is room" {
    const alloc = testing.allocator;
    var clock: TestClock = .{};
    var fc: FakeChild = .{ .alloc = alloc };
    defer fc.deinit();
    var kids = [_]*FakeChild{&fc};
    var sp: FakeSpawner = .{ .children = &kids };
    var prng = std.Random.DefaultPrng.init(11);

    // A ring big enough to hold the whole backlog.
    var h = try Harness.init(alloc, .raw, &clock, &sp, 1024 * 1024, prng.random());
    defer h.deinit();
    try h.server.start();
    try h.client.handshake();
    _ = try h.server.waitHandshake();

    const o = try doOpen(&h, .{ .rows = 24, .cols = 80 });

    // The viewer has stopped reading: the queue is at its limit. (Stood in
    // for directly — the loopback stream never blocks the writer.)
    h.server.write_mutex.lock();
    h.server.queued_data_bytes = data_queue_high_water;
    h.server.write_mutex.unlock();

    // The child prints more than three catch-up chunks' worth, in pieces.
    const total = catch_up_chunk * 3 + 1000;
    const printed = try alloc.alloc(u8, total);
    defer alloc.free(printed);
    for (printed, 0..) |*b, i| b.* = @intCast('a' + (i % 26));
    var fed: usize = 0;
    while (fed < total) {
        const n = @min(4096, total - fed);
        h.server.onChildOutput(o.channel, printed[fed .. fed + n]);
        fed += n;
    }

    // Nothing was queued for it, and the session knows the viewer is behind.
    {
        h.server.store.mutex.lock();
        defer h.server.store.mutex.unlock();
        const s = h.server.store.table.getByChannel(o.channel).?;
        try testing.expectEqual(@as(u64, 0), s.sent_offset);
        try testing.expectEqual(@as(u64, total), s.out_offset.value);
    }
    {
        h.server.write_mutex.lock();
        defer h.server.write_mutex.unlock();
        try testing.expectEqual(data_queue_high_water, h.server.queued_data_bytes);
        for (h.server.write_queue.items) |f| try testing.expect(f.stream != .data);
    }

    // The viewer reads again: the queue empties, and the next output finds
    // the session behind and has the writer catch it up.
    h.server.write_mutex.lock();
    h.server.queued_data_bytes = 0;
    h.server.write_mutex.unlock();
    h.server.onChildOutput(o.channel, "TAIL");

    // Everything arrives, in order, with no gap and no repeat, in bounded
    // pieces. The writer catches up in `catch_up_chunk`
    // pieces, and this branch's writer then merges contiguous DATA already
    // queued (T1464, `coalesceRun`), so a piece on the wire is bounded by
    // the larger of the two rather than by the chunk alone (T3102).
    const max_piece = @max(catch_up_chunk, max_coalesced_payload);
    const got = try alloc.alloc(u8, total + 4);
    defer alloc.free(got);
    var at: usize = 0;
    while (at < total + 4) {
        const d = (try h.client.nextData()).?;
        const dp = try protocol.DataPayload.decode(d.payload);
        try testing.expectEqual(@as(u64, at), dp.byte_offset);
        try testing.expect(dp.bytes.len <= max_piece);
        @memcpy(got[at .. at + dp.bytes.len], dp.bytes);
        at += dp.bytes.len;
    }
    try testing.expectEqualSlices(u8, printed, got[0..total]);
    try testing.expectEqualSlices(u8, "TAIL", got[total..]);

    // And the session is level again, so output streams live.
    h.server.onChildOutput(o.channel, "LIVE");
    const d = (try h.client.nextData()).?;
    const dp = try protocol.DataPayload.decode(d.payload);
    try testing.expectEqual(@as(u64, total + 4), dp.byte_offset);
    try testing.expectEqualSlices(u8, "LIVE", dp.bytes);
}

test "T3028: an ATTACH replay to a viewer whose queue is full waits for room and arrives whole, in order" {
    // PA-I14: the attach gap-fill used to be framed as one DATA frame of up
    // to a whole ring, whatever the queue held. With no snapshot to follow it
    // now goes through the catch-up path: nothing past the bound is queued,
    // and the replay follows, in order, once the viewer reads again.
    const alloc = testing.allocator;
    var clock: TestClock = .{};
    var fc: FakeChild = .{ .alloc = alloc };
    defer fc.deinit();
    var kids = [_]*FakeChild{&fc};
    var sp: FakeSpawner = .{ .children = &kids };
    var prng = std.Random.DefaultPrng.init(3028);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 1024 * 1024, prng.random());
    defer h.deinit();
    try h.server.start();
    try h.client.handshake();
    _ = try h.server.waitHandshake();
    const o = try doOpen(&h, .{ .rows = 24, .cols = 80 });

    const total = catch_up_chunk * 3 + 1000;
    const printed = try alloc.alloc(u8, total);
    defer alloc.free(printed);
    for (printed, 0..) |*b, i| b.* = @intCast('a' + (i % 26));
    h.server.onChildOutput(o.channel, printed);
    {
        // Drain the live copy.
        var at: usize = 0;
        while (at < total) {
            const d = (try h.client.nextData()).?;
            at += (try protocol.DataPayload.decode(d.payload)).bytes.len;
        }
    }

    // The viewer stops reading, then re-attaches from the very start.
    h.server.write_mutex.lock();
    h.server.queued_data_bytes = data_queue_high_water;
    h.server.write_mutex.unlock();
    var id_buf: [32]u8 = o.id;
    try h.client.sendControlJson(.attach, protocol.control_channel, protocol.Attach{
        .session_id = id_buf[0..],
        .rows = 24,
        .cols = 80,
    });
    _ = try h.client.waitControl(.attached);

    // Nothing was queued past the bound; the session knows it is behind.
    {
        h.server.write_mutex.lock();
        defer h.server.write_mutex.unlock();
        try testing.expectEqual(data_queue_high_water, h.server.queued_data_bytes);
        for (h.server.write_queue.items) |f| try testing.expect(f.stream != .data);
    }
    {
        h.server.store.mutex.lock();
        defer h.server.store.mutex.unlock();
        const s = h.server.store.table.getByChannel(o.channel).?;
        try testing.expectEqual(@as(u64, 0), s.sent_offset);
    }

    // Room again: the next output has the writer catch the replay up.
    h.server.write_mutex.lock();
    h.server.queued_data_bytes = 0;
    h.server.write_mutex.unlock();
    h.server.onChildOutput(o.channel, "TAIL");

    const got = try alloc.alloc(u8, total + 4);
    defer alloc.free(got);
    var at: usize = 0;
    while (at < total + 4) {
        const d = (try h.client.nextData()).?;
        const dp = try protocol.DataPayload.decode(d.payload);
        try testing.expectEqual(@as(u64, at), dp.byte_offset);
        @memcpy(got[at .. at + dp.bytes.len], dp.bytes);
        at += dp.bytes.len;
    }
    try testing.expectEqualSlices(u8, printed, got[0..total]);
    try testing.expectEqualSlices(u8, "TAIL", got[total..]);
}

test "T3028: an ATTACH replay ahead of a snapshot is trimmed to the room left, and the trimmed head is reported" {
    // With a grid snapshot to follow, the replay must go out first and in one
    // piece, so it cannot wait. A queue with little room gets the newest part
    // of the gap that fits, behind the usual lost-bytes marker.
    const alloc = testing.allocator;
    var clock: TestClock = .{};
    var fc: FakeChild = .{ .alloc = alloc };
    defer fc.deinit();
    var kids = [_]*FakeChild{&fc};
    var sp: FakeSpawner = .{ .children = &kids };
    var prng = std.Random.DefaultPrng.init(30282);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 1024 * 1024, prng.random());
    defer h.deinit();
    try h.server.start();
    const caps = [_][]const u8{ protocol.capability.close_session, protocol.capability.grid_snapshot };
    try h.client.handshakeCaps(&caps);
    _ = try h.server.waitHandshake();
    const o = try doOpen(&h, .{ .rows = 24, .cols = 80 });

    const total: usize = 20_000;
    const printed = try alloc.alloc(u8, total);
    defer alloc.free(printed);
    for (printed, 0..) |*b, i| b.* = if (i % 80 == 79) '\n' else @intCast('a' + (i % 26));
    h.server.onChildOutput(o.channel, printed);
    {
        var at: usize = 0;
        while (at < total) {
            const d = (try h.client.nextData()).?;
            at += (try protocol.DataPayload.decode(d.payload)).bytes.len;
        }
    }

    // 1000 bytes of room left; the client resumes from offset 100.
    const room: usize = 1000;
    h.server.write_mutex.lock();
    h.server.queued_data_bytes = data_queue_high_water - room;
    h.server.write_mutex.unlock();
    var id_buf: [32]u8 = o.id;
    try h.client.sendControlJson(.attach, protocol.control_channel, protocol.Attach{
        .session_id = id_buf[0..],
        .rows = 24,
        .cols = 80,
        .last_byte_offset = 100,
    });
    _ = try h.client.waitControl(.attached);

    // The marker names the trimmed head, anchored at the resume point...
    const m = (try h.client.nextData()).?;
    const mp = try protocol.DataPayload.decode(m.payload);
    try testing.expectEqual(@as(u64, 100), mp.byte_offset);
    var want_buf: [96]u8 = undefined;
    const want_marker = try std.fmt.bufPrint(&want_buf, "\r\n[ghoztty: {d} bytes of scrollback lost during disconnect]\r\n", .{total - room - 100});
    try testing.expectEqualSlices(u8, want_marker, mp.bytes);
    // ...then the newest `room` bytes of the gap, ending at S. (The snapshot
    // repaint rides plain DATA at S for this peer, so the writer may have
    // merged it onto the end of this frame.)
    const r = (try h.client.nextData()).?;
    const rp = try protocol.DataPayload.decode(r.payload);
    try testing.expectEqual(@as(u64, total - room), rp.byte_offset);
    try testing.expect(std.mem.startsWith(u8, rp.bytes, printed[total - room ..]));
}

test "T3028: a RELAUNCH replay to a viewer whose queue is full waits for room and arrives whole, before live output" {
    const ring_snapshot = @import("ring_snapshot.zig");
    const alloc = testing.allocator;
    var clock: TestClock = .{ .ms = 100 };
    var fc: FakeChild = .{ .alloc = alloc };
    defer fc.deinit();
    var kids = [_]*FakeChild{&fc};
    var sp: FakeSpawner = .{ .children = &kids };
    var prng = std.Random.DefaultPrng.init(30283);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 1 << 16, prng.random());
    var tmp = testing.tmpDir(.{});
    const dir_path = try tmp.dir.realpathAlloc(alloc, ".");
    const meta = try std.fs.path.join(alloc, &.{ dir_path, "sessions.json" });
    const rings = try std.fs.path.join(alloc, &.{ dir_path, "rings" });
    h.store.meta_path = meta;
    h.store.rings_dir = rings;
    // Deinit before freeing the borrowed paths (see the reboot-replay test).
    defer {
        h.deinit();
        alloc.free(rings);
        alloc.free(meta);
        alloc.free(dir_path);
        tmp.cleanup();
    }

    const rec_id = "fedcfedcfedcfedcfedcfedcfedcfedc";
    const scrollback = "line-one\r\nline-two\r\n";
    {
        const recs = [_]@import("session_meta.zig").Record{.{ .id = rec_id, .argv = "sleep 600", .pinned = true, .created_ms = 50 }};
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
    const channel = (try h.client.waitControl(.attached)).channel;

    // The viewer stops reading before it asks for the relaunch.
    h.server.write_mutex.lock();
    h.server.queued_data_bytes = data_queue_high_water;
    h.server.write_mutex.unlock();
    try h.client.sendControlJson(.relaunch, protocol.control_channel, protocol.Relaunch{
        .session_id = rec_id,
        .rows = 24,
        .cols = 80,
    });
    const rf = try h.client.waitControl(.relaunched);
    var parsed = try protocol.parseJson(protocol.Relaunched, alloc, rf.payload);
    defer parsed.deinit();
    try testing.expect(parsed.value.ok and parsed.value.replayed);
    const replay_end = parsed.value.replay_bytes;
    try testing.expect(replay_end > 0);

    // Nothing was queued past the bound, and the session waits at offset 0.
    {
        h.server.write_mutex.lock();
        defer h.server.write_mutex.unlock();
        try testing.expectEqual(data_queue_high_water, h.server.queued_data_bytes);
        for (h.server.write_queue.items) |f| try testing.expect(f.stream != .data);
    }
    {
        h.server.store.mutex.lock();
        defer h.server.store.mutex.unlock();
        try testing.expectEqual(@as(u64, 0), h.server.store.table.getByChannel(channel).?.sent_offset);
    }

    // Room again: the child's first output brings the replay, then itself.
    h.server.write_mutex.lock();
    h.server.queued_data_bytes = 0;
    h.server.write_mutex.unlock();
    h.server.onChildOutput(channel, "fresh$ ");

    var got: std.ArrayList(u8) = .empty;
    defer got.deinit(alloc);
    while (got.items.len < replay_end + 7) {
        const d = (try h.client.nextData()).?;
        const dp = try protocol.DataPayload.decode(d.payload);
        try testing.expectEqual(@as(u64, got.items.len), dp.byte_offset);
        try got.appendSlice(alloc, dp.bytes);
    }
    try testing.expect(std.mem.startsWith(u8, got.items, "line-one\r\nline-two"));
    try testing.expectEqualSlices(u8, "fresh$ ", got.items[replay_end..]);
}

test "named pipe: a viewer that stops reading while a pane floods keeps the queue bounded and catches up with no gap" {
    // T3108: the test above stands in for a viewer that stopped reading by
    // setting the queue counter by hand, because the loopback never blocks
    // its writer. The Windows agent's real transport does: a named pipe has
    // a 64 KiB buffer, and once the viewer stops reading, the writer thread
    // blocks inside WriteFile. This is that state for real — the queue must
    // stop growing at its limit while the pane goes on printing, and once
    // the viewer reads again every byte must arrive, in order, from the ring.
    if (builtin.os.tag != .windows) return error.SkipZigTest;
    const pipe_stream = @import("../pipe_stream.zig");
    const alloc = testing.allocator;

    var nbuf: [128]u8 = undefined;
    const name = try std.fmt.bufPrint(&nbuf, "\\\\.\\pipe\\gztt-t3108-flood-{d}", .{std.os.windows.GetCurrentProcessId()});
    var listener = try pipe_stream.PipeListener.bind(alloc, name);
    defer listener.deinit();
    // Dial first, then accept on this thread: the bound instance takes the
    // client before ConnectNamedPipe runs, and accept() reads that as
    // PIPE_CONNECTED - so no accepter thread is needed (or can leak).
    const client_h = try pipe_stream.dialHandle(alloc, name);
    var client_end = pipe_stream.PipeStream.init(client_h);
    defer client_end.serverStream().close();
    var agent_end = pipe_stream.PipeStream.init(try listener.accept());

    var clock: TestClock = .{};
    var fc: FakeChild = .{ .alloc = alloc };
    defer fc.deinit();
    var kids = [_]*FakeChild{&fc};
    var sp: FakeSpawner = .{ .children = &kids };
    var prng = std.Random.DefaultPrng.init(3108);

    // The agent parses every byte a pane prints into its headless emulator,
    // which a Debug build does at roughly 120 KB/s; flooding six times the
    // production 4 MiB limit took four minutes. So this connection's limit
    // is lowered to 256 KiB (still four times the pipe's 64 KiB buffer, so
    // it is the queue bound that stops the flood, not the pipe), and the
    // flood is six times that, into a ring that holds all of it - the only
    // way a byte can go missing is the bridge losing it.
    const limit: usize = 256 * 1024;
    const total: usize = limit * 6;
    var h = try Harness.initData(alloc, .raw, &clock, &sp, total + 4096, prng.random(), .{
        .agent = agent_end.serverStream(),
        .client = client_end.serverStream(),
    });
    defer h.deinit();
    h.server.data_queue_limit = limit;
    try h.server.start();
    try h.client.handshake();
    _ = try h.server.waitHandshake();
    const o = try doOpen(&h, .{ .rows = 24, .cols = 80 });

    // The viewer reads nothing on the data pipe while the pane prints.
    const printed = try alloc.alloc(u8, total);
    defer alloc.free(printed);
    for (printed, 0..) |*b, i| b.* = switch (i % 80) {
        78 => '\r',
        79 => '\n',
        else => @intCast('a' + (i * 7 + i / 4096) % 26),
    };
    var peak_queued: usize = 0;
    var fed: usize = 0;
    while (fed < total) {
        const n = @min(16 * 1024, total - fed);
        h.server.onChildOutput(o.channel, printed[fed .. fed + n]);
        fed += n;
        h.server.write_mutex.lock();
        peak_queued = @max(peak_queued, h.server.queued_data_bytes);
        h.server.write_mutex.unlock();
    }

    // Bounded: the queue never went past its limit, however much was printed.
    try testing.expect(peak_queued <= limit);
    // And the bound actually engaged: with nobody reading, most of the
    // output is still only in the ring (otherwise this test proved nothing).
    {
        h.server.store.mutex.lock();
        defer h.server.store.mutex.unlock();
        const s = h.server.store.table.getByChannel(o.channel).?;
        try testing.expectEqual(@as(u64, total), s.out_offset.value);
        try testing.expect(s.sent_offset < total - 2 * limit);
    }

    // The viewer reads again: everything arrives, in order, with no gap and
    // no repeat — and with no further output needed to set it moving.
    var at: usize = 0;
    while (at < total) {
        const d = (try h.client.nextData()) orelse return error.EndOfStream;
        const dp = try protocol.DataPayload.decode(d.payload);
        try testing.expectEqual(@as(u64, at), dp.byte_offset);
        // The writer coalesces contiguous pieces it finds queued together
        // (T1464), so a frame is bounded by the larger of the two caps —
        // never by the size of the gap.
        try testing.expect(dp.bytes.len <= @max(catch_up_chunk, max_coalesced_payload));
        try testing.expectEqualSlices(u8, printed[at .. at + dp.bytes.len], dp.bytes);
        at += dp.bytes.len;
    }

    // Level again, so output streams live.
    h.server.onChildOutput(o.channel, "LIVE");
    const d = (try h.client.nextData()).?;
    const dp = try protocol.DataPayload.decode(d.payload);
    try testing.expectEqual(@as(u64, total), dp.byte_offset);
    try testing.expectEqualSlices(u8, "LIVE", dp.bytes);
}

test "PING is answered with PONG echoing the payload" {
    const alloc = testing.allocator;
    var clock: TestClock = .{};
    var sp: FakeSpawner = .{ .children = &.{} };
    var prng = std.Random.DefaultPrng.init(10);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 4096, prng.random());
    defer h.deinit();
    try h.server.start();
    try h.client.handshake();
    _ = try h.server.waitHandshake();

    const stamp = "\x00\x00\x00\x00\x00\x00\x00\x2a"; // arbitrary 8-byte payload
    try h.client.sendControlRaw(.ping, protocol.control_channel, stamp);
    const pong = try h.client.waitControl(.pong);
    try testing.expectEqualSlices(u8, stamp, pong.payload);
}

test "DETACH stops streaming but keeps the session alive" {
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

    const o = try doOpen(&h, .{ .rows = 24, .cols = 80 });
    try h.client.sendControlRaw(.detach, o.channel, "");
    const P = struct {
        fn detached(s: *Server, ch: u128) bool {
            s.store.mutex.lock();
            defer s.store.mutex.unlock();
            const sess = s.store.table.getByChannel(ch).?;
            return !sess.streaming and sess.alive;
        }
    };
    try testing.expect(waitUntil("the session to detach (alive, not streaming)", P.detached, .{ h.server, o.channel }));
    h.server.store.mutex.lock();
    const s = h.server.store.table.getByChannel(o.channel).?;
    const s_streaming = s.streaming;
    const s_alive = s.alive;
    h.server.store.mutex.unlock();
    try testing.expect(!s_streaming);
    try testing.expect(s_alive);
}

test "unknown channel DATA is ignored (no crash, no child write)" {
    const alloc = testing.allocator;
    var clock: TestClock = .{};
    var fc: FakeChild = .{ .alloc = alloc };
    defer fc.deinit();
    var kids = [_]*FakeChild{&fc};
    var sp: FakeSpawner = .{ .children = &kids };
    var prng = std.Random.DefaultPrng.init(12);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 4096, prng.random());
    defer h.deinit();
    try h.server.start();
    try h.client.handshake();
    _ = try h.server.waitHandshake();

    const o = try doOpen(&h, .{ .rows = 24, .cols = 80 });
    // Send DATA to a channel that doesn't exist; then a valid one. Only the valid
    // one should reach the child.
    try h.client.sendDataInput(0xDEAD_BEEF, 0, "ghost");
    try h.client.sendDataInput(o.channel, 0, "real");
    const P = struct {
        fn sawInput(c: *FakeChild, a: Allocator) !bool {
            const got = try c.inputCopy(a);
            defer a.free(got);
            return std.mem.eql(u8, got, "real");
        }
    };
    try testing.expect(waitUntil("the child to see the written input", P.sawInput, .{ &fc, alloc }));
    const got = try fc.inputCopy(alloc);
    defer alloc.free(got);
    try testing.expectEqualSlices(u8, "real", got); // "ghost" never landed
}

test "clean shutdown joins all threads without hanging or leaking" {
    const alloc = testing.allocator;
    var clock: TestClock = .{};
    var fc: FakeChild = .{ .alloc = alloc };
    defer fc.deinit();
    var kids = [_]*FakeChild{&fc};
    var sp: FakeSpawner = .{ .children = &kids };
    var prng = std.Random.DefaultPrng.init(13);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 4096, prng.random());
    // Open a session, leave it alive, then tear down via deinit (shutdown+destroy).
    try h.server.start();
    try h.client.handshake();
    _ = try h.server.waitHandshake();
    const o = try doOpen(&h, .{ .rows = 24, .cols = 80 });
    h.server.onChildOutput(o.channel, "some output"); // exercise the streaming path
    _ = try h.client.nextData();
    h.deinit(); // must not hang; testing.allocator catches leaks
}
