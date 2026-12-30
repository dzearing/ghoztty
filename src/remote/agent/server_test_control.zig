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
const Loopback = server.Loopback;
const OutFrame = server.OutFrame;
const Server = server.Server;
const TestClock = server.TestClock;
const all_encodings = server.all_encodings;
const coalesceRun = server.coalesceRun;
const doOpen = server.doOpen;
const testing = server.testing;
const waitUntil = server.waitUntil;

// --- coalesceRun (T1464) -----------------------------------------------------
//
// The merge rules the writer relies on, pinned without a live connection: the
// writer thread's own batching is a timing effect, so these are the only place
// the CONTRACT is deterministic.

/// Build an owned DATA `OutFrame` (payload = `byte_offset` + `bytes`) for the
/// coalescing tests. Freed by `freeFrames`.
fn dataFrame(alloc: Allocator, channel: u128, offset: u64, bytes: []const u8) !OutFrame {
    const payload = try alloc.alloc(u8, protocol.DataPayload.encodedLen(bytes.len));
    const dp: protocol.DataPayload = .{ .byte_offset = offset, .bytes = bytes };
    _ = dp.encodeInto(payload);
    return .{ .stream = .data, .ftype = .data, .channel = channel, .payload = payload };
}

fn freeFrames(alloc: Allocator, frames: []const OutFrame) void {
    for (frames) |f| alloc.free(f.payload);
}

test "coalesceRun: contiguous DATA on one channel merges into a single payload" {
    const alloc = testing.allocator;
    var merged: std.ArrayList(u8) = .empty;
    defer merged.deinit(alloc);

    var frames = [_]OutFrame{
        try dataFrame(alloc, 7, 0, "hello "),
        try dataFrame(alloc, 7, 6, "world"),
        try dataFrame(alloc, 7, 11, "!"),
    };
    defer freeFrames(alloc, &frames);

    const run = coalesceRun(alloc, &merged, &frames);
    try testing.expectEqual(@as(usize, 3), run.count);
    const dp = try protocol.DataPayload.decode(run.payload);
    try testing.expectEqual(@as(u64, 0), dp.byte_offset);
    try testing.expectEqualSlices(u8, "hello world!", dp.bytes);
}

test "coalesceRun: a lone frame is returned untouched (no latency for a keystroke)" {
    const alloc = testing.allocator;
    var merged: std.ArrayList(u8) = .empty;
    defer merged.deinit(alloc);

    var frames = [_]OutFrame{try dataFrame(alloc, 7, 0, "x")};
    defer freeFrames(alloc, &frames);

    const run = coalesceRun(alloc, &merged, &frames);
    try testing.expectEqual(@as(usize, 1), run.count);
    try testing.expectEqual(@as(usize, 0), merged.items.len);
    try testing.expectEqualSlices(u8, frames[0].payload, run.payload);
}

test "coalesceRun: a gap in byte_offset ends the run" {
    const alloc = testing.allocator;
    var merged: std.ArrayList(u8) = .empty;
    defer merged.deinit(alloc);

    var frames = [_]OutFrame{
        try dataFrame(alloc, 7, 0, "ab"),
        try dataFrame(alloc, 7, 2, "cd"),
        // Offset 99 does not continue the stream: merging here would claim
        // bytes 4..6 carried content they never carried.
        try dataFrame(alloc, 7, 99, "ef"),
    };
    defer freeFrames(alloc, &frames);

    const run = coalesceRun(alloc, &merged, &frames);
    try testing.expectEqual(@as(usize, 2), run.count);
    const dp = try protocol.DataPayload.decode(run.payload);
    try testing.expectEqualSlices(u8, "abcd", dp.bytes);
}

test "coalesceRun: another channel ends the run" {
    const alloc = testing.allocator;
    var merged: std.ArrayList(u8) = .empty;
    defer merged.deinit(alloc);

    var frames = [_]OutFrame{
        try dataFrame(alloc, 7, 0, "ab"),
        try dataFrame(alloc, 8, 2, "cd"),
    };
    defer freeFrames(alloc, &frames);

    const run = coalesceRun(alloc, &merged, &frames);
    try testing.expectEqual(@as(usize, 1), run.count);
    const dp = try protocol.DataPayload.decode(run.payload);
    try testing.expectEqualSlices(u8, "ab", dp.bytes);
}

test "coalesceRun: DATA_REPAINT never merges (it anchors, it does not advance)" {
    const alloc = testing.allocator;
    var merged: std.ArrayList(u8) = .empty;
    defer merged.deinit(alloc);

    var frames = [_]OutFrame{
        try dataFrame(alloc, 7, 0, "ab"),
        try dataFrame(alloc, 7, 2, "repaint"),
        try dataFrame(alloc, 7, 2, "cd"),
    };
    frames[1].ftype = .data_repaint;
    defer freeFrames(alloc, &frames);

    // The repaint stops the run ahead of it...
    const first = coalesceRun(alloc, &merged, &frames);
    try testing.expectEqual(@as(usize, 1), first.count);
    // ...and is itself never a merge head.
    const second = coalesceRun(alloc, &merged, frames[1..]);
    try testing.expectEqual(@as(usize, 1), second.count);
}

test "coalesceRun: a control-lane frame is never merged" {
    const alloc = testing.allocator;
    var merged: std.ArrayList(u8) = .empty;
    defer merged.deinit(alloc);

    var frames = [_]OutFrame{
        try dataFrame(alloc, 7, 0, "ab"),
        try dataFrame(alloc, 7, 2, "cd"),
    };
    frames[0].stream = .control;
    defer freeFrames(alloc, &frames);

    const run = coalesceRun(alloc, &merged, &frames);
    try testing.expectEqual(@as(usize, 1), run.count);
}

