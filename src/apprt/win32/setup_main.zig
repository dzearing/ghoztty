//! `Ghoztty-Setup.exe` - the installer's front door (T2197, split from T1247).
//!
//! A double-clicked MSI belongs to Windows Installer: when another installation
//! holds the installer, the transaction is refused before any custom action of
//! ours runs, and on 2026-08-31 all the user saw was a window that said
//! "configuring" and vanished. This exe runs BEFORE Windows Installer is asked,
//! so it can speak:
//!
//!   1. it writes the package it carries (embedded at build time from
//!      `-Dsetup-msi=<path>`) to `%LOCALAPPDATA%\ghoztty\setup\`, where it stays
//!      as the install's source for a later repair;
//!   2. it runs it through `MsiInstallProductW` at the same UI level a
//!      double-click gets, with an external UI handler that answers Windows
//!      Installer's own "Error 1500. Another installation is in progress" box
//!      so it never appears (`setup_result.swallowError`);
//!   3. it maps the result (`setup_result.outcomeFor`): an install is silent -
//!      the package's own LaunchApp action opens Ghoztty - a cancel is silent,
//!      and everything else is said in Ghoztty's dark dialog
//!      (`ConfirmDialog.showStandalone`), which stays until it is read.
//!
//! SIDE-BY-SIDE MODE (T4157). A setup built with `-Dsetup-zip=<release zip>`
//! carries the release ZIP instead of an MSI and lays out the side-by-side
//! install (`setup_sbs.zig`): the stable launchers and `uninstall.exe` at the
//! root, the release in `app-<v>\`, the Start-menu shortcut, the PATH entry and
//! the Apps and Features entry, then it opens Ghoztty. `uninstall.exe` is this
//! same program built with no package at all; run with `--uninstall` it takes
//! the install back out. Exit codes keep Windows Installer's meanings (0, 1602
//! cancelled, 1603 failed).
//!
//! The exit code is Windows Installer's, so a script can tell the outcomes
//! apart. msi.dll is resolved at run time, like the custom-action DLLs: it keeps
//! the build identical under the gnu and msvc ABIs.
//!
//! DEBUG-ONLY seams (compiled out of every release, same shape as the
//! updater's `GHOZTTY_UPDATE_MSI_CODE`):
//!   GHOZTTY_SETUP_MSI_CODE        - skip Windows Installer, use this code. A
//!                                   held `_MSIExecute` mutex does NOT collide
//!                                   (measured in T1206), so a real 1618 cannot
//!                                   be produced on demand.
//!   GHOZTTY_SETUP_MSI_PATH        - install this package instead of the one
//!                                   embedded (acceptance hands it a fake one).
//!   GHOZTTY_SETUP_REPORT_TIMEOUT_MS - dismiss the dialog after this long.
//!   GHOZTTY_SETUP_ZIP_PATH        - side-by-side mode with this release ZIP
//!                                   (its name carries the version).
//!   GHOZTTY_SETUP_SANDBOX=<tag>   - registry writes go under
//!                                   HKCU\Software\Ghoztty-test\setup-<tag>
//!                                   and the shortcut under
//!                                   %LOCALAPPDATA%\Start Menu\Programs.
//!   GHOZTTY_SETUP_LAUNCH=0        - do not open Ghoztty after installing.
//!   GHOZTTY_SETUP_CONFIRM=yes|no  - answer the uninstall's "close Ghoztty?".
//!   GHOZTTY_SETUP_ROOT=<dir>      - install into this root instead of
//!                                   %LOCALAPPDATA%\Programs\<product>
//!                                   (acceptance points it at a throwaway
//!                                   MSI install, T4167).
//!   GHOZTTY_SETUP_RESTART=restart|later - answer the restart offer made to
//!                                   an MSI install's open windows (T4167).
//!
//! OVER AN MSI INSTALL (T4167). A root that an installed Ghoztty MSI product
//! claims (`msi_migrate.productAt`) is converted in place by the same
//! migration an update takes (`msi_migrate.migrate`, T4164): the new version
//! beside the MSI files, the MSI's files moved aside (a running app and agent
//! keep running from them, so no session ends), `msiexec /x`, then the
//! side-by-side launchers and registrations. Windows of the old app are found
//! BEFORE the move renames its image, and are offered the installer's usual
//! restart (`install_restart.offer`) instead of a second copy being opened
//! beside them. A root no installed product claims (a portable unpack) is
//! still refused: there is nothing to retire and nothing that says it is ours.

