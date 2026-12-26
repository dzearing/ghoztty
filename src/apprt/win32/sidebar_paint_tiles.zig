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
const chrome_button = @import("chrome_button.zig");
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
const sidebar_paint_rows = @import("sidebar_paint_rows.zig");
const sidebar_paint_heads = @import("sidebar_paint_heads.zig");
const pane_roster = @import("pane_roster.zig");

const CardCache = PaneSidebar.CardCache;
const Group = PaneSidebar.Group;
const Theme = PaneSidebar.Theme;
const cardReallocOn = PaneSidebar.cardReallocOn;
const clipOf = PaneSidebar.clipOf;
const fillRect = PaneSidebar.fillRect;
const fillRound = PaneSidebar.fillRound;
const glyph = PaneSidebar.glyph;
const glyph_add = PaneSidebar.glyph_add;
const glyph_app_window = PaneSidebar.glyph_app_window;
const rgb = PaneSidebar.rgb;
const ruleColor = PaneSidebar.ruleColor;
const strokeRound = PaneSidebar.strokeRound;
const windowFade = PaneSidebar.windowFade;

/// A COLORREF back as a color, for a blend.
pub fn fromRef(c: u32) color_math.Rgb {
    return .{ .r = @truncate(c), .g = @truncate(c >> 8), .b = @truncate(c >> 16) };
}

/// One of a hovered row's buttons - a row's stash / restore, pencil and x, a
/// header's pencil, + and x - as the shared button (T4550): the compact
/// variant on whatever the row's fill is. It used to be its own painter, a
/// circle washed over what it sat on even at rest (T2298, Mac
/// `PaneSidebarItemButton`) with a glyph that brightened on hover; the user
/// asked for one button everywhere (T4549), so it is now the tab strip's
/// button at the row's size: no fill at rest, a 4 DIP rounded fill under the
/// pointer, the same grey mark in every state.
pub fn paintRowButton(self: *PaneSidebar, hdc: w32.HDC, hit: pane_sidebar.Hit, b: pane_sidebar.Rect, g: u16, under: color_math.Rgb, t: Theme) void {
    _ = t;
    const sp = self.paintButton(hdc, hit, b, .compact, under, true);
    glyph(hdc, self.scale, b, g, 10, chrome_button_paint.inkRef(sp));
}

/// The shared button's frame (`chrome_button_paint.frame`) for the sidebar
/// control `hit` laid out in `box`, its state read from the pointer: what
/// every sidebar button paints first, the caller drawing its mark after in
/// the returned spec's ink. A disabled button never lights.
pub fn paintButton(self: *PaneSidebar, hdc: w32.HDC, hit: pane_sidebar.Hit, box: pane_sidebar.Rect, variant: chrome_button.Variant, surface: color_math.Rgb, enabled: bool) chrome_button.Spec {
    const hot = enabled and self.hoverIs(hit);
    const state: chrome_button.State = if (!enabled)
        .disabled
    else if (hot and std.meta.eql(self.pressed, hit)) .pressed else if (hot) .hover else .normal;
    return chrome_button_paint.frame(hdc, self.scale, pane_sidebar.toIcon(box), .{
        .variant = variant,
        .state = state,
        .surface = .{ .color = surface },
    });
}

/// What the card's material actually shows at the centre of `r` (T4550):
/// the surface a button on the card sits on. `Theme.surface` is the card's
/// wash alone, and the material adds a specular sheen over it, so a hover
/// shaded off the wash came out a third of the strip's step against the card
/// a person sees. The wash when there is no material to read.
pub fn materialUnder(self: *const PaneSidebar, r: pane_sidebar.Rect, t: Theme) color_math.Rgb {
    const bits = self.card.bits orelse return t.surface;
    const x = r.centerX();
    const y = r.centerY();
    if (x < 0 or y < 0 or x >= self.card.w or y >= self.card.h) return t.surface;
    const px = bits[@as(usize, @intCast(y)) * @as(usize, @intCast(self.card.w)) + @as(usize, @intCast(x))];
    return .{ .r = @truncate(px >> 16), .g = @truncate(px >> 8), .b = @truncate(px) };
}

