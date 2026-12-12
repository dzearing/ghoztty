//! Owner-painted hero-mode carousel column (T58 design; T59a static
//! pass, T59b interactions/motion).
//!
//! The carousel lives in the parent Window's client area — there are NO
//! child HWNDs per tile. Tiles show snapshot DIBs, which EVERY leaf kind
//! produces (T397): a terminal from its renderer thread's GL readback
//! (`Surface.heroSnap*`), a viewer from `ICoreWebView2::CapturePreview`
//! (`ViewerPane.heroSnap*`). The carousel asks `PaneView.heroSnapshot()` and
//! never branches on kind. This module is geometry + GDI painting +
//! hit-testing only; all state lives on Window (per-tab hero arrays +
//! transient hover/drag/animation) and on the leaf (DIB cache).
//! Pure math is in hero_math.zig.
const std = @import("std");

const Window = @import("Window.zig");
const PaneView = @import("PaneView.zig");
const w32 = @import("win32.zig");
const hero_math = @import("hero_math.zig");
const chrome_theme = @import("chrome_theme.zig");
const panel_theme = @import("panel_theme.zig");
const color_math = @import("color_math.zig");
const split_geometry = @import("split_geometry.zig");
const system_colors = @import("system_colors.zig");
const hero_tile_card = @import("hero_tile_card.zig");
const pane_stash = @import("pane_stash.zig");

const log = std.log.scoped(.win32);

/// The band's own backdrop: the window background darkened ~30% toward black
/// (Mac: black @ 0.3 alpha over the window background). Derived once here
/// because it is BOTH what the band is filled with and the surface the accent
/// below has to read against — two call sites deriving it separately is how
/// the strip's `background + 20` ended up in two files.
fn bandBackdrop(win: *Window) color_math.Rgb {
    const bg = win.app.config.background;
    return .{
        .r = @intCast((@as(u16, bg.r) * 7) / 10),
        .g = @intCast((@as(u16, bg.g) * 7) / 10),
        .b = @intCast((@as(u16, bg.b) * 7) / 10),
    };
}

/// The carousel's two accent states (T305). They used to be the literals
/// `RGB(106,106,255)` and `RGB(139,92,246)` — a blue and a purple that were
/// neither the user's accent nor each other, ported as raw numbers off Mac's
/// `Color(0.416,0.416,1.0)` / `Color(0.545,0.361,0.965)`.
///
///   - `on`   — selected, and the hovered/dragged divider: the accent itself,
///              floored to 3:1 against the band so a dark accent still reads.
///   - `soft` — a hovered tile: the same accent stepped toward the band, so
///              hover reads as "this could become the selection" instead of as
///              an unrelated second hue.
const BandAccent = struct { on: color_math.Rgb, soft: color_math.Rgb };

fn bandAccent(win: *Window) BandAccent {
    const back = bandBackdrop(win);
    const on = chrome_theme.accentOn(back, system_colors.accentCached());
    // Toward the band, then floored again: a hover that stepped back so far it
    // stopped reading against the backdrop would be a hover nobody sees, which
    // is the failure the 3:1 floor exists for.
    return .{ .on = on, .soft = chrome_theme.accentOn(back, color_math.mix(on, back, 0.35)) };
}

/// Everything needed to place carousel tiles for the active tab.
pub const Geometry = struct {
    split: hero_math.Split,
    layout: hero_math.TileLayout,
    top0: i32,
    count: usize,
    selected: usize,
};

fn toHm(rect: w32.RECT) hero_math.Rect {
    return .{ .left = rect.left, .top = rect.top, .right = rect.right, .bottom = rect.bottom };
}

fn toW32(rect: hero_math.Rect) w32.RECT {
    return .{ .left = rect.left, .top = rect.top, .right = rect.right, .bottom = rect.bottom };
}

/// The hero/divider/carousel split of a content rect for the active tab.
pub fn splitRects(win: *Window, rect: w32.RECT) hero_math.Split {
    const tab = win.active_tab;
    const content = toHm(rect);
    // A fixed `macos-hero-carousel-width` in DIPs, or the tab's share (T3131).
    const carousel_px = hero_math.carouselPx(content.width(), win.tab_hero_ratio[tab], win.tab_hero_width[tab], win.scale);
    return hero_math.splitRectsPx(content, carousel_px, win.scale);
}

