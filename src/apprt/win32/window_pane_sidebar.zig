//! Window pane sidebar plane (T3467, a T1777 plane of Window.zig).
//!
//! The pane sidebar as the window drives it: its mode, column and insets,
//! the coalesced sync, expand/collapse, width and the drag tick, the order
//! it lists panes in, and the verbs its rows offer (activate, stash,
//! exchange, close, pop out). With it go the glide and column-shift notes a
//! tab drop leaves for the next layout, and the active-pane accessors
//! (getActivePane, findTabIndex, findHandle). Moved verbatim out of
//! Window.zig; Window.zig aliases every function back under its Split
//! modules banner, so each `self.f(x)` call site is unchanged.

const Window = @import("Window.zig");

const std = @import("std");
const App = @import("App.zig");
const Surface = @import("Surface.zig");
const PaneView = @import("PaneView.zig");
const SplitTree = @import("../../datastruct/split_tree.zig").SplitTree;
const pane_stash = @import("pane_stash.zig");
const pane_tabs = @import("pane_tabs.zig");
const pane_sidebar = @import("pane_sidebar.zig");
const sidebar_order = @import("pane_sidebar_order.zig");
const sidebar_shared = @import("pane_sidebar_shared.zig");
const PaneSidebar = @import("PaneSidebar.zig");
const w32 = @import("win32.zig");
const FrameClock = @import("FrameClock.zig");
const pane_stack_grid = @import("pane_stack_grid.zig");
const pane_stack_slide = @import("pane_stack_slide.zig");
const CompDragThread = @import("CompDragThread.zig");
const lab_plant = @import("lab_plant.zig");
const workspace_host = @import("workspace_host.zig");
const pane_id = @import("../ipc/pane_id.zig");

const SIDEBAR_SYNC_MS = Window.SIDEBAR_SYNC_MS;
const SIDEBAR_SYNC_TIMER_ID = Window.SIDEBAR_SYNC_TIMER_ID;
const composeOpaqueLayer = Window.composeOpaqueLayer;
const log = Window.log;

/// The sidebar's mode for this window as it is sized right now.
pub fn paneSidebarMode(self: *const Window) pane_sidebar.Mode {
    if (self.is_quick_terminal or self.tab_count == 0) return .hidden;
    // Parked (T3193): the column it will have on show, at the shared
    // window's width, so its grid is the one it will be shown with.
    var rc: w32.RECT = undefined;
    if (!self.contentClientRect(&rc)) return .hidden;
    const w_dip = @as(f32, @floatFromInt(rc.right - rc.left)) / self.scale;
    // Hero mode has the tab to itself (T3131, Mac 997b26535
    // `PaneSidebarState.isSuppressed`): the sidebar steps aside while it is
    // on, per tab, and the shared hide/show flag is never touched.
    const suppressed = self.tab_hero_active[self.active_tab];
    return pane_sidebar.mode(self.pane_sidebar_expanded, self.pane_sidebar_hidden or suppressed, w_dip);
}

/// The width the sidebar's column takes from the grid, in pixels.
pub fn paneSidebarColumnPx(self: *const Window) i32 {
    return pane_sidebar.columnPxFor(self.paneSidebarMode(), self.pane_sidebar_width_dip, self.scale, self.paneStyle() == .elevated);
}

/// The space around the sidebar's raised card in this window's pane style
/// (T1850), and how far it reaches up beside the tab strip (T1900).
pub fn paneSidebarInsets(self: *const Window) pane_sidebar.RailInsets {
    var in = pane_sidebar.railInsets(self.paneStyle() == .elevated);
    in.reach_px = self.paneSidebarReachPx();
    return in;
}

/// Client y where the sidebar's column starts: under the chrome, or up
/// beside the tab strip (T1900).
pub fn paneSidebarTop(self: *const Window) i32 {
    return self.chromeHeight() - self.paneSidebarReachPx();
}

/// Bring the sidebar up to date with the window: create it on first use,
/// place its column, and refresh its roster. Cheap when nothing changed, so
/// every layout, focus and title event can call it.
pub fn syncPaneSidebar(self: *Window) void {
    self.syncPaneSidebarScoped(.now);
}

