//! The AppImage's WebKit helper link, re-checked before WebKit can use it
//! (T3800, Linux L14c follow-up).
//!
//! The bundled libwebkitgtk-6.0 spawns `WebKitWebProcess` and
//! `WebKitNetworkProcess`, and loads its injected bundle, from a directory
//! compiled into it. `package-appimage.sh` rewrites that string to a fixed
//! path in `/tmp`, and `AppRun` points a symlink there at the mount's
//! `usr/lib/webkitgtk-6.0` - using it only if it is this user's symlink.
//!
//! That check ran once, at launch. `/tmp` is shared and cleaned: a tmp
//! cleaner (systemd-tmpfiles ages `/tmp` entries on some distros) can remove
//! the link while the app runs, and another user can then plant one of their
//! own at the same path, so the next web process WebKit spawns would run
//! THEIR binary as us. So the app repeats `AppRun`'s check each time it is
//! about to make a web view or start a navigation (which can start a new web
//! process): the link must be a symlink, owned by us, naming the target.
//! Missing, it is made again; ours but pointing elsewhere, it is repointed;
//! anything else refuses, and the caller must not let WebKit spawn.
//!
//! `AppRun` passes the two paths in `GHOZTTY_APPIMAGE_WEBKIT_LINK` and
//! `GHOZTTY_APPIMAGE_WEBKIT_TARGET` (`appimage_env` drops both from a
//! child's environment). Outside the AppImage they are unset and there is
//! nothing to check.
//!
//! No GTK imports, so the none lane tests it (on Linux; the checks are
//! POSIX).
const std = @import("std");
const builtin = @import("builtin");
const posix = std.posix;
const appimage_env = @import("appimage_env.zig");

const log = std.log.scoped(.appimage_webkit);

pub const Verdict = union(enum) {
    /// Already this user's symlink, naming the target.
    ok,
    /// It was missing (a tmp cleaner took it) and was made again.
    created,
    /// It was ours but named another target (a different mount) and was
    /// pointed back at this one.
    repointed,
    /// A symlink someone else owns (their uid).
    foreign: u32,
    /// Something that is not a symlink (a file, a directory).
    not_symlink,
    /// It could not be checked or made.
    failed: anyerror,

    /// Whether WebKit may spawn a helper through the link.
    pub fn safe(self: Verdict) bool {
        return switch (self) {
            .ok, .created, .repointed => true,
            .foreign, .not_symlink, .failed => false,
        };
    }
};

/// Check (and where it is safe, repair) `link` so it is a symlink owned by
/// `uid` naming `target`. Both paths are absolute.
pub fn ensure(link: []const u8, target: []const u8, uid: u32) Verdict {
    if (comptime builtin.os.tag != .linux) return .{ .failed = error.Unsupported };

    var made: Verdict = .ok;
    switch (inspect(link, target, uid)) {
        .missing => {
            posix.symlink(target, link) catch |err| switch (err) {
                // Made between the look and the symlink by someone: the
                // final check below decides whose it is.
                error.PathAlreadyExists => {},
                else => return .{ .failed = err },
            };
            made = .created;
        },
        .ours_elsewhere => {
            repoint(link, target) catch |err| return .{ .failed = err };
            made = .repointed;
        },
        .verdict => |v| return v,
    }
    // Look again: whatever happened in between, only our link at the
    // target is safe.
    return switch (inspect(link, target, uid)) {
        .verdict => |v| switch (v) {
            .ok => made,
            else => v,
        },
        .missing => .{ .failed = error.FileNotFound },
        .ours_elsewhere => .{ .failed = error.LinkChanged },
    };
}

const Look = union(enum) {
    missing,
    ours_elsewhere,
    verdict: Verdict,
};

fn inspect(link: []const u8, target: []const u8, uid: u32) Look {
    const st = posix.fstatat(posix.AT.FDCWD, link, posix.AT.SYMLINK_NOFOLLOW) catch |err| switch (err) {
        error.FileNotFound => return .missing,
        else => return .{ .verdict = .{ .failed = err } },
    };
    if (!posix.S.ISLNK(st.mode)) return .{ .verdict = .not_symlink };
    if (st.uid != uid) return .{ .verdict = .{ .foreign = st.uid } };
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const now = posix.readlink(link, &buf) catch |err| return .{ .verdict = .{ .failed = err } };
    if (!std.mem.eql(u8, now, target)) return .ours_elsewhere;
    return .{ .verdict = .ok };
}

/// Replace our link in one step, the way `AppRun` does (`ln -s` + `mv -T`):
/// a new link beside it, renamed over it.
fn repoint(link: []const u8, target: []const u8) !void {
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const tmp = try std.fmt.bufPrint(&buf, "{s}.{d}", .{ link, std.os.linux.getpid() });
    posix.symlink(target, tmp) catch |err| switch (err) {
        error.PathAlreadyExists => {
            try posix.unlink(tmp);
            try posix.symlink(target, tmp);
        },
        else => return err,
    };
    posix.rename(tmp, link) catch |err| {
        posix.unlink(tmp) catch {};
        return err;
    };
}

