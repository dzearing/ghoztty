const App = @import("App.zig");

const std = @import("std");
const thread_stack = @import("../../os/thread_stack.zig");
const apprt = @import("../../apprt.zig");
const configpkg = @import("../../config.zig");
const CoreApp = @import("../../App.zig");
const CoreSurface = @import("../../Surface.zig");
const internal_os = @import("../../os/main.zig");
const font_discovery = @import("../../font/main.zig").discovery;
const AgentIntegration = @import("AgentIntegration.zig");
const WhatsNewWindow = @import("WhatsNewWindow.zig");
const ShortcutGuideWindow = @import("ShortcutGuideWindow.zig");
const SettingsWindow = @import("SettingsWindow.zig");
const relay_suspend = @import("../../remote/relay_suspend.zig");
const AgentIntegrationsDialog = @import("AgentIntegrationsDialog.zig");
const ConfirmDialog = @import("ConfirmDialog.zig");
const pane_restart = @import("pane_restart.zig");
const restart_shell = @import("restart_shell.zig");
const DarkMode = @import("DarkMode.zig");
const bell_audio = @import("bell_audio.zig");
const PathInstaller = @import("PathInstaller.zig");
const ArpOrphanSweep = @import("ArpOrphanSweep.zig");
const IpcRegistry = @import("IpcRegistry.zig");
const IpcServer = @import("IpcServer.zig");
const IpcSessionAwait = @import("ipc_session_await.zig");
const MachineChooser = @import("MachineChooser.zig");
const SessionRoster = @import("SessionRoster.zig");
const window_title_owner = @import("window_title_owner.zig");
const hero_math = @import("hero_math.zig");
const SessionCpuProbe = @import("SessionCpuProbe.zig");
const ChooserLoad = @import("chooser_load_conn.zig");
const SessionRosterProbe = @import("SessionRosterProbe.zig");
const DirectoryProbe = @import("DirectoryProbe.zig");
const relay_directory = @import("../../remote/relay_directory.zig");
const relay_signin = @import("../../remote/relay_signin.zig");
const RestoreAllLocal = @import("RestoreAllLocal.zig");
const RestoreAllRelay = @import("RestoreAllRelay.zig");
const ActivityMonitor = @import("ActivityMonitor.zig");
const RelayAccountRow = @import("RelayAccountRow.zig");
const ShareMachineRow = @import("ShareMachineRow.zig");
const brush_cache = @import("brush_cache.zig");
const system_colors = @import("system_colors.zig");
const RenameDialog = @import("RenameDialog.zig");
const BannerDialog = @import("BannerDialog.zig");
const QuickTerminal = @import("QuickTerminal.zig");
const FrameClock = @import("FrameClock.zig");
const lab_plant = @import("lab_plant.zig");
const window_mode = @import("window_mode.zig");
const workspace_host = @import("workspace_host.zig");
const PaneView = @import("PaneView.zig");
const CloseUndo = @import("CloseUndo.zig");
const Surface = @import("Surface.zig");
const Scrollbar = @import("Scrollbar.zig");
const BannerOverlay = @import("BannerOverlay.zig").BannerOverlay;
const ViewerPane = @import("ViewerPane.zig");
const ViewerNavBar = @import("ViewerNavBar.zig");
const ViewerFindBar = @import("ViewerFindBar.zig");
const ViewerTOCPanel = @import("ViewerTOCPanel.zig");
const webview2 = @import("webview2.zig");
const Window = @import("Window.zig");
const PaneSidebar = @import("PaneSidebar.zig");
const desk_palette = @import("desk_palette.zig");
const pane_sidebar_order = @import("pane_sidebar_order.zig");
const pane_sidebar = @import("pane_sidebar.zig");
const pane_sidebar_window_order = @import("pane_sidebar_window_order.zig");
const pane_sidebar_add = @import("pane_sidebar_add.zig");
const dial_failure = @import("dial_failure.zig");
const relay_dial = @import("../../remote/relay_dial.zig");
const relay_signout = @import("relay_signout.zig");
const relay_manifest_mod = @import("relay_manifest.zig");
const RelayWindowRestore = @import("RelayWindowRestore.zig");
const tcp_dial = @import("../../remote/tcp_dial.zig");
const LocalAgent = @import("LocalAgent.zig");
const MachineConnectionPool = @import("MachineConnectionPool.zig");
const remote_connection = @import("../../remote/connection.zig");
const protocol = @import("../../remote/protocol.zig");
const tab_color = @import("tab_color.zig");
const color_math = @import("color_math.zig");
const clipboard_open = @import("clipboard_open.zig");
const IpcHandlers = @import("IpcHandlers.zig");
const SplitTree = @import("../../datastruct/split_tree.zig").SplitTree;
const update_check = @import("update_check.zig");
const update_badge = @import("update_badge.zig");
const install_location = @import("install_location.zig");
const update_apply = @import("update_apply.zig");
const update_auto_apply = @import("update_auto_apply.zig");
const update_install = @import("update_install.zig");
const quit_deadline = @import("quit_deadline.zig");
const update_sbs = @import("update_sbs.zig");
const msi_migrate = @import("msi_migrate.zig");
const portable_migrate = @import("portable_migrate.zig");
const config_watch = @import("config_watch.zig");
const update_reopen = @import("update_reopen.zig");
const app_restart = @import("app_restart.zig");
const update_progress = @import("update_progress.zig");
const UpdateProgress = @import("UpdateProgress.zig");
const install_prepare = @import("install_prepare.zig");
const install_maintenance = @import("install_maintenance.zig");
const install_restart = @import("install_restart.zig");
const utf16_text = @import("utf16_text.zig");
const tray_notify = @import("tray_notify.zig");
const remote_session = @import("remote_session.zig");
const display_state = @import("display_state.zig");
const occlusion = @import("occlusion.zig");
const low_power = @import("../../renderer/low_power.zig");
const comp_overlay = @import("../../renderer/comp_overlay.zig");
const msg_timer = @import("msg_timer.zig");
const orphan_notify = @import("orphan_notify.zig");
const exit_reason = @import("exit_reason.zig");
const exit_ledger = @import("../../os/exit_ledger.zig");
const crash_reopen = @import("crash_reopen.zig");
const crash_auto_send = @import("crash_auto_send.zig");
const hang_watchdog = @import("hang_watchdog.zig");
const crash = @import("../../crash/main.zig");
const palette_order = @import("palette_order.zig");
const session_layout = @import("session_layout.zig");
const pane_stash = @import("pane_stash.zig");
const pane_tabs = @import("pane_tabs.zig");
const layout_refresh = @import("layout_refresh.zig");
const layout_cost = @import("layout_cost.zig");
const layout_blobs = @import("layout_blobs.zig");
const restore_frame = @import("restore_frame.zig");
const window_placement = @import("window_placement.zig");
const agent_recovery = @import("agent_recovery.zig");
const restore_retry = @import("restore_retry.zig");
const restore_pacing = @import("restore_pacing.zig");
const restore_pane_verdict = @import("restore_pane_verdict.zig");
const resolve_defer = @import("resolve_defer.zig");
const persistence_notice = @import("persistence_notice.zig");
const restore_placeholder = @import("restore_placeholder.zig");
const startup_window_rule = @import("startup_window.zig");
const RemoteReconnect = @import("RemoteReconnect.zig");
const remote_reconnect = @import("remote_reconnect.zig");
const agent_upgrade = @import("agent_upgrade.zig");
const release_notes_bundle = @import("release_notes_bundle.zig");
const job_escape = @import("job_escape.zig");
const relaunch_guard = @import("relaunch_guard.zig");
const job_spawn = @import("job_spawn.zig");
const restart_manager = @import("restart_manager.zig");
const orphan_endpoint = @import("orphan_endpoint.zig");
const hung_owner = @import("hung_owner.zig");
const url_scheme = @import("url_scheme.zig");
const provenance = @import("provenance.zig");
const about_links = @import("about_links.zig");
const open_url_seam = @import("open_url_seam.zig");
const host_defaults = @import("host_defaults.zig");
const gui_pump = @import("gui_pump.zig");
const startup_error = @import("startup_error.zig");
const surface_reap = @import("surface_reap.zig");
const surface_window_role = @import("surface_window_role.zig");
const class_redraw = @import("class_redraw.zig");
const resize_paint = @import("resize_paint.zig");
const window_active = @import("window_active.zig");
const translate_policy = @import("translate_policy.zig");
const hero_snap_schedule = @import("hero_snap_schedule.zig");
const w32 = @import("win32.zig");
const build_config = @import("../../build_config.zig");
const input = @import("../../input.zig");
const terminal = @import("../../terminal/main.zig");
const app_lifecycle = @import("app_lifecycle.zig");
const app_launch = @import("app_launch.zig");
const app_layout_capture = @import("app_layout_capture.zig");
const app_layout_sync = @import("app_layout_sync.zig");
const app_restore = @import("app_restore.zig");
const app_restore_deferred = @import("app_restore_deferred.zig");
const app_restore_build = @import("app_restore_build.zig");
const app_agent_upgrade = @import("app_agent_upgrade.zig");
const app_agent_recovery = @import("app_agent_recovery.zig");
const app_workspace = @import("app_workspace.zig");
const app_remote = @import("app_remote.zig");
const app_actions = @import("app_actions.zig");
const app_update_check = @import("app_update_check.zig");

