//! One card's drop shadow as a picture of its own (T2740, the first step of
//! T2511): what the compositor can place under a pane visual and move with
//! it, instead of the shadow pixels `PaneDesk` bakes into the desk on every
//! compose.
//!
//! The desk's shadow only ever SCALES the pixel under it (`pane_elevation`'s
//! `darken`: each channel times a keep factor `k`). Premultiplied black at
//! alpha `1 - k` laid over a pixel is exactly that scale - `src + dst * (1 -
//! a)` with `src = 0` - so the shadow can leave the desk without changing a
//! pixel: lay the card's shadows over white, read the keep back out of the
//! channel, and that is the layer. Several overlapping shadows multiply their
//! keeps on the desk; laid one over another they do the same.
//!
//! The layer is the card's size plus its shadow's reach on every side, and
//! is measured from the card's own edges, so it depends on the card's width,
//! height and shadow share (and the style) - never on where the card is. A
//! glide that moves a card moves its layer and renders nothing (`Key`).
//!
//! Where the card itself lies the layer is clear: there the desk shows the
//! card's fill and rim, which a shadow never darkened (`paintCards` lays
//! every fill over every shadow), and the pane visual covers the rest. The
//! card's antialiased edge takes the shadow by the share of the pixel the
//! card leaves uncovered.

const std = @import("std");
const pane_elevation = @import("pane_elevation.zig");
const color_math = @import("color_math.zig");

/// A rendered layer: premultiplied BGRA (black, alpha = how much of what is
/// under it the shadow takes away - and, with a body, the card's own colours
/// over it, T2742), `w` x `h`, top-down. Its top-left sits
/// `reach` pixels above and left of the card's.
pub const Layer = struct {
    px: []u32,
    w: i32,
    h: i32,
    reach: i32,
    key: Key,

    pub fn deinit(self: *Layer, alloc: std.mem.Allocator) void {
        alloc.free(self.px);
        self.* = undefined;
    }

    /// Where the layer goes for `card`, in the card's coordinates.
    pub fn origin(self: *const Layer, card: pane_elevation.Card) [2]i32 {
        return .{ card.left - self.reach, card.top - self.reach };
    }

    pub fn alphaAt(self: *const Layer, x: i32, y: i32) u8 {
        return @truncate(self.px[@intCast(y * self.w + x)] >> 24);
    }
};

/// Everything a layer's pixels depend on. A card whose key is unchanged
/// keeps its layer, wherever it has moved to.
pub const Key = struct {
    w: i32,
    h: i32,
    shadow: f32,
    scale: f32,
    is_light: bool,
    glass: bool,
    /// The neighbouring cards the layer is kept off (T2741), relative to
    /// this card's top-left: only their position next to this card matters,
    /// so a pair that moves together keeps its layers.
    mask: Mask = .{},
    /// The card itself rides in the layer too (T2742), over its shadow: null
    /// for a shadow-only layer, clear under the card.
    body: ?Body = null,

    pub fn of(card: pane_elevation.Card, style: pane_elevation.CardStyle) Key {
        return .{
            .w = card.right - card.left,
            .h = card.bottom - card.top,
            .shadow = std.math.clamp(card.shadow, 0, 1),
            .scale = style.scale,
            .is_light = style.is_light,
            .glass = style.glass,
        };
    }

    /// `of`, kept off whichever of `others` the layer reaches (`card`
    /// itself, if it is among them, is skipped).
    pub fn masked(card: pane_elevation.Card, style: pane_elevation.CardStyle, others: []const pane_elevation.Card) Key {
        var k = of(card, style);
        k.mask = Mask.of(card, others, pane_elevation.shadowReachPx(style.scale));
        return k;
    }

    /// `masked`, carrying the card's own pixels as well (T2742): its fill,
    /// head band, rim and antialiased edge, so the desk under a card that
    /// moves needs nothing of it. Null on glass, whose sheet is the desk
    /// under the card seen through a tint: `withBodyOver` composes that one
    /// over the desk where the card lies (T2833).
    pub fn withBody(card: pane_elevation.Card, style: pane_elevation.CardStyle, others: []const pane_elevation.Card) ?Key {
        return withBodyOver(card, style, others, null);
    }

    /// `withBody`, and on glass the body composed over `desk` where the
    /// card lies on it (T2833): null on glass without a desk, or for a card
    /// not wholly on it.
    pub fn withBodyOver(card: pane_elevation.Card, style: pane_elevation.CardStyle, others: []const pane_elevation.Card, desk: ?Desk) ?Key {
        const b = (if (style.glass) Body.ofGlass(card, style, desk orelse return null) else Body.of(card, style)) orelse return null;
        var k = masked(card, style, others);
        k.body = b;
        return k;
    }

    /// Whether the card casts anything at all.
    pub fn casts(self: Key) bool {
        if (self.w <= 0 or self.h <= 0) return false;
        return self.shadow > 0 or self.body != null;
    }
};

/// What a card's own pixels depend on (T2742), besides the key's size and
/// style: its colours, with the head band measured from the card's top. The
/// rim is the resting one - a lit card's brighter rim and glow are the glow
/// layers' (T2574), so a body rides only over a desk composed without glows.
pub const Body = struct {
    /// The terminal's fill, the style's.
    fill: color_math.Rgb,
    /// A viewer's page (`Card.fill`).
    own: ?color_math.Rgb = null,
    head: ?color_math.Rgb = null,
    head_rows: i32 = 0,
    /// A glass body (T2833): where it was composed over the desk.
    glass: ?Glass = null,

    pub fn of(card: pane_elevation.Card, style: pane_elevation.CardStyle) ?Body {
        if (style.glass) return null;
        return .{
            .fill = style.fill,
            .own = card.fill,
            .head = card.head,
            .head_rows = if (card.head != null) card.head_bottom - card.top else 0,
        };
    }

    /// A glass card's body (T2833): its sheet is the desk under it seen
    /// through a tint mixed in linear light, which no premultiplied layer
    /// can lay over an arbitrary desk - the compositor blends in sRGB, 30
    /// levels off in the mid-tones. So the body is the card composed over
    /// the desk where it lies, and is a new picture wherever it moves to: a
    /// glide keeps the one it had (`Surface.syncTreeShadow`), and the paint
    /// that lands it renders the true one. Null for a card not wholly on
    /// `desk`.
    pub fn ofGlass(card: pane_elevation.Card, style: pane_elevation.CardStyle, desk: Desk) ?Body {
        if (!style.glass) return null;
        if (card.left < 0 or card.top < 0 or card.right > desk.w or card.bottom > desk.h) return null;
        if (desk.pixels.len < @as(usize, @intCast(desk.w * desk.h))) return null;
        var plain = style;
        plain.glass = false;
        var b = of(card, plain).?;
        b.glass = .{
            .x = card.left,
            .y = card.top,
            .desk_w = desk.w,
            .desk_h = desk.h,
            .desk_gen = desk.gen,
            .sheet = card.sheet,
            .head_glass = card.head_glass,
        };
        return b;
    }
};

/// The desk a glass body is composed over (T2833): the window's plain
/// gradient, `0x00RRGGBB`, in the cards' own pixels.
pub const Desk = struct {
    pixels: []const u32,
    w: i32,
    h: i32,
    /// Moves whenever the pixels do (`PaneDesk.desk_gen`).
    gen: u32,
};

/// Where a glass body was composed (T2833): the card's top-left on the desk,
/// which desk, and the card's own sheet and head material.
pub const Glass = struct {
    x: i32,
    y: i32,
    desk_w: i32,
    desk_h: i32,
    desk_gen: u32,
    sheet: pane_elevation.Sheet,
    head_glass: bool,

    /// Whether `desk` is the one this body was composed over.
    pub fn over(self: Glass, desk: Desk) bool {
        return self.desk_w == desk.w and self.desk_h == desk.h and self.desk_gen == desk.gen;
    }
};

/// Neighbouring cards a layer reaches, relative to its card's top-left
/// (T2741). On the desk no card's shadow ever lands on another card - every
/// fill goes down after every shadow - but a layer laid over the desk under
/// its own pane would darken a neighbour's rim and antialiased edge (desk
/// pixels round the neighbour's pane visual) wherever its reach crosses the
/// gap. The layer is cleared there instead, by the neighbour's coverage.
pub const Mask = struct {
    pub const max = 8;
    pub const Rel = struct { left: i32, top: i32, right: i32, bottom: i32 };
    n: u8 = 0,
    r: [max]Rel = [_]Rel{.{ .left = 0, .top = 0, .right = 0, .bottom = 0 }} ** max,

    pub fn of(card: pane_elevation.Card, others: []const pane_elevation.Card, reach: i32) Mask {
        var m: Mask = .{};
        for (others) |o| {
            if (m.n >= max) break;
            if (o.left == card.left and o.top == card.top and o.right == card.right and o.bottom == card.bottom) continue;
            if (o.right <= o.left or o.bottom <= o.top) continue;
            // Out of the layer's reach: nothing to clear.
            if (o.right <= card.left - reach or o.left >= card.right + reach or
                o.bottom <= card.top - reach or o.top >= card.bottom + reach) continue;
            m.r[m.n] = .{ .left = o.left - card.left, .top = o.top - card.top, .right = o.right - card.left, .bottom = o.bottom - card.top };
            m.n += 1;
        }
        return m;
    }

    pub fn slice(self: *const Mask) []const Rel {
        return self.r[0..self.n];
    }
};

