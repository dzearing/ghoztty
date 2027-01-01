//! The side-by-side update's install step (T4088 step 2, T4118): put a new
//! version beside the running one and point the stable launcher at it. No
//! msiexec, no file the running app holds, and no moment at which the install
//! root has no runnable version in it.
//!
//! The layout is `sbs_layout.zig`'s:
//!
//!     <root>\current.json      {"version":"<v>","previous":"<old>"}
//!     <root>\app-<old>\...     the running build, untouched
//!     <root>\app-<v>\...       the new build, written by `apply`
//!
//! `apply(root, zip, version)`, in order:
//!  1. `app-<v>` already complete (a re-apply after a crash between steps 4
//!     and 5): skip straight to the flip.
//!  2. Extract the release ZIP into `app-<v>.partial`. The launcher never
//!     looks at that name (`appDirVersion` refuses it), so a half-written
//!     folder is invisible to it, however the extract ends.
//!  3. Find the payload (the portable ZIP's single `Ghoztty\` root, or the
//!     folder itself) and refuse it unless every image the launcher can be
//!     asked to start is there and non-empty.
//!  4. Rename the payload to `app-<v>`: the one step that makes the version
//!     visible, and a rename, so the folder appears complete or not at all.
//!  5. Write `current.json` to a temp file, flush it, and
//!     `MoveFileEx(REPLACE_EXISTING | WRITE_THROUGH)` it over the old one.
//!
//! Windows refuses a folder rename while any program has a file inside it open,
//! and a scanner opens new executables the moment they are written. So the
//! clears, step 4 and step 5 are retried (`held_file.zig`, T4704). If step 4 is
//! still refused, the error is `UpdateFilesHeld`, the holder is named, and the
//! complete payload stays under `.partial` with a `ready_file` beside it, so
//! the next try goes straight to the rename.
//!
//! A failure at any step before 5 leaves `current.json` untouched, so the old
//! version stays current and runnable: the T4088 guarantee "a failed extract
//! leaves the old version current". Step 5 itself is one rename.
//!
//! The app's update path (T4155) is the shipping caller: when this build runs
//! from `<root>\app-<v>\` (`runningFrom`), `decideMode` answers `.sbs`, the
//! update check picks the release's portable ZIP (`findZipAsset`) instead of
//! the MSI, the download is refused unless its SHA-256 matches the asset's
//! published `digest` (`checkZip`), `apply` runs on a worker while the app
//! keeps running, and the app quits for a relaunch through the root launcher
//! (`launcherPath`). `runFromEnv` stays as the DEBUG-ONLY entry
//! `test\win32\sbs-apply.ps1` drives.

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;

const held_file = @import("held_file.zig");
const layout = @import("sbs_layout.zig");

const log = std.log.scoped(.win32_update_sbs);

/// Every image the stable launcher can be installed as, and so every name it
/// may be asked to start out of `app-<v>`. A payload missing one of them would
/// make that entry point fall back to an OLDER folder while the others ran the
/// new one: the split-brain this layout exists to rule out.
pub const required_images = [_][]const u8{ "ghoztty.exe", "ghoztty.com", "ghoztty-agent.exe" };

/// Suffix of the extraction folder. Not a version token (`parseVersion`
/// refuses `1.2.3.partial`), so the launcher can never pick it.
pub const partial_suffix = ".partial";

/// The DEBUG-ONLY entry: `GHOZTTY_SBS_APPLY=<root>|<zip>|<version>`.
pub const env_var = "GHOZTTY_SBS_APPLY";

/// DEBUG-ONLY seam: fail the extract after this many entries, standing in for
/// a killed or crashed extract (T4088 acceptance: "kill the extract midway").
pub const fail_after_seam_var = "GHOZTTY_SBS_FAIL_AFTER";

/// DEBUG-ONLY seam: how long a refused step is retried, in milliseconds.
pub const wait_seam_var = "GHOZTTY_SBS_WAIT_MS";

/// Written into `app-<v>.partial` when its payload is whole but could not be
/// renamed: what `readyBytes` says about the ZIP it came from.
pub const ready_file = "payload.ready";

pub const ApplySpec = struct {
    root: []const u8,
    zip: []const u8,
    version: []const u8,
};

/// Parse `<root>|<zip>|<version>`. Null when any part is missing or the
/// version is not one the layout accepts as a single path component.
pub fn parseSpec(raw: []const u8) ?ApplySpec {
    var it = std.mem.splitScalar(u8, raw, '|');
    const root = std.mem.trim(u8, it.next() orelse return null, " \t\r\n");
    const zip = std.mem.trim(u8, it.next() orelse return null, " \t\r\n");
    const version = std.mem.trim(u8, it.next() orelse return null, " \t\r\n");
    if (it.next() != null) return null;
    if (root.len == 0 or zip.len == 0) return null;
    if (layout.parseVersion(version) == null) return null;
    return .{ .root = root, .zip = zip, .version = version };
}

/// `app-<v>`.
pub fn appDirName(buf: []u8, version: []const u8) ![]const u8 {
    return std.fmt.bufPrint(buf, "{s}{s}", .{ layout.app_dir_prefix, version });
}

/// `app-<v>.partial`.
pub fn partialDirName(buf: []u8, version: []const u8) ![]const u8 {
    return std.fmt.bufPrint(buf, "{s}{s}{s}", .{ layout.app_dir_prefix, version, partial_suffix });
}

/// The bytes `current.json` holds after a flip. `previous` (the version that
/// was current before, when there was a usable one) is what a rollback
/// (T4121) flips back to; the launcher ignores it.
pub fn currentJson(buf: []u8, version: []const u8, previous: ?[]const u8) ![]const u8 {
    // Both tokens passed `parseVersion`, whose character set has nothing JSON
    // would need escaped, so plain formatting is exact.
    std.debug.assert(layout.parseVersion(version) != null);
    if (previous) |p| {
        if (layout.parseVersion(p) != null and !std.ascii.eqlIgnoreCase(p, version))
            return std.fmt.bufPrint(buf, "{{\"version\":\"{s}\",\"previous\":\"{s}\"}}\n", .{ version, p });
    }
    return std.fmt.bufPrint(buf, "{{\"version\":\"{s}\"}}\n", .{version});
}

