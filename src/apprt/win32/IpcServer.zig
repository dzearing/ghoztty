//! IPC server for the win32 apprt: a named-pipe listener owned by the App
//! (docs/design/windows-parity-spec.md, "Architecture decisions"). The pipe
//! is created with an owner-only DACL and FILE_FLAG_FIRST_PIPE_INSTANCE, so
//! binding doubles as the single-instance lock: a second GUI launch fails to
//! bind, forwards a `new-window` request as a client, and exits.
//!
//! Connections are short-lived request/response (4-byte BE length + JSON,
//! both directions — the exact Mac wire protocol). Each request is marshaled
//! to the GUI thread via the App's message-only window (WM_APP_IPC +
//! ResetEvent), because all registry/window operations must run on the GUI
//! thread — so verbs still EXECUTE serially no matter how many arrive.
//!
//! ACCEPTING, however, is pooled across `instance_count` pipe instances, one
//! listener thread each (T111b). With a single instance the listener could
//! only accept while no request was outstanding, so ANY slow handler stopped
//! the server from accepting at all — and a client that cannot connect does
//! not report "busy", it exhausts its PIPE_BUSY retries and prints "No
//! running Ghoztty instance found." Measured: with the one instance occupied,
//! every other `+list` failed with that string after ~9.2 s, which is the
//! whole of T111's "the GUI-thread pipe listener has stopped ACCEPTING" and
//! the 9227 ms `+read` that looked like a read-latency regression but never
//! reached the handler at all. Pooling degrades a slow handler to SLOW
//! instead of ABSENT.
const IpcServer = @This();

const std = @import("std");
const thread_stack = @import("../../os/thread_stack.zig");
const Allocator = std.mem.Allocator;
const windows = std.os.windows;

const App = @import("App.zig");
const IpcHandlers = @import("IpcHandlers.zig");
const IpcSessionAwait = @import("ipc_session_await.zig");
const bringup_signal = @import("../../termio/bringup_signal.zig");
const stall_report = @import("ipc_stall_report.zig");
const pipe_io = @import("ipc_pipe_io.zig");
const w32 = @import("win32.zig");
const internal_os = @import("../../os/main.zig");
const ipc_client = internal_os.ipc_client;

const log = std.log.scoped(.win32_ipc);

/// Same bound the Mac server enforces on request payloads.
const max_request_len: u32 = 1_048_576;

/// How many pipe instances accept concurrently (one listener thread each).
/// Handlers still run one at a time on the GUI thread, so this buys no
/// throughput — it buys the ability to ACCEPT a client while another request
/// is in flight, which is the difference between a slow answer and "No
/// running Ghoztty instance found."
///
/// T3105 (Mac 1956f5f55, which serves at most 48 clients at once): 4 meant
/// four clients that connected and said nothing took the whole server. Every
/// read is bounded now (`ipc_pipe_io`), so a silent client costs one instance
/// for at most `io_timeout_ms`; 16 is how many of those can sit on the server
/// while every other pane's status and banner hooks still get straight in.
/// The listeners are idle threads with reservation-only stacks, so the pool's
/// cost is the threads, not memory.
const instance_count = 16;

// --- Win32 declarations missing from std / win32.zig -----------------------

const TOKEN_QUERY: windows.DWORD = 0x0008;
const TokenUser: c_int = 1;
const SDDL_REVISION_1: windows.DWORD = 1;

const SID_AND_ATTRIBUTES = extern struct {
    Sid: *anyopaque,
    Attributes: windows.DWORD,
};
const TOKEN_USER = extern struct {
    User: SID_AND_ATTRIBUTES,
};

extern "kernel32" fn DisconnectNamedPipe(
    hNamedPipe: windows.HANDLE,
) callconv(.winapi) windows.BOOL;
extern "kernel32" fn GetCurrentProcess() callconv(.winapi) windows.HANDLE;
extern "kernel32" fn LocalFree(hMem: ?*anyopaque) callconv(.winapi) ?*anyopaque;
extern "advapi32" fn OpenProcessToken(
    ProcessHandle: windows.HANDLE,
    DesiredAccess: windows.DWORD,
    TokenHandle: *windows.HANDLE,
) callconv(.winapi) windows.BOOL;
extern "advapi32" fn GetTokenInformation(
    TokenHandle: windows.HANDLE,
    TokenInformationClass: c_int,
    TokenInformation: ?*anyopaque,
    TokenInformationLength: windows.DWORD,
    ReturnLength: *windows.DWORD,
) callconv(.winapi) windows.BOOL;
extern "advapi32" fn ConvertSidToStringSidW(
    Sid: *anyopaque,
    StringSid: *?[*:0]u16,
) callconv(.winapi) windows.BOOL;
extern "advapi32" fn ConvertStringSecurityDescriptorToSecurityDescriptorW(
    StringSecurityDescriptor: [*:0]const u16,
    StringSDRevision: windows.DWORD,
    SecurityDescriptor: *?*anyopaque,
    SecurityDescriptorSize: ?*windows.DWORD,
) callconv(.winapi) windows.BOOL;

