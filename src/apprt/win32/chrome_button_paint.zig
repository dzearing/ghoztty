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
fn fillRound(hdc: w32.HDC, r: icon_button.Rect, radius: i32, color: u32) void {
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
    const sp = chrome_button.spec(b, box, scale);
    // `lightsFill(glyph)` keeps the T204 neuter's positive control working:
    // under the neuter only the "+" and the menu light.
    if (sp.fill) |f| {
        if (icon_button.lightsFill(glyph)) fillRound(hdc, f.rect, f.radius, ref(f.color));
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
    // `glyphTarget`, not the square: the two differ only under T204_NEUTERED,
    // and that difference is what tab-strip.ps1's centering assertions measure.
    icon_paint.glyph(hdc, sp.metrics, icon_button.glyphTarget(sp.metrics, box, glyph), glyph, ref(sp.ink));
}
