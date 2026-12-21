const connection = @import("connection.zig");

const std = @import("std");
const protocol = @import("protocol.zig");
const ring = @import("inbound_ring.zig");

const AbandonedRpc = connection.AbandonedRpc;
const Allocator = connection.Allocator;
const Connection = connection.Connection;
const PendingRpc = connection.PendingRpc;
const RpcCanceller = connection.RpcCanceller;
const abandoned_cap = connection.abandoned_cap;
const assert = connection.assert;

/// The result of an `rpcCall`: the duped reply payload (caller frees) plus the
/// channel the reply actually arrived on (the agent-authoritative session channel
/// for OPEN/ATTACH; equal to the request channel otherwise).
/// `type` is the frame that satisfied the call — equal to `want` except for
/// a refused OPEN, which answers `.open_failed` (T469).
pub const RpcResult = struct { payload: []u8, channel: u128, type: protocol.FrameType };

/// Issue a control-channel RPC and block until the matching reply (`want`)
/// arrives, or the link closes. Parks a stack-owned `PendingRpc` and waits on its
/// event.
///
/// Correlation (§4.2): OPEN/ATTACH replies are **channel-authoritative** — the
/// agent mints its own session channel and sends OPENED/ATTACHED on it, so the
/// reply does NOT come back on `channel`. For those we register a single
/// by-reply-type slot (`pending_opened`/`pending_attached`) that
/// `deliverRpcReply` matches by reply type and stamps with the agent's channel.
/// Every other RPC correlates by the request `channel` via `pending` (the
/// same-channel case, used by the loopback mock agents). On return,
/// `RpcResult.channel` is the channel the caller should adopt.
/// `timeout_ns` bounds how long we park on the reply (null ⇒ wait forever).
/// A timeout returns `error.Timeout`; the slot is removed by the trailing
/// `defer` exactly as on the success path, so a late reply is safely dropped.
/// `canceller` (optional) lets another thread abort this call early via
/// `cancelRpcsFor` — `error.Cancelled` — used by surface teardown so a
/// parked OPEN/ATTACH never wedges the join of the pane's IO thread.
pub fn rpcCall(
    self: *Connection,
    channel: u128,
    req: protocol.FrameType,
    want: protocol.FrameType,
    payload: []const u8,
    timeout_ns: ?u64,
    canceller: ?*const RpcCanceller,
) !RpcResult {
    return self.rpcCallCorrelated(channel, req, want, payload, timeout_ns, canceller, .{});
}

/// What a by-type (OPEN/ATTACH) request tells `deliverRpcReply` about
/// itself so that a LATE reply to it is recognised (T3254). `req_id` must
/// be the id already written into `payload` (null when the agent does not
/// echo); `session_id` is the session an ATTACH names.
pub const ByTypeCorrelation = struct {
    req_id: ?u64 = null,
    session_id: ?[]const u8 = null,
};

