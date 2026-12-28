const Window = @import("Window.zig");

const std = @import("std");
const resize_paint = @import("resize_paint.zig");
const grip_frame_hold = @import("grip_frame_hold.zig");
const Surface = @import("Surface.zig");
const pane_overlay_sync = @import("pane_overlay_sync.zig");
const WindowPresenter = @import("WindowPresenter.zig");
const gl_window_presenter = @import("../../renderer/gl_window_presenter.zig");
const gl_comp_present = @import("../../renderer/gl_comp_present.zig");
const pane_move_trace = @import("pane_move_trace.zig");
const ViewerPane = @import("ViewerPane.zig");
const ViewerNavBar = @import("ViewerNavBar.zig");
const pane_stash = @import("pane_stash.zig");
const pane_tabs = @import("pane_tabs.zig");
const w32 = @import("win32.zig");
const FrameClock = @import("FrameClock.zig");
const resize_trace = @import("resize_trace.zig");
const PaneDesk = @import("PaneDesk.zig");
const drag_perf = @import("drag_perf.zig");
const stall_probe = @import("stall_probe.zig");
const chrome_fanout = @import("chrome_fanout.zig");
const handoff_profile = @import("handoff_profile.zig");
/// The adopt's show-tab sub-profile (T4640): a no-op unless a hand-off armed it.
const showLap = handoff_profile.showLap;

const HERO_SNAP_TIMER_ID = Window.HERO_SNAP_TIMER_ID;
const MAX_FRAME_WAITS = Window.MAX_FRAME_WAITS;
const beginPaneBatch = Window.beginPaneBatch;
const endPaneBatch = Window.endPaneBatch;
const envSwitchOn = Window.envSwitchOn;
const hidePane = Window.hidePane;
const log = Window.log;
const paintMovedBands = Window.paintMovedBands;
const resizeTrace = Window.resizeTrace;
const resizeTraceGrid = Window.resizeTraceGrid;
const resizeTraceOn = Window.resizeTraceOn;
const stackTrace = Window.stackTrace;
const stackTraceOn = Window.stackTraceOn;

/// Make this window's presenter the first time a terminal pane asks, when
/// the knob chooses the presenter path (T2610). True when the window has
/// one, and its panes then present through it. UI thread only.
pub fn ensurePresenter(self: *Window) bool {
    if (self.presenter != null) return true;
    if (self.presenter_decided) return false;
    self.presenter_decided = true;
    const choice = gl_window_presenter.choose(gl_window_presenter.enabled(), gl_comp_present.enabled());
    if (choice.overridden_by_comp)
        log.info("{s} ignored: GHOZTTY_COMP_PRESENT is on and wins", .{gl_window_presenter.env_knob});
    if (choice.path != .window_presenter) return false;
    // A workspace born parked (single-window mode, T3195) makes its presenter
    // under the park host, beside its panes, and carries it into the shared
    // window when it adopts it. Before, it decided "none" for good here, and
    // its panes presented themselves for the life of the workspace.
    const hwnd = self.hwnd orelse self.app.parkHost() orelse return false;
    const bg = self.app.config.background;
    const alpha: f32 = @floatCast(self.app.config.@"background-opacity");
    self.presenter = WindowPresenter.create(self.app.core_app.alloc, self.app.hinstance, hwnd, .{
        @as(f32, @floatFromInt(bg.r)) / 255.0,
        @as(f32, @floatFromInt(bg.g)) / 255.0,
        @as(f32, @floatFromInt(bg.b)) / 255.0,
        @min(@max(alpha, 0.0), 1.0),
    });
    return self.presenter != null;
}

/// Put the presenter over the panes as they now stand (T2610).
pub fn syncPresenter(self: *Window) void {
    if (self.presenter) |p| p.sync();
}

/// `layoutSplits` for a relayout the user is watching in real time: each pane
/// blocks briefly for a frame at its new size instead of showing background
/// until the renderer thread catches up (T1031). Restores the previous state
/// rather than clearing it, so a nested call cannot cancel an outer one.
pub fn layoutSplitsLive(self: *Window) void {
    const was = self.in_live_layout;
    self.in_live_layout = true;
    defer self.in_live_layout = was;
    // T1345: for the length of this pass an already-shown chrome popup skips
    // the z-order walk it would otherwise do on every reposition. The pass
    // moves visible popups with `SWP_NOZORDER` and nothing else runs on this
    // thread while it does, so the walk can only ever confirm what it found
    // last time — and a splitter drag pays it once per popup per pane per
    // mouse move, which is where the fan-out's placement time was going.
    chrome_fanout.state.beginSuppress();
    defer chrome_fanout.state.endSuppress();
    const held = self.holdDividerFrame();
    self.layoutSplits();
    if (held) {
        self.frame_defer_moves = false;
        // Not aimed like an edge step's release (`growLatchGuard`): filmed
        // 2026-12-12, aiming read 3/21/20 against 3/2/21-34 without it.
        if (self.hwnd) |h| self.releaseFrameHold(h);
        // Read by the release (T3973), so cleared after it.
        self.frame_defer_cards = false;
        self.frame_hold_desk_first = false;
        self.frame_hold_split = false;
    }
}

pub var divider_frame_hold_state: ?bool = null;

/// T4300's divider-drag frame hold: on unless `GHOZTTY_DIVIDER_FRAME_HOLD=0`,
/// so a night film can score a divider drag both ways on one build. Read once.
pub fn dividerFrameHoldOn() bool {
    if (divider_frame_hold_state) |v| return v;
    const v = envSwitchOn("GHOZTTY_DIVIDER_FRAME_HOLD");
    divider_frame_hold_state = v;
    return v;
}

/// A divider drag step with a viewer on show (T4300): hold the viewer hosts'
/// moves and the chrome's commits to the end of the pass, and release them
/// together (`releaseFrameHold`, T4083's edge-drag shape). With pane headers
/// on, a host moved at the batch reached the screen a compose before the
/// desk under it - header band, card and divider bar - so the address bar
/// stood a step ahead of the page's card on ~50 frames of every drag
/// (filmed 2026-12-12). True when this pass holds.
pub fn holdDividerFrame(self: *Window) bool {
    if (self.grip_drag != null) return self.holdGripFrame();
    if (!self.dragging_split or self.frame_hold or self.frame_defer_moves) return false;
    if (!dividerFrameHoldOn() or self.tab_count == 0) return false;
    if (self.tab_hero_active[self.active_tab]) return false;
    const host = if (self.chrome_host) |*h| h else return false;
    var any = false;
    var it = self.tab_trees[self.active_tab].iterator();
    while (it.next()) |entry| {
        if (entry.view.viewer() == null) continue;
        const h = entry.view.hwnd() orelse continue;
        if (w32.IsWindowVisible(h) != 0) {
            any = true;
            break;
        }
    }
    if (!any) return false;
    self.frame_moves_len = 0;
    self.frame_defer_moves = true;
    host.holdCommits();
    self.frame_hold = true;
    if (self.comp_drag_thread) |t| if (!t.lockedByMe()) {
        t.acquire();
        self.frame_hold_thread = t;
    };
    return true;
}

