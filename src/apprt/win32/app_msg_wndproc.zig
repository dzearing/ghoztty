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
const app_notices = @import("app_notices.zig");
const app_surface_wndproc = @import("app_surface_wndproc.zig");

const AGENT_RETRY_TIMER_ID = App.AGENT_RETRY_TIMER_ID;
const AGENT_WATCH_TIMER_ID = App.AGENT_WATCH_TIMER_ID;
const CONFIG_RELOAD_TIMER_ID = App.CONFIG_RELOAD_TIMER_ID;
const HANDOFF_OVERDUE_TIMER_ID = App.HANDOFF_OVERDUE_TIMER_ID;
const HANDOFF_QUIT_TIMER_ID = App.HANDOFF_QUIT_TIMER_ID;
const LAYOUT_REFRESH_TIMER_ID = App.LAYOUT_REFRESH_TIMER_ID;
const LAYOUT_SYNC_TIMER_ID = App.LAYOUT_SYNC_TIMER_ID;
const NOTIF_APP_OLDER_TIMER_ID = App.NOTIF_APP_OLDER_TIMER_ID;
const NOTIF_APP_OLDER_UID = App.NOTIF_APP_OLDER_UID;
const NOTIF_CRASHED_TIMER_ID = App.NOTIF_CRASHED_TIMER_ID;
const NOTIF_CRASHED_UID = App.NOTIF_CRASHED_UID;
const NOTIF_DESKTOP_TIMER_ID = App.NOTIF_DESKTOP_TIMER_ID;
const NOTIF_DESKTOP_UID = App.NOTIF_DESKTOP_UID;
const NOTIF_ORPHAN_TIMER_ID = App.NOTIF_ORPHAN_TIMER_ID;
const NOTIF_ORPHAN_UID = App.NOTIF_ORPHAN_UID;
const NOTIF_REOPENED_TIMER_ID = App.NOTIF_REOPENED_TIMER_ID;
const NOTIF_REOPENED_UID = App.NOTIF_REOPENED_UID;
const NOTIF_STALE_TIMER_ID = App.NOTIF_STALE_TIMER_ID;
const NOTIF_STALE_UID = App.NOTIF_STALE_UID;
const NOTIF_UPDATE_TIMER_ID = App.NOTIF_UPDATE_TIMER_ID;
const NOTIF_UPDATE_UID = App.NOTIF_UPDATE_UID;
const ORPHAN_CHECK_TIMER_ID = App.ORPHAN_CHECK_TIMER_ID;
const OrphanRosterResult = App.OrphanRosterResult;
const PACED_RESTORE_TIMER_ID = App.PACED_RESTORE_TIMER_ID;
const PANE_SCOPES_TIMER_ID = App.PANE_SCOPES_TIMER_ID;
const QUIT_TIMER_ID = App.QUIT_TIMER_ID;
const RELAY_SID_TIMER_ID = App.RELAY_SID_TIMER_ID;
const RESTORE_RETRY_TIMER_ID = App.RESTORE_RETRY_TIMER_ID;
const STALE_BUILD_CHECK_MS = App.STALE_BUILD_CHECK_MS;
const STALE_BUILD_CHECK_TIMER_ID = App.STALE_BUILD_CHECK_TIMER_ID;
const STARTUP_FALLBACK_TIMER_ID = App.STARTUP_FALLBACK_TIMER_ID;
const SbsApplyJob = App.SbsApplyJob;
const UPDATE_AUTO_APPLY_TIMER_ID = App.UPDATE_AUTO_APPLY_TIMER_ID;
const UPDATE_MANUAL_TIMER_ID = App.UPDATE_MANUAL_TIMER_ID;
const UPDATE_RECHECK_TIMER_ID = App.UPDATE_RECHECK_TIMER_ID;
const UpdateFound = App.UpdateFound;
const VISIBILITY_TIMER_ID = App.VISIBILITY_TIMER_ID;
const WM_APP_AGENT_LINK_DOWN = App.WM_APP_AGENT_LINK_DOWN;
const WM_APP_AGENT_UPGRADE_CHECK = App.WM_APP_AGENT_UPGRADE_CHECK;
const WM_APP_CONFIG_FILE_CHANGED = App.WM_APP_CONFIG_FILE_CHANGED;
const WM_APP_FORCE_CLOSE = App.WM_APP_FORCE_CLOSE;
const WM_APP_IPC = App.WM_APP_IPC;
const WM_APP_ORPHAN_ROSTER = App.WM_APP_ORPHAN_ROSTER;
const WM_APP_QUIET_CLOSE = App.WM_APP_QUIET_CLOSE;
const WM_APP_REAP_SURFACE = App.WM_APP_REAP_SURFACE;
const WM_APP_RESTART_PANE = App.WM_APP_RESTART_PANE;
const WM_APP_SBS_APPLIED = App.WM_APP_SBS_APPLIED;
const WM_APP_SHOW_WORKSPACE = App.WM_APP_SHOW_WORKSPACE;
const WM_APP_TRAY = App.WM_APP_TRAY;
const WM_APP_UPDATE_AVAILABLE = App.WM_APP_UPDATE_AVAILABLE;
const WM_APP_WAKEUP = App.WM_APP_WAKEUP;
const log = App.log;
const performSurfaceReap = App.performSurfaceReap;
const update_refresh_code = App.update_refresh_code;

