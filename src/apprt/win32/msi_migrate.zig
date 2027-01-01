//! Convert an MSI-installed Ghoztty to the side-by-side layout in place
//! (T4088 step 3c-2, T4164), and retire its Windows Installer product so Apps
//! and Features is left with exactly one row: the side-by-side one.
//!
//! The MSI's layout is flat - `<root>\ghoztty.exe`, `ghoztty.com` (derived at
//! install time), `ghoztty-agent.exe`, `share\`, `gl\` - and its product owns
//! a Start-menu shortcut, a user PATH entry, a hand-written HKCU Apps and
//! Features row (C_ArpEntry) and a Windows Installer registration that lives
//! where only msiexec can reach it. `migrate(root, zip, version, code)`:
//!
//!  1. `update_sbs.apply` writes `app-<v>` and `current.json` beside the MSI
//!     files. Nothing the MSI owns is touched, and the release must carry the
//!     side-by-side root's own images (T4163) or the migration stops here.
//!  2. Every top-level root FILE that the side-by-side layout does not own is
//!     moved aside as `<name>.msi-old-<pid>`. A running image can be renamed
//!     though not deleted, so the running app, the agent and any PTY holder
//!     mapping a root image keep running, and Windows Installer finds nothing
//!     at the paths it is about to remove. This must come BEFORE msiexec: on
//!     REMOVE the package runs `[INSTALLDIR]ghoztty.exe --install-prepare`
//!     (PrepareInstallDir, condition Installed) - with a launcher there that
//!     would rename `app-<v>\ghoztty-agent.exe` aside - RemoveConsoleTwin
//!     deletes `[INSTALLDIR]ghoztty.com`, and RemoveFiles would delete the
//!     launchers.
//!  3. `msiexec /x {code} /qn REBOOT=ReallySuppress
//!     MSIRESTARTMANAGERCONTROL=Disable`, waited with a cap. 0, 3010 and 1605
//!     (the product is not installed) all mean the product is retired. It
//!     takes the MSI's shortcut, PATH entry, Apps and Features row, `share\`,
//!     `gl\` and the Windows Installer registration with it. Any other answer
//!     moves the aside files back and removes `current.json` and `app-<v>`, so
//!     the root is an intact MSI install again and the next update retries.
//!  4. The root launcher images and `uninstall.exe` are copied out of
//!     `app-<v>` (`update_sbs.root_images`), then the side-by-side shortcut,
//!     PATH entry and Apps and Features row are written (`setup_sbs`), under
//!     the identity the MSI product had (`identityFromProduct`).
//!     A `msi-migrate.pending` marker spans this step: if it stops part way
//!     the product is already gone, so the next start of the new version
//!     finishes the placement instead of rolling back (`tidyRoot`).
//!  5. The aside files are deleted best-effort; one still mapped by a running
//!     process stays until a later start sweeps it (`tidyRoot`, run at every
//!     start of a side-by-side copy).
//!
//! The shipping caller is the app's update path (T4165): a copy whose exe is
//! the root of an installed MSI product (`productAt`) takes `.migrate`, picks
//! the release's portable ZIP, runs `migrate` on its worker and relaunches
//! through the new root launcher. The DEBUG-ONLY entry
//! `GHOZTTY_MSI_MIGRATE=<root>|<zip>|<version>|<productcode>` stays for
//! `test\win32\msi-migrate.ps1`. A Debug build refuses the shipping product
//! outright (`refuseProduct`): a dev build never uninstalls the
//! user's terminal.

const std = @import("std");
const thread_stack = @import("../../os/thread_stack.zig");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;

const w32 = @import("win32.zig");
const layout = @import("sbs_layout.zig");
const move_image = @import("move_image.zig");
const update_sbs = @import("update_sbs.zig");
const setup_sbs = @import("setup_sbs.zig");
const job_spawn = @import("job_spawn.zig");
const internal_os = @import("../../os/main.zig");

const log = std.log.scoped(.win32_msi_migrate);

// =============================================================================
// The pure half
// =============================================================================

/// The DEBUG-ONLY entry: `GHOZTTY_MSI_MIGRATE=<root>|<zip>|<version>|<code>`.
pub const env_var = "GHOZTTY_MSI_MIGRATE";

/// DEBUG-ONLY seam: the msiexec exit code to act on WITHOUT running msiexec,
/// the negative control's "msiexec failed".
pub const code_seam_var = "GHOZTTY_MSI_MIGRATE_FORCE_CODE";

/// The suffix step 2 gives a moved-aside MSI file, before the pid.
pub const aside_marker = layout.msi_aside_marker;

/// The shipping product's UpgradeCode (build-msi.sh). A Debug build refuses
/// any product registered under it.
pub const shipping_upgrade_code = "{5EB02044-7F06-498B-B7A9-7EFD65486CFB}";

/// DEBUG-ONLY seam (T4174): one MORE UpgradeCode whose products a Debug build
/// refuses exactly as it refuses the shipping one. It only ever widens the
/// refusal - the shipping code is checked first, whatever it says - so the
/// acceptance can prove the refusal against a throwaway product it installed
/// itself, on a box where the user's install is no longer an MSI product.
pub const refuse_seam_var = "GHOZTTY_MSI_MIGRATE_ALSO_REFUSE_UPGRADE";

/// How long msiexec may take to remove the product.
pub const max_msiexec_ms: u32 = 5 * 60 * 1000;

pub const Spec = struct {
    root: []const u8,
    zip: []const u8,
    version: []const u8,
    product_code: []const u8,
};

/// Parse `<root>|<zip>|<version>|<code>`. Null when a part is missing, the
/// version is not a layout version, or the code is not a braced GUID.
pub fn parseSpec(raw: []const u8) ?Spec {
    var it = std.mem.splitScalar(u8, raw, '|');
    const root = std.mem.trim(u8, it.next() orelse return null, " \t\r\n");
    const zip = std.mem.trim(u8, it.next() orelse return null, " \t\r\n");
    const version = std.mem.trim(u8, it.next() orelse return null, " \t\r\n");
    const code = std.mem.trim(u8, it.next() orelse return null, " \t\r\n");
    if (it.next() != null) return null;
    if (root.len == 0 or zip.len == 0) return null;
    if (layout.parseVersion(version) == null) return null;
    if (!isProductCode(code)) return null;
    return .{ .root = root, .zip = zip, .version = version, .product_code = code };
}

