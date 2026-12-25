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
const app_update_apply = @import("app_update_apply.zig");

const Allocator = App.Allocator;
const NOTIF_DESKTOP_TIMER_ID = App.NOTIF_DESKTOP_TIMER_ID;
const NOTIF_DESKTOP_UID = App.NOTIF_DESKTOP_UID;
const NOTIF_ORPHAN_TIMER_ID = App.NOTIF_ORPHAN_TIMER_ID;
const NOTIF_ORPHAN_UID = App.NOTIF_ORPHAN_UID;
const QUIT_TIMER_ID = App.QUIT_TIMER_ID;
const WM_APP_ORPHAN_ROSTER = App.WM_APP_ORPHAN_ROSTER;
const WM_APP_TRAY = App.WM_APP_TRAY;
const log = App.log;
const setNotifyIconVersion = App.setNotifyIconVersion;

/// Was this process started as the agent-refresh relaunch guard (T421)? If so,
/// run it and hand `main` the exit code — a guard never becomes a terminal.
///
/// A DECL on the apprt so `main_ghostty.zig` reaches it the same way it reaches
/// `startQuitTimer`, instead of importing a win32 module directly.
pub fn runRelaunchGuard(alloc: Allocator) ?u8 {
    return relaunch_guard.runFromEnv(alloc);
}

/// Was this process started as the update applier (T1178)? If so, run it and
/// hand `main` the exit code — an applier never becomes a terminal. It is a
/// COPY of ghoztty.exe living in the staging directory, precisely so the
/// installed exe it is about to replace is not open.
///
/// A DECL on the apprt for the same reason `runRelaunchGuard` is one.
pub fn runUpdateApplier(alloc: Allocator) ?u8 {
    // The side-by-side install step (T4118), debug-only until its app wiring
    // lands; null on every ordinary start.
    if (update_sbs.runFromEnv(alloc)) |code| return code;
    // The MSI-to-side-by-side migration's debug entry (T4164); the update
    // path calls `msi_migrate.migrate` itself (T4165).
    if (msi_migrate.runFromEnv(alloc)) |code| return code;
    // The portable conversion's debug entry (T3403).
    if (@import("portable_migrate.zig").runFromEnv(alloc)) |code| return code;
    return update_install.runFromEnv(alloc);
}

/// Was this process started as an installer prepare step (T1207)? If so, run
/// it and hand `main` the exit code — a prepare step never becomes a terminal.
/// msiexec runs it out of INSTALLDIR immediately before the Restart Manager is
/// asked who holds the files being replaced, so that the answer does not
/// include the processes owning the user's live shells.
///
/// A DECL on the apprt for the same reason `runRelaunchGuard` is one.
pub fn runInstallPrepare(alloc: Allocator) ?u8 {
    return install_prepare.runFromArgs(alloc);
}

/// Was this process started as the installer's maintenance prompt (T1291)? If
/// so, ask and hand `main` the exit code — a prompt never becomes a terminal.
/// msiexec runs it out of INSTALLDIR when the SAME version is already
/// installed, which is the case that used to end with the installer vanishing
/// without a word. The Cancel answer never comes back here: it leaves the
/// process with 1602, which is wider than the `u8` `main` exits with.
///
/// A DECL on the apprt for the same reason `runRelaunchGuard` is one.
pub fn runInstallMaintenance(alloc: Allocator) ?u8 {
    return install_maintenance.runFromArgs(alloc);
}

/// Was this process started as the installer's RESTART OFFER (T1352)? If so,
/// make the offer and hand `main` the exit code — an offer never becomes a
/// terminal. msiexec runs it out of INSTALLDIR after the files have been
/// replaced, because the exe it has just written is the only process on the box
/// guaranteed to contain code new enough to say that the windows on screen are
/// running the old build.
///
/// A DECL on the apprt for the same reason `runRelaunchGuard` is one.
pub fn runInstallRestart(alloc: Allocator) ?u8 {
    return install_restart.runFromArgs(alloc);
}

