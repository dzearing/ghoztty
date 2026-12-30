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
const window_broadcast = @import("window_broadcast.zig");

const HELD_TITLE_TIMER_ID = Window.HELD_TITLE_TIMER_ID;
const debug_build = Window.debug_build;
const log = Window.log;
const systemUsesLightTheme = Window.systemUsesLightTheme;

/// Whether this window is a single-window-mode workspace (T3182): it has
/// no tabs of its own - a new tab is a new workspace, and `goto_tab` walks
/// the workspaces.
pub fn isWorkspace(self: *const Window) bool {
    return self.app.workspaces.manages(@constCast(self));
}

/// The `new_tab` action, the strip's + and its menu (T3182, Mac `newTab`):
/// a tab of this window, or in single-window mode a new workspace, which a
/// manual open puts on show.
pub fn newTab(self: *Window) void {
    if (self.isWorkspace()) {
        log.info("new_tab opens a workspace", .{});
        return self.app.newWindowFrom(self);
    }
    _ = self.addTab() catch |err| {
        log.err("failed to create new tab: {}", .{err});
    };
}

/// The `goto_tab` action (T3182): this window's tabs, or in single-window
/// mode the workspaces in the all-windows list's order.
pub fn gotoTab(self: *Window, target: apprt.action.GotoTab) bool {
    if (self.isWorkspace()) return self.app.gotoWorkspaceTab(self, @intFromEnum(target));
    return self.selectTab(target);
}

pub fn selectTab(self: *Window, target: apprt.action.GotoTab) bool {
    if (self.tab_count <= 1) return false;
    const idx: usize = switch (target) {
        .previous => if (self.active_tab > 0) self.active_tab - 1 else self.tab_count - 1,
        .next => if (self.active_tab + 1 < self.tab_count) self.active_tab + 1 else 0,
        .last => self.tab_count - 1,
        _ => blk: {
            // GotoTab carries a c_int; clamp positive before casting so a
            // negative sentinel doesn't panic the @intCast. The configured
            // value is 1-indexed (goto_tab:1 = first tab) and out-of-range
            // selects the last tab, matching the Mac (TerminalController
            // onGotoTab) and GTK behavior.
            const raw = @intFromEnum(target);
            if (raw < 1) return false;
            const n: usize = @intCast(raw);
            break :blk @min(n - 1, self.tab_count - 1);
        },
    };
    self.selectTabIndex(idx);
    self.invalidateTabBar();
    return true;
}

/// Move the active tab by a relative offset, wrapping cyclically.
pub fn moveTab(self: *Window, amount: isize) void {
    if (self.tab_count <= 1) return;
    const n: isize = @intCast(self.active_tab);
    const count: isize = @intCast(self.tab_count);
    const new_index: usize = @intCast(@mod(n + amount, count));
    if (new_index == self.active_tab) return;

    // Swap all tab state between active_tab and new_index.
    std.mem.swap(SplitTree(PaneView), &self.tab_trees[self.active_tab], &self.tab_trees[new_index]);
    std.mem.swap(*PaneView, &self.tab_active_pane[self.active_tab], &self.tab_active_pane[new_index]);
    std.mem.swap(pane_id.Buf, &self.tab_uuid[self.active_tab], &self.tab_uuid[new_index]);
    std.mem.swap(u64, &self.tab_opened[self.active_tab], &self.tab_opened[new_index]);
    std.mem.swap([256]u16, &self.tab_titles[self.active_tab], &self.tab_titles[new_index]);
    std.mem.swap(u16, &self.tab_title_lens[self.active_tab], &self.tab_title_lens[new_index]);
    std.mem.swap(bool, &self.tab_title_pinned[self.active_tab], &self.tab_title_pinned[new_index]);
    std.mem.swap(tab_color.TabColor, &self.tab_colors[self.active_tab], &self.tab_colors[new_index]);
    // Hero state travels with the tab too (was missed when hero mode
    // landed — moveTabTo already handles it; this path didn't).
    std.mem.swap(bool, &self.tab_hero_active[self.active_tab], &self.tab_hero_active[new_index]);
    std.mem.swap(u16, &self.tab_hero_index[self.active_tab], &self.tab_hero_index[new_index]);
    std.mem.swap(f32, &self.tab_hero_ratio[self.active_tab], &self.tab_hero_ratio[new_index]);
    std.mem.swap(bool, &self.tab_hero_resized[self.active_tab], &self.tab_hero_resized[new_index]);
    std.mem.swap(?f32, &self.tab_hero_width[self.active_tab], &self.tab_hero_width[new_index]);
    std.mem.swap(i32, &self.tab_hero_scroll[self.active_tab], &self.tab_hero_scroll[new_index]);
    self.active_tab = new_index;
    self.invalidateTabBar();
}

