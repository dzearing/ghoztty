//! The drop slot a pane header opens while a pane is dragged over it (T4315,
//! Mac 165beb1d47 `PaneHeaderTabSlot` / `PaneHeaderTabStrip`). Pure geometry
//! and timing - no OS imports - so every number is asserted in the `none`
//! lane, as `pane_header_tabs.zig` is.
//!
//! A pane dragged onto another place's header becomes a tab there
//! (`pane_drop.Target.tab`, T4277). While it is over the header, the header
//! shows ONE dashed slot the size of the tab the pane will be, at the index the
//! drop would take, and the other tabs slide aside for it: the slot opens from
//! nothing to its width, moves among the tabs as the index changes, and closes
//! back to nothing when the pointer leaves the header. Every one of those is
//! the same 0.2 s ease (Mac `PaneHeaderMetrics.slide`,
//! `.timingCurve(0.2, 0.8, 0.2, 1, duration: 0.2)`). A place of one pane shows
//! its title as a tab beside the slot.
//!
//! **The index never oscillates, and this module is why it does not have to
//! hold anything.** Mac reads the drop index off markers that move WITH the
//! sliding tabs, so its drag session pins the header as it was when the
//! pointer came onto it (`PaneDragSession.heldHeader`). Here the drop geometry
//! is read from the header's layout (`Window.dropHeaders`), never from where a
//! tab is drawn, so the tabs this module slides are a paint-only answer: the
//! resolver keeps reading them where they REST, which is the contract
//! `pane_drop.Header.tabs` states.

const std = @import("std");
const testing = std.testing;
const pane_header_tabs = @import("pane_header_tabs.zig");
const transition = @import("pane_sidebar_transition.zig");

pub const Rect = pane_header_tabs.Rect;
pub const Metrics = pane_header_tabs.Metrics;
pub const max_tabs = pane_header_tabs.max_tabs;

/// One slide: the slot opening, moving or closing, and the tabs making room
/// (Mac `PaneHeaderMetrics.slide`, 0.2 s).
pub const slide_ms: u64 = 200;

/// The frame cadence while a slot moves.
pub const frame_ms: u32 = transition.frame_ms;

/// The slot's fill: the accent at this alpha over the band (Mac
/// `Color.accentColor.opacity(0.12)`).
pub const fill_alpha: f32 = 0.12;
/// The dashed outline's ink: this much of the way from the band to the accent
/// (Mac `.strokeBorder(Color.accentColor.opacity(0.8))`).
pub const stroke_mix: f64 = 0.8;
/// The slot's glyph and title: secondary ink at this opacity (Mac
/// `.opacity(0.75)`).
pub const content_opacity: f64 = 0.75;
/// The dash, in DIP: 4 on, 3 off (Mac `dash: [4, 3]`), a 1 DIP line.
pub const dash_on_dip: f32 = 4;
pub const dash_off_dip: f32 = 3;
pub const line_dip: f32 = 1;

/// The slot's width: the tab the dragged pane will be - its glyph, its
/// title, and the room the dot and the close keep - capped as a tab is.
pub fn slotWidth(m: Metrics, title_px: i32) i32 {
    return @min(m.ideal(title_px), m.max_tab);
}

/// Where the tabs and the slot are drawn at one instant. `tabs[0..n]` are the
/// place's tabs in tab order; the slot is not one of them.
pub const Strip = struct {
    n: usize = 0,
    tabs: [max_tabs]Rect = undefined,
    slot: Rect = .{ .left = 0, .top = 0, .right = 0, .bottom = 0 },

    pub fn eql(a: *const Strip, b: *const Strip) bool {
        if (a.n != b.n) return false;
        if (!std.meta.eql(a.slot, b.slot)) return false;
        for (a.tabs[0..a.n], b.tabs[0..b.n]) |x, y| if (!std.meta.eql(x, y)) return false;
        return true;
    }
};

/// The tabs where they rest, with the slot shut to nothing at `index`'s seam:
/// where an opening slot starts and a closing one ends.
pub fn closedLayout(rest: []const Rect, index: usize) Strip {
    var s: Strip = .{ .n = @min(rest.len, max_tabs) };
    for (rest[0..s.n], 0..) |r, i| s.tabs[i] = r;
    if (s.n == 0) return s;
    const seam = if (index < s.n) rest[index].left else rest[s.n - 1].right;
    s.slot = .{ .left = seam, .top = rest[0].top, .right = seam, .bottom = rest[0].bottom };
    return s;
}

