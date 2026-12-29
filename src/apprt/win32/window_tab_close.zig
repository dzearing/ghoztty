//! Window tab close plane (T3469, a T1777 plane of Window.zig).
//!
//! How a window swaps, closes and shows its tabs and panes: replaceTabRoot/
//! replaceTabLeaf for in-place recovery, the close-tab and close-split paths
//! (with removeTabSlot and the force-close variants), occlusion and the
//! render pace a hidden window drops to, tab selection, the leaf counts and
//! lookups, and the hero and rearrange mode toggles with the chordState
//! accessor their chords read. Moved verbatim out of Window.zig; Window.zig
//! aliases every declaration back under its Split modules banner, so each
//! `self.f(x)` call site is unchanged.
const Window = @import("Window.zig");

const std = @import("std");
const apprt = @import("../../apprt.zig");
const App = @import("App.zig");
const occlusion = @import("occlusion.zig");
const pace_cap = @import("../../renderer/pace.zig");
const window_chord = @import("window_chord.zig");
const PaneView = @import("PaneView.zig");
const CloseUndo = @import("CloseUndo.zig");
const SplitTree = @import("../../datastruct/split_tree.zig").SplitTree;
const pane_stash = @import("pane_stash.zig");
const pane_tabs = @import("pane_tabs.zig");
const terminal = @import("../../terminal/main.zig");
const w32 = @import("win32.zig");
const hero_math = @import("hero_math.zig");
const StripFace = @import("StripFace.zig").StripFace;
const drag_perf = @import("drag_perf.zig");
const handoff_profile = @import("handoff_profile.zig");

const RootSpec = Window.RootSpec;
const log = Window.log;

/// Replace a tab's ENTIRE split tree with a single fresh pane built from
/// `spec`, and return it (T145, in-place local-agent crash recovery).
///
/// This is a SWAP, not a close. The departing surfaces are released by the old
/// tree's `deinit` with their default teardown intent — DETACH, keep-alive —
/// and this function deliberately never calls `setSessionCloseIntent`: the
/// caller's whole purpose is to re-ATTACH those same agent sessions, so ending
/// them here would terminate the children of the panes it is recovering (the
/// Mac `e65cfa4d5` incident, stated as an invariant in
/// `agent_recovery.sessionSpared`).
///
/// The tab's presentation state (title, pin, color, hero) is untouched — it
/// lives on the window and was never lost. On failure the old tree is left
/// exactly as it was.
pub fn replaceTabRoot(
    self: *Window,
    tab_index: usize,
    spec: RootSpec,
) !*PaneView {
    if (self.closing) return error.WindowClosing;
    if (tab_index >= self.tab_count) return error.InvalidTabIndex;
    const alloc = self.app.core_app.alloc;

    // Build the replacement FIRST: if it fails, the tab keeps the panes it has
    // (frozen, but present) rather than being emptied.
    const pane = try self.buildPane(spec);
    var tree = SplitTree(PaneView).init(alloc, pane) catch |err| {
        pane.destroyUnowned(alloc);
        return err;
    };
    errdefer tree.deinit();

    // Swap, then release the old tree. Order matters: the window must never be
    // observable holding a freed tree, and unref'ing the old surfaces runs
    // their teardown (which posts messages).
    var old_tree = self.tab_trees[tab_index];
    self.tab_trees[tab_index] = tree;
    self.tab_active_pane[tab_index] = pane;
    self.tab_hero_active[tab_index] = false;
    self.tab_hero_index[tab_index] = 0;
    old_tree.deinit();

    return pane;
}