/// For this process: true when WebKit may spawn now. Outside the AppImage
/// (no `GHOZTTY_APPIMAGE_WEBKIT_LINK`) that is always. `what` names the
/// caller in the log line.
pub fn readyForWebKit(what: []const u8) bool {
    if (comptime builtin.os.tag != .linux) return true;
    const link = posix.getenv(appimage_env.webkit_link_var) orelse return true;
    const target = posix.getenv(appimage_env.webkit_target_var) orelse {
        log.warn("{s}: {s} is set without {s}; refusing to start WebKit", .{ what, appimage_env.webkit_link_var, appimage_env.webkit_target_var });
        return false;
    };
    const v = ensure(link, target, std.os.linux.getuid());
    switch (v) {
        .ok => {},
        .created => log.info("{s}: {s} was gone (a tmp cleaner?); made it again -> {s}", .{ what, link, target }),
        .repointed => log.info("{s}: {s} pointed elsewhere; repointed -> {s}", .{ what, link, target }),
        .foreign => |owner| log.warn("{s}: {s} is a symlink owned by uid {d}, not us; refusing to start WebKit through it", .{ what, link, owner }),
        .not_symlink => log.warn("{s}: {s} is not a symlink; refusing to start WebKit through it", .{ what, link }),
        .failed => |err| log.warn("{s}: cannot check {s} err={}; refusing to start WebKit", .{ what, link, err }),
    }
    return v.safe();
}

/// The one-line reason a refused viewer shows (no WebKit is running to
/// render a card).
pub const refused_title = "Web views are disabled";
pub const refused_detail = "Another user's file sits where this AppImage keeps its WebKit helper link (/tmp/.ghoztty-appimage-webkit). Remove it, or ask its owner to.";

const testing = std.testing;

const Fixture = struct {
    tmp: testing.TmpDir,
    root: []const u8,
    link: []const u8,
    target: []const u8,
    other: []const u8,
    buf: [3][std.fs.max_path_bytes]u8 = undefined,
    root_buf: [std.fs.max_path_bytes]u8 = undefined,

    fn init(self: *Fixture) !void {
        self.tmp = testing.tmpDir(.{ .iterate = true }); // iterated by the repoint test (T3837: unopened for iteration it panics in lseek)
        try self.tmp.dir.makeDir("target");
        try self.tmp.dir.makeDir("other");
        self.root = try self.tmp.dir.realpath(".", &self.root_buf);
        self.link = try std.fmt.bufPrint(&self.buf[0], "{s}/link", .{self.root});
        self.target = try std.fmt.bufPrint(&self.buf[1], "{s}/target", .{self.root});
        self.other = try std.fmt.bufPrint(&self.buf[2], "{s}/other", .{self.root});
    }

    fn deinit(self: *Fixture) void {
        self.tmp.cleanup();
    }

    fn readLink(self: *Fixture, out: []u8) ![]u8 {
        return posix.readlink(self.link, out);
    }
};

fn me() u32 {
    return std.os.linux.getuid();
}

test "appimage_webkit: a missing link is made again, then reads ok" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    var f: Fixture = .{ .tmp = undefined, .root = undefined, .link = undefined, .target = undefined, .other = undefined };
    try f.init();
    defer f.deinit();
    try testing.expectEqual(Verdict.created, ensure(f.link, f.target, me()));
    var out: [std.fs.max_path_bytes]u8 = undefined;
    try testing.expectEqualStrings(f.target, try f.readLink(&out));
    try testing.expectEqual(Verdict.ok, ensure(f.link, f.target, me()));
}

test "appimage_webkit: our link to another mount is repointed in place" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    var f: Fixture = .{ .tmp = undefined, .root = undefined, .link = undefined, .target = undefined, .other = undefined };
    try f.init();
    defer f.deinit();
    try posix.symlink(f.other, f.link);
    try testing.expectEqual(Verdict.repointed, ensure(f.link, f.target, me()));
    var out: [std.fs.max_path_bytes]u8 = undefined;
    try testing.expectEqualStrings(f.target, try f.readLink(&out));
    // No temporary link left beside it.
    var it = f.tmp.dir.iterate();
    var n: usize = 0;
    while (try it.next()) |_| n += 1;
    try testing.expectEqual(@as(usize, 3), n);
}

test "appimage_webkit: a link owned by someone else is refused and left alone" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    var f: Fixture = .{ .tmp = undefined, .root = undefined, .link = undefined, .target = undefined, .other = undefined };
    try f.init();
    defer f.deinit();
    try posix.symlink(f.other, f.link);
    // The link is ours on disk; asking as another uid is the planted case.
    const v = ensure(f.link, f.target, me() +% 1);
    try testing.expectEqual(Verdict{ .foreign = me() }, v);
    try testing.expect(!v.safe());
    var out: [std.fs.max_path_bytes]u8 = undefined;
    try testing.expectEqualStrings(f.other, try f.readLink(&out));
}

test "appimage_webkit: a directory or a file at the path is refused" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    var f: Fixture = .{ .tmp = undefined, .root = undefined, .link = undefined, .target = undefined, .other = undefined };
    try f.init();
    defer f.deinit();
    try f.tmp.dir.makeDir("link");
    try testing.expectEqual(Verdict.not_symlink, ensure(f.link, f.target, me()));
    try f.tmp.dir.deleteDir("link");
    (try f.tmp.dir.createFile("link", .{})).close();
    const v = ensure(f.link, f.target, me());
    try testing.expectEqual(Verdict.not_symlink, v);
    try testing.expect(!v.safe());
}

test "appimage_webkit: a link whose directory is gone fails closed" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    var f: Fixture = .{ .tmp = undefined, .root = undefined, .link = undefined, .target = undefined, .other = undefined };
    try f.init();
    defer f.deinit();
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const deep = try std.fmt.bufPrint(&buf, "{s}/no-such-dir/link", .{f.root});
    try testing.expect(!ensure(deep, f.target, me()).safe());
}
