//! Windows crash capture (T1355): the Windows-native counterpart of the
//! Sentry native handler the macOS build runs.
//!
//! Sentry's native SDK does not build for this target, so until this module
//! a Ghoztty that died on Windows left nothing a user could send: the window
//! was gone and no file anywhere said why. The concept travels even though
//! the mechanism cannot. An unhandled-exception filter writes two files into
//! the same crash directory the Mac build uses (`crash.defaultDir`, which
//! `ghoztty +crash-report` already lists):
//!
//!   <stamp>-<pid>.txt  the exception code, faulting address and module,
//!                      thread, build - readable without any tooling
//!   <stamp>-<pid>.dmp  a minidump (`MiniDumpWriteDump`, dbghelp.dll) that a
//!                      debugger opens with every thread's stack
//!
//! Rules the crash path keeps:
//!
//! - Nothing allocates after `init`. The directory path is resolved once,
//!   into a static UTF-16 buffer, and the crash path only appends a
//!   timestamp and a pid to it.
//! - dbghelp.dll is loaded at crash time, not at startup: loading it costs
//!   about 1.3 ms, and `init` runs in every process including each CLI verb.
//!   Loading a library takes the loader lock, so a crash on a thread that
//!   already holds it (a fault inside DllMain) skips the dump and the module
//!   lookup and still writes the text report.
//! - The work runs on a fresh helper thread, so a stack overflow - which
//!   leaves the faulting thread a few pages of stack - still gets a report.
//!   The crashing thread waits for it, bounded, so a wedged dbghelp cannot
//!   keep a dead process alive forever.
//! - The filter returns `EXCEPTION_CONTINUE_SEARCH`: this makes a death
//!   legible, it does not make it survivable. Windows error reporting, any
//!   debugger and any LocalDumps rule see exactly what they saw before, and
//!   the process still exits with the exception code.
//!
//! Panics (T2244). A Zig panic raises no exception of its own: the default
//! handler prints and calls `abort`, which in a shipping build is
//! `ExitProcess(3)` - no filter runs and the report folder stays empty. So
//! the root's panic handler (`src/main.zig`) calls `panic` below, which
//! prints the message and stack the way the default does and then raises
//! `windows_report.code_panic` carrying the message. That reaches this filter
//! and the exit ledger's exactly like a fault, so a panic on the GUI,
//! renderer or IO thread gets a report naming the message and the thread.
//!
//! Hangs (T4104). `writeHangReport` writes the same three files for a GUI
//! thread that stopped answering, from the in-process freeze watchdog
//! (`apprt/win32/hang_watchdog.zig`) while the process is still alive: the
//! text report says `kind=hang` and names the stuck thread, the dump has no
//! exception record, and the upload tags it `report_kind=hang`.
//!
//! What it does not catch: in Debug and ReleaseSafe builds Zig's own
//! vectored handler turns an access violation into a panic before any
//! unhandled-exception filter runs - which, since T2244, is reported as a
//! panic. Shipping builds are ReleaseFast and have no such handler, so every
//! fault reaches this filter as itself. `test\win32\crash-report.ps1`
//! crashes the app on purpose through the stock `crash:main`, `crash:render`
//! and `crash:io` binding actions.

const std = @import("std");
const builtin = @import("builtin");
const build_config = @import("../build_config.zig");
const dir = @import("dir.zig");
const report = @import("windows_report.zig");
const sentry = @import("sentry.zig");
const log_rotate = @import("../os/log_rotate.zig");
const gl_report = @import("../renderer/gl_report.zig");
const minidump_redact = @import("minidump_redact.zig");

const windows = std.os.windows;
const Allocator = std.mem.Allocator;
const log = std.log.scoped(.crash);

const HANDLE = windows.HANDLE;
const HMODULE = windows.HMODULE;
const BOOL = windows.BOOL;
const DWORD = windows.DWORD;
const EXCEPTION_POINTERS = windows.EXCEPTION_POINTERS;

pub const TOP_LEVEL_EXCEPTION_FILTER = *const fn (
    ?*EXCEPTION_POINTERS,
) callconv(.winapi) i32;

const EXCEPTION_CONTINUE_SEARCH: i32 = 0;
const EXCEPTION_NONCONTINUABLE: DWORD = 0x1;

/// How long the crashing thread waits for the report thread. A minidump of a
/// large process writes in well under a second; this is the bound on a
/// dbghelp that never returns, not an expected duration.
const report_timeout_ms: DWORD = 30_000;

/// The report thread's stack. MiniDumpWriteDump walks every thread's stack
/// and needs room of its own; the default would do, but naming it keeps the
/// helper independent of the linker's default reserve.
const report_stack_bytes: usize = 512 * 1024;

/// `<crash dir>\` as UTF-16, NUL-free; `crash_dir_len` code units are valid.
var crash_dir_w: [512]u16 = undefined;
var crash_dir_len: usize = 0;
/// Length of the parent (`...\ghostty`) within `crash_dir_w`, so the crash
/// path can create both levels with CreateDirectoryW and no allocation.
var parent_len: usize = 0;

var installed: bool = false;
var prev_filter: ?TOP_LEVEL_EXCEPTION_FILTER = null;

