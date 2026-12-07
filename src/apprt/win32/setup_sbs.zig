//! Ghoztty-Setup.exe's side-by-side install (T4088 step 3, T4157): lay out
//! the per-user install that updates by unpacking a new version beside the
//! running one (`update_sbs.zig`) instead of through Windows Installer, and
//! take it all back out again on uninstall.
//!
//! What an install leaves behind, under `<root>` = `%LOCALAPPDATA%\Programs\
//! Ghoztty` (`Ghoztty-Debug` for a Debug build, so a dev run never lands on the
//! user's real install):
//!
//!     <root>\ghoztty.exe, ghoztty-agent.exe   the stable launcher, GUI link (T4117)
//!     <root>\ghoztty.com                      the stable launcher, console link
//!     <root>\uninstall.exe                    this program without a package
//!     <root>\current.json, app-<v>\...        written by `update_sbs.apply`
//!     Start menu\Programs\Ghoztty.lnk         target <root>\ghoztty.exe
//!     HKCU\Environment Path                   <root> appended (its ghoztty.com)
//!     HKCU\...\Uninstall\Ghoztty              the Apps and Features entry
//!
//! Every one of those names the ROOT, never `app-<v>`, so no update ever has
//! to rewrite them. The `ghoztty://` handler and the agent's sign-in Run value
//! are NOT written here: the app writes both on its first launch and they name
//! the root launcher under this layout (T4119). The uninstall removes them too,
//! but only when they still name this root, since another copy may own them.
//!
//! Uninstall (`uninstall.exe --uninstall`, the Apps and Features button):
//!  1. Every process whose image lives under the root - the app, the agent,
//!     the launchers waiting on them, the PTY holders under `holder\` (T4120)
//!     - is named, and the uninstall asks before ending them. A No leaves
//!     everything exactly as it was: no image a live holder runs from is ever
//!     deleted out from under it.
//!  2. The uninstaller moves its own image out of the root (a running image
//!     can be renamed though not deleted) into %TEMP%.
//!  3. The root is deleted. A failure here keeps every registration, so Apps
//!     and Features still offers the uninstall to try again.
//!  4. The shortcut, the PATH entry, the Apps and Features entry, and the Run
//!     value and protocol class when they name this root.
//!
//! `install` refuses a root that holds an MSI-installed Ghoztty (files at the
//! root, no `current.json`): replacing the MSI's `ghoztty.exe` with a launcher
//! would break the MSI product without removing it. Its caller then converts a
//! root an installed MSI product claims in place instead (`setup_main.zig`,
//! T4167, through `msi_migrate.zig`, T4164, which reuses the shortcut, PATH and
//! Apps and Features writers below), and refuses only a root no product claims.

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;

const w32 = @import("win32.zig");
const layout = @import("sbs_layout.zig");
const move_image = @import("move_image.zig");
const update_sbs = @import("update_sbs.zig");
const path_env = @import("../../os/path_env.zig");
const run_key = @import("../../remote/run_key.zig");
const agent_lineage = @import("../../remote/agent_lineage.zig");

const log = std.log.scoped(.setup);

// =============================================================================
// The pure half
// =============================================================================

/// The names one build lineage installs under. Debug never shares a name with
/// a release, the rule every registration in this repo follows.
pub const Identity = struct {
    /// The root folder's leaf under `Programs` and the Apps and Features key.
    product: []const u8,
    /// What Apps and Features shows.
    display_name: []const u8,
    /// The Start-menu shortcut's file name.
    shortcut: []const u8,
    /// The agent's Run value before any sandbox suffix (`LocalAgent`).
    run_value: []const u8,
    /// The protocol class the app registers (`url_scheme.registeredScheme`).
    scheme: []const u8,
};

pub fn identityFor(debug: bool) Identity {
    return if (debug) .{
        .product = "Ghoztty-Debug",
        .display_name = "Ghoztty (Debug)",
        .shortcut = "Ghoztty (Debug).lnk",
        .run_value = "GhozttyAgent-debug",
        .scheme = "ghoztty-debug",
    } else .{
        .product = "Ghoztty",
        .display_name = "Ghoztty",
        .shortcut = "Ghoztty.lnk",
        .run_value = "GhozttyAgent",
        .scheme = "ghoztty",
    };
}

pub const publisher = "dzearing";
pub const uninstaller_name = "uninstall.exe";
pub const uninstall_flag = "--uninstall";
pub const arp_parent = "Software\\Microsoft\\Windows\\CurrentVersion\\Uninstall";
pub const env_subkey = "Environment";
/// Where a Debug sandbox (`GHOZTTY_SETUP_SANDBOX=<tag>`) puts the keys a real
/// install writes under `arp_parent` and `Environment`.
pub const sandbox_parent = run_key.test_parent;

/// Which launcher link each root image is.
pub const LauncherKind = enum { gui, console };
pub const root_images = [_]struct { name: []const u8, kind: LauncherKind }{
    .{ .name = "ghoztty.exe", .kind = .gui },
    .{ .name = "ghoztty-agent.exe", .kind = .gui },
    .{ .name = "ghoztty.com", .kind = .console },
};