test "coalesceRun: the merged payload is capped" {
    const alloc = testing.allocator;
    var merged: std.ArrayList(u8) = .empty;
    defer merged.deinit(alloc);

    const chunk_len = 64 * 1024;
    const chunk = try alloc.alloc(u8, chunk_len);
    defer alloc.free(chunk);
    @memset(chunk, 'z');

    var frames: [8]OutFrame = undefined;
    var i: usize = 0;
    while (i < frames.len) : (i += 1) {
        frames[i] = try dataFrame(alloc, 7, @intCast(i * chunk_len), chunk);
    }
    defer freeFrames(alloc, &frames);

    const run = coalesceRun(alloc, &merged, &frames);
    // Three 64 KB chunks fit under the 256 KB cap (with the 8-byte payload
    // header the fourth would pass it); the run stops rather than growing an
    // unbounded frame.
    try testing.expectEqual(@as(usize, 3), run.count);
    const dp = try protocol.DataPayload.decode(run.payload);
    try testing.expectEqual(@as(usize, 3 * chunk_len), dp.bytes.len);
}
test "handshake: agent echoes pinned encoding, negotiates" {
    const alloc = testing.allocator;
    for (all_encodings) |enc| {
        var clock: TestClock = .{};
        var fc: FakeChild = .{ .alloc = alloc };
        defer fc.deinit();
        var kids = [_]*FakeChild{&fc};
        var sp: FakeSpawner = .{ .children = &kids };
        var prng = std.Random.DefaultPrng.init(1);

        var h = try Harness.init(alloc, enc, &clock, &sp, 4096, prng.random());
        defer h.deinit();
        try h.server.start();
        try h.client.handshake();
        const neg = try h.server.waitHandshake();
        try testing.expectEqual(enc, neg.transfer_encoding);
        try testing.expectEqual(protocol.proto_version, neg.proto_version);
    }
}

test "GET_CWD→CWD: agent replies with the child's queried cwd on the request channel" {
    const alloc = testing.allocator;
    var clock: TestClock = .{};
    var fc: FakeChild = .{ .alloc = alloc, .fake_cwd = "/private/tmp" };
    defer fc.deinit();
    var kids = [_]*FakeChild{&fc};
    var sp: FakeSpawner = .{ .children = &kids };
    var prng = std.Random.DefaultPrng.init(7);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 4096, prng.random());
    defer h.deinit();
    try h.server.start();
    try h.client.handshake();
    _ = try h.server.waitHandshake();

    const opened = try doOpen(&h, .{ .rows = 24, .cols = 80 });

    // Issue GET_CWD on a fresh request channel; the agent must echo CWD on it.
    const req_ch: u128 = 0xC0FFEE;
    try h.client.sendControlJson(.get_cwd, req_ch, protocol.GetCwd{
        .session_id = opened.id[0..],
    });
    const reply = try h.client.waitControl(.cwd);
    try testing.expectEqual(req_ch, reply.channel);
    var parsed = try protocol.parseJson(protocol.Cwd, alloc, reply.payload);
    defer parsed.deinit();
    try testing.expect(parsed.value.ok);
    try testing.expect(parsed.value.path != null);
    try testing.expectEqualStrings("/private/tmp", parsed.value.path.?);
    try testing.expectEqualStrings(opened.id[0..], parsed.value.session_id);
    try testing.expectEqual(@as(?bool, true), parsed.value.found);
}

test "WEDGE: a session's blocking child write must NOT hold the global store lock" {
    // Reproduction + regression guard for the agent WEDGE. handleInboundData used
    // to call child.writeAll() WHILE HOLDING the daemon-scoped store.mutex. On
    // Windows a stalled ConPTY input pipe makes that WriteFile block indefinitely,
    // so the GLOBAL store lock is held indefinitely and EVERY other session wedges
    // — input (handleInboundData) AND output (the child-output sink also takes
    // store.mutex). Symptom: a remote window "sits there not responding", `exit`
    // never reaches the shell. The fix snapshots the child handle under the lock,
    // releases the lock, THEN writes (same pattern as handleGetCwd). This test
    // asserts the store lock is ACQUIRABLE while one session's child write blocks.
    const alloc = testing.allocator;
    var clock: TestClock = .{};
    var gate_entered: std.Thread.ResetEvent = .{};
    var gate_release: std.Thread.ResetEvent = .{};
    var fc: FakeChild = .{
        .alloc = alloc,
        .gate_entered = &gate_entered,
        .gate_release = &gate_release,
    };
    defer fc.deinit();
    var kids = [_]*FakeChild{&fc};
    var sp: FakeSpawner = .{ .children = &kids };
    var prng = std.Random.DefaultPrng.init(99);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 4096, prng.random());
    defer h.deinit(); // runs LAST: joins the data thread (released below first)
    defer gate_release.set(); // runs BEFORE deinit so the blocked write can finish
    try h.server.start();
    try h.client.handshake();
    _ = try h.server.waitHandshake();

    const opened = try doOpen(&h, .{ .rows = 24, .cols = 80 });

    // Send keystrokes: the agent's data thread enters child.writeAll and BLOCKS
    // there (gate held), modeling a stalled input pipe.
    try h.client.sendDataInput(opened.channel, 0, "exit\r");
    // Bounded for the same reason as Loopback's client reads (T258): if the
    // DATA never reaches the gated write, fail here red rather than wedge.
    try gate_entered.timedWait(Loopback.client_read_deadline_ns); // the data thread is now inside the blocking write

    // THE ASSERTION: with that write in flight, the global store lock must be FREE.
    // Pre-fix the data thread holds store.mutex for the whole blocked write, so a
    // concurrent session (or the output sink) can never make progress → tryLock
    // returns false → wedge. Post-fix the lock was released before the write.
    const acquired = h.store.mutex.tryLock();
    if (acquired) h.store.mutex.unlock();
    try testing.expect(acquired);
}

