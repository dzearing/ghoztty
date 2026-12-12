//! The win32 window's side of the stacked-panes layout (T2107, the first slice
//! of T2101): turns a tab's `SplitTree(PaneView)` into the flat node array
//! `pane_stack_layout.compute` reads, and its DIP answer back into the pixel
//! rects the window places, paints and hit-tests.
//!
//! Two jobs, both pure so the tests need no window:
//!
//! - **Nodes, index for index.** `nodes[i]` describes `tree.nodes[i]`, so a
//!   `Divider.node` or `Result.displayed_ratio[i]` names a split of the real
//!   tree - the one a divider drag writes its ratio into. The stash is applied
//!   the way the per-split walk it replaced did (T1827): a split with a side that
//!   holds no visible pane COLLAPSES into its visible side, by pointing its
//!   parent straight at that side's node. The collapsed split keeps its
//!   direction and ratio in the real tree for the pane that comes back, and the
//!   engine never sees a slot for a pane that is not on screen.
//! - **DIPs to pixels.** The engine lays the grid out from (0, 0) in DIPs; a
//!   rect comes back as the grid's pixel origin plus each EDGE scaled and
//!   rounded, never a rounded size added to a rounded origin, so two panes that
//!   share an edge in DIPs share it in pixels and the grid still ends exactly
//!   on its own right and bottom edge.
//!
//! The pane's id is `@intFromPtr(view)` unless the caller says otherwise:
//! stable for the view's lifetime, which is the lifetime of everything
//! `PaneStackState` remembers about it.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const layout = @import("pane_stack_layout.zig");
const pane_stash = @import("pane_stash.zig");
const pane_tabs = @import("pane_tabs.zig");
const split_ratio_shadow = @import("split_ratio_shadow.zig");

pub const Id = layout.Id;
pub const Node = layout.Node;

/// A pixel rectangle, edges inclusive-exclusive like a win32 `RECT` (same
/// field names, so the window converts with a struct literal).
pub const PxRect = struct {
    left: i32 = 0,
    top: i32 = 0,
    right: i32 = 0,
    bottom: i32 = 0,

    pub fn width(r: PxRect) i32 {
        return r.right - r.left;
    }
    pub fn height(r: PxRect) i32 {
        return r.bottom - r.top;
    }
    pub fn contains(r: PxRect, x: i32, y: i32) bool {
        return x >= r.left and x < r.right and y >= r.top and y < r.bottom;
    }
};

/// The engine's input for one tree.
pub const Built = struct {
    /// One entry per `tree.nodes` entry. Entries the visible tree does not
    /// reach (a wholly stashed subtree, a collapsed split) are placeholders.
    nodes: []Node,
    /// The node the visible tree starts at, or null when every pane is stashed.
    root: ?u32,

    pub fn deinit(self: *Built, gpa: Allocator) void {
        gpa.free(self.nodes);
        self.* = undefined;
    }
};

/// The default pane id: the view's address.
pub fn viewId(view: anytype) Id {
    return @intFromPtr(view);
}

/// Build the engine's nodes from `tree` (a `SplitTree(View)` or anything with
/// its `nodes` shape). `idOf(view) Id` names each leaf.
pub fn build(gpa: Allocator, tree: anytype, comptime idOf: anytype) Allocator.Error!Built {
    return buildWith(gpa, tree, idOf, .visible);
}

/// Which panes get a slot: the ones on screen, or every leaf as if nothing
/// were stashed - the slot a stashed pane is kept sized to (T1827,
/// `Window.placeStashed`).
pub const Panes = enum { visible, all };

pub fn buildWith(gpa: Allocator, tree: anytype, comptime idOf: anytype, comptime panes: Panes) Allocator.Error!Built {
    const nodes = try gpa.alloc(Node, tree.nodes.len);
    errdefer gpa.free(nodes);
    @memset(nodes, .{ .leaf = 0 });
    const root: ?u32 = if (tree.nodes.len == 0) null else resolve(tree, 0, nodes, idOf, panes);
    return .{ .nodes = nodes, .root = root };
}

/// Fill `nodes` for the subtree at `i` and return the node that stands for it
/// in the laid-out tree (itself, its visible side, or null).
fn resolve(tree: anytype, i: usize, nodes: []Node, comptime idOf: anytype, comptime panes: Panes) ?u32 {
    if (i >= tree.nodes.len) return null;
    switch (tree.nodes[i]) {
        .leaf => |view| {
            // On screen: neither stashed nor a tab behind another (T4303).
            // The full layout a stashed pane is sized to still gives a tab
            // group ONE slot, its place, never one per member.
            if (panes == .visible and pane_stash.isHidden(view)) return null;
            if (panes == .all and pane_tabs.isInactive(view)) return null;
            nodes[i] = .{ .leaf = idOf(view) };
            return @intCast(i);
        },
        .split => |s| {
            const lo = resolve(tree, s.left.idx(), nodes, idOf, panes);
            const hi = resolve(tree, s.right.idx(), nodes, idOf, panes);
            if (lo == null) return hi;
            if (hi == null) return lo;
            nodes[i] = .{ .split = .{
                .direction = if (s.layout == .horizontal) .horizontal else .vertical,
                .ratio = @floatCast(s.ratio),
                .left = lo.?,
                .right = hi.?,
            } };
            return @intCast(i);
        },
    }
}

