const Window = @import("Window.zig");

const std = @import("std");
const BannerOverlay = @import("BannerOverlay.zig").BannerOverlay;
const resize_paint = @import("resize_paint.zig");
const Surface = @import("Surface.zig");
const w32 = @import("win32.zig");
const HeroCarousel = @import("HeroCarousel.zig");
const hero_math = @import("hero_math.zig");
const chrome_comp = @import("chrome_comp.zig");
const desk_edge_backstop = @import("desk_edge_backstop.zig");
const pane_elevation = @import("pane_elevation.zig");
const shadow_layer = @import("shadow_layer.zig");
const pane_stack_grid = @import("pane_stack_grid.zig");
const pane_stack_strip = @import("pane_stack_strip.zig");
const busy_light = @import("busy_light.zig");
const PaneDesk = @import("PaneDesk.zig");
const desk_palette = @import("desk_palette.zig");
const commit_coherence = @import("commit_coherence.zig");
const color_math = @import("color_math.zig");
const prof = @import("handoff_profile.zig");

const MAX_DRAG_NODES = Window.MAX_DRAG_NODES;
const PaneSlot = Window.PaneSlot;
const TuckedStrip = Window.TuckedStrip;
const busyReportFor = Window.busyReportFor;
const childClientRect = Window.childClientRect;
const drawDeskStripNames = Window.drawDeskStripNames;
const gridDivider = Window.gridDivider;
const headerBandsDirty = Window.headerBandsDirty;
const headerResendOff = Window.headerResendOff;
const layDeskStripNames = Window.layDeskStripNames;
const log = Window.log;
const resizeTrace = Window.resizeTrace;
const stackTrace = Window.stackTrace;
const stackTraceOn = Window.stackTraceOn;
const toWinRect = Window.toWinRect;
const updateRegionRects = Window.updateRegionRects;
const winRect = Window.winRect;

