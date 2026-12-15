//! A launch that finds the IPC endpoint held by a Ghoztty that does not answer
//! (T4372).
//!
//! A second launch hands its window to the instance that owns the endpoint and
//! exits (Mac single-app behavior). T2892 taught it to tell a refusal from no
//! answer at all and to wait for a dying owner to let go. What it still did
//! was wait SILENTLY: up to 30 s for the identity query, 30 s for the forward,
//! then 120 s for the endpoint, and then exit 1 with nothing on screen. With an
//! owner that is hung rather than dying (T4369: an ordinary quit stuck in
//! teardown, still holding the pipe) the user saw a launch do nothing, every
//! time, until they rebooted.
//!
//! So a launch now asks the owner a question on a worker thread and gives it
//! `grace_ms`. If no answer has come by then it says so - "Ghoztty is not
//! responding (process N)" - and offers to END that instance and start fresh,
//! while it goes on waiting: the prompt closes by itself and the launch carries
//! on the moment the owner answers or exits.
//!
//! Ending a process is irreversible, so it is gated on identity rather than on
//! the pid being trustworthy: the pid comes off the pipe itself
//! (`GetNamedPipeServerProcessId`), and the process must still be a Ghoztty
//! APP image (`imageIsGhozttyApp`) running as THIS user before it is touched.
//!
//! This module holds the policy (pure, asserted in the `none` lane) and the
//! end-the-process mechanics; the flow lives in `App.zig`.

const std = @import("std");
const builtin = @import("builtin");

/// How long a launch lets the endpoint's owner take to answer before it tells
/// the user what is happening. A healthy instance answers the identity query
/// in milliseconds; one busy with a cold start or a session restore is
/// usually under a second. Past this the user would otherwise be staring at
/// nothing.
pub const grace_ms: u64 = 1_500;

/// How long the launch waits for an ended owner to actually go, and then for
/// its endpoint to come free.
pub const end_wait_ms: u32 = 5_000;
pub const rebind_ms: i64 = 10_000;

/// What a launch does when the owner does not answer. `GHOZTTY_HUNG_PROMPT`
/// picks one for automation (honored in every build, like
/// `GHOZTTY_HANDOFF_PROMPT`, because a scripted launch must never be able to
/// block on a modal):
///
///   - `ask`  (default) - say so and offer to end it.
///   - `wait` - the T2892 behavior: wait for the endpoint silently, then give up.
///   - `end`  - end the owner without asking (still identity-gated).
pub const Mode = enum { ask, wait, end };

pub const mode_env = "GHOZTTY_HUNG_PROMPT";

pub fn parseMode(raw: ?[]const u8) Mode {
    const s = std.mem.trim(u8, raw orelse return .ask, " \t\r\n");
    if (std.ascii.eqlIgnoreCase(s, "wait")) return .wait;
    if (std.ascii.eqlIgnoreCase(s, "end")) return .end;
    return .ask;
}

/// The final path component of a Windows (or posix) path.
pub fn baseName(path: []const u8) []const u8 {
    var start: usize = 0;
    for (path, 0..) |c, i| if (c == '\\' or c == '/') {
        start = i + 1;
    };
    return path[start..];
}

/// Is `image` (the full path `QueryFullProcessImageNameW` reported) a Ghoztty
/// APP - the process that owns the IPC endpoint - and nothing else?
///
/// Matched on the base name's STEM (up to the first `.`), case-insensitively,
/// equal to `ghoztty`: a delivery renames a running image to
/// `ghoztty.exe.bak` (see `agent_upgrade.imageIsAgent`), and that process is
/// still the app. `ghoztty-agent` is a different stem and is refused - it holds
/// the user's live sessions and never owns this endpoint.
pub fn imageIsGhozttyApp(image: []const u8) bool {
    const name = baseName(image);
    const dot = std.mem.indexOfScalar(u8, name, '.') orelse name.len;
    return std.ascii.eqlIgnoreCase(name[0..dot], "ghoztty");
}

/// Why an end was not done. Each is said to the user in a sentence.
pub const EndRefusal = enum {
    /// The pipe did not say who owns it.
    unknown_owner,
    /// The pid is this process.
    self,
    /// The process could not be opened (gone already, or not ours to touch).
    open_failed,
    /// It is not a Ghoztty app image.
    not_ghoztty,
    /// It runs as a different user.
    other_user,
    /// TerminateProcess failed.
    terminate_failed,

    pub fn describe(self: EndRefusal) []const u8 {
        return switch (self) {
            .unknown_owner => "Windows did not say which process is holding Ghoztty's connection, so nothing was ended.",
            .self => "The process holding Ghoztty's connection is this one, so nothing was ended.",
            .open_failed => "The process holding Ghoztty's connection could not be opened, so it was left alone.",
            .not_ghoztty => "The process holding Ghoztty's connection is not Ghoztty, so it was left alone.",
            .other_user => "The process holding Ghoztty's connection belongs to another user, so it was left alone.",
            .terminate_failed => "Windows refused to end the stuck Ghoztty.",
        };
    }
};