/// `{XXXXXXXX-XXXX-XXXX-XXXX-XXXXXXXXXXXX}`, hex digits only. The code goes
/// onto msiexec's command line, so nothing else is accepted.
pub fn isProductCode(s: []const u8) bool {
    if (s.len != 38 or s[0] != '{' or s[37] != '}') return false;
    for (s[1..37], 1..) |c, i| {
        if (i == 9 or i == 14 or i == 19 or i == 24) {
            if (c != '-') return false;
        } else if (!std.ascii.isHex(c)) return false;
    }
    return true;
}

/// Whether a top-level FILE of the root belongs to the side-by-side layout
/// (and so stays where it is in step 2): `current.json` and the temp file a
/// flip writes beside it, `uninstall.exe`, and anything already moved aside.
/// Folders are never moved: `app-*` and `holder\` are the layout's, and the
/// MSI's `share\` and `gl\` are msiexec's to remove.
pub fn isLayoutOwnedFile(name: []const u8) bool {
    if (std.ascii.eqlIgnoreCase(name, layout.current_file)) return true;
    if (std.ascii.eqlIgnoreCase(name, pending_file)) return true;
    if (std.ascii.startsWithIgnoreCase(name, layout.current_file ++ ".tmp-")) return true;
    if (std.ascii.eqlIgnoreCase(name, setup_sbs.uninstaller_name)) return true;
    if (isAside(name)) return true;
    return false;
}

/// A name step 2 produced: `<something>.msi-old-<digits>`.
pub fn isAside(name: []const u8) bool {
    const at = std.ascii.indexOfIgnoreCase(name, aside_marker) orelse return false;
    if (at == 0) return false;
    const tail = name[at + aside_marker.len ..];
    if (tail.len == 0) return false;
    for (tail) |c| if (!std.ascii.isDigit(c)) return false;
    return true;
}

/// A leftover a start of the side-by-side copy may delete (T4165): a file
/// step 2 moved aside, or a root image Setup moved aside while it was running
/// (`setup_sbs.placeImage`: `<name>.old-<digits>`).
pub fn isLeftover(name: []const u8) bool {
    if (isAside(name)) return true;
    const marker = ".old-";
    const at = std.mem.lastIndexOf(u8, name, marker) orelse return false;
    if (at == 0) return false;
    const tail = name[at + marker.len ..];
    if (tail.len == 0) return false;
    for (tail) |c| if (!std.ascii.isDigit(c)) return false;
    return true;
}

/// Written after msiexec has retired the product and removed once the root
/// is fully placed (step 4). Present at a start means that step did not
/// finish, so the start finishes it (`finishAtStart`). Holds the product's
/// display name on its first line and the version on its second: the name is
/// gone from Windows Installer by then, and the identity is built from it.
pub const pending_file = layout.msi_pending_file;

pub const Pending = struct { product_name: []const u8, version: []const u8 };

pub fn pendingBytes(buf: []u8, product_name: []const u8, version: []const u8) ![]const u8 {
    return std.fmt.bufPrint(buf, "{s}\n{s}\n", .{ product_name, version });
}

pub fn parsePending(bytes: []const u8) ?Pending {
    var it = std.mem.splitScalar(u8, bytes, '\n');
    const name = std.mem.trim(u8, it.next() orelse return null, " \t\r");
    const version = std.mem.trim(u8, it.next() orelse return null, " \t\r");
    if (layout.parseVersion(version) == null) return null;
    return .{ .product_name = name, .version = version };
}

/// Whether two directory paths name the same folder, ignoring case, slash
/// direction and a trailing separator. The MSI writes `InstallLocation` as
/// `[INSTALLDIR]`, which ends in a backslash; the exe's folder does not.
pub fn sameDir(a: []const u8, b: []const u8) bool {
    const x = std.mem.trimRight(u8, a, "\\/");
    const y = std.mem.trimRight(u8, b, "\\/");
    if (x.len == 0 or x.len != y.len) return false;
    for (x, y) |c, d| {
        const cs = if (c == '/') '\\' else std.ascii.toLower(c);
        const ds = if (d == '/') '\\' else std.ascii.toLower(d);
        if (cs != ds) return false;
    }
    return true;
}

/// `<name>.msi-old-<pid>`.
pub fn asideName(buf: []u8, name: []const u8, pid: u32) ![]const u8 {
    return std.fmt.bufPrint(buf, "{s}{s}{d}", .{ name, aside_marker, pid });
}

/// msiexec's answer, read as "is the product gone": success, success with a
/// reboot wanted, and "this product is not installed".
pub fn msiexecRetired(code: u32) bool {
    return code == 0 or code == 3010 or code == 1605;
}

/// The command line that retires the product.
pub fn msiexecRemoveCommandLine(buf: []u8, product_code: []const u8) ![]const u8 {
    std.debug.assert(isProductCode(product_code));
    return std.fmt.bufPrint(
        buf,
        "msiexec.exe /x {s} /qn REBOOT=ReallySuppress MSIRESTARTMANAGERCONTROL=Disable",
        .{product_code},
    );
}

/// The side-by-side identity of a migrated MSI product: the root's leaf names
/// the product (its Apps and Features key) and the product's own name is what
/// Apps and Features and the Start menu show, so a migrated install looks
/// exactly as the MSI one did. The run value and scheme are the lineage's.
pub fn identityFromProduct(root: []const u8, product_name: ?[]const u8, shortcut_buf: []u8, debug: bool) !setup_sbs.Identity {
    var id = setup_sbs.identityFor(debug);
    const leaf = std.fs.path.basenameWindows(std.mem.trimRight(u8, root, "\\/"));
    if (leaf.len == 0) return error.BadRoot;
    const name = blk: {
        const n = std.mem.trim(u8, product_name orelse "", " \t\r\n");
        break :blk if (n.len == 0) leaf else n;
    };
    for (name) |c| if (c < 0x20 or std.mem.indexOfScalar(u8, "\\/:*?\"<>|", c) != null) return error.BadProductName;
    id.product = leaf;
    id.display_name = name;
    id.shortcut = try std.fmt.bufPrint(shortcut_buf, "{s}.lnk", .{name});
    return id;
}

// =============================================================================
// The OS half
// =============================================================================

pub const MigrateError = error{
    BadVersion,
    BadProductCode,
    /// The release predates T4163 and carries no root launcher images.
    NoRootImages,
    /// A Debug build was pointed at the shipping product.
    ShippingProduct,
    /// A root file could not be moved aside; everything was put back.
    MoveAsideFailed,
    /// msiexec did not retire the product; everything was put back.
    MsiexecFailed,
    /// The product is gone but the root images or registrations could not be
    /// placed. The root holds `app-<v>` and `current.json`, and is left as it
    /// is for a retry (T4165 finishes it at the next start).
    PlaceFailed,
} || anyerror;

