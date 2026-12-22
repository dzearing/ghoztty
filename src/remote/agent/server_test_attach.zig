const server_owner = @import("server.zig");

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

const Allocator = server_owner.Allocator;
const FakeChild = server_owner.FakeChild;
const FakeSpawner = server_owner.FakeSpawner;
const Harness = server_owner.Harness;
const MockClient = server_owner.MockClient;
const Server = server_owner.Server;
const TestClock = server_owner.TestClock;
const all_encodings = server_owner.all_encodings;
const doOpen = server_owner.doOpen;
const drainLiveData = server_owner.drainLiveData;
const testing = server_owner.testing;
const waitUntil = server_owner.waitUntil;

/// What a post-ATTACH drain saw: the offset the first frame was anchored at,
/// and every byte from there until the stream passed `past`.
const AttachData = struct {
    at: u64,
    bytes: std.ArrayList(u8),

    fn deinit(self: *AttachData, alloc: Allocator) void {
        self.bytes.deinit(alloc);
    }
};

/// Drain DATA frames after an ATTACH until the stream has gone past `past`
/// (the `snapshot_at_offset` the ATTACHED named), asserting contiguity.
///
/// The agent enqueues the gap-fill/ring replay and the repaint back to back, so
/// since T1464 the writer can hand them over as two frames or as one merged
/// frame - identical bytes at identical offsets either way, which is exactly
/// why merging them is safe. A test that reads TWO frames is asserting on the
/// writer's timing; this reads until the CONTENT is in hand, and the caller
/// splits it at `past` to check each half.
fn drainAttachData(
    client: *MockClient,
    alloc: Allocator,
    channel: u128,
    past: u64,
) !AttachData {
    var acc: std.ArrayList(u8) = .empty;
    errdefer acc.deinit(alloc);
    var at: ?u64 = null;
    var end: u64 = 0;
    while (at == null or end <= past) {
        const f = (try client.nextData()) orelse return error.NoData;
        try testing.expectEqual(channel, f.channel);
        const dp = try protocol.DataPayload.decode(f.payload);
        if (at == null) {
            at = dp.byte_offset;
            end = dp.byte_offset;
        } else {
            try testing.expectEqual(end, dp.byte_offset);
        }
        try acc.appendSlice(alloc, dp.bytes);
        end += dp.bytes.len;
    }
    return .{ .at = at.?, .bytes = acc };
}

test "OPEN→OPENED then child output streams as DATA with advancing byte_offsets" {
    const alloc = testing.allocator;
    for (all_encodings) |enc| {
        var clock: TestClock = .{};
        var fc: FakeChild = .{ .alloc = alloc };
        defer fc.deinit();
        var kids = [_]*FakeChild{&fc};
        var sp: FakeSpawner = .{ .children = &kids };
        var prng = std.Random.DefaultPrng.init(2);

        var h = try Harness.init(alloc, enc, &clock, &sp, 4096, prng.random());
        defer h.deinit();
        try h.server.start();
        try h.client.handshake();
        _ = try h.server.waitHandshake();

        const o = try doOpen(&h, .{ .rows = 24, .cols = 80 });

        // Feed two output chunks; every byte must arrive once, in order, from
        // offset 0. (Whether that is one DATA frame or two is up to the
        // writer's backlog since T1464 - see `drainLiveData`.)
        h.server.onChildOutput(o.channel, "hello");
        h.server.onChildOutput(o.channel, " world");

        var got = try drainLiveData(&h.client, alloc, o.channel, 0, "hello world".len);
        defer got.deinit(alloc);
        try testing.expectEqualSlices(u8, "hello world", got.items);
    }
}

