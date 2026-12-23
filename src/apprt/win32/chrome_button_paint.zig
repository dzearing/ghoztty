//! The GDI half of the one chrome button (T4549): executes a
//! `chrome_button.Spec` and decides nothing. Every chrome button painted
//! through GDI comes through `paint`, which takes what the button IS - its
//! glyph, variant, state and the surface under it - and never a colour, a
//! radius or a size. The look lives in `chrome_button.zig`.

const w32 = @import("win32.zig");
const icon_button = @import("icon_button.zig");
const icon_paint = @import("icon_button_paint.zig");
const chrome_button = @import("chrome_button.zig");
const brush_cache = @import("brush_cache.zig");

pub const Button = chrome_button.Button;
pub const Variant = chrome_button.Variant;
pub const State = chrome_button.State;
pub const Surface = chrome_button.Surface;

fn ref(c: chrome_button.Rgb) u32 {
    return w32.RGB(c.r, c.g, c.b);
}

/// A rounded rect, filled as a region: no pen to reconcile, and it composes
/// with a clip the caller already holds (the tab close is painted inside the
/// tab's clip, which SelectClipRgn would clear).
pub fn fillRound(hdc: w32.HDC, r: icon_button.Rect, radius: i32, color: u32) void {
    if (r.isEmpty()) return;
    const d = radius * 2;
    const rgn = w32.CreateRoundRectRgn(r.left, r.top, r.right + 1, r.bottom + 1, d, d) orelse return;
    defer _ = w32.DeleteObject(rgn);
    const brush = brush_cache.solidBrush(color) orelse return;
    _ = w32.FillRgn(hdc, rgn, @ptrCast(brush));
}

/// Paint one button placed in `box` (the rect the site laid out for it; the
/// painted square is centered in it) at `scale`.
pub fn paint(hdc: w32.HDC, scale: f32, box: icon_button.Rect, glyph: icon_button.Glyph, b: Button) void {
    if (box.isEmpty()) return;
    // `lightsFill(glyph)` keeps the T204 neuter's positive control working:
    // under the neuter only the "+" and the menu light.
    const sp = paintFrame(hdc, scale, box, b, icon_button.lightsFill(glyph));
    // `glyphTarget`, not the square: the two differ only under T204_NEUTERED,
    // and that difference is what tab-strip.ps1's centering assertions measure.
    icon_paint.glyph(hdc, sp.metrics, icon_button.glyphTarget(sp.metrics, box, glyph), glyph, ref(sp.ink));
}

/// The button without its mark (T4550): its state fill and focus ring, and
/// back the `Spec` whose `square` and `ink` the caller draws its mark with.
/// For a site whose mark is not an `icon_button.Glyph` - the sidebar's font
/// glyphs and two-window / sidebar symbols - so the button is still this
/// component's and only the mark is the site's. The caller draws the mark in
/// `inkRef(spec)` and nothing else.
pub fn frame(hdc: w32.HDC, scale: f32, box: icon_button.Rect, b: Button) chrome_button.Spec {
    return paintFrame(hdc, scale, box, b, true);
}

/// The button as COVERAGE (T4559), for a site that keeps a button's pixels
/// and blends its colours in itself - the desk's tucked-strip close, laid into
/// the desk picture from coverage drawn once (`strip_close.lay`). Paints, in
/// white on whatever the caller cleared to black, either the lit fill's shape
/// (`glyph == null`) or the glyph alone; the caller then blends them in
/// `chrome_button.fillColor` and `chrome_button.inkOn` of its surface, so the
/// shape, the corner and both colours are still this component's.
pub fn coverage(hdc: w32.HDC, scale: f32, box: icon_button.Rect, variant: Variant, glyph: ?icon_button.Glyph) void {
    if (box.isEmpty()) return;
    // A lit state on a black surface: only the geometry of the result is used.
    const sp = chrome_button.spec(.{ .variant = variant, .state = .hover, .surface = .{ .color = .{ .r = 0, .g = 0, .b = 0 } } }, box, scale);
    const white = w32.RGB(255, 255, 255);
    if (glyph) |g| {
        icon_paint.glyph(hdc, sp.metrics, icon_button.glyphTarget(sp.metrics, box, g), g, white);
    } else if (sp.fill) |f| {
        fillRound(hdc, f.rect, f.radius, white);
    }
}

/// The COLORREF a mark is drawn in.
pub fn inkRef(sp: chrome_button.Spec) u32 {
    return ref(sp.ink);
}

fn paintFrame(hdc: w32.HDC, scale: f32, box: icon_button.Rect, b: Button, lights: bool) chrome_button.Spec {
    const sp = chrome_button.spec(b, box, scale);
    if (box.isEmpty()) return sp;
    if (sp.fill) |f| {
        if (lights) fillRound(hdc, f.rect, f.radius, ref(f.color));
    }
    if (sp.ring) |ring| {
        // The ring as an outer rounded fill with the inner one punched back to
        // whatever sat under it: the state's fill, or the surface.
        const under = if (sp.fill) |f| f.color else b.surface.color;
        fillRound(hdc, ring.rect, ring.radius, ref(ring.color));
        const inner: icon_button.Rect = .{
            .left = ring.rect.left + ring.width,
            .top = ring.rect.top + ring.width,
            .right = ring.rect.right - ring.width,
            .bottom = ring.rect.bottom - ring.width,
        };
        fillRound(hdc, inner, @max(ring.radius - ring.width, 0), ref(under));
    }
    return sp;
}
