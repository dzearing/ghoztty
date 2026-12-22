const Window = @import("Window.zig");

const std = @import("std");
const builtin = @import("builtin");
const apprt = @import("../../apprt.zig");
const input = @import("../../input.zig");
const App = @import("App.zig");
const brush_cache = @import("brush_cache.zig");
const chrome_dc = @import("chrome_dc.zig");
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
const chrome_button_paint = @import("chrome_button_paint.zig");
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
const window_broadcast = @import("window_broadcast.zig");

const WM_APP_SHIFT_CLOSE = Window.WM_APP_SHIFT_CLOSE;
const log = Window.log;
const paintFlatBands = Window.paintFlatBands;
const paintOverDesk = Window.paintOverDesk;
const stripRect = Window.stripRect;

/// `WM_NCCALCSIZE`: hand the caption band and the top border to the client
/// area, keeping the left/right/bottom sizing borders (T254).
///
/// Returns null when the OS should keep doing its own thing.
pub fn handleNcCalcSize(self: *Window, wparam: usize, lparam: isize) ?isize {
    if (wparam == 0) return null;
    if (!self.customCaption()) return null;
    const hwnd = self.hwnd orelse return null;
    const params: *w32.NCCALCSIZE_PARAMS = @ptrFromInt(@as(usize, @bitCast(lparam)));

    // Let DefWindowProc compute the standard frame first, then take the top
    // back. Doing the arithmetic ourselves would mean re-deriving the border
    // widths for every DPI and every Windows build; this way only the one
    // edge we actually want differs from stock.
    const original_top = params.rgrc[0].top;
    _ = w32.DefWindowProcW(hwnd, w32.WM_NCCALCSIZE, wparam, lparam);
    params.rgrc[0].top = original_top;

    // Maximized, a window's frame deliberately hangs off every edge of the
    // monitor so the borders are not visible. Reclaiming the top unmodified
    // would put the caption — and its close button — under the screen edge,
    // which is the classic custom-titlebar bug: the window looks fine and the
    // top row of controls is simply unreachable.
    if (w32.IsZoomed(hwnd) != 0) params.rgrc[0].top += self.sysFrameY();

    return 0;
}

/// `WM_NCHITTEST` for the caption band. Null = not ours, let the caller fall
/// through to `DefWindowProc` (which still owns the side and bottom borders).
pub fn handleCaptionHitTest(self: *Window, lparam: isize) ?isize {
    const hwnd = self.hwnd orelse return null;
    const l = self.captionLayout() orelse return null;
    const m = self.captionMetrics();

    var pt: w32.POINT = .{
        .x = @as(i16, @truncate(lparam & 0xFFFF)),
        .y = @as(i16, @truncate((lparam >> 16) & 0xFFFF)),
    };
    if (w32.ScreenToClient(hwnd, &pt) == 0) return null;

    return switch (caption_layout.ncHitTestBeside(
        m,
        l,
        pt.x,
        pt.y,
        self.sysFrameY(),
        w32.IsZoomed(hwnd) != 0,
        // Beside the pane sidebar (T1900) the strip starts at its edge, and
        // the band left of it is caption the sidebar only draws on.
        if (self.mergedChrome()) self.tabBarLeft() else 0,
        // The strip's own controls in the merged band, from the rect the
        // strip PUBLISHED at its last paint — the same rect
        // `handleTabBarClick` reads. Deriving a second copy here is how what
        // you see and what you can click drift apart; and before the first
        // paint it is 0, which means "the caption owns the whole band", the
        // safe answer.
        if (self.mergedChrome()) self.stripButtonsRight() else 0,
    )) {
        .client => null,
        .top => w32.HTTOP,
        .top_left => w32.HTTOPLEFT,
        .top_right => w32.HTTOPRIGHT,
        .caption => w32.HTCAPTION,
        // HTSYSMENU is Windows' own code for "the control that opens this
        // window's menu" — normally the icon at the top LEFT. Reusing it
        // rather than inventing a private code is what makes the button
        // announce itself correctly to assistive tech and take the same
        // non-client mouse path as its three neighbours. Its one piece of
        // DefWindowProc baggage (double-click closes the window) is swallowed
        // at the `WM_NCLBUTTONDBLCLK` site.
        .overflow => w32.HTSYSMENU,
        .minimize => w32.HTMINBUTTON,
        // HTMAXBUTTON is not decoration: the Snap Layouts flyout is triggered
        // by the OS watching for this hit-test code. Return anything else and
        // the flyout silently stops existing.
        .maximize => w32.HTMAXBUTTON,
        .close => w32.HTCLOSE,
        // The connection pill (T367) is the app's own control with no system
        // counterpart to borrow, so it takes `HTOBJECT` — the code Windows
        // reserves for exactly that, "an object in the non-client area", and
        // the one code `DefWindowProc` attaches no behavior of its own to. It
        // is only ever returned while the pill is a BUTTON: `caption_layout`
        // gives a quiet pill no hit box, so a quiet one never reaches here and
        // stays draggable titlebar.
        .pill => w32.HTOBJECT,
    };
}

/// Which caption button a non-client mouse message is over, from the hit-test
/// code Windows already computed for us in `wparam`.
pub fn captionButtonFor(code: usize) ?caption_layout.Button {
    return switch (@as(isize, @bitCast(code))) {
        w32.HTOBJECT => .pill,
        w32.HTSYSMENU => .overflow,
        w32.HTMINBUTTON => .minimize,
        w32.HTMAXBUTTON => .maximize,
        w32.HTCLOSE => .close,
        else => null,
    };
}

