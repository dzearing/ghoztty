//! Pane tabs: several panes sharing ONE place in the layout, one on show
//! (T4276, Mac 1a796976b1 `SplitTree+Tabs.swift`).
//!
//! A tab group is a set of leaves that are exactly the leaves of one subtree
//! of the tree (its SPAN) - siblings, with nothing else among them. The
//! active member is laid out; the others are hidden the way a stashed pane
//! is: still leaves of the tree (so IPC targeting, `+list`, close intent and
//! the session manifest keep seeing them), left out of the layout. Pruning a
//! span down to its active member leaves that member exactly where the span
//! was, so every member has the same frame and a switch moves nothing.
//!
//! Where the state lives follows `pane_stash.zig`, for the same reason: the
//! win32 window keeps its per-tab trees in parallel arrays, so the group is
//! three fields on the pane itself (`tab_group`, `tab_rank`, `tab_shown`)
//! that travel with it and hold no pointer that could dangle. Mac keeps an
//! ordered `[TabGroup]` beside its value-typed tree; the two encode the same
//! thing, and `members` reads Mac's `members` (tab order) back out.
//!
//! Invariants (Mac's three), restored by `normalize` after every mutation:
//! 1. A group has at least two members, all leaves of the tree, none
//!    stashed, and exactly one of them on show.
//! 2. A group's members are exactly the leaves of its span. A change that
//!    breaks this (a pane moved into the middle of a group by a path that
//!    did not go through `tab`) dissolves the group: every member comes back
//!    on show, none is lost.
//! 3. A zoom on (part of) a group zooms the span, so it follows the active
//!    tab rather than vanishing with it.
//!
//! Pure over any `SplitTree(V)` whose `V` has `stash_seq: u64`,
//! `tab_group: u32`, `tab_rank: u32` and `tab_shown: bool`, so it is
//! unit-tested in every lane without a window. Wiring it into the layout,
//! the header strip, the CLI and the manifest is the follow-up work T4276
//! was split into.

const std = @import("std");

/// The most members a group holds. A strip of more than this is not a strip
/// anyone can read; `tab` refuses past it rather than truncating a group.
pub const max_tabs: usize = 64;

/// Monotonic group-id clock. Main (UI) thread only, like every tree mutation.
/// Zero means "no group", so it starts at one.
var next_group: u32 = 1;

pub const TabError = error{
    /// A view (the anchor, or the tab being moved) is not a leaf of the tree.
    NotInTree,
    /// The view is not a member of any group.
    NotATab,
    /// The group is full (`max_tabs`).
    TooManyTabs,
};

// ---------------------------------------------------------------------------
// Per-pane queries

/// Whether `view` belongs to a tab group.
pub fn inGroup(view: anytype) bool {
    const V = @typeInfo(@TypeOf(view)).pointer.child;
    if (!@hasField(V, "tab_group")) return false;
    return view.tab_group != 0;
}

/// Whether `view` is a tab behind its group's shown one. False for a view
/// type with no tab marks at all (the stash-only test views of
/// `pane_stash` and `pane_stack_grid`), so the layout walks that ask
/// `isHidden` stay generic over both.
pub fn isInactive(view: anytype) bool {
    const V = @typeInfo(@TypeOf(view)).pointer.child;
    if (!@hasField(V, "tab_group")) return false;
    return view.tab_group != 0 and !view.tab_shown;
}

/// Whether `view` is left out of the layout: stashed, or a tab behind
/// another one. Mac's `hiddenIDs`.
pub fn isHidden(view: anytype) bool {
    return view.stash_seq != 0 or isInactive(view);
}

fn clear(view: anytype) void {
    view.tab_group = 0;
    view.tab_rank = 0;
    view.tab_shown = false;
}

// ---------------------------------------------------------------------------
// Tree queries

/// `group`'s members in tab order (rank, then screen order for a tie), into
/// `out`. Empty for group 0 or a group with no leaf here.
pub fn members(tree: anytype, group: u32, out: []*@TypeOf(tree).View) []*@TypeOf(tree).View {
    const View = @TypeOf(tree).View;
    if (group == 0) return out[0..0];
    var n: usize = 0;
    var it = tree.leafIterator();
    while (it.next()) |entry| {
        if (entry.view.tab_group != group) continue;
        if (n == out.len) break;
        out[n] = entry.view;
        n += 1;
    }
    // Stable, so equal ranks keep screen order.
    std.sort.insertion(*View, out[0..n], {}, struct {
        fn lt(_: void, a: *View, b: *View) bool {
            return a.tab_rank < b.tab_rank;
        }
    }.lt);
    return out[0..n];
}

/// The panes sharing `view`'s place, in tab order: its group's members, or
/// just `view`. Mac's `tabs(of:)`.
pub fn tabsOf(tree: anytype, view: *@TypeOf(tree).View, out: []*@TypeOf(tree).View) []*@TypeOf(tree).View {
    if (view.tab_group == 0 or out.len == 0) {
        if (out.len == 0) return out;
        out[0] = view;
        return out[0..1];
    }
    return members(tree, view.tab_group, out);
}

/// The pane on show in `view`'s place: its group's shown member, or `view`
/// itself. Mac's `activeTab(of:)`.
pub fn activeTab(tree: anytype, view: *@TypeOf(tree).View) *@TypeOf(tree).View {
    if (view.tab_group == 0 or view.tab_shown) return view;
    var it = tree.iterator();
    while (it.next()) |entry| {
        if (entry.view.tab_group == view.tab_group and entry.view.tab_shown) return entry.view;
    }
    return view;
}

/// `view`'s index in its group's tab order, or null when it is not a tab.
pub fn tabIndex(tree: anytype, view: *@TypeOf(tree).View) ?usize {
    if (view.tab_group == 0) return null;
    var buf: [max_tabs]*@TypeOf(tree).View = undefined;
    for (members(tree, view.tab_group, &buf), 0..) |m, i| if (m == view) return i;
    return null;
}

/// `view`'s group's index among the tree's groups, oldest group first, or
/// null when it is not a tab (T4305, `+list --json`'s `tab_group`). Mac's is
/// the group's place in `SplitTree.tabs`, which appends a new group at the
/// end; the ids here come from a monotonic clock, so counting the distinct
/// smaller ids is the same order.
pub fn groupIndex(tree: anytype, view: *@TypeOf(tree).View) ?usize {
    const g = view.tab_group;
    if (g == 0) return null;
    var seen: [max_tabs]u32 = undefined;
    var n: usize = 0;
    var it = tree.iterator();
    while (it.next()) |entry| {
        const other = entry.view.tab_group;
        if (other == 0 or other >= g) continue;
        if (std.mem.indexOfScalar(u32, seen[0..n], other) != null) continue;
        if (n == seen.len) break;
        seen[n] = other;
        n += 1;
    }
    return n;
}