/// Render `card`'s shadow on its own. `prepared` is `pane_elevation.prepare`
/// for `style` when the caller keeps one (the shadow's corner patch), or null.
/// Null when the card casts nothing.
pub fn render(
    alloc: std.mem.Allocator,
    card: pane_elevation.Card,
    style: pane_elevation.CardStyle,
    prepared: ?*const pane_elevation.Prepared,
) error{OutOfMemory}!?Layer {
    return renderKey(alloc, Key.of(card, style), style, prepared);
}

/// `render`, kept off the neighbouring cards in `others` (T2741): the layer
/// is clear wherever one of them covers it, as the desk compose never lays a
/// shadow on another card.
pub fn renderMasked(
    alloc: std.mem.Allocator,
    card: pane_elevation.Card,
    others: []const pane_elevation.Card,
    style: pane_elevation.CardStyle,
    prepared: ?*const pane_elevation.Prepared,
) error{OutOfMemory}!?Layer {
    return renderKey(alloc, Key.masked(card, style, others), style, prepared);
}

/// The layer `key` describes (its size, share, style and mask).
pub fn renderKey(
    alloc: std.mem.Allocator,
    key: Key,
    style: pane_elevation.CardStyle,
    prepared: ?*const pane_elevation.Prepared,
) error{OutOfMemory}!?Layer {
    return renderKeyOver(alloc, key, style, prepared, null);
}

/// `renderKey`, with the desk a glass body is composed over (T2833). Null
/// for a glass body without the desk its key names.
pub fn renderKeyOver(
    alloc: std.mem.Allocator,
    key: Key,
    style: pane_elevation.CardStyle,
    prepared: ?*const pane_elevation.Prepared,
    desk: ?Desk,
) error{OutOfMemory}!?Layer {
    if (!key.casts()) return null;
    if (key.body) |b| if (b.glass) |g| {
        const d = desk orelse return null;
        if (!g.over(d)) return null;
    };
    const reach = pane_elevation.shadowReachPx(style.scale);
    const lw = key.w + 2 * reach;
    const lh = key.h + 2 * reach;
    const px = try alloc.alloc(u32, @intCast(lw * lh));
    errdefer alloc.free(px);
    @memset(px, 0xFFFF_FFFF);
    var at: pane_elevation.Card = .{
        .left = reach,
        .top = reach,
        .right = reach + key.w,
        .bottom = reach + key.h,
        .shadow = key.shadow,
    };
    const radius: f32 = @floatFromInt(pane_elevation.radiusPx(style.scale));
    if (key.body) |b| if (b.glass) |g| {
        at.fill = b.own;
        at.head = b.head;
        at.head_bottom = at.top + b.head_rows;
        at.head_glass = g.head_glass;
        at.sheet = g.sheet;
        try renderGlassBody(alloc, px, lw, lh, at, b.fill, g, desk.?, style, prepared, radius);
        for (key.mask.slice()) |o| clearUnderCard(px, lw, lh, .{
            .left = reach + o.left,
            .top = reach + o.top,
            .right = reach + o.right,
            .bottom = reach + o.bottom,
        }, radius);
        return .{ .px = px, .w = lw, .h = lh, .reach = reach, .key = key };
    };
    if (key.body) |b| {
        // The card's whole compose over a black desk and over a white one
        // (T2742). Every pixel the compose lays is a mix of the card's own
        // colours and the desk under it - `cov * colour + (1 - cov) * k *
        // desk` - so over black it is the premultiplied colour and the step
        // to white is what of the desk shows: 255 - that step is the alpha.
        at.fill = b.own;
        at.head = b.head;
        at.head_bottom = at.top + b.head_rows;
        var solid = style;
        solid.fill = b.fill;
        solid.glows = &.{};
        const dark = try alloc.alloc(u32, px.len);
        defer alloc.free(dark);
        @memset(dark, 0xFF00_0000);
        pane_elevation.paintCardsWith(px, @intCast(lw), @intCast(lh), &.{at}, solid, prepared);
        pane_elevation.paintCardsWith(dark, @intCast(lw), @intCast(lh), &.{at}, solid, prepared);
        for (px, dark) |*p, d| {
            const shows = ((p.* >> 8) & 0xFF) -| ((d >> 8) & 0xFF);
            const a: u32 = 255 - shows;
            var out: u32 = a << 24;
            var k: u5 = 0;
            while (k < 24) : (k += 8) out |= @min((d >> k) & 0xFF, a) << k;
            p.* = out;
        }
    } else {
        pane_elevation.paintCardShadows(px, @intCast(lw), @intCast(lh), &.{at}, style, prepared);
        // White under the shadow: every channel is 255 * k. Its alpha is 1 - k.
        for (px) |*p| p.* = @as(u32, 255 - ((p.* >> 8) & 0xFF)) << 24;
        clearUnderCard(px, lw, lh, at, radius);
    }
    for (key.mask.slice()) |o| clearUnderCard(px, lw, lh, .{
        .left = reach + o.left,
        .top = reach + o.top,
        .right = reach + o.right,
        .bottom = reach + o.bottom,
    }, radius);
    return .{ .px = px, .w = lw, .h = lh, .reach = reach, .key = key };
}

/// A glass card's body over its shadow (T2833), into `px` (`lw` x `lh`, the
/// layer, `at` the card in it). The desk compose `P` of the card over the
/// desk `D` where it lies is `cov * card + (1 - cov) * (1 - s) * D` (`s`
/// the card's own shadow, `cov` how much of the pixel the card covers): the
/// layer is `P - keep * D` at alpha `1 - keep`, so laid over that same desk
/// it gives back `P` exactly, however the sheet was mixed, for any `keep`
/// that leaves the channels in range. `keep` is how much of a change in the
/// desk the pixel passes on (`passes`, measured): a glide carries the layer
/// over desk it was not composed on, and through the sheet that desk shows
/// as it would in the compose, to within a few levels (24 baked opaque,
/// `keep = (1 - cov) * (1 - s)`). Past the card it is the shadow-only layer.
fn renderGlassBody(
    alloc: std.mem.Allocator,
    px: []u32,
    lw: i32,
    lh: i32,
    at: pane_elevation.Card,
    fill: color_math.Rgb,
    g: Glass,
    desk: Desk,
    style: pane_elevation.CardStyle,
    prepared: ?*const pane_elevation.Prepared,
    radius: f32,
) error{OutOfMemory}!void {
    const reach = at.left;
    const uw: usize = @intCast(lw);
    // The card's own shadow alone, over white: its keep, per pixel.
    const shade = try alloc.alloc(u32, px.len);
    defer alloc.free(shade);
    @memset(shade, 0xFFFF_FFFF);
    pane_elevation.paintCardShadows(shade, @intCast(lw), @intCast(lh), &.{at}, style, prepared);
    // The card composed over the desk under the layer, and over a desk a
    // step off in every channel: how much of a change in the desk each pixel
    // passes on. A glide carries the layer over desk it was not composed
    // on, so it lets that much of it through. Two buffers, not four: the
    // desk is read again where it is needed.
    const under = Under{ .desk = desk, .ox = g.x - reach, .oy = g.y - reach };
    const moved = try alloc.alloc(u32, px.len);
    defer alloc.free(moved);
    for (0..@intCast(lh)) |ly| for (0..uw) |lx| {
        const d = under.at(lx, ly);
        px[ly * uw + lx] = d;
        moved[ly * uw + lx] = nudge(d);
    };
    var sheet_style = style;
    sheet_style.fill = fill;
    sheet_style.glows = &.{};
    pane_elevation.paintCardsWith(px, @intCast(lw), @intCast(lh), &.{at}, sheet_style, prepared);
    pane_elevation.paintCardsWith(moved, @intCast(lw), @intCast(lh), &.{at}, sheet_style, prepared);
    const ri: i32 = @intFromFloat(radius);
    for (0..@intCast(lh)) |ly| for (0..uw) |lx| {
        const i = ly * uw + lx;
        const x: i32 = @intCast(lx);
        const y: i32 = @intCast(ly);
        // Two pixels in from a straight side, or past the corners' radius,
        // a pixel is the card's alone (`clearUnderCard`'s test).
        const deep = (y >= at.top + ri and y < at.bottom - ri and x >= at.left + 2 and x < at.right - 2) or
            (y >= at.top + 2 and y < at.bottom - 2 and x >= at.left + ri and x < at.right - ri);
        const cov: f32 = if (deep) 1 else std.math.clamp(0.5 - pane_elevation.roundRectDistance(@as(f32, @floatFromInt(x)) + 0.5, @as(f32, @floatFromInt(y)) + 0.5, at, radius), 0, 1);
        if (cov <= 0) {
            px[i] = (255 - ((shade[i] >> 8) & 0xFF)) << 24;
            continue;
        }
        const d0 = under.at(lx, ly);
        const keep = passes(px[i], moved[i], d0, nudge(d0));
        const a: u32 = @intFromFloat(@round((1 - keep) * 255.0));
        var out: u32 = a << 24;
        var k: u5 = 0;
        while (k < 24) : (k += 8) {
            const p: f32 = @floatFromInt((px[i] >> k) & 0xFF);
            const d: f32 = @floatFromInt((d0 >> k) & 0xFF);
            const v = std.math.clamp(@round(p - keep * d), 0, @as(f32, @floatFromInt(a)));
            out |= @as(u32, @intFromFloat(v)) << k;
        }
        px[i] = out;
    };
}

