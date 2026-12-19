const Window = @import("Window.zig");

const std = @import("std");
const App = @import("App.zig");
const PaneView = @import("PaneView.zig");
const SplitTree = @import("../../datastruct/split_tree.zig").SplitTree;
const pane_stash = @import("pane_stash.zig");
const pane_sidebar = @import("pane_sidebar.zig");
const w32 = @import("win32.zig");
const gutter_bar = @import("gutter_bar.zig");
const pane_stack_grid = @import("pane_stack_grid.zig");
const pane_stack_layout = @import("pane_stack_layout.zig");
const stack_drag = @import("stack_drag.zig");
const window_divider_drag = @import("window_divider_drag.zig");
const color_math = @import("color_math.zig");
const chrome_theme = @import("chrome_theme.zig");
const system_colors = @import("system_colors.zig");

const flushStackTrace = Window.flushStackTrace;
const log = Window.log;
const paneHasKeyboardFocus = Window.paneHasKeyboardFocus;
const winRect = Window.winRect;

pub const DividerHit = struct {
    handle: SplitTree(PaneView).Node.Handle,
    layout: SplitTree(PaneView).Split.Layout,
};

/// Hit-test the split dividers at (x, y) in window client coords. A divider
/// takes the mouse in its gutter and nowhere else (T2125, Mac 2811a3043): a
/// click just inside a pane's edge is the pane's. The gutter lies between the
/// panes, so no surface ever has to fall through for it.
pub fn hitTestDivider(self: *Window, x: i32, y: i32) ?DividerHit {
    if (self.tab_count == 0) return null;
    // Hero mode ignores the tree layout, so tree dividers don't exist on
    // screen (the hero/carousel divider drag lands in T59b).
    if (self.tab_hero_active[self.active_tab]) return null;
    const tree = self.tab_trees[self.active_tab];
    if (!pane_stash.isVisiblySplit(tree)) return null;
    if (tree.zoomed != null) return null;
    var grid = self.stackGrid() orelse return null;
    defer grid.deinit();
    const i = grid.dividerAt(x, y) orelse return null;
    const d = grid.result.dividers.items[i];
    if (d.node >= tree.nodes.len) return null;
    return switch (tree.nodes[d.node]) {
        .leaf => null,
        .split => |s| .{ .handle = @enumFromInt(d.node), .layout = s.layout },
    };
}

/// A grip on a stacked row under the pointer (T2124): an index into the
/// grid's `stack_handles`, and the axis its row runs along (the cursor's).
pub const GripHit = struct {
    index: usize,
    direction: pane_stack_layout.Direction,
};

/// A grip drag under way (T2124).
pub const GripDrag = struct {
    kind: pane_stack_layout.StackHandle.Kind,
    direction: pane_stack_layout.Direction,
    /// Where the press was along the row, in client pixels.
    start: i32,
    /// Where the pointer is now along the row, in client pixels: which grip
    /// the drag's accent bar sits on once the layout has replaced the one it
    /// began on (T2253, Mac `GutterBar.replacement`).
    at: i32,
};

/// Hit-test the stack grips at (x, y) in window client coords (T2124): the
/// grips between the cards of a stack on show, and at the edge where a run the
/// user narrowed meets its strips. Like a divider, a grip takes the mouse in
/// the gutter it sits in and nowhere else (T2125).
pub fn hitTestStackGrip(self: *Window, x: i32, y: i32) ?GripHit {
    if (self.tab_count == 0) return null;
    if (self.tab_hero_active[self.active_tab]) return null;
    if (self.tab_trees[self.active_tab].zoomed != null) return null;
    var grid = self.stackGrid() orelse return null;
    defer grid.deinit();
    const i = grid.stackHandleAt(x, y) orelse return null;
    return .{ .index = i, .direction = grid.result.stack_handles.items[i].direction };
}

/// Begin a gutter drag in `row` along `d` (T2124, T2263), on the gutter
/// before item `boundary`; `offset` measures the drag's positions from the
/// row's start. Notes the ratios the row's splits have now, which is where
/// they stay while part of the row is folded away.
pub fn beginRowDrag(self: *Window, row: pane_stack_layout.Row, d: pane_stack_layout.Direction, boundary: usize, offset: f64) void {
    self.endRowDrag();
    const gpa = self.app.core_app.alloc;
    var rd = stack_drag.RowDrag.begin(gpa, self.stackState(), row, boundary, offset) catch |err| {
        log.warn("row drag not started: {}", .{err});
        return;
    };
    rd.direction = d;
    if (self.rowRatios(d, row.items, null)) |ratios| {
        defer gpa.free(ratios);
        rd.noteRatios(ratios) catch {};
    }
    self.row_drag = rd;
}

