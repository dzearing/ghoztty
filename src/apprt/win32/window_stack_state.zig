const Window = @import("Window.zig");

const std = @import("std");
const App = @import("App.zig");
const Surface = @import("Surface.zig");
const present_stamps = @import("../../renderer/present_stamps.zig");
const pane_move_trace = @import("pane_move_trace.zig");
const PaneView = @import("PaneView.zig");
const ViewerPane = @import("ViewerPane.zig");
const SplitTree = @import("../../datastruct/split_tree.zig").SplitTree;
const pane_tabs = @import("pane_tabs.zig");
const w32 = @import("win32.zig");
const split_geometry = @import("split_geometry.zig");
const pane_elevation = @import("pane_elevation.zig");
const pane_stack_grid = @import("pane_stack_grid.zig");
const pane_stack_layout = @import("pane_stack_layout.zig");
const trace_ring = @import("trace_ring.zig");
const resize_trace = @import("resize_trace.zig");
const pane_stack_state = @import("pane_stack_state.zig");
const stall_probe = @import("stall_probe.zig");

const Allocator = Window.Allocator;
const RESIZE_TRACE_FLUSH_TIMER_ID = Window.RESIZE_TRACE_FLUSH_TIMER_ID;
const cutOrderLegacy = Window.cutOrderLegacy;
const log = Window.log;

/// Hide one pane through the batch, leaving its geometry alone. Same batch as
/// the shows, so a swap (zoom, hero selection) is one frame rather than a hide
/// frame followed by a show frame with the window background in between.
pub fn hidePane(hdwp: *?w32.HDWP, h: w32.HWND) void {
    const flags: u32 = w32.SWP_NOZORDER | w32.SWP_NOACTIVATE |
        w32.SWP_NOMOVE | w32.SWP_NOSIZE | w32.SWP_HIDEWINDOW;
    if (hdwp.*) |batch| {
        if (w32.DeferWindowPos(batch, h, null, 0, 0, 0, 0, flags)) |next| {
            hdwp.* = next;
            return;
        }
        hdwp.* = null;
    }
    _ = w32.SetWindowPos(h, null, 0, 0, 0, 0, flags);
}

/// How many panes this window holds across every tab — the size hint for a
/// batch that walks all of them (T1345).
pub fn paneCountAllTabs(self: *Window) usize {
    var n: usize = 0;
    for (0..self.tab_count) |tab| n += self.leafCount(tab);
    return n;
}

/// Open a defer batch for `n` pane placements, or null when the OS says no.
pub fn beginPaneBatch(n: usize) ?w32.HDWP {
    if (n == 0) return null;
    return w32.BeginDeferWindowPos(@intCast(n));
}

/// Commit a batch opened by `beginPaneBatch`. Null is the "we already fell
/// back to direct placement" case and has nothing to commit.
pub fn endPaneBatch(hdwp: ?w32.HDWP) void {
    if (hdwp) |batch| _ = w32.EndDeferWindowPos(batch);
}

/// `endPaneBatch` for a live pass, in two phases (T2485 D18b). Inside
/// `EndDeferWindowPos` every pane gets its `WM_SIZE` in turn, and before this
/// each one did its whole resize there - grid reflow, renderer wake - so the
/// last pane's uncovered-strip fill waited behind every earlier pane's work,
/// and the compositor could show that pane's grown strip black in between.
/// Now the batch's `WM_SIZE`s only fill (`Surface.handleResize`), and the work
/// runs here for each pane once the batch has landed. Off a live pass, or with
/// the batch already fallen back to direct placement, this is `endPaneBatch`.
pub fn endPaneBatchFilled(self: *Window, hdwp: ?w32.HDWP) void {
    if (!self.in_live_layout or self.held_resizes_on or hdwp == null) return endPaneBatch(hdwp);
    self.held_resizes_on = true;
    Window.batch_cost = .{};
    endPaneBatch(hdwp);
    stall_probe.placeLap(.end_defer);
    self.held_resizes_on = false;
    var defer_end: i64 = 0;
    if (stackTraceOn()) _ = w32.QueryPerformanceCounter(&defer_end);
    if (self.hwnd) |h| resizeTrace("defer-end", h);
    if (self.cut_in_batch and !cutOrderLegacy()) {
        self.cutCardRegions();
        self.cut_in_batch_done = true;
    }
    stall_probe.placeLap(.cut_in_batch);
    var held = self.held_resizes.take();
    if (stackTraceOn()) {
        var qpc: i64 = 0;
        _ = w32.QueryPerformanceCounter(&qpc);
        // T2732: how much of `EndDeferWindowPos` was the panes' own WM_SIZE
        // work (and of that, the uncovered-strip fill), and how much the OS.
        stackTrace("stack trace filled qpc={d} held={d} defer_end={d} sizes={d} size_qpc={d} fill_qpc={d}", .{
            qpc, held.len, defer_end, Window.batch_cost.sizes, Window.batch_cost.size_qpc, Window.batch_cost.fill_qpc,
        });
    }
    for (held.entries[0..held.len]) |e| {
        // T2788: the wake each resized pane's renderer frame starts from.
        if (e.pane.hwnd) |h| traceRenderStage("held-apply", h);
        e.pane.applyResize(e.width, e.height);
    }
    stall_probe.placeLap(.apply);
    // T2946: the held terminal resizes' share of the batch, apart from the viewers'.
    if (stackTraceOn()) {
        var qpc: i64 = 0;
        _ = w32.QueryPerformanceCounter(&qpc);
        stackTrace("stack trace applied qpc={d}", .{qpc});
    }
    // T2838: the viewers last - their bounds sync is UI-thread work that the
    // woken renderers above can overlap, and nothing in the batch waits on it.
    var viewers = self.held_viewers.take();
    for (viewers.entries[0..viewers.len]) |e| e.pane.syncBoundsLive();
    stall_probe.placeLap(.viewers);
}

