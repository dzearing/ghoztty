const Window = @import("Window.zig");

const std = @import("std");
const PaneView = @import("PaneView.zig");
const SplitTree = @import("../../datastruct/split_tree.zig").SplitTree;
const pane_stash = @import("pane_stash.zig");
const pane_tabs = @import("pane_tabs.zig");
const pane_sidebar = @import("pane_sidebar.zig");
const sidebar_order = @import("pane_sidebar_order.zig");
const PaneSidebar = @import("PaneSidebar.zig");
const w32 = @import("win32.zig");
const pane_stack_grid = @import("pane_stack_grid.zig");
const pane_drop = @import("pane_drop.zig");
const pane_gap = @import("pane_gap.zig");
const pane_relocate = @import("pane_relocate.zig");
const drop_highlight = @import("drop_highlight.zig");
const pane_id = @import("../ipc/pane_id.zig");

const Allocator = Window.Allocator;
const MAX_DRAG_NODES = Window.MAX_DRAG_NODES;
const MAX_TABS = Window.MAX_TABS;
const RearrangeDrag = Window.RearrangeDrag;
const adoptPane = Window.adoptPane;
const dropDirection = Window.dropDirection;
const groupMates = Window.groupMates;
const log = Window.log;
const paneViewId = Window.paneViewId;
const paneViewStashed = Window.paneViewStashed;
const tabTakingOver = Window.tabTakingOver;

