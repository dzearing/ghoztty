const Window = @import("Window.zig");

const std = @import("std");
const App = @import("App.zig");
const Surface = @import("Surface.zig");
const PaneView = @import("PaneView.zig");
const ViewerPane = @import("ViewerPane.zig");
const SplitTree = @import("../../datastruct/split_tree.zig").SplitTree;
const pane_stash = @import("pane_stash.zig");
const pane_sidebar = @import("pane_sidebar.zig");
const strip_close = @import("strip_close.zig");
const terminal = @import("../../terminal/main.zig");
const w32 = @import("win32.zig");
const FrameClock = @import("FrameClock.zig");
const chrome_comp = @import("chrome_comp.zig");
const split_geometry = @import("split_geometry.zig");
const pane_stack_grid = @import("pane_stack_grid.zig");
const split_resize = @import("split_resize.zig");
const comp_drag = @import("comp_drag.zig");
const CompDragThread = @import("CompDragThread.zig");
const commit_coherence = @import("commit_coherence.zig");
const lab_plant = @import("lab_plant.zig");
const chrome_fanout = @import("chrome_fanout.zig");
const pane_floor = @import("pane_floor.zig");
const gutter_bar = @import("gutter_bar.zig");
const drag_bar_backing = @import("drag_bar_backing.zig");
const pane_elevation = @import("pane_elevation.zig");

const COMP_DRAG_TIMER_ID = Window.COMP_DRAG_TIMER_ID;
const MAX_DRAG_NODES = Window.MAX_DRAG_NODES;
const childClientRect = Window.childClientRect;
const flushStackTrace = Window.flushStackTrace;
const gridDivider = Window.gridDivider;
const log = Window.log;
const winRect = Window.winRect;

/// Set (or clear) the hovered split divider, repainting when it changed.
/// Idempotent — WM_MOUSEMOVE fires for every pixel of travel, and only a
/// transition is worth a repaint.
pub fn setDividerHover(self: *Window, handle: ?SplitTree(PaneView).Node.Handle) void {
    const same = if (self.hover_split) |old|
        (if (handle) |new| old == new else false)
    else
        handle == null;
    if (same) return;
    const old = self.hover_split;
    self.hover_split = handle;
    // Debug-build oracle for split-divider.ps1 (the hero-mode.ps1 idiom):
    // the hot state is a paint decision, so a test that cannot hold a real
    // pointer still has something to read.
    log.debug("divider hover={?d}", .{if (handle) |h| @as(?u16, @intFromEnum(h)) else null});
    self.refreshDividerBand(old);
    self.refreshDividerBand(handle);
}

/// Pointer moved over the content area (not the tab bar, not hero mode):
/// light the divider whose grab band it is in. Registers TrackMouseEvent
/// (shared `tracking_mouse` flag with the tab bar and hero chrome) so
/// WM_MOUSELEAVE puts the band back.
///
/// The band's outer edges lie OVER the pane children; they reach here
/// because those panes answer HTTRANSPARENT there (App.surfaceWndProc's
/// WM_NCHITTEST, T94) — the same fall-through the resize cursor rides on.
pub fn updateDividerHover(self: *Window, x: i32, y: i32) void {
    if (!self.tracking_mouse) {
        if (self.hwnd) |hwnd| {
            var tme = w32.TRACKMOUSEEVENT{
                .cbSize = @sizeOf(w32.TRACKMOUSEEVENT),
                .dwFlags = w32.TME_LEAVE,
                .hwndTrack = hwnd,
                .dwHoverTime = 0,
            };
            _ = w32.TrackMouseEvent(&tme);
            self.tracking_mouse = true;
        }
    }
    const div = self.hitTestDivider(x, y);
    self.setDividerHover(if (div) |hit| hit.handle else null);
    // A grip's gutter lights the same way (T2253); never both at once.
    self.setGripHover(if (div == null) if (self.hitTestStackGrip(x, y)) |g| g.index else null else null);
    self.setStripHover(self.stackStripAt(x, y));
    // A strip's close button lights on its own (T4533).
    strip_close.setHover(self, strip_close.closeAt(self, x, y));
}

pub fn startDividerDrag(self: *Window, handle: SplitTree(PaneView).Node.Handle, layout: SplitTree(PaneView).Split.Layout) void {
    self.dragging_split = true;
    // T4436: a terminal's window and picture move in different composes.
    showPaneFloors(self, true);
    // T2769: this drag's compositor moves, from its first.
    self.comp_drag_stats.reset();
    self.comp_drag_base = null;
    self.comp_drag_moves = 0;
    // T2448: the glide line covers this drag's glide, not a glide before it.
    self.glide_stats.reset();
    self.glide_between_mark = .{};
    self.drag_layout_deferred = 0;
    self.drag_wm_paints = 0;
    self.drag_wm_paint_us = 0;
    self.pane_desk.memo_hits = 0;
    self.pane_desk.memo_misses = 0;
    self.pane_desk.memo_partial = 0;
    self.pane_desk.compose_ns = 0;
    self.pane_desk.blit_ns = 0;
    self.pane_desk.partial_permille = 0;
    if (self.chrome_host) |*ch| {
        ch.desk_full = 0;
        ch.desk_partial = 0;
        ch.desk_partial_px = 0;
    }
    self.drag_split_handle = handle;
    self.drag_split_layout = layout;
    self.adoptDisplayedRatios();
    // The dragged NODE's own region, not the surface (T495): a nested
    // split's ratio is relative to its sub-rectangle, and mapping the
    // pointer against the whole surface teleported the second divider of a
    // 3-column layout ~200px right on the first motion tick.
    const region = self.splitRegionRect(handle);
    self.drag_start_rect = region orelse self.gridRect();
    // T533: freeze the tree the drag is solved against. Only when the node's
    // own region resolved — compensating against the surface rect would pin
    // boundaries to positions the layout never puts them at.
    self.drag_node_len = if (region != null) self.snapshotDragNodes() else 0;
    self.beginDividerRowDrag(handle);
    self.syncViewerDragFade();
    // Held hover: the band must not drop back to rest the instant it is
    // grabbed, and mid-drag the pointer routinely leaves the band.
    self.hover_split = handle;
    self.refreshDividerBand(handle);
    if (self.hwnd) |hwnd| _ = w32.SetCapture(hwnd);
}

/// The row the grabbed divider is in (T2124, T2263): a divider is a gutter of
/// its row like any grip, so the drag makes the row what the gutter's
/// position makes of it. Where the split starts in its row, and how many of
/// the row's items lie before it. No row drag when the divider is not one the
/// layout reported.
pub fn beginDividerRowDrag(self: *Window, handle: SplitTree(PaneView).Node.Handle) void {
    self.endRowDrag();
    var grid = self.stackGrid() orelse return;
    defer grid.deinit();
    const i = gridDivider(&grid, handle) orelse return;
    const d = grid.result.dividers.items[i];
    self.beginRowDrag(d.row, d.direction, d.index, d.node_frame.start(d.direction) - d.row.start);
}

/// Flatten the active tab's tree into `drag_nodes` for `split_resize.plan`.
/// Returns how many nodes were captured, or 0 when the tree does not fit —
/// which the drag reads as "no compensation", never as an error.
pub fn snapshotDragNodes(self: *Window) usize {
    return self.snapshotNodes(&self.drag_nodes);
}

/// Flatten the active tab's tree into `out` for `split_resize.plan`. Returns
/// how many nodes were captured, or 0 when the tree does not fit — which every
/// caller reads as "no compensation", never as an error.
///
/// Kept separate from the drag's own buffer so the keyboard path (T1129) can
/// solve against a scratch snapshot without disturbing the pre-drag one a live
/// mouse drag is still replaying against.
pub fn snapshotNodes(self: *Window, out: []split_resize.Node) usize {
    if (self.tab_count == 0) return 0;
    const tree = self.tab_trees[self.active_tab];
    if (tree.nodes.len == 0 or tree.nodes.len > out.len) return 0;
    for (tree.nodes, 0..) |node, i| {
        out[i] = switch (node) {
            .leaf => .leaf,
            // T1839: a split with an all-stashed side is laid out collapsed
            // (T1827), so the solver must see it collapsed too - its whole
            // range belongs to the visible side, and its ratio (the slot a
            // restored pane returns to) is never re-planned. The stashed side
            // is still described, but nothing walks into it.
            .split => |s| if (!pane_stash.splitShowing(tree, @as(SplitTree(PaneView).Node.Handle, @enumFromInt(i))))
                if (pane_stash.subtreeVisible(tree, s.left))
                    .{ .pass = @intFromEnum(s.left) }
                else if (pane_stash.subtreeVisible(tree, s.right))
                    .{ .pass = @intFromEnum(s.right) }
                else
                    .leaf
            else
                .{
                    .split = .{
                        // Exhaustive on purpose: a new SplitTree layout variant has to
                        // become a compile error here rather than a silent axis.
                        .layout = switch (s.layout) {
                            .horizontal => .horizontal,
                            .vertical => .vertical,
                        },
                        .ratio = @floatCast(s.ratio),
                        .left = @intFromEnum(s.left),
                        .right = @intFromEnum(s.right),
                    },
                },
        };
    }
    return tree.nodes.len;
}

