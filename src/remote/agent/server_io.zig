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
const waitUntil = @import("test_util.zig").waitUntil;

const Allocator = server.Allocator;
const OutFrame = server.OutFrame;
const Server = server.Server;
const StreamId = server.StreamId;
const assert = server.assert;
const coalesceRun = server.coalesceRun;
const read_buf_size = server.read_buf_size;

// --- Outbound -------------------------------------------------------------

/// Enqueue a frame for the writer thread. Dups `payload` into queue-owned
/// memory. On OOM the frame is dropped (best effort) since the caller (a reader
/// thread) has nowhere useful to surface it.
pub fn enqueue(
    self: *Server,
    stream: StreamId,
    ftype: protocol.FrameType,
    channel: u128,
    payload: []const u8,
) Allocator.Error!void {
    try self.enqueueOwned(stream, ftype, channel, try self.alloc.dupe(u8, payload));
}

/// `enqueue` for a payload the caller allocated with `self.alloc` and hands
/// over: the queue owns `owned` from this call on, error or not. The DATA
/// path builds its payload straight into the buffer the writer will send, so
/// each output chunk costs one allocation and one copy rather than an
/// encode buffer plus a dupe of it (T3017, PA-I03).
pub fn enqueueOwned(
    self: *Server,
    stream: StreamId,
    ftype: protocol.FrameType,
    channel: u128,
    owned: []u8,
) Allocator.Error!void {
    errdefer self.alloc.free(owned);
    self.write_mutex.lock();
    defer self.write_mutex.unlock();
    if (self.closed) {
        self.alloc.free(owned);
        return;
    }
    try self.write_queue.append(self.alloc, .{
        .stream = stream,
        .ftype = ftype,
        .channel = channel,
        .payload = owned,
    });
    if (stream == .data) self.queued_data_bytes += owned.len;
    self.write_cond.signal();
}

/// How many more DATA bytes fit in the queue right now. An empty queue
/// answers the whole ring's worth, matching `dataQueueHasRoom`'s rule that
/// one chunk always goes.
pub fn dataQueueRoom(self: *Server) usize {
    self.write_mutex.lock();
    defer self.write_mutex.unlock();
    if (self.queued_data_bytes == 0) return std.math.maxInt(usize);
    return self.data_queue_limit -| self.queued_data_bytes;
}

/// Whether `len` more bytes of child output fit in the queue. An empty
/// queue always has room, so one chunk larger than the limit still goes.
pub fn dataQueueHasRoom(self: *Server, len: usize) bool {
    self.write_mutex.lock();
    defer self.write_mutex.unlock();
    return self.queued_data_bytes == 0 or
        self.queued_data_bytes + len <= self.data_queue_limit;
}

/// Record that a bound session is behind, and wake the writer to catch
/// it up once there is room.
pub fn noteBacklog(self: *Server) void {
    self.write_mutex.lock();
    defer self.write_mutex.unlock();
    if (self.closed) return;
    self.backlogged = true;
    self.write_cond.signal();
}

/// Enqueue a JSON control frame (OPENED/ATTACHED/EXIT/META/...).
pub fn sendJson(self: *Server, ftype: protocol.FrameType, channel: u128, value: anytype) !void {
    try self.enqueueOwned(.control, ftype, channel, try protocol.encodeJson(self.alloc, value));
}

/// Enqueue a DATA frame on the data channel (the §4.2 binary payload header).
pub fn sendData(self: *Server, channel: u128, byte_offset: u64, bytes: []const u8) !void {
    try self.sendDataFramed(.data, channel, byte_offset, bytes);
}

/// Enqueue an INJECTED REPAINT (T739): bytes the client must render but must
/// NOT count as stream position, because they are ours rather than the
/// child's. Framed as `DATA_REPAINT` (0x15) when the peer negotiated
/// `repaint_data`; otherwise it rides plain `DATA`, which is exactly the
/// pre-T739 wire and leaves the client over-counting as it always did — an
/// unknown opcode would be a fatal framing error for that peer, so the
/// degrade is mandatory, not a nicety.
pub fn sendRepaint(self: *Server, channel: u128, byte_offset: u64, bytes: []const u8) !void {
    const framed: protocol.FrameType = if (self.repaintDataNegotiated()) .data_repaint else .data;
    try self.sendDataFramed(framed, channel, byte_offset, bytes);
}

