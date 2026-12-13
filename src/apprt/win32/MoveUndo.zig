//! Undo for a pane DRAG inside one window, on the desktop (T4317).
//!
//! Mac registers every pane move under one undo action, "Move Pane"
//! (`PaneMoveCoordinator.commit`): Cmd+Z puts every tree the move touched
//! back as it was, as ONE step, and Cmd+Shift+Z moves it again. Linux has the
//! same (T3706, `gtk/CloseUndo.zig`). This is the Windows half, on the same
//! per-window stack as a closed pane and a `+rearrange` (`CloseUndo.zig`,
//! `LayoutUndo.zig`), so Ctrl+Shift+Z and Ctrl+Shift+Y reach it in the order
//! things happened.
//!
//! A `Record` is the tabs a drop touched - the tab the pane left and the tab
//! it joined, one tab for a move in place - each by pane identity
//! (`layout_undo.Shape`, stash marks included), plus every pane's tab-group
//! marks (T4276) and the window's stacked rows. It keeps no pane alive: a
//! move ends nothing, so there is nothing to park. Undo rebuilds those tabs
//! TOGETHER (`move_undo_rules.rebuildAcross`), so the pane goes back to the
//! tab it came from; a pane opened since stays where it is and one closed
//! since is pruned. Applying a record returns the record of what it
//! replaced, which is the redo - and the redo's undo, and so on.
//!
//! What is NOT recorded yet (T4321): a drop that creates or empties a tab or
//! a window - a new tab, a pop-out, a cross-window drop, a tab's only pane
//! carried away. `commit` finds the tab set changed and records nothing, so
//! undo never half-restores one.

const std = @import("std");
const Allocator = std.mem.Allocator;

const App = @import("App.zig");
const Window = @import("Window.zig");
const PaneView = @import("PaneView.zig");
const LayoutUndo = @import("LayoutUndo.zig");
const SplitTree = @import("../../datastruct/split_tree.zig").SplitTree;
const move_undo_rules = @import("../gtk/move_undo_rules.zig");
const pane_id = @import("../ipc/pane_id.zig");
const pane_stash = @import("pane_stash.zig");
const pane_tabs = @import("pane_tabs.zig");
const pane_stack_state = @import("pane_stack_state.zig");

const log = std.log.scoped(.move_undo);

const Tree = SplitTree(PaneView);
const Shape = LayoutUndo.Shape;

/// One tab a move touched, by identity.
pub const Side = struct {
    tab_uuid: pane_id.Buf,
    /// Its layout, stash marks included. Owned.
    shape: Shape,
    /// The pane with the caret in it.
    active: pane_id.Buf,
};

/// A pane's place in a tab group (T4276), verbatim. Group ids are unique for
/// the life of the app, so the raw numbers put the same groups back.
pub const TabMark = struct {
    id: pane_id.Buf,
    group: u32,
    rank: u32,
    shown: bool,
};

pub const Record = struct {
    window: *Window,
    sides: [2]Side,
    n: usize,
    /// Every pane of those tabs. Owned.
    marks: []TabMark,
    /// Which panes of each stacked row were on show (T2126). Owned.
    stack: ?pane_stack_state.Saved,
    /// The tab on show.
    shown_tab: pane_id.Buf,

    pub fn deinit(self: *Record, gpa: Allocator) void {
        for (self.sides[0..self.n]) |*s| s.shape.deinit(gpa);
        gpa.free(self.marks);
        if (self.stack) |*st| st.deinit(gpa);
        self.* = undefined;
    }

    /// Whether `other` describes the same trees and marks: a drop that
    /// changed nothing records nothing.
    fn sameAs(self: *const Record, other: *const Record) bool {
        if (self.n != other.n) return false;
        for (self.sides[0..self.n], other.sides[0..other.n]) |*a, *b| {
            if (!pane_id.eql(&a.tab_uuid, &b.tab_uuid)) return false;
            if (!a.shape.eql(&b.shape)) return false;
        }
        if (self.marks.len != other.marks.len) return false;
        for (self.marks, other.marks) |a, b| if (!std.meta.eql(a, b)) return false;
        return true;
    }
};

fn idOf(v: *const PaneView) pane_id.Buf {
    return v.paneId()[0..pane_id.len].*;
}

fn findTab(window: *Window, uuid: *const pane_id.Buf) ?usize {
    for (0..window.tab_count) |t| {
        if (pane_id.eql(window.tabUuid(t), uuid)) return t;
    }
    return null;
}

/// Record tabs `tabs` (one or two indices; a repeat counts once) of `window`
/// as they stand now. Take it BEFORE the drop touches any mark.
pub fn capture(gpa: Allocator, window: *Window, tabs: []const usize) Allocator.Error!Record {
    std.debug.assert(tabs.len >= 1 and tabs.len <= 2);
    var rec: Record = .{
        .window = window,
        .sides = undefined,
        .n = 0,
        .marks = &.{},
        .stack = null,
        .shown_tab = undefined,
    };
    errdefer {
        for (rec.sides[0..rec.n]) |*s| s.shape.deinit(gpa);
        gpa.free(rec.marks);
    }
    var marks: std.ArrayListUnmanaged(TabMark) = .empty;
    errdefer marks.deinit(gpa);
    for (tabs, 0..) |t, i| {
        if (i == 1 and tabs[0] == t) break;
        const tree = &window.tab_trees[t];
        var side: Side = .{
            .tab_uuid = undefined,
            .shape = try LayoutUndo.capture(gpa, tree),
            .active = idOf(window.tab_active_pane[t]),
        };
        @memcpy(&side.tab_uuid, window.tabUuid(t)[0..pane_id.len]);
        rec.sides[rec.n] = side;
        rec.n += 1;
        var it = tree.iterator();
        while (it.next()) |entry| try marks.append(gpa, .{
            .id = idOf(entry.view),
            .group = entry.view.tab_group,
            .rank = entry.view.tab_rank,
            .shown = entry.view.tab_shown,
        });
    }
    rec.marks = try marks.toOwnedSlice(gpa);
    @memcpy(&rec.shown_tab, window.tabUuid(window.active_tab)[0..pane_id.len]);
    rec.stack = window.stackSaved();
    return rec;
}