/// Lay the exact ratios `shadow` holds for `tree` over the f16 ones `build`
/// read (T2485 D19, `split_ratio_shadow`): a pane beyond a dragged gutter keeps
/// its pixels instead of shaking by one with the f16's rounding.
pub fn applyShadow(built: *Built, tree: anytype, shadow: *const split_ratio_shadow.Shadow) void {
    if (shadow.len == 0) return;
    for (built.nodes, 0..) |*n, i| {
        if (n.* != .split or i >= tree.nodes.len) continue;
        switch (tree.nodes[i]) {
            .split => |s| if (shadow.exact(tree.nodes.ptr, @intCast(i), s.ratio)) |r| {
                n.split.ratio = r;
            },
            else => {},
        }
    }
}

/// Every row of `tree`'s panes on screen, outermost first (`layout.rows`):
/// what the stack state keys a collapse by, and diffs to carry one over a
/// tree change (T2083). Appended to `out`, allocated in `a` (an arena).
pub fn appendRows(a: Allocator, out: *std.ArrayListUnmanaged([]const []const Id), tree: anytype, comptime idOf: anytype) Allocator.Error!void {
    const built = try buildWith(a, tree, idOf, .visible);
    const root = built.root orelse return;
    try out.appendSlice(a, try layout.rows(a, built.nodes, root));
}

/// The engine's metrics for a style: the elevated style's gap in DIPs, or null
/// for the flat style's gutter (`Metrics.flat_gap`), and the configured pane
/// minimum (`.{}` is the default 225 x 125).
pub fn metrics(gap_dip: ?f64, minimum: layout.Metrics.Minimum) layout.Metrics {
    return layout.Metrics.forStyle(gap_dip, minimum);
}

/// One pane's place, in pixels.
pub const Placement = struct {
    /// The full card. A tucked card keeps its full size; most of it lies under
    /// the cards in front of it.
    rect: PxRect,
    is_tucked: bool,
    /// Drawn as its strip alone.
    is_sliver: bool,
    /// The strip that shows of a tucked card: where a click brings it forward.
    tab: ?PxRect,
    tab_axis: ?layout.Direction,
    /// Where the card may draw when it hangs off its stack's far end.
    clip: ?PxRect,
    /// A strip: whether it lies before its stack's run (`Leaf.strip_leads`).
    strip_leads: ?bool = null,
    /// How far, in pixels, the strip's `tab` reaches under the strip in front
    /// of it, toward the run (`Leaf.strip_tuck`).
    strip_tuck: i32 = 0,
};