/// The elevated style's window-owned pixels (T1831): the ocean desk over the
/// whole content area, and on it a raised card - shadow, antialiased rounded
/// corners in the terminal's background, hairline rim - for every pane the
/// grid shows. The pane children sit on top (`WS_CLIPCHILDREN` keeps the blit
/// off them), each clipped to its card by `applyCardRegions`.
///
/// A visible pane's card is its whole slot, header and banner band included:
/// on Mac those are inside the pane's card too.
pub fn paintPaneDesk(self: *Window, hdc: w32.HDC) void {
    prof.deskMark();
    defer prof.deskLap(.d_rest);
    if (self.hwnd) |hw| resizeTrace("desk-enter", hw);
    // T2843: the prelude's steps on the QPC clock, under the stack trace.
    const pre_traced = stackTraceOn();
    var pre: [9]i64 = [_]i64{0} ** 9;
    if (pre_traced) _ = w32.QueryPerformanceCounter(&pre[0]);
    // The whole desk, the sidebar's column included (T1850): the window's
    // blit cannot reach under the sidebar child, but the gradient has to be
    // laid out across the full width for the sidebar's slice of it to join
    // the grid's seamlessly.
    const area = self.deskRect();
    const w = area.right - area.left;
    const h = area.bottom - area.top;
    if (w <= 0 or h <= 0) return;
    // A handed-back drag bar (T4440) comes down after this paint's upload.
    defer self.finishDragBarHide();
    var slots: [MAX_DRAG_NODES]PaneSlot = undefined;
    const n = self.deskSlots(&slots);
    // One slot past the panes' for the sidebar's card (T1894).
    var cards: [MAX_DRAG_NODES + 1]pane_elevation.Card = undefined;
    const pal = self.chromePalette();
    // A header band is a GDI painter over the desk (T2509): on the compositor
    // it paints the desk's overlay (T2544).
    var headers = false;
    var bands_now: [MAX_DRAG_NODES]w32.RECT = undefined;
    var nbn: usize = 0;
    for (slots[0..n], 0..) |slot, i| {
        cards[i] = .{
            .left = slot.rect.left - area.left,
            .top = slot.rect.top - area.top,
            .right = slot.rect.right - area.left,
            .bottom = slot.rect.bottom - area.top,
        };
        // The card takes the colours of what sits at its edges (T1851): a
        // header band's or a viewer's nav bar across the top, a viewer's
        // page below - so its corners are curves in those colours, not a
        // terminal-coloured rim round them.
        const inner = self.cardInner(slot.rect);
        if (self.rearrangeHeaderFor(slot.rect)) |l| {
            headers = true;
            bands_now[nbn] = toWinRect(l.band);
            nbn += 1;
            cards[i].head = self.rearrangeBandRgb(slot.view, pal);
            cards[i].head_bottom = l.band.bottom - area.top;
            cards[i].head_glass = self.rearrangeBandGlass(slot.view);
        }
        if (slot.view.viewer()) |v| {
            const cc = v.cardColors();
            cards[i].fill = cc.fill;
            if (cards[i].head == null) if (cc.head) |hc| {
                cards[i].head = hc;
                cards[i].head_bottom = inner.top + cc.head_px - area.top;
                cards[i].head_glass = cc.head_glass;
            };
        }
    }
    // The focused card's glow (T1834), and mid-fade the one it is leaving.
    var glows: [2]pane_elevation.Glow = undefined;
    var ng: usize = 0;
    const level = pane_elevation.fadeLevel(std.time.milliTimestamp() - self.glow_t0_ms);
    for (slots[0..n], 0..) |slot, i| {
        if (ng >= glows.len) break;
        if (self.glow_to != null and slot.view == self.glow_to.?) {
            glows[ng] = .{ .card = i, .level = level };
            ng += 1;
        } else if (self.glow_from != null and slot.view == self.glow_from.? and level < 1) {
            glows[ng] = .{ .card = i, .level = 1 - level };
            ng += 1;
        }
    }
    const bg = self.app.config.background;
    const fill: color_math.Rgb = .{ .r = bg.r, .g = bg.g, .b = bg.b };
    const glass = self.paneGlass();
    // Each busy pane's light (T1899), round its whole card.
    var lights: [PaneDesk.MAX_LIGHTS]PaneDesk.Light = undefined;
    var nl: usize = 0;
    // Which cards carry a light: theirs is the desk's ring, so they never
    // ride whole (T2793).
    var lit_cards = [_]bool{false} ** MAX_DRAG_NODES;
    const now = std.time.milliTimestamp();
    for (slots[0..n], 0..) |slot, i| {
        if (nl >= lights.len) break;
        const r = busyReportFor(slot.view, now) orelse continue;
        const shape = busy_light.shapeFor(r) orelse continue;
        lit_cards[i] = true;
        lights[nl] = .{
            .key = @intFromPtr(slot.view),
            .card = cards[i],
            .shape = shape,
            .color = busy_light.lightColor(r.state, color_math.isLight(fill)),
        };
        nl += 1;
    }
    // A glass desk runs up under the chrome (T1886), whose painters lay
    // their own slice of it under the tabs and the title: the blit stops at
    // the chrome's bottom edge so it never paints over them.
    const desk_dc = self.desk_hdc orelse hdc;
    // In an elevated hero tab (T2104/T2149) the carousel lays its own band over
    // the desk, and a running slide owns the hero pane's pixels: the desk paint
    // stays off both, or a layout's `GetDC` pass would wipe them until the
    // next WM_PAINT.
    const hero_split: ?hero_math.Split = if (self.tab_count > 0 and self.tab_hero_active[self.active_tab])
        HeroCarousel.splitRects(self, self.heroRect())
    else
        null;
    const saved = if (area.top < self.chromeHeight() or hero_split != null) w32.SaveDC(desk_dc) else 0;
    defer if (saved != 0) {
        _ = w32.RestoreDC(desk_dc, saved);
    };
    if (saved != 0) _ = w32.IntersectClipRect(desk_dc, area.left, @max(area.top, self.chromeHeight()), area.right, area.bottom);
    if (hero_split) |sp| {
        _ = w32.ExcludeClipRect(desk_dc, sp.divider.left, sp.carousel.top, sp.carousel.right, sp.carousel.bottom);
        if (self.heroSlidePainted()) _ = w32.ExcludeClipRect(desk_dc, sp.hero.left, sp.hero.top, sp.hero.right, sp.hero.bottom);
    }
    // The tucked panes' strips (T2121): laid on the desk, bottom first, so
    // their corners are a card's antialiased curve and each blade's run-side
    // corners lie under the one in front (T2283); `paintStackStrips` lays the
    // names on after.
    var tucked: [MAX_DRAG_NODES]TuckedStrip = undefined;
    const nt = self.tuckedStrips(&tucked);
    var bands: [MAX_DRAG_NODES]pane_stack_strip.Band = undefined;
    const strip_bg = self.stripBackground();
    for (tucked[0..nt], 0..) |s, i| {
        const hovered = if (self.strip_hover) |hv| hv == s.view else false;
        bands[i] = .{
            .tab = .{
                .left = s.tab.left - area.left,
                .top = s.tab.top - area.top,
                .right = s.tab.right - area.left,
                .bottom = s.tab.bottom - area.top,
            },
            .axis = s.axis,
            // The desk is the card style's: the strip is the card (T2519).
            .rgb = pane_stack_strip.faceRgb(strip_bg, hovered, true),
            // A glass card's strip is its sheet (T2160, T2505) - every
            // pane's is the same since T2281.
            .glass = if (glass) .{ .bg = strip_bg, .sheet = .{} } else null,
            .leads = s.leads,
            .collapse = s.glide orelse 1,
            .band = s.glide == null,
        };
    }
    // A card gliding into or out of its strip trades its own shadow for the
    // blade's (T2307; Mac mixes one into the other by the collapse).
    for (slots[0..n], 0..) |slot, i| {
        const g = self.stripGlide(pane_stack_grid.viewId(slot.view)) orelse continue;
        cards[i].shadow = 1 - g.collapse;
    }
    // The sidebar's card (T1894), last so the panes' glow and light indices
    // stand: its column paints the card and the shadow inside it, but cannot
    // reach the grid margin its trailing shadow falls on. Every shadow goes
    // down before any card, so this one never lands on a pane's card, and its
    // own fill is under the sidebar child, which the blit does not reach.
    var nc = n;
    if (self.sidebar) |sb| if (sb.deskCard()) |r| {
        cards[nc] = .{
            .left = r.left - area.left,
            .top = r.top - area.top,
            .right = r.right - area.left,
            .bottom = r.bottom - area.top,
        };
        nc += 1;
    };
    if (pre_traced) _ = w32.QueryPerformanceCounter(&pre[1]);
    // The hovered or dragged gutter's accent bar (T2253).
    const bar: ?PaneDesk.Bar = blk: {
        // Up as its own visual over the panes (T4440): the desk leaves it
        // out, or its older copy would show where no pane covers it yet.
        if (self.drag_gutter_handle != null) break :blk null;
        var grid = self.stackGrid();
        defer if (grid) |*g| g.deinit();
        const lit = self.litGutterBar(if (grid) |*g| g else null) orelse break :blk null;
        // The dragged gutter's bar drawn into the desk (T4330), for the
        // commit-coherence oracle.
        if (self.dragging_split and commit_coherence.enabled()) if (grid) |*g| if (gridDivider(g, self.drag_split_handle)) |gi|
            self.stageDeskGutterOracle(winRect(g.dividerGutter(gi)));
        break :blk .{
            .core = .{
                .left = lit.core.left - area.left,
                .top = lit.core.top - area.top,
                .right = lit.core.right - area.left,
                .bottom = lit.core.bottom - area.top,
            },
            .color = lit.color,
            .strength = lit.strength,
        };
    };
    if (pre_traced) _ = w32.QueryPerformanceCounter(&pre[2]);
    // A paint that blits only what changed (T2454) also blits whatever the
    // window holds invalid right now - a region cut or a child's move this
    // pass made - which its caller is about to validate. A hero tab's split
    // is clipped out of the desk, so it blits the whole desk as before.
    self.pane_desk.also_blit = &.{};
    if (self.pane_desk.blit_changed_only) {
        if (hero_split != null) {
            self.pane_desk.blit_changed_only = false;
        } else if (self.hwnd) |hw| {
            const na = updateRegionRects(hw, &self.pane_desk.also_buf, area.left, area.top);
            self.pane_desk.also_blit = self.pane_desk.also_buf[0..na];
        }
    }
    // Every header band, where it is and where it was (T2835): the paint
    // after this lays the headers' ink again, and on glass nothing under it
    // but the desk.
    var header_dirty: [MAX_DRAG_NODES * 2]busy_light.Rect = undefined;
    const nhd = headerBandsDirty(bands_now[0..nbn], self.header_bands_last[0..self.header_bands_last_n], area, &header_dirty);
    @memcpy(self.header_bands_last[0..nbn], bands_now[0..nbn]);
    self.header_bands_last_n = nbn;
    if (self.pane_desk.blit_changed_only and nhd > 0 and !headerResendOff()) {
        var all: [PaneDesk.ALSO_MAX + MAX_DRAG_NODES * 2]busy_light.Rect = undefined;
        const prior = self.pane_desk.also_blit;
        @memcpy(all[0..prior.len], prior);
        @memcpy(all[prior.len..][0..nhd], header_dirty[0..nhd]);
        const none: busy_light.Rect = .{ .left = 0, .top = 0, .right = 0, .bottom = 0 };
        const na = PaneDesk.alsoFromRegion(busy_light.Rect, &self.pane_desk.also_buf, all[0 .. prior.len + nhd], none, 0, 0);
        self.pane_desk.also_blit = self.pane_desk.also_buf[0..na];
    }
    // The strips' names go out in the desk's own blit (T2485): laid by
    // `paintStackStrips` after it, the bands could be composited nameless.
    var name_rects: [MAX_DRAG_NODES]busy_light.Rect = undefined;
    var nn: usize = 0;
    for (tucked[0..nt]) |s| {
        if (s.glide != null) continue;
        name_rects[nn] = .{ .left = s.tab.left - area.left, .top = s.tab.top - area.top, .right = s.tab.right - area.left, .bottom = s.tab.bottom - area.top };
        nn += 1;
    }
    self.pane_desk.names = if (nn > 0) .{ .ctx = self, .rects = name_rects[0..nn], .draw = drawDeskStripNames, .lay = layDeskStripNames } else null;
    defer self.pane_desk.names = null;
    // The desk as the chrome host's bottom visual (T2509): the paint then
    // uploads what changed instead of blitting. What GDI draws over it goes
    // to the desk's overlay (T2544); a host whose overlay failed keeps such a
    // window's desk on GDI.
    const over = headers or hero_split != null;
    // A translucent window's painters over the desk stay on GDI with it: the
    // overlay would carry their pixels at GDI's zero alpha (T2541).
    const eligible = if (self.deskOpacity() != null) !over else (!over or self.overlayAvailable());
    if (pre_traced) _ = w32.QueryPerformanceCounter(&pre[3]);
    prof.deskLap(.d_pre);
    const on_visual = self.deskOnVisual(area, eligible);
    if (on_visual) self.clearUnderDesk(area);
    prof.deskLap(.d_visual);
    self.over_desk = on_visual and over;
    if (pre_traced) _ = w32.QueryPerformanceCounter(&pre[4]);
    if (on_visual) self.overlayPrepare(desk_dc, area, hero_split, over);
    // The overlay's version (T2835): every header band, where it is and where
    // it was, goes back to the desk before the headers are laid again. A
    // changed-only paint erases nothing of the overlay but what the desk
    // sends, and a whole paint erases only its clip - which under a divider
    // drag or a blade glide starts below the header row (T4384). Either way
    // the glass header, which lays no fill, drew its title over its own last
    // one: a smeared, double-struck title through the whole glide.
    if (on_visual and over and !headerResendOff()) for (header_dirty[0..nhd]) |r|
        self.desk_overlay.erase(.{ .left = r.left, .top = r.top, .right = r.right, .bottom = r.bottom }, self.overlay_keep[0..self.overlay_keep_n]);
    if (pre_traced) _ = w32.QueryPerformanceCounter(&pre[5]);
    self.pane_desk.sink = if (on_visual) .{
        .ctx = self,
        .upload = deskSinkUpload,
        .lights = lightsSinkUpload,
        // No surface: a handed-over scene or a lost device took it, so the
        // next upload sends the whole desk whatever changed (T4640).
        .blank = if (self.chrome_host) |*ch| ch.desk_surface == null else true,
    } else null;
    defer self.pane_desk.sink = null;
    // On the compositor the glow is its own layers over a desk composed
    // without it (T2574), so a focus move fades there and repaints nothing.
    // Only while a fade runs, though (T2843): at rest the desk composes the
    // glow itself, below.
    const glow_capable = on_visual and self.glowOnCompositor();
    // And the busy lights go over those layers (T2626), as the window draws
    // them over the glow: a ring left in the desk sat under them.
    self.syncLightsApart(glow_capable);
    const style: pane_elevation.CardStyle = .{
        .fill = fill,
        .is_light = color_math.isLight(fill),
        .scale = self.scale,
        .glass = glass,
        .glows = if (glow_capable) glows[0..0] else glows[0..ng],
    };
    // Each tree pane's card shadow as its own visual (T2741), riding with the
    // pane's: a card whose shadow went up is composed without it. Only over
    // a desk on the compositor with nothing GDI-drawn over it - a header band
    // or a hero split would be painted over a shadow it never had, and so
    // would a lit gutter bar, which the compose lays over every shadow. The
    // tucked strips' bands go down after the cards too, so a layer keeps off
    // them as it keeps off the other cards.
    var keep_off: [MAX_DRAG_NODES * 2 + 1]pane_elevation.Card = undefined;
    var nk: usize = 0;
    for (cards[0..nc]) |c| {
        keep_off[nk] = c;
        nk += 1;
    }
    for (bands[0..nt]) |b| {
        if (!b.band or nk >= keep_off.len) continue;
        keep_off[nk] = .{ .left = b.tab.left, .top = b.tab.top, .right = b.tab.right, .bottom = b.tab.bottom };
        nk += 1;
    }
    // The glow layers go over the card layers (T2793), so each is unblended
    // against the picture under it with every shadow in it - the cards as
    // they are before their shadows leave the desk for those layers.
    var glow_cards: [MAX_DRAG_NODES + 1]pane_elevation.Card = undefined;
    @memcpy(glow_cards[0..nc], cards[0..nc]);
    var whole = [_]bool{false} ** MAX_DRAG_NODES;
    if (pre_traced) _ = w32.QueryPerformanceCounter(&pre[6]);
    prof.deskLap(.d_overlay);
    // A glass card normally reads the cached desk under its body (T2833).
    // During a shade fade that desk changes each tick; keep the body in the
    // desk and use the shadow-only layer until fade completion invalidates it.
    const body_desk: ?shadow_layer.Desk = if (glass and self.desk_fade_from == null) blk: {
        const d = self.pane_desk.backdrop(w, h, style.is_light, self.desk_variant) orelse break :blk null;
        break :blk .{ .pixels = d.pixels, .w = d.w, .h = d.h, .gen = d.gen };
    } else null;
    self.syncTreeShadows(slots[0..n], cards[0..n], keep_off[0..nk], style, on_visual and !over and bar == null, glow_capable, lit_cards[0..n], whole[0..n], body_desk);
    if (pre_traced) _ = w32.QueryPerformanceCounter(&pre[7]);
    prof.deskLap(.d_shadows);
    // A card riding whole is its layer's (T2793): the desk composes without
    // it, so its memo holds while only such cards move. It stays in
    // `keep_off`, so every other layer still keeps off it, and in
    // `glow_cards` for the glow layers, which are indexed by slot.
    var desk_cards: [MAX_DRAG_NODES + 1]pane_elevation.Card = undefined;
    var nd: usize = 0;
    for (cards[0..nc], 0..) |c, i| {
        if (i < n and whole[i]) continue;
        desk_cards[nd] = c;
        nd += 1;
    }
    // At rest the glow is the desk's (T2843), as on GDI: a layer is there
    // for the compositor to FADE, and with no fade running it only cost a
    // second compose of every pixel the glow reaches that a paint changed -
    // on a fold glide, the band the lit card's moving edge sweeps, on every
    // tick. The glow is the card's backmost layer (`paintCardsWith`), so the
    // shadow and card layers over the desk lie over it in the order they
    // would be composed. Not for a lit card riding whole: the desk composes
    // without it, so its glow stays a layer.
    var desk_glows: [2]pane_elevation.Glow = undefined;
    const glow_layers = glow_capable and !self.glowAtRest(glows[0..ng], whole[0..n], &desk_glows);
    var desk_style = style;
    if (glow_capable and !glow_layers) desk_style.glows = desk_glows[0..ng];
    self.noteDeskFullCards(slots[0..n], glow_cards[0..n], whole[0..n]);
    // Each resting strip's blade shadow as its own layer (T2796), over the
    // card layers, on the same terms as theirs: the desk composes those
    // strips without it. `bands` keeps every blade for the glow layers,
    // which unblend against the picture with every shadow in it.
    var desk_bands: [MAX_DRAG_NODES]pane_stack_strip.Band = undefined;
    @memcpy(desk_bands[0..nt], bands[0..nt]);
    self.syncBladeRides(desk_bands[0..nt], tucked[0..nt], style, on_visual and !over and bar == null);
    if (pre_traced) {
        _ = w32.QueryPerformanceCounter(&pre[8]);
        stackTrace("stack trace deskpre slots={d} bar={d} also={d} visual={d} overlay={d} lights={d} shadows={d} blades={d}", .{ pre[1] - pre[0], pre[2] - pre[1], pre[3] - pre[2], pre[4] - pre[3], pre[5] - pre[4], pre[6] - pre[5], pre[7] - pre[6], pre[8] - pre[7] });
    }
    if (self.hwnd) |hw| resizeTrace("desk-pre", hw);
    prof.deskLap(.d_blades);
    self.pane_desk.paint(desk_dc, area.left, area.top, w, h, desk_cards[0..nd], desk_bands[0..nt], desk_style, self.desk_variant, lights[0..nl], self.busyHead(), bar, self.deskOpacity());
    if (self.hwnd) |hw| resizeTrace("desk-paint", hw);
    prof.deskLap(.d_compose);
    if (on_visual) self.syncDeskEdge(area);
    if (glow_layers) self.syncGlowLayers(slots[0..n], glow_cards[0..nc], bands[0..nt], style, bar) else {
        if (glow_capable) for (self.glow_layers) |g| {
            if (g.view == null) continue;
            log.info("focus glow at rest in the desk glows={d}", .{ng});
            break;
        };
        self.dropGlowLayers();
    }
    if (self.hwnd) |hw| resizeTrace("desk-glow", hw);
    prof.deskLap(.d_glow);
    if (stackTraceOn()) _ = w32.QueryPerformanceCounter(&Window.moved_band_stamps.glow);
    // On the compositor the visual already lies under every pane.
    if (hero_split == null and self.deskOpacity() == null and !on_visual) self.paintDeskUnderPanes(slots[0..n], area, name_rects[0..nn]);
    // The corners a drag's visual clip cut away show the pane's own surface
    // (T2933); the desk goes there too.
    if (!on_visual) self.paintDragCardCorners(area);
    if (self.hwnd) |hw| resizeTrace("desk-under", hw);
    if (stackTraceOn()) _ = w32.QueryPerformanceCounter(&Window.moved_band_stamps.under);
    self.syncGlassBackdrops(slots[0..n], area, glass, color_math.isLight(fill));
    if (stackTraceOn()) _ = w32.QueryPerformanceCounter(&Window.moved_band_stamps.glass);
    if (self.hwnd) |hw| resizeTrace("desk-glass", hw);
    if (self.sidebar) |sb| sb.deskPainted(self.pane_desk.desk_gen);
}

