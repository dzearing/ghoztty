const connection = @import("connection.zig");

const std = @import("std");
const protocol = @import("protocol.zig");
const ring = @import("inbound_ring.zig");

const Connection = connection.Connection;
const Heartbeat = connection.Heartbeat;
const InboundKind = connection.InboundKind;
const LinkState = connection.LinkState;
const OutFrame = connection.OutFrame;
const Pane = connection.Pane;
const read_buf_size = connection.read_buf_size;
const streamPosAfter = connection.streamPosAfter;


// --- Writer thread (MPSC drain) ------------------------------------------

/// The single writer thread. Waits on the condition, drains the WHOLE queue
/// under the lock into a local batch (matching `blocking_queue.zig`'s
/// drain-everything pattern), releases the lock, then for each record assigns
/// the next frame seq, encodes with the pinned transfer encoding, and writes
/// it to its stream. Exits once `closed` and the queue is empty.
pub fn writerLoop(self: *Connection) void {
    // Reusable encode buffer (cleared, not freed, between frames) and a local
    // batch we swap the shared queue into so we hold the lock minimally.
    var wire: std.ArrayList(u8) = .empty;
    defer wire.deinit(self.alloc);
    var batch: std.ArrayList(OutFrame) = .empty;
    defer batch.deinit(self.alloc);

    while (true) {
        self.write_mutex.lock();
        while (self.write_queue.items.len == 0 and !self.closed) {
            self.write_cond.wait(&self.write_mutex);
        }
        // Take the whole pending queue; swap so the shared one keeps capacity.
        const pending = self.write_queue;
        self.write_queue = batch;
        batch = pending;
        const done = self.closed and batch.items.len == 0;
        self.write_mutex.unlock();

        var batch_bytes: usize = 0;
        for (batch.items) |f| batch_bytes += f.payload.len;
        for (batch.items) |f| {
            // Assign seq at send time (single writer ⇒ seq order == wire order).
            const frame: protocol.Frame = .{
                .type = f.ftype,
                .channel = f.channel,
                .seq = self.frame_seq.next(),
                .payload = f.payload,
            };
            wire.clearRetainingCapacity();
            // Encode; on OOM there's nothing useful to do but drop the frame.
            protocol.writeFrame(self.alloc, self.encoding, frame, &wire) catch {
                self.alloc.free(f.payload);
                continue;
            };
            const stream = switch (f.stream) {
                .control => self.control,
                .data => self.data,
            };
            // A write error means the channel is dead; stop writing it but keep
            // draining/freeing so we don't leak. The readers will see EOF too.
            stream.writeAll(wire.items) catch {};
            self.alloc.free(f.payload);
        }
        batch.clearRetainingCapacity();
        if (batch_bytes > 0) {
            // The batch is on the wire (or dropped with a dead link): give
            // its room back. Counted until now, so a writer blocked in
            // `writeAll` on a wedged peer still holds the queue to its bound.
            self.write_mutex.lock();
            self.queued_bytes -|= batch_bytes;
            if (self.queued_bytes == 0) self.queue_full_logged = false;
            self.write_mutex.unlock();
        }

        if (done) break;
    }
}

// --- Reader threads -------------------------------------------------------

