//! Update a portable (unzipped) Ghoztty in its own folder (T3403, D110 o1).
//!
//! The Mac app updates its bundle wherever the bundle lives. A portable copy
//! here is a flat folder - `<root>\ghoztty.exe`, `ghoztty.com`,
//! `ghoztty-agent.exe`, `share\`, `gl\` - that no installer registered, and
//! until this file its "Install and Restart" refused (T3393) because msiexec
//! would install a second copy under Programs\Ghoztty.
//!
//! The translation: the folder converts itself, in place, to the side-by-side
//! layout every other copy already updates through (`sbs_layout.zig`). After
//! the first update `<root>\ghoztty.exe` is the stable launcher, the build
//! lives in `<root>\app-<v>\`, and every later update is the ordinary
//! side-by-side one (`update_sbs.apply`) - a shortcut or a PATH entry that names
//! `<root>\ghoztty.exe` keeps working throughout. Unlike the MSI migration
//! (`msi_migrate.zig`) nothing is registered: a portable copy stays portable,
//! with no Start-menu shortcut, PATH entry or Apps and Features row added.
//!
//! `convert(root, zip, version)`, in order:
//!
//!  1. `update_sbs.apply` writes `app-<v>` and `current.json` beside the flat
//!     files. The release must carry the root's launcher images (T4163) or the
//!     conversion stops here and takes step 1 back.
//!  2. Every top-level root FILE the old payload shipped - a name the new
//!     payload also carries, or one of the root images about to be placed - is
//!     moved aside as `<name>.old-<pid>`. A running image renames (MoveFileExW,
//!     `move_image.zig`), so the running app and the agent keep running. A file
//!     the release does not ship (a note the user left there) is never moved.
//!  3. The root images are copied out of `app-<v>` (`update_sbs.root_images`).
//!  4. The old payload's FOLDERS (`share\`, `gl\`: a name that is also a folder
//!     of `app-<v>`) cannot be renamed while the running app holds a file in
//!     them, so they are listed in `portable-legacy.txt` and removed by a later
//!     start of the side-by-side copy (`sweepLegacy`).
//!  5. The aside files are deleted best-effort; the ones still mapped by a
//!     running process are swept by a later start (`msi_migrate.tidyRoot`
//!     deletes every `<name>.old-<digits>`).
//!
//! A failure in steps 1-3 puts the moved files back and removes `current.json`
//! and `app-<v>`, so the folder is the portable copy it was and the user is
//! told the update did not install. There is no point of no return: nothing
//! outside the folder is touched.
//!
//! The shipping caller is the app's update path: `update_sbs.decideMode`
//! answers `.portable` for a copy that is neither side-by-side, nor an MSI
//! product, nor build output, nor an archive tool's TEMP extraction. The
//! DEBUG-ONLY entry `GHOZTTY_PORTABLE_MIGRATE=<root>|<zip>|<version>` stays
//! for `test\win32\portable-update.ps1`.

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;

const layout = @import("sbs_layout.zig");
const update_sbs = @import("update_sbs.zig");

const log = std.log.scoped(.win32_portable_migrate);

// =============================================================================
// The pure half
// =============================================================================

/// The DEBUG-ONLY entry: `GHOZTTY_PORTABLE_MIGRATE=<root>|<zip>|<version>`.
pub const env_var = "GHOZTTY_PORTABLE_MIGRATE";

/// The suffix step 2 gives a moved-aside file, before the pid. The same shape
/// `setup_sbs.placeImage` uses, so `msi_migrate.isLeftover` sweeps it.
pub const aside_marker = ".old-";

/// The old payload's folders a later start removes (step 4), one per line.
pub const legacy_file = "portable-legacy.txt";

/// `<name>.old-<pid>`.
pub fn asideName(buf: []u8, name: []const u8, pid: u32) ![]const u8 {
    return std.fmt.bufPrint(buf, "{s}{s}{d}", .{ name, aside_marker, pid });
}

/// Whether `name` is one of the files the side-by-side root keeps beside
/// `current.json` (and so is overwritten in step 3).
pub fn isRootImage(name: []const u8) bool {
    for (update_sbs.root_images) |img| {
        if (std.ascii.eqlIgnoreCase(name, img.root_name)) return true;
    }
    return false;
}

