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
const RestoreLink = @import("app_restore_link.zig").RestoreLink;

const Allocator = App.Allocator;
const AttachProbe = App.AttachProbe;
const LiveSets = App.LiveSets;
const PACED_RESTORE_TIMER_ID = App.PACED_RESTORE_TIMER_ID;
const anyRestoreWindowHeld = App.anyRestoreWindowHeld;
const collectAttachedLeaves = App.collectAttachedLeaves;
const containsKey = App.containsKey;
const countUnattachedLive = App.countUnattachedLive;
const deadWindowDisposition = App.deadWindowDisposition;
const loadLocalManifest = App.loadLocalManifest;
const log = App.log;
const logPaneRestoreVerdicts = App.logPaneRestoreVerdicts;
const restoreWindowHasAttachableLeaf = App.restoreWindowHasAttachableLeaf;
const restoreWindowHeldByLiveViewer = App.restoreWindowHeldByLiveViewer;
const restore_attach_settle_budget_ns = App.restore_attach_settle_budget_ns;
const restore_attach_settle_interval_ns = App.restore_attach_settle_interval_ns;
const windowListHasKey = App.windowListHasKey;

/// Which transport a rebuild's panes ride, and what the rebuilt window owns of
/// it. Threaded through the restore helpers as ONE value so a caller cannot set
/// the connection and forget the ownership that goes with it — the two are the
/// same decision (T336).
///
/// **win32 windows each own their transport.** `openDialedWindow` stores the
/// dial on the window and `Window.deinit` tears it down, so a shared connection
/// would die with whichever rebuilt window the user closed first and leave the
/// rest attached to a corpse. Mac can hand every rebuilt window ONE
/// `RemoteConnection` (`SessionLayoutRestore.swift:659-675`) because a
/// connection there is refcounted and owned by nobody in particular; here the
/// rule is one dial per window, stated rather than inherited.
pub const RestoreTransport = struct {
    /// The connection each restored leaf ATTACHes over, or NULL when this
    /// launch has no agent at all (T398). A viewer leaf rides no connection in
    /// either case — re-opening its recorded location IS its restore (T90h) —
    /// so a null here does not cancel the restore; it means every TERMINAL leaf
    /// in the window opens as a plain local ConPTY pane, which is what a pane
    /// opened while the agent is down would be anyway.
    conn: ?*remote_connection.Connection,
    /// true ⇒ this box's own agent (the launch-time and local Restore All
    /// paths). false ⇒ a CROSS-MACHINE dial, which also stops `createWindow`
    /// from handing the window a local agent it must not use.
    local_agent: bool = true,
    /// Non-null ⇒ the window being built TAKES OWNERSHIP of this dial. Set for
    /// exactly one window; a second window needs its own dial.
    dialed: ?Window.RemoteDialed = null,
    /// Recorded on the window so T68's "New Window" re-dials the same machine.
    /// Strings borrowed for the call; `setRemoteMachine` dupes them.
    machine: ?Window.RemoteMachine = null,
    /// Re-clamp the recorded frame onto a visible LOCAL monitor. Cross-machine
    /// only: a frame from our own manifest describes monitors we still have,
    /// and moving it would be the app second-guessing the user (see
    /// `restore_frame.zig`).
    reanchor: bool = false,

    /// What a window built over this transport records as its own (T4671),
    /// whatever kind of pane it starts with. A launch with no agent resolves as
    /// any fresh window does.
    pub fn sessionLink(self: RestoreTransport) @import("session_link.zig").SessionLink {
        if (!self.local_agent) return .other_machine;
        return if (self.conn) |c| .{ .local = c } else .resolve;
    }

    pub fn local(conn: *remote_connection.Connection) RestoreTransport {
        return .{ .conn = conn };
    }

    /// The transport for a launch with NO local agent (T398): nothing to ATTACH
    /// to, so terminal leaves open fresh local panes and viewer leaves restore
    /// normally. Only the launch-time path builds one — the chooser's Restore
    /// All starts from a connection by definition.
    pub fn agentless() RestoreTransport {
        return .{ .conn = null };
    }
};