const std = @import("std");
const builtin = @import("builtin");
const w32 = @import("win32.zig");
const ConfirmDialog = @import("ConfirmDialog.zig");
const setup_result = @import("setup_result.zig");
const update_apply = @import("update_apply.zig");
const setup_sbs = @import("setup_sbs.zig");
const msi_migrate = @import("msi_migrate.zig");
const install_restart = @import("install_restart.zig");
const payload = @import("setup_payload");

// The root (`src/setup_main.zig`) declares `ghoztty_dialog_app_less`: the
// dialogs this exe shows have no `App` behind them (`dialog_app.zig`).

const log = std.log.scoped(.setup);

const W = std.os.windows;
const UINT = c_uint;
const DWORD = W.DWORD;
const MSIHANDLE = c_ulong;

const INSTALLUILEVEL_FULL: c_int = 5;
const INSTALLMESSAGE_ERROR: UINT = 0x01000000;
const INSTALLMESSAGE_TYPEMASK: UINT = 0xFF000000;
const INSTALLLOGMODE_ERROR: DWORD = 1 << 1;
/// FATALEXIT ERROR WARNING USER INFO RESOLVESOURCE OUTOFDISKSPACE ACTIONSTART
/// ACTIONDATA COMMONDATA PROPERTYDUMP VERBOSE - what `msiexec /l*v` writes.
const log_mode_verbose: DWORD = 0x1FDF;
const IDOK: c_int = 1;

const ExternalUiRecordHandler = *const fn (?*anyopaque, UINT, MSIHANDLE) callconv(.winapi) c_int;

const Msi = struct {
    setInternalUI: *const fn (c_int, ?*W.HWND) callconv(.winapi) c_int,
    setExternalUIRecord: *const fn (?ExternalUiRecordHandler, DWORD, ?*anyopaque, ?*?ExternalUiRecordHandler) callconv(.winapi) UINT,
    enableLog: *const fn (DWORD, ?[*:0]const u16, DWORD) callconv(.winapi) UINT,
    installProduct: *const fn ([*:0]const u16, ?[*:0]const u16) callconv(.winapi) UINT,
    recordGetInteger: *const fn (MSIHANDLE, UINT) callconv(.winapi) c_int,

    fn load() ?Msi {
        const mod = LoadLibraryW(std.unicode.utf8ToUtf16LeStringLiteral("msi.dll")) orelse return null;
        return .{
            .setInternalUI = @ptrCast(GetProcAddress(mod, "MsiSetInternalUI") orelse return null),
            .setExternalUIRecord = @ptrCast(GetProcAddress(mod, "MsiSetExternalUIRecord") orelse return null),
            .enableLog = @ptrCast(GetProcAddress(mod, "MsiEnableLogW") orelse return null),
            .installProduct = @ptrCast(GetProcAddress(mod, "MsiInstallProductW") orelse return null),
            .recordGetInteger = @ptrCast(GetProcAddress(mod, "MsiRecordGetInteger") orelse return null),
        };
    }
};

extern "kernel32" fn LoadLibraryW(lpLibFileName: [*:0]const u16) callconv(.winapi) ?W.HMODULE;
extern "kernel32" fn GetProcAddress(hModule: W.HMODULE, lpProcName: [*:0]const u8) callconv(.winapi) ?*const anyopaque;
extern "kernel32" fn ExitProcess(uExitCode: UINT) callconv(.winapi) noreturn;

/// The loaded msi.dll, for the UI handler (which gets no context it can use
/// for this - the context pointer carries the swallow count).
var msi_api: ?Msi = null;

/// How many collision boxes the handler answered. Logged, and asserted on by
/// the acceptance script.
var swallowed: u32 = 0;

