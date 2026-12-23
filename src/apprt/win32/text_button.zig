//! The ONE text button (T4560). Pure: no OS imports, so the unit tests run in
//! every app-runtime lane. `text_button_paint.zig` executes the `Spec`.
//!
//! Before this, a button with a WORD on it was painted by hand in five places
//! with five looks: Settings' Advanced and Remote Machines pages drew a
//! bordered field-coloured box with no hover or pressed state at all, the
//! shortcut guide's Run went from an accent outline to a solid accent fill,
//! and the machine chooser's Show / Resume shaded its card by hand. The icon
//! button already had one component (`chrome_button.zig`, T4549); this is the
//! same component for a button that carries a label, and it is built from
//! the same state table so the two respond to the pointer with one strength.
//!
//! A call site says WHAT the button is - its state, whether it holds focus,
//! the surface it sits on and how wide its label measured - and gets back the
//! face (rect, radius, colour), the label's ink and left edge, and the focus
//! ring. It never passes a colour, a radius, a height or a padding.
//!
//! The look (design system 2.2):
//!   - One size: 24 DIP tall, 12 DIP of padding either side of the label,
//!     the 4 DIP corner every button uses. No second size.
//!   - A labelled button reads as a button AT REST (T1746): a word with no
//!     face is indistinguishable from the text beside it. So its rest face is
//!     the surface shaded by the icon button's hover delta, and every state
//!     lights that face by `chrome_button.litFill` - hover +-15 more, pressed
//!     +-25 - never a different hue.
//!   - The label is the surface's primary text, held to the 4.5:1 text floor
//!     against the FIRMEST face (pressed) and the rest face, so it keeps one
//!     colour through every state.
//!   - Disabled: the rest face, the label 40% toward it.
//!   - Focused: the state's face plus a 2 DIP accent ring 1 DIP inside it.

const std = @import("std");
const testing = std.testing;
const icon_button = @import("icon_button.zig");
const color_math = @import("color_math.zig");
const chrome_theme = @import("chrome_theme.zig");
const chrome_button = @import("chrome_button.zig");

pub const Rgb = color_math.Rgb;
pub const Rect = icon_button.Rect;
pub const State = chrome_button.State;
pub const Surface = chrome_button.Surface;

/// The face's height, in DIP.
pub const height_dip: f32 = 24.0;
/// The padding either side of the label, in DIP.
pub const pad_x_dip: f32 = 12.0;
/// The text floor the label is held to (WCAG 1.4.3).
pub const text_contrast_target: f64 = 4.5;

/// A text button, described the only way a call site may describe one.
pub const Button = struct {
    state: State = .normal,
    focused: bool = false,
    surface: Surface,
};

/// Where the face sits horizontally in the box the site laid out for it.
pub const Align = enum { left, center, right };

pub const Ring = chrome_button.Ring;

/// Everything that gets painted for one text button.
pub const Spec = struct {
    /// The face, right/bottom exclusive. Also the click target.
    face: Rect,
    radius: i32,
    fill: Rgb,
    ink: Rgb,
    /// Where the label starts.
    text_left: i32,
    ring: ?Ring,
};

fn px(dip: f32, scale: f32) i32 {
    return @intFromFloat(@round(dip * scale));
}

/// The face's height at `scale`.
pub fn height(scale: f32) i32 {
    return px(height_dip, scale);
}

/// The padding either side of the label at `scale`.
pub fn padX(scale: f32) i32 {
    return px(pad_x_dip, scale);
}

/// The face's width for a label that measured `label_w` pixels.
pub fn width(label_w: i32, scale: f32) i32 {
    return @max(label_w, 0) + 2 * padX(scale);
}

/// The rest face on `surface`: the icon button's hover shade of it.
fn restFace(surface: Rgb) Rgb {
    return chrome_button.fillColor(surface, .hover).?;
}

/// The face a state lights on `surface`.
pub fn faceColor(surface: Rgb, state: State) Rgb {
    return chrome_button.litFill(restFace(surface), surface, state, .away_from_surface);
}

