//! Pure logic for APPLYING a Windows update (T1178): which asset to fetch,
//! whether what came back is really an MSI, what msiexec is asked to do, and
//! how the applier process is told what to do. No OS calls, so the tests run
//! in every app-runtime lane (the `update_check.zig` pattern next door). The
//! WinINet download, the process choreography and the UI live in
//! `update_install.zig` and `App.zig`.
//!
//! Why any of this exists: `update_check.zig` could tell the user a newer
//! `win-v*` release existed, and then the only way to get it was
//! `scripts\upgrade-ghoztty-windows.ps1` and a handful of manual steps. The
//! Mac build updates itself; the user asked for the same here ("no more weird
//! scripts for upgrading this one", 2026-08-30).
//!
//! The two shapes worth reading before editing:
//!
//! - **The asset is found by URL, not by position.** GitHub's releases list
//!   nests assets inside their release object, so the obvious scan is "find
//!   the win-v tag, then take the next `browser_download_url`". That is a
//!   guess about field ORDER inside a JSON object, which no JSON producer
//!   promises. Instead every `browser_download_url` in the document is
//!   considered and one is accepted only if it is an `.msi` published under
//!   `/download/win-v<version>/` — self-validating, order-independent, and
//!   incapable of handing back an asset that belongs to a different release.
//! - **An in-use exe is renamed, never deleted.** Windows refuses to delete or
//!   overwrite a running image, but it will happily RENAME one — the handle
//!   follows the file. Per-session PTY holders (`ghoztty-agent.exe
//!   --pty-host`) outlive the agent BY DESIGN (docs/claude/sessions.md), so an
//!   update that waited for them would either never run or would kill the
//!   user's shells to install itself. `sidelineName` is how the installer
//!   clears INSTALLDIR for msiexec while those holders keep running out of the
//!   file they already opened.

const std = @import("std");

/// The `.msi` asset the Windows release workflow publishes is always
/// `Ghoztty-<version>-x64.msi` (see .github/workflows/release-windows.yml).
/// Only the extension is matched when picking the asset — the name is used
/// for the staged copy, so a rename upstream cannot make the update
/// undiscoverable.
pub const msi_extension = ".msi";

/// The JSON needle for a release asset's download URL. GitHub's API emits
/// compact JSON with no space after the colon, the same assumption
/// `update_check.zig` has always made about `"tag_name":"`.
const url_needle = "\"browser_download_url\":\"";

/// Find the MSI download URL belonging to the `win-v<version>` release.
/// Returns a slice into `json`, or null when the release has no MSI asset
/// (a build still uploading, or a release that only carries the portable
/// zip) — which is not an error, just nothing to offer.
pub fn findMsiUrl(json: []const u8, version: []const u8) ?[]const u8 {
    // The fragment that proves a URL belongs to THIS release. GitHub asset
    // URLs are .../releases/download/<tag>/<name>.
    var marker_buf: [128]u8 = undefined;
    const marker = std.fmt.bufPrint(&marker_buf, "/download/win-v{s}/", .{version}) catch return null;

    var i: usize = 0;
    while (std.mem.indexOfPos(u8, json, i, url_needle)) |hit| {
        const start = hit + url_needle.len;
        const end = std.mem.indexOfScalarPos(u8, json, start, '"') orelse return null;
        const url = json[start..end];
        i = end + 1;
        if (!std.mem.endsWith(u8, url, msi_extension)) continue;
        if (std.mem.indexOf(u8, url, marker) == null) continue;
        return url;
    }
    return null;
}

/// The file name to stage a download under, derived from the URL's last
/// path segment. Falls back to a version-derived name for a URL that ends
/// in a separator or is otherwise nameless, so a staged file always has a
/// name a human can recognise on disk.
pub fn stagedName(buf: []u8, url: []const u8, version: []const u8) ![]const u8 {
    if (std.mem.lastIndexOfScalar(u8, url, '/')) |slash| {
        const name = url[slash + 1 ..];
        if (name.len > 0 and std.mem.endsWith(u8, name, msi_extension) and !unsafeName(name)) {
            return std.fmt.bufPrint(buf, "{s}", .{name});
        }
    }
    return std.fmt.bufPrint(buf, "Ghoztty-{s}-x64.msi", .{version});
}

/// `stagedName` for the side-by-side update's portable ZIP (T4155).
pub fn stagedZipName(buf: []u8, url: []const u8, version: []const u8) ![]const u8 {
    if (std.mem.lastIndexOfScalar(u8, url, '/')) |slash| {
        const name = url[slash + 1 ..];
        if (name.len > 0 and std.ascii.endsWithIgnoreCase(name, zip_extension) and !unsafeName(name)) {
            return std.fmt.bufPrint(buf, "{s}", .{name});
        }
    }
    return std.fmt.bufPrint(buf, "Ghoztty-portable-{s}-x64.zip", .{version});
}

pub const zip_extension = ".zip";

/// Whether a staged path is a side-by-side ZIP rather than an MSI.
pub fn isStagedZip(path: []const u8) bool {
    return std.ascii.endsWithIgnoreCase(path, zip_extension);
}

/// A name taken from a URL becomes a path on disk, so anything that could
/// steer it out of the staging directory disqualifies it: a separator, a
/// drive-letter colon, or a parent-directory hop.
fn unsafeName(name: []const u8) bool {
    if (std.mem.indexOfAny(u8, name, "\\/:") != null) return true;
    if (std.mem.indexOf(u8, name, "..") != null) return true;
    return false;
}

/// The OLE compound-file signature every MSI package starts with
/// (D0 CF 11 E0 A1 B1 1A E1). An HTML error page, a rate-limit JSON body or
/// a truncated transfer all fail this, which is the point: msiexec is never
/// handed something we have not looked at.
const msi_magic = [_]u8{ 0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1 };

/// True if `bytes` begins with the MSI (OLE compound file) signature and is
/// large enough to be a package rather than a stub. The size floor is
/// deliberately far below any real Ghoztty MSI (tens of MB) — it exists to
/// reject a truncated transfer that happens to start correctly, not to
/// second-guess the packager.
pub fn looksLikeMsi(bytes: []const u8) bool {
    if (bytes.len < min_msi_bytes) return false;
    return std.mem.startsWith(u8, bytes, &msi_magic);
}

/// Smallest thing that could plausibly be a package. One OLE sector header
/// plus a little; anything under this is a truncated or empty download.
pub const min_msi_bytes: usize = 4096;

/// Whether a file in the staging directory is a superseded package that a new
/// download may delete (T1934): any `.msi` other than the one just staged.
pub fn isPrunableStaged(name: []const u8, keep: []const u8) bool {
    if (!std.ascii.endsWithIgnoreCase(name, msi_extension) and
        !std.ascii.endsWithIgnoreCase(name, zip_extension)) return false;
    return !std.ascii.eqlIgnoreCase(name, keep);
}

test "stagedZipName and isStagedZip (T4155)" {
    var buf: [128]u8 = undefined;
    try testing.expectEqualStrings(
        "Ghoztty-portable-1.0.1-x64.zip",
        try stagedZipName(&buf, "https://x/download/win-v1.0.1/Ghoztty-portable-1.0.1-x64.zip", "1.0.1"),
    );
    try testing.expectEqualStrings("Ghoztty-portable-1.0.1-x64.zip", try stagedZipName(&buf, "https://x/..%2f/", "1.0.1"));
    try testing.expect(isStagedZip("C:\\u\\Ghoztty-portable-1.0.1-x64.ZIP"));
    try testing.expect(!isStagedZip("C:\\u\\Ghoztty-1.0.1-x64.msi"));
    // A superseded ZIP is pruned like a superseded MSI.
    try testing.expect(isPrunableStaged("Ghoztty-portable-1.0.0-x64.zip", "Ghoztty-portable-1.0.1-x64.zip"));
}