/// The desk under a layer whose top-left is at (`ox`, `oy`) on it, opaque.
/// Off the desk only a shadow reaches, which needs none of it.
const Under = struct {
    desk: Desk,
    ox: i32,
    oy: i32,

    fn at(self: Under, lx: usize, ly: usize) u32 {
        const dx = self.ox + @as(i32, @intCast(lx));
        const dy = self.oy + @as(i32, @intCast(ly));
        if (dx < 0 or dy < 0 or dx >= self.desk.w or dy >= self.desk.h) return 0xFF00_0000;
        return 0xFF00_0000 | (self.desk.pixels[@intCast(dy * self.desk.w + dx)] & 0x00FF_FFFF);
    }
};

/// The step `renderGlassBody` measures a pixel's response to the desk over:
/// a desk channel moved this far, toward the middle so it never clips.
const NUDGE: u32 = 32;

fn nudge(p: u32) u32 {
    var out: u32 = p & 0xFF00_0000;
    var k: u5 = 0;
    while (k < 24) : (k += 8) {
        const c = (p >> k) & 0xFF;
        out |= (if (c < 128) c + NUDGE else c - NUDGE) << k;
    }
    return out;
}

/// How much of a change in the desk a composed pixel passes on (T2833), 0..1:
/// its step between composes over `d0` and `d1`, over the desk's step,
/// averaged over the channels - a layer has one alpha for all three. A
/// solid compose passes on exactly the share the card leaves open; a glass
/// sheet passes on most of it, since it is the desk seen through a tint.
fn passes(p0: u32, p1: u32, d0: u32, d1: u32) f32 {
    var sum: f32 = 0;
    var k: u5 = 0;
    while (k < 24) : (k += 8) {
        const dp = @as(f32, @floatFromInt((p1 >> k) & 0xFF)) - @as(f32, @floatFromInt((p0 >> k) & 0xFF));
        const dd = @as(f32, @floatFromInt((d1 >> k) & 0xFF)) - @as(f32, @floatFromInt((d0 >> k) & 0xFF));
        sum += dp / dd;
    }
    return std.math.clamp(sum / 3, 0, 1);
}

/// Which way a card changes length (T2832): along `x` a card folding into a
/// strip beside it, along `y` one folding into a strip above or below it.
pub const Stretch = enum { x, y };

/// A layer that fits a card of ANY length along `stretch` (T2832), rendered
/// once: the card at a `template` length, cut into a leading cap, a one-pixel
/// middle slice and a trailing cap. Laid with the caps at the card's two ends
/// and the slice stretched between them, it is the layer `renderKey` would
/// render at that length - so a card folding into its strip or opening out
/// of it, which changes length on every frame, renders nothing per frame.
///
/// It holds because every pixel of a layer more than `sliceInset` in from
/// both of the card's ends along the axis is the same down the whole run:
/// the fill and rim are straight there, the corners are inside the caps, and
/// the shadow is the Gaussian tail across the nearest straight side. The head
/// band runs the card's whole width, so it is uniform along `x`; along `y`
/// the cap reaches past it. A layer kept off a neighbour is not (`Mask`).
pub const Sliced = struct {
    /// The layer at the template length.
    layer: Layer,
    stretch: Stretch,
    /// The leading cap's extent in the layer's pixels (the reach outside the
    /// card plus `inset` inside it); the slice is the row or column after it,
    /// and the trailing cap is everything after the slice.
    cap: i32,
    /// How far in from each end the slice is cut, in the card's pixels.
    inset: i32,

    pub fn deinit(self: *Sliced, alloc: std.mem.Allocator) void {
        self.layer.deinit(alloc);
        self.* = undefined;
    }

    /// The template layer's length along the axis.
    pub fn templateLen(self: *const Sliced) i32 {
        return switch (self.stretch) {
            .x => self.layer.w,
            .y => self.layer.h,
        };
    }

    /// The trailing cap's extent along the axis.
    pub fn trailCap(self: *const Sliced) i32 {
        return self.templateLen() - self.cap - 1;
    }

    /// The pixel run of the template along the axis at `i`, the other axis
    /// whole: what the slice or a cap pixel at `i` is.
    fn at(self: *const Sliced, i: i32, j: i32) u32 {
        const l = &self.layer;
        return switch (self.stretch) {
            .x => l.px[@intCast(j * l.w + i)],
            .y => l.px[@intCast(i * l.w + j)],
        };
    }

    /// The layer for a card `len` long along the axis (the card's own
    /// length, not the layer's), laid out of the three pieces the way the
    /// compositor lays them: the leading cap, the slice repeated, the
    /// trailing cap. Null when `len` is shorter than the template's card -
    /// the caps would overlap.
    pub fn assemble(self: *const Sliced, alloc: std.mem.Allocator, len: i32) error{OutOfMemory}!?Layer {
        const reach = self.layer.reach;
        const out_len = len + 2 * reach;
        if (out_len < self.templateLen()) return null;
        const across = switch (self.stretch) {
            .x => self.layer.h,
            .y => self.layer.w,
        };
        const lw = if (self.stretch == .x) out_len else across;
        const lh = if (self.stretch == .x) across else out_len;
        const px = try alloc.alloc(u32, @intCast(lw * lh));
        const trail = self.trailCap();
        var i: i32 = 0;
        while (i < out_len) : (i += 1) {
            // Which template run this output run is.
            const src: i32 = if (i < self.cap) i else if (i >= out_len - trail) self.templateLen() - (out_len - i) else self.cap;
            var j: i32 = 0;
            while (j < across) : (j += 1) {
                const o: usize = @intCast(if (self.stretch == .x) j * lw + i else i * lw + j);
                px[o] = self.at(src, j);
            }
        }
        var key = self.layer.key;
        switch (self.stretch) {
            .x => key.w = len,
            .y => key.h = len,
        }
        return .{ .px = px, .w = lw, .h = lh, .reach = reach, .key = key };
    }
};

/// How far in from each end of a card a `Sliced` layer's slice is cut:
/// `pane_elevation.edgeInnerPx`, past the corner's curve by the deepest
/// shadow's drop - the shadow is the Gaussian tail across the nearest edge
/// (`shadowAlpha`), so past its corner patch it no longer depends on where
/// the card ends. (Measured minimum, T2832: the radius along `x`; along `y`,
/// where the drop moves the patch, 17 / 28 / 36 px at 1x / 1.5x / 2x against
/// this bound's 22 / 32 / 41.) Along `y` it reaches past a head band too.
pub fn sliceInset(key: Key, stretch: Stretch, scale: f32) i32 {
    const base = pane_elevation.edgeInnerPx(scale);
    if (stretch == .y) if (key.body) |b| if (b.head != null) return @max(base, b.head_rows + 2);
    return base;
}

/// `key`'s layer as a `Sliced` one along `stretch` (T2832). Null when the
/// card casts nothing, is too short for its caps (`key`'s length below the
/// template's: render it whole, it is small), or is kept off a neighbour - a
/// mask's place along the card is not the same down its run, so it cannot be
/// stretched.
pub fn renderSliced(
    alloc: std.mem.Allocator,
    key: Key,
    stretch: Stretch,
    style: pane_elevation.CardStyle,
    prepared: ?*const pane_elevation.Prepared,
) error{OutOfMemory}!?Sliced {
    if (!key.casts() or key.mask.n != 0) return null;
    const inset = sliceInset(key, stretch, style.scale);
    const tlen = 2 * inset + 1;
    const len = switch (stretch) {
        .x => key.w,
        .y => key.h,
    };
    if (len < tlen) return null;
    var t = key;
    switch (stretch) {
        .x => t.w = tlen,
        .y => t.h = tlen,
    }
    const layer = (try renderKey(alloc, t, style, prepared)) orelse return null;
    return .{ .layer = layer, .stretch = stretch, .cap = layer.reach + inset, .inset = inset };
}