/// Count a desk paint in which a card the desk lays at its full share moved
/// or arrived (T2793) - `cards` before their shadows left for layers, so a
/// card trading its shadow for a strip's (share below 1) is not one - and
/// remember this paint's such cards for the next.
pub fn noteDeskFullCards(self: *Window, slots: []const PaneSlot, cards: []const pane_elevation.Card, whole: []const bool) void {
    var next: [MAX_DRAG_NODES]@TypeOf(self.desk_full_cards[0]) = undefined;
    var nn: usize = 0;
    var moved = false;
    for (slots, cards, whole) |sl, c, wh| {
        if (wh or c.shadow < 1 or nn >= next.len) continue;
        next[nn] = .{ .view = sl.view, .card = c };
        nn += 1;
        const was = for (self.desk_full_cards[0..self.desk_full_n]) |e| {
            if (e.view == sl.view) break e.card;
        } else null;
        if (was) |w| {
            if (w.left != c.left or w.top != c.top or w.right != c.right or w.bottom != c.bottom) moved = true;
        } else moved = true;
    }
    if (moved) self.desk_full_moves +%= 1;
    @memcpy(self.desk_full_cards[0..nn], next[0..nn]);
    self.desk_full_n = nn;
}

/// Whether this paint's desk goes to the chrome host's visual (T2509),
/// placed at `area` and clipped below the caption the way the GDI blit is.
/// `eligible` is the caller's half: no GDI painter over the desk this paint.
/// A window that stops qualifying takes the desk back to GDI, whole.
pub fn deskOnVisual(self: *Window, area: w32.RECT, eligible: bool) bool {
    const host = if (self.chrome_host) |*h| h else return false;
    if (self.desk_printing) {
        // The visual will not hear about what this paint composes.
        if (host.deskLive()) self.pane_desk.forget();
        return false;
    }
    // The flat desk's picture is not the elevated one (T2545).
    if (self.flat_live) self.deskOffVisual();
    if (eligible and host.deskAvailable()) {
        const clip: chrome_comp.Rect = .{
            .left = area.left,
            .top = @max(area.top, self.chromeHeight()),
            .right = area.right,
            .bottom = area.bottom,
        };
        if (host.deskPlace(area.left, area.top, clip)) |_| return true else |_| self.deskVisualFailed();
    }
    self.deskOffVisual();
    return false;
}

