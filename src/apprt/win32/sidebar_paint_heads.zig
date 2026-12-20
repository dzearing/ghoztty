const PaneSidebar = @import("PaneSidebar.zig");

const std = @import("std");
const builtin = @import("builtin");
const build_config = @import("../../build_config.zig");
const w32 = @import("win32.zig");
const brush_cache = @import("brush_cache.zig");
const clipboard_open = @import("clipboard_open.zig");
const FrameClock = @import("FrameClock.zig");
const frame_clock = @import("frame_clock.zig");
const pane_sidebar = @import("pane_sidebar.zig");
const outline = @import("pane_sidebar_outline.zig");
const IpcHandlers = @import("IpcHandlers.zig");
const tips = @import("pane_sidebar_tips.zig");
const sidebar_prefs = @import("pane_sidebar_prefs.zig");
const configpkg = @import("../../config.zig");
const shared_mod = @import("pane_sidebar_shared.zig");
const row_menu = @import("pane_sidebar_menu.zig");
const add_rules = @import("pane_sidebar_add.zig");
const rename_rules = @import("pane_sidebar_rename.zig");
const search_field = @import("pane_sidebar_search.zig");
const scroll_mod = @import("pane_sidebar_scroll.zig");
const motion = @import("pane_sidebar_motion.zig");
const child_comp = @import("child_comp.zig");
const sheen_comp = @import("pane_sidebar_sheen_comp.zig");
const sheen_layers = @import("pane_sidebar_sheen_layers.zig");
const reorder_comp = @import("pane_sidebar_reorder_comp.zig");
const comp_overlay = @import("../../renderer/comp_overlay.zig");
const reorder = @import("pane_sidebar_reorder.zig");
const pane_sidebar_order = @import("pane_sidebar_order.zig");
const window_order = @import("pane_sidebar_window_order.zig");
const cross_drop = @import("pane_sidebar_cross_drop.zig");
const transition = @import("pane_sidebar_transition.zig");
const xf = @import("pane_sidebar_xfade.zig");
const list_comp = @import("pane_sidebar_transition_comp.zig");
const Dib32 = @import("dib32.zig");
const rim_cache_mod = @import("pane_sidebar_rim_cache.zig");
const card_surface = @import("pane_sidebar_card_surface.zig");
const desk_palette = @import("desk_palette.zig");
const chrome_comp = @import("chrome_comp.zig");
const App = @import("App.zig");
const toc = @import("viewer_toc_layout.zig");
const color_math = @import("color_math.zig");
const pane_hue = @import("pane_hue.zig");
const chrome_theme = @import("chrome_theme.zig");
const system_colors = @import("system_colors.zig");
const tooltip_window = @import("tooltip_window.zig");
const banner_card = @import("banner_card.zig");
const type_ramp = @import("type_ramp.zig");
const list_selection = @import("list_selection.zig");
const icon_button = @import("icon_button.zig");
const icon_button_paint = @import("icon_button_paint.zig");
const pane_elevation = @import("pane_elevation.zig");
const pane_drop = @import("pane_drop.zig");
const drop_highlight = @import("drop_highlight.zig");
const PaneView = @import("PaneView.zig");
const Window = @import("Window.zig");
const PaneDesk = @import("PaneDesk.zig");
const gutter_bar = @import("gutter_bar.zig");
const gutter_bar_dc = @import("gutter_bar_dc.zig");
const sidebar_symbol = @import("sidebar_symbol.zig");
const sidebar_symbol_dc = @import("sidebar_symbol_dc.zig");
const dashed_well_dc = @import("dashed_well_dc.zig");
const busy_light = @import("busy_light.zig");
const sidebar_refresh = @import("sidebar_refresh.zig");
const sidebar_entries = @import("sidebar_entries.zig");
const sidebar_drop_paint = @import("sidebar_drop_paint.zig");
const sidebar_reorder_motion = @import("sidebar_reorder_motion.zig");
const sidebar_item_drag = @import("sidebar_item_drag.zig");
const sidebar_list_motion = @import("sidebar_list_motion.zig");
const sidebar_column = @import("sidebar_column.zig");
const sidebar_paint_rows = @import("sidebar_paint_rows.zig");
const pane_roster = @import("pane_roster.zig");