/// The tabs and the slot with the slot open at `index` (0 = before the first
/// tab, `rest.len` = after the last): every tab keeps its resting width, the
/// slot takes `slot_w`, `spacing` apart, run from the strip's left. When the
/// run no longer fits the strip, every box - the slot's too - shrinks by the
/// same factor, the way the strip itself fits its tabs
/// (`pane_header_tabs.widths`).
pub fn openLayout(m: Metrics, strip: Rect, rest: []const Rect, index: usize, slot_w: i32) Strip {
    const n = @min(rest.len, max_tabs - 1);
    var s: Strip = .{ .n = n };
    if (n == 0) return s;
    const at = @min(index, n);
    var ideal: [max_tabs]i32 = undefined;
    var k: usize = 0;
    for (0..n + 1) |i| {
        ideal[i] = if (i == at) slot_w else rest[k].width();
        if (i != at) k += 1;
    }
    // `widths` caps each at a tab's widest; the slot already is, and a
    // resting tab never exceeds it.
    var out: [max_tabs]i32 = undefined;
    const ws = pane_header_tabs.widths(m, ideal[0 .. n + 1], strip.width(), &out);
    const top = rest[0].top;
    const bottom = rest[0].bottom;
    var x = strip.left;
    k = 0;
    for (ws, 0..) |w, i| {
        const box: Rect = .{ .left = x, .top = top, .right = x + w, .bottom = bottom };
        if (i == at) s.slot = box else {
            s.tabs[k] = box;
            k += 1;
        }
        x += w + m.spacing;
    }
    return s;
}

/// The one strip a lone place's header shows while a slot is open in it: its
/// title as a tab (Mac: "a place of one pane shows its title as a tab beside
/// it"), laid out exactly as a tab of a strip of one would be.
pub fn loneTab(m: Metrics, strip: Rect, title_px: i32) Rect {
    var out: [1]pane_header_tabs.Tab = undefined;
    const laid = pane_header_tabs.layout(m, strip, &.{title_px}, &out);
    if (laid.len == 0) return .{ .left = strip.left, .top = strip.top, .right = strip.left, .bottom = strip.bottom };
    return laid[0].box;
}

/// A header's slot in motion: from where it was drawn when it was last sent
/// somewhere, easing to where it is going.
pub const Anim = struct {
    from: Strip,
    to: Strip,
    start_ms: u64,
    ms: u64 = slide_ms,

    /// A slot that starts shut at `closed` and opens to `open`.
    pub fn opening(closed: Strip, open: Strip, now_ms: u64) Anim {
        return .{ .from = closed, .to = open, .start_ms = now_ms };
    }

    pub fn progress(self: *const Anim, now_ms: u64) f64 {
        return transition.progress(now_ms -| self.start_ms, self.ms);
    }

    pub fn done(self: *const Anim, now_ms: u64) bool {
        return now_ms -| self.start_ms >= self.ms or Strip.eql(&self.from, &self.to);
    }

    /// Where everything is drawn at `now_ms`. A strip whose tab count
    /// changed mid-flight (the place gained or lost a tab) jumps to where it
    /// is going: there is no tab to ease from.
    pub fn at(self: *const Anim, now_ms: u64) Strip {
        if (self.from.n != self.to.n) return self.to;
        const p = self.progress(now_ms);
        var s: Strip = .{ .n = self.to.n, .slot = lerpRect(self.from.slot, self.to.slot, p) };
        for (0..s.n) |i| s.tabs[i] = lerpRect(self.from.tabs[i], self.to.tabs[i], p);
        return s;
    }

    /// Send it to `to`, from wherever it is drawn now. A target it is already
    /// going to leaves the motion alone, so a pointer resting on one index
    /// does not restart the slide on every move.
    pub fn retarget(self: *Anim, to: Strip, now_ms: u64) void {
        if (Strip.eql(&self.to, &to)) return;
        self.from = self.at(now_ms);
        self.to = to;
        self.start_ms = now_ms;
    }
};

fn lerp(a: i32, b: i32, p: f64) i32 {
    const v = @as(f64, @floatFromInt(a)) + (@as(f64, @floatFromInt(b)) - @as(f64, @floatFromInt(a))) * p;
    return @intFromFloat(@round(v));
}

fn lerpRect(a: Rect, b: Rect, p: f64) Rect {
    return .{ .left = lerp(a.left, b.left, p), .top = lerp(a.top, b.top, p), .right = lerp(a.right, b.right, p), .bottom = lerp(a.bottom, b.bottom, p) };
}