// ----------------------------------------------------------------------------

app: *App,
alloc: Allocator,

/// The accepting pipe instances. `pipes[0]` owns the name (first-instance
/// flag) and is the single-instance lock for the whole app; the rest are
/// extra instances of the same name. Unavailable slots hold
/// INVALID_HANDLE_VALUE — a failure to create an EXTRA instance is degraded
/// service, never a failure to start.
pipes: [instance_count]windows.HANDLE,

/// UTF-16 pipe path, kept for the shutdown dummy-connect.
path_w: [:0]u16,

/// The same pipe path in UTF-8: the endpoint this app actually BOUND, which
/// is what every pane it opens gets baked with as `$GHOZTTY_IPC_SOCKET`
/// (T118). Read it through `App.ipcEndpoint()`, never re-derive it — a pane
/// must name its own app's endpoint, not whatever the deriving process would
/// have guessed.
path: [:0]u8,

threads: [instance_count]?std.Thread = @splat(null),
shutdown: std.atomic.Value(bool) = .{ .raw = false },

/// Env-gated (`GHOZTTY_PERF`) request timing. T111a proved that this boundary
/// has to be MEASURED, not reasoned about: its filed prime suspect was refuted
/// only because the round trip was split into queue vs handler time. Keep the
/// split available so the next regression on this path is diagnosed the same
/// way instead of guessed at.
perf: bool = false,

/// T2934 test seam (Debug only, `ipc_stall_report.test_delay_env`): how long
/// the GUI thread sleeps inside each dispatched request. Zero otherwise.
test_delay_ms: u32 = 0,

/// How many listener threads are still able to post marshal messages.
/// Each decrements this as its very last statement; deinit spins until it
/// reaches zero, draining WM_APP_IPC meanwhile so an in-flight request
/// can't deadlock the join.
listeners_live: std.atomic.Value(u32) = .{ .raw = 0 },

/// One request in flight from the listener thread to the GUI thread.
pub const Pending = struct {
    server: *IpcServer,
    request_json: []const u8,
    /// Set by the GUI thread (allocated with server.alloc; listener frees).
    response: ?[]u8 = null,
    done: std.Thread.ResetEvent = .{},
    /// GHOZTTY_PERF: stamped by the GUI thread the instant it picks the
    /// request up, so the listener can split its wait into queue latency
    /// (post → pickup) and handler time (pickup → done).
    gui_start: ?std.time.Instant = null,
    /// T2934: set by the GUI thread the instant it starts on the request,
    /// always (not only under GHOZTTY_PERF), so a stalled wait can say whether
    /// the request is still queued or inside its handler.
    picked_up: std.atomic.Value(bool) = .{ .raw = false },
    /// T1612: the panes this request created whose agent session was still
    /// binding when the handler returned. Filled by the GUI thread; the
    /// listener holds the reply until they settle (`awaitSessions`).
    session_await: IpcSessionAwait = .{},
    /// Non-null makes this a readiness POLL rather than a request: the GUI
    /// thread answers `check.ready` and dispatches nothing. Riding the same
    /// message means every path that drains WM_APP_IPC (shutdown, the
    /// local-agent resolve pump) already serves it, and never leaves a
    /// listener parked on `done`.
    session_check: ?*SessionCheck = null,
    /// T3022: the dial a `+new-remote-window` handler deferred. Filled by the
    /// GUI thread; the listener runs it off the GUI thread (`runRemoteDial`)
    /// and its reply replaces `response`.
    remote_dial: ?*IpcHandlers.RemoteDialJob = null,
    /// Non-null makes this the SECOND hop of a deferred `+new-remote-window`:
    /// the GUI thread opens the window on the finished dial (or answers its
    /// failure) instead of dispatching a request.
    remote_open: ?*IpcHandlers.RemoteDialJob = null,
};

