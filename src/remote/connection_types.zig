//! The connection's request slots, remote pane handle and RPC reply types
//! (T4463), split out of connection.zig and re-exported there, so every
//! importer still names them as `connection.X`.

const connection = @import("connection.zig");

const std = @import("std");
const protocol = @import("protocol.zig");
const ring = @import("inbound_ring.zig");

const Allocator = connection.Allocator;

// -----------------------------------------------------------------------------
// Channel / session lifecycle (increment 3, §3.3/§4.2/§7.3)
// -----------------------------------------------------------------------------

/// A request/response correlation slot for a control-channel RPC that has a reply
/// (OPEN→OPENED, ATTACH→ATTACHED, §4.2). The caller parks on `done`; the control
/// reader, when it sees the matching reply frame, fills `result` and sets `done`.
/// Keyed by the request/reply `Frame.channel` in `Connection.pending` (one
/// outstanding RPC per channel id — OPEN and ATTACH never race on the same fresh
/// channel id).
///
/// `result` is one of:
///   - `error.ConnectionClosed` — set by `shutdown` to unblock a parked caller.
///   - `error.MalformedReply`   — the reply payload failed to parse.
///   - a duped, caller-owned payload slice (`[]u8`) — the raw JSON of the reply,
///     which the waking caller parses (and frees) on its own thread so no parsing
///     happens on the control reader.
pub const PendingRpc = struct {
    done: std.Thread.ResetEvent = .{},
    /// Filled by the responder (control reader) before `done.set()`. The expected
    /// reply frame type, so a wrong-type reply on the channel is rejected.
    want: protocol.FrameType,
    /// The result. `null` until filled. The payload bytes are heap-owned by the
    /// connection allocator and become the caller's to free on success.
    result: PendingError![]u8 = error.ConnectionClosed,
    /// The channel the reply frame actually arrived on (filled by `deliverRpcReply`
    /// before `done.set()`). For OPEN/ATTACH the agent is **channel-authoritative**:
    /// it mints its OWN session channel and replies OPENED/ATTACHED on THAT channel
    /// (not the channel the request was sent on). The caller adopts this as the
    /// pane's data-channel id. For a same-channel reply it simply equals the request
    /// channel.
    reply_channel: u128 = 0,
    /// The frame type that actually satisfied this slot (filled by
    /// `deliverRpcReply` before `done.set()`). Normally equals `want`; it
    /// differs for the one reply that is legitimately a DIFFERENT type — a
    /// refused OPEN answers `.open_failed` to a slot waiting on `.opened`
    /// (T469), and the caller has to be able to tell the two apart before it
    /// parses the payload as an `Opened`.
    reply_type: protocol.FrameType = .hello,
    /// The cancellation token this RPC was issued with (or null). Lets
    /// `cancelRpcsFor` wake exactly the callers owned by one tearing-down pane
    /// without touching other panes' in-flight RPCs on the shared connection.
    canceller: ?*const RpcCanceller = null,

    // --- T3254: late-reply bookkeeping for the by-type (OPEN/ATTACH) slots ---
    // All four are read and written under `rpc_mutex`, except `sent`, which only
    // the owning `rpcCall` thread touches.

    /// The id this request carried (`Open.req_id`/`Attach.req_id`), or null
    /// when the agent did not negotiate `reply_correlation`.
    req_id: ?u64 = null,
    /// The session an ATTACH named (borrowed from the caller for the call's
    /// lifetime). Lets a stray ATTACHED be detached without touching a
    /// session another in-flight ATTACH is about to re-bind.
    session_id: ?[]const u8 = null,
    /// A reply was consumed FOR this request — delivered, or recognised as its
    /// answer after it had already been cancelled. Either way the agent owes
    /// it nothing further.
    answered: bool = false,
    /// The request frame was enqueued, so the agent owes it an answer.
    sent: bool = false,
    /// `releaseByTypeSlotLocked` already ran (it runs at the timeout AND in the
    /// trailing defer; only the first counts).
    released: bool = false,

    const PendingError = error{ ConnectionClosed, MalformedReply, WrongReply, Timeout, Cancelled };
};

