//! Shared test scaffolding for connection.zig's tests (T4470): the in-memory
//! loopback transport (ByteFifo, Loopback), the scripted agents (MockAgent,
//! LifecycleAgent) and the lifecycle harness. Test-only: connection.zig names
//! these privately from its Tests section and pulls this file into its
//! `test { }` block, so nothing here reaches a non-test build.

const connection = @import("connection.zig");

const std = @import("std");
const protocol = @import("protocol.zig");
const ring = @import("inbound_ring.zig");
const test_util = @import("test_util.zig");

const Allocator = connection.Allocator;
const Connection = connection.Connection;
const Heartbeat = connection.Heartbeat;
const Stream = connection.Stream;
const default_rpc_open_timeout_ns = connection.default_rpc_open_timeout_ns;
const read_buf_size = connection.read_buf_size;
const testing = std.testing;

/// All three encodings, iterated by the transport tests.
pub const all_encodings = [_]protocol.TransferEncoding{ .raw, .cobs, .base64 };

// --- ByteFifo: a thread-safe blocking byte queue with EOF ---------------------

/// A thread-safe blocking byte pipe. `write` appends and signals; `read` blocks
/// until data is available or the pipe is closed (returns 0 on closed+empty);
/// `close` sets EOF and broadcasts. Models one direction of an SSH channel.
pub const ByteFifo = struct {
    mutex: std.Thread.Mutex = .{},
    cond: std.Thread.Condition = .{},
    buf: std.ArrayList(u8) = .empty,
    head: usize = 0,
    closed: bool = false,
    /// When set, `read` on an empty fifo gives up after this long with
    /// `error.LoopbackReadTimeout` instead of blocking forever. A liveness
    /// bound like `waitUntil`'s (T346), not a performance assertion: it only
    /// fires when the awaited bytes NEVER come — the T258 hang, where a test
    /// wedged ~11 min in this wait with no failure text. Left null on the
    /// direction the Connection's own reader threads consume, where idling
    /// between frames is the normal state.
    read_deadline_ns: ?u64 = null,
    alloc: Allocator,

    pub fn init(alloc: Allocator) ByteFifo {
        return .{ .alloc = alloc };
    }

    pub fn deinit(self: *ByteFifo) void {
        self.buf.deinit(self.alloc);
        self.* = undefined;
    }

    pub fn write(self: *ByteFifo, bytes: []const u8) !usize {
        self.mutex.lock();
        defer self.mutex.unlock();
        if (self.closed) return error.Closed;
        try self.buf.appendSlice(self.alloc, bytes);
        self.cond.signal();
        return bytes.len;
    }

    pub fn read(self: *ByteFifo, dst: []u8) !usize {
        self.mutex.lock();
        defer self.mutex.unlock();
        if (self.read_deadline_ns) |deadline_ns| {
            var timer = std.time.Timer.start() catch unreachable;
            while (self.head == self.buf.items.len and !self.closed) {
                const elapsed = timer.read();
                if (elapsed >= deadline_ns) return error.LoopbackReadTimeout;
                self.cond.timedWait(&self.mutex, deadline_ns - elapsed) catch {};
            }
        } else {
            while (self.head == self.buf.items.len and !self.closed) {
                self.cond.wait(&self.mutex);
            }
        }
        const avail = self.buf.items[self.head..];
        if (avail.len == 0) return 0; // closed + drained → EOF
        const n = @min(avail.len, dst.len);
        @memcpy(dst[0..n], avail[0..n]);
        self.head += n;
        // Compact once fully drained to keep memory bounded.
        if (self.head == self.buf.items.len) {
            self.buf.clearRetainingCapacity();
            self.head = 0;
        }
        return n;
    }

    pub fn close(self: *ByteFifo) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        self.closed = true;
        self.cond.broadcast();
    }
};

// --- Loopback: a client Stream + agent Stream over two ByteFifos --------------

