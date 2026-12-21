const connection = @import("connection.zig");

const std = @import("std");
const protocol = @import("protocol.zig");
const ring = @import("inbound_ring.zig");

const Connection = connection.Connection;
const OwnedProcSnapshot = connection.OwnedProcSnapshot;
const OwnedSessions = connection.OwnedSessions;
const Pane = connection.Pane;
const ProcKillOutcome = connection.ProcKillOutcome;
const ProcSpawnOutcome = connection.ProcSpawnOutcome;
const RpcCanceller = connection.RpcCanceller;
const decodeSessions = connection.decodeSessions;

/// Open a brand-new remote session (§3.3 open-new). Mints a fresh
/// cryptographically-random channel id (§7.1 — NEVER reused), registers an
/// inbound ring for it, sends `OPEN` (JSON) on that channel, awaits
/// `OPENED{session_id, pid}`, and returns the owned `*Pane`. On any failure
/// nothing is left registered and the pane is not created (caller owns nothing).
///
/// `open` is the §4.2 payload (cwd/command/shell/term/env/rows/cols/...). The
/// caller need not set a channel — this method owns channel-id minting.
pub fn openChannel(self: *Connection, open: protocol.Open) !*Pane {
    return self.openChannelCancellable(open, null);
}

/// `openChannel` with an optional cancellation token (see `RpcCanceller`):
/// `cancelRpcsFor(canceller)` from another thread aborts the parked OPEN with
/// `error.Cancelled`. Used by the remote termio backend so surface teardown
/// can wake a pane's IO thread out of a doomed OPEN before joining it.
pub fn openChannelCancellable(
    self: *Connection,
    open: protocol.Open,
    canceller: ?*const RpcCanceller,
) !*Pane {
    return self.openChannelRefusable(open, canceller, null);
}

/// `openChannelCancellable` that also reports WHY the agent refused.
///
/// When the agent answers `OPEN_FAILED` (0x06) this returns
/// `error.OpenRefused` and, if `refusal` is non-null, fills it with the
/// reason token and detail. A Zig error carries no payload, so the reason
/// travels beside the error in a caller-owned struct rather than in a heap
/// allocation every error path would have to remember to free.
///
/// Every other failure is unchanged, `error.Timeout` included: an agent too
/// old to advertise `capability.open_failed` never sends the frame, so a
/// refusal there still surfaces as the 10 s timeout it always did, with
/// `refusal` untouched. Callers must therefore treat a filled `refusal` as
/// "known reason" and its absence as "no more than we knew before".
pub fn openChannelRefusable(
    self: *Connection,
    open: protocol.Open,
    canceller: ?*const RpcCanceller,
    refusal: ?*protocol.RefusalCopy,
) !*Pane {
    // Mint a fresh channel id for the OUTBOUND OPEN frame (§7.1). The agent is
    // **channel-authoritative**: it mints its OWN session channel and replies
    // OPENED on it (see `deliverRpcReply`/`rpcCall`). So we send OPEN on our
    // minted channel but adopt the channel the OPENED reply arrives on as the
    // pane's real data channel. (When the peer echoes on our channel — the
    // loopback mock agents — the adopted channel equals `req_channel`, so this is
    // a no-op there. The real agent gives us its own channel.)
    const req_channel = std.crypto.random.int(u128);

    // Send OPEN and await OPENED; learn the agent's data channel from the reply.
    // We register the inbound ring AFTER OPENED on the agent-chosen channel — the
    // agent streams DATA only after it has sent OPENED, so nothing is lost (this
    // matches the proven frame-level path in `test_client.zig`).
    // Name this request, so its reply can be told from a late answer to an
    // earlier OPEN that timed out (T3254). Null against an agent that does
    // not echo, which leaves the frame byte-identical to before.
    var tagged = open;
    tagged.req_id = self.mintReqId();
    const open_json = try protocol.encodeJson(self.alloc, tagged);
    defer self.alloc.free(open_json);
    const rpc = try self.rpcCallCorrelated(req_channel, .open, .opened, open_json, self.rpc_open_timeout_ns, canceller, .{
        .req_id = tagged.req_id,
    });
    defer self.alloc.free(rpc.payload);

    // The agent refused, and said so (T469). Nothing was created — no
    // session, no channel, nothing registered — so there is nothing to undo
    // here; we only carry the reason out to whoever can show it.
    //
    // A payload we cannot parse is still a refusal: a newer agent could add
    // fields, and degrading a "refused, reason unknown" into a 10 s timeout
    // would be strictly worse than saying so generically.
    if (rpc.type == .open_failed) {
        if (refusal) |out| {
            if (protocol.parseJson(protocol.OpenFailed, self.alloc, rpc.payload)) |p| {
                defer p.deinit();
                out.set(p.value.reason, p.value.detail);
            } else |_| {
                out.set("unparseable", null);
            }
        }
        return error.OpenRefused;
    }

    const id = rpc.channel; // agent-authoritative data channel

    var parsed = protocol.parseJson(protocol.Opened, self.alloc, rpc.payload) catch
        return error.MalformedReply;
    defer parsed.deinit();

    // Register the inbound ring on the agent's channel so output DATA lands.
    const ch = try self.alloc.create(ring.Channel);
    errdefer self.alloc.destroy(ch);
    ch.* = try ring.Channel.init(self.alloc, id, .{});
    errdefer ch.deinit(self.alloc);
    try self.registerChannel(ch);
    errdefer self.deregisterChannel(id);

    const session_id = try self.alloc.dupe(u8, parsed.value.session_id);
    errdefer self.alloc.free(session_id);
    const tty: ?[]u8 = if (parsed.value.tty) |t| try self.alloc.dupe(u8, t) else null;
    errdefer if (tty) |t| self.alloc.free(t);

    const pane = try self.alloc.create(Pane);
    errdefer self.alloc.destroy(pane);
    pane.* = .{
        .id = id,
        .session_id = session_id,
        .pid = parsed.value.pid,
        .tty = tty,
        .ring = ch,
    };
    try self.trackPane(pane);
    return pane;
}

