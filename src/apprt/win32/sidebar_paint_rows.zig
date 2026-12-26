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
const chrome_button_paint = @import("chrome_button_paint.zig");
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
const pane_roster = @import("pane_roster.zig");

const Entry = PaneSidebar.Entry;
const Material = PaneSidebar.Material;
const Theme = PaneSidebar.Theme;
const drawText = PaneSidebar.drawText;
const ensureMaterial = PaneSidebar.ensureMaterial;
const fillRect = PaneSidebar.fillRect;
const fillRound = PaneSidebar.fillRound;
const glyph = PaneSidebar.glyph;
const glyph_close = PaneSidebar.glyph_close;
const glyph_rename = PaneSidebar.glyph_rename;
const glyph_restore = PaneSidebar.glyph_restore;
const glyph_stash = PaneSidebar.glyph_stash;
const header_symbol_dip = PaneSidebar.header_symbol_dip;
const liftedText = PaneSidebar.liftedText;
const log = PaneSidebar.log;
const paneFade = PaneSidebar.paneFade;
const rgb = PaneSidebar.rgb;
const row_symbol_dip = PaneSidebar.row_symbol_dip;
const shade = PaneSidebar.shade;
const symbol = PaneSidebar.symbol;
const textWidth = PaneSidebar.textWidth;

/// A pill on the tree: which sheen, and where (T2844).
pub const Placed = struct { key: u64, r: pane_sidebar.Rect };

/// After a painter `body` drew a pill whose sheen went to the compositor:
/// draw its glyph and text again, on black and on white, and hand the ink
/// they recover to the tree as the piece over the sheen (T2844; Mac's sheen
/// is the row's `.background`). Re-rendered on every repaint of the row, so
/// hover, selection, a rename and the theme all reach it; uploaded only when
/// it changed.
pub fn sheenText(self: *PaneSidebar, hdc: w32.HDC, comptime body: anytype, args: anytype) void {
    const p = self.paint_placed orelse return;
    self.paint_placed = null;
    if (self.paint_text_only) return;
    const w = p.r.width();
    const h = p.r.height();
    if (w <= 0 or h <= 0) return;
    const n: usize = @intCast(w * h);
    const black = Dib32.create(hdc, w, h) orelse return;
    defer black.destroy();
    const white = Dib32.create(hdc, w, h) orelse return;
    defer white.destroy();
    const marks = self.paint_marks;
    const dirty = self.paint_dirty;
    const stepped = self.paint_stepped;
    self.paint_text_only = true;
    defer {
        self.paint_text_only = false;
        self.paint_marks = marks;
        self.paint_dirty = dirty;
        self.paint_stepped = stepped;
        self.paint_placed = null;
    }
    inline for (.{ .{ black, @as(u32, 0x000000) }, .{ white, @as(u32, 0xffffff) } }) |pass| {
        const d: Dib32 = pass[0];
        @memset(d.pixels, pass[1]);
        _ = w32.SetBkMode(d.dc, w32.TRANSPARENT);
        _ = w32.SetViewportOrgEx(d.dc, -p.r.left, -p.r.top, null);
        @call(.auto, body, .{ self, d.dc } ++ args);
        _ = w32.GdiFlush();
    }
    const px = self.alloc.alloc(u32, n) catch return;
    defer self.alloc.free(px);
    sheen_layers.recoverInk(black.pixels[0..n], white.pixels[0..n], px);
    if (!self.sheens.setText(&self.comp, p.key, px, @intCast(w), @intCast(h), self.paint_ms)) {
        log.warn("pane sidebar sheen text could not go on the tree key={x}; the sheen lies over the label", .{p.key});
    }
}

/// A pill the paint's clip left out went onto the tree without its text
/// (T2844): repaint it, so its painter hands the text in.
pub fn sheenTextOwed(self: *PaneSidebar) void {
    const p = self.paint_placed orelse return;
    self.paint_placed = null;
    if (!self.sheens.wantsText(p.key)) return;
    var rc: w32.RECT = .{ .left = p.r.left, .top = p.r.top, .right = p.r.right, .bottom = p.r.bottom };
    _ = w32.InvalidateRect(self.hwnd, &rc, 0);
}

pub fn unrgb(c: u32) color_math.Rgb {
    return .{ .r = @truncate(c), .g = @truncate(c >> 8), .b = @truncate(c >> 16) };
}

