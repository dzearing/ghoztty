const Window = @import("Window.zig");

const std = @import("std");
const App = @import("App.zig");
const resize_paint = @import("resize_paint.zig");
const PaneView = @import("PaneView.zig");
const w32 = @import("win32.zig");
const pane_elevation = @import("pane_elevation.zig");
const comp_tree = @import("../../renderer/comp_tree.zig");
const pane_stack_grid = @import("pane_stack_grid.zig");
const pane_stack_slide = @import("pane_stack_slide.zig");
const resize_trace = @import("resize_trace.zig");
const StripFace = @import("StripFace.zig").StripFace;
const busy_light = @import("busy_light.zig");

const FrameMove = Window.FrameMove;
const MAX_DRAG_NODES = Window.MAX_DRAG_NODES;
const MAX_FRAME_WAITS = Window.MAX_FRAME_WAITS;
const PaneSlot = Window.PaneSlot;
const log = Window.log;
const resizeTraceOn = Window.resizeTraceOn;
const stackTrace = Window.stackTrace;
const stackTraceOn = Window.stackTraceOn;
const winRect = Window.winRect;

pub fn updateReadonlyBadges(self: *Window) void {
    for (0..self.tab_count) |tab| {
        var it = self.tab_trees[tab].iterator();
        while (it.next()) |entry| {
            // Read-only is a terminal mode; viewers have no keyboard input
            // to drop in the first place.
            const surface = entry.view.surface() orelse continue;
            surface.updateReadonlyBadge();
        }
    }
}

/// Tell every viewer's contents card that this window's activation moved
/// (T1407). The card weights its selected row by `windowIsActive` of its root,
/// read at paint time, and a child HWND never receives `WM_ACTIVATE` - so
/// without this the row kept the old weight until something unrelated
/// repainted it. Every tab, not just the active one: a hidden card that is
/// invalidated costs nothing and paints right when it is shown.
pub fn repaintViewerCardsForActivation(self: *Window) void {
    for (0..self.tab_count) |tab| {
        var it = self.tab_trees[tab].iterator();
        while (it.next()) |entry| {
            const viewer = entry.view.viewer() orelse continue;
            if (viewer.toc) |panel| panel.onActivationChanged();
        }
    }
}

/// Re-check the z-order of every layered popup this window owns — each
/// pane's banner/dim/scrollbar plus the window's own resize overlay — and
/// heal a stray `WS_EX_TOPMOST` (T142). Cheap and idempotent: a window with
/// nothing wrong pays two `GetWindowLongW` reads per popup.
pub fn healOverlayZOrders(self: *Window) void {
    // A window on its way out has no z-order worth defending, and its panes
    // are being torn down under us.
    if (self.closing) return;
    const hwnd = self.hwnd orelse return;
    for (0..self.tab_count) |tab| {
        var it = self.tab_trees[tab].iterator();
        while (it.next()) |entry| entry.view.healOverlayZOrders();
    }
    if (self.resize_overlay_hwnd) |h| w32.healOverlayZOrder(h, hwnd);
}

/// Reposition/show/hide every pane's sticky banner strip (T35). Rides the
/// dim-overlay triggers (layoutSplits, focus changes, WM_MOVE, tab switch,
/// config reload) via updateDimOverlays. Idempotent and cheap — panes
/// without a banner pay one null check.
pub fn updatePaneBanners(self: *Window) void {
    for (0..self.tab_count) |tab| {
        var it = self.tab_trees[tab].iterator();
        while (it.next()) |entry| {
            // Banners are terminal-only (`+set-banner` rejects viewers).
            const surface = entry.view.surface() orelse continue;
            // Before the overlay check: a banner just cleared leaves a band
            // to give back (T2566).
            surface.settleGridBand();
            const overlay = surface.banner_overlay orelse continue;
            surface.refreshBannerColors();
            if (self.hold_gaining_banners) switch (overlay.placeChange()) {
                .gains => {
                    self.banners_held = true;
                    continue;
                },
                .loses => self.banners_narrowed = true,
                .same => {},
            };
            overlay.updatePosition(surface.scale);
        }
    }
}

/// Stack every dimmed pane's wash over its chrome popups (T2308, T2335).
/// Only a pane whose wash is the popup pays anything, and one already in
/// order pays a short z-order walk per shown popup.
pub fn seatDimsOverChrome(self: *Window) void {
    for (0..self.tab_count) |tab| {
        var it = self.tab_trees[tab].iterator();
        while (it.next()) |entry| {
            const surface = entry.view.surface() orelse continue;
            surface.seatDimOverChrome();
        }
    }
}

/// Place one pane child as part of a layout pass, batched when the OS gave us
/// a defer batch and direct when it did not (T1031).
///
/// Batching is the difference between "this layout pass is one frame" and
/// "this layout pass is one frame per pane". `MoveWindow` per child leaves the
/// siblings at mismatched geometry for the rest of the walk and schedules a
/// separate repaint for each one, which a slow divider drag shows as the two
/// halves tearing against each other.
///
/// The fallback is not defensive noise: `BeginDeferWindowPos` allocates, and a
/// failed `DeferWindowPos` INVALIDATES the batch handle — it must not be
/// ended, and every remaining pane still has to be placed or the layout is
/// left half-applied. So a dead batch drops to `SetWindowPos`, which is
/// exactly the pre-T1031 behavior.
pub fn placePane(
    hdwp: *?w32.HDWP,
    h: w32.HWND,
    x: i32,
    y: i32,
    cx: i32,
    cy: i32,
    show: bool,
) void {
    // Only a pane that stays on show takes the pass's extra flags: one being
    // shown or hidden keeps the system's redraw of what it covers or uncovers.
    const extra: u32 = if (Window.place_extra_flags != 0 and show and w32.IsWindowVisible(h) != 0) Window.place_extra_flags else 0;
    const flags: u32 = w32.SWP_NOZORDER | w32.SWP_NOACTIVATE | extra |
        (if (show) w32.SWP_SHOWWINDOW else w32.SWP_HIDEWINDOW);
    if (Window.move_split) |w| if (hdwp.* != null) return w.tracedMove(h, x, y, cx, cy, flags);
    if (hdwp.*) |batch| {
        if (w32.DeferWindowPos(batch, h, null, x, y, cx, cy, flags)) |next| {
            hdwp.* = next;
            return;
        }
        hdwp.* = null;
    }
    _ = w32.SetWindowPos(h, null, x, y, cx, cy, flags);
}

