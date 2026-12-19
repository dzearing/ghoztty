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
const window_sizing = @import("window_sizing.zig");
const window_resize = @import("window_resize.zig");
const window_tab_bar_input = @import("window_tab_bar_input.zig");
const window_broadcast = @import("window_broadcast.zig");

const TAB_TIP_TIMER_ID = Window.TAB_TIP_TIMER_ID;
const TipSubject = Window.TipSubject;
const composeOpaqueLayer = Window.composeOpaqueLayer;
const log = Window.log;
const systemUsesLightTheme = Window.systemUsesLightTheme;

/// Handle WM_MOUSELEAVE: reset all hover state and repaint.
pub fn handleTabBarMouseLeave(self: *Window) void {
    self.tracking_mouse = false;
    // Only a TAB tip: the pointer leaving the strip for the caption band posts
    // this leave in the same breath as the band's first WM_NCMOUSEMOVE, and in
    // either order — an unconditional hide here cancelled a pill tip the band
    // had just armed (T1417).
    self.tipHideFor(.tab);
    // T737: the pointer is off the window (or on a pane's child window), so
    // the strip is free to take any width its titles grew to want. This
    // repaints on the transition, which is where a deferred grow lands.
    self.setPointerInStrip(false);
    if (self.hover_tab != -1 or self.hover_new_tab or self.hover_new_tab_menu or self.hover_menu_btn) {
        self.hover_tab = -1;
        self.hover_close = false;
        self.hover_new_tab = false;
        self.hover_new_tab_menu = false;
        self.hover_menu_btn = false;
        self.invalidateTabBar();
    }
}

// --- The tab cwd tooltip (T447) --------------------------------------------
//
// Hovering a tab answers "which folder is this one in": a native track-mode
// tooltip under the tab shows the focused pane's working directory (or a
// viewer pane's current location), home-abbreviated to `~` and
// middle-elided — the Windows-native translation of the Mac titlebar proxy
// icon. Text derivation is pure (`tab_tooltip.zig`, none-lane tested); this
// block is only the control plumbing: a delay timer armed by the strip's
// existing hover tracking, and a comctl32 tooltip the system draws itself
// (design system: a native tooltip inherits the OS styling and is left
// alone, not owner-drawn).

/// The tooltip text for tab `idx`'s focused pane, written into `out`, or
/// null when the pane has nothing to say — a terminal whose pwd was never
/// reported, a viewer with no location. No tooltip is the honest answer
/// there, the way an empty pane reads as an answer, not an error (T181).
pub fn tabTipTextFor(self: *Window, idx: usize, out: []u8) ?[]const u8 {
    if (idx >= self.tab_count) return null;
    const pane = self.tab_active_pane[idx];
    var home_buf: [512]u8 = undefined;
    const home: ?[]const u8 = internal_os.home(&home_buf) catch null;

    // T556: when the strip ELIDED this tab's painted title, the tip carries
    // the full title as a first line above the location — the one thing a
    // hover could not previously rescue. A title that fit stays off the tip.
    var title_buf: [768]u8 = undefined; // 256 UTF-16 units × ≤3 bytes each
    const tlen = self.tab_title_lens[idx];
    // Measured above, and converted with the bounded helper (T990) so the
    // measurement is enforced rather than remembered.
    const title: []const u8 = if (tlen > 0)
        title_buf[0..utf16_text.toUtf8Truncating(
            &title_buf,
            self.tab_titles[idx][0..tlen],
        )]
    else
        "";
    const elided = self.tab_title_elided[idx];

    if (pane.surface()) |s| {
        // The OS-read live cwd first — a shell that never reports OSC 7
        // (cmd.exe) keeps the cached seed frozen at its starting directory
        // forever (T185) — then the OSC-7 cache. The same composition
        // `+list` answers with, and `livePwd` is lock-free by design
        // (T111b), so a hover can afford it.
        const alloc = self.app.core_app.alloc;
        const live = s.livePwd(alloc);
        defer if (live) |p| alloc.free(p);
        const location: []const u8 = live orelse (s.pwd orelse "");
        return tab_tooltip.tipTextTitled(out, title, elided, location, home);
    }
    if (pane.viewer()) |v| {
        const location = v.location orelse "";
        return tab_tooltip.tipTextTitled(out, title, elided, location, home);
    }
    return null;
}

