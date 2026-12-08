//! The OS half of the Windows in-app update (T1178): fetch the package,
//! and then choreograph the one thing a running program cannot do to itself —
//! be replaced on disk. The decisions this file acts on are all in
//! `update_apply.zig`, where they are tested without a box.
//!
//! Shape, which is deliberately the `relaunch_guard.zig` shape one directory
//! over, for the same reason (it is the only shape that survives its own
//! subject exiting):
//!
//!  1. The app downloads the MSI into `%LOCALAPPDATA%\ghoztty\updates` and
//!     checks that what arrived is really a package.
//!  2. `arm` copies `ghoztty.exe` to `…\updates\ghoztty-updater.exe` and
//!     spawns THAT copy carrying `GHOZTTY_UPDATE_APPLY=<pid>|<msi>|<exe>`.
//!     A copy, not the installed exe: the installed one is exactly what
//!     msiexec is about to replace, and an applier holding it open would
//!     block the install it exists to perform.
//!  3. The app quits.
//!  4. `runFromEnv` (that copy, before any app state exists) waits for the
//!     app's pid, clears INSTALLDIR of anything still locked, runs msiexec,
//!     and relaunches Ghoztty.
//!
//! Two properties worth defending in review:
//!
//! - **The user's shells are not collateral.** Per-session PTY holders
//!   (`ghoztty-agent.exe --pty-host`) outlive the agent by design, so they are
//!   still running — out of INSTALLDIR — when msiexec starts. They are NOT
//!   killed to make room. Their image is RENAMED instead (`sidelineName`):
//!   Windows will not delete a running image but will happily rename one, the
//!   open handle follows the file, and msiexec then writes a fresh
//!   `ghoztty-agent.exe` into a path that is now empty. The holders keep the
//!   old code until they are next restarted, which is precisely the situation
//!   the app↔agent protocol handshake already exists to handle.
//! - **A failed update leaves a working terminal, and SAYS SO.** Every failure
//!   path still relaunches the exe it was given, so the worst outcome is the
//!   version the user already had. Since T1206 it is also reported: the
//!   relaunch happens first, then a modal names the cause, the remedy, the log
//!   and the Windows Installer code, and stays up until it is dismissed (or,
//!   since T2321, until `update_apply.report_timeout_ms` passes, so an unseen
//!   dialog cannot keep the applier alive and its image locked). Since T2344
//!   that modal is the reopened APP's, in its own window: the applier leaves a
//!   failure marker before it relaunches and raises its own dialog only when
//!   there is no reopened app to say it. The
//!   defect that bought that rule was an installer window which said
//!   "configuring" and then vanished, leaving nobody able to tell an update
//!   that failed from one that never started.

const std = @import("std");
const thread_stack = @import("../../os/thread_stack.zig");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;

const build_config = @import("../../build_config.zig");
const internal_os = @import("../../os/main.zig");
const ConfirmDialog = @import("ConfirmDialog.zig");
const job_spawn = @import("job_spawn.zig");
const move_image = @import("move_image.zig");
const update_apply = @import("update_apply.zig");
const update_progress = @import("update_progress.zig");
const update_sbs = @import("update_sbs.zig");
const update_target = @import("update_target.zig");
const update_target_msi = @import("update_target_msi.zig");
const w32 = @import("win32.zig");

const log = std.log.scoped(.win32_update_install);

/// The environment variable that turns a `ghoztty.exe` start into an applier.
pub const env_var = "GHOZTTY_UPDATE_APPLY";

/// Hard cap on how long the applier waits for the app to exit (defined beside
/// the app's quit deadline that must beat it, T4147).
const max_app_wait_ms = update_apply.max_app_wait_ms;

/// How long msiexec is allowed to take. A per-user MSI of this size installs
/// in seconds; ten minutes is "something is very wrong", not "be patient".
const max_msiexec_ms: u32 = 10 * 60 * 1000;

const poll_ms: u32 = 250;

/// Cap on a downloaded package. The Ghoztty MSI is tens of MB; this is the
/// ceiling that stops a wrong URL streaming forever into the user's disk.
pub const max_package_bytes: usize = 512 * 1024 * 1024;

/// The images an update replaces, and therefore the ones that may need
/// sidelining. `share/` is data, not code, and nothing holds it open.
const install_images = [_][]const u8{ "ghoztty.exe", "ghoztty.com", "ghoztty-agent.exe" };

// =============================================================================
// Staging
// =============================================================================

/// `%LOCALAPPDATA%\ghoztty\updates[-debug]` — per lineage like every other bit
/// of app state, so a debug run can never stage a package the installed
/// release would find, nor spawn an applier that installs over it.
pub fn stagingDir(arena: Allocator) ![]const u8 {
    const name = if (build_config.is_debug) "updates-debug" else "updates";
    const local = std.process.getEnvVarOwned(arena, "LOCALAPPDATA") catch return error.NoLocalAppData;
    const dir = try std.fmt.allocPrint(arena, "{s}\\ghoztty\\{s}", .{ local, name });
    std.fs.cwd().makePath(dir) catch |err| switch (err) {
        error.PathAlreadyExists => {},
        else => return err,
    };
    return dir;
}

/// Download `url` into the staging directory and return the staged path
/// (caller-owned, allocated with `alloc`). The bytes are verified as an MSI
/// before the path is returned, so a caller can never hand msiexec an HTML
/// error page.
/// Where a download reports its byte counts while it runs (T1195). The
/// callback fires on the DOWNLOAD thread after every chunk, so it must not
/// block: the progress panel's implementation is two atomic stores.
///
/// `total` is 0 when the server sent no Content-Length — an honest "unknown",
/// never a guess, because a made-up denominator produces a bar that lies.
pub const Progress = struct {
    ctx: *anyopaque,
    report: *const fn (ctx: *anyopaque, received: u64, total: u64) void,
    /// The user's Cancel (T1244). When set, the transfer publishes its
    /// connection into it so a cancel can close the socket out from under a
    /// blocked read, and every exit checks it: a cancelled download returns
    /// `error.Cancelled` and stages nothing, however far it had got.
    abort: ?*update_progress.Abort = null,

    fn cancelled(self: Progress) bool {
        const a = self.abort orelse return false;
        return a.isRequested();
    }

    fn emit(self: Progress, received: u64, total: u64) void {
        self.report(self.ctx, received, total);
    }
};

