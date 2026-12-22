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
const MockClient = server.MockClient;
const ReConn = server.ReConn;
const Server = server.Server;
const TestClock = server.TestClock;
const doOpen = server.doOpen;
const start = server.start;
const testing = server.testing;
const waitUntil = server.waitUntil;

test "SESSIONS_SUB pushes the roster immediately and again when it changes" {
    const alloc = testing.allocator;
    var clock: TestClock = .{};
    var sp: FakeSpawner = .{ .children = &.{} };
    var prng = std.Random.DefaultPrng.init(33);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 4096, prng.random());
    defer h.deinit();
    try h.server.start();
    const caps = [_][]const u8{protocol.capability.sessions_push};
    try h.client.handshakeCaps(&caps);
    const neg = try h.server.waitHandshake();
    try testing.expect(neg.sessions_push);

    // Subscribing sends one straight away, so a subscriber starts from truth
    // instead of waiting for something to change.
    try h.client.sendControlJson(.sessions_sub, protocol.control_channel, struct {}{});
    const first = try h.client.waitControl(.sessions);
    var p1 = try protocol.parseJson(protocol.Sessions, alloc, first.payload);
    defer p1.deinit();

    // A push must arrive on the CONTROL channel: that is how the client tells a
    // push from a LIST_SESSIONS reply, which is echoed on the request channel.
    try testing.expectEqual(protocol.control_channel, first.channel);

    // Unsubscribe stops it. No pump to join -- the roster pump idles on its
    // condition variable until something marks it dirty.
    try h.client.sendControlJson(.sessions_unsub, protocol.control_channel, struct {}{});
    const P = struct {
        fn unsubscribed(s: *Server) bool {
            return !s.sessions_push;
        }
    };
    try testing.expect(waitUntil("the connection to unsubscribe", P.unsubscribed, .{h.server}));
}

/// What a pushed roster says about one session, or null when it is absent.
const RosterRow = struct { alive: bool, attached: bool };

/// Read control frames until a roster PUSH (a `sessions` frame on the control
/// channel) arrives, and report `id`'s row in it. Blocks like `waitControl`, so
/// a push that never comes is a stalled test — which the floor wrapper names.
fn nextPushedRow(c: *MockClient, alloc: Allocator, id: []const u8) !?RosterRow {
    while (true) {
        const f = try c.waitControl(.sessions);
        if (f.channel != protocol.control_channel) continue; // a LIST reply
        var p = try protocol.parseJson(protocol.Sessions, alloc, f.payload);
        defer p.deinit();
        for (p.value.sessions) |s| {
            if (std.mem.eql(u8, s.id, id)) return .{ .alive = s.alive, .attached = s.attached };
        }
        return null;
    }
}

/// Subscribe `c` (already handshaken with `sessions_push`) and drain the
/// immediate roster the subscribe sends.
fn subscribeRoster(c: *MockClient) !void {
    try c.sendControlJson(.sessions_sub, protocol.control_channel, struct {}{});
    const first = try c.waitControl(.sessions);
    try testing.expectEqual(protocol.control_channel, first.channel);
}

test "T1749: a session opened on one connection is pushed to a roster subscriber on ANOTHER" {
    // The chooser's pooled connection (B) subscribes; `+new-remote-window`
    // opens a session over a different connection (A). Before T1749 the dirty
    // flag lived on A alone, so B never heard about it until a refetch.
    const alloc = testing.allocator;
    var clock: TestClock = .{};
    var fc: FakeChild = .{ .alloc = alloc };
    defer fc.deinit();
    var kids = [_]*FakeChild{&fc};
    var sp: FakeSpawner = .{ .children = &kids };
    var prng = std.Random.DefaultPrng.init(1749);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 4096, prng.random());
    defer h.deinit();
    try h.server.start();
    try h.client.handshake();
    _ = try h.server.waitHandshake();

    var b = try ReConn.init(&h, .raw);
    defer b.deinit();
    try b.server.start();
    const caps = [_][]const u8{protocol.capability.sessions_push};
    try b.client.handshakeCaps(&caps);
    try testing.expect((try b.server.waitHandshake()).sessions_push);
    try subscribeRoster(&b.client);

    const o = try doOpen(&h, .{ .rows = 24, .cols = 80 });
    // Skip any push that predates the open landing; the one that names the
    // session is the proof. It must say alive + attached (A holds it).
    while (true) {
        if (try nextPushedRow(&b.client, alloc, &o.id)) |row| {
            try testing.expect(row.alive);
            try testing.expect(row.attached);
            break;
        }
    }
}

