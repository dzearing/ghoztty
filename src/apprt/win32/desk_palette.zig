//! The colours of one window's gradient desk in the elevated pane style
//! (T1831 ocean, T1832 per-window variants; Mac `PaneDeskPalette` /
//! `PaneDeskVariant` / `PaneDesk` in `PaneElevation.swift`, main fe3f7c8da,
//! a516200d2, 5ba797c8c, a34653b2a, b4a3216cc).
//!
//! Two looks:
//!
//!   * `pools` - the default "ocean": a blue pool at the top-leading corner and
//!     a teal one at the bottom-trailing corner over a slate base.
//!   * `spotlight` - a window's OWN gradient (`+new-window --color=random`, or
//!     a window opened by hand): one random hue from the whole wheel, lit by a
//!     soft elliptical spotlight from just above the top centre, the base
//!     grading darker toward the bottom-trailing corner on a dark theme
//!     (lighter on a light one), where a dim pool of the COMPLEMENTARY hue
//!     lights it.
//!
//! A variant is a SEED, and its palette is derived per theme, so a window keeps
//! its character across a light/dark switch and across a session restore. The
//! derivation is Mac's, draw for draw, through the same SplitMix64 - so one
//! seed is one gradient on both platforms, and a layout restored across
//! machines keeps its look.
//!
//! Pure maths, no OS imports, so the tests run in every app-runtime lane.

const std = @import("std");
const testing = std.testing;
const color_math = @import("color_math.zig");

pub const Rgbf = struct {
    r: f32,
    g: f32,
    b: f32,

    pub fn fromHsb(hue_deg: f64, s: f64, b: f64) Rgbf {
        const c = color_math.hsbToRgb(.{ .h = hue_deg / 360.0, .s = s, .b = b });
        return .{
            .r = @floatFromInt(c.r),
            .g = @floatFromInt(c.g),
            .b = @floatFromInt(c.b),
        };
    }

    pub fn lerp(a: Rgbf, b: Rgbf, t: f32) Rgbf {
        return .{
            .r = a.r + (b.r - a.r) * t,
            .g = a.g + (b.g - a.g) * t,
            .b = a.b + (b.b - a.b) * t,
        };
    }

    pub fn pack(c: Rgbf) u32 {
        return packRgb(chan(c.r), chan(c.g), chan(c.b));
    }

    pub fn unpack(p: u32) Rgbf {
        return .{
            .r = @floatFromInt((p >> 16) & 0xFF),
            .g = @floatFromInt((p >> 8) & 0xFF),
            .b = @floatFromInt(p & 0xFF),
        };
    }
};

fn chan(v: f32) u8 {
    return @intFromFloat(std.math.clamp(@round(v), 0, 255));
}

/// A 32bpp top-down DIB pixel (`BI_RGB`): 0x00RRGGBB.
pub fn packRgb(r: u8, g: u8, b: u8) u32 {
    return (@as(u32, r) << 16) | (@as(u32, g) << 8) | b;
}

// ---------------------------------------------------------------------------
// Coverage (T1852). A pixel of the desk composite carries, in its otherwise
// unused alpha byte, how much of the DESK the layers painted over it hide: 0
// for bare desk, 255 under a card, in between under a shadow, a glow, a light
// or an antialiased corner. An opaque window ignores the byte; a translucent
// one needs it to give the desk `background-opacity` while the cards stay
// what they are (`translucentPixel`) - Mac's `PaneDesk` takes `.opacity`, the
// card's base does not.

/// The coverage of `p`, 0..1.
pub fn coverage(p: u32) f32 {
    return @as(f32, @floatFromInt(p >> 24)) / 255;
}

/// `rgb` (alpha byte ignored) with coverage `c`.
pub fn withCoverage(rgb: u32, c: f32) u32 {
    const a: u32 = @intFromFloat(@round(std.math.clamp(c, 0, 1) * 255));
    return (rgb & 0x00FF_FFFF) | (a << 24);
}

/// The coverage after a layer of opacity `a` is laid over a pixel already
/// covered `c`: source-over, the way the colour itself is lerped.
pub fn coverOver(c: f32, a: f32) f32 {
    return a + c * (1 - a);
}

/// One composite pixel as a translucent window shows it: premultiplied, with
/// the desk under it at `opacity` (0..255) and everything painted over the
/// desk kept at its own strength.
///
/// `comp` is the composite over an OPAQUE desk - `(1-c)*desk + layers` per
/// channel, coverage `c` in its alpha byte - and `desk` the bare desk pixel.
/// Over a desk at opacity o the same layers give `(1-c)*o*desk + layers`,
/// i.e. `comp - (1-c)*(1-o)*desk`, and alpha `c + (1-c)*o`. Bare desk comes
/// out as `o*desk` at alpha o; a card pixel unchanged at alpha 255.
pub fn translucentPixel(comp: u32, desk: u32, opacity: u8) u32 {
    const k: u32 = 255 - (comp >> 24); // how much desk shows, 0..255
    const o: u32 = opacity;
    const alpha: u32 = (comp >> 24) + (k * o + 127) / 255;
    const t: u32 = k * (255 - o); // 0..65025
    var out: u32 = alpha << 24;
    inline for (.{ 16, 8, 0 }) |sh| {
        const cv: u32 = (comp >> sh) & 0xFF;
        const dv: u32 = (desk >> sh) & 0xFF;
        const sub: u32 = (t * dv + 32512) / 65025;
        // Premultiplied: a channel never exceeds its alpha. A blend that was
        // not a plain lerp (the glass mix is linear-light) can leave a hair
        // over; clamp rather than wrap.
        const v: u32 = @min(cv -| sub, alpha);
        out |= v << sh;
    }
    return out;
}

/// `translucentPixel` over a whole row span: `out[i]` from `comp[i]`/`desk[i]`.
pub fn translucentSpan(out: []u32, comp: []const u32, desk: []const u32, opacity: u8) void {
    for (out, comp, desk) |*o, c, d| o.* = translucentPixel(c, d, opacity);
}

/// One pixel of a GDI-painted child that sits on the desk - the pane sidebar
/// (T1905) - as a translucent window shows it. `ref` is the pixel with
/// nothing painted over the material: the desk composite, coverage in its
/// alpha byte (the bare desk, coverage 0, where there is no material). A pixel
/// the painter left alone is `translucentPixel` of it, so the column's slice
/// of the desk takes `opacity` exactly as the grid's does and its card keeps
/// its own strength. One the painter touched (a row, its text, the edge bar)
/// is opaque: GDI ink carries no coverage, and a row is part of the card.
pub fn translucentPainted(px: u32, ref: u32, desk: u32, opacity: u8) u32 {
    if ((px ^ ref) & 0x00FF_FFFF != 0) return px | 0xFF00_0000;
    return translucentPixel(ref, desk, opacity);
}

/// `background-opacity` as the byte `translucentPixel` takes.
pub fn opacityByte(opacity: f64) u8 {
    return @intFromFloat(@round(std.math.clamp(opacity, 0, 1) * 255));
}

test "T1852: bare desk takes the opacity, a card keeps its own colour" {
    const desk: u32 = packRgb(200, 100, 50);
    // Bare desk (coverage 0) at 50%: premultiplied half, alpha 128.
    const bare = translucentPixel(desk, desk, 128);
    try testing.expectEqual(@as(u32, 128), bare >> 24);
    try testing.expectEqual(@as(u32, 100), (bare >> 16) & 0xFF);
    try testing.expectEqual(@as(u32, 50), (bare >> 8) & 0xFF);
    try testing.expectEqual(@as(u32, 25), bare & 0xFF);
    // A card pixel (coverage 255) is the card, opaque, whatever the desk.
    const card = withCoverage(packRgb(30, 30, 30), 1);
    try testing.expectEqual(@as(u32, 0xFF1E1E1E), translucentPixel(card, desk, 128));
    // An opaque desk changes nothing but the alpha byte.
    try testing.expectEqual(desk | 0xFF00_0000, translucentPixel(desk, desk, 255));
}

test "T1852: a half-covered pixel composites like a layer over a translucent desk" {
    // Black at 50% over white desk: opaque composite 128 grey, coverage 0.5.
    const desk: u32 = packRgb(255, 255, 255);
    const comp = withCoverage(packRgb(128, 128, 128), 0.5);
    // Over the desk at 0 opacity only the black layer is left: alpha 0.5 of
    // black, premultiplied 0.
    const px0 = translucentPixel(comp, desk, 0);
    try testing.expectEqual(@as(u32, 128), px0 >> 24);
    try testing.expect((px0 & 0xFF) <= 1);
    // At 50%: alpha 0.5 + 0.5*0.5 = 0.75, colour 0.5*0.5*255 = 64.
    const px = translucentPixel(comp, desk, 128);
    try testing.expect(@abs(@as(i32, @intCast(px >> 24)) - 191) <= 1);
    try testing.expect(@abs(@as(i32, @intCast(px & 0xFF)) - 64) <= 1);
    // Never a channel above its alpha (premultiplied invariant).
    try testing.expect((px & 0xFF) <= (px >> 24));
}

