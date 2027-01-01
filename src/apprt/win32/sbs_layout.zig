//! The side-by-side install layout (T4088, step 1 = T4117): the pure half of
//! the stable launcher. No Win32 here; `sbs_launcher_main.zig` is the OS half.
//!
//! The layout this reads, under one install root (the per-user product lives
//! at `%LOCALAPPDATA%\Programs\Ghoztty`):
//!
//!     ghoztty.exe        the stable launcher (this module's caller), never
//!     ghoztty.com          replaced by an update; the same image under every
//!     ghoztty-agent.exe    name it is installed as
//!     current.json       {"version":"1.57.14"}, written atomically
//!     app-1.57.13\...    the previous build, kept for rollback
//!     app-1.57.14\...    the current build
//!
//! A launcher started as `<root>\<name>` runs `<root>\app-<v>\<name>`. So the
//! one launcher image serves the GUI exe, the CLI twin and the agent, and
//! nothing a shortcut, the `ghoztty://` handler, the HKCU Run entry or PATH
//! names ever changes on an update: an update writes a new `app-<v>` folder
//! (nothing is running there, so nothing is in use) and flips `current.json`.
//!
//! Resolution, in order:
//!  1. `current.json` names a version, the version is well formed, and
//!     `app-<v>\<name>` exists: run that.
//!  2. Otherwise the NEWEST well-formed `app-*` folder that has `<name>`. A
//!     missing, empty, truncated, BOM-prefixed-and-garbled or hand-edited
//!     `current.json` must not be the reason the user's terminal does not
//!     start, and neither must a `current.json` naming a folder that a
//!     half-finished garbage collection removed.
//!  3. Otherwise nothing, and the launcher says so out loud.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// The pointer file's name, beside the launcher.
pub const current_file = "current.json";

/// The prefix every version folder carries.
pub const app_dir_prefix = "app-";

/// The suffix the MSI conversion gives a root file it moves aside, before the
/// pid (`msi_migrate.zig`). Here because the session agent, which must not
/// pull in the converter, recognises its own image by it (T4666).
pub const msi_aside_marker = ".msi-old-";

/// Present beside `current.json` from the moment the MSI product is retired
/// until the root is fully placed (`msi_migrate.zig` step 4).
pub const msi_pending_file = "msi-migrate.pending";

/// Cap on `current.json`. It holds one short field; anything larger is not
/// ours and is treated as absent rather than parsed.
pub const max_current_bytes: usize = 4096;

/// Cap on a version token. Long enough for `1.57.14-rc.12+build.20261205`,
/// short enough that a folder name built from it cannot approach MAX_PATH on
/// its own.
pub const max_version_len: usize = 64;

/// A parsed version: up to four numeric components, then an optional
/// pre-release tag. Build metadata (`+...`) is accepted and ignored for
/// ordering, the semver rule.
pub const Version = struct {
    parts: [4]u64 = .{ 0, 0, 0, 0 },
    /// Empty for a release. A release sorts above any pre-release of the same
    /// numbers.
    pre: []const u8 = "",
};

/// Parse a version token, or null when it is not one this layout accepts.
/// Accepting it means it is also SAFE as a single path component: the
/// character set excludes every separator, and `.`/`..` are not versions.
pub fn parseVersion(token: []const u8) ?Version {
    if (token.len == 0 or token.len > max_version_len) return null;
    for (token) |c| switch (c) {
        '0'...'9', 'a'...'z', 'A'...'Z', '.', '-', '+', '_' => {},
        else => return null,
    };

    // Drop build metadata, then split off the pre-release tag.
    const no_build = token[0 .. std.mem.indexOfScalar(u8, token, '+') orelse token.len];
    const dash = std.mem.indexOfScalar(u8, no_build, '-');
    const core = no_build[0 .. dash orelse no_build.len];
    const pre = if (dash) |d| no_build[d + 1 ..] else "";
    if (dash != null and pre.len == 0) return null;
    if (core.len == 0) return null;

    var v: Version = .{ .pre = pre };
    var it = std.mem.splitScalar(u8, core, '.');
    var i: usize = 0;
    while (it.next()) |part| : (i += 1) {
        if (i >= v.parts.len) return null;
        if (part.len == 0) return null;
        v.parts[i] = std.fmt.parseUnsigned(u64, part, 10) catch return null;
    }
    return v;
}

