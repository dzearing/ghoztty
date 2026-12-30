const connection = @import("connection.zig");

const std = @import("std");
const protocol = @import("protocol.zig");
const ring = @import("inbound_ring.zig");

const Connection = connection.Connection;
const Pane = connection.Pane;

/// True iff the negotiated peer advertised the `close_session` capability —
/// i.e. `closeSession` is safe to send (the agent understands the opcode). An
/// older agent (or a not-yet-completed / failed handshake) reports false, so
/// the caller falls back rather than emitting an opcode the peer would treat as
/// a fatal framing error.
pub fn supportsCloseSession(self: *Connection) bool {
    if (self.negotiated) |n| return n.close_session else |_| return false;
}

/// True iff the negotiated peer advertised `capability.relaunch_notice` —
/// i.e. `RelaunchFidelity.notice` will be appended to the ring ahead of the
/// replay, landing between the restored scrollback and the respawned child's
/// first output. False for an older agent (or an incomplete/failed
/// handshake), in which case the caller must inject those bytes into its own
/// terminal instead.
pub fn supportsRelaunchNotice(self: *Connection) bool {
    if (self.negotiated) |n| return n.relaunch_notice else |_| return false;
}

/// True iff the negotiated peer advertised `capability.holder_lost` (T1793)
/// — it may report a bound session's lost host as `EXIT{lost}`, and it
/// honors `RelaunchFidelity.fresh_shell` / `.replay_from`.
pub fn supportsHolderLost(self: *Connection) bool {
    if (self.negotiated) |n| return n.holder_lost else |_| return false;
}

/// True iff the negotiated peer echoes OPEN/ATTACH `req_id` on its replies
/// (`capability.reply_correlation`, T3254).
pub fn supportsReplyCorrelation(self: *Connection) bool {
    if (self.negotiated) |n| return n.reply_correlation else |_| return false;
}

/// True iff both peers advertised `capability.session_taken` (T1506): a
/// `DETACHED` on a session channel means that one pane lost its session.
pub fn sessionTakenNegotiated(self: *Connection) bool {
    if (self.negotiated) |n| return n.session_taken else |_| return false;
}

/// A fresh `req_id` for an OPEN/ATTACH, or null when the agent would not
/// echo it (then the request goes out without one, byte-identical to a
/// pre-T3254 request).
pub fn mintReqId(self: *Connection) ?u64 {
    if (!self.supportsReplyCorrelation()) return null;
    return self.next_req_id.fetchAdd(1, .monotonic);
}

/// True iff the agent answers EVERY request of `want`'s kind, so a request
/// given up on is guaranteed a late reply that has to be discarded. Without
/// the matching negative reply an old agent may simply stay silent (a spawn
/// failure, an unparseable ATTACH), and counting such a request as owed
/// would swallow the NEXT request's genuine answer instead.
pub fn agentAnswersEvery(self: *Connection, want: protocol.FrameType) bool {
    const n = self.negotiated catch return false;
    return switch (want) {
        .opened => n.open_failed,
        .attached => n.attach_failed,
        else => false,
    };
}

/// True iff the negotiated peer advertised `capability.grid_snapshot` — i.e.
/// every ATTACH is followed by a self-contained repaint of the session's
/// CURRENT visible screen (`agent/grid_snapshot.zig`), which homes to row 1
/// and erases the display before it draws.
///
/// The client needs to know this BEFORE it paints anything of its own: a
/// repaint that is certain to arrive is what makes it safe to park a restored
/// screen into scrollback rather than leave it on the viewport for that
/// repaint to overwrite (T666). False for an older agent and for a handshake
/// that has not completed, which is the safe direction — no repaint is
/// promised, so nothing is parked.
pub fn peerRepaintsOnAttach(self: *Connection) bool {
    if (self.negotiated) |n| return n.grid_snapshot else |_| return false;
}

/// True iff the negotiated peer advertised `capability.grid_scrollback` —
/// i.e. on a SNAPSHOT-LESS attach (`last_byte_offset == 0`) the repaint above
/// carries the session's scrollback as well as its visible screen, and the
/// agent therefore sends no raw ring replay at all (T621).
///
/// Nothing on the client has to act on this: the repaint is plain VT either
/// way and the stream position comes from the frames' own anchors, so both
/// paths are correct. It is logged on attach because the two are
/// indistinguishable from outside the app and cost very differently — a whole
/// ring over the relay versus one reflowed repaint — which is exactly the
/// question a re-attach investigation starts from.
pub fn peerSendsScrollbackOnAttach(self: *Connection) bool {
    if (self.negotiated) |n| return n.grid_scrollback else |_| return false;
}

