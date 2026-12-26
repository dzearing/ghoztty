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
const grow_commit_probe = @import("grow_commit_probe.zig");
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
const window_broadcast = @import("window_broadcast.zig");

const FrameMove = Window.FrameMove;
const MAX_FRAME_WAITS = Window.MAX_FRAME_WAITS;
const SIZE_BURST_TIMER_ID = Window.SIZE_BURST_TIMER_ID;
const childClientRect = Window.childClientRect;
const log = Window.log;
const moveBatch = Window.moveBatch;
const paintMovedBands = Window.paintMovedBands;
const resizeTrace = Window.resizeTrace;
const resizeTraceOn = Window.resizeTraceOn;
const stackTrace = Window.stackTrace;
const stackTraceOn = Window.stackTraceOn;
const winRect = Window.winRect;

/// Handle WM_SIZE: re-layout the active tab's split panes and repaint tab bar.
/// Timer id used to auto-hide the resize overlay.
pub const RESIZE_OVERLAY_TIMER_ID: usize = 0x5247; // 'RG'

pub fn handleResize(self: *Window, cause: []const u8, from_size: bool) void {
    // LIVE, not the plain pass (T1393). A whole-window WM_SIZE is by
    // definition a relayout the user is watching happen — a frame drag, a
    // maximize, a snap, a title-bar double-click — and only the first of those
    // raises `WM_ENTERSIZEMOVE`. Gating the panes' synchronous present on the
    // size loop therefore left maximize/restore/snap resizing panes with the
    // anti-flicker path switched off, which is one displayed frame of flat
    // background per gesture. Declaring the pass live is what covers the
    // gestures that have no loop to be inside of; `resize_paint` still
    // declines the wait for a pane with nothing presented yet, so the initial
    // layout does not pay a frame per pane for pixels that do not exist.
    // Unless a pre-layout already laid them out at this very size (T2603).
    const prelaid = from_size and if (self.hwnd) |h| self.finishPrelaidSize(h) else false;
    if (!prelaid) self.layoutSplitsLive();
    // T1393's oracle, and the only one there is for this half of the report.
    //
    // T1031 gave the ERASE decision a voice (`surface erase ... fill=`) and
    // that is still the right answer for mechanism 2 — but it says nothing
    // about mechanism 4, the "block until the renderer has presented at the
    // new size" path, and mechanism 4 is a SCHEDULE: no pixel a cross-process
    // probe can photograph tells you whether a pane waited for its frame or
    // shipped the old one. So the pass states it. `sync` is how many panes
    // took the synchronous path, out of `panes` that were actually resized:
    // `sync=0 panes=2` is a relayout the user watched with no anti-flicker
    // guarantee at all, which is exactly what maximize, Aero-snap and a
    // title-bar double-click were doing — none of them raises
    // WM_ENTERSIZEMOVE, so `in_live_resize` stayed false through a resize the
    // user was looking straight at.
    self.reportResizePass(cause);
    // The caption band too, and not only because its right-anchored buttons
    // moved: `updateTabBarVisibility` routes through here, and since T205 the
    // strip appearing or disappearing CHANGES THE BAND — 36 DIP with a title
    // becomes 40 DIP of tabs and back. Invalidating only the strip's own rect
    // leaves the band showing the other mode's pixels until something else
    // happens to dirty it.
    self.invalidateCaption();
    self.invalidateTabBar();
    // T2548: with no redirection surface DWM shows the new frame with
    // whatever tree is committed, and there is no stale surface to stand in
    // for a late one. Paint the chrome now, inside the size message, so the
    // desk and caption reach the compositor in the same breath as the size.
    if (self.noredir) if (self.hwnd) |h| {
        _ = w32.UpdateWindow(h);
    };
    self.showResizeOverlay();
}

var prelayout_off_state: ?bool = null;

/// `GHOZTTY_RESIZE_NOPRELAYOUT` turns T2578's pre-layout off, so a film can
/// score the drag both ways on one build. Read once.
pub fn prelayoutOff() bool {
    if (prelayout_off_state) |v| return v;
    const v = std.process.hasNonEmptyEnvVarConstant("GHOZTTY_RESIZE_NOPRELAYOUT");
    prelayout_off_state = v;
    return v;
}

var prelayout_shrink_state: ?bool = null;

/// `GHOZTTY_RESIZE_PRELAYOUT_SHRINK` lays shrinking changes out ahead too
/// (T2580). Read once.
pub fn prelayoutShrink() bool {
    if (prelayout_shrink_state) |v| return v;
    const v = std.process.hasNonEmptyEnvVarConstant("GHOZTTY_RESIZE_PRELAYOUT_SHRINK");
    prelayout_shrink_state = v;
    return v;
}