/// The control reader. First does the handshake: read frames until the peer
/// HELLO arrives, parse + negotiate it, store the result, and signal
/// `handshake_done`. Then loops, dispatching each control frame to the handler.
pub fn controlReaderLoop(self: *Connection) void {
    // Once this thread exits — for ANY reason (EOF, transport error, protocol
    // error, shutdown) — no RPC reply can ever be delivered again: replies
    // only arrive through this loop and it never restarts on a Connection
    // (reconnect dials a NEW Connection). So on the way out, fail every
    // parked RPC caller and latch `rpc_closed` so future callers fail fast
    // instead of waiting out their full timeout on a dead link. Idempotent
    // with the same call in `shutdown`.
    defer self.failPendingRpcs();

    // Latch this thread's id: it is the ONLY thread that dispatches pushed
    // handlers, so it is the one `drainPush` must never park on (a handler
    // that unsubscribes its own stream would otherwise wait for itself).
    self.reader_tid.store(std.Thread.getCurrentId(), .monotonic);

    var reader = protocol.Reader.init(self.alloc, self.encoding);
    defer reader.deinit();
    var scratch: [read_buf_size]u8 = undefined;

    // --- Handshake phase: consume frames until we get the peer HELLO. ---
    handshake: while (!self.handshake_done.isSet()) {
        // Drain any already-buffered frames before reading more.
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
            // EOF/closed before a HELLO: fail the handshake and stop.
            self.completeHandshake(error.Incompatible);
            return;
        }
        reader.push(scratch[0..n]) catch {
            self.completeHandshake(error.Incompatible);
            break :handshake;
        };
    }
    // If the handshake failed, there is nothing more to route.
    if (std.meta.isError(self.negotiated)) return;

    // --- Routing phase: internally handle health frames, then dispatch. ---
    while (true) {
        while (reader.next() catch {
            // A protocol error on the control lane is a transport failure, not a
            // clean shutdown: drive the FSM toward reconnecting (§5.2).
            self.signalTransportError();
            return;
        }) |frame| {
            // Internal handling first (PONG/PING/DETACHED, §6.4/§5.3); the user
            // handler is then ALWAYS invoked so callers can observe every frame
            // (the simpler, consistent policy — internal handling is additive).
            self.handleControlInternal(frame);
            // Read the slot under the lock and count the dispatch in the
            // same critical section (T1638), so `clearControlHandler` can
            // never return while this call is still running.
            self.write_mutex.lock();
            const handler = self.ctrl_handler;
            const ctx = self.ctrl_handler_ctx;
            if (handler != null) self.pushEnter(.control);
            self.write_mutex.unlock();
            if (handler) |h| {
                defer self.pushLeave(.control);
                h(ctx, self, frame);
            }
        }
        const n = self.control.read(&scratch) catch {
            self.signalTransportError();
            return;
        };
        if (n == 0) {
            // EOF on the control lane. If this is a deliberate shutdown the FSM
            // change is irrelevant (we're tearing down); otherwise it signals a
            // dropped link (§5.2).
            self.signalTransportError();
            return; // EOF
        }
        reader.push(scratch[0..n]) catch {
            self.signalTransportError();
            return;
        };
    }
}

