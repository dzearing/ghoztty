//! The pane sidebar's list transitions (T1880), pure so they are testable:
//! switching between this window and all windows slides like a navigation
//! push, and folding a group reveals or covers its rows from the top down
//! while the rows below slide to their place. Both are Mac's
//! (`PaneSidebarOutline.scopeAnimation` / `foldAnimation` / `FoldReveal` in
//! PaneSidebarView.swift).
//!
//! SwiftUI animates two live view trees; GDI has one frame. So the column
//! keeps a picture of the frame it showed before the change (`old`), paints
//! the frame after it live (`new`), paints its bare material once more
//! (`bg`: the column with no header and no rows), and composes each frame
//! from the three here. A list moves as its difference from the material
//! (`src - bg`), laid back over the material where it lands, so the glass
//! and the card's edges hold still while the rows travel - the material is
//! what Mac's list slides OVER, not part of the list.
//!
//! Pixels are `0x00RRGGBB` words, top-down rows of `w`.

const std = @import("std");
const comp_overlay = @import("../../renderer/comp_overlay.zig");

/// This window <-> all windows (Mac 0.3 s: the whole list changes).
pub const scope_ms: u64 = 300;
/// A group folding open or closed (Mac 0.22 s).
pub const fold_ms: u64 = 220;
/// How far a list slides as it leaves or arrives, in DIP (Mac 48 pt:
/// enough to read as a direction, not a full page turn).
pub const scope_slide_dip: f32 = 48;
/// The frame cadence while a transition runs: a 48-DIP slide over 300 ms
/// wants every display frame, unlike the shimmer's slow band.
pub const frame_ms: u32 = 16;
/// The column collapsing or expanding (T2291; Mac
/// `PaneSidebarState.columnAnimation`, 0.24 s on the same curve).
pub const column_ms: u64 = 240;

/// Mac's curve for both: `.timingCurve(0.2, 0.8, 0.2, 1)`, a strong ease-out.
const curve = [4]f64{ 0.2, 0.8, 0.2, 1 };

/// The eased progress `elapsed_ms` into a transition of `duration_ms`:
/// 0 at the start, 1 from the end on.
pub fn progress(elapsed_ms: u64, duration_ms: u64) f64 {
    if (duration_ms == 0 or elapsed_ms >= duration_ms) return 1;
    const t = @as(f64, @floatFromInt(elapsed_ms)) / @as(f64, @floatFromInt(duration_ms));
    return ease(t);
}

/// The cubic bezier (0,0) (x1,y1) (x2,y2) (1,1) read as y at x = `t`, the
/// way CSS and Core Animation read a timing curve.
pub fn ease(t: f64) f64 {
    if (t <= 0) return 0;
    if (t >= 1) return 1;
    // x(s) is monotone on [0, 1] for x1, x2 in [0, 1]: bisect for s.
    var lo: f64 = 0;
    var hi: f64 = 1;
    var s: f64 = t;
    var i: usize = 0;
    while (i < 40) : (i += 1) {
        s = (lo + hi) / 2;
        if (bez(s, curve[0], curve[2]) < t) lo = s else hi = s;
    }
    return bez(s, curve[1], curve[3]);
}

fn bez(s: f64, p1: f64, p2: f64) f64 {
    const u = 1 - s;
    return 3 * u * u * s * p1 + 3 * u * s * s * p2 + s * s * s;
}

/// The band of the column a transition repaints; everything outside it is
/// the new frame as painted.
pub const Region = struct {
    left: i32,
    top: i32,
    right: i32,
    bottom: i32,

    fn clampTo(self: Region, w: i32, h: i32) Region {
        return .{
            .left = std.math.clamp(self.left, 0, w),
            .top = std.math.clamp(self.top, 0, h),
            .right = std.math.clamp(self.right, 0, w),
            .bottom = std.math.clamp(self.bottom, 0, h),
        };
    }
};

/// Where the outgoing and the incoming list sit at eased progress `p` of a
/// scope switch, as horizontal offsets in pixels and opacities. This
/// window's list lives on the LEFT and all windows on the RIGHT (Mac: each
/// list's transition is tied to which list it IS), so going to all windows
/// the old list leaves to the left and the new one arrives from the right,
/// and coming back is the mirror.
pub const Slide = struct {
    old_dx: i32,
    old_alpha: f64,
    new_dx: i32,
    new_alpha: f64,
};

pub fn slideAt(p: f64, to_all: bool, slide_px: i32) Slide {
    const s: f64 = @floatFromInt(slide_px);
    // The list that is all windows sits at +slide when away; this window's
    // at -slide.
    const old_side: f64 = if (to_all) -1 else 1;
    return .{
        .old_dx = @intFromFloat(@round(old_side * s * p)),
        .old_alpha = 1 - p,
        .new_dx = @intFromFloat(@round(-old_side * s * (1 - p))),
        .new_alpha = p,
    };
}

/// One frame of the scope switch into `out`: outside `region` the new frame;
/// inside it the material with both lists laid over it at their offsets and
/// opacities. A list's pixels that slide past the region's edge are cut
/// there, as Mac's clipped list is.
pub fn composeSlide(out: []u32, bg: []const u32, old: []const u32, new: []const u32, w: i32, h: i32, region: Region, p: f64, to_all: bool, slide_px: i32) void {
    @memcpy(out, new);
    const r = region.clampTo(w, h);
    const sl = slideAt(p, to_all, slide_px);
    const uw: usize = @intCast(w);
    var y = r.top;
    while (y < r.bottom) : (y += 1) {
        const row: usize = @as(usize, @intCast(y)) * uw;
        var x = r.left;
        while (x < r.right) : (x += 1) {
            const base = bg[row + @as(usize, @intCast(x))];
            var acc = channels(base);
            const ox = x - sl.old_dx;
            if (ox >= r.left and ox < r.right) {
                const i = row + @as(usize, @intCast(ox));
                addDelta(&acc, old[i], bg[i], sl.old_alpha);
            }
            const nx = x - sl.new_dx;
            if (nx >= r.left and nx < r.right) {
                const i = row + @as(usize, @intCast(nx));
                addDelta(&acc, new[i], bg[i], sl.new_alpha);
            }
            out[row + @as(usize, @intCast(x))] = pack(acc);
        }
    }
}

