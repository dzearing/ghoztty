const Window = @import("Window.zig");

const std = @import("std");
const builtin = @import("builtin");
const App = @import("App.zig");
const resize_prelayout = @import("resize_prelayout.zig");
const resize_content = @import("resize_content.zig");
const Surface = @import("Surface.zig");
const PaneView = @import("PaneView.zig");
const ViewerPane = @import("ViewerPane.zig");
const viewer_comp = @import("viewer_comp.zig");
const SplitTree = @import("../../datastruct/split_tree.zig").SplitTree;
const pane_stash = @import("pane_stash.zig");
const w32 = @import("win32.zig");
const FrameClock = @import("FrameClock.zig");
const frame_clock = @import("frame_clock.zig");
const chrome_comp = @import("chrome_comp.zig");
const comp_tree = @import("../../renderer/comp_tree.zig");
const pane_stack_grid = @import("pane_stack_grid.zig");
const pane_stack_layout = @import("pane_stack_layout.zig");
const pane_stack_slide = @import("pane_stack_slide.zig");
const pane_arrival = @import("pane_arrival.zig");
const pane_arrival_comp = @import("pane_arrival_comp.zig");
const sidebar_transition = @import("pane_sidebar_transition.zig");
const glide_landing_timer = @import("glide_landing_timer.zig");
const strip_face = @import("strip_face.zig");
const drag_hold = @import("drag_hold.zig");
const comp_overlay = @import("../../renderer/comp_overlay.zig");
const stall_probe = @import("stall_probe.zig");

const DRAG_QUIET_TIMER_ID = Window.DRAG_QUIET_TIMER_ID;
const STACK_SLIDE_TICK_MS = Window.STACK_SLIDE_TICK_MS;
const STACK_SLIDE_TIMER_ID = Window.STACK_SLIDE_TIMER_ID;
const beginPaneBatch = Window.beginPaneBatch;
const childClientRect = Window.childClientRect;
const endPaneBatch = Window.endPaneBatch;
const faceCompWanted = Window.faceCompWanted;
const flushStackTrace = Window.flushStackTrace;
const log = Window.log;
const stackTrace = Window.stackTrace;
const stackTraceOn = Window.stackTraceOn;
const traceRect = Window.traceRect;
const winRect = Window.winRect;

/// Place every visible pane where `grid` puts it. A card tucked behind its
/// stack's run is hidden, at its tucked place, and held at the size it last
/// had on show (T2105; `planStackSlide` keeps the size): a row reflowing
/// around it never resizes a program nobody can see, and on glass nothing of
/// it lies under a card on show. What shows of it is its strip, which the
/// window paints (T2109). Brought forward, it takes its slot's size once.
pub fn placeGrid(self: *Window, tree: SplitTree(PaneView), grid: *const pane_stack_grid.Grid, hdwp: *?w32.HDWP) void {
    var it = tree.iterator();
    while (it.next()) |entry| {
        const view = entry.view;
        if (pane_stash.isHidden(view)) continue;
        const id = pane_stack_grid.viewId(view);
        const p = grid.placement(id) orelse continue;
        // Mid-slide a card is where the slide has it (T2102), at the larger of
        // the size it slid from and its slot's (T4385): a move, so its
        // terminal is resized at most once on each end - a growing one as the
        // glide starts, a shrinking one when it lands. A
        // card going behind the run stays on show until its slide is over
        // (T2186), and is hidden at its tucked place then.
        const sliding = self.stackSlideRect(id);
        // A card that opened out of its strip and has caught up is a live
        // pane from here on (T2458), even while the glide rests under a drag
        // that may move it again.
        if (sliding == null and view.glide_unfold) {
            if (view.glide_snap_want != null) view.glide_landed = true;
            view.glide_unfold = false;
            view.glide_snap = .none;
            view.glide_snap_want = null;
            // Shown from here: its hidden resizes did not wait (T2940), so
            // this is where a frame still behind its size is waited for.
            if (view.surface()) |s| {
                s.carried_hidden = false;
                _ = s.awaitRevealFrame();
            }
        }
        // A fold carrying its frame (T2457) is drawn by its face alone; the
        // live pane stays where the glide has it, hidden, so the face can
        // still read where it is.
        const carried = sliding != null and view.glide_snap == .ready and
            if (view.strip_face) |f| f.shown and f.carrying else false;
        // One opening out of its strip (T2458) is placed at its slot's size
        // while hidden, its renderer awake to draw the frame its card
        // carries; the live window is shown once the card is out, at the size
        // it already has.
        const opening = sliding != null and view.glide_unfold and view.glide_snap != .none;
        // Hidden under the card that carries its frame, its resizes this pass
        // do not wait for that frame (T2940).
        if (view.surface()) |s| s.carried_hidden = opening;
        const shown = (!p.is_tucked or sliding != null) and !carried and !opening;
        // An opening pane draws while hidden (a viewer's page under its
        // hidden host, T2635), so its frame at the new size can be carried.
        if (opening and !shown) view.setOpeningAwake() else view.setVisible(shown);
        var rect = sliding orelse if (!p.is_tucked)
            p.rect
        else if (view.stack_held) |s| pane_stack_slide.heldRect(p.rect, s) else p.rect;
        // A folding pane still live (its face not up yet) is moved in this
        // batch and cut only after it: kept inside its card under the region
        // it has now, so no frame shows it over the blade stack (T2485 D14).
        view.fold_pull = .{ 0, 0 };
        if (shown and sliding != null and view.glide_snap != .none and !view.glide_unfold) {
            if (self.stackSlideCardRect(id)) |card| {
                const leaf = self.leafRect(view, winRect(rect));
                const inner = self.cardLeafRect(view, winRect(card));
                const pull = pane_stack_slide.spillPull(
                    .{ .left = leaf.left, .top = leaf.top, .right = leaf.right, .bottom = leaf.bottom },
                    view.card_region_shown,
                    .{ .left = inner.left, .top = inner.top, .right = inner.right, .bottom = inner.bottom },
                );
                if (pull.dx != 0 or pull.dy != 0) {
                    rect.left += pull.dx;
                    rect.right += pull.dx;
                    rect.top += pull.dy;
                    rect.bottom += pull.dy;
                    view.fold_pull = .{ pull.dx, pull.dy };
                    // T2485's capture oracle: which fold starts were held.
                    log.debug("stack fold pulled inside its card dx={d} dy={d}", .{ pull.dx, pull.dy });
                }
            }
        }
        if (stackTraceOn()) stackTrace("stack trace place hwnd={x} grid={f} tucked={} src={s} rect={f} card={f} shown={} carried={} opening={} snap={s} face={}", .{
            if (view.hwnd()) |h| @intFromPtr(h) else 0,
            traceRect(p.rect),
            p.is_tucked,
            if (sliding != null) "slide" else if (p.is_tucked) "held" else "grid",
            traceRect(rect),
            traceRect(self.stackSlideCardRect(id)),
            shown,
            carried,
            opening,
            @tagName(view.glide_snap),
            if (view.strip_face) |f| f.shown else false,
        });
        const h = view.hwnd() orelse continue;
        // A click's glide resizes a pane on show at most once, as it starts:
        // one that grows takes its final size before it moves (T4385;
        // `pane_stack_slide.heldSize`). Reflow that one resize at once rather
        // than on the IO thread's debounce (100 ms while a program runs), so
        // the pane glides wrapped at the width it lands at. A drag's glide
        // resizes on every frame and keeps the debounce.
        if (shown and sliding != null) if (self.stack_slide) |*sl| if (!sl.resize) if (view.surface()) |s| {
            if (self.hwnd) |parent| if (childClientRect(parent, h)) |real| {
                const want = self.leafRect(view, winRect(rect));
                if (real.width() != want.right - want.left or real.height() != want.bottom - want.top)
                    s.flush_next_resize = true;
            };
        };
        // Hidden or not: a fold's face reads where the glide has its pane
        // from the same place the visual is drawn (`paneClientRect`).
        if (sliding != null and self.glideTreePane(view, h, winRect(rect), shown)) continue;
        if (sliding != null or self.glide_moves_report) self.glide_child_moves += 1;
        self.placeLeaf(hdwp, view, h, winRect(rect), shown);
    }
}

var glide_tree_state: ?bool = null;

/// Whether a glide moves tree panes' visuals instead of their windows
/// (T2571). `GHOZTTY_GLIDE_TREE=0` puts them back on the window path: the A/B
/// and the negative control of comp-glide-hold-onscreen.ps1's tree.9.
pub fn glideTreeOn() bool {
    if (glide_tree_state) |v| return v;
    var buf: [8]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const raw = std.process.getEnvVarOwned(fba.allocator(), "GHOZTTY_GLIDE_TREE") catch null;
    const v = if (raw) |r| !std.mem.eql(u8, r, "0") else true;
    glide_tree_state = v;
    return v;
}

