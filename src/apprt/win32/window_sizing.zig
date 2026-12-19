const Window = @import("Window.zig");

const std = @import("std");
const builtin = @import("builtin");
const apprt = @import("../../apprt.zig");
const input = @import("../../input.zig");
const App = @import("App.zig");
const brush_cache = @import("brush_cache.zig");
const occlusion = @import("occlusion.zig");
const pace_cap = @import("../../renderer/pace.zig");
const remote_session = @import("remote_session.zig");
const CoreApp = @import("../../App.zig");
const MachineChooser = @import("MachineChooser.zig");
const ActivityMonitor = @import("ActivityMonitor.zig");
const activity_borrow = @import("activity_borrow.zig");
const activity_machines = @import("activity_machines.zig");
const ConfirmDialog = @import("ConfirmDialog.zig");
const RenameDialog = @import("RenameDialog.zig");
const BannerDialog = @import("BannerDialog.zig");
const BannerOverlay = @import("BannerOverlay.zig").BannerOverlay;
const resize_paint = @import("resize_paint.zig");
const resize_prelayout = @import("resize_prelayout.zig");
const grip_frame_hold = @import("grip_frame_hold.zig");
const size_burst = @import("size_burst.zig");
const resize_burst = @import("resize_burst.zig");
const resize_content = @import("resize_content.zig");
const Surface = @import("Surface.zig");
const WindowPresenter = @import("WindowPresenter.zig");
const gl_window_presenter = @import("../../renderer/gl_window_presenter.zig");
const gl_comp_present = @import("../../renderer/gl_comp_present.zig");
const present_stamps = @import("../../renderer/present_stamps.zig");
const pane_move_trace = @import("pane_move_trace.zig");
const window_chord = @import("window_chord.zig");
const paint_probe = @import("paint_probe.zig");
const PaneView = @import("PaneView.zig");
const CloseUndo = @import("CloseUndo.zig");
const MoveUndo = @import("MoveUndo.zig");
const ViewerPane = @import("ViewerPane.zig");
const viewer_comp = @import("viewer_comp.zig");
const ViewerNavBar = @import("ViewerNavBar.zig");
const viewer_accel = @import("viewer_accel.zig");
const crash_auto_send = @import("crash_auto_send.zig");
const tooltip_window = @import("tooltip_window.zig");
const viewer_content = @import("viewer_content.zig");
const SplitTree = @import("../../datastruct/split_tree.zig").SplitTree;
const pane_pool_rules = @import("pane_pool.zig");
const pane_stash = @import("pane_stash.zig");
const pane_tabs = @import("pane_tabs.zig");
const pane_sidebar = @import("pane_sidebar.zig");
const pane_sidebar_add = @import("pane_sidebar_add.zig");
const sidebar_order = @import("pane_sidebar_order.zig");
const sidebar_shared = @import("pane_sidebar_shared.zig");
const PaneSidebar = @import("PaneSidebar.zig");
const window_title_owner = @import("window_title_owner.zig");
const relay_manifest = @import("relay_manifest.zig");
const held_title = @import("held_title.zig");
const PaneGrabHandle = @import("PaneGrabHandle.zig");
const pane_grab_handle = @import("pane_grab_handle.zig");
const terminal = @import("../../terminal/main.zig");
const tcp_dial = @import("../../remote/tcp_dial.zig");
const relay_dial = @import("../../remote/relay_dial.zig");
const restart_manager = @import("restart_manager.zig");
const exit_reason = @import("exit_reason.zig");
const remote_connection = @import("../../remote/connection.zig");
const relay_signin = @import("../../remote/relay_signin.zig");
const RemoteReconnect = @import("RemoteReconnect.zig");
const w32 = @import("win32.zig");
const FrameClock = @import("FrameClock.zig");
const frame_clock = @import("frame_clock.zig");
const DarkMode = @import("DarkMode.zig");
const HeroCarousel = @import("HeroCarousel.zig");
const hero_math = @import("hero_math.zig");
const hero_snap_schedule = @import("hero_snap_schedule.zig");
const build_config = @import("../../build_config.zig");
const dim_math = @import("dim_math.zig");
const bell_math = @import("bell_math.zig");
const activity_attention_rule = @import("activity_attention.zig");
const chrome_alpha = @import("chrome_alpha.zig");
const opacity_mode = @import("opacity_mode.zig");
const blur_backdrop = @import("blur_backdrop.zig");
const chrome_comp = @import("chrome_comp.zig");
const paint_clip = @import("paint_clip.zig");
const blade_rides_mod = @import("blade_rides.zig");
const split_geometry = @import("split_geometry.zig");
const gutter_bar = @import("gutter_bar.zig");
const pane_elevation = @import("pane_elevation.zig");
const shadow_layer = @import("shadow_layer.zig");
const comp_tree = @import("../../renderer/comp_tree.zig");
const pane_stack_grid = @import("pane_stack_grid.zig");
const paint_memo = @import("paint_memo.zig");
const pane_stack_layout = @import("pane_stack_layout.zig");
const pane_stack_strip = @import("pane_stack_strip.zig");
const strip_uia = @import("strip_uia.zig");
const strip_uia_provider = @import("strip_uia_provider.zig");
const pane_stack_slide = @import("pane_stack_slide.zig");
const sidebar_transition = @import("pane_sidebar_transition.zig");
const glide_landing_timer = @import("glide_landing_timer.zig");
const strip_face = @import("strip_face.zig");
const trace_ring = @import("trace_ring.zig");
const resize_trace = @import("resize_trace.zig");
const drag_hold = @import("drag_hold.zig");
const vacated_headers = @import("vacated_headers.zig");
const StripFace = @import("StripFace.zig").StripFace;
const strip_face_popup = @import("StripFace.zig");
const pane_stack_state = @import("pane_stack_state.zig");
const busy_light = @import("busy_light.zig");
const strip_label = @import("strip_label.zig");
const strip_label_memo = @import("strip_label_memo.zig");
const window_active = @import("window_active.zig");
const activation_trace = @import("activation_trace.zig");
const PaneDesk = @import("PaneDesk.zig");
const comp_overlay = @import("../../renderer/comp_overlay.zig");
const desk_palette = @import("desk_palette.zig");
const desk_fade = @import("desk_fade.zig");
const chrome_glass = @import("chrome_glass.zig");
const rearrange_header = @import("rearrange_header.zig");
const pane_header_tabs = @import("pane_header_tabs.zig");
const header_drop_slot = @import("header_drop_slot.zig");
const dashed_well_dc = @import("dashed_well_dc.zig");
const pane_header_menu = @import("pane_header_menu.zig");
const pane_minimize = @import("pane_minimize.zig");
const pane_drop = @import("pane_drop.zig");
const pane_gap = @import("pane_gap.zig");
const pane_layout = @import("pane_layout.zig");
const workspace_host = @import("workspace_host.zig");
const pane_relocate = @import("pane_relocate.zig");
const inherit_cwd = @import("inherit_cwd.zig");
const drop_highlight = @import("drop_highlight.zig");
const DropHighlight = @import("DropHighlight.zig");
const PaneDragGhost = @import("PaneDragGhost.zig");
const pane_drag_ghost = @import("pane_drag_ghost.zig");
const fullscreen_exit = @import("fullscreen_exit.zig");
const FullscreenExit = @import("FullscreenExit.zig").FullscreenExit;
const split_resize = @import("split_resize.zig");
const split_ratio_shadow = @import("split_ratio_shadow.zig");
const stack_drag = @import("stack_drag.zig");
const drag_perf = @import("drag_perf.zig");
const stall_probe = @import("stall_probe.zig");
const comp_drag = @import("comp_drag.zig");
const CompDragThread = @import("CompDragThread.zig");
const commit_coherence = @import("commit_coherence.zig");
const lab_plant = @import("lab_plant.zig");
const tab_strip = @import("tab_strip_layout.zig");
const caption_layout = @import("caption_layout.zig");
const frame_size = @import("frame_size.zig");
const icon_button = @import("icon_button.zig");
const icon_paint = @import("icon_button_paint.zig");
const sidebar_symbol_dc = @import("sidebar_symbol_dc.zig");
const type_ramp = @import("type_ramp.zig");
const remote_pill = @import("remote_pill.zig");
const session_disconnect = @import("session_disconnect.zig");
const tab_shape = @import("tab_shape.zig");
const color_math = @import("color_math.zig");
const chrome_theme = @import("chrome_theme.zig");
const system_colors = @import("system_colors.zig");
const tab_color = @import("tab_color.zig");
const utf16_text = @import("utf16_text.zig");
const title_font = @import("title_font.zig");
const title_spinner = @import("title_spinner.zig");
const tab_title_width = @import("tab_title_width.zig");
const window_memory = @import("window_memory.zig");
const window_placement = @import("window_placement.zig");
const pane_id = @import("../ipc/pane_id.zig");
const ProcessTree = @import("ProcessTree.zig");
const host_defaults = @import("host_defaults.zig");
const machine_cache = @import("machine_cache.zig");
const commands = @import("commands.zig");
const menu_bar = @import("menu_bar.zig");
const shell_menu = @import("shell_menu.zig");
const new_tab_shell = @import("new_tab_shell.zig");
const settings_controls = @import("settings_controls.zig");
const update_badge = @import("update_badge.zig");
const agent_upgrade = @import("agent_upgrade.zig");
const menu_label = @import("menu_label.zig");
const overlay_zorder = @import("overlay_zorder.zig");
const background_zorder = @import("background_zorder.zig");
const chrome_fanout = @import("chrome_fanout.zig");
const tab_tooltip = @import("tab_tooltip.zig");
const internal_os = @import("../../os/main.zig");
const window_chrome_theme = @import("window_chrome_theme.zig");
const window_geometry = @import("window_geometry.zig");
const window_pane_sidebar = @import("window_pane_sidebar.zig");
const window_tab_open = @import("window_tab_open.zig");
const window_tab_close = @import("window_tab_close.zig");
const window_drop_targets = @import("window_drop_targets.zig");
const window_rearrange_drag = @import("window_rearrange_drag.zig");
const window_drop_commit = @import("window_drop_commit.zig");
const window_pane_handoff = @import("window_pane_handoff.zig");
const window_hero = @import("window_hero.zig");
const window_layout = @import("window_layout.zig");
const window_overlays = @import("window_overlays.zig");
const window_strip_faces = @import("window_strip_faces.zig");
const window_card_regions = @import("window_card_regions.zig");
const window_stack_state = @import("window_stack_state.zig");
const window_stack_slide = @import("window_stack_slide.zig");
const window_gutters_strips = @import("window_gutters_strips.zig");
const window_desk_paint = @import("window_desk_paint.zig");
const window_gutter_input = @import("window_gutter_input.zig");
const window_divider_drag = @import("window_divider_drag.zig");
const window_split_actions = @import("window_split_actions.zig");
const window_titles = @import("window_titles.zig");
const window_caption = @import("window_caption.zig");
const window_tab_bar_paint = @import("window_tab_bar_paint.zig");
const window_broadcast = @import("window_broadcast.zig");