/// The handle of `view`'s leaf, if it is in `tree`.
pub fn handleOf(tree: anytype, view: *@TypeOf(tree).View) ?@TypeOf(tree).Node.Handle {
    var it = tree.iterator();
    while (it.next()) |entry| if (entry.view == view) return entry.handle;
    return null;
}

const Count = struct { total: usize, hit: usize };

fn countUnder(tree: anytype, h: @TypeOf(tree).Node.Handle, ms: []const *@TypeOf(tree).View) Count {
    return switch (tree.nodes[h.idx()]) {
        .leaf => |v| .{
            .total = 1,
            .hit = if (std.mem.indexOfScalar(*@TypeOf(tree).View, ms, v) != null) 1 else 0,
        },
        .split => |s| blk: {
            const l = countUnder(tree, s.left, ms);
            const r = countUnder(tree, s.right, ms);
            break :blk .{ .total = l.total + r.total, .hit = l.hit + r.hit };
        },
    };
}

/// The lowest node holding every one of `ms` - if its leaves are exactly
/// them. Mac's `span(of:in:)`. `ms` must hold no duplicates.
pub fn span(tree: anytype, ms: []const *@TypeOf(tree).View) ?@TypeOf(tree).Node.Handle {
    if (ms.len == 0 or tree.isEmpty()) return null;
    var h: @TypeOf(tree).Node.Handle = .root;
    const all = countUnder(tree, h, ms);
    if (all.hit != ms.len) return null; // some member is not in the tree
    while (true) switch (tree.nodes[h.idx()]) {
        .leaf => break,
        .split => |s| {
            if (countUnder(tree, s.left, ms).hit == ms.len) {
                h = s.left;
            } else if (countUnder(tree, s.right, ms).hit == ms.len) {
                h = s.right;
            } else break;
        },
    };
    return if (countUnder(tree, h, ms).total == ms.len) h else null;
}

/// The span of `view`'s group, or `view`'s own leaf when it is not a tab:
/// the node that IS its place. A split of a tab splits this.
pub fn placeOf(tree: anytype, view: *@TypeOf(tree).View) ?@TypeOf(tree).Node.Handle {
    if (view.tab_group == 0) return handleOf(tree, view);
    var buf: [max_tabs]*@TypeOf(tree).View = undefined;
    return span(tree, members(tree, view.tab_group, &buf)) orelse handleOf(tree, view);
}

/// The pane a zoom on node `h` shows (T4303): the zoomed leaf, or - a zoom
/// that follows a tab group's span (invariant 3) - the member on show under
/// it. Null for a handle out of range.
pub fn zoomShown(tree: anytype, h: @TypeOf(tree).Node.Handle) ?*@TypeOf(tree).View {
    if (h.idx() >= tree.nodes.len) return null;
    return switch (tree.nodes[h.idx()]) {
        .leaf => |v| v,
        .split => firstShown(tree, h),
    };
}

fn firstShown(tree: anytype, h: @TypeOf(tree).Node.Handle) ?*@TypeOf(tree).View {
    return switch (tree.nodes[h.idx()]) {
        .leaf => |v| if (!isHidden(v)) v else null,
        .split => |s| firstShown(tree, s.left) orelse firstShown(tree, s.right),
    };
}

/// Whether `view` is a leaf of the subtree at `h`.
pub fn under(tree: anytype, h: @TypeOf(tree).Node.Handle, view: *@TypeOf(tree).View) bool {
    if (h.idx() >= tree.nodes.len) return false;
    return switch (tree.nodes[h.idx()]) {
        .leaf => |v| v == view,
        .split => |s| under(tree, s.left, view) or under(tree, s.right, view),
    };
}

// ---------------------------------------------------------------------------
// Mutations that change only the marks

/// After a swap of `a`'s and `b`'s leaves, hand each the other's tab marks
/// (T4303, Mac: "swap trades places in the group"): the pane that moved INTO
/// a group's span takes the member's place in it - its tab, its rank, on
/// show if that one was - and the member that moved out leaves the group
/// with the other's marks (none, or its own group's). Two members of one
/// group keep their own: their frames are the same, so the swap moved
/// nothing on screen.
pub fn tradeMarks(a: anytype, b: @TypeOf(a)) void {
    if (a.tab_group == b.tab_group) return;
    std.mem.swap(u32, &a.tab_group, &b.tab_group);
    std.mem.swap(u32, &a.tab_rank, &b.tab_rank);
    std.mem.swap(bool, &a.tab_shown, &b.tab_shown);
}

/// Put `view` on show in its group. A switch is a focus change, not an edit:
/// it never touches the tree.
pub fn activate(tree: anytype, view: *@TypeOf(tree).View) void {
    if (view.tab_group == 0 or view.tab_shown) return;
    var it = tree.iterator();
    while (it.next()) |entry| {
        if (entry.view.tab_group == view.tab_group) entry.view.tab_shown = false;
    }
    view.tab_shown = true;
}

/// The tab `delta` steps from the one on show in `view`'s place, wrapping
/// (Ctrl+Shift+[ / ], Mac `stepTab`). Null when `view` is not a tab.
pub fn step(tree: anytype, view: *@TypeOf(tree).View, delta: isize) ?*@TypeOf(tree).View {
    if (view.tab_group == 0) return null;
    var buf: [max_tabs]*@TypeOf(tree).View = undefined;
    const ms = members(tree, view.tab_group, &buf);
    if (ms.len < 2) return null;
    const shown = activeTab(tree, view);
    const at = std.mem.indexOfScalar(*@TypeOf(tree).View, ms, shown) orelse 0;
    const len: isize = @intCast(ms.len);
    const next: usize = @intCast(@mod(@as(isize, @intCast(at)) + delta, len));
    return ms[next];
}

fn renumber(ms: anytype) void {
    for (ms, 0..) |m, i| m.tab_rank = @intCast(i);
}

/// Move `view` to `index` in its group's tab order (Mac `movingTab`).
pub fn moveTab(tree: anytype, view: *@TypeOf(tree).View, index: usize) TabError!void {
    if (view.tab_group == 0) return error.NotATab;
    var buf: [max_tabs]*@TypeOf(tree).View = undefined;
    const ms = members(tree, view.tab_group, &buf);
    const from = std.mem.indexOfScalar(*@TypeOf(tree).View, ms, view) orelse return error.NotInTree;
    const to = @min(index, ms.len - 1);
    if (from < to) {
        std.mem.copyForwards(*@TypeOf(tree).View, ms[from .. to], ms[from + 1 .. to + 1]);
    } else if (from > to) {
        std.mem.copyBackwards(*@TypeOf(tree).View, ms[to + 1 .. from + 1], ms[to..from]);
    }
    ms[to] = view;
    renumber(ms);
}