/// Hold a pane's resize work for `endPaneBatchFilled`, which runs it after
/// every pane of the batch has had its fill. False outside that batch, or
/// when the list is full: the caller resizes at once, as it always did.
pub fn holdResize(self: *Window, surface: *Surface, width: u32, height: u32) bool {
    if (!self.held_resizes_on) return false;
    return self.held_resizes.add(surface, width, height);
}

/// `holdResize` for a viewer pane's bounds sync (T2838): held inside a live
/// batch, run by `endPaneBatchFilled` after the terminals. False outside that
/// batch or when the list is full, and the viewer syncs at once.
pub fn holdViewerSync(self: *Window, viewer: *ViewerPane) bool {
    if (!self.held_resizes_on or viewerSyncInline()) return false;
    return self.held_viewers.add(viewer, 0, 0);
}

/// `GHOZTTY_VIEWER_SYNC_INLINE=1` syncs a viewer inside the batch as before
/// T2838 (tooltips included), the A/B for the glide probe's batch split.
var viewer_sync_inline: ?bool = null;
pub fn viewerSyncInline() bool {
    if (viewer_sync_inline) |v| return v;
    const v = std.process.hasNonEmptyEnvVarConstant("GHOZTTY_VIEWER_SYNC_INLINE");
    viewer_sync_inline = v;
    return v;
}

/// The active tab's grid as the stacked-panes layout lays it out (T2108,
/// `pane_stack_grid` over `pane_stack_layout`): every pane's card, which panes
/// are tucked behind a stack's run, and every divider's gutter, in client
/// pixels. Null with no tab, in hero or zoom (each owns the surface), or when
/// the layout could not allocate.
///
/// EVERY geometry walk reads this - placement, the stash's slots, the desk's
/// cards, the divider paint, hit test and drag, the rearrange headers - so a
/// header or a hit band can never sit beside a pane the layout did not put
/// there. It is the one layout function, the way `PaneLayout` is on Mac; the
/// per-split walk it replaced could not honour a pane's 300 DIP minimum or
/// stack a row, because both need to see a whole row at once.
///
/// The focused pane is noted into the stack state first, so a stack's run is
/// built around it. Pane ids are the views' addresses
/// (`pane_stack_grid.viewId`). Caller deinits.
///
/// Inside a chrome paint (`beginPaintGrid`) the grid is built once and lent:
/// a lent grid's `deinit` is a no-op, so every reader keeps its own `defer`.
pub fn stackGrid(self: *Window) ?pane_stack_grid.Grid {
    const got = self.grid_memo.get(self, buildVisibleGrid);
    var g = got.value orelse return null;
    g.lent = got.lent;
    return g;
}

pub fn buildVisibleGrid(self: *Window) ?pane_stack_grid.Grid {
    return self.stackGridOf(.visible);
}

/// Open a paint's grid scope (T2994): until the matching `endPaintGrid`,
/// `stackGrid` lays the grid out once and lends it. Nestable.
pub fn beginPaintGrid(self: *Window) void {
    self.grid_memo.begin();
}

pub fn endPaintGrid(self: *Window) void {
    self.grid_memo.end(self, freePaintGrid);
}

pub fn freePaintGrid(_: *Window, g: *pane_stack_grid.Grid) void {
    g.deinit();
}

pub fn stackGridOf(self: *Window, comptime panes: pane_stack_grid.Panes) ?pane_stack_grid.Grid {
    if (self.tab_count == 0) return null;
    return self.stackGridOfTab(self.active_tab, panes);
}

/// Tab `tab`'s grid as it lays out on show, for `+list`'s `minimized` field
/// (T2103): a background tab reports the strips it will show when selected.
/// Null as `stackGrid` is. Caller deinits.
pub fn stackGridForTab(self: *Window, tab: usize) ?pane_stack_grid.Grid {
    if (tab >= self.tab_count) return null;
    return self.stackGridOfTab(tab, .visible);
}

pub fn stackGridOfTab(self: *Window, tab: usize, comptime panes: pane_stack_grid.Panes) ?pane_stack_grid.Grid {
    return self.stackGridOfTabIn(tab, panes, self.gridRect());
}

/// The active tab's grid as it would lay out with its left edge `dx` px
/// further right - the sidebar's column `dx` px wider (T2815: the probe a
/// sidebar-edge drag's composition model is measured from). Caller deinits.
pub fn stackGridShifted(self: *Window, dx: i32) ?pane_stack_grid.Grid {
    if (self.tab_count == 0) return null;
    var r = self.gridRect();
    r.left += dx;
    if (r.right - r.left < 1) return null;
    return self.stackGridOfTabIn(self.active_tab, .visible, r);
}