const Group = PaneSidebar.Group;
const Theme = PaneSidebar.Theme;
const drawText = PaneSidebar.drawText;
const fillRect = PaneSidebar.fillRect;
const fillRound = PaneSidebar.fillRound;
const fromRef = PaneSidebar.fromRef;
const glyph = PaneSidebar.glyph;
const glyph_add = PaneSidebar.glyph_add;
const glyph_app_window = PaneSidebar.glyph_app_window;
const glyph_chevron_down = PaneSidebar.glyph_chevron_down;
const glyph_chevron_right = PaneSidebar.glyph_chevron_right;
const glyph_close = PaneSidebar.glyph_close;
const glyph_close_circle = PaneSidebar.glyph_close_circle;
const glyph_rename = PaneSidebar.glyph_rename;
const glyph_search = PaneSidebar.glyph_search;
const header_symbol_dip = PaneSidebar.header_symbol_dip;
const itemSibling = PaneSidebar.itemSibling;
const joinAlpha = PaneSidebar.joinAlpha;
const join_ring_dip = PaneSidebar.join_ring_dip;
const log = PaneSidebar.log;
const rgb = PaneSidebar.rgb;
const roundRectDistance = PaneSidebar.roundRectDistance;
const ruleColor = PaneSidebar.ruleColor;
const shade = PaneSidebar.shade;
const strokeRound = PaneSidebar.strokeRound;
const symbol = PaneSidebar.symbol;
const tray_symbol_dip = PaneSidebar.tray_symbol_dip;
const tray_symbol_dip_rail = PaneSidebar.tray_symbol_dip_rail;
const ungrouped_caption = PaneSidebar.ungrouped_caption;
const windowFade = PaneSidebar.windowFade;

/// The search field's text box: right of the magnifier, left of the clear
/// button (or the field's own `sm` inset while there is nothing to clear).
pub fn searchTextBox(self: *const PaneSidebar, l: *const pane_sidebar.Layout) pane_sidebar.Rect {
    const sm = pane_sidebar.px(pane_sidebar.sm_dip, self.scale);
    const r = l.search;
    const left = r.left + sm + pane_sidebar.px(pane_sidebar.row_button_dip, self.scale) + sm;
    const right = if (l.search_text) l.search_clear.left - sm else r.right - sm;
    return .{ .left = left, .top = r.top, .right = @max(right, left), .bottom = r.bottom };
}

/// How far the query is scrolled left so the caret stays in view, measured
/// with `hdc`'s current font.
pub fn searchScroll(self: *const PaneSidebar, hdc: w32.HDC, box: pane_sidebar.Rect) i32 {
    const caret_x = textWidth(hdc, self.search.text()[0..self.search.caret]);
    return search_field.scrollFor(caret_x, box.width() - 1);
}