/// True iff the peer negotiated `capability.repaint_data` — i.e. it FRAMES
/// the repaints it injects (`DATA_REPAINT`, 0x15) instead of letting them
/// ride ordinary DATA, so their bytes are known not to advance the stream
/// position (T739). False for an older agent and for a handshake that has
/// not landed, which is the pre-T739 wire and stays safe.
pub fn peerLabelsRepaints(self: *Connection) bool {
    if (self.negotiated) |n| return n.repaint_data else |_| return false;
}

/// True iff the peer advertised `capability.cpu_units` — i.e. every `cpu_pct`
/// it reports is in CORRECTED units and may be shown as fact.
///
/// False for a pre-fix agent (whose macOS per-process percentages are ~24×
/// low on Apple Silicon) AND for a handshake that hasn't completed or failed,
/// which is the safe direction: the caller marks the number unverifiable
/// rather than printing it. Never rescale on a false — the app cannot know
/// the remote machine's mach timebase.
pub fn cpuUnitsCorrected(self: *Connection) bool {
    if (self.negotiated) |n| return n.cpu_units else |_| return false;
}

test "T4646: a rename-only agent cannot follow a side-by-side install" {
    var n: protocol.Negotiated = .{ .proto_version = protocol.proto_version, .transfer_encoding = .raw, .agent_handoff = true, .agent_handoff_rename = true };
    try std.testing.expect(handoffForImage(n, "C:/Ghoztty/ghoztty.exe"));
    try std.testing.expect(!handoffForImage(n, "C:/Ghoztty/app-1.60.12/ghoztty.exe"));
    try std.testing.expect(!handoffForImage(n, "C:/Ghoztty/app-1.60.12/ghoztty.com"));
    n.agent_handoff_request = true;
    try std.testing.expect(handoffForImage(n, "C:/Ghoztty/app-1.60.12/ghoztty.exe"));
    n.agent_handoff_rename = false;
    try std.testing.expect(!handoffForImage(n, "C:/Ghoztty/ghoztty.exe"));
}

/// True iff the peer advertised `capability.agent_handoff` — i.e. this agent
/// replaces ITSELF with a newer on-disk build, carrying every holder-backed
/// session across, so nothing here should restart it destructively for being
/// stale (T907).
///
/// False for an older agent AND for a handshake that has not landed, which is
/// the safe direction in both cases: the caller keeps its pre-T907 policy
/// (refresh at idle, confirm while live) rather than waiting forever for a
/// handoff that is never coming.
///
/// Since T3253 it takes BOTH `agent_handoff` and `agent_handoff_rename`.
/// Every agent built between T907 and T3251 advertised the first and could
/// not see an in-app update, so trusting it alone stood the app down at
/// every launch over an agent that was never going to move. T4646: a
/// rename-only peer still cannot see a switch between version folders.
pub fn peerHandsOffItself(self: *Connection) bool {
    const n = self.negotiated catch return false;
    if (@import("builtin").os.tag == .windows and n.agent_handoff and n.agent_handoff_rename and !n.agent_handoff_request) {
        const image = @import("../os/self_exe.zig").productExePathAlloc(self.alloc) catch return false;
        defer self.alloc.free(image);
        return handoffForImage(n, image);
    }
    return handoffForImage(n, "");
}

fn handoffForImage(n: protocol.Negotiated, image: []const u8) bool {
    if (!n.agent_handoff or !n.agent_handoff_rename) return false;
    if (n.agent_handoff_request) return true;
    const dir = std.fs.path.dirnameWindows(image) orelse return true;
    return @import("../apprt/win32/sbs_layout.zig").appDirVersion(std.fs.path.basenameWindows(dir)) == null;
}

/// Queue only a wakeup. A rename-only agent may hand off on its own but
/// would tear down the entire connection on seeing this unknown opcode.
pub fn requestHandoff(self: *Connection) !void {
    const n = self.negotiated catch return;
    if (!n.agent_handoff or !n.agent_handoff_rename or !n.agent_handoff_request) return;
    try self.writeControl(.handoff, protocol.control_channel, "{}");
}

/// True iff the peer negotiated `capability.sharing_reconcile` — i.e. the
/// RUNNING agent watches `sharing.json` and raises or parks its relay uplink
/// to match (T546).
///
/// False is the answer that matters: the app may have just written
/// `{"enabled":true}` to a file this agent will never read, because the
/// lazy-upgrade contract leaves an older build running until it can hand off.
/// The chooser turns that into a sentence rather than a checkbox that lies
/// (T889).
pub fn peerReconcilesSharing(self: *const Connection) bool {
    if (self.negotiated) |n| return n.sharing_reconcile else |_| return false;
}