/// Update the top-level window title to match the active tab's title.
/// The OS apps color scheme, as the core's `apprt.ColorScheme`.
pub fn systemColorScheme() apprt.ColorScheme {
    return if (systemUsesLightTheme()) .light else .dark;
}

/// Report the OS color scheme to every pane in this window (T26). Drives
/// OSC 10/11 light/dark queries and `light:`/`dark:` conditional config —
/// the terminal-side signal, distinct from the DWM chrome theme.
pub fn reportColorScheme(self: *Window) void {
    const scheme = systemColorScheme();
    for (0..self.tab_count) |i| {
        var it = self.tab_trees[i].iterator();
        while (it.next()) |entry| {
            // A viewer pane takes the same signal through its profile's
            // `PreferredColorScheme`, which is what the bundled viewer CSS and
            // the hljs themes key on (T90a design §14) — the viewer half of
            // the same OS report, not a second mechanism.
            if (entry.view.viewer()) |v| {
                v.setColorScheme(scheme == .dark);
                continue;
            }
            const surface = entry.view.surface() orelse continue;
            if (!surface.core_surface_ready) continue;
            surface.core_surface.colorSchemeCallback(scheme) catch |err| {
                log.warn("color scheme callback failed err={}", .{err});
            };
        }
    }
}

/// Forward a top-level-only message to every pane in every tab (T1579).
///
/// A terminal pane is a `WS_CHILD` and is never sent `WM_DPICHANGED` or the
/// `WM_SETTINGCHANGE` broadcast; before this it heard them only through its
/// search/palette popups, i.e. only while one was open. Hidden tabs included:
/// they are on the new monitor too, and nothing re-reads the scale when a tab
/// is shown. `dpi` is required for `.dpi_changed`. Returns how many panes
/// were owed something, for the debug oracle.
pub fn forwardToPanes(self: *Window, event: window_broadcast.Event, dpi: ?u32) usize {
    var reached: usize = 0;
    for (0..self.tab_count) |i| {
        var it = self.tab_trees[i].iterator();
        while (it.next()) |entry| {
            if (entry.view.viewer()) |v| {
                const action = window_broadcast.actionFor(event, .viewer);
                if (action.rescale) {
                    if (dpi) |d| v.setDpi(d);
                }
                if (action.recheck_hosting) v.recheckHosting();
                if (action.any()) reached += 1;
                continue;
            }
            const surface = entry.view.surface() orelse continue;
            const action = window_broadcast.actionFor(event, .terminal);
            if (action.rescale) surface.handleDpiChange(dpi);
            if (action.reread_scrollbar) surface.handleSettingsChange();
            if (action.any()) reached += 1;
        }
    }
    return reached;
}

/// Adopt a new DPI for the whole window (T1579): the chrome's scale and fonts,
/// every pane, and the size Windows suggests for the new monitor.
pub fn handleDpiChanged(self: *Window, hwnd: w32.HWND, dpi: u32, suggested: ?*const w32.RECT) void {
    self.scale = window_broadcast.scaleFromDpi(dpi);
    self.createTabFont();
    // Panes first, so the relayout the resize below causes sizes every grid
    // with the new font rather than the old one.
    const panes = self.forwardToPanes(.dpi_changed, dpi);
    // DISCRETE (T4392), as the tab switch is (T2738): a DPI flip happens once
    // and every pane's next frame is a cold one - a font rasterized at a new
    // scale, at a new size. One motion tick's budget ran out on it under box
    // load (25-29 ms spent of 16, 3 of 3 runs) and showed panes at the old
    // size. Covers the WM_SIZE the suggested rect raises as well as the
    // relayout below.
    const budget_was = self.frame_wait_budget_ms;
    self.frame_wait_budget_ms = drag_perf.discrete_wait_ms;
    defer self.frame_wait_budget_ms = budget_was;
    if (self.placing_exact_frame) {
        log.debug("window dpi changed during an exact placement; keeping the placed rect", .{});
    } else if (self.is_fullscreen) {
        // Full screen covers the monitor, not the size Windows suggests for
        // a framed window there (T2011).
        self.fitFullscreenToMonitor();
    } else if (suggested) |r| {
        _ = w32.SetWindowPos(
            hwnd,
            null,
            r.left,
            r.top,
            r.right - r.left,
            r.bottom - r.top,
            w32.SWP_NOZORDER | w32.SWP_NOACTIVATE,
        );
    }
    // Always relayout: the chrome's band height moved with the scale even when
    // the outer size did not, and an unchanged size raises no WM_SIZE.
    self.handleResize("dpi", false);
    self.invalidateChrome();
    // The oracle for dpi-change.ps1: a DPI change cannot be photographed on a
    // box whose monitors share a scale, so the window states what it adopted
    // and how many panes it told.
    log.debug("window dpi changed dpi={} panes={}", .{ dpi, panes });
}