test "client DATA reaches the child (input round-trip)" {
    const alloc = testing.allocator;
    var clock: TestClock = .{};
    var fc: FakeChild = .{ .alloc = alloc };
    defer fc.deinit();
    var kids = [_]*FakeChild{&fc};
    var sp: FakeSpawner = .{ .children = &kids };
    var prng = std.Random.DefaultPrng.init(3);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 4096, prng.random());
    defer h.deinit();
    try h.server.start();
    try h.client.handshake();
    _ = try h.server.waitHandshake();

    const o = try doOpen(&h, .{ .rows = 24, .cols = 80 });
    try h.client.sendDataInput(o.channel, 0, "ls -la\n");

    // Wait until the child observes the input (the data reader thread is async).
    const P = struct {
        fn sawInput(c: *FakeChild, a: Allocator) !bool {
            const got = try c.inputCopy(a);
            defer a.free(got);
            return std.mem.eql(u8, got, "ls -la\n");
        }
    };
    try testing.expect(waitUntil("the child to see the written input", P.sawInput, .{ &fc, alloc }));
    const got = try fc.inputCopy(alloc);
    defer alloc.free(got);
    try testing.expectEqualSlices(u8, "ls -la\n", got);
}

test "ATTACH alive returns snapshot anchor and streams forward from > S" {
    const alloc = testing.allocator;
    var clock: TestClock = .{ .ms = 100 };
    var fc: FakeChild = .{ .alloc = alloc };
    defer fc.deinit();
    var kids = [_]*FakeChild{&fc};
    var sp: FakeSpawner = .{ .children = &kids };
    var prng = std.Random.DefaultPrng.init(4);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 4096, prng.random());
    defer h.deinit();
    try h.server.start();
    try h.client.handshake();
    _ = try h.server.waitHandshake();

    const o = try doOpen(&h, .{ .rows = 24, .cols = 80 });
    // Produce some output so the snapshot offset S advances to 11.
    h.server.onChildOutput(o.channel, "hello world");
    _ = try h.client.nextData(); // drain the live DATA

    // Attach with last_byte_offset = 11 (already current) → no gap-fill, S = 11.
    var id_buf: [32]u8 = o.id;
    try h.client.sendControlJson(.attach, protocol.control_channel, protocol.Attach{
        .session_id = id_buf[0..],
        .rows = 30,
        .cols = 100,
        .last_byte_offset = 11,
    });
    const af = try h.client.waitControl(.attached);
    var ap = try protocol.parseJson(protocol.Attached, alloc, af.payload);
    defer ap.deinit();
    try testing.expectEqual(protocol.Attached.AttachStatus.alive, ap.value.status);
    try testing.expectEqual(@as(u64, 11), ap.value.snapshot_at_offset);
    try testing.expectEqual(@as(u16, 30), ap.value.rows);

    // New live output streams forward from offset 11 (> S not double-applied).
    h.server.onChildOutput(o.channel, "!");
    const d = try h.client.nextData();
    const dp = try protocol.DataPayload.decode(d.?.payload);
    try testing.expectEqual(@as(u64, 11), dp.byte_offset);
    try testing.expectEqualSlices(u8, "!", dp.bytes);
}

test "ATTACH with grid_snapshot negotiated replays a visible-screen repaint (FIX 2)" {
    const alloc = testing.allocator;
    var clock: TestClock = .{ .ms = 100 };
    var fc: FakeChild = .{ .alloc = alloc };
    defer fc.deinit();
    var kids = [_]*FakeChild{&fc};
    var sp: FakeSpawner = .{ .children = &kids };
    var prng = std.Random.DefaultPrng.init(7);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 4096, prng.random());
    defer h.deinit();
    try h.server.start();
    // The client advertises grid_snapshot (a modern app).
    try h.client.handshakeCaps(&.{
        protocol.capability.close_session,
        protocol.capability.grid_snapshot,
    });
    const neg = try h.server.waitHandshake();
    try testing.expect(neg.grid_snapshot);

    const o = try doOpen(&h, .{ .rows = 24, .cols = 80 });
    // The blank-pane shape: enter the alt screen, then paint content. On the wire
    // the `?1049h` is just early output that (in a real deep-scrollback session)
    // would be evicted from the ring.
    h.server.onChildOutput(o.channel, "\x1b[?1049h");
    h.server.onChildOutput(o.channel, "SNAPSHOT-ME");
    // Drain the live stream by BYTES: the writer may hand these over as
    // one frame or two (T1464 coalescing).
    var pre = try drainLiveData(&h.client, alloc, o.channel, 0, 8 + "SNAPSHOT-ME".len);
    pre.deinit(alloc);

    // A FRESH attach (last_byte_offset = 0), exactly like the GUI after an app
    // relaunch/upgrade.
    var id_buf: [32]u8 = o.id;
    try h.client.sendControlJson(.attach, protocol.control_channel, protocol.Attach{
        .session_id = id_buf[0..],
        .rows = 24,
        .cols = 80,
        .last_byte_offset = 0,
    });
    const af = try h.client.waitControl(.attached);
    var ap = try protocol.parseJson(protocol.Attached, alloc, af.payload);
    defer ap.deinit();
    try testing.expectEqual(protocol.Attached.AttachStatus.alive, ap.value.status);
    const s = ap.value.snapshot_at_offset;

    // On the alt screen the raw ring replay is skipped; the ONLY post-attach DATA
    // is the grid snapshot, sent at offset S. It must re-enter the alt screen and
    // repaint the content so the pane is never blank.
    const d = (try h.client.nextData()) orelse return error.NoSnapshot;
    const dp = try protocol.DataPayload.decode(d.payload);
    try testing.expectEqual(s, dp.byte_offset);
    try testing.expect(std.mem.indexOf(u8, dp.bytes, "?1049h") != null);
    try testing.expect(std.mem.indexOf(u8, dp.bytes, "SNAPSHOT-ME") != null);
}