/// True iff both peers advertised `capability.repaint_data`. A handshake that
/// failed (or has not landed) answers false, i.e. the safe, older wire.
pub fn repaintDataNegotiated(self: *Server) bool {
    return if (self.negotiated) |n| n.repaint_data else |_| false;
}

pub fn sendDataFramed(
    self: *Server,
    ftype: protocol.FrameType,
    channel: u128,
    byte_offset: u64,
    bytes: []const u8,
) !void {
    const payload = try self.alloc.alloc(u8, protocol.DataPayload.encodedLen(bytes.len));
    const dp: protocol.DataPayload = .{ .byte_offset = byte_offset, .bytes = bytes };
    _ = dp.encodeInto(payload);
    // Ownership passes to the queue (freed there on every path).
    try self.enqueueOwned(.data, ftype, channel, payload);
}

/// A DATA payload buffer for `body_len` bytes of output that the caller
/// writes into `body(buf)` itself, so ring bytes go straight into the frame
/// the writer sends instead of through a scratch buffer and a second copy
/// (T3017, PA-I20). Hand it to `enqueueDataPayload`, or free it.
pub fn allocDataPayload(self: *Server, body_len: usize) Allocator.Error![]u8 {
    return self.alloc.alloc(u8, protocol.DataPayload.encodedLen(body_len));
}

pub fn dataPayloadBody(buf: []u8) []u8 {
    return buf[protocol.DataPayload.header..];
}

/// Queue a buffer from `allocDataPayload` whose body holds `body_n` bytes
/// starting at stream offset `byte_offset`. Ownership passes on every path.
pub fn enqueueDataPayload(
    self: *Server,
    ftype: protocol.FrameType,
    channel: u128,
    byte_offset: u64,
    buf: []u8,
    body_n: usize,
) Allocator.Error!void {
    const used = protocol.DataPayload.encodedLen(body_n);
    assert(used <= buf.len);
    protocol.DataPayload.encodeHeaderInto(buf, byte_offset);
    // A short slice (the ring gave fewer bytes than asked) must not send
    // the unwritten tail; shrinking in place is the normal case.
    const owned = if (used == buf.len) buf else self.alloc.realloc(buf, used) catch {
        self.alloc.free(buf);
        return error.OutOfMemory;
    };
    try self.enqueueOwned(.data, ftype, channel, owned);
}

// --- Child output delivery ------------------------------------------------
//
// The pty reader thread's output sink points at the STORE (stable across
// reconnects), not at this per-connection Server — see `store.onChildOutput`.
// The store records into the ring + reaps, and (when a connection is bound)
// calls back into the bound Server's bridge to actually frame DATA / EXIT onto
// the wire. These two trampolines are that bridge.

/// Bridge: frame a live child-output chunk as DATA on `channel`. Installed on a
/// session (`bridge_data`) when this connection binds it; called by
/// `store.onChildOutput` under the store lock.
///
/// Returns whether the chunk was queued. It is refused when the queue is
/// full (the viewer is not reading) or the frame could not be allocated;
/// either way the bytes are in the session's ring and are delivered from
/// there, in order, once the writer has room (`catchUpBacklog`). A
/// zero-length call is the session saying it is behind.
pub fn bridgeData(ctx: *anyopaque, channel: u128, byte_offset: u64, bytes: []const u8) bool {
    const self: *Server = @ptrCast(@alignCast(ctx));
    if (bytes.len > 0 and self.dataQueueHasRoom(bytes.len)) {
        if (self.sendData(channel, byte_offset, bytes)) |_| return true else |_| {}
    }
    self.noteBacklog();
    return false;
}