/// The TOOLINFOW naming this window's single tab tool. Rebuilt per call —
/// the control identifies the tool by (hwnd, uId); everything else rides
/// along.
pub fn tabTipToolInfo(self: *Window) w32.TOOLINFOW {
    return .{
        .cbSize = @sizeOf(w32.TOOLINFOW),
        .uFlags = w32.TTF_TRACK | w32.TTF_ABSOLUTE,
        .hwnd = self.hwnd,
        .uId = 1,
        .rect = .{ .left = 0, .top = 0, .right = 0, .bottom = 0 },
        .hinst = null,
        .lpszText = @ptrCast(&self.tab_tip_text),
        .lParam = 0,
        .lpReserved = null,
    };
}

/// Create the tooltip control on first use. The dark theme is the window's own
/// (`chrome_theme.isDark`, the single light/dark answer this chrome has —
/// `system` following the OS apps theme) and applied at creation; the value it
/// used to unpack out of `DarkMode.modeForTheme` was that same answer routed
/// through the menu modes and back (T309). A mid-session flip catches up
/// because `tabTipReset` destroys the control, so the next show re-runs
/// this with the fresh answer (T557).
pub fn tabTipEnsure(self: *Window) ?w32.HWND {
    if (self.tab_tip_hwnd) |h| return h;
    // No window, no tools to attach a tip to (the tools name `self.hwnd`).
    if (self.hwnd == null) return null;

    // Unowned (`tooltip_window.zig`, T1866): a hover over a tab of a window
    // the user is not in must not lift that window. Not owned means not torn
    // down with the window either, so `releaseWindowBound` destroys it.
    const tip = tooltip_window.create(self.app.hinstance) orelse return null;

    const tip_bg = self.app.config.background;
    const dark = chrome_theme.isDark(
        self.app.config.@"window-theme",
        .{ .r = tip_bg.r, .g = tip_bg.g, .b = tip_bg.b },
        systemUsesLightTheme(),
    );
    system_colors.applyControlThemeDark(tip, dark);

    self.tab_tip_text[0] = 0;
    var ti = self.tabTipToolInfo();
    _ = w32.SendMessageW(tip, w32.TTM_ADDTOOLW, 0, @bitCast(@intFromPtr(&ti)));
    // A max width is what makes `\n` break lines (the T556 two-line
    // title+cwd tip); without one the control renders everything on one
    // line. Wide enough to never wrap on its own — the text is already
    // length-capped upstream (`tab_tooltip.max_len` per line).
    _ = w32.SendMessageW(tip, w32.TTM_SETMAXTIPWIDTH, 0, 0x7FFF);
    self.tab_tip_hwnd = tip;
    return tip;
}

/// Destroy the tooltip control so the next show recreates it (T557). The
/// dark theme is applied once, at creation (`tabTipEnsure`), so an OS
/// apps-theme flip or a `window-theme` reload would otherwise leave an
/// existing control on the stale palette for the window's lifetime. Safe
/// from any state; a pending show timer is cancelled with the hide.
pub fn tabTipReset(self: *Window) void {
    self.tabTipHide();
    // Logged before the control check: the WIRING (theme flip / config
    // reload reaches the reset) is what `test\win32\tab-tooltip.ps1`
    // section F scores, and the background test desktop cannot hold a
    // hover long enough to have created a control first (T233).
    log.debug("tab tooltip reset had_control={}", .{self.tab_tip_hwnd != null});
    const tip = self.tab_tip_hwnd orelse return;
    self.tab_tip_hwnd = null;
    _ = w32.DestroyWindow(tip);
}