/// What a download must turn out to be before it is staged.
pub const Expect = union(enum) {
    /// An MSI package (`update_apply.looksLikeMsi`).
    msi,
    /// The side-by-side update's portable ZIP (T4155), whose SHA-256 must be
    /// the release's published `sha256:<hex>` digest. Null digest = refused.
    zip: ?[]const u8,
};

pub fn download(
    alloc: Allocator,
    url: []const u8,
    version: []const u8,
    expect: Expect,
    progress: ?Progress,
) ![]u8 {
    var arena_state = std.heap.ArenaAllocator.init(alloc);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const dir = try stagingDir(arena);
    var name_buf: [512]u8 = undefined;
    const name = switch (expect) {
        .msi => try update_apply.stagedName(&name_buf, url, version),
        .zip => try update_apply.stagedZipName(&name_buf, url, version),
    };
    const dest = try std.fmt.allocPrint(arena, "{s}\\{s}", .{ dir, name });

    const body = try fetch(arena, url, progress);
    // The last moment a cancel can still mean "stage nothing" (T1244): the
    // final read may have landed just as the user pressed it.
    if (progress) |p| if (p.cancelled()) return error.Cancelled;
    switch (expect) {
        .msi => if (!update_apply.looksLikeMsi(body)) {
            log.warn("update download: {d} bytes from {s} is not an MSI package", .{ body.len, url });
            return error.NotAPackage;
        },
        // Checked BEFORE anything is written, so a package that fails its
        // digest never exists on disk under a name the app would install.
        .zip => |digest| update_sbs.checkZip(body, digest) catch |err| {
            log.warn("update download: {d} bytes from {s} REFUSED: {t} (published digest {s})", .{
                body.len, url, err, digest orelse "none",
            });
            return err;
        },
    }
    if (expect == .zip) log.info("update download: sha256 matches the published digest", .{});

    const f = try std.fs.cwd().createFile(dest, .{ .truncate = true });
    defer f.close();
    try f.writeAll(body);

    log.info("update download: staged {d} bytes at {s}", .{ body.len, dest });
    pruneStaged(dir, name);
    return try alloc.dupe(u8, dest);
}

/// Delete every staged package in `dir` except `keep` (T1934). A newer
/// release supersedes the one staged before it, and an app that stays open
/// for weeks used to keep them all: 800 MB of MSIs back to 1.36.37 on the box
/// the task was filed from, because only a launch ever swept the directory.
/// Only `.msi` files: the applier copy and the install log are not ours to
/// clear while an update could be in flight.
fn pruneStaged(dir: []const u8, keep: []const u8) void {
    var d = std.fs.cwd().openDir(dir, .{ .iterate = true }) catch return;
    defer d.close();
    var it = d.iterate();
    while (it.next() catch null) |entry| {
        if (entry.kind != .file) continue;
        if (!update_apply.isPrunableStaged(entry.name, keep)) continue;
        if (d.deleteFile(entry.name)) |_| {
            log.info("update download: pruned superseded package {s}", .{entry.name});
        } else |_| {}
    }
}