/// One frame of a fold into `out`. The group's rows begin at `y0` (its
/// header's bottom) and are `group_h` tall when open. `tall` is the frame
/// that shows them, `short` the one that does not: opening, those are the
/// new and the old frame; closing, the old and the new. At eased progress
/// `p` the open band is `group_h * p` tall opening, `group_h * (1 - p)`
/// closing: the group's rows stay where they are, masked to that band from
/// the top down, and everything below it is the short frame slid down by the
/// band (Mac `FoldReveal`: a top-anchored mask, never a `.move`, which slid
/// the rows up through the header). Only `region` (the scrolled viewport)
/// moves; above `y0` and outside the region is the new frame.
pub fn composeFold(out: []u32, bg: []const u32, tall: []const u32, short: []const u32, new: []const u32, w: i32, h: i32, region: Region, y0: i32, group_h: i32, opening: bool, p: f64) void {
    @memcpy(out, new);
    const r = region.clampTo(w, h);
    const frac = if (opening) p else 1 - p;
    const band: i32 = @intFromFloat(@round(@as(f64, @floatFromInt(group_h)) * frac));
    const uw: usize = @intCast(w);
    var y = @max(r.top, y0);
    while (y < r.bottom) : (y += 1) {
        const row: usize = @as(usize, @intCast(y)) * uw;
        // Inside the band: the group's own rows, in place.
        if (y < y0 + band) {
            copySpan(out, tall, row, r);
            continue;
        }
        // Below it: the short frame's row that now lands here.
        const sy = y - band;
        if (sy < r.top or sy >= r.bottom) {
            fillSpan(out, bg, row, r);
            continue;
        }
        const srow: usize = @as(usize, @intCast(sy)) * uw;
        var x = r.left;
        while (x < r.right) : (x += 1) {
            const xi: usize = @intCast(x);
            var acc = channels(bg[row + xi]);
            addDelta(&acc, short[srow + xi], bg[srow + xi], 1);
            out[row + xi] = pack(acc);
        }
    }
}

/// The most groups one many-group fold moves (T2349): one per header the
/// list can lay out.
pub const max_bands: usize = 48;

/// One group's rows in a many-group fold (T2349): they begin at `y0` in the
/// tall frame (its header's bottom) and are `h` tall there.
pub const Band = struct { y0: i32, h: i32 };

/// A header both frames lay out: its top and bottom in the tall frame, its
/// top in the short one.
pub const HeadPair = struct { tall_top: i32, tall_bottom: i32, short_top: i32 };

/// The bands a fold of many groups at once moves (T2349, Mac's drag folding
/// every group or every window under one `foldAnimation`): for each header
/// both frames show, in order, how much shorter the stretch after it is in
/// the short frame. `tall_end` / `short_end` are where each frame's content
/// ends. Zero when the two frames are not one fold apart - the first header
/// moved, or a stretch grew - so the change simply lands.
pub fn foldBands(heads: []const HeadPair, tall_end: i32, short_end: i32, out: []Band) usize {
    if (heads.len == 0 or heads[0].tall_top != heads[0].short_top) return 0;
    var n: usize = 0;
    for (heads, 0..) |hd, i| {
        const next_tall = if (i + 1 < heads.len) heads[i + 1].tall_top else tall_end;
        const next_short = if (i + 1 < heads.len) heads[i + 1].short_top else short_end;
        const shrink = (next_tall - hd.tall_top) - (next_short - hd.short_top);
        if (shrink < 0 or shrink > next_tall - hd.tall_bottom) return 0;
        if (shrink == 0) continue;
        if (n == out.len) return 0;
        out[n] = .{ .y0 = hd.tall_bottom, .h = shrink };
        n += 1;
    }
    return n;
}

/// One frame of a fold of many groups at once into `out` (T2349): every
/// band of `bands` (in the tall frame) is `composeFold`'s group, masked from
/// the top down to `h * p` opening or `h * (1 - p)` closing, and every row
/// between and below them follows, pulled up by what the bands above it have
/// given up. Rows the tall frame cannot supply (they lay below the viewport)
/// are the short frame's, at the place the same fold puts them; above the
/// first band and outside `region` is the new frame.
pub fn composeFolds(out: []u32, bg: []const u32, tall: []const u32, short: []const u32, new: []const u32, w: i32, h: i32, region: Region, bands: []const Band, opening: bool, p: f64) void {
    @memcpy(out, new);
    if (bands.len == 0) return;
    const r = region.clampTo(w, h);
    const frac = if (opening) p else 1 - p;
    const uw: usize = @intCast(w);
    var y = @max(r.top, bands[0].y0);
    while (y < r.bottom) : (y += 1) {
        // Walk the bands down to the one this row falls in or before.
        var cut: i32 = 0; // rows the bands above have given up
        var hid: i32 = 0; // the full height of the bands above
        var in_band = false;
        for (bands) |b| {
            const vis: i32 = @intFromFloat(@round(@as(f64, @floatFromInt(b.h)) * frac));
            const start = b.y0 - cut;
            if (y < start) break;
            if (y < start + vis) {
                in_band = true;
                break;
            }
            cut += b.h - vis;
            hid += b.h;
        }
        const row: usize = @as(usize, @intCast(y)) * uw;
        const t = y + cut;
        if (t < r.bottom) {
            copyRow(out, tall, row, @as(usize, @intCast(t)) * uw, r);
            continue;
        }
        const s = t - hid;
        if (in_band or s < r.top or s >= r.bottom) {
            fillSpan(out, bg, row, r);
            continue;
        }
        copyRow(out, short, row, @as(usize, @intCast(s)) * uw, r);
    }
}

fn copyRow(out: []u32, src: []const u32, out_row: usize, src_row: usize, r: Region) void {
    const l: usize = @intCast(r.left);
    const rr: usize = @intCast(r.right);
    @memcpy(out[out_row + l .. out_row + rr], src[src_row + l .. src_row + rr]);
}

/// The column's width at eased progress `p` of a collapse or expand (T2291):
/// from the width it was shown at to the one its new mode takes.
pub fn columnWidthAt(from_w: i32, to_w: i32, p: f64) i32 {
    const a: f64 = @floatFromInt(from_w);
    const b: f64 = @floatFromInt(to_w);
    return @intFromFloat(@round(a + (b - a) * std.math.clamp(p, 0, 1)));
}

/// The column's width while it follows the grid's glide (T2406; Mac
/// 7e2d0a9da `PaneSidebarCardGlide`): its card's edge goes where the grid's
/// leading edge is drawn, less the gutter, so it is the width it goes to
/// plus how far the grid still lags (`pane_stack_slide.Slide.leadingLag`).
/// Two easings side by side drifted a frame or two apart - the card grew
/// over the grid, or the grid slid under it. Never outside the two widths.
pub fn followWidth(from_w: i32, to_w: i32, lag: i32) i32 {
    return std.math.clamp(to_w + lag, @min(from_w, to_w), @max(from_w, to_w));
}