/// The all-windows search field (T1877): Mac's soft capsule in the design
/// system's input shape - a 4 DIP rounded well a step off the surface, the
/// viewer find card's field - with the magnifier leading, the "Search"
/// placeholder or the query, and the clear button once there is one. While
/// the column holds the keyboard the caret shows and the well carries the
/// accent underline a Windows text box shows when it is focused.
pub fn paintSearch(self: *PaneSidebar, hdc: w32.HDC, l: *const pane_sidebar.Layout, t: Theme) void {
    const r = l.search;
    if (r.width() <= 0) return;
    const s = self.scale;
    const sm = pane_sidebar.px(pane_sidebar.sm_dip, s);
    const radius = pane_sidebar.px(4, s);
    const well = shade(t.surface, if (t.dark) -14 else 14);
    fillRound(hdc, r, radius, rgb(well));
    if (self.search_focus) {
        const line = @max(pane_sidebar.px(2, s), 1);
        fillRect(hdc, .{ .left = r.left + radius, .top = r.bottom - line, .right = r.right - radius, .bottom = r.bottom }, rgb(t.accent));
    }

    const box = pane_sidebar.px(pane_sidebar.row_button_dip, s);
    const gtop = r.top + @divTrunc(r.height() - box, 2);
    // The magnifier labels the field; it is not a button.
    glyph(hdc, s, .{ .left = r.left + sm, .top = gtop, .right = r.left + sm + box, .bottom = gtop + box }, glyph_search, 11, t.secondary);

    const tb = self.searchTextBox(l);
    if (self.title_font) |f| _ = w32.SelectObject(hdc, @ptrCast(f));
    const text = self.search.text();
    var off: i32 = 0;
    if (text.len == 0) {
        drawText(hdc, std.unicode.utf8ToUtf16LeStringLiteral("Search"), tb, t.secondary, w32.DT_VCENTER | w32.DT_END_ELLIPSIS);
    } else {
        off = self.searchScroll(hdc, tb);
        const saved = w32.SaveDC(hdc);
        _ = w32.IntersectClipRect(hdc, tb.left, tb.top, tb.right, tb.bottom);
        drawText(hdc, text, .{ .left = tb.left - off, .top = tb.top, .right = tb.left - off + 100000, .bottom = tb.bottom }, t.text, w32.DT_VCENTER);
        _ = w32.RestoreDC(hdc, saved);
    }
    if (self.search_focus) {
        const cx = tb.left + textWidth(hdc, text[0..self.search.caret]) - off;
        const ch = self.metrics.title_h;
        const ctop = r.top + @divTrunc(r.height() - ch, 2);
        fillRect(hdc, .{ .left = cx, .top = ctop, .right = cx + @max(pane_sidebar.px(1, s), 1), .bottom = ctop + ch }, t.text);
    }

    if (l.search_text) {
        const b = l.search_clear;
        const state: icon_button.State = if (self.hoverIs(.search_clear))
            (if (std.meta.eql(self.pressed, pane_sidebar.Hit.search_clear)) .pressed else .hover)
        else
            .normal;
        if (icon_button.paintsFill(state)) {
            fillRound(hdc, b, radius, rgb(shade(well, icon_button.fillDelta(state, t.dark))));
        }
        glyph(hdc, s, b, glyph_close_circle, 13, t.secondary);
    }
}

/// The caret index a click at `x` (in the column's client coordinates) lands
/// on: the boundary nearest the point, measured the way `paintSearch` lays
/// the text out.
pub fn searchCaretAt(self: *PaneSidebar, x: i32) usize {
    const l = self.currentLayout();
    const tb = self.searchTextBox(&l);
    const dc = w32.CreateCompatibleDC(null) orelse return self.search.len;
    defer _ = w32.DeleteDC(dc);
    if (self.title_font) |f| _ = w32.SelectObject(dc, @ptrCast(f));
    const off = self.searchScroll(dc, tb);
    const text = self.search.text();
    const target = x - tb.left + off;
    var prev: i32 = 0;
    for (1..text.len + 1) |i| {
        const wdt = textWidth(dc, text[0..i]);
        if (wdt >= target) return if (target - prev < wdt - target) i - 1 else i;
        prev = wdt;
    }
    return text.len;
}

/// The all-windows toggle (Mac's `.windows(filled:)` header button): two
/// stacked windows, the front one filled while every window is shown. On/off
/// is read from the glyph, never from a fill (Mac `PaneSidebarHeaderButton`),
/// so the button fills only under the pointer, like its neighbours.
pub fn paintScope(self: *PaneSidebar, hdc: w32.HDC, l: *const pane_sidebar.Layout, t: Theme) void {
    if (l.scope.width() <= 0) return;
    const state: icon_button.State = if (self.hoverIs(.scope))
        (if (std.meta.eql(self.pressed, pane_sidebar.Hit.scope)) .pressed else .hover)
    else
        .normal;
    const inset = pane_sidebar.px(2, self.scale); // design system: fill inset xs
    const f: pane_sidebar.Rect = .{ .left = l.scope.left + inset, .top = l.scope.top + inset, .right = l.scope.right - inset, .bottom = l.scope.bottom - inset };
    if (icon_button.paintsFill(state)) {
        fillRound(hdc, f, pane_sidebar.px(4, self.scale), rgb(shade(t.surface, icon_button.fillDelta(state, t.dark))));
    }
    symbol(hdc, self.scale, l.scope, .{ .windows = self.all_windows }, header_symbol_dip, t.text);
}