/// Internal control-frame handling done by the control reader BEFORE the user
/// handler (increment 2 + 3). Consumes health/lifecycle semantics additively:
///   - every `protocol.isRpcReply` type → wake the parked RPC caller for that
///     channel (§4.2). Dispatched from that declaration rather than from a
///     per-reply arm, so a new reply is wired the moment it is declared (T403).
///   - `.pong`  → match by hb_seq, sample RTT, reset misses, FSM → connected.
///   - `.ping`  → reply with a `.pong` echoing the timestamp (bidirectional).
///   - `.detached` → record eviction (§5.3) and drive the FSM to DEAD.
///   - `.exit`/`.meta` → signalled onto the pane's inbound ring; `.metrics` and
///     `.session_cpu` → handed to their push handlers.
/// Other frame types are ignored here (the user handler still sees them).
pub fn handleControlInternal(self: *Connection, frame: protocol.Frame) void {
    switch (frame.type) {
        .sessions => {
            // Two sources share this frame type, distinguished by channel:
            //
            //  * a REPLY to a LIST_SESSIONS RPC, echoed on the REQUEST channel
            //    (same-channel correlation, like CWD/PROC_SNAPSHOT). Dropped
            //    if no caller is parked (a late reply after a timeout).
            //  * a PUSH from `sessions_sub`, sent on the CONTROL channel
            //    whenever the roster changes.
            //
            // Reusing one frame type is deliberate: pushed and polled rosters
            // are byte-identical, so the client has a single decode path and
            // the two can never drift apart.
            if (frame.channel == protocol.control_channel) {
                self.write_mutex.lock();
                const handler = self.sessions_handler;
                const ctx = self.sessions_handler_ctx;
                if (handler != null) self.pushEnter(.sessions);
                self.write_mutex.unlock();
                if (handler) |h| {
                    defer self.pushLeave(.sessions);
                    h(ctx, frame.payload);
                }
                return;
            }
            _ = self.deliverRpcReply(frame);
        },
        .pong => {
            const hb = Heartbeat.decode(frame.payload) catch return;
            self.onPong(hb);
        },
        .ping => {
            const hb = Heartbeat.decode(frame.payload) catch return;
            // Reply echoing the sender's timestamp; stamp our clock as reply_ms.
            var buf: [Heartbeat.encoded_len]u8 = undefined;
            const reply: Heartbeat = .{
                .hb_seq = hb.hb_seq,
                .send_ms = hb.send_ms,
                .reply_ms = self.clock.now(),
            };
            _ = reply.encodeInto(&buf);
            // Best-effort; a write failure surfaces via the reader's EOF path.
            self.writeControl(.pong, protocol.control_channel, &buf) catch {};
        },
        .exit => {
            // The remote child reaped: the agent frames `EXIT{code,runtime_ms}`
            // on the per-session control channel, ordered AFTER the session's
            // final DATA (§6.4). Signal it on the pane's inbound ring so the
            // Remote backend's drain, running on the pane's IO thread, turns it
            // into the surface `.child_exited` close — the SAME path local Exec
            // uses (`Exec.zig` → `Surface.childExited`), so remote panes honor
            // the same close / `wait-after-command` behavior. The signal is
            // delivered under the channel-table lock (`withChannel`) so the ring
            // can't be freed mid-call (§3.4 teardown invariant). An unknown
            // channel (late/duplicate EXIT after teardown, or hostile id) is
            // dropped silently — never a crash. Additive: the user `ctrl_handler`
            // still observes the frame afterward in `controlReaderLoop`.
            var parsed = protocol.parseJson(protocol.Exit, self.alloc, frame.payload) catch return;
            defer parsed.deinit();
            // `lost` (T1793): the session's host died and it is waiting to be
            // respawned in place. Only an agent we negotiated `holder_lost`
            // with sends it; the flag is honored only then, so a stray one can
            // never turn an ordinary exit into a respawn.
            const lost = parsed.value.lost and self.supportsHolderLost();
            const ExitSig = struct {
                code: i64,
                runtime_ms: u64,
                lost: bool,
                command: ?[]const u8,
                fn apply(self_sig: @This(), ch: *ring.Channel) void {
                    if (self_sig.lost)
                        ch.signalLost(self_sig.runtime_ms, self_sig.command)
                    else
                        ch.signalExit(self_sig.code, self_sig.runtime_ms);
                }
            };
            _ = self.channels.withChannel(
                frame.channel,
                ExitSig{
                    .code = parsed.value.code,
                    .runtime_ms = parsed.value.runtime_ms,
                    .lost = lost,
                    .command = parsed.value.command,
                },
                ExitSig.apply,
            );
        },
        .meta => {
            // Session metadata push. Three payloads are routed onto the pane's
            // inbound ring today — the live foreground pid (wp3 `tcgetpgrp`
            // sampling), whether anything is running under the shell
            // (T356), and the working directory when it moves (T1583) —
            // each signalled under the channel-table lock (the same
            // `withChannel` discipline as `.exit`: the ring can't be freed
            // mid-call, and an unknown/late channel is dropped silently).
            // The pane's IO thread republishes both on the stable Remote
            // backend for GUI reads. They arrive in SEPARATE frames in
            // practice (different samplers, pushed on change), but each is
            // handled independently so a frame carrying both loses neither.
            // Additive: the user `ctrl_handler` still observes the frame
            // afterward in `controlReaderLoop`.
            var parsed = protocol.parseJson(protocol.Meta, self.alloc, frame.payload) catch return;
            defer parsed.deinit();
            if (parsed.value.foreground_pid) |fg| {
                const FgSig = struct {
                    pid: i64,
                    fn apply(self_sig: @This(), ch: *ring.Channel) void {
                        ch.signalForegroundPid(self_sig.pid);
                    }
                };
                _ = self.channels.withChannel(frame.channel, FgSig{ .pid = fg }, FgSig.apply);
            }
            if (parsed.value.has_descendants) |has| {
                const BusySig = struct {
                    has: bool,
                    fn apply(self_sig: @This(), ch: *ring.Channel) void {
                        ch.signalHasDescendants(self_sig.has);
                    }
                };
                _ = self.channels.withChannel(frame.channel, BusySig{ .has = has }, BusySig.apply);
            }
            // The session's working directory moved (T1583): the only way a
            // pane whose shell reports no OSC 7 learns about a `cd`.
            if (parsed.value.cwd) |cwd| {
                const CwdSig = struct {
                    path: []const u8,
                    fn apply(self_sig: @This(), ch: *ring.Channel) void {
                        ch.signalCwd(self_sig.path);
                    }
                };
                _ = self.channels.withChannel(frame.channel, CwdSig{ .path = cwd }, CwdSig.apply);
            }
        },
        .detached => {
            // T1506: on a SESSION channel it means one pane's session was
            // taken by another viewer, and only that pane is told. The
            // agent sends it there only when we negotiated `session_taken`;
            // the check is ours as well, so a peer that sends one anyway
            // cannot make us misread it. Any payload is accepted: `taken`
            // is the only reason today and a newer one still means "this
            // pane no longer has its session".
            if (frame.channel != protocol.control_channel) {
                if (!self.sessionTakenNegotiated()) return;
                const Taken = struct {
                    fn apply(_: @This(), ch: *ring.Channel) void {
                        ch.signalTaken();
                    }
                };
                _ = self.channels.withChannel(frame.channel, Taken{}, Taken.apply);
                return;
            }
            // Server-initiated eviction of the whole connection (§5.3):
            // terminal DEAD.
            self.evicted.store(true, .monotonic);
            self.withLink(LinkState.onSessionGone);
        },
        .metrics => {
            // Pushed host-metrics sample (§9.3). Decode and hand the by-value
            // snapshot to EVERY metrics subscriber (T1632). Decode failures
            // are dropped silently (hostile-input discipline, mirroring
            // `.pong`). This is additive: the user `ctrl_handler` still
            // observes the frame afterward in `controlReaderLoop`.
            var parsed = protocol.parseJson(protocol.Metrics, self.alloc, frame.payload) catch return;
            defer parsed.deinit();
            self.dispatchMetrics(parsed.value.host);
        },
        .session_cpu => {
            // Pushed per-session CPU roll-up. Same discipline as `.metrics`:
            // decode failures are dropped silently, and the slot is read under
            // the lock its publish is ordered by. `rows` borrows the parsed
            // arena, so the handler must copy anything it keeps — the arena
            // dies when this scope exits.
            var parsed = protocol.parseJson(protocol.SessionCpu, self.alloc, frame.payload) catch return;
            defer parsed.deinit();
            self.write_mutex.lock();
            const handler = self.session_cpu_handler;
            const ctx = self.session_cpu_handler_ctx;
            if (handler != null) self.pushEnter(.session_cpu);
            self.write_mutex.unlock();
            if (handler) |h| {
                defer self.pushLeave(.session_cpu);
                h(ctx, parsed.value.sessions, parsed.value.interval_ms);
            }
        },
        else => {
            // Every OTHER reply is dispatched FROM the declared reply set
            // rather than from an arm somebody had to remember to write
            // (T403). `protocol.isRpcReply` is exhaustive over `FrameType`,
            // so a new opcode does not compile until it is classified, and
            // classifying it as a reply wires it HERE in the same edit —
            // which is the whole T96 defect class: `close_session_result`
            // had no arm, so the reply reached this reader and stopped, and
            // every close-by-id burned its caller's full timeout and then
            // reported failure over a session the agent had already killed
            // ~30 ms in.
            //
            // The `else` itself stays load-bearing and correct: pushes and
            // frame types this build does not know must be ignorable here
            // (the user `ctrl_handler` still observes every frame in
            // `controlReaderLoop`). What changed is that "ignore it" is now
            // the answer only for frames the declaration says are not
            // answers.
            //
            // A reply with no parked caller is dropped exactly as before —
            // a late reply after a timeout, or `closeSessionNoWait`, whose
            // reply lands on a channel nobody claimed by design.
            if (protocol.isRpcReply(frame.type)) _ = self.deliverRpcReply(frame);
        },
    }
}

