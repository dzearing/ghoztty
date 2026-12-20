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
const pane_roster = @import("pane_roster.zig");

const debugNoTextLift = PaneSidebar.debugNoTextLift;
const log = PaneSidebar.log;

// -------------------------------------------------------------------------
// Drag and drop (T1844)
// -------------------------------------------------------------------------

/// The sidebar as a pane-drop target, in screen coordinates.
pub const DropGeometry = struct {
    /// Anywhere on it means stash: the column.
    sidebar: pane_drop.Rect,
    /// The stashed rows (rail tiles), top to bottom.
    rows: []const pane_drop.Rect,
    /// The empty "Drop to stash" slot, while a drag shows one.
    slot: ?pane_drop.Rect,
    /// This window's LIST rows - its panes on the grid, in the list's order
    /// (T2303) - and where the tray begins below them (`pane_drop.sidebarHit`).
    list: []const pane_drop.PaneRect = &.{},
    tray_top: ?i32 = null,
    /// The collapsed all-windows rail's tiles for OTHER window tabs (T2449):
    /// a drop on one joins that tab (`pane_drop.sidebarHit`).
    tiles: []const pane_drop.WindowTile = &.{},
};

/// The drop target this sidebar presents right now, or null while it is
/// hidden (Mac: a sidebar hidden outright is not a target; the rail always
/// is). Rows are written into `rows_out` (the list's into `list_out`, a rail
/// of windows' tiles into `tiles_out`) and borrowed by the answer.
pub fn dropGeometry(
    self: *PaneSidebar,
    rows_out: []pane_drop.Rect,
    list_out: []pane_drop.PaneRect,
    tiles_out: []pane_drop.WindowTile,
) ?DropGeometry {
    if (self.mode == .hidden) return null;
    if (w32.IsWindowVisible(self.hwnd) == 0) return null;
    var col: w32.RECT = undefined;
    if (w32.GetWindowRect(self.hwnd, &col) == 0) return null;
    var origin = w32.POINT{ .x = 0, .y = 0 };
    _ = w32.ClientToScreen(self.hwnd, &origin);
    const l = self.currentLayout();
    const area: pane_drop.Rect = .{ .left = col.left, .top = col.top, .right = col.right, .bottom = col.bottom };
    // A rail of windows has no pane rows to place among (T2445): the column
    // is the tray, as a rail with no list is - but a tile standing for
    // another window tab takes the drop into that tab (T2449, Mac
    // `windowGroups`). This window's own tile stays the tray's.
    if (l.windowTiles()) {
        var nt: usize = 0;
        for (0..@min(l.count, self.entries.items.len)) |i| {
            if (nt == tiles_out.len) break;
            const g = self.tileGroup(i) orelse continue;
            if (g.own or !l.shown(i)) continue;
            const v = scroll_mod.visible(&l, l.items[i]);
            if (v.height() <= 0) continue;
            const hwnd = g.window.hwnd orelse continue;
            tiles_out[nt] = .{ .window = @intFromPtr(hwnd), .tab = g.key, .rect = toScreen(v, origin) };
            nt += 1;
        }
        return .{ .sidebar = area, .rows = rows_out[0..0], .slot = null, .tiles = tiles_out[0..nt] };
    }
    var n: usize = 0;
    var i = l.first_stashed;
    const end = if (l.outline) l.stash_end else l.count;
    while (i < end and n < rows_out.len) : (i += 1) {
        // A stashed row folded out of sight - or scrolled out of it (T1878)
        // - is no place to drop between; one half in view offers that half.
        if (!l.shown(i)) continue;
        const v = scroll_mod.visible(&l, l.items[i]);
        if (v.height() <= 0) continue;
        rows_out[n] = toScreen(v, origin);
        n += 1;
    }
    const slot: ?pane_drop.Rect = if (l.drop_slot) |sl| blk: {
        const v = scroll_mod.visible(&l, sl);
        break :blk if (v.height() > 0) toScreen(v, origin) else null;
    } else null;
    // The list: this window's grid rows (T2303). A row scrolled out of sight
    // keeps its laid-out place - the index counts it either way - so it is
    // listed unclipped, as the order is.
    var nl: usize = 0;
    var last_list: ?pane_sidebar.Rect = null;
    for (0..@min(l.count, self.entries.items.len)) |li| {
        const e = self.entries.items[li];
        if (!e.own or e.section != .grid or !l.shown(li)) continue;
        last_list = l.items[li];
        if (nl == list_out.len) continue;
        list_out[nl] = .{ .id = e.pane.paneId(), .rect = toScreen(l.items[li], origin) };
        nl += 1;
    }
    // The expanded outline's OTHER window groups (T1879, Mac `windowGroups`
    // over `PaneSidebarGroupFrames`): a drop anywhere on one - its header or
    // its rows - sends the pane into that window tab. This window's own group
    // stays the list's and the tray's.
    var nt: usize = 0;
    if (l.outline) {
        for (self.groups.items, 0..) |g, gi| {
            if (nt == tiles_out.len) break;
            if (g.own) continue;
            const v = scroll_mod.visible(&l, l.groupSpan(gi));
            if (v.height() <= 0) continue;
            const hwnd = g.window.hwnd orelse continue;
            tiles_out[nt] = .{ .window = @intFromPtr(hwnd), .tab = g.key, .rect = toScreen(v, origin) };
            nt += 1;
        }
    }
    return .{
        .sidebar = area,
        .rows = rows_out[0..n],
        .slot = slot,
        .list = list_out[0..nl],
        .tray_top = if (trayTop(&l, last_list)) |y| y + origin.y else null,
        .tiles = tiles_out[0..nt],
    };
}

