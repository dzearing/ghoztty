//! Agent-side lane multiplexer (WP2, §4.3) — folds the two logical lanes the
//! `Server` wants (control + data, each a `server.Stream`) onto a SINGLE underlying
//! byte transport (`server.Stream`). It is the symmetric mirror of the client's
//! `client_mux.ClientMux` and the exact generalization of what `main.zig`'s old
//! `StdioMux` did over stdin/stdout.
//!
//! ## Why generalized
//! The original `StdioMux` was hard-wired to `std.fs.File` stdin/stdout. The ssh
//! transport uses that (one stdin/stdout pipe pair per `ssh -- ghoztty-agent`). The
//! TCP daemon needs the SAME demux/serialize logic over a socket instead. So the
//! transport is now any `server.Stream`: a `StdioStream` adapter preserves the
//! stdio path; a `socket_stream.SocketStream.serverStream()` provides the TCP path.
//!
//! ## Demux rule (must match the client's `ClientMux` byte-for-byte, §4.3)
//!   - **Inbound** (`pumpInput`): read the transport, parse whole frames with a
//!     `protocol.Reader`, re-encode each frame to its wire bytes, push into the
//!     control or data fifo by frame TYPE — `protocol.onDataLane` → data fifo,
//!     everything else → control fifo. Each lane's `read` drains its own fifo.
//!   - **Outbound** (`underlyingWrite`): writes from EITHER lane serialize onto the
//!     single transport under one `out_mutex`, so a frame is never interleaved.
//!   - **Lifecycle**: closing either lane (or EOF) closes the transport and EOFs
//!     both fifos so the `Server`'s two reader threads unblock.
//!
//! ## Why the data lane keeps its fifo and its own reader thread (T3158)
//! The app-side mirror hands data frames from its pump straight to the pane
//! (T3016), because there the delivery is a non-blocking ring write. HERE the
//! data handler (`Server.handleInboundData`) is a blocking PTY/ConPTY input
//! write that can stall indefinitely when a child is not reading its input. Run
//! from the pump, one such child would stop every control frame behind it —
//! pings, resizes, closes, detaches — for every session on the connection, and
//! the app would declare the link dead. The data fifo is what lets the pump keep
//! reading while a lane consumer is stuck, so it stays; the re-encode and second
//! parse it costs are on the low-volume (keystrokes and pastes) direction. What
//! T3158 did change: a drained fifo, and the pump's re-encode buffer, give a
//! burst's memory back instead of holding it for the connection's life.

const std = @import("std");
const Allocator = std.mem.Allocator;
const protocol = @import("../protocol.zig");
const server = @import("server.zig");

const Stream = server.Stream;

/// Scratch read buffer for the inbound pump. 64 KiB matches the client mux.
const read_buf_size: usize = 64 * 1024;