/// Read a URL into memory. `file://` is handled directly — WinINet's
/// `InternetOpenUrlW` rejects it, and it is how the acceptance test serves a
/// canned package without a network.
fn fetch(arena: Allocator, url: []const u8, progress: ?Progress) ![]u8 {
    if (std.mem.startsWith(u8, url, "file://")) {
        var path = url["file://".len..];
        if (path.len > 2 and path[0] == '/') path = path[1..]; // file:///C:/…
        const f = std.fs.openFileAbsolute(path, .{}) catch return error.ReadFailed;
        defer f.close();
        const body = f.readToEndAlloc(arena, max_package_bytes) catch return error.ReadFailed;
        // A local file is instantaneous, but it still reports: the acceptance
        // path serves its canned package this way, and a panel that only ever
        // works over the network is a panel nothing on this box can check.
        if (progress) |p| p.emit(body.len, body.len);
        if (progress) |p| if (p.cancelled()) return error.Cancelled;
        return body;
    }

    const agent = std.unicode.utf8ToUtf16LeStringLiteral("Ghoztty-Update/1.0");
    const inet = w32.InternetOpenW(agent, w32.INTERNET_OPEN_TYPE_PRECONFIG, null, null, 0) orelse
        return error.InternetOpenFailed;

    // Cancel closes a handle from the GUI thread to abort whatever blocking
    // call the worker is in (T1244), so each close below is owned by whichever
    // side takes the handle back first - never both. Two phases: the SESSION
    // handle while the request is being opened (a server that accepts and
    // never answers holds `InternetOpenUrlW`, and closing the session ends
    // it), then the request handle for the reads.
    const abort: ?*update_progress.Abort = if (progress) |p| p.abort else null;
    var own_inet = true;
    defer if (own_inet) {
        _ = w32.InternetCloseHandle(inet);
    };
    if (abort) |a| {
        a.attach(@intFromPtr(inet));
        if (a.isRequested()) {
            own_inet = a.detach();
            return error.Cancelled;
        }
    }

    var url_buf: [2048]u16 = undefined;
    if (url.len >= url_buf.len) return error.UrlTooLong;
    const url_len = std.unicode.utf8ToUtf16Le(&url_buf, url) catch return error.UrlTooLong;
    url_buf[url_len] = 0;

    // No INTERNET_FLAG_SECURE: the scheme decides, exactly as the releases-list
    // fetch in App.zig does. The asset URL comes from the same https feed.
    const flags = w32.INTERNET_FLAG_NO_CACHE_WRITE | w32.INTERNET_FLAG_RELOAD;
    const opened = w32.InternetOpenUrlW(inet, @ptrCast(&url_buf), null, 0, flags, 0);
    if (abort) |a| if (!a.detach()) {
        // Cancel closed the session, and closing a WinINet handle closes the
        // handles opened under it, so `opened` is already gone too.
        own_inet = false;
        return error.Cancelled;
    };
    const conn = opened orelse return error.InternetOpenUrlFailed;
    if (abort) |a| a.attach(@intFromPtr(conn));
    defer {
        const ours = if (abort) |a| a.detach() else true;
        if (ours) _ = w32.InternetCloseHandle(conn);
    }

    // Content-Length, so the bar can be determinate. A server that will not
    // say leaves this 0 and the panel shows an indeterminate bar — the read
    // loop below is unchanged either way, since the cap is what bounds it.
    const total: u64 = blk: {
        var value: u32 = 0;
        var len: u32 = @sizeOf(u32);
        if (w32.HttpQueryInfoW(
            conn,
            w32.HTTP_QUERY_CONTENT_LENGTH | w32.HTTP_QUERY_FLAG_NUMBER,
            @ptrCast(&value),
            &len,
            null,
        ) == 0) break :blk 0;
        break :blk value;
    };

    var body: std.ArrayList(u8) = .empty;
    errdefer body.deinit(arena);
    if (progress) |p| p.emit(0, total);
    while (body.items.len < max_package_bytes) {
        try body.ensureUnusedCapacity(arena, 256 * 1024);
        const dst = body.unusedCapacitySlice();
        var bytes_read: u32 = 0;
        const want: u32 = @intCast(@min(dst.len, max_package_bytes - body.items.len));
        if (progress) |p| if (p.cancelled()) return error.Cancelled;
        if (w32.InternetReadFile(conn, dst.ptr, want, &bytes_read) == 0) {
            // A read that fails because Cancel closed its handle is the
            // user's answer, not a network fault.
            if (progress) |p| if (p.cancelled()) return error.Cancelled;
            return error.ReadFailed;
        }
        if (bytes_read == 0) break;
        body.items.len += bytes_read;
        if (progress) |p| p.emit(body.items.len, total);
    }
    // A closed handle can also end the loop as an empty read, which would
    // otherwise be judged against the Content-Length as a cut-off transfer.
    if (progress) |p| if (p.cancelled()) return error.Cancelled;

    // A connection that dies mid-transfer ends the loop exactly the way a
    // finished one does — `InternetReadFile` succeeds and reports 0 bytes —
    // so the only thing that can tell the two apart is the length the server
    // promised. Without this check a short body reaches `looksLikeMsi`, which
    // only inspects the leading compound-file signature, and a half-downloaded
    // package is staged and handed to msiexec after the app quits (T1243).
    if (isTruncated(body.items.len, total)) {
        log.warn(
            "update download: got {d} of {d} bytes from {s}; the transfer was cut short",
            .{ body.items.len, total, url },
        );
        return error.Truncated;
    }
    return body.items;
}

/// Whether a finished read loop got less than the server said it would send.
/// `total` of 0 is "no Content-Length" — an unknown, never a claim of zero —
/// and nothing can be concluded about a body measured against it.
pub fn isTruncated(received: u64, total: u64) bool {
    if (total == 0) return false;
    return received < total;
}

/// Delete what a previous update left behind: the applier copy, sidelined
/// images, and staged packages. Called at startup, where "still in use" is
/// the normal answer for a holder that has not restarted yet — every failure
/// here is ignored on purpose, and the next launch tries again.
///
/// `keep` is the package the pending offer still names (T1934). Sweeping it
/// too meant a launch could never install what was already downloaded: the
/// record's path failed its `access` check and the app fetched the same
/// package again before it could offer anything.
pub fn sweep(alloc: Allocator, keep: ?[]const u8) void {
    if (comptime builtin.os.tag != .windows) return;

    var arena_state = std.heap.ArenaAllocator.init(alloc);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    // Staged packages and the applier copy: everything in the staging dir is
    // ours and disposable once no update is in flight.
    if (stagingDir(arena)) |dir| {
        var d = std.fs.cwd().openDir(dir, .{ .iterate = true }) catch return;
        defer d.close();
        var it = d.iterate();
        const keep_name: ?[]const u8 = if (keep) |k| std.fs.path.basename(k) else null;
        var retry: std.ArrayListUnmanaged([]const u8) = .empty;
        while (it.next() catch null) |entry| {
            if (entry.kind != .file) continue;
            if (keep_name) |k| if (std.ascii.eqlIgnoreCase(entry.name, k)) continue;
            d.deleteFile(entry.name) catch |err| {
                // Said, not swallowed (T3429): a leftover that outlives every
                // launch used to leave nothing to read.
                log.info("update sweep: {s} still in use ({s})", .{ entry.name, @errorName(err) });
                if (update_apply.isApplierImage(entry.name)) {
                    const owned = arena.dupe(u8, entry.name) catch continue;
                    retry.append(arena, owned) catch continue;
                }
                continue;
            };
        }
        if (retry.items.len > 0) retryApplierDelete(dir, retry.items);
    } else |_| {}

    // Sidelined images beside the running exe.
    const exe = internal_os.self_exe.productExePathAlloc(arena) catch return;
    const install_dir = std.fs.path.dirname(exe) orelse return;
    var d = std.fs.cwd().openDir(install_dir, .{ .iterate = true }) catch return;
    defer d.close();
    var it = d.iterate();
    while (it.next() catch null) |entry| {
        if (entry.kind != .file) continue;
        if (!update_apply.isSidelined(entry.name)) continue;
        if (d.deleteFile(entry.name)) |_| {
            log.info("update sweep: removed leftover {s}", .{entry.name});
        } else |_| {
            // A holder is still running out of it. Next launch.
        }
    }
}

/// How long the background retry keeps trying an applier copy the launch sweep
/// could not delete (T3429), and how often.
const applier_retry_total_ms: u64 = 30 * std.time.ms_per_s;
const applier_retry_step_ms: u64 = 500;