/// Apply a resolved drop (T1529's mutations).
///
/// `source_tab` is where the pane was picked up; the DESTINATION is whatever
/// tab the window is showing now, which a dwell switch may have changed
/// mid-drag (T1537). When the two are the same this is T1531's in-tree move;
/// when they differ the pane crosses tabs, which is a pair of trees rather
/// than one and is why `moveTo` / `swapWith` exist.
pub fn commitRearrangeDrop(
    self: *Window,
    view: *PaneView,
    source_tab: usize,
    drop: RearrangeDrag.Drop,
    dest_window: ?*Window,
) void {
    if (self.tab_count == 0) return;
    if (source_tab >= self.tab_count) return;
    const dest_tab = self.active_tab;
    const alloc = self.app.core_app.alloc;
    const at = self.findHandle(source_tab, view) orelse return;

    // A pane tab leaving its place (T4314, Mac: a tab drags out like any
    // pane): out of its group's marks FIRST, the tab before it coming on
    // show, so every move below sees the place as its heir shows it - the
    // divider beside it is found by its panes on show. A swap trades places
    // in the group instead (`tradeMarks`), a strip's reorder stays in its
    // row, and a header drop in this tab is `commitTabDrop`'s. A move that
    // did not happen gets the marks back: a tab left in its place without
    // them would dissolve its whole group at the next layout.
    const saved = pane_tabs.Saved(PaneView).take(self.tab_trees[source_tab], view);
    const leaves_group = saved.n > 0 and switch (drop) {
        .swap, .reorder => false,
        .tab => dest_window != null or source_tab != dest_tab,
        else => true,
    };
    const before_nodes = self.tab_trees[source_tab].nodes.ptr;
    if (leaves_group) pane_tabs.leave(self.tab_trees[source_tab], view);
    // Only a tab can be here, and a tab's window has another pane, so the
    // window outlives every commit below.
    defer if (leaves_group and source_tab < self.tab_count and
        self.tab_trees[source_tab].nodes.ptr == before_nodes and
        pane_tabs.handleOf(self.tab_trees[source_tab], view) != null and
        // A stash is marks, not a new tree: stashed, it moved.
        !pane_stash.isStashed(view))
    {
        log.info("pane tab drop did not move pane={s}; its tab marks restored", .{view.paneId()});
        saved.restore();
    };

    // A window of its own (T1538). Not a destination at all, so it is answered
    // before anything below reads one.
    if (drop == .new_window) {
        self.commitPopOutDrop(view, source_tab, at, drop.new_window);
        return;
    }

    // The pane sidebar (T1844): stash, wherever the sidebar is.
    if (drop == .stash) {
        self.commitStashDrop(view, source_tab, at, drop.stash.index, dest_window);
        return;
    }

    // The pane sidebar's list (T2303): that place in the list.
    if (drop == .sidebar_order) {
        self.commitListDrop(view, source_tab, at, drop.sidebar_order.index, dest_window);
        return;
    }

    // A collapsed all-windows rail's tile (T2449): that window tab's grid.
    if (drop == .join_window) {
        self.commitJoinDrop(view, source_tab, at, drop.join_window.tab, dest_window);
        return;
    }

    // A strip's own drops (T2120): a window over half a screen, and a move
    // along the row it is folded into.
    if (drop == .tile) {
        self.commitPopOutDrop(view, source_tab, at, drop.tile);
        return;
    }
    if (drop == .reorder) {
        if (dest_window != null) return;
        const r = drop.reorder;
        self.commitReorderDrop(view, source_tab, at, r.beside[0..r.n], r.side);
        return;
    }

    // Another WINDOW (T1538). Re-validated here rather than trusted from the
    // move that resolved it: the pointer was recorded while the button was
    // down and the window behind it may have closed since.
    if (dest_window) |dest| {
        if (dest == self) return;
        if (!self.app.hasWindow(dest)) return;
        if (dest.closing or dest.hwnd == null or dest.tab_count == 0) return;
        self.commitCrossWindowDrop(view, source_tab, at, dest, drop, null);
        return;
    }

    if (drop == .new_tab) {
        self.commitNewTabDrop(view, source_tab, at, drop.new_tab.index);
        return;
    }

    // A pane header (T4277): a tab of that place, in this tab's tree.
    if (drop == .tab and source_tab == dest_tab) {
        self.commitTabDrop(view, source_tab, drop.tab.anchor, drop.tab.index);
        return;
    }

    if (source_tab != dest_tab) {
        self.commitCrossTabDrop(view, source_tab, at, dest_tab, drop, null);
        return;
    }

    const tree = &self.tab_trees[source_tab];
    // The pane a swap traded places with (T2142).
    var swapped_with: ?*PaneView = null;
    const new_tree: SplitTree(PaneView) = switch (drop) {
        .split => |sp| blk: {
            const other = self.paneById(source_tab, &sp.pane) orelse return;
            var target = self.findHandle(source_tab, other) orelse return;
            if (target == at) return;
            // An edge of its own place (T4314): the place is the rest of its
            // group now, and the tab goes beside all of it.
            if (leaves_group and other.tab_group == saved.groupOf()) {
                break :blk splitPlaceWithout(alloc, tree, at, view, other, dropDirection(sp.side)) orelse return;
            }
            // A pane tab dragged out leaves its group, the tab before it
            // coming on show; dropped beside a tab of ANOTHER group, it goes
            // beside that group's whole place (T4303, Mac).
            if (pane_tabs.inGroup(other) and other.tab_group != view.tab_group) {
                target = pane_tabs.placeOf(tree.*, other) orelse target;
            }
            pane_tabs.leave(tree.*, view);
            break :blk tree.move(
                alloc,
                at,
                target,
                dropDirection(sp.side),
                drop_highlight.insert_ratio,
            ) catch |err| {
                log.err("rearrange move failed: {}", .{err});
                return;
            };
        },
        .swap => |sp| blk: {
            const other = self.paneById(source_tab, &sp.pane) orelse return;
            const other_handle = self.findHandle(source_tab, other) orelse return;
            if (other_handle == at) return;
            const swapped = tree.swap(alloc, at, other_handle) catch |err| {
                log.err("rearrange swap failed: {}", .{err});
                return;
            };
            self.noteStackSwap(view, other);
            // A swap trades places in a pane-tab group (T4303, Mac).
            pane_tabs.tradeMarks(view, other);
            swapped_with = other;
            break :blk swapped;
        },
        .top_level => |sp| blk: {
            // A window with one pane has no top level to insert at: the pane
            // already spans it, and `remove(.root)` would empty the tab.
            if (at == .root) return;
            var leaf: SplitTree(PaneView) = SplitTree(PaneView).init(alloc, view) catch |err| {
                log.err("rearrange top-level leaf failed: {}", .{err});
                return;
            };
            defer leaf.deinit();
            // Wrap FIRST and remove after, the order `move` uses and for the
            // same reason: `split` leaves every existing handle naming the
            // node it named, so `at` still names the dragged pane afterwards.
            var wrapped = tree.insertAtTopLevel(
                alloc,
                dropDirection(sp.side),
                drop_highlight.insert_ratio,
                &leaf,
            ) catch |err| {
                log.err("rearrange top-level insert failed: {}", .{err});
                return;
            };
            defer wrapped.deinit();
            break :blk wrapped.remove(alloc, at) catch |err| {
                log.err("rearrange top-level remove failed: {}", .{err});
                return;
            };
        },
        .insert => |ins| blk: {
            // A lone pane has no divider to move into.
            if (at == .root) return;
            // Out first, then into the gap: the divider is named by its panes,
            // and the dragged one may be among them (Mac `insert`).
            var removed = tree.remove(alloc, at) catch |err| {
                log.err("rearrange gap remove failed: {}", .{err});
                return;
            };
            defer removed.deinit();
            break :blk insertIntoGap(alloc, &removed, view, ins) orelse return;
        },
        // All handled above, before the same-tab path is even chosen.
        .new_tab, .tab, .new_window, .stash, .sidebar_order, .join_window, .reorder, .tile => unreachable,
    };

    // Swap-then-release (T1356), the rule every other tree mutation follows.
    var old_tree = self.tab_trees[source_tab];
    self.tab_trees[source_tab] = new_tree;
    old_tree.deinit();

    // Dropped in a strip's place, the pane is folded there, and the caret goes
    // to the pane that came out of the strip: focusing the dragged pane would
    // bring it straight back out (Mac `PaneMoveCoordinator.swap`).
    const focus = if (swapped_with) |other|
        (if (self.isStackMinimized(source_tab, view)) other else view)
    else
        view;
    if (focus != view) log.info("pane drop swapped into a strip's place; still folded", .{});
    self.tab_active_pane[source_tab] = focus;
    self.finishRearrangeDropFocusing(view, focus);
}

/// A pane header drop in the tab the pane is in (T4277, Mac
/// `PaneMoveCoordinator.tab`): `view` becomes a tab of `anchor`'s place at
/// drop index `index`, on show with the caret. Along its own strip it only
/// reorders (Mac `movingTab`), which leaves the tree as it is.
pub fn commitTabDrop(self: *Window, view: *PaneView, tab: usize, anchor_id: pane_id.Buf, index: usize) void {
    const alloc = self.app.core_app.alloc;
    const anchor = self.paneById(tab, &anchor_id) orelse return;
    if (pane_tabs.inGroup(view) and view.tab_group == anchor.tab_group) {
        const k = pane_tabs.tabIndex(self.tab_trees[tab], view) orelse return;
        // `index` counts the dragged tab in its old place.
        const to = if (index > k) index - 1 else index;
        pane_tabs.moveTab(self.tab_trees[tab], view, to) catch |err| {
            log.err("tab reorder failed: {}", .{err});
            return;
        };
        log.info("pane tab reordered pane={s} {d}->{d}", .{ view.paneId(), k, to });
    } else {
        var mates_buf: [MAX_DRAG_NODES]*PaneView = undefined;
        const mates = groupMates(self.tab_trees[tab], view, &mates_buf);
        const new_tree = pane_tabs.tab(self.tab_trees[tab], alloc, view, anchor, index, true) catch |err| {
            log.err("tab drop failed: {}", .{err});
            // Marks may have moved before the failure (`pane_tabs.tab`).
            pane_tabs.normalize(&self.tab_trees[tab]);
            return;
        };
        // Swap-then-release (T1356).
        var old_tree = self.tab_trees[tab];
        self.tab_trees[tab] = new_tree;
        old_tree.deinit();
        log.info("pane dropped on a header became a tab pane={s} anchor={s} index={d}", .{ view.paneId(), anchor.paneId(), index });
        // Its neighbours glide into the room it left, and the anchor's place
        // (and its old one, when a tab took over) from where it was drawn.
        self.noteGlide(&.{
            .{ .shown = view, .was = anchor },
            .{ .shown = tabTakingOver(mates, view), .was = view },
        });
    }
    pane_tabs.activate(self.tab_trees[tab], view);
    self.tab_active_pane[tab] = view;
    self.finishRearrangeDropFocusing(view, view);
}