/// Full carousel geometry for the active tab, or null when hero mode is
/// not active there.
pub fn geometry(win: *Window) ?Geometry {
    if (win.tab_count == 0) return null;
    const tab = win.active_tab;
    if (!win.tab_hero_active[tab]) return null;

    const count = win.visibleLeafCount(tab);
    if (count == 0) return null;

    const split = splitRects(win, win.heroRect());
    const hero_w: f32 = @floatFromInt(@max(split.hero.width(), 1));
    const hero_h: f32 = @floatFromInt(@max(split.hero.height(), 1));
    const layout = hero_math.tileLayout(split.carousel, hero_w / hero_h, win.scale);

    const selected: usize = @min(@as(usize, win.tab_hero_index[tab]), count - 1);
    // Strip position = centered selected tile + wheel scroll (clamped at
    // read time so layout/tree changes self-heal a stale offset) + the
    // decaying re-center animation offset.
    const scroll = hero_math.clampScroll(
        win.tab_hero_scroll[tab],
        split.carousel,
        layout,
        count,
    ) + win.heroRecenterOffset();
    const top0 = hero_math.stripTop(split.carousel, layout, selected, scroll);
    return .{
        .split = split,
        .layout = layout,
        .top0 = top0,
        .count = count,
        .selected = selected,
    };
}

/// The client-space rect of tile `index`, or null when hero is inactive
/// or the index is out of range.
pub fn tileRect(win: *Window, index: usize) ?w32.RECT {
    const geo = geometry(win) orelse return null;
    if (index >= geo.count) return null;
    return toW32(hero_math.tileRect(geo.split.carousel, geo.layout, geo.top0, index));
}

/// Which tile contains the client-space point, if any.
pub fn hitTest(win: *Window, x: i32, y: i32) ?usize {
    const geo = geometry(win) orelse return null;
    return hero_math.hitTest(geo.split.carousel, geo.layout, geo.top0, geo.count, x, y);
}