/// Keep trying to delete the applier copies the launch sweep found in use, on
/// a detached thread (T3429). After an update the applier relaunches the app
/// and only then exits, so the relaunched app's sweep always finds it running;
/// and a launch that comes right after it exits can still find its image held
/// for a moment by a scanner. Either way the copy used to sit there until the
/// NEXT launch. Only applier images are retried, never a package: a package
/// name could be re-staged by the update check this launch is about to start.
/// Best effort throughout - a thread that cannot start leaves the old
/// next-launch behaviour.
fn retryApplierDelete(dir: []const u8, names: []const []const u8) void {
    const gpa = std.heap.page_allocator;
    const job = gpa.create(RetryJob) catch return;
    job.* = .{ .dir = gpa.dupe(u8, dir) catch {
        gpa.destroy(job);
        return;
    } };
    for (names) |n| {
        if (job.count == job.names.len) break;
        job.names[job.count] = gpa.dupe(u8, n) catch continue;
        job.count += 1;
    }
    const t = std.Thread.spawn(thread_stack.config, RetryJob.run, .{job}) catch {
        job.deinit();
        return;
    };
    t.detach();
}

const RetryJob = struct {
    dir: []const u8,
    names: [4]?[]const u8 = .{ null, null, null, null },
    count: usize = 0,

    fn deinit(self: *RetryJob) void {
        const gpa = std.heap.page_allocator;
        for (self.names[0..self.count]) |n| if (n) |s| gpa.free(s);
        gpa.free(self.dir);
        gpa.destroy(self);
    }

    fn run(self: *RetryJob) void {
        defer self.deinit();
        var waited: u64 = 0;
        while (waited < applier_retry_total_ms) {
            std.Thread.sleep(applier_retry_step_ms * std.time.ns_per_ms);
            waited += applier_retry_step_ms;
            var d = std.fs.cwd().openDir(self.dir, .{}) catch return;
            defer d.close();
            var left: usize = 0;
            for (&self.names) |*slot| {
                const n = slot.* orelse continue;
                if (d.deleteFile(n)) |_| {
                    log.info("update sweep: removed {s} after {d}ms", .{ n, waited });
                    std.heap.page_allocator.free(n);
                    slot.* = null;
                } else |err| switch (err) {
                    error.FileNotFound => {
                        std.heap.page_allocator.free(n);
                        slot.* = null;
                    },
                    else => left += 1,
                }
            }
            if (left == 0) return;
        }
        for (self.names) |slot| if (slot) |n|
            log.info("update sweep: {s} still in use after {d}ms; the next launch tries again", .{ n, applier_retry_total_ms });
    }
};

// =============================================================================
// Arming
// =============================================================================

/// Spawn the applier for a staged package. Returns false when the applier
/// could not be started, which is a REFUSED update rather than a degraded one:
/// unlike the relaunch guard (whose absence only removes a safety net), an
/// applier that never runs while the app quits anyway would close the user's
/// terminal and install nothing.
///
/// The error comes back to the caller (T2322) because the user is owed the
/// reason: a click on "Install and Restart" that only reached the log looked
/// like a click that did nothing at all.
///
/// `report` says who asked and from which version (T2344), so that an install
/// msiexec refuses is told by the reopened app the way that person is owed it.
pub fn arm(alloc: Allocator, msi_path: []const u8, report_spec: update_apply.ReportSpec) anyerror!void {
    if (comptime builtin.os.tag != .windows) return error.Unsupported;
    armImpl(alloc, msi_path, report_spec) catch |err| {
        log.err("update apply: NOT armed err={} (nothing installed, app stays up)", .{err});
        return err;
    };
}

/// DEBUG-ONLY seam (T2322): make `arm` fail with the error the 2026-10-26
/// report hit (`AccessDenied`, an applier image a leftover held), so the
/// acceptance script can drive the shipping failure report from a real click.
/// Same shape as `GHOZTTY_UPDATE_MSI_CODE`; compiled out of every release.
const arm_fail_seam_var = "GHOZTTY_UPDATE_ARM_FAIL";

fn forcedArmFailure(arena: Allocator) bool {
    if (comptime builtin.mode != .Debug) return false;
    const raw = std.process.getEnvVarOwned(arena, arm_fail_seam_var) catch return false;
    return std.mem.eql(u8, std.mem.trim(u8, raw, " \t\r\n"), "1");
}