/// Step 2's rule for one top-level root file: move it aside when the release
/// ships it too (`in_payload`) or a root image will be placed at its name.
/// Never the layout's own files.
pub fn movesAside(name: []const u8, in_payload: bool) bool {
    if (std.ascii.eqlIgnoreCase(name, layout.current_file)) return false;
    if (std.ascii.startsWithIgnoreCase(name, layout.current_file ++ ".tmp-")) return false;
    if (std.ascii.eqlIgnoreCase(name, legacy_file)) return false;
    return in_payload or isRootImage(name);
}

/// Step 4's rule for one top-level root folder: the old payload's when the new
/// payload has a folder of the same name. Never a version folder, the
/// extraction folder or the PTY holder's folder.
pub fn isLegacyFolder(name: []const u8, in_payload: bool) bool {
    if (!in_payload or !isSafeComponent(name)) return false;
    if (std.ascii.startsWithIgnoreCase(name, layout.app_dir_prefix)) return false;
    if (std.ascii.eqlIgnoreCase(name, "holder")) return false;
    return true;
}

/// One path component with nothing that could reach outside the root: what a
/// `portable-legacy.txt` line must be before a sweep deletes it.
pub fn isSafeComponent(name: []const u8) bool {
    if (name.len == 0 or name.len > 255) return false;
    if (std.mem.eql(u8, name, ".") or std.mem.eql(u8, name, "..")) return false;
    for (name) |c| {
        if (c < 0x20 or std.mem.indexOfScalar(u8, "\\/:*?\"<>|", c) != null) return false;
    }
    return true;
}

/// The names in a `portable-legacy.txt`, unsafe lines dropped.
pub fn parseLegacy(arena: Allocator, bytes: []const u8) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, bytes, '\n');
    while (it.next()) |raw| {
        const name = std.mem.trim(u8, raw, " \t\r");
        if (!isSafeComponent(name)) continue;
        if (!isLegacyFolder(name, true)) continue;
        try out.append(arena, name);
    }
    return out.items;
}

// =============================================================================
// The OS half
// =============================================================================

pub const ConvertError = error{
    BadVersion,
    /// The folder is already side-by-side; the caller should have taken `.sbs`.
    AlreadySideBySide,
    /// The release predates T4163 and carries no root launcher images.
    NoRootImages,
    /// A root file could not be moved aside; everything was put back.
    MoveAsideFailed,
    /// The root images could not be placed; everything was put back.
    PlaceFailed,
} || anyerror;

pub const Outcome = struct {
    /// Files moved aside that are still in use (a later start deletes them).
    aside_left: usize,
    /// Old payload folders left for a later start (`sweepLegacy`).
    legacy_folders: usize,
};

const Moved = struct { name: []const u8, aside: []const u8 };

