//! The ONE chrome button (T4549). Pure: no OS imports, so the unit tests run
//! in every app-runtime lane.
//!
//! The user's report, 2026-12-22: "All of your buttons are different sizes,
//! different hover effects, completely inconsistent. They sometimes have round
//! corners, sometimes not, sometimes they have a different foreground color
//! ... All of these should be the same component."
//!
//! `icon_button.zig` already shared the GEOMETRY of an icon button and
//! `icon_button_paint.zig` the GLYPHS, but nothing shared the BUTTON: each
//! surface decided its own fill, corner, glyph colour and state treatment, and
//! so they drifted - a bright-white info mark beside grey neighbours, a circle
//! in the sidebar, a red-only hover on the tab close.
//!
//! This module is the button. A call site says WHAT the button is - its size
//! variant, its state, and the surface it sits on - and gets back everything
//! that gets painted: the square, the fill (rect, radius, colour), the glyph
//! colour and the focus ring. It never passes a colour, a radius or a size,
//! so there is no argument left through which two buttons could disagree.
//! `chrome_button_paint.zig` only executes the `Spec`.
//!
//! The look (design system 2.1-2.2):
//!   - Standard 28 DIP painted / >= 32 DIP hit; Compact 20 / >= 24 for dense
//!     list rows. No third size.
//!   - One 4 DIP corner, always. No circles, no square hovers. The caption's
//!     minimize / maximize / close trio is the single, documented exception
//!     (native Win11 slabs, `paintCaptionSlab`) and does not use this module.
//!   - Rest: no fill, the surface's SECONDARY ink - every button in a row
//!     reads as one weight, none brighter than its neighbours.
//!   - Hover / active: the surface shaded +-15; pressed +-25; the glyph keeps
//!     the rest colour (state is a fill, never a recolour - WCAG 1.4.1).
//!   - Disabled: no fill, ink 40% toward the surface.
//!   - Focused: the state's fill plus a 2 DIP accent ring 1 DIP inside the
//!     painted square.

const std = @import("std");
const testing = std.testing;
const icon_button = @import("icon_button.zig");
const color_math = @import("color_math.zig");
const chrome_theme = @import("chrome_theme.zig");

pub const Rgb = color_math.Rgb;
pub const Rect = icon_button.Rect;

/// The two sizes a chrome button comes in. There is deliberately no third.
pub const Variant = enum {
    /// 28 DIP painted. Every chrome button that is not in a dense list row.
    standard,
    /// 20 DIP painted. Dense list rows only.
    compact,

    pub fn sideDip(v: Variant) f32 {
        return switch (v) {
            .standard => 28.0,
            .compact => 20.0,
        };
    }
};

pub const State = enum {
    normal,
    hover,
    /// Mouse is down on it.
    pressed,
    /// Latched on: a menu button while its popup is open.
    active,
    disabled,

    fn iconState(s: State) icon_button.State {
        return switch (s) {
            .normal, .disabled => .normal,
            .hover => .hover,
            .pressed => .pressed,
            .active => .active,
        };
    }
};

/// What a button sits on. The colour of the SURFACE is context, not a button
/// colour: the fill is shaded from it and the ink is derived from it, so a
/// button on the tab bar and one on a banner card come out as the same button.
pub const Surface = struct {
    color: Rgb,
    /// The user's accent, for the focus ring only.
    accent: Rgb = chrome_theme.default_accent,
};

/// A button, described the only way a call site may describe one.
pub const Button = struct {
    variant: Variant = .standard,
    state: State = .normal,
    focused: bool = false,
    surface: Surface,
};

pub const Fill = struct {
    /// The rounded fill, right/bottom exclusive.
    rect: Rect,
    /// Corner radius in physical pixels (4 DIP).
    radius: i32,
    color: Rgb,
};

pub const Ring = struct {
    /// The ring's OUTER edge, right/bottom exclusive.
    rect: Rect,
    width: i32,
    radius: i32,
    color: Rgb,
};

/// Everything that gets painted for one button.
pub const Spec = struct {
    /// Geometry (marks, stroke) the glyph is drawn with.
    metrics: icon_button.Metrics,
    /// The painted square.
    square: Rect,
    /// The click target: the square grown by `hit_pad` each side.
    hit: Rect,
    fill: ?Fill,
    ink: Rgb,
    ring: ?Ring,
};

