//! Window drop targets plane (T3470, a T1777 plane of Window.zig).
//!
//! Where a dragged pane can land: the drop geometry and slot collection the
//! pure resolver reads (dropWindowRef, dropMetrics, collectSlots), the grab
//! handle's probe and targets, sidebar and strip drag arming, the other
//! windows a drag resolves against and the drop candidate built for each,
//! the header and strip drop regions, and the new-window frame a drop past
//! every window opens. Moved verbatim out of Window.zig; Window.zig aliases
//! every declaration back under its Split modules banner, so each
//! `self.f(x)` call site is unchanged.
const Window = @import("Window.zig");

const App = @import("App.zig");
const PaneView = @import("PaneView.zig");
const SplitTree = @import("../../datastruct/split_tree.zig").SplitTree;
const pane_stash = @import("pane_stash.zig");
const pane_tabs = @import("pane_tabs.zig");
const sidebar_order = @import("pane_sidebar_order.zig");
const PaneSidebar = @import("PaneSidebar.zig");
const PaneGrabHandle = @import("PaneGrabHandle.zig");
const pane_grab_handle = @import("pane_grab_handle.zig");
const terminal = @import("../../terminal/main.zig");
const w32 = @import("win32.zig");
const pane_stack_grid = @import("pane_stack_grid.zig");
const StripFace = @import("StripFace.zig").StripFace;
const header_drop_slot = @import("header_drop_slot.zig");
const pane_drop = @import("pane_drop.zig");
const pane_gap = @import("pane_gap.zig");
const pane_layout = @import("pane_layout.zig");
const pane_relocate = @import("pane_relocate.zig");
const drop_highlight = @import("drop_highlight.zig");
const color_math = @import("color_math.zig");
const pane_id = @import("../ipc/pane_id.zig");

const HeaderTabs = Window.HeaderTabs;
const MAX_DRAG_NODES = Window.MAX_DRAG_NODES;
const RearrangeDrag = Window.RearrangeDrag;
const log = Window.log;
const winRect = Window.winRect;

/// How many OTHER windows one drag resolves against, and how much of each is
/// described to the resolver.
///
/// Bounded because the candidate geometry is built on the stack on every
/// `WM_MOUSEMOVE` and an unbounded walk of `app.windows` there would put tens
/// of kilobytes on it per move. The caps are generous against what a person
/// actually has open; a window past them is simply not a drop target, which is
/// the failure mode that costs nothing (the drag still works, that window just
/// is not a destination) rather than one that loses a pane.
pub const MAX_DROP_WINDOWS: usize = 6;
pub const MAX_DROP_PANES: usize = 48;
pub const MAX_DROP_TABS: usize = 24;

/// One leaf and the slot it occupies, in window CLIENT coordinates.
pub const PaneSlot = struct {
    view: *PaneView,
    rect: w32.RECT,
};

/// This window's identity for the pure drop resolver, which must not hold an
/// `HWND` of its own.
pub fn dropWindowRef(self: *const Window) pane_drop.WindowRef {
    return @intFromPtr(self.hwnd orelse return 0);
}

pub fn dropMetrics(self: *const Window) pane_drop.Metrics {
    return pane_drop.Metrics.forScale(self.scale);
}

/// The window's client origin in screen coordinates, for lifting client rects
/// into the space the resolver works in.
pub fn clientOrigin(self: *const Window) w32.POINT {
    var pt: w32.POINT = .{ .x = 0, .y = 0 };
    if (self.hwnd) |h| _ = w32.ClientToScreen(h, &pt);
    return pt;
}

pub fn toDropRect(r: w32.RECT, origin: w32.POINT) pane_drop.Rect {
    return .{
        .left = r.left + origin.x,
        .top = r.top + origin.y,
        .right = r.right + origin.x,
        .bottom = r.bottom + origin.y,
    };
}

/// Every leaf of the active tab with the slot it fills, in client coordinates.
///
/// The same geometry walk `hitTestRearrangeNode` does, and for the same reason
/// it cannot just read the child HWNDs' rects: a pane's window is INSET by the
/// rearrange header and by any sticky banner, and a drop target is the whole
/// slot, header included. Returns the number written.
pub fn collectPaneSlots(self: *Window, out: []PaneSlot) usize {
    return self.collectSlots(out, false);
}

/// `collectPaneSlots` plus every tucked card's STRIP, for the drop resolver
/// alone (T2142, Mac `PaneDragSession.candidate`): a tucked pane shows only its
/// strip, and that is what a drop can land on - a pane dropped on the middle
/// of it swaps in for it and stays folded there. Strips come after the panes on
/// show, and never overlap them. Everything else that walks the slots (the
/// grab handle, the headers) is about panes on show and keeps skipping them.
pub fn collectDropSlots(self: *Window, out: []PaneSlot) usize {
    return self.collectSlots(out, true);
}

