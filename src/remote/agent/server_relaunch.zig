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
const server_session_verbs = @import("server_session_verbs.zig");
const server_roster = @import("server_roster.zig");
const waitUntil = @import("test_util.zig").waitUntil;

const Server = server.Server;
const catch_up_chunk = server.catch_up_chunk;
const dataPayloadBody = server.dataPayloadBody;

/// `RELAUNCH` (§5.4 reboot floor, T12b): respawn a DEAD, relaunchable session
/// (materialized from disk at start) — or idempotently rebind an already-alive
/// one — under its recorded `argv`/`cwd`, re-keyed into the SAME session id +
/// data channel, then stream fresh output and reply `RELAUNCHED` on that channel.
///
/// Locking/spawn discipline mirrors `handleOpen`: validate + snapshot the
/// relaunch inputs (argv/cwd copies, channel) UNDER the store lock, drop the
/// lock, spawn the child OUTSIDE it (fork+exec must never run under the mutex
/// that serializes every output chunk), then re-lock, re-find (the reaper could
/// have evicted it during the spawn), install the child, and revive.
pub fn handleRelaunch(self: *Server, payload: []const u8) void {
    var parsed = protocol.parseJson(protocol.Relaunch, self.alloc, payload) catch return;
    defer parsed.deinit();
    const req = parsed.value;

    // Stable copy of the session id for the reply/re-lookup (the parsed value is
    // freed by the trailing defer before the reply runs through the writer queue).
    var id_buf: [64]u8 = undefined;
    const id_len = @min(req.session_id.len, id_buf.len);
    @memcpy(id_buf[0..id_len], req.session_id[0..id_len]);
    const id_copy = id_buf[0..id_len];

    // Phase 1: validate + snapshot under the lock.
    self.store.mutex.lock();
    const s0 = self.store.table.getByIdStr(req.session_id);
    if (s0 == null) {
        self.store.mutex.unlock();
        // No such session — the client should fall back to a fresh OPEN.
        self.sendJson(.relaunched, protocol.control_channel, protocol.Relaunched{
            .session_id = id_copy,
            .ok = false,
            .found = false,
        }) catch {};
        return;
    }
    const s = s0.?;
    const channel = s.channel;

    if (s.alive) {
        // Already running (double RELAUNCH / a race): rebind to us + reply ok,
        // no respawn. The child reader is already attached to the store sink.
        self.bindLocked(s);
        const pid = s.pid;
        // Stable copy of the tty (wp3): the reply is sent after unlock, where
        // the session's string could be replaced/freed by a racing setTty.
        var tty_buf: [128]u8 = undefined;
        const tty_copy: ?[]const u8 = if (s.tty) |t| blk: {
            const n = @min(t.len, tty_buf.len);
            @memcpy(tty_buf[0..n], t[0..n]);
            break :blk tty_buf[0..n];
        } else null;
        self.store.mutex.unlock();
        self.sendJson(.relaunched, channel, protocol.Relaunched{
            .session_id = id_copy,
            .ok = true,
            .pid = pid,
            .found = true,
            .tty = tty_copy,
        }) catch {};
        return;
    }

    if (!s.relaunchable) {
        // A genuinely-exited tombstone with no relaunch metadata: found but not
        // relaunchable. The client shows the exited overlay (no auto-relaunch).
        self.store.mutex.unlock();
        self.sendJson(.relaunched, channel, protocol.Relaunched{
            .session_id = id_copy,
            .ok = false,
            .found = true,
        }) catch {};
        return;
    }

    // Snapshot the relaunch inputs into owned buffers so the spawn (unlocked)
    // can't race a concurrent free of the session's strings.
    const argv_copy: ?[]u8 = if (s.argv) |a| (self.alloc.dupe(u8, a) catch null) else null;
    defer if (argv_copy) |a| self.alloc.free(a);
    const cwd_copy: ?[]u8 = if (s.cwd) |c| (self.alloc.dupe(u8, c) catch null) else null;
    defer if (cwd_copy) |c| self.alloc.free(c);
    const pinned = s.pinned;
    // Refresh the recorded pane (T552) from the RELAUNCH's env, which is the
    // viewer's live answer to "which pane am I respawning this into". It
    // normally repeats what the OPEN recorded, since a pane id survives
    // restore by design — but a session materialized from a `sessions.json`
    // written by an agent too old to persist the field has none until now,
    // and this is the moment the viewer supplies it.
    if (protocol.Open.paneIdOf(req.env)) |pane| s.setPaneId(pane);
    self.store.mutex.unlock();

    // Phase 2: spawn the child OUTSIDE the lock. Synthesize an OPEN from the
    // recorded metadata (the recorded argv is treated as the command to run;
    // null → a plain login shell, the agent resolves its own default $SHELL)
    // PLUS the respawn-fidelity fields the viewer sent on the RELAUNCH (wp3):
    // env (GHOZTTY_PANE_ID & co.), TERM, and an explicit shell-integration
    // argv rewrite. When the viewer supplies argv (a plain interactive shell
    // with an argv-rewrite) it IS the full invocation, so the recorded
    // command label must not also run (same exclusivity as an original
    // OPEN). Older clients send none of these — recorded metadata alone,
    // the pre-wp3 behavior. `req`'s borrowed slices outlive the synchronous
    // spawn (parsed is freed at function exit).
    //
    // `fresh_shell` (T1793) is the `restore` policy applied in place: the
    // default shell and never the recorded command, even for a pane that was
    // opened with one.
    const open: protocol.Open = .{
        .command = if (req.argv != null or req.fresh_shell) null else argv_copy,
        .cwd = cwd_copy,
        .rows = req.rows,
        .cols = req.cols,
        .px_w = req.px_w,
        .px_h = req.px_h,
        .pinned = pinned,
        .env = req.env,
        .term = req.term orelse "xterm-ghostty",
        .argv = req.argv,
    };
    const spawned = self.spawner.spawn(open) catch {
        // Spawn failed — the session stays a relaunchable tombstone; report
        // found-but-not-ok so the client can retry or show the overlay.
        self.sendJson(.relaunched, channel, protocol.Relaunched{
            .session_id = id_copy,
            .ok = false,
            .found = true,
        }) catch {};
        return;
    };

    // Phase 3: re-lock, re-find (the reaper could have evicted the tombstone
    // during the spawn), install the fresh child, and revive the session.
    self.store.mutex.lock();
    const s2 = self.store.table.getByIdStr(id_copy);
    if (s2 == null or s2.?.channel != channel or s2.?.alive) {
        // Gone, re-keyed, or already revived by a racing RELAUNCH — drop the
        // fresh child OUTSIDE the lock (terminate joins its reader).
        self.store.mutex.unlock();
        spawned.child.terminate();
        self.sendJson(.relaunched, channel, protocol.Relaunched{
            .session_id = id_copy,
            .ok = false,
            .found = s2 != null,
        }) catch {};
        return;
    }
    const rs = s2.?;
    // Usually the inert deadChild placeholder, which needs no teardown. A
    // session whose holder died under this agent (T1771) still carries the
    // lost holder child, whose handles and reader thread are released
    // after the unlock below (`terminate` joins, so never under the lock).
    const replaced = rs.child;
    defer replaced.terminate();
    rs.child = spawned.child;
    rs.pid = spawned.pid;
    rs.alive = true;
    rs.relaunchable = false;
    // Claimed: someone actually resumed this session, so it is not a stale
    // reboot-floor leftover. Reset the unclaimed-restart allowance
    // (`session_meta.Record.unclaimed_restarts`) or a session in daily use
    // could still age out of the file after a couple of restarts.
    rs.unclaimed_restarts = 0;
    rs.exit_code = null;
    // The vanish sweep's strike count described the OLD pid (T1162); a
    // respawned shell starts it over.
    rs.vanish_strikes = 0;
    rs.last_activity_ms = self.clock.now();
    // The sampled foreground command described the OLD child's world; a
    // respawned session starts at a fresh prompt, and the sampler will
    // re-record whatever runs next. Keeping it would let a later restart
    // notice name a command from two lifetimes ago (T429).
    rs.setFgCmd(null);
    // A fresh shell no longer runs the recorded command, so the record must
    // stop naming it: a later reboot's notice (or a `rerun`) would otherwise
    // offer a command this session has not run since (T1793).
    if (req.fresh_shell) {
        if (rs.argv) |a| rs.alloc.free(a);
        rs.argv = null;
    }
    // Fresh pty ⇒ fresh tty path (wp3); stable stack copy for the
    // after-unlock reply (`Result.tty` borrows child-owned storage).
    var tty_buf: [128]u8 = undefined;
    const tty_copy: ?[]const u8 = if (spawned.tty) |t| blk: {
        const n = @min(t.len, tty_buf.len);
        @memcpy(tty_buf[0..n], t[0..n]);
        break :blk tty_buf[0..n];
    } else null;
    rs.setTty(tty_copy);
    // Bind to THIS connection so live output frames flow to our writer.
    self.bindLocked(rs);
    // Same re-attach repaint latch as ATTACH: the client re-asserts geometry
    // with an authoritative RESIZE right after RELAUNCH; fire one SIGWINCH on
    // it so a relaunched full-screen program paints against the final size.
    rs.winch_on_next_resize = true;
    const pid = rs.pid;
    // Capture the replayed-scrollback capture geometry under the lock so the
    // reply (sent after unlock) can tell the viewer what width to replay at.
    const replay_cols = rs.replay_cols;
    const replay_rows = rs.replay_rows;
    const child = rs.child; // value copy of the vtable handle

    // Reboot scrollback (T13, §5.4): a session materialized from disk has its
    // pre-restart ring snapshot + the restart divider PRELOADED into the ring
    // (loadPersisted → preloadRingSnapshot), sitting at offsets
    // `[base, out_offset)`. The fresh child hasn't produced output yet (its
    // reader is attached below, after the unlock), so `out_offset` still marks
    // the end of that preloaded content. Copy it now (under the lock, ring
    // stable) and replay it to the reattaching viewer BEFORE the child's live
    // output — the client sees pre-restart scrollback → divider → fresh output,
    // with no offset hole (its relaunch pane keeps every byte from offset 0).
    //
    // The viewer's `notice` (if any) is appended to the ring FIRST, so it
    // rides the replay in the one slot where it is safe: after the restored
    // scrollback and the divider, before the respawned child's first byte.
    // The viewer's fallback is to inject the same bytes into its own terminal
    // the moment bring-up finishes, which RACES the child — for the `rerun`
    // policy that means it can disable the mouse tracking the re-run TUI has
    // just enabled, i.e. the opposite of what the reset is for. Ordering
    // against the child's output can only be done by the producer.
    //
    // `replayed` deliberately reports whether there was a real SNAPSHOT,
    // sampled BEFORE this append, so a notice on an otherwise-empty ring
    // doesn't make the viewer suppress its own divider.
    //
    // `replay_from` (T1793) is a viewer that is still SHOWING this session up
    // to that offset — an in-place respawn — so only what lies beyond it is
    // replayed, and it draws its own boundary, so no divider is appended.
    const had_snapshot = rs.ring.len > 0 and req.replay_from == null;
    // T1264: place the divider BEFORE the notice and before the replay copy.
    // The reboot path (agent restarted, ring preloaded from disk) already has
    // one and `appendRestartDivider` leaves it alone; a tombstone relaunched
    // under a still-running agent never had one, and the viewer suppresses its
    // own whenever anything was replayed (`replayed` below) — so on that path
    // the boundary between the dead session's output and the respawned child's
    // was simply missing. Only the producer can put it in the right place:
    // the viewer's inject is synchronous and would land ahead of the replay.
    if (req.replay_from == null) session.SessionStore.appendRestartDivider(rs);
    if (req.notice) |notice| {
        if (notice.len > 0) {
            // Same append+advance the reboot divider does in
            // `preloadRingSnapshot`: `out_offset` must move with the ring or
            // the child's first output would claim these offsets too.
            const text = notice[0..@min(notice.len, protocol.Relaunch.max_notice_bytes)];
            rs.ring.append(rs.out_offset.value, text);
            rs.out_offset.value +%= text.len;
            rs.last_snapshot_offset = rs.out_offset.value;
        }
    }
    const tail = rs.ring.tailOffset();
    const replay_lo = if (req.replay_from) |from|
        @min(@max(from, rs.ring.base_offset), tail)
    else
        rs.ring.base_offset;
    const replay_len: usize = @intCast(tail - replay_lo);
    var replay_buf: ?[]u8 = null;
    var replay_n: usize = 0;
    if (replay_len > 0) {
        // Sliced straight into the DATA frame it goes out in (T3017).
        if (self.allocDataPayload(replay_len)) |rb| {
            replay_buf = rb;
            replay_n = rs.ring.slice(replay_lo, tail, dataPayloadBody(rb)) orelse 0;
        } else |_| {}
    }
    // The replay (restored history + divider + notice) is what this pane now
    // SHOWS above the fresh shell, so the session's emulator must hold it too —
    // it is where the next checkpoint's history comes from, and a second
    // reboot must not forget everything from before the first. Fed at the
    // relaunch geometry, before the child's first byte, exactly like a viewer.
    rs.setGeometry(req.rows, req.cols);
    if (replay_buf) |rb| rs.feedEmulator(dataPayloadBody(rb)[0..replay_n]);
    if (replay_buf) |rb| self.alloc.free(rb);
    // Replay the preloaded scrollback + divider through the bounded
    // catch-up path (T3028, PA-I14): it counts against the DATA queue's
    // room, goes out in order before any live child output (live output
    // waits while `sent_offset` is behind), and whatever does not fit now
    // follows as the writer drains instead of growing the queue past its
    // bound. Done under the store lock, before the child's reader exists.
    rs.sent_offset = replay_lo;
    self.catchUpLocked(rs);
    self.store.mutex.unlock();

    // Arm the durability gate before the reader exists, exactly as the OPEN
    // path does (T911) — a relaunched session gets a brand-new holder, and
    // its first seconds of output are as worth keeping as any other's.
    if (self.store.rings_dir != null and self.store.durable_ack) child.releaseTo(0);

    // Start the real child's reader routing output to the STORE sink on our
    // channel (done after unlock — the sink takes the store lock).
    child.attach(self.store, session.SessionStore.onChildOutputTrampoline, channel);

    self.sendJson(.relaunched, channel, protocol.Relaunched{
        .session_id = id_copy,
        .ok = true,
        .pid = pid,
        .found = true,
        // Tell the client we already replayed scrollback + the divider so it
        // suppresses its own snapshot-less divider (no double marker). This
        // means a real SNAPSHOT, sampled BEFORE any `notice` was appended —
        // a notice on an otherwise-empty ring must not read as scrollback.
        .replayed = had_snapshot and replay_len > 0,
        // Width the replayed bytes were drawn at (0 when unknown) so the client
        // can replay at that width then reflow — see Relaunched.replay_cols.
        .replay_cols = if (had_snapshot and replay_len > 0) replay_cols else 0,
        .replay_rows = if (had_snapshot and replay_len > 0) replay_rows else 0,
        // Where the respawned child's own output starts (T1264). The whole
        // `[replay_lo, tail)` span is delivered by the catch-up above, now
        // or as the writer drains (T3028), so it is the span's length that
        // counts here, not what the emulator copy managed to slice. Unlike
        // `replayed` this counts EVERYTHING queued ahead of it — divider and
        // notice included — because it is a stream position, not a claim
        // about scrollback.
        .replay_bytes = replay_lo + replay_len,
        .tty = tty_copy,
    }) catch {};

    // The alive set changed (a tombstone became alive) — refresh the on-disk
    // metadata so a subsequent restart re-materializes it.
    self.store.persistMeta();
    // A tombstone became alive again.
    self.markRosterDirty();
}