/// A glide frame for a pane in the window's composition tree (T2571): its
/// visual goes where the glide has it, and its child window stays where it
/// is - no `SetWindowPos`, no `WM_SIZE`, one commit for the whole tick. Only
/// a move qualifies: a pane the glide resizes (a glide under a drag) is
/// placed through its window, as any pane off the tree is, and so is one
/// being shown or hidden on this frame (the window's show state rides on its
/// move). False when `view` takes the window path.
pub fn glideTreePane(self: *Window, view: *PaneView, h: w32.HWND, slot: w32.RECT, show: bool) bool {
    const sf = view.surface() orelse return false;
    if (sf.tree_visual == null) return false;
    if (!glideTreeOn()) return false;
    // T3973: a held grip-drag step moves every card through its window, in
    // the hold's batch with the desk commit (`holdGripFrame`). On the tree
    // path a card the step only moved (same width) left its window behind,
    // and its terminal body stood at the old place under a header that had
    // moved on - covering the divider bar for up to 9 frames of a fold
    // (night film t3973f frames 119-127; gone with the tree path off, t3973g).
    if (self.frame_defer_cards) return false;
    if ((w32.GetWindowLongW(h, w32.GWL_STYLE) & w32.WS_VISIBLE_STYLE != 0) != show) return false;
    const parent = self.hwnd orelse return false;
    const r = self.leafRect(view, slot);
    const real = childClientRect(parent, h) orelse return false;
    if (real.width() != r.right - r.left or real.height() != r.bottom - r.top) return false;
    if (!self.declareGlideTreePane(view, sf, r)) sf.setTreeGlideAt(r);
    self.glide_tree_moves += 1;
    return true;
}

var glide_declare_state: ?bool = null;

/// Whether a tree pane's glide is handed to the compositor whole (T2572)
/// rather than placed on every frame. `GHOZTTY_GLIDE_DECLARE=0` steps it from
/// the window's thread again: the A/B and the negative control of the
/// on-screen stall oracle (comp-glide-hold-onscreen.ps1 `-Arms stall`).
pub fn glideDeclareOn() bool {
    if (glide_declare_state) |v| return v;
    var buf: [8]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const raw = std.process.getEnvVarOwned(fba.allocator(), "GHOZTTY_GLIDE_DECLARE") catch null;
    const v = if (raw) |s| !std.mem.eql(u8, s, "0") else true;
    glide_declare_state = v;
    return v;
}

/// A tree pane's glide frame, declared (T2572): `now` is where this frame
/// has the pane's window (`glideTreePane`'s rect); the whole path from there
/// to its landing goes to the compositor once, and again only on a retarget.
/// A card going into or out of its strip stays on frames: its fade is
/// limited per frame (T2442) and its face is drawn from the window's thread,
/// so a compositor path would part from both. False: the caller places it.
pub fn declareGlideTreePane(self: *Window, view: *PaneView, sf: *Surface, now: w32.RECT) bool {
    if (!glideDeclareOn() or self.stack_slide_dt_ms != null) return false;
    const slide = if (self.stack_slide) |*s| s else return false;
    const id = pane_stack_grid.viewId(view);
    // A live strip card (T2822) is declared with its face: the pane here,
    // the face blended over it by `paintStripFace` on the same follower.
    if (slide.stripFace(id) != null and !self.liveFaceDeclarable(view)) return false;
    const now_card = slide.cardRect(id) orelse return false;
    const land = slide.landing(id) orelse return false;
    const land_win = self.cardLeafRect(view, winRect(land.pane));
    // The leading card of the sidebar column's glide (T2872): the gutter is
    // between it and the sidebar's card, and the other cards' paths can go
    // up a tick earlier. Its commit waits for the column's.
    const leads_column = self.stack_slide_column and self.stack_slide_column_t0 == null and slide.leadingId() == id;
    if (leads_column and self.sidebar != null and !self.column_commit_hold) {
        if (self.chrome_host) |*h| if (!h.hold) {
            h.holdCommits();
            self.column_commit_hold = true;
        };
    }
    sf.glideTreeTo(
        now,
        self.glideTreeShape(view, sf, now, now_card),
        land_win,
        self.glideTreeShape(view, sf, land_win, land.card),
        slide.tau_ms,
    );
    if (leads_column) {
        if (sf.tree_glide_decl) |d| self.stack_slide_column_t0 = d.t0;
    }
    return true;
}

/// Whether `view`'s strip card glides with its LIVE pane under a face the
/// compositor runs (T2822): a fold not carrying its frame - the frame not
/// landed yet, or never asked for - in the composition pane tree, with the
/// pane and the face both declarable. Its pane visual's offset and clip and
/// the face's blend at Mac's last-120 collapse are then handed over
/// together, so a busy window thread no longer freezes the card while its
/// neighbours glide on. False: frames step both, as before.
pub fn liveFaceDeclarable(self: *Window, view: *PaneView) bool {
    if (!faceCompWanted() or !glideDeclareOn() or !glideTreeOn()) return false;
    if (self.stack_slide_dt_ms != null or self.chrome_host == null) return false;
    if (view.glide_snap == .ready or view.openingCarried()) return false;
    const sf = view.surface() orelse return false;
    return sf.tree_visual != null;
}

/// The shape a tree pane's visual has with its window at `win` (top-level
/// client pixels) and its card at `card` (the glide's): cut to the card as
/// `slideClip` cuts it, or - inside its card - the shape it already has.
pub fn glideTreeShape(self: *Window, view: *PaneView, sf: *Surface, win: w32.RECT, card: pane_stack_grid.PxRect) comp_tree.Shape {
    const c = self.cardLeafRect(view, winRect(card));
    const cut = pane_stack_slide.clip(
        .{ .left = win.left, .top = win.top, .right = win.right, .bottom = win.bottom },
        .{ .left = c.left, .top = c.top, .right = c.right, .bottom = c.bottom },
    ) orelse return sf.tree_shape;
    return .{ .rect = .{ .left = cut.left, .top = cut.top, .right = cut.right, .bottom = cut.bottom } };
}