/// `WM_NCMOUSEMOVE`: hover feedback for the caption buttons.
pub fn handleNcMouseMove(self: *Window, wparam: usize) void {
    const hwnd = self.hwnd orelse return;
    if (!self.customCaption()) return;

    // TME_NONCLIENT, not the strip's plain TME_LEAVE. The band's PIXELS are
    // client, but its mouse messages are non-client (that is what returning
    // HTCAPTION & co. from the hit test does), so a plain TME_LEAVE never
    // fires and the last hovered button stays lit forever.
    if (!self.tracking_nc_mouse) {
        var tme = w32.TRACKMOUSEEVENT{
            .cbSize = @sizeOf(w32.TRACKMOUSEEVENT),
            .dwFlags = w32.TME_LEAVE | w32.TME_NONCLIENT,
            .hwndTrack = hwnd,
            .dwHoverTime = 0,
        };
        _ = w32.TrackMouseEvent(&tme);
        self.tracking_nc_mouse = true;
    }

    const hovered = captionButtonFor(wparam);
    if (hovered == self.caption_hover) return;
    self.caption_hover = hovered;
    // Under the hover hold (below) no tooltip is armed: the held hover lives
    // on a ghost on the input desktop, and a tip is a window of its own that
    // would pop up over whatever the person at the desk is doing.
    if (!holdCaptionHover()) {
        self.pillTipOnHoverChange(hovered);
        self.buttonTipOnHoverChange(hovered);
    }
    self.invalidateCaption();
}

/// `GHOZTTY_COMP_CHROME_HOLD_HOVER` (T2547, debug builds only): the caption
/// hover survives `WM_NCMOUSELEAVE`. `TrackMouseEvent` watches the REAL cursor,
/// so a posted `WM_NCMOUSEMOVE` on a window the pointer is not over is undone
/// within a frame and the hovered band is never painted (the T209 lesson).
/// scripts\comp-desk-onscreen.ps1 holds it so the hovered band can be filmed
/// through the compositor and scored against GDI's.
pub fn holdCaptionHover() bool {
    return chrome_comp.debugKnob("GHOZTTY_COMP_CHROME_HOLD_HOVER");
}

/// `WM_NCMOUSELEAVE`: the pointer left the non-client area entirely.
///
/// Clears the HOVER only. `caption_pressed` deliberately survives, for the
/// same reason a native button's does: press-and-drag-off then back on is one
/// click, not a cancelled one, and the release is where the decision is made
/// (`handleNcLButtonUp` fires only when the codes match). Clearing it here
/// also made the buttons unclickable outright whenever the real pointer was
/// not sitting on the window — `TrackMouseEvent` watches the REAL cursor, so
/// on a background test desktop the leave lands within one frame of the arm,
/// between the press and the release (T233's lesson, in a new place).
pub fn handleNcMouseLeave(self: *Window) void {
    self.tracking_nc_mouse = false;
    self.tipHideFor(.pill);
    self.tipHideFor(.button);
    if (self.caption_hover == null) return;
    if (holdCaptionHover()) return;
    self.caption_hover = null;
    self.invalidateCaption();
}

/// A left-button release anywhere in the CLIENT area ends a caption press
/// that never came back to the caption. Without this the press would latch
/// until the next caption click, and that click would fire the LATCHED
/// button rather than the one under the pointer.
pub fn clearCaptionPress(self: *Window) void {
    if (self.caption_pressed == null) return;
    self.caption_pressed = null;
    self.invalidateCaption();
}

/// `WM_NCLBUTTONDOWN` on a caption button. Returns true when consumed.
///
/// Consuming it matters for more than the visuals: `DefWindowProc` would
/// enter its own modal button-tracking loop for HTMINBUTTON/HTMAXBUTTON/
/// HTCLOSE and try to paint system buttons that no longer exist.
pub fn handleNcLButtonDown(self: *Window, wparam: usize) bool {
    if (!self.customCaption()) return false;
    const btn = captionButtonFor(wparam) orelse return false;
    // A press is an answer to "what is this" — the pill's tooltip (T1417)
    // has nothing left to add, the same as a click on a tab. Nor has a
    // button's name (T1733) once the button has been pressed.
    self.tipHideFor(.pill);
    self.tipHideFor(.button);

    // A menu button opens on PRESS, not on release — every Windows menu bar
    // does, and so does the strip's own "≡", which this button duplicates.
    // `openMenuBar` blocks in `TrackPopupMenuEx` and the popup swallows the
    // matching release, so there is no press state to arm and nothing to
    // clear afterwards. Nothing touches `self` after this call: a menu
    // command can be Close Window, which frees this allocation.
    if (btn == .overflow) {
        self.openMenuBarAt(.caption);
        return true;
    }

    self.caption_pressed = btn;
    // Deliberately does NOT set `caption_hover`. Hover belongs to
    // `WM_NCMOUSEMOVE` alone; setting it here latched a hover fill that
    // nothing cleared once the press ended, because the only thing that
    // clears hover is the pointer moving — and the pointer had never
    // reported being there in the first place.
    self.invalidateCaption();
    return true;
}

/// `WM_NCLBUTTONUP`: fire the command only if the release lands on the same
/// button the press did.
pub fn handleNcLButtonUp(self: *Window, wparam: usize) bool {
    if (!self.customCaption()) return false;
    const pressed = self.caption_pressed orelse return false;
    self.caption_pressed = null;
    self.invalidateCaption();

    const released = captionButtonFor(wparam) orelse return true;
    if (released != pressed) return true;

    const hwnd = self.hwnd orelse return true;
    // Through WM_SYSCOMMAND rather than ShowWindow/DestroyWindow directly, so
    // the window goes down exactly the path the system buttons used: the same
    // close confirmation, the same animation, the same accessibility events.
    const cmd: usize = switch (caption_layout.command(pressed, w32.IsZoomed(hwnd) != 0)) {
        .minimize => w32.SC_MINIMIZE,
        .maximize => w32.SC_MAXIMIZE,
        .restore => w32.SC_RESTORE,
        .close => blk: {
            // Shift is read HERE, at the release that fires the close (T1806),
            // never when the posted close is processed — the user may have let
            // go of it by then.
            if (w32.GetKeyState(w32.VK_SHIFT) < 0) {
                _ = w32.PostMessageW(hwnd, WM_APP_SHIFT_CLOSE, 0, 0);
                return true;
            }
            break :blk w32.SC_CLOSE;
        },
        // The "…" never arms a press (it opened on the way down), so its
        // release has nothing to fire. Handled rather than `unreachable`: a
        // stray release is a message-ordering accident, not a bug worth
        // crashing a terminal over.
        .menu => return true,
        // The connection pill. WHAT it does is asked of the LIVE state rather
        // than trusted from the press, because the ladder runs on a timer and
        // the link can come back between the two — a release that fired
        // `manualReconnect` on a window that had just reconnected would tear
        // down a working transport to rebuild it.
        .pill => {
            switch (remote_pill.clickAction(self.remotePillMode())) {
                .reconnect => RemoteReconnect.manualReconnect(self.app, self),
                .activity => self.openActivityMonitor(),
            }
            return true;
        },
    };
    _ = w32.PostMessageW(hwnd, w32.WM_SYSCOMMAND, cmd, 0);
    return true;
}