/// A bidirectional in-memory pipe pair. `client_to_agent` carries bytes the client
/// writes (and the agent reads); `agent_to_client` the reverse. `clientStream`/
/// `agentStream` hand out the two `Stream` views.
pub const Loopback = struct {
    client_to_agent: ByteFifo,
    agent_to_client: ByteFifo,

    pub fn init(alloc: Allocator) Loopback {
        var lb: Loopback = .{
            .client_to_agent = ByteFifo.init(alloc),
            .agent_to_client = ByteFifo.init(alloc),
        };
        // The MockAgent — the TEST side here, the mirror of server.zig's
        // Loopback where the client is the test side — reads client_to_agent
        // (`nextFrame`, `expect*` helpers), often from the main test thread.
        // Bound that direction so a frame that never arrives fails the waiting
        // test red instead of wedging the lane (T258). The Connection's own
        // reader threads consume agent_to_client; that stays unbounded (idle
        // is normal there, and closeBoth wakes it at teardown).
        lb.client_to_agent.read_deadline_ns = test_util.liveness_ns;
        return lb;
    }

    pub fn deinit(self: *Loopback) void {
        self.client_to_agent.deinit();
        self.agent_to_client.deinit();
    }

    /// The client's view: writes go to `client_to_agent`, reads from `agent_to_client`.
    pub fn clientStream(self: *Loopback) Stream {
        return .{ .ctx = self, .vtable = &client_vtable };
    }

    /// The agent's view: writes go to `agent_to_client`, reads from `client_to_agent`.
    pub fn agentStream(self: *Loopback) Stream {
        return .{ .ctx = self, .vtable = &agent_vtable };
    }

    const client_vtable: Stream.VTable = .{
        .read = clientRead,
        .write = clientWrite,
        .close = closeBoth,
    };
    const agent_vtable: Stream.VTable = .{
        .read = agentRead,
        .write = agentWrite,
        .close = closeBoth,
    };

    fn clientRead(ctx: *anyopaque, buf: []u8) anyerror!usize {
        const self: *Loopback = @ptrCast(@alignCast(ctx));
        return self.agent_to_client.read(buf);
    }
    fn clientWrite(ctx: *anyopaque, bytes: []const u8) anyerror!usize {
        const self: *Loopback = @ptrCast(@alignCast(ctx));
        return self.client_to_agent.write(bytes);
    }
    fn agentRead(ctx: *anyopaque, buf: []u8) anyerror!usize {
        const self: *Loopback = @ptrCast(@alignCast(ctx));
        return self.client_to_agent.read(buf);
    }
    fn agentWrite(ctx: *anyopaque, bytes: []const u8) anyerror!usize {
        const self: *Loopback = @ptrCast(@alignCast(ctx));
        return self.agent_to_client.write(bytes);
    }
    /// Closing either end tears down both directions (EOFs the reader threads).
    fn closeBoth(ctx: *anyopaque) void {
        const self: *Loopback = @ptrCast(@alignCast(ctx));
        self.client_to_agent.close();
        self.agent_to_client.close();
    }
};

test "ByteFifo: a deadlined read fails cleanly instead of wedging (T258 shape)" {
    var fifo = ByteFifo.init(testing.allocator);
    defer fifo.deinit();
    fifo.read_deadline_ns = 50 * std.time.ns_per_ms;
    var buf: [16]u8 = undefined;
    try testing.expectError(error.LoopbackReadTimeout, fifo.read(&buf));
    // Data present → returned normally; the deadline is a liveness bound only.
    _ = try fifo.write("ok");
    try testing.expectEqual(@as(usize, 2), try fifo.read(&buf));
    // Closed → EOF (0), never a timeout error.
    fifo.close();
    try testing.expectEqual(@as(usize, 0), try fifo.read(&buf));
}