test "GET_CWD→CWD: unknown session replies ok=false (graceful, no crash)" {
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

    try h.client.sendControlJson(.get_cwd, 0xABCD, protocol.GetCwd{
        .session_id = "ffffffffffffffffffffffffffffffff",
    });
    const reply = try h.client.waitControl(.cwd);
    var parsed = try protocol.parseJson(protocol.Cwd, alloc, reply.payload);
    defer parsed.deinit();
    try testing.expect(!parsed.value.ok);
    try testing.expect(parsed.value.path == null);
    // POSITIVE not-found (T06b): an unknown id must report found=false so a
    // restore probe may safely forget it (vs. a transient cwd-read failure).
    try testing.expectEqual(@as(?bool, false), parsed.value.found);
}

test "LIST_SESSIONS→SESSIONS: agent enumerates its sessions on the request channel" {
    const alloc = testing.allocator;
    var clock: TestClock = .{};
    var fc0: FakeChild = .{ .alloc = alloc };
    var fc1: FakeChild = .{ .alloc = alloc };
    defer fc0.deinit();
    defer fc1.deinit();
    var kids = [_]*FakeChild{ &fc0, &fc1 };
    var sp: FakeSpawner = .{ .children = &kids };
    var prng = std.Random.DefaultPrng.init(11);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 4096, prng.random());
    defer h.deinit();
    try h.server.start();
    try h.client.handshake();
    _ = try h.server.waitHandshake();

    // Open two sessions: one with an explicit command AND pinned (persistent
    // local pane, T11), one falling back to shell and unpinned (cross-machine).
    const o0 = try doOpen(&h, .{ .rows = 24, .cols = 80, .command = "run-marker-0", .pinned = true });
    const o1 = try doOpen(&h, .{ .rows = 30, .cols = 100, .shell = "/bin/zsh" });

    // LIST_SESSIONS on a fresh request channel; the agent echoes SESSIONS on it.
    const req_ch: u128 = 0x5E5510;
    try h.client.sendControlJson(.list_sessions, req_ch, protocol.ListSessions{});
    const reply = try h.client.waitControl(.sessions);
    try testing.expectEqual(req_ch, reply.channel);

    var parsed = try protocol.parseJson(protocol.Sessions, alloc, reply.payload);
    defer parsed.deinit();
    try testing.expectEqual(@as(usize, 2), parsed.value.sessions.len);

    // The roster is unordered (hash-map iteration); find each opened session and
    // assert its argv label + that it is alive and attached (this connection is
    // bound to both).
    var seen0 = false;
    var seen1 = false;
    for (parsed.value.sessions) |s| {
        try testing.expect(s.alive);
        try testing.expect(s.attached);
        try testing.expectEqualStrings("idle", s.activity);
        if (std.mem.eql(u8, s.id, o0.id[0..])) {
            seen0 = true;
            try testing.expect(s.argv != null);
            try testing.expectEqualStrings("run-marker-0", s.argv.?);
            try testing.expect(s.pinned); // OPEN.pinned reached the session + roster
        } else if (std.mem.eql(u8, s.id, o1.id[0..])) {
            seen1 = true;
            try testing.expect(s.argv != null);
            try testing.expectEqualStrings("/bin/zsh", s.argv.?);
            try testing.expect(!s.pinned); // unpinned by default
        }
    }
    try testing.expect(seen0 and seen1);
}

test "LIST_SESSIONS→SESSIONS: a session's row names the pane that opened it (T552)" {
    // The reverse of the join `+list --json`'s `session_id` answers: session ->
    // pane, which is the only direction available once the app is closed. The
    // agent keeps no other part of a session's env, so this asserts the ONE key
    // it lifts out — and asserts that a session opened without it reports null
    // rather than an empty string, since an older app bakes no pane id at all.
    const alloc = testing.allocator;
    var clock: TestClock = .{};
    var fc0: FakeChild = .{ .alloc = alloc };
    var fc1: FakeChild = .{ .alloc = alloc };
    defer fc0.deinit();
    defer fc1.deinit();
    var kids = [_]*FakeChild{ &fc0, &fc1 };
    var sp: FakeSpawner = .{ .children = &kids };
    var prng = std.Random.DefaultPrng.init(0x552);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 4096, prng.random());
    defer h.deinit();
    try h.server.start();
    try h.client.handshake();
    _ = try h.server.waitHandshake();

    // A viewer-opened pane: the surface's env overrides carry its pane id, mixed
    // in among the other vars the OPEN forwards, so this also proves the lookup
    // is by key rather than by position.
    const paned_env = [_]protocol.Open.EnvPair{
        .{ .key = "GHOZTTY_WINDOW_NAME", .value = "work" },
        .{ .key = "GHOZTTY_PANE_ID", .value = "PANE-0BAD-CAFE" },
        .{ .key = "TERM_PROGRAM", .value = "ghostty" },
    };
    const paned = try doOpen(&h, .{ .rows = 24, .cols = 80, .env = &paned_env });
    // An older app (or a non-pane opener): no pane id in the env at all.
    const anon = try doOpen(&h, .{ .rows = 24, .cols = 80, .env = &.{} });

    const req_ch: u128 = 0x5520;
    try h.client.sendControlJson(.list_sessions, req_ch, protocol.ListSessions{});
    const reply = try h.client.waitControl(.sessions);
    var parsed = try protocol.parseJson(protocol.Sessions, alloc, reply.payload);
    defer parsed.deinit();
    try testing.expectEqual(@as(usize, 2), parsed.value.sessions.len);

    var seen_paned = false;
    var seen_anon = false;
    for (parsed.value.sessions) |s| {
        if (std.mem.eql(u8, s.id, paned.id[0..])) {
            seen_paned = true;
            try testing.expectEqualStrings("PANE-0BAD-CAFE", s.pane_id.?);
        } else if (std.mem.eql(u8, s.id, anon.id[0..])) {
            seen_anon = true;
            try testing.expect(s.pane_id == null);
        }
    }
    try testing.expect(seen_paned and seen_anon);
}

