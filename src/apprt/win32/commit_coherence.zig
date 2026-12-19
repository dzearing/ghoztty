//! The commit-coherence oracle (T4074): does any DirectComposition commit
//! publish a composition-hosted viewer's page container and the visuals
//! riding its offset (the address band, the card mirror, the contents slide)
//! at DIFFERENT offsets?
//!
//! Every one of those visuals is written to the same pose by every writer -
//! the layout pass (`ViewerPane.placeCompPage`), the drag's preplace
//! (`preplaceCompAt`) and the drag's composition thread - so a commit that
//! carries them apart is a commit that landed between two writes of ONE
//! frame. The night-window film (2026-12-13, `divider-flicker.ps1 -Live`)
//! caught exactly that shape once a drag: the address bar a step ahead of
//! both its page and the divider bar for a single composed frame. Pixels can
//! only be read on the input desktop; this reads the writes instead, so an
//! off-desktop drag (`drag-stall.ps1`'s viewer arm) can say whether such a
//! commit happens and which committer made it.
//!
//! Off unless `GHOZTTY_COMMIT_COHERENCE=1`: every pose write and commit takes
//! a small lock while it is on.
const std = @import("std");

const log = std.log.scoped(.commit_coherence);

/// One page container and its riders, by visual address, plus the divider
/// gutters driving page edges (T4330).
pub const max_pairs = 24;
pub const max_entries = 2 * max_pairs;

/// The key the desk-drawn divider gutter is recorded under (T4330): with a
/// viewer on show the dragged gutter has no visual of its own
/// (`Window.placeDragGutter`), so the window's GDI paint draws it into the
/// desk surface, and that draw is its write. No visual lives at address 1.
pub const desk_gutter: usize = 1;

pub const Entry = struct {
    vis: usize,
    x: f32 = 0,
    y: f32 = 0,
    /// The far edges: the offset plus the clip's right/bottom, where the
    /// writer knew them (a page's), else the offset itself.
    ex: f32 = 0,
    ey: f32 = 0,
    written: bool = false,
    /// Who wrote it last, for the split line.
    by: []const u8 = "",
};

pub const Axis = enum { x, y };

/// How a pair is scored. `same`: the rider sits on the page's offset (the
/// address band, the card mirror, the contents slide). `edge`: the rider is
/// a divider gutter driving one of the page's edges along `axis` - the near
/// edge (`hi` false: the page lies past the gutter, its offset moves) or the
/// far one (`hi` true: the page lies before it, its width moves) - and sits
/// `delta` px from that edge in every coherent frame, because the layout
/// moves the gutter and the edge together (T4330).
pub const Kind = union(enum) {
    same,
    edge: struct { axis: Axis, hi: bool, delta: f32 },
};

pub const Pair = struct {
    page: usize,
    rider: usize,
    kind: Kind = .same,
};

pub const Split = struct {
    page: Entry,
    rider: Entry,
    /// A gutter pair (T4330) rather than a page rider.
    gutter: bool = false,
    /// A gutter pair's expected rider - edge gap, and which edge.
    delta: f32 = 0,
    hi: bool = false,
};

/// A desk paint's gutter, drawn into the GDI mirror but not yet into the
/// desk surface: it becomes a write when the upload that carries it draws.
pub const Staged = struct {
    vis: usize,
    x: f32,
    y: f32,
    /// The gutter in the desk surface's pixels, to tell whether an upload
    /// reached it.
    left: i32,
    top: i32,
    right: i32,
    bottom: i32,
    by: []const u8,

    /// Whether an upload of `rects` (null: the whole surface) draws over the
    /// gutter. `R` has `left`/`top`/`right`/`bottom`.
    pub fn reachedBy(self: Staged, comptime R: type, rects: ?[]const R) bool {
        const rs = rects orelse return true;
        for (rs) |r| {
            if (r.left < self.right and r.right > self.left and r.top < self.bottom and r.bottom > self.top) return true;
        }
        return false;
    }
};