/// The desk back on GDI: the visual goes, and the next paint composes and
/// blits the whole picture into a window that never kept it.
pub fn deskOffVisual(self: *Window) void {
    self.flat_live = false;
    const host = if (self.chrome_host) |*h| h else return;
    if (!host.deskLive()) return;
    const had_cap = host.capLive();
    host.deskHide();
    self.pane_desk.forget();
    // The lights' layer went with the desk (T2626): their next frame draws
    // them into the GDI desk again.
    _ = self.pane_desk.setLightsApart(false);
    self.desk_overlay.reset();
    self.over_desk = false;
    self.desk_cleared = null;
    self.desk_backstop = null;
    desk_edge_backstop.hide(&self.desk_edge, host);
    const area = self.deskRect();
    if (self.hwnd) |hw| {
        _ = w32.InvalidateRect(hw, &area, 0);
        // The caption band went with it, and the window's own band was never
        // painted while it was up. A paint already under way blits it whole
        // (`captionBandFinish`); one that comes later only reaches its clip.
        if (had_cap) {
            const band: w32.RECT = .{ .left = 0, .top = 0, .right = area.right, .bottom = self.chromeHeight() };
            _ = w32.InvalidateRect(hw, &band, 0);
        }
    }
}

/// A translucent window's own pixels under its desk visual, made fully
/// transparent (T2541). The visual's desk is premultiplied and composes over
/// them, so whatever they still held - the GDI desk it replaced, a strip a
/// resize uncovered - would show through it at 1 - opacity. A new area, or
/// the visual's first paint, clears the whole of it through its own DC; any
/// other paint that is not blitting only what changed clears its own clip.
/// The caption band is not the desk's and is left as it is.
pub fn clearUnderDesk(self: *Window, area: w32.RECT) void {
    const hwnd = self.hwnd orelse return;
    const r: w32.RECT = .{ .left = area.left, .top = @max(area.top, self.chromeHeight()), .right = area.right, .bottom = area.bottom };
    if (r.right <= r.left or r.bottom <= r.top) return;
    if (self.deskOpacity() == null) return self.backstopUnderDesk(hwnd, r);
    const brush = w32.GetStockObject(w32.BLACK_BRUSH) orelse return;
    const whole = if (self.desk_cleared) |c| !std.meta.eql(c, r) else true;
    if (whole) {
        const dc = w32.GetDCEx(hwnd, null, w32.DCX_CACHE | w32.DCX_CLIPSIBLINGS | w32.DCX_CLIPCHILDREN) orelse return;
        defer _ = w32.ReleaseDC(hwnd, dc);
        // GDI writes a zero alpha byte: black at zero is premultiplied clear.
        _ = w32.FillRect(dc, &r, @ptrCast(brush));
        if (self.desk_cleared == null) log.info("chrome desk visual over a translucent window: cleared {d}x{d} under it", .{ r.right - r.left, r.bottom - r.top });
        self.desk_cleared = r;
        return;
    }
    if (self.pane_desk.blit_changed_only) return;
    const dc = self.desk_hdc orelse return;
    _ = w32.FillRect(dc, &r, @ptrCast(brush));
}

/// An opaque window's own pixels under its desk visual, given the terminal
/// background where they were never painted (T2831) - the colour a window
/// with no redirection surface gets from its backstop visual. The window
/// erases nothing and its desk paint uploads to the visual, so what a window
/// grows into held DWM's default white, and every hole in the visual tree
/// showed it: a card's edge column, the room a stack glide opens between its
/// cards. Only the newly grown bands are filled (`deskBackstopFill`), so a
/// paint that changed no size fills nothing.
///
/// The fill reaches under a pane child only when that pane is on the tree
/// (`Surface.tree_visual`): its pixels are its visual, so its window's share
/// of this surface never holds a frame - and that share is where the film's
/// white was (a card's edge column, and what a gliding card's visual leaves
/// behind while its window stays put). Every other child - a pane presenting
/// into its window, a viewer, the sidebar - is clipped out, so a frame it
/// already drew is never painted over (the T1031 rule).
pub fn backstopUnderDesk(self: *Window, hwnd: w32.HWND, r: w32.RECT) void {
    // With no redirection surface there are no such pixels: the backstop
    // visual is the floor.
    if (self.noredir) return;
    // The film's negative control (comp-glide-hold-onscreen.ps1 -NoBackstop,
    // debug builds): the surface stays as DWM grew it.
    if (desk_nobackstop_state == null) desk_nobackstop_state = chrome_comp.debugKnob("GHOZTTY_DESK_NOBACKSTOP");
    if (desk_nobackstop_state.?) return;
    const now: resize_paint.DeskRect = .{ .left = r.left, .top = r.top, .right = r.right, .bottom = r.bottom };
    const fill = resize_paint.deskBackstopFill(self.desk_backstop, now);
    self.desk_backstop = now;
    if (fill.len == 0) return;
    const brush = self.app.bg_brush orelse return;
    const dc = w32.GetDCEx(hwnd, null, w32.DCX_CACHE | w32.DCX_CLIPSIBLINGS) orelse return;
    defer _ = w32.ReleaseDC(hwnd, dc);
    var child = w32.GetWindow(hwnd, w32.GW_CHILD);
    while (child) |c| : (child = w32.GetWindow(c, w32.GW_HWNDNEXT)) {
        if (w32.IsWindowVisible(c) == 0 or self.isTreePaneWindow(c)) continue;
        var wr: w32.RECT = undefined;
        if (w32.GetWindowRect(c, &wr) == 0) continue;
        var pts = [2]w32.POINT{ .{ .x = wr.left, .y = wr.top }, .{ .x = wr.right, .y = wr.bottom } };
        _ = w32.MapWindowPoints(null, hwnd, &pts, 2);
        _ = w32.ExcludeClipRect(dc, pts[0].x, pts[0].y, pts[1].x, pts[1].y);
    }
    for (fill.rects[0..fill.len]) |b| {
        const rc: w32.RECT = .{ .left = b.left, .top = b.top, .right = b.right, .bottom = b.bottom };
        _ = w32.FillRect(dc, &rc, brush);
    }
    log.debug("desk backstop under the visual: {d} band(s), desk {d}x{d}", .{ fill.len, r.right - r.left, r.bottom - r.top });
}

var desk_nobackstop_state: ?bool = null;

/// The desk's right-edge colours over a no-redirection window's backstop
/// (T4511): a frame in which DWM shows the grown window with the scene at its
/// old width then shows desk in the strip, not a band of the terminal
/// background. `area` is the desk area this paint put on the visual.
pub fn syncDeskEdge(self: *Window, area: w32.RECT) void {
    const host = if (self.chrome_host) |*h| h else return;
    if (!self.noredir) return;
    const d = self.pane_desk.cached() orelse return desk_edge_backstop.hide(&self.desk_edge, host);
    const aw = @min(area.right - area.left, d.w);
    const ah = @min(area.bottom - area.top, d.h);
    if (aw <= 0 or ah <= 0) return desk_edge_backstop.hide(&self.desk_edge, host);
    desk_edge_backstop.sync(&self.desk_edge, host, d.pixels, @intCast(d.w), @intCast(aw - 1), area.top, ah);
}

