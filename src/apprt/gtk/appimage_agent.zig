//! Where an AppImage launch runs the session agent from (T3799).
//!
//! An AppImage runs out of a FUSE mount (`/tmp/.mount_<rand>/`), or with
//! `APPIMAGE_EXTRACT_AND_RUN=1` out of an extracted `/tmp/appimage_extracted_*`
//! dir, and the AppImage runtime removes both when the app process exits. The
//! agent is the one process meant to OUTLIVE the app - it holds the panes
//! across a quit - so an agent started from the sibling `ghoztty-agent` inside
//! the mount would fault on its next page-in once the app is gone, and the
//! login entry (T3398) would name a path that no longer exists.
//!
//! So in an AppImage launch the agent is first copied out of the mount, to
//!
//!     $XDG_DATA_HOME/ghoztty/appimage-agent/<content hash>/ghoztty-agent
//!
//! (`~/.local/share` when `$XDG_DATA_HOME` is unset or relative) and every
//! reader of the agent's path - the spawn, the `--version` probe, the upgrade
//! stop's executable check and the login entry - uses that copy. The directory
//! is named by the binary's content, so two AppImage versions never share one
//! and a relaunch of the same image reuses its copy. The packager guarantees
//! the agent loads no library from inside the image
//! (`scripts/linux/package-appimage.sh`), so the binary alone is enough.
//!
//! Copies of older images are pruned once no running process executes from
//! them: an agent still running an old copy keeps it, because its upgrade
//! path reads `/proc/<pid>/exe`.
//!
//! The pure half (detection, paths, the prune rule) has no GTK imports, so the
//! none lane tests it on every seat; `stage` does the file work.
const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;

const appimage_env = @import("appimage_env.zig");

const log = std.log.scoped(.gtk_appimage_agent);

pub const subdir = "ghoztty/appimage-agent";
pub const agent_name = "ghoztty-agent";

/// Whether this process runs from an AppImage's mount: our `AppRun` marked
/// the environment, and the executable's directory is inside `$APPDIR`.
/// Both are required, so a hand-set `APPDIR` on a normal install changes
/// nothing, and neither does the marker inherited by a program that is not
/// in the image.
pub fn inAppImage(exe_dir: []const u8, appdir: ?[]const u8, marker_present: bool) bool {
    if (!marker_present) return false;
    const raw = appdir orelse return false;
    const root = std.mem.trimRight(u8, raw, "/");
    if (root.len == 0 or root[0] != '/') return false;
    if (!std.mem.startsWith(u8, exe_dir, root)) return false;
    return exe_dir.len == root.len or exe_dir[root.len] == '/';
}

/// The data root: an ABSOLUTE `$XDG_DATA_HOME` (the XDG spec says a relative
/// one is invalid and must be ignored), else `<home>/.local/share`.
pub fn dataRoot(alloc: Allocator, xdg_data_home: ?[]const u8, home: []const u8) Allocator.Error![]u8 {
    if (xdg_data_home) |x| if (x.len > 0 and x[0] == '/')
        return alloc.dupe(u8, std.mem.trimRight(u8, x, "/"));
    return std.fmt.allocPrint(alloc, "{s}/.local/share", .{std.mem.trimRight(u8, home, "/")});
}

/// `<data root>/ghoztty/appimage-agent`, the parent of every copy.
pub fn copiesDir(alloc: Allocator, data_root: []const u8) Allocator.Error![]u8 {
    return std.fmt.allocPrint(alloc, "{s}/" ++ subdir, .{data_root});
}

/// The directory name for a binary whose content hash is `hash`.
pub fn keyName(buf: *[16]u8, hash: u64) []const u8 {
    return std.fmt.bufPrint(buf, "{x:0>16}", .{hash}) catch unreachable;
}