/// Process a matched PONG: compute RTT, feed the estimator, publish latency, and
/// drive the FSM back to connected (§6.4/§5.1). Ignores stale/duplicate PONGs
/// (a hb_seq that isn't the outstanding one).
pub fn onPong(self: *Connection, hb: Heartbeat) void {
    self.hb_mutex.lock();
    const matched = self.hb_outstanding and hb.hb_seq == self.hb_pending_seq;
    if (matched) {
        self.hb_outstanding = false;
        self.hb_missed = 0;
    }
    self.hb_mutex.unlock();
    if (!matched) return;

    // RTT = now − send_ms (the agent reflected send_ms back verbatim). Guard
    // against a non-monotonic / clock-skewed sample (now < send_ms → 0).
    const now = self.clock.now();
    const rtt_ms: f64 = if (now >= hb.send_ms) @floatFromInt(now - hb.send_ms) else 0;

    self.state_mutex.lock();
    self.rtt.addSample(rtt_ms);
    const srtt = self.rtt.srttMs();
    self.state_mutex.unlock();
    // Publish for the lock-free `latencyMs` reader (clamp 0→1 so 0 still means
    // "no sample yet" while a real ~0 ms RTT reports 1 ms).
    self.latency_ms.store(if (srtt == 0) 1 else srtt, .monotonic);

    // Any authentic packet → CONNECTED (§5.1).
    self.withLink(LinkState.onHeartbeatAck);
}