/// The splits of the active tab's row of `items` along `d`, with the ratios
/// that give each item its share of `shares` (null: the ratios they have).
/// Null when the tree holds no such row. Caller frees.
pub fn rowRatios(self: *Window, d: pane_stack_layout.Direction, items: []const []const pane_stack_layout.Id, shares: ?[]const f64) ?[]pane_stack_layout.RowRatio {
    if (self.tab_count == 0) return null;
    const gpa = self.app.core_app.alloc;
    var built = pane_stack_grid.buildWith(gpa, self.tab_trees[self.active_tab], pane_stack_grid.viewId, .visible) catch return null;
    defer built.deinit(gpa);
    pane_stack_grid.applyShadow(&built, self.tab_trees[self.active_tab], &self.ratio_shadow);
    const root = built.root orelse return null;
    return pane_stack_layout.settingRow(gpa, built.nodes, root, d, items, shares) catch null;
}

/// Set split `node` of tab `tab`'s tree to `ratio`: the tree keeps it as an
/// f16, and the grid lays it out from the exact value (T2485 D19), so a pane
/// beyond a dragged gutter does not shake by a pixel with the f16's rounding.
/// `GHOZTTY_RATIO_SHADOW=off` keeps the f16 alone for an A/B.
pub fn setSplitRatio(self: *Window, tab: usize, node: anytype, ratio: anytype) void {
    const tree = &self.tab_trees[tab];
    const exact: f64 = @floatCast(ratio);
    tree.resizeInPlace(@enumFromInt(node), @floatCast(exact));
    if (!ratioShadowOff()) self.ratio_shadow.note(tree.nodes.ptr, @intCast(node), exact);
}

/// `GHOZTTY_RATIO_SHADOW=off` (T2485 D19 A/B): lay the tree out from its f16
/// ratios alone, the shape before the fix.
pub fn ratioShadowOff() bool {
    const S = struct {
        var v: ?bool = null;
    };
    if (S.v) |v| return v;
    const v = if (std.process.getEnvVarOwned(std.heap.page_allocator, "GHOZTTY_RATIO_SHADOW")) |s| blk: {
        defer std.heap.page_allocator.free(s);
        break :blk std.mem.eql(u8, s, "off");
    } else |_| false;
    S.v = v;
    return v;
}

/// After a step of a row drag, the tree's side of it (Mac `dragRow`): all of
/// the row on show, its splits sized by the step's shares; part of it folded
/// away, its splits as the drag found them (the collapse sizes the run).
pub fn applyRowDrag(self: *Window, step: stack_drag.Step) void {
    if (self.tab_count == 0) return;
    const rd = &(self.row_drag orelse return);
    const tree = &self.tab_trees[self.active_tab];
    const gpa = self.app.core_app.alloc;
    const fresh = if (step.all_shown) self.rowRatios(rd.direction, rd.row.items, rd.shares) else null;
    defer if (fresh) |f| gpa.free(f);
    for (fresh orelse rd.ratios) |r| {
        // A pane closed under the drag: the noted splits may be gone.
        if (r.node >= tree.nodes.len) continue;
        switch (tree.nodes[r.node]) {
            .split => self.setSplitRatio(self.active_tab, r.node, r.ratio),
            else => {},
        }
    }
}

/// One step of a row drag, the gutter at `position` (the gesture's own
/// measure). The pane sidebar's part comes first (T2277, Mac 075d787d1
/// `sidebarAwareRow`): in a row spanning the grid, a gutter pushed past the
/// panes it has tucked away tucks the expanded sidebar into its rail, and
/// dragged back in the same drag brings it out; tucked, the row measures the
/// room it gained. Null when the step failed (logged).
pub fn rowDragMoved(self: *Window, position: f64) ?stack_drag.Step {
    const rd = &(self.row_drag orelse return null);
    self.rowDragSidebar(rd, position);
    return rd.moved(self.stackState(), position) catch |err| {
        log.warn("row drag step failed: {}", .{err});
        return null;
    };
}

pub fn rowDragSidebar(self: *Window, rd: *stack_drag.RowDrag, position: f64) void {
    if (self.pane_sidebar_hidden or self.tab_count == 0) return;
    // Only a row spanning the grid has the sidebar as its first item.
    var n: usize = 0;
    for (rd.row.items) |item| n += item.len;
    if (n != self.visibleLeafCount(self.active_tab)) return;
    const give = pane_sidebar.dividerTuckGiveDip(self.pane_sidebar_width_dip) * self.scale;
    const hysteresis = pane_sidebar.divider_tuck_hysteresis_dip * self.scale;
    switch (rd.sidebarTuck(position, give, hysteresis, self.paneSidebarMode() == .expanded)) {
        .none => {},
        .tuck => {
            const before = self.paneSidebarColumnPx();
            self.setPaneSidebarExpanded(false, "divider drag");
            const gained = before - self.paneSidebarColumnPx();
            if (gained > 0) rd.tucked_sidebar = @floatFromInt(gained);
        },
        .untuck => {
            self.setPaneSidebarExpanded(true, "divider drag back");
            // Refused (the window too narrow for the panel): still the rail,
            // and the row still has its room.
            if (self.pane_sidebar_expanded) rd.tucked_sidebar = null;
        },
    }
}