/// Take `view` out of its group's marks, handing "on show" to the tab before
/// it (else after) as a browser does. The tree is untouched; a group left
/// with one member dissolves at the next `normalize`. Call it BEFORE a pane
/// that is a tab leaves the tree (close, move elsewhere, stash), so the
/// right neighbour takes over.
pub fn leave(tree: anytype, view: *@TypeOf(tree).View) void {
    if (view.tab_group == 0) return;
    var buf: [max_tabs]*@TypeOf(tree).View = undefined;
    const ms = members(tree, view.tab_group, &buf);
    if (view.tab_shown) {
        if (std.mem.indexOfScalar(*@TypeOf(tree).View, ms, view)) |at| {
            const next: ?*@TypeOf(tree).View = if (at > 0) ms[at - 1] else if (at + 1 < ms.len) ms[at + 1] else null;
            if (next) |h| h.tab_shown = true;
        }
    }
    clear(view);
}

/// The tab that comes on show in `view`'s place when `view` leaves it - the
/// one `leave` would put on show - or null when `view` is not the tab on show
/// in a place of several (T4314, Mac `PaneDragSession.heir`). A drag of the
/// tab on show reads its own place as this tab's: its edges and the divider
/// beside it are then somewhere to go, not "where it already is".
pub fn heir(tree: anytype, view: *@TypeOf(tree).View) ?*@TypeOf(tree).View {
    if (view.tab_group == 0 or !view.tab_shown) return null;
    var buf: [max_tabs]*@TypeOf(tree).View = undefined;
    const ms = members(tree, view.tab_group, &buf);
    const at = std.mem.indexOfScalar(*@TypeOf(tree).View, ms, view) orelse return null;
    if (at > 0) return ms[at - 1];
    if (at + 1 < ms.len) return ms[at + 1];
    return null;
}

/// Whether `a` and `b` are tabs of one place (T4314).
pub fn sameGroup(a: anytype, b: anytype) bool {
    return a.tab_group != 0 and a.tab_group == b.tab_group;
}

/// The tab marks of a group, saved so a move that took a tab out of it with
/// `leave` can put them back when the move did not happen (T4314): `leave`
/// edits marks, not the tree, and a tab left in its place without its marks
/// would dissolve its whole group at the next `normalize`.
pub fn Saved(comptime View: type) type {
    return struct {
        const Self = @This();
        views: [max_tabs]*View = undefined,
        group: [max_tabs]u32 = undefined,
        rank: [max_tabs]u32 = undefined,
        shown: [max_tabs]bool = undefined,
        n: usize = 0,

        /// The marks of `view`'s group in `tree` (nothing for an untabbed
        /// pane).
        pub fn take(tree: anytype, view: *View) Self {
            var s: Self = .{};
            if (view.tab_group == 0) return s;
            var buf: [max_tabs]*View = undefined;
            for (members(tree, view.tab_group, &buf)) |m| {
                s.views[s.n] = m;
                s.group[s.n] = m.tab_group;
                s.rank[s.n] = m.tab_rank;
                s.shown[s.n] = m.tab_shown;
                s.n += 1;
            }
            return s;
        }

        /// Put every saved mark back.
        pub fn restore(self: *const Self) void {
            for (0..self.n) |i| {
                self.views[i].tab_group = self.group[i];
                self.views[i].tab_rank = self.rank[i];
                self.views[i].tab_shown = self.shown[i];
            }
        }

        /// The group `view` was in when the marks were taken (0: none).
        pub fn groupOf(self: *const Self) u32 {
            return if (self.n > 0) self.group[0] else 0;
        }
    };
}

// ---------------------------------------------------------------------------
// Mutations that make a new tree

/// Make `view` a tab of `anchor`'s place at `index` in the tab order
/// (null: right after the tab on show) and, with `show`, put it on show;
/// otherwise the shown tab stays (`+split --tab` without `--focus`). Mac's
/// `tabbing(_:onto:at:activate:)`.
///
/// `view` may already be anywhere in the tree - beside the group, in another
/// group, stashed - or new to it: it leaves its old place (whose neighbours
/// take the space) and joins the group as a sibling leaf inside the span, so
/// the span stays a subtree of members only. Returns the new tree; the
/// caller swaps it in and deinits the old one. The anchor's tree is not
/// modified, but marks are, so on an allocation failure the caller should
/// treat the marks as stale and `normalize` its own tree.
pub fn tab(
    tree: anytype,
    gpa: std.mem.Allocator,
    view: *@TypeOf(tree).View,
    anchor: *@TypeOf(tree).View,
    index: ?usize,
    show: bool,
) (TabError || std.mem.Allocator.Error)!@TypeOf(tree) {
    const Tree = @TypeOf(tree);
    if (view == anchor) return try tree.clone(gpa);
    if (handleOf(tree, anchor) == null) return error.NotInTree;
    if (anchor.tab_group != 0) {
        var buf: [max_tabs]*Tree.View = undefined;
        const n = members(tree, anchor.tab_group, &buf).len;
        const already = view.tab_group == anchor.tab_group;
        if (!already and n >= max_tabs) return error.TooManyTabs;
    }

    // Out of wherever it is.
    var cur = try tree.clone(gpa);
    errdefer cur.deinit();
    if (handleOf(cur, view)) |h| {
        leave(cur, view);
        view.stash_seq = 0;
        const next = try cur.remove(gpa, h);
        cur.deinit();
        cur = next;
    }
    const ah = handleOf(cur, anchor) orelse return error.NotInTree;

    // Into the group's span: beside the anchor's leaf, which IS in it.
    var leaf = try Tree.init(gpa, view);
    defer leaf.deinit();
    var out = try cur.split(gpa, ah, .right, 0.5, &leaf);
    errdefer out.deinit();
    cur.deinit();
    cur = Tree.empty;

    if (anchor.tab_group == 0) {
        anchor.tab_group = next_group;
        next_group += 1;
        anchor.tab_rank = 0;
        anchor.tab_shown = true;
    }
    var buf: [max_tabs + 1]*Tree.View = undefined;
    const old = members(out, anchor.tab_group, buf[0..max_tabs]);
    var shown_at: usize = old.len - 1;
    for (old, 0..) |m, i| {
        if (m.tab_shown) shown_at = i;
    }
    const at = if (index) |i| @min(i, old.len) else shown_at + 1;
    var ms = buf[0 .. old.len + 1];
    std.mem.copyBackwards(*Tree.View, ms[at + 1 ..], ms[at..old.len]);
    ms[at] = view;
    view.tab_group = anchor.tab_group;
    view.tab_shown = false;
    renumber(ms);
    if (show) activate(out, view);

    // An insert reshapes the span; as `split` does, the zoom goes.
    out.zoom(null);
    normalize(&out);
    return out;
}