/// Set by the first crashing thread; a second thread faulting while the
/// first is still reporting goes straight on to the previous filter.
var reporting = std.atomic.Value(bool).init(false);

/// Handed to the report thread. Only written by the thread that won
/// `reporting`, before it starts the helper.
var crash_info: ?*EXCEPTION_POINTERS = null;
var crash_thread: DWORD = 0;
/// The crashing thread's kind (`crash.sentry.thread_state`, a threadlocal,
/// so read on the crashing thread before the helper starts).
var crash_thread_kind: ?[]const u8 = null;

/// The thread `init` ran on - the GUI thread in the app - so a crash there
/// is named `main` even when no surface callback set `thread_state`.
var main_thread: DWORD = 0;

/// `GetTickCount64` when `init` ran, for the report's `uptime_s`.
var start_tick: u64 = 0;

/// `%LOCALAPPDATA%\ghoztty\` as UTF-16 (T4102): where the app log and the
/// exit ledger live, so the crash path can copy their tails beside the report
/// without allocating. Zero length when LOCALAPPDATA is unset or too long.
var appdata_w: [400]u16 = undefined;
var appdata_len: usize = 0;

/// The app log and exit ledger file names. The ledger's debug split mirrors
/// `apprt/win32/exit_reason.zig`'s `ledgerPath`, which the crash package
/// cannot import (it is below the apprt).
const log_name = log_rotate.live_name;
const ledger_name = if (build_config.is_debug) "exit-log-debug.txt" else "exit-log.txt";

/// Facts the running app sets as it learns them (T4102); see
/// `windows_report.Context`.
var context: report.Context = .{};

/// Where a tail is read into on the crash path. Static, so the crash path
/// neither allocates nor needs a large stack.
var tail_buf: [report.log_tail_bytes]u8 = undefined;

/// Record a fact for any later crash report (T4102): the agent build, whether
/// this launch followed an update. Safe from any thread; a value longer than
/// `Context.value_max` is cut.
pub fn setContext(key: report.Context.Key, value: []const u8) void {
    context.set(key, value);
}

/// Per-thread panic depth: a panic raised while this thread is already
/// inside `panic` (a fault in the stack dump, say) goes straight to the
/// default handler instead of round again.
threadlocal var panic_depth: u8 = 0;

/// Resolve the crash directory and install the filter. Cheap enough for
/// every process: one environment read, one path join and one syscall.
pub fn init(gpa: Allocator) !void {
    if (installed) return;

    const d = try dir.defaultDir(gpa);
    defer gpa.free(d.path);

    // Room for `\` + a 32-unit file name + NUL must remain after the dir.
    const n = std.unicode.calcUtf16LeLen(d.path) catch return error.InvalidCrashDir;
    if (n + 40 > crash_dir_w.len) return error.CrashDirTooLong;
    crash_dir_len = std.unicode.utf8ToUtf16Le(&crash_dir_w, d.path) catch
        return error.InvalidCrashDir;
    if (std.fs.path.dirname(d.path)) |parent| {
        parent_len = std.unicode.calcUtf16LeLen(parent) catch 0;
    }

    start_tick = GetTickCount64();
    if (std.process.getenvW(std.unicode.utf8ToUtf16LeStringLiteral("LOCALAPPDATA"))) |la| {
        const suffix = std.unicode.utf8ToUtf16LeStringLiteral("\\ghoztty\\");
        // Room for the longest file name we append, plus its NUL.
        if (la.len + suffix.len + 32 < appdata_w.len) {
            @memcpy(appdata_w[0..la.len], la);
            @memcpy(appdata_w[la.len..][0..suffix.len], suffix);
            appdata_len = la.len + suffix.len;
        }
    }
    context.set(.just_updated, "no");

    main_thread = GetCurrentThreadId();
    prev_filter = SetUnhandledExceptionFilter(onUnhandled);
    installed = true;
    log.debug("crash reports go to {s}", .{d.path});
}

/// Deliberately leaves the filter installed. By the time global state is torn
/// down the app's exit ledger (`apprt/win32/exit_reason.zig`) has installed
/// its own filter on top of this one, so restoring ours would unhook that one
/// too, and a crash during teardown is still a crash worth a report.
pub fn deinit() void {}

/// The panic handler's Windows half (T2244); see the module header. Prints
/// what `std.debug.defaultPanic` prints, then raises `code_panic` so the
/// unhandled-exception filters write the report and the ledger line. Falls
/// back to the default handler when there is no filter to reach (`init`
/// never ran, as in a CLI verb that skipped it) or on a nested panic.
pub fn panic(msg: []const u8, first_trace_addr: ?usize) noreturn {
    @branchHint(.cold);
    if (!installed or panic_depth != 0) std.debug.defaultPanic(msg, first_trace_addr);
    panic_depth = 1;

    {
        const stderr = std.debug.lockStderrWriter(&.{});
        defer std.debug.unlockStderrWriter();
        stderr.print("thread {d} panic: {s}\n", .{ GetCurrentThreadId(), msg }) catch {};
    }
    std.debug.dumpCurrentStackTrace(first_trace_addr orelse @returnAddress());

    const params = [report.panic_param_count]usize{
        @intFromPtr(msg.ptr),
        msg.len,
        first_trace_addr orelse @returnAddress(),
    };
    RaiseException(report.code_panic, EXCEPTION_NONCONTINUABLE, params.len, &params);

    // Unreachable unless something swallowed the exception; still die.
    std.debug.defaultPanic(msg, first_trace_addr);
}