/// Drive the FSM on a non-deliberate reader exit / write failure (§5.2). Safe to
/// call during shutdown too: the state move is harmless when we're tearing down.
pub fn signalTransportError(self: *Connection) void {
    self.withLink(LinkState.onTransportError);
}

/// Parse a peer HELLO payload and negotiate it against our local HELLO.
pub fn negotiatePeerHello(self: *Connection, payload: []const u8) protocol.ProtocolError!protocol.Negotiated {
    var parsed = protocol.Hello.parse(self.alloc, payload) catch return error.Incompatible;
    defer parsed.deinit();
    // Capture the peer's display hostname before the parse arena is freed.
    // Single write by the control reader, published to other threads by the
    // handshake gate (completeHandshake's set). Best-effort: OOM just leaves
    // it null, it is display-only.
    if (parsed.value.hostname) |h| {
        if (h.len > 0 and self.peer_hostname == null) {
            self.peer_hostname = self.alloc.dupeZ(u8, h) catch null;
        }
    }
    // Same capture for the peer's build stamp (used by the app to detect a
    // stale local agent). Best-effort; null when the peer is an older agent.
    if (parsed.value.build_version) |v| {
        if (v.len > 0 and self.peer_build_version == null) {
            self.peer_build_version = self.alloc.dupeZ(u8, v) catch null;
        }
    }
    // And the peer's protocol version, which — unlike the two above — is
    // captured FOR the failure case: `negotiate` below turns a mismatch into
    // a bare `error.Incompatible`, and the only way to tell "the agent is
    // behind us" from "we are behind the agent" afterwards is this number.
    self.peer_proto_version = parsed.value.proto_version;
    // And what its children run on (T471) — a value, not a slice, so there
    // is nothing to dupe out of the parse arena. Null from an agent older
    // than the field, or from a future spelling we don't know; the reader
    // (`history_guard.enabledFor`) falls back to this machine's flavour.
    self.peer_pty_flavor = parsed.value.ptyFlavor();
    return protocol.negotiate(self.local_hello, parsed.value);
}

/// The `proto_version` the peer advertised, or null when no HELLO was
/// parsed. Valid after the handshake resolves EITHER WAY — the incompatible
/// case is what it exists for (see the field).
pub fn peerProtoVersion(self: *const Connection) ?u16 {
    return self.peer_proto_version;
}

/// The peer's self-reported hostname (display-only), or null. Only valid
/// after `waitHandshake` has returned successfully.
pub fn peerHostname(self: *const Connection) ?[:0]const u8 {
    return self.peer_hostname;
}

/// The peer's self-reported build stamp ("YYYYMMDD-<hash>"), or null (an
/// older agent that doesn't advertise it). Only valid after `waitHandshake`
/// has returned successfully.
pub fn peerBuildVersion(self: *const Connection) ?[:0]const u8 {
    return self.peer_build_version;
}