test "T1905: a GDI-painted column's desk slice takes the opacity, its card and ink stay opaque" {
    const desk: u32 = packRgb(200, 100, 50);
    // Bare desk the painter left alone: exactly the grid desk's pixel.
    try testing.expectEqual(translucentPixel(desk, desk, 128), translucentPainted(desk, desk, desk, 128));
    // Card material (coverage 255) untouched: the card, opaque.
    const card = withCoverage(packRgb(30, 30, 30), 1);
    try testing.expectEqual(@as(u32, 0xFF1E1E1E), translucentPainted(card & 0x00FF_FFFF, card, desk, 128));
    // A shadow pixel (coverage 0.5) composites like the grid desk's shadow.
    const shadow = withCoverage(packRgb(100, 50, 25), 0.5);
    try testing.expectEqual(translucentPixel(shadow, desk, 128), translucentPainted(shadow & 0x00FF_FFFF, shadow, desk, 128));
    // GDI ink over bare desk (alpha byte zeroed by GDI): opaque ink, never
    // see-through - the pre-T1905 symptom.
    const ink: u32 = packRgb(230, 230, 230);
    try testing.expectEqual(ink | 0xFF00_0000, translucentPainted(ink, desk, desk, 128));
    // The alpha byte of the painted pixel is ignored: GDI may leave anything.
    try testing.expectEqual(translucentPixel(desk, desk, 128), translucentPainted(desk | 0x4200_0000, desk, desk, 128));
}

test "T1852: coverage accumulates source-over" {
    try testing.expectEqual(@as(f32, 0.5), coverOver(0, 0.5));
    try testing.expectEqual(@as(f32, 0.75), coverOver(0.5, 0.5));
    try testing.expectEqual(@as(f32, 1), coverOver(0.3, 1));
    try testing.expectEqual(@as(u32, 0xFF), withCoverage(0x00123456, 1) >> 24);
    try testing.expectEqual(@as(f32, 1), coverage(0xFF00_0000));
}

pub const Look = union(enum) {
    /// A pool of colour at the top-leading corner and another at the
    /// bottom-trailing one; each reach is a fraction of the window's longer
    /// side. (Ocean.)
    pools: struct { lead: Rgbf, trail: Rgbf, lead_reach: f32, trail_reach: f32 },
    /// A spotlight from just above the top centre, and a dim pool of the
    /// complementary hue lighting the bottom-trailing corner. (A variant.)
    spotlight: struct { light: Rgbf, accent: Rgbf },
};

pub const Palette = struct {
    /// The base the look sits on, from its top-leading end to its far end.
    base_start: Rgbf,
    base_end: Rgbf,
    look: Look,

    /// Mac `PaneDeskPalette.ocean(isLight:)`, value for value.
    pub fn ocean(is_light: bool) Palette {
        if (is_light) return .{
            .base_start = Rgbf.fromHsb(206, 0.04, 0.98),
            .base_end = Rgbf.fromHsb(198, 0.03, 0.96),
            .look = .{ .pools = .{
                .lead = Rgbf.fromHsb(205, 0.16, 0.97),
                .trail = Rgbf.fromHsb(171, 0.14, 0.93),
                .lead_reach = 0.75,
                .trail_reach = 0.65,
            } },
        };
        return .{
            .base_start = Rgbf.fromHsb(213, 0.50, 0.14),
            .base_end = Rgbf.fromHsb(213, 0.39, 0.11),
            .look = .{ .pools = .{
                .lead = Rgbf.fromHsb(205, 0.73, 0.42),
                .trail = Rgbf.fromHsb(177, 0.77, 0.35),
                .lead_reach = 0.75,
                .trail_reach = 0.65,
            } },
        };
    }

    /// The palette a window draws: its own variant's, or the ocean.
    pub fn forWindow(variant: ?Variant, is_light: bool) Palette {
        return if (variant) |v| v.palette(is_light) else ocean(is_light);
    }

    /// The desk's colour at a point of a `w` x `h` window - SwiftUI's stack
    /// for each look. A gradient to `.clear` is a premultiplied fade, which
    /// over an opaque base is a plain mix by the remaining alpha.
    pub fn at(self: Palette, x: f32, y: f32, w: f32, h: f32) Rgbf {
        const reach = @max(w, h);
        switch (self.look) {
            .pools => |p| {
                // A linear base from (0.2w, 0) to (0.8w, h), then the pools.
                var c = Rgbf.lerp(self.base_start, self.base_end, linearT(x, y, 0.2 * w, 0, 0.8 * w, h));
                const lead_r = @max(reach * p.lead_reach, 1);
                c = Rgbf.lerp(c, p.lead, 1 - @min(@sqrt(x * x + y * y) / lead_r, 1));
                const tx = w - x;
                const ty = h - y;
                const trail_r = @max(reach * p.trail_reach, 1);
                return Rgbf.lerp(c, p.trail, 1 - @min(@sqrt(tx * tx + ty * ty) / trail_r, 1));
            },
            .spotlight => |s| {
                // A linear base from the top-leading corner to the far one.
                var c = Rgbf.lerp(self.base_start, self.base_end, linearT(x, y, 0, 0, w, h));
                // `EllipticalGradient(center: (0.5, -0.1), endRadiusFraction:
                // 0.95)`: an ellipse fitted to the window, so the light
                // spreads wide across the top and only part way down.
                const ex = (x - 0.5 * w) / @max(0.5 * w, 1);
                const ey = (y + 0.1 * h) / @max(0.5 * h, 1);
                c = Rgbf.lerp(c, s.light, threeStopAlpha(@sqrt(ex * ex + ey * ey) / 0.95, 0.45));
                // The complementary corner light: `RadialGradient` from the
                // bottom-trailing corner out to 0.6 of the longer side.
                const tx = w - x;
                const ty = h - y;
                const accent_r = @max(reach * 0.6, 1);
                return Rgbf.lerp(c, s.accent, threeStopAlpha(@sqrt(tx * tx + ty * ty) / accent_r, 0.35));
            },
        }
    }

    /// `at` along one row, packed (T2521): pixel `i` of `out` is
    /// `at(clamp(x0 + i, 0, w), clamp(y, 0, h), w, h).pack()`, eight at a
    /// time. A glass head band evaluates the desk under every pixel on every
    /// resize step, and one pixel at a time it was most of the viewer nav
    /// bar's paint. Every lane does the scalar's exact operations in the
    /// scalar's order, so the answer is the same bits `at` gives - which is
    /// what keeps a band painted this way seamless against a sheet painted
    /// the other.
    pub fn atRow(self: Palette, out: []u32, x0: f32, y: f32, w: f32, h: f32) void {
        atRowLanes(self, out, x0, y, w, h);
    }
};

/// Lanes per step of `atRow`.
const row_lanes = 8;
const RowV = @Vector(row_lanes, f32);

/// `Palette.atRow`, `row_lanes` pixels per step.
fn atRowLanes(self: Palette, out: []u32, x0: f32, y: f32, w: f32, h: f32) void {
    const yc = std.math.clamp(y, 0, h);
    var i: usize = 0;
    var base: RowV = undefined;
    inline for (0..row_lanes) |k| base[k] = @floatFromInt(k);
    while (i + row_lanes <= out.len) : (i += row_lanes) {
        const fi: f32 = @floatFromInt(i);
        const x = @max(@as(RowV, @splat(0)), @min(@as(RowV, @splat(x0)) + (@as(RowV, @splat(fi)) + base), @as(RowV, @splat(w))));
        const c = atLanes(self, x, @splat(yc), w, h);
        out[i..][0..row_lanes].* = packLanes(c);
    }
    while (i < out.len) : (i += 1) {
        const x = std.math.clamp(x0 + @as(f32, @floatFromInt(i)), 0, w);
        out[i] = self.at(x, yc, w, h).pack();
    }
}

const RgbV = struct { r: RowV, g: RowV, b: RowV };

fn lerpLanes(a: RgbV, b: Rgbf, t: RowV) RgbV {
    return .{
        .r = a.r + (@as(RowV, @splat(b.r)) - a.r) * t,
        .g = a.g + (@as(RowV, @splat(b.g)) - a.g) * t,
        .b = a.b + (@as(RowV, @splat(b.b)) - a.b) * t,
    };
}

fn splatRgb(c: Rgbf) RgbV {
    return .{ .r = @splat(c.r), .g = @splat(c.g), .b = @splat(c.b) };
}