/// Take `view` out of its group and lay it out beside the group on `side`:
/// "Move Tab to Own Pane" (Mac `untabbing`). The tab before it goes on show
/// if it was. Returns the new tree; the caller swaps it in.
pub fn untab(
    tree: anytype,
    gpa: std.mem.Allocator,
    view: *@TypeOf(tree).View,
    side: @TypeOf(tree).Split.Direction,
) (TabError || std.mem.Allocator.Error)!@TypeOf(tree) {
    const Tree = @TypeOf(tree);
    if (view.tab_group == 0) return error.NotATab;
    const vh = handleOf(tree, view) orelse return error.NotInTree;
    const group = view.tab_group;

    var cur = try tree.clone(gpa);
    errdefer cur.deinit();
    leave(cur, view);
    const removed = try cur.remove(gpa, vh);
    cur.deinit();
    cur = removed;

    // The rest of the group is where the group was; one member left is just
    // a leaf, and its own leaf is its place.
    var buf: [max_tabs]*Tree.View = undefined;
    const rest = members(cur, group, &buf);
    const at = span(cur, rest) orelse (if (rest.len > 0) handleOf(cur, rest[0]) else null) orelse return error.NotInTree;

    var leaf = try Tree.init(gpa, view);
    defer leaf.deinit();
    const out = try cur.split(gpa, at, side, 0.5, &leaf);
    cur.deinit();
    var result = out;
    normalize(&result);
    return result;
}

// ---------------------------------------------------------------------------
// Normalizing

/// Restore the three invariants after any change to the tree, the stash or
/// the marks. Idempotent and cheap with no groups.
pub fn normalize(tree: anytype) void {
    const Tree = @TypeOf(tree.*);
    if (tree.isEmpty()) return;

    // Distinct group ids, in first-seen order.
    var groups: [max_tabs]u32 = undefined;
    var ng: usize = 0;
    {
        var it = tree.iterator();
        while (it.next()) |entry| {
            const v = entry.view;
            if (v.tab_group == 0) continue;
            // A stashed pane is in no group (Mac untabs before stashing).
            if (v.stash_seq != 0) {
                clear(v);
                continue;
            }
            if (std.mem.indexOfScalar(u32, groups[0..ng], v.tab_group) == null) {
                if (ng == groups.len) {
                    clear(v);
                    continue;
                }
                groups[ng] = v.tab_group;
                ng += 1;
            }
        }
    }

    for (groups[0..ng]) |g| {
        var buf: [max_tabs]*Tree.View = undefined;
        const ms = members(tree.*, g, &buf);
        if (ms.len < 2 or span(tree.*, ms) == null) {
            for (ms) |m| clear(m);
            // A member past `max_tabs` is not in `ms`; clear it too.
            var it = tree.iterator();
            while (it.next()) |entry| if (entry.view.tab_group == g) clear(entry.view);
            continue;
        }
        var shown: ?*Tree.View = null;
        for (ms) |m| {
            if (!m.tab_shown) continue;
            if (shown == null) shown = m else m.tab_shown = false;
        }
        if (shown == null) ms[0].tab_shown = true;
        renumber(ms);
    }

    // A zoom inside a group zooms its span.
    if (tree.zoomed) |z| {
        var g: u32 = 0;
        var all_one = true;
        var any = false;
        zoomGroup(tree.*, z, &g, &all_one, &any);
        if (any and all_one and g != 0) {
            var buf: [max_tabs]*Tree.View = undefined;
            if (span(tree.*, members(tree.*, g, &buf))) |s| tree.zoom(s);
        }
    }
}

// ---------------------------------------------------------------------------
// Session manifest (T4306, Mac `SessionLayoutManifest.PaneTab`)

/// A leaf's place in a tab group as the session manifest records it: the
/// group's index among the tab's groups (oldest first), the leaf's index in
/// the group's tab order, and whether it is the tab on show (true or null).
/// Mac's `PaneTab { group, index, active }`, the same three numbers.
pub const Mark = struct {
    group: u32,
    index: u32,
    active: ?bool = null,
};

/// `view`'s `Mark` for the manifest, or null when it is not a tab.
pub fn recordedMark(tree: anytype, view: *@TypeOf(tree).View) ?Mark {
    const g = groupIndex(tree, view) orelse return null;
    const i = tabIndex(tree, view) orelse return null;
    return .{
        .group = std.math.cast(u32, g) orelse return null,
        .index = std.math.cast(u32, i) orelse return null,
        .active = if (view.tab_shown) true else null,
    };
}

/// One leaf a restore found tabbed in the manifest, and its recorded mark.
pub fn Recorded(comptime View: type) type {
    return struct { view: *View, mark: Mark };
}

/// Re-group a freshly restored tree the way the manifest recorded it (Mac
/// `withTabs(tabGroups(...))`). Each recorded group number gets a fresh id
/// from the clock, members are ranked by their recorded index, and the one
/// recorded active goes on show. Then `normalize`, which settles every case a
/// manifest can get wrong without losing a pane: a group of one, a group that
/// is no longer a span (the tree changed under it), a stashed member, two
/// shown or none. Entries naming a view not in `tree` are ignored. Apply the
/// stash FIRST (`pane_stash.applyRecorded`), as Mac does, so a stashed member
/// leaves its group rather than the other way round.
pub fn applyRecorded(
    tree: anytype,
    recorded: []const Recorded(@TypeOf(tree.*).View),
) void {
    if (recorded.len == 0) return;
    // Recorded group number -> fresh id, in first-seen order.
    var from: [max_tabs]u32 = undefined;
    var to: [max_tabs]u32 = undefined;
    var n: usize = 0;
    for (recorded) |entry| {
        if (handleOf(tree.*, entry.view) == null) continue;
        const id = if (std.mem.indexOfScalar(u32, from[0..n], entry.mark.group)) |k| to[k] else id: {
            if (n == from.len) continue;
            from[n] = entry.mark.group;
            to[n] = next_group;
            next_group += 1;
            n += 1;
            break :id to[n - 1];
        };
        entry.view.tab_group = id;
        entry.view.tab_rank = entry.mark.index;
        entry.view.tab_shown = entry.mark.active orelse false;
    }
    normalize(tree);
}

fn zoomGroup(tree: anytype, h: @TypeOf(tree).Node.Handle, g: *u32, all_one: *bool, any: *bool) void {
    switch (tree.nodes[h.idx()]) {
        .leaf => |v| {
            if (!any.*) {
                g.* = v.tab_group;
                any.* = true;
            } else if (v.tab_group != g.*) all_one.* = false;
        },
        .split => |s| {
            zoomGroup(tree, s.left, g, all_one, any);
            zoomGroup(tree, s.right, g, all_one, any);
        },
    }
}

// ---------------------------------------------------------------------------
// Tests

const SplitTree = @import("../../datastruct/split_tree.zig").SplitTree;

