//! Real, POSIX-pty-backed `session.Child` (WP2, §4.1–§4.2/§7.1) — the production
//! replacement for the fake buffer-backed child. It is the agent's bridge between
//! a spawned shell/command and the session-server's frame routing:
//!
//!   - `open` opens a pty (`src/pty.zig`), spawns the user's shell on its SLAVE
//!     fds via the GUI-free `CommandCore.DefaultCommand`, and keeps the MASTER fd.
//!   - A reader thread pumps the MASTER fd → the session ring via the `Server`'s
//!     output sink (`onChildOutput`), so child output flows as DATA frames.
//!   - `write` (client keystrokes / inbound DATA) writes to the MASTER fd.
//!   - `resize` drives `TIOCSWINSZ` via `pty.setSize`.
//!   - `signal` maps a POSIX signal name to `kill(2)` on the child's process group.
//!   - `tryWait` is a non-blocking `waitpid(WNOHANG)` → exit code (drives the
//!     existing EXIT/tombstone path); `terminate` SIGKILLs + reaps + joins.
//!
//! Threading: exactly one reader thread per child calls the sink. The `Server`'s
//! `sess_mutex` serializes sink delivery with frame handling (the sink IS
//! `Server.onChildOutput`, which takes that lock). The child is heap-owned by the
//! `PtySpawner` and freed on `terminate`.
//!
//! ## Cross-platform (§13)
//!
//! The OS-specific operations branch on `builtin.os.tag` exactly the way
//! `src/pty.zig` does. On **POSIX** the child runs on a real pty: a forked shell
//! on the SLAVE fds, the MASTER fd pumped/written via `posix.read`/`posix.write`,
//! and signalled via `kill(2)` on the child's process group. On **Windows** the
//! child runs on a **ConPTY** (`WindowsPty`): the shell is spawned with null stdio
//! + `pseudo_console = pty.pseudo_console` (mirrors `src/termio/Exec.zig:1027` and
//! the proven `conpty_smoke.zig`), child output is pumped via
//! `ReadFile(pty.out_pipe)`, input is written via `WriteFile(pty.in_pipe)`, signals
//! map to ConPTY-friendly equivalents (Ctrl-C → `0x03` on the input pipe; kill →
//! `TerminateProcess`), and teardown closes the pty (→ `ClosePseudoConsole`) BEFORE
//! joining the reader so its blocked `ReadFile` EOFs (the smoke's deadlock fix).
//! The public `PtySpawner`/`session.Child` interface is byte-for-byte identical on
//! both — only the internal per-OS syscall arm differs.
//!
//! Deferred (later increments): daemonization, idle-TTL GC, Job/containment caps,
//! a real grid-model snapshot (§7.3). On Windows, Job-Object subtree kill +
//! `GenerateConsoleCtrlEvent` group signalling are future hardening; this arm uses
//! the simplest robust ConPTY paths (see `spike/FINDINGS.md` §5).

const std = @import("std");
const thread_stack = @import("../../os/thread_stack.zig");
const builtin = @import("builtin");
const posix = std.posix;
const Allocator = std.mem.Allocator;

const Pty = @import("../../pty.zig").Pty;
const CommandCore = @import("../../CommandCore.zig");
const internal_os = @import("../../os/main.zig");
const protocol = @import("../protocol.zig");
const session = @import("session.zig");
const server = @import("server.zig");
const proc_spawn = @import("proc_spawn.zig");
const proc = @import("proc.zig");
const foreground = @import("foreground.zig");
const pty_holder_child = @import("pty_holder_child.zig");
const relay_perf = @import("relay_perf.zig");
const agent_lineage = @import("../agent_lineage.zig");
const pty_job_name = @import("../pty_job_name.zig");
const read_coalesce = @import("../../termio/read_coalesce.zig");
const conpty_exit_gate = @import("../../termio/conpty_exit_gate.zig");

/// On Windows the OS-specific arms reach `ReadFile`/`WriteFile`/`TerminateProcess`
/// straight from `std.os.windows` — the same kernel32 surface the smoke uses.
const windows = std.os.windows;
const is_windows = builtin.os.tag == .windows;

const log = std.log.scoped(.agent_pty);

// =============================================================================
// Windows kill-on-close Job Object — no orphaned PTY shells
// =============================================================================
//
// The agent spawns a `cmd.exe` (+ `conhost.exe`) per remote session via ConPTY.
// When the agent process is KILLED (the deploy watcher SIGKILLs the old agent to
// hot-swap a new build, or any crash), those ConPTY children would be ORPHANED
// and survive forever — piling up on the Windows box and exhausting resources.
//
// Fix: a process-global Windows Job Object owned by the agent, created with
// `JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE`. Every per-session PTY child is assigned
// to it right after spawn. The agent holds the job handle for its entire life
// and NEVER closes it — so when the agent process exits for ANY reason (SIGKILL,
// crash, normal), the OS closes the handle, which (because no other handle is
// open) TERMINATES every assigned child. No orphans.
//
// Lifetime correctness:
//   - The job ties child lifetime to the AGENT process, NOT the client. A CLIENT
//     disconnect does NOT kill the agent, so the job stays open and the remote
//     shell SURVIVES for reconnect (§7.1). ✅
//   - `proc_spawn` (Activity Monitor "New Process") children are spawned in
//     `proc_spawn.zig` with `CREATE_BREAKAWAY_FROM_JOB` and are NEVER assigned to
//     this job, so they intentionally OUTLIVE the agent. ✅
//   - Nested jobs: Windows 8+ allows a process already in a job to be assigned to
//     a nested job, so even if the agent itself is launched inside an outer job
//     (e.g. a deploy harness's job), assigning the ConPTY child here still works.
//     The PTY child is NOT spawned with `CREATE_BREAKAWAY_FROM_JOB`, so it remains
//     assignable to our job.
//
// Failure handling: if `CreateJobObjectW` / `SetInformationJobObject` /
// `AssignProcessToJobObject` fails (e.g. an OS/policy that forbids it), we LOG
// and continue — the child just isn't job-managed (falls back to today's
// behavior, no crash).

/// Win32 Job Object surface that `std.os.windows` does not expose. Values are
/// ABI-stable Win32 constants (winnt.h / jobapi2.h). Same `extern "kernel32"`
/// pattern the codebase already uses for `CreateToolhelp32Snapshot` etc.
const win_job = if (is_windows) struct {
    const W = std.os.windows;
    const DWORD = W.DWORD;
    const HANDLE = W.HANDLE;
    const BOOL = W.BOOL;
    const LPCWSTR = W.LPCWSTR;
    const ULONGLONG = u64;
    const SIZE_T = usize;
    const LARGE_INTEGER = i64;

    /// Terminate all processes associated with the job when the LAST handle to
    /// the job is closed (winnt.h: 0x00002000). Holding the handle for the agent
    /// process lifetime makes "agent exits → job handle closes → children die".
    const JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE: DWORD = 0x00002000;

    /// JobObjectExtendedLimitInformation (winnt.h JOBOBJECTINFOCLASS = 9).
    const JobObjectExtendedLimitInformation: c_int = 9;

    const IO_COUNTERS = extern struct {
        ReadOperationCount: ULONGLONG = 0,
        WriteOperationCount: ULONGLONG = 0,
        OtherOperationCount: ULONGLONG = 0,
        ReadTransferCount: ULONGLONG = 0,
        WriteTransferCount: ULONGLONG = 0,
        OtherTransferCount: ULONGLONG = 0,
    };

    const JOBOBJECT_BASIC_LIMIT_INFORMATION = extern struct {
        PerProcessUserTimeLimit: LARGE_INTEGER = 0,
        PerJobUserTimeLimit: LARGE_INTEGER = 0,
        LimitFlags: DWORD = 0,
        MinimumWorkingSetSize: SIZE_T = 0,
        MaximumWorkingSetSize: SIZE_T = 0,
        ActiveProcessLimit: DWORD = 0,
        Affinity: usize = 0,
        PriorityClass: DWORD = 0,
        SchedulingClass: DWORD = 0,
    };

    const JOBOBJECT_EXTENDED_LIMIT_INFORMATION = extern struct {
        BasicLimitInformation: JOBOBJECT_BASIC_LIMIT_INFORMATION = .{},
        IoInfo: IO_COUNTERS = .{},
        ProcessMemoryLimit: SIZE_T = 0,
        JobMemoryLimit: SIZE_T = 0,
        PeakProcessMemoryUsed: SIZE_T = 0,
        PeakJobMemoryUsed: SIZE_T = 0,
    };

    extern "kernel32" fn CreateJobObjectW(
        lpJobAttributes: ?*W.SECURITY_ATTRIBUTES,
        lpName: ?LPCWSTR,
    ) callconv(.winapi) ?HANDLE;
    extern "kernel32" fn SetInformationJobObject(
        hJob: HANDLE,
        JobObjectInformationClass: c_int,
        lpJobObjectInformation: *const anyopaque,
        cbJobObjectInformationLength: DWORD,
    ) callconv(.winapi) BOOL;
    extern "kernel32" fn AssignProcessToJobObject(
        hJob: HANDLE,
        hProcess: HANDLE,
    ) callconv(.winapi) BOOL;
    /// The OS process id behind a process HANDLE; 0 on failure.
    extern "kernel32" fn GetProcessId(Process: HANDLE) callconv(.winapi) DWORD;

    /// JobObjectAssociateCompletionPortInformation (winnt.h JOBOBJECTINFOCLASS = 7).
    const JobObjectAssociateCompletionPortInformation: c_int = 7;
    const JOBOBJECT_ASSOCIATE_COMPLETION_PORT = extern struct {
        CompletionKey: ?*anyopaque,
        CompletionPort: ?HANDLE,
    };
    /// A process joined the job - by assignment or by being created by a
    /// member. The pid arrives in the packet's lpOverlapped (winnt.h: 6).
    const JOB_OBJECT_MSG_NEW_PROCESS: DWORD = 6;
    const PROCESS_SET_INFORMATION: DWORD = 0x0200;
    extern "kernel32" fn OpenProcess(
        dwDesiredAccess: DWORD,
        bInheritHandle: BOOL,
        dwProcessId: DWORD,
    ) callconv(.winapi) ?HANDLE;
} else struct {};

/// Opt every process the PTY job gains out of efficiency mode (T3239).
///
/// Windows classifies the programs a user runs in an agent-held pane as
/// background work - nothing in their tree owns a window - and runs them in
/// efficiency mode. The holder's own opt-out (`power.disableThrottling`) does
/// not reach them: the state is not inherited (measured, see os/power.zig). A
/// 7.7 MB burst from the program in the pane took 11-16 s against ~5.5 s in a
/// local pane; opting the WRITER out alone brought it to 0.98x, conhost alone
/// to 1.93x. Affinity is not touched: the shell keeps the whole machine
/// (`power.allowAllCores`), this only stops the classifier clamping it.
///
/// The job already contains the shell and every descendant (kill-on-close,
/// breakaway refused), and a job with a completion port posts
/// JOB_OBJECT_MSG_NEW_PROCESS for each process as it joins - the shell itself
/// included. So this is event-driven: one thread blocked in the port, no
/// process-table walk, nothing at idle, and each process is opted out moments
/// after it starts rather than on the next poll.
///
/// Best-effort throughout, like the job itself: any failure logs once and
/// leaves processes in the "system decides" state every build before T3239 had.
const QosWatch = if (is_windows) struct {
    fn start(job: windows.HANDLE) void {
        const port = windows.CreateIoCompletionPort(windows.INVALID_HANDLE_VALUE, null, 0, 1) catch |err| {
            log.warn("PTY job QoS watch: no completion port ({}); pane programs keep the default power classification", .{err});
            return;
        };
        // The thread first: an associated port whose packets nobody drains
        // would grow by one per process the panes ever start.
        const thread = std.Thread.spawn(thread_stack.config, run, .{port}) catch |err| {
            log.warn("PTY job QoS watch: no thread ({}); pane programs keep the default power classification", .{err});
            windows.CloseHandle(port);
            return;
        };
        var assoc: win_job.JOBOBJECT_ASSOCIATE_COMPLETION_PORT = .{
            .CompletionKey = null,
            .CompletionPort = port,
        };
        if (win_job.SetInformationJobObject(
            job,
            win_job.JobObjectAssociateCompletionPortInformation,
            &assoc,
            @sizeOf(win_job.JOBOBJECT_ASSOCIATE_COMPLETION_PORT),
        ) == 0) {
            log.warn("PTY job QoS watch: port association failed (gle={d}); pane programs keep the default power classification", .{@intFromEnum(windows.kernel32.GetLastError())});
            // Closing the port wakes the thread with a failure and it returns.
            windows.CloseHandle(port);
        }
        // Lives for the process, like the job handle it serves.
        thread.detach();
    }

    fn run(port: windows.HANDLE) void {
        while (true) {
            var msg: windows.DWORD = 0;
            var key: usize = 0;
            var ov: ?*windows.OVERLAPPED = null;
            if (windows.kernel32.GetQueuedCompletionStatus(port, &msg, &key, &ov, windows.INFINITE) == 0) {
                // A failure with no packet means the port itself is gone.
                if (ov == null) return;
                continue;
            }
            if (msg != win_job.JOB_OBJECT_MSG_NEW_PROCESS) continue;
            optOut(@intCast(@intFromPtr(ov) & 0xffff_ffff));
        }
    }

    fn optOut(pid: windows.DWORD) void {
        // A process that already exited cannot be opened; nothing to do.
        const h = win_job.OpenProcess(win_job.PROCESS_SET_INFORMATION, windows.FALSE, pid) orelse return;
        defer windows.CloseHandle(h);
        if (!internal_os.power.disableThrottlingFor(h)) {
            log.debug("PTY job QoS watch: pid {d} not opted out (gle={d})", .{ pid, @intFromEnum(windows.kernel32.GetLastError()) });
        }
    }
} else struct {};

