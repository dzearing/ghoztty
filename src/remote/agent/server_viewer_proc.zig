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
const server_relaunch = @import("server_relaunch.zig");
const server_pumps = @import("server_pumps.zig");
const waitUntil = @import("test_util.zig").waitUntil;

const Server = server.Server;

// --- Process table (§9.3 process view) -----------------------------------

/// `PROC_LIST` (§9.3): enumerate the host's processes and reply
/// `PROC_SNAPSHOT{ok, host, procs, truncated}` on the SAME request channel (the
/// client correlates the reply by request channel, like `GET_CWD`/`CWD`).
///
/// Synchronous request/reply — no pump thread. The OS enumeration runs UNLOCKED
/// (it touches no session-store state; it queries the whole machine), matching the
/// `handleGetCwd` discipline. `host.cpu_pct` here may read 0: a fresh local host
/// `Sampler` has no prior tick baseline for a one-shot read — the panel subscribes
/// to the live `metrics` stream separately for an accurate host CPU%. The
/// per-process `proc_sampler` DOES persist baselines across `proc_list` calls, so
/// repeated polls yield real per-process CPU%.
///
/// All proc strings are owned by `self.alloc`; we free them (and the list) after
/// `sendJson` has encoded the snapshot to JSON. On any error we reply `ok=false`.
/// Whether this connection negotiated tunnelled viewers (T2219). The
/// replies are new opcodes, which an older peer would read as a fatal
/// framing error, so nothing is answered without it.
pub fn viewerFetchNegotiated(self: *Server) bool {
    return if (self.negotiated) |n| n.viewer_fetch else |_| false;
}

/// `VIEWER_OPEN` (T2219): grant the named file's directory and answer
/// `VIEWER_OPENED` on the request channel. Policy: `viewer_grants.zig`.
pub fn handleViewerOpen(self: *Server, channel: u128, payload: []const u8) void {
    if (!self.viewerFetchNegotiated()) return;
    var parsed = protocol.parseJson(protocol.ViewerOpen, self.alloc, payload) catch {
        self.sendJson(.viewer_opened, channel, protocol.ViewerOpened{
            .ok = false,
            .@"error" = protocol.ViewerError.bad_request,
        }) catch {};
        return;
    };
    defer parsed.deinit();

    const result = self.viewer_grants.open(parsed.value.path) catch {
        self.sendJson(.viewer_opened, channel, protocol.ViewerOpened{
            .ok = false,
            .@"error" = protocol.ViewerError.read_failed,
        }) catch {};
        return;
    };
    switch (result) {
        .ok => |o| {
            defer self.alloc.free(o.name);
            self.sendJson(.viewer_opened, channel, protocol.ViewerOpened{
                .ok = true,
                .grant = o.grant,
                .root = o.root,
                .name = o.name,
                .size = o.size,
            }) catch {
                // The client never learns the id, so nothing could ever
                // close it: drop the grant rather than leak it.
                self.viewer_grants.close(o.grant);
            };
        },
        .refused => |why| self.sendJson(.viewer_opened, channel, protocol.ViewerOpened{
            .ok = false,
            .@"error" = why,
        }) catch {},
    }
}

/// `VIEWER_FETCH` (T2219): one piece of a file under a grant, base64'd,
/// answered `VIEWER_DATA` on the request channel.
pub fn handleViewerFetch(self: *Server, channel: u128, payload: []const u8) void {
    if (!self.viewerFetchNegotiated()) return;
    var parsed = protocol.parseJson(protocol.ViewerFetch, self.alloc, payload) catch {
        self.sendJson(.viewer_data, channel, protocol.ViewerData{
            .ok = false,
            .@"error" = protocol.ViewerError.bad_request,
        }) catch {};
        return;
    };
    defer parsed.deinit();
    const req = parsed.value;

    const result = self.viewer_grants.read(req.grant, req.path, req.offset, req.max_len) catch {
        self.sendJson(.viewer_data, channel, protocol.ViewerData{
            .ok = false,
            .@"error" = protocol.ViewerError.read_failed,
        }) catch {};
        return;
    };
    switch (result) {
        .ok => |c| {
            defer self.alloc.free(c.bytes);
            const enc = std.base64.standard.Encoder;
            const b64 = self.alloc.alloc(u8, enc.calcSize(c.bytes.len)) catch {
                self.sendJson(.viewer_data, channel, protocol.ViewerData{
                    .ok = false,
                    .@"error" = protocol.ViewerError.read_failed,
                }) catch {};
                return;
            };
            defer self.alloc.free(b64);
            _ = enc.encode(b64, c.bytes);
            self.sendJson(.viewer_data, channel, protocol.ViewerData{
                .ok = true,
                .size = c.size,
                .offset = c.offset,
                .data = b64,
                .eof = c.eof,
            }) catch {};
        },
        .refused => |why| self.sendJson(.viewer_data, channel, protocol.ViewerData{
            .ok = false,
            .@"error" = why,
        }) catch {},
    }
}