pub fn convert(arena: Allocator, root: []const u8, zip: []const u8, version: []const u8) ConvertError!Outcome {
    if (layout.parseVersion(version) == null) return error.BadVersion;

    var root_dir = try std.fs.cwd().openDir(root, .{ .iterate = true });
    defer root_dir.close();
    if (root_dir.access(layout.current_file, .{})) |_| {
        log.warn("portable update: {s} already holds {s}; not converting it again", .{ root, layout.current_file });
        return error.AlreadySideBySide;
    } else |_| {}

    var name_buf: [layout.max_version_len + 32]u8 = undefined;
    const app_name = try arena.dupe(u8, try update_sbs.appDirName(&name_buf, version));
    log.info("portable update: converting {s} to the side-by-side layout at {s}", .{ root, version });

    // 1. The new version beside the flat files.
    const outcome = try update_sbs.apply(arena, root, zip, version);
    log.info("portable update: release {s}: {t}", .{ version, outcome });
    for (update_sbs.root_images) |img| {
        if (!fileNonEmpty(root_dir, app_name, img.payload_name)) {
            log.err("portable update: the release has no {s} (it predates T4163); the portable copy is left as it was", .{img.payload_name});
            undoApply(root_dir, app_name);
            return error.NoRootImages;
        }
    }

    var app_dir = try root_dir.openDir(app_name, .{});
    defer app_dir.close();

    // 2. The old payload's files out of the way; its folders noted.
    var files: std.ArrayList([]const u8) = .empty;
    var folders: std.ArrayList([]const u8) = .empty;
    {
        var it = root_dir.iterate();
        while (try it.next()) |e| switch (e.kind) {
            .file => if (movesAside(e.name, existsIn(app_dir, e.name, .file)))
                try files.append(arena, try arena.dupe(u8, e.name)),
            .directory => if (isLegacyFolder(e.name, existsIn(app_dir, e.name, .directory)))
                try folders.append(arena, try arena.dupe(u8, e.name)),
            else => {},
        };
    }
    const pid: u32 = if (comptime builtin.os.tag == .windows) std.os.windows.GetCurrentProcessId() else 0;
    var moved: std.ArrayList(Moved) = .empty;
    for (files.items) |name| {
        var buf: [std.fs.max_path_bytes]u8 = undefined;
        const aside = try arena.dupe(u8, try asideName(&buf, name, pid));
        renameRetrying(root_dir, name, aside) catch |err| {
            log.err("portable update: {s} could not be moved aside: {}; putting the portable copy back", .{ name, err });
            moveBack(root_dir, moved.items);
            undoApply(root_dir, app_name);
            return error.MoveAsideFailed;
        };
        try moved.append(arena, .{ .name = name, .aside = aside });
        log.info("portable update: {s} -> {s}", .{ name, aside });
    }

    // 3. The root images.
    placeRootImages(root_dir, app_name) catch |err| {
        log.err("portable update: placing the root images failed: {}; putting the portable copy back", .{err});
        for (update_sbs.root_images) |img| root_dir.deleteFile(img.root_name) catch {};
        moveBack(root_dir, moved.items);
        undoApply(root_dir, app_name);
        return error.PlaceFailed;
    };

    // 4. The folders, for a later start.
    if (folders.items.len > 0) {
        var body: std.ArrayList(u8) = .empty;
        for (folders.items) |f| {
            try body.appendSlice(arena, f);
            try body.append(arena, '\n');
        }
        root_dir.writeFile(.{ .sub_path = legacy_file, .data = body.items }) catch |err|
            log.warn("portable update: {s} could not be written ({}); the old folders stay", .{ legacy_file, err });
    }

    // 5. Best-effort cleanup.
    var left: usize = 0;
    for (moved.items) |m| {
        root_dir.deleteFile(m.aside) catch {
            left += 1;
            log.info("portable update: {s} is still in use; a later start removes it", .{m.aside});
        };
    }
    log.warn("portable update: {s} is now a side-by-side copy of {s} ({d} file(s) and {d} folder(s) left for a later start)", .{
        root, version, left, folders.items.len,
    });
    return .{ .aside_left = left, .legacy_folders = folders.items.len };
}

/// Whether the exe at `exe_path` is a portable copy this path may convert: a
/// flat folder (no `current.json`) that is not build output and not an archive
/// tool's TEMP extraction (`install_location`'s `.not_build_output` gate, the
/// same one every launch-time self-heal of a portable copy answers to). The
/// caller has already ruled out a side-by-side layout and an MSI product.
pub fn isPortableCopy(arena: Allocator, exe_path: []const u8) bool {
    const install_location = @import("install_location.zig");
    const dir = std.fs.path.dirnameWindows(exe_path) orelse return false;
    if (!install_location.selfHealAllowed(arena, .not_build_output, dir)) return false;
    var d = std.fs.cwd().openDir(dir, .{}) catch return false;
    defer d.close();
    if (d.access(layout.current_file, .{})) |_| return false else |_| {}
    return true;
}

/// The app's update worker's call (`SbsApplyJob.run`).
pub fn runJob(alloc: Allocator, root: []const u8, zip: []const u8, version: []const u8) !void {
    var arena_state = std.heap.ArenaAllocator.init(alloc);
    defer arena_state.deinit();
    const out = try convert(arena_state.allocator(), root, zip, version);
    log.warn("update: the portable copy at {s} now runs win-v{s} side-by-side ({d} file(s), {d} folder(s) left for a later start)", .{
        root, version, out.aside_left, out.legacy_folders,
    });
}

/// At a start of a side-by-side copy: remove the old payload folders a
/// portable conversion listed (step 4), best-effort. A folder still holding a
/// file in use stays listed for the next start. Returns how many were removed.
pub fn sweepLegacy(arena: Allocator, root: []const u8) usize {
    var root_dir = std.fs.cwd().openDir(root, .{}) catch return 0;
    defer root_dir.close();
    const bytes = root_dir.readFileAlloc(arena, legacy_file, 64 * 1024) catch return 0;
    // Only a root that IS side-by-side: the folders are the old flat copy's,
    // and before the flip they are the running copy's own.
    root_dir.access(layout.current_file, .{}) catch return 0;
    const names = parseLegacy(arena, bytes) catch return 0;

    var removed: usize = 0;
    var kept: std.ArrayList(u8) = .empty;
    for (names) |name| {
        root_dir.deleteTree(name) catch |err| {
            log.info("portable update: the old {s} folder is still in use ({}); a later start removes it", .{ name, err });
            kept.appendSlice(arena, name) catch {};
            kept.append(arena, '\n') catch {};
            continue;
        };
        removed += 1;
    }
    if (kept.items.len == 0) {
        root_dir.deleteFile(legacy_file) catch {};
    } else {
        root_dir.writeFile(.{ .sub_path = legacy_file, .data = kept.items }) catch {};
    }
    if (removed > 0) log.info("portable update: removed {d} old portable folder(s)", .{removed});
    return removed;
}

