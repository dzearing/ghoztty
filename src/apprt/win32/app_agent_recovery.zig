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

const AGENT_RETRY_TIMER_ID = App.AGENT_RETRY_TIMER_ID;
const AGENT_WATCH_TIMER_ID = App.AGENT_WATCH_TIMER_ID;
const Allocator = App.Allocator;
const RestoreTransport = App.RestoreTransport;
const RestoredStash = App.RestoredStash;
const WM_APP_AGENT_LINK_DOWN = App.WM_APP_AGENT_LINK_DOWN;
const adoptStacks = App.adoptStacks;
const log = App.log;
const restoreFirstLeaf = App.restoreFirstLeaf;
const restoreLeafPresentation = App.restoreLeafPresentation;
const restoreViewerOpen = App.restoreViewerOpen;
const restore_probe_timeout_ns = App.restore_probe_timeout_ns;
const workspaceOrigin = App.workspaceOrigin;

// =============================================================================
// In-place local-agent crash recovery (T145)
// =============================================================================

/// Install the shared-connection link observer so a dropped local-agent link is
/// NOTICED (T145). Idempotent and cheap; `LocalAgent` re-applies it to every
/// connection it installs as shared, including the one recovery dials, so a
/// second agent crash is caught the same way as the first.
///
/// Without this the app only discovers a dead agent lazily, when the next
/// surface asks for a connection — i.e. the user's existing panes stay frozen
/// until they happen to open a new window, which is the whole defect.
pub fn installLocalAgentWatch(self: *App) void {
    if (!self.config.@"session-persistence") return;
    self.local_agent.setStateObserver(self, onLocalAgentLinkChange);
    self.local_agent.setRecoverHook(self, recoverForNewSurface);
}

/// `LocalAgent.sharedConnection` found the agent PROCESS dead while a new
/// surface was asking for it (T1473). GUI thread, called from inside window /
/// split creation — before the new window is appended to `self.windows`, so the
/// capture below never sees it and the rebuild leaves it alone.
///
/// The death is already confirmed, so there is no settle window to wait out:
/// end any running one and recover now, exactly as its deciding tick would.
pub fn recoverForNewSurface(ctx: *anyopaque) void {
    const self: *App = @ptrCast(@alignCast(ctx));
    if (self.agent_recovering) return;
    self.endAgentSettleWatch();
    log.warn(
        "local agent pid {d} is gone; recovering local windows before the new surface opens",
        .{self.local_agent.sharedPid()},
    );
    self.beginAgentRefresh();
    _ = self.recoverLocalAgentInPlace();
    self.endAgentRefresh();
}

/// Link-state observer. Runs on the CONNECTION'S READER THREAD, under its
/// `state_mutex`: it may not touch GUI state, allocate into app structures, or
/// re-enter `Connection`. It posts and returns; every decision happens on the
/// GUI thread in `beginAgentSettleWatch`.
pub fn onLocalAgentLinkChange(
    ctx: *anyopaque,
    conn: *remote_connection.Connection,
    old: remote_connection.LinkState.State,
    new: remote_connection.LinkState.State,
) void {
    _ = conn;
    // Only DOWN edges are interesting. A link that is already down and moves
    // between down states (`reconnecting → dead`) posts again, which is
    // harmless: the watch is single-shot per settle window.
    if (!agent_recovery.isDown(new)) return;
    if (agent_recovery.isDown(old) and old == new) return;

    const self: *App = @ptrCast(@alignCast(ctx));
    // `msg_hwnd` is created in `init` and cleared in `terminate`, both on the
    // GUI thread. A racing teardown at worst drops this post, and a teardown is
    // exactly when recovery is pointless anyway.
    const hwnd = self.msg_hwnd orelse return;
    _ = w32.PostMessageW(hwnd, WM_APP_AGENT_LINK_DOWN, 0, 0);
}

/// Start the settle window for a down shared link, or do nothing if one is
/// already running (overlapping down edges share ONE window). GUI thread.
pub fn beginAgentSettleWatch(self: *App) void {
    if (self.agent_settle_deadline_ms != null) return;
    if (self.agent_recovering) return;
    // A retry IS a pending recovery (T723). Opening a settle window alongside it
    // would race the same re-dial and, worse, restart the judgement from
    // `evaluate` — which on a link that has been down for a minute would arrive
    // at the same verdict a second time and double the GUI-thread cost of a
    // wedged agent's handshake timeouts.
    if (self.agent_retry_armed) return;
    const hwnd = self.msg_hwnd orelse return;
    const state = self.local_agent.linkState() orelse return;
    if (!agent_recovery.isDown(state)) return;

    self.agent_settle_deadline_ms = std.time.milliTimestamp() + agent_recovery.settle_ms;
    _ = w32.SetTimer(hwnd, AGENT_WATCH_TIMER_ID, agent_recovery.poll_ms, null);
    log.warn(
        "shared local-agent link went down (state={s}); watching {d}ms before deciding on in-place recovery",
        .{ @tagName(state), agent_recovery.settle_ms },
    );
}

/// End the settle watch and disarm its timer. GUI thread.
pub fn endAgentSettleWatch(self: *App) void {
    self.agent_settle_deadline_ms = null;
    if (self.msg_hwnd) |hwnd| _ = w32.KillTimer(hwnd, AGENT_WATCH_TIMER_ID);
}