/// The `previous` a flip to `version` writes, from the `current.json` it
/// replaces: that file's version, or - when the flip re-applies the version
/// already current - that file's own `previous`, so a re-apply never loses the
/// rollback target. Null when the old file is unusable.
pub fn previousFor(alloc: Allocator, old_bytes: []const u8, version: []const u8) ?[]const u8 {
    const cur = layout.parseCurrent(alloc, old_bytes) orelse return null;
    if (!std.ascii.eqlIgnoreCase(cur, version)) return cur;
    const body = if (std.mem.startsWith(u8, old_bytes, "\xEF\xBB\xBF")) old_bytes[3..] else old_bytes;
    const Shape = struct { previous: ?[]const u8 = null };
    const parsed = std.json.parseFromSlice(Shape, alloc, body, .{ .ignore_unknown_fields = true }) catch return null;
    defer parsed.deinit();
    const prev = std.mem.trim(u8, parsed.value.previous orelse return null, " \t\r\n");
    if (layout.parseVersion(prev) == null) return null;
    return alloc.dupe(u8, prev) catch null;
}

/// Where in the extracted tree the build sits.
pub const PayloadAt = enum {
    /// Under the ZIP's single top-level folder (the portable ZIP's `Ghoztty\`).
    rooted,
    /// At the top of the extraction folder.
    top,
};

/// Choose the payload: the ZIP's common root folder when it holds the app,
/// else the top when IT does, else nothing.
pub fn pickPayload(common_root: []const u8, rooted_has_exe: bool, top_has_exe: bool) ?PayloadAt {
    if (common_root.len > 0 and rooted_has_exe) return .rooted;
    if (top_has_exe) return .top;
    return null;
}

/// The install root and version of a build running from a side-by-side
/// layout, from its own exe path: `<root>\app-<v>\ghoztty.exe`. Null for any
/// other install (the MSI's flat `INSTALLDIR`, a portable unpack, zig-out).
pub const RunningFrom = struct {
    root: []const u8,
    version: []const u8,
};

pub fn runningFrom(exe_path: []const u8) ?RunningFrom {
    const dir = std.fs.path.dirnameWindows(exe_path) orelse return null;
    const root = std.fs.path.dirnameWindows(dir) orelse return null;
    const version = layout.appDirVersion(std.fs.path.basenameWindows(dir)) orelse return null;
    return .{ .root = root, .version = version };
}

// =============================================================================
// The app's update path (T4155)
// =============================================================================

/// How an update is taken.
pub const Mode = enum {
    /// msiexec over the flat install (`update_install.zig`).
    msi,
    /// A new `app-<v>` beside the running one, then a relaunch (this file).
    sbs,
    /// An MSI-installed copy converts its root to the side-by-side layout in
    /// place and retires its Windows Installer product (`msi_migrate.zig`,
    /// T4165). It takes the portable ZIP, like `sbs`.
    migrate,
    /// A portable (unzipped) copy converts its own folder to the side-by-side
    /// layout in place, registering nothing (`portable_migrate.zig`, T3403).
    /// It takes the portable ZIP, like `sbs`.
    portable,

    /// Whether this path installs the release's portable ZIP (and never its
    /// MSI).
    pub fn takesZip(self: Mode) bool {
        return self != .msi;
    }
};

/// `GHOZTTY_UPDATE_MODE=msi|sbs`: the override. Read in every build.
pub const mode_env_var = "GHOZTTY_UPDATE_MODE";

/// The update path for this copy. A side-by-side install takes the
/// side-by-side path; a copy that IS the exe of a registered MSI product
/// (`msi_product`) migrates to that layout (T4165); a portable unpack
/// (`portable`: a real copy that is neither, and not build output or an
/// archive tool's TEMP extraction) converts its own folder (T3403); anything
/// else - zig-out - takes msiexec. `msi` keeps msiexec for any of the first
/// three; no value moves build output onto a ZIP path, because its folder is
/// not a copy anybody updates.
pub fn decideMode(running_sbs: bool, msi_product: bool, portable: bool, env_value: ?[]const u8) Mode {
    if (!running_sbs and !msi_product and !portable) return .msi;
    if (env_value) |raw| {
        if (std.ascii.eqlIgnoreCase(std.mem.trim(u8, raw, " \t\r\n"), "msi")) return .msi;
    }
    if (running_sbs) return .sbs;
    return if (msi_product) .migrate else .portable;
}

/// The asset a side-by-side update installs: the portable ZIP, never the
/// symbol store the same release carries (`Ghoztty-symbols-<v>-x64.zip`).
pub const zip_asset_prefix = "Ghoztty-portable-";
pub const zip_extension = ".zip";

/// The release's portable ZIP and the digest GitHub publishes for it.
pub const ZipAsset = struct {
    url: []u8,
    /// `sha256:<hex>` as the API gives it, or null when the release object has
    /// none (an asset uploaded before GitHub computed digests). `checkZip`
    /// refuses a null: an unverified package is never installed.
    digest: ?[]u8,

    pub fn deinit(self: *ZipAsset, alloc: Allocator) void {
        alloc.free(self.url);
        if (self.digest) |d| alloc.free(d);
        self.* = undefined;
    }
};

/// Find the `win-v<version>` release's portable ZIP in a releases-list body.
/// Parsed as JSON rather than scanned, because the URL and its digest are two
/// fields of one asset object and only a parser can say which digest belongs
/// to which URL without assuming a field order. The URL must also sit under
/// `/download/win-v<version>/`, the same self-check `findMsiUrl` makes.
/// Null when there is none (or the body is not a releases list).
pub fn findZipAsset(alloc: Allocator, json: []const u8, version: []const u8) ?ZipAsset {
    const Asset = struct {
        name: []const u8 = "",
        browser_download_url: []const u8 = "",
        digest: ?[]const u8 = null,
    };
    const Release = struct {
        tag_name: []const u8 = "",
        assets: []const Asset = &.{},
    };
    const parsed = std.json.parseFromSlice([]const Release, alloc, json, .{
        .ignore_unknown_fields = true,
        .allocate = .alloc_always,
    }) catch return null;
    defer parsed.deinit();

    var tag_buf: [layout.max_version_len + 16]u8 = undefined;
    const tag = std.fmt.bufPrint(&tag_buf, "win-v{s}", .{version}) catch return null;
    var marker_buf: [layout.max_version_len + 32]u8 = undefined;
    const marker = std.fmt.bufPrint(&marker_buf, "/download/win-v{s}/", .{version}) catch return null;

    for (parsed.value) |rel| {
        if (!std.mem.eql(u8, rel.tag_name, tag)) continue;
        for (rel.assets) |a| {
            const url = a.browser_download_url;
            const base = if (std.mem.lastIndexOfScalar(u8, url, '/')) |s| url[s + 1 ..] else url;
            if (!std.ascii.startsWithIgnoreCase(base, zip_asset_prefix)) continue;
            if (!std.ascii.endsWithIgnoreCase(base, zip_extension)) continue;
            if (std.mem.indexOf(u8, url, marker) == null) continue;
            const url_owned = alloc.dupe(u8, url) catch return null;
            const digest_owned: ?[]u8 = if (a.digest) |d| (alloc.dupe(u8, d) catch {
                alloc.free(url_owned);
                return null;
            }) else null;
            return .{ .url = url_owned, .digest = digest_owned };
        }
    }
    return null;
}