/// Process-global, lazily-initialized kill-on-close job handle. Created once on
/// first PTY spawn and held for the agent's lifetime (NEVER closed — its closure
/// on process exit is the whole mechanism). `null` once creation has failed (we
/// don't retry; spawns then fall back to today's un-managed behavior).
const PtyJob = if (is_windows) struct {
    var once = std.once(init);
    var handle: ?windows.HANDLE = null;

    /// Build the job + set its kill-on-close limit. Runs exactly once.
    fn init() void {
        const h = createNamed() orelse win_job.CreateJobObjectW(null, null) orelse {
            log.warn("CreateJobObjectW failed (gle={d}); PTY children will not be job-managed (may orphan)", .{@intFromEnum(windows.kernel32.GetLastError())});
            return;
        };
        var info: win_job.JOBOBJECT_EXTENDED_LIMIT_INFORMATION = .{};
        info.BasicLimitInformation.LimitFlags = win_job.JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
        if (win_job.SetInformationJobObject(
            h,
            win_job.JobObjectExtendedLimitInformation,
            &info,
            @sizeOf(win_job.JOBOBJECT_EXTENDED_LIMIT_INFORMATION),
        ) == 0) {
            log.warn("SetInformationJobObject(KILL_ON_JOB_CLOSE) failed (gle={d}); PTY children will not be job-managed (may orphan)", .{@intFromEnum(windows.kernel32.GetLastError())});
            windows.CloseHandle(h);
            return;
        }
        // Hold the handle for the process lifetime — do NOT close it.
        handle = h;
        // Before the first assignment, so the shell's own NEW_PROCESS packet
        // is among the ones delivered (T3239).
        QosWatch.start(h);
    }

    /// Create the job under the NAME the app's startup escape probes (T902), or
    /// null to fall back to an anonymous job.
    ///
    /// The name is what lets an app launched inside a pane ask
    /// `IsProcessInJob(self, this job)` EXACTLY, instead of inferring membership
    /// from first-job flags that a nested job hides and from `$GHOZTTY_PANE_ID`
    /// lineage that a launch from another terminal does not have.
    ///
    /// **An existing name is never adopted.** `CreateJobObjectW` with a name
    /// that already exists OPENS the existing job and reports
    /// `ERROR_ALREADY_EXISTS`, which would put THIS agent's shells into ANOTHER
    /// agent's kill domain: that agent's death would then kill panes it never
    /// hosted, which is a worse failure than the blind spot the name closes.
    /// The lineage in the name (`pty_job_name.compose`) is the same identity the
    /// single-instance guard enforces one-agent-per, so this should be
    /// unreachable — and it is handled anyway, by falling back to an anonymous
    /// job. The app then finds no membership and keeps the T675 heuristic, which
    /// is exactly the behavior of an agent too old to expose a name at all.
    fn createNamed() ?windows.HANDLE {
        var name_buf: [pty_job_name.max_len]u8 = undefined;
        var sfx_buf: [agent_lineage.max_len]u8 = undefined;
        const name = pty_job_name.compose(
            &name_buf,
            @import("agent_build_options").is_debug,
            agent_lineage.fromEnv(&sfx_buf),
        ) catch return null;

        var w_buf: [pty_job_name.max_len + 1]u16 = undefined;
        const n = std.unicode.utf8ToUtf16Le(&w_buf, name) catch return null;
        w_buf[n] = 0;

        const h = win_job.CreateJobObjectW(null, @ptrCast(w_buf[0..n :0].ptr)) orelse {
            log.warn(
                "CreateJobObjectW('{s}') failed (gle={d}); falling back to an anonymous PTY job (the app's startup escape falls back to its heuristic)",
                .{ name, @intFromEnum(windows.kernel32.GetLastError()) },
            );
            return null;
        };
        if (windows.kernel32.GetLastError() == .ALREADY_EXISTS) {
            log.warn(
                "PTY job name '{s}' already exists - another agent owns it; using an anonymous job rather than joining its kill domain",
                .{name},
            );
            windows.CloseHandle(h);
            return null;
        }
        log.info("PTY job created as '{s}'", .{name});
        return h;
    }

    /// Get the (lazily-created) job handle, or null if creation failed.
    fn get() ?windows.HANDLE {
        once.call();
        return handle;
    }

    /// Assign a freshly-spawned PTY child to the kill-on-close job. Best-effort:
    /// on failure we LOG and continue (the child just isn't job-managed). Called
    /// ONLY for per-session PTY shells — never for `proc_spawn` detached procs.
    fn assign(hProcess: windows.HANDLE) void {
        const h = get() orelse return; // job unavailable: fall back, no crash
        if (win_job.AssignProcessToJobObject(h, hProcess) == 0) {
            log.warn("AssignProcessToJobObject failed (gle={d}); this PTY child may orphan if the agent is killed", .{@intFromEnum(windows.kernel32.GetLastError())});
        }
    }
} else struct {};

/// The GUI-free command type used to fork+exec the shell on the pty slave.
const Command = CommandCore.DefaultCommand;

/// Scratch read size for the master-fd reader loop.
const read_buf_size: usize = 64 * 1024;

/// Most input a child may have queued (accepted from the viewer but not yet
/// written to its pty) before more is dropped. Input only backs up when the
/// program in the pane is not reading its terminal at all; past this point
/// nothing it eventually reads would be meaningful anyway, and an unbounded
/// queue would be memory the user can grow by pasting into a stuck pane.
const max_input_backlog: usize = 4 * 1024 * 1024;

