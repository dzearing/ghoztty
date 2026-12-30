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
const waitUntil = @import("test_util.zig").waitUntil;

const Server = server.Server;
const bridgeBusy = server.bridgeBusy;
const bridgeCwd = server.bridgeCwd;
const bridgeData = server.bridgeData;
const bridgeExit = server.bridgeExit;
const bridgeFgPid = server.bridgeFgPid;
const bridgeLost = server.bridgeLost;
const dataPayloadBody = server.dataPayloadBody;
const quietAttach = server.quietAttach;

// --- Control frame handling ----------------------------------------------

/// Dispatch one inbound control frame. All payloads are untrusted; a malformed
/// payload or unknown id is ignored (never a crash, §15 M3).
pub fn handleControlFrame(self: *Server, frame: protocol.Frame) void {
    switch (frame.type) {
        .open => self.handleOpen(frame.channel, frame.payload),
        .attach => self.handleAttach(frame.payload),
        .resize => self.handleResize(frame.channel, frame.payload),
        .signal => self.handleSignal(frame.channel, frame.payload),
        .detach => self.handleDetach(frame.channel),
        .close => self.handleClose(frame.channel),
        .close_session => self.handleCloseSession(frame.channel, frame.payload),
        .get_cwd => self.handleGetCwd(frame.channel, frame.payload),
        .list_sessions => self.handleListSessions(frame.channel),
        .handoff => {
            const wake = self.handoff_request orelse return;
            const n = self.negotiated catch return;
            if (!n.agent_handoff or !n.agent_handoff_rename or !n.agent_handoff_request) return;
            if (frame.channel != protocol.control_channel or !std.mem.eql(u8, frame.payload, "{}")) return;
            wake(); // The supervisor alone chooses the candidate and checks the drain gate.
        },
        .set_layout => self.handleSetLayout(frame.channel, frame.payload),
        .get_layouts => self.handleGetLayouts(frame.channel),
        .relaunch => self.handleRelaunch(frame.payload),
        .ping => self.handlePing(frame.payload),
        .flow => self.handleFlow(frame.payload),
        .metrics_sub => self.handleMetricsSub(frame.payload),
        .metrics_unsub => self.handleMetricsUnsub(),
        .session_cpu_sub => self.handleSessionCpuSub(frame.payload),
        .session_cpu_unsub => self.handleSessionCpuUnsub(),
        .sessions_sub => self.handleSessionsSub(),
        .sessions_unsub => {
            self.sessions_push = false;
            self.store.removeRosterListener(&self.roster_listener);
        },
        .proc_list => self.handleProcList(frame.channel, frame.payload),
        .proc_kill => self.handleProcKill(frame.channel, frame.payload),
        .proc_spawn => self.handleProcSpawn(frame.channel, frame.payload),
        .viewer_open => self.handleViewerOpen(frame.channel, frame.payload),
        .viewer_fetch => self.handleViewerFetch(frame.channel, frame.payload),
        .viewer_close => self.handleViewerClose(frame.payload),
        .web_request => if (self.webTunnel()) |t| t.request(frame.channel, frame.payload),
        .web_read => if (self.webTunnel()) |t| t.read(frame.channel, frame.payload),
        .web_close => if (self.webTunnel()) |t| t.close(frame.payload),
        // The remaining types are agent→client replies (the agent produces
        // them) or out of scope: ignore.
        else => {},
    }
}

/// Tell the client we will NOT open a session, and why (T469).
///
/// Silent on a peer that did not negotiate `capability.open_failed`: 0x06 is
/// a new opcode and an unknown opcode is a FATAL FRAMING ERROR for the
/// receiver, so emitting it to an older app would turn a refused pane into a
/// dropped connection — every other pane on that link with it. Such a peer
/// gets the pre-T469 behavior (silence, then its own 10 s timeout), which is
/// the graceful degradation the agent-contract rules require.
///
/// Best-effort by design: if the reply cannot be enqueued the client still
/// has its timeout, so a failure here costs latency, never correctness.
pub fn sendOpenFailed(
    self: *Server,
    channel: u128,
    reason: []const u8,
    detail: ?[]const u8,
    req_id: ?u64,
) void {
    const ok = if (self.negotiated) |n| n.open_failed else |_| false;
    if (!ok) return;
    self.sendJson(.open_failed, channel, protocol.OpenFailed{
        .reason = reason,
        .detail = detail,
        .req_id = req_id,
    }) catch {};
}