fn uiHandler(ctx: ?*anyopaque, message_type: UINT, record: MSIHANDLE) callconv(.winapi) c_int {
    _ = ctx;
    if (message_type & INSTALLMESSAGE_TYPEMASK != INSTALLMESSAGE_ERROR) return 0;
    const api = msi_api orelse return 0;
    if (record == 0) return 0;
    const n = api.recordGetInteger(record, 1);
    if (n <= 0) return 0;
    if (!setup_result.swallowError(@intCast(n))) return 0;
    swallowed += 1;
    // IDOK: "handled". The box is OK-only, so this is the answer a person
    // would have given it; Windows Installer then fails the transaction with
    // 1618, which is what we report.
    return IDOK;
}

pub fn main() void {
    var arena_state = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const code = run(arena);
    log.info("exit {d}", .{code});
    ExitProcess(code);
}

fn run(arena: std.mem.Allocator) u32 {
    if (wantsUninstall(arena)) return runUninstall(arena);
    if (sbsZip(arena)) |zip| return runSbsInstall(arena, zip);

    const dir = setupDir(arena) catch |err| {
        log.err("no setup directory: {s}", .{@errorName(err)});
        reportNotStarted("Windows would not let the installer create its working folder in your profile.");
        return update_apply.install_failure;
    };
    const pid = W.GetCurrentProcessId();
    const log_path = std.fmt.allocPrint(arena, "{s}\\install-{d}.log", .{ dir, pid }) catch return update_apply.install_failure;

    const code: u32 = if (forcedCode(arena)) |c| blk: {
        log.warn("GHOZTTY_SETUP_MSI_CODE={d}; Windows Installer not run", .{c});
        break :blk c;
    } else blk: {
        const pkg = packagePath(arena, dir, pid) catch |err| {
            log.err("no package to install: {s}", .{@errorName(err)});
            // An `if`, not a switch: in a build with no package the error set
            // is comptime-known to be NoPayload alone, and an else prong is
            // then a compile error.
            reportNotStarted(if (err == error.NoPayload)
                "This installer does not carry a Ghoztty package."
            else
                "The installer could not unpack its Ghoztty package into your profile.");
            return update_apply.install_failure;
        };
        break :blk install(arena, pkg, log_path);
    };

    log.info("windows installer answered {d} (collision boxes answered: {d})", .{ code, swallowed });
    switch (setup_result.outcomeFor(code)) {
        .installed => {
            log.info("installed", .{});
            pruneOtherPackages(dir, pid);
        },
        .cancelled => log.info("cancelled; nothing to say", .{}),
        .report => {
            var buf: [update_apply.max_failure_message]u8 = undefined;
            report(setup_result.describe(&buf, code, log_path));
        },
    }
    return code;
}

/// `%LOCALAPPDATA%\ghoztty\setup` (`setup-debug` for a Debug build, so a dev
/// run never shares a folder with the user's real installs).
fn setupDir(arena: std.mem.Allocator) ![]const u8 {
    const base = try std.process.getEnvVarOwned(arena, "LOCALAPPDATA");
    const leaf = if (builtin.mode == .Debug) "setup-debug" else "setup";
    const dir = try std.fmt.allocPrint(arena, "{s}\\ghoztty\\{s}", .{ base, leaf });
    try std.fs.cwd().makePath(dir);
    return dir;
}

/// Where the package to install is: the seam's path in a Debug build, else the
/// embedded package written out under a name no concurrent setup run shares
/// (two double-clicks must not write the same file one of them is reading).
fn packagePath(arena: std.mem.Allocator, dir: []const u8, pid: DWORD) ![]const u8 {
    if (comptime builtin.mode == .Debug) {
        if (std.process.getEnvVarOwned(arena, "GHOZTTY_SETUP_MSI_PATH")) |p| {
            log.warn("GHOZTTY_SETUP_MSI_PATH={s}; the embedded package is not used", .{p});
            return p;
        } else |_| {}
    }
    if (payload.msi.len == 0) return error.NoPayload;
    const path = try std.fmt.allocPrint(arena, "{s}\\Ghoztty-{d}.msi", .{ dir, pid });
    try std.fs.cwd().writeFile(.{ .sub_path = path, .data = payload.msi });
    return path;
}

