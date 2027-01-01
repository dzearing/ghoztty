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
const pane_layer_fade = @import("pane_layer_fade.zig");
const handoff_veil = @import("handoff_veil.zig");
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
const strip_close = @import("strip_close.zig");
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
const window_tips_rename = @import("window_tips_rename.zig");
const window_close = @import("window_close.zig");
const window_broadcast = @import("window_broadcast.zig");

const BUSY_LIGHT_TIMER_ID = Window.BUSY_LIGHT_TIMER_ID;
const COMP_DRAG_TIMER_ID = Window.COMP_DRAG_TIMER_ID;
const DESK_FADE_TIMER_ID = Window.DESK_FADE_TIMER_ID;
const DRAG_CURSOR_PROP = Window.DRAG_CURSOR_PROP;
const DRAG_QUIET_TIMER_ID = Window.DRAG_QUIET_TIMER_ID;
const FOCUS_GLOW_TIMER_ID = Window.FOCUS_GLOW_TIMER_ID;
const FULLSCREEN_POLL_TIMER_ID = Window.FULLSCREEN_POLL_TIMER_ID;
const HEADER_SLOT_TIMER_ID = Window.HEADER_SLOT_TIMER_ID;
const HELD_TITLE_TIMER_ID = Window.HELD_TITLE_TIMER_ID;
const HERO_ANIM_TIMER_ID = Window.HERO_ANIM_TIMER_ID;
const HERO_SNAP_TIMER_ID = Window.HERO_SNAP_TIMER_ID;
const PARKED_RELAYOUT_TIMER_ID = Window.PARKED_RELAYOUT_TIMER_ID;
const RENAME_EDIT_ID = Window.RENAME_EDIT_ID;
const RESIZE_OVERLAY_TIMER_ID = Window.RESIZE_OVERLAY_TIMER_ID;
const RESIZE_TRACE_FLUSH_TIMER_ID = Window.RESIZE_TRACE_FLUSH_TIMER_ID;
const SIDEBAR_SYNC_TIMER_ID = Window.SIDEBAR_SYNC_TIMER_ID;
const SIZE_BURST_TIMER_ID = Window.SIZE_BURST_TIMER_ID;
const STACK_SLIDE_TIMER_ID = Window.STACK_SLIDE_TIMER_ID;
const TAB_DWELL_TIMER_ID = Window.TAB_DWELL_TIMER_ID;
const TAB_TIP_TIMER_ID = Window.TAB_TIP_TIMER_ID;
const WM_APP_HERO_SNAP = Window.WM_APP_HERO_SNAP;
const WM_APP_OPEN_MENU = Window.WM_APP_OPEN_MENU;
const WM_APP_SHIFT_CLOSE = Window.WM_APP_SHIFT_CLOSE;
const WM_APP_STRIP_INVOKE = Window.WM_APP_STRIP_INVOKE;
const window_stack_sweep = @import("window_stack_sweep.zig");
const WM_APP_TEST_DPICHANGED = Window.WM_APP_TEST_DPICHANGED;
const WM_APP_TEST_FULLSCREEN_POINTER = Window.WM_APP_TEST_FULLSCREEN_POINTER;
const applyChromeTheme = Window.applyChromeTheme;
const captionButtonFor = Window.captionButtonFor;
const log = Window.log;
const resizeTrace = Window.resizeTrace;
const resizeTraceMsg = Window.resizeTraceMsg;
const resizeTraceOn = Window.resizeTraceOn;
const systemUsesLightTheme = Window.systemUsesLightTheme;
const testSuggestedSize = Window.testSuggestedSize;

/// Navigate to a tab by GotoTab target (previous, next, last, or index).