/// The part of the column's own ease still to run `elapsed_ms` into a glide
/// `duration_ms` long (T2856), as compositor cubics in 0..1 units of the
/// WHOLE way (so a declaration from the glide's start pose picks up where
/// the clock has it), in `out` (at least `comp_overlay.ease_segments` long,
/// twice that is safe); `span_s` is how long is left. Empty once it is over.
pub fn easeTail(duration_ms: u64, elapsed_ms: u64, out: []comp_overlay.Cubic) struct { curve: []comp_overlay.Cubic, span_s: f64 } {
    if (duration_ms == 0 or elapsed_ms >= duration_ms) return .{ .curve = out[0..0], .span_s = 0 };
    const total_s = @as(f64, @floatFromInt(duration_ms)) / 1000;
    const from_s = @as(f64, @floatFromInt(elapsed_ms)) / 1000;
    var whole: [comp_overlay.ease_segments]comp_overlay.Cubic = undefined;
    comp_overlay.fitCurve(ease, total_s, &whole);
    return .{ .curve = comp_overlay.tailOf(&whole, from_s, out), .span_s = total_s - from_s };
}

/// Where the compositor has a followed column's edge `t_s` after it was
/// declared from `w0` toward `to_w` on a follower of time constant `tau_s`
/// (T2856): the exact curve its cubics stand in for, so a landing that moves
/// mid-glide is re-declared from the edge the eye sees.
pub fn followedEdgeAt(w0: i32, to_w: i32, tau_s: f64, t_s: f64) i32 {
    const a: f64 = @floatFromInt(w0);
    const b: f64 = @floatFromInt(to_w);
    const f = comp_overlay.followerAt(b - a, tau_s, @import("pane_stack_slide.zig").snap_px, t_s);
    return @intFromFloat(@round(a + (b - a) * f));
}

/// How far a followed column of width `w` is between its two widths, 0 to
/// 1: the crossfade's progress (Mac: "opacities by how far the card is
/// between the two widths"). A glide that does not change the width is
/// already there.
pub fn followProgress(from_w: i32, to_w: i32, w: i32) f64 {
    if (from_w == to_w) return 1;
    const a: f64 = @floatFromInt(w - from_w);
    const b: f64 = @floatFromInt(to_w - from_w);
    return std.math.clamp(a / b, 0, 1);
}

/// What a glide put on screen (T2401): the frames it painted, the longest
/// wait between two of them, and the costliest paint - for the line that
/// logs it landing, since a glide whose frames come too far apart reads as
/// a snap however right its curve is. `steps` is how many times it moved,
/// so a step nobody painted (a repaint starved under a drag) shows as
/// `count` falling short of it.
pub const Frames = struct {
    count: u32 = 0,
    steps: u32 = 0,
    last_us: ?u64 = null,
    gap_max_us: u64 = 0,
    cost_max_us: u64 = 0,

    /// A frame painted at `at_us`, which took `cost_us` to paint.
    pub fn note(self: *Frames, at_us: u64, cost_us: u64) void {
        self.count += 1;
        if (self.last_us) |last| self.gap_max_us = @max(self.gap_max_us, at_us -| last);
        self.last_us = at_us;
        self.cost_max_us = @max(self.cost_max_us, cost_us);
    }

    /// The glide moved one step, painted or not.
    pub fn step(self: *Frames) void {
        self.steps += 1;
    }
};

var clock_base: ?std.time.Instant = null;

/// Microseconds on a precise monotonic clock (T2401). `GetTickCount64`
/// moves in 15.6 ms steps, so a glide timed by it holds one width across
/// several vblanks and then jumps; the grid's own glide has always read
/// `std.time.Instant`. UI thread only.
pub fn nowUs() u64 {
    const now = std.time.Instant.now() catch return 0;
    const base = clock_base orelse blk: {
        clock_base = now;
        break :blk now;
    };
    return now.since(base) / std.time.ns_per_us;
}

/// `nowUs` in milliseconds, the unit the column glide is timed in.
pub fn nowMs() u64 {
    return nowUs() / std.time.us_per_ms;
}

/// One frame of a collapse or expand into `out` (`w` x `h`, the column as
/// wide as it is drawn now; T2291, Mac `PaneSidebarChrome`): the frame it
/// left (`old`, `old_w` wide) fading out and the frame it goes to (`new`,
/// `new_w` wide) fading in, both anchored at the column's leading edge and
/// cut at its trailing one, the way Mac's panel is clipped by the host whose
/// width animates. Where a frame does not reach, what it shows is `under`
/// (the window's backdrop, `w` wide), so the narrower frame fades out over
/// the desk rather than over black.
pub fn composeColumn(out: []u32, w: i32, h: i32, old: []const u32, old_w: i32, new: []const u32, new_w: i32, under: []const u32, p: f64) void {
    composeColumnStrided(out, w, w, h, old, old_w, new, new_w, under, p);
}

/// The width to draw a glide's kept "goes to" frame at (T2403/T2729), or null
/// when the one it keeps (`kept_w` wide, 0 for none) still reaches `to_w`. The
/// first is drawn at `to_w` exactly. One that an edge drag outgrows mid-glide
/// is drawn `headroom` wider, never past `cap` (the widest the drag can make
/// the column): a pull that keeps going outward asks for a wider target on
/// every move, and drawn at exactly that each time the glide paid a whole
/// panel paint on most frames (153 draws, a 15 ms frame, in one glide). The
/// slice past the column's edge is cut off, as a narrower target's is.
pub fn keptColumnWidth(kept_w: i32, to_w: i32, headroom: i32, cap: i32) ?i32 {
    if (kept_w > 0 and to_w <= kept_w) return null;
    if (kept_w <= 0) return to_w;
    return @max(to_w, @min(cap, to_w + @max(headroom, 0)));
}