pub fn rpcCallCorrelated(
    self: *Connection,
    channel: u128,
    req: protocol.FrameType,
    want: protocol.FrameType,
    payload: []const u8,
    timeout_ns: ?u64,
    canceller: ?*const RpcCanceller,
    corr: ByTypeCorrelation,
) !RpcResult {
    // Every RPC's reply type must be DECLARED as one (T403). This is the
    // half of the guard that bites when somebody adds an RPC and forgets
    // the reply side: the control reader dispatches from
    // `protocol.isRpcReply`, so an undeclared reply is silently ignored
    // there and the caller here waits out its whole timeout — the T96
    // shape, which read like a hang in the agent and was a missing arm in
    // the client. Asserting at the REQUEST end turns that into a loud
    // failure on the first call in any lane, instead of a stall nobody
    // sees until they time a real round trip on a box.
    assert(protocol.isRpcReply(want));

    var slot: PendingRpc = .{
        .want = want,
        .reply_channel = channel,
        .canceller = canceller,
        .req_id = corr.req_id,
        .session_id = corr.session_id,
    };

    // Fail fast if our owner was already cancelled (the surface is being
    // freed) so we don't queue behind another pane's in-flight by-type RPC
    // on `open_rpc_mutex` below just to be cancelled afterward.
    if (canceller) |c| if (c.isCancelled()) return error.Cancelled;

    // OPEN/ATTACH correlate by reply type (the agent picks the reply channel);
    // all other RPCs correlate by the request channel.
    const by_type = want == .opened or want == .attached;

    // Serialize by-type RPCs so the single `pending_opened`/`pending_attached`
    // slot is never contended. Rapid splits/tabs/windows on a remote machine
    // fire several OPENs concurrently (each pane on its own IO thread); they
    // now queue here and each completes in turn instead of the loser failing
    // with `error.RpcInFlight`. Acquired OUTSIDE `rpc_mutex` (see field doc).
    if (by_type) self.open_rpc_mutex.lock();
    defer if (by_type) self.open_rpc_mutex.unlock();

    self.rpc_mutex.lock();
    if (self.rpc_closed) {
        // Already shutting down: don't park (we'd hang — `failPendingRpcs` has
        // run). Fail fast under the same lock that gates registration.
        self.rpc_mutex.unlock();
        return error.ConnectionClosed;
    }
    if (by_type) {
        // `open_rpc_mutex` guarantees exclusivity here, so the slot is free.
        // (Assert rather than fail: a non-null slot would be a serialization
        // bug, not a recoverable in-flight collision.)
        assert(if (want == .opened) self.pending_opened == null else self.pending_attached == null);
        if (want == .opened) self.pending_opened = &slot else self.pending_attached = &slot;
    } else {
        if (self.pending.contains(channel)) {
            self.rpc_mutex.unlock();
            return error.RpcInFlight;
        }
        self.pending.put(self.alloc, channel, &slot) catch |e| {
            self.rpc_mutex.unlock();
            return e;
        };
    }
    self.rpc_mutex.unlock();
    // From here, always remove our slot before returning. For a by-type
    // slot that also records, atomically with the removal, whether the
    // agent still owes this request an answer (T3254).
    defer {
        self.rpc_mutex.lock();
        if (by_type) {
            self.releaseByTypeSlotLocked(&slot);
        } else {
            _ = self.pending.remove(channel);
        }
        self.rpc_mutex.unlock();
    }

    // Re-check cancellation now that the slot is registered. This closes the
    // register-vs-cancel race: `cancelRpcsFor` walks the slots under
    // `rpc_mutex`, so either it ran BEFORE our registration (then the flag —
    // stored before the walk — is visible here and we bail) or it runs after
    // (then it finds our slot and sets `done`). Either way we never park
    // uncancellably. The trailing `defer` removes the slot.
    if (canceller) |c| if (c.isCancelled()) return error.Cancelled;

    try self.writeControl(req, channel, payload);
    slot.sent = true;
    if (timeout_ns) |ns| {
        slot.done.timedWait(ns) catch {
            // The agent never replied in time (e.g. the remote command
            // failed to spawn, so no OPENED is coming). Fail rather than
            // wedge the caller.
            //
            // Decide that under `rpc_mutex`, because the reply can land
            // between the wait expiring and here. If it did, it is ours:
            // take it (dropping it would leak the duped payload and, for a
            // by-type slot, throw away the session the agent just bound).
            // If it did not, release the slot NOW, in the same critical
            // section, so a reply arriving next is recognised as the late
            // answer to THIS request rather than as the next pane's
            // (T3254).
            self.rpc_mutex.lock();
            const answered = slot.answered;
            if (!answered and by_type) self.releaseByTypeSlotLocked(&slot);
            self.rpc_mutex.unlock();
            if (!answered) return error.Timeout;
            // `fillSlotLocked` publishes the result under the lock and
            // sets the event straight after releasing it.
            slot.done.wait();
        };
    } else {
        slot.done.wait();
    }
    const owned = try slot.result; // []u8 (caller-owned) or a PendingError
    return .{ .payload = owned, .channel = slot.reply_channel, .type = slot.reply_type };
}

/// True iff `got` is a legitimate terminal reply for a slot waiting on
/// `want`. Normally that is only the same type; the exceptions are the two
/// NEGATIVE replies — `open_failed` answers an `.opened` slot (T469) and
/// `attach_failed` answers an `.attached` slot (T657).
///
/// They are replies, not wrong-type frames, and the distinction is the
/// whole point: routed through `WrongReply` the caller would learn the
/// request failed but never why, which is the blank pane these tasks exist
/// to remove.
pub fn acceptsReply(want: protocol.FrameType, got: protocol.FrameType) bool {
    if (want == got) return true;
    if (want == .opened and got == .open_failed) return true;
    return want == .attached and got == .attach_failed;
}