/// A by-type request (OPEN/ATTACH) that was given up on — timed out, cancelled
/// — while the agent still owed it an answer (T3254). Remembered so that the
/// answer, when it does arrive, is recognised as stray instead of being handed
/// to the NEXT request of the same type, which would adopt the wrong session.
pub const AbandonedRpc = struct {
    want: protocol.FrameType,
    req_id: ?u64,
    session_buf: [max_session_id_len]u8 = undefined,
    /// 0 ⇒ no session recorded (an OPEN, or an id too long to keep).
    session_len: u8 = 0,

    pub const max_session_id_len = 64;

    pub fn sessionId(self: *const AbandonedRpc) ?[]const u8 {
        return if (self.session_len == 0) null else self.session_buf[0..self.session_len];
    }
};

/// How many abandoned requests a connection remembers. Each one is a request
/// that waited out a 10 s timeout, so sixteen outstanding at once is already a
/// link in serious trouble. Past it a request is only COUNTED
/// (`Connection.abandoned_uncounted`), so its reply is still recognised as
/// stray — just without the session it named, which costs the DETACH, never a
/// mis-delivery.
pub const abandoned_cap = 16;

/// A cancellation token for session-establishing RPCs (OPEN/ATTACH). One lives
/// on each `termio.Remote` backend so the GUI thread can abort that pane's
/// blocking RPC BEFORE joining the pane's IO thread (`Surface.deinit`).
///
/// Why: an ATTACH/OPEN sent onto a link that silently died (a WSS transport
/// that will never deliver another byte does NOT error the readers, so nothing
/// fails the parked slot) waits out the full `rpc_open_timeout_ns`. Freeing
/// such a surface joins its IO thread, which is parked inside that wait — the
/// GUI thread beachballed for the whole timeout, and during reconnect churn
/// (a new doomed ATTACH every cycle) that is effectively a permanent hang.
/// This token is the remote analogue of local Exec's quit pipe: signal first,
/// then join.
///
/// Usage: the canceller thread calls `cancel()` then `Connection.cancelRpcsFor`.
/// `rpcCall` checks the flag after registering its slot, so the pair is
/// race-free: a slot registered before the cancel walk is woken by the walk; a
/// slot registered after it observes the flag and fails fast.
pub const RpcCanceller = struct {
    cancelled: std.atomic.Value(bool) = .init(false),

    pub fn cancel(self: *RpcCanceller) void {
        self.cancelled.store(true, .release);
    }

    pub fn isCancelled(self: *const RpcCanceller) bool {
        return self.cancelled.load(.acquire);
    }
};

/// Default timeout for a session-establishing RPC (OPEN / ATTACH). If the agent
/// never replies — e.g. the requested remote command fails to spawn so the agent
/// sends no OPENED — the RPC MUST NOT block its caller (the pane's IO thread)
/// forever: that wedges the surface (blank, never drains) and the app's quit
/// (the IO thread can't join). We bound the wait so a failed OPEN surfaces as an
/// error the backend handles (DETACH + give up) instead of a deadlock.
pub const default_rpc_open_timeout_ns: u64 = 10 * std.time.ns_per_s;