/// `view` out of `src` (handle `at`) and into `dst` as a tab of `anchor`'s
/// place at `index`, on show (T4277): the cross-tab and cross-window header
/// drop. Its old group hands "on show" to its neighbour first, and a group it
/// leaves with one member dissolves. Null, logged, when either tree could not
/// be made; both inputs are then untouched.
pub fn tabAcross(
    alloc: Allocator,
    src: *SplitTree(PaneView),
    at: SplitTree(PaneView).Node.Handle,
    dst: *SplitTree(PaneView),
    view: *PaneView,
    anchor: *PaneView,
    index: usize,
) ?struct { source: SplitTree(PaneView), dest: SplitTree(PaneView) } {
    pane_tabs.leave(src.*, view);
    var new_src = src.remove(alloc, at) catch |err| {
        log.err("tab drop remove failed: {}", .{err});
        return null;
    };
    pane_tabs.normalize(&new_src);
    const new_dst = pane_tabs.tab(dst.*, alloc, view, anchor, index, true) catch |err| {
        log.err("tab drop failed: {}", .{err});
        new_src.deinit();
        return null;
    };
    return .{ .source = new_src, .dest = new_dst };
}

/// `tree` with `view` (handle `at`) out of it and beside the whole place of
/// `other` on `dir` (T4314): a tab dropped on an edge of the place it left,
/// whose span is only readable once the tab is out of the tree - so it comes
/// out first, unlike `move`. Null, logged, when the tree could not be made.
pub fn splitPlaceWithout(
    alloc: Allocator,
    tree: *SplitTree(PaneView),
    at: SplitTree(PaneView).Node.Handle,
    view: *PaneView,
    other: *PaneView,
    dir: SplitTree(PaneView).Split.Direction,
) ?SplitTree(PaneView) {
    var removed = tree.remove(alloc, at) catch |err| {
        log.err("tab drag-out remove failed: {}", .{err});
        return null;
    };
    defer removed.deinit();
    const place = pane_tabs.placeOf(removed, other) orelse return null;
    var leaf = SplitTree(PaneView).init(alloc, view) catch |err| {
        log.err("tab drag-out leaf failed: {}", .{err});
        return null;
    };
    defer leaf.deinit();
    return removed.split(alloc, place, dir, drop_highlight.insert_ratio, &leaf) catch |err| {
        log.err("tab drag-out split failed: {}", .{err});
        return null;
    };
}

/// `base` with `view` in the gap of the divider `ins` names (T2704, Mac
/// `SplitTree.inserting(view:between:and:)`), or null when that divider is no
/// longer in it - the drop is then ignored, as Mac's is.
pub fn insertIntoGap(
    alloc: Allocator,
    base: *const SplitTree(PaneView),
    view: *PaneView,
    ins: @FieldType(RearrangeDrag.Drop, "insert"),
) ?SplitTree(PaneView) {
    var before: [RearrangeDrag.MAX_BESIDE][]const u8 = undefined;
    var after: [RearrangeDrag.MAX_BESIDE][]const u8 = undefined;
    for (0..ins.nb) |i| before[i] = &ins.before[i];
    for (0..ins.na) |i| after[i] = &ins.after[i];
    var ids: [MAX_DRAG_NODES][]const u8 = undefined;
    const at = pane_gap.findGap(
        SplitTree(PaneView),
        base,
        paneViewId,
        paneViewStashed,
        ins.layout,
        before[0..ins.nb],
        after[0..ins.na],
        view.paneId(),
        &ids,
    ) orelse {
        log.warn("the divider is not in the tree; ignoring drop", .{});
        return null;
    };
    var leaf = SplitTree(PaneView).init(alloc, view) catch |err| {
        log.err("rearrange gap leaf failed: {}", .{err});
        return null;
    };
    defer leaf.deinit();
    return base.insertInGap(alloc, at, @floatCast(pane_drop.insert_share), &leaf) catch |err| {
        log.err("rearrange gap insert failed: {}", .{err});
        return null;
    };
}

/// Two panes are about to trade places in this window's trees (a rearrange
/// swap, T2142): a collapsed row keeps its shape with the other pane in it,
/// wherever that came from (`PaneStackState.swap`, Mac
/// `PaneMoveCoordinator.swap`). Called once the swapped tree is built and
/// BEFORE it is installed, so the rows noted first are the ones the swap is
/// measured from, and the next layout sees the trade as already made.
pub fn noteStackSwap(self: *Window, a: *PaneView, b: *PaneView) void {
    self.noteStackRows();
    self.stackState().swap(pane_stack_grid.viewId(a), pane_stack_grid.viewId(b)) catch |err|
        log.warn("stacked rows not carried over a swap: {}", .{err});
}

