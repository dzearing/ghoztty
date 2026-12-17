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
const update_click = @import("update_click.zig");
const install_location = @import("install_location.zig");
const update_apply = @import("update_apply.zig");
const update_auto_apply = @import("update_auto_apply.zig");
const update_install = @import("update_install.zig");
const quit_deadline = @import("quit_deadline.zig");
const update_sbs = @import("update_sbs.zig");
const msi_migrate = @import("msi_migrate.zig");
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

const Allocator = App.Allocator;
const Config = App.Config;
const PANE_SCOPES_TIMER_ID = App.PANE_SCOPES_TIMER_ID;
const UPDATE_RECHECK_MS = App.UPDATE_RECHECK_MS;
const WM_APP_CONFIG_FILE_CHANGED = App.WM_APP_CONFIG_FILE_CHANGED;
const downloadExpect = App.downloadExpect;
const fetchLatestWinRelease = App.fetchLatestWinRelease;
const log = App.log;
const orphanEnvMs = App.orphanEnvMs;
const updateMode = App.updateMode;

// -----------------------------------------------------------------------
// Update Checker (first half; the rest is in app_update_apply.zig)
// -----------------------------------------------------------------------

/// GitHub releases-list API URL for this fork (newest-first). The update
/// check scans it for the newest `win-v*` tag (update_check.zig) — Windows
/// releases live beside the Mac `vX.Y.Z` releases in the same repo, so the
/// list endpoint is used instead of /latest (which points at the Mac
/// channel). Overridable via GHOZTTY_UPDATE_URL, which also force-enables
/// the check in non-channel builds so test/win32/update-check.ps1 can point
/// a plain Debug build at a local fake server.
pub const UPDATE_URL = "https://api.github.com/repos/dzearing/ghoztty/releases?per_page=30";

/// Custom message posted from the update thread to the message loop.
/// wparam = heap ptr to an `UpdateFound` the handler takes ownership of, with
/// lparam saying WHO is being answered: 1 = an automatic check found it
/// (balloon), 2 = a download the user consented to finished (install now),
/// 3 = a MANUAL check found it, so the answer is a window rather than a
/// balloon (T1565).
/// wparam == 0 carries manual-check feedback instead: lparam 0 = up to
/// date, 1 = check failed, 2 = a download failed (only posted for checks the
/// user asked for, or for a download the user consented to) — or
/// `update_refresh_code`, which is not feedback at all (T1674), or
/// `update_cancelled_code`, the user's Cancel on that download (T1244).
pub const WM_APP_UPDATE_AVAILABLE: u32 = w32.WM_APP + 2;

/// wparam == 0 lparam for "an automatic check re-found the offer already on
/// screen": nothing to say, but the badge is repainted so its colour catches up
/// with how long the offer has been outstanding (T1674).
pub const update_refresh_code: isize = 4;

/// wparam == 0 lparam for "the user pressed Cancel on a consented download"
/// (T1244). Not a failure, so it raises no failure window: the panel has
/// already said "Download cancelled", and the offer stays up so the balloon
/// can start the download again.
pub const update_cancelled_code: isize = 5;

/// What a completed update check hands the GUI thread. Heap-allocated and
/// handed over by pointer rather than assembled from wparam/lparam widths:
/// there are three owned strings now, and a static buffer here would be a
/// race between the worker writing and the message thread reading.
pub const UpdateFound = struct {
    /// The newer release's version text ("1.5.0").
    version: []u8,
    /// Its `.msi` asset URL, or null when the release has no installable
    /// package (then the offer degrades to opening the release page).
    asset_url: ?[]u8,
    /// A verified package already on disk, when `auto-update = download`
    /// fetched it in the background.
    staged_msi: ?[]u8,
    /// The side-by-side ZIP's published digest (T4155), for a later download.
    asset_digest: ?[]u8 = null,

    pub fn destroy(self: *UpdateFound, alloc: Allocator) void {
        alloc.free(self.version);
        if (self.asset_url) |u| alloc.free(u);
        if (self.staged_msi) |p| alloc.free(p);
        if (self.asset_digest) |d| alloc.free(d);
        alloc.destroy(self);
    }
};

/// Tray-icon notification callback (uCallbackMessage). The wparam is
/// the tray icon's uID; lparam carries NIN_* events.
pub const WM_APP_TRAY: u32 = w32.WM_APP + 3;

/// User-facing GitHub releases page — the update-balloon click fallback
/// when no specific version is known.
///
/// Both of these derive from `about_links.zig` since T714: it is the one place
/// this fork's URLs live, the way Mac's About view derives every destination
/// from a single `githubURL`. Two literals spelling the same repo is how a
/// rename leaves one of them pointing at the old project.
pub const RELEASES_URL = about_links.releases_url;

/// Release page for a specific Windows build; the version text (e.g.
/// "1.4.1") is appended to form .../releases/tag/win-v1.4.1.
pub const RELEASE_TAG_URL_PREFIX = about_links.release_tag_url_prefix;

/// Tray icon and timer IDs for notifications. Distinct IDs mean the
/// desktop and update balloons can coexist without one's auto-cleanup
/// removing the other's icon. The uIDs live in `tray_notify.zig` beside the
/// decode that reads them back off the callback message; the timer ids live in
/// `msg_timer.zig` with every other id on `msg_hwnd`, which is what now makes
/// "distinct" a fact the build checks rather than a claim (T608 — the update
/// balloon's cleanup shared id 3 with the quick-terminal animation).
pub const NOTIF_DESKTOP_UID: u32 = tray_notify.desktop_uid;
pub const NOTIF_DESKTOP_TIMER_ID: usize = msg_timer.notif_desktop;
pub const NOTIF_UPDATE_UID: u32 = tray_notify.update_uid;
pub const NOTIF_UPDATE_TIMER_ID: usize = msg_timer.notif_update;
pub const NOTIF_ORPHAN_UID: u32 = tray_notify.orphan_uid;
pub const NOTIF_ORPHAN_TIMER_ID: usize = msg_timer.notif_orphan;
pub const NOTIF_STALE_UID: u32 = tray_notify.stale_build_uid;
/// The "this app is older than its agent" balloon (T626).
pub const NOTIF_APP_OLDER_UID: u32 = tray_notify.app_outdated_uid;
pub const NOTIF_STALE_TIMER_ID: usize = msg_timer.notif_stale;
pub const NOTIF_APP_OLDER_TIMER_ID: usize = msg_timer.notif_app_outdated;
pub const NOTIF_REOPENED_UID: u32 = tray_notify.update_reopened_uid;
pub const NOTIF_REOPENED_TIMER_ID: usize = msg_timer.notif_update_reopened;
pub const NOTIF_CRASHED_UID: u32 = tray_notify.crash_reopened_uid;
pub const NOTIF_CRASHED_TIMER_ID: usize = msg_timer.notif_crash_reopened;