/// Compare this layout with the last one and start, carry on, or drop the
/// carousel slide (T2102; Mac `PaneStageView.apply`). Only a change in which
/// cards are on show slides, and only in the tab and grid rect the last
/// layout used: a window resize or a tab switch lays out at once, as it
/// always has. A run change mid-slide starts the next slide from where the
/// cards are on screen. With Animation effects off, or over Remote Desktop
/// (`App.clientAreaAnimationsEnabled`), nothing slides.
pub fn planStackSlide(self: *Window, tree: SplitTree(PaneView), grid: *const pane_stack_grid.Grid) void {
    var now: [pane_stack_slide.max_cards]pane_stack_slide.Placed = undefined;
    var n: usize = 0;
    var it = tree.iterator();
    while (it.next()) |entry| {
        if (n == now.len) break;
        if (pane_stash.isHidden(entry.view)) continue;
        const id = pane_stack_grid.viewId(entry.view);
        const p = grid.placement(id) orelse continue;
        // A tucked card is held at its last size on show (T2105), and slides
        // forward from there; a card on show holds nothing.
        var at = p.rect;
        if (p.is_tucked) {
            const last: ?pane_stack_slide.Placed = for (self.stack_placed[0..self.stack_placed_len]) |b| {
                if (b.id == id) break b;
            } else null;
            const s = pane_stack_slide.hold(entry.view.stack_held, last, p.rect);
            entry.view.stack_held = s;
            at = pane_stack_slide.heldRect(p.rect, s);
        } else entry.view.stack_held = null;
        // A card going behind the run glides into its strip, and one coming
        // forward glides out of it (T2287).
        now[n] = .{
            .id = id,
            .rect = at,
            .tucked = p.is_tucked,
            .strip = if (p.is_tucked) p.tab else null,
            .axis = p.tab_axis orelse .horizontal,
            // A card opens out of its strip presized (T2458), a viewer's as
            // a terminal's (T2635): its frame at the new size is the card.
            .presize = entry.view.opensCarried(),
        };
        n += 1;
    }
    const rect = self.gridRect();
    const before = self.stack_placed[0..self.stack_placed_len];
    const same_tab = self.stack_placed_tab == self.active_tab and before.len > 0;
    // A tab drop's request (T4320) is this layout's, whatever it turns out to
    // be: one that cannot glide drops it rather than leaving it for later.
    const request = self.takeGlideRequest();
    const same_view = same_tab and std.meta.eql(self.stack_placed_grid, rect);
    // The pane sidebar collapsing or expanding moved the grid (T2291; Mac
    // `PaneStageView.apply`'s column shift): every card glides over from where
    // it is on screen, as for a run change - a move at the size it had, its
    // terminal resized once when it lands; under a divider drag that tucked
    // the sidebar (T2277) the cards resize on the way, as the drag does. Any
    // other resize lays out at once.
    const shifted = same_tab and !same_view and self.takeColumnShift();
    // A pane new to this tab (T4580; Mac `PaneStackState.arrivals`): its
    // neighbours glide aside while it waits unseen at its place, then it
    // fades in there - a split no longer snaps. On by default since T4593;
    // with Animation effects off nothing glides and the pane is simply there.
    var arriving_buf: [pane_arrival.max_arrivals]pane_stack_grid.Id = undefined;
    const arriving = if (same_view) pane_arrival.arrivals(before, now[0..n], &arriving_buf) else arriving_buf[0..0];
    if (self.hwnd == null) {
        // A parked workspace has no frame clock to land a glide (T4692).
        // Record the new slots below, not a slide holding the old pane sizes.
        if (self.stack_slide != null) self.endStackSlide();
    } else if (shifted) {
        const current: ?*const pane_stack_slide.Slide = if (self.stack_slide) |*s| s else null;
        var next = if (App.clientAreaAnimationsEnabled())
            pane_stack_slide.plan(before, now[0..n], current, stackGlideMs(), self.stackGesturing())
        else
            pane_stack_slide.Slide{};
        next.fade = strip_face.fadeOf(self.scale);
        if (next.active()) {
            log.info("pane grid glides for the sidebar column: cards={d} strips={d}", .{ next.len, next.strips_len });
            self.markGlideDesk();
            self.stack_slide = next;
            self.syncViewerDragFade();
            self.stack_slide_column = true;
            self.stack_slide_column_t0 = null;
            self.orderStackCards(tree, grid);
            self.runStackSlide();
        } else self.endStackSlide();
    } else if (!same_view) {
        // The panel's edge dragged on while the grid glides for its expand
        // (T2406; Mac `startGlide(resized:)`): the cards go on toward where
        // the hand has the layout now, from where they are drawn, and the
        // sidebar's card with them. Ending the glide here snapped the grid -
        // and the card following it - to full width on the drag's next move.
        if (same_tab and self.stack_slide_column and self.stack_slide != null) {
            _ = self.stack_slide.?.retarget(now[0..n]);
            self.runStackSlide();
        } else self.endStackSlide();
    } else if (request != null or arriving.len > 0 or pane_stack_slide.runsChanged(before, now[0..n])) {
        if (App.clientAreaAnimationsEnabled()) {
            const current: ?*const pane_stack_slide.Slide = if (self.stack_slide) |*s| s else null;
            if (stackTraceOn()) if (current) |cur| self.traceStackPlan("was", cur);
            // A drag's fold or unfold resizes on the way, as the drag does
            // on every move (T2186). A tab drop's glide (T4320) carries each
            // place's new pane from where the place was drawn.
            const carries: []const pane_stack_slide.Carry = if (request) |*q| q.carries() else &.{};
            var next = pane_stack_slide.planCarried(before, now[0..n], current, carries, stackGlideMs(), self.stackGesturing());
            if (request != null) log.info("tab drop glide: cards={d} carried={d}", .{ next.len, carries.len });
            // pane-stack-strip-hold.ps1's negative control (T2328): no strip
            // is held short of its reach - the answer before T2312.
            if (comptime builtin.mode == .Debug) {
                if (std.process.hasEnvVarConstant("GHOZTTY_TEST_NO_STRIP_HOLD")) next.held_len = 0;
            }
            // The strip's fade gets three frames however slow they are (T2442).
            next.fade = strip_face.fadeOf(self.scale);
            if (stackTraceOn()) self.traceStackPlan("runs", &next);
            if (next.active()) {
                self.markGlideDesk();
                self.stack_slide = next;
                pane_arrival_comp.note(self, arriving);
                self.syncViewerDragFade();
                self.orderStackCards(tree, grid);
                self.armGlideSnaps(tree);
                // A fold that interrupts a glide under way starts a glide too
                // (T2485 D9): its first frame counts at most one period
                // (T2401), like one that starts from rest. The pass that
                // planned it moves every card and asks the folding pane for
                // its frame; counted as motion, that time put most of the
                // fold - and the run beside it - into one frame, with the
                // folding pane still live (run17 f209, run18 f211).
                if (self.stack_slide_last != null) {
                    self.stack_slide_fresh = true;
                    log.debug("stack glide replanned under way: first frame fresh", .{});
                }
                self.runStackSlide();
            } else self.endStackSlide();
        } else self.endStackSlide();
    } else if (self.stack_slide) |*s| {
        // The drag goes on under a slide: the cards ease toward where the
        // hand has the layout now, from where they are drawn (T2186, T2268),
        // and a glide resting under the drag wakes up. One that has caught up
        // once the drag is over is done.
        if (s.retarget(now[0..n])) {
            if (stackTraceOn()) self.traceStackPlan("retarget", s);
            self.runStackSlide();
        } else if (s.settled() and !self.stackGesturing()) self.endStackSlide();
    }
    @memcpy(self.stack_placed[0..n], now[0..n]);
    self.stack_placed_len = n;
    self.stack_placed_tab = self.active_tab;
    self.stack_placed_grid = rect;
}

/// Log the glide a layout pass just planned or retargeted (`GHOZTTY_STACK_TRACE`):
/// every card's from, drawn, target and whether it folds.
pub fn traceStackPlan(self: *Window, why: []const u8, s: *const pane_stack_slide.Slide) void {
    stackTrace("stack trace plan {s} cards={d} strips={d} resting={}", .{ why, s.len, s.strips_len, self.stack_slide_last == null });
    for (s.items()) |c| {
        const view: *PaneView = @ptrFromInt(c.id);
        stackTrace("stack trace card hwnd={x} from={f} drawn={f} to={f} strip={} into={}", .{
            if (view.hwnd()) |h| @intFromPtr(h) else 0,
            traceRect(c.from),
            traceRect(c.drawn.round()),
            traceRect(c.to),
            c.strip != null,
            if (c.strip) |st| st.into else false,
        });
    }
}

/// The glide's time constant: Mac's, for a click's glide and a drag's alike
/// (T2268). `GHOZTTY_STACK_SLIDE_MS` stretches it so an acceptance script can
/// watch a card mid-slide (`pane_stack_slide.stretchedGlideMs`; 0 is no glide).
pub fn stackGlideMs() f64 {
    // pane-stack-unfold.ps1 -HoldControl's knob (T4385), debug builds only:
    // every card held at the size it slid from, the shape before T4385.
    if (comptime builtin.mode == .Debug) {
        pane_stack_slide.hold_from_control = std.process.hasEnvVarConstant("GHOZTTY_TEST_GLIDE_HOLD_FROM");
    }
    if (std.process.parseEnvVarInt("GHOZTTY_STACK_SLIDE_MS", u32, 10)) |ms| {
        return pane_stack_slide.stretchedGlideMs(@floatFromInt(ms));
    } else |_| {}
    return pane_stack_slide.glide_ms;
}

/// A divider or stack-grip drag is reshaping the row (Mac
/// `PaneStackState.isGesturing`).
pub fn stackGesturing(self: *const Window) bool {
    return self.dragging_split or self.grip_drag != null;
}

/// Stack the pane windows in the layout's paint order, bottom first (T2186,
/// T2132; Mac `PaneStageView` orders its card views the same way), so a card
/// sliding over or under its neighbour passes on the side the layout paints
/// it: a card tucking away goes under the run, not across it. Only the panes
/// are reordered among themselves - the topmost stays where it is and the
/// rest go beneath it - so no other child window changes place.
///
/// A pane already right under its neighbour is left alone, and the ones that
/// do move go in one batch (T2485 D21). Before, every pane was re-stacked with
/// its own `SetWindowPos`, moved or not, at the start of every fold: a z-order
/// change re-inserts a layered child in the compositor's tree, and a pane that
/// had not moved at all (run50 f298, run51 f294: pane 4) showed only the desk
/// for one frame. `GHOZTTY_STACK_ORDER=legacy` keeps the old shape for an A/B.
pub fn orderStackCards(self: *Window, tree: SplitTree(PaneView), grid: *const pane_stack_grid.Grid) void {
    _ = self;
    var ids: [pane_stack_slide.max_cards]pane_stack_grid.Id = undefined;
    var n: usize = 0;
    var it = tree.iterator();
    while (it.next()) |entry| {
        if (n == ids.len) break;
        if (pane_stash.isHidden(entry.view)) continue;
        const id = pane_stack_grid.viewId(entry.view);
        if (grid.placement(id) == null) continue;
        ids[n] = id;
        n += 1;
    }
    if (n < 2) return;
    pane_stack_layout.paintOrder(ids[0..n], &grid.result);
    const legacy = stackOrderLegacy();
    const flags: u32 = w32.SWP_NOMOVE | w32.SWP_NOSIZE | w32.SWP_NOACTIVATE | w32.SWP_NOOWNERZORDER;
    var t0: i64 = 0;
    if (stackTraceOn()) _ = w32.QueryPerformanceCounter(&t0);
    var hdwp: ?w32.HDWP = if (legacy) null else beginPaneBatch(n);
    var moved: usize = 0;
    var above: ?w32.HWND = null;
    var i = n;
    while (i > 0) {
        i -= 1;
        const view: *PaneView = @ptrFromInt(ids[i]);
        const h = view.hwnd() orelse continue;
        defer above = h;
        const a = above orelse continue;
        if (!legacy and w32.GetWindow(h, w32.GW_HWNDPREV) == a) continue;
        moved += 1;
        if (hdwp) |batch| {
            if (w32.DeferWindowPos(batch, h, a, 0, 0, 0, 0, flags)) |next| {
                hdwp = next;
                continue;
            }
            hdwp = null;
        }
        _ = w32.SetWindowPos(h, a, 0, 0, 0, 0, flags);
    }
    endPaneBatch(hdwp);
    if (stackTraceOn()) {
        var t1: i64 = 0;
        _ = w32.QueryPerformanceCounter(&t1);
        stackTrace("stack trace order qpc={d} end={d} panes={d} moved={d} legacy={}", .{ t0, t1, n, moved, legacy });
    }
}

/// `GHOZTTY_STACK_ORDER=legacy` (T2485 D21 A/B): re-stack every pane on its
/// own, the shape before the fix.
pub fn stackOrderLegacy() bool {
    const S = struct {
        var v: ?bool = null;
    };
    if (S.v) |v| return v;
    const v = if (std.process.getEnvVarOwned(std.heap.page_allocator, "GHOZTTY_STACK_ORDER")) |s| blk: {
        defer std.heap.page_allocator.free(s);
        break :blk std.mem.eql(u8, s, "legacy");
    } else |_| false;
    S.v = v;
    return v;
}