/// A remote pane handle (§3.3): one opened/attached session's client-side state.
/// Heap-allocated and owned by the `Connection` (created by `openChannel`/
/// `attachChannel`, freed by `closeChannel`/`detachChannel`). A future
/// `termio.Remote` pane drives input through `writeInput` and drains output from
/// `ring`.
///
/// ## Ownership / teardown contract (§3.4)
/// The connection's data reader pushes inbound DATA into `ring` under the channel
/// table lock. The pane's consumer (the future `termio.Remote` IO thread) drains
/// `ring`. Teardown order is strict (mirrors §3.4 and `ChannelTable`'s invariant):
///   1. The consumer STOPS draining `ring` (and is joined by its owner).
///   2. The owner calls `closeChannel`/`detachChannel`, which deregisters the
///      channel under the table lock — after which no in-flight `pushTo` can touch
///      the ring — then frees the ring and the `Pane`.
/// Calling `closeChannel`/`detachChannel` while the consumer is still draining is a
/// use-after-free hazard and a programmer error.
pub const Pane = struct {
    /// The cryptographically-random channel id (§7.1) minted at open/attach. Never
    /// reused for another session.
    id: u128,
    /// The agent-assigned session id (duped, connection-owned). Empty for a pane
    /// whose attach did not yield one (e.g. `not_found`).
    session_id: []u8,
    /// The child pid reported by OPENED / ATTACHED(alive) / RELAUNCHED (0 when
    /// the agent pre-dates the ATTACHED.pid field or the session has no child).
    pid: i64,
    /// The child's PTY slave path on the AGENT'S machine (wp3), duped and
    /// connection-owned (freed in `teardownPane`). Null when the agent didn't
    /// report one (older agent, Windows ConPTY, or a childless pane). NOTE: for
    /// a cross-machine connection this names a REMOTE tty — callers deciding to
    /// surface it locally (e.g. `+list --tty` matching) must gate on the
    /// connection being the local agent.
    tty: ?[]u8 = null,
    /// The inbound ring the pane's consumer drains. Connection-owned; registered in
    /// the channel table for the pane's lifetime.
    ring: *ring.Channel,
    /// Outbound byte offset (§4.2): advanced by `writeInput` per DATA frame so the
    /// agent can resync the *client→agent* stream. The pane owns this counter.
    out_offset: protocol.ByteOffset = .{},

    /// Inbound resync watermark (§7.3): DATA with absolute `byte_offset <=
    /// discard_below` is dropped; only the suffix with offset `> discard_below`
    /// lands in `ring`. 0 (the open-new default) discards nothing. Set by
    /// `attachChannel` to `last_byte_offset - 1` (the last byte the client
    /// already applied) so the agent's `[last_byte_offset, S)` gap-fill replay
    /// is KEPT — it is the missing terminal content — while overlapping
    /// already-applied bytes are dropped. Read by the data reader under
    /// `resync_mutex`; cleared (set to 0 conceptually "passed") once the watermark
    /// is crossed so the steady state takes the fast path.
    discard_below: u64 = 0,
    /// True until the inbound stream has advanced past `discard_below` (so the
    /// data reader can shortcut to "route normally" without per-frame compares).
    /// Guarded by `resync_mutex`.
    resync_active: bool = false,

    /// The absolute stream position of everything this connection has handed to
    /// the pane's ring — i.e. what the consumer's applied offset becomes once it
    /// has drained the ring empty (T739). Seeded to the offset the attach
    /// actually resumed from (0 for a fresh OPEN or a relaunch, which start a new
    /// stream at 0) and advanced from the DATA frames' own `byte_offset`, which
    /// is the position of record — NOT by counting bytes, because two of the
    /// things the agent sends are not stream bytes at all (`FrameType.data_repaint`).
    ///
    /// Monotonic: an injected repaint anchored below the position we have already
    /// covered leaves it alone. Advanced only by the bytes the ring actually
    /// ACCEPTED, so a push the ring had no room for (flow control failed to keep
    /// up) leaves the position short — the safe direction, which replays a byte
    /// twice rather than skipping it.
    ///
    /// Written by the data reader thread, read by the pane's IO thread; atomic
    /// for exactly that reason.
    stream_pos: std.atomic.Value(u64) = .init(0),

    /// Frames whose bytes may already be in the ring while `stream_pos` does not
    /// cover them yet (T1999). The data reader pushes a frame and only THEN
    /// learns how many bytes the ring accepted and publishes the position, so for
    /// a few microseconds the consumer can pop and parse a frame, pop again
    /// empty, and read a position that is one frame short. Adopting that put the
    /// pane's applied offset 16 bytes behind what it had parsed, and the next
    /// adoption 9 ms later snapped it forward again: the +16/-16 pairs, 313 of
    /// them in one log. A snapshot taken while this is non-zero is not adopted.
    route_inflight: std.atomic.Value(u32) = .init(0),
    /// The consumer met an in-flight frame on an empty pop and wants a wake once
    /// its position is published, so a pane that then goes idle still adopts —
    /// otherwise a repaint's counted bytes would sit in the applied offset (the
    /// T739 overshoot) until the next output.
    adopt_wanted: std.atomic.Value(bool) = .init(false),

    /// The absolute stream position handed to the ring so far. See `stream_pos`.
    pub fn streamPos(self: *const Pane) u64 {
        return self.stream_pos.load(.acquire);
    }

    /// What the consumer reads BEFORE its pop (T739/T1999): the position, and
    /// whether it is settled — no routed frame is between "bytes in the ring" and
    /// "position published". Only a settled snapshot followed by an empty pop
    /// proves every byte behind `pos` has been parsed.
    pub const StreamSnapshot = struct { pos: u64, settled: bool };

    pub fn streamSnapshot(self: *const Pane) StreamSnapshot {
        // In-flight first: a zero here synchronizes with `finishRoute`'s
        // decrement, which is ordered after its position store, so the position
        // read next is at least that frame's.
        const settled = self.route_inflight.load(.seq_cst) == 0;
        return .{ .pos = self.stream_pos.load(.acquire), .settled = settled };
    }

    /// Consumer: an empty pop met an unsettled snapshot. Ask the producer for a
    /// wake when the frame is published. Returns true when it ALREADY has been
    /// (the decrement raced past the request), so the caller retries now instead
    /// of waiting for a wake nobody will send.
    pub fn requestAdoptWake(self: *Pane) bool {
        self.adopt_wanted.store(true, .seq_cst);
        return self.route_inflight.load(.seq_cst) == 0;
    }

    /// Producer: a frame for this pane is about to be pushed (T1999). Must run
    /// before the push, so a consumer that sees the bytes also sees the count.
    pub fn beginRoute(self: *Pane) void {
        _ = self.route_inflight.fetchAdd(1, .seq_cst);
    }

    /// Producer: publish the position a routed frame reached. `counted` says
    /// this pane is the one `beginRoute` ran on (the lookup is repeated after the
    /// push, and a pane re-registered in between must not lose its own count).
    /// Wakes the consumer if it is waiting to adopt.
    pub fn finishRoute(self: *Pane, pos: u64, counted: bool) void {
        self.stream_pos.store(pos, .release);
        if (counted) {
            var cur = self.route_inflight.load(.monotonic);
            while (cur > 0) {
                cur = self.route_inflight.cmpxchgWeak(cur, cur - 1, .seq_cst, .monotonic) orelse break;
            }
        }
        if (self.adopt_wanted.swap(false, .seq_cst)) self.ring.waker.wake();
    }
};

