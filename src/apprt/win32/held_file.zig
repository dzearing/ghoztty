//! What to do when Windows refuses a rename, replace or delete because some
//! program has a file open (T4704).
//!
//! A folder cannot be renamed while ANY handle is open on a file inside it,
//! even one opened read-only with every share flag. The usual holder is a
//! scanner reading executables that were written a moment ago, and it lets go
//! in seconds. So every update step that moves files goes through `retry`, and
//! one that still fails asks the Restart Manager who is holding them
//! (`giveUp`), for the log and for the sentence the user reads.
//!
//! Self-contained on purpose (no win32.zig): `update_sbs.zig` is compiled into
//! the session agent and the setup exe too.

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;

const move_image = @import("move_image.zig");

const log = std.log.scoped(.held_file);

/// The refusals a held file causes. Anything else is not worth waiting for.
pub fn isRefusal(err: anyerror) bool {
    return switch (err) {
        error.AccessDenied, error.FileBusy => true,
        else => false,
    };
}

/// How long a refused step is retried.
pub const Wait = struct {
    total_ms: u64 = 10_000,
    step_ms: u64 = 250,
};

/// Run `op.run()` until it succeeds, fails for another reason, or has been
/// refused for `wait.total_ms`; then the last refusal is returned.
pub fn retry(what: []const u8, wait: Wait, op: anytype) anyerror!void {
    var waited: u64 = 0;
    while (true) {
        op.run() catch |err| {
            if (!isRefusal(err) or waited >= wait.total_ms) return err;
            if (waited == 0) log.info("{s}: refused ({t}), so a program has a file open; retrying for up to {d}ms", .{ what, err, wait.total_ms });
            std.Thread.sleep(wait.step_ms * std.time.ns_per_ms);
            waited += wait.step_ms;
            continue;
        };
        if (waited > 0) log.info("{s}: went through after {d}ms", .{ what, waited });
        return;
    }
}

/// `Dir.rename`, for a folder (never for a running image: `MoveImage`).
pub const Rename = struct {
    dir: std.fs.Dir,
    from: []const u8,
    to: []const u8,

    pub fn run(self: Rename) !void {
        return self.dir.rename(self.from, self.to);
    }
};

/// `MoveFileExW`, for a file that may be a running image (T4166).
pub const MoveImage = struct {
    dir: std.fs.Dir,
    from: []const u8,
    to: []const u8,
    opts: move_image.Options = .{},

    pub fn run(self: MoveImage) !void {
        return move_image.moveIn(self.dir, self.from, self.to, self.opts);
    }
};

pub const DeleteTree = struct {
    dir: std.fs.Dir,
    path: []const u8,

    pub fn run(self: DeleteTree) !void {
        return self.dir.deleteTree(self.path);
    }
};

/// The program found holding the files, for the sentence the user reads.
pub const Holder = struct {
    buf: [96]u8 = undefined,
    len: usize = 0,

    /// Empty when nobody was found (it let go, or Windows would not say).
    pub fn name(self: *const Holder) []const u8 {
        return self.buf[0..self.len];
    }

    pub fn set(self: *Holder, text: []const u8) void {
        var n = @min(text.len, self.buf.len);
        // Never cut a UTF-8 sequence in half.
        if (n < text.len) while (n > 0 and text[n] & 0xC0 == 0x80) : (n -= 1) {};
        @memcpy(self.buf[0..n], text[0..n]);
        self.len = n;
    }
};

/// A step that stayed refused: log it with the path and everyone holding a
/// file there, and leave the first holder's name in `out`. Best-effort; it
/// never fails.
pub fn giveUp(alloc: Allocator, what: []const u8, dir: std.fs.Dir, path: []const u8, err: anyerror, out: ?*Holder) void {
    if (comptime builtin.os.tag != .windows) return;
    var arena_state = std.heap.ArenaAllocator.init(alloc);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const files = heldFiles(arena, dir, path) catch |e| {
        log.warn("{s}: gave up on {s} ({t}); its open files could not be listed ({t})", .{ what, path, err, e });
        return;
    };
    if (files.len == 0) {
        log.warn("{s}: gave up on {s} ({t}); no file there is open now", .{ what, path, err });
        return;
    }
    const holders = programsUsing(arena, files) catch |e| {
        log.warn("{s}: gave up on {s} ({t}); {d} file(s) open, first {s}, but Windows would not say by whom ({t})", .{ what, path, err, files.len, files[0], e });
        return;
    };
    log.warn("{s}: gave up on {s} ({t}); {d} file(s) open, first {s}, by {d} program(s)", .{ what, path, err, files.len, files[0], holders.len });
    const self_pid = std.os.windows.GetCurrentProcessId();
    var named = false;
    for (holders) |h| {
        log.warn("{s}: held by {s} (pid {d}{s})", .{ what, h.name, h.pid, if (h.pid == self_pid) ", this process" else "" });
        // Another program's name says more than our own.
        if (h.pid == self_pid or named or h.name.len == 0) continue;
        if (out) |o| o.set(h.name);
        named = true;
    }
    if (!named and holders.len > 0) if (out) |o| o.set("Ghoztty itself");
}