/// T675: is this process inside a kill-on-close job it does not own — the
/// agent's PTY job, when the app is launched from inside a pane? If so,
/// respawn outside it and tell `main` to exit: the escaped twin is THE app,
/// and this jailed one must not create a single window. Without this, the
/// destructive agent refresh tears the app down mid-kill (T268's mechanism).
///
/// A DECL on the apprt for the same reason as `runRelaunchGuard`:
/// `main_ghostty` reaches it without importing a win32 module directly.
pub fn escapeHostileJobAtStartup(alloc: Allocator) bool {
    return job_escape.escapeAtStartup(alloc);
}

/// Was this process launched BY a `ghoztty://` link (T695)? If so, focus what
/// the link names and hand `main` the exit code — an activation never becomes a
/// terminal, and in particular never forwards a `new-window` to the running
/// instance the way an ordinary second launch does.
///
/// A DECL on the apprt for the same reason as `runRelaunchGuard`: `main_ghostty`
/// reaches it without importing a win32 module directly.
pub fn runUrlSchemeActivation(alloc: Allocator) ?u8 {
    return url_scheme.runActivation(alloc);
}

/// Focus what a `ghoztty://` link clicked INSIDE Ghoztty names — a banner link,
/// a viewer page's link or popup. Handled in process so it always means "this
/// app" rather than "whichever build registered the scheme", which is what lets
/// a generated document hardcode `ghoztty://` and still work in a debug build.
pub fn handleUrlSchemeLink(
    self: *App,
    owner: ?w32.HWND,
    scale: f32,
    url: []const u8,
) bool {
    return url_scheme.handleInApp(self, owner, scale, url);
}

/// Start the quit timer. Called when the last surface closes.
pub fn startQuitTimer(self: *App) void {
    // Cancel any existing timer first.
    self.stopQuitTimer();

    // A destructive agent refresh is in flight (T229): the window list is
    // empty or half-built ON PURPOSE and is about to be rebuilt, so this is not
    // "the user closed the last window". `endAgentRefresh` re-asks once the
    // rebuild has settled.
    if (self.agent_refresh_depth > 0) {
        log.info("quit timer suppressed: a destructive agent refresh is in progress", .{});
        return;
    }

    // Check if we should quit at all.
    if (!self.config.@"quit-after-last-window-closed") return;

    // If a delay is configured, start a Win32 timer.
    if (self.config.@"quit-after-last-window-closed-delay") |v| {
        const ms = v.asMilliseconds();
        if (self.msg_hwnd) |hwnd| {
            _ = w32.SetTimer(hwnd, QUIT_TIMER_ID, ms, null);
            self.quit_timer_state = .active;
        }
    } else {
        // No delay — quit immediately.
        self.quit_timer_state = .expired;
        self.quit_requested = true;
        w32.PostQuitMessage(0);
    }
}

/// Cancel the quit timer. Called when a new surface opens.
pub fn stopQuitTimer(self: *App) void {
    switch (self.quit_timer_state) {
        .off => {},
        .expired => {
            self.quit_timer_state = .off;
            // Reset quit_requested. The WM_QUIT posted by startQuitTimer's
            // no-delay path can't be removed from the queue (it's a flag,
            // not a real message). Instead, the message loop checks
            // quit_requested when GetMessageW returns 0 — if false, it
            // ignores the spurious WM_QUIT and continues. This handles
            // the normal startup sequence: main_ghostty calls
            // startQuitTimer() before any surfaces exist, then run()
            // creates the first surface which triggers stopQuitTimer().
            self.quit_requested = false;
        },
        .active => {
            if (self.msg_hwnd) |hwnd| {
                _ = w32.KillTimer(hwnd, QUIT_TIMER_ID);
            }
            self.quit_timer_state = .off;
        },
    }
}

/// Show a Windows balloon notification via Shell_NotifyIconW.
/// Creates a temporary tray icon, shows the balloon, then removes
/// the icon after a short delay.
pub fn showDesktopNotification(
    self: *App,
    target: apprt.Target,
    value: apprt.Action.Value(.desktop_notification),
) void {
    // Remember the originating surface so a balloon click can focus it.
    self.notif_desktop_surface_id = switch (target) {
        .app => 0,
        .surface => |core_surface| core_surface.id,
    };
    self.showDesktopNotificationText(value.title, value.body);
}