/// `WM_WINDOWPOSCHANGING` under an edge drag (T2578): lay the panes out and
/// present them at the client size the frame is about to take, so the frame
/// change follows the last present inside one compose instead of the content
/// landing a compose behind it (`resize_prelayout` has the rule and why only a
/// right or bottom edge). When the frame lands at exactly that size, the
/// `WM_SIZE` after it only paints the desk (`finishPrelaidSize`, T2603).
pub fn prelayoutForPos(self: *Window, wp: *const w32.WINDOWPOS) void {
    // A change that never reached its `WM_SIZE` leaves no claim behind.
    self.prelayout_laid = null;
    self.page_grow_step = null;
    if (self.hwnd) |h| self.releaseFrameHold(h);
    self.frame_hold_grow = false;
    self.grow_latch_mark = 0;
    if (self.tab_count == 0 or prelayoutOff()) return;
    const hwnd = self.hwnd orelse return;
    var wr: w32.RECT = undefined;
    var cr: w32.RECT = undefined;
    if (w32.GetWindowRect(hwnd, &wr) == 0 or w32.GetClientRect(hwnd, &cr) == 0) return;
    const in: resize_prelayout.Input = .{
        .window = .{ .left = wr.left, .top = wr.top, .right = wr.right, .bottom = wr.bottom },
        .client = .{ .left = cr.left, .top = cr.top, .right = cr.right, .bottom = cr.bottom },
        .x = wp.x,
        .y = wp.y,
        .cx = wp.cx,
        .cy = wp.cy,
        .flags = wp.flags,
        .in_size_loop = self.in_size_loop,
        .iconic = w32.IsIconic(hwnd) != 0,
        // T2666: the burst is what T2580's shrink lacked - its content landed
        // a compose EARLY because nothing held it to the frame change.
        .shrink = prelayoutShrink() or burstOn() or commitAtFrame() or shrinkLatchOn(),
        // T3968: a left or top edge step is held like a right or bottom one.
        .moved = movedLatchOn() and !burstOn(),
    };
    const pc = resize_prelayout.pendingClient(in) orelse {
        // A left or top edge grow (T4019): only the pages go ahead.
        if (resize_prelayout.movedGrowClient(in)) |mc| {
            self.page_grow_step = resize_prelayout.growStep(in);
            self.preSizeViewerPages(hwnd, mc, pageAheadFlush());
        }
        return;
    };
    // T4150: a right or bottom edge grow records its step, so the `WM_SIZE`
    // after it sizes the pages one step ahead (`predictViewerPages`), the way
    // T4019 does for a left or top grow.
    const edge_grow = resize_prelayout.edgeGrowStep(in);
    if (edgeGrowPredictOn()) self.page_grow_step = edge_grow;
    resizeTrace("prelayout-begin", hwnd);
    defer resizeTrace("prelayout-end", hwnd);
    var pt = if (self.edge_step != null) std.time.Timer.start() catch null else null;
    defer if (pt) |*t| {
        self.edge_prelayout_us = t.read() / std.time.ns_per_us;
    };
    self.pending_client = .{ .left = pc.left, .top = pc.top, .right = pc.right, .bottom = pc.bottom };
    defer self.pending_client = null;
    const burst = burstOn();
    // T4083: commit-at-frame holds the panes' frames and the viewer moves too.
    // T4150: a shrink only. On a grow the frame uncovers the new strip AT the
    // change, so content held to the `WM_WINDOWPOSCHANGED` after it lands a
    // compose late (the 2026-12-06 film: bar and page one step short, bare
    // desk in the strip). Presented here instead, a grow's overhang is
    // clipped by the old frame until it lands - T2578's grow, unchanged.
    // T4154: the grow latch (on by default, `GHOZTTY_RESIZE_GROW_LATCH=0`
    // turns it off) holds a grow too, on its own, and `growLatchGuard` then
    // aims the release into the band where frame and page share a compose.
    // T3968: the shrink latch does the same for a right or bottom shrink.
    const grow_latch = !burst and edge_grow != null and growLatchOn();
    const shrink_latch = !burst and edge_grow == null and shrinkLatchOn();
    const at_frame = grow_latch or shrink_latch or
        (!burst and commitAtFrame() and (edge_grow == null or growHoldOn()));
    self.frame_hold_grow = grow_latch or shrink_latch;
    self.burst_len = 0;
    self.burst_active = burst or at_frame;
    self.frame_moves_len = 0;
    self.frame_defer_moves = at_frame;
    defer self.frame_defer_moves = false;
    // The chrome's commits are held with the panes' frames (T3968): on the
    // 2026-11-30 film the burst held the terminal to the frame change while
    // the desk and bands the pass painted went up at once, a compose ahead
    // of it, so the second frame at every width showed the NEXT step. Declared
    // first so it runs last: `releaseBurst` releases it in step with the
    // swaps, and this is the backstop for a pass that held no pane.
    defer if (burst) self.releaseChromeHold(hwnd);
    if (burst and chromeHoldOn()) if (self.chrome_host) |*h| h.holdCommits();
    // T3968: without the burst, hold the chrome past the end of the pass and
    // commit it at the first message after the frame change, so the frame and
    // the content it was laid out for meet at one DWM latch instead of
    // straddling one (the 2026-12-04 film: ~45% of shrink steps did).
    if (at_frame) {
        if (self.chrome_host) |*h| h.holdCommits();
        self.frame_hold = true;
    }
    // Released on every way out, so no pane is ever left holding.
    defer if (burst) self.releaseBurst(hwnd);
    self.layoutSplitsLive();
    self.burst_active = false;
    // After the pass: `layoutSplits` clears it, so any other pass between
    // here and the `WM_SIZE` makes that one lay out again (T2603). The grid
    // only: the hero and zoom paths paint the desk on their own terms.
    if (!self.tab_hero_active[self.active_tab] and self.tab_trees[self.active_tab].zoomed == null) {
        self.prelayout_laid = pc;
        self.prelayout_under = .{ .left = cr.left, .top = cr.top, .right = cr.right, .bottom = cr.bottom };
    }
}

var page_ahead_flush_state: ?bool = null;

pub fn pageAheadFlush() bool {
    if (page_ahead_flush_state) |v| return v;
    const v = std.process.hasNonEmptyEnvVarConstant("GHOZTTY_RESIZE_PAGEAHEAD_FLUSH");
    page_ahead_flush_state = v;
    return v;
}

var page_ahead_off_state: ?bool = null;

/// `GHOZTTY_RESIZE_NOPAGEAHEAD` turns T4019's page pre-size off, so a film can
/// score a left-edge grow both ways on one build. Read once.
pub fn pageAheadOff() bool {
    if (page_ahead_off_state) |v| return v;
    const v = std.process.hasNonEmptyEnvVarConstant("GHOZTTY_RESIZE_NOPAGEAHEAD");
    page_ahead_off_state = v;
    return v;
}

/// A left or top edge grow (T4019): the panes cannot be laid out ahead - the
/// origin moves with the frame, so they would be drawn at the old one and
/// jump - but each visible viewer's PAGE can be sized ahead to the host it is
/// about to get. Its host clips the larger page until the frame lands, and
/// the browser, which draws a new size a compose after it is asked for one,
/// has that compose before the frame instead of after it. Nothing is moved,
/// painted or committed; the `WM_SIZE` pass lays everything out as before,
/// and its own bounds sync then asks for the size already asked for.
pub fn preSizeViewerPages(self: *Window, hwnd: w32.HWND, client: resize_prelayout.Rect, flush: bool) void {
    if (pageAheadOff() or self.tab_count == 0) return;
    if (self.tab_hero_active[self.active_tab]) return;
    const tree = self.tab_trees[self.active_tab];
    if (tree.zoomed != null) return;
    // Any viewer in the tab at all? A terminal-only drag pays nothing.
    var any = false;
    var probe = tree.iterator();
    while (probe.next()) |entry| if (entry.view.viewer() != null) {
        any = true;
        break;
    };
    if (!any) return;
    resizeTrace("page-ahead-begin", hwnd);
    defer resizeTrace("page-ahead-end", hwnd);
    self.pending_client = .{ .left = client.left, .top = client.top, .right = client.right, .bottom = client.bottom };
    defer self.pending_client = null;
    var grid = self.stackGrid() orelse return;
    defer grid.deinit();
    var it = tree.iterator();
    while (it.next()) |entry| {
        const view = entry.view;
        const v = view.viewer() orelse continue;
        if (pane_stash.isHidden(view)) continue;
        const id = pane_stack_grid.viewId(view);
        const p = grid.placement(id) orelse continue;
        if (p.is_tucked or self.stackSlideRect(id) != null) continue;
        const r = self.cardLeafRect(view, winRect(p.rect));
        v.preSizePage(r.right - r.left, r.bottom - r.top);
    }
    // `GHOZTTY_RESIZE_PAGEAHEAD_FLUSH` (film A/B only, T4019): wait one
    // compose before the frame changes, so the browser has that compose of
    // lead. Filmed 2026-12-02: left-grow bad 3/13/23 of 30 against 18-30
    // without it, but the step grew ~4 ms -> ~11 ms, so it is not the default.
    if (flush) {
        resizeTrace("page-ahead-flush", hwnd);
        _ = w32.DwmFlush();
    }
}

var page_predict_state: ?bool = null;

/// T4019's page prediction: after each left or top edge grow step, size the
/// viewers' pages to the step after it. On by default since the 2026-12-04
/// night films (ReleaseSafe, after T4075): left-grow 10/11/13/16 bad frames
/// of ~62 against 20-29 without it, the other three edge drags at parity, the
/// drag step ~4.0 ms against ~4.4 ms, and the settled frame exact. Between
/// steps the overshoot (one step, at most `page_predict_cap_px`) is clipped
/// at the page's right or bottom edge until the frame catches up.
/// `GHOZTTY_RESIZE_NOPAGEPREDICT=1` turns it off for an A/B. Read once.
pub fn pagePredictOn() bool {
    if (page_predict_state) |v| return v;
    const v = !std.process.hasNonEmptyEnvVarConstant("GHOZTTY_RESIZE_NOPAGEPREDICT");
    page_predict_state = v;
    return v;
}

/// The most one predicted step may run ahead of the host, in physical pixels.
pub const page_predict_cap_px: i32 = 64;