/// Paint the divider line + carousel column (double-buffered) into the
/// window DC. Called from Window.paintWindow inside BeginPaint/EndPaint.
pub fn paint(win: *Window, hdc_screen: w32.HDC) void {
    const geo = geometry(win) orelse return;

    // The owner-painted region: divider band through the right edge.
    const region: w32.RECT = .{
        .left = geo.split.divider.left,
        .top = geo.split.carousel.top,
        .right = geo.split.carousel.right,
        .bottom = geo.split.carousel.bottom,
    };
    const rw = region.right - region.left;
    const rh = region.bottom - region.top;
    if (rw <= 0 or rh <= 0) return;

    const mem_dc = w32.CreateCompatibleDC(hdc_screen) orelse return;
    defer _ = w32.DeleteDC(mem_dc);
    // A top-down 32bpp DIB section, not a compatible bitmap (T3279): the
    // tiles' shadow, backlight, rim and rounded corners are laid per pixel
    // (`hero_tile_card`), between the GDI fills and blits.
    const bmi = w32.BITMAPINFO{ .bmiHeader = .{
        .biWidth = rw,
        .biHeight = -rh,
        .biPlanes = 1,
        .biBitCount = 32,
        .biCompression = w32.BI_RGB,
    } };
    var bits_ptr: ?*anyopaque = null;
    const mem_bmp = w32.CreateDIBSection(mem_dc, &bmi, w32.DIB_RGB_COLORS, &bits_ptr, null, 0) orelse return;
    const bits = bits_ptr orelse {
        _ = w32.DeleteObject(mem_bmp);
        return;
    };
    const pixels: []u32 = @as([*]u32, @ptrCast(@alignCast(bits)))[0..@intCast(rw * rh)];
    const old_bmp = w32.SelectObject(mem_dc, mem_bmp);
    defer {
        _ = w32.SelectObject(mem_dc, old_bmp);
        _ = w32.DeleteObject(mem_bmp);
    }

    // Background: window background darkened ~30% toward black (Mac:
    // black @ 0.3 alpha over the window background). On glass the window
    // background is the desk (T2104), so the band is the desk under that same
    // shade, and the divider's band is the bare desk Mac leaves clear.
    const back = bandBackdrop(win);
    if (!paintGlassBand(win, hdc_screen, mem_dc, region, geo.split.divider.width())) {
        const bg_color = w32.RGB(back.r, back.g, back.b);
        var full: w32.RECT = .{ .left = 0, .top = 0, .right = rw, .bottom = rh };
        if (w32.CreateSolidBrush(bg_color)) |brush| {
            _ = w32.FillRect(mem_dc, &full, brush);
            _ = w32.DeleteObject(@ptrCast(brush));
        }
    }

    // Divider: the visible mark, centered in the 6 DIP grab band.
    //
    // WIDTH is `split_geometry.bandPx` — the same 2 DIP every other divider in
    // the window is (design system §5, T250). It used to compute its own
    // `1.0 * scale`, which is the single physical pixel at 100%/125% that T233
    // retired everywhere else, so the window showed two dividers of two widths.
    const band_w = geo.split.divider.width();
    const line_w = @min(split_geometry.bandPx(win.scale), band_w);
    var line: w32.RECT = .{
        .left = @divTrunc(band_w - line_w, 2),
        .top = 0,
        .right = @divTrunc(band_w - line_w, 2) + line_w,
        .bottom = rh,
    };
    // REST is the user's `split-divider-color` (same fallback as a split
    // divider), floored to 3:1 by `dividerPaint` against the BAND — the surface
    // this particular divider has to read against. Before T250 it derived from
    // the band alone (T308) and from a literal `RGB(96,96,96)` before that, so
    // a user who themed their dividers got one themed and one not, in one
    // window.
    const div_rest = split_geometry.dividerPaint(win.dividerConfiguredColor(), back, false);
    // HOVER/DRAG is the ACCENT, not the split divider's shade rule — a
    // deliberate hero-mode behavior, not a stray literal: Mac fills this
    // divider with `Color(red: 0.416, green: 0.416, blue: 1.0)` while hovered
    // or dragged (`macos/Sources/Features/HeroMode/HeroModeView.swift:117`).
    // T305 replaced the ported copy of that number with the user's own accent,
    // floored to 3:1 against the band.
    const div_accent = bandAccent(win).on;
    const div_color = if (win.hero_divider_hover or win.hero_divider_drag)
        w32.RGB(div_accent.r, div_accent.g, div_accent.b)
    else
        w32.RGB(div_rest.r, div_rest.g, div_rest.b);
    if (w32.CreateSolidBrush(div_color)) |brush| {
        _ = w32.FillRect(mem_dc, &line, brush);
        _ = w32.DeleteObject(@ptrCast(brush));
    }

    // Tiles. SCREEN order (T560): the strip reads top-to-bottom, so tile i
    // has to be the i-th leaf as laid out, not the i-th slot in the tree's
    // storage array - a `down` split allocates its new leaf first, so the
    // strip used to show the new pane ABOVE the one it split off.
    var it = win.tab_trees[win.active_tab].leafIterator();
    var i: usize = 0;
    while (it.next()) |entry| {
        // A stashed pane has no tile (T1827); `i` counts tiles, not leaves.
        if (pane_stash.isHidden(entry.view)) continue;
        defer i += 1;
        const tr = hero_math.tileRect(geo.split.carousel, geo.layout, geo.top0, i);
        // Skip tiles fully outside the painted region.
        if (tr.bottom <= region.top or tr.top >= region.bottom) continue;
        const local: w32.RECT = .{
            .left = tr.left - region.left,
            .top = tr.top - region.top,
            .right = tr.right - region.left,
            .bottom = tr.bottom - region.top,
        };
        const hovered = win.hero_hover_tile >= 0 and
            @as(usize, @intCast(win.hero_hover_tile)) == i;
        // EVERY leaf gets a tile (T397). This used to narrow through
        // `surface()`, so a viewer leaf — still counted by `geometry()`, still
        // selectable — painted nothing at all and left a hole in the strip.
        // A leaf that has not produced a thumbnail yet paints its placeholder
        // and border, which is the same state a terminal is in for the first
        // frames of its life.
        const state: hero_tile_card.State = if (i == geo.selected) .selected else if (hovered) .hovered else .normal;
        paintTile(win, mem_dc, pixels, @intCast(rw), @intCast(rh), entry.view.heroSnapshot(), local, state);
    }

    _ = w32.BitBlt(hdc_screen, region.left, region.top, rw, rh, mem_dc, 0, 0, w32.SRCCOPY);
}