/// The 32 bytes a `sha256:<64 hex>` digest names. Null for any other shape,
/// including another algorithm.
pub fn parseSha256Digest(text: []const u8) ?[32]u8 {
    const t = std.mem.trim(u8, text, " \t\r\n");
    const prefix = "sha256:";
    if (!std.ascii.startsWithIgnoreCase(t, prefix)) return null;
    const hex = t[prefix.len..];
    if (hex.len != 64) return null;
    var out: [32]u8 = undefined;
    _ = std.fmt.hexToBytes(&out, hex) catch return null;
    return out;
}

/// A ZIP's local-file-header signature. An HTML error page, a rate-limit
/// body or an empty transfer all fail it.
pub fn looksLikeZip(bytes: []const u8) bool {
    return bytes.len >= 22 and std.mem.startsWith(u8, bytes, "PK\x03\x04");
}

pub const CheckError = error{ NotAZip, NoDigest, BadDigest, DigestMismatch };

/// Whether `bytes` may be staged as the update: a ZIP whose SHA-256 is the one
/// the release published. The order matters only for the message: a body that
/// is not a ZIP at all says so before any hash is computed.
pub fn checkZip(bytes: []const u8, digest: ?[]const u8) CheckError!void {
    if (!looksLikeZip(bytes)) return error.NotAZip;
    const want = parseSha256Digest(digest orelse return error.NoDigest) orelse return error.BadDigest;
    var got: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &got, .{});
    if (!std.mem.eql(u8, &got, &want)) return error.DigestMismatch;
}

/// `<root>\ghoztty.exe`: the launcher a side-by-side update relaunches
/// through, so the new process starts out of whatever `current.json` names.
pub fn launcherPath(buf: []u8, root: []const u8) ![]const u8 {
    return std.fmt.bufPrint(buf, "{s}\\ghoztty.exe", .{std.mem.trimRight(u8, root, "\\/")});
}

/// What a release's portable ZIP calls the side-by-side root's own images
/// (T4163). The ZIP carries them beside the app so a copy that unpacks it into
/// `app-<v>` can lay out the root without Setup.exe: the MSI-to-side-by-side
/// migration (T4164) copies each out of `app-<v>` to its `root_images` name.
/// A ZIP from before T4163 lacks them, so `apply` does not require them.
pub const payload_launcher_gui = "ghoztty-launcher.exe";
pub const payload_launcher_console = "ghoztty-launcher.com";
pub const payload_uninstaller = "ghoztty-uninstall.exe";

/// Every file a side-by-side root holds beside `current.json` and the
/// `app-*` folders, with the `app-<v>` file it is a copy of. The GUI launcher
/// is installed twice, as the app and as the agent (setup_sbs.root_images).
pub const RootImage = struct { root_name: []const u8, payload_name: []const u8 };
pub const root_images = [_]RootImage{
    .{ .root_name = "ghoztty.exe", .payload_name = payload_launcher_gui },
    .{ .root_name = "ghoztty-agent.exe", .payload_name = payload_launcher_gui },
    .{ .root_name = "ghoztty.com", .payload_name = payload_launcher_console },
    .{ .root_name = "uninstall.exe", .payload_name = payload_uninstaller },
};

/// `<root>\app-<v>\<name>`: where an unpacked release keeps `name`, e.g.
/// `payloadImagePath(buf, root, "1.2.3", payload_launcher_gui)`.
pub fn payloadImagePath(buf: []u8, root: []const u8, version: []const u8, name: []const u8) ![]const u8 {
    return std.fmt.bufPrint(buf, "{s}\\{s}{s}\\{s}", .{
        std.mem.trimRight(u8, root, "\\/"), layout.app_dir_prefix, version, name,
    });
}

// =============================================================================
// The OS half
// =============================================================================

pub const ApplyError = error{
    BadVersion,
    NoPayload,
    IncompletePayload,
    ForcedFailure,
} || anyerror;

pub const Outcome = enum {
    /// Extracted, promoted, flipped.
    installed,
    /// `app-<v>` was already complete; only `current.json` was written.
    reflipped,
};

pub const Options = struct {
    /// How long a step another program refuses is retried.
    wait: held_file.Wait = .{},
    /// Filled with who was holding the files when the result is
    /// `UpdateFilesHeld`.
    holder: ?*held_file.Holder = null,
};

/// `applyWith` the default options.
pub fn apply(alloc: Allocator, root: []const u8, zip: []const u8, version: []const u8) ApplyError!Outcome {
    return applyWith(alloc, root, zip, version, .{});
}

