const Window = @import("Window.zig");

const std = @import("std");
const App = @import("App.zig");
const PaneView = @import("PaneView.zig");
const MoveUndo = @import("MoveUndo.zig");
const pane_tabs = @import("pane_tabs.zig");
const pane_sidebar = @import("pane_sidebar.zig");
const sidebar_order = @import("pane_sidebar_order.zig");
const w32 = @import("win32.zig");
const pane_stack_grid = @import("pane_stack_grid.zig");
const StripFace = @import("StripFace.zig").StripFace;
const rearrange_header = @import("rearrange_header.zig");
const pane_drop = @import("pane_drop.zig");
const pane_relocate = @import("pane_relocate.zig");
const drop_highlight = @import("drop_highlight.zig");
const pane_drag_ghost = @import("pane_drag_ghost.zig");
const tab_strip = @import("tab_strip_layout.zig");

const MAX_DRAG_NODES = Window.MAX_DRAG_NODES;
const MAX_DROP_PANES = Window.MAX_DROP_PANES;
const MAX_DROP_TABS = Window.MAX_DROP_TABS;
const MAX_DROP_WINDOWS = Window.MAX_DROP_WINDOWS;
const MAX_TABS = Window.MAX_TABS;
const PaneSlot = Window.PaneSlot;
const RearrangeDrag = Window.RearrangeDrag;
const TAB_DWELL_MS = Window.TAB_DWELL_MS;
const TAB_DWELL_TIMER_ID = Window.TAB_DWELL_TIMER_ID;
const armSidebarUnder = Window.armSidebarUnder;
const dropCandidateFor = Window.dropCandidateFor;
const ownedDrop = Window.ownedDrop;
const paintMovedBands = Window.paintMovedBands;
const paintRearrangeHeaders = Window.paintRearrangeHeaders;
const toDropRect = Window.toDropRect;
const winRect = Window.winRect;