/// Register a notification-area icon's behavior version, which is what turns
/// the `NIN_*` balloon notifications on. Without it the icon keeps the
/// shell's default pre-5.0 behavior and a balloon click is delivered to
/// nobody — see `tray_notify.zig` for the full story. MSDN: *"NIM_SETVERSION
/// must be called every time a notification area icon is added (NIM_ADD)"*,
/// and the setting does not survive a logoff, so every balloon re-applies it.
/// `added` is what NIM_ADD returned, and it is in the failure message on
/// purpose: SETVERSION addresses an icon by (hWnd, uID), so it fails for an
/// icon that was never created — which is the whole story on a desktop with
/// no shell (a background test desktop, a session with explorer down), where
/// there is no notification area to add to and nothing is wrong with us.
pub fn setNotifyIconVersion(hwnd: w32.HWND, uid: u32, added: bool) void {
    var nid: w32.NOTIFYICONDATAW = std.mem.zeroes(w32.NOTIFYICONDATAW);
    nid.cbSize = @sizeOf(w32.NOTIFYICONDATAW);
    nid.hWnd = hwnd;
    nid.uID = uid;
    // The union is uVersion for THIS message and uTimeout for the others,
    // which is why this cannot ride along on the NIM_ADD struct.
    nid.uVersion_or_uTimeout = w32.NOTIFYICON_VERSION;
    if (w32.Shell_NotifyIconW(w32.NIM_SETVERSION, &nid) == 0) {
        log.warn(
            "NIM_SETVERSION failed for tray uid={d} (NIM_ADD {s}); balloon clicks will not be delivered",
            .{ uid, if (added) "succeeded" else "failed too" },
        );
    }
}

/// Minimum interval between update checks, in seconds. The check
/// timestamp is persisted in %LOCALAPPDATA%/ghostty/update_check_at.
pub const UPDATE_CHECK_INTERVAL_SECS: i64 = 60 * 60; // 1 hour

/// How an update check was requested. Automatic checks (app launch) are
/// gated and throttled; manual checks (`check_for_updates` action) always
/// run and report their outcome in a balloon.
pub const UpdateTrigger = enum { automatic, manual };

/// What `auto-update` asks this platform to do (T1178). Unset means
/// `download`, which is Sparkle's default on the Mac and therefore what
/// "update it like the normal mac ghoztty" means here.
///
/// `GHOZTTY_AUTO_UPDATE=off` overrides it (T3388): the test sandbox's switch,
/// so a release build launched from a sandbox `Programs\Ghoztty` can never
/// fetch the real release and run msiexec against the user's installed
/// product. An explicit GHOZTTY_UPDATE_URL test feed wins over the switch.
pub fn updatePolicy(self: *const App) update_apply.Policy {
    const name: ?[]const u8 = if (self.config.@"auto-update") |au| @tagName(au) else null;
    const alloc = self.core_app.alloc;
    const env: ?[]u8 = std.process.getEnvVarOwned(alloc, "GHOZTTY_AUTO_UPDATE") catch null;
    defer if (env) |e| alloc.free(e);
    return update_apply.policyWithEnv(name, env, envUpdateUrlIsSet(alloc));
}

/// The content fingerprint of every file `cfg` was loaded from (T4071), and
/// which files those were. Null fingerprint when the list cannot be built.
pub fn configDiskState(self: *const App, cfg: *const Config) struct { fp: ?u64, key: u64 } {
    const alloc = self.core_app.alloc;
    const paths = config_watch.loadedPaths(alloc, cfg) catch return .{ .fp = null, .key = 0 };
    defer {
        config_watch.freePaths(alloc, paths);
        alloc.free(paths);
    }
    var key = std.hash.Wyhash.init(0);
    for (paths) |p| {
        key.update(p);
        key.update(&.{0});
    }
    return .{ .fp = config_watch.fingerprint(alloc, paths), .key = key.final() };
}

pub fn configDiskFingerprint(self: *const App, cfg: *const Config) ?u64 {
    return self.configDiskState(cfg).fp;
}

/// Record what a load just read and watch its files (T4071). `fp_before` is
/// the fingerprint taken before the load started: when the load read the same
/// files, that earlier value is the one kept, so an edit made DURING the load
/// still reads as a change afterwards rather than being folded into it.
pub fn rearmConfigWatch(self: *App, cfg: *const Config, fp_before: ?u64) void {
    const alloc = self.core_app.alloc;
    const now = self.configDiskState(cfg);
    self.config_disk_fp = if (fp_before != null and now.key == self.config_watch_paths_key)
        fp_before
    else
        now.fp;
    self.config_watch_paths_key = now.key;

    const hwnd = self.msg_hwnd orelse return;
    // Debug seam: GHOZTTY_CONFIG_WATCH=0 arms no watch, so
    // test\win32\config-live-reload.ps1 can prove the pre-update re-check
    // catches an edit on its own. Compiled out of every release build.
    if (comptime build_config.is_debug) {
        if (std.process.getEnvVarOwned(alloc, "GHOZTTY_CONFIG_WATCH")) |v| {
            defer alloc.free(v);
            if (std.mem.eql(u8, std.mem.trim(u8, v, " \t\r\n"), "0")) {
                self.config_watch_set.stop();
                log.info("config watch: off (GHOZTTY_CONFIG_WATCH=0)", .{});
                return;
            }
        } else |_| {}
    }
    const paths = config_watch.loadedPaths(alloc, cfg) catch return;
    defer {
        config_watch.freePaths(alloc, paths);
        alloc.free(paths);
    }
    self.config_watch_set.arm(alloc, hwnd, WM_APP_CONFIG_FILE_CHANGED, paths);
}

/// Reload the config when a file it came from no longer holds what the last
/// load read (T4071) - the same hard reload `+reload` performs. Called by the
/// file watch's debounce and, as the backstop that does not depend on a
/// notification arriving, before every automatic update step: a user who
/// turned `auto-update` off in an editor is obeyed at the next decision even
/// if the watch missed the save.
pub fn reloadConfigIfChangedOnDisk(self: *App, why: []const u8) void {
    const fp = self.configDiskFingerprint(&self.config) orelse return;
    if (self.config_disk_fp) |known| if (known == fp) return;
    log.info("config file changed on disk; reloading (trigger={s})", .{why});
    _ = self.performAction(.app, .reload_config, .{ .soft = false }) catch |err| {
        log.err("config reload after an outside edit failed: {}", .{err});
    };
}

/// Say when a reload changed what `auto-update` asks for (T4071), and what
/// that does to an update already downloaded. Nothing is deleted: a staged
/// package still installs on the user's own click, but no automatic step
/// (`autoApplyEnabled`, the hourly check) will act on it while the policy is
/// not `download`.
pub fn noteUpdatePolicyChange(self: *App, before: update_apply.Policy) void {
    const after = self.updatePolicy();
    if (after == before) return;
    log.info("auto-update policy re-read: {t} (was {t})", .{ after, before });
    if (after != .download) {
        if (self.update_staged_msi != null) {
            log.info("auto-update is now {t}: the staged win-v{s} will not install automatically", .{
                after, self.update_latest_ver orelse "?",
            });
        }
    }
}