pub var grip_frame_hold_state: ?grip_frame_hold.Mode = null;

/// T3973's grip-drag frame hold mode (`GHOZTTY_GRIP_FRAME_HOLD`). Read once.
pub fn gripFrameHoldMode() grip_frame_hold.Mode {
    if (grip_frame_hold_state) |v| return v;
    var buf: [16]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const raw = std.process.getEnvVarOwned(fba.allocator(), grip_frame_hold.env_knob) catch null;
    const v = grip_frame_hold.parse(raw);
    grip_frame_hold_state = v;
    log.info("{s}: grip drag frame hold mode={s} (default {s}; 0 turns it off)", .{ grip_frame_hold.env_knob, @tagName(v), @tagName(grip_frame_hold.default_mode) });
    return v;
}

/// A grip-drag step (a blade fold or unfold), on by default since the
/// 2026-12-15 night A/B, in the `split` order since the 2026-12-16 film
/// (`GHOZTTY_GRIP_FRAME_HOLD=0` turns it off; T3973):
/// every shown card's move - terminals as well as viewer hosts -
/// and the chrome's commits are held to the end of the pass and released
/// together by `releaseFrameHold`, in the order the knob names. The
/// 2026-12-14 night film showed the desk commit reaching the screen one
/// compose after the cards' `EndDeferWindowPos`: the old bar under the moved
/// cards for a frame. True when this pass holds.
pub fn holdGripFrame(self: *Window) bool {
    if (self.frame_hold or self.frame_defer_moves) return false;
    const mode = gripFrameHoldMode();
    if (!mode.holds() or self.tab_count == 0) return false;
    if (self.tab_hero_active[self.active_tab]) return false;
    if (self.tab_trees[self.active_tab].zoomed != null) return false;
    const host = if (self.chrome_host) |*h| h else return false;
    self.frame_moves_len = 0;
    self.frame_defer_moves = true;
    self.frame_defer_cards = true;
    self.frame_hold_desk_first = mode == .desk;
    self.frame_hold_split = mode == .split;
    host.holdCommits();
    self.frame_hold = true;
    return true;
}

/// What the drag that just ended cost, in one line a harness can parse and a
/// human can read (T1343). `verdict=` is `drag_perf.Stats.verdict()`, which
/// owns the thresholds: `steppy` for ticks that missed the frame budget (the
/// state the user called "janky"), `stale` for panes that showed the previous
/// size past the stale-present tolerance (T1480).
pub fn reportDragCost(self: *Window, comptime what: []const u8) void {
    const st = self.drag_stats;
    defer self.drag_stats.reset();
    if (!self.drag_perf_on or st.ticks == 0) return;
    const fmt = what ++ " drag ticks={d} mean_us={d} max_us={d} mean_wait_us={d} " ++
        "fps={d} panes={d} resizes_max={d} waits_max={d} waits_total={d} timeouts={d} " ++
        "stale={d} woken={d} " ++
        "mean_layout_us={d} mean_place_us={d} mean_paint_us={d} " ++
        "mean_overlay_us={d} mean_resize_us={d} mean_cards_us={d} " ++
        "chrome_moves={d} chrome_sb={d} chrome_dim={d} " ++
        "chrome_blits={d} chrome_heals={d} chrome_skipped={d} mean_chrome_move_us={d} " ++
        "over_budget={d} wait={s} chrome={s} verdict={s}";
    const args = .{
        st.ticks,
        st.meanUs(),
        st.max_us,
        st.meanWaitUs(),
        st.fps(),
        st.panes_max,
        st.resizes_max,
        st.waits_max,
        st.waits_total,
        st.timeouts_total,
        st.stale_total,
        st.woken_total,
        st.meanLayoutUs(),
        st.meanPlaceUs(),
        st.meanPaintUs(),
        st.meanOverlayUs(),
        st.meanResizeUs(),
        st.meanCardsUs(),
        st.chrome_moves_max,
        st.chrome_sb_moves_max,
        st.chrome_dim_moves_max,
        st.chrome_blits_max,
        st.chrome_heals_max,
        st.chrome_skipped_max,
        st.meanChromeMoveUs(),
        st.over_budget,
        if (self.frame_wait_serial) "serial" else "batched",
        if (chrome_fanout.state.legacy) "legacy" else "batched",
        @tagName(st.verdict()),
    };
    // Info either way (T2609): only `GHOZTTY_PERF` gets here, and a release
    // build, which is what a drag's cost has to be read off, drops debug.
    log.info(fmt, args);
    // T2448: the viewer panes' share of the same ticks, on a line of its own
    // (the line above is at the formatter's argument limit).
    if (st.viewer_syncs_max > 0) log.info(
        what ++ " drag viewers={d} mean_viewer_us={d} mean_viewer_nav_us={d} " ++
            "mean_viewer_bounds_us={d} mean_viewer_toc_us={d} mean_us={d}",
        .{
            st.viewer_syncs_max,
            st.meanViewerUs(),
            st.meanViewerNavUs(),
            st.meanViewerBoundsUs(),
            st.meanViewerTocUs(),
            st.meanUs(),
        },
    );
    self.reportGlideCost(what);
}

/// The running totals of what can sit between two glide ticks (T2455).
pub fn glideMark(self: *const Window) drag_perf.GlideStats.Between {
    return .{
        .paints = self.drag_wm_paints,
        .paint_us = self.drag_wm_paint_us,
        .motions = @intCast(@min(self.drag_stats.ticks, std.math.maxInt(u32))),
        .motion_us = self.drag_stats.total_us,
    };
}

/// What ran since the last glide tick ended: the totals less their mark.
pub fn glideBetween(self: *const Window) drag_perf.GlideStats.Between {
    const now = self.glideMark();
    const m = self.glide_between_mark;
    return .{
        .paints = now.paints -| m.paints,
        .paint_us = now.paint_us -| m.paint_us,
        .motions = now.motions -| m.motions,
        .motion_us = now.motion_us -| m.motion_us,
    };
}

/// A desk paint's mean cost over `n` of them, in microseconds (T2454).
pub fn deskMeanUs(total_ns: u64, n: u32) u64 {
    if (n == 0) return 0;
    return total_ns / n / std.time.ns_per_us;
}