/// One readiness poll for `awaitSessions`.
pub const SessionCheck = struct {
    list: *const IpcSessionAwait,
    ready: bool = false,
};

pub const BindError = error{
    /// Another process already owns the pipe name: a Ghoztty instance is
    /// running. The caller forwards its request and exits.
    AlreadyRunning,
    /// Pipe creation failed for any other reason. The app can still run,
    /// just without an IPC server.
    BindFailed,
} || Allocator.Error;

/// Bind the pipe and start the listener thread. On AlreadyRunning the caller
/// is the second instance (see module docs).
pub fn init(self: *IpcServer, app: *App) BindError!void {
    const alloc = app.core_app.alloc;

    // The DERIVATION, never `clientEndpointPath`: an app launched from another
    // instance's pane inherits that instance's `$GHOZTTY_IPC_SOCKET`, and
    // binding it would make this app try to own the other app's endpoint.
    const path = try ipc_client.endpointPath(alloc);
    errdefer alloc.free(path);
    const path_w = std.unicode.utf8ToUtf16LeAllocZ(alloc, path) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.BindFailed,
    };
    errdefer alloc.free(path_w);

    const sd = ownerOnlyDescriptor(alloc) catch |err| sd: {
        // Fall back to the default DACL rather than refusing to serve; the
        // default still limits write access to the creator.
        log.warn("owner-only DACL construction failed err={}; using default", .{err});
        break :sd null;
    };
    defer if (sd) |p| {
        _ = LocalFree(p);
    };
    var sa: windows.SECURITY_ATTRIBUTES = .{
        .nLength = @sizeOf(windows.SECURITY_ATTRIBUTES),
        .lpSecurityDescriptor = sd,
        .bInheritHandle = windows.FALSE,
    };

    // Instance 0 carries FIRST_PIPE_INSTANCE: creating it IS the
    // single-instance lock, so it must be the one whose failure means
    // "another Ghoztty owns this name".
    // Overlapped (T3105), so no client can park a listener in an
    // uninterruptible read: see ipc_pipe_io.zig.
    const first = pipe_io.createInstance(path_w.ptr, true, instance_count, if (sd != null) &sa else null);
    if (first == windows.INVALID_HANDLE_VALUE) {
        return switch (windows.GetLastError()) {
            // With FIRST_PIPE_INSTANCE, a taken name comes back as
            // ACCESS_DENIED (or PIPE_BUSY on some paths).
            .ACCESS_DENIED, .PIPE_BUSY => error.AlreadyRunning,
            else => |err| err: {
                log.warn("CreateNamedPipeW failed err={}", .{err});
                break :err error.BindFailed;
            },
        };
    }
    errdefer windows.CloseHandle(first);

    self.* = .{
        .app = app,
        .alloc = alloc,
        .pipes = @splat(windows.INVALID_HANDLE_VALUE),
        .path_w = path_w,
        .path = path,
        .perf = std.process.hasNonEmptyEnvVarConstant("GHOZTTY_PERF"),
        .test_delay_ms = stall_report.testDelayFromEnv(),
    };
    self.pipes[0] = first;

    // The extra instances. Same name, no first-instance flag. Each failure
    // costs concurrency only, so log and serve with what we got rather than
    // refusing to start an app over it.
    for (1..instance_count) |i| {
        const extra = pipe_io.createInstance(path_w.ptr, false, instance_count, if (sd != null) &sa else null);
        if (extra == windows.INVALID_HANDLE_VALUE) {
            log.warn("extra IPC pipe instance {d} failed err={}", .{ i, windows.GetLastError() });
            break;
        }
        self.pipes[i] = extra;
    }

    var listening: usize = 0;
    for (&self.pipes, 0..) |pipe, i| {
        if (pipe == windows.INVALID_HANDLE_VALUE) continue;
        _ = self.listeners_live.fetchAdd(1, .acq_rel);
        self.threads[i] = std.Thread.spawn(thread_stack.config, listen, .{ self, i }) catch |err| {
            _ = self.listeners_live.fetchSub(1, .acq_rel);
            log.warn("IPC listener thread {d} spawn failed err={}", .{ i, err });
            continue;
        };
        listening += 1;
    }
    if (listening == 0) {
        for (&self.pipes) |*p| {
            if (p.* != windows.INVALID_HANDLE_VALUE and p.* != first) windows.CloseHandle(p.*);
            p.* = windows.INVALID_HANDLE_VALUE;
        }
        return error.BindFailed;
    }
    log.info("IPC server listening on {s} ({d} instances)", .{ path, listening });
}