/// Mac's carousel shade: black at 0.3 over whatever is behind the band.
pub const BAND_SHADE_ALPHA: u8 = 77;

/// Copy the glass desk under client rect `region` into `dc` at (0, 0) - the
/// desk the window paint blits, so the two meet without a seam.
fn blitDesk(win: *Window, dc: w32.HDC, region: w32.RECT) bool {
    const g = win.glassDesk() orelse return false;
    // The desk is plain pixels (T2520): hand GDI just the rows under
    // `region` - every row, so a top-down bitmap's source origin cannot
    // matter - and the columns by offset.
    const x = region.left - g.area.left;
    const y = region.top - g.area.top;
    const w = @min(region.right - region.left, g.desk.w - x);
    const h = @min(region.bottom - region.top, g.desk.h - y);
    if (x < 0 or y < 0 or w <= 0 or h <= 0) return false;
    const bmi = w32.BITMAPINFO{ .bmiHeader = .{
        .biWidth = g.desk.w,
        .biHeight = -h,
        .biPlanes = 1,
        .biBitCount = 32,
        .biCompression = w32.BI_RGB,
    } };
    const rows = g.desk.pixels[@as(usize, @intCast(y * g.desk.w))..];
    _ = w32.StretchDIBits(dc, 0, 0, w, h, x, 0, w, h, rows.ptr, &bmi, w32.DIB_RGB_COLORS, w32.SRCCOPY);
    return true;
}

/// The glass band (T2104): the desk under `region`, shaded by
/// `BAND_SHADE_ALPHA` of black right of the divider's `divider_w` band.
/// False when the panes are not glass, and the caller fills the solid band.
fn paintGlassBand(win: *Window, hdc_screen: w32.HDC, dc: w32.HDC, region: w32.RECT, divider_w: i32) bool {
    if (!blitDesk(win, dc, region)) return false;
    const w = region.right - region.left - divider_w;
    const h = region.bottom - region.top;
    if (w <= 0 or h <= 0) return true;
    const black_dc = w32.CreateCompatibleDC(hdc_screen) orelse return true;
    defer _ = w32.DeleteDC(black_dc);
    const bmp = w32.CreateCompatibleBitmap(hdc_screen, 1, 1) orelse return true;
    const old = w32.SelectObject(black_dc, bmp);
    defer {
        _ = w32.SelectObject(black_dc, old);
        _ = w32.DeleteObject(bmp);
    }
    var px: w32.RECT = .{ .left = 0, .top = 0, .right = 1, .bottom = 1 };
    const brush = w32.CreateSolidBrush(w32.RGB(0, 0, 0)) orelse return true;
    _ = w32.FillRect(black_dc, &px, brush);
    _ = w32.DeleteObject(@ptrCast(brush));
    const bf: w32.BLENDFUNCTION = .{ .SourceConstantAlpha = BAND_SHADE_ALPHA, .AlphaFormat = 0 };
    _ = w32.AlphaBlend(dc, divider_w, 0, w, h, black_dc, 0, 0, 1, 1, bf);
    return true;
}