/// Launch-time session re-attach (T89f2, the RESTORE half of T89f). Rebuilds
/// every restorable window/tab/split, each leaf ATTACHing to the agent session
/// the `ghoztty-agent` kept alive across this app's quit/crash/upgrade (same
/// PID, gap-filled scrollback).
///
/// TWO sources, unioned (T194, Mac's `20e505aaf`): the app-local session-layout
/// manifest T89f1 wrote, AND the layout blobs the agent itself holds. The second
/// is what makes a CRASH survivable — the manifest can regress to nothing (a
/// relaunch that rebuilt no windows then overwrote it) while the agent still
/// holds a blob for every window whose PTYs are alive, and the windows were
/// simply lost. `session_layout.reconcile` states the merge rule; the recovered
/// entries are ADOPTED back into the manifest at the end so the next launch
/// needs no round trip.
///
/// Returns TRUE iff at least one window was restored, in which case the caller
/// (`run`) SUPPRESSES the default blank startup window. Any failure — persistence
/// off, neither source holding anything, an all-dead layout — returns false so
/// the normal single blank window opens instead. Best-effort by design; a
/// partial failure restores the windows it can and skips the rest.
///
/// NO AGENT is a degraded restore, not a failure (T398). Terminal leaves cannot
/// ATTACH without one, so they count as gone and their windows drop out under
/// the never-all-dead rule below — but a VIEWER leaf never needed a connection,
/// so a window holding one comes back with its viewers at their recorded
/// locations and any terminal beside them as a fresh local ConPTY pane. This
/// used to bail before it reached them, dropping a whole viewer-only window for
/// a reason that applied to none of its panes. The windows it still drops are
/// not ERASED either (T590): without a positive adjudication (agent answered,
/// probe landed) their manifest entries are carried forward through this run's
/// rewrites (`carried_layout_windows` → `mergeCarried`), so a launch that
/// restores nothing no longer overwrites the recorded layout with its one
/// blank window — the next launch, agent back, restores them.
///
/// Liveness is TRI-STATE (design pin): a window is dropped ONLY when every one
/// of its session-backed leaves is POSITIVELY gone (the agent answered and none
/// of its ids are present in the roster). If the probe itself failed (agent
/// reachable enough to dial but `LIST_SESSIONS` timed out) liveness is UNKNOWN
/// and we still attempt ATTACH — never drop on transport failure.
///
/// A leaf is ATTACHABLE when its session is alive (same-PID re-attach,
/// gap-filled scrollback) OR a relaunchable TOMBSTONE (T89g): the agent
/// restarted (reboot / agent upgrade) and materialized the session from disk as
/// dead-but-relaunchable. ATTACHing a tombstone lets the shared termio path
/// (`termio/Remote.zig`) apply `session-relaunch` (T230): `restore`, the default,
/// opens a fresh shell in the recorded cwd with a notice naming the command and
/// runs NOTHING; `rerun` respawns in-place with a `--- session restarted ---`
/// divider + ring-snapshot scrollback; `prompt` leaves a press-any-key pane).
/// A leaf whose session is
/// genuinely gone / has no id re-opens a FRESH agent-backed pane (the tree shape
/// and the window are preserved), which is friendlier than a permanently-exited
/// pane and keeps every restored pane persistable.
pub fn restoreSessionLayout(self: *App) bool {
    return self.restorePass(null);
}