/// Bridge: frame EXIT on `channel` (ordered after the final DATA). Installed as
/// `bridge_exit`; called by `store.onChildOutput` when the child reaps.
pub fn bridgeExit(ctx: *anyopaque, channel: u128, code: i64, runtime_ms: u64) void {
    const self: *Server = @ptrCast(@alignCast(ctx));
    self.sendJson(.exit, channel, protocol.Exit{
        .code = code,
        .runtime_ms = runtime_ms,
    }) catch {};
    // A child exited on its own -- the case a poll handled worst:
    // the row stayed 'alive' until the next tick, which is how exited
    // sessions came to be shown as live "Resume" rows.
    self.markRosterDirty();
}

/// Bridge: frame `EXIT{lost}` on `channel` — the session's HOLDER died under
/// it, and it is now a relaunchable tombstone (T1793). Installed as
/// `bridge_lost` only when this connection negotiated
/// `capability.holder_lost`; `command` is borrowed for the call.
pub fn bridgeLost(ctx: *anyopaque, channel: u128, runtime_ms: u64, command: ?[]const u8) void {
    const self: *Server = @ptrCast(@alignCast(ctx));
    self.sendJson(.exit, channel, protocol.Exit{
        .code = 0,
        .runtime_ms = runtime_ms,
        .lost = true,
        .command = command,
    }) catch {};
    self.markRosterDirty();
}

/// T1506: this connection's session on `channel` was just ATTACHed by another
/// connection. Frame `DETACHED{taken}` on that channel, but only to a peer
/// that negotiated `capability.session_taken`: an older client reads any
/// DETACHED as a connection-wide eviction and would drop every pane it
/// carries. Caller holds `store.mutex` (it runs inside the new holder's
/// `bindLocked`); `sendJson` only enqueues.
pub fn notifyTakenLocked(self: *Server, channel: u128) void {
    const told = if (self.negotiated) |n| n.session_taken else |_| false;
    if (!told) {
        std.log.info("session on ch={x} taken by another viewer; previous viewer predates session_taken, not told", .{channel});
        return;
    }
    std.log.info("session on ch={x} taken by another viewer; telling the previous one", .{channel});
    self.sendJson(.detached, channel, protocol.Detached{}) catch {};
}

/// Push the session's changed foreground pid as `META{foreground_pid}` on
/// its channel (wp3 live-fg sampling; see `SessionStore.sampleForegroundPids`).
pub fn bridgeFgPid(ctx: *anyopaque, channel: u128, fg_pid: i64) void {
    const self: *Server = @ptrCast(@alignCast(ctx));
    self.sendJson(.meta, channel, protocol.Meta{
        .foreground_pid = fg_pid,
    }) catch {};
}

/// Push the session's moved working directory as `META{cwd}` on its channel
/// (T1583; see `SessionStore.refreshCwds`). Ungated: `refreshCwds` runs for
/// the reboot floor regardless of who is attached, so the push costs one
/// frame per actual `cd`, and an older app ignores the field it never read.
pub fn bridgeCwd(ctx: *anyopaque, channel: u128, cwd: []const u8) void {
    const self: *Server = @ptrCast(@alignCast(ctx));
    self.sendJson(.meta, channel, protocol.Meta{
        .cwd = cwd,
    }) catch {};
}

/// Push the session's changed "is anything running under this shell?" answer
/// as `META{has_descendants}` on its channel (T356; see
/// `SessionStore.sampleDescendants`). Installed only when the peer negotiated
/// `capability.session_busy`, which is also what gates the sampling itself.
pub fn bridgeBusy(ctx: *anyopaque, channel: u128, has_descendants: bool) void {
    const self: *Server = @ptrCast(@alignCast(ctx));
    self.sendJson(.meta, channel, protocol.Meta{
        .has_descendants = has_descendants,
    }) catch {};
}