/// Where the tray begins, in client coordinates (T2303, Mac `trayTop`). The
/// single roster draws it: the hairline over the STASHED caption, or over the
/// empty tray's well. The all-windows outline has no hairline of this window's
/// own, so the tray begins between this window's last list row and its first
/// stashed one - or right under the last list row when nothing is stashed.
pub fn trayTop(l: *const pane_sidebar.Layout, last_list: ?pane_sidebar.Rect) ?i32 {
    if (!l.outline) {
        const rule = l.section_rule orelse return null;
        return rule.top;
    }
    const has_stash = l.first_stashed < l.stash_end and l.shown(l.first_stashed);
    if (has_stash) {
        const first = l.items[l.first_stashed];
        const above = last_list orelse return first.top;
        return @divFloor(above.bottom + first.top, 2);
    }
    const above = last_list orelse return null;
    return above.bottom;
}

pub fn toScreen(r: pane_sidebar.Rect, origin: w32.POINT) pane_drop.Rect {
    return .{ .left = r.left + origin.x, .top = r.top + origin.y, .right = r.right + origin.x, .bottom = r.bottom + origin.y };
}

/// A pane drag started or ended (in any window: every sidebar is a target).
pub fn setDragActive(self: *PaneSidebar, on: bool) void {
    if (self.drag_active == on) return;
    self.drag_active = on;
    if (!on) {
        self.endDragMotion();
        self.setTrayHot(false, false);
        self.setJoinTile(null);
    }
    // The tint follows `App.hover_held` (T2424): off with the drag, and
    // given again from where the pointer is once it lands.
    if (!on) self.resyncHover("pane-drag-end");
    self.syncHoverTint();
    // The empty "Drop to stash" slot sits under the last row: a long list
    // scrolls it into view, so the target is there to aim at (T1878).
    if (on) {
        const raw = self.rawLayout();
        if (raw.drop_slot) |sl| self.scroll = scroll_mod.revealOffset(&raw, sl, self.scroll, self.scale);
    }
    _ = w32.InvalidateRect(self.hwnd, null, 0);
    // All windows opens and closes its well with the drag (T2313): the
    // rows below it move, so their tips follow, and the geometry line says
    // where it is, or that it went.
    if (self.all_windows) {
        self.syncTips();
        self.logOutline();
    }
}