/// Track a live pane drag: resolve what the pointer currently means and put
/// the preview there.
pub fn updateRearrangeDrag(self: *Window, x: i32, y: i32) void {
    if (self.rearrange_drag == null) return;
    const d = &self.rearrange_drag.?;
    if (!d.active) {
        if (!drop_highlight.exceedsThreshold(
            x - d.start_x,
            y - d.start_y,
            drop_highlight.thresholdPx(self.scale),
        )) return;
        d.active = true;
        // The press has become a drag: mark the pane being carried (T1536).
        self.repaintRearrangeHeaders();
        // Every sidebar is a target now, and shows its empty slot (T1844).
        self.setSidebarsDragActive(true);
        // The card under the pointer, from the first move (T2703).
        if (pane_drag_ghost.wantsGhost(d.blade, d.list)) self.showDragGhost(d, x, y);
    } else if (self.drag_ghost) |g| {
        // Every later move only moves it: the pixels are already on screen.
        g.moveTo(self.screenPoint(x, y));
    }
    // Every move, not only the first: the capture means no `WM_SETCURSOR`
    // arrives while the button is down, so nothing else would keep the
    // pointer from drifting back to whatever the last window under it set.
    self.applyDragCursor(rearrange_header.cursorFor(true, .none));

    // Every window the drop could land in, this one first (T1538). The
    // buffers are the caller's stack and the candidates borrow them, so they
    // and everything derived from them live and die inside this call.
    var own_slots: [MAX_DRAG_NODES]PaneSlot = undefined;
    var own_rects: [MAX_DRAG_NODES]pane_drop.PaneRect = undefined;
    var own_tabs: [MAX_TABS]pane_drop.Rect = undefined;
    var own_stash: [pane_sidebar.max_items]pane_drop.Rect = undefined;
    var own_list: [pane_sidebar.max_items]pane_drop.PaneRect = undefined;
    var other_slots: [MAX_DROP_WINDOWS][MAX_DROP_PANES]PaneSlot = undefined;
    var other_rects: [MAX_DROP_WINDOWS][MAX_DROP_PANES]pane_drop.PaneRect = undefined;
    var other_tabs: [MAX_DROP_WINDOWS][MAX_DROP_TABS]pane_drop.Rect = undefined;
    var other_stash: [MAX_DROP_WINDOWS][pane_sidebar.max_items]pane_drop.Rect = undefined;
    var other_list: [MAX_DROP_WINDOWS][pane_sidebar.max_items]pane_drop.PaneRect = undefined;
    var own_tiles: [pane_sidebar.max_items]pane_drop.WindowTile = undefined;
    var other_tiles: [MAX_DROP_WINDOWS][pane_sidebar.max_items]pane_drop.WindowTile = undefined;
    var own_gap_ids: [MAX_DRAG_NODES][]const u8 = undefined;
    var own_dividers: [MAX_DRAG_NODES]pane_drop.Divider = undefined;
    var other_gap_ids: [MAX_DROP_WINDOWS][MAX_DROP_PANES][]const u8 = undefined;
    var other_dividers: [MAX_DROP_WINDOWS][MAX_DROP_PANES]pane_drop.Divider = undefined;
    // The pane headers as tab targets (T4277).
    var own_headers: [MAX_DRAG_NODES]pane_drop.Header = undefined;
    var own_header_tabs: [MAX_DRAG_NODES]pane_drop.Rect = undefined;
    var own_header_ids: [MAX_DRAG_NODES][]const u8 = undefined;
    var other_headers: [MAX_DROP_WINDOWS][MAX_DROP_PANES]pane_drop.Header = undefined;
    var other_header_tabs: [MAX_DROP_WINDOWS][MAX_DROP_PANES]pane_drop.Rect = undefined;
    var other_header_ids: [MAX_DROP_WINDOWS][MAX_DROP_PANES][]const u8 = undefined;

    var cands: [MAX_DROP_WINDOWS + 1]pane_drop.Candidate = undefined;
    var cand_windows: [MAX_DROP_WINDOWS + 1]*Window = undefined;
    // Which `others` slot built each candidate (null: this window's own), so
    // a sidebar that joins mid-move can have its window re-read (T3178).
    var cand_other: [MAX_DROP_WINDOWS + 1]?usize = undefined;
    var n: usize = 0;

    // The tab on show being dragged out (T4314, Mac `PaneDragSession.heir`):
    // its place reads as the tab that takes over, in the tab it left.
    const heir: ?*PaneView = if (self.tab_count > 0 and d.source_tab == self.active_tab)
        pane_tabs.heir(self.tab_trees[d.source_tab], d.view)
    else
        null;
    if (dropCandidateFor(self, d.self_depth, &own_slots, &own_rects, &own_tabs, &own_stash, &own_list, &own_tiles, .{
        .ids = &own_gap_ids,
        .dividers = &own_dividers,
        .headers = &own_headers,
        .header_tabs = &own_header_tabs,
        .header_ids = &own_header_ids,
        .dragged = if (heir != null) d.view.paneId() else null,
        .heir = if (heir) |h| h.paneId() else null,
    })) |c| {
        cands[n] = c;
        cand_windows[n] = self;
        cand_other[n] = null;
        n += 1;
    }
    // A list drag has one candidate, its own window (T2303).
    const others = if (d.list) d.others[0..0] else d.others[0..d.other_count];
    for (others, 0..) |win, i| {
        // Re-checked every move, not trusted from the press: a window can
        // close while the button is down, and a candidate built out of a freed
        // Window is the one way this feature could take the app with it.
        if (!self.app.hasWindow(win) or win.closing or win.hwnd == null) continue;
        if (dropCandidateFor(
            win,
            d.other_depth[i],
            &other_slots[i],
            &other_rects[i],
            &other_tabs[i],
            &other_stash[i],
            &other_list[i],
            &other_tiles[i],
            .{
                .ids = &other_gap_ids[i],
                .dividers = &other_dividers[i],
                .headers = &other_headers[i],
                .header_tabs = &other_header_tabs[i],
                .header_ids = &other_header_ids[i],
            },
        )) |c| {
            cands[n] = c;
            cand_windows[n] = win;
            cand_other[n] = i;
            n += 1;
        }
    }

    const origin = self.clientOrigin();
    const point: pane_drop.Point = .{ .x = x + origin.x, .y = y + origin.y };

    // The window under the pointer joins the drag on the first move over it
    // (T3178, Mac 343b000e8): its sidebar opens its drop well now, a move
    // before the pointer can reach one of its rows, and its geometry is read
    // again so this same move resolves against the opened well.
    if (!d.list) {
        if (pane_drop.windowUnder(point, cands[0..n])) |ci| {
            if (cand_other[ci]) |i| {
                const win = cand_windows[ci];
                if (armSidebarUnder(win)) {
                    if (dropCandidateFor(
                        win,
                        d.other_depth[i],
                        &other_slots[i],
                        &other_rects[i],
                        &other_tabs[i],
                        &other_stash[i],
                        &other_list[i],
                        &other_tiles[i],
                        .{
                            .ids = &other_gap_ids[i],
                            .dividers = &other_dividers[i],
                            .headers = &other_headers[i],
                            .header_tabs = &other_header_tabs[i],
                            .header_ids = &other_header_ids[i],
                        },
                    )) |c| cands[ci] = c;
                }
            }
        }
    }
    // A strip has targets of its own (T2120): the slots of the row it is
    // folded into, and the screens' edges. Mac falls back to a pane's targets
    // when the row cannot be read, and so does this.
    var blade_buf: BladeBuffers = undefined;
    const blade: ?pane_drop.BladeDrag = if (d.blade) self.bladeGeometry(d.view, &blade_buf) else null;
    const target = if (d.list) list: {
        if (n == 0 or cand_windows[0] != self) break :list null;
        break :list pane_drop.listTarget(point, cands[0], d.view.paneId());
    } else if (blade) |b| pane_drop.resolveBlade(
        point,
        cands[0..n],
        b,
        self.dropMetrics(),
    ) else pane_drop.resolve(
        point,
        cands[0..n],
        d.view.paneId(),
        self.dropMetrics(),
    );

    d.drop = null;
    d.dest = null;
    d.highlight = null;
    var over_other_window = false;
    // The empty tray the drop would land in, which lights itself (T2358).
    var tray_lit = false;

    if (target) |t| resolved: {
        if (t == .tile) {
            // A window of its own over that half of the screen - refused, as
            // a pop-out is, for the tab's last pane.
            if (!pane_relocate.popOutAllowed(
                self.leafCount(d.source_tab),
                self.tab_count,
            )) break :resolved;
            d.drop = ownedDrop(t, true);
            d.highlight = drop_highlight.forTarget(t, .{ .window = 0, .content_rect = t.tile, .scale = self.scale });
            over_other_window = true;
        } else if (t == .join_window) {
            // A collapsed all-windows rail's tile (T2449): into that window
            // tab's grid. Looked up among every window, not the candidates -
            // the tile's window may be minimized or off screen. Joining the
            // tab the pane is already in is no move (Mac `allows`), so it
            // neither lights nor commits. The tile rings itself.
            const j = t.join_window;
            const dest = self.app.windowByDropRef(j.window) orelse break :resolved;
            if (dest.closing or dest.tab_count == 0) break :resolved;
            const tab = dest.tabIndexByKey(j.tab) orelse break :resolved;
            if (dest == self and tab == d.source_tab) break :resolved;
            d.drop = ownedDrop(t, true);
            d.dest = if (dest == self) null else dest;
        } else if (t.window()) |ref| {
            // A drop into a window — this one or another. Both the commit and
            // the preview are answered against THAT window's geometry.
            const i = blk: {
                for (cands[0..n], 0..) |c, idx| if (c.window == ref) break :blk idx;
                break :resolved;
            };
            const dest = cand_windows[i];
            // A spot that would leave the pane where it is doesn't react: no
            // target, no preview, and a release does nothing (T2705, Mac
            // `wouldLeaveInPlace`). Only the tab the pane is in can be where
            // it already is - a dwell switch can show another one.
            if (dest == self and self.active_tab == d.source_tab and
                self.dropLeavesInPlace(d.view, t)) break :resolved;
            // A tab dropped on its own place's center is nothing (T4314, Mac
            // `swapsWithItsOwnPlace`): that place is where it already is.
            if (dest == self and self.active_tab == d.source_tab and t == .swap) {
                if (self.paneById(d.source_tab, t.swap.pane)) |other|
                    if (pane_tabs.sameGroup(other, d.view)) break :resolved;
            }
            const honoured = switch (t) {
                .new_tab => |sp| if (dest == self)
                    self.canNewTabDrop(d.source_tab, sp.index)
                else
                    // The pane is arriving from somewhere else entirely, so
                    // "make it a tab here" always has something to do — even
                    // when it is the source window's only pane, which is a
                    // move that empties that window rather than a no-op.
                    true,
                .stash => self.canStashDrop(d.view, d.source_tab, dest),
                // Only a strip or a sidebar drop reads this answer.
                else => true,
            };
            if (ownedDrop(t, honoured)) |drop| {
                d.drop = drop;
                d.dest = if (dest == self) null else dest;
            }
            // The sidebar's empty slot is not part of what the resolver
            // reads, so it is asked for here, for the preview alone.
            var slot_rows: [pane_sidebar.max_items]pane_drop.Rect = undefined;
            const slot: ?pane_drop.Rect = if (t == .stash) blk: {
                const sb = dest.sidebar orelse break :blk null;
                var slot_list: [pane_sidebar.max_items]pane_drop.PaneRect = undefined;
                var slot_tiles: [pane_sidebar.max_items]pane_drop.WindowTile = undefined;
                const g = sb.dropGeometry(&slot_rows, &slot_list, &slot_tiles) orelse break :blk null;
                break :blk g.slot;
            } else null;
            tray_lit = slot != null;
            d.highlight = drop_highlight.forTarget(t, .{
                .window = cands[i].window,
                .content_rect = cands[i].content_rect,
                .pane_rects = cands[i].pane_rects,
                .tab_strip = cands[i].tab_bar_rect,
                .tab_rects = cands[i].tab_button_rects,
                .can_new_tab = honoured,
                .sidebar_rect = cands[i].sidebar_rect,
                .stash_rows = cands[i].stash_row_rects,
                .stash_slot = slot,
                .can_stash = honoured,
                .list_rows = cands[i].pane_row_rects,
                .dragged = d.view.paneId(),
                .scale = self.scale,
            });
            // A sidebar preview may lie over the sidebar's open card, which is
            // a popup of its own and would otherwise cover it.
            over_other_window = dest != self or t == .stash or t == .sidebar_order;
        } else {
            // Released over nothing: a window of its own (T1538). Refused for
            // a window's last pane — that trade closes one window and opens
            // another around the very same pane — and nothing is previewed for
            // a release that would do nothing.
            // Asked of the tab the pane was PICKED UP from, not the one on
            // screen: a dwell switch can have moved the window on past it,
            // and the question is what the source tab is left holding.
            if (!pane_relocate.popOutAllowed(
                self.leafCount(d.source_tab),
                self.tab_count,
            )) break :resolved;
            const frame = self.newWindowFrameAt(point) orelse break :resolved;
            d.drop = .{ .new_window = frame };
            d.highlight = drop_highlight.forTarget(t, .{
                .window = 0,
                .content_rect = frame,
                .new_window_frame = frame,
                .scale = self.scale,
            });
            // Drawn out over the desktop, which this window's owned popup can
            // never reach from where ownership puts it.
            over_other_window = true;
        }
    }
    // A drop into a sidebar's list or tray shows where it lands by the rows
    // opening a gap there (T2304, Mac `PaneSidebarShift`), not a caret; the
    // empty tray's well lights ITSELF (T2358, Mac `PaneSidebarEmptyStashSlot`
    // `isHot`: an accent outline and a 10% wash), so no preview covers it.
    if (d.highlight) |hl| if (hl.kind == .sidebar_order or hl.kind == .stash or (hl.kind == .stash_slot and tray_lit)) {
        d.highlight = null;
    };
    self.noteSidebarsDrag(d, point.y);
    // A header drop shows where it lands by the header opening a slot the
    // size of the tab the pane will be, the tabs sliding aside (T4315, Mac
    // `PaneHeaderTabSlot`), not a caret. One slot per header: every other
    // window the drag can reach closes any it shows.
    {
        var slot_win: ?*Window = null;
        var slot_place: ?*PaneView = null;
        var slot_index: usize = 0;
        if (d.drop != null) if (target) |t| if (t == .tab) {
            const dest = d.dest orelse self;
            if (dest.tab_count > 0) if (dest.paneById(dest.active_tab, t.tab.anchor)) |pv| {
                slot_win = dest;
                slot_place = pv;
                slot_index = t.tab.index;
            };
        };
        for (cand_windows[0..n]) |win| win.noteHeaderSlot(if (win == slot_win) slot_place else null, slot_index, d.view);
        if (slot_place != null) if (d.highlight) |hl| if (hl.kind == .tab_slot) {
            d.highlight = null;
        };
    }
    if (d.highlight) |hl| self.showDropPreview(hl, over_other_window) else self.hideDropPreview();

    // The dwell (T1537): resting on a tab button opens that tab so the drag
    // can continue into its layout. Re-armed only when the tab under the
    // pointer CHANGES, so holding still keeps the one clock running instead of
    // restarting it on every jitter — a timer restarted by movement never
    // fires while the hand is moving, which is exactly when the user is
    // waiting for it.
    //
    // Every window's strip arms it (T1543), not only this one's: resting on
    // another window's tab button brings THAT tab up in that window, so a pane
    // can be carried into a tab the other window was not showing. The pointer
    // is over that window, so it is the one the user is looking at; the
    // resolver hands the point to whichever window is in front there, so a
    // strip hidden behind another window's panes arms nothing.
    const hovered: ?DwellTarget = blk: {
        const hit = pane_drop.hoveredTab(point, cands[0..n]) orelse break :blk null;
        for (cands[0..n], 0..) |c, i| {
            if (c.window != hit.window) continue;
            const win = cand_windows[i];
            if (hit.index >= win.tab_count) break :blk null;
            break :blk .{ .window = win, .tab = hit.index };
        }
        break :blk null;
    };
    // A strip has no tab-strip targets, so nothing to dwell on either; nor
    // has a list drag, which never leaves its sidebar.
    self.armTabDwell(d, if (d.blade or d.list) null else hovered);
}