/// The header's new-window + (T2323, Mac's `.plus` header button): a plain
/// icon button beside the all-windows toggle, never checked.
pub fn paintAdd(self: *PaneSidebar, hdc: w32.HDC, l: *const pane_sidebar.Layout, t: Theme) void {
    if (l.add.width() <= 0) return;
    const state: icon_button.State = if (self.hoverIs(.add))
        (if (std.meta.eql(self.pressed, pane_sidebar.Hit.add)) .pressed else .hover)
    else
        .normal;
    const inset = pane_sidebar.px(2, self.scale); // design system: fill inset xs
    const f: pane_sidebar.Rect = .{ .left = l.add.left + inset, .top = l.add.top + inset, .right = l.add.right - inset, .bottom = l.add.bottom - inset };
    if (icon_button.paintsFill(state)) {
        fillRound(hdc, f, pane_sidebar.px(4, self.scale), rgb(shade(t.surface, icon_button.fillDelta(state, t.dark))));
    }
    symbol(hdc, self.scale, l.add, .plus, header_symbol_dip, t.text);
}

/// The tray's header: its hairline, and - in the panel - its `STASHED`
/// caption. The rail draws the hairline alone.
pub fn paintTrayHeader(self: *PaneSidebar, hdc: w32.HDC, l: *const pane_sidebar.Layout, t: Theme) void {
    if (l.section_rule) |r| fillRect(hdc, r, ruleColor(t));
    if (l.mode != .expanded) return;
    const cap = l.stashed_caption orelse return;
    var buf: [32]u8 = undefined;
    // Only a tray that holds something is captioned (T2313, Mac
    // 82b9c5501), so the caption always carries the count.
    const stashed = self.entries.items.len - l.first_stashed;
    const text8 = std.fmt.bufPrint(&buf, "STASHED \u{00B7} {d}", .{stashed}) catch "STASHED";
    var wbuf: [32]u16 = undefined;
    const wn = std.unicode.utf8ToUtf16Le(&wbuf, text8) catch 0;
    if (self.caption_bold_font) |f| _ = w32.SelectObject(hdc, @ptrCast(f));
    // In by its rows' level under this window's header (T2324).
    const indent = if (l.first_stashed < l.count) l.indent[l.first_stashed] else 0;
    drawText(hdc, wbuf[0..wn], .{ .left = l.caption_x + indent, .top = cap.top, .right = cap.right, .bottom = cap.bottom }, t.secondary, w32.DT_VCENTER);
}

/// Where the tray's header draws (`paintTrayHeader`), across the viewport:
/// what the tree takes of it while it slides (T2849). Null: it has none.
pub fn trayHeaderRect(l: *const pane_sidebar.Layout) ?pane_sidebar.Rect {
    var r = l.section_rule orelse return null;
    if (l.mode == .expanded) if (l.stashed_caption) |c| {
        r.top = @min(r.top, c.top);
        r.bottom = @max(r.bottom, c.bottom);
    };
    if (l.viewport.width() > 0) {
        r.left = l.viewport.left;
        r.right = l.viewport.right;
    }
    return r;
}

/// The outline's own furniture (T1829): the hairlines between windows and
/// the project and window headers - no divider or caption before a window's
/// stash (T2313, Mac 47b39b1cb). Rows are painted by the caller, as in the
/// single roster.
pub fn paintOutline(self: *PaneSidebar, hdc: w32.HDC, l: *const pane_sidebar.Layout, t: Theme) void {
    const rule_color = ruleColor(t);
    for (l.rules[0..l.rule_count]) |r| fillRect(hdc, r, rule_color);
    for (l.heads[0..l.head_count], 0..) |hd, k| {
        if (hd.index >= self.groups.items.len) continue;
        // The pinned header is painted over the rows, by `paintSticky`; a
        // held one over everything, by `paintHeldItem` (T2337).
        if (l.sticky == k or self.lifted_heads.isSet(k)) continue;
        // Under the header's own paint: the wash is its background.
        self.paintJoinGlow(hdc, hd, t);
        self.paintHead(hdc, hd, k, self.groups.items[hd.index], t);
    }
}