/// The title font's em in physical pixels — literally the number
/// `createTabFont` hands `CreateFontW`, so the spinner cell (T60) scales with
/// the font it is measured and drawn in rather than with a constant that
/// happens to agree at 100%.
///
/// The size comes from `title_font.em`, which is the type ramp's body role
/// (T584). It used to be a bare `16.0 * self.scale` here AND a second copy of
/// the same literal in `createTabFont` — a size that is not on the ramp,
/// spelled twice, on the app's most-looked-at chrome.
pub fn titleFontEm(self: *Window) i32 {
    return title_font.em(self.scale);
}

/// Measure a title the way `drawTitleText` will paint it (T60): a leading
/// spinner glyph occupies a fixed-width cell instead of contributing its own
/// per-frame advance.
///
/// Anything that sizes a box around a title has to come through here rather
/// than measuring the raw string — a tab measured one way and painted the
/// other is sized for a layout it does not use, which is the T235 inverse
/// (`preferredWidth`/`titleRect`) breaking from the outside.
/// Plain extent of `text` in the DC's current font; 0 for an empty string.
pub fn textWidth(hdc: w32.HDC, text: []const u16) i32 {
    if (text.len == 0) return 0;
    var size: w32.SIZE = undefined;
    if (w32.GetTextExtentPoint32W(hdc, text.ptr, @intCast(text.len), &size) == 0) return 0;
    return size.cx;
}

pub fn measureTitleText(hdc: w32.HDC, title: []const u16, em: i32) i32 {
    if (title.len == 0) return 0;
    const s = title_spinner.forPaint(title);
    const rest: []const u16 = if (s) |sp| title[sp.rest..] else title;
    var w: i32 = 0;
    if (rest.len > 0) {
        var size: w32.SIZE = undefined;
        if (w32.GetTextExtentPoint32W(hdc, rest.ptr, @intCast(rest.len), &size) != 0) {
            w = size.cx;
        }
    }
    if (s != null) w += title_spinner.cellWidth(em);
    return w;
}

/// Draw a window/tab title into `rect` (T60).
///
/// An ordinary title is one `DrawTextW`, exactly as before. A title that
/// leads with an animated glyph is two: the glyph CENTERED in a fixed-width
/// cell at the left, and the rest of the string starting at that cell's right
/// edge — so the spinner animates in place and no frame of it can move the
/// text, the tab, the "+" or the tabs after it.
pub fn drawTitleText(hdc: w32.HDC, title: []const u16, rect: w32.RECT, em: i32, flags: u32) void {
    if (title.len == 0) return;
    const s = title_spinner.forPaint(title) orelse {
        var r = rect;
        _ = w32.DrawTextW(hdc, title.ptr, @intCast(title.len), &r, flags);
        return;
    };

    const cell = title_spinner.cellWidth(em);
    var gr = w32.RECT{
        .left = rect.left,
        .top = rect.top,
        .right = @min(rect.left + cell, rect.right),
        .bottom = rect.bottom,
    };
    if (gr.right > gr.left) {
        // No DT_END_ELLIPSIS: a glyph that overruns its cell is meant to
        // overhang into the gap before the text (see `cellWidth`), and an
        // ellipsized spinner would read as a rendering bug.
        _ = w32.DrawTextW(
            hdc,
            title.ptr,
            @intCast(s.glyph_len),
            &gr,
            w32.DT_CENTER | w32.DT_VCENTER | w32.DT_SINGLELINE | w32.DT_NOPREFIX,
        );
    }

    var tr = w32.RECT{
        .left = rect.left + cell,
        .top = rect.top,
        .right = rect.right,
        .bottom = rect.bottom,
    };
    if (tr.right <= tr.left) return;
    const rest = title[s.rest..];
    _ = w32.DrawTextW(hdc, rest.ptr, @intCast(rest.len), &tr, flags);
}