/// Highest-priority activity state across every pane in every tab
/// (needs_input > busy > idle).
pub fn activityAggregate(self: *Window) terminal.osc.Command.ActivityState {
    var aggregate: terminal.osc.Command.ActivityState = .idle;
    for (0..self.tab_count) |i| {
        var it = self.tab_trees[i].iterator();
        while (it.next()) |entry| {
            const surface = entry.view.surface() orelse continue;
            switch (surface.activity_state) {
                .needs_input => return .needs_input,
                .busy => aggregate = .busy,
                .idle => {},
            }
        }
    }
    return aggregate;
}

/// The bell glyph tab `i`'s title leads with, or nothing (T1890). Keyed on the
/// tab's focused pane, the one whose title the tab shows - Mac reads the bell
/// of the surface it takes the title from.
pub fn tabBellPrefix(self: *const Window, i: usize) []const u16 {
    const surface = self.tab_active_pane[i].surface() orelse return &.{};
    return bell_math.titlePrefix(self.app.config.@"bell-features".title, surface.bell);
}

/// A pane's bell mark moved (T1890): the sidebar dot, the pane's frame (T1919),
/// and - when that pane is the one a tab is titled after - the window title
/// and its tab's label.
pub fn onPaneBellChanged(self: *Window) void {
    self.updateWindowTitle(); // also re-syncs the sidebar
    self.updateBellBorders();
    if (self.tab_count > 0) log.info("bell title prefix={} tab={d}", .{
        self.tabBellPrefix(self.active_tab).len > 0,
        self.active_tab,
    });
    self.invalidateTabBar();
}

/// Feed the window's activity aggregate to the attention rule (T2907) and
/// flash the taskbar button when it says so - the Windows translation of Mac's
/// `requestUserAttention(.informationalRequest)` Dock bounce, with the same
/// flash the bell's `attention` feature uses. Logs every move into or out of
/// `needs_input` (a repeat set logs nothing), which is the oracle for
/// set-state-attention.ps1.
///
/// A parked workspace (T3186) moves its tracker exactly the same - its state
/// never pauses - and asks on the shared window on show (`attentionHwnd`):
/// on Mac its `window` is nil, so never key, so a parked workspace that starts
/// waiting on a question always requests attention for the app's one window.
pub fn noteActivityAggregate(
    self: *Window,
    aggregate: terminal.osc.Command.ActivityState,
) void {
    const needs_input = aggregate == .needs_input;
    if (needs_input == self.activity_attention.needs_input) return;
    const target = self.attentionHwnd();
    const active = if (target) |h| w32.windowIsActive(h) else false;
    const flash = self.activity_attention.observe(needs_input, active) and target != null;
    if (flash) {
        var fwi: w32.FLASHWINFO = .{
            .cbSize = @sizeOf(w32.FLASHWINFO),
            .hwnd = target.?,
            .dwFlags = w32.FLASHW_ALL | w32.FLASHW_TIMERNOFG,
            .uCount = 2,
            .dwTimeout = 0,
        };
        _ = w32.FlashWindowEx(&fwi);
    }
    log.info("activity attention needs_input={} active={} flash={} parked={} target={d}", .{
        needs_input, active, flash, self.hwnd == null, if (target) |h| @intFromPtr(h) else 0,
    });
}

/// The top-level an attention request from this window flashes (T3186): its
/// own, or - a parked workspace has none - the shared window, which belongs
/// to the workspace on show. Null when nothing has a window yet.
pub fn attentionHwnd(self: *Window) ?w32.HWND {
    if (self.hwnd) |h| return h;
    const target = self.app.workspaces.attentionTarget(self) orelse return null;
    return target.hwnd;
}