/// The stack buffers one strip drag's row geometry is built in, on the
/// mouse-move's stack: the row's items and their panes, the slots between
/// them, and the monitors' work areas.
pub const BladeBuffers = struct {
    items: [pane_drop.max_row_items]pane_drop.RowItem,
    item_ids: [MAX_DRAG_NODES][]const u8,
    slots: [pane_drop.max_row_items + 1]pane_drop.Slot,
    slot_ids: [MAX_DRAG_NODES][]const u8,
    screens: [MAX_SCREENS]pane_drop.Rect,
};

pub const MAX_SCREENS: usize = 16;

/// Where the strip of `view` can be dragged to (Mac
/// `PaneDragSession.bladeGeometry`): the slots of the row it is folded into,
/// read off the cards and strips on screen, and every monitor's work area.
/// Null when the pane is not folded into a row on screen, or one of the row's
/// items shows nowhere - the drag then has a pane's targets.
pub fn bladeGeometry(self: *Window, view: *PaneView, buf: *BladeBuffers) ?pane_drop.BladeDrag {
    var grid = self.stackGrid() orelse return null;
    defer grid.deinit();
    const stack = self.stackState().stackMinimizing(pane_stack_grid.viewId(view)) orelse return null;
    const origin = self.clientOrigin();
    var n_items: usize = 0;
    var n_ids: usize = 0;
    for (stack.items) |item| {
        if (n_items >= buf.items.len) break;
        var rect: ?pane_drop.Rect = null;
        const start = n_ids;
        for (item) |id| {
            // Only a pane the grid placed, which is what proves the id still
            // names a live view of this tab: it is the view's address.
            const p = grid.placement(id) orelse continue;
            const on_screen: pane_stack_grid.PxRect = p.tab orelse
                if (p.is_tucked) continue else (self.stackSlideRect(id) orelse p.rect);
            const r = toDropRect(winRect(on_screen), origin);
            rect = if (rect) |u| .{
                .left = @min(u.left, r.left),
                .top = @min(u.top, r.top),
                .right = @max(u.right, r.right),
                .bottom = @max(u.bottom, r.bottom),
            } else r;
            if (n_ids >= buf.item_ids.len) return null;
            const v: *PaneView = @ptrFromInt(id);
            buf.item_ids[n_ids] = v.paneId();
            n_ids += 1;
        }
        buf.items[n_items] = .{ .rect = rect orelse return null, .panes = buf.item_ids[start..n_ids] };
        n_items += 1;
    }
    const slots = pane_drop.bladeSlots(
        buf.items[0..n_items],
        if (stack.direction == .horizontal) .horizontal else .vertical,
        view.paneId(),
        self.dropMetrics(),
        &buf.slots,
        &buf.slot_ids,
    );
    return .{
        .window = self.dropWindowRef(),
        .slots = slots,
        .screens = buf.screens[0..workAreas(&buf.screens)],
        .dragged = view.paneId(),
    };
}