/// One thumbnail tile, a small card in the panes' look (T3279, Mac d40352d30
/// `CarouselTile`): a soft drop shadow under it, the selected one backlit by a
/// ring of light outside its edge, the picture (100% selected / 85% hovered /
/// 70% otherwise) cut to 5 DIP corners, and a hairline rim on top that never
/// fades. Before T3279 this was a flat GDI border - 2 px of accent on the
/// selected tile - and no shadow at all (T58 decision 3), with the whole
/// picture fading to 35%, which left an unselected tile's edges barely there.
///
/// `pixels` is the band's DIB section; GDI fills and blits land in it through
/// `dc`, so every switch between GDI and the per-pixel passes flushes first.
fn paintTile(
    win: *Window,
    dc: w32.HDC,
    pixels: []u32,
    pw: usize,
    ph: usize,
    snap: ?PaneView.HeroSnapshot,
    rect: w32.RECT,
    state: hero_tile_card.State,
) void {
    const w = rect.right - rect.left;
    const h = rect.bottom - rect.top;
    if (w <= 0 or h <= 0) return;
    const card: hero_tile_card.Rect = .{ .left = rect.left, .top = rect.top, .right = rect.right, .bottom = rect.bottom };
    const bg = win.app.config.background;
    const is_light = color_math.isLight(.{ .r = bg.r, .g = bg.g, .b = bg.b });
    const st = hero_tile_card.style(state, is_light, win.scale);

    // Under the card: its drop shadow, and the selected tile's backlight.
    _ = w32.GdiFlush();
    hero_tile_card.paintUnder(pixels, pw, ph, card, st, win.scale);

    // The picture, square; its corners are cut back antialiased below.
    var corners: hero_tile_card.Corners = .{};
    hero_tile_card.saveCorners(pixels, pw, ph, card, st, &corners);
    blit: {
        if (snap) |s| {
            const src_dc = w32.CreateCompatibleDC(dc) orelse break :blit;
            defer _ = w32.DeleteDC(src_dc);
            const old = w32.SelectObject(src_dc, s.dib);
            defer _ = w32.SelectObject(src_dc, old);
            // Translucent over the band and its shadow, the way Mac's picture
            // is. AlphaBlend also stretches on transient size mismatches right
            // after a resize.
            const bf: w32.BLENDFUNCTION = .{
                .SourceConstantAlpha = st.picture_alpha,
                // The GL readback's alpha channel is not meaningful — blend
                // with the constant alpha only.
                .AlphaFormat = 0,
            };
            _ = w32.AlphaBlend(dc, rect.left, rect.top, w, h, src_dc, 0, 0, s.w, s.h, bf);
        } else {
            // No thumbnail yet: a well in the band, so the slot reads as an
            // empty card on either theme rather than as a fixed near-black
            // hole punched in a light one (T308).
            const placeholder = panel_theme.recede(bandBackdrop(win), panel_theme.well_recede);
            if (w32.CreateSolidBrush(w32.RGB(placeholder.r, placeholder.g, placeholder.b))) |brush| {
                var rr = rect;
                _ = w32.FillRect(dc, &rr, brush);
                _ = w32.DeleteObject(@ptrCast(brush));
            }
        }
    }
    _ = w32.GdiFlush();
    hero_tile_card.clipCorners(pixels, pw, ph, card, st, &corners);

    // The rim, on top of the picture.
    hero_tile_card.paintRim(pixels, pw, ph, card, st);
}

/// Owner-paint the hero region during a selection slide (T58 decision 5):
/// every hero HWND is hidden; the outgoing and incoming SNAPSHOTS slide
/// vertically by one strip slot (hero height + 40px·scale gap, Mac
/// parity) in the selection direction. Double-buffered; snapshots are
/// HALFTONE-stretched from thumbnail size — content freezes for ≤350ms,
/// which reads like the Mac's live slide.
pub fn paintSlide(win: *Window, hdc_screen: w32.HDC) void {
    const slide = win.hero_slide orelse return;
    const tab = win.active_tab;
    if (!win.tab_hero_active[tab]) return;

    const split = splitRects(win, win.heroRect());
    const hero = split.hero;
    const w = hero.width();
    const h = hero.height();
    if (w <= 0 or h <= 0) return;

    // Eased progress; a finished slide paints its end state (the next
    // anim tick shows the real pane and clears the state).
    const p = Window.heroAnimProgress(slide.start, Window.HERO_SLIDE_MS) orelse 1.0;

    const mem_dc = w32.CreateCompatibleDC(hdc_screen) orelse return;
    defer _ = w32.DeleteDC(mem_dc);
    const mem_bmp = w32.CreateCompatibleBitmap(hdc_screen, w, h) orelse return;
    const old_bmp = w32.SelectObject(mem_dc, mem_bmp);
    defer {
        _ = w32.SelectObject(mem_dc, old_bmp);
        _ = w32.DeleteObject(mem_bmp);
    }

    // Background fill (visible in the inter-slot gap mid-slide): the desk
    // on glass (T2104), where the gap between two cards is the desk.
    if (!blitDesk(win, mem_dc, .{ .left = hero.left, .top = hero.top, .right = hero.right, .bottom = hero.bottom })) {
        const bg = win.app.config.background;
        var full: w32.RECT = .{ .left = 0, .top = 0, .right = w, .bottom = h };
        if (w32.CreateSolidBrush(w32.RGB(bg.r, bg.g, bg.b))) |brush| {
            _ = w32.FillRect(mem_dc, &full, brush);
            _ = w32.DeleteObject(@ptrCast(brush));
        }
    }

    // Strip slot distance: hero height + 40px (scaled) gap, Mac parity.
    // Selecting a later leaf moves the strip UP (content slides up).
    const gap: i32 = @intFromFloat(@round(40.0 * win.scale));
    const distance = h + gap;
    const dir: i32 = if (slide.to_index > slide.from_index) 1 else -1;
    const shift: i32 = @intFromFloat(@round(p * @as(f32, @floatFromInt(distance))));
    const out_y = -dir * shift;
    const in_y = dir * (distance - shift);

    _ = w32.SetStretchBltMode(mem_dc, w32.HALFTONE);
    _ = w32.SetBrushOrgEx(mem_dc, 0, 0, null);
    paintSlideSnap(win, mem_dc, tab, slide.from_index, out_y, w, h);
    paintSlideSnap(win, mem_dc, tab, slide.to_index, in_y, w, h);

    _ = w32.BitBlt(hdc_screen, hero.left, hero.top, w, h, mem_dc, 0, 0, w32.SRCCOPY);
}