fn threadKind() ?[]const u8 {
    if (sentry.thread_state) |ts| return @tagName(ts.type);
    if (GetCurrentThreadId() == main_thread) return "main";
    return null;
}

/// Take `reporting` for a crash. A hang report in flight (T4104) holds it
/// only for as long as one dump takes, so a crash that lands meanwhile waits
/// for it - bounded - rather than losing its own report to a report about a
/// process that was, until then, still alive.
fn takeForCrash() bool {
    var waited: u32 = 0;
    while (true) {
        if (reporting.cmpxchgStrong(false, true, .acq_rel, .acquire) == null) return true;
        // `writeHangReport` releases `reporting` before `hang_writing`, so a
        // hang that finished between the failed exchange and this read is
        // caught by the retry below, not mistaken for a second crash.
        if (!hang_writing.load(.acquire) or waited >= hang_wait_polls) {
            return reporting.cmpxchgStrong(false, true, .acq_rel, .acquire) == null;
        }
        Sleep(hang_wait_poll_ms);
        waited += 1;
    }
}

fn onUnhandled(info: ?*EXCEPTION_POINTERS) callconv(.winapi) i32 {
    if (takeForCrash()) {
        crash_info = info;
        crash_thread = GetCurrentThreadId();
        crash_thread_kind = threadKind();

        if (holdsLoaderLock()) {
            // A new thread's DLL_THREAD_ATTACH would wait on the lock this
            // thread holds, so write the text report right here instead.
            writeReport(false, .crash);
        } else if (CreateThread(null, report_stack_bytes, reportThread, null, 0, null)) |h| {
            _ = WaitForSingleObject(h, report_timeout_ms);
            _ = CloseHandle(h);
        } else {
            writeReport(true, .crash);
        }
    }

    if (prev_filter) |f| return f(info);
    return EXCEPTION_CONTINUE_SEARCH;
}

fn reportThread(_: windows.LPVOID) callconv(.winapi) DWORD {
    writeReport(true, .crash);
    return 0;
}

/// A hang report's subject (T4104): the thread that stopped answering and
/// for how long.
pub const Hang = struct {
    thread: DWORD,
    hung_ms: u64,
};

/// Set while `writeHangReport` runs; see `takeForCrash`.
var hang_writing = std.atomic.Value(bool).init(false);
const hang_wait_poll_ms: DWORD = 100;
const hang_wait_polls: u32 = 100;

/// dbghelp.dll, loaded ahead of any hang by `preloadDumpWriter`.
var dbghelp_preloaded: ?HMODULE = null;

/// Load dbghelp.dll ahead of a hang report. The report is written while some
/// thread is wedged - possibly one holding the loader lock, which
/// `LoadLibraryExW` would then wait on forever. The freeze watchdog calls this
/// at the first unanswered probe, seconds before the report is due, so a
/// healthy run never loads it (startup pays nothing for the dump writer,
/// `test\win32\crash-report.ps1` section A) and a hang usually finds it
/// loaded. Skipped while any thread holds the loader lock.
pub fn preloadDumpWriter() void {
    if (dbghelp_preloaded != null) return;
    if (@intFromPtr(windows.peb().LoaderLock.OwningThread) != 0) return;
    dbghelp_preloaded = LoadLibraryExW(
        std.unicode.utf8ToUtf16LeStringLiteral("dbghelp.dll"),
        null,
        LOAD_LIBRARY_SEARCH_SYSTEM32,
    );
}

/// Write a hang report (T4104): `<stamp>-<pid>.txt` with `kind=hang`, the
/// redacted `.dmp` of every thread as it stands, and the `.log` tail, into
/// the same crash directory - so `+crash-report --send` and the launch-time
/// send carry it exactly like a crash, tagged `report_kind=hang`.
///
/// Called from the freeze watchdog's own thread while the hung thread is
/// still stuck. Returns false when nothing was written: no crash dir, or a
/// crash is being reported right now (that report is the better one).
pub fn writeHangReport(h: Hang) bool {
    if (!installed or crash_dir_len == 0) return false;
    hang_writing.store(true, .release);
    defer hang_writing.store(false, .release);
    if (reporting.cmpxchgStrong(false, true, .acq_rel, .acquire) != null) return false;
    // Released before `hang_writing` (the deferred store above runs after
    // this one): `takeForCrash` relies on that order.
    defer reporting.store(false, .release);

    // A thread holding the loader lock may be the hung one; dbghelp's module
    // walk would then wait on it too. Write the text report alone.
    const lock_owner = @intFromPtr(windows.peb().LoaderLock.OwningThread);
    writeReport(lock_owner == 0, .{ .hang = h });
    return true;
}