/// A mock agent's stream-side `protocol.Reader` + writer helpers, sharing the
/// pinned encoding. Reads frames from a stream blocking until one is available.
pub const MockAgent = struct {
    stream: Stream,
    encoding: protocol.TransferEncoding,
    reader: protocol.Reader,
    scratch: [read_buf_size]u8 = undefined,
    alloc: Allocator,
    /// The `pty_flavor` the CLIENT reported in its own HELLO, captured by the
    /// handshake (T471). Null until a handshake has run.
    saw_pty_flavor: ?protocol.PtyFlavor = null,

    pub fn init(alloc: Allocator, stream: Stream, encoding: protocol.TransferEncoding) MockAgent {
        return .{
            .stream = stream,
            .encoding = encoding,
            .reader = protocol.Reader.init(alloc, encoding),
            .alloc = alloc,
        };
    }

    pub fn deinit(self: *MockAgent) void {
        self.reader.deinit();
    }

    /// Block until one complete frame arrives; null on EOF before a full frame.
    /// The returned `payload` borrows the reader buffer (valid until next call).
    pub fn nextFrame(self: *MockAgent) !?protocol.Frame {
        while (true) {
            if (try self.reader.next()) |frame| return frame;
            const n = try self.stream.read(&self.scratch);
            if (n == 0) return null;
            try self.reader.push(self.scratch[0..n]);
        }
    }

    /// Encode and send a frame (seq is arbitrary for the agent side).
    pub fn sendFrame(self: *MockAgent, frame: protocol.Frame) !void {
        var wire: std.ArrayList(u8) = .empty;
        defer wire.deinit(self.alloc);
        try protocol.writeFrame(self.alloc, self.encoding, frame, &wire);
        try self.stream.writeAll(wire.items);
    }

    /// Send a JSON control frame (OPENED/ATTACHED/...) on `channel`.
    pub fn sendJson(self: *MockAgent, ftype: protocol.FrameType, channel: u128, value: anytype) !void {
        const json = try protocol.encodeJson(self.alloc, value);
        defer self.alloc.free(json);
        try self.sendFrame(.{ .type = ftype, .channel = channel, .seq = 0, .payload = json });
    }

    /// Read the client HELLO and reply with an agent HELLO in the same encoding.
    /// Returns the parsed client HELLO's encoding for assertions.
    pub fn handshake(self: *MockAgent) !protocol.TransferEncoding {
        return self.handshakeCaps(&.{});
    }

    /// `handshake`, but the agent HELLO advertises `caps`. Capability-gated
    /// opcodes (`close_session`) are refused client-side unless the peer
    /// advertised them, so a test that drives one must hand the mock its
    /// capability set — an empty set models an older agent.
    pub fn handshakeCaps(self: *MockAgent, caps: []const []const u8) !protocol.TransferEncoding {
        return self.handshakeFull(caps, null);
    }

    /// `handshakeCaps`, but the agent HELLO also reports `pty_flavor` — the wire
    /// spelling verbatim, so a test can model an agent on the OTHER os, an agent
    /// too old to say (null), or one naming a flavour this build never heard of
    /// (T471). Records the client's own reported flavour in `saw_pty_flavor`.
    pub fn handshakeFull(
        self: *MockAgent,
        caps: []const []const u8,
        pty_flavor: ?[]const u8,
    ) !protocol.TransferEncoding {
        const frame = (try self.nextFrame()) orelse return error.NoHello;
        try testing.expectEqual(protocol.FrameType.hello, frame.type);
        var parsed = try protocol.Hello.parse(self.alloc, frame.payload);
        defer parsed.deinit();
        const enc = parsed.value.transfer_encoding;
        self.saw_pty_flavor = parsed.value.ptyFlavor();

        const reply: protocol.Hello = .{
            .transfer_encoding = enc,
            .capabilities = caps,
            .pty_flavor = pty_flavor,
        };
        const json = try reply.encode(self.alloc);
        defer self.alloc.free(json);
        try self.sendFrame(.{
            .type = .hello,
            .channel = protocol.control_channel,
            .seq = 0,
            .payload = json,
        });
        return enc;
    }
};
/// A lifecycle-aware mock agent. Handshakes on the control stream, then services
/// control frames on its own thread:
///   - `OPEN`   → reply `OPENED{session_id, pid}` on the same channel.
///   - `ATTACH` → reply `ATTACHED{...}` (configurable) on the same channel.
///   - `CLOSE`  / `DETACH` → record which arrived (and the channel).
///   - `PING`   → reply `PONG` (so the link stays healthy during a test).
/// The channel id the client minted is observed from the OPEN/ATTACH frame and
/// published via `seen_channel` + `saw_request` so the test can send DATA on it.
pub const LifecycleAgent = struct {
    ctrl: *MockAgent,
    alloc: Allocator,

    // OPENED reply contents.
    session_id: []const u8 = "sess-1",
    pid: i64 = 4242,
    /// Reported as the child's pty slave path in OPENED, alive ATTACHED, and ok
    /// RELAUNCHED (wp3). Null models an older/Windows agent that omits it.
    tty: ?[]const u8 = null,
    /// When true, each OPEN gets a fresh, unique session id (so N concurrent
    /// OPENs produce N distinct panes). The id buffers are owned by the agent and
    /// freed on `deinit` via `session_buf`.
    unique_sessions: bool = false,
    open_count: std.atomic.Value(u32) = .{ .raw = 0 },
    session_bufs: std.ArrayList([]u8) = .empty,

    // ATTACHED reply contents (only used when an ATTACH arrives).
    attach_status: protocol.Attached.AttachStatus = .alive,
    snapshot_at_offset: u64 = 0,
    /// true → the FIRST ATTACH reply sets `attached_elsewhere`. Nothing but this
    /// fake ever does (T703); it exists to pin what the client does with the
    /// field, not to model an agent.
    attached_elsewhere_first: bool = false,
    exit_code: ?i64 = null,
    /// Reported in ATTACHED (T12c): a dead session materialized from disk that
    /// can be respawned via RELAUNCH. Set alongside `attach_status = .dead`.
    attach_relaunchable: bool = false,
    /// When true the agent receives OPEN but NEVER replies OPENED (models a remote
    /// session whose command/cwd failed to spawn). Exercises the RPC timeout so a
    /// silent agent can't wedge the caller (the pane IO thread) forever.
    silent_open: bool = false,
    /// When set, an ATTACH is answered with `ATTACH_FAILED{reason}` on the
    /// CONTROL channel instead of an ATTACHED — the T657 refusal a real agent
    /// sends for a request it cannot answer at all.
    refuse_attach: ?[]const u8 = null,
    /// When true the agent receives ATTACH and NEVER replies (the pre-T657
    /// behavior for exactly that case). Exercises the fallback path an agent
    /// too old to advertise `attach_failed` still takes.
    silent_attach: bool = false,

    // GET_CWD reply contents. `cwd_reply == null` ⇒ reply CWD{ok=false}; else
    // reply CWD{ok=true, path}. When `silent_cwd` is true the agent receives
    // GET_CWD but never replies (exercises the queryCwd RPC timeout).
    // `cwd_found` is the CWD reply's existence signal (T06b): null models an
    // OLDER agent that predates the field.
    cwd_reply: ?[]const u8 = "/private/tmp",
    cwd_found: ?bool = null,
    silent_cwd: bool = false,

    // METRICS push contents. On `.metrics_sub` the agent pushes `metrics_push_count`
    // `.metrics` frames on the control channel (the first reporting `cpu_pct = 0`,
    // the rest a non-zero delta) so a subscriber can assert it receives decodable
    // `HostMetrics`. `.metrics_unsub` is recorded via `saw_metrics_unsub`.
    metrics_push_count: u32 = 2,
    saw_metrics_sub: std.atomic.Value(bool) = .{ .raw = false },
    saw_metrics_unsub: std.atomic.Value(bool) = .{ .raw = false },
    /// How many METRICS_SUB / METRICS_UNSUB frames arrived, and the interval the
    /// last METRICS_SUB asked for — the fan-out's wire-level evidence (T1632).
    metrics_sub_frames: std.atomic.Value(u32) = .{ .raw = 0 },
    metrics_unsub_frames: std.atomic.Value(u32) = .{ .raw = 0 },
    last_metrics_interval_ms: std.atomic.Value(u32) = .{ .raw = 0 },
    saw_proc_list: std.atomic.Value(bool) = .{ .raw = false },

    // RELAUNCH reply config (T12c). A RELAUNCH gets RELAUNCHED on the SAME
    // channel with these values; `saw_relaunch` records that one arrived and
    // `relaunch_channel` the channel it came in on (must equal the dead ATTACHED
    // channel the client re-uses).
    relaunch_ok: bool = true,
    relaunch_found: bool = true,
    relaunch_pid: i64 = 5555,
    saw_relaunch: std.atomic.Value(bool) = .{ .raw = false },
    // u128 has no x86_64 atomics; guarded by `seen_channel_mtx` like `seen_channel`.
    relaunch_channel: u128 = 0,

    // PROC_KILL / PROC_SPAWN reply config (inc 4+5). A PROC_KILL for `kill_fail_pid`
    // replies ok=false (models no-such-pid); any other pid succeeds. PROC_SPAWN
    // always replies ok=true with `spawn_pid`.
    saw_proc_kill: std.atomic.Value(bool) = .{ .raw = false },
    saw_proc_spawn: std.atomic.Value(bool) = .{ .raw = false },
    kill_fail_pid: i64 = -424242, // a sentinel no real test pid uses
    spawn_pid: i64 = 99001,

    // CLOSE_SESSION reply config (T96). A CLOSE_SESSION for `close_session_miss_id`
    // replies found=false/ok=false (models an unknown/stale id); any other id is
    // closed. `advertise_close_session = false` models an OLDER agent that never
    // announced the opcode, so the client refuses to send it. `silent_close_session`
    // models an agent that receives the request and never answers — the shape the
    // client saw for the whole life of the T96 defect.
    advertise_close_session: bool = true,
    /// T1506: also advertise `session_taken`, so a per-channel DETACHED means
    /// "this pane's session was taken". Off by default: an older agent.
    advertise_session_taken: bool = false,
    silent_close_session: bool = false,
    close_session_miss_id: []const u8 = "ffffffffffffffffffffffffffffffff",
    saw_close_session: std.atomic.Value(bool) = .{ .raw = false },

    // Observations (atomics / events so the test thread can read them safely).
    // The channel id is u128 and x86_64 has no 128-bit atomics, so it is
    // mutex-guarded instead (setSeenChannel/seenChannel).
    seen_channel_mtx: std.Thread.Mutex = .{},
    seen_channel: u128 = 0,
    saw_request: std.Thread.ResetEvent = .{},
    saw_close: std.atomic.Value(bool) = .{ .raw = false },
    saw_detach: std.atomic.Value(bool) = .{ .raw = false },
    close_detach_seen: std.Thread.ResetEvent = .{},
    attach_count: std.atomic.Value(u32) = .{ .raw = 0 },
    err: ?anyerror = null,

    pub fn run(self: *LifecycleAgent) void {
        self.body() catch |e| {
            self.err = e;
        };
    }

    fn setSeenChannel(self: *LifecycleAgent, ch: u128) void {
        self.seen_channel_mtx.lock();
        defer self.seen_channel_mtx.unlock();
        self.seen_channel = ch;
    }

    pub fn seenChannel(self: *LifecycleAgent) u128 {
        self.seen_channel_mtx.lock();
        defer self.seen_channel_mtx.unlock();
        return self.seen_channel;
    }

    fn setRelaunchChannel(self: *LifecycleAgent, ch: u128) void {
        self.seen_channel_mtx.lock();
        defer self.seen_channel_mtx.unlock();
        self.relaunch_channel = ch;
    }

    pub fn relaunchChannel(self: *LifecycleAgent) u128 {
        self.seen_channel_mtx.lock();
        defer self.seen_channel_mtx.unlock();
        return self.relaunch_channel;
    }

    pub fn body(self: *LifecycleAgent) !void {
        const caps = [_][]const u8{protocol.capability.close_session};
        const caps_taken = [_][]const u8{ protocol.capability.close_session, protocol.capability.session_taken };
        const taken_only = [_][]const u8{protocol.capability.session_taken};
        _ = try self.ctrl.handshakeCaps(if (self.advertise_session_taken)
            (if (self.advertise_close_session) &caps_taken else &taken_only)
        else if (self.advertise_close_session) &caps else &.{});
        while (true) {
            const frame = (try self.ctrl.nextFrame()) orelse return; // EOF: done
            switch (frame.type) {
                .open => {
                    self.setSeenChannel(frame.channel);
                    self.saw_request.set();
                    // Model a remote session that fails to spawn (bad command/cwd):
                    // the agent never sends OPENED. The client's OPEN RPC must time
                    // out rather than block forever.
                    if (self.silent_open) continue;
                    var sid = self.session_id;
                    if (self.unique_sessions) {
                        const n = self.open_count.fetchAdd(1, .monotonic);
                        const buf = try std.fmt.allocPrint(self.alloc, "sess-{d}", .{n});
                        try self.session_bufs.append(self.alloc, buf);
                        sid = buf;
                    }
                    try self.ctrl.sendJson(.opened, frame.channel, protocol.Opened{
                        .session_id = sid,
                        .pid = self.pid,
                        .tty = self.tty,
                    });
                },
                .attach => {
                    const n = self.attach_count.fetchAdd(1, .monotonic);
                    self.setSeenChannel(frame.channel);
                    self.saw_request.set();
                    if (self.silent_attach) continue;
                    if (self.refuse_attach) |reason| {
                        // On the CONTROL channel, as the real agent sends it:
                        // no session means no session channel.
                        try self.ctrl.sendJson(
                            .attach_failed,
                            protocol.control_channel,
                            protocol.AttachFailed{ .reason = reason, .detail = "why-it-said-no" },
                        );
                        continue;
                    }
                    // If configured, the FIRST attach reports attached_elsewhere.
                    // A real agent never does (T703) — see the field's comment.
                    const elsewhere = self.attached_elsewhere_first and n == 0;
                    try self.ctrl.sendJson(.attached, frame.channel, protocol.Attached{
                        .status = self.attach_status,
                        .rows = 24,
                        .cols = 80,
                        .cwd = "/home/me",
                        .title = "remote",
                        .snapshot_at_offset = self.snapshot_at_offset,
                        .exit_code = self.exit_code,
                        .attached_elsewhere = elsewhere,
                        .relaunchable = self.attach_relaunchable,
                        .pid = if (self.attach_status == .alive) self.pid else 0,
                        .tty = if (self.attach_status == .alive) self.tty else null,
                    });
                },
                .relaunch => {
                    // Reply RELAUNCHED on the SAME channel (the relaunchable path),
                    // as the real agent does when the tombstone is respawnable.
                    self.saw_relaunch.store(true, .monotonic);
                    self.setRelaunchChannel(frame.channel);
                    var parsed = protocol.parseJson(protocol.Relaunch, self.alloc, frame.payload) catch continue;
                    defer parsed.deinit();
                    const sid = parsed.value.session_id;
                    try self.ctrl.sendJson(.relaunched, frame.channel, protocol.Relaunched{
                        .session_id = sid,
                        .ok = self.relaunch_ok,
                        .pid = if (self.relaunch_ok) self.relaunch_pid else 0,
                        .found = self.relaunch_found,
                        .tty = if (self.relaunch_ok) self.tty else null,
                    });
                },
                .get_cwd => {
                    // Reply CWD on the SAME request channel (same-channel RPC).
                    if (self.silent_cwd) continue;
                    var parsed = protocol.parseJson(protocol.GetCwd, self.alloc, frame.payload) catch continue;
                    defer parsed.deinit();
                    const sid = parsed.value.session_id;
                    try self.ctrl.sendJson(.cwd, frame.channel, protocol.Cwd{
                        .session_id = sid,
                        .path = self.cwd_reply,
                        .ok = self.cwd_reply != null,
                        .found = self.cwd_found,
                    });
                },
                .close => {
                    self.saw_close.store(true, .monotonic);
                    self.close_detach_seen.set();
                },
                .close_session => {
                    // Reply CLOSE_SESSION_RESULT on the SAME request channel (T96),
                    // exactly as the agent's `handleCloseSession` does.
                    self.saw_close_session.store(true, .monotonic);
                    if (self.silent_close_session) continue;
                    var parsed = protocol.parseJson(protocol.CloseSession, self.alloc, frame.payload) catch continue;
                    defer parsed.deinit();
                    const sid = parsed.value.session_id;
                    const found = !std.mem.eql(u8, sid, self.close_session_miss_id);
                    try self.ctrl.sendJson(.close_session_result, frame.channel, protocol.CloseSessionResult{
                        .session_id = sid,
                        .ok = found,
                        .found = found,
                    });
                },
                .detach => {
                    self.saw_detach.store(true, .monotonic);
                    self.close_detach_seen.set();
                },
                .ping => {
                    var buf: [Heartbeat.encoded_len]u8 = undefined;
                    const hb = try Heartbeat.decode(frame.payload);
                    _ = hb.encodeInto(&buf);
                    try self.ctrl.sendFrame(.{
                        .type = .pong,
                        .channel = protocol.control_channel,
                        .seq = 0,
                        .payload = &buf,
                    });
                },
                .metrics_sub => {
                    self.saw_metrics_sub.store(true, .monotonic);
                    // Interval BEFORE the count: a test waits on the count and
                    // then reads the interval, so the reverse order races.
                    if (protocol.parseJson(protocol.MetricsSub, self.alloc, frame.payload)) |parsed| {
                        defer parsed.deinit();
                        self.last_metrics_interval_ms.store(parsed.value.interval_ms, .release);
                    } else |_| {}
                    _ = self.metrics_sub_frames.fetchAdd(1, .release);
                    // Push `metrics_push_count` metrics frames on the control
                    // channel (first cpu_pct=0, then a non-zero delta), as the real
                    // agent's per-connection push pump does.
                    var i: u32 = 0;
                    while (i < self.metrics_push_count) : (i += 1) {
                        const host: protocol.HostMetrics = .{
                            .cpu_pct = if (i == 0) 0 else 12.5,
                            .mem_used = 8 * 1024 * 1024 * 1024,
                            .mem_total = 16 * 1024 * 1024 * 1024,
                            .ncpu = 10,
                            .uptime_s = 3600,
                            .load1 = 1.5,
                        };
                        try self.ctrl.sendJson(.metrics, protocol.control_channel, protocol.Metrics{
                            .host = host,
                        });
                    }
                },
                .metrics_unsub => {
                    self.saw_metrics_unsub.store(true, .monotonic);
                    _ = self.metrics_unsub_frames.fetchAdd(1, .monotonic);
                },
                .proc_list => {
                    // Reply PROC_SNAPSHOT on the SAME request channel (same-channel
                    // RPC, like CWD). A small fixed table so the client can assert the
                    // owned deep copy round-trips + frees clean.
                    self.saw_proc_list.store(true, .monotonic);
                    const procs = [_]protocol.Proc{
                        .{ .pid = 1, .ppid = 0, .name = "init", .cpu_pct = 0, .mem_bytes = 1024 * 1024, .user = "root", .cmd = null },
                        .{ .pid = 4242, .ppid = 1, .name = "ghoztty-agent", .cpu_pct = 12.5, .mem_bytes = 8 * 1024 * 1024, .user = "me", .cmd = "ghoztty-agent --listen" },
                    };
                    try self.ctrl.sendJson(.proc_snapshot, frame.channel, protocol.ProcSnapshot{
                        .ok = true,
                        .host = .{ .cpu_pct = 7.5, .mem_used = 4 * 1024 * 1024 * 1024, .mem_total = 16 * 1024 * 1024 * 1024, .ncpu = 8 },
                        .procs = &procs,
                        .truncated = true,
                    });
                },
                .proc_kill => {
                    // Reply PROC_KILL_RESULT on the SAME request channel. A "magic"
                    // bogus pid models a failure (ok=false, error); anything else
                    // succeeds (echoing the requested pid).
                    self.saw_proc_kill.store(true, .monotonic);
                    var parsed = protocol.parseJson(protocol.ProcKill, self.alloc, frame.payload) catch continue;
                    defer parsed.deinit();
                    const pid = parsed.value.pid;
                    const ok = pid != self.kill_fail_pid;
                    try self.ctrl.sendJson(.proc_kill_result, frame.channel, protocol.ProcKillResult{
                        .pid = pid,
                        .ok = ok,
                        .@"error" = if (ok) null else "no such process",
                    });
                },
                .proc_spawn => {
                    // Reply PROC_SPAWN_RESULT on the request channel with a fixed
                    // synthetic pid.
                    self.saw_proc_spawn.store(true, .monotonic);
                    try self.ctrl.sendJson(.proc_spawn_result, frame.channel, protocol.ProcSpawnResult{
                        .ok = true,
                        .pid = self.spawn_pid,
                        .@"error" = null,
                    });
                },
                else => {},
            }
        }
    }
};

