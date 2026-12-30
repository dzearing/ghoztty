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

const HANDOFF_OVERDUE_TIMER_ID = App.HANDOFF_OVERDUE_TIMER_ID;
const WM_APP_AGENT_UPGRADE_CHECK = App.WM_APP_AGENT_UPGRADE_CHECK;
const log = App.log;
const max_agent_upgrade_attempts = App.max_agent_upgrade_attempts;
const orphanEnvMs = App.orphanEnvMs;
const restore_probe_timeout_ns = App.restore_probe_timeout_ns;

// =============================================================================
// Non-destructive local-agent upgrade (T147)
// =============================================================================

/// Post the upgrade re-check to the GUI thread (see
/// `WM_APP_AGENT_UPGRADE_CHECK`). Called when a persistent window goes away:
/// the agent may have just become idle, and idle is the one moment a stale
/// agent can be adopted with nothing to lose.
pub fn scheduleAgentUpgradeCheck(self: *App) void {
    if (!self.config.@"session-persistence") return;
    const hwnd = self.msg_hwnd orelse return;
    _ = w32.PostMessageW(hwnd, WM_APP_AGENT_UPGRADE_CHECK, 0, 0);
}

/// The live session roster split into the two generations the upgrade policy
/// cares about (T907), plus whether this agent replaces itself at all.
pub const AgentSessionMix = struct {
    /// How many LIVE sessions the agent itself owns — the input the upgrade
    /// policy weighs a destructive restart against.
    ///
    /// Asked of the AGENT, not counted from this app's panes, and the difference
    /// is load-bearing: at app quit every window is destroyed while its sessions
    /// stay alive on purpose (detach, not close), so a pane count would read 0 at
    /// exactly the moment killing the agent destroys the most work. It also sees
    /// sessions this app never adopted — another instance's, or a previous run's
    /// pinned ones — which a pane walk cannot.
    ///
    /// Tombstones (`alive == false`) are NOT counted: their child is already gone
    /// and `sessions.json` brings them back as tombstones after the restart, so a
    /// restart costs them nothing.
    live: usize,
    /// Live sessions whose ConPTY the agent owns DIRECTLY. Each one holds a
    /// non-destructive handoff back, because it cannot be carried across a
    /// process boundary at any price.
    legacy: usize,
    /// Both peers negotiated `capability.agent_handoff`.
    handoff_capable: bool,
};

/// One roster probe answering everything the upgrade decision needs. Null on any
/// failure at all — "we could not ask how much this would destroy" is never
/// grounds for destroying it, and it is also never grounds for standing down
/// and waiting for a handoff that may not be coming.
pub fn agentSessionMix(self: *App) ?AgentSessionMix {
    // T1589: LIVE, not warm. The line below is a real round trip, and on a
    // wedged link it spends `restore_probe_timeout_ns` to learn nothing. Null
    // lands on the same "unknown" answer this function already documents, only
    // immediately.
    const conn = self.local_agent.sharedConnectionIfLive() orelse return null;
    const capable = conn.peerHandsOffItself();
    var roster = conn.requestSessions(restore_probe_timeout_ns) catch |err| {
        log.warn("agent upgrade check: session probe failed err={} (treating as unknown)", .{err});
        return null;
    };
    defer roster.deinit();

    var live: usize = 0;
    var legacy: usize = 0;
    for (roster.sessions) |sess| {
        if (!sess.alive) continue;
        live += 1;
        // An agent too old to report the field omits it, and the default is
        // false — i.e. "legacy", which can only ever hold a handoff back. The
        // direction that fails silently is the other one.
        if (!sess.holder_backed) legacy += 1;
    }
    return .{ .live = live, .legacy = legacy, .handoff_capable = capable };
}