test "T1749: another connection dropping, and its orphan exiting, both reach a roster subscriber" {
    const alloc = testing.allocator;
    var clock: TestClock = .{};
    var fc: FakeChild = .{ .alloc = alloc };
    defer fc.deinit();
    var kids = [_]*FakeChild{&fc};
    var sp: FakeSpawner = .{ .children = &kids };
    var prng = std.Random.DefaultPrng.init(17492);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 4096, prng.random());
    defer h.deinit();
    try h.server.start();
    try h.client.handshake();
    _ = try h.server.waitHandshake();
    const o = try doOpen(&h, .{ .rows = 24, .cols = 80 });

    var b = try ReConn.init(&h, .raw);
    defer b.deinit();
    try b.server.start();
    const caps = [_][]const u8{protocol.capability.sessions_push};
    try b.client.handshakeCaps(&caps);
    _ = try b.server.waitHandshake();
    try subscribeRoster(&b.client);

    // A drops (window closed on another machine): the session survives,
    // detached, and B must be TOLD it is no longer attached.
    h.server.shutdown();
    while (true) {
        const row = (try nextPushedRow(&b.client, alloc, &o.id)) orelse return error.SessionVanished;
        if (!row.attached) {
            try testing.expect(row.alive);
            break;
        }
    }

    // Its shell then exits with nobody bound. No connection made that change —
    // the store did — and before T1749 it reached no subscriber at all.
    fc.setExit(0);
    h.store.onChildOutput(o.channel, "");
    while (true) {
        const row = (try nextPushedRow(&b.client, alloc, &o.id)) orelse break;
        if (!row.alive) break;
    }
}

test "T1749: an unsubscribed or shut-down connection leaves the store's listener list" {
    const alloc = testing.allocator;
    var clock: TestClock = .{};
    var sp: FakeSpawner = .{ .children = &.{} };
    var prng = std.Random.DefaultPrng.init(17493);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 4096, prng.random());
    defer h.deinit();
    try h.server.start();
    const caps = [_][]const u8{protocol.capability.sessions_push};
    try h.client.handshakeCaps(&caps);
    _ = try h.server.waitHandshake();
    try subscribeRoster(&h.client);
    try testing.expect(h.server.roster_listener.linked);

    try h.client.sendControlJson(.sessions_unsub, protocol.control_channel, struct {}{});
    const P = struct {
        fn unlinked(s: *Server) bool {
            s.store.roster_listeners_mutex.lock();
            defer s.store.roster_listeners_mutex.unlock();
            return !s.roster_listener.linked and s.store.roster_listeners == null;
        }
    };
    try testing.expect(waitUntil("the listener to unlink on unsub", P.unlinked, .{h.server}));

    // Re-subscribe, then shut down without unsubscribing: shutdown must unlink
    // (destroy asserts it), or the store would notify freed memory.
    try subscribeRoster(&h.client);
    try testing.expect(h.server.roster_listener.linked);
    h.server.shutdown();
    try testing.expect(P.unlinked(h.server));
}

test "sessions_push: an OLDER client that never advertises it leaves the stream off" {
    // New agent, old app: the negotiated flag must stay false so the agent never
    // pushes an opcode the client would treat as a fatal framing error, and the
    // client keeps its LIST_SESSIONS poll.
    const alloc = testing.allocator;
    var clock: TestClock = .{};
    var sp: FakeSpawner = .{ .children = &.{} };
    var prng = std.Random.DefaultPrng.init(34);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 4096, prng.random());
    defer h.deinit();
    try h.server.start();
    const old_caps = [_][]const u8{protocol.capability.close_session};
    try h.client.handshakeCaps(&old_caps);
    const neg = try h.server.waitHandshake();
    try testing.expect(!neg.sessions_push);
    try testing.expect(neg.close_session);
}