/// Whether the snapshot still describes the tree we are about to resize. A
/// pane can exit mid-drag and rebuild the tree under us; applying stale
/// handles would then resize whatever now sits at those indices. Cheap and
/// conservative — a mismatch drops to the uncompensated path for the rest of
/// the drag, which is exactly the pre-T533 behavior.
pub fn dragSnapshotMatches(self: *Window) bool {
    if (self.drag_node_len == 0) return false;
    if (self.tab_count == 0) return false;
    const tree = self.tab_trees[self.active_tab];
    if (tree.nodes.len != self.drag_node_len) return false;
    const idx = self.drag_split_handle.idx();
    if (idx >= tree.nodes.len) return false;
    return switch (tree.nodes[idx]) {
        .leaf => false,
        .split => |s| s.layout == self.drag_split_layout,
    };
}

/// One tick of a drag the user is watching (T1343; the sidebar edge's too
/// since T2359), costed from the layout pass it just ran.
pub fn recordDragTick(self: *Window, tick_us: u64) void {
    const panes = if (self.tab_count == 0) 0 else self.leafCount(self.active_tab);
    self.drag_stats.record(.{
        .tick_us = tick_us,
        .wait_us = self.frame_wait_last_us,
        .panes = panes,
        .waits = self.frame_wait_count,
        .timeouts = self.frame_wait_timeouts,
        .woken = self.frame_wait_woken,
        .stale = self.frame_wait_stale,
        .resizes = self.frame_wait_resizes,
        .overlay_us = self.frame_overlay_us,
        .resize_us = self.frame_resize_us,
        .layout_us = self.frame_layout_us,
        .place_us = self.frame_place_us,
        .paint_us = self.frame_paint_us,
        .cards_us = self.frame_cards_us,
        .chrome_moves = chrome_fanout.state.counts.moves,
        .chrome_sb_moves = chrome_fanout.state.counts.moveCount(.scrollbar),
        .chrome_dim_moves = chrome_fanout.state.counts.moveCount(.dim),
        .chrome_blits = chrome_fanout.state.counts.blits,
        .chrome_heals = chrome_fanout.state.counts.heals,
        .chrome_skipped = chrome_fanout.state.counts.blits_skipped +|
            chrome_fanout.state.counts.heals_skipped,
        .chrome_move_us = chrome_fanout.state.counts.move_ns / std.time.ns_per_us,
        .viewer_syncs = ViewerPane.sync_cost.count,
        .viewer_us = ViewerPane.sync_cost.total_ns / std.time.ns_per_us,
        .viewer_nav_us = ViewerPane.sync_cost.nav_ns / std.time.ns_per_us,
        .viewer_bounds_us = ViewerPane.sync_cost.bounds_ns / std.time.ns_per_us,
        .viewer_toc_us = ViewerPane.sync_cost.toc_ns / std.time.ns_per_us,
    });
}

pub fn updateDividerDrag(self: *Window, x: i32, y: i32) void {
    if (!self.dragging_split) return;
    // T1343: this whole call is one frame of the drag the user is watching,
    // so time it end to end rather than timing the parts we suspect.
    var timer = if (self.drag_perf_on) std.time.Timer.start() catch null else null;
    defer if (timer) |*t| self.recordDragTick(t.read() / std.time.ns_per_us);
    // T2769: and from the same instant, the move's pointer-to-commit.
    self.comp_drag_move_t0 = if (self.drag_perf_on) std.time.Instant.now() catch null else null;
    // T2770's seam: a window-thread stall in the middle of the drag.
    self.comp_drag_moves +|= 1;
    CompDragThread.debugStall(self.comp_drag_moves);
    // T4016: the frame lab's planted `place` hold starts on its move.
    lab_plant.onDragMove(self.comp_drag_moves);
    const rect = self.drag_start_rect;
    const handle = self.drag_split_handle;

    const start, const end, const pos = switch (self.drag_split_layout) {
        .horizontal => .{ rect.left, rect.right, x },
        .vertical => .{ rect.top, rect.bottom, y },
    };
    self.drag_split_at = pos;
    // A divider is a gutter of its row (T2263, Mac `dragRow`): the row is
    // what the gutter's position makes of it - the two panes beside it
    // resizing, then the next giving way, then the outermost folding into a
    // strip once there is no room for them all at their minimums - and back
    // where the drag began it is exactly as it was.
    if (self.row_drag != null) moved: {
        const step = self.rowDragMoved(@floatFromInt(pos - start)) orelse break :moved;
        const rd = &self.row_drag.?;
        self.applyRowDrag(step);
        self.rowDragStepped(step);
        if (step.restacked) log.info("divider drag run={d}..{d} of {d}", .{ rd.run.lo, rd.run.hi, rd.row.items.len });
        self.layoutDragStep();
        return;
    }

    // On the engine's geometry (T2125): a ratio is the left side's share of
    // the pane sizes, so the pointer is mapped through the same gutters the
    // layout puts in, or the divider sits half a gutter off the pointer.
    const new_ratio = if (self.dragSnapshotMatches()) split_resize.ratioAt(
        self.drag_nodes[0..self.drag_node_len],
        @intFromEnum(handle),
        start,
        end,
        pos,
        self.stackGapPx(),
    ) else split_geometry.dragRatio(start, end, pos);

    // T533: the dragged divider exchanges space with its two adjacent PANES,
    // so every other boundary in the tab holds its absolute position. `plan`
    // returns the dragged node's ratio first and the compensating ratios
    // behind it; a tree it cannot solve returns 0 and we resize just the one
    // node, which is what this did before.
    // `replay`, not bare `plan` (T1839): each tick lands in the LIVE tree, so
    // splits this tick does not re-pin go back to the snapshot rather than
    // keeping an earlier tick's answer. Sized to the snapshot so the restores
    // never truncate.
    var adjustments: [MAX_DRAG_NODES]split_resize.Adjust = undefined;
    const n = if (self.dragSnapshotMatches()) split_resize.replay(
        self.drag_nodes[0..self.drag_node_len],
        @intFromEnum(handle),
        start,
        end,
        new_ratio,
        self.stackGapPx(),
        &adjustments,
    ) else 0;

    if (n == 0) {
        self.setSplitRatio(self.active_tab, @intFromEnum(handle), new_ratio);
    } else for (adjustments[0..n]) |a| {
        self.setSplitRatio(self.active_tab, a.handle, a.ratio);
    }
    self.layoutDragStep();
}

/// Lay out what a drag's motion tick just changed - unless the fold glide's
/// clock is running, which lays the window out on its next frame anyway
/// (T2448). A mouse move and a glide frame each used to run a full layout
/// pass, one behind the other on the UI thread, so the glide drew one frame
/// per pair of passes: 60-100 ms apart in the user's window, where a pass
/// cost 30-50. Left to the glide, the motion lands at most a frame later, in
/// the same pass that moves the cards.
pub fn layoutDragStep(self: *Window) void {
    self.noteDragMotion();
    if (self.stack_slide_last != null and self.stack_slide != null) {
        self.drag_layout_deferred +|= 1;
        self.drag_layout_pending = true;
        return;
    }
    // In the composition tree the panes' visuals follow the pointer first,
    // and the pass that moves their windows coalesces behind them (T2769).
    if (self.compDragMove()) return;
    self.drag_layout_pending = false;
    var lt = if (self.drag_perf_on) std.time.Timer.start() catch null else null;
    self.layoutSplitsLive();
    if (lt) |*t| self.frame_layout_us = t.read() / std.time.ns_per_us;
}

var comp_drag_serial_state: ?bool = null;

/// `GHOZTTY_COMP_DRAG_SERIAL=1`: a drag move in the composition tree runs its
/// whole layout pass before anything reaches the screen, as before T2769 -
/// the A/B, and the negative control of drag-perf.ps1's pointer-to-commit row.
pub fn compDragSerial() bool {
    if (comp_drag_serial_state) |v| return v;
    const v = std.process.hasNonEmptyEnvVarConstant("GHOZTTY_COMP_DRAG_SERIAL");
    comp_drag_serial_state = v;
    return v;
}

var viewer_preplace_state: ?bool = null;

