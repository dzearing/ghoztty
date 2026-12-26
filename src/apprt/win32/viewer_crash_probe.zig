//! What the live renderer-crash and browser-kill tests did, read back when one
//! of their waits comes up empty (T3641).
//!
//! `T3107` crashes a viewer's renderer with the DevTools `Page.crash` command,
//! and `T3115` terminates the browser process the web view reports. Both then
//! wait for WebView2's `ProcessFailed`, and on 2026-12-25 both waited the full
//! 30 s for a report that never came - the pane still `ready`, its page still
//! loaded - for about fifteen minutes of a box low on memory, and then passed
//! again on every lane after. The wait could only say "nothing happened",
//! which leaves three different stories standing: the command never reached
//! the renderer, the process died and the runtime never said so, or the
//! process never died at all. This file records the answer to each so the
//! next timeout names one:
//!
//! - `Page.crash` is issued with a completion handler, and what it answered
//!   (nothing, or an HRESULT and a reply) is kept in `last_crash`.
//! - A kill names the pid it took, refuses one that is not a WebView2 process,
//!   and records whether the process was gone within the wait.
//! - `logEvidence` prints both, whether the browser the web view reports now is
//!   alive, and how much physical memory the box has left.
//!
//! The refusal is not only diagnostic. `get_BrowserProcessId` is a pid, and a
//! pid outlives the process it named: terminating it blind can end whatever
//! process Windows handed that number to next.

const std = @import("std");
const builtin = @import("builtin");
const w32 = @import("win32.zig");
const com = @import("com.zig");
const iface = @import("webview2_iface.zig");
const utf16_text = @import("utf16_text.zig");

const log = std.log.scoped(.viewer_pane);

/// What the last `crashRenderer` call was answered. Completion is
/// asynchronous and may never arrive (the renderer the command runs in is the
/// one it ends), so nothing waits on it; the record is read only by
/// `logEvidence`. One slot is enough: the live tests run one after another on
/// one thread.
pub const CrashCall = struct {
    issued: u32 = 0,
    answered: u32 = 0,
    hr: com.HRESULT = com.S_OK,
    reply_buf: [160]u8 = undefined,
    reply_len: usize = 0,

    fn onDone(self: *CrashCall, result: com.HRESULT, value: ?[*:0]const u16) com.HRESULT {
        self.answered += 1;
        self.hr = result;
        self.reply_len = if (value) |v| utf16_text.toUtf8Truncating(&self.reply_buf, std.mem.span(v)) else 0;
        return com.S_OK;
    }

    fn reply(self: *const CrashCall) []const u8 {
        return self.reply_buf[0..self.reply_len];
    }
};

/// What the last `killBrowser` call did.
pub const KillCall = struct {
    pid: u32 = 0,
    /// The process had exited by the end of the kill's wait.
    gone: bool = false,
};

pub var last_crash: CrashCall = .{};
pub var last_kill: KillCall = .{};

const CrashHandler = com.Callback(iface.IID_CallDevToolsProtocolMethodCompletedHandler, CrashCall.onDone);

/// Crash the web view's renderer with `Page.crash`, recording its answer.
pub fn crashRenderer(alloc: std.mem.Allocator, web: *iface.ICoreWebView2) !void {
    last_crash.issued += 1;
    const handler = try CrashHandler.create(alloc, &last_crash);
    // The runtime holds its own reference for as long as the call is out.
    defer handler.release();
    if (!web.callDevToolsProtocolMethod(
        std.unicode.utf8ToUtf16LeStringLiteral("Page.crash"),
        std.unicode.utf8ToUtf16LeStringLiteral("{}"),
        @ptrCast(handler),
    )) return error.CrashRefused;
}

/// Is `path` (a full image path, as `QueryFullProcessImageNameW` reports it)
/// the WebView2 runtime's process image? Every process in a web view's tree -
/// browser, renderer, GPU, utility - runs `msedgewebview2.exe`.
pub fn isWebViewImage(path: []const u16) bool {
    var start: usize = 0;
    for (path, 0..) |c, i| {
        if (c == '\\' or c == '/') start = i + 1;
    }
    const want = "msedgewebview2.exe";
    const base = path[start..];
    if (base.len != want.len) return false;
    for (base, want) |c, w| {
        if (c > 0x7f) return false;
        if (std.ascii.toLower(@intCast(c)) != w) return false;
    }
    return true;
}