/// Which kind of inbound frame the data lane delivered: the session's own byte
/// stream (`DATA`, 0x10) or an injected repaint the agent synthesized for this
/// attach (`DATA_REPAINT`, 0x15 — T739). Both are fed to the terminal; only the
/// first advances the stream position.
pub const InboundKind = enum { data, repaint };

/// The stream position after routing one inbound frame, given the position we
/// had (`current`), what the frame was anchored at, how many of its bytes the
/// ring ACCEPTED, and whether it was an injected repaint (T739).
///
/// Pure so the rule that decides the next re-attach's resume point is assertable
/// without a live agent, a ring, or a pane:
///
///   * a `data` frame's bytes ARE the stream, so it covers up to
///     `byte_offset + accepted`;
///   * a `repaint` frame's bytes are the agent's own paint anchored AT
///     `byte_offset`, so it covers up to `byte_offset` and no further —
///     this is the whole fix, and it cannot be inferred from the anchor
///     because the first LIVE frame after a repaint carries the same one;
///   * never backwards: a frame wholly below where we already are (a resync
///     leftover, a marker anchored at the resume point) leaves the position
///     alone rather than rewinding it into replayed history.
pub fn streamPosAfter(
    current: u64,
    byte_offset: u64,
    accepted: usize,
    repaint: bool,
) u64 {
    const covered = if (repaint) byte_offset else byte_offset +| accepted;
    return @max(current, covered);
}

