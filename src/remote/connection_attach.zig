const connection = @import("connection.zig");

const std = @import("std");
const protocol = @import("protocol.zig");
const ring = @import("inbound_ring.zig");

const AttachOutcome = connection.AttachOutcome;
const Connection = connection.Connection;
const Pane = connection.Pane;
const RelaunchOutcome = connection.RelaunchOutcome;
const RpcCanceller = connection.RpcCanceller;

// --- Channel / session lifecycle (increment 3, §3.3/§4.2/§7.3) -----------

/// Re-attach to an existing session (§3.3 attach / §7.3 sequence-anchored
/// resync). Mints a fresh channel id (§7.1), registers an inbound ring, sends
/// `ATTACH{session_id, rows, cols, last_byte_offset, force}`, and awaits
/// `ATTACHED`. Returns an `AttachOutcome`:
///   - `.alive`: a live `*Pane` is returned (registered + tracked) with
///     `discard_below = snapshot_at_offset` so the data reader drops already-
///     applied DATA (§7.3).
///   - `.dead` / `.not_found`: no pane; the channel is deregistered/freed here.
///
/// `force` is RESERVED (T703): it still rides the frame for an agent that
/// might one day read it, but every attach to a live session already wins —
/// the agent re-binds to the newest ATTACH — so passing `true` changes
/// nothing today. Attaching to a session another viewer holds TAKES it;
/// deciding whether that is wanted is the caller's job, not this call's (see
/// `App.AttachProbe`'s `.skip_live_holders`).
///
/// The caller frees the outcome's `cwd`/`title` via `AttachOutcome.deinit`.
pub fn attachChannel(
    self: *Connection,
    session_id: []const u8,
    rows: u16,
    cols: u16,
    last_byte_offset: u64,
    force: bool,
) !AttachOutcome {
    return self.attachChannelCancellable(session_id, rows, cols, last_byte_offset, force, null);
}

/// The resume point an ATTACH may honor, given what the client believes it
/// has applied (`last_byte_offset`) and where the agent says its outbound
/// stream actually is (`ATTACHED.snapshot_at_offset`). T532.
///
/// A client can never legitimately have applied MORE bytes than the agent
/// has ever produced, so `last_byte_offset > agent_head` is not a resume —
/// it is proof that the two are talking about different streams. That
/// happens for real: a session id survives an agent restart, and the child
/// relaunched under it starts a FRESH byte stream at 0, while a manifest
/// written before the restart still records the old stream's offset.
///
/// Honoring such an offset arms the §7.3 discard watermark above every byte
/// the agent will ever send, so `routeInboundData` drops the agent's grid
/// snapshot and then all live output, permanently, and `resync_active`
/// never disarms. The pane still paints (the viewer replays its OWN
/// persisted snapshot) and input still reaches the child, which is why the
/// failure reads as "restored correctly, then non-interactive and not
/// painting, but seemed to still be working" rather than as a blank pane or
/// an error — the exact report from 2026-08-06.
///
/// A head of 0 never clamps. It is ambiguous — a session that has produced
/// nothing, or a peer too old to report one — and a wrong clamp there would
/// re-deliver bytes the client already has. This guard exists to fix a
/// freeze, not to trade it for a double-paint.
pub fn resumeOffset(last_byte_offset: u64, agent_head: u64) u64 {
    if (agent_head == 0) return last_byte_offset;
    return @min(last_byte_offset, agent_head);
}

/// `attachChannel` with an optional cancellation token (see `RpcCanceller`):
/// `cancelRpcsFor(canceller)` from another thread aborts the parked ATTACH
/// with `error.Cancelled`. Used by the remote termio backend so surface
/// teardown can wake a pane's IO thread out of a doomed ATTACH (e.g. sent
/// onto a silently-dead link during reconnect churn) before joining it.
pub fn attachChannelCancellable(
    self: *Connection,
    session_id: []const u8,
    rows: u16,
    cols: u16,
    last_byte_offset: u64,
    force: bool,
    canceller: ?*const RpcCanceller,
) !AttachOutcome {
    return self.attachChannelRefusable(session_id, rows, cols, last_byte_offset, force, canceller, null);
}