/// A pty-backed child process. Heap-allocated and owned by the `PtySpawner`; freed
/// in `terminate` (idempotent). Implements the `session.Child` vtable.
pub const PtyChild = struct {
    alloc: Allocator,

    pty: Pty,
    cmd: Command,
    /// On POSIX this is the child pid; on Windows `posix.pid_t == windows.HANDLE`,
    /// so this holds the child's process HANDLE (what `CommandCore.startWindows`
    /// stores in `cmd.pid`) — used directly by `TerminateProcess`.
    pid: posix.pid_t,

    /// The owning data channel + output sink, published by `attach` after the
    /// session is registered (the reader thread waits on this before delivering).
    sink_ctx: ?*anyopaque = null,
    sink: ?*const fn (sink_ctx: *anyopaque, channel: u128, bytes: []const u8) void = null,
    channel: u128 = 0,
    attached: std.Thread.ResetEvent = .{},
    /// Largest batch the flood coalescer (T3236) may hand the sink in one
    /// delivery. A sink that buffers into a bounded ring must cap this well
    /// under the ring: one batch bigger than the ring overwrites its own head
    /// before anybody can take it (the holder sets it from `--replay-bytes`).
    /// Set before `attach`; the reader reads it only after `attached` fires.
    max_batch: usize = read_coalesce.target_bytes,
    /// Batches that GREW while the flood coalescer held them back. Zero for
    /// ever if the read loop stops coalescing, however the threads are
    /// scheduled, which is what makes it testable on a loaded box (T4638).
    held_batches: std.atomic.Value(usize) = .init(0),

    /// The master-fd reader thread.
    reader: ?std.Thread = null,

    /// Lifecycle flags, guarded by `mutex`.
    mutex: std.Thread.Mutex = .{},
    reaped: bool = false,
    exit_code: ?i64 = null,
    /// Windows exit gate (T3360; the T3383 rule, `termio/conpty_exit_gate.zig`).
    /// conhost paints a fast child's last screen ~50-100 ms AFTER the process
    /// handle signals, so reporting the exit at once let the holder frame EXIT
    /// ahead of that paint: a `-e` pane lost its final output (`[split word`
    /// with no `s]`, or nothing at all) above the "Process exited" line.
    /// `read_activity` / `read_painted` are written by the reader thread;
    /// `exit_seen_ms` / `exit_quiet_*` belong to `tryWait` under `mutex`.
    read_activity: std.atomic.Value(u64) = .init(0),
    read_painted: std.atomic.Value(bool) = .init(false),
    exit_seen_ms: ?i64 = null,
    exit_quiet_snapshot: u64 = 0,
    exit_quiet_since_ms: i64 = 0,
    /// Set once `terminate` has run; makes it idempotent and tells the reader to
    /// stop (it also unblocks on master EOF when the slave side is gone).
    closed: bool = false,

    /// Viewer input waiting to be written to the pty, and the thread that
    /// writes it (both platforms since T1800; see `writeFn`). A pty write BLOCKS once the program in the pane stops
    /// reading its terminal and the line discipline's input queue is full — a
    /// TUI busy computing, a script that never reads stdin, a stopped job. The
    /// write used to happen on the connection's ONE data-reader thread, so a
    /// single such pane froze typing in EVERY pane on the connection (for the
    /// local agent: every window) until it drained. Measured: a pane running
    /// `sleep` after a TUI, plus the terminal's own replies to that TUI's
    /// queries, wedged all input indefinitely. Now `writeFn` only queues, and
    /// each child's writer blocks on its own pty alone. Guarded by
    /// `input_mutex`; `input_cond` wakes the writer.
    input: std.ArrayListUnmanaged(u8) = .empty,
    input_head: usize = 0,
    input_mutex: std.Thread.Mutex = .{},
    input_cond: std.Thread.Condition = .{},
    input_stop: bool = false,
    /// Input dropped past `max_input_backlog` (diagnostics; logged once).
    input_dropped: usize = 0,
    writer: ?std.Thread = null,

    /// Build a `session.Child` handle over this struct.
    pub fn child(self: *PtyChild) session.Child {
        return .{ .ctx = self, .vtable = &vtable };
    }

    const vtable: session.Child.VTable = .{
        .attach = attachFn,
        .write = writeFn,
        .resize = resizeFn,
        .signal = signalFn,
        .tryWait = tryWaitFn,
        .terminate = terminateFn,
        .queryCwd = queryCwdFn,
        .queryForegroundPid = queryForegroundPidFn,
        .queryForegroundCommand = queryForegroundCommandFn,
        .foregroundShellPid = foregroundShellPidFn,
    };

    // --- attach: publish channel + sink, start the reader ---------------------

    fn attachFn(
        ctx: *anyopaque,
        sink_ctx: *anyopaque,
        sink: *const fn (sink_ctx: *anyopaque, channel: u128, bytes: []const u8) void,
        channel: u128,
    ) void {
        const self: *PtyChild = @ptrCast(@alignCast(ctx));
        self.mutex.lock();
        self.sink_ctx = sink_ctx;
        self.sink = sink;
        self.channel = channel;
        self.mutex.unlock();
        // Unblock (or, on first call, allow) the reader to deliver output.
        self.attached.set();
        // Start the reader exactly once.
        if (self.reader == null) {
            self.reader = std.Thread.spawn(thread_stack.config, readerLoop, .{self}) catch |err| blk: {
                log.warn("failed to spawn pty reader thread: {}", .{err});
                break :blk null;
            };
        }
    }

    /// Pump MASTER → sink until EOF (slave closed: child exited / pty torn down).
    fn readerLoop(self: *PtyChild) void {
        // Wait until the channel/sink are published so we never route output to a
        // zero channel. (attach() always fires before any output is meaningful.)
        self.attached.wait();
        var buf: [read_buf_size]u8 = undefined;
        // T1465: the SOURCE leg, split in two. `holder_read` (pty_host's sink
        // meter) counts what leaves this loop, and its `io_ms_per_s` is 0
        // because a sink cannot see the read that produced it - so a loop that
        // is BLOCKED waiting for the shell and a loop whose own per-chunk work
        // is expensive look identical from there. These two brackets tell them
        // apart: `child_read` is time inside `ReadFile`, `child_sink` is time
        // inside the sink, and they sum to the second.
        var read_meter: relay_perf.Meter = .init("child_read");
        var sink_meter: relay_perf.Meter = .init("child_sink");
        // Flood coalescing (T3236): the same policy and high-resolution timer
        // the local pane reader uses (T3060, `termio/read_coalesce.zig`). No
        // timer ⇒ no wait short enough to hold a batch back, so every read is
        // delivered as it comes, exactly as before.
        const coalesce_timer: ?windows.HANDLE = if (is_windows) internal_os.windows.exp.kernel32.CreateWaitableTimerExW(
            null,
            null,
            internal_os.windows.exp.CREATE_WAITABLE_TIMER_HIGH_RESOLUTION,
            internal_os.windows.exp.TIMER_ALL_ACCESS,
        ) else null;
        defer if (is_windows) {
            if (coalesce_timer) |t| windows.CloseHandle(t);
        };
        while (true) {
            const read_t = read_meter.start();
            const n = if (is_windows) blk: {
                // Windows: ConPTY output side. `ReadFile(out_pipe)` blocks until
                // bytes arrive and returns 0 (with BROKEN_PIPE) once the ConPTY
                // tears down after the child exits / `ClosePseudoConsole` runs —
                // that is our EOF (mirrors `conpty_smoke.zig`'s reader).
                // Every delivery is bounded by `max_batch`, the blocking read
                // included: after a coalesce wait conhost may already have more
                // than a batch pending, and an uncapped read would take it all.
                const cap: usize = @max(@min(self.max_batch, buf.len), 1);
                const blocked_from = std.time.Instant.now() catch null;
                var read: windows.DWORD = 0;
                if (windows.kernel32.ReadFile(self.pty.out_pipe, &buf, @intCast(cap), &read, null) == 0)
                    break :blk 0;
                if (read == 0) break :blk 0;
                read_meter.frame(read);

                // A bare top-up here buys nothing (T1465: the pipe is empty
                // every time the loop comes back, because this reader is faster
                // than conhost). What does pay is WAITING (T3236): under a flood
                // conhost writes one ~113-byte line at a time, and every one of
                // them used to cross the holder, the agent and the app as its own
                // message - ~23,800 a second, each paying a kernel wait/wake and
                // a pipe write per hop, which was ~90% of the agent family's CPU
                // (T3159). When the blocking read barely blocked, the shell is
                // streaming, so let conhost fill the pipe for up to ~1 ms (or
                // 16 KiB) and send it as one message. A keystroke echo waited for
                // the user, so it goes out at once.
                const filled = coalesceWindows(self.pty.out_pipe, buf[0..cap], read, blocked_from, coalesce_timer, &read_meter);
                if (filled > read) _ = self.held_batches.fetchAdd(1, .monotonic);
                break :blk filled;
            } else posix.read(self.pty.master, &buf) catch |err| switch (err) {
                // On Linux a pty master read after the slave hangs up yields EIO;
                // treat it as EOF rather than an error.
                error.InputOutput => 0,
                error.WouldBlock => continue,
                else => 0,
            };
            read_meter.stop(read_t);
            if (n == 0) break; // EOF: child gone
            // Feed the exit gate BEFORE the sink runs (T3360): a batch counted
            // here restarts the gate's quiet tick, so the exit cannot be
            // reported while these bytes are still on their way to the ring.
            if (is_windows) {
                if (!self.read_painted.load(.monotonic) and conpty_exit_gate.isPaint(buf[0..n]))
                    self.read_painted.store(true, .release);
                _ = self.read_activity.fetchAdd(n, .release);
            }
            read_meter.wake();
            self.mutex.lock();
            const sink = self.sink;
            const sink_ctx = self.sink_ctx;
            const channel = self.channel;
            self.mutex.unlock();
            const sink_t = sink_meter.start();
            if (sink) |f| f(sink_ctx.?, channel, buf[0..n]);
            sink_meter.stop(sink_t);
            sink_meter.wake();
            sink_meter.frame(n);
            read_meter.report();
            sink_meter.report();
        }
        // After EOF the child has (almost certainly) exited; surface it so the next
        // tryWait reaps and the EXIT/tombstone path fires. A final zero-length sink
        // call nudges the server to reap-check.
        //
        // EOF arrives when the child's last slave fd closes, which the kernel
        // does part-way through exit — before the process is a zombie `waitpid`
        // can collect. A nudge sent straight away usually finds it "still
        // running", so give the exit a moment to land first (bounded: a child
        // that closed its terminal and kept running is left to the store's
        // periodic sweep, `SessionStore.reapExited`).
        if (!is_windows) self.awaitReapable(500 * std.time.ns_per_ms);
        self.mutex.lock();
        const sink = self.sink;
        const sink_ctx = self.sink_ctx;
        const channel = self.channel;
        self.mutex.unlock();
        if (sink) |f| f(sink_ctx.?, channel, &.{});
    }

    /// Hold a flood's first read back while conhost keeps writing (T3236; the
    /// policy is `termio/read_coalesce.zig`, shared with the local pane reader).
    /// Returns the new fill of `buf`. Any timer/peek/read failure just stops
    /// waiting and delivers what is already in hand: a real pipe error repeats
    /// on the next blocking read, which is where EOF is decided.
    fn coalesceWindows(
        pipe: windows.HANDLE,
        buf: []u8,
        first: usize,
        blocked_from: ?std.time.Instant,
        timer: ?windows.HANDLE,
        meter: *relay_perf.Meter,
    ) usize {
        if (comptime !is_windows) unreachable;
        var filled = first;
        const t = timer orelse return filled;
        const start = blocked_from orelse return filled;
        const end = std.time.Instant.now() catch return filled;
        if (!read_coalesce.shouldWait(filled, end.since(start))) return filled;
        const k32 = internal_os.windows.exp.kernel32;
        while (filled < read_coalesce.target_bytes and filled < buf.len) {
            const now = std.time.Instant.now() catch break;
            const wait_ns = read_coalesce.nextWait(now.since(end)) orelse break;
            // Negative due time = relative, in 100 ns units.
            const due: i64 = -@as(i64, @intCast(@max(wait_ns / 100, 1)));
            if (k32.SetWaitableTimer(t, &due, 0, null, null, windows.FALSE) == 0) break;
            if (windows.kernel32.WaitForSingleObject(t, windows.INFINITE) != windows.WAIT_OBJECT_0) break;
            // Take everything conhost wrote meanwhile, without blocking.
            while (filled < buf.len) {
                var avail: windows.DWORD = 0;
                if (k32.PeekNamedPipe(pipe, null, 0, null, &avail, null) == 0) return filled;
                if (avail == 0) break;
                var m: windows.DWORD = 0;
                const want: windows.DWORD = @intCast(@min(buf.len - filled, avail));
                if (windows.kernel32.ReadFile(pipe, buf[filled..].ptr, want, &m, null) == 0) return filled;
                if (m == 0) return filled;
                meter.frame(m);
                filled += m;
            }
        }
        return filled;
    }

    /// Poll `tryWait` until the child is reaped or `timeout_ns` passes. Returns
    /// at once when `terminate` is under way: it SIGKILLs and reaps on its own,
    /// and is waiting to join this thread.
    fn awaitReapable(self: *PtyChild, timeout_ns: u64) void {
        const step_ns: u64 = 2 * std.time.ns_per_ms;
        var waited: u64 = 0;
        while (waited < timeout_ns) : (waited += step_ns) {
            self.mutex.lock();
            const closed = self.closed;
            self.mutex.unlock();
            if (closed) return;
            if (tryWaitFn(self) != null) return;
            std.Thread.sleep(step_ns);
        }
    }

    // --- write: client keystrokes → master ------------------------------------

    /// One blocking write to the pty's input side; returns the count written.
    /// Windows feeds the ConPTY input pipe — `WriteFile(in_pipe)` is the
    /// smoke-proven input path (`conpty_smoke.zig`).
    fn rawWrite(self: *PtyChild, bytes: []const u8) !usize {
        if (is_windows) {
            var written: windows.DWORD = 0;
            if (windows.kernel32.WriteFile(self.pty.in_pipe, bytes.ptr, @intCast(bytes.len), &written, null) == 0)
                return error.BrokenPipe;
            return @intCast(written);
        }
        return posix.write(self.pty.master, bytes);
    }

    fn writeFn(ctx: *anyopaque, bytes: []const u8) anyerror!usize {
        const self: *PtyChild = @ptrCast(@alignCast(ctx));
        // Queue for this child's own writer thread (see `input`). Never blocks
        // the caller — the connection's data reader, shared by every pane.
        //
        // Windows too (T1800): a ConPTY input write does not wedge outright
        // the way a full pty line discipline does, but conhost drains it at
        // about 1.7 MB/s whether or not the program is reading — measured, an
        // 8 MiB paste held the writer for 4.9 s — and before this that whole
        // time was the shared thread's, so one big paste froze typing in every
        // other pane. The holder arm inherits this: `pty_host` writes through
        // a PtyChild.
        if (bytes.len == 0) return 0;
        self.input_mutex.lock();
        defer self.input_mutex.unlock();
        if (self.input_stop) return error.BrokenPipe;
        if (self.writer == null) {
            self.writer = std.Thread.spawn(thread_stack.config, writerLoop, .{self}) catch |err| {
                // No thread: fall back to the old direct (blocking) write rather
                // than losing the keystroke.
                log.warn("failed to spawn pty writer thread: {}; writing inline", .{err});
                self.input_mutex.unlock();
                defer self.input_mutex.lock();
                return self.rawWrite(bytes);
            };
        }
        const queued = self.input.items.len - self.input_head;
        const take = @min(bytes.len, max_input_backlog -| queued);
        if (take < bytes.len) {
            if (self.input_dropped == 0) log.warn(
                "pty input backlog full ({d} bytes queued; the program in this pane is not reading its terminal); dropping input",
                .{queued},
            );
            self.input_dropped += bytes.len - take;
        }
        if (take > 0) {
            self.input.appendSlice(self.alloc, bytes[0..take]) catch return error.OutOfMemory;
            self.input_cond.signal();
        }
        // Report everything accepted: dropped input is gone by design, and a
        // short count would only make `Child.writeAll` spin on a full queue.
        return bytes.len;
    }

    /// Drain `input` into the pty, blocking only this child. Exits when
    /// `terminate` sets `input_stop` (after the pty is torn down, a write in
    /// flight fails — EIO on POSIX, BROKEN_PIPE once `closeConsole` has closed
    /// the input pipe's last read end on Windows — instead of blocking forever).
    fn writerLoop(self: *PtyChild) void {
        var chunk: [16 * 1024]u8 = undefined;
        while (true) {
            self.input_mutex.lock();
            while (self.input.items.len == self.input_head and !self.input_stop) {
                self.input_cond.wait(&self.input_mutex);
            }
            if (self.input_stop) {
                self.input_mutex.unlock();
                return;
            }
            const pending = self.input.items[self.input_head..];
            const n = @min(pending.len, chunk.len);
            @memcpy(chunk[0..n], pending[0..n]);
            self.input_mutex.unlock();

            var off: usize = 0;
            while (off < n) {
                const w = self.rawWrite(chunk[off..n]) catch |err| {
                    // The pty is gone (child exited / torn down): nothing more
                    // can be delivered. Park until terminate stops us.
                    log.debug("pty input write failed: {}", .{err});
                    self.input_mutex.lock();
                    self.input.clearRetainingCapacity();
                    self.input_head = 0;
                    while (!self.input_stop) self.input_cond.wait(&self.input_mutex);
                    self.input_mutex.unlock();
                    return;
                };
                if (w == 0) break;
                off += w;
            }

            self.input_mutex.lock();
            self.input_head += n;
            if (self.input_head == self.input.items.len) {
                self.input.clearRetainingCapacity();
                self.input_head = 0;
                // A one-off huge paste should not pin its buffer for the pane's life.
                if (self.input.capacity > 1024 * 1024) self.input.clearAndFree(self.alloc);
            }
            self.input_mutex.unlock();
        }
    }

    // --- resize: TIOCSWINSZ ----------------------------------------------------

    fn resizeFn(ctx: *anyopaque, rows: u16, cols: u16, px_w: u16, px_h: u16) anyerror!void {
        const self: *PtyChild = @ptrCast(@alignCast(ctx));
        try self.pty.setSize(.{
            .ws_row = rows,
            .ws_col = cols,
            .ws_xpixel = px_w,
            .ws_ypixel = px_h,
        });
    }

    // --- signal: kill the child's process group --------------------------------

    fn signalFn(ctx: *anyopaque, name: []const u8) anyerror!void {
        const self: *PtyChild = @ptrCast(@alignCast(ctx));

        // Windows has no POSIX signals. Map the names we care about onto the
        // ConPTY-friendly equivalents (see `spike/FINDINGS.md` §5):
        //   - INT / QUIT / TSTP / "Ctrl-C" intent → write 0x03 (ETX) to the ConPTY
        //     input pipe. This is the robust, smoke-proven interrupt path: the
        //     ConPTY delivers it to the foreground child as a console Ctrl-C. We do
        //     NOT use `GenerateConsoleCtrlEvent` because the agent's child is not
        //     spawned into its own console process group here, so 0x03-on-input is
        //     the simplest correct path.
        //   - KILL / TERM / HUP → hard `TerminateProcess(hProcess, 1)`. Windows has
        //     no catchable TERM-vs-KILL distinction for a non-cooperating child, so
        //     both escalate to an unconditional terminate (exit code 1).
        //   - Anything else (CONT, USR1/2, WINCH, ...) → ignored (no analogue).
        if (is_windows) {
            if (eqlAny(name, &.{ "INT", "QUIT", "TSTP" })) {
                var written: windows.DWORD = 0;
                const etx = [_]u8{0x03};
                if (windows.kernel32.WriteFile(self.pty.in_pipe, &etx, 1, &written, null) == 0)
                    log.warn("windows interrupt (0x03) write failed", .{});
                return;
            }
            if (eqlAny(name, &.{ "KILL", "TERM", "HUP" })) {
                if (windows.kernel32.TerminateProcess(self.pid, 1) == 0)
                    log.warn("TerminateProcess failed", .{});
                return;
            }
            return; // no ConPTY analogue — drop silently (untrusted input, §15 M3)
        }

        const sig = sigFromName(name) orelse return;
        // The child is its own session/process-group leader (pty.childPreExec calls
        // setsid), so its pgid == pid. Signal the whole group with kill(-pid). If
        // the group lookup fails (e.g. the child hasn't finished setsid yet, or the
        // group is already gone), fall back to signaling the pid directly so an
        // interactive ^C / kill is never silently dropped.
        posix.kill(-self.pid, sig) catch {
            posix.kill(self.pid, sig) catch |err| {
                log.warn("kill({d}, {d}) failed: {}", .{ self.pid, sig, err });
            };
        };
    }

    // --- tryWait: non-blocking reap -------------------------------------------

    fn tryWaitFn(ctx: *anyopaque) ?i64 {
        const self: *PtyChild = @ptrCast(@alignCast(ctx));
        self.mutex.lock();
        defer self.mutex.unlock();
        if (self.reaped) return self.exit_code;

        if (is_windows) {
            // Non-blocking reap on Windows: poll the process HANDLE with a zero
            // timeout (we must NOT use `CommandCore.wait` here — it blocks on
            // `WaitForSingleObject(INFINITE)`). WAIT_OBJECT_0 means the process is
            // signalled (exited); WAIT_TIMEOUT means still running.
            const status = windows.kernel32.WaitForSingleObject(self.pid, 0);
            if (status != windows.WAIT_OBJECT_0) return null; // still running
            // Exited - but hold the answer until conhost has painted the last
            // screen and gone quiet, bounded at 1 s (T3360, the agent side of
            // T3383). "Still running" a little longer is the whole cost: every
            // caller polls, and terminating an exited process is a no-op.
            const now = std.time.milliTimestamp();
            const activity = self.read_activity.load(.acquire);
            if (self.exit_seen_ms == null) {
                self.exit_seen_ms = now;
                self.exit_quiet_snapshot = activity;
                self.exit_quiet_since_ms = now;
            } else if (activity != self.exit_quiet_snapshot) {
                self.exit_quiet_snapshot = activity;
                self.exit_quiet_since_ms = now;
            }
            if (!conpty_exit_gate.shouldFireAt(
                now,
                self.exit_seen_ms.?,
                self.exit_quiet_since_ms,
                self.read_painted.load(.acquire),
            )) return null;
            var exit_code: windows.DWORD = 0;
            if (windows.kernel32.GetExitCodeProcess(self.pid, &exit_code) == 0)
                return null;
            const code: i64 = @intCast(exit_code);
            self.reaped = true;
            self.exit_code = code;
            return code;
        }

        // A genuinely non-blocking reap: `waitpid(WNOHANG)` returns pid 0 when the
        // child has no status yet (we must NOT use `CommandCore.wait(false)` here —
        // it busy-LOOPS until a status is available, which would block this poll).
        const res = posix.waitpid(self.pid, std.c.W.NOHANG);
        if (res.pid == 0) return null; // still running
        const exit = CommandCore.Exit.init(res.status);
        const code: i64 = switch (exit) {
            .Exited => |c| @intCast(c),
            .Signal => |s| @intCast(128 + @as(i64, s)),
            .Stopped => |s| @intCast(128 + @as(i64, s)),
            .Unknown => |s| @intCast(s),
        };
        self.reaped = true;
        self.exit_code = code;
        return code;
    }

    // --- queryCwd: read the child's CURRENT working directory from the OS -------

    /// Ask the OS for the child shell's *current* working directory. This is the
    /// on-demand cwd query the client uses at split/tab time so a new remote pane
    /// inherits the parent's cwd. It reads the CHILD process's actual cwd (not any
    /// OSC-7 hint), so it works even for shells that never emit OSC 7 (cmd.exe).
    ///
    /// Returns a fresh `alloc`-owned UTF-8 slice, or null on any failure (child
    /// gone, syscall error, malformed data). Never crashes on a hostile/buggy
    /// child — all reads are bounds-checked.
    fn queryCwdFn(ctx: *anyopaque, alloc: Allocator) ?[]u8 {
        const self: *PtyChild = @ptrCast(@alignCast(ctx));

        // If we've already reaped the child there's nothing to query.
        self.mutex.lock();
        const dead = self.reaped or self.closed;
        self.mutex.unlock();
        if (dead) return null;

        return switch (builtin.os.tag) {
            .macos => queryCwdMacos(self.pid, alloc),
            .linux => queryCwdLinux(self.pid, alloc),
            .windows => queryCwdWindows(self.pid, alloc),
            else => null,
        };
    }

    /// The pty's CURRENT foreground pid: `tcgetpgrp` on the master fd (the same
    /// call local Exec's `PosixPty.getProcessInfo(.foreground_pid)` makes), so a
    /// viewer's `getProcessInfo` tracks the running program live (wp3). Windows:
    /// null — ConPTY has no foreground process group, matching `WindowsPty`.
    /// A single non-blocking syscall, per the vtable contract (called under the
    /// store mutex so the child can't be freed mid-query).
    fn queryForegroundPidFn(ctx: *anyopaque) ?i64 {
        if (is_windows) return null;
        const self: *PtyChild = @ptrCast(@alignCast(ctx));
        self.mutex.lock();
        const dead = self.reaped or self.closed;
        self.mutex.unlock();
        if (dead) return null;

        // Same per-OS arms as `PosixPty.getProcessInfo(.foreground_pid)`.
        switch (builtin.os.tag) {
            .linux => {
                const linux = std.os.linux;
                var pgrp: i32 = undefined;
                const rc = linux.tcgetpgrp(self.pty.master, &pgrp);
                switch (linux.E.init(rc)) {
                    .SUCCESS => return @intCast(pgrp),
                    else => return null,
                }
            },
            else => {
                const c = @import("pty-c");
                const rc = c.tcgetpgrp(self.pty.master);
                if (rc < 0) return null;
                return @intCast(rc);
            },
        }
    }

    /// The command line of the FOREGROUND program running in front of the
    /// shell (T429) — see `session.Child.VTable.queryForegroundCommand` for the
    /// tri-state contract. Called on the store's slow tick OUTSIDE the store
    /// lock (this is a process-table walk, not a cheap syscall).
    ///
    ///   - Windows: ConPTY has no foreground process group, so "foreground" is
    ///     the most recently created direct child of the shell process
    ///     (`foreground.queryWindows`), read via its PEB.
    ///   - POSIX: `tcgetpgrp` names the foreground group leader; the shell
    ///     itself in front means an idle prompt (`.none`). Linux reads the
    ///     leader's `/proc/<pid>/cmdline`; macOS has no procfs and its arm is
    ///     deferred (seat: mac follow-up) — null keeps today's behavior.
    fn queryForegroundCommandFn(ctx: *anyopaque, alloc: Allocator) ?session.ForegroundCommand {
        const self: *PtyChild = @ptrCast(@alignCast(ctx));
        self.mutex.lock();
        const dead = self.reaped or self.closed;
        self.mutex.unlock();
        if (dead) return null;

        if (is_windows) {
            const pid = win_job.GetProcessId(self.pid);
            if (pid == 0) return null;
            return switch (foreground.queryWindows(alloc, pid) orelse return null) {
                .none => .none,
                .cmd => |c| .{ .cmd = c },
            };
        } else {
            const fg = queryForegroundPidFn(ctx) orelse return null;
            if (fg == @as(i64, @intCast(self.pid))) return .none;
            return switch (builtin.os.tag) {
                .linux => if (foreground.cmdlineLinux(alloc, fg)) |c|
                    .{ .cmd = c }
                else
                    null,
                else => null,
            };
        }
    }

    /// Windows: the shell pid the store's shared foreground snapshot answers
    /// for (T3023). POSIX answers through `tcgetpgrp` instead, so null there.
    fn foregroundShellPidFn(ctx: *anyopaque) ?u32 {
        if (!is_windows) return null;
        const self: *PtyChild = @ptrCast(@alignCast(ctx));
        self.mutex.lock();
        const dead = self.reaped or self.closed;
        self.mutex.unlock();
        if (dead) return null;
        const pid = win_job.GetProcessId(self.pid);
        return if (pid == 0) null else pid;
    }

    // --- terminate: SIGKILL + reap + join + free -------------------------------

    fn terminateFn(ctx: *anyopaque) void {
        const self: *PtyChild = @ptrCast(@alignCast(ctx));
        self.mutex.lock();
        if (self.closed) {
            self.mutex.unlock();
            return;
        }
        self.closed = true;
        const already_reaped = self.reaped;
        self.mutex.unlock();

        // Hard kill the child if it hasn't already exited.
        //   - POSIX: SIGKILL the whole process group (`-pid`), uncatchable.
        //   - Windows: `TerminateProcess(hProcess, 1)` — there is no process-group
        //     analogue here, so we terminate the ConPTY's root child directly.
        if (!already_reaped) {
            if (is_windows) {
                _ = windows.kernel32.TerminateProcess(self.pid, 1);
            } else {
                posix.kill(-self.pid, posix.SIG.KILL) catch {};
            }
        }

        // Tear down the pty BEFORE joining the reader (the smoke-proven ordering):
        //   - POSIX: closing the master fd hangs up the slave and EOFs the reader's
        //     `read`, so `pty.deinit` up front is correct.
        //   - Windows (T89b): must NOT call `pty.deinit` here — its
        //     `CloseHandle(out_pipe)` comes before `ClosePseudoConsole`, and
        //     CloseHandle on a SYNCHRONOUS handle with the reader's ReadFile
        //     in flight blocks until that read completes: terminate deadlocked
        //     forever against its own reader. Instead `closeConsole` closes
        //     our write-side dup + the pseudoconsole (conhost exits, the last
        //     write end goes away, the blocked ReadFile completes with
        //     BROKEN_PIPE = EOF), the join below reaps the reader, and
        //     `deinitAfterReader` frees the now-quiescent handles.
        // Stop the input writer BEFORE the pty goes away: a writer waiting for
        // input wakes and exits; one blocked mid-write is released by the hangup
        // below (its write fails), then sees the flag.
        self.input_mutex.lock();
        self.input_stop = true;
        self.input_cond.signal();
        self.input_mutex.unlock();

        if (is_windows) {
            self.pty.closeConsole();
        } else {
            self.pty.deinit();
        }

        // Join the reader (now unblocked by EOF). Ensure it was at least allowed to
        // run (attach may never have fired for an instantly-failed session).
        self.attached.set();
        if (self.reader) |t| {
            t.join();
            self.reader = null;
        }
        if (self.writer) |t| {
            t.join();
            self.writer = null;
        }
        self.input.deinit(self.alloc);

        if (is_windows) self.pty.deinitAfterReader();

        // Reap the child to avoid a zombie (best-effort; ignore if already reaped).
        self.mutex.lock();
        const need_reap = !self.reaped;
        self.mutex.unlock();
        if (need_reap) _ = self.cmd.wait(true) catch {};

        // Windows: `pid` is the shell's process HANDLE (CommandCore keeps
        // hProcess and closes only hThread), and this is its last use - the
        // reader and writer are joined, and `self` is freed below. Without this
        // every ended session left one handle plus a retained kernel process
        // object in the agent for its whole life (T3030).
        if (is_windows) windows.CloseHandle(self.pid);

        self.alloc.destroy(self);
    }
};