/// `VIEWER_CLOSE` (T2219): drop a grant. No reply; unknown ids are a no-op.
pub fn handleViewerClose(self: *Server, payload: []const u8) void {
    var parsed = protocol.parseJson(protocol.ViewerClose, self.alloc, payload) catch return;
    defer parsed.deinit();
    self.viewer_grants.close(parsed.value.grant);
}

/// The tunnel, iff this connection negotiated `web_tunnel` (T2221). Its
/// replies are new opcodes - a fatal framing error to an older peer - so
/// nothing is answered without it.
pub fn webTunnel(self: *Server) ?*web_tunnel_mod.Tunnel {
    const ok = if (self.negotiated) |n| n.web_tunnel else |_| false;
    if (!ok) return null;
    return if (self.web_tunnel) |*t| t else null;
}

/// The tunnel's workers frame their answers through here (T2221).
pub fn deliverWeb(ctx: *anyopaque, ftype: protocol.FrameType, channel: u128, payload: []u8) void {
    const self: *Server = @ptrCast(@alignCast(ctx));
    self.enqueueOwned(.control, ftype, channel, payload) catch {};
}

pub fn handleProcList(self: *Server, channel: u128, payload: []const u8) void {
    var parsed = protocol.parseJson(protocol.ProcList, self.alloc, payload) catch {
        self.sendJson(.proc_snapshot, channel, protocol.ProcSnapshot{ .ok = false }) catch {};
        return;
    };
    defer parsed.deinit();
    const limit: u32 = parsed.value.limit orelse 0;

    // A one-shot host sample (no baseline ⇒ cpu_pct may be 0; that's fine).
    var host_sampler = metrics.Sampler.init();
    const host = host_sampler.sample();

    var procs: std.ArrayList(protocol.Proc) = .empty;
    defer {
        for (procs.items) |p| {
            self.alloc.free(@constCast(p.name));
            if (p.user) |u| self.alloc.free(@constCast(u));
            if (p.cmd) |c| self.alloc.free(@constCast(c));
            if (p.tty) |t| self.alloc.free(@constCast(t));
        }
        procs.deinit(self.alloc);
    }

    const truncated = self.proc_sampler.sample(self.alloc, &procs, limit) catch {
        self.sendJson(.proc_snapshot, channel, protocol.ProcSnapshot{ .ok = false, .host = host }) catch {};
        return;
    };

    self.sendJson(.proc_snapshot, channel, protocol.ProcSnapshot{
        .ok = true,
        .host = host,
        .procs = procs.items,
        .truncated = truncated,
        .agent_pid = currentPid(),
    }) catch {};
}

/// This agent process's own pid, used by the client as the root of the
/// "ghoztty-spawned" descendant tree. Cheap (one syscall); cross-OS.
pub fn currentPid() i64 {
    if (builtin.os.tag == .windows) {
        const k32 = struct {
            extern "kernel32" fn GetCurrentProcessId() callconv(.winapi) std.os.windows.DWORD;
        };
        return @intCast(k32.GetCurrentProcessId());
    }
    return @intCast(std.c.getpid());
}

