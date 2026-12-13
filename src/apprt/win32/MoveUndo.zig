//! Undo for a pane DRAG, on the desktop (T4317, T4321).
//!
//! Mac registers every pane move under one undo action, "Move Pane"
//! (`PaneMoveCoordinator.commit` / `crossWindowCommit`): Cmd+Z puts every
//! tree the move touched back as it was, as ONE step, and Cmd+Shift+Z moves
//! it again. Linux has the same (T3706, `gtk/CloseUndo.zig`). This is the
//! Windows half, on the same stack as a closed pane and a `+rearrange`
//! (`CloseUndo.zig`, `LayoutUndo.zig`), so Ctrl+Shift+Z and Ctrl+Shift+Y reach
//! it in the order things happened.
//!
//! A `Record` is the tabs a drop touched - the tab the pane left, the tab it
//! joined, and a tab the drop made - each a `Side`: its window, its identity
//! and place in the strip, its title and colour, and its layout by pane
//! identity (`layout_undo.Shape`, stash marks included), plus every pane's
//! tab-group marks (T4276) and the window's stacked rows. It keeps no pane
//! alive: a move ends nothing, so there is nothing to park.
//!
//! A side can be ABSENT - an empty shape - and its window can be GONE - null.
//! That is the whole of T4321, and it is symmetric:
//!
//!   * a tab the drop MADE (a new-tab drop, a pop-out's tab) is absent in the
//!     record taken before it; the undo rebuilds it empty and takes its slot
//!     away, and a window left with no tab closes, as a pop-out's does;
//!   * a tab the drop EMPTIED (a tab's only pane carried off) is present in
//!     that record and missing when it is applied; the undo puts the tab back
//!     at its place in the strip with its identity, title and colour - and in
//!     a window of its own at its old frame when the window went with it.
//!
//! Undo rebuilds every side TOGETHER (`move_undo_rules.rebuildAcross`), so
//! the pane goes back to the tab it came from; a pane opened since stays
//! where it is and one closed since is pruned. Applying a record returns the
//! record of what it replaced, which is the redo - and the redo's undo.
//!
//! A record that spans two windows, or names one that is gone, belongs to no
//! single window: `ownerKey` gives it the shared key, so either window's
//! Ctrl+Shift+Z reaches it (`move_undo_rules.ownerFor`, the Linux rule). A
//! window that closes takes every record naming it along (`references`) -
//! unless a move emptied it (T4322): then every record naming it is told the
//! window is gone, by a token (`Side.gone`), and the window an undo opens in
//! its place takes the token's records over (`CloseUndo.windowBack`). So the
//! chain stays one: pop a pane out, drag it home, undo, undo - it is back
//! where it started, as on the Mac.

const std = @import("std");
const Allocator = std.mem.Allocator;

const App = @import("App.zig");
const Window = @import("Window.zig");
const PaneView = @import("PaneView.zig");
const LayoutUndo = @import("LayoutUndo.zig");
const close_undo = @import("close_undo.zig");
const SplitTree = @import("../../datastruct/split_tree.zig").SplitTree;
const move_undo_rules = @import("../gtk/move_undo_rules.zig");
const pane_id = @import("../ipc/pane_id.zig");
const pane_stash = @import("pane_stash.zig");
const pane_tabs = @import("pane_tabs.zig");
const pane_stack_state = @import("pane_stack_state.zig");
const tab_color = @import("tab_color.zig");
const w32 = @import("win32.zig");

const log = std.log.scoped(.move_undo);

const Tree = SplitTree(PaneView);
const Shape = LayoutUndo.Shape;

/// The most tabs one drop touches: the tab it left, the tab on show it was
/// dropped into, and one it made or joined.
pub const max_sides = 3;

