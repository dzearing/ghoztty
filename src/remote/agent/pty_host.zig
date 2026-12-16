//! The per-session ConPTY **holder** process (T904, increment 1 of the T705
//! non-destructive agent upgrade — design:
//! `docs/design/agent-nondestructive-handoff.md`).
//!
//! `ghoztty-agent.exe --pty-host --session-id <id>` runs ONE session's shell:
//! it creates the ConPTY, spawns the shell on it, owns its own kill-on-close
//! Job Object over the shell subtree (all via the production
//! `PtySpawner`/`PtyChild` path — the exact machinery the agent itself uses),
//! and serves one owner at a time over an owner-only-DACL named pipe speaking
//! the `pty_host_proto` protocol. The agent never touches the HPCON, so an
//! agent restart costs no shell: the holder keeps it alive and a reconnecting
//! owner gap-fills from the bounded replay buffer.
//!
//! ## Threads
//!
//!   - **main**: bind the pipe, accept loop; per connection, sends HELLO then
//!     reads/handles owner frames (ATTACH/INPUT/ACK/RESIZE/SIGNAL/SHUTDOWN)
//!     until the owner disconnects.
//!   - **pty reader** (inside `PtyChild`): pumps ConPTY output → our sink →
//!     the replay buffer (never blocks on the owner — the ring drops oldest).
//!   - **writer** (one per attached owner): drains the replay buffer to the
//!     pipe as offset-tagged OUTPUT frames; sends EXIT once the shell is gone
//!     and everything produced has been sent.
//!   - **exit poller**: reaps the shell (`tryWait`), stamps the exit; after
//!     the shell exits it enforces the no-owner linger so an abandoned holder
//!     does not outlive its usefulness.
//!
//! ## Lifecycle
//!
//! The holder exits when: the owner sends SHUTDOWN (shell terminated first);
//! or the shell exited AND its EXIT frame was delivered to an owner; or the
//! shell exited and no owner showed up within the linger window. Killing the
//! holder kills the shell subtree (its Job Object); an owner dying merely
//! breaks the pipe — the shell lives on for the next owner.

const std = @import("std");
const thread_stack = @import("../../os/thread_stack.zig");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;

const protocol = @import("../protocol.zig");
const proto = @import("pty_host_proto.zig");
const pty_child = @import("pty_child.zig");
const pipe_stream = @import("../pipe_stream.zig");
const internal_os = @import("../../os/main.zig");
const agent_lineage = @import("../agent_lineage.zig");
const relay_perf = @import("relay_perf.zig");
const server = @import("server.zig");
const session = @import("session.zig");

const is_windows = builtin.os.tag == .windows;
const log = std.log.scoped(.pty_host);

pub const Options = struct {
    /// Session id (pipe-name-safe: `proto.validSessionId`). Required.
    session_id: []const u8,
    /// Full `\\.\pipe\...` path to serve. Null ⇒ `defaultPipeName(session_id)`.
    pipe_name: ?[]const u8 = null,
    rows: u16 = 24,
    cols: u16 = 80,
    cwd: ?[]const u8 = null,
    /// One-shot command (per-shell argv synthesis, `windowsCommandArgs`); null ⇒
    /// interactive shell.
    command: ?[]const u8 = null,
    /// Shell override; null ⇒ %COMSPEC% → cmd.exe (the `resolveShellPath` chain).
    shell: ?[]const u8 = null,
    /// Replay ring capacity in bytes.
    replay_bytes: usize = 1024 * 1024,
    /// After the shell exits with NO owner attached, how long to keep serving
    /// (so an agent can still collect the exit code) before giving up.
    exit_linger_ms: i64 = 10 * 60 * 1000,
    /// Holder build stamp advertised in HELLO (the agent build version).
    stamp: []const u8,
    /// The full OPEN this session was created from (`--spec`, T905). When
    /// present it is spawned VERBATIM and the scalar fields above are ignored:
    /// the agent's holder must reproduce exactly what an in-process `PtyChild`
    /// would have — the same explicit `argv` shell-integration rewrite, the
    /// same forwarded `OPEN.env`, the same `TERM` — and the only way to be sure
    /// of that is to spawn from the same value. Null on the hand-driven flag
    /// path (`--session-id --cwd --command …`, which the smoke uses).
    open: ?protocol.Open = null,
};