test "LIST_SESSIONS→SESSIONS: empty roster is answered with an empty array" {
    const alloc = testing.allocator;
    var clock: TestClock = .{};
    var sp: FakeSpawner = .{ .children = &.{} };
    var prng = std.Random.DefaultPrng.init(12);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 4096, prng.random());
    defer h.deinit();
    try h.server.start();
    try h.client.handshake();
    _ = try h.server.waitHandshake();

    try h.client.sendControlJson(.list_sessions, 0xABCD, protocol.ListSessions{});
    const reply = try h.client.waitControl(.sessions);
    var parsed = try protocol.parseJson(protocol.Sessions, alloc, reply.payload);
    defer parsed.deinit();
    try testing.expectEqual(@as(usize, 0), parsed.value.sessions.len);
}

test "SET_LAYOUT stores a blob; GET_LAYOUTS returns it; delete removes it (T18)" {
    const alloc = testing.allocator;
    var clock: TestClock = .{};
    var fc0: FakeChild = .{ .alloc = alloc };
    defer fc0.deinit();
    var kids = [_]*FakeChild{&fc0};
    var sp: FakeSpawner = .{ .children = &kids };
    var prng = std.Random.DefaultPrng.init(41);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 4096, prng.random());
    defer h.deinit();
    try h.server.start();
    try h.client.handshake();
    _ = try h.server.waitHandshake();

    const o0 = try doOpen(&h, .{ .rows = 24, .cols = 80, .command = "run-marker" });

    // A GET_LAYOUTS on a fresh agent answers with an empty (present) array.
    try h.client.sendControlJson(.get_layouts, 0x1000, protocol.GetLayouts{});
    {
        const reply = try h.client.waitControl(.layouts);
        var parsed = try protocol.parseJson(protocol.Layouts, alloc, reply.payload);
        defer parsed.deinit();
        try testing.expectEqual(@as(usize, 0), parsed.value.layouts.len);
    }

    // Push a layout blob keyed "win-1" referencing the open session.
    const ids = [_][]const u8{o0.id[0..]};
    const set_ch: u128 = 0x1A;
    try h.client.sendControlJson(.set_layout, set_ch, protocol.SetLayout{
        .key = "win-1",
        .blob = "{\"tree\":\"opaque\"}",
        .session_ids = &ids,
    });
    {
        const reply = try h.client.waitControl(.set_layout_result);
        try testing.expectEqual(set_ch, reply.channel);
        var parsed = try protocol.parseJson(protocol.SetLayoutResult, alloc, reply.payload);
        defer parsed.deinit();
        try testing.expect(parsed.value.ok);
    }

    // GET_LAYOUTS now returns the stored blob verbatim on the request channel.
    const get_ch: u128 = 0x2B;
    try h.client.sendControlJson(.get_layouts, get_ch, protocol.GetLayouts{});
    {
        const reply = try h.client.waitControl(.layouts);
        try testing.expectEqual(get_ch, reply.channel);
        var parsed = try protocol.parseJson(protocol.Layouts, alloc, reply.payload);
        defer parsed.deinit();
        try testing.expectEqual(@as(usize, 1), parsed.value.layouts.len);
        try testing.expectEqualStrings("win-1", parsed.value.layouts[0].key);
        try testing.expectEqualStrings("{\"tree\":\"opaque\"}", parsed.value.layouts[0].blob);
    }

    // A delete removes the blob; the next GET_LAYOUTS is empty again.
    try h.client.sendControlJson(.set_layout, 0x1B, protocol.SetLayout{
        .key = "win-1",
        .delete = true,
    });
    _ = try h.client.waitControl(.set_layout_result);
    try h.client.sendControlJson(.get_layouts, 0x2C, protocol.GetLayouts{});
    {
        const reply = try h.client.waitControl(.layouts);
        var parsed = try protocol.parseJson(protocol.Layouts, alloc, reply.payload);
        defer parsed.deinit();
        try testing.expectEqual(@as(usize, 0), parsed.value.layouts.len);
    }
}

test "METRICS_SUB pushes metrics frames; METRICS_UNSUB stops the pump cleanly" {
    const alloc = testing.allocator;
    var clock: TestClock = .{};
    var sp: FakeSpawner = .{ .children = &.{} };
    var prng = std.Random.DefaultPrng.init(30);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 4096, prng.random());
    defer h.deinit();
    try h.server.start();
    try h.client.handshake();
    _ = try h.server.waitHandshake();

    // Subscribe with a small interval; at least one metrics frame must arrive with a
    // decodable HostMetrics (cpu_pct may be 0 on the first sample, no baseline yet).
    try h.client.sendControlJson(.metrics_sub, protocol.control_channel, protocol.MetricsSub{
        .interval_ms = 10,
    });
    const m1 = try h.client.waitControl(.metrics);
    var mp = try protocol.parseJson(protocol.Metrics, alloc, m1.payload);
    defer mp.deinit();
    // ncpu is read directly each sample (not delta-based) so it must be > 0 on a
    // real host; cpu_pct is allowed to be 0 on the first push.
    try testing.expect(mp.value.host.ncpu >= 1);
    try testing.expect(mp.value.host.cpu_pct >= 0);

    // A second push should follow (the pump loops on the interval).
    const m2 = try h.client.waitControl(.metrics);
    var mp2 = try protocol.parseJson(protocol.Metrics, alloc, m2.payload);
    defer mp2.deinit();

    // Unsubscribe: the pump stops + joins. The harness deinit (shutdown) must then
    // tear down with no hang/leak (testing.allocator catches leaks).
    try h.client.sendControlJson(.metrics_unsub, protocol.control_channel, protocol.MetricsUnsub{});
    // Give the unsub a moment to be processed (control reader is async); wait
    // until the pump thread is torn down.
    const P = struct {
        fn pumpGone(s: *Server) bool {
            return s.metrics_thread == null;
        }
    };
    try testing.expect(waitUntil("the pump thread to exit", P.pumpGone, .{h.server}));
}