/// On-demand query for a remote session's child working directory (§WP4).
/// Sends `GET_CWD{session_id}` and awaits `CWD{session_id, path?, ok}`, then
/// returns a NEW caller-owned copy of the path (caller frees with `self.alloc`),
/// or null if the agent reported failure (`ok == false`) or returned an empty
/// path.
///
/// This is a same-channel RPC: we mint a fresh request channel, send GET_CWD on
/// it, and the agent echoes CWD on that channel — correlated by the `pending`
/// map (NOT the by-type slot, which is reserved for OPEN/ATTACH). It uses the
/// same bounded `rpc_open_timeout_ns` + parked-slot mechanism as `openChannel`,
/// so a missing/late reply returns `error.Timeout` rather than hanging.
pub fn queryCwd(self: *Connection, session_id: []const u8) ![]u8 {
    return self.queryCwdTimeout(session_id, self.rpc_open_timeout_ns);
}

/// `queryCwd` with an explicit RPC timeout (ns). Used by the GUI so a cwd
/// query for a new split/tab/window can be bounded tightly (it runs off the
/// main thread but a tight bound keeps a fresh frame from waiting on a slow
/// or wedged agent). `error.Timeout` on no reply within `timeout_ns`.
pub fn queryCwdTimeout(self: *Connection, session_id: []const u8, timeout_ns: u64) ![]u8 {
    const req_channel = std.crypto.random.int(u128);
    const get: protocol.GetCwd = .{ .session_id = session_id };
    const json = try protocol.encodeJson(self.alloc, get);
    defer self.alloc.free(json);

    const rpc = try self.rpcCall(req_channel, .get_cwd, .cwd, json, timeout_ns, null);
    defer self.alloc.free(rpc.payload);

    var parsed = protocol.parseJson(protocol.Cwd, self.alloc, rpc.payload) catch
        return error.MalformedReply;
    defer parsed.deinit();

    if (!parsed.value.ok) return error.CwdUnavailable;
    const path = parsed.value.path orelse return error.CwdUnavailable;
    if (path.len == 0) return error.CwdUnavailable;
    return self.alloc.dupe(u8, path);
}

/// Tri-state result of a session liveness probe (T06b). The distinction
/// matters for session-restore drop policy: only `.dead` (the agent
/// POSITIVELY reported the id absent from its table) may forget a persisted
/// layout entry; `.unknown` (RPC failure/timeout, malformed reply, or an
/// older agent that can't disambiguate) must keep it.
pub const SessionProbe = enum { alive, dead, unknown };