/// Clear the layer where `card` (in the layer's own pixels) covers it:
/// wholly inside its straight sides, and by the card's coverage along its
/// antialiased edge and corners. Clipped to the layer, so a neighbour that
/// only partly lies in it clears only that part.
fn clearUnderCard(px: []u32, lw: i32, lh: i32, card: pane_elevation.Card, radius: f32) void {
    const ri: i32 = @intFromFloat(radius);
    var y = @max(card.top, 0);
    while (y < @min(card.bottom, lh)) : (y += 1) {
        const row = px[@intCast(y * lw)..][0..@intCast(lw)];
        const side_rows = y >= card.top + ri and y < card.bottom - ri;
        const edge_rows = y >= card.top + 2 and y < card.bottom - 2;
        var x = @max(card.left, 0);
        while (x < @min(card.right, lw)) : (x += 1) {
            // Two pixels in from a straight side, or past the corners'
            // radius, a pixel is the card's alone.
            const deep = (side_rows and x >= card.left + 2 and x < card.right - 2) or
                (edge_rows and x >= card.left + ri and x < card.right - ri);
            const i: usize = @intCast(x);
            if (deep) {
                row[i] = 0;
                continue;
            }
            const d = pane_elevation.roundRectDistance(@as(f32, @floatFromInt(x)) + 0.5, @as(f32, @floatFromInt(y)) + 0.5, card, radius);
            const open = std.math.clamp(0.5 + d, 0, 1);
            // Premultiplied, so every channel scales with the alpha: a
            // body's colour as well as a shadow's black (T2742).
            var out: u32 = 0;
            var k: u5 = 0;
            while (true) : (k += 8) {
                const c: f32 = @floatFromInt((row[i] >> k) & 0xFF);
                out |= @as(u32, @intFromFloat(@round(c * open))) << k;
                if (k == 24) break;
            }
            row[i] = out;
        }
    }
}

/// `src` (premultiplied) over an opaque `dst`: what the compositor shows
/// where a layer pixel lies over the desk.
pub fn over(dst: u32, src: u32) u32 {
    const a = src >> 24;
    if (a == 0) return dst;
    const keep = 255 - a;
    var out: u32 = dst & 0xFF00_0000;
    var k: u5 = 0;
    while (k < 24) : (k += 8) {
        const c = (dst >> k) & 0xFF;
        const s = (src >> k) & 0xFF;
        const v: u32 = @min(255, s + (c * keep + 127) / 255);
        out |= v << k;
    }
    return out;
}

/// Lay `layer` over `buf` (`w` x `h`) at `x`, `y`, clipped to the buffer.
pub fn composite(buf: []u32, w: i32, h: i32, layer: *const Layer, x: i32, y: i32) void {
    var ly: i32 = 0;
    while (ly < layer.h) : (ly += 1) {
        const by = y + ly;
        if (by < 0 or by >= h) continue;
        var lx: i32 = 0;
        while (lx < layer.w) : (lx += 1) {
            const bx = x + lx;
            if (bx < 0 or bx >= w) continue;
            const i: usize = @intCast(by * w + bx);
            buf[i] = over(buf[i], layer.px[@intCast(ly * layer.w + lx)]);
        }
    }
}

const testing = std.testing;

fn channelDiff(a: u32, b: u32) u32 {
    var m: u32 = 0;
    var k: u5 = 0;
    while (k < 24) : (k += 8) {
        const x: i32 = @intCast((a >> k) & 0xFF);
        const y: i32 = @intCast((b >> k) & 0xFF);
        m = @max(m, @abs(x - y));
    }
    return m;
}

fn testDesk(buf: []u32, w: usize, h: usize) void {
    for (0..h) |y| for (0..w) |x| {
        const r: u32 = @intCast(30 + (x * 90) / w);
        const g: u32 = @intCast(50 + (y * 70) / h);
        const b: u32 = @intCast(80 + ((x + y) * 60) / (w + h));
        buf[y * w + x] = 0xFF00_0000 | (r << 16) | (g << 8) | b;
    };
}

/// The widest gap, over pixels that are `margin` or more outside every card
/// (`out`) or the same distance inside one (`in`), between the desk compose
/// with its shadows and the shadowless one with each card's layer laid over.
const Gap = struct { out: u32 = 0, edge: u32 = 0, in: u32 = 0 };

fn compareCompose(cards: []const pane_elevation.Card, style: pane_elevation.CardStyle, w: usize, h: usize) !Gap {
    return compareWith(cards, style, w, h, true);
}

fn compareWith(cards: []const pane_elevation.Card, style: pane_elevation.CardStyle, w: usize, h: usize, lay: bool) !Gap {
    return compareLaid(cards, style, w, h, lay, false);
}

/// `compareWith`, each layer kept off the other cards (`mask`, T2741) or
/// not; the inside of a card is then also where a neighbour's layer would
/// have darkened it.
fn compareLaid(cards: []const pane_elevation.Card, style: pane_elevation.CardStyle, w: usize, h: usize, lay: bool, mask: bool) !Gap {
    const alloc = testing.allocator;
    const want = try alloc.alloc(u32, w * h);
    defer alloc.free(want);
    const got = try alloc.alloc(u32, w * h);
    defer alloc.free(got);
    testDesk(want, w, h);
    @memcpy(got, want);
    pane_elevation.paintCards(want, w, h, cards, style);
    const bare = try alloc.alloc(pane_elevation.Card, cards.len);
    defer alloc.free(bare);
    for (cards, bare) |c, *b| {
        b.* = c;
        b.shadow = 0;
    }
    pane_elevation.paintCards(got, w, h, bare, style);
    var prep = pane_elevation.prepare(style);
    defer prep.deinit();
    if (lay) for (cards) |c| {
        var layer = (try (if (mask) renderMasked(alloc, c, cards, style, &prep) else render(alloc, c, style, &prep))) orelse continue;
        defer layer.deinit(alloc);
        const o = layer.origin(c);
        composite(got, @intCast(w), @intCast(h), &layer, o[0], o[1]);
    };
    const radius: f32 = @floatFromInt(pane_elevation.radiusPx(style.scale));
    var gap: Gap = .{};
    for (0..h) |y| for (0..w) |x| {
        var nearest: f32 = std.math.inf(f32);
        for (cards) |c| nearest = @min(nearest, pane_elevation.roundRectDistance(@as(f32, @floatFromInt(x)) + 0.5, @as(f32, @floatFromInt(y)) + 0.5, c, radius));
        const diff = channelDiff(want[y * w + x], got[y * w + x]);
        if (nearest >= 1.5) gap.out = @max(gap.out, diff) else if (nearest <= -1.5) gap.in = @max(gap.in, diff) else gap.edge = @max(gap.edge, diff);
    };
    return gap;
}

test "T2740: a card's layer over the shadowless desk is the desk compose's shadow" {
    const style: pane_elevation.CardStyle = .{ .fill = .{ .r = 24, .g = 26, .b = 30 }, .is_light = false, .scale = 1.5 };
    // Far enough apart that neither shadow reaches the other card.
    const cards = [_]pane_elevation.Card{
        .{ .left = 40, .top = 30, .right = 210, .bottom = 160 },
        .{ .left = 300, .top = 60, .right = 420, .bottom = 250, .shadow = 0.55 },
    };
    // The comparison can fail: the shadowless desk with no layer over it is
    // far from the baked shadow.
    try testing.expect((try compareWith(&cards, style, 480, 300, false)).out > 20);
    const gap = try compareCompose(&cards, style, 480, 300);
    // On the desk: the two levels the patch already allows itself (T2450),
    // and one more for the compositor's own rounding.
    try testing.expect(gap.out <= 3);
    // Under the card the fill is the same pixels: no shadow reaches it.
    try testing.expectEqual(@as(u32, 0), gap.in);
    // The one-pixel antialiased edge mixes in the other order: the desk has
    // the fill over the plain desk, the layer then darkens the mix by the
    // share the card leaves open, where the baked compose darkened only the
    // desk part. The gap is fill * cov * (1 - cov) * alpha, at most a
    // quarter of the shadow's strength over a light fill (9 levels on a
    // near-white card).
    try testing.expect(gap.edge <= 12);
}

