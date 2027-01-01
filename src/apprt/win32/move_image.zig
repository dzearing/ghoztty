//! Rename a file that may be a RUNNING image (T4166).
//!
//! Never use `std.fs.Dir.rename` for that. In zig 0.15.2 it ends in
//! `std.posix.renameatW`, which opens the source with
//! `SYNCHRONIZE | GENERIC_WRITE | DELETE` before it sets the new name. A
//! running exe is mapped as an image section and refuses WRITE access, so that
//! open answers AccessDenied and the rename never happens - on exactly the
//! file the sideline paths exist for. `MoveFileExW` asks for DELETE only, which
//! a running image allows. (Measured on this box, 2026-12-07: with a copied
//! PING.EXE running, `Dir.rename` -> AccessDenied, a write open ->
//! AccessDenied, `std.fs.renameAbsolute` -> OK.)
//!
//! `std.fs.renameAbsolute` happens to work, because on Windows it is
//! `posix.renameW` = `MoveFileExW(REPLACE_EXISTING | WRITE_THROUGH)`. Nothing
//! in its contract says so, the two std renames look interchangeable, and
//! REPLACE_EXISTING would silently clobber an earlier sideline of the same
//! name - so the sideline paths call this module and say what they need.
//!
//! T4165 found the `Dir.rename` refusal in `msi_migrate` (AccessDenied for ten
//! steady seconds while `MoveFileExW` on the same file succeeded), and
//! `setup_sbs.placeImage` moved a running launcher aside the same way.
//! `install_prepare.prepare` and `update_install.clearInstallDir` used
//! `renameAbsolute` and so worked by that std detail. All four go through
//! here now. The first test below is the reproduction.

const std = @import("std");
const builtin = @import("builtin");

const log = std.log.scoped(.move_image);

pub const Error = error{
    /// Refused by the file system. For a running image this is a handle
    /// held without FILE_SHARE_DELETE (a scanner reading it), or an ACL.
    AccessDenied,
    /// Another handle's share mode refused the move.
    FileBusy,
    FileNotFound,
    /// `to` exists and `replace` was false.
    PathAlreadyExists,
    NameTooLong,
    BadPathName,
    Unexpected,
};

extern "kernel32" fn MoveFileExW(from: [*:0]const u16, to: ?[*:0]const u16, flags: u32) callconv(.winapi) std.os.windows.BOOL;

const MOVEFILE_REPLACE_EXISTING: u32 = 0x1;
const MOVEFILE_WRITE_THROUGH: u32 = 0x8;

pub const Options = struct {
    /// Replace `to` if it exists (MOVEFILE_REPLACE_EXISTING).
    replace: bool = false,
    /// Return only once the move is on disk (MOVEFILE_WRITE_THROUGH).
    write_through: bool = false,
};

/// Move the absolute path `from` to the absolute path `to`, on the same
/// volume, with `MoveFileExW`. Works on a running image.
pub fn moveAbsolute(from: []const u8, to: []const u8, opts: Options) Error!void {
    if (comptime builtin.os.tag != .windows) @compileError("move_image is Windows-only");
    var fw: [std.os.windows.PATH_MAX_WIDE:0]u16 = undefined;
    var tw: [std.os.windows.PATH_MAX_WIDE:0]u16 = undefined;
    const f = try toWide(&fw, from);
    const t = try toWide(&tw, to);
    const flags: u32 = (if (opts.replace) MOVEFILE_REPLACE_EXISTING else 0) |
        (if (opts.write_through) MOVEFILE_WRITE_THROUGH else 0);
    if (MoveFileExW(f, t, flags) != 0) return;
    return switch (std.os.windows.GetLastError()) {
        .ACCESS_DENIED => error.AccessDenied,
        .SHARING_VIOLATION => error.FileBusy,
        .FILE_NOT_FOUND, .PATH_NOT_FOUND => error.FileNotFound,
        .ALREADY_EXISTS, .FILE_EXISTS => error.PathAlreadyExists,
        .INVALID_NAME => error.BadPathName,
        else => |e| blk: {
            log.err("MoveFileExW {s} -> {s} failed: {t}", .{ from, to, e });
            break :blk error.Unexpected;
        },
    };
}