/// The fold glide's frames over the drag that just ended (T2448), in the same
/// shape as the drag line above. Silent when no glide ran.
pub fn reportGlideCost(self: *Window, comptime what: []const u8) void {
    const g = self.glide_stats;
    defer {
        self.glide_stats.reset();
        self.face_paints = 0;
        self.face_max_us = 0;
        self.face_total_us = 0;
    }
    if (!self.drag_perf_on or g.ticks == 0) return;
    const fmt = what ++ " glide ticks={d} mean_us={d} max_us={d} mean_gap_us={d} " ++
        "max_gap_us={d} late={d} fps={d} viewer_ticks={d} viewer_us={d} period_us={d} " ++
        "deferred_moves={d} wm_paints={d} wm_paint_us={d} desk_composed={d} desk_reused={d} desk_partial={d} " ++
        "desk_compose_us={d} desk_blit_us={d} desk_partial_permille={d} " ++
        "desk_uploads_full={d} desk_uploads_rect={d} desk_upload_rect_px={d} " ++
        "face_paints={d} face_mean_us={d} face_max_us={d} verdict={s}";
    const args = .{
        g.ticks,
        g.meanUs(),
        g.max_us,
        g.meanGapUs(),
        g.max_gap_us,
        g.late,
        g.fps(),
        g.viewer_ticks,
        g.viewer_us,
        FrameClock.periodNs() / std.time.ns_per_us,
        self.drag_layout_deferred,
        self.drag_wm_paints,
        if (self.drag_wm_paints > 0) self.drag_wm_paint_us / self.drag_wm_paints else 0,
        self.pane_desk.memo_misses,
        self.pane_desk.memo_hits,
        self.pane_desk.memo_partial,
        deskMeanUs(self.pane_desk.compose_ns, self.pane_desk.memo_misses),
        deskMeanUs(self.pane_desk.blit_ns, self.pane_desk.memo_misses +| self.pane_desk.memo_hits),
        if (self.pane_desk.memo_partial > 0) self.pane_desk.partial_permille / self.pane_desk.memo_partial else 0,
        // On the compositor (T2509): the uploads that replaced the blits.
        if (self.chrome_host) |*ch| ch.desk_full else 0,
        if (self.chrome_host) |*ch| ch.desk_partial else 0,
        if (self.chrome_host) |*ch| ch.desk_partial_px else 0,
        self.face_paints,
        if (self.face_paints > 0) self.face_total_us / self.face_paints else 0,
        self.face_max_us,
        @tagName(g.verdict()),
    };
    // Info either way (T2455, as T2609 did for the drag line): a smooth glide
    // is the result a release run has to be able to read.
    log.info(fmt, args);
    // T2455: what owned the widest gap, on its own line (the one above is at
    // the formatter's argument limit).
    const w = g.worst;
    log.info(
        what ++ " glide worst_gap_us={d} owner={s} before_us={d} before_viewer_us={d} " ++
            "before_desk_full={} between_paints={d} between_paint_us={d} " ++
            "between_motions={d} between_motion_us={d} idle_us={d}",
        .{
            w.gap_us,
            @tagName(w.owner()),
            w.before.cost_us,
            w.before.viewer_us orelse 0,
            w.before.desk_full,
            w.between.paints,
            w.between.paint_us,
            w.between.motions,
            w.between.motion_us,
            w.idleUs(),
        },
    );
    const p = w.before.parts;
    log.info(
        what ++ " glide worst_tick step_us={d} layout_us={d} resize_us={d} waits={d} wait_us={d} " ++
            "place_us={d} paint_us={d} cards_us={d} overlay_us={d} flush_us={d}",
        .{ p.step_us, p.layout_us, p.resize_us, p.waits, p.wait_us, p.place_us, p.paint_us, p.cards_us, p.overlay_us, p.flush_us },
    );
    // T2951: how many ticks overran a 60 Hz frame and the period, counted on
    // every tick rather than read back from the trace ring, and where the
    // costliest one's time went (it need not be the widest gap's tick above).
    const m = g.max_tick;
    const mp = m.parts;
    log.info(
        what ++ " glide max_tick cost_us={d} over_frame={d} over_period={d} frame_budget_us={d} " ++
            "viewer_us={d} desk_full={} step_us={d} layout_us={d} resize_us={d} waits={d} wait_us={d} " ++
            "place_us={d} paint_us={d} cards_us={d} overlay_us={d} flush_us={d}",
        .{
            m.cost_us,                        g.over_frame, g.over_period, drag_perf.frame_budget_us,
            m.viewer_us orelse 0,             m.desk_full,  mp.step_us,    mp.layout_us,
            mp.resize_us,                     mp.waits,     mp.wait_us,    mp.place_us,
            mp.paint_us,                      mp.cards_us,  mp.overlay_us, mp.flush_us,
        },
    );
    // T2845: the per-pane move attribution for the same glide.
    if (pane_move_trace.on()) pane_move_trace.summary();
}

/// Open a frame-wait batch for one layout pass (T1343). Nested passes join the
/// outermost batch rather than opening their own.
pub fn beginFrameWaitBatch(self: *Window) void {
    if (self.frame_wait_depth == 0) {
        self.frame_wait_len = 0;
        // The pass's wait budget starts empty. Both shapes add to it — the
        // batched wait below, and `Surface.handleResize`'s inline wait under
        // `GHOZTTY_DRAG_SERIAL_WAIT` — so the perf line reports the same
        // quantity whichever path the pass took.
        self.frame_wait_last_us = 0;
        self.frame_wait_count = 0;
        self.frame_wait_timeouts = 0;
        self.frame_wait_woken = 0;
        self.frame_wait_blocked = 0;
        self.frame_wait_resizes = 0;
        self.frame_wait_deferred = 0;
        self.frame_wait_fresh = 0;
        self.frame_wait_held = 0;
        self.frame_wait_stale = 0;
        self.frame_overlay_us = 0;
        self.frame_resize_us = 0;
        self.frame_place_us = 0;
        self.frame_paint_us = 0;
        self.frame_cards_us = 0;
        // T2448: and the viewer panes' bound syncs the pass sets off.
        ViewerPane.sync_cost.reset();
        ViewerNavBar.place_cost = .{};
        // T1345: and the chrome fan-out this pass will pay for — the window
        // moves, layered blits and z-order walks the per-pane popups cost.
        chrome_fanout.state.counts.reset();
    }
    self.frame_wait_depth +|= 1;
}

/// Record a pane's `sizeCallback` cost against the current pass.
pub fn addResizeUs(self: *Window, us: u64) void {
    self.frame_resize_us +|= us;
}

/// Record that a pane took a `WM_SIZE` in the current pass.
pub fn noteResize(self: *Window) void {
    self.frame_wait_resizes +|= 1;
}

/// What the layout pass that just closed did about flicker (T1393), in one
/// line a harness can parse. `sync` is how many of the `panes` it resized
/// blocked for a frame at their new size; `sync` short of `panes` is a
/// relayout the user watched with no anti-flicker guarantee.
pub fn reportResizePass(self: *Window, cause: []const u8) void {
    log.debug(
        "window resize cause={s} panes={d} sync={d} fresh={d} waits={d} timeouts={d} stale={d} woken={d} held={d} blocked={d} wait_us={d} budget_ms={d}",
        .{
            cause,
            self.frame_wait_resizes,
            self.frame_wait_deferred,
            self.frame_wait_fresh,
            self.frame_wait_count,
            self.frame_wait_timeouts,
            self.frame_wait_stale,
            self.frame_wait_woken,
            self.frame_wait_held,
            self.frame_wait_blocked,
            self.frame_wait_last_us,
            self.frame_wait_budget_ms,
        },
    );
}