pub const Outcome = struct {
    /// msiexec's exit code (or the seam's).
    msiexec_code: u32,
    /// Moved-aside files that could not be deleted yet (in use).
    aside_left: usize,
};

/// Everything a migration needs from the OS besides the root itself.
pub const Context = struct {
    /// The per-user Start menu `Programs` folder.
    start_menu: []const u8,
    debug: bool = builtin.mode == .Debug,
};

pub fn migrate(arena: Allocator, ctx: Context, spec: Spec) MigrateError!Outcome {
    if (layout.parseVersion(spec.version) == null) return error.BadVersion;
    if (!isProductCode(spec.product_code)) return error.BadProductCode;
    if (ctx.debug and refuseProduct(arena, spec.product_code)) {
        log.err("msi migrate: {s} is registered under the shipping UpgradeCode; a Debug build never removes it", .{spec.product_code});
        return error.ShippingProduct;
    }

    // Read the product's name before msiexec takes the registration with it.
    const product_name = msiProductName(arena, spec.product_code);
    var shortcut_buf: [256]u8 = undefined;
    const id = try identityFromProduct(spec.root, product_name, &shortcut_buf, ctx.debug);
    const places: setup_sbs.Places = .{ .root = spec.root, .start_menu = ctx.start_menu, .id = id };
    log.info("msi migrate: {s} ({s}) at {s} -> side-by-side {s}", .{ spec.product_code, id.display_name, spec.root, spec.version });

    var root_dir = try std.fs.cwd().openDir(spec.root, .{ .iterate = true });
    defer root_dir.close();

    var name_buf: [layout.max_version_len + 32]u8 = undefined;
    const app_name = try arena.dupe(u8, try update_sbs.appDirName(&name_buf, spec.version));

    // 1. The new version beside the MSI files.
    const outcome = try update_sbs.apply(arena, spec.root, spec.zip, spec.version);
    log.info("msi migrate: release {s}: {s}", .{ spec.version, @tagName(outcome) });
    for (update_sbs.root_images) |img| {
        if (!fileNonEmpty(root_dir, app_name, img.payload_name)) {
            log.err("msi migrate: the release has no {s} (it predates T4163); the MSI install is left as it was", .{img.payload_name});
            undoApply(root_dir, app_name);
            return error.NoRootImages;
        }
    }

    // 2. Move the MSI's files out of its paths.
    const pid: u32 = std.os.windows.GetCurrentProcessId();
    const moved = moveAside(arena, root_dir, pid) catch |err| {
        log.err("msi migrate: moving the MSI files aside failed: {}; the MSI install is left as it was", .{err});
        undoApply(root_dir, app_name);
        return error.MoveAsideFailed;
    };

    // 3. Retire the product.
    const code = runMsiexec(arena, spec.product_code);
    if (!msiexecRetired(code)) {
        log.err("msi migrate: msiexec /x exited {d}; putting the MSI install back", .{code});
        moveBack(root_dir, moved);
        undoApply(root_dir, app_name);
        return error.MsiexecFailed;
    }
    log.warn("msi migrate: msiexec /x {s} exited {d}; the product is retired", .{ spec.product_code, code });

    // 4. The side-by-side root and its registrations. The pending marker is
    // what lets a start of the new version finish this if it stops part way
    // (T4165): from here on there is no MSI install to go back to.
    var pending_buf: [512]u8 = undefined;
    if (pendingBytes(&pending_buf, id.display_name, spec.version)) |bytes| {
        root_dir.writeFile(.{ .sub_path = pending_file, .data = bytes }) catch |err|
            log.warn("msi migrate: the pending marker could not be written: {}", .{err});
    } else |_| {}
    placeAll(arena, root_dir, app_name, places, spec.version, .overwrite) catch return error.PlaceFailed;
    root_dir.deleteFile(pending_file) catch {};

    // 5. Best-effort cleanup.
    var left: usize = 0;
    for (moved) |m| {
        root_dir.deleteFile(m.aside) catch {
            left += 1;
            log.info("msi migrate: {s} is still in use; a later start removes it", .{m.aside});
        };
    }
    log.warn("msi migrate: {s} is now a side-by-side install of {s}", .{ spec.root, spec.version });
    return .{ .msiexec_code = code, .aside_left = left };
}

const Moved = struct { name: []const u8, aside: []const u8 };

fn moveAside(arena: Allocator, root_dir: std.fs.Dir, pid: u32) ![]const Moved {
    var names: std.ArrayList([]const u8) = .empty;
    var it = root_dir.iterate();
    while (try it.next()) |e| {
        if (e.kind != .file) continue;
        if (isLayoutOwnedFile(e.name)) continue;
        try names.append(arena, try arena.dupe(u8, e.name));
    }
    var moved: std.ArrayList(Moved) = .empty;
    for (names.items) |name| {
        var buf: [std.fs.max_path_bytes]u8 = undefined;
        const aside = try arena.dupe(u8, try asideName(&buf, name, pid));
        renameRetrying(root_dir, name, aside) catch |err| {
            log.err("msi migrate: {s} could not be moved aside: {}", .{ name, err });
            moveBack(root_dir, moved.items);
            return err;
        };
        try moved.append(arena, .{ .name = name, .aside = aside });
        log.info("msi migrate: {s} -> {s}", .{ name, aside });
    }
    return moved.items;
}

/// How long a refused rename is retried. A running image renames fine with
/// MoveFileExW (DELETE access only; see move_image.zig). What can still refuse
/// it is a handle opened without FILE_SHARE_DELETE - in practice a scanner
/// reading a freshly started image - and that passes in moments. (T4165's
/// ten steady seconds of AccessDenied were std's rename asking for write
/// access, not a scanner: T4166.)
const rename_retry_ms: u64 = 10_000;
const rename_retry_step_ms: u64 = 250;

/// Rename `from` to `to` inside `root_dir`. Through move_image (MoveFileExW),
/// never `Dir.rename`, which is refused on a running image (T4166).
fn moveFile(root_dir: std.fs.Dir, from: []const u8, to: []const u8) !void {
    return move_image.moveIn(root_dir, from, to, .{});
}