const Allocator = App.Allocator;
const HANDOFF_QUIT_DELAY_MS = App.HANDOFF_QUIT_DELAY_MS;
const HANDOFF_QUIT_TIMER_ID = App.HANDOFF_QUIT_TIMER_ID;
const NOTIF_APP_OLDER_TIMER_ID = App.NOTIF_APP_OLDER_TIMER_ID;
const NOTIF_APP_OLDER_UID = App.NOTIF_APP_OLDER_UID;
const NOTIF_CRASHED_TIMER_ID = App.NOTIF_CRASHED_TIMER_ID;
const NOTIF_CRASHED_UID = App.NOTIF_CRASHED_UID;
const NOTIF_REOPENED_TIMER_ID = App.NOTIF_REOPENED_TIMER_ID;
const NOTIF_REOPENED_UID = App.NOTIF_REOPENED_UID;
const NOTIF_STALE_TIMER_ID = App.NOTIF_STALE_TIMER_ID;
const NOTIF_STALE_UID = App.NOTIF_STALE_UID;
const NOTIF_UPDATE_TIMER_ID = App.NOTIF_UPDATE_TIMER_ID;
const NOTIF_UPDATE_UID = App.NOTIF_UPDATE_UID;
const UPDATE_URL = App.UPDATE_URL;
const WM_APP_TRAY = App.WM_APP_TRAY;
const log = App.log;
const orphanEnvMs = App.orphanEnvMs;
const run = App.run;
const setNotifyIconVersion = App.setNotifyIconVersion;

/// Hand the staged package to a detached applier and quit. Everything after
/// this point happens in `update_install.zig`, outside this process, because
/// the file being replaced is the one this process is running from.
///
/// A refusal here is loud and NON-destructive: if the applier cannot be armed
/// the app does not quit, so the user keeps the terminal they have.
pub fn applyStagedUpdate(self: *App) void {
    const msi = self.update_staged_msi orelse return self.reportInstallNotStarted(error.NothingStaged);
    if (update_apply.isStagedZip(msi)) {
        self.startSbsUpdate(.manual);
        return;
    }
    update_install.arm(self.core_app.alloc, msi, .{
        .origin = .manual,
        .from_version = WhatsNewWindow.currentVersion(),
    }) catch |err| {
        self.reportInstallNotStarted(err);
        return;
    };
    log.warn("update: applier armed, quitting to install", .{});
    recordUpdateClose(self.core_app.alloc, .updater);
    armQuitDeadline("quit-to-install (manual)");
    self.quit_requested = true;
    w32.PostQuitMessage(0);
}

/// Which update path this copy takes (T4155, T4165, T3403): side-by-side when
/// it runs from `<root>\app-<v>\`, the in-place migration when it is the exe
/// of an installed MSI product, the portable conversion for an unpacked copy,
/// msiexec otherwise. Read where it is needed rather than cached, so the
/// answer is always this image's.
pub fn updateMode(alloc: Allocator) update_sbs.Mode {
    const exe = internal_os.self_exe.productExePathAlloc(alloc) catch return .msi;
    defer alloc.free(exe);
    const env: ?[]u8 = std.process.getEnvVarOwned(alloc, update_sbs.mode_env_var) catch null;
    defer if (env) |e| alloc.free(e);
    const running_sbs = update_sbs.runningFrom(exe) != null;
    var arena_state = std.heap.ArenaAllocator.init(alloc);
    defer arena_state.deinit();
    const product = !running_sbs and msiProductOf(arena_state.allocator(), exe) != null;
    const portable = !running_sbs and !product and portable_migrate.isPortableCopy(arena_state.allocator(), exe);
    return update_sbs.decideMode(running_sbs, product, portable, env);
}

/// The ProductCode of the installed MSI product `exe` is the root exe of, or
/// null (T4165).
pub fn msiProductOf(arena: Allocator, exe: []const u8) ?[]const u8 {
    const dir = std.fs.path.dirnameWindows(exe) orelse return null;
    return msi_migrate.productAt(arena, dir);
}

/// What a download of `url` must check before staging: a ZIP against its
/// published digest, anything else as an MSI.
pub fn downloadExpect(url: []const u8, digest: ?[]const u8) update_install.Expect {
    if (std.ascii.endsWithIgnoreCase(url, update_sbs.zip_extension)) return .{ .zip = digest };
    return .msi;
}

/// Posted by the side-by-side install's worker when `update_sbs.apply` has
/// finished. wparam = *SbsApplyJob, owned by the handler.
pub const WM_APP_SBS_APPLIED: u32 = w32.WM_APP + 60;

/// One side-by-side install, from the GUI thread to the worker and back.
pub const SbsApplyJob = struct {
    root: []u8,
    zip: []u8,
    version: []u8,
    origin: update_apply.Origin,
    /// Set for an MSI-installed copy (T4165): the product `msi_migrate`
    /// retires while it converts `root` to the side-by-side layout.
    product_code: ?[]u8 = null,
    /// Set for a portable copy (T3403): `portable_migrate` converts `root`.
    portable: bool = false,
    /// Set by the worker: null = installed and current.json flipped.
    err: ?anyerror = null,

    pub fn destroy(self: *SbsApplyJob, alloc: Allocator) void {
        alloc.free(self.root);
        alloc.free(self.zip);
        alloc.free(self.version);
        if (self.product_code) |c| alloc.free(c);
        alloc.destroy(self);
    }

    /// The install itself: `update_sbs.apply` beside the running version, or
    /// for an MSI-installed copy the whole in-place migration.
    fn run(self: *SbsApplyJob, alloc: Allocator) !void {
        if (self.portable) return portable_migrate.runJob(alloc, self.root, self.zip, self.version);
        const code = self.product_code orelse {
            const outcome = try update_sbs.apply(alloc, self.root, self.zip, self.version);
            log.info("update: side-by-side apply {t} for win-v{s}", .{ outcome, self.version });
            return;
        };
        var arena_state = std.heap.ArenaAllocator.init(alloc);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        const out = try msi_migrate.migrate(arena, .{ .start_menu = try msi_migrate.startMenuPrograms(arena) }, .{
            .root = self.root,
            .zip = self.zip,
            .version = self.version,
            .product_code = code,
        });
        log.warn("update: {s} migrated to the side-by-side layout at win-v{s} (msiexec={d}, {d} file(s) left for a later start)", .{
            self.root, self.version, out.msiexec_code, out.aside_left,
        });
    }

    /// Where the relaunch starts the new version. The root launcher, unless a
    /// migration retired the product but could not place the root (T4165):
    /// then the new version's own exe, whose first start finishes the
    /// placement (`msi_migrate.tidyRoot`).
    fn relaunchExe(self: *const SbsApplyJob, buf: []u8) ![]const u8 {
        if (self.err) |e| if (e == error.PlaceFailed)
            return update_sbs.payloadImagePath(buf, self.root, self.version, "ghoztty.exe");
        return update_sbs.launcherPath(buf, self.root);
    }

    /// Whether the new version is now the one to run, so the app should quit
    /// for it: the install landed, or a migration got past the point of no
    /// return (the product is gone) before failing.
    fn landed(self: *const SbsApplyJob) bool {
        const e = self.err orelse return true;
        return e == error.PlaceFailed;
    }
};

/// The job for the staged ZIP, or null (with the reason logged) when this
/// copy is neither running from a side-by-side layout, nor the exe of an
/// installed MSI product, nor a portable unpack after all.
pub fn makeSbsJob(self: *App, origin: update_apply.Origin) ?*SbsApplyJob {
    return makeSbsJobOrError(self, origin) catch null;
}

fn makeSbsJobOrError(self: *App, origin: update_apply.Origin) !*SbsApplyJob {
    const alloc = self.core_app.alloc;
    const zip = self.update_staged_msi orelse return error.NothingStaged;
    const version = self.update_latest_ver orelse return error.NothingStaged;
    const exe = try internal_os.self_exe.productExePathAlloc(alloc);
    defer alloc.free(exe);
    var product_code: ?[]u8 = null;
    errdefer if (product_code) |c| alloc.free(c);
    var portable = false;
    const root: []const u8 = if (update_sbs.runningFrom(exe)) |from| from.root else blk: {
        switch (updateMode(alloc)) {
            .migrate => {
                var arena_state = std.heap.ArenaAllocator.init(alloc);
                defer arena_state.deinit();
                const code = msiProductOf(arena_state.allocator(), exe) orelse return error.NotTheInstalledCopy;
                product_code = try alloc.dupe(u8, code);
            },
            .portable => portable = true,
            else => {
                log.err("update: a side-by-side package is staged but {s} is neither in an app-<v> folder, an installed MSI product nor a portable copy; not installing it", .{exe});
                return error.NotTheInstalledCopy;
            },
        }
        break :blk std.fs.path.dirnameWindows(exe) orelse return error.NotTheInstalledCopy;
    };
    const root_owned = try alloc.dupe(u8, root);
    errdefer alloc.free(root_owned);
    const zip_owned = try alloc.dupe(u8, zip);
    errdefer alloc.free(zip_owned);
    const version_owned = try alloc.dupe(u8, version);
    errdefer alloc.free(version_owned);
    const job = try alloc.create(SbsApplyJob);
    job.* = .{
        .product_code = product_code,
        .portable = portable,
        .root = root_owned,
        .zip = zip_owned,
        .version = version_owned,
        .origin = origin,
    };
    return job;
}