/// The pointer is on row `i` or one of its buttons.
pub fn rowHovered(self: *const PaneSidebar, i: usize) bool {
    return self.hoverIs(.{ .item = i }) or self.hoverIs(.{ .item_button = i }) or self.hoverIs(.{ .item_close = i }) or
        self.hoverIs(.{ .item_rename = i });
}

pub fn paintMini(self: *PaneSidebar, hdc: w32.HDC, l: *const pane_sidebar.Layout, t: Theme) void {
    // The column is the terminal background - the desk, in the elevated
    // style (T1850) - and the rail is the raised card on it.
    self.paintCard(hdc, l, t);

    self.paintToggle(hdc, l, t);
    // The tiles scroll under the toggle (T1878), clipped to the card's inset.
    const saved = w32.SaveDC(hdc);
    defer _ = w32.RestoreDC(hdc, saved);
    const vp = l.viewport;
    if (vp.height() > 0) _ = w32.IntersectClipRect(hdc, vp.left, vp.top, vp.right, vp.bottom);
    if (!self.paint_header_comp) self.paintTrayHeader(hdc, l, t);
    for (l.rules[0..l.rule_count]) |r| fillRect(hdc, r, ruleColor(t));
    // This window's header with its text taken away (T2324): its + alone,
    // always shown, on the card's material.
    // The standard button on the rail (T4550), its + the panel header's.
    if (l.rail_add.width() > 0 and !self.paint_bare) {
        const sp = self.paintButton(hdc, .rail_add, l.rail_add, .standard, self.materialUnder(l.rail_add, t), true);
        PaneSidebar.symbol(hdc, self.scale, l.rail_add, .plus, PaneSidebar.header_symbol_dip, chrome_button_paint.inkRef(sp));
    }

    const emphasized = self.isEmphasized();
    const clip = clipOf(hdc);
    for (0..l.count) |i| {
        if (self.paint_lifted == i or self.paint_comp_rows.isSet(i)) continue;
        // On the rail of windows a window's other panes have no tile; its
        // own tile carries their busy (T2447).
        if (l.windowTiles() and !l.windowTile(i)) continue;
        if (clip) |c| if (!motion.overlaps(c, l.items[i])) {
            if (l.windowTile(i)) {
                self.paint_placed = null;
                if (self.tileGroup(i)) |g| _ = self.sheenFor(windowFade(g), g.busy, l.items[i]);
                self.sheenTextOwed();
                continue;
            }
            const e = self.entries.items[i];
            self.tallyUnpainted(e, l.items[i], e.bell and e.section == .stashed);
            continue;
        };
        if (l.windowTile(i)) {
            self.paintWindowTile(hdc, i, l.items[i], self.rowHovered(i), emphasized, t);
            continue;
        }
        self.paintTile(hdc, i, l.items[i], self.rowHovered(i), emphasized, t);
    }
    self.paintDropSlot(hdc, l, t);
    self.paintThumb(hdc, l, t);
}

/// One rail tile at `r` (see `paintRow`).
pub fn paintTile(self: *PaneSidebar, hdc: w32.HDC, i: usize, r: pane_sidebar.Rect, hovered: bool, emphasized: bool, t: Theme) void {
    self.paint_placed = null;
    self.paintTileBody(hdc, i, r, hovered, emphasized, t);
    self.sheenText(hdc, paintTileBody, .{ i, r, hovered, emphasized, t });
}

pub fn paintTileBody(self: *PaneSidebar, hdc: w32.HDC, i: usize, r: pane_sidebar.Rect, hovered: bool, emphasized: bool, t: Theme) void {
    const e = self.entries.items[i];
    // The row without its text (T2279): the same pill, sheen and glyph, and
    // the glassy rim a bare glyph needs to read as a button (T2309).
    _ = self.paintPill(hdc, r, e, 0, hovered, emphasized, true, t);
    // The corner (Mac `tile`): a stashed pane's bell dot, at the pill's
    // top trailing corner. The question disc that sat there went with
    // T2280 (Mac 2924ea5cc).
    if (e.bell and e.section == .stashed) {
        const d = @max(pane_sidebar.px(7, self.scale), 3);
        const one = pane_sidebar.px(1, self.scale);
        const three = pane_sidebar.px(3, self.scale);
        self.paintBellDot(hdc, r.right + one - @divTrunc(d, 2), r.top + three + @divTrunc(d, 2), t);
    }
}