/// Right after a step's `WM_SIZE` (T4019): a left or top edge grow is most
/// likely to take the same step again, so the viewers' pages are sized to it
/// now. The browser then has the whole step period to draw that size, where
/// the `WM_WINDOWPOSCHANGING` pre-size gave it ~0.3 ms (filmed 2026-12-02: one
/// compose of lead took left-grow from 18-30 bad frames of 30 to 3-23). A
/// guess that misses costs nothing new: the next `WM_SIZE` sync places the
/// page exactly, and `ViewerPane.settleMove` drops a guess the drag never
/// reached. Any step that was not a left or top grow drops the guesses now.
pub fn predictViewerPages(self: *Window, hwnd: w32.HWND) void {
    if (!pagePredictOn() or !self.in_size_loop or pageAheadOff()) return;
    const step = self.page_grow_step orelse {
        self.dropViewerPagesAhead();
        return;
    };
    var cr: w32.RECT = undefined;
    if (w32.GetClientRect(hwnd, &cr) == 0) return;
    const next = resize_prelayout.predictedClient(
        .{ .left = cr.left, .top = cr.top, .right = cr.right, .bottom = cr.bottom },
        step,
        page_predict_cap_px,
    ) orelse return;
    resizeTrace("page-predict", hwnd);
    self.preSizeViewerPages(hwnd, next, false);
}

pub fn dropViewerPagesAhead(self: *Window) void {
    if (self.tab_count == 0) return;
    var it = self.tab_trees[self.active_tab].iterator();
    while (it.next()) |entry| if (entry.view.viewer()) |v| v.dropPageAhead();
}

var burst_state: ?bool = null;
var chrome_hold_state: ?bool = null;

/// T3968's chrome hold inside a burst: on unless
/// `GHOZTTY_RESIZE_BURST_CHROME_HOLD=0`, so a film can score the burst with
/// and without it. Read once.
pub fn chromeHoldOn() bool {
    if (chrome_hold_state) |v| return v;
    const v = if (std.process.getEnvVarOwned(std.heap.page_allocator, "GHOZTTY_RESIZE_BURST_CHROME_HOLD")) |s| blk: {
        defer std.heap.page_allocator.free(s);
        break :blk !chrome_comp.knobOff(s);
    } else |_| true;
    chrome_hold_state = v;
    return v;
}

var commit_at_frame_state: ?bool = null;
var grow_hold_state: ?bool = null;
var edge_grow_predict_state: ?bool = null;

/// `GHOZTTY_RESIZE_GROW_HOLD` (T4150): commit-at-frame holds a right or
/// bottom edge GROW to the frame change too, the T4083 shape, so a film can
/// score the grow both ways on one build. Off: a grow presents ahead. Read
/// once.
pub fn growHoldOn() bool {
    if (grow_hold_state) |v| return v;
    const v = std.process.hasNonEmptyEnvVarConstant("GHOZTTY_RESIZE_GROW_HOLD");
    grow_hold_state = v;
    return v;
}

/// T4150's right/bottom grow page prediction: on unless
/// `GHOZTTY_RESIZE_NOEDGEPREDICT`, so a film can score it both ways. Read once.
pub fn edgeGrowPredictOn() bool {
    if (edge_grow_predict_state) |v| return v;
    const v = !std.process.hasNonEmptyEnvVarConstant("GHOZTTY_RESIZE_NOEDGEPREDICT");
    edge_grow_predict_state = v;
    return v;
}

/// `GHOZTTY_RESIZE_COMMIT_AT_FRAME` (T3968): every edge step is laid out
/// ahead in `WM_WINDOWPOSCHANGING` (shrinks included) with the chrome's
/// commits held, and the hold is released on `WM_WINDOWPOSCHANGED`. Off until
/// a night film shows it beating the default. Read once.
pub fn commitAtFrame() bool {
    if (commit_at_frame_state) |v| return v;
    const v = std.process.hasNonEmptyEnvVarConstant("GHOZTTY_RESIZE_COMMIT_AT_FRAME");
    commit_at_frame_state = v;
    return v;
}

var grow_latch_state: ?bool = null;
var shrink_latch_state: ?bool = null;
var go_guard_state: ?bool = null;
var moved_latch_state: ?bool = null;
var opening_hold_state: ?bool = null;

/// The moved latch (T3968): a left or top edge step is laid out ahead and
/// held to the frame change too (the grow latch holds a grow, the shrink
/// latch a shrink), so its content reaches the screen with the moved frame
/// instead of a compose after it. On by default since the 2026-12-09 night
/// film (left-shrink 0 and 1 bad of 63 against 13-16, left-grow 3 against
/// 12-15); `GHOZTTY_RESIZE_MOVED_LATCH=0` turns it off for an A/B. Read once.
pub fn movedLatchOn() bool {
    if (moved_latch_state) |v| return v;
    const v = envSwitchOn("GHOZTTY_RESIZE_MOVED_LATCH");
    moved_latch_state = v;
    return v;
}

/// A default-on switch: on unless the variable is exactly "0".
pub fn envSwitchOn(comptime name: []const u8) bool {
    var buf: [8]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const raw = std.process.getEnvVarOwned(fba.allocator(), name) catch null;
    return if (raw) |r| !std.mem.eql(u8, r, "0") else true;
}

/// The shrink latch (T3968): an edge SHRINK is laid out ahead and held to the
/// frame change the way the grow latch holds a grow, and `growLatchGuard`
/// aims its release into the same band. On by default since the 2026-12-09
/// night film (right-shrink 0, 0, 0 and 1 bad of ~63 against 14 without it);
/// `GHOZTTY_RESIZE_SHRINK_LATCH=0` turns it off for an A/B. Read once.
pub fn shrinkLatchOn() bool {
    if (shrink_latch_state) |v| return v;
    const v = envSwitchOn("GHOZTTY_RESIZE_SHRINK_LATCH");
    shrink_latch_state = v;
    return v;
}

/// The grow latch (T4154): a right or bottom edge GROW is held to the frame
/// change (as `GHOZTTY_RESIZE_GROW_HOLD` does under commit-at-frame), and the
/// end of `WM_WINDOWPOSCHANGING` first waits until the release will land in
/// the band ahead of a compose where frame and page share it. On by default
/// since the 2026-12-09 night film (right-grow 2 and 4 bad of 62, all on the
/// drag's first steps, against 15 and 17 without it; right-shrink 14 against
/// 15); `GHOZTTY_RESIZE_GROW_LATCH=0` turns it off for an A/B. Read once.
pub fn growLatchOn() bool {
    if (grow_latch_state) |v| return v;
    var buf: [8]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const raw = std.process.getEnvVarOwned(fba.allocator(), "GHOZTTY_RESIZE_GROW_LATCH") catch null;
    const v = if (raw) |r| !std.mem.eql(u8, r, "0") else true;
    grow_latch_state = v;
    return v;
}

/// The go guard (T4511, `resize_burst.goGuardWait`): a held grow's frame
/// change never goes in the last 3 ms before a compose. On by default;
/// `GHOZTTY_RESIZE_GO_GUARD=0` turns it off so a night film can score the
/// window-edge black both ways on one build. Read once.
pub fn goGuardOn() bool {
    if (go_guard_state) |v| return v;
    const v = envSwitchOn("GHOZTTY_RESIZE_GO_GUARD");
    go_guard_state = v;
    return v;
}