/// Ask for a sidebar refresh soon rather than now (T1935): the title-change
/// path. A direct `syncPaneSidebar` before the timer fires takes its place.
pub fn scheduleSidebarSync(self: *Window) void {
    if (self.sidebar_sync_armed) return;
    const hwnd = self.hwnd orelse return;
    if (w32.SetTimer(hwnd, SIDEBAR_SYNC_TIMER_ID, SIDEBAR_SYNC_MS, null) == 0) {
        self.syncPaneSidebar();
        return;
    }
    self.sidebar_sync_armed = true;
}

pub fn sidebarSyncTimerFire(self: *Window) void {
    // The other windows' lists are refreshed once for every window that asked
    // in this interval, not once per window (T1935).
    self.syncPaneSidebarScoped(.coalesced);
}

pub const ScopeRefresh = enum { now, coalesced };

pub fn syncPaneSidebarScoped(self: *Window, scopes: ScopeRefresh) void {
    if (self.sidebar_sync_armed) {
        if (self.hwnd) |h| _ = w32.KillTimer(h, SIDEBAR_SYNC_TIMER_ID);
        self.sidebar_sync_armed = false;
    }
    if (self.closing or self.is_quick_terminal) return;
    const hwnd = self.hwnd orelse return;
    if (self.sidebar == null) {
        if (self.tab_count == 0) return;
        self.sidebar = PaneSidebar.create(self.app.core_app.alloc, self, hwnd);
        // A GDI child with no redirection surface under it (T2548).
        if (self.noredir) if (self.sidebar) |made| composeOpaqueLayer(made.hwnd, "pane sidebar");
    }
    if (self.pane_header_stale) {
        self.pane_header_stale = false;
        if (self.headerStyle() == .pane) self.repaintRearrangeHeaders();
    }
    const sb = self.sidebar orelse return;
    var rc: w32.RECT = undefined;
    if (!self.layoutClientRect(hwnd, &rc)) return;
    rc.top += self.paneSidebarTop();
    rc.right = rc.left + self.paneSidebarColumnPx();
    sb.refresh();
    sb.place(rc, self.paneSidebarMode(), self.scale);
    const strip_left = self.tabBarLeft();
    if (strip_left != self.pane_sidebar_strip_left) {
        self.pane_sidebar_strip_left = strip_left;
        self.invalidateChrome();
    }
    // Whatever changed here may be on another window's all-windows list
    // (T1829): every caller of this - layout, focus, titles, activity - is
    // exactly the set of things those lists show.
    switch (scopes) {
        .now => PaneSidebar.refreshScopes(self.app.windows.items, self),
        .coalesced => self.app.schedulePaneScopes(),
    }
}

/// `toggle_pane_sidebar` (Mac Ctrl+Cmd+S, here Ctrl+Shift+S): hide or show
/// the sidebar entirely. The grid takes the column back, or gives it up.
pub fn togglePaneSidebar(self: *Window) void {
    const before = self.paneSidebarColumnPx();
    self.pane_sidebar_hidden = !self.pane_sidebar_hidden;
    self.noteColumnShift(before);
    self.paneSidebarLayoutChanged();
}

/// How long a noted column shift waits for the layout that takes it (Mac
/// `PaneStackState.columnShiftLifetime`, 0.5 s).
pub const column_shift_ms: u64 = 500;

/// The sidebar's column just changed from `before` pixels wide (T2291; Mac
/// `changingPaneSidebarColumn`): tell the grid, so the layout that follows
/// glides its cards over rather than snapping. A change that leaves the
/// column as wide as it was is no shift.
pub fn noteColumnShift(self: *Window, before: i32) void {
    if (self.paneSidebarColumnPx() == before) return;
    self.column_shift_at = w32.GetTickCount64();
}

/// The pending column shift, taken: whether one was noted recently enough.
pub fn takeColumnShift(self: *Window) bool {
    const at = self.column_shift_at orelse return false;
    self.column_shift_at = null;
    return w32.GetTickCount64() -| at < column_shift_ms;
}

/// See `glide_request`. At most one carry per place a tab drop touches: the
/// anchor's, and the one the dropped pane left.
pub const GlideRequest = struct {
    at: u64,
    carried: [2]pane_stack_slide.Carry = undefined,
    len: usize = 0,

    pub fn carries(self: *const GlideRequest) []const pane_stack_slide.Carry {
        return self.carried[0..self.len];
    }
};

/// One carry for `noteGlide`: `shown` on show where `was` was.
pub const GlidePair = struct { shown: ?*PaneView, was: *PaneView };