/// Arm the next in-place recovery retry, or give up and say so (T723). GUI
/// thread; called only from the re-dial-failure site in
/// `recoverLocalAgentInPlace`, so every caller of recovery inherits it.
pub fn armAgentRecoveryRetry(self: *App) void {
    const hwnd = self.msg_hwnd orelse return;
    const scheduled = agent_recovery.retryDelayMs(self.agent_retry_attempts) orelse {
        self.cancelAgentRecoveryRetry();
        self.reportAgentUnreachable();
        return;
    };
    // Debug builds only: a harness reaches the give-up notice without sitting
    // out the 89 s schedule. The number of retries is unchanged.
    const delay: u32 = @intCast(std.math.clamp(
        App.orphanEnvMs(self.core_app.alloc, "GHOZTTY_TEST_AGENT_RETRY_MS", scheduled),
        50,
        scheduled,
    ));
    self.agent_retry_armed = true;
    _ = w32.SetTimer(hwnd, AGENT_RETRY_TIMER_ID, delay, null);
    log.warn(
        "in-place recovery: retry {d}/{d} in {d}ms",
        .{ self.agent_retry_attempts + 1, agent_recovery.retry_delays_ms.len, delay },
    );
}

/// Disarm the retry and forget the attempt count. GUI thread.
pub fn cancelAgentRecoveryRetry(self: *App) void {
    self.agent_retry_armed = false;
    self.agent_retry_attempts = 0;
    if (self.msg_hwnd) |hwnd| _ = w32.KillTimer(hwnd, AGENT_RETRY_TIMER_ID);
}

/// One retry tick: re-check the link, then either stand down or run recovery
/// again. GUI thread.
///
/// The timer is one-shot per attempt (killed here before anything else), so a
/// slow re-dial can never queue a second tick behind itself — the next attempt
/// is armed by `recoverLocalAgentInPlace`'s failure path only after this one has
/// finished.
pub fn tickAgentRecoveryRetry(self: *App) void {
    self.agent_retry_armed = false;
    if (self.msg_hwnd) |hwnd| _ = w32.KillTimer(hwnd, AGENT_RETRY_TIMER_ID);

    switch (agent_recovery.evaluateRetry(
        self.local_agent.linkState(),
        self.agent_retry_attempts,
    )) {
        .link_recovered => {
            // The wedge ended. The panes were never rebuilt — the abort left
            // them on the old connection, which is the one that just healed —
            // so replacing their surfaces now would destroy working panes for
            // an event that cured itself.
            log.warn("in-place recovery: the shared link came back on its own; retries stood down", .{});
            self.cancelAgentRecoveryRetry();
            return;
        },
        .no_owner => {
            log.info("in-place recovery: no shared connection left to retry for", .{});
            self.cancelAgentRecoveryRetry();
            return;
        },
        .exhausted => {
            self.cancelAgentRecoveryRetry();
            self.reportAgentUnreachable();
            return;
        },
        .retry => {},
    }

    // Nothing left that rode the dropped connection ⇒ nothing to recover, and
    // re-dialing would only spawn an agent for windows that no longer exist.
    var any_agent_window = false;
    for (self.windows.items) |win| {
        if (win.local_agent_conn != null) {
            any_agent_window = true;
            break;
        }
    }
    if (!any_agent_window) {
        log.info("in-place recovery: no local-agent windows are left; retries stood down", .{});
        self.cancelAgentRecoveryRetry();
        return;
    }

    self.agent_retry_attempts += 1;
    log.warn(
        "in-place recovery: retry {d}/{d} starting",
        .{ self.agent_retry_attempts, agent_recovery.retry_delays_ms.len },
    );
    self.beginAgentRefresh();
    _ = self.recoverLocalAgentInPlace();
    self.endAgentRefresh();
}

/// Tell the user, in the pane itself, that their shell is frozen and why (T723).
///
/// The whole defect this task names is a pane that sits silently dead, so the
/// give-up point has to be visible somewhere a person is already looking. A
/// BANNER rather than a modal: the app is otherwise working, the user may have
/// several unaffected windows, and a dialog that steals focus from a terminal
/// they are typing in is its own defect. It is per-pane because the condition is
/// per-pane.
///
/// A pane that already carries a banner keeps it (T422's rule): the user's own
/// banner holds live task state, and this notice is not entitled to that slot.
/// Those panes still have the log line and the frozen prompt itself.
pub fn reportAgentUnreachable(self: *App) void {
    const notice = agent_unreachable_notice;

    var frozen: usize = 0;
    var claimed: usize = 0;
    for (self.windows.items) |win| {
        if (win.local_agent_conn == null) continue;
        for (0..win.tab_count) |t| {
            var it = win.tab_trees[t].iterator();
            while (it.next()) |entry| {
                const surface = entry.view.surface() orelse continue;
                frozen += 1;
                if (surface.banner_text != null) continue;
                surface.setPaneBanner(notice);
                claimed += 1;
            }
        }
    }

    log.err(
        "in-place recovery GAVE UP after {d} retries: no local agent could be reached; " ++
            "{d} pane(s) are frozen ({d} told in their banner)",
        .{ agent_recovery.retry_delays_ms.len, frozen, claimed },
    );
}

/// Take back the give-up notice from every pane still showing it, and ONLY from
/// those (T723). Ownership is proven by the text: the notice is a fixed literal
/// nothing else writes, so an exact match is ours and anything else is the
/// user's own banner, which this must never touch.
pub fn clearAgentUnreachableNotice(self: *App) void {
    for (self.windows.items) |win| {
        for (0..win.tab_count) |t| {
            var it = win.tab_trees[t].iterator();
            while (it.next()) |entry| {
                const surface = entry.view.surface() orelse continue;
                const text = surface.banner_text orelse continue;
                if (!std.mem.eql(u8, text, agent_unreachable_notice)) continue;
                surface.setPaneBanner(null);
            }
        }
    }
}