fn armImpl(alloc: Allocator, msi_path: []const u8, report_spec: update_apply.ReportSpec) !void {
    const windows = std.os.windows;

    var arena_state = std.heap.ArenaAllocator.init(alloc);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    if (forcedArmFailure(arena)) {
        log.warn("update apply: {s}=1; failing the arm", .{arm_fail_seam_var});
        return error.AccessDenied;
    }

    // The exe to relaunch is resolved NOW: after the upgrade there is no app
    // left to ask, and `productExePathAlloc` is the same resolution the
    // relaunch guard and the holder spawn use (and the one that refuses to
    // self-spawn a test binary).
    const exe = try internal_os.self_exe.productExePathAlloc(arena);

    // T3393: msiexec acts on the PRODUCT the package names, wherever it is
    // registered, not on this exe. Refuse unless that is this copy.
    try checkTarget(arena, msi_path, exe);

    const dir = try stagingDir(arena);
    const pid = w32.GetCurrentProcessId();
    const applier = try stageApplier(arena, exe, dir, pid);
    var spec_buf: [2 * std.fs.max_path_bytes + 32]u8 = undefined;
    const spec = try update_apply.formatSpec(&spec_buf, .{
        .pid = pid,
        .msi = msi_path,
        .exe = exe,
    });

    // The child inherits our environment, so the variable is set on US across
    // the spawn and removed straight after — one call each way, versus
    // rebuilding an entire environment block.
    const name_w = try std.unicode.utf8ToUtf16LeAllocZ(arena, env_var);
    const spec_w = try std.unicode.utf8ToUtf16LeAllocZ(arena, spec);
    if (w32.SetEnvironmentVariableW(name_w.ptr, spec_w.ptr) == 0) return error.SetEnvFailed;
    defer _ = w32.SetEnvironmentVariableW(name_w.ptr, null);

    var report_buf: [96]u8 = undefined;
    const report_w = try std.unicode.utf8ToUtf16LeAllocZ(arena, update_apply.formatReportSpec(&report_buf, report_spec));
    const report_name_w = try std.unicode.utf8ToUtf16LeAllocZ(arena, update_apply.report_env_var);
    if (w32.SetEnvironmentVariableW(report_name_w.ptr, report_w.ptr) == 0) return error.SetEnvFailed;
    defer _ = w32.SetEnvironmentVariableW(report_name_w.ptr, null);

    const cmd = try std.fmt.allocPrint(arena, "\"{s}\"", .{applier});
    const cmd_w = try std.unicode.utf8ToUtf16LeAllocZ(arena, cmd);

    // Detached, windowless, and OUT of this app's job object: a job teardown
    // kills every member at once, and an applier that dies with the app it is
    // waiting for installs nothing (T524's lesson, paid for by four production
    // relaunch guards). No CREATE_NEW_PROCESS_GROUP — that flag is inherited
    // all the way down and would disable Ctrl-C in every pane of the
    // relaunched app (T84).
    const spawned = try job_spawn.spawnEscapingJob(
        arena,
        cmd_w.ptr,
        job_spawn.DETACHED_PROCESS | job_spawn.CREATE_NO_WINDOW,
        "update applier",
    );
    const applier_pid = w32.GetProcessId(spawned.pi.hProcess);
    windows.CloseHandle(spawned.pi.hProcess);
    windows.CloseHandle(spawned.pi.hThread);

    log.warn(
        "update apply: ARMED (applier pid {d} waiting on app pid {d}; package {s}; escape={s})",
        .{ applier_pid, pid, msi_path, spawned.tier.name() },
    );
}

/// DEBUG-ONLY seam (T3393): enforce the target guard even while
/// `GHOZTTY_UPDATE_MSI_CODE` is set (see `update_target.enforced`).
const target_enforce_seam_var = "GHOZTTY_UPDATE_TARGET_ENFORCE";

/// Refuse to arm when the package's product is not installed at `exe`'s
/// folder (T3393). The refusal is `error.NotTheInstalledCopy`, which the app
/// reports in its arm-failure dialog; nothing is spawned and the app stays up.
fn checkTarget(arena: Allocator, msi_path: []const u8, exe: []const u8) !void {
    const verdict = update_target_msi.check(arena, msi_path, exe);
    var buf: [2 * std.fs.max_path_bytes + 160]u8 = undefined;
    const exe_dir = std.fs.path.dirnameWindows(exe) orelse exe;
    const why = update_target.describe(&buf, verdict, exe_dir);
    if (verdict.allows()) {
        log.info("update apply: target ok - {s}", .{why});
        return;
    }
    const debug = comptime builtin.mode == .Debug;
    const enforce = update_target.enforced(
        debug,
        debug and forcedCode(arena) != null,
        debug and envIsOne(arena, target_enforce_seam_var),
    );
    if (!enforce) {
        log.warn("update apply: target would be REFUSED ({s}) - advisory only, {s} is set and msiexec will not run", .{ why, code_seam_var });
        return;
    }
    log.err("update apply: REFUSED - {s}; nothing armed, nothing installed", .{why});
    return error.NotTheInstalledCopy;
}

fn envIsOne(arena: Allocator, name: []const u8) bool {
    const raw = std.process.getEnvVarOwned(arena, name) catch return false;
    return std.mem.eql(u8, std.mem.trim(u8, raw, " \t\r\n"), "1");
}

/// Copy `exe` to the applier path and return it. A fresh copy every time: an
/// applier left over from a previous update is the OLD build, and the one
/// thing it must be able to do correctly is the choreography this build just
/// wrote.
///
/// When the usual name cannot be replaced — a leftover applier is still
/// RUNNING out of it, and Windows will not overwrite a running image — the
/// copy goes to a per-pid name instead (T2321). Before this, one applier that
/// failed to exit turned every later Install Update into `NOT armed
/// err=error.AccessDenied` until a reboot. The leftover is not killed: it may
/// be mid-install, and the launch sweep removes it once it is gone.
fn stageApplier(arena: Allocator, exe: []const u8, dir: []const u8, pid: u32) ![]const u8 {
    var name_buf: [64]u8 = undefined;
    const usual = try std.fmt.allocPrint(arena, "{s}\\{s}", .{ dir, try update_apply.applierName(&name_buf, null) });
    std.fs.cwd().deleteFile(usual) catch {};
    if (std.fs.copyFileAbsolute(exe, usual, .{})) |_| {
        return usual;
    } else |err| {
        const fallback = try std.fmt.allocPrint(arena, "{s}\\{s}", .{ dir, try update_apply.applierName(&name_buf, pid) });
        log.warn(
            "update apply: {s} could not be replaced ({}) - a leftover applier is probably still running it; arming {s} instead",
            .{ usual, err, fallback },
        );
        std.fs.cwd().deleteFile(fallback) catch {};
        try std.fs.copyFileAbsolute(exe, fallback, .{});
        return fallback;
    }
}

// =============================================================================
// The applier
// =============================================================================

/// Called from `main` before anything else exists. Null ⇒ this is a normal
/// start; a value ⇒ this process was an applier and `main` must exit with it.
pub fn runFromEnv(alloc: Allocator) ?u8 {
    if (comptime builtin.os.tag != .windows) return null;

    const raw = std.process.getEnvVarOwned(alloc, env_var) catch return null;
    defer alloc.free(raw);
    if (raw.len == 0) return null;

    const spec = update_apply.parseSpec(raw) orelse {
        log.warn("update apply: malformed {s}='{s}'; doing nothing", .{ env_var, raw });
        return 2;
    };
    return run(alloc, spec);
}

