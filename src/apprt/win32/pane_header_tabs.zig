//! The tab strip in a pane header (T4304, Mac `PaneHeaderTabLayout` /
//! `PaneHeaderTab`, 1a796976b1). Pure geometry - no OS imports - so every
//! number is asserted in the `none` lane, as `rearrange_header.zig` is.
//!
//! When several panes share one place as tabs (`pane_tabs.zig`), the place's
//! header shows a tab per pane instead of the one title. Each tab is as wide
//! as its content up to 200pt, and when the strip is too narrow they all
//! shrink in proportion to their width (CSS `flex-shrink`). A tab's width
//! never depends on which tab is on show, so a switch moves nothing.
//!
//! Inside a tab, left to right: the pane's kind glyph, its title (taking
//! what is left, clipped with an ellipsis), the banner-changed dot and the
//! close button. The dot and the close always hold their room - shown or not
//! - so nothing moves when either appears.
//!
//! Spacing follows the win32 design system's 4 DIP scale
//! (`docs/design/win32-design-system.md` section 1). Mac's in-tab spacing is
//! 6pt; this port takes the scale's `sm` (4) - the one deliberate departure,
//! and the reason it is written down here rather than discovered.
//!
//! Distances are physical pixels, scaled once from DIP by `Metrics.forScale`.

const std = @import("std");
const testing = std.testing;

/// A rectangle in win32 `RECT` terms: `right`/`bottom` exclusive.
pub const Rect = struct {
    left: i32,
    top: i32,
    right: i32,
    bottom: i32,

    pub fn width(self: Rect) i32 {
        return self.right - self.left;
    }

    pub fn height(self: Rect) i32 {
        return self.bottom - self.top;
    }

    pub fn contains(self: Rect, x: i32, y: i32) bool {
        return x >= self.left and x < self.right and y >= self.top and y < self.bottom;
    }

    pub fn isEmpty(self: Rect) bool {
        return self.right <= self.left or self.bottom <= self.top;
    }
};

/// The pressed (on-show) tab's and a hovered tab's fill corner, in DIP: the
/// list-row highlight radius (design system 3.1, Mac's 6).
pub const tab_radius_dip: f32 = 6;

/// The most tabs one strip lays out. A place holds at most
/// `pane_tabs.max_tabs`; this is the same number, kept here so the module
/// stays free of the model's imports.
pub const max_tabs: usize = 64;

/// How much of a tab shows while it is dragged out of its strip (T4314,
/// Mac `PaneHeaderTab` `.opacity(isDragging ? 0.35 : 1)`): it stays behind,
/// dimmed, until the drop. Applied as a mix toward the band, the one way GDI
/// paints a tab at less than full ink.
pub const dragged_opacity: f64 = 0.35;

/// The strip's sizes in physical pixels.
pub const Metrics = struct {
    /// A tab's widest (Mac `PaneHeaderMetrics.tabMaxWidth`, 200pt).
    max_tab: i32,
    /// Between two tabs (Mac `PaneHeaderTabLayout.spacing`, 2pt; `xs`).
    spacing: i32,
    /// From a tab's left edge to its glyph (Mac's leading 8pt; `md`).
    lead: i32,
    /// From the close button to the tab's right edge (Mac 4pt; `sm`).
    trail: i32,
    /// Between the glyph, title, dot and close (`sm`; Mac 6pt, see above).
    gap: i32,
    /// The kind glyph's box (14pt, the header's own glyph size).
    glyph: i32,
    /// The banner-changed dot (Mac 6pt).
    dot: i32,
    /// The close button's square (Mac 16pt).
    close: i32,
    /// The pill's inset from the band's top and bottom (Mac 4pt; `sm`).
    vpad: i32,
    /// The pill's corner radius.
    radius: i32,

    pub fn forScale(scale: f32) Metrics {
        return .{
            .max_tab = scaled(200, scale),
            .spacing = scaled(2, scale),
            .lead = scaled(8, scale),
            .trail = scaled(4, scale),
            .gap = scaled(4, scale),
            .glyph = scaled(14, scale),
            .dot = scaled(6, scale),
            .close = scaled(16, scale),
            .vpad = scaled(4, scale),
            .radius = scaled(@intFromFloat(tab_radius_dip), scale),
        };
    }

    /// Everything in a tab but its title: what a tab with an empty title
    /// would want.
    pub fn chrome(self: Metrics) i32 {
        return self.lead + self.glyph + self.gap + self.gap + self.dot + self.gap + self.close + self.trail;
    }

    /// The width a tab whose title measures `title_px` would like, before
    /// the 200pt cap and any shrinking.
    pub fn ideal(self: Metrics, title_px: i32) i32 {
        return self.chrome() + @max(title_px, 0);
    }
};