test "concurrent METRICS_UNSUB and shutdown: exactly one of them joins the pump (T420)" {
    const alloc = testing.allocator;
    const Racer = struct {
        fn unsub(s: *Server) void {
            s.handleMetricsUnsub();
        }
    };

    // The window is a few instructions wide, so one pass proves nothing —
    // loop. Before the fix this crashed inside `NtClose` on the second join of
    // an already-joined handle (T420's stack), or left the pump running past
    // the Server (T442).
    var round: usize = 0;
    while (round < 8) : (round += 1) {
        var clock: TestClock = .{};
        var sp: FakeSpawner = .{ .children = &.{} };
        var prng = std.Random.DefaultPrng.init(32 + round);

        var h = try Harness.init(alloc, .raw, &clock, &sp, 4096, prng.random());
        try h.server.start();
        try h.client.handshake();
        _ = try h.server.waitHandshake();

        h.server.handleMetricsSub("{\"interval_ms\":50}");
        const t = try std.Thread.spawn(.{}, Racer.unsub, .{h.server});
        h.server.shutdown();
        t.join();
        try testing.expect(h.server.metrics_thread == null);

        h.deinit();
    }
}

test "a *_sub racing shutdown never spawns a pump that would outlive the Server (T442)" {
    const alloc = testing.allocator;
    var clock: TestClock = .{};
    var sp: FakeSpawner = .{ .children = &.{} };
    var prng = std.Random.DefaultPrng.init(31);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 4096, prng.random());
    defer h.deinit();
    try h.server.start();
    try h.client.handshake();
    _ = try h.server.waitHandshake();

    // Shutdown runs while the control reader can still be inside a `*_sub`
    // handler — it joins the reader threads only AFTER stopping the pumps. So a
    // subscribe landing here used to spawn a pump the stop had already walked
    // past, and that pump then wrote into the freed Server forever.
    h.server.shutdown();
    try testing.expect(h.server.pumps_closed.load(.acquire));

    h.server.handleMetricsSub("{\"interval_ms\":10}");
    h.server.handleSessionCpuSub("{\"interval_ms\":10}");
    h.server.handleSessionsSub();

    try testing.expect(h.server.metrics_thread == null);
    try testing.expect(h.server.session_cpu_thread == null);
    try testing.expect(h.server.roster_thread == null);
}

test "throttledIntervalMs: the agent, not the client, decides the cadence" {
    // The client's hint is honored when the machine is idle...
    try testing.expectEqual(@as(u32, 2000), Server.throttledIntervalMs(2000, 5));
    // ...but a zero/hostile interval is floored so the pump can't busy-spin.
    try testing.expectEqual(@as(u32, 500), Server.throttledIntervalMs(0, 0));
    try testing.expectEqual(@as(u32, 500), Server.throttledIntervalMs(1, 0));
    // Loaded ⇒ back off, so the stream costs less exactly when the box is busy.
    try testing.expectEqual(@as(u32, 4000), Server.throttledIntervalMs(2000, 70));
    try testing.expectEqual(@as(u32, 8000), Server.throttledIntervalMs(2000, 95));
    // Backoff is BOUNDED: an unbounded throttle is indistinguishable from a hang.
    try testing.expectEqual(@as(u32, 10_000), Server.throttledIntervalMs(60_000, 0));
    try testing.expectEqual(@as(u32, 10_000), Server.throttledIntervalMs(5000, 95));
    // Saturating math: a huge hint must not wrap around to a tiny interval.
    try testing.expectEqual(@as(u32, 10_000), Server.throttledIntervalMs(std.math.maxInt(u32), 95));
}

test "SESSION_CPU_SUB pushes per-session CPU; SESSION_CPU_UNSUB stops the pump cleanly" {
    const alloc = testing.allocator;
    var clock: TestClock = .{};
    var sp: FakeSpawner = .{ .children = &.{} };
    var prng = std.Random.DefaultPrng.init(31);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 4096, prng.random());
    defer h.deinit();
    try h.server.start();
    const caps = [_][]const u8{protocol.capability.session_cpu};
    try h.client.handshakeCaps(&caps);
    const neg = try h.server.waitHandshake();
    // The stream is opcode-gated, so both peers must advertise the capability.
    try testing.expect(neg.session_cpu);

    try h.client.sendControlJson(.session_cpu_sub, protocol.control_channel, protocol.SessionCpuSub{
        .interval_ms = 10,
    });

    const f1 = try h.client.waitControl(.session_cpu);
    var p1 = try protocol.parseJson(protocol.SessionCpu, alloc, f1.payload);
    defer p1.deinit();
    // The agent reports the cadence it CHOSE, which is floored above the 10ms hint.
    try testing.expectEqual(@as(u32, 500), p1.value.interval_ms);
    for (p1.value.sessions) |row| {
        try testing.expect(row.id.len > 0);
        try testing.expect(row.cpu_pct >= 0);
    }

    // Unsubscribe: the pump stops and joins (testing.allocator catches any leak,
    // and a pump outliving the Server would be a UAF).
    try h.client.sendControlJson(.session_cpu_unsub, protocol.control_channel, protocol.SessionCpuUnsub{});
    const P = struct {
        fn pumpGone(s: *Server) bool {
            return s.session_cpu_thread == null;
        }
    };
    try testing.expect(waitUntil("the pump thread to exit", P.pumpGone, .{h.server}));
}