/// Replace ONE leaf of a tab's split tree with a fresh pane built from `spec`,
/// leaving the tree's shape, its split ratios, its zoom and every OTHER pane
/// exactly as they are (T399).
///
/// `replaceTabRoot`'s surgical sibling, and it keeps every one of that
/// function's rules: it is a SWAP rather than a close, so the departing surface
/// is released by the old tree's `deinit` with its default DETACH (keep-alive)
/// teardown and nothing here ever calls `setSessionCloseIntent` — the caller is
/// re-ATTACHing that very session (`agent_recovery.sessionSpared`).
///
/// What it buys over replacing the root is the panes it does NOT touch. A
/// viewer holds no agent session, so rebuilding a tab wholesale destroyed its
/// WebView2 host and reloaded its page for an event that had nothing to do with
/// it. On failure the tab is left exactly as it was.
pub fn replaceTabLeaf(
    self: *Window,
    tab_index: usize,
    old: *PaneView,
    spec: RootSpec,
) !*PaneView {
    if (self.closing) return error.WindowClosing;
    if (tab_index >= self.tab_count) return error.InvalidTabIndex;
    const alloc = self.app.core_app.alloc;
    const handle = self.findHandle(tab_index, old) orelse return error.PaneNotInTab;

    const pane = try self.buildPane(spec);
    // The stash is the slot's, not the surface's (T1838): a stashed pane that
    // recovery swaps must stay stashed, in the same place in the stash.
    pane.stash_seq = old.stash_seq;
    var tree = self.tab_trees[tab_index].replaceLeaf(alloc, handle, pane) catch |err| {
        pane.destroyUnowned(alloc);
        return err;
    };
    errdefer tree.deinit();

    // Same swap-then-release order as `replaceTabRoot`, and for the same reason:
    // the window must never be observable holding a freed tree. The survivors
    // net out at their original counts (the clone reffed them, this deinit
    // unrefs them); only `old` reaches zero and tears down.
    var old_tree = self.tab_trees[tab_index];
    self.tab_trees[tab_index] = tree;
    if (self.tab_active_pane[tab_index] == old) self.tab_active_pane[tab_index] = pane;
    old_tree.deinit();

    // Hero state indexes LEAVES, and the leaf count and order are unchanged, so
    // the carousel keeps pointing at the same slot — unlike a root replacement,
    // which collapses the tab to one pane and has to reset it.
    return pane;
}

/// Show or hide every surface in one tab. Fresh surfaces start visible, so a
/// caller that rebuilds a BACKGROUND tab (T145 in-place recovery) must hide its
/// panes or they paint over the active tab.
pub fn setTabSurfacesVisible(self: *Window, tab: usize, visible: bool) void {
    if (tab >= self.tab_count) return;
    var it = self.tab_trees[tab].iterator();
    while (it.next()) |entry| {
        // A background tab's panes give back their targets (T2975).
        if (!visible) entry.view.setWindowHidden(true);
        entry.view.setVisible(visible);
        if (entry.view.hwnd()) |h|
            _ = w32.ShowWindow(h, if (visible) w32.SW_SHOW else w32.SW_HIDE);
    }
}

/// Close a tab by pane pointer. Removes from the tab list,
/// deinits the tree, and adjusts the active tab index.
pub fn closeTab(self: *Window, pane: *PaneView) void {
    log.debug("closeTab called for pane={x} tab_count={}", .{ @intFromPtr(pane), self.tab_count });
    const idx = self.findTabIndex(pane) orelse return;
    self.closeTabByIndex(idx);
}

pub fn closeTabByIndex(self: *Window, idx: usize) void {
    if (idx >= self.tab_count) return;
    // Cancel any in-progress rename (the edit control may belong to this tab).
    self.cancelTabRename();
    // T1874: the LAST tab closing closes its window, so it is the window
    // that waits for the undo - whole, with this tab still in it.
    // A single-window-mode workspace (T3200) parks without the shared
    // window: see `close`.
    if (self.tab_count == 1 and self.app.close_undo.parkWindowOrWorkspace(self)) return;
    // T1825: with `undo-timeout` the tab is PARKED, not ended - its tree (and
    // every session in it) waits, hidden, for an undo, and is ended when the
    // undo expires. The entry owns the tree from here; only the slot goes.
    if (self.app.close_undo.parkTab(self, idx)) {
        self.removeTabSlot(idx);
        return;
    }
    var tree = self.tab_trees[idx];
    // T89e: user closed this tab → every pane's agent session must END
    // (CLOSE), not detach. Mark before deinit; the flag is read as each
    // surface tears down its termio backend. App-quit teardown
    // (Window.deinit) never runs this path, so quitting keeps sessions.
    {
        var it = tree.iterator();
        while (it.next()) |entry| {
            entry.view.hideOverlays(); // T2012: off screen with the tab
            entry.view.setSessionCloseIntent(true);
        }
    }
    // Detach first, then release (T1358; the T1356 rule, which this site
    // still broke). A viewer pane's `deinit` closes its WebView2 controller,
    // which PUMPS MESSAGES, and anything dispatched in that pump walks
    // `tab_trees[0..tab_count]` - so the slot has to be gone before the tree
    // is freed. Hide the panes first: once the slot is removed, re-seating
    // the active tab no longer knows these HWNDs exist, and they would sit
    // over the tab being shown until the release destroys them.
    self.setTabSurfacesVisible(idx, false);
    self.removeTabSlot(idx);
    tree.deinit(); // This unrefs all surfaces → Surface.unref frees when ref_count=0
}