/// Whether the copy directory `name` (an entry of `copiesDir`) can go: not
/// the one this launch uses, shaped like a key (so nothing else that lands
/// in the directory is ever deleted), and no running executable inside it.
/// `in_use` holds `/proc/<pid>/exe` targets.
pub fn shouldPrune(copies_dir: []const u8, name: []const u8, current: []const u8, in_use: []const []const u8) bool {
    if (std.mem.eql(u8, name, current)) return false;
    if (name.len != 16) return false;
    for (name) |c| if (!std.ascii.isHex(c)) return false;
    for (in_use) |exe| {
        if (exe.len <= copies_dir.len + 1 + name.len) continue;
        if (!std.mem.startsWith(u8, exe, copies_dir)) continue;
        const rest = exe[copies_dir.len..];
        if (rest[0] != '/') continue;
        if (!std.mem.startsWith(u8, rest[1..], name)) continue;
        if (rest[1 + name.len] == '/') return false;
    }
    return true;
}

/// The content hash of the file at `path`.
pub fn hashFile(path: []const u8) !u64 {
    var f = try std.fs.openFileAbsolute(path, .{});
    defer f.close();
    var h = std.hash.Wyhash.init(0x7379_3937_3939); // "T3799"
    var buf: [64 * 1024]u8 = undefined;
    while (true) {
        const n = try f.read(&buf);
        if (n == 0) break;
        h.update(buf[0..n]);
    }
    return h.final();
}

/// Copy the agent at `src` (inside the image) to its stable place under
/// `data_root` and return that path, reusing a copy whose content already
/// matches. The copy is written to a temporary name and renamed into place,
/// so a concurrent launch never executes a half-written file. Caller owns
/// the result.
pub fn stage(alloc: Allocator, src: []const u8, data_root: []const u8) ![]u8 {
    const hash = try hashFile(src);
    var key_buf: [16]u8 = undefined;
    const key = keyName(&key_buf, hash);

    const parent = try copiesDir(alloc, data_root);
    defer alloc.free(parent);
    const dir = try std.fmt.allocPrint(alloc, "{s}/{s}", .{ parent, key });
    defer alloc.free(dir);
    const dest = try std.fmt.allocPrint(alloc, "{s}/" ++ agent_name, .{dir});
    errdefer alloc.free(dest);

    try std.fs.cwd().makePath(dir);
    if (std.fs.openDirAbsolute(parent, .{ .iterate = true })) |d| {
        var dd = d;
        defer dd.close();
        std.posix.fchmod(dd.fd, 0o700) catch {};
    } else |_| {}

    const fresh = if (hashFile(dest)) |have| have != hash else |_| true;
    if (fresh) {
        var dest_dir = try std.fs.openDirAbsolute(dir, .{});
        defer dest_dir.close();
        // Dir.copyFile writes through an AtomicFile (a temp name, then a
        // rename) and keeps the source's mode (0755 in the image).
        try std.fs.cwd().copyFile(src, dest_dir, agent_name, .{ .override_mode = 0o755 });
        if ((try hashFile(dest)) != hash) return error.StagedCopyMismatch;
        log.info("appimage: copied the agent out of the image to {s}", .{dest});
    }

    prune(alloc, parent, key);
    return dest;
}

/// Remove copies of other images that nothing runs from (best effort).
fn prune(alloc: Allocator, parent: []const u8, current: []const u8) void {
    var arena_state = std.heap.ArenaAllocator.init(alloc);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var in_use: std.ArrayList([]const u8) = .empty;
    if (std.fs.openDirAbsolute("/proc", .{ .iterate = true })) |pd| {
        var proc = pd;
        defer proc.close();
        var it = proc.iterate();
        while (it.next() catch null) |e| {
            if (e.name.len == 0 or !std.ascii.isDigit(e.name[0])) continue;
            var link_buf: [64]u8 = undefined;
            const link = std.fmt.bufPrint(&link_buf, "{s}/exe", .{e.name}) catch continue;
            var exe_buf: [std.fs.max_path_bytes]u8 = undefined;
            const exe = proc.readLink(link, &exe_buf) catch continue;
            in_use.append(arena, arena.dupe(u8, exe) catch continue) catch continue;
        }
    } else |_| return; // no /proc: cannot tell what is in use, keep everything

    var d = std.fs.openDirAbsolute(parent, .{ .iterate = true }) catch return;
    defer d.close();
    var names: std.ArrayList([]const u8) = .empty;
    var it = d.iterate();
    while (it.next() catch null) |e| {
        if (e.kind != .directory) continue;
        names.append(arena, arena.dupe(u8, e.name) catch continue) catch continue;
    }
    for (names.items) |name| {
        if (!shouldPrune(parent, name, current, in_use.items)) continue;
        d.deleteTree(name) catch |err| {
            log.warn("appimage: could not remove the old agent copy {s}/{s} err={}", .{ parent, name, err });
            continue;
        };
        log.info("appimage: removed the old agent copy {s}/{s}", .{ parent, name });
    }
}