/// `attachChannelCancellable` that also reports WHY the agent could not
/// answer (T657), the `openChannelRefusable` shape exactly.
///
/// When the agent answers `ATTACH_FAILED` (0x07) this returns
/// `error.AttachRefused` and, if `refusal` is non-null, fills it with the
/// reason token and detail.
///
/// Note what does NOT come back this way: `not_found` and `dead` are
/// ordinary `AttachOutcome`s carrying that status — they always were, they
/// arrive at once, and the client renders the user-facing reason from the
/// status itself. This error is for the refusals no `Attached` payload could
/// describe.
///
/// Every other failure is unchanged, `error.Timeout` included: an agent too
/// old to advertise `capability.attach_failed` never sends the frame, so
/// such a refusal still surfaces as the 10 s timeout it always did, with
/// `refusal` untouched.
pub fn attachChannelRefusable(
    self: *Connection,
    session_id: []const u8,
    rows: u16,
    cols: u16,
    last_byte_offset: u64,
    force: bool,
    canceller: ?*const RpcCanceller,
    refusal: ?*protocol.RefusalCopy,
) !AttachOutcome {
    // Mint a fresh channel id for the OUTBOUND ATTACH frame (§7.1). As with
    // OPEN, the agent is **channel-authoritative**: it replies ATTACHED on the
    // session's own channel (or on `control_channel` for `not_found`), so we
    // adopt the channel the ATTACHED reply arrives on and register the inbound
    // ring on THAT channel only once the session is confirmed alive.
    //
    // NOTE (§7.3): the agent emits gap-fill/replay DATA right after ATTACHED. We
    // register the ring as soon as ATTACHED is parsed; the brief window between
    // the control-lane ATTACHED and the first data-lane replay frame is covered
    // because both ride the agent's single writer (ATTACHED enqueued first) — but
    // since control/data are separate lanes, deep-scrollback resume should prefer
    // the frame-level path (`test_client.zig`'s `Attach`) which pre-registers on
    // the known stable channel. For a fresh attach (`last_byte_offset == 0`,
    // §7.3 snapshot-from-head) there is nothing earlier than the snapshot to miss.
    const req_channel = std.crypto.random.int(u128);

    const attach: protocol.Attach = .{
        .session_id = session_id,
        .rows = rows,
        .cols = cols,
        .last_byte_offset = last_byte_offset,
        .force = force,
        // See `openChannelRefusable` (T3254).
        .req_id = self.mintReqId(),
    };
    const attach_json = try protocol.encodeJson(self.alloc, attach);
    defer self.alloc.free(attach_json);
    const rpc = try self.rpcCallCorrelated(req_channel, .attach, .attached, attach_json, self.rpc_open_timeout_ns, canceller, .{
        .req_id = attach.req_id,
        .session_id = session_id,
    });
    defer self.alloc.free(rpc.payload);

    // The agent could not answer, and said so (T657). Nothing was attached
    // — no channel, no ring, nothing registered — so there is nothing to
    // undo; we only carry the reason out to whoever can show it.
    //
    // A payload we cannot parse is still a refusal: a newer agent could add
    // fields, and degrading a "refused, reason unknown" into a 10 s timeout
    // would be strictly worse than saying so generically.
    if (rpc.type == .attach_failed) {
        if (refusal) |out| {
            if (protocol.parseJson(protocol.AttachFailed, self.alloc, rpc.payload)) |p| {
                defer p.deinit();
                out.set(p.value.reason, p.value.detail);
            } else |_| {
                out.set("unparseable", null);
            }
        }
        return error.AttachRefused;
    }

    const id = rpc.channel; // agent-authoritative session channel

    var parsed = protocol.parseJson(protocol.Attached, self.alloc, rpc.payload) catch
        return error.MalformedReply;
    defer parsed.deinit();
    const a = parsed.value;

    // Register the inbound ring on the agent's channel. On an early return
    // (dead/not_found) we tear it back down; only a kept pane disarms this by
    // flipping `keep_channel`.
    const ch = try self.alloc.create(ring.Channel);
    errdefer self.alloc.destroy(ch);
    ch.* = try ring.Channel.init(self.alloc, id, .{});
    errdefer ch.deinit(self.alloc);
    try self.registerChannel(ch);
    var keep_channel = false;
    errdefer if (!keep_channel) self.deregisterChannel(id);

    const cwd = if (a.cwd) |c| try self.alloc.dupe(u8, c) else null;
    errdefer if (cwd) |c| self.alloc.free(c);
    const title = if (a.title) |t| try self.alloc.dupe(u8, t) else null;
    errdefer if (title) |t| self.alloc.free(t);
    const argv = if (a.argv) |v| try self.alloc.dupe(u8, v) else null;
    errdefer if (argv) |v| self.alloc.free(v);
    const fg_cmd = if (a.foreground_cmd) |v| try self.alloc.dupe(u8, v) else null;
    errdefer if (fg_cmd) |v| self.alloc.free(v);

    // T532: what this attach will actually resume from. Equal to
    // `last_byte_offset` in every healthy case; clamped to the agent's head
    // when the caller's record belongs to a stream that no longer exists.
    // This module is the pure transport and does not log; the caller
    // (`termio.Remote`) compares `resume_offset` against what it passed and
    // says so out loud.
    const resume_at = resumeOffset(last_byte_offset, a.snapshot_at_offset);

    var outcome: AttachOutcome = .{
        .pane = null,
        .status = a.status,
        .snapshot_at_offset = a.snapshot_at_offset,
        .resume_offset = resume_at,
        .attached_elsewhere = a.attached_elsewhere,
        .exit_code = a.exit_code,
        .relaunchable = a.relaunchable,
        .channel = id,
        .rows = a.rows,
        .cols = a.cols,
        .replay_rows = a.replay_rows,
        .replay_cols = a.replay_cols,
        .cwd = cwd,
        .title = title,
        .argv = argv,
        .fg_cmd = fg_cmd,
        .alloc = self.alloc,
    };

    // A live attach yields a pane. For .dead/.not_found we keep no pane and
    // explicitly tear the channel back down here (a value return doesn't fire
    // `errdefer`).
    //
    // `attached_elsewhere` used to withhold the pane here as well, so the
    // caller could retry with `force = true` and steal (§5.3). No agent has
    // ever set that field — an ATTACH on a live session always re-binds
    // (T703) — so the branch answered a question nobody asks, and the retry
    // it existed for is gone with it. A future refusal arrives as a
    // capability-gated addition, not as this flag turning up unannounced.
    const keep = a.status == .alive;
    if (!keep) {
        self.deregisterChannel(id);
        ch.deinit(self.alloc);
        self.alloc.destroy(ch);
        return outcome; // value return: no errdefer fires
    }

    const sid = try self.alloc.dupe(u8, session_id);
    errdefer self.alloc.free(sid);
    const pane_tty: ?[]u8 = if (a.tty) |t| try self.alloc.dupe(u8, t) else null;
    errdefer if (pane_tty) |t| self.alloc.free(t);
    const pane = try self.alloc.create(Pane);
    errdefer self.alloc.destroy(pane);
    pane.* = .{
        .id = id,
        .session_id = sid,
        // pid/tty ride ATTACHED for a live session (wp3); 0/null from an
        // older agent that pre-dates the fields.
        .pid = a.pid,
        .tty = pane_tty,
        .ring = ch,
        // §7.3 resync discard, anchored at what THIS CLIENT already applied
        // (`last_byte_offset` = next byte we expect), NOT at the agent's
        // snapshot head. The agent's gap-fill replays `[last_byte_offset,
        // snapshot_at)` — those bytes ARE the missing terminal content (no
        // grid snapshot is transferred yet, `TODO(snapshot)` agent-side), so
        // a discard watermark at `snapshot_at_offset` silently erased the
        // entire replay and every reconnect/restore attach came up BLANK
        // (the WP-D1 wedged-window bug). A fresh attach (offset 0) keeps
        // everything; a resumed surface drops only the bytes it already has.
        //
        // T532: anchored at `resume_at`, not at the raw `last_byte_offset` —
        // a resume point above the agent's own head is a different stream,
        // and arming it discards every byte the agent will ever send.
        .discard_below = if (resume_at > 0) resume_at - 1 else 0,
        .resync_active = resume_at > 0,
        // T739: the position this attach resumes from is the position the
        // consumer starts at, and it is `resume_at` — the offset the agent
        // HONORED — for the same reason `discard_below` is: a clamped attach
        // is talking about a different stream than the one the caller asked
        // to resume.
        .stream_pos = .init(resume_at),
    };
    try self.trackPane(pane);
    keep_channel = true; // the pane now owns the registered ring
    outcome.pane = pane;
    return outcome;
}

