//! The app's layout-sync plane (T3450, a T1776 child): the debounced
//! session-layout write (`markLayoutDirty`, the refresh tick, sync and flush,
//! the cost report, the layout blobs pushed to the agent and the carried
//! windows) and the restore pass's session claims. The capture it writes is
//! `app_layout_capture.zig`. Moved verbatim out of `App.zig`; every function
//! is aliased back under App.zig's "Split modules" banner, so call sites read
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

const Allocator = App.Allocator;
const LAYOUT_CAPTURE_BUDGET_MS = App.LAYOUT_CAPTURE_BUDGET_MS;
const LAYOUT_REFRESH_MAX_MS = App.LAYOUT_REFRESH_MAX_MS;
const LAYOUT_SYNC_DEBOUNCE_MS = App.LAYOUT_SYNC_DEBOUNCE_MS;
const LAYOUT_SYNC_MAX_RETRIES = App.LAYOUT_SYNC_MAX_RETRIES;
const LAYOUT_SYNC_RETRY_MS = App.LAYOUT_SYNC_RETRY_MS;
const LAYOUT_SYNC_TIMER_ID = App.LAYOUT_SYNC_TIMER_ID;
const ScreenCapture = App.ScreenCapture;
const loadLocalManifest = App.loadLocalManifest;
const log = App.log;

/// (Re)arm the debounced session-layout write (T89f). Called from the layout
/// mutation sites (add/close tab, add/close split, rename, tab color, frame
/// change). No-op when persistence is off or the message window isn't up yet
/// (early startup; `terminate`/quit does a final sync regardless). `SetTimer`
/// with an existing id restarts it, giving the 250ms debounce for free.
pub fn markLayoutDirty(self: *App) void {
    if (!self.config.@"session-persistence") return;
    const hwnd = self.msg_hwnd orelse return;
    // A real mutation gets the full pending-sid retry budget again.
    self.layout_sid_retries = 0;
    _ = w32.SetTimer(hwnd, LAYOUT_SYNC_TIMER_ID, LAYOUT_SYNC_DEBOUNCE_MS, null);
}

/// The summed agent-stream offset across every terminal pane (T922).
///
/// A cursor, not a quantity: it moves iff some pane applied output, which is
/// exactly the event that invalidates the persisted screens and is invisible to
/// every other layout-write trigger. Summing is safe for this use — offsets only
/// ever grow, so the sum only ever grows, and two panes cannot cancel out. Each
/// read is a lock-free atomic (`Remote.appliedOffset`), so the whole poll costs
/// one load per pane.
pub fn paneStreamOffsetSum(self: *App) u64 {
    var sum: u64 = 0;
    for (self.windows.items) |win| {
        if (win.tab_count == 0) continue;
        for (0..win.tab_count) |ti| {
            for (win.tab_trees[ti].nodes) |node| {
                const pane = switch (node) {
                    .leaf => |p| p,
                    .split => continue,
                };
                const surface = pane.surface() orelse continue;
                if (!surface.core_surface_ready) continue;
                sum +%= surface.core_surface.io.remoteAppliedOffset() orelse 0;
            }
        }
    }
    return sum;
}

/// One tick of the session-layout REFRESH (T922): persist the panes' screens
/// again if — and only if — some pane has painted since the last time they were
/// persisted. The decision itself is `layout_refresh.decide`, where it is unit
/// tested; this owns reading the panes and the clock.
pub fn tickLayoutRefresh(self: *App) void {
    if (!self.config.@"session-persistence") return;

    const now = self.paneStreamOffsetSum();
    const ms = std.time.milliTimestamp();
    const action = layout_refresh.decide(.{
        .now = now,
        .seen = self.layout_refresh_seen,
        .captured = self.layout_refresh_captured,
        .since_write_ms = ms - self.layout_refresh_last_write_ms,
        .max_wait_ms = LAYOUT_REFRESH_MAX_MS,
        .round_incomplete = self.layout_round_incomplete,
    });
    self.layout_refresh_seen = now;
    switch (action) {
        .idle, .wait => return,
        .capture, .capture_bounded => {},
    }

    self.layout_refresh_captured = now;
    self.layout_refresh_last_write_ms = ms;

    if (action == .capture) {
        // The panes went quiet, so re-dumping every screen IS this tick's job
        // and it pays the idle price (T412).
        self.layout_round_incomplete = false;
        self.syncSessionLayout(.fresh);
        return;
    }

    // The ceiling fired while the panes are still printing (T1311). A full
    // re-dump here is the ~991 ms freeze the user feels every 30 seconds, so
    // this round spends ONE FRAME on the panes it has not refreshed yet and
    // finishes on the following ticks. A round is only over once a pass
    // deferred nobody.
    if (!self.layout_round_incomplete) self.layout_round_ms = ms;
    self.layout_capture_deadline_ms = ms + LAYOUT_CAPTURE_BUDGET_MS;
    self.layout_capture_deferred = 0;
    self.syncSessionLayout(.fresh_bounded);
    self.layout_round_incomplete = self.layout_capture_deferred > 0;
    self.layout_capture_deadline_ms = std.math.maxInt(i64);
}

