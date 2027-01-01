//! The app's deferred-restore plane (T3452, a T1776 child): what happens
//! after the launch restore pass when some windows could not be rebuilt yet -
//! the deferred-restore decision, the restore-retry timer and its tick, the
//! restore placeholder window, pulling the agent's layouts and the local
//! manifest, and the predicates that say which recorded windows are
//! attachable, dead or held by a live viewer. The pass itself is
//! `app_restore.zig`. Moved verbatim out of `App.zig`; every function is
//! aliased back under App.zig's "Split modules" banner, so call sites read
//! `self.f(x)` exactly as before.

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

const Allocator = App.Allocator;
const RESTORE_RETRY_TIMER_ID = App.RESTORE_RETRY_TIMER_ID;
const log = App.log;
const restore_probe_timeout_ns = App.restore_probe_timeout_ns;

test "restoreWindowHeldByLiveViewer distinguishes a stolen window from a gone one (T851)" {
    const alloc = std.testing.allocator;
    var held = std.StringHashMap(void).init(alloc);
    defer held.deinit();
    try held.put("held-1", {});

    const held_nodes = [_]session_layout.Node{.{ .leaf = .{ .session_id = "held-1" } }};
    const gone_nodes = [_]session_layout.Node{.{ .leaf = .{ .session_id = "gone-1" } }};
    const viewer_nodes = [_]session_layout.Node{
        .{ .leaf = .{ .kind = "viewer", .viewer_location = "https://example.com/" } },
    };
    const held_tabs = [_]session_layout.Tab{.{ .nodes = &held_nodes, .active = true }};
    const gone_tabs = [_]session_layout.Tab{.{ .nodes = &gone_nodes, .active = true }};
    const viewer_tabs = [_]session_layout.Tab{.{ .nodes = &viewer_nodes, .active = true }};

    const held_win: session_layout.Window = .{ .id = "w-held", .tabs = &held_tabs };
    const gone_win: session_layout.Window = .{ .id = "w-gone", .tabs = &gone_tabs };
    const viewer_win: session_layout.Window = .{ .id = "w-view", .tabs = &viewer_tabs };

    try std.testing.expect(restoreWindowHeldByLiveViewer(held_win, &held));
    try std.testing.expect(!restoreWindowHeldByLiveViewer(gone_win, &held));
    // A viewer leaf owns no session, so it can never be held by anyone.
    try std.testing.expect(!restoreWindowHeldByLiveViewer(viewer_win, &held));
    // No probe (agentless, or the probe never landed) ⇒ nothing is held, which
    // must not turn into "everything is held" and stall the settle loop.
    try std.testing.expect(!restoreWindowHeldByLiveViewer(held_win, null));

    // The settle loop's condition is scoped to the windows THIS restore would
    // replay: a held window anywhere in the set arms the wait, a set with none
    // does not (so an unrelated instance never slows a launch down).
    const wins = [_]session_layout.Window{ gone_win, held_win };
    try std.testing.expect(anyRestoreWindowHeld(&wins, &held));
    const clean = [_]session_layout.Window{ gone_win, viewer_win };
    try std.testing.expect(!anyRestoreWindowHeld(&clean, &held));
    try std.testing.expect(!anyRestoreWindowHeld(&wins, null));
}