test "T2729: a kept frame an outward pull outgrows is drawn again with headroom, up to the cap" {
    // The first frame: exactly where it goes.
    try std.testing.expectEqual(@as(?i32, 283), keptColumnWidth(0, 283, 120, 505));
    // Still reached (pulled back or held): kept.
    try std.testing.expectEqual(@as(?i32, null), keptColumnWidth(283, 283, 120, 505));
    try std.testing.expectEqual(@as(?i32, null), keptColumnWidth(283, 250, 120, 505));
    // Outgrown by a pixel: drawn with room for the moves after it.
    try std.testing.expectEqual(@as(?i32, 404), keptColumnWidth(283, 284, 120, 505));
    // ...but never past the widest the drag can make it.
    try std.testing.expectEqual(@as(?i32, 505), keptColumnWidth(404, 405, 120, 505));
    // A target past the cap (a cap that is stale) is still reached.
    try std.testing.expectEqual(@as(?i32, 520), keptColumnWidth(505, 520, 120, 505));
    // A steady pull from 283 to 505, one pixel a move, draws three times.
    var kept: i32 = 0;
    var draws: u32 = 0;
    var w: i32 = 283;
    while (w <= 505) : (w += 1) {
        if (keptColumnWidth(kept, w, 120, 505)) |k| {
            kept = k;
            draws += 1;
        }
    }
    try std.testing.expectEqual(@as(u32, 3), draws);
}

/// One row of a declared column glide's NARROWER frame, its card widened to
/// the whole row (T2872; Mac `PaneSidebarChrome`: ONE card whose width
/// glides, the rail's tiles and the panel's rows crossfading inside it). The
/// compositor cuts the frames at the card's moving edge, and a frame that
/// stopped at its own card's edge showed the desk past it - so while the
/// wider frame was still faint, the card the eye saw stayed at the rail as
/// the grid moved off. `n_row` is the frame (`n_row.len` wide), `bare_n` the
/// card's material alone at that width, `bare_w` the material at the row's
/// whole width (`out.len`), its card reaching the row's end. What the frame
/// drew over its material (a tile, a glyph) is kept; everything that is the
/// material alone - the card's fill, its corner and rim, the desk past them,
/// and all of the row past the frame - is the wide card's. Whole, not from a
/// seam: the flat card's wash is graded by the card's size, so the narrow
/// card's fill beside the wide card's would show a step.
pub fn widenCardRow(out: []u32, n_row: []const u32, bare_n: []const u32, bare_w: []const u32) void {
    const nw = @min(n_row.len, bare_n.len);
    for (out, 0..) |*o, x| {
        o.* = if (x < nw and (n_row[x] & 0xFFFFFF) != (bare_n[x] & 0xFFFFFF))
            n_row[x]
        else if (x < bare_w.len) bare_w[x] else 0;
    }
}

test "T2872: the narrower frame's card reaches the row's end, its own drawing kept" {
    // A 6-px frame: card material M at 0..4, desk D at 4..6; a tile T on x=1
    // and x=4 (drawn over the material and over the desk). The wide material
    // is card W everywhere.
    const M: u32 = 0x00_202020;
    const D: u32 = 0x00_101010;
    const T: u32 = 0x00_808080;
    const W: u32 = 0x00_303030;
    const n_row = [_]u32{ M, T, M, M, T, D };
    const bare_n = [_]u32{ M, M, M, M, D, D };
    const bare_w = [_]u32{W} ** 9;
    var out: [9]u32 = undefined;
    widenCardRow(&out, &n_row, &bare_n, &bare_w);
    // The frame's own drawing kept; its material and desk the wide card;
    // past the frame the wide card alone.
    try std.testing.expectEqualSlices(u32, &.{ W, T, W, W, T, W, W, W, W }, &out);
    // Alpha does not count as drawing: GDI clears it where it draws text, and
    // the material keeps coverage in it.
    const n_alpha = [_]u32{ M, M, M, M | 0xFF000000, D, D };
    widenCardRow(&out, &n_alpha, &bare_n, &bare_w);
    try std.testing.expectEqualSlices(u32, &([_]u32{W} ** 9), &out);
}

/// Where a card reads as ending, in one row of its material (T2872): one
/// past the last pixel that stands more than `tol` levels (any channel) off
/// `under`, the backdrop with no card on it - so a soft shadow the eye
/// reads as part of the card counts, and its last faint fringe does not.
/// 0 when none does.
pub fn visibleEnd(material: []const u32, under: []const u32, tol: u8) usize {
    var x = @min(material.len, under.len);
    while (x > 0) : (x -= 1) {
        const a = material[x - 1];
        const b = under[x - 1];
        inline for (.{ 16, 8, 0 }) |sh| {
            const ca: i32 = @intCast((a >> sh) & 0xFF);
            const cb: i32 = @intCast((b >> sh) & 0xFF);
            if (@abs(ca - cb) > tol) return x;
        }
    }
    return 0;
}

test "T2872: a card ends where it stops reading against the backdrop, its shadow's dark part included" {
    const U: u32 = 0x00_404040;
    // Card fill to x=3, a shadow fading over 3 px, then the backdrop - the
    // last fringe (2 levels) under the tolerance. Alpha is ignored.
    const row = [_]u32{ 0x606060, 0x606060, 0x606060, 0x00_303030, 0xFF_383838, 0x00_3E3E3E, U, U };
    const under = [_]u32{U} ** 8;
    try std.testing.expectEqual(@as(usize, 5), visibleEnd(&row, &under, 6));
    try std.testing.expectEqual(@as(usize, 4), visibleEnd(&row, &under, 10));
    try std.testing.expectEqual(@as(usize, 0), visibleEnd(&under, &under, 6));
}

/// `composeColumn` into buffers `stride` wide (T2403): `out` and `under` are
/// kept for the whole glide at the widest the column is drawn, and only the
/// first `w` of each row is this frame's.
pub fn composeColumnStrided(out: []u32, stride: i32, w: i32, h: i32, old: []const u32, old_w: i32, new: []const u32, new_w: i32, under: []const u32, p: f64) void {
    // Every frame of the glide, every pixel of the column: the row slices
    // below are bounds-checked once each, so the per-pixel checks a Debug
    // build adds are pure cost here (T2403).
    @setRuntimeSafety(false);
    // In 1/256ths, once a frame (T2403): the per-pixel float blend cost 5-6
    // ms a frame on a 330 x 826 column, most of a 120 Hz period on its own.
    const a: i32 = @intFromFloat(@round(std.math.clamp(p, 0, 1) * 256));
    const sw: usize = @intCast(@max(stride, 0));
    const uw: usize = @min(@as(usize, @intCast(@max(w, 0))), sw);
    const ow: usize = @intCast(@max(old_w, 0));
    const nw: usize = @intCast(@max(new_w, 0));
    // Where both frames reach, where only the wider one does, and where
    // neither does - the backdrop alone, copied.
    const lo = @min(@min(ow, nw), uw);
    const hi = @min(@max(ow, nw), uw);
    for (0..@intCast(@max(h, 0))) |y| {
        const o_row = old[y * ow ..][0..ow];
        const n_row = new[y * nw ..][0..nw];
        const u_row = under[y * sw ..][0..uw];
        const out_row = out[y * sw ..][0..uw];
        if (a == 0) {
            @memcpy(out_row[0..lo], o_row[0..lo]);
        } else if (a == 256) {
            @memcpy(out_row[0..lo], n_row[0..lo]);
        } else for (0..lo) |x| {
            out_row[x] = mix(o_row[x], n_row[x], a);
        }
        for (lo..hi) |x| {
            out_row[x] = if (ow > nw) mix(o_row[x], u_row[x], a) else mix(u_row[x], n_row[x], a);
        }
        @memcpy(out_row[hi..uw], u_row[hi..uw]);
    }
}