const ClientSize = Window.ClientSize;
const FULLSCREEN_POLL_TIMER_ID = Window.FULLSCREEN_POLL_TIMER_ID;
const log = Window.log;

/// Toggle fullscreen mode on the top-level window. The trigger is a keybind
/// (or other core action) unless the menu or palette said otherwise through
/// `fullscreen_trigger_hint`.
pub fn toggleFullscreen(self: *Window) void {
    const trigger = self.fullscreen_trigger_hint orelse .action;
    self.fullscreen_trigger_hint = null;
    self.toggleFullscreenFrom(trigger);
}

pub fn toggleFullscreenFrom(self: *Window, trigger: fullscreen_exit.Trigger) void {
    if (self.is_fullscreen) self.leaveFullscreen(trigger) else self.enterFullscreen(trigger);
}

/// Enter full screen: the caption and frame go and the window covers its
/// monitor. That leaves nothing on screen that says how to leave, so this
/// also puts up the entry notice and starts the top-edge reveal poll
/// (T2011, `fullscreen_exit.zig`).
///
/// Raymond Chen's recipe: keep the window's own style minus the overlapped
/// frame bits rather than replacing it wholesale, so WS_CLIPCHILDREN and the
/// rest survive the round trip.
pub fn enterFullscreen(self: *Window, trigger: fullscreen_exit.Trigger) void {
    const hwnd = self.hwnd orelse return;
    if (self.is_fullscreen) return;
    var wp = std.mem.zeroes(w32.WINDOWPLACEMENT);
    wp.length = @sizeOf(w32.WINDOWPLACEMENT);
    self.saved_placement = if (w32.GetWindowPlacement(hwnd, &wp) != 0) wp else null;
    self.saved_style = w32.GetWindowLongW(hwnd, w32.GWL_STYLE);
    _ = w32.SetWindowLongW(hwnd, w32.GWL_STYLE, self.saved_style & ~w32.WS_OVERLAPPEDWINDOW);
    self.is_fullscreen = true;
    self.fitFullscreenToMonitor();
    log.info("fullscreen enter trigger={t} placement_saved={}", .{ trigger, self.saved_placement != null });

    self.fullscreen_notice_until_ms = std.time.milliTimestamp() + fullscreen_exit.NOTICE_MS;
    _ = w32.SetTimer(hwnd, FULLSCREEN_POLL_TIMER_ID, fullscreen_exit.POLL_MS, null);
    self.fullscreenPollTick();
}