pub fn collectSlots(self: *Window, out: []PaneSlot, strips: bool) usize {
    if (self.tab_count == 0) return 0;
    if (self.tab_hero_active[self.active_tab]) return 0;
    const tree = self.tab_trees[self.active_tab];
    const rect = self.gridRect();
    if (tree.zoomed) |zoomed_handle| {
        var it = tree.iterator();
        while (it.next()) |entry| {
            if (entry.handle != zoomed_handle) continue;
            if (out.len == 0) return 0;
            out[0] = .{ .view = entry.view, .rect = rect };
            return 1;
        }
        return 0;
    }
    var grid = self.stackGrid() orelse return 0;
    defer grid.deinit();
    // Tree order, and only the panes on show: a tucked card is its strip
    // (T2109), not a slot.
    var n: usize = 0;
    var it = tree.iterator();
    while (it.next()) |entry| {
        if (n >= out.len) break;
        if (pane_stash.isHidden(entry.view)) continue;
        const id = pane_stack_grid.viewId(entry.view);
        const p = grid.placement(id) orelse continue;
        // A sliding card's desk card goes with it (T2102), at the size it
        // slides to (T2187): its pane may be held bigger, cut to the card.
        // A tucked card is a card only while it narrows into its strip
        // (T2287); once there it is the strip.
        const sliding = self.stackSlideCardRect(id);
        if (p.is_tucked and sliding == null) continue;
        out[n] = .{ .view = entry.view, .rect = winRect(sliding orelse p.rect) };
        n += 1;
    }
    if (!strips) return n;
    var tucked = tree.iterator();
    while (tucked.next()) |entry| {
        if (n >= out.len) break;
        if (pane_stash.isHidden(entry.view)) continue;
        const id = pane_stack_grid.viewId(entry.view);
        const p = grid.placement(id) orelse continue;
        if (!p.is_tucked) continue;
        // Still a card on its way into the strip (T2287), listed above.
        if (self.stackSlideRect(id) != null) continue;
        const tab = p.tab orelse continue;
        out[n] = .{ .view = entry.view, .rect = winRect(tab) };
        n += 1;
    }
    return n;
}

pub fn paneById(self: *Window, tab: usize, id: []const u8) ?*PaneView {
    var it = self.tab_trees[tab].iterator();
    while (it.next()) |entry| {
        if (pane_id.eql(entry.view.paneId(), id)) return entry.view;
    }
    return null;
}

/// A resolved target as the drag will hold it, with the pane id COPIED out of
/// the caller's (temporary) candidate array.
///
/// Which window it lands in is the caller's to record — it resolved the target
/// against a candidate set and therefore already knows. Null for a new-tab or
/// stash drop the destination refuses (`honoured`), and for the new-WINDOW
/// drop, which carries a frame the caller measures rather than a pane id.
pub fn ownedDrop(
    target: pane_drop.Target,
    honoured: bool,
) ?RearrangeDrag.Drop {
    return switch (target) {
        .split => |sp| .{ .split = .{ .pane = copyPaneId(sp.pane) orelse return null, .side = sp.side } },
        .swap => |sp| .{ .swap = .{ .pane = copyPaneId(sp.pane) orelse return null } },
        .top_level => |sp| .{ .top_level = .{ .side = sp.side } },
        .new_tab => |sp| if (honoured) .{ .new_tab = .{ .index = sp.index } } else null,
        .tab => |sp| .{ .tab = .{ .anchor = copyPaneId(sp.anchor) orelse return null, .index = sp.index } },
        .new_window => null,
        .stash => |sp| if (honoured) .{ .stash = .{ .index = sp.index } } else null,
        .sidebar_order => |sp| .{ .sidebar_order = .{ .index = sp.index } },
        .join_window => |sp| if (honoured) .{ .join_window = .{ .tab = sp.tab, .host = sp.host } } else null,
        // A strip's own targets (T2128): only `pane_drop.resolveBlade` makes
        // them, for a drag started on a strip (T2120).
        .reorder => |sp| blk: {
            if (sp.beside.len == 0 or sp.beside.len > RearrangeDrag.MAX_BESIDE) break :blk null;
            var beside: [RearrangeDrag.MAX_BESIDE]pane_id.Buf = undefined;
            for (sp.beside, 0..) |id, i| beside[i] = copyPaneId(id) orelse break :blk null;
            break :blk .{ .reorder = .{ .beside = beside, .n = sp.beside.len, .side = sp.side } };
        },
        .tile => |frame| .{ .tile = frame },
        // A divider (T2704). A side bigger than the cap is not a target, the
        // same failure-that-costs-nothing as a strip's oversized column.
        .insert => |sp| blk: {
            if (sp.before.len == 0 or sp.before.len > RearrangeDrag.MAX_BESIDE) break :blk null;
            if (sp.after.len == 0 or sp.after.len > RearrangeDrag.MAX_BESIDE) break :blk null;
            var before: [RearrangeDrag.MAX_BESIDE]pane_id.Buf = undefined;
            var after: [RearrangeDrag.MAX_BESIDE]pane_id.Buf = undefined;
            for (sp.before, 0..) |id, i| before[i] = copyPaneId(id) orelse break :blk null;
            for (sp.after, 0..) |id, i| after[i] = copyPaneId(id) orelse break :blk null;
            break :blk .{ .insert = .{
                .before = before,
                .nb = sp.before.len,
                .after = after,
                .na = sp.after.len,
                .layout = sp.layout,
            } };
        },
    };
}