/// The version a release ZIP's file name carries:
/// `Ghoztty-portable-<version>-x64.zip` (release-windows.yml's name), or null.
pub fn versionFromZipName(path: []const u8) ?[]const u8 {
    const base = std.fs.path.basenameWindows(path);
    if (!std.ascii.startsWithIgnoreCase(base, update_sbs.zip_asset_prefix)) return null;
    const tail = "-x64.zip";
    if (base.len < update_sbs.zip_asset_prefix.len + tail.len) return null;
    if (!std.ascii.endsWithIgnoreCase(base, tail)) return null;
    const v = base[update_sbs.zip_asset_prefix.len .. base.len - tail.len];
    if (layout.parseVersion(v) == null) return null;
    return v;
}

/// Whether `path` is `root` itself or anything beneath it. Case-insensitive,
/// either separator, and on a component boundary: `C:\G` does not contain
/// `C:\Ghoztty`.
pub fn isUnder(path: []const u8, root: []const u8) bool {
    const r = std.mem.trimRight(u8, root, "\\/");
    if (r.len == 0 or path.len < r.len) return false;
    for (path[0..r.len], r) |a, b| {
        const na: u8 = if (a == '/') '\\' else std.ascii.toLower(a);
        const nb: u8 = if (b == '/') '\\' else std.ascii.toLower(b);
        if (na != nb) return false;
    }
    return path.len == r.len or path[r.len] == '\\' or path[r.len] == '/';
}

/// The program a registered command line runs: its first token, quoted or
/// not. `"C:\x\ghoztty.exe" "%1"` -> `C:\x\ghoztty.exe`.
pub fn commandProgram(command: []const u8) []const u8 {
    const s = std.mem.trimLeft(u8, command, " \t");
    if (s.len > 0 and s[0] == '"') {
        const end = std.mem.indexOfScalarPos(u8, s, 1, '"') orelse s.len;
        return s[1..end];
    }
    const end = std.mem.indexOfAny(u8, s, " \t") orelse s.len;
    return s[0..end];
}

/// Whether a registered command line runs a program inside `root`: the test
/// the uninstall applies before removing a registration it did not write.
pub fn commandNamesRoot(command: []const u8, root: []const u8) bool {
    const prog = commandProgram(command);
    return prog.len > 0 and isUnder(prog, root);
}

/// `"<root>\uninstall.exe" --uninstall`: the Apps and Features command.
pub fn uninstallString(buf: []u8, root: []const u8) ![]const u8 {
    return std.fmt.bufPrint(buf, "\"{s}\\{s}\" {s}", .{ std.mem.trimRight(u8, root, "\\/"), uninstaller_name, uninstall_flag });
}

/// What a root folder already holds, and so whether an install may proceed.
pub const RootState = enum {
    /// No folder, or an empty one.
    empty,
    /// A side-by-side install (`current.json` or an `app-*` folder is there).
    side_by_side,
    /// `ghoztty.exe` at the top with no side-by-side marker: the MSI's layout,
    /// or a portable unpack. Not ours to overwrite (T4158 migrates it).
    other_install,
};

/// `has_uninstaller` counts as ours: it is placed before the release is
/// unpacked, so an install that failed after it must still be retryable.
pub fn classifyRoot(has_current: bool, has_app_dir: bool, has_uninstaller: bool, has_root_exe: bool) RootState {
    if (has_current or has_app_dir or has_uninstaller) return .side_by_side;
    if (has_root_exe) return .other_install;
    return .empty;
}

// =============================================================================
// The OS half
// =============================================================================

/// The images the install writes besides the release itself.
pub const Images = struct {
    launcher_gui: []const u8,
    launcher_console: []const u8,
    uninstaller: []const u8,
};

/// Where everything goes. A real install derives it from the profile; a Debug
/// sandbox points the registry at a private test key.
pub const Places = struct {
    root: []const u8,
    start_menu: []const u8,
    /// Null for the real keys; else the HKCU key that stands in for both
    /// `arp_parent`'s parent and `Environment`.
    sandbox_key: ?[]const u8 = null,
    id: Identity,

    pub fn arpKey(self: Places, arena: Allocator) ![]const u8 {
        if (self.sandbox_key) |k| return std.fmt.allocPrint(arena, "{s}\\Uninstall\\{s}", .{ k, self.id.product });
        return std.fmt.allocPrint(arena, "{s}\\{s}", .{ arp_parent, self.id.product });
    }

    pub fn envKey(self: Places, arena: Allocator) ![]const u8 {
        if (self.sandbox_key) |k| return std.fmt.allocPrint(arena, "{s}\\{s}", .{ k, env_subkey });
        return env_subkey;
    }

    pub fn shortcutPath(self: Places, arena: Allocator) ![]const u8 {
        return std.fs.path.join(arena, &.{ self.start_menu, self.id.shortcut });
    }
};

pub const InstallError = error{
    /// The root holds a Ghoztty this layout does not own (`RootState.other_install`).
    OtherInstall,
    NoVersion,
} || anyerror;