/// True if `name` case-insensitively equals any entry in `set`. Used by the
/// Windows SIGNAL arm to group POSIX signal names onto ConPTY actions.
fn eqlAny(name: []const u8, set: []const []const u8) bool {
    for (set) |s| if (std.ascii.eqlIgnoreCase(name, s)) return true;
    return false;
}

/// Map a POSIX signal NAME (no "SIG" prefix, e.g. "INT", "TERM") to its number.
/// Unknown names → null (ignored, never a crash — untrusted input, §15 M3).
fn sigFromName(name: []const u8) ?u8 {
    const S = posix.SIG;
    const table = .{
        .{ "HUP", S.HUP },   .{ "INT", S.INT },     .{ "QUIT", S.QUIT },
        .{ "KILL", S.KILL }, .{ "TERM", S.TERM },   .{ "USR1", S.USR1 },
        .{ "USR2", S.USR2 }, .{ "STOP", S.STOP },   .{ "CONT", S.CONT },
        .{ "TSTP", S.TSTP }, .{ "WINCH", S.WINCH },
    };
    inline for (table) |entry| {
        if (std.ascii.eqlIgnoreCase(name, entry[0])) return @intCast(entry[1]);
    }
    return null;
}

// -----------------------------------------------------------------------------
// Per-OS cwd query (on-demand split-cwd inheritance, WP4)
// -----------------------------------------------------------------------------
//
// Each helper reads the CHILD process's *current* working directory directly
// from the OS — independent of any OSC-7 hint — so cwd inheritance works even
// for shells that never report their cwd (e.g. cmd.exe). All return a fresh
// `alloc`-owned UTF-8 slice or null; none ever crash on bad data.

/// macOS: `proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size)` →
/// `info.pvi_cdir.vip_path` (a NUL-terminated absolute path).
fn queryCwdMacos(pid: posix.pid_t, alloc: Allocator) ?[]u8 {
    if (builtin.os.tag != .macos) return null;
    const PROC_PIDVNODEPATHINFO: c_int = 9;

    // Mirror the libproc structs exactly (C ABI). We only read `pvi_cdir.vip_path`,
    // but the whole struct must be laid out correctly so the field lands at the
    // right offset; declaring them `extern struct` lets Zig compute C offsets.
    const MAXPATHLEN = 1024;
    const fsid_t = extern struct { val: [2]i32 };
    const vinfo_stat = extern struct {
        vst_dev: u32,
        vst_mode: u16,
        vst_nlink: u16,
        vst_ino: u64,
        vst_uid: u32,
        vst_gid: u32,
        vst_atime: i64,
        vst_atimensec: i64,
        vst_mtime: i64,
        vst_mtimensec: i64,
        vst_ctime: i64,
        vst_ctimensec: i64,
        vst_birthtime: i64,
        vst_birthtimensec: i64,
        vst_size: i64,
        vst_blocks: i64,
        vst_blksize: i32,
        vst_flags: u32,
        vst_gen: u32,
        vst_rdev: u32,
        vst_qspare: [2]i64,
    };
    const vnode_info = extern struct {
        vi_stat: vinfo_stat,
        vi_type: c_int,
        vi_pad: c_int,
        vi_fsid: fsid_t,
    };
    const vnode_info_path = extern struct {
        vip_vi: vnode_info,
        vip_path: [MAXPATHLEN]u8,
    };
    const proc_vnodepathinfo = extern struct {
        pvi_cdir: vnode_info_path,
        pvi_rdir: vnode_info_path,
    };

    const proc_pidinfo = struct {
        extern "c" fn proc_pidinfo(
            pid: c_int,
            flavor: c_int,
            arg: u64,
            buffer: ?*anyopaque,
            buffersize: c_int,
        ) c_int;
    }.proc_pidinfo;

    var info: proc_vnodepathinfo = undefined;
    const want: c_int = @sizeOf(proc_vnodepathinfo);
    const got = proc_pidinfo(@intCast(pid), PROC_PIDVNODEPATHINFO, 0, &info, want);
    // A successful call returns the number of bytes written (== struct size).
    if (got < want) return null;
    const path = std.mem.sliceTo(&info.pvi_cdir.vip_path, 0);
    if (path.len == 0) return null;
    return alloc.dupe(u8, path) catch null;
}

/// Linux fallback: `readlink("/proc/<pid>/cwd")`.
fn queryCwdLinux(pid: posix.pid_t, alloc: Allocator) ?[]u8 {
    if (builtin.os.tag != .linux) return null;
    var path_buf: [64]u8 = undefined;
    const link = std.fmt.bufPrint(&path_buf, "/proc/{d}/cwd", .{pid}) catch return null;
    var out_buf: [std.fs.max_path_bytes]u8 = undefined;
    const target = posix.readlink(link, &out_buf) catch return null;
    if (target.len == 0) return null;
    return alloc.dupe(u8, target) catch null;
}

/// Windows: read the child's `PEB->ProcessParameters->CurrentDirectory.DosPath`.
/// `handle` here is the child's process HANDLE (POSIX `pid_t == windows.HANDLE`).
/// The PEB walk itself lives in `os/process_cwd.zig` (shared with the app's
/// T185 live-cwd fallback for `+list`/window-inherit).
fn queryCwdWindows(handle: posix.pid_t, alloc: Allocator) ?[]u8 {
    if (builtin.os.tag != .windows) return null;
    return internal_os.process_cwd.fromHandle(handle, alloc);
}

// -----------------------------------------------------------------------------
// PtySpawner — turns an OPEN into a pty-backed child (the real `server.Spawner`)
// -----------------------------------------------------------------------------

/// Pure default-shell selection, extracted from `PtySpawner.spawn` so the
/// precedence is unit-testable without a real pty spawn (see the test below):
///   - POSIX:   open_shell → env_shell ($SHELL) → login_shell (getpwuid) → /bin/sh
///   - Windows: open_shell → env_comspec (%COMSPEC%) → C:\Windows\System32\cmd.exe
/// Empty candidates are treated as absent. `login_shell` is the launchd-safe
/// fallback that fixes Bug 2: a LaunchAgent inherits no $SHELL, so without it a
/// bare `$SHELL → /bin/sh` chain silently drops sessions into /bin/sh.
fn resolveShellPath(
    open_shell: ?[]const u8,
    env_shell: ?[]const u8,
    env_comspec: ?[]const u8,
    login_shell: ?[]const u8,
) []const u8 {
    if (open_shell) |s| if (s.len > 0) return s;
    if (is_windows) {
        if (env_comspec) |s| if (s.len > 0) return s;
        return "C:\\Windows\\System32\\cmd.exe";
    }
    if (env_shell) |s| if (s.len > 0) return s;
    if (login_shell) |s| if (s.len > 0) return s;
    return "/bin/sh";
}

/// Whether `path` names a directory this process can open. The spawn's own
/// question, asked with the spawn's own privileges — an unreadable directory is
/// reported false, because `CreateProcessW`/`chdir` would fail on it too and a
/// "yes" here would just move the failure somewhere harder to see.
fn dirExists(path: []const u8) bool {
    if (path.len == 0) return false;
    var dir = std.fs.cwd().openDir(path, .{}) catch return false;
    dir.close();
    return true;
}

/// The OS process id to report for a spawned child, given the `posix.pid_t` the
/// spawn handed back.
///
/// On POSIX that value already IS the pid. On **Windows** `posix.pid_t` is the
/// process HANDLE, and a handle's integer value is not a pid in any process:
/// surfacing it made `+list --json`'s `pid`, `+sessions`' child pid and every
/// ancestry walk against a session-persistence pane answer with a number that
/// named nothing at all (T41 — the report read `shell pid 492` for a session
/// whose shell was not 492, and 492 was a low system pid).
///
/// Every arm that publishes a child pid goes through here so the two cannot
/// drift apart again: the in-process ConPTY child in `spawnFn` below, and the
/// per-session holder in `pty_host.zig`, which is the Windows DEFAULT and so
/// the one the user's `+sessions` output actually comes from.
///
/// A `GetProcessId` failure reports 0 — a value nothing mistakes for a live
/// process — and says so in the log.
pub fn reportedPid(child_pid: posix.pid_t) i64 {
    if (is_windows) {
        const id = win_job.GetProcessId(child_pid);
        if (id == 0) log.warn("GetProcessId failed for spawned child; reporting 0", .{});
        return @intCast(id);
    }
    return @intCast(child_pid);
}