pub fn endRowDrag(self: *Window) void {
    if (self.row_drag) |*rd| {
        if (self.pane_stacks) |*st| rd.deinit(st) else rd.* = undefined;
    }
    self.row_drag = null;
}

/// After a step of a row drag: a pane that folded away while it had the caret
/// gives it to the nearest pane still on show (Mac `splitDidRestack`), before
/// the layout runs - a focused pane is brought back on show by the layout.
pub fn rowDragStepped(self: *Window, step: stack_drag.Step) void {
    if (!step.restacked or self.tab_count == 0) return;
    const rd = &(self.row_drag orelse return);
    const tab = self.active_tab;
    const focused = self.tab_active_pane[tab];
    const id = rd.focusAfterRestack(self.stackState(), pane_stack_grid.viewId(focused)) orelse return;
    var it = self.tab_trees[tab].iterator();
    while (it.next()) |entry| {
        if (pane_stack_grid.viewId(entry.view) != id) continue;
        const had_keyboard = paneHasKeyboardFocus(focused);
        self.tab_active_pane[tab] = entry.view;
        if (had_keyboard) if (entry.view.hwnd()) |h| App.deferSetFocus(h); // T48
        log.info("row drag moved focus to the pane on show", .{});
        return;
    }
}

pub fn startGripDrag(self: *Window, hit: GripHit, x: i32, y: i32) void {
    var grid = self.stackGrid() orelse return;
    defer grid.deinit();
    if (hit.index >= grid.result.stack_handles.items.len) return;
    const h = grid.result.stack_handles.items[hit.index];
    self.beginRowDrag(h.row, h.direction, stack_drag.gripBoundary(h), h.frame.start(h.direction) + h.position - h.row.start);
    self.grip_drag = .{
        .kind = h.kind,
        .direction = h.direction,
        .start = if (h.direction == .horizontal) x else y,
        .at = if (h.direction == .horizontal) x else y,
    };
    // T4441: a grip drag (a blade's unfold) moves a growing terminal's window
    // a compose ahead of its picture, as a divider drag does (T4436), so the
    // bare strip shows the background floor rather than black.
    window_divider_drag.showPaneFloors(self, true);
    log.info("stack grip drag started kind={s}", .{@tagName(h.kind)});
    if (self.hwnd) |hwnd| _ = w32.SetCapture(hwnd);
}

/// A grip double-clicked (T2409, Mac `TerminalSplitOperation.evenRun`): between
/// two cards, the cards on show even out - the tree's ratios when all of the
/// row is on show, else the run's shares. A grip where the run meets its
/// strips has no double-click.
pub fn evenStackRun(self: *Window, hit: GripHit) void {
    var grid = self.stackGrid() orelse return;
    defer grid.deinit();
    if (hit.index >= grid.result.stack_handles.items.len) return;
    const h = grid.result.stack_handles.items[hit.index];
    const gpa = self.app.core_app.alloc;
    const done = (stack_drag.evenRun(gpa, self.stackState(), h) catch |err| {
        log.warn("stack run not evened: {}", .{err});
        return;
    }) orelse return;
    switch (done) {
        .run => {},
        .tree => |shares| {
            defer gpa.free(shares);
            const ratios = self.rowRatios(h.direction, h.row.items, shares) orelse return;
            defer gpa.free(ratios);
            const tree = &self.tab_trees[self.active_tab];
            for (ratios) |r| {
                if (r.node >= tree.nodes.len) continue;
                switch (tree.nodes[r.node]) {
                    .split => self.setSplitRatio(self.active_tab, r.node, r.ratio),
                    else => {},
                }
            }
        },
    }
    log.info("stack grip double-click evened the run ({s})", .{@tagName(done)});
    self.layoutSplits();
    self.app.markLayoutDirty();
}

pub fn updateGripDrag(self: *Window, x: i32, y: i32) void {
    const g = self.grip_drag orelse return;
    if (self.row_drag == null) return;
    const pos = if (g.direction == .horizontal) x else y;
    self.grip_drag.?.at = pos;
    const step = self.rowDragMoved(@floatFromInt(pos - g.start)) orelse return;
    self.applyRowDrag(step);
    self.rowDragStepped(step);
    self.noteDragMotion();
    self.layoutSplitsLive();
}