/// `sheenLevel` for the pill drawn at `r`, noting `r` for the next motion
/// frame while its sheen moves (T1925).
pub fn sheenAt(self: *PaneSidebar, e: Entry, r: pane_sidebar.Rect) f64 {
    return self.sheenFor(paneFade(e.pane), e.busy, r);
}

/// `sheenAt` for the sheen `key` names, busy or not.
pub fn sheenFor(self: *PaneSidebar, key: u64, busy: bool, r: pane_sidebar.Rect) f64 {
    const before = self.paint_marks;
    const level = self.sheenLevel(key, busy);
    const after = self.paint_marks;
    if (!(self.paint_sheen and (after.busy != before.busy or after.fading != before.fading))) return level;
    // T2801: a pill wholly on show is the compositor's, and the paint draws
    // no sheen on it; any other is stepped here, as before.
    if (self.paint_live) {
        if (self.paint_comp_ok and self.shownWhole(r)) if (self.fadeOf(key)) |f| {
            const radius = pane_sidebar.px(toc.row_corner_dip, self.scale);
            const rim_w = motion.rim_dip * @as(f64, self.scale);
            if (self.sheens.place(&self.comp, self.alloc, key, r, radius, rim_w, self.theme().dark, f, self.paint_ms)) {
                self.paint_placed = .{ .key = key, .r = r };
                return 0;
            }
        };
        _ = self.sheens.forget(key);
    }
    self.paint_stepped = true;
    self.paint_dirty.add(r);
    return level;
}

/// A row or tile the paint's clip leaves out (T1925): drawn by nobody this
/// time, but tallied as if it were, so the motion clock, the next frame's
/// pills and the marks log see the whole column whatever was repainted.
/// `bell` is whether the drawing would have shown its bell dot.
pub fn tallyUnpainted(self: *PaneSidebar, e: Entry, r: pane_sidebar.Rect, bell: bool) void {
    self.paint_placed = null;
    _ = self.sheenAt(e, r);
    self.sheenTextOwed();
    if (bell) self.paint_marks.bells += 1;
}

/// The paint's clip box in `hdc`, or null when it cannot be read (then
/// everything is drawn).
pub fn clipOf(hdc: w32.HDC) ?pane_sidebar.Rect {
    var cb: w32.RECT = undefined;
    if (w32.GetClipBox(hdc, &cb) == 0) return null;
    return .{ .left = cb.left, .top = cb.top, .right = cb.right, .bottom = cb.bottom };
}

/// How strongly the sheen `key` names - a pane's, or a window's rolled up
/// (T2447) - shows right now, 0 to 1 (T2279, Mac `busyFade`): it fades in
/// as work starts and out as it stops, from wherever it had got to. Tallies
/// a sheen still fading, so the clock runs until it settles.
pub fn sheenLevel(self: *PaneSidebar, key: u64, busy: bool) f64 {
    const now = self.paint_ms;
    // A busy pane is tallied whatever its sheen's level, so the clock (and its
    // log) starts with the fade-in rather than a frame after it.
    if (busy) self.paint_marks.busy += 1;
    var free: ?usize = null;
    for (self.fades[0..self.fade_count], 0..) |*s, k| {
        if (s.key == key) {
            s.fade = s.fade.retarget(busy, now);
            if (!s.fade.settled(now)) self.paint_marks.fading += 1;
            return s.fade.level(now);
        }
        if (free == null and !s.fade.on and s.fade.settled(now)) free = k;
    }
    if (!busy) return 0;
    const k = free orelse blk: {
        // No slot to spare: shown at full strength, without the fade.
        if (self.fade_count == self.fades.len) return 1;
        self.fade_count += 1;
        break :blk self.fade_count - 1;
    };
    self.fades[k] = .{ .key = key, .fade = .{ .on = true, .since_ms = now } };
    self.paint_marks.fading += 1;
    return 0;
}