/// `from` moved `a`/256 of the way to `to`, channel by channel, rounded.
fn mix(from: u32, to: u32, a: i32) u32 {
    @setRuntimeSafety(false);
    if (from == to) return from;
    var c: u32 = 0;
    inline for (.{ 16, 8, 0 }) |sh| {
        const f: i32 = @intCast((from >> sh) & 0xFF);
        const t: i32 = @intCast((to >> sh) & 0xFF);
        const v = f + (((t - f) * a + 128) >> 8);
        c |= @as(u32, @intCast(std.math.clamp(v, 0, 255))) << sh;
    }
    return c;
}

fn copySpan(out: []u32, src: []const u32, row: usize, r: Region) void {
    const a = row + @as(usize, @intCast(r.left));
    const b = row + @as(usize, @intCast(r.right));
    @memcpy(out[a..b], src[a..b]);
}

const fillSpan = copySpan;

const Acc = [3]f64;

fn channels(c: u32) Acc {
    return .{ @floatFromInt((c >> 16) & 0xFF), @floatFromInt((c >> 8) & 0xFF), @floatFromInt(c & 0xFF) };
}

fn addDelta(acc: *Acc, src: u32, under: u32, alpha: f64) void {
    if (alpha <= 0 or src == under) return;
    const s = channels(src);
    const u = channels(under);
    inline for (0..3) |k| acc[k] += alpha * (s[k] - u[k]);
}

fn pack(acc: Acc) u32 {
    var c: u32 = 0;
    inline for (0..3) |k| {
        const v: u32 = @intFromFloat(@round(std.math.clamp(acc[k], 0, 255)));
        c = (c << 8) | v;
    }
    return c;
}

test "the curve is Mac's ease-out: pinned ends, fast start, monotone" {
    try std.testing.expectEqual(@as(f64, 0), ease(0));
    try std.testing.expectEqual(@as(f64, 1), ease(1));
    // (0.2, 0.8, 0.2, 1) is past 80% of the way by a third of the time.
    try std.testing.expect(ease(1.0 / 3.0) > 0.8);
    // Symmetric control x's: at x = 0.5 the curve is past 0.9.
    try std.testing.expect(ease(0.5) > 0.9 and ease(0.5) < 1);
    var prev: f64 = -1;
    var i: usize = 0;
    while (i <= 100) : (i += 1) {
        const v = ease(@as(f64, @floatFromInt(i)) / 100);
        try std.testing.expect(v >= prev);
        prev = v;
    }
    try std.testing.expectEqual(@as(f64, 1), progress(300, scope_ms));
    try std.testing.expectEqual(@as(f64, 1), progress(9999, fold_ms));
    try std.testing.expectEqual(@as(f64, 0), progress(0, fold_ms));
}

test "to all windows the old list leaves left and the new arrives from the right; back is the mirror" {
    const go = slideAt(0, true, 48);
    try std.testing.expectEqual(@as(i32, 0), go.old_dx);
    try std.testing.expectEqual(@as(i32, 48), go.new_dx);
    try std.testing.expectEqual(@as(f64, 1), go.old_alpha);
    try std.testing.expectEqual(@as(f64, 0), go.new_alpha);
    const mid = slideAt(0.5, true, 48);
    try std.testing.expectEqual(@as(i32, -24), mid.old_dx);
    try std.testing.expectEqual(@as(i32, 24), mid.new_dx);
    const done = slideAt(1, true, 48);
    try std.testing.expectEqual(@as(i32, -48), done.old_dx);
    try std.testing.expectEqual(@as(i32, 0), done.new_dx);
    try std.testing.expectEqual(@as(f64, 1), done.new_alpha);
    const back = slideAt(0.5, false, 48);
    try std.testing.expectEqual(@as(i32, 24), back.old_dx);
    try std.testing.expectEqual(@as(i32, -24), back.new_dx);
}

const bgc: u32 = 0x00202020;
const ink: u32 = 0x00E0E0E0;

fn frame(comptime w: usize, comptime h: usize, fill: u32) [w * h]u32 {
    return [_]u32{fill} ** (w * h);
}

test "a slide moves the list over a material that holds still" {
    const w = 10;
    const h = 2;
    const bg = frame(w, h, bgc);
    // Old list: a mark at x = 4; new list: a mark at x = 6. Row 0 is the
    // header (outside the region), row 1 the list.
    var old = bg;
    old[w + 4] = ink;
    var new = bg;
    new[0] = 0x00FF0000; // header pixel, new frame only
    new[w + 6] = ink;
    var out = frame(w, h, 0);
    const region: Region = .{ .left = 0, .top = 1, .right = w, .bottom = h };

    // Start: only the old list, in place - and the header is already new.
    composeSlide(&out, &bg, &old, &new, w, h, region, 0, true, 2);
    try std.testing.expectEqual(@as(u32, 0x00FF0000), out[0]);
    try std.testing.expectEqual(ink, out[w + 4]);
    try std.testing.expectEqual(bgc, out[w + 6]);
    try std.testing.expectEqual(bgc, out[w + 8]);

    // End: only the new list, in place; the old one gone.
    composeSlide(&out, &bg, &old, &new, w, h, region, 1, true, 2);
    try std.testing.expectEqual(ink, out[w + 6]);
    try std.testing.expectEqual(bgc, out[w + 4]);
    try std.testing.expectEqual(bgc, out[w + 2]);

    // Halfway to all windows: the old mark one pixel left, half faded; the
    // new one a pixel right of home, half in - and the material between and
    // around them untouched.
    composeSlide(&out, &bg, &old, &new, w, h, region, 0.5, true, 2);
    const half: u32 = 0x00808080; // 0x20 + 0.5 * (0xE0 - 0x20)
    try std.testing.expectEqual(half, out[w + 3]);
    try std.testing.expectEqual(half, out[w + 7]);
    try std.testing.expectEqual(bgc, out[w + 4]);
    try std.testing.expectEqual(bgc, out[w + 6]);
}