/// One restore pass. `only` is null for the LAUNCH pass (every window the two
/// sources offer) and a set of window keys for the DEFERRED pass (T976) — the
/// windows an earlier pass carried forward because the local agent was not
/// dialable yet, and nothing else.
///
/// The filter is what keeps the deferred pass from being a second launch: by
/// the time it runs, this process has its own windows in the manifest (the
/// blank startup window, anything the user opened since), and rebuilding those
/// would duplicate what is already on screen. Every other rule below — the
/// never-all-dead drop, the attach-flag settle, the positive-adjudication
/// gate — is re-applied verbatim, so a window that became held, or whose
/// sessions died while we waited, is adjudicated on what is true NOW.
pub fn restorePass(self: *App, only: ?[]const []const u8) bool {
    if (!self.config.@"session-persistence") return false;
    const gpa = self.core_app.alloc;
    const deferred = only != null;

    // A TEST SEAM (T620), earning its place the way T657's probe override does.
    // The state this forces — a launch where NEITHER restore source yields a
    // window (manifest gone or empty, GET_LAYOUTS faulted) while the agent
    // still holds live sessions — is a real production shape, and it is the
    // ONLY shape that leaves an orphaned live session for the chooser to
    // resume. An acceptance script cannot build it any other way: the manifest
    // and the agent's layout store are shared across pipe-suffix instances and
    // T194's adoption has no attached-elsewhere filter, so any helper instance
    // that launches into the fixture adopts the other instance's window and
    // steals its session. Unset (every real launch) leaves the code below
    // byte-identical.
    if (std.process.getEnvVarOwned(gpa, "GHOZTTY_RESTORE_SKIP")) |v| {
        defer gpa.free(v);
        if (v.len > 0 and !std.mem.eql(u8, v, "0")) {
            log.warn("session-restore: skipped entirely by GHOZTTY_RESTORE_SKIP", .{});
            return false;
        }
    } else |_| {}

    // The app-local manifest. An ABSENT or EMPTY file is no longer the end of
    // the story (T194): after a CRASH it can have regressed to nothing — a
    // relaunch that rebuilt no windows then overwrote it with the one blank
    // window it did open — while the ever-running agent still holds a blob for
    // every window whose PTYs are alive. So this is one of TWO sources, and a
    // missing one is an empty set, not a bail-out.
    var parsed = loadLocalManifest(gpa);
    defer if (parsed) |*p| p.deinit();
    const local_windows: []const session_layout.Window =
        if (parsed) |p| p.value.windows else &.{};

    // Resolve (find-or-spawn) the local agent. A cold reboot spawns the agent
    // fresh; it re-materializes the sessions from disk as relaunchable
    // tombstones, so the probe below finds them attachable and each leaf applies
    // `session-relaunch` (T89g/T230 — by default a fresh shell plus a notice,
    // never a re-run). Only sessions the agent truly no longer knows re-open
    // fresh.
    //
    // A MISSING agent (unspawnable binary, a dial that will not come up) is no
    // longer the end of the restore (T398). It does end every ATTACH — those
    // shells are genuinely gone — but a VIEWER pane rides no agent at all
    // (T90h: re-opening its recorded location IS its restore), so a window
    // holding one is restorable with no connection whatsoever. Everything below
    // therefore treats the connection as optional and the roster as EMPTY: the
    // never-all-dead rule then drops exactly the windows whose every leaf is a
    // gone session (as it does today when the agent answers and knows none of
    // them), and keeps the rest.
    //
    // T188: from here to the end of the restore, every stretch that blocks the
    // GUI thread pumps IPC around itself. The dial below is the longest one by
    // far (measured 10.7 s against an agent suspended across the relaunch) and
    // pumps from inside its own poll loop as well — see `LocalAgent.findOrSpawn`.
    gui_pump.pump();
    const conn: ?*remote_connection.Connection = self.local_agent.sharedConnection();
    gui_pump.pump();
    if (conn == null) log.info(
        "session-restore: no local agent; restoring only windows that need none",
        .{},
    );
    if (!deferred) self.restore_agent_unasked = conn == null;

    // T194: ALWAYS ask the agent what it holds, even with a healthy manifest —
    // that is the whole point, since the case worth recovering is exactly the
    // one where the local file cannot tell us about it. A pull failure is not
    // fatal: it degrades to the manifest-only behaviour this had before. With
    // no agent there is nobody to ask, which is the same empty set.
    const recovered = if (conn) |c| self.pullAgentLayouts(c) else null;
    defer if (recovered) |d| d.deinit();
    gui_pump.pump();
    const agent_windows: []const session_layout.Window =
        if (recovered) |d| d.windows else &.{};

    const union_set = session_layout.reconcile(gpa, local_windows, agent_windows) catch |err| {
        log.warn("session-restore: reconcile failed err={}", .{err});
        return false;
    };
    defer gpa.free(union_set.windows);
    if (union_set.windows.len == 0) {
        // T1002: an empty union is not a finished restore when the agent was
        // never asked — the crash that emptied the manifest is exactly the case
        // whose windows exist only in the agent's store.
        if (!deferred) self.armDeferredRestore(union_set.windows, false);
        return false;
    }
    if (union_set.adopted > 0) {
        log.info(
            "session-restore: recovered {d} crash-orphaned window(s) from the agent " ++
                "({d} in the local manifest)",
            .{ union_set.adopted, local_windows.len },
        );
    }

    // What this pass will try to build. The launch pass offers everything; the
    // deferred pass narrows to what an earlier pass left unfinished (T976) plus,
    // when the launch never reached the agent, the windows only the agent holds
    // that are not already on screen here (T1002). Narrowing HERE, before the
    // probe, also keeps the attach-flag settle below from waiting on our own
    // live panes: every window this process shows reads as held.
    var deferred_set: std.ArrayList(session_layout.Window) = .empty;
    defer deferred_set.deinit(gpa);
    const pass_windows: []const session_layout.Window = if (only) |keys| blk: {
        self.collectDeferredWindows(union_set, keys, &deferred_set);
        break :blk deferred_set.items;
    } else if (self.windows.items.len > 0) blk: {
        // T2842: the launch pass is NOT always first any more. A launch command
        // (T406) opens its window before this runs, and the pumps above let that
        // window's layout sync mirror it into the agent's store - so the pull
        // reads our own window back as a "crash orphan". Rebuilding it put a
        // second window on screen with the SAME pane id and a fresh shell
        // (2026-11-08: every `--target=<id>` then answered "ambiguous"). Same
        // filter the deferred pass applies, for the same reason.
        self.collectNotShownHere(union_set.windows, &deferred_set);
        break :blk deferred_set.items;
    } else union_set.windows;

    // Probe the roster. A null set ⇒ the probe failed (UNKNOWN — attempt every
    // leaf); a present set holds every session we can ATTACH: alive (same-PID
    // re-attach) OR a relaunchable tombstone (RELAUNCH per policy).
    // Genuinely-exited/unknown ids are absent → their leaves re-open fresh.
    var link: RestoreLink = .{
        .conn = conn,
        .probe = if (conn) |c|
            AttachProbe.take(gpa, c, .skip_live_holders)
        else
            AttachProbe.agentless(gpa),
    };
    defer link.probe.deinit();
    gui_pump.pump();

    // T851, the SETTLE. `.skip_live_holders` leaves out every session the agent
    // says is attached, and at launch there are exactly two reasons a session
    // reads attached: another app instance really is holding it (do not steal
    // it), or the app that WAS holding it just died and the agent has not
    // noticed the broken pipe yet (attach anyway — this is crash recovery, the
    // reason launch restore exists). Only the clock tells them apart, so wait
    // for the flag to settle instead of guessing: a dead holder's flag clears
    // as soon as the agent's reader errors out (measured well under a second on
    // this box), a live holder's never does. The wait is bounded, it is paid
    // only while a window we would actually restore is held, and the fallback
    // when the budget runs out is the safe one — treat it as live, leave the
    // window alone, and carry it to the next launch.
    if (conn) |c| {
        var waited: u64 = 0;
        while (anyRestoreWindowHeld(pass_windows, link.probe.heldSet()) and
            waited < restore_attach_settle_budget_ns)
        {
            std.Thread.sleep(restore_attach_settle_interval_ns);
            waited += restore_attach_settle_interval_ns;
            gui_pump.pump();
            var next = AttachProbe.take(gpa, c, .skip_live_holders);
            // T4670: the agent went away under the wait. Keep what the last
            // roster said about holders; the loop below settles the link.
            if (next.roster == null) {
                next.deinit();
                break;
            }
            link.probe.deinit();
            link.probe = next;
            gui_pump.pump();
        }
        if (waited > 0) log.info(
            "session-restore: waited {d}ms for attach flags to settle; {s}",
            .{
                waited / std.time.ns_per_ms,
                if (anyRestoreWindowHeld(pass_windows, link.probe.heldSet()))
                    "a running instance still holds them"
                else
                    "they cleared (the holder was gone)",
            },
        );
    }

    // T4670: after the settle, which must not wait on these.
    self.restore_unfinished.apply(&link.probe);

    // T411: track which agent sessions the restored panes actually attach to,
    // so the launch can say — in the same breath as "restored N window(s)" —
    // whether the agent is holding LIVE sessions nothing re-attached. Keys
    // borrow from the manifest/blob arenas freed at function exit.
    var attached_ids = std.StringHashMap(void).init(gpa);
    defer attached_ids.deinit();
    var attached_panes: usize = 0;

    // T976: the deferred pass re-decides the carried set from scratch, so it
    // hands the map back empty and the loop below re-fills it with whatever it
    // still cannot build. This happens HERE — past every early return — on
    // purpose: a pass that bails before the loop (no manifest, a failed
    // reconcile, persistence turned off underneath us) has learned nothing
    // about those windows, and clearing them any earlier would let the next
    // manifest rewrite erase entries the launch deliberately preserved. The
    // filter slice is the CALLER's copy of the keys, so emptying the map does
    // not disturb it.
    if (deferred) self.clearCarriedLayouts();

    // T1684: one pane per session, for the whole pass — the union set can offer
    // the same session under two window keys, and replaying both would take the
    // shell from the pane that just got it.
    self.beginRestoreClaims();
    // A paced restore (T1163) keeps the claims for the windows it has still
    // to build; `finishPacedRestore` ends them.
    defer if (self.paced_restore == null) self.endRestoreClaims();

    // T1163 (D102): the last-focused window first. An allocation failure
    // costs the order, never the restore.
    const order_buf: ?[]usize = gpa.alloc(usize, pass_windows.len) catch null;
    defer if (order_buf) |b| gpa.free(b);
    if (order_buf) |ob| orderRestoreWindows(gpa, pass_windows, ob);

    // The launch pass builds its first window here and hands every later one
    // to the pacer, which shows them one at a time behind it. The deferred
    // pass stays one burst: it is finishing a restore, not starting one.
    var paced: std.ArrayList(session_layout.Window) = .empty;
    defer paced.deinit(gpa);
    var lead: ?*Window = null;

    var restored: usize = 0;
    for (0..pass_windows.len) |pos| {
        const win = pass_windows[if (order_buf) |ob| ob[pos] else pos];
        // T188: a window boundary is the natural yield point — nothing of this
        // one is half-built, and each window costs an ATTACH per pane. A caller
        // that lands mid-restore sees the windows built so far, which is a
        // truthful partial answer; before this it saw no answer at all.
        if (pos == 0 and !deferred) self.restoreYieldStall();
        gui_pump.pump();
        // T4670: what the yield served may have replaced the agent. Settle that
        // before anything below reads the roster.
        link.ensure(self);
        const attach_ptr = link.probe.attachSet();
        // Carrying keeps a MANIFEST entry alive through the next rewrite, so it
        // only means anything for a window the manifest holds. A window the
        // deferred pass found only in the agent's store (T1002) has no entry to
        // keep, and carrying its key would only make the "could not give back"
        // count report windows the next launch finds in the agent anyway.
        const carryable = if (only) |keys|
            containsKey(keys, session_layout.windowKey(win))
        else
            true;
        if (link.blocks(win)) {
            if (carryable) self.carryUnrestoredWindow(win);
            link.left_any = true;
            continue;
        }
        if (!restoreWindowHasAttachableLeaf(win, attach_ptr)) {
            // T851: two drops that look identical here and mean opposite
            // things. "Every session is gone" is an adjudication and the
            // window may be forgotten; "a running instance is showing this
            // window" is not — the window is alive on somebody's screen, so it
            // is carried forward rather than erased by this launch's first
            // manifest rewrite.
            const held = restoreWindowHeldByLiveViewer(win, link.probe.heldSet());
            if (held) log.info(
                "session-restore: '{s}' is open in another running instance; leaving it there",
                .{win.id},
            );
            // T590: a drop only FORGETS a window when it is a positive
            // adjudication - the agent answered AND the roster landed, so its
            // every session is known gone. Otherwise the drop says nothing
            // about the sessions, and the manifest entry is carried through the
            // coming rewrites instead of being erased by the blank startup
            // window's first sync (Mac: "agent unreachable; keeping N manifest
            // entries for next launch").
            switch (deadWindowDisposition(held, link.adjudicated(), windowListHasKey(local_windows, win))) {
                .carry => {
                    if (carryable) self.carryUnrestoredWindow(win);
                    continue;
                },
                .forget => continue,
                // T1978: the window was open when the app went away and the
                // agent has lost every session in it. Bring the window back
                // anyway - its frame, tabs and splits - with each pane opening a
                // fresh shell where it was, rather than handing the user one
                // default window in place of their whole layout.
                .rebuild_fresh => log.info(
                    "session-restore: every session of '{s}' is gone; rebuilding the window with fresh shells",
                    .{win.id},
                ),
            }
        }
        if (!deferred and restored > 0) {
            if (paced.append(gpa, win)) |_| continue else |_| {}
        }
        // T3187: in single-window mode the first window built loads the one
        // window and is on show (the front sorts first); every later one is
        // a workspace parked behind it, never a switch away from it.
        const built = self.restoreWindowShown(win, link.transport(), attach_ptr, self.restoreParksBehindShown()) catch |err| {
            log.warn("session-restore: window '{s}' failed err={}", .{ win.id, err });
            if (err == error.StaleLocalAgentConnection) link.left_any = true;
            // A build failure is never an adjudication: keep the entry so the
            // next launch can try again (Mac keeps entries on any non-dead
            // failure too).
            if (carryable) self.carryUnrestoredWindow(win);
            continue;
        };
        if (lead == null) lead = built;
        restored += 1;
        collectAttachedLeaves(win, attach_ptr, &attached_ids, &attached_panes);
        logPaneRestoreVerdicts(win, attach_ptr, if (link.probe.roster) |r| r.sessions else null);
    }
    if (!deferred) self.armDeferredRestore(union_set.windows, link.adjudicated() and !link.left_any);

    // T1163: the rest follow one at a time - or, when they cannot be paced
    // (no live agent to attach them over later, the deferred pass waiting on
    // one, the copy failing), right now, exactly as before.
    if (paced.items.len > 0) {
        const pace_ok = link.conn != null and
            restore_pacing.shouldPace(paced.items.len, self.restore_retry_armed) and
            self.startPacedRestore(paced.items, &link.probe, link.conn.?, lead, restored, attached_panes);
        if (pace_ok) {
            log.info(
                "session-restore: restored the last-focused window '{s}'; {d} more follow one every {d}ms",
                .{ if (lead) |w| (w.ipc_name orelse "?") else "?", paced.items.len, self.pacedIntervalMs() },
            );
            if (union_set.adopted > 0) self.markLayoutDirty();
            return true;
        }
        const left_before = link.left_any;
        for (paced.items) |win| {
            gui_pump.pump();
            link.ensure(self);
            const attach_ptr = link.probe.attachSet();
            // The roster may be newer than the one that queued this window, so
            // both reasons to leave it alone are asked again (T4670).
            const held = !restoreWindowHasAttachableLeaf(win, attach_ptr) and
                restoreWindowHeldByLiveViewer(win, link.probe.heldSet());
            if (held or link.blocks(win)) {
                if (!held) link.left_any = true;
                self.carryUnrestoredWindow(win);
                continue;
            }
            _ = self.restoreWindowShown(win, link.transport(), attach_ptr, self.restoreParksBehindShown()) catch |err| {
                log.warn("session-restore: window '{s}' failed err={}", .{ win.id, err });
                if (err == error.StaleLocalAgentConnection) link.left_any = true;
                self.carryUnrestoredWindow(win);
                continue;
            };
            restored += 1;
            collectAttachedLeaves(win, attach_ptr, &attached_ids, &attached_panes);
            logPaneRestoreVerdicts(win, attach_ptr, if (link.probe.roster) |r| r.sessions else null);
        }
        if (link.left_any and !left_before) self.armDeferredRestore(union_set.windows, false);
    }
    // Before the return: a pass that built nothing is still unfinished.
    if (link.left_any or link.conn == null) self.restore_unfinished.note(gpa, &link.probe);
    if (restored == 0) return false;
    log.info("session-restore: restored {d} window(s)", .{restored});

    // T411: the gap report. An unattached LIVE session is a real shell holding
    // a session slot that no window shows; `pinned` (correctly) exempts it from
    // the idle-TTL reaper, so without this line it is invisible unless the user
    // opens the chooser roster and counts. The zero case logs too — a counter
    // that only appears when nonzero cannot be told from one that never ran.
    if (conn == null) {
        // Not "unknown": with no agent there is no roster to be behind on, and
        // every restored terminal pane is a fresh local shell by construction.
        log.info(
            "session-restore: attached 0 pane(s); no local agent, so every restored terminal pane is a fresh local shell",
            .{},
        );
    } else if (link.probe.roster) |roster| {
        const unattached = countUnattachedLive(roster.sessions, &attached_ids);
        if (unattached > 0) {
            log.warn(
                "session-restore: attached {d} pane(s); {d} live agent session(s) unattached",
                .{ attached_panes, unattached },
            );
        } else {
            log.info(
                "session-restore: attached {d} pane(s); 0 live agent session(s) unattached",
                .{attached_panes},
            );
        }
    } else {
        log.info(
            "session-restore: attached {d} pane(s); unattached live session count unknown (probe failed)",
            .{attached_panes},
        );
    }

    // ADOPT (Mac's `SessionLayoutManifest.adopt(_:)`): the agent-recovered
    // windows are this box's again, so write them into the local manifest —
    // otherwise the very next launch would have to recover them all over again,
    // and a launch with no agent would lose them for good. win32 regenerates
    // the manifest wholesale from the live windows, so arming the debounced sync
    // IS the adopt; the message loop `run` is about to enter fires it.
    if (union_set.adopted > 0) self.markLayoutDirty();
    return true;
}