/// The corner radius every button uses, in DIP.
pub const radius_dip: f32 = 4.0;

pub fn metrics(variant: Variant, scale: f32) icon_button.Metrics {
    return icon_button.Metrics.initSide(scale, variant.sideDip());
}

fn dark(surface: Rgb) bool {
    return !color_math.isLight(surface);
}

fn shade(c: Rgb, delta: i32) Rgb {
    return .{
        .r = icon_button.shadeChannel(c.r, delta),
        .g = icon_button.shadeChannel(c.g, delta),
        .b = icon_button.shadeChannel(c.b, delta),
    };
}

/// The fill colour a state lights on `surface`, or null for no fill.
pub fn fillColor(surface: Rgb, state: State) ?Rgb {
    const s = state.iconState();
    if (state == .disabled or !icon_button.paintsFill(s)) return null;
    return shade(surface, icon_button.fillDelta(s, dark(surface)));
}

/// Which way a filled control's fill moves when it lights (`litFill`).
pub const Shade = enum {
    /// Away from the surface it sits on: lighter on a dark surface, darker on
    /// a light one - the same direction an icon button's fill takes.
    away_from_surface,
    /// Always darker: a saturated fill (the danger red) that must keep
    /// carrying white, which lightening would walk away from.
    darker,
};

/// A FILLED control's own fill, lit for `state` (T4559). An icon button rests
/// on the bare surface and lights a fill shaded from it (`fillColor`); a pill
/// rests on a fill of its own - a tone tint, the danger red - and lights that
/// fill shaded by the same deltas, so the pill and the icon button beside it
/// respond to the pointer with one strength. Rest and disabled return `base`.
pub fn litFill(base: Rgb, surface: Rgb, state: State, shade_dir: Shade) Rgb {
    const s = state.iconState();
    if (state == .disabled or !icon_button.paintsFill(s)) return base;
    const toward_light = switch (shade_dir) {
        .away_from_surface => dark(surface),
        .darker => false,
    };
    return shade(base, icon_button.fillDelta(s, toward_light));
}

/// The component's state for an `icon_button.State` a site still tracks
/// its pointer in.
pub fn fromIconState(s: icon_button.State) State {
    return switch (s) {
        .normal => .normal,
        .hover => .hover,
        .pressed => .pressed,
        .active => .active,
    };
}

/// The glyph colour on `surface`: the secondary chrome ink, held to the 3:1
/// mark floor against the FIRMEST fill a button can light (pressed), so the
/// glyph keeps one colour through every state and stays legible in all of
/// them.
pub fn inkOn(surface: Rgb) Rgb {
    const base = chrome_theme.textSecondaryOn(surface);
    const firmest = fillColor(surface, .pressed).?;
    const on_fill = color_math.contrastAdjustedTo(base, firmest, chrome_theme.ui_contrast_target);
    return color_math.contrastAdjustedTo(on_fill, surface, chrome_theme.ui_contrast_target);
}

/// Disabled ink: the ink 40% of the way toward the surface (design system 2.2).
pub fn disabledInkOn(surface: Rgb) Rgb {
    return color_math.mix(inkOn(surface), surface, 0.4);
}