/// Is an unattended client refresh in progress (T525)?
///
/// The morning delivery restarts the app with nobody in front of it, and the
/// fresh app's first act is the agent-upgrade check below — which used to land
/// on `confirm_first` for a stale build and put a modal on an empty desk. The
/// delivery leaves a marker holding a UTC unix-seconds deadline; while it is in
/// the future, a confirmation is deferred rather than shown.
///
/// Since T1056 a stale build raises no modal at all, so the case this was
/// written for cannot happen any more. What the marker guards now is EVERY
/// prompt a relaunch can raise on its own with nobody there to answer it —
/// T1120 audited them and the list is three: the protocol-skew confirmation
/// below, the different-build handoff prompt (`handoffChoice`), and the
/// one-time agent-integration offers (`AgentIntegration`). A prompt that only
/// a user action can reach is not on it, and neither is the config-error
/// dialog, which reports the user's own broken file and is the one message
/// they should find waiting for them.
///
/// Every failure here answers `false`. A marker we could not read, a
/// `%LOCALAPPDATA%` we could not resolve, a deadline we could not parse — none
/// of those are evidence that a refresh is running, and "suppress on a guess" is
/// the direction that fails silently and forever.
pub fn unattendedRefreshActive(self: *App) bool {
    const alloc = self.core_app.alloc;
    const dir = std.process.getEnvVarOwned(alloc, "LOCALAPPDATA") catch return false;
    defer alloc.free(dir);
    // Debug builds get their own marker, same coexistence rule as the IPC pipe
    // and the agent's state dir: a dev build's unattended run must not silence
    // the release app the user is sitting in front of.
    const name = if (build_config.is_debug)
        agent_upgrade.defer_marker_name ++ "-debug"
    else
        agent_upgrade.defer_marker_name;
    const path = std.fs.path.join(alloc, &.{ dir, "ghoztty", name }) catch return false;
    defer alloc.free(path);

    const f = std.fs.cwd().openFile(path, .{}) catch return false;
    defer f.close();
    var buf: [128]u8 = undefined;
    const n = f.readAll(&buf) catch return false;
    return agent_upgrade.deferralActive(buf[0..n], std.time.timestamp());
}