/// Ask each terminal folding into its strip for its last frame (T2457), so
/// the glide can carry the card as one picture - the frame cut by the
/// narrowing card and faded out over the tween - instead of the live pane
/// under a face on its own clock. A card that is no longer folding (a fold
/// turned back mid-glide) goes back to being its live pane.
pub fn armGlideSnaps(self: *Window, tree: SplitTree(PaneView)) void {
    const slide = if (self.stack_slide) |*s| s else return;
    const parent = self.hwnd orelse return;
    var it = tree.iterator();
    while (it.next()) |entry| {
        const view = entry.view;
        const id = pane_stack_grid.viewId(view);
        // A pane opening out of its strip (T2458; a viewer since T2635)
        // carries the frame it draws at its new size: placed there hidden by
        // `placeGrid`, asked for that frame by `paintStripFace` once it
        // stands at that size.
        if (slide.unfolding(id) and view.opensCarried()) {
            if (!view.glide_unfold) {
                view.glide_unfold = true;
                view.glide_snap_want = null;
                view.glide_landed = false;
            }
            if (view.glide_snap == .none) view.glide_snap = .waiting;
            continue;
        }
        if (view.glide_unfold) {
            // An opening turned back: its frame is the wrong size for a fold.
            if (view.surface()) |s| s.carried_hidden = false;
            view.glide_unfold = false;
            view.glide_snap_want = null;
            view.glide_snap = .none;
        }
        if (!slide.folding(id)) {
            view.glide_snap = .none;
            continue;
        }
        if (view.glide_snap != .none) continue;
        // The live arm of comp-glide-hold-onscreen.ps1 (T2822): the fold
        // never carries a frame, so its face is blended over the live pane.
        if (chrome_comp.debugKnob("GHOZTTY_DEBUG_GLIDE_LIVE_FACE")) continue;
        const h = view.hwnd() orelse continue;
        if (w32.GetWindowLongW(h, w32.GWL_STYLE) & w32.WS_VISIBLE_STYLE == 0) continue;
        const at = childClientRect(parent, h) orelse continue;
        if (at.width() <= 0 or at.height() <= 0) continue;
        if (view.glideSnapRequest(@intCast(at.width()), @intCast(at.height()))) view.glide_snap = .waiting;
    }
}

/// Ask an opening card's pane (T2458) for the frame it draws at the size it
/// now stands at, `at`, once per size: first when `placeGrid` has just put it
/// there hidden, again only if a drag re-sizes it mid-glide. The resize count
/// it starts from is the one the oracle holds at 0.
pub fn askOpeningFrame(view: *PaneView, at: pane_stack_grid.PxRect) void {
    const w = at.width();
    const h = at.height();
    if (w <= 0 or h <= 0) return;
    if (view.glide_snap_want) |want| if (want.w == w and want.h == h) return;
    if (!view.glideSnapRequestExact(@intCast(w), @intCast(h))) return;
    if (view.glide_snap_want == null) view.glide_resizes_at = view.resizeCount();
    view.glide_snap_want = .{ .w = w, .h = h };
}

/// Where the slide under way has card `id`'s pane drawn right now, or null when
/// it is not sliding: it sits at its slot.
pub fn stackSlideRect(self: *Window, id: pane_stack_grid.Id) ?pane_stack_grid.PxRect {
    if (self.stack_slide) |*s| return s.rect(id);
    return null;
}

/// The card that card `id` shows right now: where its pane is, at the size it
/// slides to (`pane_stack_slide.cardOf`). Null when it is not sliding.
pub fn stackSlideCardRect(self: *Window, id: pane_stack_grid.Id) ?pane_stack_grid.PxRect {
    if (self.stack_slide) |*s| return s.cardRect(id);
    return null;
}

/// Start the glide's clock, or leave it running (T2268): a glide resting under
/// a drag starts again from now, so the time it rested is not one long frame.
///
/// "Running" is asked of the clock, not read off `stack_slide_last` alone
/// (T4696): one planned with no window to tick it left that set for good, and
/// every later glide in the workspace stopped before it began.
pub fn runStackSlide(self: *Window) void {
    const now = std.time.Instant.now() catch return self.endStackSlide();
    const h = self.hwnd orelse return self.endStackSlide();
    if (self.stack_slide_last) |last| {
        if (!frame_clock.stalled(FrameClock.isArmed(h, STACK_SLIDE_TIMER_ID), now.since(last))) return;
        log.warn("stack glide clock was not running; started again (T4696)", .{});
    }
    if (!FrameClock.arm(h, STACK_SLIDE_TIMER_ID, STACK_SLIDE_TICK_MS)) return self.endStackSlide();
    self.stack_slide_last = now;
    self.stack_slide_fresh = true;
    self.glide_stall_due = !glideStallAtUnfold();
    self.glide_unfold_stalled = false;
    // T3987: the split's CPU column needs the cycle rate; measured here, at
    // arm, so no tick's cost carries the calibration spin.
    if (self.drag_perf_on) stall_probe.ensureCalibrated();
    // T2480: when the glide was declared, on the clock the film's frames
    // carry (QPC), so glide-start-latency can split click-to-first-motion
    // into the click's pass, the wait for the first tick, and the compose.
    var q: i64 = 0;
    _ = w32.QueryPerformanceCounter(&q);
    log.debug("stack glide armed qpc={d}", .{q});
}

/// `GHOZTTY_DEBUG_GLIDE_STALL_AT=unfold` (debug builds, T2779): the
/// `GHOZTTY_DEBUG_GLIDE_STALL_MS` stall lands not after a glide's first
/// tick but after the tick on which an opening card's carried content is
/// well in (`paintStripFace`) - the unfold arm of
/// comp-glide-hold-onscreen.ps1, which has to see that content on film
/// before the stall to tell a declared unfold from a stepped one.
pub fn glideStallAtUnfold() bool {
    if (comptime builtin.mode != .Debug) return false;
    const S = struct {
        var v: ?bool = null;
    };
    if (S.v) |v| return v;
    const v = if (std.process.getEnvVarOwned(std.heap.page_allocator, "GHOZTTY_DEBUG_GLIDE_STALL_AT")) |raw| blk: {
        defer std.heap.page_allocator.free(raw);
        break :blk std.mem.eql(u8, std.mem.trim(u8, raw, " \t\r\n"), "unfold");
    } else |_| false;
    S.v = v;
    return v;
}

/// The glide's debug stall, if this tick owes it - always at the END of a
/// tick (T2855): a busy thread lands between frames, never between the grid's
/// commit and the sidebar column's declaration in one frame. Before T2855 it
/// sat mid-tick, so the column was declared only after the stall and the film
/// read a column frozen beside a gliding grid that no real hitch produces.
pub fn glideStallIfDue(self: *Window) void {
    if (!self.glide_stall_due) return;
    self.glide_stall_due = false;
    glideDebugStall();
}

/// `GHOZTTY_DEBUG_GLIDE_STALL_MS=<n>` (debug builds, T2572): block the
/// window's thread for n ms once a glide's first frame is up - the on-screen
/// oracle's stand-in for a busy UI thread (the
/// `GHOZTTY_DEBUG_BELL_FADE_STALL_MS` shape). A glide the compositor runs
/// moves on through it; one stepped from here freezes.
pub fn glideDebugStall() void {
    if (comptime builtin.mode != .Debug) return;
    const raw = std.process.getEnvVarOwned(std.heap.page_allocator, "GHOZTTY_DEBUG_GLIDE_STALL_MS") catch return;
    defer std.heap.page_allocator.free(raw);
    const ms = std.fmt.parseInt(u32, std.mem.trim(u8, raw, " \t\r\n"), 10) catch return;
    if (ms == 0) return;
    log.info("stack glide debug stall ms={d}", .{ms});
    std.Thread.sleep(@as(u64, @min(ms, 5000)) * std.time.ns_per_ms);
}

/// Stop the clock of a glide that has caught up under a drag (Mac: "caught up:
/// rest until the layout moves again"). The cards stay where they are - at
/// their slots - and the next layout the hand makes wakes it.
pub fn restStackSlide(self: *Window) void {
    self.stack_slide_last = null;
    self.glide_tick_prev = null;
    if (self.hwnd) |h| FrameClock.disarm(h, STACK_SLIDE_TIMER_ID);
}

/// The window's composition host, batching from here to its `flush`, when a
/// pane of the active tab is in its tree (T2571); null when no pane is, or a
/// batch is already open.
pub fn treeGlideBatch(self: *Window) ?*chrome_comp.Host {
    const h = if (self.chrome_host) |*host| host else return null;
    if (h.defer_commit or self.tab_count == 0) return null;
    var it = self.tab_trees[self.active_tab].iterator();
    while (it.next()) |entry| {
        const s = entry.view.surface() orelse continue;
        if (s.tree_visual == null) continue;
        h.beginBatch();
        return h;
    }
    return null;
}