fn renameRetrying(root_dir: std.fs.Dir, from: []const u8, to: []const u8) !void {
    var waited: u64 = 0;
    while (true) {
        moveFile(root_dir, from, to) catch |err| switch (err) {
            error.AccessDenied, error.FileBusy => {
                if (waited >= rename_retry_ms) return err;
                if (waited == 0) log.info("msi migrate: {s} is held ({}); retrying for up to {d}ms", .{ from, err, rename_retry_ms });
                std.Thread.sleep(rename_retry_step_ms * std.time.ns_per_ms);
                waited += rename_retry_step_ms;
                continue;
            },
            else => return err,
        };
        if (waited > 0) log.info("msi migrate: {s} moved after {d}ms", .{ from, waited });
        return;
    }
}

fn moveBack(root_dir: std.fs.Dir, moved: []const Moved) void {
    var i = moved.len;
    while (i > 0) {
        i -= 1;
        renameRetrying(root_dir, moved[i].aside, moved[i].name) catch |err|
            log.err("msi migrate: {s} could not be put back as {s}: {}", .{ moved[i].aside, moved[i].name, err });
    }
}

/// Take step 1 back: without `current.json` and `app-<v>` the root is a plain
/// MSI install again, and Setup will not mistake it for a side-by-side one.
fn undoApply(root_dir: std.fs.Dir, app_name: []const u8) void {
    root_dir.deleteFile(layout.current_file) catch |err| if (err != error.FileNotFound)
        log.err("msi migrate: current.json could not be removed: {}", .{err});
    root_dir.deleteTree(app_name) catch |err|
        log.warn("msi migrate: {s} could not be removed: {}", .{ app_name, err });
}

const ImageMode = enum {
    /// Step 4 of a migration: the MSI images are already aside.
    overwrite,
    /// A start finishing step 4: only what is missing, since a placed launcher
    /// may be the very process that started this one.
    missing_only,
};

/// Step 4: the root images, then the shortcut, PATH entry and Apps and
/// Features row. Every part is idempotent, so a start can run it again.
fn placeAll(arena: Allocator, root_dir: std.fs.Dir, app_name: []const u8, places: setup_sbs.Places, version: []const u8, mode: ImageMode) !void {
    placeRootImages(root_dir, app_name, mode) catch |err| {
        log.err("msi migrate: placing the root images failed: {}", .{err});
        return err;
    };
    setup_sbs.writeShortcut(arena, places) catch |err| {
        log.err("msi migrate: the Start-menu shortcut failed: {}", .{err});
        return err;
    };
    setup_sbs.addToPath(arena, places) catch |err| {
        log.err("msi migrate: the PATH entry failed: {}", .{err});
        return err;
    };
    setup_sbs.writeArp(arena, places, version) catch |err| {
        log.err("msi migrate: the Apps and Features entry failed: {}", .{err});
        return err;
    };
}

fn placeRootImages(root_dir: std.fs.Dir, app_name: []const u8, mode: ImageMode) !void {
    for (update_sbs.root_images) |img| {
        if (mode == .missing_only and fileNonEmpty(root_dir, ".", img.root_name)) continue;
        var src_buf: [std.fs.max_path_bytes]u8 = undefined;
        const src = try std.fmt.bufPrint(&src_buf, "{s}\\{s}", .{ app_name, img.payload_name });
        try root_dir.copyFile(src, root_dir, img.root_name, .{});
        log.info("msi migrate: {s} <- {s}", .{ img.root_name, src });
    }
}

/// What a start of a side-by-side copy did about a migration (T4165).
pub const StartTidy = struct {
    /// A migration's step 4 had not finished, and this start finished it.
    finished: bool = false,
    /// Step 4 was pending and could not be finished this time either.
    finish_failed: bool = false,
    /// Leftover files deleted / still in use.
    swept: usize = 0,
    left: usize = 0,
    /// The MSI layout's root `share\` was left hollow and this start removed
    /// it (T4175).
    hollow_share_removed: bool = false,
};

/// At every start of a side-by-side copy: finish a migration whose step 4 did
/// not complete (the marker says so), then delete the files a migration or
/// Setup moved aside, best-effort. A file still mapped by a running process -
/// the old MSI app, an agent started from the old image - refuses the delete
/// and waits for a later start.
pub fn tidyRoot(arena: Allocator, root: []const u8, start_menu: ?[]const u8, debug: bool) StartTidy {
    var out: StartTidy = .{};
    var root_dir = std.fs.cwd().openDir(root, .{ .iterate = true }) catch return out;
    defer root_dir.close();

    if (root_dir.readFileAlloc(arena, pending_file, 4096)) |bytes| finish: {
        const p = parsePending(bytes) orelse {
            log.warn("msi migrate: {s} is unreadable; leaving it", .{pending_file});
            out.finish_failed = true;
            break :finish;
        };
        const menu = start_menu orelse {
            out.finish_failed = true;
            break :finish;
        };
        var shortcut_buf: [256]u8 = undefined;
        const id = identityFromProduct(root, p.product_name, &shortcut_buf, debug) catch {
            out.finish_failed = true;
            break :finish;
        };
        var name_buf: [layout.max_version_len + 32]u8 = undefined;
        const app_name = update_sbs.appDirName(&name_buf, p.version) catch {
            out.finish_failed = true;
            break :finish;
        };
        log.warn("msi migrate: a migration to {s} did not finish placing the root; finishing it now", .{p.version});
        placeAll(arena, root_dir, app_name, .{ .root = root, .start_menu = menu, .id = id }, p.version, .missing_only) catch {
            out.finish_failed = true;
            break :finish;
        };
        root_dir.deleteFile(pending_file) catch {};
        out.finished = true;
        log.warn("msi migrate: {s} is now a side-by-side install of {s}", .{ root, p.version });
    } else |_| {}

    var doomed: std.ArrayList([]const u8) = .empty;
    var it = root_dir.iterate();
    while (it.next() catch null) |e| {
        if (e.kind != .file or !isLeftover(e.name)) continue;
        doomed.append(arena, arena.dupe(u8, e.name) catch continue) catch {};
    }
    for (doomed.items) |name| {
        if (root_dir.deleteFile(name)) |_| {
            out.swept += 1;
        } else |_| {
            out.left += 1;
        }
    }
    if (out.swept > 0 or out.left > 0)
        log.info("msi migrate: start sweep removed {d} leftover file(s); {d} still in use", .{ out.swept, out.left });

    out.hollow_share_removed = removeHollowShare(root_dir);
    return out;
}