/// Record that a pane took the synchronous-present path in the current pass —
/// it will hold the UI thread until its renderer has a frame at the new size,
/// batched or inline (T1393). Counted separately from `frame_wait_count`,
/// which counts WAITS (one per batch) rather than panes.
pub fn notePresentSync(self: *Window) void {
    self.frame_wait_deferred +|= 1;
}

/// Record that a pane resized by this pass has nothing presented in it yet, so
/// declining the wait for it was the RULE and not a gap (T1393). Without this
/// the oracle cannot tell a pane that was skipped wrongly from one that had no
/// pixels to protect — which is the whole state a brand-new tab's pane is in
/// the moment the tab strip appears and relayouts the window.
pub fn noteFreshPane(self: *Window) void {
    self.frame_wait_fresh +|= 1;
}

/// Record that a pane resized by this pass holds its grid (T2623), so it
/// declined the wait by the rule.
pub fn noteHeldPane(self: *Window) void {
    self.frame_wait_held +|= 1;
}

/// Record that a pane's wait ended with its renderer's last present still at
/// the pre-resize size (T1476) — the blink, counted rather than photographed.
pub fn noteStalePresent(self: *Window) void {
    self.frame_wait_stale +|= 1;
}

/// Record one frame wait against the current pass: how long it blocked, and
/// whether it was woken by a presented frame, ran out the timeout, or both
/// (woken by one pane's frame, then out of budget waiting for another).
pub fn addFrameWait(self: *Window, us: u64, outcome: drag_perf.WaitOutcome) void {
    self.frame_wait_last_us +|= us;
    self.frame_wait_count +|= 1;
    if (outcome.timed_out) self.frame_wait_timeouts +|= 1;
    if (outcome.woken) self.frame_wait_woken +|= 1;
    if (outcome.blocked) self.frame_wait_blocked +|= 1;
}

/// Take a pane's frame event instead of letting it wait for itself.
/// Returns false when there is no open batch or the batch is full, which is
/// the caller's signal to wait inline the way it always did.
pub fn deferFrameWait(self: *Window, surface: *Surface) bool {
    if (self.frame_wait_serial) return false;
    if (self.frame_wait_depth == 0) return false;
    if (self.frame_wait_len >= MAX_FRAME_WAITS) return false;
    if (surface.frame_event == null) return false;
    // T2940: which pane a glide tick's frame wait is for, and whether any of
    // it is on screen - every fold-glide wait used to be a hidden pane's.
    if (stackTraceOn()) stackTrace("stack trace waitpane hwnd={x} visible={} held={}", .{
        if (surface.hwnd) |h| @intFromPtr(h) else 0,
        if (surface.hwnd) |h| w32.IsWindowVisible(h) != 0 else false,
        surface.resize_held,
    });
    self.frame_wait_panes[self.frame_wait_len] = surface;
    self.frame_wait_len += 1;
    return true;
}

/// Close the batch and, if this was the outermost pass, block ONCE until every
/// collected pane has presented a frame at its new size — the same guarantee
/// the per-pane wait gave, at a cost that no longer multiplies by the pane
/// count. The timeout is the same single frame: a renderer that misses it is
/// left behind rather than allowed to stall the drag.
pub fn endFrameWaitBatch(self: *Window) void {
    if (self.frame_wait_depth == 0) return;
    self.frame_wait_depth -= 1;
    if (self.frame_wait_depth != 0) return;

    const n = self.frame_wait_len;
    self.frame_wait_len = 0;
    if (n == 0) return;
    // T2621: on the window presenter path a pane's frame is shown by the
    // presenter's compose, and the presenter only learns where the panes went
    // when it is synced. `layoutSplits` syncs it last of all, after this wait,
    // which left the wait to be answered by the pane's publish, at the
    // geometry the presenter still held. Sync first: a pane this pass moved
    // then reads as not shown until a compose at its new rectangle reports
    // it. The trailing sync stays, for whatever the pass moves after this.
    self.syncPresenter();
    if (self.hwnd) |h| resizeTrace("wait-begin", h);
    defer if (self.hwnd) |h| resizeTrace("wait-end", h);

    var timer = if (self.drag_perf_on) std.time.Timer.start() catch null else null;
    // T1476: keep waiting while any pane's LAST PRESENT is still at the size
    // it had before this pass. Signalling used to be enough, and it is not: a
    // frame the renderer began before the `SetWindowPos` lands a moment after
    // it, sets the event, and the UI thread walks away believing the pane is
    // showing its new size when it is showing the old one — which is the blink
    // the user reported and which no timeout could see, because the wait had
    // not timed out. It had been answered by the wrong frame.
    var budget = std.time.Timer.start() catch null;
    var timed_out = false;
    var answered = false;
    var blocked = false;
    while (true) {
        // Reset BEFORE reading the size. The renderer stores the size and then
        // sets the event, so a signal cleared here belongs to a frame whose
        // size is already visible to the load below — the other order could
        // drop a present.
        var live: usize = 0;
        for (self.frame_wait_panes[0..n]) |pane| {
            const event = pane.frame_event orelse continue;
            _ = w32.ResetEvent(event);
            if (!resize_paint.presentIsStale(
                pane.awaited_size,
                pane.presented_size.load(.acquire),
            )) continue;
            self.frame_wait_events[live] = event;
            live += 1;
        }
        if (live == 0) break;
        // `answered` is the PRE-T1476 shape, kept behind
        // `GHOZTTY_RESIZE_WAIT_ANY` so the defect can still be produced on
        // demand: one wait, and any frame at all ends it. That is the negative
        // control the acceptance script needs, and it is the only way the
        // `stale=` count can be non-zero without the box actually missing the
        // frame budget.
        if (timed_out or (answered and self.frame_wait_any)) {
            self.frame_wait_stale +|= @intCast(live);
            // Which panes missed, and by how much (T2738): the pass line says
            // only how many, which cannot tell a renderer still drawing the
            // new size from one that never started.
            for (self.frame_wait_panes[0..n]) |pane| {
                const presented = pane.presented_size.load(.acquire);
                if (!resize_paint.presentIsStale(pane.awaited_size, presented)) continue;
                log.debug("frame wait stale pane awaited={x} presented={x} spent_us={d}", .{
                    pane.awaited_size,
                    presented,
                    if (budget) |*t| t.read() / std.time.ns_per_us else 0,
                });
            }
            break;
        }
        const budget_ms = self.frame_wait_budget_ms;
        const spent_ms = if (budget) |*t| t.read() / std.time.ns_per_ms else budget_ms;
        if (spent_ms >= budget_ms) {
            timed_out = true;
            continue; // one last look before giving up on them
        }
        blocked = true;
        const rc = w32.WaitForMultipleObjects(
            @intCast(live),
            &self.frame_wait_events,
            1, // bWaitAll: every pane still behind, not the first to finish
            @intCast(budget_ms - spent_ms),
        );
        if (rc == w32.WAIT_TIMEOUT) timed_out = true else answered = true;
    }
    self.addFrameWait(
        if (timer) |*t| t.read() / std.time.ns_per_us else 0,
        .{ .timed_out = timed_out, .woken = answered, .blocked = blocked },
    );
}