/// Probe whether the agent still knows `session_id` (T06b). Rides the same
/// GET_CWD/CWD same-channel RPC as `queryCwdTimeout` but interprets the
/// reply's existence signal instead of its path:
///   - `ok == true`  ⇒ `.alive` (session exists; cwd even resolved)
///   - `found == true`  ⇒ `.alive` (exists/attachable; cwd read failed —
///     e.g. the child exited but the session ring is retained)
///   - `found == false` ⇒ `.dead` (positively absent from the table)
///   - anything else (timeout, transport error, malformed reply, older
///     agent without `found`) ⇒ `.unknown`
/// Never returns an error: probe failures are themselves a result.
pub fn probeSessionTimeout(
    self: *Connection,
    session_id: []const u8,
    timeout_ns: u64,
) SessionProbe {
    const req_channel = std.crypto.random.int(u128);
    const get: protocol.GetCwd = .{ .session_id = session_id };
    const json = protocol.encodeJson(self.alloc, get) catch return .unknown;
    defer self.alloc.free(json);

    const rpc = self.rpcCall(req_channel, .get_cwd, .cwd, json, timeout_ns, null) catch
        return .unknown;
    defer self.alloc.free(rpc.payload);

    var parsed = protocol.parseJson(protocol.Cwd, self.alloc, rpc.payload) catch
        return .unknown;
    defer parsed.deinit();

    if (parsed.value.ok) return .alive;
    const found = parsed.value.found orelse return .unknown;
    return if (found) .alive else .dead;
}

/// Request the remote host's process table (§9.3 process view). Sends
/// `PROC_LIST{sort, limit}` and awaits `PROC_SNAPSHOT{ok, host, procs,
/// truncated}`, returning a caller-owned DEEP COPY (`OwnedProcSnapshot`): every
/// `Proc` + its strings are duped into `self.alloc` so the result outlives the
/// transient parsed-JSON arena (freed before this returns). Free with
/// `OwnedProcSnapshot.deinit`.
///
/// Same-channel RPC (mirrors `queryCwdTimeout`): a fresh request channel, the
/// agent echoes `PROC_SNAPSHOT` on it, correlated via the `pending` map. Bounded
/// by `timeout_ns` — a missing/late reply returns `error.Timeout` rather than
/// hanging. `error.ProcUnavailable` if the agent reported `ok == false`. `limit`
/// of 0 asks for the agent's default cap.
pub fn requestProcSnapshot(
    self: *Connection,
    sort: ?[]const u8,
    limit: u32,
    timeout_ns: u64,
) !OwnedProcSnapshot {
    const req_channel = std.crypto.random.int(u128);
    const req: protocol.ProcList = .{
        .sort = sort,
        .limit = if (limit == 0) null else limit,
    };
    const json = try protocol.encodeJson(self.alloc, req);
    defer self.alloc.free(json);

    const rpc = try self.rpcCall(req_channel, .proc_list, .proc_snapshot, json, timeout_ns, null);
    defer self.alloc.free(rpc.payload);

    var parsed = protocol.parseJson(protocol.ProcSnapshot, self.alloc, rpc.payload) catch
        return error.MalformedReply;
    defer parsed.deinit();

    if (!parsed.value.ok) return error.ProcUnavailable;

    // Deep-copy the procs out of the parsed arena into caller-owned memory.
    const src = parsed.value.procs;
    var procs = try self.alloc.alloc(protocol.Proc, src.len);
    // On a mid-copy failure, free what we've duped so far (no leak).
    var filled: usize = 0;
    errdefer {
        for (procs[0..filled]) |p| {
            self.alloc.free(@constCast(p.name));
            if (p.user) |u| self.alloc.free(@constCast(u));
            if (p.cmd) |c| self.alloc.free(@constCast(c));
            if (p.tty) |t| self.alloc.free(@constCast(t));
        }
        self.alloc.free(procs);
    }
    for (src, 0..) |p, i| {
        const name = try self.alloc.dupe(u8, p.name);
        errdefer self.alloc.free(name);
        const user: ?[]const u8 = if (p.user) |u| try self.alloc.dupe(u8, u) else null;
        errdefer if (user) |u| self.alloc.free(u);
        const cmd: ?[]const u8 = if (p.cmd) |c| try self.alloc.dupe(u8, c) else null;
        errdefer if (cmd) |c| self.alloc.free(c);
        const tty: ?[]const u8 = if (p.tty) |t| try self.alloc.dupe(u8, t) else null;
        procs[i] = .{
            .pid = p.pid,
            .ppid = p.ppid,
            .name = name,
            .cpu_pct = p.cpu_pct,
            .mem_bytes = p.mem_bytes,
            .user = user,
            .cmd = cmd,
            .tty = tty,
        };
        filled = i + 1;
    }

    return .{
        .host = parsed.value.host,
        .procs = procs,
        .truncated = parsed.value.truncated,
        .agent_pid = parsed.value.agent_pid,
        .alloc = self.alloc,
    };
}