/// The give-up banner's exact text. One definition because `reportAgentUnreachable`
/// writes it and `clearAgentUnreachableNotice` identifies it by comparing against
/// it — two spellings would leave a stale notice on a recovered pane forever.
pub const agent_unreachable_notice =
    "**Session helper unreachable** — this pane's shell is frozen. " ++
    "Ghoztty could not reach the background agent that owns it. " ++
    "Close and reopen the pane, or restart Ghoztty to recover.";

/// One tick of the settle window: sample the link, ask the pure policy what it
/// means, and act. GUI thread.
pub fn tickAgentSettleWatch(self: *App) void {
    const deadline = self.agent_settle_deadline_ms orelse return;
    var remaining = deadline - std.time.milliTimestamp();

    // No shared connection at all ⇒ a racing re-dial (or teardown) already
    // replaced what we were watching.
    const state = self.local_agent.linkState() orelse {
        self.endAgentSettleWatch();
        log.info("local-agent link watch ended: no shared connection to judge", .{});
        return;
    };

    // T1473: a link whose agent PROCESS has exited cannot heal, so the settle
    // window has nothing left to wait for. Decide on this tick rather than
    // spend up to 5s in which every new window opens without persistence.
    if (remaining > 0 and agent_recovery.settleWaived(
        state,
        self.local_agent.sharedPid(),
        self.local_agent.sharedAgentAlive(),
    )) {
        log.info(
            "local agent pid {d} has exited; skipping the remaining {d}ms of the settle window",
            .{ self.local_agent.sharedPid(), remaining },
        );
        remaining = 0;
    }

    // Only touch the filesystem on the deciding tick — the pid read is the one
    // expensive part of the policy's inputs.
    const live_pid: ?i64 = if (agent_recovery.isDown(state) and remaining <= 0)
        self.local_agent.liveAgentPid()
    else
        null;

    const verdict = agent_recovery.evaluate(
        state,
        true, // linkState() is by definition the CURRENT shared connection
        remaining,
        self.local_agent.sharedPid(),
        live_pid,
    );

    switch (verdict) {
        .keep_watching => return,
        .link_recovered => {
            self.endAgentSettleWatch();
            log.warn(
                "shared local-agent link recovered on its own (state={s}); no in-place recovery needed",
                .{@tagName(state)},
            );
        },
        .owner_replaced => {
            self.endAgentSettleWatch();
            log.info("shared local-agent link dropped but a new connection is already in place", .{});
        },
        .agent_restarted => |d| {
            self.endAgentSettleWatch();
            log.warn(
                "local agent is gone (was pid {d}, now {?d}); recovering local windows in place",
                .{ d.previous_pid, d.current_pid },
            );
            self.beginAgentRefresh();
            _ = self.recoverLocalAgentInPlace();
            self.endAgentRefresh();
        },
        .transport_down => |d| {
            self.endAgentSettleWatch();
            log.warn(
                "local-agent transport failed but agent pid {d} is still alive; recovering local windows in place",
                .{d.pid},
            );
            self.beginAgentRefresh();
            _ = self.recoverLocalAgentInPlace();
            self.endAgentRefresh();
        },
    }
}