/// Spawns a real pty-backed child per OPEN. The default shell is `$SHELL` (falling
/// back to `/bin/sh`), invoked login+interactive (`-lic <command>`) when the OPEN
/// carries a `command`, else just login+interactive (`-li`) for a plain shell —
/// mirroring the local CLI's shell convention.
pub const PtySpawner = struct {
    alloc: Allocator,
    /// Owns an EnvMap so child env (TERM + inherited) outlives the fork's arena.
    /// Kept for the spawner's lifetime; each child's `cmd.env` borrows it.
    env: *std.process.EnvMap,
    /// Whether the agent this spawner serves records its sessions
    /// (`--sessions-file`), which is what makes a holder that outlives it
    /// findable again (T1278; `pty_holder_child.wantedFor`). The daemon modes
    /// set it from their arguments; it defaults on so a spawner built anywhere
    /// else keeps the holder default it always had.
    recorded: bool = true,

    pub fn init(alloc: Allocator) !*PtySpawner {
        const self = try alloc.create(PtySpawner);
        errdefer alloc.destroy(self);
        const env = try alloc.create(std.process.EnvMap);
        errdefer alloc.destroy(env);
        env.* = std.process.getEnvMap(alloc) catch std.process.EnvMap.init(alloc);
        scrubAgentPrivateEnv(env);
        self.* = .{ .alloc = alloc, .env = env };
        return self;
    }

    /// Variables that configure THIS agent process and must not reach the
    /// shells it spawns. The guard/heartbeat overrides are the daemon's own
    /// identity: inherited by a pane, they made every `ghoztty-agent` started
    /// from that pane contend for the session agent's single-instance guard
    /// and write the session agent's heartbeat (see `single_instance.zig`
    /// §Takeover never crosses roles). The self-update opt-out likewise
    /// belongs to the daemon the app launched, not to a user's hand-run
    /// agent. `GHOSTTY_DEVICE_TOKEN` is a relay credential that a remote
    /// viewer's shell has no business reading.
    pub const agent_private_env = [_][]const u8{
        "GHOSTTY_AGENT_LOCK",
        "GHOSTTY_AGENT_HEARTBEAT",
        "GHOSTTY_AGENT_NO_SELFUPDATE",
        "GHOSTTY_DEVICE_TOKEN",
    };

    fn scrubAgentPrivateEnv(env: *std.process.EnvMap) void {
        for (agent_private_env) |key| env.remove(key);
    }

    pub fn deinit(self: *PtySpawner) void {
        self.env.deinit();
        self.alloc.destroy(self.env);
        self.alloc.destroy(self);
    }

    /// A `server.Spawner` handle over this spawner — plug straight into
    /// `Server.create`.
    pub fn spawner(self: *PtySpawner) server.Spawner {
        return .{ .ctx = self, .spawnFn = spawnFn, .spawnDetachedFn = spawnDetachedFn };
    }

    /// Matches `server.Spawner.spawnFn`: turn an OPEN into a `Child` + pid.
    fn spawnFn(ctx: *anyopaque, open: protocol.Open) anyerror!server.Spawner.Result {
        const self: *PtySpawner = @ptrCast(@alignCast(ctx));

        // Holder-backed spawn (T905), the DEFAULT since T909: the ConPTY, the
        // shell and its kill-on-close job move into a separate process that
        // ESCAPES this agent's job, so an agent crash/kill/upgrade no longer
        // takes the user's shells with it. Everything downstream is unchanged —
        // a holder is just another `session.Child`. `GHOZTTY_AGENT_PTY_HOLDER=0`
        // is the escape hatch back to the in-process child.
        //
        // A failure here FALLS BACK to the in-process child rather than failing
        // the OPEN. Losing the survive-an-agent-death property is a bad day;
        // handing the user a dead pane because a holder would not start is a
        // worse one, and the warning names which happened.
        //
        // An agent that records no sessions spawns in-process instead: nothing
        // could ever re-adopt its holders, so they would only be orphans (T1278).
        if (is_windows and pty_holder_child.wantedFor(self.env.get(pty_holder_child.env_var), self.recorded)) {
            if (self.spawnHolderBacked(open)) |res| {
                return res;
            } else |err| {
                log.warn(
                    "holder-backed spawn failed ({s}); falling back to an in-process ConPTY child (this session will NOT survive an agent restart)",
                    .{@errorName(err)},
                );
            }
        }

        const pc = try self.spawnChild(open);
        // `Result.pid` is the child's OS process id — see `reportedPid`, which is
        // where the Windows HANDLE→pid conversion lives for every arm.
        const pid_i64: i64 = reportedPid(pc.pid);
        // The PTY slave path (wp3): `Pty.getProcessInfo` resolves it per-OS
        // (macOS TIOCPTYGNAME / Linux ptsname_r, cached in the pty struct inside
        // the heap-owned PtyChild — stable until terminate) and returns null on
        // Windows (ConPTY has no tty name), so no comptime gate is needed here.
        const tty: ?[]const u8 = pc.pty.getProcessInfo(.tty_name);
        return .{ .child = pc.child(), .pid = pid_i64, .tty = tty };
    }

    /// Spawn this OPEN into a per-session `--pty-host` holder process and wrap
    /// the control pipe as a `session.Child` (T905).
    ///
    /// The holder gets its OWN id rather than the agent's session id: the id is
    /// minted here, before `SessionTable.create` has assigned one, and it only
    /// ever has to be unique and pipe-name-safe. The durable link between a
    /// session and its holder is the pipe name recorded in `sessions.json`
    /// (`Session.holder_pipe`), which is what a re-adopting agent dials — so
    /// nothing depends on the two ids matching, and nothing has to reorder the
    /// spawn against session creation to make them.
    fn spawnHolderBacked(self: *PtySpawner, open: protocol.Open) !server.Spawner.Result {
        var id_buf: [32]u8 = undefined;
        var raw: [16]u8 = undefined;
        std.crypto.random.bytes(&raw);
        const hex = "0123456789abcdef";
        for (raw, 0..) |b, i| {
            id_buf[i * 2] = hex[b >> 4];
            id_buf[i * 2 + 1] = hex[b & 0x0f];
        }

        const spawned = try pty_holder_child.open(self.alloc, .{
            .session_id = &id_buf,
            .open = open,
            // Same env-read shape as the holder on/off switch above, and read
            // here rather than cached so a holder spawned after the variable
            // changed uses the value the agent actually has (T969).
            .replay_bytes = pty_holder_child.replayBytesFor(
                self.env.get(pty_holder_child.replay_env_var),
            ),
        });
        return .{
            .child = spawned.child,
            // The pid a client sees must still be the SHELL's — `+list --json`,
            // `+sessions` and every ancestry walk are about the shell, not the
            // process babysitting it (the holder's pid rides `sessions.json`).
            .pid = @intCast(spawned.info.shell_pid),
            // ConPTY has no tty name, holder or not.
            .tty = null,
            .holder = .{
                .pipe = spawned.info.pipe_name,
                .pid = spawned.info.holder_pid,
                .stamp = spawned.info.stamp,
            },
        };
    }

    /// Matches `server.Spawner.spawnDetachedFn`: launch a detached process for
    /// `PROC_SPAWN` (§9.3, inc 5). Delegates to `proc_spawn.spawnDetached` (which
    /// pulls `CommandCore`, kept out of `server.zig` per `proc_spawn.zig`'s doc).
    fn spawnDetachedFn(ctx: *anyopaque, cmd: []const u8, cwd: ?[]const u8) server.Spawner.SpawnResult {
        const self: *PtySpawner = @ptrCast(@alignCast(ctx));
        // `self.alloc` is the same allocator the Server uses, so the Windows
        // diagnostic note (when `free_error`) is freed by `handleProcSpawn` correctly.
        const out = proc_spawn.spawnDetached(self.alloc, cmd, cwd);
        return .{ .ok = out.ok, .pid = out.pid, .@"error" = out.@"error", .free_error = out.free_error };
    }

    /// Pick the directory to actually spawn in, given what the client ASKED for
    /// (T230). Returns `requested` when it names a real, reachable directory;
    /// the user's home when it does not (a stale recorded cwd, deleted while the
    /// agent was down); and null when neither is usable, which leaves the child
    /// in the agent's own inherited directory.
    ///
    /// The check is a plain `openDir` — cheap, and it answers exactly the
    /// question the spawn is about to ask the kernel. It is deliberately not
    /// merged into `spawnChild`'s body: this is the one decision in that
    /// function that has to be re-read when a pane comes up in the wrong place.
    fn resolveSpawnCwd(self: *PtySpawner, requested: ?[]const u8) ?[]const u8 {
        const want = requested orelse return null;
        if (want.len == 0) return null;
        if (dirExists(want)) return want;

        // `self.home` is resolved once at spawner init from the agent's own
        // environment, so this costs nothing here.
        const home = self.homeDir();
        if (home) |h| if (dirExists(h)) {
            log.warn(
                "requested cwd '{s}' does not exist; spawning in '{s}' instead",
                .{ want, h },
            );
            return h;
        };

        log.warn(
            "requested cwd '{s}' does not exist and no usable home; spawning in the agent's own directory",
            .{want},
        );
        return null;
    }

    /// The user's home directory as this agent sees it, or null. Windows agents
    /// get `USERPROFILE` (an autostarted agent still inherits it); POSIX agents
    /// get `HOME`.
    fn homeDir(self: *PtySpawner) ?[]const u8 {
        if (is_windows) {
            if (self.env.get("USERPROFILE")) |p| if (p.len > 0) return p;
            return null;
        }
        if (self.env.get("HOME")) |p| if (p.len > 0) return p;
        return null;
    }

    /// Open a pty, fork+exec the shell on its slave, return the owned `*PtyChild`.
    pub fn spawnChild(self: *PtySpawner, open: protocol.Open) !*PtyChild {
        const rows: u16 = if (open.rows == 0) 24 else open.rows;
        const cols: u16 = if (open.cols == 0) 80 else open.cols;

        var pty = try Pty.open(.{
            .ws_row = rows,
            .ws_col = cols,
            .ws_xpixel = open.px_w,
            .ws_ypixel = open.px_h,
        });
        errdefer pty.deinit();

        // Build THIS child's environment: a clone of the agent's inherited env
        // (`self.env`) plus per-session overrides. We clone rather than mutate
        // `self.env` so one child's forwarded vars (e.g. GHOZTTY_WINDOW_NAME)
        // never leak into the NEXT child's environment. The clone only needs to
        // outlive the synchronous `cmd.start()` below (fork+exec copies the
        // environment into the child), so it is freed on return from spawnChild.
        var child_env = try cloneEnvMap(self.alloc, self.env);
        defer child_env.deinit();

        // T42: on Windows, add whatever the interactive user's registry
        // environment has that ours lacks — above all the HKCU `Path`. The
        // agent's own environment is a snapshot of whoever started it (an HKCU
        // `Run` entry, a scheduled task, an SSH bridge, a self-update
        // relaunch), and a CROSS-MACHINE OPEN forwards no env at all, so
        // without this a remote session gets the system PATH and none of the
        // user's. Additive and per-spawn: it never weakens what we already
        // have, and a PATH edit made after the agent started still reaches the
        // next session. No-op off Windows (a POSIX shell is spawned `-lic`).
        internal_os.user_env.overlay(self.alloc, &child_env);

        // Set TERM for the child. COLORTERM signals 24-bit color support to
        // apps that don't trust TERM alone (the emulating end is Ghostty, which
        // renders truecolor regardless of the advertised TERM).
        try child_env.put("TERM", open.term);
        try child_env.put("COLORTERM", "truecolor");

        // Apply the forwarded env allowlist (OPEN.env, T04a). For the LOCAL
        // agent these carry GHOZTTY_WINDOW_NAME/GHOZTTY_PANE_NAME + IPC/user
        // vars so an agent-backed pane reaches env parity with an exec pane.
        // Applied AFTER TERM/COLORTERM to mirror exec's env-override-wins order
        // (empty keys are ignored — a malformed pair must not create a bare
        // "=value" entry). `open.env` is empty for a cross-machine window.
        for (open.env) |pair| {
            if (pair.key.len == 0) continue;
            try child_env.put(pair.key, pair.value);
        }

        const pc = try self.alloc.create(PtyChild);
        errdefer self.alloc.destroy(pc);

        // A requested cwd that no longer EXISTS must not kill the session (T230).
        // `CreateProcessW`/`chdir` fail outright on a missing directory, so an
        // OPEN carrying a stale path never replies OPENED and the user gets a
        // dead pane instead of a shell — and stale paths are the normal case
        // here: a persisted session's recorded cwd can be a build tree, a
        // worktree, or a temp dir that was deleted while the agent was down.
        // Measured on box: deleting a 3-pane layout's working directory left
        // every pane un-interactive.
        //
        // Falling back is strictly better than failing: the whole point of the
        // restore is to hand the user a working prompt, and `cd`-ing somewhere
        // is a thing they can do; resurrecting a dead pane is not.
        const spawn_cwd = self.resolveSpawnCwd(open.cwd);

        // POSIX only: the user's LOGIN shell (getpwuid `pw_shell`) is the correct
        // default when no OPEN.shell and no $SHELL is present — NOT /bin/sh. The
        // local agent runs as the user, but as a launchd LaunchAgent it inherits
        // NO $SHELL in its environment, so a bare `$SHELL → /bin/sh` fallback
        // silently drops interactive sessions (a plain split/tab, or a `--command`
        // pane after its command exits) into `/bin/sh` instead of the user's real
        // shell (e.g. zsh). Resolve it env-independently via `getpwuid` so the
        // right shell is used no matter how the agent was launched. Owned; freed
        // at function end. (Cross-machine agents forward an explicit OPEN.shell, so
        // this only ever seeds the LOCAL agent's own default.)
        var login_shell: ?[:0]const u8 = null;
        defer if (login_shell) |s| self.alloc.free(s);
        if (!is_windows and
            (open.shell == null or open.shell.?.len == 0) and
            (self.env.get("SHELL") == null or self.env.get("SHELL").?.len == 0))
        {
            if (internal_os.passwd.get(self.alloc)) |entry| {
                login_shell = entry.shell;
                // We only want the shell; free the other owned fields.
                if (entry.home) |h| self.alloc.free(h);
                if (entry.name) |n| self.alloc.free(n);
            } else |err| {
                log.warn("failed to resolve login shell, falling back: {}", .{err});
            }
        }

        // Resolve the default shell (see resolveShellPath), per-OS:
        //   - POSIX: OPEN.shell → $SHELL → login shell (getpwuid) → /bin/sh.
        //   - Windows: OPEN.shell → %COMSPEC% → C:\Windows\System32\cmd.exe.
        const shell_path = resolveShellPath(
            open.shell,
            self.env.get("SHELL"),
            self.env.get("COMSPEC"),
            login_shell,
        );

        // Build argv. `startCommand`/`startWindows` copies these before exec, so in
        // the PARENT they are dead after `start()` returns — we free them right
        // after (see the deferred frees below).
        //   - POSIX: with a command → `<shell> -lic <command>`; without → `<shell>
        //     -li` (login interactive) — mirroring the local CLI's shell convention.
        //   - Windows: the command args are PER-SHELL (see `windowsCommandArgs`):
        //     cmd.exe `/c <command>`, powershell/pwsh `-Command <command>`, wsl
        //     `-e /bin/sh -c <command>` (an argv into an inner shell, so the
        //     distro never sees Windows' quoting — T704). Without a command →
        //     just `<shell>` (interactive). `-lic`/`-li` are POSIX-shell flags
        //     with no Windows analogue.
        const shell_z = try self.alloc.dupeZ(u8, shell_path);
        defer self.alloc.free(shell_z);

        var args_list: std.ArrayList([:0]const u8) = .empty;
        defer {
            for (args_list.items) |a| self.alloc.free(a);
            args_list.deinit(self.alloc);
        }
        // An explicit `OPEN.argv` (the local-agent shell-integration
        // argv-rewrite for bash/nushell/powershell, T04c/T151) is exec'd
        // VERBATIM in place of the synthesized `-lic`/`-li` (POSIX) or
        // `<shell> [/c|-Command|-- <cmd>]` (Windows) convention. On POSIX the
        // binary is our resolved `shell_path` and `open.argv` supplies argv;
        // on Windows the command line is built from these args with
        // lpApplicationName null (see `CommandCore.startWindows`), so argv[0]
        // — conventionally the shell as the client wrote it, e.g. `pwsh` —
        // resolves through the standard program search. Set only by the
        // local-agent client for a plain interactive shell, so it never
        // coexists with a user `open.command`. This used to be gated to POSIX
        // on a claim the client never sends it on Windows — false: the client
        // is platform-independent, and the gate silently dropped PowerShell
        // integration from every agent-backed `--shell=pwsh` pane (T151).
        const explicit_argv: ?[]const []const u8 = open.argv;

        if (explicit_argv) |argv| if (argv.len > 0) {
            for (argv) |a| try args_list.append(self.alloc, try self.alloc.dupeZ(u8, a));
        };

        // Fall back to the default `<shell> …` synthesis when no explicit argv.
        if (args_list.items.len == 0) {
            // argv[0] is the shell path (a fresh dupe so freeing the list frees it).
            try args_list.append(self.alloc, try self.alloc.dupeZ(u8, shell_path));
            if (is_windows) {
                if (open.command) |cmd| if (cmd.len > 0) bare: {
                    // T3356: a command that is nothing but a bare shell
                    // (`--command=cmd.exe` on a dialed pane) is run as that
                    // shell, not as `<shell> /c <it>`. Nested, the user types
                    // into the INNER shell while the session's pid - the one
                    // the cwd query and `+list` read - is the wrapper, which
                    // never changes directory. The lifetime is the same either
                    // way: the wrapper exits when its only command does.
                    if (bareWindowsShell(cmd)) |prog| {
                        const owned = try self.alloc.dupeZ(u8, prog);
                        self.alloc.free(args_list.items[0]);
                        args_list.items[0] = owned;
                        break :bare;
                    }
                    for (windowsCommandArgs(shell_path)) |a|
                        try args_list.append(self.alloc, try self.alloc.dupeZ(u8, a));
                    try args_list.append(self.alloc, try self.alloc.dupeZ(u8, cmd));
                };
            } else if (open.command) |cmd| {
                if (cmd.len > 0) {
                    try args_list.append(self.alloc, try self.alloc.dupeZ(u8, "-lic"));
                    try args_list.append(self.alloc, try self.alloc.dupeZ(u8, cmd));
                } else {
                    try args_list.append(self.alloc, try self.alloc.dupeZ(u8, "-li"));
                }
            } else {
                try args_list.append(self.alloc, try self.alloc.dupeZ(u8, "-li"));
            }
        }
        const args = args_list.items;

        if (is_windows) {
            // Windows: spawn the shell as a ConPTY child. Mirrors the canonical
            // terminal wiring (`src/termio/Exec.zig:1027`) and the proven
            // `conpty_smoke.zig`: stdin/stdout/stderr are null (the ConPTY owns the
            // child's std handles via PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE) and
            // `pseudo_console` carries `pty.pseudo_console`. No `os_pre_exec`
            // (there is no fork; setsid/TIOCSCTTY are POSIX-only).
            pc.* = .{
                .alloc = self.alloc,
                .pty = pty,
                .cmd = .{
                    .path = shell_z,
                    .args = args,
                    .env = &child_env,
                    .cwd = spawn_cwd,
                    .stdin = null,
                    .stdout = null,
                    .stderr = null,
                    .pseudo_console = pty.pseudo_console,
                },
                .pid = undefined,
            };
            try pc.cmd.start(self.alloc);
            pc.pid = pc.cmd.pid.?;
            // Tie this per-session PTY child (the `cmd.exe`/`conhost.exe` ConPTY
            // subtree) to the agent's kill-on-close job so it dies WITH the agent
            // instead of orphaning when the agent is killed/redeployed. The child
            // was NOT spawned with CREATE_BREAKAWAY_FROM_JOB, so it is assignable
            // even if the agent itself lives in an outer job (Windows 8+ nested
            // jobs). proc_spawn's detached procs are excluded (they breakaway).
            PtyJob.assign(pc.pid);
            return pc;
        }

        // POSIX: the slave fd is handed to the child as stdin/stdout/stderr; the
        // pty's childPreExec (setsid + TIOCSCTTY) runs via os_pre_exec so the child
        // gets a controlling terminal and its own process group.
        const slave_file: std.fs.File = .{ .handle = pty.slave };

        pc.* = .{
            .alloc = self.alloc,
            .pty = pty,
            .cmd = .{
                .path = shell_z,
                .args = args,
                .env = &child_env,
                .cwd = spawn_cwd,
                .stdin = slave_file,
                .stdout = slave_file,
                .stderr = slave_file,
                .os_pre_exec = ptyPreExec,
                .data = pc, // so the pre_exec hook can reach the pty
            },
            .pid = 0,
        };

        try pc.cmd.start(self.alloc);
        pc.pid = pc.cmd.pid.?;

        // The parent no longer needs the slave fd (the child has it as its tty).
        posix.close(pty.slave);

        return pc;
    }
};