/// Tell the client we cannot answer its ATTACH, and why (T657).
///
/// Only for refusals `ATTACHED` has no way to express — `not_found`, `dead`
/// and `attached_elsewhere` are answered with an ordinary `ATTACHED`
/// carrying that status, and always have been. Same gate, same
/// best-effort posture and same reasoning as `sendOpenFailed`: an unknown
/// opcode is a fatal framing error, so an older peer gets silence and its
/// own timeout rather than a dropped connection.
///
/// Sent on the CONTROL channel, like the `not_found` reply: there is no
/// session, so there is no session channel to speak on.
pub fn sendAttachFailed(self: *Server, reason: []const u8, detail: ?[]const u8, req_id: ?u64) void {
    const ok = if (self.negotiated) |n| n.attach_failed else |_| false;
    if (!ok) return;
    self.sendJson(.attach_failed, protocol.control_channel, protocol.AttachFailed{
        .reason = reason,
        .detail = detail,
        .req_id = req_id,
    }) catch {};
}

pub fn handleOpen(self: *Server, req_channel: u128, payload: []const u8) void {
    var parsed = protocol.parseJson(protocol.Open, self.alloc, payload) catch |err| {
        self.sendOpenFailed(
            req_channel,
            protocol.OpenFailed.Reason.malformed_request,
            @errorName(err),
            null, // the request did not parse, so it has no id to echo
        );
        return;
    };
    defer parsed.deinit();
    const open = parsed.value;

    // Spawn the child (real pty).
    const spawned = self.spawner.spawn(open) catch |err| {
        // SAY SO (T469). A spawn failure is the most common refusal a user
        // can actually fix — a shell path that does not exist, a command
        // that is not on PATH — and it used to be the one that looked
        // identical to every other: a blank pane and, ten seconds later,
        // "error starting IO thread: error.Timeout".
        std.log.warn("OPEN refused: spawn failed err={s}", .{@errorName(err)});
        self.sendOpenFailed(
            req_channel,
            protocol.OpenFailed.Reason.spawn_failed,
            @errorName(err),
            open.req_id,
        );
        return;
    };

    // Stable copy of the child's tty path (wp3): `Result.tty` borrows storage
    // the child frees on terminate, so copy it before any window where an
    // exit/teardown could race the OPENED send below.
    var tty_buf: [128]u8 = undefined;
    const tty_copy: ?[]const u8 = if (spawned.tty) |t| blk: {
        const n = @min(t.len, tty_buf.len);
        @memcpy(tty_buf[0..n], t[0..n]);
        break :blk tty_buf[0..n];
    } else null;

    self.store.mutex.lock();
    const s = self.store.table.create(
        spawned.child,
        spawned.pid,
        open.rows,
        open.cols,
        self.ring_bytes,
        self.clock.now(),
    ) catch |err| {
        // Cap hit or OOM: terminate the orphaned child OUTSIDE the lock (the
        // terminate→reader-join deadlock rule), then drop.
        //
        // SAY SO (T278). The client gets no OPENED and eventually times out
        // with a pane that has no shell in it; before this, the agent's own
        // log said nothing either, so the one place that knew WHY kept it to
        // itself. Counts, not just the error name — "at the live cap" and
        // "out of memory" are different problems with the same symptom.
        const live = self.store.table.liveCount();
        const dead = self.store.table.deadCount();
        const cap = self.store.table.max_live;
        self.store.mutex.unlock();
        std.log.warn(
            "OPEN refused: {s} (live={d}/{d} dead={d}/{d})",
            .{ @errorName(err), live, cap, dead, session.max_dead_sessions },
        );
        // ...and tell the CLIENT, which is the half T278 left undone: the
        // log entry above only ever reached whoever went looking for it,
        // while the person watching the blank pane learned nothing.
        var detail_buf: [protocol.OpenFailedCopy.detail_max]u8 = undefined;
        const detail = std.fmt.bufPrint(
            &detail_buf,
            "live={d}/{d} dead={d}/{d}",
            .{ live, cap, dead, session.max_dead_sessions },
        ) catch null;
        self.sendOpenFailed(req_channel, switch (err) {
            error.TooManySessions => protocol.OpenFailed.Reason.session_cap,
            else => protocol.OpenFailed.Reason.out_of_memory,
        }, detail, open.req_id);
        spawned.child.terminate();
        return;
    };
    // Record a human-readable command label for LIST_SESSIONS (T10): the
    // explicit command if the client asked for one, else the resolved shell.
    // Best-effort (setArgv swallows OOM) — a missing label just lists as null.
    if (open.command) |cmd| {
        s.setArgv(cmd);
    } else if (open.shell) |sh| {
        s.setArgv(sh);
    }
    // Record the working directory the child was spawned in (T132). Without
    // this the field stayed null for every session ever opened, so it was
    // never written to `sessions.json` and `handleRelaunch` passed a null cwd
    // — a session that outlived the agent (reboot, agent upgrade) respawned in
    // the AGENT's own inherited cwd. On the win32 auto-launch path that is the
    // launching process's cwd (`C:\Windows\System32` for a detached script),
    // which is how a relaunched pane came back in the wrong directory.
    if (open.cwd) |c| s.setCwd(c);
    // Record WHICH PANE this session belongs to (T552). The agent keeps no
    // other part of a session's env — `protocol.Relaunch` explains why
    // RELAUNCH has to re-send it — but this one key is identity rather than
    // environment: it is the only answer to "which pane is this session in?"
    // once the app is closed and `+list --json`'s `session_id` (T332, the
    // same join in the other direction) cannot be asked at all.
    if (protocol.Open.paneIdOf(open.env)) |pane| s.setPaneId(pane);
    // Pin persistent local sessions so the idle-TTL reaper never evicts them
    // while orphaned (§7.1, T11). Set by the local-agent client for panes the
    // viewer's session-layout manifest references; false for cross-machine.
    s.pinned = open.pinned;
    // Record the pty slave path (wp3) so a later ATTACH can re-report it.
    s.setTty(tty_copy);
    // A holder-backed session (T905) records where its ConPTY actually
    // lives, so `sessions.json` names a survivor an agent restart can find.
    if (spawned.holder) |h| s.setHolder(h.pipe, h.pid, h.stamp);
    // Bind the new session to THIS connection: install the outbound bridge so
    // live output frames to our writer, mark it bound (so the idle reaper leaves
    // it alone), and track its channel so disconnect detaches just our sessions.
    self.bindLocked(s);
    const channel = s.channel;
    const id_copy = s.id_str; // value copy; safe to use after unlock
    const pid = s.pid;
    const child = s.child; // value copy of the vtable handle
    self.store.mutex.unlock();

    // Arm the durability gate BEFORE the reader thread exists (T911): from
    // here on a holder-backed child acks what is on disk rather than what it
    // delivered, so an agent crash cannot take the stretch since the last
    // ring snapshot with it. Zero releases nothing — `snapshotRings` raises
    // the watermark from there. Only when this store actually snapshots
    // rings; with persistence off there is no durability to wait for.
    if (self.store.rings_dir != null and self.store.durable_ack) child.releaseTo(0);

    // Hand the (real pty) child its channel + output sink so its reader thread
    // routes master-fd output to the STORE (stable across reconnects). Done
    // AFTER unlock because the sink itself takes the store lock. The fake child
    // ignores this (attach == null).
    child.attach(self.store, session.SessionStore.onChildOutputTrampoline, channel);

    self.sendJson(.opened, channel, protocol.Opened{
        .session_id = id_copy[0..],
        .pid = pid,
        .tty = tty_copy,
        .req_id = open.req_id,
    }) catch {};
    // T4373: every OPEN names the session and shell it created. The agent
    // logged ATTACHes but never OPENs, so a report of "a new pane came up
    // on a running process" had no record of which sessions were ever new.
    std.log.info("OPEN session={s} pid={d} pane={s}", .{
        id_copy[0..],
        pid,
        protocol.Open.paneIdOf(open.env) orelse "-",
    });

    // A new session entered the alive set — durably record the reboot-floor
    // metadata (§5.4, T12). Runs after our unlock; no-op when persistence is
    // disabled (meta_path null, e.g. every test + non-persistent serve path).
    self.store.persistMeta();
    // A new session exists.
    self.markRosterDirty();
}

