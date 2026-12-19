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
const window_broadcast = @import("window_broadcast.zig");

const MAX_TABS = Window.MAX_TABS;
const StickyKey = Window.StickyKey;
const drawTitleText = Window.drawTitleText;
const log = Window.log;
const measureTitleText = Window.measureTitleText;
const paintIconButton = Window.paintIconButton;
const stripRect = Window.stripRect;
const textWidth = Window.textWidth;

/// Paint the tab bar using double-buffered GDI painting.
/// Draws tab backgrounds, text labels, close buttons (x), and the new-tab (+) button.
pub fn paintTabBar(self: *Window, hdc_screen: w32.HDC) void {
    const hwnd = self.hwnd orelse return;

    // If the tab bar is not visible, there is nothing to paint here.
    if (!self.tab_bar_visible) return;

    const bar_h = self.tabBarHeight();
    if (bar_h <= 0) return;

    // Get client rect width.
    var client_rect: w32.RECT = undefined;
    if (w32.GetClientRect(hwnd, &client_rect) == 0) return;
    const client_w = client_rect.right - client_rect.left;
    if (client_w <= 0) return;

    // Double-buffer into a DIB SECTION, not a compatible bitmap: T206
    // composites the tab silhouettes into these pixels directly. GDI has no
    // antialiased shape, no gradient rim and no concave corner, so the tabs
    // are drawn the way the banner card is — per pixel — and the GDI text/icon
    // passes then draw on top of the same memory. Top-down, so row 0 is the
    // top of the strip. Kept across paints and rebuilt only on a new size
    // (T2987); the band fill below rewrites every pixel first.
    const mem_dc = self.strip_buf.ensure(hdc_screen, client_w, bar_h) orelse return;
    const pixels: []u32 = self.strip_buf.px;
    paint_probe.painter(.strip, self.strip_buf.builds);

    // --- Colors ---
    //
    // All of them from ONE `chrome_theme.Palette` (T305). The strip used to
    // derive its band as `background + 20` per channel and then spell four
    // greys and a red as literals — an arithmetic that clamps toward white on
    // a light background (band, hover and active converge) and a text ramp
    // that cannot follow it. The wash direction now follows the chrome
    // background's own luminance and every color carries a contrast floor.
    const bg = self.app.config.background;
    const pal = self.chromePalette();
    const bar_r: u8 = pal.bar.r;
    const bar_g: u8 = pal.bar.g;
    const bar_b: u8 = pal.bar.b;
    // The base an icon button's fill shades from; the TABS' own hover is
    // `tab_shape.Surface.hovered`, which lifts a surface rather than swapping
    // a flat color.
    const hover_r: u8 = pal.hover.r;
    const hover_g: u8 = pal.hover.g;
    const hover_b: u8 = pal.hover.b;

    // NOTE: the selected tab's fill and the inter-tab hairline used to be
    // computed here. T206 moved both into `tab_shape.zig` — the fill because
    // it is now composited with an antialiased silhouette and a rim, and the
    // hairline because gaps replaced it.

    // Text colors.
    const active_text_color = w32.RGB(pal.text.r, pal.text.g, pal.text.b);
    const inactive_text_color = w32.RGB(
        pal.text_secondary.r,
        pal.text_secondary.g,
        pal.text_secondary.b,
    );

    // Close button colors. The hover red is the palette's `danger_ink` — the
    // same red as the caption close button's fill, resolved for a MARK on the
    // band instead of a fill under a white glyph (T528): this one has to lift
    // 3:1 off the bar, and nothing is ever drawn on top of it.
    const close_normal_color = inactive_text_color;
    const close_hover_color = w32.RGB(pal.danger_ink.r, pal.danger_ink.g, pal.danger_ink.b);

    // --- Fill bar background ---
    // Straight into the DIB rather than FillRect: the tab compositing below
    // reads these pixels back, and GDI writes are not guaranteed visible to a
    // direct read without a GdiFlush. Writing them ourselves removes the
    // ordering hazard instead of documenting it.
    // With glass panes the strip is the desk under it (T1886), and the tabs
    // composite over that instead of over the bar.
    if (!self.glassChromeBand(pixels, client_w, bar_h, self.tabBarTop(), pal)) {
        const bar_packed: u32 = (@as(u32, bar_r) << 16) | (@as(u32, bar_g) << 8) | bar_b;
        @memset(pixels, bar_packed);
    }

    // --- Select font and set text mode ---
    var old_font: ?*anyopaque = null;
    if (self.tab_font) |font| {
        old_font = w32.SelectObject(mem_dc, font);
    }
    defer {
        if (old_font) |f| _ = w32.SelectObject(mem_dc, f);
    }
    _ = w32.SetBkMode(mem_dc, w32.TRANSPARENT);

    // --- Resolve the strip's geometry (T202) ---
    //
    // Pure, unit-tested module (`tab_strip_layout.zig`); the measured target
    // it paints to is `docs/design/win32-tab-strip.md`. The hit tests read
    // the same rects back out of `tab_rects` / `new_tab_rect` /
    // `menu_btn_rect`, so what you see and what you can click cannot drift.
    const m = tab_strip.Metrics.init(self.scale);
    // The icon buttons' own metrics (T204). Separate from the strip's because
    // the pane banner's chevron needs exactly these numbers and has no
    // business importing the tab strip to get them.
    const ib = icon_button.Metrics.init(self.scale);
    var tabs: [MAX_TABS]tab_strip.Rect = undefined;

    // T235: each tab asks for the width its own title needs, and the layout
    // decides whether the strip can afford it. The measurement has to happen
    // HERE and not in the layout module — that module owns no HDC and no font,
    // which is exactly why it is unit-testable at four DPI scales with no
    // window. Its input grows by one array; it still measures no text.
    //
    // `mem_dc` already has `tab_font` selected (above), so this is the same
    // font `DrawTextW` renders the titles in a few lines further down. Measure
    // with a different font and every tab is sized for a string it will not
    // draw.
    //
    // Through `measureTitleText`, not `GetTextExtentPoint32W` directly, so an
    // animated leading glyph is measured as the fixed cell the painter gives
    // it (T60). Measuring the raw string here would keep the chiclet — and
    // the "+" and every tab right of it — re-sizing on every spinner frame
    // even though the text itself no longer moved.
    //
    // T3117: and only for the tabs whose measured string, font or scale moved
    // since the last paint. A spinner title repaints the strip ten times a
    // second; before the cache every tab was re-measured on each of them.
    const em = self.titleFontEm();
    const TitleMeasure = struct {
        win: *const Window,
        dc: w32.HDC,
        em: i32,
        pub fn measure(c: @This(), i: usize) i32 {
            return textWidth(c.dc, c.win.tabBellPrefix(i)) +
                measureTitleText(c.dc, c.win.tab_titles[i][0..c.win.tab_title_lens[i]], c.em);
        }
    };
    const measure_ctx: TitleMeasure = .{ .win = self, .dc = mem_dc, .em = em };
    const font_key: usize = if (self.tab_font) |f| @intFromPtr(f) else 0;
    var prefer: [MAX_TABS]i32 = undefined;
    for (0..self.tab_count) |i| {
        const key = tab_title_width.keyFor(
            self.tabBellPrefix(i),
            self.tab_titles[i][0..self.tab_title_lens[i]],
            font_key,
            em,
            self.scale,
        );
        prefer[i] = m.preferredWidth(self.tab_title_widths.width(i, key, measure_ctx));
    }
    // NOT `client_w` when the caption shares this row (T205): the run has to
    // stop at the seam, and `stripClientWidth` is the one place that width is
    // decided. Everything downstream — the chiclets, the "+", every published
    // hit rect — falls out of it unchanged.
    // Beside the pane sidebar (T1900) the run starts at its edge: laid out
    // in the width that leaves, then moved over (`tab_strip.shiftX`).
    const strip_left = @min(self.tabBarLeft(), self.stripClientWidth(client_w));
    const strip_client_w = self.stripClientWidth(client_w) - strip_left;
    const has_menu = self.stripHasMenu();
    // T3768: the shell-list chevron beside the "+", wherever the "+" has a
    // list to offer (not on a remote window, whose shells are not ours).
    const controls: tab_strip.Controls = .{
        .menu = has_menu,
        .chevron = new_tab_shell.offered(self),
    };

    // T249: the widths handed to the layout are RATCHETED, not the raw
    // measurements above. A shell retitles itself per command — cmd.exe does it
    // with no configuration at all — and before this the strip moved out and
    // back by ~190 px for every command, walking a tab out from under a
    // stationary pointer. `applySticky` keeps the outward move (a title must
    // never ellipsize with strip to spare) and drops the return trip; the marks
    // are re-fitted here whenever the strip's shape actually changed.
    const sticky_key: StickyKey = .{
        .count = self.tab_count,
        .strip_w = strip_client_w,
        .scale = self.scale,
    };
    if (self.tab_sticky_key == null or !std.meta.eql(self.tab_sticky_key.?, sticky_key)) {
        self.tab_sticky_key = sticky_key;
        @memcpy(self.tab_sticky_w[0..self.tab_count], prefer[0..self.tab_count]);
    }
    // T737: and while the pointer is inside the strip the ratchet stops
    // raising as well, so no tab can widen under a hand that is already
    // resting there. The deferred grow lands on the repaint `setPointerInStrip`
    // fires when the pointer leaves.
    //
    // T1577: a tab whose pane nobody has typed into yet is still settling onto
    // its shell's real title (the launch command first, the prompt's own a
    // beat later), so its mark follows that title down as well as up. A pinned
    // title is the user's, not the shell's, and already re-fits on its own.
    var fresh: [MAX_TABS]bool = [_]bool{false} ** MAX_TABS;
    for (0..self.tab_count) |i| {
        if (self.tab_title_pinned[i]) continue;
        const s = self.tab_active_pane[i].surface() orelse continue;
        fresh[i] = !s.core_surface_ready or !s.core_surface.user_input_sent;
    }
    tab_strip.releaseFresh(
        prefer[0..self.tab_count],
        self.tab_sticky_w[0..self.tab_count],
        fresh[0..self.tab_count],
        self.pointer_in_strip,
    );
    const effective = tab_strip.applySticky(
        m,
        tab_strip.runWidthFor(m, strip_client_w, controls),
        prefer[0..self.tab_count],
        self.tab_sticky_w[0..self.tab_count],
        self.pointer_in_strip,
    );
    // Debug-build oracle for tab-strip.ps1's T737 section. The freeze cannot be
    // seen in pixels off the test desktop — a posted WM_MOUSEMOVE is chased by
    // WM_MOUSELEAVE within a frame (T233) — so the script pairs this line with
    // `capture-hover`, which sends the move and paints on ONE stack. `deferred`
    // counts the tabs whose title wants more room than the freeze is handing
    // them, which is the residual actually being refused.
    // Logged on EVERY strip paint, including the unfrozen ones: a control that
    // only asserts "no freeze=1 line appeared" would score a pass against a
    // build that painted nothing at all.
    {
        var deferred: usize = 0;
        for (prefer[0..self.tab_count], effective) |p, e| {
            if (p > e) deferred += 1;
        }
        log.debug("tab strip freeze={d} deferred={d}", .{
            @intFromBool(tab_strip.freezeActive(self.pointer_in_strip)),
            deferred,
        });
    }
    var strip = tab_strip.layoutFor(m, strip_client_w, controls, effective, &tabs);
    tab_strip.shiftX(&strip, tabs[0..self.tab_count], strip_left);

    // Publish hit-test rects. Tabs past `strip.visible` did not fit and get a
    // ZERO rect on purpose — invisible and unhittable — instead of being laid
    // out under the button band the way the old last-tab remainder rule was.
    for (0..self.tab_count) |i| self.tab_rects[i] = stripRect(tabs[i]);
    self.new_tab_rect = stripRect(strip.new_tab);
    self.new_tab_menu_rect = stripRect(strip.new_tab_menu);
    self.menu_btn_rect = stripRect(strip.menu);

    // T556: remember which titles the layout ELIDED, for the tooltip. A tab
    // narrower than its preferred width cannot hold its measured title —
    // `preferredWidth` is the exact inverse of `titleRect`, so this is the
    // same verdict `DT_END_ELLIPSIS` reaches at draw time, computed where
    // the measurement already exists. Overflow tabs (zero rect) read as
    // elided, which is moot: a zero rect is unhoverable.
    for (0..self.tab_count) |i| {
        self.tab_title_elided[i] = (tabs[i].right - tabs[i].left) < prefer[i];
    }

    // --- Composite the tab SHAPES (T206) ---
    //
    // Per-pixel, before any GDI: rounded top corners, a specular rim that
    // fades top→bottom with the banner card's own constants, a visible
    // surface on unselected tabs, and the selected tab's bottom corners
    // flaring out into the strip baseline. None of those are expressible with
    // FillRect + CreateRoundRectRgn, which is what the strip used to be.
    //
    // Unselected first, selected LAST: the selected tab's flares reach into
    // the gaps on either side of it, and they have to land on top of whatever
    // is there rather than under it.
    {
        const sm = tab_shape.Metrics.init(self.scale);
        const strip_rgb = tab_shape.Rgb{ .r = bar_r, .g = bar_g, .b = bar_b };
        const content_rgb = tab_shape.Rgb{ .r = bg.r, .g = bg.g, .b = bg.b };
        var pass: usize = 0;
        while (pass < 2) : (pass += 1) {
            for (0..strip.visible) |i| {
                const active = (i == self.active_tab);
                if ((pass == 1) != active) continue;
                const hovered = (@as(isize, @intCast(i)) == self.hover_tab);
                const dwelling = (@as(isize, @intCast(i)) == self.dwell_lit_tab);
                tab_shape.renderTab(pixels, client_w, bar_h, .{
                    .left = tabs[i].left,
                    .top = tabs[i].top,
                    .right = tabs[i].right,
                    .bottom = tabs[i].bottom,
                    .surface = tab_shape.surfaceFor(active, dwelling, hovered),
                }, sm, strip_rgb, content_rgb);
            }
        }
    }

    // --- Draw each tab's CONTENT ---
    for (0..strip.visible) |i| {
        const is_active = (i == self.active_tab);
        const is_hovered = (@as(isize, @intCast(i)) == self.hover_tab);
        const tab = tabs[i];

        // Everything inside a tab is clipped to its rounded-top chiclet, so
        // the fill AND the T72 color tag take the corners instead of the tag
        // squaring the tab back off. CreateSolidBrush/CreateRoundRectRgn
        // failures are rare (GDI handle exhaustion) and must never `continue`
        // — the geometry is precomputed now, but the clip still has to be
        // released on every path, which is what the defer is for.
        const rr = tab_strip.chicletRegion(m, tab);
        const rgn = w32.CreateRoundRectRgn(rr.left, rr.top, rr.right, rr.bottom, rr.ellipse, rr.ellipse);
        defer if (rgn) |r| {
            _ = w32.SelectClipRgn(mem_dc, null);
            _ = w32.DeleteObject(r);
        };
        if (rgn) |r| _ = w32.SelectClipRgn(mem_dc, r);

        // The fill is already composited (T206, above). What still needs the
        // chiclet clip is the color tag, which runs across the tab's top edge
        // and would otherwise square the rounded corners back off.
        //
        // The user-assigned accent-color tag (T72, Mac tab-color parity),
        // across the top of the chiclet. Painted on active and inactive tabs
        // alike — the tag identifies the tab, not focus.
        if (tab_color.rgb(self.tab_colors[i])) |tc| {
            var stripe_rect = w32.RECT{
                .left = tab.left,
                .top = tab.top,
                .right = tab.right,
                .bottom = tab.top + m.stripe_h,
            };
            if (w32.CreateSolidBrush(w32.RGB(tc.r, tc.g, tc.b))) |brush| {
                _ = w32.FillRect(mem_dc, &stripe_rect, brush);
                _ = w32.DeleteObject(@ptrCast(brush));
            }
        }

        // Draw tab title text.
        const title_len = self.tab_title_lens[i];
        var title_rect = stripRect(m.titleRect(tab));
        // A rung pane's bell glyph leads the label (T1890). Drawn on its own
        // so the title after it keeps its animated-glyph cell (T60): a
        // prefixed string would no longer START with the spinner.
        const bell_prefix = self.tabBellPrefix(i);
        if (bell_prefix.len > 0) {
            _ = w32.SetTextColor(mem_dc, if (is_active) active_text_color else inactive_text_color);
            var pr = title_rect;
            _ = w32.DrawTextW(
                mem_dc,
                bell_prefix.ptr,
                @intCast(bell_prefix.len),
                &pr,
                w32.DT_LEFT | w32.DT_VCENTER | w32.DT_SINGLELINE | w32.DT_NOPREFIX,
            );
            title_rect.left = @min(title_rect.left + textWidth(mem_dc, bell_prefix), title_rect.right);
        }
        if (title_len > 0) {
            _ = w32.SetTextColor(mem_dc, if (is_active) active_text_color else inactive_text_color);
            drawTitleText(
                mem_dc,
                self.tab_titles[i][0..title_len],
                title_rect,
                em,
                w32.DT_LEFT | w32.DT_VCENTER | w32.DT_SINGLELINE | w32.DT_END_ELLIPSIS | w32.DT_NOPREFIX,
            );
        }

        // Draw close button (×) — visible on active or hovered tabs.
        //
        // T204: this is a real icon button now. It used to be the odd one out
        // — the only strip control whose hover was a color change rather than
        // a lit fill ("why doesn't the x to close a tab have a similar
        // hover?"), and drawn as a U+00D7 text character in the tab TITLE
        // font, left-aligned in its box.
        if (is_active or is_hovered) {
            const close_hot = is_hovered and self.hover_close and
                @as(isize, @intCast(i)) == self.hover_tab;
            // A close button lights against whatever the tab under it is
            // filled with, not against the strip — otherwise its hover would
            // be computed off a surface it is not sitting on.
            const under: struct { r: u8, g: u8, b: u8 } = if (is_active)
                .{ .r = bg.r, .g = bg.g, .b = bg.b }
            else
                .{ .r = hover_r, .g = hover_g, .b = hover_b };
            paintIconButton(
                mem_dc,
                ib,
                m.closeRect(tab),
                .close,
                if (close_hot) .hover else .normal,
                under.r,
                under.g,
                under.b,
                if (close_hot) close_hover_color else close_normal_color,
            );
        }

        // T206 removed the inter-tab hairline: it existed only because
        // adjacent transparent tabs read as one run of text, and tabs now
        // have a real GAP and a real surface, so a rule between them would be
        // a third separator doing a job two others already do.
    }

    // --- Draw the strip's buttons ---
    //
    // The "+" travels with the last tab (WinUI `AddTabButton`) and the menu
    // button is pinned to the right edge (WinUI `TabStripFooter`), separated
    // by a real gap — pinning both right made them read as one slab. Tabs can
    // no longer overrun into this band at any count (see the layout module),
    // so there is nothing to repaint over first.
    paintIconButton(
        mem_dc,
        ib,
        strip.new_tab,
        .add,
        if (self.hover_new_tab) .hover else .normal,
        bar_r,
        bar_g,
        bar_b,
        inactive_text_color,
    );
    // T3768: the chevron beside it - Windows Terminal's split button, so the
    // shell list is visible rather than behind a right-click. Lit as pressed
    // while that list is open, the way the menu button is for its own menu.
    if (!strip.new_tab_menu.isEmpty()) {
        paintIconButton(
            mem_dc,
            ib,
            strip.new_tab_menu,
            .chevron_down,
            if (self.shell_menu_open)
                .active
            else if (self.hover_new_tab_menu) .hover else .normal,
            bar_r,
            bar_g,
            bar_b,
            inactive_text_color,
        );
    }

    // --- Draw menu (≡) button (T190, conditional since T260) ---
    // The menu being OPEN keeps it lit, which is how every Windows menu
    // button signals its popup belongs to it.
    //
    // The rect is ZERO on a window whose caption hosts the menu, and a zero
    // rect is asked about here rather than assumed harmless: `paintIconButton`
    // would happily paint a degenerate square at the origin, which is a glyph
    // in the top-left corner of the strip.
    if (!strip.menu.isEmpty()) {
        paintIconButton(
            mem_dc,
            ib,
            strip.menu,
            .menu,
            if (self.menu_open and !self.shell_menu_open)
                .active
            else if (self.hover_menu_btn) .hover else .normal,
            bar_r,
            bar_g,
            bar_b,
            inactive_text_color,
        );
        // The pending-update badge, on top of the glyph it marks (T1673).
        self.paintUpdateDot(mem_dc, ib, strip.menu, .{ .r = bar_r, .g = bar_g, .b = bar_b });
    }

    // --- The PINNED window title, in the drag band (T265) ---
    // Merged, `caption_layout` lays out no title on purpose — tabs are the
    // title, matching Windows Terminal — but a title the user explicitly
    // pinned (`--title`, `+rename`, Ctrl+Shift+R) is a documented feature
    // that would otherwise have NO on-screen affordance at 2+ tabs. It paints
    // in the empty band between the "+" and the seam, which is the STRIP's
    // half of the row (the caption's blit starts at the seam and could never
    // show it), and only while the pin exists: the fallback chain never
    // paints here, so an unpinned window still reads like the reference.
    // The text is the full composed window text (suffixes and all) — what
    // the titlebar would show if the strip went away.
    if (self.mergedChrome() and self.title_override != null) blk: {
        const cl = self.captionLayout() orelse break :blk;
        // The pair's right end when the chevron is there (T3768).
        const plus_paint = icon_button.targetBox(
            ib,
            if (strip.new_tab_menu.isEmpty()) strip.new_tab else strip.new_tab_menu,
        );
        const trect = caption_layout.mergedTitleRect(
            self.captionMetrics(),
            cl,
            plus_paint.right,
        );
        if (trect.isEmpty()) break :blk;
        var title_buf: [300]u16 = undefined;
        const n = w32.GetWindowTextW(hwnd, &title_buf, title_buf.len);
        if (n <= 0) break :blk;
        // The standalone caption title's color (`pal.text`), not a tab
        // label's: this is the WINDOW's title, and one chrome surface keeps
        // one title color.
        _ = w32.SetTextColor(mem_dc, active_text_color);
        drawTitleText(
            mem_dc,
            title_buf[0..@intCast(n)],
            stripRect(trect),
            em,
            w32.DT_LEFT | w32.DT_VCENTER | w32.DT_SINGLELINE | w32.DT_END_ELLIPSIS | w32.DT_NOPREFIX,
        );
    }

    // --- BitBlt to screen ---
    // The strip's whole coordinate space still has its own top at 0; this is
    // the single place it is placed in the client area, under the caption band
    // (T254). Keeping the offset here rather than threading it through every
    // rect is what stops the paint and the hit tests from drifting apart —
    // `handleTabBarClick` and friends subtract the same `tabBarTop()`.
    //
    // Merged (T205) the strip owns only `[0, band_left)` of the row and the
    // caption owns the rest — the mirror image of `paintCaption`'s blit, and
    // the reason a caption repaint cannot erase a tab.
    const blit_w = if (self.mergedChrome()) blk: {
        const l = self.captionLayout() orelse break :blk client_w;
        break :blk @min(l.band_left, client_w);
    } else client_w;
    if (blit_w <= 0) return;
    _ = w32.BitBlt(hdc_screen, 0, self.tabBarTop(), blit_w, bar_h, mem_dc, 0, 0, w32.SRCCOPY);
}