/// The character that delimits the LINEAGE segment of a holder pipe name, and
/// the whole reason the segment can be trusted (T1594).
///
/// It has to be a byte that can appear in neither a session id
/// (`proto.validSessionId`) nor a lineage suffix (`agent_lineage.sanitize`) —
/// both of which are `[A-Za-z0-9._-]` — or the segment boundary would be
/// guessable rather than readable. With `-` as the separator,
/// `…-<user>-sbx1-<id>` is simultaneously "lineage sbx1, session <id>" and
/// "no lineage, session sbx1-<id>", so a sandbox's holders and the real
/// agent's holders sit in the same namespace and each sweep sees the other's
/// as orphans. `~` is legal in a pipe name, outside both charsets, and so
/// makes the two readings impossible.
pub const lineage_sep = '~';

/// Derive the default holder pipe name for `session_id`:
/// `\\.\pipe\ghoztty-pty-host[-debug]-<user>-<session-id>`, or
/// `\\.\pipe\ghoztty-pty-host[-debug]-<user>~<lineage>~<session-id>` when this
/// process runs under a `GHOZTTY_AGENT_INSTANCE` lineage.
///
/// The `-debug` segment keeps a dev holder off the endpoints a release agent
/// derives — the same build-mode isolation as every other endpoint on this box
/// (T350). The lineage segment is the other half of that isolation (T1594): the
/// agent pipe, the guard mutex, the state dir and the holder's own `--spec`
/// path all carry it already, and until this the holder CONTROL pipe did not —
/// so `holder_adopt.reapOrphans`, whose only scoping is this name's prefix,
/// enumerated every lineage's holders and shut down the ones its own roster did
/// not claim. Two lineages of one build mode reaped each other's live shells.
///
/// No lineage — every production run — reproduces the legacy name byte for
/// byte, so an agent upgrade keeps binding and dialing exactly what it did.
pub fn defaultPipeName(alloc: Allocator, session_id: []const u8) ![]u8 {
    const user: []const u8 = std.process.getEnvVarOwned(alloc, "USERNAME") catch
        try alloc.dupe(u8, "unknown");
    defer alloc.free(user);
    const debug_seg = if (builtin.mode == .Debug) "-debug" else "";
    var lineage_buf: [agent_lineage.max_len]u8 = undefined;
    if (agent_lineage.fromEnv(&lineage_buf)) |lineage| {
        return std.fmt.allocPrint(
            alloc,
            "\\\\.\\pipe\\ghoztty-pty-host{s}-{s}{c}{s}{c}{s}",
            .{ debug_seg, user, lineage_sep, lineage, lineage_sep, session_id },
        );
    }
    return std.fmt.allocPrint(
        alloc,
        "\\\\.\\pipe\\ghoztty-pty-host{s}-{s}-{s}",
        .{ debug_seg, user, session_id },
    );
}

pub const run = if (is_windows) win.run else stub.run;

const stub = struct {
    fn run(_: Allocator, _: Options) !void {
        return error.PtyHostUnsupported; // Windows-only mode (parse-time gated)
    }
};