pub fn updateWindowTitle(self: *Window) void {
    // Activity first, window or not: a parked workspace has no title to set,
    // but its state never pauses (T3186) - it can still ask for attention,
    // and the shared window reports the most urgent of every workspace.
    const aggregate = self.activityAggregate();
    self.noteActivityAggregate(aggregate);
    if (self.app.workspaces.manages(self)) self.app.refreshWindowActivity();

    const hwnd = self.hwnd orelse return;
    // An activity change lands here from both the OSC and the CLI paths; the
    // sidebar shows it per pane (T1828). Coalesced (T1935): this runs on every
    // title change, and a spinner title changes ten times a second.
    defer self.scheduleSidebarSync();

    var buf: [title_buf_len]u16 = undefined;
    const title = self.composeTitle(&buf, aggregate) orelse return;

    // Nobody can see this window: hold the title (T2912, Mac 68a8344f0). It
    // lands when the window shows, or `held_title.interval_ms` after the
    // first hold, so the taskbar and screen readers are never far behind.
    // `+list` reads the held title at once (`currentTitle`).
    switch (held_title.decide(self.titleHidden(hwnd), self.title_landed)) {
        .hold => {
            if (self.title_hold.hold(title)) self.armHeldTitleTimer(hwnd);
            return;
        },
        .apply => {},
    }
    // Seen: whatever was held is replaced by this title, and an owed strip
    // repaint is paid now.
    const owed = self.title_hold.take();
    if (owed.disarm) _ = w32.KillTimer(hwnd, HELD_TITLE_TIMER_ID);
    if (owed.tab_bar) self.invalidateTabBar();
    self.setWindowTextNow(hwnd, title);
}

pub const title_buf_len = 288;

/// The title this window shows, composed from its own state: the bell glyph,
/// the pin or the active tab's title, the activity suffix, the debug mark.
/// Null when there is nothing to show (no pin and no tabs). Needs no HWND, so
/// a parked workspace (T3185) has a title to report while it has no window.
pub fn composeTitle(
    self: *Window,
    buf: *[title_buf_len]u16,
    aggregate: terminal.osc.Command.ActivityState,
) ?[:0]const u16 {
    // A rung pane's bell glyph leads the title (`bell-features = title`,
    // T1890) - over a pinned title too, as Mac's computeTitle does.
    var len: usize = 0;
    if (self.tab_count > 0) {
        const prefix = self.tabBellPrefix(self.active_tab);
        @memcpy(buf[0..prefix.len], prefix);
        len = prefix.len;
    }

    // Base title: the override if set, else the active tab's title.
    if (self.title_override) |override| {
        len += std.unicode.utf8ToUtf16Le(buf[len..][0..256], override) catch 0;
    } else {
        if (self.tab_count == 0) return null;
        const n = self.tab_title_lens[self.active_tab];
        @memcpy(buf[len..][0..n], self.tab_titles[self.active_tab][0..n]);
        len += n;
    }

    // Activity suffix (`+set-state` / OSC 7777), matching the Mac's
    // " (busy)" / " (question)" title decoration. The title shows the state's
    // HUMAN name (`displayLabel`), never its machine token — `needs_input`
    // reads " (question)" here while the CLI flag, the OSC payload and the
    // accessibility attribute keep saying `needs_input` (T465).
    const suffix: ?[]const u16 = switch (aggregate) {
        .idle => null,
        inline else => |state| comptime std.unicode.utf8ToUtf16LeStringLiteral(
            " (" ++ state.displayLabel() ++ ")",
        ),
    };
    if (suffix) |s| {
        @memcpy(buf[len..][0..s.len], s);
        len += s.len;
    }

    // Debug builds mark themselves in the title (and thus the taskbar) so
    // a dev instance is never mistaken for the installed release. The other
    // half of that marking is the tinted chrome band (T43, `chromePalette`);
    // this one reaches the taskbar and Alt-Tab, where no pixel of ours does.
    if (comptime debug_build) {
        const dbg = std.unicode.utf8ToUtf16LeStringLiteral(" [DEBUG]");
        @memcpy(buf[len..][0..dbg.len], dbg);
        len += dbg.len;
    }

    buf[len] = 0;
    return buf[0..len :0];
}

/// Set the window text and dirty what is painted from it.
pub fn setWindowTextNow(self: *Window, hwnd: w32.HWND, text: [:0]const u16) void {
    _ = w32.SetWindowTextW(hwnd, text.ptr);
    self.title_landed = true;

    // T265: merged, a PINNED title is painted in the row's drag band by
    // `paintTabBar`, from this window text — so any change to it (the pin
    // itself, an activity suffix) has to dirty the strip's half of the band.
    // Unpinned nothing is painted there, and the transitions are
    // `setTitleOverride`'s to invalidate.
    if (self.mergedChrome() and self.title_override != null) self.invalidateTabBar();
}