/// `PROC_KILL` (§9.3, inc 4): terminate the requested pid and reply
/// `PROC_KILL_RESULT{pid, ok, error?}` on the SAME request channel (same-channel
/// correlation, like `PROC_LIST`/`GET_CWD`). The OS kill runs UNLOCKED (it
/// touches no session-store state). A malformed payload is ignored (untrusted).
pub fn handleProcKill(self: *Server, channel: u128, payload: []const u8) void {
    var parsed = protocol.parseJson(protocol.ProcKill, self.alloc, payload) catch return;
    defer parsed.deinit();
    const pid = parsed.value.pid;

    const out = proc_control.killProc(pid, parsed.value.signal);
    self.sendJson(.proc_kill_result, channel, protocol.ProcKillResult{
        .pid = pid,
        .ok = out.ok,
        .@"error" = out.@"error",
    }) catch {};
}

/// `PROC_SPAWN` (§9.3, inc 5): launch a detached process via the platform shell
/// and reply `PROC_SPAWN_RESULT{ok, pid?, error?}` on the request channel. The
/// spawn runs UNLOCKED. A malformed payload is ignored (untrusted).
pub fn handleProcSpawn(self: *Server, channel: u128, payload: []const u8) void {
    var parsed = protocol.parseJson(protocol.ProcSpawn, self.alloc, payload) catch return;
    defer parsed.deinit();

    // Spawn via the injected spawner (keeps `CommandCore` out of server.zig's
    // graph — see `proc_spawn.zig`). Runs UNLOCKED (no session-store state).
    const out = self.spawner.spawnDetached(parsed.value.cmd, parsed.value.cwd);
    // The Windows path may return an ALLOCATED diagnostic note in `@"error"`
    // (free_error). `sendJson` encodes synchronously, so free after it returns.
    defer if (out.free_error) {
        if (out.@"error") |m| self.alloc.free(@constCast(m));
    };
    self.sendJson(.proc_spawn_result, channel, protocol.ProcSpawnResult{
        .ok = out.ok,
        .pid = out.pid,
        .@"error" = out.@"error",
    }) catch {};
}

// --- Inbound DATA (client keystrokes) ------------------------------------

/// T1506 input fence: true when ANOTHER connection now holds `s`'s bridge —
/// i.e. this one was its viewer and lost it to a newer ATTACH. Input,
/// signals and resizes from here are then dropped, so a pane that lost its
/// session can no longer type into the shell somebody else is driving. An
/// UNBOUND session (`bridge_ctx == null`) is not fenced: nothing changes for
/// a write nobody is contesting. Caller holds `store.mutex`.
pub fn takenFromUsLocked(self: *Server, s: *const session.Session) bool {
    const holder = s.bridge_ctx orelse return false;
    return holder != @as(*anyopaque, self);
}

pub fn handleInboundData(self: *Server, frame: protocol.Frame) void {
    const dp = protocol.DataPayload.decode(frame.payload) catch return;

    // Snapshot the owning session's child handle under the lock, then write
    // OUTSIDE it. `writeAll` is a blocking PTY/ConPTY input-pipe write that can
    // stall INDEFINITELY when the pipe is back-pressured or the peer conhost has
    // wedged. Holding the DAEMON-SCOPED `store.mutex` across it would wedge EVERY
    // session on this agent — both input (other `handleInboundData`s) AND output
    // (the child-output sink also takes `store.mutex`) — which is the remote-
    // window "sits there not responding" bug. A `session.Child` is a value-copy
    // vtable handle that stays valid until the child is `terminate`d, and CLOSE
    // only terminates AFTER unlinking under this lock, so the worst case is the
    // write failing gracefully, never a use-after-free of the table entry. (Same
    // lock→snapshot→unlock→IO discipline as `handleGetCwd`.)
    self.store.mutex.lock();
    const s = self.store.table.getByChannel(frame.channel);
    const child: ?session.Child = if (s) |sess|
        (if (sess.alive and !self.takenFromUsLocked(sess)) sess.child else null)
    else
        null;
    self.store.mutex.unlock();

    // A short/failed write is non-fatal here.
    if (child) |c| c.writeAll(dp.bytes) catch {};
}