test "suppressCapabilities: turns a capability off at the source, in the HELLO (T469)" {
    const alloc = testing.allocator;
    var clock: TestClock = .{};
    var sp: FakeSpawner = .{ .children = &.{} };
    var prng = std.Random.DefaultPrng.init(472);

    // Restore the process-wide seam whatever happens — every later test in this
    // file handshakes through the same `create`.
    defer Server.suppressCapabilities("");
    Server.suppressCapabilities("open_failed, session_cpu");

    var h = try Harness.init(alloc, .raw, &clock, &sp, 4096, prng.random());
    defer h.deinit();
    try h.server.start();
    // The CLIENT still asks for both, so a non-empty intersection would mean the
    // agent advertised them anyway — which is the thing being ruled out.
    const caps = [_][]const u8{ protocol.capability.open_failed, protocol.capability.session_cpu, protocol.capability.close_session };
    try h.client.handshakeCaps(&caps);
    const neg = try h.server.waitHandshake();
    try testing.expect(!neg.open_failed);
    try testing.expect(!neg.session_cpu);
    // Everything NOT named is untouched: this suppresses, it does not reset.
    try testing.expect(neg.close_session);
}

test "withdrawHandoff: a disabled supervisor is not advertised, whatever the skew seam says (T1038)" {
    const alloc = testing.allocator;
    var clock: TestClock = .{};
    var sp: FakeSpawner = .{ .children = &.{} };
    var prng = std.Random.DefaultPrng.init(1038);

    defer Server.withdrawHandoff(false);
    defer Server.suppressCapabilities("");
    Server.withdrawHandoff(true);
    // A later skew-seam call must not clear the withdrawal: last-call-wins is
    // that seam's contract, and it is the reason the two are kept apart.
    Server.suppressCapabilities("open_failed");

    var h = try Harness.init(alloc, .raw, &clock, &sp, 4096, prng.random());
    defer h.deinit();
    try h.server.start();
    const caps = [_][]const u8{ protocol.capability.agent_handoff, protocol.capability.agent_handoff_rename, protocol.capability.close_session };
    try h.client.handshakeCaps(&caps);
    const neg = try h.server.waitHandshake();
    try testing.expect(!neg.agent_handoff);
    // T3253: the rename half of the promise is withdrawn with it.
    try testing.expect(!neg.agent_handoff_rename);
    try testing.expect(neg.close_session);
    for (h.server.local_hello.capabilities) |c| {
        try testing.expect(!std.mem.eql(u8, c, protocol.capability.agent_handoff));
        try testing.expect(!std.mem.eql(u8, c, protocol.capability.agent_handoff_rename));
    }
}

test "T4646: a handoff needs a complete, readable roster, never a partial replacement" {
    const alloc = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmp.dir.realpathAlloc(alloc, ".");
    defer alloc.free(dir);
    const path = try std.fs.path.join(alloc, &.{ dir, "sessions.json" });
    defer alloc.free(path);
    var clock: TestClock = .{};
    var prng = std.Random.DefaultPrng.init(4646);
    var a: FakeChild = .{ .alloc = alloc };
    defer a.deinit();
    var b: FakeChild = .{ .alloc = alloc };
    defer b.deinit();
    var store = session.SessionStore.init(alloc, prng.random(), &clock, TestClock.now, 1000);
    defer store.deinit();
    _ = try store.table.create(a.child(), 500, 24, 80, 1024, 100);
    try testing.expect(!store.persistMetaForHandoff());
    store.meta_path = path;
    try testing.expect(store.persistMetaForHandoff());
    const before = try tmp.dir.readFileAlloc(alloc, "sessions.json", 4096);
    defer alloc.free(before);
    const second = try store.table.create(b.child(), 501, 24, 80, 1024, 100);
    // Fail the first id copy, list growth, second id copy, then serialization.
    for (0..4) |index| {
        var failing = std.testing.FailingAllocator.init(alloc, .{ .fail_index = index });
        store.table.alloc = failing.allocator();
        defer store.table.alloc = alloc;
        try testing.expect(!store.persistMetaForHandoff());
        const after = try tmp.dir.readFileAlloc(alloc, "sessions.json", 4096);
        defer alloc.free(after);
        try testing.expectEqualStrings(before, after);
    }
    // A write that would succeed but exceed the successor's read limit is unsafe too.
    const meta = @import("session_meta.zig");
    second.argv = try alloc.alloc(u8, meta.max_file_bytes);
    @memset(second.argv.?, 'x');
    try testing.expect(!store.persistMetaForHandoff());
    const preserved = try tmp.dir.readFileAlloc(alloc, "sessions.json", 4096);
    defer alloc.free(preserved);
    try testing.expectEqualStrings(before, preserved);
    second.setArgv("restored");
    // A regular file where the parent directory should be forces a write failure.
    const blocked = try std.fs.path.join(alloc, &.{ path, "blocked.json" });
    defer alloc.free(blocked);
    store.meta_path = blocked;
    try testing.expect(!store.persistMetaForHandoff());
    store.meta_path = path;
    try testing.expect(store.persistMetaForHandoff());
    var saved = (try @import("session_meta.zig").load(alloc, path)).?;
    defer saved.deinit();
    try testing.expectEqual(@as(usize, 2), saved.value.sessions.len);
}