/// Nobody can see this window's caption or tab strip: the visibility poll
/// says it is covered, cloaked or the session is locked (`occluded`), or it is
/// minimized - which WM_SIZE knows before the next poll does.
pub fn titleHidden(self: *const Window, hwnd: w32.HWND) bool {
    return self.occluded or w32.IsIconic(hwnd) != 0;
}

pub fn armHeldTitleTimer(self: *Window, hwnd: w32.HWND) void {
    if (w32.SetTimer(hwnd, HELD_TITLE_TIMER_ID, held_title.interval_ms, null) == 0) {
        // No timer: never leave a title stranded - land it now.
        self.landHeldTitle();
        return;
    }
    log.debug("title held: window hidden", .{});
}

/// Land a title (and tab-strip repaint) held while the window was hidden:
/// on reveal, on restore from minimized, and when the interval runs out.
pub fn landHeldTitle(self: *Window) void {
    const hwnd = self.hwnd orelse return;
    const owed = self.title_hold.take();
    if (owed.disarm) _ = w32.KillTimer(hwnd, HELD_TITLE_TIMER_ID);
    if (owed.title) |t| self.setWindowTextNow(hwnd, t);
    if (owed.tab_bar) self.invalidateTabBar();
    if (owed.title != null or owed.tab_bar) log.debug("title landed title={} tab_bar={}", .{ owed.title != null, owed.tab_bar });
}

/// The window's title as of now, a held one included (T2912): what `+list`
/// and copy-title report, so a reader that bypasses the screen is never
/// behind. Returns a slice of `out` or of the held buffer.
///
/// A parked workspace (T3185, Mac 9b05b54a4) has no window text to read, so
/// its title is composed from its own state - the one it shows when it next
/// comes on show - rather than reported empty.
pub fn currentTitle(self: *Window, out: []u16) []const u16 {
    const hwnd = self.hwnd orelse {
        var buf: [title_buf_len]u16 = undefined;
        const t = self.composeTitle(&buf, self.activityAggregate()) orelse return out[0..0];
        const n = @min(t.len, out.len);
        @memcpy(out[0..n], t[0..n]);
        return out[0..n];
    };
    const n = w32.GetWindowTextW(hwnd, out.ptr, @intCast(out.len));
    const held = self.title_hold.current(out[0..@intCast(@max(n, 0))]);
    return held[0..@min(held.len, out.len)];
}

/// Set (or clear, with null) the window title pin. Owned copy; wins over
/// tab/pane titles until cleared, like the Mac windowTitleOverride. An
/// empty title clears too (T92) — "pin empty" is never meaningful.
/// A script's pin (`+rename`, `+new-window --title`); see `setTitleOverrideBy`.
pub fn setTitleOverride(self: *Window, title: ?[]const u8) void {
    self.setTitleOverrideBy(title, .script);
}

/// Set (or clear) the pin as `setter` - the user's outranks a script's
/// `+rename` until cleared (T2404, `window_title_owner`).
pub fn setTitleOverrideBy(self: *Window, title: ?[]const u8, setter: window_title_owner.Setter) void {
    const alloc = self.app.core_app.alloc;
    const copy: ?[:0]u8 = if (title) |t|
        (if (t.len == 0) null else alloc.dupeZ(u8, t) catch return)
    else
        null;
    if (self.title_override) |old| alloc.free(old);
    self.title_override = copy;
    self.title_set_by_user = window_title_owner.byUserAfterSet(title, setter);
    self.updateWindowTitle();
    // T265: the pin appearing or clearing changes what the band shows — the
    // standalone caption's title text, or the merged row's drag-band title.
    // `updateWindowTitle` only dirties the band WHILE pinned, so the clear
    // transition (painted title → bare band) is erased here. The whole band:
    // merged, the painted title lives in the STRIP's half, which
    // `invalidateCaption` no longer reaches (T3143).
    self.invalidateChrome();
    self.app.markLayoutDirty(); // T89f: window title pin changed → re-persist
    // T3352: a relay window keeps its pin across a relaunch too (Mac
    // `updateWindowTitleOverride`); the local layout above skips it.
    if (self.relay_manifest_id) |*id|
        self.app.relay_manifest.setTitle(id, self.title_override, self.title_set_by_user);
    // --title is applied after presentation; a scripted pin on a parked
    // workspace has no sidebar of its own. User renames keep the old path:
    // their drag handler borrows group keys until it saves the new order.
    if (setter == .script and self.isParked()) {
        PaneSidebar.refreshScopes(self.app.windows.items, null);
    } else {
        self.syncPaneSidebar();
    }
}