const win = struct {
    const windows = std.os.windows;

    /// Shared holder state. One mutex/cond pair serializes the pty sink, the
    /// per-owner writer, the frame handler, and the exit poller.
    const State = struct {
        mutex: std.Thread.Mutex = .{},
        cond: std.Thread.Condition = .{},
        replay: proto.ReplayBuffer,

        /// Shell exit, stamped once by the exit poller.
        exited: bool = false,
        exit_code: i64 = 0,
        exited_at_ms: i64 = 0,

        /// Owner-connection state (main thread writes, poller reads).
        owner_connected: bool = false,
        last_disconnect_ms: i64 = 0,

        /// The EXIT frame reached an owner's pipe; the holder may finish.
        exit_delivered: bool = false,

        /// The SOURCE end of the relay (T1464): how fast the shell's own output
        /// actually arrives out of this holder's ConPTY. Touched only by the
        /// pty reader thread (`sinkFn`), which is the one thread that ever
        /// delivers a chunk - the same one-owner contract every other `Meter`
        /// has. It is the number every leg downstream is bounded by, and
        /// without it a slow relay and a slow ConPTY read look identical.
        read_meter: relay_perf.Meter = .init("holder_read"),

        /// T970: how much of `replay.dropped_unreleased` the log has already
        /// named, and when. A pane that outruns its owner drops on every read,
        /// so the log line is throttled rather than per-chunk.
        drop_logged: u64 = 0,
        drop_logged_ms: i64 = 0,
    };

    /// Minimum spacing between two "dropped unreleased output" log lines.
    const drop_log_interval_ms: i64 = 5_000;

    // MEASURED AND REJECTED (T1464): a one-millisecond coalescing wait here,
    // taken when the ring held less than 4 KiB, so a burst left with ~1,000 real
    // frames a second instead of ~8,300 tiny ones. It worked exactly as
    // designed - `bytes_per_frame` went 73 -> 146 and `frames_per_s` 8,294 ->
    // 4,378 - and moved the throughput not at all (626 KB/s against 594). The
    // ceiling is the holder's ConPTY READ rate (`perf holder_read`, ~8,700 reads
    // a second against the local path's ~19,000 of the same 73 bytes); every leg
    // downstream merely follows it. So the message count was never the cost, and
    // a millisecond of added echo latency buys nothing. Do not re-add batching
    // here without a number showing the source can go faster.
    //
    // CPU IS A DIFFERENT QUESTION (T3236), and it is answered upstream of this
    // writer: `PtyChild.readerLoop` now holds a flood's ConPTY read back for up
    // to ~1 ms (the `termio/read_coalesce.zig` policy, only when the read
    // barely blocked, so an echo is never delayed). Every chunk this writer
    // sees is then already a batch: a 4,000-line `for /L` flood went from 180
    // to ~3,500 bytes per sink delivery, and the 64 MB busy flood's agent
    // family CPU from 3.0 to 2.1 s (perf-baseline -Phase busy -BusyPersistence,
    // ReleaseFast A/B, 2 runs a side) at the same 23.5 s wall. Throughput is
    // unchanged, exactly as T1464 found - which is why the wait lives at the
    // read, where it cuts the syscalls, rather than here.

    /// Per-connection writer handle: `closed` tells a cond-parked writer the
    /// connection is gone (the stream alone cannot wake it).
    const Conn = struct {
        stream: server.Stream,
        closed: bool = false,
    };

    fn run(alloc: Allocator, opts: Options) !void {
        // Before anything else, and before the ConPTY exists: this process is
        // windowless and long-lived, which is exactly the shape Windows 11 puts
        // in efficiency mode on its own - E-cores, reduced clock. That cost the
        // shipped pane path 2.2x against the same read loop running inside the
        // foreground app (T1465), and conhost, spawned underneath us, inherits
        // whatever we are.
        internal_os.power.disableThrottling();
        internal_os.power.preferPerformanceCores();
        // ...and, on a hybrid CPU, keep this process and the conhost it is about
        // to create off the efficiency cores. That is the whole of the T1465
        // deficit: the cmd->conhost round trip behind every ~73-byte chunk of
        // shell output costs ~122 us on an E-core against ~55 us on a P-core,
        // which is exactly the 2x an agent-held pane showed. The SHELL is put
        // back on the full machine below - it is the user's work, not plumbing.

        if (!proto.validSessionId(opts.session_id)) {
            log.err("invalid --session-id '{s}' (pipe-name-safe charset required)", .{opts.session_id});
            return error.InvalidSessionId;
        }

        const pipe_name = if (opts.pipe_name) |n|
            try alloc.dupe(u8, n)
        else
            try defaultPipeName(alloc, opts.session_id);
        defer alloc.free(pipe_name);

        var state: State = .{ .replay = try proto.ReplayBuffer.init(alloc, opts.replay_bytes) };
        defer state.replay.deinit(alloc);

        // Bind BEFORE spawning the shell: a taken name means another holder
        // already serves this session — refuse rather than double-spawn.
        var listener = pipe_stream.PipeListener.bind(alloc, pipe_name) catch |err| {
            log.err("cannot bind holder pipe '{s}': {}", .{ pipe_name, err });
            return err;
        };
        defer listener.deinit();

        // Spawn the shell through the production path: ConPTY + env overlay +
        // cwd fallback + shell resolution + the process-global kill-on-close
        // job (which in THIS process is the holder's own job — holder dies ⇒
        // shell subtree dies).
        var spawner = try pty_child.PtySpawner.init(alloc);
        defer spawner.deinit();
        const pc = try spawner.spawnChild(opts.open orelse .{
            .rows = opts.rows,
            .cols = opts.cols,
            .cwd = opts.cwd,
            .command = opts.command,
            .shell = opts.shell,
        });
        // Hand the shell the whole machine back, with a preference (T1465). The
        // process mask is what its children inherit, so a build started in a
        // persisted pane keeps all 32 logical CPUs; the CPU-set default is a
        // hint the scheduler honours while the fast cores are free.
        if (comptime is_windows) internal_os.power.allowAllCores(pc.pid);

        // The flood coalescer's batches go into the replay ring whole (T3236):
        // keep one batch at a sixteenth of the ring at most, so a batch can
        // never push its own head out before the writer takes it, even with
        // the writer a few batches behind (the smoke's 4 KiB ring would
        // otherwise see 16 KiB batches; the 1 MiB default is unaffected).
        pc.max_batch = @max(@min(pc.max_batch, opts.replay_bytes / 16), 256);

        const child = pc.child();
        // One conversion for both Windows arms (T355): a `posix.pid_t` here is
        // the process HANDLE, and the pid the owner is told must be the shell's
        // real one — this is the number that reaches `+sessions` and `+list`.
        const shell_pid: u32 = @intCast(pty_child.reportedPid(pc.pid));

        // Route ConPTY output into the replay ring. The zero-length EOF nudge
        // is dropped here; exit is observed by the poller's `tryWait`.
        child.attach(&state, sinkFn, 1);

        const poller = try std.Thread.spawn(thread_stack.config, exitPoller, .{ &state, child, waitHandleFor(pc.pid), opts.exit_linger_ms });
        poller.detach();

        log.info(
            "holder serving session '{s}' on '{s}' (shell pid {d})",
            .{ opts.session_id, pipe_name, shell_pid },
        );

        while (true) {
            const handle = listener.accept() catch |err| {
                log.warn("accept failed: {}; retrying", .{err});
                std.Thread.sleep(200 * std.time.ns_per_ms);
                continue;
            };
            var stream = pipe_stream.PipeStream.init(handle);
            serveOwner(alloc, &state, child, stream.serverStream(), shell_pid, opts);
            // serveOwner closed the stream; if the shell's EXIT was delivered
            // on this connection, the holder's work is done.
            state.mutex.lock();
            const finished = state.exit_delivered;
            state.owner_connected = false;
            state.replay.resetDelivered();
            state.last_disconnect_ms = std.time.milliTimestamp();
            // Wake the exit poller: an ownerless linger starts now (T3021).
            state.cond.broadcast();
            state.mutex.unlock();
            if (finished) {
                log.info("exit delivered; holder done", .{});
                std.process.exit(0);
            }
        }
    }

    /// `PtyChild` output sink: append to the replay ring, wake the writer.
    /// Never blocks on the owner — a full ring drops its oldest bytes.
    fn sinkFn(ctx: *anyopaque, channel: u128, bytes: []const u8) void {
        _ = channel;
        const state: *State = @ptrCast(@alignCast(ctx));
        if (bytes.len == 0) return; // EOF nudge; the exit poller reaps
        state.read_meter.report();
        state.read_meter.wake();
        state.read_meter.frame(bytes.len);
        state.mutex.lock();
        state.replay.append(bytes);
        state.cond.broadcast();
        // T970: bytes the owner had taken but not released just fell out of the
        // ring. Nothing downstream can see that - the owner already has them -
        // so this is the only place it can be said.
        const total = state.replay.dropped_unreleased;
        const now = if (total > state.drop_logged) std.time.milliTimestamp() else 0;
        const say = total > state.drop_logged and now - state.drop_logged_ms >= drop_log_interval_ms;
        const fresh = total - state.drop_logged;
        if (say) {
            state.drop_logged = total;
            state.drop_logged_ms = now;
        }
        state.mutex.unlock();
        if (say) log.warn(
            "holder dropped {d} byte(s) of output its owner had received but not yet saved ({d} total): an agent crash now could not recover them",
            .{ fresh, total },
        );
    }

    extern "kernel32" fn DuplicateHandle(
        hSourceProcessHandle: windows.HANDLE,
        hSourceHandle: windows.HANDLE,
        hTargetProcessHandle: windows.HANDLE,
        lpTargetHandle: *windows.HANDLE,
        dwDesiredAccess: windows.DWORD,
        bInheritHandle: windows.BOOL,
        dwOptions: windows.DWORD,
    ) callconv(.winapi) windows.BOOL;
    const DUPLICATE_SAME_ACCESS: windows.DWORD = 0x2;

    /// A handle to the shell process that belongs to the exit poller alone
    /// (T3021). The poller blocks on it for the shell's whole life, and the
    /// `PtyChild`'s own handle is closed by `terminate` on SHUTDOWN - a wait on
    /// a handle another thread closes is a wait on whatever the number is
    /// reused for. Null when the duplicate fails; the poller then falls back
    /// to the old timed poll rather than giving up on reaping.
    fn waitHandleFor(proc: windows.HANDLE) ?windows.HANDLE {
        const self_proc = windows.GetCurrentProcess();
        var dup: windows.HANDLE = undefined;
        if (DuplicateHandle(self_proc, proc, self_proc, &dup, 0, 0, DUPLICATE_SAME_ACCESS) == 0) {
            log.warn("cannot duplicate the shell handle (error {d}); exit falls back to a timed poll", .{@intFromEnum(windows.GetLastError())});
            return null;
        }
        return dup;
    }

    /// Reap the shell, then enforce the no-owner linger.
    ///
    /// Event-driven since T3021: the poller used to wake five times a second
    /// for the shell's whole life (`tryWait` + a 200 ms sleep) and twice a
    /// second through the linger - per session, in every holder process, so
    /// twenty idle panes cost the box a hundred wakeups a second doing nothing.
    /// It now sleeps in the kernel on the shell's process handle until the
    /// shell exits, and the linger is a timed condition wait that the main loop
    /// wakes when an owner disconnects.
    fn exitPoller(state: *State, child: session.Child, shell: ?windows.HANDLE, linger_ms: i64) void {
        defer if (shell) |h| windows.CloseHandle(h);
        while (true) {
            if (shell) |h| {
                // INFINITE: the only thing that ends this wait is the shell
                // exiting (or the whole process exiting around it). WAIT_FAILED
                // would spin, so it drops to the timed poll below for that turn.
                if (windows.kernel32.WaitForSingleObject(h, windows.INFINITE) != windows.WAIT_OBJECT_0)
                    std.Thread.sleep(200 * std.time.ns_per_ms);
            }
            if (child.tryWait()) |code| {
                state.mutex.lock();
                state.exited = true;
                state.exit_code = code;
                state.exited_at_ms = std.time.milliTimestamp();
                state.cond.broadcast();
                state.mutex.unlock();
                log.info("shell exited with code {d}", .{code});
                break;
            }
            // With a handle, reaching here means the shell HAS exited and
            // `tryWait` is holding the answer until conhost's last paint has
            // landed (T3360; at most 1 s). The handle stays signalled, so the
            // wait above returns at once: poll on the gate's own scale instead
            // of spinning.
            std.Thread.sleep(if (shell == null) 200 * std.time.ns_per_ms else 10 * std.time.ns_per_ms);
        }
        // Linger: give a (re)connecting owner time to collect the exit; an
        // abandoned holder must not idle forever. Delivered exits are ended
        // by the main loop, so only the ownerless timeout acts here.
        state.mutex.lock();
        while (true) {
            const now = std.time.milliTimestamp();
            if (!state.owner_connected) {
                const since: i64 = @max(state.exited_at_ms, state.last_disconnect_ms);
                const left = since + linger_ms - now;
                if (left < 0) {
                    state.mutex.unlock();
                    log.info("shell exited and no owner within linger; holder done", .{});
                    std.process.exit(0);
                }
                // +1 ms so the re-check lands past the deadline, not on it.
                const ns: u64 = @as(u64, @intCast(left + 1)) * std.time.ns_per_ms;
                state.cond.timedWait(&state.mutex, ns) catch {};
            } else {
                // An owner is attached: nothing to time until it leaves, and
                // the main loop broadcasts when it does.
                state.cond.wait(&state.mutex);
            }
        }
    }

    /// Serve one owner connection to completion (owner disconnect, SHUTDOWN,
    /// or a dead pipe). Always closes `stream` before returning.
    fn serveOwner(
        alloc: Allocator,
        state: *State,
        child: session.Child,
        stream: server.Stream,
        shell_pid: u32,
        opts: Options,
    ) void {
        defer stream.close();

        // HELLO first, always.
        state.mutex.lock();
        const hello: proto.Hello = .{
            .version = proto.proto_version,
            .exited = state.exited,
            .exit_code = state.exit_code,
            .shell_pid = shell_pid,
            .start = state.replay.start,
            .end = state.replay.end,
            .stamp = opts.stamp,
            .session_id = opts.session_id,
            .dropped_unreleased = state.replay.dropped_unreleased,
        };
        state.owner_connected = true;
        state.mutex.unlock();

        const hello_payload = hello.encode(alloc) catch return;
        defer alloc.free(hello_payload);
        var hdr: [proto.header_len]u8 = undefined;
        proto.frameHeader(.hello, @intCast(hello_payload.len), &hdr);
        stream.writeAll(&hdr) catch return;
        stream.writeAll(hello_payload) catch return;

        var conn: Conn = .{ .stream = stream };
        var writer: ?std.Thread = null;
        defer {
            // Wake + join the writer before the stream goes away.
            state.mutex.lock();
            conn.closed = true;
            state.cond.broadcast();
            state.mutex.unlock();
            if (writer) |t| t.join();
        }

        var accum = proto.Accum.init(alloc);
        defer accum.deinit();
        var buf: [64 * 1024]u8 = undefined;

        while (true) {
            const n = stream.read(&buf) catch 0;
            if (n == 0) return; // owner gone
            accum.push(buf[0..n]) catch return;
            while (accum.next() catch return) |frame| {
                switch (frame.type) {
                    .attach => {
                        if (writer != null) continue; // duplicate ATTACH: ignore
                        const at = proto.Attach.decode(frame.payload) catch return;
                        if (at.version != proto.proto_version) {
                            log.warn("owner protocol v{d} != v{d}; dropping", .{ at.version, proto.proto_version });
                            return;
                        }
                        state.mutex.lock();
                        const from = proto.replayStart(at.ack, state.replay.start, state.replay.end);
                        state.mutex.unlock();
                        writer = std.Thread.spawn(thread_stack.config, writerLoop, .{ state, &conn, from }) catch |err| {
                            log.warn("writer spawn failed: {}", .{err});
                            return;
                        };
                    },
                    .input => child.writeAll(frame.payload) catch |err| {
                        log.warn("input write failed: {}", .{err});
                    },
                    .ack => {
                        const ak = proto.Ack.decode(frame.payload) catch return;
                        state.mutex.lock();
                        state.replay.ackTo(ak.offset);
                        state.mutex.unlock();
                    },
                    .resize => {
                        const rs = proto.Resize.decode(frame.payload) catch return;
                        child.resize(rs.rows, rs.cols, rs.px_w, rs.px_h) catch |err| {
                            log.warn("resize failed: {}", .{err});
                        };
                    },
                    .signal => child.signal(frame.payload) catch |err| {
                        log.warn("signal failed: {}", .{err});
                    },
                    .shutdown => {
                        // Owner asked for teardown: exit. The kill-on-close
                        // Job Object (this process holds its only handle)
                        // terminates the shell subtree the moment the process
                        // goes away — deliberately NOT `child.terminate()`,
                        // which frees the child under the exit poller's feet.
                        log.info("SHUTDOWN received; exiting (job takes the shell)", .{});
                        std.process.exit(0);
                    },
                    else => {}, // unknown: additive evolution — ignore
                }
            }
        }
    }

    /// Drain `[sent, replay.end)` to the owner as OUTPUT frames; once the
    /// shell has exited and everything produced has been sent, deliver EXIT.
    fn writerLoop(state: *State, conn: *Conn, start_from: u64) void {
        var sent = start_from;
        // One buffer for the whole frame — header, offset, payload — so an
        // OUTPUT frame is ONE pipe write rather than three (T1464). Each write
        // on this path is an overlapped `WriteFile` plus its completion wait, so
        // three of them per frame is three kernel round trips for what the peer
        // reassembles into one message anyway.
        const prefix_len = proto.header_len + 8;
        var frame_buf: [prefix_len + 32 * 1024]u8 = undefined;
        const chunk = frame_buf[prefix_len..];
        var meter: relay_perf.Meter = .init("holder_out");
        // End of what has actually reached this owner's pipe (T970). Not
        // `start_from`: bytes below the ATTACH ack were never sent from here.
        var written: u64 = 0;
        while (true) {
            meter.report();
            var send_n: usize = 0;
            var send_exit = false;
            var exit_code: i64 = 0;

            state.mutex.lock();
            // Published under the lock this loop takes anyway, rather than a
            // second acquisition per frame on the relay's hot path (T1464).
            state.replay.markDelivered(written);
            while (true) {
                if (conn.closed) {
                    state.mutex.unlock();
                    return;
                }
                // Bytes dropped by the bounded ring before we sent them (a
                // very slow owner): resume at the oldest retained offset. The
                // offset-tagged OUTPUT frame makes the gap visible.
                if (sent < state.replay.start) sent = state.replay.start;
                if (sent < state.replay.end) {
                    const s = state.replay.from(sent);
                    const n = @min(chunk.len, s.total());
                    const first_n = @min(n, s.first.len);
                    @memcpy(chunk[0..first_n], s.first[0..first_n]);
                    @memcpy(chunk[first_n..n], s.second[0 .. n - first_n]);
                    send_n = n;
                    break;
                }
                if (state.exited and !state.exit_delivered) {
                    send_exit = true;
                    exit_code = state.exit_code;
                    break;
                }
                if (state.exit_delivered) {
                    state.mutex.unlock();
                    return;
                }
                state.cond.wait(&state.mutex);
            }
            state.mutex.unlock();

            if (send_n > 0) {
                var hdr: [proto.header_len]u8 = undefined;
                var ohdr: [8]u8 = undefined;
                proto.frameHeader(.output, @intCast(8 + send_n), &hdr);
                proto.Output.encodeHeader(.{ .offset = sent, .bytes = &.{} }, &ohdr);
                @memcpy(frame_buf[0..proto.header_len], &hdr);
                @memcpy(frame_buf[proto.header_len..prefix_len], &ohdr);
                meter.wake();
                meter.frame(send_n);
                const io = meter.start();
                conn.stream.writeAll(frame_buf[0 .. prefix_len + send_n]) catch return;
                meter.stop(io);
                sent += send_n;
                written = sent;
                continue;
            }

            if (send_exit) {
                var hdr: [proto.header_len]u8 = undefined;
                var ebuf: [8]u8 = undefined;
                proto.frameHeader(.exit, 8, &hdr);
                const payload = proto.Exit.encode(.{ .code = exit_code }, &ebuf);
                conn.stream.writeAll(&hdr) catch return;
                conn.stream.writeAll(payload) catch return;
                state.mutex.lock();
                state.exit_delivered = true;
                state.cond.broadcast();
                state.mutex.unlock();
                return;
            }
        }
    }
};