/// A view that is its own reference, so the marks are the same memory in
/// every tree that holds it (see `pane_stash.zig`'s TestView).
const TestView = struct {
    label: []const u8,
    stash_seq: u64 = 0,
    tab_group: u32 = 0,
    tab_rank: u32 = 0,
    tab_shown: bool = false,

    pub fn ref(self: *TestView, alloc: std.mem.Allocator) std.mem.Allocator.Error!*TestView {
        _ = alloc;
        return self;
    }
    pub fn unref(self: *TestView, alloc: std.mem.Allocator) void {
        _ = self;
        _ = alloc;
    }
    pub fn splitTreeLabel(self: *const TestView) []const u8 {
        return self.label;
    }
};
const TestTree = SplitTree(TestView);

/// A | (B / C).
fn threePane(alloc: std.mem.Allocator, a: *TestView, b: *TestView, c: *TestView) !TestTree {
    var ta = try TestTree.init(alloc, a);
    defer ta.deinit();
    var tb = try TestTree.init(alloc, b);
    defer tb.deinit();
    var tc = try TestTree.init(alloc, c);
    defer tc.deinit();
    var bc = try tb.split(alloc, .root, .down, 0.5, &tc);
    defer bc.deinit();
    return try ta.split(alloc, .root, .right, 0.5, &bc);
}

fn labels(tree: TestTree, view: *TestView, out: *[8][]const u8) [][]const u8 {
    var buf: [max_tabs]*TestView = undefined;
    const ms = tabsOf(tree, view, &buf);
    for (ms, 0..) |m, i| out[i] = m.label;
    return out[0..ms.len];
}

fn leafCount(tree: TestTree) usize {
    var n: usize = 0;
    var it = tree.iterator();
    while (it.next()) |_| n += 1;
    return n;
}

test "pane_tabs: tabbing a pane onto another makes a group of two, the new one on show" {
    const alloc = std.testing.allocator;
    var a: TestView = .{ .label = "A" };
    var b: TestView = .{ .label = "B" };
    var c: TestView = .{ .label = "C" };
    var t = try threePane(alloc, &a, &b, &c);
    defer t.deinit();

    // C moves out of B's column and becomes a tab of A's place.
    var t2 = try tab(t, alloc, &c, &a, null, true);
    defer t2.deinit();
    try std.testing.expectEqual(@as(usize, 3), leafCount(t2));
    var out: [8][]const u8 = undefined;
    const ls = labels(t2, &a, &out);
    try std.testing.expectEqual(@as(usize, 2), ls.len);
    try std.testing.expectEqualStrings("A", ls[0]);
    try std.testing.expectEqualStrings("C", ls[1]);
    try std.testing.expect(c.tab_shown);
    try std.testing.expect(isInactive(&a));
    try std.testing.expect(isHidden(&a));
    try std.testing.expect(!inGroup(&b));
    try std.testing.expect(activeTab(t2, &a) == &c);
    // The group is exactly a span.
    var buf: [max_tabs]*TestView = undefined;
    try std.testing.expect(span(t2, members(t2, a.tab_group, &buf)) != null);
}

test "pane_tabs: +split --tab without focus keeps the shown tab and lands right after it" {
    const alloc = std.testing.allocator;
    var a: TestView = .{ .label = "A" };
    var b: TestView = .{ .label = "B" };
    var c: TestView = .{ .label = "C" };
    var d: TestView = .{ .label = "D" };
    var t = try TestTree.init(alloc, &a);
    defer t.deinit();
    var t2 = try tab(t, alloc, &b, &a, null, true); // A, [B]
    defer t2.deinit();
    var t3 = try tab(t2, alloc, &c, &b, null, true); // A, B, [C]
    defer t3.deinit();
    activate(t3, &a); // [A], B, C
    var t4 = try tab(t3, alloc, &d, &a, null, false); // [A], D, B, C
    defer t4.deinit();
    var out: [8][]const u8 = undefined;
    const ls = labels(t4, &a, &out);
    try std.testing.expectEqual(@as(usize, 4), ls.len);
    try std.testing.expectEqualStrings("A", ls[0]);
    try std.testing.expectEqualStrings("D", ls[1]);
    try std.testing.expectEqualStrings("B", ls[2]);
    try std.testing.expectEqualStrings("C", ls[3]);
    try std.testing.expect(a.tab_shown and !d.tab_shown);
    try std.testing.expectEqual(@as(?usize, 1), tabIndex(t4, &d));
}

test "pane_tabs: groupIndex numbers a tree's groups oldest first, null for an untabbed pane (T4305)" {
    const alloc = std.testing.allocator;
    var a: TestView = .{ .label = "A" };
    var b: TestView = .{ .label = "B" };
    var c: TestView = .{ .label = "C" };
    var d: TestView = .{ .label = "D" };
    var e: TestView = .{ .label = "E" };
    var t = try threePane(alloc, &a, &b, &c);
    defer t.deinit();
    try std.testing.expectEqual(@as(?usize, null), groupIndex(t, &a));
    var t2 = try tab(t, alloc, &d, &a, null, false); // group 1: [A], D
    defer t2.deinit();
    var t3 = try tab(t2, alloc, &e, &c, null, false); // group 2: [C], E
    defer t3.deinit();
    try std.testing.expectEqual(@as(?usize, 0), groupIndex(t3, &a));
    try std.testing.expectEqual(@as(?usize, 0), groupIndex(t3, &d));
    try std.testing.expectEqual(@as(?usize, 1), groupIndex(t3, &c));
    try std.testing.expectEqual(@as(?usize, 1), groupIndex(t3, &e));
    try std.testing.expectEqual(@as(?usize, null), groupIndex(t3, &b));
}

test "pane_tabs: an explicit index places the tab, clamped to the end" {
    const alloc = std.testing.allocator;
    var a: TestView = .{ .label = "A" };
    var b: TestView = .{ .label = "B" };
    var c: TestView = .{ .label = "C" };
    var t = try TestTree.init(alloc, &a);
    defer t.deinit();
    var t2 = try tab(t, alloc, &b, &a, 0, true); // [B], A
    defer t2.deinit();
    var t3 = try tab(t2, alloc, &c, &a, 99, false); // [B], A, C
    defer t3.deinit();
    var out: [8][]const u8 = undefined;
    const ls = labels(t3, &a, &out);
    try std.testing.expectEqualStrings("B", ls[0]);
    try std.testing.expectEqualStrings("A", ls[1]);
    try std.testing.expectEqualStrings("C", ls[2]);
    try std.testing.expect(b.tab_shown);
}