/// Ask the next layout to glide (T4320), carrying `shown` from `was` for
/// each pair given (`shown` null skips one).
pub fn noteGlide(self: *Window, pairs: []const GlidePair) void {
    var req: GlideRequest = .{ .at = w32.GetTickCount64() };
    for (pairs) |p| {
        const shown = p.shown orelse continue;
        if (req.len == req.carried.len) break;
        req.carried[req.len] = .{ .shown = pane_stack_grid.viewId(shown), .was = pane_stack_grid.viewId(p.was) };
        req.len += 1;
    }
    self.glide_request = req;
}

/// The pending glide request, taken: null when there is none or it is stale.
pub fn takeGlideRequest(self: *Window) ?GlideRequest {
    const req = self.glide_request orelse return null;
    self.glide_request = null;
    return if (w32.GetTickCount64() -| req.at < column_shift_ms) req else null;
}

/// The tab of `view`'s group that takes over its place when `view` leaves it
/// (T4320; Mac `carriedPlaces`): read `mates` before the drop (`groupMates`)
/// and ask after it, when `view` was the tab on show there. Null otherwise.
pub fn tabTakingOver(mates: []const *PaneView, view: *PaneView) ?*PaneView {
    for (mates) |m| if (m != view and !pane_stash.isHidden(m)) return m;
    return null;
}

/// The other tabs of `view`'s place while `view` is the one on show, before a
/// drop moves it (`tabTakingOver`); empty otherwise.
pub fn groupMates(tree: SplitTree(PaneView), view: *PaneView, buf: []*PaneView) []*PaneView {
    if (!pane_tabs.inGroup(view) or pane_tabs.isInactive(view)) return buf[0..0];
    return pane_tabs.members(tree, view.tab_group, buf);
}

/// Collapse or expand the sidebar (T2289, Mac `setPaneSidebarExpanded`):
/// flat panel <-> mini rail, from the one header toggle or a rail pulled out
/// by its edge. Refused while the window is too narrow for the panel - the
/// rail is forced there and its toggle is off - so a click on a disabled
/// toggle cannot quietly flip a choice the user cannot see.
pub fn setPaneSidebarExpanded(self: *Window, expanded: bool, cause: []const u8) void {
    if (expanded == self.pane_sidebar_expanded) return;
    if (expanded and !self.paneSidebarCanExpand()) {
        log.info("pane sidebar expand refused: window too narrow cause={s}", .{cause});
        return;
    }
    const before = self.paneSidebarColumnPx();
    self.pane_sidebar_expanded = expanded;
    log.info("pane sidebar expanded={} cause={s}", .{ expanded, cause });
    // Mid edge-drag the grid now glides to the new column: whatever the
    // drag's composition thread was extrapolating is not the screen (T2815).
    self.compDragThreadIdle();
    self.noteColumnShift(before);
    self.paneSidebarLayoutChanged();
}

/// Whether this window is wide enough for the expanded panel
/// (`pane_sidebar.canExpand`).
pub fn paneSidebarCanExpand(self: *const Window) bool {
    const hwnd = self.hwnd orelse return false;
    var rc: w32.RECT = undefined;
    if (!self.layoutClientRect(hwnd, &rc)) return false;
    return pane_sidebar.canExpand(@as(f32, @floatFromInt(rc.right - rc.left)) / self.scale);
}