pub fn copyPaneId(id: []const u8) ?pane_id.Buf {
    if (id.len != pane_id.len) return null;
    var buf: pane_id.Buf = undefined;
    @memcpy(&buf, id);
    return buf;
}

pub fn dropDirection(side: pane_drop.Side) SplitTree(PaneView).Split.Direction {
    return switch (side) {
        .left => .left,
        .right => .right,
        .up => .up,
        .down => .down,
    };
}

/// Start a pane drag from a pane sidebar row (T1844, Mac's rows are drag
/// sources on the same machinery). The sidebar has already seen the press
/// travel past the threshold, so the drag starts live at `cur`. Both points
/// are in screen coordinates; the row names its pane explicitly because a
/// stashed pane has no slot to find it through.
pub fn beginSidebarDrag(self: *Window, pane: *PaneView, press: w32.POINT, cur: w32.POINT) void {
    if (self.rearrange_drag != null) return;
    if (!self.paneInActiveTab(pane)) return;
    const hwnd = self.hwnd orelse return;
    var p = press;
    _ = w32.ScreenToClient(hwnd, &p);
    var c = cur;
    _ = w32.ScreenToClient(hwnd, &c);
    self.beginRearrangeDrag(pane, p.x, p.y);
    if (self.rearrange_drag) |*d| d.list = true;
    self.updateRearrangeDrag(c.x, c.y);
}

/// Start a pane drag from ANOTHER window's sidebar (T1879, Mac: a foreign
/// row in the all-windows list is a drag source that is not a list drag -
/// `followsPointer: !isForeign`, so it shows the preview). The pane is this
/// window's, in tab `tab` (the outline lists every tab of every window), so
/// the drag is this window's: the same resolver and every window a candidate,
/// which is how a release over the sidebar's own grid brings the pane there
/// and one over a window group sends it into that window. Both points are in
/// screen coordinates; the press has already travelled past the threshold.
pub fn beginForeignSidebarDrag(self: *Window, pane: *PaneView, tab: usize, press: w32.POINT, cur: w32.POINT) bool {
    if (self.closing or self.rearrange_drag != null) return false;
    if (tab >= self.tab_count) return false;
    // Re-found, not trusted from the sidebar's last refresh.
    const found = blk: {
        var it = self.tab_trees[tab].iterator();
        while (it.next()) |entry| if (entry.view == pane) break :blk true;
        break :blk false;
    };
    if (!found) return false;
    const hwnd = self.hwnd orelse return false;
    var p = press;
    _ = w32.ScreenToClient(hwnd, &p);
    var c = cur;
    _ = w32.ScreenToClient(hwnd, &c);
    self.beginRearrangeDrag(pane, p.x, p.y);
    if (self.rearrange_drag) |*d| d.source_tab = tab;
    self.updateRearrangeDrag(c.x, c.y);
    return true;
}

/// Escape during a live pane drag (T1844): cancel it. False when there is no
/// live drag, so the key goes where it was going - and in rearrange mode,
/// whose own Escape already cancels the drag by leaving the mode (T1531);
/// swallowing it there would leave the mode on behind a cancelled drag.
pub fn cancelPaneDrag(self: *Window) bool {
    if (self.rearrange_mode) return false;
    const d = self.rearrange_drag orelse return false;
    if (!d.active) return false;
    self.endRearrangeDrag(false);
    return true;
}

/// The pointer moved to `pt` (screen) over one of this window's HWNDs: the
/// grab handle looks at it (T1830). Routed from the run loop, so it sees moves
/// over the terminal, the banner, a viewer's bars and the window's own chrome
/// without any of those windows knowing the handle exists.
pub fn noteGrabPointer(self: *Window, pt: w32.POINT) void {
    if (self.closing or self.is_quick_terminal) return;
    const hwnd = self.hwnd orelse return;
    if (self.grab_handle == null) {
        self.grab_handle = PaneGrabHandle.PaneGrabHandle.create(
            self.app.core_app.alloc,
            self,
            hwnd,
            self.app.hinstance,
        ) catch |err| {
            log.warn("grab handle create failed err={}", .{err});
            return;
        };
    }
    self.grab_handle.?.poke(pt);
}