/// End a session on the agent BY SESSION ID (the session-scoped equivalent of
/// the channel-scoped pane `CLOSE`): terminate + free the remote session even
/// when no local pane is attached to it (the chooser's "Kill" of a browsed
/// session). Sends `CLOSE_SESSION{session_id}` and awaits
/// `CLOSE_SESSION_RESULT{ok, found}` on a fresh request channel (same-channel
/// RPC, mirrors `requestSessions`/`relaunch`), bounded by `timeout_ns`. Returns
/// the agent's `ok` (true ⇒ the session was closed). Returns `error.Unsupported`
/// when the peer never advertised the capability (gate the opcode: never send it
/// to a peer that can't decode it).
pub fn closeSession(self: *Connection, session_id: []const u8, timeout_ns: u64) !bool {
    if (!self.supportsCloseSession()) return error.Unsupported;

    const req_channel = std.crypto.random.int(u128);
    const json = try protocol.encodeJson(self.alloc, protocol.CloseSession{
        .session_id = session_id,
    });
    defer self.alloc.free(json);

    const rpc = try self.rpcCall(req_channel, .close_session, .close_session_result, json, timeout_ns, null);
    defer self.alloc.free(rpc.payload);

    var parsed = protocol.parseJson(protocol.CloseSessionResult, self.alloc, rpc.payload) catch
        return error.MalformedReply;
    defer parsed.deinit();
    return parsed.value.ok;
}

/// Fire-and-forget `CLOSE_SESSION`: same request as `closeSession`, but it
/// does NOT register an RPC slot and does not wait for the reply (the agent's
/// `CLOSE_SESSION_RESULT` lands on a channel nobody claimed and is dropped).
///
/// For callers whose success does not depend on the answer, and who must not
/// pay for it. The T230 `restore` path is exactly that: it retires the dead
/// tombstone it is replacing as housekeeping, on the pane's IO thread, in the
/// middle of bringing a fresh shell up for a user who is watching. A bounded
/// RPC there costs the whole timeout on any hiccup — measured at 1.5 s per
/// pane on box — to learn something it would do nothing about.
pub fn closeSessionNoWait(self: *Connection, session_id: []const u8) !void {
    if (!self.supportsCloseSession()) return error.Unsupported;

    const json = try protocol.encodeJson(self.alloc, protocol.CloseSession{
        .session_id = session_id,
    });
    defer self.alloc.free(json);
    try self.writeControl(.close_session, std.crypto.random.int(u128), json);
}

/// Close a pane's session (§3.3): send `CLOSE` (terminate + free the remote
/// session), then deregister and free the pane locally. The caller MUST have
/// stopped its consumer from draining `pane.ring` first (teardown order §3.4).
/// Closing is best-effort on the wire (a dead link drops the frame); the local
/// teardown always completes.
pub fn closeChannel(self: *Connection, pane: *Pane) void {
    self.writeControl(.close, pane.id, "") catch {};
    self.teardownPane(pane);
}

/// Detach a pane (§3.3 / `Exec.deinit` analogue): send `DETACH` (stop streaming
/// but KEEP the remote session alive for a later re-attach), then deregister and
/// free the pane locally. Same teardown-order precondition as `closeChannel`.
pub fn detachChannel(self: *Connection, pane: *Pane) void {
    self.writeControl(.detach, pane.id, "") catch {};
    self.teardownPane(pane);
}

/// Frame `bytes` as DATA with the pane's monotonic outbound `byte_offset` (§4.2)
/// and enqueue it on the data stream. The offset advances by `bytes.len` so the
/// agent can resync the client→agent stream. Safe to call from the pane's IO
/// thread (the only writer of `pane.out_offset`).
///
/// Fails with `error.WriteQueueFull` when the agent has stopped reading and
/// the outbound queue is at its bound (T3028). The offset advances only once
/// the frame is queued, so a refused write leaves no hole in the stream.
pub fn writeInput(self: *Connection, pane: *Pane, bytes: []const u8) !void {
    const offset = pane.out_offset.value;
    try self.writeData(pane.id, offset, bytes);
    _ = pane.out_offset.advance(bytes.len);
}

/// Emit `FLOW{resume}` for `channel` (§3.4 consumer-side counterpart to the
/// producer-side `FLOW{pause}`). The pane's IO thread calls this once its
/// inbound ring drain crosses back under the low-water mark (the
/// `inbound_ring.PopResult.send_resume` edge), telling the agent it may resume
/// draining that session's PTY. The target channel is carried in the FLOW
/// payload; the frame itself rides the control channel (§4.2). Best-effort: a
/// dead link silently drops it (the resync re-establishes flow on reconnect).
pub fn sendFlowResume(self: *Connection, channel: u128) !void {
    const flow: protocol.Flow = .{ .channel = channel, .op = .@"resume" };
    var buf: [protocol.Flow.encoded_len]u8 = undefined;
    _ = flow.encodeInto(&buf);
    try self.writeControl(.flow, protocol.control_channel, &buf);
}