/// The prompt's message. `pid` 0 means the pipe did not say.
pub fn promptText(buf: []u8, pid: u32) []const u8 {
    const who = if (pid != 0)
        std.fmt.bufPrint(buf[0..64], "Another Ghoztty (process {d})", .{pid}) catch "Another Ghoztty"
    else
        "Another Ghoztty";
    return std.fmt.bufPrint(buf[64..],
        \\{s} is running but has stopped responding, so this one cannot open a window in it.
        \\
        \\End it and start a fresh Ghoztty? Terminals kept by Ghoztty's background agent reconnect when it starts; anything else in that window closes.
        \\
        \\If it closes by itself, Ghoztty starts without you doing anything.
    , .{who}) catch "Another Ghoztty is running but has stopped responding.";
}

pub const prompt_title = "Ghoztty is not responding";
pub const end_label = "End It and Start Fresh";

// ---------------------------------------------------------------------------
// Windows mechanics
// ---------------------------------------------------------------------------

const windows = std.os.windows;

const PROCESS_TERMINATE: windows.DWORD = 0x0001;
const PROCESS_QUERY_LIMITED_INFORMATION: windows.DWORD = 0x1000;
const SYNCHRONIZE: windows.DWORD = 0x0010_0000;
const TOKEN_QUERY: windows.DWORD = 0x0008;
const TokenUser: c_int = 1;
const WAIT_OBJECT_0: windows.DWORD = 0;

const SID_AND_ATTRIBUTES = extern struct {
    Sid: *anyopaque,
    Attributes: windows.DWORD,
};
const TOKEN_USER = extern struct { User: SID_AND_ATTRIBUTES };

extern "kernel32" fn OpenProcess(
    dwDesiredAccess: windows.DWORD,
    bInheritHandle: windows.BOOL,
    dwProcessId: windows.DWORD,
) callconv(.winapi) ?windows.HANDLE;
extern "kernel32" fn TerminateProcess(
    hProcess: windows.HANDLE,
    uExitCode: windows.UINT,
) callconv(.winapi) windows.BOOL;
extern "kernel32" fn WaitForSingleObject(
    hHandle: windows.HANDLE,
    dwMilliseconds: windows.DWORD,
) callconv(.winapi) windows.DWORD;
extern "kernel32" fn QueryFullProcessImageNameW(
    hProcess: windows.HANDLE,
    dwFlags: windows.DWORD,
    lpExeName: [*]u16,
    lpdwSize: *windows.DWORD,
) callconv(.winapi) windows.BOOL;
extern "kernel32" fn GetCurrentProcess() callconv(.winapi) windows.HANDLE;
extern "kernel32" fn GetCurrentProcessId() callconv(.winapi) windows.DWORD;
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
extern "advapi32" fn EqualSid(pSid1: *anyopaque, pSid2: *anyopaque) callconv(.winapi) windows.BOOL;

/// A handle that becomes signaled when `pid` exits, for the prompt to watch.
/// Null when it cannot be opened (then the prompt cannot close by itself on
/// an exit, and still closes on an answer or on the user).
pub fn openExitWatch(pid: u32) ?windows.HANDLE {
    if (comptime builtin.os.tag != .windows) return null;
    if (pid == 0) return null;
    return OpenProcess(SYNCHRONIZE, 0, pid);
}

/// Has the process behind `h` exited? Never blocks.
pub fn exited(h: windows.HANDLE) bool {
    return WaitForSingleObject(h, 0) == WAIT_OBJECT_0;
}

pub fn closeHandle(h: windows.HANDLE) void {
    windows.CloseHandle(h);
}