/// Paint the caption band: background, window title, and the three system
/// buttons (T254).
///
/// Double-buffered like the strip. Same background color as the strip on
/// purpose — the two are one continuous chrome surface, and T205 will merge
/// them into one row entirely.
pub fn paintCaption(self: *Window, hdc_screen: w32.HDC) void {
    const hwnd = self.hwnd orelse return;
    const cap_h = self.captionHeight();
    if (cap_h <= 0) return;

    var client_rect: w32.RECT = undefined;
    if (w32.GetClientRect(hwnd, &client_rect) == 0) return;
    const client_w = client_rect.right - client_rect.left;
    if (client_w <= 0) return;

    const m = self.captionMetrics();
    const l = caption_layout.layout(m, client_w, self.captionPill());

    // A DIB section, so a glass band (T1886) can be written as pixels; GDI
    // draws the title and the buttons on top of the same memory. Kept across
    // paints (T2987): every pixel is rewritten below, so nothing stale shows.
    const mem_dc = self.caption_buf.ensure(hdc_screen, client_w, cap_h) orelse return;
    const pixels: []u32 = self.caption_buf.px;
    paint_probe.painter(.caption, self.caption_buf.builds);

    // Same source as the strip's band: `chromePalette().bar`. Not a second
    // constant and no longer a second derivation — a caption that shaded from
    // its own number would be a visibly different grey one row above the
    // strip, which is what `background + 20` computed here and there used to
    // risk on every edit.
    const pal = self.chromePalette();
    const cap_r: u8 = pal.bar.r;
    const cap_g: u8 = pal.bar.g;
    const cap_b: u8 = pal.bar.b;

    // With glass panes the band is the desk under it (T1886); written as
    // pixels either way, so nothing GDI draws next can race the fill.
    if (!self.glassChromeBand(pixels, client_w, cap_h, 0, pal)) {
        @memset(pixels, (@as(u32, cap_r) << 16) | (@as(u32, cap_g) << 8) | cap_b);
    }

    // --- Title ---
    if (!l.title.isEmpty()) {
        var title_buf: [256]u16 = undefined;
        const n = w32.GetWindowTextW(hwnd, &title_buf, title_buf.len);
        if (n > 0) {
            const old_font = if (self.tab_font) |f| w32.SelectObject(mem_dc, f) else null;
            defer if (old_font) |f| {
                _ = w32.SelectObject(mem_dc, f);
            };
            _ = w32.SetBkMode(mem_dc, w32.TRANSPARENT);
            // Matches the ACTIVE tab's label, for the same reason the
            // background matches the strip's: one chrome surface, one text
            // color. A caption that picked its own grey would read as a
            // different app's titlebar.
            _ = w32.SetTextColor(mem_dc, w32.RGB(pal.text.r, pal.text.g, pal.text.b));
            drawTitleText(
                mem_dc,
                title_buf[0..@intCast(n)],
                stripRect(l.title),
                self.titleFontEm(),
                w32.DT_LEFT | w32.DT_VCENTER | w32.DT_SINGLELINE | w32.DT_END_ELLIPSIS,
            );
        }
    }

    // --- Buttons ---
    // The "…" through `chrome_button_paint`, the same one path the strip's
    // "+", "≡" and "×" go through (T4549); the system trio keeps its native
    // slabs, the design system's single documented exception.
    const buttons = [_]struct {
        b: caption_layout.Button,
        rect: caption_layout.Rect,
        glyph: icon_button.Glyph,
    }{
        .{ .b = .overflow, .rect = l.overflow, .glyph = .overflow },
        .{ .b = .minimize, .rect = l.minimize, .glyph = .minimize },
        .{
            .b = .maximize,
            .rect = l.maximize,
            .glyph = if (w32.IsZoomed(hwnd) != 0) .restore else .maximize,
        },
        .{ .b = .close, .rect = l.close, .glyph = .close },
    };
    for (buttons) |btn| {
        const state: icon_button.State = if (self.caption_pressed == btn.b)
            .pressed
        else if (btn.b == .overflow and self.menu_open)
            // Stays lit for the life of the popup, the Windows menu-button
            // idiom the strip's "≡" already follows. Without it the button
            // goes dark the instant the menu it opened appears.
            .active
        else if (self.caption_hover == btn.b)
            .hover
        else
            .normal;

        // The split T496 draws the line on: the "…" is OURS, so it paints
        // the app's rounded-square icon button; the system trio is the OS's,
        // so it paints native Win11 slabs. Edge and Explorer make the same
        // split between their own controls and the caption trio.
        if (btn.b == .overflow) {
            // The shared chrome button (T4549): grey at rest like the strip's
            // "+" and "≡" beside it. It used to take the PRIMARY text colour,
            // the one button in the row brighter than its neighbours.
            chrome_button_paint.paint(mem_dc, m.ib.scale, btn.rect, btn.glyph, .{
                .state = switch (state) {
                    .normal => .normal,
                    .hover => .hover,
                    .pressed => .pressed,
                    .active => .active,
                },
                .surface = .{ .color = pal.bar, .accent = pal.accent },
            });
            // The pending-update badge (T1673). On a merged-chrome window the
            // strip's "≡" rect is zero and THIS is the only host the menu has,
            // so the mark has to be paintable in both places or it is a mark
            // half the windows on the box never show.
            self.paintUpdateDot(mem_dc, m.ib, btn.rect, .{ .r = cap_r, .g = cap_g, .b = cap_b });
        } else {
            paintCaptionSlab(mem_dc, m.ib, btn.rect, btn.glyph, state, pal);
        }
    }

    // The connection pill, left of that cluster. After the buttons because it
    // is the newest thing in the band and painting order here is arbitrary —
    // the rects are disjoint by construction (`captionButtonHitBoxesNeverOverlap`
    // and its pill sibling).
    self.paintRemotePill(mem_dc, l);

    // Merged (T205), the caption owns only `[band_left, client_w)` of the row —
    // the tab strip paints the rest, and blitting the full width here would
    // erase the tabs on every caption repaint (a hover on close would blank
    // them). Both painters fill the identical chrome background, so the seam
    // itself is invisible; what this buys is that the two BitBlts are disjoint
    // and their ORDER stops mattering.
    const blit_x = l.band_left;
    const blit_w = client_w - blit_x;
    if (blit_w <= 0) return;
    _ = w32.BitBlt(hdc_screen, blit_x, 0, blit_w, cap_h, mem_dc, blit_x, 0, w32.SRCCOPY);
}