/// After a good install only this run's package is the product's source;
/// earlier runs' copies (failed or superseded) are dead weight.
fn pruneOtherPackages(dir: []const u8, pid: DWORD) void {
    var d = std.fs.cwd().openDir(dir, .{ .iterate = true }) catch return;
    defer d.close();
    var keep_buf: [32]u8 = undefined;
    const keep = std.fmt.bufPrint(&keep_buf, "Ghoztty-{d}.msi", .{pid}) catch return;
    var it = d.iterate();
    while (it.next() catch null) |e| {
        if (e.kind != .file) continue;
        if (!std.mem.startsWith(u8, e.name, "Ghoztty-") or !std.mem.endsWith(u8, e.name, ".msi")) continue;
        if (std.mem.eql(u8, e.name, keep)) continue;
        d.deleteFile(e.name) catch {};
    }
}

fn install(arena: std.mem.Allocator, pkg: []const u8, log_path: []const u8) u32 {
    msi_api = Msi.load() orelse {
        log.err("msi.dll could not be loaded", .{});
        return update_apply.install_service_failure;
    };
    const api = msi_api.?;
    const pkg_w = std.unicode.utf8ToUtf16LeAllocZ(arena, pkg) catch return update_apply.install_failure;
    const log_w = std.unicode.utf8ToUtf16LeAllocZ(arena, log_path) catch return update_apply.install_failure;

    // The UI a double-click gets, so nothing about the install itself changes -
    // only who answers the collision box.
    _ = api.setInternalUI(INSTALLUILEVEL_FULL, null);
    _ = api.setExternalUIRecord(uiHandler, INSTALLLOGMODE_ERROR, null, null);
    const log_rc = api.enableLog(log_mode_verbose, log_w.ptr, 0);
    if (log_rc != 0) log.warn("MsiEnableLogW returned {d}; the install runs unlogged", .{log_rc});

    log.info("installing {s} (log {s})", .{ pkg, log_path });
    return api.installProduct(pkg_w.ptr, null);
}

// =============================================================================
// Side-by-side mode (T4157)
// =============================================================================

const SbsZip = struct {
    /// Embedded bytes, or null when the Debug seam names a file instead.
    bytes: ?[]const u8,
    path: ?[]const u8,
    version: []const u8,
};

fn wantsUninstall(arena: std.mem.Allocator) bool {
    const args = std.process.argsAlloc(arena) catch return false;
    for (args[1..]) |a| if (std.ascii.eqlIgnoreCase(a, setup_sbs.uninstall_flag)) return true;
    return false;
}

fn sbsZip(arena: std.mem.Allocator) ?SbsZip {
    if (comptime builtin.mode == .Debug) {
        if (std.process.getEnvVarOwned(arena, "GHOZTTY_SETUP_ZIP_PATH")) |p| {
            log.warn("GHOZTTY_SETUP_ZIP_PATH={s}; side-by-side mode with this release", .{p});
            return .{ .bytes = null, .path = p, .version = setup_sbs.versionFromZipName(p) orelse "" };
        } else |_| {}
    }
    if (payload.zip.len == 0) return null;
    return .{ .bytes = payload.zip, .path = null, .version = setup_sbs.versionFromZipName(payload.zip_name) orelse "" };
}

fn places(arena: std.mem.Allocator) !setup_sbs.Places {
    const id = setup_sbs.identityFor(builtin.mode == .Debug);
    const local = try std.process.getEnvVarOwned(arena, "LOCALAPPDATA");
    const sandbox = sandboxKey(arena);
    const start_menu = if (sandbox != null)
        try std.fs.path.join(arena, &.{ local, "Start Menu", "Programs" })
    else blk: {
        const appdata = try std.process.getEnvVarOwned(arena, "APPDATA");
        break :blk try std.fs.path.join(arena, &.{ appdata, "Microsoft", "Windows", "Start Menu", "Programs" });
    };
    // The uninstaller removes the root it was installed into, wherever that
    // was; Setup installs into the per-user Programs folder.
    const root = blk: {
        const self = setup_sbs.selfPath(arena) catch break :blk null;
        if (!std.ascii.eqlIgnoreCase(std.fs.path.basename(self), setup_sbs.uninstaller_name)) break :blk null;
        break :blk std.fs.path.dirname(self);
    } orelse rootSeam(arena) orelse try std.fs.path.join(arena, &.{ local, "Programs", id.product });
    return .{ .root = root, .start_menu = start_menu, .sandbox_key = sandbox, .id = id };
}