/// A tree laid out in a pixel rect: the engine's result plus what turns its
/// DIPs into pixels. `deinit` frees it.
pub const Grid = struct {
    result: layout.Result,
    origin_x: i32,
    origin_y: i32,
    scale: f64,
    /// A copy lent by the window's paint memo (T2994, `paint_memo.zig`):
    /// the memo frees the one it built, so `deinit` on a lent copy is a
    /// no-op and every reader keeps its usual `defer grid.deinit()`.
    lent: bool = false,

    pub fn deinit(self: *Grid) void {
        if (self.lent) return;
        self.result.deinit();
        self.* = undefined;
    }

    /// A DIP rect (grid-local) in window pixels.
    pub fn px(self: *const Grid, r: layout.Rect) PxRect {
        return .{
            .left = self.edge(self.origin_x, r.x),
            .top = self.edge(self.origin_y, r.y),
            .right = self.edge(self.origin_x, r.x + r.w),
            .bottom = self.edge(self.origin_y, r.y + r.h),
        };
    }

    fn edge(self: *const Grid, origin: i32, dip: f64) i32 {
        // `unbounded` clip edges stay far away rather than overflowing.
        const v = std.math.clamp(@round(dip * self.scale), -1e9, 1e9);
        return origin + @as(i32, @intFromFloat(v));
    }

    pub fn placement(self: *const Grid, id: Id) ?Placement {
        const l = self.result.leaf(id) orelse return null;
        return .{
            .rect = self.px(l.frame),
            .is_tucked = l.is_tucked,
            .is_sliver = l.is_sliver,
            .tab = if (l.tab) |t| self.px(t) else null,
            .tab_axis = l.tab_axis,
            .clip = if (l.clip) |c| self.px(c) else null,
            .strip_leads = l.strip_leads,
            .strip_tuck = @intFromFloat(@round(l.strip_tuck * self.scale)),
        };
    }

    /// The gutter of divider `i`, where it takes the mouse.
    pub fn dividerGutter(self: *const Grid, i: usize) PxRect {
        return self.px(self.result.dividers.items[i].gutter);
    }

    /// The divider whose gutter holds the point, if any.
    pub fn dividerAt(self: *const Grid, x: i32, y: i32) ?usize {
        for (0..self.result.dividers.items.len) |i| {
            if (self.dividerGutter(i).contains(x, y)) return i;
        }
        return null;
    }

    /// The gutter of stack grip `i`, where it takes the mouse.
    pub fn stackHandleGutter(self: *const Grid, i: usize) PxRect {
        return self.px(self.result.stack_handles.items[i].gutter);
    }

    /// The stack grip whose gutter holds the point, if any (T2125: a grip,
    /// like a divider, answers in its gutter and nowhere else).
    pub fn stackHandleAt(self: *const Grid, x: i32, y: i32) ?usize {
        for (0..self.result.stack_handles.items.len) |i| {
            if (self.stackHandleGutter(i).contains(x, y)) return i;
        }
        return null;
    }

    /// The tucked pane whose strip holds the point, if any: the highest in
    /// paint order wins where strips overlap, which is the one drawn on top.
    pub fn stripAt(self: *const Grid, x: i32, y: i32) ?Id {
        var best: ?Id = null;
        var best_elev: []const i64 = &.{};
        var it = self.result.leaves.iterator();
        while (it.next()) |e| {
            const t = e.value_ptr.tab orelse continue;
            if (!self.px(t).contains(x, y)) continue;
            const elev = e.value_ptr.elevation;
            if (best == null or std.mem.order(i64, elev, best_elev) == .gt) {
                best = e.key_ptr.*;
                best_elev = elev;
            }
        }
        return best;
    }
};

/// Lay `tree` out in the pixel rect `rect` at `scale` (pixels per DIP).
pub fn compute(
    gpa: Allocator,
    tree: anytype,
    comptime idOf: anytype,
    rect: PxRect,
    scale: f32,
    m: layout.Metrics,
    provider: layout.Provider,
) Allocator.Error!Grid {
    var built = try build(gpa, tree, idOf);
    defer built.deinit(gpa);
    return computeBuilt(gpa, built, rect, scale, m, provider);
}

/// `compute` over nodes the caller already built.
pub fn computeBuilt(
    gpa: Allocator,
    built: Built,
    rect: PxRect,
    scale: f32,
    m: layout.Metrics,
    provider: layout.Provider,
) Allocator.Error!Grid {
    const s: f64 = if (scale > 0) scale else 1;
    // Laid out in pixels, not DIPs (`Metrics.scaled`): the engine snaps every
    // edge to a whole unit, and only a whole pixel keeps a gap the same width
    // wherever it falls.
    const px_rect: layout.Rect = .{
        .w = @floatFromInt(@max(rect.width(), 0)),
        .h = @floatFromInt(@max(rect.height(), 0)),
    };
    // A wholly stashed tree lays nothing out; `compute` treats an
    // out-of-range root as empty.
    const root: u32 = built.root orelse @intCast(built.nodes.len);
    return .{
        .result = try layout.compute(gpa, built.nodes, root, px_rect, m.scaled(s), provider),
        .origin_x = rect.left,
        .origin_y = rect.top,
        .scale = 1,
    };
}

// ---------------------------------------------------------------------------
// Tests: a fake tree with SplitTree's shape (nodes, `.leaf` views carrying
// `stash_seq`, `.split` with `layout`, an f16 `ratio` and handles with `idx()`).

const FakeView = struct { id: Id, stash_seq: u64 = 0 };

const FakeHandle = enum(u16) {
    _,
    fn idx(self: FakeHandle) usize {
        return @intFromEnum(self);
    }
};

const FakeNode = union(enum) {
    leaf: *FakeView,
    split: struct {
        layout: enum { horizontal, vertical },
        ratio: f16,
        left: FakeHandle,
        right: FakeHandle,
    },
};

const FakeTree = struct { nodes: []const FakeNode };

fn h(i: u16) FakeHandle {
    return @enumFromInt(i);
}

fn fakeId(view: *FakeView) Id {
    return view.id;
}

