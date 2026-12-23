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
const window_tips_rename = @import("window_tips_rename.zig");
const window_close = @import("window_close.zig");
const window_wndproc = @import("window_wndproc.zig");
const window_pane_header_cmds = @import("window_pane_header_cmds.zig");
const window_broadcast = @import("window_broadcast.zig");

const HeaderTabs = Window.HeaderTabs;
const MAX_DRAG_NODES = Window.MAX_DRAG_NODES;
const PaneSlot = Window.PaneSlot;
const RearrangeHover = Window.RearrangeHover;
const disabledInk = Window.disabledInk;
const log = Window.log;
const chrome_button_paint = @import("chrome_button_paint.zig");
const paintPaneHeaderFavicon = Window.paintPaneHeaderFavicon;

/// Paint every pane's rearrange header (T1530). A no-op with the mode off, so
/// it rides the ordinary chrome paint path rather than a conditional one.
///
/// Called from BOTH `paintChromeInto` (the paint cycle, which covers an
/// exposed band) and the post-layout `GetDC` pass beside `paintDividers` —
/// exactly the pair of sites a band that MOVES needs, and for the reason
/// written out at that call site: a pane that just slid left leaves its old
/// header pixels somewhere nothing will invalidate.
pub fn paintRearrangeHeaders(self: *Window, hdc: w32.HDC) void {
    if (self.headerStyle() == null) return;
    if (self.tab_count == 0) return;
    const pal = self.chromePalette();
    const ib = icon_button.Metrics.init(self.scale);
    if (self.tab_hero_active[self.active_tab]) {
        // Hero mode (T4542): the hero pane's header alone, in its slot.
        if (self.heroPaneSlot()) |slot| self.paintRearrangeHeader(hdc, slot.view, slot.rect, pal, ib);
        return;
    }
    const tree = self.tab_trees[self.active_tab];
    const rect = self.gridRect();
    if (tree.zoomed) |zoomed_handle| {
        // A zoomed pane owns the whole surface rect, so its header does too.
        var it = tree.iterator();
        while (it.next()) |entry| {
            if (entry.handle != zoomed_handle) continue;
            self.paintRearrangeHeader(hdc, entry.view, rect, pal, ib);
            return;
        }
        return;
    }
    // The SAME slots the panes were placed in - a header computed from a
    // rect the pane was not placed in is a band floating next to its own
    // terminal.
    var slots: [MAX_DRAG_NODES]PaneSlot = undefined;
    const n = self.collectPaneSlots(&slots);
    for (slots[0..n]) |slot| self.paintRearrangeHeader(hdc, slot.view, slot.rect, pal, ib);
    // pane-sidebar-glide.ps1's oracle (T4410, Mac 5d120b9f1d): through a
    // glide each header is laid at its card as drawn - every tick, and across
    // the card's width, not the held pane's.
    if (comptime builtin.mode == .Debug) if (self.stack_slide) |*sl| for (slots[0..n]) |slot| {
        const pane = sl.placed(pane_stack_grid.viewId(slot.view)) orelse continue;
        const l = self.paneHeaderLayout(slot.view, slot.rect) orelse continue;
        log.debug("pane header glide band={d}..{d} card={d}..{d} pane={d}..{d}", .{ l.band.left, l.band.right, slot.rect.left, slot.rect.right, pane.left, pane.right });
    };
}

pub fn toIconRect(r: rearrange_header.Rect) icon_button.Rect {
    return .{ .left = r.left, .top = r.top, .right = r.right, .bottom = r.bottom };
}

pub fn toWinRect(r: rearrange_header.Rect) w32.RECT {
    return .{ .left = r.left, .top = r.top, .right = r.right, .bottom = r.bottom };
}

/// The pixels a header paint lays down (T4295): its band and the rule along
/// its bottom, as one rectangle.
pub fn headerFootprint(l: rearrange_header.Layout) vacated_headers.Rect {
    return .{
        .left = @min(l.band.left, l.rule.left),
        .top = @min(l.band.top, l.rule.top),
        .right = @max(l.band.right, l.rule.right),
        .bottom = @max(l.band.bottom, l.rule.bottom),
    };
}