/// Adopt a newer bundled agent build without waiting for a reboot (T147, Mac
/// `refreshLocalAgentIfStale`).
///
/// The agent deliberately outlives the app — the upgrade script swaps
/// `ghoztty-agent.exe` on disk and never kills the running one (T89h) — so
/// without this an agent-side fix reaches the user only when they next reboot.
/// Called at the two moments where a restart can be safe: launch restore
/// finished, and the last persistent window closed.
///
/// The DECISION is `agent_upgrade.evaluate` (pure, unit-tested); this function
/// is only its mechanism. Idle ⇒ restart silently (logged, never invisible).
/// Live sessions ⇒ NOTHING (T1056): the agent is protocol-compatible by the fact
/// that we are talking to it, so the newer build is adopted at the next quiet
/// moment — the last persistent window closing, or the next cold start — and no
/// session is ever ended to install it a few hours sooner.
///
/// The liveness question is put to the AGENT (`agentSessionMix` →
/// `LIST_SESSIONS`), never to this app's window list: a window count reads 0 in
/// all the wrong situations — a partial or slow restore, the user closing their
/// last window while pinned sessions keep running, a second app instance — and
/// a 0 that is not true is a silent bootout.
pub fn refreshLocalAgentIfStale(self: *App, reason: []const u8) void {
    if (!self.config.@"session-persistence") return;
    if (self.agent_recovering) return;
    // Quitting is never a safe moment: the windows are going away but their
    // sessions are meant to SURVIVE the app (that is the whole feature), and a
    // restart here would end them behind the user's back.
    if (self.quit_requested) return;

    // A protocol skew is checked BEFORE the connection test below, because it is
    // the one stale-agent state that leaves no connection to judge: the agent
    // answered, we could not agree with it, and the dial was torn down. Falling
    // through to "nothing dialed, nothing to judge" is exactly the silent
    // give-up T125 exists to end.
    if (self.local_agent.protocolSkew()) |skew| {
        self.handleAgentProtocolSkew(skew, reason);
        return;
    }

    // Nothing dialed ⇒ no agent whose build we can judge. Deliberately does NOT
    // spawn one: a freshly spawned agent is by definition current, so spawning
    // to ask would only ever answer "not stale".
    if (!self.local_agent.hasSharedConnection()) {
        log.debug("agent upgrade check: no shared agent connection, nothing to judge [{s}]", .{reason});
        return;
    }

    // A restart that doesn't cure staleness must not retry forever (e.g. an
    // agent from a different install still holding the single-instance guard).
    // Bounded, and the ceiling is logged rather than silently absorbed.
    if (self.agent_upgrade_attempts >= max_agent_upgrade_attempts) {
        log.info(
            "agent upgrade check: attempt ceiling reached ({d}/{d}), not retrying this run [{s}]",
            .{ self.agent_upgrade_attempts, max_agent_upgrade_attempts, reason },
        );
        return;
    }

    // T3027: the bundled stamp comes from a `ghoztty-agent --version` probe on
    // a worker thread. Until it answers, park this check and let the worker's
    // WM_APP_AGENT_VERSION_PROBED run it again, rather than waiting here on the
    // GUI thread for a process to start and exit.
    const bundled = switch (self.local_agent.bundledVersion(self.msg_hwnd)) {
        .known => |v| v,
        .pending => {
            self.agent_upgrade_check_deferred = reason;
            log.info("agent upgrade check: waiting for the bundled agent's --version probe [{s}]", .{reason});
            return;
        },
    };
    const running = self.local_agent.runningVersion();

    // Unknown liveness ⇒ do nothing. "We couldn't ask how much this would
    // destroy" is never grounds for destroying it.
    const mix = self.agentSessionMix() orelse {
        log.info("agent upgrade check skipped: agent session liveness unknown [{s}]", .{reason});
        return;
    };
    const live = mix.live;

    // Log the decision WHERE IT IS MADE, before acting on it (T201). Every arm
    // used to report only after the fact — and `.confirm_first` reports only
    // once the user answers a modal that can sit there indefinitely, while
    // `.none` reported nothing ever. That made a correctly-working mandatory
    // confirmation indistinguishable in the log from a check that decided
    // nothing, and from one that never ran.
    // T525 used to fold an unattended-refresh deferral in here, because a stale
    // build put a modal on an empty desk during the morning delivery. Since
    // T1056 it cannot: staleness raises no modal at all, so there is nothing to
    // defer and the marker is not even read on this path. `applyDeferral` still
    // guards the SKEW confirmation, which is the one that remains.
    const evaluated = agent_upgrade.evaluate(running, bundled, live, .{
        .capable = mix.handoff_capable,
        .legacy_live = mix.legacy,
    });
    // T3253: a stand-down is a promise, and this is where an un-kept one stops
    // being believed. Same running build, past the bound => the update is
    // treated as waiting rather than under way.
    const overdue_ms = self.handoffOverdueMs();
    const now_ms = std.time.milliTimestamp();
    const decision = self.agent_handoff_watch.observe(evaluated, running, now_ms, overdue_ms);
    if (decision.reason == .stale_handoff_overdue) {
        log.warn(
            "agent upgrade check: handoff overdue - the agent said it was replacing itself {d}s ago and is still build {s}; showing the waiting update instead of standing down [{s}]",
            .{
                @divTrunc(self.agent_handoff_watch.waitedMs(now_ms) orelse 0, std.time.ms_per_s),
                agent_upgrade.stampForLog(running),
                reason,
            },
        );
    }
    log.info(
        "agent upgrade check: {s} (running {s}, bundled {s}, {d} live session(s), {d} of them legacy, handoff-capable={}) [{s}]",
        .{
            decision.reason.description(),
            agent_upgrade.stampForLog(running),
            agent_upgrade.stampForLog(bundled),
            live,
            mix.legacy,
            mix.handoff_capable,
            reason,
        },
    );
    if (agent_upgrade.settlesPending(decision.reason)) {
        self.setAgentUpdatePending(agent_upgrade.pendingFor(decision.reason));
    }

    switch (decision.action) {
        .none => return,
        // T4646: wake the supervisor, never restart the agent. Its own
        // checks decide whether to proceed; the link drop still drives
        // in-place recovery. Older peers keep polling without a request.
        .handoff_now => {
            if (self.local_agent.sharedConnectionIfLive()) |conn| {
                conn.requestHandoff() catch |err| log.warn("agent upgrade check: could not request handoff: {}", .{err});
            }
            // ...but not on faith (T3253): come back after the bound and look
            // again. A kept promise reads as a different (or current) build by
            // then and ends the watch; an un-kept one reads overdue.
            self.armHandoffOverdueCheck(overdue_ms);
            return;
        },
        .refresh_now => {
            self.agent_upgrade_attempts += 1;
            // Supervised for the same reason the confirmed path is (T421): this
            // one asks nobody, so an app that ended here would be even harder to
            // explain than one that ended after a dialog.
            var guard = relaunch_guard.arm(self.core_app.alloc);
            defer if (guard) |*g| g.disarm();
            _ = self.local_agent.restartForUpgrade(.keep);
            // Re-dial straight away so the fresh agent is warm before the next
            // window asks — and through the recovery path, not a bare re-dial:
            // "no LIVE sessions" still allows agent-backed windows full of
            // TOMBSTONES, and those panes must be re-ATTACHed (RELAUNCHed) onto
            // the new agent rather than left pointing at a retired connection.
            // With no windows at all it degrades to exactly a re-dial.
            // Same guard as the confirmed path: the rebuild empties and refills
            // the window list, and the app must not quit itself in between.
            self.beginAgentRefresh();
            _ = self.recoverLocalAgentInPlace();
            self.endAgentRefresh();
            log.info("local agent refreshed to bundled build {s} (idle, no live sessions affected)", .{bundled orelse "?"});
        },
        // Unreachable since T1056: a build-stamp gap never asks for consent to
        // end a session, because ending one buys nothing (the agent we are
        // talking to has already agreed the wire contract in HELLO). Handled
        // rather than `unreachable` for the same reason the skew handler handles
        // its impossible arms: this is the destructive path, and in a release
        // build `unreachable` would turn a future policy edit into undefined
        // behavior instead of a log line.
        .confirm_first => {
            log.err(
                "agent upgrade check: a stale BUILD asked to end {d} live session(s) ({s}); refusing",
                .{ live, @tagName(decision.reason) },
            );
            return;
        },
    }
}