/// Every monitor's work area, in screen coordinates. Returns how many were
/// written.
pub fn workAreas(out: []pane_drop.Rect) usize {
    const List = struct {
        out: []pane_drop.Rect,
        n: usize = 0,

        fn proc(mon: ?w32.HMONITOR, _: ?w32.HDC, _: *w32.RECT, data: isize) callconv(.winapi) i32 {
            const list: *@This() = @ptrFromInt(@as(usize, @bitCast(data)));
            if (list.n >= list.out.len) return 0;
            var mi: w32.MONITORINFO = undefined;
            mi.cbSize = @sizeOf(w32.MONITORINFO);
            if (mon == null or w32.GetMonitorInfoW(mon.?, &mi) == 0) return 1;
            list.out[list.n] = .{
                .left = mi.rcWork.left,
                .top = mi.rcWork.top,
                .right = mi.rcWork.right,
                .bottom = mi.rcWork.bottom,
            };
            list.n += 1;
            return 1;
        }
    };
    var list: List = .{ .out = out };
    _ = w32.EnumDisplayMonitors(null, null, &List.proc, @bitCast(@intFromPtr(&list)));
    return list.n;
}

/// A tab button a dwell can switch to: which window, and which of its tabs.
pub const DwellTarget = struct {
    window: *Window,
    tab: usize,
};