/// Stash the dragged pane in a pane sidebar, at `index` in its stash (T1844,
/// Mac `.stash(window:index:)`).
///
/// In its own tab this is `stashPane` - with its focus rules and its refusal
/// of the last pane on screen - followed by the move to the gap it was dropped
/// on; a pane that is already stashed is only reordered. From another tab or
/// another window it is Mac's one-step "move and stash": the pane lands at the
/// top level on the right, the slot a restore will bring it back to, and is
/// stashed in the same commit, so it is never on screen there in between.
pub fn commitStashDrop(
    self: *Window,
    view: *PaneView,
    source_tab: usize,
    at: SplitTree(PaneView).Node.Handle,
    index: usize,
    dest_window: ?*Window,
) void {
    const arrive: RearrangeDrag.Drop = .{ .top_level = .{ .side = .right } };
    if (dest_window) |dest| {
        if (dest == self) return;
        if (!self.app.hasWindow(dest)) return;
        if (dest.closing or dest.hwnd == null or dest.tab_count == 0) return;
        if (dest.is_quick_terminal) return;
        self.commitCrossWindowDrop(view, source_tab, at, dest, arrive, index);
        log.info("pane drop stashed into another window index={d}", .{index});
        return;
    }
    if (source_tab != self.active_tab) {
        self.commitCrossTabDrop(view, source_tab, at, self.active_tab, arrive, index);
        log.info("pane drop stashed into another tab index={d}", .{index});
        return;
    }
    if (!pane_stash.isStashed(view)) {
        self.stashPane(view) catch {
            _ = w32.MessageBeep(0xFFFFFFFF);
            return;
        };
    }
    pane_stash.markAt(self.tab_trees[source_tab], view, index);
    self.app.markLayoutDirty();
    self.syncPaneSidebar();
    log.info("pane drop stashed index={d} stash_index={?d} stashed={d}", .{
        index,
        pane_stash.stashIndex(self.tab_trees[source_tab], view),
        pane_stash.stashedCount(self.tab_trees[source_tab]),
    });
}

/// Place the dragged pane at `index` of a pane sidebar's list (T2303, Mac
/// `PaneMoveCoordinator` `.sidebarOrder`). In its own tab: out of the tray
/// first if it was stashed - back to the slot it left - then its place in the
/// list; a pane already on the grid moves in the list only, and the grid does
/// not change. From another tab or window it joins this one at the top level
/// on the right, as any arrival does, and then takes that place in the list.
pub fn commitListDrop(
    self: *Window,
    view: *PaneView,
    source_tab: usize,
    at: SplitTree(PaneView).Node.Handle,
    index: usize,
    dest_window: ?*Window,
) void {
    const arrive: RearrangeDrag.Drop = .{ .top_level = .{ .side = .right } };
    if (dest_window) |dest| {
        if (dest == self) return;
        if (!self.app.hasWindow(dest)) return;
        if (dest.closing or dest.hwnd == null or dest.tab_count == 0) return;
        if (dest.is_quick_terminal) return;
        self.commitCrossWindowDrop(view, source_tab, at, dest, arrive, null);
        dest.placeInPaneSidebar(view, index);
        log.info("pane drop joined another window's list index={d}", .{index});
        return;
    }
    if (source_tab != self.active_tab) {
        self.commitCrossTabDrop(view, source_tab, at, self.active_tab, arrive, null);
        self.placeInPaneSidebar(view, index);
        log.info("pane drop joined this tab's list index={d}", .{index});
        return;
    }
    const was_stashed = pane_stash.isStashed(view);
    if (was_stashed) self.restorePane(view, true);
    self.placeInPaneSidebar(view, index);
    self.syncPaneSidebar();
    log.info("pane drop placed in list index={d} restored={}", .{ index, was_stashed });
}

/// Put `view` at `index` of this window's pane sidebar list (T2303, Mac
/// `placeInPaneSidebar`): the list's own order, with the pane moved there.
/// `index` counts the list as it is drawn, without the pane itself. A pane not
/// on this window's grid - stashed, or not one of its panes - is left alone.
pub fn placeInPaneSidebar(self: *Window, view: *PaneView, index: usize) void {
    const tab = self.findTabIndex(view) orelse return;
    if (pane_stash.isStashed(view)) return;
    var views: [pane_sidebar.max_items]*PaneView = undefined;
    const n = pane_sidebar.roster(self.tab_trees[tab], &views);
    var visible: [sidebar_order.max_ids][]const u8 = undefined;
    var nv: usize = 0;
    for (views[0..n]) |v| {
        if (pane_stash.isStashed(v) or nv == visible.len) continue;
        visible[nv] = v.paneId();
        nv += 1;
    }
    // Every pane of every tab: one order covers the window, and a pane not on
    // show keeps its place in it.
    var existing: [sidebar_order.max_ids][]const u8 = undefined;
    var ne: usize = 0;
    for (0..self.tab_count) |ti| {
        var it = self.tab_trees[ti].iterator();
        while (it.next()) |entry| {
            if (ne == existing.len) break;
            existing[ne] = entry.view.paneId();
            ne += 1;
        }
    }
    var order_buf: [sidebar_order.max_ids][]const u8 = undefined;
    const order = self.paneSidebarOrder(&order_buf);
    var next: [sidebar_order.max_ids][]const u8 = undefined;
    const got = sidebar_order.moving(view.paneId(), index, visible[0..nv], order, existing[0..ne], &next);
    self.setPaneSidebarOrder(next[0..got]);
}