/// Multiplexes the control + data lanes onto a single underlying `server.Stream`.
pub const Mux = struct {
    alloc: Allocator,
    encoding: protocol.TransferEncoding,
    /// The single underlying transport (stdio adapter or socket). The mux drives
    /// `read`/`writeAll`/`close` on it. Ownership of any backing fd is the caller's
    /// concern; `close` here calls `transport.close()`.
    transport: Stream,

    out_mutex: std.Thread.Mutex = .{},

    control_fifo: Fifo,
    data_fifo: Fifo,

    closed: std.atomic.Value(bool) = .{ .raw = false },

    pub fn create(
        alloc: Allocator,
        transport: Stream,
        encoding: protocol.TransferEncoding,
    ) !*Mux {
        const self = try alloc.create(Mux);
        self.* = .{
            .alloc = alloc,
            .encoding = encoding,
            .transport = transport,
            .control_fifo = Fifo.init(alloc),
            .data_fifo = Fifo.init(alloc),
        };
        return self;
    }

    pub fn destroy(self: *Mux) void {
        self.control_fifo.deinit();
        self.data_fifo.deinit();
        self.alloc.destroy(self);
    }

    pub fn controlStream(self: *Mux) Stream {
        return .{ .ctx = self, .vtable = &control_vtable };
    }
    pub fn dataStream(self: *Mux) Stream {
        return .{ .ctx = self, .vtable = &data_vtable };
    }

    const control_vtable: Stream.VTable = .{
        .read = controlRead,
        .write = underlyingWrite,
        .close = closeAll,
    };
    const data_vtable: Stream.VTable = .{
        .read = dataRead,
        .write = underlyingWrite,
        .close = closeAll,
    };

    fn controlRead(ctx: *anyopaque, buf: []u8) anyerror!usize {
        const self: *Mux = @ptrCast(@alignCast(ctx));
        return self.control_fifo.read(buf);
    }
    fn dataRead(ctx: *anyopaque, buf: []u8) anyerror!usize {
        const self: *Mux = @ptrCast(@alignCast(ctx));
        return self.data_fifo.read(buf);
    }

    /// Serialize a whole-frame write from either lane onto the single transport.
    fn underlyingWrite(ctx: *anyopaque, bytes: []const u8) anyerror!usize {
        const self: *Mux = @ptrCast(@alignCast(ctx));
        self.out_mutex.lock();
        defer self.out_mutex.unlock();
        try self.transport.writeAll(bytes);
        return bytes.len;
    }

    fn closeAll(ctx: *anyopaque) void {
        const self: *Mux = @ptrCast(@alignCast(ctx));
        self.shutdownOnce();
    }

    fn shutdownOnce(self: *Mux) void {
        if (self.closed.swap(true, .acq_rel)) return;
        self.control_fifo.close();
        self.data_fifo.close();
        self.transport.close();
    }

    /// Read the transport, demux whole frames to the lane fifos, until EOF/error.
    /// Blocks on the calling thread. On EOF both fifos are EOF'd so the Server's
    /// reader threads unblock. Mirrors the client `ClientMux.pumpInput` exactly.
    pub fn pumpInput(self: *Mux) void {
        var reader = protocol.Reader.init(self.alloc, self.encoding);
        defer reader.deinit();
        var scratch: [read_buf_size]u8 = undefined;
        var wire: std.ArrayList(u8) = .empty;
        defer wire.deinit(self.alloc);

        while (true) {
            while (reader.next() catch break) |frame| {
                wire.clearRetainingCapacity();
                protocol.writeFrame(self.alloc, self.encoding, frame, &wire) catch continue;
                const lane: *Fifo = if (protocol.onDataLane(frame.type))
                    &self.data_fifo
                else
                    &self.control_fifo;
                _ = lane.write(wire.items) catch {};
                // One outsized frame (a big paste) must not pin its size for the
                // connection's life (T3158, PA-I19 agent half).
                if (wire.capacity > protocol.Reader.retain_capacity) wire.clearAndFree(self.alloc);
            }
            const n = self.transport.read(&scratch) catch break;
            if (n == 0) break; // EOF
            reader.push(scratch[0..n]) catch break;
        }
        self.shutdownOnce();
    }
};

