//! The app's layout-capture plane (T3450, a T1776 child): the frame / leaf /
//! window capture that builds the session-layout manifest (screens, working
//! directories, viewer leaves, tab titles, sidebar order) and the attach-probe
//! helpers restore counts with. `app_layout_sync.zig` decides when it runs.
//! Moved verbatim out of `App.zig`; every function is aliased back under
//! App.zig's "Split modules" banner, so call sites read `self.f(x)` exactly as
//! before.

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

const Allocator = App.Allocator;
const LAYOUT_CAPTURE_LOCK_NS = App.LAYOUT_CAPTURE_LOCK_NS;
const log = App.log;

pub const FrameCapture = struct {
    frame: ?session_layout.Frame = null,
    maximized: bool = false,
};

/// The primary display's full height in pixels, or null when the metric is
/// unreadable. Recorded next to every captured frame (T623): it is the one
/// number a Mac reader needs to flip our top-down y into Cocoa's bottom-up y
/// (`y' = h_primary - y - h`), and the same field arriving FROM a Mac blob is
/// what lets `mac_layout_blob` flip in the other direction. Full frame height
/// on purpose, not the work area — the coordinate spaces are anchored at the
/// primary's full frame, and a work-area flip is off by the taskbar.
pub fn primaryScreenHeight() ?i32 {
    const h = w32.GetSystemMetrics(1); // SM_CYSCREEN
    return if (h > 0) h else null;
}

/// Read a window's outer rect + maximized flag (T89f). For a maximized OR
/// minimized window this is the RESTORED rect (`rcNormalPosition`) so restore
/// comes back to a sane size — the same split `persistPlacement` (T85) uses.
/// `GetWindowRect` on an iconic window returns the −32000,−32000 caption-stub
/// rect, which a later restore would faithfully rebuild as an offscreen sliver
/// (T106). Null frame ⇒ the query failed / no hwnd; restore falls back to
/// config.
///
/// The manifest's frames are SCREEN coordinates throughout (that is what
/// `restore_frame`'s monitor arithmetic and `SetWindowPos` both mean), so the
/// `rcNormalPosition` arm converts out of the placement struct's own workspace
/// coordinates on the way past — see `window_placement.zig`. A no-op on a
/// bottom-taskbar desktop; a taskbar's thickness of drift on any other.
pub fn captureFrame(hwnd_opt: ?w32.HWND) FrameCapture {
    const hwnd = hwnd_opt orelse return .{};
    const maximized = w32.IsZoomed(hwnd) != 0;
    var r: w32.RECT = undefined;
    if (maximized or w32.IsIconic(hwnd) != 0) {
        var wp: w32.WINDOWPLACEMENT = undefined;
        wp.length = @sizeOf(w32.WINDOWPLACEMENT);
        if (w32.GetWindowPlacement(hwnd, &wp) == 0) return .{ .maximized = maximized };
        r = wp.rcNormalPosition;
        const screen = window_placement.toScreen(.{
            .x = r.left,
            .y = r.top,
            .w = r.right - r.left,
            .h = r.bottom - r.top,
        }, workspaceOrigin());
        return .{
            .frame = .{ .x = screen.x, .y = screen.y, .w = screen.w, .h = screen.h },
            .maximized = maximized,
        };
    }
    if (w32.GetWindowRect(hwnd, &r) == 0) return .{};
    return .{
        .frame = .{ .x = r.left, .y = r.top, .w = r.right - r.left, .h = r.bottom - r.top },
        .maximized = maximized,
    };
}

/// The DPI a window is at right now, or null when there is no window or the
/// query fails (T1971). Null rather than 0 so the manifest records nothing
/// instead of a scale nobody measured.
pub fn windowDpi(hwnd_opt: ?w32.HWND) ?u32 {
    const hwnd = hwnd_opt orelse return null;
    const dpi = w32.GetDpiForWindow(hwnd);
    return if (dpi != 0) dpi else null;
}

/// The primary monitor's work-area origin — the offset between screen and
/// `WINDOWPLACEMENT` workspace coordinates. An unreadable work area answers
/// `(0, 0)`, which makes both conversions the identity: replaying the recorded
/// numbers unchanged beats shifting them by a guess.
pub fn workspaceOrigin() window_placement.Origin {
    var work: w32.RECT = .{ .left = 0, .top = 0, .right = 0, .bottom = 0 };
    if (w32.SystemParametersInfoW(w32.SPI_GETWORKAREA, 0, @ptrCast(&work), 0) == 0) return .{};
    return .{ .x = work.left, .y = work.top };
}

/// The session a pane shows, or the one it was told to ATTACH and has not
/// reached yet (T4670). Recovery can capture a pane the restore built moments
/// before its agent died; with no id for it, the rebuild opens a fresh shell
/// and the pane's own is left running with nothing showing it.
fn paneSessionId(surface: *const Surface) ?[]const u8 {
    if (surface.core_surface.remoteSessionId()) |live| return live;
    return switch (surface.core_surface.io.backend) {
        .remote => |*r| if (r.session_restored_elsewhere) null else r.session_id,
        else => null,
    };
}