/// Leaf `index`'s snapshot as `paintSlide` draws it - HALFTONE-stretched to
/// `w` x `h` - into `out` as opaque premultiplied BGRA rows, for a slide the
/// compositor runs (T2573). False without a snapshot or a bitmap.
pub fn slidePicture(win: *Window, tab: usize, index: usize, w: i32, h: i32, out: []u32) bool {
    const n = @as(usize, @intCast(w)) * @as(usize, @intCast(h));
    if (out.len < n) return false;
    const screen = w32.GetDC(null) orelse return false;
    defer _ = w32.ReleaseDC(null, screen);
    const dc = w32.CreateCompatibleDC(screen) orelse return false;
    defer _ = w32.DeleteDC(dc);
    var bmi = std.mem.zeroes(w32.BITMAPINFO);
    bmi.bmiHeader.biSize = @sizeOf(w32.BITMAPINFOHEADER);
    bmi.bmiHeader.biWidth = w;
    bmi.bmiHeader.biHeight = -h; // top-down
    bmi.bmiHeader.biPlanes = 1;
    bmi.bmiHeader.biBitCount = 32;
    var bits: ?*anyopaque = null;
    const bmp = w32.CreateDIBSection(dc, &bmi, w32.DIB_RGB_COLORS, &bits, null, 0) orelse return false;
    defer _ = w32.DeleteObject(bmp);
    const px = @as([*]u32, @ptrCast(@alignCast(bits orelse return false)))[0..n];
    const old = w32.SelectObject(dc, bmp);
    defer _ = w32.SelectObject(dc, old);
    if (win.leafAt(tab, index) == null or win.leafAt(tab, index).?.heroSnapshot() == null) return false;
    _ = w32.SetStretchBltMode(dc, w32.HALFTONE);
    _ = w32.SetBrushOrgEx(dc, 0, 0, null);
    paintSlideSnap(win, dc, tab, index, 0, w, h);
    _ = w32.GdiFlush();
    // GDI leaves alpha 0; the picture is opaque.
    for (px, out[0..n]) |p, *o| o.* = p | 0xFF00_0000;
    return true;
}

/// One hero-sized snapshot at vertical offset `y` inside the slide's
/// memory DC. A leaf without a snapshot paints nothing (bg shows).
fn paintSlideSnap(
    win: *Window,
    dc: w32.HDC,
    tab: usize,
    index: usize,
    y: i32,
    w: i32,
    h: i32,
) void {
    if (y >= h or y + h <= 0) return;
    const pane = win.leafAt(tab, index) orelse return;
    const snap = pane.heroSnapshot() orelse return;
    const src_dc = w32.CreateCompatibleDC(dc) orelse return;
    defer _ = w32.DeleteDC(src_dc);
    const old = w32.SelectObject(src_dc, snap.dib);
    defer _ = w32.SelectObject(src_dc, old);
    _ = w32.StretchBlt(
        dc,
        0,
        y,
        w,
        h,
        src_dc,
        0,
        0,
        snap.w,
        snap.h,
        w32.SRCCOPY,
    );
}