/// Start a background thread to check for updates (T24, extended by T1178
/// from notify-only to notify-download-install).
///
/// Automatic checks run only where an update is the right thing to offer:
/// a build stamped with -Dwindows-update-check (the MSI release pipeline
/// sets it), OR any non-Debug build RUNNING FROM the installed-release
/// folder. Portable unpacks and `zig-out` dev builds still never phone home
/// or nag. Checks honor `auto-update = off` and are throttled to one fetch
/// per UPDATE_CHECK_INTERVAL_SECS. The GHOZTTY_UPDATE_URL env override
/// (acceptance-test hook) force-enables the automatic check and bypasses the
/// throttle. Manual checks skip all gates: an explicit user action deserves
/// an answer.
///
/// The location clause is T1217. The build flag alone answers "did the MSI
/// pipeline make these bytes?", and that stopped being the same question as
/// "is this the user's installed terminal" the day the loop's morning refresh
/// started writing a script-built exe over the install: on 2026-08-31 a
/// terminal installed from the website at 07:08 could no longer find updates
/// at 07:49, with nothing on screen to say so. The same staging bytes go to
/// the portable copies too, so the answer could not be moved into the build —
/// it has to be about where the exe is, which is what `install_location`
/// answers.
pub fn startUpdateCheck(self: *App, trigger: UpdateTrigger) void {
    if (trigger == .automatic) {
        const overridden = envUpdateUrlIsSet(self.core_app.alloc);
        if (!self.autoUpdateCheckAllowed() and !overridden) return;
        // T4071: answer the policy from the files as they are NOW.
        self.reloadConfigIfChangedOnDisk("before update check");
        if (self.updatePolicy() == .off) {
            log.info("update check disabled (auto-update = off)", .{});
            return;
        }
        if (!overridden and !self.shouldRunUpdateCheck()) {
            log.debug("skipping update check (last run within {d}s)", .{UPDATE_CHECK_INTERVAL_SECS});
            return;
        }
    }

    // What the user has already been told about, copied HERE (T1171). The
    // repeating check would otherwise re-offer the same release every hour,
    // and the worker cannot read `update_latest_ver` itself: that field is the
    // GUI thread's, written by `showUpdateNotification`, and a worker reading
    // it while a later notification replaced it is a use-after-free rather
    // than a stale answer.
    //
    // It is copied for a MANUAL check too, as of T1563. It used to pass null
    // there — "the user asked, so answer them" implemented in the CALLER —
    // which made a correct behavior depend on a convention living two
    // functions away from the rule it enforced, with nothing asserting it.
    // `update_check.decideNotify` takes the trigger now and never suppresses a
    // manual check, so this argument is only ever the FACT of what was
    // offered, and the policy is in exactly one place.
    const already_offered: ?[]u8 = if (self.update_latest_ver) |v|
        (self.core_app.alloc.dupe(u8, v) catch null)
    else
        null;

    self.update_last_check_ms = std.time.milliTimestamp();
    _ = std.Thread.spawn(thread_stack.config, updateCheckThread, .{ self, trigger, already_offered }) catch |err| {
        log.warn("failed to start update check thread: {}", .{err});
        if (already_offered) |o| self.core_app.alloc.free(o);
    };
}

/// How long between automatic re-checks (T1171). Debug builds honor
/// GHOZTTY_UPDATE_RECHECK_MS so the acceptance script can watch a second tick
/// arrive; release builds always use `UPDATE_RECHECK_MS`.
/// The stale-build check's cadence: `default_ms`, or GHOZTTY_STALE_BUILD_CHECK_MS
/// for both the first fire and the repeat (Debug only, T1211). It exists for
/// test\win32\stale-build-notify.ps1, which has to watch several ticks - the
/// dedupe is a claim about the SECOND tick - and cannot wait a minute for each.
pub fn staleBuildCheckMs(self: *App, default_ms: u32) u32 {
    const v = orphanEnvMs(self.core_app.alloc, "GHOZTTY_STALE_BUILD_CHECK_MS", default_ms);
    return @intCast(std.math.clamp(v, 500, std.math.maxInt(u32)));
}

pub fn updateRecheckIntervalMs(self: *App) u32 {
    const v = orphanEnvMs(
        self.core_app.alloc,
        "GHOZTTY_UPDATE_RECHECK_MS",
        UPDATE_RECHECK_MS,
    );
    return @intCast(std.math.clamp(v, 500, std.math.maxInt(u32)));
}

/// Whether THIS exe may run an automatic update check (T1217).
///
/// Debug builds are excluded outright even from the location clause: a debug
/// build derives its own endpoints and state dir on purpose, and one that
/// happened to be copied into the install folder must not start acting like
/// the user's product.
pub fn autoUpdateCheckAllowed(self: *const App) bool {
    var arena = std.heap.ArenaAllocator.init(self.core_app.alloc);
    defer arena.deinit();
    return install_location.autoUpdateCheckEnabled(arena.allocator());
}

/// True if the GHOZTTY_UPDATE_URL test/debug override is present.
pub fn envUpdateUrlIsSet(alloc: Allocator) bool {
    const v = std.process.getEnvVarOwned(alloc, "GHOZTTY_UPDATE_URL") catch return false;
    defer alloc.free(v);
    return v.len > 0;
}

/// `%LOCALAPPDATA%\ghoztty\update-offer[-debug].txt` (T1673) — the durable
/// record of an outstanding update offer. Caller frees.
///
/// Debug-suffixed, the same coexistence pattern as the palette history and the
/// orphan-notify store beside it, and for a reason this particular file makes
/// sharper than most: an acceptance script drives fake feeds naming versions
/// that do not exist, and an unsuffixed record would leave the user's INSTALLED
/// terminal wearing a dot for `win-v9.9.9`. The throttle stamp next door
/// (`update_check_at`) is shared, which is harmless — the worst it costs is a
/// delayed check — but an offer is a claim about what the user should install,
/// and a test must not be able to make one on their behalf.
pub fn updateOfferPath(self: *App, alloc: Allocator) ?[]u8 {
    _ = self;
    const dir = std.process.getEnvVarOwned(alloc, "LOCALAPPDATA") catch return null;
    defer alloc.free(dir);
    const name = if (comptime build_config.is_debug)
        "update-offer-debug.txt"
    else
        "update-offer.txt";
    return std.fs.path.join(alloc, &.{ dir, "ghoztty", name }) catch null;
}