pub fn stackGridOfTabIn(self: *Window, tab: usize, comptime panes: pane_stack_grid.Panes, r: w32.RECT) ?pane_stack_grid.Grid {
    var cost_t0: i64 = 0;
    if (resizeTraceOn()) _ = w32.QueryPerformanceCounter(&cost_t0);
    defer if (resizeTraceOn()) {
        var cost_t1: i64 = 0;
        _ = w32.QueryPerformanceCounter(&cost_t1);
        grid_cost.calls += 1;
        grid_cost.qpc += cost_t1 - cost_t0;
    };
    self.noteStackRows();
    if (self.tab_hero_active[tab]) return null;
    const tree = self.tab_trees[tab];
    if (tree.zoomed != null) return null;
    const gpa = self.app.core_app.alloc;
    const state = self.stackState();
    // Only the active tab's focus is noted: a background tab's was noted when
    // it was last on show, and a read must not reorder the stacks.
    if (tab == self.active_tab) {
        const focus = pane_stack_grid.viewId(self.tab_active_pane[tab]);
        if (state.recency.first() != focus) state.noteFocus(focus);
    }
    // A pane that gave way to make room moves to the row's edge (T4571).
    @import("window_stack_sweep.zig").postIfPending(self);
    var built = pane_stack_grid.buildWith(gpa, tree, pane_stack_grid.viewId, panes) catch return null;
    defer built.deinit(gpa);
    pane_stack_grid.applyShadow(&built, tree, &self.ratio_shadow);
    return pane_stack_grid.computeBuilt(
        gpa,
        built,
        .{ .left = r.left, .top = r.top, .right = r.right, .bottom = r.bottom },
        self.scale,
        pane_stack_grid.metrics(self.stackGapDip(), self.paneMinimum()),
        state.provider(),
    ) catch null;
}

/// Carry every collapsed row over whatever changed the trees since the last
/// look (T2083): a close, a stash, a split, a drop, a move. Mac does this in
/// its tree setter; a tab's tree is replaced in a dozen places here, and every
/// one of them is followed by a layout, so the layout is where the change is
/// seen. One state serves the window, so the rows are every tab's.
pub fn noteStackRows(self: *Window) void {
    var arena = std.heap.ArenaAllocator.init(self.app.core_app.alloc);
    defer arena.deinit();
    const rows = self.stackRowsOf(arena.allocator(), null) catch return;
    self.stackState().noteRows(rows) catch |err| log.warn("stacked rows not carried over: {}", .{err});
}

/// Every stacked row's collapse as it stands, for a close's undo to put back
/// (T2126, Mac 2811a3043: the stack state is saved with the tree). Taken
/// before the tree changes, after the layout's own view is brought up to date.
/// Null when it could not be copied: the undo then carries the rows over the
/// way any tree change does.
pub fn stackSaved(self: *Window) ?pane_stack_state.Saved {
    self.noteStackRows();
    return self.stackState().saved() catch null;
}

/// An undo put tab `tab`'s panes back: its rows come back exactly as `saved`
/// had them. The tree change is noted first, as any other is, so the next
/// layout sees nothing left to carry over it; every other tab keeps what the
/// user did there while the undo waited.
pub fn restoreStackRows(self: *Window, tab: usize, saved: *const pane_stack_state.Saved) void {
    if (tab >= self.tab_count) return;
    self.noteStackRows();
    var arena = std.heap.ArenaAllocator.init(self.app.core_app.alloc);
    defer arena.deinit();
    const a = arena.allocator();
    var scope: std.ArrayListUnmanaged(pane_stack_grid.Id) = .empty;
    var it = self.tab_trees[tab].iterator();
    while (it.next()) |entry| scope.append(a, pane_stack_grid.viewId(entry.view)) catch return;
    const rows = self.stackRowsOf(a, null) catch return;
    self.stackState().restoreScoped(saved, scope.items, rows) catch |err|
        log.warn("stacked rows not restored by undo: {}", .{err});
}

/// Tab `tab`'s collapses and focus history as the session layout saves them
/// (T3126, Mac a7fe3e9f8 `persistedPaneStack`), by leaf position in screen
/// order. Null when there is nothing to keep, or no state yet. Allocated in
/// `a` (the capture's arena).
pub fn stackPersisted(self: *Window, a: Allocator, tab: usize) ?pane_stack_state.Persisted {
    if (tab >= self.tab_count) return null;
    const state = if (self.pane_stacks) |*s| s else return null;
    const leaves = self.stackLeavesOf(a, tab) catch return null;
    return state.persisted(a, leaves) catch null;
}

/// Take back a saved tab's collapses and focus history, once its tree is
/// whole and before it is shown (T3126, Mac `adoptPersistedPaneStack`).
/// Adopt the window's active tab last: its focus is then the window's.
pub fn adoptStackPersisted(self: *Window, tab: usize, saved: pane_stack_state.Persisted) void {
    if (tab >= self.tab_count) return;
    var arena = std.heap.ArenaAllocator.init(self.app.core_app.alloc);
    defer arena.deinit();
    const leaves = self.stackLeavesOf(arena.allocator(), tab) catch return;
    self.stackState().adopt(saved, leaves) catch |err| {
        log.warn("stacked rows not restored: {}", .{err});
        return;
    };
    // What is saved is what was written: a fingerprint taken now keeps the
    // first layout from re-saving an unchanged window.
    self.stack_persisted_stamp = self.stackState().collapseStamp();
}

/// Where the caret goes in a restored tab (T3126, Mac `restoredFocusTarget`):
/// the pane focused last there, unless it is stashed, and never a strip of a
/// collapsed row - focusing one would bring it back out - when it is the pane
/// on show nearest it. Sets the tab's focused pane; the tab's selection moves
/// the keyboard there.
pub fn focusRestoredPane(self: *Window, tab: usize) void {
    if (tab >= self.tab_count) return;
    const state = if (self.pane_stacks) |*s| s else return;
    var preferred: ?*PaneView = null;
    for (state.recency.items()) |id| {
        var it = self.tab_trees[tab].iterator();
        while (it.next()) |entry| {
            if (pane_stack_grid.viewId(entry.view) != id) continue;
            // A tab behind another is no more on show than a stashed pane
            // (T4306): the focus goes to a pane the user can see.
            if (!pane_tabs.isHidden(entry.view)) preferred = entry.view;
            break;
        }
        if (preferred != null) break;
    }
    if (preferred) |p| self.tab_active_pane[tab] = p;
    const on_show = self.caretPaneOnShow(tab);
    if (on_show != self.tab_active_pane[tab]) log.info("restored focus goes to the pane on show, not a blade", .{});
    self.tab_active_pane[tab] = on_show;
}