/// Whether `view` is the pane in the user's hand (T1536). Only an ACTIVE drag:
/// an armed press that has not travelled is still a click, and lighting the
/// header on every click would be a flash.
pub fn rearrangeCarried(self: *const Window, view: *const PaneView) bool {
    // A tab is carried out of its strip, not with its header (T4314): the
    // header stays the place's, and the tab dims in it (`draggedTab`).
    return if (self.rearrange_drag) |d| d.active and d.view == view and !pane_tabs.inGroup(view) else false;
}

/// The tab being dragged out of a tabbed header, which stays in its strip
/// dimmed until the drop (T4314, Mac `PaneHeaderTab` `isDragging`).
pub fn draggedTab(self: *const Window) ?*PaneView {
    const d = self.rearrange_drag orelse return null;
    if (!d.active or !pane_tabs.inGroup(d.view)) return null;
    return d.view;
}

/// The colour of `view`'s header band: the chrome bar, or the accent while it
/// is carried. One answer for the band's fill and the card paint that draws
/// its rounded corners (T1851), so the two cannot disagree.
pub fn rearrangeBandRgb(self: *const Window, view: *const PaneView, pal: chrome_theme.Palette) color_math.Rgb {
    if (self.rearrangeCarried(view)) return pal.accent;
    // The pane header is a little brighter on the focused pane (T4273, Mac
    // `PaneHeaderPalette`): a lift of the band toward the chrome's ink, so it
    // reads on a light theme and a dark one alike.
    if (self.headerStyle() == .pane and self.paneHeaderFocused(view)) return color_math.mix(pal.bar, pal.text, 0.07);
    return pal.bar;
}

/// Whether `view` is the pane the caret is in (T4273): the focused header's
/// lift follows the tab's active pane.
pub fn paneHeaderFocused(self: *const Window, view: *const PaneView) bool {
    if (self.tab_count == 0) return false;
    return self.tab_active_pane[self.active_tab] == view;
}

/// Whether `view`'s header band is a material over the glass sheet rather
/// than an opaque band (T1884): Mac's header is `.regularMaterial`, which on
/// a glass pane lets the desk through. The carried pane's accent band stays
/// solid - it is a signal, and the ink on it was chosen for the accent.
/// When true the card paint draws the whole band, so the header paint lays
/// no fill of its own over it.
pub fn rearrangeBandGlass(self: *const Window, view: *const PaneView) bool {
    return self.paneGlass() and !self.rearrangeCarried(view);
}