/// Restore a pending offer from disk at launch (T1673).
///
/// This is what makes the affordance survive a restart, and it is the half of
/// the report that matters most on the box the task was filed from: two
/// verified packages were already staged in `%LOCALAPPDATA%\ghoztty\updates`
/// and the app said nothing about either until the next hourly check happened
/// to succeed. With the record read here, a build that comes up behind wears
/// the dot before it has made a single network call.
///
/// Silent on every failure. A missing, empty or unparseable record is exactly
/// the state the app was in before this existed, and the update check will
/// re-establish the offer within the hour.
pub fn loadPendingUpdate(self: *App) void {
    const alloc = self.core_app.alloc;
    const path = self.updateOfferPath(alloc) orelse return;
    defer alloc.free(path);

    const text = std.fs.cwd().readFileAlloc(alloc, path, 8 * 1024) catch return;
    defer alloc.free(text);

    const rec = update_badge.parse(text) orelse return;
    if (!update_badge.isPending(rec, build_config.version)) {
        // The install landed (or this build overtook the offer some other
        // way). Drop the record rather than leaving a dot that can never be
        // satisfied.
        std.fs.cwd().deleteFile(path) catch {};
        log.info("update offer for win-v{s} is no longer pending (running {s}); record cleared", .{
            rec.version, build_config.version_string,
        });
        return;
    }

    self.update_latest_ver = alloc.dupe(u8, rec.version) catch return;
    self.update_first_offered_ms = rec.first_offered_ms;
    self.update_staged_msi = if (rec.staged_msi) |p| blk: {
        // A package the record names but that is no longer on disk is not a
        // staged install: the click path must download rather than hand
        // msiexec a path that has been cleaned up underneath it.
        std.fs.cwd().access(p, .{}) catch break :blk null;
        // A package for the OTHER update path is not installable here (T4155):
        // an MSI staged before this copy moved to the side-by-side layout, or
        // the reverse. The click path downloads the right one.
        if (update_apply.isStagedZip(p) != updateMode(alloc).takesZip()) break :blk null;
        break :blk alloc.dupe(u8, p) catch null;
    } else null;
    self.update_pending = true;
    log.info("restored pending update offer win-v{s} (first offered {d}, staged={})", .{
        rec.version, rec.first_offered_ms, self.update_staged_msi != null,
    });
}

/// Write the durable record for the offer now held in `update_latest_ver`.
/// Best-effort: losing it costs the affordance a restart, never an update.
pub fn savePendingUpdate(self: *App) void {
    const alloc = self.core_app.alloc;
    const version = self.update_latest_ver orelse return;
    const path = self.updateOfferPath(alloc) orelse return;
    defer alloc.free(path);

    var buf: [1024]u8 = undefined;
    const text = update_badge.serialize(&buf, .{
        .version = version,
        .first_offered_ms = self.update_first_offered_ms,
        .staged_msi = self.update_staged_msi,
    }) orelse return;

    if (std.fs.path.dirname(path)) |d| std.fs.cwd().makePath(d) catch {};
    const f = std.fs.cwd().createFile(path, .{ .truncate = true }) catch return;
    defer f.close();
    f.writeAll(text) catch {};
}

/// The offer the chrome should be showing, or null when there is nothing
/// waiting. Read by the menu build and by the dot's paint, both on the GUI
/// thread.
pub const PendingUpdate = struct {
    version: []const u8,
    staged: bool,
    urgency: update_badge.Urgency,
    /// An install of this offer already failed this session (T2322).
    failed: bool = false,
};

pub fn pendingUpdate(self: *const App) ?PendingUpdate {
    if (!self.update_pending) return null;
    const version = self.update_latest_ver orelse return null;
    return .{
        .version = version,
        .staged = self.update_staged_msi != null,
        .failed = self.update_last_install_failed,
        .urgency = update_badge.urgencyFor(
            self.update_first_offered_ms,
            std.time.milliTimestamp(),
        ),
    };
}

/// Repaint every window's chrome so the dot appears, escalates or goes away.
///
/// Both hosts are invalidated because either can be the one carrying it: a
/// merged-chrome window hangs the menu off the caption's "…" and leaves the
/// strip's "≡" rect zero, and a standalone one does the opposite.
pub fn refreshUpdateAffordance(self: *App) void {
    for (self.windows.items) |win| {
        win.invalidateTabBar();
        win.invalidateCaption();
    }
}

/// An automatic check found the offer that is already on screen (T1674).
/// Repaint so the badge's rung is recomputed against `now`, and say which rung
/// that is — the log line is how an idle window's escalation is observable at
/// all, since nothing else about this path is visible until the colour moves.
pub fn refreshOutstandingOffer(self: *App) void {
    const pending = self.pendingUpdate() orelse return;
    self.refreshUpdateAffordance();
    log.info("update affordance refreshed for win-v{s} (urgency={t})", .{
        pending.version, pending.urgency,
    });
}

/// Refresh every all-windows pane sidebar soon, once, however many windows ask
/// before it runs (T1935). Each window's title-driven refresh asks; with a
/// dozen spinner titles that was a dozen full rebuilds of every list per tick.
pub fn schedulePaneScopes(self: *App) void {
    if (self.pane_scopes_armed) return;
    const mh = self.msg_hwnd orelse {
        PaneSidebar.refreshScopesLive(self.windows.items);
        return;
    };
    if (w32.SetTimer(mh, PANE_SCOPES_TIMER_ID, Window.SIDEBAR_SYNC_MS, null) == 0) {
        PaneSidebar.refreshScopesLive(self.windows.items);
        return;
    }
    self.pane_scopes_armed = true;
}

/// Read the persisted "last checked at" timestamp; return true if
/// it's missing/stale. Updates the file with the current timestamp on
/// the way out so a successful return throttles the next call.
pub fn shouldRunUpdateCheck(self: *App) bool {
    const alloc = self.core_app.alloc;
    const dir = std.process.getEnvVarOwned(alloc, "LOCALAPPDATA") catch return true;
    defer alloc.free(dir);
    const path = std.fs.path.join(alloc, &.{ dir, "ghoztty", "update_check_at" }) catch return true;
    defer alloc.free(path);

    const now = std.time.timestamp();
    if (std.fs.cwd().openFile(path, .{})) |f| {
        defer f.close();
        var buf: [32]u8 = undefined;
        const n = f.readAll(&buf) catch 0;
        const text = std.mem.trim(u8, buf[0..n], " \t\r\n");
        if (std.fmt.parseInt(i64, text, 10)) |last| {
            if (now - last < UPDATE_CHECK_INTERVAL_SECS) return false;
        } else |_| {}
    } else |_| {}

    // Write (or create) the file with the current timestamp.
    if (std.fs.cwd().makePath(std.fs.path.dirname(path) orelse return true)) |_| {} else |_| {}
    if (std.fs.cwd().createFile(path, .{ .truncate = true })) |f| {
        defer f.close();
        var ts_buf: [32]u8 = undefined;
        const s = std.fmt.bufPrint(&ts_buf, "{d}", .{now}) catch return true;
        f.writeAll(s) catch {};
    } else |_| {}
    return true;
}

/// What a completed update check concluded. Every exit of `runUpdateCheck`
/// returns one of these, and `reportManualOutcome` answers every one of them
/// — which is what makes "a manual check always gets an answer" a property of
/// the code rather than a thing each new branch has to remember (T1563).
///
/// Adding a variant here without answering it below is a compile error, and
/// that is the whole point: the defect this shape prevents is a future early
/// `return` that happens to be silent.
pub const UpdateCheckOutcome = enum {
    /// A newer release was found and the offer went out (balloon, plus the
    /// pre-downloaded package behind it when there was one).
    offered,
    /// The running build is the newest published one.
    up_to_date,
    /// The feed carries no win-v release at all.
    no_release,
    /// The fetch or the parse failed.
    failed,
    /// An automatic check found a newer release it had already offered
    /// recently, and stayed quiet (T1171). Unreachable for a manual check:
    /// `update_check.decideNotify` never suppresses one.
    suppressed,
    /// The check worked but the offer could not be delivered — an allocation
    /// failed, or the message window was already gone. Rare, and it used to
    /// be silent even for a user who had asked.
    undeliverable,
};