/// The pty flavour the peer spawns its children on (T471), or null from an
/// agent too old to report one. Only valid after `waitHandshake` has
/// returned successfully — a remote pane reads it once its pane is live.
pub fn peerPtyFlavor(self: *const Connection) ?protocol.PtyFlavor {
    return self.peer_pty_flavor;
}

/// Store the handshake outcome and wake `waitHandshake`. First writer wins so
/// a racing `shutdown` doesn't clobber a real result.
pub fn completeHandshake(self: *Connection, result: protocol.ProtocolError!protocol.Negotiated) void {
    self.state_mutex.lock();
    defer self.state_mutex.unlock();
    if (self.handshake_done.isSet()) return;
    self.negotiated = result;
    self.handshake_done.set();
}

/// Route one inbound DATA chunk for `channel` into its ring, applying the §7.3
/// sequence-anchored resync discard and §4.3 FLOW{pause} emission.
///
/// Resync (§7.3): if the channel's pane has `resync_active` with a `discard_below`
/// watermark `W`, we push only the bytes whose ABSOLUTE offset is `> W`. The chunk
/// spans `[byte_offset, byte_offset + len)`:
///   - ends at/below `W` (`byte_offset + len <= W`) → drop the whole chunk;
///   - straddles `W` → drop the prefix, push the suffix `(W - byte_offset ..]`;
///   - starts above `W` → push whole (and we can disarm resync — watermark passed).
/// This is byte-accurate, not whole-frame-approximate. We track no separate
/// `applied_offset` beyond `discard_below` because the watermark fully determines
/// the cut and the agent guarantees in-order, gap-free DATA after the snapshot.
///
/// FLOW (§4.3): when the channel-table push reports `send_pause` (ring crossed
/// high-water), emit one `FLOW{channel, pause}` on the control lane. FLOW{resume}
/// is emitted by the pane's CONSUMER thread once it drains back under low-water
/// (a later increment, in `termio.Remote`) — NOT here.
pub fn routeInboundData(
    self: *Connection,
    channel: u128,
    byte_offset: u64,
    bytes: []const u8,
    kind: InboundKind,
) void {
    var to_push = bytes;
    // The absolute offset of the first byte we actually push. Moves up with
    // the resync trim below so the stream position we record names the bytes
    // that landed, not the ones we dropped.
    var push_at = byte_offset;
    // The pane `beginRoute` counted this frame against (T1999), if any.
    var begun: ?*Pane = null;

    // Consult the per-channel resync watermark (separate lock from the table).
    self.panes_mutex.lock();
    if (self.panes.get(channel)) |pane| {
        // A REPAINT is never a duplicate of anything the client already has —
        // it is the agent's own paint of the CURRENT screen (or its sentence
        // about a hole), synthesized for this attach. So it bypasses the
        // resync trim entirely: there is nothing here to discard, and
        // nothing that should disarm a watermark the real replay has not
        // crossed yet.
        if (pane.resync_active and kind == .data) {
            // §7.3: discard every byte whose ABSOLUTE offset is <= W; keep offset
            // > W. The first absolute offset we keep is `keep_from = W + 1`.
            const keep_from = pane.discard_below + 1;
            const chunk_end = byte_offset +% bytes.len; // exclusive
            if (chunk_end <= keep_from) {
                // Last byte's offset (chunk_end-1) is still <= W: drop it all,
                // stay armed for the next chunk.
                self.panes_mutex.unlock();
                return;
            } else if (byte_offset < keep_from) {
                // Straddles: drop the prefix below `keep_from`, push the suffix.
                const drop: usize = @intCast(keep_from - byte_offset);
                to_push = bytes[drop..];
                push_at = keep_from;
                pane.resync_active = false; // watermark crossed
            } else {
                // Starts at/above `keep_from`: keep whole, disarm.
                pane.resync_active = false;
            }
        }
        // Past every early return: from here the frame WILL be pushed, and
        // its position published by `advanceStreamPos`.
        pane.beginRoute();
        begun = pane;
    }
    self.panes_mutex.unlock();

    // Route the (possibly trimmed) bytes; `.unknown` (stale/hostile channel) is
    // dropped. On a high-water crossing, emit a single FLOW{pause}.
    const res = self.channels.pushTo(channel, to_push);
    // How many of those bytes the pane will actually see. A `.buffered` push
    // is held in the pre-registration buffer and flushed by `register`, so
    // all of it counts; a `.unknown` push went nowhere.
    const accepted: usize = switch (res) {
        .unknown => 0,
        .buffered => to_push.len,
        .routed => |push| push.written,
    };
    // `.buffered` says the bytes are real and the pane simply does not exist
    // yet, so their position is remembered for it (T804); `.unknown` went
    // nowhere and is remembered for nobody.
    self.advanceStreamPos(channel, push_at, accepted, kind, res == .buffered, begun);
    switch (res) {
        // `.unknown` (dropped) can no longer occur for a live-but-unregistered
        // channel: `pushTo` buffers those in the pre-registration buffer
        // (`.buffered`) and `register` flushes them (T06c). Both need no FLOW.
        .unknown, .buffered => {},
        .routed => |push| {
            if (push.send_pause) {
                var buf: [protocol.Flow.encoded_len]u8 = undefined;
                const flow: protocol.Flow = .{ .channel = channel, .op = .pause };
                _ = flow.encodeInto(&buf);
                // Best-effort: a dead link surfaces via the readers' EOF path.
                self.writeControl(.flow, protocol.control_channel, &buf) catch {};
            }
        },
    }
}