/// What the pointer at `pt` (screen) means for the grab handle (T1830).
/// `handle_hwnd` is the handle itself, which is over this window by
/// definition.
pub fn grabHandleProbe(self: *Window, pt: w32.POINT, handle_hwnd: w32.HWND) PaneGrabHandle.Probe {
    const hwnd = self.hwnd orelse return .{};
    if (self.closing or self.tab_count == 0) return .{};
    if (!self.pointerOverOwnContent(pt, hwnd, handle_hwnd)) return .{};

    var probe: PaneGrabHandle.Probe = .{
        .over_window = true,
        .suppressed = pane_grab_handle.suppressed(
            // Any header stands the handle down: the band IS the drag
            // handle (T4273, Mac `SurfaceGrabHandle` under the pane header).
            self.headerStyle() != null,
            self.tab_hero_active[self.active_tab],
            self.is_fullscreen,
            self.visibleLeafCount(self.active_tab),
        ) or
            // Another drag is in flight (a rearrange header, a sidebar row):
            // a handle lighting up under it would be a second grip on the
            // gesture already in hand. A drag FROM the handle is answered by
            // the handle itself, which holds its pane through `grabDragging`.
            self.rearrange_drag != null or
            // A modal dialog has the window disabled.
            w32.IsWindowEnabled(hwnd) == 0,
    };

    var c = pt;
    _ = w32.ScreenToClient(hwnd, &c);
    var slots: [MAX_DRAG_NODES]PaneSlot = undefined;
    const n = self.collectPaneSlots(&slots);
    for (slots[0..n]) |s| {
        const inner = self.cardInner(s.rect);
        if (c.x < inner.left or c.x >= inner.right or c.y < inner.top or c.y >= inner.bottom) continue;
        const t = self.grabTargetFor(s.view, inner);
        const b = pane_grab_handle.band(.{
            .left = inner.left,
            .top = inner.top,
            .right = inner.right,
            .bottom = inner.bottom,
        }, pane_grab_handle.Metrics.forScale(self.scale));
        probe.hit = t;
        probe.in_band = b.contains(c.x, c.y);
        probe.over_viewer = s.view.kind == .viewer;
        break;
    }
    return probe;
}

/// The handle's target for `view`, wherever the pointer is - the pane a held
/// handle stays on through a drag. Null once the pane has left the grid.
pub fn grabHandleTarget(self: *Window, view: *PaneView) ?PaneGrabHandle.Target {
    if (self.closing or self.tab_count == 0) return null;
    var slots: [MAX_DRAG_NODES]PaneSlot = undefined;
    const n = self.collectPaneSlots(&slots);
    for (slots[0..n]) |s| {
        if (s.view == view) return self.grabTargetFor(view, self.cardInner(s.rect));
    }
    return null;
}

pub fn grabTargetFor(self: *Window, view: *PaneView, inner_client: w32.RECT) PaneGrabHandle.Target {
    const o = self.clientOrigin();
    const config = &self.app.config;
    const config_bg: color_math.Rgb = .{
        .r = config.background.r,
        .g = config.background.g,
        .b = config.background.b,
    };
    const surface = view.surface();
    return .{
        .view = view,
        .pane = .{
            .left = inner_client.left + o.x,
            .top = inner_client.top + o.y,
            .right = inner_client.right + o.x,
            .bottom = inner_client.bottom + o.y,
        },
        .bg = if (surface) |s| s.background_tint orelse config_bg else config_bg,
        // A terminal hides the pointer while you type, and the handle with it
        // (Mac `cursorVisible`); a viewer never does.
        .cursor_visible = if (surface) |s| s.mouse_visible else true,
    };
}

/// Is the pointer over this window's own panes, rather than over a dialog or
/// another application in front?
///
/// `WindowFromPoint` names the topmost window at the point. Its root is this
/// window for every child (terminal surfaces, viewer panes, the page inside a
/// viewer - another process's window, but parented under ours), and for the
/// window's passive popups (a pane's banner, the handle) the OWNER is: those
/// are `WS_EX_NOACTIVATE`, which a dialog never is.
pub fn pointerOverOwnContent(self: *Window, pt: w32.POINT, hwnd: w32.HWND, handle_hwnd: w32.HWND) bool {
    _ = self;
    const under = w32.WindowFromPoint(pt) orelse return false;
    const root = w32.GetAncestor(under, w32.GA_ROOT) orelse return false;
    if (root == hwnd or root == handle_hwnd) return true;
    if (w32.GetWindow(root, w32.GW_OWNER) != hwnd) return false;
    const ex: u32 = @bitCast(w32.GetWindowLongW(root, w32.GWL_EXSTYLE));
    return ex & w32.WS_EX_NOACTIVATE != 0;
}

/// Whether `view` is being carried by a drag (armed or live). The handle
/// stays on it, engaged, for as long as this is true.
pub fn grabDragging(self: *const Window, view: *const PaneView) bool {
    const d = self.rearrange_drag orelse return false;
    return d.view == view;
}

/// A press on the grab handle (T1830): arm the pane drag at `pt` (screen).
/// The same arming a rearrange header's press does - nothing moves until the
/// pointer passes the threshold, so a click on the handle stays a click.
pub fn beginGrabHandleDrag(self: *Window, view: *PaneView, pt: w32.POINT) void {
    if (self.rearrange_drag != null) return;
    if (!self.paneInActiveTab(view)) return;
    const hwnd = self.hwnd orelse return;
    var c = pt;
    _ = w32.ScreenToClient(hwnd, &c);
    self.beginRearrangeDrag(view, c.x, c.y);
}