/// Drop tab slot `idx` from the window's parallel arrays and re-seat the
/// active tab, WITHOUT touching the tree that was in it.
///
/// Split out of `closeTabByIndex` for the one caller that must not close
/// anything (T1537): a pane carried into another tab can leave its old tab
/// empty, and that slot has to go — but the close path marks every session in
/// the tree it removes as ENDING, and the pane that emptied this tab is still
/// running in the tab next door.
pub fn removeTabSlot(self: *Window, idx: usize) void {
    if (idx >= self.tab_count) return;
    var i: usize = idx;
    while (i + 1 < self.tab_count) : (i += 1) {
        self.tab_trees[i] = self.tab_trees[i + 1];
        self.tab_active_pane[i] = self.tab_active_pane[i + 1];
        self.tab_uuid[i] = self.tab_uuid[i + 1];
        self.tab_opened[i] = self.tab_opened[i + 1];
        self.tab_titles[i] = self.tab_titles[i + 1];
        self.tab_title_lens[i] = self.tab_title_lens[i + 1];
        self.tab_title_pinned[i] = self.tab_title_pinned[i + 1];
        self.tab_colors[i] = self.tab_colors[i + 1];
        self.tab_hero_active[i] = self.tab_hero_active[i + 1];
        self.tab_hero_index[i] = self.tab_hero_index[i + 1];
        self.tab_hero_ratio[i] = self.tab_hero_ratio[i + 1];
        self.tab_hero_resized[i] = self.tab_hero_resized[i + 1];
        self.tab_hero_width[i] = self.tab_hero_width[i + 1];
        self.tab_hero_scroll[i] = self.tab_hero_scroll[i + 1];
    }
    self.tab_count -= 1;
    if (self.tab_count == 0) {
        // A parked workspace (T3184) has no HWND to post to: it closes on the
        // next loop turn instead. `closing` stays down for that close.
        if (self.hwnd == null and self.isParked()) return self.app.closeParkedWorkspaceLater(self);
        // A closed workspace waiting out its undo (T3200) whose last shell
        // exited: nothing is left to bring back, so its undo runs out now.
        if (self.hwnd == null and self.closed_workspace) return self.app.close_undo.expireParkedWindow(self);
        self.closing = true;
        if (self.hwnd) |hwnd| _ = w32.PostMessageW(hwnd, w32.WM_CLOSE, 0, 0);
        return;
    }
    if (self.active_tab >= self.tab_count) {
        self.active_tab = self.tab_count - 1;
    } else if (self.active_tab > idx) {
        self.active_tab -= 1;
    }
    self.selectTabIndex(self.active_tab);
    self.updateTabBarVisibility();
    self.app.markLayoutDirty(); // T89f: tab removed → re-persist the layout
}

/// Close tabs based on mode: this (current), other (all but current), right (all after current).
pub fn closeTabMode(self: *Window, mode: apprt.action.CloseTabMode, pane: *PaneView) void {
    switch (mode) {
        .this => self.closeSplitPane(pane),
        .other => {
            var current = self.findTabIndex(pane) orelse return;
            // One action, one undo (Mac's "Close Other Tabs" grouping).
            self.app.close_undo.beginGroup();
            defer self.app.close_undo.endGroup();
            var i: usize = self.tab_count;
            while (i > 0) {
                i -= 1;
                if (i != current) {
                    self.closeTabByIndex(i);
                    if (i < current) current -= 1;
                }
            }
        },
        .right => {
            const current = self.findTabIndex(pane) orelse return;
            self.app.close_undo.beginGroup();
            defer self.app.close_undo.endGroup();
            var i: usize = self.tab_count;
            while (i > current + 1) {
                i -= 1;
                self.closeTabByIndex(i);
            }
        },
    }
}

/// Close a single surface within a split tree. If it's the last surface
/// in the tab, close the entire tab instead.
///
/// The caret moves only if `pane` had it (T4534).
pub fn closeSplitPane(self: *Window, pane: *PaneView) void {
    closeSplitPaneNow(self, pane);
}

/// `+close --force` on a pane (T2938, Mac `forceCloseSurface`): no undo. The
/// pane is not parked, so its session is marked to END and its core is freed
/// with the tree rather than when an undo would expire. The window's last pane
/// takes its window with it, unparked the same way. The caller has already
/// dismissed any dialog over this window (`ConfirmDialog.dismissOver`) and let
/// it unwind. May free `pane`, and the window, before returning.
pub fn forceCloseSplitPane(self: *Window, pane: *PaneView) void {
    const undo = &self.app.close_undo;
    const was = undo.bypass;
    undo.bypass = true;
    defer undo.bypass = was;
    self.closeSplitPane(pane);
}