fn scaled(points: i32, scale: f32) i32 {
    const v: f32 = @round(@as(f32, @floatFromInt(points)) * scale);
    return @max(@as(i32, @intFromFloat(v)), 1);
}

/// Each tab's width, into `out`, for tabs that would like `ideal` in
/// `available` pixels (Mac `PaneHeaderTabLayout.widths`): each capped at
/// `max_tab`, and when the capped run plus its spacing does not fit, every
/// tab scaled by the same factor. Never negative.
pub fn widths(m: Metrics, ideal: []const i32, available: i32, out: []i32) []i32 {
    const n = @min(ideal.len, out.len);
    if (n == 0) return out[0..0];
    var total: i64 = 0;
    for (ideal[0..n], 0..) |w, i| {
        out[i] = std.math.clamp(w, 0, m.max_tab);
        total += out[i];
    }
    const room: i64 = @max(0, @as(i64, available) - @as(i64, m.spacing) * @as(i64, @intCast(n - 1)));
    if (total <= room or total == 0) return out[0..n];
    for (out[0..n]) |*w| w.* = @intCast(@divFloor(@as(i64, w.*) * room, total));
    return out[0..n];
}

/// One tab's parts.
pub const Tab = struct {
    /// The whole tab: its click target and drag source.
    box: Rect,
    /// The pressed / hovered fill: the box inset `vpad` top and bottom.
    pill: Rect,
    /// The kind glyph (or favicon). Empty when the tab is too narrow for it.
    glyph: Rect,
    /// Where the title is drawn, clipped. May be empty.
    title: Rect,
    /// The banner-changed dot. Holds its room whether or not it shows.
    dot: Rect,
    /// The close button. Holds its room whether or not it shows.
    close: Rect,
};

/// The tabs of a strip occupying `strip`, whose titles measure `title_px`,
/// into `out`. The strip's height is the band's; every part is centred on
/// it. A tab too narrow for its parts drops the glyph and then the title -
/// the dot and the close keep their place at the right, so the hand on the
/// close never misses it.
pub fn layout(m: Metrics, strip: Rect, title_px: []const i32, out: []Tab) []Tab {
    const n = @min(@min(title_px.len, out.len), max_tabs);
    if (n == 0 or strip.isEmpty()) return out[0..0];
    var ideal_buf: [max_tabs]i32 = undefined;
    for (title_px[0..n], 0..) |t, i| ideal_buf[i] = m.ideal(t);
    var w_buf: [max_tabs]i32 = undefined;
    const ws = widths(m, ideal_buf[0..n], strip.width(), &w_buf);

    var x = strip.left;
    for (ws, 0..) |w, i| {
        const box: Rect = .{ .left = x, .top = strip.top, .right = x + w, .bottom = strip.bottom };
        out[i] = tabParts(m, box);
        x += w + m.spacing;
    }
    return out[0..n];
}

/// A tab's parts laid out in `box` - a laid-out tab's, or one a drop slot
/// slides aside (T4315).
pub fn tabParts(m: Metrics, box: Rect) Tab {
    const close_right = box.right - m.trail;
    const close = centered(box, close_right - m.close, m.close);
    const dot_right = close.left - m.gap;
    const dot = centered(box, dot_right - m.dot, m.dot);
    const glyph_left = box.left + m.lead;
    const room_end = dot.left - m.gap;
    // The glyph only where it fits with a gap before the dot.
    const glyph = if (glyph_left + m.glyph <= room_end)
        centered(box, glyph_left, m.glyph)
    else
        Rect{ .left = glyph_left, .top = box.top, .right = glyph_left, .bottom = box.top };
    const title_left = if (glyph.isEmpty()) glyph_left else glyph.right + m.gap;
    const title: Rect = .{
        .left = title_left,
        .top = box.top,
        .right = @max(title_left, room_end),
        .bottom = box.bottom,
    };
    return .{
        .box = box,
        .pill = .{ .left = box.left, .top = box.top + m.vpad, .right = box.right, .bottom = box.bottom - m.vpad },
        .glyph = glyph,
        .title = title,
        .dot = dot,
        .close = close,
    };
}