/// Rebuild every local-agent-backed window's split topology onto a FRESH
/// connection, without relaunching the app (T145, Mac `03f0f1f30`).
///
/// The shape is deliberately the launch-restore path, not a parallel one: we
/// capture the live topology into the same manifest structs `syncSessionLayout`
/// writes, re-dial, and then rebuild each window's tabs from that capture using
/// the same per-leaf ATTACH override, presentation restore and IPC re-register
/// the restore walk uses — so split ratios, tab colors, hero ratios, pinned
/// titles, IPC pane names and pane ids all come back through code that is
/// already exercised by every restore test, and a bug fixed in one place is
/// fixed in both.
///
/// Since T399 it rebuilds only the leaves that rode the dropped connection.
/// Viewer panes stay exactly where they are, alive, because they never rode it
/// (`rebuildTabInPlace`).
///
/// What it does NOT do is close anything. The departing surfaces are released
/// by `SplitTree.deinit`, which tears them down with their DEFAULT intent —
/// DETACH, keep-alive — because nothing on this path calls
/// `setSessionCloseIntent(true)`. That is the invariant `agent_recovery
/// .sessionSpared` states and the whole lesson of Mac `e65cfa4d5`: the leaves
/// leave because we replaced the tree, and their sessions are the very ones the
/// new leaves just re-ATTACHed.
/// Returns the number of windows rebuilt, or null when recovery could not run
/// at all (already recovering, capture failed, or no agent could be reached).
/// Every one of those used to be a bare `return` — and the bare
/// `reconnectForRecovery() orelse return` on the confirmed-upgrade path is
/// precisely what made T229's field failure invisible twice over. A caller that
/// promised the user their panes would come back needs to know whether they
/// did.
pub fn recoverLocalAgentInPlace(self: *App) ?usize {
    if (self.agent_recovering) {
        log.warn("in-place recovery: skipped, a recovery is already running", .{});
        return null;
    }
    self.agent_recovering = true;
    defer self.agent_recovering = false;
    // T4670: a launch restore may be under us, its claims on these very panes.
    const claims_were = self.restore_claims.pause();
    defer self.restore_claims.unpause(claims_were);

    // Before the capture, never after (T723): the rebuild restores each leaf's
    // banner FROM the capture (`restoreLeafPresentation`), so a give-up notice
    // still on a pane at capture time would be re-applied to the fresh pane that
    // just came back — a "your shell is frozen" banner over a working shell.
    self.clearAgentUnreachableNotice();

    const gpa = self.core_app.alloc;
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    // Capture BEFORE re-dialing: the live tree is the source of truth, and the
    // debounced manifest on disk may be up to a full debounce stale.
    var pending = false;
    const captured = self.captureSessionLayout(arena, &pending, null, .fresh) catch |err| {
        log.warn("in-place recovery: layout capture failed err={}", .{err});
        return null;
    };

    // Re-dial BEFORE rebuilding, and note the ordering is load-bearing:
    // retiring the old connection shuts it down, so when the departing surfaces
    // are freed below their DETACH teardown fails fast instead of blocking the
    // GUI thread on a pipe nobody is reading.
    // THE line T229 is about. This was `orelse return` — the one exit in the
    // whole chain that said nothing at all, on the path where the app has just
    // TERMINATED the agent every pane was riding. When it fired, every surface
    // was left pointing at a retired connection with no record anywhere that it
    // had happened.
    const conn = self.local_agent.reconnectForRecovery() orelse {
        log.err(
            "in-place recovery ABORTED: no local agent could be re-dialed; " ++
                "{d} window(s) are left on the retired connection",
            .{captured.windows.len},
        );
        // …and that used to be the end of it (T723). The abort is terminal on
        // its own: the settle watch is already closed, and the link cannot
        // produce a second DOWN edge to re-open one — `reconnecting` only
        // leaves for `dead` on a DETACHED frame, which a wedged or killed agent
        // never sends. So a wedge that outlasts the re-dial, or an agent that
        // dies right after one, left every pane frozen until the app was
        // relaunched. Arm a bounded, backed-off retry instead.
        self.armAgentRecoveryRetry();
        return null;
    };

    // A re-dial that worked ends the retry story, whichever path got us here:
    // the schedule resets so a LATER, unrelated agent death gets a full budget
    // rather than inheriting a spent one.
    self.cancelAgentRecoveryRetry();

    // A respawned agent materializes its recorded sessions from disk as
    // relaunchable tombstones, so ATTACH is still the right verb — the shared
    // termio path turns a tombstone into a RELAUNCH with the
    // `--- session restarted ---` divider (T89g). Probing which ids it knows
    // keeps a session it has genuinely lost from blocking the rebuild: that
    // leaf re-opens fresh instead.
    var roster: ?remote_connection.OwnedSessions = conn.requestSessions(
        restore_probe_timeout_ns,
    ) catch |err| blk: {
        log.warn("in-place recovery: liveness probe failed err={} (treating as unknown)", .{err});
        break :blk null;
    };
    defer if (roster) |*s| s.deinit();

    var attach_set: ?std.StringHashMap(void) = if (roster) |*s| set: {
        var m = std.StringHashMap(void).init(gpa);
        for (s.sessions) |sess| {
            if (sess.alive or sess.relaunchable) m.put(sess.id, {}) catch {};
        }
        break :set m;
    } else null;
    defer if (attach_set) |*m| m.deinit();
    const attach_ptr: ?*const std.StringHashMap(void) = if (attach_set) |*m| m else null;

    // Match captured windows to live ones BY IDENTITY (T343). This used to be a
    // positional join that replayed `captureSessionLayout`'s skip rule by hand,
    // because at the time there was no id worth keying on; T338's `layout_uuid`
    // is one, so the two walks no longer have to agree step for step. A window
    // whose uuid is absent from the capture is simply left alone — which is both
    // what the old skip rule meant and the right answer for a window that was
    // born, or that closed, while `reconnectForRecovery` blocked above.
    const live_keys = arena.alloc([]const u8, self.windows.items.len) catch |err| {
        log.warn("in-place recovery: pairing allocation failed err={}", .{err});
        return null;
    };
    for (self.windows.items, 0..) |win, i| live_keys[i] = win.layoutUuid();
    const pairing = session_layout.pairWindows(arena, captured.windows, live_keys) catch |err| {
        log.warn("in-place recovery: pairing failed err={}", .{err});
        return null;
    };

    var rebuilt: usize = 0;
    for (self.windows.items, pairing) |win, matched| {
        const ci = matched orelse continue;
        // A window that was never agent-backed (persistence unresolved at its
        // creation, so its panes are plain exec children) has nothing to
        // re-attach and must not have its shells replaced. The capture does not
        // filter these out, so this one is ours to check.
        if (win.local_agent_conn == null) continue;

        _ = self.rebuildWindowInPlace(arena, win, captured.windows[ci], .local(conn), attach_ptr) catch |err| {
            log.warn("in-place recovery: window '{s}' failed err={}", .{ captured.windows[ci].id, err });
            continue;
        };
        rebuilt += 1;
    }

    log.info("in-place recovery: rebuilt {d} window(s) on the new agent connection", .{rebuilt});
    if (rebuilt > 0) self.markLayoutDirty();
    return rebuilt;
}