/// Paint the remote connection pill (T367) into the caption band.
///
/// One capsule, three presentations, all resolved by `remote_pill`: this
/// function only turns rects and colors into GDI calls. The capsule is filled
/// as a region rather than a `RoundRect` for the same reason
/// `paintIconButton` is — no pen to reconcile, and it composes with a clip the
/// caller may already hold.
pub fn paintRemotePill(self: *Window, mem_dc: w32.HDC, l: caption_layout.Layout) void {
    if (l.pill.isEmpty()) return;
    const pm = remote_pill.Metrics.init(self.scale);
    const mode = self.remotePillMode();
    const pal = self.chromePalette();

    // Every state lights, because every state with a machine behind it is a
    // button (T610). A pill with no machine to act on is not, and `captionPill`
    // has already kept it out of the hit test, so no hover can reach it.
    const state: icon_button.State = if (self.caption_pressed == .pill)
        .pressed
    else if (self.caption_hover == .pill)
        .hover
    else
        .normal;

    const ink = remote_pill.ink(pal.bar, pal, mode, state);
    var label_buf: [remote_pill.label_cap]u8 = undefined;
    const parts = remote_pill.parts(&label_buf, self.reconnect.ladder, self.machineDisplayName());
    const inner = remote_pill.layout(
        pm,
        l.pill,
        mode,
        self.measurePillLabel(parts.name),
        self.measurePillLabel(parts.status),
    );
    if (inner.mark.isEmpty()) return;

    // The capsule.
    if (w32.CreateRoundRectRgn(
        l.pill.left,
        l.pill.top,
        l.pill.right + 1,
        l.pill.bottom + 1,
        pm.radius * 2,
        pm.radius * 2,
    )) |rgn| {
        defer _ = w32.DeleteObject(rgn);
        if (w32.CreateSolidBrush(w32.RGB(ink.fill.r, ink.fill.g, ink.fill.b))) |brush| {
            defer _ = w32.DeleteObject(@ptrCast(brush));
            _ = w32.FillRgn(mem_dc, rgn, @ptrCast(brush));
        }
    }

    // The mark: a status dot, or the shared refresh glyph on the button.
    switch (remote_pill.mark(mode)) {
        .dot => {
            const d = inner.mark;
            // A round rect whose ellipse is the box IS a circle, and it is the
            // one fill primitive the rest of the chrome already uses — an
            // `Ellipse` here would need a pen selected and would draw a
            // one-pixel outline nobody asked for.
            if (w32.CreateRoundRectRgn(
                d.left,
                d.top,
                d.right + 1,
                d.bottom + 1,
                d.width(),
                d.height(),
            )) |rgn| {
                defer _ = w32.DeleteObject(rgn);
                if (w32.CreateSolidBrush(w32.RGB(ink.mark.r, ink.mark.g, ink.mark.b))) |brush| {
                    defer _ = w32.DeleteObject(@ptrCast(brush));
                    _ = w32.FillRgn(mem_dc, rgn, @ptrCast(brush));
                }
            }
        },
        .refresh => icon_paint.glyph(
            mem_dc,
            pm.ib,
            inner.mark,
            .refresh,
            w32.RGB(ink.mark.r, ink.mark.g, ink.mark.b),
        ),
    }

    // The label, in its two halves. They are drawn separately and not as one
    // string because `DT_END_ELLIPSIS` cuts the FAR end, and the far end here is
    // the status — the half a squeezed pill most needs to keep (D93). `layout`
    // has already decided who gave way; each half just fills the box it was
    // given, ellipsizing its own characters.
    const old_font = if (self.pill_font) |f| w32.SelectObject(mem_dc, f) else null;
    defer if (old_font) |f| {
        _ = w32.SelectObject(mem_dc, f);
    };
    _ = w32.SetBkMode(mem_dc, w32.TRANSPARENT);
    _ = w32.SetTextColor(mem_dc, w32.RGB(ink.text.r, ink.text.g, ink.text.b));
    drawPillText(mem_dc, inner.name, parts.name);
    drawPillText(mem_dc, inner.status, parts.status);
}

/// One half of the pill's label, tail-ellipsized into `box`. A no-op for an
/// empty box or an empty string, which is how a connected pill draws no status
/// and a nameless window draws no name without either caller asking.
pub fn drawPillText(mem_dc: w32.HDC, box: remote_pill.Rect, text: []const u8) void {
    if (box.isEmpty() or text.len == 0) return;
    var wide: [remote_pill.label_cap]u16 = undefined;
    const n = std.unicode.utf8ToUtf16Le(&wide, text) catch return;
    if (n == 0) return;
    var tr = stripRect(box);
    _ = w32.DrawTextW(
        mem_dc,
        &wide,
        @intCast(n),
        &tr,
        w32.DT_LEFT | w32.DT_VCENTER | w32.DT_SINGLELINE | w32.DT_END_ELLIPSIS,
    );
}

/// Paint one NATIVE caption slab — minimize, maximize/restore or close — the
/// way Windows 11 draws its own (T496): a rectangular hover/pressed fill
/// covering the whole slab (square corners, no inset), the glyph centered in
/// it. At rest the slab is bare band background, exactly like the OS's.
///
/// Close keeps Windows' red hover: every Windows user reads the red as "this
/// one is destructive", and the glyph flips to `on_danger` on it, which
/// clears 4.5:1 against #C42B1C. `danger` comes from the palette rather than
/// a literal spelled here, so this fill and the tab strip's close-hover glyph
/// are the same red. Minimize/maximize shade the bar color through the shared
/// `fillDelta`, so their hover strength matches every other chrome button.
pub fn paintCaptionSlab(
    mem_dc: w32.HDC,
    ib: icon_button.Metrics,
    slab: caption_layout.Rect,
    glyph: icon_button.Glyph,
    state: icon_button.State,
    pal: chrome_theme.Palette,
) void {
    const red = glyph == .close;
    if (icon_button.paintsFill(state)) {
        const color = if (red) blk: {
            // Pressed firms up the way every other button does, just from
            // the danger base instead of the bar.
            const d: i32 = if (state == .pressed) -25 else 0;
            break :blk w32.RGB(
                icon_button.shadeChannel(pal.danger.r, d),
                icon_button.shadeChannel(pal.danger.g, d),
                icon_button.shadeChannel(pal.danger.b, d),
            );
        } else blk: {
            const d = icon_button.fillDelta(state, true);
            break :blk w32.RGB(
                icon_button.shadeChannel(pal.bar.r, d),
                icon_button.shadeChannel(pal.bar.g, d),
                icon_button.shadeChannel(pal.bar.b, d),
            );
        };
        var rect = w32.RECT{
            .left = slab.left,
            .top = slab.top,
            .right = slab.right,
            .bottom = slab.bottom,
        };
        if (w32.CreateSolidBrush(color)) |brush| {
            defer _ = w32.DeleteObject(@ptrCast(brush));
            _ = w32.FillRect(mem_dc, &rect, @ptrCast(brush));
        }
    }

    const lit = red and icon_button.paintsFill(state);
    const glyph_color = if (lit)
        w32.RGB(pal.on_danger.r, pal.on_danger.g, pal.on_danger.b)
    else
        w32.RGB(pal.text.r, pal.text.g, pal.text.b);
    // The whole slab is the glyph's target: the mark centers in it on both
    // axes, which is all "centered in a 46-wide slab" means.
    icon_paint.glyph(mem_dc, ib, slab, glyph, glyph_color);
}

