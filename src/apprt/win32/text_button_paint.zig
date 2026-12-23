//! The GDI half of the one text button (T4560): executes a `text_button.Spec`
//! and decides nothing. A site lays the button out with `text_button.width`
//! and `text_button.height`, calls `frame` for the face and focus ring, and
//! draws its label at the returned `text_left` in `inkRef(spec)` - the label is
//! the site's text (its own font object), the button is this component's.

const w32 = @import("win32.zig");
const text_button = @import("text_button.zig");
const chrome_button_paint = @import("chrome_button_paint.zig");

pub const Button = text_button.Button;
pub const State = text_button.State;
pub const Surface = text_button.Surface;
pub const Align = text_button.Align;
pub const Spec = text_button.Spec;
pub const Rect = text_button.Rect;

fn ref(c: text_button.Rgb) u32 {
    return w32.RGB(c.r, c.g, c.b);
}

/// Paint the face and focus ring of a button whose label measured `label_w`,
/// placed in `box` at `scale`, and return the `Spec` its label is drawn from.
pub fn frame(hdc: w32.HDC, scale: f32, box: Rect, al: Align, label_w: i32, b: Button) Spec {
    const sp = text_button.spec(b, label_w, box, al, scale);
    if (sp.face.isEmpty()) return sp;
    chrome_button_paint.fillRound(hdc, sp.face, sp.radius, ref(sp.fill));
    if (sp.ring) |ring| {
        chrome_button_paint.fillRound(hdc, ring.rect, ring.radius, ref(ring.color));
        const inner: Rect = .{
            .left = ring.rect.left + ring.width,
            .top = ring.rect.top + ring.width,
            .right = ring.rect.right - ring.width,
            .bottom = ring.rect.bottom - ring.width,
        };
        chrome_button_paint.fillRound(hdc, inner, @max(ring.radius - ring.width, 0), ref(sp.fill));
    }
    return sp;
}

/// The COLORREF the label is drawn in.
pub fn inkRef(sp: Spec) u32 {
    return ref(sp.ink);
}