/// Replace one live window's tab trees with fresh surfaces ATTACHed over `tr`.
/// The window itself — its HWND, position, tab count and selection — is kept;
/// only the surfaces inside it are rebuilt, which is what makes this "in place".
///
/// Two callers, one walk: the LOCAL-agent crash recovery above (`tr.local_agent`,
/// a fresh shared connection) and the CROSS-MACHINE reconnect swap (T366,
/// `RemoteReconnect`, a freshly dialed per-window transport the caller has
/// already installed on the window). Returns the number of terminal leaves that
/// came back, which is what tells the remote swap whether it attached anything
/// at all — a swap that attached nothing must not retire the old transport.
pub fn rebuildWindowInPlace(
    self: *App,
    arena: Allocator,
    window: *Window,
    captured: session_layout.Window,
    tr: RestoreTransport,
    attach: ?*const std.StringHashMap(void),
) !usize {
    if (captured.tabs.len == 0) return error.CorruptLayout;
    const active_tab = window.active_tab;

    // The window's own connection pointer must move to the new connection
    // BEFORE any surface is built: later tabs/splits read it, and leaving it on
    // the retired connection would quietly make every future pane in this
    // window unrecoverable. The cross-machine caller does the same for
    // `remote_dialed` (its own field) before it gets here.
    if (tr.local_agent) window.local_agent_conn = tr.conn;

    // Match captured tabs to live ones BY IDENTITY (T1048) — the same move
    // T343 made one level up, for the same reason. This used to be
    // `captured.tabs[ti]` for live tab `ti`, which held only while the tab list
    // had not moved since the capture; the capture is followed by a re-dial
    // that can block for seconds, so a tab closed (or opened, or dragged) in
    // that gap shifted every later tab into its neighbour's tree.
    // `rebuildTabInPlace`'s shape check could not catch it: two single-pane
    // tabs have the same shape. A live tab the capture has no entry for is left
    // alone, which is the conservative answer for a tab born after the capture.
    const live_tab_keys = try arena.alloc([]const u8, window.tab_count);
    for (0..window.tab_count) |ti| live_tab_keys[ti] = window.tabUuid(ti);
    const tab_pairing = try session_layout.pairTabs(arena, captured.tabs, live_tab_keys);

    // T3177 (Mac dd77885aa): every blade stays a blade through a recovery.
    // The stack state names panes by surface, and the rebuild swaps every
    // terminal for a fresh one, so each tab's collapses and focus history are
    // carried across it by leaf position and taken back once every tab is
    // whole - the launch restore's own move (`restoreStacks`).
    const kept = try arena.alloc(?session_layout.PaneStack, window.tab_count);
    @memset(kept, null);
    var attached: usize = 0;
    for (0..window.tab_count) |ti| {
        const ci = tab_pairing[ti] orelse continue;
        attached += self.rebuildTabInPlace(arena, window, ti, captured.tabs[ci], tr, attach, &kept[ti]) catch |err| {
            log.warn("in-place recovery: tab {d} failed err={}", .{ ti, err });
            continue;
        };
    }
    if (window.tab_count > 0) adoptStacks(window, kept, @min(active_tab, window.tab_count - 1));

    // Fresh surfaces start visible, so every rebuilt BACKGROUND tab would paint
    // over the active one. Hide them before re-selecting the tab that was
    // frontmost, which shows its own panes and lays them out.
    for (0..window.tab_count) |ti| {
        if (ti != active_tab) window.setTabSurfacesVisible(ti, false);
    }
    if (active_tab < window.tab_count) window.selectTabIndex(active_tab);
    window.layoutSplits();
    return attached;
}

/// Rebuild ONE tab in place, re-binding only what the dropped link actually
/// invalidated. Returns how many terminal leaves came back on `tr`.
///
/// The surgical path swaps each TERMINAL leaf for a fresh surface ATTACHed over
/// `tr`, in the slot it already occupies, and touches nothing else: the tree
/// keeps its shape, its ratios and its zoom, and every VIEWER pane keeps its
/// WebView2 host, its page, its scroll position and its in-page state (T399).
/// A viewer rides no agent session, so a link that dropped cannot have
/// invalidated it — tearing one down was churn charged to the user for an event
/// that never touched their pane.
///
/// That walk is licensed by a correspondence check, not by hope:
/// `captureSessionLayout` writes the manifest node array as a 1:1 copy of the
/// live `SplitTree` node array, and while the two still agree node-for-node in
/// shape, every live pane has a slot to be rebuilt in. WHICH captured leaf goes
/// in which slot is the pane id's call, not the index's (T1071). A tab whose
/// tree changed shape between the capture and the rebuild falls back to
/// replacing the whole root, which is correct for any tree at the cost of the
/// churn above.
pub fn rebuildTabInPlace(
    self: *App,
    arena: Allocator,
    window: *Window,
    tab_index: usize,
    tab: session_layout.Tab,
    tr: RestoreTransport,
    attach: ?*const std.StringHashMap(void),
    kept_stack: *?session_layout.PaneStack,
) !usize {
    if (tab.nodes.len == 0) return error.CorruptLayout;

    const captured_shapes = try capturedNodeShapes(arena, tab.nodes);
    const live_shapes = try liveNodeShapes(arena, &window.tab_trees[tab_index]);
    if (agent_recovery.shapesCorrespond(captured_shapes, live_shapes)) {
        // T3177: every leaf keeps its slot, so the tab's collapses as they
        // stand NOW (not as captured before the re-dial) carry across by
        // position.
        kept_stack.* = window.stackPersisted(arena, tab_index);
        return self.rebuildTabLeavesInPlace(arena, window, tab_index, tab, tr, attach);
    }
    // T3177: the root walk rebuilds the captured tree, which is what the
    // captured collapses name positions in.
    kept_stack.* = tab.pane_stack;

    log.warn(
        "in-place recovery: tab {d}'s tree no longer matches its capture " ++
            "({d} live node(s) vs {d} captured); replacing the whole root",
        .{ tab_index, live_shapes.len, captured_shapes.len },
    );
    // The root walk rebuilds the whole tab, so its terminal leaves are back by
    // construction — it counts them from the capture rather than instrumenting
    // the recursive walker, and reports them even on a partial failure (what the
    // caller needs is "does anything now ride the new transport"). A tab whose
    // leaves are all viewers is honestly zero.
    return try self.rebuildTabRootInPlace(window, tab_index, tab, tr, attach);
}

