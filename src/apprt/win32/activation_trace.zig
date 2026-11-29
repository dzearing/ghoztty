//! What an unexplained window activation was doing when it happened (T3272).
//!
//! The user reproduces a focus steal by hovering a background window's HTML
//! viewer address bar, and the `window activated ... cause=program_no_button`
//! line proves no click and no held button was involved - but not WHO
//! activated the window. Reading every hover path found no call that should.
//! So for that one cause the activation now also logs:
//!
//! - the call stack at `WM_ACTIVATE`, as `module+0xoffset` frames. The message
//!   is SENT synchronously by whatever activated the window, so a steal made by
//!   our own thread (a SetFocus or SetWindowPos on a hover path) shows the
//!   caller's frames; a stack that is only the message loop means the
//!   activation came from outside the thread (another process, or the system).
//!   Offsets resolve offline against the build's PDB, no process needed:
//!   `cdbX64.exe -z <ghoztty.exe> -y <pdb dir> -c "ln ghoztty+0x4a176b; q"`.
//!   For an installed release, `scripts\fetch-symbols.ps1` fetches the
//!   matching store first. The first `ghoztty.exe` frame after `win32u.dll`
//!   is the call that activated the window.
//! - the window under the cursor (class and process), which tells the nav bar
//!   from the WebView2 child, the grab handle or a tooltip;
//! - the window that lost activation (class and process), so a steal from
//!   another app reads differently from a switch between Ghoztty's own windows.

const std = @import("std");
const builtin = @import("builtin");
const w32 = @import("win32.zig");

const log = std.log.scoped(.win32);

/// Frames logged. Enough to get from the WndProc back past user32's dispatch
/// into whichever of our functions made the call; more is log noise.
pub const max_frames: usize = 16;

/// Frames skipped at the top: this file's own two (`logSteal`, `captureLine`).
const skip_frames: u32 = 2;

/// The file name part of a module path. Pure.
pub fn basename(path: []const u8) []const u8 {
    const i = std.mem.lastIndexOfAny(u8, path, "\\/") orelse return path;
    return path[i + 1 ..];
}

/// One stack frame: `module+0xoffset`, or the bare address when the module is
/// unknown. Pure, so the shape a reader symbolizes from is testable.
pub fn writeFrame(w: anytype, module_path: ?[]const u8, base: usize, addr: usize) !void {
    if (module_path) |p| {
        if (addr >= base) return w.print("{s}+0x{x}", .{ basename(p), addr - base });
    }
    try w.print("0x{x}", .{addr});
}

/// Log the context of a `program_no_button` activation of `hwnd`. `deactivated`
/// is `WM_ACTIVATE`'s lParam. Never fails: a piece it cannot read is written as
/// `?`, because this runs on the activation path and must not disturb it.
pub fn logSteal(hwnd: w32.HWND, deactivated: ?w32.HWND) void {
    if (builtin.os.tag != .windows) return;
    var buf: [2048]u8 = undefined;
    var fbs = std.io.fixedBufferStream(&buf);
    captureLine(fbs.writer(), hwnd, deactivated) catch {};
    log.info("{s}", .{fbs.getWritten()});
}

fn captureLine(w: anytype, hwnd: w32.HWND, deactivated: ?w32.HWND) !void {
    try w.print("window activation trace hwnd={x} self_pid={d}", .{
        @intFromPtr(hwnd),
        std.os.windows.GetCurrentProcessId(),
    });

    var pt: w32.POINT = undefined;
    try w.writeAll(" under_cursor=");
    if (w32.GetCursorPos_(&pt) != 0) {
        try writeWindow(w, w32.WindowFromPoint(pt));
        try w.print(" at={d},{d}", .{ pt.x, pt.y });
    } else try w.writeAll("?");

    try w.writeAll(" deactivated=");
    try writeWindow(w, deactivated);

    var frames: [max_frames]?*anyopaque = undefined;
    const n = RtlCaptureStackBackTrace(skip_frames, max_frames, &frames, null);
    try w.print(" frames={d} stack=", .{n});
    var path_buf: [512]u8 = undefined;
    for (frames[0..n], 0..) |f, i| {
        if (i > 0) try w.writeAll(",");
        const addr = @intFromPtr(f);
        if (moduleOf(addr, &path_buf)) |m| {
            try writeFrame(w, m.path, m.base, addr);
        } else try writeFrame(w, null, 0, addr);
    }
}