test "a slide never draws a list outside the region" {
    const w = 6;
    const h = 1;
    const bg = frame(w, h, bgc);
    var old = bg;
    old[1] = ink; // inside the region's left edge
    const new = bg;
    var out = frame(w, h, 0);
    // The region starts at x = 1: sliding left by 1 would put the mark at 0.
    composeSlide(&out, &bg, &old, &new, w, h, .{ .left = 1, .top = 0, .right = w, .bottom = h }, 0.5, true, 2);
    try std.testing.expectEqual(bgc, out[0]);
}

test "a fold opening reveals the group from the top down while the rows below slide" {
    const w = 1;
    const h = 8;
    const bg = frame(w, h, bgc);
    // Header at row 1; the group's rows are rows 2..4 (3 tall) open. Closed,
    // the next row (marked 0x55) sits at row 2; open, at row 5.
    var closed = bg;
    closed[1] = 0x00AAAAAA;
    closed[2] = 0x00555555;
    var open = closed;
    open[2] = 0x00010101;
    open[3] = 0x00020202;
    open[4] = 0x00030303;
    open[5] = 0x00555555;
    var out = frame(w, h, 0);
    const region: Region = .{ .left = 0, .top = 1, .right = w, .bottom = h };

    // Start: looks exactly closed.
    composeFold(&out, &bg, &open, &closed, &open, w, h, region, 2, 3, true, 0);
    try std.testing.expectEqualSlices(u32, &closed, &out);
    // End: exactly open.
    composeFold(&out, &bg, &open, &closed, &open, w, h, region, 2, 3, true, 1);
    try std.testing.expectEqualSlices(u32, &open, &out);
    // A third of the way: the group's FIRST row is revealed (top down), the
    // next row has moved down by one.
    composeFold(&out, &bg, &open, &closed, &open, w, h, region, 2, 3, true, 1.0 / 3.0);
    try std.testing.expectEqual(@as(u32, 0x00AAAAAA), out[1]);
    try std.testing.expectEqual(@as(u32, 0x00010101), out[2]);
    try std.testing.expectEqual(@as(u32, 0x00555555), out[3]);
    try std.testing.expectEqual(bgc, out[4]);
}

test "a fold closing covers the group from the bottom up and pulls the rows below after it" {
    const w = 1;
    const h = 8;
    const bg = frame(w, h, bgc);
    var closed = bg;
    closed[2] = 0x00555555;
    var open = bg;
    open[2] = 0x00010101;
    open[3] = 0x00020202;
    open[4] = 0x00030303;
    open[5] = 0x00555555;
    var out = frame(w, h, 0);
    const region: Region = .{ .left = 0, .top = 0, .right = w, .bottom = h };
    composeFold(&out, &bg, &open, &closed, &closed, w, h, region, 2, 3, false, 0);
    try std.testing.expectEqualSlices(u32, &open, &out);
    composeFold(&out, &bg, &open, &closed, &closed, w, h, region, 2, 3, false, 1);
    try std.testing.expectEqualSlices(u32, &closed, &out);
    // Two thirds through: one row of the group left, the next row right
    // under it.
    composeFold(&out, &bg, &open, &closed, &closed, w, h, region, 2, 3, false, 2.0 / 3.0);
    try std.testing.expectEqual(@as(u32, 0x00010101), out[2]);
    try std.testing.expectEqual(@as(u32, 0x00555555), out[3]);
}

test "T2349: the bands of a many-group fold are each header's lost stretch" {
    var out: [4]Band = undefined;
    // Three headers 2 tall at 0, 6 and 10 open (4 rows under the first, 2
    // under the second, 3 under the last, content to 15); folded, at 0, 2
    // and 4 with the content ending at 6.
    const heads = [_]HeadPair{
        .{ .tall_top = 0, .tall_bottom = 2, .short_top = 0 },
        .{ .tall_top = 6, .tall_bottom = 8, .short_top = 2 },
        .{ .tall_top = 10, .tall_bottom = 12, .short_top = 4 },
    };
    const n = foldBands(&heads, 15, 6, &out);
    try std.testing.expectEqual(@as(usize, 3), n);
    try std.testing.expectEqual(Band{ .y0 = 2, .h = 4 }, out[0]);
    try std.testing.expectEqual(Band{ .y0 = 8, .h = 2 }, out[1]);
    try std.testing.expectEqual(Band{ .y0 = 12, .h = 3 }, out[2]);
    // A header that keeps its stretch gives no band.
    const kept = [_]HeadPair{
        .{ .tall_top = 0, .tall_bottom = 2, .short_top = 0 },
        .{ .tall_top = 2, .tall_bottom = 4, .short_top = 2 },
        .{ .tall_top = 8, .tall_bottom = 10, .short_top = 4 },
    };
    try std.testing.expectEqual(@as(usize, 1), foldBands(&kept, 10, 6, &out));
    try std.testing.expectEqual(Band{ .y0 = 4, .h = 4 }, out[0]);
}

test "T2349: frames that are not one fold apart give no bands, so the change lands" {
    var out: [4]Band = undefined;
    // The first header moved (the list re-scrolled).
    try std.testing.expectEqual(@as(usize, 0), foldBands(&.{.{ .tall_top = 0, .tall_bottom = 2, .short_top = 1 }}, 8, 4, &out));
    // A stretch grew in the "short" frame.
    try std.testing.expectEqual(@as(usize, 0), foldBands(&.{
        .{ .tall_top = 0, .tall_bottom = 2, .short_top = 0 },
        .{ .tall_top = 4, .tall_bottom = 6, .short_top = 5 },
    }, 8, 9, &out));
    // Shrinking more than the stretch's own rows.
    try std.testing.expectEqual(@as(usize, 0), foldBands(&.{.{ .tall_top = 0, .tall_bottom = 2, .short_top = 0 }}, 4, 1, &out));
    try std.testing.expectEqual(@as(usize, 0), foldBands(&.{}, 4, 1, &out));
}