/// Write a problem report (T4113, Report a Problem): `<stem>.txt` with
/// `kind=feedback` and the user's note, plus the `.log` tail, into the crash
/// directory - no dump, since nothing crashed. The launch-time sender and
/// `+crash-report --send` carry it like any other pending report; the upload
/// sends it as an event (`upload.writeFeedbackEnvelope`).
///
/// Called on the GUI thread when the user answers the dialog. Returns the
/// report's stem in `out`, or null when nothing was written: no crash dir,
/// or a crash or hang report is being written right now.
pub fn writeFeedbackReport(note: []const u8, out: []u8) ?[]const u8 {
    if (!installed or crash_dir_len == 0) return null;
    if (reporting.cmpxchgStrong(false, true, .acq_rel, .acquire) != null) return null;
    defer reporting.store(false, .release);
    last_base_len = 0;
    writeReport(true, .{ .feedback = note });
    if (last_base_len == 0 or last_base_len > out.len) return null;
    @memcpy(out[0..last_base_len], last_base_buf[0..last_base_len]);
    return out[0..last_base_len];
}

/// What a report is about, for `writeReport`.
const Subject = union(enum) {
    crash,
    hang: Hang,
    /// The user's note (T4113).
    feedback: []const u8,
};

/// The stem `writeReport` last used, read back by `writeFeedbackReport`
/// while it still holds `reporting`.
var last_base_buf: [64]u8 = undefined;
var last_base_len: usize = 0;

/// Problem reports in this process so far: two sent within one second would
/// otherwise share a stem, and the first one's `.sent` marker would then
/// claim the second.
var feedback_seq: u32 = 0;

/// Does the current thread own the process loader lock? Read straight from
/// the PEB: the lock's `OwningThread` holds the owner's thread id.
fn holdsLoaderLock() bool {
    const owner = @intFromPtr(windows.peb().LoaderLock.OwningThread);
    return owner == GetCurrentThreadId();
}

fn writeReport(loader_ok: bool, subject: Subject) void {
    const hang: ?Hang = switch (subject) {
        .hang => |h| h,
        else => null,
    };
    if (crash_dir_len == 0) return;

    var st: SYSTEMTIME = undefined;
    GetSystemTime(&st);
    var time_buf: [32]u8 = undefined;
    const time = std.fmt.bufPrint(
        &time_buf,
        "{d:0>4}-{d:0>2}-{d:0>2}T{d:0>2}:{d:0>2}:{d:0>2}.{d:0>3}Z",
        .{ st.wYear, st.wMonth, st.wDay, st.wHour, st.wMinute, st.wSecond, st.wMilliseconds },
    ) catch "";

    const pid = windows.GetCurrentProcessId();
    var base_buf: [40]u8 = undefined;
    var base = report.baseName(&base_buf, st.wYear, st.wMonth, st.wDay, st.wHour, st.wMinute, st.wSecond, pid);
    if (base.len == 0) return;
    var fb_buf: [64]u8 = undefined;
    if (subject == .feedback) {
        feedback_seq += 1;
        base = std.fmt.bufPrint(&fb_buf, "{s}-report{d}", .{ base, feedback_seq }) catch return;
    }
    @memcpy(last_base_buf[0..base.len], base);
    last_base_len = base.len;

    ensureDir();

    var fields: report.Fields = .{
        .build = build_config.version_string,
        .mode = @tagName(builtin.mode),
        .time = time,
        .pid = pid,
        .thread = crash_thread,
        .thread_kind = crash_thread_kind,
        .code = 0,
        .address = 0,
        .dump = .{ .skipped = "no exception record" },
    };
    if (hang) |h| {
        fields.kind = .hang;
        fields.hung_ms = h.hung_ms;
        fields.thread = h.thread;
        fields.thread_kind = if (h.thread == main_thread) "main" else null;
    }
    if (subject == .feedback) {
        fields.kind = .feedback;
        fields.note = subject.feedback;
        fields.thread = GetCurrentThreadId();
        fields.thread_kind = threadKind();
        fields.dump = .{ .skipped = "a problem report has no dump" };
    }

    // A hang has no exception: the dump is taken of every thread as it
    // stands, and the stuck thread's stack is the answer.
    const info: ?*EXCEPTION_POINTERS = if (subject == .crash) crash_info else null;
    if (info) |p| {
        const rec: *const windows.EXCEPTION_RECORD = p.ExceptionRecord;
        fields.code = rec.ExceptionCode;
        const params = rec.ExceptionInformation[0..@min(rec.NumberParameters, rec.ExceptionInformation.len)];
        fields.address = report.crashAddress(rec.ExceptionCode, params, @intFromPtr(rec.ExceptionAddress));
        if (rec.ExceptionCode == report.code_access_violation and rec.NumberParameters >= 2) {
            fields.access = report.Access.fromInformation(
                rec.ExceptionInformation[0],
                rec.ExceptionInformation[1],
            );
        }
        if (rec.ExceptionCode == report.code_panic and rec.NumberParameters >= report.panic_param_count) {
            // `panic` put these here from a live slice on the crashing
            // thread's stack, which is parked in RaiseException until the
            // filter returns.
            const ptr = rec.ExceptionInformation[report.panic_param_msg_ptr];
            const len = rec.ExceptionInformation[report.panic_param_msg_len];
            if (ptr != 0) fields.message = @as([*]const u8, @ptrFromInt(ptr))[0..len];
        }
    }

    var module_buf: [1024]u8 = undefined;
    if (loader_ok and fields.address != 0) {
        if (moduleOf(fields.address, &module_buf)) |m| {
            fields.module = m.path;
            fields.module_base = m.base;
        }
    }

    var dump_name_buf: [48]u8 = undefined;
    if (!loader_ok) {
        fields.dump = .{ .skipped = if (hang != null)
            "loader lock held while the app was hung"
        else
            "loader lock held by the crashing thread" };
    } else if (info != null or hang != null) {
        if (std.fmt.bufPrint(&dump_name_buf, "{s}.dmp", .{base})) |dump_name| {
            fields.dump = if (writeDump(dump_name, info)) |why|
                .{ .skipped = why }
            else
                .{ .written = dump_name };
        } else |_| {}
    }

    // The log tail (T4102): what the app was doing up to the moment it died,
    // copied now because a send can come long after the log has rotated.
    var log_name_buf: [48]u8 = undefined;
    if (std.fmt.bufPrint(&log_name_buf, "{s}.log", .{base})) |n| {
        fields.log = if (writeLogTail(n)) |why| .{ .skipped = why } else .{ .written = n };
    } else |_| {}

    // Context (T4102).
    fields.commit = build_config.version.build;
    fields.channel = @tagName(build_config.release_channel);
    var os_buf: [32]u8 = undefined;
    var ver: windows.RTL_OSVERSIONINFOW = undefined;
    ver.dwOSVersionInfoSize = @sizeOf(windows.RTL_OSVERSIONINFOW);
    if (windows.ntdll.RtlGetVersion(&ver) == .SUCCESS) {
        fields.os_build = std.fmt.bufPrint(&os_buf, "{d}.{d}.{d}", .{
            ver.dwMajorVersion, ver.dwMinorVersion, ver.dwBuildNumber,
        }) catch null;
    }
    if (start_tick != 0) fields.uptime_ms = GetTickCount64() -% start_tick;
    const monitors = GetSystemMetrics(SM_CMONITORS);
    if (monitors > 0) fields.monitors = @intCast(monitors);
    const dpi = GetDpiForSystem();
    if (dpi > 0) fields.dpi = dpi;
    if (gl_report.peekForCrash()) |gl| {
        if (gl.renderer.len > 0) fields.gpu = gl.renderer.slice();
        if (gl.vendor.len > 0) fields.gpu_vendor = gl.vendor.slice();
        if (gl.version.len > 0) fields.gpu_driver = gl.version.slice();
    }
    var ctx_entries: [report.Context.max_entries]report.Context.Entry = undefined;
    fields.context = context.entries(&ctx_entries);

    var text_buf: [4096]u8 = undefined;
    const text = report.format(&text_buf, fields);
    var name_buf: [48]u8 = undefined;
    const name = std.fmt.bufPrint(&name_buf, "{s}.txt", .{base}) catch return;
    writeFile(name, text);
}