/// What lies over a pill's fill (T2279, T2309; Mac
/// `PaneSidebarTileSheenLayer` and `PaneSidebarRow.tileBorder`): while its
/// pane is busy, the sheen - a slow slanted drift, a faint slanted glint
/// crossing it right to left every 2s, and the hairline rim they sit in - at
/// `level` of its strength while it fades; and on a rail tile (`tile`) the
/// glassy rim lit from above, which a full row never has. Built as a
/// premultiplied-alpha bitmap the pill's size - zero outside its rounded
/// corners - and blended over whatever the pill sits on (the card's glass
/// included), under the pill's glyph and text. With motion off the sheen
/// goes entirely (Mac's Reduce Motion drops it the same way); a tile keeps
/// its rim, which is not motion. The rim fades with the rail on expand and
/// collapse because the rail's whole column crossfades
/// (`transition.composeColumn`), never snapping at the mode switch.
pub fn paintOverlay(self: *PaneSidebar, hdc: w32.HDC, r: pane_sidebar.Rect, radius: i32, level: f64, tile: ?motion.TileRim, t: Theme) void {
    const w = r.width();
    const h = r.height();
    if (w <= 0 or h <= 0) return;
    var o = motion.Overlay.init(
        @floatFromInt(w),
        @floatFromInt(h),
        @floatFromInt(radius),
        motion.rim_dip * @as(f64, self.scale),
        t.dark,
    );
    if (self.paint_sheen and level > 0) o.busyAt(level, self.paint_ms);
    o.tile_rim = tile;
    if (!o.visible()) return;
    // T2333: a resting tile's rim is the same bitmap every paint, so it is
    // computed once and blended from the cache; only a pill whose busy sheen
    // is showing (it moves with the clock) is computed here per paint.
    if (rim_cache_mod.cacheable(o.busy, o.tile_rim)) {
        const key = rim_cache_mod.Key.init(w, h, radius, o.rim_w, t.dark, o.tile_rim.?);
        const dib = self.rim_cache.get(key) orelse made: {
            const d = Dib32.create(hdc, w, h) orelse return;
            fillOverlay(d, o, w, h);
            if (self.rim_cache.put(key, d)) |old| old.destroy();
            break :made d;
        };
        blendOverlay(hdc, r, dib, w, h);
        self.logRimCache();
        return;
    }
    const dib = Dib32.create(hdc, w, h) orelse return;
    defer dib.destroy();
    fillOverlay(dib, o, w, h);
    blendOverlay(hdc, r, dib, w, h);
}

/// `o` into `dib`'s pixels, premultiplied.
pub fn fillOverlay(dib: Dib32, o: motion.Overlay, w: i32, h: i32) void {
    const uw: usize = @intCast(w);
    for (0..@intCast(h)) |y| {
        for (dib.pixels[y * uw ..][0..uw], 0..) |*p, x| {
            const px = o.pixel(x, y);
            const a: u32 = @intFromFloat(@round(std.math.clamp(px.alpha, 0, 1) * 255));
            const c: u32 = @intFromFloat(@round(std.math.clamp(px.white, 0, px.alpha) * 255));
            p.* = (a << 24) | (c << 16) | (c << 8) | c;
        }
    }
}

pub fn blendOverlay(hdc: w32.HDC, r: pane_sidebar.Rect, dib: Dib32, w: i32, h: i32) void {
    _ = w32.AlphaBlend(hdc, r.left, r.top, w, h, dib.dc, 0, 0, w, h, .{
        .SourceConstantAlpha = 255,
        .AlphaFormat = w32.AC_SRC_ALPHA,
    });
}

/// The rim cache's tally (T2333), logged when the number of bitmaps it had
/// to compute moves - so a run reads how many rims it computed against how
/// many paints reused one, without a line per tile per paint (one every 32
/// reuses at most).
pub fn logRimCache(self: *PaneSidebar) void {
    const c = &self.rim_cache;
    if (c.misses == self.rim_logged[1] and c.hits < self.rim_logged[0] + 32) return;
    self.rim_logged = .{ c.hits, c.misses };
    log.debug("pane sidebar rim cache hits={d} misses={d} held={d}", .{ c.hits, c.misses, c.len });
}

/// What a pane's pill drew its glyph on.
pub const Pill = struct {
    icon: pane_sidebar.Rect,
    under: color_math.Rgb,
    /// The row painted a fill of its own; else `under` is the bare wash and a
    /// hover button reads the card's material instead (T4550).
    filled: bool = false,
};