fn run(alloc: Allocator, spec: update_apply.Spec) u8 {
    const windows = std.os.windows;
    log.warn("update apply: waiting for app pid {d} to exit", .{spec.pid});

    // A pid we cannot open is a pid that is already gone (or one we may not
    // touch); either way there is nothing to wait for.
    if (OpenProcess(SYNCHRONIZE, windows.FALSE, spec.pid)) |h| {
        defer windows.CloseHandle(h);
        var waited: i64 = 0;
        while (waited < max_app_wait_ms) {
            if (w32.WaitForSingleObject(h, poll_ms) == w32.WAIT_OBJECT_0) break;
            waited += poll_ms;
        } else {
            // Still running after the cap. Installing over a live app would
            // half-replace it; leaving the package staged is recoverable.
            log.err("update apply: app pid {d} still alive after {d}ms; not installing", .{ spec.pid, waited });
            // Loud, not just logged (T1206). The user consented to an update
            // and closed their terminal for it; "nothing happened" is not an
            // outcome they can act on.
            var buf: [update_apply.max_failure_message]u8 = undefined;
            report(update_apply.describeAppStillRunning(&buf));
            return 1;
        }
    }

    var arena_state = std.heap.ArenaAllocator.init(alloc);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    // An applier running out of the directory it is about to clear would
    // rename ITSELF aside and then relaunch a path that no longer exists —
    // the user's terminal, deleted by its own updater. `arm` always spawns a
    // copy in the staging directory, so this can only be reached by driving
    // the environment variable by hand; it is checked anyway, because the
    // consequence is the one failure this code must never have.
    const install_dir = std.fs.path.dirname(spec.exe);
    if (install_dir) |dir| {
        if (runningInside(arena, dir)) {
            log.err(
                "update apply: refusing to install into {s} — this applier is running from there; " ++
                    "`arm` spawns a copy in the staging directory for exactly this reason",
                .{dir},
            );
            _ = relaunch(arena, spec.exe);
            return 1;
        }
        clearInstallDir(arena, dir);
    }

    const log_path = installLogPath(arena, spec.msi);
    const code = runMsiexec(arena, spec.msi, log_path);
    if (code == 0) {
        log.warn("update apply: msiexec succeeded", .{});
        std.fs.cwd().deleteFile(spec.msi) catch {};
    } else {
        log.err("update apply: msiexec exited {d}; relaunching the build that was already here", .{code});
    }

    // A failure is handed to the app BEFORE it is relaunched (T2344), so the
    // reopened app finds it at startup and tells it in its own window.
    const handed_to = if (code != 0) leaveFailureMarker(arena, code, log_path) else null;

    // Relaunch on every path. A failed install must still give the user their
    // terminal back — the worst outcome is the version they already had.
    const relaunched = relaunch(arena, spec.exe);

    // Then SAY what happened, when it was not what the user asked for (T1206).
    // The reopened app says it when it can: this process is windowless and
    // may not take the foreground, so a modal from here opens behind the
    // terminal it just reopened - on 2026-10-26 nobody saw one. Only when
    // there is no reopened app to say it does this process raise its own,
    // after taking the marker back so a later launch does not repeat it.
    if (code != 0) {
        if (relaunched and handed_to != null) {
            log.warn("update apply: failure handed to the reopened app ({s}); exiting", .{handed_to.?});
        } else {
            if (handed_to) |path| std.fs.cwd().deleteFile(path) catch {};
            var buf: [update_apply.max_failure_message]u8 = undefined;
            report(update_apply.describeFailure(&buf, code, log_path));
        }
    }
    return if (code == 0 and relaunched) 0 else 1;
}

/// `%LOCALAPPDATA%\ghoztty\update-failed[-debug]`: where the applier leaves a
/// failure for the reopened app (T2344), beside the `update-reopen` marker.
pub fn failureMarkerPath(alloc: Allocator) ?[]u8 {
    const dir = std.process.getEnvVarOwned(alloc, "LOCALAPPDATA") catch return null;
    defer alloc.free(dir);
    return std.fs.path.join(alloc, &.{
        dir,
        "ghoztty",
        update_apply.failureMarkerName(build_config.is_debug),
    }) catch null;
}

/// Write the failure marker and return its path, or null when it could not
/// be written - the caller then reports the failure itself, so a marker that
/// is lost never makes the failure silent.
fn leaveFailureMarker(arena: Allocator, code: u32, log_path: []const u8) ?[]const u8 {
    const raw = std.process.getEnvVarOwned(arena, update_apply.report_env_var) catch "";
    const report_spec = update_apply.parseReportSpec(raw);
    const path = failureMarkerPath(arena) orelse return null;
    var buf: [std.fs.max_path_bytes + 128]u8 = undefined;
    const line = update_apply.formatFailureMarker(&buf, .{
        .origin = report_spec.origin,
        .code = code,
        .at_ms = std.time.milliTimestamp(),
        .from_version = report_spec.from_version,
        .log_path = log_path,
    });
    if (line.len == 0) return null;
    if (std.fs.path.dirname(path)) |dir| std.fs.cwd().makePath(dir) catch {};
    const f = std.fs.createFileAbsolute(path, .{ .truncate = true }) catch |err| {
        log.err("update apply: could not write the failure marker {s} err={}; reporting here instead", .{ path, err });
        return null;
    };
    defer f.close();
    f.writeAll(line) catch return null;
    log.warn("update apply: failure marker written origin={t} code={d} -> {s}", .{ report_spec.origin, code, path });
    return path;
}