test "pane_tabs: switching is marks only and steps wrap" {
    const alloc = std.testing.allocator;
    var a: TestView = .{ .label = "A" };
    var b: TestView = .{ .label = "B" };
    var c: TestView = .{ .label = "C" };
    var t = try TestTree.init(alloc, &a);
    defer t.deinit();
    var t2 = try tab(t, alloc, &b, &a, null, true);
    defer t2.deinit();
    var t3 = try tab(t2, alloc, &c, &b, null, true); // A, B, [C]
    defer t3.deinit();
    const nodes_before = t3.nodes.len;
    try std.testing.expect(step(t3, &a, 1).? == &a); // C -> wraps to A
    try std.testing.expect(step(t3, &a, -1).? == &b);
    activate(t3, step(t3, &c, 1).?);
    try std.testing.expect(a.tab_shown and !b.tab_shown and !c.tab_shown);
    try std.testing.expectEqual(nodes_before, t3.nodes.len);
    try std.testing.expect(step(t3, &a, 1) != null);
    var lone: TestView = .{ .label = "L" };
    try std.testing.expect(step(t3, &lone, 1) == null);
}

test "pane_tabs: closing the shown tab shows the one before it, else after; one left dissolves" {
    const alloc = std.testing.allocator;
    var a: TestView = .{ .label = "A" };
    var b: TestView = .{ .label = "B" };
    var c: TestView = .{ .label = "C" };
    var t = try TestTree.init(alloc, &a);
    defer t.deinit();
    var t2 = try tab(t, alloc, &b, &a, null, true);
    defer t2.deinit();
    var t3 = try tab(t2, alloc, &c, &b, null, false); // A, [B], C
    defer t3.deinit();
    try std.testing.expect(b.tab_shown);

    // Close B (shown): A, the one before, takes over.
    leave(t3, &b);
    var t4 = try t3.remove(alloc, handleOf(t3, &b).?);
    defer t4.deinit();
    normalize(&t4);
    try std.testing.expect(a.tab_shown and !c.tab_shown);
    try std.testing.expect(!inGroup(&b));

    // Close A (shown, first): C, the one after, would take over - but one
    // left is no group.
    leave(t4, &a);
    var t5 = try t4.remove(alloc, handleOf(t4, &a).?);
    defer t5.deinit();
    normalize(&t5);
    try std.testing.expect(!inGroup(&c));
    try std.testing.expect(!isHidden(&c));
}

test "T4314: the heir of the tab on show is the one before it, else after; none for a hidden tab or a lone pane" {
    const alloc = std.testing.allocator;
    var a: TestView = .{ .label = "A" };
    var b: TestView = .{ .label = "B" };
    var c: TestView = .{ .label = "C" };
    var d: TestView = .{ .label = "D" };
    var t = try TestTree.init(alloc, &a);
    defer t.deinit();
    var t2 = try tab(t, alloc, &b, &a, null, true);
    defer t2.deinit();
    var t3 = try tab(t2, alloc, &c, &b, null, false); // A, [B], C
    defer t3.deinit();
    try std.testing.expectEqual(@as(?*TestView, &a), heir(t3, &b));
    // Hidden tabs have no heir: the place stays shown by B.
    try std.testing.expectEqual(@as(?*TestView, null), heir(t3, &a));
    try std.testing.expectEqual(@as(?*TestView, null), heir(t3, &c));
    activate(t3, &a); // [A], B, C: the first tab's heir is the one after.
    try std.testing.expectEqual(@as(?*TestView, &b), heir(t3, &a));
    // The heir is exactly who `leave` puts on show.
    const h = heir(t3, &a).?;
    const saved = Saved(TestView).take(t3, &a);
    leave(t3, &a);
    try std.testing.expect(h.tab_shown);
    saved.restore();
    try std.testing.expect(a.tab_shown and !b.tab_shown and inGroup(&a));
    try std.testing.expectEqual(@as(u32, 0), a.tab_rank);
    try std.testing.expect(sameGroup(&a, &c));
    // A pane in no group has no heir, and no group to share.
    try std.testing.expectEqual(@as(?*TestView, null), heir(t3, &d));
    try std.testing.expect(!sameGroup(&d, &d));
    try std.testing.expectEqual(@as(u32, 0), Saved(TestView).take(t3, &d).groupOf());
}

test "pane_tabs: untab lays the pane out beside the group and keeps the rest together" {
    const alloc = std.testing.allocator;
    var a: TestView = .{ .label = "A" };
    var b: TestView = .{ .label = "B" };
    var c: TestView = .{ .label = "C" };
    var t = try TestTree.init(alloc, &a);
    defer t.deinit();
    var t2 = try tab(t, alloc, &b, &a, null, true);
    defer t2.deinit();
    var t3 = try tab(t2, alloc, &c, &b, null, true); // A, B, [C]
    defer t3.deinit();
    var t4 = try untab(t3, alloc, &c, .right);
    defer t4.deinit();
    try std.testing.expectEqual(@as(usize, 3), leafCount(t4));
    try std.testing.expect(!inGroup(&c));
    try std.testing.expect(b.tab_shown); // the one before took over
    // Root is a split: [A,B group] | C.
    const root = t4.nodes[0].split;
    try std.testing.expectEqual(TestTree.Split.Layout.horizontal, root.layout);
    try std.testing.expect(t4.nodes[root.right.idx()].leaf == &c);
    var buf: [max_tabs]*TestView = undefined;
    try std.testing.expectEqual(root.left, span(t4, members(t4, a.tab_group, &buf)).?);
    try std.testing.expectError(error.NotATab, untab(t4, alloc, &c, .left));
}

test "pane_tabs: untabbing one of two leaves a plain pane beside it" {
    const alloc = std.testing.allocator;
    var a: TestView = .{ .label = "A" };
    var b: TestView = .{ .label = "B" };
    var t = try TestTree.init(alloc, &a);
    defer t.deinit();
    var t2 = try tab(t, alloc, &b, &a, null, true);
    defer t2.deinit();
    var t3 = try untab(t2, alloc, &b, .down);
    defer t3.deinit();
    try std.testing.expect(!inGroup(&a) and !inGroup(&b));
    try std.testing.expect(!isHidden(&a) and !isHidden(&b));
    try std.testing.expectEqual(TestTree.Split.Layout.vertical, t3.nodes[0].split.layout);
}

test "pane_tabs: a group that is no longer a span dissolves with nothing lost" {
    const alloc = std.testing.allocator;
    var a: TestView = .{ .label = "A" };
    var b: TestView = .{ .label = "B" };
    var c: TestView = .{ .label = "C" };
    var t = try threePane(alloc, &a, &b, &c); // A | (B / C)
    defer t.deinit();
    // Hand-mark A and C as a group: they are not a span (B sits between).
    a.tab_group = 900;
    a.tab_shown = true;
    c.tab_group = 900;
    c.tab_rank = 1;
    normalize(&t);
    try std.testing.expect(!inGroup(&a) and !inGroup(&c));
    try std.testing.expect(!isHidden(&a) and !isHidden(&c));
}

