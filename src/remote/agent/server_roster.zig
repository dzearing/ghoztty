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
const waitUntil = @import("test_util.zig").waitUntil;

const Server = server.Server;

/// `LIST_SESSIONS`: snapshot the entire session roster and reply with `SESSIONS`
/// on the request channel. We build the reply array AND encode it while holding
/// the store lock so the borrowed session strings (id/title/cwd/argv) stay valid
/// through JSON encoding; `sendJson` only enqueues (the store→write_mutex lock
/// order is the SAME one `bridgeData` already takes under the store lock, so
/// there is no new deadlock risk). A pure in-memory snapshot — no OS I/O — so
/// holding the lock across it is cheap (unlike `handleGetCwd`, which must query
/// the OS and therefore unlocks first).
pub fn handleListSessions(self: *Server, channel: u128) void {
    self.sendRoster(channel);
}

/// `SESSIONS_SUB`: start pushing the roster to this connection, and send one
/// immediately so the subscriber starts from truth instead of waiting for the
/// next change.
pub fn handleSessionsSub(self: *Server) void {
    self.sessions_push = true;
    {
        // Under the mutex, and never after shutdown — same lifetime
        // discipline as the metrics pump (see `pumps_closed`).
        self.roster_mutex.lock();
        defer self.roster_mutex.unlock();
        if (self.roster_thread == null and !self.pumps_closed.load(.acquire)) {
            self.roster_stop = false;
            self.roster_thread = std.Thread.spawn(thread_stack.config, rosterPumpLoop, .{self}) catch null;
        }
    }
    // Hear about EVERY roster change, not only the ones this connection
    // makes (T1749). Outside `roster_mutex`: the store takes its listener
    // lock before ours, so taking it under ours would invert. Re-checked
    // against shutdown after linking so a subscribe racing `shutdown` can
    // never leave a dangling node in the store's list.
    if (!self.pumps_closed.load(.acquire)) {
        self.store.addRosterListener(&self.roster_listener);
        if (self.pumps_closed.load(.acquire)) self.store.removeRosterListener(&self.roster_listener);
    }
    // Send one immediately so the subscriber starts from truth rather than
    // waiting for the next change.
    self.sendRoster(protocol.control_channel);
}

/// Note that the roster CHANGED, so the pump sends a fresh one.
///
/// Deliberately does not send inline. Several call sites run with
/// `store.mutex` HELD — `bridgeExit` most importantly, which the pty reader
/// invokes from inside the store's locked region (`session.zig`
/// `onChildOutput`). Sending there would re-enter `store.mutex` via
/// `sendRoster` and deadlock that thread on a non-recursive mutex, wedging
/// the agent. So this only touches the roster mutex — never the store's —
/// and is safe to call from anywhere, holding anything.
///
/// Coalescing falls out for free: a burst of changes sets one flag and the
/// pump sends one roster.
///
/// Broadcasts through the STORE (T1749): the roster is shared, so every
/// subscribed connection must hear a change this one made. Takes only the
/// store's listener lock and each listener's `roster_mutex` — never
/// `store.mutex` — so the safety argument above still holds.
pub fn markRosterDirty(self: *Server) void {
    self.store.notifyRosterChanged();
}

/// `RosterListener.notify` for this connection: flag the pump. Runs under
/// the store's listener lock (and possibly `store.mutex`), so it only sets
/// a flag and signals.
pub fn rosterListenerNotify(l: *session.SessionStore.RosterListener) void {
    const self: *Server = @alignCast(@fieldParentPtr("roster_listener", l));
    if (!self.sessions_push) return;
    self.roster_mutex.lock();
    self.roster_dirty = true;
    self.roster_cond.signal();
    self.roster_mutex.unlock();
}

/// Roster pump: wait to be told the roster changed, then send it.
///
/// LOCK ORDER: takes `roster_mutex` ONLY to read/clear the flag, and
/// RELEASES it before `sendRoster` takes `store.mutex`. Never holds both, so
/// it cannot invert against `markRosterDirty` (called under `store.mutex`).
pub fn rosterPumpLoop(self: *Server) void {
    while (true) {
        self.roster_mutex.lock();
        while (!self.roster_dirty and !self.roster_stop and !self.closed) {
            self.roster_cond.wait(&self.roster_mutex);
        }
        const stop = self.roster_stop or self.closed;
        self.roster_dirty = false;
        self.roster_mutex.unlock();
        if (stop) return;
        self.sendRoster(protocol.control_channel);
    }
}

/// Stop + join the roster pump. Idempotent; safe with no pump running. MUST
/// NOT outlive the Server (joined in `shutdown`).
pub fn stopRosterPump(self: *Server) void {
    // Leave the store's list FIRST, so no other connection's change can
    // notify a Server that is going away (T1749). After this returns no
    // notify is running on us.
    self.store.removeRosterListener(&self.roster_listener);
    self.roster_mutex.lock();
    self.roster_stop = true;
    self.roster_cond.signal();
    const t = self.roster_thread;
    self.roster_thread = null;
    self.roster_mutex.unlock();
    if (t) |th| th.join();
}