/// A thread-safe blocking byte fifo (one producer = `pumpInput`, one consumer = a
/// Server lane reader). Identical to the client mux's `Fifo`. Unbounded on
/// purpose: a bound would block the pump, which is the stall the fifo exists to
/// prevent (see the file header); a drained fifo shrinks back.
const Fifo = struct {
    mutex: std.Thread.Mutex = .{},
    cond: std.Thread.Condition = .{},
    buf: std.ArrayList(u8) = .empty,
    head: usize = 0,
    closed: bool = false,
    alloc: Allocator,

    fn init(alloc: Allocator) Fifo {
        return .{ .alloc = alloc };
    }
    fn deinit(self: *Fifo) void {
        self.buf.deinit(self.alloc);
        self.* = undefined;
    }
    fn write(self: *Fifo, bytes: []const u8) !usize {
        self.mutex.lock();
        defer self.mutex.unlock();
        if (self.closed) return error.Closed;
        try self.buf.appendSlice(self.alloc, bytes);
        self.cond.signal();
        return bytes.len;
    }
    fn read(self: *Fifo, dst: []u8) !usize {
        self.mutex.lock();
        defer self.mutex.unlock();
        while (self.head == self.buf.items.len and !self.closed) {
            self.cond.wait(&self.mutex);
        }
        const avail = self.buf.items[self.head..];
        if (avail.len == 0) return 0; // EOF
        const n = @min(avail.len, dst.len);
        @memcpy(dst[0..n], avail[0..n]);
        self.head += n;
        if (self.head == self.buf.items.len) {
            self.buf.clearRetainingCapacity();
            self.head = 0;
            // Drained after a burst: give the burst's memory back (T3158).
            if (self.buf.capacity > protocol.Reader.retain_capacity) self.buf.clearAndFree(self.alloc);
        }
        return n;
    }
    fn close(self: *Fifo) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        self.closed = true;
        self.cond.broadcast();
    }
};

// -----------------------------------------------------------------------------
// StdioStream — a `server.Stream` over a stdin/stdout `std.fs.File` pair
// -----------------------------------------------------------------------------

/// Adapts a stdin/stdout `std.fs.File` pair to a single `server.Stream` so the
/// generalized `Mux` can run over the ssh `ghoztty-agent` stdio path unchanged.
/// `read` consumes stdin; `write` writes stdout; `close` is a no-op (the process
/// owns stdin/stdout — stdin EOF is the shutdown signal, driven by `pumpInput`).
pub const StdioStream = struct {
    stdin: std.fs.File,
    stdout: std.fs.File,

    pub fn init(stdin: std.fs.File, stdout: std.fs.File) StdioStream {
        return .{ .stdin = stdin, .stdout = stdout };
    }

    pub fn stream(self: *StdioStream) Stream {
        return .{ .ctx = self, .vtable = &vtable };
    }

    const vtable: Stream.VTable = .{ .read = readFn, .write = writeFn, .close = closeFn };

    fn readFn(ctx: *anyopaque, buf: []u8) anyerror!usize {
        const self: *StdioStream = @ptrCast(@alignCast(ctx));
        return self.stdin.read(buf); // 0 == EOF
    }
    fn writeFn(ctx: *anyopaque, bytes: []const u8) anyerror!usize {
        const self: *StdioStream = @ptrCast(@alignCast(ctx));
        try self.stdout.writeAll(bytes);
        return bytes.len;
    }
    fn closeFn(_: *anyopaque) void {
        // No-op: we don't own the process stdin/stdout. The pump exits on stdin EOF.
    }
};

test {
    std.testing.refAllDecls(@This());
}

// -----------------------------------------------------------------------------
// Tests (T3158)
// -----------------------------------------------------------------------------

const testing = std.testing;

/// A transport that hands out `bytes` once, then blocks like an idle peer until
/// `close`. `drained` is set when the pump comes back for more after the last
/// byte — by then it has routed every whole frame it was given.
const OnceTransport = struct {
    bytes: []const u8,
    pos: usize = 0,
    drained: std.Thread.ResetEvent = .{},
    closed: std.Thread.ResetEvent = .{},

    fn stream(self: *OnceTransport) Stream {
        return .{ .ctx = self, .vtable = &vtable };
    }
    const vtable: Stream.VTable = .{ .read = readFn, .write = writeFn, .close = closeFn };

    fn readFn(ctx: *anyopaque, buf: []u8) anyerror!usize {
        const self: *OnceTransport = @ptrCast(@alignCast(ctx));
        if (self.pos < self.bytes.len) {
            const n = @min(buf.len, self.bytes.len - self.pos);
            @memcpy(buf[0..n], self.bytes[self.pos..][0..n]);
            self.pos += n;
            return n;
        }
        self.drained.set();
        self.closed.wait();
        return 0;
    }
    fn writeFn(_: *anyopaque, bytes: []const u8) anyerror!usize {
        return bytes.len;
    }
    fn closeFn(ctx: *anyopaque) void {
        const self: *OnceTransport = @ptrCast(@alignCast(ctx));
        self.closed.set();
    }
};