/// Capture one leaf's restore metadata: the agent session id to re-ATTACH to
/// (null when the pane is not agent-backed — it restores as an exited pane),
/// the pane's stable id (T113), the current title, the sticky banner (T422),
/// any registered IPC name, and the WP-D3 screen snapshot (T109).
/// `kind`/`viewer_location` stay null (reserved for viewer panes, T90h).
/// Strings dupe into `arena`.
pub fn captureLeaf(
    self: *App,
    arena: Allocator,
    surface: *Surface,
    budget: *session_layout.SnapshotBudget,
    screens: ScreenCapture,
) !session_layout.Leaf {
    const sid: ?[]const u8 = if (surface.core_surface_ready) paneSessionId(surface) else null;
    // T1410: the `+list` fallback (the pane's own id) is not a name.
    const ipc_name = session_layout.paneNameToRecord(
        if (surface.pane_view) |pv| self.ipcNameOf(.{ .pane = pv }) else null,
        surface.paneId(),
    );
    const snap = try self.captureLeafSnapshot(arena, surface, budget, screens);
    return .{
        .session_id = if (sid) |s| try arena.dupe(u8, s) else null,
        .title = if (surface.getTitle()) |t| try arena.dupe(u8, t) else null,
        // T752: where this pane's shell is sitting, so a leaf that has to OPEN
        // a fresh shell comes back in the folder the user was working in.
        .working_directory = try captureLeafWorkingDirectory(arena, surface),
        .ipc_name = if (ipc_name) |n| try arena.dupe(u8, n) else null,
        // T422: the banner's raw markdown source. App-side overlay state that
        // no PTY replay carries, so the manifest is its only way back.
        //
        // T1693: except the not-persisted notice. It describes THIS run's
        // window; a window restored onto a healthy agent must not come back
        // still claiming it will not survive a restart.
        .banner = if (surface.banner_text) |b|
            (if (b.len > 0 and !persistence_notice.isNotice(b)) try arena.dupe(u8, b) else null)
        else
            null,
        // T4274: shown under the pane header. Written only when true, so a
        // manifest without a shown banner reads exactly as before.
        .banner_shown = if (surface.banner_shown and surface.banner_text != null) true else null,
        // Recorded unconditionally: it must survive even for a leaf with no
        // session (a fresh OPEN still keeps the id its shell was baked with).
        .pane_id = try arena.dupe(u8, surface.paneId()),
        .screen_snapshot = snap.data,
        .screen_snapshot_offset = snap.offset,
        // T3176: a title the user typed stays pinned across a relaunch, and
        // the pane keeps its tint (Mac dd77885aa). `title_from_terminal` is
        // non-null exactly while a manual title is held (`setUserTitle`).
        .title_set_by_user = if (surface.title_from_terminal != null) true else null,
        .tint = if (surface.background_tint) |rgb| tint: {
            var buf: [7]u8 = undefined;
            break :tint try arena.dupe(u8, color_math.hexString(rgb, &buf));
        } else null,
        // T3755: the shell the pane was opened on, so a restore that has to
        // open a fresh shell opens this one. A pane on another machine runs
        // that machine's shells, which this list does not name.
        .shell = if (surface.parent_window.remote_dialed != null)
            null
        else if (surface.shellSpec()) |s| try arena.dupe(u8, s) else null,
    };
}

/// Where one terminal leaf's shell is sitting, for the manifest (T752), or null
/// when the pane has no directory to record.
///
/// Same two readers `+list` uses, in the same order and for the same reasons
/// (T111b/T185): the OS-level cwd of the shell process first — the live answer
/// for a shell that never reports OSC 7, `cmd.exe` above all, whose cached pwd
/// is frozen at its STARTING directory and would record a `cd`-away pane in the
/// wrong place — then the pushed OSC-7 cache. Neither takes a terminal mutex, so
/// a capture costs the same on a flooded pane as on an idle one: this runs on
/// the UI thread on every topology change, which is the one place T412 measured
/// a capture freezing the window.
///
/// `livePwd` answers only for a pane whose shell is on THIS box (a local exec
/// pane, or one riding the local persistence agent), which is exactly right: the
/// recorded value must be native to the machine that runs the pane, and for a
/// cross-machine pane that is the remote's own OSC-7 report.
pub fn captureLeafWorkingDirectory(arena: Allocator, surface: *Surface) !?[]const u8 {
    // T3755: a WSL pane's process is `wsl.exe`, whose OS-level cwd is the
    // Windows folder it was started in, not where the user is inside the
    // distro. The distro's own OSC 7 report is the answer there, and only a
    // Linux path is one (`restart_shell.restoredCwd` takes nothing else) -
    // recorded in its Linux spelling, since the core flips its separators.
    if (surface.shellSpec()) |spec| if (restart_shell.isWslSpec(spec)) {
        const reported = surface.pwd orelse return null;
        const linux = try restart_shell.linuxPathOf(arena, reported) orelse return null;
        return try arena.dupe(u8, linux);
    };
    if (surface.livePwd(arena)) |live| {
        if (live.len > 0) return live;
    }
    const cached = surface.pwd orelse return null;
    if (cached.len == 0) return null;
    return try arena.dupe(u8, cached);
}

/// One leaf's captured WP-D3 pair, base64'd and ready for the manifest. Both
/// null ⇒ this pane records no snapshot and restores the pre-T109 way.
pub const CapturedSnapshot = struct { data: ?[]const u8 = null, offset: ?u64 = null };

/// Whether a layout capture must re-dump each pane's SCREEN, or may carry
/// forward what the pane last recorded (T412).
///
/// The screen dump is the expensive half of a sync and it is paid on the UI
/// thread: measured on this box, eight panes printing continuously cost
/// **991 ms** per capture, because `sessionSnapshot` takes each pane's
/// `renderer_state.mutex` and the IO thread holds it while feeding output. Most
/// triggers do not need a fresh one — a window drag (T220), a tab, a split, a
/// rename, a banner all move the TOPOLOGY and leave the content alone — so they
/// ask for `.reuse` and the sync costs milliseconds instead.
///
/// `.fresh` belongs to the two triggers whose subject IS the screen: the T922
/// refresh WHEN THE PANES WENT QUIET (so it pays the idle price, not the
/// flooded one), and the quit / end-session flush, which is the authoritative
/// last write before the app goes away.
///
/// `.fresh_bounded` is the third one, and it exists because the refresh's
/// 30-second ceiling only ever fires while the panes are flooding — so that one
/// caller paid the 991 ms worst case every single time, which is a full second
/// of frozen window every half minute for anyone running a long build (T1311).
/// It re-dumps too, but it will not queue behind the IO thread and it will not
/// spend more than a frame: a pane whose renderer mutex is busy, or that the
/// pass ran out of time to reach, carries its cached screen forward and is
/// picked up by the next tick two seconds later. Every pane still gets a fresh
/// screen; the cost is spread over ticks instead of taken in one freeze.
///
/// Reuse is never "restore blank": a pane with nothing cached — one created
/// since the last full capture — falls through and captures fresh, bounded pass
/// or not.
pub const ScreenCapture = enum { fresh, fresh_bounded, reuse };