/// Point the dwell clock at `target`, or stop it when there is no tab under
/// the pointer. Idempotent while the pointer stays on the same tab.
pub fn armTabDwell(self: *Window, d: *RearrangeDrag, target: ?DwellTarget) void {
    const hwnd = self.hwnd orelse return;
    // The tab a window is already showing is not somewhere to switch TO, so
    // resting on it arms nothing — and the same applies once the dwell has
    // fired.
    const want: ?DwellTarget = if (target) |t|
        (if (t.tab == t.window.active_tab) null else t)
    else
        null;
    if (want) |t| {
        const win: ?*Window = if (t.window == self) null else t.window;
        if (d.dwell_tab) |cur| if (cur == t.tab and d.dwell_window == win) return;
        // A different tab: the old one goes dark before the new one lights.
        self.unlightDwell(d);
        d.dwell_tab = t.tab;
        d.dwell_window = win;
        t.window.setDwellLit(@intCast(t.tab));
        _ = w32.SetTimer(hwnd, TAB_DWELL_TIMER_ID, TAB_DWELL_MS, null);
        return;
    }
    if (d.dwell_tab == null) return;
    self.unlightDwell(d);
    d.dwell_tab = null;
    d.dwell_window = null;
    _ = w32.KillTimer(hwnd, TAB_DWELL_TIMER_ID);
}