/// A pane's pill - a full row's, or a rail tile's, which is the row without
/// its text (T2279, Mac 75dc046e3): the selection or hover fill and its
/// indicator, the busy sheen across it, and the pane kind's glyph in its hue
/// `text_inset` into the pill and centred on it - the same place in both
/// modes, so toggling the sidebar moves no icon. `indent` moves the content
/// of an outline row, never its fill. A rail `tile` also wears its glassy
/// rim (T2309), brighter under the pointer.
pub fn paintPill(self: *PaneSidebar, hdc: w32.HDC, r: pane_sidebar.Rect, e: Entry, indent: i32, hovered: bool, emphasized: bool, tile: bool, t: Theme) Pill {
    const radius = pane_sidebar.px(toc.row_corner_dip, self.scale);
    const sel = list_selection.rowPaint(t.surface, t.accent, .{
        .selected = e.selected,
        .focused = emphasized,
        .hovered = hovered,
        .focus_visible = false,
    });
    // What lies under the sheen; the text pass (T2844) draws none of it.
    if (!self.paint_text_only) {
        if (sel.fill) |f| fillRound(hdc, r, radius, rgb(f));
        if (sel.indicator) |c| {
            const bar = toc.selectionIndicator(r.height(), self.scale);
            fillRound(hdc, .{
                .left = r.left + bar.left,
                .top = r.top + bar.top,
                .right = r.left + bar.left + bar.width,
                .bottom = r.top + bar.top + bar.height,
            }, bar.radius, rgb(c));
        }
        self.paintOverlay(hdc, r, radius, self.sheenAt(e, r), if (tile) motion.tileRim(t.dark, hovered) else null, t);
    }
    const under = sel.fill orelse t.surface;
    const icon_w = pane_sidebar.px(pane_sidebar.icon_dip, self.scale);
    const left = r.left + pane_sidebar.px(toc.text_inset_dip, self.scale) + indent;
    const top = r.top + @divTrunc(r.height() - self.metrics.title_h, 2);
    const icon_r: pane_sidebar.Rect = .{ .left = left, .top = top, .right = left + icon_w, .bottom = top + self.metrics.title_h };
    // The pane's own hue (T2278, Mac iconColor): full on the focused row and
    // a hovered one, a touch quieter elsewhere.
    const ink = self.hueInk(e, under, hovered, emphasized, t);
    switch (e.icon) {
        .symbol => |sym| symbol(hdc, self.scale, icon_r, sym, row_symbol_dip, ink),
        // Mac's `photo` is drawn 1.5 pt under the row's symbol size.
        .glyph => |cp| glyph(hdc, self.scale, icon_r, cp, row_symbol_dip - 1.5, ink),
    }
    return .{ .icon = icon_r, .under = under, .filled = sel.fill != null };
}

/// A stashed pane's bell (Mac: a 7 pt accent dot until it is restored).
pub fn paintBellDot(self: *PaneSidebar, hdc: w32.HDC, cx: i32, cy: i32, t: Theme) void {
    self.paint_marks.bells += 1;
    const d = @max(pane_sidebar.px(7, self.scale), 3);
    const dot: pane_sidebar.Rect = .{ .left = cx - @divTrunc(d, 2), .top = cy - @divTrunc(d, 2), .right = cx - @divTrunc(d, 2) + d, .bottom = cy - @divTrunc(d, 2) + d };
    fillRound(hdc, dot, @divTrunc(d, 2), rgb(t.accent));
}

/// A pane's mark ink (T2278, Mac `iconColor`): its hue, at full strength on
/// the focused row of a focused window and on a hovered one, quieter
/// elsewhere, over `under`.
/// What a row's hover button at `b` sits on (T4550): the row's fill, or the
/// card's material where the row paints none.
pub fn buttonUnder(self: *const PaneSidebar, pill: Pill, b: pane_sidebar.Rect, t: Theme) color_math.Rgb {
    return if (pill.filled) pill.under else self.materialUnder(b, t);
}

pub fn hueInk(self: *const PaneSidebar, e: Entry, under: color_math.Rgb, hovered: bool, emphasized: bool, t: Theme) u32 {
    _ = self;
    const strong = (e.selected and emphasized) or hovered;
    return rgb(pane_hue.iconInk(pane_hue.color(e.hue, t.dark), under, strong));
}

