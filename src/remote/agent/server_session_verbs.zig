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
const waitUntil = @import("test_util.zig").waitUntil;

const Server = server.Server;
const quietAttach = server.quietAttach;

pub fn handleResize(self: *Server, channel: u128, payload: []const u8) void {
    var parsed = protocol.parseJson(protocol.Resize, self.alloc, payload) catch {
        std.log.warn("RESIZE parse failed ch={x} payload={s}", .{ channel, payload });
        return;
    };
    defer parsed.deinit();
    const rz = parsed.value;
    std.log.debug("RESIZE recv ch={x} rows={} cols={}", .{ channel, rz.rows, rz.cols });
    // Update dims + snapshot the child under the lock; do the (potentially
    // blocking) ConPTY resize OUTSIDE it — never hold the global store lock
    // across child I/O (see handleInboundData).
    self.store.mutex.lock();
    var winch_after = false;
    const child: ?session.Child = blk: {
        const s = self.store.table.getByChannel(channel) orelse {
            std.log.warn("RESIZE: no session for ch={x}", .{channel});
            break :blk null;
        };
        if (!s.alive) {
            std.log.warn("RESIZE: session for ch={x} not alive", .{channel});
            break :blk null;
        }
        // T1506: a viewer that lost the session must not re-size it under
        // the viewer that now holds it.
        if (self.takenFromUsLocked(s)) {
            std.log.info("RESIZE: session for ch={x} is held by another viewer; ignored", .{channel});
            break :blk null;
        }
        s.setGeometry(rz.rows, rz.cols);
        s.px_w = rz.px_w;
        s.px_h = rz.px_h;
        // First authoritative RESIZE after an ATTACH/RELAUNCH: deliver one
        // SIGWINCH after applying the size so alt-screen apps repaint even
        // when the geometry is unchanged (TIOCSWINSZ alone raises SIGWINCH
        // only on a delta). One-shot — cleared here so live resizes don't
        // pay for a redundant signal.
        winch_after = s.winch_on_next_resize;
        s.winch_on_next_resize = false;
        break :blk s.child;
    };
    self.store.mutex.unlock();
    if (child) |c| {
        // Quiet-attach seam (T804): the geometry above is recorded, the
        // child-side call that would make ConPTY repaint is not.
        if (!quietAttach()) c.resize(rz.rows, rz.cols, rz.px_w, rz.px_h) catch |err| {
            std.log.warn("RESIZE: child.resize failed err={}", .{err});
        };
        // Ordered AFTER the resize: the app re-queries winsize on SIGWINCH,
        // so the child must already see the final dimensions.
        if (winch_after) c.signal("WINCH") catch {};
    }
}

pub fn handleSignal(self: *Server, channel: u128, payload: []const u8) void {
    var parsed = protocol.parseJson(protocol.Signal, self.alloc, payload) catch return;
    defer parsed.deinit();
    const sig = parsed.value;
    // Record the signal + snapshot the child under the lock; DELIVER it outside
    // the lock. signal() writes to the child's input pipe (Ctrl-C → 0x03), the
    // SAME blocking-WriteFile hazard as handleInboundData — never hold the global
    // store lock across it.
    self.store.mutex.lock();
    const child: ?session.Child = blk: {
        const s = self.store.table.getByChannel(channel) orelse break :blk null;
        if (!s.alive) break :blk null;
        if (self.takenFromUsLocked(s)) break :blk null; // T1506: not ours any more
        s.setSignal(sig.name) catch {};
        break :blk s.child;
    };
    self.store.mutex.unlock();
    if (child) |c| c.signal(sig.name) catch {};
}