/// A press on a row that has travelled far enough is a DRAG of that pane:
/// hand it to the window's pane drag (the one resolver, the one preview).
/// True when it did, and the press is no longer this sidebar's.
pub fn maybeStartRowDrag(self: *PaneSidebar, hwnd: w32.HWND, x: i32, y: i32) bool {
    if (w32.GetCapture() != hwnd) return false;
    const i = switch (self.pressed) {
        .item => |i| i,
        else => return false,
    };
    if (!drop_highlight.exceedsThreshold(x - self.press_x, y - self.press_y, drop_highlight.thresholdPx(self.scale))) return false;
    if (i >= self.entries.items.len) return false;
    // A window's rail tile only raises it: reordering is the expanded
    // list's alone (T2445, Mac 9e2e2902a).
    if (self.tileGroup(i) != null) return false;
    const e = self.entries.items[i];
    const pane = e.pane;
    var press = w32.POINT{ .x = self.press_x, .y = self.press_y };
    _ = w32.ClientToScreen(hwnd, &press);
    var cur = w32.POINT{ .x = x, .y = y };
    _ = w32.ClientToScreen(hwnd, &cur);
    // Another window's row (T1879, Mac `followsPointer: !isForeign`): the
    // drag is ITS window's, carried with a preview rather than held to this
    // list - into this grid brings the pane here, onto a window group sends
    // it there. The window is asked about first: it can close between a
    // refresh and a press. Another TAB of this window is the same move
    // (a tab is what Mac calls a window), across tabs.
    if (!e.own) {
        if (!self.window.app.hasWindow(e.window)) return false;
        if (!e.window.beginForeignSidebarDrag(pane, e.tab, press, cur)) {
            log.info("pane sidebar foreign drag refused item={d}", .{i});
            return false;
        }
        self.pressed = .none;
        _ = w32.InvalidateRect(hwnd, null, 0);
        log.info("pane sidebar row drag start item={d} section={s} foreign=1", .{ i, @tagName(e.section) });
        return true;
    }
    self.pressed = .none;
    _ = w32.InvalidateRect(hwnd, null, 0);
    log.info("pane sidebar row drag start item={d} section={s}", .{ i, @tagName(self.entries.items[i].section) });
    // The row itself follows the pointer from here (T2304).
    self.stopReorderClock();
    self.endSettleComp();
    self.drag = .{ .pane = pane, .held = .{ .press_y = self.press_y } };
    self.window.beginSidebarDrag(pane, press, cur);
    return true;
}

pub fn makeFont(height: i32, weight: i32) ?*anyopaque {
    return w32.CreateFontW(
        -height,
        0,
        0,
        0,
        weight,
        0,
        0,
        0,
        0,
        0,
        0,
        0,
        0,
        std.unicode.utf8ToUtf16LeStringLiteral(type_ramp.face),
    );
}

pub fn ensureFonts(self: *PaneSidebar) void {
    if (self.title_font != null and self.font_scale == self.scale) return;
    self.releaseFonts();
    const body = type_ramp.body(self.scale);
    const cap = type_ramp.caption(self.scale);
    self.title_font = makeFont(body.height, body.weight);
    self.title_bold_font = makeFont(body.height, type_ramp.weight_semibold);
    self.caption_font = makeFont(cap.height, cap.weight);
    self.caption_bold_font = makeFont(cap.height, type_ramp.weight_semibold);
    self.font_scale = self.scale;
    // One line of each, measured rather than assumed from the em size.
    const hdc = w32.GetDC(self.hwnd) orelse return;
    defer _ = w32.ReleaseDC(self.hwnd, hdc);
    self.metrics = .{
        .title_h = lineHeight(hdc, self.title_font),
        .caption_h = lineHeight(hdc, self.caption_font),
        .title_drop = letterDrop(hdc, self.title_font),
        .caption_drop = letterDrop(hdc, self.caption_font),
    };
    log.debug("pane sidebar text metrics title_h={d} caption_h={d} title_drop={d} caption_drop={d} scale={d:.2}", .{
        self.metrics.title_h, self.metrics.caption_h, self.metrics.title_drop, self.metrics.caption_drop, self.scale,
    });
}