/// Capture the live window/tab/split topology and atomically persist it to the
/// session-layout manifest (T89f). Best-effort. When persistence is off the
/// stale manifest is deleted so a later launch never restores it.
///
/// `screens` says whether the panes' SCREENS are re-dumped or carried forward
/// (T412) — see `ScreenCapture`. Every caller whose trigger is a topology or
/// frame change passes `.reuse`; only the T922 refresh and the quit/shutdown
/// flush pay for `.fresh`.
pub fn syncSessionLayout(self: *App, screens: ScreenCapture) void {
    const gpa = self.core_app.alloc;
    if (!self.config.@"session-persistence") {
        session_layout.clear(gpa, self.layoutWriter());
        // Forget what was on disk: if persistence comes back on, the next
        // capture must write even when it happens to serialize to the same
        // bytes as the file this just deleted.
        self.layout_body_id = null;
        // Turning persistence off is the user asking to FORGET — the carried
        // unrestored windows (T590) included, or they would resurrect if it
        // came back on.
        self.cancelPacedRestore();
        self.clearCarriedLayouts();
        // Persistence just went off (or was never on): the agent must not keep
        // offering this machine's windows for restore either.
        self.pushLayoutBlobs(.{});
        return;
    }
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    var pending = false;
    // T412: this whole function runs on the UI thread, and the capture below
    // takes every pane's renderer mutex. Measure it — a drag end and the T922
    // refresh both land here, so a cost nobody watches is a stutter nobody can
    // attribute. `Timer.start` cannot fail on a platform with a monotonic
    // clock; a box without one simply records zeros rather than losing the sync.
    var cost: layout_cost.Sample = .{
        .fresh_screens = screens != .reuse,
        .mode = switch (screens) {
            .fresh => .fresh,
            .fresh_bounded => .bounded,
            .reuse => .reuse,
        },
    };
    var timer: ?std.time.Timer = std.time.Timer.start() catch null;
    const captured = self.captureSessionLayout(
        arena_state.allocator(),
        &pending,
        &cost.snapshot_bytes,
        screens,
    ) catch |err| {
        log.warn("session-layout capture failed err={}", .{err});
        return;
    };
    cost.panes = captured.paneCount();
    // Only a bounded pass can defer anything; the counter is its scratch, so
    // reading it for any other sync would report the last round's leftovers.
    cost.deferred_screens = if (screens == .fresh_bounded) self.layout_capture_deferred else 0;
    if (timer) |*t| cost.capture_us = t.lap() / std.time.ns_per_us;
    // T590: a wholesale rewrite must not erase the windows the launch restore
    // could not adjudicate (agent unspawnable, probe never landed) — re-read
    // their on-disk entries and carry them forward. `carried_parsed` owns the
    // borrowed strings, so it must outlive the write AND the blob push.
    var carried_parsed: ?session_layout.Parsed = null;
    defer if (carried_parsed) |*p| p.deinit();
    var windows = captured.windows;
    if (self.carried_layout_windows.count() > 0) {
        if (loadLocalManifest(gpa)) |p| carried_parsed = p;
        const manifest: []const session_layout.Window =
            if (carried_parsed) |p| p.value.windows else &.{};
        windows = session_layout.mergeCarried(
            arena_state.allocator(),
            gpa,
            captured.windows,
            manifest,
            &self.carried_layout_windows,
        ) catch |err| blk: {
            log.warn("session-layout carry-forward failed err={}", .{err});
            break :blk captured.windows;
        };
    }
    const file: session_layout.File = .{ .windows = windows };
    // T3106: `write_us` is now serialize + hash + queue; the fsync and the
    // rename happen on the writer's thread, so `wrote` means "queued".
    cost.wrote = session_layout.writeIfChanged(gpa, file, &self.layout_body_id, self.layoutWriter());
    if (timer) |*t| cost.write_us = t.lap() / std.time.ns_per_us;
    // The blob push is NOT gated on that write. It reconciles against what this
    // process has already pushed, so an unchanged topology costs nothing — but
    // it is also how a re-established agent link gets the whole set back, and
    // that recovery must not wait for the layout to happen to change.
    self.pushLayoutBlobs(file);
    if (timer) |*t| cost.push_us = t.lap() / std.time.ns_per_us;
    self.reportLayoutCost(cost);

    // If an agent-backed pane hasn't published its session id yet, the manifest
    // just written has a null session_id for it (not re-attachable). Re-arm a
    // bounded retry so a follow-up capture records the id once the OPEN reply
    // lands; reset the counter once nothing is pending (or the ceiling is hit).
    if (pending and self.layout_sid_retries < LAYOUT_SYNC_MAX_RETRIES) {
        self.layout_sid_retries += 1;
        if (self.msg_hwnd) |hwnd|
            _ = w32.SetTimer(hwnd, LAYOUT_SYNC_TIMER_ID, LAYOUT_SYNC_RETRY_MS, null);
    } else {
        self.layout_sid_retries = 0;
    }
}