/// The MSI layout kept its resources in `<root>\share\`; the side-by-side
/// layout keeps them in each `app-<v>\share\` and owns no root `share\`.
/// msiexec removes the files its product installed there, but anything it did
/// not install (the viewer's fetched `vendor\`, a shell integration's own
/// files) keeps the tree alive, hollow: no `viewer.html`, no terminfo. A shell
/// started before the migration still names it in `GHOSTTY_RESOURCES_DIR`
/// (T4175), and nothing ever reads it again, so it goes. Only in a root that
/// IS side-by-side (`current.json`), and only while the tree is hollow - a
/// `share\` still holding the terminfo sentinel is a live MSI install's, and
/// that is msiexec's to remove. Best-effort: a file in use leaves the rest of
/// the tree for a later start.
fn removeHollowShare(root_dir: std.fs.Dir) bool {
    root_dir.access(layout.current_file, .{}) catch return false;
    // statFile opens a FILE on Windows and fails on a directory; openDir is
    // both the existence and the kind check.
    var share = root_dir.openDir("share", .{}) catch return false;
    share.close();
    if (root_dir.access("share/terminfo/ghostty.terminfo", .{})) |_| return false else |_| {}
    root_dir.deleteTree("share") catch |err| {
        log.warn("msi migrate: the hollow root share folder could not be removed yet: {}", .{err});
        return false;
    };
    log.info("msi migrate: removed the hollow root share folder the MSI layout left behind", .{});
    return true;
}

/// `tidyRoot` for the running exe's root, on a background thread. Nothing
/// for a copy that is not running from a side-by-side layout.
pub fn tidyAtStartAsync() void {
    const t = std.Thread.spawn(thread_stack.config, tidyThread, .{}) catch |err| {
        log.warn("msi migrate: start sweep thread spawn failed: {}", .{err});
        return;
    };
    t.detach();
}

fn tidyThread() void {
    var arena_state = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const exe = internal_os.self_exe.productExePathAlloc(arena) catch return;
    const from = update_sbs.runningFrom(exe) orelse return;
    _ = tidyRoot(arena, from.root, startMenuPrograms(arena) catch null, builtin.mode == .Debug);
    // A portable copy's old share\ and gl\, held by the copy that converted
    // the folder (T3403).
    _ = @import("portable_migrate.zig").sweepLegacy(arena, from.root);
}

fn fileNonEmpty(dir: std.fs.Dir, sub: []const u8, name: []const u8) bool {
    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const path = std.fmt.bufPrint(&path_buf, "{s}\\{s}", .{ sub, name }) catch return false;
    const st = dir.statFile(path) catch return false;
    return st.kind == .file and st.size > 0;
}

// --- msiexec -------------------------------------------------------------------

extern "kernel32" fn GetExitCodeProcess(hProcess: std.os.windows.HANDLE, lpExitCode: *u32) callconv(.winapi) std.os.windows.BOOL;

fn runMsiexec(arena: Allocator, product_code: []const u8) u32 {
    if (forcedCode(arena)) |code| {
        log.warn("msi migrate: {s}={d}; msiexec not run", .{ code_seam_var, code });
        return code;
    }
    var cmd_buf: [256]u8 = undefined;
    const cmd = msiexecRemoveCommandLine(&cmd_buf, product_code) catch return 1602;
    const cmd_w = std.unicode.utf8ToUtf16LeAllocZ(arena, cmd) catch return 1602;
    log.warn("msi migrate: {s}", .{cmd});

    // Out of any job, so nothing that ends this process ends msiexec mid-way.
    const spawned = job_spawn.spawnEscapingJob(arena, cmd_w.ptr, job_spawn.CREATE_NO_WINDOW, "msiexec") catch |err| {
        log.err("msi migrate: could not start msiexec: {}", .{err});
        return 1601;
    };
    defer std.os.windows.CloseHandle(spawned.pi.hProcess);
    defer std.os.windows.CloseHandle(spawned.pi.hThread);
    if (w32.WaitForSingleObject(spawned.pi.hProcess, max_msiexec_ms) != w32.WAIT_OBJECT_0) {
        log.err("msi migrate: msiexec did not finish within {d}ms", .{max_msiexec_ms});
        return 1618;
    }
    var code: u32 = 1603;
    if (GetExitCodeProcess(spawned.pi.hProcess, &code) == 0) return 1603;
    return code;
}

fn forcedCode(arena: Allocator) ?u32 {
    if (comptime builtin.mode != .Debug) return null;
    const raw = std.process.getEnvVarOwned(arena, code_seam_var) catch return null;
    return std.fmt.parseUnsigned(u32, std.mem.trim(u8, raw, " \t\r\n"), 10) catch null;
}

// --- msi.dll -------------------------------------------------------------------

const Msi = struct {
    get_product_info: *const fn ([*:0]const u16, [*:0]const u16, ?[*]u16, *u32) callconv(.winapi) u32,
    enum_related: *const fn ([*:0]const u16, u32, u32, [*]u16) callconv(.winapi) u32,

    fn load() ?Msi {
        const msi = w32.LoadLibraryExW(
            std.unicode.utf8ToUtf16LeStringLiteral("msi.dll"),
            null,
            w32.LOAD_LIBRARY_SEARCH_SYSTEM32,
        ) orelse return null;
        return .{
            .get_product_info = @ptrCast(w32.GetProcAddress(msi, "MsiGetProductInfoW") orelse return null),
            .enum_related = @ptrCast(w32.GetProcAddress(msi, "MsiEnumRelatedProductsW") orelse return null),
        };
    }
};

/// The registered ProductName, or null when the product is not registered.
fn msiProductName(arena: Allocator, product_code: []const u8) ?[]const u8 {
    const api = Msi.load() orelse return null;
    const code_w = std.unicode.utf8ToUtf16LeAllocZ(arena, product_code) catch return null;
    const prop = std.unicode.utf8ToUtf16LeStringLiteral("ProductName");
    var buf: [256]u16 = undefined;
    var len: u32 = buf.len;
    if (api.get_product_info(code_w.ptr, prop, &buf, &len) != 0) return null;
    return std.unicode.wtf16LeToWtf8Alloc(arena, buf[0..len]) catch null;
}

/// Whether a Debug build must refuse `product_code`: it is registered under
/// the shipping UpgradeCode, or under the one `refuse_seam_var` names (T4174).
/// A lookup that cannot be made refuses too, and so does a seam value that is
/// not an UpgradeCode.
fn refuseProduct(arena: Allocator, product_code: []const u8) bool {
    if (registeredUnder(arena, shipping_upgrade_code, product_code)) return true;
    const extra = std.process.getEnvVarOwned(arena, refuse_seam_var) catch return false;
    if (extra.len == 0) return false;
    if (!isProductCode(extra)) return true;
    return registeredUnder(arena, extra, product_code);
}