test "isPrunableStaged: superseded packages go, the new one and non-packages stay" {
    try testing.expect(isPrunableStaged("Ghoztty-1.36.37-x64.msi", "Ghoztty-1.39.7-x64.msi"));
    try testing.expect(isPrunableStaged("OLD.MSI", "Ghoztty-1.39.7-x64.msi"));
    try testing.expect(!isPrunableStaged("Ghoztty-1.39.7-x64.msi", "Ghoztty-1.39.7-x64.msi"));
    try testing.expect(!isPrunableStaged("ghoztty-1.39.7-X64.MSI", "Ghoztty-1.39.7-x64.msi"));
    try testing.expect(!isPrunableStaged("ghoztty-updater.exe", "Ghoztty-1.39.7-x64.msi"));
    try testing.expect(!isPrunableStaged("install.log", "Ghoztty-1.39.7-x64.msi"));
}

/// What the app is allowed to do about an available update, derived from the
/// `auto-update` config (shared with macOS: off / check / download).
pub const Policy = enum {
    /// Never check.
    off,
    /// Check and notify; the download only starts if the user asks for it.
    notify,
    /// Check, download in the background, then notify that it is ready.
    download,
};

/// Map the `auto-update` config value (as `@tagName`, or null when unset) to
/// what this platform does about it.
///
/// Unset means `download`, which is what Sparkle defaults to on the Mac and
/// therefore what "like the normal mac ghoztty" means. An unrecognised value
/// is treated as unset rather than as `off`: a config Ghoztty cannot parse
/// must not silently turn updates off.
pub fn policyFromName(name: ?[]const u8) Policy {
    const n = name orelse return .download;
    if (std.mem.eql(u8, n, "off")) return .off;
    if (std.mem.eql(u8, n, "check")) return .notify;
    if (std.mem.eql(u8, n, "download")) return .download;
    return .download;
}

/// The policy once the `GHOZTTY_AUTO_UPDATE` kill switch is applied (T3388).
///
/// `GHOZTTY_AUTO_UPDATE=off` (or `0`) turns every automatic update path off
/// whatever the config says. It exists for test sandboxes: a release build
/// copied into a sandbox `Programs\Ghoztty` reads that folder as the installed
/// release, checks the REAL feed, downloads the real MSI and hands it to
/// msiexec - and msiexec product state is per user, not per LOCALAPPDATA, so
/// on 2026-11-22 a harness reconfigured the user's real install and left it
/// with no agent exe. `Set-GhozttyTestIsolation -ReleaseSandbox` sets it.
///
/// An explicit test feed (`GHOZTTY_UPDATE_URL`, `test_feed`) wins over the
/// switch: a harness that points the updater at its own feed has opted into
/// updates on purpose, and its packages are fixtures rather than the product.
/// Any other value of the switch is ignored, so it can only ever turn updates
/// off - never on.
pub fn policyWithEnv(config_name: ?[]const u8, env_value: ?[]const u8, test_feed: bool) Policy {
    if (!test_feed) {
        if (env_value) |raw| {
            const v = std.mem.trim(u8, raw, " \t\r\n");
            if (std.ascii.eqlIgnoreCase(v, "off") or std.mem.eql(u8, v, "0")) return .off;
        }
    }
    return policyFromName(config_name);
}

/// The msiexec command line that applies a staged package.
///
/// `/i` installs (a major upgrade removes the old product first, keyed on the
/// permanent UpgradeCode in dist/windows-installer/build-msi.sh). `/qb-!`
/// gives a progress bar with no cancel button and no modal at the end — the
/// user already consented in Ghoztty's own dialog, and a dialog nobody is
/// watching would leave the terminal closed until someone clicked it.
/// `/norestart` because a per-user install has no business rebooting the box,
/// and `/l*v` so a failed update leaves something to read.
///
/// The MSI's own launch-on-finish custom action is conditioned on
/// `UILevel > 3` and does not fire at this UI level; the applier relaunches
/// Ghoztty itself, which is the only version that can relaunch the RIGHT
/// install directory after an upgrade moved it.
pub fn msiexecCommandLine(buf: []u8, msi_path: []const u8, log_path: []const u8) ![]const u8 {
    return std.fmt.bufPrint(
        buf,
        "msiexec.exe /i \"{s}\" /qb-! /norestart /l*v \"{s}\"",
        .{ msi_path, log_path },
    );
}

/// Where a running image is renamed to so msiexec can write its replacement.
/// `stamp` is any monotonic-enough number (a timestamp): the name only has to
/// be unique against what is already in the directory, and a leftover from a
/// previous update is swept when nothing holds it any more.
///
/// The suffix, not a different directory, on purpose: `MoveFileW` across
/// volumes copies, and INSTALLDIR may sit on a different volume than the
/// temp directory. A rename inside one directory is atomic and cannot fail
/// for space.
pub fn sidelineName(buf: []u8, exe_path: []const u8, stamp: u64) ![]const u8 {
    return std.fmt.bufPrint(buf, "{s}.old-{d}", .{ exe_path, stamp });
}

/// True if `name` is one of the sidelined images `sidelineName` produces, and
/// therefore a candidate for the sweep on the next launch. Matched on the
/// shape rather than on a list of names, so a file this build never wrote
/// (an older Ghoztty's leftover) is still cleaned up.
pub fn isSidelined(name: []const u8) bool {
    const marker = ".old-";
    const at = std.mem.lastIndexOf(u8, name, marker) orelse return false;
    const digits = name[at + marker.len ..];
    if (digits.len == 0) return false;
    for (digits) |c| if (!std.ascii.isDigit(c)) return false;
    return true;
}

/// The applier copy's file name in the staging directory. `pid` null is the
/// usual name; a pid names the FALLBACK copy `arm` writes when the usual one
/// cannot be replaced (T2321): an applier left over from an earlier failed
/// update is still running out of it, Windows refuses to overwrite a running
/// image, and before this every later Install Update failed with AccessDenied
/// until the box rebooted. A unique name sidesteps the leftover instead of
/// killing it (it may be mid-install), and the launch sweep clears both
/// shapes once nothing runs them.
pub fn applierName(buf: []u8, pid: ?u32) ![]const u8 {
    const p = pid orelse return std.fmt.bufPrint(buf, "ghoztty-updater.exe", .{});
    return std.fmt.bufPrint(buf, "ghoztty-updater-{d}.exe", .{p});
}

/// True if `name` is an applier copy `applierName` produces: the usual
/// `ghoztty-updater.exe` or a `ghoztty-updater-<pid>.exe` fallback (T3429).
/// The launch sweep gives these a background retry, because they are the one
/// staged file that is routinely still held for a moment at launch: the applier
/// relaunches the app and only then exits, and a scanner may open the image
/// once it has.
pub fn isApplierImage(name: []const u8) bool {
    const prefix = "ghoztty-updater";
    const ext = ".exe";
    if (name.len < prefix.len + ext.len) return false;
    if (!std.ascii.startsWithIgnoreCase(name, prefix)) return false;
    if (!std.ascii.endsWithIgnoreCase(name, ext)) return false;
    const mid = name[prefix.len .. name.len - ext.len];
    if (mid.len == 0) return true;
    if (mid[0] != '-' or mid.len == 1) return false;
    for (mid[1..]) |c| if (!std.ascii.isDigit(c)) return false;
    return true;
}