/// Install `zip` as `app-<version>` under `root` and make it current. See the
/// file comment for the order and what each failure leaves behind.
pub fn applyWith(alloc: Allocator, root: []const u8, zip: []const u8, version: []const u8, options: Options) ApplyError!Outcome {
    if (layout.parseVersion(version) == null) return error.BadVersion;

    var arena_state = std.heap.ArenaAllocator.init(alloc);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var opts = options;
    if (forcedWaitMs(arena)) |ms| opts.wait.total_ms = ms;

    var root_dir = try std.fs.cwd().openDir(root, .{});
    defer root_dir.close();

    var name_buf: [layout.max_version_len + 32]u8 = undefined;
    const app_name = try arena.dupe(u8, try appDirName(&name_buf, version));
    const partial_name = try arena.dupe(u8, try partialDirName(&name_buf, version));

    // 1. Already there and complete: a re-apply only flips.
    if (hasAllImages(root_dir, app_name)) {
        log.info("sbs apply: {s} already complete; flipping only", .{app_name});
        try flip(arena, root_dir, version, opts);
        return .reflipped;
    }
    // An incomplete app-<v> was not made by `apply` (step 4 renames only a
    // complete payload); clear it so the rename below has somewhere to land.
    try step(arena, "clearing an incomplete version", app_name, opts, held_file.DeleteTree{ .dir = root_dir, .path = app_name });

    // 2. Extract, into a name the launcher cannot see - unless an earlier try
    //    left the whole payload there (`ready_file`).
    if (readyPayload(arena, root_dir, partial_name, zip)) |common_root| {
        log.info("sbs apply: {s} is already unpacked; going straight to the rename", .{partial_name});
        try promoteRooted(arena, root_dir, partial_name, common_root, app_name, zip, opts);
        try flip(arena, root_dir, version, opts);
        dropOldPartials(root, version);
        log.warn("sbs apply: installed {s} and made it current", .{app_name});
        return .installed;
    }
    try step(arena, "clearing an earlier unpack", partial_name, opts, held_file.DeleteTree{ .dir = root_dir, .path = partial_name });
    root_dir.makeDir(partial_name) catch |err| {
        log.err("sbs apply: {s} could not be created in {s}: {}", .{ partial_name, root, err });
        return if (err == error.AccessDenied) error.InstallFolderRefused else err;
    };
    var partial_dir = try root_dir.openDir(partial_name, .{});
    var partial_open = true;
    defer if (partial_open) partial_dir.close();

    const common_root = extract(arena, zip, partial_dir) catch |err| {
        log.err("sbs apply: extracting {s} failed: {}; current.json untouched", .{ zip, err });
        return err;
    };

    // 3. Find the payload and check it is whole.
    const rooted_has_exe = common_root.len > 0 and fileNonEmpty(partial_dir, common_root, "ghoztty.exe");
    const top_has_exe = fileNonEmpty(partial_dir, "", "ghoztty.exe");
    const at = pickPayload(common_root, rooted_has_exe, top_has_exe) orelse {
        log.err("sbs apply: {s} holds no ghoztty.exe at its top or under '{s}'", .{ zip, common_root });
        return error.NoPayload;
    };
    const payload_rel = switch (at) {
        .rooted => common_root,
        .top => "",
    };
    for (required_images) |img| {
        if (!fileNonEmpty(partial_dir, payload_rel, img)) {
            log.err("sbs apply: the payload is missing {s}; refusing it", .{img});
            return error.IncompletePayload;
        }
    }
    partial_dir.close();
    partial_open = false;

    // 4. Promote with one rename.
    switch (at) {
        .top => try step(arena, promote_step, partial_name, opts, held_file.Rename{ .dir = root_dir, .from = partial_name, .to = app_name }),
        .rooted => try promoteRooted(arena, root_dir, partial_name, common_root, app_name, zip, opts),
    }

    // 5. Flip.
    try flip(arena, root_dir, version, opts);
    dropOldPartials(root, version);
    log.warn("sbs apply: installed {s} and made it current", .{app_name});
    return .installed;
}

/// Whether `name` is the unpack of a version older than `installed`: an update
/// that never landed and now never will.
pub fn isOldPartial(name: []const u8, installed: []const u8) bool {
    if (!std.ascii.endsWithIgnoreCase(name, partial_suffix)) return false;
    const v = layout.appDirVersion(name[0 .. name.len - partial_suffix.len]) orelse return false;
    return layout.order(layout.parseVersion(v) orelse return false, layout.parseVersion(installed) orelse return false) == .lt;
}

/// Remove them, best-effort.
fn dropOldPartials(root: []const u8, installed: []const u8) void {
    var dir = std.fs.cwd().openDir(root, .{ .iterate = true }) catch return;
    defer dir.close();
    var it = dir.iterate();
    while (it.next() catch return) |e| {
        if (e.kind != .directory or !isOldPartial(e.name, installed)) continue;
        dir.deleteTree(e.name) catch |err| {
            log.info("sbs apply: the old {s} could not be removed: {}", .{ e.name, err });
            continue;
        };
        log.info("sbs apply: removed the old {s}", .{e.name});
    }
}

const promote_step = "putting the new version in place";

/// One file operation under the root, retried while a program has `path` (or
/// anything in it) open. Still refused at the end: logged with who holds it,
/// and `UpdateFilesHeld`.
fn step(arena: Allocator, what: []const u8, path: []const u8, opts: Options, op: anytype) !void {
    const root_dir: std.fs.Dir = op.dir;
    held_file.retry(what, opts.wait, op) catch |err| {
        if (!held_file.isRefusal(err)) {
            log.err("sbs apply: {s} failed on {s}: {}", .{ what, path, err });
            return err;
        }
        held_file.giveUp(arena, what, root_dir, path, err, opts.holder);
        return error.UpdateFilesHeld;
    };
}

/// Step 4 for a payload under the ZIP's own top folder: rename it out, and
/// drop the emptied extraction folder. Refused to the end, the payload stays
/// for the next try.
fn promoteRooted(arena: Allocator, root_dir: std.fs.Dir, partial_name: []const u8, common_root: []const u8, app_name: []const u8, zip: []const u8, opts: Options) !void {
    const from = try std.fs.path.join(arena, &.{ partial_name, common_root });
    step(arena, promote_step, from, opts, held_file.Rename{ .dir = root_dir, .from = from, .to = app_name }) catch |err| {
        if (err == error.UpdateFilesHeld) keepPayload(arena, root_dir, partial_name, common_root, zip);
        return err;
    };
    root_dir.deleteTree(partial_name) catch |err|
        log.warn("sbs apply: the emptied {s} was not removed: {}", .{ partial_name, err });
}

/// What `ready_file` holds: the ZIP's size and write time, then the payload's
/// folder. Another download of the same version never matches by accident.
pub fn readyBytes(buf: []u8, size: u64, mtime: i128, common_root: []const u8) ![]const u8 {
    return std.fmt.bufPrint(buf, "{d} {d} {s}\n", .{ size, mtime, common_root });
}