test "T2740: the same holds on a light window and a glass one" {
    const cards = [_]pane_elevation.Card{.{ .left = 50, .top = 40, .right = 230, .bottom = 170 }};
    const light: pane_elevation.CardStyle = .{ .fill = .{ .r = 250, .g = 250, .b = 248 }, .is_light = true, .scale = 1.0 };
    const g1 = try compareCompose(&cards, light, 300, 230);
    try testing.expect(g1.out <= 3 and g1.in == 0 and g1.edge <= 12);
    const glass: pane_elevation.CardStyle = .{ .fill = .{ .r = 20, .g = 22, .b = 28 }, .is_light = false, .scale = 2.0, .glass = true };
    const g2 = try compareCompose(&cards, glass, 300, 230);
    try testing.expect(g2.out <= 3 and g2.in == 0 and g2.edge <= 12);
}

test "T2740: overlapping shadows on the desk multiply, laid one over the other" {
    const style: pane_elevation.CardStyle = .{ .fill = .{ .r = 24, .g = 26, .b = 30 }, .is_light = false, .scale = 1.0 };
    // Side by side across a gap narrower than the reach: the shadows meet in
    // the gap. Only the desk is compared - a neighbour's rim under the other
    // card's layer is the compositor tree's question (T2741), not this one's.
    const cards = [_]pane_elevation.Card{
        .{ .left = 20, .top = 20, .right = 150, .bottom = 140 },
        .{ .left = 162, .top = 20, .right = 290, .bottom = 140 },
    };
    const gap = try compareCompose(&cards, style, 320, 180);
    try testing.expect(gap.out <= 4);
}

test "T2741: a layer kept off its neighbour leaves the neighbour's rim and edge as the desk has them" {
    // A card above another across a gap narrower than the reach (a split's
    // top and bottom panes): the shadow falls downwards, so the upper card's
    // crosses the gap at strength onto the lower card's top rim.
    const reach = pane_elevation.shadowReachPx(1.0);
    const gap_px: i32 = 8;
    try testing.expect(gap_px < reach);
    const stacked = [_]pane_elevation.Card{
        .{ .left = 30, .top = 20, .right = 250, .bottom = 110 },
        .{ .left = 30, .top = 110 + gap_px, .right = 250, .bottom = 210 },
    };
    const light: pane_elevation.CardStyle = .{ .fill = .{ .r = 250, .g = 250, .b = 248 }, .is_light = true, .scale = 1.0 };
    // Unmasked, the upper layer lies over the lower card: its edge and its
    // inside (where only the pane visual would cover it) come out darker
    // than the desk compose's - what the mask is for.
    const bare = try compareLaid(&stacked, light, 290, 240, true, false);
    // (Measured: 12 levels inside, 13 on the edge, at 8 px.)
    try testing.expect(bare.in >= 10);
    try testing.expect(bare.edge > 12);
    // Masked: the neighbour's pixels are the desk's, its antialiased edge
    // within T2740's own-edge bound, and the gap where the two shadows meet
    // multiplies as before.
    const kept = try compareLaid(&stacked, light, 290, 240, true, true);
    try testing.expectEqual(@as(u32, 0), kept.in);
    try testing.expect(kept.edge <= 12);
    try testing.expect(kept.out <= 4);
    // Side by side on a dark window at 1.5x, and dark glass at 2x.
    const dark: pane_elevation.CardStyle = .{ .fill = .{ .r = 24, .g = 26, .b = 30 }, .is_light = false, .scale = 1.5 };
    const side = [_]pane_elevation.Card{
        .{ .left = 20, .top = 24, .right = 160, .bottom = 150 },
        .{ .left = 172, .top = 24, .right = 300, .bottom = 150 },
        .{ .left = 20, .top = 162, .right = 300, .bottom = 230 },
    };
    const kd = try compareLaid(&side, dark, 340, 270, true, true);
    try testing.expect(kd.in == 0 and kd.edge <= 12 and kd.out <= 4);
    const glass: pane_elevation.CardStyle = .{ .fill = .{ .r = 20, .g = 22, .b = 28 }, .is_light = false, .scale = 2.0, .glass = true };
    const kg = try compareLaid(&side, glass, 340, 270, true, true);
    // On glass the desk compose lets a neighbour's shadow through the sheet
    // a little (measured 4 levels), where the mask keeps it off. Those are
    // pixels under the pane visual, which paints its own sheet, so only the
    // rim and edge are on screen - and they hold.
    try testing.expect(kg.in <= 6 and kg.edge <= 12 and kg.out <= 4);
}

test "T2741: the mask names only neighbours in reach, relative to the card, so a pair that moves together keeps its layers" {
    const style: pane_elevation.CardStyle = .{ .fill = .{ .r = 24, .g = 26, .b = 30 }, .is_light = false, .scale = 1.0 };
    const reach = pane_elevation.shadowReachPx(style.scale);
    const a: pane_elevation.Card = .{ .left = 100, .top = 100, .right = 200, .bottom = 180 };
    const near: pane_elevation.Card = .{ .left = 208, .top = 100, .right = 300, .bottom = 180 };
    const far: pane_elevation.Card = .{ .left = 200 + reach + 5, .top = 100, .right = 400 + reach, .bottom = 180 };
    const k = Key.masked(a, style, &.{ a, near, far });
    try testing.expectEqual(@as(u8, 1), k.mask.n);
    try testing.expectEqual(Mask.Rel{ .left = 108, .top = 0, .right = 200, .bottom = 80 }, k.mask.r[0]);
    // Both moved by the same amount: the same key.
    var a2 = a;
    var n2 = near;
    inline for (.{ &a2, &n2 }) |c| {
        c.left += 37;
        c.right += 37;
        c.top -= 11;
        c.bottom -= 11;
    }
    try testing.expect(std.meta.eql(k, Key.masked(a2, style, &.{ a2, n2 })));
    // The neighbour moved on its own: a new picture.
    var n3 = near;
    n3.left += 3;
    try testing.expect(!std.meta.eql(k, Key.masked(a, style, &.{ a, n3 })));
    // No neighbour: the plain key.
    try testing.expect(std.meta.eql(Key.of(a, style), Key.masked(a, style, &.{ a, far })));
}

test "T2740: a layer depends on the card's size and share, never on where it is" {
    const style: pane_elevation.CardStyle = .{ .fill = .{ .r = 24, .g = 26, .b = 30 }, .is_light = false, .scale = 1.25 };
    const a: pane_elevation.Card = .{ .left = 10, .top = 10, .right = 130, .bottom = 90 };
    const b: pane_elevation.Card = .{ .left = 517, .top = -33, .right = 637, .bottom = 47 };
    try testing.expectEqual(Key.of(a, style), Key.of(b, style));
    var la = (try render(testing.allocator, a, style, null)).?;
    defer la.deinit(testing.allocator);
    var lb = (try render(testing.allocator, b, style, null)).?;
    defer lb.deinit(testing.allocator);
    try testing.expectEqualSlices(u32, la.px, lb.px);
    try testing.expectEqual([2]i32{ 10 - la.reach, 10 - la.reach }, la.origin(a));
    // A new width or share is a new picture.
    var wider = a;
    wider.right += 1;
    try testing.expect(!std.meta.eql(Key.of(a, style), Key.of(wider, style)));
    var fainter = a;
    fainter.shadow = 0.5;
    try testing.expect(!std.meta.eql(Key.of(a, style), Key.of(fainter, style)));
    // Nothing to render for a card that casts nothing.
    fainter.shadow = 0;
    try testing.expect((try render(testing.allocator, fainter, style, null)) == null);
}

test "T2740: the layer is clear under the card, darkest just below it, and gone at its reach" {
    const style: pane_elevation.CardStyle = .{ .fill = .{ .r = 24, .g = 26, .b = 30 }, .is_light = false, .scale = 1.0 };
    const card: pane_elevation.Card = .{ .left = 0, .top = 0, .right = 200, .bottom = 120 };
    var l = (try render(testing.allocator, card, style, null)).?;
    defer l.deinit(testing.allocator);
    const r = l.reach;
    try testing.expectEqual(@as(i32, 200 + 2 * r), l.w);
    try testing.expectEqual(@as(i32, 120 + 2 * r), l.h);
    // Under the middle of the card, and in from its corners.
    try testing.expectEqual(@as(u8, 0), l.alphaAt(r + 100, r + 60));
    try testing.expectEqual(@as(u8, 0), l.alphaAt(r + 20, r + 20));
    // Below the card's bottom edge the shadow is stronger than above its top
    // (it falls downwards) and fades out towards the reach.
    const below = l.alphaAt(r + 100, r + 121);
    const above = l.alphaAt(r + 100, r - 2);
    try testing.expect(below > 0);
    try testing.expect(below > above);
    try testing.expect(l.alphaAt(r + 100, l.h - 1) < below);
    try testing.expectEqual(@as(u8, 0), l.alphaAt(0, 0));
    // Black, premultiplied: nothing in the colour channels.
    for (l.px) |p| try testing.expectEqual(@as(u32, 0), p & 0x00FF_FFFF);
}