/// Hide the tooltip and cancel any pending show. Safe to call from any
/// state — "no tooltip and none scheduled" is the postcondition.
pub fn tabTipHide(self: *Window) void {
    if (self.hwnd) |h| _ = w32.KillTimer(h, TAB_TIP_TIMER_ID);
    self.tip_subject = .none;
    if (!self.tab_tip_shown) return;
    self.tab_tip_shown = false;
    const tip = self.tab_tip_hwnd orelse return;
    var ti = self.tabTipToolInfo();
    _ = w32.SendMessageW(tip, w32.TTM_TRACKACTIVATE, 0, @bitCast(@intFromPtr(&ti)));
}

/// The pointer moved onto a different tab (or off the tabs): hide the tip,
/// and arm a fresh delay when a tab is under the pointer. Also the debug
/// oracle for `test\win32\tab-tooltip.ps1`: the derived text is logged at
/// hover time, because the background test desktop cannot HOLD a hover
/// across the show delay — TrackMouseEvent watches the real cursor and
/// WM_MOUSELEAVE lands within a frame there (T233), so the TRIGGER is read
/// from this line while the timing stays unobserved.
pub fn tabTipOnHoverChange(self: *Window, new_hover: isize) void {
    // Leaving the tabs for empty strip only drops a TAB tip; a pill tip
    // belongs to the caption band's own hover and leave (T1417).
    if (new_hover < 0) return self.tipHideFor(.tab);
    self.tabTipHide();
    const hwnd = self.hwnd orelse return;
    self.tip_subject = .tab;
    _ = w32.SetTimer(hwnd, TAB_TIP_TIMER_ID, w32.GetDoubleClickTime(), null);
    var buf: [tab_tooltip.max_tip_len + 8]u8 = undefined;
    if (self.tabTipTextFor(@intCast(new_hover), &buf)) |txt| {
        // The oracle stays ONE line: a two-line tip (T556) logs its newline
        // as the literal `\n`, because `tab-tooltip.ps1` greps this line and
        // a real newline would split the evidence across two.
        var esc: [2 * (tab_tooltip.max_tip_len + 8)]u8 = undefined;
        var n: usize = 0;
        for (txt) |c| {
            if (c == '\n') {
                esc[n] = '\\';
                esc[n + 1] = 'n';
                n += 2;
            } else {
                esc[n] = c;
                n += 1;
            }
        }
        log.debug("tab tooltip tab={d} text={s}", .{ new_hover, esc[0..n] });
    } else {
        log.debug("tab tooltip tab={d} text=<none>", .{new_hover});
    }
}

/// The show delay elapsed with the pointer still on a tab: place the tip
/// just below the strip at the tab's left edge and activate it.
pub fn tabTipTimerFire(self: *Window) void {
    const hwnd = self.hwnd orelse return;
    _ = w32.KillTimer(hwnd, TAB_TIP_TIMER_ID);
    switch (self.tip_subject) {
        .none => return,
        .pill => return self.pillTipShow(),
        .button => return self.buttonTipShow(),
        .tab => {},
    }
    if (self.hover_tab < 0) return;
    const idx: usize = @intCast(self.hover_tab);
    if (idx >= self.tab_count) return;

    var buf: [tab_tooltip.max_tip_len + 8]u8 = undefined;
    const text = self.tabTipTextFor(idx, &buf) orelse return;
    // The control before the text (T1417): creating it empties the buffer its
    // tool points at, which blanked the first tip after every (re)creation —
    // the first hover of a window's life, and the first after a theme reset.
    const tip = self.tabTipEnsure() orelse return;
    const len16 = std.unicode.utf8ToUtf16Le(
        self.tab_tip_text[0 .. self.tab_tip_text.len - 1],
        text,
    ) catch return;
    self.tab_tip_text[len16] = 0;
    var ti = self.tabTipToolInfo();
    _ = w32.SendMessageW(tip, w32.TTM_UPDATETIPTEXTW, 0, @bitCast(@intFromPtr(&ti)));

    // Just below the strip at the hovered tab's left edge — the reading
    // position for a label about that tab — with the design system's 4 DIP
    // clearance off the strip's painted bottom edge.
    const gap: i32 = @intFromFloat(@round(4.0 * self.scale));
    var pt = w32.POINT{
        .x = self.tab_rects[idx].left,
        .y = self.tabBarHeight() + gap,
    };
    _ = w32.ClientToScreen(hwnd, &pt);
    trackTipAt(tip, pt.x, pt.y);
    _ = w32.SendMessageW(tip, w32.TTM_TRACKACTIVATE, 1, @bitCast(@intFromPtr(&ti)));
    self.tab_tip_shown = true;
    log.debug("tab tooltip shown tab={d}", .{idx});
}