/// The outcome of `attachChannel` (§3.3/§7.3). Surfaces everything the caller
/// needs to decide recovery tier (§7.4).
pub const AttachOutcome = struct {
    /// The pane handle. Non-null on `.alive` (the channel is registered and live);
    /// null on `.dead`/`.not_found` (nothing was registered — the caller gives up
    /// or relaunches; no `closeChannel` needed).
    pane: ?*Pane,
    /// Liveness tier from the agent (§7.4).
    status: protocol.Attached.AttachStatus,
    /// The byte offset the agent's replay anchor was captured at (§7.3; the
    /// gap-fill replay covers `[last_byte_offset, snapshot_at_offset)`).
    snapshot_at_offset: u64,
    /// The offset this attach actually resumed from (T532) — the caller's
    /// `last_byte_offset`, except when that was AHEAD of the agent's stream
    /// head, in which case it is the head (`Connection.resumeOffset`). The
    /// caller MUST use this, not what it passed in, as the absolute base for
    /// its own applied-byte accounting: keeping the phantom base would put
    /// every later `appliedOffset()` — and the manifest entry written from it —
    /// back in the future, and the next restore would freeze again.
    resume_offset: u64 = 0,
    /// `ATTACHED.attached_elsewhere` as it arrived on the wire — always false
    /// from every agent that has shipped (T703). §5.3 wrote it as "somebody
    /// else holds this, retry with `force = true`"; the agent re-binds a live
    /// session to the newest ATTACH instead, so there is nothing to retry and a
    /// live attach yields a pane regardless of this flag. Carried out because a
    /// future, capability-gated refusal would use the same name, and because a
    /// diagnostic is cheaper than re-deriving it from the frame.
    attached_elsewhere: bool,
    /// Present iff `status == .dead` (tombstone exit code, §7.1/§7.4).
    exit_code: ?i64,
    /// Set (with `status == .dead`) when the dead session is a RELAUNCHABLE
    /// tombstone the agent materialized from disk at start (§5.4 reboot floor,
    /// T12b) — the recorded argv/cwd can respawn it via `relaunchChannel`. A
    /// genuinely-exited child leaves this false. The caller uses it to decide
    /// whether to auto-relaunch (T12c) instead of showing an exited overlay.
    relaunchable: bool = false,
    /// The agent-authoritative session channel the `ATTACHED` reply arrived on
    /// (`rpc.channel`). Retained even for a dead attach (where no pane/ring is
    /// kept) so the caller can address a follow-up `relaunchChannel` at the
    /// SAME channel the agent will stream the respawned session on.
    channel: u128 = 0,
    rows: u16,
    cols: u16,
    /// The geometry the session's ring tail was drawn at before this attach
    /// resized it (0 = unknown / older agent). The caller replays the gap-fill
    /// at this geometry and then reflows to the live pane so the geometry-bound
    /// raw ring bytes land correctly (T106; mirrors `RelaunchOutcome.replay_cols`).
    replay_rows: u16 = 0,
    replay_cols: u16 = 0,
    /// Duped from the reply and owned here (null when the reply omitted them).
    cwd: ?[]u8,
    title: ?[]u8,
    /// The command the session was running, as the agent's recorded label
    /// (`protocol.Attached.argv`). Only a DEAD reply carries it, and only from
    /// an agent new enough to send it — it exists so the `restore` relaunch
    /// policy (T230) can name the command it is deliberately NOT re-running.
    /// Display text: never parsed, never executed.
    argv: ?[]u8 = null,
    /// The FOREGROUND command the agent last sampled inside the session's
    /// shell (`protocol.Attached.foreground_cmd`, T429) — set for a plain
    /// shell pane whose `argv` is null because the user TYPED the command.
    /// The notice prefers this over `argv`; an older agent omits it. Display
    /// text, same rules as `argv`.
    fg_cmd: ?[]u8 = null,
    alloc: Allocator,

    /// Free any owned strings (`cwd`/`title`/`argv`/`fg_cmd`). Does NOT free
    /// `pane` — a live pane is torn down via `closeChannel`/`detachChannel`.
    pub fn deinit(self: *AttachOutcome) void {
        if (self.cwd) |c| self.alloc.free(c);
        if (self.title) |t| self.alloc.free(t);
        if (self.argv) |a| self.alloc.free(a);
        if (self.fg_cmd) |f| self.alloc.free(f);
        self.* = undefined;
    }
};