/// Start the side-by-side install of the staged ZIP (T4155): unpack it beside
/// the running version on a worker - nothing in `app-<new>` is in use, so the
/// app keeps running meanwhile - and quit for the relaunch when it lands.
pub fn startSbsUpdate(self: *App, origin: update_apply.Origin) void {
    if (self.update_sbs_applying) return log.warn("update-click: side-by-side install already running ({t})", .{origin});
    const job = self.makeSbsJob(origin) orelse {
        self.sbsUpdateFailed(origin, error.NotTheInstalledCopy);
        return;
    };
    self.update_sbs_applying = true;
    if (job.product_code) |code| {
        log.warn("update: migrating MSI product {s} at {s} to the side-by-side layout at win-v{s} ({t})", .{ code, job.root, job.version, origin });
    } else if (job.portable) {
        log.warn("update: converting the portable copy at {s} to the side-by-side layout at win-v{s} ({t})", .{ job.root, job.version, origin });
    } else {
        log.warn("update: side-by-side install of win-v{s} starting into {s} ({t})", .{ job.version, job.root, origin });
    }
    const t = std.Thread.spawn(thread_stack.config, sbsApplyThread, .{ self, job }) catch |err| {
        self.update_sbs_applying = false;
        job.destroy(self.core_app.alloc);
        self.sbsUpdateFailed(origin, err);
        return;
    };
    t.detach();
}

pub fn sbsApplyThread(app: *App, job: *SbsApplyJob) void {
    const alloc = app.core_app.alloc;
    job.run(alloc) catch |err| {
        job.err = err;
    };
    const hwnd = app.msg_hwnd orelse {
        job.destroy(alloc);
        return;
    };
    if (w32.PostMessageW(hwnd, WM_APP_SBS_APPLIED, @intFromPtr(job), 0) == 0) job.destroy(alloc);
}

/// The worker's answer, on the GUI thread.
pub fn finishSbsUpdate(self: *App, job: *SbsApplyJob) void {
    self.update_sbs_applying = false;
    if (!job.landed()) {
        log.err("update: side-by-side install of win-v{s} FAILED ({t}); the running version stays current", .{ job.version, job.err.? });
        self.sbsUpdateFailed(job.origin, job.err.?);
        return;
    }
    if (job.err) |err| log.err("update: the migration to win-v{s} retired the MSI product but could not place the root ({t}); relaunching into the new version, whose start finishes it", .{ job.version, err });
    var lbuf: [std.fs.max_path_bytes]u8 = undefined;
    const target = job.relaunchExe(&lbuf) catch |err| {
        self.sbsUpdateFailed(job.origin, err);
        return;
    };
    self.quitForSbsRelaunch(target, job.origin) catch |err| self.sbsUpdateFailed(job.origin, err);
}

/// The new version is current; quit so the relaunch guard starts it through
/// `launcher` (the root launcher, `SbsApplyJob.relaunchExe`). Sessions come
/// back the way they do after an MSI update: the close is recorded as the
/// updater's, and the relaunch re-attaches them from the agent.
pub fn quitForSbsRelaunch(self: *App, launcher: []const u8, origin: update_apply.Origin) !void {
    const alloc = self.core_app.alloc;
    var guard = relaunch_guard.armForExe(alloc, .update_relaunch, launcher) orelse
        return error.RelaunchNotArmed;
    // The marker is the guard's order to relaunch, so it stays on disk.
    alloc.free(guard.marker);
    guard.marker = &.{};

    recordUpdateClose(alloc, .updater);
    if (origin == .manual) _ = w32.AllowSetForegroundWindow(w32.ASFW_ANY);
    log.warn("update: side-by-side install done; quitting to relaunch through {s} ({t})", .{ launcher, origin });
    armQuitDeadline("quit-to-relaunch (side-by-side)");
    self.quit_requested = true;
    w32.PostQuitMessage(0);
}

/// At launch (T1934's `.launch` moment) nothing is on screen, so the unpack
/// runs inline and `run` returns into the relaunch.
pub fn applySbsAtLaunch(self: *App) bool {
    const alloc = self.core_app.alloc;
    const job = self.makeSbsJob(.auto) orelse {
        self.sbsUpdateFailed(.auto, error.NotTheInstalledCopy);
        return false;
    };
    defer job.destroy(alloc);
    job.run(alloc) catch |err| {
        job.err = err;
    };
    if (!job.landed()) {
        log.err("update: side-by-side install of win-v{s} at launch FAILED ({t}); starting the running version", .{ job.version, job.err.? });
        self.sbsUpdateFailed(.auto, job.err.?);
        return false;
    }
    var lbuf: [std.fs.max_path_bytes]u8 = undefined;
    const launcher = job.relaunchExe(&lbuf) catch return false;
    var guard = relaunch_guard.armForExe(alloc, .update_relaunch, launcher) orelse {
        self.sbsUpdateFailed(.auto, error.RelaunchNotArmed);
        return false;
    };
    alloc.free(guard.marker);
    guard.marker = &.{};
    recordUpdateClose(alloc, .updater);
    log.warn("update: side-by-side install done at launch; exiting to relaunch through {s}", .{launcher});
    return true;
}

/// A side-by-side install that did not land. The old version is still the
/// current one (`apply` flips `current.json` last) and the app never closed,
/// so this is the arm-failure report: a dialog for a click, the menu row for
/// an automatic try.
pub fn sbsUpdateFailed(self: *App, origin: update_apply.Origin, err: anyerror) void {
    if (origin == .manual) {
        self.reportInstallNotStarted(err);
    } else {
        log.err("update: automatic side-by-side install could not finish ({t}); the offer stays up", .{err});
        self.markInstallFailed();
    }
}

/// Flag the offer's row as "last try failed" (T2322) and repaint the chrome
/// that carries it.
pub fn markInstallFailed(self: *App) void {
    self.update_last_install_failed = true;
    self.refreshUpdateAffordance();
    log.warn("update: the install row now says the last try failed", .{});
}

/// A clicked "Install and Restart" whose applier could not be armed (T2322).
///
/// Said in Ghoztty's own dialog, owned by the window the click came from - the
/// Windows translation of Sparkle's in-app alert. It used to be a tray balloon,
/// which Do Not Disturb or the notification settings swallow whole, so the
/// 2026-10-26 report was a click that visibly did nothing. The terminal never
/// closed, so the dialog's first sentence says that.
pub fn reportInstallNotStarted(self: *App, err: anyerror) void {
    self.markInstallFailed();

    const alloc = self.core_app.alloc;
    var text_buf: [update_apply.max_failure_message]u8 = undefined;
    const text = update_apply.describeArmFailure(&text_buf, @errorName(err));
    const text_w = std.unicode.utf8ToUtf16LeAllocZ(alloc, text) catch return;
    defer alloc.free(text_w);

    const owner: ?*Window = self.updateDialogOwner();
    log.warn("update: install could not start ({t}); telling the user in a dialog", .{err});
    const result = ConfirmDialog.show(
        self,
        if (owner) |win| win.hwnd else null,
        if (owner) |win| win.scale else 1.0,
        if (owner) |win| (if (win.getActiveSurface()) |sf| sf.hwnd else null) else null,
        .{
            .title = std.unicode.utf8ToUtf16LeStringLiteral(update_apply.arm_failure_title),
            .text = text_w,
            .icon = .warning,
            .ok_label = std.unicode.utf8ToUtf16LeStringLiteral("Open Releases Page"),
            .cancel_label = std.unicode.utf8ToUtf16LeStringLiteral("Close"),
        },
    );
    if (result == .ok) self.openUpdateReleasePage();
}