test "restoreWindowHasAttachableLeaf keeps viewer-bearing windows with no agent (T398)" {
    // The agentless roster: nothing is attachable, and that is KNOWN.
    var empty = std.StringHashMap(void).init(std.testing.allocator);
    defer empty.deinit();

    const viewer_only = [_]session_layout.Node{
        .{ .leaf = .{ .kind = "viewer", .viewer_location = "https://example.com/" } },
    };
    const mixed = [_]session_layout.Node{
        .{ .split = .{ .layout = "horizontal", .ratio = 0.5, .left = 1, .right = 2 } },
        .{ .leaf = .{ .session_id = "gone-1" } },
        .{ .leaf = .{ .kind = "viewer", .viewer_location = "https://example.com/" } },
    };
    const terminal_only = [_]session_layout.Node{
        .{ .leaf = .{ .session_id = "gone-1" } },
    };

    // The tab arrays must live in THIS frame. A helper that built one from a
    // runtime `nodes` slice and returned `.{ .tabs = &local }` handed back a
    // pointer into its own frame; Debug left that memory intact and ReleaseSafe
    // reused it, which is how this test segfaulted 10 runs out of 10 (T477).
    const viewer_tabs = [_]session_layout.Tab{.{ .nodes = &viewer_only, .active = true }};
    const mixed_tabs = [_]session_layout.Tab{.{ .nodes = &mixed, .active = true }};
    const terminal_tabs = [_]session_layout.Tab{.{ .nodes = &terminal_only, .active = true }};

    const viewer_win: session_layout.Window = .{ .id = "w1", .tabs = &viewer_tabs };
    const mixed_win: session_layout.Window = .{ .id = "w1", .tabs = &mixed_tabs };
    const terminal_win: session_layout.Window = .{ .id = "w1", .tabs = &terminal_tabs };

    // The bug: both of these were dropped before restore ever reached them,
    // because the connection resolve above bailed first.
    try std.testing.expect(restoreWindowHasAttachableLeaf(viewer_win, &empty));
    try std.testing.expect(restoreWindowHasAttachableLeaf(mixed_win, &empty));
    // Still dropped, and must be: every leaf in it is a session that is gone.
    try std.testing.expect(!restoreWindowHasAttachableLeaf(terminal_win, &empty));
    // An UNKNOWN roster (probe failed) is the other tri-state arm and still
    // attempts everything — the agentless set must not be spelled `null`.
    try std.testing.expect(restoreWindowHasAttachableLeaf(terminal_win, null));
}

/// Stop carrying `win` (T1163): it is on screen now, so the live capture
/// records it.
pub fn uncarryWindow(self: *App, win: session_layout.Window) void {
    const kv = self.carried_layout_windows.fetchRemove(session_layout.windowKey(win)) orelse return;
    self.core_app.alloc.free(kv.key);
}

/// Decide, at the end of the LAUNCH pass, whether the restore is finished or
/// only waiting on the agent (T976, T1002). `windows` is the pass's union set,
/// for the name reservation; `adjudicated` is its `positively_adjudicated`.
pub fn armDeferredRestore(
    self: *App,
    windows: []const session_layout.Window,
    adjudicated: bool,
) void {
    const pending = self.carried_layout_windows.count();
    // T976: "for the next launch" is the LAST resort, not the first. When the
    // reason those windows are still here is an agent that had not come up
    // within `spawn_deadline_ms` — not an adjudication that their sessions are
    // gone — the restore is unfinished rather than decided, so arm the deferred
    // pass and finish it when the agent arrives. T1002: the same holds with
    // nothing carried at all, when the agent was never asked what IT holds.
    if (!restore_retry.shouldArm(pending, adjudicated, self.restore_agent_unasked)) {
        if (pending > 0) log.info(
            "session-restore: keeping {d} unrestored manifest window(s) for the next launch",
            .{pending},
        );
        return;
    }
    log.info(
        "session-restore: {d} window(s) still need the local agent{s}; " ++
            "retrying for up to {d}s before deferring them to the next launch",
        .{
            pending,
            if (self.restore_agent_unasked) " and its own layouts are unread" else "",
            restore_retry.budgetMs() / 1000,
        },
    );
    // Hold their `window-N` names against the blank startup window this launch
    // is about to open (T121's counter, from the other side). The counter
    // restarts at zero every run and only ever moves FORWARD, so a startup
    // window that mints `window-1` first makes the carried `window-1`
    // unreachable when the deferred pass finally rebuilds it: the incumbent
    // wins the registration, and every `--target=window-1` a script was written
    // against lands on a blank terminal instead. Reserving now costs nothing
    // and keeps each name for its owner. (A window only the agent knows cannot
    // be reserved for: its name is in the store nobody could read yet.)
    for (windows) |w| {
        const name = w.ipc_name orelse continue;
        if (self.carried_layout_windows.contains(session_layout.windowKey(w)))
            self.ipcReserveWindowName(name);
    }
    self.armRestoreRetry();
}