/// A window's rail tile (T2445, Mac 9e2e2902a `PaneSidebarWindowTile`): the
/// window glyph on a pane tile's own pill, rim and all; selected as the
/// window's expanded row is - this window, or the one just clicked here.
/// Its busy is the window's rolled up (T2447), never its first pane's:
/// it sheens while any of the window's panes works, folded or open.
pub fn paintWindowTile(self: *PaneSidebar, hdc: w32.HDC, i: usize, r: pane_sidebar.Rect, hovered: bool, emphasized: bool, t: Theme) void {
    self.paint_placed = null;
    self.paintWindowTileBody(hdc, i, r, hovered, emphasized, t);
    self.sheenText(hdc, paintWindowTileBody, .{ i, r, hovered, emphasized, t });
}

pub fn paintWindowTileBody(self: *PaneSidebar, hdc: w32.HDC, i: usize, r: pane_sidebar.Rect, hovered: bool, emphasized: bool, t: Theme) void {
    const g = self.tileGroup(i) orelse return;
    var e = self.entries.items[i];
    e.selected = self.windowTileSelected(g);
    const radius = pane_sidebar.px(toc.row_corner_dip, self.scale);
    const sel = list_selection.rowPaint(t.surface, t.accent, .{
        .selected = e.selected,
        .focused = emphasized,
        .hovered = hovered,
        .focus_visible = false,
    });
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
        self.paintOverlay(hdc, r, radius, self.sheenFor(windowFade(g), g.busy, r), motion.tileRim(t.dark, hovered), t);
    }
    const icon_w = pane_sidebar.px(pane_sidebar.icon_dip, self.scale);
    const left = r.left + pane_sidebar.px(toc.text_inset_dip, self.scale);
    const top = r.top + @divTrunc(r.height() - self.metrics.title_h, 2);
    const icon_r: pane_sidebar.Rect = .{ .left = left, .top = top, .right = left + icon_w, .bottom = top + self.metrics.title_h };
    // Mac: primary under the pointer or on the key window's selection,
    // secondary otherwise.
    const strong = hovered or (e.selected and emphasized);
    glyph(hdc, self.scale, icon_r, glyph_app_window, 12, if (strong) t.text else t.secondary);
    // A pane dragged over it would join this window (T2449, Mac
    // `isDropTarget`): a 2pt accent ring round the pill.
    if (self.join_tile) |k| if (k == g.key) {
        strokeRound(hdc, r, radius, rgb(t.accent), @max(pane_sidebar.px(join_ring_dip, self.scale), 1));
    };
}

/// The join target's ring (T2449), Mac's `lineWidth: 2`.
pub const join_ring_dip: i32 = 2;

/// The window group item `i`'s rail tile stands for, when it carries one
/// (`Layout.windowTile`, read from the roster so it needs no layout).
/// Whether the press arriving now - the pointer is where it landed - is one
/// whose click raises another window (T2863, `row_menu.pressLeavesWindowBehind`).
pub fn pressLeavesWindowBehind(self: *PaneSidebar) bool {
    var pt: w32.POINT = undefined;
    if (w32.GetCursorPos_(&pt) == 0 or w32.ScreenToClient(self.hwnd, &pt) == 0) return false;
    return self.pressLeavesWindowBehindAt(pt.x, pt.y);
}

/// The same question for a press at client `(x, y)`.
pub fn pressLeavesWindowBehindAt(self: *PaneSidebar, x: i32, y: i32) bool {
    // A held drag, the edge, the thumb and an open name field are this
    // window's business.
    if (self.rename != null or self.item_drag != null or self.edge != null) return false;
    if (self.thumbAt(x, y) != null or self.onEdgeAt(x, y)) return false;
    const hit = self.hitAt(x, y);
    const press: row_menu.Press, const own: bool = switch (hit) {
        .item => |i| blk: {
            if (i >= self.entries.items.len) return false;
            if (self.tileGroup(i)) |g| break :blk .{ .tile, g.own };
            break :blk .{ .row, self.entries.items[i].own };
        },
        .head, .head_add => |k| blk: {
            const l = self.currentLayout();
            if (k >= l.head_count) return false;
            const hd = l.heads[k];
            if (hd.kind != .window or hd.index >= self.groups.items.len) return false;
            const g = self.groups.items[hd.index];
            const p: row_menu.Press = if (hit == .head) .window_header else .window_add;
            break :blk .{ p, g.own };
        },
        else => return false,
    };
    return row_menu.pressLeavesWindowBehind(press, own);
}