/// A project header while a window is dragged into its group (T2338, Mac
/// `PaneSidebarJoinHighlight`): lit with a soft accent wash and a glow beyond
/// its edge, no outline (T2526, Mac cb9e28ff2), so a drop just past its last
/// window reads as joining it rather than landing after it. Only in the
/// window dragged in: a drag here is this sidebar's own, so other windows'
/// lists never light.
pub fn paintJoinGlow(self: *PaneSidebar, hdc: w32.HDC, hd: pane_sidebar.Head, t: Theme) void {
    if (hd.kind != .project) return;
    const d = if (self.item_drag) |*x| x else return;
    if (!d.cross) return;
    const row = itemSibling(d, &self.groups.items[hd.index], .project) orelse return;
    const strength = joinAlpha(d, row, self.paint_ms);
    if (strength <= 0) return;
    const r = hd.rect;
    const radius = pane_sidebar.px(toc.row_corner_dip, self.scale);
    const glow = pane_sidebar.px(reorder.join_glow_dip, self.scale);
    const box: pane_sidebar.Rect = .{ .left = r.left - glow, .top = r.top - glow, .right = r.right + glow, .bottom = r.bottom + glow };
    const w = box.width();
    const h = box.height();
    if (w <= 0 or h <= 0) return;
    const dib = Dib32.create(hdc, w, h) orelse return;
    defer dib.destroy();
    const uw: usize = @intCast(w);
    for (0..@intCast(h)) |y| {
        for (dib.pixels[y * uw ..][0..uw], 0..) |*p, x| {
            const dist = roundRectDistance(@as(i32, @intCast(x)) - glow, @as(i32, @intCast(y)) - glow, r.width(), r.height(), radius);
            const a = std.math.clamp(reorder.joinAlpha(dist, @floatFromInt(glow)) * strength, 0, 1);
            // The accent, premultiplied.
            const ch = struct {
                fn f(c: u8, alpha: f64) u32 {
                    return @intFromFloat(@round(@as(f64, @floatFromInt(c)) * alpha));
                }
            }.f;
            p.* = (@as(u32, @intFromFloat(@round(a * 255))) << 24) | (ch(t.accent.r, a) << 16) | (ch(t.accent.g, a) << 8) | ch(t.accent.b, a);
        }
    }
    _ = w32.AlphaBlend(hdc, box.left, box.top, w, h, dib.dc, 0, 0, w, h, .{
        .SourceConstantAlpha = 255,
        .AlphaFormat = w32.AC_SRC_ALPHA,
    });
    if (!self.join_logged) {
        self.join_logged = true;
        log.info("pane sidebar join glow drawn project={s}", .{d.rowProject(row) orelse ""});
    }
}

/// A window header (Mac `PaneSidebarWindowHeader`) or a project header
/// (`PaneSidebarProjectHeader`): chevron, name, and at the trailing edge the
/// window's pane count or the project's window count (a window's question
/// badge went with T2280, Mac 2924ea5cc). Another window's header lights on
/// hover, since a click raises it, and is accent while it comes forward.
/// This window's, folded, carries the selection a row would (T2340, Mac
/// c4dbe30be): its selected pane is inside the fold; open among other
/// windows, the unaccented pill (T2446, Mac 9e2e2902a).
pub fn paintHead(self: *PaneSidebar, hdc: w32.HDC, hd: pane_sidebar.Head, k: usize, g: Group, t: Theme) void {
    self.paint_placed = null;
    self.paintHeadBody(hdc, hd, k, g, t);
    self.sheenText(hdc, paintHeadBody, .{ hd, k, g, t });
}