/// `font`'s `pane_sidebar.opticalDrop` (T4378), from its own metrics: how
/// far its letters sit below the middle of the box `DT_VCENTER` centres.
pub fn letterDrop(hdc: w32.HDC, font: ?*anyopaque) i32 {
    const f = font orelse return 0;
    // The acceptance's negative control (pane-sidebar-icon-align.ps1): the
    // pre-T4378 paint, text centred on its whole line box.
    if (debugNoTextLift()) return 0;
    const prev = w32.SelectObject(hdc, @ptrCast(f));
    defer if (prev) |p| {
        _ = w32.SelectObject(hdc, p);
    };
    var tm: w32.TEXTMETRICW = undefined;
    if (w32.GetTextMetricsW(hdc, &tm) == 0) return 0;
    return pane_sidebar.opticalDrop(tm.tmAscent, tm.tmHeight, inkTop(hdc, 'H'), inkTop(hdc, 'x'));
}

/// How far `ch`'s ink rises above the baseline in the DC's font, in px; 0
/// when GDI cannot say.
pub fn inkTop(hdc: w32.HDC, ch: u16) i32 {
    const one: w32.FIXED = .{ .fract = 0, .value = 1 };
    const zero: w32.FIXED = .{ .fract = 0, .value = 0 };
    const identity: w32.MAT2 = .{ .eM11 = one, .eM12 = zero, .eM21 = zero, .eM22 = one };
    var gm: w32.GLYPHMETRICS = undefined;
    if (w32.GetGlyphOutlineW(hdc, ch, w32.GGO_METRICS, &gm, 0, null, &identity) == w32.GDI_ERROR) return 0;
    return gm.gmptGlyphOrigin.y;
}

pub fn lineHeight(hdc: w32.HDC, font: ?*anyopaque) i32 {
    const f = font orelse return 16;
    const prev = w32.SelectObject(hdc, @ptrCast(f));
    defer if (prev) |p| {
        _ = w32.SelectObject(hdc, p);
    };
    var probe = [_]u16{ 'A', 'g' };
    var r = w32.RECT{ .left = 0, .top = 0, .right = 1000, .bottom = 0 };
    _ = w32.DrawTextW(hdc, &probe, 2, &r, w32.DT_CALCRECT | w32.DT_SINGLELINE | w32.DT_NOPREFIX);
    return @max(r.bottom - r.top, 1);
}

pub fn releaseFonts(self: *PaneSidebar) void {
    inline for (.{ "title_font", "title_bold_font", "caption_font", "caption_bold_font" }) |name| {
        if (@field(self, name)) |f| _ = w32.DeleteObject(@ptrCast(f));
        @field(self, name) = null;
    }
    self.font_scale = 0;
}

// -------------------------------------------------------------------------
// Paint
// -------------------------------------------------------------------------

pub const Theme = struct {
    bg: color_math.Rgb,
    surface: color_math.Rgb,
    text: u32,
    secondary: u32,
    accent: color_math.Rgb,
    dark: bool,
    /// The primary text as a color, for blends against the surface.
    ink: color_math.Rgb,
};

/// The sidebar's hairlines - above all the tray's, the line a pane is dragged
/// below to stash it: the primary at 22% over the surface, so it reads on
/// glass (Mac 0a547522d `PaneSidebarDivider`; a 24-step shade, ~9%, all but
/// vanished there).
pub fn ruleColor(t: Theme) u32 {
    return rgb(color_math.mix(t.surface, t.ink, 0.22));
}

pub fn theme(self: *const PaneSidebar) Theme {
    const c = self.window.app.config.background;
    const bg: color_math.Rgb = .{ .r = c.r, .g = c.g, .b = c.b };
    // Pinned: the terminal background lifted by the card wash. Rail: the
    // card's own fill is the surface its tiles sit on.
    const surface = banner_card.fillColor(bg);
    const text = chrome_theme.textOn(surface);
    const secondary = chrome_theme.textSecondaryOn(surface);
    return .{
        .bg = bg,
        .surface = surface,
        .text = w32.RGB(text.r, text.g, text.b),
        .secondary = w32.RGB(secondary.r, secondary.g, secondary.b),
        .accent = chrome_theme.accentOn(surface, system_colors.accentCached()),
        .dark = !color_math.isLight(bg),
        .ink = text,
    };
}