/// The pointer left the column: nothing on it is hovered or pressed.
pub fn onMouseLeave(self: *PaneSidebar, hwnd: w32.HWND) void {
    if (w32.GetCapture() != hwnd) self.pressed = .none;
    self.setHover(.none);
    self.setEdgeHover(false);
}

/// The pane under the pointer in this sidebar, if any, takes its hue as a
/// tint (T2278, Mac `PaneSidebarHover`); the one that had it lets go. Called
/// after every hover change. Only this sidebar's own last target is cleared,
/// so another window's sidebar that just took the hover keeps it.
pub fn syncHoverTint(self: *PaneSidebar) void {
    const app = self.window.app;
    const want: ?Entry = if (pane_sidebar.tintedItem(self.hover, app.hover_held)) |i|
        // A window's tile is no pane's (T2445): it tints nothing.
        if (i < self.entries.items.len and self.tileGroup(i) == null) self.entries.items[i] else null
    else
        null;
    const pane: ?*const PaneView = if (want) |e| e.pane else null;
    if (pane == self.tint_pane) return;
    if (pane) |p| {
        const e = want.?;
        app.sidebar_hover_pane = p;
        app.sidebar_hover_color = pane_hue.color(e.hue, self.theme().dark);
        const c = app.sidebar_hover_color;
        log.info("pane sidebar hover tint index={d} rgb={d},{d},{d}", .{ e.hue, c.r, c.g, c.b });
    } else if (app.sidebar_hover_pane == self.tint_pane) {
        app.sidebar_hover_pane = null;
    }
    self.tint_pane = pane;
    for (app.windows.items) |w| w.updateHoverTints();
}

pub fn isEmphasized(self: *const PaneSidebar) bool {
    return w32.windowIsActive(w32.GetAncestor(self.hwnd, w32.GA_ROOT));
}

pub fn hoverIs(self: *const PaneSidebar, hit: pane_sidebar.Hit) bool {
    return std.meta.eql(self.hover, hit);
}

/// Whether a click on the toggle would do anything: the panel's always
/// collapses; the rail's expands only where the panel fits (Mac
/// `.disabled(!canExpand)`).
pub fn toggleEnabled(self: *const PaneSidebar) bool {
    return self.mode == .expanded or self.can_expand;
}

/// The collapse/expand toggle (T2289): the open-pane glyph on the rail, the
/// close-pane glyph on the panel - the glyph says which way it goes, as
/// Mac's outline/filled `.sidebar` does - on the same pixels in both.
pub fn paintToggle(self: *PaneSidebar, hdc: w32.HDC, l: *const pane_sidebar.Layout, t: Theme) void {
    // The shared button (T4550); a rail that cannot expand shows it disabled.
    const sp = self.paintButton(hdc, .toggle, l.toggle, .standard, self.materialUnder(l.toggle, t), self.toggleEnabled());
    symbol(hdc, self.scale, l.toggle, .{ .sidebar = self.mode == .expanded }, header_symbol_dip, chrome_button_paint.inkRef(sp));
}

/// The expanded list (T2290, Mac 0a547522d): the rail's own raised card at
/// the panel's width - no flat panel down the window's side any more.
pub fn paintExpanded(self: *PaneSidebar, hdc: w32.HDC, l: *const pane_sidebar.Layout, t: Theme) void {
    self.paintCard(hdc, l, t);
    self.paintRows(hdc, l, t);
}

/// The sidebar's card, in either mode, and the column round it (T2290; Mac
/// 351868cb5 `PaneSidebarCard`). Elevated, it is an UNFOCUSED PANE's card -
/// the pane corner radius, hairline rim, sheet (glass or solid) and shadow
/// over the desk - so it reads as one more card beside the panes. Flat, whose
/// panes have no card, it keeps the side panel's (the banner's material).
pub fn paintCard(self: *PaneSidebar, hdc: w32.HDC, l: *const pane_sidebar.Layout, t: Theme) void {
    const desk = self.window.deskBackdrop();
    const material: Material = if (desk != null) .{ .pane = self.window.paneGlass() } else .card;
    ensureMaterial(&self.card, hdc, l.width, l.height, t.bg, self.scale, material, desk, l.card);
    self.noteCardFallback(desk != null);
    if (self.card.dc) |mem| {
        _ = w32.BitBlt(hdc, 0, 0, l.width, l.height, mem, 0, 0, w32.SRCCOPY);
    } else {
        fillRect(hdc, .{ .right = l.width, .bottom = l.height }, rgb(t.bg));
        fillRound(hdc, l.card, pane_sidebar.px(8, self.scale), rgb(t.surface));
    }
}

