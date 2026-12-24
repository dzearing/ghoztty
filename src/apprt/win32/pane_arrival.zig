//! A new pane arrives in two beats (T4573; Mac 9bc4487641,
//! `PaneStackState.arrivals` / `PaneStageView.arrivalOpacity`).
//!
//! A split used to snap: every card jumped to its new slot and the new pane
//! appeared at once. On the Mac it now arrives so it is plain where it lands:
//!
//!   1. **The room is made.** Every other card glides to its new place while
//!      the new card is not drawn (opacity 0), already at its own place.
//!   2. **It fades in where it is**, once every other card is within
//!      `landed_dip` of its place: `fade_ms`, eased out, never sliding.
//!
//! A pane new to the window is one on show in this layout that the last
//! layout of the same tab did not have at all - not the window's first panes
//! (there is nothing to make room for), and not a tab joining behind another
//! (it has nowhere to fade in). Without a glide (Animation effects off) the
//! pane is simply there.
//!
//! The pure half: which panes are arriving, whether the room is made, and the
//! fade's curve. No OS imports, so the tests run in every app-runtime lane.
const std = @import("std");
const testing = std.testing;
const slide = @import("pane_stack_slide.zig");
const Id = @import("pane_stack_grid.zig").Id;
const PxRect = slide.Rect;

/// Mac `PaneStageView.arrivalFade` (0.32s).
pub const fade_ms: f64 = 320;

/// Mac `PaneStageView.arrivalLanded` (4pt): how near its place every other
/// card must be before a new pane fades in. By then the eye reads the room as
/// made, and nothing fades in under or over a card still moving.
pub const landed_dip: f64 = 4;

/// How many panes can be arriving at once: a split brings one, a drop or an
/// undone close a few. More than this simply appear.
pub const max_arrivals = 8;

/// Mac's ease-out (`1 - (1 - t)^3`): fast, then settling, so the pane reads
/// as arriving. `t` is the 0..1 fraction of `fade_ms`.
pub fn easeOut(t: f64) f64 {
    const c = std.math.clamp(t, 0, 1);
    const r = 1 - c;
    return 1 - r * r * r;
}

/// A new pane's opacity `elapsed_ms` into its fade: 0 before it starts, 1 once
/// it is over.
pub fn opacity(elapsed_ms: f64) f64 {
    if (elapsed_ms <= 0) return 0;
    return easeOut(elapsed_ms / fade_ms);
}

/// The landing distance in pixels at `scale` (DIP to px).
pub fn landedPx(scale: f64) f64 {
    return landed_dip * scale;
}

/// The panes arriving in a layout: on show in `after` and absent from
/// `before` altogether. Empty when `before` is empty (a window's first
/// layout), so the first panes of a window never fade in.
pub fn arrivals(before: []const slide.Placed, after: []const slide.Placed, out: *[max_arrivals]Id) []Id {
    var n: usize = 0;
    if (before.len == 0) return out[0..0];
    for (after) |a| {
        if (a.tucked) continue;
        const known = for (before) |b| {
            if (b.id == a.id) break true;
        } else false;
        if (known) continue;
        if (n == out.len) break;
        out[n] = a.id;
        n += 1;
    }
    return out[0..n];
}

fn contains(ids: []const Id, id: Id) bool {
    for (ids) |x| if (x == id) return true;
    return false;
}

/// Whether the room is made for `arriving`: every OTHER card the glide moves
/// is drawn within `landed_px` of its target on all four edges. A glide with
/// nothing else moving has made its room at once.
pub fn roomMade(s: *const slide.Slide, arriving: []const Id, landed_px: f64) bool {
    for (s.items()) |c| {
        if (contains(arriving, c.id)) continue;
        const to = slide.Edges.of(c.to);
        if (@abs(c.drawn.left - to.left) > landed_px) return false;
        if (@abs(c.drawn.top - to.top) > landed_px) return false;
        if (@abs(c.drawn.right - to.right) > landed_px) return false;
        if (@abs(c.drawn.bottom - to.bottom) > landed_px) return false;
    }
    return true;
}