/// The WP-D3 snapshot pair for one terminal leaf (T109): the pane's structured
/// VT screen repaint, base64'd into `arena`, plus the absolute agent-stream byte
/// offset it reflects.
///
/// Both null is the normal, harmless answer for a local exec pane, a pane whose
/// core surface is not up yet, and a fresh pane that has applied nothing — the
/// core's `sessionSnapshot` decides all three, so this stays the one place that
/// asks. Both null is ALSO the answer when the capture errors or the budget
/// refuses the pane: a snapshot is an optimization on top of a restore that
/// already works, so it must never be able to fail the capture it rides in.
pub fn captureLeafSnapshot(
    self: *App,
    arena: Allocator,
    surface: *Surface,
    budget: *session_layout.SnapshotBudget,
    screens: ScreenCapture,
) !CapturedSnapshot {
    const none: CapturedSnapshot = .{};
    if (!surface.core_surface_ready) return none;

    // T412: reuse what this pane last recorded, when the trigger says the
    // content cannot have changed and there IS something to reuse. This is the
    // whole saving — see `Surface.last_snapshot`.
    if (screens == .reuse) {
        if (surface.last_snapshot != null) return self.reuseLeafSnapshot(arena, surface, budget);
    }

    // T1311: a bounded round re-dumps only what it still owes, and only while
    // it has frame left. Both tests need a cached screen to fall back on; a
    // pane without one always captures, however busy it is, because the
    // alternative is restoring it blank.
    if (screens == .fresh_bounded and surface.last_snapshot != null) {
        // Already refreshed since this round began: current, and re-dumping it
        // would spend the round's frame on a pane that owes nothing.
        if (surface.last_snapshot_ms >= self.layout_round_ms)
            return self.reuseLeafSnapshot(arena, surface, budget);
        if (std.time.milliTimestamp() >= self.layout_capture_deadline_ms) {
            self.layout_capture_deferred += 1;
            return self.reuseLeafSnapshot(arena, surface, budget);
        }
    }

    const snap = (if (screens == .fresh_bounded and surface.last_snapshot != null)
        surface.core_surface.sessionSnapshotTimeout(arena, LAYOUT_CAPTURE_LOCK_NS) catch |err| {
            if (err == error.WouldBlock) {
                // The IO thread is mid-chunk. Nothing is wrong and nothing is
                // lost: this pane keeps the screen it has and the next tick
                // asks again.
                self.layout_capture_deferred += 1;
                return self.reuseLeafSnapshot(arena, surface, budget);
            }
            log.warn("session-layout: screen snapshot failed err={}", .{err});
            return none;
        }
    else
        surface.core_surface.sessionSnapshot(arena) catch |err| {
            log.warn("session-layout: screen snapshot failed err={}", .{err});
            return none;
        }) orelse return none;
    const encoder = std.base64.standard.Encoder;
    const encoded_len = encoder.calcSize(snap.data.len);
    if (!budget.take(encoded_len)) {
        log.info(
            "session-layout: screen snapshot dropped, over budget bytes={d}",
            .{encoded_len},
        );
        return none;
    }
    const buf = try arena.alloc(u8, encoded_len);
    const encoded = encoder.encode(buf, snap.data);

    // Remember it for the next reuse. The arena copy dies with this capture, so
    // the cache owns its own gpa-allocated bytes. A failed dupe simply leaves
    // the previous cache in place: this is an optimization, and it must never
    // be able to fail the capture it rides in.
    const gpa = self.core_app.alloc;
    if (gpa.dupe(u8, encoded)) |kept| {
        if (surface.last_snapshot) |old| gpa.free(old);
        surface.last_snapshot = kept;
        surface.last_snapshot_offset = snap.byte_offset;
        // T1311: which round this pane has been reached in.
        surface.last_snapshot_ms = std.time.milliTimestamp();
    } else |_| {}

    return .{ .data = encoded, .offset = snap.byte_offset };
}

/// Hand this pane's CACHED screen to the capture that asked for it, through the
/// arena and the snapshot budget (T412/T1311). The caller has already decided
/// that reusing is right; this owns only the copy.
pub fn reuseLeafSnapshot(
    self: *App,
    arena: Allocator,
    surface: *Surface,
    budget: *session_layout.SnapshotBudget,
) !CapturedSnapshot {
    _ = self;
    const cached = surface.last_snapshot orelse return .{};
    if (!budget.take(cached.len)) return .{};
    return .{
        .data = try arena.dupe(u8, cached),
        .offset = surface.last_snapshot_offset,
    };
}

/// Capture one VIEWER leaf's restore metadata (T90h). A viewer owns no agent
/// session, so `session_id` stays null and the four additive `kind`/`viewer_*`
/// fields carry everything a restore needs: what to navigate to, what Home
/// means, and which directory the pane came from.
///
/// The IPC name is captured for the same reason a terminal's is — a pane opened
/// as `+split --name=doc` must still answer to `doc` after a relaunch.
///
/// The TITLE is deliberately NOT captured: a viewer derives its name from its
/// location (file basename, or the document title a website reports), so
/// re-opening produces it again, and a recorded one would only go stale.
pub fn captureViewerLeaf(
    self: *App,
    arena: Allocator,
    pane: *PaneView,
) !session_layout.Leaf {
    const view = pane.viewer().?;
    // T1410: the `+list` fallback (the pane's own id) is not a name.
    const ipc_name = session_layout.paneNameToRecord(self.ipcNameOf(.{ .pane = pane }), pane.paneId());
    return .{
        .kind = session_layout.kind_viewer,
        .pane_id = try arena.dupe(u8, pane.paneId()),
        .ipc_name = if (ipc_name) |n| try arena.dupe(u8, n) else null,
        .viewer_location = if (view.location) |loc| try arena.dupe(u8, loc) else null,
        .viewer_home_location = if (view.home_location) |loc|
            try arena.dupe(u8, loc)
        else
            null,
        .viewer_origin_directory = if (view.origin_directory) |dir|
            try arena.dupe(u8, dir)
        else
            null,
    };
}

/// A pinned tab title (T92) as UTF-8, or null when there is none to record.
pub fn captureTabTitle(arena: Allocator, win: *Window, ti: usize) !?[]const u8 {
    const len = win.tab_title_lens[ti];
    if (len == 0) return null;
    return try std.unicode.utf16LeToUtf8Alloc(arena, win.tab_titles[ti][0..len]);
}