test "session_cpu: an OLDER client that never advertises it leaves the stream off" {
    // The compatibility direction that matters: a new agent talking to an app
    // that predates `session_cpu`. The negotiated flag must stay false so the
    // client never receives an opcode it would treat as a fatal framing error,
    // and the connection keeps working for everything else.
    const alloc = testing.allocator;
    var clock: TestClock = .{};
    var sp: FakeSpawner = .{ .children = &.{} };
    var prng = std.Random.DefaultPrng.init(32);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 4096, prng.random());
    defer h.deinit();
    try h.server.start();
    const old_caps = [_][]const u8{protocol.capability.close_session};
    try h.client.handshakeCaps(&old_caps);
    const neg = try h.server.waitHandshake();
    try testing.expect(!neg.session_cpu);
    // Unrelated capabilities still negotiate normally.
    try testing.expect(neg.close_session);
}

test "session_cpu: stopping the pump twice does not double-join (agent panic)" {
    // The crash this guards: `stopSessionCpuPump` used to read
    // `session_cpu_thread` OUTSIDE its mutex, so two stoppers could both see the
    // same non-null handle and both `join` it. The second join returns EINVAL,
    // which std maps to `unreachable` — a PANIC in the daemon that is supposed to
    // outlive the app.
    //
    // It is not a theoretical interleaving: a client unsubscribes (control-reader
    // thread) and then drops the connection (serve thread → `shutdown`), which is
    // exactly what the chooser does every time the user moves off a machine.
    // Sharing one warm connection between the roster and the CPU meter made that
    // pair land back-to-back on every selection change.
    const alloc = testing.allocator;
    var clock: TestClock = .{};
    var sp: FakeSpawner = .{ .children = &.{} };
    var prng = std.Random.DefaultPrng.init(77);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 4096, prng.random());
    defer h.deinit();
    try h.server.start();
    const caps = [_][]const u8{protocol.capability.session_cpu};
    try h.client.handshakeCaps(&caps);
    const neg = try h.server.waitHandshake();
    try testing.expect(neg.session_cpu);

    // Two stoppers AT THE SAME TIME, repeatedly. Sequential calls would not
    // reproduce it — the first stop nulls the handle, so the second is already a
    // no-op. The bug lives strictly in the window between reading the handle and
    // nulling it, so the test has to put two threads in that window.
    const Racer = struct {
        fn stop(srv: *Server, gate: *std.Thread.ResetEvent) void {
            gate.wait();
            srv.stopSessionCpuPump();
        }
    };

    var round: usize = 0;
    while (round < 20) : (round += 1) {
        try h.client.sendControlJson(
            .session_cpu_sub,
            protocol.control_channel,
            protocol.SessionCpuSub{ .interval_ms = 500 },
        );
        // Wait for a frame, so a pump thread definitely exists to be joined.
        _ = try h.client.waitControl(.session_cpu);

        var gate: std.Thread.ResetEvent = .{};
        const a = try std.Thread.spawn(.{}, Racer.stop, .{ h.server, &gate });
        // If the second spawn fails, `a` is parked on the gate: open it, then
        // join, so the failure is reported instead of leaking a thread that
        // still holds `h.server` (T1505).
        var a_joined = false;
        errdefer if (!a_joined) {
            gate.set();
            a.join();
        };
        const b = try std.Thread.spawn(.{}, Racer.stop, .{ h.server, &gate });
        gate.set();
        a.join();
        a_joined = true;
        b.join();

        // Whichever stopper won, the pump is gone and a re-subscribe on the next
        // round must still get a live one — the generation bookkeeping must not
        // leave the stream permanently retired.
        try testing.expect(h.server.session_cpu_thread == null);
    }
}