/// Lay out the side-by-side install of `zip` (`version`) under `places.root`.
/// Order: the images at the root (a launcher with nothing to start says so out
/// loud, so it is safe to place first), then the release (`update_sbs.apply`:
/// extract beside, then one flip), then the registrations, the Apps and
/// Features entry last, so the product appears installed only once it is.
pub fn install(arena: Allocator, places: Places, images: Images, zip: []const u8, version: []const u8) InstallError!void {
    if (layout.parseVersion(version) == null) return error.NoVersion;
    try std.fs.cwd().makePath(places.root);
    var root_dir = try std.fs.cwd().openDir(places.root, .{ .iterate = true });
    defer root_dir.close();

    switch (try rootState(root_dir)) {
        .other_install => {
            log.err("{s} holds a Ghoztty that is not a side-by-side install; refusing to overwrite it", .{places.root});
            return error.OtherInstall;
        },
        .empty, .side_by_side => {},
    }

    for (root_images) |img| {
        try placeImage(arena, root_dir, img.name, switch (img.kind) {
            .gui => images.launcher_gui,
            .console => images.launcher_console,
        });
    }
    try placeImage(arena, root_dir, uninstaller_name, images.uninstaller);

    const outcome = try update_sbs.apply(arena, places.root, zip, version);
    log.info("release {s}: {s}", .{ version, @tagName(outcome) });

    try writeShortcut(arena, places);
    try addToPath(arena, places);
    try writeArp(arena, places, version);
    log.warn("installed {s} {s} at {s}", .{ places.id.display_name, version, places.root });
}

fn rootState(root_dir: std.fs.Dir) !RootState {
    const has_current = if (root_dir.statFile(layout.current_file)) |_| true else |_| false;
    const has_root_exe = if (root_dir.statFile("ghoztty.exe")) |_| true else |_| false;
    const has_uninstaller = if (root_dir.statFile(uninstaller_name)) |_| true else |_| false;
    var has_app_dir = false;
    var it = root_dir.iterate();
    while (try it.next()) |e| {
        if (e.kind == .directory and layout.appDirVersion(e.name) != null) {
            has_app_dir = true;
            break;
        }
    }
    return classifyRoot(has_current, has_app_dir, has_uninstaller, has_root_exe);
}

/// Put `bytes` at `<root>\name`. Unchanged bytes are left alone. A running
/// image (a launcher still waiting on the app) cannot be replaced but can be
/// renamed, so it is moved aside to `name.old-<pid>` first; leftovers from
/// earlier installs are cleared best-effort.
fn placeImage(arena: Allocator, root_dir: std.fs.Dir, name: []const u8, bytes: []const u8) !void {
    if (bytes.len == 0) return error.MissingImage;
    clearAside(arena, root_dir, name);
    if (root_dir.readFileAlloc(arena, name, bytes.len + 1)) |cur| {
        if (std.mem.eql(u8, cur, bytes)) return;
    } else |_| {}

    const pid = std.os.windows.GetCurrentProcessId();
    const tmp = try std.fmt.allocPrint(arena, "{s}.new-{d}", .{ name, pid });
    try root_dir.writeFile(.{ .sub_path = tmp, .data = bytes });
    errdefer root_dir.deleteFile(tmp) catch {};
    root_dir.rename(tmp, name) catch |err| switch (err) {
        error.AccessDenied => {
            const aside = try std.fmt.allocPrint(arena, "{s}.old-{d}", .{ name, pid });
            // `name` is the running image: MoveFileExW, never std's rename,
            // which opens it for writing and is refused (T4166). `tmp` is
            // not running, so std's rename is fine for it.
            try move_image.moveIn(root_dir, name, aside, .{});
            try root_dir.rename(tmp, name);
            log.info("{s} was in use; the old image waits as {s}", .{ name, aside });
        },
        else => return err,
    };
}

fn clearAside(arena: Allocator, root_dir: std.fs.Dir, name: []const u8) void {
    const prefix = std.fmt.allocPrint(arena, "{s}.old-", .{name}) catch return;
    var it = root_dir.iterate();
    var doomed: std.ArrayList([]const u8) = .empty;
    while (it.next() catch null) |e| {
        if (e.kind == .file and std.ascii.startsWithIgnoreCase(e.name, prefix))
            doomed.append(arena, arena.dupe(u8, e.name) catch continue) catch {};
    }
    for (doomed.items) |d| root_dir.deleteFile(d) catch {};
}

// --- the Start-menu shortcut (IShellLinkW) -----------------------------------

const GUID = w32.GUID;
const HRESULT = w32.HRESULT;
const CLSID_ShellLink: GUID = .{ .Data1 = 0x00021401, .Data2 = 0, .Data3 = 0, .Data4 = .{ 0xC0, 0, 0, 0, 0, 0, 0, 0x46 } };
const IID_IShellLinkW: GUID = .{ .Data1 = 0x000214F9, .Data2 = 0, .Data3 = 0, .Data4 = .{ 0xC0, 0, 0, 0, 0, 0, 0, 0x46 } };
const IID_IPersistFile: GUID = .{ .Data1 = 0x0000010B, .Data2 = 0, .Data3 = 0, .Data4 = .{ 0xC0, 0, 0, 0, 0, 0, 0, 0x46 } };

const Slot = *const anyopaque;