/// Tell the user that the window they just got belongs to a DIFFERENT build
/// than the one they started (T1022). A balloon rather than a dialog: the
/// window is already open and usable, so this is information, not a decision —
/// and a modal here would block the launch the user is watching for.
///
/// Text is bounded by `ipc_handoff.mismatchNotice`, which sizes the body for
/// `szInfo`; the copies below are the same ones every other notification makes.
pub fn showLaunchHandoffNotice(self: *App, title: []const u8, body: []const u8) void {
    self.showDesktopNotificationText(title, body);
}

/// Show a desktop toast with the given title/body via the tray icon. The
/// balloon click is delivered as WM_APP_TRAY (NIF_MESSAGE) and focuses the
/// surface stored in notif_desktop_surface_id, mirroring macOS/GTK where
/// clicking a notification presents the originating surface.
pub fn showDesktopNotificationText(self: *App, title: []const u8, body: []const u8) void {
    const hwnd = self.msg_hwnd orelse return;

    var nid: w32.NOTIFYICONDATAW = std.mem.zeroes(w32.NOTIFYICONDATAW);
    nid.cbSize = @sizeOf(w32.NOTIFYICONDATAW);
    nid.hWnd = hwnd;
    nid.uID = NOTIF_DESKTOP_UID;
    // NIF_INFO (the balloon itself) is added only after NIM_SETVERSION below.
    nid.uFlags = w32.NIF_ICON | w32.NIF_TIP | w32.NIF_MESSAGE;
    nid.uCallbackMessage = WM_APP_TRAY;
    nid.hIcon = w32.LoadIconW(self.hinstance, w32.IDI_GHOSTTY) orelse w32.LoadIconW(null, w32.IDI_APPLICATION);
    nid.dwInfoFlags = w32.NIIF_INFO;
    nid.uVersion_or_uTimeout = 5000; // 5 second timeout

    // Copy title (UTF-8 → UTF-16LE)
    const title_z = title;
    var title_len = std.unicode.utf8ToUtf16Le(&nid.szInfoTitle, title_z) catch 0;
    if (title_len >= nid.szInfoTitle.len) title_len = nid.szInfoTitle.len - 1;
    nid.szInfoTitle[title_len] = 0;

    // Copy body (UTF-8 → UTF-16LE)
    const body_z = body;
    var body_len = std.unicode.utf8ToUtf16Le(&nid.szInfo, body_z) catch 0;
    if (body_len >= nid.szInfo.len) body_len = nid.szInfo.len - 1;
    nid.szInfo[body_len] = 0;

    // Tooltip
    const tip = std.unicode.utf8ToUtf16LeStringLiteral("Ghoztty");
    @memcpy(nid.szTip[0..tip.len], tip);
    nid.szTip[tip.len] = 0;

    // Add the icon, register the version, then show the balloon (the icon is
    // removed by the timer below). The order is the point: the version must be
    // set before the balloon exists, or the click that dismisses it is handled
    // under the shell's default (Windows 95) behavior and never reaches
    // WM_APP_TRAY — which is what made click-to-focus dead code until T448.
    const added = w32.Shell_NotifyIconW(w32.NIM_ADD, &nid) != 0;
    setNotifyIconVersion(hwnd, NOTIF_DESKTOP_UID, added);
    nid.uFlags |= w32.NIF_INFO;
    _ = w32.Shell_NotifyIconW(w32.NIM_MODIFY, &nid);

    // Schedule icon removal via a timer (distinct from the update
    // notification's timer so the two don't trample each other).
    _ = w32.SetTimer(hwnd, NOTIF_DESKTOP_TIMER_ID, 6000, null);
}

// -----------------------------------------------------------------------
// Long-unattached session notification (T534)
// -----------------------------------------------------------------------
//
// The agent keeps a pinned live session FOREVER once nothing shows it — that
// keep-forever default is the contract (D18: never silently reap) — so
// discovery is the app's job: a periodic check reads the local roster, and a
// session continuously unattached past a generous threshold earns one tray
// balloon naming it. Clicking the balloon opens the machine chooser, where the
// T520 "not in any window" badge marks the session and Resume / Kill already
// live; ignoring or dismissing it IS "Keep" — a per-episode stamp keeps that
// episode quiet for a long while, and only an ATTACH (which resets the agent's
// clock) starts a new episode. Policy is pure in `orphan_notify.zig`.