// -------------------------------------------------------------------------
// Tests
// -------------------------------------------------------------------------

const scales = [_]f32{ 1.0, 1.25, 1.5, 2.0 };

fn restTabs(m: Metrics, strip: Rect, titles: []const i32, out: []Rect) []Rect {
    var tabs: [8]pane_header_tabs.Tab = undefined;
    const laid = pane_header_tabs.layout(m, strip, titles, &tabs);
    for (laid, 0..) |t, i| out[i] = t.box;
    return out[0..laid.len];
}

test "T4315: the slot is the size of the tab the pane will be, capped as a tab is" {
    for (scales) |s| {
        const m = Metrics.forScale(s);
        try testing.expectEqual(m.ideal(40), slotWidth(m, 40));
        try testing.expectEqual(m.max_tab, slotWidth(m, 5000));
        // An empty title still keeps the glyph, dot and close room.
        try testing.expectEqual(m.chrome(), slotWidth(m, 0));
    }
}

test "T4315: open at an index, the tabs after it slide right by the slot and a spacing; those before stay" {
    for (scales) |s| {
        const m = Metrics.forScale(s);
        const strip: Rect = .{ .left = 40, .top = 10, .right = 4000, .bottom = 40 };
        var buf: [3]Rect = undefined;
        const rest = restTabs(m, strip, &.{ 60, 80, 40 }, &buf);
        const w = slotWidth(m, 70);
        for (0..rest.len + 1) |idx| {
            const o = openLayout(m, strip, rest, idx, w);
            try testing.expectEqual(rest.len, o.n);
            try testing.expectEqual(w, o.slot.width());
            for (0..rest.len) |i| {
                const shift: i32 = if (i >= idx) w + m.spacing else 0;
                try testing.expectEqual(rest[i].left + shift, o.tabs[i].left);
                // Same width: a tab making room is not a tab resizing.
                try testing.expectEqual(rest[i].width(), o.tabs[i].width());
            }
            // The slot sits in the gap it opened, spacing either side.
            if (idx > 0) try testing.expectEqual(o.tabs[idx - 1].right + m.spacing, o.slot.left);
            if (idx < rest.len) try testing.expectEqual(o.slot.right + m.spacing, o.tabs[idx].left);
        }
    }
}

test "T4315: a run that no longer fits shrinks every box together, slot included, and stays inside the strip" {
    const m = Metrics.forScale(1.0);
    const strip: Rect = .{ .left = 0, .top = 0, .right = 300, .bottom = 30 };
    var buf: [2]Rect = undefined;
    const rest = restTabs(m, strip, &.{ 100, 100 }, &buf);
    const o = openLayout(m, strip, rest, 1, slotWidth(m, 100));
    try testing.expect(o.tabs[1].right <= strip.right);
    try testing.expect(o.slot.width() < slotWidth(m, 100));
    try testing.expect(o.tabs[0].width() < rest[0].width() or rest[0].width() + o.slot.width() + rest[1].width() + 2 * m.spacing <= strip.width());
}

test "T4315: shut, the slot is nothing at the seam its index names, and the tabs rest" {
    const m = Metrics.forScale(1.0);
    const strip: Rect = .{ .left = 0, .top = 0, .right = 2000, .bottom = 30 };
    var buf: [2]Rect = undefined;
    const rest = restTabs(m, strip, &.{ 50, 50 }, &buf);
    const c0 = closedLayout(rest, 0);
    try testing.expectEqual(rest[0].left, c0.slot.left);
    try testing.expectEqual(@as(i32, 0), c0.slot.width());
    const c1 = closedLayout(rest, 1);
    try testing.expectEqual(rest[1].left, c1.slot.left);
    const c2 = closedLayout(rest, 2);
    try testing.expectEqual(rest[1].right, c2.slot.left);
    for (rest, 0..) |r, i| try testing.expectEqual(r, c2.tabs[i]);
}