/// Semver-style ordering: numeric components first, then a release above any
/// of its pre-releases, then pre-release tags by byte order.
pub fn order(a: Version, b: Version) std.math.Order {
    for (a.parts, b.parts) |x, y| {
        const o = std.math.order(x, y);
        if (o != .eq) return o;
    }
    if (a.pre.len == 0 and b.pre.len == 0) return .eq;
    if (a.pre.len == 0) return .gt;
    if (b.pre.len == 0) return .lt;
    return std.mem.order(u8, a.pre, b.pre);
}

/// The version `current.json` names, or null when the file is unusable for
/// any reason (not JSON, no `version` string, a version that does not parse).
/// The returned slice is allocated in `alloc`.
pub fn parseCurrent(alloc: Allocator, bytes: []const u8) ?[]u8 {
    if (bytes.len > max_current_bytes) return null;
    // PowerShell 5.1's `Set-Content -Encoding utf8` writes a BOM, and a hand
    // repair is exactly the moment that matters.
    const body = if (std.mem.startsWith(u8, bytes, "\xEF\xBB\xBF")) bytes[3..] else bytes;
    const Shape = struct { version: []const u8 };
    const parsed = std.json.parseFromSlice(Shape, alloc, body, .{
        .ignore_unknown_fields = true,
    }) catch return null;
    defer parsed.deinit();
    const token = std.mem.trim(u8, parsed.value.version, " \t\r\n");
    if (parseVersion(token) == null) return null;
    return alloc.dupe(u8, token) catch null;
}

/// The version an `app-*` folder name carries, or null when the name is not a
/// version folder.
pub fn appDirVersion(name: []const u8) ?[]const u8 {
    if (!std.ascii.startsWithIgnoreCase(name, app_dir_prefix)) return null;
    const token = name[app_dir_prefix.len..];
    if (parseVersion(token) == null) return null;
    return token;
}

/// One candidate folder, as the OS half found it.
pub const AppDir = struct {
    /// The token after `app-` (already validated by `appDirVersion`).
    version: []const u8,
    /// Whether `app-<version>\<the launcher's own name>` exists.
    has_target: bool,
};

pub const Pick = struct {
    version: []const u8,
    source: Source,

    pub const Source = enum {
        /// `current.json` named it and it is there.
        current,
        /// `current.json` was unusable, or named a folder that is not there.
        newest,
    };
};

/// Choose the folder to run. `current` is what `parseCurrent` returned.
pub fn choose(current: ?[]const u8, dirs: []const AppDir) ?Pick {
    if (current) |want| {
        for (dirs) |d| {
            if (d.has_target and std.ascii.eqlIgnoreCase(d.version, want))
                return .{ .version = d.version, .source = .current };
        }
    }
    var best: ?AppDir = null;
    var best_v: Version = .{};
    for (dirs) |d| {
        if (!d.has_target) continue;
        const v = parseVersion(d.version) orelse continue;
        if (best == null or order(v, best_v) == .gt) {
            best = d;
            best_v = v;
        }
    }
    if (best) |b| return .{ .version = b.version, .source = .newest };
    return null;
}

/// The length of argv[0] at the front of a raw Windows command line, by the
/// rule `CommandLineToArgvW` and the CRT both use for the program name: a
/// quoted name runs to the next quote (no escapes), an unquoted one to the
/// first space or tab.
pub fn argv0Len(cmdline: []const u16) usize {
    if (cmdline.len == 0) return 0;
    if (cmdline[0] == '"') {
        var i: usize = 1;
        while (i < cmdline.len and cmdline[i] != '"') : (i += 1) {}
        return if (i < cmdline.len) i + 1 else i;
    }
    var i: usize = 0;
    while (i < cmdline.len and cmdline[i] != ' ' and cmdline[i] != '\t') : (i += 1) {}
    return i;
}