/// The end of a held grow's `WM_WINDOWPOSCHANGING` (T4154). Filmed
/// 2026-12-06: a grow presented before the frame change showed a step AHEAD
/// on 11 of 63 frames, and one held to `WM_WINDOWPOSCHANGED` a step BEHIND on
/// 13. Filmed 2026-12-09: every BEHIND frame had its release 6.1-8.3 ms ahead
/// of the compose that showed the new frame (early enough for the frame, too
/// late for the page), so the frame change waits here until the release -
/// now plus the span measured each step (`noteGrowLatchSpan`) - lands inside
/// `resize_burst.releaseWait`'s band. A no-op unless the step is held.
pub fn growLatchGuard(self: *Window, hwnd: w32.HWND) void {
    self.grow_latch_mark = 0;
    if (!self.frame_hold or !self.frame_hold_grow) return;
    var freq: i64 = 0;
    if (w32.QueryPerformanceFrequency(&freq) == 0 or freq <= 0) return;
    const f: u64 = @intCast(freq);
    var now: i64 = 0;
    _ = w32.QueryPerformanceCounter(&now);
    // T4229: a drag's first step is slower than the rest, so it guards its own.
    const span = resize_burst.guardSpan(
        self.grow_latch_span,
        self.grow_latch_steps == 0,
        @intCast(resize_burst.ticks(resize_burst.frame_span_first_us, f)),
        @intCast(resize_burst.ticks(resize_burst.frame_span_default_us, f)),
    );
    // Second film (2026-12-09): the frame and the page share a compose when
    // the release lands inside a band ahead of it, so aim the release there
    // (`resize_burst.releaseWait`) rather than only keeping a latch out of
    // the span.
    const clock = composeClock();
    const band_wait = resize_burst.releaseWait(
        now,
        clock,
        span,
        @intCast(resize_burst.ticks(resize_burst.release_ahead_min_us, f)),
        @intCast(resize_burst.ticks(resize_burst.release_ahead_max_us, f)),
        @intCast(resize_burst.ticks(resize_burst.release_ahead_aim_us, f)),
    );
    // T4511: and never go in the last moments before a compose, where the
    // new frame shows two composes on with too little time for the commit.
    const go_wait = if (goGuardOn()) resize_burst.goGuardWait(
        now + band_wait,
        clock,
        @intCast(resize_burst.ticks(resize_burst.go_guard_us, f)),
        @intCast(resize_burst.ticks(resize_burst.go_past_us, f)),
    ) else 0;
    if (go_wait > 0) resizeTrace("grow-latch-go-guard", hwnd);
    const wait = band_wait + go_wait;
    if (wait > 0) {
        resizeTrace("grow-latch-wait", hwnd);
        if (resizeTraceOn()) resize_trace.line("resize trace grow-latch-wait-us wait_us={d} span_us={d}", .{
            @divTrunc(wait * std.time.us_per_s, freq),
            @divTrunc(span * std.time.us_per_s, freq),
        });
        // Spin: bounded by one compose period, far finer than the timer
        // tick.
        const until = now + wait;
        while (true) {
            var t: i64 = 0;
            _ = w32.QueryPerformanceCounter(&t);
            if (t >= until) break;
            std.atomic.spinLoopHint();
        }
    }
    resizeTrace("grow-latch-go", hwnd);
    var mark: i64 = 0;
    _ = w32.QueryPerformanceCounter(&mark);
    self.grow_latch_mark = mark;
}

/// The opening hold (T4229): on a held grow's first `opening_steps` steps
/// the window frame reaches the screen one compose after the content
/// released with it (2026-12-16 night films: the terminal grown under the old
/// frame on f0000-f0005, with every release in the band), so this waits out
/// that compose and releases ahead of the one the frame takes. OFF by default
/// since the 2026-12-17 night films on an idle GPU: with it, right-grow and
/// right-shrink scored 8-9 bad of ~62 (f0000-f0010); without it, 1-2 (f0000,
/// the pre-drag frame). `GHOZTTY_RESIZE_OPENING_HOLD=1` turns it on for an
/// A/B. Read once.
pub fn openingHoldOn() bool {
    if (opening_hold_state) |v| return v;
    var buf: [8]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const raw = std.process.getEnvVarOwned(fba.allocator(), "GHOZTTY_RESIZE_OPENING_HOLD") catch null;
    const v = if (raw) |r| std.mem.eql(u8, r, "1") else false;
    opening_hold_state = v;
    return v;
}

/// `WM_WINDOWPOSCHANGED` on one of a held grow's opening steps (T4229): the
/// frame change has been issued and will miss the next compose, so hold the
/// release until it lands `release_ahead_aim_us` ahead of the compose after
/// it. The wait is moved out of the step's measured span (the mark moves with
/// it), so the guard's estimate stays the frame change's own.
pub fn openingHold(self: *Window, hwnd: w32.HWND) void {
    if (!self.frame_hold or !self.frame_hold_grow) return;
    if (self.grow_latch_steps >= resize_burst.opening_steps) return;
    if (!openingHoldOn()) return;
    var freq: i64 = 0;
    if (w32.QueryPerformanceFrequency(&freq) == 0 or freq <= 0) return;
    const f: u64 = @intCast(freq);
    var now: i64 = 0;
    _ = w32.QueryPerformanceCounter(&now);
    const wait = resize_burst.openingWait(
        now,
        composeClock(),
        @intCast(resize_burst.ticks(resize_burst.release_ahead_aim_us, f)),
    );
    if (wait <= 0) return;
    resizeTrace("opening-hold", hwnd);
    if (resizeTraceOn()) resize_trace.line("resize trace opening-hold-us wait_us={d} step={d}", .{
        @divTrunc(wait * std.time.us_per_s, freq),
        self.grow_latch_steps,
    });
    // Spin: at most two compose periods, on three steps of a drag.
    const until = now + wait;
    while (true) {
        var t: i64 = 0;
        _ = w32.QueryPerformanceCounter(&t);
        if (t >= until) break;
        std.atomic.spinLoopHint();
    }
    if (self.grow_latch_mark != 0) self.grow_latch_mark += wait;
}

/// After a held grow's release (T4154): fold the span from `growLatchGuard`'s
/// go to now into `grow_latch_span`, so the next step guards what this one
/// actually took.
pub fn noteGrowLatchSpan(self: *Window, hwnd: w32.HWND) void {
    const mark = self.grow_latch_mark;
    if (mark == 0) return;
    self.grow_latch_mark = 0;
    var freq: i64 = 0;
    if (w32.QueryPerformanceFrequency(&freq) == 0 or freq <= 0) return;
    const f: u64 = @intCast(freq);
    var now: i64 = 0;
    _ = w32.QueryPerformanceCounter(&now);
    resizeTrace("grow-latch-released", hwnd);
    self.grow_latch_span = resize_burst.foldStep(
        self.grow_latch_span,
        now - mark,
        self.grow_latch_steps == 0,
        @intCast(resize_burst.ticks(resize_burst.frame_span_min_us, f)),
        @intCast(resize_burst.ticks(resize_burst.frame_span_max_us, f)),
    );
    // The step just measured, counted from 0, so the trace's `step=0` is the
    // drag's first.
    defer self.grow_latch_steps +|= 1;
    if (resizeTraceOn()) resize_trace.line("resize trace grow-latch-span sample_us={d} est_us={d} step={d}", .{
        @divTrunc((now - mark) * std.time.us_per_s, freq),
        @divTrunc(self.grow_latch_span * std.time.us_per_s, freq),
        self.grow_latch_steps,
    });
}