/// Background thread: fetch the releases list from GitHub, find the newest
/// win-v release, compare with the current version, post a message if newer.
///
/// A MANUAL check always reports back (T1563): the user asked a direct
/// question, so every way this can end — including one that found nothing to
/// say — turns into something on screen. The single exit below is how that is
/// guaranteed; `runUpdateCheck` has no side channel to return through.
pub fn updateCheckThread(app: *App, trigger: UpdateTrigger, already_offered: ?[]u8) void {
    const alloc = app.core_app.alloc;
    defer if (already_offered) |o| alloc.free(o);

    const outcome = runUpdateCheck(app, trigger, already_offered);
    if (trigger == .manual) reportManualOutcome(app, outcome);
}

/// Turn a finished check into what the user who ASKED for it sees. Exhaustive
/// on purpose: there is no `else` branch, so a new outcome cannot be added
/// without deciding what a manual caller is told about it.
pub fn reportManualOutcome(app: *App, outcome: UpdateCheckOutcome) void {
    switch (outcome) {
        // The balloon offering the update IS the answer; a second "up to
        // date" balloon behind it would contradict it.
        .offered => {},
        .up_to_date, .no_release => postUpdateFeedback(app, 0),
        .failed => postUpdateFeedback(app, 1),
        // Both of these are "I could not answer you", and saying so is the
        // requirement — the T1563 incident is what silence here looks like
        // from outside: an app that appears current while it is eleven
        // releases behind.
        .suppressed, .undeliverable => {
            log.warn("manual update check ended {t} with nothing to show; reporting a failed check", .{outcome});
            postUpdateFeedback(app, 1);
        },
    }
}

/// The check itself. Returns what it concluded; posts the offer but never the
/// manual feedback, which is `updateCheckThread`'s single exit.
pub fn runUpdateCheck(
    app: *App,
    trigger: UpdateTrigger,
    already_offered: ?[]u8,
) UpdateCheckOutcome {
    const alloc = app.core_app.alloc;
    // T1563: the log could not tell an hourly tick from a user who asked,
    // which is precisely the distinction the incident turned on. It can now.
    const how = @tagName(trigger);

    var failure: update_check.FetchFailure = .{};
    app.update_fail_detail.store(0, .release);
    var release = fetchLatestWinRelease(alloc, &failure) catch |err| switch (err) {
        error.NoWinRelease => {
            // A 200 releases list with no win-v tag (or a fake feed without
            // one): nothing to offer, which for a manual check reads as
            // "you're up to date". Only a 200 reaches here (T3991).
            log.info("update check ({s}): no win-v release found", .{how});
            return .no_release;
        },
        error.HttpStatus => {
            // T3991: GitHub refused (a rate limit, a 5xx, a portal page).
            // That is a failed check, and the user who asked is told why.
            if (failure.retry_minutes) |m| {
                log.warn("update check ({s}) failed: HTTP {d} rate_limited={} retry_in={d}m", .{
                    how, failure.status, failure.rate_limited, m,
                });
            } else {
                log.warn("update check ({s}) failed: HTTP {d} rate_limited={}", .{
                    how, failure.status, failure.rate_limited,
                });
            }
            app.update_fail_detail.store(update_check.packFailure(failure), .release);
            return .failed;
        },
        else => {
            log.warn("update check ({s}) failed: {}", .{ how, err });
            return .failed;
        },
    };

    // Compare against the binary's own version (from -Dversion-string,
    // which the MSI release pipeline stamps with the win-v tag's semver).
    const current_sv = build_config.version;
    if (!update_check.isNewer(current_sv, release.version)) {
        log.info("update check ({s}): up to date (current={s} latest=win-v{s})", .{
            how, build_config.version_string, release.version,
        });
        release.deinit(alloc);
        return .up_to_date;
    }
    log.info("update available ({s}): current={s} latest=win-v{s} msi={s}", .{
        how,
        build_config.version_string,
        release.version,
        release.asset_url orelse "(none published)",
    });

    // Already offered this exact version today, so an AUTOMATIC check says
    // nothing (T1171). Returning before the pre-download matters as much as
    // before the balloon: a deferred update would otherwise re-fetch its
    // package every tick. A manual check never lands here — `decideNotify`
    // answers `.offer` for one unconditionally (T1563).
    const decision = update_check.decideNotify(
        switch (trigger) {
            .automatic => .automatic,
            .manual => .manual,
        },
        already_offered,
        app.update_offered_at_ms.load(.acquire),
        release.version,
        std.time.milliTimestamp(),
    );
    if (decision == .suppress) {
        log.info("update check: win-v{s} already offered; not re-notifying", .{release.version});
        release.deinit(alloc);
        // Quiet is not the same as idle (T1674). The badge's colour is decided
        // at paint time from how long the offer has been outstanding, and until
        // now only a NEW offer forced a paint - so a window nobody touched could
        // wear yesterday's green a day past the amber line. The check already
        // knows the offer is still out; a repaint is all that knowledge costs.
        postUpdateFeedback(app, update_refresh_code);
        return .suppressed;
    }

    // `auto-update = download` (the default) fetches the package here, on the
    // worker, so the click that follows the balloon installs immediately
    // instead of starting a transfer the user waits through. A download that
    // fails is not an error the user is shown: the notification still goes
    // out, and the click path downloads again with feedback.
    var staged: ?[]u8 = null;
    if (app.updatePolicy() == .download) {
        if (release.asset_url) |url| {
            // No progress panel here: this download is unprompted background
            // work the user did not ask for and is not waiting on. The panel
            // belongs to the click path, where somebody IS waiting (T1195).
            staged = update_install.download(alloc, url, release.version, downloadExpect(url, release.asset_digest), null) catch |err| blk: {
                log.warn("update pre-download failed: {}", .{err});
                break :blk null;
            };
        }
    }
    if (staged != null) log.info("update staged for win-v{s}", .{release.version});

    const found = alloc.create(UpdateFound) catch {
        if (staged) |p| alloc.free(p);
        release.deinit(alloc);
        return .undeliverable;
    };
    found.* = .{
        .version = release.version,
        .asset_url = release.asset_url,
        .staged_msi = staged,
        .asset_digest = release.asset_digest,
    };

    const hwnd = app.msg_hwnd orelse {
        found.destroy(alloc);
        return .undeliverable;
    };

    // Hand ownership of the heap payload to the message handler. This avoids a
    // static-buffer race between this worker thread writing and the message
    // thread reading. lparam carries WHO asked (T1565): a manual check is
    // answered in a window, an automatic one in a balloon.
    const audience: isize = if (trigger == .manual) 3 else 1;
    if (w32.PostMessageW(hwnd, WM_APP_UPDATE_AVAILABLE, @intFromPtr(found), audience) == 0) {
        // PostMessage failed (e.g., HWND already destroyed). Free here since
        // the handler will never run.
        found.destroy(alloc);
        return .undeliverable;
    }
    return .offered;
}