test "T4646: HANDOFF is local, negotiated, suppressible and accepts no target" {
    if (builtin.os.tag != .windows) return error.SkipZigTest;
    const Wake = struct {
        var count: usize = 0;
        fn call() void {
            count += 1;
        }
    };
    Wake.count = 0;
    var clock: TestClock = .{};
    var sp: FakeSpawner = .{ .children = &.{} };
    var prng = std.Random.DefaultPrng.init(4646);
    var h = try Harness.init(testing.allocator, .raw, &clock, &sp, 4096, prng.random());
    defer h.deinit();
    const hello: protocol.Hello = .{ .transfer_encoding = .raw, .capabilities = &.{ protocol.capability.agent_handoff, protocol.capability.agent_handoff_rename, protocol.capability.agent_handoff_request } };
    const frame: protocol.Frame = .{ .type = .handoff, .channel = protocol.control_channel, .seq = 1, .payload = "{}" };
    // A relay connection can share the exact same store as a local pipe.
    h.server.negotiated = try protocol.negotiate(h.server.local_hello, hello);
    try testing.expect(!(try h.server.negotiated).agent_handoff_request);
    h.server.handleControlFrame(frame);
    defer Server.suppressCapabilities("");
    defer Server.withdrawHandoff(false);
    for (0..3) |i| {
        Server.suppressCapabilities(if (i == 1) "agent_handoff_request" else "");
        Server.withdrawHandoff(i == 2);
        const local = try Server.create(testing.allocator, h.server.control, h.server.data, sp.spawner(), h.store, .{ .encoding = .raw, .handoff_request = Wake.call });
        defer local.destroy(testing.allocator);
        local.handleControlFrame(frame); // before HELLO
        local.negotiated = try protocol.negotiate(local.local_hello, hello);
        try testing.expectEqual(i == 0, (try local.negotiated).agent_handoff_request);
        var invalid = frame;
        invalid.channel = 42;
        local.handleControlFrame(invalid);
        invalid = frame;
        invalid.payload = "{\"path\":\"untrusted\"}";
        local.handleControlFrame(invalid);
        local.handleControlFrame(frame);
        try testing.expectEqual(@as(usize, 1), Wake.count);
    }
}

test "withdrawHandoff: off, the seat's handoff promise is advertised as before (T1038 negative control)" {
    const alloc = testing.allocator;
    var clock: TestClock = .{};
    var sp: FakeSpawner = .{ .children = &.{} };
    var prng = std.Random.DefaultPrng.init(1039);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 4096, prng.random());
    defer h.deinit();
    try h.server.start();
    const caps = [_][]const u8{ protocol.capability.agent_handoff, protocol.capability.agent_handoff_rename };
    try h.client.handshakeCaps(&caps);
    const neg = try h.server.waitHandshake();
    // Only the Windows seat has the mechanism, so only it makes the promise -
    // and since T3251 that promise includes seeing an in-app update (T3253).
    try testing.expectEqual(builtin.os.tag == .windows, neg.agent_handoff);
    try testing.expectEqual(builtin.os.tag == .windows, neg.agent_handoff_rename);
}

test "OPEN refused: the agent answers OPEN_FAILED with a reason, not silence (T469)" {
    const alloc = testing.allocator;
    var clock: TestClock = .{};
    // No children to hand out, so the very first spawn fails for real — the
    // same route a bad shell path takes on a box.
    var sp: FakeSpawner = .{ .children = &.{} };
    var prng = std.Random.DefaultPrng.init(469);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 4096, prng.random());
    defer h.deinit();
    try h.server.start();
    const caps = [_][]const u8{protocol.capability.open_failed};
    try h.client.handshakeCaps(&caps);
    const neg = try h.server.waitHandshake();
    try testing.expect(neg.open_failed);

    try h.client.sendControlJson(.open, protocol.control_channel, protocol.Open{ .rows = 24, .cols = 80 });

    const f = try h.client.waitControl(.open_failed);
    var p = try protocol.parseJson(protocol.OpenFailed, alloc, f.payload);
    defer p.deinit();
    // The token names the actionable cause, and the detail names the error the
    // spawner actually raised — the two things the old silence threw away.
    try testing.expectEqualStrings(protocol.OpenFailed.Reason.spawn_failed, p.value.reason);
    try testing.expectEqualStrings("NoMoreChildren", p.value.detail.?);
    // And nothing was created: a refusal must not leave a half-session behind.
    h.store.mutex.lock();
    defer h.store.mutex.unlock();
    try testing.expectEqual(@as(usize, 0), h.store.table.count());
}

test "OPEN refused at the live cap: the reply names the cap and the counts (T469)" {
    const alloc = testing.allocator;
    var clock: TestClock = .{};
    // TWO children: the second spawn must SUCCEED so the refusal comes from
    // `SessionTable.create` and not from the spawner running dry — those are
    // different reasons and the point of the test is which one is reported.
    var c0: FakeChild = .{ .alloc = alloc };
    var c1: FakeChild = .{ .alloc = alloc };
    var children = [_]*FakeChild{ &c0, &c1 };
    var sp: FakeSpawner = .{ .children = &children };
    var prng = std.Random.DefaultPrng.init(470);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 4096, prng.random());
    defer h.deinit();
    // One live session is the whole budget, so the second OPEN is refused by
    // `SessionTable.create` itself — the genuine `error.TooManySessions` path,
    // not a fault injected beside it.
    h.store.mutex.lock();
    h.store.table.max_live = 1;
    h.store.mutex.unlock();

    try h.server.start();
    const caps = [_][]const u8{protocol.capability.open_failed};
    try h.client.handshakeCaps(&caps);
    _ = try h.server.waitHandshake();

    try h.client.sendControlJson(.open, protocol.control_channel, protocol.Open{ .rows = 24, .cols = 80 });
    _ = try h.client.waitControl(.opened);

    try h.client.sendControlJson(.open, protocol.control_channel, protocol.Open{ .rows = 24, .cols = 80 });
    const f = try h.client.waitControl(.open_failed);
    var p = try protocol.parseJson(protocol.OpenFailed, alloc, f.payload);
    defer p.deinit();
    try testing.expectEqualStrings(protocol.OpenFailed.Reason.session_cap, p.value.reason);
    // The counts are the part a user (or a bug report) can act on: "at the
    // limit" and "out of memory" look identical from the pane otherwise.
    try testing.expect(std.mem.startsWith(u8, p.value.detail.?, "live=1/1 "));
}