pub fn endGripDrag(self: *Window) void {
    if (self.grip_drag == null) return;
    self.grip_drag = null;
    self.endRowDrag();
    _ = w32.ReleaseCapture();
    // The hover the pointer let go over is decided BEFORE anything paints
    // (T4383): the first paint after the drag draws the desk once, so the
    // drag bar gives way to the hover bar in the same commit. Asked after it,
    // that paint drew the desk with neither bar (the drag gone, the hover
    // still the stale grip of the drag's start) and the hover bar landed a
    // compose later - one bar-less frame (night film t3973m f215).
    //
    // And before `stackDragEnded` too (T4442): a fold's glide that has
    // settled by the release is ENDED there, and that end paints - it
    // releases the sidebar column's commit hold and lays out a tree glide
    // that never landed - so priming only after it left the same empty frame
    // whenever the release found a settled glide (1.58.24 film f216), and
    // none when it found no glide or a live one (t4383a). Asked again after
    // it, because the glide's landing can move the gutter the pointer is on.
    self.primeGutterHover();
    self.stackDragEnded();
    self.primeGutterHover();
    self.layoutSplits();
    // The floors come down after the pass that settles every picture (T4441).
    window_divider_drag.showPaneFloors(self, false);
    // The bar goes out with the drag, and whichever gutter the pointer let
    // go over is asked again (T2253): Mac 5e4f30144's release-then-leave.
    // After the priming above this only repaints what still differs.
    self.recheckGutterHover();
    self.app.markLayoutDirty();
    // The ring's lines go out with the drag, as a divider drag's do
    // (`endDividerDrag`); a glide still settling flushes them when it lands
    // (T3973: a grip-drag unfold's passes never reached the log).
    if (self.stack_slide == null) flushStackTrace();
}

/// The divider of split `target` in `grid`, if it is one on screen.
pub fn gridDivider(grid: *const pane_stack_grid.Grid, target: SplitTree(PaneView).Node.Handle) ?usize {
    for (grid.result.dividers.items, 0..) |d, i| {
        if (d.node == target.idx()) return i;
    }
    return null;
}

/// The client-coordinate rect of ONE split's divider band in the active
/// tab, or null when the handle is not a visible split there.
pub fn dividerBandRect(self: *Window, target: SplitTree(PaneView).Node.Handle) ?w32.RECT {
    if (self.tab_count == 0) return null;
    if (self.tab_hero_active[self.active_tab]) return null;
    const tree = self.tab_trees[self.active_tab];
    if (!pane_stash.isVisiblySplit(tree)) return null;
    if (tree.zoomed != null) return null;
    var grid = self.stackGrid() orelse return null;
    defer grid.deinit();
    // A split the stash collapsed, or one inside a stack, has no band on
    // screen: null.
    const i = gridDivider(&grid, target) orelse return null;
    return winRect(grid.dividerGutter(i));
}

/// The client-coordinate rect a split NODE subdivides — its own layout
/// region, not the whole surface (T495). Same walk as `dividerBandRectNode`,
/// returning the region instead of the band. Null when the handle is not a
/// visible split in the active tab.
pub fn splitRegionRect(self: *Window, target: SplitTree(PaneView).Node.Handle) ?w32.RECT {
    if (self.tab_count == 0) return null;
    if (self.tab_hero_active[self.active_tab]) return null;
    const tree = self.tab_trees[self.active_tab];
    if (!pane_stash.isVisiblySplit(tree)) return null;
    if (tree.zoomed != null) return null;
    var grid = self.stackGrid() orelse return null;
    defer grid.deinit();
    const i = gridDivider(&grid, target) orelse return null;
    return winRect(grid.px(grid.result.dividers.items[i].node_frame));
}