/// Post manual-check feedback to the GUI thread: code 0 = up to date,
/// 1 = check failed, 2 = a consented download failed (see
/// WM_APP_UPDATE_AVAILABLE's encoding).
pub fn postUpdateFeedback(app: *App, code: isize) void {
    const hwnd = app.msg_hwnd orelse return;
    _ = w32.PostMessageW(hwnd, WM_APP_UPDATE_AVAILABLE, 0, code);
}

/// Worker for a download the user consented to at the balloon (the
/// `auto-update = check` path, or a background pre-download that failed).
/// Posts the staged package back so the GUI thread can install it.
///
/// `shared` is the progress channel the panel reads (T1195); this thread
/// holds one of its two references and releases it on every exit, including
/// the failure paths, so a panel that has already closed frees it here.
pub fn updateDownloadThread(app: *App, version: []u8, url: []u8, digest: ?[]u8, shared: *update_progress.Shared) void {
    const alloc = app.core_app.alloc;
    defer alloc.free(version);
    defer alloc.free(url);
    defer if (digest) |d| alloc.free(d);
    defer shared.release(alloc);

    const staged: []u8 = update_install.download(alloc, url, version, downloadExpect(url, digest), .{
        .ctx = shared,
        .report = reportUpdateProgress,
        .abort = &shared.abort,
    }) catch |err| {
        if (err == error.Cancelled) {
            log.info("update download cancelled by the user; nothing staged", .{});
            shared.finish(.cancelled);
            postUpdateFeedback(app, update_cancelled_code);
            return;
        }
        log.warn("update download failed: {}", .{err});
        shared.finish(.failed);
        postUpdateFeedback(app, 2);
        return;
    };
    shared.finish(.ok);

    const found = alloc.create(UpdateFound) catch {
        alloc.free(staged);
        return;
    };
    found.* = .{
        .version = alloc.dupe(u8, version) catch {
            alloc.destroy(found);
            alloc.free(staged);
            return;
        },
        .asset_url = null,
        .staged_msi = staged,
    };

    const hwnd = app.msg_hwnd orelse {
        found.destroy(alloc);
        return;
    };
    // lparam 2 = "the user already consented; install it".
    if (w32.PostMessageW(hwnd, WM_APP_UPDATE_AVAILABLE, @intFromPtr(found), 2) == 0) {
        found.destroy(alloc);
    }
}

/// `update_install.Progress` shim: two relaxed atomic stores, called from the
/// download thread after every chunk. Deliberately does nothing else — the
/// panel's timer is what turns these numbers into pixels, so the transfer
/// never waits on a repaint.
pub fn reportUpdateProgress(ctx: *anyopaque, received: u64, total: u64) void {
    const shared: *update_progress.Shared = @ptrCast(@alignCast(ctx));
    shared.report(received, total);
}

/// Remember what a check found, so the click that follows — a balloon's, or
/// the manual dialog's button (T1565) — has something to act on. The caller
/// (message handler) still owns and frees `found`.
pub fn rememberUpdate(self: *App, found: *UpdateFound) void {
    const alloc = self.core_app.alloc;
    const now = std.time.milliTimestamp();

    // The STALENESS clock, decided before the version text is replaced —
    // `advance` needs to compare the old offer with the new one (T1673).
    // `update_offered_at_ms` below is a different clock for a different
    // question: that one is "when did we last interrupt them", reset by every
    // daily re-offer, and this one is "how far behind are they", which a
    // re-offer of the same version must never walk back to green.
    const advanced = update_badge.advance(
        if (self.update_pending) if (self.update_latest_ver) |v| update_badge.Record{
            .version = v,
            .first_offered_ms = self.update_first_offered_ms,
        } else null else null,
        found.version,
        null, // filled from `update_staged_msi` when the record is written
        now,
    );

    if (self.update_latest_ver) |old| alloc.free(old);
    self.update_latest_ver = alloc.dupe(u8, found.version) catch null;
    // When, so the automatic dedupe can expire rather than hold forever
    // (T1563). Written here because this is the moment the user was actually
    // told, which is the thing the expiry measures from.
    self.update_offered_at_ms.store(now, .release);
    if (self.update_asset_url) |old| alloc.free(old);
    self.update_asset_url = if (found.asset_url) |u| (alloc.dupe(u8, u) catch null) else null;
    if (self.update_staged_msi) |old| alloc.free(old);
    self.update_staged_msi = if (found.staged_msi) |p| (alloc.dupe(u8, p) catch null) else null;
    // The digest only travels with an asset: a found with no URL (a finished
    // consented download) keeps the one already held.
    if (found.asset_url != null) {
        if (self.update_asset_digest) |old| alloc.free(old);
        self.update_asset_digest = if (found.asset_digest) |d| (alloc.dupe(u8, d) catch null) else null;
    }

    // The PERSISTENT half (T1673): the offer outlives this balloon, and the
    // affordance that says so goes up now and stays up until the install
    // lands.
    self.update_first_offered_ms = advanced.first_offered_ms;
    self.update_pending = true;
    self.savePendingUpdate();
    self.refreshUpdateAffordance();
    // Said here rather than after the balloon, because the balloon is allowed
    // to fail and this is the surface that does not depend on it (T1566).
    log.info("update affordance up for win-v{s} (menu dot + Install row, staged={})", .{
        found.version, self.update_staged_msi != null,
    });
}

/// Show a notification balloon that an update is available — the AUTOMATIC
/// arm's report (T1565: a manual check answers in a window instead, because
/// the person who asked is looking at the app). A balloon is the polite way to
/// interrupt somebody who did not ask, and that is exactly what this is.
pub fn showUpdateNotification(self: *App, found: *UpdateFound) void {
    if (found.version.len == 0) return;
    log.info("showing update balloon for win-v{s}", .{found.version});
    self.rememberUpdate(found);

    // Three sentences, one per state, because they promise different things:
    // a staged package installs on the spot, an asset still has to be fetched,
    // and a release with neither is the old notify-only outcome.
    var body_utf8: [256]u8 = undefined;
    const body = if (self.update_staged_msi != null) std.fmt.bufPrint(
        &body_utf8,
        "Version {s} is ready to install.\nClick to install and restart.",
        .{found.version},
    ) catch return else if (self.update_asset_url != null) std.fmt.bufPrint(
        &body_utf8,
        "Version {s} is available.\nClick to download and install.",
        .{found.version},
    ) catch return else std.fmt.bufPrint(
        &body_utf8,
        "Version {s} is available.\nClick to open the download page.",
        .{found.version},
    ) catch return;
    self.showUpdateBalloon("Ghoztty Update Available", body);
}