/// Build the manifest `File` from live state into `arena` (T89f). Excludes
/// cross-machine (`remote_dialed`) windows — those are the remote-reconnect
/// path (T56), not local re-attach — and quick terminals (not restorable). The
/// flat `nodes` array is a 1:1 copy of the `SplitTree` node array, so child
/// handles carry over as indices unchanged. Caller frees `arena` after writing.
pub fn captureSessionLayout(
    self: *App,
    arena: Allocator,
    pending: *bool,
    /// T412: where the snapshot bytes this capture spent are reported, for the
    /// cost line. Optional because only the debounced sync measures itself —
    /// the recovery path has one caller and no budget of its own to read.
    budget_used: ?*usize,
    screens: ScreenCapture,
) !session_layout.File {
    var windows: std.ArrayList(session_layout.Window) = .empty;
    // T109: one budget for the WHOLE file, spent in tree order, so the encoded
    // snapshots can never crowd the topology past `max_file_bytes` (which would
    // fail the next load outright and cost the user every window).
    var snapshot_budget: session_layout.SnapshotBudget = .{};
    defer if (budget_used) |out| {
        out.* = snapshot_budget.used;
    };
    // T3187: in single-window mode the window in front is the workspace on
    // show, wherever it sits in the list.
    var on_show: ?usize = null;
    for (self.windows.items, 0..) |win, wi| {
        if (win.is_quick_terminal) continue;
        if (win.remote_dialed != null) continue;
        if (win.tab_count == 0) continue;

        if (self.workspaces.active) |a| if (a == win) {
            on_show = windows.items.len;
        };
        try windows.append(arena, try self.captureWindow(arena, win, wi, &snapshot_budget, pending, screens));
    }
    // T3137 (Mac 3f772a2f0): mark the window that was in front, so a restore
    // in either lineage brings it back in front - in single mode, on show.
    session_layout.markFrontmostOnShow(windows.items, on_show);
    return .{ .windows = try windows.toOwnedSlice(arena) };
}

/// Capture ONE live window as a manifest entry: its tabs, their split-tree node
/// arrays (a 1:1 copy, so child handles carry over as indices), presentation
/// state and outer frame.
///
/// Split out of `captureSessionLayout` for T366: the remote-reconnect swap
/// rebuilds exactly one CROSS-MACHINE window, which that walk deliberately skips
/// — but the thing it needs captured is the same thing, node for node, and a
/// second capture written beside this one would drift the first time a field is
/// added to a leaf.
pub fn captureWindow(
    self: *App,
    arena: Allocator,
    win: *Window,
    wi: usize,
    snapshot_budget: *session_layout.SnapshotBudget,
    pending: *bool,
    screens: ScreenCapture,
) !session_layout.Window {
    const tabs = try arena.alloc(session_layout.Tab, win.tab_count);
    for (0..win.tab_count) |ti| {
        const tree = &win.tab_trees[ti];
        const nodes = try arena.alloc(session_layout.Node, tree.nodes.len);
        for (tree.nodes, 0..) |node, ni| {
            nodes[ni] = switch (node) {
                .leaf => |pane| leaf: {
                    // A viewer leaf has no agent session to capture: what
                    // restores it is its own location, so the four additive
                    // viewer fields ARE its restore metadata (T90h).
                    const surface = pane.surface() orelse break :leaf .{
                        .leaf = try captureViewerLeaf(self, arena, pane),
                    };
                    const leaf = try self.captureLeaf(arena, surface, snapshot_budget, screens);
                    // No id yet but this leaf is EXPECTED to be agent-backed
                    // (its window rides the local agent, or the surface's
                    // remote backend is already wired) ⇒ the OPEN is still in
                    // flight; ask syncSessionLayout to retry so the id gets
                    // recorded. `local_agent_conn` is set before the first
                    // surface/capture, so this catches the startup pane whose
                    // remote_conn isn't attached at the very first write.
                    if (leaf.session_id == null and
                        (surface.remote_conn != null or win.local_agent_conn != null))
                        pending.* = true;
                    break :leaf .{ .leaf = leaf };
                },
                .split => |sp| .{ .split = .{
                    .layout = @tagName(sp.layout),
                    .ratio = @floatCast(sp.ratio),
                    .left = @intFromEnum(sp.left),
                    .right = @intFromEnum(sp.right),
                } },
            };
            // T1838: the stash is layout, and lives nowhere but here. Both
            // leaf kinds can be stashed, so it is recorded after the switch.
            if (nodes[ni].leaf) |*lf| switch (node) {
                .leaf => |pane| {
                    lf.stash_index = pane_stash.recordedIndex(tree.*, pane);
                    // T4306: a pane tab's group, place and on-show mark.
                    if (pane_tabs.recordedMark(tree.*, pane)) |m| lf.pane_tab = .{
                        .group = m.group,
                        .index = m.index,
                        .active = m.active,
                    };
                },
                .split => {},
            };
        }
        const color = win.tab_colors[ti];
        tabs[ti] = .{
            .nodes = nodes,
            // The tab identity that survives this app run (T1048): what
            // in-place recovery pairs on, instead of counting positions in a
            // list that can move while the re-dial blocks.
            .uuid = try arena.dupe(u8, win.tabUuid(ti)),
            .color = if (color == .none) null else @tagName(color),
            // T2590: only a dragged divider is recorded; an untouched tab
            // follows `macos-hero-carousel-width` / `-ratio` again after a
            // restore (T3131).
            .hero_ratio = if (win.tab_hero_resized[ti]) win.tab_hero_ratio[ti] else null,
            .title = if (win.tab_title_pinned[ti])
                try captureTabTitle(arena, win, ti)
            else
                null,
            .active = ti == win.active_tab,
            // T3126: the rows the user collapsed into blades, and the focus
            // history, so a relaunch keeps every blade a blade.
            .pane_stack = win.stackPersisted(arena, ti),
        };
    }

    // A parked workspace has no window of its own; its frame is the shared
    // window's (T3187, Mac "a parked workspace's `frame` is the window's"), so
    // the manifest read in `separate` mode is windows at one frame.
    const frame_hwnd = win.layoutHwnd();
    const frame_max = captureFrame(frame_hwnd);
    return .{
        .id = if (win.ipc_name) |n|
            try arena.dupe(u8, n)
        else
            try std.fmt.allocPrint(arena, "win-{d}", .{wi}),
        // The identity that survives this app run (T338). `id` above does
        // not: both spellings restart per process.
        .uuid = try arena.dupe(u8, win.layoutUuid()),
        .frame = frame_max.frame,
        // Only meaningful next to a frame it can convert; a frameless capture
        // records nothing rather than a stray metric.
        .primary_screen_height = if (frame_max.frame != null) primaryScreenHeight() else null,
        // T1971: the scale those pixels were measured at, so a restore onto a
        // desktop at another scale (an RDP reconnect) converts the size.
        .frame_dpi = if (frame_max.frame != null) windowDpi(frame_hwnd) else null,
        .maximized = frame_max.maximized,
        .title_override = if (win.title_override) |t| try arena.dupe(u8, t) else null,
        .title_set_by_user = window_title_owner.persisted(win.title_override, win.title_set_by_user),
        .ipc_name = if (win.ipc_name) |n| try arena.dupe(u8, n) else null,
        .active_tab = @intCast(win.active_tab),
        .tabs = tabs,
        .desk_variant = if (win.desk_variant) |v| v.seed else null,
        // Written under its pre-T2289 name, as Mac writes it: pinned WAS expanded.
        .pane_sidebar_pinned = win.pane_sidebar_expanded,
        .pane_sidebar_hidden = win.pane_sidebar_hidden,
        .pane_sidebar_order = try captureSidebarOrder(arena, win),
        // T1163: which window the next launch brings back first.
        .last_focused_ms = restore_pacing.recordedStamp(win.last_activated_ms),
    };
}