/// Shared scaffolding for the lifecycle tests: a control + data loopback, a
/// Connection (raw encoding, long heartbeat so it doesn't interfere), a started
/// lifecycle agent thread, and a separate data-stream MockAgent for DATA.
pub const LifecycleHarness = struct {
    alloc: Allocator,
    ctrl_lb: Loopback,
    data_lb: Loopback,
    conn: *Connection,
    ctrl_agent: MockAgent,
    data_agent: MockAgent,
    agent: LifecycleAgent,
    /// Null until `start` spawns the agent thread — so a `destroy` after a
    /// failed spawn joins nothing instead of joining an undefined handle
    /// (T536 audit).
    thread: ?std.Thread = null,

    pub fn create(alloc: Allocator) !*LifecycleHarness {
        return createWithTimeout(alloc, default_rpc_open_timeout_ns);
    }

    pub fn createWithTimeout(alloc: Allocator, rpc_timeout_ns: u64) !*LifecycleHarness {
        const h = try alloc.create(LifecycleHarness);
        h.* = .{
            .alloc = alloc,
            .ctrl_lb = Loopback.init(alloc),
            .data_lb = Loopback.init(alloc),
            .conn = undefined,
            .ctrl_agent = undefined,
            .data_agent = undefined,
            .agent = undefined,
        };
        h.conn = try Connection.createOpts(
            alloc,
            h.ctrl_lb.clientStream(),
            h.data_lb.clientStream(),
            .{ .transfer_encoding = .raw },
            .{
                .heartbeat_interval_ms = 100_000, // effectively never during a test
                .rpc_open_timeout_ns = rpc_timeout_ns,
            },
        );
        h.ctrl_agent = MockAgent.init(alloc, h.ctrl_lb.agentStream(), .raw);
        h.data_agent = MockAgent.init(alloc, h.data_lb.agentStream(), .raw);
        h.agent = .{ .ctrl = &h.ctrl_agent, .alloc = alloc };
        return h;
    }

    /// Configure the agent BEFORE calling `start` (the agent thread reads the
    /// config fields). Returns a pointer for in-place tweaks.
    pub fn configure(h: *LifecycleHarness) *LifecycleAgent {
        return &h.agent;
    }

    pub fn start(h: *LifecycleHarness) !void {
        // thread-stack-audit: test harness agent, test-only (T3075)
        h.thread = try std.Thread.spawn(.{}, LifecycleAgent.run, .{&h.agent});
        try h.conn.start();
        _ = try h.conn.waitHandshake();
    }

    pub fn destroy(h: *LifecycleHarness) void {
        h.conn.shutdown();
        if (h.thread) |t| t.join();
        for (h.agent.session_bufs.items) |b| h.alloc.free(b);
        h.agent.session_bufs.deinit(h.alloc);
        h.conn.destroy(h.alloc);
        h.ctrl_agent.deinit();
        h.data_agent.deinit();
        h.ctrl_lb.deinit();
        h.data_lb.deinit();
        h.alloc.destroy(h);
    }
};