/// Whether `h` is the window of a pane whose pixels are a visual of this
/// window's tree (T2831), in any tab.
pub fn isTreePaneWindow(self: *Window, h: w32.HWND) bool {
    for (0..self.tab_count) |tab| {
        var it = self.tab_trees[tab].iterator();
        while (it.next()) |entry| {
            const sf = entry.view.surface() orelse continue;
            if (sf.hwnd == h) return sf.tree_visual != null;
        }
    }
    return false;
}

/// The flat style's window-owned pixels, in paint order (T2545): the
/// gutters, their lines and bar, the pane headers (T4427), then the strips of
/// tucked panes over them - the order the paint cycle lays them in.
pub fn paintFlatBands(self: *Window, hdc: w32.HDC) void {
    self.paintDividers(hdc);
    self.paintRearrangeHeaders(hdc);
    self.paintStackStrips(hdc);
}

/// Whether the flat style's pixels can ride the desk visual (T2545). Not under
/// a hero tab's carousel (GDI) or on a translucent window (alpha-resolved as
/// one). The pane headers ride it with the bands (T4427): the flat desk mirrors
/// the window's own pixels, and with no redirection surface the visual is the
/// only place a header, or the caption band beside it, can be seen at all.
pub fn flatEligible(self: *Window) bool {
    if (self.tab_count == 0 or self.deskOpacity() != null) return false;
    if (chrome_comp.flatHeadersGdi() and self.rearrangeHeadersBox() != null) return false;
    return !self.tab_hero_active[self.active_tab];
}

/// Run a flat painter over the flat desk (T2545) instead of the window, and
/// send what it changed to the desk visual; false when the window paints
/// it as it always has. `ref`'s clip is the painter's: its clip region when
/// it has one (the vacated-gutter clear's exclusions), else its clip box.
/// Only `bands` - the band paint itself - may put the flat desk on the
/// compositor; the clears in between just follow it there.
pub fn flatPass(self: *Window, ref: w32.HDC, comptime painter: fn (*Window, w32.HDC) void, bands: bool) bool {
    const host = if (self.chrome_host) |*h| h else return false;
    prof.flatMark();
    // The caller's DC wants the pixels; the visual is left as it is.
    if (self.desk_printing or self.paneStyle() == .elevated) return false;
    if (!bands and !self.flat_live) return false;
    if (!self.flatEligible() or !host.deskAvailable()) {
        if (self.flat_live) self.deskOffVisual();
        return false;
    }
    const area = self.deskRect();
    const w = area.right - area.left;
    const h = area.bottom - area.top;
    if (w <= 0 or h <= 0) return false;
    // Taking the visual over from the elevated desk: its picture goes first.
    if (!self.flat_live and host.deskLive()) self.deskOffVisual();
    const fd = &self.flat_desk;
    if (!self.flat_live or !host.deskLive()) fd.valid = false;
    prof.flatLap(.f_head);
    const dc = fd.ensure(ref, area.left, area.top, w, h) orelse {
        if (self.flat_live) self.deskOffVisual();
        return false;
    };
    prof.flatLap(.f_ensure);
    const clip: chrome_comp.Rect = .{ .left = area.left, .top = @max(area.top, self.chromeHeight()), .right = area.right, .bottom = area.bottom };
    host.deskPlace(area.left, area.top, clip) catch {
        self.deskVisualFailed();
        return false;
    };
    host.deskPremultiplied(false);
    if (!self.flat_live) log.info("chrome flat desk on the desk visual: {d}x{d}", .{ w, h });
    self.flat_live = true;
    prof.flatLap(.f_place);
    if (!fd.valid) {
        // New, moved, or back from GDI: every pixel of it, from scratch.
        const saved = w32.SaveDC(dc);
        _ = w32.SetViewportOrgEx(dc, -area.left, -area.top, null);
        const bg = self.app.config.background;
        if (w32.CreateSolidBrush(w32.RGB(bg.r, bg.g, bg.b))) |brush| {
            _ = w32.FillRect(dc, &area, brush);
            _ = w32.DeleteObject(brush);
        }
        self.paintFlatBands(dc);
        if (saved != 0) _ = w32.RestoreDC(dc, saved);
        _ = w32.GdiFlush();
        prof.flatLap(.f_whole);
        host.deskUpload(fd.mirror.px, w, h, null) catch {
            self.deskVisualFailed();
            return false;
        };
        fd.synced();
        fd.valid = true;
        prof.flatLap(.f_upload);
        if (bands) return true;
    }
    var box: w32.RECT = undefined;
    if (self.clipBox(ref, &box) == 0) return true;
    if (box.right <= box.left or box.bottom <= box.top) return true;
    {
        const saved = w32.SaveDC(dc);
        defer if (saved != 0) {
            _ = w32.RestoreDC(dc, saved);
        };
        // The clip in the mirror's device pixels, then the painters in client
        // coordinates, as they draw into the window.
        if (w32.CreateRectRgn(0, 0, 0, 0)) |rgn| {
            defer _ = w32.DeleteObject(rgn);
            if (w32.GetClipRgn(ref, rgn) == 1) {
                _ = w32.OffsetRgn(rgn, -area.left, -area.top);
                _ = w32.SelectClipRgn(dc, rgn);
            } else _ = w32.IntersectClipRect(dc, box.left - area.left, box.top - area.top, box.right - area.left, box.bottom - area.top);
        }
        _ = w32.SetViewportOrgEx(dc, -area.left, -area.top, null);
        painter(self, dc);
    }
    _ = w32.GdiFlush();
    prof.flatLap(.f_clip);
    defer prof.flatLap(.f_diff);
    var buf: [64]chrome_comp.Rect = undefined;
    const rs = fd.changed(.{ .left = box.left - area.left, .top = box.top - area.top, .right = box.right - area.left, .bottom = box.bottom - area.top }, &buf);
    if (rs.len == 0 or host.flat_freeze) return true;
    const full = host.desk_full;
    host.deskUpload(fd.mirror.px, w, h, rs) catch {
        self.deskVisualFailed();
        return true;
    };
    // A new surface took the whole mirror, whatever `rs` said.
    if (host.desk_full != full) fd.synced();
    return true;
}

/// A step of the desk visual failed: say which, and leave this host's desk
/// on GDI rather than retrying on every paint.
pub fn deskVisualFailed(self: *Window) void {
    const host = if (self.chrome_host) |*h| h else return;
    const f = chrome_comp.Host.lastFailure();
    log.warn("chrome desk visual failed at {s}: hr=0x{x:0>8}; desk stays GDI", .{ f.stage, chrome_comp.hex(f.hr) });
    host.desk_failed = true;
    self.deskOffVisual();
}

/// The desk's `PaneDesk.Sink` hook: what changed, into the visual. Where it
/// lands, the overlay clears (T2544), as the GDI blit covers the painters.
pub fn deskSinkUpload(ctx: *anyopaque, px: []const u32, w: i32, h: i32, rects: ?[]const busy_light.Rect) void {
    deskSinkSend(@ptrCast(@alignCast(ctx)), px, w, h, rects, true);
}

/// A busy light's frame (T1899): into the visual, and the overlay stays.
/// Its GDI blit lays the rings over a header until the next paint draws the
/// header again, which is a flash rather than a picture.
pub fn deskSinkUploadLight(ctx: *anyopaque, px: []const u32, w: i32, h: i32, rects: ?[]const busy_light.Rect) void {
    deskSinkSend(@ptrCast(@alignCast(ctx)), px, w, h, rects, false);
}

/// Whether the busy lights go up as their own layer over the focus glow's
/// (T2626): while the glow is on the compositor, on an opaque window - a
/// translucent one's desk is `out`, re-premultiplied over the desk, and its
/// rings stay in it - and while no step of that layer has failed here.
pub fn syncLightsApart(self: *Window, glow_layers: bool) void {
    const host = if (self.chrome_host) |*h| h else {
        _ = self.pane_desk.setLightsApart(false);
        return;
    };
    const on = glow_layers and self.deskOpacity() == null and host.lightsAvailable();
    if (self.pane_desk.setLightsApart(on)) {
        log.debug("busy lights {s}", .{if (on) "on their own layer" else "in the desk"});
        if (!on) host.lightsHide();
    }
}