pub fn handleDetach(self: *Server, channel: u128) void {
    // Explicit DETACH: stop streaming + unbind from this connection, but KEEP
    // the session alive + ringing (§4.2/§7.1). After this the session is an
    // orphan (idle-TTL eligible) until a new ATTACH.
    //
    // OWNERSHIP GUARD (WP-D1 wedged-window fix): only the connection that
    // currently OWNS the bridge may detach the session. During a reconnect
    // swap the NEW connection ATTACHes (rebinding the bridge to itself)
    // and only then does the old surface's teardown DETACH arrive over the
    // still-open OLD connection. Unguarded, that stale DETACH stopped
    // `streaming` out from under the new owner and the freshly re-attached
    // window went permanently silent.
    self.store.mutex.lock();
    const reap_id: ?u128 = blk: {
        const s = self.store.table.getByChannel(channel) orelse break :blk null;
        if (s.bridge_ctx != @as(?*anyopaque, self)) break :blk null; // stale: not ours
        s.streaming = false;
        s.bridge_ctx = null;
        s.bridge_data = null;
        s.bridge_exit = null;
        s.bridge_lost = null;
        s.bridge_busy = null;
        s.bridge_cwd = null;
        s.has_descendants = null;
        s.bound = false;
        s.unattached_since_ms = self.clock.now();
        s.last_activity_ms = self.clock.now();
        // A dead, now-unbound, non-relaunchable session is unreconnectable
        // garbage: reap it immediately (below, off the lock) so it can't linger
        // as a dead-end chooser row or be re-materialized after a restart.
        break :blk if (!s.alive and !s.relaunchable) s.id else null;
    };
    self.store.mutex.unlock();
    if (reap_id) |id| self.store.reapUnboundTombstone(id);
    // The roster changed (a session is now detached, and possibly reaped).
    self.markRosterDirty();
}

pub fn handleClose(self: *Server, channel: u128) void {
    // Terminate the child + free the session (§4.2). Idempotent on a stale
    // channel (closing a nonexistent target succeeds silently). Two-phase to
    // avoid the deadlock: UNLINK under the lock, then terminate+free OUTSIDE it
    // (terminate joins the pty reader, whose sink takes this very lock).
    self.store.mutex.lock();
    const s = blk: {
        const sess = self.store.table.getByChannel(channel) orelse break :blk null;
        // OWNERSHIP GUARD (same rule as handleDetach/handleFlow, and the one
        // that matters most: this branch KILLS the child). During a
        // reconnect/rebuild swap the NEW connection ATTACHes — rebinding the
        // bridge to itself — and only then does the old surface's teardown
        // arrive over the still-open OLD connection. Unguarded, that stale
        // CLOSE terminated the session the new owner had just re-attached,
        // leaving a live-looking pane with a dead session behind it.
        //
        // The test is "bridged to SOMEONE ELSE", not handleDetach's stricter
        // "bridged to me": an UNBOUND session (bridge_ctx null — orphaned by
        // a DETACH or a dropped connection) has no owner to protect, and
        // refusing to close it would only leak it until the idle TTL.
        if (sess.bridge_ctx) |ctx| {
            if (ctx != @as(*anyopaque, self)) break :blk null;
        }
        break :blk sess;
    };
    const unlinked = if (s) |sess| self.store.table.unlink(sess.id) else null;
    self.store.mutex.unlock();
    if (unlinked) |u| {
        self.store.freeUnlinked(u);
        // The alive set shrank — refresh the reboot-floor metadata (§5.4,
        // T12). No-op when persistence is disabled or the channel was stale.
        self.store.persistMeta();
        // A closed session may have been the last one a stored layout blob
        // referenced (§5.4 "Resume all", T18) — reap orphaned blobs and
        // rewrite the layout file so it doesn't accumulate dead topology.
        if (self.store.reapLayouts() > 0) self.store.persistLayouts();
    }
    // A session was closed and freed.
    self.markRosterDirty();
}