test "T739: the ATTACH repaint is framed as DATA_REPAINT, and only for a peer that asked" {
    // Same shape as the grid_snapshot test above; what is measured here is the
    // FRAME TYPE of the injected repaint, which is what tells the client not to
    // count its bytes as stream position.
    const alloc = testing.allocator;
    for ([_]bool{ true, false }) |want_repaint_cap| {
        var clock: TestClock = .{ .ms = 100 };
        var fc: FakeChild = .{ .alloc = alloc };
        defer fc.deinit();
        var kids = [_]*FakeChild{&fc};
        var sp: FakeSpawner = .{ .children = &kids };
        var prng = std.Random.DefaultPrng.init(11);

        var h = try Harness.init(alloc, .raw, &clock, &sp, 4096, prng.random());
        defer h.deinit();
        try h.server.start();
        if (want_repaint_cap) {
            try h.client.handshakeCaps(&.{
                protocol.capability.grid_snapshot,
                protocol.capability.repaint_data,
            });
        } else {
            // A client of the pre-T739 generation: it wants the repaint but has
            // no idea what 0x15 is, and an unknown opcode would be a fatal
            // framing error for it.
            try h.client.handshakeCaps(&.{protocol.capability.grid_snapshot});
        }
        const neg = try h.server.waitHandshake();
        try testing.expect(neg.grid_snapshot);
        try testing.expectEqual(want_repaint_cap, neg.repaint_data);

        const o = try doOpen(&h, .{ .rows = 24, .cols = 80 });
        // Alt screen so the raw ring replay is skipped and the ONLY post-attach
        // DATA-lane frame is the repaint itself.
        h.server.onChildOutput(o.channel, "\x1b[?1049h");
        h.server.onChildOutput(o.channel, "SNAPSHOT-ME");
        var pre = try drainLiveData(&h.client, alloc, o.channel, 0, 8 + "SNAPSHOT-ME".len);
        pre.deinit(alloc);

        var id_buf: [32]u8 = o.id;
        try h.client.sendControlJson(.attach, protocol.control_channel, protocol.Attach{
            .session_id = id_buf[0..],
            .rows = 24,
            .cols = 80,
            .last_byte_offset = 0,
        });
        const af = try h.client.waitControl(.attached);
        var ap = try protocol.parseJson(protocol.Attached, alloc, af.payload);
        defer ap.deinit();
        const s = ap.value.snapshot_at_offset;

        const d = (try h.client.nextData()) orelse return error.NoSnapshot;
        // The payload is identical either way — same anchor, same VT. Only the
        // frame type says whether these bytes are the session's or ours.
        const dp = try protocol.DataPayload.decode(d.payload);
        try testing.expectEqual(s, dp.byte_offset);
        try testing.expect(std.mem.indexOf(u8, dp.bytes, "SNAPSHOT-ME") != null);
        try testing.expectEqual(
            if (want_repaint_cap) protocol.FrameType.data_repaint else protocol.FrameType.data,
            d.type,
        );
    }
}