/// The window property the lit dwell tab is published on (T1541): its index
/// plus one, removed when nothing is lit. The tab strip's pixels cannot be
/// read off the background desktop the acceptance suite runs on (T228), so
/// `rearrange-tab-drop.ps1` asks this - the `GhozttyDragCursor` pattern.
pub const DWELL_TAB_PROP = std.unicode.utf8ToUtf16LeStringLiteral("GhozttyDwellTab");

/// Light (or, with -1, darken) the tab button a drag is dwelling on in THIS
/// window's strip. Idempotent; repaints the strip only on a change.
pub fn setDwellLit(self: *Window, tab: isize) void {
    if (self.dwell_lit_tab == tab) return;
    self.dwell_lit_tab = tab;
    if (self.hwnd) |h| {
        if (tab >= 0)
            _ = w32.SetPropW(h, DWELL_TAB_PROP, @ptrFromInt(@as(usize, @intCast(tab)) + 1))
        else
            _ = w32.RemovePropW(h, DWELL_TAB_PROP);
    }
    self.invalidateTabBar();
}

/// Darken whatever tab `d`'s dwell currently lights, in whichever window it
/// is in. The other window is re-validated rather than trusted - it may have
/// closed since the clock was armed.
pub fn unlightDwell(self: *Window, d: *const RearrangeDrag) void {
    if (d.dwell_tab == null) return;
    const win: *Window = d.dwell_window orelse self;
    if (win != self and (!self.app.hasWindow(win) or win.closing)) return;
    win.setDwellLit(-1);
}