pub fn handlePing(self: *Server, payload: []const u8) void {
    // Echo the PING payload back verbatim as PONG (carries the client's
    // timestamp for RTT, §6.4). Payload is opaque to the agent.
    self.enqueue(.control, .pong, protocol.control_channel, payload) catch {};
}

pub fn handleFlow(self: *Server, payload: []const u8) void {
    const flow = protocol.Flow.decode(payload) catch return;
    self.store.mutex.lock();
    defer self.store.mutex.unlock();
    const s = self.store.table.getByChannel(flow.channel) orelse return;
    // OWNERSHIP GUARD (same rule as handleDetach): only the bridge-owning
    // connection may pause/resume the session's streaming — a stale FLOW
    // from a superseded connection must not wedge (or spuriously resume)
    // the new owner's stream.
    if (s.bridge_ctx != @as(?*anyopaque, self)) return;
    switch (flow.op) {
        .pause => s.streaming = false,
        .@"resume" => {
            s.streaming = true;
            self.catchUpLocked(s);
        },
        .credit => {}, // v2; ignored in v1
    }
}

/// Send the bound viewer everything the session produced while its stream
/// was paused — `(sent_offset, out_offset]`, straight from the ring — so a
/// resume picks up exactly where delivery stopped. Caller holds the store
/// lock, which is what orders this DATA before any live output (the live
/// path frames under the same lock).
///
/// Without it a pause LOST that output for good: the bytes were ringed but
/// never framed, and the next DATA the viewer saw started later in the
/// stream. Claude Code draws with relative cursor motion, so a viewer that
/// missed even one frame put every later redraw on the wrong rows — garbled
/// and duplicated text — or, when the burst was the last thing printed (a
/// restored shell's first prompt), showed nothing at all.
///
/// If the ring already evicted part of the gap (more than its capacity was
/// printed during the pause), say so with the same marker an attach gap-fill
/// uses, then send what is left.
///
/// The gap goes out in `catch_up_chunk` pieces and only while the queue
/// has room (`data_queue_high_water`). If it runs out of room the session
/// stays behind and the connection is marked backlogged; the writer
/// calls back in (`catchUpBacklog`) when it has written some of the
/// queue. `sent_offset` advances with each piece, so the next call
/// carries on where this one stopped.
///
/// ONE piece per call (T3148, PA-I21). The caller holds the store lock,
/// which every session's output append waits on, and a pass that refilled
/// the whole 4 MiB room held it for 64 allocations and block copies. Now a
/// call frames at most `catch_up_chunk` bytes and, when more is owed,
/// marks the connection backlogged: the writer comes back through
/// `catchUpBacklog` (which re-takes the lock per piece) after writing what
/// is queued. Order is unchanged - live output is framed only when
/// `sent_offset` has reached it (`SessionStore.onChildOutput`), so the
/// gaps between lock holds can only nudge the backlog, never jump it.
/// Every caller binds the session first (`bindLocked`: bound, streaming,
/// in `bound_channels`), which is exactly what `catchUpBacklog` serves.
pub fn catchUpLocked(self: *Server, s: *session.Session) void {
    const end = s.out_offset.value;
    if (s.sent_offset >= end) return;
    const base = s.ring.base_offset;
    if (s.sent_offset < base) {
        var marker_buf: [96]u8 = undefined;
        const marker = std.fmt.bufPrint(
            &marker_buf,
            "\r\n[ghoztty: {d} bytes of output lost while paused]\r\n",
            .{base - s.sent_offset},
        ) catch "";
        if (marker.len > 0) self.sendData(s.channel, s.sent_offset, marker) catch {};
        // Said once: the rest of the gap is in the ring.
        s.sent_offset = base;
    }

    if (s.sent_offset >= end) return;
    const from = s.sent_offset;
    const want: usize = @intCast(@min(end - from, catch_up_chunk));
    if (!self.dataQueueHasRoom(want)) {
        self.noteBacklog();
        return;
    }
    // The piece is sliced straight into the frame it goes out in (T3017).
    // A failed allocation is retried on the next resume or output.
    const buf = self.allocDataPayload(want) catch return;
    const n = s.ring.slice(from, from + want, dataPayloadBody(buf)) orelse 0;
    if (n == 0) {
        self.alloc.free(buf);
        return;
    }
    self.enqueueDataPayload(.data, s.channel, from, buf, n) catch return;
    s.sent_offset = from + n;
    // More owed: the writer carries on after this lock hold (T3148).
    if (s.sent_offset < end) self.noteBacklog();
}

/// Catch up every session bound to this connection that is behind and
/// streaming. Called by the writer thread after it has written a batch,
/// when some session was refused room (`bridgeData`) or a catch-up ran
/// out of it. Takes the store lock, then (in `sendData`) the write lock
/// — the same order as the live path. One piece per session per call
/// (`catchUpLocked`, T3148): a session still behind re-marks the backlog,
/// so the writer writes that piece and comes straight back, and the store
/// lock is free between pieces for every other session's output.
pub fn catchUpBacklog(self: *Server) void {
    self.store.mutex.lock();
    defer self.store.mutex.unlock();
    for (self.bound_channels.items) |ch| {
        const s = self.store.table.getByChannel(ch) orelse continue;
        if (s.bridge_ctx != @as(?*anyopaque, self)) continue;
        if (!s.bound or !s.streaming) continue;
        self.catchUpLocked(s);
    }
}