test "T621: a snapshot-less ATTACH gets scrollback in the repaint and no ring replay" {
    // The two cross-machine paths ("Restore All" from an agent-held layout blob,
    // and resume-one for a session this viewer has never had open) both arrive
    // here with last_byte_offset = 0 and no history of their own. With
    // grid_scrollback negotiated the repaint carries the scrollback, so the raw
    // ring — up to 2 MB per pane, over a relay — is not sent at all.
    const alloc = testing.allocator;
    var clock: TestClock = .{ .ms = 100 };
    var fc: FakeChild = .{ .alloc = alloc };
    defer fc.deinit();
    var kids = [_]*FakeChild{&fc};
    var sp: FakeSpawner = .{ .children = &kids };
    var prng = std.Random.DefaultPrng.init(21);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 4096, prng.random());
    defer h.deinit();
    try h.server.start();
    try h.client.handshakeCaps(&.{
        protocol.capability.grid_snapshot,
        protocol.capability.grid_scrollback,
    });
    const neg = try h.server.waitHandshake();
    try testing.expect(neg.grid_snapshot);
    try testing.expect(neg.grid_scrollback);

    // A five-row pane with twenty lines through it: fifteen rows of scrollback
    // above the visible screen, on the PRIMARY screen (the alt-screen case
    // already skipped the replay before T621, so it would prove nothing here).
    const o = try doOpen(&h, .{ .rows = 5, .cols = 40 });
    var produced: usize = 0;
    var i: usize = 1;
    while (i <= 20) : (i += 1) {
        var buf: [32]u8 = undefined;
        const line = std.fmt.bufPrint(&buf, "line-{d}\r\n", .{i}) catch unreachable;
        h.server.onChildOutput(o.channel, line);
        produced += line.len;
    }
    // Drain the live stream by BYTES, not by frames (T1464 coalescing).
    var live = try drainLiveData(&h.client, alloc, o.channel, 0, produced);
    live.deinit(alloc);

    var id_buf: [32]u8 = o.id;
    try h.client.sendControlJson(.attach, protocol.control_channel, protocol.Attach{
        .session_id = id_buf[0..],
        .rows = 5,
        .cols = 40,
        .last_byte_offset = 0,
    });
    const af = try h.client.waitControl(.attached);
    var ap = try protocol.parseJson(protocol.Attached, alloc, af.payload);
    defer ap.deinit();
    const at = ap.value.snapshot_at_offset;

    // Exactly ONE post-attach frame — the repaint, at S. If the ring had been
    // replayed there would be a DATA frame anchored below S ahead of it.
    const d = (try h.client.nextData()) orelse return error.NoSnapshot;
    const dp = try protocol.DataPayload.decode(d.payload);
    try testing.expectEqual(at, dp.byte_offset);
    // ...and it carries the scrollback, in order, not just the visible five rows.
    const first = std.mem.indexOf(u8, dp.bytes, "line-1\r\n") orelse return error.NoScrollback;
    const last = std.mem.indexOf(u8, dp.bytes, "line-20") orelse return error.NoScreen;
    try testing.expect(first < last);
    // (That the repaint is the FIRST frame is the proof the ring was skipped: a
    // replay would have arrived ahead of it, anchored BELOW S. The harness's
    // reader blocks, so there is no "and nothing else" assertion to make here.)
}