/// The collapses or run sizes changed since the session layout last saw them
/// (T3126, Mac `paneStackDidChange`): re-save the window, so a relaunch - a
/// crash's too - puts every blade back. Called after every layout pass; the
/// fingerprint keeps it to the passes that changed something.
pub fn noteStackPersistChange(self: *Window) void {
    const state = if (self.pane_stacks) |*s| s else return;
    const stamp = state.collapseStamp();
    if (stamp == self.stack_persisted_stamp) return;
    self.stack_persisted_stamp = stamp;
    self.app.markLayoutDirty();
}

/// Tab `tab`'s panes in screen order, the stash included: the positions
/// `pane_stack_state.Persisted` names panes by (Mac's `leaves()`).
pub fn stackLeavesOf(self: *Window, a: Allocator, tab: usize) Allocator.Error![]const pane_stack_grid.Id {
    var out: std.ArrayListUnmanaged(pane_stack_grid.Id) = .empty;
    var it = self.tab_trees[tab].leafIterator();
    while (it.next()) |entry| try out.append(a, pane_stack_grid.viewId(entry.view));
    return out.items;
}

/// Whether `pane` of tab `tab` is a strip of a collapsed row: focusing it
/// would bring it back out.
pub fn isStackMinimized(self: *Window, tab: usize, pane: *PaneView) bool {
    if (tab >= self.tab_count) return false;
    var arena = std.heap.ArenaAllocator.init(self.app.core_app.alloc);
    defer arena.deinit();
    const rows = self.stackRowsOf(arena.allocator(), tab) catch return false;
    return self.stackState().isMinimized(pane_stack_grid.viewId(pane), rows) catch false;
}

/// Where the caret of tab `tab` goes as it is handed back (window activation,
/// T2127): the tab's focused pane, unless it is a strip of a collapsed row -
/// focusing it would bring it back out - when it is the pane on show there
/// nearest it, focused last (`PaneStackState.paneOnShow` over unchanged rows).
pub fn caretPaneOnShow(self: *Window, tab: usize) *PaneView {
    const pane = self.tab_active_pane[tab];
    var arena = std.heap.ArenaAllocator.init(self.app.core_app.alloc);
    defer arena.deinit();
    const rows = self.stackRowsOf(arena.allocator(), tab) catch return pane;
    return self.paneOnShowAfter(tab, pane, rows, arena.allocator()) orelse pane;
}

/// A pane's window just took keyboard focus (a terminal's `WM_SETFOCUS`, a
/// viewer's): whether it becomes its tab's focused pane (T2127, Mac
/// `publishFocusedPane`'s `holdsKeyboardFocus` guard). Not when it is a strip
/// of a collapsed row that the tab has not made its focused pane: that is a
/// stale focus - a deferred or posted one that landed after the pane folded
/// away - and adopting it would bring the strip back out. The caret goes back
/// to the tab's focused pane instead. Every deliberate focus (a strip click,
/// goto_split, a sidebar row, IPC) sets the tab's focused pane first.
pub fn adoptsFocus(self: *Window, tab: usize, pane: *PaneView) bool {
    if (tab >= self.tab_count) return true;
    if (self.tab_active_pane[tab] != pane and self.isStackMinimized(tab, pane)) {
        log.info("stale focus on a folded strip: caret goes back to the pane on show", .{});
        if (tab == self.active_tab) if (self.tab_active_pane[tab].hwnd()) |h| App.deferSetFocus(h); // T48
        return false;
    }
    // A pane tab behind another (T4303): a stray focus is refused like a
    // folded strip's; one a focus path asked for (the tab's focused pane is
    // already it) puts the tab on show, so keys never land in a hidden pane.
    if (pane_tabs.isInactive(pane)) {
        if (self.tab_active_pane[tab] != pane) {
            log.info("stale focus on a hidden pane tab: caret goes back to the pane on show", .{});
            if (tab == self.active_tab) if (self.tab_active_pane[tab].hwnd()) |h| App.deferSetFocus(h); // T48
            return false;
        }
        self.showFocusedPane(tab);
    }
    // A change of focus ends a side pane's featuring (T2257) when it happens,
    // not at the next layout. Also for a pane the tab already made its focused
    // one: every deliberate focus path sets that before the window's focus
    // lands here.
    if (tab == self.active_tab) self.stackState().noteFocusMoved(pane_stack_grid.viewId(pane));
    return true;
}

/// Where a split that leaves the caret where it is goes in (an agent's
/// `+split`, a side pane; T2925, Mac `backgroundSplitAnchor` 251a1a1dc):
/// beside `anchor`, unless the user minimized `anchor` in a collapsed row.
/// Then it goes beside the pane on show nearest it instead. The new pane has
/// to come on show (`PaneStackState.feature`) and a row's run is contiguous,
/// so beside a strip it pulled that strip, and every strip between it and the
/// run, back out with it. Only the user brings a minimized pane back out; a
/// split that takes focus keeps its anchor (the caller does not ask here).
pub fn backgroundSplitAnchor(self: *Window, tab: usize, anchor: SplitTree(PaneView).Node.Handle) SplitTree(PaneView).Node.Handle {
    var view: ?*PaneView = null;
    var it = self.tab_trees[tab].iterator();
    while (it.next()) |entry| if (entry.handle == anchor) {
        view = entry.view;
        break;
    };
    const pane = view orelse return anchor;
    var arena = std.heap.ArenaAllocator.init(self.app.core_app.alloc);
    defer arena.deinit();
    const rows = self.stackRowsOf(arena.allocator(), tab) catch return anchor;
    const on_show = self.paneOnShowAfter(tab, pane, rows, arena.allocator()) orelse return anchor;
    if (on_show == pane) return anchor;
    log.info("background split off a minimized strip goes in beside the pane on show", .{});
    return self.findHandle(tab, on_show) orelse anchor;
}