/// Window procedure for top-level container HWNDs (GhosttyWindow class).
/// GWLP_USERDATA stores a *Window pointer.
pub fn windowWndProc(
    hwnd: w32.HWND,
    msg: u32,
    wparam: usize,
    lparam: isize,
) callconv(.winapi) isize {
    const userdata = w32.GetWindowLongPtrW(hwnd, w32.GWLP_USERDATA);
    const window: *Window = if (userdata != 0)
        @ptrFromInt(@as(usize, @bitCast(userdata)))
    else
        return w32.DefWindowProcW(hwnd, msg, wparam, lparam);

    // Once the last tab is closed and WM_CLOSE has been posted, drop any
    // input messages still queued for this window. They could otherwise
    // mutate state (allocate, capture mouse, start drags) on a window
    // about to be destroyed. WM_CLOSE/WM_DESTROY/paint/size still flow
    // through so close itself can complete cleanly.
    if (window.closing) switch (msg) {
        w32.WM_LBUTTONDOWN,
        w32.WM_LBUTTONUP,
        w32.WM_LBUTTONDBLCLK,
        w32.WM_RBUTTONUP,
        w32.WM_MBUTTONDOWN,
        w32.WM_MOUSEMOVE,
        w32.WM_MOUSELEAVE,
        w32.WM_MOUSEWHEEL,
        w32.WM_MOUSEHWHEEL,
        w32.WM_KEYDOWN,
        w32.WM_KEYUP,
        w32.WM_SYSKEYDOWN,
        w32.WM_SYSKEYUP,
        w32.WM_CHAR,
        w32.WM_SETFOCUS,
        w32.WM_SETCURSOR,
        => return w32.DefWindowProcW(hwnd, msg, wparam, lparam),
        else => {},
    };

    if (resizeTraceOn()) resizeTraceMsg(hwnd, msg);

    switch (msg) {
        // --- Custom caption bar (T254) ---------------------------------
        //
        // WM_NCCALCSIZE runs before GWLP_USERDATA is set on the very first
        // messages of a window's life; the `window` lookup above already
        // sends those to DefWindowProc, which is the correct stock behavior
        // for a frame we have not configured yet. The SWP_FRAMECHANGED in
        // `init` is what re-asks once we are ready.
        w32.WM_NCCALCSIZE => {
            if (wparam != 0) resizeTrace("nccalc", hwnd);
            if (window.handleNcCalcSize(wparam, lparam)) |r| return r;
            return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        w32.WM_NCHITTEST => {
            if (window.handleCaptionHitTest(lparam)) |r| return r;
            return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        w32.WM_NCMOUSEMOVE => {
            window.handleNcMouseMove(wparam);
            return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        w32.WM_NCMOUSELEAVE => {
            window.handleNcMouseLeave();
            return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        w32.WM_NCLBUTTONDOWN => {
            if (window.handleNcLButtonDown(wparam)) return 0;
            return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        w32.WM_NCLBUTTONUP => {
            if (window.handleNcLButtonUp(wparam)) return 0;
            return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        w32.WM_NCLBUTTONDBLCLK => {
            // A double-click on a caption BUTTON is two clicks, not a
            // maximize: Windows sends DOWN, UP, DBLCLK, UP for the pair, and
            // letting DefWindowProc see the DBLCLK over our close button
            // would maximize the window out from under the second click.
            if (captionButtonFor(wparam)) |btn| {
                if (window.customCaption()) {
                    // The "…" is HTSYSMENU, and DefWindowProc's meaning for a
                    // double-click there is SC_CLOSE — the app-icon idiom.
                    // Swallowed outright rather than re-opened: the first
                    // press already opened the menu (and blocked), so this
                    // message only ever arrives out of that order.
                    if (btn != .overflow) _ = window.handleNcLButtonDown(wparam);
                    return 0;
                }
            }
            return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
        },

        // The window's OWN keyboard (T746). Focus sits here whenever no child
        // has taken it — after a control the app created is destroyed, and on
        // the first messages of a window's life. `window_chord` is the one
        // definition of a chord that has no binding action to be looked up
        // from; everything else still belongs to whichever child has focus,
        // so anything that is not a window chord falls straight through.
        w32.WM_KEYDOWN => {
            // First press only — bit 30 of lparam is the previous key state,
            // set on autorepeat (the same rule Surface.handleKeyEvent uses).
            if ((lparam & (1 << 30)) == 0) {
                const vk: u16 = @intCast(wparam & 0xFFFF);
                if (window_chord.classify(vk, Surface.getModifiers(), window.chordState())) |chord| switch (chord) {
                    .new_remote_window => {
                        log.info("machine chooser: opening via ctrl+shift+n (window focus)", .{});
                        window.openMachineChooser();
                        return 0;
                    },
                    .leave_rearrange_mode => {
                        _ = window.leaveRearrangeMode();
                        return 0;
                    },
                };
            }
            return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
        },

        remote_session.WM_WTSSESSION_CHANGE => {
            // Windows sends the real one to the app's message window, which
            // registered for it (T1951). One that reaches a top-level window
            // was posted by an acceptance script driving the test seam - the
            // message window is not findable from another desktop - so hand
            // it to the same handler.
            window.app.onSessionChange(wparam);
            return 0;
        },

        w32.WM_SETTINGCHANGE => {
            // An OS light/dark flip arrives here (a WM_SETTINGCHANGE
            // broadcast reaches TOP-LEVEL windows only — never the child
            // surface procs). Re-report the scheme to every pane so OSC
            // 10/11 queries and `light:`/`dark:` conditional config react
            // live (T26), and re-apply the DWM chrome theme for
            // `window-theme = system`. The core no-ops when the scheme is
            // unchanged, so reacting to every setting change is safe.
            //
            // Drop the cached light/dark answer (and the accent) FIRST: every
            // read below - the scheme report, the DWM caption, the menu theme -
            // must see the flip this broadcast may carry, and since T2993 they
            // read a cache rather than the registry.
            system_colors.invalidate();
            window.reportColorScheme();
            // The scrollbar mode is a setting too, and a child terminal never
            // hears the broadcast (T1579).
            const panes = window.forwardToPanes(.setting_changed, null);
            log.debug("window setting change forwarded panes={}", .{panes});
            applyChromeTheme(
                hwnd,
                window.app.config.@"window-theme",
                window.app.config.background,
            );
            // Flush the USER menu theme cache so context menus track the
            // flip too (`system` runs in allow-dark mode — the mode value
            // is unchanged, but menus already created cached the old
            // palette) (T79).
            DarkMode.apply(
                window.app.config.@"window-theme",
                window.app.config.background,
                systemUsesLightTheme(),
            );
            // The client-painted chrome derives from the same light/dark
            // signal (`chrome_theme.chromeBase` under `window-theme = system`),
            // and a personalization change can carry the accent with it — so
            // drop the cached accent and repaint rather than waiting for the
            // next thing that happens to invalidate the row (T305). The whole
            // window and its children, not just the chrome row: the accent also
            // paints the hero carousel band and the viewer's own child HWNDs,
            // and neither of those ever sees this message (T307).
            if (system_colors.isColorSettingChange(lparam)) {
                system_colors.repaintForColorChange(hwnd);
                // The tab tooltip's dark theme was applied at creation; an
                // OS apps-theme flip lands here, so drop the control and
                // let the next show recreate it with the fresh answer
                // (T557).
                window.tabTipReset();
            } else {
                // Not a color broadcast — the work above is cheap and safe to
                // run on any setting change, but a whole-window redraw is not.
                system_colors.invalidate();
                window.invalidateChrome();
            }
            return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        w32.WM_DPICHANGED => {
            // The window crossed onto a monitor with a different scale. Only
            // the top-level window is told; every pane hears it from here
            // (T1579). lparam is the size Windows suggests at the new DPI; a
            // zero one (never sent by the OS) keeps the current size.
            const dpi = window_broadcast.dpiFromWparam(wparam) orelse return 0;
            const suggested: ?*const w32.RECT = if (lparam == 0)
                null
            else
                @ptrFromInt(@as(usize, @bitCast(lparam)));
            window.handleDpiChanged(hwnd, dpi, suggested);
            return 0;
        },
        WM_APP_TEST_DPICHANGED => {
            if (comptime builtin.mode != .Debug) return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
            const dpi = window_broadcast.dpiFromWparam(wparam) orelse return 0;
            // lparam 0 keeps the size; otherwise it is the size Windows would
            // suggest, packed width | height << 16, at the window's current
            // origin (T1397) - a RECT pointer cannot cross a process.
            var rect: w32.RECT = undefined;
            const suggested: ?*const w32.RECT = if (testSuggestedSize(lparam)) |sz| blk: {
                if (w32.GetWindowRect(hwnd, &rect) == 0) break :blk null;
                rect.right = rect.left + sz.w;
                rect.bottom = rect.top + sz.h;
                break :blk &rect;
            } else null;
            window.handleDpiChanged(hwnd, dpi, suggested);
            return 0;
        },
        WM_APP_TEST_FULLSCREEN_POINTER => {
            if (comptime builtin.mode != .Debug) return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
            window.fullscreen_test_pointer = .{
                .x = @truncate(@as(isize, @bitCast(wparam))),
                .y = @truncate(lparam),
            };
            window.fullscreenPollTick();
            return 0;
        },
        w32.WM_DISPLAYCHANGE => {
            // A resolution change - a Remote Desktop client resized or
            // reconnected at a new size - leaves a full-screen window at the
            // OLD monitor size: part of the screen uncovered, or the window
            // hanging past the edge with nothing to grab. Re-cover the
            // monitor (T2011). A framed window is the OS's to re-fit.
            if (window.is_fullscreen) {
                log.info("fullscreen refit on display change", .{});
                window.fitFullscreenToMonitor();
                window.fullscreenPollTick();
            }
            return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        w32.WM_DWMCOLORIZATIONCOLORCHANGED => {
            // The accent itself changed. DWM hands the new color in wparam,
            // but as the COMPOSED colorization value (blended with the
            // afterglow and the opacity slider) — a different quantity from
            // the accent, and the reason `system_colors` reads the registry
            // instead. So this message is used only as the SIGNAL: drop the
            // cache, let the next paint read the authoritative value.
            system_colors.repaintForColorChange(hwnd);
            return 0;
        },
        w32.WM_GETOBJECT => {
            // Opt out of MSAA accessibility for OBJID_CLIENT on the
            // top-level window too. See the matching handler in
            // App.surfaceWndProc for the rationale: returning 0 here
            // prevents oleacc from creating an AccWrap proxy whose
            // later destruction can re-enter our WindowProc via
            // SetFocus and deadlock on a COM marshaling reply.
            if (lparam == w32.OBJID_CLIENT) return 0;
            // UI Automation's own question (T2122): answered with the
            // provider that describes the tucked strips. It is not the MSAA
            // client object above and builds no oleacc proxy.
            if (@as(i32, @truncate(lparam)) == strip_uia_provider.UiaRootObjectId) {
                if (window.strip_uia_root == null)
                    window.strip_uia_root = strip_uia_provider.Root.create(window.app.core_app.alloc, window, hwnd) catch null;
                if (window.strip_uia_root) |r| return r.lresult(wparam, lparam);
            }
            return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        WM_APP_STRIP_INVOKE => {
            window.invokeStripFromUia(@bitCast(lparam));
            return 0;
        },
        window_stack_sweep.WM_APP_STACK_SWEEP => {
            window_stack_sweep.apply(window);
            return 0;
        },
        strip_close.WM_APP_STRIP_CLOSE_INVOKE => {
            strip_close.invokeFromUia(window, @bitCast(lparam));
            return 0;
        },
        w32.WM_TIMER => {
            if (wparam == RESIZE_TRACE_FLUSH_TIMER_ID) {
                window.resizeTraceFlushTick(hwnd);
                return 0;
            }
            if (wparam == SIZE_BURST_TIMER_ID) {
                window.settleSizeBurst(hwnd);
                return 0;
            }
            if (wparam == PARKED_RELAYOUT_TIMER_ID) {
                _ = w32.KillTimer(hwnd, PARKED_RELAYOUT_TIMER_ID);
                window.app.layoutParkedWorkspaces("resize-settled");
                return 0;
            }
            if (wparam == window_pane_sidebar.PARKED_SIDEBAR_TIMER_ID) {
                _ = w32.KillTimer(hwnd, window_pane_sidebar.PARKED_SIDEBAR_TIMER_ID);
                window.app.layoutParkedWorkspaces("sidebar-column");
                return 0;
            }
            if (wparam == RESIZE_OVERLAY_TIMER_ID) {
                if (window.resize_overlay_hwnd) |h| _ = w32.ShowWindow(h, w32.SW_HIDE);
                _ = w32.KillTimer(hwnd, RESIZE_OVERLAY_TIMER_ID);
                return 0;
            }
            if (wparam == HERO_SNAP_TIMER_ID) {
                window.heroSnapTick();
                return 0;
            }
            if (wparam == SIDEBAR_SYNC_TIMER_ID) {
                window.sidebarSyncTimerFire();
                return 0;
            }
            if (wparam == HELD_TITLE_TIMER_ID) {
                window.landHeldTitle();
                return 0;
            }
            if (wparam == HERO_ANIM_TIMER_ID) {
                window.heroAnimTick();
                return 0;
            }
            if (wparam == TAB_TIP_TIMER_ID) {
                window.tabTipTimerFire();
                return 0;
            }
            if (wparam == TAB_DWELL_TIMER_ID) {
                window.onTabDwell();
                return 0;
            }
            if (wparam == FOCUS_GLOW_TIMER_ID) {
                window.focusGlowTick();
                return 0;
            }
            if (wparam == HEADER_SLOT_TIMER_ID) {
                window.headerSlotTick();
                return 0;
            }
            if (wparam == DESK_FADE_TIMER_ID) {
                window.deskFadeTick();
                return 0;
            }
            if (wparam == BUSY_LIGHT_TIMER_ID) {
                window.busyLightTick();
                return 0;
            }
            if (wparam == STACK_SLIDE_TIMER_ID) {
                window.stackSlideTick();
                return 0;
            }
            if (wparam == Window.ARRIVAL_FADE_TIMER_ID) {
                @import("pane_arrival_comp.zig").fadeOver(window);
                return 0;
            }
            if (wparam == DRAG_QUIET_TIMER_ID) {
                window.dragQuietTick();
                return 0;
            }
            if (wparam == COMP_DRAG_TIMER_ID) {
                window.compDragTimerTick();
                return 0;
            }
            if (wparam == FULLSCREEN_POLL_TIMER_ID) {
                window.fullscreenPollTick();
                return 0;
            }
            if (wparam == chrome_comp.IdleTrim.timer_id) {
                window.chromeIdleTrimTick(hwnd);
                return 0;
            }
            if (wparam == handoff_veil.timer_id) {
                handoff_veil.lift(window);
                return 0;
            }
            if (wparam == pane_layer_fade.timer_id) {
                // The switch's cross-fade is over (T4622): drop the leaving layer.
                if (window.chrome_host) |*h| pane_layer_fade.end(h, "done") else _ = w32.KillTimer(hwnd, wparam);
                return 0;
            }
            return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        WM_APP_HERO_SNAP => {
            window.heroOnSnapReady(wparam);
            return 0;
        },
        WM_APP_SHIFT_CLOSE => {
            // The ordinary SC_CLOSE, synchronously, so the WM_CLOSE it produces
            // is the one that consumes the flag (T1806).
            if (window.closing) return 0;
            window.skip_disconnect_prompt = true;
            _ = w32.SendMessageW(hwnd, w32.WM_SYSCOMMAND, w32.SC_CLOSE, 0);
            // `window` is freed once the close destroys the HWND; only touch it
            // when the window is still there (a close that never reached
            // WM_CLOSE), so a stray flag cannot outlive this message.
            if (w32.IsWindow(hwnd) != 0) window.skip_disconnect_prompt = false;
            return 0;
        },
        WM_APP_OPEN_MENU => {
            window.openMenuBar();
            return 0;
        },

        w32.WM_CTLCOLORSTATIC => {
            // Theming for the STATIC popups owned by this window (hovered-URL
            // link preview, resize overlay). Static controls send this to
            // their owner, i.e. here — not to surfaceWndProc.
            //
            // The colors used to be the literals `RGB(220,220,220)` on
            // `RGB(45,45,45)` — hardcoded dark, and worse, a background that
            // DISAGREED with the brush actually returned below (the terminal
            // background). On a light terminal the label was pale grey on the
            // light pane, i.e. invisible. Both now come from the surface the
            // control really sits on (T305).
            const hdc_static: w32.HDC = @ptrFromInt(wparam);
            const sbg = window.app.config.background;
            const surface: chrome_theme.Rgb = .{ .r = sbg.r, .g = sbg.g, .b = sbg.b };
            const fg = chrome_theme.textOn(surface);
            _ = w32.SetTextColor(hdc_static, w32.RGB(fg.r, fg.g, fg.b));
            _ = w32.SetBkColor(hdc_static, w32.RGB(surface.r, surface.g, surface.b));
            if (window.app.bg_brush) |brush| {
                return @bitCast(@intFromPtr(@as(*const anyopaque, @ptrCast(brush))));
            }
            return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
        },

        w32.WM_SIZE => {
            // Minimizing does not hide child surface HWNDs, so tell the core
            // to stop rendering the active tab while minimized. Return early:
            // the client rect is 0x0 while minimized, so re-laying-out would
            // both re-mark the surfaces visible (undoing the occlusion) and
            // collapse the grid, and the resize overlay would flash offscreen.
            if (wparam == w32.SIZE_MINIMIZED) {
                // Hidden at once, not at the next poll, so a layout pass
                // meanwhile (a +split into it) holds its panes (T2914).
                window.applyOcclusion(true);
                return 0;
            }
            // Out of minimized (or a first show): the visibility poll may be
            // parked with every window minimized (T2991) - re-arm it.
            window.app.armVisibilityPoll();
            // Re-ask only for a window held hidden - back from minimized, or
            // covered - never on the size steps of a window on view (T2982):
            // SIZE_RESTORED fires for every programmatic resize, and the
            // visible path re-showed the panes behind a zoom or in the stash
            // on each step, undoing their release (T3104).
            if ((wparam == w32.SIZE_RESTORED or wparam == w32.SIZE_MAXIMIZED) and window.occluded) {
                window.refreshOcclusion();
                // Back from minimized: a title held meanwhile lands now
                // (T2912), unless the poll still has the window covered.
                if (!window.occluded) window.landHeldTitle();
            }
            // DISCRETE (T4392), as the tab switch (T2738) and a DPI flip are:
            // a maximize, and the restore out of one, happen once on a click,
            // and every pane's next frame is a cold draw at a size it has not
            // had - on the far monitor, a far larger one. A motion tick's one
            // frame ran out on it with nothing else loading the box (27 ms of
            // 16, all four panes shown at their old size). Read before the
            // transition below clears `was_maximized`. A frame drag's steps
            // are SIZE_RESTORED of a window that was not maximized, so they
            // keep the motion budget.
            const discrete = wparam == w32.SIZE_MAXIMIZED or
                (wparam == w32.SIZE_RESTORED and window.was_maximized);
            const budget_was = window.frame_wait_budget_ms;
            if (discrete) window.frame_wait_budget_ms = drag_perf.discrete_wait_ms;
            defer window.frame_wait_budget_ms = budget_was;
            // T85: persist maximize/restore TRANSITIONS only —
            // SIZE_RESTORED also fires for every programmatic resize
            // (initial_size, reset_window_size), which must not write
            // the placement memory.
            if (wparam == w32.SIZE_MAXIMIZED and !window.was_maximized) {
                window.was_maximized = true;
                window.savePlacement(true);
            } else if (wparam == w32.SIZE_RESTORED and window.was_maximized) {
                window.was_maximized = false;
                window.savePlacement(false);
            }
            // The caption spans the full width and its maximize glyph flips
            // to "restore", so both a resize and a maximize/restore change
            // what it should be showing (T254). The whole chrome row: a resize
            // moves the merged seam, so the strip's half changes too (T3143).
            window.invalidateChrome();
            window.noteSizeStep(hwnd);
            resizeTrace("size-begin", hwnd);
            var st = if (window.edge_step != null) std.time.Timer.start() catch null else null;
            window.handleResize(switch (wparam) {
                w32.SIZE_MAXIMIZED => "maximized",
                w32.SIZE_RESTORED => "restored",
                else => "other",
            }, true);
            if (st) |*t| window.edgeStepEnd(t.read() / std.time.ns_per_us);
            resizeTrace("size-end", hwnd);
            // T4019 (film knob): the pages go one step ahead of the next grow.
            window.predictViewerPages(hwnd);
            // Single-window mode (T3193): every size step re-arms the settle
            // timer, so the parked workspaces are laid out once, at the size
            // the window comes to rest at - not on every drag tick.
            if (window.app.workspaces.count() > 1)
                _ = w32.SetTimer(hwnd, PARKED_RELAYOUT_TIMER_ID, workspace_host.resize_settle_ms, null);
            return 0;
        },
        w32.WM_MOVE => {
            // Top-level move: child surface HWNDs do NOT receive WM_MOVE
            // (their position relative to the parent is unchanged), but the
            // scrollbar is a screen-positioned popup that must follow its
            // owner. Reposition every surface's scrollbar across all tabs
            // so hidden tabs don't surface a stale position when activated.
            for (0..window.tab_count) |i| {
                var it = window.tab_trees[i].iterator();
                while (it.next()) |entry| {
                    const surface = entry.view.surface() orelse continue;
                    if (surface.scrollbar) |sb| _ = sb.repositionAndResize();
                }
            }
            // The dim overlays are screen-positioned popups too (T74).
            window.updateDimOverlays();
            return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        w32.WM_GETMINMAXINFO => {
            // Apply user-configured size limits if any. lparam points
            // to a MINMAXINFO the OS will consult for resize clamping.
            if (window.min_track_w > 0 or window.min_track_h > 0 or
                window.max_track_w > 0 or window.max_track_h > 0)
            {
                const mmi: *w32.MINMAXINFO = @ptrFromInt(@as(usize, @bitCast(lparam)));
                if (window.min_track_w > 0) mmi.ptMinTrackSize.x = window.min_track_w;
                if (window.min_track_h > 0) mmi.ptMinTrackSize.y = window.min_track_h;
                if (window.max_track_w > 0) mmi.ptMaxTrackSize.x = window.max_track_w;
                if (window.max_track_h > 0) mmi.ptMaxTrackSize.y = window.max_track_h;
                return 0;
            }
            // No limits → fall through to DefWindowProc.
            return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        w32.WM_WINDOWPOSCHANGING => {
            // DefWindowProc first: it clamps the new size to the min/max track
            // size, and the panes must be laid out for the size that lands.
            const wp: *const w32.WINDOWPOS = @ptrFromInt(@as(usize, @bitCast(lparam)));
            window.edgeStepBegin(wp);
            window.noteEdgeMotion(wp);
            const r = w32.DefWindowProcW(hwnd, msg, wparam, lparam);
            window.prelayoutForPos(wp);
            // T4154: a held grow keeps a latch out of the frame change.
            window.growLatchGuard(hwnd);
            return r;
        },
        w32.WM_WINDOWPOSCHANGED => {
            // The frame change has just happened (T3968): what the pre-layout
            // held goes up now, before DefWindowProc sends the `WM_SIZE` -
            // on a grow's opening steps, one compose later (T4229).
            window.openingHold(hwnd);
            window.releaseFrameHold(hwnd);
            return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        w32.WM_ENTERSIZEMOVE => {
            window.in_size_loop = true;
            window.grow_latch_steps = 0;
            if (window.tab_count > 0) {
                var it = window.tab_trees[window.active_tab].iterator();
                while (it.next()) |entry| {
                    if (entry.view.surface()) |s| s.in_live_resize = true;
                    if (entry.view.viewer()) |v| v.in_size_loop = true;
                }
            }
            // The desk paints on a canvas that holds still under the drag (T2577).
            // A size burst that was holding one hands it to the drag (T2986).
            _ = w32.KillTimer(hwnd, SIZE_BURST_TIMER_ID);
            _ = window.desk_burst.settle();
            window.pane_desk.liveResize(true);
            if (window.sidebar) |sb| {
                window.edge_stats.card_allocs0 = sb.card.allocs;
                window.edge_stats.card_paints0 = sb.card.paints;
            }
            return 0;
        },
        w32.WM_EXITSIZEMOVE => {
            window.in_size_loop = false;
            window.releaseFrameHold(hwnd);
            window.edgeDragEnded();
            // The release (T2623): every grid the edge held takes its size now,
            // once - nothing if the last rest already gave it.
            if (window.edge_sizing) {
                window.edge_sizing = false;
                window.syncDragHolds(false);
            }
            if (window.tab_count > 0) {
                var it = window.tab_trees[window.active_tab].iterator();
                while (it.next()) |entry| {
                    if (entry.view.surface()) |s| s.endLiveResize();
                    if (entry.view.viewer()) |v| v.settleMove();
                }
                // The tree panes' regions the drag left as they were (T2593),
                // and a held viewer's that no release cut (T2516).
                if (window.noredir or window.frame_region_owed) {
                    window.frame_region_owed = false;
                    window.cutCardRegions();
                }
            }
            // The drag's canvas goes, and the desk is laid out for the window
            // again on the next paint (T2577). A move never left the window's
            // own size, and has nothing to lay out again.
            window.dropDeskCanvas(hwnd);
            // The shadow layers the drag kept on the desk go back up (T4075).
            if (window.tree_shadows_held) {
                window.tree_shadows_held = false;
                const area = window.deskRect();
                _ = w32.InvalidateRect(hwnd, &area, 0);
            }
            // T85: the user finished an interactive resize/move — remember
            // the outer size. Drag-to-top ("aero snap" maximize) can zoom
            // the window before this arrives, so read the live state and
            // keep the WM_SIZE transition tracker in sync.
            const zoomed = w32.IsZoomed(hwnd) != 0;
            window.was_maximized = zoomed;
            window.savePlacement(zoomed);
            return 0;
        },
        w32.WM_CLOSE => {
            // Title-bar X / Alt+F4 / close_all_windows land here. Confirm
            // once for the whole window if any tab has a running process.
            // window.close() then marks every pane's session CLOSE (T89e).
            //
            // A Shift-click on the X (T1806) arrives with the flag up: it is
            // read and lowered first, so it can only ever apply to this close.
            const skip = window.skip_disconnect_prompt;
            window.skip_disconnect_prompt = false;
            if (!window.confirmCloseIfNeededOpts(skip)) return 0;
            window.close();
            return 0;
        },
        w32.WM_QUERYENDSESSION => {
            // Logoff / shutdown / reboot (T89e), and since T1204 an installer
            // asking us to close so it can replace our files: allow it (return
            // TRUE). This is an app-EXIT path, NOT a user window-close — we
            // deliberately do NOT mark sessions CLOSE here, so the local agent
            // keeps its pinned sessions + ring snapshots and they re-attach on
            // the next launch. (WM_QUERYENDSESSION never routes through
            // window.close.)
            return 1;
        },
        w32.WM_ENDSESSION => {
            // The session is ending; the process is about to die. Sessions
            // survive because the agent owns the PTYs and we sent no CLOSE.
            // Flush the layout manifest NOW (synchronously — there may be no
            // more message pump) so re-attach restores the window geometry
            // after the logoff/reboot (T89f).
            //
            // wParam FALSE means the session end was cancelled after we agreed
            // to it; nothing is ending, so there is nothing to flush and
            // certainly nothing to exit.
            if (wparam == 0) return 0;
            // The last write before the session ends, so the screens must be
            // current (T412) — this is what a post-reboot restore paints. And
            // it must be ON DISK before we return (T3106): the Restart Manager
            // branch below exits the process, and a logoff ends it from outside.
            window.app.flushSessionLayout();

            // T1686: a logoff or shutdown ends this process from outside once
            // we return, so this is the last moment it can say why.
            exit_reason.recordExit("session-end");

            // T1204: when this is the RESTART MANAGER closing us for an
            // installer, somebody is WAITING on this process to end — and an
            // app that says "yes I can close" and then keeps running is worse
            // than one that refuses, because the installer waits out its
            // timeout and falls back to files-in-use (or to demanding a
            // reboot) anyway. A logoff needs none of this: Windows terminates
            // us itself, and exiting early would only race the rest of the
            // shutdown, so this is deliberately narrowed to the RM case.
            if (restart_manager.isCloseAppRequest(@bitCast(lparam))) {
                log.info("restart manager asked us to close for an update; exiting", .{});
                // T1208: leave word for the relaunch, so the user is told why
                // their windows just blinked out and back.
                App.recordUpdateClose(window.app.core_app.alloc, .installer);
                exit_reason.recordExit("restart-manager");
                std.process.exit(0);
            }
            return 0;
        },
        w32.WM_DESTROY => {
            // The resize trace's ring goes out with the window (T2600).
            if (resize_trace.armed) {
                _ = w32.KillTimer(hwnd, RESIZE_TRACE_FLUSH_TIMER_ID);
                resize_trace.armed = false;
            }
            resize_trace.flush();
            // A property left on a destroyed window leaks its entry (T1536).
            _ = w32.RemovePropW(hwnd, DRAG_CURSOR_PROP);
            // A screen reader may hold the strips' provider long after this
            // (T2122): from here on it answers "element not available".
            if (window.strip_uia_root) |r| {
                window.strip_uia_root = null;
                r.detach();
            }
            _ = w32.SetWindowLongPtrW(hwnd, w32.GWLP_USERDATA, 0);
            window.onDestroy();
            return 0;
        },
        w32.WM_PAINT => {
            window.paintWindow();
            return 0;
        },
        // The same chrome, drawn into a DC somebody else owns — which is how
        // an acceptance script photographs this window without the photo
        // tearing (T835/T940).
        //
        // `Get-TestWindowPixels` captures through
        // `PrintWindow(PW_RENDERFULLCONTENT)` by default, and that asks DWM
        // for an ASYNCHRONOUS copy of the composited surface: three
        // back-to-back captures of one UNCHANGED window put the end of the
        // same row at 1062, 1283 and 1179 px while the app's own paint was
        // byte-identical every time. A whole P0 investigation went looking for
        // that in the layout code. `-Sync` is `PrintWindow` with no flags,
        // which is this message and nothing else, so the window draws the
        // frame itself before the call returns.
        //
        // A handler going missing here does not fail loudly in the app — it
        // quietly puts every pixel assertion over this window back onto a
        // capture that measures noise. The harness makes that visible from its
        // side: the capture bitmap is pre-filled with a sentinel colour, and
        // one that comes back entirely sentinel is a hard failure rather than
        // a blank frame handed to an assertion.
        w32.WM_PRINTCLIENT => {
            if (wparam == 0) return 0;
            // The caller's DC wants the desk's pixels, visual or not (T2509).
            window.desk_printing = true;
            defer window.desk_printing = false;
            window.paintChromeInto(@ptrFromInt(wparam));
            return 0;
        },
        w32.WM_COMMAND => {
            const notification: u16 = @intCast((wparam >> 16) & 0xFFFF);
            const control_id: u16 = @intCast(wparam & 0xFFFF);
            // Tab rename Edit lost focus — commit (standard Win32
            // convention, matches Explorer file rename and Edge tabs).
            // Esc still cancels via the message-loop intercept that
            // catches VK_ESCAPE before it reaches the Edit.
            if (control_id == RENAME_EDIT_ID and notification == w32.EN_KILLFOCUS) {
                window.finishTabRename();
                return 0;
            }
            return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        w32.WM_SETFOCUS => {
            // Forward keyboard focus to the active child surface.
            // Without this, keyboard input stays on the parent and
            // is never delivered to the terminal. Never into a strip of a
            // collapsed row (T2127, Mac `windowDidBecomeKey`): the pane on
            // show nearest it takes the caret instead.
            if (window.tab_count == 0) return 0;
            const tab = window.active_tab;
            const was = window.tab_active_pane[tab];
            const pane = window.caretPaneOnShow(tab);
            if (pane != was) {
                window.tab_active_pane[tab] = pane;
                log.info("activation moved the caret off a folded strip", .{});
            }
            if (pane.surface()) |s| {
                if (s.hwnd) |h| App.deferActivationFocus(h, hwnd); // T48: defer out of WndProc
            } else if (pane != was) {
                if (pane.hwnd()) |h| App.deferActivationFocus(h, hwnd);
            }
            return 0;
        },
        // Deliberately still "erased nothing" (T155). Painting the divider
        // bands from here was tried and REVERTED: it regressed
        // pane-banner.ps1 (the banner overlay is a layered window above this
        // area, and erase-time painting into the parent DC disturbs its
        // composite). It is also unnecessary — the panes and the band now
        // TILE the content area, so a moved band's old pixels are covered by
        // a child window and there is no parent-owned region left to hold a
        // stale line. The band itself is painted in WM_PAINT and after layout.
        w32.WM_ERASEBKGND => return 1,
        // A capture taken away mid-drag (Alt+Tab, a system modal, a menu) is
        // not a drop: there was no button-up, so the drag CANCELS rather than
        // committing wherever the pointer happened to be (T1531).
        w32.WM_CAPTURECHANGED => {
            if (window.rearrange_drag != null) window.endRearrangeDrag(false);
            // The sidebar's gutter drag ends where it stands (T2265).
            window.endSidebarEdgeDrag();
            // A grip drag keeps what it has folded so far (T2124): there is
            // no snapshot to cancel to that the user would recognise, and a
            // drag left armed would go on resizing with no button held.
            if (window.grip_drag != null) window.endGripDrag();
            // The divider drags the same way (T2130): the ratio already
            // follows the pointer live, so the drag ends where it stands.
            // Both end functions clear their flag before ReleaseCapture, so
            // the WM_CAPTURECHANGED that re-enters here is a no-op.
            if (window.hero_divider_drag) window.heroEndDividerDrag();
            if (window.dragging_split) window.endDividerDrag();
            return 0;
        },
        w32.WM_LBUTTONDOWN => {
            const x: i32 = @as(i16, @truncate(lparam & 0xFFFF));
            const y: i32 = @as(i16, @truncate((lparam >> 16) & 0xFFFF));
            // The gutter beside the pinned sidebar resizes it (T2265).
            if (window.onSidebarEdge(x, y)) {
                if (window.sidebar) |sb| {
                    sb.gutterDragBegin(hwnd, x, y);
                    window.refreshSidebarEdge();
                    return 0;
                }
            }
            if (window.heroHitDivider(x, y)) {
                window.heroStartDividerDrag(x);
                return 0;
            }
            if (window.hitTestDivider(x, y)) |hit| {
                window.startDividerDrag(hit.handle, hit.layout);
                return 0;
            }
            // A strip's close button (T4533) is the button's, before the
            // strip: it closes that pane in place, never brings it out or
            // starts a drag. May free the pane and the window: nothing after.
            if (strip_close.closeAt(window, x, y)) |view| {
                strip_close.press(window, view);
                return 0;
            }
            // A tucked pane's strip: a click brings it forward (T2109), a
            // press that travels picks the pane up (T2120).
            if (window.stackStripAt(x, y)) |view| {
                window.beginStripDrag(view, x, y);
                return 0;
            }
            // A stack grip drags (T2124). After the strips: a grip's band is
            // wider than its gutter, and where it reaches a strip the strip's
            // click is the one meant.
            if (window.hitTestStackGrip(x, y)) |hit| {
                window.startGripDrag(hit, x, y);
                return 0;
            }
            // A press inside a pane header belongs to the header (T1530) and
            // is CLAIMED here, so it can never fall through to the chrome
            // underneath. The drag (T1531) and the pop-out button (T1538) are
            // both arms on this one hit.
            if (window.hitTestRearrangeHeader(x, y)) |hit| {
                log.debug("pane header press part={s} style={?}", .{ @tagName(hit.part), window.headerStyle() });
                switch (hit.part) {
                    // T1538 landed the relocation this button asks for, so
                    // the press now does it rather than being swallowed.
                    // On the pane header (T4273) the button is the close.
                    // It may free the pane and the window: nothing after it.
                    .button => if (window.headerStyle() == .pane)
                        window.paneHeaderClose(hit.view)
                    else
                        window.popOutPane(hit.view),
                    // The banner's (i) (T4274): show or hide it.
                    .info => if (hit.view.surface()) |s| s.toggleBannerShown(),
                    // The ... (T4280): the pane's menu, under the button.
                    // Runs a command that may free the pane and the window:
                    // nothing after it.
                    .more => window.openPaneHeaderMenu(hit.view, null),
                    // Maximize/restore (T4540): hero mode on this pane, as
                    // the ... menu's Hero Mode does.
                    .max => window.paneHeaderToggleHero(hit.view),
                    // The whole band is the drag surface (T1531). The press
                    // only ARMS the drag — nothing moves and nothing is
                    // previewed until the pointer passes the threshold, so a
                    // click on a header stays a click.
                    // Hero mode changes no layout (T4542): the band focuses.
                    .drag => if (!rearrange_header.canDrag(window.paneHeaderInHero(), .drag)) window.paneHeaderFocus(hit.view) else {
                        window.beginRearrangeDrag(hit.view, x, y);
                        if (window.rearrange_drag) |*d| d.header = true;
                    },
                    // A tab (T4304, T4314): a drag source of its own - the
                    // press arms a drag of THAT pane, on show or behind it,
                    // and a press that never travels is a click on the tab,
                    // which brings it on show with the caret.
                    .tab => if (hit.tab) |t| if (!rearrange_header.canDrag(window.paneHeaderInHero(), .tab)) window.paneHeaderTabClicked(t) else {
                        window.beginRearrangeDrag(t, x, y);
                        if (window.rearrange_drag) |*d| {
                            d.header = true;
                            d.tab_press = true;
                        }
                    },
                    // A tab's close (T4304): closes that tab's pane as the
                    // header's close does. May free the pane and window.
                    .tab_close => if (hit.tab) |t| window.paneHeaderClose(t),
                    .none => {},
                }
                return 0;
            }
            if (window.inTabBar(y)) {
                // A click is an answer to "which tab" — the cwd tooltip
                // (T447) has nothing left to add.
                window.tabTipHide();
                window.handleTabBarClick(@truncate(x), @truncate(window.toStripY(y)));
            }
            return 0;
        },
        w32.WM_LBUTTONUP => {
            window.clearCaptionPress();
            if (window.rearrange_drag != null) {
                window.endRearrangeDrag(true);
                return 0;
            }
            if (window.sidebarEdgeDragging()) {
                // The release lands where the last move did.
                const x: i32 = @as(i16, @truncate(lparam & 0xFFFF));
                const y: i32 = @as(i16, @truncate((lparam >> 16) & 0xFFFF));
                if (window.sidebar) |sb| sb.gutterDragMove(hwnd, x, y);
                window.endSidebarEdgeDrag();
                return 0;
            }
            if (window.hero_divider_drag) {
                window.heroEndDividerDrag();
                return 0;
            }
            if (window.dragging_split) {
                window.endDividerDrag();
                return 0;
            }
            if (window.grip_drag != null) {
                window.endGripDrag();
                return 0;
            }
            if (window.drag_tab >= 0) {
                window.drag_tab = -1;
                window.drag_active = false;
                _ = w32.ReleaseCapture();
                return 0;
            }
            // Hero carousel: clicking a thumbnail selects it (the Mac
            // selects on mouse-up inside a tile).
            if (window.tab_count > 0 and window.tab_hero_active[window.active_tab]) {
                const x: i32 = @as(i16, @truncate(lparam & 0xFFFF));
                const y: i32 = @as(i16, @truncate((lparam >> 16) & 0xFFFF));
                if (HeroCarousel.hitTest(window, x, y)) |index| {
                    window.heroSelect(@intCast(index));
                    return 0;
                }
            }
            return 0;
        },
        w32.WM_LBUTTONDBLCLK => {
            const x: i32 = @as(i16, @truncate(lparam & 0xFFFF));
            const y: i32 = @as(i16, @truncate((lparam >> 16) & 0xFFFF));
            // Double-click the hero divider: reset the carousel ratio to
            // the configured share (the hero's counterpart of evening out a
            // tree divider's panes). T2590: that is `macos-hero-carousel-ratio`,
            // and the reset hands the tab back to it, so the next activation
            // re-seeds from config again as if the divider was never dragged.
            if (window.heroHitDivider(x, y)) {
                window.seedHeroCarousel(window.active_tab, false);
                window.tab_hero_resized[window.active_tab] = false;
                window.layoutSplits();
                if (window.hwnd) |h| _ = w32.InvalidateRect(h, null, 0);
                return 0;
            }
            // Double-click on tab bar starts inline rename
            if (window.inTabBar(y)) {
                for (0..window.tab_count) |i| {
                    const rect = window.tab_rects[i];
                    if (rect.right <= rect.left) continue;
                    if (x >= rect.left and x < rect.right) {
                        window.startTabRename(i);
                        return 0;
                    }
                }
                return 0;
            }
            // Double-click a tree divider: even out the panes across it - every
            // split laid out its way - and leave the other direction as set
            // (T2285, Mac 6362115c8). Setting just this split to 0.5 gave
            // three panes in a row 50/25/25.
            if (window.hitTestDivider(x, y)) |hit| {
                window.equalizeSplitsOnly(hit.layout);
                return 0;
            }
            // Double-click a grip between two stacked cards: even out the run
            // on show, folded blades keeping their strips (T2409, Mac
            // 7e2d0a9da `evenRun`). The second press arrives here, not at
            // WM_LBUTTONDOWN, so it never starts a grip drag.
            if (window.hitTestStackGrip(x, y)) |hit| {
                window.evenStackRun(hit);
                return 0;
            }
            // Double-click a pane header's band: the pane minimizes into a
            // blade when it is at an end of its row's run (T4281, Mac
            // `minimizePane`); elsewhere the first press already focused it.
            // Its buttons keep their own clicks.
            if (window.headerStyle() == .pane) if (window.hitTestRearrangeHeader(x, y)) |hit| {
                // The tab on show is the band's (T4304, Mac `tabClicked`).
                const on_band = hit.part == .drag or
                    (hit.part == .tab and if (hit.tab) |t| !pane_tabs.isInactive(t) else false);
                if (on_band) {
                    if (!window.minimizePane(hit.view)) log.info("pane header double-click focuses only (not at a run's end)", .{});
                }
                return 0;
            };
            return 0;
        },
        w32.WM_RBUTTONUP => {
            const x: i16 = @truncate(lparam & 0xFFFF);
            const y: i16 = @truncate((lparam >> 16) & 0xFFFF);
            if (window.inTabBar(y)) {
                window.handleTabBarRightClick(x, @truncate(window.toStripY(y)));
                return 0;
            }
            // A right-click anywhere on a pane header opens its ... menu
            // (T4280, Mac), at the pointer. May free the pane and window.
            if (window.headerStyle() == .pane) if (window.hitTestRearrangeHeader(x, y)) |hit| {
                // A tab's menu is its own pane's (T4304, Mac).
                window.openPaneHeaderMenu(hit.tab orelse hit.view, .{ .x = x, .y = y });
                return 0;
            };
            return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        w32.WM_MOUSEMOVE => {
            const x: i32 = @as(i16, @truncate(lparam & 0xFFFF));
            const y: i32 = @as(i16, @truncate((lparam >> 16) & 0xFFFF));
            if (window.rearrange_drag != null) {
                window.updateRearrangeDrag(x, y);
                return 0;
            }
            if (window.sidebarEdgeDragging()) {
                if (window.sidebar) |sb| sb.gutterDragMove(hwnd, x, y);
                return 0;
            }
            if (window.hero_divider_drag) {
                window.heroUpdateDividerDrag(x);
                return 0;
            }
            if (window.dragging_split) {
                window.updateDividerDrag(x, y);
                return 0;
            }
            if (window.grip_drag != null) {
                window.updateGripDrag(x, y);
                return 0;
            }
            // Handle tab drag reorder
            if (window.drag_tab >= 0) {
                const xi16: i16 = @truncate(x);
                const dx = if (xi16 > window.drag_start_x) xi16 - window.drag_start_x else window.drag_start_x - xi16;
                if (!window.drag_active and dx > 5) {
                    window.drag_active = true;
                }
                if (window.drag_active and window.tab_count > 1) {
                    // Tab slots are uniform (T202 removed the last-tab
                    // remainder rule), so the first tab's rect gives both the
                    // slot width AND the strip's left inset — the inset is
                    // why this cannot assume the run starts at x = 0.
                    const from: usize = @intCast(window.drag_tab);
                    const first = window.tab_rects[0];
                    const first_w = first.right - first.left;
                    if (first_w <= 0) return 0;
                    var target: usize = 0;
                    for (0..window.tab_count) |i| {
                        const slot_left = first.left + @as(i32, @intCast(i)) * first_w;
                        const slot_mid = slot_left + @divTrunc(first_w, 2);
                        if (x >= slot_mid) {
                            target = i;
                        }
                    }
                    // Clamp to valid range
                    if (target >= window.tab_count) target = window.tab_count - 1;
                    if (target != from) {
                        window.moveTabTo(from, target);
                        window.drag_tab = @intCast(target);
                        if (window.hwnd) |h| _ = w32.UpdateWindow(h);
                    }
                }
                return 0;
            }
            // T737: every move answers "is the pointer in the strip", not just
            // the ones that land in it — walking down into a pane leaves the
            // strip without ever raising WM_MOUSELEAVE.
            window.setPointerInStrip(window.inTabBar(y));
            window.setSidebarEdgeHover(!window.inTabBar(y) and window.onSidebarEdge(x, y));
            if (window.inTabBar(y)) {
                window.handleTabBarMouseMove(@truncate(x), @truncate(window.toStripY(y)));
                // Leaving the content area upward is a divider un-hover: the
                // pointer never crosses WM_MOUSELEAVE to get here. The pane
                // headers un-hover for the same reason (T1530).
                window.setDividerHover(null);
                window.setGripHover(null);
                window.updateRearrangeHover(x, y);
            } else if (window.tab_count > 0 and window.tab_hero_active[window.active_tab]) {
                window.heroMouseMove(x, y);
            } else {
                window.updateDividerHover(x, y);
                // The pane headers live in the same band the dividers do
                // (T1530), so they track the same move.
                window.updateRearrangeHover(x, y);
            }
            return 0;
        },
        w32.WM_MOUSEWHEEL => {
            // Wheel over the owner-painted carousel scrolls it. The
            // message lands here (not on a child surface) via Win10+
            // hover routing; wheel coords are SCREEN coords.
            var pt: w32.POINT = .{
                .x = @as(i16, @truncate(lparam & 0xFFFF)),
                .y = @as(i16, @truncate((lparam >> 16) & 0xFFFF)),
            };
            _ = w32.ScreenToClient(hwnd, &pt);
            const raw: i16 = @bitCast(@as(u16, @intCast((wparam >> 16) & 0xFFFF)));
            if (window.heroWheel(pt.x, pt.y, raw)) return 0;
            return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        w32.WM_SETCURSOR => {
            var pt: w32.POINT = undefined;
            if (w32.GetCursorPos_(&pt) != 0) {
                if (window.hwnd) |h| _ = w32.ScreenToClient(h, &pt);
                // A live pane drag owns the pointer wherever it is (T1536).
                // Normally the capture keeps this message away for the whole
                // drag; this arm covers the moments it does not.
                if (window.rearrange_drag) |d| {
                    if (d.active) {
                        if (rearrange_header.cursorFor(true, .none)) |c| {
                            if (w32.LoadCursorW(null, c.idc())) |hc| _ = w32.SetCursor(hc);
                        }
                        return 1;
                    }
                }
                // The gutter beside the pinned sidebar is its sizer (T2265).
                if (window.sidebarEdgeDragging() or window.onSidebarEdge(pt.x, pt.y)) {
                    if (w32.LoadCursorW(null, w32.IDC_SIZEWE)) |hc| _ = w32.SetCursor(hc);
                    return 1;
                }
                if (window.heroHitDivider(pt.x, pt.y) or window.hero_divider_drag) {
                    if (w32.LoadCursorW(null, split_geometry.HERO_DIVIDER_CURSOR.idc())) |cursor| {
                        _ = w32.SetCursor(cursor);
                    }
                    return 1;
                }
                if (window.hitTestDivider(pt.x, pt.y)) |hit| {
                    // Which glyph is a named, tested decision (T228) rather
                    // than a conditional here: no on-box test can read the
                    // cursor off a background desktop, so a swap would be
                    // invisible to the whole acceptance suite.
                    const cursor_id: usize = split_geometry.dividerCursor(switch (hit.layout) {
                        .horizontal => .horizontal,
                        .vertical => .vertical,
                    }).idc();
                    if (w32.LoadCursorW(null, cursor_id)) |cursor| {
                        _ = w32.SetCursor(cursor);
                    }
                    return 1;
                }
                // A strip is a button (Mac's pointing hand, T2109).
                if (window.grip_drag == null and window.stackStripAt(pt.x, pt.y) != null) {
                    if (w32.LoadCursorW(null, w32.IDC_HAND)) |hc| _ = w32.SetCursor(hc);
                    return 1;
                }
                // A stack grip resizes along its row, like a divider (T2124).
                const grip_dir: ?pane_stack_layout.Direction = if (window.grip_drag) |g|
                    g.direction
                else if (window.hitTestStackGrip(pt.x, pt.y)) |hit| hit.direction else null;
                if (grip_dir) |dir| {
                    const cursor_id: usize = split_geometry.dividerCursor(switch (dir) {
                        .horizontal => .horizontal,
                        .vertical => .vertical,
                    }).idc();
                    if (w32.LoadCursorW(null, cursor_id)) |cursor| _ = w32.SetCursor(cursor);
                    return 1;
                }
                // Over a pane header's grab surface: the pointer says the
                // band moves before the user tries it — Mac's open hand
                // (T1536). The pop-out button keeps the arrow.
                const part: rearrange_header.Hit = if (window.hitTestRearrangeHeader(pt.x, pt.y)) |hit| hit.part else .none;
                if (rearrange_header.hoverCursor(window.paneHeaderInHero(), part)) |c| {
                    if (w32.LoadCursorW(null, c.idc())) |hc| _ = w32.SetCursor(hc);
                    return 1;
                }
            }
            return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        w32.WM_MOUSELEAVE => {
            window.handleTabBarMouseLeave();
            window.heroMouseLeave();
            window.setDividerHover(null);
            window.setGripHover(null);
            window.setStripHover(null);
            strip_close.setHover(window, null);
            window.setSidebarEdgeHover(false);
            return 0;
        },
        w32.WM_ACTIVATE => {
            const activated = @as(u16, @truncate(wparam & 0xFFFF));
            // T3272: name what activated the window, so a reported focus
            // steal ("hovering brought it forward") can be read off the log.
            // A high bit in GetAsyncKeyState means the button is down now.
            if (activated != w32.WA_INACTIVE) {
                const held = w32.GetAsyncKeyState(0x01) < 0 or // VK_LBUTTON
                    w32.GetAsyncKeyState(0x02) < 0 or // VK_RBUTTON
                    w32.GetAsyncKeyState(0x04) < 0; // VK_MBUTTON
                const cause = window_active.activationCause(activated, held);
                log.info("window activated hwnd={x} cause={s} input_desktop={}", .{
                    @intFromPtr(hwnd),
                    @tagName(cause),
                    w32.onInputDesktop(),
                });
                // The cause the log could not explain: say who was calling,
                // what the pointer was over, and who lost activation, so the
                // next reproduction names the trigger.
                if (cause == .program_no_button) {
                    const prev: ?w32.HWND = if (lparam != 0) @ptrFromInt(@as(usize, @bitCast(lparam))) else null;
                    activation_trace.logSteal(hwnd, prev);
                }
            }
            // The sidebar every window shares: take what changed while
            // another window was in use (T2336).
            if (activated != w32.WA_INACTIVE) window.paneSidebarCatchUp();
            // T2909: the busy light and the sidebar sheen move only in the
            // window in use, so both directions start or still them.
            const now_active = activated != w32.WA_INACTIVE;
            if (now_active != window.activated) {
                window.activated = now_active;
                window.inUseChanged();
            }
            // Raised over what covered it: present now, not at the next
            // visibility poll (T2914). Free when it was not hidden.
            if (now_active and window.occluded) window.refreshOcclusion();
            // T1163: the restore brings the last-focused window back first,
            // so the layout has to learn which one that is. The sync is
            // debounced, so alt-tabbing costs one capture, not one per switch.
            if (activated != w32.WA_INACTIVE and !window.is_quick_terminal) {
                window.last_activated_ms = std.time.milliTimestamp();
                window.app.markLayoutDirty();
            }
            // Either direction: a window brought forward over this one sends
            // the column no leave, so its hover is asked again (T2341).
            if (window.sidebar) |sb| sb.queueHoverResync(activated != w32.WA_INACTIVE);
            // Either direction: a viewer's contents card weights its selected
            // row by this window's activation and cannot hear it itself.
            window.repaintViewerCardsForActivation();
            // Either direction: this is the event at which a stray topmost
            // overlay becomes visible as "the background window's banner is
            // over the foreground", so it is the event that must heal it
            // (T142). Idempotent and cheap when nothing is wrong.
            window.healOverlayZOrders();
            if (activated == w32.WA_INACTIVE and window.is_quick_terminal) {
                if (window.app.quick_terminal) |qt| {
                    qt.onFocusLost();
                }
                return 0;
            }
            return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        else => return w32.DefWindowProcW(hwnd, msg, wparam, lparam),
    }
}