/// The child's command line: the real target, quoted, followed by the
/// launcher's own arguments EXACTLY as they arrived. Re-quoting a parsed argv
/// would be a second, lossy parse (the CRT and `CommandLineToArgvW` disagree
/// about backslashes before quotes, and a .NET or cmd caller may rely on
/// either), so the tail is copied byte for byte instead.
pub fn childCommandLine(
    alloc: Allocator,
    target: []const u16,
    cmdline: []const u16,
) Allocator.Error![:0]u16 {
    const tail = cmdline[argv0Len(cmdline)..];
    const out = try alloc.allocSentinel(u16, target.len + 2 + tail.len, 0);
    out[0] = '"';
    @memcpy(out[1 .. 1 + target.len], target);
    out[1 + target.len] = '"';
    @memcpy(out[2 + target.len ..], tail);
    return out;
}

// ---------------------------------------------------------------------------

const testing = std.testing;

test "parseVersion: the shapes releases actually carry" {
    const v = parseVersion("1.57.14").?;
    try testing.expectEqual([4]u64{ 1, 57, 14, 0 }, v.parts);
    try testing.expectEqualStrings("", v.pre);

    const rc = parseVersion("1.58.0-rc.2+build.7").?;
    try testing.expectEqual([4]u64{ 1, 58, 0, 0 }, rc.parts);
    try testing.expectEqualStrings("rc.2", rc.pre);

    try testing.expect(parseVersion("1") != null);
    try testing.expect(parseVersion("1.2.3.4") != null);
}

test "parseVersion: refuses anything that is not a safe single path component" {
    for ([_][]const u8{
        "",        ".",       "..",       "1..2",    "1.2.",   ".1.2",
        "1.2.3.4.5", "1.2/3", "1.2\\3",   "..\\x",   "1.2 3",  "v1.2.3",
        "1.2.3-",  "1.x.3",   "1:2",      "-1.2",
    }) |bad| {
        if (parseVersion(bad) != null) {
            std.debug.print("accepted: '{s}'\n", .{bad});
            return error.TestUnexpectedResult;
        }
    }
    try testing.expect(parseVersion("1" ** 65) == null);
}

test "order: numeric, not lexical, and a release beats its pre-release" {
    const o = struct {
        fn f(a: []const u8, b: []const u8) std.math.Order {
            return order(parseVersion(a).?, parseVersion(b).?);
        }
    }.f;
    try testing.expectEqual(std.math.Order.gt, o("1.57.10", "1.57.9"));
    try testing.expectEqual(std.math.Order.gt, o("1.58.0", "1.57.99"));
    try testing.expectEqual(std.math.Order.gt, o("1.58.0", "1.58.0-rc.1"));
    try testing.expectEqual(std.math.Order.lt, o("1.58.0-rc.1", "1.58.0-rc.2"));
    try testing.expectEqual(std.math.Order.eq, o("1.58", "1.58.0"));
    try testing.expectEqual(std.math.Order.eq, o("1.58.0+a", "1.58.0+b"));
}

test "parseCurrent: the written shape, a BOM, and extra fields" {
    const a = testing.allocator;
    const v1 = parseCurrent(a, "{\"version\":\"1.57.14\"}").?;
    defer a.free(v1);
    try testing.expectEqualStrings("1.57.14", v1);

    const v2 = parseCurrent(a, "\xEF\xBB\xBF{ \"version\": \" 1.57.15 \", \"previous\": \"1.57.14\" }\r\n").?;
    defer a.free(v2);
    try testing.expectEqualStrings("1.57.15", v2);
}

test "parseCurrent: every unusable file is null, never an error" {
    const a = testing.allocator;
    for ([_][]const u8{
        "",
        "{",
        "{\"version\":\"1.57",
        "null",
        "[]",
        "{}",
        "{\"version\":1.57}",
        "{\"version\":\"\"}",
        "{\"version\":\"..\\\\..\\\\Windows\"}",
        "{\"version\":\"../evil\"}",
        "\x00\x00\x00",
    }) |bad| {
        if (parseCurrent(a, bad)) |v| {
            defer a.free(v);
            std.debug.print("accepted: '{s}' -> '{s}'\n", .{ bad, v });
            return error.TestUnexpectedResult;
        }
    }
    const big = try a.alloc(u8, max_current_bytes + 1);
    defer a.free(big);
    @memset(big, ' ');
    try testing.expect(parseCurrent(a, big) == null);
}