/// A press on a tucked pane's strip (T2120, Mac `PaneStackTabView` as a drag
/// source): arm a strip drag at window point (x, y). Nothing moves until the
/// pointer passes the threshold; a release before that is the strip's click.
pub fn beginStripDrag(self: *Window, view: *PaneView, x: i32, y: i32) void {
    if (self.rearrange_drag != null) return;
    self.beginRearrangeDrag(view, x, y);
    if (self.rearrange_drag) |*d| d.blade = true;
}

/// Tell every sidebar where the drag stands (T2304): the one it would land
/// in opens a gap for it, the others close any they had open, and the row a
/// list drag holds follows the pointer (`pointer_y`, screen).
pub fn noteSidebarsDrag(self: *Window, d: *const RearrangeDrag, pointer_y: i32) void {
    const dest = d.dest orelse self;
    for (self.app.windows.items) |win| {
        const sb = win.sidebar orelse continue;
        var at: PaneSidebar.DragAt = .{ .pane = d.view };
        // A rail tile joined (T2449) rings in the sidebar that shows it,
        // which is not the window it joins.
        if (d.drop) |drop| if (drop == .join_window and drop.join_window.host == win.dropWindowRef()) {
            at.join = drop.join_window.tab;
        };
        if (win == dest) if (d.drop) |drop| switch (drop) {
            .sidebar_order => |o| at.list = o.index,
            .stash => |o| at.stash = o.index,
            else => {},
        };
        if (d.list and win == self) at.pointer_y = pointer_y;
        sb.noteDrag(at);
    }
}

/// Every window's sidebar shows its empty drop slot while a drag is live,
/// so whichever window the pane is carried to shows its target (T1844).
pub fn setSidebarsDragActive(self: *Window, on: bool) void {
    // Nothing hovers while it is carried (T2424, Mac 6bd2962eb): the pane
    // tint a row gave comes off now and none is given until it lands, when
    // every sidebar asks the pointer again.
    self.app.hover_held = on;
    if (on) self.app.sidebar_hover_pane = null;
    log.info("pane hover held={}", .{on});
    if (on) {
        // Only this window's sidebar joins the drag at its start (T3178, Mac
        // 343b000e8). In all-windows mode every sidebar lists every window's
        // panes, so arming all of them here relaid and repainted windows x
        // panes rows before the drag could move; another window's sidebar
        // joins on the first move over that window (`armSidebarUnder`).
        if (self.sidebar) |sb| sb.setDragActive(true);
        var armed: usize = 0;
        for (self.app.windows.items) |win| {
            if (win.sidebar) |sb| armed += @intFromBool(sb.drag_active);
        }
        log.info("pane drag sidebars armed={d} windows={d}", .{ armed, self.app.windows.items.len });
    } else {
        // Let go of every one the drag reached. An unarmed sidebar returns
        // at once (`setDragActive` ignores a no-op), so this costs nothing
        // for the windows the pointer never visited.
        for (self.app.windows.items) |win| {
            if (win.sidebar) |sb| sb.setDragActive(false);
        }
    }
    for (self.app.windows.items) |win| win.updateHoverTints();
}

/// Bring the sidebar of the window under the pointer into the drag, the first
/// time the pointer is over it (T3178, Mac `PaneDragSession.armSidebar(at:)`).
/// True when a sidebar joined on this move: its drop well opened, so the
/// caller re-reads that window's geometry before resolving against it.
pub fn armSidebarUnder(win: *Window) bool {
    const sb = win.sidebar orelse return false;
    if (sb.drag_active) return false;
    sb.setDragActive(true);
    const h: usize = if (win.hwnd) |hw| @intFromPtr(hw) else 0;
    log.info("pane drag sidebar joined hwnd={d}", .{h});
    return true;
}

/// Will a stash drop into `dest` be HONOURED (T1844)? Stashing the last pane
/// on screen is refused, so a drag of a tab's last visible pane onto its own
/// sidebar previews nothing. Arriving from another tab or window always has
/// something to stash: the pane lands beside the panes already there first.
pub fn canStashDrop(self: *Window, view: *PaneView, source_tab: usize, dest: *Window) bool {
    if (dest != self) return true;
    if (source_tab != self.active_tab) return true;
    if (pane_stash.isStashed(view)) return true;
    if (pane_tabs.inGroup(view)) return true; // T4303
    return self.visibleLeafCount(source_tab) > 1;
}

/// Start a pane drag from a press on that pane's header (T1531).
pub fn beginRearrangeDrag(self: *Window, view: *PaneView, x: i32, y: i32) void {
    self.rearrange_drag = .{
        .view = view,
        .source_tab = self.active_tab,
        .start_x = x,
        .start_y = y,
    };
    const d = &self.rearrange_drag.?;
    d.self_depth = if (self.hwnd) |h| zOrderDepth(h) else 0;
    d.other_count = self.collectDropWindows(&d.others, &d.other_depth);
    if (self.hwnd) |h| _ = w32.SetCapture(h);
}