/// A window's own state, for putting it back when a move emptied it.
pub const WindowMeta = struct {
    /// Its frame on screen; null for a workspace parked off screen.
    frame: ?w32.RECT = null,
    maximized: bool = false,
    force_opaque: bool = false,
    /// Its IPC name, so `--target=<name>` reaches the window that comes
    /// back. Owned.
    name: ?[]u8 = null,

    fn of(gpa: Allocator, window: *Window) WindowMeta {
        var m: WindowMeta = .{ .force_opaque = window.isForcedOpaque() };
        if (window.hwnd) |h| {
            var r: w32.RECT = undefined;
            if (w32.GetWindowRect(h, &r) != 0) m.frame = r;
            m.maximized = w32.IsZoomed(h) != 0;
        }
        if (window.ipc_name) |n| m.name = gpa.dupe(u8, n) catch null;
        return m;
    }

    fn dupe(self: *const WindowMeta, gpa: Allocator) WindowMeta {
        var m = self.*;
        m.name = if (self.name) |n| gpa.dupe(u8, n) catch null else null;
        return m;
    }

    fn deinit(self: *WindowMeta, gpa: Allocator) void {
        if (self.name) |n| gpa.free(n);
        self.name = null;
    }
};

/// One tab a move touched, by identity.
pub const Side = struct {
    /// The window it is in. Null: the window is gone - a move emptied it -
    /// and applying the record opens one at `win.frame`.
    window: ?*Window,
    /// With `window` null, which gone window (T4322, `CloseUndo.goneToken`):
    /// every record naming it carries the same token, so the window one undo
    /// opens is the window the next one puts its panes back into. 0 otherwise.
    gone: u64 = 0,
    win: WindowMeta,
    tab_uuid: pane_id.Buf,
    /// Its place in the strip, for putting it back there.
    tab_index: usize,
    title: [256]u16,
    title_len: u16,
    title_pinned: bool,
    color: tab_color.TabColor,
    /// Whether it was the tab on show in its window.
    shown: bool,
    /// Its layout, stash marks included. Owned. No nodes: there was no such
    /// tab (`present`).
    shape: Shape,
    /// The pane with the caret in it, when present.
    active: pane_id.Buf,
    /// Which panes of each stacked row were on show (T2126). Owned.
    stack: ?pane_stack_state.Saved,

    pub fn present(self: *const Side) bool {
        return self.shape.nodes.len > 0;
    }

    fn deinit(self: *Side, gpa: Allocator) void {
        self.shape.deinit(gpa);
        self.win.deinit(gpa);
        if (self.stack) |*st| st.deinit(gpa);
    }

    /// The same tab with no layout: what the record says of a tab that did
    /// not exist (`commit`'s landing tab) or no longer does (`snapshot`).
    fn absentLike(self: *const Side, gpa: Allocator, window: ?*Window) Side {
        var s = self.*;
        s.window = window;
        s.win = self.win.dupe(gpa);
        s.shape = .{ .nodes = &.{}, .zoomed = null };
        s.stack = null;
        s.shown = false;
        return s;
    }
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
    sides: [max_sides]Side,
    n: usize,
    /// Every pane of the present tabs. Owned.
    marks: []TabMark,

    pub fn deinit(self: *Record, gpa: Allocator) void {
        for (self.sides[0..self.n]) |*s| s.deinit(gpa);
        gpa.free(self.marks);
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

    /// The undo-stack key: the one window every side is in, else `shared`.
    pub fn ownerKey(self: *const Record, shared: usize) usize {
        var keys: [max_sides]usize = undefined;
        for (self.sides[0..self.n], 0..) |*s, i| keys[i] = if (s.window) |w| @intFromPtr(w) else shared;
        return move_undo_rules.ownerFor(keys[0..self.n], shared);
    }

    /// Whether a side lives in `window`: closing it leaves the record unable
    /// to name the window it means.
    pub fn references(self: *const Record, window: *const Window) bool {
        for (self.sides[0..self.n]) |*s| if (s.window == window) return true;
        return false;
    }
};

/// A tab to record: `window`'s tab `tab`.
pub const Place = struct { window: *Window, tab: usize };

/// What `begin` hands `commit`: the record before the drop, and every tab
/// the windows it touched had, to tell a tab the drop MADE from one it
/// joined without recording.
pub const Pending = struct {
    rec: Record,
    known: std.ArrayListUnmanaged(Known),

    pub const Known = struct { window: *Window, uuid: pane_id.Buf };

    pub fn deinit(self: *Pending, gpa: Allocator) void {
        self.rec.deinit(gpa);
        self.known.deinit(gpa);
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

/// A window a record can still put tabs in: one of the app's, not on its way
/// out, holding a tab.
fn live(app: *App, window: *Window) bool {
    return app.hasWindow(window) and !window.closing and window.tab_count > 0;
}

fn captureSide(gpa: Allocator, window: *Window, t: usize) Allocator.Error!Side {
    var side: Side = .{
        .window = window,
        .win = .{},
        .tab_uuid = undefined,
        .tab_index = t,
        .title = window.tab_titles[t],
        .title_len = window.tab_title_lens[t],
        .title_pinned = window.tab_title_pinned[t],
        .color = window.tab_colors[t],
        .shown = t == window.active_tab,
        .shape = try LayoutUndo.capture(gpa, &window.tab_trees[t]),
        .active = idOf(window.tab_active_pane[t]),
        .stack = null,
    };
    @memcpy(&side.tab_uuid, window.tabUuid(t)[0..pane_id.len]);
    side.win = WindowMeta.of(gpa, window);
    side.stack = window.stackSaved();
    return side;
}

fn appendMarks(gpa: Allocator, marks: *std.ArrayListUnmanaged(TabMark), tree: *const Tree) Allocator.Error!void {
    var it = tree.iterator();
    while (it.next()) |entry| try marks.append(gpa, .{
        .id = idOf(entry.view),
        .group = entry.view.tab_group,
        .rank = entry.view.tab_rank,
        .shown = entry.view.tab_shown,
    });
}

/// Record `places` as they stand now (a repeat counts once). Take it BEFORE
/// the drop touches any mark.
pub fn begin(gpa: Allocator, places: []const Place) Allocator.Error!Pending {
    std.debug.assert(places.len >= 1 and places.len <= max_sides);
    var p: Pending = .{
        .rec = .{ .sides = undefined, .n = 0, .marks = &.{} },
        .known = .empty,
    };
    errdefer p.deinit(gpa);
    var marks: std.ArrayListUnmanaged(TabMark) = .empty;
    errdefer marks.deinit(gpa);
    outer: for (places) |pl| {
        for (p.rec.sides[0..p.rec.n]) |*s| {
            if (s.window == pl.window and s.tab_index == pl.tab) continue :outer;
        }
        p.rec.sides[p.rec.n] = try captureSide(gpa, pl.window, pl.tab);
        p.rec.n += 1;
        try appendMarks(gpa, &marks, &pl.window.tab_trees[pl.tab]);
        for (p.known.items) |k| if (k.window == pl.window) continue :outer;
        for (0..pl.window.tab_count) |t| {
            var k: Pending.Known = .{ .window = pl.window, .uuid = undefined };
            @memcpy(&k.uuid, pl.window.tabUuid(t)[0..pane_id.len]);
            try p.known.append(gpa, k);
        }
    }
    gpa.free(p.rec.marks);
    p.rec.marks = try marks.toOwnedSlice(gpa);
    return p;
}

/// The sides of `rec` as they stand NOW: the same tabs by identity, absent
/// where the tab is gone and window-less where the window is.
fn snapshot(gpa: Allocator, app: *App, rec: *const Record) Allocator.Error!Record {
    var out: Record = .{ .sides = undefined, .n = 0, .marks = &.{} };
    errdefer out.deinit(gpa);
    var marks: std.ArrayListUnmanaged(TabMark) = .empty;
    errdefer marks.deinit(gpa);
    for (rec.sides[0..rec.n]) |*s| {
        const w: ?*Window = if (s.window) |win| (if (live(app, win)) win else null) else null;
        const t: ?usize = if (w) |win| findTab(win, &s.tab_uuid) else null;
        if (t) |tab| {
            out.sides[out.n] = try captureSide(gpa, w.?, tab);
            out.n += 1;
            try appendMarks(gpa, &marks, &w.?.tab_trees[tab]);
        } else {
            out.sides[out.n] = s.absentLike(gpa, w);
            // A window that stopped being live under this record is closing:
            // the move just made emptied it (T4322).
            if (w == null) if (s.window) |win| {
                out.sides[out.n].gone = app.close_undo.goneToken(win);
            };
            out.n += 1;
        }
    }
    gpa.free(out.marks);
    out.marks = try marks.toOwnedSlice(gpa);
    return out;
}

/// A drop has just been committed: register the record `begin` took before
/// it for its undo. `view` is the pane that was carried. Takes over `pending`
/// on every path. Records nothing when the drop changed nothing, when undo is
/// off, or when the pane landed in a tab that existed before but was not
/// recorded - an undo then could only half-restore it.
pub fn commit(app: *App, pending_in: Pending, view: *PaneView) void {
    var pending = pending_in;
    const gpa = app.core_app.alloc;
    defer pending.deinit(gpa);
    const rec = &pending.rec;

    const lw = view.parentWindow();
    if (!app.close_undo.parkable(lw)) return;
    const lt = lw.findTabIndex(view) orelse return;

    // Where the pane landed. A tab the record does not name is one the drop
    // MADE - absent before it - unless that window had it all along.
    const named = for (rec.sides[0..rec.n]) |*s| {
        if (s.window == lw and pane_id.eql(&s.tab_uuid, lw.tabUuid(lt)[0..pane_id.len])) break true;
    } else false;
    if (!named) {
        for (pending.known.items) |k| if (k.window == lw and pane_id.eql(&k.uuid, lw.tabUuid(lt)[0..pane_id.len])) {
            log.info("pane move not undoable: it landed in a tab nobody recorded", .{});
            return;
        };
        if (rec.n == max_sides) return;
        var made = captureSide(gpa, lw, lt) catch return;
        defer made.deinit(gpa);
        rec.sides[rec.n] = made.absentLike(gpa, lw);
        rec.n += 1;
    }

    var after = snapshot(gpa, app, rec) catch return;
    defer after.deinit(gpa);
    if (rec.sameAs(&after)) return;

    // A window the drop emptied is closing: the undo opens it again.
    for (rec.sides[0..rec.n], after.sides[0..after.n]) |*s, *a| {
        if (a.window == null) {
            s.window = null;
            s.gone = a.gone;
        }
    }
    const key = rec.ownerKey(app.close_undo.sharedOwner());
    app.close_undo.parkMove(key, pending.rec) catch return;
    pending.rec = .{ .sides = undefined, .n = 0, .marks = &.{} };
    log.info("pane move recorded for undo ({} tab(s))", .{after.n});
}

/// Put the trees `rec` describes back. Consumes `rec`. Returns the record of
/// what it replaced - what a redo (or the next undo) puts back - or null when
/// it could not be applied, in which case nothing changed.
pub fn apply(app: *App, rec_in: Record) ?Record {
    var rec = rec_in;
    const gpa = app.core_app.alloc;
    defer rec.deinit(gpa);
    const n = rec.n;

    var windows: [max_sides]?*Window = undefined;
    var tabs: [max_sides]?usize = undefined;
    var current: [max_sides]?*const Tree = undefined;
    var shapes: [max_sides]Shape = undefined;
    for (rec.sides[0..n], 0..) |*s, i| {
        windows[i] = s.window;
        tabs[i] = null;
        current[i] = null;
        shapes[i] = s.shape;
        if (s.window) |w| {
            if (!live(app, w)) {
                log.info("undo: pane move not restored, a window it names is gone", .{});
                return null;
            }
            tabs[i] = findTab(w, &s.tab_uuid);
            if (tabs[i]) |t| current[i] = &w.tab_trees[t];
        }
        // A tab that should be there and is not, in a window that is: that
        // window must be where it lived (a pane moved since cannot make one).
    }

    const rebuilt = move_undo_rules.rebuildAcross(
        PaneView,
        pane_id.Buf,
        gpa,
        shapes[0..n],
        current[0..n],
        idOf,
    ) catch return null;
    var rebuilt_owned = true;
    defer if (rebuilt_owned) move_undo_rules.freeAll(PaneView, gpa, rebuilt);
    // A tab the record has, rebuilt empty (every pane of it closed since):
    // leave things as they are rather than close a tab nobody asked to.
    for (rec.sides[0..n], rebuilt) |*s, *t| if (s.present() and t.isEmpty()) return null;

    var inverse = snapshot(gpa, app, &rec) catch return null;
    var inverse_owned = true;
    defer if (inverse_owned) inverse.deinit(gpa);

    // Windows to open again, BEFORE anything moves: a failure here changes
    // nothing.
    var opened: [max_sides]?*Window = .{null} ** max_sides;
    for (rec.sides[0..n], 0..) |*s, i| {
        if (windows[i] != null or rebuilt[i].isEmpty()) continue;
        // Two tabs of one gone window come back in one window (T4322).
        const twin: ?*Window = if (s.gone != 0) for (0..i) |j| {
            if (opened[j] != null and rec.sides[j].gone == s.gone) break opened[j];
        } else null else null;
        if (twin) |w| {
            windows[i] = w;
            inverse.sides[i].window = w;
            inverse.sides[i].gone = 0;
            continue;
        }
        const win = app.createEmptyWindow(.{
            .force_opaque = s.win.force_opaque,
            .ipc_name = s.win.name,
        }) catch |err| {
            log.warn("undo: pane move's window not reopened: {}", .{err});
            for (opened[0..i]) |o| if (o) |w| app.discardEmptyWindow(w);
            return null;
        };
        win.start_maximized = s.win.maximized;
        if (s.win.frame) |f| if (win.hwnd) |h| {
            _ = w32.SetWindowPos(h, null, f.left, f.top, @max(f.right - f.left, 1), @max(f.bottom - f.top, 1), w32.SWP_NOZORDER | w32.SWP_NOACTIVATE);
        };
        opened[i] = win;
        windows[i] = win;
        inverse.sides[i].window = win;
        inverse.sides[i].gone = 0;
    }
    // A side of a reopened window that the record has no tab for (absent)
    // is in that window too: the inverse must name it, not the token.
    for (rec.sides[0..n], 0..) |*s, i| {
        if (windows[i] != null or s.gone == 0) continue;
        for (0..n) |j| if (opened[j] != null and rec.sides[j].gone == s.gone) {
            windows[i] = opened[j];
            inverse.sides[i].window = opened[j];
            inverse.sides[i].gone = 0;
            break;
        };
    }
    // Every other record that names a reopened window by its token now names
    // the window (T4322): the next undo puts its panes back in there.
    for (rec.sides[0..n], 0..) |*s, i| {
        if (opened[i]) |w| if (s.gone != 0) app.close_undo.windowBack(s.gone, w);
    }

    // Nothing below fails. Swap every tree that has a tab; each rebuilt tree
    // holds its own reference on every pane in it, so releasing the old ones
    // ends nothing.
    rebuilt_owned = false;
    var fresh: [max_sides]?Tree = .{null} ** max_sides;
    for (0..n) |i| {
        if (tabs[i]) |t| {
            const w = windows[i].?;
            var old = w.tab_trees[t];
            w.tab_trees[t] = rebuilt[i];
            old.deinit();
        } else if (!rebuilt[i].isEmpty()) {
            fresh[i] = rebuilt[i];
        } else {
            var e = rebuilt[i];
            e.deinit();
        }
    }
    gpa.free(rebuilt);

    // Every pane goes under the window its tree is in now, before any window
    // lays out (the `commitCrossWindowDrop` order). The window a pane comes
    // into is where the caret goes: the one the move being undone took it
    // from.
    var arrived: ?*Window = null;
    for (0..n) |i| {
        const w = windows[i] orelse continue;
        const tree: *const Tree = if (tabs[i]) |t| &w.tab_trees[t] else if (fresh[i]) |*f| f else continue;
        var it = tree.iterator();
        while (it.next()) |entry| if (entry.view.parentWindow() != w) {
            Window.adoptPane(entry.view, w);
            arrived = w;
        };
    }

    // Tabs to put back, at their place in the strip, as they were.
    for (rec.sides[0..n], 0..) |*s, i| {
        const tree = fresh[i] orelse continue;
        const w = windows[i].?;
        const first = blk: {
            var it = tree.iterator();
            while (it.next()) |entry| if (pane_id.eql(entry.view.paneId(), &s.active)) break :blk entry.view;
            var leaves = tree.leafIterator();
            break :blk leaves.next().?.view;
        };
        const pos = @min(s.tab_index, w.tab_count);
        w.insertPaneAsTabAt(first, tree, pos);
        w.adoptTabUuid(pos, &s.tab_uuid);
        w.tab_colors[pos] = s.color;
        if (s.title_pinned) {
            w.tab_titles[pos] = s.title;
            w.tab_title_lens[pos] = s.title_len;
            w.tab_title_pinned[pos] = true;
        }
        w.refreshTabTitle(pos);
        tabs[i] = pos;
        // Every other recorded tab of this window moved along with the
        // insert: find them again by identity.
        for (0..n) |j| if (j != i and windows[j] == w) {
            tabs[j] = findTab(w, &rec.sides[j].tab_uuid);
        };
    }

    // Each present tab: its stash, group marks, rows and caret as recorded.
    for (rec.sides[0..n], 0..) |*s, i| {
        if (!s.present()) continue;
        const w = windows[i] orelse continue;
        const t = tabs[i] orelse continue;
        const tree = &w.tab_trees[t];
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
        if (s.stack) |*st| w.restoreStackRows(t, st);
        const focus = Find.f(tree, s.active);
        if (pane_stash.keepOrFirstVisible(tree.*, focus)) |f| w.tab_active_pane[t] = f;
    }

    // Tabs the record does not have - made by the move it undoes - go, if
    // nothing has come to live in them since. Their window closes with its
    // last one, the way a pop-out's would on its own.
    for (rec.sides[0..n], 0..) |*s, i| {
        if (s.present()) continue;
        const w = windows[i] orelse continue;
        const t = findTab(w, &s.tab_uuid) orelse continue;
        if (!w.tab_trees[t].isEmpty()) continue;
        if (w.tab_count == 1) {
            // The window closes with it: every side of the redo that names
            // it names its token instead (T4322).
            const gone = app.close_undo.goneToken(w);
            _ = close_undo.retarget(Side, inverse.sides[0..n], .{ .window = w, .gone = 0 }, .{ .window = null, .gone = gone });
        }
        w.removeTabSlot(t);
    }

    // Each window still standing: the recorded tab on show, laid out anew.
    var focus_win: ?*Window = null;
    for (0..n) |i| {
        const w = windows[i] orelse continue;
        if (w.closing or w.tab_count == 0) continue;
        var seen = false;
        for (0..i) |j| if (windows[j] == w) {
            seen = true;
        };
        if (seen) continue;
        var shown: ?usize = null;
        for (rec.sides[0..n], 0..) |*s, j| if (windows[j] == w and s.shown and s.present()) {
            shown = findTab(w, &s.tab_uuid);
        };
        const want = shown orelse @min(w.active_tab, w.tab_count - 1);
        for (rec.sides[0..n], 0..) |*s, j| if (windows[j] == w) {
            if (findTab(w, &s.tab_uuid)) |t| if (t != want) w.setTabSurfacesVisible(t, false);
        };
        if (want != w.active_tab) {
            w.selectTabIndex(want);
        } else {
            w.heroOnTreeChanged(want);
            w.layoutSplits();
        }
        w.updateWindowTitle();
        w.invalidateTabBar();
        w.syncPaneSidebar();
        if (focus_win == null) focus_win = w;
    }
    for (opened[0..n]) |o| if (o) |w| app.presentWorkspace(w, true);
    if (arrived) |w| if (!w.closing and w.tab_count > 0) {
        focus_win = w;
    };
    if (focus_win) |w| {
        if (w.hwnd) |h| _ = w32.SetForegroundWindow(h);
        if (w.tab_active_pane[w.active_tab].hwnd()) |h| App.deferSetFocus(h);
    }
    app.markLayoutDirty();
    log.info("undo: pane move put back ({} tab(s))", .{n});
    inverse_owned = false;
    return inverse;
}