/// Whether `product_code` is one of the products registered under
/// `upgrade_code`. A lookup that cannot be made answers yes.
fn registeredUnder(arena: Allocator, upgrade_code: []const u8, product_code: []const u8) bool {
    const api = Msi.load() orelse return true;
    const upgrade_w = std.unicode.utf8ToUtf16LeAllocZ(arena, upgrade_code) catch return true;
    var i: u32 = 0;
    while (i < 64) : (i += 1) {
        var buf: [39]u16 = undefined;
        const rc = api.enum_related(upgrade_w.ptr, 0, i, &buf);
        if (rc == 259) return false; // ERROR_NO_MORE_ITEMS
        if (rc != 0) return true;
        const got = std.unicode.wtf16LeToWtf8Alloc(arena, buf[0..38]) catch return true;
        if (std.ascii.eqlIgnoreCase(got, product_code)) return true;
    }
    return true;
}

/// `%APPDATA%\Microsoft\Windows\Start Menu\Programs`, where the MSI put its
/// shortcut and Setup puts its own.
pub fn startMenuPrograms(arena: Allocator) ![]const u8 {
    const appdata = try std.process.getEnvVarOwned(arena, "APPDATA");
    return std.fs.path.join(arena, &.{ appdata, "Microsoft", "Windows", "Start Menu", "Programs" });
}

// --- which product this copy is ------------------------------------------------

const INSTALLSTATE_DEFAULT: i32 = 5;
const KEY_ENUMERATE_SUB_KEYS: u32 = 0x0008;
const ERROR_NO_MORE_ITEMS: u32 = 259;
extern "advapi32" fn RegEnumKeyExW(
    hKey: w32.HKEY,
    dwIndex: u32,
    lpName: [*]u16,
    lpcchName: *u32,
    lpReserved: ?*u32,
    lpClass: ?[*]u16,
    lpcchClass: ?*u32,
    lpftLastWriteTime: ?*anyopaque,
) callconv(.winapi) u32;

/// The ProductCode of the installed MSI product whose root is `root`, or null
/// when there is not exactly one (T4165).
///
/// The package writes its own Apps and Features row (C_ArpEntry) under
/// `HKCU\...\Uninstall\{ProductCode}` with `InstallLocation=[INSTALLDIR]`. A
/// row is a candidate when its key is a product code and its location is this
/// root; it counts only when Windows Installer reports that product INSTALLED,
/// which rules out the dead rows pre-T2327 updates left behind (T2679). Two
/// installed products claiming one root is not a state to guess about: null,
/// and the copy keeps taking msiexec.
pub fn productAt(arena: Allocator, root: []const u8) ?[]const u8 {
    const msi = w32.LoadLibraryExW(
        std.unicode.utf8ToUtf16LeStringLiteral("msi.dll"),
        null,
        w32.LOAD_LIBRARY_SEARCH_SYSTEM32,
    ) orelse return null;
    const query: *const fn ([*:0]const u16) callconv(.winapi) i32 =
        @ptrCast(w32.GetProcAddress(msi, "MsiQueryProductStateW") orelse return null);

    var key: w32.HKEY = undefined;
    if (w32.RegOpenKeyExW(
        w32.HKEY_CURRENT_USER,
        std.unicode.utf8ToUtf16LeStringLiteral("Software\\Microsoft\\Windows\\CurrentVersion\\Uninstall"),
        0,
        w32.KEY_READ | KEY_ENUMERATE_SUB_KEYS,
        &key,
    ) != w32.ERROR_SUCCESS) return null;
    defer _ = w32.RegCloseKey(key);

    var found: ?[]const u8 = null;
    var index: u32 = 0;
    while (index < 4096) : (index += 1) {
        var buf: [256]u16 = undefined;
        var len: u32 = buf.len;
        const rc = RegEnumKeyExW(key, index, &buf, &len, null, null, null, null);
        if (rc == ERROR_NO_MORE_ITEMS) break;
        if (rc != w32.ERROR_SUCCESS) continue;
        const name = std.unicode.utf16LeToUtf8Alloc(arena, buf[0..len]) catch continue;
        if (!isProductCode(name)) continue;
        const name_w = arena.dupeZ(u16, buf[0..len]) catch continue;
        const location = readRegString(arena, key, name_w, std.unicode.utf8ToUtf16LeStringLiteral("InstallLocation")) orelse continue;
        if (!sameDir(location, root)) continue;
        if (query(name_w.ptr) != INSTALLSTATE_DEFAULT) continue;
        if (found != null) {
            log.warn("msi migrate: more than one installed product claims {s}; not migrating", .{root});
            return null;
        }
        found = name;
    }
    return found;
}

fn readRegString(arena: Allocator, parent: w32.HKEY, sub_w: [:0]const u16, value: [*:0]const u16) ?[]const u8 {
    var sub: w32.HKEY = undefined;
    if (w32.RegOpenKeyExW(parent, sub_w.ptr, 0, w32.KEY_QUERY_VALUE, &sub) != w32.ERROR_SUCCESS) return null;
    defer _ = w32.RegCloseKey(sub);
    var vtype: u32 = 0;
    var size: u32 = 0;
    if (w32.RegQueryValueExW(sub, value, null, &vtype, null, &size) != w32.ERROR_SUCCESS) return null;
    if (vtype != w32.REG_SZ and vtype != w32.REG_EXPAND_SZ) return null;
    if (size < 2) return null;
    const wbuf = arena.alloc(u16, (size + 1) / 2) catch return null;
    var got: u32 = @intCast(wbuf.len * 2);
    if (w32.RegQueryValueExW(sub, value, null, &vtype, @ptrCast(wbuf.ptr), &got) != w32.ERROR_SUCCESS) return null;
    var wide: []const u16 = wbuf[0 .. got / 2];
    while (wide.len > 0 and wide[wide.len - 1] == 0) wide = wide[0 .. wide.len - 1];
    return std.unicode.utf16LeToUtf8Alloc(arena, wide) catch null;
}