/// The desk compose with every card baked, against the bare desk with each
/// card's body layer laid over it (T2742): the desk under a riding card
/// holds nothing of it.
fn compareBodies(cards: []const pane_elevation.Card, style: pane_elevation.CardStyle, w: usize, h: usize) !Gap {
    const alloc = testing.allocator;
    const want = try alloc.alloc(u32, w * h);
    defer alloc.free(want);
    const got = try alloc.alloc(u32, w * h);
    defer alloc.free(got);
    testDesk(want, w, h);
    @memcpy(got, want);
    pane_elevation.paintCards(want, w, h, cards, style);
    for (cards) |c| {
        const key = Key.withBody(c, style, cards) orelse return error.NoBody;
        var layer = (try renderKey(alloc, key, style, null)) orelse return error.NoLayer;
        defer layer.deinit(alloc);
        const o = layer.origin(c);
        composite(got, @intCast(w), @intCast(h), &layer, o[0], o[1]);
    }
    const radius: f32 = @floatFromInt(pane_elevation.radiusPx(style.scale));
    var gap: Gap = .{};
    for (0..h) |y| for (0..w) |x| {
        var nearest: f32 = std.math.inf(f32);
        for (cards) |c| nearest = @min(nearest, pane_elevation.roundRectDistance(@as(f32, @floatFromInt(x)) + 0.5, @as(f32, @floatFromInt(y)) + 0.5, c, radius));
        const diff = channelDiff(want[y * w + x], got[y * w + x]);
        if (nearest >= 1.5) gap.out = @max(gap.out, diff) else if (nearest <= -1.5) gap.in = @max(gap.in, diff) else gap.edge = @max(gap.edge, diff);
    };
    return gap;
}

test "T2742: a card's body layer over the bare desk is the card the desk compose lays" {
    const dark: pane_elevation.CardStyle = .{ .fill = .{ .r = 24, .g = 26, .b = 30 }, .is_light = false, .scale = 1.5 };
    const one = [_]pane_elevation.Card{.{ .left = 40, .top = 30, .right = 210, .bottom = 160 }};
    // Measured 1 / 1 / 0 here, 2 / 3 / 0 for the viewer: tighter than a
    // shadow-only layer's edge (T2740's 12), since the edge is now mixed in
    // the compose's own order - fill over the shadowed desk.
    const g1 = try compareBodies(&one, dark, 300, 230);
    try testing.expect(g1.out <= 2 and g1.in == 0 and g1.edge <= 2);
    // A light window, and a viewer's page under a nav band in another colour.
    const light: pane_elevation.CardStyle = .{ .fill = .{ .r = 250, .g = 250, .b = 248 }, .is_light = true, .scale = 1.0 };
    const viewer = [_]pane_elevation.Card{.{
        .left = 50,
        .top = 40,
        .right = 230,
        .bottom = 170,
        .fill = .{ .r = 255, .g = 255, .b = 255 },
        .head = .{ .r = 236, .g = 236, .b = 240 },
        .head_bottom = 40 + 28,
    }};
    const g2 = try compareBodies(&viewer, light, 300, 230);
    try testing.expect(g2.out <= 3 and g2.in == 0 and g2.edge <= 4);
    // The control: laid as a shadow-only layer over the same bare desk, the
    // card is missing - what the body is for.
    const alloc = testing.allocator;
    var l = (try renderKey(alloc, Key.of(one[0], dark), dark, null)).?;
    defer l.deinit(alloc);
    var lb = (try renderKey(alloc, Key.withBody(one[0], dark, &.{}).?, dark, null)).?;
    defer lb.deinit(alloc);
    const mid = l.reach + 60;
    try testing.expectEqual(@as(u8, 0), l.alphaAt(mid, mid));
    try testing.expectEqual(@as(u8, 255), lb.alphaAt(mid, mid));
    // Deep inside it is the fill itself, opaque.
    try testing.expectEqual(@as(u32, 0xFF18_1A1E), lb.px[@intCast(mid * lb.w + mid)]);
}

test "T2742: neighbouring bodies across a gap narrower than the reach" {
    const reach = pane_elevation.shadowReachPx(1.0);
    const gap_px: i32 = 8;
    try testing.expect(gap_px < reach);
    const stacked = [_]pane_elevation.Card{
        .{ .left = 30, .top = 20, .right = 250, .bottom = 110 },
        .{ .left = 30, .top = 110 + gap_px, .right = 250, .bottom = 210 },
    };
    const light: pane_elevation.CardStyle = .{ .fill = .{ .r = 250, .g = 250, .b = 248 }, .is_light = true, .scale = 1.0 };
    const g = try compareBodies(&stacked, light, 290, 240);
    // Inside and on the desk as one card; the lower edge takes the upper
    // layer by its open share, T2741's own-edge bound.
    try testing.expect(g.in == 0 and g.out <= 4 and g.edge <= 12);
    const dark: pane_elevation.CardStyle = .{ .fill = .{ .r = 24, .g = 26, .b = 30 }, .is_light = false, .scale = 1.5 };
    const side = [_]pane_elevation.Card{
        .{ .left = 20, .top = 24, .right = 160, .bottom = 150 },
        .{ .left = 172, .top = 24, .right = 300, .bottom = 150 },
        .{ .left = 20, .top = 162, .right = 300, .bottom = 230 },
    };
    const gd = try compareBodies(&side, dark, 340, 270);
    try testing.expect(gd.in == 0 and gd.out <= 4 and gd.edge <= 12);
}

test "T2742: a body key keeps its picture wherever the card moves, and glass has none" {
    const style: pane_elevation.CardStyle = .{ .fill = .{ .r = 24, .g = 26, .b = 30 }, .is_light = false, .scale = 1.25 };
    const a: pane_elevation.Card = .{ .left = 10, .top = 10, .right = 130, .bottom = 90, .head = .{ .r = 50, .g = 50, .b = 60 }, .head_bottom = 30 };
    var b = a;
    b.left += 507;
    b.right += 507;
    b.top -= 43;
    b.bottom -= 43;
    b.head_bottom -= 43;
    const ka = Key.withBody(a, style, &.{}).?;
    try testing.expect(std.meta.eql(ka, Key.withBody(b, style, &.{}).?));
    try testing.expect(!std.meta.eql(ka, Key.of(a, style)));
    // A new colour is a new picture.
    var c = a;
    c.fill = .{ .r = 255, .g = 255, .b = 255 };
    try testing.expect(!std.meta.eql(ka, Key.withBody(c, style, &.{}).?));
    // A card that casts no shadow still has a body to lay.
    var faint = a;
    faint.shadow = 0;
    try testing.expect(Key.withBody(faint, style, &.{}).?.casts());
    var glass = style;
    glass.glass = true;
    try testing.expect(Key.withBody(a, glass, &.{}) == null);
}

/// The widest gap between the desk compose of a glass `card` on the test
/// desk and its body layer - composed with the card at `from` - laid over the
/// bare desk with the card at `card` (T2833). `from` == `card` is the layer
/// at rest; anything else is one a glide carried.
fn compareGlass(card: pane_elevation.Card, from: pane_elevation.Card, style: pane_elevation.CardStyle, w: usize, h: usize) !Gap {
    const alloc = testing.allocator;
    const want = try alloc.alloc(u32, w * h);
    defer alloc.free(want);
    const got = try alloc.alloc(u32, w * h);
    defer alloc.free(got);
    testDesk(want, w, h);
    @memcpy(got, want);
    const desk: Desk = .{ .pixels = got, .w = @intCast(w), .h = @intCast(h), .gen = 7 };
    const key = Key.withBodyOver(from, style, &.{}, desk) orelse return error.NoBody;
    var layer = (try renderKeyOver(alloc, key, style, null, desk)) orelse return error.NoLayer;
    defer layer.deinit(alloc);
    pane_elevation.paintCards(want, w, h, &.{card}, style);
    const o = layer.origin(card);
    composite(got, @intCast(w), @intCast(h), &layer, o[0], o[1]);
    const radius: f32 = @floatFromInt(pane_elevation.radiusPx(style.scale));
    var gap: Gap = .{};
    for (0..h) |y| for (0..w) |x| {
        const near = pane_elevation.roundRectDistance(@as(f32, @floatFromInt(x)) + 0.5, @as(f32, @floatFromInt(y)) + 0.5, card, radius);
        const diff = channelDiff(want[y * w + x], got[y * w + x]);
        if (near >= 1.5) gap.out = @max(gap.out, diff) else if (near <= -1.5) gap.in = @max(gap.in, diff) else gap.edge = @max(gap.edge, diff);
    };
    return gap;
}