/// Stop the listener and release the pipe. Runs on the GUI thread, before
/// the App destroys its message-only window.
pub fn deinit(self: *IpcServer) void {
    self.shutdown.store(true, .release);
    // T3024: a listener holding a reply for a pane's bring-up sleeps on this
    // signal; wake it so it sees the shutdown instead of riding out its budget.
    bringup_signal.bump();

    // Every listener parked in ConnectNamedPipe needs a throwaway client
    // connect to wake it, and one connect wakes exactly ONE instance — so
    // keep connecting until none are live rather than firing a fixed number
    // (a listener still mid-request refuses with PIPE_BUSY and re-checks the
    // shutdown flag when it finishes, so the loop must also keep spinning).
    // Meanwhile a listener may be blocked on `Pending.done` for a request
    // whose WM_APP_IPC is sitting in our no-longer-pumped queue, so drain
    // those in the same loop or the join below deadlocks.
    //
    // T4144: and the wait is BOUNDED. A request that never reached this
    // drain (the run loop used to pull one off the queue and drop it on its
    // way out) parks its listener on `done` for good, and an unbounded spin
    // here then kept a quitting app alive forever - windows up, IPC dead, the
    // update applier waiting on it until it gave up and installed nothing.
    var timer = std.time.Timer.start() catch null;
    while (self.listeners_live.load(.acquire) > 0) {
        if (timer) |*t| {
            const elapsed_ms = t.read() / std.time.ns_per_ms;
            if (stall_report.shutdownGiveUp(elapsed_ms)) {
                // The parked listeners still reference this server, so
                // nothing they can touch is freed: no join, no close, no
                // free. The process is on its way out; leaking beats hanging.
                log.err("IPC shutdown: {d} listener(s) still busy after {d}ms; quitting without them", .{
                    self.listeners_live.load(.acquire), elapsed_ms,
                });
                return;
            }
        }
        // T3105: abort whatever each listener is waiting on — an accept, or a
        // client that is slow to send, read or hang up — so quit waits on
        // none of them. Repeated every pass because a listener between two
        // operations is not waiting on anything yet.
        for (self.pipes) |pipe| {
            if (pipe != windows.INVALID_HANDLE_VALUE) pipe_io.cancel(pipe);
        }
        const dummy = windows.kernel32.CreateFileW(
            self.path_w.ptr,
            windows.GENERIC_READ | windows.GENERIC_WRITE,
            0,
            null,
            windows.OPEN_EXISTING,
            0,
            null,
        );
        if (dummy != windows.INVALID_HANDLE_VALUE) windows.CloseHandle(dummy);

        if (self.app.msg_hwnd) |hwnd| {
            var msg: w32.MSG = undefined;
            while (w32.PeekMessageW(&msg, hwnd, App.WM_APP_IPC, App.WM_APP_IPC, w32.PM_REMOVE) != 0) {
                if (msg.wParam != 0) {
                    const pending: *Pending = @ptrFromInt(msg.wParam);
                    serveOnGuiThread(pending);
                }
            }
        }
        std.Thread.sleep(1 * std.time.ns_per_ms);
    }

    for (&self.threads) |*slot| {
        if (slot.*) |thread| thread.join();
        slot.* = null;
    }
    for (&self.pipes) |*pipe| {
        if (pipe.* != windows.INVALID_HANDLE_VALUE) windows.CloseHandle(pipe.*);
        pipe.* = windows.INVALID_HANDLE_VALUE;
    }
    self.alloc.free(self.path_w);
    self.alloc.free(self.path);
}