/// The acceptance oracle for T2571, once per glide, from the pass that lands
/// it: how many times a pane's child window was moved for it (every moving
/// pane on every tick on the window path; once a pane, at the landing, in the
/// composition tree) and how many visual-only moves stood in for the rest.
pub fn reportGlideMoves(self: *Window) void {
    if (!self.glide_moves_report or self.stack_slide != null) return;
    log.debug("stack glide child moves={d} visual_moves={d} panes={d}", .{ self.glide_child_moves, self.glide_tree_moves, self.leafCount(self.active_tab) });
    if (self.glide_desk_mark) |m| log.info("stack glide desk composed={d} card_composed={d} area_permille={d} full_card_moves={d} wholes={d}", .{
        self.pane_desk.memo_misses -% m.misses,
        self.pane_desk.memo_card_misses -% m.card_misses,
        self.pane_desk.composed_permille -% m.permille,
        self.desk_full_moves -% m.full_moves,
        self.tree_wholes_up,
    });
    // T2828's oracle (comp-glide-hold-onscreen.ps1 .21): how many of the
    // glide's ticks ran the layout pass, and how many only stepped it.
    log.info("stack glide landing timer laid={d} quiet={d}", .{ self.glide_laid_ticks, self.glide_quiet_ticks });
    self.glide_desk_mark = null;
    self.glide_moves_report = false;
    self.glide_child_moves = 0;
    self.glide_tree_moves = 0;
    self.glide_laid_ticks = 0;
    self.glide_quiet_ticks = 0;
}

/// A landed glide's mean tick, split by phase, with the UI thread's own CPU
/// (T3987): `frame-clock.ps1` G2 prints it beside the stack row, so a lit
/// run that reads the tick over the frame also names the phase and whether
/// the time was work or a wait. Info, like the glide lines above: only
/// `GHOZTTY_PERF` gets here. The split starts over either way.
pub fn reportGlideSplit(self: *Window) void {
    const s = self.glide_split;
    self.glide_split.reset();
    if (!self.drag_perf_on or s.ticks == 0) return;
    log.info("stack glide split ticks={d} cost_mean_us={d} cpu_mean_us={d} offcpu_mean_us={d} " ++
        "step_us={d} place_us={d} paint_us={d} cards_us={d} overlay_us={d} wait_us={d} flush_us={d} side_us={d} rest_us={d} " ++
        "top={s} period_us={d}", .{
        s.ticks,
        s.meanCostUs(),
        s.meanCpuUs(),
        s.meanOffCpuUs(),
        s.mean(.step),
        s.mean(.place),
        s.mean(.paint),
        s.mean(.cards),
        s.mean(.overlay),
        s.mean(.wait),
        s.mean(.flush),
        s.mean(.side),
        s.mean(.rest),
        @tagName(s.top()),
        FrameClock.periodNs() / std.time.ns_per_us,
    });
}

/// The desk's compose counters as a stack glide starts (T2793); a glide that
/// takes over one under way keeps the first one's.
pub fn markGlideDesk(self: *Window) void {
    if (self.stack_slide != null and self.glide_desk_mark != null) return;
    self.glide_desk_mark = .{ .misses = self.pane_desk.memo_misses, .card_misses = self.pane_desk.memo_card_misses, .permille = self.pane_desk.composed_permille, .full_moves = self.desk_full_moves };
}

/// Give back the snapshot pixels of every pane in `tab` that nothing reads
/// any more (T3001): not while the tab is in hero mode (its carousel paints
/// them), not a pane whose glide still carries its frame, not the pane a
/// drag is carrying (its ghost may be waiting on one). At pane size the
/// landing buffer and the DIB are two full copies of the pane, kept until the
/// pane closed before this.
pub fn releaseIdleSnapshots(self: *Window, tab: usize) void {
    if (tab >= self.tab_count or self.tab_hero_active[tab]) return;
    var it = self.tab_trees[tab].iterator();
    while (it.next()) |entry| {
        const v = entry.view;
        if (v.glide_snap != .none) continue;
        if (self.rearrange_drag) |d| if (d.view == v) continue;
        v.releaseSnapshot();
    }
}

/// While a motion carries panes through the window tree, a viewer whose page
/// and address band are both composition visuals has its host window faded
/// to alpha 1 (T4074): DWM sometimes shows the host's window-tree move a
/// compose before the commit that moves the visuals, and the host's own band
/// then shows a step ahead of the page. Put back when the motion ends.
/// `GHOZTTY_VIEWER_DRAG_FADE=0` opts out. Every tab, so a pane is never left
/// faded behind a tab switch. Callers go through `syncViewerDragFade`.
pub fn fadeViewerHosts(self: *Window, on: bool) void {
    if (on and !viewer_comp.dragFadeEnabled()) return;
    for (0..self.tab_count) |tab| {
        var it = self.tab_trees[tab].iterator();
        while (it.next()) |entry| {
            const v = entry.view.viewer() orelse continue;
            if (on and tab != self.active_tab) continue;
            v.setDragFade(on);
        }
    }
}

/// The motions that move a viewer's host through the window tree (T4345):
/// a divider drag (T4074), the pane sidebar's edge drag, and a stack glide
/// (a fold, an unfold, the grid gliding for the sidebar column). The host
/// stays faded while ANY of them runs - a glide that outlives the divider
/// drag that started it keeps it faded until it lands - and is shown again
/// once none does. Each begin and end asks; a repeat is a no-op per viewer.
pub fn viewerDragFadeWanted(self: *const Window) bool {
    return self.dragging_split or self.sidebar_edge_dragging or self.stack_slide != null;
}

pub fn syncViewerDragFade(self: *Window) void {
    self.fadeViewerHosts(self.viewerDragFadeWanted());
}

pub fn endStackSlide(self: *Window) void {
    self.restStackSlide();
    // The pass that lands it reports what the glide moved (T2571).
    const was_sliding = self.stack_slide != null;
    if (was_sliding) self.glide_moves_report = true;
    self.stack_slide = null;
    pane_arrival_comp.land(self);
    if (was_sliding) self.syncViewerDragFade();
    self.stack_slide_column_t0 = null;
    self.releaseColumnCommitHold();
    // Ended from inside a tick, the tick reports once its own cost is in.
    if (was_sliding and !self.glide_in_tick) self.reportGlideSplit();
    if (comptime builtin.mode == .Debug) {
        if (was_sliding) self.logShownStrips("settled");
    }
    // The ring's lines go out once nothing is moving any more (T2485 D17).
    if (!self.dragging_split) flushStackTrace();
    // Every card is a live pane again (T2457), and one that opened says how
    // often it was resized on the way once it is placed (T2458).
    for (0..self.tab_count) |tab| {
        var it = self.tab_trees[tab].iterator();
        while (it.next()) |entry| {
            const v = entry.view;
            if (v.glide_unfold and v.glide_snap_want != null) v.glide_landed = true;
            if (v.surface()) |s| s.carried_hidden = false;
            v.glide_snap = .none;
            v.glide_unfold = false;
            v.glide_snap_want = null;
        }
        // The frames the glide carried are drawn for the last time (T3001).
        self.releaseIdleSnapshots(tab);
    }
    // A sidebar card following this glide lands with it (T2406).
    if (self.stack_slide_column) {
        self.stack_slide_column = false;
        if (self.sidebar) |sb| sb.gridStepped();
    }
    // The glide a divider drag left settling has landed: the regions the
    // drag held are cut now (T2874), not on each settling tick.
    if (!self.dragging_split and !self.divider_drag_ending) self.releaseDragRegions();
}

/// How far the grid's leading edge is drawn from its place while it glides
/// for the pane sidebar's collapse or expand (T2406, Mac 7e2d0a9da
/// `PaneStageView.leadingLag`), for the sidebar's card to follow; null when
/// no such glide is under way, and the card eases on its own clock.
pub fn paneSidebarFollowLag(self: *const Window) ?i32 {
    if (!self.stack_slide_column) return null;
    const s = if (self.stack_slide) |*v| v else return null;
    return s.leadingLag();
}