/// Terminate the process `pid` names, the way a crash or a task manager
/// would, and wait up to 10 s for it to be gone. Refuses a pid that is not a
/// WebView2 process rather than end whatever else holds the number now.
pub fn killBrowser(pid: u32) !void {
    if (comptime builtin.os.tag != .windows) return error.Unsupported;
    last_kill = .{ .pid = pid };
    const PROCESS_TERMINATE: u32 = 0x0001;
    const h = w32.OpenProcess(
        PROCESS_TERMINATE | w32.SYNCHRONIZE | w32.PROCESS_QUERY_LIMITED_INFORMATION,
        0,
        pid,
    ) orelse return error.OpenProcessFailed;
    defer _ = w32.CloseHandle(h);
    var buf: [std.os.windows.PATH_MAX_WIDE]u16 = undefined;
    var len: u32 = buf.len;
    if (w32.QueryFullProcessImageNameW(h, 0, &buf, &len) == 0) return error.ImageNameUnknown;
    if (!isWebViewImage(buf[0..len])) {
        log.err("refusing to terminate pid {d}: it is not a WebView2 process (T3641)", .{pid});
        return error.NotAWebViewProcess;
    }
    if (std.os.windows.kernel32.TerminateProcess(h, 1) == 0) return error.TerminateFailed;
    last_kill.gone = w32.WaitForSingleObject(h, 10_000) == 0;
}

fn processAlive(pid: u32) bool {
    const h = w32.OpenProcess(w32.PROCESS_QUERY_LIMITED_INFORMATION, 0, pid) orelse return false;
    defer _ = w32.CloseHandle(h);
    var code: u32 = 0;
    if (w32.GetExitCodeProcess(h, &code) == 0) return true;
    return code == w32.STILL_ACTIVE;
}

const MEMORYSTATUSEX = extern struct {
    dwLength: u32 = @sizeOf(MEMORYSTATUSEX),
    dwMemoryLoad: u32 = 0,
    ullTotalPhys: u64 = 0,
    ullAvailPhys: u64 = 0,
    ullTotalPageFile: u64 = 0,
    ullAvailPageFile: u64 = 0,
    ullTotalVirtual: u64 = 0,
    ullAvailVirtual: u64 = 0,
    ullAvailExtendedVirtual: u64 = 0,
};
extern "kernel32" fn GlobalMemoryStatusEx(buffer: *MEMORYSTATUSEX) callconv(.winapi) i32;

/// Print what the crash and kill calls did and what the box looks like now,
/// for a wait on their `ProcessFailed` that timed out. `web` is the pane's
/// current web view, or null when it has none.
pub fn logEvidence(who: []const u8, web: ?*iface.ICoreWebView2) void {
    if (comptime builtin.os.tag != .windows) return;
    log.warn("{s}: Page.crash issued {d}, answered {d}, last hr=0x{X:0>8} reply={s}", .{
        who,
        last_crash.issued,
        last_crash.answered,
        @as(u32, @bitCast(last_crash.hr)),
        last_crash.reply(),
    });
    if (last_kill.pid != 0) log.warn("{s}: last kill took pid {d}; gone within 10s={}", .{
        who,
        last_kill.pid,
        last_kill.gone,
    });
    if (web) |v| {
        if (v.browserProcessId()) |pid| {
            log.warn("{s}: the web view's browser now is pid {d}, alive={}", .{ who, pid, processAlive(pid) });
        } else log.warn("{s}: the web view reports no browser pid", .{who});
    }
    var mem: MEMORYSTATUSEX = .{};
    if (GlobalMemoryStatusEx(&mem) != 0) log.warn("{s}: box memory load {d}%, {d} MB of {d} MB physical free", .{
        who,
        mem.dwMemoryLoad,
        mem.ullAvailPhys / (1024 * 1024),
        mem.ullTotalPhys / (1024 * 1024),
    });
}

test "isWebViewImage: only the WebView2 runtime's image, by its last component, in any case" {
    const L = std.unicode.utf8ToUtf16LeStringLiteral;
    try std.testing.expect(isWebViewImage(L("C:\\Program Files (x86)\\Microsoft\\EdgeWebView\\Application\\159.0.4402.78\\msedgewebview2.exe")));
    try std.testing.expect(isWebViewImage(L("C:/x/MSEdgeWebView2.EXE")));
    try std.testing.expect(isWebViewImage(L("msedgewebview2.exe")));
    // A pid handed on to something else: never terminated.
    try std.testing.expect(!isWebViewImage(L("C:\\Windows\\System32\\notepad.exe")));
    try std.testing.expect(!isWebViewImage(L("C:\\x\\msedge.exe")));
    try std.testing.expect(!isWebViewImage(L("C:\\x\\msedgewebview2.exe.bak")));
    try std.testing.expect(!isWebViewImage(L("C:\\msedgewebview2.exe\\other.exe")));
    try std.testing.expect(!isWebViewImage(L("")));
}