/// Install the staged update without a click when this is a moment that
/// interrupts nobody (T1934). Returns true when the applier was armed and this
/// process is on its way out.
///
/// The timing rules are `update_auto_apply.decide`; this gathers the facts. A
/// running app (`.tick`) quits through the message loop exactly as a click on
/// "Install and Restart" does; at `.launch` the caller returns from `run`
/// before a window exists. Either way the applier reopens the app on the new
/// build, sessions re-attach from the agent, and `update_reopen` says what
/// happened on the way back in.
pub fn maybeAutoApplyUpdate(self: *App, moment: update_auto_apply.Moment) bool {
    const alloc = self.core_app.alloc;
    // T4071: an install is never decided on a policy the files no longer say.
    // Only when something is staged - the tick fires every minute, and with
    // nothing to install there is no decision to protect.
    if (self.update_staged_msi != null) self.reloadConfigIfChangedOnDisk("before auto-install");
    const now = std.time.milliTimestamp();
    const version = self.update_latest_ver;
    const msi = self.update_staged_msi;
    const enabled = self.autoApplyEnabled();
    const staged = self.update_pending and version != null and msi != null;

    // The attempt record is only worth a file read once there is something
    // the answer could release.
    var attempted = false;
    if (enabled and staged) {
        if (self.autoApplyAttemptPath(alloc)) |path| {
            defer alloc.free(path);
            if (std.fs.cwd().readFileAlloc(alloc, path, 1024)) |text| {
                defer alloc.free(text);
                attempted = update_auto_apply.attemptedRecently(update_auto_apply.parseAttempt(text), version.?, now);
            } else |_| {}
        }
    }

    const idle = sessionIdleMs(alloc, enabled and staged);
    const fullscreen = fullscreenInFront(alloc);
    const verdict = update_auto_apply.decide(.{
        .moment = moment,
        .enabled = enabled,
        .staged = staged,
        .persistence = self.config.@"session-persistence",
        .launch_command = moment == .launch and self.config.@"initial-command" != null,
        .busy = self.update_download_inflight or self.update_prompt_open or self.quit_requested or self.update_sbs_applying,
        .idle_ms = idle,
        .fullscreen = fullscreen,
        .offered_for_ms = if (self.update_first_offered_ms > 0) now -| self.update_first_offered_ms else 0,
        .attempted_recently = attempted,
    });

    if (!verdict.apply) {
        // Only a staged offer has a verdict worth reading; "nothing staged"
        // and "disabled" are the normal state of almost every tick.
        if (staged and self.update_auto_apply_last != verdict.reason) {
            log.info("update auto-install ({t}) waiting for win-v{s}: {t} (idle={d}ms fullscreen={})", .{
                moment, version.?, verdict.reason, idle, fullscreen,
            });
        }
        self.update_auto_apply_last = verdict.reason;
        return false;
    }
    self.update_auto_apply_last = verdict.reason;

    // Recorded BEFORE arming, so an install that fails, hangs or is killed
    // half way still holds the next automatic attempt off; a package msiexec
    // rejects must not turn every launch into an install-and-reopen loop.
    self.writeAutoApplyAttempt(alloc, version.?, now);

    log.warn("update: installing win-v{s} automatically ({t}; moment={t} idle={d}ms persistence={})", .{
        version.?, verdict.reason, moment, idle, self.config.@"session-persistence",
    });
    if (update_apply.isStagedZip(msi.?)) {
        // The side-by-side path (T4155). At launch there is no window to keep
        // responsive, so the unpack runs here and the caller returns from
        // `run`; on a tick it runs on a worker and the app quits when it lands.
        if (moment == .launch) return self.applySbsAtLaunch();
        self.startSbsUpdate(.auto);
        return false;
    }
    update_install.arm(alloc, msi.?, .{
        .origin = .auto,
        .from_version = WhatsNewWindow.currentVersion(),
    }) catch |err| {
        // No dialog: nobody asked for this install, and the attempt record
        // above already holds the next one off. The menu row is where it shows.
        log.err("update: automatic install of win-v{s} could not be started ({t}); the offer stays up", .{ version.?, err });
        self.markInstallFailed();
        return false;
    };
    log.warn("update: applier armed, quitting to install", .{});
    recordUpdateClose(alloc, .updater);
    armQuitDeadline("quit-to-install (auto)");
    if (moment == .tick) {
        self.quit_requested = true;
        w32.PostQuitMessage(0);
    }
    return true;
}

/// Whether a staged update may install itself (T1934): `auto-update =
/// download` (the default; `check` keeps the click), and only for an exe that
/// updates itself at all - the same gate the automatic check answers to. A
/// Debug build is never one of those, so an acceptance script opts in with
/// GHOZTTY_UPDATE_AUTO_APPLY=1, compiled out of every release build.
pub fn autoApplyEnabled(self: *const App) bool {
    if (self.updatePolicy() != .download) return false;
    if (comptime build_config.is_debug) {
        const v = std.process.getEnvVarOwned(self.core_app.alloc, "GHOZTTY_UPDATE_AUTO_APPLY") catch return false;
        defer self.core_app.alloc.free(v);
        return std.mem.eql(u8, std.mem.trim(u8, v, " \t\r\n"), "1");
    }
    return self.autoUpdateCheckAllowed();
}

/// `%LOCALAPPDATA%\ghoztty\update-auto-apply[-debug].txt` - the last automatic
/// attempt, by version. Suffixed for the same reason as `updateOfferPath`.
pub fn autoApplyAttemptPath(self: *App, alloc: Allocator) ?[]u8 {
    _ = self;
    const dir = std.process.getEnvVarOwned(alloc, "LOCALAPPDATA") catch return null;
    defer alloc.free(dir);
    const name = if (comptime build_config.is_debug)
        "update-auto-apply-debug.txt"
    else
        "update-auto-apply.txt";
    return std.fs.path.join(alloc, &.{ dir, "ghoztty", name }) catch null;
}

pub fn writeAutoApplyAttempt(self: *App, alloc: Allocator, version: []const u8, now: i64) void {
    const path = self.autoApplyAttemptPath(alloc) orelse return;
    defer alloc.free(path);
    var buf: [256]u8 = undefined;
    const text = update_auto_apply.serializeAttempt(&buf, .{ .version = version, .at_ms = now }) orelse return;
    if (std.fs.path.dirname(path)) |d| std.fs.cwd().makePath(d) catch {};
    const f = std.fs.cwd().createFile(path, .{ .truncate = true }) catch return;
    defer f.close();
    f.writeAll(text) catch {};
}

/// Milliseconds since a PERSON last touched this session's keyboard or mouse:
/// a program's keep-awake nudge is not one (T4566, `input_clock_sink.zig`).
pub const sessionIdleMs = @import("input_clock_sink.zig").sessionIdleMs;

/// Whether a fullscreen app, a Direct3D game or presentation mode is in front.
/// Unknown reads as "yes": the cost of a wrong yes is a later install, of a
/// wrong no an installer over somebody's game. Debug builds take
/// GHOZTTY_UPDATE_FULLSCREEN (1 = yes, 2 = no) for the same reason as above.
pub fn fullscreenInFront(alloc: Allocator) bool {
    const forced = orphanEnvMs(alloc, "GHOZTTY_UPDATE_FULLSCREEN", -1);
    if (forced > 0) return forced == 1;
    var state: i32 = 0;
    if (w32.SHQueryUserNotificationState(&state) != 0) return true;
    return state == w32.QUNS_BUSY or
        state == w32.QUNS_RUNNING_D3D_FULL_SCREEN or
        state == w32.QUNS_PRESENTATION_MODE;
}

/// Ask whether a newer build is on disk, and say so once when it is (T1205).
///
/// This is the "unprompted" half of the answer to *"I think I'm on the newest
/// build but I'm not sure."* About tells anyone who opens it; nobody opens it
/// unless they already suspect something. So the app volunteers it — once per
/// build that appears on disk, on the same tray-balloon surface an available
/// update already uses, and with the same click-to-act contract.
pub fn checkStaleBuild(self: *App) void {
    var arena_state = std.heap.ArenaAllocator.init(self.core_app.alloc);
    defer arena_state.deinit();
    const prov = provenance.collect(arena_state.allocator()) catch return;
    log.debug("stale-build check: newer_build_installed={}", .{prov.newer_build_installed});
    if (!prov.newer_build_installed) return;

    // Remember the FILE's timestamp, not a bool: a second upgrade landing
    // while the window is still open is a new fact and deserves to be said
    // again, while the same file must never be announced twice.
    // When the file carries a link stamp, that is the build's identity and
    // the thing deduped on (T1365): a Repair re-stamps the mtime of a build
    // already announced without making it a new one.
    const on_disk_ns = staleBuildOnDiskNs(prov.exe);
    if (on_disk_ns == 0 or on_disk_ns == self.stale_build_notified_ns) return;
    if (prov.on_disk_link_stamp) |stamp| {
        if (self.stale_build_notified_stamp == stamp) return;
    }
    self.stale_build_notified_ns = on_disk_ns;
    self.stale_build_notified_stamp = prov.on_disk_link_stamp;

    log.info(
        "newer build installed on disk (running build started {s}, exe written {s})",
        .{ prov.started, prov.exe_modified },
    );
    const shown = self.showTrayBalloon(
        NOTIF_STALE_UID,
        NOTIF_STALE_TIMER_ID,
        "Ghoztty Was Updated",
        "This window is still running the older build.\nClick to restart into the new one.",
    );
    // The outcome, not just the attempt (T1211): the shell may refuse the
    // balloon, and this line is what a harness - or a person reading the log
    // after "it never told me" - can see.
    log.info("stale-build balloon: shown={}", .{shown});
}

/// The on-disk mtime of `exe` in nanoseconds, or 0 when it cannot be read.
/// Separate from `provenance.collect` because the balloon needs the raw
/// number to dedupe on, and provenance hands back the formatted string a
/// human reads.
pub fn staleBuildOnDiskNs(exe: []const u8) i128 {
    const f = std.fs.openFileAbsolute(exe, .{}) catch return 0;
    defer f.close();
    const st = f.stat() catch return 0;
    return st.mtime;
}