/// A drop has just been committed: register `before` (taken by `capture`
/// before it) for its undo. Takes over `before` on every path. Records
/// nothing when the drop changed nothing, when undo is off, or when a tab it
/// recorded is gone (T4321's shapes).
pub fn commit(app: *App, before: Record) void {
    var rec = before;
    const gpa = app.core_app.alloc;
    const window = rec.window;
    if (!app.close_undo.parkable(window)) return rec.deinit(gpa);
    var tabs: [2]usize = undefined;
    for (rec.sides[0..rec.n], 0..) |*s, i| {
        tabs[i] = findTab(window, &s.tab_uuid) orelse {
            log.info("pane move not undoable: a tab it touched is gone", .{});
            return rec.deinit(gpa);
        };
    }
    var after = capture(gpa, window, tabs[0..rec.n]) catch return rec.deinit(gpa);
    defer after.deinit(gpa);
    if (rec.sameAs(&after)) return rec.deinit(gpa);
    app.close_undo.parkMove(window, rec) catch return rec.deinit(gpa);
    log.info("pane move recorded for undo ({} tab(s))", .{rec.n});
}

/// Put the trees `rec` describes back. Consumes `rec`. Returns the record of
/// what it replaced - what a redo (or the next undo) puts back - or null when
/// it could not be applied, in which case nothing changed.
pub fn apply(app: *App, rec_in: Record) ?Record {
    var rec = rec_in;
    const gpa = app.core_app.alloc;
    defer rec.deinit(gpa);
    const window = rec.window;

    var tabs: [2]usize = undefined;
    var current: [2]?*const Tree = undefined;
    var shapes: [2]Shape = undefined;
    for (rec.sides[0..rec.n], 0..) |*s, i| {
        tabs[i] = findTab(window, &s.tab_uuid) orelse {
            log.info("undo: pane move not restored, its tab is gone", .{});
            return null;
        };
        current[i] = &window.tab_trees[tabs[i]];
        shapes[i] = s.shape;
    }
    const n = rec.n;

    const rebuilt = move_undo_rules.rebuildAcross(
        PaneView,
        pane_id.Buf,
        gpa,
        shapes[0..n],
        current[0..n],
        idOf,
    ) catch return null;
    // A tab the rebuild would leave empty (every pane of it closed since):
    // leave things as they are rather than close a tab nobody asked to.
    for (rebuilt) |*t| if (t.isEmpty()) {
        move_undo_rules.freeAll(PaneView, gpa, rebuilt);
        return null;
    };
    const inverse = capture(gpa, window, tabs[0..n]) catch {
        move_undo_rules.freeAll(PaneView, gpa, rebuilt);
        return null;
    };

    // Nothing below fails. Swap every tree; each rebuilt tree holds its own
    // reference on every pane in it, so releasing the old ones ends nothing.
    for (tabs[0..n], rebuilt) |t, tree| {
        var old = window.tab_trees[t];
        window.tab_trees[t] = tree;
        old.deinit();
    }
    gpa.free(rebuilt);

    for (rec.sides[0..n], tabs[0..n]) |*s, t| {
        const tree = &window.tab_trees[t];
        const Find = struct {
            fn f(tr: *const Tree, id: pane_id.Buf) ?*PaneView {
                var it = tr.iterator();
                while (it.next()) |entry| if (pane_id.eql(entry.view.paneId(), &id)) return entry.view;
                return null;
            }
        };
        s.shape.restoreStash(@as(*const Tree, tree), Find.f);
        var it = tree.iterator();
        while (it.next()) |entry| {
            for (rec.marks) |m| if (pane_id.eql(entry.view.paneId(), &m.id)) {
                entry.view.tab_group = m.group;
                entry.view.tab_rank = m.rank;
                entry.view.tab_shown = m.shown;
                break;
            };
        }
        _ = pane_stash.normalize(tree);
        pane_tabs.normalize(tree);
        if (rec.stack) |*st| window.restoreStackRows(t, st);
        const focus = Find.f(tree, s.active);
        if (pane_stash.keepOrFirstVisible(tree.*, focus)) |f| window.tab_active_pane[t] = f;
    }

    const shown = findTab(window, &rec.shown_tab) orelse window.active_tab;
    for (tabs[0..n]) |t| if (t != shown) window.setTabSurfacesVisible(t, false);
    if (shown != window.active_tab) {
        window.selectTabIndex(shown);
    } else {
        for (tabs[0..n]) |t| if (t == shown) window.heroOnTreeChanged(t);
        window.layoutSplits();
        if (window.tab_active_pane[shown].hwnd()) |h| App.deferSetFocus(h);
    }
    window.updateWindowTitle();
    app.markLayoutDirty();
    log.info("undo: pane move put back ({} tab(s))", .{n});
    return inverse;
}