/// Called from `main` before anything else exists. Null for a normal start.
/// DEBUG-ONLY: the shipping caller is the app's update path (T4165), which
/// calls `migrate` directly.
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
    const spec = parseSpec(raw) orelse {
        stderr.writeAll("MSI MIGRATE MALFORMED\n") catch {};
        return 2;
    };
    const start_menu = startMenuPrograms(arena) catch {
        stderr.writeAll("MSI MIGRATE FAILED NoStartMenu\n") catch {};
        return 1;
    };
    const out = migrate(arena, .{ .start_menu = start_menu }, spec) catch |err| {
        var buf: [256]u8 = undefined;
        const line = std.fmt.bufPrint(&buf, "MSI MIGRATE FAILED {s}\n", .{@errorName(err)}) catch "MSI MIGRATE FAILED\n";
        stderr.writeAll(line) catch {};
        return 1;
    };
    var buf: [160]u8 = undefined;
    const line = std.fmt.bufPrint(&buf, "MSI MIGRATE OK {s} msiexec={d} aside_left={d}\n", .{ spec.version, out.msiexec_code, out.aside_left }) catch "MSI MIGRATE OK\n";
    stderr.writeAll(line) catch {};
    return 0;
}

// ---------------------------------------------------------------------------

const testing = std.testing;

test "parseSpec: four parts, a layout version and a braced product code" {
    const s = parseSpec("C:\\P\\GhozttyT|C:\\t\\Ghoztty-portable-1.57.30-x64.zip|1.57.30|{0F6A1B2C-3D4E-5F60-7182-93A4B5C6D7E8}").?;
    try testing.expectEqualStrings("C:\\P\\GhozttyT", s.root);
    try testing.expectEqualStrings("1.57.30", s.version);
    try testing.expectEqualStrings("{0F6A1B2C-3D4E-5F60-7182-93A4B5C6D7E8}", s.product_code);
    for ([_][]const u8{
        "",
        "C:\\r|C:\\z.zip|1.0.0",
        "C:\\r|C:\\z.zip|1.0.0|{0F6A1B2C-3D4E-5F60-7182-93A4B5C6D7E8}|x",
        "C:\\r|C:\\z.zip|..\\x|{0F6A1B2C-3D4E-5F60-7182-93A4B5C6D7E8}",
        "C:\\r|C:\\z.zip|1.0.0|0F6A1B2C-3D4E-5F60-7182-93A4B5C6D7E8",
        "C:\\r|C:\\z.zip|1.0.0|{0F6A1B2C-3D4E-5F60-7182-93A4B5C6D7E8} /qb",
        "C:\\r|C:\\z.zip|1.0.0|{0F6A1B2C 3D4E-5F60-7182-93A4B5C6D7E8}",
    }) |bad| {
        if (parseSpec(bad) != null) {
            std.debug.print("accepted: '{s}'\n", .{bad});
            return error.TestUnexpectedResult;
        }
    }
}

test "isLayoutOwnedFile: only the side-by-side files stay put" {
    for ([_][]const u8{ "current.json", "CURRENT.JSON", "current.json.tmp-123", "uninstall.exe", "ghoztty.exe.msi-old-42" }) |n|
        try testing.expect(isLayoutOwnedFile(n));
    for ([_][]const u8{ "ghoztty.exe", "ghoztty.com", "ghoztty-agent.exe", "ghoztty-agent.exe.old-1700000000", "readme.txt", "ghoztty.exe.msi-old-", "ghoztty.exe.msi-old-4x" }) |n|
        try testing.expect(!isLayoutOwnedFile(n));
}

test "asideName: a name isAside recognises, and that is no layout file" {
    var buf: [64]u8 = undefined;
    const a = try asideName(&buf, "ghoztty-agent.exe", 1234);
    try testing.expectEqualStrings("ghoztty-agent.exe.msi-old-1234", a);
    try testing.expect(isAside(a));
    try testing.expect(layout.appDirVersion(a) == null);
    try testing.expect(!isAside(".msi-old-1"));
}

test "msiexecRetired: success, reboot-wanted and not-installed" {
    for ([_]u32{ 0, 3010, 1605 }) |c| try testing.expect(msiexecRetired(c));
    for ([_]u32{ 1, 1601, 1602, 1603, 1618, 1641 }) |c| try testing.expect(!msiexecRetired(c));
}

test "msiexecRemoveCommandLine: quiet, no reboot, no Restart Manager" {
    var buf: [256]u8 = undefined;
    try testing.expectEqualStrings(
        "msiexec.exe /x {0F6A1B2C-3D4E-5F60-7182-93A4B5C6D7E8} /qn REBOOT=ReallySuppress MSIRESTARTMANAGERCONTROL=Disable",
        try msiexecRemoveCommandLine(&buf, "{0F6A1B2C-3D4E-5F60-7182-93A4B5C6D7E8}"),
    );
}

test "identityFromProduct: the shipping MSI keeps the shipping identity" {
    var buf: [128]u8 = undefined;
    const r = try identityFromProduct("C:\\U\\AppData\\Local\\Programs\\Ghoztty\\", "Ghoztty", &buf, false);
    const want = setup_sbs.identityFor(false);
    try testing.expectEqualStrings(want.product, r.product);
    try testing.expectEqualStrings(want.display_name, r.display_name);
    try testing.expectEqualStrings(want.shortcut, r.shortcut);
    try testing.expectEqualStrings(want.run_value, r.run_value);

    // A throwaway identity: named after itself everywhere a person looks.
    var buf2: [128]u8 = undefined;
    const t = try identityFromProduct("C:\\P\\GhozttyT4164Test", "GhozttyT4164Test", &buf2, true);
    try testing.expectEqualStrings("GhozttyT4164Test", t.product);
    try testing.expectEqualStrings("GhozttyT4164Test.lnk", t.shortcut);

    // No name registered: the folder's.
    var buf3: [128]u8 = undefined;
    try testing.expectEqualStrings("Leaf", (try identityFromProduct("C:\\P\\Leaf", null, &buf3, false)).display_name);
    var buf4: [128]u8 = undefined;
    try testing.expectError(error.BadProductName, identityFromProduct("C:\\P\\Leaf", "a\\..\\b", &buf4, false));
}