/// Deliver a reply frame to a parked RPC caller. Called by the control reader's
/// internal handler. Correlation order (§4.2):
///   1. By the reply's `Frame.channel` via `pending` (same-channel RPCs — the
///      loopback mock agents echo OPENED/ATTACHED on the request channel).
///   2. If that misses and the frame is OPENED/ATTACHED, by reply *type* via the
///      single by-type slot — this is the **channel-authoritative** real-agent
///      path: the agent minted its own session channel and replied on it. We
///      stamp the agent's channel into `slot.reply_channel` so the caller adopts
///      it as the pane's data channel.
/// Dupes the payload into the slot (the caller frees it), or stores `WrongReply`
/// on a type mismatch, then sets the slot's event. Returns true if it consumed a
/// waiter.
pub fn deliverRpcReply(self: *Connection, frame: protocol.Frame) bool {
    // Which by-type slot this frame could answer, if it is an OPEN/ATTACH
    // reply at all. A refusal is the request's answer, so it goes to the
    // same slot (T469 / T657).
    const by_type_want: ?protocol.FrameType = switch (frame.type) {
        .opened, .open_failed => .opened,
        .attached, .attach_failed => .attached,
        else => null,
    };
    // Read the reply's correlation id (and whether it bound a session)
    // BEFORE taking the lock: it is a JSON parse.
    const peek: ReplyPeek = if (by_type_want != null) ReplyPeek.of(self.alloc, frame) else .{};

    self.rpc_mutex.lock();
    // 1. By the reply's `Frame.channel` via `pending` (same-channel RPCs —
    //    the loopback mock agents echo OPENED/ATTACHED on the request
    //    channel). Unchanged by T3254: a same-channel reply cannot be late
    //    for anybody else, because every request mints its own channel.
    if (self.pending.get(frame.channel)) |slot| {
        self.fillSlotLocked(slot, frame);
        return true;
    }
    const want = by_type_want orelse {
        self.rpc_mutex.unlock();
        return false;
    };

    // 2. The channel-authoritative real-agent path. The agent chose
    //    `frame.channel`, so the reply cannot be matched by channel; match
    //    it to its REQUEST instead (T3254). Before this it was matched by
    //    type alone, so a reply that arrived after its request had timed
    //    out was handed to the next request of that type, which adopted
    //    the wrong session.
    const current: ?*PendingRpc = if (want == .opened) self.pending_opened else self.pending_attached;
    var stray_session: ?[]const u8 = null;
    var stray_entry: AbandonedRpc = undefined;
    const owner: ?*PendingRpc = owner: {
        if (peek.req_id) |id| {
            // The agent echoed an id: it names exactly one request.
            if (current) |s| if (optEql(s.req_id, id) and !s.answered) break :owner s;
            if (self.takeAbandonedLocked(want, id)) |e| {
                stray_entry = e;
                stray_session = stray_entry.sessionId();
            }
            break :owner null;
        }
        // No id (an agent that does not echo): replies come back in
        // request order, so one owed by a request given up on EARLIER is
        // this one.
        if (self.takeAbandonedLocked(want, null)) |e| {
            stray_entry = e;
            stray_session = stray_entry.sessionId();
            break :owner null;
        }
        if (self.abandoned_uncounted[abandonedIndex(want)] > 0) {
            self.abandoned_uncounted[abandonedIndex(want)] -= 1;
            break :owner null;
        }
        if (current) |s| if (!s.answered) break :owner s;
        break :owner null;
    };

    if (owner) |slot| {
        if (!slot.done.isSet()) {
            // Stamp the agent's channel so the caller adopts it as the
            // pane's data channel.
            slot.reply_channel = frame.channel;
            self.fillSlotLocked(slot, frame);
            return true;
        }
        // Its request was cancelled (the pane is being torn down) before
        // the answer came: this IS that answer, so nothing further is owed,
        // but nobody will adopt what it bound.
        slot.answered = true;
        stray_session = slot.session_id;
    }

    // A stray: the answer to a request nobody is waiting on any more.
    _ = self.stray_replies.fetchAdd(1, .monotonic);
    // Undo what it bound, or the agent keeps streaming a session to a
    // channel no pane reads and reports it as attached, which a later
    // restore probe reads as "held by a live window" and skips. Enqueued
    // under `rpc_mutex`, so no ATTACH can register-and-send in between and
    // have this DETACH land after it.
    if (self.strayNeedsDetachLocked(frame, peek, stray_session)) {
        self.writeControl(.detach, frame.channel, "") catch {};
        _ = self.stray_detaches.fetchAdd(1, .monotonic);
    }
    self.rpc_mutex.unlock();
    return true;
}