/// Test/back-compat shim: deliver child output through the store (which bridges
/// to this Server if bound). Real production output arrives via the store sink
/// installed on the pty child; tests still call `server.onChildOutput(...)`.
pub fn onChildOutput(self: *Server, channel: u128, bytes: []const u8) void {
    self.store.onChildOutput(channel, bytes);
}

/// Explicitly poll every live session for exit (tests call it after marking a
/// fake child exited). Delegates a zero-length nudge per channel through the
/// store so any exited child reaps + emits EXIT via the bridge.
pub fn reapAll(self: *Server) void {
    self.store.mutex.lock();
    var channels: std.ArrayList(u128) = .empty;
    defer channels.deinit(self.alloc);
    var it = self.store.table.by_id.valueIterator();
    while (it.next()) |sp| channels.append(self.alloc, sp.*.channel) catch {};
    self.store.mutex.unlock();
    for (channels.items) |ch| self.store.onChildOutput(ch, &.{});
}

// --- Writer thread (single writer; seq == wire order) ---------------------

pub fn writerLoop(self: *Server) void {
    var wire: std.ArrayList(u8) = .empty;
    defer wire.deinit(self.alloc);
    var batch: std.ArrayList(OutFrame) = .empty;
    defer batch.deinit(self.alloc);
    var merged: std.ArrayList(u8) = .empty;
    defer merged.deinit(self.alloc);
    // The app-facing leg of the relay (T1464): what this connection puts on
    // the wire, how much of it a single frame carries, and how much of the
    // second goes into the pipe writes themselves.
    var meter: relay_perf.Meter = .init("relay_out");

    while (true) {
        meter.report();
        self.write_mutex.lock();
        while (self.write_queue.items.len == 0 and !self.closed and !self.backlogged) {
            self.write_cond.wait(&self.write_mutex);
        }
        // Swap the whole pending queue out so we hold the lock minimally.
        const pending = self.write_queue;
        self.write_queue = batch;
        batch = pending;
        const done = self.closed and batch.items.len == 0;
        const backlogged = self.backlogged and !self.closed;
        self.backlogged = false;
        self.write_mutex.unlock();

        meter.wake();

        // Emit the batch, coalescing runs of contiguous DATA on one channel
        // into one frame and writing consecutive same-lane frames with ONE
        // `writeAll` (T1464). Both are pure backlog effects: a batch of one
        // — an idle pane's keystroke echo — takes exactly the path it took
        // before, so nothing here trades latency for throughput. It is only
        // when the queue is ALREADY deep, i.e. when the writer is behind,
        // that frames merge, and then merging is what lets it catch up.
        var lane: ?StreamId = null;
        var wire_held: usize = 0;
        wire.clearRetainingCapacity();
        var i: usize = 0;
        while (i < batch.items.len) {
            const f = batch.items[i];
            if (lane != null and lane.? != f.stream) {
                self.flushWire(lane.?, wire.items, &meter);
                self.releaseQueued(wire_held);
                wire_held = 0;
                wire.clearRetainingCapacity();
            }
            lane = f.stream;

            const run = coalesceRun(self.alloc, &merged, batch.items[i..]);
            const frame: protocol.Frame = .{
                .type = f.ftype,
                .channel = f.channel,
                .seq = self.frame_seq.next(), // single writer ⇒ seq == wire order
                .payload = run.payload,
            };
            // The payload bytes these frames held in the bounded DATA queue
            // (d5f83c3d4): released only once they are WRITTEN, because a
            // writer blocked on a viewer that is not reading is exactly
            // when the queue must stay closed to more.
            var held: usize = 0;
            for (batch.items[i..][0..run.count]) |m| {
                if (m.stream == .data) held += m.payload.len;
            }
            protocol.writeFrame(self.alloc, self.encoding, frame, &wire) catch {
                // Not allocated, so not sent and not counted as sent; its
                // bytes are still in the session's ring.
                for (batch.items[i..][0..run.count]) |m| self.alloc.free(m.payload);
                self.releaseQueued(held);
                i += run.count;
                continue;
            };
            meter.frame(run.payload.len);
            wire_held += held;
            for (batch.items[i..][0..run.count]) |m| self.alloc.free(m.payload);
            i += run.count;
        }
        if (lane) |l| {
            if (wire.items.len > 0) self.flushWire(l, wire.items, &meter);
            self.releaseQueued(wire_held);
            wire_held = 0;
        }
        batch.clearRetainingCapacity();

        if (done) break;

        // What was just written made room: deliver what sessions held
        // back in their rings while the queue was full.
        if (backlogged) self.catchUpBacklog();
    }
}