/// The outcome of `relaunchChannel` (§5.4 reboot floor, T12c). A `RELAUNCH`
/// respawns a dead-but-relaunchable session in place and streams FRESH output
/// from offset 0, so a live pane (`ok == true`) comes back with no resync
/// watermark (unlike an attach, which gap-fills a retained ring).
pub const RelaunchOutcome = struct {
    /// The live pane on `ok == true`; null otherwise. Torn down via
    /// `detachChannel`/`closeChannel` like any other pane.
    pane: ?*Pane,
    /// The session is alive under `pid` and streaming on its channel.
    ok: bool,
    /// The agent still has the session id. `ok == false, found == false` ⇒
    /// reaped/unknown (the caller may fall back to a fresh OPEN); `ok == false,
    /// found == true` ⇒ present but not relaunchable, or the respawn failed.
    found: bool,
    /// The respawned child pid (0 when `!ok`).
    pid: i64,
    /// The agent already replayed pre-restart scrollback + the restart divider from
    /// a ring disk snapshot (§5.4 reboot scrollback, T13); the caller should NOT
    /// print its own divider. False when the agent had no snapshot (blank relaunch).
    replayed: bool = false,
    /// The width/height the replayed scrollback was drawn at (0 = unknown). The
    /// caller replays at this width then reflows to the live pane so in-place
    /// prompt redraws in the raw stream don't smear (§5.4).
    replay_cols: u16 = 0,
    replay_rows: u16 = 0,
    /// The absolute stream offset at which the respawned child's OWN output
    /// starts, i.e. the size of everything the agent queued ahead of it (T1264).
    /// 0 = nothing replayed, or an agent too old to say. See
    /// `protocol.Relaunched.replay_bytes`.
    replay_bytes: u64 = 0,
};

/// A caller-owned, deep copy of a `PROC_SNAPSHOT` reply (§9.3 process view). The
/// parsed JSON arena that backed the reply is freed inside `requestProcSnapshot`
/// before it returns, so every `Proc` and its `name`/`user`/`cmd` strings are duped
/// into the connection allocator and owned here. Free with `deinit`.
pub const OwnedProcSnapshot = struct {
    /// Host metrics sampled by the agent at snapshot time. `cpu_pct` may be 0 (a
    /// one-shot host read with no prior baseline — subscribe to live metrics for an
    /// accurate host CPU%); the rest (mem/ncpu/uptime) are instantaneous.
    host: protocol.HostMetrics,
    /// The process rows. Owned; `procs[i].name` is always set, `user`/`cmd` may be
    /// null. cpu_pct is per-core (see `agent/proc.zig`).
    procs: []protocol.Proc,
    /// The agent clipped the table to the requested limit.
    truncated: bool,
    /// The agent's own pid (root of the "ghoztty-spawned" descendant tree). 0 =
    /// unknown (agent pre-dates this field).
    agent_pid: i64 = 0,
    alloc: Allocator,

    /// Free the owned process slice and every string it owns.
    pub fn deinit(self: *OwnedProcSnapshot) void {
        for (self.procs) |p| {
            self.alloc.free(@constCast(p.name));
            if (p.user) |u| self.alloc.free(@constCast(u));
            if (p.cmd) |c| self.alloc.free(@constCast(c));
            if (p.tty) |t| self.alloc.free(@constCast(t));
        }
        self.alloc.free(self.procs);
        self.* = undefined;
    }
};