/// `GHOZTTY_VIEWER_PREPLACE=1` (T4149): a divider drag move writes a
/// composition-hosted viewer page ahead of its layout pass on EVERY step, as
/// before T4149, for an A/B. By default only a step that moves the page's
/// origin out goes ahead (`comp_drag.viewerGoesAhead`). 2026-12-06 night
/// film, 1- and 4-pane vertical cells, three runs each: 8/5/3 and 2/5/5
/// NAV-VS-PAGE frames with the knob, 1/0/2 and 0/1/0 without. Read once.
pub fn viewerPreplaceOn() bool {
    if (viewer_preplace_state) |v| return v;
    const v = std.process.hasNonEmptyEnvVarConstant("GHOZTTY_VIEWER_PREPLACE");
    viewer_preplace_state = v;
    return v;
}

var viewer_drag_ahead_state: ?bool = null;

/// `GHOZTTY_VIEWER_DRAG_AHEAD=1` (T4332): a divider drag hands a
/// composition-hosted page on the dragged gutter to the drag thread as T4149
/// did (outward steps ahead, inward ones to the pass), for the night film's
/// A/B. By default such a page waits for the window pass, which draws the
/// gutter it rides. Read once.
pub fn viewerDragAheadOn() bool {
    if (viewer_drag_ahead_state) |v| return v;
    const v = std.process.hasNonEmptyEnvVarConstant("GHOZTTY_VIEWER_DRAG_AHEAD");
    viewer_drag_ahead_state = v;
    if (v) log.info("divider drag: viewer pages on the gutter ride the drag thread (GHOZTTY_VIEWER_DRAG_AHEAD, T4332)", .{});
    return v;
}

var viewer_still_ahead_state: ?bool = null;

/// `GHOZTTY_VIEWER_STILL_AHEAD=1` (T4153): a still divider-drag step hands a
/// composition-hosted page whose origin sits on the dragged gutter to the
/// drag thread, as T4149 did, for the night film's A/B. By default such a
/// page goes ahead only on a step that moves its origin out
/// (`comp_drag.viewerGoesAhead`). Read once.
pub fn viewerStillAheadOn() bool {
    if (viewer_still_ahead_state) |v| return v;
    const v = std.process.hasNonEmptyEnvVarConstant("GHOZTTY_VIEWER_STILL_AHEAD");
    viewer_still_ahead_state = v;
    if (v) log.info("divider drag: still steps hand the viewer page to the drag thread (GHOZTTY_VIEWER_STILL_AHEAD, T4153)", .{});
    return v;
}

/// Nanoseconds since this drag's first move, on the monotonic clock.
pub fn compDragNow(self: *Window) u64 {
    const now = std.time.Instant.now() catch return 0;
    const base = self.comp_drag_base orelse {
        self.comp_drag_base = now;
        return 0;
    };
    return now.since(base);
}

/// Whether the thread has a newer pointer move waiting: the move after this
/// one will write the visuals and decide about the pass itself.
pub fn newerMoveQueued() bool {
    var msg: w32.MSG = undefined;
    return w32.PeekMessageW(&msg, null, w32.WM_MOUSEMOVE, w32.WM_MOUSEMOVE, w32.PM_NOREMOVE) != 0;
}

/// One drag move in the composition tree (T2769): the pane visuals go where
/// the layout puts them and commit, then the layout pass runs now or is left
/// to the next move or the frame timer (`comp_drag.decide`). True when the
/// move was handled here, pass or no pass; false when the panes are not in a
/// tree (or the drag is the serial A/B), and the caller lays out as before.
pub fn compDragMove(self: *Window) bool {
    if (!self.preplaceDragVisuals()) {
        self.compDragThreadIdle();
        return false;
    }
    const period = FrameClock.periodNs();
    const now = self.compDragNow();
    const st = &self.comp_drag_stats;
    const pass = comp_drag.decide(now, st.last_pass_ns, st.pending_ns, period, newerMoveQueued());
    if (pass != .run) {
        st.recordSkip(pass, now);
        self.drag_layout_pending = true;
        if (pass == .skip_frame) if (self.hwnd) |h| {
            _ = w32.SetTimer(h, COMP_DRAG_TIMER_ID, comp_drag.timerDelayMs(now, st.last_pass_ns orelse now, period), null);
        };
        return true;
    }
    self.compDragPass(now, period);
    return true;
}

/// The coalesced layout pass of a drag in the composition tree (T2769), and
/// - for a sidebar-edge drag - the panel's own sync and paint behind it.
pub fn compDragPass(self: *Window, now: u64, period: u64) void {
    if (self.hwnd) |h| _ = w32.KillTimer(h, COMP_DRAG_TIMER_ID);
    self.comp_drag_stats.recordPass(now, period);
    self.drag_layout_pending = false;
    var lt = if (self.drag_perf_on) std.time.Timer.start() catch null else null;
    // Not under the composition thread's lock as a whole: the pass waits on
    // the panes' resized frames, and the thread must keep moving the edge
    // through exactly that. Each visual write takes the lock on its own
    // (`Surface.syncTreeVisual`, T2770).
    // T4149: a composition-hosted viewer page is placed by this pass alone
    // (`viewerPreplaceOn`), committed at once from its host's `WM_MOVE`.
    // Holding that commit to the pass's end was filmed (2026-12-06) and made
    // the page trail its window instead: 13 and 16 frames against 0 and 2.
    self.layoutSplitsLive();
    if (lt) |*t| self.frame_layout_us = t.read() / std.time.ns_per_us;
    if (self.comp_drag_sidebar_pending) {
        self.comp_drag_sidebar_pending = false;
        self.sidebarTickTail();
    }
}

/// The frame timer of a drag move that left its pass (T2769): the pointer
/// stopped, or no move came for the rest of the frame, and the windows still
/// have to land where the visuals already are.
pub fn compDragTimerTick(self: *Window) void {
    if (self.hwnd) |h| _ = w32.KillTimer(h, COMP_DRAG_TIMER_ID);
    if (!self.drag_layout_pending) return;
    if (self.stack_slide_last != null and self.stack_slide != null) return;
    self.compDragPass(self.compDragNow(), FrameClock.periodNs());
}

/// A drag in the composition tree is over (T2769): whatever pass its last
/// moves left behind runs now, and the drag's line is written.
pub fn compDragEnd(self: *Window, comptime what: []const u8) void {
    if (self.hwnd) |h| _ = w32.KillTimer(h, COMP_DRAG_TIMER_ID);
    const st = self.comp_drag_stats;
    defer {
        self.comp_drag_stats.reset();
        self.comp_drag_base = null;
        self.comp_drag_move_t0 = null;
    }
    if (st.commits == 0) return;
    if (!self.drag_perf_on) return;
    // Where the drag left things: every pane visual back over its window, and
    // every window at the slot the layout gives it - no residual offset.
    var landed: u32 = 0;
    var off: u32 = 0;
    if (self.hwnd) |parent| if (self.stackGrid()) |laid| {
        var grid = laid;
        defer grid.deinit();
        var it = self.tab_trees[self.active_tab].iterator();
        while (it.next()) |entry| {
            const view = entry.view;
            const sf = view.surface() orelse continue;
            if (sf.tree_visual == null) continue;
            const h = view.hwnd() orelse continue;
            const p = grid.placement(pane_stack_grid.viewId(view)) orelse continue;
            if (p.is_tucked) continue;
            const want = self.leafRect(view, winRect(p.rect));
            const real = childClientRect(parent, h) orelse continue;
            const at_slot = real.left == want.left and real.top == want.top and
                real.right == want.right and real.bottom == want.bottom;
            if (sf.tree_glide_at == null and at_slot) landed += 1 else off += 1;
        }
    };
    // The perf line (drag-perf.ps1 reads it). Info, as the drag line is: a
    // release run is what a drag's cost is read off.
    log.info(what ++ " drag comp landed={d} off={d}", .{ landed, off });
    log.info(
        what ++ " drag comp commits={d} mean_commit_us={d} max_commit_us={d} passes={d} " ++
            "skipped_queued={d} skipped_frame={d} passes_inside_frame={d} period_us={d}",
        .{
            st.commits,
            st.meanCommitUs(),
            st.commit_max_us,
            st.passes,
            st.skipped_queued,
            st.skipped_frame,
            st.passes_inside_frame,
            FrameClock.periodNs() / std.time.ns_per_us,
        },
    );
}

/// `WM_TIMER` for `chrome_comp.IdleTrim.timer_id` (T4176): the chrome host's
/// commits went quiet, so it gives back the composition copies the last
/// burst left. Held off while the drag thread commits on the same device.
pub fn chromeIdleTrimTick(self: *Window, hwnd: w32.HWND) void {
    const host = if (self.chrome_host) |*h| h else {
        _ = w32.KillTimer(hwnd, chrome_comp.IdleTrim.timer_id);
        return;
    };
    if (host.idleTrimTick(self.comp_drag_thread != null)) _ = w32.KillTimer(hwnd, chrome_comp.IdleTrim.timer_id);
}