/// The parts of an OPEN/ATTACH reply `deliverRpcReply` needs before it
/// knows whose reply it is (T3254). Every field degrades to "unknown": a
/// payload that does not parse is a reply with no id that bound nothing.
pub const ReplyPeek = struct {
    req_id: ?u64 = null,
    /// The reply bound a live session to this connection (OPENED, or an
    /// ATTACHED with `status == .alive`).
    bound: bool = false,

    fn of(alloc: Allocator, frame: protocol.Frame) ReplyPeek {
        const Shape = struct {
            req_id: ?u64 = null,
            status: ?protocol.Attached.AttachStatus = null,
        };
        const p = protocol.parseJson(Shape, alloc, frame.payload) catch return .{};
        defer p.deinit();
        return .{
            .req_id = p.value.req_id,
            .bound = switch (frame.type) {
                .opened => true,
                .attached => p.value.status == .alive,
                else => false,
            },
        };
    }
};

/// Fill `slot` from `frame` and wake its caller. Called with `rpc_mutex`
/// held; RELEASES it (the event is set after the unlock, as before).
pub fn fillSlotLocked(self: *Connection, slot: *PendingRpc, frame: protocol.Frame) void {
    // Fill the result under the lock so it is published before `done.set()`.
    slot.reply_type = frame.type;
    slot.answered = true;
    if (!acceptsReply(slot.want, frame.type)) {
        slot.result = error.WrongReply;
    } else if (self.alloc.dupe(u8, frame.payload)) |owned| {
        slot.result = owned;
    } else |_| {
        slot.result = error.MalformedReply;
    }
    const done = &slot.done;
    self.rpc_mutex.unlock();
    done.set();
}

/// Whether a stray reply's session must be DETACHed again. `rpc_mutex` held.
///
/// Only a reply that BOUND something needs undoing. An OPENED's channel is
/// one the agent minted for that request alone, so detaching it can touch
/// nothing else. An ATTACHED re-binds an existing session, so it is undone
/// only when we know which session it was and nothing else here wants it:
/// no ATTACH for the same session is in flight (its answer arrives on the
/// same channel AFTER this one, and the DETACH would land on top of it),
/// and no pane on this connection is already reading that channel.
pub fn strayNeedsDetachLocked(
    self: *Connection,
    frame: protocol.Frame,
    peek: ReplyPeek,
    session_id: ?[]const u8,
) bool {
    if (!peek.bound) return false;
    if (frame.channel == protocol.control_channel) return false;
    if (frame.type == .opened) return true;
    const sid = session_id orelse return false;
    if (self.pending_attached) |s| {
        if (!s.answered) if (s.session_id) |other| {
            if (std.mem.eql(u8, other, sid)) return false;
        };
    }
    const noop = struct {
        fn f(_: void, _: *ring.Channel) void {}
    }.f;
    return !self.channels.withChannel(frame.channel, {}, noop);
}

pub fn abandonedIndex(want: protocol.FrameType) usize {
    return if (want == .opened) 0 else 1;
}