test "isApplierImage: both applier shapes, and nothing else (T3429)" {
    var buf: [64]u8 = undefined;
    try testing.expect(isApplierImage(try applierName(&buf, null)));
    try testing.expect(isApplierImage(try applierName(&buf, 35516)));
    try testing.expect(isApplierImage("GHOZTTY-UPDATER.EXE"));
    try testing.expect(!isApplierImage("ghoztty-updater-.exe"));
    try testing.expect(!isApplierImage("ghoztty-updater-12a.exe"));
    try testing.expect(!isApplierImage("ghoztty-updaterx.exe"));
    try testing.expect(!isApplierImage("ghoztty.exe"));
    try testing.expect(!isApplierImage("Ghoztty-1.39.7-x64.msi"));
    try testing.expect(!isApplierImage("ghoztty-updater.exe.log"));
}

/// How long the applier's failure dialog stays up before it dismisses itself
/// and the applier exits (T2321). Long enough to be read by someone at the
/// machine; short enough that an unseen dialog cannot pin the applier for a
/// day, which is what it did on 2026-10-26.
pub const report_timeout_ms: u32 = 10 * 60 * 1000;

/// Hard cap on how long the applier waits for the app to exit. Far above a
/// normal quit and low enough that an app which hangs forever does not leave
/// an applier resident. The app's own quit deadline (`quit_deadline.budget_ms`,
/// T4147) sits well inside it, so a stuck teardown ends before this runs out.
pub const max_app_wait_ms: i64 = 2 * std.time.ms_per_min;

/// How the applier process is told what to do: `<pid>|<msi>|<exe>`.
/// Same shape and same reasoning as `relaunch_guard.Spec` — neither a Windows
/// path nor a decimal pid can contain `|`, so nothing needs escaping.
pub const Spec = struct {
    /// The app process to wait for. Nothing may touch INSTALLDIR until it is
    /// gone.
    pid: u32,
    /// The staged package to install.
    msi: []const u8,
    /// The binary to relaunch when the install finishes. Resolved before the
    /// app exits, because after the upgrade there is nobody left to ask.
    exe: []const u8,
};

const sep = '|';

pub fn formatSpec(buf: []u8, spec: Spec) ![]const u8 {
    return std.fmt.bufPrint(buf, "{d}{c}{s}{c}{s}", .{
        spec.pid, sep, spec.msi, sep, spec.exe,
    });
}

/// The inverse. Null for anything malformed: an applier that cannot read its
/// own orders must do nothing at all rather than guess a path and hand it to
/// msiexec.
pub fn parseSpec(raw: []const u8) ?Spec {
    const a = std.mem.indexOfScalar(u8, raw, sep) orelse return null;
    const rest = raw[a + 1 ..];
    const b = std.mem.indexOfScalar(u8, rest, sep) orelse return null;

    const pid = std.fmt.parseInt(u32, raw[0..a], 10) catch return null;
    if (pid == 0) return null;
    const msi = rest[0..b];
    const exe = rest[b + 1 ..];
    if (msi.len == 0 or exe.len == 0) return null;
    return .{ .pid = pid, .msi = msi, .exe = exe };
}

/// The largest failure message `describeFailure` composes. A cause sentence, a
/// remedy paragraph and a pointer at the log — anything longer would be a
/// dialog nobody reads.
pub const max_failure_message = 1024;

/// The dialog title an update failure is reported under. A constant so the
/// acceptance script can assert on the same string the app shows (T1206).
pub const failure_title = "Ghoztty could not finish updating";

/// Windows Installer exit codes this build says something specific about.
/// Named rather than inlined because the acceptance script and the unit tests
/// both refer to them, and a bare 1618 in three places is how a wrong number
/// survives.
pub const install_already_running: u32 = 1618; // ERROR_INSTALL_ALREADY_RUNNING
pub const install_user_exit: u32 = 1602; // ERROR_INSTALL_USEREXIT
pub const install_failure: u32 = 1603; // ERROR_INSTALL_FAILURE
pub const install_service_failure: u32 = 1601; // ERROR_INSTALL_SERVICE_FAILURE
pub const install_package_open_failed: u32 = 1619; // ERROR_INSTALL_PACKAGE_OPEN_FAILED
pub const install_package_invalid: u32 = 1620; // ERROR_INSTALL_PACKAGE_INVALID
pub const install_package_rejected: u32 = 1625; // ERROR_INSTALL_PACKAGE_REJECTED
pub const install_product_version: u32 = 1638; // ERROR_PRODUCT_VERSION

/// What went wrong, in one sentence a person would say out loud.
///
/// 1618 is the one this module exists for (T1206): a second installer
/// transaction cannot start while another holds the Windows Installer, and
/// before this the only thing that happened was a window disappearing.
pub fn failureCause(code: u32) []const u8 {
    return switch (code) {
        install_already_running =>
            "Another installation is already running on this PC, so Windows would " ++
            "not let Ghoztty's update start.",
        install_user_exit =>
            "The installation was cancelled before it finished.",
        install_service_failure =>
            "The Windows Installer service could not be started.",
        install_package_open_failed, install_package_invalid =>
            "The downloaded update package could not be opened — it looks damaged " ++
            "or incomplete.",
        install_package_rejected =>
            "Windows refused the update package because of a policy on this PC.",
        install_product_version =>
            "A different version of Ghoztty is already installed, and Windows would " ++
            "not install this one over it.",
        install_failure =>
            "Windows Installer stopped with a fatal error part way through.",
        else =>
            "Windows Installer stopped without finishing.",
    };
}

/// What to DO about it. Every branch ends with something the user can act on;
/// "contact support" is not an option here, so the fallback is the update page
/// they can install from by hand.
pub fn failureRemedy(code: u32) []const u8 {
    return switch (code) {
        install_already_running =>
            "Wait for the other installation to finish — look for a setup or " ++
            "Windows Installer window — then check for updates again from " ++
            "Ghoztty's menu.",
        install_user_exit =>
            "Check for updates again from Ghoztty's menu when you are ready.",
        install_service_failure =>
            "Restart Windows, then check for updates again from Ghoztty's menu.",
        install_package_open_failed, install_package_invalid =>
            "Check for updates again from Ghoztty's menu — that downloads a fresh " ++
            "copy of the package.",
        install_package_rejected =>
            "Ask whoever manages this PC about its software installation policy, " ++
            "then check for updates again.",
        install_product_version =>
            "Uninstall Ghoztty from Windows Settings, then install the new version " ++
            "from the Ghoztty releases page.",
        else =>
            "Check for updates again from Ghoztty's menu. If it keeps failing, " ++
            "install the new version from the Ghoztty releases page.",
    };
}

/// The whole dialog body for an update that could not be applied.
///
/// It opens by saying what the user still HAS — their old version, still
/// working — because the first thing someone whose update just failed wants to
/// know is whether their terminal is broken. The numeric code comes last: it
/// is the only part a bug report can be matched on, and it is the only part
/// that means nothing to the reader.
pub fn describeFailure(buf: []u8, code: u32, log_path: []const u8) []const u8 {
    return std.fmt.bufPrint(
        buf,
        "Ghoztty could not finish updating, so it is still running the version " ++
            "you already had.\n\n{s}\n\n{s}\n\nDetails are in {s} (Windows " ++
            "Installer code {d}).",
        .{ failureCause(code), failureRemedy(code), log_path, code },
    ) catch buf[0..0];
}