/// Place one leaf's child window in its slot: inside the card's rim (T1831),
/// then below the rearrange header (T1530) and the sticky-banner strip
/// (T101) - the terminal starts below both, never under either. The zoomed
/// pane, the grid and the hidden stashed slots all come through here, so a
/// stashed pane is held at exactly the size it will come back at.
pub fn placeLeaf(self: *Window, hdwp: *?w32.HDWP, view: *PaneView, h: w32.HWND, slot: w32.RECT, show: bool) void {
    const r = self.leafRect(view, slot);
    // The banner's frame for its new width is rendered here, before the
    // batch moves anything (T2400): rendered in the overlay pass instead, it
    // held the divider paint back while a viewer's page already showed at
    // its new place.
    if (show) if (view.surface()) |s| if (s.banner_overlay) |b| b.prepareResize(s.scale, r.left, r.top, r.right - r.left);
    // A pane a glide drew in the tree away from its window (T2571) is drawn
    // over its window again - once the batch has moved it there, by
    // `syncLandedTreePanes`, so no frame shows it back at the old place.
    if (view.surface()) |s| if (s.tree_glide_at != null) {
        s.tree_glide_at = null;
        s.tree_glide_landing = true;
    };
    // T4083: under the commit-at-frame pre-layout a shown viewer host keeps
    // its place until the frame change, so its page is never a step ahead of
    // the frame it sits in. Its `WM_SIZE` (and the bounds sync in it) follows
    // the move, at `WM_WINDOWPOSCHANGED`.
    // T3973: a grip drag's held pass defers the terminal cards too.
    if (self.frame_defer_moves and show and (view.viewer() != null or self.frame_defer_cards) and w32.IsWindowVisible(h) != 0) {
        if (self.deferFrameMove(h, r)) return;
    }
    placePane(hdwp, h, r.left, r.top, @intCast(r.right - r.left), @intCast(r.bottom - r.top), show);
}

/// Record a viewer host's placement for `releaseFrameHold` (T4083). False
/// when the list is full; the caller then places it now, as before.
pub fn deferFrameMove(self: *Window, h: w32.HWND, r: w32.RECT) bool {
    // The pass's own flags: with no redirection surface (T2577) that is
    // `SWP_NOREDRAW`, since the desk is a composition visual that a child's
    // move uncovers as it is. Without it, the move invalidates what it
    // uncovers and `releaseFrameHold` paints that before the chrome commit.
    const flags: u32 = w32.SWP_NOZORDER | w32.SWP_NOACTIVATE | Window.place_extra_flags | w32.SWP_SHOWWINDOW;
    const m: FrameMove = .{ .hwnd = h, .x = r.left, .y = r.top, .cx = r.right - r.left, .cy = r.bottom - r.top, .flags = flags };
    for (self.frame_moves[0..self.frame_moves_len]) |*e| if (e.hwnd == h) {
        e.* = m;
        return true;
    };
    if (self.frame_moves_len >= MAX_FRAME_WAITS) return false;
    self.frame_moves[self.frame_moves_len] = m;
    self.frame_moves_len += 1;
    return true;
}

/// Make the viewer moves `deferFrameMove` held (T4083), as one batch. True
/// when any of them redraws, so what it uncovered is left to paint.
pub fn applyFrameMoves(self: *Window) bool {
    const n = self.frame_moves_len;
    self.frame_moves_len = 0;
    return moveBatch(self.frame_moves[0..n]);
}

/// Make `moves` as one batch. True when any of them redraws.
pub fn moveBatch(moves: []const FrameMove) bool {
    const n = moves.len;
    if (n == 0) return false;
    var redraw = false;
    var batch: ?w32.HDWP = w32.BeginDeferWindowPos(@intCast(n));
    for (moves) |m| {
        if (w32.IsWindow(m.hwnd) == 0) continue;
        if (m.flags & w32.SWP_NOREDRAW == 0) redraw = true;
        placePaneFlags(&batch, m.hwnd, m.x, m.y, m.cx, m.cy, m.flags);
    }
    if (batch) |b| _ = w32.EndDeferWindowPos(b);
    return redraw;
}

pub fn placePaneFlags(hdwp: *?w32.HDWP, h: w32.HWND, x: i32, y: i32, cx: i32, cy: i32, flags: u32) void {
    if (hdwp.*) |batch| {
        if (w32.DeferWindowPos(batch, h, null, x, y, cx, cy, flags)) |next| {
            hdwp.* = next;
            return;
        }
        hdwp.* = null;
    }
    _ = w32.SetWindowPos(h, null, x, y, cx, cy, flags);
}

/// After a layout pass (T2571): every pane `placeLeaf` took off a glide's
/// tree placement follows its window, now that the window is there. One
/// whose window moved has already followed on `WM_WINDOWPOSCHANGED`; one
/// whose window was already in place has not, and is synced here.
pub fn syncLandedTreePanes(self: *Window) void {
    for (0..self.tab_count) |tab| {
        var it = self.tab_trees[tab].iterator();
        while (it.next()) |entry| {
            const s = entry.view.surface() orelse continue;
            if (!s.tree_glide_landing) continue;
            s.tree_glide_landing = false;
            if (s.tree_visual != null) s.syncTreeVisual();
        }
    }
}

/// Whether any pane of the active tab is drawn by a glide away from its
/// window (T2571).
pub fn treeGlideUnlanded(self: *Window) bool {
    if (self.tab_count == 0) return false;
    var it = self.tab_trees[self.active_tab].iterator();
    while (it.next()) |entry| {
        if (entry.view.surface()) |s| if (s.tree_glide_at != null) return true;
    }
    return false;
}

/// Where `placeLeaf` puts `view`'s child window for card `slot`.
pub fn leafRect(self: *Window, view: *PaneView, slot: w32.RECT) w32.RECT {
    return self.leafRectWith(view, slot, true);
}