/// How many top-level windows sit ABOVE `hwnd` in the desktop's z-order — a
/// SMALLER number is nearer the front, which is the scale
/// `pane_drop.Candidate.z_order` is stated on.
///
/// Bounded: a pathological chain must fall out with a usable answer rather
/// than spin the UI thread inside a mouse-move.
pub fn zOrderDepth(hwnd: w32.HWND) u32 {
    var n: u32 = 0;
    var cur: ?w32.HWND = w32.GetWindow(hwnd, w32.GW_HWNDPREV);
    while (cur) |c| {
        if (n >= 512) break;
        n += 1;
        cur = w32.GetWindow(c, w32.GW_HWNDPREV);
    }
    return n;
}

/// The OTHER Ghoztty windows a drag starting here may land in, frontmost
/// first (T1538).
///
/// Skipped: this window, a window with no HWND or no tabs, one that is already
/// closing, a minimized or hidden one (it covers no point on screen, so a drop
/// "on" it is a drop on whatever is actually there), and the quick terminal —
/// which slides away on focus loss and would take the pane it was given with
/// it.
pub fn collectDropWindows(self: *Window, out: []*Window, depths: []u32) usize {
    var n: usize = 0;
    for (self.app.windows.items) |win| {
        if (n >= out.len) break;
        if (win == self) continue;
        if (win.closing) continue;
        if (win.is_quick_terminal) continue;
        if (win.tab_count == 0) continue;
        const h = win.hwnd orelse continue;
        if (w32.IsWindowVisible(h) == 0) continue;
        if (w32.IsIconic(h) != 0) continue;
        out[n] = win;
        depths[n] = zOrderDepth(h);
        n += 1;
    }
    // Insertion sort, frontmost first. `n` is at most `MAX_DROP_WINDOWS`, so
    // this is a handful of comparisons and needs no allocator.
    var i: usize = 1;
    while (i < n) : (i += 1) {
        const w = out[i];
        const z = depths[i];
        var j: usize = i;
        while (j > 0 and depths[j - 1] > z) : (j -= 1) {
            out[j] = out[j - 1];
            depths[j] = depths[j - 1];
        }
        out[j] = w;
        depths[j] = z;
    }
    return n;
}

/// One window's geometry as the drop resolver sees it, written into the
/// caller's buffers.
///
/// The slices are the caller's stack, and the returned candidate BORROWS them
/// — which is why every use of one is inside the mouse-move that built it, and
/// why a resolved target's pane id is copied before the drag holds onto it.
pub fn dropCandidateFor(
    win: *Window,
    z: u32,
    slots: []PaneSlot,
    rects: []pane_drop.PaneRect,
    tabs: []pane_drop.Rect,
    stash_rows: []pane_drop.Rect,
    list_rows: []pane_drop.PaneRect,
    tiles: []pane_drop.WindowTile,
    gap: GapBuffers,
) ?pane_drop.Candidate {
    if (win.hwnd == null) return null;
    const n = win.collectDropSlots(slots);
    const origin = win.clientOrigin();
    for (slots[0..n], 0..) |slot, i| {
        rects[i] = .{ .id = slot.view.paneId(), .rect = toDropRect(slot.rect, origin) };
    }
    // A tab on show dragged out of its place leaves the place to its heir
    // (T4314): renamed before the dividers are read off these rects, so the
    // divider beside the place is the heir's too.
    if (gap.dragged) |old| if (gap.heir) |new| pane_drop.renamePlace(rects[0..n], &.{}, old, new);
    // The dividers between the panes as drawn (T2704, Mac `Divider.all`).
    const nd: usize = if (win.tab_count == 0) 0 else pane_gap.dividers(
        SplitTree(PaneView),
        &win.tab_trees[win.active_tab],
        paneViewId,
        rects[0..n],
        win.dropMetrics(),
        gap.ids,
        gap.dividers,
    );
    const nh = win.dropHeaders(slots[0..n], origin, gap);
    if (gap.dragged) |old| if (gap.heir) |new| pane_drop.renamePlace(&.{}, gap.headers[0..nh], old, new);
    const strip = win.dropStrip(origin, tabs);
    var frame: ?pane_drop.Rect = null;
    if (win.hwnd) |h| {
        var wr: w32.RECT = undefined;
        if (w32.GetWindowRect(h, &wr) != 0) frame = .{
            .left = wr.left,
            .top = wr.top,
            .right = wr.right,
            .bottom = wr.bottom,
        };
    }
    // The pane sidebar (T1844). The quick terminal has none.
    const sidebar: ?PaneSidebar.DropGeometry = if (win.sidebar) |sb| sb.dropGeometry(stash_rows, list_rows, tiles) else null;
    return .{
        .window = win.dropWindowRef(),
        .z_order = z,
        .frame_rect = frame,
        .content_rect = toDropRect(win.surfaceRect(), origin),
        .pane_rects = rects[0..n],
        .tab_bar_rect = if (strip) |st| st.band else null,
        .tab_button_rects = if (strip) |st| st.tabs else &.{},
        .sidebar_rect = if (sidebar) |g| g.sidebar else null,
        .stash_row_rects = if (sidebar) |g| g.rows else &.{},
        .pane_row_rects = if (sidebar) |g| g.list else &.{},
        .tray_top = if (sidebar) |g| g.tray_top else null,
        .window_tiles = if (sidebar) |g| g.tiles else &.{},
        .dividers = gap.dividers[0..nd],
        .headers = gap.headers[0..nh],
    };
}