/// Fill `out` with the restore order of `windows` (T1163): most recently
/// focused first, per `restore_pacing.order`. On an allocation failure `out`
/// is the listed order.
pub fn orderRestoreWindows(gpa: Allocator, windows: []const session_layout.Window, out: []usize) void {
    const stamps = gpa.alloc(?i64, windows.len) catch {
        for (out, 0..) |*o, i| o.* = i;
        return;
    };
    defer gpa.free(stamps);
    const front = gpa.alloc(bool, windows.len) catch {
        for (out, 0..) |*o, i| o.* = i;
        return;
    };
    defer gpa.free(front);
    for (windows, stamps, front) |w, *s, *f| {
        s.* = w.last_focused_ms;
        f.* = session_layout.isFront(w);
    }
    restore_pacing.order(stamps, front, out);
}

/// Fill `out` with Restore All's build order (T3137): as listed, the window
/// that was in front LAST, since each window it builds comes up activated and
/// the last one ends in front. On an allocation failure `out` is the listed
/// order.
pub fn frontmostLastOrder(gpa: Allocator, windows: []const session_layout.Window, out: []usize) void {
    const front = gpa.alloc(bool, windows.len) catch {
        for (out, 0..) |*o, i| o.* = i;
        return;
    };
    defer gpa.free(front);
    for (windows, front) |w, *f| f.* = session_layout.isFront(w);
    restore_pacing.frontmostLast(front, out);
}