test "T2349: a many-group fold starts as the tall frame, ends as the short one, and folds every band at once" {
    const w = 1;
    const h = 10;
    const bg = frame(w, h, bgc);
    // Open: header A row 0, its rows 1..2, header B row 3, its rows 4..5,
    // a lone row 6. Folded: A 0, B 1, lone 2.
    var open = bg;
    open[0] = 0x00A0A0A0;
    open[1] = 0x00010101;
    open[2] = 0x00020202;
    open[3] = 0x00B0B0B0;
    open[4] = 0x00040404;
    open[5] = 0x00050505;
    open[6] = 0x00666666;
    var closed = bg;
    closed[0] = 0x00A0A0A0;
    closed[1] = 0x00B0B0B0;
    closed[2] = 0x00666666;
    const bands = [_]Band{ .{ .y0 = 1, .h = 2 }, .{ .y0 = 4, .h = 2 } };
    const region: Region = .{ .left = 0, .top = 0, .right = w, .bottom = h };
    var out = frame(w, h, 0);

    // Closing: tall = the old frame, short = the new.
    composeFolds(&out, &bg, &open, &closed, &closed, w, h, region, &bands, false, 0);
    try std.testing.expectEqualSlices(u32, &open, &out);
    composeFolds(&out, &bg, &open, &closed, &closed, w, h, region, &bands, false, 1);
    try std.testing.expectEqualSlices(u32, &closed, &out);
    // Halfway: each group shows its first row, everything below follows.
    composeFolds(&out, &bg, &open, &closed, &closed, w, h, region, &bands, false, 0.5);
    try std.testing.expectEqualSlices(u32, &[_]u32{ 0x00A0A0A0, 0x00010101, 0x00B0B0B0, 0x00040404, 0x00666666, bgc, bgc, bgc, bgc, bgc }, &out);

    // Opening is the same fold the other way: tall = the new frame.
    composeFolds(&out, &bg, &open, &closed, &open, w, h, region, &bands, true, 0);
    try std.testing.expectEqualSlices(u32, &closed, &out);
    composeFolds(&out, &bg, &open, &closed, &open, w, h, region, &bands, true, 1);
    try std.testing.expectEqualSlices(u32, &open, &out);
}

test "T2349: rows the tall frame cut off at the viewport come up from the short frame" {
    const w = 1;
    const h = 6;
    const bg = frame(w, h, bgc);
    // Viewport rows 0..3. Open: header 0, rows 1..3 fill it; the next
    // header sits below it, out of the picture. Folded: header 0, next 1.
    var open = bg;
    open[0] = 0x00A0A0A0;
    open[1] = 0x00010101;
    open[2] = 0x00020202;
    open[3] = 0x00030303;
    var closed = bg;
    closed[0] = 0x00A0A0A0;
    closed[1] = 0x00B0B0B0;
    const region: Region = .{ .left = 0, .top = 0, .right = w, .bottom = 4 };
    var out = frame(w, h, 0);
    composeFolds(&out, &bg, &open, &closed, &closed, w, h, region, &.{.{ .y0 = 1, .h = 3 }}, false, 2.0 / 3.0);
    // One row of the group left, then the next header from the short frame.
    try std.testing.expectEqual(@as(u32, 0x00010101), out[1]);
    try std.testing.expectEqual(@as(u32, 0x00B0B0B0), out[2]);
    try std.testing.expectEqual(bgc, out[3]);
}

test "T2291: the column's width runs from where it was shown to its new mode's" {
    try std.testing.expectEqual(@as(i32, 60), columnWidthAt(60, 264, 0));
    try std.testing.expectEqual(@as(i32, 264), columnWidthAt(60, 264, 1));
    try std.testing.expectEqual(@as(i32, 162), columnWidthAt(60, 264, 0.5));
    // Collapsing is the same line the other way.
    try std.testing.expectEqual(@as(i32, 162), columnWidthAt(264, 60, 0.5));
    try std.testing.expectEqual(@as(i32, 60), columnWidthAt(264, 60, 7));
    try std.testing.expectEqual(column_ms, 240);
}

test "T2291: rail and panel crossfade, each cut at the column's edge, over the backdrop where it does not reach" {
    // Two rows; the rail frame 2 wide, the panel frame 5 wide, the column
    // drawn 4 wide.
    const h = 2;
    const rail = [_]u32{ ink, ink, ink, ink };
    const panel = [_]u32{0x00FF0000} ** (5 * h);
    const under = [_]u32{bgc} ** (4 * h);
    var out = [_]u32{0} ** (4 * h);

    // Start: the rail as it was, the desk beyond it - the panel not yet in.
    composeColumn(&out, 4, h, &rail, 2, &panel, 5, &under, 0);
    try std.testing.expectEqualSlices(u32, &.{ ink, ink, bgc, bgc }, out[0..4]);
    // End: the panel, cut at the column's edge (its fifth column is not drawn).
    composeColumn(&out, 4, h, &rail, 2, &panel, 5, &under, 1);
    try std.testing.expectEqualSlices(u32, &([_]u32{0x00FF0000} ** 4), out[4..8]);
    // Halfway: over the rail, half rail half panel; past the rail, half desk
    // half panel.
    composeColumn(&out, 4, h, &rail, 2, &panel, 5, &under, 0.5);
    try std.testing.expectEqual(@as(u32, 0x00F07070), out[0]);
    try std.testing.expectEqual(@as(u32, 0x00901010), out[3]);
}

test "T2403: a glide composed into buffers wider than the column is drawn matches the tight one" {
    const h = 2;
    const rail = [_]u32{ ink, ink, ink, ink };
    const panel = [_]u32{0x00FF0000} ** (5 * h);
    const under_tight = [_]u32{bgc} ** (4 * h);
    var tight = [_]u32{0} ** (4 * h);
    composeColumn(&tight, 4, h, &rail, 2, &panel, 5, &under_tight, 0.5);
    // The kept buffers are 6 wide; the column is drawn 4 wide in them.
    const under_wide = [_]u32{bgc} ** (6 * h);
    const sentinel: u32 = 0x00ABCDEF;
    var wide = [_]u32{sentinel} ** (6 * h);
    composeColumnStrided(&wide, 6, 4, h, &rail, 2, &panel, 5, &under_wide, 0.5);
    for (0..h) |y| {
        try std.testing.expectEqualSlices(u32, tight[y * 4 ..][0..4], wide[y * 6 ..][0..4]);
        // Past the drawn width nothing is written.
        try std.testing.expectEqualSlices(u32, &.{ sentinel, sentinel }, wide[y * 6 + 4 ..][0..2]);
    }
}