/// Remove a by-type slot from its rendezvous and, when the agent still owes
/// it an answer, remember that (T3254). `rpc_mutex` held. Idempotent: it
/// runs at the timeout and again in `rpcCall`'s trailing defer.
pub fn releaseByTypeSlotLocked(self: *Connection, slot: *PendingRpc) void {
    if (slot.released) return;
    slot.released = true;
    if (slot.want == .opened) {
        if (self.pending_opened == slot) self.pending_opened = null;
    } else {
        if (self.pending_attached == slot) self.pending_attached = null;
    }
    // Answered, or never sent: nothing is owed.
    if (slot.answered or !slot.sent) return;
    // Without an id to match, the answer can only be recognised by count,
    // which is sound only if the agent answers every request (see
    // `agentAnswersEvery`). Otherwise leave it as it always was.
    if (slot.req_id == null and !self.agentAnswersEvery(slot.want)) return;
    if (self.abandoned_len == abandoned_cap) {
        // Full. An id-less request is still counted so the fallback stays
        // exact; one with an id is simply not remembered, and its reply is
        // dropped as unknown (still never mis-delivered: its id matches
        // nobody).
        if (slot.req_id == null) self.abandoned_uncounted[abandonedIndex(slot.want)] += 1;
        return;
    }
    var e: AbandonedRpc = .{ .want = slot.want, .req_id = slot.req_id };
    if (slot.session_id) |sid| {
        if (sid.len > 0 and sid.len <= AbandonedRpc.max_session_id_len) {
            @memcpy(e.session_buf[0..sid.len], sid);
            e.session_len = @intCast(sid.len);
        }
    }
    self.abandoned[self.abandoned_len] = e;
    self.abandoned_len += 1;
}

/// Take the oldest abandoned request of `want`'s kind that a reply with
/// `req_id` answers: exactly that id, or (null) the oldest id-less one.
/// `rpc_mutex` held.
pub fn takeAbandonedLocked(self: *Connection, want: protocol.FrameType, req_id: ?u64) ?AbandonedRpc {
    var i: usize = 0;
    while (i < self.abandoned_len) : (i += 1) {
        const e = self.abandoned[i];
        if (e.want != want) continue;
        if (!optEql(e.req_id, req_id)) continue;
        std.mem.copyForwards(
            AbandonedRpc,
            self.abandoned[i .. self.abandoned_len - 1],
            self.abandoned[i + 1 .. self.abandoned_len],
        );
        self.abandoned_len -= 1;
        return e;
    }
    return null;
}

pub fn optEql(a: ?u64, b: ?u64) bool {
    if (a) |x| return if (b) |y| x == y else false;
    return b == null;
}

/// Fail every still-parked RPC caller registered with `canceller` with
/// `error.Cancelled`, leaving all other panes' in-flight RPCs on this shared
/// connection untouched. Safe to call from any thread (typically the GUI
/// thread tearing down one surface). The canceller must call
/// `canceller.cancel()` FIRST so an RPC racing its registration observes the
/// flag (see `rpcCall`); we only set the result + event here — the parked
/// caller removes its own slot.
pub fn cancelRpcsFor(self: *Connection, canceller: *const RpcCanceller) void {
    self.rpc_mutex.lock();
    defer self.rpc_mutex.unlock();
    var it = self.pending.valueIterator();
    while (it.next()) |slot_ptr| cancelSlot(slot_ptr.*, canceller);
    if (self.pending_opened) |slot| cancelSlot(slot, canceller);
    if (self.pending_attached) |slot| cancelSlot(slot, canceller);
}

/// Cancel one parked slot if it belongs to `canceller`. Must be called under
/// `rpc_mutex` (same publish discipline as `failPendingRpcs`).
pub fn cancelSlot(slot: *PendingRpc, canceller: *const RpcCanceller) void {
    if (slot.canceller != canceller) return;
    if (slot.done.isSet()) return;
    slot.result = error.Cancelled;
    slot.done.set();
}

/// Fail every still-parked RPC caller with `ConnectionClosed` (called by
/// `shutdown`). We only set the result + event; the caller removes its own slot.
pub fn failPendingRpcs(self: *Connection) void {
    self.rpc_mutex.lock();
    // Latch closed so any RPC that registers AFTER this iteration fails fast in
    // `rpcCall` rather than parking forever (the register-vs-shutdown race).
    self.rpc_closed = true;
    var it = self.pending.valueIterator();
    while (it.next()) |slot_ptr| {
        const slot = slot_ptr.*;
        if (!slot.done.isSet()) {
            slot.result = error.ConnectionClosed;
            slot.done.set();
        }
    }
    // Also fail any parked OPEN/ATTACH waiter correlated by reply type.
    for ([_]?*PendingRpc{ self.pending_opened, self.pending_attached }) |maybe| {
        if (maybe) |slot| {
            if (!slot.done.isSet()) {
                slot.result = error.ConnectionClosed;
                slot.done.set();
            }
        }
    }
    self.rpc_mutex.unlock();
}