/// One pane's header: the chrome band, the grip, the title and the pop-out
/// button.
///
/// There is deliberately no focus treatment here, which is Mac's call and its
/// reasoning: unfocused splits are already dimmed (`unfocused-split-opacity`),
/// and a second focus indicator is two answers to one question.
pub fn paintRearrangeHeader(
    self: *Window,
    hdc: w32.HDC,
    view: *PaneView,
    slot: w32.RECT,
    pal: chrome_theme.Palette,
    ib: icon_button.Metrics,
) void {
    const l = self.paneHeaderLayout(view, slot) orelse return;
    // Where this band lies in the window's surface, for the layout that moves
    // it to clear (T4295): band and rule, the two fills below.
    self.painted_headers.add(headerFootprint(l));
    const hovered: rearrange_header.Hit = if (self.rearrange_hover) |h|
        (if (h.view == view) h.part else .none)
    else
        .none;
    const carried = self.rearrangeCarried(view);
    const look = rearrange_header.treatment(carried, hovered);
    const band_rgb = self.rearrangeBandRgb(view, pal);

    // The band reads as chrome, so it is painted out of the chrome palette
    // rather than the terminal's background — Mac's `.regularMaterial`. The
    // carried pane's band takes the accent instead, and everything drawn on
    // it takes the ink that reads on the accent. On glass the desk paint
    // already laid the band down as a material over the sheet (T1884).
    if (!self.rearrangeBandGlass(view)) if (w32.CreateSolidBrush(w32.RGB(band_rgb.r, band_rgb.g, band_rgb.b))) |brush| {
        defer _ = w32.DeleteObject(@ptrCast(brush));
        const band = toWinRect(l.band);
        // Elevated (T1851): the band is the top of a rounded card, and the
        // card paint draws its corners - antialiased, in this same colour -
        // so the fill leaves the two corner squares to it. Filling them
        // would lay a square corner over the curve.
        const k: i32 = if (self.paneStyle() == .elevated)
            @min(pane_elevation.bandCornerPx(self.scale), @divTrunc(band.right - band.left, 2), band.bottom - band.top)
        else
            0;
        var mid: w32.RECT = .{ .left = band.left + k, .top = band.top, .right = band.right - k, .bottom = band.bottom };
        _ = w32.FillRect(hdc, &mid, brush);
        if (k > 0) {
            var lhs: w32.RECT = .{ .left = band.left, .top = band.top + k, .right = band.left + k, .bottom = band.bottom };
            var rhs: w32.RECT = .{ .left = band.right - k, .top = band.top + k, .right = band.right, .bottom = band.bottom };
            _ = w32.FillRect(hdc, &lhs, brush);
            _ = w32.FillRect(hdc, &rhs, brush);
        }
    };

    // The rule along the bottom is the same line the panes are separated by,
    // resolved once in `dividerConfiguredColor` so the window has ONE divider
    // color rather than a second one invented here (T250's rule).
    const cfg_bg = self.app.config.background;
    const rule_rgb = split_geometry.dividerPaint(
        self.dividerConfiguredColor(),
        .{ .r = cfg_bg.r, .g = cfg_bg.g, .b = cfg_bg.b },
        false,
    );
    if (w32.CreateSolidBrush(w32.RGB(rule_rgb.r, rule_rgb.g, rule_rgb.b))) |brush| {
        defer _ = w32.DeleteObject(@ptrCast(brush));
        var rule = toWinRect(l.rule);
        _ = w32.FillRect(hdc, &rule, brush);
    }

    if (self.headerStyle() == .pane) return self.paintPaneHeaderContent(hdc, view, l, pal, ib, look, hovered, band_rgb);

    // The grip. Mac fades it from 0.6 to full opacity while the header is
    // hovered; the chrome text ramp is this platform's version of that, so the
    // resting grip is secondary ink and a hovered one is primary.
    const grip_rgb = switch (look) {
        .resting => pal.text_secondary,
        .hovered => pal.text,
        .carried => pal.on_accent,
    };
    icon_paint.glyph(
        hdc,
        ib,
        icon_button.glyphTarget(ib, toIconRect(l.grip), .menu),
        .menu,
        w32.RGB(grip_rgb.r, grip_rgb.g, grip_rgb.b),
    );

    // The title, in the same de-emphasized ink an inactive tab's is.
    if (l.title.width() > 0) {
        if (view.title()) |t| {
            var wbuf: [256]u16 = undefined;
            const wlen = std.unicode.utf8ToUtf16Le(&wbuf, t) catch 0;
            if (wlen > 0) {
                const old_font = if (self.tab_font) |f| w32.SelectObject(hdc, f) else null;
                defer if (old_font) |f| {
                    _ = w32.SelectObject(hdc, f);
                };
                const old_mode = w32.SetBkMode(hdc, w32.TRANSPARENT);
                defer _ = w32.SetBkMode(hdc, old_mode);
                const title_rgb = if (look == .carried) pal.on_accent else pal.text_secondary;
                const old_color = w32.SetTextColor(
                    hdc,
                    w32.RGB(title_rgb.r, title_rgb.g, title_rgb.b),
                );
                defer _ = w32.SetTextColor(hdc, old_color);
                var tr = toWinRect(l.title);
                _ = w32.DrawTextW(
                    hdc,
                    &wbuf,
                    @intCast(wlen),
                    &tr,
                    w32.DT_LEFT | w32.DT_VCENTER | w32.DT_SINGLELINE | w32.DT_END_ELLIPSIS | w32.DT_NOPREFIX,
                );
            }
        }
    }

    // The pop-out button. Disabled until cross-window pane relocation exists
    // (see `pane_pop_out_supported`), and a disabled control paints no fill —
    // hover on a control that cannot act is a lie about what a click would do.
    // A chrome button (T4551): its ink and fill come from the band it sits on.
    const enabled = self.canPopOutPane();
    chrome_button_paint.paint(hdc, ib.scale, toIconRect(l.button), .new_window, .{
        .variant = header_variant,
        .state = if (!enabled) .disabled else if (hovered == .button) .hover else .normal,
        .surface = headerSurface(pal, band_rgb),
    });
}