/// `Palette.at` for `row_lanes` points, operation for operation.
fn atLanes(self: Palette, x: RowV, y: RowV, w: f32, h: f32) RgbV {
    const reach = @max(w, h);
    const one: RowV = @splat(1);
    const wv: RowV = @splat(w);
    const hv: RowV = @splat(h);
    switch (self.look) {
        .pools => |p| {
            var c = lerpLanes(splatRgb(self.base_start), self.base_end, linearTLanes(x, y, 0.2 * w, 0, 0.8 * w, h));
            const lead_r: RowV = @splat(@max(reach * p.lead_reach, 1));
            c = lerpLanes(c, p.lead, one - @min(@sqrt(x * x + y * y) / lead_r, one));
            const tx = wv - x;
            const ty = hv - y;
            const trail_r: RowV = @splat(@max(reach * p.trail_reach, 1));
            return lerpLanes(c, p.trail, one - @min(@sqrt(tx * tx + ty * ty) / trail_r, one));
        },
        .spotlight => |s| {
            var c = lerpLanes(splatRgb(self.base_start), self.base_end, linearTLanes(x, y, 0, 0, w, h));
            const ex = (x - @as(RowV, @splat(0.5 * w))) / @as(RowV, @splat(@max(0.5 * w, 1)));
            const ey = (y + @as(RowV, @splat(0.1 * h))) / @as(RowV, @splat(@max(0.5 * h, 1)));
            c = lerpLanes(c, s.light, threeStopAlphaLanes(@sqrt(ex * ex + ey * ey) / @as(RowV, @splat(0.95)), 0.45));
            const tx = wv - x;
            const ty = hv - y;
            const accent_r: RowV = @splat(@max(reach * 0.6, 1));
            return lerpLanes(c, s.accent, threeStopAlphaLanes(@sqrt(tx * tx + ty * ty) / accent_r, 0.35));
        },
    }
}

fn linearTLanes(x: RowV, y: RowV, sx: f32, sy: f32, ex: f32, ey: f32) RowV {
    const dx = ex - sx;
    const dy = ey - sy;
    const len2 = @max(dx * dx + dy * dy, 1);
    const t = ((x - @as(RowV, @splat(sx))) * @as(RowV, @splat(dx)) + (y - @as(RowV, @splat(sy))) * @as(RowV, @splat(dy))) / @as(RowV, @splat(len2));
    return @max(@as(RowV, @splat(0)), @min(t, @as(RowV, @splat(1))));
}

fn threeStopAlphaLanes(t: RowV, mid: f32) RowV {
    const zero: RowV = @splat(0);
    const one: RowV = @splat(1);
    const half: RowV = @splat(0.5);
    const m: RowV = @splat(mid);
    const near = one - (one - m) * (t / half);
    const far = m * (one - (t - half) / half);
    const inner = @select(f32, t < half, near, far);
    return @select(f32, t >= one, zero, @select(f32, t <= zero, one, inner));
}

fn packLanes(c: RgbV) @Vector(row_lanes, u32) {
    const U = @Vector(row_lanes, u32);
    const r: U = @bitCast(chanLanes(c.r));
    const g: U = @bitCast(chanLanes(c.g));
    const b: U = @bitCast(chanLanes(c.b));
    return (r << @splat(16)) | (g << @splat(8)) | b;
}

const RowI = @Vector(row_lanes, i32);

/// `clamp(@round(v), 0, 255)` per lane, in operations the shipped x86-64
/// baseline has (T2695). The release builds target plain x86-64 - SSE2, no
/// SSE4.1 - where a vector `@round` and a float-to-unsigned convert are
/// emulated lane by lane, and that alone was ~60% of `atRow` there: a viewer's
/// glass sheet, laid under its whole client on every resize step, cost ~3 ms
/// of a step in a release build. Clamping first is the same answer, because
/// `@round` is monotone and fixes 0 and 255; on [0, 255] truncation is a
/// signed convert, the fraction it leaves is exact, and rounding half away
/// from zero is "up when that fraction is at least a half" - the same bits as
/// `@round` (T2695's tests, and an exhaustive sweep of every f32 in range).
fn chanLanes(v: RowV) RowI {
    const c = @max(@as(RowV, @splat(0)), @min(v, @as(RowV, @splat(255))));
    const t: RowI = @intFromFloat(c);
    const frac = c - @as(RowV, @floatFromInt(t));
    return t + @select(i32, frac >= @as(RowV, @splat(0.5)), @as(RowI, @splat(1)), @as(RowI, @splat(0)));
}

/// What `chanLanes` replaced, one value at a time: the reference its tests
/// hold it to.
fn chanScalar(v: f32) i32 {
    return @intFromFloat(@max(0, @min(@round(v), 255)));
}

test "T2695: chanLanes is clamp(@round) at every halfway point and its neighbours" {
    var k: i32 = -3;
    while (k <= 258) : (k += 1) {
        const mid: f32 = @as(f32, @floatFromInt(k)) + 0.5;
        const bits: i32 = @bitCast(mid);
        var d: i32 = -6;
        while (d <= 6) : (d += 1) {
            var vals: RowV = undefined;
            inline for (0..row_lanes) |i| vals[i] = @bitCast(bits + d * @as(i32, row_lanes) + @as(i32, i));
            const got = chanLanes(vals);
            inline for (0..row_lanes) |i| try std.testing.expectEqual(chanScalar(vals[i]), got[i]);
        }
    }
    // Both ends, the values just under a half that `x + 0.5` would round up,
    // and what is outside the range altogether.
    const odd = [_]f32{ 0, -0.0, 0.49999997, 0.5, 254.49998, 254.5, 255, 255.49998, 255.5, 1e9, -1e9, std.math.floatMin(f32), -0.5, -0.49999997 };
    for (odd) |x| {
        const got = chanLanes(@splat(x));
        try std.testing.expectEqual(chanScalar(x), got[0]);
    }
}

test "T2695: chanLanes is clamp(@round) over a random sweep" {
    var prng = std.Random.DefaultPrng.init(0x2695);
    const r = prng.random();
    for (0..20000) |_| {
        var vals: RowV = undefined;
        inline for (0..row_lanes) |i| vals[i] = r.float(f32) * 280 - 12;
        const got = chanLanes(vals);
        inline for (0..row_lanes) |i| try std.testing.expectEqual(chanScalar(vals[i]), got[i]);
    }
}

/// Where (x, y) projects onto the gradient line from (sx, sy) to (ex, ey),
/// clamped to 0...1.
fn linearT(x: f32, y: f32, sx: f32, sy: f32, ex: f32, ey: f32) f32 {
    const dx = ex - sx;
    const dy = ey - sy;
    const len2 = @max(dx * dx + dy * dy, 1);
    return std.math.clamp(((x - sx) * dx + (y - sy) * dy) / len2, 0, 1);
}

/// The alpha of SwiftUI's `[c, c.opacity(mid), .clear]` at gradient position
/// `t`: three evenly spaced stops, linear between them.
fn threeStopAlpha(t: f32, mid: f32) f32 {
    if (t >= 1) return 0;
    if (t <= 0) return 1;
    if (t < 0.5) return 1 - (1 - mid) * (t / 0.5);
    return mid * (1 - (t - 0.5) / 0.5);
}

/// A window's own gradient, as the seed it is derived from (Mac
/// `PaneDeskVariant`). Zero is not a seed Mac ever draws (`1...UInt64.max`).
pub const Variant = struct {
    seed: u64,

    pub fn random() Variant {
        return .{ .seed = std.crypto.random.intRangeAtMost(u64, 1, std.math.maxInt(u64)) };
    }

    /// Mac `PaneDeskVariant.palette(isLight:)`, draw for draw: the draws are
    /// made in the order Swift evaluates the initializer's arguments, so the
    /// same seed is the same gradient on both platforms.
    pub fn palette(self: Variant, is_light: bool) Palette {
        var rng: SplitMix64 = .{ .state = self.seed };
        // A hue from the whole wheel for everything except the corner light,
        // which takes its complement (a NEIGHBOURING second hue read as
        // duo-toned; the complement, dim and in one corner, reads as light
        // from elsewhere).
        const degrees = rng.pick(0, 360);
        const complement = @mod(degrees + 180, 360);

        if (is_light) {
            // A tinted near-white, brightening toward the top centre and
            // getting LIGHTER toward the bottom-trailing corner, which the
            // complement faintly colours.
            const start = rng.pick(0.93, 0.945);
            const start_sat = rng.pick(0.07, 0.10);
            const end_sat = rng.pick(0.02, 0.04);
            const end_bright = start + rng.pick(0.035, 0.045);
            const light_sat = rng.pick(0.02, 0.04);
            const accent_sat = rng.pick(0.10, 0.15);
            const accent_bright = rng.pick(0.96, 0.99);
            return .{
                .base_start = Rgbf.fromHsb(degrees, start_sat, start),
                .base_end = Rgbf.fromHsb(degrees, end_sat, end_bright),
                .look = .{ .spotlight = .{
                    .light = Rgbf.fromHsb(degrees, light_sat, 1.0),
                    .accent = Rgbf.fromHsb(complement, accent_sat, accent_bright),
                } },
            };
        }
        // A deep slate of the hue, lit from the top centre and getting DARKER
        // toward the bottom-trailing corner, where the complement glows dimly:
        // well under the spotlight, a little over the base.
        const start = rng.pick(0.15, 0.18);
        const start_sat = rng.pick(0.38, 0.50);
        const end_sat = rng.pick(0.35, 0.45);
        const end_bright = start - rng.pick(0.07, 0.09);
        const light_sat = rng.pick(0.30, 0.42);
        const light_bright = rng.pick(0.40, 0.48);
        const accent_sat = rng.pick(0.40, 0.55);
        const accent_bright = rng.pick(0.22, 0.28);
        return .{
            .base_start = Rgbf.fromHsb(degrees, start_sat, start),
            .base_end = Rgbf.fromHsb(degrees, end_sat, end_bright),
            .look = .{ .spotlight = .{
                .light = Rgbf.fromHsb(degrees, light_sat, light_bright),
                .accent = Rgbf.fromHsb(complement, accent_sat, accent_bright),
            } },
        };
    }

    /// The gradient a window opened BY HAND (Ctrl+Shift+N, the New Window
    /// menu item or palette command) starts with - Mac
    /// `PaneDeskVariant.forNewWindow(_:style:gradient:)` (92ab0c9f1, T2589).
    /// `macos-window-gradient = random` (the default) gives it its own random
    /// gradient, the same as `+new-window --color=random`; `ocean` leaves it
    /// on the shared ocean desk (null). The flat style has no desk to vary, so
    /// it is null there whatever the key says. Programmatic (`--color`), moved
    /// and restored windows never ask: they keep their color or persisted
    /// seed either way.
    pub fn forNewWindow(style: Style, gradient: NewWindowGradient) ?Variant {
        if (style != .elevated) return null;
        return switch (gradient) {
            .random => random(),
            .ocean => null,
        };
    }

    /// `macos-pane-style`, mirrored here so this module stays pure.
    pub const Style = enum { elevated, flat };
    /// `macos-window-gradient`, mirrored here so this module stays pure.
    pub const NewWindowGradient = enum { random, ocean };
};

