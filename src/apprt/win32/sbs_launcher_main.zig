//! The stable launcher of the side-by-side install (T4088, step 1 = T4117).
//! Root of `ghoztty-launcher.exe` / `ghoztty-launcher.com`; every decision it
//! makes is in `sbs_layout.zig`, where it is unit-tested.
//!
//! Installed as `<root>\ghoztty.exe`, `<root>\ghoztty.com` and
//! `<root>\ghoztty-agent.exe`, it runs `<root>\app-<current>\<its own name>`
//! and is otherwise invisible:
//!
//! - **The arguments arrive byte for byte.** The child's command line is the
//!   launcher's own, with only the program name replaced
//!   (`sbs_layout.childCommandLine`), so no second parse can lose a quote.
//! - **So do the console, the std handles and the show state.** The child
//!   inherits handles and receives this process's own STARTUPINFO, which is
//!   what carries `SW_SHOWMINIMIZED` from a shortcut, the shell's monitor hint
//!   and redirected stdio from a pipeline.
//! - **The exit code is the child's.** The launcher waits and returns it, so
//!   `ghoztty +list; $LASTEXITCODE` and `Start-Process -Wait` mean what they
//!   meant before the install had a launcher in front of it.
//! - **Ctrl+C is the child's to handle.** Both processes share the console, so
//!   both receive it; the launcher swallows its copy with a HANDLER (never
//!   `SetConsoleCtrlHandler(null, TRUE)`, whose ignore flag is inherited and
//!   would disable ^C for every shell the app ever starts - T84).
//!
//! It imports nothing from the app, on purpose: an update replaces
//! `app-<v>\`, never this image, so whatever this file compiles today is what
//! every future version is started through.

const std = @import("std");
const windows = std.os.windows;
const layout = @import("sbs_layout.zig");

extern "kernel32" fn GetStartupInfoW(lpStartupInfo: *windows.STARTUPINFOW) callconv(.winapi) void;

const POINT = extern struct { x: i32, y: i32 };
const MSG = extern struct {
    hwnd: ?windows.HWND,
    message: u32,
    wParam: usize,
    lParam: isize,
    time: u32,
    pt: POINT,
    lPrivate: u32,
};
extern "user32" fn PeekMessageW(msg: *MSG, hwnd: ?windows.HWND, min: u32, max: u32, remove: u32) callconv(.winapi) windows.BOOL;
extern "user32" fn MessageBoxW(hwnd: ?windows.HWND, text: [*:0]const u16, caption: [*:0]const u16, flags: u32) callconv(.winapi) i32;

const MB_OK = 0x0;
const MB_ICONERROR = 0x10;
const STD_ERROR_HANDLE: windows.DWORD = @bitCast(@as(i32, -12));

/// Exit code for "the launcher itself could not start anything". Distinct
/// from 1, which every CLI verb already uses for its own failures.
const exit_launch_failed: u32 = 0x4C41; // "LA"

fn swallowCtrl(_: windows.DWORD) callconv(.winapi) windows.BOOL {
    return windows.TRUE;
}

pub fn main() void {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    const a = arena.allocator();
    const code = run(a) catch |err| blk: {
        report(a, err);
        break :blk exit_launch_failed;
    };
    windows.kernel32.ExitProcess(code);
}

const Failure = error{ NoInstalledVersion, SpawnFailed };

var failure_dir: []const u8 = "";
var failure_name: []const u8 = "";
var failure_code: u16 = 0;