/// The payload folder a `ready_file` names, or null unless it was written for
/// exactly this ZIP and names one plain folder.
pub fn parseReady(bytes: []const u8, size: u64, mtime: i128) ?[]const u8 {
    var it = std.mem.splitScalar(u8, std.mem.trimRight(u8, bytes, "\r\n"), ' ');
    const got_size = std.fmt.parseUnsigned(u64, it.next() orelse return null, 10) catch return null;
    const got_mtime = std.fmt.parseInt(i128, it.next() orelse return null, 10) catch return null;
    if (got_size != size or got_mtime != mtime) return null;
    const folder = it.rest();
    if (folder.len == 0 or std.mem.eql(u8, folder, ".") or std.mem.eql(u8, folder, "..")) return null;
    if (std.mem.indexOfAny(u8, folder, "\\/:\r\n") != null) return null;
    return folder;
}

fn keepPayload(arena: Allocator, root_dir: std.fs.Dir, partial_name: []const u8, common_root: []const u8, zip: []const u8) void {
    keepPayloadErr(arena, root_dir, partial_name, common_root, zip) catch |err|
        log.warn("sbs apply: the unpacked payload could not be kept for the next try: {}", .{err});
}

fn keepPayloadErr(arena: Allocator, root_dir: std.fs.Dir, partial_name: []const u8, common_root: []const u8, zip: []const u8) !void {
    const st = try std.fs.cwd().statFile(zip);
    var buf: [std.fs.max_path_bytes + 96]u8 = undefined;
    const path = try std.fs.path.join(arena, &.{ partial_name, ready_file });
    try root_dir.writeFile(.{ .sub_path = path, .data = try readyBytes(&buf, st.size, st.mtime, common_root) });
    log.info("sbs apply: {s} is whole and stays for the next try", .{partial_name});
}

/// The payload folder inside `partial_name` when an earlier try unpacked this
/// very ZIP there in full and every image is still present.
fn readyPayload(arena: Allocator, root_dir: std.fs.Dir, partial_name: []const u8, zip: []const u8) ?[]const u8 {
    var partial_dir = root_dir.openDir(partial_name, .{}) catch return null;
    defer partial_dir.close();
    const bytes = partial_dir.readFileAlloc(arena, ready_file, 4096) catch return null;
    const st = std.fs.cwd().statFile(zip) catch return null;
    const folder = parseReady(bytes, st.size, st.mtime) orelse return null;
    return if (hasAllImages(partial_dir, folder)) folder else null;
}

/// Write `current.json` atomically: temp file, flushed, then one
/// `MoveFileEx(REPLACE_EXISTING | WRITE_THROUGH)` over the old file.
fn flip(arena: Allocator, root_dir: std.fs.Dir, version: []const u8, opts: Options) !void {
    const previous: ?[]const u8 = blk: {
        const bytes = root_dir.readFileAlloc(arena, layout.current_file, layout.max_current_bytes + 1) catch break :blk null;
        break :blk previousFor(arena, bytes, version);
    };

    var body_buf: [2 * layout.max_version_len + 48]u8 = undefined;
    const body = try currentJson(&body_buf, version, previous);

    var tmp_buf: [64]u8 = undefined;
    const pid: u32 = if (comptime builtin.os.tag == .windows) std.os.windows.GetCurrentProcessId() else 0;
    const tmp_name = try std.fmt.bufPrint(&tmp_buf, "{s}.tmp-{d}", .{ layout.current_file, pid });
    {
        const f = try root_dir.createFile(tmp_name, .{ .truncate = true });
        defer f.close();
        try f.writeAll(body);
        try f.sync();
    }
    errdefer root_dir.deleteFile(tmp_name) catch {};

    if (comptime builtin.os.tag == .windows) {
        try step(arena, "making the new version current", layout.current_file, opts, held_file.MoveImage{
            .dir = root_dir,
            .from = tmp_name,
            .to = layout.current_file,
            .opts = .{ .replace = true, .write_through = true },
        });
    } else {
        try root_dir.rename(tmp_name, layout.current_file);
    }
    log.info("sbs apply: current.json -> {s} (previous {s})", .{ version, previous orelse "none" });
}

/// Extract every entry of `zip_path` into `dest` and return the ZIP's common
/// top-level folder ("" when the entries do not share one).
fn extract(arena: Allocator, zip_path: []const u8, dest: std.fs.Dir) ![]const u8 {
    const file = try std.fs.cwd().openFile(zip_path, .{});
    defer file.close();
    var read_buf: [64 * 1024]u8 = undefined;
    var fr = file.reader(&read_buf);

    var diag: std.zip.Diagnostics = .{ .allocator = arena };
    const options: std.zip.ExtractOptions = .{ .allow_backslashes = true, .diagnostics = &diag };

    const fail_after = forcedFailAfter(arena);
    var iter = try std.zip.Iterator.init(&fr);
    var filename_buf: [std.fs.max_path_bytes]u8 = undefined;
    var n: usize = 0;
    while (try iter.next()) |entry| : (n += 1) {
        if (fail_after) |limit| if (n >= limit) {
            log.warn("sbs apply: {s}={d}; failing the extract after {d} entries", .{ fail_after_seam_var, limit, n });
            return error.ForcedFailure;
        };
        try entry.extract(&fr, options, &filename_buf, dest);
        try diag.nextFilename(filename_buf[0..entry.filename_len]);
    }
    if (n == 0) return error.NoPayload;
    return diag.root_dir;
}

fn forcedFailAfter(arena: Allocator) ?usize {
    if (comptime builtin.mode != .Debug) return null;
    const raw = std.process.getEnvVarOwned(arena, fail_after_seam_var) catch return null;
    return std.fmt.parseUnsigned(usize, std.mem.trim(u8, raw, " \t\r\n"), 10) catch null;
}

fn forcedWaitMs(arena: Allocator) ?u64 {
    if (comptime builtin.mode != .Debug) return null;
    const raw = std.process.getEnvVarOwned(arena, wait_seam_var) catch return null;
    return std.fmt.parseUnsigned(u64, std.mem.trim(u8, raw, " \t\r\n"), 10) catch null;
}

fn fileNonEmpty(dir: std.fs.Dir, sub: []const u8, name: []const u8) bool {
    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const path = if (sub.len == 0) name else std.fmt.bufPrint(&path_buf, "{s}\\{s}", .{ sub, name }) catch return false;
    const st = dir.statFile(path) catch return false;
    return st.kind == .file and st.size > 0;
}