/// `leafRect` for a rect `view`'s window is NOT being placed at: a glide's
/// card, or where a glide will land (T3987). Same geometry, with the banner
/// band the pane's own placement last committed. Measured at the card
/// instead, a folding pane's banner re-wrapped to its shrinking card on every
/// tick, the grid band jumped (156 -> 234 -> 312 px), and the pane - hidden
/// under its strip face, its window held at its old size - reflowed and then
/// waited out a whole frame timeout for a present it could never show: an
/// 18.9 ms tick and 69% of the glide's frames skipped.
pub fn cardLeafRect(self: *Window, view: *PaneView, slot: w32.RECT) w32.RECT {
    return self.leafRectWith(view, slot, false);
}

pub fn leafRectWith(self: *Window, view: *PaneView, slot: w32.RECT, commit: bool) w32.RECT {
    const inner = self.cardInner(slot);
    const header = self.rearrangeHeaderInset(slot);
    const top = inner.top + header;
    const avail = @max(inner.bottom - top, 1);
    // Only a placement measures (and so commits) the banner band; a query
    // against any other rect reads the band the window already has.
    const inset = if (commit)
        view.bannerLayoutInset(inner.right - inner.left, avail)
    else
        view.bannerCommittedInset();
    // On the composition path the window spans the band and its grid starts
    // below it (T2566), so the window is only moved down where it does not.
    const off = view.bannerWindowOffset(inset);
    const w = @max(inner.right - inner.left, 1);
    const ht = @max(avail - off, 1);
    return .{ .left = inner.left, .top = top + off, .right = inner.left + w, .bottom = top + off + ht };
}

/// How much of a sliding pane's window shows (T2187), in the window's own
/// coordinates: mid-slide a pane that changes size is held at its old size,
/// and its card - already at the new size - is what is seen of it. A pane
/// going into or out of its strip (T2287) is pinned to its card's far edge,
/// so its cut can start inside the window. `window` is where the pane's
/// window is, in client pixels. Null when `view` is not sliding, or its
/// window lies inside its card.
pub fn slideClip(self: *Window, view: *PaneView, window: pane_stack_grid.PxRect) ?pane_stack_grid.PxRect {
    const card = self.stackSlideCardRect(pane_stack_grid.viewId(view)) orelse return null;
    const r = self.cardLeafRect(view, winRect(card));
    return pane_stack_slide.clip(window, .{ .left = r.left, .top = r.top, .right = r.right, .bottom = r.bottom });
}

/// Where `view`'s pane is drawn, in `parent`'s client pixels: its child
/// window, or - mid-glide in the composition tree (T2571) - where its visual
/// is while the window stays put.
pub fn paneClientRect(parent: w32.HWND, view: *PaneView, h: w32.HWND) ?pane_stack_grid.PxRect {
    if (view.surface()) |sf| if (sf.tree_glide_at) |g| return .{ .left = g.left, .top = g.top, .right = g.right, .bottom = g.bottom };
    return childClientRect(parent, h);
}

/// Where a card region is cut for `view` (T2516): `paneClientRect`, unless
/// the pass is holding the pane's move for the frame change (T4083) - then
/// the rect it is about to be moved to. The cut runs before
/// `releaseFrameHold` makes that move, and read off the window it was a
/// step stale: after the last step of an edge drag nothing cut it again, so
/// a grown viewer kept a region that clipped its new right edge (the bar
/// stopped ~6 px short of the page, filmed 2026-12-11).
pub fn regionPlanRect(self: *const Window, parent: w32.HWND, view: *PaneView, h: w32.HWND) ?pane_stack_grid.PxRect {
    if (heldMoveRect(self.frame_moves[0..self.frame_moves_len], h)) |r| return r;
    return paneClientRect(parent, view, h);
}

/// The rect `moves` holds for `h`, in its parent's client pixels, or null.
/// Pure, so the lookup is testable without a window.
pub fn heldMoveRect(moves: []const FrameMove, h: w32.HWND) ?pane_stack_grid.PxRect {
    for (moves) |m| if (m.hwnd == h) return .{ .left = m.x, .top = m.y, .right = m.x + m.cx, .bottom = m.y + m.cy };
    return null;
}

test "T2516: a held viewer move is where its card region is cut" {
    const a: w32.HWND = @ptrFromInt(0x1000);
    const b: w32.HWND = @ptrFromInt(0x2000);
    const moves = [_]FrameMove{
        .{ .hwnd = a, .x = 10, .y = 20, .cx = 300, .cy = 400, .flags = 0 },
        .{ .hwnd = b, .x = 738, .y = 92, .cx = 630, .cy = 685, .flags = 0 },
    };
    const r = heldMoveRect(&moves, b).?;
    try std.testing.expectEqual(@as(i32, 738), r.left);
    try std.testing.expectEqual(@as(i32, 1368), r.right);
    try std.testing.expectEqual(@as(i32, 777), r.bottom);
    try std.testing.expect(heldMoveRect(moves[0..1], b) == null);
    try std.testing.expect(heldMoveRect(&.{}, a) == null);
}

/// Whether a composition-hosted viewer's new card shape waits for its held
/// move (T4419), as its region already does (T2516). The plan cuts the shape
/// at the rect the host is ABOUT to take, and placing it now clips the page
/// to that rect while the host - and the GDI address bar beside the page -
/// still sit at the old one: on a shrink drag the page then reached the
/// screen a step short of its own bar (pageR = barR - 6 on every repeat frame,
/// filmed 2026-12-20). The owed cut after the move places it with the host.
/// Only a shape that cuts an edge IN waits: the page's clip is the host's
/// rect cut to the shape, so a shape that only grows changes nothing until
/// the host grows too, and placing it early is what lets the moved host's
/// own placement clip to the new size at once. Held on a grow, the first
/// placement at the new size clipped to the old shape and showed the flat
/// background beside the page (right-grow 3, left-grow 5 bad frames in the
/// same film). Pure, so the rule is testable without a window.
pub fn compShapeWaits(move_held: bool, current: comp_tree.Shape, next: comp_tree.Shape) bool {
    if (!move_held or std.meta.eql(current, next)) return false;
    // Null is the whole window: nothing to cut in to it, everything from it.
    const n = next.rect orelse return false;
    const c = current.rect orelse return true;
    return n.left > c.left or n.top > c.top or n.right < c.right or n.bottom < c.bottom;
}