/// Rename any image msiexec cannot overwrite out of the way. See the module
/// header: the alternative is killing the user's PTY holders.
fn clearInstallDir(arena: Allocator, install_dir: []const u8) void {
    const stamp: u64 = @intCast(@max(0, std.time.timestamp()));
    for (install_images) |name| {
        const path = std.fmt.allocPrint(arena, "{s}\\{s}", .{ install_dir, name }) catch continue;
        if (!isLocked(path)) continue;
        var side_buf: [std.fs.max_path_bytes + 32]u8 = undefined;
        const side = update_apply.sidelineName(&side_buf, path, stamp) catch continue;
        // A running image: MoveFileExW (DELETE access only), stated rather
        // than inherited from std. `Dir.rename` would open it for writing,
        // which `isLocked` just watched fail (T4166, move_image.zig).
        if (move_image.moveAbsolute(path, side, .{})) |_| {
            log.warn("update apply: {s} is in use; renamed it aside so msiexec can write a fresh one", .{name});
        } else |err| {
            log.err("update apply: {s} is in use and could not be renamed ({}); the install may need a reboot", .{ name, err });
        }
    }
}

/// True if THIS process's image lives in `dir`. `selfExePathAlloc` rather than
/// `productExePathAlloc`: the question is where the running bytes are, not
/// which product they belong to. Compared case-insensitively, because Windows
/// paths are.
fn runningInside(arena: Allocator, dir: []const u8) bool {
    const self_path = std.fs.selfExePathAlloc(arena) catch return false;
    const self_dir = std.fs.path.dirname(self_path) orelse return false;
    return std.ascii.eqlIgnoreCase(self_dir, dir);
}

/// True if the file cannot be opened for writing — which, for a file in
/// INSTALLDIR, means a process is running that image. A file that does not
/// exist is not locked (msiexec will simply create it).
fn isLocked(path: []const u8) bool {
    const f = std.fs.cwd().openFile(path, .{ .mode = .read_write }) catch |err| switch (err) {
        error.FileNotFound => return false,
        else => return true,
    };
    f.close();
    return false;
}

/// DEBUG-ONLY seam: the msiexec exit code to act on WITHOUT running msiexec.
///
/// It exists because the outcome this module's reporting was built for — 1618,
/// a transaction that could not start because another one holds the Windows
/// Installer — cannot be manufactured from outside msiexec. A user-created
/// `Global\_MSIExecute` does not collide (measured, 2026-09-01: msiexec ran
/// straight past it), and the only other way to hold that mutex is a real
/// installation running on the box, which an acceptance script may not start.
/// So the shipping reporter, the shipping message and the shipping dialog are
/// driven with the shipping code, and only the process that produced the code
/// is stubbed. Same shape and same reasoning as `GHOZTTY_STARTUP_FAIL` in
/// `App.run`; compiled out of every release build.
const code_seam_var = "GHOZTTY_UPDATE_MSI_CODE";

fn forcedCode(arena: Allocator) ?u32 {
    if (comptime builtin.mode != .Debug) return null;
    const raw = std.process.getEnvVarOwned(arena, code_seam_var) catch return null;
    return std.fmt.parseInt(u32, std.mem.trim(u8, raw, " \t\r\n"), 10) catch null;
}

/// Where msiexec's verbose log goes: beside the staged package, so the dialog
/// can point at a path that exists whether or not the install got anywhere.
/// Resolved by the caller rather than inside `runMsiexec`, because the failure
/// message has to name the same file msiexec was told to write.
fn installLogPath(arena: Allocator, msi_path: []const u8) []const u8 {
    const dir = std.fs.path.dirname(msi_path) orelse ".";
    return std.fmt.allocPrint(arena, "{s}\\install.log", .{dir}) catch
        "%LOCALAPPDATA%\\ghoztty\\updates\\install.log";
}

/// Put `text` on screen and keep it there until it is read.
///
/// The applier has no App, no window and no message loop — it is a bare copy
/// of ghoztty.exe running out of the staging directory — which is exactly the
/// state `showStandalone` exists for (`startup_error.zig` next door is in the
/// same position for the same reason). Modal on purpose: the defect being
/// fixed is a window that closed before anyone could read it.
///
/// But BOUNDED (T2321): the modal is the last thing between this process and
/// its exit, and on 2026-10-26 nobody ever saw it - so the applier stayed
/// resident for 26 hours, holding its own image locked against every later
/// update. After `update_apply.report_timeout_ms` the dialog dismisses itself
/// and the applier exits.
fn report(text: []const u8) void {
    if (comptime builtin.os.tag != .windows) return;
    log.err("update apply: {s}", .{text});

    var wbuf: [update_apply.max_failure_message * 2]u16 = undefined;
    const n = std.unicode.utf8ToUtf16Le(wbuf[0 .. wbuf.len - 1], text) catch return;
    wbuf[n] = 0;
    var seam_buf: [64]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&seam_buf);
    const timeout = forcedReportTimeout(fba.allocator()) orelse update_apply.report_timeout_ms;
    const result = ConfirmDialog.showStandalone(null, ConfirmDialog.standaloneScale(), .{
        .title = std.unicode.utf8ToUtf16LeStringLiteral(update_apply.failure_title),
        .text = wbuf[0..n :0],
        .style = .ok_only,
        .icon = .warning,
        .timeout_ms = timeout,
    });
    // On an OK-only box `.cancel` is produced by the timeout alone.
    if (result == .cancel) log.warn("update apply: failure dialog unanswered after {d}ms; dismissed it and exiting", .{timeout});
}

/// DEBUG-ONLY seam: the failure dialog's timeout in ms, so an acceptance run
/// can watch the applier exit on its own without waiting ten minutes. Same
/// shape as `GHOZTTY_UPDATE_MSI_CODE` below; compiled out of every release.
const report_timeout_seam_var = "GHOZTTY_UPDATE_REPORT_TIMEOUT_MS";

fn forcedReportTimeout(arena: Allocator) ?u32 {
    if (comptime builtin.mode != .Debug) return null;
    const raw = std.process.getEnvVarOwned(arena, report_timeout_seam_var) catch return null;
    return std.fmt.parseInt(u32, std.mem.trim(u8, raw, " \t\r\n"), 10) catch null;
}