fn existsIn(dir: std.fs.Dir, name: []const u8, kind: std.fs.File.Kind) bool {
    if (kind == .directory) {
        var d = dir.openDir(name, .{}) catch return false;
        d.close();
        return true;
    }
    const st = dir.statFile(name) catch return false;
    return st.kind == kind;
}

fn placeRootImages(root_dir: std.fs.Dir, app_name: []const u8) !void {
    for (update_sbs.root_images) |img| {
        var src_buf: [std.fs.max_path_bytes]u8 = undefined;
        const src = try std.fmt.bufPrint(&src_buf, "{s}\\{s}", .{ app_name, img.payload_name });
        try root_dir.copyFile(src, root_dir, img.root_name, .{});
        log.info("portable update: {s} <- {s}", .{ img.root_name, src });
    }
}

/// How long a refused rename is retried: a scanner reading a freshly written
/// image holds it without FILE_SHARE_DELETE for moments (msi_migrate's T4165).
const rename_retry_ms: u64 = 10_000;
const rename_retry_step_ms: u64 = 250;

fn renameRetrying(root_dir: std.fs.Dir, from: []const u8, to: []const u8) !void {
    const move_image = @import("move_image.zig");
    var waited: u64 = 0;
    while (true) {
        move_image.moveIn(root_dir, from, to, .{}) catch |err| switch (err) {
            error.AccessDenied, error.FileBusy => {
                if (waited >= rename_retry_ms) return err;
                std.Thread.sleep(rename_retry_step_ms * std.time.ns_per_ms);
                waited += rename_retry_step_ms;
                continue;
            },
            else => return err,
        };
        return;
    }
}

fn moveBack(root_dir: std.fs.Dir, moved: []const Moved) void {
    var i = moved.len;
    while (i > 0) {
        i -= 1;
        renameRetrying(root_dir, moved[i].aside, moved[i].name) catch |err|
            log.err("portable update: {s} could not be put back as {s}: {}", .{ moved[i].aside, moved[i].name, err });
    }
}

/// Take step 1 back: without `current.json` and `app-<v>` the folder is the
/// flat portable copy again.
fn undoApply(root_dir: std.fs.Dir, app_name: []const u8) void {
    root_dir.deleteFile(layout.current_file) catch |err| if (err != error.FileNotFound)
        log.err("portable update: current.json could not be removed: {}", .{err});
    root_dir.deleteTree(app_name) catch |err|
        log.warn("portable update: {s} could not be removed: {}", .{ app_name, err });
}

fn fileNonEmpty(dir: std.fs.Dir, sub: []const u8, name: []const u8) bool {
    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const path = std.fmt.bufPrint(&path_buf, "{s}\\{s}", .{ sub, name }) catch return false;
    const st = dir.statFile(path) catch return false;
    return st.kind == .file and st.size > 0;
}

/// Called from `main` before anything else exists. Null for a normal start.
/// DEBUG-ONLY: the shipping caller is the app's update path.
pub fn runFromEnv(alloc: Allocator) ?u8 {
    if (comptime builtin.os.tag != .windows) return null;
    if (comptime builtin.mode != .Debug) return null;

    const raw = std.process.getEnvVarOwned(alloc, env_var) catch return null;
    defer alloc.free(raw);
    if (raw.len == 0) return null;

    var arena_state = std.heap.ArenaAllocator.init(alloc);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const stderr = std.fs.File.stderr();
    const spec = update_sbs.parseSpec(raw) orelse {
        stderr.writeAll("PORTABLE MIGRATE MALFORMED\n") catch {};
        return 2;
    };
    const out = convert(arena, spec.root, spec.zip, spec.version) catch |err| {
        var buf: [256]u8 = undefined;
        const line = std.fmt.bufPrint(&buf, "PORTABLE MIGRATE FAILED {s}\n", .{@errorName(err)}) catch "PORTABLE MIGRATE FAILED\n";
        stderr.writeAll(line) catch {};
        return 1;
    };
    var buf: [160]u8 = undefined;
    const line = std.fmt.bufPrint(&buf, "PORTABLE MIGRATE OK {s} aside_left={d} legacy={d}\n", .{ spec.version, out.aside_left, out.legacy_folders }) catch "PORTABLE MIGRATE OK\n";
    stderr.writeAll(line) catch {};
    return 0;
}