/// The desk's `PaneDesk.Sink.lights` hook (T2626): the rings' layer, or what
/// changed of it, into its visual; `w` = 0 takes it down. The overlay stays,
/// as for a light frame into the desk.
pub fn lightsSinkUpload(ctx: *anyopaque, px: []const u32, w: i32, h: i32, rects: ?[]const busy_light.Rect) void {
    const self: *Window = @ptrCast(@alignCast(ctx));
    const host = if (self.chrome_host) |*hh| hh else return;
    if (w == 0) return host.lightsHide();
    var buf: [64]chrome_comp.Rect = undefined;
    const rs: ?[]const chrome_comp.Rect = if (rects) |rr| blk: {
        if (rr.len > buf.len) break :blk null;
        for (rr, buf[0..rr.len]) |r, *o| o.* = .{ .left = r.left, .top = r.top, .right = r.right, .bottom = r.bottom };
        break :blk buf[0..rr.len];
    } else null;
    host.lightsUpload(px, w, h, rs) catch {
        // The rings go back into the desk at the next paint.
        const f = chrome_comp.Host.lastFailure();
        log.warn("busy lights layer failed at {s}: hr=0x{x:0>8}; the rings stay in the desk", .{ f.stage, chrome_comp.hex(f.hr) });
        host.lights_failed = true;
        host.lightsHide();
        if (self.hwnd) |hwnd| _ = w32.InvalidateRect(hwnd, null, 0);
    };
}

pub fn deskSinkSend(self: *Window, px: []const u32, w: i32, h: i32, rects: ?[]const busy_light.Rect, erase: bool) void {
    const host = if (self.chrome_host) |*hh| hh else return;
    var buf: [64]chrome_comp.Rect = undefined;
    const rs: ?[]const chrome_comp.Rect = if (rects) |rr| blk: {
        if (rr.len > buf.len) break :blk null;
        for (rr, buf[0..rr.len]) |r, *o| o.* = .{ .left = r.left, .top = r.top, .right = r.right, .bottom = r.bottom };
        break :blk buf[0..rr.len];
    } else null;
    const full = host.desk_full;
    const traced = stackTraceOn();
    if (traced) {
        Window.sink_stamps = .{};
        chrome_comp.draw_stamps = .{ .on = true };
        _ = w32.QueryPerformanceCounter(&Window.sink_stamps.in);
    }
    // A translucent window's desk is `out`, premultiplied (T2541).
    host.deskPremultiplied(self.deskOpacity() != null);
    host.deskUpload(px, w, h, rs) catch return self.deskVisualFailed();
    if (traced) {
        _ = w32.QueryPerformanceCounter(&Window.sink_stamps.up);
        const ds = chrome_comp.draw_stamps;
        Window.sink_stamps.begin = ds.begin;
        Window.sink_stamps.update = ds.update;
        Window.sink_stamps.end = ds.end;
        Window.sink_stamps.draws = ds.n;
        chrome_comp.draw_stamps = .{};
    }
    // A new surface took the whole buffer, whatever `rs` said.
    const sent = if (host.desk_full != full) null else rs;
    if (traced) {
        if (sent) |ss| {
            Window.sink_stamps.rects = @intCast(ss.len);
            for (ss) |r| Window.sink_stamps.px += @as(i64, r.right - r.left) * (r.bottom - r.top);
        } else {
            Window.sink_stamps.rects = -1;
            Window.sink_stamps.px = @as(i64, w) * h;
        }
    }
    // With nothing painting over the desk the overlay is clear and hidden
    // (`overlayPrepare`), so nobody reads its mirror of the desk (T2843):
    // copying every upload into it was ~0.1 ms of each glide tick. It is
    // marked stale instead, and `overlayPrepare` sends the whole desk again
    // when a painter comes back.
    if (!self.over_desk and !overlayMirrorAlways()) {
        self.desk_overlay.deskSkipped();
    } else {
        self.desk_overlay.deskUploaded(px, w, h, sent, erase, self.overlay_keep[0..self.overlay_keep_n]) catch self.overlayFailed();
    }
    if (traced) _ = w32.QueryPerformanceCounter(&Window.sink_stamps.mirror);
}

var overlay_mirror_always_state: ?bool = null;

/// `GHOZTTY_OVERLAY_MIRROR_ALWAYS=1`: the overlay mirrors every desk upload
/// whether or not anything paints over the desk, as before T2843 - the A/B
/// control arm.
pub fn overlayMirrorAlways() bool {
    if (overlay_mirror_always_state == null)
        overlay_mirror_always_state = std.process.hasNonEmptyEnvVarConstant("GHOZTTY_OVERLAY_MIRROR_ALWAYS");
    return overlay_mirror_always_state.?;
}

/// Whether this window's host can carry the overlay (T2544).
pub fn overlayAvailable(self: *const Window) bool {
    const host = if (self.chrome_host) |*h| h else return false;
    return !host.ovl_failed;
}

/// Before the desk's upload (T2544): where it sits, what its blit leaves
/// alone, and - with nothing painting over it any more - no overlay. A
/// paint that is not blitting only what changed covers the whole of `hdc`'s
/// clip with the desk on the GDI path, so the overlay clears there too: a
/// painter that lays no fill (a glass header's title) must draw over the
/// desk, not over its own last picture.
pub fn overlayPrepare(self: *Window, hdc: w32.HDC, area: w32.RECT, hero_split: ?hero_math.Split, over: bool) void {
    const host = &self.chrome_host.?;
    if (!over) {
        if (host.ovlLive()) host.ovlHide();
        self.desk_overlay.clear();
        self.overlay_keep_n = 0;
        return;
    }
    if (self.overlay_origin[0] != area.left or self.overlay_origin[1] != area.top) {
        // Moved under its pixels: start the overlay over.
        self.overlay_origin = .{ area.left, area.top };
        self.desk_overlay.reset();
    }
    // The mirror lapsed while nothing painted over the desk (T2843): this
    // paint composes and sends the whole desk, so the painters after it
    // blend against what the visual holds. A paint that reused the last
    // picture could send nothing at all.
    if (self.desk_overlay.stale) self.pane_desk.forget();
    var keep: [2]chrome_comp.Rect = undefined;
    var n: usize = 0;
    if (hero_split) |sp| {
        keep[n] = .{ .left = sp.divider.left - area.left, .top = sp.carousel.top - area.top, .right = sp.carousel.right - area.left, .bottom = sp.carousel.bottom - area.top };
        n += 1;
        if (self.heroSlidePainted()) {
            keep[n] = .{ .left = sp.hero.left - area.left, .top = sp.hero.top - area.top, .right = sp.hero.right - area.left, .bottom = sp.hero.bottom - area.top };
            n += 1;
        }
    }
    // What was kept and is not now (a slide that ended, a carousel that
    // moved) is the desk's again, which the GDI blit would have laid there.
    for (self.overlay_keep[0..self.overlay_keep_n]) |old| {
        for (keep[0..n]) |k| {
            if (std.meta.eql(k, old)) break;
        } else self.desk_overlay.erase(old, keep[0..n]);
    }
    self.overlay_keep = keep;
    self.overlay_keep_n = n;
    if (!self.pane_desk.blit_changed_only) {
        var box: w32.RECT = undefined;
        if (self.clipBox(hdc, &box) != 0) self.desk_overlay.erase(.{
            .left = box.left - area.left,
            .top = box.top - area.top,
            .right = box.right - area.left,
            .bottom = box.bottom - area.top,
        }, keep[0..n]);
    }
}

/// The overlay failed (T2544): say where, and put this host's desk back on
/// GDI while anything paints over it, where the painters reach the window.
pub fn overlayFailed(self: *Window) void {
    const host = if (self.chrome_host) |*h| h else return;
    const f = chrome_comp.Host.lastFailure();
    log.warn("chrome overlay visual failed at {s}: hr=0x{x:0>8}; desk stays GDI under painters", .{ f.stage, chrome_comp.hex(f.hr) });
    host.ovl_failed = true;
    host.ovlHide();
    self.desk_overlay.clear();
    if (self.over_desk) self.deskOffVisual();
}

/// Whether the painters over the desk paint its overlay this pass.
pub fn overlayRoute(self: *const Window) bool {
    const host = if (self.chrome_host) |*h| h else return false;
    return self.over_desk and !self.desk_printing and host.deskLive() and !host.ovl_failed and self.paneStyle() == .elevated;
}