/// Called when a pane's title changes. Updates the stored tab title
/// and refreshes the window title bar / tab bar if needed. T92: a
/// user-pinned tab title ignores pane-driven updates, and only the
/// tab's focused pane drives the tab title (Mac parity — background
/// panes keep their own pane title without relabeling the tab).
///
/// Takes the LEAF, not a Surface: a viewer names itself too (T383), and it was
/// the `*Surface` in this signature that made "pane" and "terminal" the same
/// word here — the exact thing `PaneView` exists to separate.
pub fn onPaneTitleChanged(self: *Window, pane: *PaneView, title: [:0]const u8) void {
    // Every pane's title is on the sidebar, not only the focused one's (T1828).
    // Coalesced (T1935): a spinner title changes ten times a second.
    self.scheduleSidebarSync();
    const tab_idx = self.findTabIndex(pane) orelse return;
    // And on its header (T4275), on the same coalesced beat.
    if (tab_idx == self.active_tab) self.notePaneHeaderStale(pane);
    // A tucked pane's strip carries its name (T2109). Only a hidden pane of
    // the tab on show can have one, so a spinner in a pane on show costs
    // nothing here - and a hidden one costs its strip alone (T2988).
    if (tab_idx == self.active_tab) if (pane.hwnd()) |h| if (w32.IsWindowVisible(h) == 0)
        self.invalidateTuckedStripName(pane);
    if (self.tab_title_pinned[tab_idx]) return;
    if (self.tab_active_pane[tab_idx] != pane) return;
    var wbuf: [256]u16 = undefined;
    const wlen = std.unicode.utf8ToUtf16Le(&wbuf, title) catch 0;
    const len: u16 = @intCast(@min(wlen, 255));
    // The caption and the tab label already say this: re-setting the caption
    // is a frame repaint for nothing (T2428), the same guard refreshTabTitle
    // has.
    if (len == self.tab_title_lens[tab_idx] and
        std.mem.eql(u16, self.tab_titles[tab_idx][0..len], wbuf[0..len]))
        return;
    @memcpy(self.tab_titles[tab_idx][0..len], wbuf[0..len]);
    self.tab_title_lens[tab_idx] = len;
    if (tab_idx == self.active_tab) self.updateWindowTitle();
    self.invalidateTabLabel();
}

/// Re-derive a tab's title from its focused pane (no-op while the tab
/// title is user-pinned). Called when the focused pane within a tab
/// changes so the tab label / titlebar follow the active pane (T92).
pub fn refreshTabTitle(self: *Window, tab_idx: usize) void {
    if (tab_idx >= self.tab_count) return;
    if (self.tab_title_pinned[tab_idx]) return;
    const title = self.tab_active_pane[tab_idx].title() orelse return;
    var wbuf: [256]u16 = undefined;
    const wlen = std.unicode.utf8ToUtf16Le(&wbuf, title) catch 0;
    const len: u16 = @intCast(@min(wlen, 255));
    if (len == self.tab_title_lens[tab_idx] and
        std.mem.eql(u16, self.tab_titles[tab_idx][0..len], wbuf[0..len]))
        return;
    @memcpy(self.tab_titles[tab_idx][0..len], wbuf[0..len]);
    self.tab_title_lens[tab_idx] = len;
    if (tab_idx == self.active_tab) self.updateWindowTitle();
    self.invalidateTabLabel();
}

/// A tab's label text changed. The text (`tab_titles`) is already current
/// for `+list`; the strip's repaint waits while nobody can see the window
/// (T2912) and is paid when the held title lands.
pub fn invalidateTabLabel(self: *Window) void {
    if (self.hwnd) |wh| if (self.title_landed and self.titleHidden(wh)) {
        if (self.title_hold.oweTabBar()) self.armHeldTitleTimer(wh);
        return;
    };
    self.invalidateTabBar();
}