pub fn layoutSplits(self: *Window) void {
    // A layout run from inside a paint moves what that paint's grid holds
    // (T2994): the rest of the paint lays out fresh.
    self.grid_memo.bypass();
    // After everything: a PARKED workspace's pass (a `+split` or a new tab
    // made while it waits, a resize of the shared window) sizes its panes
    // and leaves every one of them hidden, fresh ones included (T3192).
    defer {
        self.holdParkedPanes();
        showLap(.l_park_hold);
    }
    // Then (defers run in reverse): the presenter follows the panes
    // wherever this pass put them (T2610).
    defer {
        self.syncPresenter();
        showLap(.l_presenter);
    }
    defer {
        self.syncLandedTreePanes();
        showLap(.l_landed);
    }
    defer self.reportGlideMoves();
    self.prelayout_laid = null;
    if (self.tab_count == 0) return;
    // Under a drag the terminals keep their grid while their windows follow
    // the hand (T2459); the pass that ends the motion releases them, once.
    self.syncDragHolds(true);
    defer {
        self.syncDragHolds(false);
        showLap(.l_release_holds);
    }
    // Every layout path below re-glues the per-pane popups (dims, banners,
    // badges) BEFORE it paints the divider bands (T2414). The popups sit
    // above the window, so one still at its pre-pass rect covers the band
    // just painted where the pane used to reach: a banner-high rectangle
    // bitten out of the accent bar on every drag tick. Placed first, a popup
    // only ever covers the band's OLD pixels, which the paint replaces. The
    // trailing call is the fallback for a path that returns before painting.
    var overlays_placed = false;
    defer if (!overlays_placed) self.placePaneOverlays();
    // One wait for the whole pass instead of one per pane (T1343). Opened
    // unconditionally: a pass with no pane on the synchronous-present path
    // collects nothing and the close is a no-op.
    self.beginFrameWaitBatch();
    defer {
        self.endFrameWaitBatch();
        showLap(.l_wait);
    }
    // A tab's tree is replaced in a dozen places, and every one is followed
    // by a layout: here a move that broke a pane-tab group's span dissolves
    // it with nothing lost, a group left one member is a plain pane again,
    // and a zoom inside a group follows its place (T4303, invariants 1-3).
    pane_tabs.normalize(&self.tab_trees[self.active_tab]);
    const tree = self.tab_trees[self.active_tab];
    if (self.tab_hero_active[self.active_tab]) {
        if (self.visibleLeafCount(self.active_tab) > 0) {
            if (!self.paneGlass()) {
                // The carousel is its own presentation: no cards, no regions.
                // An elevated (solid) hero still sits inside the margin on the
                // desk (T2149), which moved with it and is repainted here.
                self.applied_pane_style = self.paneStyle();
                self.applyCardRegions(false, .redraw);
                self.layoutHero(self.heroRect());
                self.placePaneOverlays();
                overlays_placed = true;
                if (self.applied_pane_style == .elevated) if (self.hwnd) |hwnd| if (self.chromeDc(hwnd)) |dc| {
                    self.paintAlphaCorrect(dc, paintMovedBands);
                    _ = w32.ReleaseDC(hwnd, dc);
                };
                return;
            }
            // Glass (T2104): the hero pane is a card on the desk, cut and
            // painted the way the grid's are, from `deskSlots`.
            self.applied_pane_style = .elevated;
            self.layoutHero(self.heroRect());
            self.cutCardRegions();
            self.placePaneOverlays();
            overlays_placed = true;
            if (self.hwnd) |hwnd| if (self.chromeDc(hwnd)) |dc| {
                self.paintAlphaCorrect(dc, paintMovedBands);
                _ = w32.ReleaseDC(hwnd, dc);
            };
            return;
        }
        self.tab_hero_active[self.active_tab] = false;
    }
    self.applied_pane_style = self.paneStyle();
    self.applied_pane_minimum = self.paneMinimum();
    self.applied_pane_header = self.paneHeaderOn();
    const rect = self.gridRect();
    // Not in hero mode: stop the thumbnail heartbeat (harmless if it was
    // never started) and repaint the area the carousel used to own. A
    // heartbeat that WAS running means hero mode just ended here, and the
    // thumbnails it kept are given back (T3001).
    if (self.hwnd) |h| if (w32.KillTimer(h, HERO_SNAP_TIMER_ID) != 0) self.releaseIdleSnapshots(self.active_tab);
    if (tree.zoomed) |zoomed_handle| {
        var hdwp = beginPaneBatch(self.leafCount(self.active_tab));
        // A zoom on a pane-tab group zooms its place (T4303): the tab on show
        // fills the window, the others are mounted behind it at that size.
        const zoom_shown = pane_tabs.zoomShown(tree, zoomed_handle);
        var it = tree.iterator();
        while (it.next()) |entry| {
            if (zoom_shown != null and entry.view != zoom_shown.? and
                pane_tabs.isInactive(entry.view) and pane_tabs.under(tree, zoomed_handle, entry.view))
            {
                entry.view.setVisible(false);
                if (entry.view.hwnd()) |h| self.placeLeaf(&hdwp, entry.view, h, rect, false);
            } else if (zoom_shown != null and entry.view == zoom_shown.?) {
                entry.view.setVisible(true);
                if (entry.view.hwnd()) |h| {
                    // Rearrange header band, then the banner strip under it
                    // (T1530/T101) — the header is the topmost thing in the
                    // pane on Mac too, so the banner moves down with the
                    // terminal rather than sitting above the grip.
                    self.placeLeaf(&hdwp, entry.view, h, rect, true);
                }
            } else {
                // Behind the zoom nothing reads its frame, so it gives back
                // its render targets and redraws in full on unzoom (T3104,
                // Mac e15077861).
                entry.view.hideReleasing();
                if (entry.view.hwnd()) |h| {
                    // Hidden through the same batch so the zoom swap is one
                    // frame: hiding the old pane and showing the zoomed one in
                    // two separate passes shows the window background between
                    // them (T1031).
                    hidePane(&hdwp, h);
                }
            }
        }
        endPaneBatch(hdwp);
        self.cutCardRegions();
        self.placePaneOverlays();
        overlays_placed = true;
        // The zoomed pane now covers every gutter the grid had (T2418).
        if (self.hwnd) |hwnd| self.clearVacatedGutters(hwnd);
        self.painted_gutters_len = 0;
        // The zoomed pane is a card on the desk too (T1831), and its corners
        // moved with it - the same moved-pixels argument as the grid's pass.
        if (self.applied_pane_style == .elevated) if (self.hwnd) |hwnd| {
            if (self.chromeDc(hwnd)) |dc| {
                self.paintAlphaCorrect(dc, paintMovedBands);
                _ = w32.ReleaseDC(hwnd, dc);
            }
        };
        return;
    }
    var place_timer = if (self.drag_perf_on) std.time.Timer.start() catch null else null;
    // T2953: each stretch of this pass, wall against the UI thread's CPU.
    stall_probe.placeBegin();
    // Where the panes are before the batch moves them (T2418): what they
    // leave behind is filled straight after it, below.
    var old_panes: [MAX_FRAME_WAITS]w32.RECT = undefined;
    const old_len = self.snapshotPaneRects(&old_panes);
    // T2418 experiment: no pane present may retire between here and the end of
    // the band paint (`resize_paint.present_gate`). Not under the serial wait,
    // which waits for those very presents inside the batch, and not again in a
    // nested pass, since the gate is not recursive.
    const gate = resize_paint.presentRetireOn() and !self.frame_wait_serial and !Window.present_gate_held;
    if (gate) {
        resize_paint.present_gate.lock();
        Window.present_gate_held = true;
    }
    defer if (gate) {
        Window.present_gate_held = false;
        resize_paint.present_gate.unlock();
    };
    showLap(.l_head);
    var hdwp = beginPaneBatch(self.leafCount(self.active_tab));
    // With no redirection surface nothing the system would redraw is its to
    // draw (T2577): the desk is this pass's own paint, committed to the visual
    // tree, and every pane presents itself. So a live pass moves the panes
    // with `SWP_NOREDRAW`, and the batch no longer invalidates and erases
    // what each move exposed - about a millisecond of `EndDeferWindowPos`
    // ahead of the first pane's `WM_SIZE`, and a quarter of a drag's bad
    // frames (1.60 -> 1.18 per step, alternating A/B).
    Window.place_extra_flags = if (self.noredir and self.in_live_layout and !resize_paint.liveSystemRedraw()) w32.SWP_NOREDRAW else 0;
    defer Window.place_extra_flags = 0;
    var plan_t0: i64 = 0;
    var plan_t1: i64 = 0;
    if (stackTraceOn()) _ = w32.QueryPerformanceCounter(&plan_t0);
    // T2845: a traced live pass moves each pane in a batch of its own.
    const split = self.in_live_layout and !self.held_resizes_on and pane_move_trace.on();
    if (split) Window.move_split = self;
    defer if (split) {
        Window.move_split = null;
    };
    if (self.stackGrid()) |laid| {
        var grid = laid;
        defer grid.deinit();
        self.planStackSlide(tree, &grid);
        if (stackTraceOn()) _ = w32.QueryPerformanceCounter(&plan_t1);
        stall_probe.placeLap(.plan);
        showLap(.l_plan);
        self.placeGrid(tree, &grid, &hdwp);
        self.placeTabs(tree, &grid, &hdwp);
        // The runs on show stick to the next layout (`stickyRun`).
        self.stackState().noteStacks(grid.result.stacks.items) catch {};
        // Whether a pane joining a row fits beside the others (T4586).
        self.stackState().noteRooms(grid.result.rooms.items) catch {};
    }
    self.noteStackPersistChange();
    if (pane_stash.stashedCount(tree) > 0) self.placeStashed(tree, rect, &hdwp);
    if (split) Window.move_split = null;
    showLap(.l_place);
    // Every pane of this pass lands in ONE frame here, before the divider
    // bands are painted below (T1031).
    stall_probe.placeLap(.defer_pos);
    var batch_t0: i64 = 0;
    if (stackTraceOn()) _ = w32.QueryPerformanceCounter(&batch_t0);
    if (self.hwnd) |h| resizeTrace("batch-begin", h);
    resizeTraceGrid();
    // The elevated desk fill below wants the regions cut before it paints
    // (T2516); a live batch cuts them ahead of its held resize work (T2732).
    const desk_fill = self.applied_pane_style == .elevated;
    self.cut_in_batch = desk_fill;
    self.cut_in_batch_done = false;
    defer {
        self.cut_in_batch = false;
        self.cut_in_batch_done = false;
    }
    self.endPaneBatchFilled(hdwp);
    stall_probe.placeLap(.end_defer);
    showLap(.l_end_defer);
    self.cut_in_batch = false;
    if (self.hwnd) |h| resizeTrace("batch-end", h);
    if (resizeTraceOn()) {
        const nc = ViewerNavBar.place_cost;
        const hb = ViewerNavBar.host_band_cost;
        resize_trace.line("resize trace viewer total_us={d} bounds_us={d} nav_us={d} nav_bar_us={d} nav_edit_us={d} nav_tip_us={d} nav_paint_us={d} nav_glass_us={d} nav_buttons_us={d} nav_paints={d} nav_host_us={d} nav_host_paints={d} sheet_paints_total={d} sheet_us_total={d}", .{ ViewerPane.sync_cost.total_ns / 1000, ViewerPane.sync_cost.bounds_ns / 1000, ViewerPane.sync_cost.nav_ns / 1000, nc.bar_ns / 1000, nc.edit_ns / 1000, nc.tip_ns / 1000, nc.paint_ns / 1000, nc.glass_ns / 1000, nc.buttons_ns / 1000, nc.paints, hb.ns / 1000, hb.paints, ViewerPane.glass_cost.paints, ViewerPane.glass_cost.ns / 1000 });
        // The host-painted bands since the last line (T2767): the previous
        // pass's, since a host paints after the pass that laid it out.
        ViewerNavBar.host_band_cost = .{};
    }
    if (stackTraceOn()) {
        var batch_t1: i64 = 0;
        _ = w32.QueryPerformanceCounter(&batch_t1);
        stackTrace("stack trace batch qpc={d} end={d} plan={d} grid={d}", .{ batch_t0, batch_t1, plan_t0, plan_t1 });
    }
    // The strip faces next, before the desk fill (T2485 D15 i) - and before
    // the cut too, unless the live batch already made it (T2732).
    defer self.strip_faces_placed = false;
    self.commitStripFacesEarly();
    stall_probe.placeLap(.faces);
    showLap(.l_faces);
    if (self.hwnd) |h| resizeTrace("faces-end", h);
    // The regions first, when the desk fills what the panes left (T2516):
    // that paint clips to the children as they now stand, so the corners a
    // new cut gives back to the window are its to paint (`desk_paints_next`).
    // A live batch cut them already, ahead of its held resizes.
    if (desk_fill and !self.cut_in_batch_done) self.cutCardRegions();
    stall_probe.placeLap(.cut);
    showLap(.l_cut);
    if (stackTraceOn()) {
        var cut_t1: i64 = 0;
        _ = w32.QueryPerformanceCounter(&cut_t1);
        stackTrace("stack trace cut qpc={d}", .{cut_t1});
    }
    if (self.hwnd) |h| resizeTrace("cut-end", h);
    // The desk fill below paints the bands too, so it is the first band paint
    // of this pass and the popups go ahead of it (T2642): placed after it, a
    // banner still at its wider old rect covered the bar it had just drawn.
    if (desk_fill) self.placeOverlaysBeforeBands(&overlays_placed);
    // ...and a strip it held back because it grows goes after every band
    // paint, on either way out below.
    defer self.placeHeldBanners();
    if (self.hwnd) |hwnd| self.clearVacatedPaneStrips(hwnd, old_panes[0..old_len]);
    if (stackTraceOn()) {
        var clear_t1: i64 = 0;
        _ = w32.QueryPerformanceCounter(&clear_t1);
        stackTrace("stack trace cleared qpc={d}", .{clear_t1});
    }
    stall_probe.placeLap(.clear);
    if (place_timer) |*t| self.frame_place_us +|= t.read() / std.time.ns_per_us;
    if (!desk_fill) self.cutCardRegions();
    if (self.hwnd) |h| resizeTrace("regions-end", h);
    // Before the bands are painted, never after (T2414, above).
    self.placeOverlaysBeforeBands(&overlays_placed);
    if (self.hwnd) |h| resizeTrace("overlays-end", h);
    defer self.retireStripFaces();
    // Runs first of the defers: the body is over, the tail starts (T4640).
    defer showLap(.l_paint);
    showLap(.l_overlays);

    // Paint divider lines directly using GetDC (not BeginPaint, which
    // clips to the invalid region and misses the content area gaps).
    //
    // T252 audited this and it STAYS: it is the moved-band case the rule
    // carves out. Every pane child has just been `MoveWindow`d, so a band
    // that shifted left its old pixels somewhere a child now covers —
    // nothing marks that region dirty and nothing else would repaint it.
    // The sibling site in `onConfigChange` looked identical and was NOT this
    // case (colors changed, nothing moved); it went to `refreshAllDividerBands`.
    // The distinction is "did the region move" vs "did its color change", and
    // it is invisible at the call site, which is why it is written down here.
    if (self.hwnd) |hwnd| if (self.vacated_desk_painted and self.vacatedPaintIsFinal()) {
        // With no redirection surface the vacated-strip paint above already
        // composed and committed this pass's desk, bands and headers to the
        // visual tree, and nothing between there and here changes them
        // (T2577): the band paint would compose the same desk again and the
        // gutter clear fills a GDI surface that is not on screen. About 2 ms
        // of a drag step's ~15. The validation still stands, for T2448's
        // reason.
        self.vacated_desk_painted = false;
        if (self.movedBandsRect()) |done| _ = w32.ValidateRect(hwnd, &done);
        resizeTrace("paint-end", hwnd);
        resizeTraceGrid();
        return;
    };
    if (self.hwnd) |hwnd| {
        var paint_timer = if (self.drag_perf_on) std.time.Timer.start() catch null else null;
        // The old gutters first, so the new ones paint over whatever they share (T2418).
        self.clearVacatedGutters(hwnd);
        resizeTrace("gutters-end", hwnd);
        // Clipped to the client on the no-surface default, or the band paint
        // draws nothing and a grip drag's desk never moves (T4430, T4505).
        const hdc = self.chromeDc(hwnd);
        if (hdc) |dc| {
            // The desk blits only what it composed again, and whatever the
            // window holds invalid by now (T2454), so the validation below
            // still covers nothing it did not paint.
            //
            // Not after a desk fill of the vacated strips (T2516): that paint
            // composed the desk already and blitted only the strips, so here
            // nothing reads as changed and the rest would never go out.
            //
            // After a desk fill of the vacated strips, this paint is a memo
            // hit and puts out what that paint's box clip kept off the window
            // (T2732, `PaneDesk.carry`) - before it, the whole desk (T2516:
            // otherwise nothing read as changed and the rest never went out).
            self.pane_desk.blit_changed_only = !self.vacated_desk_painted or !vacatedChangedOnlyOff();
            const after_vacated = self.vacated_desk_painted;
            self.vacated_desk_painted = false;
            // T2950: where a slow band paint goes - the window's pending
            // invalid box going in, the desk paint's phases, and what it blit.
            var bp_in: i64 = 0;
            var upd: w32.RECT = .{ .left = 0, .top = 0, .right = 0, .bottom = 0 };
            if (stackTraceOn()) {
                _ = w32.GetUpdateRect(hwnd, &upd, 0);
                _ = w32.QueryPerformanceCounter(&bp_in);
                Window.moved_band_stamps = .{};
            }
            self.pane_desk.last_stamps = .{};
            self.paintAlphaCorrect(dc, paintMovedBands);
            self.pane_desk.blit_changed_only = false;
            if (stackTraceOn()) {
                var bp_out: i64 = 0;
                _ = w32.QueryPerformanceCounter(&bp_out);
                const s = self.pane_desk.last_stamps;
                const b = Window.moved_band_stamps;
                const at = struct {
                    fn f(t0: i64, t: i64) i64 {
                        return if (t == 0) 0 else t - t0;
                    }
                }.f;
                // T2774: what the paint blit (-1: the whole desk).
                const lb = self.pane_desk.last_blit;
                stackTrace("stack trace bandpaint in={d} after_vacated={} upd={d},{d},{d},{d} desk_in={d} composed={d} drawn={d} desk_out={d} glass={d} bands_desk={d} out={d} hit={} why={s} area={d} rects={d} blit={d} blit_rects={d}", .{
                    bp_in,                 after_vacated,     upd.left,           upd.top,
                    upd.right,             upd.bottom,        at(bp_in, s.enter), at(bp_in, s.composed),
                    at(bp_in, s.drawn),    at(bp_in, s.done), at(bp_in, b.glass), at(bp_in, b.desk),
                    at(bp_in, bp_out),     s.hit,             @tagName(PaneDesk.full_why), s.area,
                    s.rects,               if (lb) |r| r.area() else -1, if (lb) |r| r.len else 0,
                });
                if (lb) |r| for (r.slice()) |q| {
                    stackTrace("stack trace bandpaint blit l={d} t={d} r={d} b={d}", .{ q.left, q.top, q.right, q.bottom });
                };
            }
            _ = w32.ReleaseDC(hwnd, dc);
            resizeTrace("paint-end", hwnd);
            resizeTraceGrid();
            // What this pass just painted is current, so the paint its own pane
            // moves queued there (the parent pixels a moved child exposes) has
            // nothing left to draw (T2448). Under a glide that queued paint
            // composed the whole desk a second time on every frame.
            if (self.movedBandsRect()) |done| _ = w32.ValidateRect(hwnd, &done);
        }
        if (paint_timer) |*t| self.frame_paint_us +|= t.read() / std.time.ns_per_us;
    }
}