/// Move a dragged strip along the row it is folded into (T2120, Mac
/// `PaneMoveCoordinator.reorder`): out of where it is, and in beside the row's
/// item made of exactly the panes `beside`, on `side`, halving that item's
/// space. A pane that lands among the folded strips stays one, and keeps the
/// caret where it was; one that lands among the cards on show is focused, as
/// any other drop's pane is.
pub fn commitReorderDrop(
    self: *Window,
    view: *PaneView,
    tab: usize,
    at: SplitTree(PaneView).Node.Handle,
    beside: []const pane_id.Buf,
    side: pane_drop.Side,
) void {
    if (tab != self.active_tab) return;
    if (at == .root) return;
    const alloc = self.app.core_app.alloc;
    // The pane as a tree of its own FIRST, so the removal below never takes
    // its last reference.
    var leaf = SplitTree(PaneView).init(alloc, view) catch |err| {
        log.err("strip reorder leaf failed: {}", .{err});
        return;
    };
    defer leaf.deinit();
    var without = self.tab_trees[tab].remove(alloc, at) catch |err| {
        log.err("strip reorder remove failed: {}", .{err});
        return;
    };
    defer without.deinit();
    // Found in the tree WITHOUT the pane: a column the strip was one pane of
    // is named by the panes left in it.
    var names: [RearrangeDrag.MAX_BESIDE][]const u8 = undefined;
    for (beside, 0..) |*id, i| names[i] = id;
    const index = pane_relocate.nodeWithPanes(without, names[0..beside.len], PaneView.paneId) orelse {
        log.warn("strip reorder: the slot's item is not in the tree; ignoring the drop", .{});
        return;
    };
    const item: SplitTree(PaneView).Node.Handle = @enumFromInt(index);
    const moved = without.split(alloc, item, dropDirection(side), 0.5, &leaf) catch |err| {
        log.err("strip reorder insert failed: {}", .{err});
        return;
    };

    // Swap-then-release (T1356), the rule every other tree mutation follows.
    var old_tree = self.tab_trees[tab];
    self.tab_trees[tab] = moved;
    old_tree.deinit();

    if (self.isStackMinimized(tab, view)) {
        log.info("strip reorder: moved within its row, still folded", .{});
        self.layoutSplits();
        self.app.markLayoutDirty(); // T110
        if (self.hwnd) |h| _ = w32.InvalidateRect(h, null, 0);
        return;
    }
    log.info("strip reorder: moved within its row, on show", .{});
    self.tab_active_pane[tab] = view;
    self.finishRearrangeDrop(view);
}

/// Move the dragged pane into a TAB OF ITS OWN, at `index` in the strip
/// (T1537).
///
/// Pure tree editing: every pane in every tab of a window is already a child
/// of the same HWND, so nothing is re-parented and the pane that arrives is
/// the pane that left - same process, same scrollback, same session. The one
/// thing that has to be got right is the reference count, and the order below
/// is what keeps it off zero: the single-leaf tree is built FIRST, taking a
/// second reference, and only then is the source tree's old value released.
pub fn commitNewTabDrop(
    self: *Window,
    view: *PaneView,
    source_tab: usize,
    at: SplitTree(PaneView).Node.Handle,
    index: usize,
) void {
    // A pane that is its tab's whole tree is already a tab of its own, so the
    // drop moves THAT TAB to the seam (T1542) rather than opening another -
    // `remove(.root)` would empty the tab out from under the pane it is
    // moving. The tab travels whole, so its title, colour, pin and session
    // come with it.
    if (at == .root) {
        const to = pane_relocate.tabReorderIndex(source_tab, index, self.tab_count) orelse return;
        // A dwell can have brought another tab up mid-drag. `moveTabTo` only
        // renumbers, so the carried tab has to be the one on screen first, the
        // way a new-tab drop leaves the tab it opened on screen.
        if (self.active_tab != source_tab) self.selectTabIndex(source_tab);
        self.moveTabTo(source_tab, to);
        return;
    }
    if (self.tab_count >= MAX_TABS) return;
    const alloc = self.app.core_app.alloc;

    var leaf: SplitTree(PaneView) = SplitTree(PaneView).init(alloc, view) catch |err| {
        log.err("new-tab drop leaf failed: {}", .{err});
        return;
    };
    var leaf_owned = true;
    defer if (leaf_owned) leaf.deinit();

    const trimmed = self.tab_trees[source_tab].remove(alloc, at) catch |err| {
        log.err("new-tab drop remove failed: {}", .{err});
        return;
    };

    var old_tree = self.tab_trees[source_tab];
    self.tab_trees[source_tab] = trimmed;
    old_tree.deinit();

    // The source tab's active pane cannot be the one that just left it.
    self.settleLeftTab(source_tab, view);

    // A stashed pane dragged out of the sidebar arrives on screen (T1844).
    pane_stash.unmark(view);
    leaf_owned = false;
    self.insertPaneAsTabAt(view, leaf, @min(index, self.tab_count));
    self.app.markLayoutDirty();
}