/// The pane sidebar's own order (T2302), copied out of the window: only the
/// panes it still holds, and null until the first reorder.
pub fn captureSidebarOrder(arena: Allocator, win: *Window) !?[]const []const u8 {
    var buf: [pane_sidebar_order.max_ids][]const u8 = undefined;
    const live = win.paneSidebarOrderLive(&buf) orelse return null;
    const out = try arena.alloc([]const u8, live.len);
    for (live, 0..) |id, i| out[i] = try arena.dupe(u8, id);
    return out;
}

/// Capture ONE window on its own, with a fresh snapshot budget (T366). The
/// remote-reconnect swap's entry into the shared capture above: it rebuilds a
/// single window, so the whole-file budget that keeps a manifest under
/// `max_file_bytes` has nothing to share with, and nothing here is written to
/// disk — the capture is consumed in the same call stack.
pub fn captureOneWindow(
    self: *App,
    arena: Allocator,
    win: *Window,
    index: usize,
) !session_layout.Window {
    var budget: session_layout.SnapshotBudget = .{};
    var pending = false;
    return self.captureWindow(arena, win, index, &budget, &pending, .fresh);
}

/// Bounded wall-clock budget for the launch-time liveness probe (`LIST_SESSIONS`
/// on the local agent). A healthy agent answers in single-digit ms; a wedged one
/// times out and restore proceeds treating liveness as UNKNOWN (attempt ATTACH,
/// never drop) rather than hanging startup.
pub const restore_probe_timeout_ns: u64 = 2000 * std.time.ns_per_ms;

/// How long launch restore will wait for the agent's ATTACHED flags to settle
/// before treating them as the truth (T851), and how long it sleeps between
/// re-probes. Only paid when a window this launch would restore reads as held
/// by a live viewer — i.e. after a crash whose cleanup has not landed yet, or
/// when a second instance of this lineage really is running. The budget is the
/// crash side's guarantee: it must comfortably outlast the agent noticing a
/// dead client's broken pipe (milliseconds in practice), because the cost of
/// being too impatient there is a launch that recovers nothing.
pub const restore_attach_settle_budget_ns: u64 = 2000 * std.time.ns_per_ms;
pub const restore_attach_settle_interval_ns: u64 = 200 * std.time.ns_per_ms;