/// Heap box a finished orphan-check worker posts back to the GUI thread.
pub const OrphanRosterResult = struct {
    alloc: Allocator,
    roster: ?remote_connection.OwnedSessions,

    fn destroy(self: *OrphanRosterResult) void {
        if (self.roster) |*r| r.deinit();
        const alloc = self.alloc;
        alloc.destroy(self);
    }
};

/// Bounded worker-side RPC budget; a wedged agent costs one missed check, not
/// a parked thread per tick (the inflight flag holds until the reply lands).
pub const orphan_rpc_timeout_ns: u64 = 5 * std.time.ns_per_s;

/// Debug-only cadence/threshold override (acceptance seam). Release builds run
/// the hard-coded policy — D18 ruled out config knobs, and these are not
/// knobs: they exist so a test can watch a "24 hours later" story in seconds.
///
/// Named for the check it was written for; the update re-check (T1171) uses it
/// too, for exactly the same reason and under the same debug-only rule.
pub fn orphanEnvMs(alloc: Allocator, name: []const u8, default_val: i64) i64 {
    if (comptime !build_config.is_debug) return default_val;
    const v = std.process.getEnvVarOwned(alloc, name) catch return default_val;
    defer alloc.free(v);
    const parsed = std.fmt.parseInt(i64, std.mem.trim(u8, v, " \t\r\n"), 10) catch return default_val;
    return if (parsed > 0) parsed else default_val;
}

pub fn orphanCheckIntervalMs(self: *App) u32 {
    const v = orphanEnvMs(
        self.core_app.alloc,
        "GHOZTTY_ORPHAN_CHECK_MS",
        orphan_notify.default_check_interval_ms,
    );
    return @intCast(std.math.clamp(v, 500, std.math.maxInt(u32)));
}

/// Kick one background read of the local agent's roster for the check. Never
/// spawns an agent — a notifier must not start a daemon any more than browsing
/// does (SessionRoster's rule) — and never blocks the GUI thread.
pub fn startOrphanCheck(self: *App) void {
    if (self.orphan_check_inflight) return;
    const hwnd = self.msg_hwnd orelse return;
    const alloc = self.core_app.alloc;
    const res = alloc.create(OrphanRosterResult) catch return;
    res.* = .{ .alloc = alloc, .roster = null };
    self.orphan_check_inflight = true;
    // T1589: LIVE, not warm — the worker's fallback (a probe dial of the
    // running agent) is strictly better than a link that answers nothing, and
    // handing it the wedged one means every check interval costs a full timeout
    // on a background thread for a roster it never gets.
    const warm = self.local_agent.sharedConnectionIfLive();
    const thread = std.Thread.spawn(thread_stack.config, orphanCheckWorker, .{ res, hwnd, warm }) catch {
        self.orphan_check_inflight = false;
        res.destroy();
        return;
    };
    thread.detach();
}

pub fn orphanCheckWorker(
    res: *OrphanRosterResult,
    hwnd: w32.HWND,
    warm: ?*remote_connection.Connection,
) void {
    var probe: ?tcp_dial.Dialed = null;
    const conn: ?*remote_connection.Connection = warm orelse blk: {
        probe = LocalAgent.dialProbe(res.alloc);
        break :blk if (probe) |p| p.conn else null;
    };
    defer if (probe) |*p| p.deinit();

    if (conn) |c| {
        res.roster = c.requestSessions(orphan_rpc_timeout_ns) catch |err| r: {
            log.debug("orphan check: LIST_SESSIONS failed err={}", .{err});
            break :r null;
        };
    }
    if (w32.PostMessageW(hwnd, WM_APP_ORPHAN_ROSTER, @intFromPtr(res), 0) == 0) {
        // The app is going away; nothing will ever collect this.
        res.destroy();
    }
}