const IShellLinkW = extern struct {
    vtable: *const extern struct {
        QueryInterface: *const fn (*IShellLinkW, *const GUID, *?*anyopaque) callconv(.winapi) HRESULT,
        AddRef: Slot,
        Release: *const fn (*IShellLinkW) callconv(.winapi) u32,
        GetPath: Slot,
        GetIDList: Slot,
        SetIDList: Slot,
        GetDescription: Slot,
        SetDescription: *const fn (*IShellLinkW, [*:0]const u16) callconv(.winapi) HRESULT,
        GetWorkingDirectory: Slot,
        SetWorkingDirectory: *const fn (*IShellLinkW, [*:0]const u16) callconv(.winapi) HRESULT,
        GetArguments: Slot,
        SetArguments: Slot,
        GetHotkey: Slot,
        SetHotkey: Slot,
        GetShowCmd: Slot,
        SetShowCmd: Slot,
        GetIconLocation: Slot,
        SetIconLocation: *const fn (*IShellLinkW, [*:0]const u16, i32) callconv(.winapi) HRESULT,
        SetRelativePath: Slot,
        Resolve: Slot,
        SetPath: *const fn (*IShellLinkW, [*:0]const u16) callconv(.winapi) HRESULT,
    },
};

const IPersistFile = extern struct {
    vtable: *const extern struct {
        QueryInterface: Slot,
        AddRef: Slot,
        Release: *const fn (*IPersistFile) callconv(.winapi) u32,
        GetClassID: Slot,
        IsDirty: Slot,
        Load: Slot,
        Save: *const fn (*IPersistFile, [*:0]const u16, i32) callconv(.winapi) HRESULT,
        SaveCompleted: Slot,
        GetCurFile: Slot,
    },
};

fn failed(hr: HRESULT) bool {
    return hr < 0;
}

pub fn writeShortcut(arena: Allocator, places: Places) !void {
    try std.fs.cwd().makePath(places.start_menu);
    const lnk = try places.shortcutPath(arena);
    const target = try std.fs.path.join(arena, &.{ places.root, "ghoztty.exe" });

    const init_hr = w32.CoInitializeEx(null, w32.COINIT_APARTMENTTHREADED);
    defer if (!failed(init_hr)) w32.CoUninitialize();

    var raw: ?*anyopaque = null;
    if (failed(w32.CoCreateInstance(&CLSID_ShellLink, null, w32.CLSCTX_INPROC_SERVER, &IID_IShellLinkW, &raw)) or raw == null)
        return error.ShellLinkUnavailable;
    const link: *IShellLinkW = @ptrCast(@alignCast(raw.?));
    defer _ = link.vtable.Release(link);

    const target_w = try std.unicode.wtf8ToWtf16LeAllocZ(arena, target);
    const root_w = try std.unicode.wtf8ToWtf16LeAllocZ(arena, places.root);
    if (failed(link.vtable.SetPath(link, target_w.ptr))) return error.ShellLinkFailed;
    _ = link.vtable.SetWorkingDirectory(link, root_w.ptr);
    _ = link.vtable.SetIconLocation(link, target_w.ptr, 0);
    _ = link.vtable.SetDescription(link, std.unicode.utf8ToUtf16LeStringLiteral("Ghoztty terminal emulator"));

    var pf_raw: ?*anyopaque = null;
    if (failed(link.vtable.QueryInterface(link, &IID_IPersistFile, &pf_raw)) or pf_raw == null)
        return error.ShellLinkFailed;
    const pf: *IPersistFile = @ptrCast(@alignCast(pf_raw.?));
    defer _ = pf.vtable.Release(pf);
    const lnk_w = try std.unicode.wtf8ToWtf16LeAllocZ(arena, lnk);
    if (failed(pf.vtable.Save(pf, lnk_w.ptr, 1))) return error.ShellLinkSaveFailed;
    log.info("shortcut {s} -> {s}", .{ lnk, target });
}

// --- registry ------------------------------------------------------------------

extern "advapi32" fn RegDeleteTreeW(hKey: w32.HKEY, lpSubKey: ?[*:0]const u16) callconv(.winapi) u32;
extern "advapi32" fn RegDeleteValueW(hKey: w32.HKEY, lpValueName: [*:0]const u16) callconv(.winapi) u32;
extern "advapi32" fn RegDeleteKeyW(hKey: w32.HKEY, lpSubKey: [*:0]const u16) callconv(.winapi) u32;

const REG_DWORD: u32 = 4;
const ERROR_FILE_NOT_FOUND: u32 = 2;

fn createKey(arena: Allocator, path: []const u8) !w32.HKEY {
    const path_w = try std.unicode.utf8ToUtf16LeAllocZ(arena, path);
    var key: w32.HKEY = undefined;
    if (w32.RegCreateKeyExW(w32.HKEY_CURRENT_USER, path_w.ptr, 0, null, 0, w32.KEY_QUERY_VALUE | w32.KEY_SET_VALUE, null, &key, null) != w32.ERROR_SUCCESS)
        return error.RegCreateFailed;
    return key;
}

