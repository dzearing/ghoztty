const std = @import("std");
const assert = @import("../quirks.zig").inlineAssert;
const build_config = @import("../build_config.zig");
const ArenaAllocator = std.heap.ArenaAllocator;
const Allocator = std.mem.Allocator;

/// SplitTree represents a tree of view types that can be divided.
///
/// Concretely for Ghostty, it represents a tree of terminal views. In
/// its basic state, there are no splits and it is a single full-sized
/// terminal. However, it can be split arbitrarily many times among two
/// axes (horizontal and vertical) to create a tree of terminal views.
///
/// This is an immutable tree structure, meaning all operations on it
/// will return a new tree with the operation applied. This allows us to
/// store versions of the tree in a history for easy undo/redo. To facilitate
/// this, the stored View type must implement reference counting; this is left
/// as an implementation detail of the View type.
///
/// The View type will be stored as a pointer within the tree and must
/// implement a number of functions to work properly:
///
///   - `fn ref(*View, Allocator) Allocator.Error!*View` - Increase a
///     reference count of the view. The Allocator will be the allocator provided
///     to the tree operation. This is allowed to copy the value if it wants to;
///     the returned value is expected to be a new reference (but that may
///     just be a copy).
///
///   - `fn unref(*View, Allocator) void` - Decrease the reference count of a
///     view. The Allocator will be the allocator provided to the tree
///     operation.
///
///   - `fn eql(*const View, *const View) bool` - Check if two views are equal.
///
/// Optionally the following functions can also be implemented:
///
///   - `fn splitTreeLabel(*const View) []const u8` - Return a label that is used
///     for the debug view. If this isn't specified then the node handle
///     will be used.
///
/// Note: for both the ref and unref functions, the allocator is optional.
/// If the functions take less arguments, then the allocator will not be
/// passed.
pub fn SplitTree(comptime V: type) type {
    return struct {
        const Self = @This();

        /// The view that this tree contains.
        pub const View = V;

        /// The arena allocator used for all allocations in the tree.
        /// Since the tree is an immutable structure, this lets us
        /// cleanly free all memory when the tree is deinitialized.
        arena: ArenaAllocator,

        /// All the nodes in the tree. Node at index 0 is always the root.
        nodes: []const Node,

        /// The handle of the zoomed node. A "zoomed" node is one that is
        /// expected to be made the full size of the split tree. Various
        /// operations may unzoom (e.g. resize).
        zoomed: ?Node.Handle,

        /// An empty tree.
        pub const empty: Self = .{
            // Arena can be undefined because we have zero allocated nodes.
            // If our nodes are empty our deinit function doesn't touch the
            // arena.
            .arena = undefined,
            .nodes = &.{},
            .zoomed = null,
        };

        pub const Node = union(enum) {
            leaf: *View,
            split: Split,

            /// A handle into the nodes array. This lets us keep track of
            /// nodes with 16-bit handles rather than full pointer-width
            /// values.
            pub const Handle = enum(Backing) {
                root = 0,
                _,

                pub const Backing = u16;

                pub inline fn idx(self: Handle) usize {
                    return @intFromEnum(self);
                }

                /// Offset the handle by a given amount.
                pub fn offset(self: Handle, v: usize) Handle {
                    const self_usize: usize = @intCast(@intFromEnum(self));
                    const final = self_usize + v;
                    assert(final < std.math.maxInt(Backing));
                    return @enumFromInt(final);
                }
            };
        };

        pub const Split = struct {
            layout: Layout,
            ratio: f16,
            left: Node.Handle,
            right: Node.Handle,

            pub const Layout = enum { horizontal, vertical };
            pub const Direction = enum { left, right, down, up };
        };

        /// Initialize a new tree with a single view.
        pub fn init(gpa: Allocator, view: *View) Allocator.Error!Self {
            var arena = ArenaAllocator.init(gpa);
            errdefer arena.deinit();
            const alloc = arena.allocator();

            const nodes = try alloc.alloc(Node, 1);
            nodes[0] = .{ .leaf = try viewRef(view, gpa) };
            errdefer viewUnref(view, gpa);

            return .{
                .arena = arena,
                .nodes = nodes,
                .zoomed = null,
            };
        }

        pub fn deinit(self: *Self) void {
            // Important: only free memory if we have memory to free,
            // because we use an undefined arena for empty trees.
            if (self.nodes.len > 0) {
                // Unref all our views
                const gpa: Allocator = self.arena.child_allocator;
                for (self.nodes) |node| switch (node) {
                    .leaf => |view| viewUnref(view, gpa),
                    .split => {},
                };
                self.arena.deinit();
            }

            self.* = undefined;
        }

        /// Clone this tree, returning a new tree with the same nodes.
        pub fn clone(self: *const Self, gpa: Allocator) Allocator.Error!Self {
            // If we're empty then return an empty tree.
            if (self.isEmpty()) return .empty;

            // Create a new arena allocator for the clone.
            var arena = ArenaAllocator.init(gpa);
            errdefer arena.deinit();
            const alloc = arena.allocator();

            // Allocate a new nodes array and copy the existing nodes into it.
            const nodes = try alloc.dupe(Node, self.nodes);

            // Increase the reference count of all the views in the nodes.
            try refNodes(gpa, nodes);

            return .{
                .arena = arena,
                .nodes = nodes,
                .zoomed = self.zoomed,
            };
        }

        /// Returns true if this is an empty tree.
        pub fn isEmpty(self: *const Self) bool {
            // An empty tree has no nodes.
            return self.nodes.len == 0;
        }

        /// Returns true if this tree has more than one split (i.e., the root
        /// is a split node). This is useful for determining if actions like
        /// resize_split or toggle_split_zoom are performable.
        pub fn isSplit(self: *const Self) bool {
            // An empty tree is not split.
            if (self.isEmpty()) return false;
            // The root node is at index 0. If it's a split, we have multiple splits.
            return switch (self.nodes[0]) {
                .split => true,
                .leaf => false,
            };
        }

        /// An iterator over all the views in the tree.
        pub fn iterator(
            self: *const Self,
        ) Iterator {
            return .{ .nodes = self.nodes };
        }

        pub const ViewEntry = struct {
            handle: Node.Handle,
            view: *View,
        };

        /// An iterator over the views in SCREEN order: the tree walked
        /// structurally, left subtree before right, so the views come out
        /// top-to-bottom / left-to-right the way they are laid out.
        ///
        /// `iterator()` walks the `nodes` ARRAY instead, which is storage
        /// order — an artifact of how the splits were allocated, not of how
        /// they are arranged. `split()` appends the inserted tree before the
        /// copy of the node it displaced, so a `down` split yields the NEW
        /// view first even though it sits below the old one. Anything whose
        /// meaning is "the panes, in the order a person sees them" — a
        /// carousel strip, an index into that strip, `+list`'s leaves — wants
        /// this one; anything that just needs to visit every view (counting,
        /// ref-counting, hiding) can use either.
        pub fn leafIterator(self: *const Self) LeafIterator {
            return .{
                .nodes = self.nodes,
                .pending = if (self.nodes.len == 0) null else descendLeft(self.nodes, .root),
            };
        }

        /// Walk down the left spine from `handle` to the first leaf under it.
        fn descendLeft(nodes: []const Node, handle: Node.Handle) Node.Handle {
            var h = handle;
            while (true) switch (nodes[h.idx()]) {
                .leaf => return h,
                .split => |s| h = s.left,
            };
        }

        /// The split node that has `handle` as a child, if any. Found by
        /// scanning: nodes carry no parent link, and a tree has one node per
        /// pane, so the scan is cheaper than the bookkeeping would be.
        fn parentOfIn(nodes: []const Node, handle: Node.Handle) ?Node.Handle {
            for (nodes, 0..) |node, i| switch (node) {
                .leaf => {},
                .split => |s| if (s.left == handle or s.right == handle) {
                    return @enumFromInt(@as(Node.Handle.Backing, @intCast(i)));
                },
            };
            return null;
        }

        pub const LeafIterator = struct {
            nodes: []const Node,
            /// The next leaf to hand out; null once the walk is done.
            pending: ?Node.Handle,

            pub fn next(self: *LeafIterator) ?ViewEntry {
                const handle = self.pending orelse return null;
                const view = switch (self.nodes[handle.idx()]) {
                    .leaf => |v| v,
                    // `pending` only ever holds a leaf.
                    .split => unreachable,
                };

                // Successor: climb until we come up out of a LEFT child,
                // then take the left spine of that split's right subtree.
                self.pending = successor: {
                    var h = handle;
                    while (parentOfIn(self.nodes, h)) |ph| {
                        const s = self.nodes[ph.idx()].split;
                        if (s.left == h) break :successor descendLeft(self.nodes, s.right);
                        h = ph;
                    }
                    break :successor null;
                };

                return .{ .handle = handle, .view = view };
            }
        };

        pub const Iterator = struct {
            i: Node.Handle = .root,
            nodes: []const Node,

            pub fn next(self: *Iterator) ?ViewEntry {
                // If we have no nodes, return null.
                if (@intFromEnum(self.i) >= self.nodes.len) return null;

                // Get the current node and increment the index.
                const handle = self.i;
                self.i = @enumFromInt(handle.idx() + 1);
                const node = self.nodes[handle.idx()];

                return switch (node) {
                    .leaf => |v| .{ .handle = handle, .view = v },
                    .split => self.next(),
                };
            }
        };

        /// Change the zoomed state to the given node. Assumes the handle
        /// is valid.
        pub fn zoom(self: *Self, handle: ?Node.Handle) void {
            if (handle) |v| {
                assert(@intFromEnum(v) >= 0);
                assert(@intFromEnum(v) < self.nodes.len);
            }
            self.zoomed = handle;
        }

        pub const Goto = union(enum) {
            /// Previous view, null if we're the first view.
            previous,

            /// Next view, null if we're the last view.
            next,

            /// Previous view, but wrapped around to the last view. May
            /// return the same view if this is the first view.
            previous_wrapped,

            /// Next view, but wrapped around to the first view. May return
            /// the same view if this is the last view.
            next_wrapped,

            /// A spatial direction. "Spatial" means that the direction is
            /// based on the nearest surface in the given direction visually
            /// as the surfaces are laid out on a 2D grid.
            spatial: Spatial.Direction,
        };

        /// Goto a view from a certain point in the split tree. Returns null
        /// if the direction results in no visitable view.
        ///
        /// Allocator is only used for temporary state for spatial navigation.
        pub fn goto(
            self: *const Self,
            alloc: Allocator,
            from: Node.Handle,
            to: Goto,
        ) Allocator.Error!?Node.Handle {
            return switch (to) {
                .previous => self.previous(from),
                .next => self.next(from),
                .previous_wrapped => self.previous(from) orelse self.deepest(.right, .root),
                .next_wrapped => self.next(from) orelse self.deepest(.left, .root),
                .spatial => |d| spatial: {
                    // Get our spatial representation.
                    var sp = try self.spatial(alloc);
                    defer sp.deinit(alloc);
                    break :spatial self.nearestWrapped(sp, from, d);
                },
            };
        }

        pub const Side = enum { left, right };

        /// Returns the deepest view in the tree in the given direction.
        /// This can be used to find the leftmost/rightmost surface within
        /// a given split structure.
        pub fn deepest(
            self: *const Self,
            side: Side,
            from: Node.Handle,
        ) Node.Handle {
            var current: Node.Handle = from;
            while (true) {
                switch (self.nodes[current.idx()]) {
                    .leaf => return current,
                    .split => |s| current = switch (side) {
                        .left => s.left,
                        .right => s.right,
                    },
                }
            }
        }

        /// The nearest leaf to `from` that satisfies `pred`, searching
        /// OUTWARD through the layout: the sibling subtree at each ancestor,
        /// starting with the ancestor closest to `from`, and within a sibling
        /// the leaf on the side facing `from` (a sibling to our right is
        /// entered leftmost, and vice versa). `from` itself is never
        /// considered. Null when nothing in the tree matches.
        ///
        /// This answers "which pane is adjacent to this one", which is what a
        /// pane with nothing of its own to contribute — a viewer showing a
        /// website, which runs no shell and so has no working directory —
        /// needs in order to inherit something (T538).
        pub fn nearestLeaf(
            self: *const Self,
            from: Node.Handle,
            pred: *const fn (*View) bool,
        ) ?*View {
            if (self.isEmpty()) return null;
            var child = from;
            while (self.parentOf(child)) |parent| {
                const s = self.nodes[parent.idx()].split;
                const facing: Side, const sibling: Node.Handle = if (s.left == child)
                    .{ .left, s.right }
                else
                    .{ .right, s.left };
                if (self.nearestLeafIn(sibling, facing, pred)) |view| return view;
                child = parent;
            }
            return null;
        }

        /// The split node that has `handle` as a child, or null for the root
        /// (or a handle that is not in this tree).
        fn parentOf(self: *const Self, handle: Node.Handle) ?Node.Handle {
            return parentOfIn(self.nodes, handle);
        }

        /// The first leaf under `handle` matching `pred`, descending the
        /// `facing` side of every split first — the side of that subtree that
        /// sits nearest whatever we came from.
        fn nearestLeafIn(
            self: *const Self,
            handle: Node.Handle,
            facing: Side,
            pred: *const fn (*View) bool,
        ) ?*View {
            return switch (self.nodes[handle.idx()]) {
                .leaf => |view| if (pred(view)) view else null,
                .split => |s| {
                    const near, const far = switch (facing) {
                        .left => .{ s.left, s.right },
                        .right => .{ s.right, s.left },
                    };
                    if (self.nearestLeafIn(near, facing, pred)) |view| return view;
                    return self.nearestLeafIn(far, facing, pred);
                },
            };
        }

        /// Returns the previous view from the given node handle (which itself
        /// doesn't need to be a view). If there is no previous (this is the
        /// most previous view) then this will return null.
        ///
        /// "Previous" is defined as the previous node in an in-order
        /// traversal of the tree. This isn't a perfect definition and we
        /// may want to change this to something that better matches a
        /// spatial view of the tree later.
        fn previous(self: *const Self, from: Node.Handle) ?Node.Handle {
            return switch (self.previousBacktrack(from, .root)) {
                .result => |v| v,
                .backtrack, .deadend => null,
            };
        }

        /// Same as `previous`, but returns the next view instead.
        fn next(self: *const Self, from: Node.Handle) ?Node.Handle {
            return switch (self.nextBacktrack(from, .root)) {
                .result => |v| v,
                .backtrack, .deadend => null,
            };
        }

        // Design note: we use a recursive backtracking search because
        // split trees are never that deep, so we can abuse the stack as
        // a safe allocator (stack overflow unlikely unless the kernel is
        // tuned in some really weird way).
        const Backtrack = union(enum) {
            deadend,
            backtrack,
            result: Node.Handle,
        };

        fn previousBacktrack(
            self: *const Self,
            from: Node.Handle,
            current: Node.Handle,
        ) Backtrack {
            // If we reached the point that we're trying to find the previous
            // value of, then we need to backtrack from here.
            if (from == current) return .backtrack;

            return switch (self.nodes[current.idx()]) {
                // If we hit a leaf that isn't our target, then deadend.
                .leaf => .deadend,

                .split => |s| switch (self.previousBacktrack(from, s.left)) {
                    .result => |v| .{ .result = v },

                    // Backtrack from the left means we have to continue
                    // backtracking because we can't see what's before the left.
                    .backtrack => .backtrack,

                    // If we hit a deadend on the left then let's move right.
                    .deadend => switch (self.previousBacktrack(from, s.right)) {
                        .result => |v| .{ .result = v },

                        // Deadend means its not in this split at all since
                        // we already tracked the left.
                        .deadend => .deadend,

                        // Backtrack means that its in our left view because
                        // we can see the immediate previous and there MUST
                        // be leaves (we can't have split-only leaves).
                        .backtrack => .{ .result = self.deepest(.right, s.left) },
                    },
                },
            };
        }

        // See previousBacktrack for detailed comments. This is a mirror
        // of that.
        fn nextBacktrack(
            self: *const Self,
            from: Node.Handle,
            current: Node.Handle,
        ) Backtrack {
            if (from == current) return .backtrack;
            return switch (self.nodes[current.idx()]) {
                .leaf => .deadend,
                .split => |s| switch (self.nextBacktrack(from, s.right)) {
                    .result => |v| .{ .result = v },
                    .backtrack => .backtrack,
                    .deadend => switch (self.nextBacktrack(from, s.left)) {
                        .result => |v| .{ .result = v },
                        .deadend => .deadend,
                        .backtrack => .{ .result = self.deepest(.left, s.right) },
                    },
                },
            };
        }

        /// Returns the nearest leaf node (view) in the given direction.
        /// This does not handle wrapping and will return null if there
        /// is no node in that direction.
        fn nearest(
            self: *const Self,
            sp: Spatial,
            from: Node.Handle,
            direction: Spatial.Direction,
            target: Spatial.Slot,
        ) ?Node.Handle {
            var result: ?struct {
                handle: Node.Handle,
                distance: f16,
            } = null;
            for (sp.slots, 0..) |slot, handle| {
                // Never match ourself
                if (handle == from.idx()) continue;

                // Only match leaves
                switch (self.nodes[handle]) {
                    .leaf => {},
                    .split => continue,
                }

                // Ensure it is in the proper direction
                if (!switch (direction) {
                    .left => slot.maxX() <= target.x,
                    .right => slot.x >= target.maxX(),
                    .up => slot.maxY() <= target.y,
                    .down => slot.y >= target.maxY(),
                }) continue;

                // Track our distance
                const dx = slot.x - target.x;
                const dy = slot.y - target.y;
                const distance = @sqrt(dx * dx + dy * dy);

                // If we have a nearest it must be closer.
                if (result) |n| {
                    if (distance >= n.distance) continue;
                }
                result = .{
                    .handle = @enumFromInt(handle),
                    .distance = distance,
                };
            }

            return if (result) |n| n.handle else null;
        }

        /// Same as nearest but supports wrapping.
        fn nearestWrapped(
            self: *const Self,
            sp: Spatial,
            from: Node.Handle,
            direction: Spatial.Direction,
        ) ?Node.Handle {
            // If we can find a nearest value without wrapping, then
            // use that.
            var target = sp.slots[from.idx()];
            if (self.nearest(
                sp,
                from,
                direction,
                target,
            )) |v| return v;

            // The spatial grid is normalized to 1x1, so wrapping is modeled
            // by shifting the target slot by one full grid in the opposite
            // direction and reusing the same nearest distance logic.
            // We don't actually modify the grid or spatial representation,
            // this just fakes it.
            assert(target.x >= 0 and target.y >= 0);
            assert(target.maxX() <= 1 and target.maxY() <= 1);
            switch (direction) {
                .left => target.x += 1,
                .right => target.x -= 1,
                .up => target.y += 1,
                .down => target.y -= 1,
            }

            return self.nearest(
                sp,
                from,
                direction,
                target,
            );
        }

        /// Resize the given node in place. The node MUST be a split (asserted).
        ///
        /// In general, this is an immutable data structure so this is
        /// heavily discouraged. However, this is provided for convenience
        /// and performance reasons where its very important for GUIs to
        /// update the ratio during a live resize than to redraw the entire
        /// widget tree.
        pub fn resizeInPlace(
            self: *Self,
            at: Node.Handle,
            ratio: f16,
        ) void {
            // Let's talk about this constCast. Our member are const but
            // we actually always own their memory. We don't want consumers
            // who directly access the nodes to be able to modify them
            // (without nasty stuff like this), but given this is internal
            // usage its perfectly fine to modify the node in-place.
            const s: *Split = @constCast(&self.nodes[at.idx()].split);
            s.ratio = ratio;
        }

        /// Insert another tree into this tree at the given node in the
        /// specified direction. The other tree will be inserted in the
        /// new direction. For example, if the direction is "right" then
        /// `insert` is inserted right of the existing node.
        ///
        /// The allocator will be used for the newly created tree.
        /// The previous trees will not be freed, but reference counts
        /// for the views will be increased accordingly for the new tree.
        pub fn split(
            self: *const Self,
            gpa: Allocator,
            at: Node.Handle,
            direction: Split.Direction,
            ratio: f16,
            insert: *const Self,
        ) Allocator.Error!Self {
            // The new arena for our new tree.
            var arena = ArenaAllocator.init(gpa);
            errdefer arena.deinit();
            const alloc = arena.allocator();

            // We know we're going to need the sum total of the nodes
            // between the two trees plus one for the new split node.
            const nodes = try alloc.alloc(Node, self.nodes.len + insert.nodes.len + 1);
            if (nodes.len > std.math.maxInt(Node.Handle.Backing)) return error.OutOfMemory;

            // We can copy our nodes exactly as they are, since they're
            // mostly not changing (only `at` is changing).
            @memcpy(nodes[0..self.nodes.len], self.nodes);

            // We can copy the destination nodes as well directly next to
            // the source nodes. We just have to go through and offset
            // all the handles in the destination tree to account for
            // the shift.
            const nodes_inserted = nodes[self.nodes.len..][0..insert.nodes.len];
            @memcpy(nodes_inserted, insert.nodes);
            for (nodes_inserted) |*node| switch (node.*) {
                .leaf => {},
                .split => |*s| {
                    // We need to offset the handles in the split
                    s.left = s.left.offset(self.nodes.len);
                    s.right = s.right.offset(self.nodes.len);
                },
            };

            // Determine our split layout and if we're on the left
            const layout: Split.Layout, const left: bool = switch (direction) {
                .left => .{ .horizontal, true },
                .right => .{ .horizontal, false },
                .up => .{ .vertical, true },
                .down => .{ .vertical, false },
            };

            // Copy our previous value to the end of the nodes list and
            // create our new split node.
            nodes[nodes.len - 1] = nodes[at.idx()];
            nodes[at.idx()] = .{ .split = .{
                .layout = layout,
                .ratio = ratio,
                .left = @enumFromInt(if (left) self.nodes.len else nodes.len - 1),
                .right = @enumFromInt(if (left) nodes.len - 1 else self.nodes.len),
            } };

            // We need to increase the reference count of all the nodes.
            try refNodes(gpa, nodes);

            return .{
                .arena = arena,
                .nodes = nodes,
                // Splitting always resets zoom state.
                .zoomed = null,
            };
        }

        /// Remove a node from the tree.
        pub fn remove(
            self: *Self,
            gpa: Allocator,
            at: Node.Handle,
        ) Allocator.Error!Self {
            assert(at.idx() < self.nodes.len);

            // If we're removing node zero then we're clearing the tree.
            if (at == .root) return .empty;

            // The new arena for our new tree.
            var arena = ArenaAllocator.init(gpa);
            errdefer arena.deinit();
            const alloc = arena.allocator();

            // Allocate our new nodes list with the number of nodes we'll
            // need after the removal.
            const nodes = try alloc.alloc(Node, self.countAfterRemoval(
                .root,
                at,
                0,
            ));

            var result: Self = .{
                .arena = arena,
                .nodes = nodes,
                .zoomed = null,
            };

            // Traverse the tree and copy all our nodes into place.
            assert(self.removeNode(
                &result,
                0,
                .root,
                at,
            ) != 0);

            // Increase the reference count of all the nodes.
            try refNodes(gpa, nodes);

            return result;
        }

        fn removeNode(
            old: *Self,
            new: *Self,
            new_offset: usize,
            current: Node.Handle,
            target: Node.Handle,
        ) usize {
            assert(current != target);

            // If we have a zoomed node and this is it then we migrate it.
            if (old.zoomed) |v| {
                if (v == current) {
                    assert(new.zoomed == null);
                    new.zoomed = @enumFromInt(new_offset);
                }
            }

            // Let's talk about this constCast. Our member are const but
            // we actually always own their memory. We don't want consumers
            // who directly access the nodes to be able to modify them
            // (without nasty stuff like this), but given this is internal
            // usage its perfectly fine to modify the node in-place.
            const new_nodes: []Node = @constCast(new.nodes);

            switch (old.nodes[current.idx()]) {
                // Leaf is simple, just copy it over. We don't ref anything
                // yet because it'd make undo (errdefer) harder. We do that
                // all at once later.
                .leaf => |view| {
                    new_nodes[new_offset] = .{ .leaf = view };
                    return 1;
                },

                .split => |s| {
                    // If we're removing one of the split node sides then
                    // we remove the split node itself as well and only add
                    // the other (non-removed) side.
                    if (s.left == target) return old.removeNode(
                        new,
                        new_offset,
                        s.right,
                        target,
                    );
                    if (s.right == target) return old.removeNode(
                        new,
                        new_offset,
                        s.left,
                        target,
                    );

                    // Neither side is being directly removed, so we traverse.
                    const left = old.removeNode(
                        new,
                        new_offset + 1,
                        s.left,
                        target,
                    );
                    assert(left != 0);
                    const right = old.removeNode(
                        new,
                        new_offset + left + 1,
                        s.right,
                        target,
                    );
                    assert(right != 0);
                    new_nodes[new_offset] = .{ .split = .{
                        .layout = s.layout,
                        .ratio = s.ratio,
                        .left = @enumFromInt(new_offset + 1),
                        .right = @enumFromInt(new_offset + 1 + left),
                    } };

                    return left + right + 1;
                },
            }
        }

        /// Returns the number of nodes that would be needed to store
        /// the tree if the target node is removed.
        fn countAfterRemoval(
            self: *Self,
            current: Node.Handle,
            target: Node.Handle,
            acc: usize,
        ) usize {
            assert(current != target);

            return switch (self.nodes[current.idx()]) {
                // Leaf is simple, always takes one node.
                .leaf => acc + 1,

                // Split is slightly more complicated. If either side is the
                // target to remove, then we remove the split node as well
                // so our count is just the count of the other side.
                //
                // If neither side is the target, then we count both sides
                // and add one to account for the split node itself.
                .split => |s| if (s.left == target) self.countAfterRemoval(
                    s.right,
                    target,
                    acc,
                ) else if (s.right == target) self.countAfterRemoval(
                    s.left,
                    target,
                    acc,
                ) else self.countAfterRemoval(
                    s.left,
                    target,
                    acc,
                ) + self.countAfterRemoval(
                    s.right,
                    target,
                    acc,
                ) + 1,
            };
        }

        /// Reference all the nodes in the given slice, handling unref if
        /// any fail. This should be called LAST so you don't have to undo
        /// the refs at any further point after this.
        fn refNodes(gpa: Allocator, nodes: []Node) Allocator.Error!void {
            // We need to increase the reference count of all the nodes.
            // Careful accounting here so that we properly unref on error
            // only the nodes we referenced.
            var reffed: usize = 0;
            errdefer for (0..reffed) |i| {
                switch (nodes[i]) {
                    .split => {},
                    .leaf => |view| viewUnref(view, gpa),
                }
            };
            for (0..nodes.len) |i| {
                switch (nodes[i]) {
                    .split => {},
                    .leaf => |view| nodes[i] = .{ .leaf = try viewRef(view, gpa) },
                }
                reffed = i;
            }
            assert(reffed == nodes.len - 1);
        }

        /// Equalize this node and all its children, returning a new node with splits
        /// adjusted so that each split's ratio is based on the relative weight
        /// (number of leaves) of its children.
        pub fn equalize(
            self: *const Self,
            gpa: Allocator,
        ) Allocator.Error!Self {
            return self.equalizeOnly(gpa, null);
        }

        /// Equalize as `equalize`, but with `only` set, only the splits laid
        /// out that way; every split running the other way keeps its ratio.
        /// A divider's double-click evens out the panes across that divider
        /// and leaves a pane made narrow narrow when its column's heights
        /// are evened out (Mac `SplitTree.equalized(only:)`, 6362115c8).
        pub fn equalizeOnly(
            self: *const Self,
            gpa: Allocator,
            only: ?Split.Layout,
        ) Allocator.Error!Self {
            if (self.isEmpty()) return .empty;

            // Create a new arena allocator for the clone.
            var arena = ArenaAllocator.init(gpa);
            errdefer arena.deinit();
            const alloc = arena.allocator();

            // Allocate a new nodes array and copy the existing nodes into it.
            const nodes = try alloc.dupe(Node, self.nodes);

            // Go through and equalize our ratios based on weights.
            for (nodes) |*node| switch (node.*) {
                .leaf => {},
                .split => |*s| {
                    if (only) |layout| if (s.layout != layout) continue;
                    const weight_left = self.weight(s.left, s.layout, 0);
                    const weight_right = self.weight(s.right, s.layout, 0);
                    assert(weight_left > 0);
                    assert(weight_right > 0);
                    const total_f16: f16 = @floatFromInt(weight_left + weight_right);
                    const weight_left_f16: f16 = @floatFromInt(weight_left);
                    s.ratio = weight_left_f16 / total_f16;
                },
            };

            // Increase the reference count of all the views in the nodes.
            try refNodes(gpa, nodes);

            return .{
                .arena = arena,
                .nodes = nodes,
                .zoomed = self.zoomed,
            };
        }

        /// Swap the views of two leaf nodes, returning a new tree.
        /// Both handles must point to leaf nodes.
        pub fn swap(
            self: *const Self,
            gpa: Allocator,
            a: Node.Handle,
            b: Node.Handle,
        ) Allocator.Error!Self {
            if (self.isEmpty()) return .empty;

            var arena = ArenaAllocator.init(gpa);
            errdefer arena.deinit();
            const alloc = arena.allocator();

            const nodes = try alloc.dupe(Node, self.nodes);

            const view_a = nodes[a.idx()].leaf;
            const view_b = nodes[b.idx()].leaf;
            nodes[a.idx()] = .{ .leaf = view_b };
            nodes[b.idx()] = .{ .leaf = view_a };

            try refNodes(gpa, nodes);

            return .{
                .arena = arena,
                .nodes = nodes,
                .zoomed = self.zoomed,
            };
        }

        /// A row's items put in a new order (win32 T4571, Mac
        /// `SplitTree.reorderingRow`): `spine` is the row's own splits, its
        /// head first, rewritten in place into a chain of `children` (the
        /// items' nodes, in their new order) at `ratios`. Every handle outside
        /// the row still names the same node, the views are the same views,
        /// and the zoom is kept.
        pub fn rechainRow(
            self: *const Self,
            gpa: Allocator,
            spine: []const Node.Handle,
            children: []const Node.Handle,
            ratios: []const f16,
        ) Allocator.Error!Self {
            assert(spine.len > 0 and children.len == spine.len + 1 and ratios.len == spine.len);
            var arena = ArenaAllocator.init(gpa);
            errdefer arena.deinit();
            const nodes = try arena.allocator().dupe(Node, self.nodes);
            const layout = nodes[spine[0].idx()].split.layout;
            for (spine, 0..) |s, k| nodes[s.idx()] = .{ .split = .{
                .layout = layout,
                .ratio = ratios[k],
                .left = children[k],
                .right = if (k + 1 < spine.len) spine[k + 1] else children[k + 1],
            } };
            try refNodes(gpa, nodes);
            return .{ .arena = arena, .nodes = nodes, .zoomed = self.zoomed };
        }

        /// Replace the view at ONE leaf handle, returning a new tree with the
        /// same shape, the same ratios and the same zoom. Every other leaf is
        /// carried over untouched — the same pointer, still alive.
        ///
        /// Ownership follows `swap`'s rule: the returned tree holds a reference
        /// on every view in it (the replacement included), and deinit'ing the
        /// OLD tree is what releases the departing view. So a caller that swaps
        /// the trees and then deinits the old one leaves the survivors at their
        /// original counts and drops the replaced view by exactly one.
        ///
        /// This exists so a rebuild can be a tree EDIT rather than a wholesale
        /// swap (win32 T399): when a dropped agent connection invalidates the
        /// terminal panes and nothing else, replacing the root would also
        /// destroy and re-create every viewer pane in the tab — reloading its
        /// page and losing the user's scroll and in-page state for an event
        /// that never touched it.
        pub fn replaceLeaf(
            self: *const Self,
            gpa: Allocator,
            handle: Node.Handle,
            view: *View,
        ) Allocator.Error!Self {
            assert(handle.idx() < self.nodes.len);
            assert(self.nodes[handle.idx()] == .leaf);

            var arena = ArenaAllocator.init(gpa);
            errdefer arena.deinit();
            const alloc = arena.allocator();

            const nodes = try alloc.dupe(Node, self.nodes);
            nodes[handle.idx()] = .{ .leaf = view };

            try refNodes(gpa, nodes);

            return .{
                .arena = arena,
                .nodes = nodes,
                .zoomed = self.zoomed,
            };
        }

        /// Insert another tree at the TOP LEVEL of this one: the whole
        /// existing tree becomes one child of a new root split and `insert`
        /// becomes the other, spanning the full side of the window.
        ///
        /// This is the window-edge drop of rearrange mode, and it is what
        /// makes that drop different from splitting the pane under the
        /// pointer: splitting pane `b` NESTS inside whatever split already
        /// holds `b`, while this WRAPS everything. `.up` and `.left` put the
        /// inserted tree first (top / left child); `.down` and `.right` put it
        /// last.
        ///
        /// Zoom is cleared, because reshaping the top level makes "one pane
        /// fills the window" meaningless. Inserting into an EMPTY tree simply
        /// yields the inserted tree.
        ///
        /// Ownership follows `split`: the returned tree holds a reference on
        /// every view in it, and the two input trees are untouched.
        pub fn insertAtTopLevel(
            self: *const Self,
            gpa: Allocator,
            direction: Split.Direction,
            ratio: f16,
            insert: *const Self,
        ) Allocator.Error!Self {
            if (insert.isEmpty()) return self.clone(gpa);
            if (self.isEmpty()) return insert.clone(gpa);
            return try self.split(gpa, .root, direction, ratio, insert);
        }

        /// Put `insert` in the gap of the divider at the split `at`, spanning
        /// the divider's length (a pane dropped on a divider, T2704; Mac
        /// `SplitTree.inserting(view:between:and:direction:)`).
        ///
        /// The inserted tree takes `share` of the split's space and the two
        /// sides each give up their share of it, so what is left stays divided
        /// as it was: `L | R` at ratio r becomes `L | (insert | R)`, with L at
        /// r * (1 - share) of the whole and `insert` at `share`.
        ///
        /// Ownership follows `split`, whose handle rule this inherits: every
        /// handle of `self` still names the same node afterwards. Zoom is
        /// cleared.
        pub fn insertInGap(
            self: *const Self,
            gpa: Allocator,
            at: Node.Handle,
            share: f16,
            insert: *const Self,
        ) Allocator.Error!Self {
            assert(at.idx() < self.nodes.len);
            assert(self.nodes[at.idx()] == .split);
            const s = self.nodes[at.idx()].split;
            const r: f32 = s.ratio;
            const sh: f32 = share;
            const trailing = (1 - r) * (1 - sh);
            const inner: f16 = @floatCast(sh / (sh + trailing));
            const before: Split.Direction = switch (s.layout) {
                .horizontal => .left,
                .vertical => .up,
            };
            var out = try self.split(gpa, s.right, before, inner, insert);
            out.resizeInPlace(at, @floatCast(r * (1 - sh)));
            return out;
        }

        /// Move a leaf somewhere else in the SAME tree: take the view at `at`
        /// out of where it is and put it beside the view at `target`, on
        /// `direction`'s side of it. Both handles must be leaves and they must
        /// differ.
        ///
        /// The result holds the very same view — the same pointer, for a view
        /// whose `ref` returns itself — so the terminal keeps its process and
        /// its scrollback and a viewer keeps its rendered page. That is the
        /// whole point of the operation: a rearrange that produced an
        /// equal-but-new leaf would silently restart everything on screen.
        ///
        /// It inserts BEFORE it removes, deliberately. Removing first would
        /// renumber every handle after the hole, so the caller's `target`
        /// would name a different node (or none) by the time it was used;
        /// `split` leaves the existing handles alone, so `at` still names the
        /// leaf being moved when the removal runs.
        pub fn move(
            self: *const Self,
            gpa: Allocator,
            at: Node.Handle,
            target: Node.Handle,
            direction: Split.Direction,
            ratio: f16,
        ) Allocator.Error!Self {
            assert(at != target);
            assert(at.idx() < self.nodes.len);
            assert(target.idx() < self.nodes.len);
            assert(self.nodes[at.idx()] == .leaf);
            assert(self.nodes[target.idx()] == .leaf);

            // The moving view as a tree of its own, so `split` can insert it.
            var leaf: Self = try .init(gpa, self.nodes[at.idx()].leaf);
            defer leaf.deinit();

            // Both copies of the view live in this tree at once; the removal
            // below takes the original back out.
            var inserted = try self.split(gpa, target, direction, ratio, &leaf);
            defer inserted.deinit();

            return try inserted.remove(gpa, at);
        }

        /// The two trees a cross-tree move produces, in the caller's hands.
        /// The caller installs both and deinits the two originals.
        pub const MoveResult = struct {
            /// The tree the view left. `.empty` when it was the last leaf,
            /// which is how a tab empties out from under a dragged pane.
            source: Self,

            /// The tree the view arrived in.
            dest: Self,
        };
        /// Move a leaf out of this tree and into ANOTHER one, beside the view
        /// at `dest_at`. This is the cross-tab and cross-window drag, and it
        /// is the same identity-preserving rule as `move`: the pane that
        /// arrives in `dest` is the pane that left `source`, still running.
        ///
        /// Order matters here too, for a different reason: the destination is
        /// built FIRST, while this tree still holds a reference on the view,
        /// so the view cannot reach a zero count in between.
        pub fn moveTo(
            self: *const Self,
            gpa: Allocator,
            at: Node.Handle,
            dest: *const Self,
            dest_at: Node.Handle,
            direction: Split.Direction,
            ratio: f16,
        ) Allocator.Error!MoveResult {
            assert(at.idx() < self.nodes.len);
            assert(self.nodes[at.idx()] == .leaf);

            var leaf: Self = try .init(gpa, self.nodes[at.idx()].leaf);
            defer leaf.deinit();

            var new_dest = if (dest.isEmpty())
                try leaf.clone(gpa)
            else
                try dest.split(gpa, dest_at, direction, ratio, &leaf);
            errdefer new_dest.deinit();

            // `remove` takes a mutable self only because its recursive helper
            // does; neither one writes to the OLD tree, and every other
            // mutation here is const. The cast keeps this signature const
            // rather than forcing every caller to hold a mutable source.
            const source: *Self = @constCast(self);
            return .{
                .source = try source.remove(gpa, at),
                .dest = new_dest,
            };
        }

        /// The two trees a cross-tree swap produces.
        pub const SwapResult = struct { a: Self, b: Self };

        /// Exchange a leaf of this tree with a leaf of another tree, each
        /// keeping the other's shape and ratios exactly. `swap` cannot do
        /// this — it works within one node array — so each side is a
        /// `replaceLeaf` on its own tree, which is also how Mac spells it.
        pub fn swapWith(
            self: *const Self,
            gpa: Allocator,
            at: Node.Handle,
            other: *const Self,
            other_at: Node.Handle,
        ) Allocator.Error!SwapResult {
            assert(self.nodes[at.idx()] == .leaf);
            assert(other.nodes[other_at.idx()] == .leaf);

            var a = try self.replaceLeaf(gpa, at, other.nodes[other_at.idx()].leaf);
            errdefer a.deinit();
            return .{
                .a = a,
                .b = try other.replaceLeaf(gpa, other_at, self.nodes[at.idx()].leaf),
            };
        }

        fn weight(
            self: *const Self,
            from: Node.Handle,
            layout: Split.Layout,
            acc: usize,
        ) usize {
            return switch (self.nodes[from.idx()]) {
                .leaf => acc + 1,
                .split => |s| if (s.layout == layout)
                    self.weight(s.left, layout, acc) +
                        self.weight(s.right, layout, acc)
                else
                    1,
            };
        }

        /// Resize the nearest split matching the layout by the given ratio.
        /// Positive is right and down.
        ///
        /// The ratio is a signed delta representing the percentage to move
        /// the divider. The percentage is of the entire grid size, not just
        /// the specific split size.
        /// We use the entire grid size because that's what Ghostty's
        /// `resize_split` keybind does, because it maps to a general human
        /// understanding of moving a split relative to the entire window
        /// (generally).
        ///
        /// For example, a ratio of 0.1 and a layout of `vertical` will find
        /// the nearest vertical split and move the divider down by 10% of
        /// the total grid height.
        ///
        /// If no matching split is found, this does nothing, but will always
        /// still return a cloned tree.
        pub fn resize(
            self: *const Self,
            gpa: Allocator,
            from: Node.Handle,
            layout: Split.Layout,
            ratio: f16,
        ) Allocator.Error!Self {
            assert(ratio >= -1 and ratio <= 1);
            assert(!std.math.isNan(ratio));
            assert(!std.math.isInf(ratio));

            // Fast path empty trees.
            if (self.isEmpty()) return .empty;

            // From this point forward worst case we return a clone.
            var result = try self.clone(gpa);
            errdefer result.deinit();

            // Find our nearest parent split node matching the layout.
            const parent_handle = self.nearestSplit(layout, from) orelse return result;

            // Get our spatial layout, because we need the dimensions of this
            // split with regards to the entire grid.
            var sp = try result.spatial(gpa);
            defer sp.deinit(gpa);

            // Get the ratio of the split relative to the full grid.
            const full_ratio = full_ratio: {
                // Our scale is the amount we need to multiply our individual
                // ratio by to get the full ratio. Its actually a ratio on its
                // own but I'm trying to avoid that word: its the ratio of
                // our spatial width/height to the total.
                const scale = switch (layout) {
                    .horizontal => sp.slots[parent_handle.idx()].width / sp.slots[0].width,
                    .vertical => sp.slots[parent_handle.idx()].height / sp.slots[0].height,
                };

                const current = result.nodes[parent_handle.idx()].split.ratio;
                break :full_ratio current * scale;
            };

            // Set the final new ratio, clamping it to [0, 1]
            result.resizeInPlace(
                parent_handle,
                @min(@max(full_ratio + ratio, 0), 1),
            );
            return result;
        }

        /// The nearest ancestor of `from` whose split runs along `layout`, or
        /// null when there is none — the split whose divider a `resize_split`
        /// in that layout's direction moves.
        ///
        /// Public because a frontend may want that node without `resize`'s
        /// ratio delta: the win32 app re-solves the same move with its own
        /// fixed-edge planner, so that a divider nudged by the keyboard lands
        /// exactly where the same divider dragged by the mouse would.
        pub fn nearestSplit(
            self: *const Self,
            layout: Split.Layout,
            from: Node.Handle,
        ) ?Node.Handle {
            if (self.isEmpty()) return null;
            return switch (self.findParentSplit(layout, from, .root)) {
                .deadend, .backtrack => null,
                .result => |v| v,
            };
        }

        fn findParentSplit(
            self: *const Self,
            layout: Split.Layout,
            from: Node.Handle,
            current: Node.Handle,
        ) Backtrack {
            if (from == current) return .backtrack;
            return switch (self.nodes[current.idx()]) {
                .leaf => .deadend,
                .split => |s| switch (self.findParentSplit(
                    layout,
                    from,
                    s.left,
                )) {
                    .result => |v| .{ .result = v },
                    .backtrack => if (s.layout == layout)
                        .{ .result = current }
                    else
                        .backtrack,
                    .deadend => switch (self.findParentSplit(
                        layout,
                        from,
                        s.right,
                    )) {
                        .deadend => .deadend,
                        .result => |v| .{ .result = v },
                        .backtrack => if (s.layout == layout)
                            .{ .result = current }
                        else
                            .backtrack,
                    },
                },
            };
        }

        /// Spatial representation of the split tree. See spatial.
        pub const Spatial = struct {
            /// The slots of the spatial representation in the same order
            /// as the tree it was created from.
            slots: []const Slot,

            pub const empty: Spatial = .{ .slots = &.{} };

            pub const Direction = enum { left, right, down, up };

            const Slot = struct {
                x: f16,
                y: f16,
                width: f16,
                height: f16,

                fn maxX(self: *const Slot) f16 {
                    return self.x + self.width;
                }

                fn maxY(self: *const Slot) f16 {
                    return self.y + self.height;
                }
            };

            pub fn deinit(self: *Spatial, alloc: Allocator) void {
                alloc.free(self.slots);
                self.* = undefined;
            }
        };

        /// Spatial representation of the split tree. This can be used to
        /// better understand the layout of the tree in a 2D space.
        ///
        /// The bounds of the representation are always based on the total
        /// 2D space being 1x1. The x/y coordinates and width/height dimensions
        /// of each individual split and leaf are relative to this.
        /// This means that the spatial representation is a normalized
        /// representation of the actual space.
        ///
        /// The top-left corner of the tree is always (0, 0).
        ///
        /// We use a normalized form because we can calculate it without
        /// accessing to the actual rendered view sizes. These actual sizes
        /// may not be available at various times because GUI toolkits often
        /// only make them available once they're part of a widget tree and
        /// a SplitTree can represent views that aren't currently visible.
        pub fn spatial(
            self: *const Self,
            alloc: Allocator,
        ) Allocator.Error!Spatial {
            // No nodes, empty spatial representation.
            if (self.nodes.len == 0) return .empty;

            // Get our total dimensions.
            const dim = self.dimensions(.root);

            // Create our slots which will match our nodes exactly.
            const slots = try alloc.alloc(Spatial.Slot, self.nodes.len);
            errdefer alloc.free(slots);
            slots[0] = .{
                .x = 0,
                .y = 0,
                .width = @floatFromInt(dim.width),
                .height = @floatFromInt(dim.height),
            };
            self.fillSpatialSlots(slots, .root);

            // Normalize the dimensions to 1x1 grid.
            for (slots) |*slot| {
                slot.x /= @floatFromInt(dim.width);
                slot.y /= @floatFromInt(dim.height);
                slot.width /= @floatFromInt(dim.width);
                slot.height /= @floatFromInt(dim.height);
            }

            return .{ .slots = slots };
        }

        fn fillSpatialSlots(
            self: *const Self,
            slots: []Spatial.Slot,
            current_: Node.Handle,
        ) void {
            const current = current_.idx();
            assert(slots[current].width >= 0 and slots[current].height >= 0);
            switch (self.nodes[current]) {
                // Leaf node, current slot is already filled by caller.
                .leaf => {},

                .split => |s| {
                    switch (s.layout) {
                        .horizontal => {
                            slots[s.left.idx()] = .{
                                .x = slots[current].x,
                                .y = slots[current].y,
                                .width = slots[current].width * s.ratio,
                                .height = slots[current].height,
                            };
                            slots[s.right.idx()] = .{
                                .x = slots[current].x + slots[current].width * s.ratio,
                                .y = slots[current].y,
                                .width = slots[current].width * (1 - s.ratio),
                                .height = slots[current].height,
                            };
                        },

                        .vertical => {
                            slots[s.left.idx()] = .{
                                .x = slots[current].x,
                                .y = slots[current].y,
                                .width = slots[current].width,
                                .height = slots[current].height * s.ratio,
                            };
                            slots[s.right.idx()] = .{
                                .x = slots[current].x,
                                .y = slots[current].y + slots[current].height * s.ratio,
                                .width = slots[current].width,
                                .height = slots[current].height * (1 - s.ratio),
                            };
                        },
                    }

                    self.fillSpatialSlots(slots, s.left);
                    self.fillSpatialSlots(slots, s.right);
                },
            }
        }

        /// Get the dimensions of the tree starting from the given node.
        ///
        /// This creates relative dimensions (see Spatial) by assuming each
        /// leaf is exactly 1x1 unit in size.
        fn dimensions(self: *const Self, current: Node.Handle) struct {
            width: u16,
            height: u16,
        } {
            return switch (self.nodes[current.idx()]) {
                .leaf => .{ .width = 1, .height = 1 },
                .split => |s| split: {
                    const left = self.dimensions(s.left);
                    const right = self.dimensions(s.right);
                    break :split switch (s.layout) {
                        .horizontal => .{
                            .width = left.width + right.width,
                            .height = @max(left.height, right.height),
                        },

                        .vertical => .{
                            .width = @max(left.width, right.width),
                            .height = left.height + right.height,
                        },
                    };
                },
            };
        }

        /// Format the tree in a human-readable format. By default this will
        /// output a diagram followed by a textual representation.
        pub fn format(
            self: *const Self,
            writer: *std.Io.Writer,
        ) !void {
            if (self.nodes.len == 0) {
                try writer.writeAll("empty");
                return;
            }
            self.formatDiagram(writer) catch {};
            try self.formatText(writer);
        }

        pub fn formatText(self: Self, writer: *std.Io.Writer) std.Io.Writer.Error!void {
            if (self.nodes.len == 0) {
                try writer.writeAll("empty");
                return;
            }
            try self.formatTextInner(writer, .root, 0);
        }

        fn formatTextInner(
            self: Self,
            writer: *std.Io.Writer,
            current: Node.Handle,
            depth: usize,
        ) std.Io.Writer.Error!void {
            for (0..depth) |_| try writer.writeAll("  ");

            if (self.zoomed) |zoomed| if (zoomed == current) {
                try writer.writeAll("(zoomed) ");
            };

            switch (self.nodes[current.idx()]) {
                .leaf => |v| if (@hasDecl(View, "splitTreeLabel"))
                    try writer.print("leaf: {s}\n", .{v.splitTreeLabel()})
                else
                    try writer.print("leaf: {d}\n", .{current}),

                .split => |s| {
                    try writer.print("split (layout: {t}, ratio: {d:.2})\n", .{
                        s.layout,
                        s.ratio,
                    });
                    try self.formatTextInner(writer, s.left, depth + 1);
                    try self.formatTextInner(writer, s.right, depth + 1);
                },
            }
        }

        pub fn formatDiagram(
            self: Self,
            writer: *std.Io.Writer,
        ) std.Io.Writer.Error!void {
            if (self.nodes.len == 0) {
                try writer.writeAll("empty");
                return;
            }

            // Use our arena's GPA to allocate some intermediate memory.
            // Requiring allocation for formatting is nasty but this is really
            // only used for debugging and testing and shouldn't hit OOM
            // scenarios.
            var arena: ArenaAllocator = .init(self.arena.child_allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            // Get our spatial representation.
            const sp = spatial: {
                const sp = self.spatial(alloc) catch return error.WriteFailed;

                // Scale our spatial representation to have minimum width/height 1.
                var min_w: f16 = 1;
                var min_h: f16 = 1;
                for (sp.slots) |slot| {
                    if (slot.width > 0) min_w = @min(min_w, slot.width);
                    if (slot.height > 0) min_h = @min(min_h, slot.height);
                }

                // T3779: a deep tree makes the smallest slot tiny, and the
                // scale that brings it up to one cell overflows f16 (2^-16
                // gives inf) - `@intFromFloat` below then panicked, and the
                // GTK app logs this diagram on every new split. Past a
                // readable size there is no useful picture anyway, so give
                // up on the diagram (`format` keeps the text) instead of
                // scaling into infinity or a gigabyte grid.
                const max_cells: f32 = 256;
                const scaled_w = @as(f32, sp.slots[0].width) / @as(f32, min_w);
                const scaled_h = @as(f32, sp.slots[0].height) / @as(f32, min_h);
                if (!(scaled_w <= max_cells and scaled_h <= max_cells)) return error.WriteFailed;

                const ratio_w: f16 = 1 / min_w;
                const ratio_h: f16 = 1 / min_h;
                const slots = alloc.dupe(Spatial.Slot, sp.slots) catch return error.WriteFailed;
                for (slots) |*slot| {
                    slot.x *= ratio_w;
                    slot.y *= ratio_h;
                    slot.width *= ratio_w;
                    slot.height *= ratio_h;
                }

                break :spatial .{ .slots = slots };
            };

            // The width we need for the largest label.
            const max_label_width: usize = max_label_width: {
                if (!@hasDecl(View, "splitTreeLabel")) {
                    break :max_label_width std.math.log10(sp.slots.len) + 1;
                }

                var max: usize = 0;
                for (self.nodes) |node| switch (node) {
                    .split => {},
                    .leaf => |view| {
                        const label = view.splitTreeLabel();
                        max = @max(max, label.len);
                    },
                };

                break :max_label_width max;
            };

            // We need space for whitespace and ASCII art so add that.
            // We need to accommodate the leaf handle, whitespace, and
            // then the border.
            const cell_width = cell_width: {
                // Border + whitespace + label + whitespace + border.
                break :cell_width 2 + max_label_width + 2;
            };
            const cell_height = cell_height: {
                // Border + label + border. No whitespace needed on the
                // vertical axis.
                break :cell_height 1 + 1 + 1;
            };

            // Make a grid that can fit our entire ASCII diagram. We know
            // the width/height based on node 0.
            const grid = grid: {
                // Get our initial width/height. Each leaf is 1x1 in this.
                // We round up for this because partial widths/heights should
                // take up an extra cell.
                var width: usize = @intFromFloat(@ceil(sp.slots[0].width));
                var height: usize = @intFromFloat(@ceil(sp.slots[0].height));

                // We need space for whitespace and ASCII art so add that.
                // We need to accommodate the leaf handle, whitespace, and
                // then the border.
                width *= cell_width;
                height *= cell_height;

                const rows = alloc.alloc([]u8, height) catch return error.WriteFailed;
                for (0..rows.len) |y| {
                    rows[y] = alloc.alloc(u8, width + 1) catch return error.WriteFailed;
                    @memset(rows[y], ' ');
                    rows[y][width] = '\n';
                }
                break :grid rows;
            };

            // Draw each node
            for (sp.slots, 0..) |slot, handle| {
                // We only draw leaf nodes. Splits are only used for layout.
                const node = self.nodes[handle];
                switch (node) {
                    .leaf => {},
                    .split => continue,
                }

                // If our width/height is zero then we skip this.
                if (slot.width == 0 or slot.height == 0) continue;

                var x: usize = @intFromFloat(@floor(slot.x));
                var y: usize = @intFromFloat(@floor(slot.y));
                var width: usize = @intFromFloat(@max(@floor(slot.width), 1));
                var height: usize = @intFromFloat(@max(@floor(slot.height), 1));
                x *= cell_width;
                y *= cell_height;
                width *= cell_width;
                height *= cell_height;

                // Top border
                {
                    const top = grid[y][x..][0..width];
                    top[0] = '+';
                    for (1..width - 1) |i| top[i] = '-';
                    top[width - 1] = '+';
                }

                // Bottom border
                {
                    const bottom = grid[y + height - 1][x..][0..width];
                    bottom[0] = '+';
                    for (1..width - 1) |i| bottom[i] = '-';
                    bottom[width - 1] = '+';
                }

                // Left border
                for (y + 1..y + height - 1) |y_cur| grid[y_cur][x] = '|';
                for (y + 1..y + height - 1) |y_cur| grid[y_cur][x + width - 1] = '|';

                // Get our label text
                var buf: [10]u8 = undefined;
                const label: []const u8 = if (@hasDecl(View, "splitTreeLabel"))
                    node.leaf.splitTreeLabel()
                else
                    std.fmt.bufPrint(&buf, "{d}", .{handle}) catch return error.WriteFailed;

                // Draw the handle in the center
                const x_mid = width / 2 + x;
                const y_mid = height / 2 + y;
                const label_width = label.len;
                const label_start = x_mid - label_width / 2;
                const row = grid[y_mid][label_start..];
                _ = std.fmt.bufPrint(row, "{s}", .{label}) catch return error.WriteFailed;
            }

            // Output every row
            for (grid) |row| {
                // We currently have a bug in our height calculation that
                // results in trailing blank lines. Ignore those. We should
                // really fix our height calculation instead. If someone wants
                // to do that just remove this line and see the tests that fail
                // and go from there.
                if (row[0] == ' ') break;
                try writer.writeAll(row);
            }
        }

        fn viewRef(view: *View, gpa: Allocator) Allocator.Error!*View {
            const func = @typeInfo(@TypeOf(View.ref)).@"fn";
            return switch (func.params.len) {
                1 => view.ref(),
                2 => try view.ref(gpa),
                else => @compileError("invalid view ref function"),
            };
        }

        fn viewUnref(view: *View, gpa: Allocator) void {
            const func = @typeInfo(@TypeOf(View.unref)).@"fn";
            switch (func.params.len) {
                1 => view.unref(),
                2 => view.unref(gpa),
                else => @compileError("invalid view unref function"),
            }
        }

        /// Make this a valid gobject if we're in a GTK environment.
        pub const getGObjectType = switch (build_config.app_runtime) {
            .gtk => @import("gobject").ext.defineBoxed(
                Self,
                .{
                    // To get the type name we get the non-qualified type name
                    // of the view and append that to `GhosttySplitTree`.
                    .name = name: {
                        const type_name = @typeName(View);
                        const last = if (std.mem.lastIndexOfScalar(
                            u8,
                            type_name,
                            '.',
                        )) |idx|
                            type_name[idx + 1 ..]
                        else
                            type_name;
                        assert(last.len > 0);
                        break :name "GhosttySplitTree" ++ last;
                    },

                    .funcs = .{
                        .copy = &struct {
                            fn copy(self: *Self) callconv(.c) *Self {
                                const ptr = @import("glib").ext.create(Self);
                                ptr.* = if (self.nodes.len == 0)
                                    .empty
                                else
                                    self.clone(self.arena.child_allocator) catch @panic("oom");
                                return ptr;
                            }
                        }.copy,
                        .free = &struct {
                            fn free(self: *Self) callconv(.c) void {
                                self.deinit();
                                @import("glib").ext.destroy(self);
                            }
                        }.free,
                    },
                },
            ),

            .none, .win32 => void,
        };
    };
}

const TestTree = SplitTree(TestView);

const TestView = struct {
    const Self = @This();

    label: []const u8,

    pub fn ref(self: *Self, alloc: Allocator) Allocator.Error!*Self {
        const ptr = try alloc.create(Self);
        ptr.* = self.*;
        return ptr;
    }

    pub fn unref(self: *Self, alloc: Allocator) void {
        alloc.destroy(self);
    }

    pub fn splitTreeLabel(self: *const Self) []const u8 {
        return self.label;
    }
};

test "SplitTree: leafIterator walks screen order, not storage order (T560)" {
    const testing = std.testing;
    const alloc = testing.allocator;

    // A single view is its own leaf order.
    var va: TestView = .{ .label = "A" };
    var t1: TestTree = try .init(alloc, &va);
    defer t1.deinit();
    {
        var it = t1.leafIterator();
        try testing.expectEqualStrings("A", it.next().?.view.label);
        try testing.expect(it.next() == null);
    }

    // Split A downward with B: B is BELOW A on screen, but `split` stores
    // the inserted tree first, so the node array reads [_, B, A].
    var vb: TestView = .{ .label = "B" };
    var tb: TestTree = try .init(alloc, &vb);
    defer tb.deinit();
    var t2: TestTree = try t1.split(alloc, .root, .down, 0.5, &tb);
    defer t2.deinit();

    // Split B to the right with C.
    const b_handle: TestTree.Node.Handle = handle: {
        for (t2.nodes, 0..) |node, i| switch (node) {
            .leaf => |v| if (std.mem.eql(u8, v.label, "B")) break :handle @enumFromInt(i),
            .split => {},
        };
        return error.TestUnexpectedResult;
    };
    var vc: TestView = .{ .label = "C" };
    var tc: TestTree = try .init(alloc, &vc);
    defer tc.deinit();
    var t3: TestTree = try t2.split(alloc, b_handle, .right, 0.5, &tc);
    defer t3.deinit();

    // Screen order: A on top, then B and C left-to-right beneath it.
    {
        var order: std.ArrayList(u8) = .empty;
        defer order.deinit(alloc);
        var it = t3.leafIterator();
        while (it.next()) |entry| try order.appendSlice(alloc, entry.view.label);
        try testing.expectEqualStrings("ABC", order.items);
    }

    // Storage order disagrees - which is the whole reason leafIterator
    // exists. Both still visit every leaf exactly once.
    {
        var order: std.ArrayList(u8) = .empty;
        defer order.deinit(alloc);
        var it = t3.iterator();
        while (it.next()) |entry| try order.appendSlice(alloc, entry.view.label);
        try testing.expectEqual(@as(usize, 3), order.items.len);
        try testing.expect(!std.mem.eql(u8, "ABC", order.items));
    }

    // An empty tree yields nothing.
    var empty: TestTree = .empty;
    defer empty.deinit();
    var it_empty = empty.leafIterator();
    try testing.expect(it_empty.next() == null);
}

test "SplitTree: isSplit" {
    const testing = std.testing;
    const alloc = testing.allocator;

    // Empty tree should not be split
    var empty: TestTree = .empty;
    defer empty.deinit();
    try testing.expect(!empty.isSplit());

    // Single node tree should not be split
    var v1: TestView = .{ .label = "A" };
    var single: TestTree = try TestTree.init(alloc, &v1);
    defer single.deinit();
    try testing.expect(!single.isSplit());

    // Split tree should be split
    var v2: TestView = .{ .label = "B" };
    var tree2: TestTree = try TestTree.init(alloc, &v2);
    defer tree2.deinit();
    var split = try single.split(
        alloc,
        .root,
        .right,
        0.5,
        &tree2,
    );
    defer split.deinit();
    try testing.expect(split.isSplit());
}

test "SplitTree: empty tree" {
    const testing = std.testing;
    const alloc = testing.allocator;
    var t: TestTree = .empty;
    defer t.deinit();

    const str = try std.fmt.allocPrint(alloc, "{f}", .{t});
    defer alloc.free(str);
    try testing.expectEqualStrings(str,
        \\empty
    );
}

test "SplitTree: single node" {
    const testing = std.testing;
    const alloc = testing.allocator;
    var v: TestTree.View = .{ .label = "A" };
    var t: TestTree = try .init(alloc, &v);
    defer t.deinit();

    const str = try std.fmt.allocPrint(alloc, "{f}", .{std.fmt.alt(t, .formatDiagram)});
    defer alloc.free(str);
    try testing.expectEqualStrings(str,
        \\+---+
        \\| A |
        \\+---+
        \\
    );
}

/// T3779: `depth` nested right-splits, each one halving the newest pane -
/// the shape a script makes by running `+split` on the same pane again and
/// again. Returns the formatted tree (`{f}`: diagram, then text).
fn formatNestedSplits(alloc: Allocator, depth: usize) ![]u8 {
    const labels = [_][]const u8{
        "0",  "1",  "2",  "3",  "4",  "5",  "6",  "7",  "8",  "9",  "10",
        "11", "12", "13", "14", "15", "16", "17", "18", "19", "20", "21",
        "22", "23", "24", "25",
    };
    std.debug.assert(depth < labels.len);
    var views: [labels.len]TestView = undefined;
    for (&views, labels) |*v, l| v.* = .{ .label = l };

    var cur: TestTree = try .init(alloc, &views[0]);
    defer cur.deinit();
    for (1..depth + 1) |i| {
        const at: TestTree.Node.Handle = handle: {
            for (cur.nodes, 0..) |node, h| switch (node) {
                .leaf => |v| if (std.mem.eql(u8, v.label, labels[i - 1])) break :handle @enumFromInt(h),
                .split => {},
            };
            return error.TestUnexpectedResult;
        };
        var leaf: TestTree = try .init(alloc, &views[i]);
        defer leaf.deinit();
        const next = try cur.split(alloc, at, .right, 0.5, &leaf);
        cur.deinit();
        cur = next;
    }
    return std.fmt.allocPrint(alloc, "{f}", .{cur});
}

test "SplitTree: format survives a deep split tree (T3779)" {
    const testing = std.testing;
    const alloc = testing.allocator;

    // Shallow: the diagram is still drawn ahead of the text.
    {
        const str = try formatNestedSplits(alloc, 4);
        defer alloc.free(str);
        try testing.expect(std.mem.startsWith(u8, str, "+"));
        try testing.expect(std.mem.indexOf(u8, str, "leaf: 4") != null);
    }

    // Deep: the smallest pane is 2^-20 of the window. Scaling it up to one
    // cell overflowed f16 to infinity and `@intFromFloat` panicked - the
    // Linux app's debug log of every new split took the whole app down at
    // the 16th nested split. Now the diagram is skipped and the text stays.
    {
        const str = try formatNestedSplits(alloc, 20);
        defer alloc.free(str);
        try testing.expect(!std.mem.startsWith(u8, str, "+"));
        try testing.expect(std.mem.startsWith(u8, str, "split"));
        try testing.expect(std.mem.indexOf(u8, str, "leaf: 20") != null);
        try testing.expect(std.mem.indexOf(u8, str, "leaf: 0") != null);
    }
}

test "SplitTree: split horizontal" {
    const testing = std.testing;
    const alloc = testing.allocator;

    var v1: TestTree.View = .{ .label = "A" };
    var t1: TestTree = try .init(alloc, &v1);
    defer t1.deinit();
    var v2: TestTree.View = .{ .label = "B" };
    var t2: TestTree = try .init(alloc, &v2);
    defer t2.deinit();
    var t3 = try t1.split(
        alloc,
        .root, // at root
        .right, // split right
        0.5,
        &t2, // insert t2
    );
    defer t3.deinit();

    {
        const str = try std.fmt.allocPrint(alloc, "{f}", .{t3});
        defer alloc.free(str);
        try testing.expectEqualStrings(str,
            \\+---++---+
            \\| A || B |
            \\+---++---+
            \\split (layout: horizontal, ratio: 0.50)
            \\  leaf: A
            \\  leaf: B
            \\
        );
    }

    // Split right at B
    var vC: TestTree.View = .{ .label = "C" };
    var tC: TestTree = try .init(alloc, &vC);
    defer tC.deinit();
    var it = t3.iterator();
    var t4 = try t3.split(
        alloc,
        while (it.next()) |entry| {
            if (std.mem.eql(u8, entry.view.label, "B")) {
                break entry.handle;
            }
        } else return error.NotFound,
        .right,
        0.5,
        &tC,
    );
    defer t4.deinit();

    {
        const str = try std.fmt.allocPrint(alloc, "{f}", .{t4});
        defer alloc.free(str);
        try testing.expectEqualStrings(str,
            \\+--------++---++---+
            \\|    A   || B || C |
            \\+--------++---++---+
            \\split (layout: horizontal, ratio: 0.50)
            \\  leaf: A
            \\  split (layout: horizontal, ratio: 0.50)
            \\    leaf: B
            \\    leaf: C
            \\
        );
    }

    // Split right at C
    var vD: TestTree.View = .{ .label = "D" };
    var tD: TestTree = try .init(alloc, &vD);
    defer tD.deinit();
    it = t4.iterator();
    var t5 = try t4.split(
        alloc,
        while (it.next()) |entry| {
            if (std.mem.eql(u8, entry.view.label, "C")) {
                break entry.handle;
            }
        } else return error.NotFound,
        .right,
        0.5,
        &tD,
    );
    defer t5.deinit();

    {
        const str = try std.fmt.allocPrint(alloc, "{f}", .{t5});
        defer alloc.free(str);
        try testing.expectEqualStrings(
            \\+------------------++--------++---++---+
            \\|         A        ||    B   || C || D |
            \\+------------------++--------++---++---+
            \\split (layout: horizontal, ratio: 0.50)
            \\  leaf: A
            \\  split (layout: horizontal, ratio: 0.50)
            \\    leaf: B
            \\    split (layout: horizontal, ratio: 0.50)
            \\      leaf: C
            \\      leaf: D
            \\
        , str);
    }

    // Find "previous" from D back.
    {
        var current: u8 = 'D';
        while (current != 'A') : (current -= 1) {
            it = t5.iterator();
            const handle = t5.previous(
                while (it.next()) |entry| {
                    if (std.mem.eql(u8, entry.view.label, &.{current})) {
                        break entry.handle;
                    }
                } else return error.NotFound,
            ).?;

            const entry = t5.nodes[handle.idx()].leaf;
            try testing.expectEqualStrings(
                entry.label,
                &.{current - 1},
            );
        }

        it = t5.iterator();
        try testing.expect(t5.previous(
            while (it.next()) |entry| {
                if (std.mem.eql(u8, entry.view.label, &.{current})) {
                    break entry.handle;
                }
            } else return error.NotFound,
        ) == null);
    }

    // Find "next" from A forward.
    {
        var current: u8 = 'A';
        while (current != 'D') : (current += 1) {
            it = t5.iterator();
            const handle = t5.next(
                while (it.next()) |entry| {
                    if (std.mem.eql(u8, entry.view.label, &.{current})) {
                        break entry.handle;
                    }
                } else return error.NotFound,
            ).?;

            const entry = t5.nodes[handle.idx()].leaf;
            try testing.expectEqualStrings(
                entry.label,
                &.{current + 1},
            );
        }

        it = t5.iterator();
        try testing.expect(t5.next(
            while (it.next()) |entry| {
                if (std.mem.eql(u8, entry.view.label, &.{current})) {
                    break entry.handle;
                }
            } else return error.NotFound,
        ) == null);
    }
}

test "SplitTree: split vertical" {
    const testing = std.testing;
    const alloc = testing.allocator;

    var v1: TestTree.View = .{ .label = "A" };
    var t1: TestTree = try .init(alloc, &v1);
    defer t1.deinit();
    var v2: TestTree.View = .{ .label = "B" };
    var t2: TestTree = try .init(alloc, &v2);
    defer t2.deinit();

    var t3 = try t1.split(
        alloc,
        .root, // at root
        .down, // split down
        0.5,
        &t2, // insert t2
    );
    defer t3.deinit();

    const str = try std.fmt.allocPrint(alloc, "{f}", .{std.fmt.alt(t3, .formatDiagram)});
    defer alloc.free(str);
    try testing.expectEqualStrings(str,
        \\+---+
        \\| A |
        \\+---+
        \\+---+
        \\| B |
        \\+---+
        \\
    );
}

test "SplitTree: split horizontal with zero ratio" {
    const testing = std.testing;
    const alloc = testing.allocator;

    var v1: TestTree.View = .{ .label = "A" };
    var t1: TestTree = try .init(alloc, &v1);
    defer t1.deinit();
    var v2: TestTree.View = .{ .label = "B" };
    var t2: TestTree = try .init(alloc, &v2);
    defer t2.deinit();

    // A | B horizontal
    var splitAB = try t1.split(
        alloc,
        .root, // at root
        .right, // split right
        0,
        &t2, // insert t2
    );
    defer splitAB.deinit();
    const split = splitAB;

    {
        const str = try std.fmt.allocPrint(alloc, "{f}", .{std.fmt.alt(split, .formatDiagram)});
        defer alloc.free(str);
        try testing.expectEqualStrings(str,
            \\+---+
            \\| B |
            \\+---+
            \\
        );
    }
}

test "SplitTree: split vertical with zero ratio" {
    const testing = std.testing;
    const alloc = testing.allocator;

    var v1: TestTree.View = .{ .label = "A" };
    var t1: TestTree = try .init(alloc, &v1);
    defer t1.deinit();
    var v2: TestTree.View = .{ .label = "B" };
    var t2: TestTree = try .init(alloc, &v2);
    defer t2.deinit();

    // A | B horizontal
    var splitAB = try t1.split(
        alloc,
        .root, // at root
        .down, // split right
        0,
        &t2, // insert t2
    );
    defer splitAB.deinit();
    const split = splitAB;

    {
        const str = try std.fmt.allocPrint(alloc, "{f}", .{std.fmt.alt(split, .formatDiagram)});
        defer alloc.free(str);
        try testing.expectEqualStrings(str,
            \\+---+
            \\| B |
            \\+---+
            \\
        );
    }
}

test "SplitTree: split horizontal with full width" {
    const testing = std.testing;
    const alloc = testing.allocator;

    var v1: TestTree.View = .{ .label = "A" };
    var t1: TestTree = try .init(alloc, &v1);
    defer t1.deinit();
    var v2: TestTree.View = .{ .label = "B" };
    var t2: TestTree = try .init(alloc, &v2);
    defer t2.deinit();

    // A | B horizontal
    var splitAB = try t1.split(
        alloc,
        .root, // at root
        .right, // split right
        1,
        &t2, // insert t2
    );
    defer splitAB.deinit();
    const split = splitAB;

    {
        const str = try std.fmt.allocPrint(alloc, "{f}", .{std.fmt.alt(split, .formatDiagram)});
        defer alloc.free(str);
        try testing.expectEqualStrings(str,
            \\+---+
            \\| A |
            \\+---+
            \\
        );
    }
}

test "SplitTree: split vertical with full width" {
    const testing = std.testing;
    const alloc = testing.allocator;

    var v1: TestTree.View = .{ .label = "A" };
    var t1: TestTree = try .init(alloc, &v1);
    defer t1.deinit();
    var v2: TestTree.View = .{ .label = "B" };
    var t2: TestTree = try .init(alloc, &v2);
    defer t2.deinit();

    // A | B horizontal
    var splitAB = try t1.split(
        alloc,
        .root, // at root
        .down, // split right
        1,
        &t2, // insert t2
    );
    defer splitAB.deinit();
    const split = splitAB;

    {
        const str = try std.fmt.allocPrint(alloc, "{f}", .{std.fmt.alt(split, .formatDiagram)});
        defer alloc.free(str);
        try testing.expectEqualStrings(str,
            \\+---+
            \\| A |
            \\+---+
            \\
        );
    }
}

test "SplitTree: remove leaf" {
    const testing = std.testing;
    const alloc = testing.allocator;

    var v1: TestTree.View = .{ .label = "A" };
    var t1: TestTree = try .init(alloc, &v1);
    defer t1.deinit();
    var v2: TestTree.View = .{ .label = "B" };
    var t2: TestTree = try .init(alloc, &v2);
    defer t2.deinit();
    var t3 = try t1.split(
        alloc,
        .root, // at root
        .right, // split right
        0.5,
        &t2, // insert t2
    );
    defer t3.deinit();

    // Remove "A"
    var it = t3.iterator();
    var t4 = try t3.remove(
        alloc,
        while (it.next()) |entry| {
            if (std.mem.eql(u8, entry.view.label, "A")) {
                break entry.handle;
            }
        } else return error.NotFound,
    );
    defer t4.deinit();

    const str = try std.fmt.allocPrint(alloc, "{f}", .{std.fmt.alt(t4, .formatDiagram)});
    defer alloc.free(str);
    try testing.expectEqualStrings(str,
        \\+---+
        \\| B |
        \\+---+
        \\
    );
}

test "SplitTree: split twice, remove intermediary" {
    const testing = std.testing;
    const alloc = testing.allocator;

    var v1: TestTree.View = .{ .label = "A" };
    var t1: TestTree = try .init(alloc, &v1);
    defer t1.deinit();
    var v2: TestTree.View = .{ .label = "B" };
    var t2: TestTree = try .init(alloc, &v2);
    defer t2.deinit();
    var v3: TestTree.View = .{ .label = "C" };
    var t3: TestTree = try .init(alloc, &v3);
    defer t3.deinit();

    // A | B horizontal.
    var split1 = try t1.split(
        alloc,
        .root, // at root
        .right, // split right
        0.5,
        &t2, // insert t2
    );
    defer split1.deinit();

    // Insert C below that.
    var split2 = try split1.split(
        alloc,
        .root, // at root
        .down, // split down
        0.5,
        &t3, // insert t3
    );
    defer split2.deinit();

    {
        const str = try std.fmt.allocPrint(alloc, "{f}", .{std.fmt.alt(split2, .formatDiagram)});
        defer alloc.free(str);
        try testing.expectEqualStrings(str,
            \\+---++---+
            \\| A || B |
            \\+---++---+
            \\+--------+
            \\|    C   |
            \\+--------+
            \\
        );
    }

    // Remove "B"
    var it = split2.iterator();
    var split3 = try split2.remove(
        alloc,
        while (it.next()) |entry| {
            if (std.mem.eql(u8, entry.view.label, "B")) {
                break entry.handle;
            }
        } else return error.NotFound,
    );
    defer split3.deinit();

    {
        const str = try std.fmt.allocPrint(alloc, "{f}", .{std.fmt.alt(split3, .formatDiagram)});
        defer alloc.free(str);
        try testing.expectEqualStrings(str,
            \\+---+
            \\| A |
            \\+---+
            \\+---+
            \\| C |
            \\+---+
            \\
        );
    }

    // Remove every node from split2 (our most complex one), which should
    // never crash. We don't test the result is correct, this just verifies
    // we don't hit any assertion failures.
    for (0..split2.nodes.len) |i| {
        var t = try split2.remove(alloc, @enumFromInt(i));
        t.deinit();
    }
}

test "SplitTree: spatial goto" {
    const testing = std.testing;
    const alloc = testing.allocator;

    var v1: TestTree.View = .{ .label = "A" };
    var t1: TestTree = try .init(alloc, &v1);
    defer t1.deinit();
    var v2: TestTree.View = .{ .label = "B" };
    var t2: TestTree = try .init(alloc, &v2);
    defer t2.deinit();
    var v3: TestTree.View = .{ .label = "C" };
    var t3: TestTree = try .init(alloc, &v3);
    defer t3.deinit();
    var v4: TestTree.View = .{ .label = "D" };
    var t4: TestTree = try .init(alloc, &v4);
    defer t4.deinit();

    // A | B horizontal
    var splitAB = try t1.split(
        alloc,
        .root, // at root
        .right, // split right
        0.5,
        &t2, // insert t2
    );
    defer splitAB.deinit();

    // A | C vertical
    var splitAC = try splitAB.split(
        alloc,
        at: {
            var it = splitAB.iterator();
            break :at while (it.next()) |entry| {
                if (std.mem.eql(u8, entry.view.label, "A")) {
                    break entry.handle;
                }
            } else return error.NotFound;
        },
        .down, // split down
        0.8,
        &t3, // insert t3
    );
    defer splitAC.deinit();

    // B | D vertical
    var splitBD = try splitAC.split(
        alloc,
        at: {
            var it = splitAB.iterator();
            break :at while (it.next()) |entry| {
                if (std.mem.eql(u8, entry.view.label, "B")) {
                    break entry.handle;
                }
            } else return error.NotFound;
        },
        .down, // split down
        0.3,
        &t4, // insert t4
    );
    defer splitBD.deinit();
    const split = splitBD;

    {
        const str = try std.fmt.allocPrint(alloc, "{f}", .{std.fmt.alt(split, .formatDiagram)});
        defer alloc.free(str);
        try testing.expectEqualStrings(str,
            \\+---++---+
            \\|   || B |
            \\|   |+---+
            \\|   |+---+
            \\| A ||   |
            \\|   ||   |
            \\|   ||   |
            \\|   || D |
            \\+---+|   |
            \\+---+|   |
            \\| C ||   |
            \\+---++---+
            \\
        );
    }

    // Spatial C => right
    {
        const target = (try split.goto(
            alloc,
            from: {
                var it = split.iterator();
                break :from while (it.next()) |entry| {
                    if (std.mem.eql(u8, entry.view.label, "C")) {
                        break entry.handle;
                    }
                } else return error.NotFound;
            },
            .{ .spatial = .right },
        )).?;
        const view = split.nodes[target.idx()].leaf;
        try testing.expectEqualStrings(view.label, "D");
    }

    // Spatial D => left
    {
        const target = (try split.goto(
            alloc,
            from: {
                var it = split.iterator();
                break :from while (it.next()) |entry| {
                    if (std.mem.eql(u8, entry.view.label, "D")) {
                        break entry.handle;
                    }
                } else return error.NotFound;
            },
            .{ .spatial = .left },
        )).?;
        const view = split.nodes[target.idx()].leaf;
        try testing.expectEqualStrings("A", view.label);
    }

    // Spatial A => left (wrapped)
    {
        const target = (try split.goto(
            alloc,
            from: {
                var it = split.iterator();
                break :from while (it.next()) |entry| {
                    if (std.mem.eql(u8, entry.view.label, "A")) {
                        break entry.handle;
                    }
                } else return error.NotFound;
            },
            .{ .spatial = .left },
        )).?;
        const view = split.nodes[target.idx()].leaf;
        try testing.expectEqualStrings("B", view.label);
    }

    // Spatial B => right (wrapped)
    {
        const target = (try split.goto(
            alloc,
            from: {
                var it = split.iterator();
                break :from while (it.next()) |entry| {
                    if (std.mem.eql(u8, entry.view.label, "B")) {
                        break entry.handle;
                    }
                } else return error.NotFound;
            },
            .{ .spatial = .right },
        )).?;
        const view = split.nodes[target.idx()].leaf;
        try testing.expectEqualStrings("A", view.label);
    }

    // Spatial C => down (wrapped)
    {
        const target = (try split.goto(
            alloc,
            from: {
                var it = split.iterator();
                break :from while (it.next()) |entry| {
                    if (std.mem.eql(u8, entry.view.label, "C")) {
                        break entry.handle;
                    }
                } else return error.NotFound;
            },
            .{ .spatial = .down },
        )).?;
        const view = split.nodes[target.idx()].leaf;
        try testing.expectEqualStrings("A", view.label);
    }

    // Equalize
    var equal = try split.equalize(alloc);
    defer equal.deinit();

    {
        const str = try std.fmt.allocPrint(alloc, "{f}", .{std.fmt.alt(equal, .formatDiagram)});
        defer alloc.free(str);
        try testing.expectEqualStrings(str,
            \\+---++---+
            \\| A || B |
            \\+---++---+
            \\+---++---+
            \\| C || D |
            \\+---++---+
            \\
        );
    }
}

test "SplitTree: equalizeOnly evens one direction and keeps the other" {
    // Mac `equalizedInOneDirectionKeepsTheOther` (6362115c8): A | (B / C)
    // with A made narrow and B's row made short.
    const testing = std.testing;
    const alloc = testing.allocator;

    var v1: TestTree.View = .{ .label = "A" };
    var t1: TestTree = try .init(alloc, &v1);
    defer t1.deinit();
    var v2: TestTree.View = .{ .label = "B" };
    var t2: TestTree = try .init(alloc, &v2);
    defer t2.deinit();
    var v3: TestTree.View = .{ .label = "C" };
    var t3: TestTree = try .init(alloc, &v3);
    defer t3.deinit();

    var row = try t1.split(alloc, .root, .right, 0.5, &t2);
    defer row.deinit();
    var tree = try row.split(alloc, leaf: {
        var it = row.iterator();
        break :leaf while (it.next()) |e| {
            if (std.mem.eql(u8, e.view.label, "B")) break e.handle;
        } else return error.NotFound;
    }, .down, 0.5, &t3);
    defer tree.deinit();

    const Ratios = struct { h: f16, v: f16 };
    const ratios = struct {
        fn of(t: *const TestTree) Ratios {
            var r: Ratios = .{ .h = -1, .v = -1 };
            for (t.nodes) |n| switch (n) {
                .leaf => {},
                .split => |s| switch (s.layout) {
                    .horizontal => r.h = s.ratio,
                    .vertical => r.v = s.ratio,
                },
            };
            return r;
        }
    }.of;
    for (tree.nodes, 0..) |n, i| switch (n) {
        .leaf => {},
        .split => |s| tree.resizeInPlace(@enumFromInt(i), switch (s.layout) {
            .horizontal => 0.2,
            .vertical => 0.8,
        }),
    };

    var heights = try tree.equalizeOnly(alloc, .vertical);
    defer heights.deinit();
    try testing.expectApproxEqAbs(@as(f16, 0.2), ratios(&heights).h, 0.001);
    try testing.expectApproxEqAbs(@as(f16, 0.5), ratios(&heights).v, 0.001);

    // The column counts as one pane across a horizontal divider, so A and
    // the column come out half and half, as on Mac.
    var widths = try tree.equalizeOnly(alloc, .horizontal);
    defer widths.deinit();
    try testing.expectApproxEqAbs(@as(f16, 0.5), ratios(&widths).h, 0.001);
    try testing.expectApproxEqAbs(@as(f16, 0.8), ratios(&widths).v, 0.001);

    // No direction: both even out, the same as `equalize`.
    var both = try tree.equalizeOnly(alloc, null);
    defer both.deinit();
    try testing.expectApproxEqAbs(@as(f16, 0.5), ratios(&both).h, 0.001);
    try testing.expectApproxEqAbs(@as(f16, 0.5), ratios(&both).v, 0.001);
}

test "SplitTree: equalizeOnly gives three panes in a row thirds" {
    // The Windows double-click used to set only the hit split to 0.5,
    // which for A | B | C gave 50/25/25.
    const testing = std.testing;
    const alloc = testing.allocator;

    var v1: TestTree.View = .{ .label = "A" };
    var t1: TestTree = try .init(alloc, &v1);
    defer t1.deinit();
    var v2: TestTree.View = .{ .label = "B" };
    var t2: TestTree = try .init(alloc, &v2);
    defer t2.deinit();
    var v3: TestTree.View = .{ .label = "C" };
    var t3: TestTree = try .init(alloc, &v3);
    defer t3.deinit();

    var ab = try t1.split(alloc, .root, .right, 0.5, &t2);
    defer ab.deinit();
    var abc = try ab.split(alloc, leaf: {
        var it = ab.iterator();
        break :leaf while (it.next()) |e| {
            if (std.mem.eql(u8, e.view.label, "B")) break e.handle;
        } else return error.NotFound;
    }, .right, 0.5, &t3);
    defer abc.deinit();

    var eq = try abc.equalizeOnly(alloc, .horizontal);
    defer eq.deinit();
    const str = try std.fmt.allocPrint(alloc, "{f}", .{std.fmt.alt(eq, .formatDiagram)});
    defer alloc.free(str);
    try testing.expectEqualStrings(
        \\+---++---++---+
        \\| A || B || C |
        \\+---++---++---+
        \\
    , str);
}

test "SplitTree: resize" {
    const testing = std.testing;
    const alloc = testing.allocator;

    var v1: TestTree.View = .{ .label = "A" };
    var t1: TestTree = try .init(alloc, &v1);
    defer t1.deinit();
    var v2: TestTree.View = .{ .label = "B" };
    var t2: TestTree = try .init(alloc, &v2);
    defer t2.deinit();

    // A | B horizontal
    var split = try t1.split(
        alloc,
        .root, // at root
        .right, // split right
        0.5,
        &t2, // insert t2
    );
    defer split.deinit();

    {
        const str = try std.fmt.allocPrint(alloc, "{f}", .{std.fmt.alt(split, .formatDiagram)});
        defer alloc.free(str);
        try testing.expectEqualStrings(str,
            \\+---++---+
            \\| A || B |
            \\+---++---+
            \\
        );
    }

    // Resize
    {
        var resized = try split.resize(
            alloc,
            at: {
                var it = split.iterator();
                break :at while (it.next()) |entry| {
                    if (std.mem.eql(u8, entry.view.label, "B")) {
                        break entry.handle;
                    }
                } else return error.NotFound;
            },
            .horizontal, // resize right
            0.25,
        );
        defer resized.deinit();
        const str = try std.fmt.allocPrint(alloc, "{f}", .{std.fmt.alt(resized, .formatDiagram)});
        defer alloc.free(str);
        try testing.expectEqualStrings(str,
            \\+-------------++---+
            \\|      A      || B |
            \\+-------------++---+
            \\
        );
    }

    // Resize the other direction (negative ratio)
    {
        var resized = try split.resize(
            alloc,
            at: {
                var it = split.iterator();
                break :at while (it.next()) |entry| {
                    if (std.mem.eql(u8, entry.view.label, "B")) {
                        break entry.handle;
                    }
                } else return error.NotFound;
            },
            .horizontal, // resize left
            -0.25,
        );
        defer resized.deinit();
        const str = try std.fmt.allocPrint(alloc, "{f}", .{std.fmt.alt(resized, .formatDiagram)});
        defer alloc.free(str);
        try testing.expectEqualStrings(str,
            \\+---++-------------+
            \\| A ||      B      |
            \\+---++-------------+
            \\
        );
    }
}

test "SplitTree: nearestSplit picks the ancestor whose divider is on that axis" {
    const testing = std.testing;
    const alloc = testing.allocator;

    // A | (B / C): a horizontal root over a vertical nested split. From C,
    // a vertical resize must find the nested split and a horizontal one must
    // walk past it to the root — which is the node the win32 keyboard path
    // then solves against its OWN region (T1129).
    var v1: TestTree.View = .{ .label = "A" };
    var t1: TestTree = try .init(alloc, &v1);
    defer t1.deinit();
    var v2: TestTree.View = .{ .label = "B" };
    var t2: TestTree = try .init(alloc, &v2);
    defer t2.deinit();
    var v3: TestTree.View = .{ .label = "C" };
    var t3: TestTree = try .init(alloc, &v3);
    defer t3.deinit();

    var ab = try t1.split(alloc, .root, .right, 0.5, &t2);
    defer ab.deinit();
    const b_handle = at: {
        var it = ab.iterator();
        break :at while (it.next()) |entry| {
            if (std.mem.eql(u8, entry.view.label, "B")) break entry.handle;
        } else return error.NotFound;
    };
    var tree = try ab.split(alloc, b_handle, .down, 0.5, &t3);
    defer tree.deinit();

    const c_handle = at: {
        var it = tree.iterator();
        break :at while (it.next()) |entry| {
            if (std.mem.eql(u8, entry.view.label, "C")) break entry.handle;
        } else return error.NotFound;
    };

    const vertical = tree.nearestSplit(.vertical, c_handle) orelse
        return error.NotFound;
    try testing.expectEqual(TestTree.Split.Layout.vertical, tree.nodes[vertical.idx()].split.layout);

    const horizontal = tree.nearestSplit(.horizontal, c_handle) orelse
        return error.NotFound;
    try testing.expectEqual(TestTree.Node.Handle.root, horizontal);

    // An empty tree has no split to find, and neither does a lone leaf.
    const empty: TestTree = .empty;
    try testing.expectEqual(@as(?TestTree.Node.Handle, null), empty.nearestSplit(.horizontal, .root));
    try testing.expectEqual(@as(?TestTree.Node.Handle, null), t1.nearestSplit(.horizontal, .root));
}

test "SplitTree: clone empty tree" {
    const testing = std.testing;
    const alloc = testing.allocator;
    var t: TestTree = .empty;
    defer t.deinit();

    var t2 = try t.clone(alloc);
    defer t2.deinit();

    {
        const str = try std.fmt.allocPrint(alloc, "{f}", .{t2});
        defer alloc.free(str);
        try testing.expectEqualStrings(str,
            \\empty
        );
    }
}

test "SplitTree: zoom" {
    const testing = std.testing;
    const alloc = testing.allocator;

    var v1: TestTree.View = .{ .label = "A" };
    var t1: TestTree = try .init(alloc, &v1);
    defer t1.deinit();
    var v2: TestTree.View = .{ .label = "B" };
    var t2: TestTree = try .init(alloc, &v2);
    defer t2.deinit();

    // A | B horizontal
    var split = try t1.split(
        alloc,
        .root, // at root
        .right, // split right
        0.5,
        &t2, // insert t2
    );
    defer split.deinit();
    split.zoom(at: {
        var it = split.iterator();
        break :at while (it.next()) |entry| {
            if (std.mem.eql(u8, entry.view.label, "B")) {
                break entry.handle;
            }
        } else return error.NotFound;
    });

    {
        const str = try std.fmt.allocPrint(alloc, "{f}", .{std.fmt.alt(split, .formatText)});
        defer alloc.free(str);
        try testing.expectEqualStrings(str,
            \\split (layout: horizontal, ratio: 0.50)
            \\  leaf: A
            \\  (zoomed) leaf: B
            \\
        );
    }

    // Clone preserves zoom
    var clone = try split.clone(alloc);
    defer clone.deinit();

    {
        const str = try std.fmt.allocPrint(alloc, "{f}", .{std.fmt.alt(clone, .formatText)});
        defer alloc.free(str);
        try testing.expectEqualStrings(str,
            \\split (layout: horizontal, ratio: 0.50)
            \\  leaf: A
            \\  (zoomed) leaf: B
            \\
        );
    }
}

test "SplitTree: split resets zoom" {
    const testing = std.testing;
    const alloc = testing.allocator;

    var v1: TestTree.View = .{ .label = "A" };
    var t1: TestTree = try .init(alloc, &v1);
    defer t1.deinit();
    var v2: TestTree.View = .{ .label = "B" };
    var t2: TestTree = try .init(alloc, &v2);
    defer t2.deinit();

    // Zoom A
    t1.zoom(at: {
        var it = t1.iterator();
        break :at while (it.next()) |entry| {
            if (std.mem.eql(u8, entry.view.label, "A")) {
                break entry.handle;
            }
        } else return error.NotFound;
    });

    // A | B horizontal
    var split = try t1.split(
        alloc,
        .root, // at root
        .right, // split right
        0.5,
        &t2, // insert t2
    );
    defer split.deinit();

    {
        const str = try std.fmt.allocPrint(alloc, "{f}", .{std.fmt.alt(split, .formatText)});
        defer alloc.free(str);
        try testing.expectEqualStrings(str,
            \\split (layout: horizontal, ratio: 0.50)
            \\  leaf: A
            \\  leaf: B
            \\
        );
    }
}

test "SplitTree: remove and zoom" {
    const testing = std.testing;
    const alloc = testing.allocator;

    var v1: TestTree.View = .{ .label = "A" };
    var t1: TestTree = try .init(alloc, &v1);
    defer t1.deinit();
    var v2: TestTree.View = .{ .label = "B" };
    var t2: TestTree = try .init(alloc, &v2);
    defer t2.deinit();

    // A | B horizontal
    var split = try t1.split(
        alloc,
        .root, // at root
        .right, // split right
        0.5,
        &t2, // insert t2
    );
    defer split.deinit();
    split.zoom(at: {
        var it = split.iterator();
        break :at while (it.next()) |entry| {
            if (std.mem.eql(u8, entry.view.label, "A")) {
                break entry.handle;
            }
        } else return error.NotFound;
    });

    // Remove A, should unzoom
    {
        var removed = try split.remove(
            alloc,
            at: {
                var it = split.iterator();
                break :at while (it.next()) |entry| {
                    if (std.mem.eql(u8, entry.view.label, "A")) {
                        break entry.handle;
                    }
                } else return error.NotFound;
            },
        );
        defer removed.deinit();
        try testing.expect(removed.zoomed == null);

        const str = try std.fmt.allocPrint(alloc, "{f}", .{std.fmt.alt(removed, .formatText)});
        defer alloc.free(str);
        try testing.expectEqualStrings(str,
            \\leaf: B
            \\
        );
    }

    // Remove B, should keep zoom
    {
        var removed = try split.remove(
            alloc,
            at: {
                var it = split.iterator();
                break :at while (it.next()) |entry| {
                    if (std.mem.eql(u8, entry.view.label, "B")) {
                        break entry.handle;
                    }
                } else return error.NotFound;
            },
        );
        defer removed.deinit();

        const str = try std.fmt.allocPrint(alloc, "{f}", .{std.fmt.alt(removed, .formatText)});
        defer alloc.free(str);
        try testing.expectEqualStrings(str,
            \\(zoomed) leaf: A
            \\
        );
    }
}

test "SplitTree: replaceLeaf swaps one leaf and leaves the rest of the tree alone" {
    const testing = std.testing;
    const alloc = testing.allocator;

    // A | (B | C), so the replaced leaf has a sibling on both sides of it.
    var vA: TestTree.View = .{ .label = "A" };
    var t1: TestTree = try .init(alloc, &vA);
    defer t1.deinit();
    var vB: TestTree.View = .{ .label = "B" };
    var t2: TestTree = try .init(alloc, &vB);
    defer t2.deinit();
    var ab = try t1.split(alloc, .root, .right, 0.5, &t2);
    defer ab.deinit();
    var vC: TestTree.View = .{ .label = "C" };
    var t3: TestTree = try .init(alloc, &vC);
    defer t3.deinit();
    var abc = try ab.split(alloc, handleOf(&ab, "B") orelse return error.NotFound, .down, 0.25, &t3);
    defer abc.deinit();

    // Zoom something OTHER than the replaced leaf: the zoom rides on a handle,
    // and the whole point of an edit-in-place is that handles do not move.
    abc.zoom(handleOf(&abc, "C") orelse return error.NotFound);

    var vZ: TestTree.View = .{ .label = "Z" };
    var replaced = try abc.replaceLeaf(
        alloc,
        handleOf(&abc, "B") orelse return error.NotFound,
        &vZ,
    );
    defer replaced.deinit();

    // Same shape, same ratios, same zoom — only B became Z. (The surviving
    // views are still the same LEAVES; `testing.allocator` is what proves the
    // reference accounting balanced, since a survivor freed here or a
    // replacement never freed would both show up as a leak.)
    try testing.expect(replaced.zoomed != null);
    const str = try std.fmt.allocPrint(alloc, "{f}", .{std.fmt.alt(replaced, .formatText)});
    defer alloc.free(str);
    try testing.expectEqualStrings(str,
        \\split (layout: horizontal, ratio: 0.50)
        \\  leaf: A
        \\  split (layout: vertical, ratio: 0.25)
        \\    leaf: Z
        \\    (zoomed) leaf: C
        \\
    );
}

// T538: the labels a `nearestLeaf` test treats as "a pane that can answer"
// (a terminal) are the ones starting with `t`; `v` is a viewer, which cannot.
fn isTerminalLabel(view: *TestTree.View) bool {
    return view.label.len > 0 and view.label[0] == 't';
}

test "SplitTree: nearestLeaf finds the adjacent match, not the first in order" {
    const testing = std.testing;
    const alloc = testing.allocator;

    // t1 | (v | t2): from v, BOTH terminals are reachable, and the answer
    // must be the one it shares a divider with.
    var v1: TestTree.View = .{ .label = "t1" };
    var tree1: TestTree = try .init(alloc, &v1);
    defer tree1.deinit();
    var vv: TestTree.View = .{ .label = "v" };
    var tree2: TestTree = try .init(alloc, &vv);
    defer tree2.deinit();
    var pair = try tree1.split(alloc, .root, .right, 0.5, &tree2);
    defer pair.deinit();
    var v2: TestTree.View = .{ .label = "t2" };
    var tree3: TestTree = try .init(alloc, &v2);
    defer tree3.deinit();
    var trio = try pair.split(
        alloc,
        handleOf(&pair, "v") orelse return error.NotFound,
        .right,
        0.5,
        &tree3,
    );
    defer trio.deinit();

    const near = trio.nearestLeaf(
        handleOf(&trio, "v") orelse return error.NotFound,
        isTerminalLabel,
    ) orelse return error.NotFound;
    try testing.expectEqualStrings("t2", near.label);
}

test "SplitTree: nearestLeaf enters a sibling subtree from the facing side" {
    const testing = std.testing;
    const alloc = testing.allocator;

    // (t1 | t2) | v: from v, the sibling subtree holds both terminals, and
    // the one against the divider is t2.
    var v1: TestTree.View = .{ .label = "t1" };
    var tree1: TestTree = try .init(alloc, &v1);
    defer tree1.deinit();
    var v2: TestTree.View = .{ .label = "t2" };
    var tree2: TestTree = try .init(alloc, &v2);
    defer tree2.deinit();
    var pair = try tree1.split(alloc, .root, .right, 0.5, &tree2);
    defer pair.deinit();
    var vv: TestTree.View = .{ .label = "v" };
    var tree3: TestTree = try .init(alloc, &vv);
    defer tree3.deinit();
    var trio = try pair.split(alloc, .root, .right, 0.5, &tree3);
    defer trio.deinit();

    const near = trio.nearestLeaf(
        handleOf(&trio, "v") orelse return error.NotFound,
        isTerminalLabel,
    ) orelse return error.NotFound;
    try testing.expectEqualStrings("t2", near.label);
}

test "SplitTree: nearestLeaf answers null when nothing matches" {
    const testing = std.testing;
    const alloc = testing.allocator;

    // A viewer-only window: there is no terminal to inherit from, and the
    // honest answer is "nobody", not the nearest leaf of the wrong kind.
    var v1: TestTree.View = .{ .label = "v1" };
    var tree1: TestTree = try .init(alloc, &v1);
    defer tree1.deinit();
    var v2: TestTree.View = .{ .label = "v2" };
    var tree2: TestTree = try .init(alloc, &v2);
    defer tree2.deinit();
    var pair = try tree1.split(alloc, .root, .right, 0.5, &tree2);
    defer pair.deinit();

    try testing.expect(pair.nearestLeaf(
        handleOf(&pair, "v2") orelse return error.NotFound,
        isTerminalLabel,
    ) == null);

    // And a single-leaf tree has no sibling to search at all.
    var only: TestTree.View = .{ .label = "v" };
    var single: TestTree = try .init(alloc, &only);
    defer single.deinit();
    try testing.expect(single.nearestLeaf(.root, isTerminalLabel) == null);
}

fn handleOf(tree: *const TestTree, label: []const u8) ?TestTree.Node.Handle {
    var it = tree.iterator();
    while (it.next()) |entry| {
        if (std.mem.eql(u8, entry.view.label, label)) return entry.handle;
    }
    return null;
}

// -------------------------------------------------------------------------
// Rearrange-mode mutations (T1529)
//
// Every one of these has to preserve LEAF IDENTITY: the rebuilt tree must
// hold the very same view, because that identity is the terminal's process
// and scrollback and the viewer's rendered page. A mutation that produced an
// equal-but-new leaf would silently restart everything on screen, which is
// why `IdentityTree` below asserts the pointer and the reference count rather
// than only the labels.
// -------------------------------------------------------------------------

/// The leaf labels in SCREEN order, comma separated, into `buf`.
fn leafOrder(tree: *const TestTree, buf: []u8) []const u8 {
    var len: usize = 0;
    var it = tree.leafIterator();
    while (it.next()) |entry| {
        if (len > 0) {
            buf[len] = ',';
            len += 1;
        }
        const label = entry.view.label;
        @memcpy(buf[len..][0..label.len], label);
        len += label.len;
    }
    return buf[0..len];
}

/// `A | B`, a horizontal split, over two views owned by the caller.
fn testPair(
    alloc: Allocator,
    a: *TestTree.View,
    b: *TestTree.View,
) Allocator.Error!TestTree {
    var ta: TestTree = try .init(alloc, a);
    defer ta.deinit();
    var tb: TestTree = try .init(alloc, b);
    defer tb.deinit();
    return try ta.split(alloc, .root, .right, 0.5, &tb);
}

test "SplitTree: insertAtTopLevel puts the view down a whole side (T1529)" {
    const testing = std.testing;
    const alloc = testing.allocator;
    var buf: [64]u8 = undefined;

    var a: TestTree.View = .{ .label = "A" };
    var b: TestTree.View = .{ .label = "B" };
    var c: TestTree.View = .{ .label = "C" };

    var pair = try testPair(alloc, &a, &b);
    defer pair.deinit();
    var leaf: TestTree = try .init(alloc, &c);
    defer leaf.deinit();

    // Left: a horizontal root split with C first, and the whole previous
    // tree untouched as the other child.
    {
        var result = try pair.insertAtTopLevel(alloc, .left, 0.5, &leaf);
        defer result.deinit();
        try testing.expect(result.nodes[0] == .split);
        try testing.expectEqual(
            TestTree.Split.Layout.horizontal,
            result.nodes[0].split.layout,
        );
        try testing.expectEqual(@as(f16, 0.5), result.nodes[0].split.ratio);
        try testing.expectEqualStrings("C,A,B", leafOrder(&result, &buf));
    }

    // Right: same layout, C last.
    {
        var result = try pair.insertAtTopLevel(alloc, .right, 0.5, &leaf);
        defer result.deinit();
        try testing.expectEqual(
            TestTree.Split.Layout.horizontal,
            result.nodes[0].split.layout,
        );
        try testing.expectEqualStrings("A,B,C", leafOrder(&result, &buf));
    }

    // Up is a VERTICAL split with C on the top branch. Getting this backwards
    // would put every "drop at the top of the window" pane at the bottom.
    {
        var result = try pair.insertAtTopLevel(alloc, .up, 0.5, &leaf);
        defer result.deinit();
        try testing.expectEqual(
            TestTree.Split.Layout.vertical,
            result.nodes[0].split.layout,
        );
        try testing.expectEqualStrings("C,A,B", leafOrder(&result, &buf));
    }

    // Down is vertical with C on the bottom branch.
    {
        var result = try pair.insertAtTopLevel(alloc, .down, 0.5, &leaf);
        defer result.deinit();
        try testing.expectEqual(
            TestTree.Split.Layout.vertical,
            result.nodes[0].split.layout,
        );
        try testing.expectEqualStrings("A,B,C", leafOrder(&result, &buf));
    }
}

test "SplitTree: a top-level insert wraps where a pane split nests (T1529)" {
    const testing = std.testing;
    const alloc = testing.allocator;

    // The distinction the window-edge drop exists for. Splitting pane B puts
    // C INSIDE the split that already holds B; a top-level insert puts C
    // beside the entire tree.
    var a: TestTree.View = .{ .label = "A" };
    var b: TestTree.View = .{ .label = "B" };
    var c: TestTree.View = .{ .label = "C" };

    var pair = try testPair(alloc, &a, &b);
    defer pair.deinit();
    var leaf: TestTree = try .init(alloc, &c);
    defer leaf.deinit();

    var nested = try pair.split(
        alloc,
        handleOf(&pair, "B") orelse return error.NotFound,
        .right,
        0.5,
        &leaf,
    );
    defer nested.deinit();
    var top = try pair.insertAtTopLevel(alloc, .right, 0.5, &leaf);
    defer top.deinit();

    // Nested: the root's right child is itself a split.
    try testing.expect(nested.nodes[nested.nodes[0].split.right.idx()] == .split);
    // Top level: the root's right child is C itself.
    const top_right = top.nodes[top.nodes[0].split.right.idx()];
    try testing.expect(top_right == .leaf);
    try testing.expectEqualStrings("C", top_right.leaf.label);
}

test "SplitTree: insertInGap puts the view between the divider's sides with a third (T2704)" {
    const testing = std.testing;
    const alloc = testing.allocator;
    var buf: [64]u8 = undefined;

    var a: TestTree.View = .{ .label = "A" };
    var b: TestTree.View = .{ .label = "B" };
    var c: TestTree.View = .{ .label = "C" };

    var pair = try testPair(alloc, &a, &b);
    defer pair.deinit();
    var leaf: TestTree = try .init(alloc, &c);
    defer leaf.deinit();

    var result = try pair.insertInGap(alloc, .root, 1.0 / 3.0, &leaf);
    defer result.deinit();
    try testing.expectEqualStrings("A,C,B", leafOrder(&result, &buf));

    // A keeps 2/3 of its half, and C | B splits the rest so C gets a third
    // of the whole and B the same 2/3 of its half that A kept.
    const outer = result.nodes[0].split;
    try testing.expectEqual(TestTree.Split.Layout.horizontal, outer.layout);
    try testing.expectApproxEqAbs(@as(f32, 1.0 / 3.0), @as(f32, outer.ratio), 0.002);
    const inner = result.nodes[outer.right.idx()].split;
    try testing.expectEqual(TestTree.Split.Layout.horizontal, inner.layout);
    try testing.expectApproxEqAbs(@as(f32, 0.5), @as(f32, inner.ratio), 0.002);
    try testing.expect(result.nodes[inner.left.idx()] == .leaf);
    try testing.expectEqualStrings("C", result.nodes[inner.left.idx()].leaf.label);
}

test "SplitTree: insertInGap keeps an uneven split's proportions (T2704)" {
    const testing = std.testing;
    const alloc = testing.allocator;
    var buf: [64]u8 = undefined;

    var a: TestTree.View = .{ .label = "A" };
    var b: TestTree.View = .{ .label = "B" };
    var c: TestTree.View = .{ .label = "C" };

    // A over B at 0.25, a vertical split.
    var ta: TestTree = try .init(alloc, &a);
    defer ta.deinit();
    var tb: TestTree = try .init(alloc, &b);
    defer tb.deinit();
    var pair = try ta.split(alloc, .root, .down, 0.25, &tb);
    defer pair.deinit();
    var leaf: TestTree = try .init(alloc, &c);
    defer leaf.deinit();

    var result = try pair.insertInGap(alloc, .root, 1.0 / 3.0, &leaf);
    defer result.deinit();
    try testing.expectEqualStrings("A,C,B", leafOrder(&result, &buf));

    const outer = result.nodes[0].split;
    try testing.expectEqual(TestTree.Split.Layout.vertical, outer.layout);
    // A: 0.25 * 2/3 = 1/6 of the whole. C: 1/3. B: 0.75 * 2/3 = 1/2.
    const a_share: f32 = outer.ratio;
    const inner = result.nodes[outer.right.idx()].split;
    try testing.expectEqual(TestTree.Split.Layout.vertical, inner.layout);
    const c_share: f32 = (1 - a_share) * @as(f32, inner.ratio);
    const b_share: f32 = (1 - a_share) * (1 - @as(f32, inner.ratio));
    try testing.expectApproxEqAbs(@as(f32, 1.0 / 6.0), a_share, 0.002);
    try testing.expectApproxEqAbs(@as(f32, 1.0 / 3.0), c_share, 0.002);
    try testing.expectApproxEqAbs(@as(f32, 0.5), b_share, 0.002);
}

test "SplitTree: insertInGap leaves every other handle naming its node (T2704)" {
    const testing = std.testing;
    const alloc = testing.allocator;

    var a: IdentityView = .{ .label = "A" };
    var b: IdentityView = .{ .label = "B" };
    var c: IdentityView = .{ .label = "C" };

    var ta: IdentityTree = try .init(alloc, &a);
    defer ta.deinit();
    var tb: IdentityTree = try .init(alloc, &b);
    defer tb.deinit();
    var pair = try ta.split(alloc, .root, .right, 0.5, &tb);
    defer pair.deinit();
    var leaf: IdentityTree = try .init(alloc, &c);
    defer leaf.deinit();

    const a_at = identityHandleOf(&pair, "A").?;
    var result = try pair.insertInGap(alloc, .root, 1.0 / 3.0, &leaf);
    defer result.deinit();
    // The same view, not a copy: C is the pane that was dragged.
    try testing.expect(identityHandleOf(&result, "A").? == a_at);
    const c_at = identityHandleOf(&result, "C").?;
    try testing.expect(result.nodes[c_at.idx()].leaf == &c);
    try testing.expect(result.zoomed == null);
}

test "SplitTree: insertAtTopLevel handles an empty tree on either side (T1529)" {
    const testing = std.testing;
    const alloc = testing.allocator;

    var c: TestTree.View = .{ .label = "C" };
    var leaf: TestTree = try .init(alloc, &c);
    defer leaf.deinit();

    // Into an empty tree the insert simply becomes the tree: a window with
    // no panes left is not a split of nothing.
    var empty: TestTree = .empty;
    defer empty.deinit();
    var into_empty = try empty.insertAtTopLevel(alloc, .left, 0.5, &leaf);
    defer into_empty.deinit();
    try testing.expect(!into_empty.isSplit());
    try testing.expectEqualStrings("C", into_empty.nodes[0].leaf.label);

    // And inserting nothing changes nothing.
    var unchanged = try leaf.insertAtTopLevel(alloc, .left, 0.5, &empty);
    defer unchanged.deinit();
    try testing.expect(!unchanged.isSplit());
    try testing.expectEqualStrings("C", unchanged.nodes[0].leaf.label);
}

test "SplitTree: insertAtTopLevel clears zoom (T1529)" {
    const testing = std.testing;
    const alloc = testing.allocator;

    // A zoom hides every other pane; reshaping the top level makes that
    // hidden state meaningless.
    var a: TestTree.View = .{ .label = "A" };
    var b: TestTree.View = .{ .label = "B" };
    var c: TestTree.View = .{ .label = "C" };
    var pair = try testPair(alloc, &a, &b);
    defer pair.deinit();
    pair.zoom(handleOf(&pair, "A") orelse return error.NotFound);
    try testing.expect(pair.zoomed != null);

    var leaf: TestTree = try .init(alloc, &c);
    defer leaf.deinit();
    var result = try pair.insertAtTopLevel(alloc, .up, 0.5, &leaf);
    defer result.deinit();
    try testing.expect(result.zoomed == null);
}

test "SplitTree: move re-places a pane and keeps every leaf (T1529)" {
    const testing = std.testing;
    const alloc = testing.allocator;
    var buf: [64]u8 = undefined;

    // A | (B | C): move A to the right of C.
    var a: TestTree.View = .{ .label = "A" };
    var b: TestTree.View = .{ .label = "B" };
    var c: TestTree.View = .{ .label = "C" };
    var pair = try testPair(alloc, &b, &c);
    defer pair.deinit();
    var ta: TestTree = try .init(alloc, &a);
    defer ta.deinit();
    var trio = try pair.insertAtTopLevel(alloc, .left, 0.5, &ta);
    defer trio.deinit();
    try testing.expectEqualStrings("A,B,C", leafOrder(&trio, &buf));

    var moved = try trio.move(
        alloc,
        handleOf(&trio, "A") orelse return error.NotFound,
        handleOf(&trio, "C") orelse return error.NotFound,
        .right,
        0.5,
    );
    defer moved.deinit();
    try testing.expectEqualStrings("B,C,A", leafOrder(&moved, &buf));
}

test "SplitTree: move collapses the split the pane left behind (T1529)" {
    const testing = std.testing;
    const alloc = testing.allocator;
    var buf: [64]u8 = undefined;

    // (A | B) with C below: move A below C. The panes left behind reclaim
    // the space rather than keeping a gap, so B is left alone at the top.
    var a: TestTree.View = .{ .label = "A" };
    var b: TestTree.View = .{ .label = "B" };
    var c: TestTree.View = .{ .label = "C" };
    var pair = try testPair(alloc, &a, &b);
    defer pair.deinit();
    var tc: TestTree = try .init(alloc, &c);
    defer tc.deinit();
    var trio = try pair.insertAtTopLevel(alloc, .down, 0.5, &tc);
    defer trio.deinit();

    var moved = try trio.move(
        alloc,
        handleOf(&trio, "A") orelse return error.NotFound,
        handleOf(&trio, "C") orelse return error.NotFound,
        .down,
        0.5,
    );
    defer moved.deinit();
    try testing.expectEqualStrings("B,C,A", leafOrder(&moved, &buf));

    // The root is now B over (C over A): the horizontal split that held
    // A and B is gone entirely.
    try testing.expectEqual(
        TestTree.Split.Layout.vertical,
        moved.nodes[0].split.layout,
    );
    const left = moved.nodes[moved.nodes[0].split.left.idx()];
    try testing.expect(left == .leaf);
    try testing.expectEqualStrings("B", left.leaf.label);
}

test "SplitTree: moveTo carries a pane into another tree (T1529)" {
    const testing = std.testing;
    const alloc = testing.allocator;
    var buf: [64]u8 = undefined;

    // Source A | B, destination C | D. Drag B onto D's right side.
    var a: TestTree.View = .{ .label = "A" };
    var b: TestTree.View = .{ .label = "B" };
    var c: TestTree.View = .{ .label = "C" };
    var d: TestTree.View = .{ .label = "D" };
    var source = try testPair(alloc, &a, &b);
    defer source.deinit();
    var dest = try testPair(alloc, &c, &d);
    defer dest.deinit();

    var result = try source.moveTo(
        alloc,
        handleOf(&source, "B") orelse return error.NotFound,
        &dest,
        handleOf(&dest, "D") orelse return error.NotFound,
        .right,
        0.5,
    );
    defer result.source.deinit();
    defer result.dest.deinit();

    try testing.expectEqualStrings("A", leafOrder(&result.source, &buf));
    try testing.expectEqualStrings("C,D,B", leafOrder(&result.dest, &buf));
}

test "SplitTree: moveTo empties a source that held only that pane (T1529)" {
    const testing = std.testing;
    const alloc = testing.allocator;
    var buf: [64]u8 = undefined;

    // Dragging the last pane out of a tab leaves nothing behind, which is
    // how the tab itself comes to close.
    var a: TestTree.View = .{ .label = "A" };
    var c: TestTree.View = .{ .label = "C" };
    var d: TestTree.View = .{ .label = "D" };
    var source: TestTree = try .init(alloc, &a);
    defer source.deinit();
    var dest = try testPair(alloc, &c, &d);
    defer dest.deinit();

    var result = try source.moveTo(
        alloc,
        .root,
        &dest,
        handleOf(&dest, "C") orelse return error.NotFound,
        .left,
        0.5,
    );
    defer result.source.deinit();
    defer result.dest.deinit();

    try testing.expect(result.source.isEmpty());
    try testing.expectEqualStrings("A,C,D", leafOrder(&result.dest, &buf));
}

test "SplitTree: moveTo into an empty destination (T1529)" {
    const testing = std.testing;
    const alloc = testing.allocator;
    var buf: [64]u8 = undefined;

    // Dropping onto empty space makes a new window, whose tree starts out
    // with nothing in it.
    var a: TestTree.View = .{ .label = "A" };
    var b: TestTree.View = .{ .label = "B" };
    var source = try testPair(alloc, &a, &b);
    defer source.deinit();
    var dest: TestTree = .empty;
    defer dest.deinit();

    var result = try source.moveTo(
        alloc,
        handleOf(&source, "A") orelse return error.NotFound,
        &dest,
        .root,
        .right,
        0.5,
    );
    defer result.source.deinit();
    defer result.dest.deinit();

    try testing.expectEqualStrings("B", leafOrder(&result.source, &buf));
    try testing.expectEqualStrings("A", leafOrder(&result.dest, &buf));
    try testing.expect(!result.dest.isSplit());
}

test "SplitTree: swapWith exchanges leaves across two trees (T1529)" {
    const testing = std.testing;
    const alloc = testing.allocator;
    var buf: [64]u8 = undefined;

    // `swap` works within one node array, so a cross-window swap is a
    // replace on each side; each tree keeps its own shape and ratios.
    var a: TestTree.View = .{ .label = "A" };
    var b: TestTree.View = .{ .label = "B" };
    var c: TestTree.View = .{ .label = "C" };
    var d: TestTree.View = .{ .label = "D" };
    var left = try testPair(alloc, &a, &b);
    defer left.deinit();
    var right = try testPair(alloc, &c, &d);
    defer right.deinit();

    var result = try left.swapWith(
        alloc,
        handleOf(&left, "A") orelse return error.NotFound,
        &right,
        handleOf(&right, "D") orelse return error.NotFound,
    );
    defer result.a.deinit();
    defer result.b.deinit();

    try testing.expectEqualStrings("D,B", leafOrder(&result.a, &buf));
    try testing.expectEqualStrings("C,A", leafOrder(&result.b, &buf));
}

test "SplitTree: rechainRow puts a row's items in a new order (T4571)" {
    const testing = std.testing;
    const alloc = testing.allocator;
    var buf: [64]u8 = undefined;
    var a: TestTree.View = .{ .label = "A" };
    var b: TestTree.View = .{ .label = "B" };
    var c: TestTree.View = .{ .label = "C" };
    var pair = try testPair(alloc, &a, &b);
    defer pair.deinit();
    var lone: TestTree = try .init(alloc, &c);
    defer lone.deinit();
    var row = try pair.split(alloc, handleOf(&pair, "B") orelse return error.NotFound, .right, 0.5, &lone);
    defer row.deinit();
    const inner = row.nodes[0].split.right;
    const ha = row.nodes[0].split.left;
    const hb = row.nodes[inner.idx()].split.left;
    const hc = row.nodes[inner.idx()].split.right;
    var swept = try row.rechainRow(alloc, &.{ .root, inner }, &.{ hc, ha, hb }, &.{ 0.25, 0.5 });
    defer swept.deinit();
    try testing.expectEqualStrings("C,A,B", leafOrder(&swept, &buf));
    try testing.expectEqual(@as(f16, 0.25), swept.nodes[0].split.ratio);
}

test "SplitTree: swap exchanges two leaves in place (T1529)" {
    const testing = std.testing;
    const alloc = testing.allocator;
    var buf: [64]u8 = undefined;

    // The center-of-a-pane drop within one window.
    var a: TestTree.View = .{ .label = "A" };
    var b: TestTree.View = .{ .label = "B" };
    var pair = try testPair(alloc, &a, &b);
    defer pair.deinit();

    var swapped = try pair.swap(
        alloc,
        handleOf(&pair, "A") orelse return error.NotFound,
        handleOf(&pair, "B") orelse return error.NotFound,
    );
    defer swapped.deinit();
    try testing.expectEqualStrings("B,A", leafOrder(&swapped, &buf));
}

/// A view whose `ref` hands back the SAME pointer, the way `PaneView` does.
/// `TestView` copies itself on every ref, which is fine for shape assertions
/// and useless for the question these mutations actually turn on: is the pane
/// in the rebuilt tree the pane that was running before the drag?
const IdentityView = struct {
    label: []const u8,
    refs: usize = 0,

    pub fn ref(self: *IdentityView, alloc: Allocator) Allocator.Error!*IdentityView {
        _ = alloc;
        self.refs += 1;
        return self;
    }

    pub fn unref(self: *IdentityView, alloc: Allocator) void {
        _ = alloc;
        assert(self.refs > 0);
        self.refs -= 1;
    }

    pub fn splitTreeLabel(self: *const IdentityView) []const u8 {
        return self.label;
    }
};

const IdentityTree = SplitTree(IdentityView);

fn identityHandleOf(
    tree: *const IdentityTree,
    label: []const u8,
) ?IdentityTree.Node.Handle {
    var it = tree.iterator();
    while (it.next()) |entry| {
        if (std.mem.eql(u8, entry.view.label, label)) return entry.handle;
    }
    return null;
}

test "SplitTree: move keeps the pane itself, not a copy of it (T1529)" {
    const testing = std.testing;
    const alloc = testing.allocator;

    var a: IdentityView = .{ .label = "A" };
    var b: IdentityView = .{ .label = "B" };
    var c: IdentityView = .{ .label = "C" };

    var ta: IdentityTree = try .init(alloc, &a);
    var tb: IdentityTree = try .init(alloc, &b);
    var tc: IdentityTree = try .init(alloc, &c);
    var pair = try ta.split(alloc, .root, .right, 0.5, &tb);
    var trio = try pair.split(
        alloc,
        identityHandleOf(&pair, "B") orelse return error.NotFound,
        .right,
        0.5,
        &tc,
    );
    // Everything that built the tree lets go of it, so the only references
    // left are the ones the live tree holds: one per pane.
    ta.deinit();
    tb.deinit();
    tc.deinit();
    pair.deinit();
    try testing.expectEqual(@as(usize, 1), a.refs);

    var moved = try trio.move(
        alloc,
        identityHandleOf(&trio, "A") orelse return error.NotFound,
        identityHandleOf(&trio, "C") orelse return error.NotFound,
        .right,
        0.5,
    );
    defer moved.deinit();

    // The tree the window was showing is gone the moment the new one is
    // installed, which is where a move that copied its leaves would drop the
    // original panes on the floor.
    trio.deinit();

    // Same pointers, all three of them.
    var seen: usize = 0;
    var it = moved.iterator();
    while (it.next()) |entry| {
        seen += 1;
        try testing.expect(entry.view == &a or entry.view == &b or entry.view == &c);
    }
    try testing.expectEqual(@as(usize, 3), seen);

    // And exactly one reference each, the live tree's. A move that leaked a
    // reference would keep a closed terminal's process alive forever.
    try testing.expectEqual(@as(usize, 1), a.refs);
    try testing.expectEqual(@as(usize, 1), b.refs);
    try testing.expectEqual(@as(usize, 1), c.refs);
}

test "SplitTree: moveTo and swapWith keep the panes themselves (T1529)" {
    const testing = std.testing;
    const alloc = testing.allocator;

    var a: IdentityView = .{ .label = "A" };
    var b: IdentityView = .{ .label = "B" };
    var c: IdentityView = .{ .label = "C" };

    var ta: IdentityTree = try .init(alloc, &a);
    var tb: IdentityTree = try .init(alloc, &b);
    var source = try ta.split(alloc, .root, .right, 0.5, &tb);
    ta.deinit();
    tb.deinit();
    var dest: IdentityTree = try .init(alloc, &c);

    // The cross-window drag: A leaves `source` and arrives in `dest`, still
    // the same pane, while the source keeps B.
    var moved = try source.moveTo(
        alloc,
        identityHandleOf(&source, "A") orelse return error.NotFound,
        &dest,
        .root,
        .right,
        0.5,
    );
    source.deinit();
    dest.deinit();
    defer moved.source.deinit();
    defer moved.dest.deinit();

    const a_handle = identityHandleOf(&moved.dest, "A") orelse return error.NotFound;
    try testing.expect(moved.dest.nodes[a_handle.idx()].leaf == &a);
    try testing.expectEqual(@as(usize, 1), a.refs);
    try testing.expectEqual(@as(usize, 1), b.refs);

    // The cross-window swap: each tree ends up holding the other's pane, and
    // neither pane was rebuilt on the way.
    var swapped = try moved.source.swapWith(
        alloc,
        identityHandleOf(&moved.source, "B") orelse return error.NotFound,
        &moved.dest,
        a_handle,
    );
    defer swapped.a.deinit();
    defer swapped.b.deinit();

    try testing.expect(swapped.a.nodes[0].leaf == &a);
    const b_handle = identityHandleOf(&swapped.b, "B") orelse return error.NotFound;
    try testing.expect(swapped.b.nodes[b_handle.idx()].leaf == &b);
    try testing.expectEqual(@as(usize, 2), a.refs);
    try testing.expectEqual(@as(usize, 2), b.refs);
}