test "moveAside / moveBack: MSI files out and back, layout files untouched" {
    if (builtin.os.tag != .windows) return error.SkipZigTest;
    var tmp = testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    for ([_][]const u8{ "ghoztty.exe", "ghoztty.com", "ghoztty-agent.exe", "current.json" }) |n|
        try tmp.dir.writeFile(.{ .sub_path = n, .data = n });
    try tmp.dir.makePath("share");
    try tmp.dir.makePath("app-1.0.0");

    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const moved = try moveAside(arena_state.allocator(), tmp.dir, 77);
    try testing.expectEqual(@as(usize, 3), moved.len);
    try testing.expect(tmp.dir.access("ghoztty.exe", .{}) == error.FileNotFound);
    try tmp.dir.access("ghoztty.exe.msi-old-77", .{});
    try tmp.dir.access("current.json", .{});
    try tmp.dir.access("share", .{});

    moveBack(tmp.dir, moved);
    const back = try tmp.dir.readFileAlloc(testing.allocator, "ghoztty-agent.exe", 64);
    defer testing.allocator.free(back);
    try testing.expectEqualStrings("ghoztty-agent.exe", back);
    try testing.expect(tmp.dir.access("ghoztty-agent.exe.msi-old-77", .{}) == error.FileNotFound);
}

test "isLeftover: moved-aside MSI files and Setup's .old-<pid> images, nothing else" {
    for ([_][]const u8{ "ghoztty.exe.msi-old-42", "ghoztty.com.MSI-OLD-7", "ghoztty.exe.old-1234", "ghoztty-agent.exe.old-1700000000" }) |n|
        try testing.expect(isLeftover(n));
    for ([_][]const u8{ "ghoztty.exe", "current.json", "uninstall.exe", "ghoztty.exe.old-", "ghoztty.exe.old-12a", ".old-12", "app-1.0.0", "msi-migrate.pending", "ghoztty.exe.new-12" }) |n|
        try testing.expect(!isLeftover(n));
}

test "sameDir: case, slash direction and a trailing separator do not matter" {
    try testing.expect(sameDir("C:\\Users\\x\\AppData\\Local\\Programs\\Ghoztty\\", "c:/users/X/appdata/local/programs/ghoztty"));
    try testing.expect(sameDir("C:\\P\\G", "C:\\P\\G\\\\"));
    try testing.expect(!sameDir("C:\\P\\G", "C:\\P\\G2"));
    try testing.expect(!sameDir("C:\\P\\G", "C:\\P"));
    try testing.expect(!sameDir("\\", "\\"));
    try testing.expect(!sameDir("", ""));
}

test "pendingBytes / parsePending round trip; a bad version is refused" {
    var buf: [128]u8 = undefined;
    const p = parsePending(try pendingBytes(&buf, "Ghoztty", "1.57.31")).?;
    try testing.expectEqualStrings("Ghoztty", p.product_name);
    try testing.expectEqualStrings("1.57.31", p.version);
    try testing.expect(parsePending("Ghoztty\r\n1.2.3\r\n") != null);
    try testing.expect(parsePending("Ghoztty\n..\\x\n") == null);
    try testing.expect(parsePending("Ghoztty") == null);
    try testing.expect(isLayoutOwnedFile(pending_file));
}

test "tidyRoot: sweeps leftovers, keeps the layout, leaves an unreadable marker" {
    if (builtin.os.tag != .windows) return error.SkipZigTest;
    var tmp = testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    for ([_][]const u8{ "ghoztty.exe", "current.json", "uninstall.exe", "ghoztty.exe.msi-old-9", "share.msi-old-9", "ghoztty.com.old-5" }) |n|
        try tmp.dir.writeFile(.{ .sub_path = n, .data = n });
    try tmp.dir.makePath("app-1.0.0");
    try tmp.dir.writeFile(.{ .sub_path = pending_file, .data = "Ghoztty\nnot-a-version\n" });

    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const root = try tmp.dir.realpathAlloc(arena_state.allocator(), ".");
    const r = tidyRoot(arena_state.allocator(), root, null, true);
    try testing.expectEqual(@as(usize, 3), r.swept);
    try testing.expectEqual(@as(usize, 0), r.left);
    try testing.expect(r.finish_failed and !r.finished);
    for ([_][]const u8{ "ghoztty.exe", "current.json", "uninstall.exe", pending_file }) |n| try tmp.dir.access(n, .{});
    try tmp.dir.access("app-1.0.0", .{});
    try testing.expect(tmp.dir.access("ghoztty.exe.msi-old-9", .{}) == error.FileNotFound);
    try testing.expect(tmp.dir.access("ghoztty.com.old-5", .{}) == error.FileNotFound);
    try testing.expect(!r.hollow_share_removed);
}

test "tidyRoot: removes the hollow root share the MSI left, never a live one (T4175)" {
    if (builtin.os.tag != .windows) return error.SkipZigTest;
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    // Side-by-side root with the hollow leftover: removed.
    {
        var tmp = testing.tmpDir(.{ .iterate = true });
        defer tmp.cleanup();
        try tmp.dir.writeFile(.{ .sub_path = "current.json", .data = "{\"version\":\"1.0.0\"}" });
        try tmp.dir.makePath("app-1.0.0/share/terminfo");
        try tmp.dir.makePath("share/ghostty/viewer/vendor");
        try tmp.dir.writeFile(.{ .sub_path = "share/ghostty/viewer/vendor/x.js", .data = "x" });
        const root = try tmp.dir.realpathAlloc(arena, ".");
        const r = tidyRoot(arena, root, null, true);
        try testing.expect(r.hollow_share_removed);
        try testing.expect(tmp.dir.access("share", .{}) == error.FileNotFound);
        try tmp.dir.access("app-1.0.0/share/terminfo", .{});
    }
    // A share that still carries the terminfo sentinel: left alone.
    {
        var tmp = testing.tmpDir(.{ .iterate = true });
        defer tmp.cleanup();
        try tmp.dir.writeFile(.{ .sub_path = "current.json", .data = "{\"version\":\"1.0.0\"}" });
        try tmp.dir.makePath("share/terminfo");
        try tmp.dir.writeFile(.{ .sub_path = "share/terminfo/ghostty.terminfo", .data = "x" });
        const root = try tmp.dir.realpathAlloc(arena, ".");
        const r = tidyRoot(arena, root, null, true);
        try testing.expect(!r.hollow_share_removed);
        try tmp.dir.access("share/terminfo/ghostty.terminfo", .{});
    }
    // No current.json (not a side-by-side root): left alone, hollow or not.
    {
        var tmp = testing.tmpDir(.{ .iterate = true });
        defer tmp.cleanup();
        try tmp.dir.makePath("share/ghostty");
        const root = try tmp.dir.realpathAlloc(arena, ".");
        const r = tidyRoot(arena, root, null, true);
        try testing.expect(!r.hollow_share_removed);
        try tmp.dir.access("share/ghostty", .{});
    }
}