/// Serialize the whole roster and send it on `channel` as a `sessions` frame
/// — the same payload `LIST_SESSIONS` replies with, so a pushed roster and a
/// polled one are byte-identical and the client needs one decode path.
pub fn sendRoster(self: *Server, channel: u128) void {
    self.store.mutex.lock();
    defer self.store.mutex.unlock();

    var infos: std.ArrayListUnmanaged(protocol.SessionInfo) = .empty;
    defer infos.deinit(self.alloc);

    var it = self.store.table.by_id.valueIterator();
    while (it.next()) |sp| {
        const s = sp.*;
        // On OOM, stop and send what we have rather than dropping the reply.
        infos.append(self.alloc, .{
            .id = s.id_str[0..],
            .alive = s.alive,
            .exit_code = s.exit_code,
            .attached = s.bound,
            .activity = @tagName(s.state),
            .pid = s.pid,
            .title = if (s.title) |t| t else null,
            .cwd = if (s.cwd) |c| c else null,
            .argv = if (s.argv) |a| a else null,
            .created_at = s.created_ms,
            .last_activity = s.last_activity_ms,
            .pinned = s.pinned,
            .relaunchable = s.relaunchable,
            // Only meaningful for a live orphan; an attached or dead row
            // reports null so no reader ever times an attached session.
            .unattached_since = if (s.alive and !s.bound) s.unattached_since_ms else null,
            // T907: whether this session's shell can outlive the agent. A
            // recorded holder pipe IS the fact — it is what a starting agent
            // dials to re-adopt the session — so there is no second notion
            // of "holder-backed" that could disagree with adoption.
            .holder_backed = s.holder_pipe != null,
            // T545: what the shell is running right now. Already sampled for
            // the restart notice (T429); the roster is where a user scanning
            // their sessions can see "this one is running claude" — the only
            // answer there is for a plain shell pane, whose `argv` is null.
            .fg_cmd = if (s.fg_cmd) |f| f else null,
            // T552: the pane this session is bound to — the reverse of the
            // join `+list --json` answers, and the only direction that works
            // with the app closed, which is the state `+sessions` exists for.
            .pane_id = if (s.pane_id) |p| p else null,
        }) catch break;
    }

    self.sendJson(.sessions, channel, protocol.Sessions{
        .sessions = infos.items,
    }) catch {};
}

/// `SET_LAYOUT` (§5.4 cross-machine "Resume all", T18): store (or, with
/// `delete`, remove) an OPAQUE per-window layout blob keyed by the owning
/// viewer's manifest-entry id. The agent never parses the blob; it persists
/// it verbatim so a viewer on another machine can pull it and rebuild the
/// window topology. Reply `SET_LAYOUT_RESULT{ok}` on the request channel.
pub fn handleSetLayout(self: *Server, channel: u128, payload: []const u8) void {
    var parsed = protocol.parseJson(protocol.SetLayout, self.alloc, payload) catch {
        self.sendJson(.set_layout_result, channel, protocol.SetLayoutResult{ .ok = false }) catch {};
        return;
    };
    defer parsed.deinit();
    const req = parsed.value;

    var ok = true;
    if (req.delete) {
        self.store.removeLayout(req.key);
    } else if (req.blob) |blob| {
        self.store.setLayout(req.key, blob, req.session_ids) catch {
            ok = false;
        };
    } else {
        // No blob and not a delete: nothing to store.
        ok = false;
    }

    // Persist the updated set (best-effort; no-op when disabled). Runs after
    // the in-memory mutation so a subsequent agent restart re-materializes it.
    if (ok) self.store.persistLayouts();

    self.sendJson(.set_layout_result, channel, protocol.SetLayoutResult{ .ok = ok }) catch {};
}

/// `GET_LAYOUTS` (§5.4, T18): reply with every stored layout blob on the
/// request channel. Snapshots owned copies under the store lock, then encodes
/// + enqueues OUTSIDE it (the blobs can be large; unlike `handleListSessions`
/// we don't hold the lock across encode).
pub fn handleGetLayouts(self: *Server, channel: u128) void {
    const recs = self.store.snapshotLayouts(self.alloc) catch {
        // On OOM, still answer (empty) so the client gets a reply, not a timeout.
        self.sendJson(.layouts, channel, protocol.Layouts{}) catch {};
        return;
    };
    defer session.freeLayoutRecords(self.alloc, recs);

    var blobs: std.ArrayListUnmanaged(protocol.LayoutBlob) = .empty;
    defer blobs.deinit(self.alloc);
    for (recs) |r| {
        blobs.append(self.alloc, .{ .key = r.key, .blob = r.blob }) catch break;
    }

    self.sendJson(.layouts, channel, protocol.Layouts{
        .layouts = blobs.items,
    }) catch {};
}