/// Commit what `prelayoutForPos` held for the frame change (T3968). A no-op
/// when nothing is held, so every way out of a step may call it.
pub fn releaseFrameHold(self: *Window, hwnd: w32.HWND) void {
    if (!self.frame_hold) return;
    self.frame_hold = false;
    gripStamp("release");
    defer self.noteGrowLatchSpan(hwnd);
    // T4332: the drag thread `holdDividerFrame` locked out goes on after the
    // held commit below, never before it.
    const ht = self.frame_hold_thread;
    self.frame_hold_thread = null;
    defer if (ht) |t| t.release();
    // T3973's `desk` order: the desk the pass painted commits, and DWM has
    // taken it, before any card moves - so no compose can show the moved
    // cards over the old desk. The moves below then land on the new desk.
    if (self.frame_hold_desk_first) {
        self.frame_hold_desk_first = false;
        if (self.chrome_host) |*host| {
            resizeTrace("frame-commit-first", hwnd);
            host.releaseHold() catch self.deskVisualFailed();
            host.waitCommit();
            resizeTrace("frame-commit-taken", hwnd);
        }
    }
    // T3973: the terminal cards this hold moved resize at `applyFrameMoves`,
    // outside the pass's frame-wait batch. One is opened for them here and
    // closed after the chrome commit, so their wait for a frame at the new
    // size never stands between the moves and the desk commit (and never
    // waits pane by pane).
    const cards = self.frame_defer_cards and self.frame_moves_len > 0;
    if (cards) self.beginFrameWaitBatch();
    defer if (cards) self.endFrameWaitBatch();
    // T3973's `split` order: no card window is ever outside its visual.
    if (self.frame_hold_split) {
        self.frame_hold_split = false;
        if (cards and self.releaseSplitMoves(hwnd)) return;
    }
    // T4083: the viewer hosts move first, and the desk they uncover is
    // painted into the still-held chrome, so all of it commits below at once.
    if (self.frame_moves_len > 0) {
        resizeTrace("frame-moves", hwnd);
        gripStamp("moves");
        const redraw = self.applyFrameMoves();
        gripStamp("moved");
        resizeTrace("frame-moves-placed", hwnd);
        // The regions the pass left for these moves (T2516), cut now that the
        // hosts are where they were cut for - before the desk paint below,
        // which clips to them.
        if (self.frame_region_owed) {
            self.frame_region_owed = false;
            window_card_regions.cutOwedCardRegions(self);
        }
        // Only a redrawing move left anything invalid (measured: a whole
        // `RDW_UPDATENOW` desk paint here cost ~2.1 ms of each viewer step).
        // T4093: only the desk's own paint belongs in the held commit. Without
        // `RDW_NOCHILDREN` the update ran on into the moved children's paints
        // too - ~1.3 ms of the 2.1 after the desk's `WM_PAINT` had returned -
        // which reach the screen through their own queued `WM_PAINT`, as they
        // did when the move was not held at all.
        if (redraw) {
            _ = w32.RedrawWindow(hwnd, null, null, w32.RDW_UPDATENOW | w32.RDW_NOCHILDREN);
            resizeTrace("frame-moves-painted", hwnd);
            gripStamp("painted");
        }
    }
    // Then the panes' held frames swap, in step with the chrome commit.
    const n = self.burst_len;
    self.burst_len = 0;
    if (n > 0) {
        resizeTrace("frame-swaps", hwnd);
        for (self.burst_panes[0..n]) |s| s.releaseSwapHold();
    }
    const h = if (self.chrome_host) |*host| host else return;
    resizeTrace("frame-commit", hwnd);
    gripStamp("commit");
    var commit_at: i64 = 0;
    _ = w32.QueryPerformanceCounter(&commit_at);
    h.releaseHold() catch self.deskVisualFailed();
    gripStamp("committed");
    if (self.frame_hold_grow) probeGrowCommit(self, h, commit_at);
}

/// T4511 (`grow_commit_probe.zig`): with the knob and the trace on, wait for
/// DWM to take the held grow's commit and trace where it fell against the
/// compose the frame change aims at. Diagnostic only: the wait blocks.
fn probeGrowCommit(self: *Window, h: anytype, commit_at: i64) void {
    if (!resizeTraceOn() or !grow_commit_probe.on()) return;
    const go = self.grow_latch_mark;
    if (go == 0) return;
    h.waitCommit();
    var taken: i64 = 0;
    _ = w32.QueryPerformanceCounter(&taken);
    const c = composeClock() orelse return;
    var freq: i64 = 0;
    if (w32.QueryPerformanceFrequency(&freq) == 0 or freq <= 0) return;
    const v = grow_commit_probe.judge(
        .{ .go = go, .commit = commit_at, .taken = taken },
        .{ .target = c.target, .period = c.period },
    );
    const us = struct {
        fn of(t: i64, f: i64) i64 {
            return @divTrunc(t * std.time.us_per_s, f);
        }
    }.of;
    resize_trace.line("resize trace grow-commit-probe go={d} commit={d} taken={d} late={d} go_lead_us={d} taken_lead_us={d} wait_us={d} step={d}", .{
        go,
        commit_at,
        taken,
        v.late_composes,
        us(v.go_lead, freq),
        us(v.taken_lead, freq),
        us(taken - commit_at, freq),
        self.grow_latch_steps,
    });
}

/// `releaseFrameHold` in T3973's `split` order (`grip_frame_hold.zig` says
/// why). The desk target composes under the pane child windows and the card
/// target over them, so a card window outside its visual shows its own GDI
/// erase there, and a window move reaches the screen a compose before the
/// composition commit (t3973l frame 279: the growing card's erase strip over
/// the old bar, its text unmoved). So: (1) the moves that only shrink a
/// window, each still under its old visual; (2) the growing cards' visuals
/// placed at their new rects, in the held commit with the desk; (3) that
/// commit, waited until DWM has it; (4) the growing windows moved into
/// visuals that already cover them. False, with nothing done, when no held
/// move grows a card on the tree path - the `moves` order then runs.
pub fn releaseSplitMoves(self: *Window, hwnd: w32.HWND) bool {
    const host = if (self.chrome_host) |*h| h else return false;
    const n = self.frame_moves_len;
    var shrink: [MAX_FRAME_WAITS]FrameMove = undefined;
    var grow: [MAX_FRAME_WAITS]FrameMove = undefined;
    var grow_s: [MAX_FRAME_WAITS]*Surface = undefined;
    var sn: usize = 0;
    var gn: usize = 0;
    for (self.frame_moves[0..n]) |m| {
        if (self.splitGrowingCard(hwnd, m)) |s| {
            grow[gn] = m;
            grow_s[gn] = s;
            gn += 1;
        } else {
            shrink[sn] = m;
            sn += 1;
        }
    }
    if (gn == 0) return false;
    gripStamp("split-shrinks");
    const redraw = moveBatch(shrink[0..sn]);
    // Only the growing moves stay held, so the region cut plans them at the
    // rects they are about to take.
    @memcpy(self.frame_moves[0..gn], grow[0..gn]);
    self.frame_moves_len = gn;
    if (self.frame_region_owed) {
        self.frame_region_owed = false;
        window_card_regions.cutOwedCardRegions(self);
    }
    for (grow[0..gn], grow_s[0..gn]) |m, s| s.setTreeGlideAt(.{ .left = m.x, .top = m.y, .right = m.x + m.cx, .bottom = m.y + m.cy });
    if (redraw) _ = w32.RedrawWindow(hwnd, null, null, w32.RDW_UPDATENOW | w32.RDW_NOCHILDREN);
    const bn = self.burst_len;
    self.burst_len = 0;
    for (self.burst_panes[0..bn]) |s| s.releaseSwapHold();
    resizeTrace("frame-commit", hwnd);
    gripStamp("split-commit");
    host.releaseHold() catch self.deskVisualFailed();
    host.waitCommit();
    gripStamp("split-taken");
    // The visuals are where the windows are going: the windows follow, and
    // each visual is placed over its window again (the same rect).
    for (grow_s[0..gn]) |s| s.tree_glide_at = null;
    self.frame_moves_len = 0;
    _ = moveBatch(grow[0..gn]);
    for (grow_s[0..gn]) |s| if (s.tree_visual != null) s.syncTreeVisual();
    gripStamp("split-grown");
    return true;
}