/// A launch restore's windows still to build (T1163, D102). Owns a deep copy
/// of them (the pass's manifest and agent arenas are gone by the first tick)
/// and the roster probe they attach against.
pub const PacedRestore = struct {
    copy: session_layout.Parsed,
    next: usize = 0,
    probe: AttachProbe,
    /// The connection the probe was taken on. A tick that finds a different
    /// one (or none) stops: the probe would describe an agent that is gone.
    conn: *remote_connection.Connection,
    /// The window the launch built first; kept in front while the rest arrive.
    lead: ?w32.HWND,
    restored: usize,
    attached_panes: usize,
    /// When pacing started, for the per-window log line's offset.
    started_ms: i64,
    /// T3216: when this pacer first found the agent link down (an update's
    /// agent handoff, a crash), null while the link is steady. It waits up to
    /// `restore_pacing.link_wait_ms` for a live link and then re-probes on it,
    /// instead of leaving the rest of the windows for the next launch.
    link_wait_since_ms: ?i64 = null,

    fn windows(self: *const PacedRestore) []const session_layout.Window {
        return self.copy.value.windows;
    }

    fn destroy(self: *PacedRestore, gpa: Allocator) void {
        self.probe.deinit();
        self.copy.deinit();
        gpa.destroy(self);
    }
};