pub fn paintHeadBody(self: *PaneSidebar, hdc: w32.HDC, hd: pane_sidebar.Head, k: usize, g: Group, t: Theme) void {
    const sm = pane_sidebar.px(pane_sidebar.sm_dip, self.scale);
    const text_inset = pane_sidebar.px(toc.text_inset_dip, self.scale);
    const hovered = self.hoverIs(.{ .head = k }) or self.hoverIs(.{ .head_fold = k }) or self.hoverIs(.{ .head_close = k }) or
        self.hoverIs(.{ .head_add = k }) or self.hoverIs(.{ .head_rename = k });
    const project = hd.kind == .project;
    // Renamed in place (T2339): the count stays, the buttons stay away.
    const editing = self.renamingHead(hd, g);
    var under = t.surface;
    const folded = if (project) self.folded_projects.contains(g.project_key) else self.groupFolded(g.key, self.filterActive());
    const selection = self.headDrawnSelection(hd, g);
    const selected = selection != .none;
    const emphasized = selection == .accent and self.isEmphasized();
    if (selected or (hovered and (project or !g.own))) {
        const sel = list_selection.rowPaint(t.surface, t.accent, .{ .selected = selected, .focused = emphasized, .hovered = hovered and !selected, .focus_visible = false });
        if (sel.fill) |f| {
            if (!self.paint_text_only) fillRound(hdc, hd.rect, pane_sidebar.px(toc.row_corner_dip, self.scale), rgb(f));
            under = f;
        }
        if (!self.paint_text_only) if (sel.indicator) |c| {
            const r = hd.rect;
            const bar = toc.selectionIndicator(r.height(), self.scale);
            fillRound(hdc, .{ .left = r.left + bar.left, .top = r.top + bar.top, .right = r.left + bar.left + bar.width, .bottom = r.top + bar.top + bar.height }, bar.radius, rgb(c));
        };
    }
    // Folded, a window's row sheens while any of its panes works (T2447, Mac
    // 9e2e2902a): the same sheen as a pane's row, over the fill and under the
    // text. Asked open too, so the sheen fades out as the window unfolds.
    if (!project and !self.paint_text_only) {
        const shows = pane_sidebar.headShowsBusy(hd.kind, folded, g.busy);
        const radius = pane_sidebar.px(toc.row_corner_dip, self.scale);
        self.paintOverlay(hdc, hd.rect, radius, self.sheenFor(windowFade(g), shows, hd.rect), null, t);
        // A pane dragged over this window's group would join it (T1879, Mac
        // `PaneSidebarWindowHeader.isDropTarget`): the header's 2pt accent
        // ring, as the rail's tile rings (T2449).
        if (self.join_tile) |jk| if (jk == g.key) {
            strokeRound(hdc, hd.rect, radius, rgb(t.accent), @max(pane_sidebar.px(join_ring_dip, self.scale), 1));
        };
    }
    glyph(hdc, self.scale, hd.chevron, if (folded) glyph_chevron_right else glyph_chevron_down, 8, t.secondary);
    // A window's icon, in its panes' icon column (T2340, Mac 28f6cde09).
    if (hd.icon.width() > 0) glyph(hdc, self.scale, hd.icon, glyph_app_window, 12, t.secondary);

    // The trailing count first, so the name knows its room. Hovered, the
    // pencil, + and x take the count's place (T2298, T2323, T2339; Mac
    // 345be6b02, 44aa923f0, a13bf6f43); the name stops short of the x either
    // way, so nothing shifts when they appear, and gives way to the pencil
    // and the + only while they are up.
    const x = pane_sidebar.headCloseRect(hd, self.scale);
    const plus = pane_sidebar.headAddRect(hd, self.scale);
    const pencil = pane_sidebar.headRenameRect(hd, self.scale);
    const buttons = hovered and !editing;
    var right = hd.rect.right - text_inset;
    const text_r: pane_sidebar.Rect = .{ .left = hd.label_x, .top = hd.chevron.top - pane_sidebar.px(6, self.scale), .right = right, .bottom = hd.chevron.bottom + pane_sidebar.px(6, self.scale) };
    {
        var nb: [16]u8 = undefined;
        const count8 = std.fmt.bufPrint(&nb, "{d}", .{if (project) g.project_size else g.panes}) catch "";
        var cw: [16]u16 = undefined;
        const cn = std.unicode.utf8ToUtf16Le(&cw, count8) catch 0;
        if (self.caption_font) |f| _ = w32.SelectObject(hdc, @ptrCast(f));
        const w = textWidth(hdc, cw[0..cn]);
        if (buttons) {
            self.paintRowButton(hdc, .{ .head_rename = k }, pencil, glyph_rename, under, t);
            self.paintRowButton(hdc, .{ .head_add = k }, plus, glyph_add, under, t);
            self.paintRowButton(hdc, .{ .head_close = k }, x, glyph_close, under, t);
        } else drawText(hdc, cw[0..cn], liftedText(.{ .left = right - w, .top = text_r.top, .right = right, .bottom = text_r.bottom }, self.metrics.caption_drop), t.secondary, w32.DT_VCENTER | w32.DT_RIGHT);
        right = @min(right - w, if (buttons) pencil.left else x.left) - sm;
    }

    // The field holds the name in its own weight: the project as typed in
    // the titles (the header shows it upper-cased), a window's whole title.
    if (editing) {
        const font = if (project) self.caption_bold_font else self.title_bold_font;
        if (font) |f| _ = w32.SelectObject(hdc, @ptrCast(f));
        const line_h = if (project) self.metrics.caption_h else self.metrics.title_h;
        const top = hd.chevron.centerY() - @divTrunc(line_h, 2);
        self.paintRenameField(hdc, .{ .left = hd.label_x, .top = top, .right = right, .bottom = top + line_h }, font, under, t);
        return;
    }
    if (project) {
        if (self.caption_bold_font) |f| _ = w32.SelectObject(hdc, @ptrCast(f));
        // The Ungrouped header (T2524) is captioned: a blank band read as a
        // group with no name, Mac found.
        const caption = if (g.project.len == 0) ungrouped_caption else g.project;
        drawText(hdc, caption, liftedText(.{ .left = hd.label_x, .top = text_r.top, .right = right, .bottom = text_r.bottom }, self.metrics.caption_drop), t.secondary, w32.DT_VCENTER | w32.DT_END_ELLIPSIS);
        return;
    }
    // The PARENT row: the window's name at a group's weight, then - on
    // this window's, among other windows - a quiet "This Window" (a tab of a
    // tabbed window says "This Tab": its window's other tabs are listed
    // beside it). Heading the single roster it says nothing (T2324, Mac
    // e94a9737e `showsThisWindowTag`): only among others does it need saying.
    if (self.title_bold_font) |f| _ = w32.SelectObject(hdc, @ptrCast(f));
    const tag = if (g.tabbed) std.unicode.utf8ToUtf16LeStringLiteral("This Tab") else std.unicode.utf8ToUtf16LeStringLiteral("This Window");
    const tagged = pane_sidebar.showsThisWindowTag(g.own, self.all_windows);
    var name_right = right;
    var tag_w: i32 = 0;
    if (tagged) {
        if (self.caption_font) |f| _ = w32.SelectObject(hdc, @ptrCast(f));
        tag_w = textWidth(hdc, tag);
        if (self.title_bold_font) |f| _ = w32.SelectObject(hdc, @ptrCast(f));
        const gap = pane_sidebar.px(5, self.scale);
        const name_w = textWidth(hdc, g.label);
        // The name takes what it needs; the tag gives way first.
        name_right = @min(right, hd.label_x + name_w);
        if (name_right + gap + tag_w > right) name_right = @max(hd.label_x, right - gap - tag_w);
    }
    drawText(hdc, g.label, liftedText(.{ .left = hd.label_x, .top = text_r.top, .right = name_right, .bottom = text_r.bottom }, self.metrics.title_drop), t.text, w32.DT_VCENTER | w32.DT_END_ELLIPSIS);
    if (tagged) {
        if (self.caption_font) |f| _ = w32.SelectObject(hdc, @ptrCast(f));
        const left = name_right + pane_sidebar.px(5, self.scale);
        drawText(hdc, tag, liftedText(.{ .left = left, .top = text_r.top, .right = right, .bottom = text_r.bottom }, self.metrics.caption_drop), t.secondary, w32.DT_VCENTER | w32.DT_END_ELLIPSIS);
    }
}