/// Publish the pane's absolute stream position after a routed frame (T739).
/// Separate from the resync lookup above because it must run AFTER the push,
/// with the count the ring accepted in hand, and the panes lock must not be
/// held across that push.
pub fn advanceStreamPos(
    self: *Connection,
    channel: u128,
    push_at: u64,
    accepted: usize,
    kind: InboundKind,
    buffered: bool,
    begun: ?*Pane,
) void {
    // One line per injected repaint — which is at most one per ATTACH, and
    // the only place the size of the agent's injection is visible at all.
    if (kind == .repaint) std.log.scoped(.remote_conn).info(
        "repaint frame: {d} byte(s) at offset {d} (not stream position)",
        .{ accepted, push_at },
    );
    self.panes_mutex.lock();
    defer self.panes_mutex.unlock();
    if (self.panes.get(channel)) |pane| {
        pane.finishRoute(streamPosAfter(
            pane.stream_pos.load(.monotonic),
            push_at,
            accepted,
            kind == .repaint,
        ), begun == pane);
        return;
    }
    // No pane yet, but the bytes are held for one (T804). Keep the position
    // they imply so `trackPane` can adopt it; a failed `getOrPut` simply
    // degrades to the pre-T804 behavior of forgetting it.
    if (!buffered) return;
    const gop = self.early_stream_pos.getOrPut(self.alloc, channel) catch return;
    if (!gop.found_existing) gop.value_ptr.* = 0;
    gop.value_ptr.* = streamPosAfter(
        gop.value_ptr.*,
        push_at,
        accepted,
        kind == .repaint,
    );
}

/// Route one inbound data-lane frame to its pane: decode the DATA payload and
/// hand the child bytes to `routeInboundData`. Anything that is not DATA or
/// DATA_REPAINT is ignored, as is a malformed payload. Never blocks: the ring
/// push and a FLOW{pause} enqueue are both non-blocking, which is what lets a
/// demux pump call this on its own thread without stalling the control lane
/// behind it (T3016). `frame.payload` is only borrowed for the call.
pub fn deliverDataFrame(self: *Connection, frame: protocol.Frame) void {
    // `data_repaint` (0x15) carries the same payload and is rendered
    // identically; what differs is that its bytes are the agent's own paint
    // rather than the session's stream, so they advance no offset (T739).
    // Only an agent that negotiated `repaint_data` ever sends it.
    const kind: InboundKind = switch (frame.type) {
        .data => .data,
        .data_repaint => .repaint,
        else => return, // ignore anything else on this lane
    };
    const dp = protocol.DataPayload.decode(frame.payload) catch return;
    self.routeInboundData(frame.channel, dp.byte_offset, dp.bytes, kind);
}