/// Log the card's fallback when it changes (T4609): a card painted flat
/// beside a glass grid names why, once, with the window and the desk state,
/// and says so again when it is back on the desk.
pub fn noteCardFallback(self: *PaneSidebar, has_desk: bool) void {
    const now = PaneSidebar.cardFallback(self.elevated(), has_desk, self.card.dc != null);
    if (now == self.card_fallback) return;
    const was = self.card_fallback;
    self.card_fallback = now;
    const win = self.window;
    const area = win.deskRect();
    if (now == .none) {
        log.info("pane sidebar card back on its material window={s} was={s}", .{ win.ipc_name orelse "?", @tagName(was) });
        return;
    }
    log.warn("pane sidebar card fallback={s} window={s} desk_area={d}x{d} sidebar_top={d} desk_top={d} desk_gen={d} card={d}x{d}", .{
        @tagName(now),
        win.ipc_name orelse "?",
        area.right - area.left,
        area.bottom - area.top,
        win.paneSidebarTop(),
        win.deskTop(),
        win.pane_desk.desk_gen,
        self.card.w,
        self.card.h,
    });
}

/// The card `paintCard` draws, in the window's client pixels, for the
/// window's desk paint to cast its shadow (T1894): the card is flush with the
/// column's trailing edge, and this child cannot paint past its own rect, so
/// the shadow Mac spills onto the grid margin has to come from the window.
/// Null when the column is not on screen, in the flat style, or mid-glide -
/// the gliding column is an overlay, and the card under it settles when the
/// glide does.
pub fn deskCard(self: *PaneSidebar) ?w32.RECT {
    if (!self.elevated() or self.column != null) return null;
    if (w32.IsWindowVisible(self.hwnd) == 0) return null;
    const parent = self.window.hwnd orelse return null;
    const l = self.currentLayout();
    if (l.card.right <= l.card.left or l.card.bottom <= l.card.top) return null;
    var wr: w32.RECT = undefined;
    if (w32.GetWindowRect(self.hwnd, &wr) == 0) return null;
    var origin: w32.POINT = .{ .x = wr.left, .y = wr.top };
    if (w32.ScreenToClient(parent, &origin) == 0) return null;
    return .{
        .left = origin.x + l.card.left,
        .top = origin.y + l.card.top,
        .right = origin.x + l.card.right,
        .bottom = origin.y + l.card.bottom,
    };
}