const max_scanned = 8192;
const max_reported = 16;

/// The files at `path` (itself, or anything under it) somebody has open right
/// now: opening one with no sharing is refused exactly then. At most
/// `max_reported`, as absolute paths.
fn heldFiles(arena: Allocator, dir: std.fs.Dir, path: []const u8) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    const base = try dir.realpathAlloc(arena, path);
    var d = dir.openDir(path, .{ .iterate = true }) catch |err| switch (err) {
        error.NotDir => {
            if (isOpen(arena, base)) try out.append(arena, base);
            return out.items;
        },
        else => return err,
    };
    defer d.close();
    var walker = try d.walk(arena);
    defer walker.deinit();
    var seen: usize = 0;
    while (try walker.next()) |e| {
        if (e.kind != .file) continue;
        seen += 1;
        if (seen > max_scanned or out.items.len >= max_reported) break;
        const full = try std.fs.path.join(arena, &.{ base, e.path });
        if (isOpen(arena, full)) try out.append(arena, full);
    }
    return out.items;
}

fn isOpen(arena: Allocator, path: []const u8) bool {
    const windows = std.os.windows;
    const w = std.unicode.wtf8ToWtf16LeAllocZ(arena, path) catch return false;
    const h = windows.kernel32.CreateFileW(w.ptr, windows.GENERIC_READ, 0, null, windows.OPEN_EXISTING, windows.FILE_ATTRIBUTE_NORMAL, null);
    if (h == windows.INVALID_HANDLE_VALUE) return windows.GetLastError() == .SHARING_VIOLATION;
    windows.CloseHandle(h);
    return false;
}

const Program = struct { pid: u32, name: []const u8 };

const RM_PROCESS_INFO = extern struct {
    pid: u32,
    start_low: u32,
    start_high: u32,
    app_name: [256]u16,
    service_name: [64]u16,
    app_type: u32,
    app_status: u32,
    session_id: u32,
    restartable: i32,
};

comptime {
    std.debug.assert(@sizeOf(RM_PROCESS_INFO) == 668);
}

extern "kernel32" fn LoadLibraryExW(name: [*:0]const u16, file: ?*anyopaque, flags: u32) callconv(.winapi) ?std.os.windows.HMODULE;
const LOAD_LIBRARY_SEARCH_SYSTEM32: u32 = 0x800;

/// Who has `files` open, from the Restart Manager. Loaded on demand: this runs
/// only after an update step has already failed.
fn programsUsing(arena: Allocator, files: []const []const u8) ![]const Program {
    const k32 = std.os.windows.kernel32;
    const lib = LoadLibraryExW(std.unicode.utf8ToUtf16LeStringLiteral("rstrtmgr.dll"), null, LOAD_LIBRARY_SEARCH_SYSTEM32) orelse
        return error.NoRestartManager;
    const Start = *const fn (*u32, u32, [*]u16) callconv(.winapi) u32;
    const Register = *const fn (u32, u32, ?[*]const [*:0]const u16, u32, ?*const anyopaque, u32, ?*const anyopaque) callconv(.winapi) u32;
    const GetList = *const fn (u32, *u32, *u32, ?[*]RM_PROCESS_INFO, *u32) callconv(.winapi) u32;
    const End = *const fn (u32) callconv(.winapi) u32;
    const start: Start = @ptrCast(k32.GetProcAddress(lib, "RmStartSession") orelse return error.NoRestartManager);
    const register: Register = @ptrCast(k32.GetProcAddress(lib, "RmRegisterResources") orelse return error.NoRestartManager);
    const getList: GetList = @ptrCast(k32.GetProcAddress(lib, "RmGetList") orelse return error.NoRestartManager);
    const end: End = @ptrCast(k32.GetProcAddress(lib, "RmEndSession") orelse return error.NoRestartManager);

    var session: u32 = 0;
    var key: [33]u16 = @splat(0);
    if (start(&session, 0, &key) != 0) return error.RestartManagerRefused;
    defer _ = end(session);

    const names = try arena.alloc([*:0]const u16, files.len);
    for (files, names) |f, *n| n.* = (try std.unicode.wtf8ToWtf16LeAllocZ(arena, f)).ptr;
    if (register(session, @intCast(names.len), names.ptr, 0, null, 0, null) != 0) return error.RestartManagerRefused;

    const infos = try arena.alloc(RM_PROCESS_INFO, 64);
    var needed: u32 = 0;
    var count: u32 = @intCast(infos.len);
    var reasons: u32 = 0;
    if (getList(session, &needed, &count, infos.ptr, &reasons) != 0) return error.RestartManagerRefused;

    const out = try arena.alloc(Program, count);
    for (infos[0..count], out) |*info, *p| p.* = .{
        .pid = info.pid,
        .name = try std.unicode.wtf16LeToWtf8Alloc(arena, std.mem.sliceTo(&info.app_name, 0)),
    };
    return out;
}