/// Run `painter` over the desk's overlay (T2544): into a copy of what is on
/// screen over `clip` (client pixels) and everything a desk upload erased
/// since the last pass, then what it left different from the desk goes up.
/// A new overlay paints whole. `clip_bounds_painter` says `clip` holds every
/// pixel `painter` lays down, so the painting stays inside it and the rest of
/// what was erased is only uploaded (T4388, `chrome_comp.overlayPassRects`).
pub fn overlayPass(self: *Window, ref: w32.HDC, clip: ?chrome_comp.Rect, clip_bounds_painter: bool, comptime painter: fn (*Window, w32.HDC) void) void {
    const host = &self.chrome_host.?;
    const o = &self.desk_overlay;
    if (o.w <= 0 or o.h <= 0) return;
    const ox = self.overlay_origin[0];
    const oy = self.overlay_origin[1];
    const local: ?chrome_comp.Rect = if (clip) |c| .{ .left = c.left - ox, .top = c.top - oy, .right = c.right - ox, .bottom = c.bottom - oy } else null;
    const rects = chrome_comp.overlayPassRects(o.dirty, local, clip_bounds_painter, host.ovlLive(), o.w, o.h) orelse return;
    // Nothing of the painters' on the overlay: only the erased desk goes up.
    const r = rects.paint orelse {
        const dirty = o.takeDirty();
        host.ovlUpload(o.px.items, o.w, o.h, dirty) catch self.overlayFailed();
        return;
    };
    const dc = self.overlay_scratch.ensure(ref, o.w, o.h) orelse return self.overlayFailed();
    o.prefill(self.overlay_scratch.px, r);
    {
        const saved = w32.SaveDC(dc);
        defer _ = w32.RestoreDC(dc, saved);
        // The painters draw in client coordinates.
        _ = w32.SetViewportOrgEx(dc, -ox, -oy, null);
        _ = w32.IntersectClipRect(dc, r.left + ox, r.top + oy, r.right + ox, r.bottom + oy);
        painter(self, dc);
    }
    _ = w32.GdiFlush();
    if (overlayCheckOn()) self.overlayCheck(ref, r, painter);
    o.merge(self.overlay_scratch.px, r);
    const dirty = o.takeDirty();
    host.ovlUpload(o.px.items, o.w, o.h, if (host.ovlLive()) dirty else null) catch self.overlayFailed();
}

var overlay_check_state: ?bool = null;

/// `GHOZTTY_TEST_OVERLAY_CHECK=1` (T4384): every overlay pass is checked
/// against the same painters over the bare desk.
pub fn overlayCheckOn() bool {
    if (overlay_check_state == null)
        overlay_check_state = std.process.hasNonEmptyEnvVarConstant("GHOZTTY_TEST_OVERLAY_CHECK");
    return overlay_check_state.?;
}

/// The overlay oracle (T4384): paint `r` again over nothing but the desk and
/// count the pixels the real pass left different. The real pass paints over
/// what is on screen, so a difference is ink an earlier pass left that this
/// one did not lay - a header's old title under its new one, the smear of a
/// blade glide - or text drawn over its own copy. Logged as
/// `overlay check stale=<n>`, with the bounding box of the difference.
pub fn overlayCheck(self: *Window, ref: w32.HDC, r: chrome_comp.Rect, comptime painter: fn (*Window, w32.HDC) void) void {
    const o = &self.desk_overlay;
    const dc = self.overlay_check_scratch.ensure(ref, o.w, o.h) orelse return;
    const fresh = self.overlay_check_scratch.px;
    const real = self.overlay_scratch.px;
    const cw: usize = @intCast(o.w);
    var y = r.top;
    while (y < r.bottom) : (y += 1) {
        const a = @as(usize, @intCast(y)) * cw + @as(usize, @intCast(r.left));
        const b = a + @as(usize, @intCast(r.right - r.left));
        @memcpy(fresh[a..b], o.desk.items[a..b]);
    }
    {
        const saved = w32.SaveDC(dc);
        defer _ = w32.RestoreDC(dc, saved);
        const ox = self.overlay_origin[0];
        const oy = self.overlay_origin[1];
        _ = w32.SetViewportOrgEx(dc, -ox, -oy, null);
        _ = w32.IntersectClipRect(dc, r.left + ox, r.top + oy, r.right + ox, r.bottom + oy);
        painter(self, dc);
    }
    _ = w32.GdiFlush();
    var stale: usize = 0;
    var box: ?chrome_comp.Rect = null;
    y = r.top;
    while (y < r.bottom) : (y += 1) {
        const row = @as(usize, @intCast(y)) * cw;
        var x = r.left;
        while (x < r.right) : (x += 1) {
            const i = row + @as(usize, @intCast(x));
            if ((real[i] ^ fresh[i]) & 0x00FF_FFFF == 0) continue;
            stale += 1;
            box = chrome_comp.unite(box, .{ .left = x, .top = y, .right = x + 1, .bottom = y + 1 });
        }
    }
    if (box) |bx| {
        log.info("overlay check stale={d} box={d},{d} {d}x{d} pass={d},{d} {d}x{d}", .{
            stale,          bx.left,           bx.top,  bx.right - bx.left, bx.bottom - bx.top,
            r.left,         r.top,             r.right - r.left, r.bottom - r.top,
        });
    } else log.info("overlay check stale=0 pass={d},{d} {d}x{d}", .{ r.left, r.top, r.right - r.left, r.bottom - r.top });
}

/// The paint cycle's painters over the desk: the headers, and a hero tab's
/// carousel and running slide.
pub fn paintOverDesk(self: *Window, hdc: w32.HDC) void {
    self.paintRearrangeHeaders(hdc);
    if (self.tab_count > 0 and self.tab_hero_active[self.active_tab]) {
        HeroCarousel.paint(self, hdc);
        if (self.heroSlidePainted()) HeroCarousel.paintSlide(self, hdc);
    }
}

/// Every rearrange header's band (client pixels), or null with none showing
/// - what a pass that repaints the headers outside the paint cycle reaches.
pub fn rearrangeHeadersBox(self: *Window) ?chrome_comp.Rect {
    if (self.headerStyle() == null or self.tab_count == 0) return null;
    if (self.tab_hero_active[self.active_tab]) {
        // Hero mode (T4542): the hero pane's header alone.
        const slot = self.heroPaneSlot() orelse return null;
        const l = self.rearrangeHeaderFor(slot.rect) orelse return null;
        return .{ .left = l.band.left, .top = l.band.top, .right = l.band.right, .bottom = l.band.bottom };
    }
    const tree = self.tab_trees[self.active_tab];
    var slots: [MAX_DRAG_NODES]PaneSlot = undefined;
    const n = if (tree.zoomed != null) blk: {
        slots[0] = .{ .view = undefined, .rect = self.gridRect() };
        break :blk @as(usize, 1);
    } else self.collectPaneSlots(&slots);
    var box: ?chrome_comp.Rect = null;
    for (slots[0..n]) |slot| {
        const l = self.rearrangeHeaderFor(slot.rect) orelse continue;
        box = chrome_comp.unite(box, .{ .left = l.band.left, .top = l.band.top, .right = l.band.right, .bottom = l.band.bottom });
    }
    return box;
}

/// Keep the desk in the window's own pixels under every layered pane (T2485
/// A2). A layered pane has a surface of its own (T2499/T2502), so the window
/// never painted under it (`WS_CLIPCHILDREN`); when a drag moved the pane,
/// the strip it left showed those never-painted pixels - pure black, a full
/// column for a frame - until the desk fill after the batch reached it. Laid
/// here, after every desk paint, that strip already holds the desk the moment
/// the move lands. Only layered panes: a plain child (a translucent window,
/// `GHOZTTY_PANE_LAYER=0`) presents into these same pixels, and every other
/// visible child is clipped out, as are the strips' names, which the desk's
/// cached picture does not hold.
pub fn paintDeskUnderPanes(self: *Window, slots: []const PaneSlot, area: w32.RECT, names: []const busy_light.Rect) void {
    const parent = self.hwnd orelse return;
    var rects: [MAX_DRAG_NODES]busy_light.Rect = undefined;
    var under: [MAX_DRAG_NODES]w32.HWND = undefined;
    var n: usize = 0;
    for (slots) |slot| {
        if (n >= rects.len) break;
        const h = slot.view.hwnd() orelse continue;
        if (w32.GetWindowLongW(h, w32.GWL_STYLE) & w32.WS_VISIBLE_STYLE == 0) continue;
        if (w32.GetWindowLongW(h, w32.GWL_EXSTYLE) & w32.WS_EX_LAYERED == 0) continue;
        const r = childClientRect(parent, h) orelse continue;
        rects[n] = .{ .left = r.left - area.left, .top = r.top - area.top, .right = r.right - area.left, .bottom = r.bottom - area.top };
        under[n] = h;
        n += 1;
    }
    if (n == 0) return;
    const dc = w32.GetDCEx(parent, null, w32.DCX_CACHE | w32.DCX_CLIPSIBLINGS) orelse return;
    defer _ = w32.ReleaseDC(parent, dc);
    var child = w32.GetWindow(parent, w32.GW_CHILD);
    while (child) |c| : (child = w32.GetWindow(c, w32.GW_HWNDNEXT)) {
        if (std.mem.indexOfScalar(w32.HWND, under[0..n], c) != null) continue;
        if (w32.IsWindowVisible(c) == 0) continue;
        const r = childClientRect(parent, c) orelse continue;
        _ = w32.ExcludeClipRect(dc, r.left, r.top, r.right, r.bottom);
    }
    for (names) |r| _ = w32.ExcludeClipRect(dc, r.left + area.left, r.top + area.top, r.right + area.left, r.bottom + area.top);
    self.pane_desk.blitUnder(dc, area.left, area.top, rects[0..n]);
    if (stackTraceOn()) stackTrace("stack trace desk under panes n={d}", .{n});
}