/// Repaint ONE divider band through the normal paint cycle (T233).
///
/// InvalidateRect + UpdateWindow, deliberately NOT the `GetDC` + `paintDividers`
/// shortcut `layoutSplits` uses. **A chrome change that alters only COLOR goes
/// through `WM_PAINT`; `GetDC` is only for a region nothing will invalidate**
/// (T252). The shortcut exists for a band that MOVED — its old pixels are
/// already covered by a child and nothing would invalidate them — and it draws
/// straight to the window DC, outside the paint cycle, so the pixels it leaves
/// are not reproducible: they exist until the first `WM_PAINT` that covers that
/// region and then whatever `paintWindow` derives from state replaces them. For
/// a state change that IS derivable from state, invalidating is both shorter and
/// self-healing. Only the band rect is invalidated, so the panes never repaint
/// and there is no flicker.
///
/// The measured reason, re-measured for T252 (2026-08-11) because the reason
/// T233 recorded was wrong and would have mis-taught the next reader: a
/// `GetDC` paint IS visible to `PrintWindow(PW_RENDERFULLCONTENT)` — with
/// `paintWindow`'s divider pass compiled out, `split-divider.ps1` still captured
/// both the startup red band and a live re-color to cyan, against a control
/// build with neither painter where the band stayed red. What actually made
/// T233's HOVER invisible to the capture is that the hover state does not
/// survive: a posted `WM_MOUSEMOVE` sets it and the OS posts `WM_MOUSELEAVE`
/// within a frame, because `TrackMouseEvent` watches a real cursor that is not
/// there (`split-divider.ps1`'s own header says so, and its hover oracle is the
/// debug log for exactly that reason). So the rule above is about which paints
/// are REPRODUCIBLE, not about which pixels a capture can see.
pub fn refreshDividerBand(self: *Window, handle: ?SplitTree(PaneView).Node.Handle) void {
    const hwnd = self.hwnd orelse return;
    const h = handle orelse return;
    // With the accent bar's glow round it (T2253); the panes the glow
    // reaches over are children, which the window's DC never paints.
    var r = gutterBarReach(self.dividerBandRect(h) orelse return, self.scale);
    _ = w32.InvalidateRect(hwnd, &r, 0);
    _ = w32.UpdateWindow(hwnd);
}

/// `gutter` grown by how far a gutter bar's glow reaches past it (T2253).
pub fn gutterBarReach(gutter: w32.RECT, scale: f32) w32.RECT {
    const g = gutter_bar.glowReach(scale);
    return .{ .left = gutter.left - g, .top = gutter.top - g, .right = gutter.right + g, .bottom = gutter.bottom + g };
}

/// Repaint stack grip `index`'s gutter and its bar's glow (T2253).
pub fn refreshGripBand(self: *Window, index: ?usize) void {
    const hwnd = self.hwnd orelse return;
    const i = index orelse return;
    var grid = self.stackGrid() orelse return;
    defer grid.deinit();
    if (i >= grid.result.stack_handles.items.len) return;
    var r = gutterBarReach(winRect(grid.stackHandleGutter(i)), self.scale);
    _ = w32.InvalidateRect(hwnd, &r, 0);
    _ = w32.UpdateWindow(hwnd);
}

/// Set (or clear) the hovered stack grip (T2253), repainting on a change.
pub fn setGripHover(self: *Window, index: ?usize) void {
    if (self.hover_grip == index) return;
    const old = self.hover_grip;
    self.hover_grip = index;
    log.debug("grip hover={?d}", .{index});
    self.refreshGripBand(old);
    self.refreshGripBand(index);
}

/// Ask again which gutter the pointer is over, from where it actually is
/// (T2253; Mac 5e4f30144): a drag's end leaves the pointer on the gutter it
/// let go of, or off it - a drag pushed to a pane's minimum leaves the gutter
/// behind - and the bar must follow the pointer, not the drag. No readable
/// cursor (a background desktop) reads as "over nothing", the safe answer.
pub fn recheckGutterHover(self: *Window) void {
    var pt: w32.POINT = undefined;
    const hwnd = self.hwnd orelse return;
    if (w32.GetCursorPos_(&pt) == 0) {
        self.setDividerHover(null);
        self.setGripHover(null);
        self.setSidebarEdgeHover(false);
        return;
    }
    const over = w32.WindowFromPoint(pt) == hwnd;
    _ = w32.ScreenToClient(hwnd, &pt);
    self.setSidebarEdgeHover(over and self.onSidebarEdge(pt.x, pt.y));
    const h = self.gutterHoverAt(pt.x, pt.y);
    self.setDividerHover(h.split);
    self.setGripHover(h.grip);
}

/// The divider or grip under client point (`x`, `y`), the divider first, as
/// `recheckGutterHover` lights them.
pub fn gutterHoverAt(self: *Window, x: i32, y: i32) struct { split: ?SplitTree(PaneView).Node.Handle, grip: ?usize } {
    const div = self.hitTestDivider(x, y);
    return .{
        .split = if (div) |hit| hit.handle else null,
        .grip = if (div == null) if (self.hitTestStackGrip(x, y)) |g| g.index else null else null,
    };
}