test "PROC_LIST→PROC_SNAPSHOT: agent enumerates real processes on the request channel" {
    const alloc = testing.allocator;
    var clock: TestClock = .{};
    var sp: FakeSpawner = .{ .children = &.{} };
    var prng = std.Random.DefaultPrng.init(40);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 4096, prng.random());
    defer h.deinit();
    try h.server.start();
    try h.client.handshake();
    _ = try h.server.waitHandshake();

    // Request the process table on a fresh request channel; the agent must echo
    // PROC_SNAPSHOT on it (same-channel correlation, like GET_CWD).
    const req_ch: u128 = 0xC0FFEE_F00D;
    try h.client.sendControlJson(.proc_list, req_ch, protocol.ProcList{ .limit = 50 });
    const reply = try h.client.waitControl(.proc_snapshot);
    try testing.expectEqual(req_ch, reply.channel);

    var parsed = try protocol.parseJson(protocol.ProcSnapshot, alloc, reply.payload);
    defer parsed.deinit();
    try testing.expect(parsed.value.ok);
    // A real host always has running processes; the agent's own process is one.
    try testing.expect(parsed.value.procs.len > 0);
    // Each row must decode with a non-empty name and a non-negative cpu_pct.
    var saw_named = false;
    for (parsed.value.procs) |p| {
        try testing.expect(p.cpu_pct >= 0);
        if (p.name.len > 0) saw_named = true;
    }
    try testing.expect(saw_named);
    // ncpu is read directly each host sample → > 0 on a real machine.
    try testing.expect(parsed.value.host.ncpu >= 1);
}

test "T2219 VIEWER_OPEN/FETCH/CLOSE: a granted file reads in pieces on the request channel; out-of-root is refused" {
    const alloc = testing.allocator;
    var clock: TestClock = .{};
    var sp: FakeSpawner = .{ .children = &.{} };
    var prng = std.Random.DefaultPrng.init(2219);

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.makePath("site");
    {
        var f = try tmp.dir.createFile("site/README.md", .{});
        defer f.close();
        try f.writeAll("hello, remote");
    }
    const base = try tmp.dir.realpathAlloc(alloc, ".");
    defer alloc.free(base);
    const readme = try std.fs.path.join(alloc, &.{ base, "site", "README.md" });
    defer alloc.free(readme);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 4096, prng.random());
    defer h.deinit();
    try h.server.start();
    try h.client.handshakeCaps(&.{protocol.capability.viewer_fetch});
    try testing.expect((try h.server.waitHandshake()).viewer_fetch);

    const ch: u128 = 0x2219_0001;
    try h.client.sendControlJson(.viewer_open, ch, protocol.ViewerOpen{ .path = readme });
    const opened_f = try h.client.waitControl(.viewer_opened);
    try testing.expectEqual(ch, opened_f.channel);
    var opened = try protocol.parseJson(protocol.ViewerOpened, alloc, opened_f.payload);
    defer opened.deinit();
    try testing.expect(opened.value.ok);
    try testing.expectEqualStrings("README.md", opened.value.name.?);
    try testing.expectEqual(@as(?u64, 13), opened.value.size);
    const grant = opened.value.grant.?;

    // Two pieces: 5 bytes, then the rest with eof.
    try h.client.sendControlJson(.viewer_fetch, ch, protocol.ViewerFetch{ .grant = grant, .path = "README.md", .max_len = 5 });
    {
        const f = try h.client.waitControl(.viewer_data);
        var d = try protocol.parseJson(protocol.ViewerData, alloc, f.payload);
        defer d.deinit();
        try testing.expect(d.value.ok and !d.value.eof);
        var raw: [16]u8 = undefined;
        const n = try std.base64.standard.Decoder.calcSizeForSlice(d.value.data);
        try std.base64.standard.Decoder.decode(raw[0..n], d.value.data);
        try testing.expectEqualStrings("hello", raw[0..n]);
    }
    try h.client.sendControlJson(.viewer_fetch, ch, protocol.ViewerFetch{ .grant = grant, .path = "README.md", .offset = 5 });
    {
        const f = try h.client.waitControl(.viewer_data);
        var d = try protocol.parseJson(protocol.ViewerData, alloc, f.payload);
        defer d.deinit();
        try testing.expect(d.value.ok and d.value.eof);
        var raw: [16]u8 = undefined;
        const n = try std.base64.standard.Decoder.calcSizeForSlice(d.value.data);
        try std.base64.standard.Decoder.decode(raw[0..n], d.value.data);
        try testing.expectEqualStrings(", remote", raw[0..n]);
    }

    // Outside the root: refused, and the reason says so.
    try h.client.sendControlJson(.viewer_fetch, ch, protocol.ViewerFetch{ .grant = grant, .path = "../site/../../x" });
    {
        const f = try h.client.waitControl(.viewer_data);
        var d = try protocol.parseJson(protocol.ViewerData, alloc, f.payload);
        defer d.deinit();
        try testing.expect(!d.value.ok);
        try testing.expectEqualStrings(protocol.ViewerError.outside_root, d.value.@"error".?);
    }

    // Closed: the grant reads nothing.
    try h.client.sendControlJson(.viewer_close, protocol.control_channel, protocol.ViewerClose{ .grant = grant });
    try h.client.sendControlJson(.viewer_fetch, ch, protocol.ViewerFetch{ .grant = grant, .path = "README.md" });
    {
        const f = try h.client.waitControl(.viewer_data);
        var d = try protocol.parseJson(protocol.ViewerData, alloc, f.payload);
        defer d.deinit();
        try testing.expectEqualStrings(protocol.ViewerError.no_grant, d.value.@"error".?);
    }
}