/// The session-layout writer (T3106), created on first use. Null only once
/// `terminate` has joined it: a sync after that writes inline, the pre-T3106
/// way, rather than queueing to a thread that will never run it.
pub fn layoutWriter(self: *App) ?*session_layout.LayoutWriter {
    if (self.layout_writer_joined) return null;
    // Debug-only A/B knob for `test\win32\layout-capture-cost.ps1 -InlineWrite`:
    // the pre-T3106 inline write, so one harness measures both sides of it.
    if (@import("builtin").mode == .Debug) {
        if (self.layout_write_inline == null)
            self.layout_write_inline = std.process.hasEnvVar(self.core_app.alloc, "GHOZTTY_LAYOUT_WRITE_INLINE") catch false;
        if (self.layout_write_inline.?) return null;
    }
    if (self.layout_writer == null)
        self.layout_writer = session_layout.LayoutWriter.init(self.core_app.alloc, session_layout.persistJob);
    return &self.layout_writer.?;
}

/// The last capture before the process may end, ON DISK when this returns
/// (T3106). Quit and session end both call it: either can exit the process the
/// moment it returns, and a body still queued to the writer would die with it
/// — a banner set just before quitting would not survive the restart.
pub fn flushSessionLayout(self: *App) void {
    self.syncSessionLayout(.fresh);
    if (self.layout_writer) |*w| w.flush();
}

/// Emit what the sync just cost (T412).
///
/// Two levels on purpose. **Debug** carries every sync, which is what an
/// on-box measurement reads (`test\win32\layout-capture-cost.ps1`) — a Debug
/// build logs to stderr, and the debug level never reaches the file sink, so
/// this cannot grow a user's `ghoztty.log`. **Info** carries only the syncs
/// that missed the frame budget, so a field report of "dragging the window
/// hitches" has the number in the log the user already has, and a healthy app
/// still writes nothing. The shape is `key=value` throughout so a harness can
/// parse it without a format the prose would drift from.
pub fn reportLayoutCost(self: *App, cost: layout_cost.Sample) void {
    _ = self;
    const fmt = "session-layout sync total_us={d} capture_us={d} write_us={d} " ++
        "push_us={d} panes={d} snapshot_bytes={d} wrote={} fresh_screens={} " ++
        "mode={s} deferred_screens={d}";
    const args = .{
        cost.totalUs(),
        cost.capture_us,
        cost.write_us,
        cost.push_us,
        cost.panes,
        cost.snapshot_bytes,
        cost.wrote,
        cost.fresh_screens,
        @tagName(cost.mode),
        cost.deferred_screens,
    };
    if (cost.overBudget()) {
        log.info(fmt ++ " OVER-BUDGET", args);
    } else {
        log.debug(fmt, args);
    }
}