/// Set the divider and grip hover from where the pointer is, WITHOUT
/// repainting (T4383): for a caller about to lay out and paint the whole
/// desk anyway, so the hover bar goes out in that one paint rather than in a
/// band refresh a compose after it. The sidebar edge is left to
/// `recheckGutterHover`: its bar is outside the grid's desk. No readable
/// cursor leaves the state alone, for `recheckGutterHover` to clear.
pub fn primeGutterHover(self: *Window) void {
    var pt: w32.POINT = undefined;
    const hwnd = self.hwnd orelse return;
    if (w32.GetCursorPos_(&pt) == 0) return;
    _ = w32.ScreenToClient(hwnd, &pt);
    const h = self.gutterHoverAt(pt.x, pt.y);
    self.hover_split = h.split;
    if (self.hover_grip != h.grip) log.debug("grip hover={?d}", .{h.grip});
    self.hover_grip = h.grip;
}

/// The gutter beside the pane sidebar that resizes it, in client pixels
/// (T2265; Mac a81db68f9 `PaneSidebarState.pinnedEdgeGrip`, and the rail's
/// since T2299, Mac 543489bca `edgeGrip`): elevated, all of the grid's margin
/// between the sidebar's card and the panes, as every resizer lives in a
/// gutter. Null when the sidebar is hidden, or in the flat style, whose grip
/// is the card's own margin inside the column (`pane_sidebar.edgeBand`).
pub fn sidebarEdgeGutter(self: *const Window) ?w32.RECT {
    if (self.sidebar == null) return null;
    if (self.paneSidebarMode() == .hidden) return null;
    if (!pane_sidebar.pinnedGripInGutter(self.paneStyle() == .elevated)) return null;
    const surface = self.surfaceRect();
    const grid = self.gridRect();
    if (grid.left <= surface.left or surface.bottom <= surface.top) return null;
    // Mid-glide it is the gutter as DRAWN (T2406, Mac 7e2d0a9da
    // `SidePanelResizeHandle.gutterInWindow`): the card and the grid's edge
    // both lag their places by the same amount, so the gutter between them
    // does too.
    const lag = self.paneSidebarFollowLag() orelse 0;
    return .{ .left = surface.left + lag, .top = surface.top, .right = grid.left + lag, .bottom = surface.bottom };
}

pub fn onSidebarEdge(self: *const Window, x: i32, y: i32) bool {
    const r = self.sidebarEdgeGutter() orelse return false;
    return x >= r.left and x < r.right and y >= r.top and y < r.bottom;
}

pub fn sidebarEdgeDragging(self: *const Window) bool {
    const sb = self.sidebar orelse return false;
    return sb.gutterDragging();
}

/// Set (or clear) the hover on the gutter beside the pinned sidebar (T2265),
/// repainting its bar on a change.
pub fn setSidebarEdgeHover(self: *Window, on: bool) void {
    if (self.hover_sidebar_edge == on) return;
    self.hover_sidebar_edge = on;
    log.debug("sidebar edge hover={}", .{on});
    self.refreshSidebarEdge();
}

/// Repaint the gutter beside the pinned sidebar and its bar's glow (T2265).
pub fn refreshSidebarEdge(self: *Window) void {
    const hwnd = self.hwnd orelse return;
    // Where the bar was last drawn too: mid-glide the gutter moves (T2406).
    if (self.sidebar_edge_shown) |old| {
        var o = old;
        _ = w32.InvalidateRect(hwnd, &o, 0);
    }
    var r = gutterBarReach(self.sidebarEdgeGutter() orelse {
        self.sidebar_edge_shown = null;
        return;
    }, self.scale);
    self.sidebar_edge_shown = r;
    _ = w32.InvalidateRect(hwnd, &r, 0);
    _ = w32.UpdateWindow(hwnd);
}

/// A drag of the gutter beside the pinned sidebar ended (T2265): the panel
/// settles its width, the bar goes out, and the gutter the pointer let go
/// over is asked again (Mac 5e4f30144's release-then-leave). The drag is
/// cleared before the capture is released, so the WM_CAPTURECHANGED that
/// re-enters here is a no-op.
pub fn endSidebarEdgeDrag(self: *Window) void {
    const sb = self.sidebar orelse return;
    if (!sb.gutterDragging()) return;
    sb.gutterDragEnd();
    _ = w32.ReleaseCapture();
    self.recheckGutterHover();
    self.refreshSidebarEdge();
}

/// A gutter's accent bar to paint, in client pixels (T2253).
pub const GutterPaint = struct {
    core: w32.RECT,
    strength: gutter_bar.Strength,
    color: color_math.Rgb,
};