/// Enumerate the agent's sessions (T10). Sends `LIST_SESSIONS{}` and awaits
/// `SESSIONS{sessions:[...]}`, returning a caller-owned DEEP COPY
/// (`OwnedSessions`): every row + its strings are duped into `self.alloc` so the
/// result outlives the transient parsed-JSON arena (freed before this returns).
/// Free with `OwnedSessions.deinit`.
///
/// Same-channel RPC (mirrors `requestProcSnapshot`): a fresh request channel, the
/// agent echoes `SESSIONS` on it, correlated via the `pending` map. Bounded by
/// `timeout_ns` — a missing/late reply returns `error.Timeout` rather than
/// hanging.
pub fn requestSessions(self: *Connection, timeout_ns: u64) !OwnedSessions {
    const req_channel = std.crypto.random.int(u128);
    const json = try protocol.encodeJson(self.alloc, protocol.ListSessions{});
    defer self.alloc.free(json);

    const rpc = try self.rpcCall(req_channel, .list_sessions, .sessions, json, timeout_ns, null);
    defer self.alloc.free(rpc.payload);

    return decodeSessions(self.alloc, rpc.payload);
}

/// Push (or, with `delete`, remove) an OPAQUE per-window layout blob to the
/// agent (§5.4 cross-machine "Resume all", T18). Sends `SET_LAYOUT{key, blob,
/// session_ids, delete}` and awaits `SET_LAYOUT_RESULT{ok}`. Same-channel RPC
/// (mirrors `queryCwdTimeout`), bounded by `timeout_ns`. Returns
/// `error.SetLayoutFailed` when the agent reports `ok == false`.
pub fn setLayout(
    self: *Connection,
    key: []const u8,
    blob: ?[]const u8,
    session_ids: []const []const u8,
    delete: bool,
    timeout_ns: u64,
) !void {
    const req_channel = std.crypto.random.int(u128);
    const set: protocol.SetLayout = .{
        .key = key,
        .blob = blob,
        .session_ids = session_ids,
        .delete = delete,
    };
    const json = try protocol.encodeJson(self.alloc, set);
    defer self.alloc.free(json);

    const rpc = try self.rpcCall(req_channel, .set_layout, .set_layout_result, json, timeout_ns, null);
    defer self.alloc.free(rpc.payload);

    var parsed = protocol.parseJson(protocol.SetLayoutResult, self.alloc, rpc.payload) catch
        return error.MalformedReply;
    defer parsed.deinit();
    if (!parsed.value.ok) return error.SetLayoutFailed;
}

/// Fire-and-forget `SET_LAYOUT`: the same frame as `setLayout`, but it does
/// NOT register an RPC slot and does not wait for the ack (the agent's
/// `SET_LAYOUT_RESULT` lands on a channel nobody claimed and is dropped —
/// see the `.set_layout_result` arm of the control reader). Mirrors
/// `closeSessionNoWait`, and for the same reason.
///
/// The caller is a UI thread mirroring its window topology as housekeeping
/// (win32's `App.syncSessionLayout`, T334): it pushes one frame per window
/// on every layout mutation, does nothing with the answer, and must not
/// stall a repaint on an agent hiccup — a bounded RPC there would cost the
/// whole timeout, per window, in front of a user who is dragging a split.
/// `enqueue` only appends to the writer thread's queue, so this never
/// touches the socket on the calling thread.
///
/// Ungated by design: unlike `close_session`, the `SET_LAYOUT`/`GET_LAYOUTS`
/// opcodes shipped in the same commit as the agent handler that answers them
/// (43bfb8e4a, 2026-07-16), which predates every `ghoztty-agent` binary that
/// has ever run on Windows — so there is no skew window in which a peer
/// could see this opcode as unknown.
pub fn setLayoutNoWait(
    self: *Connection,
    key: []const u8,
    blob: ?[]const u8,
    session_ids: []const []const u8,
    delete: bool,
) !void {
    const set: protocol.SetLayout = .{
        .key = key,
        .blob = blob,
        .session_ids = session_ids,
        .delete = delete,
    };
    const json = try protocol.encodeJson(self.alloc, set);
    defer self.alloc.free(json);
    try self.writeControl(.set_layout, std.crypto.random.int(u128), json);
}