/// The panel's edge was dragged (T1846): set the panel width. It is ONE
/// preference for every window (Mac `PaneSidebarSharedState.width`): this
/// window takes it as it moves, new windows start from it, and every other
/// window takes it when it is next activated (`paneSidebarCatchUp`, T2336) -
/// a drag never relays out every window per mouse move.
pub fn setPaneSidebarWidth(self: *Window, dip: f32) void {
    const w = pane_sidebar.clampWidth(dip);
    PaneSidebar.remembered.width_dip = w;
    if (self.closing or self.pane_sidebar_width_dip == w) return;
    self.pane_sidebar_width_dip = w;
    // Every tick re-arms the settle (T4535): the parked workspaces take the
    // width once, where the edge comes to rest.
    sidebarColumnChangedForParked(self);
    if (self.paneSidebarMode() == .expanded) {
        // T2359: every call is a tick of a drag the user is watching, so each
        // pane waits for a frame at its new size the way a divider drag's do
        // (T1031/T1393). The plain pass resized every terminal and walked
        // away, and the grid read as lagging behind the pointer and snapping.
        var timer = if (self.drag_perf_on) std.time.Timer.start() catch null else null;
        defer if (timer) |*t| self.recordDragTick(t.read() / std.time.ns_per_us);
        // In the composition tree the cards follow the edge first and the
        // pass - with the panel's sync and paint behind it - coalesces (T2769).
        self.comp_drag_move_t0 = if (self.drag_perf_on) std.time.Instant.now() catch null else null;
        // T2815: the same window-thread stall seam a divider drag has.
        self.comp_drag_moves +|= 1;
        CompDragThread.debugStall(self.comp_drag_moves);
        lab_plant.onDragMove(self.comp_drag_moves);
        // T4298: the terminals hold their grid while the edge moves - the
        // cards follow it and each grid reflows once, at a rest or the
        // release - instead of every program taking a resize per step.
        if (!self.sidebar_edge_dragging) {
            self.sidebar_edge_dragging = true;
            self.syncViewerDragFade();
        }
        self.noteDragMotion();
        self.comp_drag_sidebar_pending = true;
        if (self.compDragMove()) return;
        self.comp_drag_sidebar_pending = false;
        self.layoutSplitsLive();
        if (timer) |*t| self.frame_layout_us = t.read() / std.time.ns_per_us;
        self.sidebarTickTail();
    }
}

/// What a sidebar-edge tick does after its layout pass: the pass's line, the
/// panel at its new width, and what the tick uncovered painted (T2359/T2418).
pub fn sidebarTickTail(self: *Window) void {
    self.reportResizePass("sidebar");
    self.syncPaneSidebar();
    self.paintSidebarTick();
}

/// Paint what a sidebar edge-drag tick just uncovered, before the next tick
/// (T2418). The panel is resized after the grid's band paint, and a widened
/// panel's new strip - or the window pixels a narrowed one gives back - is
/// only marked invalid. During the drag the next mouse move is always queued
/// by the time a tick ends, so WM_PAINT never ran: the strip kept the window
/// pixels it was grown over, the accent bar the gutter had painted there on
/// each earlier tick. The user's screenshot (1.50.9) was a panel still drawn
/// at its drag-start width with fifteen copies of the bar beside it.
/// `GHOZTTY_KEEP_VACATED_GUTTERS` leaves it to WM_PAINT, the control the
/// `sidebar tick unpainted=` line is measured against.
pub fn paintSidebarTick(self: *Window) void {
    const hwnd = self.hwnd orelse return;
    const sb = self.sidebar orelse return;
    if (!self.keep_vacated_gutters) {
        _ = w32.UpdateWindow(sb.hwnd);
        _ = w32.UpdateWindow(hwnd);
    }
    if (self.drag_perf_on) {
        const panel = w32.GetUpdateRect(sb.hwnd, null, 0) != 0;
        const window = w32.GetUpdateRect(hwnd, null, 0) != 0;
        log.info("sidebar tick unpainted={d} panel={} window={}", .{ @intFromBool(panel or window), panel, window });
    }
}

/// The panel's edge drag let go (T2359): what it cost, in the same line a
/// divider drag reports.
pub fn paneSidebarDragEnded(self: *Window) void {
    self.comp_drag_moves = 0;
    // The composition thread lets go first (T2815): the last pass below must
    // not be overwritten by a tick behind it. Stopping marks a pass owed when
    // the thread wrote anything, so the pane visuals land on the truth.
    if (self.comp_drag_thread_sidebar) {
        self.compDragThreadStop();
        self.comp_drag_thread_sidebar = false;
        if (self.drag_layout_pending) self.comp_drag_sidebar_pending = true;
    }
    // A tick the compositor coalescer left behind lands now (T2769).
    if (self.comp_drag_sidebar_pending and self.drag_layout_pending and self.stack_slide_last == null)
        self.compDragPass(self.compDragNow(), FrameClock.periodNs());
    if (self.comp_drag_sidebar_pending) self.drag_layout_pending = false;
    self.comp_drag_sidebar_pending = false;
    self.compDragEnd("sidebar");
    // The release (T4298): every grid the edge held takes its size now,
    // once - nothing if the last rest already gave it.
    if (self.sidebar_edge_dragging) {
        self.sidebar_edge_dragging = false;
        self.syncDragHolds(false);
        self.syncViewerDragFade();
    }
    self.reportDragCost("sidebar");
}