/// The one gutter bar on show in the active tab, if any (T2253; Mac
/// `GutterBar`): the dragged gutter's at full strength, else the hovered
/// one's at half. A grip drag's bar sits on the grip of its kind nearest the
/// pointer, since the layout replaces the grip the drag began on as panes
/// fold and come out (Mac `GutterBar.replacement`).
pub fn litGutterBar(self: *Window, grid_opt: ?*const pane_stack_grid.Grid) ?GutterPaint {
    const hovered: ?gutter_bar.Gutter = if (self.hover_split) |h|
        .{ .divider = @intCast(h.idx()) }
    else if (self.hover_grip) |g|
        .{ .grip = g }
    else if (self.hover_sidebar_edge) .sidebar_edge else null;
    const dragged: ?gutter_bar.Gutter = if (self.dragging_split)
        .{ .divider = @intCast(self.drag_split_handle.idx()) }
    else if (self.grip_drag) |g| blk: {
        const grid = grid_opt orelse break :blk null;
        break :blk if (nearestGrip(grid, g.direction, std.meta.activeTag(g.kind), g.at)) |b| .{ .grip = b } else null;
    } else if (self.sidebarEdgeDragging()) .sidebar_edge else null;
    const l = gutter_bar.lit(hovered, dragged) orelse {
        self.logGutterBar(null, .{ .r = 0, .g = 0, .b = 0 });
        return null;
    };
    const found: struct { gutter: w32.RECT, dir: pane_stack_layout.Direction } = switch (l.gutter) {
        .divider => |node| blk: {
            const grid = grid_opt orelse return null;
            for (grid.result.dividers.items, 0..) |d, i| {
                if (d.node == node) break :blk .{ .gutter = winRect(grid.dividerGutter(i)), .dir = d.direction };
            }
            // A divider drag that folded its row into one stack (T2263) is
            // dragging the grip that took the divider's place: the bar stays
            // on it, the nearest the hand along the drag (T2270; Mac
            // `GutterBar.replacement`). Before this the bar went out for the
            // whole fold.
            if (!self.dragging_split or self.row_drag == null) return null;
            const dir: pane_stack_layout.Direction = switch (self.drag_split_layout) {
                .horizontal => .horizontal,
                .vertical => .vertical,
            };
            const i = nearestGrip(grid, dir, null, self.drag_split_at) orelse return null;
            break :blk .{ .gutter = winRect(grid.stackHandleGutter(i)), .dir = dir };
        },
        .grip => |i| blk: {
            const grid = grid_opt orelse return null;
            if (i >= grid.result.stack_handles.items.len) return null;
            break :blk .{ .gutter = winRect(grid.stackHandleGutter(i)), .dir = grid.result.stack_handles.items[i].direction };
        },
        .sidebar_edge => .{ .gutter = self.sidebarEdgeGutter() orelse return null, .dir = .horizontal },
    };
    // The drag's bar stays over the gutter as it is drawn (T2270; Mac
    // `GutterBar.place` + `PaneStageView.shownGutter`): mid-glide the cards
    // beside it are still on their way to where the layout puts them, and
    // every glide frame lays out again, which repaints the bar here.
    const shown: w32.RECT = blk: {
        if (l.strength != .drag) break :blk found.gutter;
        const s = if (self.stack_slide) |*sl| sl else break :blk found.gutter;
        const g = found.gutter;
        const tol: i32 = @intFromFloat(@round(1.5 * self.scale));
        const at = s.shownGutter(
            .{ .left = g.left, .top = g.top, .right = g.right, .bottom = g.bottom },
            found.dir == .horizontal,
            @max(tol, 1),
        ) orelse break :blk g;
        break :blk winRect(at);
    };
    self.logGutterBarAt(found.gutter, shown);
    const core = gutter_bar.barIn(.{
        .left = shown.left,
        .top = shown.top,
        .right = shown.right,
        .bottom = shown.bottom,
    }, switch (found.dir) {
        .horizontal => .across_x,
        .vertical => .across_y,
    }, self.scale);
    // Mac paints `controlAccentColor` as-is; here it is held to the design
    // system's 3:1 floor against the panes' background, as every other
    // accent the window draws is (`chrome_theme.accentOn`), so a dark accent
    // on a dark terminal still shows its gutter.
    const bg = self.app.config.background;
    const color = chrome_theme.accentOn(.{ .r = bg.r, .g = bg.g, .b = bg.b }, system_colors.accentCached());
    self.logGutterBar(l, color);
    return .{
        .core = .{ .left = core.left, .top = core.top, .right = core.right, .bottom = core.bottom },
        .strength = l.strength,
        .color = color,
    };
}

/// Debug-build oracle for `split-divider.ps1`: which gutter bar a paint
/// showed, and in what colour, logged when it changes.
pub fn logGutterBar(self: *Window, l: ?gutter_bar.Lit, color: color_math.Rgb) void {
    const same = if (self.gutter_bar_logged) |old|
        (if (l) |new| old.gutter.eql(new.gutter) and old.strength == new.strength else false)
    else
        l == null;
    if (same) return;
    self.gutter_bar_logged = l;
    if (l) |v| {
        log.debug("gutter bar {s} {s} rgb={d},{d},{d}", .{ @tagName(v.gutter), @tagName(v.strength), color.r, color.g, color.b });
    } else log.debug("gutter bar none", .{});
}