/// `CLOSE_SESSION` (0x2c): end a session BY SESSION ID — the session-scoped
/// equivalent of `handleClose`, for the chooser's "Kill" action on a BROWSED
/// session that has no local pane (hence no channel to address `CLOSE` at).
/// Resolves the session by id, then reuses the EXACT two-phase lock discipline
/// of `handleClose` (UNLINK under the lock, then terminate+free OUTSIDE it, so
/// the pty reader's sink — which takes this very lock — can't deadlock). Replies
/// `CLOSE_SESSION_RESULT{session_id, ok, found}` on the request `channel`
/// (same-channel RPC, like `handleGetCwd`). `found` = a session with that id
/// existed; `ok` = it was closed.
pub fn handleCloseSession(self: *Server, channel: u128, payload: []const u8) void {
    var parsed = protocol.parseJson(protocol.CloseSession, self.alloc, payload) catch {
        // Malformed request: we can't extract an id, but still give the client a
        // definitive answer (found=false, ok=false) rather than a silent hang.
        self.sendJson(.close_session_result, channel, protocol.CloseSessionResult{
            .session_id = "",
            .ok = false,
            .found = false,
        }) catch {};
        return;
    };
    defer parsed.deinit();
    const req = parsed.value;

    // Stable copy of the session id for the reply (the parsed value is freed by
    // the trailing defer before sendJson runs through the writer queue).
    var id_buf: [64]u8 = undefined;
    const id_len = @min(req.session_id.len, id_buf.len);
    @memcpy(id_buf[0..id_len], req.session_id[0..id_len]);
    const id_copy = id_buf[0..id_len];

    // Phase 1: UNLINK under the lock (mirrors handleClose, but resolved by id).
    self.store.mutex.lock();
    const s = self.store.table.getByIdStr(req.session_id);
    const found = s != null;
    const unlinked = if (s) |sess| self.store.table.unlink(sess.id) else null;
    self.store.mutex.unlock();

    // Reply BEFORE the teardown (T326): `found` and `ok` are both decided by
    // the unlink and cannot change below, while phase 2 terminates a live
    // child and rewrites two files on disk — work that has exceeded the
    // client's 5s RPC budget on a loaded box, making a Kill that WORKED
    // report error.Timeout. The reply's latency must not depend on the
    // teardown's duration.
    self.sendJson(.close_session_result, channel, protocol.CloseSessionResult{
        .session_id = id_copy,
        .ok = unlinked != null,
        .found = found,
    }) catch {};
    // The roster changed the moment the unlink landed — subscribers that
    // refetch will no longer see the session, terminated or not.
    self.markRosterDirty();

    // Phase 2: terminate+free OUTSIDE the lock, then refresh reboot-floor
    // metadata and reap orphaned layout blobs — EXACTLY like handleClose.
    if (unlinked) |u| {
        self.store.freeUnlinked(u);
        self.store.persistMeta();
        if (self.store.reapLayouts() > 0) self.store.persistLayouts();
    }
}

/// `GET_CWD` (§WP4): on-demand "what is this session's child cwd?". Looks the
/// session up by `session_id`, queries the OS for its child process's CURRENT
/// working directory, and replies `CWD{session_id, path?, ok}` on the SAME
/// request channel (the client correlates the reply by request channel).
///
/// The OS query (`proc_pidinfo` / PEB read) runs OUTSIDE `store.mutex`: we
/// snapshot the `session.Child` handle under the lock, drop the lock, then
/// query. A `Child` handle stays valid until the child is `terminate`d, and a
/// concurrent CLOSE only terminates after unlinking, so the worst case is the
/// query failing gracefully (→ `ok = false`), never a use-after-free of the
/// session table entry.
pub fn handleGetCwd(self: *Server, channel: u128, payload: []const u8) void {
    var parsed = protocol.parseJson(protocol.GetCwd, self.alloc, payload) catch return;
    defer parsed.deinit();
    const req = parsed.value;

    // Snapshot the child handle (a value copy of the vtable handle) under the
    // lock; do the OS query unlocked.
    self.store.mutex.lock();
    const s = self.store.table.getByIdStr(req.session_id);
    const child: ?session.Child = if (s) |sess| (if (sess.alive) sess.child else null) else null;
    self.store.mutex.unlock();

    // Stable copy of the session_id for the reply (the parsed value is freed by
    // the trailing defer before sendJson runs through the writer queue).
    var id_buf: [64]u8 = undefined;
    const id_len = @min(req.session_id.len, id_buf.len);
    @memcpy(id_buf[0..id_len], req.session_id[0..id_len]);
    const id_copy = id_buf[0..id_len];

    const cwd: ?[]u8 = if (child) |c| c.queryCwd(self.alloc) else null;
    defer if (cwd) |p| self.alloc.free(p);

    self.sendJson(.cwd, channel, protocol.Cwd{
        .session_id = id_copy,
        .path = cwd,
        .ok = cwd != null,
        // POSITIVE existence signal (T06b): restore probes must be able to
        // tell "this session id is gone from the table" (safe to forget the
        // layout entry) apart from "the session exists but the cwd read
        // failed / child exited" (keep the entry; it is still attachable).
        .found = s != null,
    }) catch {};
}