/// Swap ONLY this tab's terminal leaves, each in the slot it already holds.
/// Caller has already established that `tab.nodes` and the live tree have the
/// same SHAPE; which captured leaf belongs to which live pane is decided here,
/// by pane id (T1071), because a shape match says nothing about two leaves that
/// swapped places.
///
/// Never fails as a whole: a leaf that cannot be rebuilt is logged and left
/// frozen, because the panes that DID come back are worth more than an
/// all-or-nothing tab. Returns how many leaves actually came back.
pub fn rebuildTabLeavesInPlace(
    self: *App,
    arena: Allocator,
    window: *Window,
    tab_index: usize,
    tab: session_layout.Tab,
    tr: RestoreTransport,
    attach: ?*const std.StringHashMap(void),
) usize {
    // Pair live panes to captured leaves BY IDENTITY (T1071), the move T343 and
    // T1048 made for windows and tabs. This used to hand `tab.nodes[i]` to live
    // node `i`, licensed only by the shape check — and two leaves swapped in an
    // otherwise identical tree (ctrl+shift+arrow, a drag, a `+rearrange`) pass
    // it, so each pane came back re-ATTACHed to the other one's shell. A live
    // pane the capture has no entry for, and a captured leaf with no id, pair
    // with nothing: that pane is left as it is rather than rebuilt from a
    // neighbour.
    //
    // Both the pairing and the HANDLES are taken before anything is replaced:
    // each replacement re-allocates the node array (the tree is a persistent
    // structure) and frees the departing surface, whose `paneId()` slice goes
    // with it. The handles of the panes not yet replaced are what stay put.
    const live_nodes = window.tab_trees[tab_index].nodes;
    const live_keys = arena.alloc([]const u8, live_nodes.len) catch return 0;
    const live_panes = arena.alloc(?*PaneView, live_nodes.len) catch return 0;
    for (live_nodes, 0..) |n, i| switch (n) {
        .leaf => |pane| {
            live_keys[i] = pane.paneId();
            live_panes[i] = pane;
        },
        .split => {
            live_keys[i] = "";
            live_panes[i] = null;
        },
    };
    const pairing = session_layout.pairLeaves(arena, tab.nodes, live_keys) catch return 0;

    var attached: usize = 0;
    for (pairing, 0..) |paired, i| {
        const live = live_panes[i] orelse continue;
        const ci = paired orelse {
            if (!live.isViewer()) log.warn(
                "in-place recovery: tab {d} pane {s} has no captured leaf; leaving it as it is",
                .{ tab_index, live_keys[i] },
            );
            continue;
        };
        const lf = tab.nodes[ci].leaf orelse continue;
        if (!agent_recovery.rebuildsLeaf(if (lf.isViewer()) .viewer else .terminal)) continue;

        var ov = self.restoreAttachOverride(lf, tr, attach);
        defer ov.deinit();
        const fresh = window.replaceTabLeaf(tab_index, live, .{ .terminal = &ov.value }) catch |err| {
            log.warn(
                "in-place recovery: tab {d} leaf {d} failed err={}",
                .{ tab_index, ci, err },
            );
            continue;
        };

        // The two things a fresh surface does NOT inherit from the one it
        // replaced — the same pair `restoreBuildSubtree` puts back on the
        // launch-restore path. The IPC name went with the departing surface's
        // teardown (it forgets its own registry entry), and the title and
        // banner live nowhere but the manifest.
        // T1410: never the `+list` fallback (the pane's own id) as a name.
        if (session_layout.paneNameToRecord(lf.ipc_name, lf.pane_id)) |n|
            self.ipcRegister(n, .{ .pane = fresh }) catch |err|
                log.warn("in-place recovery: pane IPC register '{s}' failed err={}", .{ n, err });
        restoreLeafPresentation(fresh, lf);
        attached += 1;
    }
    return attached;
}

/// The fallback: build a fresh root surface for the tab, swap the whole tree,
/// then replay the recorded splits onto it via the shared restore walker. This
/// is what every tab used to get; it is now reserved for a tab whose live tree
/// no longer corresponds to the capture, where per-leaf replacement has no
/// meaningful slot to aim at.
///
/// Errors ONLY before the root has been replaced. Once it has, a failure in the
/// subtree walk is logged and the count returned anyway — because the count is
/// what tells the remote-reconnect swap whether anything now rides the NEW
/// transport (T366), and "the root moved but I reported nothing moved" is how
/// that caller would free a connection a live surface is holding.
pub fn rebuildTabRootInPlace(
    self: *App,
    window: *Window,
    tab_index: usize,
    tab: session_layout.Tab,
    tr: RestoreTransport,
    attach: ?*const std.StringHashMap(void),
) !usize {
    const first_leaf = restoreFirstLeaf(tab.nodes, 0) orelse return error.CorruptLayout;
    // Rebuild the root as the KIND it was. A viewer rides no agent connection,
    // so recovery has nothing to re-bind for it — but the tab still has to come
    // back holding a viewer, not a terminal wearing its slot (T90h).
    const root = blk: {
        var ov = self.restoreAttachOverride(first_leaf, tr, attach);
        defer ov.deinit();
        break :blk try window.replaceTabRoot(tab_index, if (first_leaf.isViewer())
            .{ .viewer = restoreViewerOpen(first_leaf) }
        else
            .{ .terminal = &ov.value });
    };

    // Everything below the root is the ordinary restore walk. `restoreTab`
    // would re-apply color/hero/title too, but those live on the WINDOW and
    // were never lost — only the surfaces were — so we replay just the splits.
    var stash: RestoredStash = .{};
    defer stash.deinit(self.core_app.alloc);
    window.holdStackRows();
    defer window.releaseStackRows();
    if (self.restoreBuildSubtree(window, tab.nodes, 0, root, tr, attach, &stash, 0)) {
        window.applyRecordedStash(tab_index, stash.entries.items);
        window.applyRecordedTabs(tab_index, stash.tabs.items);
    } else |err| log.warn("in-place recovery: tab {d} subtree replay failed err={}", .{ tab_index, err });

    var n: usize = 0;
    for (tab.nodes) |node| {
        const lf = node.leaf orelse continue;
        if (!lf.isViewer()) n += 1;
    }
    return n;
}