/// The DEFERRED pass's window set (T976, T1002), appended to `out`: every
/// window of `union_set` whose key an earlier pass carried, plus — when the
/// launch never reached the agent — every window only the agent holds that is
/// not already on this instance's screen (`session_layout.shownHere`). `out`
/// borrows from `union_set`. GUI thread.
pub fn collectDeferredWindows(
    self: *App,
    union_set: session_layout.Reconciled,
    carried: []const []const u8,
    out: *std.ArrayList(session_layout.Window),
) void {
    const gpa = self.core_app.alloc;
    for (union_set.windows) |win| {
        if (!containsKey(carried, session_layout.windowKey(win))) continue;
        out.append(gpa, win) catch continue;
    }
    if (!self.restore_agent_unasked) return;

    var live: LiveSets = .{};
    defer live.deinit(gpa);
    self.collectLiveSets(&live);
    const live_keys = &live.keys;
    const live_sessions = &live.sessions;

    var late: usize = 0;
    var shown: usize = 0;
    for (union_set.adoptedWindows()) |win| {
        if (containsKey(carried, session_layout.windowKey(win))) continue;
        if (session_layout.shownHere(win, live_keys, live_sessions)) {
            shown += 1;
            continue;
        }
        out.append(gpa, win) catch continue;
        late += 1;
    }
    log.info(
        "session-restore: the agent holds {d} window(s) the launch could not ask about " ++
            "({d} already on screen here, left alone)",
        .{ late, shown },
    );
}

/// What this instance has on screen right now: every window's layout key and
/// every session a live pane shows. Keys borrow each Window's `layout_uuid` and
/// ids borrow each pane's termio; both outlive the restore pass that reads them.
pub const LiveSets = struct {
    keys: std.StringHashMapUnmanaged(void) = .empty,
    sessions: std.StringHashMapUnmanaged(void) = .empty,

    pub fn deinit(self: *LiveSets, gpa: Allocator) void {
        self.keys.deinit(gpa);
        self.sessions.deinit(gpa);
    }
};

/// Fill `out` from the live windows. GUI thread.
pub fn collectLiveSets(self: *App, out: *LiveSets) void {
    const gpa = self.core_app.alloc;
    for (self.windows.items) |w| {
        out.keys.put(gpa, w.layoutUuid(), {}) catch {};
        for (0..w.tab_count) |t| {
            var it = w.tab_trees[t].iterator();
            while (it.next()) |entry| {
                const surface = entry.view.surface() orelse continue;
                if (!surface.core_surface_ready) continue;
                const sid = surface.core_surface.remoteSessionId() orelse continue;
                out.sessions.put(gpa, sid, {}) catch {};
            }
        }
    }
}

/// The LAUNCH pass's window set when this process already shows a window
/// (T2842): every offered window except the ones that ARE ours - a launch
/// command's window, read back from the agent's store or the manifest after
/// its own layout sync mirrored it there. `out` borrows from `windows`.
pub fn collectNotShownHere(
    self: *App,
    windows: []const session_layout.Window,
    out: *std.ArrayList(session_layout.Window),
) void {
    const gpa = self.core_app.alloc;
    var live: LiveSets = .{};
    defer live.deinit(gpa);
    self.collectLiveSets(&live);
    const kept = session_layout.appendNotShownHere(gpa, windows, &live.keys, &live.sessions, out) catch |err| {
        log.warn("session-restore: own-window filter failed err={}; restoring the full set", .{err});
        out.clearRetainingCapacity();
        out.appendSlice(gpa, windows) catch {};
        return;
    };
    if (kept != windows.len) log.info(
        "session-restore: {d} offered window(s) are already on screen here (the launch command's own); left alone",
        .{windows.len - kept},
    );
}

/// Whether `key` is one of `keys`. Linear on purpose: the deferred restore's
/// filter is the handful of windows one launch could not rebuild, and a hash
/// map for four strings costs more than it saves.
pub fn containsKey(keys: []const []const u8, key: []const u8) bool {
    for (keys) |k| {
        if (std.mem.eql(u8, k, key)) return true;
    }
    return false;
}

/// Arm the next deferred-restore retry, or give up and say so (T976). GUI
/// thread.
pub fn armRestoreRetry(self: *App) void {
    const hwnd = self.msg_hwnd orelse return;
    const delay = restore_retry.retryDelayMs(self.restore_retry_attempts) orelse {
        self.reportRestoreDeferred();
        self.cancelRestoreRetry();
        return;
    };
    self.restore_retry_armed = true;
    _ = w32.SetTimer(hwnd, RESTORE_RETRY_TIMER_ID, delay, null);
}