fn openKey(arena: Allocator, path: []const u8, access: u32) ?w32.HKEY {
    const path_w = std.unicode.utf8ToUtf16LeAllocZ(arena, path) catch return null;
    var key: w32.HKEY = undefined;
    if (w32.RegOpenKeyExW(w32.HKEY_CURRENT_USER, path_w.ptr, 0, access, &key) != w32.ERROR_SUCCESS) return null;
    return key;
}

fn setString(arena: Allocator, key: w32.HKEY, name: []const u8, value: []const u8, kind: u32) !void {
    const name_w = try std.unicode.utf8ToUtf16LeAllocZ(arena, name);
    const value_w = try std.unicode.wtf8ToWtf16LeAllocZ(arena, value);
    const bytes: [*]const u8 = @ptrCast(value_w.ptr);
    if (w32.RegSetValueExW(key, name_w.ptr, 0, kind, bytes, @intCast((value_w.len + 1) * 2)) != w32.ERROR_SUCCESS)
        return error.RegSetFailed;
}

fn setDword(arena: Allocator, key: w32.HKEY, name: []const u8, value: u32) !void {
    const name_w = try std.unicode.utf8ToUtf16LeAllocZ(arena, name);
    const v = value;
    if (w32.RegSetValueExW(key, name_w.ptr, 0, REG_DWORD, @ptrCast(&v), 4) != w32.ERROR_SUCCESS)
        return error.RegSetFailed;
}

/// A string value, or null when it is absent or not a string. `kind_out`
/// receives its type.
fn readString(arena: Allocator, key: w32.HKEY, name: []const u8, kind_out: ?*u32) ?[]const u8 {
    const name_w = std.unicode.utf8ToUtf16LeAllocZ(arena, name) catch return null;
    var kind: u32 = 0;
    var size: u32 = 0;
    if (w32.RegQueryValueExW(key, name_w.ptr, null, &kind, null, &size) != w32.ERROR_SUCCESS) return null;
    if (kind != w32.REG_SZ and kind != w32.REG_EXPAND_SZ) return null;
    if (kind_out) |k| k.* = kind;
    const buf = arena.alloc(u16, size / 2 + 1) catch return null;
    var got: u32 = @intCast(buf.len * 2);
    if (w32.RegQueryValueExW(key, name_w.ptr, null, &kind, @ptrCast(buf.ptr), &got) != w32.ERROR_SUCCESS) return null;
    var wide: []const u16 = buf[0 .. got / 2];
    while (wide.len > 0 and wide[wide.len - 1] == 0) wide = wide[0 .. wide.len - 1];
    return std.unicode.wtf16LeToWtf8Alloc(arena, wide) catch null;
}

pub fn writeArp(arena: Allocator, places: Places, version: []const u8) !void {
    const key = try createKey(arena, try places.arpKey(arena));
    defer _ = w32.RegCloseKey(key);
    var buf: [std.fs.max_path_bytes + 64]u8 = undefined;
    const icon = try std.fmt.allocPrint(arena, "{s}\\ghoztty.exe,0", .{places.root});
    try setString(arena, key, "DisplayName", places.id.display_name, w32.REG_SZ);
    try setString(arena, key, "DisplayVersion", version, w32.REG_SZ);
    try setString(arena, key, "Publisher", publisher, w32.REG_SZ);
    try setString(arena, key, "DisplayIcon", icon, w32.REG_SZ);
    try setString(arena, key, "InstallLocation", places.root, w32.REG_SZ);
    try setString(arena, key, "UninstallString", try uninstallString(&buf, places.root), w32.REG_SZ);
    try setDword(arena, key, "NoModify", 1);
    try setDword(arena, key, "NoRepair", 1);
    try setDword(arena, key, "EstimatedSize", estimatedSizeKb(arena, places.root, version));
}

fn estimatedSizeKb(arena: Allocator, root: []const u8, version: []const u8) u32 {
    const app = std.fmt.allocPrint(arena, "{s}\\{s}{s}", .{ root, layout.app_dir_prefix, version }) catch return 0;
    var dir = std.fs.cwd().openDir(app, .{ .iterate = true }) catch return 0;
    defer dir.close();
    var walker = dir.walk(arena) catch return 0;
    var total: u64 = 0;
    while (walker.next() catch null) |e| {
        if (e.kind != .file) continue;
        const st = e.dir.statFile(e.basename) catch continue;
        total += st.size;
    }
    return @intCast(@min(total / 1024, std.math.maxInt(u32)));
}

const Expander = struct {
    arena: Allocator,
    pub fn expand(self: Expander, entry: []const u8) []const u8 {
        if (std.mem.indexOfScalar(u8, entry, '%') == null) return entry;
        const entry_w = std.unicode.wtf8ToWtf16LeAllocZ(self.arena, entry) catch return entry;
        const need = w32.ExpandEnvironmentStringsW(entry_w, null, 0);
        if (need == 0) return entry;
        const buf = self.arena.alloc(u16, need) catch return entry;
        const n = w32.ExpandEnvironmentStringsW(entry_w, buf.ptr, need);
        if (n == 0 or n > need) return entry;
        return std.unicode.wtf16LeToWtf8Alloc(self.arena, buf[0 .. n - 1]) catch entry;
    }
};