/// Start the newer build and quit this one (T1205).
///
/// The order is deliberate: SPAWN FIRST, and only quit if the spawn worked.
/// A failure here must leave the user with the terminal they already have —
/// the same rule `applyStagedUpdate` follows, for the same reason. The new
/// process is detached and escapes this app's job object, or the job teardown
/// that follows our exit would kill the replacement along with us (T524).
///
/// Sessions survive: the agent owns the PTYs, and the relaunched app
/// re-attaches them exactly as it does after a logoff or a Restart Manager
/// close.
///
/// Since T1804 this is `restartApp(.app)`: the replacement used to be spawned
/// BEFORE this process quit, and a copy started while this one still owns the
/// IPC pipe forwards a new-window to it and exits (`init`'s AlreadyRunning
/// arm), so the restart could come back as nothing at all. The guard waits for
/// the exit instead.
pub fn restartIntoInstalledBuild(self: *App) void {
    if (self.restartApp(.app) == .quitting) return;
    const shown = self.showTrayBalloon(
        NOTIF_STALE_UID,
        NOTIF_STALE_TIMER_ID,
        "Ghoztty",
        "Could not restart automatically.\nQuit and reopen Ghoztty to use the new build.",
    );
    log.warn("restart into the installed build failed; this window keeps running (balloon shown={})", .{shown});
}

/// The palette's and the File menu's "Restart Ghoztty" / "Restart Ghoztty and
/// Background Sessions" (T1804): ask what `app_restart.prompt` says to ask,
/// then restart. `owner` and `refocus` place the confirmation and give focus
/// back when it is cancelled.
pub fn requestRestart(self: *App, kind: app_restart.Kind, owner: ?*Window, refocus: ?w32.HWND) void {
    const alloc = self.core_app.alloc;
    const persistence = self.config.@"session-persistence";
    // Only the agent restart costs sessions, so only it asks the agent.
    const live: ?usize = if (kind == .app_and_agent and persistence)
        (if (self.agentSessionMix()) |m| m.live else null)
    else
        null;
    const ask = app_restart.prompt(kind, persistence, live);
    log.info("restart requested: kind={s} persistence={} live={?d} prompt={s}", .{
        @tagName(kind), persistence, live, @tagName(ask),
    });

    if (ask != .none) {
        var text_buf: [768]u8 = undefined;
        const title: []const u8, const text: []const u8 = switch (ask) {
            .none => .{ "", "" }, // excluded by the `if` above
            .shells_close => .{ app_restart.shells_close_title, app_restart.shells_close_text },
            .sessions_end => .{ app_restart.sessions_end_title, app_restart.sessionsEndText(&text_buf, live) },
        };
        if (text.len == 0) return;
        const title_w = std.unicode.utf8ToUtf16LeAllocZ(alloc, title) catch return;
        defer alloc.free(title_w);
        const text_w = std.unicode.utf8ToUtf16LeAllocZ(alloc, text) catch return;
        defer alloc.free(text_w);
        const result = ConfirmDialog.show(
            self,
            if (owner) |w| w.hwnd else null,
            if (owner) |w| w.scale else 1.0,
            refocus,
            .{
                .title = title_w.ptr,
                .text = text_w,
                .icon = .warning,
                // Enter lands on Cancel: never let a stray keystroke end work.
                .default_cancel = true,
                .ok_label = std.unicode.utf8ToUtf16LeStringLiteral(app_restart.ok_label),
                .cancel_label = std.unicode.utf8ToUtf16LeStringLiteral(app_restart.cancel_label),
            },
        );
        if (result != .ok) {
            log.info("restart cancelled by the user (kind={s})", .{@tagName(kind)});
            return;
        }
    }

    self.showRestartFailed(self.restartApp(kind), owner, refocus);
}

/// A restart the user asked for did not happen, so nothing was closed; say
/// why. A no-op for `.quitting`.
pub fn showRestartFailed(self: *App, outcome: app_restart.Outcome, owner: ?*Window, refocus: ?w32.HWND) void {
    const msg = app_restart.failedText(outcome);
    if (msg.len == 0) return;
    const alloc = self.core_app.alloc;
    const text_w = std.unicode.utf8ToUtf16LeAllocZ(alloc, msg) catch return;
    defer alloc.free(text_w);
    log.info("restart: told the user it did not happen (outcome={s})", .{@tagName(outcome)});
    _ = ConfirmDialog.show(
        self,
        if (owner) |w| w.hwnd else null,
        if (owner) |w| w.scale else 1.0,
        refocus,
        .{
            .title = std.unicode.utf8ToUtf16LeStringLiteral(app_restart.failed_title),
            .text = text_w,
            .style = .ok_only,
            .icon = .warning,
        },
    );
}

/// Quit and come back (T1804). False when the restart could not be set up, in
/// which case NOTHING has happened: no session ended, no window closed.
///
/// The relaunch is the relaunch guard's (`relaunch_guard.Purpose.app_restart`):
/// a detached, job-escaped copy that waits for this process to EXIT and then
/// starts the app again. Waiting is the point — see `restartIntoInstalledBuild`.
///
/// `.app` quits exactly the way Quit does with persistence on, so every pane's
/// session is detached rather than closed and the relaunch's launch restore
/// re-attaches it. `.app_and_agent` first stops the local agent — THIS build's,
/// by the pid in this lineage's own info file, verified against the agent image
/// before it is killed (`LocalAgent.terminateAgent`), so a debug build cannot
/// reach the installed release's agent. The protocol has no shutdown request, so
/// termination is the only stop there is; the relaunch starts a fresh agent.
///
/// T3294: when stopping the agent would take this app down with it (the app was
/// started from inside one of the agent's sessions, T771), the kill is refused
/// and the relaunch would only re-attach every session the user just agreed to
/// end. So that is asked FIRST, and a yes declines the restart with nothing
/// touched: `.agent_unstoppable`, which the caller explains.
pub fn restartApp(self: *App, kind: app_restart.Kind) app_restart.Outcome {
    const alloc = self.core_app.alloc;
    if (kind == .app_and_agent and self.local_agent.stopWouldEndThisApp()) {
        log.err("restart: NOT restarting - the background agent cannot be stopped from this app, so its sessions would only come back (kind={s})", .{@tagName(kind)});
        return .agent_unstoppable;
    }
    var guard = relaunch_guard.armFor(alloc, .app_restart) orelse {
        log.err("restart: the relaunch guard could not be armed; NOT quitting (kind={s})", .{@tagName(kind)});
        return .not_armed;
    };
    // The marker is the guard's order to relaunch, so it stays on disk; only the
    // allocation is ours to give back.
    alloc.free(guard.marker);
    guard.marker = &.{};

    recordUpdateClose(alloc, app_restart.reopenReason(kind, self.config.@"session-persistence"));

    if (kind == .app_and_agent) {
        const killed = self.local_agent.restartForUpgrade(.end);
        // Not killed means no agent was found to stop (or, rarely, the kill
        // itself failed); either way the relaunch dials whatever is running and
        // starts a fresh agent only if nothing is.
        if (killed) {
            log.warn("restart: background agent stopped=true (the relaunch starts a fresh one)", .{});
        } else {
            log.warn("restart: background agent stopped=false (none was stopped; the relaunch uses whatever agent is running, or starts one)", .{});
        }
    }

    // The user asked for this, so the windows that come back may come to the
    // front. Only the foreground process can grant that, and only now, before
    // it exits.
    _ = w32.AllowSetForegroundWindow(w32.ASFW_ANY);

    log.warn("restart: quitting for the relaunch guard (kind={s})", .{@tagName(kind)});
    // The relaunch guard waits for this process to exit, exactly as the
    // update applier does; a stuck teardown would strand it the same way.
    armQuitDeadline("restart");
    self.quit_requested = true;
    w32.PostQuitMessage(0);
    return .quitting;
}

/// Quit so a launch of another build can start in this one's place (T1070,
/// the IPC `handoff-quit`). Deferred by a short timer so the reply that tells
/// the launch to wait reaches it before teardown begins; the quit itself is the
/// ordinary one, so with persistence on the sessions are detached, not closed.
pub fn scheduleHandoffQuit(self: *App) void {
    // The launch that asked is the process the user just started, and the
    // window it opens should be allowed to come to the front.
    _ = w32.AllowSetForegroundWindow(w32.ASFW_ANY);
    if (self.msg_hwnd) |mh| {
        if (w32.SetTimer(mh, HANDOFF_QUIT_TIMER_ID, HANDOFF_QUIT_DELAY_MS, null) != 0) return;
    }
    // No timer to defer on: quit now. The reply may be lost, and the launch
    // then reads that as a refusal and hands its window over instead - to an
    // app that is gone, so its forward fails and it says so.
    self.quit_requested = true;
    w32.PostQuitMessage(0);
}

/// Where teardown is (T4147), for the quit deadline's report. Written by the
/// GUI thread as `terminate` walks its stages, read by the watchdog thread.
pub var teardown_stage = std.atomic.Value(u8).init(@intFromEnum(quit_deadline.Stage.run_loop));
/// Set once a deadline is armed, so a second request never starts a second
/// watchdog.
pub var quit_deadline_armed = std.atomic.Value(bool).init(false);
/// Debug seam: the stage teardown parks in forever (`quit_deadline.test_stall_env`).
pub var teardown_test_stall: ?quit_deadline.Stage = null;