/// Shallow-clone an `EnvMap` into a fresh map owned by `alloc`. `EnvMap.put`
/// dupes keys/values, so the result is fully independent of `src` (mutating one
/// never affects the other). Used to give each spawned child its own env so
/// per-session overrides (OPEN.env) don't leak between children of the shared
/// spawner env.
fn cloneEnvMap(alloc: Allocator, src: *const std.process.EnvMap) !std.process.EnvMap {
    var out = std.process.EnvMap.init(alloc);
    errdefer out.deinit();
    var it = src.iterator();
    while (it.next()) |entry| try out.put(entry.key_ptr.*, entry.value_ptr.*);
    return out;
}

/// The interpreter the wsl row runs the command through inside the distro. The
/// one binary every distro is guaranteed to have, and the same choice the local
/// table makes (`apprt.ipc.args.wsl_inner_shell`); a cross-machine agent applies
/// its OWN convention, so this is a parallel constant rather than an import.
const wsl_inner_shell = "/bin/sh";

/// The argv elements that go BETWEEN a Windows shell and the single command
/// string it should run, chosen by the shell's basename (case-insensitive,
/// `.exe` optional, full paths ok):
///   - `powershell` / `pwsh` → `-Command` (`/c` is not a PowerShell flag; it
///     would be parsed as a path fragment and the spawn fails)
///   - `wsl` → `-e /bin/sh -c` — the one row that is not a single flag, and
///     the reason this returns a slice. `wsl -- <cmd>` hands the rest of the
///     WINDOWS command line to the distro's default shell verbatim, so the
///     quoting Windows applies to a spaced argument survives into the distro
///     and bash looks for a program literally named `"echo hi"` (T704, the
///     cross-machine half of T656). `-e` execs an ARGV instead, and the inner
///     `/bin/sh -c` is what gives the command string its shell parsing back.
///   - anything else (cmd.exe, COMSPEC fallbacks, unknown shells) → `/c`,
///     the historical cmd.exe convention.
/// The agent's rows do NOT keep the shell alive afterwards — `cmd /c` exits with
/// its command and every row here matches that — which is where this
/// deliberately differs from the local table's `-lic "…; exec …"` form.
/// Interactive opens (no command) never use this — the shell is argv[0] alone.
fn windowsCommandArgs(shell_path: []const u8) []const []const u8 {
    // Basename: strip directories (both separators appear in Windows paths).
    var base = shell_path;
    if (std.mem.lastIndexOfAny(u8, base, "\\/")) |i| base = base[i + 1 ..];
    // Strip a trailing `.exe` (case-insensitive).
    if (base.len >= 4 and std.ascii.eqlIgnoreCase(base[base.len - 4 ..], ".exe"))
        base = base[0 .. base.len - 4];

    if (std.ascii.eqlIgnoreCase(base, "powershell") or
        std.ascii.eqlIgnoreCase(base, "pwsh")) return &.{"-Command"};
    if (std.ascii.eqlIgnoreCase(base, "wsl")) return &.{ "-e", wsl_inner_shell, "-c" };
    return &.{"/c"};
}

/// The program an `OPEN.command` names when it is nothing but a BARE Windows
/// shell - one token, no arguments, whose basename is a row of
/// `windowsCommandArgs` (cmd, powershell, pwsh, wsl) - else null. A
/// double-quoted token (`"C:\Program Files\PowerShell\7\pwsh.exe"`) comes back
/// unquoted. Arguments, or any other program, keep command semantics: `htop`
/// is a command, and so is `pwsh -NoProfile`.
///
/// The agent-side twin of `shell_integration.bareShellCommand` (T514/T864),
/// which unwraps the same spelling on the LOCAL path before it ever becomes an
/// `OPEN.command`. A dialed pane cannot do that - the command names a program
/// on the other machine - so the agent that owns that machine does it (T3356).
fn bareWindowsShell(command: []const u8) ?[]const u8 {
    var tok = std.mem.trim(u8, command, " \t");
    if (tok.len >= 2 and tok[0] == '"' and tok[tok.len - 1] == '"') {
        tok = tok[1 .. tok.len - 1];
        if (std.mem.indexOfScalar(u8, tok, '"') != null) return null;
    } else if (std.mem.indexOfAny(u8, tok, " \t\"") != null) return null;
    if (tok.len == 0) return null;

    var base = tok;
    if (std.mem.lastIndexOfAny(u8, base, "\\/")) |i| base = base[i + 1 ..];
    if (base.len >= 4 and std.ascii.eqlIgnoreCase(base[base.len - 4 ..], ".exe"))
        base = base[0 .. base.len - 4];
    for ([_][]const u8{ "cmd", "powershell", "pwsh", "wsl" }) |s| {
        if (std.ascii.eqlIgnoreCase(base, s)) return tok;
    }
    return null;
}

test "bareWindowsShell: only a bare known shell unwraps (T3356)" {
    const t = std.testing;
    try t.expectEqualStrings("cmd.exe", bareWindowsShell("cmd.exe").?);
    try t.expectEqualStrings("CMD", bareWindowsShell("  CMD ").?);
    try t.expectEqualStrings("pwsh", bareWindowsShell("pwsh").?);
    try t.expectEqualStrings("powershell.exe", bareWindowsShell("powershell.exe").?);
    try t.expectEqualStrings("wsl", bareWindowsShell("wsl").?);
    try t.expectEqualStrings(
        "C:\\Windows\\System32\\cmd.exe",
        bareWindowsShell("C:\\Windows\\System32\\cmd.exe").?,
    );
    try t.expectEqualStrings(
        "C:\\Program Files\\PowerShell\\7\\pwsh.exe",
        bareWindowsShell("\"C:\\Program Files\\PowerShell\\7\\pwsh.exe\"").?,
    );
    // Arguments mean a command line, never a shell choice.
    try t.expect(bareWindowsShell("pwsh -NoProfile") == null);
    try t.expect(bareWindowsShell("cmd /k echo hi") == null);
    try t.expect(bareWindowsShell("wsl -d Ubuntu") == null);
    try t.expect(bareWindowsShell("\"C:\\x\\cmd.exe\" /k") == null);
    // Anything that is not a shell keeps command semantics.
    try t.expect(bareWindowsShell("htop") == null);
    try t.expect(bareWindowsShell("cmdx") == null);
    try t.expect(bareWindowsShell("mycmd.exe") == null);
    try t.expect(bareWindowsShell("") == null);
    try t.expect(bareWindowsShell("\"\"") == null);
    try t.expect(bareWindowsShell("exit 7") == null);
}

test "windowsCommandArgs: per-shell command argv" {
    const expectArgs = struct {
        fn f(expected: []const []const u8, actual: []const []const u8) !void {
            try std.testing.expectEqual(expected.len, actual.len);
            for (expected, actual) |e, a| try std.testing.expectEqualStrings(e, a);
        }
    }.f;

    // cmd.exe style — bare, .exe, full path, COMSPEC default, unknown shells.
    try expectArgs(&.{"/c"}, windowsCommandArgs("cmd"));
    try expectArgs(&.{"/c"}, windowsCommandArgs("cmd.exe"));
    try expectArgs(&.{"/c"}, windowsCommandArgs("C:\\Windows\\System32\\cmd.exe"));
    try expectArgs(&.{"/c"}, windowsCommandArgs("C:\\weird\\myshell.exe"));
    // PowerShell (Windows PowerShell + pwsh 7), any casing, any location.
    try expectArgs(&.{"-Command"}, windowsCommandArgs("powershell.exe"));
    try expectArgs(&.{"-Command"}, windowsCommandArgs("PowerShell.EXE"));
    try expectArgs(
        &.{"-Command"},
        windowsCommandArgs("C:\\Windows\\System32\\WindowsPowerShell\\v1.0\\powershell.exe"),
    );
    try expectArgs(&.{"-Command"}, windowsCommandArgs("pwsh"));
    try expectArgs(&.{"-Command"}, windowsCommandArgs("C:\\Program Files\\PowerShell\\7\\pwsh.exe"));
    // WSL: exec an argv into an inner /bin/sh, NOT `--` (T704) — `--` would hand
    // the quoted Windows command line to the distro's shell as a single word.
    try expectArgs(&.{ "-e", "/bin/sh", "-c" }, windowsCommandArgs("wsl.exe"));
    try expectArgs(&.{ "-e", "/bin/sh", "-c" }, windowsCommandArgs("WSL"));
    try expectArgs(&.{ "-e", "/bin/sh", "-c" }, windowsCommandArgs("C:\\Windows\\System32\\wsl.exe"));
    // Forward slashes work too (users type them; Win32 accepts them).
    try expectArgs(&.{"-Command"}, windowsCommandArgs("C:/Program Files/PowerShell/7/pwsh.exe"));
    try expectArgs(&.{ "-e", "/bin/sh", "-c" }, windowsCommandArgs("C:/Windows/System32/wsl.exe"));
}

/// Runs in the forked child before exec: set up the controlling terminal via the
/// pty (`setsid` + `TIOCSCTTY`, then close the master/slave pair). Returns null on
/// success (continue to exec); a non-null exit code aborts the child. POSIX-only —
/// Windows has no fork/pre-exec hook (the ConPTY wires the child's std handles), so
/// the Windows spawn path never installs this; the stub keeps the file compiling.
fn ptyPreExec(cmd: *Command) ?u8 {
    if (is_windows) return null;
    const pc = cmd.getData(PtyChild) orelse return null;
    pc.pty.childPreExec() catch return 1;
    return null;
}

// =============================================================================
// Tests — drive a REAL pty-backed child end-to-end (spawn → input → output →
// exit/tombstone). These need `pty-c` + `os/main.zig`, so they only run inside
// the agent module graph (`zig build test-agent`), not the pure agent_test.zig.
// =============================================================================

const testing = std.testing;
const test_util = @import("test_util.zig");

test "resolveShellPath: POSIX falls back to the login shell before /bin/sh (Bug 2)" {
    if (is_windows) return error.SkipZigTest;

    // The launchd-LaunchAgent path: no OPEN.shell and no $SHELL. The resolved
    // default MUST be the login shell (getpwuid), NOT /bin/sh.
    try testing.expectEqualStrings("/bin/zsh", resolveShellPath(null, null, null, "/bin/zsh"));
    // Empty strings count as absent, same as null.
    try testing.expectEqualStrings("/bin/zsh", resolveShellPath("", "", null, "/bin/zsh"));
    // No login shell either → the last resort is still /bin/sh.
    try testing.expectEqualStrings("/bin/sh", resolveShellPath(null, null, null, null));

    // Precedence is preserved: OPEN.shell wins over everything, and $SHELL wins
    // over the login shell (so a real $SHELL is never overridden by getpwuid).
    try testing.expectEqualStrings("/bin/fish", resolveShellPath("/bin/fish", "/bin/bash", null, "/bin/zsh"));
    try testing.expectEqualStrings("/bin/bash", resolveShellPath(null, "/bin/bash", null, "/bin/zsh"));
}

/// A thread-safe sink that captures the pty child's output bytes (it stands in
/// for `Server.onChildOutput` → the session ring). The reader thread calls it.
const CaptureSink = struct {
    mutex: std.Thread.Mutex = .{},
    buf: std.ArrayList(u8) = .empty,
    alloc: Allocator,

    fn sink(ctx: *anyopaque, channel: u128, bytes: []const u8) void {
        _ = channel;
        const self: *CaptureSink = @ptrCast(@alignCast(ctx));
        self.mutex.lock();
        defer self.mutex.unlock();
        self.buf.appendSlice(self.alloc, bytes) catch {};
    }
    fn contains(self: *CaptureSink, needle: []const u8) bool {
        self.mutex.lock();
        defer self.mutex.unlock();
        return std.mem.indexOf(u8, self.buf.items, needle) != null;
    }
    fn deinit(self: *CaptureSink) void {
        self.buf.deinit(self.alloc);
    }
};

/// Wait (async reader thread) until the sink has captured `needle`, or fail.
/// Wall-clock bounded on the SHARED helper, not spin-counted and not on a
/// deadline of its own (T831): `Thread.sleep(100us)` rounds up to the ~15.6ms
/// timer tick on Windows, so 30k sleeping spins was ~8 MINUTES of timeout per
/// miss there (T89b), and this file had rediscovered that on its own. On
/// timeout, dump what WAS captured so a mismatch is diagnosable from the log.
fn waitContains(cap: *CaptureSink, needle: []const u8) !void {
    var deadline = test_util.Deadline.start("the pty child's output to carry the needle this test is watching for");
    while (!cap.contains(needle)) {
        deadline.tick() catch {
            cap.mutex.lock();
            defer cap.mutex.unlock();
            std.debug.print(
                "waitContains: needle \"{s}\" not seen; captured {d} bytes: {s}\n",
                .{ needle, cap.buf.items.len, cap.buf.items },
            );
            return error.TimedOutWaitingForOutput;
        };
    }
}