fn hasAllImages(root_dir: std.fs.Dir, app_name: []const u8) bool {
    for (required_images) |img| {
        if (!fileNonEmpty(root_dir, app_name, img)) return false;
    }
    return true;
}

/// Called from `main` before anything else exists (beside the msiexec
/// applier's `runFromEnv`). Null for a normal start. DEBUG-ONLY until T4118's
/// app wiring defines the shipping entry: a release build never honours it.
pub fn runFromEnv(alloc: Allocator) ?u8 {
    if (comptime builtin.os.tag != .windows) return null;
    if (comptime builtin.mode != .Debug) return null;

    const raw = std.process.getEnvVarOwned(alloc, env_var) catch return null;
    defer alloc.free(raw);
    if (raw.len == 0) return null;

    const stderr = std.fs.File.stderr();
    const spec = parseSpec(raw) orelse {
        stderr.writeAll("SBS APPLY MALFORMED\n") catch {};
        return 2;
    };
    var holder: held_file.Holder = .{};
    const outcome = applyWith(alloc, spec.root, spec.zip, spec.version, .{ .holder = &holder }) catch |err| {
        var buf: [256]u8 = undefined;
        const line = std.fmt.bufPrint(&buf, "SBS APPLY FAILED {s} holder='{s}'\n", .{ @errorName(err), holder.name() }) catch "SBS APPLY FAILED\n";
        stderr.writeAll(line) catch {};
        return 1;
    };
    var buf: [128]u8 = undefined;
    const line = std.fmt.bufPrint(&buf, "SBS APPLY OK {s} {s}\n", .{ @tagName(outcome), spec.version }) catch "SBS APPLY OK\n";
    stderr.writeAll(line) catch {};
    return 0;
}

// ---------------------------------------------------------------------------

const testing = std.testing;

test "parseSpec: the three parts, trimmed, with a version the layout accepts" {
    const s = parseSpec("C:\\Users\\x\\Programs\\Ghoztty|C:\\t\\Ghoztty-portable-1.57.14-x64.zip| 1.57.14 ").?;
    try testing.expectEqualStrings("C:\\Users\\x\\Programs\\Ghoztty", s.root);
    try testing.expectEqualStrings("C:\\t\\Ghoztty-portable-1.57.14-x64.zip", s.zip);
    try testing.expectEqualStrings("1.57.14", s.version);

    for ([_][]const u8{
        "",
        "C:\\r|C:\\z.zip",
        "|C:\\z.zip|1.0.0",
        "C:\\r||1.0.0",
        "C:\\r|C:\\z.zip|..\\evil",
        "C:\\r|C:\\z.zip|1.0.0|extra",
    }) |bad| {
        if (parseSpec(bad) != null) {
            std.debug.print("accepted: '{s}'\n", .{bad});
            return error.TestUnexpectedResult;
        }
    }
}

test "folder names: the partial name is never a version folder" {
    var buf: [128]u8 = undefined;
    try testing.expectEqualStrings("app-1.57.14", try appDirName(&buf, "1.57.14"));
    const p = try partialDirName(&buf, "1.57.14");
    try testing.expectEqualStrings("app-1.57.14.partial", p);
    try testing.expect(layout.appDirVersion(p) == null);
}

test "currentJson: what the launcher parses back, with previous for rollback" {
    const a = testing.allocator;
    var buf: [256]u8 = undefined;

    const first = try currentJson(&buf, "1.57.14", null);
    try testing.expectEqualStrings("{\"version\":\"1.57.14\"}\n", first);
    const v1 = layout.parseCurrent(a, first).?;
    defer a.free(v1);
    try testing.expectEqualStrings("1.57.14", v1);

    const next = try currentJson(&buf, "1.57.15", "1.57.14");
    try testing.expectEqualStrings("{\"version\":\"1.57.15\",\"previous\":\"1.57.14\"}\n", next);
    const v2 = layout.parseCurrent(a, next).?;
    defer a.free(v2);
    try testing.expectEqualStrings("1.57.15", v2);

    // A re-flip to the same version does not name itself as previous.
    try testing.expectEqualStrings("{\"version\":\"1.57.15\"}\n", try currentJson(&buf, "1.57.15", "1.57.15"));
}

test "previousFor: the old version, or the old previous on a re-apply" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    try testing.expectEqualStrings("1.0.0", previousFor(a, "{\"version\":\"1.0.0\"}", "1.0.1").?);
    try testing.expectEqualStrings("1.0.0", previousFor(a, "{\"version\":\"1.0.1\",\"previous\":\"1.0.0\"}", "1.0.1").?);
    try testing.expect(previousFor(a, "{\"version\":\"1.0.1\"}", "1.0.1") == null);
    try testing.expect(previousFor(a, "{\"version\":\"1.0.1\",\"previous\":\"..\\\\x\"}", "1.0.1") == null);
    try testing.expect(previousFor(a, "garbage", "1.0.1") == null);
}

test "pickPayload: the portable ZIP's root, a flat ZIP, and neither" {
    try testing.expectEqual(PayloadAt.rooted, pickPayload("Ghoztty", true, false).?);
    try testing.expectEqual(PayloadAt.top, pickPayload("", false, true).?);
    // A common root that does not hold the app (e.g. every entry under share/)
    // falls back to the top.
    try testing.expectEqual(PayloadAt.top, pickPayload("share", false, true).?);
    try testing.expect(pickPayload("Ghoztty", false, false) == null);
    try testing.expect(pickPayload("", false, false) == null);
}

test "runningFrom: only an exe inside app-<v> is a side-by-side install" {
    const r = runningFrom("C:\\Users\\x\\AppData\\Local\\Programs\\Ghoztty\\app-1.57.14\\ghoztty.exe").?;
    try testing.expectEqualStrings("C:\\Users\\x\\AppData\\Local\\Programs\\Ghoztty", r.root);
    try testing.expectEqualStrings("1.57.14", r.version);

    try testing.expect(runningFrom("C:\\Users\\x\\AppData\\Local\\Programs\\Ghoztty\\ghoztty.exe") == null);
    try testing.expect(runningFrom("D:\\git\\ghoztty\\zig-out\\bin\\ghoztty.exe") == null);
    try testing.expect(runningFrom("C:\\G\\app-1.57.14.partial\\ghoztty.exe") == null);
    try testing.expect(runningFrom("ghoztty.exe") == null);
}