/// Listener thread body for one pipe instance: serve one framed request per
/// connection. Instances accept in parallel; the requests they marshal are
/// still executed one at a time by the GUI thread.
fn listen(self: *IpcServer, idx: usize) void {
    const pipe = self.pipes[idx];
    defer _ = self.listeners_live.fetchSub(1, .acq_rel);
    const max_accept_failures = 8;
    var consecutive_failures: usize = 0;
    while (true) {
        if (self.shutdown.load(.acquire)) return;
        // GHOZTTY_PERF: how long this instance sat LISTENING before a client
        // arrived. A long idle here means clients were not even trying; a
        // near-zero idle under load means they were queued at PIPE_BUSY,
        // which is the difference between "GUI slow" and "server serial".
        const accept_start: ?std.time.Instant =
            if (self.perf) (std.time.Instant.now() catch null) else null;
        switch (pipe_io.accept(pipe)) {
            .connected => {},
            .cancelled => {
                if (self.shutdown.load(.acquire)) return;
                _ = DisconnectNamedPipe(pipe);
                continue;
            },
            .failed => |err| {
                if (self.shutdown.load(.acquire)) return;
                // A failed accept used to END this thread, which meant one
                // transient error retired the instance for the life of the
                // app — indistinguishable, from a client, from "Ghoztty is
                // not running". Reset the instance and keep accepting;
                // only a stuck-failing instance (which would otherwise hot
                // spin) gives up.
                log.warn("ConnectNamedPipe instance {d} failed err={}", .{ idx, err });
                consecutive_failures += 1;
                if (consecutive_failures >= max_accept_failures) {
                    log.err("IPC instance {d} retiring after {d} failed accepts", .{
                        idx, consecutive_failures,
                    });
                    return;
                }
                _ = DisconnectNamedPipe(pipe);
                std.Thread.sleep(10 * std.time.ns_per_ms);
                continue;
            },
        }
        consecutive_failures = 0;
        if (self.shutdown.load(.acquire)) return;
        const answered = self.serveOne(pipe, accept_start);
        // Bounded wait for the client to read its answer and hang up, then
        // free the instance (T3105: replaces an unbounded FlushFileBuffers).
        pipe_io.finish(pipe, answered and !self.shutdown.load(.acquire));
    }
}

/// Hold a verb's reply until the panes it created have bound their agent
/// session (T1612), so `+list --json` right after `+new-window`/`+split` reads
/// the new pane's `session_id` instead of racing the OPEN. Runs on the
/// LISTENER thread; readiness is asked of the GUI thread, which keeps pumping —
/// the OPEN may need it. Bounded by `IpcSessionAwait.budget_ms`: past it the
/// reply goes out anyway, exactly as it did before this wait existed, and says
/// so in the log. A pane whose bring-up FAILED counts as settled.
///
/// T3024: between checks the listener SLEEPS on `bringup_signal`, which the
/// remote backend bumps the moment any bring-up ends, instead of re-asking the
/// GUI thread every 15 ms. The generation is read before each check, so a
/// settle that lands between the check and the sleep ends the sleep at once.
/// A wait therefore costs one GUI round trip when the pane is already bound,
/// two when it binds later, plus one per unrelated pane that settles meanwhile.
fn awaitSessions(self: *IpcServer, list: *const IpcSessionAwait) void {
    const hwnd = self.app.msg_hwnd orelse return;
    var timer = std.time.Timer.start() catch return;
    var checks: u32 = 0;
    const budget_ns = IpcSessionAwait.budget_ms * std.time.ns_per_ms;
    while (!self.shutdown.load(.acquire)) {
        const seen = bringup_signal.current();
        var check: SessionCheck = .{ .list = list };
        var poll: Pending = .{ .server = self, .request_json = "", .session_check = &check };
        if (w32.PostMessageW(hwnd, App.WM_APP_IPC, @intFromPtr(&poll), 0) == 0) return;
        poll.done.wait();
        checks += 1;
        if (check.ready) {
            log.info("IPC session wait: settled after {d} check(s) in {d} ms", .{
                checks, timer.read() / std.time.ns_per_ms,
            });
            return;
        }
        const elapsed = timer.read();
        if (elapsed >= budget_ns or
            !bringup_signal.waitPast(seen, budget_ns - elapsed))
        {
            log.info(
                "IPC reply sent before the new pane's session bound ({d} ms budget spent, {d} check(s)); +list will report session_id once it does",
                .{ IpcSessionAwait.budget_ms, checks },
            );
            return;
        }
    }
}

/// Poll interval while the listener waits for a deferred dial: how quickly a
/// quit is noticed. The dial itself is bounded only by the OS connect timeout
/// plus the HELLO deadline.
const remote_dial_poll_ns: u64 = 100 * std.time.ns_per_ms;