/// Answer a MANUAL check that found an update — in a window, not a balloon
/// (T1565).
///
/// The distinction is consent. An unsolicited offer belongs in a balloon,
/// because a balloon is the polite way to interrupt somebody who did not ask.
/// A manual check is not unsolicited: the user asked a direct question with a
/// click, they are looking at the app, and the answer has to land where they
/// are already looking. It also has to land AT ALL — `Shell_NotifyIconW` is
/// allowed to fail or be ignored (Focus Assist, a shell that refused the icon,
/// a full-screen app), and when it is, "no update" and "the answer was thrown
/// away" look identical from where the user sits.
pub fn showManualUpdateOffer(self: *App, found: *UpdateFound) void {
    if (found.version.len == 0) return;
    log.info("showing update dialog for win-v{s} (manual)", .{found.version});
    self.rememberUpdate(found);

    // Exactly the dialog a balloon click raises: "Install and Restart" /
    // "Later", with the download and the restart behind it. A manual check
    // that finds something installable simply skips the balloon in between.
    if (self.offerUpdate()) return;

    // Nothing installable — the release published no package. Say what was
    // found and offer the page, which is what the balloon's click did.
    var text_buf: [512]u8 = undefined;
    const text = std.fmt.bufPrint(
        &text_buf,
        "Ghoztty {s} is available. You have {s}.\n\n" ++
            "This release has no installer to download automatically.",
        .{ found.version, build_config.version_string },
    ) catch return;
    if (self.showUpdateAnswer(
        std.unicode.utf8ToUtf16LeStringLiteral("Ghoztty Update Available"),
        text,
        .info,
        std.unicode.utf8ToUtf16LeStringLiteral("Open Download Page"),
        std.unicode.utf8ToUtf16LeStringLiteral("Later"),
    ) == .ok) self.openUpdateReleasePage() else self.noteUpdateDeferred();
}

/// The user answered an update offer with "Later" (T1232). That is a deferral,
/// not a dismissal: it must leave the menu dot, the "Install Update" row and
/// the on-disk offer exactly as they were, so somebody who declines - or who
/// never saw the balloon at all - can still find the update in the window
/// without knowing a command name. Only "Cancel or Skip Update"
/// (`dismissUpdate`) puts the offer away.
///
/// The line reports the affordance's ACTUAL state, read back through
/// `pendingUpdate()` - the one function the dot, the menu row and the palette
/// all read - so a regression that clears it on Later shows up as
/// `affordance=gone` rather than as a sentence that is true by construction.
pub fn noteUpdateDeferred(self: *App) void {
    if (self.pendingUpdate()) |pending| {
        log.info("update: user deferred win-v{s}; affordance=up (urgency={t})", .{
            pending.version, pending.urgency,
        });
    } else {
        log.info("update: user deferred win-v{s}; affordance=gone", .{
            self.update_latest_ver orelse "?",
        });
    }
}

/// Show manual-check feedback: code 0 = up to date, 2 = a download the user
/// consented to failed, anything else = the check itself failed.
///
/// Every code here is an answer to something the user DID — they clicked
/// "Check for Updates…", or they consented to a download — so all three land
/// in a window (T1565). The automatic arm never reaches this function.
pub fn showUpdateFeedback(self: *App, code: isize) void {
    if (code == update_cancelled_code) {
        // The user changed their mind (T1244). The download is over, so the
        // balloon may start another; the offer itself was never consumed.
        self.update_download_inflight = false;
        self.noteUpdateDeferred();
        return;
    }
    if (code == 0) {
        var body_utf8: [256]u8 = undefined;
        const body = std.fmt.bufPrint(
            &body_utf8,
            "Ghoztty is up to date (version {s}).",
            .{build_config.version_string},
        ) catch return;
        _ = self.showUpdateAnswer(
            std.unicode.utf8ToUtf16LeStringLiteral("Ghoztty"),
            body,
            .info,
            std.unicode.utf8ToUtf16LeStringLiteral("OK"),
            null,
        );
        return;
    }

    var why_buf: [256]u8 = undefined;
    const text = if (code == 2) blk: {
        self.update_download_inflight = false;
        break :blk "The update could not be downloaded.";
    } else update_check.failureText(
        &why_buf,
        update_check.unpackFailure(self.update_fail_detail.load(.acquire)),
    );
    if (self.showUpdateAnswer(
        std.unicode.utf8ToUtf16LeStringLiteral("Ghoztty"),
        text,
        .warning,
        std.unicode.utf8ToUtf16LeStringLiteral("Open Releases Page"),
        std.unicode.utf8ToUtf16LeStringLiteral("Close"),
    ) == .ok) self.openUpdateReleasePage();
}

/// The one place a manual update answer becomes a window. `cancel_label` null
/// makes it a single-button acknowledgement.
///
/// Anchored on the focused window (the first one otherwise), which is brought
/// forward first: an answer the user asked for behind three other windows is
/// the balloon problem again in a different shape.
pub fn showUpdateAnswer(
    self: *App,
    title: [*:0]const u16,
    text_utf8: []const u8,
    icon: ConfirmDialog.Icon,
    ok_label: [:0]const u16,
    cancel_label: ?[:0]const u16,
) ConfirmDialog.Result {
    const alloc = self.core_app.alloc;
    const text_w = std.unicode.utf8ToUtf16LeAllocZ(alloc, text_utf8) catch return .cancel;
    defer alloc.free(text_w);

    const owner: ?*Window = self.updateDialogOwner();
    if (owner) |win| {
        if (win.hwnd) |wh| _ = w32.SetForegroundWindow(wh);
    }
    log.info("update answer dialog: {s}", .{text_utf8});
    return ConfirmDialog.show(
        self,
        if (owner) |win| win.hwnd else null,
        if (owner) |win| win.scale else 1.0,
        if (owner) |win| (if (win.getActiveSurface()) |s| s.hwnd else null) else null,
        .{
            .title = title,
            .text = text_w,
            .icon = icon,
            .style = if (cancel_label == null) .ok_only else .ok_cancel,
            .default_cancel = false,
            .ok_label = ok_label,
            .cancel_label = cancel_label orelse std.unicode.utf8ToUtf16LeStringLiteral("Cancel"),
        },
    );
}

/// The window a manual update answer hangs off: the active one when it is
/// ours, else the first shown un-minimized one (T4415), null with no windows.
pub fn updateDialogOwner(self: *App) ?*Window {
    if (self.windows.items.len == 0) return null;
    // T215: the active window, not `GetForegroundWindow() == hwnd` - there is
    // no foreground window at all on a background desktop, so the bare
    // comparison would send every manual update answer to windows.items[0].
    // T4415: and never a minimized or hidden window when a shown one exists -
    // the dialog centers on its owner, so a minimized first window put the
    // update question off screen. `pickOwner` is the rule (unit-tested).
    const act = w32.activation();
    var cands: [256]update_click.Candidate = undefined;
    const n = @min(self.windows.items.len, cands.len);
    for (self.windows.items[0..n], cands[0..n]) |win, *c| {
        const wh = win.hwnd orelse {
            c.* = .{ .active = false, .visible = false, .iconic = false };
            continue;
        };
        c.* = .{
            .active = window_active.isActive(act, @intFromPtr(wh)),
            .visible = w32.IsWindowVisible(wh) != 0,
            .iconic = w32.IsIconic(wh) != 0,
        };
    }
    const win = self.windows.items[update_click.pickOwner(cands[0..n]) orelse 0];
    if (win.hwnd) |wh| if (w32.IsIconic(wh) != 0) {
        _ = w32.ShowWindow(wh, w32.SW_RESTORE);
    };
    return win;
}