/// `Class/pid=N`, or `none` for a null window.
fn writeWindow(w: anytype, hwnd: ?w32.HWND) !void {
    const h = hwnd orelse return w.writeAll("none");
    var class16: [64]u16 = undefined;
    const n = w32.GetClassNameW(h, &class16, class16.len);
    var class8: [192]u8 = undefined;
    const len = if (n > 0)
        std.unicode.utf16LeToUtf8(&class8, class16[0..@intCast(n)]) catch 0
    else
        0;
    var pid: u32 = 0;
    _ = w32.GetWindowThreadProcessId(h, &pid);
    try w.print("{s}/hwnd={x}/pid={d}", .{
        if (len > 0) class8[0..len] else "?",
        @intFromPtr(h),
        pid,
    });
}

const Module = struct { path: []const u8, base: usize };

fn moduleOf(address: usize, buf: []u8) ?Module {
    var hmod: ?w32.HINSTANCE = null;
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

const GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT: u32 = 0x00000002;
const GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS: u32 = 0x00000004;

extern "kernel32" fn RtlCaptureStackBackTrace(
    FramesToSkip: u32,
    FramesToCapture: u32,
    BackTrace: [*]?*anyopaque,
    BackTraceHash: ?*u32,
) callconv(.winapi) u16;

extern "kernel32" fn GetModuleHandleExW(
    dwFlags: u32,
    lpModuleName: ?*const anyopaque,
    phModule: *?w32.HINSTANCE,
) callconv(.winapi) i32;

extern "kernel32" fn GetModuleFileNameW(
    hModule: ?w32.HINSTANCE,
    lpFilename: [*]u16,
    nSize: u32,
) callconv(.winapi) u32;

const testing = std.testing;

test "basename: either separator, or none" {
    try testing.expectEqualStrings("ghoztty.exe", basename("C:\\Program Files\\Ghoztty\\ghoztty.exe"));
    try testing.expectEqualStrings("user32.dll", basename("C:/Windows/System32/user32.dll"));
    try testing.expectEqualStrings("bare", basename("bare"));
}

test "writeFrame: module-relative, bare when the module is unknown or the address is below it" {
    var buf: [64]u8 = undefined;
    var fbs = std.io.fixedBufferStream(&buf);
    try writeFrame(fbs.writer(), "C:\\x\\ghoztty.exe", 0x140000000, 0x1400123ab);
    try testing.expectEqualStrings("ghoztty.exe+0x123ab", fbs.getWritten());

    fbs.reset();
    try writeFrame(fbs.writer(), null, 0, 0x7ff812340000);
    try testing.expectEqualStrings("0x7ff812340000", fbs.getWritten());

    fbs.reset();
    try writeFrame(fbs.writer(), "m.dll", 0x2000, 0x1000);
    try testing.expectEqualStrings("0x1000", fbs.getWritten());
}

test "logSteal: a real capture names this module and never fails" {
    if (builtin.os.tag != .windows) return error.SkipZigTest;
    var buf: [2048]u8 = undefined;
    var fbs = std.io.fixedBufferStream(&buf);
    // A desktop window stands in for the activated one; no window is touched.
    const desk = GetDesktopWindow();
    try captureLine(fbs.writer(), desk, null);
    const line = fbs.getWritten();
    try testing.expect(std.mem.indexOf(u8, line, "deactivated=none") != null);
    try testing.expect(std.mem.indexOf(u8, line, " stack=") != null);
    // The test binary's own frames are module-relative, so the stack can be
    // symbolized: at least one frame names a module.
    try testing.expect(std.mem.indexOf(u8, line, "+0x") != null);
}

extern "user32" fn GetDesktopWindow() callconv(.winapi) w32.HWND;