/// Disarm the deferred restore. GUI thread. Does NOT touch
/// `carried_layout_windows`: whatever is still in it is carried to the next
/// launch, which is the pre-T976 behaviour and the correct floor.
pub fn cancelRestoreRetry(self: *App) void {
    self.restore_retry_armed = false;
    if (self.msg_hwnd) |hwnd| _ = w32.KillTimer(hwnd, RESTORE_RETRY_TIMER_ID);
}

/// The give-up line. Says the same thing the launch used to say immediately,
/// now with the wait behind it so a reader can tell "the agent never came up"
/// from "we never waited".
pub fn reportRestoreDeferred(self: *App) void {
    const n = self.carried_layout_windows.count();
    if (n == 0) return;
    log.warn(
        "session-restore: no local agent after {d}s; keeping {d} unrestored " ++
            "manifest window(s) for the next launch",
        .{ restore_retry.budgetMs() / 1000, n },
    );
}

/// Whether the shared link's agent has exited with windows still on it.
fn deadLinkHasWindows(self: *App) bool {
    const shared = self.local_agent.shared orelse return false;
    if (self.local_agent.sharedAgentAlive()) return false;
    for (self.windows.items) |win| {
        if (win.local_agent_conn == shared.conn) return true;
    }
    return false;
}

/// One deferred-restore tick (T976): has the local agent come up? If it has,
/// finish the launch restore for the windows that were waiting on it; if not,
/// wait again until the schedule runs out. GUI thread.
///
/// The timer is one-shot per attempt (killed here before anything else), so a
/// slow dial can never queue a second tick behind itself.
pub fn tickRestoreRetry(self: *App) void {
    self.restore_retry_armed = false;
    if (self.msg_hwnd) |hwnd| _ = w32.KillTimer(hwnd, RESTORE_RETRY_TIMER_ID);

    // FIND-only: the launch already issued the spawn, so this asks whether the
    // agent has finished binding its pipe. It costs nothing while none has.
    // T4670: not while open windows still ride a link whose agent is gone.
    // Those are recovery's to rebuild, and it has to be the one to replace the
    // link; its retry is running, and the next tick finds what it brought back.
    const agent_up = !deadLinkHasWindows(self) and self.local_agent.adoptIfUp() != null;

    switch (restore_retry.evaluate(
        self.carried_layout_windows.count(),
        self.restore_agent_unasked,
        agent_up,
        self.restore_retry_attempts,
    )) {
        .stand_down => {
            self.restore_placeholder_window = null;
            self.restore_agent_unasked = false;
            self.cancelRestoreRetry();
            return;
        },
        .exhausted => {
            // The stand-in window is now simply the user's terminal.
            self.restore_placeholder_window = null;
            self.restore_agent_unasked = false;
            self.reportRestoreDeferred();
            self.cancelRestoreRetry();
            return;
        },
        .retry => {
            self.restore_retry_attempts += 1;
            self.armRestoreRetry();
            return;
        },
        .restore => {},
    }
    self.restore_retry_attempts += 1;

    const gpa = self.core_app.alloc;
    log.info(
        "session-restore: the local agent came up after the launch; completing " ++
            "the restore of {d} carried window(s){s}",
        .{
            self.carried_layout_windows.count(),
            if (self.restore_agent_unasked) " and reading its own layouts" else "",
        },
    );

    // Snapshot the carried keys, because the pass below empties the map and
    // re-fills it with whatever it still cannot build — and because iterating
    // the very map it mutates would be a use-after-free waiting to happen. The
    // pass owns the clear, not this function: it does it only once it is past
    // the early returns that would otherwise drop the keys having learned
    // nothing.
    var keys: std.ArrayList([]const u8) = .empty;
    defer {
        for (keys.items) |k| gpa.free(k);
        keys.deinit(gpa);
    }
    var it = self.carried_layout_windows.iterator();
    while (it.next()) |entry| {
        const dup = gpa.dupe(u8, entry.key_ptr.*) catch continue;
        keys.append(gpa, dup) catch {
            gpa.free(dup);
            continue;
        };
    }
    if (keys.items.len == 0 and !self.restore_agent_unasked) {
        self.restore_placeholder_window = null;
        self.cancelRestoreRetry();
        return;
    }

    self.restore_unfinished.waiting = false;
    const restored = self.restorePass(keys.items);
    // Asked now, whatever the answer was: the pass runs once (see below).
    self.restore_agent_unasked = false;
    // T4670: this pass lost the agent too, and what is left was never judged.
    // The same schedule goes on, and ends where it would have.
    const again = self.restore_unfinished.waiting and self.carried_layout_windows.count() > 0;
    if (restored or !again) self.retireRestorePlaceholder(restored);

    // The manifest must learn what just happened either way: a rebuilt window
    // has to be captured (it is live now, and the carried entry that stood in
    // for it is gone), and a window this pass positively dropped has to stop
    // being carried.
    self.markLayoutDirty();

    if (again) {
        log.info("session-restore: the local agent went away again; {d} window(s) still to restore", .{
            self.carried_layout_windows.count(),
        });
        self.armRestoreRetry();
        return;
    }

    if (!restored) log.info(
        "session-restore: the deferred pass rebuilt no window; the agent knows " ++
            "none of their sessions",
        .{},
    );

    // The deferred pass runs ONCE to an answer. Its job was to finish the restore when the
    // agent arrived, and it has; anything it left behind was adjudicated by an
    // agent that ANSWERED — held by another running instance, or a window that
    // failed to build — and re-running the whole pass against the same healthy
    // agent would reach the same verdict fifteen more times. Those entries go
    // to the next launch, exactly as they did before T976.
    if (self.carried_layout_windows.count() > 0) log.info(
        "session-restore: {d} window(s) the agent could not give back; keeping " ++
            "them for the next launch",
        .{self.carried_layout_windows.count()},
    );
    self.cancelRestoreRetry();
}