/// One session row from a `LIST_SESSIONS` RPC (T10), deep-copied out of the
/// transient parsed-JSON arena into caller memory. Mirrors `protocol.SessionInfo`
/// but owns every string (freed by `OwnedSessions.deinit`).
pub const OwnedSession = struct {
    id: []const u8,
    alive: bool,
    exit_code: ?i64,
    attached: bool,
    /// idle | busy | needs_input (owned).
    activity: []const u8,
    pid: i64,
    /// Owned; null when the agent had no title/cwd/argv for the session.
    title: ?[]const u8,
    cwd: ?[]const u8,
    argv: ?[]const u8,
    created_at: i64,
    last_activity: i64,
    /// True when the session is pinned against idle-TTL reaping (§7.1, T11).
    pinned: bool,
    /// True when the session is a relaunchable tombstone (materialized from disk
    /// at agent start, §5.4 reboot floor / T12b): `alive == false` but the recorded
    /// argv/cwd can revive it via RELAUNCH. A genuinely-exited child leaves this
    /// false (it carries an `exit_code` instead). Additive/optional — older agents
    /// omit the wire field, which decodes to false.
    relaunchable: bool = false,
    /// When the session last became continuously unattached (agent clock, ms),
    /// reported only while alive and unattached (T534). Null from an attached or
    /// dead row — and from an OLDER AGENT that never heard of the field, which is
    /// why every consumer treats null as "no clock", never as an error.
    unattached_since: ?i64 = null,
    /// True when the session's ConPTY, shell and kill-on-close job live in a
    /// separate `--pty-host` HOLDER process, so the shell outlives the agent
    /// (T905). What reads it is the non-destructive upgrade policy (T907): an
    /// agent can only replace itself once EVERY live session is holder-backed.
    /// Additive/optional — an older agent omits the wire field, which decodes to
    /// false, i.e. "legacy", which can only ever hold an upgrade back.
    holder_backed: bool = false,
    /// The command line of the foreground program running inside the session's
    /// shell right now (owned), sampled by the agent and cleared at the prompt
    /// (T429). Separate from `argv`, which is what the session was OPENED with:
    /// for a plain shell pane `argv` is null and this is what `+sessions` shows
    /// (T545). Null at an idle prompt — and from an older agent that never heard
    /// of the field, which reads the same and is the safe direction.
    fg_cmd: ?[]const u8 = null,
    /// The pane this session was opened for (owned) — `$GHOZTTY_PANE_ID` as the
    /// agent recorded it from the OPEN's env (T552). This is the session -> pane
    /// direction of the join `+list --json`'s `session_id` answers pane -> session,
    /// and the only one available with the app closed. Null for a session opened
    /// by an app that never baked the var, and from an older agent that never
    /// sent the field — which read the same and is the safe direction.
    pane_id: ?[]const u8 = null,
};

/// Caller-owned result of a `LIST_SESSIONS` RPC (T10). Every `OwnedSession` + its
/// strings are duped into `alloc` so the roster outlives the parsed-JSON arena.
/// Free with `deinit`.
pub const OwnedSessions = struct {
    sessions: []OwnedSession,
    alloc: Allocator,

    pub fn deinit(self: *OwnedSessions) void {
        for (self.sessions) |s| {
            self.alloc.free(@constCast(s.id));
            self.alloc.free(@constCast(s.activity));
            if (s.title) |t| self.alloc.free(@constCast(t));
            if (s.cwd) |c| self.alloc.free(@constCast(c));
            if (s.argv) |a| self.alloc.free(@constCast(a));
            if (s.fg_cmd) |f| self.alloc.free(@constCast(f));
            if (s.pane_id) |p| self.alloc.free(@constCast(p));
        }
        self.alloc.free(self.sessions);
        self.* = undefined;
    }
};