/// Run a deferred `+new-remote-window` dial (T3022) and return the verb's
/// reply. Runs on the LISTENER thread: the dial goes to a detached worker, so
/// the GUI thread keeps pumping and every other IPC verb keeps answering while
/// the remote machine is dialed. When it is done the job goes back to the GUI
/// thread to open the window. Consumes the listener's reference on `job`.
///
/// A quit while the dial is in flight does not wait for it: the listener gives
/// up its reference and returns, and the worker's release frees the job and
/// closes the connection whenever the dial returns.
fn runRemoteDial(self: *IpcServer, job: *IpcHandlers.RemoteDialJob) ?[]u8 {
    defer job.release();
    if (std.Thread.spawn(thread_stack.config, IpcHandlers.runRemoteDial, .{job})) |thread| {
        thread.detach();
    } else |err| {
        // No worker: dial here instead. This listener is blocked for the dial,
        // but the GUI thread and the other instances are not.
        log.warn("IPC remote dial worker spawn failed err={}; dialing on the listener", .{err});
        IpcHandlers.runRemoteDial(job);
    }

    while (true) {
        if (self.shutdown.load(.acquire)) return null;
        job.done.timedWait(remote_dial_poll_ns) catch continue;
        break;
    }

    const hwnd = self.app.msg_hwnd orelse return null;
    var open: Pending = .{ .server = self, .request_json = "", .remote_open = job };
    if (w32.PostMessageW(hwnd, App.WM_APP_IPC, @intFromPtr(&open), 0) == 0) return null;
    open.done.wait();
    return open.response;
}

/// Read one framed request from the connected client, marshal it to the GUI
/// thread, write the framed response. All failures are answered on the wire
/// when possible (matching the Mac server's error strings). Returns whether a
/// response was written, i.e. whether there is an answer the client may still
/// be reading.
///
/// Every read and write is bounded by `pipe_io.io_timeout_ms` (T3105). A
/// client that goes silent mid-request is dropped without an answer: it is not
/// reading one, and writing it would only cost the instance another bound.
fn serveOne(self: *IpcServer, pipe: windows.HANDLE, accept_start: ?std.time.Instant) bool {
    const conn = pipe_io.conn(pipe);
    const connected: ?std.time.Instant =
        if (self.perf) (std.time.Instant.now() catch null) else null;

    var len_bytes: [4]u8 = undefined;
    conn.readFull(&len_bytes) catch |err| return self.readFailed(conn, err, "invalid message");
    const len = std.mem.bigToNative(u32, std.mem.bytesAsValue(u32, &len_bytes).*);
    if (len == 0 or len >= max_request_len) {
        self.respondError(conn, "invalid length");
        return true;
    }

    const body = self.alloc.alloc(u8, len) catch {
        self.respondError(conn, "out of memory");
        return true;
    };
    defer self.alloc.free(body);
    conn.readFull(body) catch |err| return self.readFailed(conn, err, "incomplete message");

    // Marshal to the GUI thread and wait. No timeout on this wait: the GUI
    // thread owns every operation the verbs need and runs them one at a
    // time, and a handler that has started must be allowed to finish.
    var pending: Pending = .{ .server = self, .request_json = body };
    if (w32.PostMessageW(
        self.app.msg_hwnd orelse {
            self.respondError(conn, "server not ready");
            return true;
        },
        App.WM_APP_IPC,
        @intFromPtr(&pending),
        0,
    ) == 0) {
        self.respondError(conn, "server not ready");
        return true;
    }
    const posted: ?std.time.Instant =
        if (self.perf) (std.time.Instant.now() catch null) else null;
    waitReporting(&pending, body);
    if (pending.remote_dial) |job| {
        if (pending.response) |placeholder| self.alloc.free(placeholder);
        pending.response = self.runRemoteDial(job);
    }
    if (pending.response != null and !pending.session_await.isEmpty())
        self.awaitSessions(&pending.session_await);
    if (self.perf) self.logPerf(body, accept_start, connected, posted, pending.gui_start);

    const response = pending.response orelse {
        self.respondError(conn, "internal error");
        return true;
    };
    defer self.alloc.free(response);
    self.writeFramed(conn, response);
    return true;
}