/// The deferred startup window's grace period ended (T2162): open the blank
/// window now if nothing else did, then show the startup diagnostics `run`
/// held back, over whichever window is first. GUI thread.
pub fn finishDeferredStartup(self: *App) void {
    if (!self.startup_fallback_armed) return;
    self.startup_fallback_armed = false;
    if (startup_window_rule.fallbackNeeded(self.windows.items.len)) {
        log.info("initial-window=false: no window was requested; opening the startup window", .{});
        _ = self.createWindow(.{}) catch |err| {
            log.err("deferred startup window failed: {}", .{err});
        };
    }
    const owner: ?*Window = if (self.windows.items.len > 0) self.windows.items[0] else null;
    if (owner) |w| self.showConfigErrorsIfAny(&self.config, w);
    self.showStartupWarningsIfAny(owner);
}

/// Close the launch's stand-in window once the deferred restore has rebuilt the
/// real ones, if it is still exactly as the launch left it (T1003). Either way
/// the window stops being a stand-in here: the deferred pass runs once, so
/// whatever this decides is final. GUI thread.
pub fn retireRestorePlaceholder(self: *App, restored: bool) void {
    const window = self.restore_placeholder_window orelse return;
    self.restore_placeholder_window = null;

    const facts = self.restorePlaceholderFacts(window);
    if (!restore_placeholder.shouldClose(restored, facts)) {
        if (restored) log.info(
            "session-restore: keeping the launch's blank window (in use: tabs={d} panes={d} viewer={} input={})",
            .{ facts.tabs, facts.panes, facts.viewer, facts.input_seen },
        );
        return;
    }
    log.info("session-restore: closing the launch's untouched blank window; the restored windows replace it", .{});
    // T1772: the stand-in minted its name before the late restore could read
    // the names it would bring back, so a restored window that wanted that
    // name was given a fresh one. Note the name now - `window` is freed by the
    // close - and hand it to that window once the stand-in has let it go.
    // A real close, not a discard: the pane has a shell (and, with an agent,
    // a session) behind it, and both must end with the window. Not the
    // user's close, so nothing to undo (T1874).
    window.closeNow();
    self.reclaimWantedWindowNames();
}

/// Hand every window the adopted name it was refused, wherever that name is
/// free now (T1772). It cascades: the late restore's `window-1`, refused by the
/// stand-in, minted `window-2` and so pushed the restored `window-2` on to
/// `window-3`; once the stand-in closes, the first reclaim frees `window-2`
/// for the second. Each pass either moves a window or stops, and a move
/// clears that window's want, so it ends within one pass per window.
pub fn reclaimWantedWindowNames(self: *App) void {
    var passes: usize = 0;
    while (passes <= self.windows.items.len) : (passes += 1) {
        var moved = false;
        for (self.windows.items) |w| {
            if (w.ipc_name_wanted == null) continue;
            if (w.reclaimWantedIpcName()) moved = true;
        }
        if (!moved) return;
    }
}