/// Mac's `SplitMix64`, so a variant's palette is the same every time it is
/// derived, on every machine.
pub const SplitMix64 = struct {
    state: u64,

    pub fn next(self: *SplitMix64) u64 {
        self.state +%= 0x9E37_79B9_7F4A_7C15;
        var z = self.state;
        z = (z ^ (z >> 30)) *% 0xBF58_476D_1CE4_E5B9;
        z = (z ^ (z >> 27)) *% 0x94D0_49BB_1331_11EB;
        return z ^ (z >> 31);
    }

    /// A uniform value in 0..<1.
    pub fn nextUnit(self: *SplitMix64) f64 {
        return @as(f64, @floatFromInt(self.next() >> 11)) / @as(f64, 1 << 53);
    }

    fn pick(self: *SplitMix64, lo: f64, hi: f64) f64 {
        return lo + (hi - lo) * self.nextUnit();
    }
};

/// Fill a `w` x `h` buffer with the desk of a `full_w` x `full_h` window,
/// sampled at the centre of each of the buffer's pixels. The caller renders a
/// reduced-size desk and stretches it: the gradient has no detail to lose,
/// and a full-size desk recomputed on every live resize frame is the cost a
/// drag would feel.
pub fn renderDesk(buf: []u32, w: usize, h: usize, full_w: f32, full_h: f32, pal: Palette) void {
    std.debug.assert(buf.len >= w * h);
    if (w == 0 or h == 0) return;
    const fx = full_w / @as(f32, @floatFromInt(w));
    const fy = full_h / @as(f32, @floatFromInt(h));
    for (0..h) |row| {
        const y = (@as(f32, @floatFromInt(row)) + 0.5) * fy;
        for (0..w) |col| {
            const x = (@as(f32, @floatFromInt(col)) + 0.5) * fx;
            buf[row * w + col] = pal.at(x, y, full_w, full_h).pack();
        }
    }
}

/// The window's desk is rendered at 1/this of its size and upscaled
/// (`upscaleDesk`). An eighth (T2520, was a quarter) still lands within a
/// level or two of the exact gradient once both sides are a few hundred
/// pixels, and renders in a quarter of the time - it is paid on every step
/// of a window-edge drag. A smaller desk is cheap anyway and keeps a
/// quarter, since an eighth of it is too few texels for the spotlight's
/// kink (eight levels off at 333 x 97).
pub fn deskDownscale(w: usize, h: usize) usize {
    return if (@min(w, h) >= 400) 8 else 4;
}

/// Where each column (or row) of a `dst_n`-wide upscale reads from a `src_n`-wide
/// source (T2520): the left source texel and the right one's weight out of 256,
/// with source texel centres mapped to the destination's the way a stretch of
/// `0..src_n` over `0..dst_n` places them. The last texel is held, not wrapped.
fn upscaleTap(i: usize, src_n: usize, dst_n: usize) struct { at: usize, t: u32 } {
    // u = (i + 0.5) * src_n / dst_n - 0.5, in 1/256ths.
    const num: i64 = @intCast((2 * i + 1) * src_n * 256);
    const u = @divFloor(num, @as(i64, @intCast(2 * dst_n))) - 128;
    const max: i64 = @intCast((src_n - 1) * 256);
    const c = std.math.clamp(u, 0, max);
    const at: usize = @intCast(c >> 8);
    if (at + 1 >= src_n) return .{ .at = src_n - 2, .t = 256 };
    return .{ .at = at, .t = @intCast(c & 0xFF) };
}

/// `a` toward `b` by `t`/256, for 0x00RRGGBB pixels, rounded: red and blue in
/// one multiply, green in another. The weights sum to 256, so no channel
/// carries into its neighbour and the top byte stays 0.
inline fn lerpPacked(comptime T: type, a: T, b: T, t: T) T {
    const rb_mask = lanes(T, 0x00FF_00FF);
    const g_mask = lanes(T, 0x0000_FF00);
    // Wrapping operators only to spare the overflow checks: none can wrap.
    const s = lanes(T, 256) -% t;
    const rb = ((a & rb_mask) *% s +% (b & rb_mask) *% t +% lanes(T, 0x0080_0080)) >> lanes(T, 8);
    const g = ((a & g_mask) *% s +% (b & g_mask) *% t +% lanes(T, 0x0000_8000)) >> lanes(T, 8);
    return (rb & rb_mask) | (g & g_mask);
}

/// `v` in every lane of `T`, or `v` itself when `T` is a plain integer.
inline fn lanes(comptime T: type, comptime v: u32) T {
    return if (@typeInfo(T) == .vector) @splat(v) else v;
}

/// Bilinearly upscale a desk rendered small (`renderDesk` at `src_w` x `src_h`)
/// into `dst`, `dst_w` x `dst_h` 0x00RRGGBB pixels (T2520). This is what GDI's
/// `HALFTONE` stretch did for the window's desk, at a fraction of the cost: a
/// window-edge drag builds a desk at a new size on every step, and the stretch
/// and the alpha pass after it took ~3.5 ms of the ~8 ms a 120 Hz frame has.
/// Each source row is widened once (`rows` holds two of them, `2 * dst_w`
/// pixels) and every output row is a blend of the two around it, eight
/// pixels at a time. `cols` is `dst_w` taps of scratch.
pub fn upscaleDesk(
    dst: []u32,
    dst_w: usize,
    dst_h: usize,
    src: []const u32,
    src_w: usize,
    src_h: usize,
    rows: []u32,
    cols: []u32,
) void {
    std.debug.assert(src_w >= 2 and src_h >= 2);
    std.debug.assert(dst.len >= dst_w * dst_h and src.len >= src_w * src_h);
    std.debug.assert(rows.len >= 2 * dst_w and cols.len >= dst_w);
    if (dst_w == 0 or dst_h == 0) return;
    // Every index below is bounded by the lengths just checked and by
    // `upscaleTap`; the per-pixel checks were a third of the time.
    @setRuntimeSafety(false);
    // A column's tap packed as at << 9 | t (t is 0...256).
    for (cols[0..dst_w], 0..) |*c, x| {
        const tap = upscaleTap(x, src_w, dst_w);
        c.* = @as(u32, @intCast(tap.at)) << 9 | tap.t;
    }
    var wide: [2][]u32 = .{ rows[0..dst_w], rows[dst_w .. 2 * dst_w] };
    // Which source row each of `wide` holds; none yet.
    var held: [2]usize = .{ std.math.maxInt(usize), std.math.maxInt(usize) };
    const V = @Vector(8, u32);
    for (0..dst_h) |y| {
        const tap = upscaleTap(y, src_h, dst_h);
        // Widen the two source rows this output row sits between, reusing
        // whichever the last row already widened.
        for (0..2) |k| {
            const want = tap.at + k;
            const slot = if (held[0] == want) 0 else if (held[1] == want) 1 else blk: {
                // The slot the other tap does not need.
                const other = tap.at + (1 - k);
                const s: usize = if (held[0] == other) 1 else 0;
                const line = src[want * src_w ..][0..src_w];
                for (wide[s], cols[0..dst_w]) |*o, c| {
                    const at = c >> 9;
                    o.* = lerpPacked(u32, line[at], line[at + 1], c & 0x1FF);
                }
                held[s] = want;
                break :blk s;
            };
            if (slot != k) {
                std.mem.swap([]u32, &wide[0], &wide[1]);
                std.mem.swap(usize, &held[0], &held[1]);
            }
        }
        const out = dst[y * dst_w ..][0..dst_w];
        const tv: V = @splat(tap.t);
        var x: usize = 0;
        while (x + 8 <= dst_w) : (x += 8) {
            const a: V = wide[0][x..][0..8].*;
            const b: V = wide[1][x..][0..8].*;
            out[x..][0..8].* = lerpPacked(V, a, b, tv);
        }
        while (x < dst_w) : (x += 1) out[x] = lerpPacked(u32, wide[0][x], wide[1][x], tap.t);
    }
}