/// Open the release page for the version a check found, or the releases list
/// when there is no version to name (an up-to-date or failed check).
pub fn openUpdateReleasePage(self: *App) void {
    var url_buf: [256]u8 = undefined;
    const url: []const u8 = if (self.update_latest_ver) |v|
        std.fmt.bufPrint(&url_buf, RELEASE_TAG_URL_PREFIX ++ "{s}", .{v}) catch RELEASES_URL
    else
        RELEASES_URL;
    self.openUrl(url);
}

/// Put the waiting offer away (T1754): the palette's "Cancel or Skip Update",
/// Mac's `updateViewModel.state.cancel()` — which answers Sparkle's offer with
/// `.dismiss`. That is "not now", not "never": the dot, the menu row and both
/// palette rows go, and the release comes back the way any offer does — the
/// next automatic check once today's re-notify window has run out (T1563), or
/// at once from "Check for Updates…".
///
/// The durable record goes too, so a restart does not resurrect what the user
/// just put away, and the staleness clock restarts with the next offer: the
/// badge had been escalating toward "you are falling behind", and the user has
/// now answered it. The version text stays, because the release-page link
/// still reads it; nothing shows it while `update_pending` is false.
pub fn dismissUpdate(self: *App) void {
    if (!self.update_pending) return;
    self.update_pending = false;
    const alloc = self.core_app.alloc;
    if (self.updateOfferPath(alloc)) |path| {
        defer alloc.free(path);
        std.fs.cwd().deleteFile(path) catch {};
    }
    self.refreshUpdateAffordance();
    log.info("update: user dismissed the offer for win-v{s}", .{self.update_latest_ver orelse "?"});
}

/// Act on a click of the update balloon (T1178). Returns true when the click
/// was handled as an offer to install — false means there is nothing
/// installable and the caller should fall back to opening the release page,
/// which is exactly what this notification did before there was an installer.
///
/// The confirmation is mandatory and it is Ghoztty's own dialog rather than
/// msiexec's: what the user is consenting to is their terminal CLOSING, and
/// that sentence has to be said by the thing that is about to close.
pub fn offerUpdate(self: *App) bool {
    const alloc = self.core_app.alloc;
    // T4415: every click ends in one named, visible outcome and one log line.
    const outcome = update_click.decide(.{
        .have_version = self.update_latest_ver != null,
        .have_package = self.update_staged_msi != null or self.update_asset_url != null,
        .prompt_open = self.update_prompt_open,
        .downloading = self.update_download_inflight,
        .installing = self.update_sbs_applying,
    });
    log.warn("update-click: {s} (latest={s} staged={} url={} windows={d})", .{
        outcome.text(),                    self.update_latest_ver orelse "none",
        self.update_staged_msi != null,    self.update_asset_url != null,
        self.windows.items.len,
    });
    switch (outcome) {
        .check_instead => return false,
        .already_open => {
            // A second click must not stack a second modal; it raises the one
            // that is open, wherever it went.
            if (self.update_prompt_owner) |o| {
                _ = w32.SetForegroundWindow(w32.GetLastActivePopup(o) orelse o);
            }
            return true;
        },
        .downloading => {
            self.showUpdateBalloon("Ghoztty", "The update is still downloading.");
            return true;
        },
        .installing => {
            self.showUpdateBalloon("Ghoztty", "The update is being installed.");
            return true;
        },
        .confirm_shown, .nothing_staged => {},
    }
    const ver = self.update_latest_ver.?;

    var text_buf: [512]u8 = undefined;
    const text = std.fmt.bufPrint(
        &text_buf,
        "Ghoztty {s} is available. You have {s}.\n\n" ++
            "Ghoztty will close, install the update and reopen. " ++
            "Your terminal sessions are kept.",
        .{ ver, build_config.version_string },
    ) catch return false;
    const text_w = std.unicode.utf8ToUtf16LeAllocZ(alloc, text) catch return false;
    defer alloc.free(text_w);

    const owner: ?*Window = self.updateDialogOwner();
    if (owner) |win| {
        if (win.hwnd) |wh| _ = w32.SetForegroundWindow(wh);
    }
    self.update_prompt_open = true;
    self.update_prompt_owner = if (owner) |win| win.hwnd else null;
    defer {
        self.update_prompt_open = false;
        self.update_prompt_owner = null;
    }
    const result = ConfirmDialog.show(
        self,
        if (owner) |win| win.hwnd else null,
        if (owner) |win| win.scale else 1.0,
        if (owner) |win| (if (win.getActiveSurface()) |s| s.hwnd else null) else null,
        .{
            .title = std.unicode.utf8ToUtf16LeStringLiteral("Update Ghoztty"),
            .text = text_w,
            .icon = .info,
            .ok_label = std.unicode.utf8ToUtf16LeStringLiteral("Install and Restart"),
            .cancel_label = std.unicode.utf8ToUtf16LeStringLiteral("Later"),
        },
    );
    if (result != .ok) {
        self.noteUpdateDeferred();
        return true;
    }

    // Already downloaded (the `auto-update = download` default): install now.
    if (self.update_staged_msi != null) {
        self.applyStagedUpdate();
        return true;
    }

    // `auto-update = check`: fetch it, then install without asking again —
    // consent was given for the whole operation, not for the download.
    const url = self.update_asset_url orelse return true;
    const ver_copy = alloc.dupe(u8, ver) catch return true;
    const url_copy = alloc.dupe(u8, url) catch {
        alloc.free(ver_copy);
        return true;
    };
    const digest_copy: ?[]u8 = if (self.update_asset_digest) |d| (alloc.dupe(u8, d) catch {
        alloc.free(ver_copy);
        alloc.free(url_copy);
        return true;
    }) else null;
    // The progress channel (T1195): two holders, the worker and the panel,
    // whichever outlives the other frees it. Allocated before the thread so a
    // failure to allocate never leaves a thread reporting into nothing.
    const shared = alloc.create(update_progress.Shared) catch {
        alloc.free(ver_copy);
        alloc.free(url_copy);
        if (digest_copy) |d| alloc.free(d);
        return true;
    };
    shared.* = .{};

    self.update_download_inflight = true;
    _ = std.Thread.spawn(thread_stack.config, updateDownloadThread, .{ self, ver_copy, url_copy, digest_copy, shared }) catch |err| {
        log.warn("failed to start update download thread: {}", .{err});
        self.update_download_inflight = false;
        alloc.free(ver_copy);
        alloc.free(url_copy);
        if (digest_copy) |d| alloc.free(d);
        // Both references are ours to drop: no worker, and no panel yet.
        shared.release(alloc);
        shared.release(alloc);
        return true;
    };

    // A panel instead of the one-shot balloon this path used to show. It is
    // self-managing: it ticks on its own timer and closes itself when the
    // download reaches a terminal state, so nothing here holds a pointer to
    // it. A window that fails to open costs the report, not the update - the
    // balloon is still there to say something happened.
    if (UpdateProgress.create(
        alloc,
        self,
        self.hinstance,
        if (owner) |win| win.hwnd else null,
        if (owner) |win| win.scale else 1.0,
        ver,
        shared,
    ) == null) {
        shared.release(alloc);
        self.showUpdateBalloon("Ghoztty", "Downloading the update…");
    }
    return true;
}