pub fn fillRect(hdc: w32.HDC, r: pane_sidebar.Rect, color: u32) void {
    const brush = brush_cache.solidBrush(color) orelse return;
    var rr = w32.RECT{ .left = r.left, .top = r.top, .right = r.right, .bottom = r.bottom };
    _ = w32.FillRect(hdc, &rr, brush);
}

/// `r`'s rounded outline, `width` thick, drawn inside it.
pub fn strokeRound(hdc: w32.HDC, r: pane_sidebar.Rect, radius: i32, color: u32, width: i32) void {
    const pen = brush_cache.pen(PS_INSIDEFRAME, width, color) orelse return;
    const old_brush = w32.SelectObject(hdc, w32.GetStockObject(w32.NULL_BRUSH));
    defer _ = w32.SelectObject(hdc, old_brush);
    const old_pen = w32.SelectObject(hdc, pen);
    defer _ = w32.SelectObject(hdc, old_pen);
    _ = w32.RoundRect(hdc, r.left, r.top, r.right, r.bottom, radius * 2, radius * 2);
}

pub const PS_INSIDEFRAME: i32 = 6;

pub fn fillRound(hdc: w32.HDC, r: pane_sidebar.Rect, radius: i32, color: u32) void {
    const rgn = w32.CreateRoundRectRgn(r.left, r.top, r.right + 1, r.bottom + 1, 2 * radius, 2 * radius) orelse return;
    defer _ = w32.DeleteObject(rgn);
    const brush = brush_cache.solidBrush(color) orelse return;
    _ = w32.FillRgn(hdc, rgn, @ptrCast(brush));
}

pub fn rgb(c: color_math.Rgb) u32 {
    return w32.RGB(c.r, c.g, c.b);
}

pub fn shade(c: color_math.Rgb, delta: i32) color_math.Rgb {
    return .{
        .r = icon_button.shadeChannel(c.r, delta),
        .g = icon_button.shadeChannel(c.g, delta),
        .b = icon_button.shadeChannel(c.b, delta),
    };
}

pub fn drawText(hdc: w32.HDC, text: []const u16, r: pane_sidebar.Rect, color: u32, flags: u32) void {
    if (text.len == 0) return;
    _ = w32.SetTextColor(hdc, color);
    var rr = w32.RECT{ .left = r.left, .top = r.top, .right = r.right, .bottom = r.bottom };
    _ = w32.DrawTextW(hdc, text.ptr, @intCast(text.len), &rr, flags | w32.DT_NOPREFIX | w32.DT_SINGLELINE);
}

pub fn glyph(hdc: w32.HDC, scale: f32, r: pane_sidebar.Rect, cp: u16, dip: f32, color: u32) void {
    _ = icon_button_paint.fontCodepoint(
        hdc,
        scale,
        .{ .left = r.left, .top = r.top, .right = r.right, .bottom = r.bottom },
        cp,
        dip,
        color,
    );
}

/// One of Mac's drawn sidebar symbols at `dip`, centred in `r` (T2357).
pub fn symbol(hdc: w32.HDC, scale: f32, r: pane_sidebar.Rect, sym: sidebar_symbol.Symbol, dip: f32, color: u32) void {
    sidebar_symbol_dc.paint(hdc, .{ .left = r.left, .top = r.top, .right = r.right, .bottom = r.bottom }, sym, dip, scale, color);
}

/// Mac's sizes: a row's or tile's kind icon is 14 pt, a header button's 15.
pub const row_symbol_dip: f32 = 14;
pub const header_symbol_dip: f32 = 15;

pub fn paint(self: *PaneSidebar, hdc: w32.HDC, width: i32, height: i32) void {
    if (!self.paint_bare and self.column != null) {
        if (self.paintColumn(hdc, width, height)) return;
    }
    defer self.paintEdgeBar(hdc, width, height);
    if (!self.paint_bare and self.xfade != null) {
        if (self.paintTransition(hdc, width, height)) return;
    }
    self.paintFrame(hdc, width, height);
}