test "T4315: opening eases from nothing to the slot's width over 0.2s, strongly out" {
    const m = Metrics.forScale(1.0);
    const strip: Rect = .{ .left = 0, .top = 0, .right = 2000, .bottom = 30 };
    var buf: [2]Rect = undefined;
    const rest = restTabs(m, strip, &.{ 50, 50 }, &buf);
    const w = slotWidth(m, 60);
    const a = Anim.opening(closedLayout(rest, 1), openLayout(m, strip, rest, 1, w), 1000);
    try testing.expectEqual(@as(i32, 0), a.at(1000).slot.width());
    const mid = a.at(1100).slot.width();
    try testing.expect(mid > @divTrunc(w, 2) and mid < w); // past half at half time: an ease-out
    try testing.expectEqual(w, a.at(1200).slot.width());
    try testing.expect(a.done(1200));
    try testing.expect(!a.done(1199));
    // The tab after the slot travels with it; the one before never moves.
    try testing.expectEqual(rest[0], a.at(1100).tabs[0]);
    try testing.expect(a.at(1100).tabs[1].left > rest[1].left);
}

test "T4315: one slot per header - a new index moves it from where it is drawn, never restarting from nothing" {
    const m = Metrics.forScale(1.0);
    const strip: Rect = .{ .left = 0, .top = 0, .right = 2000, .bottom = 30 };
    var buf: [3]Rect = undefined;
    const rest = restTabs(m, strip, &.{ 50, 50, 50 }, &buf);
    const w = slotWidth(m, 60);
    var a = Anim.opening(closedLayout(rest, 0), openLayout(m, strip, rest, 0, w), 0);
    const drawn = a.at(100);
    a.retarget(openLayout(m, strip, rest, 2, w), 100);
    // Continuous: the first frame after the move is where it was drawn.
    try testing.expect(Strip.eql(&drawn, &a.at(100)));
    // ...and it lands at the new index, full width.
    const end = a.at(300);
    try testing.expectEqual(w, end.slot.width());
    try testing.expectEqual(end.tabs[1].right + m.spacing, end.slot.left);
    // Only moving right on the way: a sweep to the right never steps back.
    var last = a.at(100).slot.left;
    var t: u64 = 100;
    while (t <= 300) : (t += 8) {
        const x = a.at(t).slot.left;
        try testing.expect(x >= last);
        last = x;
    }
}

test "T4315: the same target again leaves the motion alone" {
    const m = Metrics.forScale(1.0);
    const strip: Rect = .{ .left = 0, .top = 0, .right = 2000, .bottom = 30 };
    var buf: [2]Rect = undefined;
    const rest = restTabs(m, strip, &.{ 50, 50 }, &buf);
    const open = openLayout(m, strip, rest, 1, slotWidth(m, 60));
    var a = Anim.opening(closedLayout(rest, 1), open, 0);
    a.retarget(open, 150);
    try testing.expectEqual(@as(u64, 0), a.start_ms);
}

test "T4315: closing eases the slot back to nothing and the tabs back to rest" {
    const m = Metrics.forScale(1.5);
    const strip: Rect = .{ .left = 0, .top = 0, .right = 3000, .bottom = 45 };
    var buf: [2]Rect = undefined;
    const rest = restTabs(m, strip, &.{ 80, 80 }, &buf);
    var a = Anim.opening(closedLayout(rest, 1), openLayout(m, strip, rest, 1, slotWidth(m, 90)), 0);
    a.retarget(closedLayout(rest, 1), 400);
    try testing.expect(a.at(450).slot.width() > 0);
    const end = a.at(600);
    try testing.expectEqual(@as(i32, 0), end.slot.width());
    for (rest, 0..) |r, i| try testing.expectEqual(r, end.tabs[i]);
    try testing.expect(a.done(600));
}

test "T4315: a lone place's title is laid out as a strip of one would lay its tab" {
    for (scales) |s| {
        const m = Metrics.forScale(s);
        const strip: Rect = .{ .left = 12, .top = 0, .right = 900, .bottom = 30 };
        const r = loneTab(m, strip, 70);
        try testing.expectEqual(strip.left, r.left);
        try testing.expectEqual(m.ideal(70), r.width());
        // A strip too narrow for it gives it what there is.
        const tiny: Rect = .{ .left = 0, .top = 0, .right = 20, .bottom = 30 };
        try testing.expect(loneTab(m, tiny, 70).right <= tiny.right);
    }
}

test "T4315: a place that gained a tab mid-flight jumps to where it is going" {
    var a: Anim = .{ .from = .{ .n = 1 }, .to = .{ .n = 2 }, .start_ms = 0 };
    a.to.tabs[0] = .{ .left = 5, .top = 0, .right = 10, .bottom = 1 };
    a.to.tabs[1] = .{ .left = 15, .top = 0, .right = 20, .bottom = 1 };
    try testing.expectEqual(@as(usize, 2), a.at(50).n);
    try testing.expectEqual(@as(i32, 15), a.at(50).tabs[1].left);
}
