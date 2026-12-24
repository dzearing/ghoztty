//! Panes that gave way to make room are swept to their row's edge (T4571,
//! Mac 9bc4487641 `PaneStackState.sweepToEdge`, `SplitTree.reorderingRow`).
//!
//! Two pure halves, so the tests need no window:
//!
//! - **The queue.** `PaneStackState` decides a row's new order when a pane
//!   brought out has no room and one on show gives way (`Pin.sweeping`), but
//!   the tree is the window's. So it queues the row and the order here, and
//!   the window takes them from its message loop (`Window.applyStackSweeps`):
//!   never from inside a layout, which is where the state decides it (Mac
//!   dispatches it to the main queue for the same reason).
//! - **The tree edit.** `reorderingRow` finds the row in the layout's nodes
//!   and says how to rechain it: the row's own splits, rewritten in place so
//!   every handle outside the row still names the same node
//!   (`SplitTree.rechainRow`), each item keeping its share of the row.
//!
//! The pin is not moved here: the tree change comes back through
//! `rowsDidChange`, which carries a collapse by its panes, so the panes that
//! gave way are strips at the edge from then on.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const layout = @import("pane_stack_layout.zig");
const pin_mod = @import("pane_stack_pin.zig");

const Id = layout.Id;
const Node = layout.Node;
const Direction = layout.Direction;

/// One row to put in a new order: its items' leaf ids as the layout listed
/// them, and `order[new] == old`. Owned.
pub const Sweep = struct {
    items: [][]Id,
    order: []usize,

    pub fn deinit(s: *Sweep, gpa: Allocator) void {
        for (s.items) |it| gpa.free(it);
        gpa.free(s.items);
        gpa.free(s.order);
        s.* = undefined;
    }
};

/// The sweeps decided and not yet applied.
pub const Queue = struct {
    list: std.ArrayListUnmanaged(Sweep) = .empty,

    pub fn deinit(q: *Queue, gpa: Allocator) void {
        for (q.list.items) |*s| s.deinit(gpa);
        q.list.deinit(gpa);
        q.* = undefined;
    }

    pub fn pending(q: *const Queue) bool {
        return q.list.items.len > 0;
    }

    /// Queue row `items`, whose items `gave_way` to make room while `on`
    /// shows: nothing when that leaves the order as it is (each one already
    /// at an edge). A newer sweep of the same row replaces an older one.
    pub fn push(q: *Queue, gpa: Allocator, items: []const []const Id, gave_way: []const usize, on: pin_mod.Set) Allocator.Error!void {
        if (gave_way.len == 0) return;
        const swept = try pin_mod.Pin.sweeping(gpa, gave_way, on, items.len);
        var keep = false;
        defer if (!keep) gpa.free(swept.order);
        const moved = for (swept.order, 0..) |o, i| {
            if (o != i) break true;
        } else false;
        if (!moved) return;
        const copy = try gpa.alloc([]Id, items.len);
        var done: usize = 0;
        errdefer {
            for (copy[0..done]) |it| gpa.free(it);
            gpa.free(copy);
        }
        for (items, copy) |it, *c| {
            c.* = try gpa.dupe(Id, it);
            done += 1;
        }
        for (q.list.items, 0..) |*s, i| if (sameRow(s.items, items)) {
            s.deinit(gpa);
            _ = q.list.orderedRemove(i);
            break;
        };
        try q.list.append(gpa, .{ .items = copy, .order = swept.order });
        keep = true;
    }

    /// Every queued sweep, oldest first; the caller deinits each and frees
    /// the slice.
    pub fn take(q: *Queue, gpa: Allocator) Allocator.Error![]Sweep {
        const out = try q.list.toOwnedSlice(gpa);
        return out;
    }
};

fn sameRow(a: []const []const Id, b: []const []const Id) bool {
    if (a.len != b.len) return false;
    for (a, b) |x, y| if (!std.mem.eql(Id, x, y)) return false;
    return true;
}

/// How to rechain a row (`SplitTree.rechainRow`): the row's splits, outermost
/// first, the items' nodes in their new order, and each split's new ratio.
/// Indices into the layout's nodes, which are the tree's (`pane_stack_grid`).
/// Owned.
pub const Rechain = struct {
    spine: []u32,
    children: []u32,
    ratios: []f64,

    pub fn deinit(r: *Rechain, gpa: Allocator) void {
        gpa.free(r.spine);
        gpa.free(r.children);
        gpa.free(r.ratios);
        r.* = undefined;
    }
};