test "T4419: a held viewer's new card shape waits for its move" {
    const old: comp_tree.Shape = .{ .rect = .{ .left = 0, .top = 0, .right = 630, .bottom = 685 } };
    const next: comp_tree.Shape = .{ .rect = .{ .left = 0, .top = 0, .right = 624, .bottom = 685 } };
    try std.testing.expect(compShapeWaits(true, old, next));
    // Not held: the shape is the host's own at once, as before.
    try std.testing.expect(!compShapeWaits(false, old, next));
    // Held but unchanged: nothing is owed.
    try std.testing.expect(!compShapeWaits(true, next, next));
    // A grow is placed at once: the host still clips it.
    try std.testing.expect(!compShapeWaits(true, next, old));
    // A left-edge shrink cuts the left edge in.
    const left_in: comp_tree.Shape = .{ .rect = .{ .left = 6, .top = 0, .right = 630, .bottom = 685 } };
    try std.testing.expect(compShapeWaits(true, old, left_in));
    // A corner drag that shrinks one edge and grows another waits.
    const mixed: comp_tree.Shape = .{ .rect = .{ .left = 0, .top = 0, .right = 624, .bottom = 700 } };
    try std.testing.expect(compShapeWaits(true, old, mixed));
    // The whole window contains anything; anything cuts the whole window in.
    try std.testing.expect(!compShapeWaits(true, old, .{}));
    try std.testing.expect(compShapeWaits(true, .{}, old));
    // A corner-radius change alone is placed at once.
    const rounder: comp_tree.Shape = .{ .rect = old.rect, .radius = 8 };
    try std.testing.expect(!compShapeWaits(true, old, rounder));
}

/// A pane child's window rect in `parent`'s client pixels.
pub fn childClientRect(parent: w32.HWND, h: w32.HWND) ?pane_stack_grid.PxRect {
    var wr: w32.RECT = undefined;
    if (w32.GetWindowRect(h, &wr) == 0) return null;
    var pt: w32.POINT = .{ .x = wr.left, .y = wr.top };
    _ = w32.ScreenToClient(parent, &pt);
    return .{ .left = pt.x, .top = pt.y, .right = pt.x + (wr.right - wr.left), .bottom = pt.y + (wr.bottom - wr.top) };
}

/// A card region's identity (`PaneView.card_region_key`): what it cuts, in
/// which style. Never 0, which is "no region".
pub fn cardRegionKey(flat: bool, cut: pane_stack_grid.PxRect, square_top: bool) u64 {
    var hasher = std.hash.Wyhash.init(0);
    std.hash.autoHash(&hasher, .{ flat, cut.left, cut.top, cut.right, cut.bottom, square_top });
    return hasher.final() | 1;
}

/// Cut every pane's card region for the size the batch just gave it, BEFORE
/// the desk paint that follows (T1906) - which is what lets the cut skip the
/// redraw. Timed into the drag line's `cards` term.
pub fn cutCardRegions(self: *Window) void {
    var t = if (self.drag_perf_on) std.time.Timer.start() catch null else null;
    // Only the elevated style paints a desk round the panes; a flat pass
    // that drops a region it no longer wants still needs the redraw.
    const elevated = self.applied_pane_style == .elevated;
    self.applyCardRegions(elevated, if (elevated) .desk_paints_next else .redraw);
    if (t) |*tt| self.frame_cards_us +|= tt.read() / std.time.ns_per_us;
}

/// Set only while `cutOwedCardRegions` runs. UI thread only.
var owed_cut_running = false;

/// The cut a held viewer move owes (T2516), made by `releaseFrameHold` once
/// the move has landed. It runs after the layout pass, still inside the size
/// loop. So a tree terminal's region stays as it is until the drag ends
/// (T2593), as it does in the pass. Cut here, the grown child window showed
/// black beside the terminal's old-size picture whenever the new picture
/// missed the frame change's compose (T4511: the `black=6` repeat frames).
pub fn cutOwedCardRegions(self: *Window) void {
    owed_cut_running = true;
    defer owed_cut_running = false;
    self.cutCardRegions();
}

/// Whether `applyCardRegions` asks the system to redraw what a region change
/// exposed (T1906). `.redraw` is the self-contained shape. `.desk_paints_next`
/// is for a layout pass that paints the desk through `GetDC` straight after:
/// `WS_CLIPCHILDREN` clips that paint by the regions as they now stand, so the
/// corners a region just gave back to the parent are painted by it, and the
/// pane's own pixels come from the frame its resize is already waiting on.
/// The redraw is not free on a GL child - about 20 ms a pane in Debug, which
/// was two thirds of an elevated divider drag's mouse move.
pub const CardRedraw = enum { redraw, desk_paints_next };