/// Render the part of a `full_w` x `full_h` window's desk that lies under
/// the window rect (`rx`, `ry`, `rw`, `rh`) into a `w` x `h` RGBA buffer
/// (rows top-down, alpha 255) - a glass pane's backdrop (T1833): the
/// renderer stretches it over the pane, so each texel is sampled at the
/// centre of the window area it will cover, and the pane's gradient meets
/// the desk around it without a seam.
pub fn renderDeskRegionRgba(
    out: []u8,
    w: usize,
    h: usize,
    full_w: f32,
    full_h: f32,
    rx: f32,
    ry: f32,
    rw: f32,
    rh: f32,
    pal: Palette,
) void {
    std.debug.assert(out.len >= w * h * 4);
    if (w == 0 or h == 0) return;
    const fx = rw / @as(f32, @floatFromInt(w));
    const fy = rh / @as(f32, @floatFromInt(h));
    for (0..h) |row| {
        const y = ry + (@as(f32, @floatFromInt(row)) + 0.5) * fy;
        for (0..w) |col| {
            const x = rx + (@as(f32, @floatFromInt(col)) + 0.5) * fx;
            const p = pal.at(x, y, full_w, full_h).pack();
            const i = (row * w + col) * 4;
            out[i] = @intCast((p >> 16) & 0xFF);
            out[i + 1] = @intCast((p >> 8) & 0xFF);
            out[i + 2] = @intCast(p & 0xFF);
            out[i + 3] = 255;
        }
    }
}

/// `renderDeskRegionRgba` read out of a desk that is already rendered (T1907):
/// `src` is the window's whole desk, `src_w` x `src_h` pixels of 0x00RRGGBB
/// (top-down), and each texel takes the desk pixel under its centre. Nothing
/// is evaluated, so a divider drag that re-sends both resized panes' slices
/// every mouse move pays a copy rather than the gradient twice over - and the
/// slice is the very pixels the window paints round the card, so the two
/// meet without a seam. Rect coordinates outside the desk clamp to its edge.
pub fn cropDeskRegionRgba(
    out: []u8,
    w: usize,
    h: usize,
    src: []const u32,
    src_w: usize,
    src_h: usize,
    rx: f32,
    ry: f32,
    rw: f32,
    rh: f32,
) void {
    std.debug.assert(out.len >= w * h * 4);
    std.debug.assert(src.len >= src_w * src_h);
    if (w == 0 or h == 0 or src_w == 0 or src_h == 0) return;
    const fx = rw / @as(f32, @floatFromInt(w));
    const fy = rh / @as(f32, @floatFromInt(h));
    // The column each texel reads is the same on every row: work it out once.
    var cols_buf: [1024]usize = undefined;
    const cols: ?[]usize = if (w <= cols_buf.len) cols_buf[0..w] else null;
    if (cols) |c| {
        for (c, 0..) |*sx, col| sx.* = srcIndex(rx + (@as(f32, @floatFromInt(col)) + 0.5) * fx, src_w);
    }
    for (0..h) |row| {
        const sy = srcIndex(ry + (@as(f32, @floatFromInt(row)) + 0.5) * fy, src_h);
        const line = src[sy * src_w ..][0..src_w];
        const dst = out[row * w * 4 ..][0 .. w * 4];
        // A whole texel per store (T2946): a glide hands every moved pane a
        // new slice, and at 4K the widest one's byte-at-a-time crop was
        // ~0.45 ms of a frame.
        if (cols) |c| {
            for (c, 0..) |sx, col| std.mem.writeInt(u32, dst[col * 4 ..][0..4], rgbaOf(line[sx]), .little);
        } else for (0..w) |col| {
            const sx = srcIndex(rx + (@as(f32, @floatFromInt(col)) + 0.5) * fx, src_w);
            std.mem.writeInt(u32, dst[col * 4 ..][0..4], rgbaOf(line[sx]), .little);
        }
    }
}

/// How much smaller than the desk its glass copy is, and so every glass slice
/// cropped from it (T2955): the desk's own downscale. The window's desk is
/// that small gradient stretched (`deskDownscale`), so a slice at the same
/// scale carries all the gradient has - at 4K an eighth, a quarter of the
/// bytes a quarter-size slice was - and a glide sends every moved terminal one
/// on every tick it moves.
pub fn glassCopyDiv(w: usize, h: usize) usize {
    return deskDownscale(w, h);
}

/// The side of a desk's glass copy (T2947) at `div` (`glassCopyDiv`), which
/// glass slices are cropped from: every desk pixel lies under one of its
/// texels.
pub fn glassCopySize(n: usize, div: usize) usize {
    return @max((n + div - 1) / div, 1);
}

/// Turn desk pixels (0x00RRGGBB) into RGBA texels in place (T2947), each
/// read as a little-endian u32 - what a glass slice is made of, so a slice
/// out of a desk kept this way is a row copy.
pub fn deskToRgba(px: []u32) void {
    for (px) |*p| p.* = rgbaOf(p.*);
}

/// A glass slice (`w` x `h` RGBA texels) out of the desk's glass copy
/// (T2947), `src` held as RGBA (`deskToRgba`) and `src_w` x `src_h`; the
/// rect is in the copy's own texels. The slice is at the copy's scale too
/// (`glassCopyDiv`), so it is the copy one to one: each row is the run of
/// texels from the one under its first texel's centre - at most a texel off a
/// stretch of the exact rect, which on the desk's gradient is under a level
/// (the tests below) - copied whole. A run past the copy's edge holds its
/// last texel. The per-texel gather of `cropDeskRegionRgba` cost ~190 us for
/// a 4K window's widest slice on every glide tick it moved.
pub fn cropCopyRgba(
    out: []u8,
    w: usize,
    h: usize,
    src: []const u32,
    src_w: usize,
    src_h: usize,
    rx: f32,
    ry: f32,
    rw: f32,
    rh: f32,
) void {
    std.debug.assert(out.len >= w * h * 4);
    std.debug.assert(src.len >= src_w * src_h);
    if (w == 0 or h == 0 or src_w == 0 or src_h == 0) return;
    const fx = rw / @as(f32, @floatFromInt(w));
    const fy = rh / @as(f32, @floatFromInt(h));
    const x0 = srcIndex(rx + 0.5 * fx, src_w);
    const n = @min(w, src_w - x0);
    for (0..h) |row| {
        const sy = srcIndex(ry + (@as(f32, @floatFromInt(row)) + 0.5) * fy, src_h);
        const line = src[sy * src_w ..][0..src_w];
        const dst = out[row * w * 4 ..][0 .. w * 4];
        @memcpy(dst[0 .. n * 4], std.mem.sliceAsBytes(line[x0..][0..n]));
        if (n < w) {
            var last: [4]u8 = undefined;
            std.mem.writeInt(u32, &last, line[src_w - 1], .little);
            for (n..w) |col| @memcpy(dst[col * 4 ..][0..4], &last);
        }
    }
}

test "T2947: cropCopyRgba holds the copy's last texel past its edge" {
    // Little-endian RGBA texels 1..6 in a 3x2 copy.
    const src = [_]u32{ 1, 2, 3, 4, 5, 6 };
    var out: [4 * 2 * 4]u8 = undefined;
    // Four texels from column 1: 2, 3, then 3 held twice; row 0 then row 1.
    cropCopyRgba(&out, 4, 2, &src, 3, 2, 1, 0, 4, 2);
    const want = [_]u32{ 2, 3, 3, 3, 5, 6, 6, 6 };
    for (want, 0..) |v, i| try testing.expectEqual(v, std.mem.readInt(u32, out[i * 4 ..][0..4], .little));
}

/// A desk at `w` x `h` the way `PaneDesk` builds one, with its glass copy at
/// `div`, for the slice tests below (T2947, T2955).
const TestDesk = struct {
    full: []u32,
    copy: []u32,
    cw: usize,
    ch: usize,

    fn init(w: usize, h: usize, div: usize, pal: Palette) !TestDesk {
        const ds = deskDownscale(w, h);
        const sw = w / ds + 1;
        const sh = h / ds + 1;
        const small = try testing.allocator.alloc(u32, sw * sh);
        defer testing.allocator.free(small);
        const scratch = try testing.allocator.alloc(u32, 3 * w);
        defer testing.allocator.free(scratch);
        const cw = glassCopySize(w, div);
        const ch = glassCopySize(h, div);
        const full = try testing.allocator.alloc(u32, w * h);
        errdefer testing.allocator.free(full);
        const copy = try testing.allocator.alloc(u32, cw * ch);
        renderDesk(small, sw, sh, @floatFromInt(w), @floatFromInt(h), pal);
        upscaleDesk(full, w, h, small, sw, sh, scratch[0 .. 2 * w], scratch[2 * w ..][0..w]);
        upscaleDesk(copy, cw, ch, small, sw, sh, scratch[0 .. 2 * cw], scratch[2 * cw ..][0..cw]);
        deskToRgba(copy);
        return .{ .full = full, .copy = copy, .cw = cw, .ch = ch };
    }

    fn deinit(self: TestDesk) void {
        testing.allocator.free(self.full);
        testing.allocator.free(self.copy);
    }

    /// The slice `Surface.setPaneBackdrop` sends for a pane at `r` (x, y,
    /// w, h in desk pixels) on a `w` x `h` desk: `bw` x `bh` RGBA texels.
    fn slice(self: TestDesk, out: []u8, bw: usize, bh: usize, w: usize, h: usize, r: [4]f32) void {
        const sx = @as(f32, @floatFromInt(self.cw)) / @as(f32, @floatFromInt(w));
        const sy = @as(f32, @floatFromInt(self.ch)) / @as(f32, @floatFromInt(h));
        cropCopyRgba(out, bw, bh, self.copy, self.cw, self.ch, r[0] * sx, r[1] * sy, r[2] * sx, r[3] * sy);
    }
};