test "decideMode: sbs for a side-by-side install, migrate for an MSI product, portable for an unpack, msi on request" {
    try testing.expectEqual(Mode.sbs, decideMode(true, false, false, null));
    try testing.expectEqual(Mode.sbs, decideMode(true, false, false, "sbs"));
    try testing.expectEqual(Mode.sbs, decideMode(true, false, false, "garbage"));
    try testing.expectEqual(Mode.msi, decideMode(true, false, false, " MSI\r\n"));
    // A side-by-side copy is never migrated, whatever the registration says.
    try testing.expectEqual(Mode.sbs, decideMode(true, true, false, null));
    try testing.expectEqual(Mode.sbs, decideMode(true, false, true, null));
    // The exe of a registered MSI product migrates (T4165) unless msi is asked for.
    try testing.expectEqual(Mode.migrate, decideMode(false, true, false, null));
    try testing.expectEqual(Mode.migrate, decideMode(false, true, false, "sbs"));
    try testing.expectEqual(Mode.msi, decideMode(false, true, false, "msi"));
    // A registered product wins over looking portable: its folder is the MSI's.
    try testing.expectEqual(Mode.migrate, decideMode(false, true, true, null));
    // A portable unpack converts its own folder (T3403) unless msi is asked for.
    try testing.expectEqual(Mode.portable, decideMode(false, false, true, null));
    try testing.expectEqual(Mode.portable, decideMode(false, false, true, "sbs"));
    try testing.expectEqual(Mode.msi, decideMode(false, false, true, "msi"));
    // Build output: no layout, no product, not portable - msiexec, whatever is asked.
    try testing.expectEqual(Mode.msi, decideMode(false, false, false, null));
    try testing.expectEqual(Mode.msi, decideMode(false, false, false, "sbs"));
    try testing.expect(Mode.sbs.takesZip() and Mode.migrate.takesZip() and Mode.portable.takesZip() and !Mode.msi.takesZip());
}

test "findZipAsset: the portable ZIP of THIS release, with its digest, in any field order" {
    const a = testing.allocator;
    const feed =
        \\[{"tag_name":"win-v1.57.27","assets":[
        \\  {"browser_download_url":"https://x/releases/download/win-v1.57.27/Ghoztty-symbols-1.57.27-x64.zip","digest":"sha256:00"},
        \\  {"digest":"sha256:abcd","name":"Ghoztty-portable-1.57.27-x64.zip","uploader":{"login":"x"},
        \\   "browser_download_url":"https://x/releases/download/win-v1.57.27/Ghoztty-portable-1.57.27-x64.zip"},
        \\  {"browser_download_url":"https://x/releases/download/win-v1.57.27/Ghoztty-1.57.27-x64.msi"}]},
        \\ {"tag_name":"win-v1.57.26","assets":[
        \\  {"browser_download_url":"https://x/releases/download/win-v1.57.26/Ghoztty-portable-1.57.26-x64.zip","digest":"sha256:ef"}]}]
    ;
    var hit = findZipAsset(a, feed, "1.57.27").?;
    defer hit.deinit(a);
    try testing.expectEqualStrings("https://x/releases/download/win-v1.57.27/Ghoztty-portable-1.57.27-x64.zip", hit.url);
    try testing.expectEqualStrings("sha256:abcd", hit.digest.?);

    var older = findZipAsset(a, feed, "1.57.26").?;
    defer older.deinit(a);
    try testing.expectEqualStrings("sha256:ef", older.digest.?);

    // No digest published: found, and `checkZip` is what refuses it.
    var bare = findZipAsset(a,
        \\[{"tag_name":"win-v2.0.0","assets":[{"browser_download_url":"https://x/download/win-v2.0.0/Ghoztty-portable-2.0.0-x64.zip"}]}]
    , "2.0.0").?;
    defer bare.deinit(a);
    try testing.expect(bare.digest == null);

    // A URL under ANOTHER release's tag, a version with no ZIP, a body that is
    // not a releases list.
    try testing.expect(findZipAsset(a,
        \\[{"tag_name":"win-v3.0.0","assets":[{"browser_download_url":"https://x/download/win-v2.9.9/Ghoztty-portable-3.0.0-x64.zip"}]}]
    , "3.0.0") == null);
    try testing.expect(findZipAsset(a, feed, "9.9.9") == null);
    try testing.expect(findZipAsset(a, "{\"message\":\"API rate limit exceeded\"}", "1.57.27") == null);
}

test "parseSha256Digest: sha256 and 64 hex digits, nothing else" {
    const d = parseSha256Digest("sha256:" ++ "ab" ** 32).?;
    try testing.expectEqual(@as(u8, 0xab), d[0]);
    try testing.expect(parseSha256Digest("SHA256:" ++ "AB" ** 32) != null);
    try testing.expect(parseSha256Digest("sha512:" ++ "ab" ** 32) == null);
    try testing.expect(parseSha256Digest("sha256:" ++ "ab" ** 31) == null);
    try testing.expect(parseSha256Digest("sha256:" ++ "zz" ** 32) == null);
    try testing.expect(parseSha256Digest("") == null);
}

test "checkZip: a ZIP whose hash matches the published digest, and every refusal" {
    const body = "PK\x03\x04" ++ "\x00" ** 60;
    var sum: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(body, &sum, .{});
    const hex = std.fmt.bytesToHex(sum, .lower);
    const digest = "sha256:" ++ hex;

    try checkZip(body, digest);
    try testing.expectError(error.NoDigest, checkZip(body, null));
    try testing.expectError(error.BadDigest, checkZip(body, "md5:abc"));
    try testing.expectError(error.DigestMismatch, checkZip(body, "sha256:" ++ "00" ** 32));
    try testing.expectError(error.NotAZip, checkZip("<html>rate limited</html>" ++ " " ** 40, digest));
}

test "launcherPath: the root launcher, with or without a trailing separator" {
    var buf: [128]u8 = undefined;
    try testing.expectEqualStrings("C:\\G\\ghoztty.exe", try launcherPath(&buf, "C:\\G"));
    try testing.expectEqualStrings("C:\\G\\ghoztty.exe", try launcherPath(&buf, "C:\\G\\"));
}