// --- Shared transport-test helpers (moved here by T4471) ------------------

/// Runs a MockAgent's handshake on its own thread; records the encoding it saw.
pub const HandshakeAgentCtx = struct {
    agent: *MockAgent,
    saw_encoding: protocol.TransferEncoding = undefined,
    err: ?anyerror = null,
    pub fn run(self: *HandshakeAgentCtx) void {
        self.saw_encoding = self.agent.handshake() catch |e| {
            self.err = e;
            return;
        };
    }
};

/// Send a DATA frame on the agent's data stream.
pub fn agentSendData(agent: *MockAgent, channel: u128, byte_offset: u64, bytes: []const u8) !void {
    try agentSendDataFramed(agent, .data, channel, byte_offset, bytes);
}

/// An injected repaint (`DATA_REPAINT`, 0x15 — T739). Same payload as DATA.
pub fn agentSendRepaint(agent: *MockAgent, channel: u128, byte_offset: u64, bytes: []const u8) !void {
    try agentSendDataFramed(agent, .data_repaint, channel, byte_offset, bytes);
}

pub fn agentSendDataFramed(
    agent: *MockAgent,
    ftype: protocol.FrameType,
    channel: u128,
    byte_offset: u64,
    bytes: []const u8,
) !void {
    const payload = try agent.alloc.alloc(u8, protocol.DataPayload.encodedLen(bytes.len));
    defer agent.alloc.free(payload);
    const dp: protocol.DataPayload = .{ .byte_offset = byte_offset, .bytes = bytes };
    _ = dp.encodeInto(payload);
    try agent.sendFrame(.{ .type = ftype, .channel = channel, .seq = 0, .payload = payload });
}

