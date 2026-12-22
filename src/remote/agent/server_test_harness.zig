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

const Allocator = server_owner.Allocator;
const Clock = server_owner.Clock;
const Server = server_owner.Server;
const Spawner = server_owner.Spawner;
const Stream = server_owner.Stream;
const read_buf_size = server_owner.read_buf_size;
const testing = server_owner.testing;

pub const all_encodings = [_]protocol.TransferEncoding{ .raw, .cobs, .base64 };

/// Wall-clock waiter for cross-thread effects (T346) — see test_util.zig.
pub const waitUntil = @import("test_util.zig").waitUntil;

// --- ByteFifo: thread-safe blocking byte pipe (mirrors connection.zig) --------

pub const ByteFifo = struct {
    mutex: std.Thread.Mutex = .{},
    cond: std.Thread.Condition = .{},
    buf: std.ArrayList(u8) = .empty,
    head: usize = 0,
    closed: bool = false,
    /// When set, `read` on an empty fifo gives up after this long with
    /// `error.LoopbackReadTimeout` instead of blocking forever. A liveness
    /// bound like `waitUntil`'s (T346), not a performance assertion: generous
    /// enough that a loaded box cannot spend it, so it only fires when the
    /// awaited bytes NEVER come — the T258 hang, where a test wedged ~11 min
    /// in this wait with no failure text. Left null on the agent-side
    /// direction, where idling between frames is the normal state.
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
        if (avail.len == 0) return 0;
        const n = @min(avail.len, dst.len);
        @memcpy(dst[0..n], avail[0..n]);
        self.head += n;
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

// --- Loopback: client Stream + agent Stream over two ByteFifos ----------------

pub const Loopback = struct {
    client_to_agent: ByteFifo,
    agent_to_client: ByteFifo,

    /// Liveness bound for the CLIENT-read direction (agent → client). Every
    /// test wait for a frame — handshake reply, `waitControl`, `nextData` —
    /// funnels through this one read, so bounding it means a frame that never
    /// arrives fails the waiting test red instead of wedging the whole lane
    /// (T258: ~11 minutes of flat CPU, killed by hand, no failure text). The
    /// agent-side direction stays unbounded: a server idling between client
    /// frames is the normal state, and close() wakes it at teardown.
    /// 60s to match `waitUntil`'s bound: a box loaded enough to spend 10s of
    /// one liveness bound (T183) gets the same margin on this one.
    pub const client_read_deadline_ns: u64 = 60 * std.time.ns_per_s;

    pub fn init(alloc: Allocator) Loopback {
        var lb: Loopback = .{
            .client_to_agent = ByteFifo.init(alloc),
            .agent_to_client = ByteFifo.init(alloc),
        };
        lb.agent_to_client.read_deadline_ns = client_read_deadline_ns;
        return lb;
    }
    pub fn deinit(self: *Loopback) void {
        self.client_to_agent.deinit();
        self.agent_to_client.deinit();
    }
    /// The agent's view: writes → agent_to_client, reads ← client_to_agent.
    fn agentStream(self: *Loopback) Stream {
        return .{ .ctx = self, .vtable = &agent_vtable };
    }
    /// The client's view: writes → client_to_agent, reads ← agent_to_client.
    fn clientStream(self: *Loopback) Stream {
        return .{ .ctx = self, .vtable = &client_vtable };
    }
    const agent_vtable: Stream.VTable = .{ .read = agentRead, .write = agentWrite, .close = closeBoth };
    const client_vtable: Stream.VTable = .{ .read = clientRead, .write = clientWrite, .close = closeBoth };
    fn agentRead(ctx: *anyopaque, buf: []u8) anyerror!usize {
        const self: *Loopback = @ptrCast(@alignCast(ctx));
        return self.client_to_agent.read(buf);
    }
    fn agentWrite(ctx: *anyopaque, bytes: []const u8) anyerror!usize {
        const self: *Loopback = @ptrCast(@alignCast(ctx));
        return self.agent_to_client.write(bytes);
    }
    fn clientRead(ctx: *anyopaque, buf: []u8) anyerror!usize {
        const self: *Loopback = @ptrCast(@alignCast(ctx));
        return self.agent_to_client.read(buf);
    }
    fn clientWrite(ctx: *anyopaque, bytes: []const u8) anyerror!usize {
        const self: *Loopback = @ptrCast(@alignCast(ctx));
        return self.client_to_agent.write(bytes);
    }
    fn closeBoth(ctx: *anyopaque) void {
        const self: *Loopback = @ptrCast(@alignCast(ctx));
        self.client_to_agent.close();
        self.agent_to_client.close();
    }
};

test "ByteFifo: a deadlined read fails cleanly instead of wedging" {
    // The T258 hang: a test whose expected frame never arrives used to block
    // forever in ByteFifo.read's untimed cond.wait — 11 minutes of flat CPU
    // with no failure text until something killed the lane. A bounded read
    // turns that wedge into a red assert that names the waiting test.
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

// --- A fixed test clock -------------------------------------------------------

pub const TestClock = struct {
    ms: i64 = 0,
    pub fn clock(self: *TestClock) Clock {
        return .{ .ctx = self, .nowFn = now };
    }
    pub fn now(ctx: *anyopaque) i64 {
        const self: *TestClock = @ptrCast(@alignCast(ctx));
        return self.ms;
    }
};

// --- Fake child + spawner -----------------------------------------------------

/// A buffer-backed fake child. Keystrokes land in `input`. Output is delivered to
/// the server out-of-band by the test (calling `server.onChildOutput`), so the
/// child itself only sinks input and records control ops. `exit_code` is set by
/// the test to simulate the process exiting; `tryWait` then returns it.
pub const FakeChild = struct {
    input: std.ArrayList(u8) = .empty,
    /// Written by the server's control thread (`rz`/`sg`), read by the test
    /// thread — both only under `mutex` (the accessors below). `last_signal`
    /// is an OWNED copy: the vtable hands `sg` a slice into the control frame
    /// being parsed, whose lifetime ends with the handler.
    last_resize: ?[4]u16 = null,
    last_signal: ?[]u8 = null,
    exit_code: ?i64 = null,
    terminated: bool = false,
    /// When set, `queryCwd` returns a copy of this (models the OS cwd read). When
    /// null the vtable's `queryCwd` is still wired but returns null (query failed).
    fake_cwd: ?[]const u8 = null,
    /// When nonzero, `queryForegroundPid` reports this (models `tcgetpgrp` on the
    /// pty master, wp3). Zero → null (Windows / query failed / no fg tracking).
    fake_fg_pid: i64 = 0,
    /// When set, the reported exit was the child's HOST dying (`VTable.lost`,
    /// T1771/T1793) rather than the shell's own.
    fake_lost: bool = false,
    /// Optional write gate (wedge test): when both are set, `write` signals
    /// `gate_entered` and then BLOCKS on `gate_release` before sinking the bytes —
    /// modeling a stalled ConPTY input pipe whose `WriteFile` never returns. Lets a
    /// test observe whether the agent holds the global store lock across a blocked
    /// child write. Null in every other test (no behavior change).
    gate_entered: ?*std.Thread.ResetEvent = null,
    gate_release: ?*std.Thread.ResetEvent = null,
    /// Optional terminate gate (T326): when both are set, `terminate` signals
    /// `term_gate_entered` and then BLOCKS on `term_gate_release` before marking
    /// the child terminated — modeling a slow child teardown (a real process
    /// kill plus persistence can take seconds). Lets a test assert that an RPC
    /// reply is NOT gated on the teardown. Null in every other test.
    term_gate_entered: ?*std.Thread.ResetEvent = null,
    term_gate_release: ?*std.Thread.ResetEvent = null,
    mutex: std.Thread.Mutex = .{},
    alloc: Allocator,

    pub fn child(self: *FakeChild) session.Child {
        return .{ .ctx = self, .vtable = &vtable };
    }
    pub const vtable: session.Child.VTable = .{
        .write = wr,
        .resize = rz,
        .signal = sg,
        .tryWait = tw,
        .terminate = tm,
        .queryCwd = qcwd,
        .queryForegroundPid = qfg,
        .lost = lst,
    };
    fn lst(ctx: *anyopaque) bool {
        const self: *FakeChild = @ptrCast(@alignCast(ctx));
        self.mutex.lock();
        defer self.mutex.unlock();
        return self.fake_lost;
    }
    fn qcwd(ctx: *anyopaque, alloc: Allocator) ?[]u8 {
        const self: *FakeChild = @ptrCast(@alignCast(ctx));
        const c = self.fake_cwd orelse return null;
        return alloc.dupe(u8, c) catch null;
    }
    fn qfg(ctx: *anyopaque) ?i64 {
        const self: *FakeChild = @ptrCast(@alignCast(ctx));
        self.mutex.lock();
        defer self.mutex.unlock();
        if (self.fake_fg_pid == 0) return null;
        return self.fake_fg_pid;
    }
    fn wr(ctx: *anyopaque, bytes: []const u8) anyerror!usize {
        const self: *FakeChild = @ptrCast(@alignCast(ctx));
        // Optional wedge gate: announce we're inside the write, then block until
        // the test releases us (models a stalled ConPTY input pipe).
        if (self.gate_entered) |e| e.set();
        if (self.gate_release) |r| r.wait();
        self.mutex.lock();
        defer self.mutex.unlock();
        try self.input.appendSlice(self.alloc, bytes);
        return bytes.len;
    }
    fn rz(ctx: *anyopaque, rows: u16, cols: u16, px_w: u16, px_h: u16) anyerror!void {
        const self: *FakeChild = @ptrCast(@alignCast(ctx));
        self.mutex.lock();
        defer self.mutex.unlock();
        self.last_resize = .{ rows, cols, px_w, px_h };
    }
    fn sg(ctx: *anyopaque, name: []const u8) anyerror!void {
        const self: *FakeChild = @ptrCast(@alignCast(ctx));
        const copy = try self.alloc.dupe(u8, name);
        self.mutex.lock();
        defer self.mutex.unlock();
        if (self.last_signal) |s| self.alloc.free(s);
        self.last_signal = copy;
    }
    fn tw(ctx: *anyopaque) ?i64 {
        const self: *FakeChild = @ptrCast(@alignCast(ctx));
        self.mutex.lock();
        defer self.mutex.unlock();
        return self.exit_code;
    }
    fn tm(ctx: *anyopaque) void {
        const self: *FakeChild = @ptrCast(@alignCast(ctx));
        // Optional teardown gate: announce we're inside terminate, then block
        // until the test releases us (models a slow child teardown).
        if (self.term_gate_entered) |e| e.set();
        if (self.term_gate_release) |r| r.wait();
        // Under the mutex like `tw`/`setExit`: `terminate` runs on whichever
        // thread handled CLOSE, while the test thread reads the flag.
        self.mutex.lock();
        defer self.mutex.unlock();
        self.terminated = true;
    }

    /// Read `terminated` under the mutex. Tests must use this rather than
    /// touching the field: the writer is a different thread.
    pub fn wasTerminated(self: *FakeChild) bool {
        self.mutex.lock();
        defer self.mutex.unlock();
        return self.terminated;
    }

    /// Wait (wall-clock bounded) until the child has been terminated.
    ///
    /// The reason this exists rather than tests asserting straight after the
    /// session disappears from the store: `handleClose` is deliberately
    /// two-phase — it UNLINKS under the store lock and terminates the child
    /// OUTSIDE it, because `terminate` joins the pty reader whose sink takes
    /// that same lock. So "the session is gone" becomes true STRICTLY BEFORE
    /// "the child was terminated", and a test that waits for the first and
    /// asserts the second fails whenever it wins that gap (~1 run in 8 here).
    /// The product ordering is correct; the tests were watching the wrong edge.
    pub fn waitTerminated(self: *FakeChild) bool {
        return waitUntil("the child to be terminated", wasTerminated, .{self});
    }
    pub fn inputCopy(self: *FakeChild, alloc: Allocator) ![]u8 {
        self.mutex.lock();
        defer self.mutex.unlock();
        return alloc.dupe(u8, self.input.items);
    }
    /// Read `last_resize` under the mutex (the writer is the control thread).
    pub fn lastResize(self: *FakeChild) ?[4]u16 {
        self.mutex.lock();
        defer self.mutex.unlock();
        return self.last_resize;
    }
    /// Whether the recorded signal equals `want`, under the mutex.
    pub fn lastSignalIs(self: *FakeChild, want: []const u8) bool {
        self.mutex.lock();
        defer self.mutex.unlock();
        const s = self.last_signal orelse return false;
        return std.mem.eql(u8, s, want);
    }
    pub fn setExit(self: *FakeChild, code: i64) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        self.exit_code = code;
    }
    pub fn deinit(self: *FakeChild) void {
        if (self.last_signal) |s| self.alloc.free(s);
        self.input.deinit(self.alloc);
    }
};

/// A spawner that hands out pre-created FakeChildren in order. Lets the test keep
/// direct handles to each child for assertions/output feeding.
pub const FakeSpawner = struct {
    children: []*FakeChild,
    next: usize = 0,
    pid_base: i64 = 1000,
    /// Reported as `Result.tty` (wp3) — the fake analogue of the real spawner's
    /// pty-slave path. Null models a Windows/no-tty spawn.
    tty: ?[]const u8 = null,

    /// Captured from the LAST spawn's OPEN (owned fixed-buffer copies — the
    /// OPEN's memory is freed when the handler returns), so relaunch-fidelity
    /// tests (wp3) can assert the viewer-sent env/TERM reached the respawn.
    last_env_count: usize = 0,
    last_env_key_buf: [64]u8 = undefined,
    last_env_key_len: usize = 0,
    last_env_val_buf: [64]u8 = undefined,
    last_env_val_len: usize = 0,
    last_term_buf: [32]u8 = undefined,
    last_term_len: usize = 0,
    /// The LAST spawn's `OPEN.cwd` (T132): null when the OPEN carried none, so a
    /// test can tell "spawned in the recorded directory" from "spawned wherever
    /// the agent happened to be".
    last_cwd_buf: [128]u8 = undefined,
    last_cwd_len: ?usize = null,
    /// The LAST spawn's `OPEN.command` (T1793): null for a plain shell, so a
    /// test can tell a fresh shell from a re-run of the recorded command.
    last_command_buf: [128]u8 = undefined,
    last_command_len: ?usize = null,

    pub fn lastCommand(self: *const FakeSpawner) ?[]const u8 {
        const len = self.last_command_len orelse return null;
        return self.last_command_buf[0..len];
    }

    pub fn lastCwd(self: *const FakeSpawner) ?[]const u8 {
        const len = self.last_cwd_len orelse return null;
        return self.last_cwd_buf[0..len];
    }

    pub fn lastEnvKey(self: *const FakeSpawner) []const u8 {
        return self.last_env_key_buf[0..self.last_env_key_len];
    }
    pub fn lastEnvValue(self: *const FakeSpawner) []const u8 {
        return self.last_env_val_buf[0..self.last_env_val_len];
    }
    pub fn lastTerm(self: *const FakeSpawner) []const u8 {
        return self.last_term_buf[0..self.last_term_len];
    }

    pub fn spawner(self: *FakeSpawner) Spawner {
        return .{ .ctx = self, .spawnFn = spawn, .spawnDetachedFn = spawnDetached };
    }
    pub fn spawn(ctx: *anyopaque, open: protocol.Open) anyerror!Spawner.Result {
        const self: *FakeSpawner = @ptrCast(@alignCast(ctx));
        if (self.next >= self.children.len) return error.NoMoreChildren;
        self.last_env_count = open.env.len;
        if (open.env.len > 0) {
            self.last_env_key_len = @min(open.env[0].key.len, self.last_env_key_buf.len);
            @memcpy(self.last_env_key_buf[0..self.last_env_key_len], open.env[0].key[0..self.last_env_key_len]);
            self.last_env_val_len = @min(open.env[0].value.len, self.last_env_val_buf.len);
            @memcpy(self.last_env_val_buf[0..self.last_env_val_len], open.env[0].value[0..self.last_env_val_len]);
        }
        self.last_term_len = @min(open.term.len, self.last_term_buf.len);
        @memcpy(self.last_term_buf[0..self.last_term_len], open.term[0..self.last_term_len]);
        if (open.cwd) |c| {
            const n = @min(c.len, self.last_cwd_buf.len);
            @memcpy(self.last_cwd_buf[0..n], c[0..n]);
            self.last_cwd_len = n;
        } else self.last_cwd_len = null;
        if (open.command) |c| {
            const n = @min(c.len, self.last_command_buf.len);
            @memcpy(self.last_command_buf[0..n], c[0..n]);
            self.last_command_len = n;
        } else self.last_command_len = null;
        const fc = self.children[self.next];
        self.next += 1;
        return .{ .child = fc.child(), .pid = self.pid_base + @as(i64, @intCast(self.next)), .tty = self.tty };
    }
    /// REAL detached spawn so the `PROC_SPAWN`→`PROC_KILL` round-trip test
    /// exercises a genuine OS process. Uses `std.process.Child` directly (std-only,
    /// so this stays out of `CommandCore` and keeps `server.zig`'s graph importable
    /// by the client transport — the real agent injects `proc_spawn.spawnDetached`
    /// via `pty_child`). POSIX-only (the agent tests skip on Windows).
    fn spawnDetached(_: *anyopaque, cmd: []const u8, cwd: ?[]const u8) Spawner.SpawnResult {
        if (builtin.os.tag == .windows) return .{ .ok = false, .@"error" = "unsupported in test" };
        var child = std.process.Child.init(&.{ "/bin/sh", "-lc", cmd }, std.heap.page_allocator);
        child.cwd = cwd;
        child.stdin_behavior = .Ignore;
        child.stdout_behavior = .Ignore;
        child.stderr_behavior = .Ignore;
        child.spawn() catch |err| return .{ .ok = false, .@"error" = @errorName(err) };
        return .{ .ok = true, .pid = @intCast(child.id) };
    }
};

// --- MockClient: drives the agent over the loopback ---------------------------

/// A minimal client: handshakes, sends control/data frames, and reads/decodes the
/// agent's frames. Single-threaded with blocking reads — the test sequences it.
pub const MockClient = struct {
    control: Stream,
    data: Stream,
    encoding: protocol.TransferEncoding,
    ctrl_reader: protocol.Reader,
    data_reader: protocol.Reader,
    scratch: [read_buf_size]u8 = undefined,
    alloc: Allocator,

    pub fn init(alloc: Allocator, control: Stream, data: Stream, enc: protocol.TransferEncoding) MockClient {
        return .{
            .control = control,
            .data = data,
            .encoding = enc,
            .ctrl_reader = protocol.Reader.init(alloc, enc),
            .data_reader = protocol.Reader.init(alloc, enc),
            .alloc = alloc,
        };
    }
    pub fn deinit(self: *MockClient) void {
        self.ctrl_reader.deinit();
        self.data_reader.deinit();
    }

    fn sendFrameOn(self: *MockClient, stream: Stream, frame: protocol.Frame) !void {
        var wire: std.ArrayList(u8) = .empty;
        defer wire.deinit(self.alloc);
        try protocol.writeFrame(self.alloc, self.encoding, frame, &wire);
        try stream.writeAll(wire.items);
    }
    pub fn sendControlJson(self: *MockClient, ftype: protocol.FrameType, channel: u128, value: anytype) !void {
        const json = try protocol.encodeJson(self.alloc, value);
        defer self.alloc.free(json);
        try self.sendFrameOn(self.control, .{ .type = ftype, .channel = channel, .seq = 0, .payload = json });
    }
    pub fn sendControlRaw(self: *MockClient, ftype: protocol.FrameType, channel: u128, payload: []const u8) !void {
        try self.sendFrameOn(self.control, .{ .type = ftype, .channel = channel, .seq = 0, .payload = payload });
    }
    pub fn sendDataInput(self: *MockClient, channel: u128, byte_offset: u64, bytes: []const u8) !void {
        const payload = try self.alloc.alloc(u8, protocol.DataPayload.encodedLen(bytes.len));
        defer self.alloc.free(payload);
        const dp: protocol.DataPayload = .{ .byte_offset = byte_offset, .bytes = bytes };
        _ = dp.encodeInto(payload);
        try self.sendFrameOn(self.data, .{ .type = .data, .channel = channel, .seq = 0, .payload = payload });
    }

    /// Read one control frame (blocking). null on EOF. Payload borrows the reader.
    pub fn nextControl(self: *MockClient) !?protocol.Frame {
        return self.nextOn(self.control, &self.ctrl_reader);
    }
    pub fn nextData(self: *MockClient) !?protocol.Frame {
        return self.nextOn(self.data, &self.data_reader);
    }
    fn nextOn(self: *MockClient, stream: Stream, reader: *protocol.Reader) !?protocol.Frame {
        while (true) {
            if (try reader.next()) |f| return f;
            const n = try stream.read(&self.scratch);
            if (n == 0) return null;
            try reader.push(self.scratch[0..n]);
        }
    }

    /// Send the client HELLO and consume the agent's HELLO reply.
    pub fn handshake(self: *MockClient) !void {
        // Advertise the app-side capabilities so capability negotiation (e.g.
        // close_session) reflects a modern peer, like the real Connection client.
        const caps = [_][]const u8{protocol.capability.close_session};
        try self.handshakeCaps(&caps);
    }
    /// HELLO with an explicit capability set (for negotiation tests, e.g.
    /// advertising — or withholding — `grid_snapshot`).
    pub fn handshakeCaps(self: *MockClient, caps: []const []const u8) !void {
        const hello: protocol.Hello = .{ .transfer_encoding = self.encoding, .capabilities = caps };
        const json = try hello.encode(self.alloc);
        defer self.alloc.free(json);
        try self.sendFrameOn(self.control, .{
            .type = .hello,
            .channel = protocol.control_channel,
            .seq = 0,
            .payload = json,
        });
        const reply = (try self.nextControl()) orelse return error.NoAgentHello;
        try testing.expectEqual(protocol.FrameType.hello, reply.type);
    }

    /// Skip control frames until one of `want` type; returns it.
    pub fn waitControl(self: *MockClient, want: protocol.FrameType) !protocol.Frame {
        while (true) {
            const f = (try self.nextControl()) orelse return error.Eof;
            if (f.type == want) return f;
        }
    }
};

/// Build a server + a mock client wired over two loopbacks, all on `enc`. Owns a
/// daemon-scoped `SessionStore` (shared registry), mirroring production: the store
/// outlives the Server, so tests reach the table via `h.server.store.{mutex,table}`.
pub const Harness = struct {
    alloc: Allocator,
    ctrl_lb: *Loopback,
    data_lb: *Loopback,
    store: *session.SessionStore,
    server: *Server,
    client: MockClient,
    clock: *TestClock,
    spawner: *FakeSpawner,

    pub fn init(
        alloc: Allocator,
        enc: protocol.TransferEncoding,
        clock: *TestClock,
        spawner: *FakeSpawner,
        ring_bytes: usize,
        rng: std.Random,
    ) !Harness {
        return initData(alloc, enc, clock, spawner, ring_bytes, rng, null);
    }

    /// `init`, with the DATA stream replaced by a caller-owned pair (`agent`
    /// end for the server, `client` end for the mock client) — a real
    /// transport whose writes can block, which the loopback never does
    /// (T3108). The caller closes the client end; the server closes its own.
    pub fn initData(
        alloc: Allocator,
        enc: protocol.TransferEncoding,
        clock: *TestClock,
        spawner: *FakeSpawner,
        ring_bytes: usize,
        rng: std.Random,
        data: ?struct { agent: Stream, client: Stream },
    ) !Harness {
        const ctrl_lb = try alloc.create(Loopback);
        ctrl_lb.* = Loopback.init(alloc);
        const data_lb = try alloc.create(Loopback);
        data_lb.* = Loopback.init(alloc);

        const store = try alloc.create(session.SessionStore);
        // No reaper thread in tests (deterministic): idle reaping is invoked
        // explicitly via `store.reapIdle()` where a test wants it. A huge TTL keeps
        // sessions from ever idling out under the fixed test clock.
        store.* = session.SessionStore.init(alloc, rng, clock, TestClock.now, std.math.maxInt(i64));

        const server = try Server.create(
            alloc,
            ctrl_lb.agentStream(),
            if (data) |d| d.agent else data_lb.agentStream(),
            spawner.spawner(),
            store,
            .{
                .encoding = enc,
                .ring_bytes = ring_bytes,
                .clock = clock.clock(),
            },
        );
        const client = MockClient.init(
            alloc,
            ctrl_lb.clientStream(),
            if (data) |d| d.client else data_lb.clientStream(),
            enc,
        );
        return .{
            .alloc = alloc,
            .ctrl_lb = ctrl_lb,
            .data_lb = data_lb,
            .store = store,
            .server = server,
            .client = client,
            .clock = clock,
            .spawner = spawner,
        };
    }

    pub fn deinit(self: *Harness) void {
        self.server.shutdown();
        self.client.deinit();
        self.server.destroy(self.alloc);
        self.store.deinit();
        self.alloc.destroy(self.store);
        self.ctrl_lb.deinit();
        self.data_lb.deinit();
        self.alloc.destroy(self.ctrl_lb);
        self.alloc.destroy(self.data_lb);
    }
};

/// Read `OPENED` and return (session_id_copy, channel). The OPENED frame's channel
/// IS the session's data channel (the agent sends OPENED on it).
pub fn doOpen(h: *Harness, open: protocol.Open) !struct { id: [32]u8, channel: u128 } {
    try h.client.sendControlJson(.open, protocol.control_channel, open);
    const f = try h.client.waitControl(.opened);
    var parsed = try protocol.parseJson(protocol.Opened, h.alloc, f.payload);
    defer parsed.deinit();
    try testing.expectEqual(@as(usize, 32), parsed.value.session_id.len);
    var id: [32]u8 = undefined;
    @memcpy(&id, parsed.value.session_id[0..32]);
    return .{ .id = id, .channel = f.channel };
}

/// Consume live DATA frames until `want` bytes of `channel`'s stream have
/// arrived, asserting the offsets stay contiguous from `from`. Returns the
/// concatenation (caller frees).
///
/// Tests used to read ONE frame per `onChildOutput` call, which stopped being
/// true at T1464: the writer coalesces a backlog, so two chunks fed
/// back-to-back arrive as two frames or as one, depending on whether the writer
/// thread happened to drain in between. That is the writer's timing, not the
/// protocol's promise - what the wire guarantees is that every byte arrives
/// exactly once, in order, at a contiguous offset. This checks that, and
/// `coalesceRun`'s own unit tests pin the merge rules deterministically.
pub fn drainLiveData(
    client: *MockClient,
    alloc: Allocator,
    channel: u128,
    from: u64,
    want: usize,
) !std.ArrayList(u8) {
    var acc: std.ArrayList(u8) = .empty;
    errdefer acc.deinit(alloc);
    var next = from;
    while (acc.items.len < want) {
        const f = (try client.nextData()) orelse return error.NoData;
        try testing.expectEqual(channel, f.channel);
        const dp = try protocol.DataPayload.decode(f.payload);
        try testing.expectEqual(next, dp.byte_offset);
        try acc.appendSlice(alloc, dp.bytes);
        next += dp.bytes.len;
    }
    return acc;
}

/// What a post-ATTACH drain saw: the offset the first frame was anchored at,
/// A second connection (Server + client + loopbacks) over an EXISTING shared store,
/// modeling a reconnect. The store/spawner/clock are owned by the first Harness.
pub const ReConn = struct {
    alloc: Allocator,
    ctrl_lb: *Loopback,
    data_lb: *Loopback,
    server: *Server,
    client: MockClient,

    pub fn init(h: *Harness, enc: protocol.TransferEncoding) !ReConn {
        const alloc = h.alloc;
        const ctrl_lb = try alloc.create(Loopback);
        ctrl_lb.* = Loopback.init(alloc);
        const data_lb = try alloc.create(Loopback);
        data_lb.* = Loopback.init(alloc);
        const server = try Server.create(
            alloc,
            ctrl_lb.agentStream(),
            data_lb.agentStream(),
            h.spawner.spawner(),
            h.store,
            .{ .encoding = enc, .ring_bytes = 4096, .clock = h.clock.clock() },
        );
        const client = MockClient.init(alloc, ctrl_lb.clientStream(), data_lb.clientStream(), enc);
        return .{ .alloc = alloc, .ctrl_lb = ctrl_lb, .data_lb = data_lb, .server = server, .client = client };
    }
    pub fn deinit(self: *ReConn) void {
        self.server.shutdown();
        self.client.deinit();
        self.server.destroy(self.alloc);
        self.ctrl_lb.deinit();
        self.data_lb.deinit();
        self.alloc.destroy(self.ctrl_lb);
        self.alloc.destroy(self.data_lb);
    }
};