/// This window was just activated (T2336, Mac `PaneSidebarState.catchUp`
/// from `windowDidBecomeKey`): the sidebar is one sidebar for every window,
/// so take whatever another window changed meanwhile - a collapse or expand,
/// a hide or show, the panel's width (relaying the grid out once, gliding
/// as the change would have here), and the list's scope, search, folds and
/// scroll. The narrow-window rail stays this window's own: `paneSidebarMode`
/// still takes its width.
pub fn paneSidebarCatchUp(self: *Window) void {
    if (self.closing or self.is_quick_terminal) return;
    const want = PaneSidebar.remembered;
    const behind = sidebar_shared.flagsBehind(
        .{ .expanded = self.pane_sidebar_expanded, .hidden = self.pane_sidebar_hidden },
        .{ .expanded = want.expanded, .hidden = want.hidden },
    ) or self.pane_sidebar_width_dip != want.width_dip;
    if (behind) {
        const before = self.paneSidebarColumnPx();
        self.pane_sidebar_expanded = want.expanded;
        self.pane_sidebar_hidden = want.hidden;
        self.pane_sidebar_width_dip = want.width_dip;
        log.info("pane sidebar catch up window={d} expanded={} hidden={} width={d:.0}", .{ if (self.hwnd) |h| @intFromPtr(h) else 0, want.expanded, want.hidden, want.width_dip });
        self.noteColumnShift(before);
        self.layoutSplits();
        self.syncPaneSidebar();
        self.app.markLayoutDirty();
    }
    if (self.sidebar) |sb| sb.catchUp();
}

/// The sidebar's own order (T2302) as slices into `out`, borrowed from this
/// window. Empty until the first reorder.
pub fn paneSidebarOrder(self: *const Window, out: [][]const u8) []const []const u8 {
    const n = @min(self.pane_sidebar_order_len, out.len);
    for (0..n) |i| out[i] = &self.pane_sidebar_order[i];
    return out[0..n];
}

/// Replace the sidebar's order: a restore, or a reorder's result. Anything
/// that is not a pane id is dropped, and `ids` may borrow the current order.
pub fn setPaneSidebarOrder(self: *Window, ids: []const []const u8) void {
    var next: [sidebar_order.max_ids]pane_id.Buf = undefined;
    var n: usize = 0;
    for (ids) |id| {
        if (id.len != pane_id.len or n == next.len) continue;
        @memcpy(&next[n], id);
        n += 1;
    }
    if (n == self.pane_sidebar_order_len and std.mem.eql(
        u8,
        std.mem.sliceAsBytes(next[0..n]),
        std.mem.sliceAsBytes(self.pane_sidebar_order[0..n]),
    )) return;
    @memcpy(self.pane_sidebar_order[0..n], next[0..n]);
    self.pane_sidebar_order_len = n;
    if (self.sidebar) |sb| sb.refresh();
    self.app.markLayoutDirty();
}

/// The order as it persists: only panes some tab of this window still holds
/// (Mac: closed panes are never persisted). Null when that leaves nothing.
pub fn paneSidebarOrderLive(self: *Window, out: [][]const u8) ?[]const []const u8 {
    var n: usize = 0;
    for (0..self.pane_sidebar_order_len) |i| {
        const id: []const u8 = &self.pane_sidebar_order[i];
        const held = for (0..self.tab_count) |ti| {
            if (self.paneById(ti, id) != null) break true;
        } else false;
        if (!held or n == out.len) continue;
        out[n] = id;
        n += 1;
    }
    return if (n == 0) null else out[0..n];
}

pub fn paneSidebarLayoutChanged(self: *Window) void {
    PaneSidebar.userSetFlags(self.app.core_app.alloc, self.pane_sidebar_expanded, self.pane_sidebar_hidden);
    sidebarColumnChangedForParked(self);
    // Watched: a toggle, a hide or show, or an edge drag crossing the rail's
    // threshold (T2359).
    self.layoutSplitsLive();
    self.syncPaneSidebar();
    self.app.markLayoutDirty();
}

/// Single-window mode (T4535, Mac c3aa1981c7 `WorkspaceHost.sidebarColumn`
/// -> `parkedSizeDidChange`): the sidebar's column - expanded, hidden, width -
/// is every workspace's, so a change made in the one on show reaches the
/// PARKED ones the way a resize of the shared window does: once, when it has
/// been quiet for `workspace_host.resize_settle_ms`. Before this a parked
/// workspace took the column only when it was next shown, and every terminal
/// in it was resized by the switch itself.
pub const PARKED_SIDEBAR_TIMER_ID: usize = 0x5053; // 'PS'