/// The body for the other silent outcome on this path: the app the update was
/// waiting for never exited, so nothing was installed at all. Installing over a
/// live app would half-replace it, so the applier gives up — and before T1206
/// it gave up without saying anything.
pub fn describeAppStillRunning(buf: []u8) []const u8 {
    return std.fmt.bufPrint(
        buf,
        "Ghoztty could not finish updating, so it is still running the version " ++
            "you already had.\n\nThe update waited for Ghoztty to close and it " ++
            "was still running, so nothing was installed.\n\nClose every Ghoztty " ++
            "window, then check for updates again from Ghoztty's menu.",
        .{},
    ) catch buf[0..0];
}

/// The dialog title for an update that could not even START (T2322): the
/// applier was never armed, so nothing closed and nothing was installed. A
/// different sentence from `failure_title` because the user's terminal never
/// went anywhere, and the acceptance script tells the two apart by it.
pub const arm_failure_title = "Ghoztty could not start the update";

/// Why arming failed, in words. The error names are the ones `arm` can
/// actually return on this path; anything else gets the honest generic.
pub fn armFailureCause(err_name: []const u8) []const u8 {
    if (std.mem.eql(u8, err_name, "AccessDenied"))
        return "Windows would not let Ghoztty prepare the installer - usually because " ++
            "an earlier update is still finishing in the background.";
    if (std.mem.eql(u8, err_name, "FileNotFound"))
        return "The downloaded update could not be found on disk.";
    if (std.mem.eql(u8, err_name, "NoSpaceLeft"))
        return "There is not enough free disk space to prepare the installer.";
    if (std.mem.eql(u8, err_name, "NotTheInstalledCopy"))
        return "This copy of Ghoztty is not the installed one, so the installer " ++
            "would have updated a different copy instead of this one.";
    // The side-by-side path (T4155): the new version is unpacked beside the
    // running one, and these are its refusals.
    if (std.mem.eql(u8, err_name, "IncompletePayload") or std.mem.eql(u8, err_name, "NoPayload"))
        return "The downloaded update is missing part of Ghoztty, so it was not installed.";
    if (std.mem.eql(u8, err_name, "InstallFolderRefused"))
        return "Windows would not let Ghoztty write to the folder it is installed in.";
    if (filesHeld(err_name))
        return "Another program - often an antivirus scan - had the update's files " ++
            "open, so Windows would not let Ghoztty put them in place.";
    if (std.mem.eql(u8, err_name, "RelaunchNotArmed"))
        return "The new version is in place, but Ghoztty could not arrange to reopen " ++
            "itself, so it did not close. It starts the new version the next time you open it.";
    return "Ghoztty could not prepare the installer.";
}

/// The update's files were held open by another program for longer than the
/// retries last (T4704): putting the new version in place, or moving the old
/// copy's files out of its way.
fn filesHeld(err_name: []const u8) bool {
    return std.mem.eql(u8, err_name, "UpdateFilesHeld") or std.mem.eql(u8, err_name, "MoveAsideFailed");
}

/// What to do next. Retrying cannot help a copy that is not the install
/// (T3393), so it is sent straight to the releases page.
fn armFailureNextStep(err_name: []const u8) []const u8 {
    if (std.mem.eql(u8, err_name, "NotTheInstalledCopy"))
        return "To update this copy, download the new version from the Ghoztty releases page.";
    return "Try again from Ghoztty's menu in a minute. If it keeps failing, " ++
        "install the new version from the Ghoztty releases page.";
}

/// The whole dialog body for an update that could not be started (T2322).
///
/// Same order as `describeFailure`: first what the user still has (their
/// terminal never closed), then the cause, then what to do, and the error name
/// last - the one part a bug report is matched on.
///
/// `holder` is the program that had the files open, when Windows named one
/// (T4704); empty otherwise.
pub fn describeArmFailure(buf: []u8, err_name: []const u8, holder: []const u8) []const u8 {
    var cause_buf: [320]u8 = undefined;
    const cause = if (holder.len > 0 and filesHeld(err_name))
        std.fmt.bufPrint(&cause_buf, "{s} had the update's files open, so Windows would not " ++
            "let Ghoztty put them in place.", .{holder}) catch armFailureCause(err_name)
    else
        armFailureCause(err_name);
    return std.fmt.bufPrint(
        buf,
        "The update was not installed, and Ghoztty is still running the version " ++
            "you already had.\n\n{s}\n\n{s}\n\n(Error: {s})",
        .{ cause, armFailureNextStep(err_name), err_name },
    ) catch buf[0..0];
}

// =============================================================================
// Handing a failure to the reopened app (T2344)
// =============================================================================
//
// The applier is a detached, windowless process with no right to the
// foreground, and by the time msiexec has answered it has already relaunched
// the app. A modal it raises opens BEHIND the terminal it just reopened - on
// 2026-10-26 nobody saw one at all. So the applier says nothing itself unless
// the relaunch failed: it leaves a one-line marker, and the reopened app, which
// owns a window, reports it there (a dialog for a click, a balloon for an
// automatic install). Same marker shape as `update_reopen.zig`.

/// Who asked for the install, which decides how a failure is told: a person
/// who clicked "Install and Restart" is owed a dialog in the window they are
/// looking at; nobody asked for an automatic one, so it gets a balloon.
pub const Origin = enum {
    manual,
    auto,

    fn parse(s: []const u8) ?Origin {
        inline for (@typeInfo(Origin).@"enum".fields) |f| {
            if (std.mem.eql(u8, s, f.name)) return @enumFromInt(f.value);
        }
        return null;
    }
};

/// Set by `arm` beside the spec: `<origin>|<from-version>`. Separate from the
/// spec because the spec's three fields are what makes an install happen, and
/// this only says how to talk about one that did not.
pub const report_env_var = "GHOZTTY_UPDATE_REPORT";

pub const ReportSpec = struct {
    origin: Origin = .manual,
    /// The version the app was running when it armed the applier. Empty when
    /// it was not passed.
    from_version: []const u8 = "",
};

pub fn formatReportSpec(buf: []u8, r: ReportSpec) []const u8 {
    return std.fmt.bufPrint(buf, "{s}|{s}", .{ @tagName(r.origin), r.from_version }) catch buf[0..0];
}

/// Never fails: an applier armed without the variable (driven by hand, or by
/// an older app) reports as a click would, which is the louder of the two.
pub fn parseReportSpec(raw: []const u8) ReportSpec {
    const text = std.mem.trim(u8, raw, " \t\r\n");
    const bar = std.mem.indexOfScalar(u8, text, '|') orelse
        return .{ .origin = Origin.parse(text) orelse .manual };
    const version = text[bar + 1 ..];
    return .{
        .origin = Origin.parse(text[0..bar]) orelse .manual,
        .from_version = if (std.mem.indexOfAny(u8, version, " \t|") == null) version else "",
    };
}

pub const FailureMarker = struct {
    origin: Origin,
    /// The Windows Installer exit code.
    code: u32,
    /// Wall-clock milliseconds when the applier wrote the marker.
    at_ms: i64,
    /// The version the install was meant to replace; empty when unknown.
    from_version: []const u8,
    /// msiexec's verbose log, which the dialog points at. Last on the line
    /// because it is the one field that may contain spaces.
    log_path: []const u8,
};

const failure_marker_tag = "v1";

/// A marker older than this is not about this launch: the applier writes it
/// a moment before it relaunches, so the reopened app reads it within seconds.
/// The same quarter hour as `update_reopen.max_age_ms`, for the same reasons.
pub const failure_marker_max_age_ms: i64 = 15 * std.time.ms_per_min;