/// `+close --force` on a window (T2938, Mac `forceCloseWindow`): every tab
/// closes with no undo - the window is not parked, and closes already parked
/// inside it end now - so every session ENDS and every core is freed at once.
pub fn forceClose(self: *Window) void {
    if (self.closing) return;
    const undo = &self.app.close_undo;
    const was = undo.bypass;
    undo.bypass = true;
    defer undo.bypass = was;
    if (self.parked_for_undo) undo.forgetParkedWindow(self);
    self.closeNow();
}

fn closeSplitPaneNow(self: *Window, pane: *PaneView) void {
    const alloc = self.app.core_app.alloc;
    const tab = self.findTabIndex(pane) orelse {
        // A pane parked for undo (T1825) is in no tree: this is its shell
        // exiting while it waited, and the parked entry lets it go.
        if (self.app.close_undo.paneGone(pane)) return;
        log.debug("closeSplitPane: pane not found in any tab", .{});
        return;
    };
    const tree = &self.tab_trees[tab];

    if (!tree.isSplit()) {
        log.debug("closeSplitPane: not split, closing whole tab", .{});
        self.closeTab(pane);
        return;
    }

    const handle = self.findHandle(tab, pane) orelse {
        log.debug("closeSplitPane: handle not found", .{});
        return;
    };
    log.debug("closeSplitPane: removing handle={} from tab={}", .{ handle.idx(), tab });

    // Find next focus target BEFORE removing, over the panes ON SCREEN
    // (T1827): focus handed to a stashed pane is focus in a hidden window.
    // Closing a STASHED pane moves nothing - the focused pane is still there.
    // A pane tab behind another is hidden the same way (T4303).
    const closing_stashed = pane_stash.isHidden(pane);
    // The caret moves only if the closed pane had it (T4534, Mac f679433763
    // `removeSurfaceNode`): closing any other pane - by `+close`, its header,
    // its shell exiting, the sidebar's x (T2298), a strip's close button
    // (T4533) - leaves the caret where it is, a viewer's included. Before
    // this only the sidebar and a strip kept it, and every other close of an
    // unfocused pane handed the caret to that pane's neighbour.
    const keeps_focus = closing_stashed or self.tab_active_pane[tab] != pane;
    // Closing the tab on show (T4303, Mac): the tab before it (else after)
    // comes on show in its place, and takes the caret if the closed one had
    // it - nothing else in the window moves.
    const tab_heir: ?*PaneView = heir: {
        if (!pane_tabs.inGroup(pane)) break :heir null;
        const was_shown = pane.tab_shown;
        const group = pane.tab_group;
        pane_tabs.leave(tree.*, pane);
        if (!was_shown) break :heir null;
        var buf: [pane_tabs.max_tabs]*PaneView = undefined;
        for (pane_tabs.members(tree.*, group, &buf)) |m| if (m.tab_shown) break :heir m;
        break :heir null;
    };
    var next_pane: ?*PaneView = if (keeps_focus) self.tab_active_pane[tab] else if (tab_heir) |h| h else blk: {
        const n = self.gotoVisible(tab, pane, .next) orelse self.gotoVisible(tab, pane, .previous);
        break :blk if (n == pane) null else n;
    };
    log.debug("closeSplitPane: has_next={}", .{next_pane != null});

    // The tab's rows before the close, for where the caret may go (T2083).
    var rows_arena = std.heap.ArenaAllocator.init(alloc);
    defer rows_arena.deinit();
    const rows_before = self.stackRowsOf(rows_arena.allocator(), tab) catch null;

    // T1825: park the pane for `undo-timeout` instead of ending it. Read from
    // the tree it is still in, so the anchor can put it back where it was.
    const parked = self.app.close_undo.parkPane(self, tab, handle, pane);

    const new_tree = tree.remove(alloc, handle) catch {
        log.err("failed to remove pane from split tree", .{});
        if (parked) self.app.close_undo.cancelPark(pane);
        return;
    };
    log.debug("closeSplitPane: remove returned, new_tree nodes={}", .{new_tree.nodes.len});

    // T89e: user closed this one pane → END its agent session (CLOSE), not
    // detach. The surviving panes in `new_tree` keep their default (detach)
    // intent; only the removed `pane` is marked. old_tree.deinit() below
    // unrefs `pane` to zero, freeing it and reading this flag as its
    // termio backend tears down. A PARKED pane (T1825) is not marked: the
    // undo entry holds it alive, and marks it when the undo expires.
    // Either way its popups leave the screen NOW (T2012): the pane is in no
    // tree after the swap below, so no layout sweep will reach them again, and
    // without an undo its last reference can still outlive this call.
    if (parked) CloseUndo.hidePane(pane) else {
        pane.hideOverlays();
        pane.setSessionCloseIntent(true);
    }

    // Same swap-then-release order as `replaceTabRoot`, and here it is what
    // keeps the app alive (T1356): a viewer pane's `deinit` closes its
    // WebView2 controller, and that close PUMPS MESSAGES. Anything dispatched
    // during the pump — a WM_SETFOCUS landing on a sibling pane, and the
    // dim-overlay sweep that arm triggers — walks `tab_trees`, so the slot has
    // to already describe the world AFTER the removal rather than during it.
    // `new_tree` owns its own arena and holds its own references, so this is a
    // pure value swap and `old_tree` still frees everything it owns.
    var old_tree = self.tab_trees[tab];
    self.tab_trees[tab] = new_tree;
    old_tree.deinit();
    // A group left one member is a plain pane again (T4303).
    pane_tabs.normalize(&self.tab_trees[tab]);

    // The last pane on screen closed with others stashed (T1827, invariant
    // 1): the top of the stash comes back rather than leaving an empty tab.
    if (pane_stash.normalize(&self.tab_trees[tab])) |restored| {
        if (next_pane == null) next_pane = restored;
    }

    // Never into a pane minimized in a collapsed row (T2083, Mac 3090ac2aa):
    // focusing it would bring it back out. The pane on show nearest it,
    // focused last, takes the caret instead.
    if (!keeps_focus) if (next_pane) |candidate| if (rows_before) |before| {
        next_pane = self.paneOnShowAfter(tab, candidate, before, rows_arena.allocator()) orelse candidate;
    };

    if (next_pane) |ns| {
        log.debug("closeSplitPane: focusing next pane", .{});
        self.tab_active_pane[tab] = ns;
        self.heroOnTreeChanged(tab);
        self.layoutSplits();
        self.app.markLayoutDirty(); // T89f: split closed → re-persist the layout
        // A stashed pane closing leaves keyboard focus where it was.
        if (!keeps_focus) if (ns.hwnd()) |h| App.deferSetFocus(h); // T48: defer out of WndProc
    } else {
        log.debug("closeSplitPane: no next pane, closing tab", .{});
        self.closeTabByIndex(tab);
    }
}

