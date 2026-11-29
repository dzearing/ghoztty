//! The tint a pane takes while its sidebar row is under the pointer, on GTK,
//! the pure half (T3823, Linux L10g; docs/reference/pane-sidebar.md "Rows and
//! tiles"; Mac `PaneSidebarHover` / `PaneSidebarHoverTint`, win32 T2278).
//!
//! Hovering a pane's row or rail tile washes that pane in its own hue - 10%
//! over the whole pane, a 2 px rim at 45% along its edge - faded in over
//! 0.12 s and back out over 0.2 s, so the sidebar says which pane an icon is.
//! The colours, the curve and the timings are win32's `pane_hue.zig`, which
//! is Mac's draw for draw; what is decided here is which row tints a pane,
//! the fade's bookkeeping, and the paint's two colours and corner radius.
//! `PaneSidebar.zig` picks the pane, `class/surface.zig` paints it over its
//! own children in its snapshot (so a banner and a viewer page are covered
//! too, inside the card's rounded clip).
//!
//! No GTK imports, so the tests run in the `none` lane.
const std = @import("std");
const testing = std.testing;
const pane_hue = @import("../win32/pane_hue.zig");
const color_math = @import("../win32/color_math.zig");
const pane_style = @import("pane_style.zig");

pub const Rgb = color_math.Rgb;

/// What a hovered row is, as far as the tint cares.
pub const RowKind = enum {
    /// A pane's row or rail tile (`PaneSidebar.RowKind.pane`).
    pane,
    /// Anything else: a window header or tile, a project header, the
    /// Ungrouped header, the rail's +, the tray's head.
    other,
};

/// Whether hovering this row tints its pane (win32 `tintedItem`, Mac
/// `PaneSidebarHover`): only a pane's row, and only one on screen - a
/// stashed pane has no card to wash. While a pane is dragged (Mac
/// `HoverTrackingView.isHeld`, T2424) no row tints anything.
pub fn tints(kind: RowKind, stashed: bool, held: bool) bool {
    return kind == .pane and !stashed and !held;
}

/// The pane's colour (`pane_hue.color`): its golden-ratio hue by its place
/// in its tab's tree, light and soft on a dark theme, deeper on a light one.
pub fn color(tree_index: usize, dark: bool) Rgb {
    return pane_hue.color(tree_index, dark);
}

/// An RGBA in 0..1, what `gtk_snapshot_append_*` takes.
pub const Rgba = struct { r: f32, g: f32, b: f32, a: f32 };

fn rgba(c: Rgb, a: f64) Rgba {
    return .{
        .r = @as(f32, @floatFromInt(c.r)) / 255.0,
        .g = @as(f32, @floatFromInt(c.g)) / 255.0,
        .b = @as(f32, @floatFromInt(c.b)) / 255.0,
        .a = @floatCast(a),
    };
}

/// The wash over the whole pane (Mac `fill(color.opacity(0.1))`).
pub fn wash(c: Rgb) Rgba {
    return rgba(c, pane_hue.wash_alpha);
}

/// The rim stroked over the wash along the edge (Mac
/// `strokeBorder(color.opacity(0.45), lineWidth: 2)`).
pub fn rim(c: Rgb) Rgba {
    return rgba(c, pane_hue.rim_alpha);
}

/// The rim's width in logical px: GTK scales the snapshot itself.
pub const rim_px: f32 = pane_hue.rim_dip;

/// The tint follows the pane's own shape: the card's rounded corners in the
/// elevated style, square when flat.
pub fn radius(style: pane_style.Style) f32 {
    return if (pane_style.hasDesk(style)) @floatFromInt(pane_style.card_radius) else 0;
}