/// Resolve a button placed in `box` (whatever rect the site laid out for it;
/// the painted square is centered in it, clamped to fit) at `scale`.
pub fn spec(b: Button, box: Rect, scale: f32) Spec {
    const m = metrics(b.variant, scale);
    const square = icon_button.targetBox(m, box);
    const radius: i32 = @intFromFloat(@round(radius_dip * scale));
    const fill: ?Fill = if (fillColor(b.surface.color, b.state)) |c| .{
        .rect = .{
            .left = square.left + m.inset,
            .top = square.top + m.inset,
            .right = square.right - m.inset,
            .bottom = square.bottom - m.inset,
        },
        .radius = radius,
        .color = c,
    } else null;
    const ink = if (b.state == .disabled) disabledInkOn(b.surface.color) else inkOn(b.surface.color);
    const ring: ?Ring = if (b.focused) blk: {
        const in1: i32 = @max(@as(i32, @intFromFloat(@round(scale))), 1);
        break :blk .{
            .rect = .{
                .left = square.left + in1,
                .top = square.top + in1,
                .right = square.right - in1,
                .bottom = square.bottom - in1,
            },
            .width = @max(@as(i32, @intFromFloat(@round(2.0 * scale))), 1),
            .radius = radius,
            .color = chrome_theme.accentOn(b.surface.color, b.surface.accent),
        };
    } else null;
    return .{
        .metrics = m,
        .square = square,
        .hit = icon_button.hitBox(m, square),
        .fill = fill,
        .ink = ink,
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
    return .{ .left = 0, .top = 0, .right = 200, .bottom = 200 };
}

/// The surfaces the chrome actually puts buttons on, light and dark.
fn surfaces() [4]Rgb {
    return .{
        chrome_theme.resolve(chrome_theme.surface_dark, chrome_theme.default_accent).bar,
        chrome_theme.resolve(chrome_theme.surface_light, chrome_theme.default_accent).bar,
        chrome_theme.surface_dark,
        chrome_theme.surface_light,
    };
}

test "chrome_button: two sizes, 28 and 20 DIP painted, hit box at least 4 DIP bigger" {
    for (scales) |s| {
        const std_spec = spec(.{ .surface = .{ .color = chrome_theme.surface_dark } }, bigBox(), s);
        const cmp_spec = spec(.{ .variant = .compact, .surface = .{ .color = chrome_theme.surface_dark } }, bigBox(), s);
        try testing.expectEqual(@as(i32, @intFromFloat(@round(28.0 * s))), std_spec.square.width());
        try testing.expectEqual(std_spec.square.width(), std_spec.square.height());
        try testing.expectEqual(@as(i32, @intFromFloat(@round(20.0 * s))), cmp_spec.square.width());
        try testing.expectEqual(cmp_spec.square.width(), cmp_spec.square.height());
        try testing.expect(@as(f32, @floatFromInt(std_spec.hit.width())) >= @round(32.0 * s));
        try testing.expect(@as(f32, @floatFromInt(cmp_spec.hit.width())) >= @round(24.0 * s));
    }
}

test "chrome_button: the standard variant is exactly the existing icon button geometry" {
    for (scales) |s| {
        const a = metrics(.standard, s);
        const b = icon_button.Metrics.init(s);
        try testing.expectEqual(b, a);
    }
}

test "chrome_button: one 4 DIP radius for every variant and state, never a circle" {
    for (scales) |s| {
        for ([_]Variant{ .standard, .compact }) |v| {
            for ([_]State{ .hover, .pressed, .active }) |st| {
                const sp = spec(.{ .variant = v, .state = st, .surface = .{ .color = chrome_theme.surface_dark } }, bigBox(), s);
                const f = sp.fill.?;
                try testing.expectEqual(@as(i32, @intFromFloat(@round(4.0 * s))), f.radius);
                // Not a circle: the radius is well under half the fill.
                try testing.expect(f.radius * 2 < f.rect.width());
                // The fill sits inset inside the painted square, never the hit box.
                try testing.expect(f.rect.left > sp.square.left and f.rect.right < sp.square.right);
                try testing.expectEqual(f.rect.width(), f.rect.height());
            }
        }
    }
}

test "chrome_button: one state table - rest and disabled unfilled, hover = active, pressed firmer" {
    for (surfaces()) |surf| {
        try testing.expect(fillColor(surf, .normal) == null);
        try testing.expect(fillColor(surf, .disabled) == null);
        const h = fillColor(surf, .hover).?;
        const a = fillColor(surf, .active).?;
        const p = fillColor(surf, .pressed).?;
        try testing.expectEqual(h, a);
        // Pressed is further from the surface than hover, in the same direction.
        const dh = @as(i32, h.r) - @as(i32, surf.r);
        const dp = @as(i32, p.r) - @as(i32, surf.r);
        try testing.expect(@abs(dp) > @abs(dh));
        try testing.expect(std.math.sign(dh) == std.math.sign(dp) or dh == 0);
        // Light surfaces darken, dark ones lighten.
        if (color_math.isLight(surf)) try testing.expect(h.r <= surf.r) else try testing.expect(h.r >= surf.r);
    }
}

test "chrome_button: the glyph keeps one colour through rest, hover, pressed and active" {
    for (surfaces()) |surf| {
        const rest = spec(.{ .surface = .{ .color = surf } }, bigBox(), 1.0).ink;
        for ([_]State{ .hover, .pressed, .active }) |st| {
            try testing.expectEqual(rest, spec(.{ .state = st, .surface = .{ .color = surf } }, bigBox(), 1.0).ink);
        }
    }
}

test "chrome_button: glyph contrast >= 3:1 on the rest surface and on every fill, light and dark" {
    for (surfaces()) |surf| {
        const ink = inkOn(surf);
        try testing.expect(ratio(ink, surf) >= 3.0);
        for ([_]State{ .hover, .pressed, .active }) |st| {
            try testing.expect(ratio(ink, fillColor(surf, st).?) >= 3.0);
        }
    }
}

test "chrome_button: the rest glyph is the secondary ink, never brighter than the primary text" {
    for (surfaces()) |surf| {
        const ink = inkOn(surf);
        const text = chrome_theme.textOn(surf);
        try testing.expect(ratio(ink, surf) <= ratio(text, surf) + 0.01);
    }
}

test "chrome_button: disabled ink sits 40% toward the surface" {
    for (surfaces()) |surf| {
        const d = disabledInkOn(surf);
        try testing.expectEqual(color_math.mix(inkOn(surf), surf, 0.4), d);
        try testing.expect(ratio(d, surf) < ratio(inkOn(surf), surf));
    }
}

test "chrome_button: focus is a 2 DIP accent ring 1 DIP inside the painted square" {
    for (scales) |s| {
        const sp = spec(.{ .focused = true, .surface = .{ .color = chrome_theme.surface_dark } }, bigBox(), s);
        const r = sp.ring.?;
        try testing.expectEqual(@as(i32, @intFromFloat(@round(2.0 * s))), r.width);
        try testing.expect(r.rect.left > sp.square.left and r.rect.right < sp.square.right);
        try testing.expect(ratio(r.color, chrome_theme.surface_dark) >= 3.0);
        try testing.expect(spec(.{ .surface = .{ .color = chrome_theme.surface_dark } }, bigBox(), s).ring == null);
    }
}

test "chrome_button: buttons that already met the rule do not change - the strip's + on the default dark bar" {
    // Before T4549 the strip's "+", chevron and menu painted the palette's
    // `text_secondary` glyph and a `fillDelta(state, true)` fill off the bar.
    // On a dark bar the shared button must produce exactly those colours.
    const pal = chrome_theme.resolve(chrome_theme.surface_dark, chrome_theme.default_accent);
    try testing.expectEqual(pal.text_secondary, inkOn(pal.bar));
    for ([_]State{ .hover, .pressed, .active }) |st| {
        const old_delta = icon_button.fillDelta(st.iconState(), true);
        try testing.expectEqual(shade(pal.bar, old_delta), fillColor(pal.bar, st).?);
    }
}

test "chrome_button: litFill rests on its base and lights with the icon button's strength" {
    for (surfaces()) |surf| {
        const base: Rgb = .{ .r = 0x80, .g = 0x40, .b = 0x30 };
        try testing.expectEqual(base, litFill(base, surf, .normal, .away_from_surface));
        try testing.expectEqual(base, litFill(base, surf, .disabled, .away_from_surface));
        for ([_]State{ .hover, .pressed, .active }) |st| {
            // Same delta, same direction as the icon button's own fill on that surface.
            const want = icon_button.fillDelta(st.iconState(), dark(surf));
            try testing.expectEqual(shade(base, want), litFill(base, surf, st, .away_from_surface));
            // Darker always darkens, whatever the surface.
            try testing.expectEqual(shade(base, -@as(i32, @intCast(@abs(want)))), litFill(base, surf, st, .darker));
        }
    }
}

test "chrome_button: fromIconState is the identity on the states both have" {
    for ([_]icon_button.State{ .normal, .hover, .pressed, .active }) |s| {
        try testing.expectEqual(s, fromIconState(s).iconState());
    }
}

test "chrome_button: the square is centered in the site's box and clamps to a small one" {
    const sp = spec(.{ .surface = .{ .color = chrome_theme.surface_dark } }, .{ .left = 10, .top = 0, .right = 50, .bottom = 40 }, 1.0);
    try testing.expectEqual(@as(i32, 28), sp.square.width());
    try testing.expectEqual(@as(i32, 30), @divTrunc(sp.square.left + sp.square.right, 2));
    const small = spec(.{ .surface = .{ .color = chrome_theme.surface_dark } }, .{ .left = 0, .top = 0, .right = 20, .bottom = 20 }, 1.0);
    try testing.expectEqual(@as(i32, 20), small.square.width());
}