/// Switch to the tab at the given index.
/// Set the visibility (occlusion) of every surface in the active tab. Used on
/// window minimize/restore so the renderer stops rebuilding frames while the
/// window is minimized.
///
/// Every caller hides or shows the WINDOW (minimize, the visibility poll, a
/// close-undo park), so the panes are told that first: a pane hidden this way
/// gives back its render targets (T2474), as one behind another tab does
/// (T2975, `showTabIndex`) and one behind a zoom or in the stash (T3104,
/// `PaneView.hideReleasing`).
pub fn setActiveTabVisible(self: *Window, visible: bool) void {
    if (self.active_tab >= self.tab_count) return;
    var it = self.tab_trees[self.active_tab].iterator();
    while (it.next()) |entry| {
        entry.view.setWindowHidden(!visible);
        entry.view.setVisible(visible);
    }
}

/// The app's visibility poll says whether anybody can see this window
/// (T1951: covered by other windows, cloaked, minimized, or the session is
/// locked or disconnected). Hidden, every pane of the active tab stops
/// presenting - re-asserted on every poll, because a layout pass in between
/// marks the panes visible again, and a repeated state costs nothing
/// (`Surface.setVisible` and `ViewerPane.setVisible` forward only changes).
/// Revealed, the panes come back and the layout re-derives which of them are
/// really shown (a zoomed split, a stashed pane), so each draws once.
/// The visibility poll's whole answer (T3761): whether anybody can see this
/// window, and how much of it shows. The second half sets the pace its panes
/// present at (`syncPace`).
pub fn applyView(self: *Window, hidden: bool, seen_permille: u16) void {
    self.seen_permille = seen_permille;
    self.applyOcclusion(hidden);
    self.syncPace();
}