/// Set (or clear, with null) the user's pinned tab title ("Change Tab
/// Title…" prompt / inline tab rename, T92). While pinned, pane-driven
/// title updates leave the tab title alone; clearing re-derives it from
/// the tab's focused pane.
pub fn setTabTitlePin(self: *Window, tab_idx: usize, title: ?[]const u8) void {
    if (tab_idx >= self.tab_count) return;
    if (title) |t| {
        var wbuf: [256]u16 = undefined;
        const wlen = std.unicode.utf8ToUtf16Le(&wbuf, t) catch 0;
        const len: u16 = @intCast(@min(wlen, 255));
        @memcpy(self.tab_titles[tab_idx][0..len], wbuf[0..len]);
        self.tab_title_lens[tab_idx] = len;
        self.tab_title_pinned[tab_idx] = true;
    } else {
        self.tab_title_pinned[tab_idx] = false;
        self.refreshTabTitle(tab_idx);
    }
    if (tab_idx == self.active_tab) self.updateWindowTitle();
    // T249: an explicit rename is a structural act, not title churn — the user
    // is changing what the tab IS and is looking straight at it, so the width
    // follows immediately in BOTH directions. The grow-only ratchet exists for
    // the string a shell rewrites behind your back, not for one you typed.
    self.tab_sticky_key = null;
    self.invalidateTabBar();
    self.app.markLayoutDirty(); // T89f: tab title pin changed → re-persist
    self.syncPaneSidebar(); // a tab's name on the all-windows lists (T1829)
}

/// Update tab bar visibility based on config and tab count.
/// Inputs to the tab-strip visibility decision, split out so the rule can be
/// tested without a live window (T1524 added a third input to it and there
/// was nowhere to assert the combination).
pub const TabBarInputs = struct {
    show_config: @import("../../config.zig").Config.WindowShowTabBar,
    tab_count: usize,
    /// Whether the window draws its own caption, which is where the menu
    /// button lives when the strip is gone.
    custom_caption: bool,
    is_quick_terminal: bool = false,
    rearrange_mode: bool = false,
    /// A single-window-mode workspace (T3182): it has no tabs to show.
    workspace: bool = false,
};

/// Whether the tab strip should be showing, given everything that has a say.
pub fn tabBarShouldShow(in: TabBarInputs) bool {
    if (in.is_quick_terminal) return false;
    // A workspace has one tab, always (Mac: no native tabs in single mode,
    // `tabbingMode = .disallowed`), and its rearrange drop targets are the
    // sidebar's - except where the strip is the only menu host (no caption).
    if (in.workspace) return !in.custom_caption;
    return switch (in.show_config) {
        .always => true,
        // `auto` means "show the strip when it has something to show", which
        // is tabs — a strip at one tab spends 40 DIP (2-3 terminal rows, of
        // every window, forever) displaying a choice that does not exist.
        // Mac has never shown one, so this is parity.
        //
        // The catch, and why this was `=> true` between T190 and T234: on
        // Windows there is no system menu bar, so the strip was ALSO the
        // app's only menu host, and a menu you can reach only by opening a
        // second tab is the "there's no way to get to the menu" report that
        // put the "≡" there in the first place. T234 moved that duty to the
        // caption's "…", so the strip is free to go — but ONLY on a window
        // that draws its own caption. A `window-decoration = none` window has
        // no caption to host the button, so there the strip stays and keeps
        // being the menu host.
        //
        // (The quick terminal returned above, and `never` remains the opt-out
        // — F10 / a lone Alt / the command palette still reach the menu.)
        .auto => in.tab_count > 1 or !in.custom_caption,
        .never => false,
    } or
        // Rearrange mode overrides every one of the above, `never` included
        // (T1524): the strip is where you drop a pane to move it to another
        // tab, so a hidden strip is a missing drop target rather than a
        // tidier window. It goes back to whatever the config asked for the
        // moment the mode is switched off.
        in.rearrange_mode;
}

pub fn updateTabBarVisibility(self: *Window) void {
    const should_show = tabBarShouldShow(.{
        .show_config = self.app.config.@"window-show-tab-bar",
        .tab_count = self.tab_count,
        .custom_caption = self.customCaption(),
        .is_quick_terminal = self.is_quick_terminal,
        .rearrange_mode = self.rearrange_mode,
        .workspace = self.isWorkspace(),
    });
    if (should_show != self.tab_bar_visible) {
        self.tab_bar_visible = should_show;
        self.handleResize("tabbar", false);
    }
}

