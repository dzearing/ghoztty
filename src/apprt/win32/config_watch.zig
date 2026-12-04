//! Reload the config when a file it was loaded from changes on disk (T4071).
//!
//! The app used to re-read its config only when asked from inside: the
//! Settings window's own write, the reload keybind, or `ghoztty +reload`. An
//! edit made any other way - a text editor, a script, another Ghoztty process,
//! a synced dotfile - left the running process on the old values until it
//! restarted. For most keys that is a nuisance. For `auto-update` it is a
//! broken promise: a user turned it off, and the hourly check that read the
//! stale value went on to download and install a release anyway.
//!
//! Two halves, both answered by the same fingerprint:
//!
//! - **The watch.** One `viewer_watcher.Watcher` per file the load reads (the
//!   default files and every `config-file` include). A change posts to the
//!   app's message window, which debounces it and reloads.
//! - **The re-check.** Before any automatic update step the app asks
//!   `fingerprint` again and reloads first if the files no longer match what
//!   the last load saw. So a missed or late notification can never let an
//!   install run against the user's "off".
//!
//! The fingerprint hashes CONTENTS, not timestamps: the Settings window writes
//! the file and reloads in the same breath, and the notification that arrives
//! a moment later must then find nothing new to do. A touch, a save of
//! identical text, or a second notification for the same save reloads nothing.
const std = @import("std");
const Allocator = std.mem.Allocator;

const configpkg = @import("../../config.zig");
const SettingsSources = @import("SettingsSources.zig");
const ConfigFileStore = @import("ConfigFileStore.zig");
const viewer_watcher = @import("viewer_watcher.zig");
const w32 = @import("win32.zig");

const log = std.log.scoped(.config_watch);

/// Quiet time after the last change notification before reloading. An editor
/// save is several notifications (truncate, write, rename), and reloading on
/// the first would parse a half-written file.
pub const debounce_ms: u32 = 300;

/// Files watched live. A load reads the two or three default files plus any
/// includes; past this many, the remainder is still covered by the
/// fingerprint re-check, just not by a notification.
pub const max_watched = 8;

/// Every file a reload would read, in load order: this platform's default
/// files, then the `config-file` includes the loaded config resolved (they are
/// absolute by the time a load finishes). Duplicates dropped, compared
/// case-insensitively because NTFS is. Caller frees with `freePaths`.
pub fn loadedPaths(alloc: Allocator, config: *const configpkg.Config) ![][]u8 {
    var out: std.ArrayListUnmanaged([]u8) = .empty;
    errdefer freePaths(alloc, out.items);
    errdefer out.deinit(alloc);

    const defaults = try SettingsSources.defaultFilePaths(alloc);
    defer alloc.free(defaults);
    for (defaults) |p| {
        if (containsPath(out.items, p)) {
            alloc.free(p);
            continue;
        }
        out.append(alloc, p) catch |err| {
            alloc.free(p);
            return err;
        };
    }

    for (config.@"config-file".value.items) |item| {
        const p = switch (item) {
            .optional, .required => |path| path,
        };
        if (p.len == 0 or containsPath(out.items, p)) continue;
        const owned = try alloc.dupe(u8, p);
        out.append(alloc, owned) catch |err| {
            alloc.free(owned);
            return err;
        };
    }
    return out.toOwnedSlice(alloc);
}

pub fn freePaths(alloc: Allocator, paths: []const []u8) void {
    for (paths) |p| alloc.free(p);
}

fn containsPath(list: []const []u8, p: []const u8) bool {
    for (list) |q| if (std.ascii.eqlIgnoreCase(q, p)) return true;
    return false;
}

/// What the files say right now: each path, and its contents or the fact that
/// it is absent. Two calls agree exactly when a reload would read the same
/// bytes - which is the only question the callers ask.
pub fn fingerprint(alloc: Allocator, paths: []const []const u8) u64 {
    var h = std.hash.Wyhash.init(0x4071);
    for (paths) |p| {
        h.update(p);
        h.update(&.{0});
        const bytes = std.fs.cwd().readFileAlloc(alloc, p, ConfigFileStore.max_bytes) catch |err| {
            // Absent and unreadable hash differently, so a file appearing (or
            // a lock clearing) still counts as a change.
            h.update(if (err == error.FileNotFound) "\x00absent" else "\x00unreadable");
            continue;
        };
        defer alloc.free(bytes);
        var len_buf: [8]u8 = undefined;
        std.mem.writeInt(u64, &len_buf, bytes.len, .little);
        h.update(&len_buf);
        h.update(bytes);
    }
    return h.final();
}