/// What a window keeps of the panes arriving under its glide: each one waits
/// at opacity 0 (`began` null) until the room is made, then fades from the
/// moment it was (`began`, ms on the caller's clock). Over, it is dropped.
pub const Set = struct {
    ids: [max_arrivals]Id = undefined,
    began: [max_arrivals]?f64 = undefined,
    len: usize = 0,

    pub fn note(self: *Set, ids: []const Id) void {
        for (ids) |id| {
            if (self.find(id) != null) continue;
            if (self.len == max_arrivals) return;
            self.ids[self.len] = id;
            self.began[self.len] = null;
            self.len += 1;
        }
    }

    pub fn find(self: *const Set, id: Id) ?usize {
        for (self.ids[0..self.len], 0..) |x, i| if (x == id) return i;
        return null;
    }

    /// The ids still waiting for the room to be made.
    pub fn waiting(self: *const Set, out: *[max_arrivals]Id) []Id {
        var n: usize = 0;
        for (self.ids[0..self.len], self.began[0..self.len]) |id, b| {
            if (b != null) continue;
            out[n] = id;
            n += 1;
        }
        return out[0..n];
    }

    /// Start every waiting fade at `now_ms`; how many started.
    pub fn start(self: *Set, now_ms: f64) usize {
        var n: usize = 0;
        for (self.began[0..self.len]) |*b| if (b.* == null) {
            b.* = now_ms;
            n += 1;
        };
        return n;
    }

    /// `id`'s opacity at `now_ms`: 0 while it waits, the fade after; 1 for a
    /// pane that is not arriving.
    pub fn opacityOf(self: *const Set, id: Id, now_ms: f64) f64 {
        const i = self.find(id) orelse return 1;
        const b = self.began[i] orelse return 0;
        return opacity(now_ms - b);
    }

    /// Drop every fade that is over at `now_ms`.
    pub fn prune(self: *Set, now_ms: f64) void {
        var w: usize = 0;
        for (0..self.len) |i| {
            if (self.began[i]) |b| if (now_ms - b >= fade_ms) continue;
            self.ids[w] = self.ids[i];
            self.began[w] = self.began[i];
            w += 1;
        }
        self.len = w;
    }

    /// Nothing arriving: every pane drawn at full strength.
    pub fn clear(self: *Set) void {
        self.len = 0;
    }
};

fn placed(id: Id, l: i32, r: i32) slide.Placed {
    return .{ .id = id, .rect = .{ .left = l, .top = 0, .right = r, .bottom = 400 }, .tucked = false };
}

test "easeOut is Mac's cubic ease-out, clamped" {
    try testing.expectEqual(@as(f64, 0), easeOut(0));
    try testing.expectEqual(@as(f64, 1), easeOut(1));
    try testing.expectApproxEqAbs(@as(f64, 0.875), easeOut(0.5), 1e-12);
    try testing.expectEqual(@as(f64, 0), easeOut(-1));
    try testing.expectEqual(@as(f64, 1), easeOut(2));
    // Eased OUT: past half-way in the first half of the time.
    try testing.expect(easeOut(0.25) > 0.5);
}

test "opacity runs 0 to 1 over 0.32s" {
    try testing.expectEqual(@as(f64, 0), opacity(0));
    try testing.expectEqual(@as(f64, 0), opacity(-5));
    try testing.expectEqual(@as(f64, 1), opacity(fade_ms));
    try testing.expectEqual(@as(f64, 1), opacity(1000));
    try testing.expectApproxEqAbs(@as(f64, 0.875), opacity(160), 1e-12);
    var last: f64 = 0;
    var t: f64 = 10;
    while (t <= fade_ms) : (t += 10) {
        const o = opacity(t);
        try testing.expect(o > last);
        last = o;
    }
}

test "landedPx scales Mac's 4pt" {
    try testing.expectEqual(@as(f64, 4), landedPx(1));
    try testing.expectEqual(@as(f64, 6), landedPx(1.5));
}