/// Leave full screen: style, placement and frame back exactly as they were.
pub fn leaveFullscreen(self: *Window, trigger: fullscreen_exit.Trigger) void {
    const hwnd = self.hwnd orelse return;
    if (!self.is_fullscreen) return;
    _ = w32.KillTimer(hwnd, FULLSCREEN_POLL_TIMER_ID);
    self.fullscreen_notice_until_ms = 0;
    if (self.fullscreen_exit_btn) |b| b.hide();
    self.is_fullscreen = false;

    _ = w32.SetWindowLongW(hwnd, w32.GWL_STYLE, self.saved_style);
    if (self.saved_placement) |wp| {
        _ = w32.SetWindowPlacement(hwnd, &wp);
    }
    _ = w32.SetWindowPos(
        hwnd,
        null,
        0,
        0,
        0,
        0,
        w32.SWP_NOMOVE | w32.SWP_NOSIZE | w32.SWP_NOZORDER | w32.SWP_NOOWNERZORDER | w32.SWP_FRAMECHANGED,
    );
    log.info("fullscreen exit trigger={t}", .{trigger});
}

/// Cover the window's monitor. Also re-run on a display or DPI change while
/// full screen, so a Remote Desktop resize or reconnect never leaves the
/// window at the old size with nothing to grab.
pub fn fitFullscreenToMonitor(self: *Window) void {
    const hwnd = self.hwnd orelse return;
    if (!self.is_fullscreen) return;
    const monitor = w32.MonitorFromWindow(hwnd, w32.MONITOR_DEFAULTTONEAREST);
    var mi: w32.MONITORINFO = undefined;
    mi.cbSize = @sizeOf(w32.MONITORINFO);
    if (w32.GetMonitorInfoW(monitor, &mi) == 0) return;
    _ = w32.SetWindowPos(
        hwnd,
        null,
        mi.rcMonitor.left,
        mi.rcMonitor.top,
        mi.rcMonitor.right - mi.rcMonitor.left,
        mi.rcMonitor.bottom - mi.rcMonitor.top,
        w32.SWP_NOZORDER | w32.SWP_NOOWNERZORDER | w32.SWP_FRAMECHANGED,
    );
}