/// Project a captured manifest tab onto the shape vocabulary the correspondence
/// rule speaks (`agent_recovery.NodeShape`).
pub fn capturedNodeShapes(
    arena: Allocator,
    nodes: []const session_layout.Node,
) ![]agent_recovery.NodeShape {
    const out = try arena.alloc(agent_recovery.NodeShape, nodes.len);
    for (nodes, 0..) |n, i| {
        out[i] = if (n.leaf) |lf|
            (if (lf.isViewer())
                agent_recovery.NodeShape.viewer
            else
                agent_recovery.NodeShape.terminal)
        else
            .split;
    }
    return out;
}

/// The same projection for the LIVE tree the capture was taken from.
pub fn liveNodeShapes(
    arena: Allocator,
    tree: *const SplitTree(PaneView),
) ![]agent_recovery.NodeShape {
    const out = try arena.alloc(agent_recovery.NodeShape, tree.nodes.len);
    for (tree.nodes, 0..) |n, i| {
        out[i] = switch (n) {
            .leaf => |pane| if (pane.isViewer())
                agent_recovery.NodeShape.viewer
            else
                agent_recovery.NodeShape.terminal,
            .split => .split,
        };
    }
    return out;
}

/// Apply the restored outer placement: the recorded normal rect AND the
/// recorded maximized state, which are one fact and are therefore applied with
/// one call. Null frame with no maximized flag ⇒ the capture knew nothing;
/// leave the created position (config/cascade) as-is.
///
/// **The two halves cannot be applied separately** (T748). By the time this
/// runs the window has already been SHOWN — and shown maximized whenever the
/// T85 placement memory said the user's last window was, which for a user who
/// works maximized is every window on every launch. `SetWindowPos` then moves
/// and resizes that window WITHOUT clearing `WS_MAXIMIZE`: Windows still calls
/// it maximized (so the caption drops its resize border and the chrome lays
/// itself out for a maximized window) while it sits at a normal window's size
/// and position. That is the "maximized but no border, renders oddly" window
/// the report describes, and the following `ShowWindow(SW_MAXIMIZE)` could not
/// undo it — asking for a state the window is already in does nothing. The
/// mirror image is just as broken: a manifest window that was NOT maximized,
/// restored while the memory says maximized, was resized to its small rect with
/// the maximize style still set.
///
/// `SetWindowPlacement` is the one call that sets `rcNormalPosition` and the
/// show state together, so no intermediate state exists to be caught in.
pub fn applyRestoreFrame(
    window: *Window,
    frame: ?session_layout.Frame,
    /// The DPI `frame` was measured at (T1971); null for a manifest written
    /// before it was recorded, which is replayed unscaled.
    frame_dpi: ?u32,
    maximized: bool,
    /// Cross-machine (T336): clamp a frame authored on ANOTHER machine's
    /// monitors onto one of ours. Never for our own manifest — see
    /// `restore_frame.zig`.
    reanchor: bool,
) void {
    const hwnd = window.hwnd orelse return;
    // Nothing recorded at all (the capture's query failed): today's behavior is
    // to leave the window exactly as it was created, and a placement call here
    // would instead impose a state nobody measured.
    if (frame == null and !maximized) return;

    const placed_raw: ?session_layout.Frame = if (frame) |f| blk: {
        if (!reanchor) break :blk f;
        const r = reanchorFrame(.{ .x = f.x, .y = f.y, .w = f.w, .h = f.h });
        if (r.x != f.x or r.y != f.y or r.w != f.w or r.h != f.h) {
            log.info(
                "session-restore: frame {d},{d} {d}x{d} is off every monitor here, re-anchored to {d},{d} {d}x{d}",
                .{ f.x, f.y, f.w, f.h, r.x, r.y, r.w, r.h },
            );
        }
        break :blk .{ .x = r.x, .y = r.y, .w = r.w, .h = r.h };
    } else null;

    // T1971: the frame is physical pixels at `frame_dpi`; the monitor it lands
    // on may be at another scale (a Remote Desktop reconnect changes it), so
    // convert the size before anything is placed.
    const placed: ?session_layout.Frame = if (placed_raw) |f| blk: {
        const r = fitToLandingMonitor(.{ .x = f.x, .y = f.y, .w = f.w, .h = f.h }, frame_dpi);
        if (r.w != f.w or r.h != f.h) log.info(
            "session-restore: frame {d}x{d} measured at {?d} dpi lands at another scale, resized to {d},{d} {d}x{d}",
            .{ f.w, f.h, frame_dpi, r.x, r.y, r.w, r.h },
        );
        break :blk .{ .x = r.x, .y = r.y, .w = r.w, .h = r.h };
    } else null;

    log.debug("session-restore: placing window maximized={} frame={any} frame_dpi={?d}", .{ maximized, placed, frame_dpi });

    // Every placement below is EXACT: the size is already the one for the
    // monitor it lands on. A move that crosses onto a monitor at another scale
    // makes Windows send WM_DPICHANGED with a "suggested" rect that rescales
    // the window again - by the ratio of the monitor it was CREATED on, which
    // has nothing to do with the saved frame - so the window must keep the
    // rect it was given rather than take that suggestion.
    window.placing_exact_frame = true;
    defer window.placing_exact_frame = false;

    // The manifest is authoritative for THIS window: the placement memory only
    // ever supplied a default for a window nobody had a record of. Set before
    // the early return below, so a window still waiting for its first
    // ShowWindow maximizes (or does not) per the manifest.
    window.start_maximized = maximized;

    // Not shown yet — the created rect IS the normal rect and `start_maximized`
    // above drives the first ShowWindow. A plain move is enough here, and is
    // what must happen: a placement call would make the window visible before
    // its first pane is ready.
    if (w32.IsWindowVisible(hwnd) == 0) {
        if (placed) |f| _ = w32.SetWindowPos(
            hwnd,
            null,
            f.x,
            f.y,
            f.w,
            f.h,
            w32.SWP_NOZORDER | w32.SWP_NOACTIVATE,
        );
        return;
    }

    var wp: w32.WINDOWPLACEMENT = undefined;
    wp.length = @sizeOf(w32.WINDOWPLACEMENT);
    if (w32.GetWindowPlacement(hwnd, &wp) == 0) {
        // No placement to amend. Fall back to the two-step, ORDERED so it can
        // never leave the hybrid state above: un-maximize first, move second.
        if (w32.IsZoomed(hwnd) != 0) {
            // Already exactly where the manifest wants it; the geometry of a
            // maximized window belongs to Windows.
            if (maximized) return;
            _ = w32.ShowWindow(hwnd, w32.SW_RESTORE);
        }
        if (placed) |f| _ = w32.SetWindowPos(
            hwnd,
            null,
            f.x,
            f.y,
            f.w,
            f.h,
            w32.SWP_NOZORDER | w32.SWP_NOACTIVATE,
        );
        if (maximized) _ = w32.ShowWindow(hwnd, w32.SW_MAXIMIZE);
        return;
    }

    wp.flags = 0;
    wp.showCmd = switch (window_placement.show(maximized)) {
        .maximized => w32.SW_SHOWMAXIMIZED,
        .show_noactivate => @intCast(w32.SW_SHOWNOACTIVATE),
    };
    if (placed) |f| {
        const ws = window_placement.toWorkspace(
            .{ .x = f.x, .y = f.y, .w = f.w, .h = f.h },
            workspaceOrigin(),
        );
        wp.rcNormalPosition = .{
            .left = ws.x,
            .top = ws.y,
            .right = ws.x +| ws.w,
            .bottom = ws.y +| ws.h,
        };
    }
    _ = w32.SetWindowPlacement(hwnd, &wp);
}