/// The fade's state: the whole tint's opacity (0..255) eased from `from`
/// toward `to`, started at `t0_ms`. A fade that reverses part-way starts from
/// wherever the last one got to, as SwiftUI retargets a running animation.
pub const Fade = struct {
    from: u8 = 0,
    to: u8 = 0,
    t0_ms: i64 = 0,

    pub const on: u8 = 255;
    pub const off: u8 = 0;

    /// Head for `to` from now. False when it already was (nothing to start).
    pub fn retarget(self: *Fade, to: u8, now_ms: i64) bool {
        if (self.to == to) return false;
        self.from = self.at(now_ms);
        self.to = to;
        self.t0_ms = now_ms;
        return true;
    }

    /// The opacity at `now_ms`.
    pub fn at(self: Fade, now_ms: i64) u8 {
        return pane_hue.fadeAlpha(self.from, self.to, now_ms - self.t0_ms);
    }

    /// The fade has landed: no more frames to draw.
    pub fn settled(self: Fade, now_ms: i64) bool {
        return self.at(now_ms) == self.to;
    }

    /// Whether the pane is heading for (or at) the tint.
    pub fn wanted(self: Fade) bool {
        return self.to != off;
    }
};

test "pane hover tint: only an on-screen pane's row tints, and nothing mid-drag" {
    try testing.expect(tints(.pane, false, false));
    // A window header or tile, a project header, the tray head: no pane.
    try testing.expect(!tints(.other, false, false));
    // A stashed pane has no card to wash.
    try testing.expect(!tints(.pane, true, false));
    // A pane drag holds every hover (Mac 6bd2962eb, win32 T2424).
    try testing.expect(!tints(.pane, false, true));
}

test "pane hover tint: the colours are the pane's hue at Mac's 10% and 45%" {
    const c = color(0, true);
    try testing.expectEqual(pane_hue.color(0, true), c);
    // Neighbours never come out alike.
    try testing.expect(!std.meta.eql(color(0, true), color(1, true)));
    // Dark and light themes differ.
    try testing.expect(!std.meta.eql(color(2, true), color(2, false)));
    const w = wash(.{ .r = 255, .g = 0, .b = 51 });
    try testing.expectApproxEqAbs(@as(f32, 1), w.r, 1e-6);
    try testing.expectApproxEqAbs(@as(f32, 0), w.g, 1e-6);
    try testing.expectApproxEqAbs(@as(f32, 0.2), w.b, 1e-6);
    try testing.expectApproxEqAbs(@as(f32, 0.1), w.a, 1e-6);
    try testing.expectApproxEqAbs(@as(f32, 0.45), rim(.{ .r = 0, .g = 0, .b = 0 }).a, 1e-6);
    try testing.expectEqual(@as(f32, 2), rim_px);
}

test "pane hover tint: rounded like the card when elevated, square when flat" {
    try testing.expectEqual(@as(f32, 11), radius(.elevated));
    try testing.expectEqual(@as(f32, 0), radius(.flat));
}

test "pane hover tint: fades in over 0.12 s and out over 0.2 s, eased" {
    var f: Fade = .{};
    try testing.expect(!f.wanted());
    try testing.expectEqual(@as(u8, 0), f.at(0));
    // Re-asking for where it is starts nothing.
    try testing.expect(!f.retarget(Fade.off, 0));

    try testing.expect(f.retarget(Fade.on, 1000));
    try testing.expect(f.wanted());
    try testing.expectEqual(@as(u8, 0), f.at(1000));
    const mid = f.at(1060);
    try testing.expect(mid > 0 and mid < 255);
    // easeOut: past halfway at half time.
    try testing.expect(mid > 128);
    try testing.expect(!f.settled(1100));
    try testing.expectEqual(@as(u8, 255), f.at(1120));
    try testing.expect(f.settled(1120));

    try testing.expect(f.retarget(Fade.off, 2000));
    try testing.expect(!f.wanted());
    try testing.expect(f.at(2120) > 0); // out is slower than in
    try testing.expectEqual(@as(u8, 0), f.at(2200));
}

test "pane hover tint: a fade reversed part-way starts from where it got to" {
    var f: Fade = .{};
    _ = f.retarget(Fade.on, 0);
    const got = f.at(40);
    try testing.expect(got > 0 and got < 255);
    try testing.expect(f.retarget(Fade.off, 40));
    // No jump: the fade out begins at the opacity the fade in reached.
    try testing.expectEqual(got, f.at(40));
    try testing.expect(f.at(100) < got);
}