test "payloadImagePath: a root image's source inside app-<v>" {
    var buf: [128]u8 = undefined;
    try testing.expectEqualStrings(
        "C:\\G\\app-1.57.30\\ghoztty-launcher.exe",
        try payloadImagePath(&buf, "C:\\G\\", "1.57.30", payload_launcher_gui),
    );
    try testing.expectEqualStrings(
        "C:\\G\\app-1.2.3\\ghoztty-uninstall.exe",
        try payloadImagePath(&buf, "C:\\G", "1.2.3", payload_uninstaller),
    );
    var small: [8]u8 = undefined;
    try testing.expectError(error.NoSpaceLeft, payloadImagePath(&small, "C:\\G", "1.2.3", payload_launcher_gui));
}

test "root_images: each root file once, from a payload image that is not an app image" {
    for (root_images, 0..) |a, i| {
        for (root_images[i + 1 ..]) |b| try testing.expect(!std.ascii.eqlIgnoreCase(a.root_name, b.root_name));
        // A launcher copied from the app's own ghoztty.exe would make the root
        // start the app directly, pinned to one version.
        for (required_images) |app| try testing.expect(!std.ascii.eqlIgnoreCase(a.payload_name, app));
    }
}

test "isOldPartial: only the unpack of an older version" {
    try testing.expect(isOldPartial("app-1.0.1.partial", "1.0.2"));
    try testing.expect(!isOldPartial("app-1.0.2.partial", "1.0.2"));
    try testing.expect(!isOldPartial("app-1.0.3.partial", "1.0.2"));
    for ([_][]const u8{ "app-1.0.1", "app-.partial", "share.partial", ".partial", "app-..\\x.partial" }) |n|
        try testing.expect(!isOldPartial(n, "1.0.2"));
}

test "parseReady: only for the same ZIP, and only a plain folder name" {
    var buf: [256]u8 = undefined;
    const b = try readyBytes(&buf, 1234, -5, "My Ghoztty");
    try testing.expectEqualStrings("My Ghoztty", parseReady(b, 1234, -5).?);
    try testing.expect(parseReady(b, 1235, -5) == null);
    try testing.expect(parseReady(b, 1234, 5) == null);
    for ([_][]const u8{ "", "1234", "1234 -5", "1234 -5 ", "1234 -5 ..", "1234 -5 a\\b", "1234 -5 a/b", "1234 -5 C:x", "x -5 G" }) |bad|
        try testing.expect(parseReady(bad, 1234, -5) == null);
}

test "T4704: a kept payload is promoted without the ZIP being unpacked again; a held one is kept" {
    if (builtin.os.tag != .windows) return error.SkipZigTest;
    var tmp = testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try tmp.dir.makePath("app-1.0.1.partial\\Ghoztty");
    for (required_images) |img| {
        var b: [96]u8 = undefined;
        try tmp.dir.writeFile(.{ .sub_path = try std.fmt.bufPrint(&b, "app-1.0.1.partial\\Ghoztty\\{s}", .{img}), .data = "MZ" });
    }
    const old = "{\"version\":\"1.0.0\"}";
    try tmp.dir.writeFile(.{ .sub_path = "current.json", .data = old });
    // Not a ZIP: any attempt to unpack it fails, so success proves it was not.
    try tmp.dir.writeFile(.{ .sub_path = "p.zip", .data = "not a zip" });
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const root = try tmp.dir.realpathAlloc(arena, ".");
    const zip = try tmp.dir.realpathAlloc(arena, "p.zip");
    try keepPayloadErr(arena, tmp.dir, "app-1.0.1.partial", "Ghoztty", zip);

    var holder: held_file.Holder = .{};
    {
        const reader = try tmp.dir.openFile("app-1.0.1.partial\\Ghoztty\\ghoztty.exe", .{});
        defer reader.close();
        try testing.expectError(error.UpdateFilesHeld, applyWith(arena, root, zip, "1.0.1", .{ .wait = .{ .total_ms = 2, .step_ms = 1 }, .holder = &holder }));
    }
    try testing.expectEqualStrings("Ghoztty itself", holder.name());
    try testing.expectEqualStrings(old, try tmp.dir.readFileAlloc(arena, "current.json", 4096));
    try testing.expectError(error.FileNotFound, tmp.dir.access("app-1.0.1", .{}));

    try testing.expectEqual(Outcome.installed, try apply(arena, root, zip, "1.0.1"));
    try testing.expectEqualStrings("{\"version\":\"1.0.1\",\"previous\":\"1.0.0\"}\n", try tmp.dir.readFileAlloc(arena, "current.json", 4096));
    try testing.expectError(error.FileNotFound, tmp.dir.access("app-1.0.1.partial", .{}));
}

test "apply: a complete app-<v> is only re-flipped, atomically, naming previous" {
    if (builtin.os.tag != .windows) return error.SkipZigTest;
    // The extract path needs a real ZIP, which zig 0.15.2 cannot write
    // (its deflate compressor is a stub); the acceptance script builds one
    // with .NET and drives `apply` end to end. Here: the reflip path on a
    // hand-made complete folder, and the flip's file contents.
    var tmp = testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try tmp.dir.makePath("app-1.0.1");
    var path_buf: [64]u8 = undefined;
    for (required_images) |img| {
        const f = try tmp.dir.createFile(try std.fmt.bufPrint(&path_buf, "app-1.0.1\\{s}", .{img}), .{});
        defer f.close();
        try f.writeAll("MZ");
    }
    try tmp.dir.writeFile(.{ .sub_path = "current.json", .data = "{\"version\":\"1.0.0\"}" });

    const root = try tmp.dir.realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(root);
    const outcome = try apply(testing.allocator, root, "C:\\does-not-matter.zip", "1.0.1");
    try testing.expectEqual(Outcome.reflipped, outcome);

    const bytes = try tmp.dir.readFileAlloc(testing.allocator, "current.json", 4096);
    defer testing.allocator.free(bytes);
    try testing.expectEqualStrings("{\"version\":\"1.0.1\",\"previous\":\"1.0.0\"}\n", bytes);
    // No temp file is left beside it.
    var it = tmp.dir.iterate();
    while (try it.next()) |e| try testing.expect(!std.mem.startsWith(u8, e.name, "current.json.tmp"));
}