/// Start the drag's composition thread (T2770) the first time a move writes
/// the visuals: a divider drag, or a sidebar-edge drag (T2815), with the knob
/// on.
pub fn compDragThreadEnsure(self: *Window, host: *chrome_comp.Host) void {
    if (self.comp_drag_thread != null) return;
    if (!self.dragging_split and !self.comp_drag_sidebar_pending) return;
    if (!CompDragThread.enabled()) return;
    self.comp_drag_thread = CompDragThread.start(self.app.core_app.alloc, host.dcomp);
    self.comp_drag_thread_sidebar = !self.dragging_split;
    if (self.comp_drag_thread != null) log.debug("{s} drag composition thread started", .{self.compDragKind()});
}

/// A move the window pass carries whole (a fold, an unfold, a glide, the
/// sidebar tucking into its rail): the composition thread's model no longer
/// describes the screen, so it is dropped and the thread writes nothing until
/// a move publishes a new one (T2815) - extrapolating the old one would fight
/// the glide over the same visuals.
pub fn compDragThreadIdle(self: *Window) void {
    const t = self.comp_drag_thread orelse return;
    const take = !t.lockedByMe();
    if (take) t.acquire();
    defer if (take) t.release();
    t.publish(.{ .axis = .x, .base = 0, .min = 0 }, &.{});
}

/// Which drag the composition thread is following, for its lines: fixed when
/// it starts, since a divider drag's end clears `dragging_split` before the
/// thread stops.
pub fn compDragKind(self: *const Window) []const u8 {
    return if (self.comp_drag_thread_sidebar) "sidebar" else "divider";
}

/// Stop the drag's composition thread (button-up, capture loss, window
/// close): joined before anything it held can go, its line written, and the
/// shadows it moved behind the host's back forgotten so the next placement
/// goes out.
pub fn compDragThreadStop(self: *Window) void {
    const t = self.comp_drag_thread orelse return;
    const kind = self.compDragKind();
    self.comp_drag_thread = null;
    // A held divider pass still locking the thread out (T4332) lets go first:
    // the join below waits on a tick that waits on that lock.
    if (self.frame_hold_thread == t) {
        self.frame_hold_thread = null;
        t.release();
    }
    const viewer_pages = self.comp_drag_viewer_pages;
    const viewer_moving = self.comp_drag_viewer_moving;
    const viewer_held = self.comp_drag_viewer_held;
    self.comp_drag_viewer_pages = 0;
    self.comp_drag_viewer_moving = 0;
    self.comp_drag_viewer_held = 0;
    var st = t.stop();
    // Whatever the thread extrapolated, the window lays out the truth once
    // more before the drag is over.
    if (st.writes > 0) self.drag_layout_pending = true;
    if (self.tab_count > 0) {
        var it = self.tab_trees[self.active_tab].iterator();
        while (it.next()) |entry| {
            // A viewer page the thread moved (T4085), and the band and card
            // mirror it narrowed with it, back over their host.
            if (entry.view.viewer()) |vp| {
                if (vp.comp_visual != null) vp.placeCompPage();
                continue;
            }
            const sf = entry.view.surface() orelse continue;
            sf.compDragForgetShadow();
            // Back to the window thread's own pose, wherever the thread left it.
            if (sf.tree_visual != null) sf.syncTreeVisual();
        }
    }
    // And the gutter back to the desk (T4294).
    self.dropDragGutter();
    // The drag's gutter pairs end with it, after its summary (T4330).
    defer commit_coherence.forget(commit_coherence.desk_gutter);
    if (!self.drag_perf_on) return;
    log.info(
        "{s} drag thread ticks={d} writes={d} ticks_in_stall={d} writes_in_stall={d} clamped={d} lag_p95_us={d} lag_max_us={d}",
        .{ kind, st.ticks, st.writes, st.ticks_in_stall, st.writes_in_stall, st.clamped, st.lagP95(), st.lag_max_us },
    );
    log.info(
        "{s} drag thread stall skips same={d} empty={d} dead={d} nocursor={d} commit_retries={d}",
        .{ kind, st.stall_same, st.stall_empty, st.stall_dead, st.stall_nocursor, st.commit_retries },
    );
    // T4085: composition-hosted viewer pages the thread moved with the panes;
    // T4332: and those held to the window pass with the desk-drawn gutter.
    log.info("{s} drag thread viewers pages={d} moving={d} held={d}", .{ kind, viewer_pages, viewer_moving, viewer_held });
    // T4074: commits that carried a viewer page and its riders apart.
    // T4330: and the gutter drawn apart from the viewer pages it drives.
    if (commit_coherence.enabled()) {
        const cc = commit_coherence.totals();
        log.info("{s} drag commit coherence commits={d} splits={d} gutter_splits={d} gutter_pairs={d}", .{ kind, cc.commits, cc.splits, cc.gutter_splits, cc.gutter_pairs });
    }
    // T2814: where the cursor-to-commit lag goes.
    log.info(
        "{s} drag thread lag split lock_p95_us={d} lock_max_us={d} write_p95_us={d} write_max_us={d} commit_p95_us={d} commit_max_us={d} read_p95_us={d} read_max_us={d}",
        .{ kind, st.lockP95(), st.lock_max_us, st.writeP95(), st.write_max_us, st.commitP95(), st.commit_max_us, st.readP95(), st.read_max_us },
    );
}