test "PtyChild: OPEN.env reaches the child and does not leak between spawns" {
    const alloc = testing.allocator;

    var spawner = try PtySpawner.init(alloc);
    defer spawner.deinit();

    // Use a PRIVATE var name that is not in the ambient environment (a real
    // GHOZTTY_* name would be inherited by this test process when run inside a
    // Ghoztty pane, contaminating the "unset" assertion below).
    const key = "T04A_TEST_VAR_9q2";
    const marker = "T04A_MARKER_7f3a";

    // Per-OS command syntax (T89b): the default shell is cmd.exe on Windows,
    // so the POSIX `printf "$VAR"; sleep` line can never run there. cmd
    // expands `%VAR%` (leaving it LITERAL when unset — the "unset" needle
    // below differs per OS for that reason) and `ping -n 31 >nul` is the
    // keep-alive stand-in for `sleep 30`.
    const cmd_a = if (is_windows)
        "echo A=[%" ++ key ++ "%] & ping -n 31 127.0.0.1 >nul"
    else
        "printf 'A=[%s]\\n' \"$" ++ key ++ "\"; sleep 30";
    const cmd_b = if (is_windows)
        "echo B=[%" ++ key ++ "%] & ping -n 31 127.0.0.1 >nul"
    else
        "printf 'B=[%s]\\n' \"$" ++ key ++ "\"; sleep 30";
    const needle_b = if (is_windows) "B=[%" ++ key ++ "%]" else "B=[]";

    // The capture sinks are declared BEFORE each child's terminate defer so
    // the LIFO unwind on a FAILED assertion joins the reader thread (inside
    // terminate) before freeing the sink buffer — the old order deinit'd the
    // sink first and the still-running reader turned every test failure into
    // an Invalid free crash that took the whole test binary down (T89b).
    var cap_a: CaptureSink = .{ .alloc = alloc };
    defer cap_a.deinit();
    var cap_b: CaptureSink = .{ .alloc = alloc };
    defer cap_b.deinit();

    // Child A: forward the var (T04a env parity) and echo its shell-expanded
    // value back through the pty.
    const pairs = [_]protocol.Open.EnvPair{.{ .key = key, .value = marker }};
    const pc_a = try spawner.spawnChild(.{
        .rows = 24,
        .cols = 80,
        .command = cmd_a,
        .env = &pairs,
    });
    var term_a = false;
    defer if (!term_a) pc_a.child().terminate();

    pc_a.child().attach(&cap_a, CaptureSink.sink, 1);
    try waitContains(&cap_a, "A=[" ++ marker ++ "]");

    // Child B: NO env forwarded. The var must be UNSET — proof that A's override
    // was applied to A's OWN cloned env and never leaked into the shared spawner
    // env that B also clones from.
    const pc_b = try spawner.spawnChild(.{
        .rows = 24,
        .cols = 80,
        .command = cmd_b,
    });
    var term_b = false;
    defer if (!term_b) pc_b.child().terminate();

    pc_b.child().attach(&cap_b, CaptureSink.sink, 2);
    try waitContains(&cap_b, needle_b);
    try testing.expect(!cap_b.contains(marker));

    pc_a.child().terminate();
    term_a = true;
    pc_b.child().terminate();
    term_b = true;
}

test "resolveSpawnCwd: a real directory is used verbatim" {
    const alloc = testing.allocator;
    const sp = try PtySpawner.init(alloc);
    defer sp.deinit();

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try tmp.dir.realpathAlloc(alloc, ".");
    defer alloc.free(path);

    try testing.expectEqualStrings(path, sp.resolveSpawnCwd(path).?);
}

test "resolveSpawnCwd: a missing directory falls back to home, never to failure" {
    const alloc = testing.allocator;
    const sp = try PtySpawner.init(alloc);
    defer sp.deinit();

    // A path that cannot exist. The contract is "do not hand this to the spawn",
    // which is what killed a restored pane whose worktree had been deleted.
    const gone = if (is_windows)
        "C:\\ghoztty-t230-definitely-not-here\\nope"
    else
        "/ghoztty-t230-definitely-not-here/nope";
    const got = sp.resolveSpawnCwd(gone);
    try testing.expect(got == null or !std.mem.eql(u8, got.?, gone));

    // On any normal machine the agent inherits a home, so the fallback is it.
    if (sp.homeDir()) |h| {
        if (dirExists(h)) try testing.expectEqualStrings(h, got.?);
    }
}

test "resolveSpawnCwd: null and empty stay null (spawn in the agent's own dir)" {
    const alloc = testing.allocator;
    const sp = try PtySpawner.init(alloc);
    defer sp.deinit();

    try testing.expect(sp.resolveSpawnCwd(null) == null);
    try testing.expect(sp.resolveSpawnCwd("") == null);
}

test "PtyChild: OPEN.argv is exec'd verbatim instead of the default synthesis" {
    const alloc = testing.allocator;

    var spawner = try PtySpawner.init(alloc);
    defer spawner.deinit();

    // No `command` → the default synthesis would spawn a plain interactive
    // shell that never prints our marker. Supplying an explicit `argv` (the
    // shell-integration rewrite path, T04c; honored on Windows since T151)
    // must instead exec exactly this argv, which prints a marker. Observing
    // the marker proves argv-verbatim, not the synthesis. POSIX routes
    // through `/bin/sh -c` as a stand-in for the bash `<shell> --posix`
    // rewrite; Windows through `cmd.exe /d /k echo …` as a stand-in for the
    // powershell `-NoExit -Command . '…ghostty.ps1'` rewrite (both print,
    // then stay alive like the real interactive rewrites do).
    const marker = "ARGV_VERBATIM_OK_5b8c";
    const argv: []const []const u8 = if (is_windows) &.{
        "cmd.exe",
        "/d",
        "/k",
        "echo " ++ marker,
    } else &.{
        "/bin/sh",
        "-c",
        "printf '" ++ marker ++ "\\n'; sleep 30",
    };
    // Sink declared before the terminate defer: the unwind must join the
    // reader before freeing the sink buffer (see the OPEN.env test, T89b).
    var capture: CaptureSink = .{ .alloc = alloc };
    defer capture.deinit();
    const pc = try spawner.spawnChild(.{
        .rows = 24,
        .cols = 80,
        .shell = if (is_windows) "cmd.exe" else "/bin/sh",
        .argv = argv,
    });
    var terminated = false;
    defer if (!terminated) pc.child().terminate();

    pc.child().attach(&capture, CaptureSink.sink, 0x5b8c);
    try waitContains(&capture, marker);

    pc.child().terminate();
    terminated = true;
}

test "PtyChild: real pty spawn → input echoes back → exit/tombstone" {
    const alloc = testing.allocator;

    var spawner = try PtySpawner.init(alloc);
    defer spawner.deinit();

    // Sink declared before the terminate defer: the unwind must join the
    // reader before freeing the sink buffer (see the OPEN.env test, T89b).
    var capture: CaptureSink = .{ .alloc = alloc };
    defer capture.deinit();

    // POSIX: spawn `cat` — every written line echoes straight back, then EOF
    // (Ctrl-D) exits it with 0. Windows (T89b): `cat` isn't a given on PATH,
    // so drive the default INTERACTIVE shell (cmd.exe) instead — type an
    // `echo`, watch it come back through the ConPTY, then type `exit 7` and
    // assert the child exited with THAT code (proof the shell PROCESSED our
    // input, stronger than the console's own input echo).
    const pc = try spawner.spawnChild(.{
        .rows = 24,
        .cols = 80,
        .command = if (is_windows) null else "cat",
    });
    var terminated = false;
    defer if (!terminated) pc.child().terminate();

    // Attach the sink (this also starts the reader thread).
    pc.child().attach(&capture, CaptureSink.sink, 0xABCD);

    // Write a line and wait for it to come back out of the pty.
    if (is_windows) {
        try pc.child().writeAll("echo hello-pty-roundtrip\r");
    } else {
        try pc.child().writeAll("hello-pty-roundtrip\n");
    }

    // Wait until the echoed bytes reach the sink (the reader thread is async).
    try waitContains(&capture, "hello-pty-roundtrip");

    // Exit the child cleanly, then reap: EOF (Ctrl-D) for `cat` → 0; a typed
    // `exit 7` for cmd.exe → 7.
    const want_code: i64 = if (is_windows) 7 else 0;
    if (is_windows) {
        try pc.child().writeAll("exit 7\r");
    } else {
        try pc.child().writeAll(&.{0x04});
    }
    var reaped: ?i64 = null;
    var reap_deadline = test_util.Deadline.start("the pty child to exit and be reaped");
    while (reaped == null) {
        if (pc.child().tryWait()) |code| {
            reaped = code;
            break;
        }
        reap_deadline.tick() catch break;
    }
    try testing.expect(reaped != null);
    try testing.expectEqual(want_code, reaped.?);

    // terminate is idempotent + frees the child (and joins the reader).
    pc.child().terminate();
    terminated = true;
}

test "PtyChild: a flood leaves the reader in batches, not one message per line (T3236)" {
    // Windows-only: the coalescing is on the ConPTY reader. Without it every
    // ~100-byte line conhost writes is its own sink delivery (T3159 measured
    // ~113 bytes a message), and each one then crosses the holder, the agent
    // and the app as its own frame.
    //
    // This proves the read loop is WIRED to the coalescer. It does not measure
    // bytes per delivery: on a loaded box conhost really does stall for over
    // `stream_gap_ns` between lines, and not waiting then is the policy working
    // (T4638: 223-473 B a delivery). How a batch fills is the next test.
    if (!is_windows) return error.SkipZigTest;
    const alloc = testing.allocator;

    var spawner = try PtySpawner.init(alloc);
    defer spawner.deinit();
    var capture: CaptureSink = .{ .alloc = alloc };
    defer capture.deinit();

    const pc = try spawner.spawnChild(.{ .rows = 24, .cols = 120 });
    defer pc.child().terminate();
    pc.child().attach(&capture, CaptureSink.sink, 0x3236);

    // Let the prompt settle so the count below holds only the flood.
    // `set /a` prints 6472, which the typed command line does not contain.
    try pc.child().writeAll("set /a 3236*2\r");
    try waitContains(&capture, "6472");
    const before = pc.held_batches.load(.monotonic);

    try pc.child().writeAll("for /L %i in (1,1,4000) do @echo flood-line-%i-padding-padding-padding-padding-padding-padding\r");
    // Stop at the first one: a starved box needs over a minute for all 4,000.
    try testing.expect(test_util.waitUntil("the flood's reader to grow a batch it held back", struct {
        fn grew(c: *PtyChild, from: usize) bool {
            return c.held_batches.load(.monotonic) > from;
        }
    }.grew, .{ pc, before }));
}

test "PtyChild: a streaming read takes what is pending, an echo is never held (T4638)" {
    if (!is_windows) return error.SkipZigTest;
    const exp = internal_os.windows.exp;
    const line = "x" ** 100;
    const lines = 32; // under the pipe's 4 KiB quota, so no write here blocks

    var rd: windows.HANDLE = undefined;
    var wr: windows.HANDLE = undefined;
    try windows.CreatePipe(&rd, &wr, &.{
        .nLength = @sizeOf(windows.SECURITY_ATTRIBUTES),
        .lpSecurityDescriptor = null,
        .bInheritHandle = windows.FALSE,
    });
    defer windows.CloseHandle(rd);
    defer windows.CloseHandle(wr);
    const timer = exp.kernel32.CreateWaitableTimerExW(
        null,
        null,
        exp.CREATE_WAITABLE_TIMER_HIGH_RESOLUTION,
        exp.TIMER_ALL_ACCESS,
    ) orelse return error.NoTimer;
    defer windows.CloseHandle(timer);
    var meter: relay_perf.Meter = .init("child_read");
    var buf: [line.len * lines]u8 = undefined;

    for (0..lines) |_| try testing.expectEqual(line.len, try windows.WriteFile(wr, line, null));
    try testing.expectEqual(line.len, try windows.ReadFile(rd, buf[0..line.len], null));

    // An echo: the read blocked past the stream gap, so it goes out alone. A
    // busy box can only make the gap longer.
    const quiet_from = try std.time.Instant.now();
    std.Thread.sleep(2 * read_coalesce.stream_gap_ns);
    try testing.expectEqual(line.len, PtyChild.coalesceWindows(rd, &buf, line.len, quiet_from, timer, &meter));

    // A stream: the read barely blocked, so the batch grows - first to a cap
    // smaller than what is pending, then to all that is left, short of its cap.
    // Being descheduled for over a millisecond inside the call legitimately
    // skips the wait and consumes nothing, so ask again; a reader that never
    // batches fails every attempt.
    const half = line.len * (lines / 2);
    const left = line.len + buf.len - half; // the first byte run is the caller's
    for ([_]usize{ half, buf.len }, [_]usize{ half, left }) |cap, want| {
        var got: usize = line.len;
        for (0..200) |_| {
            got = PtyChild.coalesceWindows(rd, buf[0..cap], line.len, try std.time.Instant.now(), timer, &meter);
            if (got != line.len) break;
        }
        try testing.expectEqual(want, got);
    }
}

test "PtySpawner: the reported pid is a real process parented by the agent (T98)" {
    const alloc = testing.allocator;

    var state = try PtySpawner.init(alloc);
    defer state.deinit();

    // Go through the Spawner vtable, not `spawnChild`: the pid conversion under
    // test lives in `spawnFn`, and on Windows `posix.pid_t` is the process
    // HANDLE, so the number that reaches `+sessions`/`+list` is only correct if
    // that arm ran. Reporting the HANDLE's integer value named nothing in the
    // process table — the T98 report saw 428, a low system pid.
    const sp = state.spawner();
    const res = try sp.spawn(.{
        .rows = 24,
        .cols = 80,
        // Same shell choice as the real-pty roundtrip test above: `cat` is not a
        // given on Windows, so drive the default interactive shell there.
        .command = if (is_windows) null else "cat",
    });
    defer res.child.terminate();

    try testing.expect(res.pid > 0);

    // The definitive check: the reported pid must NAME the child we just
    // spawned, and the child's parent is this process (the agent). A HANDLE
    // value either names nothing or names an unrelated process, and neither is
    // parented by us.
    var sampler = proc.ProcSampler.init(alloc);
    defer sampler.deinit();
    var rows: std.ArrayListUnmanaged(protocol.Proc) = .empty;
    defer {
        for (rows.items) |p| proc.freeProc(alloc, p);
        rows.deinit(alloc);
    }
    // A generous cap: the default (512) can truncate a real desktop's process
    // table, and a truncated table would fail this as "pid not found".
    _ = try sampler.sample(alloc, &rows, 65535);

    const my_pid: i64 = @intCast(switch (builtin.os.tag) {
        .windows => std.os.windows.GetCurrentProcessId(),
        .linux => std.os.linux.getpid(),
        else => std.c.getpid(),
    });
    var ppid: ?i64 = null;
    for (rows.items) |p| {
        if (p.pid == res.pid) {
            ppid = p.ppid;
            break;
        }
    }
    try testing.expect(ppid != null);
    try testing.expectEqual(my_pid, ppid.?);
}

/// Test-only kernel32 surface for asking the OS, directly, whether a pid names a
/// live process. Deliberately NOT the `proc.ProcSampler` table walk the T98 test
/// uses: the sampler and the spawn read the same world through the same helper,
/// and T355 is about asking an independent question.
const test_win = if (is_windows) struct {
    const DWORD = windows.DWORD;
    const BOOL = windows.BOOL;
    const HANDLE = windows.HANDLE;

    const PROCESS_QUERY_LIMITED_INFORMATION: DWORD = 0x1000;
    /// `GetExitCodeProcess` reports this while the process is still running.
    const STILL_ACTIVE: DWORD = 259;

    extern "kernel32" fn OpenProcess(dwDesiredAccess: DWORD, bInheritHandle: BOOL, dwProcessId: DWORD) callconv(.winapi) ?HANDLE;
    extern "kernel32" fn GetExitCodeProcess(hProcess: HANDLE, lpExitCode: *DWORD) callconv(.winapi) BOOL;
} else struct {};