/// WM_PAINT: one BeginPaint/EndPaint cycle covering both the tab bar and
/// (when hero mode is active) the owner-painted carousel column.
pub fn paintWindow(self: *Window) void {
    const hwnd = self.hwnd orelse return;

    // T1405: counted HERE and not in `WM_PRINTCLIENT`, because a frame the
    // camera asked for is the one thing that must not read as the window
    // repainting itself. See `paint_probe.zig`.
    paint_probe.record(.window);
    // T2508: a lost device is noticed here and the host rebuilt.
    const rebuilds_before: ?u32 = if (self.chrome_host) |h| h.epoch else null;
    chrome_comp.poll(&self.chrome_host);
    // T2553: a rebuilt host lost every pane visual; re-adopt them.
    const rebuilds_after: ?u32 = if (self.chrome_host) |h| h.epoch else null;
    if (rebuilds_before != null and !std.meta.eql(rebuilds_before, rebuilds_after)) self.resyncPaneTree();

    // T4426: with no surface the paint DC's clip box AND rcPaint are empty, so
    // what this paint means is the update rect, read before BeginPaint takes it.
    var update: w32.RECT = .{ .left = 0, .top = 0, .right = 0, .bottom = 0 };
    if (self.noredir) _ = w32.GetUpdateRect(hwnd, &update, 0);
    var ps: w32.PAINTSTRUCT = undefined;
    const hdc_screen = w32.BeginPaint(hwnd, &ps) orelse return;
    defer _ = w32.EndPaint(hwnd, &ps);
    if (self.noredir) self.noredir_paint = .{ .dc = @ptrCast(hdc_screen), .box = @bitCast(update) };
    defer self.noredir_paint = .{};

    // T2448: a paint between two glide frames is time the glide waits for.
    var t = if (self.drag_perf_on and self.dragging_split) std.time.Timer.start() catch null else null;
    self.paintChromeInto(hdc_screen);
    if (t) |*tt| {
        self.drag_wm_paints +|= 1;
        self.drag_wm_paint_us +|= tt.read() / std.time.ns_per_us;
    }
}

/// Every owner-painted pixel of the window chrome, into whichever DC it is
/// handed — the paint cycle's own, or a caller's under WM_PRINTCLIENT.
/// Alpha-correct on a translucent window (T1787).
/// `GetClipBox` as a chrome paint means it, with or without a surface (T4426).
pub fn clipBox(self: *const Window, dc: w32.HDC, out: *w32.RECT) i32 {
    const kind = w32.GetClipBox(dc, out);
    if (!self.noredir or kind != paint_clip.NULLREGION) return kind;
    const p = self.noredir_paint;
    const paint_box: ?paint_clip.Rect = if (p.dc == @as(?*anyopaque, @ptrCast(dc))) p.box else null;
    var rgn_box: w32.RECT = .{ .left = 0, .top = 0, .right = 0, .bottom = 0 };
    var rgn_kind: i32 = paint_clip.ERROR; // a GetDCEx DC's own clip (IntersectClipRect)
    if (paint_box == null) if (w32.CreateRectRgn(0, 0, 0, 0)) |rgn| {
        defer _ = w32.DeleteObject(rgn);
        if (w32.GetClipRgn(dc, rgn) == 1) rgn_kind = w32.GetRgnBox(rgn, &rgn_box);
    };
    const r = paint_clip.resolve(true, kind, @bitCast(out.*), paint_box, if (rgn_kind > paint_clip.NULLREGION) .{ .kind = rgn_kind, .box = @bitCast(rgn_box) } else null);
    out.* = @bitCast(r.box);
    return r.kind;
}

/// The window DC for a chrome paint made outside the paint cycle - a layout's
/// band pass, a hero or zoom repaint, a light's tick. Use it, never a bare
/// `GetDC`, for anything that reaches `clipBox`: with no surface a bare DC
/// reaches nothing (T4430, T4505; `chrome_dc.zig`). Release with `ReleaseDC`.
pub fn chromeDc(self: *const Window, hwnd: w32.HWND) ?w32.HDC {
    return chrome_dc.clientClipped(hwnd, self.noredir);
}

pub fn paintChromeInto(self: *Window, hdc_screen: w32.HDC) void {
    self.paintAlphaCorrect(hdc_screen, paintChromeRaw);
}

pub fn paintChromeRaw(self: *Window, hdc_screen: w32.HDC) void {
    // One grid for every band this paint draws (T2994).
    self.beginPaintGrid();
    defer self.endPaintGrid();
    // T2543: with a chrome host the caption band paints into its mirror, and
    // `captionBandFinish` sends it on once this paint knows where the desk is.
    const band_dc = self.captionBandTarget(hdc_screen);
    const cap_was_live = if (self.chrome_host) |*h| h.capLive() else false;
    if (band_dc != null) self.chrome_host.?.beginBatch();
    // T2987: each band painter runs only when this paint's clip reaches the
    // band it blits. A pane-area or divider invalidation used to rebuild the
    // whole caption and re-lay out every tab for pixels the clip then threw
    // away. Into the mirror, a skip leaves the band as the mirror last held
    // it, so it is only allowed while the mirror holds the last paint.
    const reach = self.chromeBandReach(hdc_screen);
    const may_skip = band_dc == null or self.caption_mirror.valid;
    if (!may_skip or reach.caption) self.paintCaption(band_dc orelse hdc_screen);
    if (!may_skip or reach.strip) self.paintTabBar(band_dc orelse hdc_screen);
    // Painted straight to the window, the mirror missed this paint's pixels.
    self.caption_mirror.valid = band_dc != null;
    defer if (band_dc != null) self.captionBandFinish(hdc_screen, cap_was_live);
    // Dividers are part of the paint cycle (T155). BeginPaint clips to the
    // invalid region, so this covers an exposed band; the post-layout
    // GetDC pass in layoutSplits is what updates a band that MOVED without
    // anything invalidating the old spot.
    // The flat style's own pixels go to its desk visual when it has one
    // (T2545), the strips with them.
    const flat = self.flatPass(hdc_screen, paintFlatBands, true);
    if (!flat) self.paintDividers(hdc_screen);
    // The desk on the compositor (T2544): the headers and a hero tab's
    // carousel paint its overlay, over this paint's clip.
    const overlay = self.overlayRoute();
    if (overlay) {
        var box: w32.RECT = undefined;
        const clip: ?chrome_comp.Rect = if (self.clipBox(hdc_screen, &box) != 0)
            .{ .left = box.left, .top = box.top, .right = box.right, .bottom = box.bottom }
        else
            null;
        self.overlayPass(hdc_screen, clip, false, paintOverDesk);
    }
    // Pane headers ride the same cycle as the dividers (T1530): both are
    // window-owned pixels in the band between children. The flat desk drew
    // them with its bands (T4427).
    if (!overlay and !flat) self.paintRearrangeHeaders(hdc_screen);
    // So are the strips of tucked panes (T2109).
    if (!flat) self.paintStackStrips(hdc_screen);
    if (!overlay and self.tab_count > 0 and self.tab_hero_active[self.active_tab]) {
        HeroCarousel.paint(self, hdc_screen);
        // While a selection slide runs every hero HWND is hidden and the
        // hero region is owner-painted (outgoing/incoming snapshots).
        if (self.heroSlidePainted()) HeroCarousel.paintSlide(self, hdc_screen);
    }
}