/// The compositor half of a drag move (T2769): every pane of the active tab
/// that is in the window's composition tree, on show and staying on show, has
/// its visual written where the layout is about to put its window, and the
/// whole move goes up in one commit. False - nothing written - when there is
/// no tree, a glide owns the visuals, the move shows or hides a pane (a fold,
/// an unfold: the window pass carries those), or the serial A/B is on.
pub fn preplaceDragVisuals(self: *Window) bool {
    // A move that does not put the dragged gutter up as its own visual hands
    // it back to the desk (T4294), after the batch below has gone up.
    var gutter_up = false;
    defer if (!gutter_up) self.dropDragGutter();
    if (compDragSerial()) return false;
    if (self.stack_slide != null or self.hwnd == null or self.chrome_host == null) return false;
    if (self.tab_count == 0) return false;
    // Off the tree (the knob off) a move takes the old path with nothing
    // computed for it: no pane visual, no grid.
    var in_tree = false;
    var probe = self.tab_trees[self.active_tab].iterator();
    while (probe.next()) |entry| {
        const sf = entry.view.surface() orelse continue;
        if (sf.tree_visual != null) {
            in_tree = true;
            break;
        }
    }
    if (!in_tree) return false;
    var grid = self.stackGrid() orelse return false;
    defer grid.deinit();
    const tree = self.tab_trees[self.active_tab];
    // First look, write nothing: a move that changes which panes are on show
    // is the window pass's, whole.
    var any = false;
    var it = tree.iterator();
    while (it.next()) |entry| {
        const view = entry.view;
        if (pane_stash.isHidden(view)) continue;
        const h = view.hwnd() orelse continue;
        const shown = w32.GetWindowLongW(h, w32.GWL_STYLE) & w32.WS_VISIBLE_STYLE != 0;
        const p = grid.placement(pane_stack_grid.viewId(view)) orelse continue;
        if (p.is_tucked == shown) return false;
        if (!shown) continue;
        const sf = view.surface() orelse continue;
        if (sf.tree_visual == null) continue;
        if (sf.tree_glide_decl != null) return false;
        any = true;
    }
    if (!any) return false;
    const host = self.treeGlideBatch() orelse return false;
    // A divider drag hands its visuals to a composition thread (T2770); the
    // writes below and their commit hold its device lock.
    self.compDragThreadEnsure(host);
    const cdt = self.comp_drag_thread;
    const take = if (cdt) |t| !t.lockedByMe() else false;
    if (take) cdt.?.acquire();
    defer if (take) cdt.?.release();
    const gutter: ?pane_stack_grid.PxRect = if (cdt != null and self.dragging_split) blk: {
        const gi = gridDivider(&grid, self.drag_split_handle) orelse break :blk null;
        break :blk grid.dividerGutter(gi);
    } else null;
    const axis: comp_drag.Axis = if (self.drag_split_layout == .horizontal) .x else .y;
    var models: [CompDragThread.max_panes]CompDragThread.Pane = undefined;
    var nm: usize = 0;
    var viewer_pages: u32 = 0;
    var viewer_moving: u32 = 0;
    var viewer_held: u32 = 0;
    // A sidebar-edge drag's viewer pages, as preplaced here: their model is
    // measured below, from the two layouts (T4097).
    var sb_viewers: [CompDragThread.max_panes]SidebarViewer = undefined;
    var n_sb_viewers: usize = 0;
    defer {
        self.comp_drag_viewer_pages = @max(self.comp_drag_viewer_pages, viewer_pages);
        self.comp_drag_viewer_moving = @max(self.comp_drag_viewer_moving, viewer_moving);
        self.comp_drag_viewer_held = @max(self.comp_drag_viewer_held, viewer_held);
    }
    it = tree.iterator();
    while (it.next()) |entry| {
        const view = entry.view;
        if (pane_stash.isHidden(view)) continue;
        const h = view.hwnd() orelse continue;
        if (w32.GetWindowLongW(h, w32.GWL_STYLE) & w32.WS_VISIBLE_STYLE == 0) continue;
        // A composition-hosted viewer page (T4085) is preplaced and modelled
        // like a terminal pane, so the thread moves it with its neighbours
        // instead of leaving it to follow the window pass behind them.
        if (view.viewer()) |vp| {
            if (vp.comp_visual == null) continue;
            const p = grid.placement(pane_stack_grid.viewId(view)) orelse continue;
            const to = self.leafRect(view, winRect(p.rect));
            // T4330: the oracle scores the dragged gutter against this page's
            // edge it drives, at the gap this layout puts between them -
            // whichever pass, thread or paint then writes either one.
            if (gutter) |g| if (commit_coherence.enabled()) self.pairGutterOracle(vp, axis, p.rect, g, to);
            // T4332: a page whose edge the dragged gutter drives waits for the
            // window pass whenever the desk draws that gutter - which, with a
            // viewer on show, is always (`placeDragGutter`). The pass moves
            // the page, its riders, its header and the bar in one held commit
            // (T4300's `holdDividerFrame`); handed to the thread, the page and
            // its address bar ran a tick ahead of the bar on 116 of ~300
            // commits (T4330's oracle), the T4074 frame.
            if (self.dragging_split and !viewerDragAheadOn()) if (gutter) |g| {
                const e = gutterEdges(axis, p.rect, g);
                if (e.lo or e.hi) {
                    viewer_held += 1;
                    continue;
                }
            };
            // T4149: a step that moves the page's origin in leaves it to the
            // pass that moves its window and the divider bar - written ahead,
            // it led both by a frame (`comp_drag.viewerGoesAhead`). A
            // sidebar-edge drag keeps T4097's measured model.
            if (self.dragging_split and !viewerPreplaceOn()) {
                const cur = childClientRect(self.hwnd.?, h) orelse continue;
                // T4153: a still step does not hand a page whose origin the
                // drag moves to the thread, which would walk it in ahead.
                const origin_on_gutter = if (gutter) |g| gutterEdges(axis, p.rect, g).lo else false;
                if (!comp_drag.viewerGoesAhead(cur.left, cur.top, to.left, to.top, origin_on_gutter and !viewerStillAheadOn())) continue;
            }
            const cv = vp.preplaceCompAt(to) orelse continue;
            if (cdt != null and !self.dragging_split and n_sb_viewers < sb_viewers.len) {
                sb_viewers[n_sb_viewers] = .{ .id = pane_stack_grid.viewId(view), .cv = cv };
                n_sb_viewers += 1;
            }
            const g = gutter orelse continue;
            const e = gutterEdges(axis, p.rect, g);
            const model: comp_drag.PaneModel = .{
                .pose = cv.pose,
                .size = @floatFromInt(if (axis == .x) cv.w else cv.h),
                .lo_moves = e.lo,
                .hi_moves = e.hi,
            };
            // The page, then the band and the card mirror on its offset: one
            // model each, so all three land together on every tick.
            if (nm == models.len) continue;
            models[nm] = CompDragThread.pane(cv.page, cv.rounded, null, 0, 0, model);
            nm += 1;
            viewer_pages += 1;
            if (model.moves()) viewer_moving += 1;
            for (cv.riders) |rider| if (rider) |rv| {
                if (nm == models.len) break;
                models[nm] = CompDragThread.pane(rv, cv.rounded, null, 0, 0, model);
                nm += 1;
            };
            continue;
        }
        const sf = view.surface() orelse continue;
        if (sf.tree_visual == null) continue;
        const p = grid.placement(pane_stack_grid.viewId(view)) orelse continue;
        sf.preplaceTreeAt(self.leafRect(view, winRect(p.rect)));
        const g = gutter orelse continue;
        if (nm == models.len) continue;
        const cp = sf.compDragPane() orelse continue;
        const e = gutterEdges(axis, p.rect, g);
        models[nm] = CompDragThread.pane(cp.vis, cp.rounded, cp.shadow, cp.sdx, cp.sdy, .{
            .pose = cp.pose,
            .size = @floatFromInt(if (axis == .x) cp.w else cp.h),
            .lo_moves = e.lo,
            .hi_moves = e.hi,
        });
        nm += 1;
    }
    // The gutter between the panes goes up in the same commit, and rides the
    // thread with them (T4294).
    if (cdt != null and self.dragging_split and nm < models.len) if (gutter) |g| {
        if (self.placeDragGutter(host, g, axis)) |gp| {
            if (commit_coherence.enabled()) pairPaneGutterOracle(models[0..nm], gp, axis);
            models[nm] = gp;
            nm += 1;
            gutter_up = true;
        }
    };
    host.flush() catch self.deskVisualFailed();
    // A sidebar-edge drag (T2815): every pane moves, each edge by its share
    // of the width the panel takes, measured from the layout itself.
    if (cdt) |t| if (!self.dragging_split) {
        if (self.sidebarDragModel(&grid, sb_viewers[0..n_sb_viewers], &models)) |pub_| {
            viewer_pages += pub_.viewer_pages;
            viewer_moving += pub_.viewer_moving;
            t.publish(pub_.p, models[0..pub_.n]);
        } else {
            // No linear model here (a fold or tuck a few px away): the thread
            // holds nothing, so it writes nothing until a move that has one.
            t.publish(.{ .axis = .x, .base = 0, .min = 0 }, models[0..0]);
        }
    };
    if (cdt) |t| if (gutter != null) if (self.hwnd) |hw| {
        var origin: w32.POINT = .{ .x = 0, .y = 0 };
        _ = w32.ClientToScreen(hw, &origin);
        const min = self.paneMinimum();
        const min_px: f32 = @floatCast(@as(f64, if (axis == .x) min.width else min.height) * self.scale);
        t.publish(.{
            .axis = axis,
            .base = self.drag_split_at + if (axis == .x) origin.x else origin.y,
            .min = min_px,
        }, models[0..nm]);
    };
    if (self.comp_drag_move_t0) |t0| {
        if (std.time.Instant.now()) |t1| self.comp_drag_stats.recordCommit(t1.since(t0) / std.time.ns_per_us) else |_| {}
        self.comp_drag_move_t0 = null;
    } else self.comp_drag_stats.recordCommit(0);
    return true;
}

/// Pair the dragged gutter `g` with viewer `vp`'s page for the
/// commit-coherence oracle (T4330), when the gutter drives one of the page's
/// edges: the near one (the page lies past the gutter) or the far one. The
/// gutter is the desk's paint - with a viewer on show it has no visual of its
/// own (`placeDragGutter`) - recorded at its leading edge, and the delta is
/// this layout's own gap from that edge to the page's, which every coherent
/// frame of the drag keeps.
pub fn pairGutterOracle(self: *Window, vp: *ViewerPane, axis: comp_drag.Axis, r: pane_stack_grid.PxRect, g: pane_stack_grid.PxRect, to: w32.RECT) void {
    _ = self;
    const page = vp.comp_visual orelse return;
    const e = gutterEdges(axis, r, g);
    if (!e.lo and !e.hi) return;
    const pose = vp.compPoseAt(to) orelse return;
    const gr = winRect(g);
    const g_at: f32 = @floatFromInt(if (axis == .x) gr.left else gr.top);
    const near = if (axis == .x) pose.x else pose.y;
    const far = near + if (axis == .x) pose.clip.right else pose.clip.bottom;
    const oaxis: commit_coherence.Axis = if (axis == .x) .x else .y;
    // The page past the gutter is scored on its near edge, the page before
    // it on its far one.
    if (e.lo) commit_coherence.pairEdge(@intFromPtr(page), commit_coherence.desk_gutter, oaxis, false, g_at - near);
    if (e.hi) commit_coherence.pairEdge(@intFromPtr(page), commit_coherence.desk_gutter, oaxis, true, g_at - far);
}