/// One tick of the full-screen way-out (T2011): decide what the "Exit full
/// screen" button shows, from the pointer and the notice clock, and show it.
pub fn fullscreenPollTick(self: *Window) void {
    const hwnd = self.hwnd orelse return;
    if (!self.is_fullscreen) {
        _ = w32.KillTimer(hwnd, FULLSCREEN_POLL_TIMER_ID);
        return;
    }
    if (self.fullscreen_exit_btn == null) {
        self.fullscreen_exit_btn = FullscreenExit.create(
            self.app.core_app.alloc,
            self,
            hwnd,
            self.app.hinstance,
        ) catch |err| {
            log.warn("fullscreen exit button create failed err={}", .{err});
            return;
        };
    }
    const btn = self.fullscreen_exit_btn.?;

    var wr: w32.RECT = undefined;
    if (w32.GetWindowRect(hwnd, &wr) == 0) return;
    var pt = w32.POINT{ .x = 0, .y = 0 };
    var over = false;
    if (comptime builtin.mode == .Debug) {
        if (self.fullscreen_test_pointer) |tp| {
            pt = tp;
            over = tp.x >= wr.left and tp.x < wr.right and tp.y >= wr.top and tp.y < wr.bottom;
        }
    }
    if (self.fullscreen_test_pointer == null) {
        if (w32.GetCursorPos_(&pt) != 0) {
            if (w32.WindowFromPoint(pt)) |under| {
                const root = w32.GetAncestor(under, w32.GA_ROOT) orelse under;
                // The button is a top-level popup of its own; its owner is us.
                over = root == hwnd or root == btn.hwnd;
            }
        }
    }

    const mode = fullscreen_exit.decide(btn.mode, .{
        .fullscreen = true,
        .pointer_over = over,
        .pointer_y = pt.y - wr.top,
        .now_ms = std.time.milliTimestamp(),
        .notice_until_ms = self.fullscreen_notice_until_ms,
        .card_bottom = btn.card_bottom,
        .scale = self.scale,
    });

    var key_buf: [64]u8 = undefined;
    const key: ?[]const u8 = if (self.app.config.keybind.set.getTrigger(.toggle_fullscreen)) |t|
        key_buf[0..menu_label.formatTrigger(t, &key_buf)]
    else
        null;
    const config = &self.app.config;
    btn.show(mode, key, self.scale, .{
        .r = config.background.r,
        .g = config.background.g,
        .b = config.background.b,
    });
}