fn centered(band: Rect, left: i32, size: i32) Rect {
    const top = band.top + @divFloor(band.height() - size, 2);
    return .{ .left = left, .top = top, .right = left + size, .bottom = top + size };
}

/// What a point on the strip is over.
pub const Hit = struct {
    /// Which tab, left to right.
    index: usize,
    /// On that tab's close button (which shows on hover, so it is always
    /// live under the pointer).
    close: bool,
};

/// The tab under `(x, y)`, or null between tabs and off the strip. The
/// close is tested first: it sits inside its tab.
pub fn hitTest(tabs: []const Tab, x: i32, y: i32) ?Hit {
    for (tabs, 0..) |t, i| {
        if (!t.box.contains(x, y)) continue;
        return .{ .index = i, .close = t.close.contains(x, y) };
    }
    return null;
}

/// Whether tab `index` shows its close button: the one on show always, any
/// other while the pointer is over it (Mac `isActive || isHovering`).
pub fn closeShown(active: bool, hovered: bool) bool {
    return active or hovered;
}

/// Whether tab `index` shows the banner-changed dot: its banner changed
/// while hidden, and it is not the tab on show (Mac `paneBannerUnseen &&
/// !isActive`).
pub fn dotShown(active: bool, banner_unseen: bool) bool {
    return banner_unseen and !active;
}

// -------------------------------------------------------------------------
// Tests
// -------------------------------------------------------------------------

const scales = [_]f32{ 1.0, 1.25, 1.5, 2.0 };

test "T4304: tabs keep their content width when there is room, capped at 200pt" {
    for (scales) |s| {
        const m = Metrics.forScale(s);
        var out: [3]i32 = undefined;
        const ws = widths(m, &.{ 50, 120, 900 }, 100_000, &out);
        try testing.expectEqual(@as(i32, 50), ws[0]);
        try testing.expectEqual(@as(i32, 120), ws[1]);
        try testing.expectEqual(m.max_tab, ws[2]);
    }
}

test "T4304: too narrow, every tab shrinks by the same factor and the run fits" {
    for (scales) |s| {
        const m = Metrics.forScale(s);
        var out: [3]i32 = undefined;
        const available: i32 = @divTrunc(m.max_tab * 3, 2);
        const ws = widths(m, &.{ @divTrunc(m.max_tab, 2), m.max_tab, @divTrunc(m.max_tab * 3, 2) }, available, &out);
        var sum: i32 = 0;
        for (ws) |w| sum += w;
        try testing.expect(sum + m.spacing * 2 <= available);
        // In proportion to the CAPPED widths: the widest asks only for the cap.
        try testing.expect(ws[0] < ws[1]);
        try testing.expect(@abs(ws[1] - ws[2]) <= 1);
        try testing.expect(@abs(ws[0] * 2 - ws[1]) <= 2);
    }
}

test "T4304: no room at all gives zero-width tabs, never negative" {
    const m = Metrics.forScale(1.0);
    var out: [2]i32 = undefined;
    const ws = widths(m, &.{ 80, 80 }, 0, &out);
    try testing.expectEqual(@as(i32, 0), ws[0]);
    try testing.expectEqual(@as(i32, 0), ws[1]);
}

test "T4304: tabs run left to right from the strip's edge, spacing apart, and do not overlap" {
    for (scales) |s| {
        const m = Metrics.forScale(s);
        const strip: Rect = .{ .left = 40, .top = 10, .right = 1000, .bottom = 10 + scaled(30, s) };
        var out: [3]Tab = undefined;
        const tabs = layout(m, strip, &.{ 60, 80, 40 }, &out);
        try testing.expectEqual(@as(usize, 3), tabs.len);
        try testing.expectEqual(strip.left, tabs[0].box.left);
        for (tabs[1..], 0..) |t, i| try testing.expectEqual(tabs[i].box.right + m.spacing, t.box.left);
        for (tabs) |t| try testing.expect(t.box.right <= strip.right);
    }
}