/// Mirror the just-captured topology to the LOCAL agent's layout-blob store
/// (T334) — one `SET_LAYOUT{key, blob, session_ids}` per window, plus a delete
/// for every key that is no longer in the topology.
///
/// This is what makes a Windows machine visible to "Restore All" (§5.4/T18):
/// the agent holds the blobs, so another viewer — this box after a quit, or a
/// different machine over the relay — can rebuild the whole window/tab/split
/// topology from the AGENT's copy rather than from a local file it does not
/// have. The macOS analog is `LocalAgentManager.pushLayout`/`deleteLayout`.
///
/// Three properties, each load-bearing:
///
///   * **Non-spawning.** `sharedConnectionIfWarm` never dials and never starts
///     an agent (Mac's `warmSharedOwner` rule). Mirroring a layout is
///     housekeeping; it must not be the thing that launches a daemon.
///
///     WARM is the right gate here, and this is the one caller T1589 left on
///     it. Every other user of `sharedConnectionIfWarm` was about to spend a
///     timeout on a round trip and now asks for a LIVE link instead; this one
///     sends nothing and waits for nothing (`setLayoutNoWait` enqueues), so a
///     wedged link costs it no time. Skipping the push would cost something
///     real: the convergence below is keyed on connection IDENTITY, so a link
///     that wedges and then heals is the SAME connection, the re-push never
///     fires, and the layout written during the wedge is silently the one the
///     agent never got.
///   * **Non-blocking.** `setLayoutNoWait` only enqueues the frame for the
///     writer thread, so this runs on the UI thread between a split drag and
///     its repaint without waiting on any ack.
///   * **Convergent.** The push is a full RECONCILE against `pushed_layouts`,
///     not an incremental edit: unchanged windows cost nothing, changed windows
///     are re-pushed, and vanished keys are deleted. `pushed_layouts` holds only
///     what THIS run pushed, so the delete pass can never reach a previous run's
///     blobs — which is the whole point of the store.
///
/// The key is `Window.layout_uuid` (T338), not the manifest's `id`. The id is
/// unique within one file but not across app runs: the auto IPC name
/// `window-N` comes from a per-process counter and `win-{index}` is a position
/// in this run's window list, so run 2's first window pushed under run 1's
/// first window's key. Since the push is an upsert, the relaunched app's blank
/// startup window overwrote the topology inside the 250ms layout debounce —
/// destroying the record precisely in the crash-with-no-manifest case that
/// "Restore All" exists for.
pub fn pushLayoutBlobs(self: *App, file: session_layout.File) void {
    const gpa = self.core_app.alloc;

    const conn = self.local_agent.sharedConnectionIfWarm() orelse {
        // No agent to mirror to. Keep the map: if this is a transient link
        // drop, the identity check below re-pushes everything once a new
        // connection appears.
        return;
    };
    // A different connection ⇒ a store we have never written to (an agent
    // restart materializes its blobs from disk, but we cannot know they match
    // what we last sent). Forget what we think we pushed and send it all again.
    if (self.pushed_layouts_conn != conn) {
        self.clearPushedLayouts();
        self.pushed_layouts_conn = conn;
    }

    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    // Pass 1: upsert every window whose bytes changed.
    var live: std.StringHashMapUnmanaged(void) = .empty;
    defer live.deinit(gpa);
    for (file.windows) |win| {
        // T338: the key is the window's stable uuid, NOT its manifest `id`.
        // `orelse win.id` covers only a blob-sourced window written by a
        // pre-T338 build; every window this app captures has a uuid.
        const key = win.uuid orelse win.id;
        live.put(gpa, key, {}) catch {};

        const blob = layout_blobs.serializeWindow(arena, win) catch |err| {
            log.warn("layout push: serialize '{s}' failed err={}", .{ key, err });
            continue;
        };
        const hash = layout_blobs.blobHash(blob);
        if (self.pushed_layouts.get(key)) |prev| {
            if (prev == hash) continue;
        }
        const ids = layout_blobs.sessionIds(arena, win) catch |err| {
            log.warn("layout push: session ids for '{s}' failed err={}", .{ key, err });
            continue;
        };
        conn.setLayoutNoWait(key, blob, ids, false) catch |err| {
            log.warn("layout push: SET_LAYOUT '{s}' failed err={}", .{ key, err });
            continue;
        };
        // Own the key: it lives in the caller's capture arena.
        const gop = self.pushed_layouts.getOrPut(gpa, key) catch continue;
        if (!gop.found_existing) {
            gop.key_ptr.* = gpa.dupe(u8, key) catch {
                _ = self.pushed_layouts.remove(key);
                continue;
            };
        }
        gop.value_ptr.* = hash;
    }

    // Pass 2: delete the keys that are gone (a closed window, a renamed one).
    var stale: std.ArrayList([]const u8) = .empty;
    defer stale.deinit(gpa);
    var it = self.pushed_layouts.iterator();
    while (it.next()) |entry| {
        if (live.contains(entry.key_ptr.*)) continue;
        stale.append(gpa, entry.key_ptr.*) catch continue;
    }
    for (stale.items) |key| {
        conn.setLayoutNoWait(key, null, &.{}, true) catch |err| {
            log.warn("layout push: delete '{s}' failed err={}", .{ key, err });
            continue;
        };
        if (self.pushed_layouts.fetchRemove(key)) |kv| gpa.free(kv.key);
    }
}