/// Resize so the CLIENT area is exactly `size` pixels, keeping position
/// and z-order. Used to apply the window-setup `initial_size` and by
/// `reset_window_size` (T66).
pub fn setClientSize(self: *Window, size: ClientSize) void {
    const hwnd = self.hwnd orelse return;
    const wanted = frame_size.Size{
        .w = @intCast(size.width),
        .h = @intCast(size.height),
    };

    // Derive the outer size from THIS window's own measured frame, not from
    // AdjustWindowRectEx: T254 took over WM_NCCALCSIZE and keeps the caption
    // band inside the client area, so the stock WS_OVERLAPPEDWINDOW
    // prediction lands the client a caption band too tall (T360). The
    // measured outer−client delta is exact for whatever frame this window
    // actually has. Minimized, the rects describe the minimized shell rather
    // than the frame, so fall back to the stock prediction there.
    var outer: ?frame_size.Size = null;
    if (w32.IsIconic(hwnd) == 0) {
        var wr: w32.RECT = undefined;
        var cr: w32.RECT = undefined;
        if (w32.GetWindowRect(hwnd, &wr) != 0 and w32.GetClientRect(hwnd, &cr) != 0) {
            outer = frame_size.outerForClient(
                wanted,
                .{ .w = wr.right - wr.left, .h = wr.bottom - wr.top },
                .{ .w = cr.right - cr.left, .h = cr.bottom - cr.top },
            );
        }
    }
    if (outer == null) {
        var rect = w32.RECT{ .left = 0, .top = 0, .right = wanted.w, .bottom = wanted.h };
        _ = w32.AdjustWindowRectEx(&rect, w32.WS_OVERLAPPEDWINDOW, 0, 0);
        outer = .{ .w = rect.right - rect.left, .h = rect.bottom - rect.top };
    }
    _ = w32.SetWindowPos(
        hwnd,
        null,
        0,
        0,
        outer.?.w,
        outer.?.h,
        w32.SWP_NOZORDER | w32.SWP_NOMOVE,
    );
}

/// Return the client area to this window's configured default size — the
/// `reset_window_size` action (T66). 800×600 only when the config never set
/// one. Shared by the App action arm (which addresses the window through a
/// core surface) and the viewer-chord dispatch (which has no surface to
/// address it through, T682), so the fallback is spelled exactly once.
pub fn resetToDefaultSize(self: *Window) void {
    // The fallback is 800x600 DIP at the window's own scale (T1971), the same
    // default a new window opens at.
    const dpi: u32 = if (self.hwnd) |h| w32.GetDpiForWindow(h) else 0;
    self.setClientSize(self.default_client_size orelse .{
        .width = @intCast(window_placement.scaleDim(window_placement.DEFAULT_DIP_W, window_placement.BASE_DPI, dpi)),
        .height = @intCast(window_placement.scaleDim(window_placement.DEFAULT_DIP_H, window_placement.BASE_DPI, dpi)),
    });
}