/// Tell the active tab's terminal panes their pace (T3761,
/// `renderer/pace.zig`): full in the window in use, capped in every other
/// window, and capped harder when only a sliver of it shows. Fifty cascaded
/// windows of busy panes each drew every chunk of output at ~50 fps and kept
/// ~11 cores busy. Cheap and idempotent - each pane forwards changes only -
/// so it runs on every poll and picks up panes added since the last one.
pub fn syncPace(self: *Window) void {
    const p: pace_cap.Pace = if (occlusion.paceDisabled()) .full else pace_cap.ofWindow(self.inUse(), self.seen_permille);
    if (p != self.pace) {
        log.debug("window pace {s} -> {s} (seen={d}/1000)", .{ @tagName(self.pace), @tagName(p), self.seen_permille });
        self.pace = p;
    }
    if (self.active_tab >= self.tab_count) return;
    var it = self.tab_trees[self.active_tab].iterator();
    while (it.next()) |entry| switch (entry.view.kind) {
        .terminal => |s| s.setPace(p),
        .viewer => {},
    };
}

pub fn applyOcclusion(self: *Window, hidden: bool) void {
    const was = self.occluded;
    self.occluded = hidden;
    if (hidden) {
        if (!was) log.debug("window hidden: panes stop presenting", .{});
        self.setActiveTabVisible(false);
        if (!was) self.inUseChanged();
        return;
    }
    if (!was) return;
    log.debug("window revealed: panes present again", .{});
    self.inUseChanged();
    if (self.hwnd) |h| if (w32.IsIconic(h) != 0) return;
    // A title held while hidden lands the moment it shows (T2912).
    self.landHeldTitle();
    self.setActiveTabVisible(true);
    self.layoutSplits();
}

/// The window was just shown by something other than the visibility poll -
/// restored from minimized, brought back by a close-undo, activated - so ask
/// Windows now whether anybody can see it, instead of keeping the poll's last
/// answer for up to a quarter second (T2914). Since layout passes hold a
/// hidden window's panes (`PaneView.setVisible`), a stale `occluded` would
/// otherwise leave the panes of a window the user just raised unpainted
/// until the poll caught up.
pub fn refreshOcclusion(self: *Window) void {
    const h = self.hwnd orelse return;
    const hidden = !occlusion.disabled() and
        (self.app.nothingSeen() or occlusion.windowHidden(h) != .visible);
    if (hidden or self.occluded) return self.applyOcclusion(hidden);
    self.setActiveTabVisible(true);
}

/// The occlusion refresh for a caller that lays out and shows the active tab
/// itself straight after (T4652: a single-window adoption, whose
/// `showTabIndex` follows). Settles only `occluded`. `refreshOcclusion` showed
/// every pane of the tab at its parked placement here, and the layout then
/// hid and re-showed each one, so a viewer went visible, hidden, visible
/// (three WebView2 round trips, plus a show before it was placed) on every
/// switch. That was 17-154 ms of a_occlusion on the user's box.
///
/// `active`: the window is the foreground one (a sidebar click). Then the
/// coverage walk is skipped. The same HWND was on show a moment ago and the
/// user just clicked it; the visibility poll re-measures within a quarter
/// second.
pub fn refreshOcclusionBeforeShow(self: *Window, active: bool) void {
    const h = self.hwnd orelse return;
    const iconic = w32.IsIconic(h) != 0;
    const hidden = !occlusion.disabled() and (self.app.nothingSeen() or iconic or
        (!active and occlusion.windowHidden(h) != .visible));
    if (hidden) return self.applyOcclusion(true);
    if (!self.occluded) return;
    // `applyOcclusion(false)` minus its show and layout, which the caller does.
    self.occluded = false;
    self.inUseChanged();
    self.landHeldTitle();
}

pub fn selectTabIndex(self: *Window, idx: usize) void {
    self.showTabIndex(idx, true);
}