/// Bind session `s` to this connection: point its outbound bridge at us, mark it
/// bound + streaming, and record its channel for detach-on-disconnect. Caller
/// holds `store.mutex`. Idempotent-ish: re-binding repoints the bridge.
pub fn bindLocked(self: *Server, s: *session.Session) void {
    // T1506: another connection is holding this session and is about to
    // lose it (the newest ATTACH wins, T703). Tell it, on the session's own
    // channel, so its pane can say so instead of looking alive forever. The
    // previous holder is still a live Server here: `detachAll` and
    // `handleDetach` clear `bridge_ctx` under this same store lock before a
    // connection goes away. Lock order store -> write_mutex, as every
    // bridge callback already takes it.
    if (s.bridge_ctx) |prev_ctx| {
        if (prev_ctx != @as(*anyopaque, self)) {
            const prev: *Server = @ptrCast(@alignCast(prev_ctx));
            prev.notifyTakenLocked(s.channel);
        }
    }
    s.bridge_ctx = self;
    s.bridge_data = bridgeData;
    s.bridge_exit = bridgeExit;
    s.bridge_fgpid = bridgeFgPid;
    s.bridge_cwd = bridgeCwd;
    // The busy bridge is the capability gate (T356): with it absent the store's
    // `sampleDescendants` skips its process-table walk entirely, so an agent
    // whose attached clients are all too old to understand
    // `META{has_descendants}` does no sampling work at all.
    s.bridge_busy = if (self.negotiated) |n|
        (if (n.session_busy) bridgeBusy else null)
    else |_|
        null;
    // T1793: only a viewer that will respawn a lost session in place is told
    // it was lost. Every other viewer gets the plain EXIT it understands,
    // and the store then treats the loss as an exit, so no tombstone is left
    // behind for a pane that closes on it.
    s.bridge_lost = if (self.negotiated) |n|
        (if (n.holder_lost) bridgeLost else null)
    else |_|
        null;
    // Reset the sampler baseline so a freshly-(re)bound viewer receives the
    // CURRENT foreground pid on the next tick even if it hasn't changed —
    // the previous viewer's pushes died with its connection (wp3). Same
    // reasoning for the descendants answer: null is the client's UNKNOWN, and
    // a fresh viewer must be told rather than inherit a dead one's state.
    s.fg_pid = 0;
    s.has_descendants = null;
    // FLOW catch-up watermark (`catchUpLocked`): a fresh bind starts at the
    // current tail, so a stale value from an earlier viewer can never make a
    // later resume re-send history. ATTACH/RELAUNCH advance it past their own
    // replay once that is framed.
    s.sent_offset = s.out_offset.value;
    s.bound = true;
    // A viewer is looking at it again: the long-unattached clock (T534)
    // restarts from the NEXT detach, not from some earlier one.
    s.unattached_since_ms = null;
    // A client attached: the session is in use, so it is not a stale
    // reboot-floor leftover -- reset its unclaimed-restart allowance.
    s.unclaimed_restarts = 0;
    s.streaming = true;
    // Track the channel once (avoid dupes across re-attach within one conn).
    for (self.bound_channels.items) |c| if (c == s.channel) return;
    self.bound_channels.append(self.alloc, s.channel) catch {};
}