/// Wait for the GUI thread to finish `pending` - with no timeout, exactly as
/// before (a handler that has started must be allowed to finish) - but say so
/// in the log when it is slow, naming the verb and whether it is still queued
/// or inside its handler (T2934; policy in `ipc_stall_report.zig`). A stall
/// that used to leave nothing behind but the CLI's 30s timeout now leaves the
/// stage it was stuck in.
fn waitReporting(pending: *Pending, body: []const u8) void {
    var timer = std.time.Timer.start() catch {
        pending.done.wait();
        return;
    };
    var last_report: ?u64 = null;
    while (true) {
        const elapsed_ms = timer.read() / std.time.ns_per_ms;
        if (stall_report.due(elapsed_ms, last_report)) {
            last_report = elapsed_ms;
            const st = stall_report.stage(pending.picked_up.load(.acquire));
            log.warn("IPC request action={s} still waiting after {d}ms - {s}", .{
                actionOf(body), elapsed_ms, st.describe(),
            });
        }
        pending.done.timedWait(stall_report.nextWaitMs(elapsed_ms) * std.time.ns_per_ms) catch continue;
        break;
    }
    if (last_report != null) {
        log.warn("IPC request action={s} answered by the GUI thread after {d}ms", .{
            actionOf(body), timer.read() / std.time.ns_per_ms,
        });
    }
}

/// A request read that did not complete. A timeout (silent client) or a
/// hang-up gets no answer, since nobody is reading one; anything else is
/// answered with `msg`, as it always was.
fn readFailed(self: *IpcServer, conn: ipc_client.Conn, err: anyerror, msg: []const u8) bool {
    switch (err) {
        error.Timeout => {
            if (!self.shutdown.load(.acquire))
                log.info("IPC client sent no complete request within {d} ms; dropped", .{pipe_io.io_timeout_ms});
            return false;
        },
        error.EndOfStream => return false,
        else => {
            self.respondError(conn, msg);
            return true;
        },
    }
}

/// GHOZTTY_PERF: one line per served request, splitting the wall clock the
/// client sees into the four segments that have distinct causes —
///   accept  listener idle in ConnectNamedPipe before this client arrived
///   read    framed request read off the wire
///   queue   PostMessage → GUI thread picked the request up (message-loop
///           starvation shows up here, and only here)
///   handler GUI thread inside the verb (terminal-lock waits show up here)
fn logPerf(
    self: *IpcServer,
    body: []const u8,
    accept_start: ?std.time.Instant,
    connected: ?std.time.Instant,
    posted: ?std.time.Instant,
    gui_start: ?std.time.Instant,
) void {
    _ = self;
    const now = std.time.Instant.now() catch return;
    const c = connected orelse return;
    const p = posted orelse return;
    const ms = struct {
        fn f(later: std.time.Instant, earlier: ?std.time.Instant) u64 {
            const e = earlier orelse return 0;
            // `gui_start` is stamped on the GUI thread and can belong to a
            // request that is not this one, so `earlier` may be the later
            // instant: `since` panics on that in Debug (T1906 hit it).
            if (later.order(e) == .lt) return 0;
            return later.since(e) / std.time.ns_per_ms;
        }
    }.f;
    log.info(
        "ipcperf action={s} accept={d}ms read={d}ms queue={d}ms handler={d}ms",
        .{
            actionOf(body),
            ms(c, accept_start),
            ms(p, connected),
            if (gui_start) |g| ms(g, posted) else ms(now, posted),
            if (gui_start) |g| ms(now, g) else 0,
        },
    );
}

/// Cheap `"action":"<verb>"` scan for the perf line — the real parse happens
/// on the GUI thread and this must not allocate or duplicate it.
fn actionOf(body: []const u8) []const u8 {
    const key = "\"action\":\"";
    const start = std.mem.indexOf(u8, body, key) orelse return "?";
    const rest = body[start + key.len ..];
    const end = std.mem.indexOfScalar(u8, rest, '"') orelse return "?";
    return rest[0..end];
}

fn respondError(self: *IpcServer, conn: ipc_client.Conn, msg: []const u8) void {
    const json = std.fmt.allocPrint(
        self.alloc,
        "{{\"success\":false,\"error\":\"{s}\"}}",
        .{msg},
    ) catch return;
    defer self.alloc.free(json);
    self.writeFramed(conn, json);
}

fn writeFramed(self: *IpcServer, conn: ipc_client.Conn, json: []const u8) void {
    _ = self;
    const len_bytes = std.mem.toBytes(std.mem.nativeToBig(u32, @as(u32, @intCast(json.len))));
    conn.writeAll(&len_bytes) catch return;
    conn.writeAll(json) catch return;
}

// --- GUI-thread side ---------------------------------------------------------