/// The win32 half of `window_placement.fitToMonitor` (T1971): find the monitor
/// a frame lands on (the nearest one, so a frame just off every screen still
/// gets a scale), its CURRENT scale and its work area, and fit. Any query that
/// fails hands the pure rule a zero, which it reads as "leave that part out".
pub fn fitToLandingMonitor(frame: restore_frame.Rect, saved_dpi: ?u32) restore_frame.Rect {
    if (saved_dpi == null) return frame;
    var rc: w32.RECT = .{
        .left = frame.x,
        .top = frame.y,
        .right = frame.x +| frame.w,
        .bottom = frame.y +| frame.h,
    };
    const mon = w32.MonitorFromRect(&rc, w32.MONITOR_DEFAULTTONEAREST) orelse return frame;
    var dpi_x: u32 = 0;
    var dpi_y: u32 = 0;
    if (w32.GetDpiForMonitor(mon, w32.MDT_EFFECTIVE_DPI, &dpi_x, &dpi_y) != 0) dpi_x = 0;
    var work: restore_frame.Rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 };
    var mi: w32.MONITORINFO = undefined;
    mi.cbSize = @sizeOf(w32.MONITORINFO);
    if (w32.GetMonitorInfoW(mon, &mi) != 0) work = .{
        .x = mi.rcWork.left,
        .y = mi.rcWork.top,
        .w = mi.rcWork.right - mi.rcWork.left,
        .h = mi.rcWork.bottom - mi.rcWork.top,
    };
    return window_placement.fitToMonitor(frame, saved_dpi, dpi_x, work);
}

/// The win32 half of `restore_frame.reanchor`: ask the OS the two questions the
/// pure rule needs — does this rectangle touch any monitor, and what is the
/// primary's work area — and clamp.
///
/// `MonitorFromRect(MONITOR_DEFAULTTONULL)` IS the intersection query (it
/// returns null when the rect touches nothing), so there is no monitor
/// enumeration here and no chance of the two answers disagreeing. A failure to
/// read the primary's work area leaves the frame alone: replaying a recorded
/// position beats inventing one from nothing.
pub fn reanchorFrame(frame: restore_frame.Rect) restore_frame.Rect {
    var rc: w32.RECT = .{
        .left = frame.x,
        .top = frame.y,
        .right = frame.x +| frame.w,
        .bottom = frame.y +| frame.h,
    };
    if (w32.MonitorFromRect(&rc, w32.MONITOR_DEFAULTTONULL) != null) return frame;

    const primary = w32.MonitorFromPoint(.{ .x = 0, .y = 0 }, w32.MONITOR_DEFAULTTOPRIMARY) orelse
        return frame;
    var mi: w32.MONITORINFO = undefined;
    mi.cbSize = @sizeOf(w32.MONITORINFO);
    if (w32.GetMonitorInfoW(primary, &mi) == 0) return frame;

    const work: restore_frame.Rect = .{
        .x = mi.rcWork.left,
        .y = mi.rcWork.top,
        .w = mi.rcWork.right - mi.rcWork.left,
        .h = mi.rcWork.bottom - mi.rcWork.top,
    };
    // `MonitorFromRect` already answered the visibility question, so only the
    // clamp half of the rule runs here.
    return restore_frame.centerOn(frame, work);
}
