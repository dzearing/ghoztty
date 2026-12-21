//! The elevated drag bar's backing (T4438): the desk laid opaque under the
//! bar visual, across the whole gutter AND the rim of each card it divides.
//!
//! Filmed 2026-12-21, a divider drag between two terminals showed a 1-px
//! column of whatever is BEHIND the window on 1-2 frames per drag: the step
//! that moves a pane's visual ahead of its child window leaves a strip that
//! neither the child's floor nor the desk covers while DWM composes the
//! child's move. The bar visual sits at the front of the pane layer and
//! rides the drag thread with the panes, so an opaque picture in it covers
//! that strip whatever the child's timing.
//!
//! The gutter alone was not enough (film 01:10, still dark=4): the bare
//! column was the right card's 1-px RIM, which the desk paints at
//! [card.left, card.left + childInset) and which neither the gutter visual
//! nor the pane visual (it starts at the child inset) covers. So the visual
//! reaches one inset past each side of the gutter and carries each card's
//! rim, copied from the desk's last composite (where the card may still sit
//! at the previous step's place: the rim is copied from where it WAS, to
//! where it is now).
//!
//! Pure pixels, no OS imports, so the unit tests run in every lane.
//! `GHOZTTY_DIVIDER_BAR_BACKING=0` turns it off (the A/B knob for the night
//! film).

const std = @import("std");

var state: ?bool = null;

/// Whether the drag bar goes up over a backing of the desk. Read once.
pub fn on() bool {
    if (state) |v| return v;
    const v = if (std.process.getEnvVarOwned(std.heap.page_allocator, "GHOZTTY_DIVIDER_BAR_BACKING")) |s| blk: {
        defer std.heap.page_allocator.free(s);
        const t = std.mem.trim(u8, s, " \t");
        break :blk !(std.mem.eql(u8, t, "0") or std.ascii.eqlIgnoreCase(t, "off") or std.ascii.eqlIgnoreCase(t, "false"));
    } else |_| true;
    state = v;
    return v;
}

/// Fill `out` (`w` x `h`) with the desk's pixels from (`ox`, `oy`) on,
/// opaque. `desk` is `desk_w` x `desk_h`; whatever of `out` falls outside it
/// is left fully transparent. Returns how many pixels were filled.
pub fn fill(out: []u32, w: usize, h: usize, desk: []const u32, desk_w: i32, desk_h: i32, ox: i32, oy: i32) usize {
    @memset(out[0 .. w * h], 0);
    var n: usize = 0;
    for (0..h) |y| {
        const dy = oy + @as(i32, @intCast(y));
        if (dy < 0 or dy >= desk_h) continue;
        const x0: i32 = @max(0, -ox);
        const x1: i32 = @min(@as(i32, @intCast(w)), desk_w - ox);
        if (x1 <= x0) continue;
        const row = @as(usize, @intCast(dy)) * @as(usize, @intCast(desk_w));
        var x = x0;
        while (x < x1) : (x += 1) {
            out[y * w + @as(usize, @intCast(x))] = desk[row + @as(usize, @intCast(ox + x))] | 0xFF00_0000;
            n += 1;
        }
    }
    return n;
}

pub const Axis = enum { x, y };

/// A card's rim band to carry, along the drag axis: `n` lines starting at
/// `src` in the composite (where the desk last drew it), laid at `dst` in
/// the composite's coordinates (where the card is now). Across the axis,
/// only the card's own span `[lo, hi)` is copied, so its rounded corners
/// come along and nothing past its ends does.
pub const Band = struct { src: i32, dst: i32, n: i32, lo: i32, hi: i32 };

/// Copy `band` out of `comp` (`comp_w` x `comp_h`) into `out` (`w` x `h`,
/// whose (0, 0) is (`ox`, `oy`) in the composite's coordinates), opaque.
/// Pixels whose source or place falls outside either picture are skipped.
/// Returns how many were copied.
pub fn copyBand(out: []u32, w: usize, h: usize, comp: []const u32, comp_w: i32, comp_h: i32, ox: i32, oy: i32, axis: Axis, band: Band) usize {
    var n: usize = 0;
    var i: i32 = 0;
    while (i < band.n) : (i += 1) {
        var j = band.lo;
        while (j < band.hi) : (j += 1) {
            // (sx, sy) in the composite; (dx, dy) in `out`.
            const sx, const sy, const px, const py = switch (axis) {
                .x => .{ band.src + i, j, band.dst + i, j },
                .y => .{ j, band.src + i, j, band.dst + i },
            };
            if (sx < 0 or sy < 0 or sx >= comp_w or sy >= comp_h) continue;
            const dx = px - ox;
            const dy = py - oy;
            if (dx < 0 or dy < 0 or dx >= @as(i32, @intCast(w)) or dy >= @as(i32, @intCast(h))) continue;
            const s = comp[@as(usize, @intCast(sy)) * @as(usize, @intCast(comp_w)) + @as(usize, @intCast(sx))];
            out[@as(usize, @intCast(dy)) * w + @as(usize, @intCast(dx))] = s | 0xFF00_0000;
            n += 1;
        }
    }
    return n;
}

/// A card as the desk last composed it, in the composite's coordinates.
pub const Card = struct { left: i32, top: i32, right: i32, bottom: i32 };