/// Entered from msgWndProc (WM_APP_IPC): parse, dispatch, publish response.
/// Never leaves `pending.done` unset — the listener thread waits on it.
pub fn serveOnGuiThread(pending: *Pending) void {
    const self = pending.server;
    defer pending.done.set();
    if (pending.session_check) |check| {
        check.ready = IpcHandlers.sessionsSettled(self.app, check.list);
        return;
    }
    if (pending.remote_open) |job| {
        // A quit drains the queue through here too; open no window into it.
        if (self.shutdown.load(.acquire)) return;
        pending.response = IpcHandlers.finishRemoteWindow(
            .{ .app = self.app, .alloc = self.alloc },
            job,
        ) catch |err| response: {
            log.warn("IPC remote window open failed err={}", .{err});
            break :response null;
        };
        return;
    }
    if (self.perf) pending.gui_start = std.time.Instant.now() catch null;
    pending.picked_up.store(true, .release);
    if (self.test_delay_ms > 0) std.Thread.sleep(@as(u64, self.test_delay_ms) * std.time.ns_per_ms);
    // Saved and restored rather than cleared: a handler can pump WM_APP_IPC
    // (the local-agent resolve does) and serve a second request inside its
    // own dispatch, which must neither see nor clobber this one's panes.
    const outer = self.app.ipc_session_await;
    self.app.ipc_session_await.clear();
    defer self.app.ipc_session_await = outer;
    const outer_dial = self.app.ipc_remote_dial;
    self.app.ipc_remote_dial = null;
    pending.response = IpcHandlers.dispatch(
        .{ .app = self.app, .alloc = self.alloc },
        pending.request_json,
    ) catch |err| response: {
        log.warn("IPC dispatch failed err={}", .{err});
        break :response null;
    };
    pending.session_await = self.app.ipc_session_await;
    // T3022: a deferred dial moves to the listener with the reply, and the
    // slot goes back to whatever an outer dispatch had in it.
    pending.remote_dial = self.app.ipc_remote_dial;
    self.app.ipc_remote_dial = outer_dial;
}

/// Build an owner-only security descriptor via SDDL: protected DACL with a
/// single GENERIC_ALL ACE for the current user's SID. Caller LocalFrees the
/// result.
fn ownerOnlyDescriptor(alloc: Allocator) !*anyopaque {
    var token: windows.HANDLE = undefined;
    if (OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &token) == 0)
        return error.TokenOpenFailed;
    defer windows.CloseHandle(token);

    var needed: windows.DWORD = 0;
    _ = GetTokenInformation(token, TokenUser, null, 0, &needed);
    if (needed == 0) return error.TokenInfoFailed;
    const buf = try alloc.alignedAlloc(
        u8,
        std.mem.Alignment.fromByteUnits(@alignOf(TOKEN_USER)),
        needed,
    );
    defer alloc.free(buf);
    if (GetTokenInformation(token, TokenUser, buf.ptr, needed, &needed) == 0)
        return error.TokenInfoFailed;
    const user: *const TOKEN_USER = @ptrCast(buf.ptr);

    var sid_str: ?[*:0]u16 = null;
    if (ConvertSidToStringSidW(user.User.Sid, &sid_str) == 0)
        return error.SidConversionFailed;
    defer _ = LocalFree(sid_str);
    const sid = std.mem.span(sid_str.?);

    // D: DACL, P: protected (no inheritance), A: allow, GA: GENERIC_ALL.
    var sddl_buf: [128]u16 = undefined;
    const prefix = std.unicode.utf8ToUtf16LeStringLiteral("D:P(A;;GA;;;");
    const suffix = std.unicode.utf8ToUtf16LeStringLiteral(")");
    if (prefix.len + sid.len + suffix.len + 1 > sddl_buf.len)
        return error.SidConversionFailed;
    @memcpy(sddl_buf[0..prefix.len], prefix);
    @memcpy(sddl_buf[prefix.len..][0..sid.len], sid);
    @memcpy(sddl_buf[prefix.len + sid.len ..][0..suffix.len], suffix);
    sddl_buf[prefix.len + sid.len + suffix.len] = 0;
    const sddl: [*:0]const u16 = @ptrCast(&sddl_buf);

    var sd: ?*anyopaque = null;
    if (ConvertStringSecurityDescriptorToSecurityDescriptorW(
        sddl,
        SDDL_REVISION_1,
        &sd,
        null,
    ) == 0) return error.DescriptorConversionFailed;
    return sd.?;
}