test "arrivals: a split's new pane, never a window's first panes" {
    var buf: [max_arrivals]Id = undefined;
    const before = [_]slide.Placed{placed(1, 0, 800)};
    const after = [_]slide.Placed{ placed(2, 0, 400), placed(1, 400, 800) };
    const got = arrivals(&before, &after, &buf);
    try testing.expectEqual(@as(usize, 1), got.len);
    try testing.expectEqual(@as(Id, 2), got[0]);
    // A window's first layout: nothing to make room for.
    try testing.expectEqual(@as(usize, 0), arrivals(&.{}, &after, &buf).len);
    // The same panes: nothing arrives.
    try testing.expectEqual(@as(usize, 0), arrivals(&after, &after, &buf).len);
}

test "arrivals: a new pane tucked behind the run has nowhere to fade in" {
    var buf: [max_arrivals]Id = undefined;
    const before = [_]slide.Placed{placed(1, 0, 800)};
    var tucked = placed(2, 0, 40);
    tucked.tucked = true;
    const after = [_]slide.Placed{ tucked, placed(1, 40, 800) };
    try testing.expectEqual(@as(usize, 0), arrivals(&before, &after, &buf).len);
}

test "arrivals: more than fit are dropped, not overrun" {
    var buf: [max_arrivals]Id = undefined;
    const before = [_]slide.Placed{placed(100, 0, 10)};
    var after: [max_arrivals + 3]slide.Placed = undefined;
    for (&after, 0..) |*p, i| p.* = placed(@intCast(i + 1), 0, 10);
    try testing.expectEqual(@as(usize, max_arrivals), arrivals(&before, &after, &buf).len);
}

fn card(id: Id, drawn_left: f64, to_left: i32) slide.Card {
    const to: PxRect = .{ .left = to_left, .top = 0, .right = to_left + 400, .bottom = 400 };
    var d = slide.Edges.of(to);
    d.left = drawn_left;
    d.right = drawn_left + 400;
    return .{ .id = id, .from = to, .to = to, .drawn = d };
}

test "roomMade waits for every other card, ignoring the arriving one" {
    var s: slide.Slide = .{};
    s.cards[0] = card(1, 0, 400); // the neighbour, far from its place
    s.cards[1] = card(2, 300, 0); // the arriving pane, wherever it is
    s.len = 2;
    const arriving = [_]Id{2};
    try testing.expect(!roomMade(&s, &arriving, 4));
    s.cards[0] = card(1, 397, 400); // within 4px
    try testing.expect(roomMade(&s, &arriving, 4));
    s.cards[0] = card(1, 395, 400); // 5px out
    try testing.expect(!roomMade(&s, &arriving, 4));
    // Nothing else moving: the room is made at once.
    s.len = 0;
    try testing.expect(roomMade(&s, &arriving, 4));
}

test "Set: waits at 0, fades once started, then is dropped" {
    var set: Set = .{};
    set.note(&.{ 7, 7, 9 });
    try testing.expectEqual(@as(usize, 2), set.len);
    try testing.expectEqual(@as(f64, 0), set.opacityOf(7, 1000));
    try testing.expectEqual(@as(f64, 1), set.opacityOf(42, 1000));
    var buf: [max_arrivals]Id = undefined;
    try testing.expectEqual(@as(usize, 2), set.waiting(&buf).len);
    try testing.expectEqual(@as(usize, 2), set.start(1000));
    try testing.expectEqual(@as(usize, 0), set.start(1100));
    try testing.expectEqual(@as(usize, 0), set.waiting(&buf).len);
    try testing.expectApproxEqAbs(@as(f64, 0.875), set.opacityOf(7, 1160), 1e-12);
    set.prune(1200);
    try testing.expectEqual(@as(usize, 2), set.len);
    set.prune(1000 + fade_ms);
    try testing.expectEqual(@as(usize, 0), set.len);
    set.note(&.{3});
    set.clear();
    try testing.expectEqual(@as(f64, 1), set.opacityOf(3, 0));
}