/// `r` raised by `drop` px (T4378): a line of text whose letters then sit on
/// the middle of the box an icon beside it is centred in (`opticalDrop`).
pub fn liftedText(r: pane_sidebar.Rect, drop: i32) pane_sidebar.Rect {
    return .{ .left = r.left, .top = r.top - drop, .right = r.right, .bottom = r.bottom - drop };
}

pub fn textWidth(hdc: w32.HDC, text: []const u16) i32 {
    if (text.len == 0) return 0;
    var r = w32.RECT{ .left = 0, .top = 0, .right = 100000, .bottom = 0 };
    _ = w32.DrawTextW(hdc, text.ptr, @intCast(text.len), &r, w32.DT_CALCRECT | w32.DT_SINGLELINE | w32.DT_NOPREFIX);
    return r.right - r.left;
}

/// The empty tray's well (T1844, T2276, T2358; Mac 543489bca
/// `PaneSidebarEmptyStashSlot`): a dashed outline with Mac's tray mark - and,
/// as a row, what it is for, centred together as Mac's `HStack` is. Faint at
/// rest ("Drag a pane here to stash it"), brighter during a drag ("Drop to
/// stash - it keeps running"), and lit in the accent when the drag would land
/// in it: the outline and the mark turn the accent, the outline thickens from
/// 1 to 1.5 DIP, and an accent wash at 10% fills the well, eased over 0.15 s.
/// Mac's tertiary ink is the secondary here: the design system's contrast
/// floor has no fainter text, so the outline carries the rest/drag difference.
pub fn paintDropSlot(self: *PaneSidebar, hdc: w32.HDC, l: *const pane_sidebar.Layout, t: Theme) void {
    const r = l.drop_slot orelse return;
    const hot: f32 = @floatCast(self.trayHotAmount(self.paint_ms));
    const rest = color_math.mix(t.surface, t.ink, if (self.drag_active) 0.30 else 0.14);
    const outline_color = color_math.mix(rest, t.accent, hot);
    dashed_well_dc.paint(self.alloc, hdc, .{ .left = r.left, .top = r.top, .right = r.right, .bottom = r.bottom }, .{
        .w = 0,
        .h = 0,
        .radius = @floatFromInt(pane_sidebar.px(toc.row_corner_dip, self.scale)),
        .line = (1 + 0.5 * hot) * self.scale,
        .on = 4 * self.scale,
        .off = 3 * self.scale,
    }, rgb(outline_color), rgb(t.accent), 0.10 * hot);
    const ink = rgb(color_math.mix(fromRef(t.secondary), t.accent, hot));
    if (l.mode != .expanded) {
        symbol(hdc, self.scale, r, .tray, tray_symbol_dip_rail, ink);
        return;
    }
    const icon_w = pane_sidebar.px(tray_symbol_dip, self.scale);
    const gap = pane_sidebar.px(6, self.scale);
    if (self.caption_font) |f| _ = w32.SelectObject(hdc, @ptrCast(f));
    const label = if (self.drag_active)
        std.unicode.utf8ToUtf16LeStringLiteral("Drop to stash \u{2014} it keeps running")
    else
        std.unicode.utf8ToUtf16LeStringLiteral("Drag a pane here to stash it");
    // Mark and label centred as one, the label giving way (ellipsis) when the
    // well is too narrow for both.
    const text_inset = pane_sidebar.px(toc.text_inset_dip, self.scale);
    const room = @max(r.width() - 2 * text_inset - icon_w - gap, 0);
    const text_w = @min(textWidth(hdc, label), room);
    const left = r.left + @divTrunc(r.width() - (icon_w + gap + text_w), 2);
    const icon_r: pane_sidebar.Rect = .{ .left = left, .top = r.top, .right = left + icon_w, .bottom = r.bottom };
    symbol(hdc, self.scale, icon_r, .tray, tray_symbol_dip, ink);
    drawText(hdc, label, .{
        .left = icon_r.right + gap,
        .top = r.top,
        .right = icon_r.right + gap + text_w,
        .bottom = r.bottom,
    }, ink, w32.DT_VCENTER | w32.DT_END_ELLIPSIS);
}