fn run(a: std.mem.Allocator) !u32 {
    const self_path = try std.fs.selfExePathAlloc(a);
    const dir = std.fs.path.dirname(self_path) orelse return error.NoInstalledVersion;
    const name = std.fs.path.basename(self_path);
    failure_dir = dir;
    failure_name = name;

    var root = try std.fs.openDirAbsolute(dir, .{ .iterate = true });
    defer root.close();

    const current: ?[]u8 = blk: {
        const bytes = root.readFileAlloc(a, layout.current_file, layout.max_current_bytes + 1) catch break :blk null;
        break :blk layout.parseCurrent(a, bytes);
    };

    var dirs: std.ArrayList(layout.AppDir) = .empty;
    var it = root.iterate();
    while (try it.next()) |entry| {
        if (entry.kind != .directory) continue;
        const version = layout.appDirVersion(entry.name) orelse continue;
        const sub = try std.fmt.allocPrint(a, "{s}{c}{s}", .{ entry.name, std.fs.path.sep, name });
        const has_target = if (root.access(sub, .{})) true else |_| false;
        try dirs.append(a, .{ .version = try a.dupe(u8, version), .has_target = has_target });
    }

    const pick = layout.choose(current, dirs.items) orelse return error.NoInstalledVersion;

    const target = try std.fmt.allocPrint(a, "{s}{c}{s}{s}{c}{s}", .{
        dir,                  std.fs.path.sep, layout.app_dir_prefix,
        pick.version,         std.fs.path.sep, name,
    });
    const target_w = try std.unicode.wtf8ToWtf16LeAllocZ(a, target);

    const params = windows.peb().ProcessParameters;
    const raw = params.CommandLine.Buffer.?[0 .. params.CommandLine.Length / 2];
    const cmdline = try layout.childCommandLine(a, target_w, raw);

    _ = windows.kernel32.SetConsoleCtrlHandler(swallowCtrl, windows.TRUE);

    var si: windows.STARTUPINFOW = undefined;
    GetStartupInfoW(&si);
    si.cb = @sizeOf(windows.STARTUPINFOW);
    var pi: windows.PROCESS_INFORMATION = undefined;
    if (windows.kernel32.CreateProcessW(
        target_w.ptr,
        cmdline.ptr,
        null,
        null,
        windows.TRUE,
        .{},
        null,
        null,
        &si,
        &pi,
    ) == 0) {
        failure_code = @intFromEnum(windows.GetLastError());
        return error.SpawnFailed;
    }
    windows.CloseHandle(pi.hThread);

    // Becoming idle once ends the shell's "app starting" cursor for THIS
    // process; the child, which received the same STARTUPINFO, owns its own.
    var msg: MSG = undefined;
    _ = PeekMessageW(&msg, null, 0, 0, 0);

    windows.WaitForSingleObject(pi.hProcess, windows.INFINITE) catch {};
    var code: windows.DWORD = exit_launch_failed;
    if (windows.kernel32.GetExitCodeProcess(pi.hProcess, &code) == 0) code = exit_launch_failed;
    windows.CloseHandle(pi.hProcess);
    return code;
}

/// Say why nothing started: on stderr when there is one (the CLI twin, a
/// pipeline), in a dialog when there is not (a Start-menu click).
fn report(a: std.mem.Allocator, err: anyerror) void {
    const text = switch (err) {
        error.NoInstalledVersion => std.fmt.allocPrint(a,
            "Ghoztty could not start: no installed version was found.\n\n" ++
            "Looked for {s}{c}app-<version>{c}{s} (named by current.json, or the newest one present).\n\n" ++
            "Reinstall Ghoztty to repair it.", .{ failure_dir, std.fs.path.sep, std.fs.path.sep, failure_name }),
        error.SpawnFailed => std.fmt.allocPrint(a,
            "Ghoztty could not start {s}: Windows error {d}.", .{ failure_name, failure_code }),
        else => std.fmt.allocPrint(a, "Ghoztty could not start: {s}.", .{@errorName(err)}),
    } catch "Ghoztty could not start.";

    if (windows.kernel32.GetStdHandle(STD_ERROR_HANDLE)) |h| {
        if (h != windows.INVALID_HANDLE_VALUE) {
            const f: std.fs.File = .{ .handle = h };
            if (f.writeAll(text)) {
                f.writeAll("\n") catch {};
                return;
            } else |_| {}
        }
    }
    const text_w = std.unicode.wtf8ToWtf16LeAllocZ(a, text) catch return;
    _ = MessageBoxW(null, text_w, std.unicode.utf8ToUtf16LeStringLiteral("Ghoztty"), MB_OK | MB_ICONERROR);
}