/// Does `pid` name a process that is alive right now? Asked of the OS with the
/// cheapest per-platform primitive: `OpenProcess` + `GetExitCodeProcess` on
/// Windows (an openable handle alone is not proof of life — a dead process
/// object stays openable while anything still references it), `kill(pid, 0)` on
/// POSIX.
fn processIsLive(pid: i64) bool {
    if (pid <= 0) return false;
    if (is_windows) {
        // A pid is a DWORD. A value that does not fit one cannot be a pid, and
        // that is exactly the shape of a HANDLE reported as one on 64-bit.
        if (pid > std.math.maxInt(windows.DWORD)) return false;
        const h = test_win.OpenProcess(
            test_win.PROCESS_QUERY_LIMITED_INFORMATION,
            0,
            @intCast(pid),
        ) orelse return false;
        defer windows.CloseHandle(h);
        var code: windows.DWORD = 0;
        if (test_win.GetExitCodeProcess(h, &code) == 0) return false;
        return code == test_win.STILL_ACTIVE;
    }
    posix.kill(@intCast(pid), 0) catch return false;
    return true;
}

test "reportedPid: a process HANDLE becomes the pid behind it, never the handle's own value (T355)" {
    if (!is_windows) return error.SkipZigTest; // POSIX `pid_t` already IS the pid

    const self_pid: i64 = @intCast(windows.GetCurrentProcessId());

    // The pseudo handle is the case that CANNOT come out right by accident: its
    // integer value is 0xFFFF_FFFF_FFFF_FFFF, which is not a pid on any Windows
    // that has ever shipped. The pre-T41 conversion reported `@intFromPtr` of
    // the handle, so it fails this line rather than merely being unlucky.
    const pseudo = windows.GetCurrentProcess();
    const pseudo_value: i64 = @bitCast(@as(u64, @intFromPtr(pseudo)));
    try testing.expectEqual(self_pid, reportedPid(pseudo));
    try testing.expect(reportedPid(pseudo) != pseudo_value);

    // And an ordinary handle, the shape a spawn hands back.
    const h = test_win.OpenProcess(
        test_win.PROCESS_QUERY_LIMITED_INFORMATION,
        0,
        windows.GetCurrentProcessId(),
    ) orelse return error.OpenProcessFailed;
    defer windows.CloseHandle(h);
    try testing.expectEqual(self_pid, reportedPid(h));
    try testing.expect(processIsLive(reportedPid(h)));
}

test "PtySpawner: a real pty child's reported pid names a live process, not its handle (T355)" {
    const alloc = testing.allocator;

    var state = try PtySpawner.init(alloc);
    defer state.deinit();

    // Pin the IN-PROCESS ConPTY arm on Windows, where the holder is the default
    // (T909): the conversion this test is about lives in `spawnFn`, and a
    // holder-backed spawn reports the holder's shell pid instead. The holder's
    // own arm goes through the same `reportedPid` (see `pty_host.zig`).
    if (is_windows) try state.env.put(pty_holder_child.env_var, "0");

    const sp = state.spawner();
    const res = try sp.spawn(.{
        .rows = 24,
        .cols = 80,
        // As in the roundtrip test above: `cat` is not a given on Windows, so
        // drive the default interactive shell there.
        .command = if (is_windows) null else "cat",
    });
    defer res.child.terminate();

    try testing.expect(res.pid > 0);

    // The assertion that was missing for years: ask the OS whether this number
    // means anything. Every earlier check was "non-zero" or "it round-tripped",
    // and the Windows arm shipped the process HANDLE through all of them.
    try testing.expect(processIsLive(res.pid));
}

test "PtyChild: a child that never reads stdin cannot block the writer — or terminate" {
    // The "every pane froze" bug: input was written to the pty on the shared
    // connection thread, and a program that is not reading its terminal fills
    // the line discipline's input queue, after which the write blocks forever.
    const alloc = testing.allocator;
    var spawner = try PtySpawner.init(alloc);
    defer spawner.deinit();

    // `sleep` never reads its terminal; raw mode so nothing is consumed by
    // canonical line editing either. Windows (T1800): `ping` never reads its
    // console input either, so the ConPTY input pipe is left for conhost alone
    // to drain - the same shape, on the pipe both child arms write through.
    const pc = try spawner.spawnChild(.{
        .rows = 24,
        .cols = 80,
        .command = if (is_windows) "ping -n 600 127.0.0.1 >nul" else "stty raw -echo; exec sleep 600",
    });
    var capture: CaptureSink = .{ .alloc = alloc };
    defer capture.deinit();
    pc.child().attach(&capture, CaptureSink.sink, 0x5151);

    // Far more than any pty input queue holds. Every write returns at once.
    // Windows writes 8 MiB: conhost accepts input at ~1.7 MB/s, so 1 MiB took
    // 0.6 s written inline and would pass this bound without the writer
    // thread; 8 MiB took 4.9 s inline (T1800, measured on the box).
    const chunk = [_]u8{'x'} ** 4096;
    const chunks: usize = if (is_windows) 256 * 8 else 256;
    var timer = try std.time.Timer.start();
    var i: usize = 0;
    while (i < chunks) : (i += 1) try pc.child().writeAll(&chunk);
    try testing.expect(timer.read() < 2 * std.time.ns_per_s);

    // And tearing the child down with input still queued (its writer blocked
    // mid-write) completes instead of hanging on the join.
    timer.reset();
    pc.child().terminate();
    try testing.expect(timer.read() < 5 * std.time.ns_per_s);
}

test "PtyChild: SIGNAL terminates the child via its process group" {
    const alloc = testing.allocator;

    var spawner = try PtySpawner.init(alloc);
    defer spawner.deinit();

    // Sink declared before the terminate defer: the unwind must join the
    // reader before freeing the sink buffer (see the OPEN.env test, T89b).
    var capture: CaptureSink = .{ .alloc = alloc };
    defer capture.deinit();

    // A long-lived child so it stays alive until we signal it. Windows has no
    // `sleep` in cmd.exe; `ping -n 31 >nul` is the standing stand-in (T89b).
    const pc = try spawner.spawnChild(.{
        .rows = 24,
        .cols = 80,
        .command = if (is_windows) "ping -n 31 127.0.0.1 >nul" else "sleep 30",
    });
    // Free the child even if an assertion below fails (no leak under the test
    // allocator). terminate() is idempotent with a later explicit call.
    var terminated = false;
    defer if (!terminated) pc.child().terminate();

    pc.child().attach(&capture, CaptureSink.sink, 1);

    // Give the child a beat to complete `setsid` (its pre_exec) so it is the leader
    // of its own process group before we signal the group. We send KILL: it cannot
    // be caught/ignored (an interactive `-i` shell may trap TERM/INT), so it
    // deterministically proves our `signal()` reaches the child's process group.
    std.Thread.sleep(50 * std.time.ns_per_ms);
    try pc.child().signal("KILL");

    var reaped: ?i64 = null;
    var reap_deadline = test_util.Deadline.start("the pty child to exit and be reaped");
    while (reaped == null) {
        if (pc.child().tryWait()) |code| {
            reaped = code;
            break;
        }
        reap_deadline.tick() catch break;
    }
    try testing.expect(reaped != null);
    // POSIX: killed by SIGKILL → 128 + 9 = 137 (shell-convention mapping).
    // Windows: KILL maps to `TerminateProcess(hProcess, 1)` → exit code 1.
    try testing.expectEqual(@as(i64, if (is_windows) 1 else 128 + 9), reaped.?);

    pc.child().terminate();
    terminated = true;
}

/// Records what `tryWait` answers at the moment the reader's EOF nudge (the
/// zero-length sink call) arrives — the one reap check the session store gets.
const NudgeProbe = struct {
    mutex: std.Thread.Mutex = .{},
    pc: ?*PtyChild = null,
    nudged: bool = false,
    reaped_at_nudge: ?i64 = null,

    fn sink(ctx: *anyopaque, channel: u128, bytes: []const u8) void {
        _ = channel;
        if (bytes.len != 0) return;
        const self: *NudgeProbe = @ptrCast(@alignCast(ctx));
        self.mutex.lock();
        defer self.mutex.unlock();
        self.nudged = true;
        self.reaped_at_nudge = self.pc.?.child().tryWait();
    }
    fn wasNudged(self: *NudgeProbe) bool {
        self.mutex.lock();
        defer self.mutex.unlock();
        return self.nudged;
    }
};

test "PtyChild: the EOF nudge finds the exited child reapable" {
    // A pty master reads EOF when the child's last slave fd closes, which the
    // kernel does part-way through exit — BEFORE the process is a zombie
    // `waitpid` can collect. The nudge was the store's only reap check, so a
    // nudge that lost that race left the session `alive` forever behind a dead
    // pty: a pane nothing could type into, its process a zombie.
    if (is_windows) return error.SkipZigTest;
    const alloc = testing.allocator;
    var spawner = try PtySpawner.init(alloc);
    defer spawner.deinit();

    var round: usize = 0;
    while (round < 20) : (round += 1) {
        const pc = try spawner.spawnChild(.{ .rows = 24, .cols = 80, .command = "exit 7" });
        defer pc.child().terminate();
        var probe: NudgeProbe = .{ .pc = pc };
        pc.child().attach(&probe, NudgeProbe.sink, 0x7);

        var nudge_deadline = test_util.Deadline.start("the pty reader's EOF nudge after `exit 7`");
        while (!probe.wasNudged()) nudge_deadline.tick() catch break;
        try testing.expect(probe.wasNudged());
        try testing.expectEqual(@as(?i64, 7), probe.reaped_at_nudge);
    }
}

test "PtyChild (Windows): a ConPTY shell that exits on its own is reapable by tryWait alone (T1798)" {
    // The POSIX fix for a dead, untypeable pane (main c6619717b) leans on the
    // pty reader's EOF. ConPTY never gives one: conhost holds the output pipe
    // open until `ClosePseudoConsole`, so on Windows the store's per-tick
    // `reapExited` sweep is the ONLY thing that notices an exit, and the only
    // question it asks is `tryWait`. Prove that answers from the process handle
    // for an exit nothing typed (a delayed `exit`), and for one whose console
    // is still held open by a grandchild that outlives the shell.
    if (!is_windows) return error.SkipZigTest;
    const alloc = testing.allocator;
    var spawner = try PtySpawner.init(alloc);
    defer spawner.deinit();

    const Case = struct { command: []const u8, code: i64 };
    const cases = [_]Case{
        .{ .command = "ping -n 3 127.0.0.1 >nul & exit 5", .code = 5 },
        .{ .command = "start /b ping -n 6 127.0.0.1 >nul & exit 4", .code = 4 },
    };
    for (cases) |c| {
        var capture: CaptureSink = .{ .alloc = alloc };
        defer capture.deinit();
        const pc = try spawner.spawnChild(.{ .rows = 24, .cols = 80, .command = c.command });
        defer pc.child().terminate();
        pc.child().attach(&capture, CaptureSink.sink, 0x1798);

        // Not yet: the shell is still inside its ping.
        try testing.expectEqual(@as(?i64, null), pc.child().tryWait());

        var reaped: ?i64 = null;
        var deadline = test_util.Deadline.start("a ConPTY shell's own exit to be reapable by tryWait");
        while (reaped == null) {
            reaped = pc.child().tryWait();
            if (reaped == null) deadline.tick() catch break;
        }
        try testing.expectEqual(@as(?i64, c.code), reaped);
        // Reaped once, answered the same forever: the sweep must not see a
        // second exit, and must not lose this one.
        try testing.expectEqual(@as(?i64, c.code), pc.child().tryWait());
    }
}

test "PtyChild (Windows): an ended session gives its shell's process handle back (T3030)" {
    // On Windows `pid` IS the shell's process HANDLE (CommandCore keeps
    // hProcess and closes only hThread), so terminate owns closing it. Before
    // T3030 nothing did: every session that ended on the in-process path left
    // one handle and a retained kernel process object in the agent for the
    // agent's whole life. Count this process's handles around N sessions; a
    // leak of one per session is N, the noise floor is a handful.
    if (!is_windows) return error.SkipZigTest;
    const K = struct {
        extern "kernel32" fn GetProcessHandleCount(
            process: windows.HANDLE,
            count: *windows.DWORD,
        ) callconv(.winapi) windows.BOOL;
    };
    const alloc = testing.allocator;
    var spawner = try PtySpawner.init(alloc);
    defer spawner.deinit();

    // Warm-up session: first-use costs (lazy DLL loads, the job's completion
    // port) are not a per-session leak.
    {
        const pc = try spawner.spawnChild(.{ .rows = 24, .cols = 80, .command = "exit 0" });
        pc.child().terminate();
    }

    var before: windows.DWORD = 0;
    try testing.expect(K.GetProcessHandleCount(windows.GetCurrentProcess(), &before) != 0);
    const n = 12;
    for (0..n) |_| {
        const pc = try spawner.spawnChild(.{ .rows = 24, .cols = 80, .command = "exit 0" });
        pc.child().terminate();
    }
    var after: windows.DWORD = 0;
    try testing.expect(K.GetProcessHandleCount(windows.GetCurrentProcess(), &after) != 0);
    const grew: i64 = @as(i64, after) - @as(i64, before);
    if (grew >= n / 2) std.debug.print(
        "T3030: {d} sessions grew the handle count by {d} ({d} -> {d})\n",
        .{ n, grew, before, after },
    );
    try testing.expect(grew < n / 2);
}

test "PtyJob (Windows): the shell AND what it starts are opted out of efficiency mode (T3239)" {
    // The opt-out is not inherited, so the job's NEW_PROCESS watch is the only
    // thing that reaches a pane's programs. Both ways a process joins the job
    // are covered here: the shell by assignment, the ping it runs by creation.
    if (!is_windows) return error.SkipZigTest;
    const alloc = testing.allocator;
    var spawner = try PtySpawner.init(alloc);
    defer spawner.deinit();

    const pc = try spawner.spawnChild(.{ .rows = 24, .cols = 80, .command = "ping -n 30 127.0.0.1 >nul" });
    defer pc.child().terminate();
    if (PtyJob.get() == null) return error.SkipZigTest; // no job on this box: nothing to watch
    const shell_pid: i64 = @intCast(reportedPid(pc.pid));

    var shell_ok = false;
    var child_ok = false;
    var deadline = test_util.Deadline.start("the PTY job's watch to opt the shell and its ping out of power throttling");
    while (!(shell_ok and child_ok)) {
        shell_ok = internal_os.power.throttlingDisabled(pc.pid) orelse false;
        child_ok = false;
        if (proc.snapshotParents(alloc)) |m| {
            var map = m;
            defer map.deinit(alloc);
            var it = map.iterator();
            while (it.next()) |e| {
                if (e.value_ptr.* != shell_pid) continue;
                const h = win_job.OpenProcess(0x1000, windows.FALSE, @intCast(e.key_ptr.*)) orelse continue;
                defer windows.CloseHandle(h);
                if (internal_os.power.throttlingDisabled(h) orelse false) child_ok = true;
            }
        }
        if (!(shell_ok and child_ok)) deadline.tick() catch break;
    }
    try testing.expect(shell_ok);
    try testing.expect(child_ok);
}

test "PtySpawner: the agent's private control vars never reach a child's env" {
    const alloc = testing.allocator;
    var env = std.process.EnvMap.init(alloc);
    defer env.deinit();
    for (PtySpawner.agent_private_env) |key| try env.put(key, "/leaked");
    try env.put("HOME", "/Users/x");
    try env.put("GHOSTTY_AGENT_RING_BYTES", "1048576"); // not private: kept

    PtySpawner.scrubAgentPrivateEnv(&env);

    for (PtySpawner.agent_private_env) |key| try testing.expect(env.get(key) == null);
    try testing.expectEqualStrings("/Users/x", env.get("HOME").?);
    try testing.expect(env.get("GHOSTTY_AGENT_RING_BYTES") != null);

    // And the real spawner applies it to the env it inherited.
    var spawner = try PtySpawner.init(alloc);
    defer spawner.deinit();
    for (PtySpawner.agent_private_env) |key| try testing.expect(spawner.env.get(key) == null);
}