/// The header (toggle + caption + buttons), the section rule and caption,
/// and the rows of the expanded panel.
pub fn paintRows(self: *PaneSidebar, hdc: w32.HDC, l: *const pane_sidebar.Layout, t: Theme) void {
    if (self.paint_bare) return;
    // Header: the toggle first, "PANES" (or "ALL WINDOWS") after it, the
    // all-windows button at the trailing edge.
    if (self.caption_bold_font) |f| _ = w32.SelectObject(hdc, @ptrCast(f));
    const caption = if (self.all_windows)
        std.unicode.utf8ToUtf16LeStringLiteral("ALL WINDOWS")
    else
        std.unicode.utf8ToUtf16LeStringLiteral("PANES");
    const caption_right = (if (l.add.width() > 0) l.add.left else l.scope.left) - pane_sidebar.px(pane_sidebar.sm_dip, self.scale);
    drawText(hdc, caption, .{
        .left = l.caption_x,
        .top = l.header.top,
        .right = caption_right,
        .bottom = l.header.bottom,
    }, t.secondary, w32.DT_VCENTER | w32.DT_END_ELLIPSIS);
    // ALL WINDOWS carries how many windows, styled as a project header's
    // count (T1924; Mac `PaneSidebarCount` beside the caption, 6pt after it).
    if (self.all_windows) {
        var nb: [16]u8 = undefined;
        const count8 = std.fmt.bufPrint(&nb, "{d}", .{self.window_count}) catch "";
        var cw: [16]u16 = undefined;
        const cn = std.unicode.utf8ToUtf16Le(&cw, count8) catch 0;
        const left = l.caption_x + textWidth(hdc, caption) + pane_sidebar.px(6, self.scale);
        if (self.caption_font) |f| _ = w32.SelectObject(hdc, @ptrCast(f));
        if (left + textWidth(hdc, cw[0..cn]) <= caption_right) {
            drawText(hdc, cw[0..cn], .{ .left = left, .top = l.header.top, .right = caption_right, .bottom = l.header.bottom }, t.secondary, w32.DT_VCENTER);
        }
    }
    self.paintToggle(hdc, l, t);
    self.paintScope(hdc, l, t);
    self.paintAdd(hdc, l, t);
    self.paintSearch(hdc, l, t);
    // Below the controls, everything scrolls (T1878): clipped to the
    // viewport, so a row passing under the header is cut there.
    const saved = w32.SaveDC(hdc);
    defer _ = w32.RestoreDC(hdc, saved);
    const vp = l.viewport;
    if (vp.height() > 0) _ = w32.IntersectClipRect(hdc, vp.left, vp.top, vp.right, vp.bottom);
    if (l.no_match) |r| {
        // Mac's tertiary note: information, not an error.
        if (self.caption_font) |f| _ = w32.SelectObject(hdc, @ptrCast(f));
        drawText(hdc, std.unicode.utf8ToUtf16LeStringLiteral("No matching panes"), r, t.secondary, w32.DT_VCENTER | w32.DT_END_ELLIPSIS);
    }

    if (!self.paint_header_comp) self.paintTrayHeader(hdc, l, t);
    // The outline's hairlines and heads - or, in the single roster, this
    // window's header (T2324).
    self.paintOutline(hdc, l, t);

    const emphasized = self.isEmphasized();
    const clip = clipOf(hdc);
    for (0..l.count) |i| {
        if (!l.shown(i) or self.paint_lifted == i or self.lifted_items.isSet(i) or self.paint_comp_rows.isSet(i)) continue;
        const hovered = self.rowHovered(i);
        if (clip) |c| if (!motion.overlaps(c, l.items[i])) {
            const e = self.entries.items[i];
            self.tallyUnpainted(e, l.items[i], !hovered and e.bell and e.section == .stashed);
            continue;
        };
        self.paintRow(hdc, l, i, l.items[i], hovered, emphasized, t);
    }
    self.paintDropSlot(hdc, l, t);
    self.paintSticky(hdc, l, t);
    self.paintThumb(hdc, l, t);
}

/// One expanded row at `r` - where the layout put it, slid (T2304), or held
/// by the pointer.
pub fn paintRow(self: *PaneSidebar, hdc: w32.HDC, l: *const pane_sidebar.Layout, i: usize, r: pane_sidebar.Rect, hovered: bool, emphasized: bool, t: Theme) void {
    self.paint_placed = null;
    self.paintRowBody(hdc, l, i, r, hovered, emphasized, t);
    self.sheenText(hdc, paintRowBody, .{ l, i, r, hovered, emphasized, t });
}