/// `moveAbsolute` for two names inside `dir`.
pub fn moveIn(dir: std.fs.Dir, from: []const u8, to: []const u8, opts: Options) Error!void {
    var dir_buf: [std.fs.max_path_bytes]u8 = undefined;
    const base = dir.realpath(".", &dir_buf) catch |err| return switch (err) {
        error.FileNotFound => error.FileNotFound,
        error.AccessDenied => error.AccessDenied,
        error.NameTooLong => error.NameTooLong,
        else => error.Unexpected,
    };
    var a_buf: [std.fs.max_path_bytes]u8 = undefined;
    var b_buf: [std.fs.max_path_bytes]u8 = undefined;
    const a = std.fmt.bufPrint(&a_buf, "{s}\\{s}", .{ base, from }) catch return error.NameTooLong;
    const b = std.fmt.bufPrint(&b_buf, "{s}\\{s}", .{ base, to }) catch return error.NameTooLong;
    return moveAbsolute(a, b, opts);
}

fn toWide(buf: *[std.os.windows.PATH_MAX_WIDE:0]u16, path: []const u8) Error![*:0]const u16 {
    if (path.len >= buf.len) return error.NameTooLong;
    const n = std.unicode.wtf8ToWtf16Le(buf, path) catch return error.BadPathName;
    if (n >= buf.len) return error.NameTooLong;
    buf[n] = 0;
    return buf[0..n :0].ptr;
}

// --- tests -------------------------------------------------------------------

/// Test fixture: a copy of ping.exe running from `<dir>\<name>` for ~30 s - a
/// real running image in a scratch folder, which is the state every sideline
/// path meets. The caller kills it. setup_sbs's tests use it too.
pub fn startRunningImage(arena: std.mem.Allocator, dir: []const u8, name: []const u8) !std.process.Child {
    const sys = try std.process.getEnvVarOwned(arena, "SystemRoot");
    const src = try std.fmt.allocPrint(arena, "{s}\\System32\\PING.EXE", .{sys});
    const dst = try std.fmt.allocPrint(arena, "{s}\\{s}", .{ dir, name });
    try std.fs.copyFileAbsolute(src, dst, .{});
    var child = std.process.Child.init(&.{ dst, "-n", "30", "127.0.0.1" }, arena);
    child.stdin_behavior = .Ignore;
    child.stdout_behavior = .Ignore;
    child.stderr_behavior = .Ignore;
    try child.spawn();
    // The image section exists once CreateProcess returns; nothing to wait for.
    return child;
}

test "T4166: Dir.rename is refused on a running image, moveAbsolute moves it" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const dir = try tmp.dir.realpathAlloc(arena, ".");
    var child = try startRunningImage(arena, dir, "running.exe");
    defer if (child.kill()) |_| {} else |_| {};

    const img = try std.fmt.allocPrint(arena, "{s}\\running.exe", .{dir});
    const std_side = try std.fmt.allocPrint(arena, "{s}\\running.exe.std-aside", .{dir});
    const side = try std.fmt.allocPrint(arena, "{s}\\running.exe.aside", .{dir});

    // The defect, reproduced: Dir.rename asks for GENERIC_WRITE and is
    // refused, and the image stays where it was.
    try std.testing.expectError(error.AccessDenied, tmp.dir.rename("running.exe", "running.exe.std-aside"));
    try std.fs.accessAbsolute(img, .{});
    try std.testing.expectError(error.FileNotFound, std.fs.accessAbsolute(std_side, .{}));

    // The fix: DELETE-only access, and the running image moves.
    try moveAbsolute(img, side, .{});
    try std.testing.expectError(error.FileNotFound, std.fs.accessAbsolute(img, .{}));
    try std.fs.accessAbsolute(side, .{});

    // And back again through the Dir form, which msi_migrate's undo uses.
    try moveIn(tmp.dir, "running.exe.aside", "running.exe", .{});
    try std.fs.accessAbsolute(img, .{});
}

test "T4166: moveAbsolute maps its errors and honours replace" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(.{ .sub_path = "a", .data = "A" });
    try tmp.dir.writeFile(.{ .sub_path = "b", .data = "B" });

    try std.testing.expectError(error.FileNotFound, moveIn(tmp.dir, "missing", "c", .{}));
    try std.testing.expectError(error.PathAlreadyExists, moveIn(tmp.dir, "a", "b", .{}));
    try moveIn(tmp.dir, "a", "b", .{ .replace = true });
    var buf: [4]u8 = undefined;
    try std.testing.expectEqualStrings("A", try tmp.dir.readFile("b", &buf));
}