test "appDirVersion: only well-formed version folders" {
    try testing.expectEqualStrings("1.57.14", appDirVersion("app-1.57.14").?);
    try testing.expectEqualStrings("1.57.14", appDirVersion("APP-1.57.14").?);
    try testing.expect(appDirVersion("app-") == null);
    try testing.expect(appDirVersion("app-latest") == null);
    try testing.expect(appDirVersion("app-1.57.14.partial") == null);
    try testing.expect(appDirVersion("holder") == null);
    try testing.expect(appDirVersion("1.57.14") == null);
}

test "choose: current.json wins when its folder is there" {
    const dirs = [_]AppDir{
        .{ .version = "1.57.13", .has_target = true },
        .{ .version = "1.57.14", .has_target = true },
    };
    // Rollback is exactly this: current points at the OLDER folder.
    const p = choose("1.57.13", &dirs).?;
    try testing.expectEqualStrings("1.57.13", p.version);
    try testing.expectEqual(Pick.Source.current, p.source);
}

test "choose: newest runnable folder when current.json is unusable or stale" {
    const dirs = [_]AppDir{
        .{ .version = "1.57.9", .has_target = true },
        .{ .version = "1.57.10", .has_target = true },
        // An interrupted extract: the folder exists, the exe does not.
        .{ .version = "1.57.11", .has_target = false },
        .{ .version = "1.57.10-rc.1", .has_target = true },
    };
    const missing = choose(null, &dirs).?;
    try testing.expectEqualStrings("1.57.10", missing.version);
    try testing.expectEqual(Pick.Source.newest, missing.source);

    // current.json names the half-extracted folder: fall back, do not fail.
    const stale = choose("1.57.11", &dirs).?;
    try testing.expectEqualStrings("1.57.10", stale.version);
    try testing.expectEqual(Pick.Source.newest, stale.source);

    // current.json names a folder that was garbage-collected.
    const gone = choose("1.50.0", &dirs).?;
    try testing.expectEqualStrings("1.57.10", gone.version);
}

test "choose: nothing runnable is null" {
    try testing.expect(choose("1.0.0", &.{}) == null);
    try testing.expect(choose(null, &.{.{ .version = "1.0.0", .has_target = false }}) == null);
}

fn w(comptime s: []const u8) []const u16 {
    return std.unicode.utf8ToUtf16LeStringLiteral(s);
}

test "argv0Len: quoted, unquoted, and degenerate program names" {
    try testing.expectEqual(@as(usize, 0), argv0Len(w("")));
    try testing.expectEqual(@as(usize, 11), argv0Len(w("ghoztty.exe")));
    try testing.expectEqual(@as(usize, 11), argv0Len(w("ghoztty.exe +list")));
    try testing.expectEqual(@as(usize, 11), argv0Len(w("ghoztty.exe\t+list")));
    try testing.expectEqual(@as(usize, 20), argv0Len(w("\"C:\\Pro Files\\g.exe\" +list")));
    // An unterminated quote consumes the whole line, as the CRT does.
    try testing.expectEqual(@as(usize, 9), argv0Len(w("\"C:\\a b c")));
}

test "childCommandLine: the tail arrives byte for byte" {
    const a = testing.allocator;
    const target = w("C:\\Users\\x\\Programs\\Ghoztty\\app-1.57.14\\ghoztty.com");

    const plain = try childCommandLine(a, target, w("ghoztty +list --json"));
    defer a.free(plain);
    try testing.expectEqualSlices(u16, w("\"C:\\Users\\x\\Programs\\Ghoztty\\app-1.57.14\\ghoztty.com\" +list --json"), plain);

    // Quotes, backslash-before-quote and doubled spaces are NOT re-parsed.
    const tricky = try childCommandLine(a, target, w("\"C:\\P F\\ghoztty.com\"  +send-keys \"a \\\"b\\\\\" c\\\\"));
    defer a.free(tricky);
    try testing.expectEqualSlices(u16, w("\"C:\\Users\\x\\Programs\\Ghoztty\\app-1.57.14\\ghoztty.com\"  +send-keys \"a \\\"b\\\\\" c\\\\"), tricky);

    const bare = try childCommandLine(a, target, w("ghoztty.exe"));
    defer a.free(bare);
    try testing.expectEqualSlices(u16, w("\"C:\\Users\\x\\Programs\\Ghoztty\\app-1.57.14\\ghoztty.com\""), bare);
}