/// What the T3165 test's hook saw, from inside an ATTACH's unlocked snapshot.
const T3165Probe = struct {
    other_channel: u128,
    attached_channel: u128,
    /// The store lock was free while the snapshot was in hand.
    lock_free: bool = false,
    /// Another session's output went all the way through (ring + DATA frame).
    other_fed: bool = false,
    /// The attached session's own output, fed from a thread of its own the
    /// way its pty reader would: it must wait for the attach to finish.
    feeder: ?std.Thread = null,
    feeder_done: std.atomic.Value(bool) = .init(false),
    attached_offset_after_feed_started: u64 = 0,
    store: *session.SessionStore,

    fn feed(self: *T3165Probe) void {
        self.store.onChildOutput(self.attached_channel, "a-after\r\n");
        self.feeder_done.store(true, .release);
    }

    fn hook(ctx: *anyopaque, server: *Server, s: *session.Session) void {
        const self: *T3165Probe = @ptrCast(@alignCast(ctx));
        // Timing-free: under the old code this ran inside one store lock hold,
        // so the lock could never be free here.
        if (server.store.mutex.tryLock()) {
            self.lock_free = true;
            server.store.mutex.unlock();
        } else return; // the old shape: feeding from here would deadlock
        server.onChildOutput(self.other_channel, "b-live\r\n");
        self.other_fed = true;
        // The attached session's reader must NOT append while the snapshot is
        // out: start it, give it every chance, and read the offset.
        self.feeder = std.Thread.spawn(thread_stack.config, feed, .{self}) catch null;
        for (0..50) |_| std.Thread.yield() catch {};
        server.store.mutex.lock();
        self.attached_offset_after_feed_started = s.out_offset.value;
        server.store.mutex.unlock();
    }
};

test "T3165: an ATTACH serializes its snapshot with the store lock released; only its own session waits" {
    // PA-I05 part 2. A fresh attach's scrollback-bearing snapshot is megabytes
    // of serialization, and it ran under the agent-wide store lock, so every
    // other session's output stalled behind it. Now the store lock is released
    // for the serialize: another session's output flows meanwhile, while the
    // attached session's own output waits and lands after the repaint, at S.
    const alloc = testing.allocator;
    var clock: TestClock = .{ .ms = 100 };
    var fc0: FakeChild = .{ .alloc = alloc };
    defer fc0.deinit();
    var fc1: FakeChild = .{ .alloc = alloc };
    defer fc1.deinit();
    var kids = [_]*FakeChild{ &fc0, &fc1 };
    var sp: FakeSpawner = .{ .children = &kids };
    var prng = std.Random.DefaultPrng.init(3165);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 4096, prng.random());
    defer h.deinit();
    try h.server.start();
    try h.client.handshakeCaps(&.{
        protocol.capability.grid_snapshot,
        protocol.capability.grid_scrollback,
    });
    _ = try h.server.waitHandshake();

    const a = try doOpen(&h, .{ .rows = 5, .cols = 40 });
    const b = try doOpen(&h, .{ .rows = 5, .cols = 40 });
    var produced: usize = 0;
    var i: usize = 1;
    while (i <= 20) : (i += 1) {
        var buf: [32]u8 = undefined;
        const line = std.fmt.bufPrint(&buf, "line-{d}\r\n", .{i}) catch unreachable;
        h.server.onChildOutput(a.channel, line);
        produced += line.len;
    }
    var live = try drainLiveData(&h.client, alloc, a.channel, 0, produced);
    live.deinit(alloc);

    var probe: T3165Probe = .{
        .other_channel = b.channel,
        .attached_channel = a.channel,
        .store = h.store,
    };
    h.server.attach_unlocked_hook = .{ .ctx = &probe, .f = T3165Probe.hook };

    var id_buf: [32]u8 = a.id;
    try h.client.sendControlJson(.attach, protocol.control_channel, protocol.Attach{
        .session_id = id_buf[0..],
        .rows = 5,
        .cols = 40,
        .last_byte_offset = 0,
    });
    const af = try h.client.waitControl(.attached);
    var ap = try protocol.parseJson(protocol.Attached, alloc, af.payload);
    defer ap.deinit();
    const at = ap.value.snapshot_at_offset;
    try testing.expectEqual(@as(u64, produced), at);

    // Three frames follow, in this order: B's output (sent from inside the
    // snapshot window), A's repaint at S, then A's own output, also at S.
    var saw_b = false;
    var saw_repaint = false;
    var saw_after = false;
    while (!(saw_b and saw_repaint and saw_after)) {
        // The hook ran before the repaint went out; if it found the store lock
        // held it fed nothing, and the asserts below say so.
        if (saw_repaint and !probe.lock_free) break;
        const f = (try h.client.nextData()) orelse return error.MissingFrame;
        const dp = try protocol.DataPayload.decode(f.payload);
        if (f.channel == b.channel) {
            try testing.expect(!saw_repaint); // B never waited for A's snapshot
            try testing.expectEqualStrings("b-live\r\n", dp.bytes);
            saw_b = true;
        } else {
            try testing.expectEqual(a.channel, f.channel);
            try testing.expectEqual(at, dp.byte_offset);
            if (!saw_repaint) {
                try testing.expect(std.mem.indexOf(u8, dp.bytes, "line-1\r\n") != null);
                saw_repaint = true;
            } else {
                try testing.expectEqualStrings("a-after\r\n", dp.bytes);
                saw_after = true;
            }
        }
    }
    if (probe.feeder) |t| t.join();

    try testing.expect(probe.lock_free);
    try testing.expect(probe.other_fed);
    // A's reader stood still for the whole window: its bytes were not in the
    // ring yet when the hook looked, so the snapshot really is anchored at S.
    try testing.expectEqual(at, probe.attached_offset_after_feed_started);
    try testing.expect(probe.feeder_done.load(.acquire));
}

