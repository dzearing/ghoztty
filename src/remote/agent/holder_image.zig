//! The image a per-session PTY holder runs from (T4120, step 4 of the
//! side-by-side install, T4088).
//!
//! A holder is `ghoztty-agent.exe --pty-host`, and it outlives the agent that
//! spawned it BY DESIGN (T905): it is what keeps the user's shells alive across
//! an agent restart or upgrade. Until T4120 it ran from the agent's own image,
//! which under the side-by-side layout is `<root>\app-<v>\ghoztty-agent.exe`.
//! That pins the whole `app-<v>` folder for as long as any session lives
//! (weeks, for the user's main Claude session), so garbage collection (T4121)
//! could never retire it, and any update path that touches that folder is one
//! that touches a running shell's holder.
//!
//! So under the side-by-side layout a holder runs from its own copy:
//!
//!     <root>\holder\ghoztty-pty-host-<proto>-<digest>.exe
//!
//! written ONCE, by whichever agent first needs it (copy to a temp name in the
//! same folder, then a no-replace rename), and never overwritten by anything.
//! An update writes a new `app-<v>` folder; it never writes here, so no update
//! can ever replace the image a live holder is running from.
//!
//! ## The key: protocol version AND content digest, not protocol alone
//!
//! T4088 sketched the key as the holder protocol version alone. That freezes
//! BEHAVIOUR as well as the file: the holder is the process that resolves and
//! spawns the shell (the whole `protocol.Open`, T905), so with one image per
//! protocol a shell-spawn fix in any later build would never reach a new
//! session until somebody happened to bump `proto_version`, and nothing would
//! say so. Keying on the image's own content as well means every build's new
//! sessions run that build's holder, while every running holder keeps the
//! image it started from. The protocol number stays in the name for a human
//! reading the folder. The cost is one agent-sized file per update that ever
//! opened a session, which T4121's collector removes once no process runs it.
//!
//! ## Where it does NOT apply
//!
//! Anything that is not a well-formed `app-<v>` folder with the stable
//! launcher (`<root>\ghoztty-agent.exe`) above it: the MSI's flat install, a
//! portable unpack, `zig-out`, a test binary. Those keep running the holder
//! from the agent's own image, exactly as before. The launcher check is the
//! same one `self_exe.stableExePathAlloc` makes (T4119), so a folder that
//! merely happens to be called `app-1.2.3` never sprouts a `holder` sibling.
//!
//! Every failure here (no write access, disk full, a frozen file whose size
//! is wrong) degrades to the agent's own image with a warning, never to a
//! failed session: the old behaviour is always a correct answer, only a less
//! durable one.

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;

const sbs_layout = @import("../../apprt/win32/sbs_layout.zig");
const proto = @import("pty_host_proto.zig");

const log = std.log.scoped(.holder_image);

/// The folder under the install root that holds the frozen images.
pub const dir_name = "holder";

/// The stable launcher whose presence says "this is a side-by-side root".
pub const launcher_name = "ghoztty-agent.exe";

/// The prefix every frozen image's file name carries.
pub const image_prefix = "ghoztty-pty-host-";

/// Pure: the frozen image's file name for a protocol version and a content
/// digest. `ghoztty-pty-host-1-0123456789abcdef.exe`.
pub fn imageName(buf: []u8, proto_version: u16, digest: u64) ![]const u8 {
    return std.fmt.bufPrint(buf, image_prefix ++ "{d}-{x:0>16}.exe", .{ proto_version, digest });
}

/// Pure: the install root for an agent image running from
/// `<root>\app-<v>\<name>`, or null for every other shape. Either separator.
pub fn sbsRootFor(agent_exe: []const u8) ?[]const u8 {
    if (std.fs.path.basenameWindows(agent_exe).len == 0) return null;
    const dir = std.fs.path.dirnameWindows(agent_exe) orelse return null;
    if (sbs_layout.appDirVersion(std.fs.path.basenameWindows(dir)) == null) return null;
    return std.fs.path.dirnameWindows(dir);
}

/// Pure: the full frozen-image path for an agent image, or null when the
/// image is not in a side-by-side version folder. Does not check the
/// launcher; `resolve` does.
pub fn frozenPathFor(buf: []u8, agent_exe: []const u8, proto_version: u16, digest: u64) ?[]const u8 {
    const root = sbsRootFor(agent_exe) orelse return null;
    var name_buf: [64]u8 = undefined;
    const name = imageName(&name_buf, proto_version, digest) catch return null;
    return std.fmt.bufPrint(buf, "{s}\\" ++ dir_name ++ "\\{s}", .{ root, name }) catch null;
}