/// The pane of tab `tab` the caret goes to instead of `candidate` now that
/// its rows changed from `before` (`PaneStackState.paneOnShow`). Null when
/// the answer is no pane of the tab.
pub fn paneOnShowAfter(self: *Window, tab: usize, candidate: *PaneView, before: pane_stack_state.Rows, a: Allocator) ?*PaneView {
    const after = self.stackRowsOf(a, tab) catch return null;
    const id = self.stackState().paneOnShow(pane_stack_grid.viewId(candidate), before, after) catch return null;
    var it = self.tab_trees[tab].iterator();
    while (it.next()) |entry| if (pane_stack_grid.viewId(entry.view) == id) return entry.view;
    return null;
}

/// The rows of one tab's panes on screen, or of every tab's (`tab` null).
/// Allocated in `a` (an arena).
pub fn stackRowsOf(self: *Window, a: Allocator, tab: ?usize) Allocator.Error!pane_stack_state.Rows {
    var out: std.ArrayListUnmanaged([]const []const pane_stack_grid.Id) = .empty;
    for (0..self.tab_count) |t| {
        if (tab != null and tab.? != t) continue;
        try pane_stack_grid.appendRows(a, &out, self.tab_trees[t], pane_stack_grid.viewId);
    }
    return out.items;
}

pub fn stackState(self: *Window) *pane_stack_state.PaneStackState {
    if (self.pane_stacks == null) self.pane_stacks = pane_stack_state.PaneStackState.init(self.app.core_app.alloc);
    return &self.pane_stacks.?;
}

/// The space between two side-by-side panes, in DIPs: the elevated style's
/// gap (T1831), or the flat style's 6 DIP gutter with its line down the
/// middle (T2125, Mac's `flatGap`; `split_geometry.flatGutterPx`).
///
/// Given as the gutter's whole PIXELS over the scale, not as the DIP
/// constant, so the gap the grid lays out in pixels (`Metrics.scaled`) is
/// exactly the gutter `flatGutterPx` rounds once - 8 px for 6 DIP at 125% -
/// wherever it falls.
/// `macos-pane-min-width` / `-height` (T2587, Mac 92ab0c9f1), read under
/// Mac's keys: the smallest a pane may be before its row stacks. Read on
/// every layout pass, so a reload restacks on the next one.
pub fn paneMinimum(self: *Window) pane_stack_layout.Metrics.Minimum {
    return .fromConfig(self.app.config.@"macos-pane-min-width", self.app.config.@"macos-pane-min-height");
}

pub fn stackGapDip(self: *Window) f64 {
    const px = self.stackGapPx();
    const scale: f64 = if (self.scale > 0) self.scale else 1;
    return @as(f64, @floatFromInt(px)) / scale;
}

/// `stackGapDip` in the whole pixels the grid lays out. It is also the band
/// the divider solver (`split_resize`) models each split with: a solver whose
/// band is narrower than the gutter on screen misplaces every nested boundary
/// by half the difference, and a held key repeats that once per press (T2125).
pub fn stackGapPx(self: *Window) i32 {
    return pane_elevation.gapPx(self.paneStyle(), self.scale) orelse
        split_geometry.flatGutterPx(self.scale);
}

/// Write the ratios on screen into the tree before a divider moves (T2108).
/// Where a pane's minimum overrides the ratios the user made, what is on
/// screen is `Result.displayed_ratio`, not the stored ratio; a drag or a
/// keyboard step solved against the stored one would first jump the divider
/// to where the stored ratio says it is. Only splits with a divider on screen
/// are touched: a split the stash collapsed keeps the slot its pane returns
/// to, and a row that is stacked has no ratio on screen at all.
pub fn adoptDisplayedRatios(self: *Window) void {
    var grid = self.stackGrid() orelse return;
    defer grid.deinit();
    const tree = &self.tab_trees[self.active_tab];
    for (grid.result.dividers.items) |d| {
        if (d.node >= tree.nodes.len or d.node >= grid.result.displayed_ratio.len) continue;
        switch (tree.nodes[d.node]) {
            .leaf => {},
            .split => |sp| {
                const shown = grid.result.displayed_ratio[d.node];
                if (@abs(shown - @as(f64, sp.ratio)) > 1e-3) self.setSplitRatio(self.active_tab, d.node, shown);
            },
        }
    }
}

pub fn winRect(r: pane_stack_grid.PxRect) w32.RECT {
    return .{ .left = r.left, .top = r.top, .right = r.right, .bottom = r.bottom };
}

/// `GHOZTTY_STACK_TRACE` (T2485 D9): log every card the layout pass places -
/// the branch `planStackSlide` took, each card's glide, and where `placeGrid`
/// put each pane and why - so a frame capture can name what moved a pane.
/// Read once and cached: it runs on every drag step.
var stack_trace_state: ?trace_ring.Mode = null;

/// `GHOZTTY_RESIZE_TRACE` (T2516): QPC stamps on a window resize's messages,
/// so a film of the window (whose frames carry the compose's QPC time) can be
/// lined up against when the pass that should have painted each one ran.
/// Kept in memory and written out once the resize is quiet (T2600,
/// `resize_trace.zig`).
pub fn resizeTraceOn() bool {
    return resize_trace.on();
}