/// The data reader. Loops read → push → drain. For each DATA frame, decode the
/// payload and route the raw child bytes via `routeInboundData` (resync discard
/// §7.3 + FLOW{pause} §4.3). An unknown channel id is dropped (§15 M3 — never
/// crash). Non-DATA frames on the data stream are ignored. Exits on EOF/error.
pub fn dataReaderLoop(self: *Connection) void {
    var reader = protocol.Reader.init(self.alloc, self.encoding);
    defer reader.deinit();
    var scratch: [read_buf_size]u8 = undefined;

    while (true) {
        while (reader.next() catch {
            self.signalTransportError();
            return;
        }) |frame| self.deliverDataFrame(frame);
        const n = self.data.read(&scratch) catch {
            self.signalTransportError();
            return;
        };
        if (n == 0) {
            self.signalTransportError();
            return; // EOF
        }
        reader.push(scratch[0..n]) catch {
            self.signalTransportError();
            return;
        };
    }
}

// --- Heartbeat driver (increment 2, §6.4) --------------------------------

/// The heartbeat thread. Waits for the handshake, then every `interval_ms`:
///   1. If a prior PING is still outstanding (no PONG arrived since), count it as
///      a missed interval and drive `LinkState.onHeartbeatMissed`.
///   2. Stamp and send a fresh PING (new hb_seq + send_ms) on the control lane.
///   3. Sleep on `hb_wake.timedWait(interval)` so `shutdown` wakes it immediately.
/// Exits when `closed` (woken via `hb_wake`).
pub fn heartbeatLoop(self: *Connection) void {
    // Don't heartbeat until the link is actually up. `waitHandshake` is unblocked
    // by `shutdown` too (with an error), so this also exits cleanly on an early
    // teardown.
    _ = self.waitHandshake() catch {
        return; // handshake failed or we're shutting down: nothing to ping.
    };

    const interval_ns = self.heartbeat_interval_ms *| std.time.ns_per_ms;
    while (true) {
        if (self.isClosed()) return;

        // (1) Account for an unanswered prior PING as a missed interval.
        self.hb_mutex.lock();
        if (self.hb_outstanding) {
            self.hb_missed +|= 1;
        }
        const missed = self.hb_missed;
        self.hb_mutex.unlock();
        if (missed > 0) {
            // Drive the FSM with the running missed count (§5.1 thresholds).
            self.onMissed(missed);
        }

        // (2) Stamp and send a fresh PING. hb_seq is OWNED here (not frame_seq).
        const send_ms = self.clock.now();
        self.hb_mutex.lock();
        self.hb_seq +%= 1;
        const seq = self.hb_seq;
        self.hb_pending_seq = seq;
        self.hb_pending_send_ms = send_ms;
        self.hb_outstanding = true;
        self.hb_mutex.unlock();

        var buf: [Heartbeat.encoded_len]u8 = undefined;
        const ping: Heartbeat = .{ .hb_seq = seq, .send_ms = send_ms };
        _ = ping.encodeInto(&buf);
        // A write failure here is observed by the readers' EOF/error path which
        // drives the FSM; the heartbeat just keeps its bookkeeping consistent.
        self.writeControl(.ping, protocol.control_channel, &buf) catch {};

        // (3) Sleep until the next tick or an immediate shutdown wake.
        self.hb_wake.timedWait(interval_ns) catch {
            // Timed out → next interval. (A set event means shutdown: loop top
            // sees `closed` and exits.)
            continue;
        };
        // Event was set (shutdown). Exit promptly.
        return;
    }
}

/// Apply a running missed-count to the FSM via the serialized transition path.
/// Wrapped because `withLink` needs a `fn(*LinkState)` and we must close over the
/// count — a tiny per-call closure struct does that.
pub fn onMissed(self: *Connection, missed: u32) void {
    self.state_mutex.lock();
    defer self.state_mutex.unlock();
    const old = self.link.state;
    self.link.onHeartbeatMissed(missed);
    const new = self.link.state;
    if (new != old) {
        if (self.state_handler) |h| h(self.state_handler_ctx, self, old, new);
    }
}

/// Lock-free-ish read of the closed flag (under `write_mutex`, like the writer).
pub fn isClosed(self: *Connection) bool {
    self.write_mutex.lock();
    defer self.write_mutex.unlock();
    return self.closed;
}