pub fn tileGroup(self: *const PaneSidebar, i: usize) ?Group {
    if (!self.all_windows or self.mode != .mini or i >= self.entries.items.len) return null;
    const e = self.entries.items[i];
    if (i > 0 and self.entries.items[i - 1].group == e.group) return null;
    if (e.group >= self.groups.items.len) return null;
    return self.groups.items[e.group];
}

pub fn windowTileSelected(self: *const PaneSidebar, g: Group) bool {
    if (self.clicked_window) |k| return k == g.key;
    return g.own;
}

/// What a cache holds (T2290): the side panel's card on the flat terminal
/// background, or - elevated - an unfocused pane's card over the desk, its
/// sheet glass when the panes are.
pub const Material = union(enum) {
    card,
    pane: bool,
};

pub const CardFallback = card_surface.CardFallback;
pub const cardFallback = card_surface.cardFallback;

/// Build `cache` when anything it was built from changed. With a `desk`
/// (the elevated style, T1850) the card is composited over the window's
/// gradient - this window sits at the desk's left edge, so its pixels are the
/// desk's first `w` columns - at the layout's own `card` rect; without one it
/// is the side panel's card on the flat terminal background.
pub fn ensureMaterial(
    cache: *CardCache,
    hdc: w32.HDC,
    w: i32,
    h: i32,
    bg: color_math.Rgb,
    scale: f32,
    material: Material,
    desk: ?PaneDesk.Backdrop,
    card: pane_sidebar.Rect,
) void {
    const gen: u32 = if (desk) |d| d.gen else 0;
    const ins: [4]i32 = .{ card.left, card.top, card.right, card.bottom };
    const stale = cache.dc == null or cache.w != w or cache.h != h or
        !std.meta.eql(cache.bg, bg) or cache.scale != scale or
        cache.desk_gen != gen or !std.meta.eql(cache.insets, ins) or !std.meta.eql(cache.material, material);
    if (!stale) return;
    if (w <= 0 or h <= 0) {
        cache.release();
        return;
    }

    // Repaint into the section already made when it still holds the material
    // (T2995: a resize step or a new desk generation is a repaint, not a new
    // section); make one only when the column outgrew it or its width moved.
    const reuse = cache.dc != null and cache.bits != null and
        card_surface.fits(cache.w, cache.cap_h, w, h) and !cardReallocOn();
    if (!reuse) {
        cache.release();
        const cap_h = card_surface.capacityHeight(h);
        var bmi = std.mem.zeroes(w32.BITMAPINFO);
        bmi.bmiHeader.biSize = @sizeOf(w32.BITMAPINFOHEADER);
        bmi.bmiHeader.biWidth = w;
        bmi.bmiHeader.biHeight = -cap_h; // top-down
        bmi.bmiHeader.biPlanes = 1;
        bmi.bmiHeader.biBitCount = 32;

        const mem_dc = w32.CreateCompatibleDC(hdc) orelse return;
        var bits: ?*anyopaque = null;
        const bmp = w32.CreateDIBSection(mem_dc, &bmi, w32.DIB_RGB_COLORS, &bits, null, 0) orelse {
            _ = w32.DeleteDC(mem_dc);
            return;
        };
        const raw = bits orelse {
            _ = w32.DeleteObject(bmp);
            _ = w32.DeleteDC(mem_dc);
            return;
        };
        _ = w32.SelectObject(mem_dc, bmp);
        cache.dc = mem_dc;
        cache.bmp = bmp;
        cache.bits = @as([*]u32, @ptrCast(@alignCast(raw)));
        cache.cap_h = cap_h;
        cache.allocs +%= 1;
    } else {
        // GDI may still hold a batched blit out of this section.
        _ = w32.GdiFlush();
    }
    // Rows are `w` wide in either case, so the material is the section's
    // first `w * h` pixels: what the `bits` readers take as a `w`-wide image.
    const pixels = @constCast(cache.bits.?)[0..@intCast(w * h)];
    paintMaterial(pixels, w, h, bg, scale, material, desk, card);
    cache.paints +%= 1;

    cache.w = w;
    cache.h = h;
    cache.bg = bg;
    cache.scale = scale;
    cache.desk_gen = gen;
    cache.insets = ins;
    cache.material = material;
}