/// Hand `pending` to the pacer. On success the probe is MOVED into it (the
/// caller's is left empty) and every pending window is carried, so a layout
/// sync while they wait cannot erase their manifest entries. False ⇒ nothing
/// changed and the caller builds them now.
pub fn startPacedRestore(
    self: *App,
    pending: []const session_layout.Window,
    probe: *AttachProbe,
    conn: *remote_connection.Connection,
    lead: ?*Window,
    restored: usize,
    attached_panes: usize,
) bool {
    const gpa = self.core_app.alloc;
    const hwnd = self.msg_hwnd orelse return false;
    // The deep copy: the windows borrow arenas that die with the pass, and a
    // serialize/parse round trip through the manifest's own codec is the one
    // copy that cannot miss a field added later.
    const bytes = session_layout.serialize(gpa, .{ .windows = pending }) catch return false;
    defer gpa.free(bytes);
    var copy = session_layout.parse(gpa, bytes) catch return false;
    if (copy.value.windows.len != pending.len) {
        copy.deinit();
        return false;
    }
    const p = gpa.create(PacedRestore) catch {
        copy.deinit();
        return false;
    };
    p.* = .{
        .copy = copy,
        .probe = probe.*,
        .conn = conn,
        .lead = if (lead) |w| w.hwnd else null,
        .restored = restored,
        .attached_panes = attached_panes,
        .started_ms = std.time.milliTimestamp(),
    };
    probe.* = .{};
    for (p.windows()) |win| self.carryUnrestoredWindow(win);
    self.paced_restore = p;
    _ = w32.SetTimer(hwnd, PACED_RESTORE_TIMER_ID, self.pacedIntervalMs(), null);
    return true;
}