/// The stack grip running `direction` whose gutter's middle is nearest `at`
/// along the row, of kind `kind` when one is named (T2253, T2270; Mac
/// `GutterBar.replacement`): where a drag's bar sits once the layout has
/// replaced the gutter the drag began on.
pub fn nearestGrip(
    grid: *const pane_stack_grid.Grid,
    direction: pane_stack_layout.Direction,
    kind: ?std.meta.Tag(pane_stack_layout.StackHandle.Kind),
    at: i32,
) ?usize {
    var best: ?usize = null;
    var best_d: i32 = std.math.maxInt(i32);
    for (grid.result.stack_handles.items, 0..) |sh, i| {
        if (sh.direction != direction) continue;
        if (kind) |k| if (std.meta.activeTag(sh.kind) != k) continue;
        const r = grid.stackHandleGutter(i);
        const mid = if (direction == .horizontal) @divFloor(r.left + r.right, 2) else @divFloor(r.top + r.bottom, 2);
        const d: i32 = @intCast(@abs(mid - at));
        if (d < best_d) {
            best_d = d;
            best = i;
        }
    }
    return best;
}

/// Debug-build oracle for `stack-fold-slide.ps1` (T2270): a dragged gutter's
/// bar drawn away from its laid-out gutter because the cards beside it are
/// still gliding, logged when that place changes.
pub fn logGutterBarAt(self: *Window, laid: w32.RECT, shown: w32.RECT) void {
    if (std.meta.eql(laid, shown)) {
        self.gutter_bar_at_logged = null;
        return;
    }
    if (self.gutter_bar_at_logged) |old| if (std.meta.eql(old, shown)) return;
    self.gutter_bar_at_logged = shown;
    log.debug("gutter bar gliding at {d},{d} laid out at {d},{d}", .{ shown.left, shown.top, laid.left, laid.top });
}

/// Repaint EVERY divider band of the active tab through the paint cycle
/// (T252) — `refreshDividerBand` for the whole tree, one `UpdateWindow` at the
/// end. The config reload's re-color is the caller: `split-divider-color`
/// changed, no band moved.
///
/// Band by band rather than one invalidation of the surface rect: the gaps are
/// the only thing `paintWindow` draws down there, and a rect spanning the panes
/// would hand every pane child an erase-background it does not need.
pub fn refreshAllDividerBands(self: *Window) void {
    const hwnd = self.hwnd orelse return;
    if (self.tab_count == 0) return;
    if (self.tab_hero_active[self.active_tab]) return;
    const tree = self.tab_trees[self.active_tab];
    if (!pane_stash.isVisiblySplit(tree)) return;
    if (tree.zoomed != null) return;

    var bands: usize = 0;
    for (tree.nodes, 0..) |node, i| {
        switch (node) {
            .leaf => continue,
            .split => {},
        }
        const handle: SplitTree(PaneView).Node.Handle = @enumFromInt(
            @as(SplitTree(PaneView).Node.Handle.Backing, @intCast(i)),
        );
        var r = self.dividerBandRect(handle) orelse continue;
        _ = w32.InvalidateRect(hwnd, &r, 0);
        bands += 1;
    }
    // Debug-build oracle for split-divider.ps1: the pixel probe proves the new
    // color reached the capture, and this proves THIS code is what asked for
    // it. Without it the re-color assertion passes on a build with the repaint
    // deleted - not because anything else in the reload path invalidates the
    // client area (T765 measured every step of `onConfigChange`; none of them
    // dirty a pixel), but because the probe itself is a `PrintWindow`, which
    // repaints the whole client from current state before it photographs it.
    // See `logReloadUpdateRegion`.
    log.debug("divider bands invalidated count={d}", .{bands});
    if (bands > 0) _ = w32.UpdateWindow(hwnd);
}

const testing = std.testing;

test "T3483: a gutter bar's reach is its gutter grown by the glow on every side" {
    const g = gutter_bar.glowReach(1.5);
    try testing.expect(g > 0);
    const r = gutterBarReach(.{ .left = 100, .top = 40, .right = 106, .bottom = 300 }, 1.5);
    try testing.expectEqual(@as(i32, 100 - g), r.left);
    try testing.expectEqual(@as(i32, 40 - g), r.top);
    try testing.expectEqual(@as(i32, 106 + g), r.right);
    try testing.expectEqual(@as(i32, 300 + g), r.bottom);
}