/// Create `...\ghostty` and `...\ghostty\crash`; both may already exist.
fn ensureDir() void {
    var path: [crash_dir_w.len]u16 = undefined;
    if (parent_len > 0 and parent_len < crash_dir_len) {
        @memcpy(path[0..parent_len], crash_dir_w[0..parent_len]);
        path[parent_len] = 0;
        _ = CreateDirectoryW(@ptrCast(&path), null);
    }
    @memcpy(path[0..crash_dir_len], crash_dir_w[0..crash_dir_len]);
    path[crash_dir_len] = 0;
    _ = CreateDirectoryW(@ptrCast(&path), null);
}

/// `<crash dir>\<name>` as a NUL-terminated UTF-16 path in `out`.
fn filePath(out: *[crash_dir_w.len]u16, name: []const u8) ?[*:0]const u16 {
    if (crash_dir_len + 1 + name.len + 1 > out.len) return null;
    @memcpy(out[0..crash_dir_len], crash_dir_w[0..crash_dir_len]);
    var i = crash_dir_len;
    out[i] = '\\';
    i += 1;
    // File names here are ASCII by construction (baseName + an extension).
    for (name) |c| {
        out[i] = c;
        i += 1;
    }
    out[i] = 0;
    return @ptrCast(out);
}

fn createFile(name: []const u8) ?HANDLE {
    return createFileAccess(name, windows.GENERIC_WRITE);
}

fn createFileAccess(name: []const u8, access: DWORD) ?HANDLE {
    var path: [crash_dir_w.len]u16 = undefined;
    const p = filePath(&path, name) orelse return null;
    const h = CreateFileW(
        p,
        access,
        windows.FILE_SHARE_READ,
        null,
        windows.CREATE_ALWAYS,
        windows.FILE_ATTRIBUTE_NORMAL,
        null,
    );
    if (h == windows.INVALID_HANDLE_VALUE) return null;
    return h;
}