/// The size every pane header button paints at (T4551): the component's
/// compact 20 DIP button, which is exactly the header's 20 DIP button box
/// (`rearrange_header.Metrics.button`) - the standard 28 DIP one would be
/// clamped into it, a third size. The banner's chevron paints the same.
pub const header_variant: chrome_button_paint.Variant = .compact;

/// The surface a pane header's buttons sit on (T4551): the band as painted,
/// so a carried (accent) header's buttons derive their ink from the accent
/// the way every chrome button derives it from what is under it.
fn headerSurface(pal: chrome_theme.Palette, band_rgb: color_math.Rgb) chrome_button_paint.Surface {
    return .{ .color = band_rgb, .accent = pal.accent };
}

/// The pane header's content over its band (T4273, Mac `PaneHeaderBar`): the
/// pane's kind glyph, its name (`paneStripLabel` - the sidebar's and the
/// strip's name for it, so the three never disagree) with the directory dim
/// beside it, the ... menu button (T4280) and the close button.
pub fn paintPaneHeaderContent(
    self: *Window,
    hdc: w32.HDC,
    view: *PaneView,
    l: rearrange_header.Layout,
    pal: chrome_theme.Palette,
    ib: icon_button.Metrics,
    look: rearrange_header.Treatment,
    hovered: rearrange_header.Hit,
    band_rgb: color_math.Rgb,
) void {
    const focused = self.paneHeaderFocused(view);
    const title_rgb = if (look == .carried) pal.on_accent else if (focused) pal.text else pal.text_secondary;
    const dim_rgb = if (look == .carried) pal.on_accent else disabledInk(pal);
    const glyph_rgb = if (look == .carried) pal.on_accent else pal.text_secondary;

    var label_buf: [512]u8 = undefined;
    var dir_buf: [512]u8 = undefined;
    const text = self.paneHeaderText(view, &label_buf, &dir_buf);

    // Several panes in this place (T4304): a tab each, in place of the glyph
    // and title; the (i), ... and close stay the header's.
    var ht: HeaderTabs = .{};
    self.paneHeaderTabs(view, l, &ht);
    // A pane dragged over this header (T4315): its tabs where the drop slot
    // has slid them - a lone place's title as a tab - and the slot among them.
    var slot_strip: header_drop_slot.Strip = undefined;
    const slot = self.headerSlotTabs(view, &ht, &slot_strip);
    if (ht.n > 0) {
        self.recordPaneHeaderText(view, text);
        self.paintPaneHeaderTabs(hdc, view, &ht, pal, ib, look, band_rgb);
        if (slot) |s| self.paintHeaderSlot(hdc, s.dragged, slot_strip.slot, pal, band_rgb);
    } else if (!(text.favicon != null and paintPaneHeaderFavicon(hdc, l.grip, text.favicon.?, text.favicon_px)))
        sidebar_symbol_dc.paint(
            hdc,
            .{ .left = l.grip.left, .top = l.grip.top, .right = l.grip.right, .bottom = l.grip.bottom },
            PaneSidebar.headerSymbol(view),
            14,
            self.scale,
            w32.RGB(glyph_rgb.r, glyph_rgb.g, glyph_rgb.b),
        );
    if (ht.n == 0) self.recordPaneHeaderText(view, text);

    if (ht.n == 0 and l.title.width() > 0) {
        const label = text.title;
        const dim = text.dim;

        const old_font = if (self.tab_font) |f| w32.SelectObject(hdc, f) else null;
        defer if (old_font) |f| {
            _ = w32.SelectObject(hdc, f);
        };
        const old_mode = w32.SetBkMode(hdc, w32.TRANSPARENT);
        defer _ = w32.SetBkMode(hdc, old_mode);
        const flags: u32 = w32.DT_LEFT | w32.DT_VCENTER | w32.DT_SINGLELINE | w32.DT_END_ELLIPSIS | w32.DT_NOPREFIX;

        var tr = toWinRect(l.title);
        var wbuf: [256]u16 = undefined;
        const wlen = std.unicode.utf8ToUtf16Le(&wbuf, label[0..@min(label.len, 255)]) catch 0;
        if (wlen > 0) {
            // Measure first: the dim part starts where the name ends, and the
            // name keeps the room it needs before the directory gets any.
            var calc = tr;
            _ = w32.DrawTextW(hdc, &wbuf, @intCast(wlen), &calc, flags | w32.DT_CALCRECT);
            const old_color = w32.SetTextColor(hdc, w32.RGB(title_rgb.r, title_rgb.g, title_rgb.b));
            _ = w32.DrawTextW(hdc, &wbuf, @intCast(wlen), &tr, flags);
            _ = w32.SetTextColor(hdc, old_color);
            tr.left = @min(calc.right, tr.right) + @as(i32, @intFromFloat(@round(8 * self.scale)));
        }
        if (dim) |d| if (tr.left < tr.right) {
            var dbuf: [256]u16 = undefined;
            const dlen = std.unicode.utf8ToUtf16Le(&dbuf, d[0..@min(d.len, 255)]) catch 0;
            if (dlen > 0) {
                const old_color = w32.SetTextColor(hdc, w32.RGB(dim_rgb.r, dim_rgb.g, dim_rgb.b));
                _ = w32.DrawTextW(hdc, &dbuf, @intCast(dlen), &tr, flags);
                _ = w32.SetTextColor(hdc, old_color);
            }
        };
    }

    // The banner's (i) (T4274, Mac `PaneHeaderBar`): a ringed "i", primary
    // ink while the banner shows, with an accent dot while it changed hidden.
    if (l.info) |info| self.paintPaneHeaderInfo(hdc, view, info, pal, look, hovered == .info, band_rgb);

    // The ... (T4280, Mac `PaneHeaderBar`): opens the pane's menu.
    // Every button on the header is a chrome button (T4551): same size, same
    // grey mark, same 4 DIP rounded hover as the tab strip's.
    const surface = headerSurface(pal, band_rgb);
    if (l.more) |more| chrome_button_paint.paint(hdc, ib.scale, toIconRect(more), .overflow, .{
        .state = if (hovered == .more) .hover else .normal,
        .variant = header_variant,
        .surface = surface,
    });

    // Maximize/restore (T4540, Mac fdde386cd7): hero mode on this pane. The
    // inward pair on the hero pane's own header, the outward one in the grid.
    if (l.max) |max| chrome_button_paint.paint(hdc, ib.scale, toIconRect(max), if (self.paneHeaderInHero()) .hero_exit else .hero_enter, .{
        .state = if (hovered == .max) .hover else .normal,
        .variant = header_variant,
        .surface = surface,
    });

    // The close button: closes the pane as Ctrl+Shift+W does (T4273).
    chrome_button_paint.paint(hdc, ib.scale, toIconRect(l.button), .close, .{
        .state = if (hovered == .button) .hover else .normal,
        .variant = header_variant,
        .surface = surface,
    });
}