/// Fetch every stored layout blob (§5.4 "Resume all", T18). Sends
/// `GET_LAYOUTS{}` and awaits `LAYOUTS{layouts:[...]}`, returning the RAW reply
/// payload JSON duped into `self.alloc` (the caller — the Swift resumer —
/// decodes the `{layouts:[{key,blob}]}` shape and the opaque blobs itself, so
/// there is no need to deep-copy into an `Owned*` struct here). Caller frees.
/// Same-channel RPC, bounded by `timeout_ns`.
pub fn requestLayouts(self: *Connection, timeout_ns: u64) ![]u8 {
    const req_channel = std.crypto.random.int(u128);
    const json = try protocol.encodeJson(self.alloc, protocol.GetLayouts{});
    defer self.alloc.free(json);

    const rpc = try self.rpcCall(req_channel, .get_layouts, .layouts, json, timeout_ns, null);
    // Validate it parses (a malformed reply is an error, not a passthrough),
    // but hand back the raw bytes for the caller to decode.
    var parsed = protocol.parseJson(protocol.Layouts, self.alloc, rpc.payload) catch {
        self.alloc.free(rpc.payload);
        return error.MalformedReply;
    };
    parsed.deinit();
    return rpc.payload;
}

/// Kill a remote process by pid (§9.3 process control, inc 4). Sends
/// `PROC_KILL{pid, signal}` and awaits `PROC_KILL_RESULT{pid, ok, error?}`,
/// returning a caller-owned `ProcKillOutcome` (any error string is duped into
/// `self.alloc`). `signal` of null ⇒ the agent's default terminate; "TERM" /
/// "KILL" select the POSIX signal (on Windows both map to TerminateProcess).
/// Same-channel RPC (mirrors `requestProcSnapshot`), bounded by `timeout_ns`
/// (`error.Timeout` on no reply). Free the result with `.deinit`.
pub fn killProc(
    self: *Connection,
    pid: i64,
    signal: ?[]const u8,
    timeout_ns: u64,
) !ProcKillOutcome {
    const req_channel = std.crypto.random.int(u128);
    const req: protocol.ProcKill = .{ .pid = pid, .signal = signal };
    const json = try protocol.encodeJson(self.alloc, req);
    defer self.alloc.free(json);

    const rpc = try self.rpcCall(req_channel, .proc_kill, .proc_kill_result, json, timeout_ns, null);
    defer self.alloc.free(rpc.payload);

    var parsed = protocol.parseJson(protocol.ProcKillResult, self.alloc, rpc.payload) catch
        return error.MalformedReply;
    defer parsed.deinit();

    const err_copy: ?[]const u8 = if (parsed.value.@"error") |m|
        try self.alloc.dupe(u8, m)
    else
        null;
    return .{
        .pid = parsed.value.pid,
        .ok = parsed.value.ok,
        .error_msg = err_copy,
        .alloc = self.alloc,
    };
}

/// Spawn a detached process on the remote host (§9.3 process control, inc 5).
/// Sends `PROC_SPAWN{cmd, cwd}` and awaits `PROC_SPAWN_RESULT{ok, pid?,
/// error?}`, returning a caller-owned `ProcSpawnOutcome` (any error string is
/// duped into `self.alloc`). The agent runs `cmd` through its platform shell,
/// detached, with no pty. Same-channel RPC, bounded by `timeout_ns`. Free with
/// `.deinit`.
pub fn spawnProc(
    self: *Connection,
    cmd: []const u8,
    cwd: ?[]const u8,
    timeout_ns: u64,
) !ProcSpawnOutcome {
    const req_channel = std.crypto.random.int(u128);
    const req: protocol.ProcSpawn = .{ .cmd = cmd, .cwd = cwd };
    const json = try protocol.encodeJson(self.alloc, req);
    defer self.alloc.free(json);

    const rpc = try self.rpcCall(req_channel, .proc_spawn, .proc_spawn_result, json, timeout_ns, null);
    defer self.alloc.free(rpc.payload);

    var parsed = protocol.parseJson(protocol.ProcSpawnResult, self.alloc, rpc.payload) catch
        return error.MalformedReply;
    defer parsed.deinit();

    const err_copy: ?[]const u8 = if (parsed.value.@"error") |m|
        try self.alloc.dupe(u8, m)
    else
        null;
    return .{
        .ok = parsed.value.ok,
        .pid = parsed.value.pid,
        .error_msg = err_copy,
        .alloc = self.alloc,
    };
}