/// The pane headers of `slots` as tab drop targets (T4277, Mac
/// `PaneHeaderMarker`), written into `gap`'s header buffers: one per place
/// on show - a tab behind another has no header of its own - with its tabs
/// where they rest, or its title as the one tab of a lone place. Only the
/// pane-header style has them; a header that does not fit the buffers is not
/// a target, the failure that costs nothing.
pub fn dropHeaders(win: *Window, slots: []const PaneSlot, origin: w32.POINT, gap: GapBuffers) usize {
    if (win.headerStyle() != .pane or win.tab_count == 0) return 0;
    var nh: usize = 0;
    var nt: usize = 0;
    for (slots) |slot| {
        if (nh >= gap.headers.len) break;
        if (pane_tabs.isHidden(slot.view)) continue;
        if (win.isStackMinimized(win.active_tab, slot.view)) continue;
        const l = win.rearrangeHeaderFor(slot.rect) orelse continue;
        var ht: HeaderTabs = .{};
        win.paneHeaderTabs(slot.view, l, &ht);
        const first = nt;
        if (ht.n == 0) {
            if (nt >= gap.header_tabs.len) break;
            // Its title, as the tab it shows while a slot is open beside it
            // (T4315): the drop index is read against the tab the user sees.
            var one: [1]header_drop_slot.Rect = undefined;
            _ = win.headerRestTabsIn(slot.view, l, &one) orelse continue;
            const st = one[0];
            gap.header_tabs[nt] = toDropRect(.{ .left = st.left, .top = st.top, .right = st.right, .bottom = st.bottom }, origin);
            gap.header_ids[nt] = slot.view.paneId();
            nt += 1;
        } else {
            if (nt + ht.n > gap.header_tabs.len) break;
            for (ht.tabs[0..ht.n], ht.views[0..ht.n]) |tb, v| {
                gap.header_tabs[nt] = toDropRect(.{ .left = tb.box.left, .top = tb.box.top, .right = tb.box.right, .bottom = tb.box.bottom }, origin);
                gap.header_ids[nt] = v.paneId();
                nt += 1;
            }
        }
        gap.headers[nh] = .{
            .band = toDropRect(.{ .left = l.band.left, .top = l.band.top, .right = l.band.right, .bottom = l.band.bottom }, origin),
            .tabs = gap.header_tabs[first..nt],
            .ids = gap.header_ids[first..nt],
            .shown = slot.view.paneId(),
        };
        nh += 1;
    }
    return nh;
}

/// The scratch one candidate's dividers live in (T2704): a pane id per leaf
/// for their sides to point into, and the dividers themselves.
pub const GapBuffers = struct {
    ids: [][]const u8,
    dividers: []pane_drop.Divider,
    /// The pane headers as tab targets (T4277): one per place on show, and
    /// the flat run of every header's tab rects and pane ids they slice.
    headers: []pane_drop.Header = &.{},
    header_tabs: []pane_drop.Rect = &.{},
    header_ids: [][]const u8 = &.{},
    /// The tab on show being dragged out of its place, and the tab that
    /// takes the place over (T4314): every target on the place is named by
    /// `heir`, not `dragged` (`pane_drop.renamePlace`).
    dragged: ?[]const u8 = null,
    heir: ?[]const u8 = null,
};

pub fn paneViewId(view: *PaneView) []const u8 {
    return view.paneId();
}

/// Whether dropping `view` on `target` in the active tab would leave the
/// layout as it is (T2705): the move is made on a copy of the visible tree and
/// the two compared (`pane_layout`), so the answer cannot disagree with the
/// move. Allocates nothing - it runs on every mouse move of a drag.
pub fn dropLeavesInPlace(self: *Window, view: *PaneView, target: pane_drop.Target) bool {
    const move = pane_layout.Move.of(target) orelse return false;
    if (self.tab_count == 0) return false;
    // The tab on show leaving its place (T4314): the place stays, shown by
    // its heir, and the tab goes somewhere new - never where it already is.
    // The visible shape cannot say so: the heir is behind it, not in it.
    if (pane_tabs.heir(self.tab_trees[self.active_tab], view) != null) return false;
    var shape: pane_layout.Shape = .{};
    const root = shape.fromTree(
        SplitTree(PaneView),
        &self.tab_trees[self.active_tab],
        paneViewId,
        paneViewStashed,
    );
    return shape.wouldLeaveInPlace(root, view.paneId(), move);
}

pub fn paneViewStashed(view: *PaneView) bool {
    return pane_stash.isHidden(view);
}

/// The work area of the monitor under `point`.
pub fn workAreaAt(point: pane_drop.Point) ?pane_relocate.Rect {
    const mon = w32.MonitorFromPoint(
        .{ .x = point.x, .y = point.y },
        w32.MONITOR_DEFAULTTONEAREST,
    ) orelse return null;
    var mi: w32.MONITORINFO = undefined;
    mi.cbSize = @sizeOf(w32.MONITORINFO);
    if (w32.GetMonitorInfoW(mon, &mi) == 0) return null;
    return .{
        .left = mi.rcWork.left,
        .top = mi.rcWork.top,
        .right = mi.rcWork.right,
        .bottom = mi.rcWork.bottom,
    };
}