/// Drop the pushed-blob bookkeeping (and its owned keys). Does NOT touch the
/// agent's store — the caller either has no connection to it or is about to
/// re-push everything.
pub fn clearPushedLayouts(self: *App) void {
    const gpa = self.core_app.alloc;
    var it = self.pushed_layouts.iterator();
    while (it.next()) |entry| gpa.free(entry.key_ptr.*);
    self.pushed_layouts.clearRetainingCapacity();
}

/// Remember one manifest window the launch restore is leaving behind WITHOUT a
/// positive adjudication (T590), so `syncSessionLayout` carries its on-disk
/// entry forward instead of erasing it. Best-effort: an allocation failure
/// costs the carry, never the restore.
pub fn carryUnrestoredWindow(self: *App, win: session_layout.Window) void {
    const gpa = self.core_app.alloc;
    const key = session_layout.windowKey(win);
    const gop = self.carried_layout_windows.getOrPut(gpa, key) catch return;
    if (!gop.found_existing) {
        gop.key_ptr.* = gpa.dupe(u8, key) catch {
            _ = self.carried_layout_windows.remove(key);
            return;
        };
    }
}

/// Drop the carried-window keys (T590). Persistence went off, or the app is
/// tearing down.
pub fn clearCarriedLayouts(self: *App) void {
    const gpa = self.core_app.alloc;
    var it = self.carried_layout_windows.iterator();
    while (it.next()) |entry| gpa.free(entry.key_ptr.*);
    self.carried_layout_windows.clearRetainingCapacity();
}

pub fn beginRestoreClaims(self: *App) void {
    self.restore_claims.begin(self.core_app.alloc);
}

pub fn endRestoreClaims(self: *App) void {
    self.restore_claims.end(self.core_app.alloc);
}

pub fn claimRestoreSession(self: *App, sid: []const u8) bool {
    return self.restore_claims.claim(self.core_app.alloc, sid);
}