/// The label on `surface`: the primary text, floored at 4.5:1 against the
/// firmest face and then the rest face, so one colour serves every state.
pub fn inkOn(surface: Rgb) Rgb {
    const base = chrome_theme.textOn(restFace(surface));
    const on_pressed = color_math.contrastAdjustedTo(base, faceColor(surface, .pressed), text_contrast_target);
    return color_math.contrastAdjustedTo(on_pressed, restFace(surface), text_contrast_target);
}

/// Disabled label: the ink 40% of the way toward the rest face.
pub fn disabledInkOn(surface: Rgb) Rgb {
    return color_math.mix(inkOn(surface), restFace(surface), 0.4);
}

/// Resolve a button whose label measured `label_w`, placed in `box` (the rect
/// the site laid out; the face is centred vertically in it, clamped to fit,
/// and aligned horizontally by `al`) at `scale`.
pub fn spec(b: Button, label_w: i32, box: Rect, al: Align, scale: f32) Spec {
    const w = @min(width(label_w, scale), @max(box.width(), 0));
    const h = @min(height(scale), @max(box.height(), 0));
    const left = switch (al) {
        .left => box.left,
        .right => box.right - w,
        .center => box.left + @divTrunc(box.width() - w, 2),
    };
    const top = box.top + @divTrunc(box.height() - h, 2);
    const face: Rect = .{ .left = left, .top = top, .right = left + w, .bottom = top + h };
    const radius = px(chrome_button.radius_dip, scale);
    const ring: ?Ring = if (b.focused) blk: {
        const in1: i32 = @max(px(1, scale), 1);
        break :blk .{
            .rect = .{ .left = face.left + in1, .top = face.top + in1, .right = face.right - in1, .bottom = face.bottom - in1 },
            .width = @max(px(2, scale), 1),
            .radius = radius,
            .color = chrome_theme.accentOn(faceColor(b.surface.color, b.state), b.surface.accent),
        };
    } else null;
    return .{
        .face = face,
        .radius = radius,
        .fill = faceColor(b.surface.color, b.state),
        .ink = if (b.state == .disabled) disabledInkOn(b.surface.color) else inkOn(b.surface.color),
        .text_left = face.left + @divTrunc(w - @min(@max(label_w, 0), w), 2),
        .ring = ring,
    };
}

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

const scales = [_]f32{ 1.0, 1.25, 1.5, 2.0 };

fn ratio(a: Rgb, b: Rgb) f64 {
    return color_math.wcagContrastRatio(color_math.wcagLuminance(a), color_math.wcagLuminance(b));
}

fn bigBox() Rect {
    return .{ .left = 0, .top = 0, .right = 400, .bottom = 100 };
}

/// The surfaces text buttons sit on: Settings' and the guide's panels, the
/// chooser's cards, light and dark.
fn surfaces() [4]Rgb {
    return .{
        chrome_theme.resolve(chrome_theme.surface_dark, chrome_theme.default_accent).bar,
        chrome_theme.resolve(chrome_theme.surface_light, chrome_theme.default_accent).bar,
        chrome_theme.surface_dark,
        chrome_theme.surface_light,
    };
}

const all_states = [_]State{ .normal, .hover, .pressed, .active, .disabled };

test "text_button: one size - 24 DIP tall, 12 DIP padding, the 4 DIP corner" {
    for (scales) |s| {
        const sp = spec(.{ .surface = .{ .color = chrome_theme.surface_dark } }, 50, bigBox(), .right, s);
        try testing.expectEqual(px(24, s), sp.face.height());
        try testing.expectEqual(50 + 2 * px(12, s), sp.face.width());
        try testing.expectEqual(px(chrome_button.radius_dip, s), sp.radius);
        try testing.expectEqual(px(12, s), sp.text_left - sp.face.left);
        // Not a capsule: the corner is well under half the height.
        try testing.expect(sp.radius * 2 < sp.face.height());
    }
}