/// Clip every visible pane child of the active tab to its card's rounded
/// shape (T1831), or give every child back its plain rectangle.
///
/// Only the corners that ARE card corners are rounded: a pane with a header
/// or a banner above it starts below the card's top edge, so its top corners
/// are square and the band above carries the curve. The window's desk paint
/// supplies the antialiased edge; see `pane_elevation.zig` for why the
/// region's staircase can never show.
///
/// `SetWindowRgn` is a window-manager transaction, so a pane whose region is
/// already the right one is left alone - a divider drag re-runs this every
/// frame, and most panes do not change size on most frames.
pub fn applyCardRegions(self: *Window, elevated: bool, redraw: CardRedraw) void {
    if (self.tab_count == 0) return;
    const parent = self.hwnd orelse return;
    var slots: [MAX_DRAG_NODES]PaneSlot = undefined;
    const n = if (elevated) self.deskSlots(&slots) else 0;
    const d = 2 * pane_elevation.childRadiusPx(self.scale);
    // Glass panes put their banner strips on the desk too (T1884).
    const banner_glass = if (elevated) self.bannerGlass() else null;
    // A tree pane's region waits for the drag to end (T2593); the key stays
    // stale, so `WM_EXITSIZEMOVE`'s cut finds it changed.
    const defer_tree = !resize_paint.liveTreeRegions() and
        resize_paint.deferRegionCut(self.noredir, self.in_size_loop, self.in_live_layout or owed_cut_running, true);
    for (0..self.tab_count) |tab| {
        var it = self.tab_trees[tab].iterator();
        while (it.next()) |entry| {
            const h = entry.view.hwnd() orelse continue;
            const plan = self.cardRegionPlan(parent, slots[0..n], tab, entry.view, h, elevated, d);
            const key = plan.key;
            const cut = plan.cut;
            if (entry.view.surface()) |s| {
                s.setBannerCardCorner(plan.banner_corner);
                s.setBannerGlass(banner_glass);
                s.setBannerNested(elevated);
                // A region does not clip a tree pane's visual, so the visual
                // takes the same shape now (T2570), drag or no drag.
                s.setTreeShape(plan.treeShape(d));
                // Arriving in a switch, its window stays cut to nothing until
                // its picture is up (T4675); the key is stale, so the lift cuts.
                if (entry.view.veil.on()) {
                    entry.view.card_region_cut = null;
                    entry.view.card_region_shown = plan.shown;
                    continue;
                }
                if (defer_tree and s.tree_visual != null) {
                    if (resizeTraceOn() and entry.view.card_region_key != key)
                        resize_trace.line("resize trace region-deferred hwnd={x}", .{@intFromPtr(h)});
                    continue;
                }
            } else if (entry.view.viewer()) |vp| {
                // A composition-hosted page is a visual too (T4086): the
                // region clips the host, never the page's container.
                const shape = plan.treeShape(d);
                // Its move held (T4083), the shape waits with the region
                // (T4419): the owed cut after the move places it.
                if (compShapeWaits(heldMoveRect(self.frame_moves[0..self.frame_moves_len], h) != null, vp.comp_shape, shape)) {
                    if (resizeTraceOn()) {
                        const z: comp_tree.Rect = .{ .left = -1, .top = -1, .right = -1, .bottom = -1 };
                        const cr = vp.comp_shape.rect orelse z;
                        const nr = shape.rect orelse z;
                        resize_trace.line("resize trace viewer-shape-held hwnd={x} from={d},{d},{d},{d} to={d},{d},{d},{d}", .{ @intFromPtr(h), cr.left, cr.top, cr.right, cr.bottom, nr.left, nr.top, nr.right, nr.bottom });
                    }
                    self.frame_region_owed = true;
                    continue;
                }
                vp.setCompShape(shape);
                // Arriving in a switch, as a terminal's above (T4675).
                if (entry.view.veil.on()) {
                    entry.view.card_region_cut = null;
                    entry.view.card_region_shown = plan.shown;
                    continue;
                }
                // Its host is a plain child window, which composes BLACK
                // wherever the page's container does not cover it (T4511).
                // A grow drag's host lands a compose before the commit that
                // widens the page, so a region cut mid-drag (the owed cut
                // after a held move included) shows a black strip beside the
                // card. Like a tree pane's (T2593), the host keeps its old
                // region until WM_EXITSIZEMOVE, and the desk shows there.
                if (defer_tree and vp.comp_visual != null) {
                    if (resizeTraceOn() and entry.view.card_region_key != plan.key)
                        resize_trace.line("resize trace region-deferred hwnd={x} viewer=1", .{@intFromPtr(h)});
                    continue;
                }
            }
            if (entry.view.surface()) |s| if (s.tree_glide_at) |g| {
                self.cutGlideTreeRegion(parent, entry.view, h, plan, g, d);
                continue;
            };
            if (entry.view.card_region_key == key) continue;
            // A viewer whose move waits for the frame change (T4083) keeps
            // its region until then too (T2516): a region takes effect at
            // once, so cut now it clipped the still-unmoved host to its new
            // size a frame early - the shrink drags' bar a step short.
            if (heldMoveRect(self.frame_moves[0..self.frame_moves_len], h) != null) {
                self.frame_region_owed = true;
                continue;
            }
            const hold = self.dragRegionHold(entry.view, cut == null and key != 0);
            if (hold == .own_visual and self.holdOnOwnVisual(entry.view, h, plan, d)) continue;
            if (hold == .tree) {
                // The visual already has this shape (setTreeShape above); the
                // window keeps its old region and the stale key makes the
                // end-of-drag pass cut it (T2932). The bookkeeping the banner
                // strip reads follows every frame, as a glide's does.
                entry.view.card_region_cut = null;
                entry.view.card_region_shown = plan.shown;
                if (!self.drag_region_held) log.debug("pane drag region held", .{});
                self.drag_region_held = true;
                continue;
            }
            entry.view.card_region_key = key;
            const prev_cut = entry.view.card_region_cut;
            entry.view.card_region_cut = cut;
            entry.view.card_region_shown = if (key == 0) null else cut orelse plan.shown;
            if (key == 0) {
                _ = setPaneRgnTraced(h, null, redraw == .redraw, .clear);
                continue;
            }
            if (cut) |c| {
                const rect_rgn = w32.CreateRectRgn(c.left, c.top, c.right, c.bottom) orelse continue;
                // A fold re-cuts the pane going into its strip on every frame
                // of the glide (T2415). Redrawn, each cut was a GL repaint of
                // a pane whose content had not changed - the T1906 cost, per
                // frame - and the layout pass's own paint already covers what
                // the cut gave back. Only a cut that grows has pixels to draw.
                // Nor does a hidden one, whose face carries it (T2485 D14: the
                // pass after a fold's face takes over puts the pane back where
                // its glide has it, out from under the pull that held it
                // inside its card); showing it again paints it whole.
                const visible = w32.GetWindowLongW(h, w32.GWL_STYLE) & w32.WS_VISIBLE_STYLE != 0;
                const repaint = redraw == .redraw and visible and pane_stack_slide.cutNeedsRedraw(prev_cut, c);
                // The acceptance oracle (stack-fold-slide.ps1 F14).
                log.debug("stack cut redraw={d} width={d}", .{ @intFromBool(repaint), c.width() });
                if (setPaneRgnTraced(h, rect_rgn, repaint, .rect) == 0) _ = w32.DeleteObject(rect_rgn);
                continue;
            }
            const rgn = createCardRegion(plan, d) orelse continue;
            // The system owns the region from here; it is never deleted.
            if (setPaneRgnTraced(h, rgn, redraw == .redraw, .card) == 0) _ = w32.DeleteObject(rgn);
        }
    }
}