/// Pair the dragged gutter's own visual (T4294) with every terminal pane
/// whose edge it drives, for the commit-coherence oracle (T4420), the way
/// `pairGutterOracle` pairs the desk-drawn one with viewer pages. Then record
/// the gutter's write at the place it just went up. The night film of
/// 2026-12-18 caught the blank-gutter frame as a pane a gutter-width off this
/// visual and covering it; the split line names which writer put it there.
pub fn pairPaneGutterOracle(models: []const CompDragThread.Pane, gutter: CompDragThread.Pane, axis: comp_drag.Axis) void {
    const gv = @intFromPtr(gutter.vis);
    const gpose = gutter.model.pose;
    const g_at = if (axis == .x) gpose.x else gpose.y;
    const oaxis: commit_coherence.Axis = if (axis == .x) .x else .y;
    for (models) |m| {
        const pose = m.model.pose;
        const near = if (axis == .x) pose.x else pose.y;
        const far = near + if (axis == .x) pose.clip.right else pose.clip.bottom;
        const e = commit_coherence.gutterEdgePair(m.model.lo_moves, m.model.hi_moves, near, far, g_at) orelse continue;
        commit_coherence.pairEdge(@intFromPtr(m.vis), gv, oaxis, e.hi, e.delta);
    }
    commit_coherence.wrote(gv, gpose.x, gpose.y, "gutter");
}

/// A desk paint drew the dragged gutter at client rect `gr` (T4330): stage
/// it for the commit-coherence oracle, which writes it when the desk upload
/// that carries this paint reaches it. Upload rects are the desk surface's
/// own pixels, so the reach test gets `gr` in those.
pub fn stageDeskGutterOracle(self: *Window, gr: w32.RECT) void {
    if (!commit_coherence.enabled()) return;
    const area = self.deskRect();
    commit_coherence.stageDesk(gr.left, gr.top, .{
        .left = gr.left - area.left,
        .top = gr.top - area.top,
        .right = gr.right - area.left,
        .bottom = gr.bottom - area.top,
    });
}

var divider_gutter_visual_state: ?bool = null;

/// T4294: a divider drag puts its gutter up as its own visual that the drag
/// thread moves with the panes. On by default since the 2026-12-18 night film
/// (bleed 34 -> 4, unlocated 11 -> 2 over three cells); `=0` opts out. Read once.
pub fn dividerGutterVisualOn() bool {
    if (divider_gutter_visual_state) |v| return v;
    const v = if (std.process.getEnvVarOwned(std.heap.page_allocator, "GHOZTTY_DIVIDER_GUTTER_VISUAL")) |s| blk: {
        defer std.heap.page_allocator.free(s);
        break :blk !chrome_comp.knobOff(s);
    } else |_| true;
    divider_gutter_visual_state = v;
    return v;
}

var divider_bar_visual_state: ?bool = null;

/// T4440: in the elevated style the dragged gutter's accent bar goes up as
/// its own visual over the panes (`placeDragGutter`); `GHOZTTY_DIVIDER_BAR_VISUAL=0`
/// leaves it to the desk, for a night film to score both ways. Read once.
pub fn dividerBarVisualOn() bool {
    if (divider_bar_visual_state) |v| return v;
    const v = if (std.process.getEnvVarOwned(std.heap.page_allocator, "GHOZTTY_DIVIDER_BAR_VISUAL")) |s| blk: {
        defer std.heap.page_allocator.free(s);
        break :blk !chrome_comp.knobOff(s);
    } else |_| true;
    divider_bar_visual_state = v;
    return v;
}

/// The dragged gutter `g` up as its own visual (T4294), drawn as the desk
/// draws it, in the batch `preplaceDragVisuals` commits with the pane visuals,
/// and its model for the drag thread: both edges ride the pointer, so the
/// thread slides it whole with the panes it divides. Null - and the desk
/// draws the gutter, as before - with the knob off, with a viewer on show (a
/// host window still moves at the pass, T4300), or when the visual cannot go
/// up.
///
/// The elevated style's gap is the desk itself, so there only the bar goes
/// up (T4440): premultiplied, transparent round it, at the FRONT of the pane
/// layer, clipped to the gap. Filmed 2026-12-19/20, a blade fold's divider
/// drag showed frames with both panes at their new place and no bar in the
/// body: a pane's new-size present covered the old bar before the desk
/// commit drew the new one. Over the panes, no early present can cover it.
///
/// Before this the panes rode the thread and the window pass's preplace
/// commit while the gutter's line and bar waited for the desk paint after the
/// layout pass: filmed 2026-12-11, two frames with the gutter blank between
/// panes already at their new place, and a frame with the old bar's fringe
/// showing through a grown pane's not-yet-presented strip.
pub fn placeDragGutter(self: *Window, host: *chrome_comp.Host, g: pane_stack_grid.PxRect, axis: comp_drag.Axis) ?CompDragThread.Pane {
    if (!dividerGutterVisualOn() or !host.gutterAvailable()) return null;
    if (self.anyViewerShown()) return null;
    const elevated = self.paneStyle() == .elevated;
    if (elevated and !dividerBarVisualOn()) return null;
    const gr = winRect(g);
    // Backed (T4438), the elevated bar reaches one rim past each side of the
    // gutter and carries the cards' rims there.
    const reach: i32 = if (elevated and self.dragBarBacked()) pane_elevation.childInsetPx(.elevated, self.scale) else 0;
    const r: w32.RECT = if (axis == .x)
        .{ .left = gr.left - reach, .top = gr.top, .right = gr.right + reach, .bottom = gr.bottom }
    else
        .{ .left = gr.left, .top = gr.top - reach, .right = gr.right, .bottom = gr.bottom + reach };
    const w = r.right - r.left;
    const h = r.bottom - r.top;
    if (w <= 0 or h <= 0) return null;
    const px = (if (elevated) self.renderDragBar(r, gr, axis) else self.renderDragGutter(r)) orelse return null;
    defer self.app.core_app.alloc.free(px);
    const vis = host.gutterUpload(px, r.left, r.top, w, h, elevated) catch return null;
    // Up again before the desk took a handed-back bar down: it stays.
    self.drag_bar_hide_pending = false;
    if (self.drag_gutter_handle == null) log.debug("divider gutter visual up at {d},{d} {d}x{d}", .{ r.left, r.top, w, h });
    self.drag_gutter_handle = self.drag_split_handle;
    return CompDragThread.pane(vis, null, null, 0, 0, .{
        .pose = .{
            .x = @floatFromInt(r.left),
            .y = @floatFromInt(r.top),
            .clip = .{ .right = @floatFromInt(w), .bottom = @floatFromInt(h) },
        },
        .size = @floatFromInt(if (axis == .x) w else h),
        .lo_moves = true,
        .hi_moves = true,
    });
}

/// Whether a viewer pane of the active tab is on show.
pub fn anyViewerShown(self: *Window) bool {
    if (self.tab_count == 0) return false;
    var it = self.tab_trees[self.active_tab].iterator();
    while (it.next()) |entry| {
        if (entry.view.viewer() == null) continue;
        const h = entry.view.hwnd() orelse continue;
        if (w32.IsWindowVisible(h) != 0) return true;
    }
    return false;
}

/// The gutter `r` (client px) as `paintDividers` draws it, into an opaque
/// buffer the caller frees (T4294). Null when it could not be drawn.
pub fn renderDragGutter(self: *Window, r: w32.RECT) ?[]u32 {
    const w: usize = @intCast(r.right - r.left);
    const h: usize = @intCast(r.bottom - r.top);
    const out = self.app.core_app.alloc.alloc(u32, w * h) catch return null;
    var ok = false;
    defer if (!ok) self.app.core_app.alloc.free(out);
    const dc = w32.CreateCompatibleDC(null) orelse return null;
    defer _ = w32.DeleteDC(dc);
    var bits: ?*anyopaque = null;
    const bmi = w32.BITMAPINFO{ .bmiHeader = .{
        .biWidth = @intCast(w),
        .biHeight = -@as(i32, @intCast(h)),
        .biPlanes = 1,
        .biBitCount = 32,
        .biCompression = w32.BI_RGB,
    } };
    const bmp = w32.CreateDIBSection(dc, &bmi, w32.DIB_RGB_COLORS, &bits, null, 0) orelse return null;
    defer _ = w32.DeleteObject(bmp);
    const src = @as([*]const u32, @ptrCast(@alignCast(bits orelse return null)))[0 .. w * h];
    const old = w32.SelectObject(dc, bmp);
    defer _ = w32.SelectObject(dc, old);
    _ = w32.SetViewportOrgEx(dc, -r.left, -r.top, null);
    // The desk's own record of what it painted is not this picture's.
    const gutters = self.painted_gutters;
    const gutters_len = self.painted_gutters_len;
    self.drag_gutter_rendering = true;
    self.paintDividers(dc);
    self.drag_gutter_rendering = false;
    self.painted_gutters = gutters;
    self.painted_gutters_len = gutters_len;
    _ = w32.GdiFlush();
    // GDI leaves the alpha byte zero; the picture is opaque.
    for (out, src) |*d, s| d.* = s | 0xFF00_0000;
    ok = true;
    return out;
}

/// Whether the elevated drag bar goes up over the desk and the cards' rims
/// (T4438): only on an opaque window whose desk has been drawn.
pub fn dragBarBacked(self: *Window) bool {
    return drag_bar_backing.on() and self.deskOpacity() == null and self.pane_desk.cached() != null;
}