test "T2403: the glide's blend in 256ths stays within a step of the exact one" {
    const pairs = [_][2]u32{ .{ 0x00E0E0E0, 0x00FF0000 }, .{ 0x00202020, 0x0010F0A0 }, .{ 0x00FFFFFF, 0x00000000 }, .{ 0x00123456, 0x00654321 } };
    for (pairs) |pr| {
        for (0..33) |k| {
            const p = @as(f64, @floatFromInt(k)) / 32.0;
            const a: i32 = @intFromFloat(@round(p * 256));
            const got = mix(pr[0], pr[1], a);
            var acc = channels(pr[0]);
            addDelta(&acc, pr[1], pr[0], p);
            const want = pack(acc);
            inline for (.{ 16, 8, 0 }) |sh| {
                const g: i32 = @intCast((got >> sh) & 0xFF);
                const e: i32 = @intCast((want >> sh) & 0xFF);
                try std.testing.expect(@abs(g - e) <= 1);
            }
        }
        // The ends are exact.
        try std.testing.expectEqual(pr[0], mix(pr[0], pr[1], 0));
        try std.testing.expectEqual(pr[1], mix(pr[0], pr[1], 256));
    }
}

test "rows that would come from outside the viewport are bare material" {
    const w = 1;
    const h = 4;
    const bg = frame(w, h, bgc);
    var closed = bg;
    closed[3] = ink;
    const open = bg;
    var out = frame(w, h, 0);
    // Viewport rows 1..3 (row 3 is below it). Halfway open the band is one
    // row (row 1, from the tall frame) and row 2 shows the short frame's row
    // 1; the short frame's row 3 - the ink, outside the viewport - never
    // slides into view, and row 3 itself is the new frame.
    composeFold(&out, &bg, &open, &closed, &open, w, h, .{ .left = 0, .top = 1, .right = w, .bottom = 3 }, 1, 2, true, 0.5);
    try std.testing.expectEqual(bgc, out[2]);
    try std.testing.expectEqual(bgc, out[3]);
}

test "T2401: frames note the count, the longest gap and the costliest paint" {
    var f: Frames = .{};
    f.note(1_000, 300);
    f.note(17_000, 2_000);
    f.note(60_000, 500);
    try std.testing.expectEqual(@as(u32, 3), f.count);
    try std.testing.expectEqual(@as(u64, 43_000), f.gap_max_us);
    try std.testing.expectEqual(@as(u64, 2_000), f.cost_max_us);
}

test "T2401: a step nobody painted shows as count short of steps" {
    var f: Frames = .{};
    f.step();
    f.note(1_000, 300);
    f.step();
    try std.testing.expectEqual(@as(u32, 2), f.steps);
    try std.testing.expectEqual(@as(u32, 1), f.count);
}

test "T2401: the precise clock never goes backwards" {
    const a = nowUs();
    const b = nowUs();
    try std.testing.expect(b >= a);
}

test "a followed column holds the gutter: its width is the target's plus the grid's lag (T2406)" {
    // Expanding 78 -> 238: the grid starts a whole shift (-160) behind.
    try std.testing.expectEqual(@as(i32, 78), followWidth(78, 238, -160));
    try std.testing.expectEqual(@as(i32, 158), followWidth(78, 238, -80));
    try std.testing.expectEqual(@as(i32, 238), followWidth(78, 238, 0));
    // Collapsing 238 -> 78: the grid starts +160 ahead of its new place.
    try std.testing.expectEqual(@as(i32, 238), followWidth(238, 78, 160));
    try std.testing.expectEqual(@as(i32, 118), followWidth(238, 78, 40));
    // A lag past either end never draws the card outside its two widths.
    try std.testing.expectEqual(@as(i32, 78), followWidth(78, 238, -400));
    try std.testing.expectEqual(@as(i32, 238), followWidth(78, 238, 50));
    try std.testing.expectEqual(@as(i32, 78), followWidth(238, 78, -5));
}

test "a followed column crossfades by how far it is between its two widths (T2406)" {
    try std.testing.expectEqual(@as(f64, 0), followProgress(78, 238, 78));
    try std.testing.expectEqual(@as(f64, 0.5), followProgress(78, 238, 158));
    try std.testing.expectEqual(@as(f64, 1), followProgress(78, 238, 238));
    try std.testing.expectEqual(@as(f64, 0.25), followProgress(238, 78, 198));
    try std.testing.expectEqual(@as(f64, 1), followProgress(100, 100, 100));
    try std.testing.expectEqual(@as(f64, 1), followProgress(78, 238, 300));
}

test "T2856: the own-clock column's declared ease picks up where its clock has it" {
    var out: [2 * comp_overlay.ease_segments]comp_overlay.Cubic = undefined;
    // From the start: the whole ease, 0 to 1 over the glide.
    const whole = easeTail(240, 0, &out);
    try std.testing.expectApproxEqAbs(@as(f64, 0.24), whole.span_s, 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 0), whole.curve[0].at(0), 1e-6);
    // A quarter-pixel's accuracy over a 400 px glide, sampled on its way.
    for ([_]u64{ 20, 60, 120, 200 }) |ms| {
        const t_s = @as(f64, @floatFromInt(ms)) / 1000;
        try std.testing.expect(@abs(curveAt(whole.curve, t_s) - progress(ms, 240)) * 400 < 0.25);
    }
    // 90 ms in: the part left, re-based to start now, at the clock's value.
    const left = easeTail(240, 90, &out);
    try std.testing.expectApproxEqAbs(@as(f64, 0.15), left.span_s, 1e-9);
    try std.testing.expect(@abs(left.curve[0].at(0) - progress(90, 240)) * 400 < 0.25);
    try std.testing.expect(@abs(curveAt(left.curve, 0.15) - 1) * 400 < 0.25);
    // Over: nothing to declare.
    try std.testing.expectEqual(@as(usize, 0), easeTail(240, 240, &out).curve.len);
    try std.testing.expectEqual(@as(usize, 0), easeTail(0, 0, &out).curve.len);
}

test "T2856: a followed column's declared edge runs from where it was declared to its landing" {
    const tau = 0.045;
    try std.testing.expectEqual(@as(i32, 76), followedEdgeAt(76, 264, tau, 0));
    const mid = followedEdgeAt(76, 264, tau, tau);
    // One time constant in: about 63% of the way.
    try std.testing.expect(mid > 76 + 110 and mid < 76 + 130);
    try std.testing.expectEqual(@as(i32, 264), followedEdgeAt(76, 264, tau, 1));
    // Collapsing runs the other way, never past either end.
    const back = followedEdgeAt(264, 76, tau, tau);
    try std.testing.expect(back < 264 and back > 76);
}

fn curveAt(segs: []const comp_overlay.Cubic, t_s: f64) f64 {
    var c = segs[0];
    for (segs) |s| {
        if (s.begin_s <= t_s) c = s;
    }
    return c.at(t_s);
}