/// What a traced region cut was (T2874), for the `stack trace rgn` line.
pub const RgnCutKind = enum { clear, rect, card, glide };

/// `SetWindowRgn` on a pane child, stamped into the stack trace (T2874): the
/// pane, the shape, and the QPC span of the call, so a tick whose `cards_us`
/// stalls names the pane and lines up against that pane's renderer presents
/// (`stack trace present ... began=`) on the same clock. Returns what
/// `SetWindowRgn` returned; on 0 the caller still owns `rgn`.
pub fn setPaneRgnTraced(h: w32.HWND, rgn: ?*anyopaque, redraw: bool, kind: RgnCutKind) i32 {
    if (!stackTraceOn()) return w32.SetWindowRgn(h, rgn, @intFromBool(redraw));
    var t0: i64 = 0;
    var t1: i64 = 0;
    var c0: u64 = 0;
    var c1: u64 = 0;
    Window.rgn_probe = .{ .active = true };
    _ = w32.QueryThreadCycleTime(w32.GetCurrentThread(), &c0);
    _ = w32.QueryPerformanceCounter(&t0);
    const r = w32.SetWindowRgn(h, rgn, @intFromBool(redraw));
    _ = w32.QueryPerformanceCounter(&t1);
    _ = w32.QueryThreadCycleTime(w32.GetCurrentThread(), &c1);
    Window.rgn_probe.active = false;
    // `cycles` is what the UI thread itself ran (user + kernel): a stall with
    // few cycles was spent blocked or descheduled, not computing.
    stackTrace("stack trace rgn hwnd={x} kind={s} redraw={d} qpc={d} end={d} proc_qpc={d} msgs={d} max_msg={x} max_qpc={d} cycles={d}", .{
        @intFromPtr(h),       @tagName(kind),     @intFromBool(redraw), t0,                  t1,
        Window.rgn_probe.proc_ticks, Window.rgn_probe.messages, Window.rgn_probe.max_msg,    Window.rgn_probe.max_ticks, c1 -% c0,
    });
    return r;
}

test "T2874: the region-cut probe sums the pane's messages and keeps the slowest" {
    const saved = Window.rgn_probe;
    defer Window.rgn_probe = saved;
    Window.rgn_probe = .{ .active = true };
    Window.rgn_probe.note(0x46, 5);
    Window.rgn_probe.note(0x83, 40);
    Window.rgn_probe.note(0x47, 7);
    try std.testing.expectEqual(@as(i64, 52), Window.rgn_probe.proc_ticks);
    try std.testing.expectEqual(@as(u32, 3), Window.rgn_probe.messages);
    try std.testing.expectEqual(@as(u32, 0x83), Window.rgn_probe.max_msg);
    try std.testing.expectEqual(@as(i64, 40), Window.rgn_probe.max_ticks);
}

/// The region `applyCardRegions` gives one pane, worked out without applying
/// it - so a strip face committed before the cut (T2485 D15 i) is cut to the
/// shape its pane is about to get rather than the one it had last pass.
pub const CardRegionPlan = struct {
    /// `cardRegionKey`, or 0 for no region.
    key: u64 = 0,
    /// What of the window the rounded card region covers, in its own
    /// coordinates: all of it, or (mid-slide) the part in its card.
    shown: pane_stack_grid.PxRect = .{ .left = 0, .top = 0, .right = 0, .bottom = 0 },
    square_top: bool = false,
    /// A banner with no header above it is the card's top, so its strip
    /// takes the card's top corners (T1851).
    banner_corner: i32 = 0,
    /// Mid-slide, a pane held bigger than its card is cut to the card in
    /// either style (T2187), so it never covers a pane sliding in.
    cut: ?pane_stack_grid.PxRect = null,

    /// The same shape for a pane's tree visual (T2570): `createCardRegion`'s
    /// cut or rounded rect, `d` being the corner's diameter.
    fn treeShape(plan: CardRegionPlan, d: i32) comp_tree.Shape {
        if (plan.key == 0) return .{};
        if (plan.cut) |c| return .{ .rect = .{ .left = c.left, .top = c.top, .right = c.right, .bottom = c.bottom } };
        const s = plan.shown;
        return .{
            .rect = .{ .left = s.left, .top = s.top, .right = s.right, .bottom = s.bottom },
            .radius = @as(f32, @floatFromInt(d)) / 2,
            .square_top = plan.square_top,
        };
    }
};

pub fn cardRegionPlan(
    self: *Window,
    parent: w32.HWND,
    slots: []const PaneSlot,
    tab: usize,
    view: *PaneView,
    h: w32.HWND,
    elevated: bool,
    d: i32,
) CardRegionPlan {
    var plan: CardRegionPlan = .{};
    // Only a pane the grid placed in a card is in `slots`; a stashed,
    // hidden-by-zoom or other-tab pane keeps (or gets back) no region.
    for (slots) |slot| {
        if (slot.view != view) continue;
        if (self.rearrangeHeaderInset(slot.rect) == 0) plan.banner_corner = d;
        const at = self.regionPlanRect(parent, view, h) orelse break;
        plan.shown = .{ .left = 0, .top = 0, .right = at.width(), .bottom = at.height() };
        if (tab == self.active_tab) if (self.slideClip(view, at)) |c| {
            plan.shown = c;
        };
        // A header or banner above the pane: the band carries the card's top
        // curve, the pane's own top corners stay square.
        plan.square_top = at.top + plan.shown.top > self.cardInner(slot.rect).top;
        plan.key = cardRegionKey(false, plan.shown, plan.square_top);
        break;
    }
    if (!elevated and tab == self.active_tab) {
        if (self.regionPlanRect(parent, view, h)) |at| {
            plan.cut = self.slideClip(view, at);
            if (plan.cut) |c| plan.key = cardRegionKey(true, c, false);
        }
    }
    return plan;
}