/// Respawn-fidelity payload for a `RELAUNCH` (wp3): the viewer's live copy
/// of what the agent's on-disk record lacks — the forwarded env allowlist
/// (GHOZTTY_PANE_ID / GHOZTTY_WINDOW_NAME / shell-integration vars), the
/// TERM value, and the explicit shell-integration argv rewrite. Borrowed
/// for the duration of the call. All optional: `.{}` sends none (an older
/// agent ignores them anyway).
pub const RelaunchFidelity = struct {
    env: []const protocol.Open.EnvPair = &.{},
    term: ?[]const u8 = null,
    argv: ?[]const []const u8 = null,
    /// Bytes for the agent to append to the ring ahead of the replay (see
    /// `protocol.Relaunch.notice`). Only meaningful when
    /// `supportsRelaunchNotice()`; the caller is responsible for injecting
    /// them locally instead when that is false.
    notice: ?[]const u8 = null,
    /// Spawn the default shell, never the recorded command (see
    /// `protocol.Relaunch.fresh_shell`). Only sent once
    /// `supportsHolderLost()`; an older agent would ignore it.
    fresh_shell: bool = false,
    /// Replay only from this stream offset (see
    /// `protocol.Relaunch.replay_from`). Same capability as `fresh_shell`.
    replay_from: ?u64 = null,
};