pub var repaint_bands_state: ?bool = null;
pub var vacated_whole_state: ?bool = null;

/// `GHOZTTY_VACATED_WHOLE=1` puts the layout pass's desk paints back to
/// blitting the whole box and then the whole desk (T2732), for an A/B run.
pub fn vacatedChangedOnlyOff() bool {
    if (vacated_whole_state == null)
        vacated_whole_state = std.process.hasNonEmptyEnvVarConstant("GHOZTTY_VACATED_WHOLE");
    return vacated_whole_state.?;
}

pub var vacated_box_owed_state: ?bool = null;

/// `GHOZTTY_VACATED_BOX_OWED=1` puts the band paint back to blitting
/// everything the vacated-strip paint blitted, and the column the moved panes
/// left invalid, a second time (T2950), for an A/B run.
pub fn vacatedBoxOwedOff() bool {
    if (vacated_box_owed_state == null)
        vacated_box_owed_state = std.process.hasNonEmptyEnvVarConstant("GHOZTTY_VACATED_BOX_OWED");
    return vacated_box_owed_state.?;
}

/// Whether a layout pass's vacated-strip desk paint is its last band paint
/// (T2577): on a window with no redirection surface every band it paints is
/// in the visual tree, committed, so the band paint after it repeats it.
///
/// The same holds with a redirection surface while the desk is a visual
/// (T2843, the chrome host): the desk target is topmost=FALSE, so the
/// desk visual lies over every GDI pixel of the desk, and the vacated paint
/// already composed, uploaded and committed the desk, its bands, headers and
/// strips. The band paint after it re-uploaded the column the moved panes
/// left invalid in that hidden GDI surface and committed again - ~0.2 ms of
/// every glide tick, with nothing on screen to show for it.
/// `GHOZTTY_RESIZE_REPAINT_BANDS=1` keeps the second paint, for an A/B film.
pub fn vacatedPaintIsFinal(self: *const Window) bool {
    const live_desk = if (self.chrome_host) |*ch| ch.deskLive() else false;
    if (!self.noredir and !live_desk) return false;
    if (repaint_bands_state == null)
        repaint_bands_state = std.process.hasNonEmptyEnvVarConstant("GHOZTTY_RESIZE_REPAINT_BANDS");
    return !repaint_bands_state.?;
}