/// The edge's accent bar (T2265; Mac `SidePanelResizeHandle.gutterBar`): down
/// the middle of the band that drags it, half strength while hovered, full
/// while dragged, never after.
pub fn paintEdgeBar(self: *PaneSidebar, hdc: w32.HDC, width: i32, height: i32) void {
    const dragged = if (self.edge) |d| !d.gutter else false;
    const strength = gutter_bar.single(self.edge_hover, dragged);
    const band = if (strength != null) pane_sidebar.edgeBand(&self.currentLayout(), self.scale, self.elevated()) else null;
    const shown: ?gutter_bar.Strength = if (band != null) strength else null;
    if (!std.meta.eql(shown, self.edge_bar_logged)) {
        self.edge_bar_logged = shown;
        log.debug("pane sidebar edge bar {s}", .{if (shown) |v| @tagName(v) else "none"});
    }
    const b = band orelse return;
    const core = gutter_bar.barIn(.{ .left = b.left, .top = b.top, .right = b.right, .bottom = b.bottom }, .across_x, self.scale);
    const color = chrome_theme.accentOn(self.theme().bg, system_colors.accentCached());
    gutter_bar_dc.paintOn(hdc, core, .{ .left = 0, .top = 0, .right = width, .bottom = height }, color, self.scale, shown.?);
}

pub fn elevated(self: *const PaneSidebar) bool {
    return self.window.paneStyle() == .elevated;
}

/// Set (or clear) whether the pointer is over the edge, repainting on a
/// change.
pub fn setEdgeHover(self: *PaneSidebar, on: bool) void {
    if (on == self.edge_hover) return;
    self.edge_hover = on;
    // Debug-build oracle (the `divider hover=` idiom): a posted move's hover
    // is gone within a frame on a background desktop, often before a paint.
    // `rail` is the surface's name from when the hover-open card was the
    // other one (T2289); the scripts read the line as it was.
    log.debug("pane sidebar edge hover={s}", .{if (on) "rail" else "none"});
    _ = w32.InvalidateRect(self.hwnd, null, 0);
}

pub fn paintFrame(self: *PaneSidebar, hdc: w32.HDC, width: i32, height: i32) void {
    const t = self.theme();
    var l = self.currentLayout();
    _ = w32.SetBkMode(hdc, w32.TRANSPARENT);
    self.paint_marks = .{};
    self.paint_dirty = .{};
    self.paint_ms = w32.GetTickCount64();
    self.paint_motion = App.clientAreaAnimationsEnabled();
    self.paint_sheen = self.paint_motion and self.window.inUse();
    self.paint_stepped = false;
    self.beginSheenComp(&l);
    // A drag over the column: the rows as they slide, the dragged one lifted
    // out (T2304). The layout itself - hit-testing, the drop geometry - stays
    // where the rows are laid out, so the drop index never chases them.
    const laid = l;
    self.paint_lifted = self.applyDragMotion(&l, self.paint_ms);
    defer self.paint_lifted = null;
    self.composeDrag(&laid, width, height, t);
    defer {
        self.paint_comp_rows = .initEmpty();
        self.paint_held_comp = false;
        self.paint_header_comp = false;
    }
    self.applyItemMotion(&l, self.paint_ms);
    defer {
        self.lifted_heads = .initEmpty();
        self.lifted_items = .initEmpty();
    }
    switch (l.mode) {
        .hidden => fillRect(hdc, .{ .right = width, .bottom = height }, rgb(t.bg)),
        .expanded => self.paintExpanded(hdc, &l, t),
        .mini => self.paintMini(hdc, &l, t),
    }
    if (l.mode != .hidden) self.paintHeld(hdc, &laid, height, t);
    if (l.mode == .expanded and !self.paint_no_held) self.paintHeldItem(hdc, &laid, t);
    // T2801: a picture taken for a transition or a probe draws every sheen
    // itself and leaves the clock to the window's own paints.
    if (!self.paint_live) return;
    if (self.paint_full) self.sheens.endFullPaint();
    self.marks = self.paint_marks;
    self.dirty = self.paint_dirty;
    if (self.paint_marks.moving(self.paint_sheen)) self.armMotion(self.paint_stepped);
}