/// The spans `invalidateTabBar` / `invalidateCaption` dirty (T3143): merged,
/// each stops at the seam so neither reaches the other band's painter.
pub fn chromeDirtySpans(self: *const Window) caption_layout.DirtySpans {
    const merged = self.mergedChrome();
    const band_left: ?i32 = if (merged) (if (self.captionLayout()) |l| l.band_left else null) else null;
    return caption_layout.dirtySpans(merged, band_left);
}

/// Invalidate the tab bar region so it gets repainted. Merged, only the
/// strip's half of the row (T3143): the caption's half is not this painter's.
pub fn invalidateTabBar(self: *Window) void {
    const hwnd = self.hwnd orelse return;
    var rect = w32.RECT{
        .left = 0,
        .top = self.tabBarTop(),
        .right = self.chromeDirtySpans().strip_right,
        .bottom = self.tabBarTop() + self.tabBarHeight(),
    };
    _ = w32.InvalidateRect(hwnd, &rect, 0);
    // Counted only when there is a strip to repaint (T1591; read by
    // `onConfigChange`'s debug line).
    if (rect.bottom > rect.top) self.tab_bar_invalidations +%= 1;
}

/// Invalidate the caption band so it gets repainted (T254).
///
/// `InvalidateRect`, never a `GetDC` paint: a GetDC paint does not mark the
/// region dirty, so nothing will ever reproduce it — the pixels stand until the
/// first `WM_PAINT` that covers the caption band and are then replaced by
/// whatever `paintCaption` derives from state. A caption whose CONTENT changed
/// therefore has to ask for a repaint; `GetDC` is only for a region nothing
/// will invalidate (T252, which re-measured T233's claim that such pixels are
/// invisible to `PrintWindow` — they are not; see `refreshDividerBand`).
///
/// Merged, only `[band_left, row end)` (T3143) - what `paintCaption` blits -
/// so a caption-button hover no longer re-lays out the tab run. Anything that
/// changes the strip's half too (the pinned title, a resize moving the seam)
/// uses `invalidateChrome`.
pub fn invalidateCaption(self: *Window) void {
    const hwnd = self.hwnd orelse return;
    const h = self.captionHeight();
    if (h <= 0) return;
    var rect = w32.RECT{ .left = self.chromeDirtySpans().caption_left, .top = 0, .right = caption_layout.row_end, .bottom = h };
    _ = w32.InvalidateRect(hwnd, &rect, 0);
}
test "T1524: rearrange mode forces the tab strip, and only while it is on" {
    // `auto` on a single-tab window that draws its own caption is the case
    // that hides the strip, and it is also the case where a rearrange drag
    // has nowhere to drop a pane for another tab. So this pair is the whole
    // point of the override.
    const hidden: TabBarInputs = .{
        .show_config = .auto,
        .tab_count = 1,
        .custom_caption = true,
    };
    try std.testing.expect(!tabBarShouldShow(hidden));

    var rearranging = hidden;
    rearranging.rearrange_mode = true;
    try std.testing.expect(tabBarShouldShow(rearranging));

    // `never` is an explicit opt-out and the mode overrides it too - a drop
    // target you cannot see is the same defect whichever setting hid it.
    var never_on: TabBarInputs = .{
        .show_config = .never,
        .tab_count = 3,
        .custom_caption = true,
    };
    try std.testing.expect(!tabBarShouldShow(never_on));
    never_on.rearrange_mode = true;
    try std.testing.expect(tabBarShouldShow(never_on));

    // The quick terminal has no strip at all and the mode does not give it
    // one: it is a single-surface drop-down, so there is nothing to arrange.
    try std.testing.expect(!tabBarShouldShow(.{
        .show_config = .always,
        .tab_count = 1,
        .custom_caption = true,
        .is_quick_terminal = true,
        .rearrange_mode = true,
    }));

    // T3182: a single-window-mode workspace has no tabs to show, whatever
    // the config or the mode says - unless the strip is its only menu host.
    try std.testing.expect(!tabBarShouldShow(.{
        .show_config = .always,
        .tab_count = 1,
        .custom_caption = true,
        .rearrange_mode = true,
        .workspace = true,
    }));
    try std.testing.expect(tabBarShouldShow(.{
        .show_config = .never,
        .tab_count = 1,
        .custom_caption = false,
        .workspace = true,
    }));

    // And nothing about the ordinary answers moved.
    try std.testing.expect(tabBarShouldShow(.{
        .show_config = .auto,
        .tab_count = 2,
        .custom_caption = true,
    }));
    try std.testing.expect(tabBarShouldShow(.{
        .show_config = .auto,
        .tab_count = 1,
        .custom_caption = false,
    }));
}