/// `a | (b | (c | d))`, the shape a row of four built by successive splits has.
fn rowOfFour(v: *[4]FakeView) [7]FakeNode {
    return .{
        .{ .split = .{ .layout = .horizontal, .ratio = 0.25, .left = h(1), .right = h(2) } },
        .{ .leaf = &v[0] },
        .{ .split = .{ .layout = .horizontal, .ratio = 1.0 / 3.0, .left = h(3), .right = h(4) } },
        .{ .leaf = &v[1] },
        .{ .split = .{ .layout = .horizontal, .ratio = 0.5, .left = h(5), .right = h(6) } },
        .{ .leaf = &v[2] },
        .{ .leaf = &v[3] },
    };
}

test "pane_stack_grid: nodes map index for index" {
    var v = [_]FakeView{ .{ .id = 1 }, .{ .id = 2 }, .{ .id = 3 }, .{ .id = 4 } };
    const n = rowOfFour(&v);
    var b = try build(testing.allocator, FakeTree{ .nodes = &n }, fakeId);
    defer b.deinit(testing.allocator);
    try testing.expectEqual(@as(?u32, 0), b.root);
    try testing.expectEqual(@as(usize, 7), b.nodes.len);
    try testing.expectEqual(@as(Id, 3), b.nodes[5].leaf);
    const s = b.nodes[2].split;
    try testing.expectEqual(layout.Direction.horizontal, s.direction);
    try testing.expectEqual(@as(u32, 3), s.left);
    try testing.expectEqual(@as(u32, 4), s.right);
    try testing.expectApproxEqAbs(@as(f64, 1.0 / 3.0), s.ratio, 1e-3);
}

test "pane_stack_grid: a split with a stashed side collapses into its visible side" {
    var v = [_]FakeView{ .{ .id = 1 }, .{ .id = 2, .stash_seq = 7 }, .{ .id = 3 }, .{ .id = 4 } };
    const n = rowOfFour(&v);
    var b = try build(testing.allocator, FakeTree{ .nodes = &n }, fakeId);
    defer b.deinit(testing.allocator);
    // Split 2 held the stashed pane 2 and split 4: its parent points at 4.
    try testing.expectEqual(@as(u32, 4), b.nodes[0].split.right);
    try testing.expectEqual(@as(u32, 1), b.nodes[0].split.left);
}

test "pane_stack_grid: the full build keeps a stashed pane's slot" {
    var v = [_]FakeView{ .{ .id = 1 }, .{ .id = 2, .stash_seq = 7 }, .{ .id = 3 }, .{ .id = 4 } };
    const n = rowOfFour(&v);
    var b = try buildWith(testing.allocator, FakeTree{ .nodes = &n }, fakeId, .all);
    defer b.deinit(testing.allocator);
    try testing.expectEqual(@as(u32, 2), b.nodes[0].split.right);
    try testing.expectEqual(@as(Id, 2), b.nodes[3].leaf);
}

/// A row of six with its first gutter dragged a fraction of a pixel at a time
/// and panes 3-6 kept at `rest` px each: how many left edges pane 5 took
/// (T2485 D19). `shadowed` lays the exact ratios over the f16 ones, the way
/// the window does.
fn paneFiveEdges(rest: f64, shadowed: bool) !usize {
    var v: [6]FakeView = undefined;
    for (&v, 0..) |*x, i| x.* = .{ .id = i + 1 };
    // a | (b | (c | (d | (e | f)))), what six successive splits build.
    var n = [11]FakeNode{
        .{ .split = .{ .layout = .horizontal, .ratio = 0, .left = h(1), .right = h(2) } },
        .{ .leaf = &v[0] },
        .{ .split = .{ .layout = .horizontal, .ratio = 0, .left = h(3), .right = h(4) } },
        .{ .leaf = &v[1] },
        .{ .split = .{ .layout = .horizontal, .ratio = 0, .left = h(5), .right = h(6) } },
        .{ .leaf = &v[2] },
        .{ .split = .{ .layout = .horizontal, .ratio = 0, .left = h(7), .right = h(8) } },
        .{ .leaf = &v[3] },
        .{ .split = .{ .layout = .horizontal, .ratio = 0, .left = h(9), .right = h(10) } },
        .{ .leaf = &v[4] },
        .{ .leaf = &v[5] },
    };
    const split_nodes = [_]usize{ 0, 2, 4, 6, 8 };
    // The drag trades between panes 1 and 2.
    const pair: f64 = 600.3;
    var edges: [256]i32 = undefined;
    var distinct: usize = 0;
    var w1: f64 = 250;
    while (w1 < 330) : (w1 += 0.7) {
        const sizes = [6]f64{ w1, pair - w1, rest, rest, rest, rest };
        var shadow: split_ratio_shadow.Shadow = .{};
        for (split_nodes, 0..) |node, k| {
            var tail: f64 = 0;
            for (sizes[k..]) |s| tail += s;
            const r = sizes[k] / tail;
            n[node].split.ratio = @floatCast(r);
            shadow.note(@ptrCast(&n), @intCast(node), r);
        }
        const tree = FakeTree{ .nodes = &n };
        var b = try build(testing.allocator, tree, fakeId);
        defer b.deinit(testing.allocator);
        if (shadowed) applyShadow(&b, tree, &shadow);
        var g = try computeBuilt(testing.allocator, b, .{ .right = 1982, .bottom = 900 }, 1, metrics(null, .{}), .{});
        defer g.deinit();
        const x = g.placement(5).?.rect.left;
        if (std.mem.indexOfScalar(i32, edges[0..distinct], x) == null) {
            edges[distinct] = x;
            distinct += 1;
        }
    }
    return distinct;
}