pub fn sidebarColumnChangedForParked(self: *Window) void {
    if (self.app.workspaces.count() <= 1) return;
    const hwnd = self.hwnd orelse return;
    _ = w32.SetTimer(hwnd, PARKED_SIDEBAR_TIMER_ID, workspace_host.resize_settle_ms, null);
}

/// A parked workspace takes the shared sidebar's column before it is laid
/// out (T4535, Mac `prepareParkedContent` -> `paneSidebarState.catchUp()`),
/// so its terminals get the grid they will be shown with. Returns whether
/// anything changed. No glide and no sidebar sync: none of it is on show.
pub fn takeSharedColumnWhileParked(self: *Window) bool {
    if (self.hwnd != null or self.is_quick_terminal) return false;
    const want = PaneSidebar.remembered;
    const changed = self.pane_sidebar_expanded != want.expanded or
        self.pane_sidebar_hidden != want.hidden or
        self.pane_sidebar_width_dip != want.width_dip;
    self.pane_sidebar_expanded = want.expanded;
    self.pane_sidebar_hidden = want.hidden;
    self.pane_sidebar_width_dip = want.width_dip;
    return changed;
}

/// Whether `pane` is still a leaf of this window's ACTIVE tab. Pointer
/// comparison only: the sidebar can hold a pane pointer across a close, and
/// must ask before it uses one.
pub fn paneInActiveTab(self: *Window, pane: *PaneView) bool {
    if (self.tab_count == 0) return false;
    var it = self.tab_trees[self.active_tab].iterator();
    while (it.next()) |entry| if (entry.view == pane) return true;
    return false;
}

/// A click on a sidebar row: focus a grid pane, or restore a stashed one and
/// focus it (Mac's click on a stashed row restores it to its own slot).
pub fn paneSidebarActivate(self: *Window, pane: *PaneView) void {
    if (!self.paneInActiveTab(pane)) return;
    self.restorePane(pane, true);
    self.syncPaneSidebar();
}

/// A row's hover button: stash a grid pane, restore a stashed one. A refused
/// stash (the last pane on screen) beeps, as Mac's does.
pub fn paneSidebarToggleStash(self: *Window, pane: *PaneView) void {
    if (!self.paneInActiveTab(pane)) return;
    if (pane_stash.isStashed(pane)) {
        self.restorePane(pane, true);
    } else {
        self.stashPane(pane) catch {
            _ = w32.MessageBeep(0xFFFFFFFF);
            return;
        };
    }
    self.syncPaneSidebar();
}

/// Alt-click on a stashed row (T1845, Mac `exchangeStashedPane`): `pane`
/// takes the focused pane's slot, and the focused pane takes `pane`'s place
/// in the stash. With nothing to swap with - the focused pane is `pane`, or a
/// stashed one - it is an ordinary restore, as Mac's guard falls back to.
pub fn paneSidebarExchange(self: *Window, pane: *PaneView) void {
    if (!self.paneInActiveTab(pane)) return;
    const tab = self.active_tab;
    const focused = self.tab_active_pane[tab];
    // A focused pane tab has no slot of its own to trade (T4303): its place
    // is its group's, so the stashed pane is restored the ordinary way.
    if (!pane_stash.isStashed(pane) or focused == pane or pane_stash.isStashed(focused) or pane_tabs.inGroup(focused)) {
        return self.paneSidebarActivate(pane);
    }
    const new_tree = pane_stash.exchange(self.tab_trees[tab], self.app.core_app.alloc, pane, focused) catch |err| {
        log.err("pane sidebar swap failed: {}", .{err});
        return self.paneSidebarActivate(pane);
    };
    // Swap-then-release, as `swapSplit` (T1356).
    var old_tree = self.tab_trees[tab];
    self.tab_trees[tab] = new_tree;
    old_tree.deinit();
    self.tab_active_pane[tab] = pane;
    self.heroOnTreeChanged(tab);
    self.layoutSplits();
    // Focus moves to the pane swapped in, as Mac's `moveFocusTo` does.
    if (pane.hwnd()) |h| App.deferSetFocus(h); // T48
    self.app.markLayoutDirty();
    log.info("pane sidebar swapped stashed pane in tab={} visible={}", .{ tab, self.visibleLeafCount(tab) });
    self.syncPaneSidebar();
}