pub fn paintRowBody(self: *PaneSidebar, hdc: w32.HDC, l: *const pane_sidebar.Layout, i: usize, r: pane_sidebar.Rect, hovered: bool, emphasized: bool, t: Theme) void {
    const e = self.entries.items[i];
    // The pill, its sheen and its glyph: what a rail tile is too.
    const pill = self.paintPill(hdc, r, e, l.indent[i], hovered, emphasized, false, t);
    const icon_r = pill.icon;
    const ink = if (e.selected) t.text else t.secondary;
    const text_inset = pane_sidebar.px(toc.text_inset_dip, self.scale);

    // The trailing edge: the hover buttons (T2280, Mac dc2bbab6b -
    // stash/restore on this window's rows, then the x on every row,
    // T2298) replace the bell
    // dot while the pointer is on the row, so the two never crowd each
    // other. A question has no accessory any more (Mac 2924ea5cc).
    const text_left = icon_r.right + pane_sidebar.px(pane_sidebar.icon_text_gap_dip, self.scale);
    var text_right = r.right - text_inset;
    const sm = pane_sidebar.px(pane_sidebar.sm_dip, self.scale);
    // Renamed in place (T2339): the field takes the buttons' room too, and
    // they stay away while it edits (Mac `isHovered && !isEditing`).
    const editing = self.renamingPane(e.pane);
    if (hovered and !editing) {
        // Another window's row offers the x alone (T2298); a terminal's
        // leads with the pencil (T2339).
        const x = l.rowClose(i, self.scale);
        text_right = x.left - sm;
        if (row_menu.rowOffersStash(e.own)) {
            const button = l.rowButton(i, self.scale);
            text_right = button.left - sm;
            self.paintRowButton(hdc, .{ .item_button = i }, button, if (e.section == .stashed) glyph_restore else glyph_stash, self.buttonUnder(pill, button, t), t);
        }
        const pencil = l.rowRename(i, self.scale);
        if (pencil.width() > 0) {
            text_right = pencil.left - sm;
            self.paintRowButton(hdc, .{ .item_rename = i }, pencil, glyph_rename, self.buttonUnder(pill, pencil, t), t);
        }
        self.paintRowButton(hdc, .{ .item_close = i }, x, glyph_close, self.buttonUnder(pill, x, t), t);
    } else if (e.bell and e.section == .stashed and !editing) {
        // Mac's accessory: a stashed pane's bell dot.
        const d = @max(pane_sidebar.px(7, self.scale), 3);
        self.paintBellDot(hdc, text_right - @divTrunc(d, 2), icon_r.centerY(), t);
        text_right -= d + sm;
    }

    // The title, and the subtitle under it, centred as one block on the
    // pill beside the glyph (Mac's row is one height whatever it holds).
    const block = self.metrics.title_h + if (e.subtitle.len > 0) self.metrics.caption_h else 0;
    const text_top = r.top + @divTrunc(r.height() - block, 2);
    const title_bottom = text_top + self.metrics.title_h;
    if (self.title_font) |f| _ = w32.SelectObject(hdc, @ptrCast(f));
    const title_r: pane_sidebar.Rect = .{ .left = text_left, .top = text_top, .right = text_right, .bottom = title_bottom };
    if (editing) {
        self.paintRenameField(hdc, title_r, self.title_font, pill.under, t);
    } else drawText(hdc, e.title, liftedText(title_r, self.metrics.title_drop), ink, w32.DT_VCENTER | w32.DT_END_ELLIPSIS);
    if (e.subtitle.len > 0) {
        if (self.caption_font) |f| _ = w32.SelectObject(hdc, @ptrCast(f));
        // Lifted with its title (T4378): the two lines move as one block.
        drawText(hdc, e.subtitle, liftedText(.{
            .left = text_left,
            .top = title_bottom,
            .right = text_right,
            .bottom = title_bottom + self.metrics.caption_h,
        }, self.metrics.title_drop), t.secondary, w32.DT_VCENTER | w32.DT_END_ELLIPSIS);
    }
}

/// The stuck project header (T1878, Mac's sticky section header): painted
/// last, on the panel's own material across the viewport's width, so the
/// rows passing beneath it never show through its text.
pub fn paintSticky(self: *PaneSidebar, hdc: w32.HDC, l: *const pane_sidebar.Layout, t: Theme) void {
    const k = l.sticky orelse return;
    const hd = l.heads[k];
    if (hd.index >= self.groups.items.len) return;
    const band: pane_sidebar.Rect = .{ .left = l.viewport.left, .top = hd.rect.top, .right = l.viewport.right, .bottom = hd.rect.bottom };
    // The card's own material under it (T2290: one card in both styles).
    if (self.card.dc) |m| {
        _ = w32.BitBlt(hdc, band.left, band.top, band.width(), band.height(), m, band.left, band.top, w32.SRCCOPY);
    } else fillRect(hdc, band, rgb(t.surface));
    self.paintHead(hdc, hd, k, self.groups.items[hd.index], t);
}

/// The overlay thumb on the scrolled region's trailing edge, while there is
/// anything to scroll: the app's overlay scrollbar idiom (the Activity
/// Monitor's), brighter while it is being dragged.
pub fn paintThumb(self: *PaneSidebar, hdc: w32.HDC, l: *const pane_sidebar.Layout, t: Theme) void {
    const r = scroll_mod.thumb(l, self.scale) orelse return;
    const dragging = self.thumb_drag != null;
    const ink = if (dragging) shade(t.surface, if (t.dark) 96 else -96) else shade(t.surface, if (t.dark) 56 else -56);
    fillRound(hdc, r, @divTrunc(r.width(), 2), rgb(ink));
}