/// Hide the tooltip only when `subject` is what it is about (T1417). The strip
/// and the caption band report their leaves independently, and a leave from
/// the region the pointer just LEFT must not cancel the tip the region it
/// entered has armed.
pub fn tipHideFor(self: *Window, subject: TipSubject) void {
    if (self.tip_subject != subject) return;
    self.tabTipHide();
}

// --- The connection pill's tooltip (T1417) ---------------------------------
//
// Hovering a remote window's connection pill says what it is: which machine,
// and while the link is down, what the ladder is doing about it. The text is
// `remote_pill.tooltip` — pure and none-lane tested — and the control is the
// strip's (`tabTipEnsure`): one tooltip per window, so one theme reset path.
// The band's hover arrives as WM_NCMOUSEMOVE (its pixels are client, its mouse
// messages are not), so the trigger is `handleNcMouseMove` and the anchor is
// the pill's laid-out rect rather than a pointer position.

/// The pill tooltip's text, written into `out`.
pub fn pillTipText(self: *const Window, out: []u8) []const u8 {
    return remote_pill.tooltip(out, self.reconnect.ladder, self.machineDisplayName());
}

/// The caption hover moved to `hovered`: arm the shared delay when it landed
/// on the pill, drop a pill tip when it left it. Also the debug oracle for
/// `test\win32\remote-pill.ps1` section 6, for the reason `tabTipOnHoverChange`
/// logs its own: the background test desktop cannot hold a hover across the
/// show delay.
pub fn pillTipOnHoverChange(self: *Window, hovered: ?caption_layout.Button) void {
    if (hovered != .pill or !self.hasRemotePill()) return self.tipHideFor(.pill);
    self.tabTipHide();
    const hwnd = self.hwnd orelse return;
    self.tip_subject = .pill;
    _ = w32.SetTimer(hwnd, TAB_TIP_TIMER_ID, w32.GetDoubleClickTime(), null);
    var buf: [tab_tooltip.max_tip_len]u8 = undefined;
    log.debug("pill tooltip text={s}", .{self.pillTipText(&buf)});
}

/// Copy the pill's current tooltip text into the control's buffer. False when
/// it does not fit, which `remote_pill`'s caps make unreachable in practice.
pub fn pillTipLoadText(self: *Window) bool {
    var buf: [tab_tooltip.max_tip_len]u8 = undefined;
    const text = self.pillTipText(&buf);
    if (text.len >= self.tab_tip_text.len) return false;
    const len16 = std.unicode.utf8ToUtf16Le(
        self.tab_tip_text[0 .. self.tab_tip_text.len - 1],
        text,
    ) catch return false;
    self.tab_tip_text[len16] = 0;
    return true;
}