pub fn addToPath(arena: Allocator, places: Places) !void {
    const key = try createKey(arena, try places.envKey(arena));
    defer _ = w32.RegCloseKey(key);
    var kind: u32 = w32.REG_EXPAND_SZ;
    const cur = readString(arena, key, "Path", &kind) orelse "";
    const exp: Expander = .{ .arena = arena };
    if (path_env.contains(cur, places.root) or containsExpanded(cur, places.root, exp)) return;
    const next = try path_env.append(arena, cur, places.root);
    try setString(arena, key, "Path", next, kind);
    broadcastEnvironment(places);
    log.info("PATH += {s}", .{places.root});
}

fn containsExpanded(value: []const u8, dir: []const u8, exp: Expander) bool {
    var it = std.mem.splitScalar(u8, value, ';');
    while (it.next()) |e| if (path_env.normalize(e).len > 0 and path_env.eqlDir(exp.expand(e), dir)) return true;
    return false;
}

fn removeFromPath(arena: Allocator, places: Places) void {
    const key = openKey(arena, places.envKey(arena) catch return, w32.KEY_QUERY_VALUE | w32.KEY_SET_VALUE) orelse return;
    defer _ = w32.RegCloseKey(key);
    var kind: u32 = w32.REG_EXPAND_SZ;
    const cur = readString(arena, key, "Path", &kind) orelse return;
    const next = (path_env.remove(arena, cur, places.root, Expander{ .arena = arena }) catch return) orelse return;
    setString(arena, key, "Path", next, kind) catch |err| {
        log.warn("PATH entry {s} not removed: {}", .{ places.root, err });
        return;
    };
    broadcastEnvironment(places);
    log.info("PATH -= {s}", .{places.root});
}

fn broadcastEnvironment(places: Places) void {
    if (places.sandbox_key != null) return;
    const env_w = std.unicode.utf8ToUtf16LeStringLiteral("Environment");
    _ = w32.SendMessageTimeoutW(w32.HWND_BROADCAST, w32.WM_SETTINGCHANGE, 0, @bitCast(@intFromPtr(env_w)), w32.SMTO_ABORTIFHUNG, 5000, null);
}

// --- uninstall -------------------------------------------------------------------

extern "kernel32" fn K32EnumProcesses(lpidProcess: [*]u32, cb: u32, lpcbNeeded: *u32) callconv(.winapi) w32.BOOL;
extern "kernel32" fn TerminateProcess(hProcess: w32.HANDLE, uExitCode: u32) callconv(.winapi) w32.BOOL;
extern "kernel32" fn GetModuleFileNameW(hModule: ?*anyopaque, lpFilename: [*]u16, nSize: u32) callconv(.winapi) u32;
extern "kernel32" fn MoveFileExW(from: [*:0]const u16, to: ?[*:0]const u16, flags: u32) callconv(.winapi) w32.BOOL;

const PROCESS_TERMINATE: u32 = 0x0001;
const SYNCHRONIZE: u32 = 0x00100000;

pub const Running = struct { pid: u32, image: []const u8 };

/// Every process (but this one) whose image lives under `root`.
pub fn runningUnder(arena: Allocator, root: []const u8) ![]Running {
    var pids: [4096]u32 = undefined;
    var needed: u32 = 0;
    if (K32EnumProcesses(&pids, @sizeOf(@TypeOf(pids)), &needed) == 0) return error.EnumProcessesFailed;
    const n = needed / @sizeOf(u32);
    const self_pid = std.os.windows.GetCurrentProcessId();
    var out: std.ArrayList(Running) = .empty;
    for (pids[0..n]) |pid| {
        if (pid == 0 or pid == self_pid) continue;
        const h = w32.OpenProcess(w32.PROCESS_QUERY_LIMITED_INFORMATION, 0, pid) orelse continue;
        defer _ = w32.CloseHandle(h);
        var buf: [std.os.windows.PATH_MAX_WIDE]u16 = undefined;
        var len: u32 = buf.len;
        if (w32.QueryFullProcessImageNameW(h, 0, &buf, &len) == 0) continue;
        const image = std.unicode.wtf16LeToWtf8Alloc(arena, buf[0..len]) catch continue;
        if (isUnder(image, root)) try out.append(arena, .{ .pid = pid, .image = image });
    }
    return out.items;
}

/// End every process in `procs` and wait for each to go (5 s apiece).
pub fn endAll(procs: []const Running) void {
    for (procs) |p| {
        const h = w32.OpenProcess(PROCESS_TERMINATE | SYNCHRONIZE, 0, p.pid) orelse continue;
        defer _ = w32.CloseHandle(h);
        _ = TerminateProcess(h, 1);
        _ = w32.WaitForSingleObject(h, 5000);
        log.info("ended {d} {s}", .{ p.pid, p.image });
    }
}

/// This program's own image path.
pub fn selfPath(arena: Allocator) ![]const u8 {
    var buf: [std.os.windows.PATH_MAX_WIDE]u16 = undefined;
    const n = GetModuleFileNameW(null, &buf, buf.len);
    if (n == 0 or n >= buf.len) return error.NoSelfPath;
    return std.unicode.wtf16LeToWtf8Alloc(arena, buf[0..n]);
}