/// The terminal card a held move grows out of its window's current rect,
/// when the card presents on the window's tree (`split` can only cover a
/// window with its own visual); null for everything else.
pub fn splitGrowingCard(self: *Window, parent: w32.HWND, m: FrameMove) ?*Surface {
    if (self.tab_count == 0) return null;
    var it = self.tab_trees[self.active_tab].iterator();
    const s = while (it.next()) |entry| {
        const sf = entry.view.surface() orelse continue;
        if (sf.hwnd == m.hwnd) break sf;
    } else return null;
    if (s.tree_visual == null or s.tree_glide_decl != null or s.tree_glide_at != null) return null;
    const cur = childClientRect(parent, m.hwnd) orelse return null;
    return if (grip_frame_hold.growsOutOf(
        .{ .left = cur.left, .top = cur.top, .right = cur.right, .bottom = cur.bottom },
        .{ .left = m.x, .top = m.y, .right = m.x + m.cx, .bottom = m.y + m.cy },
    )) s else null;
}

/// One QPC stamp of `releaseFrameHold`'s steps in the stack trace (T3973).
pub fn gripStamp(comptime what: []const u8) void {
    if (!stackTraceOn()) return;
    var qpc: i64 = 0;
    _ = w32.QueryPerformanceCounter(&qpc);
    stackTrace("stack trace hold " ++ what ++ " qpc={d}", .{qpc});
}

/// Commit what the burst pre-layout held back on the chrome host (T3968).
/// Idempotent: a no-op once released or when nothing was held.
pub fn releaseChromeHold(self: *Window, hwnd: w32.HWND) void {
    const h = if (self.chrome_host) |*host| host else return;
    if (!h.hold) return;
    resizeTrace("burst-chrome-release", hwnd);
    h.releaseHold() catch self.deskVisualFailed();
}

/// `GHOZTTY_RESIZE_BURST` (T2666): hold each pane's new-size frame in an edge
/// drag's pre-layout and release them together at the end of
/// `WM_WINDOWPOSCHANGING`, clear of DWM's latch. Off until a film shows it
/// beating the baseline. Read once.
pub fn burstOn() bool {
    if (burst_state) |v| return v;
    const v = std.process.hasNonEmptyEnvVarConstant("GHOZTTY_RESIZE_BURST");
    burst_state = v;
    return v;
}

/// `Surface.handleResize` inside a burst pre-layout (T2666): hold this pane's
/// frame at the size the pass is about to wait for. False when the pane
/// cannot hold (no event, or the list is full); it then swaps as before.
pub fn burstHold(self: *Window, surface: *Surface, size: u64) bool {
    if (!self.burst_active) return false;
    for (self.burst_panes[0..self.burst_len]) |s| if (s == surface) return surface.armSwapHold(size);
    if (self.burst_len >= MAX_FRAME_WAITS) return false;
    if (!surface.armSwapHold(size)) return false;
    self.burst_panes[self.burst_len] = surface;
    self.burst_len += 1;
    return true;
}

/// The compose clock as DWM last reported it (T2666): the target time of the
/// last completed compose and the period, in QPC ticks. Null where
/// `DCompositionGetStatistics` is missing (before Windows 11) or answers
/// nothing - the burst then goes without a latch step.
pub fn composeClock() ?resize_burst.Clock {
    const S = struct {
        const FrameStats = extern struct { start: u64, target: u64, period: u64 };
        const GetIdFn = *const fn (u32, *u64) callconv(.winapi) i32;
        const GetStatsFn = *const fn (u64, *FrameStats, u32, ?*anyopaque, ?*u32) callconv(.winapi) i32;
        var loaded = false;
        var get_id: ?GetIdFn = null;
        var get_stats: ?GetStatsFn = null;
    };
    if (!S.loaded) {
        S.loaded = true;
        if (w32.LoadLibraryExW(
            std.unicode.utf8ToUtf16LeStringLiteral("dcomp.dll"),
            null,
            w32.LOAD_LIBRARY_SEARCH_SYSTEM32,
        )) |lib| {
            if (w32.GetProcAddress(lib, "DCompositionGetFrameId")) |p| S.get_id = @ptrCast(p);
            if (w32.GetProcAddress(lib, "DCompositionGetStatistics")) |p| S.get_stats = @ptrCast(p);
        }
    }
    const get_id = S.get_id orelse return null;
    const get_stats = S.get_stats orelse return null;
    var id: u64 = 0;
    // COMPOSITION_FRAME_ID_COMPLETED: the last frame DWM finished composing.
    if (get_id(2, &id) < 0 or id == 0) return null;
    var st: S.FrameStats = undefined;
    if (get_stats(id, &st, 0, null, null) < 0 or st.period == 0) return null;
    return .{ .target = @intCast(st.target), .period = @intCast(st.period) };
}