/// The elevated style's dragged bar (T4440) over gutter `gr` (client px), as
/// the desk lays it, into `r` (the gutter, or wider: T4438), in a buffer the
/// caller frees. Premultiplied, transparent wherever the bar and its glow are
/// not - or, backed (`dragBarBacked`), opaque: the desk's gradient across the
/// gutter, and each neighbouring card's rim, copied from where the desk last
/// composed it to where the card is now. Null without a bar on show.
pub fn renderDragBar(self: *Window, r: w32.RECT, gr: w32.RECT, axis: comp_drag.Axis) ?[]u32 {
    var grid = self.stackGrid() orelse return null;
    defer grid.deinit();
    const lit = self.litGutterBar(&grid) orelse return null;
    const w: usize = @intCast(r.right - r.left);
    const h: usize = @intCast(r.bottom - r.top);
    const out = self.app.core_app.alloc.alloc(u32, w * h) catch return null;
    const core: gutter_bar.Rect = .{
        .left = lit.core.left - r.left,
        .top = lit.core.top - r.top,
        .right = lit.core.right - r.left,
        .bottom = lit.core.bottom - r.top,
    };
    if (self.dragBarBacked()) if (self.pane_desk.cached()) |d| {
        const area = self.deskRect();
        if (drag_bar_backing.fill(out, w, h, d.pixels, d.w, d.h, r.left - area.left, r.top - area.top) > 0) {
            carryDragRims(self, out, w, h, r, gr, axis);
            gutter_bar.paint(out, w, h, core, lit.color, self.scale, lit.strength);
            return out;
        }
    };
    gutter_bar.paintPremultiplied(out, w, h, core, lit.color, self.scale, lit.strength);
    return out;
}

/// Lay the rims of the cards beside gutter `gr` into `out` (laid at `r`), from
/// the desk's last composite (T4438). Nothing when there is none to read.
fn carryDragRims(self: *Window, out: []u32, w: usize, h: usize, r: w32.RECT, gr: w32.RECT, axis: comp_drag.Axis) void {
    const pd = &self.pane_desk;
    const comp = pd.comp orelse return;
    if (!pd.memo.valid or pd.memo.w != comp.w or pd.memo.h != comp.h) return;
    const inset = pane_elevation.childInsetPx(.elevated, self.scale);
    const area = self.deskRect();
    var cards: [64]drag_bar_backing.Card = undefined;
    var n: usize = 0;
    for (pd.memo.cards[0..pd.memo.cards_len]) |c| {
        if (n == cards.len) break;
        cards[n] = .{ .left = c.left, .top = c.top, .right = c.right, .bottom = c.bottom };
        n += 1;
    }
    const g: drag_bar_backing.Card = .{ .left = gr.left - area.left, .top = gr.top - area.top, .right = gr.right - area.left, .bottom = gr.bottom - area.top };
    // A step never carries a card further than a fast drag's pass apart.
    const reach: i32 = @intFromFloat(@ceil(256 * self.scale));
    const ax: drag_bar_backing.Axis = if (axis == .x) .x else .y;
    for (drag_bar_backing.rims(cards[0..n], ax, g, inset, reach)) |band| if (band) |b| {
        _ = drag_bar_backing.copyBand(out, w, h, comp.bits[0..@intCast(comp.w * comp.h)], comp.w, comp.h, r.left - area.left, r.top - area.top, ax, b);
    };
}

/// Hand the dragged gutter back to the desk (T4294): the desk paints it with
/// its line again first, under the visual, and only then does the visual go,
/// so no frame shows the gutter plain. A no-op when none is up.
pub fn dropDragGutter(self: *Window) void {
    const handle = self.drag_gutter_handle orelse return;
    self.drag_gutter_handle = null;
    // The elevated bar (T4440) waits for the desk paint that draws it again
    // (`finishDragBarHide`): taken down here, the hide's commit reached the
    // screen a frame before the desk's, a frame with no bar at all (filmed
    // 2026-12-20, f102 of 014425-base_1).
    if (self.paneStyle() == .elevated) {
        self.drag_bar_hide_pending = true;
        // Where the visual stands, so a desk paint comes even when the
        // divider folded away and `refreshDividerBand` finds no band.
        if (self.hwnd) |hw| if (self.chrome_host) |*h| {
            const g = h.gutter_vis;
            if (g.visual != null) {
                var r = Window.gutterBarReach(.{ .left = g.x, .top = g.y, .right = g.x + g.w, .bottom = g.y + g.h }, self.scale);
                _ = w32.InvalidateRect(hw, &r, 0);
            }
        };
        self.refreshDividerBand(handle);
        log.debug("divider bar visual handed back to the desk", .{});
        return;
    }
    self.refreshDividerBand(handle);
    if (self.chrome_host) |*h| {
        // Its oracle pairs go with it (T4420): the address may be reused.
        if (h.gutter_vis.visual) |v| commit_coherence.forget(@intFromPtr(v));
        h.gutterHide();
    }
    log.debug("divider gutter visual down", .{});
}

/// A desk paint just put out a handed-back elevated bar (T4440): the bar's
/// own visual comes down after it, so no frame shows neither.
pub fn finishDragBarHide(self: *Window) void {
    if (!self.drag_bar_hide_pending or self.drag_gutter_handle != null) return;
    self.drag_bar_hide_pending = false;
    if (self.chrome_host) |*h| {
        if (h.gutter_vis.visual) |v| commit_coherence.forget(@intFromPtr(v));
        h.gutterHide();
    }
    log.debug("divider bar visual down", .{});
}

/// Which of a placement's edges sit on the dragged gutter `g`, along `axis`
/// (client px; the layout's rounding absorbed).
pub fn gutterEdges(axis: comp_drag.Axis, r: pane_stack_grid.PxRect, g: pane_stack_grid.PxRect) comp_drag.Edges {
    const tol: i32 = 2;
    return switch (axis) {
        .x => comp_drag.classify(r.left, r.right, g.left, g.right, r.top < g.bottom and r.bottom > g.top, tol),
        .y => comp_drag.classify(r.top, r.bottom, g.top, g.bottom, r.left < g.right and r.right > g.left, tol),
    };
}

pub const SidebarDragModel = struct {
    p: CompDragThread.Publish,
    n: usize,
    /// Composition-hosted viewer pages in the model, and how many of them
    /// have an edge that moves (T4097): the `drag thread viewers` line.
    viewer_pages: u32 = 0,
    viewer_moving: u32 = 0,
};

/// A viewer page a sidebar-edge drag move preplaced (T4097), by its grid id.
pub const SidebarViewer = struct { id: pane_stack_grid.Id, cv: ViewerPane.CompDragVisuals };