fn writeFile(name: []const u8, bytes: []const u8) void {
    const h = createFile(name) orelse return;
    defer _ = CloseHandle(h);
    var wrote: DWORD = 0;
    _ = WriteFile(h, bytes.ptr, @intCast(bytes.len), &wrote, null);
}

/// Copy the tails of the app log and the exit ledger into `<crash dir>\<name>`
/// (T4102), each under a `== <file> (...) ==` header. Returns null when at
/// least one was copied, or why there is no file. The exit ledger's own
/// filter runs before this one, so its tail already holds this crash's line.
fn writeLogTail(name: []const u8) ?[]const u8 {
    if (appdata_len == 0) return "LOCALAPPDATA is not set";
    var out: ?HANDLE = null;
    defer if (out) |h| {
        _ = CloseHandle(h);
    };

    const sources = [_]struct { file: []const u8, max: usize }{
        .{ .file = log_name, .max = report.log_tail_bytes },
        .{ .file = ledger_name, .max = report.ledger_tail_bytes },
    };
    for (sources) |s| {
        const got = readTail(s.file, tail_buf[0..s.max]) orelse continue;
        if (out == null) out = createFile(name) orelse return "could not create the log file";
        var hb: [96]u8 = undefined;
        const body = got.bytes[report.tailStart(got.bytes, got.truncated)..];
        const head = report.tailHeader(&hb, s.file, body.len, got.truncated);
        var wrote: DWORD = 0;
        _ = WriteFile(out.?, head.ptr, @intCast(head.len), &wrote, null);
        _ = WriteFile(out.?, body.ptr, @intCast(body.len), &wrote, null);
        _ = WriteFile(out.?, "\r\n", 2, &wrote, null);
    }
    if (out == null) return "no app log or exit ledger to copy";
    return null;
}

const Tail = struct { bytes: []const u8, truncated: bool };

/// The last `buf.len` bytes of `%LOCALAPPDATA%\ghoztty\<file>`, or null when
/// it cannot be opened. Shared for reading and writing, since the app (and
/// every other Ghoztty process) may be appending to it right now.
fn readTail(file: []const u8, buf: []u8) ?Tail {
    var path: [appdata_w.len]u16 = undefined;
    if (appdata_len + file.len + 1 > path.len) return null;
    @memcpy(path[0..appdata_len], appdata_w[0..appdata_len]);
    for (file, 0..) |c, i| path[appdata_len + i] = c;
    path[appdata_len + file.len] = 0;

    const h = CreateFileW(
        @ptrCast(&path),
        windows.GENERIC_READ,
        windows.FILE_SHARE_READ | windows.FILE_SHARE_WRITE | windows.FILE_SHARE_DELETE,
        null,
        windows.OPEN_EXISTING,
        windows.FILE_ATTRIBUTE_NORMAL,
        null,
    );
    if (h == windows.INVALID_HANDLE_VALUE) return null;
    defer _ = CloseHandle(h);

    var size: i64 = 0;
    if (GetFileSizeEx(h, &size) == 0) return null;
    const truncated = size > buf.len;
    if (truncated) {
        if (SetFilePointerEx(h, size - @as(i64, @intCast(buf.len)), null, FILE_BEGIN) == 0) return null;
    }
    var total: usize = 0;
    while (total < buf.len) {
        var got: DWORD = 0;
        const want: DWORD = @intCast(@min(buf.len - total, std.math.maxInt(DWORD)));
        if (ReadFile(h, buf[total..].ptr, want, &got, null) == 0 or got == 0) break;
        total += got;
    }
    return .{ .bytes = buf[0..total], .truncated = truncated };
}

/// Write the minidump. Returns null on success, or why there is none.
fn writeDump(name: []const u8, info: ?*EXCEPTION_POINTERS) ?[]const u8 {
    const lib = dbghelp_preloaded orelse LoadLibraryExW(
        std.unicode.utf8ToUtf16LeStringLiteral("dbghelp.dll"),
        null,
        LOAD_LIBRARY_SEARCH_SYSTEM32,
    ) orelse return "dbghelp.dll did not load";
    const proc = GetProcAddress(lib, "MiniDumpWriteDump") orelse
        return "dbghelp.dll has no MiniDumpWriteDump";
    const write_dump: MiniDumpWriteDumpFn = @ptrCast(proc);

    const h = createFileAccess(name, windows.GENERIC_READ | windows.GENERIC_WRITE) orelse
        return "could not create the dump file";
    var closed = false;
    defer if (!closed) {
        _ = CloseHandle(h);
    };

    var exc_storage: MINIDUMP_EXCEPTION_INFORMATION = undefined;
    const exc: ?*MINIDUMP_EXCEPTION_INFORMATION = if (info) |p| e: {
        exc_storage = .{ .ThreadId = crash_thread, .ExceptionPointers = p, .ClientPointers = 0 };
        break :e &exc_storage;
    } else null;
    const ok = write_dump(
        GetCurrentProcess(),
        windows.GetCurrentProcessId(),
        h,
        dump_type,
        exc,
        null,
        null,
    );
    if (ok == 0) return "MiniDumpWriteDump failed";

    // T4102: take terminal text out of the stacks and registers before the
    // file is closed. Mapped, so the crash path allocates nothing. A dump
    // that cannot be redacted is deleted rather than left to be sent.
    if (redactMapped(h)) |why| {
        _ = CloseHandle(h);
        closed = true;
        var path: [crash_dir_w.len]u16 = undefined;
        if (filePath(&path, name)) |p| _ = DeleteFileW(p);
        return why;
    }
    return null;
}