/// The end of a burst pre-layout (T2666): every held pane has drawn its
/// new-size frame. Step past a latch that would split the burst, paint what
/// the pass left invalid (the viewer's bar among it) so it goes up with the
/// panes rather than after the compose, then release every held swap and
/// give them a moment to go through - all right before `SetWindowPos`
/// changes the frame.
pub fn releaseBurst(self: *Window, hwnd: w32.HWND) void {
    self.burst_active = false;
    const n = self.burst_len;
    self.burst_len = 0;
    if (n == 0) return;
    // Gather: under T2623's held grid nothing in the pass waited for a frame,
    // so each armed pane's renderer may still be drawing its new-size frame.
    // Wait - bounded - until every one is sitting in its hold, so the release
    // below has something to release. A pane that does not make it swaps on
    // its own when its frame lands (the hold is cleared by then).
    var ready: [MAX_FRAME_WAITS]bool = undefined;
    {
        var gather = std.time.Timer.start() catch null;
        while (true) {
            var all = true;
            for (self.burst_panes[0..n], 0..) |s, i| {
                ready[i] = s.burstGathered();
                if (!ready[i]) all = false;
            }
            if (all) {
                resizeTrace("burst-gathered", hwnd);
                break;
            }
            const t = if (gather) |*g| g.read() / std.time.ns_per_us else resize_burst.gather_us;
            if (t >= resize_burst.gather_us) {
                resizeTrace("burst-gather-timeout", hwnd);
                break;
            }
            std.atomic.spinLoopHint();
        }
    }
    var freq: i64 = 0;
    _ = w32.QueryPerformanceFrequency(&freq);
    if (freq > 0) {
        const f: u64 = @intCast(freq);
        var now: i64 = 0;
        _ = w32.QueryPerformanceCounter(&now);
        const wait = resize_burst.latchWait(
            now,
            composeClock(),
            @intCast(resize_burst.ticks(resize_burst.latch_lead_us, f)),
            @intCast(resize_burst.ticks(resize_burst.burst_span_us, f)),
            @intCast(resize_burst.ticks(resize_burst.latch_margin_us, f)),
        );
        if (wait > 0) {
            resizeTrace("burst-latch-wait", hwnd);
            // Spin, not Sleep: the wait is under two milliseconds and the
            // timer tick is far coarser than that.
            const until = now + wait;
            while (true) {
                var t: i64 = 0;
                _ = w32.QueryPerformanceCounter(&t);
                if (t >= until) break;
                std.atomic.spinLoopHint();
            }
        }
    }
    resizeTrace("burst-paint", hwnd);
    if (resizeTraceOn()) {
        // What the paint below is for (T2711).
        var ur: w32.RECT = undefined;
        if (w32.GetUpdateRect(hwnd, &ur, 0) != 0)
            resize_trace.line("resize trace burst-invalid l={d} t={d} r={d} b={d}", .{ ur.left, ur.top, ur.right, ur.bottom })
        else
            resize_trace.line("resize trace burst-invalid none", .{});
    }
    // The window's own invalid area, then each viewer's bar - by name, not
    // `RDW_ALLCHILDREN`: that walks into the WebView2 host's cross-process
    // children and cost ~7 ms a step in the off-desktop viewer drag.
    const sheet_before = ViewerPane.glass_cost;
    _ = w32.RedrawWindow(hwnd, null, null, w32.RDW_UPDATENOW);
    resizeTrace("burst-window-painted", hwnd);
    if (resizeTraceOn()) {
        const sheet_after = ViewerPane.glass_cost;
        // `render_us` is the pixels alone (T2702); the rest of `us` is the
        // buffer and the blit.
        resize_trace.line("resize trace burst-sheet paints={d} px={d} us={d} render_us={d}", .{
            sheet_after.paints -| sheet_before.paints,
            sheet_after.pixels -| sheet_before.pixels,
            (sheet_after.ns -| sheet_before.ns) / 1000,
            (sheet_after.render_ns -| sheet_before.render_ns) / 1000,
        });
    }
    // The bars' share of this paint, split (T2695): the pass's own
    // `resize trace viewer` line was logged before this paint ran.
    const nav_before = ViewerNavBar.place_cost;
    if (self.tab_count > 0) {
        var it = self.tab_trees[self.active_tab].iterator();
        while (it.next()) |entry| {
            const v = entry.view.viewer() orelse continue;
            // A drag-hidden bar's band is the host's to paint (T2767).
            if (v.nav) |nav| _ = w32.UpdateWindow(if (nav.deferred) (v.hwnd orelse nav.hwnd) else nav.hwnd);
        }
    }
    if (resizeTraceOn()) {
        const nav_after = ViewerNavBar.place_cost;
        resize_trace.line("resize trace burst-nav paints={d} glass_us={d} rest_us={d}", .{
            nav_after.paints -| nav_before.paints,
            (nav_after.glass_ns -| nav_before.glass_ns) / 1000,
            (nav_after.buttons_ns -| nav_before.buttons_ns) / 1000,
        });
    }
    var seqs: [MAX_FRAME_WAITS]u32 = undefined;
    for (self.burst_panes[0..n], 0..) |s, i| seqs[i] = s.swap_seq.load(.acquire);
    // The chrome the pass and the paint above painted goes up with the
    // swaps, clear of the latch the wait above stepped past (T3968).
    self.releaseChromeHold(hwnd);
    resizeTrace("burst-release", hwnd);
    for (self.burst_panes[0..n]) |s| s.releaseSwapHold();
    // Only a pane that had a held frame waiting moves its count; one whose
    // frame never came is not waited for at all.
    var settle = std.time.Timer.start() catch null;
    while (settle) |*t| {
        var pending = false;
        for (self.burst_panes[0..n], 0..) |s, i| {
            if (ready[i] and s.swap_seq.load(.acquire) == seqs[i]) pending = true;
        }
        if (!pending or t.read() / std.time.ns_per_us >= resize_burst.settle_us) break;
        std.atomic.spinLoopHint();
    }
    resizeTrace("burst-settled", hwnd);
}

/// `WM_SIZE` after a pre-layout at exactly the client rect that landed
/// (T2603): the panes, cuts and popups are already where this size puts them,
/// and the origin did not move, so only the desk is left to paint - over the
/// strip the old frame clipped when the pre-layout painted it. The whole
/// second pass used to cost 2.5-3 ms of a ~16 ms growing step.
pub fn finishPrelaidSize(self: *Window, hwnd: w32.HWND) bool {
    const laid = self.prelayout_laid orelse return false;
    const under = self.prelayout_under;
    self.prelayout_laid = null;
    self.prelayout_under = null;
    if (prelaidFullPass()) return false;
    var cr: w32.RECT = undefined;
    if (w32.GetClientRect(hwnd, &cr) == 0) return false;
    if (resize_prelayout.sizePassNeeded(laid, .{ .left = cr.left, .top = cr.top, .right = cr.right, .bottom = cr.bottom })) return false;
    // A shrink (T2711): the pre-layout's paint covered the whole new client,
    // so the desk is current; only the validation is left, for T2448's
    // reason. `GHOZTTY_RESIZE_PRELAID_FULL` keeps the old paint as the A/B.
    if (!resize_prelayout.deskPaintNeeded(laid, under)) {
        resizeTrace("prelaid-skip", hwnd);
        if (self.movedBandsRect()) |done| _ = w32.ValidateRect(hwnd, &done);
        return true;
    }
    resizeTrace("prelaid-paint", hwnd);
    var paint_timer = if (self.drag_perf_on) std.time.Timer.start() catch null else null;
    if (self.chromeDc(hwnd)) |dc| {
        self.paintAlphaCorrect(dc, paintMovedBands);
        _ = w32.ReleaseDC(hwnd, dc);
        if (self.movedBandsRect()) |done| _ = w32.ValidateRect(hwnd, &done);
    }
    if (paint_timer) |*t| self.frame_paint_us +|= t.read() / std.time.ns_per_us;
    resizeTrace("prelaid-painted", hwnd);
    return true;
}

var prelaid_full_state: ?bool = null;

/// `GHOZTTY_RESIZE_PRELAID_FULL`: the `WM_SIZE` after a pre-layout runs its
/// whole pass again, as before T2603 - the A/B control.
pub fn prelaidFullPass() bool {
    if (prelaid_full_state) |v| return v;
    const v = std.process.hasNonEmptyEnvVarConstant("GHOZTTY_RESIZE_PRELAID_FULL");
    prelaid_full_state = v;
    return v;
}

/// `WM_WINDOWPOSCHANGING` inside a size loop (T2603): a step of an edge drag
/// begins - its clock starts before T2578's pre-layout runs.
pub fn edgeStepBegin(self: *Window, wp: *const w32.WINDOWPOS) void {
    if (!self.drag_perf_on or !self.in_size_loop or self.edge_step != null) return;
    if (wp.flags & resize_prelayout.swp_nosize != 0) return;
    self.edge_prelayout_us = 0;
    self.edge_step = std.time.Timer.start() catch null;
}

/// The end of a step's `WM_SIZE` (T2603): the step is one drag tick.
pub fn edgeStepEnd(self: *Window, size_us: u64) void {
    var t = self.edge_step orelse return;
    self.edge_step = null;
    const pre = self.edge_prelayout_us;
    if (pre > 0) self.edge_stats.prelayouts +|= 1;
    self.edge_stats.prelayout_us +|= pre;
    self.edge_stats.size_us +|= size_us;
    self.recordDragTick(t.read() / std.time.ns_per_us);
}

/// `WM_EXITSIZEMOVE` (T2603): what the edge drag cost, in the divider drag's
/// line plus one of its own saying how a step split between T2578's
/// pre-layout and the `WM_SIZE` pass.
/// The desk's canvas goes - an edge drag ended, or a size burst went quiet -
/// and the desk is laid out for the window again on the next paint (T2577).
/// A canvas that already matches the window owes nothing.
pub fn dropDeskCanvas(self: *Window, hwnd: w32.HWND) void {
    const canvas = self.pane_desk.live;
    self.pane_desk.liveResize(false);
    if (canvas) |c| if (self.paneStyle() == .elevated) {
        const area = self.deskRect();
        if (c[0] != area.right - area.left or c[1] != area.bottom - area.top)
            _ = w32.InvalidateRect(hwnd, &area, 0);
    };
}