test "T4304: a switch moves nothing - widths do not depend on which tab is on show" {
    // `layout` takes no 'active' at all; this pins that it never grows one.
    const m = Metrics.forScale(1.5);
    const strip: Rect = .{ .left = 0, .top = 0, .right = 600, .bottom = 45 };
    var a: [2]Tab = undefined;
    var b: [2]Tab = undefined;
    const ta = layout(m, strip, &.{ 70, 90 }, &a);
    const tb = layout(m, strip, &.{ 70, 90 }, &b);
    try testing.expectEqualDeep(ta[0], tb[0]);
    try testing.expectEqualDeep(ta[1], tb[1]);
}

test "T4304: inside a tab - glyph, title, dot, close left to right, a gap apart, centred on the band" {
    for (scales) |s| {
        const m = Metrics.forScale(s);
        const strip: Rect = .{ .left = 0, .top = 0, .right = 2000, .bottom = scaled(30, s) };
        var out: [1]Tab = undefined;
        const t = layout(m, strip, &.{scaled(60, s)}, &out)[0];
        try testing.expectEqual(t.box.left + m.lead, t.glyph.left);
        try testing.expectEqual(t.glyph.right + m.gap, t.title.left);
        try testing.expectEqual(t.title.right + m.gap, t.dot.left);
        try testing.expectEqual(t.dot.right + m.gap, t.close.left);
        try testing.expectEqual(t.box.right - m.trail, t.close.right);
        // The title gets exactly what it measured: the ideal width is the
        // sum of the parts.
        try testing.expectEqual(scaled(60, s), t.title.width());
        // Centred: top and bottom margins within a pixel of each other.
        inline for (.{ "glyph", "dot", "close" }) |f| {
            const r = @field(t, f);
            try testing.expect(@abs((r.top - t.box.top) - (t.box.bottom - r.bottom)) <= 1);
        }
        try testing.expectEqual(m.close, t.close.width());
        try testing.expectEqual(m.close, t.close.height());
    }
}

test "T4304: the dot and close hold their room - same place whether shown or not" {
    // Geometry carries no shown flag; the paint decides. Pin the flags.
    try testing.expect(closeShown(true, false));
    try testing.expect(closeShown(false, true));
    try testing.expect(!closeShown(false, false));
    try testing.expect(dotShown(false, true));
    try testing.expect(!dotShown(true, true));
    try testing.expect(!dotShown(false, false));
}

test "T4304: a squeezed tab drops its glyph and title, never its close" {
    const m = Metrics.forScale(1.0);
    const strip: Rect = .{ .left = 0, .top = 0, .right = 2 * (m.close + m.dot + m.gap * 2 + m.trail) + m.spacing, .bottom = 30 };
    var out: [2]Tab = undefined;
    const tabs = layout(m, strip, &.{ 200, 200 }, &out);
    for (tabs) |t| {
        try testing.expect(t.glyph.isEmpty());
        try testing.expect(t.title.width() <= 0 or t.title.right <= t.dot.left);
        try testing.expect(t.close.left >= t.box.left);
        try testing.expectEqual(t.box.right - m.trail, t.close.right);
    }
}

test "T4304: the hit test finds the tab and its close, and nothing between tabs" {
    const m = Metrics.forScale(1.0);
    const strip: Rect = .{ .left = 0, .top = 0, .right = 800, .bottom = 30 };
    var out: [2]Tab = undefined;
    const tabs = layout(m, strip, &.{ 50, 50 }, &out);
    const h0 = hitTest(tabs, tabs[0].title.left + 1, 15).?;
    try testing.expectEqual(@as(usize, 0), h0.index);
    try testing.expect(!h0.close);
    const h1 = hitTest(tabs, tabs[1].close.left + 1, tabs[1].close.top + 1).?;
    try testing.expectEqual(@as(usize, 1), h1.index);
    try testing.expect(h1.close);
    // The spacing between the two tabs is nobody's.
    try testing.expect(hitTest(tabs, tabs[0].box.right, 15) == null);
    // Past the last tab: the header's own band, not a tab.
    try testing.expect(hitTest(tabs, tabs[1].box.right + 5, 15) == null);
}

test "T4304: sizes are on the 4 DIP scale at every DPI the header is asserted at" {
    for (scales) |s| {
        const m = Metrics.forScale(s);
        try testing.expectEqual(scaled(200, s), m.max_tab);
        try testing.expectEqual(scaled(4, s), m.gap);
        try testing.expectEqual(scaled(4, s), m.vpad);
        try testing.expectEqual(scaled(8, s), m.lead);
        try testing.expectEqual(scaled(6, s), m.radius);
    }
}