fn redactMapped(h: HANDLE) ?[]const u8 {
    var size: i64 = 0;
    if (GetFileSizeEx(h, &size) == 0 or size <= 0) return "the dump could not be redacted (no size)";
    const mapping = CreateFileMappingW(h, null, PAGE_READWRITE, 0, 0, null) orelse
        return "the dump could not be redacted (no mapping)";
    defer _ = CloseHandle(mapping);
    const view = MapViewOfFile(mapping, FILE_MAP_WRITE, 0, 0, 0) orelse
        return "the dump could not be redacted (no view)";
    defer _ = UnmapViewOfFile(view);
    const bytes = @as([*]u8, @ptrCast(view))[0..@intCast(size)];
    _ = minidump_redact.redact(bytes) catch return "the dump could not be redacted (unreadable)";
    _ = FlushViewOfFile(view, 0);
    return null;
}

const Module = struct { path: []const u8, base: usize };

fn moduleOf(address: usize, buf: []u8) ?Module {
    var hmod: ?HMODULE = null;
    if (GetModuleHandleExW(
        GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
        @ptrFromInt(address),
        &hmod,
    ) == 0) return null;
    const m = hmod orelse return null;

    var wide: [512]u16 = undefined;
    const n = GetModuleFileNameW(m, &wide, wide.len);
    if (n == 0 or n >= wide.len) return null;
    const len = std.unicode.utf16LeToUtf8(buf, wide[0..n]) catch return null;
    return .{ .path = buf[0..len], .base = @intFromPtr(m) };
}

// Thread info and unloaded modules make the dump answer "which thread, and
// what had just been unloaded". What it must NOT carry is anything the user
// typed or saw (T4102): these dumps leave the machine (`+crash-report
// --send`), so the dump is redacted at the source.
//
//  - No MiniDumpWithIndirectlyReferencedMemory (0x40), which T1355 took: it
//    copies the memory each stack's pointers point at, and a pointer into a
//    page of the terminal grid or a PTY buffer brings that text along.
//  - Stacks are always in a minidump, and stack memory is where text sits in
//    transit: the PTY reader's read buffer is a stack array. dbghelp's
//    MiniDumpFilterMemory (0x08) was measured leaving that buffer intact, so
//    it is not used; `minidump_redact.redact` runs over the written file
//    instead (see `writeDump`) and keeps only what a stack walk needs.
//
// The cost is local variable VALUES in a debugger; the stacks, modules,
// return addresses and exception record - what groups and explains a crash -
// stay. Full memory is never taken: a large scrollback would make a dump the
// size of the heap, and it is exactly the content this must not ship.
pub const dump_type: DWORD = 0x00000020 | // MiniDumpWithUnloadedModules
    0x00001000; // MiniDumpWithThreadInfo

// ---------------------------------------------------------------------
// Win32 declarations std does not carry (or carries with an asserting
// wrapper that has no place on a crash path).
// ---------------------------------------------------------------------

const LOAD_LIBRARY_SEARCH_SYSTEM32: DWORD = 0x00000800;
const GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT: DWORD = 0x00000002;
const GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS: DWORD = 0x00000004;
const FILE_BEGIN: DWORD = 0;
const PAGE_READWRITE: DWORD = 0x04;
const FILE_MAP_WRITE: DWORD = 0x0002;
const SM_CMONITORS: i32 = 80;

const SYSTEMTIME = extern struct {
    wYear: u16,
    wMonth: u16,
    wDayOfWeek: u16,
    wDay: u16,
    wHour: u16,
    wMinute: u16,
    wSecond: u16,
    wMilliseconds: u16,
};

/// dbghelp.h declares the MINIDUMP structures under `#pragma pack(4)`, so
/// on x64 the pointer sits at offset 4 and the struct is 16 bytes.
const MINIDUMP_EXCEPTION_INFORMATION = extern struct {
    ThreadId: DWORD,
    ExceptionPointers: *EXCEPTION_POINTERS align(4),
    ClientPointers: BOOL,
};

comptime {
    if (@sizeOf(usize) == 8) std.debug.assert(@sizeOf(MINIDUMP_EXCEPTION_INFORMATION) == 16);
}

const MiniDumpWriteDumpFn = *const fn (
    hProcess: HANDLE,
    ProcessId: DWORD,
    hFile: HANDLE,
    DumpType: DWORD,
    ExceptionParam: ?*MINIDUMP_EXCEPTION_INFORMATION,
    UserStreamParam: ?*anyopaque,
    CallbackParam: ?*anyopaque,
) callconv(.winapi) BOOL;