/// The card's material alone - the desk (or the terminal background) with the
/// card on `card` over it, no rows - into `pixels`, `w` x `h`: what
/// `ensureMaterial` caches for the paint, and what a declared column glide
/// widens its narrower frame's card with (T2872).
pub fn paintMaterial(pixels: []u32, w: i32, h: i32, bg: color_math.Rgb, scale: f32, material: Material, desk: ?PaneDesk.Backdrop, card: pane_sidebar.Rect) void {
    if (desk) |d| {
        copyDesk(pixels, w, h, d, bg);
        // The pane card exactly on `layout().card`, drawn by the painter the
        // panes' own cards are: no glow (it is never the focused card), the
        // resting rim, and the sheet a pane wears.
        const cards = [1]pane_elevation.Card{.{ .left = card.left, .top = card.top, .right = card.right, .bottom = card.bottom }};
        pane_elevation.paintCards(pixels, @intCast(w), @intCast(h), &cards, .{
            .fill = bg,
            .is_light = color_math.isLight(bg),
            .scale = scale,
            .glass = switch (material) {
                .pane => |glass| glass,
                .card => false,
            },
        });
    } else {
        // The side panel's material, its card on `layout().card` (T4610):
        // the banner card's own 12 DIP margin is the flat rail's alone, and
        // an elevated card off the desk (T4609) is laid out 10 DIP in with
        // none trailing.
        banner_card.render(pixels, card_surface.materialMetrics(w, h, scale, card.left, card.top, card.right, card.bottom), bg);
    }
}

/// The desk's first `w` x `h` pixels into `out` - the sidebar's column starts
/// at the desk's left edge. Past the desk (a size change mid-flight) is the
/// terminal background.
pub fn copyDesk(out: []u32, w: i32, h: i32, d: PaneDesk.Backdrop, bg: color_math.Rgb) void {
    const fill: u32 = (@as(u32, bg.r) << 16) | (@as(u32, bg.g) << 8) | bg.b;
    const uw: usize = @intCast(w);
    const dw: usize = @intCast(d.w);
    for (0..@intCast(h)) |y| {
        const row = out[y * uw ..][0..uw];
        if (y >= @as(usize, @intCast(d.h))) {
            @memset(row, fill);
            continue;
        }
        const n = @min(uw, dw);
        @memcpy(row[0..n], d.pixels[y * dw ..][0..n]);
        if (n < uw) @memset(row[n..], fill);
    }
}

/// Double-buffered: the whole column is drawn into a memory DC and blitted
/// once, so a refresh never shows a half-painted list.
/// The frame into `hdc`, buffered - only the part `update` asks for (T1925):
/// a motion frame invalidates its moving pills alone, so the buffer is their
/// box and the column's other rows are tallied rather than drawn. The frame
/// is laid out and painted in the column's own coordinates either way, so
/// what lands is the same pixels a whole repaint would put there.
pub fn paintBuffered(self: *PaneSidebar, hdc: w32.HDC, width: i32, height: i32, update: w32.RECT) void {
    if (width <= 0 or height <= 0) return;
    const left = std.math.clamp(update.left, 0, width);
    const top = std.math.clamp(update.top, 0, height);
    const right = std.math.clamp(update.right, left, width);
    const bottom = std.math.clamp(update.bottom, top, height);
    const bw = right - left;
    const bh = bottom - top;
    if (bw <= 0 or bh <= 0) return;
    if (self.anim_armed) {
        self.motion_frames += 1;
        self.motion_px += @intCast(bw * bh);
        self.motion_client_px += @intCast(width * height);
    }
    if (self.translucentOpacity()) |o| {
        if (self.paintPremultiplied(hdc, width, height, .{ .left = left, .top = top, .right = right, .bottom = bottom }, o)) return;
    }
    const mem = w32.CreateCompatibleDC(hdc) orelse return self.paint(hdc, width, height);
    defer _ = w32.DeleteDC(mem);
    const bmp = w32.CreateCompatibleBitmap(hdc, bw, bh) orelse return self.paint(hdc, width, height);
    defer _ = w32.DeleteObject(bmp);
    const old = w32.SelectObject(mem, bmp);
    defer _ = w32.SelectObject(mem, old);
    _ = w32.SetViewportOrgEx(mem, -left, -top, null);
    self.paint(mem, width, height);
    _ = w32.BitBlt(hdc, left, top, bw, bh, mem, left, top, w32.SRCCOPY);
}