/// The two rim bands of the cards on either side of gutter `g` (composite
/// coordinates, now), found among `cards` (where the desk last drew them):
/// the near card is the one across-overlapping `g` whose far edge lies
/// closest to `g`'s near edge, within `reach`; the far card likewise from
/// `g`'s far edge. `inset` is the rim's width. A side with no such card is
/// null.
pub fn rims(cards: []const Card, axis: Axis, g: Card, inset: i32, reach: i32) [2]?Band {
    var out: [2]?Band = .{ null, null };
    var best: [2]i32 = .{ reach + 1, reach + 1 };
    const g_near, const g_far, const g_lo, const g_hi = switch (axis) {
        .x => .{ g.left, g.right, g.top, g.bottom },
        .y => .{ g.top, g.bottom, g.left, g.right },
    };
    for (cards) |c| {
        const c_near, const c_far, const c_lo, const c_hi = switch (axis) {
            .x => .{ c.left, c.right, c.top, c.bottom },
            .y => .{ c.top, c.bottom, c.left, c.right },
        };
        if (c_hi <= g_lo or c_lo >= g_hi) continue;
        // The card before the gutter: its far edge meets the gutter's near one.
        const d0: i32 = @intCast(@abs(c_far - g_near));
        if (d0 < best[0]) {
            best[0] = d0;
            out[0] = .{ .src = c_far - inset, .dst = g_near - inset, .n = inset, .lo = c_lo, .hi = c_hi };
        }
        // The card after it: its near edge meets the gutter's far one.
        const d1: i32 = @intCast(@abs(c_near - g_far));
        if (d1 < best[1]) {
            best[1] = d1;
            out[1] = .{ .src = c_near, .dst = g_far, .n = inset, .lo = c_lo, .hi = c_hi };
        }
    }
    return out;
}

test "T4438: the backing is the desk at its place, opaque" {
    // A 4x3 desk whose pixel value names its place.
    var desk: [12]u32 = undefined;
    for (&desk, 0..) |*p, i| p.* = @intCast(i);
    var out: [4]u32 = undefined;
    // 2x2 from (1, 1): desk pixels 5, 6, 9, 10.
    try std.testing.expectEqual(@as(usize, 4), fill(&out, 2, 2, &desk, 4, 3, 1, 1));
    try std.testing.expectEqualSlices(u32, &.{ 0xFF00_0005, 0xFF00_0006, 0xFF00_0009, 0xFF00_000A }, &out);
}

test "T4438: what lies past the desk stays transparent" {
    var desk = [_]u32{0x0011_2233} ** 4; // 2x2
    var out: [9]u32 = undefined;
    // 3x3 from (-1, 1): only the desk's bottom row, at columns 1..2 of out's top row.
    try std.testing.expectEqual(@as(usize, 2), fill(&out, 3, 3, &desk, 2, 2, -1, 1));
    try std.testing.expectEqualSlices(u32, &.{ 0, 0xFF11_2233, 0xFF11_2233, 0, 0, 0, 0, 0, 0 }, &out);
}

test "T4438: the rims are found beside the gutter, from where the desk drew the cards" {
    // Cards drawn with the gutter at x 10..15; the gutter is now 18..23 (a
    // step of 8 right). A third card far away and one off the gutter's rows
    // are not neighbours.
    const cards = [_]Card{
        .{ .left = 0, .top = 0, .right = 10, .bottom = 50 },
        .{ .left = 15, .top = 0, .right = 40, .bottom = 50 },
        .{ .left = 100, .top = 0, .right = 140, .bottom = 50 },
        .{ .left = 23, .top = 60, .right = 40, .bottom = 90 },
    };
    const r = rims(&cards, .x, .{ .left = 18, .top = 0, .right = 23, .bottom = 50 }, 1, 32);
    try std.testing.expectEqual(Band{ .src = 9, .dst = 17, .n = 1, .lo = 0, .hi = 50 }, r[0].?);
    try std.testing.expectEqual(Band{ .src = 15, .dst = 23, .n = 1, .lo = 0, .hi = 50 }, r[1].?);
    // Out of reach: none.
    const none = rims(&cards, .x, .{ .left = 60, .top = 0, .right = 65, .bottom = 50 }, 1, 8);
    try std.testing.expect(none[0] == null and none[1] == null);
}

test "T4438: a rim band is copied from its old line to its new one, opaque, on the card's span only" {
    // A 6x3 composite whose pixel value names its place.
    var comp: [18]u32 = undefined;
    for (&comp, 0..) |*p, i| p.* = @intCast(i);
    // `out` is 3x3 at composite (2, 0). Copy column 1 to column 3, rows 1..3.
    var out = [_]u32{0} ** 9;
    const n = copyBand(&out, 3, 3, &comp, 6, 3, 2, 0, .x, .{ .src = 1, .dst = 3, .n = 1, .lo = 1, .hi = 3 });
    try std.testing.expectEqual(@as(usize, 2), n);
    try std.testing.expectEqualSlices(u32, &.{ 0, 0, 0, 0, 0xFF00_0007, 0, 0, 0xFF00_000D, 0 }, &out);
    // The same along y: row 0 to row 2 of a 3x3 `out` at (0, 0), columns 0..2.
    var out_y = [_]u32{0} ** 9;
    try std.testing.expectEqual(@as(usize, 2), copyBand(&out_y, 3, 3, &comp, 6, 3, 0, 0, .y, .{ .src = 0, .dst = 2, .n = 1, .lo = 0, .hi = 2 }));
    try std.testing.expectEqualSlices(u32, &.{ 0, 0, 0, 0, 0, 0, 0xFF00_0000, 0xFF00_0001, 0 }, &out_y);
}