/// Hand the pane sidebar's column glide to the compositor whole (T2827):
/// the column window `sb_hwnd` is drawn, for the rest of the grid glide it
/// follows, by one visual in the window's face layer - `band` (the frame it
/// left, over the desk where that frame does not reach) with `content` (the
/// frame it goes to, likewise) over it at a strength running from
/// `from_opacity` to 1, both `band.w` x `band.h` and never moved, cut at the
/// column's right edge, which runs from `w0` to `to_w` on the grid glide's
/// follower. That is `PaneSidebar.paintColumn`'s crossfade by how far the
/// card is between its widths, played by the compositor: the edge goes
/// where the grid's leading card goes (both on the same follower over the
/// same distance, declared in the same tick), so the gutter between them
/// holds through a busy window thread instead of opening and closing. The
/// cut is `edge_inset` inside the column's edge - where the card's edge is,
/// the column's trailing margin past it (T2872) - and the narrower picture's
/// card reaches the whole picture, so the cut IS the card's edge. The
/// face layer is over every child window, so the column window under it is
/// placed once (`PaneSidebar.gridStepped`) and its pixels are not seen
/// until the landing drops this. False - the column is stepped as before -
/// off the composition tree, under `GHOZTTY_GLIDE_DECLARE=0`, under a test's
/// forced slow frames, or when the host cannot take it.
///
/// `motion` is the curve the edge and the strength run on (T2856): the grid
/// glide's follower (`.follow`), or - a column with no grid glide to follow -
/// its own ease (`.ease`, `PaneSidebar`'s clock: `w0`/`from_opacity` are the
/// glide's start, and what is declared is the part of the curve left
/// `elapsed_ms` into it, so the compositor picks it up where the clock has it).
pub fn declareSidebarColumn(self: *Window, sb_hwnd: w32.HWND, band: chrome_comp.FacePic, content: chrome_comp.FacePic, w0: i32, to_w: i32, edge_inset: i32, from_opacity: f32, motion: SidebarColumnMotion) bool {
    if (!faceCompWanted() or !glideDeclareOn() or !sidebarColumnDeclareOn() or self.stack_slide_dt_ms != null) return false;
    if (w0 == to_w) return false;
    const host = if (self.chrome_host) |*h| h else return false;
    if (!host.faceAvailable()) return false;
    const parent = self.hwnd orelse return false;
    if (band.w < @max(w0, to_w) or content.w != band.w or content.h != band.h or band.h <= 0) return false;
    var wr: w32.RECT = undefined;
    if (w32.GetWindowRect(sb_hwnd, &wr) == 0) return false;
    var o: w32.POINT = .{ .x = wr.left, .y = wr.top };
    if (w32.ScreenToClient(parent, &o) == 0) return false;
    const ox: f32 = @floatFromInt(o.x);
    const oy: f32 = @floatFromInt(o.y);
    const bottom = oy + @as(f32, @floatFromInt(band.h));
    const from: comp_tree.FacePose = .{
        .clip = .{ .left = ox, .top = oy, .right = ox + @as(f32, @floatFromInt(w0 - edge_inset)), .bottom = bottom },
        .content_x = ox,
        .content_y = oy,
        .opacity = std.math.clamp(from_opacity, 0, 1),
    };
    var to = from;
    to.clip.right = ox + @as(f32, @floatFromInt(to_w - edge_inset));
    to.opacity = 1;
    var segs: [comp_overlay.follower_segments]comp_overlay.Cubic = undefined;
    var curve: []const comp_overlay.Cubic = &segs;
    var span_s: f64 = 0;
    switch (motion) {
        .follow => |joined| {
            if (!self.stack_slide_column) return false;
            const slide = if (self.stack_slide) |*s| s else return false;
            const dist = comp_tree.FacePose.distance(from, to);
            var whole: [comp_overlay.follower_segments]comp_overlay.Cubic = undefined;
            const whole_s = comp_overlay.fitFollower(dist, slide.tau_ms / 1000.0, pane_stack_slide.snap_px, &whole);
            // Joined into the grid's follower where its leading card started
            // it (T2872): `from` is the glide's start, and the part already
            // run - up to now, after the pictures were made - is cut off.
            const elapsed_s: f64 = if (joined) |t0| blk: {
                const now = std.time.Instant.now() catch break :blk 0;
                break :blk @as(f64, @floatFromInt(now.since(t0))) / std.time.ns_per_s;
            } else 0;
            curve = comp_overlay.tailOf(&whole, elapsed_s, &segs);
            span_s = whole_s - elapsed_s;
        },
        .ease => |e| {
            const left = sidebar_transition.easeTail(e.ms, e.elapsed_ms, &segs);
            curve = left.curve;
            span_s = left.span_s;
        },
    }
    if (span_s <= 0 or curve.len == 0) return false;
    // T2480/T2872: stamp the commit that carries the column's path up, on the
    // film's clock, beside the grid's.
    chrome_comp.stamp_next_commit = true;
    host.faceDeclare(&self.sidebar_face, .{
        .band = band,
        .band_x = o.x,
        .band_y = o.y,
        .name = null,
        .content = content,
        .from = from,
        .to = to,
        .curve = curve,
        .span_s = span_s,
    }) catch |err| {
        const f = chrome_comp.Host.lastFailure();
        log.warn("pane sidebar column declare failed ({}) at {s}: hr=0x{x:0>8}; the column is stepped", .{ err, f.stage, chrome_comp.hex(f.hr) });
        host.faceDrop(&self.sidebar_face);
        return false;
    };
    // The acceptance oracle (pane-sidebar-glide.ps1 -Tree) reads this.
    log.info("pane sidebar column declared from={d} to={d} at={d},{d} h={d} opacity={d:.3}->1 span_ms={d:.0} motion={s}", .{ w0, to_w, o.x, o.y, band.h, from.opacity, span_s * 1000, @tagName(motion) });
    return true;
}

/// What a declared sidebar column glide runs on (T2856,
/// `declareSidebarColumn`).
pub const SidebarColumnMotion = union(enum) {
    /// The grid glide's follower, on its time constant, joined where the
    /// grid's leading card started it at this instant (T2872; null: from
    /// now).
    follow: ?std.time.Instant,
    /// Its own ease, `ms` long, `elapsed_ms` of it already run.
    ease: struct { ms: u64, elapsed_ms: u64 },
};

/// Let go of the commits held for the sidebar column's declaration (T2872,
/// `column_commit_hold`): the leading card's path and the column's go up
/// together now. A no-op with none held, so every way out may call it.
pub fn releaseColumnCommitHold(self: *Window) void {
    if (!self.column_commit_hold) return;
    self.column_commit_hold = false;
    if (self.chrome_host) |*h| h.releaseHold() catch |err| {
        log.warn("sidebar column commit hold release failed ({})", .{err});
    };
}

/// Whether the leading pane's commit is being held for the sidebar column's
/// declaration (T2872): declared now, the column goes up in that same commit,
/// so its follower starts with the grid's - from the glide's start, nothing
/// to join.
pub fn columnCommitHeld(self: *const Window) bool {
    return self.column_commit_hold;
}

/// When the grid glide the sidebar column follows started on the compositor
/// (T2872, `stack_slide_column_t0`): a followed column declared from the
/// glide's start width joins its follower this far in. Null with no such
/// glide, or none of its panes declared.
pub fn paneSidebarFollowT0(self: *const Window) ?std.time.Instant {
    if (!self.stack_slide_column) return null;
    return self.stack_slide_column_t0;
}

/// The time constant of the grid glide the sidebar column follows, in
/// seconds (T2856): what a followed declaration's follower runs on, so the
/// column can say where the compositor has its edge when its landing moves.
/// Null with no such glide.
pub fn paneSidebarFollowTauS(self: *const Window) ?f64 {
    if (!self.stack_slide_column) return null;
    const s = if (self.stack_slide) |*v| v else return null;
    return s.tau_ms / 1000.0;
}

var sidebar_column_declare_state: ?bool = null;

/// `GHOZTTY_SIDEBAR_COLUMN_DECLARE=0` (T2855) steps the sidebar column from
/// the window's thread while the grid beside it stays declared - the T2827
/// regression on its own, and the negative control of the on-screen gutter
/// film (comp-glide-hold-onscreen.ps1 `-Arms sidebar -NoColumnDeclare`).
/// `GHOZTTY_GLIDE_DECLARE=0` cannot be that control: it steps both, and two
/// shapes frozen together hold their gutter.
pub fn sidebarColumnDeclareOn() bool {
    if (sidebar_column_declare_state) |v| return v;
    var buf: [8]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const raw = std.process.getEnvVarOwned(fba.allocator(), "GHOZTTY_SIDEBAR_COLUMN_DECLARE") catch null;
    const v = if (raw) |s| !std.mem.eql(u8, s, "0") else true;
    sidebar_column_declare_state = v;
    return v;
}

/// Take the sidebar column's declared glide (T2827) off the compositor, if
/// one is up. Commits.
pub fn dropSidebarColumn(self: *Window) void {
    if (!self.sidebar_face.live()) return;
    if (self.chrome_host) |*h| h.faceDrop(&self.sidebar_face) else chrome_comp.Host.releaseFace(&self.sidebar_face);
}

/// Hold or release every terminal's grid for the drag under way (T2459,
/// `drag_hold.zig`). `acquire_only` is the top of a layout pass, before its
/// batch sizes anything: there a pass only takes holds, so the size it gives
/// a pane lands while still held and the pass's end releases it - the
/// motion's last size is applied once, not once before the pass and again
/// after it.
pub fn syncDragHolds(self: *Window, comptime acquire_only: bool) void {
    const gesturing = self.holdGesturing();
    const glide_resizing = if (self.stack_slide) |*s| s.resize else false;
    if (!gesturing and !glide_resizing) self.drag_hold_quiet = false;
    const want = drag_hold.wanted(.{
        .gesturing = gesturing,
        .glide_resizing = glide_resizing,
        .quiet = self.drag_hold_quiet,
        .disabled = self.drag_hold_off,
    });
    if (acquire_only and !want) return;
    var held: u32 = 0;
    var released: u32 = 0;
    for (0..self.tab_count) |tab| {
        var it = self.tab_trees[tab].iterator();
        while (it.next()) |entry| {
            const s = entry.view.surface() orelse continue;
            const on = drag_hold.holds(want, tab == self.active_tab, entry.view.glide_unfold);
            if (s.resize_held == on or (acquire_only and !on)) continue;
            s.setResizeHold(on);
            if (on) held += 1 else released += 1;
        }
    }
    // The acceptance oracle (stack-drag-hold.ps1).
    if (held + released > 0) log.debug("drag hold held={d} released={d}", .{ held, released });
}

/// A hand reshaping the panes: a divider or grip drag (T2459), the
/// window's edge in the held arm (T2623), or the pane sidebar's edge (T4298).
pub fn holdGesturing(self: *const Window) bool {
    return self.stackGesturing() or self.edge_sizing or self.sidebar_edge_dragging;
}