test "T621: a DELTA re-attach keeps its gap-fill and gets no duplicate scrollback" {
    // The other half of the same switch. A client that DOES have a resume point
    // already holds this history; repainting it would duplicate it, and the ring
    // gap-fill is still the only thing that carries what it missed.
    const alloc = testing.allocator;
    var clock: TestClock = .{ .ms = 100 };
    var fc: FakeChild = .{ .alloc = alloc };
    defer fc.deinit();
    var kids = [_]*FakeChild{&fc};
    var sp: FakeSpawner = .{ .children = &kids };
    var prng = std.Random.DefaultPrng.init(22);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 4096, prng.random());
    defer h.deinit();
    try h.server.start();
    try h.client.handshakeCaps(&.{
        protocol.capability.grid_snapshot,
        protocol.capability.grid_scrollback,
    });
    _ = try h.server.waitHandshake();

    const o = try doOpen(&h, .{ .rows = 5, .cols = 40 });
    var seen: u64 = 0;
    var produced: usize = 0;
    var i: usize = 1;
    while (i <= 20) : (i += 1) {
        var buf: [32]u8 = undefined;
        const line = std.fmt.bufPrint(&buf, "line-{d}\r\n", .{i}) catch unreachable;
        h.server.onChildOutput(o.channel, line);
        produced += line.len;
        // Pretend the client disconnected after line-15: that is its resume point.
        if (i <= 15) seen += line.len;
    }
    // Drain the live stream by BYTES, not by frames (T1464 coalescing).
    var live = try drainLiveData(&h.client, alloc, o.channel, 0, produced);
    live.deinit(alloc);

    var id_buf: [32]u8 = o.id;
    try h.client.sendControlJson(.attach, protocol.control_channel, protocol.Attach{
        .session_id = id_buf[0..],
        .rows = 5,
        .cols = 40,
        .last_byte_offset = seen,
    });
    const af = try h.client.waitControl(.attached);
    var ap = try protocol.parseJson(protocol.Attached, alloc, af.payload);
    defer ap.deinit();

    // First the gap-fill, anchored at the resume point and carrying lines 16-20;
    // then the repaint of the visible screen ONLY — line-1 scrolled off long
    // before this client's resume point and must not come back.
    var post = try drainAttachData(&h.client, alloc, o.channel, ap.value.snapshot_at_offset);
    defer post.deinit(alloc);
    try testing.expectEqual(seen, post.at);
    const split = ap.value.snapshot_at_offset - post.at;
    const gap_bytes = post.bytes.items[0..split];
    const snap_bytes = post.bytes.items[split..];
    try testing.expect(std.mem.indexOf(u8, gap_bytes, "line-16") != null);
    try testing.expect(std.mem.indexOf(u8, snap_bytes, "line-1\r\n") == null);
    try testing.expect(std.mem.indexOf(u8, snap_bytes, "line-20") != null);
}