/// Respawn a dead-but-relaunchable session on its known `channel` (§5.4 reboot
/// floor, T12c) and, on success, register the inbound ring + return a live pane.
///
/// `channel` MUST be the agent-authoritative session channel a prior dead
/// `ATTACHED` reply arrived on (`AttachOutcome.channel`): the agent echoes
/// `RELAUNCHED` — and then streams the respawned session's DATA — on that same
/// channel. We PRE-REGISTER the ring on it before sending `RELAUNCH` (the note in
/// `attachChannelCancellable`) so no early output is dropped in the window
/// between the reply and ring registration, then keep it only on `ok`.
///
/// A relaunch is a FRESH stream: the pane is created with `discard_below = 0`
/// and `resync_active = false` (no gap-fill replay, unlike an attach) so the
/// caller applies the respawned session's output from byte 0.
pub fn relaunchChannel(
    self: *Connection,
    session_id: []const u8,
    channel: u128,
    rows: u16,
    cols: u16,
    px_w: u16,
    px_h: u16,
) !RelaunchOutcome {
    return self.relaunchChannelCancellable(session_id, channel, rows, cols, px_w, px_h, .{}, null);
}

/// `relaunchChannel` with an optional cancellation token (see `RpcCanceller`),
/// so surface teardown can wake a pane's IO thread out of a parked `RELAUNCH`.
///
/// This is the `.auto` policy's one-shot path: prepare the pane, send `RELAUNCH`,
/// and return the live pane (or null + torn-down channel on a non-ok reply). The
/// `.prompt` policy (T12c2) instead splits these across a user consent step,
/// calling `prepareRelaunchPane` up front and `sendRelaunchOnPane` on a keystroke.
pub fn relaunchChannelCancellable(
    self: *Connection,
    session_id: []const u8,
    channel: u128,
    rows: u16,
    cols: u16,
    px_w: u16,
    px_h: u16,
    fidelity: RelaunchFidelity,
    canceller: ?*const RpcCanceller,
) !RelaunchOutcome {
    const pane = try self.prepareRelaunchPane(session_id, channel);
    // Any failure below (a transport/RPC error) returns the pre-registered ring
    // + pane to a clean state so the channel table is not left dangling.
    errdefer self.teardownPane(pane);
    const res = try self.sendRelaunchOnPane(pane, rows, cols, px_w, px_h, fidelity, canceller);
    if (!res.ok) {
        // Not respawned (reaped, not relaunchable, or spawn failed): keep no pane
        // and tear the pre-registered channel back down (a value return does not
        // fire the `errdefer` above).
        self.teardownPane(pane);
        return .{ .pane = null, .ok = false, .found = res.found, .pid = res.pid, .replayed = res.replayed, .replay_cols = res.replay_cols, .replay_rows = res.replay_rows, .replay_bytes = res.replay_bytes };
    }
    return .{ .pane = pane, .ok = true, .found = true, .pid = res.pid, .replayed = res.replayed, .replay_cols = res.replay_cols, .replay_rows = res.replay_rows, .replay_bytes = res.replay_bytes };
}