/// Move this running image out of `root` into %TEMP%, so the root can be
/// deleted whole. A no-op when it is not under the root.
fn relocateSelf(arena: Allocator, root: []const u8) !void {
    const self = try selfPath(arena);
    if (!isUnder(self, root)) return;
    const temp = std.process.getEnvVarOwned(arena, "TEMP") catch return error.NoTemp;
    const dest = try std.fmt.allocPrint(arena, "{s}\\ghoztty-uninstall-{d}.exe", .{ temp, std.os.windows.GetCurrentProcessId() });
    const from_w = try std.unicode.wtf8ToWtf16LeAllocZ(arena, self);
    const to_w = try std.unicode.wtf8ToWtf16LeAllocZ(arena, dest);
    if (MoveFileExW(from_w.ptr, to_w.ptr, std.os.windows.MOVEFILE_REPLACE_EXISTING) == 0) return error.RelocateFailed;
    log.info("uninstaller moved out of the root to {s}", .{dest});
}

/// Remove the install at `places.root`. The caller has already ended (or been
/// told there are no) processes running from it.
pub fn uninstall(arena: Allocator, places: Places) !void {
    try relocateSelf(arena, places.root);
    std.fs.cwd().deleteTree(places.root) catch |err| {
        log.err("{s} could not be removed: {}; every registration is kept so the uninstall can be run again", .{ places.root, err });
        return err;
    };
    if (std.fs.cwd().access(places.root, .{})) |_| return error.RootSurvived else |_| {}

    const lnk = try places.shortcutPath(arena);
    std.fs.cwd().deleteFile(lnk) catch |err| if (err != error.FileNotFound) log.warn("shortcut {s} not removed: {}", .{ lnk, err });
    removeFromPath(arena, places);
    removeRunValue(arena, places);
    removeSchemeClass(arena, places);
    const arp = try places.arpKey(arena);
    const arp_w = try std.unicode.utf8ToUtf16LeAllocZ(arena, arp);
    const rc = RegDeleteTreeW(w32.HKEY_CURRENT_USER, arp_w.ptr);
    if (rc == w32.ERROR_SUCCESS) _ = RegDeleteKeyW(w32.HKEY_CURRENT_USER, arp_w.ptr);
    log.warn("uninstalled {s}", .{places.root});
}

fn removeRunValue(arena: Allocator, places: Places) void {
    var sub_buf: [run_key.max_subkey_len]u8 = undefined;
    const sub = run_key.subkeyFromEnv(&sub_buf);
    var name_buf: [64]u8 = undefined;
    var sfx_buf: [agent_lineage.max_len]u8 = undefined;
    const name = agent_lineage.appendSuffix(&name_buf, places.id.run_value, agent_lineage.fromEnv(&sfx_buf)) catch places.id.run_value;
    const key = openKey(arena, sub, w32.KEY_QUERY_VALUE | w32.KEY_SET_VALUE) orelse return;
    defer _ = w32.RegCloseKey(key);
    const cmd = readString(arena, key, name, null) orelse return;
    if (!commandNamesRoot(cmd, places.root)) {
        log.info("Run value {s} names another copy ({s}); left alone", .{ name, cmd });
        return;
    }
    const name_w = std.unicode.utf8ToUtf16LeAllocZ(arena, name) catch return;
    _ = RegDeleteValueW(key, name_w.ptr);
    log.info("Run value {s} removed", .{name});
}

fn removeSchemeClass(arena: Allocator, places: Places) void {
    const class = std.fmt.allocPrint(arena, "Software\\Classes\\{s}", .{places.id.scheme}) catch return;
    const cmd_key = std.fmt.allocPrint(arena, "{s}\\shell\\open\\command", .{class}) catch return;
    const key = openKey(arena, cmd_key, w32.KEY_QUERY_VALUE) orelse return;
    const cmd = readString(arena, key, "", null);
    _ = w32.RegCloseKey(key);
    if (cmd == null or !commandNamesRoot(cmd.?, places.root)) {
        log.info("{s}:// names another copy; left alone", .{places.id.scheme});
        return;
    }
    const class_w = std.unicode.utf8ToUtf16LeAllocZ(arena, class) catch return;
    if (RegDeleteTreeW(w32.HKEY_CURRENT_USER, class_w.ptr) == w32.ERROR_SUCCESS)
        _ = RegDeleteKeyW(w32.HKEY_CURRENT_USER, class_w.ptr);
    log.info("{s}:// handler removed", .{places.id.scheme});
}

// ---------------------------------------------------------------------------

const testing = std.testing;

test "T4166: placeImage replaces a RUNNING image by moving it aside" {
    var tmp = testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const dir = try tmp.dir.realpathAlloc(arena, ".");
    var child = try move_image.startRunningImage(arena, dir, "ghoztty.exe");
    defer if (child.kill()) |_| {} else |_| {};

    // Before T4166 the move-aside was Dir.rename, which is refused with
    // AccessDenied on a running image: Setup failed over a launcher that was
    // still waiting on the app.
    try placeImage(arena, tmp.dir, "ghoztty.exe", "new launcher bytes");
    var buf: [64]u8 = undefined;
    try testing.expectEqualStrings("new launcher bytes", try tmp.dir.readFile("ghoztty.exe", &buf));
    const aside = try std.fmt.allocPrint(arena, "ghoztty.exe.old-{d}", .{std.os.windows.GetCurrentProcessId()});
    try tmp.dir.access(aside, .{});
}