test "pane_stack_grid: a pane beyond the dragged gutter keeps its pixels (T2485 D19)" {
    // Swept over pane widths, so some put pane 5's edge near a half pixel.
    var shook: usize = 0;
    var rest: f64 = 300;
    while (rest < 306) : (rest += 0.13) {
        if (try paneFiveEdges(rest, false) > 1) shook += 1;
        try testing.expectEqual(@as(usize, 1), try paneFiveEdges(rest, true));
    }
    // The negative control: on the f16 ratios alone pane 5 shakes.
    try testing.expect(shook > 0);
}

test "pane_stack_grid: a tree's rows are its panes on screen, chain by chain" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var v = [_]FakeView{ .{ .id = 1 }, .{ .id = 2, .stash_seq = 7 }, .{ .id = 3 }, .{ .id = 4 } };
    const n = rowOfFour(&v);
    var out: std.ArrayListUnmanaged([]const []const Id) = .empty;
    try appendRows(a, &out, FakeTree{ .nodes = &n }, fakeId);
    // a | (b | (c | d)) is one row of four; b stashed leaves a c d.
    try testing.expectEqual(@as(usize, 1), out.items.len);
    try testing.expectEqual(@as(usize, 3), out.items[0].len);
    try testing.expectEqualSlices(Id, &.{3}, out.items[0][1]);
    // A tree with nothing on screen adds nothing.
    try appendRows(a, &out, FakeTree{ .nodes = &.{} }, fakeId);
    try testing.expectEqual(@as(usize, 1), out.items.len);
}

test "pane_stack_grid: a wholly stashed side leaves the visible root" {
    var v = [_]FakeView{ .{ .id = 1, .stash_seq = 1 }, .{ .id = 2 }, .{ .id = 3 }, .{ .id = 4 } };
    const n = rowOfFour(&v);
    var b = try build(testing.allocator, FakeTree{ .nodes = &n }, fakeId);
    defer b.deinit(testing.allocator);
    try testing.expectEqual(@as(?u32, 2), b.root);
}

test "pane_stack_grid: everything stashed lays out nothing" {
    var v = [_]FakeView{ .{ .id = 1, .stash_seq = 1 }, .{ .id = 2, .stash_seq = 2 }, .{ .id = 3, .stash_seq = 3 }, .{ .id = 4, .stash_seq = 4 } };
    const n = rowOfFour(&v);
    var g = try compute(testing.allocator, FakeTree{ .nodes = &n }, fakeId, .{ .right = 800, .bottom = 600 }, 1, metrics(null, .{}), .{});
    defer g.deinit();
    try testing.expectEqual(@as(usize, 0), g.result.leaves.count());
}

test "pane_stack_grid: an empty tree lays out nothing" {
    var g = try compute(testing.allocator, FakeTree{ .nodes = &.{} }, fakeId, .{ .right = 800, .bottom = 600 }, 1, metrics(null, .{}), .{});
    defer g.deinit();
    try testing.expectEqual(@as(usize, 0), g.result.leaves.count());
}