/// Read what `restore_placeholder.shouldClose` needs about `window`.
pub fn restorePlaceholderFacts(self: *App, window: *Window) restore_placeholder.Facts {
    var facts: restore_placeholder.Facts = .{
        .alive = self.hasWindow(window) and !window.closing,
        .tabs = 0,
        .panes = 0,
        .viewer = false,
        .initialized = false,
        .input_seen = false,
    };
    if (!facts.alive) return facts;
    facts.tabs = window.tab_count;
    if (window.tab_count != 1) return facts;
    var it = window.tab_trees[0].iterator();
    while (it.next()) |entry| {
        facts.panes += 1;
        if (entry.view.isViewer()) {
            facts.viewer = true;
            continue;
        }
        const surface = entry.view.surface() orelse continue;
        if (!surface.core_surface_initialized) continue;
        facts.initialized = true;
        if (surface.core_surface.io.input_written.load(.monotonic)) facts.input_seen = true;
    }
    return facts;
}

/// Load the app-local session-layout manifest, or null when there isn't a usable
/// one (no `%LOCALAPPDATA%`, no file — a first start or persistence was off —
/// or an unreadable/corrupt one). Every arm is non-fatal by design: since T194
/// the manifest is one of two restore sources, so its absence costs the caller
/// the local half and nothing more.
pub fn loadLocalManifest(gpa: Allocator) ?session_layout.Parsed {
    const path = session_layout.layoutPath(gpa) orelse return null;
    defer gpa.free(path);
    return session_layout.load(gpa, path) catch |err| {
        log.warn("session-restore: manifest load failed err={}", .{err});
        return null;
    };
}

/// Pull the layout blobs the LOCAL agent holds (`GET_LAYOUTS`, T334), decoded
/// into replayable windows. Null on any transport or decode failure — the caller
/// then restores from the local manifest alone, which is exactly what it did
/// before T194, rather than losing the launch to a bad round trip.
pub fn pullAgentLayouts(self: *App, conn: *remote_connection.Connection) ?layout_blobs.Decoded {
    const gpa = self.core_app.alloc;
    const payload = conn.requestLayouts(restore_probe_timeout_ns) catch |err| {
        log.warn("session-restore: GET_LAYOUTS failed err={}", .{err});
        return null;
    };
    defer gpa.free(payload);
    const decoded = layout_blobs.decodeLayouts(gpa, payload) catch |err| {
        log.warn("session-restore: layouts payload unreadable err={}", .{err});
        return null;
    };
    if (decoded.skipped > 0) {
        log.warn("session-restore: {d} agent blob(s) skipped as unreadable", .{decoded.skipped});
    }
    return decoded;
}

/// Whether the window has at least one leaf we will ATTACH or re-open — i.e. not
/// EVERY session-backed leaf is positively gone. A window with no attachable
/// leaf (all its recorded sessions are gone from the roster) is not restored
/// as an ordinary window: `deadWindowDisposition` decides whether it is
/// carried, forgotten, or rebuilt with fresh shells (T1978). A relaunchable
/// tombstone counts as attachable (it RELAUNCHes), so a window of tombstones is
/// kept (T89g).
///
/// With no agent at all (T398) `attach` is the EMPTY set, so this reads exactly
/// as it does against an agent that knows none of the recorded sessions: the
/// viewer arm below keeps a viewer-bearing window, and a terminal-only window
/// is dropped. That equivalence is the point — "no agent" and "agent has
/// forgotten every session" are the same fact about every terminal leaf.
pub fn restoreWindowHasAttachableLeaf(
    win: session_layout.Window,
    attach: ?*const std.StringHashMap(void),
) bool {
    for (win.tabs) |tab| {
        for (tab.nodes) |node| {
            const leaf = node.leaf orelse continue;
            // A VIEWER leaf always restores: it owns no agent session, so
            // nothing about it can be "gone from the roster". This is what
            // keeps a mixed tree from being dropped wholesale when every
            // terminal in it died — and what lets an all-viewer window come
            // back at all (T90h).
            if (leaf.isViewer()) return true;
            const sid = leaf.session_id orelse {
                // A leaf with no session id re-opens fresh — a reason to keep
                // the window (its layout is intact) even if nothing attaches.
                return true;
            };
            // Attachable (alive or relaunchable tombstone), or roster unknown
            // (probe failed) ⇒ attachable.
            if (attach) |a| {
                if (a.contains(sid)) return true;
            } else return true;
        }
    }
    // No leaves at all, or every session-backed leaf positively gone.
    return false;
}