/// GUI thread: a roster landed — decide whether anything deserves a balloon.
/// The ORACLE LINE is printed before the shell is asked to show anything: on a
/// desktop with no notification area (a background test desktop) the decision
/// still happened and is still observable.
pub fn onOrphanRoster(self: *App, res: *OrphanRosterResult) void {
    self.orphan_check_inflight = false;
    defer res.destroy();
    const roster = res.roster orelse return;
    const alloc = self.core_app.alloc;

    var rows = alloc.alloc(orphan_notify.Row, roster.sessions.len) catch return;
    defer alloc.free(rows);
    for (roster.sessions, 0..) |s, i| rows[i] = .{
        .id = s.id,
        .alive = s.alive,
        .attached = s.attached,
        .unattached_since = s.unattached_since,
    };

    // The agent is local, so its clock and ours are the same wall clock.
    const now_ms = std.time.milliTimestamp();
    const notify_after = orphanEnvMs(
        alloc,
        "GHOZTTY_ORPHAN_NOTIFY_AFTER_MS",
        orphan_notify.default_notify_after_ms,
    );
    const renotify_after = orphanEnvMs(
        alloc,
        "GHOZTTY_ORPHAN_RENOTIFY_MS",
        orphan_notify.default_renotify_after_ms,
    );

    var stamps = loadOrphanStamps(alloc);
    defer stamps.deinit();

    const d = orphan_notify.decide(rows, stamps.value, now_ms, notify_after, renotify_after);
    const idx = d.announce orelse return;
    const s = roster.sessions[idx];
    const since = s.unattached_since orelse return;

    // The acceptance oracle: the decision, said before any shell call.
    log.info(
        "orphan notify: session={s} unattached_for_ms={d} eligible={d} cwd={s}",
        .{ s.id, now_ms - since, d.eligible, s.cwd orelse "-" },
    );

    // Stamp FIRST — this is what "Keep" means: once told, this episode stays
    // quiet for a long while regardless of what the shell did with the
    // balloon. Existing stamps for sessions the agent no longer lists are
    // pruned so the file cannot grow without bound.
    var keep: std.ArrayListUnmanaged(orphan_notify.Stamp) = .empty;
    defer keep.deinit(alloc);
    keep.append(alloc, .{
        .id = s.id,
        .unattached_since = since,
        .notified_at = now_ms,
    }) catch return;
    for (stamps.value) |st| {
        if (std.mem.eql(u8, st.id, s.id)) continue;
        const still = for (roster.sessions) |r2| {
            if (std.mem.eql(u8, r2.id, st.id)) break true;
        } else false;
        if (still) keep.append(alloc, st) catch {};
    }
    saveOrphanStamps(alloc, keep.items);

    var body_buf: [256]u8 = undefined;
    const body = orphan_notify.formatBody(&body_buf, s.cwd, s.argv, now_ms - since, d.eligible - 1);
    _ = self.showTrayBalloon(
        NOTIF_ORPHAN_UID,
        NOTIF_ORPHAN_TIMER_ID,
        "A terminal session is still running",
        body,
    );
}

/// The loaded stamp file, holding its JSON arena alive as long as the slice is
/// read. Any failure at all loads as "no stamps" — worst case the user hears
/// about an episode once more, never an error dialog.
pub const OrphanStamps = struct {
    parsed: ?std.json.Parsed(orphan_notify.StampFile),
    value: []const orphan_notify.Stamp,

    fn deinit(self: *OrphanStamps) void {
        if (self.parsed) |*p| p.deinit();
        self.* = undefined;
    }
};

/// `%LOCALAPPDATA%\ghoztty\orphan-notify[-debug].json` — the same debug-build
/// coexistence pattern as `session_layout.layoutPath`, so a dev build never
/// suppresses (or burns) the release app's notifications. Caller frees.
pub fn orphanStampsPath(alloc: Allocator) ?[]u8 {
    const dir = std.process.getEnvVarOwned(alloc, "LOCALAPPDATA") catch return null;
    defer alloc.free(dir);
    const name = if (comptime build_config.is_debug)
        "orphan-notify-debug.json"
    else
        "orphan-notify.json";
    return std.fs.path.join(alloc, &.{ dir, "ghoztty", name }) catch null;
}

pub fn loadOrphanStamps(alloc: Allocator) OrphanStamps {
    const none: OrphanStamps = .{ .parsed = null, .value = &.{} };
    const path = orphanStampsPath(alloc) orelse return none;
    defer alloc.free(path);
    const f = std.fs.openFileAbsolute(path, .{}) catch return none;
    defer f.close();
    const bytes = f.readToEndAlloc(alloc, 1024 * 1024) catch return none;
    defer alloc.free(bytes);
    // `.alloc_always`: the ids must be COPIES — with the default policy an
    // unescaped string field points into `bytes`, which is freed right here,
    // and a dangling id silently matches nothing (measured: every stamp read
    // as "no stamp" and the balloon re-fired on every tick).
    const parsed = std.json.parseFromSlice(orphan_notify.StampFile, alloc, bytes, .{
        .ignore_unknown_fields = true,
        .allocate = .alloc_always,
    }) catch return none;
    return .{ .parsed = parsed, .value = parsed.value.stamps };
}