/// Give a quit that something outside this process is waiting on - the update
/// applier, the restart's relaunch guard - one deadline for ALL of teardown
/// (T4147). T4144 bounded the IPC drain; this bounds everything else, because
/// any other join or wait hanging in `terminate` left the same half-quit:
/// windows up, IPC dead, and the update never installed. Past
/// `quit_deadline.budget_ms` the watchdog logs the stage teardown is stuck in
/// and ends the process. Call it AFTER the quit is committed (the applier is
/// armed). `terminate` arms it for every quit as well (T4371): an ordinary
/// quit has a waiter too - the next launch, which cannot start while this
/// process holds the IPC endpoint.
pub fn armQuitDeadline(why: []const u8) void {
    if (quit_deadline_armed.swap(true, .acq_rel)) return;
    if (comptime build_config.is_debug) {
        if (std.process.getEnvVarOwned(std.heap.page_allocator, quit_deadline.test_stall_env)) |raw| {
            defer std.heap.page_allocator.free(raw);
            teardown_test_stall = quit_deadline.parseTestStall(raw);
            if (teardown_test_stall) |s| log.warn("quit deadline: TEST SEAM - teardown will stall in stage={s}", .{s.text()});
        } else |_| {}
        if (std.process.getEnvVarOwned(std.heap.page_allocator, quit_deadline.test_off_env)) |raw| {
            defer std.heap.page_allocator.free(raw);
            if (std.mem.eql(u8, std.mem.trim(u8, raw, " \t\r\n"), "1")) {
                log.warn("quit deadline: TEST SEAM - no deadline armed for {s}", .{why});
                return;
            }
        } else |_| {}
    }
    const started = std.time.milliTimestamp();
    const t = std.Thread.spawn(thread_stack.config, quitDeadlineThread, .{started}) catch |err| {
        // No watchdog costs the guarantee, not the quit.
        log.err("quit deadline: could not start the watchdog ({t}); quitting without one", .{err});
        return;
    };
    t.detach();
    log.warn("quit deadline: armed for {s}; teardown has {d} ms before the process ends itself", .{ why, quit_deadline.budget_ms });
}

pub fn quitDeadlineThread(started_ms: i64) void {
    while (true) {
        const elapsed: u64 = @intCast(@max(0, std.time.milliTimestamp() - started_ms));
        if (quit_deadline.expired(elapsed)) break;
        const step_ms: u64 = @min(quit_deadline.budget_ms - elapsed, 1000);
        std.Thread.sleep(step_ms * std.time.ns_per_ms);
    }
    const stage: quit_deadline.Stage = @enumFromInt(teardown_stage.load(.acquire));
    log.err(
        "quit deadline: teardown still in stage={s} after {d} ms (layout flushed={}); ending the process so the waiting update/relaunch/next launch can run",
        .{ stage.text(), quit_deadline.budget_ms, stage.flushed() },
    );
    exit_reason.recordExit("quit-deadline");
    // TerminateProcess, not ExitProcess: ExitProcess runs DLL detach under the
    // loader lock, which the stuck thread may be holding - the one shape this
    // must not hang on. Everything worth keeping was written synchronously.
    const self_process: std.os.windows.HANDLE = @ptrFromInt(std.math.maxInt(usize));
    _ = std.os.windows.kernel32.TerminateProcess(self_process, 0);
}

/// Record that teardown reached `stage` (T4147). With the Debug stall seam
/// naming this stage, park here forever, so the acceptance proves the deadline
/// is what ends the quit.
pub fn markTeardown(stage: quit_deadline.Stage) void {
    teardown_stage.store(@intFromEnum(stage), .release);
    if (comptime build_config.is_debug) {
        if (teardown_test_stall) |s| if (s == stage) {
            log.warn("quit deadline: TEST SEAM - stalling teardown in stage={s}", .{s.text()});
            while (true) std.Thread.sleep(std.time.ns_per_s);
        };
    }
}

/// `%LOCALAPPDATA%\ghoztty\update-reopen[-debug]` (T1208). Caller frees.
pub fn updateReopenMarkerPath(alloc: Allocator) ?[]u8 {
    const dir = std.process.getEnvVarOwned(alloc, "LOCALAPPDATA") catch return null;
    defer alloc.free(dir);
    return std.fs.path.join(alloc, &.{
        dir,
        "ghoztty",
        update_reopen.fileName(build_config.is_debug),
    }) catch null;
}

/// Leave the marker that tells the NEXT launch this process was closed for an
/// update (T1208). Called on the way out of both update paths: the Restart
/// Manager's close (`Window.zig`, `WM_ENDSESSION` + `ENDSESSION_CLOSEAPP`)
/// and the in-app updater's quit (`applyStagedUpdate`).
///
/// Synchronous and silent on every failure: the RM caller exits the process
/// the moment this returns, and a marker that cannot be written costs the
/// notice, never the close somebody is waiting on.
pub fn recordUpdateClose(alloc: Allocator, reason: update_reopen.Reason) void {
    const path = updateReopenMarkerPath(alloc) orelse return;
    defer alloc.free(path);
    var buf: [256]u8 = undefined;
    const line = update_reopen.format(&buf, .{
        .reason = reason,
        .at_ms = std.time.milliTimestamp(),
        .from_version = WhatsNewWindow.currentVersion(),
    });
    if (line.len == 0) return;
    if (std.fs.path.dirname(path)) |dir| std.fs.makeDirAbsolute(dir) catch {};
    const f = std.fs.createFileAbsolute(path, .{ .truncate = true }) catch |err| {
        log.warn("update-reopen: could not write the marker err={}", .{err});
        return;
    };
    defer f.close();
    f.writeAll(line) catch return;
    log.info("update-reopen: marker written reason={s} from={s}", .{ reason.text(), WhatsNewWindow.currentVersion() });
}

/// Consume the update-close marker, if any, and tell the user what happened
/// (T1208). The marker is deleted whatever it says, so one close is announced
/// at most once and a stale one never lingers into a later launch.
pub fn announceUpdateReopen(self: *App) void {
    const alloc = self.core_app.alloc;
    const path = updateReopenMarkerPath(alloc) orelse return;
    defer alloc.free(path);

    var raw: [256]u8 = undefined;
    const n = blk: {
        const f = std.fs.openFileAbsolute(path, .{}) catch return;
        defer f.close();
        break :blk f.readAll(&raw) catch 0;
    };
    std.fs.deleteFileAbsolute(path) catch |err| {
        log.warn("update-reopen: could not delete the marker err={}", .{err});
    };

    const marker = update_reopen.parse(raw[0..n]);
    // A crash report from this launch says which version it came from
    // (T4102): "it crashed right after an update" is half a diagnosis. Only a
    // fresh marker whose version moved counts, the same rule as the notice.
    if (marker) |m| {
        var probe: [256]u8 = undefined;
        const fresh = update_reopen.decide(&probe, m, WhatsNewWindow.currentVersion(), std.time.milliTimestamp());
        if (fresh != null and !std.mem.eql(u8, m.from_version, WhatsNewWindow.currentVersion())) {
            crash.windows.setContext(.just_updated, m.from_version);
        }
    }
    var body_buf: [256]u8 = undefined;
    const notice = update_reopen.decide(
        &body_buf,
        marker,
        WhatsNewWindow.currentVersion(),
        std.time.milliTimestamp(),
    ) orelse {
        log.info("update-reopen: marker consumed, nothing to say (parsed={} current={s})", .{
            marker != null,
            WhatsNewWindow.currentVersion(),
        });
        return;
    };

    const shown = self.showTrayBalloon(
        NOTIF_REOPENED_UID,
        NOTIF_REOPENED_TIMER_ID,
        notice.title,
        notice.body,
    );
    // The line the acceptance script reads back: what was said, and whether
    // the notification area accepted it (a refused balloon is otherwise
    // indistinguishable from one nobody looked at).
    log.warn("update-reopen: notice shown={} reason={s} from={s} to={s} title=\"{s}\"", .{
        shown,
        marker.?.reason.text(),
        marker.?.from_version,
        WhatsNewWindow.currentVersion(),
        notice.title,
    });
}

/// Tell the user the run before this one crashed (T2862), when this is the
/// first launch since. The exit ledger decided that at `exit_reason.install`,
/// before this launch's own `start` was written, so the next launch finds that
/// `start` past the crash and says nothing: told once, no marker to consume.
pub fn announceCrashReopen(self: *App) void {
    const prev_crash = exit_reason.previousCrash();
    // T4103: send, ask or do nothing about the pending crash reports. Decided
    // on every launch (an `always` launch after a clean exit still retries
    // what an earlier one could not send); only a crash can make it ask.
    const send_action = crash_auto_send.begin(self, prev_crash != null);
    const prev = prev_crash orelse {
        // Logged so a test can tell "decided there was nothing to say" from
        // "never got this far" (crash-report.ps1 section H).
        log.info("crash-reopen: the previous run did not crash, nothing to say", .{});
        return;
    };
    var body_buf: [256]u8 = undefined;
    const n = crash_reopen.notice(
        &body_buf,
        exit_ledger.parseTimestampMs(prev.ts()),
        std.time.milliTimestamp(),
        // Under `ask` (and not already answered by the test seam) the click
        // is the question, so the balloon says so.
        if (send_action == .ask and self.crash_send_ask) .ask_to_send else .show_report,
    );
    const shown = self.showTrayBalloon(NOTIF_CRASHED_UID, NOTIF_CRASHED_TIMER_ID, n.title, n.body);
    // The line the acceptance script reads back, as for the update notice.
    log.warn("crash-reopen: notice shown={} prev_pid={d} crashed_at={s} {s} body=\"{s}\"", .{
        shown,
        prev.pid,
        prev.ts(),
        prev.detail(),
        n.body,
    });
}