test "text_button: the face is centred vertically and aligned as asked" {
    const box: Rect = .{ .left = 10, .top = 0, .right = 210, .bottom = 40 };
    const r = spec(.{ .surface = .{ .color = chrome_theme.surface_dark } }, 40, box, .right, 1.0);
    try testing.expectEqual(@as(i32, 210), r.face.right);
    try testing.expectEqual(@as(i32, 8), r.face.top);
    const l = spec(.{ .surface = .{ .color = chrome_theme.surface_dark } }, 40, box, .left, 1.0);
    try testing.expectEqual(@as(i32, 10), l.face.left);
    const c = spec(.{ .surface = .{ .color = chrome_theme.surface_dark } }, 40, box, .center, 1.0);
    try testing.expectEqual(@as(i32, 110), @divTrunc(c.face.left + c.face.right, 2));
    // A box too small for the face clamps the face, never overflows it.
    const small = spec(.{ .surface = .{ .color = chrome_theme.surface_dark } }, 40, .{ .left = 0, .top = 0, .right = 30, .bottom = 20 }, .left, 1.0);
    try testing.expectEqual(@as(i32, 30), small.face.width());
    try testing.expectEqual(@as(i32, 20), small.face.height());
}

test "text_button: it reads as a button at rest, and every state is a firmer face, never a new hue" {
    for (surfaces()) |surf| {
        const rest = faceColor(surf, .normal);
        try testing.expect(!std.meta.eql(rest, surf));
        // The rest face is exactly the icon button's hover fill.
        try testing.expectEqual(chrome_button.fillColor(surf, .hover).?, rest);
        const h = faceColor(surf, .hover);
        const p = faceColor(surf, .pressed);
        try testing.expectEqual(h, faceColor(surf, .active));
        try testing.expectEqual(rest, faceColor(surf, .disabled));
        const d0 = @as(i32, rest.r) - @as(i32, surf.r);
        const dh = @as(i32, h.r) - @as(i32, surf.r);
        const dp = @as(i32, p.r) - @as(i32, surf.r);
        try testing.expect(@abs(dh) > @abs(d0) or dh == d0);
        try testing.expect(@abs(dp) > @abs(dh) or dp == dh);
        // Same direction as the icon button: lighter on dark, darker on light.
        if (color_math.isLight(surf)) try testing.expect(p.r <= surf.r) else try testing.expect(p.r >= surf.r);
    }
}

test "text_button: it lights with the icon button's strength" {
    for (surfaces()) |surf| {
        for ([_]State{ .hover, .pressed, .active }) |st| {
            try testing.expectEqual(chrome_button.litFill(restFace(surf), surf, st, .away_from_surface), faceColor(surf, st));
        }
    }
}

test "text_button: the label keeps one colour and clears 4.5:1 on every face, light and dark" {
    for (surfaces()) |surf| {
        const ink = inkOn(surf);
        for ([_]State{ .normal, .hover, .pressed, .active }) |st| {
            const sp = spec(.{ .state = st, .surface = .{ .color = surf } }, 30, bigBox(), .left, 1.0);
            try testing.expectEqual(ink, sp.ink);
            try testing.expect(ratio(sp.ink, sp.fill) >= text_contrast_target);
        }
    }
}

test "text_button: disabled sits 40% toward its face, dimmer than enabled" {
    for (surfaces()) |surf| {
        const sp = spec(.{ .state = .disabled, .surface = .{ .color = surf } }, 30, bigBox(), .left, 1.0);
        try testing.expectEqual(disabledInkOn(surf), sp.ink);
        try testing.expect(ratio(sp.ink, sp.fill) < ratio(inkOn(surf), sp.fill));
    }
}

test "text_button: focus is a 2 DIP accent ring 1 DIP inside the face, at 3:1" {
    for (scales) |s| {
        for (surfaces()) |surf| {
            for (all_states) |st| {
                const sp = spec(.{ .state = st, .focused = true, .surface = .{ .color = surf } }, 30, bigBox(), .left, s);
                const r = sp.ring.?;
                try testing.expectEqual(@max(px(2, s), 1), r.width);
                try testing.expect(r.rect.left > sp.face.left and r.rect.right < sp.face.right);
                try testing.expect(ratio(r.color, sp.fill) >= chrome_theme.ui_contrast_target);
            }
        }
        try testing.expect(spec(.{ .surface = .{ .color = chrome_theme.surface_dark } }, 30, bigBox(), .left, s).ring == null);
    }
}

test "text_button: width is the label plus the padding, and never negative" {
    for (scales) |s| {
        try testing.expectEqual(2 * padX(s), width(0, s));
        try testing.expectEqual(2 * padX(s), width(-5, s));
        try testing.expectEqual(77 + 2 * padX(s), width(77, s));
    }
}