test "T2219 VIEWER_OPEN from a peer that did not negotiate viewer_fetch is never answered" {
    const alloc = testing.allocator;
    var clock: TestClock = .{};
    var sp: FakeSpawner = .{ .children = &.{} };
    var prng = std.Random.DefaultPrng.init(22190);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 4096, prng.random());
    defer h.deinit();
    try h.server.start();
    try h.client.handshake();
    try testing.expect(!(try h.server.waitHandshake()).viewer_fetch);

    // An older peer must never see the new opcode (a fatal framing error to
    // it). The PROC_LIST behind it is answered, so the control reader has
    // passed the OPEN by the time its answer arrives.
    try h.client.sendControlJson(.viewer_open, 0x2219_0002, protocol.ViewerOpen{ .path = "/x" });
    try h.client.sendControlJson(.proc_list, 0x2219_0003, protocol.ProcList{ .limit = 1 });
    while (true) {
        const f = (try h.client.nextControl()) orelse return error.Eof;
        try testing.expect(f.type != .viewer_opened);
        if (f.type == .proc_snapshot) break;
    }
}

/// A one-shot loopback HTTP server for the T2221 tests: accepts one
/// connection, keeps the request head it was sent, answers `response`.
const T2221Http = struct {
    server: std.net.Server,
    response: []const u8,
    head: [8192]u8 = undefined,
    head_len: usize = 0,
    thread: ?std.Thread = null,

    fn start(self: *T2221Http) !void {
        // thread-stack-audit: T2221Http is a test double (T3075)
        self.thread = try std.Thread.spawn(.{}, run, .{self});
    }

    fn url(self: *T2221Http, buf: []u8, path: []const u8) ![]const u8 {
        return std.fmt.bufPrint(buf, "http://127.0.0.1:{d}{s}", .{ self.server.listen_address.getPort(), path });
    }

    fn run(self: *T2221Http) void {
        const conn = self.server.accept() catch return;
        defer conn.stream.close();
        // The interfaces, not `Stream.read`/`writeAll`: on Windows those are
        // ReadFile/WriteFile, which zig 0.15's overlapped sockets refuse.
        var rbuf: [1024]u8 = undefined;
        var sr = conn.stream.reader(&rbuf);
        const r = sr.interface();
        while (self.head_len < self.head.len) {
            const got = r.peekGreedy(1) catch break;
            const n = @min(got.len, self.head.len - self.head_len);
            @memcpy(self.head[self.head_len..][0..n], got[0..n]);
            r.toss(n);
            self.head_len += n;
            if (std.mem.indexOf(u8, self.head[0..self.head_len], "\r\n\r\n") != null) break;
        }
        var wbuf: [4096]u8 = undefined;
        var sw = conn.stream.writer(&wbuf);
        sw.interface.writeAll(self.response) catch return;
        sw.interface.flush() catch {};
    }

    fn finish(self: *T2221Http) []const u8 {
        if (self.thread) |t| t.join();
        self.thread = null;
        self.server.deinit();
        return self.head[0..self.head_len];
    }
};