/// Drain a channel's ring until `want` bytes have been collected into `out`.
pub fn drainChannel(ch: *ring.Channel, out: *std.ArrayList(u8), alloc: Allocator, want: usize) !void {
    var dst: [256]u8 = undefined;
    var deadline = test_util.Deadline.start("the channel ring to hand over the bytes the test asked to drain");
    while (out.items.len < want) {
        const r = ch.pop(&dst);
        if (r.read == 0) {
            deadline.yield() catch {
                // Say what was actually collected: a bare `error.Timeout` out
                // of a drain names neither the channel nor how far it got.
                std.debug.print(
                    "\ndrainChannel: {d}ms budget spent with {d} of {d} byte(s): \"{s}\"\n",
                    .{ test_util.liveness_ns / std.time.ns_per_ms, out.items.len, want, out.items },
                );
                return error.Timeout;
            };
            continue;
        }
        try out.appendSlice(alloc, dst[0..r.read]);
    }
}

/// Wait until `cond()` is true or the wall-clock budget is spent (no fixed
/// sleeps — the agent thread makes progress on its own). The budget is a
/// deadline rather than a spin count for the reason in `test_util.Deadline`
/// (T472, hoisted by T831).
pub fn spinUntil(comptime ctx_t: type, ctx: *ctx_t, cond: *const fn (*ctx_t) bool) !void {
    var deadline = test_util.Deadline.start("the condition a heartbeat/link-state test is spinning on");
    while (!cond(ctx)) try deadline.yield();
}