test "pane_stack_grid: a roomy row tiles the pixel rect with the engine's gutters" {
    var v = [_]FakeView{ .{ .id = 1 }, .{ .id = 2 } };
    const n = [_]FakeNode{
        .{ .split = .{ .layout = .horizontal, .ratio = 0.5, .left = h(1), .right = h(2) } },
        .{ .leaf = &v[0] },
        .{ .leaf = &v[1] },
    };
    // 1.5x: 1500 px is 1000 DIP, room for two 225 DIP panes.
    const rect: PxRect = .{ .left = 10, .top = 40, .right = 1510, .bottom = 940 };
    var g = try compute(testing.allocator, FakeTree{ .nodes = &n }, fakeId, rect, 1.5, metrics(null, .{}), .{});
    defer g.deinit();
    const a = g.placement(1).?;
    const b = g.placement(2).?;
    try testing.expect(!a.is_tucked and !b.is_tucked);
    try testing.expectEqual(rect.left, a.rect.left);
    try testing.expectEqual(rect.top, a.rect.top);
    try testing.expectEqual(rect.right, b.rect.right);
    try testing.expectEqual(rect.bottom, b.rect.bottom);
    // The flat gutter is 6 DIP = 9 px between them, and it is the divider's.
    try testing.expectEqual(@as(i32, 9), b.rect.left - a.rect.right);
    try testing.expectEqual(@as(usize, 1), g.result.dividers.items.len);
    try testing.expectEqual(@as(u32, 0), g.result.dividers.items[0].node);
    const gut = g.dividerGutter(0);
    try testing.expectEqual(a.rect.right, gut.left);
    try testing.expectEqual(b.rect.left, gut.right);
    try testing.expectEqual(@as(?usize, 0), g.dividerAt(gut.left, 500));
    try testing.expectEqual(@as(?usize, null), g.dividerAt(gut.left - 1, 500));
    try testing.expectEqual(@as(?usize, null), g.dividerAt(gut.right, 500));
}

test "pane_stack_grid: shared DIP edges stay shared in pixels at a fractional scale" {
    var v = [_]FakeView{ .{ .id = 1 }, .{ .id = 2 }, .{ .id = 3 }, .{ .id = 4 } };
    const n = rowOfFour(&v);
    // 1.25x, 1601 px: 1280.8 DIP - roomy for four 225 DIP panes plus gutters.
    var g = try compute(testing.allocator, FakeTree{ .nodes = &n }, fakeId, .{ .right = 1601, .bottom = 700 }, 1.25, metrics(16, .{}), .{});
    defer g.deinit();
    try testing.expectEqual(@as(usize, 0), g.result.stacks.items.len);
    var prev_right: i32 = 0;
    for (1..5) |id| {
        const p = g.placement(id).?;
        if (id > 1) {
            // Gutter 16 DIP = 20 px, whatever the rounding did to the sizes.
            try testing.expectEqual(@as(i32, 20), p.rect.left - prev_right);
        } else try testing.expectEqual(@as(i32, 0), p.rect.left);
        prev_right = p.rect.right;
    }
    try testing.expectEqual(@as(i32, 1601), prev_right);
}

test "pane_stack_grid: a whole-pixel gap that is not a whole DIP stays whole everywhere" {
    var v = [_]FakeView{ .{ .id = 1 }, .{ .id = 2 }, .{ .id = 3 }, .{ .id = 4 } };
    const n = rowOfFour(&v);
    // The flat band at 125%: 3 px is 2.4 DIP. Snapped to whole DIPs it came
    // out 2 or 3 DIP, so 2, 3 or 4 px depending on where it fell (T2108).
    for ([_]i32{ 1601, 1700, 1777, 1903 }) |w| {
        var g = try compute(testing.allocator, FakeTree{ .nodes = &n }, fakeId, .{ .right = w, .bottom = 700 }, 1.25, metrics(3.0 / 1.25, .{}), .{});
        defer g.deinit();
        try testing.expectEqual(@as(usize, 0), g.result.stacks.items.len);
        var prev_right: i32 = 0;
        for (1..5) |id| {
            const p = g.placement(id).?;
            if (id > 1) try testing.expectEqual(@as(i32, 3), p.rect.left - prev_right);
            // Still never under the 225 DIP minimum = 281.25 px.
            try testing.expect(p.rect.width() >= 281);
            prev_right = p.rect.right;
        }
        try testing.expectEqual(w, prev_right);
    }
}

test "pane_stack_grid: four panes narrower than 4 x 225 DIP stack, and a strip is hit" {
    var v = [_]FakeView{ .{ .id = 1 }, .{ .id = 2 }, .{ .id = 3 }, .{ .id = 4 } };
    const n = rowOfFour(&v);
    // 2x DPI, 1200 px = 600 DIP: two 225 DIP panes on show, two tucked -
    // three would need 3 x 225 plus the gutters and a strip, past 700 DIP.
    var g = try compute(testing.allocator, FakeTree{ .nodes = &n }, fakeId, .{ .right = 1200, .bottom = 1200 }, 2, metrics(10, .{}), .{});
    defer g.deinit();
    try testing.expectEqual(@as(usize, 1), g.result.stacks.items.len);
    try testing.expectEqual(layout.Range{ .lo = 0, .hi = 1 }, g.result.stacks.items[0].run);
    try testing.expect(!g.placement(1).?.is_tucked);
    try testing.expect(!g.placement(2).?.is_tucked);
    const p3 = g.placement(3).?;
    const p4 = g.placement(4).?;
    try testing.expect(p3.is_tucked and p4.is_tucked);
    // A stacked row draws no divider; its strips are where clicks land.
    try testing.expectEqual(@as(usize, 0), g.result.dividers.items.len);
    const t3 = p3.tab.?;
    const t4 = p4.tab.?;
    try testing.expectEqual(@as(?Id, 3), g.stripAt(t3.left + 1, @divTrunc(t3.top + t3.bottom, 2)));
    try testing.expectEqual(@as(?Id, 4), g.stripAt(t4.right - 1, @divTrunc(t4.top + t4.bottom, 2)));
    // A pane on show has no strip to hit.
    const r1 = g.placement(1).?.rect;
    try testing.expectEqual(@as(?Id, null), g.stripAt(r1.left + 5, r1.top + 5));
    // Every card is the same width, so moving the run never resizes one.
    try testing.expectEqual(g.placement(1).?.rect.width(), p4.rect.width());
}