/// The delay elapsed with the pointer still on the pill: show the tip just
/// below the capsule, left-aligned to it, pulled back inside the window when
/// the capsule sits too near the right edge for the bubble to fit — which,
/// beside the caption buttons, is the usual case. Shown first and placed
/// second, as `KeyStateIndicator.tipShow` does: track mode positions by the
/// top-left corner, and only the control's own window rect, once it is up,
/// reports the size that is actually on screen.
pub fn pillTipShow(self: *Window) void {
    if (self.caption_hover != .pill or !self.hasRemotePill()) return;
    const hwnd = self.hwnd orelse return;
    const l = self.captionLayout() orelse return;
    if (l.pill.isEmpty()) return;

    // The control FIRST: creating it empties the text buffer its tool points
    // at, so text loaded before a first-ever show was wiped and the bubble
    // came up blank (T1417).
    const tip = self.tabTipEnsure() orelse return;
    if (!self.pillTipLoadText()) return;
    var ti = self.tabTipToolInfo();
    _ = w32.SendMessageW(tip, w32.TTM_UPDATETIPTEXTW, 0, @bitCast(@intFromPtr(&ti)));

    const gap: i32 = @intFromFloat(@round(4.0 * self.scale));
    var pt = w32.POINT{ .x = l.pill.left, .y = l.pill.bottom + gap };
    _ = w32.ClientToScreen(hwnd, &pt);
    var client: w32.RECT = undefined;
    var right_edge = w32.POINT{ .x = 0, .y = 0 };
    if (w32.GetClientRect(hwnd, &client) != 0) {
        right_edge.x = client.right;
        _ = w32.ClientToScreen(hwnd, &right_edge);
    }
    trackTipAt(tip, pt.x, pt.y);
    _ = w32.SendMessageW(tip, w32.TTM_TRACKACTIVATE, 1, @bitCast(@intFromPtr(&ti)));
    self.tab_tip_shown = true;

    var r: w32.RECT = undefined;
    var x = pt.x;
    var bw: i32 = 0;
    if (w32.GetWindowRect(tip, &r) != 0) bw = r.right - r.left;
    if (right_edge.x > 0 and x + bw > right_edge.x) {
        x = right_edge.x - bw;
        trackTipAt(tip, x, pt.y);
    }
    // The placement is logged because a hidden comctl32 tip reports a 0x0
    // window, and on the test desktop the hover's leave hides it at once.
    var buf: [tab_tooltip.max_tip_len]u8 = undefined;
    log.debug("pill tooltip shown x={d} y={d} w={d} text={s}", .{ x, pt.y, bw, self.pillTipText(&buf) });
}

/// The ladder moved while the pill's tip is up: re-read the text, so the
/// attempt count in the bubble is the one the pill is painting.
pub fn pillTipRefresh(self: *Window) void {
    if (self.tip_subject != .pill or !self.tab_tip_shown) return;
    if (!self.hasRemotePill()) return self.tabTipHide();
    const tip = self.tab_tip_hwnd orelse return;
    if (!self.pillTipLoadText()) return;
    var ti = self.tabTipToolInfo();
    _ = w32.SendMessageW(tip, w32.TTM_UPDATETIPTEXTW, 0, @bitCast(@intFromPtr(&ti)));
}

// --- The caption buttons' tooltips (T1733) ---------------------------------
//
// Windows' own caption buttons name themselves on hover; ours are custom-drawn,
// so they say nothing unless we say it. Same control, same delay timer and
// same hover source as the pill's (`handleNcMouseMove`); the text is
// `caption_layout.tooltip` — pure and none-lane tested — read at fire time so
// maximize says "Restore Down" exactly when its click would restore.

/// The tooltip text for the button under the pointer, or null when there is
/// none (nothing hovered, or the pill, which has its own).
pub fn buttonTipText(self: *const Window) ?[]const u8 {
    const b = self.caption_hover orelse return null;
    const hwnd = self.hwnd orelse return null;
    return caption_layout.tooltip(b, w32.IsZoomed(hwnd) != 0);
}