/// Commit a drop whose destination tab is NOT the tab the pane came from
/// (T1537): the pane was carried across the strip by a dwell switch.
///
/// Two trees change, so the window installs both before releasing either -
/// `moveTo` and `swapWith` hand back exactly that pair, with the destination
/// built while the source still holds its reference.
pub fn commitCrossTabDrop(
    self: *Window,
    view: *PaneView,
    source_tab: usize,
    at: SplitTree(PaneView).Node.Handle,
    dest_tab: usize,
    drop: RearrangeDrag.Drop,
    stash_at: ?usize,
) void {
    const alloc = self.app.core_app.alloc;
    const src = &self.tab_trees[source_tab];
    const dst = &self.tab_trees[dest_tab];

    var new_src: SplitTree(PaneView) = undefined;
    var new_dst: SplitTree(PaneView) = undefined;
    var swapped = false;

    switch (drop) {
        .split => |sp| {
            const other = self.paneById(dest_tab, &sp.pane) orelse return;
            const target = self.findHandle(dest_tab, other) orelse return;
            const r = src.moveTo(
                alloc,
                at,
                dst,
                target,
                dropDirection(sp.side),
                drop_highlight.insert_ratio,
            ) catch |err| {
                log.err("cross-tab move failed: {}", .{err});
                return;
            };
            new_src = r.source;
            new_dst = r.dest;
        },
        .swap => |sp| {
            const other = self.paneById(dest_tab, &sp.pane) orelse return;
            const other_handle = self.findHandle(dest_tab, other) orelse return;
            const r = src.swapWith(alloc, at, dst, other_handle) catch |err| {
                log.err("cross-tab swap failed: {}", .{err});
                return;
            };
            new_src = r.a;
            new_dst = r.b;
            // One stack state serves every tab of the window (T2142).
            self.noteStackSwap(view, other);
            swapped = true;
        },
        .top_level => |sp| {
            var leaf: SplitTree(PaneView) = SplitTree(PaneView).init(alloc, view) catch |err| {
                log.err("cross-tab top-level leaf failed: {}", .{err});
                return;
            };
            defer leaf.deinit();
            new_dst = dst.insertAtTopLevel(
                alloc,
                dropDirection(sp.side),
                drop_highlight.insert_ratio,
                &leaf,
            ) catch |err| {
                log.err("cross-tab top-level insert failed: {}", .{err});
                return;
            };
            new_src = src.remove(alloc, at) catch |err| {
                log.err("cross-tab top-level remove failed: {}", .{err});
                new_dst.deinit();
                return;
            };
        },
        .insert => |ins| {
            new_dst = insertIntoGap(alloc, dst, view, ins) orelse return;
            new_src = src.remove(alloc, at) catch |err| {
                log.err("cross-tab gap remove failed: {}", .{err});
                new_dst.deinit();
                return;
            };
        },
        // A pane header (T4277): out of its own place, a tab of that one.
        .tab => |tb| {
            const anchor = self.paneById(dest_tab, &tb.anchor) orelse return;
            const r = tabAcross(alloc, src, at, dst, view, anchor, tb.index) orelse return;
            new_src = r.source;
            new_dst = r.dest;
            // The tab the drop lands in glides (T4320); the one it left is
            // not on show.
            self.noteGlide(&.{.{ .shown = view, .was = anchor }});
        },
        // All handled by the caller, which never reaches this path with one.
        .new_tab, .new_window, .stash, .sidebar_order, .join_window, .reorder, .tile => unreachable,
    }

    var old_src = self.tab_trees[source_tab];
    var old_dst = self.tab_trees[dest_tab];
    self.tab_trees[source_tab] = new_src;
    self.tab_trees[dest_tab] = new_dst;
    old_src.deinit();
    old_dst.deinit();

    // A stash drop (T1844) stashes the pane where it landed, and the tab
    // keeps the pane it had in front. So does a swap into a strip's place
    // (T2142): the pane is folded there, and the tab's caret stays where it is
    // (Mac's cross-controller swap, `focus: !minimized`).
    const folded = swapped and self.isStackMinimized(dest_tab, view);
    if (stash_at) |i| {
        pane_stash.markAt(self.tab_trees[dest_tab], view, i);
    } else if (!folded) {
        self.tab_active_pane[dest_tab] = view;
    }

    // The source tab may have just lost its last pane - that is what carrying
    // a tab's only pane into another tab MEANS, and the empty slot has to go.
    // `closeTabByIndex` is the wrong tool for it: that path ends every session
    // in the tree it closes, and the pane this drop moved is still running.
    if (self.tab_trees[source_tab].isEmpty()) {
        self.removeTabSlot(source_tab);
    } else {
        self.settleLeftTab(source_tab, view);
        // A pane may have arrived in the BACKGROUND tab — a cross-tab SWAP
        // sends one there — and it was on screen a moment ago as part of the
        // tab the drop landed in. Nothing else would ever hide it: the layout
        // pass below only touches the active tab, so it would go on painting
        // over the pane that replaced it until the next tab switch.
        if (source_tab != self.active_tab) self.setTabSurfacesVisible(source_tab, false);
    }
    if (stash_at != null) {
        self.finishStashDrop();
    } else if (folded) {
        log.info("pane drop swapped into a strip's place in another tab; still folded", .{});
        self.finishRearrangeDropFocusing(view, self.tab_active_pane[dest_tab]);
    } else {
        self.finishRearrangeDrop(view);
    }
}

/// The tab whose sidebar key (`PaneSidebar.tabKey`) is `key`, or null.
pub fn tabIndexByKey(self: *const Window, key: u64) ?usize {
    for (0..self.tab_count) |t| if (PaneSidebar.tabKey(self, t) == key) return t;
    return null;
}

/// A pane released on a collapsed all-windows rail's tile (T2449, Mac
/// `PaneMoveCoordinator` `.joinWindow`): into that window tab's grid at the
/// top level, on the right - the move a drop on that window's right edge band
/// makes. The tab is brought up first, which is where the pane is going and
/// what the cross-tab and cross-window moves lay out. Re-validated here: the
/// window or the tab may have gone while the button was down.
pub fn commitJoinDrop(
    self: *Window,
    view: *PaneView,
    source_tab: usize,
    at: SplitTree(PaneView).Node.Handle,
    tab_key: u64,
    dest_window: ?*Window,
) void {
    const right: RearrangeDrag.Drop = .{ .top_level = .{ .side = .right } };
    const dest = dest_window orelse self;
    if (dest != self) {
        if (!self.app.hasWindow(dest)) return;
        if (dest.closing or dest.hwnd == null or dest.tab_count == 0) return;
    }
    const tab = dest.tabIndexByKey(tab_key) orelse return;
    log.info("pane drop join window other={} tab={d}", .{ dest != self, tab });
    if (dest == self) {
        if (tab == source_tab) return;
        if (tab != self.active_tab) self.selectTabIndex(tab);
        self.commitCrossTabDrop(view, source_tab, at, self.active_tab, right, null);
        return;
    }
    if (tab != dest.active_tab) dest.selectTabIndex(tab);
    self.commitCrossWindowDrop(view, source_tab, at, dest, right, null);
}