/// What the layout grid cost since the last `resize trace grid` line (T2577):
/// every geometry walk lays the whole grid out again, so a pass pays it once
/// per walk.
var grid_cost: struct { calls: u32 = 0, qpc: i64 = 0 } = .{};

/// `stackTraceOn` for the pane's resize stamps (T2732), and the per-pane move
/// trace, which takes each pane's own WM_SIZE back out of its move (T2845).
pub fn batchCostOn() bool {
    return stackTraceOn() or pane_move_trace.on();
}

/// Move one pane in a batch of its own and attribute the time (T2845,
/// `pane_move_trace.zig`). Its WM_SIZE is held exactly as the shared batch
/// holds it, so the resize work still runs in `endPaneBatchFilled`.
pub fn tracedMove(self: *Window, h: w32.HWND, x: i32, y: i32, cx: i32, cy: i32, flags: u32) void {
    const key = @intFromPtr(h);
    const was_held = self.held_resizes_on;
    self.held_resizes_on = true;
    defer self.held_resizes_on = was_held;
    const own0 = Window.batch_cost.size_qpc;
    const viewer0 = ViewerPane.handler_cost;
    const before = present_stamps.table.read(key);
    const others = pane_move_trace.othersBusy(key);
    var t0: i64 = 0;
    _ = w32.QueryPerformanceCounter(&t0);
    var moved = false;
    if (w32.BeginDeferWindowPos(1)) |b| {
        if (w32.DeferWindowPos(b, h, null, x, y, cx, cy, flags)) |n| {
            _ = w32.EndDeferWindowPos(n);
            moved = true;
        }
    }
    if (!moved) _ = w32.SetWindowPos(h, null, x, y, cx, cy, flags);
    var t1: i64 = 0;
    _ = w32.QueryPerformanceCounter(&t1);
    // A viewer's own WM_SIZE / WM_MOVE run inside its move (T2866): nothing
    // holds them, so they are the pane's own time too, and named apart.
    const viewer_size = ViewerPane.handler_cost.size_qpc -% viewer0.size_qpc;
    const viewer_move = ViewerPane.handler_cost.move_qpc -% viewer0.move_qpc;
    pane_move_trace.record(key, .{
        .begin = t0,
        .end = t1,
        .own = (Window.batch_cost.size_qpc - own0) + viewer_size + viewer_move,
        .viewer_size = viewer_size,
        .viewer_move = viewer_move,
        .before = before,
        .after = present_stamps.table.read(key),
        .others_busy = others,
    });
}

pub fn resizeTraceGrid() void {
    if (!resizeTraceOn()) return;
    resize_trace.line("resize trace grid calls={d} us={d}", .{ grid_cost.calls, @divTrunc(grid_cost.qpc, 10) });
    grid_cost = .{};
}

pub fn resizeTraceMsg(hwnd: w32.HWND, msg: u32) void {
    resize_trace.msg(hwnd, msg);
    // The ring is written out by this timer once the resize goes quiet
    // (T2600); armed once per batch, so a stamp never pays for a SetTimer.
    if (resize_trace.wantsTimer() and w32.SetTimer(hwnd, RESIZE_TRACE_FLUSH_TIMER_ID, @intCast(resize_trace.quiet_ms), null) != 0)
        resize_trace.armed = true;
}

/// `WM_TIMER` for `RESIZE_TRACE_FLUSH_TIMER_ID`: write the resize trace's ring
/// out once the size loop has ended and no layout pass has stamped for
/// `resize_trace.quiet_ms`, so the write lands outside every timed pass.
pub fn resizeTraceFlushTick(self: *Window, hwnd: w32.HWND) void {
    if (self.in_size_loop or !resize_trace.quiet()) return;
    _ = w32.KillTimer(hwnd, RESIZE_TRACE_FLUSH_TIMER_ID);
    resize_trace.armed = false;
    resize_trace.flush();
}

/// A lap timed twice under `GHOZTTY_RESIZE_TRACE` (T2712): wall clock, and
/// the UI thread's own CPU time over it. A paint that shares the box with the
/// renderer threads can read slow on the wall clock only because it was not
/// scheduled; the gap between the two numbers says how much of a lap that is.
pub const CpuLap = struct {
    qpc: i64 = 0,
    cycles: u64 = 0,

    /// Thread cycles per microsecond, measured once by a short busy spin:
    /// the thread runs throughout, so its cycles track the wall clock there.
    var cycles_per_us: ?f64 = null;

    pub fn start() CpuLap {
        if (!resizeTraceOn()) return .{};
        if (cycles_per_us == null) calibrate();
        var l: CpuLap = .{};
        _ = w32.QueryThreadCycleTime(w32.GetCurrentThread(), &l.cycles);
        _ = w32.QueryPerformanceCounter(&l.qpc);
        return l;
    }

    fn calibrate() void {
        const th = w32.GetCurrentThread();
        var c0: u64 = 0;
        var c1: u64 = 0;
        var q0: i64 = 0;
        var q1: i64 = 0;
        _ = w32.QueryThreadCycleTime(th, &c0);
        _ = w32.QueryPerformanceCounter(&q0);
        const f = qpcFreqWin();
        while (true) {
            _ = w32.QueryPerformanceCounter(&q1);
            if (@divTrunc((q1 - q0) * 1_000_000, f) >= 3000) break;
        }
        _ = w32.QueryThreadCycleTime(th, &c1);
        const us: f64 = @floatFromInt(@divTrunc((q1 - q0) * 1_000_000, f));
        cycles_per_us = @as(f64, @floatFromInt(c1 -% c0)) / @max(us, 1);
    }

    pub fn report(self: CpuLap, comptime what: []const u8) void {
        if (self.qpc == 0) return;
        var c: u64 = 0;
        var q: i64 = 0;
        _ = w32.QueryThreadCycleTime(w32.GetCurrentThread(), &c);
        _ = w32.QueryPerformanceCounter(&q);
        const wall_us = @divTrunc((q - self.qpc) * 1_000_000, qpcFreqWin());
        const rate = cycles_per_us orelse 1;
        const cpu_us: i64 = @intFromFloat(@as(f64, @floatFromInt(c -% self.cycles)) / @max(rate, 1));
        resize_trace.line("resize trace cpu " ++ what ++ " wall_us={d} cpu_us={d}", .{ wall_us, cpu_us });
    }
};

