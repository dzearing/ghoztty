//! Where a side-by-side install's stable launcher sits for an image running
//! from one of its version folders (T4119). Pure path arithmetic, no I/O:
//! `self_exe.stableExePathAlloc` / `stableExeDirPathAlloc` are the callers that
//! add the existence check, and `install_location.isInstalledRelease` asks
//! which install an image belongs to.
//!
//! The layout is `src/apprt/win32/sbs_layout.zig`'s (T4088/T4117):
//! `<root>/ghoztty.exe` (the launcher) runs `<root>/app-<v>/ghoztty.exe`. A
//! registration names the root launcher; see `self_exe.zig` for why.

const std = @import("std");
const sbs_layout = @import("../apprt/win32/sbs_layout.zig");


/// Pure: `<root>\app-<v>\<name>` -> `<root>\<name>`, written into `buf`.
/// Null when the path is not inside a well-formed version folder (the MSI's
/// flat install, a portable unpack, zig-out, an `app-<v>.partial` folder).
/// Takes either separator, as `std.fs.path`'s Windows functions do.
pub fn launcherFor(buf: []u8, exe_path: []const u8) ?[]const u8 {
    const name = std.fs.path.basenameWindows(exe_path);
    if (name.len == 0) return null;
    const dir = std.fs.path.dirnameWindows(exe_path) orelse return null;
    if (sbs_layout.appDirVersion(std.fs.path.basenameWindows(dir)) == null) return null;
    const root = std.fs.path.dirnameWindows(dir) orelse return null;
    return std.fmt.bufPrint(buf, "{s}\\{s}", .{ root, name }) catch null;
}

/// Pure: the directory a registration names for siblings of `exe_path` -
/// `<root>` for `<root>\app-<v>\<name>`, else `exe_path`'s own directory.
pub fn stableDirFor(exe_path: []const u8) ?[]const u8 {
    const dir = std.fs.path.dirnameWindows(exe_path) orelse return null;
    if (sbs_layout.appDirVersion(std.fs.path.basenameWindows(dir)) == null) return dir;
    return std.fs.path.dirnameWindows(dir) orelse dir;
}

const testing = std.testing;

test "T4119: launcherFor maps a version-folder image to the root launcher" {
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const root = "C:\\Users\\u\\AppData\\Local\\Programs\\Ghoztty";
    try testing.expectEqualStrings(
        root ++ "\\ghoztty.exe",
        launcherFor(&buf, root ++ "\\app-1.57.24\\ghoztty.exe").?,
    );
    try testing.expectEqualStrings(
        root ++ "\\ghoztty-agent.exe",
        launcherFor(&buf, root ++ "\\app-1.57.24\\ghoztty-agent.exe").?,
    );
    // A pre-release folder is a version folder too.
    try testing.expectEqualStrings(
        root ++ "\\ghoztty.com",
        launcherFor(&buf, root ++ "\\app-1.58.0-rc.1\\ghoztty.com").?,
    );
}

test "T4119: launcherFor leaves every other install shape alone" {
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    // The MSI's flat INSTALLDIR, a portable unpack, zig-out.
    try testing.expect(launcherFor(&buf, "C:\\P\\Ghoztty\\ghoztty.exe") == null);
    try testing.expect(launcherFor(&buf, "D:\\Ghoztty-portable-x64\\Ghoztty\\ghoztty.exe") == null);
    try testing.expect(launcherFor(&buf, "D:\\git\\ghoztty\\zig-out\\bin\\ghoztty.exe") == null);
    // A half-extracted folder is never a version folder (T4118).
    try testing.expect(launcherFor(&buf, "C:\\G\\app-1.2.3.partial\\ghoztty.exe") == null);
    // Not a version at all.
    try testing.expect(launcherFor(&buf, "C:\\G\\app-latest\\ghoztty.exe") == null);
    try testing.expect(launcherFor(&buf, "C:\\G\\app-\\ghoztty.exe") == null);
    // No directory to climb out of.
    try testing.expect(launcherFor(&buf, "ghoztty.exe") == null);
    try testing.expect(launcherFor(&buf, "app-1.2.3\\ghoztty.exe") == null);
}

test "T4119: stableDirFor names the install root for a version folder, else the exe's own dir" {
    try testing.expectEqualStrings("C:\\G", stableDirFor("C:\\G\\app-1.2.3\\ghoztty.exe").?);
    try testing.expectEqualStrings("C:\\P\\Ghoztty", stableDirFor("C:\\P\\Ghoztty\\ghoztty.exe").?);
    try testing.expectEqualStrings("C:\\G\\app-1.2.3.partial", stableDirFor("C:\\G\\app-1.2.3.partial\\ghoztty.exe").?);
    try testing.expect(stableDirFor("ghoztty.exe") == null);
}