/// A new region for `plan` (null for none): the plain cut, else the card's
/// rounded rect. The caller owns it until `SetWindowRgn` takes it.
pub fn createCardRegion(plan: CardRegionPlan, d: i32) ?*anyopaque {
    if (plan.key == 0) return null;
    if (plan.cut) |c| return w32.CreateRectRgn(c.left, c.top, c.right, c.bottom);
    const shown = plan.shown;
    // Square top: the rounded rect starts a whole corner ABOVE what shows, so
    // its top corners fall outside it.
    const top: i32 = if (plan.square_top) shown.top - d else shown.top;
    return w32.CreateRoundRectRgn(shown.left, top, shown.right + 1, shown.bottom + 1, d, d);
}

/// The region of a pane whose visual the glide moves while its window stays
/// put (T2571): the card shape where the VISUAL is, moved into the window's
/// own coordinates. The window paints nothing itself; what its region decides
/// is what the desk paint under it is clipped out of, so the desk fills
/// exactly what the visual has left and nothing the visual still covers.
///
/// That is the only thing the cut is for, so it is made only while the desk
/// is painted through the window's DC (T2826). With the desk on the chrome
/// host's visual nothing is clipped by it, and the key - which moves with the
/// visual's offset - made it a `SetWindowRgn` per gliding pane per frame on
/// the window thread. The bookkeeping above it still follows every frame;
/// the window keeps the region it had, and is cut once when `placeLeaf` lands
/// it (`glide_region_pending` never matches a real key).
pub fn cutGlideTreeRegion(
    self: *Window,
    parent: w32.HWND,
    view: *PaneView,
    h: w32.HWND,
    plan: CardRegionPlan,
    at: w32.RECT,
    d: i32,
) void {
    // The plan is in the visual's coordinates, as the visual's own clip is.
    view.card_region_cut = plan.cut;
    view.card_region_shown = if (plan.key == 0) null else plan.cut orelse plan.shown;
    if (self.glideRegionIdle(view)) {
        if (view.card_region_key != glide_region_pending) {
            view.card_region_key = glide_region_pending;
            // The acceptance oracle counts these (T2826): one per pane per glide.
            log.debug("pane glide region held hwnd={x}", .{@intFromPtr(h)});
        }
        return;
    }
    const real = childClientRect(parent, h) orelse return;
    const dx = at.left - real.left;
    const dy = at.top - real.top;
    var hasher = std.hash.Wyhash.init(2);
    std.hash.autoHash(&hasher, .{ plan.key, dx, dy, at.right - at.left, at.bottom - at.top });
    const key = hasher.final() | 1;
    if (view.card_region_key == key) return;
    view.card_region_key = key;
    const rgn = (if (plan.key != 0)
        createCardRegion(plan, d)
    else
        w32.CreateRectRgn(0, 0, at.right - at.left, at.bottom - at.top)) orelse return;
    _ = w32.OffsetRgn(rgn, dx, dy);
    // The acceptance oracle counts these (T2826).
    log.debug("pane glide region cut hwnd={x}", .{@intFromPtr(h)});
    if (setPaneRgnTraced(h, rgn, false, .glide) == 0) _ = w32.DeleteObject(rgn);
}

/// `PaneView.card_region_key` for a gliding pane whose window kept its region
/// (T2826). Even, so no `cardRegionKey` (always odd) ever equals it, and the
/// landing's pass always cuts.
pub const glide_region_pending: u64 = 2;

/// Whether a gliding pane's window region clips nothing anyone paints
/// (T2826): its visual draws the pane, and the desk goes to the chrome host's
/// visual rather than through the window's DC. `GHOZTTY_GLIDE_REGION_CUT=1`
/// cuts it every frame as before, the A/B for the drag line's `cards` term.
pub fn glideRegionIdle(self: *Window, view: *PaneView) bool {
    if (glideRegionCutForced()) return false;
    const s = view.surface() orelse return false;
    if (s.tree_visual == null) return false;
    if (self.desk_printing) return false;
    const host = if (self.chrome_host) |*hh| hh else return false;
    return host.deskLive();
}

/// Whether a divider drag leaves `view`'s window region alone this pass
/// (T2932; `resize_paint.holdDragRegion`). `GHOZTTY_DRAG_REGION_CUT=1` cuts
/// it every frame as before, the A/B for the drag line's `cards` term.
pub fn dragRegionHold(self: *Window, view: *PaneView, card_shape: bool) resize_paint.DragRegionHold {
    if (dragRegionCutForced()) return .cut;
    const s = view.surface();
    const p: resize_paint.DragRegionPane = .{
        // The glide the drag leaves settling stays held too (T2874).
        .dragging = resize_paint.dragRegionGesture(self.dragging_split, self.drag_region_held, self.stack_slide != null),
        .in_tree = if (s) |sf| sf.tree_visual != null else false,
        .desk_on_visual = if (self.chrome_host) |*hh| hh.deskLive() else false,
        .desk_printing = self.desk_printing,
        .card_shape = card_shape,
        // Whether the visual can take the clip is `setDragCardClip`'s answer
        // (no published swap-chain visual: the region is cut as before).
        .own_visual_clip = dragCardClipOn(),
    };
    const hold = resize_paint.dragRegionHold(p);
    // Why a drag frame still cut (T2932): the oracle for the hold.
    if (hold == .cut and p.dragging and stackTraceOn())
        stackTrace("stack trace rgn-cut-in-drag tree={d} desk_visual={d} printing={d} card={d} own_clip={d}", .{
            @intFromBool(p.in_tree),    @intFromBool(p.desk_on_visual), @intFromBool(p.desk_printing),
            @intFromBool(p.card_shape), @intFromBool(p.own_visual_clip),
        });
    return hold;
}