/// The marker's filename beside `update-reopen`, `-debug` suffixed so a dev
/// build never reports (or swallows) the installed release's failure.
pub fn failureMarkerName(is_debug: bool) []const u8 {
    return if (is_debug) "update-failed-debug" else "update-failed";
}

/// One line, or an empty slice when the fields would not survive a round
/// trip (the caller then writes nothing and reports the failure itself).
pub fn formatFailureMarker(buf: []u8, m: FailureMarker) []const u8 {
    if (std.mem.indexOfAny(u8, m.from_version, " \t\r\n") != null) return buf[0..0];
    if (m.log_path.len == 0 or std.mem.indexOfAny(u8, m.log_path, "\r\n") != null) return buf[0..0];
    return std.fmt.bufPrint(buf, failure_marker_tag ++ " {s} {d} {d} {s} {s}\n", .{
        @tagName(m.origin),
        m.code,
        m.at_ms,
        if (m.from_version.len > 0) m.from_version else "-",
        m.log_path,
    }) catch buf[0..0];
}

/// Null for anything that is not exactly one v1 line.
pub fn parseFailureMarker(bytes: []const u8) ?FailureMarker {
    var text = bytes;
    if (std.mem.startsWith(u8, text, "\xEF\xBB\xBF")) text = text[3..];
    text = std.mem.trim(u8, text, " \t\r\n");
    if (std.mem.indexOfAny(u8, text, "\r\n") != null) return null;

    var it = std.mem.tokenizeScalar(u8, text, ' ');
    const tag = it.next() orelse return null;
    if (!std.mem.eql(u8, tag, failure_marker_tag)) return null;
    const origin = Origin.parse(it.next() orelse return null) orelse return null;
    const code = std.fmt.parseInt(u32, it.next() orelse return null, 10) catch return null;
    const at_ms = std.fmt.parseInt(i64, it.next() orelse return null, 10) catch return null;
    const from = it.next() orelse return null;
    const log_path = std.mem.trim(u8, it.rest(), " ");
    if (log_path.len == 0) return null;
    return .{
        .origin = origin,
        .code = code,
        .at_ms = at_ms,
        .from_version = if (std.mem.eql(u8, from, "-")) "" else from,
        .log_path = log_path,
    };
}

pub const FailureNotice = enum { dialog, balloon };

/// What the reopened app says about the marker it found.
///
/// - No marker, or a stale / future-dated one: nothing - it is not about this
///   launch, and a report of a failure nobody can place is noise.
/// - The running version is not the one the install was meant to replace:
///   something DID install since (a later attempt, an installer run by hand),
///   so "you are still on the version you had" would be false. Nothing.
/// - Otherwise a dialog for a click, a balloon for an automatic install.
pub fn decideFailureNotice(marker: ?FailureMarker, current_version: []const u8, now_ms: i64) ?FailureNotice {
    const m = marker orelse return null;
    const age = now_ms - m.at_ms;
    if (age > failure_marker_max_age_ms or age < -std.time.ms_per_min) return null;
    if (m.from_version.len > 0 and !std.mem.eql(u8, m.from_version, current_version)) return null;
    return switch (m.origin) {
        .manual => .dialog,
        .auto => .balloon,
    };
}

/// The balloon for an automatic install that did not take. Its title and body
/// fit NOTIFYICONDATAW's 64/256-unit fields; the dialog's full cause, remedy
/// and log are one click away for whoever wants them, on the menu row that
/// now says the last try failed.
pub const auto_failure_title = "Update Not Installed";

pub fn describeAutoFailure(buf: []u8, code: u32) []const u8 {
    return std.fmt.bufPrint(
        buf,
        "An automatic update did not install, so Ghoztty is still on the version " ++
            "you had (Windows Installer code {d}).\nTry it again from Ghoztty's menu.",
        .{code},
    ) catch buf[0..0];
}

// =============================================================================
// Tests
// =============================================================================

const testing = std.testing;

test "report spec: round-trips, and a missing or mangled one reads as a click (T2344)" {
    var buf: [64]u8 = undefined;
    const r = parseReportSpec(formatReportSpec(&buf, .{ .origin = .auto, .from_version = "1.43.9" }));
    try testing.expectEqual(Origin.auto, r.origin);
    try testing.expectEqualStrings("1.43.9", r.from_version);

    try testing.expectEqual(Origin.manual, parseReportSpec("").origin);
    try testing.expectEqual(Origin.manual, parseReportSpec("nonsense|1.0").origin);
    try testing.expectEqual(Origin.auto, parseReportSpec("auto").origin);
    try testing.expectEqualStrings("", parseReportSpec("auto|1.0 x").from_version);
}

test "failure marker: round-trips a log path with spaces (T2344)" {
    var buf: [512]u8 = undefined;
    const line = formatFailureMarker(&buf, .{
        .origin = .manual,
        .code = 1603,
        .at_ms = 1_700_000_000_123,
        .from_version = "1.43.9",
        .log_path = "C:\\Users\\A Person\\AppData\\Local\\ghoztty\\updates\\install.log",
    });
    try testing.expectEqualStrings(
        "v1 manual 1603 1700000000123 1.43.9 C:\\Users\\A Person\\AppData\\Local\\ghoztty\\updates\\install.log\n",
        line,
    );
    const m = parseFailureMarker(line).?;
    try testing.expectEqual(Origin.manual, m.origin);
    try testing.expectEqual(@as(u32, 1603), m.code);
    try testing.expectEqual(@as(i64, 1_700_000_000_123), m.at_ms);
    try testing.expectEqualStrings("1.43.9", m.from_version);
    try testing.expectEqualStrings("C:\\Users\\A Person\\AppData\\Local\\ghoztty\\updates\\install.log", m.log_path);

    // An unknown version travels as "-" and comes back empty.
    const u = parseFailureMarker(formatFailureMarker(&buf, .{
        .origin = .auto, .code = 1618, .at_ms = 5, .from_version = "", .log_path = "C:\\l.log",
    })).?;
    try testing.expectEqual(Origin.auto, u.origin);
    try testing.expectEqualStrings("", u.from_version);
}

test "failure marker: refuses what would not round-trip, parses nothing else (T2344)" {
    var buf: [256]u8 = undefined;
    const base: FailureMarker = .{ .origin = .manual, .code = 1, .at_ms = 1, .from_version = "1.0", .log_path = "C:\\l.log" };
    var m = base;
    m.from_version = "1.0 x";
    try testing.expectEqual(@as(usize, 0), formatFailureMarker(&buf, m).len);
    m = base;
    m.log_path = "";
    try testing.expectEqual(@as(usize, 0), formatFailureMarker(&buf, m).len);
    m = base;
    m.log_path = "C:\\a\nb";
    try testing.expectEqual(@as(usize, 0), formatFailureMarker(&buf, m).len);

    try testing.expect(parseFailureMarker("") == null);
    try testing.expect(parseFailureMarker("v2 manual 1 1 1.0 C:\\l.log") == null);
    try testing.expect(parseFailureMarker("v1 later 1 1 1.0 C:\\l.log") == null);
    try testing.expect(parseFailureMarker("v1 manual x 1 1.0 C:\\l.log") == null);
    try testing.expect(parseFailureMarker("v1 manual 1 1 1.0") == null);
    try testing.expect(parseFailureMarker("v1 manual 1 1 1.0 C:\\l.log\nv1 auto 1 1 1.0 C:\\l.log") == null);
    try testing.expect(parseFailureMarker("\xEF\xBB\xBFv1 auto 1 1 - C:\\l.log\r\n") != null);
}

