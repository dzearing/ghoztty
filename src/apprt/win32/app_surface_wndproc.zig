const App = @import("App.zig");
const terminal_link = @import("terminal_link.zig");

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
const pane_overlay_sync = @import("pane_overlay_sync.zig");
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

const PALETTE_CLASS_NAME = App.PALETTE_CLASS_NAME;
const SEARCH_BAR_CLASS_NAME = App.SEARCH_BAR_CLASS_NAME;
const TERMINAL_CLASS_NAME = App.TERMINAL_CLASS_NAME;
const deferSetFocus = App.deferSetFocus;
const log = App.log;

// T819: the command palette and the search bar are sized as `<constant> *
// scale`, so a DPI change is the one thing that resizes them — and it makes
// every pixel they have painted wrong at once. Their classes must invalidate
// the whole client on a size change; the terminal class they used to borrow
// must NOT, because the GL renderer repaints it whole every frame anyway and
// the style would cost an erase+paint per drag frame.
//
// Measured with the same instrument in both directions, so "the popup class
// passes" is not satisfiable by a probe that cannot fail.
test "surface popup classes invalidate the whole client on a resize (T819)" {
    const hinst = w32.GetModuleHandleW(null) orelse return error.SkipZigTest;
    for ([_][*:0]const u16{ PALETTE_CLASS_NAME, SEARCH_BAR_CLASS_NAME }) |name| {
        // A second registration in the same test binary answers
        // ERROR_CLASS_ALREADY_EXISTS, which is not a failure of anything.
        _ = registerSurfacePopupClass(hinst, name);
        try class_redraw.expectResizeInvalidatesWholeClient(name);
    }
}

test "the terminal surface class still does NOT carry the redraw style (T819)" {
    const hinst = w32.GetModuleHandleW(null) orelse return error.SkipZigTest;
    _ = registerTerminalClass(hinst);

    // Widening moves the right edge, so an unstyled class invalidates the
    // uncovered column and nothing else. Asserted so T819's fix cannot be made
    // by widening the shared class instead of splitting it, which would put the
    // per-frame erase+paint back on every divider drag.
    const wide = try class_redraw.measureResize(TERMINAL_CLASS_NAME, .width);
    try std.testing.expect(!wide.coversWholeClient());
    const tall = try class_redraw.measureResize(TERMINAL_CLASS_NAME, .height);
    try std.testing.expect(!tall.coversWholeClient());
}
/// Notify the core app of a tick.
pub fn tick(self: *App) void {
    self.core_app.tick(self) catch |err| {
        log.err("core app tick error: {}", .{err});
    };
}

/// Register the terminal surface class. Separate from `init` for the same
/// reason `registerSurfacePopupClass` is: the T819 test measures this class's
/// redraw policy as the NEGATIVE half of the popup measurement, and it must
/// measure the real class rather than a probe shaped like it.
///
/// `CS_OWNDC` and deliberately no `CS_HREDRAW | CS_VREDRAW`: the WGL renderer
/// redraws the whole surface every frame, so a size-triggered full-client
/// invalidate would be an erase+paint per drag frame for nothing.
pub fn registerTerminalClass(hinstance: w32.HINSTANCE) u16 {
    const app_icon = w32.LoadIconW(hinstance, w32.IDI_GHOSTTY) orelse
        w32.LoadIconW(null, w32.IDI_APPLICATION);
    const tc = w32.WNDCLASSEXW{
        .cbSize = @sizeOf(w32.WNDCLASSEXW),
        .style = w32.CS_OWNDC,
        .lpfnWndProc = &surfaceWndProc,
        .cbClsExtra = 0,
        .cbWndExtra = 0,
        .hInstance = hinstance,
        .hIcon = app_icon,
        .hCursor = w32.LoadCursorW(null, w32.IDC_ARROW),
        .hbrBackground = null,
        .lpszMenuName = null,
        .lpszClassName = TERMINAL_CLASS_NAME,
        .hIconSm = app_icon,
    };
    return w32.RegisterClassExW(&tc);
}

/// Register the surface-popup class (T819). Separate from `init` so the
/// class-redraw test can register it without standing an App up; a second
/// registration fails with ERROR_CLASS_ALREADY_EXISTS, which is why the test
/// path tolerates a 0 return rather than treating it as an error.
///
/// `CS_HREDRAW | CS_VREDRAW` is the whole point: both popups are sized as
/// `<constant> * scale`, so their bounds only ever move on a DPI change, and
/// every pixel they paint is derived from those bounds. Without the style
/// Windows invalidates only the strip the resize uncovered.
///
/// No `CS_OWNDC`: nothing here draws through WGL, and an owned DC per popup
/// would be a private DC kept alive for a window that is destroyed and rebuilt
/// with the surface.
pub fn registerSurfacePopupClass(hinstance: w32.HINSTANCE, name: [*:0]const u16) u16 {
    const wc = w32.WNDCLASSEXW{
        .cbSize = @sizeOf(w32.WNDCLASSEXW),
        .style = w32.CS_HREDRAW | w32.CS_VREDRAW,
        .lpfnWndProc = &surfaceWndProc,
        .cbClsExtra = 0,
        .cbWndExtra = 0,
        .hInstance = hinstance,
        .hIcon = null,
        .hCursor = w32.LoadCursorW(null, w32.IDC_ARROW),
        .hbrBackground = null,
        .lpszMenuName = null,
        .lpszClassName = name,
        .hIconSm = null,
    };
    return w32.RegisterClassExW(&wc);
}