/// Emit `RESIZE{rows, cols, px_w, px_h}` for `pane`'s channel (§3.3/§6.5). The
/// pane's IO thread calls this on a grid/screen size change; the agent applies
/// it to the remote PTY (TIOCSWINSZ / ConPTY). Best-effort on a dead link.
pub fn sendResize(
    self: *Connection,
    pane: *Pane,
    rows: u16,
    cols: u16,
    px_w: u16,
    px_h: u16,
) !void {
    const resize: protocol.Resize = .{
        .rows = rows,
        .cols = cols,
        .px_w = px_w,
        .px_h = px_h,
    };
    const json = try protocol.encodeJson(self.alloc, resize);
    defer self.alloc.free(json);
    try self.writeControl(.resize, pane.id, json);
}

/// Insert `pane` into the `panes` map under `panes_mutex`, adopting any
/// stream position accumulated for its channel before it existed (T804).
///
/// The fold happens under the SAME lock the data reader takes, which is what
/// makes it airtight: a frame that lands between the pane's construction and
/// this call is either recorded in `early_stream_pos` before we read it, or
/// finds the pane already tracked. Doing it at the construction site instead
/// would leave exactly that window open.
pub fn trackPane(self: *Connection, pane: *Pane) !void {
    self.panes_mutex.lock();
    defer self.panes_mutex.unlock();
    try self.panes.put(self.alloc, pane.id, pane);
    if (self.early_stream_pos.fetchRemove(pane.id)) |kv| {
        // `@max`, never a plain store: `resume_at` is the position this
        // attach was HONORED at, and a raced-in frame from a stream the
        // clamp rejected must not pull the pane backwards into it.
        const seeded = pane.stream_pos.load(.monotonic);
        if (kv.value > seeded) pane.stream_pos.store(kv.value, .release);
    }
}

/// Does a live pane on THIS connection already show `session_id` (T4373)?
///
/// Asked before an ATTACH. The agent hands a re-bound session back on its
/// own channel and tells the previous holder only when that holder is a
/// DIFFERENT connection (T1506), so a second ATTACH of a session this
/// connection already shows would take it from a pane of our own with
/// nothing said on either side. The caller decides what to do instead;
/// this module only answers.
pub fn hasLivePaneFor(self: *Connection, session_id: []const u8) bool {
    if (session_id.len == 0) return false;
    self.panes_mutex.lock();
    defer self.panes_mutex.unlock();
    var it = self.panes.valueIterator();
    while (it.next()) |p| {
        if (std.mem.eql(u8, p.*.session_id, session_id)) return true;
    }
    return false;
}

/// Drop a channel's pre-pane stream position (an attach that never produced
/// a tracked pane). Caller must NOT hold `panes_mutex`.
pub fn dropEarlyStreamPos(self: *Connection, id: u128) void {
    self.panes_mutex.lock();
    defer self.panes_mutex.unlock();
    _ = self.early_stream_pos.remove(id);
}

/// Common local teardown for `closeChannel`/`detachChannel`: remove the pane
/// from the resync map, deregister its channel under the table lock (after which
/// no `pushTo` can touch the ring), then free the ring, session id, and pane.
pub fn teardownPane(self: *Connection, pane: *Pane) void {
    self.panes_mutex.lock();
    _ = self.panes.remove(pane.id);
    self.panes_mutex.unlock();

    // Deregister under the table lock: any in-flight `pushTo` has finished and no
    // new one can find the channel, so the ring is safe to free (§3.4 invariant).
    self.deregisterChannel(pane.id);
    self.freePaneOwned(pane);
}

/// Free everything a `Pane` owns — its heap ring storage, session id, tty and
/// the pane itself. The caller is responsible for having removed it from
/// `panes` and deregistered its channel first; this only frees.
///
/// The ONE place that knows a pane's free list, so the two teardown paths
/// (`teardownPane` for a closed/detached session, `destroy` for panes still
/// tracked when the connection goes away) cannot drift apart — which they had
/// (T811). Requires a heap-allocated `ring`, the only kind `trackPane` ever
/// sees in production.
pub fn freePaneOwned(self: *Connection, pane: *Pane) void {
    pane.ring.deinit(self.alloc);
    self.alloc.destroy(pane.ring);
    self.alloc.free(pane.session_id);
    if (pane.tty) |t| self.alloc.free(t);
    self.alloc.destroy(pane);
}