/// A tabbed header's strip (T4304, Mac `PaneHeaderTab`): per tab its glyph,
/// title, the banner-changed dot (a tab behind the one on show whose banner
/// changed) and its close (the tab on show, and a hovered one). The tab on
/// show is pressed and in primary ink; a hovered one takes the hover fill.
/// Same weight throughout: which tab is on show never changes a width.
pub fn paintPaneHeaderTabs(
    self: *Window,
    hdc: w32.HDC,
    view: *PaneView,
    ht: *const HeaderTabs,
    pal: chrome_theme.Palette,
    ib: icon_button.Metrics,
    look: rearrange_header.Treatment,
    band_rgb: color_math.Rgb,
) void {
    const m = pane_header_tabs.Metrics.forScale(self.scale);
    const hover: ?RearrangeHover = if (self.rearrange_hover) |h| (if (h.view == view) h else null) else null;
    const carried = look == .carried;
    const old_font = if (self.tab_font) |f| w32.SelectObject(hdc, f) else null;
    defer if (old_font) |f| {
        _ = w32.SelectObject(hdc, f);
    };
    const old_mode = w32.SetBkMode(hdc, w32.TRANSPARENT);
    defer _ = w32.SetBkMode(hdc, old_mode);

    const dragged = self.draggedTab();
    for (ht.views[0..ht.n], ht.tabs[0..ht.n]) |tv, t| {
        const active = !pane_tabs.isInactive(tv);
        const hovered = if (hover) |h| h.tab == tv else false;
        // Dragged out of the strip, the tab stays behind dimmed until the
        // drop (T4314): everything it draws, at a third of its ink.
        const fade: f64 = if (dragged != null and dragged.? == tv) pane_header_tabs.dragged_opacity else 1.0;
        // The pill: pressed on show, a lighter wash on hover.
        if (!carried and (active or hovered)) {
            const fill = color_math.mix(band_rgb, pal.text, fade * @as(f64, if (active) 0.14 else 0.08));
            if (w32.CreateRoundRectRgn(t.pill.left, t.pill.top, t.pill.right + 1, t.pill.bottom + 1, m.radius * 2, m.radius * 2)) |rgn| {
                defer _ = w32.DeleteObject(rgn);
                if (brush_cache.solidBrush(w32.RGB(fill.r, fill.g, fill.b))) |brush| _ = w32.FillRgn(hdc, rgn, @ptrCast(brush));
            }
        }
        const ink = color_math.mix(band_rgb, if (carried) pal.on_accent else if (active) pal.text else pal.text_secondary, fade);
        const ink_ref = w32.RGB(ink.r, ink.g, ink.b);

        var label_buf: [512]u8 = undefined;
        var dir_buf: [512]u8 = undefined;
        const text = self.paneHeaderText(tv, &label_buf, &dir_buf);
        if (!t.glyph.isEmpty()) {
            const gbox: rearrange_header.Rect = .{ .left = t.glyph.left, .top = t.glyph.top, .right = t.glyph.right, .bottom = t.glyph.bottom };
            if (!(text.favicon != null and paintPaneHeaderFavicon(hdc, gbox, text.favicon.?, text.favicon_px)))
                sidebar_symbol_dc.paint(
                    hdc,
                    .{ .left = gbox.left, .top = gbox.top, .right = gbox.right, .bottom = gbox.bottom },
                    PaneSidebar.headerSymbol(tv),
                    14,
                    self.scale,
                    ink_ref,
                );
        }
        if (t.title.width() > 0) {
            var wbuf: [256]u16 = undefined;
            const wlen = std.unicode.utf8ToUtf16Le(&wbuf, text.title[0..@min(text.title.len, 255)]) catch 0;
            if (wlen > 0) {
                const old_color = w32.SetTextColor(hdc, ink_ref);
                defer _ = w32.SetTextColor(hdc, old_color);
                var tr: w32.RECT = .{ .left = t.title.left, .top = t.title.top, .right = t.title.right, .bottom = t.title.bottom };
                _ = w32.DrawTextW(hdc, &wbuf, @intCast(wlen), &tr, w32.DT_LEFT | w32.DT_VCENTER | w32.DT_SINGLELINE | w32.DT_END_ELLIPSIS | w32.DT_NOPREFIX);
            }
        }
        const unseen = if (tv.surface()) |ts| ts.banner_unseen else false;
        if (pane_header_tabs.dotShown(active, unseen)) {
            const dot_rgb = color_math.mix(band_rgb, if (carried) pal.on_accent else pal.accent, fade);
            const dref = w32.RGB(dot_rgb.r, dot_rgb.g, dot_rgb.b);
            if (brush_cache.solidBrush(dref)) |db| if (w32.CreatePen(w32.PS_SOLID, 1, dref)) |dp| {
                defer _ = w32.DeleteObject(@ptrCast(dp));
                const op = w32.SelectObject(hdc, @ptrCast(dp));
                const ob = w32.SelectObject(hdc, @ptrCast(db));
                _ = w32.Ellipse(hdc, t.dot.left, t.dot.top, t.dot.right, t.dot.bottom);
                _ = w32.SelectObject(hdc, ob);
                _ = w32.SelectObject(hdc, op);
            };
        }
        if (pane_header_tabs.closeShown(active, hovered)) {
            const on_close = if (hover) |h| h.tab == tv and h.part == .tab_close else false;
            // The tab's close is a chrome button on the tab's pill (T4551):
            // the glyph no longer brightens on hover, the fill does.
            const under = if (!carried and (active or hovered)) color_math.mix(band_rgb, pal.text, fade * @as(f64, if (active) 0.14 else 0.08)) else band_rgb;
            chrome_button_paint.paint(
                hdc,
                ib.scale,
                .{ .left = t.close.left, .top = t.close.top, .right = t.close.right, .bottom = t.close.bottom },
                .close,
                .{ .variant = header_variant, .state = if (on_close) .hover else .normal, .surface = headerSurface(pal, under) },
            );
        }
    }
    // The header suite's oracle (owner-painted chrome on the test desktop
    // cannot be screenshotted): what the strip shows, logged on change.
    log.debug("pane header tabs n={} first_left={} last_right={} dimmed={s}", .{
        ht.n,
        ht.tabs[0].box.left,
        ht.tabs[ht.n - 1].box.right,
        if (dragged) |dv| (if (std.mem.indexOfScalar(*PaneView, ht.views[0..ht.n], dv) != null) dv.paneId() else "-") else "-",
    });
}