/// Pure: whether a file name in the holder folder is a frozen image (and not
/// a temp copy in flight). For T4121's collector and for the acceptance.
pub fn isImageName(name: []const u8) bool {
    if (!std.ascii.startsWithIgnoreCase(name, image_prefix)) return false;
    if (!std.ascii.endsWithIgnoreCase(name, ".exe")) return false;
    const mid = name[image_prefix.len .. name.len - ".exe".len];
    const dash = std.mem.indexOfScalar(u8, mid, '-') orelse return false;
    _ = std.fmt.parseInt(u16, mid[0..dash], 10) catch return false;
    const hex = mid[dash + 1 ..];
    if (hex.len != 16) return false;
    _ = std.fmt.parseInt(u64, hex, 16) catch return false;
    return true;
}

/// The image to spawn a holder from, allocated (caller frees). `self_exe` is
/// the agent's own image (`self_exe.productExePathAlloc`). Never fails for a
/// reason the old behaviour would not have: every problem with the frozen
/// image is logged and answered with `self_exe`.
pub fn resolve(alloc: Allocator, self_exe: []const u8) ![]u8 {
    if (comptime builtin.os.tag != .windows) return alloc.dupe(u8, self_exe);
    if (frozen(alloc, self_exe)) |maybe| {
        if (maybe) |p| return p;
    } else |err| {
        log.warn(
            "could not stage the frozen holder image beside '{s}' ({}); this holder runs from the agent's own image",
            .{ self_exe, err },
        );
    }
    return alloc.dupe(u8, self_exe);
}

// ---------------------------------------------------------------------------
// Windows half
// ---------------------------------------------------------------------------

const windows = std.os.windows;

extern "kernel32" fn MoveFileExW(
    from: [*:0]const u16,
    to: [*:0]const u16,
    flags: windows.DWORD,
) callconv(.winapi) windows.BOOL;
const MOVEFILE_WRITE_THROUGH: windows.DWORD = 0x8;

/// The agent's own image never changes under a running agent, so its digest
/// and size are computed once per process, under a lock (holders are spawned
/// from whichever thread serves the OPEN).
var digest_mutex: std.Thread.Mutex = .{};
var digest_cached: ?struct { digest: u64, size: u64 } = null;

fn ownDigest(self_exe: []const u8) !struct { digest: u64, size: u64 } {
    digest_mutex.lock();
    defer digest_mutex.unlock();
    if (digest_cached) |d| return .{ .digest = d.digest, .size = d.size };

    var file = try std.fs.cwd().openFile(self_exe, .{});
    defer file.close();
    var hasher = std.hash.XxHash64.init(0);
    var size: u64 = 0;
    var buf: [64 * 1024]u8 = undefined;
    while (true) {
        const n = try file.read(&buf);
        if (n == 0) break;
        hasher.update(buf[0..n]);
        size += n;
    }
    const d = hasher.final();
    digest_cached = .{ .digest = d, .size = size };
    return .{ .digest = d, .size = size };
}

/// Whether `path` is a complete frozen image: present with exactly the size
/// of the image it was copied from. False when absent; an error when it is
/// there but wrong (never overwritten - the caller falls back instead).
fn presentAndWhole(path: []const u8, want_size: u64) !bool {
    const st = std.fs.cwd().statFile(path) catch |err| switch (err) {
        error.FileNotFound => return false,
        else => return err,
    };
    if (st.size != want_size) return error.FrozenImageWrongSize;
    return true;
}

fn frozen(alloc: Allocator, self_exe: []const u8) !?[]u8 {
    const root = sbsRootFor(self_exe) orelse return null;

    // The launcher above the version folder is what makes this a side-by-side
    // root rather than a folder that happens to be called app-<v>.
    const launcher = try std.fmt.allocPrint(alloc, "{s}\\" ++ launcher_name, .{root});
    defer alloc.free(launcher);
    std.fs.cwd().access(launcher, .{}) catch return null;

    const own = try ownDigest(self_exe);
    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const target = frozenPathFor(&path_buf, self_exe, proto.proto_version, own.digest) orelse return null;

    if (try presentAndWhole(target, own.size)) return try alloc.dupe(u8, target);

    // Not there yet: this agent is the first of its build to open a session.
    const hdir = std.fs.path.dirnameWindows(target).?;
    try std.fs.cwd().makePath(hdir);

    var rnd: [4]u8 = undefined;
    std.crypto.random.bytes(&rnd);
    const tmp = try std.fmt.allocPrint(alloc, "{s}.{d}-{x}.tmp", .{
        target,
        windows.GetCurrentProcessId(),
        std.mem.readInt(u32, &rnd, .little),
    });
    defer alloc.free(tmp);
    errdefer std.fs.cwd().deleteFile(tmp) catch {};

    try std.fs.cwd().copyFile(self_exe, std.fs.cwd(), tmp, .{});

    // No REPLACE_EXISTING: the one rule this module exists for is that a
    // frozen image is never overwritten. Losing the race to another agent
    // (the old and new agent overlap during a handoff, T705) is fine - its
    // copy is the same bytes, and the size check below says so.
    var arena_state = std.heap.ArenaAllocator.init(alloc);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const tmp_w = try std.unicode.utf8ToUtf16LeAllocZ(arena, tmp);
    const target_w = try std.unicode.utf8ToUtf16LeAllocZ(arena, target);
    if (MoveFileExW(tmp_w.ptr, target_w.ptr, MOVEFILE_WRITE_THROUGH) == 0) {
        const err = windows.GetLastError();
        std.fs.cwd().deleteFile(tmp) catch {};
        switch (err) {
            .ALREADY_EXISTS, .FILE_EXISTS => {},
            else => return windows.unexpectedError(err),
        }
        if (!try presentAndWhole(target, own.size)) return error.FrozenImageVanished;
    } else {
        log.info("froze the holder image at '{s}'", .{target});
    }
    return try alloc.dupe(u8, target);
}