/// The row of `items` along `d` in the tree at `root`, put in `order`
/// (`order[new] == old`), each item keeping its share of the row. Null when
/// there is no such row or `order` is not a permutation of it. `tree_nodes`
/// is the real tree's (`SplitTree.nodes`): when a split of the row has a side
/// the layout collapsed away (a stashed pane), the row is left alone - Mac's
/// `reorderingRow` leaves a row with an all-stashed item unchanged too.
pub fn reorderingRow(gpa: Allocator, nodes: []const Node, root: u32, d: Direction, items: []const []const Id, order: []const usize, tree_nodes: anytype) Allocator.Error!?Rechain {
    if (order.len != items.len or items.len < 2) return null;
    var seen: pin_mod.Set = .initEmpty();
    for (order) |o| {
        if (o >= items.len or o >= pin_mod.max_items or seen.isSet(o)) return null;
        seen.set(o);
    }
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const head = (try findRow(a, nodes, root, d, items)) orelse return null;

    var spine: std.ArrayListUnmanaged(u32) = .empty;
    var children: std.ArrayListUnmanaged(u32) = .empty;
    var fractions: std.ArrayListUnmanaged(f64) = .empty;
    try walk(a, nodes, head, d, 1, &spine, &children, &fractions);
    if (children.items.len != items.len) return null;
    // A split the layout collapsed (a stashed side) is not the tree's row.
    for (spine.items) |s| {
        if (s >= tree_nodes.len) return null;
        const real = switch (tree_nodes[s]) {
            .split => |x| x,
            else => return null,
        };
        const v = nodes[s].split;
        if (real.left.idx() != v.left or real.right.idx() != v.right) return null;
    }

    const out_spine = try gpa.dupe(u32, spine.items);
    errdefer gpa.free(out_spine);
    const out_children = try gpa.alloc(u32, items.len);
    errdefer gpa.free(out_children);
    const ratios = try gpa.alloc(f64, items.len - 1);
    errdefer gpa.free(ratios);
    for (order, out_children) |o, *c| c.* = children.items[o];
    for (ratios, 0..) |*r, k| {
        var total: f64 = 0;
        for (order[k..]) |o| total += fractions.items[o];
        r.* = if (total > 0) fractions.items[order[k]] / total else 0.5;
    }
    return .{ .spine = out_spine, .children = out_children, .ratios = ratios };
}

/// The row's splits (outermost first, then left before right), its items'
/// nodes in order, and each item's share of the row.
fn walk(a: Allocator, nodes: []const Node, node: u32, d: Direction, share: f64, spine: *std.ArrayListUnmanaged(u32), children: *std.ArrayListUnmanaged(u32), fractions: *std.ArrayListUnmanaged(f64)) Allocator.Error!void {
    if (along(nodes, node, d)) |s| {
        try spine.append(a, node);
        try walk(a, nodes, s.left, d, share * s.ratio, spine, children, fractions);
        try walk(a, nodes, s.right, d, share * (1 - s.ratio), spine, children, fractions);
        return;
    }
    try children.append(a, node);
    try fractions.append(a, share);
}

fn along(nodes: []const Node, node: u32, d: Direction) ?Node.Split {
    if (node >= nodes.len) return null;
    return switch (nodes[node]) {
        .split => |s| if (s.direction == d) s else null,
        .leaf => null,
    };
}

fn leaves(a: Allocator, nodes: []const Node, node: u32, out: *std.ArrayListUnmanaged(Id)) Allocator.Error!void {
    if (node >= nodes.len) return;
    switch (nodes[node]) {
        .leaf => |id| try out.append(a, id),
        .split => |s| {
            try leaves(a, nodes, s.left, out);
            try leaves(a, nodes, s.right, out);
        },
    }
}

/// The node heading the row of exactly `items` along `d`.
fn findRow(a: Allocator, nodes: []const Node, node: u32, d: Direction, items: []const []const Id) Allocator.Error!?u32 {
    if (node >= nodes.len) return null;
    if (along(nodes, node, d) != null) {
        var spine: std.ArrayListUnmanaged(u32) = .empty;
        var children: std.ArrayListUnmanaged(u32) = .empty;
        var fractions: std.ArrayListUnmanaged(f64) = .empty;
        try walk(a, nodes, node, d, 1, &spine, &children, &fractions);
        if (children.items.len == items.len) {
            var same = true;
            for (children.items, items) |c, want| {
                var ids: std.ArrayListUnmanaged(Id) = .empty;
                try leaves(a, nodes, c, &ids);
                if (!std.mem.eql(Id, ids.items, want)) {
                    same = false;
                    break;
                }
            }
            if (same) return node;
        }
    }
    const s = switch (nodes[node]) {
        .split => |s| s,
        .leaf => return null,
    };
    return (try findRow(a, nodes, s.left, d, items)) orelse try findRow(a, nodes, s.right, d, items);
}

// -- tests ------------------------------------------------------------------