test "T2833: a glass card's body layer over the bare desk is the card the desk compose lays" {
    const dark: pane_elevation.CardStyle = .{ .fill = .{ .r = 20, .g = 22, .b = 28 }, .is_light = false, .scale = 2.0, .glass = true };
    const light: pane_elevation.CardStyle = .{ .fill = .{ .r = 250, .g = 250, .b = 248 }, .is_light = true, .scale = 1.25, .glass = true };
    const card: pane_elevation.Card = .{ .left = 60, .top = 50, .right = 300, .bottom = 210 };
    // At rest: the compose itself, to the rounding of the layer's channels
    // and the compositor's blend (measured 2 / 1 / 1).
    const g1 = try compareGlass(card, card, dark, 400, 300);
    try testing.expect(g1.in <= 2 and g1.edge <= 2 and g1.out <= 2);
    const g2 = try compareGlass(card, card, light, 400, 300);
    try testing.expect(g2.in <= 2 and g2.edge <= 2 and g2.out <= 2);
    // A viewer's opaque page under a glass nav band.
    var viewer = card;
    viewer.fill = .{ .r = 255, .g = 255, .b = 255 };
    viewer.head = .{ .r = 236, .g = 236, .b = 240 };
    viewer.head_bottom = card.top + 30;
    viewer.head_glass = true;
    const g3 = try compareGlass(viewer, viewer, light, 400, 300);
    try testing.expect(g3.in <= 2 and g3.edge <= 2 and g3.out <= 2);
    // The control: a solid-style body (the T2742 two-desk extraction) laid
    // over the same desk is far from the glass compose - the linear-light
    // sheet is what a premultiplied tint cannot carry.
    const alloc = testing.allocator;
    var solid_style = dark;
    solid_style.glass = false;
    var tint = (try renderKey(alloc, Key.withBody(card, solid_style, &.{}).?, solid_style, null)).?;
    defer tint.deinit(alloc);
    const want = try alloc.alloc(u32, 400 * 300);
    defer alloc.free(want);
    const got = try alloc.alloc(u32, 400 * 300);
    defer alloc.free(got);
    testDesk(want, 400, 300);
    @memcpy(got, want);
    pane_elevation.paintCards(want, 400, 300, &.{card}, dark);
    const o = tint.origin(card);
    composite(got, 400, 300, &tint, o[0], o[1]);
    const mid: usize = 130 * 400 + 180;
    try testing.expect(channelDiff(want[mid], got[mid]) > 10);
}

test "T2833: a glass body carried by a glide stays within a few levels of the compose where it lands" {
    const dark: pane_elevation.CardStyle = .{ .fill = .{ .r = 20, .g = 22, .b = 28 }, .is_light = false, .scale = 2.0, .glass = true };
    const from: pane_elevation.Card = .{ .left = 40, .top = 50, .right = 240, .bottom = 210 };
    var to = from;
    to.left += 160;
    to.right += 160;
    to.top += 30;
    to.bottom += 30;
    // The test desk runs 90 levels of red across its 480 px and 70 of green
    // down its 300 - far steeper than a window's gradient - so a 160 px
    // glide puts ~30 levels of new desk under the card. Baked opaque, the
    // sheet came out 24 levels off on the rim and edge; passing the desk
    // through by each pixel's measured response (`passes`), 2 dark, 5 light
    // (the light sheet's mix bends more across the step), 2 for a viewer.
    const g = try compareGlass(to, from, dark, 480, 300);
    try testing.expect(g.in <= GLIDE_GAP and g.edge <= GLIDE_GAP and g.out <= 2);
    const light: pane_elevation.CardStyle = .{ .fill = .{ .r = 250, .g = 250, .b = 248 }, .is_light = true, .scale = 1.25, .glass = true };
    const gl = try compareGlass(to, from, light, 480, 300);
    try testing.expect(gl.in <= GLIDE_GAP and gl.edge <= GLIDE_GAP and gl.out <= 2);
    var vf = from;
    vf.fill = .{ .r = 255, .g = 255, .b = 255 };
    vf.head = .{ .r = 236, .g = 236, .b = 240 };
    vf.head_bottom = from.top + 30;
    vf.head_glass = true;
    var vt = vf;
    vt.left = to.left;
    vt.right = to.right;
    vt.top = to.top;
    vt.bottom = to.bottom;
    vt.head_bottom = to.top + 30;
    const gv = try compareGlass(vt, vf, light, 480, 300);
    try testing.expect(gv.in <= GLIDE_GAP and gv.edge <= GLIDE_GAP and gv.out <= 2);
    // At rest where it landed, the paint renders the true one.
    const r = try compareGlass(to, to, dark, 480, 300);
    try testing.expect(r.in <= 2 and r.edge <= 2 and r.out <= 2);
}

const GLIDE_GAP: u32 = 6;

test "T2833: a glass body key names where the card lies and which desk, and needs that desk" {
    const alloc = testing.allocator;
    const style: pane_elevation.CardStyle = .{ .fill = .{ .r = 20, .g = 22, .b = 28 }, .is_light = false, .scale = 1.5, .glass = true };
    var px = [_]u32{0} ** (200 * 150);
    const desk: Desk = .{ .pixels = &px, .w = 200, .h = 150, .gen = 3 };
    const a: pane_elevation.Card = .{ .left = 10, .top = 10, .right = 110, .bottom = 90 };
    var b = a;
    b.left += 40;
    b.right += 40;
    const ka = Key.withBodyOver(a, style, &.{}, desk).?;
    try testing.expect(ka.body.?.glass != null);
    // Moved, it is a new picture (a solid body's would be the same one).
    try testing.expect(!std.meta.eql(ka, Key.withBodyOver(b, style, &.{}, desk).?));
    // So is a new desk under it.
    var d2 = desk;
    d2.gen = 4;
    try testing.expect(!std.meta.eql(ka, Key.withBodyOver(a, style, &.{}, d2).?));
    // No desk, or a card hanging off it: no body.
    try testing.expect(Key.withBodyOver(a, style, &.{}, null) == null);
    var off = a;
    off.right = 230;
    try testing.expect(Key.withBodyOver(off, style, &.{}, desk) == null);
    // And a body that cannot be composed is no layer: no desk, or another one.
    try testing.expect((try renderKey(alloc, ka, style, null)) == null);
    try testing.expect((try renderKeyOver(alloc, ka, style, null, d2)) == null);
    var l = (try renderKeyOver(alloc, ka, style, null, desk)).?;
    defer l.deinit(alloc);
    // Deep in the sheet most of the desk shows through: it is glass.
    const deep = l.alphaAt(l.reach + 50, l.reach + 40);
    try testing.expect(deep > 0 and deep < 128);
    // Past the card it is the shadow-only layer, pixel for pixel.
    var sh = (try renderKey(alloc, Key.of(a, style), style, null)).?;
    defer sh.deinit(alloc);
    try testing.expectEqual(sh.px[3], l.px[3]);
    try testing.expectEqual(sh.px[@intCast((l.reach + 85) * l.w + 2)], l.px[@intCast((l.reach + 85) * l.w + 2)]);
    // A solid style never asks for the desk.
    var solid = style;
    solid.glass = false;
    try testing.expect(Key.withBodyOver(a, solid, &.{}, null).?.body.?.glass == null);
}

/// The widest channel gap between `key`'s layer rendered whole at every
/// length in `lens` and the same layer assembled from `s`'s pieces.
fn slicedGap(s: *const Sliced, key: Key, style: pane_elevation.CardStyle, lens: []const i32) !u32 {
    const alloc = testing.allocator;
    var worst: u32 = 0;
    for (lens) |len| {
        var k = key;
        switch (s.stretch) {
            .x => k.w = len,
            .y => k.h = len,
        }
        var want = (try renderKey(alloc, k, style, null)).?;
        defer want.deinit(alloc);
        var got = (try s.assemble(alloc, len)).?;
        defer got.deinit(alloc);
        try testing.expectEqual(want.w, got.w);
        try testing.expectEqual(want.h, got.h);
        try testing.expect(std.meta.eql(want.key, got.key));
        for (want.px, got.px) |a, b| {
            const da: u32 = @abs(@as(i32, @intCast(a >> 24)) - @as(i32, @intCast(b >> 24)));
            worst = @max(worst, @max(channelDiff(a, b), da));
        }
    }
    return worst;
}