/// The part of the client area `paintMovedBands` is known to repaint whole:
/// the desk below the chrome, in the elevated style. Null in the flat style,
/// whose divider paint skips an unsplit or zoomed tab.
pub fn movedBandsRect(self: *const Window) ?w32.RECT {
    if (self.paneStyle() != .elevated) return null;
    var r = self.deskRect();
    r.top = @max(r.top, self.chromeHeight());
    return r;
}

/// The grid pass's popups, placed once and ahead of its first band paint
/// (T2414, T2642). A strip face the pass drops is hidden after the band paint,
/// not here. Under `GHOZTTY_OVERLAYS_AFTER_BANDS` it leaves them to the pass's
/// trailing call, after every paint.
pub fn placeOverlaysBeforeBands(self: *Window, placed: *bool) void {
    if (placed.* or self.overlays_after_bands) return;
    self.face_hides_deferred = true;
    self.hold_gaining_banners = true;
    self.placePaneOverlays();
    self.hold_gaining_banners = false;
    self.face_hides_deferred = false;
    placed.* = true;
    // A narrowed strip's `UpdateLayeredWindow` and the band paint after it
    // are not composed in order: measured, the bar moved under the strip's
    // old rect reached the screen first on ~1 drag step in 6 (T2642). One
    // composition out here puts the strip ahead, and only a pass that
    // narrowed a banner pays it.
    if (self.banners_narrowed) {
        self.banners_narrowed = false;
        if (!narrowFlushOff()) _ = w32.DwmFlush();
    }
}