/// Move a live pane into ANOTHER top-level window (T1538).
///
/// The relocation PRIMITIVE, and the sharp edge of the whole feature: the pane
/// that arrives must be the pane that left - same process, same scrollback,
/// same agent session - which puts three rules on the order of what follows.
///
///   1. **Both destination trees are built before either source tree is
///      released.** `moveTo` / `swapWith` / `insertAtTopLevel` each take the
///      new reference first, so the pane's count never passes through zero;
///      a count that touched zero would free the `Surface` under it, and the
///      user would watch their shell die on a gesture that was supposed to
///      move it.
///   2. **Nothing on this path marks a session CLOSE.** `closeSplitPane`
///      calls `setSessionCloseIntent(true)` on the pane it removes, which is
///      how a closed pane's agent session ENDS rather than detaching. A
///      relocation takes the removal without the intent - the session is not
///      ending, it is changing windows.
///   3. **The HWND is re-parented once the trees are installed and before
///      either window lays out.** `SetParent` clears the child's position, so
///      the layout pass that follows is what puts it where the new tree says;
///      doing it the other way round lays the pane out in a window it does not
///      belong to yet.
pub fn commitCrossWindowDrop(
    self: *Window,
    view: *PaneView,
    source_tab: usize,
    at: SplitTree(PaneView).Node.Handle,
    dest: *Window,
    drop: RearrangeDrag.Drop,
    stash_at: ?usize,
) void {
    const alloc = self.app.core_app.alloc;
    const dest_tab = dest.active_tab;
    if (dest_tab >= dest.tab_count) return;

    if (drop == .new_tab) {
        self.commitCrossWindowNewTab(view, source_tab, at, dest, drop.new_tab.index);
        return;
    }

    const src = &self.tab_trees[source_tab];
    const dst = &dest.tab_trees[dest_tab];

    var new_src: SplitTree(PaneView) = undefined;
    var new_dst: SplitTree(PaneView) = undefined;

    // The pane coming the OTHER way, on a swap. It has to make the same trip
    // in reverse, or the destination window would be left holding a child HWND
    // that still belongs to this one.
    var swapped_in: ?*PaneView = null;

    switch (drop) {
        .split => |sp| {
            const other = dest.paneById(dest_tab, &sp.pane) orelse return;
            const target = dest.findHandle(dest_tab, other) orelse return;
            const r = src.moveTo(
                alloc,
                at,
                dst,
                target,
                dropDirection(sp.side),
                drop_highlight.insert_ratio,
            ) catch |err| {
                log.err("cross-window move failed: {}", .{err});
                return;
            };
            new_src = r.source;
            new_dst = r.dest;
        },
        .swap => |sp| {
            const other = dest.paneById(dest_tab, &sp.pane) orelse return;
            const other_handle = dest.findHandle(dest_tab, other) orelse return;
            const r = src.swapWith(alloc, at, dst, other_handle) catch |err| {
                log.err("cross-window swap failed: {}", .{err});
                return;
            };
            new_src = r.a;
            new_dst = r.b;
            swapped_in = other;
            // Each window's collapsed rows keep their shape with the other
            // pane in them (T2142, Mac swaps both controllers' states).
            self.noteStackSwap(view, other);
            dest.noteStackSwap(view, other);
        },
        .top_level => |sp| {
            var leaf: SplitTree(PaneView) = SplitTree(PaneView).init(alloc, view) catch |err| {
                log.err("cross-window top-level leaf failed: {}", .{err});
                return;
            };
            defer leaf.deinit();
            new_dst = dst.insertAtTopLevel(
                alloc,
                dropDirection(sp.side),
                drop_highlight.insert_ratio,
                &leaf,
            ) catch |err| {
                log.err("cross-window top-level insert failed: {}", .{err});
                return;
            };
            new_src = src.remove(alloc, at) catch |err| {
                log.err("cross-window top-level remove failed: {}", .{err});
                new_dst.deinit();
                return;
            };
        },
        .insert => |ins| {
            new_dst = insertIntoGap(alloc, dst, view, ins) orelse return;
            new_src = src.remove(alloc, at) catch |err| {
                log.err("cross-window gap remove failed: {}", .{err});
                new_dst.deinit();
                return;
            };
        },
        // A pane header (T4277): a tab of that place, in the other window.
        .tab => |tb| {
            const anchor = dest.paneById(dest_tab, &tb.anchor) orelse return;
            var mates_buf: [MAX_DRAG_NODES]*PaneView = undefined;
            const mates = groupMates(src.*, view, &mates_buf);
            const r = tabAcross(alloc, src, at, dst, view, anchor, tb.index) orelse return;
            new_src = r.source;
            new_dst = r.dest;
            // Both windows glide (T4320, Mac's two `noteGlide`s): the place it
            // left here, and the anchor's place there.
            self.noteGlide(&.{.{ .shown = tabTakingOver(mates, view), .was = view }});
            dest.noteGlide(&.{.{ .shown = view, .was = anchor }});
        },
        .new_tab, .new_window, .stash, .sidebar_order, .join_window, .reorder, .tile => unreachable,
    }

    var old_src = self.tab_trees[source_tab];
    var old_dst = dest.tab_trees[dest_tab];
    self.tab_trees[source_tab] = new_src;
    dest.tab_trees[dest_tab] = new_dst;
    old_src.deinit();
    old_dst.deinit();

    adoptPane(view, dest);
    if (swapped_in) |other| adoptPane(other, self);

    // A stash drop (T1844): stashed where it landed, behind the panes the
    // window already had in front. A swap into a strip's place (T2142) leaves
    // the pane folded there, and the destination's caret where it is (Mac
    // `focus: !minimized`).
    const folded = swapped_in != null and dest.isStackMinimized(dest_tab, view);
    if (stash_at) |i| {
        pane_stash.markAt(dest.tab_trees[dest_tab], view, i);
    } else if (!folded) {
        dest.tab_active_pane[dest_tab] = view;
    }
    self.collapseAfterRelocation(source_tab, swapped_in orelse view);
    if (stash_at != null) {
        dest.finishStashDrop();
    } else if (folded) {
        log.info("pane drop swapped into a strip's place in another window; still folded", .{});
        dest.finishRearrangeDropFocusing(view, dest.tab_active_pane[dest_tab]);
    } else {
        dest.finishRearrangeDrop(view);
    }
    dest.raiseForDrop();
}