/// Which of the two band painters this paint's clip reaches (T2987). The bands
/// are the painters' own BLIT rects, derived the way each painter derives them
/// - merged (T205), the caption owns `[band_left, client_w)` of the row and
/// the strip `[0, band_left)` - so a hover on the caption cluster no longer
/// re-lays out the tab run, and a skip can never hide pixels a painter would
/// have put on screen.
pub fn chromeBandReach(self: *Window, hdc: w32.HDC) struct { caption: bool, strip: bool } {
    const hwnd = self.hwnd orelse return .{ .caption = true, .strip = true };
    var client: w32.RECT = undefined;
    if (w32.GetClientRect(hwnd, &client) == 0) return .{ .caption = true, .strip = true };
    const client_w = client.right - client.left;

    var box: w32.RECT = undefined;
    const clip: ?chrome_comp.Rect = if (self.clipBox(hdc, &box) != 0)
        .{ .left = box.left, .top = box.top, .right = box.right, .bottom = box.bottom }
    else
        null;

    const cap_h = self.captionHeight();
    const caption = cap_h > 0 and client_w > 0 and chrome_comp.reaches(clip, .{
        .left = caption_layout.layout(self.captionMetrics(), client_w, self.captionPill()).band_left,
        .top = 0,
        .right = client_w,
        .bottom = cap_h,
    });

    const bar_h = self.tabBarHeight();
    const strip_right = if (self.mergedChrome()) blk: {
        const l = self.captionLayout() orelse break :blk client_w;
        break :blk @min(l.band_left, client_w);
    } else client_w;
    const strip = bar_h > 0 and chrome_comp.reaches(clip, .{
        .left = 0,
        .top = self.tabBarTop(),
        .right = strip_right,
        .bottom = self.tabBarTop() + bar_h,
    });
    return .{ .caption = caption, .strip = strip };
}

/// Where this paint's caption band goes (T2543): the mirror's DC when the
/// window has a chrome host that can carry the desk, else null and the band
/// paints the window as it always has. Never under `WM_PRINTCLIENT` (the
/// caller's DC wants the pixels) or on a translucent window (its band is
/// alpha-resolved with the rest of the chrome, T2541).
pub fn captionBandTarget(self: *Window, hdc: w32.HDC) ?w32.HDC {
    const host = if (self.chrome_host) |*h| h else return null;
    const dc: ?w32.HDC = blk: {
        if (self.translucent or self.desk_printing or !host.deskAvailable()) break :blk null;
        const hwnd = self.hwnd orelse break :blk null;
        var rc: w32.RECT = undefined;
        if (w32.GetClientRect(hwnd, &rc) == 0) break :blk null;
        break :blk self.caption_mirror.ensure(hdc, rc.right - rc.left, self.chromeHeight());
    };
    // No band to carry (no caption, no strip): nothing stays up for it.
    if (dc == null and !self.desk_printing) host.capHide();
    return dc;
}

/// The painted mirror, on: into the caption visual by this paint's dirty
/// rect while the desk is up, else into the window. Then the batch's one
/// commit, so the band and the desk land in the same frame.
pub fn captionBandFinish(self: *Window, hdc: w32.HDC, cap_was_live: bool) void {
    const host = if (self.chrome_host) |*h| h else return;
    const m = &self.caption_mirror;
    // GDI batches; its writes must be in the bits before they are read.
    _ = w32.GdiFlush();
    var box: w32.RECT = undefined;
    const clip: chrome_comp.Rect = if (self.clipBox(hdc, &box) != 0)
        .{ .left = box.left, .top = box.top, .right = box.right, .bottom = box.bottom }
    else
        .{ .left = 0, .top = 0, .right = m.w, .bottom = m.h };
    if (host.deskLive() and !host.cap_failed) {
        host.capUpload(m.px, m.w, m.h, clip) catch {
            const f = chrome_comp.Host.lastFailure();
            log.warn("chrome caption visual failed at {s}: hr=0x{x:0>8}; caption stays GDI", .{ f.stage, chrome_comp.hex(f.hr) });
            host.cap_failed = true;
            host.capHide();
            self.blitCaptionBandWhole();
        };
    } else if (cap_was_live) {
        // The band just came off the compositor, and the window's own band
        // was never painted while it was up: all of it, not just the clip.
        self.blitCaptionBandWhole();
    } else if (chrome_comp.bandDirty(clip, m.w, m.h)) |d| {
        _ = w32.BitBlt(hdc, d.left, d.top, d.right - d.left, d.bottom - d.top, m.dc.?, d.left, d.top, w32.SRCCOPY);
    }
    host.flush() catch self.deskVisualFailed();
}