/// The caption hover moved to `hovered`: arm the shared delay when it landed on
/// a button that names itself, drop a button tip otherwise. Also the debug
/// oracle for `test\win32\caption-bar.ps1`'s tooltip section, for the reason
/// `tabTipOnHoverChange` logs its own.
pub fn buttonTipOnHoverChange(self: *Window, hovered: ?caption_layout.Button) void {
    const b = hovered orelse return self.tipHideFor(.button);
    const hwnd = self.hwnd orelse return;
    const text = caption_layout.tooltip(b, w32.IsZoomed(hwnd) != 0) orelse
        return self.tipHideFor(.button);
    self.tabTipHide();
    self.tip_subject = .button;
    _ = w32.SetTimer(hwnd, TAB_TIP_TIMER_ID, w32.GetDoubleClickTime(), null);
    log.debug("caption tooltip button={s} text={s}", .{ @tagName(b), text });
}

/// The delay elapsed with the pointer still on a button: show its name just
/// below it, left-aligned, pulled back inside the window when it would run off
/// the right edge — which, for close in the corner, it always would. Shown
/// first and placed second, for the reason `pillTipShow` gives.
pub fn buttonTipShow(self: *Window) void {
    const b = self.caption_hover orelse return;
    const text = self.buttonTipText() orelse return;
    const hwnd = self.hwnd orelse return;
    const l = self.captionLayout() orelse return;
    const anchor: caption_layout.Rect = switch (b) {
        .overflow => l.overflow,
        .minimize => l.minimize,
        .maximize => l.maximize,
        .close => l.close,
        .pill => return,
    };

    // The control FIRST: creating it empties the buffer its tool points at.
    const tip = self.tabTipEnsure() orelse return;
    if (text.len >= self.tab_tip_text.len) return;
    const len16 = std.unicode.utf8ToUtf16Le(
        self.tab_tip_text[0 .. self.tab_tip_text.len - 1],
        text,
    ) catch return;
    self.tab_tip_text[len16] = 0;
    var ti = self.tabTipToolInfo();
    _ = w32.SendMessageW(tip, w32.TTM_UPDATETIPTEXTW, 0, @bitCast(@intFromPtr(&ti)));

    const gap: i32 = @intFromFloat(@round(4.0 * self.scale));
    var pt = w32.POINT{ .x = anchor.left, .y = anchor.bottom + gap };
    _ = w32.ClientToScreen(hwnd, &pt);
    var client: w32.RECT = undefined;
    var right_edge = w32.POINT{ .x = 0, .y = 0 };
    if (w32.GetClientRect(hwnd, &client) != 0) {
        right_edge.x = client.right;
        _ = w32.ClientToScreen(hwnd, &right_edge);
    }
    trackTipAt(tip, pt.x, pt.y);
    _ = w32.SendMessageW(tip, w32.TTM_TRACKACTIVATE, 1, @bitCast(@intFromPtr(&ti)));
    self.tab_tip_shown = true;

    var r: w32.RECT = undefined;
    var x = pt.x;
    var bw: i32 = 0;
    if (w32.GetWindowRect(tip, &r) != 0) bw = r.right - r.left;
    if (right_edge.x > 0 and x + bw > right_edge.x) {
        x = right_edge.x - bw;
        trackTipAt(tip, x, pt.y);
    }
    log.debug("caption tooltip shown button={s} x={d} y={d} w={d} text={s}", .{ @tagName(b), x, pt.y, bw, text });
}

/// `TTM_TRACKPOSITION` at a screen point, packed the way the message wants it.
pub fn trackTipAt(tip: w32.HWND, x: i32, y: i32) void {
    const pos: isize = @bitCast(@as(usize, @as(u16, @bitCast(@as(i16, @truncate(x))))) |
        (@as(usize, @as(u16, @bitCast(@as(i16, @truncate(y))))) << 16));
    _ = w32.SendMessageW(tip, w32.TTM_TRACKPOSITION, 0, pos);
}

/// Rename edit control child ID.
pub const RENAME_EDIT_ID: u16 = 300;

/// Open the "Change Window Title" dialog (ctrl+shift+r /
/// prompt_window_title). The title set here pins the titlebar for the
/// whole window until cleared with an empty commit (T50 dialog, T92
/// semantics). The inline tab-rename Edit remains the double-click
/// affordance on visible tabs.
pub fn promptRenameWindow(self: *Window) void {
    RenameDialog.open(self, .window, null);
}