/// A `WM_SIZE` (T2986): a second size change close behind the first, outside
/// the modal size loop, arms the edge drag's desk canvas for the burst, and
/// every change re-arms the quiet timer that drops it (`size_burst`).
pub fn noteSizeStep(self: *Window, hwnd: w32.HWND) void {
    var cr: w32.RECT = undefined;
    if (w32.GetClientRect(hwnd, &cr) == 0) return;
    const now: i64 = @intCast(w32.GetTickCount64());
    switch (self.desk_burst.step(now, cr.right - cr.left, cr.bottom - cr.top, self.in_size_loop)) {
        .none => return,
        .arm => {
            self.desk_burst.gen_at_arm = self.pane_desk.desk_gen;
            self.pane_desk.liveResize(true);
        },
        .extend => {},
    }
    if (w32.SetTimer(hwnd, SIZE_BURST_TIMER_ID, size_burst.quiet_ms, null) == 0) {
        // No timer, no settle: never leave the canvas up without one.
        _ = self.desk_burst.settle();
        self.dropDeskCanvas(hwnd);
    }
}

/// `WM_TIMER` for `SIZE_BURST_TIMER_ID` (T2986): the burst went quiet.
pub fn settleSizeBurst(self: *Window, hwnd: w32.HWND) void {
    _ = w32.KillTimer(hwnd, SIZE_BURST_TIMER_ID);
    const steps = self.desk_burst.steps;
    if (!self.desk_burst.settle() or self.in_size_loop) return;
    const renders = self.pane_desk.desk_gen -% self.desk_burst.gen_at_arm;
    self.dropDeskCanvas(hwnd);
    if (!self.drag_perf_on) return;
    // Paint the settle now, so the report can say what it laid out.
    _ = w32.UpdateWindow(hwnd);
    const area = self.deskRect();
    const d = self.pane_desk.desk;
    log.info("size burst steps={d} desk_renders={d} settled_desk={d}x{d} area={d}x{d}", .{
        steps,
        renders,
        if (d) |x| x.w else 0,
        if (d) |x| x.h else 0,
        area.right - area.left,
        area.bottom - area.top,
    });
}

pub fn edgeDragEnded(self: *Window) void {
    self.edge_step = null;
    const e = self.edge_stats;
    self.edge_stats = .{};
    const ticks: u64 = self.drag_stats.ticks;
    // What the drag cost the sidebar's card (T2995): repaints of its
    // material, and new sections - which a drag the column does not outgrow
    // must not make.
    const card_allocs: u32, const card_paints: u32 = if (self.sidebar) |sb|
        .{ sb.card.allocs -% e.card_allocs0, sb.card.paints -% e.card_paints0 }
    else
        .{ 0, 0 };
    if (self.drag_perf_on and ticks > 0) log.info(
        "window drag steps={d} prelayouts={d} mean_prelayout_us={d} mean_size_us={d} mean_us={d} fps={d} sidebar_card_allocs={d} sidebar_card_paints={d}",
        .{
            ticks,
            e.prelayouts,
            e.prelayout_us / ticks,
            e.size_us / ticks,
            self.drag_stats.meanUs(),
            self.drag_stats.fps(),
            card_allocs,
            card_paints,
        },
    );
    self.reportDragCost("window");
}

/// Show the transient "columns × rows" overlay during a resize, honoring
/// the resize-overlay / -position / -duration config. Auto-hides via a
/// timer that each subsequent resize re-arms.
pub fn showResizeOverlay(self: *Window) void {
    switch (self.app.config.@"resize-overlay") {
        .never => return,
        .@"after-first" => if (!self.resize_seen_first) {
            // Suppress for the initial layout pass at window creation.
            self.resize_seen_first = true;
            return;
        },
        .always => {},
    }
    self.resize_seen_first = true;
    const hwnd = self.hwnd orelse return;

    // Grid dimensions from the active surface.
    const surface = self.getActiveSurface() orelse return;
    if (!surface.core_surface_ready) return;
    const grid = surface.core_surface.size.grid();

    var buf8: [32]u8 = undefined;
    const text8 = std.fmt.bufPrint(&buf8, "{d} \u{00D7} {d}", .{
        grid.columns,
        grid.rows,
    }) catch return;
    var buf16: [32]u16 = undefined;
    const len16 = std.unicode.utf8ToUtf16Le(&buf16, text8) catch return;
    buf16[len16] = 0;

    if (self.resize_overlay_hwnd == null) {
        self.resize_overlay_hwnd = w32.CreateWindowExW(
            w32.WS_EX_TOOLWINDOW | w32.WS_EX_NOACTIVATE,
            std.unicode.utf8ToUtf16LeStringLiteral("STATIC"),
            std.unicode.utf8ToUtf16LeStringLiteral(""),
            w32.WS_POPUP | w32.WS_BORDER | w32.SS_CENTER | w32.SS_CENTERIMAGE,
            0,
            0,
            10,
            10,
            hwnd,
            null,
            self.app.hinstance,
            null,
        );
        if (self.resize_overlay_hwnd) |h| {
            if (self.tab_font) |f| {
                _ = w32.SendMessageW(h, w32.WM_SETFONT, @intFromPtr(f), 1);
            }
        }
    }
    const overlay = self.resize_overlay_hwnd orelse return;
    _ = w32.SetWindowTextW(overlay, @ptrCast(&buf16));

    // Position within the client area per resize-overlay-position.
    const s = self.scale;
    const ow: i32 = @intFromFloat(@round(110.0 * s));
    const oh: i32 = @intFromFloat(@round(34.0 * s));
    const margin: i32 = @intFromFloat(@round(16.0 * s));
    var client: w32.RECT = .{ .left = 0, .top = 0, .right = 0, .bottom = 0 };
    _ = w32.GetClientRect(hwnd, &client);
    const cw = client.right - client.left;
    const ch = client.bottom - client.top;
    const cx = @divTrunc(cw - ow, 2);
    const cy = @divTrunc(ch - oh, 2);
    var pt: w32.POINT = switch (self.app.config.@"resize-overlay-position") {
        .center => .{ .x = cx, .y = cy },
        .@"top-left" => .{ .x = margin, .y = margin },
        .@"top-center" => .{ .x = cx, .y = margin },
        .@"top-right" => .{ .x = cw - ow - margin, .y = margin },
        .@"bottom-left" => .{ .x = margin, .y = ch - oh - margin },
        .@"bottom-center" => .{ .x = cx, .y = ch - oh - margin },
        .@"bottom-right" => .{ .x = cw - ow - margin, .y = ch - oh - margin },
    };
    _ = w32.ClientToScreen(hwnd, &pt);
    _ = w32.SetWindowPos(overlay, null, pt.x, pt.y, ow, oh, w32.SWP_NOACTIVATE | w32.SWP_NOZORDER);
    // Every reposition re-checks the z-order instead of leaving it to
    // whatever last touched it (T142).
    w32.healOverlayZOrder(overlay, hwnd);
    _ = w32.ShowWindow(overlay, w32.SW_SHOWNOACTIVATE);

    // (Re-)arm the auto-hide timer. asMilliseconds saturates, so huge
    // configured durations don't overflow the u32 SetTimer argument.
    const dur_ms: u32 = @max(1, self.app.config.@"resize-overlay-duration".asMilliseconds());
    _ = w32.SetTimer(hwnd, RESIZE_OVERLAY_TIMER_ID, dur_ms, null);
}