/// The pure part: pairs, last-written poses, and the check a commit runs.
pub const Ledger = struct {
    pairs: [max_pairs]Pair = undefined,
    np: usize = 0,
    entries: [max_entries]Entry = undefined,
    ne: usize = 0,
    commits: u64 = 0,
    splits: u64 = 0,
    /// Of `splits`, those a gutter pair scored (T4330).
    gutter_splits: u64 = 0,

    fn find(self: *Ledger, vis: usize) ?*Entry {
        for (self.entries[0..self.ne]) |*e| if (e.vis == vis) return e;
        return null;
    }

    fn ensure(self: *Ledger, vis: usize) ?*Entry {
        if (self.find(vis)) |e| return e;
        if (self.ne == max_entries) return null;
        self.entries[self.ne] = .{ .vis = vis };
        self.ne += 1;
        return &self.entries[self.ne - 1];
    }

    /// `rider` rides `page`'s offset. Idempotent; a rider re-paired to a
    /// new page (a host rebuilt) replaces its old pair.
    pub fn pair(self: *Ledger, page: usize, rider: usize) void {
        for (self.pairs[0..self.np]) |*p| if (p.rider == rider and p.kind == .same) {
            p.page = page;
            _ = self.ensure(page);
            return;
        };
        if (self.np == max_pairs) return;
        if (self.ensure(page) == null or self.ensure(rider) == null) return;
        self.pairs[self.np] = .{ .page = page, .rider = rider };
        self.np += 1;
    }

    /// The divider gutter `gutter` drives `page`'s near (`hi` false) or far
    /// edge along `axis`, `delta` px from it (T4330). One gutter drives the
    /// pages on both sides, so the pair is keyed on both; a second call
    /// updates the delta (the layout's own, re-read on every drag move).
    pub fn pairEdge(self: *Ledger, page: usize, gutter: usize, axis: Axis, hi: bool, delta: f32) void {
        const kind: Kind = .{ .edge = .{ .axis = axis, .hi = hi, .delta = delta } };
        for (self.pairs[0..self.np]) |*p| if (p.page == page and p.rider == gutter and p.kind != .same) {
            p.kind = kind;
            return;
        };
        if (self.np == max_pairs) return;
        if (self.ensure(page) == null or self.ensure(gutter) == null) return;
        self.pairs[self.np] = .{ .page = page, .rider = gutter, .kind = kind };
        self.np += 1;
    }

    /// Drop every pair `vis` is in (a page or rider released: its address
    /// may be reused by an unrelated visual; a drag's gutter, at its end).
    pub fn forget(self: *Ledger, vis: usize) void {
        var i: usize = 0;
        while (i < self.np) {
            if (self.pairs[i].page == vis or self.pairs[i].rider == vis) {
                self.pairs[i] = self.pairs[self.np - 1];
                self.np -= 1;
            } else i += 1;
        }
        var j: usize = 0;
        while (j < self.ne) {
            if (!self.paired(self.entries[j].vis)) {
                self.entries[j] = self.entries[self.ne - 1];
                self.ne -= 1;
            } else j += 1;
        }
    }

    fn paired(self: *const Ledger, vis: usize) bool {
        for (self.pairs[0..self.np]) |p| if (p.page == vis or p.rider == vis) return true;
        return false;
    }

    /// A pose write; ignored for a visual in no pair. `ex`/`ey`: the far
    /// edges (offset plus clip), or the offset where there is no clip.
    pub fn wrote(self: *Ledger, vis: usize, x: f32, y: f32, ex: f32, ey: f32, by: []const u8) void {
        const e = self.find(vis) orelse return;
        e.* = .{ .vis = vis, .x = x, .y = y, .ex = ex, .ey = ey, .written = true, .by = by };
    }

    fn apart(p: Pair, a: *const Entry, b: *const Entry) bool {
        return switch (p.kind) {
            .same => @abs(a.x - b.x) > 0.5 or @abs(a.y - b.y) > 0.5,
            .edge => |k| blk: {
                const page_edge = switch (k.axis) {
                    .x => if (k.hi) a.ex else a.x,
                    .y => if (k.hi) a.ey else a.y,
                };
                const at = switch (k.axis) {
                    .x => b.x,
                    .y => b.y,
                };
                break :blk @abs(at - page_edge - k.delta) > 0.5;
            },
        };
    }

    /// A commit went up: the first pair it carried apart, if any.
    pub fn committed(self: *Ledger) ?Split {
        self.commits +%= 1;
        var first: ?Split = null;
        for (self.pairs[0..self.np]) |p| {
            const a = self.find(p.page) orelse continue;
            const b = self.find(p.rider) orelse continue;
            if (!a.written or !b.written) continue;
            if (!apart(p, a, b)) continue;
            self.splits +%= 1;
            const gutter = p.kind != .same;
            if (gutter) self.gutter_splits +%= 1;
            if (first == null) first = .{
                .page = a.*,
                .rider = b.*,
                .gutter = gutter,
                .delta = switch (p.kind) {
                    .same => 0,
                    .edge => |k| k.delta,
                },
                .hi = switch (p.kind) {
                    .same => false,
                    .edge => |k| k.hi,
                },
            };
        }
        return first;
    }
};