/// Which sessions a restore pass has already handed to a pane (T1684).
///
/// A session can only be SHOWN in one pane. The agent rebinds a session to the
/// newest ATTACH and never refuses (T703), so a second pane naming the same id
/// does not share the shell — it TAKES it, leaving the first pane a frozen
/// picture the user can still type into. From outside that is "two windows are
/// typing into one shell", which is what the user reported on 2026-09-20.
///
/// The restore is where a duplicate arrives: it reconciles the local manifest
/// with the agent's layout blobs, both of which describe windows by KEY, so a
/// manifest that named one session in two windows replayed both and attached
/// both. `session_layout.mergeCarried` is where such a manifest came from, and
/// it no longer writes one; this is the rule that holds whatever the file says.
///
/// Live only between `begin` and `end`, which wrap the launch/deferred pass and
/// nothing else. The in-place recovery walk (`rebuildTabLeavesInPlace`) shares
/// the same subtree builder and legitimately re-attaches sessions live panes are
/// holding, so it must see this switched OFF rather than half-populated —
/// inactive answers `true` to everything, which is the pre-T1684 behaviour byte
/// for byte.
pub const SessionClaims = struct {
    /// Claimed ids, gpa-owned dupes (a leaf's id borrows the manifest arena,
    /// which does not outlive the pass by much and is not ours to depend on).
    map: std.StringHashMapUnmanaged(void) = .empty,
    active: bool = false,

    /// Start a pass. Idempotent, so a pass that returned early through any of
    /// `restorePass`'s exits cannot leave claims behind for the next one.
    fn begin(self: *SessionClaims, gpa: Allocator) void {
        self.end(gpa);
        self.active = true;
    }

    /// End a pass and drop its claims. Idempotent.
    fn end(self: *SessionClaims, gpa: Allocator) void {
        var it = self.map.iterator();
        while (it.next()) |entry| gpa.free(entry.key_ptr.*);
        self.map.clearRetainingCapacity();
        self.active = false;
    }

    pub fn deinit(self: *SessionClaims, gpa: Allocator) void {
        self.end(gpa);
        self.map.deinit(gpa);
    }

    /// Stop judging until `unpause`, keeping what is claimed (T4670). In-place
    /// recovery can run INSIDE a pass, and the panes it re-attaches hold this
    /// pass's own claims: judged, each would be refused its shell and opened on
    /// a new one. Returns what `unpause` must put back.
    pub fn pause(self: *SessionClaims) bool {
        const was = self.active;
        self.active = false;
        return was;
    }

    pub fn unpause(self: *SessionClaims, was: bool) void {
        self.active = was;
    }

    /// Claim `sid` for the leaf about to ATTACH to it. True ⇒ this pass's first
    /// claim on that session, so the ATTACH goes ahead; false ⇒ an earlier leaf
    /// already has it and the caller must OPEN a fresh shell instead of taking
    /// the session off the pane that is getting it.
    ///
    /// An allocation failure answers true: losing the claim costs the duplicate
    /// check, never the restore.
    fn claim(self: *SessionClaims, gpa: Allocator, sid: []const u8) bool {
        if (!self.active) return true;
        if (sid.len == 0) return true;
        const gop = self.map.getOrPut(gpa, sid) catch return true;
        if (gop.found_existing) return false;
        gop.key_ptr.* = gpa.dupe(u8, sid) catch {
            _ = self.map.remove(sid);
            return true;
        };
        return true;
    }
};

test "T4670: recovery inside a pass re-attaches claimed sessions, and the claims survive it" {
    const gpa = std.testing.allocator;
    var claims: SessionClaims = .{};
    defer claims.deinit(gpa);
    claims.begin(gpa);
    try std.testing.expect(claims.claim(gpa, "sess-a"));
    {
        const was = claims.pause();
        defer claims.unpause(was);
        try std.testing.expect(claims.claim(gpa, "sess-a"));
    }
    try std.testing.expect(!claims.claim(gpa, "sess-a"));
    // Outside a pass there is nothing to put back.
    claims.end(gpa);
    claims.unpause(claims.pause());
    try std.testing.expect(!claims.active);
}

test "SessionClaims: one pane per session, and only while a pass is running" {
    const gpa = std.testing.allocator;
    var claims: SessionClaims = .{};
    defer claims.deinit(gpa);

    // Inactive: every path but the launch/deferred restore, which must behave
    // exactly as it did before this rule existed.
    try std.testing.expect(claims.claim(gpa, "sess-a"));
    try std.testing.expect(claims.claim(gpa, "sess-a"));

    claims.begin(gpa);
    try std.testing.expect(claims.claim(gpa, "sess-a"));
    // The second leaf naming the same session opens fresh instead of stealing.
    try std.testing.expect(!claims.claim(gpa, "sess-a"));
    // A DIFFERENT session is untouched by the refusal.
    try std.testing.expect(claims.claim(gpa, "sess-b"));
    // An id-less leaf is never a claim (it opens fresh anyway) and must not
    // block the next one.
    try std.testing.expect(claims.claim(gpa, ""));
    try std.testing.expect(claims.claim(gpa, ""));

    // A claim does not outlive its pass: the same session may be restored again
    // next time, which is the ordinary relaunch.
    claims.end(gpa);
    claims.begin(gpa);
    try std.testing.expect(claims.claim(gpa, "sess-a"));

    // begin() is idempotent and clears, so an early-returning pass leaves
    // nothing behind for the next one.
    claims.begin(gpa);
    try std.testing.expect(claims.claim(gpa, "sess-a"));
}