pub var narrow_flush_off_state: ?bool = null;

/// `GHOZTTY_NARROW_NO_FLUSH=1`: a pass that narrowed a banner paints its
/// bands without waiting for the compositor, the A/B that films the shrink
/// half's bite back (T2642).
pub fn narrowFlushOff() bool {
    if (narrow_flush_off_state == null)
        narrow_flush_off_state = std.process.hasNonEmptyEnvVarConstant("GHOZTTY_NARROW_NO_FLUSH");
    return narrow_flush_off_state.?;
}

/// The banner strips `placeOverlaysBeforeBands` held back because they grow
/// (T2642), placed now that the bands are painted, and their dims seated
/// over them again.
pub fn placeHeldBanners(self: *Window) void {
    if (!self.banners_held) return;
    self.banners_held = false;
    for (0..self.tab_count) |tab| {
        var it = self.tab_trees[tab].iterator();
        while (it.next()) |entry| {
            const surface = entry.view.surface() orelse continue;
            const overlay = surface.banner_overlay orelse continue;
            if (overlay.placeChange() == .gains) overlay.updatePosition(surface.scale);
        }
    }
    self.seatDimsOverChrome();
}

/// `updateDimOverlays` for a layout pass, clocked as the pass's overlay cost
/// (T1343).
pub fn placePaneOverlays(self: *Window) void {
    var ov = if (self.drag_perf_on) std.time.Timer.start() catch null else null;
    self.updateDimOverlays();
    if (ov) |*t| self.frame_overlay_us +|= t.read() / std.time.ns_per_us;
}

/// Re-sync every terminal pane's visual in the window's tree (T2553), after
/// the host under it was rebuilt.
pub fn resyncPaneTree(self: *Window) void {
    if (self.closing) return;
    for (0..self.tab_count) |tab| {
        var it = self.tab_trees[tab].iterator();
        while (it.next()) |entry| {
            // Its overlays with it, in place (T4625): posted, the scrollbar
            // and the banner card attached after a switch's held commit.
            if (entry.view.surface()) |sf| pane_overlay_sync.treeChanged(sf);
            // A composition-hosted viewer page too (T4377): its container
            // hangs in the host this window had before. `placeCompPage`
            // re-attaches it to the current one; nothing else on a
            // workspace switch is sure to call it (a pane already shown and
            // not resized never does), so the page drew into a dead tree and
            // Refresh reloaded it into the same one.
            if (entry.view.viewer()) |vp| {
                if (vp.comp_visual != null) vp.placeCompPage();
                // One that parked gave its container back (T4425).
                vp.unparkCompPage();
            }
        }
    }
    self.updateDimOverlays();
}

const testing = std.testing;

test "T3475: the desk cost mean is per frame in microseconds, and zero frames is zero" {
    // No frames paints no mean: the drag line prints 0, never divides by zero.
    try testing.expectEqual(@as(u64, 0), deskMeanUs(5_000_000, 0));
    // 3 ms over two frames is 1500 us each.
    try testing.expectEqual(@as(u64, 1500), deskMeanUs(3_000_000, 2));
    // Truncates to whole microseconds rather than rounding up.
    try testing.expectEqual(@as(u64, 1), deskMeanUs(1_999, 1));
}