fn t2221Decode(alloc: Allocator, b64: []const u8) ![]u8 {
    const dec = std.base64.standard.Decoder;
    const out = try alloc.alloc(u8, try dec.calcSizeForSlice(b64));
    try dec.decode(out, b64);
    return out;
}

test "T2221 WEB_REQUEST is made from the agent's machine; hop headers are its own; a big body is pulled and released" {
    const alloc = testing.allocator;
    var clock: TestClock = .{};
    var sp: FakeSpawner = .{ .children = &.{} };
    var prng = std.Random.DefaultPrng.init(2221);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 4096, prng.random());
    defer h.deinit();
    try h.server.start();
    try h.client.handshakeCaps(&.{protocol.capability.web_tunnel});
    try testing.expect((try h.server.waitHandshake()).web_tunnel);

    const loopback = try std.net.Address.parseIp("127.0.0.1", 0);
    var buf: [128]u8 = undefined;

    // 1. A small page: status, headers minus the hop ones, the whole body.
    {
        var srv: T2221Http = .{
            .server = try loopback.listen(.{ .reuse_address = true }),
            .response = "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: 5\r\nConnection: close\r\nX-Dev: 1\r\n\r\nhello",
        };
        try srv.start();
        const hs = [_]protocol.WebHeader{
            .{ .name = "Host", .value = "evil.example" },
            .{ .name = "Accept-Encoding", .value = "br" },
            .{ .name = "Cookie", .value = "s=1" },
        };
        const ch: u128 = 0x2221_0001;
        try h.client.sendControlJson(.web_request, ch, protocol.WebRequest{ .method = "GET", .url = try srv.url(&buf, "/index.html"), .headers = &hs });
        const f = try h.client.waitControl(.web_response);
        try testing.expectEqual(ch, f.channel);
        var r = try protocol.parseJson(protocol.WebResponse, alloc, f.payload);
        defer r.deinit();
        try testing.expect(r.value.ok);
        try testing.expectEqual(@as(u16, 200), r.value.status);
        try testing.expect(r.value.eof and r.value.body == null);
        try testing.expectEqual(@as(u64, 5), r.value.size);
        const body = try t2221Decode(alloc, r.value.data);
        defer alloc.free(body);
        try testing.expectEqualStrings("hello", body);
        var saw_type = false;
        for (r.value.headers) |hd| {
            try testing.expect(!std.ascii.eqlIgnoreCase(hd.name, "content-length"));
            try testing.expect(!std.ascii.eqlIgnoreCase(hd.name, "connection"));
            if (std.ascii.eqlIgnoreCase(hd.name, "content-type")) saw_type = true;
        }
        try testing.expect(saw_type);

        const head = srv.finish();
        try testing.expect(std.mem.startsWith(u8, head, "GET /index.html HTTP/1.1\r\n"));
        try testing.expect(std.mem.indexOf(u8, head, "evil.example") == null);
        try testing.expect(std.mem.indexOf(u8, head, "host: 127.0.0.1") != null or std.mem.indexOf(u8, head, "Host: 127.0.0.1") != null);
        try testing.expect(std.mem.indexOf(u8, head, "identity") != null);
        try testing.expect(std.mem.indexOf(u8, head, "\r\nbr") == null);
        try testing.expect(std.mem.indexOf(u8, head, "Cookie: s=1\r\n") != null);
    }

    // 2. A body bigger than one piece: held, pulled with WEB_READ, released.
    {
        const big_len = protocol.max_viewer_chunk_bytes + 10;
        const resp = try alloc.alloc(u8, 128 + big_len);
        defer alloc.free(resp);
        const head_part = try std.fmt.bufPrint(resp, "HTTP/1.1 200 OK\r\nContent-Length: {d}\r\n\r\n", .{big_len});
        @memset(resp[head_part.len..][0..big_len], 'z');
        var srv: T2221Http = .{
            .server = try loopback.listen(.{ .reuse_address = true }),
            .response = resp[0 .. head_part.len + big_len],
        };
        try srv.start();
        const ch: u128 = 0x2221_0002;
        try h.client.sendControlJson(.web_request, ch, protocol.WebRequest{ .method = "GET", .url = try srv.url(&buf, "/big.bin") });
        const f = try h.client.waitControl(.web_response);
        var r = try protocol.parseJson(protocol.WebResponse, alloc, f.payload);
        defer r.deinit();
        try testing.expect(r.value.ok and !r.value.eof);
        try testing.expectEqual(@as(u64, big_len), r.value.size);
        const id = r.value.body.?;
        _ = srv.finish();

        try h.client.sendControlJson(.web_read, ch, protocol.WebRead{ .body = id, .offset = protocol.max_viewer_chunk_bytes });
        {
            const df = try h.client.waitControl(.web_data);
            var d = try protocol.parseJson(protocol.WebData, alloc, df.payload);
            defer d.deinit();
            try testing.expect(d.value.ok and d.value.eof);
            const rest = try t2221Decode(alloc, d.value.data);
            defer alloc.free(rest);
            try testing.expectEqualStrings("zzzzzzzzzz", rest);
        }
        try h.client.sendControlJson(.web_close, protocol.control_channel, protocol.WebClose{ .body = id });
        try h.client.sendControlJson(.web_read, ch, protocol.WebRead{ .body = id, .offset = 0 });
        {
            const df = try h.client.waitControl(.web_data);
            var d = try protocol.parseJson(protocol.WebData, alloc, df.payload);
            defer d.deinit();
            try testing.expectEqualStrings(protocol.WebError.no_body, d.value.@"error".?);
        }
    }

    // 3. A redirect is answered as itself, never followed.
    {
        var srv: T2221Http = .{
            .server = try loopback.listen(.{ .reuse_address = true }),
            .response = "HTTP/1.1 302 Found\r\nLocation: /next\r\nContent-Length: 0\r\n\r\n",
        };
        try srv.start();
        try h.client.sendControlJson(.web_request, 0x2221_0003, protocol.WebRequest{ .method = "GET", .url = try srv.url(&buf, "/old") });
        const f = try h.client.waitControl(.web_response);
        var r = try protocol.parseJson(protocol.WebResponse, alloc, f.payload);
        defer r.deinit();
        try testing.expect(r.value.ok);
        try testing.expectEqual(@as(u16, 302), r.value.status);
        var loc: ?[]const u8 = null;
        for (r.value.headers) |hd| if (std.ascii.eqlIgnoreCase(hd.name, "location")) {
            loc = hd.value;
        };
        try testing.expectEqualStrings("/next", loc.?);
        _ = srv.finish();
    }

    // 4. Refused before any socket opens: a file: URL and CONNECT.
    try h.client.sendControlJson(.web_request, 0x2221_0004, protocol.WebRequest{ .method = "GET", .url = "file:///etc/passwd" });
    {
        const f = try h.client.waitControl(.web_response);
        var r = try protocol.parseJson(protocol.WebResponse, alloc, f.payload);
        defer r.deinit();
        try testing.expect(!r.value.ok);
        try testing.expectEqualStrings(protocol.WebError.bad_url, r.value.@"error".?);
    }
    try h.client.sendControlJson(.web_request, 0x2221_0005, protocol.WebRequest{ .method = "CONNECT", .url = "http://127.0.0.1:1/" });
    {
        const f = try h.client.waitControl(.web_response);
        var r = try protocol.parseJson(protocol.WebResponse, alloc, f.payload);
        defer r.deinit();
        try testing.expectEqualStrings(protocol.WebError.bad_method, r.value.@"error".?);
    }

    // 5. Nothing listening: the reason says so.
    {
        var gone = try loopback.listen(.{ .reuse_address = true });
        const port = gone.listen_address.getPort();
        gone.deinit();
        const u = try std.fmt.bufPrint(&buf, "http://127.0.0.1:{d}/", .{port});
        try h.client.sendControlJson(.web_request, 0x2221_0006, protocol.WebRequest{ .method = "GET", .url = u });
        const f = try h.client.waitControl(.web_response);
        var r = try protocol.parseJson(protocol.WebResponse, alloc, f.payload);
        defer r.deinit();
        try testing.expect(!r.value.ok);
        try testing.expectEqualStrings(protocol.WebError.connection_refused, r.value.@"error".?);
    }
}