/// The overdue-handoff bound (T3253): `agent_upgrade.handoff_overdue_ms`, or
/// `GHOZTTY_AGENT_HANDOFF_OVERDUE_MS` in a debug build so an acceptance run can
/// reach the overdue arm in seconds.
pub fn handoffOverdueMs(self: *App) i64 {
    return orphanEnvMs(self.core_app.alloc, "GHOZTTY_AGENT_HANDOFF_OVERDUE_MS", agent_upgrade.handoff_overdue_ms);
}

/// Re-run the upgrade check once the stand-down's bound has passed (T3253).
/// Without this the stand-down was only ever re-examined at the next launch or
/// the last window closing, and an app that stays open for days never looked
/// again. The slack makes the re-check land past the bound, not just short of it.
pub fn armHandoffOverdueCheck(self: *App, overdue_ms: i64) void {
    const mh = self.msg_hwnd orelse return;
    const due = std.math.clamp(overdue_ms + 1_000, 1_000, std.math.maxInt(u32));
    _ = w32.SetTimer(mh, HANDOFF_OVERDUE_TIMER_ID, @intCast(due), null);
}

/// Show or retire the waiting-update row (T1068). Logged on a CHANGE only, so
/// the line marks the moment the row appeared or went away — which is how an
/// acceptance run (and anyone reading a user's log) can tell, since the row
/// itself is visible only inside a popup menu.
pub fn setAgentUpdatePending(self: *App, pending: ?agent_upgrade.Pending) void {
    if (self.agent_update_pending == pending) return;
    self.agent_update_pending = pending;
    if (pending) |p| {
        log.info("agent update affordance: shown ({s}); a newer background process is waiting", .{@tagName(p)});
    } else {
        log.info("agent update affordance: cleared", .{});
    }
}