/// Run msiexec and return its exit code (or a non-zero stand-in when it could
/// not be run or did not finish).
fn runMsiexec(arena: Allocator, msi_path: []const u8, log_path: []const u8) u32 {
    const windows = std.os.windows;

    if (forcedCode(arena)) |code| {
        log.warn("update apply: {s}={d}; msiexec not run", .{ code_seam_var, code });
        return code;
    }

    var cmd_buf: [2 * std.fs.max_path_bytes + 128]u8 = undefined;
    const cmd = update_apply.msiexecCommandLine(&cmd_buf, msi_path, log_path) catch return 1602;
    const cmd_w = std.unicode.utf8ToUtf16LeAllocZ(arena, cmd) catch return 1602;

    log.warn("update apply: {s}", .{cmd});

    // msiexec must not join a job that could take it down mid-install, for the
    // same reason the applier itself escaped one.
    const spawned = job_spawn.spawnEscapingJob(arena, cmd_w.ptr, 0, "msiexec") catch |err| {
        log.err("update apply: could not start msiexec err={}", .{err});
        return 1601;
    };
    defer windows.CloseHandle(spawned.pi.hProcess);
    defer windows.CloseHandle(spawned.pi.hThread);

    if (w32.WaitForSingleObject(spawned.pi.hProcess, max_msiexec_ms) != w32.WAIT_OBJECT_0) {
        log.err("update apply: msiexec did not finish within {d}ms", .{max_msiexec_ms});
        return 1618; // ERROR_INSTALL_ALREADY_RUNNING, the closest true thing.
    }
    var code: u32 = 1603;
    if (GetExitCodeProcess(spawned.pi.hProcess, &code) == 0) return 1603;
    // 3010 is "success, a reboot would be nice" — not a failure, and with
    // /norestart the only way the user hears about it at all.
    if (code == 3010) return 0;
    return code;
}

fn relaunch(arena: Allocator, exe: []const u8) bool {
    const windows = std.os.windows;

    // The relaunched app must NOT be an applier in turn, and its shells have
    // no use for how this install was to be reported.
    const name_w = std.unicode.utf8ToUtf16LeAllocZ(arena, env_var) catch return false;
    _ = w32.SetEnvironmentVariableW(name_w.ptr, null);
    if (std.unicode.utf8ToUtf16LeAllocZ(arena, update_apply.report_env_var)) |report_name_w| {
        _ = w32.SetEnvironmentVariableW(report_name_w.ptr, null);
    } else |_| {}

    const cmd = std.fmt.allocPrint(arena, "\"{s}\"", .{exe}) catch return false;
    const cmd_w = std.unicode.utf8ToUtf16LeAllocZ(arena, cmd) catch return false;

    const spawned = job_spawn.spawnEscapingJob(arena, cmd_w.ptr, job_spawn.DETACHED_PROCESS, "update relaunch") catch {
        log.err("update apply: relaunch of {s} FAILED", .{exe});
        return false;
    };
    const pid = w32.GetProcessId(spawned.pi.hProcess);
    windows.CloseHandle(spawned.pi.hProcess);
    windows.CloseHandle(spawned.pi.hThread);
    log.warn("update apply: relaunched {s} as pid {d} (escape={s})", .{ exe, pid, spawned.tier.name() });
    return true;
}

const SYNCHRONIZE: std.os.windows.DWORD = 0x00100000;

extern "kernel32" fn OpenProcess(
    dwDesiredAccess: std.os.windows.DWORD,
    bInheritHandle: std.os.windows.BOOL,
    dwProcessId: std.os.windows.DWORD,
) callconv(.winapi) ?std.os.windows.HANDLE;

extern "kernel32" fn GetExitCodeProcess(
    hProcess: std.os.windows.HANDLE,
    lpExitCode: *u32,
) callconv(.winapi) std.os.windows.BOOL;

// =============================================================================
// Tests
// =============================================================================

const testing = std.testing;

test "the staging directory is per lineage" {
    if (builtin.os.tag != .windows) return error.SkipZigTest;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const dir = try stagingDir(arena.allocator());
    try testing.expect(std.mem.indexOf(u8, dir, "\\ghoztty\\") != null);
    if (build_config.is_debug) {
        try testing.expect(std.mem.endsWith(u8, dir, "updates-debug"));
    } else {
        try testing.expect(std.mem.endsWith(u8, dir, "\\updates"));
    }
}

test "isLocked says no for a file that is not there" {
    if (builtin.os.tag != .windows) return error.SkipZigTest;
    try testing.expect(!isLocked("C:\\this\\path\\does\\not\\exist\\ghoztty.exe"));
}

test "every image an update replaces is considered for sidelining" {
    // The list is the contract with dist/windows-installer/build-msi.sh: the
    // three files it puts in INSTALLDIR are the three that can be locked.
    try testing.expectEqual(@as(usize, 3), install_images.len);
    for ([_][]const u8{ "ghoztty.exe", "ghoztty.com", "ghoztty-agent.exe" }) |want| {
        var found = false;
        for (install_images) |got| {
            if (std.mem.eql(u8, got, want)) found = true;
        }
        try testing.expect(found);
    }
}

test "a body short of its Content-Length is truncated" {
    // The exact shape the fix exists for: the server promised 12 MB, the
    // connection died after 2 MB, and the read loop ended cleanly.
    try testing.expect(isTruncated(2 * 1024 * 1024, 12 * 1024 * 1024));
    try testing.expect(isTruncated(0, 1));
}

test "a complete body is not truncated" {
    try testing.expect(!isTruncated(12 * 1024 * 1024, 12 * 1024 * 1024));
    // More than promised is somebody else's problem — a package that verifies
    // is still a package, and calling this truncated would be a lie.
    try testing.expect(!isTruncated(13, 12));
}

test "no Content-Length means nothing to compare against" {
    // `total == 0` is "the server would not say", not "the server said zero",
    // so no body measured against it can be called short.
    try testing.expect(!isTruncated(0, 0));
    try testing.expect(!isTruncated(12 * 1024 * 1024, 0));
}