test "Fifo (T3158): a drained burst gives its memory back" {
    var fifo = Fifo.init(testing.allocator);
    defer fifo.deinit();
    const burst = try testing.allocator.alloc(u8, 2 * 1024 * 1024);
    defer testing.allocator.free(burst);
    @memset(burst, 'x');
    _ = try fifo.write(burst);
    try testing.expect(fifo.buf.capacity >= burst.len);

    var sink: [64 * 1024]u8 = undefined;
    var total: usize = 0;
    while (total < burst.len) total += try fifo.read(&sink);
    try testing.expectEqual(burst.len, total);
    try testing.expect(fifo.buf.capacity <= protocol.Reader.retain_capacity);

    // A small steady state keeps its buffer (no churn per keystroke).
    _ = try fifo.write("ab");
    _ = try fifo.read(&sink);
    try testing.expect(fifo.buf.capacity > 0);
}

test "Mux (T3158): control frames are routed while the data lane goes unread" {
    // The guard for the file header's rule: a data-lane consumer stuck in a
    // blocking PTY write must not hold up the control lane. Nobody reads the
    // data stream here; the PING behind a 2 MiB paste must still arrive.
    const alloc = testing.allocator;
    const paste = try alloc.alloc(u8, 2 * 1024 * 1024);
    defer alloc.free(paste);
    @memset(paste, 'p');

    for ([_]protocol.TransferEncoding{ .raw, .cobs, .base64 }) |enc| {
        var wire: std.ArrayList(u8) = .empty;
        defer wire.deinit(alloc);
        try protocol.writeFrame(alloc, enc, .{ .type = .data, .channel = 7, .seq = 1, .payload = paste }, &wire);
        try protocol.writeFrame(alloc, enc, .{ .type = .ping, .channel = protocol.control_channel, .seq = 2, .payload = "{}" }, &wire);

        var transport: OnceTransport = .{ .bytes = wire.items };
        const mux = try Mux.create(alloc, transport.stream(), enc);
        defer mux.destroy();
        const pump = try std.Thread.spawn(.{}, Mux.pumpInput, .{mux});
        // A failed check below must not leave the pump running into `destroy`.
        errdefer {
            mux.controlStream().close();
            pump.join();
        }

        try transport.drained.timedWait(30 * std.time.ns_per_s);

        // The PING is on the control lane though the paste was never read.
        var reader = protocol.Reader.init(alloc, enc);
        defer reader.deinit();
        var buf: [4096]u8 = undefined;
        const n = try mux.controlStream().read(&buf);
        try reader.push(buf[0..n]);
        const frame = (try reader.next()) orelse return error.TestNoControlFrame;
        try testing.expectEqual(protocol.FrameType.ping, frame.type);

        // The paste is waiting whole on the data lane; draining it frees it.
        var data_reader = protocol.Reader.init(alloc, enc);
        defer data_reader.deinit();
        var got_paste = false;
        while (!got_paste) {
            var chunk: [64 * 1024]u8 = undefined;
            const m = try mux.dataStream().read(&chunk);
            try testing.expect(m > 0);
            try data_reader.push(chunk[0..m]);
            if (try data_reader.next()) |f| {
                try testing.expectEqual(protocol.FrameType.data, f.type);
                try testing.expectEqual(paste.len, f.payload.len);
                got_paste = true;
            }
        }
        try testing.expect(mux.data_fifo.buf.capacity <= protocol.Reader.retain_capacity);

        mux.controlStream().close();
        pump.join();
    }
}