pub fn handleAttach(self: *Server, payload: []const u8) void {
    var parsed = protocol.parseJson(protocol.Attach, self.alloc, payload) catch |err| {
        // SAY SO (T657). This was the one genuinely silent ATTACH path: the
        // client's parked `.attached` slot had no frame to wake on, so a
        // request we rejected in microseconds cost it the full 10 s
        // `rpc_open_timeout_ns` and then surfaced as `error.Timeout` — the
        // symptom we produced, never the cause we knew.
        std.log.warn("ATTACH refused: payload did not parse err={s}", .{@errorName(err)});
        self.sendAttachFailed(
            protocol.AttachFailed.Reason.malformed_request,
            @errorName(err),
            null, // the request did not parse, so it has no id to echo
        );
        return;
    };
    defer parsed.deinit();
    const att = parsed.value;

    self.store.mutex.lock();
    defer self.store.mutex.unlock();

    // Unknown session → not_found. We reply on the control channel; the
    // client correlates by session_id in its pending-attach table. A session
    // another ATTACH is still taking a snapshot of (T3165) is waited for
    // first, with the store lock given up, so the two attaches take turns.
    const s = if (self.store.table.getByIdStr(att.session_id)) |found|
        self.store.waitEmuIdleLocked(found.id)
    else
        null;
    if (s == null) {
        self.sendJson(.attached, protocol.control_channel, protocol.Attached{
            .status = .not_found,
            .req_id = att.req_id,
        }) catch {};
        return;
    }
    self.attachLocked(s.?, att);
}