/// Open the "Change Tab Title" dialog for the tab containing `surface`
/// (prompt_tab_title, T92). Commits via setTabTitlePin.
pub fn promptTabTitle(self: *Window, surface: *Surface) void {
    RenameDialog.open(self, .tab, surface);
}

/// Open the "Change Pane Title" dialog for `surface`
/// (prompt_surface_title, T92). Commits via Surface.setUserTitle.
pub fn promptPaneTitle(self: *Window, surface: *Surface) void {
    RenameDialog.open(self, .pane, surface);
}

/// Open the "New Remote Window" machine chooser (ctrl+shift+n / palette).
pub fn openMachineChooser(self: *Window) void {
    MachineChooser.open(self);
}

/// Start inline editing of a tab title. Creates a small Edit control
/// overlay on the tab and pre-fills it with the current title.
pub fn startTabRename(self: *Window, tab_idx: usize) void {
    // Cancel any existing rename
    self.cancelTabRename();

    const hwnd = self.hwnd orelse return;

    // With the tab bar hidden (e.g. a single tab under the default
    // window-show-tab-bar = auto) there is no tab rect to anchor to —
    // tab_rects is zeroed/stale and the editor would be created invisible
    // while still stealing keyboard focus (an un-dismissable "mystery
    // box"). Anchor a visible strip at the top of the client area instead.
    // A tab that did not fit in the strip (T202) also has no rect, and takes
    // the same fallback as a hidden bar for the same reason.
    const has_rect = self.tab_bar_visible and
        self.tab_rects[tab_idx].right > self.tab_rects[tab_idx].left;
    // Strip rects are strip-local (their top at 0); the Edit is a child of the
    // window, so it wants CLIENT coordinates — hence `tabBarTop()` (T254).
    // Without it the editor would open UNDER the caption band, over the first
    // row of the terminal.
    const strip_top = self.tabBarTop();
    const rect: w32.RECT = if (has_rect) blk: {
        const r = self.tab_rects[tab_idx];
        break :blk .{
            .left = r.left,
            .top = r.top + strip_top,
            .right = r.right,
            .bottom = r.bottom + strip_top,
        };
    } else blk: {
        var client: w32.RECT = undefined;
        if (w32.GetClientRect(hwnd, &client) == 0) return;
        const h: i32 = @intFromFloat(@round(32.0 * self.scale));
        const max_w: i32 = @intFromFloat(@round(400.0 * self.scale));
        const w: i32 = @min(client.right - client.left - 8, max_w);
        if (w <= 8) return;
        break :blk .{
            .left = 4,
            .top = strip_top + 4,
            .right = 4 + w,
            .bottom = strip_top + 4 + h,
        };
    };

    // tab_titles stores only `tab_title_lens` valid u16s; the rest is
    // uninitialized. CreateWindowExW reads a NUL-terminated wide string,
    // so a NUL-terminated copy avoids the Edit displaying garbage past
    // the real title.
    var title_buf: [257]u16 = undefined;
    const tlen = self.tab_title_lens[tab_idx];
    @memcpy(title_buf[0..tlen], self.tab_titles[tab_idx][0..tlen]);
    title_buf[tlen] = 0;

    // Create an Edit control overlaid on the tab
    const edit = w32.CreateWindowExW(
        0,
        std.unicode.utf8ToUtf16LeStringLiteral("EDIT"),
        @ptrCast(&title_buf),
        w32.WS_CHILD | w32.WS_VISIBLE_STYLE | w32.ES_AUTOHSCROLL | w32.WS_BORDER,
        rect.left + 2,
        rect.top + 2,
        rect.right - rect.left - 4,
        rect.bottom - rect.top - 4,
        hwnd,
        @ptrFromInt(@as(usize, RENAME_EDIT_ID)),
        self.app.hinstance,
        null,
    ) orelse return;

    // A GDI child of a per-pixel-alpha window (T1787).
    if (self.gdiChildrenLayered()) composeOpaqueLayer(edit, "tab rename box");

    // The box takes the same side as the tab strip it sits on (T1374) - it was
    // pinned dark, with a DWM dark-mode attribute that does nothing on a child.
    const rename_bg = self.app.config.background;
    system_colors.applyControlThemeDark(edit, chrome_theme.isDark(
        self.app.config.@"window-theme",
        .{ .r = rename_bg.r, .g = rename_bg.g, .b = rename_bg.b },
        systemUsesLightTheme(),
    ));

    // Set font — stored for cleanup
    // The ramp's body - the size of the tab title it stands in for
    // (`title_font.em`), so the text does not shrink as the box opens (T2885).
    const rename_ramp = type_ramp.body(self.scale);
    self.rename_font = w32.CreateFontW(
        -rename_ramp.height,
        0,
        0,
        0,
        rename_ramp.weight,
        0,
        0,
        0,
        0,
        0,
        0,
        0,
        0,
        std.unicode.utf8ToUtf16LeStringLiteral("Segoe UI"),
    );
    if (self.rename_font) |f| {
        _ = w32.SendMessageW(edit, w32.WM_SETFONT, @intFromPtr(f), 1);
    }

    // Select all text
    _ = w32.SendMessageW(edit, 0x00B1, 0, -1); // EM_SETSEL(0, -1)

    _ = w32.SetFocus(edit);
    self.rename_edit = edit;
    self.rename_tab = tab_idx;
}