/// The default path's drag hold (T2933): the pane's own swap-chain visual
/// takes the card shape, and its window gives up its region once for the
/// rest of the drag - a held region would clip a growing pane's new edge. The
/// desk goes under the visual's corners after the desk paint
/// (`paintDragCardCorners`). False: the visual could not take the clip, and
/// the caller cuts the region as before.
pub fn holdOnOwnVisual(self: *Window, view: *PaneView, h: w32.HWND, plan: CardRegionPlan, d: i32) bool {
    const s = view.surface() orelse return false;
    // The clip goes on before the region comes off, so no frame shows the
    // swap chain's square corners.
    if (!s.setDragCardClip(plan.treeShape(d))) return false;
    if (view.card_region_key != glide_region_pending) {
        // A key no real cut ever has, so the end-of-drag pass cuts again.
        view.card_region_key = glide_region_pending;
        _ = setPaneRgnTraced(h, null, false, .clear);
        // The acceptance oracle counts these: one per pane per drag.
        log.debug("pane drag region onto its visual hwnd={x}", .{@intFromPtr(h)});
    }
    view.card_region_cut = null;
    view.card_region_shown = plan.shown;
    self.drag_region_held = true;
    self.drag_card_clips = true;
    return true;
}

/// Lay the desk under the cut-away corners of every pane whose drag clip is
/// on (T2933), through the pane's own DC: the swap-chain visual is composed
/// over the pane window's own pixels, so those are what show where the clip
/// cut it away - and with `WS_CLIPCHILDREN` no window paint reaches them.
/// `area` is where the desk's picture sits in the window.
pub fn paintDragCardCorners(self: *Window, area: w32.RECT) void {
    if (!self.drag_card_clips or self.tab_count == 0) return;
    const parent = self.hwnd orelse return;
    const r = pane_elevation.childRadiusPx(self.scale);
    var it = self.tab_trees[self.active_tab].iterator();
    var n: usize = 0;
    while (it.next()) |entry| {
        const s = entry.view.surface() orelse continue;
        if (!s.drag_card_clip.on) continue;
        const h = entry.view.hwnd() orelse continue;
        const shown = entry.view.card_region_shown orelse continue;
        const at = childClientRect(parent, h) orelse continue;
        var sq: [4][4]i32 = undefined;
        const k = resize_paint.cardCornerSquares(shown.width(), shown.height(), r, s.drag_card_clip.last_square_top, &sq);
        var rects: [4]busy_light.Rect = undefined;
        for (sq[0..k], 0..) |q, i| {
            // Pane pixels -> the desk's own pixels.
            const ox = at.left + shown.left - area.left;
            const oy = at.top + shown.top - area.top;
            rects[i] = .{ .left = q[0] + ox, .top = q[1] + oy, .right = q[2] + ox, .bottom = q[3] + oy };
        }
        const dc = w32.GetDC(h) orelse continue;
        defer _ = w32.ReleaseDC(h, dc);
        self.pane_desk.blitRects(dc, area.left - at.left, area.top - at.top, rects[0..k]);
        n += 1;
    }
    if (stackTraceOn()) stackTrace("stack trace drag card corners n={d}", .{n});
}

/// Take the drag's clip off every pane's own visual (T2933), once their
/// window regions are cut again.
/// Cut the card regions a divider drag held (T2932), once, at the size the
/// drag - or the glide it left settling (T2874) - left them. A tree pane's
/// visual carried the shape throughout and the desk is a visual, so those
/// regions owe no redraw. A default-path pane's region came off for the drag
/// (T2933): the corners it gives back are the window's again, so they are
/// redrawn, and only then does the visual's clip come off.
pub fn releaseDragRegions(self: *Window) void {
    if (!self.drag_region_held) return;
    self.drag_region_held = false;
    log.debug("pane drag region cut at end", .{});
    const own = self.drag_card_clips;
    self.applyCardRegions(self.applied_pane_style == .elevated, if (own) .redraw else .desk_paints_next);
    if (own) self.clearDragCardClips();
}

pub fn clearDragCardClips(self: *Window) void {
    self.drag_card_clips = false;
    for (0..self.tab_count) |tab| {
        var it = self.tab_trees[tab].iterator();
        while (it.next()) |entry| if (entry.view.surface()) |s| s.clearDragCardClip();
    }
}

/// `GHOZTTY_DRAG_CARD_CLIP=1` turns the default path's drag hold on (T2933).
/// Off by default until a mid-drag frame has been seen on the real desktop:
/// the clip is a composition commit and the corner fill a GDI blit, and
/// neither is in the window manager's transaction with the move.
pub var drag_card_clip_on: ?bool = null;
pub fn dragCardClipOn() bool {
    if (drag_card_clip_on) |v| return v;
    const v = std.process.hasNonEmptyEnvVarConstant("GHOZTTY_DRAG_CARD_CLIP");
    drag_card_clip_on = v;
    return v;
}

pub var drag_region_cut_forced: ?bool = null;
pub fn dragRegionCutForced() bool {
    if (drag_region_cut_forced) |v| return v;
    const v = std.process.hasNonEmptyEnvVarConstant("GHOZTTY_DRAG_REGION_CUT");
    drag_region_cut_forced = v;
    return v;
}

pub var glide_region_cut_forced: ?bool = null;
pub fn glideRegionCutForced() bool {
    if (glide_region_cut_forced) |v| return v;
    const v = std.process.hasNonEmptyEnvVarConstant("GHOZTTY_GLIDE_REGION_CUT");
    glide_region_cut_forced = v;
    return v;
}

/// The region the next `cutCardRegions` gives `view`'s window, for a strip
/// face committed ahead of it (T2485 D15 i). Null when the pane gets none.
pub fn plannedCardRegion(self: *Window, view: *PaneView, h: w32.HWND) ?*anyopaque {
    const parent = self.hwnd orelse return null;
    const elevated = self.applied_pane_style == .elevated;
    var slots: [MAX_DRAG_NODES]PaneSlot = undefined;
    const n = if (elevated) self.deskSlots(&slots) else 0;
    const d = 2 * pane_elevation.childRadiusPx(self.scale);
    return createCardRegion(self.cardRegionPlan(parent, slots[0..n], self.active_tab, view, h, elevated, d), d);
}