// ---------------------------------------------------------------------------
// Tests (pure half; the Windows half is `test\win32\sbs-holder.ps1`)
// ---------------------------------------------------------------------------

const testing = std.testing;

test "T4120: imageName is the protocol and a 16-digit digest" {
    var buf: [64]u8 = undefined;
    try testing.expectEqualStrings(
        "ghoztty-pty-host-1-00000000000000ff.exe",
        try imageName(&buf, 1, 0xff),
    );
    try testing.expectEqualStrings(
        "ghoztty-pty-host-12-fedcba9876543210.exe",
        try imageName(&buf, 12, 0xfedcba9876543210),
    );
}

test "T4120: frozenPathFor puts the image in <root>\\holder for a version-folder agent" {
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const root = "C:\\Users\\u\\AppData\\Local\\Programs\\Ghoztty";
    try testing.expectEqualStrings(
        root ++ "\\holder\\ghoztty-pty-host-1-0000000000000abc.exe",
        frozenPathFor(&buf, root ++ "\\app-1.57.25\\ghoztty-agent.exe", 1, 0xabc).?,
    );
    // Either separator, as the rest of the layout code takes.
    try testing.expectEqualStrings(
        "C:/G\\holder\\ghoztty-pty-host-1-0000000000000001.exe",
        frozenPathFor(&buf, "C:/G/app-2.0.0-rc.1/ghoztty-agent.exe", 1, 1).?,
    );
}

test "T4120: every other install shape keeps the agent's own image" {
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    // The MSI's flat INSTALLDIR, a portable unpack, zig-out.
    try testing.expect(frozenPathFor(&buf, "C:\\P\\Ghoztty\\ghoztty-agent.exe", 1, 1) == null);
    try testing.expect(frozenPathFor(&buf, "D:\\git\\ghoztty\\zig-out\\bin\\ghoztty-agent.exe", 1, 1) == null);
    // A half-extracted folder is never a version folder (T4118).
    try testing.expect(frozenPathFor(&buf, "C:\\G\\app-1.2.3.partial\\ghoztty-agent.exe", 1, 1) == null);
    try testing.expect(frozenPathFor(&buf, "C:\\G\\app-latest\\ghoztty-agent.exe", 1, 1) == null);
    // No directory to climb out of.
    try testing.expect(frozenPathFor(&buf, "app-1.2.3\\ghoztty-agent.exe", 1, 1) == null);
    try testing.expect(frozenPathFor(&buf, "ghoztty-agent.exe", 1, 1) == null);
}

test "T4120: isImageName accepts what imageName writes and nothing in flight" {
    var buf: [64]u8 = undefined;
    try testing.expect(isImageName(try imageName(&buf, 1, 0xabc)));
    try testing.expect(isImageName("GHOZTTY-PTY-HOST-1-0123456789ABCDEF.EXE"));
    // A temp copy mid-flight, a foreign file, a short digest, no protocol.
    try testing.expect(!isImageName("ghoztty-pty-host-1-0123456789abcdef.exe.1234-ab.tmp"));
    try testing.expect(!isImageName("ghoztty-agent.exe"));
    try testing.expect(!isImageName("ghoztty-pty-host-1-abc.exe"));
    try testing.expect(!isImageName("ghoztty-pty-host-x-0123456789abcdef.exe"));
    try testing.expect(!isImageName("ghoztty-pty-host-0123456789abcdef.exe"));
}

test "T4120: resolve keeps a non-side-by-side image exactly as it was" {
    const exe = "D:\\git\\ghoztty\\zig-out\\bin\\ghoztty-agent.exe";
    const got = try resolve(testing.allocator, exe);
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(exe, got);
}