/// The whole mirror into the window, outside any paint's clip. Children in
/// the band (the rename box) are clipped out.
pub fn blitCaptionBandWhole(self: *Window) void {
    const hwnd = self.hwnd orelse return;
    const src = self.caption_mirror.dc orelse return;
    const dc = w32.GetDCEx(hwnd, null, w32.DCX_CACHE | w32.DCX_CLIPSIBLINGS | w32.DCX_CLIPCHILDREN) orelse return;
    defer _ = w32.ReleaseDC(hwnd, dc);
    _ = w32.BitBlt(dc, 0, 0, self.caption_mirror.w, self.caption_mirror.h, src, 0, 0, w32.SRCCOPY);
}

/// Light a strip button ("+" or "≡") the way Windows 11 does: a rounded rect
/// inset inside the hit box, not a full-bleed square across it (T202).
/// Paint the pending-update badge over a menu button that has just been drawn
/// (T1673).
///
/// `box` is the button's HIT box — the same rect `paintIconButton` was handed
/// — so the badge lands on the square that was actually painted, whichever of
/// the two hosts is carrying the menu today.
///
/// The ring is the band color, not a shade of it: the dot sits on the ≡ glyph's
/// top bar, and without a hole punched around it the two marks merge into one
/// smudge at 1.0x. Every badged menu button in Windows' own shell does the
/// same thing.
///
/// Draws nothing when nothing is pending, and nothing when the button is too
/// small to hold the badge without clipping — the menu row is what carries the
/// meaning in words, and it is there either way.
pub fn paintUpdateDot(
    self: *Window,
    mem_dc: w32.HDC,
    ib: icon_button.Metrics,
    box: icon_button.Rect,
    band: color_math.Rgb,
) void {
    if (box.isEmpty()) return;
    const pending = self.app.pendingUpdate() orelse return;
    const dot = update_badge.dotRect(icon_button.targetBox(ib, box), self.scale);
    if (dot.isEmpty()) return;

    const m = update_badge.Metrics.init(self.scale);
    const ink = update_badge.dotColor(band, pending.urgency);
    if (self.painted_update_urgency != pending.urgency) {
        // The colour the user can actually see changed. Logged at the paint,
        // not at the decision, because the defect this watches for (T1674) is
        // a rung that was due and never reached the screen.
        log.info("update badge painted {t} for win-v{s}", .{ pending.urgency, pending.version });
        self.painted_update_urgency = pending.urgency;
    }

    // The band-colored moat first, then the dot inside it.
    fillEllipse(mem_dc, .{
        .left = dot.left - m.ring,
        .top = dot.top - m.ring,
        .right = dot.right + m.ring,
        .bottom = dot.bottom + m.ring,
    }, band);
    fillEllipse(mem_dc, dot, ink);
}

/// A filled circle in `color`, no outline of its own — the pen matches the
/// brush so the rim cannot read as a second color at fractional scales.
pub fn fillEllipse(hdc: w32.HDC, r: icon_button.Rect, color: color_math.Rgb) void {
    const ref = w32.RGB(color.r, color.g, color.b);
    // Cached (T2998): the strip paints these dots every frame.
    const brush = brush_cache.solidBrush(ref) orelse return;
    const pen = brush_cache.pen(w32.PS_SOLID, 1, ref) orelse return;
    const ob = w32.SelectObject(hdc, brush);
    const op = w32.SelectObject(hdc, pen);
    _ = w32.Ellipse(hdc, r.left, r.top, r.right, r.bottom);
    _ = w32.SelectObject(hdc, ob);
    _ = w32.SelectObject(hdc, op);
}

/// LEGACY (T4549): new code paints buttons with `chrome_button_paint.paint`,
/// which takes no colour. This one still takes a caller's glyph colour and
/// shades as if every surface were dark; its remaining callers (the pane
/// header, the minimized-strip close) move to the shared component in T4551
/// and T4550, and T4552 then refuses any caller of it.
///
/// Paint ONE icon button: the shared rounded fill for its state, then its
/// glyph stroked centered in the shared square (T204).
///
/// Every icon button in the strip goes through here — the "+", the "≡", and
/// the close "×". That is the whole point: the user's report was three
/// controls with three independently invented treatments ("icon buttons
/// should have a consistent design with consistent hover and centered
/// icons"), and the fix is not three careful edits, it is one code path they
/// all have to use.
///
/// `base` is the color the fill shades FROM, so the strip and the banner can
/// light the same button shape against their own backgrounds.
pub fn paintIconButton(
    mem_dc: w32.HDC,
    ib: icon_button.Metrics,
    box: tab_strip.Rect,
    glyph: icon_button.Glyph,
    state: icon_button.State,
    base_r: u8,
    base_g: u8,
    base_b: u8,
    glyph_color: u32,
) void {
    // FillRgn, not SelectClipRgn+FillRect: the close button is painted inside
    // the tab loop, which already holds the chiclet clip, and clearing that
    // clip here would un-clip everything drawn after it.
    // `lightsFill(glyph)`, not the old global `universalHover()`: the neuter
    // has to leave the "+" lit, because that is the acceptance scripts'
    // positive control (T282).
    if (icon_button.paintsFill(state) and icon_button.lightsFill(glyph)) {
        const d = icon_button.fillDelta(state, true);
        const color = w32.RGB(
            icon_button.shadeChannel(base_r, d),
            icon_button.shadeChannel(base_g, d),
            icon_button.shadeChannel(base_b, d),
        );
        const f = icon_button.fillRegion(ib, box);
        if (w32.CreateRoundRectRgn(f.left, f.top, f.right, f.bottom, f.ellipse, f.ellipse)) |rgn| {
            defer _ = w32.DeleteObject(rgn);
            if (brush_cache.solidBrush(color)) |brush| {
                _ = w32.FillRgn(mem_dc, rgn, @ptrCast(brush));
            }
        }
    }

    // `glyphTarget`, not `targetBox`: the two differ only when T204_NEUTERED
    // is set, and that difference is what the centering assertions in
    // tab-strip.ps1 measure (T209).
    icon_paint.glyph(mem_dc, ib, icon_button.glyphTarget(ib, box, glyph), glyph, glyph_color);
}