/// The pane header's (i) over `box` (T4274). Painted here rather than as an
/// `icon_button` glyph: the ring and the letter are the chrome font's, so the
/// "i" reads at every scale the header does.
pub fn paintPaneHeaderInfo(
    self: *Window,
    hdc: w32.HDC,
    view: *PaneView,
    box: rearrange_header.Rect,
    pal: chrome_theme.Palette,
    look: rearrange_header.Treatment,
    hot: bool,
    band_rgb: color_math.Rgb,
) void {
    const s = view.surface() orelse return;
    const shown = s.banner_shown;
    // A chrome button (T4551): the component paints its 4 DIP rounded hover
    // and names the one ink the mark is drawn in - the same grey as the ... and
    // close beside it. It used to be its own painter: a square hover, and full
    // text white whenever the banner showed, brighter than its neighbours.
    const sp = chrome_button_paint.frame(hdc, self.scale, toIconRect(box), .{
        .variant = header_variant,
        .state = if (hot) .hover else .normal,
        .surface = headerSurface(pal, band_rgb),
    });
    const ink_ref = chrome_button_paint.inkRef(sp);
    const r: w32.RECT = .{ .left = sp.square.left, .top = sp.square.top, .right = sp.square.right, .bottom = sp.square.bottom };
    // The ring: a 14pt circle centred in the button, one stroke wide.
    const d: i32 = @intFromFloat(@round(14 * self.scale));
    const cx = @divTrunc(r.left + r.right, 2);
    const cy = @divTrunc(r.top + r.bottom, 2);
    const ring: w32.RECT = .{ .left = cx - @divTrunc(d, 2), .top = cy - @divTrunc(d, 2), .right = cx - @divTrunc(d, 2) + d, .bottom = cy - @divTrunc(d, 2) + d };
    const stroke: i32 = @max(1, @as(i32, @intFromFloat(@round(1.25 * self.scale))));
    if (w32.CreatePen(w32.PS_SOLID, stroke, ink_ref)) |pen| {
        defer _ = w32.DeleteObject(@ptrCast(pen));
        const old_pen = w32.SelectObject(hdc, @ptrCast(pen));
        const old_brush = w32.SelectObject(hdc, w32.GetStockObject(w32.NULL_BRUSH));
        _ = w32.Ellipse(hdc, ring.left, ring.top, ring.right, ring.bottom);
        _ = w32.SelectObject(hdc, old_brush);
        _ = w32.SelectObject(hdc, old_pen);
    }
    {
        const old_font = if (self.tab_font) |f| w32.SelectObject(hdc, f) else null;
        defer if (old_font) |f| {
            _ = w32.SelectObject(hdc, f);
        };
        const old_mode = w32.SetBkMode(hdc, w32.TRANSPARENT);
        defer _ = w32.SetBkMode(hdc, old_mode);
        const old_color = w32.SetTextColor(hdc, ink_ref);
        defer _ = w32.SetTextColor(hdc, old_color);
        var tr = ring;
        const glyph = [_]u16{'i'};
        _ = w32.DrawTextW(hdc, &glyph, 1, &tr, w32.DT_CENTER | w32.DT_VCENTER | w32.DT_SINGLELINE | w32.DT_NOPREFIX);
    }
    // The dot: the banner changed while hidden (Mac `paneBannerUnseen`).
    if (s.banner_unseen and !shown) {
        const dot = toWinRect(rearrange_header.infoDot(box, @max(4, @as(i32, @intFromFloat(@round(6 * self.scale))))));
        const dot_rgb = if (look == .carried) pal.on_accent else pal.accent;
        const dref = w32.RGB(dot_rgb.r, dot_rgb.g, dot_rgb.b);
        if (w32.CreateSolidBrush(dref)) |db| {
            defer _ = w32.DeleteObject(@ptrCast(db));
            if (w32.CreatePen(w32.PS_SOLID, 1, dref)) |dp| {
                defer _ = w32.DeleteObject(@ptrCast(dp));
                const op = w32.SelectObject(hdc, @ptrCast(dp));
                const ob = w32.SelectObject(hdc, @ptrCast(db));
                _ = w32.Ellipse(hdc, dot.left, dot.top, dot.right, dot.bottom);
                _ = w32.SelectObject(hdc, ob);
                _ = w32.SelectObject(hdc, op);
            }
        }
    }
    // pane-header.ps1's oracle (T4274): what the (i) shows, logged on paint.
    log.debug("pane header info shown={} unseen={} hot={} ink=0x{x:0>6} sq={}x{}", .{ shown, s.banner_unseen, hot, ink_ref, sp.square.right - sp.square.left, sp.square.bottom - sp.square.top });
}

test "T4433: a header's footprint is its band and its rule as one rectangle" {
    const r = rearrange_header.Rect;
    const l: rearrange_header.Layout = .{
        .band = r{ .left = 10, .top = 20, .right = 210, .bottom = 44 },
        .grip = r{ .left = 12, .top = 22, .right = 20, .bottom = 42 },
        .title = r{ .left = 24, .top = 22, .right = 180, .bottom = 42 },
        .button = r{ .left = 184, .top = 22, .right = 204, .bottom = 42 },
        // The rule hangs one pixel under the band and runs a little wider.
        .rule = r{ .left = 8, .top = 44, .right = 212, .bottom = 45 },
    };
    const f = headerFootprint(l);
    try std.testing.expectEqual(@as(i32, 8), f.left);
    try std.testing.expectEqual(@as(i32, 20), f.top);
    try std.testing.expectEqual(@as(i32, 212), f.right);
    try std.testing.expectEqual(@as(i32, 45), f.bottom);
    const w = toWinRect(l.band);
    try std.testing.expectEqual(@as(i32, 10), w.left);
    try std.testing.expectEqual(@as(i32, 44), w.bottom);
}