/// The waiting background-process update, or null when there is none (T1068).
/// Read by the menu build and the palette, both on the GUI thread.
pub fn pendingAgentUpdate(self: *const App) ?agent_upgrade.Pending {
    if (!self.config.@"session-persistence") return null;
    return self.agent_update_pending;
}

/// The "Background Update Ready…" row was chosen (T1068). The user went
/// looking, so this is the one place a session may be ended for a build gap —
/// and still only after a dialog that leads with "waiting costs nothing" and
/// defaults to Later.
///
/// The check is re-run first: the row reflects the LAST check, and by now the
/// handoff may have finished or the sessions may all have closed. Idle is
/// refreshed silently by that re-check, exactly as at any other quiet moment,
/// so the dialog only ever appears when something would really be lost.
pub fn offerAgentUpdate(self: *App, owner: ?*Window, refocus: ?w32.HWND) void {
    const alloc = self.core_app.alloc;
    self.refreshLocalAgentIfStale("menu: background update");
    const pending = self.pendingAgentUpdate() orelse {
        log.info("agent update offer: nothing waiting any more (the re-check settled it)", .{});
        return;
    };
    const live: ?usize = if (self.agentSessionMix()) |m| m.live else null;
    log.info("agent update offer: asking (pending={s} live={?d})", .{ @tagName(pending), live });

    var text_buf: [1024]u8 = undefined;
    const text = agent_upgrade.installNowText(&text_buf, pending, live);
    if (text.len == 0) return;
    const title_w = std.unicode.utf8ToUtf16LeAllocZ(alloc, agent_upgrade.install_now_title) catch return;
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
            // Enter lands on Later: never let a stray keystroke end work.
            .default_cancel = true,
            .ok_label = std.unicode.utf8ToUtf16LeStringLiteral(agent_upgrade.install_now_ok),
            .cancel_label = std.unicode.utf8ToUtf16LeStringLiteral(agent_upgrade.install_now_cancel),
        },
    );
    if (result != .ok) {
        log.info("agent update offer: user chose Later; the update keeps waiting", .{});
        return;
    }
    log.warn("agent update offer: user chose to install now, restarting the background process (live={?d})", .{live});
    // The restart Mac and Windows already offer as "Restart Ghoztty and
    // Background Sessions" (T1804): the relaunched app spawns the agent from
    // the newer binary on disk. Already confirmed above, so it is not asked
    // twice.
    self.showRestartFailed(self.restartApp(.app_and_agent), owner, refocus);
}