test "failure marker: the debug build has its own (T2344)" {
    try testing.expectEqualStrings("update-failed", failureMarkerName(false));
    try testing.expectEqualStrings("update-failed-debug", failureMarkerName(true));
}

test "decideFailureNotice: a click gets a dialog, an automatic install a balloon (T2344)" {
    const m: FailureMarker = .{ .origin = .manual, .code = 1603, .at_ms = 1000, .from_version = "1.43.9", .log_path = "C:\\l.log" };
    try testing.expectEqual(FailureNotice.dialog, decideFailureNotice(m, "1.43.9", 3000).?);
    var a = m;
    a.origin = .auto;
    try testing.expectEqual(FailureNotice.balloon, decideFailureNotice(a, "1.43.9", 3000).?);
    // An unknown from-version cannot contradict anything.
    var unknown = m;
    unknown.from_version = "";
    try testing.expectEqual(FailureNotice.dialog, decideFailureNotice(unknown, "2.0.0", 3000).?);
}

test "decideFailureNotice: nothing for no marker, a stale one, or a build that moved since (T2344)" {
    const m: FailureMarker = .{ .origin = .manual, .code = 1603, .at_ms = 0, .from_version = "1.43.9", .log_path = "C:\\l.log" };
    try testing.expect(decideFailureNotice(null, "1.43.9", 0) == null);
    try testing.expect(decideFailureNotice(m, "1.43.9", failure_marker_max_age_ms) != null);
    try testing.expect(decideFailureNotice(m, "1.43.9", failure_marker_max_age_ms + 1) == null);
    try testing.expect(decideFailureNotice(m, "1.43.9", -std.time.ms_per_min - 1) == null);
    // "You are still on the version you had" would be a lie on a newer build.
    try testing.expect(decideFailureNotice(m, "1.44.0", 1000) == null);
}

test "describeAutoFailure fits the tray balloon and carries the code (T2344)" {
    var buf: [256]u8 = undefined;
    const t = describeAutoFailure(&buf, 4_294_967_295);
    try testing.expect(t.len > 0 and t.len < 256);
    try testing.expect(std.mem.indexOf(u8, t, "4294967295") != null);
    try testing.expect(std.mem.indexOf(u8, t, "still on the version") != null);
    try testing.expect(auto_failure_title.len < 64);
}

test "describeArmFailure: says the terminal is untouched, the cause, the way forward and the error (T2322)" {
    var buf: [max_failure_message]u8 = undefined;
    const t = describeArmFailure(&buf, "AccessDenied", "");
    try testing.expect(std.mem.indexOf(u8, t, "still running the version") != null);
    try testing.expect(std.mem.indexOf(u8, t, "earlier update is still finishing") != null);
    try testing.expect(std.mem.indexOf(u8, t, "Try again from Ghoztty's menu") != null);
    try testing.expect(std.mem.indexOf(u8, t, "releases page") != null);
    try testing.expect(std.mem.endsWith(u8, t, "(Error: AccessDenied)"));

    // An error this path has no words for still gets a cause and its name.
    const g = describeArmFailure(&buf, "Unexpected", "");
    try testing.expect(std.mem.indexOf(u8, g, "could not prepare the installer") != null);
    try testing.expect(std.mem.endsWith(u8, g, "(Error: Unexpected)"));
    try testing.expect(g.len < max_failure_message);
}

test "describeArmFailure: files held open are blamed on the program that held them, not on an earlier update (T4704)" {
    var buf: [max_failure_message]u8 = undefined;
    const named = describeArmFailure(&buf, "UpdateFilesHeld", "Antimalware Service Executable");
    try testing.expect(std.mem.indexOf(u8, named, "\n\nAntimalware Service Executable had the update's files open") != null);
    try testing.expect(std.mem.indexOf(u8, named, "earlier update") == null);
    try testing.expect(std.mem.indexOf(u8, named, "Try again from Ghoztty's menu") != null);
    try testing.expect(std.mem.endsWith(u8, named, "(Error: UpdateFilesHeld)"));

    const unnamed = describeArmFailure(&buf, "UpdateFilesHeld", "");
    try testing.expect(std.mem.indexOf(u8, unnamed, "Another program - often an antivirus scan") != null);

    // A name means nothing beside a failure that is not about held files.
    const other = describeArmFailure(&buf, "InstallFolderRefused", "Notepad");
    try testing.expect(std.mem.indexOf(u8, other, "Notepad") == null);
    try testing.expect(std.mem.indexOf(u8, other, "folder it is installed in") != null);

    // The longest holder name still fits.
    const long = describeArmFailure(&buf, "MoveAsideFailed", "x" ** 96);
    try testing.expect(std.mem.endsWith(u8, long, "(Error: MoveAsideFailed)"));
}

test "describeArmFailure: a copy that is not the install is sent to the releases page, not told to retry (T3393)" {
    var buf: [max_failure_message]u8 = undefined;
    const t = describeArmFailure(&buf, "NotTheInstalledCopy", "");
    try testing.expect(std.mem.indexOf(u8, t, "still running the version") != null);
    try testing.expect(std.mem.indexOf(u8, t, "not the installed one") != null);
    try testing.expect(std.mem.indexOf(u8, t, "download the new version from the Ghoztty releases page") != null);
    try testing.expect(std.mem.indexOf(u8, t, "Try again") == null);
    try testing.expect(std.mem.endsWith(u8, t, "(Error: NotTheInstalledCopy)"));
    try testing.expect(t.len < max_failure_message);
}

test "the two failure dialogs are told apart by their titles (T2322)" {
    try testing.expect(!std.mem.eql(u8, arm_failure_title, failure_title));
}

/// A realistic compact releases-list body: a Mac release first (newest), then
/// the Windows release with both its assets, then an older Windows release.
const feed =
    "[{\"tag_name\":\"v1.17.0\",\"assets\":[{\"browser_download_url\":" ++
    "\"https://github.com/dzearing/ghoztty/releases/download/v1.17.0/Ghoztty-1.17.0-arm64.dmg\"}]}," ++
    "{\"tag_name\":\"win-v1.5.0\",\"assets\":[" ++
    "{\"browser_download_url\":\"https://github.com/dzearing/ghoztty/releases/download/win-v1.5.0/Ghoztty-portable-1.5.0-x64.zip\"}," ++
    "{\"browser_download_url\":\"https://github.com/dzearing/ghoztty/releases/download/win-v1.5.0/Ghoztty-1.5.0-x64.msi\"}]}," ++
    "{\"tag_name\":\"win-v1.4.1\",\"assets\":[" ++
    "{\"browser_download_url\":\"https://github.com/dzearing/ghoztty/releases/download/win-v1.4.1/Ghoztty-1.4.1-x64.msi\"}]}]";

test "findMsiUrl picks the MSI of the named release, past the zip beside it" {
    const url = findMsiUrl(feed, "1.5.0").?;
    try testing.expectEqualStrings(
        "https://github.com/dzearing/ghoztty/releases/download/win-v1.5.0/Ghoztty-1.5.0-x64.msi",
        url,
    );
}

test "findMsiUrl never returns another release's asset" {
    // The older release's MSI is present in the same document and must not be
    // reachable by asking for 1.5.0 — nor may the Mac DMG be, at any version.
    const older = findMsiUrl(feed, "1.4.1").?;
    try testing.expect(std.mem.indexOf(u8, older, "win-v1.4.1") != null);
    try testing.expect(findMsiUrl(feed, "9.9.9") == null);
    try testing.expect(findMsiUrl(feed, "1.17.0") == null);
}