test "pane_tabs: normalize repairs no-shown and two-shown groups, and a stashed member leaves" {
    const alloc = std.testing.allocator;
    var a: TestView = .{ .label = "A" };
    var b: TestView = .{ .label = "B" };
    var c: TestView = .{ .label = "C" };
    var t = try TestTree.init(alloc, &a);
    defer t.deinit();
    var t2 = try tab(t, alloc, &b, &a, null, true);
    defer t2.deinit();
    var t3 = try tab(t2, alloc, &c, &b, null, true);
    defer t3.deinit();

    a.tab_shown = false;
    b.tab_shown = false;
    c.tab_shown = false;
    normalize(&t3);
    try std.testing.expect(a.tab_shown); // first in tab order

    b.tab_shown = true;
    normalize(&t3);
    try std.testing.expect(a.tab_shown and !b.tab_shown);

    // Stashing a tab untabs it first (Mac): it comes back beside the group,
    // and the rest stays a group.
    var t4 = try untab(t3, alloc, &c, .right);
    defer t4.deinit();
    c.stash_seq = 5;
    normalize(&t4);
    try std.testing.expect(!inGroup(&c));
    try std.testing.expect(inGroup(&a) and inGroup(&b));

    // A stash that skipped the untab leaves a stashed leaf inside the span:
    // the mark is cleared and, the span broken, the group dissolves with
    // every member back on show (Mac's normalize does the same).
    c.stash_seq = 0;
    var t5 = try tab(t4, alloc, &c, &a, null, false);
    defer t5.deinit();
    try std.testing.expect(inGroup(&c));
    c.stash_seq = 5;
    normalize(&t5);
    try std.testing.expect(!inGroup(&a) and !inGroup(&b) and !inGroup(&c));
    try std.testing.expect(!isInactive(&a) and !isInactive(&b));
}

test "pane_tabs: a zoom on a member zooms the whole span" {
    const alloc = std.testing.allocator;
    var a: TestView = .{ .label = "A" };
    var b: TestView = .{ .label = "B" };
    var c: TestView = .{ .label = "C" };
    var t = try threePane(alloc, &a, &b, &c); // A | (B / C)
    defer t.deinit();
    var t2 = try tab(t, alloc, &a, &b, null, true); // B,[A] / C
    defer t2.deinit();
    t2.zoom(handleOf(t2, &a).?);
    normalize(&t2);
    var buf: [max_tabs]*TestView = undefined;
    try std.testing.expectEqual(span(t2, members(t2, b.tab_group, &buf)).?, t2.zoomed.?);
    try std.testing.expect(t2.zoomed.? != handleOf(t2, &a).?);
}

test "pane_tabs: placeOf is the span for a tab and the leaf otherwise" {
    const alloc = std.testing.allocator;
    var a: TestView = .{ .label = "A" };
    var b: TestView = .{ .label = "B" };
    var c: TestView = .{ .label = "C" };
    var t = try threePane(alloc, &a, &b, &c);
    defer t.deinit();
    var t2 = try tab(t, alloc, &c, &b, null, true); // A | (B,[C] together)
    defer t2.deinit();
    const p = placeOf(t2, &b).?;
    try std.testing.expectEqual(p, placeOf(t2, &c).?);
    try std.testing.expect(t2.nodes[p.idx()] == .split);
    try std.testing.expectEqual(handleOf(t2, &a).?, placeOf(t2, &a).?);
}

test "pane_tabs: moveTab reorders, and refuses a pane that is not a tab" {
    const alloc = std.testing.allocator;
    var a: TestView = .{ .label = "A" };
    var b: TestView = .{ .label = "B" };
    var c: TestView = .{ .label = "C" };
    var t = try TestTree.init(alloc, &a);
    defer t.deinit();
    var t2 = try tab(t, alloc, &b, &a, null, true);
    defer t2.deinit();
    var t3 = try tab(t2, alloc, &c, &b, null, true); // A, B, C
    defer t3.deinit();
    try moveTab(t3, &c, 0); // C, A, B
    var out: [8][]const u8 = undefined;
    var ls = labels(t3, &a, &out);
    try std.testing.expectEqualStrings("C", ls[0]);
    try std.testing.expectEqualStrings("A", ls[1]);
    try std.testing.expectEqualStrings("B", ls[2]);
    try moveTab(t3, &c, 2); // A, B, C
    ls = labels(t3, &a, &out);
    try std.testing.expectEqualStrings("A", ls[0]);
    try std.testing.expectEqualStrings("C", ls[2]);
    var lone: TestView = .{ .label = "L" };
    try std.testing.expectError(error.NotATab, moveTab(t3, &lone, 0));
}

test "pane_tabs: tabbing onto a pane outside the tree is refused" {
    const alloc = std.testing.allocator;
    var a: TestView = .{ .label = "A" };
    var b: TestView = .{ .label = "B" };
    var x: TestView = .{ .label = "X" };
    var t = try TestTree.init(alloc, &a);
    defer t.deinit();
    try std.testing.expectError(error.NotInTree, tab(t, alloc, &b, &x, null, true));
}

test "pane_tabs: a stashed pane tabbed in is unstashed and on show" {
    const alloc = std.testing.allocator;
    var a: TestView = .{ .label = "A" };
    var b: TestView = .{ .label = "B" };
    var c: TestView = .{ .label = "C" };
    var t = try threePane(alloc, &a, &b, &c);
    defer t.deinit();
    c.stash_seq = 3;
    var t2 = try tab(t, alloc, &c, &a, null, true);
    defer t2.deinit();
    try std.testing.expectEqual(@as(u64, 0), c.stash_seq);
    try std.testing.expect(c.tab_shown and !isHidden(&c));
    try std.testing.expect(isHidden(&a));
}

test "pane_tabs: a zoom that follows a span shows the member on show; under finds the span's leaves" {
    const alloc = std.testing.allocator;
    var a: TestView = .{ .label = "A" };
    var b: TestView = .{ .label = "B" };
    var c: TestView = .{ .label = "C" };
    var t = try threePane(alloc, &a, &b, &c);
    defer t.deinit();
    // C becomes a tab of A's place, behind A.
    var t2 = try tab(t, alloc, &c, &a, null, false);
    defer t2.deinit();
    const place = placeOf(t2, &a).?;
    try std.testing.expect(t2.nodes[place.idx()] == .split);
    try std.testing.expectEqual(&a, zoomShown(t2, place).?);
    activate(t2, &c);
    try std.testing.expectEqual(&c, zoomShown(t2, place).?);
    // A leaf's zoom shows the leaf, hidden or not.
    try std.testing.expectEqual(&b, zoomShown(t2, handleOf(t2, &b).?).?);
    try std.testing.expect(under(t2, place, &a) and under(t2, place, &c));
    try std.testing.expect(!under(t2, place, &b));
}