var ledger: Ledger = .{};
var staged: ?Staged = null;
var mu: std.Thread.Mutex = .{};

pub fn enabled() bool {
    const S = struct {
        var v: ?bool = null;
    };
    if (S.v) |v| return v;
    const raw = std.process.getEnvVarOwned(std.heap.page_allocator, "GHOZTTY_COMMIT_COHERENCE") catch {
        S.v = false;
        return false;
    };
    defer std.heap.page_allocator.free(raw);
    const v = std.mem.eql(u8, raw, "1");
    S.v = v;
    if (v) log.info("commit coherence oracle on (T4074)", .{});
    return v;
}

pub fn pair(page: usize, rider: usize) void {
    if (!enabled()) return;
    mu.lock();
    defer mu.unlock();
    ledger.pair(page, rider);
}

/// See `Ledger.pairEdge` (T4330).
pub fn pairEdge(page: usize, gutter: usize, axis: Axis, hi: bool, delta: f32) void {
    if (!enabled()) return;
    mu.lock();
    defer mu.unlock();
    ledger.pairEdge(page, gutter, axis, hi, delta);
}

pub fn forget(vis: usize) void {
    if (!enabled()) return;
    mu.lock();
    defer mu.unlock();
    ledger.forget(vis);
    if (staged) |s| if (s.vis == vis) {
        staged = null;
    };
}

/// A pose write with no clip (a rider's offset).
pub fn wrote(vis: usize, x: f32, y: f32, by: []const u8) void {
    wroteClipped(vis, x, y, x, y, by);
}

/// A pose write whose far edges are `ex`/`ey` (offset plus clip).
pub fn wroteClipped(vis: usize, x: f32, y: f32, ex: f32, ey: f32, by: []const u8) void {
    if (!enabled()) return;
    mu.lock();
    defer mu.unlock();
    ledger.wrote(vis, x, y, ex, ey, by);
}

/// A GDI paint drew the dragged gutter, leading edge at client `x`,`y`,
/// into the desk's mirror (T4330); it becomes a write when an upload that
/// reaches `desk` (the gutter in the desk surface's own pixels) carries it.
pub fn stageDesk(x: i32, y: i32, desk: struct { left: i32, top: i32, right: i32, bottom: i32 }) void {
    if (!enabled()) return;
    mu.lock();
    defer mu.unlock();
    staged = .{
        .vis = desk_gutter,
        .x = @floatFromInt(x),
        .y = @floatFromInt(y),
        .left = desk.left,
        .top = desk.top,
        .right = desk.right,
        .bottom = desk.bottom,
        .by = "desk",
    };
}

/// The desk surface just drew `rects` (null: all of it), uncommitted: a
/// staged gutter it reached is written now, so the commit that follows is
/// scored with it where the screen will show it (T4330).
pub fn landDesk(comptime R: type, rects: ?[]const R) void {
    if (!enabled()) return;
    mu.lock();
    defer mu.unlock();
    const s = staged orelse return;
    if (!s.reachedBy(R, rects)) return;
    staged = null;
    ledger.wrote(s.vis, s.x, s.y, s.x, s.y, s.by);
}

/// A device commit succeeded, made by `who`.
pub fn committed(who: []const u8) void {
    if (!enabled()) return;
    mu.lock();
    defer mu.unlock();
    const s = ledger.committed() orelse return;
    if (ledger.splits > 40) return;
    log.warn("commit coherence split by={s} kind={s} page={d:.0},{d:.0} far={d:.0},{d:.0} (last write {s}) rider={d:.0},{d:.0} (last write {s}) delta={d:.0} edge={s} splits={d} gutter_splits={d} commits={d}", .{
        who,       if (s.gutter) "gutter" else "rider", s.page.x,   s.page.y,                     s.page.ex,     s.page.ey,            s.page.by,
        s.rider.x, s.rider.y,                           s.rider.by, s.delta, if (s.hi) "far" else "near", ledger.splits, ledger.gutter_splits, ledger.commits,
    });
}

/// The edge pair a divider gutter whose leading edge sits at `g_at` makes with
/// a pane spanning `near`..`far` along the drag's axis (T4420): its near edge
/// when the gutter drives that one (`lo`: the pane lies past the gutter), else
/// its far one (`hi`). Null when the gutter drives neither.
pub fn gutterEdgePair(lo: bool, hi: bool, near: f32, far: f32, g_at: f32) ?struct { hi: bool, delta: f32 } {
    if (lo) return .{ .hi = false, .delta = g_at - near };
    if (hi) return .{ .hi = true, .delta = g_at - far };
    return null;
}