/// The gap between paced windows: `restore_pacing.interval_ms`, or in a DEBUG
/// build the `GHOZTTY_RESTORE_PACE_MS` test seam (T3216), which lets an
/// acceptance run stretch the paced restore so an agent handoff reliably lands
/// inside it. A release build never reads the variable.
pub fn pacedIntervalMs(self: *App) u32 {
    if (comptime !build_config.is_debug) return restore_pacing.interval_ms;
    const v = std.process.getEnvVarOwned(self.core_app.alloc, restore_pacing.env_interval) catch
        return restore_pacing.interval_ms;
    defer self.core_app.alloc.free(v);
    return restore_pacing.intervalFromEnv(v);
}

/// The T4670 test seam: hold the launch restore still just before its first
/// IPC yield (`restore_pacing.env_yield_stall`). Nothing in a release build.
pub fn restoreYieldStall(self: *App) void {
    if (comptime !build_config.is_debug) return;
    const v = std.process.getEnvVarOwned(self.core_app.alloc, restore_pacing.env_yield_stall) catch return;
    defer self.core_app.alloc.free(v);
    const ms = restore_pacing.yieldStallFromEnv(v);
    if (ms == 0) return;
    log.warn("session-restore: TEST SEAM holding {d}ms before the first IPC yield", .{ms});
    std.Thread.sleep(@as(u64, ms) * std.time.ns_per_ms);
}