test "T2832: a sliced layer stretched to any length is the layer rendered at that length" {
    const alloc = testing.allocator;
    const dark: pane_elevation.CardStyle = .{ .fill = .{ .r = 24, .g = 26, .b = 30 }, .is_light = false, .scale = 1.5 };
    const light: pane_elevation.CardStyle = .{ .fill = .{ .r = 250, .g = 250, .b = 248 }, .is_light = true, .scale = 1.0 };
    const glass: pane_elevation.CardStyle = .{ .fill = .{ .r = 20, .g = 22, .b = 28 }, .is_light = false, .scale = 2.0, .glass = true };
    const viewer: pane_elevation.Card = .{
        .left = 0,
        .top = 0,
        .right = 260,
        .bottom = 190,
        .fill = .{ .r = 255, .g = 255, .b = 255 },
        .head = .{ .r = 236, .g = 236, .b = 240 },
        .head_bottom = 28,
    };
    const plain: pane_elevation.Card = .{ .left = 0, .top = 0, .right = 240, .bottom = 170 };
    const Case = struct { card: pane_elevation.Card, style: pane_elevation.CardStyle, body: bool };
    const cases = [_]Case{
        .{ .card = plain, .style = dark, .body = false },
        .{ .card = plain, .style = glass, .body = false },
        .{ .card = plain, .style = dark, .body = true },
        .{ .card = plain, .style = light, .body = true },
        .{ .card = viewer, .style = light, .body = true },
        .{ .card = viewer, .style = dark, .body = true },
    };
    for (cases) |c| for ([_]Stretch{ .x, .y }) |st| {
        const key = if (c.body) Key.withBody(c.card, c.style, &.{}).? else Key.of(c.card, c.style);
        var s = (try renderSliced(alloc, key, st, c.style, null)).?;
        defer s.deinit(alloc);
        const tcard = 2 * s.inset + 1;
        // The template's own length, one past it, and a fold's whole run.
        const gap = try slicedGap(&s, key, c.style, &.{ tcard, tcard + 1, tcard + 37, 300, 611 });
        try testing.expectEqual(@as(u32, 0), gap);
        // Shorter than the template: the caps would overlap.
        try testing.expect((try s.assemble(alloc, tcard - 1)) == null);
    };
}

/// `key`'s layer sliced along `stretch` with the slice cut `inset` in.
fn slicedAt(key: Key, stretch: Stretch, style: pane_elevation.CardStyle, inset: i32) !Sliced {
    var t = key;
    switch (stretch) {
        .x => t.w = 2 * inset + 1,
        .y => t.h = 2 * inset + 1,
    }
    const layer = (try renderKey(testing.allocator, t, style, null)).?;
    return .{ .layer = layer, .stretch = stretch, .cap = layer.reach + inset, .inset = inset };
}

test "T2832: the slice must be cut past the corner and the shadow's drop - a shorter cap shows" {
    const style: pane_elevation.CardStyle = .{ .fill = .{ .r = 250, .g = 250, .b = 248 }, .is_light = true, .scale = 1.0 };
    const key = Key.withBody(.{ .left = 0, .top = 0, .right = 240, .bottom = 170 }, style, &.{}).?;
    const radius = pane_elevation.radiusPx(style.scale);
    // Along x, cut inside the corner's curve: the corner shows down the run.
    var sx = try slicedAt(key, .x, style, radius - 2);
    defer sx.deinit(testing.allocator);
    try testing.expect((try slicedGap(&sx, key, style, &.{ 120, 240 })) > 8);
    // Along y, cut past the curve but not the drop: the shadow's corner
    // patch under the bottom edge shows.
    var sy = try slicedAt(key, .y, style, radius + 1);
    defer sy.deinit(testing.allocator);
    try testing.expect((try slicedGap(&sy, key, style, &.{ 120, 240 })) > 0);
    // At the bound both are exact (the positive test covers the rest).
    var ok = try slicedAt(key, .y, style, sliceInset(key, .y, style.scale));
    defer ok.deinit(testing.allocator);
    try testing.expectEqual(@as(u32, 0), try slicedGap(&ok, key, style, &.{ 120, 240 }));
}

test "T2832: a sliced layer refuses a mask, a card too short for its caps, and a card that casts nothing" {
    const alloc = testing.allocator;
    const style: pane_elevation.CardStyle = .{ .fill = .{ .r = 24, .g = 26, .b = 30 }, .is_light = false, .scale = 1.0 };
    const a: pane_elevation.Card = .{ .left = 100, .top = 100, .right = 300, .bottom = 200 };
    const near: pane_elevation.Card = .{ .left = 308, .top = 100, .right = 400, .bottom = 200 };
    try testing.expect((try renderSliced(alloc, Key.masked(a, style, &.{ a, near }), .x, style, null)) == null);
    const inset = sliceInset(Key.of(a, style), .x, style.scale);
    var short = a;
    short.right = short.left + 2 * inset;
    try testing.expect((try renderSliced(alloc, Key.of(short, style), .x, style, null)) == null);
    short.right += 1;
    var ok = (try renderSliced(alloc, Key.of(short, style), .x, style, null)).?;
    ok.deinit(alloc);
    var none = a;
    none.shadow = 0;
    try testing.expect((try renderSliced(alloc, Key.of(none, style), .x, style, null)) == null);
    // Along y a viewer's head band pushes the slice past it.
    const viewer = Key.withBody(.{ .left = 0, .top = 0, .right = 200, .bottom = 300, .head = .{ .r = 1, .g = 2, .b = 3 }, .head_bottom = 60 }, style, &.{}).?;
    try testing.expectEqual(@as(i32, 62), sliceInset(viewer, .y, style.scale));
    try testing.expect(62 > pane_elevation.edgeInnerPx(style.scale));
    try testing.expectEqual(inset, sliceInset(viewer, .x, style.scale));
}

/// `layer` faded to `opacity`, the way the compositor's effect fades it.
fn fadeLayer(layer: *Layer, opacity: f32) void {
    for (layer.px) |*p| {
        var out: u32 = 0;
        var k: u5 = 0;
        while (true) : (k += 8) {
            const c: f32 = @floatFromInt((p.* >> k) & 0xFF);
            out |= @as(u32, @intFromFloat(@round(c * opacity))) << k;
            if (k == 24) break;
        }
        p.* = out;
    }
}

test "T2832: a card trading its shadow for its strip's rides as a body at full opacity over its shadow at the share" {
    const alloc = testing.allocator;
    const dark: pane_elevation.CardStyle = .{ .fill = .{ .r = 24, .g = 26, .b = 30 }, .is_light = false, .scale = 1.5 };
    const light: pane_elevation.CardStyle = .{ .fill = .{ .r = 250, .g = 250, .b = 248 }, .is_light = true, .scale = 1.0 };
    const w: usize = 320;
    const h: usize = 240;
    for ([_]pane_elevation.CardStyle{ dark, light }) |style| for ([_]f32{ 0.15, 0.55, 0.9 }) |share| {
        const card: pane_elevation.Card = .{ .left = 50, .top = 40, .right = 250, .bottom = 180, .shadow = share };
        const want = try alloc.alloc(u32, w * h);
        defer alloc.free(want);
        const got = try alloc.alloc(u32, w * h);
        defer alloc.free(got);
        testDesk(want, w, h);
        @memcpy(got, want);
        // The desk compose bakes the card with its shadow at the share.
        pane_elevation.paintCards(want, w, h, &.{card}, style);
        // On the compositor: the shadow-only layer at the full share, faded
        // to the card's, and over it the body with no shadow at all.
        var full = card;
        full.shadow = 1;
        var shade = (try renderKey(alloc, Key.of(full, style), style, null)).?;
        defer shade.deinit(alloc);
        fadeLayer(&shade, share);
        var bare = card;
        bare.shadow = 0;
        var body = (try renderKey(alloc, Key.withBody(bare, style, &.{}).?, style, null)).?;
        defer body.deinit(alloc);
        const o = shade.origin(card);
        composite(got, @intCast(w), @intCast(h), &shade, o[0], o[1]);
        composite(got, @intCast(w), @intCast(h), &body, o[0], o[1]);
        const radius: f32 = @floatFromInt(pane_elevation.radiusPx(style.scale));
        var gap: Gap = .{};
        for (0..h) |y| for (0..w) |x| {
            const d = pane_elevation.roundRectDistance(@as(f32, @floatFromInt(x)) + 0.5, @as(f32, @floatFromInt(y)) + 0.5, card, radius);
            const diff = channelDiff(want[y * w + x], got[y * w + x]);
            if (d >= 1.5) gap.out = @max(gap.out, diff) else if (d <= -1.5) gap.in = @max(gap.in, diff) else gap.edge = @max(gap.edge, diff);
        };
        // T2740's bounds for a faded shadow layer (4 levels for the fade,
        // T2740's probe) and its own-edge mix; inside, the card itself.
        try testing.expect(gap.out <= 4);
        try testing.expectEqual(@as(u32, 0), gap.in);
        try testing.expect(gap.edge <= 12);
    };
}

test "T2740: over() is darken - premultiplied black scales what is under it" {
    try testing.expectEqual(@as(u32, 0xFF20_4080), over(0xFF20_4080, 0));
    try testing.expectEqual(@as(u32, 0xFF00_0000), over(0xFF20_4080, 0xFF00_0000));
    const half = over(0xFF80_4020, 0x8000_0000);
    try testing.expect(channelDiff(half, 0xFF40_2010) <= 1);
}