/// The totals so far, for the drag's summary line.
pub fn totals() struct { commits: u64, splits: u64, gutter_splits: u64, gutter_pairs: usize } {
    mu.lock();
    defer mu.unlock();
    var gp: usize = 0;
    for (ledger.pairs[0..ledger.np]) |p| if (p.kind != .same) {
        gp += 1;
    };
    return .{ .commits = ledger.commits, .splits = ledger.splits, .gutter_splits = ledger.gutter_splits, .gutter_pairs = gp };
}

test "T4074: a commit with a page and its rider at one pose is coherent" {
    var l: Ledger = .{};
    l.pair(1, 2);
    l.wrote(1, 100, 30, 100, 30, "pane");
    l.wrote(2, 100, 30, 100, 30, "band");
    try std.testing.expect(l.committed() == null);
    try std.testing.expectEqual(@as(u64, 0), l.splits);
}

test "T4074: a commit between the rider's write and the page's is a split" {
    var l: Ledger = .{};
    l.pair(1, 2);
    l.wrote(1, 100, 30, 100, 30, "pane");
    l.wrote(2, 100, 30, 100, 30, "band");
    _ = l.committed();
    // The rider moves first; a commit lands before the page follows.
    l.wrote(2, 93, 30, 93, 30, "pose");
    const s = l.committed() orelse return error.TestExpectedSplit;
    try std.testing.expectEqual(@as(f32, 100), s.page.x);
    try std.testing.expectEqual(@as(f32, 93), s.rider.x);
    try std.testing.expectEqualStrings("pose", s.rider.by);
    l.wrote(1, 93, 30, 93, 30, "pane");
    try std.testing.expect(l.committed() == null);
    try std.testing.expectEqual(@as(u64, 1), l.splits);
    try std.testing.expectEqual(@as(u64, 3), l.commits);
}

test "T4074: unpaired visuals and forgotten pairs are never scored" {
    var l: Ledger = .{};
    l.wrote(7, 1, 1, 1, 1, "pose");
    l.pair(1, 2);
    l.wrote(1, 0, 0, 0, 0, "pane");
    l.wrote(2, 5, 0, 5, 0, "band");
    l.forget(1);
    try std.testing.expect(l.committed() == null);
    try std.testing.expectEqual(@as(usize, 0), l.np);
    try std.testing.expectEqual(@as(usize, 0), l.ne);
}

test "T4074: a rider re-paired to a new page leaves the old pair" {
    var l: Ledger = .{};
    l.pair(1, 2);
    l.pair(3, 2);
    try std.testing.expectEqual(@as(usize, 1), l.np);
    l.wrote(3, 4, 4, 4, 4, "pane");
    l.wrote(2, 4, 4, 4, 4, "band");
    l.wrote(1, 9, 9, 9, 9, "pane");
    try std.testing.expect(l.committed() == null);
}

test "T4330: a gutter at its layout delta from the page's near edge is coherent, a step apart is a split" {
    var l: Ledger = .{};
    // A page past a vertical divider: its offset is the edge the gutter drives.
    l.pairEdge(10, desk_gutter, .x, false, -6);
    l.wrote(10, 506, 40, 900, 700, "pane");
    l.wrote(desk_gutter, 500, 40, 500, 40, "desk");
    try std.testing.expect(l.committed() == null);
    // The page moves a step and the desk has not drawn the gutter yet.
    l.wrote(10, 513, 40, 900, 700, "pose");
    const s = l.committed() orelse return error.TestExpectedSplit;
    try std.testing.expect(s.gutter);
    try std.testing.expectEqualStrings("desk", s.rider.by);
    try std.testing.expectEqual(@as(u64, 1), l.gutter_splits);
    l.wrote(desk_gutter, 507, 40, 507, 40, "desk");
    try std.testing.expect(l.committed() == null);
}

test "T4330: a gutter driving the page's far edge scores the clip, not the offset" {
    var l: Ledger = .{};
    // A page before the divider: its offset never moves, its width does.
    l.pairEdge(10, desk_gutter, .x, true, 0);
    l.wrote(10, 0, 40, 500, 700, "pane");
    l.wrote(desk_gutter, 500, 40, 500, 40, "desk");
    try std.testing.expect(l.committed() == null);
    l.wrote(desk_gutter, 507, 40, 507, 40, "desk");
    try std.testing.expect(l.committed() != null);
    l.wrote(10, 0, 40, 507, 700, "pose");
    try std.testing.expect(l.committed() == null);
    // Along y the same pair would read the bottom edge.
    var m: Ledger = .{};
    m.pairEdge(10, desk_gutter, .y, true, 2);
    m.wrote(10, 0, 0, 300, 400, "pane");
    m.wrote(desk_gutter, 0, 402, 0, 402, "desk");
    try std.testing.expect(m.committed() == null);
}