/// The liveness probe every rebuild takes before replaying a topology: the
/// agent's roster, plus the set of session ids we will ATTACH (alive, or a
/// relaunchable tombstone).
///
/// `set` being null is NOT the same as an empty set. Null means the probe
/// itself failed — liveness UNKNOWN, so attempt every leaf rather than drop a
/// window over a transport fault. An empty set means the agent answered and owns
/// nothing, which really does mean nothing is attachable.
///
/// The set BORROWS its keys from `roster`, so the two are freed together and
/// neither may outlive this struct.
pub const AttachProbe = struct {
    roster: ?remote_connection.OwnedSessions = null,
    set: ?std.StringHashMap(void) = null,
    /// The sessions a LIVE viewer is currently bound to, and which `set`
    /// therefore does NOT list (empty under `.attachable`). Borrows its keys
    /// from `roster` exactly as `set` does.
    held: ?std.StringHashMap(void) = null,

    /// What "attachable" means for THIS probe.
    ///
    /// `.attachable` is the historical rule: alive or a relaunchable tombstone.
    /// It is what the REMOTE paths keep, because across a network our own
    /// attach can outlive the connection that made it (a half-open TCP the peer
    /// has not reaped), so "the roster says attached" there is not evidence
    /// that somebody else is holding the session, and withholding on it would
    /// refuse to restore our OWN sessions. Nothing adjudicates it wire-side
    /// either: the agent takes the newest attach and never reports who held it
    /// (T703), so the remote arms accept the steal and T1506 tracks telling the
    /// loser about it.
    ///
    /// `.skip_live_holders` additionally excludes every session the agent
    /// reports as ATTACHED (T851). The agent rebinds a session to the newest
    /// attach, so attaching to a session another running app already holds does
    /// not share it — it steals it, and the first app's pane becomes a frozen
    /// picture (T652's attached-is-not-alive, from the other side). Locally the
    /// evidence is good: an app that dies drops its named pipe, the agent's
    /// `detachAll` clears `bound` on the broken connection, and the flag is
    /// accurate again within milliseconds. The caller still owns the RACE
    /// (a relaunch that beats that cleanup) — see the settle loop in
    /// `restoreSessionLayout`.
    pub const Policy = enum { attachable, skip_live_holders };

    pub fn take(gpa: Allocator, conn: *remote_connection.Connection, policy: Policy) AttachProbe {
        // A TEST SEAM (T657), and it earns its place the way T469's two did.
        // The probe is what normally spares a stale leaf an ATTACH it cannot
        // win: a session the roster does not list gets `session_id = null` and
        // OPENs fresh. So the refused-ATTACH path this build now explains is
        // the one taken when the probe DID NOT LAND — a real production case
        // (a slow or wedged agent past `restore_probe_timeout_ns`), and one an
        // acceptance script otherwise cannot produce from a single tree
        // without racing the agent. Forcing the tri-state to UNKNOWN
        // reproduces exactly that branch, deterministically, with no other
        // behavior changed.
        //
        // Unset (every real launch) leaves the code below byte-identical.
        if (std.process.getEnvVarOwned(gpa, "GHOZTTY_RESTORE_PROBE_UNKNOWN")) |v| {
            defer gpa.free(v);
            if (v.len > 0 and !std.mem.eql(u8, v, "0")) {
                log.warn("session-restore: liveness probe forced UNKNOWN by GHOZTTY_RESTORE_PROBE_UNKNOWN", .{});
                return .{};
            }
        } else |_| {}
        const roster = conn.requestSessions(restore_probe_timeout_ns) catch |err| {
            log.warn("session-restore: liveness probe failed err={} (treating as unknown)", .{err});
            return .{};
        };
        return .fromRoster(gpa, roster, policy);
    }

    /// Build the probe from a roster that was ALREADY fetched, taking ownership
    /// of it. The remote-reconnect swap (T366) runs its `LIST_SESSIONS` on the
    /// redial worker — the whole point of that thread is that the GUI never
    /// blocks on a machine that may be gone — so by the time the decision is
    /// made the blocking half has happened. A null roster is a FAILED probe and
    /// keeps the tri-state's "unknown ⇒ attempt every leaf" meaning.
    pub fn fromRoster(
        gpa: Allocator,
        roster: ?remote_connection.OwnedSessions,
        policy: Policy,
    ) AttachProbe {
        var self: AttachProbe = .{ .roster = roster };
        const r = roster orelse return self;
        var m = std.StringHashMap(void).init(gpa);
        var h = std.StringHashMap(void).init(gpa);
        for (r.sessions) |sess| {
            if (!(sess.alive or sess.relaunchable)) continue;
            // A live viewer holds it: attaching would take it away from them
            // (T851). Recorded rather than merely dropped, so the caller can
            // tell "somebody else has this window" from "these sessions are
            // gone" — two drops that mean opposite things.
            if (policy == .skip_live_holders and sess.alive and sess.attached) {
                h.put(sess.id, {}) catch {};
                continue;
            }
            m.put(sess.id, {}) catch {};
        }
        self.set = m;
        self.held = h;
        return self;
    }

    /// The probe for a launch with NO agent connection (T398). An EMPTY set,
    /// deliberately not a null one: with no agent nothing CAN be attached, and
    /// that is KNOWN rather than unknown. The difference is the whole liveness
    /// tri-state — a null here would read as "probe failed, attempt every leaf"
    /// and rebuild terminal-only windows as walls of fresh shells, which is
    /// exactly what the never-all-dead rule refuses to do.
    pub fn agentless(gpa: Allocator) AttachProbe {
        return .{ .set = std.StringHashMap(void).init(gpa) };
    }

    /// What the restore helpers take: null ⇒ unknown ⇒ attempt every leaf.
    pub fn attachSet(self: *const AttachProbe) ?*const std.StringHashMap(void) {
        return if (self.set) |*m| m else null;
    }

    /// The sessions withheld because a live viewer holds them, or null when the
    /// probe never landed. Null and empty mean the same thing to every reader
    /// here (nothing is held), unlike `attachSet`.
    pub fn heldSet(self: *const AttachProbe) ?*const std.StringHashMap(void) {
        return if (self.held) |*m| m else null;
    }

    /// Whether the agent that answered still owns `id`. Tri-state, and the
    /// caller must keep it that way: null means the probe never landed, which
    /// is NOT "the session is gone" (T366 reads it as "attempt anyway").
    pub fn owns(self: *const AttachProbe, id: []const u8) ?bool {
        const m = self.set orelse return null;
        return m.contains(id);
    }

    /// Read the roster again on `conn`, a link that took this probe's place
    /// (T4670). False ⇒ it did not land and nothing changed: an unknown roster
    /// would have the caller attempt every session, held ones included.
    pub fn refresh(self: *AttachProbe, gpa: Allocator, conn: *remote_connection.Connection) bool {
        const next = take(gpa, conn, .skip_live_holders);
        if (next.roster == null) return false;
        self.succeedBy(next);
        return true;
    }

    /// Replace this probe with `next`, keeping every session this one saw a
    /// live viewer holding withheld. A new agent starts with nobody bound, and
    /// the instance that was showing those sessions takes seconds to come back
    /// for them (its own settle watch): until then they read as free, and
    /// attaching would take them off its screen.
    fn succeedBy(self: *AttachProbe, next: AttachProbe) void {
        var fresh = next;
        if (self.held) |was| {
            var it = was.keyIterator();
            while (it.next()) |id| fresh.withhold(id.*);
        }
        self.deinit();
        self.* = fresh;
    }

    /// Treat `id` as held by a live viewer although this roster shows it free.
    /// `id` may be freed afterwards: the key kept is this roster's own.
    pub fn withhold(self: *AttachProbe, id: []const u8) void {
        if (self.set) |*set| if (self.held) |*held| {
            const own = set.getKey(id) orelse return;
            held.put(own, {}) catch {};
            _ = set.remove(own);
        };
    }

    pub fn deinit(self: *AttachProbe) void {
        if (self.set) |*m| m.deinit();
        if (self.held) |*m| m.deinit();
        if (self.roster) |*s| s.deinit();
    }
};

pub fn testRoster(gpa: Allocator, rows: []const struct { []const u8, bool }) !remote_connection.OwnedSessions {
    const out = try gpa.alloc(remote_connection.OwnedSession, rows.len);
    for (rows, out) |row, *s| s.* = .{
        .id = try gpa.dupe(u8, row[0]),
        .alive = true,
        .exit_code = null,
        .attached = row[1],
        .activity = try gpa.dupe(u8, "idle"),
        .pid = 1,
        .title = null,
        .cwd = null,
        .argv = null,
        .created_at = 0,
        .last_activity = 0,
        .pinned = true,
    };
    return .{ .sessions = out, .alloc = gpa };
}