test "pane_tabs: tradeMarks hands a group's place to the pane swapped into it" {
    var a: TestView = .{ .label = "A", .tab_group = 7, .tab_rank = 1, .tab_shown = true };
    var x: TestView = .{ .label = "X" };
    tradeMarks(&a, &x);
    try std.testing.expect(!inGroup(&a) and !isHidden(&a));
    try std.testing.expectEqual(@as(u32, 7), x.tab_group);
    try std.testing.expectEqual(@as(u32, 1), x.tab_rank);
    try std.testing.expect(x.tab_shown);
    // Two members of one group keep their own marks.
    var b: TestView = .{ .label = "B", .tab_group = 7, .tab_rank = 0, .tab_shown = false };
    tradeMarks(&x, &b);
    try std.testing.expect(x.tab_shown and !b.tab_shown);
    try std.testing.expectEqual(@as(u32, 0), b.tab_rank);
}

test "pane_tabs: an inactive tab is hidden from the stash's layout walks, and a tab may be stashed" {
    const pane_stash = @import("pane_stash.zig");
    const alloc = std.testing.allocator;
    var a: TestView = .{ .label = "A" };
    var b: TestView = .{ .label = "B" };
    var t = try TestTree.init(alloc, &a);
    defer t.deinit();
    var t2 = try tab(t, alloc, &b, &a, null, false); // A on show, B behind
    defer t2.deinit();
    try std.testing.expectEqual(@as(usize, 1), pane_stash.visibleLeafCount(t2));
    try std.testing.expect(!pane_stash.isVisiblySplit(t2));
    try std.testing.expect(!pane_stash.subtreeVisible(t2, handleOf(t2, &b).?));
    try std.testing.expectEqual(&a, pane_stash.keepOrFirstVisible(t2, &b).?);
    var vis = try pane_stash.visibleClone(t2, alloc);
    defer vis.deinit();
    try std.testing.expectEqual(@as(usize, 1), leafCount(vis));
    // The only pane on show is a tab: stashing it is allowed, its group has
    // another member to take its place.
    try pane_stash.checkStash(t2, &a);
}

test "T4306: a recorded group comes back with its members, order and shown tab" {
    const alloc = std.testing.allocator;
    var a: TestView = .{ .label = "A" };
    var b: TestView = .{ .label = "B" };
    var c: TestView = .{ .label = "C" };
    var t = try TestTree.init(alloc, &a);
    defer t.deinit();
    var t2 = try tab(t, alloc, &b, &a, null, true); // A, [B]
    defer t2.deinit();
    var t3 = try tab(t2, alloc, &c, &b, null, false); // A, [B], C
    defer t3.deinit();
    activate(t3, &a); // [A], B, C

    const ma = recordedMark(t3, &a).?;
    const mb = recordedMark(t3, &b).?;
    const mc = recordedMark(t3, &c).?;
    try std.testing.expectEqual(Mark{ .group = 0, .index = 0, .active = true }, ma);
    try std.testing.expectEqual(Mark{ .group = 0, .index = 1, .active = null }, mb);
    try std.testing.expectEqual(Mark{ .group = 0, .index = 2, .active = null }, mc);

    // A fresh restore: the same tree shape, no marks, then the manifest's.
    for ([_]*TestView{ &a, &b, &c }) |v| clear(v);
    const rec = [_]Recorded(TestView){
        .{ .view = &c, .mark = mc },
        .{ .view = &a, .mark = ma },
        .{ .view = &b, .mark = mb },
    };
    applyRecorded(&t3, &rec);
    var out: [8][]const u8 = undefined;
    const ls = labels(t3, &b, &out);
    try std.testing.expectEqual(@as(usize, 3), ls.len);
    try std.testing.expectEqualStrings("A", ls[0]);
    try std.testing.expectEqualStrings("B", ls[1]);
    try std.testing.expectEqualStrings("C", ls[2]);
    try std.testing.expect(activeTab(t3, &c) == &a);
    try std.testing.expect(isInactive(&b) and isInactive(&c));
}

test "T4306: a recorded group that is no longer a span dissolves with every pane on show" {
    const alloc = std.testing.allocator;
    var a: TestView = .{ .label = "A" };
    var b: TestView = .{ .label = "B" };
    var c: TestView = .{ .label = "C" };
    var t = try threePane(alloc, &a, &b, &c); // A | (B / C)
    defer t.deinit();
    // A and C are not exactly the leaves of one subtree: B sits among them.
    const rec = [_]Recorded(TestView){
        .{ .view = &a, .mark = .{ .group = 0, .index = 0, .active = true } },
        .{ .view = &c, .mark = .{ .group = 0, .index = 1 } },
    };
    applyRecorded(&t, &rec);
    for ([_]*TestView{ &a, &b, &c }) |v| {
        try std.testing.expect(!inGroup(v));
        try std.testing.expect(!isHidden(v));
    }
}

test "T4306: a group of one dissolves, no active puts the first on show, strangers are ignored" {
    const alloc = std.testing.allocator;
    var a: TestView = .{ .label = "A" };
    var b: TestView = .{ .label = "B" };
    var c: TestView = .{ .label = "C" };
    var stranger: TestView = .{ .label = "X" };
    var t = try threePane(alloc, &a, &b, &c); // A | (B / C)
    defer t.deinit();
    const rec = [_]Recorded(TestView){
        // Group 7: B and C, the span (B / C), neither recorded active.
        .{ .view = &c, .mark = .{ .group = 7, .index = 1 } },
        .{ .view = &b, .mark = .{ .group = 7, .index = 0 } },
        // Group 3: A alone (its partner was lost) - dissolves.
        .{ .view = &a, .mark = .{ .group = 3, .index = 0, .active = true } },
        // Not in the tree: ignored, and never marked.
        .{ .view = &stranger, .mark = .{ .group = 7, .index = 2, .active = true } },
    };
    applyRecorded(&t, &rec);
    try std.testing.expect(!inGroup(&a) and !isHidden(&a));
    try std.testing.expect(!inGroup(&stranger));
    try std.testing.expect(b.tab_group != 0 and b.tab_group == c.tab_group);
    try std.testing.expect(activeTab(t, &c) == &b);
    try std.testing.expect(isInactive(&c));
}

test "T4306: a stashed member leaves its recorded group" {
    const alloc = std.testing.allocator;
    var a: TestView = .{ .label = "A" };
    var b: TestView = .{ .label = "B" };
    var c: TestView = .{ .label = "C" };
    var t = try threePane(alloc, &a, &b, &c); // A | (B / C)
    defer t.deinit();
    c.stash_seq = 1; // the stash was applied first
    const rec = [_]Recorded(TestView){
        .{ .view = &b, .mark = .{ .group = 0, .index = 0, .active = true } },
        .{ .view = &c, .mark = .{ .group = 0, .index = 1 } },
    };
    applyRecorded(&t, &rec);
    try std.testing.expect(!inGroup(&b) and !inGroup(&c));
    try std.testing.expect(!isHidden(&b));
}