// --- tests -------------------------------------------------------------------

const testing = std.testing;

/// An operation refused `refusals` times before it works.
const Flaky = struct {
    refusals: usize,
    err: anyerror = error.AccessDenied,
    calls: *usize,

    fn run(self: Flaky) anyerror!void {
        self.calls.* += 1;
        if (self.calls.* <= self.refusals) return self.err;
    }
};

test "retry: waits out a refusal, gives up at the limit, and never waits for another error" {
    var calls: usize = 0;
    try retry("t", .{ .total_ms = 50, .step_ms = 1 }, Flaky{ .refusals = 3, .calls = &calls });
    try testing.expectEqual(@as(usize, 4), calls);

    calls = 0;
    try testing.expectError(error.FileBusy, retry("t", .{ .total_ms = 5, .step_ms = 1 }, Flaky{ .refusals = 99, .err = error.FileBusy, .calls = &calls }));
    try testing.expectEqual(@as(usize, 6), calls);

    calls = 0;
    try testing.expectError(error.FileNotFound, retry("t", .{}, Flaky{ .refusals = 99, .err = error.FileNotFound, .calls = &calls }));
    try testing.expectEqual(@as(usize, 1), calls);
}

test "Holder: a long name is cut on a character boundary" {
    var h: Holder = .{};
    try testing.expectEqualStrings("", h.name());
    h.set("Antimalware Service Executable");
    try testing.expectEqualStrings("Antimalware Service Executable", h.name());
    h.set("x" ++ "\u{00e9}" ** 60);
    try testing.expect(h.name().len == 95);
    try testing.expect(std.unicode.utf8ValidateSlice(h.name()));
}

test "T4704: one reader inside a folder refuses its rename, is waited out, and is named" {
    if (builtin.os.tag != .windows) return error.SkipZigTest;
    var tmp = testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try tmp.dir.makePath("a\\sub");
    try tmp.dir.writeFile(.{ .sub_path = "a\\sub\\new.exe", .data = "MZ" });
    try tmp.dir.writeFile(.{ .sub_path = "a\\free.txt", .data = "x" });

    // zig opens with every share flag, as a scanner does.
    const reader = try tmp.dir.openFile("a\\sub\\new.exe", .{});
    const op: Rename = .{ .dir = tmp.dir, .from = "a", .to = "b" };
    var closed = false;
    defer if (!closed) reader.close();
    try testing.expectError(error.AccessDenied, retry("t", .{ .total_ms = 2, .step_ms = 1 }, op));

    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const files = try heldFiles(arena, tmp.dir, "a");
    try testing.expectEqual(@as(usize, 1), files.len);
    try testing.expect(std.mem.endsWith(u8, files[0], "a\\sub\\new.exe"));
    const programs = try programsUsing(arena, files);
    var found = false;
    for (programs) |p| found = found or p.pid == std.os.windows.GetCurrentProcessId();
    try testing.expect(found);

    const t = try std.Thread.spawn(.{}, struct {
        fn later(f: std.fs.File) void {
            std.Thread.sleep(100 * std.time.ns_per_ms);
            f.close();
        }
    }.later, .{reader});
    closed = true;
    defer t.join();
    try retry("t", .{ .total_ms = 10_000, .step_ms = 10 }, op);
    try tmp.dir.access("b\\sub\\new.exe", .{});
}