test "T4670: a session another instance held stays withheld on the successor's roster" {
    const gpa = std.testing.allocator;
    var probe = AttachProbe.fromRoster(gpa, try testRoster(gpa, &.{
        .{ "ours", false }, .{ "theirs", true }, .{ "ended", true },
    }), .skip_live_holders);
    defer probe.deinit();

    // The new agent has nobody bound yet, so `theirs` reads as free.
    probe.succeedBy(.fromRoster(gpa, try testRoster(gpa, &.{
        .{ "ours", false }, .{ "theirs", false }, .{ "new", false },
    }), .skip_live_holders));
    try std.testing.expect(probe.attachSet().?.contains("ours"));
    try std.testing.expect(probe.attachSet().?.contains("new"));
    try std.testing.expect(!probe.attachSet().?.contains("theirs"));
    try std.testing.expect(probe.heldSet().?.contains("theirs"));
    // One the successor does not know is gone, not held.
    try std.testing.expect(!probe.heldSet().?.contains("ended"));

    // And it holds across a second replacement (the first roster is freed).
    probe.succeedBy(.fromRoster(gpa, try testRoster(gpa, &.{
        .{ "ours", false }, .{ "theirs", false },
    }), .skip_live_holders));
    try std.testing.expect(!probe.attachSet().?.contains("theirs"));
    try std.testing.expect(probe.heldSet().?.contains("theirs"));
}

/// The session id one restored leaf will ATTACH to: its recorded id iff the
/// roster says attachable (alive or a relaunchable tombstone), or the roster is
/// UNKNOWN (probe failed, so attempt). Null for a viewer leaf (owns no
/// session), an id-less leaf (re-opens fresh), or a positively-gone session.
/// This is THE attach rule — `restoreAttachOverride` applies it and the T411
/// gap counter mirrors it, so the two cannot drift.
pub fn leafAttachSessionId(
    leaf: session_layout.Leaf,
    attach: ?*const std.StringHashMap(void),
) ?[]const u8 {
    if (leaf.isViewer()) return null;
    const sid = leaf.session_id orelse return null;
    if (attach) |a| {
        if (!a.contains(sid)) return null;
    }
    return sid;
}

/// Record every session id a restored window's leaves ATTACH to (T411): keys go
/// into `attached` (borrowed from the manifest arena, which outlives the
/// caller's use) and `panes` counts the attaching leaves. Fresh re-opens and
/// viewers are not counted — they hold no agent session, so they cannot
/// account for one.
pub fn collectAttachedLeaves(
    win: session_layout.Window,
    attach: ?*const std.StringHashMap(void),
    attached: *std.StringHashMap(void),
    panes: *usize,
) void {
    for (win.tabs) |tab| {
        for (tab.nodes) |node| {
            const leaf = node.leaf orelse continue;
            const sid = leafAttachSessionId(leaf, attach) orelse continue;
            attached.put(sid, {}) catch {};
            panes.* += 1;
        }
    }
}

/// One line per restored TERMINAL pane that recorded a session (T4089): which
/// pane, which session, what the agent's roster said about it, and what the
/// pane does. The summary line counts only what attached, so a pane that lost
/// its session (the user's "everything came back except the main Claude
/// session") left no trace of which pane it was or why. A lost one logs at
/// warn. Viewers and id-less leaves own no session and log nothing.
pub fn logPaneRestoreVerdicts(
    win: session_layout.Window,
    attach: ?*const std.StringHashMap(void),
    roster: ?[]const remote_connection.OwnedSession,
) void {
    for (win.tabs) |tab| {
        for (tab.nodes) |node| {
            const leaf = node.leaf orelse continue;
            if (leaf.isViewer()) continue;
            const sid = leaf.session_id orelse continue;
            const v = restore_pane_verdict.verdict(remote_connection.OwnedSession, sid, roster, attach);
            const fmt = "session-restore: pane {s} in '{s}' session={s}: {s} (pid={d} holder={s} exit={?d})";
            const args = .{
                leaf.pane_id orelse "-",
                win.id,
                sid,
                v.describe(),
                v.pid,
                if (v.kind == .fresh_absent or v.kind == .attempt_unknown) "-" else if (v.holder_backed) "yes" else "no",
                v.exit_code,
            };
            if (v.lost()) log.warn(fmt, args) else log.info(fmt, args);
        }
    }
}

/// How many of the agent's LIVE sessions no restored pane attached to (T411).
/// A live pinned session outside the layout is invisible otherwise — the reaper
/// is (correctly) not allowed to touch it, so it holds a slot and a real shell
/// forever unless someone notices. Tombstones and exited sessions are not
/// counted: they are T278's problem, not a running process.
pub fn countUnattachedLive(
    sessions: []const remote_connection.OwnedSession,
    attached: *const std.StringHashMap(void),
) usize {
    var n: usize = 0;
    for (sessions) |s| {
        // A session another running app holds is not an orphan and never was
        // the gap this counter reports (T851): somebody is looking at it. Only
        // a session NOBODY is bound to — including us, once this restore's
        // attaches are counted — is the invisible pinned shell worth a warning.
        if (s.alive and !s.attached and !attached.contains(s.id)) n += 1;
    }
    return n;
}

test "leafAttachSessionId applies the one attach rule (T411 counts what restore attaches)" {
    var set = std.StringHashMap(void).init(std.testing.allocator);
    defer set.deinit();
    try set.put("alive-1", {});

    // In the roster: attach.
    try std.testing.expectEqualStrings(
        "alive-1",
        leafAttachSessionId(.{ .session_id = "alive-1" }, &set).?,
    );
    // Positively gone: fresh re-open, no session accounted for.
    try std.testing.expect(leafAttachSessionId(.{ .session_id = "gone-1" }, &set) == null);
    // Roster UNKNOWN (probe failed): attempt the recorded id.
    try std.testing.expectEqualStrings(
        "gone-1",
        leafAttachSessionId(.{ .session_id = "gone-1" }, null).?,
    );
    // Viewer and id-less leaves own no session either way.
    try std.testing.expect(
        leafAttachSessionId(.{ .kind = "viewer", .session_id = "alive-1" }, &set) == null,
    );
    try std.testing.expect(leafAttachSessionId(.{}, &set) == null);
}