/// A stand-in for `SplitTree.nodes`: what `reorderingRow` reads of it.
const FakeTreeNode = union(enum) {
    leaf: void,
    split: struct {
        left: H,
        right: H,
    },
    const H = struct {
        v: u32,
        fn idx(h: H) u32 {
            return h.v;
        }
    };
};

fn fakeTree(gpa: Allocator, nodes: []const Node) ![]FakeTreeNode {
    const out = try gpa.alloc(FakeTreeNode, nodes.len);
    for (nodes, out) |n, *o| o.* = switch (n) {
        .leaf => .leaf,
        .split => |s| .{ .split = .{ .left = .{ .v = s.left }, .right = .{ .v = s.right } } },
    };
    return out;
}

test "pane_stack_sweep: a row of four rechains in a new order, each item keeping its share" {
    const gpa = testing.allocator;
    // a | (b | (c | d)), at 0.4 / 0.5 / 0.5: shares .4 .3 .15 .15.
    const nodes = [_]Node{
        .{ .split = .{ .direction = .horizontal, .ratio = 0.4, .left = 1, .right = 2 } },
        .{ .leaf = 1 },
        .{ .split = .{ .direction = .horizontal, .ratio = 0.5, .left = 3, .right = 4 } },
        .{ .leaf = 2 },
        .{ .split = .{ .direction = .horizontal, .ratio = 0.5, .left = 5, .right = 6 } },
        .{ .leaf = 3 },
        .{ .leaf = 4 },
    };
    const tree = try fakeTree(gpa, &nodes);
    defer gpa.free(tree);
    const items = [_][]const Id{ &.{1}, &.{2}, &.{3}, &.{4} };
    // b swept to the trailing edge: a c d b.
    var r = (try reorderingRow(gpa, &nodes, 0, .horizontal, &items, &.{ 0, 2, 3, 1 }, tree)) orelse
        return error.TestExpectedRow;
    defer r.deinit(gpa);
    try testing.expectEqualSlices(u32, &.{ 0, 2, 4 }, r.spine);
    try testing.expectEqualSlices(u32, &.{ 1, 5, 6, 3 }, r.children);
    try testing.expectApproxEqAbs(@as(f64, 0.4), r.ratios[0], 1e-9);
    try testing.expectApproxEqAbs(@as(f64, 0.15 / 0.6), r.ratios[1], 1e-9);
    try testing.expectApproxEqAbs(@as(f64, 0.15 / 0.45), r.ratios[2], 1e-9);
    // Not a permutation, or no such row: nothing.
    try testing.expect((try reorderingRow(gpa, &nodes, 0, .horizontal, &items, &.{ 0, 0, 3, 1 }, tree)) == null);
    try testing.expect((try reorderingRow(gpa, &nodes, 0, .vertical, &items, &.{ 0, 2, 3, 1 }, tree)) == null);
}

test "pane_stack_sweep: a row with a stashed side is left alone" {
    const gpa = testing.allocator;
    // The layout's a | b, where the tree's split 0 has a collapsed right side.
    const nodes = [_]Node{
        .{ .split = .{ .direction = .horizontal, .ratio = 0.5, .left = 1, .right = 3 } },
        .{ .leaf = 1 },
        .{ .leaf = 0 },
        .{ .leaf = 2 },
    };
    var tree = try fakeTree(gpa, &nodes);
    defer gpa.free(tree);
    tree[0] = .{ .split = .{ .left = .{ .v = 1 }, .right = .{ .v = 2 } } };
    const items = [_][]const Id{ &.{1}, &.{2} };
    try testing.expect((try reorderingRow(gpa, &nodes, 0, .horizontal, &items, &.{ 1, 0 }, tree)) == null);
}

test "pane_stack_sweep: the queue keeps the newest sweep of a row and none that changes nothing" {
    const gpa = testing.allocator;
    var q: Queue = .{};
    defer q.deinit(gpa);
    const items = [_][]const Id{ &.{1}, &.{2}, &.{3}, &.{4}, &.{5} };
    var on: pin_mod.Set = .initEmpty();
    on.set(1);
    on.set(3);
    // Item 0 is already at the edge: no change, nothing queued.
    try q.push(gpa, &items, &.{0}, on);
    try testing.expect(!q.pending());
    // Item 2, between two on show, is swept beside them.
    try q.push(gpa, &items, &.{2}, on);
    try q.push(gpa, &items, &.{2}, on);
    const taken = try q.take(gpa);
    defer {
        for (taken) |*s| s.deinit(gpa);
        gpa.free(taken);
    }
    try testing.expectEqual(@as(usize, 1), taken.len);
    try testing.expect(taken[0].order[2] != 2);
    try testing.expect(!q.pending());
}