/// The palettes the slice tests run over: the ocean desk light and dark, and
/// two random-seeded gradients each way (fixed seeds, so a failure repeats).
fn testPalettes() [6]Palette {
    var out: [6]Palette = undefined;
    var i: usize = 0;
    for ([_]bool{ false, true }) |light| {
        out[i] = Palette.forWindow(null, light);
        out[i + 1] = Palette.forWindow(.{ .seed = 0x2955_0001 }, light);
        out[i + 2] = Palette.forWindow(.{ .seed = 0x9e37_79b9_7f4a_7c15 }, light);
        i += 3;
    }
    return out;
}

test "T2947: a slice cropped from the glass copy is within a level of the full desk's, at a quarter and at the desk's own scale" {
    // A 4K-ish window and a second size that does not divide by four, over
    // every palette the window can take.
    inline for (.{ .{ 1919, 1077 }, .{ 3840, 2160 } }) |wh| {
        const w: usize = wh[0];
        const h: usize = wh[1];
        for ([_]usize{ 4, glassCopyDiv(w, h) }) |div| for (testPalettes()) |pal| {
            const d = try TestDesk.init(w, h, div, pal);
            defer d.deinit();
            // A wide pane, a narrow one, and one in the far corner.
            const rects = [_][4]f32{ .{ 10, 40, 2600, 1000 }, .{ 1500, 300, 281, 700 }, .{ @as(f32, @floatFromInt(w)) - 400, @as(f32, @floatFromInt(h)) - 300, 400, 300 } };
            for (rects) |r| {
                const bw = glassCopySize(@intFromFloat(r[2]), div);
                const bh = glassCopySize(@intFromFloat(r[3]), div);
                const a = try testing.allocator.alloc(u8, bw * bh * 4);
                defer testing.allocator.free(a);
                const b = try testing.allocator.alloc(u8, bw * bh * 4);
                defer testing.allocator.free(b);
                cropDeskRegionRgba(a, bw, bh, d.full, w, h, r[0], r[1], r[2], r[3]);
                d.slice(b, bw, bh, w, h, r);
                var worst: u8 = 0;
                for (a, b) |x, y| worst = @max(worst, if (x > y) x - y else y - x);
                testing.expect(worst <= 1) catch |e| {
                    std.debug.print("{d}x{d} div={d} rect={any}: worst {d}\n", .{ w, h, div, r, worst });
                    return e;
                };
            }
        };
    }
}

/// Channel `c` of the slice stretched over a `rw` x `rh` pane the way the
/// renderer draws it (T2955): linear filtering between texel centres, the
/// edge texel held, sampled at pane pixel (`px`, `py`)'s centre.
fn stretchedChannel(slice: []const u8, bw: usize, bh: usize, rw: f32, rh: f32, px: usize, py: usize, c: usize) f32 {
    const u = (@as(f32, @floatFromInt(px)) + 0.5) * @as(f32, @floatFromInt(bw)) / rw - 0.5;
    const v = (@as(f32, @floatFromInt(py)) + 0.5) * @as(f32, @floatFromInt(bh)) / rh - 0.5;
    const uc = std.math.clamp(u, 0, @as(f32, @floatFromInt(bw - 1)));
    const vc = std.math.clamp(v, 0, @as(f32, @floatFromInt(bh - 1)));
    const x0: usize = @intFromFloat(@floor(uc));
    const y0: usize = @intFromFloat(@floor(vc));
    const x1 = @min(x0 + 1, bw - 1);
    const y1 = @min(y0 + 1, bh - 1);
    const tx = uc - @as(f32, @floatFromInt(x0));
    const ty = vc - @as(f32, @floatFromInt(y0));
    const at = struct {
        fn f(s: []const u8, w: usize, x: usize, y: usize, ch: usize) f32 {
            return @floatFromInt(s[(y * w + x) * 4 + ch]);
        }
    }.f;
    const top = at(slice, bw, x0, y0, c) * (1 - tx) + at(slice, bw, x1, y0, c) * tx;
    const bot = at(slice, bw, x0, y1, c) * (1 - tx) + at(slice, bw, x1, y1, c) * tx;
    return top * (1 - ty) + bot * ty;
}

test "T2955: an eighth-scale slice stretched over its pane meets the desk round the card within two levels" {
    // What the card's edge shows: the pane's glass, its slice stretched by
    // the renderer, against the window's desk at the same pixel. The desk's
    // own scale at 4K and at a smaller window that still takes an eighth.
    inline for (.{ .{ 3840, 2160 }, .{ 1919, 1077 } }) |wh| {
        const w: usize = wh[0];
        const h: usize = wh[1];
        const div = glassCopyDiv(w, h);
        try testing.expectEqual(@as(usize, 8), div);
        for (testPalettes()) |pal| {
            const d = try TestDesk.init(w, h, div, pal);
            defer d.deinit();
            // Wide, narrow, off-grid, and a pane far smaller than an eighth's
            // texel run would suggest.
            const rects = [_][4]f32{ .{ 10, 40, 1800, 1000 }, .{ 1500, 300, 281, 700 }, .{ 333, 517, 405, 401 }, .{ 901, 77, 37, 29 } };
            for (rects) |r| {
                const rw: usize = @intFromFloat(r[2]);
                const rh: usize = @intFromFloat(r[3]);
                const bw = glassCopySize(rw, div);
                const bh = glassCopySize(rh, div);
                const s = try testing.allocator.alloc(u8, bw * bh * 4);
                defer testing.allocator.free(s);
                d.slice(s, bw, bh, w, h, r);
                const ox: usize = @intFromFloat(r[0]);
                const oy: usize = @intFromFloat(r[1]);
                // The pane's border, where the seam would show, then a sparse
                // sweep of its inside.
                var worst: f32 = 0;
                for (0..rh) |py| for (0..rw) |px| {
                    const edge = px == 0 or py == 0 or px == rw - 1 or py == rh - 1;
                    if (!edge and (px % 7 != 3 or py % 7 != 3)) continue;
                    const desk = d.full[(oy + py) * w + ox + px];
                    const want = [3]f32{
                        @floatFromInt((desk >> 16) & 0xFF),
                        @floatFromInt((desk >> 8) & 0xFF),
                        @floatFromInt(desk & 0xFF),
                    };
                    for (0..3) |c| {
                        const got = stretchedChannel(s, bw, bh, r[2], r[3], px, py, c);
                        worst = @max(worst, @abs(got - want[c]));
                    }
                };
                testing.expect(worst <= 2) catch |e| {
                    std.debug.print("{d}x{d} rect={any}: worst {d:.2}\n", .{ w, h, r, worst });
                    return e;
                };
            }
        }
    }
}

/// A desk pixel (0xAARRGGBB) as the R, G, B, 255 bytes of an RGBA texel, read
/// as a little-endian u32.
inline fn rgbaOf(p: u32) u32 {
    return 0xFF00_0000 | ((p & 0xFF) << 16) | (p & 0xFF00) | ((p >> 16) & 0xFF);
}

test "T2946: the whole-texel crop writes the bytes the byte-at-a-time one did" {
    var desk: [37 * 23]u32 = undefined;
    var prng = std.Random.DefaultPrng.init(2946);
    for (&desk) |*p| p.* = prng.random().int(u32);
    // Both column paths: the cached columns, and past the cache's width.
    inline for (.{ .{ 9, 7 }, .{ 1100, 3 } }) |wh| {
        const w: usize = wh[0];
        const h: usize = wh[1];
        var out: [w * h * 4]u8 = undefined;
        var want: [w * h * 4]u8 = undefined;
        cropDeskRegionRgba(&out, w, h, &desk, 37, 23, 3.5, 2.25, 30, 18);
        const fx: f32 = 30.0 / @as(f32, @floatFromInt(w));
        const fy: f32 = 18.0 / @as(f32, @floatFromInt(h));
        for (0..h) |row| {
            const sy = srcIndex(2.25 + (@as(f32, @floatFromInt(row)) + 0.5) * fy, 23);
            for (0..w) |col| {
                const p = desk[sy * 37 + srcIndex(3.5 + (@as(f32, @floatFromInt(col)) + 0.5) * fx, 37)];
                const i = (row * w + col) * 4;
                want[i] = @intCast((p >> 16) & 0xFF);
                want[i + 1] = @intCast((p >> 8) & 0xFF);
                want[i + 2] = @intCast(p & 0xFF);
                want[i + 3] = 255;
            }
        }
        try testing.expectEqualSlices(u8, &want, &out);
    }
}