/// Register the inbound ring + a `Pane` for a session about to be relaunched,
/// WITHOUT sending `RELAUNCH` yet. The pane has no live child (pid 0) until a
/// later `sendRelaunchOnPane` succeeds. Used by the `.prompt` relaunch policy
/// (T12c2): the client brings up a live-but-childless pane showing an
/// "awaiting relaunch" prompt, then respawns the recorded process only once the
/// user consents with a keystroke. Pre-registering the ring on the agent's known
/// session channel means the respawned session's first DATA frames (the fresh
/// shell prompt) are not dropped in the gap between `RELAUNCHED` and ring
/// registration. Tear down via `detachChannel`/`closeChannel` (or
/// `sendRelaunchOnPane`'s failure handling) like any other pane.
pub fn prepareRelaunchPane(
    self: *Connection,
    session_id: []const u8,
    channel: u128,
) !*Pane {
    const ch = try self.alloc.create(ring.Channel);
    errdefer self.alloc.destroy(ch);
    ch.* = try ring.Channel.init(self.alloc, channel, .{});
    errdefer ch.deinit(self.alloc);
    try self.registerChannel(ch);
    errdefer self.deregisterChannel(channel);

    const sid = try self.alloc.dupe(u8, session_id);
    errdefer self.alloc.free(sid);
    const pane = try self.alloc.create(Pane);
    errdefer self.alloc.destroy(pane);
    pane.* = .{
        .id = channel,
        .session_id = sid,
        // No child yet; `sendRelaunchOnPane` fills the pid on a successful respawn.
        .pid = 0,
        .ring = ch,
        // A relaunch streams from offset 0 — no resync watermark, keep every byte.
        .discard_below = 0,
        .resync_active = false,
    };
    try self.trackPane(pane);
    return pane;
}

/// The result of `sendRelaunchOnPane`: whether the respawn succeeded, whether the
/// agent still had the session, and the (respawned) child pid. Unlike
/// `RelaunchOutcome` this carries no pane — `sendRelaunchOnPane` operates on a pane
/// the caller already prepared and still owns.
pub const RelaunchResult = struct { ok: bool, found: bool, pid: i64, replayed: bool = false, replay_cols: u16 = 0, replay_rows: u16 = 0, replay_bytes: u64 = 0 };

/// Send `RELAUNCH` for an already-prepared pane (see `prepareRelaunchPane`) and
/// await `RELAUNCHED`. On `ok`, the recorded process is respawned and streaming on
/// the pane's channel (the pane's `pid` is updated). On `!ok` the pane is left
/// intact (still childless) so the caller can surface a "relaunch failed" note and
/// tear it down on threadExit. Correlates on the pane's channel (the agent replies
/// RELAUNCHED on the session's own channel, which is the one we send on). Cancellable
/// so surface teardown can wake the IO thread out of a parked `RELAUNCH`.
pub fn sendRelaunchOnPane(
    self: *Connection,
    pane: *Pane,
    rows: u16,
    cols: u16,
    px_w: u16,
    px_h: u16,
    fidelity: RelaunchFidelity,
    canceller: ?*const RpcCanceller,
) !RelaunchResult {
    const req: protocol.Relaunch = .{
        .session_id = pane.session_id,
        .rows = rows,
        .cols = cols,
        .px_w = px_w,
        .px_h = px_h,
        .env = fidelity.env,
        .term = fidelity.term,
        .argv = fidelity.argv,
        .notice = fidelity.notice,
        .fresh_shell = fidelity.fresh_shell,
        .replay_from = fidelity.replay_from,
    };
    const json = try protocol.encodeJson(self.alloc, req);
    defer self.alloc.free(json);
    const rpc = try self.rpcCall(pane.id, .relaunch, .relaunched, json, self.rpc_open_timeout_ns, canceller);
    defer self.alloc.free(rpc.payload);

    var parsed = protocol.parseJson(protocol.Relaunched, self.alloc, rpc.payload) catch
        return error.MalformedReply;
    defer parsed.deinit();
    const r = parsed.value;
    if (r.ok) {
        pane.pid = r.pid;
        // A relaunch opened a FRESH pty (wp3): replace any stale tty with the
        // reported one (null from an older agent leaves the field cleared —
        // the old path is definitely wrong now).
        const new_tty: ?[]u8 = if (r.tty) |t| self.alloc.dupe(u8, t) catch null else null;
        if (pane.tty) |t| self.alloc.free(t);
        pane.tty = new_tty;
    }
    return .{ .ok = r.ok, .found = r.found, .pid = r.pid, .replayed = r.replayed, .replay_cols = r.replay_cols, .replay_rows = r.replay_rows, .replay_bytes = r.replay_bytes };
}