/// End the endpoint's owner `pid` once it is proven to be a Ghoztty app of
/// this user, and wait up to `end_wait_ms` for it to go. `image_out` receives
/// the image path (UTF-8) for the log, when it could be read.
pub fn endOwner(pid: u32, image_out: []u8) union(enum) { ended: []const u8, refused: EndRefusal } {
    if (comptime builtin.os.tag != .windows) return .{ .refused = .open_failed };
    if (pid == 0) return .{ .refused = .unknown_owner };
    if (pid == GetCurrentProcessId()) return .{ .refused = .self };

    const h = OpenProcess(PROCESS_TERMINATE | PROCESS_QUERY_LIMITED_INFORMATION | SYNCHRONIZE, 0, pid) orelse
        return .{ .refused = .open_failed };
    defer windows.CloseHandle(h);

    var wbuf: [1024]u16 = undefined;
    var wlen: windows.DWORD = wbuf.len;
    if (QueryFullProcessImageNameW(h, 0, &wbuf, &wlen) == 0) return .{ .refused = .open_failed };
    const n = std.unicode.utf16LeToUtf8(image_out, wbuf[0..wlen]) catch 0;
    const image = image_out[0..n];
    if (!imageIsGhozttyApp(image)) return .{ .refused = .not_ghoztty };
    if (!sameUser(h)) return .{ .refused = .other_user };

    if (TerminateProcess(h, 1) == 0) return .{ .refused = .terminate_failed };
    _ = WaitForSingleObject(h, end_wait_ms);
    return .{ .ended = image };
}

/// Does the process behind `h` run as the same user as this one? False when
/// either token cannot be read: ending a process is never done on a guess.
fn sameUser(h: windows.HANDLE) bool {
    var a: [256]u8 align(@alignOf(*anyopaque)) = undefined;
    var b: [256]u8 align(@alignOf(*anyopaque)) = undefined;
    const theirs = tokenSid(h, &a) orelse return false;
    const ours = tokenSid(GetCurrentProcess(), &b) orelse return false;
    return EqualSid(theirs, ours) != 0;
}

fn tokenSid(proc: windows.HANDLE, buf: *align(@alignOf(*anyopaque)) [256]u8) ?*anyopaque {
    var token: windows.HANDLE = undefined;
    if (OpenProcessToken(proc, TOKEN_QUERY, &token) == 0) return null;
    defer windows.CloseHandle(token);
    var needed: windows.DWORD = 0;
    if (GetTokenInformation(token, TokenUser, buf, buf.len, &needed) == 0) return null;
    const user: *const TOKEN_USER = @ptrCast(buf);
    return user.User.Sid;
}

test "parseMode: unset and unknown values ask; wait and end are recognised" {
    const t = std.testing;
    try t.expectEqual(Mode.ask, parseMode(null));
    try t.expectEqual(Mode.ask, parseMode(""));
    try t.expectEqual(Mode.ask, parseMode("whatever"));
    try t.expectEqual(Mode.wait, parseMode("wait"));
    try t.expectEqual(Mode.wait, parseMode(" WAIT\r\n"));
    try t.expectEqual(Mode.end, parseMode("end"));
}

test "imageIsGhozttyApp: the app, its renamed image and the side-by-side layout; never the agent or another program" {
    const t = std.testing;
    try t.expect(imageIsGhozttyApp("C:\\Users\\u\\AppData\\Local\\Programs\\Ghoztty\\ghoztty.exe"));
    try t.expect(imageIsGhozttyApp("C:\\Users\\u\\AppData\\Local\\Programs\\Ghoztty\\app-1.58.9\\Ghoztty.EXE"));
    try t.expect(imageIsGhozttyApp("D:\\portable\\ghoztty.exe.bak"));
    try t.expect(imageIsGhozttyApp("D:/git/ghoztty/zig-out/bin/ghoztty.exe"));
    try t.expect(!imageIsGhozttyApp("C:\\Programs\\Ghoztty\\ghoztty-agent.exe"));
    try t.expect(!imageIsGhozttyApp("C:\\Windows\\System32\\WindowsPowerShell\\v1.0\\powershell.exe"));
    try t.expect(!imageIsGhozttyApp("C:\\Programs\\ghostty.exe"));
    try t.expect(!imageIsGhozttyApp("C:\\ghoztty\\notghoztty.exe"));
    try t.expect(!imageIsGhozttyApp(""));
}

test "promptText names the stuck process when the pipe said who it is" {
    const t = std.testing;
    var buf: [1024]u8 = undefined;
    const with = promptText(&buf, 4242);
    try t.expect(std.mem.indexOf(u8, with, "process 4242") != null);
    try t.expect(std.mem.indexOf(u8, with, "stopped responding") != null);
    var buf2: [1024]u8 = undefined;
    const without = promptText(&buf2, 0);
    try t.expect(std.mem.indexOf(u8, without, "process") == null);
    try t.expect(std.mem.startsWith(u8, without, "Another Ghoztty is running"));
}

test "every refusal has a sentence" {
    inline for (std.meta.fields(EndRefusal)) |f| {
        const r: EndRefusal = @enumFromInt(f.value);
        try std.testing.expect(r.describe().len > 0);
    }
}