/// Give back `bytes` of the bounded DATA queue (`queued_data_bytes`) once
/// what held them has been written or dropped.
pub fn releaseQueued(self: *Server, bytes: usize) void {
    if (bytes == 0) return;
    self.write_mutex.lock();
    defer self.write_mutex.unlock();
    self.queued_data_bytes -|= bytes;
}

/// Write one lane's accumulated wire bytes, timed for `perf relay_out`.
pub fn flushWire(self: *Server, lane: StreamId, bytes: []const u8, meter: *relay_perf.Meter) void {
    const stream = switch (lane) {
        .control => self.control,
        .data => self.data,
    };
    const io = meter.start();
    stream.writeAll(bytes) catch {};
    meter.stop(io);
}

// --- Reader threads -------------------------------------------------------

pub fn controlReaderLoop(self: *Server) void {
    var reader = protocol.Reader.init(self.alloc, self.encoding);
    defer reader.deinit();
    var scratch: [read_buf_size]u8 = undefined;

    // Handshake: consume frames until the client HELLO arrives.
    handshake: while (!self.handshake_done.isSet()) {
        while (reader.next() catch {
            self.completeHandshake(error.Incompatible);
            break :handshake;
        }) |frame| {
            if (frame.type != .hello) continue; // ignore pre-HELLO noise
            self.completeHandshake(self.negotiatePeerHello(frame.payload));
            break :handshake;
        }
        const n = self.control.read(&scratch) catch 0;
        if (n == 0) {
            self.completeHandshake(error.Incompatible);
            return;
        }
        reader.push(scratch[0..n]) catch {
            self.completeHandshake(error.Incompatible);
            break :handshake;
        };
    }
    if (std.meta.isError(self.negotiated)) return;

    // Routing: dispatch each control frame.
    while (true) {
        while (reader.next() catch return) |frame| {
            self.handleControlFrame(frame);
        }
        const n = self.control.read(&scratch) catch return;
        if (n == 0) return; // EOF
        reader.push(scratch[0..n]) catch return;
    }
}

pub fn dataReaderLoop(self: *Server) void {
    // The data lane only carries DATA frames (client keystrokes inbound). Wait
    // for the handshake so we never route before negotiation (the encoding is
    // fixed at construction, but ordering keeps semantics clean).
    self.handshake_done.wait();
    if (std.meta.isError(self.negotiated)) return;

    var reader = protocol.Reader.init(self.alloc, self.encoding);
    defer reader.deinit();
    var scratch: [read_buf_size]u8 = undefined;
    while (true) {
        while (reader.next() catch return) |frame| {
            if (frame.type == .data) self.handleInboundData(frame);
            // Any non-DATA on the data lane is malformed routing → ignore.
        }
        const n = self.data.read(&scratch) catch return;
        if (n == 0) return; // EOF
        reader.push(scratch[0..n]) catch return;
    }
}

// --- Handshake ------------------------------------------------------------

pub fn completeHandshake(self: *Server, result: anyerror!protocol.Negotiated) void {
    if (self.handshake_done.isSet()) return;
    self.negotiated = result;
    self.handshake_done.set();
}

pub fn negotiatePeerHello(self: *Server, payload: []const u8) anyerror!protocol.Negotiated {
    var parsed = protocol.Hello.parse(self.alloc, payload) catch return error.Incompatible;
    defer parsed.deinit();
    return protocol.negotiate(self.local_hello, parsed.value);
}