/// The mandatory-update path, and since T1056 its ONLY trigger: the running
/// agent speaks a protocol this build cannot negotiate (T125).
///
/// T147 answers "is the running agent an older BUILD?" and needs a working
/// connection to ask. This is the case where there is no connection *because*
/// the agent is stale — the handshake is where it failed — and until now the app
/// simply gave up: no dialog, no explanation, session persistence quietly off
/// for the rest of the run. docs/claude/sessions.md's agent contract requires the opposite,
/// that an incompatible skew take the mandatory-update path.
///
/// The DECISION is `agent_upgrade.evaluateSkew` (pure, unit-tested); everything
/// here is its mechanism — the same refresh-guard, relaunch guard and honest
/// failure notice the silent idle refresh uses, so there is one restart story
/// rather than two.
///
/// Why the sessions may be ended HERE and nowhere else: the app cannot reach
/// them. The handshake failed, so there is no connection over which to save,
/// migrate or even count them, and leaving the agent alone leaves the user with
/// session persistence silently off for the rest of the run. That is the whole
/// distinction T1056 draws — a stale BUILD still works, an unnegotiable
/// PROTOCOL does not.
pub fn handleAgentProtocolSkew(self: *App, skew: LocalAgent.Skew, reason: []const u8) void {
    const alloc = self.core_app.alloc;
    const raw = agent_upgrade.evaluateSkew(skew.peer_proto_version, protocol.proto_version);
    // T525: an unattended refresh must not raise this modal on an empty desk.
    // Since T1056 this is the only place the deferral still has anything to
    // suppress — and a skew is the worse one to leave sitting there, since until
    // it is answered session persistence is off.
    const decision = agent_upgrade.applyDeferral(
        raw,
        raw.action == .confirm_first and self.unattendedRefreshActive(),
    );

    // Logged where it is made, before acting, for the same reason the staleness
    // check logs there (T201): a modal can sit unanswered forever, and a `.none`
    // would otherwise leave no trace that the check ran at all.
    log.info(
        "agent upgrade check: {s} (agent protocol {?d}, this app {d}) [{s}]",
        .{ decision.reason.description(), skew.peer_proto_version, protocol.proto_version, reason },
    );

    switch (decision.action) {
        // `.none` here means the app is the out-of-date side, or we could not
        // tell. Either way nothing gets killed. New windows fall back to
        // non-persistent shells, which is degraded but not destructive — but
        // since T626 it is no longer SILENT when we know which side is old.
        .none => {
            if (decision.reason == .skew_app_older) {
                self.notifyAppOlderThanAgent(skew.peer_proto_version);
            }
            return;
        },
        // A skew has no idle arm — see `evaluateSkew`, which is exhaustively
        // tested for it. Handled rather than `unreachable` anyway: this is a
        // destructive path, and in a release build `unreachable` would turn a
        // future policy edit into undefined behavior instead of a log line.
        .refresh_now, .handoff_now => {
            log.err(
                "agent upgrade check: a protocol skew asked for a non-consensual restart ({s}); refusing",
                .{@tagName(decision.action)},
            );
            return;
        },
        .confirm_first => {},
    }

    if (self.agent_upgrade_declined) {
        log.info("local agent still protocol-skewed, but the user deferred this run [{s}]", .{reason});
        return;
    }
    if (self.agent_upgrade_attempts >= max_agent_upgrade_attempts) {
        log.info(
            "agent upgrade check: attempt ceiling reached ({d}/{d}), not retrying this run [{s}]",
            .{ self.agent_upgrade_attempts, max_agent_upgrade_attempts, reason },
        );
        return;
    }

    var text_buf: [1024]u8 = undefined;
    const text = agent_upgrade.formatSkewConfirmText(
        &text_buf,
        skew.peer_proto_version,
        protocol.proto_version,
    ) catch return;
    const text_w = std.unicode.utf8ToUtf16LeAllocZ(alloc, text) catch return;
    defer alloc.free(text_w);
    const title_w = std.unicode.utf8ToUtf16LeAllocZ(alloc, agent_upgrade.skew_confirm_title) catch return;
    defer alloc.free(title_w);

    const owner: ?*Window = if (self.windows.items.len > 0) self.windows.items[0] else null;

    // The What's New accessory (T625): what the restart the user is being
    // asked to accept actually buys them. AGENT-scoped notes only — this
    // dialog's cost is "your live sessions end", so the evidence beside it
    // must be the session-persistence news, never viewer or banner items
    // (release-notes/README.md). The model is stack-owned and lives across
    // the modal, which is exactly the lifetime `ConfirmDialog.Notes` borrows
    // for; nothing is shown when the split has no fresh releases, so a build
    // with no bundled agent notes gets the dialog it had before.
    var notes_model: ?WhatsNewWindow.Model = WhatsNewWindow.Model.init(
        alloc,
        release_notes_bundle.agent,
    ) catch |err| blk: {
        log.warn("agent upgrade: bundled agent notes could not be read err={}", .{err});
        break :blk null;
    };
    defer if (notes_model) |*m| m.deinit(alloc);
    const notes: ?ConfirmDialog.Notes = if (notes_model) |m|
        (if (m.split.fresh.len > 0) .{ .split = m.split } else null)
    else
        null;

    // Said out loud, because "the dialog had no notes" and "the dialog could
    // not read its notes" look identical from outside and only one of them is
    // a defect (T625).
    log.info("agent upgrade: what's new accessory: {d} fresh agent release(s) (anchor={?s} current={s})", .{
        if (notes_model) |m| m.split.fresh.len else 0,
        WhatsNewWindow.previousSeen(),
        WhatsNewWindow.currentVersion(),
    });
    log.info("agent upgrade: showing mandatory protocol-skew confirmation; waiting for the user", .{});
    const result = ConfirmDialog.show(
        self,
        if (owner) |win| win.hwnd else null,
        if (owner) |win| win.scale else 1.0,
        if (owner) |win| (if (win.getActiveSurface()) |s| s.hwnd else null) else null,
        .{
            .title = title_w.ptr,
            .text = text_w,
            .icon = .warning,
            .ok_label = std.unicode.utf8ToUtf16LeStringLiteral("Update Now"),
            .cancel_label = std.unicode.utf8ToUtf16LeStringLiteral("Later"),
            .notes = notes,
        },
    );
    if (result != .ok) {
        self.agent_upgrade_declined = true;
        log.info("user deferred the protocol-skew agent restart", .{});
        return;
    }

    log.warn(
        "user confirmed destructive agent restart to clear a protocol skew (agent protocol {?d} → this app's {d})",
        .{ skew.peer_proto_version, protocol.proto_version },
    );
    self.agent_upgrade_attempts += 1;

    // Same two guards as the confirmed staleness path, for the same reasons: the
    // rebuild empties and refills the window list (so the app must not quit
    // itself in between), and if the process ends anyway something outside it
    // has to notice (T421).
    self.beginAgentRefresh();
    defer self.endAgentRefresh();
    var guard = relaunch_guard.arm(alloc);
    defer if (guard) |*g| g.disarm();

    _ = self.local_agent.restartForUpgrade(.keep);
    const rebuilt = self.recoverLocalAgentInPlace();
    log.warn("protocol-skew agent restart finished: {d} window(s) rebuilt", .{rebuilt orelse 0});
    if (rebuilt == null) {
        // T1069: disarm BEFORE the notice. The notice is a modal that does not
        // return until it is answered, and the destructive window the guard
        // watches is already over — the app survived it. Left armed, closing
        // the app from under the notice reads as a death inside a refresh and
        // relaunches it, and the marker leaks into the next run.
        if (guard) |*g| g.disarm();
        guard = null;
        self.showAgentRefreshFailed();
    }
}