test "T2221 WEB_REQUEST from a peer that did not negotiate web_tunnel is never answered" {
    const alloc = testing.allocator;
    var clock: TestClock = .{};
    var sp: FakeSpawner = .{ .children = &.{} };
    var prng = std.Random.DefaultPrng.init(22210);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 4096, prng.random());
    defer h.deinit();
    try h.server.start();
    try h.client.handshake();
    try testing.expect(!(try h.server.waitHandshake()).web_tunnel);

    try h.client.sendControlJson(.web_request, 0x2221_0010, protocol.WebRequest{ .method = "GET", .url = "file:///x" });
    try h.client.sendControlJson(.proc_list, 0x2221_0011, protocol.ProcList{ .limit = 1 });
    while (true) {
        const f = (try h.client.nextControl()) orelse return error.Eof;
        try testing.expect(f.type != .web_response);
        if (f.type == .proc_snapshot) break;
    }
}

test "PROC_SPAWN→PROC_SPAWN_RESULT then PROC_KILL→PROC_KILL_RESULT round-trip" {
    if (builtin.os.tag != .macos and builtin.os.tag != .linux) return error.SkipZigTest;
    const alloc = testing.allocator;
    var clock: TestClock = .{};
    var sp: FakeSpawner = .{ .children = &.{} };
    var prng = std.Random.DefaultPrng.init(41);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 4096, prng.random());
    defer h.deinit();
    try h.server.start();
    try h.client.handshake();
    _ = try h.server.waitHandshake();

    // Spawn a harmless short sleeper on the request channel; the agent must echo
    // PROC_SPAWN_RESULT{ok=true, pid>0} on it (same-channel correlation).
    const req_ch: u128 = 0x5A11AD;
    try h.client.sendControlJson(.proc_spawn, req_ch, protocol.ProcSpawn{
        .cmd = "sleep 0.2",
    });
    const sreply = try h.client.waitControl(.proc_spawn_result);
    try testing.expectEqual(req_ch, sreply.channel);
    var sparsed = try protocol.parseJson(protocol.ProcSpawnResult, alloc, sreply.payload);
    defer sparsed.deinit();
    try testing.expect(sparsed.value.ok);
    try testing.expect(sparsed.value.pid != null);
    const pid = sparsed.value.pid.?;
    try testing.expect(pid > 0);

    // Kill that pid (default TERM). The agent replies PROC_KILL_RESULT; ok should be
    // true (the sleeper is alive), but accept either since it may have already
    // exited and been reaped — the contract is "no crash, a structured result".
    const kill_ch: u128 = 0x11A11;
    try h.client.sendControlJson(.proc_kill, kill_ch, protocol.ProcKill{ .pid = pid });
    const kreply = try h.client.waitControl(.proc_kill_result);
    try testing.expectEqual(kill_ch, kreply.channel);
    var kparsed = try protocol.parseJson(protocol.ProcKillResult, alloc, kreply.payload);
    defer kparsed.deinit();
    try testing.expectEqual(pid, kparsed.value.pid);
    try testing.expect(kparsed.value.ok or kparsed.value.@"error" != null);
}

test "PROC_KILL a bogus pid → ok=false (graceful)" {
    if (builtin.os.tag != .macos and builtin.os.tag != .linux) return error.SkipZigTest;
    const alloc = testing.allocator;
    var clock: TestClock = .{};
    var sp: FakeSpawner = .{ .children = &.{} };
    var prng = std.Random.DefaultPrng.init(42);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 4096, prng.random());
    defer h.deinit();
    try h.server.start();
    try h.client.handshake();
    _ = try h.server.waitHandshake();

    const req_ch: u128 = 0xB0_6051;
    try h.client.sendControlJson(.proc_kill, req_ch, protocol.ProcKill{ .pid = 2147483600 });
    const reply = try h.client.waitControl(.proc_kill_result);
    try testing.expectEqual(req_ch, reply.channel);
    var parsed = try protocol.parseJson(protocol.ProcKillResult, alloc, reply.payload);
    defer parsed.deinit();
    try testing.expect(!parsed.value.ok);
    try testing.expect(parsed.value.@"error" != null);
}