/// The agent path an AppImage launch should use instead of `sibling`, or
/// null when this is not an AppImage launch. Staging failures log and fall
/// back to null (the sibling still works while the app runs).
pub fn forThisProcess(alloc: Allocator, sibling: []const u8, home: ?[]const u8) ?[]u8 {
    const exe_dir = std.fs.path.dirname(sibling) orelse return null;
    if (!inAppImage(exe_dir, std.posix.getenv("APPDIR"), std.posix.getenv(appimage_env.marker) != null)) return null;
    const h = home orelse {
        log.warn("appimage: no home directory; the agent runs from the image and dies with it", .{});
        return null;
    };
    const root = dataRoot(alloc, std.posix.getenv("XDG_DATA_HOME"), h) catch return null;
    defer alloc.free(root);
    return stage(alloc, sibling, root) catch |err| {
        log.warn("appimage: could not copy the agent out of the image (err={}); it runs from the image and dies with it", .{err});
        return null;
    };
}

const testing = std.testing;

test "appimage_agent: inAppImage needs the marker AND an exe inside APPDIR" {
    try testing.expect(inAppImage("/tmp/.mount_GhozAb12/usr/bin", "/tmp/.mount_GhozAb12", true));
    try testing.expect(inAppImage("/tmp/.mount_GhozAb12/usr/bin", "/tmp/.mount_GhozAb12/", true));
    try testing.expect(inAppImage("/tmp/appimage_extracted_9f/usr/bin", "/tmp/appimage_extracted_9f", true));
    // No marker: a hand-set APPDIR on a normal install changes nothing.
    try testing.expect(!inAppImage("/tmp/.mount_GhozAb12/usr/bin", "/tmp/.mount_GhozAb12", false));
    // The marker inherited by a program that is not in the image.
    try testing.expect(!inAppImage("/usr/bin", "/tmp/.mount_GhozAb12", true));
    // A sibling whose name merely starts with APPDIR.
    try testing.expect(!inAppImage("/tmp/.mount_GhozAb12x/usr/bin", "/tmp/.mount_GhozAb12", true));
    try testing.expect(!inAppImage("/tmp/.mount_GhozAb12/usr/bin", null, true));
    try testing.expect(!inAppImage("/tmp/.mount_GhozAb12/usr/bin", "", true));
    try testing.expect(!inAppImage("/tmp/.mount_GhozAb12/usr/bin", "/", true));
    try testing.expect(!inAppImage("rel/usr/bin", "rel", true));
}

test "appimage_agent: dataRoot honors only an absolute XDG_DATA_HOME" {
    const a = testing.allocator;
    const r1 = try dataRoot(a, "/x/data/", "/home/u");
    defer a.free(r1);
    try testing.expectEqualStrings("/x/data", r1);
    const r2 = try dataRoot(a, "relative", "/home/u");
    defer a.free(r2);
    try testing.expectEqualStrings("/home/u/.local/share", r2);
    const r3 = try dataRoot(a, null, "/home/u/");
    defer a.free(r3);
    try testing.expectEqualStrings("/home/u/.local/share", r3);
    const c = try copiesDir(a, r3);
    defer a.free(c);
    try testing.expectEqualStrings("/home/u/.local/share/ghoztty/appimage-agent", c);
}