/// Every point of `r` (every `step` px, plus its last row and column) is in
/// no resizer's gutter.
fn expectNoResizerIn(g: *const Grid, r: PxRect, step: i32) !void {
    try testing.expect(r.width() > 0 and r.height() > 0);
    var y = r.top;
    while (true) : (y += step) {
        const yy = @min(y, r.bottom - 1);
        var x = r.left;
        while (true) : (x += step) {
            const xx = @min(x, r.right - 1);
            try testing.expectEqual(@as(?usize, null), g.dividerAt(xx, yy));
            try testing.expectEqual(@as(?usize, null), g.stackHandleAt(xx, yy));
            if (xx == r.right - 1) break;
        }
        if (yy == r.bottom - 1) break;
    }
}

test "pane_stack_grid: T2125 every resizer answers in its gutter and nowhere else" {
    // a | b | c | d in the flat style at 2x, narrow enough to stack: two
    // cards on show with a grip between them and one at the run's edge, two
    // strips. Then roomy, with
    // three dividers.
    var v = [_]FakeView{ .{ .id = 1 }, .{ .id = 2 }, .{ .id = 3 }, .{ .id = 4 } };
    const n = rowOfFour(&v);
    // 1200 px = 600 DIP: two 225 DIP cards on show, two strips.
    for ([_]i32{ 1200, 2800 }) |w| {
        var g = try compute(testing.allocator, FakeTree{ .nodes = &n }, fakeId, .{ .right = w, .bottom = 1200 }, 2, metrics(null, .{}), .{});
        defer g.deinit();
        const gap: i32 = 12; // the 6 DIP flat gutter at 2x
        var resizers: usize = 0;
        // Inside every card on show and every strip: no resizer, right up to
        // the edge pixel.
        for (1..5) |id| {
            const p = g.placement(id).?;
            if (p.tab) |t| try expectNoResizerIn(&g, t, 3) else try expectNoResizerIn(&g, p.rect, 7);
        }
        // Every pixel of every gutter is its own resizer's.
        for (g.result.dividers.items, 0..) |_, i| {
            const gut = g.dividerGutter(i);
            try testing.expectEqual(gap, gut.width());
            var x = gut.left;
            while (x < gut.right) : (x += 1) try testing.expectEqual(@as(?usize, i), g.dividerAt(x, 600));
            resizers += 1;
        }
        for (g.result.stack_handles.items, 0..) |_, i| {
            const gut = g.stackHandleGutter(i);
            try testing.expectEqual(gap, gut.width());
            var x = gut.left;
            while (x < gut.right) : (x += 1) try testing.expectEqual(@as(?usize, i), g.stackHandleAt(x, 600));
            resizers += 1;
        }
        if (g.result.stacks.items.len == 1) {
            // Two grips: between the two cards on show, and where the run
            // meets its strips (every edge of the run is one since T2263,
            // Mac a81db68f9).
            try testing.expectEqual(@as(usize, 2), resizers);
            try testing.expectEqual(@as(usize, 2), g.result.stack_handles.items.len);
            // Strips are blades (T2283, Mac 5a9a2e2a4/afc64dc53): no gutter
            // between two, and the outer one reaches the 12 DIP tuck under
            // the one in front of it.
            const p3 = g.placement(3).?;
            const p4 = g.placement(4).?;
            const tuck: i32 = 24; // the 12 DIP tuck at 2x
            try testing.expectEqual(-tuck, p4.tab.?.left - p3.tab.?.right);
            try testing.expectEqual(@as(i32, 0), p3.strip_tuck);
            try testing.expectEqual(tuck, p4.strip_tuck);
            try testing.expectEqual(@as(?bool, false), p4.strip_leads);
        } else {
            try testing.expectEqual(@as(usize, 3), resizers);
            try testing.expectEqual(@as(usize, 3), g.result.dividers.items.len);
        }
    }
}