/// A glass pane's renderer draws the desk itself (T1833). A pane child is
/// its own GL window, so the parent's desk can never show through it: the
/// terminal is instead handed the slice of the gradient its child covers,
/// and paints `GLASS_TINT` of its background over that (the renderer's
/// background-image pipeline), the same mix the card's rim gets here.
///
/// Every terminal the grid shows is brought up to date; one that moved,
/// or whose desk changed, gets a new slice. Off-grid panes (other tabs,
/// stashed, zoomed away) keep theirs until they are placed again. With glass
/// off, every pane that holds a slice is told to drop it.
pub fn syncGlassBackdrops(self: *Window, slots: []const PaneSlot, area: w32.RECT, glass: bool, is_light: bool) void {
    const parent = self.hwnd orelse return;
    const fw = area.right - area.left;
    const fh = area.bottom - area.top;
    // The banner strips' glass follows the same desk (T1884); a variant or
    // a glass toggle reaches them here, a layout in `applyCardRegions`.
    const banner_glass = if (glass) self.bannerGlass() else null;
    // The desk the paint just blitted (T1907): a terminal's slice is cropped
    // out of it instead of evaluating the gradient again for every pane on
    // every divider-drag move. Cached, so this renders nothing.
    // With its quarter-size copy (T2947), which the slices are cropped from.
    const desk = if (glass) self.pane_desk.glassBackdrop(fw, fh, is_light, self.desk_variant) else null;
    for (0..self.tab_count) |tab| {
        var it = self.tab_trees[tab].iterator();
        while (it.next()) |entry| {
            // A viewer takes the same slice and paints the sheet itself
            // (T1885): its page goes see-through over it.
            const s = entry.view.surface();
            const vw = entry.view.viewer();
            if (s == null and vw == null) continue;
            const on_grid = glass and for (slots) |slot| {
                if (slot.view == entry.view) break true;
            } else false;
            // The sheet this pane wears (T2086): the banner strip over it
            // lays the same one, and the pane draws it itself. Focused or
            // not, it is the same sheet (T2281, Mac 9da9618f8).
            const sheet: pane_elevation.Sheet = .{};
            if (s) |sf| sf.setBannerGlass(if (banner_glass) |bg| blk: {
                var g = bg;
                g.sheet = sheet;
                break :blk g;
            } else null);
            if (!glass) {
                if (s) |sf| sf.glass_fill = null;
                if (entry.view.glass_backdrop_key != 0) {
                    if (s) |sf| {
                        if (sf.setPaneBackdrop(null, null)) entry.view.glass_backdrop_key = 0;
                    } else {
                        vw.?.setGlassBackdrop(null);
                        vw.?.glass_desk = null;
                        entry.view.glass_backdrop_key = 0;
                    }
                }
                continue;
            }
            if (!on_grid) continue;
            const h = (if (s) |sf| sf.hwnd else vw.?.hwnd) orelse continue;
            var wr: w32.RECT = undefined;
            // A pane child has no frame: its window rect is its client area.
            if (w32.GetWindowRect(h, &wr) == 0) continue;
            var pts = [2]w32.POINT{ .{ .x = wr.left, .y = wr.top }, .{ .x = wr.right, .y = wr.bottom } };
            _ = w32.ScreenToClient(parent, &pts[0]);
            _ = w32.ScreenToClient(parent, &pts[1]);
            const r: [4]i32 = .{
                pts[0].x - area.left, pts[0].y - area.top,
                pts[1].x - area.left, pts[1].y - area.top,
            };
            if (r[2] <= r[0] or r[3] <= r[1]) continue;
            const words = [_]u64{
                @bitCast(@as(i64, r[0])),                 @bitCast(@as(i64, r[1])),
                @bitCast(@as(i64, r[2])),                 @bitCast(@as(i64, r[3])),
                @bitCast(@as(i64, fw)),                   @bitCast(@as(i64, fh)),
                if (self.desk_variant) |v| v.seed else 0, @intFromBool(is_light),
                @as(u32, @bitCast(sheet.t)),              @as(u32, @bitCast(sheet.fade)),
                // The desk the slice is cropped from (T2712): a drag's canvas
                // is laid out for its own size, so the window-sized desk the
                // drag's end paints is a new slice at the same rect.
                if (desk) |d| @as(u64, @as(u32, @bitCast(d.w))) << 32 | @as(u32, @bitCast(d.h)) else 0,
            };
            const spec: Surface.GlassBackdrop = .{
                .rect = r,
                .full_w = fw,
                .full_h = fh,
                .palette = desk_palette.Palette.forWindow(self.desk_variant, is_light),
                .sheet = sheet,
            };
            // The pane's own background fills lay the same sheet (T4366).
            // Before the key check: the area's origin is not in the key, and
            // a pane whose renderer is not up yet still erases.
            if (s) |sf| sf.glass_fill = .{ .spec = spec, .area_origin = .{ area.left, area.top } };
            const key = std.hash.Wyhash.hash(0x1833, std.mem.sliceAsBytes(&words)) | 1;
            if (entry.view.glass_backdrop_key == key) continue;
            var t0: i64 = 0;
            if (stackTraceOn()) _ = w32.QueryPerformanceCounter(&t0);
            if (s) |sf| {
                // A terminal still starting up has no renderer to tell; its
                // key stays stale so the next paint tries again.
                if (!sf.setPaneBackdrop(spec, desk)) continue;
            } else {
                // The desk it reads its sheet out of at paint (T1923).
                vw.?.glass_desk = &self.pane_desk;
                vw.?.setGlassBackdrop(spec);
            }
            entry.view.glass_backdrop_key = key;
            if (stackTraceOn()) {
                // T2947: what each slice cost to send, terminals and viewers apart.
                var t1: i64 = 0;
                _ = w32.QueryPerformanceCounter(&t1);
                if (s != null) {
                    Window.glass_send_stats.terms += 1;
                    Window.glass_send_stats.term_ticks += t1 - t0;
                } else {
                    Window.glass_send_stats.viewers += 1;
                    Window.glass_send_stats.viewer_ticks += t1 - t0;
                }
            }
        }
    }
}

/// Where a glass pane's banner strip finds the desk it lies on (T1884), or
/// null when the panes are not glass.
pub fn bannerGlass(self: *Window) ?BannerOverlay.GlassDesk {
    if (!self.paneGlass()) return null;
    const parent = self.hwnd orelse return null;
    const area = self.deskRect();
    if (area.right <= area.left or area.bottom <= area.top) return null;
    const bg = self.app.config.background;
    return .{
        .parent = parent,
        .left = area.left,
        .top = area.top,
        .full_w = area.right - area.left,
        .full_h = area.bottom - area.top,
        .palette = desk_palette.Palette.forWindow(self.desk_variant, color_math.isLight(.{ .r = bg.r, .g = bg.g, .b = bg.b })),
    };
}

const testing = std.testing;

test "T3482: the overlay mirror and overlay check switches answer from their cached state" {
    const mirror_saved = overlay_mirror_always_state;
    const check_saved = overlay_check_state;
    defer {
        overlay_mirror_always_state = mirror_saved;
        overlay_check_state = check_saved;
    }
    overlay_mirror_always_state = false;
    overlay_check_state = true;
    try testing.expect(!overlayMirrorAlways());
    try testing.expect(overlayCheckOn());
    overlay_mirror_always_state = true;
    overlay_check_state = false;
    try testing.expect(overlayMirrorAlways());
    try testing.expect(!overlayCheckOn());
}