pub fn qpcFreqWin() i64 {
    var f: i64 = 0;
    _ = w32.QueryPerformanceFrequency(&f);
    return @max(f, 1);
}

pub fn resizeTrace(comptime what: []const u8, hwnd: w32.HWND) void {
    resize_trace.stamp(what, hwnd);
}

pub fn stackTraceMode() trace_ring.Mode {
    if (stack_trace_state) |v| return v;
    const raw = std.process.getEnvVarOwned(std.heap.page_allocator, "GHOZTTY_STACK_TRACE") catch null;
    defer if (raw) |r| std.heap.page_allocator.free(r);
    const v = trace_ring.modeOf(raw);
    stack_trace_state = v;
    return v;
}

pub fn stackTraceOn() bool {
    return stackTraceMode() != .off;
}

/// `GHOZTTY_STACK_TRACE=ring` (T2485 D17): the trace's lines, kept in memory
/// while a drag runs and written out when it ends (`flushStackTrace`), so the
/// trace no longer slows the glide it is recording. 65536 lines of 256 bytes,
/// zeroed, so the pages stay untouched unless the knob is set. A 4K drag
/// glide writes about 30k lines (T2951): at 16384 the ring dropped 13.8k of
/// them, so the per-tick lines a script read back were ~57% of the ticks.
var stack_ring: trace_ring.Ring(65536, 256) = .{};


pub fn stackTrace(comptime fmt: []const u8, args: anytype) void {
    switch (stackTraceMode()) {
        .off => {},
        .log => log.info(fmt, args),
        .ring => stack_ring.add(fmt, args),
    }
}

/// The renderer threads' presents (T2485 D22): what each pane's surface
/// actually received, a swap or a dropped frame, at what size, on the frame
/// clock. Its own ring behind a lock, since every pane renders on its own
/// thread; flushed with the stack trace's.
var present_ring: trace_ring.Ring(8192, 128) = .{};
var present_ring_lock: std.Thread.Mutex = .{};

/// Renderer thread, once per frame end, when the stack trace is on.
/// `resize trace <what>` from a pane's renderer thread (T2577): where its
/// frame starts and where the swap starts, on the same clock as the pass.
pub fn traceRenderStage(comptime what: []const u8, hwnd: ?w32.HWND) void {
    if (!resizeTraceOn()) return;
    var t: i64 = 0;
    _ = w32.QueryPerformanceCounter(&t);
    const h: usize = if (hwnd) |p| @intFromPtr(p) else 0;
    resize_trace.line("resize trace " ++ what ++ " hwnd={x} qpc={d}", .{ h, t });
}

/// The window presenter's swap put pane `hwnd`'s `width` x `height` frame on
/// screen (T2621): the event that answers a layout pass waiting for that
/// pane. `GHOZTTY_RESIZE_TRACE` only.
pub fn tracePresenterShown(hwnd: ?w32.HWND, width: u32, height: u32) void {
    if (!resizeTraceOn()) return;
    var t: i64 = 0;
    _ = w32.QueryPerformanceCounter(&t);
    const h: usize = if (hwnd) |p| @intFromPtr(p) else 0;
    resize_trace.line("resize trace pres-shown hwnd={x} w={d} h={d} qpc={d}", .{ h, width, height, t });
}

/// A composition-hosted viewer page was placed (T4419), `GHOZTTY_RESIZE_TRACE`
/// only: the host's client size, the clip its container and riders took, the
/// card shape that clip was cut to (`shape_r` -1: no shape), the address
/// band's uploaded width and the page's Bounds right. Off the input desktop
/// these all read exact while the on-screen film shows page and band 6 px
/// short of the host at rest, and a ReleaseSafe film compiles the debug
/// `viewer comp clip` line out - so this is the line that names which input
/// was a step stale.
pub fn traceViewerComp(hwnd: ?w32.HWND, host_w: i32, host_h: i32, clip_r: f32, clip_b: f32, shape_r: i32, band_w: i32, page_r: i32) void {
    if (!resizeTraceOn()) return;
    var t: i64 = 0;
    _ = w32.QueryPerformanceCounter(&t);
    const h: usize = if (hwnd) |p| @intFromPtr(p) else 0;
    resize_trace.line("resize trace viewer-comp hwnd={x} host={d}x{d} clip_r={d:.0} clip_b={d:.0} shape_r={d} band_w={d} page_r={d} qpc={d}", .{
        h, host_w, host_h, clip_r, clip_b, shape_r, band_w, page_r, t,
    });
}

/// The renderer thread's last swap began here (T2732), stack trace only.
threadlocal var swap_began_qpc: i64 = 0;

pub fn traceSwapBegin() void {
    if (!stackTraceOn()) return;
    _ = w32.QueryPerformanceCounter(&swap_began_qpc);
}