/// Whether a pane's glass slice can be cropped out of the desk the window
/// painted (`cropDeskRegionRgba`) rather than evaluated (T2712): the desk
/// covers the pane's rect, in desk pixels from the content area's corner.
///
/// Not "the desk is the window's size" - under a window-edge drag the desk is
/// a canvas larger than the window (`PaneDesk.liveResize`, T2577), laid out
/// for the canvas. That canvas is what is on screen round the cards, so it is
/// the slice that meets them without a seam; evaluating the gradient for the
/// window's size instead cost ~0.7 ms per terminal per Debug drag step and
/// drew a slice laid out for a desk that was not the one showing.
pub fn deskCoversRegion(src_w: i32, src_h: i32, rect: [4]i32) bool {
    return src_w > 0 and src_h > 0 and rect[0] >= 0 and rect[1] >= 0 and
        rect[2] > rect[0] and rect[3] > rect[1] and rect[2] <= src_w and rect[3] <= src_h;
}

test "T2712: a slice is cropped from a desk that covers it, the drag's larger canvas included" {
    // The window's own desk, exactly its size.
    try testing.expect(deskCoversRegion(800, 600, .{ 10, 10, 400, 590 }));
    try testing.expect(deskCoversRegion(800, 600, .{ 0, 0, 800, 600 }));
    // A drag's canvas, past the window by an eighth: the pane still lies in it.
    try testing.expect(deskCoversRegion(900, 675, .{ 410, 10, 800, 590 }));
    // A desk that does not reach the pane, or a degenerate rect, is evaluated.
    try testing.expect(!deskCoversRegion(800, 600, .{ 410, 10, 820, 590 }));
    try testing.expect(!deskCoversRegion(800, 600, .{ 10, 10, 400, 610 }));
    try testing.expect(!deskCoversRegion(800, 600, .{ -1, 10, 400, 590 }));
    try testing.expect(!deskCoversRegion(800, 600, .{ 10, 10, 10, 590 }));
    try testing.expect(!deskCoversRegion(0, 0, .{ 0, 0, 1, 1 }));
}

/// The pixel a window coordinate falls in, clamped to `0..n-1`.
fn srcIndex(v: f32, n: usize) usize {
    if (!(v > 0)) return 0;
    const i: usize = @intFromFloat(@floor(v));
    return @min(i, n - 1);
}

// ---------------------------------------------------------------------------

fn sum(c: Rgbf) f32 {
    return c.r + c.g + c.b;
}

test "T1831: the ocean desk is blue at the top-leading corner and teal at the far one" {
    const pal = Palette.ocean(false);
    const tl = pal.at(0, 0, 1000, 600);
    const br = pal.at(1000, 600, 1000, 600);
    // Blue: more blue than green; teal: green and blue close together.
    try testing.expect(tl.b > tl.g and tl.g > tl.r);
    try testing.expect(br.g > br.r and @abs(br.g - br.b) < 20);
    // A dark desk on a dark theme, a near-white one on a light theme.
    const mid = pal.at(500, 300, 1000, 600);
    try testing.expect(mid.r + mid.g + mid.b < 3 * 110);
    const light = Palette.ocean(true).at(500, 300, 1000, 600);
    try testing.expect(light.r + light.g + light.b > 3 * 220);
}

test "T1831: renderDesk samples the full window however small the buffer" {
    var buf: [4 * 3]u32 = undefined;
    const pal = Palette.ocean(false);
    renderDesk(&buf, 4, 3, 1000, 600, pal);
    try testing.expectEqual(pal.at(125, 100, 1000, 600).pack(), buf[0]);
    try testing.expectEqual(pal.at(875, 500, 1000, 600).pack(), buf[11]);
}

/// The largest channel difference between two 0x00RRGGBB pixels.
fn chanDiff(a: u32, b: u32) u32 {
    var m: u32 = 0;
    inline for (.{ 0, 8, 16 }) |s| {
        const x: i32 = @intCast((a >> s) & 0xFF);
        const y: i32 = @intCast((b >> s) & 0xFF);
        m = @max(m, @abs(x - y));
    }
    return m;
}

test "T2520: the upscaled desk is the gradient itself, within a few levels, at every size a drag passes through" {
    const alloc = testing.allocator;
    const pals = [_]Palette{
        Palette.ocean(false),
        Palette.ocean(true),
        (Variant{ .seed = 0xDEAD_BEEF_1234_5678 }).palette(false),
        (Variant{ .seed = 42 }).palette(true),
    };
    // A window, odd sizes with a width that is not a multiple of eight, the
    // smallest that takes an eighth, a strip, and a tiny one.
    const sizes = [_][2]usize{ .{ 1400, 800 }, .{ 1387, 801 }, .{ 401, 400 }, .{ 333, 97 }, .{ 9, 5 } };
    for (pals) |pal| for (sizes) |sz| {
        const w = sz[0];
        const h = sz[1];
        const ds = deskDownscale(w, h);
        const sw = @max(w / ds, 1) + 1;
        const sh = @max(h / ds, 1) + 1;
        const small = try alloc.alloc(u32, sw * sh);
        defer alloc.free(small);
        const exact = try alloc.alloc(u32, w * h);
        defer alloc.free(exact);
        const got = try alloc.alloc(u32, w * h);
        defer alloc.free(got);
        const rows = try alloc.alloc(u32, 2 * w);
        defer alloc.free(rows);
        const cols = try alloc.alloc(u32, w);
        defer alloc.free(cols);
        const fw: f32 = @floatFromInt(w);
        const fh: f32 = @floatFromInt(h);
        renderDesk(small, sw, sh, fw, fh, pal);
        renderDesk(exact, w, h, fw, fh, pal);
        upscaleDesk(got, w, h, small, sw, sh, rows, cols);
        var worst: u32 = 0;
        for (exact, got) |e, g| {
            // The buffer contract: 0x00RRGGBB, the top byte clear.
            try testing.expectEqual(@as(u32, 0), g >> 24);
            worst = @max(worst, chanDiff(e, g));
        }
        // Measured: one or two levels at a window's size, four on a narrow
        // strip across the spotlight's kink. A window a few pixels across has
        // too few texels to say anything about, so it only keeps the contract.
        if (w >= 100) try testing.expect(worst <= 4);
    };
}

test "T2520: an upscale of a flat source is that colour everywhere, rows reused or not" {
    var small: [5 * 4]u32 = undefined;
    @memset(&small, 0x0012_3456);
    var out: [37 * 23]u32 = undefined;
    var rows: [2 * 37]u32 = undefined;
    var cols: [37]u32 = undefined;
    upscaleDesk(&out, 37, 23, &small, 5, 4, &rows, &cols);
    for (out) |p| try testing.expectEqual(@as(u32, 0x0012_3456), p);
    // A vertical ramp: each output row is one colour, and never darker than
    // the row above it.
    for (0..4) |r| for (0..5) |c| {
        small[r * 5 + c] = packRgb(@intCast(r * 80), 0, 0);
    };
    upscaleDesk(&out, 37, 23, &small, 5, 4, &rows, &cols);
    var prev: u32 = 0;
    for (0..23) |y| {
        const first = out[y * 37];
        for (out[y * 37 ..][0..37]) |p| try testing.expectEqual(first, p);
        try testing.expect(first >= prev);
        prev = first;
    }
}

test "T1832: SplitMix64 is the reference generator, bit for bit" {
    // The published SplitMix64 outputs for seed 0 (Vigna's reference
    // implementation) - the same sequence Mac's `SplitMix64` produces.
    var rng: SplitMix64 = .{ .state = 0 };
    try testing.expectEqual(@as(u64, 0xE220A8397B1DCDAF), rng.next());
    try testing.expectEqual(@as(u64, 0x6E789E6AA1B965F4), rng.next());
    try testing.expectEqual(@as(u64, 0x06C45D188009454F), rng.next());
    var u: SplitMix64 = .{ .state = 12345 };
    for (0..1000) |_| {
        const v = u.nextUnit();
        try testing.expect(v >= 0 and v < 1);
    }
}

test "T1832: one seed is one gradient - derived the same way every time" {
    const v: Variant = .{ .seed = 0xDEAD_BEEF_1234_5678 };
    const a = v.palette(false);
    const b = v.palette(false);
    try testing.expectEqual(a.at(300, 200, 1000, 600).pack(), b.at(300, 200, 1000, 600).pack());
    // A different seed is a different window.
    const other = (Variant{ .seed = 42 }).palette(false);
    try testing.expect(a.at(500, 0, 1000, 600).pack() != other.at(500, 0, 1000, 600).pack());
}

test "T1832: random seeds span the whole hue wheel (5ba797c8c - not just blues and teals)" {
    var buckets = [_]bool{false} ** 6;
    var seed: u64 = 1;
    for (0..600) |_| {
        seed = seed *% 6364136223846793005 +% 1442695040888963407;
        var rng: SplitMix64 = .{ .state = seed };
        const deg = rng.pick(0, 360);
        buckets[@intFromFloat(@floor(deg / 60))] = true;
    }
    for (buckets) |hit| try testing.expect(hit);
}