/// Offer a terminal pane's mouse message to its scrollbar first (T2492). On
/// the composition path the strip is a visual inside the pane, not a window
/// of its own, so its clicks, drags and hover arrive here. True: the
/// scrollbar took it and the terminal must not see it.
pub fn scrollbarTakes(surface: *Surface, ev: Scrollbar.MouseEvent, lparam: isize) bool {
    const sb = surface.scrollbar orelse return false;
    const x: i32 = @as(i16, @truncate(lparam & 0xFFFF));
    const y: i32 = @as(i16, @truncate((lparam >> 16) & 0xFFFF));
    return sb.routeMouse(ev, x, y);
}

/// Offer a terminal pane's mouse message to its banner first (T2559). On
/// the composition path the card is a visual at the top of the pane, not a
/// window of its own, so its clicks and hover arrive here. True: the banner
/// took it and the terminal must not see it.
pub fn bannerTakes(surface: *Surface, ev: BannerOverlay.MouseEvent, wparam: usize, lparam: isize) bool {
    const b = surface.banner_overlay orelse return false;
    const x: i32 = @as(i16, @truncate(lparam & 0xFFFF));
    const y: i32 = @as(i16, @truncate((lparam >> 16) & 0xFFFF));
    return b.routeMouse(ev, x, y, wparam);
}

/// Window procedure for terminal surface child HWNDs (GhosttyTerminal class)
/// and for the two popups a surface owns (GhozttySurfacePopup class, T819).
/// GWLP_USERDATA stores a *Surface pointer.
pub fn surfaceWndProc(
    hwnd: w32.HWND,
    msg: u32,
    wparam: usize,
    lparam: isize,
) callconv(.winapi) isize {
    // A traced region cut (T2874) times what `SetWindowRgn` sends the pane.
    if (!Window.rgn_probe.active) return surfaceWndProcImpl(hwnd, msg, wparam, lparam);
    var t0: i64 = 0;
    var t1: i64 = 0;
    _ = w32.QueryPerformanceCounter(&t0);
    const r = surfaceWndProcImpl(hwnd, msg, wparam, lparam);
    _ = w32.QueryPerformanceCounter(&t1);
    Window.rgn_probe.note(msg, t1 - t0);
    return r;
}