fn rootSeam(arena: std.mem.Allocator) ?[]const u8 {
    if (comptime builtin.mode != .Debug) return null;
    const raw = std.process.getEnvVarOwned(arena, "GHOZTTY_SETUP_ROOT") catch return null;
    const root = std.mem.trim(u8, raw, " \t\r\n");
    if (root.len == 0) return null;
    log.warn("GHOZTTY_SETUP_ROOT={s}", .{root});
    return root;
}

fn sandboxKey(arena: std.mem.Allocator) ?[]const u8 {
    if (comptime builtin.mode != .Debug) return null;
    const raw = std.process.getEnvVarOwned(arena, "GHOZTTY_SETUP_SANDBOX") catch return null;
    const tag = std.mem.trim(u8, raw, " \t\r\n");
    if (tag.len == 0 or tag.len > 40) return null;
    for (tag) |c| if (!std.ascii.isAlphanumeric(c) and c != '-' and c != '_') return null;
    return std.fmt.allocPrint(arena, "{s}\\setup-{s}", .{ setup_sbs.sandbox_parent, tag }) catch null;
}

fn runSbsInstall(arena: std.mem.Allocator, zip: SbsZip) u32 {
    if (zip.version.len == 0) {
        reportNotStarted("This installer's Ghoztty package does not say which version it is.");
        return update_apply.install_failure;
    }
    const p = places(arena) catch |err| {
        log.err("no install location: {s}", .{@errorName(err)});
        reportNotStarted("Windows would not tell the installer where your profile's programs folder is.");
        return update_apply.install_failure;
    };
    const images: setup_sbs.Images = .{
        .launcher_gui = payload.launcher_gui,
        .launcher_console = payload.launcher_console,
        .uninstaller = payload.uninstaller,
    };
    if (images.launcher_gui.len == 0 or images.uninstaller.len == 0) {
        reportNotStarted("This installer was built without the parts it installs beside Ghoztty.");
        return update_apply.install_failure;
    }

    // `update_sbs.apply` reads the release from a file.
    var written: ?[]const u8 = null;
    const zip_path = zip.path orelse blk: {
        const dir = setupDir(arena) catch {
            reportNotStarted("Windows would not let the installer create its working folder in your profile.");
            return update_apply.install_failure;
        };
        const path = std.fmt.allocPrint(arena, "{s}\\{s}", .{ dir, std.fs.path.basename(payload.zip_name) }) catch return update_apply.install_failure;
        std.fs.cwd().writeFile(.{ .sub_path = path, .data = zip.bytes.? }) catch {
            reportNotStarted("The installer could not unpack its Ghoztty package into your profile.");
            return update_apply.install_failure;
        };
        written = path;
        break :blk path;
    };
    defer if (written) |w| std.fs.cwd().deleteFile(w) catch {};

    setup_sbs.install(arena, p, images, zip_path, zip.version) catch |err| {
        log.err("side-by-side install failed: {s}", .{@errorName(err)});
        if (err == error.OtherInstall) {
            if (migrateMsiRoot(arena, p, zip_path, zip.version)) |code| return code;
        }
        var buf: [update_apply.max_failure_message]u8 = undefined;
        const text = if (err == error.OtherInstall)
            std.fmt.bufPrint(&buf, "{s} already holds a copy of Ghoztty that no installer registered, such as an unpacked portable copy. Move or delete that folder, then run the installer again.", .{p.root}) catch "The install folder already holds an unregistered copy of Ghoztty."
        else
            std.fmt.bufPrint(&buf, "Ghoztty could not be installed in {s} ({s}). Nothing that was already working was changed; run the installer again to retry.", .{ p.root, @errorName(err) }) catch "Ghoztty could not be installed.";
        report(text);
        return update_apply.install_failure;
    };

    openInstalled(arena, p.root);
    return 0;
}