// ---------------------------------------------------------------------------

const testing = std.testing;

test "asideName: the shape the start sweep deletes" {
    var buf: [64]u8 = undefined;
    try testing.expectEqualStrings("ghoztty.exe.old-4242", try asideName(&buf, "ghoztty.exe", 4242));
}

test "movesAside: the old payload's files and the root image names, never a user's file" {
    try testing.expect(movesAside("ghoztty.exe", true));
    try testing.expect(movesAside("ghostty-vt.dll", true));
    // A root image is overwritten whether or not the old payload had it.
    try testing.expect(movesAside("uninstall.exe", false));
    try testing.expect(movesAside("GHOZTTY-AGENT.EXE", false));
    // Something the release does not ship stays where the user put it.
    try testing.expect(!movesAside("my-notes.txt", false));
    try testing.expect(!movesAside("ghoztty.pdb", false));
    // The layout's own files, even if a payload somehow carried one.
    try testing.expect(!movesAside("current.json", true));
    try testing.expect(!movesAside("current.json.tmp-12", true));
    try testing.expect(!movesAside(legacy_file, true));
}

test "isLegacyFolder: payload folders only, never the layout's" {
    try testing.expect(isLegacyFolder("share", true));
    try testing.expect(isLegacyFolder("gl", true));
    try testing.expect(!isLegacyFolder("projects", false));
    try testing.expect(!isLegacyFolder("app-1.0.0", true));
    try testing.expect(!isLegacyFolder("app-1.0.0.partial", true));
    try testing.expect(!isLegacyFolder("holder", true));
    try testing.expect(!isLegacyFolder("..", true));
}

test "parseLegacy: one safe folder name per line, anything else dropped" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const names = try parseLegacy(arena_state.allocator(), "share\r\ngl\n..\n\n..\\Windows\nC:\\x\napp-9.9.9\nholder\n a/b \n");
    try testing.expectEqual(@as(usize, 2), names.len);
    try testing.expectEqualStrings("share", names[0]);
    try testing.expectEqualStrings("gl", names[1]);
}

test "convert: a folder already side-by-side is refused untouched" {
    if (builtin.os.tag != .windows) return error.SkipZigTest;
    var tmp = testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try tmp.dir.writeFile(.{ .sub_path = "current.json", .data = "{\"version\":\"1.0.0\"}" });
    const root = try tmp.dir.realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(root);
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    try testing.expectError(error.AlreadySideBySide, convert(arena_state.allocator(), root, "C:\\nope.zip", "1.0.1"));
    try testing.expectError(error.BadVersion, convert(arena_state.allocator(), root, "C:\\nope.zip", "..\\x"));
}

test "sweepLegacy: listed folders go once the root is side-by-side; a flat root keeps them" {
    if (builtin.os.tag != .windows) return error.SkipZigTest;
    var tmp = testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try tmp.dir.makePath("share\\terminfo");
    try tmp.dir.writeFile(.{ .sub_path = "share\\terminfo\\ghostty.terminfo", .data = "x" });
    try tmp.dir.makePath("projects");
    try tmp.dir.writeFile(.{ .sub_path = legacy_file, .data = "share\n..\n" });
    const root = try tmp.dir.realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(root);
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    // No current.json yet: nothing is removed.
    try testing.expectEqual(@as(usize, 0), sweepLegacy(arena, root));
    try tmp.dir.access("share\\terminfo\\ghostty.terminfo", .{});

    try tmp.dir.writeFile(.{ .sub_path = "current.json", .data = "{\"version\":\"1.0.1\"}" });
    try testing.expectEqual(@as(usize, 1), sweepLegacy(arena, root));
    try testing.expectError(error.FileNotFound, tmp.dir.access("share", .{}));
    // A folder nobody listed is the user's.
    var p = try tmp.dir.openDir("projects", .{});
    p.close();
    // Everything listed is gone, so the list is too.
    try testing.expectError(error.FileNotFound, tmp.dir.access(legacy_file, .{}));
}