/// A step of an edge drag that sizes the window (T2623), before its
/// pre-layout sizes any pane: the terminals hold, and the rest clock starts
/// over - so the grid takes a size once per rest and once at release.
pub fn noteEdgeMotion(self: *Window, wp: *const w32.WINDOWPOS) void {
    if (!self.in_size_loop or wp.flags & resize_prelayout.swp_nosize != 0) return;
    if (!resize_content.edgeHolds(Surface.contentMode(), true)) return;
    self.edge_sizing = true;
    self.noteDragMotion();
}

/// A divider or grip drag moved (T2459): the terminals hold again, and the
/// rest clock starts over.
pub fn noteDragMotion(self: *Window) void {
    self.drag_hold_quiet = false;
    if (self.hwnd) |h| _ = w32.SetTimer(h, DRAG_QUIET_TIMER_ID, drag_hold.quiet_ms, null);
}

/// The hand has rested (T2459): once any glide has caught up, the terminals
/// take the size the layout has them at. After the drag the same clock is the
/// sweep that makes sure nothing is left held: it runs until nothing is live.
pub fn dragQuietTick(self: *Window) void {
    const gesturing = self.holdGesturing();
    const glide_resizing = if (self.stack_slide) |*s| s.resize else false;
    const glide_moving = if (self.stack_slide) |*s| self.stack_slide_last != null and !s.settled() else false;
    if (gesturing and !drag_hold.quietReleases(gesturing, glide_moving)) return;
    if (!gesturing and glide_resizing) return;
    if (self.hwnd) |h| _ = w32.KillTimer(h, DRAG_QUIET_TIMER_ID);
    if (gesturing) self.drag_hold_quiet = true;
    self.syncDragHolds(false);
}

/// A drag let go (T2268; Mac `onGestureEnd`): a glide resting under it is
/// over, and one still catching up runs on and ends when it does.
pub fn stackDragEnded(self: *Window) void {
    const s = &(self.stack_slide orelse return);
    if (!s.settled()) return self.runStackSlide();
    self.endStackSlide();
    // A tree pane the glide moved without its window (T2571) has its window
    // placed now, whether or not the drag's end lays out.
    if (self.treeGlideUnlanded()) self.layoutSplitsLive();
}

var landing_timer_state: ?bool = null;

/// Whether a glide's ticks may skip the live layout pass once everything on
/// the move is declared (T2828): the composition pane tree with declared
/// glides and no forced slow frames. `GHOZTTY_GLIDE_LANDING_TIMER=0` lays out
/// on every tick again - the A/B and the negative control of
/// comp-glide-hold-onscreen.ps1's .21.
pub fn landingTimerOn(self: *const Window) bool {
    if (!faceCompWanted() or !glideDeclareOn() or !glideTreeOn()) return false;
    if (self.stack_slide_dt_ms != null or self.chrome_host == null) return false;
    if (landing_timer_state) |v| return v;
    var buf: [8]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const raw = std.process.getEnvVarOwned(fba.allocator(), "GHOZTTY_GLIDE_LANDING_TIMER") catch null;
    const v = if (raw) |r| !std.mem.eql(u8, r, "0") else true;
    landing_timer_state = v;
    return v;
}

var header_quiet_state: ?bool = null;

/// pane-sidebar-glide.ps1's header negative control (T4410): a debug build
/// with `GHOZTTY_TEST_HEADER_QUIET=1` lets a glide go quiet under the pane
/// headers again, as before T4410.
fn headerQuietControl() bool {
    if (comptime builtin.mode != .Debug) return false;
    if (header_quiet_state) |v| return v;
    var buf: [8]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const raw = std.process.getEnvVarOwned(fba.allocator(), "GHOZTTY_TEST_HEADER_QUIET") catch null;
    const v = if (raw) |r| std.mem.eql(u8, r, "1") else false;
    header_quiet_state = v;
    return v;
}

/// Whether everything glide `s` still moves is on the compositor (T2828):
/// every card on its way with its pane's path declared (or its pane hidden
/// under a face) and, going into or out of its strip, its face declared;
/// every moving strip on its declared face; the sidebar column it carries
/// declared; and no carried frame still on its way from a renderer, whose
/// landing declares a face again. One card or strip stepped from frames is
/// enough to keep the layout pass on every tick.
pub fn glideAllDeclared(self: *Window, s: *const pane_stack_slide.Slide) bool {
    // The pane headers (T4410, Mac 5d120b9f1d) are GDI painters over the
    // desk, laid by the layout pass at each card as it is drawn. A quiet tick
    // lays nothing, so through a sidebar glide every header stood where the
    // glide started while its terminal slid away under it, and jumped to its
    // card on the landing. While any shows, every tick is laid.
    if (!headerQuietControl() and self.rearrangeHeadersBox() != null) return false;
    if (self.stack_slide_column) {
        const sb = self.sidebar orelse return false;
        if (!sb.columnDeclared()) return false;
    }
    for (s.items()) |c| {
        if (s.rect(c.id) == null) continue;
        const view: *PaneView = @ptrFromInt(c.id);
        if (view.glide_snap == .waiting) return false;
        const sf = view.surface() orelse return false;
        if (sf.tree_visual == null) return false;
        const h = view.hwnd() orelse return false;
        const shown = w32.GetWindowLongW(h, w32.GWL_STYLE) & w32.WS_VISIBLE_STYLE != 0;
        if (shown and sf.tree_glide_decl == null) return false;
        if (c.strip != null) {
            const f = view.strip_face orelse return false;
            const d = f.decl orelse return false;
            // A frame landed since the face was declared - an opening card's
            // band-only face, or a fold's frame replaced: the pass declares
            // it again with the frame it carries now.
            if (view.glide_snap == .ready and !d.live) {
                const fr = view.glideFrame();
                const now_id: ?strip_face.FaceDecl.ContentId = if (fr) |x| .{ .ptr = @intFromPtr(x.pixels.ptr), .w = x.w, .h = x.h } else null;
                if (!strip_face.FaceDecl.ContentId.eql(now_id, d.content)) return false;
            }
        } else if (!shown) return false;
    }
    for (s.stripItems()) |g| {
        if (s.movingStrip(g.id) == null) continue;
        const view: *PaneView = @ptrFromInt(g.id);
        const f = view.strip_face orelse return false;
        if (f.decl == null or f.still == null) return false;
    }
    return true;
}