test "findMsiUrl tolerates assets listed before the tag" {
    // Field order inside a JSON object is not a promise anyone makes; the scan
    // must not depend on assets following tag_name.
    const reordered =
        "[{\"assets\":[{\"browser_download_url\":" ++
        "\"https://github.com/dzearing/ghoztty/releases/download/win-v2.0.0/Ghoztty-2.0.0-x64.msi\"}]," ++
        "\"tag_name\":\"win-v2.0.0\"}]";
    try testing.expect(findMsiUrl(reordered, "2.0.0") != null);
}

test "findMsiUrl on feeds with nothing to offer" {
    try testing.expect(findMsiUrl("", "1.0.0") == null);
    try testing.expect(findMsiUrl("not json", "1.0.0") == null);
    // A release with only the portable zip: notify-worthy, not installable.
    const zip_only =
        "[{\"tag_name\":\"win-v3.0.0\",\"assets\":[{\"browser_download_url\":" ++
        "\"https://github.com/dzearing/ghoztty/releases/download/win-v3.0.0/Ghoztty-portable-3.0.0-x64.zip\"}]}]";
    try testing.expect(findMsiUrl(zip_only, "3.0.0") == null);
    // Truncated body: the needle is there but the value never closes.
    try testing.expect(findMsiUrl("{\"browser_download_url\":\"https://x/download/win-v1.0.0/a.msi", "1.0.0") == null);
}

test "stagedName uses the asset's own file name" {
    var buf: [256]u8 = undefined;
    const n = try stagedName(
        &buf,
        "https://github.com/dzearing/ghoztty/releases/download/win-v1.5.0/Ghoztty-1.5.0-x64.msi",
        "1.5.0",
    );
    try testing.expectEqualStrings("Ghoztty-1.5.0-x64.msi", n);
}

test "stagedName refuses a name that could escape the staging directory" {
    var buf: [256]u8 = undefined;
    // A hostile or malformed last segment must never become the path we write
    // to; the version-derived fallback is always inside the staging dir.
    try testing.expectEqualStrings(
        "Ghoztty-1.5.0-x64.msi",
        try stagedName(&buf, "https://x/download/win-v1.5.0/", "1.5.0"),
    );
    try testing.expectEqualStrings(
        "Ghoztty-1.5.0-x64.msi",
        try stagedName(&buf, "https://x/a/..\\..\\evil.msi", "1.5.0"),
    );
    try testing.expectEqualStrings(
        "Ghoztty-1.5.0-x64.msi",
        try stagedName(&buf, "https://x/a/C:evil.msi", "1.5.0"),
    );
    try testing.expectEqualStrings(
        "Ghoztty-1.5.0-x64.msi",
        try stagedName(&buf, "https://x/a/..evil.msi", "1.5.0"),
    );
    // Not an MSI at all -> fall back rather than stage a .zip under a .msi
    // expectation.
    try testing.expectEqualStrings(
        "Ghoztty-1.5.0-x64.msi",
        try stagedName(&buf, "https://x/download/win-v1.5.0/Ghoztty-portable-1.5.0-x64.zip", "1.5.0"),
    );
}

test "looksLikeMsi accepts a package and rejects everything else" {
    var pkg: [min_msi_bytes]u8 = @splat(0);
    @memcpy(pkg[0..8], &[_]u8{ 0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1 });
    try testing.expect(looksLikeMsi(&pkg));

    // The failures that actually happen: an HTML error page, a JSON rate-limit
    // body, an empty file, and a transfer that stopped after the signature.
    try testing.expect(!looksLikeMsi("<!DOCTYPE html><html>404</html>"));
    try testing.expect(!looksLikeMsi("{\"message\":\"API rate limit exceeded\"}"));
    try testing.expect(!looksLikeMsi(""));
    try testing.expect(!looksLikeMsi(&[_]u8{ 0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1 }));
    // Right size, wrong contents.
    var wrong: [min_msi_bytes]u8 = @splat(0x41);
    try testing.expect(!looksLikeMsi(&wrong));
}

test "policyFromName: unset behaves like the Mac default" {
    try testing.expectEqual(Policy.download, policyFromName(null));
    try testing.expectEqual(Policy.off, policyFromName("off"));
    try testing.expectEqual(Policy.notify, policyFromName("check"));
    try testing.expectEqual(Policy.download, policyFromName("download"));
    // A value this build does not know must not silently disable updates.
    try testing.expectEqual(Policy.download, policyFromName("tomorrow"));
}

test "policyWithEnv: GHOZTTY_AUTO_UPDATE=off overrides the config (T3388)" {
    // The sandbox's switch beats the default and an explicit `download`.
    try testing.expectEqual(Policy.off, policyWithEnv(null, "off", false));
    try testing.expectEqual(Policy.off, policyWithEnv("download", "off", false));
    try testing.expectEqual(Policy.off, policyWithEnv("check", " OFF\r\n", false));
    try testing.expectEqual(Policy.off, policyWithEnv(null, "0", false));
    // Unset or empty leaves the config in charge.
    try testing.expectEqual(Policy.download, policyWithEnv(null, null, false));
    try testing.expectEqual(Policy.notify, policyWithEnv("check", "", false));
    try testing.expectEqual(Policy.off, policyWithEnv("off", null, false));
}

test "policyWithEnv: the switch can only turn updates off, and a test feed wins (T3388)" {
    // Any other value is ignored - it never turns a configured `off` back on.
    try testing.expectEqual(Policy.off, policyWithEnv("off", "download", false));
    try testing.expectEqual(Policy.off, policyWithEnv("off", "on", false));
    try testing.expectEqual(Policy.download, policyWithEnv(null, "on", false));
    // A harness pointing the updater at its own feed opted in on purpose.
    try testing.expectEqual(Policy.download, policyWithEnv(null, "off", true));
    try testing.expectEqual(Policy.notify, policyWithEnv("check", "off", true));
    // ...but a feed does not override the user's own `off`.
    try testing.expectEqual(Policy.off, policyWithEnv("off", "off", true));
}

test "msiexecCommandLine quotes both paths and stays non-interactive" {
    var buf: [512]u8 = undefined;
    const cmd = try msiexecCommandLine(
        &buf,
        "C:\\Users\\Da vid\\AppData\\Local\\ghoztty\\updates\\Ghoztty-1.5.0-x64.msi",
        "C:\\Users\\Da vid\\AppData\\Local\\ghoztty\\updates\\install.log",
    );
    try testing.expectEqualStrings(
        "msiexec.exe /i \"C:\\Users\\Da vid\\AppData\\Local\\ghoztty\\updates\\Ghoztty-1.5.0-x64.msi\"" ++
            " /qb-! /norestart /l*v \"C:\\Users\\Da vid\\AppData\\Local\\ghoztty\\updates\\install.log\"",
        cmd,
    );
    // The two properties this line exists to have: no reboot, and no dialog
    // waiting for a user whose terminal is closed.
    try testing.expect(std.mem.indexOf(u8, cmd, "/norestart") != null);
    try testing.expect(std.mem.indexOf(u8, cmd, "/qb-!") != null);
}

test "applierName: the usual copy, and a distinct fallback per arming process" {
    var buf: [64]u8 = undefined;
    try testing.expectEqualStrings("ghoztty-updater.exe", try applierName(&buf, null));
    var a: [64]u8 = undefined;
    var b: [64]u8 = undefined;
    const fa = try applierName(&a, 35516);
    const fb = try applierName(&b, 48324);
    try testing.expectEqualStrings("ghoztty-updater-35516.exe", fa);
    // The fallback must never be the name a live leftover is holding.
    try testing.expect(!std.mem.eql(u8, fa, "ghoztty-updater.exe"));
    try testing.expect(!std.mem.eql(u8, fa, fb));
    // Neither shape is a package, so the post-download prune leaves it alone.
    try testing.expect(!isPrunableStaged(fa, "Ghoztty-1.45.3-x64.msi"));
}