// =============================================================================
// Tests
// =============================================================================

const testing = std.testing;

extern "kernel32" fn SetEnvironmentVariableW(
    lpName: [*:0]const u16,
    lpValue: ?[*:0]const u16,
) callconv(.winapi) std.os.windows.BOOL;

/// Set/clear a process env var for a test. `std.process` has no portable
/// setter, and the lineage is read out of the environment by design (it has to
/// cross a spawn nobody on the test side controls).
fn setEnvForTest(name: []const u8, value: ?[]const u8) !void {
    if (comptime builtin.os.tag != .windows) return;
    var name_buf: [128]u16 = undefined;
    var value_buf: [128]u16 = undefined;
    const nl = try std.unicode.utf8ToUtf16Le(&name_buf, name);
    name_buf[nl] = 0;
    var val_ptr: ?[*:0]const u16 = null;
    if (value) |v| {
        const vl = try std.unicode.utf8ToUtf16Le(&value_buf, v);
        value_buf[vl] = 0;
        val_ptr = value_buf[0..vl :0].ptr;
    }
    if (SetEnvironmentVariableW(name_buf[0..nl :0].ptr, val_ptr) == 0) return error.SetEnvFailed;
}

test "T1594: the holder pipe carries the lineage, and carries nothing extra without one" {
    // The holder control pipe was the LAST endpoint with no lineage in it, and
    // the orphan sweep is scoped by this name alone — so what this test is
    // really asserting is which shells an agent is allowed to kill.
    if (builtin.os.tag != .windows) return error.SkipZigTest;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const id = "0123456789abcdef0123456789abcdef";

    // Baseline: no lineage reproduces the legacy name byte for byte, because
    // an agent upgrade has to keep binding and dialing exactly what it did.
    try setEnvForTest(agent_lineage.env_var, null);
    const base = try defaultPipeName(a, id);
    try testing.expect(std.mem.endsWith(u8, base, "-" ++ id));
    try testing.expectEqual(@as(?usize, null), std.mem.indexOfScalar(u8, base, lineage_sep));

    // With a lineage: exactly one delimited segment appears, in front of the
    // session id, and the name is no longer the one production binds.
    try setEnvForTest(agent_lineage.env_var, "sbx1");
    defer setEnvForTest(agent_lineage.env_var, null) catch {};
    const sbx1 = try defaultPipeName(a, id);
    try testing.expect(std.mem.endsWith(u8, sbx1, "~sbx1~" ++ id));
    try testing.expect(!std.mem.eql(u8, base, sbx1));

    // A second sandbox shares nothing with the first — the coexistence claim
    // the agent pipe, the guard and the state dir have made since T167.
    try setEnvForTest(agent_lineage.env_var, "sbx2");
    try testing.expect(!std.mem.eql(u8, sbx1, try defaultPipeName(a, id)));

    // An unusable value is NOT a lineage: it falls back to the shared name
    // rather than inventing a nameless segment nothing else would derive.
    try setEnvForTest(agent_lineage.env_var, "");
    try testing.expectEqualStrings(base, try defaultPipeName(a, id));
}

test "T1594: the delimiter is outside every charset that could contain it" {
    // The segment is only readable because `~` can appear in neither a session
    // id nor a lineage suffix. If either charset ever grows it, the two
    // readings of `…-<user>~a~b` come back and the sweep loses its scoping.
    try testing.expect(!proto.validSessionId(&[_]u8{lineage_sep}));
    var buf: [agent_lineage.max_len]u8 = undefined;
    const sanitized = agent_lineage.sanitize(&buf, "a~b").?;
    try testing.expectEqual(@as(?usize, null), std.mem.indexOfScalar(u8, sanitized, lineage_sep));
}