/// One frame of the glide: every card eased toward its slot by the time since
/// the last (Mac `PaneStageView.stepGlide`). Once every card has caught up the
/// glide ends and lays every card out at its slot - which is where a card that
/// changes size takes its new size, once - unless a drag is still under way,
/// when it rests instead until the hand moves the layout again.
pub fn stackSlideTick(self: *Window) void {
    self.releaseColumnCommitHold();
    const s = if (self.stack_slide) |*sl| sl else {
        self.restStackSlide();
        return;
    };
    const now = std.time.Instant.now() catch {
        self.endStackSlide();
        self.layoutSplits();
        return;
    };
    var dt: f64 = if (self.stack_slide_last) |last|
        @as(f64, @floatFromInt(now.since(last))) / std.time.ns_per_ms
    else
        0;
    if (self.stack_slide_fresh) {
        self.stack_slide_fresh = false;
        const period_ms = @as(f64, @floatFromInt(FrameClock.periodNs())) / std.time.ns_per_ms;
        dt = frame_clock.firstFrame(dt, period_ms);
        var q: i64 = 0;
        _ = w32.QueryPerformanceCounter(&q);
        log.debug("stack glide first tick qpc={d} period_us={d}", .{ q, FrameClock.periodNs() / std.time.ns_per_us });
    }
    self.stack_slide_last = now;
    // T2952: the tick's own CPU, its window blits and DWM's composes, for
    // the `stack trace stall` line below.
    if (stackTraceOn()) stall_probe.tickBegin();
    defer stall_probe.armed = false;
    // A test's slow frames (T2442, stack-fold-slide.ps1 -SlowFrames): the
    // frame time the user's window had under a drag, on a box whose own
    // frames are quick.
    if (self.stack_slide_dt_ms) |ms| dt = ms;
    // T2448: time this tick, and its distance from the last one, for the
    // glide line `reportGlideCost` writes when the drag ends.
    const gap_us: ?u64 = if (self.glide_tick_prev) |p| now.since(p) / std.time.ns_per_us else null;
    self.glide_tick_prev = now;
    // T2455: what the UI thread did since the last tick ended, and whether
    // this tick composes the whole desk - so the widest gap names its owner.
    const between = self.glideBetween();
    const misses0 = self.pane_desk.memo_misses;
    const partial0 = self.pane_desk.memo_partial;
    var step_us: u64 = 0;
    var flush_us: u64 = 0;
    var side_us: u64 = 0;
    // A quiet tick (T2828) ran no layout pass: the pass's parts below hold
    // the last laid tick's, so they read as nothing on this one.
    var laid = true;
    const cycles0: u64 = if (self.drag_perf_on) stall_probe.threadCycles() else 0;
    self.glide_in_tick = true;
    // Registered first, so it runs after the split's `add` below: the tick
    // that lands the glide is in the glide's split.
    defer {
        self.glide_in_tick = false;
        if (self.stack_slide == null) self.reportGlideSplit();
    }
    defer if (self.drag_perf_on) {
        const cost_us = if (std.time.Instant.now()) |e| e.since(now) / std.time.ns_per_us else |_| 0;
        // T3987: a laid tick's parts into the glide's split; a quiet one
        // (T2828) ran no pass and would only dilute the means.
        if (laid) self.glide_split.add(cost_us, stall_probe.cyclesToUs(stall_probe.threadCycles() -% cycles0), .{
            .step_us = step_us,
            .wait_us = self.frame_wait_last_us,
            .place_us = self.frame_place_us,
            .paint_us = self.frame_paint_us,
            .cards_us = self.frame_cards_us,
            .overlay_us = self.frame_overlay_us,
            .flush_us = flush_us,
            .side_us = side_us,
        });
        const vc = ViewerPane.sync_cost;
        const full = (self.pane_desk.memo_misses -% misses0) > (self.pane_desk.memo_partial -% partial0);
        self.glide_stats.record(
            .{
                .cost_us = cost_us,
                .viewer_us = if (laid and vc.count > 0) vc.total_ns / std.time.ns_per_us else null,
                .desk_full = full,
                .parts = if (laid) .{
                    .step_us = step_us,
                    .layout_us = self.frame_layout_us,
                    .resize_us = self.frame_resize_us,
                    .waits = @intCast(@min(self.frame_wait_count, std.math.maxInt(u32))),
                    .wait_us = self.frame_wait_last_us,
                    .place_us = self.frame_place_us,
                    .paint_us = self.frame_paint_us,
                    .cards_us = self.frame_cards_us,
                    .overlay_us = self.frame_overlay_us,
                    .flush_us = flush_us,
                } else .{
                    .step_us = step_us,
                    .layout_us = 0,
                    .resize_us = 0,
                    .waits = 0,
                    .wait_us = 0,
                    .place_us = 0,
                    .paint_us = 0,
                    .cards_us = 0,
                    .overlay_us = 0,
                    .flush_us = 0,
                },
            },
            gap_us,
            FrameClock.periodNs() / std.time.ns_per_us,
            between,
        );
        self.glide_between_mark = self.glideMark();
    };
    const step_t = if (self.drag_perf_on) std.time.Instant.now() catch null else null;
    const caught0 = s.caughtUp();
    const done = s.step(dt);
    pane_arrival_comp.tick(self, s);
    if (step_t) |t0| step_us = if (std.time.Instant.now()) |e| e.since(t0) / std.time.ns_per_us else |_| 0;
    // The landing timer (T2828): with everything on the move declared to the
    // compositor, a tick that lands nothing has nothing for the layout pass
    // to place or paint - it only keeps the glide's model in step, for the
    // landing and for a retarget to start from.
    const quiet = glide_landing_timer.quiet(.{
        .enabled = self.landingTimerOn(),
        .done = done,
        .gesturing = self.stackGesturing(),
        .resizing = s.resize,
        .layout_pending = self.drag_layout_pending,
        .caught_before = caught0,
        .caught_after = s.caughtUp(),
        .all_declared = self.glideAllDeclared(s),
    });
    // The acceptance oracle (pane-sidebar-glide.ps1, T2417): a strip that
    // stays a strip moves through the glide rather than jumping.
    for (s.stripItems()) |sg| if (s.movingStrip(sg.id)) |m| {
        log.debug("stack strip glide left={d} top={d} right={d} bottom={d}", .{ m.left, m.top, m.right, m.bottom });
    };
    if (comptime builtin.mode == .Debug) self.logShownStrips("glide");
    const end_t = if (done and self.drag_perf_on) std.time.Instant.now() catch null else null;
    if (done) {
        if (self.stackGesturing()) self.restStackSlide() else self.endStackSlide();
    }
    const end_us: u64 = if (end_t) |t0| (if (std.time.Instant.now()) |e| e.since(t0) / std.time.ns_per_us else |_| 0) else 0;
    if (quiet) {
        laid = false;
        self.glide_quiet_ticks += 1;
        // The sidebar's declared column only steps its model (T2827).
        if (self.stack_slide_column) {
            if (self.sidebar) |sb| sb.gridStepped();
        }
        self.glideStallIfDue();
        return;
    }
    self.glide_laid_ticks += 1;
    self.drag_layout_pending = false;
    // Watched (T2359): the tick that lands a sidebar glide resizes each card
    // to its slot, and a glide under a drag resizes on every tick - each pane
    // waits for its frame at the new size. A tick that only moves cards
    // resizes nothing and waits for nothing.
    // In the composition tree the tick's pane moves, their card shapes and
    // the desk paint go up in one commit (T2571).
    const batch = self.treeGlideBatch();
    const live_t = if (self.drag_perf_on) std.time.Instant.now() catch null else null;
    self.layoutSplitsLive();
    const live_us: u64 = if (live_t) |t0| (if (std.time.Instant.now()) |e| e.since(t0) / std.time.ns_per_us else |_| 0) else 0;
    const flush_t = if (self.drag_perf_on and batch != null) std.time.Instant.now() catch null else null;
    if (batch) |h| h.flush() catch self.deskVisualFailed();
    if (flush_t) |t0| flush_us = if (std.time.Instant.now()) |e| e.since(t0) / std.time.ns_per_us else |_| 0;
    // The debug stall lands at the end of this tick (T2855), once the whole
    // frame is up - the sidebar column beside the grid included.
    defer self.glideStallIfDue();
    // T2485: where a glide frame's time goes, tick by tick, to set against
    // the captured frames (`stack trace batch` carries the same clock).
    if (stackTraceOn()) {
        const cost_us = if (std.time.Instant.now()) |e| e.since(now) / std.time.ns_per_us else |_| 0;
        // T2732: step, the glide's end, the whole layout pass and the flush
        // too, so a tick whose cost is not place + paint names where it went.
        stackTrace("stack trace tick gap_us={d} cost_us={d} step_us={d} end_us={d} live_us={d} flush_us={d} wait_us={d} waits={d} resizes={d} timeouts={d} resize_us={d} place_us={d} paint_us={d} cards_us={d} overlay_us={d}", .{
            gap_us orelse 0,
            cost_us,
            step_us,
            end_us,
            live_us,
            flush_us,
            self.frame_wait_last_us,
            self.frame_wait_count,
            self.frame_wait_resizes,
            self.frame_wait_timeouts,
            self.frame_resize_us,
            self.frame_place_us,
            self.frame_paint_us,
            self.frame_cards_us,
            self.frame_overlay_us,
        });
        // T2952: whether a slow tick ran or waited, which window blit it
        // waited in, and whether DWM was composing meanwhile.
        const st = stall_probe.tickEnd();
        stackTrace("stack trace stall cost_us={d} cpu_us={d} blits={d} blit_sum_us={d} blit_max_us={d} blit_max_cpu_us={d} kind={s} area={d} dwm_frames={d} dwm_gap_us={d} dwm_ids={d} dwm_age_us={d}", .{
            cost_us,            st.cpu_us,                  st.blits,         st.blit_sum_us, st.blit_max_us,
            st.blit_max_cpu_us, @tagName(st.blit_max_kind), st.blit_max_area, st.dwm_frames,  st.dwm_gap_us,
            st.dwm_ids,         st.dwm_age_us,
        });
        // T2953: the placement pass stretch by stretch, wall/cpu in us,
        // and the stretch that spent the most of it off the CPU.
        const ph = stall_probe.phases();
        const worst = stall_probe.worstOffCpu(&ph);
        stackTrace("stack trace place worst={s} off_us={d} plan={d}/{d} defer={d}/{d} end_defer={d}/{d} cut_batch={d}/{d} apply={d}/{d} viewers={d}/{d} faces={d}/{d} cut={d}/{d} clear={d}/{d}", .{
            @tagName(worst.phase), worst.off_us,
            ph[0].wall_us,         ph[0].cpu_us,
            ph[1].wall_us,         ph[1].cpu_us,
            ph[2].wall_us,         ph[2].cpu_us,
            ph[3].wall_us,         ph[3].cpu_us,
            ph[4].wall_us,         ph[4].cpu_us,
            ph[5].wall_us,         ph[5].cpu_us,
            ph[6].wall_us,         ph[6].cpu_us,
            ph[7].wall_us,         ph[7].cpu_us,
            ph[8].wall_us,         ph[8].cpu_us,
        });
    }
    // The sidebar's card follows the grid's edge in the same frame (T2406;
    // Mac `PaneStageView.didStep`), and its edge's gutter with it.
    if (self.stack_slide_column) {
        // T3992: its own part of the glide's split, not `rest`.
        const side_t = if (self.drag_perf_on) std.time.Instant.now() catch null else null;
        defer if (side_t) |t0| {
            side_us = if (std.time.Instant.now()) |e| e.since(t0) / std.time.ns_per_us else |_| 0;
        };
        if (self.sidebar) |sb| sb.gridStepped();
        self.refreshSidebarEdge();
    }
}

const testing = std.testing;

test "T3480: the glide tree and declare switches answer from their cached state" {
    const tree_saved = glide_tree_state;
    const declare_saved = glide_declare_state;
    defer {
        glide_tree_state = tree_saved;
        glide_declare_state = declare_saved;
    }
    glide_tree_state = false;
    glide_declare_state = true;
    try testing.expect(!glideTreeOn());
    try testing.expect(glideDeclareOn());
    glide_tree_state = true;
    glide_declare_state = false;
    try testing.expect(glideTreeOn());
    try testing.expect(!glideDeclareOn());
}