/// A root an installed Ghoztty MSI product claims: convert it in place
/// (T4167; module header, OVER AN MSI INSTALL). Null when no installed product
/// claims the root, which leaves the caller's refusal standing. Otherwise the
/// exit code: 0 migrated, 1603 failed (and said why).
fn migrateMsiRoot(arena: std.mem.Allocator, p: setup_sbs.Places, zip_path: []const u8, version: []const u8) ?u32 {
    const product = msi_migrate.productAt(arena, p.root) orelse {
        log.info("no installed product claims {s}; not migrating", .{p.root});
        return null;
    };
    // Before the move: it renames the running app's image, and the windows are
    // found by that image's path.
    const windows = install_restart.windowsOf(arena, p.root) catch &.{};
    log.warn("{s} is MSI product {s}; converting it to side-by-side {s} ({d} open window(s))", .{ p.root, product, version, windows.len });

    const out = msi_migrate.migrate(arena, .{ .start_menu = p.start_menu }, .{
        .root = p.root,
        .zip = zip_path,
        .version = version,
        .product_code = product,
    }) catch |err| {
        log.err("msi migration failed: {s}", .{@errorName(err)});
        var buf: [update_apply.max_failure_message]u8 = undefined;
        report(migrateFailure(&buf, err, p.root));
        return update_apply.install_failure;
    };
    log.warn("migrated {s} to side-by-side {s} (msiexec {d}, {d} old file(s) left for the next start)", .{ p.root, version, out.msiexec_code, out.aside_left });

    if (windows.len > 0) {
        // The old app is still running out of its moved-aside image. Opening
        // the launcher now would only hand a new window to that old process,
        // so offer the restart that moves it onto the new version instead.
        install_restart.offer(arena, p.root, windows, version, restartAnswer(arena));
    } else {
        openInstalled(arena, p.root);
    }
    return 0;
}

/// What a failed conversion tells the user. Every failure before msiexec
/// retired the product puts the MSI install back exactly as it was; only
/// `PlaceFailed` happens after, and the new version finishes it at its start.
pub fn migrateFailure(buf: []u8, err: anyerror, root: []const u8) []const u8 {
    const text = switch (err) {
        error.PlaceFailed => std.fmt.bufPrint(buf, "Ghoztty's earlier installer was removed and the new version is in {s}, but its shortcut or Apps and Features entry could not be written. Start Ghoztty from that folder once; it finishes the setup itself.", .{root}),
        error.MsiexecFailed => std.fmt.bufPrint(buf, "Windows Installer would not remove Ghoztty's earlier installer, so nothing was changed and your Ghoztty in {s} works as before. Close every Ghoztty window and run the installer again.", .{root}),
        else => std.fmt.bufPrint(buf, "Ghoztty in {s} could not be moved to the new install ({s}). Nothing was changed and your Ghoztty works as before; run the installer again to retry.", .{ root, @errorName(err) }),
    };
    return text catch "Ghoztty could not be moved to the new install.";
}

fn restartAnswer(arena: std.mem.Allocator) ?install_restart.Answer {
    if (comptime builtin.mode != .Debug) return null;
    const raw = std.process.getEnvVarOwned(arena, "GHOZTTY_SETUP_RESTART") catch return null;
    const a = install_restart.Answer.parse(std.mem.trim(u8, raw, " \t\r\n"));
    if (a) |v| log.warn("GHOZTTY_SETUP_RESTART: answered {s}", .{@tagName(v)});
    return a;
}

fn openInstalled(arena: std.mem.Allocator, root: []const u8) void {
    if (!launchAfterInstall(arena)) return;
    const exe = std.fmt.allocPrint(arena, "{s}\\ghoztty.exe", .{root}) catch return;
    const exe_w = std.unicode.wtf8ToWtf16LeAllocZ(arena, exe) catch return;
    const rc = w32.ShellExecuteW(null, std.unicode.utf8ToUtf16LeStringLiteral("open"), exe_w.ptr, null, null, 1);
    if (rc <= 32) log.warn("opening {s} failed ({d})", .{ exe, rc });
}

fn launchAfterInstall(arena: std.mem.Allocator) bool {
    if (comptime builtin.mode != .Debug) return true;
    const raw = std.process.getEnvVarOwned(arena, "GHOZTTY_SETUP_LAUNCH") catch return true;
    return !std.mem.eql(u8, std.mem.trim(u8, raw, " \t\r\n"), "0");
}