/// The byte `background-opacity` gives the desk when this column's window is
/// translucent (T1905), or null when it is opaque and the column paints plain.
pub fn translucentOpacity(self: *const PaneSidebar) ?u8 {
    if (!self.window.translucent) return null;
    return desk_palette.opacityByte(self.window.app.config.@"background-opacity");
}

/// `paint` into `hdc`'s `rect` as a translucent window shows it (T1905).
///
/// The column is a GDI child painting into its top-level's per-pixel-alpha
/// surface, where GDI writes alpha 0: painted plain it was see-through ink
/// beside a desk that takes `background-opacity` (T1852). So it is painted
/// into a 32bpp buffer and every pixel premultiplied the way the grid's desk
/// is - the column's slice of the desk at `opacity`, the card and everything
/// painted on it opaque (`desk_palette.translucentPainted`) - and blitted with
/// that alpha. The card's material is the reference that tells desk from card,
/// shadow included; mid-glide, when the material is another width, the bare
/// desk is, which only leaves the card's shadow opaque for those frames. The
/// flat style has no desk: its terminal background takes the opacity, as the
/// window's own chrome does (`Window.paintAlphaCorrect`). False when a buffer
/// cannot be made; the caller then paints plain.
pub fn paintPremultiplied(self: *PaneSidebar, hdc: w32.HDC, width: i32, height: i32, rect: w32.RECT, o: u8) bool {
    const bw = rect.right - rect.left;
    const bh = rect.bottom - rect.top;
    if (bw <= 0 or bh <= 0) return true;
    const buf = Dib32.create(hdc, bw, bh) orelse return false;
    defer buf.destroy();
    _ = w32.SetViewportOrgEx(buf.dc, -rect.left, -rect.top, null);
    self.paint(buf.dc, width, height);
    _ = w32.GdiFlush();

    const t = self.theme();
    const bg: u32 = (@as(u32, t.bg.r) << 16) | (@as(u32, t.bg.g) << 8) | t.bg.b;
    const desk = self.window.deskBackdrop();
    const uw: usize = @intCast(width);
    const material: ?[]const u32 = if (desk != null and self.card.bits != null and self.card.w == width and self.card.h == height)
        self.card.bits.?[0 .. uw * @as(usize, @intCast(height))]
    else
        null;
    const ubw: usize = @intCast(bw);
    for (0..@intCast(bh)) |row| {
        const y: usize = row + @as(usize, @intCast(rect.top));
        const out = buf.pixels[row * ubw ..][0..ubw];
        for (out, 0..) |*px, col| {
            const x: usize = col + @as(usize, @intCast(rect.left));
            const d: u32 = if (desk) |dk| blk: {
                const dw: usize = @intCast(dk.w);
                if (x >= dw or y >= @as(usize, @intCast(dk.h))) break :blk bg;
                break :blk dk.pixels[y * dw + x] & 0x00FF_FFFF;
            } else bg;
            const ref = if (material) |m| m[y * uw + x] else d;
            px.* = desk_palette.translucentPainted(px.*, ref, d, o);
        }
    }
    _ = w32.BitBlt(hdc, rect.left, rect.top, bw, bh, buf.dc, rect.left, rect.top, w32.SRCCOPY);
    return true;
}