pub fn saveOrphanStamps(alloc: Allocator, stamps: []const orphan_notify.Stamp) void {
    const path = orphanStampsPath(alloc) orelse return;
    defer alloc.free(path);
    const json = std.json.Stringify.valueAlloc(
        alloc,
        orphan_notify.StampFile{ .stamps = stamps },
        .{},
    ) catch return;
    defer alloc.free(json);
    if (std.fs.path.dirname(path)) |dir| std.fs.makeDirAbsolute(dir) catch {};
    const f = std.fs.createFileAbsolute(path, .{}) catch return;
    defer f.close();
    f.writeAll(json) catch {};
}

// ---------------------------------------------------------------------
// Command palette history (T891)
// ---------------------------------------------------------------------

/// `%LOCALAPPDATA%\ghoztty\palette-history[-debug].json` — the same
/// debug-build coexistence pattern as the orphan-notify and layout stores,
/// so a dev build never rewrites the recents of the release the user is
/// sitting in. Caller frees.
pub fn paletteHistoryPath(alloc: Allocator) ?[]u8 {
    const dir = std.process.getEnvVarOwned(alloc, "LOCALAPPDATA") catch return null;
    defer alloc.free(dir);
    const name = if (comptime build_config.is_debug)
        "palette-history-debug.json"
    else
        "palette-history.json";
    return std.fs.path.join(alloc, &.{ dir, "ghoztty", name }) catch null;
}

/// The recent-command history, read from the store on first use. Every
/// failure — no store, an unreadable one, JSON that will not parse — loads
/// as "no recents": the palette then shows pure alphabetical order, which is
/// the right degradation for a convenience.
pub fn paletteHistory(self: *App) *palette_order.History {
    if (self.palette_history_loaded) return &self.palette_history;
    self.palette_history_loaded = true;

    const alloc = self.core_app.alloc;
    const path = paletteHistoryPath(alloc) orelse return &self.palette_history;
    defer alloc.free(path);
    const f = std.fs.openFileAbsolute(path, .{}) catch return &self.palette_history;
    defer f.close();
    const bytes = f.readToEndAlloc(alloc, 64 * 1024) catch return &self.palette_history;
    defer alloc.free(bytes);
    // `.alloc_always` for the same reason the orphan stamps need it: the ids
    // are copied INTO the history value below, but the parse must not leave
    // them pointing at `bytes`, which is freed on the way out of here.
    const parsed = std.json.parseFromSlice(palette_order.File, alloc, bytes, .{
        .ignore_unknown_fields = true,
        .allocate = .alloc_always,
    }) catch return &self.palette_history;
    defer parsed.deinit();
    self.palette_history = palette_order.History.fromFile(parsed.value);
    return &self.palette_history;
}

/// Record a command's use and persist the history. Called on every palette
/// execution, so the write is small and best-effort: a store that cannot be
/// written costs the next launch its recents and nothing else.
pub fn recordPaletteUse(self: *App, key: []const u8) void {
    const history = self.paletteHistory();
    history.record(key, std.time.timestamp());
    if (!history.dirty) return;
    history.clearDirty();

    const alloc = self.core_app.alloc;
    const path = paletteHistoryPath(alloc) orelse return;
    defer alloc.free(path);
    var stamps: [palette_order.capacity]palette_order.Stamp = undefined;
    const json = std.json.Stringify.valueAlloc(
        alloc,
        palette_order.File{ .commands = history.toStamps(&stamps) },
        .{},
    ) catch return;
    defer alloc.free(json);
    if (std.fs.path.dirname(path)) |dir| std.fs.makeDirAbsolute(dir) catch {};
    const f = std.fs.createFileAbsolute(path, .{}) catch return;
    defer f.close();
    f.writeAll(json) catch {};
}