/// Switch tabs, optionally WITHOUT moving keyboard focus to the new tab's
/// pane.
///
/// A pane drag's dwell over ANOTHER window's tab button (T1543) is the one
/// caller that passes false: the drag holds the mouse capture in the window it
/// started in, and a focus move into a different top-level would activate that
/// window mid-gesture - raising it over the source and changing which window
/// owns every point the drag is still resolving. The drop focuses the pane
/// wherever it lands, so nothing is lost by leaving focus alone until then.
pub fn showTabIndex(self: *Window, idx: usize, focus: bool) void {
    if (idx >= self.tab_count) return;
    self.cancelTabRename();
    // Hero animations/hover/drag are active-tab state — drop them before
    // the switch (a mid-slide switch would otherwise leave the old tab's
    // panes hidden with no timer to show them).
    self.resetPointerTransients();
    // Clear any in-progress tab drag
    if (self.drag_tab >= 0) {
        self.drag_tab = -1;
        self.drag_active = false;
        _ = w32.ReleaseCapture();
    }
    if (self.active_tab < self.tab_count) {
        var it = self.tab_trees[self.active_tab].iterator();
        while (it.next()) |entry| {
            // T2975: nothing reads a background tab's render targets - hero
            // mode's carousel keeps its own tab's panes renderer-visible and
            // only ever captures the active tab - so the tab going behind
            // gives them back, exactly as a hidden window's panes do (T2474).
            entry.view.setWindowHidden(true);
            entry.view.setVisible(false);
            if (entry.view.hwnd()) |h| _ = w32.ShowWindow(h, w32.SW_HIDE);
        }
    }
    self.active_tab = idx;
    const pane = self.tab_active_pane[idx];
    // LIVE (T1393). A background tab's panes are not laid out while it is
    // hidden, so the switch is the first time they take a size — and the user
    // is watching the tab appear. Without the wait the pane is shown before
    // its renderer has presented at that size, which is the same flat frame
    // the whole-window resize was producing.
    // DISCRETE (T2738): every pane of the tab draws its first frame at a new
    // size on a renderer that sat idle while the tab was hidden, and the user
    // clicked once and is watching. One frame of budget is a motion tick's;
    // here it ran out in 2 of 5 runs and showed old-size panes.
    {
        const budget_was = self.frame_wait_budget_ms;
        self.frame_wait_budget_ms = drag_perf.discrete_wait_ms;
        defer self.frame_wait_budget_ms = budget_was;
        handoff_profile.showLap(.st_prep);
        self.layoutSplitsLive();
        self.reportResizePass("tabswitch");
    }
    if (focus) if (pane.hwnd()) |h| App.deferSetFocus(h); // T48: defer out of WndProc
    self.updateWindowTitle();
    handoff_profile.showLap(.st_after);
}

/// The index of the tab whose tree holds `pane`, if any. Pub: the shared
/// focus path (`IpcHandlers.focusTarget`) switches to this tab before
/// focusing a pane, so a jump to a background-tab pane reveals it instead
/// of focusing a hidden HWND (T555).
pub fn tabIndexOfPane(self: *Window, pane: *PaneView) ?usize {
    for (0..self.tab_count) |t| {
        var it = self.tab_trees[t].iterator();
        while (it.next()) |entry| {
            if (entry.view == pane) return t;
        }
    }
    return null;
}

/// Number of leaves in a tab's tree. Public since T710: the chooser's roster
/// asks it, because a pane title only disambiguates a row when the tab holds
/// more than one pane.
pub fn leafCount(self: *Window, tab: usize) usize {
    var n: usize = 0;
    var it = self.tab_trees[tab].leafIterator();
    while (it.next()) |_| n += 1;
    return n;
}

/// The SCREEN-order index of `pane` in a tab, if present.
///
/// Screen order (T560), not the tree's storage order: this index addresses
/// the hero carousel's strip, which reads top-to-bottom, and `+list --json`'s
/// leaves, which are emitted structurally. The two used to disagree - a
/// `down` split stores its new leaf ahead of the pane it split off, so the
/// preview of the pane you just made appeared ABOVE the original and the
/// arrow keys walked the strip backwards.
pub fn leafIndexOf(self: *Window, tab: usize, pane: *PaneView) ?usize {
    // Visible leaves only (T1827): every caller is hero mode, which is over
    // the panes on screen - a stashed pane has no tile and no hero slot.
    var i: usize = 0;
    var it = self.tab_trees[tab].leafIterator();
    while (it.next()) |entry| {
        if (pane_stash.isHidden(entry.view)) continue;
        if (entry.view == pane) return i;
        i += 1;
    }
    return null;
}

/// Seed a tab's carousel size from `macos-hero-carousel-ratio` /
/// `macos-hero-carousel-width` (T3131), or keep the dragged share when
/// `resized`.
pub fn seedHeroCarousel(self: *Window, tab: usize, resized: bool) void {
    const start = hero_math.activation(
        self.tab_hero_ratio[tab],
        self.tab_hero_width[tab],
        self.app.config.@"macos-hero-carousel-ratio",
        self.app.config.@"macos-hero-carousel-width",
        resized,
    );
    self.tab_hero_ratio[tab] = start.ratio;
    self.tab_hero_width[tab] = start.width;
}

/// The leaf at a screen-order index, if in range. Pub: the hero slide
/// painter resolves its outgoing/incoming snapshots by index.
pub fn leafAt(self: *Window, tab: usize, index: usize) ?*PaneView {
    // Visible leaves only, like `leafIndexOf` (T1827).
    var i: usize = 0;
    var it = self.tab_trees[tab].leafIterator();
    while (it.next()) |entry| {
        if (pane_stash.isHidden(entry.view)) continue;
        if (i == index) return entry.view;
        i += 1;
    }
    return null;
}