/// Where a window holding the popped-out pane would land if the drop happened
/// at `point` — this window's own frame size, placed against the point and
/// clamped into that monitor's work area (T1538).
///
/// Same size as the window the pane is leaving, deliberately: the pane was
/// laid out for that width, and a window that arrives at some default size
/// reflows everything on screen the instant it appears. A MAXIMIZED source
/// hands down its restored size instead (T1546, `pane_relocate.popOutSize`):
/// its frame is the whole screen, and a copy of it is a window that covers the
/// screen without being maximized.
pub fn newWindowFrameAt(self: *const Window, point: pane_drop.Point) ?drop_highlight.Rect {
    const h = self.hwnd orelse return null;
    var wr: w32.RECT = undefined;
    if (w32.GetWindowRect(h, &wr) == 0) return null;
    const work = workAreaAt(point) orelse return null;
    const maximized = w32.IsZoomed(h) != 0;
    var restored: ?pane_relocate.Size = null;
    if (maximized) {
        var wp: w32.WINDOWPLACEMENT = undefined;
        wp.length = @sizeOf(w32.WINDOWPLACEMENT);
        if (w32.GetWindowPlacement(h, &wp) != 0) restored = .{
            .w = wp.rcNormalPosition.right - wp.rcNormalPosition.left,
            .h = wp.rcNormalPosition.bottom - wp.rcNormalPosition.top,
        };
    }
    const size = pane_relocate.popOutSize(
        .{ .w = wr.right - wr.left, .h = wr.bottom - wr.top },
        maximized,
        restored,
        work,
    );
    const f = pane_relocate.newWindowFrame(
        .{ .x = point.x, .y = point.y },
        size.w,
        size.h,
        work,
        self.scale,
    );
    return .{ .left = f.left, .top = f.top, .right = f.right, .bottom = f.bottom };
}

/// May a strip drop at `seam` be HONOURED right now (T1537)?
///
/// A pane that shares its tab with another is split off into a new tab. A pane
/// that is its tab's whole tree is already a tab of its own, so the drop MOVES
/// that tab to the seam instead (T1542) — honoured everywhere except the two
/// seams that are where the tab already is. The preview reads the same answer,
/// so the caret is never drawn over a release that will do nothing.
pub fn canNewTabDrop(self: *Window, source_tab: usize, seam: usize) bool {
    if (source_tab >= self.tab_count) return false;
    if (self.leafCount(source_tab) > 1) return true;
    return pane_relocate.tabReorderIndex(source_tab, seam, self.tab_count) != null;
}

/// The strip's band and tab buttons in SCREEN coordinates, for the resolver.
/// Null when this window shows no strip — there is nothing to drop onto.
pub fn dropStrip(self: *const Window, origin: w32.POINT, out: []pane_drop.Rect) ?struct {
    band: pane_drop.Rect,
    tabs: []const pane_drop.Rect,
} {
    const regions = self.stripRegions() orelse return null;
    const n = @min(self.tab_count, out.len);
    // Every tab gets a slot, INCLUDING one the strip could not lay out (a tab
    // that did not fit reports an empty rect). Skipping those would renumber
    // the ones after them, and the resolver answers with an INDEX — so a tab
    // squeezed off the strip would silently make every drop to its right open
    // its tab one place too early.
    for (0..n) |i| {
        const r = regions.tabs[i];
        if (r.right <= r.left) {
            out[i] = .{ .left = 0, .top = 0, .right = 0, .bottom = 0 };
            continue;
        }
        out[i] = .{
            .left = r.left + origin.x,
            .top = r.top + origin.y,
            .right = r.right + origin.x,
            .bottom = r.bottom + origin.y,
        };
    }
    return .{
        .band = .{
            .left = regions.band.left + origin.x,
            .top = regions.band.top + origin.y,
            .right = regions.band.right + origin.x,
            .bottom = regions.band.bottom + origin.y,
        },
        .tabs = out[0..n],
    };
}

test "T3470 drop geometry: client rects move to screen space, sides map to split directions" {
    const testing = @import("std").testing;
    const r = toDropRect(.{ .left = 10, .top = 20, .right = 110, .bottom = 220 }, .{ .x = -1920, .y = 40 });
    try testing.expectEqual(pane_drop.Rect{ .left = -1910, .top = 60, .right = -1810, .bottom = 260 }, r);
    try testing.expectEqual(SplitTree(PaneView).Split.Direction.left, dropDirection(.left));
    try testing.expectEqual(SplitTree(PaneView).Split.Direction.right, dropDirection(.right));
    try testing.expectEqual(SplitTree(PaneView).Split.Direction.up, dropDirection(.up));
    try testing.expectEqual(SplitTree(PaneView).Split.Direction.down, dropDirection(.down));
}