fn runUninstall(arena: std.mem.Allocator) u32 {
    const p = places(arena) catch |err| {
        log.err("no install location: {s}", .{@errorName(err)});
        return update_apply.install_failure;
    };
    log.info("uninstalling {s}", .{p.root});

    const running = setup_sbs.runningUnder(arena, p.root) catch &.{};
    if (running.len > 0) {
        for (running) |r| log.info("running from the install: {d} {s}", .{ r.pid, r.image });
        if (!confirmClose(arena, running.len)) {
            log.info("cancelled; nothing changed", .{});
            return update_apply.install_user_exit;
        }
        setup_sbs.endAll(running);
    }

    setup_sbs.uninstall(arena, p) catch |err| {
        var buf: [update_apply.max_failure_message]u8 = undefined;
        report(std.fmt.bufPrint(&buf, "Ghoztty could not be removed from {s} ({s}). It is still listed in Apps and Features, so you can try again once nothing is using it.", .{ p.root, @errorName(err) }) catch "Ghoztty could not be removed.");
        return update_apply.install_failure;
    };
    return 0;
}

fn confirmClose(arena: std.mem.Allocator, n: usize) bool {
    if (comptime builtin.mode == .Debug) {
        if (std.process.getEnvVarOwned(arena, "GHOZTTY_SETUP_CONFIRM")) |raw| {
            const yes = std.ascii.eqlIgnoreCase(std.mem.trim(u8, raw, " \t\r\n"), "yes");
            log.warn("GHOZTTY_SETUP_CONFIRM: answered {s}", .{if (yes) "yes" else "no"});
            return yes;
        } else |_| {}
    }
    var buf: [512]u8 = undefined;
    const text = std.fmt.bufPrint(&buf, "Ghoztty is running ({d} program{s}). Uninstalling closes it and ends every session it is keeping, including ones running in the background.", .{ n, if (n == 1) "" else "s" }) catch return false;
    var wbuf: [1024]u16 = undefined;
    const len = std.unicode.utf8ToUtf16Le(wbuf[0 .. wbuf.len - 1], text) catch return false;
    wbuf[len] = 0;
    var seam_buf: [64]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&seam_buf);
    return ConfirmDialog.showStandalone(null, ConfirmDialog.standaloneScale(), .{
        .title = std.unicode.utf8ToUtf16LeStringLiteral("Uninstall Ghoztty"),
        .text = wbuf[0..len :0],
        .style = .ok_cancel,
        .icon = .warning,
        .ok_label = std.unicode.utf8ToUtf16LeStringLiteral("Close and uninstall"),
        .timeout_ms = forcedTimeout(fba.allocator()),
    }) == .ok;
}

fn reportNotStarted(what: []const u8) void {
    var buf: [update_apply.max_failure_message]u8 = undefined;
    report(setup_result.describeNotStarted(&buf, what));
}

/// Our dialog, owner-less, on the primary monitor, until it is read.
fn report(text: []const u8) void {
    log.err("{s}", .{text});
    var wbuf: [update_apply.max_failure_message * 2]u16 = undefined;
    const n = std.unicode.utf8ToUtf16Le(wbuf[0 .. wbuf.len - 1], text) catch return;
    wbuf[n] = 0;
    var seam_buf: [64]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&seam_buf);
    _ = ConfirmDialog.showStandalone(null, ConfirmDialog.standaloneScale(), .{
        .title = std.unicode.utf8ToUtf16LeStringLiteral(setup_result.failure_title),
        .text = wbuf[0..n :0],
        .style = .ok_only,
        .icon = .warning,
        .timeout_ms = forcedTimeout(fba.allocator()),
    });
}

fn forcedCode(arena: std.mem.Allocator) ?u32 {
    if (comptime builtin.mode != .Debug) return null;
    const raw = std.process.getEnvVarOwned(arena, "GHOZTTY_SETUP_MSI_CODE") catch return null;
    return std.fmt.parseInt(u32, std.mem.trim(u8, raw, " \t\r\n"), 10) catch null;
}

fn forcedTimeout(arena: std.mem.Allocator) ?u32 {
    if (comptime builtin.mode != .Debug) return null;
    const raw = std.process.getEnvVarOwned(arena, "GHOZTTY_SETUP_REPORT_TIMEOUT_MS") catch return null;
    return std.fmt.parseInt(u32, std.mem.trim(u8, raw, " \t\r\n"), 10) catch null;
}