test "AttachProbe.skip_live_holders withholds sessions a live viewer holds (T851)" {
    const alloc = std.testing.allocator;

    // A roster with one of each: a session another running app is attached to,
    // an orphaned live one, a relaunchable tombstone, and a genuinely-exited
    // session. The middle two are what a second launch may take; the first is
    // somebody's screen and the last is gone.
    //
    // The probe OWNS the roster it is handed and `deinit` frees every string in
    // it, so each row is built with duped ones — a literal here would be a free
    // of static memory the moment the probe is torn down.
    const Row = struct {
        id: []const u8,
        alive: bool,
        attached: bool,
        relaunchable: bool = false,
        exit_code: ?i64 = null,
    };
    const spec = [_]Row{
        .{ .id = "held-1", .alive = true, .attached = true },
        .{ .id = "orphan-1", .alive = true, .attached = false },
        .{ .id = "tomb-1", .alive = false, .attached = false, .relaunchable = true },
        .{ .id = "gone-1", .alive = false, .attached = false, .exit_code = 0 },
    };
    const build = struct {
        fn roster(a: Allocator, rows: []const Row) !remote_connection.OwnedSessions {
            const out = try a.alloc(remote_connection.OwnedSession, rows.len);
            for (rows, 0..) |r, i| out[i] = .{
                .id = try a.dupe(u8, r.id),
                .alive = r.alive,
                .exit_code = r.exit_code,
                .attached = r.attached,
                .activity = try a.dupe(u8, "idle"),
                .pid = 0,
                .title = null,
                .cwd = null,
                .argv = null,
                .created_at = 0,
                .last_activity = 0,
                .pinned = false,
                .relaunchable = r.relaunchable,
            };
            return .{ .sessions = out, .alloc = a };
        }
    }.roster;

    var probe = AttachProbe.fromRoster(alloc, try build(alloc, &spec), .skip_live_holders);
    defer probe.deinit();
    const set = probe.attachSet().?;
    try std.testing.expect(!set.contains("held-1"));
    try std.testing.expect(set.contains("orphan-1"));
    try std.testing.expect(set.contains("tomb-1"));
    try std.testing.expect(!set.contains("gone-1"));
    // Held is recorded, not merely dropped: the caller must be able to tell
    // "somebody has this" from "this is gone".
    const held = probe.heldSet().?;
    try std.testing.expect(held.contains("held-1"));
    try std.testing.expect(!held.contains("orphan-1"));
    try std.testing.expect(!held.contains("gone-1"));

    // The remote arms keep the old rule verbatim: an attached session is still
    // attachable there, because the flag may be our own un-reaped connection.
    var plain = AttachProbe.fromRoster(alloc, try build(alloc, &spec), .attachable);
    defer plain.deinit();
    try std.testing.expect(plain.attachSet().?.contains("held-1"));
    try std.testing.expectEqual(@as(u32, 0), plain.heldSet().?.count());
}

test "countUnattachedLive ignores sessions another viewer holds (T411/T851)" {
    const alloc = std.testing.allocator;
    var attached = std.StringHashMap(void).init(alloc);
    defer attached.deinit();
    try attached.put("mine-1", {});

    const rows = [_]remote_connection.OwnedSession{
        // Attached by this restore: accounted for.
        .{ .id = "mine-1", .alive = true, .exit_code = null, .attached = false, .activity = "idle", .pid = 1, .title = null, .cwd = null, .argv = null, .created_at = 0, .last_activity = 0, .pinned = false },
        // Held by another running app: not an orphan, so not a gap.
        .{ .id = "held-1", .alive = true, .exit_code = null, .attached = true, .activity = "idle", .pid = 2, .title = null, .cwd = null, .argv = null, .created_at = 0, .last_activity = 0, .pinned = false },
        // Nobody's: the one the counter exists to report.
        .{ .id = "orphan-1", .alive = true, .exit_code = null, .attached = false, .activity = "idle", .pid = 3, .title = null, .cwd = null, .argv = null, .created_at = 0, .last_activity = 0, .pinned = false },
        // Dead: T278's problem, never counted.
        .{ .id = "gone-1", .alive = false, .exit_code = 0, .attached = false, .activity = "idle", .pid = 0, .title = null, .cwd = null, .argv = null, .created_at = 0, .last_activity = 0, .pinned = false },
    };
    try std.testing.expectEqual(@as(usize, 1), countUnattachedLive(&rows, &attached));
}

test "collectAttachedLeaves counts only leaves that attach a session" {
    const nodes = [_]session_layout.Node{
        .{ .leaf = .{ .session_id = "alive-1" } },
        .{ .split = .{ .layout = "horizontal", .ratio = 0.5, .left = 0, .right = 2 } },
        .{ .leaf = .{ .session_id = "gone-1" } }, // positively gone: fresh re-open
        .{ .leaf = .{ .kind = "viewer", .viewer_location = "https://example.com/" } },
        .{ .leaf = .{} }, // id-less: fresh re-open
    };
    const tabs = [_]session_layout.Tab{.{ .nodes = &nodes, .active = true }};
    const win: session_layout.Window = .{ .id = "w1", .tabs = &tabs };

    var set = std.StringHashMap(void).init(std.testing.allocator);
    defer set.deinit();
    try set.put("alive-1", {});

    var attached = std.StringHashMap(void).init(std.testing.allocator);
    defer attached.deinit();
    var panes: usize = 0;
    collectAttachedLeaves(win, &set, &attached, &panes);
    try std.testing.expectEqual(@as(usize, 1), panes);
    try std.testing.expect(attached.contains("alive-1"));
    try std.testing.expectEqual(@as(u32, 1), attached.count());
}

test "countUnattachedLive counts live sessions outside the attached set only" {
    const mk = struct {
        fn s(id: []const u8, alive: bool) remote_connection.OwnedSession {
            return .{
                .id = id,
                .alive = alive,
                .exit_code = null,
                .attached = false,
                .activity = "idle",
                .pid = 42,
                .title = null,
                .cwd = null,
                .argv = null,
                .created_at = 0,
                .last_activity = 0,
                .pinned = true,
            };
        }
    };

    var attached = std.StringHashMap(void).init(std.testing.allocator);
    defer attached.deinit();
    try attached.put("alive-attached", {});

    const sessions = [_]remote_connection.OwnedSession{
        mk.s("alive-attached", true), // a restored pane holds it
        mk.s("alive-orphan", true), // the T411 orphan: live, held by nothing
        mk.s("dead-tombstone", false), // T278's problem, never this counter's
    };
    try std.testing.expectEqual(@as(usize, 1), countUnattachedLive(&sessions, &attached));

    // The zero case is a real answer, not a missing line.
    const all_attached = [_]remote_connection.OwnedSession{mk.s("alive-attached", true)};
    try std.testing.expectEqual(@as(usize, 0), countUnattachedLive(&all_attached, &attached));
}