/// Decode a `SESSIONS` payload into a caller-owned deep copy.
///
/// THE one decode path for a roster, shared by the `LIST_SESSIONS` reply and the
/// pushed stream (`SessionsHandler`) on purpose: the agent sends the same frame
/// for both, so a pushed roster and a polled one can never drift apart in what
/// they mean. A caller that only ever sees pushes gets exactly the rows a poll
/// would have given it.
///
/// Every row and every string is duped into `alloc`, so the result outlives the
/// transient parsed-JSON arena (freed before this returns) and, for a push, the
/// borrowed payload the reader thread lends for the length of the callback.
/// Free with `OwnedSessions.deinit`.
pub fn decodeSessions(alloc: Allocator, payload: []const u8) !OwnedSessions {
    var parsed = protocol.parseJson(protocol.Sessions, alloc, payload) catch
        return error.MalformedReply;
    defer parsed.deinit();

    const src = parsed.value.sessions;
    var out = try alloc.alloc(OwnedSession, src.len);
    // On a mid-copy failure, free everything duped so far (no leak).
    var filled: usize = 0;
    errdefer {
        for (out[0..filled]) |s| {
            alloc.free(@constCast(s.id));
            alloc.free(@constCast(s.activity));
            if (s.title) |t| alloc.free(@constCast(t));
            if (s.cwd) |c| alloc.free(@constCast(c));
            if (s.argv) |a| alloc.free(@constCast(a));
            if (s.fg_cmd) |f| alloc.free(@constCast(f));
            if (s.pane_id) |p| alloc.free(@constCast(p));
        }
        alloc.free(out);
    }
    for (src, 0..) |s, i| {
        const id = try alloc.dupe(u8, s.id);
        errdefer alloc.free(id);
        const activity = try alloc.dupe(u8, s.activity);
        errdefer alloc.free(activity);
        const title: ?[]const u8 = if (s.title) |t| try alloc.dupe(u8, t) else null;
        errdefer if (title) |t| alloc.free(t);
        const cwd: ?[]const u8 = if (s.cwd) |c| try alloc.dupe(u8, c) else null;
        errdefer if (cwd) |c| alloc.free(c);
        const argv: ?[]const u8 = if (s.argv) |a| try alloc.dupe(u8, a) else null;
        errdefer if (argv) |a| alloc.free(a);
        const fg_cmd: ?[]const u8 = if (s.fg_cmd) |f| try alloc.dupe(u8, f) else null;
        errdefer if (fg_cmd) |f| alloc.free(f);
        const pane_id: ?[]const u8 = if (s.pane_id) |p| try alloc.dupe(u8, p) else null;
        out[i] = .{
            .id = id,
            .alive = s.alive,
            .exit_code = s.exit_code,
            .attached = s.attached,
            .activity = activity,
            .pid = s.pid,
            .title = title,
            .cwd = cwd,
            .argv = argv,
            .created_at = s.created_at,
            .last_activity = s.last_activity,
            .pinned = s.pinned,
            .relaunchable = s.relaunchable,
            .unattached_since = s.unattached_since,
            .holder_backed = s.holder_backed,
            .fg_cmd = fg_cmd,
            .pane_id = pane_id,
        };
        filled = i + 1;
    }

    return .{ .sessions = out, .alloc = alloc };
}

/// A caller-owned result of a `PROC_KILL` RPC (§9.3 process control, inc 4). The
/// optional `error_msg` is duped into `alloc` (the parsed JSON arena is freed
/// before `killProc` returns), so free with `deinit`.
pub const ProcKillOutcome = struct {
    pid: i64,
    ok: bool,
    /// Agent-reported failure reason (e.g. "permission denied", "no such
    /// process"), or null on success. Owned; freed by `deinit`.
    error_msg: ?[]const u8 = null,
    alloc: Allocator,

    pub fn deinit(self: *ProcKillOutcome) void {
        if (self.error_msg) |m| self.alloc.free(@constCast(m));
        self.* = undefined;
    }
};

/// A caller-owned result of a `PROC_SPAWN` RPC (§9.3 process control, inc 5).
/// `pid` is set iff `ok`. `error_msg` is duped into `alloc`; free with `deinit`.
pub const ProcSpawnOutcome = struct {
    ok: bool,
    pid: ?i64 = null,
    /// Agent-reported spawn failure reason, or null on success. Owned.
    error_msg: ?[]const u8 = null,
    alloc: Allocator,

    pub fn deinit(self: *ProcSpawnOutcome) void {
        if (self.error_msg) |m| self.alloc.free(@constCast(m));
        self.* = undefined;
    }
};