test "T4330: one gutter pairs with the pages on both sides, and a re-pair only moves the delta" {
    var l: Ledger = .{};
    l.pairEdge(10, desk_gutter, .x, true, 0);
    l.pairEdge(20, desk_gutter, .x, false, -6);
    l.pairEdge(20, desk_gutter, .x, false, -6);
    try std.testing.expectEqual(@as(usize, 2), l.np);
    // A page rider pair on the same page is its own pair, not replaced.
    l.pair(20, 30);
    try std.testing.expectEqual(@as(usize, 3), l.np);
    l.pairEdge(20, desk_gutter, .x, false, -8);
    try std.testing.expectEqual(@as(usize, 3), l.np);
    l.wrote(10, 0, 0, 500, 700, "pane");
    l.wrote(20, 508, 0, 900, 700, "pane");
    l.wrote(30, 508, 0, 508, 0, "band");
    l.wrote(desk_gutter, 500, 0, 500, 0, "desk");
    try std.testing.expect(l.committed() == null);
    // The drag ends: forgetting the gutter leaves the page and its rider.
    l.forget(desk_gutter);
    try std.testing.expectEqual(@as(usize, 1), l.np);
}

test "T4420: a pane a gutter-width off the gutter visual it borders is a split, named by its writer" {
    // The 2026-12-18 film: the gutter visual's leading edge at 938, the pane
    // past it laid out 10 px further on. Its near edge is the pair.
    const e = gutterEdgePair(true, false, 948, 1480, 938) orelse return error.TestExpectedPair;
    try std.testing.expect(!e.hi);
    try std.testing.expectEqual(@as(f32, -10), e.delta);
    // A pane before it pairs on its far edge; one that touches neither, never.
    const f = gutterEdgePair(false, true, 330, 930, 938) orelse return error.TestExpectedPair;
    try std.testing.expect(f.hi);
    try std.testing.expectEqual(@as(f32, 8), f.delta);
    try std.testing.expect(gutterEdgePair(false, false, 0, 10, 938) == null);
    var l: Ledger = .{};
    const gutter_vis: usize = 0x40;
    l.pairEdge(10, gutter_vis, .x, e.hi, e.delta);
    l.wrote(10, 948, 80, 1480, 500, "pane");
    l.wrote(gutter_vis, 938, 40, 938, 40, "gutter");
    try std.testing.expect(l.committed() == null);
    // The frame the film caught: the pane's offset written onto the gutter.
    l.wrote(10, 938, 80, 1480, 500, "pane");
    const s = l.committed() orelse return error.TestExpectedSplit;
    try std.testing.expect(s.gutter);
    try std.testing.expectEqualStrings("pane", s.page.by);
    try std.testing.expectEqualStrings("gutter", s.rider.by);
    // The thread sliding both by one step keeps them together.
    l.wrote(10, 955, 80, 1480, 500, "pose");
    l.wrote(gutter_vis, 945, 40, 945, 40, "pose");
    try std.testing.expect(l.committed() == null);
}

test "T4330: a gutter is never scored before the desk has drawn it" {
    var l: Ledger = .{};
    l.pairEdge(10, desk_gutter, .x, false, -6);
    l.wrote(10, 513, 0, 900, 700, "pane");
    try std.testing.expect(l.committed() == null);
    try std.testing.expectEqual(@as(u64, 0), l.splits);
}

test "T4330: a staged desk gutter lands only from an upload that reaches it" {
    const R = struct { left: i32, top: i32, right: i32, bottom: i32 };
    const s: Staged = .{ .vis = desk_gutter, .x = 500, .y = 40, .left = 500, .top = 40, .right = 506, .bottom = 700, .by = "desk" };
    try std.testing.expect(s.reachedBy(R, null));
    try std.testing.expect(s.reachedBy(R, &.{.{ .left = 0, .top = 0, .right = 501, .bottom = 50 }}));
    try std.testing.expect(!s.reachedBy(R, &.{ .{ .left = 0, .top = 0, .right = 500, .bottom = 700 }, .{ .left = 506, .top = 0, .right = 900, .bottom = 700 } }));
    try std.testing.expect(!s.reachedBy(R, &.{}));
}