test "T1832: a dark variant is lit from the top centre and darkest toward the bottom-trailing corner" {
    var seed: u64 = 1;
    for (0..200) |_| {
        seed = seed *% 6364136223846793005 +% 1442695040888963407;
        const pal = (Variant{ .seed = seed }).palette(false);
        try testing.expect(pal.look == .spotlight);
        const w: f32 = 1200;
        const h: f32 = 800;
        const top = pal.at(w / 2, 0, w, h);
        const mid = pal.at(w / 2, h / 2, w, h);
        // The spotlight: brightest at the top centre.
        try testing.expect(sum(top) > sum(mid));
        try testing.expect(sum(top) > sum(pal.at(0, h, w, h)));
        // The base falls away darker toward the far corner on a dark theme.
        try testing.expect(sum(pal.base_end) < sum(pal.base_start));
        // A dark desk for a dark theme, everywhere.
        try testing.expect(sum(mid) < 3 * 128);
    }
}

test "T1832: a light variant is near-white and grows LIGHTER toward the far corner" {
    var seed: u64 = 7;
    for (0..200) |_| {
        seed = seed *% 6364136223846793005 +% 1442695040888963407;
        const pal = (Variant{ .seed = seed }).palette(true);
        try testing.expect(sum(pal.base_end) >= sum(pal.base_start));
        try testing.expect(sum(pal.at(600, 400, 1200, 800)) > 3 * 220);
    }
}

test "T1832: the corner light is the COMPLEMENT of the window's hue (b4a3216cc)" {
    var seed: u64 = 99;
    for (0..100) |_| {
        seed = seed *% 6364136223846793005 +% 1442695040888963407;
        var rng: SplitMix64 = .{ .state = seed };
        const deg = rng.pick(0, 360);
        const pal = (Variant{ .seed = seed }).palette(false);
        const accent = pal.look.spotlight.accent;
        const want = color_math.hsbToRgb(.{ .h = @mod(deg + 180, 360) / 360.0, .s = 0.5, .b = 0.5 });
        const got = color_math.rgbToHsb(.{ .r = @intFromFloat(accent.r), .g = @intFromFloat(accent.g), .b = @intFromFloat(accent.b) });
        const want_h = color_math.rgbToHsb(want).h;
        var dh = @abs(got.h - want_h);
        if (dh > 0.5) dh = 1 - dh;
        // 8-bit channels at low brightness quantise the hue a little.
        try testing.expect(dh < 0.04);
    }
}

test "T1832: forWindow is the ocean without a variant" {
    const o = Palette.ocean(false);
    const f = Palette.forWindow(null, false);
    try testing.expectEqual(o.at(10, 10, 100, 100).pack(), f.at(10, 10, 100, 100).pack());
    const v = Palette.forWindow(.{ .seed = 5 }, false);
    try testing.expect(v.look == .spotlight);
}

// macos-window-gradient (T2589): Mac `PaneDeskTests`
// `theOceanGradientLeavesANewWindowOnTheSharedDesk` and its random twin.

test "T2589: a hand-opened elevated window gets its own random gradient by default" {
    const a = Variant.forNewWindow(.elevated, .random) orelse return error.NoVariant;
    const b = Variant.forNewWindow(.elevated, .random) orelse return error.NoVariant;
    try testing.expect(a.seed != 0 and b.seed != 0);
    // Its OWN gradient: two windows opened one after the other differ.
    try testing.expect(a.seed != b.seed);
    try testing.expect(Palette.forWindow(a, false).look == .spotlight);
}

test "T2589: the ocean gradient leaves a new window on the shared desk" {
    const v = Variant.forNewWindow(.elevated, .ocean);
    try testing.expect(v == null);
    // null IS the shared ocean desk.
    try testing.expect(Palette.forWindow(v, false).look == .pools);
    const o = Palette.ocean(false);
    try testing.expectEqual(o.at(10, 10, 100, 100).pack(), Palette.forWindow(v, false).at(10, 10, 100, 100).pack());
}

test "T2589: the flat style has no desk to vary, whatever the gradient says" {
    try testing.expect(Variant.forNewWindow(.flat, .random) == null);
    try testing.expect(Variant.forNewWindow(.flat, .ocean) == null);
}

test "T1832: threeStopAlpha matches SwiftUI's even stops" {
    try testing.expectEqual(@as(f32, 1), threeStopAlpha(0, 0.45));
    try testing.expectApproxEqAbs(@as(f32, 0.45), threeStopAlpha(0.5, 0.45), 1e-6);
    try testing.expectEqual(@as(f32, 0), threeStopAlpha(1, 0.45));
    try testing.expectApproxEqAbs(@as(f32, 0.225), threeStopAlpha(0.75, 0.45), 1e-6);
}

test "T1833: a pane's backdrop is the desk under its rect, as RGBA" {
    const pal = Palette.ocean(false);
    var out: [3 * 2 * 4]u8 = undefined;
    // A 300x200 pane at (100, 50) in a 1000x600 window, at a 100 px texel.
    renderDeskRegionRgba(&out, 3, 2, 1000, 600, 100, 50, 300, 200, pal);
    const first = pal.at(150, 100, 1000, 600).pack();
    try testing.expectEqual(@as(u8, @intCast((first >> 16) & 0xFF)), out[0]);
    try testing.expectEqual(@as(u8, @intCast((first >> 8) & 0xFF)), out[1]);
    try testing.expectEqual(@as(u8, @intCast(first & 0xFF)), out[2]);
    try testing.expectEqual(@as(u8, 255), out[3]);
    const last = pal.at(350, 200, 1000, 600).pack();
    try testing.expectEqual(@as(u8, @intCast(last & 0xFF)), out[5 * 4 + 2]);
    try testing.expectEqual(@as(u8, 255), out[5 * 4 + 3]);
}

test "T1907: a slice cropped from the rendered desk is the desk under each texel's centre" {
    const pal = Palette.ocean(false);
    const fw = 400;
    const fh = 240;
    const desk = try testing.allocator.alloc(u32, fw * fh);
    defer testing.allocator.free(desk);
    renderDesk(desk, fw, fh, fw, fh, pal);
    // A 120x80 pane at (37, 21), at a quarter of its size.
    const bw = 30;
    const bh = 20;
    var crop: [bw * bh * 4]u8 = undefined;
    var eval: [bw * bh * 4]u8 = undefined;
    cropDeskRegionRgba(&crop, bw, bh, desk, fw, fh, 37, 21, 120, 80);
    renderDeskRegionRgba(&eval, bw, bh, fw, fh, 37, 21, 120, 80, pal);
    // Texel (0, 0) covers window (37..41, 21..25); its centre is in pixel (39, 23).
    const p = desk[23 * fw + 39];
    try testing.expectEqual(@as(u8, @intCast((p >> 16) & 0xFF)), crop[0]);
    try testing.expectEqual(@as(u8, @intCast((p >> 8) & 0xFF)), crop[1]);
    try testing.expectEqual(@as(u8, @intCast(p & 0xFF)), crop[2]);
    // And everywhere the crop reads what evaluating the gradient would, to
    // within the half pixel between a texel centre and its pixel's centre.
    for (crop, eval, 0..) |a, b, i| {
        if (i % 4 == 3) {
            try testing.expectEqual(@as(u8, 255), a);
            continue;
        }
        try testing.expect(@abs(@as(i16, a) - @as(i16, b)) <= 2);
    }
}

test "T1907: a crop past the desk's edge reads the edge pixel" {
    var desk = [_]u32{ 0x00010203, 0x00040506, 0x00070809, 0x000A0B0C };
    var out: [2 * 2 * 4]u8 = undefined;
    // A 2x2 desk; a rect hanging off every side of it.
    cropDeskRegionRgba(&out, 2, 2, &desk, 2, 2, -10, -10, 40, 40);
    try testing.expectEqualSlices(u8, &.{ 1, 2, 3, 255, 10, 11, 12, 255 }, &.{ out[0], out[1], out[2], out[3], out[12], out[13], out[14], out[15] });
}

test "T2521: atRow is the scalar gradient, bit for bit" {
    var out: [203]u32 = undefined;
    const sizes = [_][2]f32{ .{ 1400, 800 }, .{ 333, 97 }, .{ 900, 1600 } };
    // Both looks: the ocean's pools (dark and light) and a variant's spotlight.
    const looks = [_]Palette{ Palette.ocean(false), Palette.ocean(true), (Variant{ .seed = 0x2521 }).palette(false) };
    try testing.expect(looks[0].look == .pools and looks[2].look == .spotlight);
    for (looks) |pal| {
        for (sizes) |sz| {
            for ([_]f32{ -3.5, 0.5, 37.5, sz[1] * 0.5 + 0.5, sz[1] + 2.5 }) |y| {
                // Starting left of the window and running past its right edge,
                // so both clamps are exercised alongside the interior; 203 is
                // not a multiple of the lane count, so the tail is too.
                for ([_]f32{ -20.5, 0.5, sz[0] - 150.5 }) |x0| {
                    pal.atRow(&out, x0, y, sz[0], sz[1]);
                    for (out, 0..) |got, i| {
                        const x = std.math.clamp(x0 + @as(f32, @floatFromInt(i)), 0, sz[0]);
                        try testing.expectEqual(pal.at(x, std.math.clamp(y, 0, sz[1]), sz[0], sz[1]).pack(), got);
                    }
                }
            }
        }
    }
}