/// Every close of a pane from the sidebar (T2280, T2298; Mac 345be6b02
/// `closePaneFromSidebar`) - a row's x, in this window or another, and the
/// row menu's Close Pane: close `pane` with no confirmation - nothing running
/// is asked about, a remote pane is not offered Disconnect - and without
/// taking focus. Another window is never raised (a deferred focus forwards
/// only inside the foreground window, `App.performDeferredFocus`), and the
/// pane that has the caret keeps it unless it is the one closing. It is
/// undoable like any close: the pane is parked, and its session ends (CLOSE,
/// never detach) when the undo expires. A window's last pane takes its window
/// with it, unconfirmed and parked the same way. May free `pane` before
/// returning. It replaced trash mode's kill, which skipped the undo too.
pub fn paneSidebarCloseNow(self: *Window, pane: *PaneView) void {
    if (self.findTabIndex(pane) == null) return;
    log.info("pane sidebar close pane (x) own_window={}", .{w32.windowIsActive(self.hwnd)});
    self.closeSplitPane(pane);
}

/// A window or project header's x (T2298, Mac `closeWindowFromSidebar`):
/// close the tab `uuid` names - this whole window when it is the last -
/// with no confirmation and no focus taken. Its sessions end (CLOSE), parked
/// for undo first. The tab is found by identity: tabs reorder and close.
pub fn paneSidebarCloseTab(self: *Window, uuid: pane_id.Buf) void {
    const idx = for (0..self.tab_count) |t| {
        if (std.mem.eql(u8, &self.tab_uuid[t], &uuid)) break t;
    } else return;
    log.info("pane sidebar close tab={d} tabs={d}", .{ idx, self.tab_count });
    self.closeTabByIndex(idx);
}

/// The sidebar menu's Move to New Window (T1845): the header pop-out's verb
/// (T1538) for a row. A stashed pane arrives on screen in its new window.
pub fn paneSidebarPopOut(self: *Window, pane: *PaneView) void {
    if (!self.paneSidebarCanPopOut(pane)) return;
    log.info("pane sidebar move pane to new window", .{});
    self.popOutPane(pane);
}

/// Whether Move to New Window applies to `pane` (Mac `canPopOut`): only for
/// a pane in its window's active tab, and never a window's only pane.
pub fn paneSidebarCanPopOut(self: *Window, pane: *PaneView) bool {
    return self.paneInActiveTab(pane) and self.canPopOutPane();
}

/// Whether Stash Pane applies to `pane`: on screen, and not the last pane on
/// screen in its tab (Mac disables the item there).
pub fn paneSidebarCanStash(self: *Window, pane: *PaneView) bool {
    if (self.is_quick_terminal) return false;
    const tab = self.findTabIndex(pane) orelse return false;
    if (pane_stash.isStashed(pane)) return false;
    // A pane tab always has a member to take its place on show (T4303).
    if (pane_tabs.inGroup(pane)) return true;
    return self.visibleLeafCount(tab) > 1;
}

/// Returns the currently active pane, or null if there are no tabs.
pub fn getActivePane(self: *Window) ?*PaneView {
    if (self.tab_count == 0) return null;
    return self.tab_active_pane[self.active_tab];
}

/// Returns the currently active Surface, or null if there are no tabs or
/// the active pane is a viewer.
pub fn getActiveSurface(self: *Window) ?*Surface {
    const pane = self.getActivePane() orelse return null;
    return pane.surface();
}

/// Find the tab index containing a given pane.
/// Checks tab_active_pane first, then scans all trees.
pub fn findTabIndex(self: *Window, pane: *PaneView) ?usize {
    for (self.tab_active_pane[0..self.tab_count], 0..) |p, i| {
        if (p == pane) return i;
    }
    for (0..self.tab_count) |i| {
        var it = self.tab_trees[i].iterator();
        while (it.next()) |entry| {
            if (entry.view == pane) return i;
        }
    }
    return null;
}

/// Find the Node.Handle for a pane in a given tab's tree.
pub fn findHandle(self: *Window, tab_idx: usize, pane: *PaneView) ?SplitTree(PaneView).Node.Handle {
    var it = self.tab_trees[tab_idx].iterator();
    while (it.next()) |entry| {
        if (entry.view == pane) return entry.handle;
    }
    return null;
}