/// Toggle window decorations (title bar + borders) on/off.
pub fn toggleWindowDecorations(self: *Window) void {
    const hwnd = self.hwnd orelse return;
    const style = w32.GetWindowLongW(hwnd, w32.GWL_STYLE);
    const has_decorations = (style & w32.WS_CAPTION) != 0;

    if (has_decorations) {
        // Remove decorations: strip caption and thick frame.
        const new_style = style & ~@as(u32, w32.WS_CAPTION | w32.WS_THICKFRAME);
        _ = w32.SetWindowLongW(hwnd, w32.GWL_STYLE, new_style);
    } else {
        // Restore decorations.
        const new_style = style | w32.WS_CAPTION | w32.WS_THICKFRAME;
        _ = w32.SetWindowLongW(hwnd, w32.GWL_STYLE, new_style);
    }
    // Force frame recalculation.
    _ = w32.SetWindowPos(hwnd, null, 0, 0, 0, 0, w32.SWP_NOZORDER | w32.SWP_FRAMECHANGED | w32.SWP_NOMOVE | w32.SWP_NOSIZE);
}
/// Persist the window's outer size + maximized flag as the placement
/// memory for future windows (T85). When maximized, the RESTORED size is
/// stored (WINDOWPLACEMENT.rcNormalPosition, Windows convention) so a
/// later un-maximized window opens at the last real user size.
pub fn savePlacement(self: *Window, maximized: bool) void {
    if (self.is_quick_terminal) return;
    const hwnd = self.hwnd orelse return;

    var w: i32 = 0;
    var h: i32 = 0;
    if (maximized) {
        var wp: w32.WINDOWPLACEMENT = undefined;
        wp.length = @sizeOf(w32.WINDOWPLACEMENT);
        if (w32.GetWindowPlacement(hwnd, &wp) == 0) return;
        w = wp.rcNormalPosition.right - wp.rcNormalPosition.left;
        h = wp.rcNormalPosition.bottom - wp.rcNormalPosition.top;
    } else {
        var r: w32.RECT = .{ .left = 0, .top = 0, .right = 0, .bottom = 0 };
        if (w32.GetWindowRect(hwnd, &r) == 0) return;
        w = r.right - r.left;
        h = r.bottom - r.top;
    }
    if (w < window_memory.MIN_DIM or h < window_memory.MIN_DIM) return;
    if (w > window_memory.MAX_DIM or h > window_memory.MAX_DIM) return;

    // T220: two stores record window geometry — the placement memory (one
    // global "last user-chosen size", read by NEW windows) and the
    // session-layout manifest (a per-window frame, replayed by restore).
    // The manifest is authoritative for a RESTORED window's frame, so it
    // must never be staler than the placement memory: a debounced write
    // here (the old `markLayoutDirty`) left a 250ms window in which a
    // crash/kill stranded the manifest — and the agent's layout blobs — at
    // the pre-resize frame, and the relaunch "forgot" the resize even
    // though the placement file already knew it. User geometry gestures
    // are already coalesced to their end (drag end, maximize/restore
    // transition), so both stores are written in the same breath: manifest
    // FIRST, placement second — a crash between the two writes then leaves
    // only the store restore does not read stale.
    // T412: `.reuse` — a drag moved the FRAME, not the content, and this call
    // is synchronous on the UI thread at the end of every gesture. Re-dumping
    // eight busy panes' screens here measured 991 ms, which is the drag
    // visibly sticking when the user lets go.
    if (self.app.config.@"session-persistence") self.app.syncSessionLayout(.reuse);
    const dpi = w32.GetDpiForWindow(hwnd);
    window_memory.save(self.app.core_app.alloc, .{
        .width = w,
        .height = h,
        .maximized = maximized,
        // T1971: the scale these pixels mean, so the next window converts.
        .dpi = if (dpi >= window_memory.MIN_DPI and dpi <= window_memory.MAX_DPI) dpi else null,
    });
}

/// The DPI a new top-level window will open at (T1971): the monitor of the
/// window it cascades from when there is one, else the primary monitor - which
/// is where `CW_USEDEFAULT` puts it - read as it is NOW. `GetDpiForSystem` is
/// only the last resort: for a per-monitor-aware process it is the scale at
/// sign-in, which a Remote Desktop reconnect at another scale leaves stale.
pub fn creationDpi(app: *const App) u32 {
    if (app.windows.items.len > 0) {
        if (app.windows.items[app.windows.items.len - 1].hwnd) |ph| {
            const d = w32.GetDpiForWindow(ph);
            if (d != 0) return d;
        }
    }
    if (w32.MonitorFromPoint(.{ .x = 0, .y = 0 }, w32.MONITOR_DEFAULTTOPRIMARY)) |mon| {
        var dx: u32 = 0;
        var dy: u32 = 0;
        if (w32.GetDpiForMonitor(mon, w32.MDT_EFFECTIVE_DPI, &dx, &dy) == 0 and dx != 0) return dx;
    }
    const sys = w32.GetDpiForSystem();
    return if (sys != 0) sys else window_placement.BASE_DPI;
}