/// What launch restore does with a window that has no attachable leaf.
pub const DeadWindowDisposition = enum {
    /// Keep its manifest entry for a later pass; build nothing now.
    carry,
    /// Drop it: nothing says it was on screen when the app went away.
    forget,
    /// Build it with a fresh shell in every pane (T1978).
    rebuild_fresh,
};

/// The T1978 rule, pure so every lane can test it. A window another instance
/// is showing, or one whose sessions were never positively adjudicated (no
/// agent, failed probe), is carried - nothing is known about it yet. Past that,
/// the LOCAL manifest is rewritten from the live windows, so a window in it was
/// open when the app went away: the user expects it back, and a fresh shell in
/// each pane is what a gone session already gets inside a restored window. A
/// window only the AGENT's store remembers carries no such evidence (it may be
/// one the user closed long ago), so it is still forgotten, as on Mac.
pub fn deadWindowDisposition(
    held: bool,
    positively_adjudicated: bool,
    from_local_manifest: bool,
) DeadWindowDisposition {
    if (held or !positively_adjudicated) return .carry;
    return if (from_local_manifest) .rebuild_fresh else .forget;
}

/// Whether `windows` holds a window with `win`'s key.
pub fn windowListHasKey(windows: []const session_layout.Window, win: session_layout.Window) bool {
    const key = session_layout.windowKey(win);
    for (windows) |w| {
        if (std.mem.eql(u8, session_layout.windowKey(w), key)) return true;
    }
    return false;
}

test "deadWindowDisposition: a dead window from the local manifest is rebuilt, an agent-only one is forgotten (T1978)" {
    // Positively adjudicated, not held: local rebuilds, agent-only forgets.
    try std.testing.expectEqual(DeadWindowDisposition.rebuild_fresh, deadWindowDisposition(false, true, true));
    try std.testing.expectEqual(DeadWindowDisposition.forget, deadWindowDisposition(false, true, false));
    // Held by another instance: carried whatever its origin.
    try std.testing.expectEqual(DeadWindowDisposition.carry, deadWindowDisposition(true, true, true));
    try std.testing.expectEqual(DeadWindowDisposition.carry, deadWindowDisposition(true, true, false));
    // No agent / failed probe: carried, never rebuilt as a wall of fresh shells (T398).
    try std.testing.expectEqual(DeadWindowDisposition.carry, deadWindowDisposition(false, false, true));
    try std.testing.expectEqual(DeadWindowDisposition.carry, deadWindowDisposition(false, false, false));
}

/// Whether any leaf of this window names a session a LIVE viewer holds (T851).
/// The window is somebody else's screen right now: restoring it here would not
/// copy it, it would take it, and the app that has it would keep drawing the
/// last picture it received. Null/empty `held` ⇒ false, which is every launch
/// with no second instance running.
pub fn restoreWindowHeldByLiveViewer(
    win: session_layout.Window,
    held: ?*const std.StringHashMap(void),
) bool {
    const h = held orelse return false;
    for (win.tabs) |tab| {
        for (tab.nodes) |node| {
            const leaf = node.leaf orelse continue;
            if (leaf.isViewer()) continue;
            const sid = leaf.session_id orelse continue;
            if (h.contains(sid)) return true;
        }
    }
    return false;
}

/// Whether ANY window we are about to restore is held by a live viewer — the
/// settle loop's condition (T851). It is deliberately scoped to the windows
/// this restore would replay rather than to the roster at large: a live
/// instance holding sessions that appear in no window of ours is not a reason
/// to make this launch wait.
pub fn anyRestoreWindowHeld(
    windows: []const session_layout.Window,
    held: ?*const std.StringHashMap(void),
) bool {
    for (windows) |win| {
        if (restoreWindowHeldByLiveViewer(win, held)) return true;
    }
    return false;
}