test "identityFor: Debug never shares a release name" {
    const r = identityFor(false);
    const d = identityFor(true);
    try testing.expectEqualStrings("Ghoztty", r.product);
    try testing.expect(!std.mem.eql(u8, r.product, d.product));
    try testing.expect(!std.mem.eql(u8, r.shortcut, d.shortcut));
    try testing.expect(!std.mem.eql(u8, r.run_value, d.run_value));
    try testing.expect(!std.mem.eql(u8, r.scheme, d.scheme));
}

test "versionFromZipName: the release ZIP's name, and nothing else" {
    try testing.expectEqualStrings("1.57.27", versionFromZipName("C:\\t\\Ghoztty-portable-1.57.27-x64.zip").?);
    try testing.expectEqualStrings("2.0.0-rc.1", versionFromZipName("Ghoztty-portable-2.0.0-rc.1-x64.zip").?);
    try testing.expect(versionFromZipName("Ghoztty-portable--x64.zip") == null);
    try testing.expect(versionFromZipName("Ghoztty-1.57.27-x64.msi") == null);
    try testing.expect(versionFromZipName("Ghoztty-portable-..\\x-x64.zip") == null);
    try testing.expect(versionFromZipName("Ghoztty-portable-1.0.0-arm64.zip") == null);
}

test "isUnder: component boundary, case and separators" {
    try testing.expect(isUnder("C:\\Users\\x\\Programs\\Ghoztty\\app-1.0.0\\ghoztty.exe", "c:\\users\\X\\programs\\ghoztty"));
    try testing.expect(isUnder("C:\\G\\holder\\ghoztty-pty-host-3.exe", "C:\\G\\"));
    try testing.expect(isUnder("C:/G/x.exe", "C:\\G"));
    try testing.expect(isUnder("C:\\G", "C:\\G"));
    try testing.expect(!isUnder("C:\\Ghoztty\\x.exe", "C:\\G"));
    try testing.expect(!isUnder("C:\\G", "C:\\G\\sub"));
    try testing.expect(!isUnder("C:\\x.exe", ""));
}

test "commandNamesRoot: quoted and bare programs, arguments ignored" {
    const root = "C:\\Users\\x\\AppData\\Local\\Programs\\Ghoztty";
    try testing.expect(commandNamesRoot("\"" ++ root ++ "\\ghoztty.exe\" \"%1\"", root));
    try testing.expect(commandNamesRoot(root ++ "\\ghoztty-agent.exe --autostart", root));
    try testing.expect(!commandNamesRoot("\"D:\\portable\\Ghoztty\\ghoztty.exe\" \"%1\"", root));
    // An argument naming the root is not the program naming it.
    try testing.expect(!commandNamesRoot("\"C:\\other.exe\" " ++ root ++ "\\ghoztty.exe", root));
    try testing.expect(!commandNamesRoot("", root));
    try testing.expectEqualStrings("C:\\a b\\c.exe", commandProgram("  \"C:\\a b\\c.exe\" x"));
}

test "uninstallString: the quoted uninstaller and its flag" {
    var buf: [256]u8 = undefined;
    try testing.expectEqualStrings("\"C:\\G\\uninstall.exe\" --uninstall", try uninstallString(&buf, "C:\\G\\"));
}

test "update_sbs.root_images: the same root files Setup writes, from the matching link" {
    // T4163: a migration lays out the root from app-<v>, Setup from its
    // embedded images. Both must produce the same root.
    try testing.expectEqual(root_images.len + 1, update_sbs.root_images.len);
    for (root_images) |mine| {
        const want = switch (mine.kind) {
            .gui => update_sbs.payload_launcher_gui,
            .console => update_sbs.payload_launcher_console,
        };
        var found = false;
        for (update_sbs.root_images) |theirs| {
            if (!std.mem.eql(u8, theirs.root_name, mine.name)) continue;
            try testing.expectEqualStrings(want, theirs.payload_name);
            found = true;
        }
        try testing.expect(found);
    }
    var found_uninstaller = false;
    for (update_sbs.root_images) |theirs| {
        if (!std.mem.eql(u8, theirs.root_name, uninstaller_name)) continue;
        try testing.expectEqualStrings(update_sbs.payload_uninstaller, theirs.payload_name);
        found_uninstaller = true;
    }
    try testing.expect(found_uninstaller);
}

test "classifyRoot: an MSI or portable layout is never overwritten" {
    try testing.expectEqual(RootState.empty, classifyRoot(false, false, false, false));
    try testing.expectEqual(RootState.side_by_side, classifyRoot(true, false, false, true));
    try testing.expectEqual(RootState.side_by_side, classifyRoot(false, true, false, true));
    // An earlier run of this setup that failed after placing the images.
    try testing.expectEqual(RootState.side_by_side, classifyRoot(false, false, true, true));
    try testing.expectEqual(RootState.other_install, classifyRoot(false, false, false, true));
}