/// Window procedure for the message-only HWND (GhosttyMsg class).
/// GWLP_USERDATA stores an *App pointer.
pub fn msgWndProc(
    hwnd: w32.HWND,
    msg: u32,
    wparam: usize,
    lparam: isize,
) callconv(.winapi) isize {
    const userdata = w32.GetWindowLongPtrW(hwnd, w32.GWLP_USERDATA);
    if (userdata == 0) return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
    const app: *App = @ptrFromInt(@as(usize, @bitCast(userdata)));

    if (msg == WM_APP_WAKEUP) {
        // Clear BEFORE tick: a wakeup arriving during tick must post a new
        // message (its work might land after tick already drained).
        app.wakeup_pending.store(false, .release);
        app.tick();
        return 0;
    }

    if (msg == remote_session.WM_WTSSESSION_CHANGE) {
        app.onSessionChange(wparam);
        return 0;
    }

    if (msg == display_state.WM_POWERBROADCAST) {
        if (display_state.fromMessage(wparam, lparam)) |state| {
            app.onDisplayState(state);
            return 1;
        }
        return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
    }

    if (msg == w32.WM_TIMER and wparam == VISIBILITY_TIMER_ID) {
        app.visibility_ticks +%= 1;
        app.pollVisibility();
        return 0;
    }

    if (msg == FrameClock.WM_APP_FRAME or
        (msg == w32.WM_TIMER and wparam == msg_timer.frame_clock_settimer))
    {
        FrameClock.onFrame();
        return 0;
    }
    if (msg == w32.WM_TIMER and wparam == msg_timer.frame_clock_probe_start) {
        FrameClock.onProbeStart();
        return 0;
    }
    if (msg == w32.WM_TIMER and wparam == msg_timer.frame_clock_probe) {
        FrameClock.onProbeTick();
        return 0;
    }

    if (msg == WM_APP_QUIET_CLOSE) {
        app.performQuietCloses();
        return 0;
    }
    if (msg == WM_APP_FORCE_CLOSE) {
        app.performForceCloses();
        return 0;
    }
    if (msg == WM_APP_SHOW_WORKSPACE) {
        app.performPendingShow();
        return 0;
    }
    if (msg == WM_APP_RESTART_PANE) {
        pane_restart.perform(app);
        return 0;
    }
    if (msg == WM_APP_CONFIG_FILE_CHANGED) {
        // T4071: (re)start the quiet period; the timer below reloads.
        _ = w32.SetTimer(hwnd, CONFIG_RELOAD_TIMER_ID, config_watch.debounce_ms, null);
        return 0;
    }
    if (msg == w32.WM_TIMER and wparam == CONFIG_RELOAD_TIMER_ID) {
        _ = w32.KillTimer(hwnd, CONFIG_RELOAD_TIMER_ID);
        app.reloadConfigIfChangedOnDisk("file watch");
        return 0;
    }

    if (msg == WM_APP_REAP_SURFACE) {
        // wparam = the closed pane's HWND, already unhooked from its Surface.
        if (wparam != 0) performSurfaceReap(@ptrFromInt(wparam));
        return 0;
    }

    if (msg == WM_APP_IPC) {
        // wparam = *IpcServer.Pending, owned by the listener thread which is
        // blocked waiting for the response.
        if (wparam != 0) {
            const pending: *IpcServer.Pending = @ptrFromInt(wparam);
            IpcServer.serveOnGuiThread(pending);
        }
        return 0;
    }

    if (msg == AgentIntegration.WM_APP_CLAUDE_PROMPT) {
        // wparam = detected-agent bits.
        AgentIntegration.showFirstRunPrompt(app, wparam);
        return 0;
    }

    if (msg == AgentIntegration.WM_APP_CLAUDE_DONE) {
        // wparam = heap *Done owned by the handler.
        if (wparam != 0) {
            const done: *AgentIntegration.Done = @ptrFromInt(wparam);
            AgentIntegration.onDone(app, done);
        }
        return 0;
    }

    if (msg == AgentIntegration.WM_APP_MIGRATION_PROMPT) {
        AgentIntegration.showMigrationPrompt(app);
        return 0;
    }

    if (msg == AgentIntegration.WM_APP_MIGRATION_DONE) {
        // wparam = heap *MigrationDone owned by the handler.
        if (wparam != 0) {
            const done: *AgentIntegration.MigrationDone = @ptrFromInt(wparam);
            AgentIntegration.onMigrationDone(app, done);
        }
        return 0;
    }

    if (msg == AgentIntegrationsDialog.WM_APP_AGENTS_UPDATE) {
        // wparam = heap *Update owned by the handler (T871): a dialog
        // worker's probe/action result, dropped if the dialog closed.
        if (wparam != 0) {
            const up: *AgentIntegrationsDialog.Update = @ptrFromInt(wparam);
            AgentIntegrationsDialog.onUpdate(app, up);
        }
        return 0;
    }

    if (msg == RelayAccountRow.WM_APP_RELAY_ACCOUNT) {
        // wparam = heap *Result owned by the handler (T141 relay sign-in/out
        // ran on a detached thread; this is the GUI-thread landing).
        if (wparam != 0) {
            const res: *RelayAccountRow.Result = @ptrFromInt(wparam);
            RelayAccountRow.onResult(app, res);
        }
        return 0;
    }

    if (msg == ShareMachineRow.WM_APP_SHARE_MACHINE) {
        // wparam = heap *Result owned by the handler (T547 share-this-machine
        // enrollment ran on a detached thread; this is the GUI-thread landing).
        if (wparam != 0) {
            const res: *ShareMachineRow.Result = @ptrFromInt(wparam);
            ShareMachineRow.onResult(app, res);
        }
        return 0;
    }

    if (msg == ActivityMonitor.WM_APP_ACTIVITY_DIALED) {
        // wparam = heap *DialResult owned by the handler. It lands HERE and not
        // on the panel's own window on purpose: DestroyWindow discards a
        // window's queued messages, and a discarded dial would leak the
        // connection it just opened (T295).
        if (wparam != 0) {
            const res: *ActivityMonitor.DialResult = @ptrFromInt(wparam);
            ActivityMonitor.onDialed(res);
        }
        return 0;
    }

    if (msg == SessionRoster.WM_APP_CHOOSER_SESSIONS) {
        // wparam = heap *Result owned by the handler. Same reason it lands here
        // rather than on the chooser's own window as the two above: a chooser
        // that closed first would have this message DISCARDED with its queue,
        // leaking the roster it carries (T318).
        if (wparam != 0) {
            const res: *SessionRoster.Result = @ptrFromInt(wparam);
            MachineChooser.onSessions(app, res);
        }
        return 0;
    }

    if (msg == SessionCpuProbe.WM_APP_CHOOSER_SESSION_CPU) {
        // wparam = the chooser id a pushed per-session CPU frame belongs to
        // (T462). An integer payload with nothing to free, and routed by id for
        // the same reason the roster's reply is: a chooser that closed first
        // must not be written through, and a dialog HWND can be recycled.
        MachineChooser.onSessionCpu(app, @intCast(wparam));
        return 0;
    }

    if (msg == DirectoryProbe.WM_APP_CHOOSER_DEVICES) {
        // wparam = heap *Result owned by the handler (T711): a relay device
        // list fetched off the GUI thread. Here rather than on the chooser's
        // own window for the reason the roster reply is - a chooser that closed
        // first would have this discarded with its queue, leaking the list -
        // and because the LAUNCH warm has no window at all: its whole product
        // is the refreshed cache the handler writes.
        if (wparam != 0) {
            const res: *DirectoryProbe.Result = @ptrFromInt(wparam);
            MachineChooser.onDevices(app, res);
        }
        return 0;
    }

    if (msg == SessionRosterProbe.WM_APP_CHOOSER_ROSTER_PUSH) {
        // wparam = the chooser id a pushed session ROSTER belongs to (T710). The
        // roster itself is parked in the probe, so this message carries nothing
        // to free and a burst of pushes coalesces into one take.
        MachineChooser.onRosterPush(app, @intCast(wparam));
        return 0;
    }

    if (msg == MachineConnectionPool.WM_APP_MACHINE_POOL_DIALED) {
        // wparam = heap *DialResult owned by the handler. Here rather than on a
        // chooser's window for the same reason as the roster above, and with a
        // sharper consequence: a discarded dial leaks the CONNECTION it opened,
        // which nothing else would ever free (T461).
        if (wparam != 0) {
            const res: *MachineConnectionPool.DialResult = @ptrFromInt(wparam);
            app.machine_pool.onDialed(res);
        }
        return 0;
    }

    if (msg == MachineConnectionPool.WM_APP_MACHINE_POOL_NOTIFY) {
        // Two integer payloads, no allocation: a warm-connection replay for a
        // late lease (wparam 0), or a pooled connection's link state moving
        // (wparam = its entry id). Posted from the connection's reader thread,
        // which may not touch GUI state.
        app.machine_pool.onNotify(wparam, lparam);
        return 0;
    }

    if (msg == RestoreAllLocal.WM_APP_RESTORE_ALL_LOCAL) {
        // wparam = heap *Job owned by the handler (T618: a LOCAL Restore All
        // whose agent RPCs ran on a worker thread). Same destination rule as the
        // relay reply below — a chooser that closed first would have the message
        // DISCARDED with its queue, and with it the decode and roster the job
        // carries.
        if (wparam != 0) {
            const job: *RestoreAllLocal.Job = @ptrFromInt(wparam);
            MachineChooser.onRestoreAllLocal(app, job);
        }
        return 0;
    }

    if (msg == RestoreAllRelay.WM_APP_RESTORE_ALL) {
        // wparam = heap *Job owned by the handler (T339: a cross-machine
        // Restore All dialed on a worker thread). It lands here rather than on
        // the chooser's own window for the same reason the roster does — a
        // chooser that closed first would have the message DISCARDED with its
        // queue, leaking one relay connection per window it carries.
        if (wparam != 0) {
            const job: *RestoreAllRelay.Job = @ptrFromInt(wparam);
            // Read before the handler frees the job.
            const signin = job.signin;
            MachineChooser.onRestoreAll(app, job);
            // T3389: the record replay waits for every sign-in rebuild.
            if (signin) app.signInRebuildLanded();
        }
        return 0;
    }

    if (msg == ActivityMonitor.WM_APP_ACTIVITY_MACHINES) {
        // wparam = heap *MachineListResult owned by the handler, landing here
        // rather than on the panel for the same reason as the dial above
        // (T296).
        if (wparam != 0) {
            const res: *ActivityMonitor.MachineListResult = @ptrFromInt(wparam);
            ActivityMonitor.onMachines(res);
        }
        return 0;
    }

    if (msg == ChooserLoad.WM_APP_CHOOSER_LOAD) {
        // wparam = heap *DialResult owned by the handler (T2900): a machine
        // chooser's per-row load probe finished dialing. Routed by chooser id,
        // so a dial that outlived its chooser frees the connection it opened.
        if (wparam != 0) {
            const res: *ChooserLoad.DialResult = @ptrFromInt(wparam);
            MachineChooser.onLoadDialed(app, res);
        }
        return 0;
    }

    if (msg == ActivityMonitor.WM_APP_ACTIVITY_PROBE) {
        // wparam = heap *ProbeResult owned by the handler (T298). Landing here
        // is what lets a probe dial that finished after its panel closed FREE
        // the connection it just opened instead of leaking it with the
        // window's discarded message queue.
        if (wparam != 0) {
            const res: *ActivityMonitor.ProbeResult = @ptrFromInt(wparam);
            ActivityMonitor.onProbeDialed(res);
        }
        return 0;
    }

    if (msg == LocalAgent.WM_APP_AGENT_VERSION_PROBED) {
        // T3027: the bundled agent's --version probe answered. Run the check it
        // held up, if one did; an early probe with nobody waiting is a no-op.
        if (app.agent_upgrade_check_deferred) |reason| {
            app.agent_upgrade_check_deferred = null;
            app.refreshLocalAgentIfStale(reason);
        }
        return 0;
    }

    if (msg == WM_APP_AGENT_UPGRADE_CHECK) {
        // T147: a persistent window closed; the agent may have just gone idle,
        // which is the safe moment to adopt a newer bundled build.
        app.refreshLocalAgentIfStale("last persistent window closed");
        return 0;
    }

    if (msg == WM_APP_AGENT_LINK_DOWN) {
        // T145: the shared local-agent link dropped. Posted from the
        // connection's reader thread; every decision happens here, on the GUI
        // thread, after a settle window (a down edge is not proof of death).
        app.beginAgentSettleWatch();
        return 0;
    }

    if (msg == RemoteReconnect.WM_APP_REMOTE_LINK) {
        // T366: a cross-machine window's transport changed state. Posted from
        // that connection's reader thread; the ladder is driven here.
        RemoteReconnect.onLinkPost(app);
        return 0;
    }

    if (msg == RemoteReconnect.WM_APP_REMOTE_DIALED) {
        // wparam = heap *Result owned by the handler. It lands HERE and not on
        // the terminal window for the same reason the chooser's replies do:
        // DestroyWindow discards a window's queued messages, and a discarded
        // reply would leak the connection this attempt just opened.
        if (wparam != 0) {
            const res: *RemoteReconnect.Result = @ptrFromInt(wparam);
            RemoteReconnect.onDialed(app, res);
        }
        return 0;
    }

    if (msg == WM_APP_SBS_APPLIED) {
        const job: *SbsApplyJob = @ptrFromInt(wparam);
        defer job.destroy(app.core_app.alloc);
        app.finishSbsUpdate(job);
        return 0;
    }

    if (msg == WM_APP_UPDATE_AVAILABLE) {
        // wparam = heap pointer to an UpdateFound we now own. lparam 1 = an
        // automatic check found this; lparam 2 = a download the user already
        // consented to finished, so it installs without asking twice;
        // lparam 3 = a manual check found it, answered in a window (T1565).
        // wparam == 0 is feedback (lparam 0 = up to date, 1 = check failed,
        // 2 = download failed), or a silent badge refresh (T1674).
        if (wparam == 0 and lparam == update_refresh_code) {
            app.refreshOutstandingOffer();
        } else if (wparam != 0) {
            const found: *UpdateFound = @ptrFromInt(wparam);
            defer found.destroy(app.core_app.alloc);
            if (lparam == 3) {
                app.showManualUpdateOffer(found);
                return 0;
            }
            app.showUpdateNotification(found);
            if (lparam == 2) {
                app.update_download_inflight = false;
                app.applyStagedUpdate();
            }
        } else {
            app.showUpdateFeedback(lparam);
        }
        return 0;
    }

    if (msg == WM_APP_TRAY) {
        // wparam = uID, lparam's low word = the NIN_*/WM_* event. What that
        // pair MEANS is decided in `tray_notify.classify` (unit-tested); this
        // is only the doing.
        switch (tray_notify.classify(wparam, lparam) orelse return 0) {
            .focus_notifying_surface => {
                // Focus the surface that produced the notification (click-to-
                // focus, matching macOS/GTK). A surface whose pane has since
                // been closed resolves to null and is simply dropped — a
                // notification for a pane that is gone has nowhere to go.
                if (app.notif_desktop_surface_id != 0) {
                    if (app.core_app.findSurfaceByID(app.notif_desktop_surface_id)) |surface| {
                        _ = app.performAction(
                            .{ .surface = surface },
                            .present_terminal,
                            {},
                        ) catch |err| {
                            log.warn("present_terminal from notification failed err={}", .{err});
                        };
                    }
                }
            },
            .review_orphan_sessions => {
                // The forgotten-session balloon (T534): open the machine
                // chooser, where the T520 "not in any window" badge marks the
                // session and Resume / Kill live. Anchored on the focused
                // window (the chooser is per-window), falling back to any
                // open one; no window at all means nowhere to review, drop.
                const win: ?*Window = if (app.core_app.focusedSurface()) |s|
                    s.rt_surface.parent_window
                else if (app.windows.items.len > 0)
                    app.windows.items[0]
                else
                    null;
                if (win) |w| {
                    if (w.hwnd) |wh| _ = w32.SetForegroundWindow(wh);
                    MachineChooser.open(w);
                }
            },
            .check_for_app_update => {
                // T626: the app is the out-of-date side of a protocol skew, so
                // the cure is a newer Ghoztty and nothing else. A MANUAL check,
                // the same one the menu item runs: the user asked, so it must
                // report back even when the automatic path would have stayed
                // quiet. Nothing here goes near the agent.
                log.info("app-older notice clicked: looking for an update", .{});
                app.startUpdateCheck(.manual);
            },
            .open_crash_reports => {
                // T2862: the user was told the terminal crashed and was
                // reopened; the click asks to see what happened. Under
                // `crash-reports = ask` (T4103) the balloon offered to send
                // the report instead, so the click asks that question.
                if (app.crash_send_ask) crash_auto_send.askAndAct(app) else app.openCrashReports();
            },
            .open_whats_new => {
                // T1208: the user was just told their terminal was closed and
                // reopened for an update; the click asks what that update
                // brought. The split anchors on the version they had before
                // this launch, so the fresh tab is exactly the jump they made.
                log.info("update-reopened notice clicked: opening What's New", .{});
                const owner: ?*Window = if (app.windows.items.len > 0) app.windows.items[0] else null;
                WhatsNewWindow.openFor(
                    app,
                    if (owner) |w| w.hwnd else null,
                    if (owner) |w| w.scale else 1.0,
                );
            },
            .restart_into_new_build => {
                // T1205: the newer build is already on disk — nothing to
                // fetch, nothing to install. Restarting IS the whole action,
                // and the user asked for it by clicking a balloon that says
                // so, which is the consent `applyStagedUpdate` gets from its
                // dialog.
                app.restartIntoInstalledBuild();
            },
            .open_release_page => {
                // T1178: when there is something installable, a click INSTALLS
                // it — that is the whole point of the notification now, and
                // the release page is what is left when there is not.
                if (app.offerUpdate()) return 0;

                // Open the specific win-v release page when a version is
                // known (update balloon); the releases list otherwise
                // (up-to-date / check-failed feedback balloons).
                app.openUpdateReleasePage();
            },
        }
        return 0;
    }

    if (msg == w32.WM_TIMER and wparam == QUIT_TIMER_ID) {
        _ = w32.KillTimer(hwnd, QUIT_TIMER_ID);
        app.quit_timer_state = .expired;
        app.quit_requested = true;
        w32.PostQuitMessage(0);
        return 0;
    }

    // Debounced session-layout write (T89f): the timer fired after the last
    // layout/frame/title mutation settled — capture the topology and persist.
    // A parked close's `undo-timeout` ran out (T1825): end it for good.
    if (msg == w32.WM_TIMER and wparam == CloseUndo.TIMER_ID) {
        app.close_undo.onTimer();
        return 0;
    }

    if (msg == w32.WM_TIMER and wparam == msg_timer.force_close_retry) {
        _ = w32.KillTimer(hwnd, msg_timer.force_close_retry);
        app.performForceCloses();
        return 0;
    }

    if (msg == w32.WM_TIMER and wparam == LAYOUT_SYNC_TIMER_ID) {
        _ = w32.KillTimer(hwnd, LAYOUT_SYNC_TIMER_ID);
        // Every trigger that arms this timer moved the TOPOLOGY, not the
        // content, so the screens carry forward (T412).
        app.syncSessionLayout(.reuse);
        return 0;
    }

    // Timer ID 10: the periodic session-layout REFRESH (T922). Repeating, so it
    // is not killed here. Its whole job is to re-capture each pane's SCREEN,
    // which no mutation trigger ever notices. `tickLayoutRefresh` owns both the
    // "has anything painted?" question and the persistence-off check — the
    // latter re-read per tick rather than disarmed, so a config reload that
    // turns persistence off does not leave the tick deleting the manifest and
    // the agent's blobs on a loop.
    if (msg == w32.WM_TIMER and wparam == LAYOUT_REFRESH_TIMER_ID) {
        app.tickLayoutRefresh();
        return 0;
    }

    // Timer ID 5: local-agent link settle watch (T145). Self-re-arming (a
    // periodic SetTimer), killed by `endAgentSettleWatch` once a verdict lands.
    if (msg == w32.WM_TIMER and wparam == AGENT_WATCH_TIMER_ID) {
        app.tickAgentSettleWatch();
        return 0;
    }

    // Timer ID 9: the periodic long-unattached session check (T534). Re-armed
    // here at the full cadence — the launch arm fires sooner on purpose.
    if (msg == w32.WM_TIMER and wparam == ORPHAN_CHECK_TIMER_ID) {
        _ = w32.SetTimer(hwnd, ORPHAN_CHECK_TIMER_ID, app.orphanCheckIntervalMs(), null);
        app.startOrphanCheck();
        return 0;
    }

    // A background orphan-check worker parked its roster (T534): evaluate it
    // on the GUI thread (ownership of the box transfers here).
    if (msg == WM_APP_ORPHAN_ROSTER) {
        const res: *OrphanRosterResult = @ptrFromInt(wparam);
        app.onOrphanRoster(res);
        return 0;
    }

    // Timer ID 7: the in-place recovery retry (T723). Armed only after a
    // recovery aborted with no reachable agent; one-shot per attempt.
    if (msg == w32.WM_TIMER and wparam == AGENT_RETRY_TIMER_ID) {
        app.tickAgentRecoveryRetry();
        return 0;
    }

    // The overdue-handoff re-check (T3253). One-shot: the check re-arms it only
    // if it stands down again.
    if (msg == w32.WM_TIMER and wparam == HANDOFF_OVERDUE_TIMER_ID) {
        _ = w32.KillTimer(hwnd, HANDOFF_OVERDUE_TIMER_ID);
        app.refreshLocalAgentIfStale("handoff overdue check");
        return 0;
    }

    // Timer ID 12: "is a newer build on disk?" (T1205). Repeating; the launch
    // arm fires sooner, so the first tick re-arms at the full cadence.
    if (msg == w32.WM_TIMER and wparam == STALE_BUILD_CHECK_TIMER_ID) {
        _ = w32.SetTimer(hwnd, STALE_BUILD_CHECK_TIMER_ID, app.staleBuildCheckMs(STALE_BUILD_CHECK_MS), null);
        app.checkStaleBuild();
        return 0;
    }

    // Timer ID 14: the periodic release-channel re-check (T1171). Repeating;
    // every gate the launch check answers to (install location, `auto-update =
    // off`, the one-per-hour network throttle) is re-answered here, so a tick
    // is usually a file read and nothing else.
    // Timer ID 21: the coalesced all-windows sidebar refresh (T1935). One-shot.
    if (msg == w32.WM_TIMER and wparam == PANE_SCOPES_TIMER_ID) {
        _ = w32.KillTimer(hwnd, PANE_SCOPES_TIMER_ID);
        app.pane_scopes_armed = false;
        PaneSidebar.refreshScopesLive(app.windows.items);
        return 0;
    }

    if (msg == w32.WM_TIMER and wparam == UPDATE_RECHECK_TIMER_ID) {
        app.startUpdateCheck(.automatic);
        return 0;
    }

    // Timer ID 20: install the staged update if this is a moment that
    // interrupts nobody (T1934). Repeating.
    if (msg == w32.WM_TIMER and wparam == UPDATE_AUTO_APPLY_TIMER_ID) {
        _ = app.maybeAutoApplyUpdate(.tick);
        return 0;
    }

    // T1070: a launch of another build asked to take over; its reply is out.
    if (msg == w32.WM_TIMER and wparam == HANDOFF_QUIT_TIMER_ID) {
        _ = w32.KillTimer(hwnd, HANDOFF_QUIT_TIMER_ID);
        app.quit_requested = true;
        w32.PostQuitMessage(0);
        return 0;
    }

    // Timer ID 17: the Debug-only scripted manual check (T1563). One-shot -
    // it kills itself first, so a harness gets exactly the one "the user
    // clicked Check for Updates" event it asked for.
    if (msg == w32.WM_TIMER and wparam == UPDATE_MANUAL_TIMER_ID) {
        _ = w32.KillTimer(hwnd, UPDATE_MANUAL_TIMER_ID);
        log.info("scripted manual update check (GHOZTTY_UPDATE_MANUAL_MS)", .{});
        app.startUpdateCheck(.manual);
        return 0;
    }

    // The deferred startup window's grace period (T2162). One-shot.
    if (msg == w32.WM_TIMER and wparam == STARTUP_FALLBACK_TIMER_ID) {
        _ = w32.KillTimer(hwnd, STARTUP_FALLBACK_TIMER_ID);
        app.finishDeferredStartup();
        return 0;
    }

    // T3352: capture the session ids recorded relay windows are waiting on.
    if (msg == w32.WM_TIMER and wparam == RELAY_SID_TIMER_ID) {
        app.tickRelaySidCapture();
        return 0;
    }

    // T3352: a launch's relay-window restore worker is done.
    if (msg == RelayWindowRestore.WM_APP_RELAY_WINDOW_RESTORE) {
        if (wparam != 0) {
            const job: *RelayWindowRestore.Job = @ptrFromInt(wparam);
            defer job.destroy();
            _ = app.adoptRelayWindowRestore(job);
        }
        return 0;
    }

    // Timer ID 11: the deferred launch restore (T976). Armed only when the
    // launch restore had to carry windows forward for want of an agent;
    // one-shot per attempt.
    if (msg == w32.WM_TIMER and wparam == RESTORE_RETRY_TIMER_ID) {
        app.tickRestoreRetry();
        return 0;
    }

    // Timer ID 28: the next window of a paced launch restore (T1163).
    if (msg == w32.WM_TIMER and wparam == PACED_RESTORE_TIMER_ID) {
        app.tickPacedRestore();
        return 0;
    }

    // Timer ID 6: the cross-machine reconnect ladder (T366). Armed only while
    // some remote window is mid-ladder, waiting on a background re-dial, or has
    // a dial in flight; it disarms itself the moment none does.
    if (msg == w32.WM_TIMER and wparam == RemoteReconnect.TIMER_ID) {
        RemoteReconnect.tick(app);
        return 0;
    }

    // Timer ID 3: quick terminal animation tick.
    if (msg == w32.WM_TIMER and wparam == QuickTerminal.ANIM_TIMER_ID) {
        if (app.quick_terminal) |qt| qt.onAnimationTick();
        return 0;
    }

    // The quick terminal's slider thread answering for a DWM slide (T2766).
    if (msg == QuickTerminal.WM_APP_QT_SLIDE) {
        if (app.quick_terminal) |qt| qt.onSlideMessage(@truncate(wparam), lparam);
        return 0;
    }

    // Notification icon cleanup timers. Each notification kind has its
    // own (uID, timer-id) pair so an in-flight balloon isn't removed by
    // an unrelated timeout.
    if (msg == w32.WM_TIMER and
        (wparam == NOTIF_DESKTOP_TIMER_ID or wparam == NOTIF_UPDATE_TIMER_ID or
            wparam == NOTIF_ORPHAN_TIMER_ID or wparam == NOTIF_STALE_TIMER_ID or
            wparam == NOTIF_APP_OLDER_TIMER_ID or wparam == NOTIF_REOPENED_TIMER_ID or
            wparam == NOTIF_CRASHED_TIMER_ID))
    {
        const uid: u32 = switch (wparam) {
            NOTIF_DESKTOP_TIMER_ID => NOTIF_DESKTOP_UID,
            NOTIF_UPDATE_TIMER_ID => NOTIF_UPDATE_UID,
            NOTIF_STALE_TIMER_ID => NOTIF_STALE_UID,
            NOTIF_APP_OLDER_TIMER_ID => NOTIF_APP_OLDER_UID,
            NOTIF_REOPENED_TIMER_ID => NOTIF_REOPENED_UID,
            NOTIF_CRASHED_TIMER_ID => NOTIF_CRASHED_UID,
            else => NOTIF_ORPHAN_UID,
        };
        _ = w32.KillTimer(hwnd, wparam);
        var nid: w32.NOTIFYICONDATAW = std.mem.zeroes(w32.NOTIFYICONDATAW);
        nid.cbSize = @sizeOf(w32.NOTIFYICONDATAW);
        nid.hWnd = hwnd;
        nid.uID = uid;
        _ = w32.Shell_NotifyIconW(w32.NIM_DELETE, &nid);
        return 0;
    }

    return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
}