/// The dwell fired: show the tab the pointer has been resting on, so the drag
/// continues against THAT tab's layout (T1537).
pub fn onTabDwell(self: *Window) void {
    const hwnd = self.hwnd orelse return;
    _ = w32.KillTimer(hwnd, TAB_DWELL_TIMER_ID);
    var target_win: *Window = self;
    const tab = tab: {
        const d = if (self.rearrange_drag) |*p| p else return;
        const t = d.dwell_tab orelse return;
        // The clock has run out: the tab stops saying "about to open" whether
        // or not the switch below goes ahead (T1541).
        self.unlightDwell(d);
        d.dwell_tab = null;
        const other = d.dwell_window;
        d.dwell_window = null;
        if (other) |win| {
            // Another window (T1543), re-validated rather than trusted from
            // the move that armed the clock: it may have closed since.
            if (!self.app.hasWindow(win) or win.closing or win.hwnd == null) return;
            target_win = win;
        }
        if (!d.active or t >= target_win.tab_count or t == target_win.active_tab) return;
        // The switch invalidates everything the last move resolved: the panes
        // on screen are a different set. Drop the stale answer rather than
        // leaving a preview pointing at a pane that is no longer visible — the
        // next `WM_MOUSEMOVE` resolves against the new layout, and a release
        // before then must not commit against the old one.
        d.drop = null;
        d.highlight = null;
        break :tab t;
    };
    self.hideDropPreview();
    if (target_win == self) {
        self.selectTabIndex(tab);
    } else {
        // Brought up WITHOUT focus: focusing a pane in another top-level
        // would activate it mid-drag. The source tab here is untouched.
        target_win.showTabIndex(tab, false);
        target_win.invalidateTabBar();
    }

    // Nothing above is allowed to assume the drag survived: a tab switch runs
    // a lot of window code, and anything in it that releases the capture sends
    // `WM_CAPTURECHANGED` synchronously, which CANCELS the drag. Re-read the
    // field rather than holding a pointer across the call.
    if (self.rearrange_drag == null) return;
    if (w32.GetCapture() != hwnd) _ = w32.SetCapture(hwnd);
}

/// The window property a live drag publishes its pointer on (T1536): the
/// `IDC_*` id it asked for. The real cursor cannot be read off the background
/// desktop the acceptance suite runs on (T228), so this is how
/// `rearrange-drag.ps1` asks the question at all; it is removed when the drag
/// ends, so its absence is the "no drag pointer" answer.
pub const DRAG_CURSOR_PROP = std.unicode.utf8ToUtf16LeStringLiteral("GhozttyDragCursor");

/// Put up the drag pointer and publish which one it was.
pub fn applyDragCursor(self: *Window, cursor: ?rearrange_header.Cursor) void {
    const c = cursor orelse return;
    if (w32.LoadCursorW(null, c.idc())) |hc| _ = w32.SetCursor(hc);
    if (self.hwnd) |h| _ = w32.SetPropW(h, DRAG_CURSOR_PROP, @ptrFromInt(c.idc()));
}

/// Repaint every pane header now, outside the paint cycle — the same
/// `GetDC` pass the hover uses, for a treatment that changed without the
/// layout moving.
pub fn repaintRearrangeHeaders(self: *Window) void {
    const h = self.hwnd orelse return;
    // Clipped to the client on the no-surface default (T4505).
    const hdc = self.chromeDc(h) orelse return;
    // Elevated (T1851): the card paint draws each band's rounded corners, in
    // the band's colour - which a carried pane changes - so the desk goes
    // down first, the way the post-layout pass paints it.
    if (self.paneStyle() == .elevated) {
        self.paintAlphaCorrect(hdc, paintMovedBands);
    } else {
        // On the flat desk's visual the headers are its pixels (T4427): the
        // repaint goes into its mirror and up, over the headers' own box -
        // a plain `GetDC` has no clip to tell it where, and on a window with
        // no redirection surface it reaches nothing at all.
        if (self.flat_live and !self.flatEligible()) self.deskOffVisual();
        if (self.flat_live) if (self.rearrangeHeadersBox()) |b| {
            const saved = w32.SaveDC(hdc);
            _ = w32.IntersectClipRect(hdc, b.left, b.top, b.right, b.bottom);
            const done = self.flatPass(hdc, paintRearrangeHeaders, false);
            if (saved != 0) _ = w32.RestoreDC(hdc, saved);
            if (done) {
                _ = w32.ReleaseDC(h, hdc);
                return;
            }
        };
        self.paintAlphaCorrect(hdc, paintRearrangeHeaders);
    }
    _ = w32.ReleaseDC(h, hdc);
}