/// One pacer tick (T1163): build the next window behind the first, then arm
/// the next tick or finish. One-shot per tick, so a slow build never queues a
/// second tick behind itself. GUI thread.
pub fn tickPacedRestore(self: *App) void {
    if (self.msg_hwnd) |hwnd| _ = w32.KillTimer(hwnd, PACED_RESTORE_TIMER_ID);
    const p = self.paced_restore orelse return;
    const gpa = self.core_app.alloc;

    // Never attach over a link the probe was not taken on, and never dial or
    // spawn from a timer. T3216: a dropped or replaced link is WAITED OUT, not
    // the end of the pacing. An update's relaunch routinely meets the agent
    // replacing itself (T907) while windows are still arriving; giving up there
    // left a whole window off screen until the next launch. So: wait (bounded)
    // for whatever link the app's own recovery brings back, take a fresh probe
    // on it - the old roster describes an agent that may be gone - and carry
    // on. Only a link that stays down past the budget leaves the rest carried.
    const live_conn = self.local_agent.sharedConnectionIfLive();
    const now_ms = std.time.milliTimestamp();
    const waited: ?i64 = if (p.link_wait_since_ms) |t| now_ms - t else null;
    switch (restore_pacing.linkStep(
        live_conn != null,
        live_conn != null and live_conn.? == p.conn,
        self.agent_recovering,
        waited,
    )) {
        .proceed => {},
        .wait => {
            if (p.link_wait_since_ms == null) {
                p.link_wait_since_ms = now_ms;
                log.info(
                    "session-restore: the local agent link dropped mid-restore; waiting up to {d}ms for it with {d} window(s) left",
                    .{ restore_pacing.link_wait_ms, p.windows().len - p.next },
                );
            }
            if (self.msg_hwnd) |hwnd|
                _ = w32.SetTimer(hwnd, PACED_RESTORE_TIMER_ID, self.pacedIntervalMs(), null);
            return;
        },
        .give_up => {
            log.warn(
                "session-restore: the local agent went away mid-restore and did not come back in {d}ms; keeping {d} window(s) for the next launch",
                .{ restore_pacing.link_wait_ms, p.windows().len - p.next },
            );
            self.finishPacedRestore();
            return;
        },
        .reprobe => {
            const conn = live_conn.?;
            // T4670: a roster that does not land leaves the old one standing,
            // and the link is asked again next tick, inside the same budget.
            if (!p.probe.refresh(gpa, conn)) {
                if (p.link_wait_since_ms == null) p.link_wait_since_ms = now_ms;
                if ((waited orelse 0) >= restore_pacing.link_wait_ms) {
                    log.warn("session-restore: the local agent's roster could not be read; keeping {d} window(s) for the next launch", .{p.windows().len - p.next});
                    self.finishPacedRestore();
                    return;
                }
                if (self.msg_hwnd) |hwnd|
                    _ = w32.SetTimer(hwnd, PACED_RESTORE_TIMER_ID, self.pacedIntervalMs(), null);
                return;
            }
            p.conn = conn;
            p.link_wait_since_ms = null;
            log.info(
                "session-restore: the local agent link is back after {d}ms; resuming with {d} window(s) on a fresh probe",
                .{ waited orelse 0, p.windows().len - p.next },
            );
        },
    }

    var live: LiveSets = .{};
    defer live.deinit(gpa);
    self.collectLiveSets(&live);

    while (p.next < p.windows().len) {
        const win = p.windows()[p.next];
        p.next += 1;
        // Something opened THIS window meanwhile (the chooser's Restore All):
        // it is on screen, and rebuilding it would duplicate it. By key only -
        // a window that merely names a session another pane already shows is
        // still rebuilt, and the restore claims (T1684, still active) give
        // that pane a fresh shell, exactly as the one-burst restore does.
        if (live.keys.contains(session_layout.windowKey(win))) {
            self.uncarryWindow(win);
            continue;
        }
        // T4670: a fresh probe can find it on another instance's screen by now.
        // It stays carried, as the launch pass leaves such a window.
        if (!restoreWindowHasAttachableLeaf(win, p.probe.attachSet()) and
            restoreWindowHeldByLiveViewer(win, p.probe.heldSet()))
        {
            log.info("session-restore: '{s}' is open in another running instance; leaving it there", .{win.id});
            continue;
        }
        const built = self.restoreWindowShown(win, .local(p.conn), p.probe.attachSet(), true) catch |err| {
            // Stays carried: a build failure is never an adjudication.
            log.warn("session-restore: window '{s}' failed err={}", .{ win.id, err });
            continue;
        };
        self.uncarryWindow(win);
        p.restored += 1;
        log.info("session-restore: paced window '{s}' {d}/{d} at +{d}ms", .{
            win.id,
            p.next,
            p.windows().len,
            std.time.milliTimestamp() - p.started_ms,
        });
        var ids = std.StringHashMap(void).init(gpa);
        defer ids.deinit();
        collectAttachedLeaves(win, p.probe.attachSet(), &ids, &p.attached_panes);
        logPaneRestoreVerdicts(win, p.probe.attachSet(), if (p.probe.roster) |r| r.sessions else null);
        // Some show paths activate (a maximized placement, a later tab's
        // focus). If this one did, hand the front back to the window the user
        // was working in - but only from ourselves, never from another app.
        // foreground-audit: the question IS the system foreground - did the
        // window just built take it from the lead - so the lead is re-raised
        // only when we own the front, never pulled over another app.
        if (p.lead) |lead_hwnd| {
            if (built.hwnd) |h| {
                if (w32.GetForegroundWindow() == h and w32.IsWindow(lead_hwnd) != 0)
                    _ = w32.SetForegroundWindow(lead_hwnd);
            }
        }
        self.markLayoutDirty();
        break;
    }

    if (p.next >= p.windows().len) {
        self.finishPacedRestore();
        return;
    }
    if (self.msg_hwnd) |hwnd|
        _ = w32.SetTimer(hwnd, PACED_RESTORE_TIMER_ID, self.pacedIntervalMs(), null);
}

/// The paced restore is over (every window built, or the agent went away):
/// say what came back, as the one-burst restore does, and release the copy.
pub fn finishPacedRestore(self: *App) void {
    const p = self.paced_restore orelse return;
    self.paced_restore = null;
    if (self.msg_hwnd) |hwnd| _ = w32.KillTimer(hwnd, PACED_RESTORE_TIMER_ID);
    self.endRestoreClaims();
    const gpa = self.core_app.alloc;
    log.info("session-restore: restored {d} window(s)", .{p.restored});
    // T411's gap report, against what is on screen now.
    if (p.probe.roster) |roster| {
        var live: LiveSets = .{};
        defer live.deinit(gpa);
        self.collectLiveSets(&live);
        var shown = std.StringHashMap(void).init(gpa);
        defer shown.deinit();
        var it = live.sessions.keyIterator();
        while (it.next()) |k| shown.put(k.*, {}) catch {};
        const unattached = countUnattachedLive(roster.sessions, &shown);
        if (unattached > 0) log.warn(
            "session-restore: attached {d} pane(s); {d} live agent session(s) unattached",
            .{ p.attached_panes, unattached },
        ) else log.info(
            "session-restore: attached {d} pane(s); 0 live agent session(s) unattached",
            .{p.attached_panes},
        );
    } else log.info(
        "session-restore: attached {d} pane(s); unattached live session count unknown (probe failed)",
        .{p.attached_panes},
    );
    p.destroy(gpa);
    self.markLayoutDirty();
}

/// Drop a paced restore without building the rest (teardown, persistence
/// turned off). Its windows stay carried until the caller clears them.
pub fn cancelPacedRestore(self: *App) void {
    const p = self.paced_restore orelse return;
    self.paced_restore = null;
    if (self.msg_hwnd) |hwnd| _ = w32.KillTimer(hwnd, PACED_RESTORE_TIMER_ID);
    self.endRestoreClaims();
    p.destroy(self.core_app.alloc);
}