/// Guard the window of time in which the app is destroying and rebuilding its
/// own terminals: it must not quit itself while it has legitimately zero (or
/// half-built) windows. Re-entrant-safe by counting rather than flagging.
pub fn beginAgentRefresh(self: *App) void {
    self.agent_refresh_depth += 1;
    self.stopQuitTimer();
}

pub fn endAgentRefresh(self: *App) void {
    if (self.agent_refresh_depth > 0) self.agent_refresh_depth -= 1;
    if (self.agent_refresh_depth > 0) return;
    // Re-evaluate honestly: if the rebuild really did leave no windows, the
    // normal policy applies again from here.
    if (self.windows.items.len == 0) self.startQuitTimer();
}

/// Tell the user, in the same modal channel that asked for consent, that the
/// restart they approved did not work. Never a silent disappearance (T229).
pub fn showAgentRefreshFailed(self: *App) void {
    const text = std.unicode.utf8ToUtf16LeStringLiteral(
        "Ghoztty could not restart the background terminal process.\n\n" ++
            "Your open panes are no longer connected. Close and reopen Ghoztty " ++
            "to start a fresh background process; the panes' previous working " ++
            "directories are restored with it.",
    );
    const title = std.unicode.utf8ToUtf16LeStringLiteral("Background terminal process");
    const owner: ?*Window = if (self.windows.items.len > 0) self.windows.items[0] else null;
    log.warn("agent refresh failed; telling the user", .{});
    _ = ConfirmDialog.show(
        self,
        if (owner) |win| win.hwnd else null,
        if (owner) |win| win.scale else 1.0,
        null,
        .{
            .title = title,
            .text = text,
            .icon = .warning,
            .style = .ok_only,
        },
    );
}