/// End a pane drag. `commit` is false for a cancel (Escape, a lost capture,
/// the mode going away underneath it).
pub fn endRearrangeDrag(self: *Window, commit: bool) void {
    const d = self.rearrange_drag orelse return;
    // Cleared FIRST: releasing the capture posts `WM_CAPTURECHANGED`, which
    // cancels the drag, and a drag still in the field there would re-enter
    // this.
    self.rearrange_drag = null;
    self.hideDropPreview();
    // Every header slot the drag opened goes with it (T4315), in whichever
    // window it was: the drop lays its place out anew, a cancel leaves the
    // tabs where they rest. The slots name the dragged pane, so none may
    // outlive the drag.
    for (self.app.windows.items) |win| win.clearHeaderSlots();
    // The tab the drag was dwelling on goes dark with the drag (T1541).
    self.unlightDwell(&d);
    if (self.drag_ghost) |g| g.hide();
    // The ghost card copied the picture it showed; the pane gives it back
    // (T3001) unless a glide or the hero carousel is still reading it.
    if (d.view.glide_snap == .none and !(d.source_tab < self.tab_count and self.tab_hero_active[d.source_tab]))
        d.view.releaseSnapshot();
    if (d.active) self.setSidebarsDragActive(false);
    if (self.hwnd) |h| {
        _ = w32.KillTimer(h, TAB_DWELL_TIMER_ID);
        _ = w32.RemovePropW(h, DRAG_CURSOR_PROP);
        if (w32.GetCapture() == h) _ = w32.ReleaseCapture();
    }
    // The carried pane's mark comes off with the drag (T1536). A commit
    // re-lays the window anyway; a cancel leaves the panes where they were,
    // so this repaint is the only thing that un-lights the header.
    if (d.active) self.repaintRearrangeHeaders();
    // A strip pressed and released without travelling is a click (T2109):
    // the pane comes forward.
    if (commit and !d.active and d.blade) {
        if (self.paneInActiveTab(d.view)) self.bringForward(d.view);
        return;
    }
    // A header pressed and released without travelling is a click (T4273):
    // the pane header focuses its pane, synchronously (Mac
    // `PaneHeaderCommands.focus`).
    // A tab pressed and released without travelling (T4314): it goes on
    // show with the caret (Mac `PaneHeaderCommands.tabClicked`).
    if (commit and !d.active and d.tab_press) {
        if (self.paneInActiveTab(d.view)) self.paneHeaderTabClicked(d.view);
        return;
    }
    if (commit and !d.active and d.header) {
        if (self.headerStyle()) |st| if (rearrange_header.clickFocuses(st) and self.paneInActiveTab(d.view))
            self.paneHeaderFocus(d.view);
        return;
    }
    if (!commit or !d.active) return;
    const drop = d.drop orelse return;
    // One undoable step (T4317, T4321; Mac "Move Pane"): the tabs the drop
    // touches, recorded before it touches them - the tab the pane leaves, the
    // tab on show where it lands, and a collapsed rail tile's tab (T2449). A
    // tab the drop MAKES (a new tab, a pop-out's window) is found where the
    // pane lands, by `MoveUndo.commit`.
    const before: ?MoveUndo.Pending = self.moveUndoBegin(d.source_tab, drop, d.dest);
    self.commitRearrangeDrop(d.view, d.source_tab, drop, d.dest);
    if (before) |p| MoveUndo.commit(self.app, p, d.view);
}

test "T3471 rearrange drag: the window props a drag publishes keep the names the harnesses read" {
    const testing = @import("std").testing;
    // rearrange-drag.ps1, pane-tab-drop.ps1 and their siblings read these two
    // props by name off the window to see the dwell-lit tab and the drag
    // cursor; a rename here would leave them reading nothing.
    try testing.expectEqualSlices(u16, std.unicode.utf8ToUtf16LeStringLiteral("GhozttyDwellTab"), DWELL_TAB_PROP);
    try testing.expectEqualSlices(u16, std.unicode.utf8ToUtf16LeStringLiteral("GhozttyDragCursor"), DRAG_CURSOR_PROP);
}