/// The panes ON SCREEN in a tab: `leafCount` minus the stashed ones (T1827).
/// Every question about what the user can see - hero mode, "is this tab
/// split" for dim and dividers - asks this one; `leafCount` stays the number
/// of panes the tab OWNS.
pub fn visibleLeafCount(self: *Window, tab: usize) usize {
    return pane_stash.visibleLeafCount(self.tab_trees[tab]);
}

/// Toggle hero mode for the active tab (fork feature, T19). Activation
/// works over a single pane too (T3131, Mac 997b26535), seeds the selection
/// from the focused pane, and clears any zoom (zoom and hero are mutually
/// exclusive). While it is on, the tab has the window to itself: the pane
/// sidebar steps aside (`paneSidebarMode`) without touching the shared
/// hide/show flag.
pub fn toggleHeroMode(self: *Window) void {
    if (self.tab_count == 0) return;
    const tab = self.active_tab;
    const column_before = self.paneSidebarColumnPx();
    if (self.tab_hero_active[tab]) {
        self.tab_hero_active[tab] = false;
        self.resetPointerTransients();
    } else {
        if (self.visibleLeafCount(tab) == 0) return;
        const focused = self.tab_active_pane[tab];
        self.tab_hero_index[tab] = @intCast(self.leafIndexOf(tab, focused) orelse 0);
        self.tab_hero_scroll[tab] = 0;
        // T2590/T3131: the configured size each time hero turns on, until
        // the divider has been dragged in this tab.
        self.seedHeroCarousel(tab, self.tab_hero_resized[tab]);
        self.tab_trees[tab].zoom(null);
        self.tab_hero_active[tab] = true;
    }
    self.noteColumnShift(column_before);
    self.layoutSplits();
    self.syncPaneSidebar();
    // Repaint everything: entering paints the carousel, leaving clears it.
    if (self.hwnd) |h| _ = w32.InvalidateRect(h, null, 0);
    if (self.tab_active_pane[tab].hwnd()) |h| App.deferSetFocus(h); // T48: defer out of WndProc
}

/// Toggle pane rearrange mode for this window (T1524).
///
/// The mode is window-scoped and survives a tab switch, because its whole
/// point is moving panes between tabs. Entering it forces the tab strip
/// visible (it is a drop target) and leaving it hands the strip back to the
/// `window-show-tab-bar` config, so a window that normally shows no strip
/// does not keep one afterwards.
///
/// Hero mode and rearrange mode are mutually exclusive: hero mode replaces
/// the split layout with a carousel, so there are no pane rects to grab. A
/// window in hero mode leaves it on the way in rather than refusing the
/// chord, which is the same courtesy the zoom path already extends.
pub fn toggleRearrangeMode(self: *Window) void {
    // A drag cannot outlive the mode it is part of (T1531): Escape arrives as
    // a toggle, and a drag left armed here would still hold the capture and
    // still commit on the next button-up.
    self.endRearrangeDrag(false);
    self.rearrange_mode = !self.rearrange_mode;
    if (self.rearrange_mode and
        self.tab_count > 0 and
        self.tab_hero_active[self.active_tab])
    {
        self.toggleHeroMode();
    }
    self.rearrange_hover = null;
    self.updateTabBarVisibility();
    self.layoutSplits();
    if (self.hwnd) |h| _ = w32.InvalidateRect(h, null, 0);
}

/// Leave rearrange mode if it is on, and say whether it was (T1530).
///
/// Escape's contract, kept separate from the toggle so the key can be claimed
/// ONLY when there is a mode to leave — an Escape that turned the mode ON
/// would be a chord nobody asked for, and one swallowed while the mode is off
/// would take the key away from the terminal.
pub fn leaveRearrangeMode(self: *Window) bool {
    if (!self.rearrange_mode) return false;
    self.toggleRearrangeMode();
    return true;
}

/// What this window is doing, for the chords whose meaning depends on it
/// (T1530). One accessor rather than a bool passed by hand at each of the four
/// focus targets, so a chord that grows a second condition grows it once.
pub fn chordState(self: *const Window) window_chord.State {
    return .{ .rearrange_mode = self.rearrange_mode };
}

test "T1530: the pure chord table's escape matches the real VK" {
    try std.testing.expectEqual(w32.VK_ESCAPE, window_chord.vk_escape);
}