/// The live half: one directory watch per loaded file.
///
/// Fixed storage, never a growable list: each watcher's thread holds a pointer
/// to its own `Watcher`, so the structs must not move while they run.
pub const Set = struct {
    watchers: [max_watched]viewer_watcher.Watcher = @splat(.{}),
    count: usize = 0,

    /// Watch `paths`, posting `message` to `hwnd` when any of them changes.
    /// Stops whatever was watched before, so a reload that adds or drops an
    /// include re-arms onto exactly the new set.
    pub fn arm(self: *Set, alloc: Allocator, hwnd: w32.HWND, message: u32, paths: []const []const u8) void {
        self.stop();
        const n = @min(paths.len, max_watched);
        if (paths.len > max_watched) {
            log.warn("config watch: {d} files loaded, watching the first {d}; the rest are re-checked before updates", .{ paths.len, max_watched });
        }
        for (paths[0..n], 0..) |p, i| self.watchers[i].start(alloc, hwnd, message, p);
        self.count = n;
        var running: usize = 0;
        for (self.watchers[0..n]) |*w| {
            if (w.isRunning()) running += 1;
        }
        log.info("config watch armed: {d} of {d} file(s) watched", .{ running, paths.len });
    }

    pub fn stop(self: *Set) void {
        for (self.watchers[0..self.count]) |*w| w.stop();
        self.count = 0;
    }
};

test "fingerprint follows contents, not timestamps" {
    const alloc = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const dir = try tmp.dir.realpathAlloc(alloc, ".");
    defer alloc.free(dir);
    const a = try std.fs.path.join(alloc, &.{ dir, "config.ghostty" });
    defer alloc.free(a);
    const b = try std.fs.path.join(alloc, &.{ dir, "extra.ghostty" });
    defer alloc.free(b);
    const paths = [_][]const u8{ a, b };

    // Absent files fingerprint stably.
    const empty = fingerprint(alloc, &paths);
    try std.testing.expectEqual(empty, fingerprint(alloc, &paths));

    try tmp.dir.writeFile(.{ .sub_path = "config.ghostty", .data = "auto-update = download\n" });
    const on = fingerprint(alloc, &paths);
    try std.testing.expect(on != empty);

    // Rewriting the same bytes is not a change.
    try tmp.dir.writeFile(.{ .sub_path = "config.ghostty", .data = "auto-update = download\n" });
    try std.testing.expectEqual(on, fingerprint(alloc, &paths));

    // Flipping the value is.
    try tmp.dir.writeFile(.{ .sub_path = "config.ghostty", .data = "auto-update = off\n" });
    const off = fingerprint(alloc, &paths);
    try std.testing.expect(off != on);

    // So is an include appearing.
    try tmp.dir.writeFile(.{ .sub_path = "extra.ghostty", .data = "" });
    try std.testing.expect(fingerprint(alloc, &paths) != off);
}

test "loadedPaths lists the defaults then includes, without duplicates" {
    const alloc = std.testing.allocator;
    var cfg = try configpkg.Config.default(alloc);
    defer cfg.deinit();

    const defaults = try SettingsSources.defaultFilePaths(alloc);
    defer {
        for (defaults) |p| alloc.free(p);
        alloc.free(defaults);
    }

    const arena = cfg._arena.?.allocator();
    const inc = if (@import("builtin").os.tag == .windows) "C:\\cfg\\work.ghostty" else "/cfg/work.ghostty";
    try cfg.@"config-file".value.append(arena, .{ .optional = try arena.dupeZ(u8, inc) });
    // A default file named again as an include is watched once.
    try cfg.@"config-file".value.append(arena, .{ .required = try arena.dupeZ(u8, defaults[0]) });

    const paths = try loadedPaths(alloc, &cfg);
    defer {
        freePaths(alloc, paths);
        alloc.free(paths);
    }
    try std.testing.expectEqual(defaults.len + 1, paths.len);
    for (defaults, 0..) |d, i| try std.testing.expectEqualStrings(d, paths[i]);
    try std.testing.expectEqualStrings(inc, paths[paths.len - 1]);
}