/// The same move, landing as a TAB OF ITS OWN in the other window's strip.
pub fn commitCrossWindowNewTab(
    self: *Window,
    view: *PaneView,
    source_tab: usize,
    at: SplitTree(PaneView).Node.Handle,
    dest: *Window,
    index: usize,
) void {
    if (dest.tab_count >= MAX_TABS) return;
    const alloc = self.app.core_app.alloc;

    // The leaf takes its reference FIRST, so the source tree's release below
    // is never the last one.
    var leaf: SplitTree(PaneView) = SplitTree(PaneView).init(alloc, view) catch |err| {
        log.err("cross-window new-tab leaf failed: {}", .{err});
        return;
    };
    var leaf_owned = true;
    defer if (leaf_owned) leaf.deinit();

    const trimmed = self.tab_trees[source_tab].remove(alloc, at) catch |err| {
        log.err("cross-window new-tab remove failed: {}", .{err});
        return;
    };

    var old_tree = self.tab_trees[source_tab];
    self.tab_trees[source_tab] = trimmed;
    old_tree.deinit();

    adoptPane(view, dest);

    pane_stash.unmark(view); // T1844: a stashed pane arrives on screen
    leaf_owned = false;
    dest.insertPaneAsTabAt(view, leaf, @min(index, dest.tab_count));
    self.collapseAfterRelocation(source_tab, view);
    dest.finishRearrangeDrop(view);
    dest.raiseForDrop();
    self.app.markLayoutDirty();
}

/// Take a live pane out into a window of its OWN, at `frame` (T1538) - the
/// drag released over nothing, and the header's pop-out button.
pub fn commitPopOutDrop(
    self: *Window,
    view: *PaneView,
    source_tab: usize,
    at: SplitTree(PaneView).Node.Handle,
    frame: drop_highlight.Rect,
) void {
    // A window's last pane has nowhere to go: the window would close and
    // another open holding the same pane.
    if (!pane_relocate.popOutAllowed(self.leafCount(source_tab), self.tab_count)) return;
    const alloc = self.app.core_app.alloc;

    // An EMPTY window - no first tab, and therefore no shell spawned for a
    // pane that already exists and is about to be put in it.
    const win = self.app.createEmptyWindow(.{
        // Carry this window's opacity state across, the way `new_window`
        // does: a pane popped out of an opaque window has no business
        // arriving translucent.
        .force_opaque = self.isForcedOpaque(),
    }) catch |err| {
        log.err("pop-out window create failed: {}", .{err});
        return;
    };
    var win_owned = true;
    defer if (win_owned) self.app.discardEmptyWindow(win);

    // The preview promised a rect, so this window opens at that rect: a
    // remembered or configured "start maximized" would otherwise show it full
    // screen and make the preview a lie.
    win.start_maximized = false;

    // Placed BEFORE the pane goes in, because the first tab is what shows the
    // window: sizing it afterwards is a window that appears and then jumps.
    if (win.hwnd) |h| _ = w32.SetWindowPos(
        h,
        null,
        frame.left,
        frame.top,
        @max(frame.right - frame.left, 1),
        @max(frame.bottom - frame.top, 1),
        w32.SWP_NOZORDER | w32.SWP_NOACTIVATE,
    );

    var leaf: SplitTree(PaneView) = SplitTree(PaneView).init(alloc, view) catch |err| {
        log.err("pop-out leaf failed: {}", .{err});
        return;
    };
    var leaf_owned = true;
    defer if (leaf_owned) leaf.deinit();

    const trimmed = self.tab_trees[source_tab].remove(alloc, at) catch |err| {
        log.err("pop-out remove failed: {}", .{err});
        return;
    };

    var old_tree = self.tab_trees[source_tab];
    self.tab_trees[source_tab] = trimmed;
    old_tree.deinit();

    adoptPane(view, win);

    pane_stash.unmark(view); // T1844: a stashed pane arrives on screen
    leaf_owned = false;
    win_owned = false;
    win.insertPaneAsTabAt(view, leaf, 0);
    self.collapseAfterRelocation(source_tab, view);
    // Single-window mode (T3191): the pane dragged out made a workspace, and
    // a drag is a manual open, so it goes on show.
    self.app.presentWorkspace(win, true);
    win.finishRearrangeDrop(view);
    win.raiseForDrop();
    self.app.markLayoutDirty();
}

test "T3472: every drop commit takes the window as its receiver" {
    // Window.zig reaches this plane through `pub const f = plane.f;` aliases,
    // and a `self.commitXDrop(...)` call site only resolves while the first
    // parameter is the window itself, mutable: the commits rebuild its trees.
    inline for (.{
        commitRearrangeDrop,     commitTabDrop,         commitStashDrop,
        commitListDrop,          commitReorderDrop,     commitNewTabDrop,
        commitCrossTabDrop,      commitJoinDrop,        commitCrossWindowDrop,
        commitCrossWindowNewTab, commitPopOutDrop,
    }) |f| {
        const params = @typeInfo(@TypeOf(f)).@"fn".params;
        try std.testing.expect(params[0].type.? == *Window);
    }
}