test "appimage_agent: keyName is 16 lowercase hex digits" {
    var b: [16]u8 = undefined;
    try testing.expectEqualStrings("00000000000000ff", keyName(&b, 0xff));
    try testing.expectEqualStrings("deadbeefcafef00d", keyName(&b, 0xdeadbeefcafef00d));
}

test "appimage_agent: shouldPrune keeps the current copy, copies in use, and anything not a key" {
    const p = "/h/.local/share/ghoztty/appimage-agent";
    const cur = "00000000000000aa";
    const old = "00000000000000bb";
    const none = [_][]const u8{};
    try testing.expect(!shouldPrune(p, cur, cur, &none));
    try testing.expect(shouldPrune(p, old, cur, &none));
    // An agent still running the old copy (its upgrade path reads /proc/<pid>/exe).
    const using = [_][]const u8{ "/usr/bin/bash", p ++ "/" ++ old ++ "/ghoztty-agent" };
    try testing.expect(!shouldPrune(p, old, cur, &using));
    const deleted = [_][]const u8{p ++ "/" ++ old ++ "/ghoztty-agent (deleted)"};
    try testing.expect(!shouldPrune(p, old, cur, &deleted));
    // A path that only shares a prefix with the key is not in use.
    const near = [_][]const u8{p ++ "/" ++ old ++ "x/ghoztty-agent"};
    try testing.expect(shouldPrune(p, old, cur, &near));
    // Never anything that is not shaped like a key.
    try testing.expect(!shouldPrune(p, "notes", cur, &none));
    try testing.expect(!shouldPrune(p, "00000000000000zz", cur, &none));
    try testing.expect(!shouldPrune(p, "0000000000000bb", cur, &none));
}

test "appimage_agent: stage copies once, reuses a matching copy, repairs a changed one, prunes the unused" {
    // File modes, fchmod and /proc: an AppImage is a Linux thing.
    if (comptime builtin.os.tag != .linux) return error.SkipZigTest;
    const a = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const base = try tmp.dir.realpathAlloc(a, ".");
    defer a.free(base);

    try tmp.dir.makePath("img/usr/bin");
    try tmp.dir.writeFile(.{ .sub_path = "img/usr/bin/ghoztty-agent", .data = "agent-v2" });
    const src = try std.fmt.allocPrint(a, "{s}/img/usr/bin/ghoztty-agent", .{base});
    defer a.free(src);
    const root = try std.fmt.allocPrint(a, "{s}/data", .{base});
    defer a.free(root);
    // An old image's copy nothing runs from, and a stray non-key entry.
    try tmp.dir.makePath("data/ghoztty/appimage-agent/00000000000000bb");
    try tmp.dir.makePath("data/ghoztty/appimage-agent/keep-me");

    const dest = try stage(a, src, root);
    defer a.free(dest);
    var key_buf: [16]u8 = undefined;
    const key = keyName(&key_buf, try hashFile(src));
    const want = try std.fmt.allocPrint(a, "{s}/ghoztty/appimage-agent/{s}/ghoztty-agent", .{ root, key });
    defer a.free(want);
    try testing.expectEqualStrings(want, dest);
    const st = try std.fs.cwd().statFile(dest);
    try testing.expect(st.mode & 0o777 == 0o755);
    const body = try std.fs.cwd().readFileAlloc(a, dest, 64);
    defer a.free(body);
    try testing.expectEqualStrings("agent-v2", body);
    try testing.expectError(error.FileNotFound, tmp.dir.access("data/ghoztty/appimage-agent/00000000000000bb", .{}));
    try tmp.dir.access("data/ghoztty/appimage-agent/keep-me", .{});

    // A tampered copy is replaced, not executed.
    try std.fs.cwd().writeFile(.{ .sub_path = dest, .data = "tampered" });
    const again = try stage(a, src, root);
    defer a.free(again);
    try testing.expectEqualStrings(dest, again);
    const body2 = try std.fs.cwd().readFileAlloc(a, dest, 64);
    defer a.free(body2);
    try testing.expectEqualStrings("agent-v2", body2);
}