test "the failure report times out well inside an hour" {
    try testing.expect(report_timeout_ms >= 60 * 1000);
    try testing.expect(report_timeout_ms <= 30 * 60 * 1000);
}

test "sidelineName renames in place and is recognised by the sweep" {
    var buf: [512]u8 = undefined;
    const n = try sidelineName(&buf, "C:\\Program Files\\Ghoztty\\ghoztty-agent.exe", 1756500000);
    try testing.expectEqualStrings("C:\\Program Files\\Ghoztty\\ghoztty-agent.exe.old-1756500000", n);
    // Same directory: a cross-volume MoveFileW would copy 48MB, or fail. These
    // are Windows paths on every host, so ask the Windows parser (T3331: the
    // native one is POSIX on the Linux none lane and finds no separator).
    try testing.expectEqualStrings(
        std.fs.path.dirnameWindows("C:\\Program Files\\Ghoztty\\ghoztty-agent.exe").?,
        std.fs.path.dirnameWindows(n).?,
    );
    try testing.expect(isSidelined(n));
}

test "isSidelined matches only the shape the sweep may delete" {
    try testing.expect(isSidelined("ghoztty.exe.old-1"));
    try testing.expect(isSidelined("ghoztty-agent.exe.old-1756500000"));
    // Everything a live install legitimately contains.
    try testing.expect(!isSidelined("ghoztty.exe"));
    try testing.expect(!isSidelined("ghoztty-agent.exe"));
    try testing.expect(!isSidelined("ghoztty.exe.old-"));
    try testing.expect(!isSidelined("ghoztty.exe.old-abc"));
    try testing.expect(!isSidelined("notes.old-2.txt"));
}

test "formatSpec and parseSpec round-trip real Windows paths" {
    var buf: [1024]u8 = undefined;
    const s = try formatSpec(&buf, .{
        .pid = 41416,
        .msi = "C:\\Users\\David\\AppData\\Local\\ghoztty\\updates\\Ghoztty-1.5.0-x64.msi",
        .exe = "C:\\Users\\David\\AppData\\Local\\Programs\\Ghoztty\\ghoztty.exe",
    });
    const p = parseSpec(s).?;
    try testing.expectEqual(@as(u32, 41416), p.pid);
    try testing.expectEqualStrings("C:\\Users\\David\\AppData\\Local\\ghoztty\\updates\\Ghoztty-1.5.0-x64.msi", p.msi);
    try testing.expectEqualStrings("C:\\Users\\David\\AppData\\Local\\Programs\\Ghoztty\\ghoztty.exe", p.exe);
}

test "parseSpec refuses anything it cannot read exactly" {
    try testing.expect(parseSpec("") == null);
    try testing.expect(parseSpec("41416") == null);
    try testing.expect(parseSpec("41416|C:\\a.msi") == null);
    try testing.expect(parseSpec("|C:\\a.msi|C:\\a.exe") == null);
    try testing.expect(parseSpec("abc|C:\\a.msi|C:\\a.exe") == null);
    // Pid 0 is the system idle process; never a thing to wait on.
    try testing.expect(parseSpec("0|C:\\a.msi|C:\\a.exe") == null);
    try testing.expect(parseSpec("7||C:\\a.exe") == null);
    try testing.expect(parseSpec("7|C:\\a.msi|") == null);
}

test "the spec buffer holds two max-length paths" {
    // `armImpl`'s stack buffer must survive the deepest paths Windows hands
    // us; a truncating bufPrint there would hand msiexec a chopped path.
    var buf: [2 * std.fs.max_path_bytes + 32]u8 = undefined;
    const long = "C:\\" ++ ("d" ** 200);
    const s = try formatSpec(&buf, .{ .pid = 4294967295, .msi = long, .exe = long });
    const p = parseSpec(s).?;
    try testing.expectEqual(@as(u32, 4294967295), p.pid);
    try testing.expectEqualStrings(long, p.exe);
}

test "describeFailure names the collision in words, not just a number" {
    // The defect T1206 exists for: a second installer transaction collided
    // with the first and the only visible outcome was a window disappearing.
    var buf: [max_failure_message]u8 = undefined;
    const text = describeFailure(&buf, install_already_running, "C:\\stage\\install.log");

    try testing.expect(std.mem.indexOf(u8, text, "Another installation is already running") != null);
    // It says what the user still has, so nobody has to wonder whether their
    // terminal survived the failed update.
    try testing.expect(std.mem.indexOf(u8, text, "still running the version") != null);
    // It says what to do, and where to look.
    try testing.expect(std.mem.indexOf(u8, text, "Wait for the other installation") != null);
    try testing.expect(std.mem.indexOf(u8, text, "C:\\stage\\install.log") != null);
    try testing.expect(std.mem.indexOf(u8, text, "1618") != null);
}

test "describeFailure: every named code gets its own cause and remedy" {
    const codes = [_]u32{
        install_already_running,
        install_user_exit,
        install_failure,
        install_service_failure,
        install_package_open_failed,
        install_package_invalid,
        install_package_rejected,
        install_product_version,
    };
    for (codes) |code| {
        var buf: [max_failure_message]u8 = undefined;
        const text = describeFailure(&buf, code, "C:\\l.log");
        // Nothing may truncate: bufPrint failure returns an empty slice, which
        // would be a dialog with no words in it — the very failure this fixes.
        try testing.expect(text.len > 120);
        try testing.expect(std.mem.indexOf(u8, text, failureCause(code)) != null);
        try testing.expect(std.mem.indexOf(u8, text, failureRemedy(code)) != null);
    }
    // 1618's cause is not shared with anything else; a copy-paste that mapped
    // the collision onto the generic sentence would pass every check above.
    try testing.expect(!std.mem.eql(u8, failureCause(install_already_running), failureCause(9999)));
    try testing.expect(!std.mem.eql(u8, failureRemedy(install_already_running), failureRemedy(9999)));
}

test "describeFailure: an unmapped code still says something actionable" {
    var buf: [max_failure_message]u8 = undefined;
    const text = describeFailure(&buf, 4242, "C:\\l.log");
    try testing.expect(std.mem.indexOf(u8, text, "without finishing") != null);
    try testing.expect(std.mem.indexOf(u8, text, "Check for updates again") != null);
    try testing.expect(std.mem.indexOf(u8, text, "4242") != null);
}

test "describeFailure fits its buffer with a deep log path" {
    // The log lives beside the staged package, which lives under LOCALAPPDATA;
    // a long profile name must not silently empty the message.
    var buf: [max_failure_message]u8 = undefined;
    const deep = "C:\\Users\\" ++ ("n" ** 180) ++ "\\AppData\\Local\\ghoztty\\updates\\install.log";
    const text = describeFailure(&buf, install_failure, deep);
    try testing.expect(text.len > 0);
    try testing.expect(std.mem.indexOf(u8, text, deep) != null);
}

test "describeAppStillRunning tells the user what to close" {
    var buf: [max_failure_message]u8 = undefined;
    const text = describeAppStillRunning(&buf);
    try testing.expect(std.mem.indexOf(u8, text, "nothing was installed") != null);
    try testing.expect(std.mem.indexOf(u8, text, "Close every Ghoztty window") != null);
}