test "pane_stack_grid: the focused pane is on show through the provider" {
    var v = [_]FakeView{ .{ .id = 1 }, .{ .id = 2 }, .{ .id = 3 }, .{ .id = 4 } };
    const n = rowOfFour(&v);
    const P = struct {
        fn rank(_: ?*const anyopaque, id: Id) ?u32 {
            return if (id == 4) 0 else null;
        }
    };
    var g = try compute(testing.allocator, FakeTree{ .nodes = &n }, fakeId, .{ .right = 760, .bottom = 600 }, 1, metrics(10, .{}), .{ .rank = P.rank });
    defer g.deinit();
    try testing.expect(!g.placement(4).?.is_tucked);
    try testing.expect(g.placement(1).?.is_tucked);
}

test "pane_stack_grid: a vertical split is a column" {
    var v = [_]FakeView{ .{ .id = 1 }, .{ .id = 2 } };
    const n = [_]FakeNode{
        .{ .split = .{ .layout = .vertical, .ratio = 0.5, .left = h(1), .right = h(2) } },
        .{ .leaf = &v[0] },
        .{ .leaf = &v[1] },
    };
    var g = try compute(testing.allocator, FakeTree{ .nodes = &n }, fakeId, .{ .right = 800, .bottom = 806 }, 1, metrics(null, .{}), .{});
    defer g.deinit();
    const a = g.placement(1).?.rect;
    const b = g.placement(2).?.rect;
    try testing.expectEqual(a.left, b.left);
    try testing.expectEqual(@as(i32, 400), a.bottom);
    try testing.expectEqual(@as(i32, 406), b.top);
    try testing.expectEqual(layout.Direction.vertical, g.result.dividers.items[0].direction);
}

test "pane_stack_grid: a configured minimum decides when a row stacks" {
    // Mac aConfiguredMinimumDecidesWhenARowStacks (92ab0c9f1, T2587): four
    // panes in 1000 DIP fit side by side at the default 225 (4 x 225 + three
    // 6 DIP gutters = 918), and stack at a configured 300 (1218).
    var v = [_]FakeView{ .{ .id = 1 }, .{ .id = 2 }, .{ .id = 3 }, .{ .id = 4 } };
    const n = rowOfFour(&v);
    const rect: PxRect = .{ .right = 1000, .bottom = 600 };
    {
        var g = try compute(testing.allocator, FakeTree{ .nodes = &n }, fakeId, rect, 1, metrics(null, .{}), .{});
        defer g.deinit();
        for (1..5) |id| try testing.expect(!g.placement(@intCast(id)).?.is_tucked);
    }
    {
        var g = try compute(testing.allocator, FakeTree{ .nodes = &n }, fakeId, rect, 1, metrics(null, .fromConfig(300, 125)), .{});
        defer g.deinit();
        var tucked: usize = 0;
        for (1..5) |id| {
            const p = g.placement(@intCast(id)).?;
            if (p.is_tucked) tucked += 1 else try testing.expect(p.rect.right - p.rect.left >= 300);
        }
        try testing.expect(tucked > 0);
    }
    // A lower minimum keeps a row side by side that the default would stack:
    // 760 DIP holds four panes at 180 (738) but not at 225.
    const narrow: PxRect = .{ .right = 760, .bottom = 600 };
    {
        var g = try compute(testing.allocator, FakeTree{ .nodes = &n }, fakeId, narrow, 1, metrics(null, .{}), .{});
        defer g.deinit();
        try testing.expect(g.placement(1).?.is_tucked or g.placement(4).?.is_tucked);
    }
    {
        var g = try compute(testing.allocator, FakeTree{ .nodes = &n }, fakeId, narrow, 1, metrics(null, .fromConfig(180, 125)), .{});
        defer g.deinit();
        for (1..5) |id| try testing.expect(!g.placement(@intCast(id)).?.is_tucked);
    }
}

test "pane_stack_grid: the configured minimum is clamped the way the config is" {
    const lo = layout.Metrics.Minimum.fromConfig(10, 5);
    try testing.expectEqual(@as(f64, 120), lo.width);
    try testing.expectEqual(@as(f64, 80), lo.height);
    const hi = layout.Metrics.Minimum.fromConfig(5000, 5000);
    try testing.expectEqual(@as(f64, 800), hi.width);
    try testing.expectEqual(@as(f64, 600), hi.height);
    const m = metrics(10, .fromConfig(300, 200));
    try testing.expectEqual(@as(f64, 300), m.minimum_width);
    try testing.expectEqual(@as(f64, 200), m.minimum_height);
    try testing.expectEqual(@as(f64, 10), m.gap);
    // The default is Mac's 225 x 125.
    try testing.expectEqual(layout.Metrics.default_minimum_width, metrics(null, .{}).minimum_width);
}