/// The body of `handleAttach` for a session that exists and that no other
/// ATTACH is borrowing. Caller holds the store lock, and still holds it on
/// return; in between, a snapshot is serialized with it RELEASED (T3165).
pub fn attachLocked(self: *Server, s: *session.Session, att: protocol.Attach) void {

    if (!s.alive) {
        // Tombstone → dead + exit_code (§7.1/§7.4). `relaunchable` distinguishes
        // a session materialized from disk (T12b, no exit_code, RELAUNCH-able)
        // from a child that genuinely exited this run.
        // cwd/argv ride the DEAD reply too (T230). The viewer's default
        // policy no longer respawns the recorded command — it opens a FRESH
        // shell in the recorded cwd and NAMES the old command in a notice —
        // so both are display/placement inputs it can only get from here.
        // Borrowing the session's strings is safe: we hold the store lock
        // across the encode, exactly like the alive branch below.
        self.sendJson(.attached, s.channel, protocol.Attached{
            .status = .dead,
            .req_id = att.req_id,
            .exit_code = s.exit_code,
            .relaunchable = s.relaunchable,
            .rows = s.rows,
            .cols = s.cols,
            .cwd = if (s.cwd) |c| c else null,
            .argv = if (s.argv) |a| a else null,
            .foreground_cmd = if (s.fg_cmd) |f| f else null,
        }) catch {};
        return;
    }

    // Alive: (re)BIND the session to THIS connection — this is the close-laptop
    // reconnect path. The session may have been orphaned (its previous
    // connection dropped); binding repoints the bridge at our writer so live
    // output resumes flowing, and clears the orphan/idle-reap eligibility.
    //
    // UNCONDITIONALLY, including when another connection still holds the
    // bridge, and that is the contract rather than an oversight (T703): the
    // newest ATTACH wins, `Attached.attached_elsewhere` is never set and
    // `att.force` is never read. §5.3 once specified a polite refusal here,
    // but the two paths that re-attach most — the reconnect swap and launch
    // restore, both re-attaching a session their OWN superseded connection
    // holds — would each have paid a refusal plus a forced retry to reach
    // the same bind. The loser is not notified — its stream simply stops —
    // but it cannot take the session down with it either: `detachAll` only
    // unbinds sessions whose `bridge_ctx` is still that connection, so the
    // stolen-from viewer's eventual shutdown leaves this bind alone.
    //
    // The consequence the app owns, not us: a second viewer attaching to a
    // session somebody is looking at TAKES it. `App.AttachProbe`'s
    // `.skip_live_holders` policy is where that is adjudicated (T851), on
    // the roster's attached flag, because the client is the side that knows
    // whether the holder is a live window or its own dropped connection.
    //
    // A future agent that does want to refuse must gate the refusal on a
    // negotiated capability — see `protocol.Attach.force`.
    self.bindLocked(s);

    // Capture the snapshot anchor S (= current outbound offset; a real grid
    // snapshot is `// TODO(snapshot)`). Resume the session's dims to the
    // attaching client's geometry — but FIRST record the geometry the ring
    // tail was drawn at, so the reply can tell the client what size to
    // replay at (T106; see protocol.Attached.replay_rows).
    const now = self.clock.now();
    const replay_rows = s.rows;
    const replay_cols = s.cols;
    s.setGeometry(att.rows, att.cols);
    s.last_activity_ms = now;
    // ...unless the quiet-attach seam is armed, in which case the geometry is
    // recorded and the child is left alone, so nothing repaints behind the
    // injection below (T804).
    if (!quietAttach()) s.child.resize(att.rows, att.cols, 0, 0) catch {};
    // Re-attach repaint: the geometry restored here is only the pre-layout
    // seed; the client sends an authoritative RESIZE once the pane is live
    // (threadEnter, 106dcdc9c). Latch a one-shot SIGWINCH onto that RESIZE so
    // alt-screen apps repaint even when the restored size is byte-identical
    // (else they stay blank until a manual resize). See winch_on_next_resize.
    s.winch_on_next_resize = !quietAttach();
    const snapshot_at = s.snapshotOffset();

    self.sendJson(.attached, s.channel, protocol.Attached{
        .status = .alive,
        .req_id = att.req_id,
        .rows = s.rows,
        .cols = s.cols,
        .cwd = if (s.cwd) |c| c else null,
        .title = if (s.title) |t| t else null,
        .snapshot_at_offset = snapshot_at,
        // pid/tty (wp3): re-attach is how an app relaunch recovers every
        // persistence pane, so `getProcessInfo` metadata must ride ATTACHED
        // too (OPENED went to the previous app process). Sent under the
        // store lock, so borrowing the session's strings is safe.
        .pid = s.pid,
        .tty = if (s.tty) |t| t else null,
        .replay_rows = replay_rows,
        .replay_cols = replay_cols,
    }) catch {};

    // Gap-fill / CATCH-UP (§7.3) + grid snapshot (FIX 2). Replay everything the
    // client missed while it was gone; then, when the peer negotiated
    // `grid_snapshot`, append a self-contained VT repaint of the CURRENT
    // visible screen so the pane is exact and NEVER blank — even when the paint
    // predates the ring (deep scrollback evicted, or a full-screen app whose
    // `?1049h` enter-alt scrolled out). Live DATA then resumes from offset > S.
    const want_snapshot = if (self.negotiated) |n| n.grid_snapshot else |_| false;
    const want_scrollback = if (self.negotiated) |n| n.grid_scrollback else |_| false;

    // A SNAPSHOT-LESS attach: the client brings no resume point, because it
    // has never held this session's output at all — a pane rebuilt from an
    // agent-held layout blob ("Restore All"), or one resumed from the chooser
    // for a session this viewer has never had open (T621). Its history can
    // only come from us, and until `grid_scrollback` the only thing that
    // carried history was the raw ring: up to 2 MB per pane on the wire, over
    // a relay for the cross-machine case, and a concatenation of segments
    // drawn at geometries that are no longer this client's.
    //
    // With the capability negotiated the snapshot carries that history
    // instead, reflowed to the size THIS client just asked for, so the ring
    // replay below has nothing left to contribute.
    const fresh_attach = att.last_byte_offset == 0;
    const snapshot_scrollback = want_snapshot and want_scrollback and fresh_attach;

    // Take the snapshot BEFORE deciding what to replay: the decision to skip
    // the ring is only safe if we actually have a repaint to send instead.
    // `gridSnapshotAlloc` returns null for a session with no emulator (one
    // that has produced no output, or whose ring was restored from disk into a
    // fresh process), and a serialization failure degrades to null too — in
    // either case the ring is once again the only thing that knows anything,
    // and skipping it would have left the pane blank.
    //
    // Serialized with the store lock RELEASED (T3165, PA-I05 part 2): a
    // scrollback-bearing snapshot is megabytes of work, and under the one
    // store lock every other session's output waited for it. `emu_busy`
    // keeps the parts that must not move still meanwhile: this session's
    // reader parks instead of appending, so the ring and the offset stay at
    // the anchor `S` the ATTACHED reply above already named, and a free of
    // the session waits for us. Only this session's output waits.
    var snapshot: ?[]u8 = null;
    defer if (snapshot) |b| self.alloc.free(b);
    var on_alt_screen = false;
    if (want_snapshot) {
        const id = s.id;
        self.store.beginEmuBorrowLocked(s);
        self.store.mutex.unlock();
        snapshot = s.gridSnapshotAlloc(self.alloc, .{ .scrollback = snapshot_scrollback });
        if (snapshot != null) on_alt_screen = s.gridOnAltScreen();
        if (self.attach_unlocked_hook) |h| h.f(h.ctx, self, s);
        self.store.mutex.lock();
        const still_ours = self.store.table.getById(id) == s and
            s.bridge_ctx == @as(?*anyopaque, self);
        self.store.endEmuBorrowLocked(s);
        // Closed, or taken by another connection, while we serialized:
        // there is nobody left on this connection to send the rest to.
        // (`s` is still valid here - the store lock is held.)
        if (!still_ours) return;
        std.debug.assert(s.snapshotOffset() == snapshot_at);
    }
    const have_snapshot = if (snapshot) |b| b.len > 0 else false;

    // Two reasons to skip the raw replay, both requiring a snapshot in hand:
    //
    //   * ALTERNATE screen — the ring tail is alt-screen paint written WITHOUT
    //     its (evicted) `?1049h` enter, and replaying it onto the client's
    //     primary screen is exactly what smeared/blanked the pane. The
    //     snapshot re-enters alt and repaints, so it stands alone.
    //   * SCROLLBACK-BEARING snapshot on a fresh attach — the replay would be
    //     a second, worse copy of what the snapshot already carries.
    //
    // A DELTA re-attach on the primary screen still gets its raw replay: that
    // is the gap-fill for output produced while the client was gone, and the
    // snapshot deliberately omits scrollback there so the two do not overlap.
    const skip_replay = have_snapshot and (on_alt_screen or snapshot_scrollback);

    // Set when the ring replay goes out through the bounded catch-up path
    // instead of as one frame (T3028); `sent_offset` is then that path's.
    var replay_deferred = false;
    if (att.last_byte_offset < snapshot_at) {
        const base = s.ring.base_offset;
        var replay_from = att.last_byte_offset;
        // Bounded (T3028, PA-I14): the replay counts against the DATA
        // queue's room like every other output byte. With a snapshot to
        // follow it must go out first and in one piece, so a queue that
        // cannot hold all of it gets the NEWEST part that fits, and the
        // trimmed head is reported below like any other lost gap.
        if (!skip_replay and have_snapshot) {
            const room = self.dataQueueRoom();
            if (snapshot_at - @max(replay_from, base) > room)
                replay_from = snapshot_at - room;
        }
        // T621: not on a scrollback-bearing fresh attach. The client is not
        // resuming from a point we lost — it never had one — and the number
        // this would print is the whole ring base, a "lost during disconnect"
        // sentence about a disconnect that never happened. What that pane is
        // getting is the emulator's retained history, whose depth the ring
        // base does not describe. (It was invisible in practice anyway: the
        // repaint's own ED2 erases the two lines it writes.)
        if (@max(replay_from, base) > att.last_byte_offset and !snapshot_scrollback) {
            // The exact resume point was evicted (or trimmed for room,
            // T3028). Emit a marker for the genuinely-lost deep scrollback
            // ABOVE the visible screen, then replay from the oldest byte we
            // still have.
            const lost = @max(replay_from, base) - att.last_byte_offset;
            var marker_buf: [96]u8 = undefined;
            const marker = std.fmt.bufPrint(
                &marker_buf,
                "\r\n[ghoztty: {d} bytes of scrollback lost during disconnect]\r\n",
                .{lost},
            ) catch "";
            // A repaint, not stream bytes (T739): the marker is OUR sentence
            // about the hole, anchored at the client's resume point. Counted
            // as stream, it pushes the client's recorded offset past a
            // position the session never produced.
            if (marker.len > 0) self.sendRepaint(s.channel, att.last_byte_offset, marker) catch {};
        }
        if (replay_from < base) replay_from = base;
        if (!skip_replay and !have_snapshot) {
            // Nothing follows the replay, so it can wait for room like a
            // paused viewer's gap: the catch-up path sends what fits now,
            // in order, and the writer calls back for the rest (T3028).
            s.sent_offset = replay_from;
            self.catchUpLocked(s);
            replay_deferred = true;
        } else if (!skip_replay) {
            const want: usize = @intCast(snapshot_at - replay_from);
            if (want > 0) {
                const buf = self.allocDataPayload(want) catch return;
                if (s.ring.slice(replay_from, snapshot_at, dataPayloadBody(buf))) |n| {
                    self.enqueueDataPayload(.data, s.channel, replay_from, buf, n) catch {};
                } else self.alloc.free(buf);
            }
        }
    }

    // Grid snapshot: a clean repaint of the visible screen AT offset S (plain
    // VT any emulator renders) at the live continuation point, so the client
    // paints it right before live output resumes. `gridSnapshotAlloc` returns
    // null for a session that produced no output (no emulator yet), in which
    // case the ring replay above already stands alone.
    //
    // Framed as a REPAINT (T739): its bytes are anchored at S and the stream
    // continues at S, so a client that counted them would record a resume
    // point S + snap.len — past our own head, by exactly the size of the
    // repaint we just injected. That is indistinguishable from live output at
    // S unless we say which it is, which is what `sendRepaint` does (and
    // degrades to `sendData` for a peer that cannot be told).
    if (want_snapshot) {
        // The size of what we INJECT, which is exactly the error a client
        // that counts it will carry (T739) — and the only place that number
        // is visible from, since this frame looks like ordinary output on
        // the wire. 0 means a session with no emulator yet: nothing to
        // repaint, the ring replay above stands alone.
        std.log.info("ATTACH ch={x}: grid snapshot {d} byte(s) at {d} (scrollback={}, ring replay {s})", .{
            s.channel,
            if (snapshot) |b| b.len else 0,
            snapshot_at,
            snapshot_scrollback,
            if (skip_replay) "skipped" else "sent",
        });
        if (snapshot) |b| {
            if (b.len > 0) self.sendRepaint(s.channel, snapshot_at, b) catch {};
        }
    }
    // This viewer now has everything up to S; live output continues from there
    // (and a FLOW resume catches up from here — `catchUpLocked`). A deferred
    // replay owns `sent_offset` already: it stands at what has been framed.
    if (!replay_deferred) s.sent_offset = snapshot_at;
}