/// Open the folder that holds the crash reports (T2862's balloon click), with
/// Explorer. Falls back to the folder above it when no crash report was ever
/// written there (the crash outran the report writer).
pub fn openCrashReports(self: *App) void {
    const alloc = self.core_app.alloc;
    const d = crash.defaultDir(alloc) catch |err| {
        log.warn("crash-reopen: no crash report folder err={}", .{err});
        return;
    };
    defer alloc.free(d.path);
    const target: []const u8 = if (std.fs.accessAbsolute(d.path, .{})) |_|
        d.path
    else |_|
        std.fs.path.dirname(d.path) orelse d.path;
    const wide = std.unicode.utf8ToUtf16LeAllocZ(alloc, target) catch return;
    defer alloc.free(wide);
    _ = w32.ShellExecuteW(null, std.unicode.utf8ToUtf16LeStringLiteral("open"), wide.ptr, null, null, w32.SW_SHOW);
    log.info("crash-reopen: notice clicked, opened {s}", .{target});
}

/// Consume the applier's failure marker, if any (T2344), and tell the user in
/// the way the install was asked for: a click on "Install and Restart" gets
/// the full dialog, owned by this app's first window so it sits on the
/// terminal it is about; an automatic install gets a balloon. Either way the
/// menu row says the last try failed. The marker is deleted whatever it says,
/// so one failure is reported once.
pub fn announceUpdateFailure(self: *App) void {
    const alloc = self.core_app.alloc;
    const path = update_install.failureMarkerPath(alloc) orelse return;
    defer alloc.free(path);

    var raw: [std.fs.max_path_bytes + 128]u8 = undefined;
    const n = blk: {
        const f = std.fs.openFileAbsolute(path, .{}) catch return;
        defer f.close();
        break :blk f.readAll(&raw) catch 0;
    };
    std.fs.deleteFileAbsolute(path) catch |err| {
        log.warn("update-failure: could not delete the marker err={}", .{err});
    };

    const marker = update_apply.parseFailureMarker(raw[0..n]);
    const notice = update_apply.decideFailureNotice(
        marker,
        WhatsNewWindow.currentVersion(),
        std.time.milliTimestamp(),
    ) orelse {
        log.info("update-failure: marker consumed, nothing to say (parsed={} current={s})", .{
            marker != null,
            WhatsNewWindow.currentVersion(),
        });
        return;
    };
    const m = marker.?;
    self.markInstallFailed();

    switch (notice) {
        .balloon => {
            var body_buf: [256]u8 = undefined;
            const shown = self.showTrayBalloon(
                NOTIF_UPDATE_UID,
                NOTIF_UPDATE_TIMER_ID,
                update_apply.auto_failure_title,
                update_apply.describeAutoFailure(&body_buf, m.code),
            );
            log.warn("update-failure: notice kind=balloon shown={} origin={t} code={d}", .{ shown, m.origin, m.code });
        },
        .dialog => {
            var text_buf: [update_apply.max_failure_message]u8 = undefined;
            const text = update_apply.describeFailure(&text_buf, m.code, m.log_path);
            const text_w = std.unicode.utf8ToUtf16LeAllocZ(alloc, text) catch return;
            defer alloc.free(text_w);
            const owner: ?*Window = self.updateDialogOwner();
            log.warn("update-failure: notice kind=dialog origin={t} code={d} owner={}", .{ m.origin, m.code, owner != null });
            const result = ConfirmDialog.show(
                self,
                if (owner) |win| win.hwnd else null,
                if (owner) |win| win.scale else 1.0,
                if (owner) |win| (if (win.getActiveSurface()) |sf| sf.hwnd else null) else null,
                .{
                    .title = std.unicode.utf8ToUtf16LeStringLiteral(update_apply.failure_title),
                    .text = text_w,
                    .icon = .warning,
                    .ok_label = std.unicode.utf8ToUtf16LeStringLiteral("Open Releases Page"),
                    .cancel_label = std.unicode.utf8ToUtf16LeStringLiteral("Close"),
                },
            );
            if (result == .ok) self.openUpdateReleasePage();
        },
    }
}

/// Show a balloon on the update tray icon. A click is delivered as
/// WM_APP_TRAY (NOTIF_UPDATE_UID) → opens the release page.
pub fn showUpdateBalloon(self: *App, title_utf8: []const u8, body_utf8: []const u8) void {
    _ = self.showTrayBalloon(NOTIF_UPDATE_UID, NOTIF_UPDATE_TIMER_ID, title_utf8, body_utf8);
}

/// Show a balloon on `uid`'s tray icon, cleaned up by `timer_id`. A click is
/// delivered as WM_APP_TRAY and routed by uid (`tray_notify.classify`).
/// Title/body must fit the NOTIFYICONDATAW limits (64/256 UTF-16 units incl.
/// nul); longer text is dropped rather than truncated mid-rune.
pub fn showTrayBalloon(
    self: *App,
    uid: u32,
    timer_id: usize,
    title_utf8: []const u8,
    body_utf8: []const u8,
) bool {
    // Debug-only fault injection (T1565). The shell is allowed to swallow a
    // balloon and there is no way to ask it to on demand, so this stands in
    // for that: with GHOZTTY_TRAY_FAIL set, no notification is ever delivered.
    // It is what makes "a manual check still answers when the tray is dead" a
    // demonstration rather than an argument about the code.
    if (orphanEnvMs(self.core_app.alloc, "GHOZTTY_TRAY_FAIL", 0) > 0) {
        log.warn("tray balloon suppressed by GHOZTTY_TRAY_FAIL (uid={d})", .{uid});
        return false;
    }

    const hwnd = self.msg_hwnd orelse return false;

    var nid: w32.NOTIFYICONDATAW = std.mem.zeroes(w32.NOTIFYICONDATAW);
    nid.cbSize = @sizeOf(w32.NOTIFYICONDATAW);
    nid.hWnd = hwnd;
    nid.uID = uid;
    // NIF_MESSAGE registers our callback so a click on the balloon
    // is delivered as WM_APP_TRAY.
    // NIF_INFO (the balloon itself) is added only after NIM_SETVERSION below.
    nid.uFlags = w32.NIF_ICON | w32.NIF_TIP | w32.NIF_MESSAGE;
    nid.uCallbackMessage = WM_APP_TRAY;
    nid.hIcon = w32.LoadIconW(self.hinstance, w32.IDI_GHOSTTY) orelse w32.LoadIconW(null, w32.IDI_APPLICATION);
    nid.dwInfoFlags = w32.NIIF_INFO;
    nid.uVersion_or_uTimeout = 10000;

    var title_utf16: [64]u16 = undefined; // NOTIFYICONDATAW.szInfoTitle
    if (title_utf8.len >= title_utf16.len) return false;
    const tlen = std.unicode.utf8ToUtf16Le(&title_utf16, title_utf8) catch return false;
    @memcpy(nid.szInfoTitle[0..tlen], title_utf16[0..tlen]);
    nid.szInfoTitle[tlen] = 0;

    var body_utf16: [256]u16 = undefined; // NOTIFYICONDATAW.szInfo
    if (body_utf8.len >= body_utf16.len) return false;
    const wlen = std.unicode.utf8ToUtf16Le(&body_utf16, body_utf8) catch return false;
    @memcpy(nid.szInfo[0..wlen], body_utf16[0..wlen]);
    nid.szInfo[wlen] = 0;

    const tip = std.unicode.utf8ToUtf16LeStringLiteral("Ghoztty");
    @memcpy(nid.szTip[0..tip.len], tip);
    nid.szTip[tip.len] = 0;

    // Add the icon, register the version, THEN show the balloon. The order is
    // the point: the version must be set before the balloon exists, or the
    // click that dismisses it is handled under the default (Windows 95)
    // behavior and never reaches WM_APP_TRAY.
    const added = w32.Shell_NotifyIconW(w32.NIM_ADD, &nid) != 0;
    setNotifyIconVersion(hwnd, uid, added);
    nid.uFlags |= w32.NIF_INFO;
    // The shell's own answer, returned rather than dropped (T626): a caller
    // that promises the user was TOLD something needs to know whether the
    // notification area accepted it, and every existing caller keeps its old
    // behavior by ignoring it.
    const shown = w32.Shell_NotifyIconW(w32.NIM_MODIFY, &nid) != 0;
    _ = w32.SetTimer(hwnd, timer_id, 10000, null);
    return shown;
}