/// The composition thread's model of a sidebar-edge drag (T2815), after the
/// move's visuals are placed. Unlike a divider's, the drag moves every pane:
/// the grid's left edge goes with the pointer and the rest share the width it
/// takes or gives, by however the grid divides it. So the layout is asked
/// twice - here and with its left edge a few px on (`stackGridShifted`) - and
/// each pane edge's rate is what moved between the two. Null when there is
/// no live edge drag, or no linear model either way (a pane tucked, folded or
/// moved across the axis between the two): the thread then moves nothing.
/// A composition-hosted viewer page in `viewers` (T4097) is measured the same
/// way and goes in with the band and card mirror riding its offset, so the
/// page moves with the terminals instead of standing still through a stall.
pub fn sidebarDragModel(
    self: *Window,
    grid: *const pane_stack_grid.Grid,
    viewers: []const SidebarViewer,
    out: *[CompDragThread.max_panes]CompDragThread.Pane,
) ?SidebarDragModel {
    if (self.paneSidebarMode() != .expanded) return null;
    const sb = self.sidebar orelse return null;
    const base = sb.edgePointerX(self.pane_sidebar_width_dip) orelse return null;
    const tree = self.tab_trees[self.active_tab];
    // Narrowing the grid first; a pane at its minimum there, widening.
    const probes = [_]i32{ 8, -8 };
    probe: for (probes) |dx| {
        var shifted = self.stackGridShifted(dx) orelse continue;
        defer shifted.deinit();
        var n: usize = 0;
        var viewer_pages: u32 = 0;
        var viewer_moving: u32 = 0;
        var it = tree.iterator();
        while (it.next()) |entry| {
            const view = entry.view;
            if (pane_stash.isHidden(view)) continue;
            const sv: ?*const SidebarViewer = if (view.viewer() != null) found: {
                const vid = pane_stack_grid.viewId(view);
                for (viewers) |*v| if (v.id == vid) break :found v;
                continue;
            } else null;
            const sf = view.surface();
            if (sv == null) {
                const surf = sf orelse continue;
                if (surf.tree_visual == null) continue;
            }
            const h = view.hwnd() orelse continue;
            if (w32.GetWindowLongW(h, w32.GWL_STYLE) & w32.WS_VISIBLE_STYLE == 0) continue;
            const id = pane_stack_grid.viewId(view);
            const p = grid.placement(id) orelse continue;
            const q = shifted.placement(id) orelse continue :probe;
            if (p.is_tucked != q.is_tucked) continue :probe;
            if (p.rect.top != q.rect.top or p.rect.bottom != q.rect.bottom) continue :probe;
            const lo_k = comp_drag.coefficient(p.rect.left, q.rect.left, dx) orelse continue :probe;
            const hi_k = comp_drag.coefficient(p.rect.right, q.rect.right, dx) orelse continue :probe;
            if (n == out.len) continue;
            if (sv) |v| {
                // The page, then the band and the card mirror on its offset:
                // one model each, so all three land together on every tick.
                const model: comp_drag.PaneModel = .{
                    .pose = v.cv.pose,
                    .size = @floatFromInt(v.cv.w),
                    .lo_moves = lo_k != 0,
                    .hi_moves = hi_k != 0,
                    .lo_k = lo_k,
                    .hi_k = hi_k,
                };
                out[n] = CompDragThread.pane(v.cv.page, v.cv.rounded, null, 0, 0, model);
                n += 1;
                viewer_pages += 1;
                if (model.moves()) viewer_moving += 1;
                for (v.cv.riders) |rider| if (rider) |rv| {
                    if (n == out.len) break;
                    out[n] = CompDragThread.pane(rv, v.cv.rounded, null, 0, 0, model);
                    n += 1;
                };
                continue;
            }
            const cp = sf.?.compDragPane() orelse continue;
            out[n] = CompDragThread.pane(cp.vis, cp.rounded, cp.shadow, cp.sdx, cp.sdy, .{
                .pose = cp.pose,
                .size = @floatFromInt(cp.w),
                .lo_moves = lo_k != 0,
                .hi_moves = hi_k != 0,
                .lo_k = lo_k,
                .hi_k = hi_k,
            });
            n += 1;
        }
        const min = self.paneMinimum();
        const min_px: f32 = @floatCast(@as(f64, min.width) * self.scale);
        const s = self.scale;
        const w = self.pane_sidebar_width_dip;
        return .{ .n = n, .viewer_pages = viewer_pages, .viewer_moving = viewer_moving, .p = .{
            .axis = .x,
            .base = base,
            .min = min_px,
            // The panel's own width range: past it the edge stops, and under
            // the minimum the panel tucks into its rail - the window thread's.
            .bound = .{
                .lo = @min((pane_sidebar.min_width_dip - w) * s, 0),
                .hi = @max((pane_sidebar.max_width_dip - w) * s, 0),
            },
        } };
    }
    return null;
}

/// Root (or unroot) every tree terminal's floor (T4436, `pane_floor.zig`)
/// for the length of a divider drag, in one commit. A blade grip drag
/// (`window_gutter_input.startGripDrag`) moves the same windows and pictures
/// in the same split composes, so it shows them too (T4441).
pub fn showPaneFloors(self: *Window, on: bool) void {
    const host = if (self.chrome_host) |*h| h else return;
    var any = false;
    for (0..self.tab_count) |tab| {
        var it = self.tab_trees[tab].iterator();
        while (it.next()) |entry| {
            const s = entry.view.surface() orelse continue;
            const f = s.tree_floor orelse continue;
            pane_floor.show(f, on);
            any = true;
        }
    }
    if (any) pane_floor.commit(host);
}

pub fn endDividerDrag(self: *Window) void {
    if (!self.dragging_split) return;
    self.dragging_split = false;
    // A glide that lands inside `stackDragEnded` leaves the cut to the end
    // of this function, after the composition thread has let go.
    self.divider_drag_ending = true;
    self.drag_node_len = 0;
    self.endRowDrag();
    // The hover the pointer let go over is decided BEFORE anything paints
    // (T4442), as `endGripDrag` does (T4383): the drag bar is gone the moment
    // `dragging_split` clears, and `stackDragEnded` (a settled glide's end
    // paints the desk), the compositor's last pass and `compDragEnd` all draw
    // the desk before the band refreshes below ran - one frame with neither
    // bar (night film 2026-12-20 base#2 f208: the blade fold film releases a
    // DIVIDER drag, which the grip-path fixes never reached). Asked again after
    // the glide, whose landing can move the gutter the pointer is on.
    const grip_before = self.hover_grip;
    self.primeGutterHover();
    self.stackDragEnded();
    self.primeGutterHover();
    // The composition thread lets go first: the last pass below must not be
    // overwritten by a tick behind it (T2770).
    self.compDragThreadStop();
    // A motion left to a glide that has now ended is laid out here (T2448),
    // and so is one the compositor coalescer left to its timer (T2769).
    if (self.drag_layout_pending and self.stack_slide_last == null) self.layoutSplitsLive();
    self.drag_layout_pending = false;
    // The held regions are cut here unless the glide is still settling, whose
    // landing cuts them instead (T2874).
    self.divider_drag_ending = false;
    if (self.stack_slide == null) self.releaseDragRegions();
    self.compDragEnd("divider");
    self.syncViewerDragFade();
    // Nothing left moving: the terminals take their size (T2459).
    self.syncDragHolds(false);
    showPaneFloors(self, false);
    self.reportDragCost("divider");
    // A glide still settling flushes the trace's ring when it ends.
    if (self.stack_slide == null) flushStackTrace();
    _ = w32.ReleaseCapture();
    // Re-derive hover from where the pointer actually ended up: the ratio is
    // clamped to [0.1, 0.9], so a drag pushed to the limit leaves the band
    // behind and it must go back to rest. No readable cursor (a background
    // desktop) reads as "not hovered", which is the safe answer.
    var pt: w32.POINT = undefined;
    var hover: ?SplitTree(PaneView).Node.Handle = null;
    if (w32.GetCursorPos_(&pt) != 0) {
        if (self.hwnd) |hwnd| {
            _ = w32.ScreenToClient(hwnd, &pt);
            if (self.hitTestDivider(pt.x, pt.y)) |hit| hover = hit.handle;
        }
    }
    const was = self.drag_split_handle;
    self.hover_split = hover;
    self.refreshDividerBand(was);
    self.refreshDividerBand(hover);
    // A gutter bar never stays lit after release (T2253): log what the drag
    // left lit, which is the oracle `split-divider.ps1` reads.
    log.debug("divider drag released hover={?d}", .{if (hover) |h| @as(?u16, @intFromEnum(h)) else null});
    var grip: ?usize = null;
    if (hover == null) {
        if (w32.GetCursorPos_(&pt) != 0) if (self.hwnd) |hwnd| {
            _ = w32.ScreenToClient(hwnd, &pt);
            grip = if (self.hitTestStackGrip(pt.x, pt.y)) |g| g.index else null;
        };
    }
    // Against the grip lit BEFORE the priming, not after it: the priming set
    // `hover_grip` without a repaint, so `setGripHover`'s own no-change test
    // would skip the band a paint above may not have covered.
    self.hover_grip = grip;
    if (grip_before != grip) {
        log.debug("grip hover={?d}", .{grip});
        self.refreshGripBand(grip_before);
        self.refreshGripBand(grip);
    }
    // T110: persist the dragged split ratio. Armed at drag END (not on every
    // motion tick) so a drag is one debounced write, the same coalescing
    // `persistPlacement` does for window frames at WM_EXITSIZEMOVE.
    self.app.markLayoutDirty();
}

const testing = std.testing;

test "T3484: a divider drag moves the edges that touch its gutter, and only on the gutter's span" {
    const g: pane_stack_grid.PxRect = .{ .left = 100, .top = 0, .right = 106, .bottom = 400 };
    // The pane left of a vertical gutter: its trailing edge rides the drag.
    const left = gutterEdges(.x, .{ .left = 0, .top = 0, .right = 100, .bottom = 400 }, g);
    try testing.expect(!left.lo and left.hi);
    // The pane right of it: its leading edge rides the drag.
    const right = gutterEdges(.x, .{ .left = 106, .top = 0, .right = 300, .bottom = 400 }, g);
    try testing.expect(right.lo and !right.hi);
    // Same columns, a row the divider does not span: nothing moves.
    const below = gutterEdges(.x, .{ .left = 0, .top = 410, .right = 100, .bottom = 600 }, g);
    try testing.expect(!below.lo and !below.hi);
    // A horizontal gutter classifies along y.
    const h: pane_stack_grid.PxRect = .{ .left = 0, .top = 200, .right = 300, .bottom = 206 };
    const above = gutterEdges(.y, .{ .left = 0, .top = 0, .right = 300, .bottom = 200 }, h);
    try testing.expect(!above.lo and above.hi);
}