pub fn tracePresent(hwnd: ?w32.HWND, drawn: u64, swapped: bool) void {
    const stack = stackTraceOn();
    if (!stack and !resizeTraceOn()) return;
    var t: i64 = 0;
    _ = w32.QueryPerformanceCounter(&t);
    const h: usize = if (hwnd) |p| @intFromPtr(p) else 0;
    const w: u32 = @truncate(drawn >> 32);
    const ht: u32 = @truncate(drawn);
    // Each pane's present on the resize trace's clock (T2577): the pass ends
    // for the screen at the LAST of these, not at the frame wait.
    if (!stack) {
        resize_trace.line("resize trace present hwnd={x} qpc={d} size={d}x{d}", .{ h, t, w, ht });
        return;
    }
    if (stackTraceMode() == .log) {
        log.info("stack trace present hwnd={x} qpc={d} size={d}x{d} swapped={}", .{ h, t, w, ht, swapped });
        return;
    }
    present_ring_lock.lock();
    defer present_ring_lock.unlock();
    present_ring.add("stack trace present hwnd={x} qpc={d} size={d}x{d} swapped={} began={d}", .{ h, t, w, ht, swapped, if (swapped) swap_began_qpc else 0 });
}

/// QPC now when the stack trace is on, else 0 (no clock read off the trace).
pub fn traceQpc() i64 {
    if (!stackTraceOn()) return 0;
    var t: i64 = 0;
    _ = w32.QueryPerformanceCounter(&t);
    return t;
}

/// One window-presenter compose (T3970): when it began (before its lock),
/// when its swap began, and when the swap returned (now); how many panes it
/// took a fresh frame from, blitted, and composed. In the present ring,
/// beside the pane renderers' presents into their slots.
pub fn traceCompose(began: i64, swap_began: i64, fresh: usize, blitted: usize, panes: usize) void {
    if (!stackTraceOn()) return;
    var t: i64 = 0;
    _ = w32.QueryPerformanceCounter(&t);
    if (stackTraceMode() == .log) {
        log.info("stack trace compose qpc={d} began={d} swap={d} fresh={d} blitted={d} panes={d}", .{ t, began, swap_began, fresh, blitted, panes });
        return;
    }
    present_ring_lock.lock();
    defer present_ring_lock.unlock();
    present_ring.add("stack trace compose qpc={d} began={d} swap={d} fresh={d} blitted={d} panes={d}", .{ t, began, swap_began, fresh, blitted, panes });
}

/// The back-buffer check of a first frame at a new size (T2485 D22 `verify`):
/// `tries` 0 is the frame's own blit, more is a rebind-and-blit retry, and
/// `landed=false` is a swap dropped. In the present ring, beside its present.
pub fn traceVerify(hwnd: ?w32.HWND, drawn: u64, tries: u8, landed: bool) void {
    if (!stackTraceOn()) return;
    var t: i64 = 0;
    _ = w32.QueryPerformanceCounter(&t);
    const h: usize = if (hwnd) |p| @intFromPtr(p) else 0;
    const w: u32 = @truncate(drawn >> 32);
    const ht: u32 = @truncate(drawn);
    if (stackTraceMode() == .log) {
        log.info("stack trace verify hwnd={x} qpc={d} size={d}x{d} tries={d} landed={}", .{ h, t, w, ht, tries, landed });
        return;
    }
    present_ring_lock.lock();
    defer present_ring_lock.unlock();
    present_ring.add("stack trace verify hwnd={x} qpc={d} size={d}x{d} tries={d} landed={}", .{ h, t, w, ht, tries, landed });
}

/// Write out what the ring holds, oldest first, and empty it.
pub fn flushStackTrace() void {
    if (stackTraceMode() != .ring) return;
    {
        present_ring_lock.lock();
        defer present_ring_lock.unlock();
        if (present_ring.count > 0) {
            log.info("stack trace ring presents={d} dropped={d}", .{ present_ring.count, present_ring.dropped });
            var pit = present_ring.iterator();
            while (pit.next()) |line| log.info("{s}", .{line});
            present_ring.clear();
        }
    }
    if (stack_ring.count == 0) return;
    log.info("stack trace ring lines={d} dropped={d}", .{ stack_ring.count, stack_ring.dropped });
    var it = stack_ring.iterator();
    while (it.next()) |line| log.info("{s}", .{line});
    stack_ring.clear();
}

/// A rect for the stack trace: `left,top+wxh`, or `-` for none.
pub const TraceRect = struct {
    r: ?pane_stack_grid.PxRect,
    pub fn format(self: TraceRect, w: *std.Io.Writer) std.Io.Writer.Error!void {
        const r = self.r orelse return w.writeAll("-");
        try w.print("{d},{d}+{d}x{d}", .{ r.left, r.top, r.width(), r.height() });
    }
};

pub fn traceRect(r: ?pane_stack_grid.PxRect) TraceRect {
    return .{ .r = r };
}

test "T3479: a grid rect crosses to a RECT unchanged and traces as left,top+WxH" {
    const testing = std.testing;
    const r: pane_stack_grid.PxRect = .{ .left = 10, .top = 20, .right = 110, .bottom = 70 };
    const w = winRect(r);
    try testing.expectEqual(@as(i32, 10), w.left);
    try testing.expectEqual(@as(i32, 20), w.top);
    try testing.expectEqual(@as(i32, 110), w.right);
    try testing.expectEqual(@as(i32, 70), w.bottom);

    var buf: [64]u8 = undefined;
    try testing.expectEqualStrings("10,20+100x50", try std.fmt.bufPrint(&buf, "{f}", .{traceRect(r)}));
    try testing.expectEqualStrings("-", try std.fmt.bufPrint(&buf, "{f}", .{traceRect(null)}));
}