test "T621: without grid_scrollback an older peer gets today's payload byte-for-byte" {
    // Skew safety: the payload growing and the ring replay disappearing are ONE
    // change, and a peer that did not negotiate it must get neither half.
    const alloc = testing.allocator;
    var clock: TestClock = .{ .ms = 100 };
    var fc: FakeChild = .{ .alloc = alloc };
    defer fc.deinit();
    var kids = [_]*FakeChild{&fc};
    var sp: FakeSpawner = .{ .children = &kids };
    var prng = std.Random.DefaultPrng.init(23);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 4096, prng.random());
    defer h.deinit();
    try h.server.start();
    // An app of the pre-T621 generation: grid_snapshot, but no grid_scrollback.
    try h.client.handshakeCaps(&.{protocol.capability.grid_snapshot});
    const neg = try h.server.waitHandshake();
    try testing.expect(neg.grid_snapshot);
    try testing.expect(!neg.grid_scrollback);

    const o = try doOpen(&h, .{ .rows = 5, .cols = 40 });
    var produced: usize = 0;
    var i: usize = 1;
    while (i <= 20) : (i += 1) {
        var buf: [32]u8 = undefined;
        const line = std.fmt.bufPrint(&buf, "line-{d}\r\n", .{i}) catch unreachable;
        h.server.onChildOutput(o.channel, line);
        produced += line.len;
    }
    // Drain the live stream by BYTES, not by frames (T1464 coalescing).
    var live = try drainLiveData(&h.client, alloc, o.channel, 0, produced);
    live.deinit(alloc);

    var id_buf: [32]u8 = o.id;
    try h.client.sendControlJson(.attach, protocol.control_channel, protocol.Attach{
        .session_id = id_buf[0..],
        .rows = 5,
        .cols = 40,
        .last_byte_offset = 0,
    });
    const af = try h.client.waitControl(.attached);
    var ap = try protocol.parseJson(protocol.Attached, alloc, af.payload);
    defer ap.deinit();

    // The raw ring replay is still sent, from the ring base, and the repaint
    // that follows it is the visible screen only.
    var post = try drainAttachData(&h.client, alloc, o.channel, ap.value.snapshot_at_offset);
    defer post.deinit(alloc);
    const split = ap.value.snapshot_at_offset - post.at;
    const replay_bytes = post.bytes.items[0..split];
    const snap_bytes = post.bytes.items[split..];
    try testing.expect(std.mem.indexOf(u8, replay_bytes, "line-1\r\n") != null);
    try testing.expect(std.mem.indexOf(u8, snap_bytes, "line-1\r\n") == null);
    try testing.expect(std.mem.indexOf(u8, snap_bytes, "line-20") != null);
}

test "ATTACH without grid_snapshot falls back to raw ring replay (skew safety, FIX 2)" {
    const alloc = testing.allocator;
    var clock: TestClock = .{ .ms = 100 };
    var fc: FakeChild = .{ .alloc = alloc };
    defer fc.deinit();
    var kids = [_]*FakeChild{&fc};
    var sp: FakeSpawner = .{ .children = &kids };
    var prng = std.Random.DefaultPrng.init(8);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 4096, prng.random());
    defer h.deinit();
    try h.server.start();
    // An OLDER client: advertises NOTHING (no grid_snapshot).
    try h.client.handshakeCaps(&.{});
    const neg = try h.server.waitHandshake();
    try testing.expect(!neg.grid_snapshot);

    const o = try doOpen(&h, .{ .rows = 24, .cols = 80 });
    h.server.onChildOutput(o.channel, "\x1b[?1049h");
    h.server.onChildOutput(o.channel, "PLAINBYTES");
    var pre = try drainLiveData(&h.client, alloc, o.channel, 0, 8 + "PLAINBYTES".len);
    pre.deinit(alloc);

    var id_buf: [32]u8 = o.id;
    try h.client.sendControlJson(.attach, protocol.control_channel, protocol.Attach{
        .session_id = id_buf[0..],
        .rows = 24,
        .cols = 80,
        .last_byte_offset = 0,
    });
    _ = try h.client.waitControl(.attached);

    // No snapshot: the ONLY post-attach DATA is today's raw ring replay from the
    // base (offset 0), byte-identical to what the child produced — no formatter
    // repaint sequence.
    const d = (try h.client.nextData()) orelse return error.NoReplay;
    const dp = try protocol.DataPayload.decode(d.payload);
    try testing.expectEqual(@as(u64, 0), dp.byte_offset);
    try testing.expectEqualSlices(u8, "\x1b[?1049hPLAINBYTES", dp.bytes);
}