test "OPEN refused: a client that did not negotiate open_failed gets today's silence (T469)" {
    const alloc = testing.allocator;
    var clock: TestClock = .{};
    var sp: FakeSpawner = .{ .children = &.{} };
    var prng = std.Random.DefaultPrng.init(471);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 4096, prng.random());
    defer h.deinit();
    try h.server.start();
    // An OLDER app: it never advertises `open_failed`, and 0x06 would be a fatal
    // framing error to it. The agent must stay silent and let it time out, which
    // is exactly the pre-T469 behavior.
    const old_caps = [_][]const u8{protocol.capability.close_session};
    try h.client.handshakeCaps(&old_caps);
    const neg = try h.server.waitHandshake();
    try testing.expect(!neg.open_failed);

    try h.client.sendControlJson(.open, protocol.control_channel, protocol.Open{ .rows = 24, .cols = 80 });

    // Silence is not observable by waiting (a wait that ends is just a slower
    // wait). Ask a question the agent WILL answer and prove that answer is the
    // next frame: the writer is FIFO, so an OPEN_FAILED — sent before it — would
    // have to arrive first.
    try h.client.sendControlJson(.list_sessions, protocol.control_channel, struct {}{});
    const next = (try h.client.nextControl()) orelse return error.Eof;
    try testing.expectEqual(protocol.FrameType.sessions, next.type);
}

test "ATTACH the agent cannot parse: it answers ATTACH_FAILED instead of dropping it (T657)" {
    const alloc = testing.allocator;
    var clock: TestClock = .{};
    var sp: FakeSpawner = .{ .children = &.{} };
    var prng = std.Random.DefaultPrng.init(657);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 4096, prng.random());
    defer h.deinit();
    try h.server.start();
    const caps = [_][]const u8{protocol.capability.attach_failed};
    try h.client.handshakeCaps(&caps);
    const neg = try h.server.waitHandshake();
    try testing.expect(neg.attach_failed);

    // Not JSON at all — the one ATTACH path that used to `return` in silence,
    // costing the client the full 10 s `rpc_open_timeout_ns` for a request the
    // agent rejected in microseconds.
    try h.client.sendControlRaw(.attach, protocol.control_channel, "{not json");

    const f = try h.client.waitControl(.attach_failed);
    // On the CONTROL channel: there is no session, so there is no session
    // channel to speak on.
    try testing.expectEqual(protocol.control_channel, f.channel);
    var p = try protocol.parseJson(protocol.AttachFailed, alloc, f.payload);
    defer p.deinit();
    try testing.expectEqualStrings(protocol.AttachFailed.Reason.malformed_request, p.value.reason);
    // The detail names the parse error, which is the part a bug report needs.
    try testing.expect(p.value.detail.?.len > 0);
}

test "ATTACH refused: a client that did not negotiate attach_failed gets today's silence (T657)" {
    const alloc = testing.allocator;
    var clock: TestClock = .{};
    var sp: FakeSpawner = .{ .children = &.{} };
    var prng = std.Random.DefaultPrng.init(658);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 4096, prng.random());
    defer h.deinit();
    try h.server.start();
    // An OLDER app: 0x07 would be a fatal framing error to it, so the agent
    // must stay silent and let it time out — the pre-T657 behavior exactly.
    const old_caps = [_][]const u8{protocol.capability.close_session};
    try h.client.handshakeCaps(&old_caps);
    const neg = try h.server.waitHandshake();
    try testing.expect(!neg.attach_failed);

    try h.client.sendControlRaw(.attach, protocol.control_channel, "{not json");

    // Silence is not observable by waiting (a wait that ends is just a slower
    // wait). Ask a question the agent WILL answer and prove that answer is the
    // next frame: the writer is FIFO, so an ATTACH_FAILED — sent before it —
    // would have to arrive first.
    try h.client.sendControlJson(.list_sessions, protocol.control_channel, struct {}{});
    const next = (try h.client.nextControl()) orelse return error.Eof;
    try testing.expectEqual(protocol.FrameType.sessions, next.type);
}

test "ATTACH to an unknown session still answers ATTACHED{not_found}, not ATTACH_FAILED (T657)" {
    const alloc = testing.allocator;
    var clock: TestClock = .{};
    var sp: FakeSpawner = .{ .children = &.{} };
    var prng = std.Random.DefaultPrng.init(659);

    var h = try Harness.init(alloc, .raw, &clock, &sp, 4096, prng.random());
    defer h.deinit();
    try h.server.start();
    const caps = [_][]const u8{protocol.capability.attach_failed};
    try h.client.handshakeCaps(&caps);
    _ = try h.server.waitHandshake();

    try h.client.sendControlJson(.attach, protocol.control_channel, protocol.Attach{
        .session_id = "no-such-session",
        .rows = 24,
        .cols = 80,
    });

    // THE INVARIANT this frame exists not to break: a missing session is a
    // complete answer that `ATTACHED.status` has carried since long before
    // 0x07, on every agent that ever shipped. Saying it a second way would be
    // two vocabularies for one fact across a compatibility boundary — and it
    // would strand every caller that reads `AttachOutcome.status` (the chooser,
    // Restore All) behind a new error. The user-facing sentence is derived from
    // this status on the CLIENT (`termio/attach_failed_notice.zig`), which is
    // why it works against an agent of any age.
    const f = (try h.client.nextControl()) orelse return error.Eof;
    try testing.expectEqual(protocol.FrameType.attached, f.type);
    var p = try protocol.parseJson(protocol.Attached, alloc, f.payload);
    defer p.deinit();
    try testing.expectEqual(protocol.Attached.AttachStatus.not_found, p.value.status);
}