/// Apply the edit text as the new tab title and destroy the edit control.
pub fn finishTabRename(self: *Window) void {
    const edit = self.rename_edit orelse return;
    const tab_idx = self.rename_tab;

    // Read the edit control text
    var wbuf: [256]u16 = undefined;
    const wlen: usize = @intCast(w32.GetWindowTextW(edit, &wbuf, 256));
    if (wlen > 0) {
        // T92: a user rename pins the tab title against pane-driven
        // updates until cleared with an empty rename.
        const len: u16 = @intCast(@min(wlen, 255));
        @memcpy(self.tab_titles[tab_idx][0..len], wbuf[0..len]);
        self.tab_title_lens[tab_idx] = len;
        self.tab_title_pinned[tab_idx] = true;
        if (tab_idx == self.active_tab) self.updateWindowTitle();
    } else {
        // Empty clears the pin and restores the pane-driven title (T92).
        self.tab_title_pinned[tab_idx] = false;
        self.refreshTabTitle(tab_idx);
        if (tab_idx == self.active_tab) self.updateWindowTitle();
    }
    self.app.markLayoutDirty(); // T89f: inline tab rename → re-persist

    // Clear our state BEFORE DestroyWindow: the Edit synchronously emits
    // EN_KILLFOCUS as it's torn down, which re-enters this function via
    // the WM_COMMAND handler. The early `orelse return` then makes that
    // re-entrant call a no-op.
    self.rename_edit = null;
    _ = w32.DestroyWindow(edit);
    if (self.rename_font) |f| {
        _ = w32.DeleteObject(f);
        self.rename_font = null;
    }
    self.invalidateTabBar();

    // Return focus to the active surface
    if (self.getActiveSurface()) |s| {
        if (s.hwnd) |h| App.deferSetFocus(h); // T48: defer out of WndProc
    }
}

/// Cancel inline rename without applying changes.
pub fn cancelTabRename(self: *Window) void {
    if (self.rename_edit) |edit| {
        // Same re-entry concern as finishTabRename: null before destroy.
        self.rename_edit = null;
        _ = w32.DestroyWindow(edit);
        if (self.rename_font) |f| {
            _ = w32.DeleteObject(f);
            self.rename_font = null;
        }
        if (self.getActiveSurface()) |s| {
            if (s.hwnd) |h| App.deferSetFocus(h); // T48: defer out of WndProc
        }
    }
}