pub fn surfaceWndProcImpl(
    hwnd: w32.HWND,
    msg: u32,
    wparam: usize,
    lparam: isize,
) isize {
    const userdata = w32.GetWindowLongPtrW(hwnd, w32.GWLP_USERDATA);
    const surface: *Surface = if (userdata != 0)
        @ptrFromInt(@as(usize, @bitCast(userdata)))
    else
        return w32.DefWindowProcW(hwnd, msg, wparam, lparam);

    // Guard: verify this is a surface window or one of its popups. One
    // definition for both the guard and the WM_DESTROY routing below, so the
    // two cannot disagree about which window this is (T613).
    const role = surface_window_role.roleOf(.{
        .surface = if (surface.hwnd) |h| @intFromPtr(h) else null,
        .search = if (surface.search_hwnd) |h| @intFromPtr(h) else null,
        .palette = if (surface.palette_hwnd) |h| @intFromPtr(h) else null,
    }, @intFromPtr(hwnd));
    const is_surface_window = role == .surface;
    const is_palette_popup = role == .palette_popup;
    if (role == .foreign)
        return w32.DefWindowProcW(hwnd, msg, wparam, lparam);

    // T742: every arm below that reads or writes TERMINAL state — geometry,
    // keyboard, mouse, focus — asks this instead of assuming the message came
    // from the terminal window. A popup answering `true` is the defect: the
    // palette's own `MoveWindow` was reflowing the grid to the palette's size.
    const drives_terminal = surface_window_role.drivesTerminal(role);

    switch (msg) {
        w32.WM_ENTERSIZEMOVE => {
            // Nothing resizes a popup, but an owned top-level window can be
            // sent this; it says nothing about the terminal's live resize.
            if (!drives_terminal) return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
            surface.in_live_resize = true;
            return 0;
        },

        w32.WM_EXITSIZEMOVE => {
            if (!drives_terminal) return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
            surface.in_live_resize = false;
            return 0;
        },

        w32.WM_SIZE => {
            // T742, the visible half: `positionCommandPalette` and
            // `positionSearchBar` both `MoveWindow(popup, …, 1)`, and
            // DefWindowProc turns the resulting WM_WINDOWPOSCHANGED into a
            // WM_SIZE on the POPUP. Reflowing the grid and SIGWINCHing the PTY
            // to 500x450 on every palette open is what moved the user's text.
            if (!drives_terminal) return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
            const width: u32 = @intCast(lparam & 0xFFFF);
            const height: u32 = @intCast((lparam >> 16) & 0xFFFF);
            surface.handleResize(width, height);
            return 0;
        },

        w32.WM_MOVE => {
            // The scrollbar is an overlay of the TERMINAL window; a popup
            // moving next to it (which is every `positionSearchBar`) is not a
            // reason to re-place it.
            if (drives_terminal) {
                if (surface.scrollbar) |sb| _ = sb.repositionAndResize();
            }
            return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
        },

        w32.WM_SHOWWINDOW => {
            // Same overlay, and this one was visible: showing the search bar
            // or the palette is a WM_SHOWWINDOW on the POPUP, so hiding one
            // hid the terminal's scrollbar with it.
            if (drives_terminal) {
                if (surface.scrollbar) |sb| sb.setOwnerVisible(wparam != 0);
            }
            return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
        },

        w32.WM_WINDOWPOSCHANGED => {
            if (drives_terminal) Window.traceRenderStage("pane-poschanged", hwnd);
            // A pane hidden by a position call - a stash, a zoom, the hero
            // carousel, all `SWP_HIDEWINDOW` in a layout batch - gets no
            // WM_SHOWWINDOW, so the arm above never ran and its owned popups
            // stayed over the neighbour (T2012). Hidden: every popup goes with
            // it. Shown: the scrollbar comes back here; the layout pass that
            // showed the pane re-shows the rest.
            if (drives_terminal) {
                const pos: *const w32.WINDOWPOS = @ptrFromInt(@as(usize, @bitCast(lparam)));
                if (pos.flags & w32.SWP_HIDEWINDOW != 0) {
                    surface.hideOverlays();
                } else if (pos.flags & w32.SWP_SHOWWINDOW != 0) {
                    if (surface.scrollbar) |sb| sb.setOwnerVisible(true);
                }
                // A pane in the window's tree (T2553): its visual follows
                // the child window - moved, resized, hidden or shown.
                if (surface.tree_visual != null) surface.syncTreeVisual();
            }
            return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
        },

        w32.WM_SETTINGCHANGE => {
            // A broadcast reaches top-level windows, which here means the two
            // POPUPS and never the child terminal - the terminal hears this
            // through its top-level window's forward (T1579), and this copy is
            // then a no-op. Correct for all three windows because the re-flow
            // is posted to the TERMINAL window by name (T742).
            surface.handleSettingsChange();

            // Note: OS light/dark flips do NOT arrive here — a
            // WM_SETTINGCHANGE broadcast only reaches top-level windows.
            // The color-scheme report lives in Window.windowWndProc (T26).
            return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
        },

        w32.WM_CLOSE => {
            // Posted by Surface.close() to defer destruction to the
            // message loop. This is the safe place to call closeSplitPane
            // (outside of core_surface callbacks).
            //
            // Correct for all three windows: `Surface.close` posts this to the
            // terminal window, and nothing closes a popup this way — they have
            // no frame, no close box and no menu, and `Surface.deinit`
            // `DestroyWindow`s them directly (T742).
            if (surface.pane_view) |pane| surface.parent_window.closeSplitPane(pane);
            return 0;
        },

        w32.WM_DESTROY => {
            // One of this Surface's three windows is being destroyed (by
            // Surface.deinit or by parent Window destruction). Clear the state
            // belonging to THAT window, so deinit doesn't double-destroy it.
            // Lifecycle is managed by Window.
            //
            // T613: clearing `surface.hwnd` here unconditionally is what
            // crashed the app. `Surface.deinit` destroys the two popups a few
            // lines before it clears the terminal window's GWLP_USERDATA, so a
            // popup's WM_DESTROY zeroed `hwnd`, the `if (self.hwnd)` at the end
            // of deinit then did nothing, and the terminal window went into
            // `DestroyWindow` still holding a `*Surface` about to be freed —
            // read back through OPENGL32's wglWndProc subclass as a segfault.
            _ = w32.SetWindowLongPtrW(hwnd, w32.GWLP_USERDATA, 0);
            const clears = surface_window_role.destroyClears(role);
            if (clears.surface_window) {
                surface.hwnd = null;
                surface.core_surface_ready = false;
            }
            if (clears.search_popup) {
                surface.search_hwnd = null;
                surface.search_edit = null;
                surface.search_count_label = null;
            }
            if (clears.palette_popup) {
                surface.palette_hwnd = null;
                surface.palette_edit = null;
            }
            return 0;
        },

        w32.WM_ERASEBKGND => {
            // The fill used to be unconditional, "because the OpenGL renderer
            // will overwrite the entire client area on the next frame". The
            // NEXT frame was the bug (T1031): this erase is synchronous and
            // the GL frame is not, so each one displayed a flat background
            // rectangle before the text came back. Measured to fire on a
            // WINDOW resize and not during a divider drag, so this is the
            // window-edge half of the report specifically — the divider and
            // banner halves are the clip styles, the batched layout pass and
            // the synchronous present.
            //
            // `resize_paint` owns the rule and is unit tested; the two cases
            // that still need the fill are a surface with no presented frame
            // behind it and the search/palette popups, which share this
            // window class and have no renderer at all.
            const presented = surface.has_presented_frame.load(.acquire);
            const fill = resize_paint.shouldFillBackground(.{
                .is_surface_window = is_surface_window,
                .has_presented_frame = presented,
            });
            // Debug-build oracle for resize-flicker.ps1 (T1031), and the only
            // one there is: WM_ERASEBKGND hands the handler a DC belonging to
            // WHOEVER SENT IT, so a test in another process cannot pose this
            // question by sending the message — an HDC does not survive a
            // process boundary, and the cross-process probe that tried it
            // passed against nothing. Same shape as `banner collapse from=`:
            // the app states the decision it made, and the script reads it out
            // of the debug build's stderr.
            log.debug("surface erase surface={} presented={} fill={}", .{
                is_surface_window,
                presented,
                fill,
            });
            if (fill) {
                const hdc_erase: w32.HDC = @ptrFromInt(wparam);
                var rect: w32.RECT = undefined;
                if (w32.GetClientRect(hwnd, &rect) != 0) {
                    if (is_surface_window) {
                        // What the pane's renderer will draw there (T4366):
                        // its glass sheet or its tint, not the config colour.
                        _ = surface.paintBackgroundRect(hdc_erase, rect);
                    } else if (surface.app.bg_brush) |brush| {
                        _ = w32.FillRect(hdc_erase, &rect, brush);
                    }
                }
            }
            return 1;
        },

        // The palette popup into a caller's DC (T563). The terminal surface
        // itself is deliberately NOT printable - it is a GL surface and
        // `PrintWindow` returns a flat fill for it, which is the capture limit
        // T214 wrote down - but the palette is ordinary GDI and answering here
        // is what lets a probe photograph it synchronously.
        w32.WM_PRINTCLIENT => {
            if (is_palette_popup and wparam != 0) {
                surface.paintPaletteInto(@ptrFromInt(wparam), hwnd);
                return 0;
            }
            return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
        },

        w32.WM_PAINT => {
            if (is_palette_popup) {
                surface.paintPalette(hwnd);
                return 0;
            }
            // Validate the paint region to stop Windows from
            // sending more WM_PAINT messages, then wake the
            // renderer thread to redraw.
            //
            // The search popup lands here too and still needs its region
            // validated — its pixels come from WM_ERASEBKGND and its EDIT
            // children — but waking the terminal's renderer for it says the
            // grid needs a frame, which it does not (T742).
            _ = w32.ValidateRect(hwnd, null);
            if (drives_terminal and surface.core_surface_ready) {
                // WM_PAINT: Windows says these pixels are gone (the window was
                // uncovered, restored, moved), so the frame is presented even
                // though nothing in the terminal changed (T1935).
                surface.core_surface.renderer_thread.force_frame.store(true, .release);
                surface.core_surface.renderer_thread.wakeup.notify() catch {};
            }
            return 0;
        },

        w32.WM_DPICHANGED => {
            // Correct for all three windows, and in practice it is the POPUPS
            // that deliver it: the terminal is a WS_CHILD and a child is never
            // sent WM_DPICHANGED - it hears the change through its top-level
            // window's forward (T1579). A null DPI re-reads it from
            // `Surface.hwnd`, never from the window the message arrived on, so
            // whichever of the three is asking, the answer describes the
            // terminal and the rebuilt popup fonts follow it (T742).
            surface.handleDpiChange(null);
            return 0;
        },

        // Keyboard, character and IME traffic below belongs to the terminal
        // grid. The popups keep focus in their child EDIT — which has its own
        // window procedure, and whose Enter/Escape/arrow handling is
        // intercepted against `palette_edit`/`search_edit` in `App.run` — so a
        // key message arriving on a POPUP window is an injected one, and
        // typing it into the terminal underneath is not what it means (T742).
        w32.WM_KEYDOWN, w32.WM_SYSKEYDOWN => {
            if (!drives_terminal) return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
            surface.handleKeyEvent(wparam, lparam, .press);
            return 0;
        },

        w32.WM_KEYUP, w32.WM_SYSKEYUP => {
            if (!drives_terminal) return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
            surface.handleKeyEvent(wparam, lparam, .release);
            return 0;
        },

        w32.WM_SYSCHAR => {
            // TranslateMessage is skipped for terminal surface windows
            // (see App.run), so WM_SYSCHAR is never posted by it for our
            // windows. This handler guards against WM_SYSCHAR arriving via
            // SendInput, PostMessage, or other injection paths: forwarding
            // it to DefWindowProc would treat it as an unmatched menu
            // accelerator and ring MessageBeep. Consume it unconditionally.
            if (!drives_terminal) return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
            return 0;
        },

        w32.WM_DEADCHAR, w32.WM_SYSDEADCHAR => {
            // The message loop skips TranslateMessage for surface windows,
            // so WM_DEADCHAR is normally never posted for them. If one
            // arrives via another path (e.g. SendInput), drop it — dead
            // keys are composed via ToUnicode in handleKeyEvent.
            if (!drives_terminal) return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
            return 0;
        },

        w32.WM_CHAR => {
            if (!drives_terminal) return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
            // In Win32 Input Mode a WM_CHAR can only be INJECTED text
            // (T64): the run loop skips TranslateMessage for ordinary
            // surface keydowns (their Unicode goes in the WM_KEYDOWN's Uc
            // field instead), IME results are consumed whole in
            // WM_IME_COMPOSITION (never DefWindowProc'd, so no WM_IME_CHAR
            // duplicates), which leaves VK_PACKET translation and direct
            // WM_CHAR posts. Encode the injected character as a synthetic
            // win32-input sequence instead of dropping it.
            if (surface.isWin32InputMode()) {
                log.debug("injected WM_CHAR in win32-input mode uc={x}", .{wparam & 0xFFFF});
                surface.sendWin32CharEvent(@intCast(wparam & 0xFFFF));
                return 0;
            }

            // If handleKeyEvent already produced text via ToUnicode for
            // the preceding WM_KEYDOWN, suppress this WM_CHAR to avoid
            // double input. Otherwise, process it — the character came
            // from IME, SendInput Unicode (VK_PACKET), PostMessage, or
            // another source that didn't go through handleKeyEvent.
            if (surface.key_event_produced_text) {
                surface.key_event_produced_text = false;
                return 0;
            }
            surface.handleCharEvent(wparam);
            return 0;
        },

        w32.WM_GETOBJECT => {
            // Opt out of MSAA accessibility for OBJID_CLIENT. Without this,
            // DefWindowProc creates an oleacc AccWrap proxy for each surface
            // HWND. When focus moves between split panes (which are sibling
            // child HWNDs in our layout), oleacc destroys the outgoing
            // surface's AccWrap synchronously inside DefWindowProc; the
            // destructor re-enters our WindowProc via SetFocus, which fires
            // ImeSystemHandler -> oleacc!CreateClient -> COM marshaling that
            // waits for a reply this thread cannot pump (deep WindowProc
            // stack). Result: SleepConditionVariableSRW forever — the
            // ghost-hang dumps all bottom out exactly there.
            //
            // wezterm avoids this by being single-HWND (no cross-window
            // focus dance), so AccWraps that exist there are never
            // destroyed in this re-entrant pattern. Returning 0 here for
            // OBJID_CLIENT prevents AccWrap creation for our surface
            // windows, breaking the chain at the source. We don't expose
            // terminal-cell-level accessibility today anyway, so the only
            // thing this disables is the generic window-frame proxy that
            // screen readers would otherwise see.
            //
            // Correct for all three windows: the popups share this window
            // class and this procedure, and the re-entrant AccWrap teardown
            // the opt-out breaks is a property of the class, not of which
            // window it is (T742).
            if (lparam == w32.OBJID_CLIENT) return 0;
            return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
        },

        w32.WM_IME_SETCONTEXT => {
            // The composition (preedit) is rendered inline in the terminal
            // by the core, so tell the system not to show the default
            // floating composition window. The IME candidate list is
            // unaffected and still anchors to ImmSetCompositionWindow.
            //
            // A popup's EDIT wants the DEFAULT composition window — it draws
            // no preedit of its own — so only the terminal suppresses it.
            if (!drives_terminal) return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
            const cleared = lparam & ~w32.ISC_SHOWUICOMPOSITIONWINDOW;
            return w32.DefWindowProcW(hwnd, msg, wparam, cleared);
        },

        w32.WM_IME_STARTCOMPOSITION => {
            if (!drives_terminal) return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
            surface.handleImeStartComposition();
            // Consume: we draw the composition inline; no default window.
            return 0;
        },

        w32.WM_IME_COMPOSITION => {
            // Handles both intermediate preedit (GCS_COMPSTR, mirrored
            // inline) and the final result string (GCS_RESULTSTR, committed
            // to the terminal). Always consume so DefWindowProc doesn't
            // generate WM_IME_CHAR or draw a default composition window.
            if (!drives_terminal) return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
            _ = surface.handleImeComposition(lparam);
            return 0;
        },

        w32.WM_IME_ENDCOMPOSITION => {
            if (!drives_terminal) return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
            surface.handleImeEndComposition();
            return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
        },

        w32.WM_LBUTTONDOWN => {
            if (is_palette_popup) {
                const y: i32 = @intCast(@as(i16, @truncate((lparam >> 16) & 0xFFFF)));
                if (surface.paletteRowAtY(hwnd, y)) |row| surface.clickPaletteRow(row);
                return 0;
            }
            // Mouse input below is in the TERMINAL's client coordinates and
            // drives its selection and mouse reporting, so a click on the
            // search bar must not be replayed into the grid (T742). The
            // palette's own hit-testing is the branch above.
            if (!drives_terminal) return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
            // The banner card and the scrollbar's thumb or track, ahead of
            // the focus take: neither popup took focus (WS_EX_NOACTIVATE).
            if (bannerTakes(surface, .left_down, wparam, lparam)) return 0;
            if (scrollbarTakes(surface, .down, lparam)) return 0;
            // Take keyboard focus on click. WS_CHILD windows don't
            // auto-focus the way top-level windows do, so without this
            // an active sibling popup edit (tab rename, search, palette)
            // keeps focus and the click never commits/dismisses it.
            deferSetFocus(hwnd);
            surface.handleMouseButton(.left, .press, wparam, lparam);
            return 0;
        },
        w32.WM_LBUTTONUP => {
            if (!drives_terminal) return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
            if (bannerTakes(surface, .left_up, wparam, lparam)) return 0;
            if (scrollbarTakes(surface, .up, lparam)) return 0;
            surface.handleMouseButton(.left, .release, wparam, lparam);
            return 0;
        },
        w32.WM_CAPTURECHANGED => {
            // An ordinary button-up clears its bit before ReleaseCapture.
            // If it is still set, somebody else took capture mid-gesture.
            if (drives_terminal and surface.mouse_button_mask & 1 != 0) {
                surface.mouse_button_mask = 0;
                if (surface.core_surface_ready) surface.core_surface.cancelLinkPress();
            }
            return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        w32.WM_RBUTTONDOWN => {
            if (!drives_terminal) return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
            if (bannerTakes(surface, .right_down, wparam, lparam)) return 0;
            deferSetFocus(hwnd);
            surface.handleMouseButton(.right, .press, wparam, lparam);
            return 0;
        },
        w32.WM_RBUTTONUP => {
            if (!drives_terminal) return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
            if (bannerTakes(surface, .right_up, wparam, lparam)) return 0;
            surface.handleMouseButton(.right, .release, wparam, lparam);
            return 0;
        },
        w32.WM_MBUTTONDOWN => {
            if (!drives_terminal) return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
            deferSetFocus(hwnd);
            surface.handleMouseButton(.middle, .press, wparam, lparam);
            return 0;
        },
        w32.WM_MBUTTONUP => {
            if (!drives_terminal) return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
            surface.handleMouseButton(.middle, .release, wparam, lparam);
            return 0;
        },
        w32.WM_XBUTTONDOWN => {
            if (!drives_terminal) return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
            // X1 = back (button four), X2 = forward (button five). Deliver to
            // the terminal for mouse reporting instead of the shell nav.
            deferSetFocus(hwnd);
            const btn: input.MouseButton =
                if ((wparam >> 16) & 0xFFFF == w32.XBUTTON2) .five else .four;
            surface.handleMouseButton(btn, .press, wparam, lparam);
            return 1; // TRUE: handled; suppresses the default WM_APPCOMMAND.
        },
        w32.WM_XBUTTONUP => {
            if (!drives_terminal) return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
            const btn: input.MouseButton =
                if ((wparam >> 16) & 0xFFFF == w32.XBUTTON2) .five else .four;
            surface.handleMouseButton(btn, .release, wparam, lparam);
            return 1;
        },
        w32.WM_CONTEXTMENU => {
            // Keyboard-invoked (VK_APPS / Shift+F10 via DefWindowProc, or
            // automation). Mouse right-clicks never get here — the RBUTTON
            // handlers above consume them.
            //
            // The terminal's menu, so the terminal's window: a popup's EDIT
            // shows its own (it has focus, and it handles VK_APPS itself).
            if (!drives_terminal) return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
            surface.showContextMenuKeyboard();
            return 0;
        },

        w32.WM_NCHITTEST => {
            // Split dividers and stack grips take the mouse in their gutters
            // only (T2125), so a pane never falls through for them: a click
            // just inside its edge is the pane's.
            if (is_surface_window and !surface.parent_window.dragging_split) {
                var pt: w32.POINT = .{
                    .x = @as(i16, @truncate(lparam & 0xFFFF)),
                    .y = @as(i16, @truncate((lparam >> 16) & 0xFFFF)),
                };
                if (surface.parent_window.hwnd) |parent_hwnd| {
                    _ = w32.ScreenToClient(parent_hwnd, &pt);
                    // T1422: the hero divider's grab zone (T94's ~9 DIP band)
                    // reaches into the hero pane. Falling through
                    // (HTTRANSPARENT) is what makes that edge grabbable
                    // rather than cursor-only.
                    if (surface.parent_window.heroHitDivider(pt.x, pt.y))
                        return w32.HTTRANSPARENT;
                }
            }
            return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
        },

        w32.WM_MOUSEMOVE => {
            if (!drives_terminal) return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
            if (bannerTakes(surface, .move, wparam, lparam) or scrollbarTakes(surface, .move, lparam)) {
                terminal_link.leave(surface);
                return 0;
            }
            surface.handleMouseMove(lparam);
            terminal_link.track(surface, hwnd);
            return 0;
        },

        w32.WM_MOUSELEAVE => {
            if (drives_terminal) {
                terminal_link.leave(surface);
                _ = bannerTakes(surface, .leave, 0, 0);
                _ = scrollbarTakes(surface, .leave, 0);
            }
            return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
        },

        w32.WM_MOUSEWHEEL => {
            if (!drives_terminal) return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
            surface.handleMouseWheel(wparam, .vertical);
            return 0;
        },

        w32.WM_MOUSEHWHEEL => {
            if (!drives_terminal) return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
            surface.handleMouseWheel(wparam, .horizontal);
            return 0;
        },

        w32.WM_DROPFILES => {
            // Only the terminal window calls `DragAcceptFiles`, so a popup
            // cannot receive this; the guard says so rather than relying on it.
            if (!drives_terminal) return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
            surface.handleDropFiles(wparam);
            return 0;
        },

        w32.WM_SETCURSOR => {
            // Only override the cursor in the client area. For non-client
            // areas (resize borders, title bar), let DefWindowProc handle it.
            //
            // `handleSetCursor` answers for the terminal (I-beam over text,
            // hand over a link); over a popup the arrow is right, so leave it
            // to DefWindowProc.
            if (!drives_terminal) return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
            const hit_test: u16 = @intCast(lparam & 0xFFFF);
            // Over the scrollbar's visual (T2492): the arrow its popup's
            // class cursor gave it, not the terminal's I-beam.
            // Over the banner's visual (T2559): the hand on a link, else
            // the arrow, as over its popup.
            if (hit_test == w32.HTCLIENT) if (surface.banner_overlay) |b| {
                var pt: w32.POINT = undefined;
                if (w32.GetCursorPos_(&pt) != 0 and w32.ScreenToClient(hwnd, &pt) != 0 and b.hitVisual(pt.x, pt.y)) {
                    _ = w32.SetCursor(b.cursorAt(pt.x, pt.y));
                    return 1;
                }
            };
            if (hit_test == w32.HTCLIENT) if (surface.scrollbar) |sb| {
                var pt: w32.POINT = undefined;
                if (w32.GetCursorPos_(&pt) != 0 and w32.ScreenToClient(hwnd, &pt) != 0 and sb.hitVisual(pt.x, pt.y)) {
                    _ = w32.SetCursor(w32.LoadCursorW(null, w32.IDC_ARROW));
                    return 1;
                }
            };
            if (hit_test == w32.HTCLIENT and surface.handleSetCursor()) {
                return 1; // TRUE = we set the cursor
            }
            return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
        },

        w32.WM_COMMAND => {
            // Correct for all three windows, and only the POPUPS ever send it:
            // an EDIT notifies its parent, and both EDITs are children of a
            // popup. Routed by control id, which is the popup's identity
            // stated more precisely than its HWND (T742).
            const notification: u16 = @intCast((wparam >> 16) & 0xFFFF);
            const control_id: u16 = @intCast(wparam & 0xFFFF);
            if (control_id == Surface.SEARCH_EDIT_ID and notification == w32.EN_CHANGE) {
                surface.handleSearchChange();
                return 0;
            }
            if (control_id == Surface.PALETTE_EDIT_ID and notification == w32.EN_CHANGE) {
                surface.handlePaletteChange();
                return 0;
            }
            // Auto-dismiss popups when the Edit loses focus (click outside,
            // Alt+Tab away). Matches standard popup UX (VS Code palette,
            // macOS Spotlight). The dismiss helpers clear *_active first,
            // so any re-entrant EN_KILLFOCUS during ShowWindow(SW_HIDE) /
            // SetFocus falls through these guards as a no-op.
            if (notification == w32.EN_KILLFOCUS) {
                if (control_id == Surface.PALETTE_EDIT_ID and surface.palette_active) {
                    surface.setCommandPaletteActive(false);
                    return 0;
                }
                if (control_id == Surface.SEARCH_EDIT_ID and surface.search_active) {
                    surface.setSearchActive(false, &[_:0]u8{});
                    return 0;
                }
            }
            return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
        },

        // The palette's and the search bar's edit fields, so the message only
        // ever arrives on a POPUP - an EDIT asks its own parent for the colors
        // (T742). Both were hardcoded
        // dark (`RGB(30,30,30)` / `RGB(45,45,45)` under a fixed light text);
        // they take the panel palette's field now, so they follow the theme
        // the window does (T563).
        w32.WM_CTLCOLOREDIT => {
            const hdc_edit: w32.HDC = @ptrFromInt(wparam);
            const p = surface.panelPalette();
            _ = w32.SetTextColor(hdc_edit, system_colors.cr(p.text));
            _ = w32.SetBkColor(hdc_edit, system_colors.cr(p.field));
            if (App.popup_field_brush.get(system_colors.cr(p.field))) |brush| {
                return @bitCast(@intFromPtr(@as(*const anyopaque, @ptrCast(brush))));
            }
            return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
        },

        // The search bar's match-count label ("3/17"), on the bar's surface -
        // a STATIC asking its own parent, so the search popup by construction.
        w32.WM_CTLCOLORSTATIC => {
            const hdc_static: w32.HDC = @ptrFromInt(wparam);
            const p = surface.panelPalette();
            _ = w32.SetTextColor(hdc_static, system_colors.cr(p.secondary));
            _ = w32.SetBkColor(hdc_static, system_colors.cr(p.bg));
            if (App.popup_bg_brush.get(system_colors.cr(p.bg))) |brush| {
                return @bitCast(@intFromPtr(@as(*const anyopaque, @ptrCast(brush))));
            }
            return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
        },

        // The pane's renderer published or retracted its composition tree
        // (T2467): move the overlays onto it, or back to their popups. The
        // dim wash (T2491) re-runs through the window's pass, which owns the
        // focus/zoom/tab decision of whether it is up at all.
        comp_overlay.WM_APP_COMP_OVERLAY => {
            // The same message carries the pane's swap chain into (or out
            // of) the window's tree (T2553).
            pane_overlay_sync.treeChanged(surface);
            surface.parent_window.updateDimOverlays();
            return 0;
        },

        w32.WM_ACTIVATE => {
            // Already routed by role, and only the popups are activatable at
            // all (the terminal is a WS_CHILD). The search bar dismisses on
            // its EDIT's EN_KILLFOCUS instead, so it falls through.
            //
            // Dismiss command palette when it loses focus
            if (is_palette_popup) {
                const activate = @as(u16, @intCast(wparam & 0xFFFF));
                if (activate == 0) { // WA_INACTIVE
                    surface.setCommandPaletteActive(false);
                }
                return 0;
            }
            return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
        },

        w32.WM_SETFOCUS => {
            // Update the active surface for this tab when a split pane gains focus.
            //
            // The pane's focus, so the pane's window (T742): a popup hands
            // keyboard focus straight to its child EDIT, and a popup window
            // taking focus is not this pane becoming the active one.
            if (!drives_terminal) return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
            //
            // T1396: the pane's OWN tab, never the window's active one. A pane
            // can take focus while a DIFFERENT tab is active — creating a tab
            // is exactly that, since the outgoing pane sees a focus round trip
            // after `active_tab` has already moved — and writing it into the
            // active tab's slot handed that tab the wrong pane. The next line
            // then relabelled the new tab with the old shell's title, the strip
            // sized the tab for that string, and T249's grow-only ratchet kept
            // the width after the real (short) title arrived: two tabs the same
            // width, with the second one's label a lie for a frame.
            const tab = tab: {
                const pv = surface.pane_view orelse break :tab surface.parent_window.active_tab;
                break :tab surface.parent_window.findTabIndex(pv) orelse
                    surface.parent_window.active_tab;
            };
            // T2127: a stale focus on a folded strip is not adopted.
            if (surface.pane_view) |pv| if (!surface.parent_window.adoptsFocus(tab, pv)) return 0;
            if (surface.pane_view) |pv| surface.parent_window.tab_active_pane[tab] = pv;
            // T92: the tab label / titlebar follow the focused pane's
            // title (no-op when the tab title is user-pinned or the
            // title is unchanged).
            surface.parent_window.refreshTabTitle(tab);
            if (surface.pane_view) |pv| surface.parent_window.heroOnPaneFocused(pv);
            // Dim the pane that lost the active slot, undim this one (T74).
            surface.parent_window.updateDimOverlays();
            surface.handleFocus(true);
            return 0;
        },
        w32.WM_KILLFOCUS => {
            if (!drives_terminal) return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
            // A new pane's own "you start unfocused" (T1951), overtaken by a
            // real focus while it waited in the queue.
            if (lparam == Surface.initial_unfocus_tag and w32.GetFocus() == hwnd) return 0;
            surface.handleFocus(false);
            return 0;
        },

        else => return w32.DefWindowProcW(hwnd, msg, wparam, lparam),
    }
}