extern "kernel32" fn SetUnhandledExceptionFilter(
    lpTopLevelExceptionFilter: ?TOP_LEVEL_EXCEPTION_FILTER,
) callconv(.winapi) ?TOP_LEVEL_EXCEPTION_FILTER;
extern "kernel32" fn GetCurrentThreadId() callconv(.winapi) DWORD;
extern "kernel32" fn RaiseException(
    dwExceptionCode: DWORD,
    dwExceptionFlags: DWORD,
    nNumberOfArguments: DWORD,
    lpArguments: [*]const usize,
) callconv(.winapi) void;
extern "kernel32" fn GetCurrentProcess() callconv(.winapi) HANDLE;
extern "kernel32" fn GetSystemTime(lpSystemTime: *SYSTEMTIME) callconv(.winapi) void;
extern "kernel32" fn CreateDirectoryW(
    lpPathName: [*:0]const u16,
    lpSecurityAttributes: ?*anyopaque,
) callconv(.winapi) BOOL;
extern "kernel32" fn CreateFileW(
    lpFileName: [*:0]const u16,
    dwDesiredAccess: DWORD,
    dwShareMode: DWORD,
    lpSecurityAttributes: ?*anyopaque,
    dwCreationDisposition: DWORD,
    dwFlagsAndAttributes: DWORD,
    hTemplateFile: ?HANDLE,
) callconv(.winapi) HANDLE;
extern "kernel32" fn WriteFile(
    hFile: HANDLE,
    lpBuffer: [*]const u8,
    nNumberOfBytesToWrite: DWORD,
    lpNumberOfBytesWritten: ?*DWORD,
    lpOverlapped: ?*anyopaque,
) callconv(.winapi) BOOL;
extern "kernel32" fn CloseHandle(hObject: HANDLE) callconv(.winapi) BOOL;
extern "kernel32" fn ReadFile(
    hFile: HANDLE,
    lpBuffer: [*]u8,
    nNumberOfBytesToRead: DWORD,
    lpNumberOfBytesRead: ?*DWORD,
    lpOverlapped: ?*anyopaque,
) callconv(.winapi) BOOL;
extern "kernel32" fn GetFileSizeEx(hFile: HANDLE, lpFileSize: *i64) callconv(.winapi) BOOL;
extern "kernel32" fn SetFilePointerEx(
    hFile: HANDLE,
    liDistanceToMove: i64,
    lpNewFilePointer: ?*i64,
    dwMoveMethod: DWORD,
) callconv(.winapi) BOOL;
extern "kernel32" fn GetTickCount64() callconv(.winapi) u64;
extern "kernel32" fn CreateFileMappingW(
    hFile: HANDLE,
    lpFileMappingAttributes: ?*anyopaque,
    flProtect: DWORD,
    dwMaximumSizeHigh: DWORD,
    dwMaximumSizeLow: DWORD,
    lpName: ?[*:0]const u16,
) callconv(.winapi) ?HANDLE;
extern "kernel32" fn MapViewOfFile(
    hFileMappingObject: HANDLE,
    dwDesiredAccess: DWORD,
    dwFileOffsetHigh: DWORD,
    dwFileOffsetLow: DWORD,
    dwNumberOfBytesToMap: usize,
) callconv(.winapi) ?*anyopaque;
extern "kernel32" fn UnmapViewOfFile(lpBaseAddress: *const anyopaque) callconv(.winapi) BOOL;
extern "kernel32" fn FlushViewOfFile(lpBaseAddress: *const anyopaque, dwNumberOfBytesToFlush: usize) callconv(.winapi) BOOL;
extern "kernel32" fn DeleteFileW(lpFileName: [*:0]const u16) callconv(.winapi) BOOL;
extern "user32" fn GetSystemMetrics(nIndex: i32) callconv(.winapi) i32;
extern "user32" fn GetDpiForSystem() callconv(.winapi) u32;
extern "kernel32" fn CreateThread(
    lpThreadAttributes: ?*anyopaque,
    dwStackSize: usize,
    lpStartAddress: *const fn (windows.LPVOID) callconv(.winapi) DWORD,
    lpParameter: ?windows.LPVOID,
    dwCreationFlags: DWORD,
    lpThreadId: ?*DWORD,
) callconv(.winapi) ?HANDLE;
extern "kernel32" fn WaitForSingleObject(hHandle: HANDLE, dwMilliseconds: DWORD) callconv(.winapi) DWORD;
extern "kernel32" fn Sleep(dwMilliseconds: DWORD) callconv(.winapi) void;
extern "kernel32" fn LoadLibraryExW(
    lpLibFileName: [*:0]const u16,
    hFile: ?HANDLE,
    dwFlags: DWORD,
) callconv(.winapi) ?HMODULE;
extern "kernel32" fn GetProcAddress(hModule: HMODULE, lpProcName: [*:0]const u8) callconv(.winapi) ?*anyopaque;
extern "kernel32" fn GetModuleHandleExW(
    dwFlags: DWORD,
    lpModuleName: ?*const anyopaque,
    phModule: *?HMODULE,
) callconv(.winapi) BOOL;
extern "kernel32" fn GetModuleFileNameW(
    hModule: ?HMODULE,
    lpFilename: [*]u16,
    nSize: DWORD,
) callconv(.winapi) DWORD;