/// Say — once per run — that this app is the OLDER side of a protocol skew
/// (T626).
///
/// `handleAgentProtocolSkew` is right to do nothing here: restarting the agent
/// would replace a newer binary with an older one and end the sessions it is
/// holding to do it. But doing nothing used to mean SAYING nothing, and what
/// the user then experiences is windows that silently stop keeping their
/// sessions with the reason in a log file. This is the report, on the same tray
/// surface an available update already uses, with the same click-to-act
/// contract — a click looks for an update, because updating this app is the
/// only cure.
///
/// Deliberately not a dialog: there is nothing to consent to and nothing the
/// user can fix from inside one, so a modal would block work to deliver news.
pub fn notifyAppOlderThanAgent(self: *App, peer: ?u16) void {
    if (self.agent_skew_notice_shown) return;
    self.agent_skew_notice_shown = true;

    const shown = self.showTrayBalloon(
        NOTIF_APP_OLDER_UID,
        NOTIF_APP_OLDER_TIMER_ID,
        agent_upgrade.app_older_notice_title,
        agent_upgrade.app_older_notice_body,
    );
    // The version pair lives here rather than in the balloon: it is what a
    // maintainer needs and what the user cannot act on. `shown=false` is the
    // honest record of a notice the shell refused, which is otherwise
    // indistinguishable from one nobody happened to look at.
    log.warn(
        "app is older than its agent: told the user to update (shown={}, agent protocol {?d}, this app {d})",
        .{ shown, peer, protocol.proto_version },
    );
}

/// Response-size cap for the releases-list fetch. Release notes can be
/// large; 30 releases with long bodies stay well under this.
pub const UPDATE_RESPONSE_MAX: usize = 1024 * 1024;

/// The newest published Windows release, as far as the feed describes it.
/// Both fields are caller-owned.
pub const LatestRelease = struct {
    /// Version text, e.g. "1.4.1".
    version: []u8,
    /// Its `.msi` asset URL - or, on the side-by-side path (T4155), its
    /// portable ZIP's - or null when the release published none: an update
    /// that can be announced but not installed.
    asset_url: ?[]u8,
    /// The ZIP's published `sha256:<hex>` digest (side-by-side path only).
    asset_digest: ?[]u8 = null,

    pub fn deinit(self: *LatestRelease, alloc: Allocator) void {
        alloc.free(self.version);
        if (self.asset_url) |u| alloc.free(u);
        if (self.asset_digest) |d| alloc.free(d);
        self.* = undefined;
    }
};

/// Fetch the releases list from GitHub (or GHOZTTY_UPDATE_URL) and return the
/// newest win-v release: its version text and, when the release carries one,
/// the download URL of its MSI. error.NoWinRelease if the feed has no win-v
/// tag; error.HttpStatus (with `failure` filled in) if the server answered
/// anything but 200 - a refusal is a failed check, never "no release" (T3991).
pub fn fetchLatestWinRelease(alloc: Allocator, failure: *update_check.FetchFailure) !LatestRelease {
    const url_owned: ?[]u8 = std.process.getEnvVarOwned(alloc, "GHOZTTY_UPDATE_URL") catch null;
    defer if (url_owned) |u| alloc.free(u);
    const url: []const u8 = if (url_owned) |u| (if (u.len > 0) u else UPDATE_URL) else UPDATE_URL;

    // file:// overrides are read directly (WinINet's InternetOpenUrlW
    // rejects them); this is the acceptance test's canned-feed path.
    if (std.mem.startsWith(u8, url, "file://")) {
        var path = url["file://".len..];
        if (path.len > 2 and path[0] == '/') path = path[1..]; // file:///C:/…
        const f = std.fs.openFileAbsolute(path, .{}) catch return error.ReadFailed;
        defer f.close();
        const data = f.readToEndAlloc(alloc, UPDATE_RESPONSE_MAX) catch return error.ReadFailed;
        defer alloc.free(data);
        return try releaseFromFeed(alloc, data);
    }

    const agent = std.unicode.utf8ToUtf16LeStringLiteral("Ghoztty-UpdateCheck/1.0");
    const inet = w32.InternetOpenW(agent, w32.INTERNET_OPEN_TYPE_PRECONFIG, null, null, 0) orelse
        return error.InternetOpenFailed;
    defer _ = w32.InternetCloseHandle(inet);

    // Convert URL to UTF-16
    var url_buf: [2048]u16 = undefined;
    if (url.len >= url_buf.len) return error.UrlTooLong;
    const url_len = std.unicode.utf8ToUtf16Le(&url_buf, url) catch return error.UrlTooLong;
    url_buf[url_len] = 0;

    // INTERNET_FLAG_SECURE is intentionally omitted: the scheme decides
    // (https for the real channel; the test override serves plain http
    // from 127.0.0.1).
    const flags = w32.INTERNET_FLAG_NO_CACHE_WRITE | w32.INTERNET_FLAG_RELOAD;
    const conn = w32.InternetOpenUrlW(inet, @ptrCast(&url_buf), null, 0, flags, 0) orelse
        return error.InternetOpenUrlFailed;
    defer _ = w32.InternetCloseHandle(conn);

    // T3991: the status decides whether the body is a releases list at all.
    // Before this a 403 "API rate limit exceeded" page was scanned, held no
    // win-v tag, and a manual check told the user they were up to date.
    // InternetOpenUrlW only fills in a status for http(s); a handle that
    // will not say is treated as unreadable, not as a 200.
    const status: u32 = blk: {
        var value: u32 = 0;
        var len: u32 = @sizeOf(u32);
        if (w32.HttpQueryInfoW(
            conn,
            w32.HTTP_QUERY_STATUS_CODE | w32.HTTP_QUERY_FLAG_NUMBER,
            @ptrCast(&value),
            &len,
            null,
        ) == 0) break :blk 0;
        break :blk value;
    };
    if (!update_check.statusIsFeed(status)) {
        var rem_buf: [64]u8 = undefined;
        var reset_buf: [64]u8 = undefined;
        var after_buf: [64]u8 = undefined;
        failure.* = update_check.classifyFailure(
            status,
            queryHeaderUtf8(conn, std.unicode.utf8ToUtf16LeStringLiteral("X-RateLimit-Remaining"), &rem_buf),
            queryHeaderUtf8(conn, std.unicode.utf8ToUtf16LeStringLiteral("X-RateLimit-Reset"), &reset_buf),
            queryHeaderUtf8(conn, std.unicode.utf8ToUtf16LeStringLiteral("Retry-After"), &after_buf),
            std.time.timestamp(),
        );
        return error.HttpStatus;
    }

    // Read the whole response (heap; the releases list is far bigger than
    // the old single-release response).
    var body: std.ArrayList(u8) = .empty;
    defer body.deinit(alloc);
    while (body.items.len < UPDATE_RESPONSE_MAX) {
        try body.ensureUnusedCapacity(alloc, 16 * 1024);
        const dst = body.unusedCapacitySlice();
        var bytes_read: u32 = 0;
        if (w32.InternetReadFile(conn, dst.ptr, @intCast(@min(dst.len, UPDATE_RESPONSE_MAX - body.items.len)), &bytes_read) == 0) {
            return error.ReadFailed;
        }
        if (bytes_read == 0) break;
        body.items.len += bytes_read;
    }

    return try releaseFromFeed(alloc, body.items);
}

/// One response header's value as ASCII/UTF-8 text in `out`, or null when the
/// response has no such header (or it does not fit). The header values this
/// reads - rate-limit counters and clocks - are short decimal numbers.
pub fn queryHeaderUtf8(conn: w32.HINTERNET, comptime name: [:0]const u16, out: []u8) ?[]const u8 {
    // HTTP_QUERY_CUSTOM: the buffer goes in holding the name, comes back
    // holding the value; the length is in BYTES both ways.
    var wbuf: [64]u16 = undefined;
    if (name.len + 1 > wbuf.len) return null;
    @memcpy(wbuf[0..name.len], name);
    wbuf[name.len] = 0;
    var len: u32 = @sizeOf(@TypeOf(wbuf));
    if (w32.HttpQueryInfoW(conn, w32.HTTP_QUERY_CUSTOM, @ptrCast(&wbuf), &len, null) == 0) return null;
    const chars = @min(len / 2, wbuf.len);
    if (chars > out.len) return null;
    // ASCII only: anything else is not one of the numbers this reads.
    for (wbuf[0..chars], 0..) |c, i| {
        if (c > 0x7f) return null;
        out[i] = @intCast(c);
    }
    return out[0..chars];
}

/// Pull the newest win-v release out of a releases-list body. Shared by both
/// arms of `fetchLatestWinRelease` so the canned `file://` feed the acceptance
/// test serves is parsed by exactly the code the network path uses.
pub fn releaseFromFeed(alloc: Allocator, data: []const u8) !LatestRelease {
    const ver = update_check.findLatestWinVersion(data) orelse return error.NoWinRelease;
    const version = try alloc.dupe(u8, ver);
    errdefer alloc.free(version);
    // A side-by-side install takes the portable ZIP and never the MSI (T4155):
    // msiexec would install a second, flat copy somewhere else. So does an
    // MSI install that is about to migrate to that layout (T4165).
    if (updateMode(alloc).takesZip()) {
        const zip = update_sbs.findZipAsset(alloc, data, ver) orelse
            return .{ .version = version, .asset_url = null };
        return .{ .version = version, .asset_url = zip.url, .asset_digest = zip.digest };
    }
    const asset_url: ?[]u8 = if (update_apply.findMsiUrl(data, ver)) |u|
        try alloc.dupe(u8, u)
    else
        null;
    return .{ .version = version, .asset_url = asset_url };
}
