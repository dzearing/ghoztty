//! T1343: what one splitter-drag motion tick COSTS, and whether the drag the
//! user is watching is smooth or steppy.
//!
//! A divider drag is one `WM_MOUSEMOVE` → `updateDividerDrag` →
//! `layoutSplitsLive` per motion tick, and the whole chain runs on the UI
//! thread, so the tick's wall clock IS the drag's frame time: a tick that
//! costs 60 ms is a drag that moves four times a second no matter how fast the
//! mouse is reporting. The user's 2026-09-04 report ("resizing panes is janky
//! and slow ... it feels so unpolished") was about exactly that number, and
//! nothing had ever measured it.
//!
//! The cost that dominates it is a WAIT, not work: each resized pane blocks
//! the UI thread on its renderer presenting a frame at the new size, so the
//! anti-flicker guarantee is bought once per pane. `serialWaitCeilingUs` and
//! `batchedWaitCeilingUs` below are the two shapes of that bill — the first is
//! what the code did until T1343, the second is what it does now — and the
//! whole point of the fix is that only one of them grows with the pane count.
//!
//! Same split as `layout_cost.zig` beside it: pure arithmetic here, the
//! Windows-facing half (the clock, the event handles, the log line) in
//! `Window.zig`.

const std = @import("std");
const testing = std.testing;

/// One display frame at 60 Hz, in microseconds. A motion tick that fits inside
/// this cannot drop a frame; one that does not is a step the user sees.
pub const frame_budget_us: u64 = 16_667;

/// The per-pane frame wait, in microseconds — `WaitForSingleObject(event, 16)`
/// as `Surface.handleResize` spells it.
pub const frame_wait_ms: u64 = 16;

/// The most `GHOZTTY_PRESENT_LAG_MS` may hold a present back (T1035): half the
/// frame wait, so a lagged frame still lands inside the budget and a wait that
/// times out under the knob is a real miss rather than the knob's own doing.
pub const present_lag_max_ms: u8 = frame_wait_ms / 2;

/// The wait budget for a DISCRETE relayout - one the user triggers once and
/// then watches, such as a tab switch - as opposed to a motion tick (T2738).
///
/// One frame is right for a drag: a tick that holds longer is a step the
/// user sees, and the next tick is coming anyway. It is wrong for a tab
/// switch. Every pane of the tab draws its first frame at a size it has not
/// had before, on renderers that have been idle while the tab was hidden,
/// and that frame then waits out the compositor's present lag - up to a whole
/// frame on its own. Measured on this box under the 8 ms present lag, the
/// four-pane switch took 1.5 to 17.5 ms and ran out the 16 ms budget in 2 of
/// 5 runs, putting the tab on screen with panes still at their OLD size. A
/// hold of a few frames once, on a click, reads as nothing; the old-size frame
/// reads as a flash. So the discrete budget covers a full present lag plus a
/// cold draw for every pane at once, with room to spare.
pub const discrete_wait_ms: u64 = 3 * frame_wait_ms;

/// What the frame wait can cost a motion tick when it is paid PER PANE: the
/// pre-T1343 shape, where every resized surface waits its own 16 ms in turn.
/// Linear in the pane count, which is why the drag got worse the more panes
/// were open — the complaint the task was filed from.
pub fn serialWaitCeilingUs(panes: usize) u64 {
    return @as(u64, panes) * frame_wait_ms * std.time.us_per_ms;
}

/// What the same wait costs when the whole layout pass waits ONCE for every
/// pane's frame together (`WaitForMultipleObjects(bWaitAll)`): flat in the
/// pane count, because the panes render in parallel on their own threads and
/// only the serialization of the waiting was ever ours.
pub fn batchedWaitCeilingUs(panes: usize) u64 {
    return if (panes == 0) 0 else frame_wait_ms * std.time.us_per_ms;
}

/// How one frame wait ended (T1035). Three endings, not two: a wait can run
/// out its budget, be WOKEN by a renderer's present, or find the frame already
/// on screen before it ever blocked. Only the second proves the renderer's
/// frame signal reaches the wait — `timed_out == false` alone does not, since
/// "the frame was already there" is also not a timeout, and that is what a
/// wait with its signal unwired looks like whenever the renderer is quick.
pub const WaitOutcome = struct {
    timed_out: bool = false,
    woken: bool = false,
    /// The wait actually went onto the kernel wait at least once (T2506).
    /// False is the third ending above — the frame was already on screen —
    /// and an oracle asking "did a present wake the waits?" must ask it only
    /// of the waits that blocked, or a quick renderer reads as an unwired one.
    blocked: bool = false,
};

/// One motion tick of a divider drag.
pub const Sample = struct {
    /// The whole `updateDividerDrag` call: ratio solve + layout pass + frame
    /// wait. This is the number the drag's smoothness is made of.
    tick_us: u64 = 0,
    /// The part of `tick_us` spent blocked on renderer frames.
    wait_us: u64 = 0,
    /// Panes resized by this tick — the multiplier on the serial shape.
    panes: usize = 0,
    /// How many separate frame WAITS this tick performed. One per resized pane
    /// on the serial shape, exactly one for the whole pass on the batched one.
    ///
    /// This is the observable that does not depend on the machine: whether a
    /// wait actually costs 16 ms is up to whether the compositor is throttling
    /// presents (on a hidden test desktop it usually is not), but how many
    /// times the UI thread agreed to stop and wait is a property of the code.
    waits: usize = 0,
    /// Panes that took a `WM_SIZE` in this tick. Zero waits with zero resizes
    /// means the tick did no layout work; zero waits with several resizes would
    /// mean the synchronous-present path has quietly stopped running.
    resizes: usize = 0,
    /// The dim-overlay refresh at the end of the layout pass, and the panes'
    /// own `sizeCallback` (grid reflow + renderer viewport + PTY SIGWINCH),
    /// summed over the tick. Together with `wait_us` these are the three parts
    /// a motion tick is made of — measured, because the task this module was
    /// written for assumed the wait was the whole bill and it is not.
    overlay_us: u64 = 0,
    resize_us: u64 = 0,
    /// The layout pass itself, which contains the wait, the overlays and the
    /// panes' resizes. `tick_us - layout_us` is the ratio solve on top of it.
    layout_us: u64 = 0,
    /// The two halves of that pass which are neither the wait nor the
    /// overlays: placing the panes (which dispatches their `WM_SIZE`) and
    /// repainting the divider bands.
    place_us: u64 = 0,
    paint_us: u64 = 0,
    /// Cutting the elevated style's rounded card regions after placement
    /// (`applyCardRegions`, T1906): a `SetWindowRgn` per resized pane.
    cards_us: u64 = 0,
    /// How many of those waits ran out the full timeout rather than being woken
    /// by a presented frame — the shape that costs the drag a whole frame each.
    timeouts: usize = 0,
    /// How many of those waits a presented frame actually WOKE (T1035): the
    /// renderer's signal ended the block, rather than the clock or a frame
    /// that had already landed. Zero over a drag that waited means the wait
    /// is a sleep with a size check on the end — the shape T1031 found, where
    /// `signalFrameDrawn` had no caller — and nothing else counts it.
    woken: usize = 0,
    /// Panes whose wait came back on a frame the renderer had drawn at the
    /// PREVIOUS size (T1476). Distinct from `timeouts`: the wait was answered,
    /// promptly, by the wrong frame — which is a blink the timeout count calls
    /// a clean tick.
    stale: usize = 0,
    /// The layered-chrome fan-out this tick paid for (T1345): how many
    /// `SetWindowPos` calls landed on a chrome popup, how many
    /// `UpdateLayeredWindow` blits were handed to the compositor, and how many
    /// z-order walks ran. These are the operations, not the clock — the same
    /// distinction `waits` draws against `wait_us`, and for the same reason:
    /// what a window move costs depends on the machine, how many the tick
    /// issued is a property of the code.
    chrome_moves: u32 = 0,
    /// Of those moves, the ones the scrollbar and the dim wash issued — the
    /// two that exist on every pane, and therefore the two that scale.
    chrome_sb_moves: u32 = 0,
    chrome_dim_moves: u32 = 0,
    chrome_blits: u32 = 0,
    chrome_heals: u32 = 0,
    /// Blits and heals the skip policies declined. Counted so a change that
    /// quietly stops skipping shows up as a number rather than as a feeling.
    chrome_skipped: u32 = 0,
    /// Wall clock spent inside those moves (T1350) - the ceiling on what
    /// putting the chrome into fewer windows could save this tick.
    chrome_move_us: u64 = 0,
    /// Viewer panes this tick resized (T2448), and what their bound syncs
    /// cost: the nav bar's placement, the WebView2 controller's bounds and the
    /// TOC card's relayout.
    viewer_syncs: u32 = 0,
    viewer_us: u64 = 0,
    viewer_nav_us: u64 = 0,
    viewer_bounds_us: u64 = 0,
    viewer_toc_us: u64 = 0,

    /// Work the UI thread actually did, as opposed to waited for.
    pub fn workUs(self: Sample) u64 {
        return self.tick_us -| self.wait_us;
    }

    pub fn overBudget(self: Sample) bool {
        return self.tick_us > frame_budget_us;
    }
};

/// A whole drag, accumulated tick by tick. Fixed size, no allocator: this runs
/// inside the motion path it is measuring.
pub const Stats = struct {
    ticks: u64 = 0,
    total_us: u64 = 0,
    max_us: u64 = 0,
    wait_us: u64 = 0,
    over_budget: u64 = 0,
    panes_max: usize = 0,
    /// The most frame waits any single tick performed. The number the fix is
    /// about: 1 whatever the pane count, instead of one per pane.
    waits_max: usize = 0,
    resizes_max: usize = 0,
    waits_total: u64 = 0,
    timeouts_total: u64 = 0,
    woken_total: u64 = 0,
    stale_total: u64 = 0,
    overlay_us: u64 = 0,
    resize_us: u64 = 0,
    layout_us: u64 = 0,
    place_us: u64 = 0,
    paint_us: u64 = 0,
    cards_us: u64 = 0,
    /// The most chrome operations any single tick performed. Max rather than
    /// mean for the same reason `waits_max` is: the fan-out is a per-tick
    /// property and averaging it over a drag that started before the panes
    /// existed would hide it.
    chrome_moves_max: u32 = 0,
    chrome_sb_moves_max: u32 = 0,
    chrome_dim_moves_max: u32 = 0,
    chrome_blits_max: u32 = 0,
    chrome_heals_max: u32 = 0,
    chrome_skipped_max: u32 = 0,
    chrome_move_us: u64 = 0,
    viewer_syncs_max: u32 = 0,
    viewer_us: u64 = 0,
    viewer_nav_us: u64 = 0,
    viewer_bounds_us: u64 = 0,
    viewer_toc_us: u64 = 0,

    pub fn reset(self: *Stats) void {
        self.* = .{};
    }

    pub fn record(self: *Stats, s: Sample) void {
        self.ticks += 1;
        self.total_us += s.tick_us;
        self.wait_us += s.wait_us;
        if (s.tick_us > self.max_us) self.max_us = s.tick_us;
        if (s.panes > self.panes_max) self.panes_max = s.panes;
        if (s.waits > self.waits_max) self.waits_max = s.waits;
        if (s.resizes > self.resizes_max) self.resizes_max = s.resizes;
        self.overlay_us += s.overlay_us;
        self.layout_us += s.layout_us;
        self.place_us += s.place_us;
        self.paint_us += s.paint_us;
        self.cards_us += s.cards_us;
        self.resize_us += s.resize_us;
        self.waits_total += s.waits;
        self.timeouts_total += s.timeouts;
        self.woken_total += s.woken;
        self.stale_total += s.stale;
        if (s.chrome_moves > self.chrome_moves_max) self.chrome_moves_max = s.chrome_moves;
        if (s.chrome_sb_moves > self.chrome_sb_moves_max) self.chrome_sb_moves_max = s.chrome_sb_moves;
        if (s.chrome_dim_moves > self.chrome_dim_moves_max) self.chrome_dim_moves_max = s.chrome_dim_moves;
        if (s.chrome_blits > self.chrome_blits_max) self.chrome_blits_max = s.chrome_blits;
        if (s.chrome_heals > self.chrome_heals_max) self.chrome_heals_max = s.chrome_heals;
        if (s.chrome_skipped > self.chrome_skipped_max) self.chrome_skipped_max = s.chrome_skipped;
        self.chrome_move_us += s.chrome_move_us;
        if (s.viewer_syncs > self.viewer_syncs_max) self.viewer_syncs_max = s.viewer_syncs;
        self.viewer_us += s.viewer_us;
        self.viewer_nav_us += s.viewer_nav_us;
        self.viewer_bounds_us += s.viewer_bounds_us;
        self.viewer_toc_us += s.viewer_toc_us;
        if (s.overBudget()) self.over_budget += 1;
    }

    pub fn meanUs(self: Stats) u64 {
        if (self.ticks == 0) return 0;
        return self.total_us / self.ticks;
    }

    pub fn meanWaitUs(self: Stats) u64 {
        if (self.ticks == 0) return 0;
        return self.wait_us / self.ticks;
    }

    pub fn meanLayoutUs(self: Stats) u64 {
        if (self.ticks == 0) return 0;
        return self.layout_us / self.ticks;
    }

    pub fn meanPlaceUs(self: Stats) u64 {
        if (self.ticks == 0) return 0;
        return self.place_us / self.ticks;
    }

    pub fn meanPaintUs(self: Stats) u64 {
        if (self.ticks == 0) return 0;
        return self.paint_us / self.ticks;
    }

    pub fn meanCardsUs(self: Stats) u64 {
        if (self.ticks == 0) return 0;
        return self.cards_us / self.ticks;
    }

    pub fn meanChromeMoveUs(self: Stats) u64 {
        if (self.ticks == 0) return 0;
        return self.chrome_move_us / self.ticks;
    }

    pub fn meanOverlayUs(self: Stats) u64 {
        if (self.ticks == 0) return 0;
        return self.overlay_us / self.ticks;
    }

    pub fn meanViewerUs(self: Stats) u64 {
        if (self.ticks == 0) return 0;
        return self.viewer_us / self.ticks;
    }

    pub fn meanViewerNavUs(self: Stats) u64 {
        if (self.ticks == 0) return 0;
        return self.viewer_nav_us / self.ticks;
    }

    pub fn meanViewerBoundsUs(self: Stats) u64 {
        if (self.ticks == 0) return 0;
        return self.viewer_bounds_us / self.ticks;
    }

    pub fn meanViewerTocUs(self: Stats) u64 {
        if (self.ticks == 0) return 0;
        return self.viewer_toc_us / self.ticks;
    }

    pub fn meanResizeUs(self: Stats) u64 {
        if (self.ticks == 0) return 0;
        return self.resize_us / self.ticks;
    }

    /// Drag frames per second implied by the mean tick — the number a watching
    /// human is actually judging. 0 ticks reads as 0 rather than infinity.
    pub fn fps(self: Stats) u64 {
        const mean = self.meanUs();
        if (mean == 0) return 0;
        return std.time.us_per_s / mean;
    }

    /// How many stale presents this drag can absorb before it stops reading
    /// smooth: `staleTolerance` below, applied to `stale_total`.
    pub fn staleTolerance(self: Stats) u64 {
        return @max(stale_tolerated_min, self.ticks / stale_ticks_per_tolerated);
    }

    /// The verdict a harness can assert on. `smooth` means the average tick
    /// fits in a frame AND the panes kept up with it; `steppy` means the drag
    /// is visibly behind the mouse; `stale` means the ticks were on time but
    /// panes showed the previous size more often than `staleTolerance` allows
    /// (T1480) - the blink T1476 was filed for, which tick timing alone calls
    /// clean. Timing wins when both are true: a drag behind the mouse is the
    /// larger defect, and the `stale=` count on the same line still says the
    /// rest.
    pub fn verdict(self: Stats) Verdict {
        if (self.ticks == 0) return .no_data;
        if (self.meanUs() > frame_budget_us) return .steppy;
        if (self.stale_total > self.staleTolerance()) return .stale;
        return .smooth;
    }
};

/// The stale-present threshold (T1480). A stale present is one pane showing
/// the previous size for one frame. One in a drag is a blink the user may
/// never see; five in a 40-tick drag was the original T1476 complaint. So a
/// drag tolerates one stale present per `stale_ticks_per_tolerated` ticks,
/// and never fewer than `stale_tolerated_min` - which puts a 40-tick drag's
/// line at two: three stale presents read `stale`, two still read `smooth`.
pub const stale_ticks_per_tolerated: u64 = 20;
pub const stale_tolerated_min: u64 = 1;

pub const Verdict = enum { no_data, smooth, steppy, stale };

test "stale presents past the tolerance turn a smooth drag stale (T1480)" {
    // A 40-tick drag whose every tick fits the frame budget.
    var st: Stats = .{};
    for (0..40) |_| st.record(.{ .tick_us = 4_000, .panes = 2, .waits = 1, .resizes = 2 });
    try testing.expectEqual(@as(u64, 2), st.staleTolerance());
    try testing.expectEqual(Verdict.smooth, st.verdict());

    // At the line: still smooth.
    st.stale_total = 2;
    try testing.expectEqual(Verdict.smooth, st.verdict());
    // One past it: the blink is reported, not called clean.
    st.stale_total = 3;
    try testing.expectEqual(Verdict.stale, st.verdict());
    // The original T1476 complaint.
    st.stale_total = 5;
    try testing.expectEqual(Verdict.stale, st.verdict());

    // A short drag still tolerates one, and no more.
    var short: Stats = .{};
    for (0..8) |_| short.record(.{ .tick_us = 4_000, .panes = 2, .stale = 0 });
    try testing.expectEqual(@as(u64, 1), short.staleTolerance());
    short.record(.{ .tick_us = 4_000, .panes = 2, .stale = 1 });
    try testing.expectEqual(Verdict.smooth, short.verdict());
    short.record(.{ .tick_us = 4_000, .panes = 2, .stale = 1 });
    try testing.expectEqual(Verdict.stale, short.verdict());

    // Timing wins when both are true: behind the mouse is the larger defect.
    var slow: Stats = .{};
    slow.record(.{ .tick_us = 30_000, .panes = 2, .stale = 5 });
    try testing.expectEqual(Verdict.steppy, slow.verdict());
}

test "a discrete relayout's wait outlasts a full present lag plus a frame (T2738)" {
    // The motion budget leaves a lagged present no time to draw in; the
    // discrete one must hold the worst lag the knob allows, a whole vsync
    // interval of real compositor lag, and still a frame to draw.
    try testing.expect(discrete_wait_ms >= frame_wait_ms + frame_wait_ms + present_lag_max_ms);
    // Bounded: it is a hold on the UI thread, never a stall.
    try testing.expect(discrete_wait_ms <= 50);
}

test "serial wait grows with pane count, batched does not" {
    // The whole claim the fix rests on, in one assertion pair.
    try testing.expectEqual(@as(u64, 16_000), serialWaitCeilingUs(1));
    try testing.expectEqual(@as(u64, 64_000), serialWaitCeilingUs(4));
    try testing.expectEqual(@as(u64, 128_000), serialWaitCeilingUs(8));

    try testing.expectEqual(@as(u64, 16_000), batchedWaitCeilingUs(1));
    try testing.expectEqual(@as(u64, 16_000), batchedWaitCeilingUs(4));
    try testing.expectEqual(@as(u64, 16_000), batchedWaitCeilingUs(8));

    // Nothing resized, nothing waited for.
    try testing.expectEqual(@as(u64, 0), serialWaitCeilingUs(0));
    try testing.expectEqual(@as(u64, 0), batchedWaitCeilingUs(0));
}

test "four panes on the serial shape cannot hold a frame; batched can" {
    try testing.expect(serialWaitCeilingUs(4) > frame_budget_us);
    try testing.expect(batchedWaitCeilingUs(4) <= frame_budget_us + 1);
}

test "sample splits work from waiting and never underflows" {
    const s: Sample = .{ .tick_us = 20_000, .wait_us = 16_000, .panes = 4 };
    try testing.expectEqual(@as(u64, 4_000), s.workUs());
    try testing.expect(s.overBudget());

    // A wait that outlasts the tick is a clock artifact, not a negative.
    const odd: Sample = .{ .tick_us = 100, .wait_us = 900 };
    try testing.expectEqual(@as(u64, 0), odd.workUs());
}

test "stats accumulate mean, max, fps and the over-budget count" {
    var st: Stats = .{};
    try testing.expectEqual(Verdict.no_data, st.verdict());
    try testing.expectEqual(@as(u64, 0), st.fps());

    st.record(.{
        .tick_us = 10_000,
        .wait_us = 8_000,
        .panes = 2,
        .waits = 2,
        .timeouts = 1,
        .woken = 1,
        .resizes = 2,
        .overlay_us = 1_000,
        .resize_us = 3_000,
        .layout_us = 9_000,
        .place_us = 5_000,
        .paint_us = 100,
        .cards_us = 40,
    });
    st.record(.{
        .tick_us = 30_000,
        .wait_us = 28_000,
        .panes = 4,
        .waits = 4,
        .timeouts = 4,
        .resizes = 4,
        .overlay_us = 2_000,
        .resize_us = 1_000,
        .layout_us = 29_000,
        .place_us = 25_000,
        .paint_us = 300,
        .cards_us = 60,
    });

    // The wait COUNT is the machine-independent half of the measurement: how
    // long a wait takes depends on whether the compositor is throttling
    // presents, how many the tick agreed to perform does not.
    try testing.expectEqual(@as(usize, 4), st.waits_max);
    try testing.expectEqual(@as(u64, 6), st.waits_total);
    try testing.expectEqual(@as(u64, 5), st.timeouts_total);
    // T1035: woken is its own count, not "waits minus timeouts" — a wait that
    // found its frame already presented is neither.
    try testing.expectEqual(@as(u64, 1), st.woken_total);
    try testing.expectEqual(@as(usize, 4), st.resizes_max);
    try testing.expectEqual(@as(u64, 1_500), st.meanOverlayUs());
    try testing.expectEqual(@as(u64, 2_000), st.meanResizeUs());
    try testing.expectEqual(@as(u64, 19_000), st.meanLayoutUs());
    try testing.expectEqual(@as(u64, 15_000), st.meanPlaceUs());
    try testing.expectEqual(@as(u64, 200), st.meanPaintUs());
    try testing.expectEqual(@as(u64, 50), st.meanCardsUs());

    try testing.expectEqual(@as(u64, 2), st.ticks);
    try testing.expectEqual(@as(u64, 20_000), st.meanUs());
    try testing.expectEqual(@as(u64, 30_000), st.max_us);
    try testing.expectEqual(@as(u64, 18_000), st.meanWaitUs());
    try testing.expectEqual(@as(u64, 1), st.over_budget);
    try testing.expectEqual(@as(usize, 4), st.panes_max);
    try testing.expectEqual(@as(u64, 50), st.fps());
    try testing.expectEqual(Verdict.steppy, st.verdict());

    // A drag that stays inside the frame budget reads smooth, and the batched
    // shape waits once no matter how many panes moved.
    var fast: Stats = .{};
    fast.record(.{ .tick_us = 4_000, .panes = 8, .waits = 1, .resizes = 8 });
    // The batched shape's whole claim, in the units the log line reports.
    try testing.expectEqual(@as(u64, 0), fast.meanWaitUs());
    try testing.expectEqual(@as(usize, 1), fast.waits_max);
    try testing.expectEqual(Verdict.smooth, fast.verdict());
    try testing.expectEqual(@as(u64, 250), fast.fps());
    try testing.expectEqual(@as(u64, 0), fast.over_budget);

    fast.reset();
    try testing.expectEqual(@as(u64, 0), fast.ticks);
    try testing.expectEqual(Verdict.no_data, fast.verdict());
}

test "chrome move time is a per-tick mean, unlike the counts (T1350)" {
    // The counts are a per-tick maximum because they are a property of the
    // code; the clock is a cost, and a cost is reported as a mean the same way
    // every other `_us` term on the drag line is.
    var st: Stats = .{};
    try testing.expectEqual(@as(u64, 0), st.meanChromeMoveUs());
    st.record(.{ .tick_us = 1000, .chrome_moves = 4, .chrome_move_us = 300 });
    st.record(.{ .tick_us = 1000, .chrome_moves = 2, .chrome_move_us = 100 });
    try testing.expectEqual(@as(u64, 200), st.meanChromeMoveUs());
    try testing.expectEqual(@as(u32, 4), st.chrome_moves_max);
    st.reset();
    try testing.expectEqual(@as(u64, 0), st.chrome_move_us);
}

test "the chrome fan-out is carried as a per-tick maximum, not an average" {
    // T1345: the number that matters is how many chrome operations ONE mouse
    // move issues — a mean over a drag that began at two panes and ended at
    // eight would report neither.
    var st: Stats = .{};
    st.record(.{
        .tick_us = 1_000,
        .chrome_moves = 4,
        .chrome_sb_moves = 2,
        .chrome_dim_moves = 2,
        .chrome_blits = 2,
        .chrome_heals = 4,
    });
    st.record(.{
        .tick_us = 1_000,
        .chrome_moves = 16,
        .chrome_sb_moves = 8,
        .chrome_dim_moves = 8,
        .chrome_blits = 0,
        .chrome_heals = 0,
        .chrome_skipped = 32,
    });

    try testing.expectEqual(@as(u32, 16), st.chrome_moves_max);
    try testing.expectEqual(@as(u32, 8), st.chrome_sb_moves_max);
    try testing.expectEqual(@as(u32, 8), st.chrome_dim_moves_max);
    try testing.expectEqual(@as(u32, 2), st.chrome_blits_max);
    try testing.expectEqual(@as(u32, 4), st.chrome_heals_max);
    try testing.expectEqual(@as(u32, 32), st.chrome_skipped_max);

    st.reset();
    try testing.expectEqual(@as(u32, 0), st.chrome_moves_max);
    try testing.expectEqual(@as(u32, 0), st.chrome_skipped_max);
}

/// The fold glide's own frames under a drag (T2448). A divider drag runs two
/// clocks on the UI thread at once: the mouse's motion ticks (`Stats` above)
/// and the glide's frame-clock ticks (`Window.stackSlideTick`), and the user
/// sees the second. A motion tick that costs 60 ms delays the glide tick
/// queued behind it, so the glide steps at the pass rate however cheap its own
/// tick is - which is why this carries the GAP between ticks beside their cost.
pub const GlideStats = struct {
    ticks: u64 = 0,
    total_us: u64 = 0,
    max_us: u64 = 0,
    /// Start-to-start gaps between consecutive ticks; `gaps` is one fewer than
    /// `ticks`, since the first tick has no predecessor.
    gaps: u64 = 0,
    gap_total_us: u64 = 0,
    max_gap_us: u64 = 0,
    /// Gaps longer than two display periods: a frame the glide did not draw.
    late: u64 = 0,
    /// Ticks whose own pass resized a viewer pane, and what those resizes
    /// cost summed over the glide.
    viewer_ticks: u64 = 0,
    viewer_us: u64 = 0,
    /// The previous tick's shape, kept so the gap after it can be owned.
    prev: ?Shape = null,
    /// What filled the widest gap (T2455): the tick before it and what ran on
    /// the UI thread between that tick's end and the next tick's start. The
    /// glide line used to carry only means and maxima, so a late frame's cause
    /// had to be inferred from which maximum looked big enough.
    worst: Worst = .{},
    /// Ticks whose own cost overran a 60 Hz frame (`frame_budget_us`) and the
    /// display's period (T2951). These see every tick, where the stack trace
    /// ring keeps only the newest lines it has room for: at 4K a drag's trace
    /// overflowed the ring and a count built from its `tick` lines missed the
    /// 17 ms ticks the `max_us` above had seen.
    over_frame: u64 = 0,
    over_period: u64 = 0,
    /// The costliest tick's own shape (T2951), which need not be the tick
    /// before the widest gap that `worst` carries.
    max_tick: Shape = .{},

    /// One tick, as `record` is handed it.
    pub const Shape = struct {
        cost_us: u64 = 0,
        /// What this tick's own viewer resizes cost, if it resized one.
        viewer_us: ?u64 = null,
        /// This tick composed the whole desk (a card count, size or style
        /// change), not just the rects that moved.
        desk_full: bool = false,
        /// Where the tick's own time went, from its layout pass's timers.
        parts: Parts = .{},
    };

    pub const Parts = struct {
        step_us: u64 = 0,
        layout_us: u64 = 0,
        resize_us: u64 = 0,
        waits: u32 = 0,
        wait_us: u64 = 0,
        place_us: u64 = 0,
        paint_us: u64 = 0,
        cards_us: u64 = 0,
        overlay_us: u64 = 0,
        flush_us: u64 = 0,
        /// The sidebar column and its gutter following the grid's step,
        /// after the pass (T3992): a sidebar toggle's own share.
        side_us: u64 = 0,
    };

    /// The UI thread's other work between two glide ticks.
    pub const Between = struct {
        paints: u32 = 0,
        paint_us: u64 = 0,
        motions: u32 = 0,
        motion_us: u64 = 0,
    };

    pub const Worst = struct {
        gap_us: u64 = 0,
        before: Shape = .{},
        between: Between = .{},

        /// The part of the gap no measured work accounts for: the frame
        /// clock waiting for a vblank, or something unmeasured.
        pub fn idleUs(self: Worst) u64 {
            return self.gap_us -| self.before.cost_us -| self.between.paint_us -| self.between.motion_us;
        }

        /// The one measured piece of the gap that is largest - what owns it.
        pub fn owner(self: Worst) Owner {
            if (self.gap_us == 0) return .none;
            const t = self.before.cost_us;
            const p = self.between.paint_us;
            const m = self.between.motion_us;
            if (t >= p and t >= m) {
                if (self.before.viewer_us) |v| if (v * 2 >= t) return .tick_viewer;
                return if (self.before.desk_full) .tick_full_desk else .tick;
            }
            return if (p >= m) .wm_paint else .motion;
        }
    };

    pub const Owner = enum { none, tick, tick_full_desk, tick_viewer, wm_paint, motion };

    pub fn reset(self: *GlideStats) void {
        self.* = .{};
    }

    /// One glide tick, `gap_us` after the tick before it (null for the first
    /// tick of a glide), against a display period of `period_us`, with what
    /// ran between the two.
    pub fn record(self: *GlideStats, shape: Shape, gap_us: ?u64, period_us: u64, between: Between) void {
        defer self.prev = shape;
        self.ticks += 1;
        self.total_us += shape.cost_us;
        if (shape.cost_us > self.max_us or self.ticks == 1) {
            self.max_us = shape.cost_us;
            self.max_tick = shape;
        }
        if (shape.cost_us > frame_budget_us) self.over_frame += 1;
        if (period_us > 0 and shape.cost_us > period_us) self.over_period += 1;
        if (shape.viewer_us) |v| {
            self.viewer_ticks += 1;
            self.viewer_us += v;
        }
        const g = gap_us orelse return;
        self.gaps += 1;
        self.gap_total_us += g;
        if (g > self.max_gap_us) {
            self.max_gap_us = g;
            self.worst = .{ .gap_us = g, .before = self.prev orelse .{}, .between = between };
        }
        if (g > 2 * period_us) self.late += 1;
    }

    pub fn meanUs(self: GlideStats) u64 {
        if (self.ticks == 0) return 0;
        return self.total_us / self.ticks;
    }

    pub fn meanGapUs(self: GlideStats) u64 {
        if (self.gaps == 0) return 0;
        return self.gap_total_us / self.gaps;
    }

    /// Glide frames per second implied by the mean gap.
    pub fn fps(self: GlideStats) u64 {
        const g = self.meanGapUs();
        if (g == 0) return 0;
        return std.time.us_per_s / g;
    }

    /// `smooth` is the task's bar: no tick more than two periods after the
    /// last one.
    pub fn verdict(self: GlideStats) Verdict {
        if (self.gaps == 0) return .no_data;
        return if (self.late == 0) .smooth else .steppy;
    }
};

test "a glide's gaps are measured between ticks, not from the first" {
    var g: GlideStats = .{};
    g.record(.{ .cost_us = 2_000 }, null, 16_667, .{});
    g.record(.{ .cost_us = 4_000, .viewer_us = 1_500 }, 16_000, 16_667, .{});
    g.record(.{ .cost_us = 3_000 }, 18_000, 16_667, .{});
    try testing.expectEqual(@as(u64, 3), g.ticks);
    try testing.expectEqual(@as(u64, 2), g.gaps);
    try testing.expectEqual(@as(u64, 17_000), g.meanGapUs());
    try testing.expectEqual(@as(u64, 3_000), g.meanUs());
    try testing.expectEqual(@as(u64, 4_000), g.max_us);
    try testing.expectEqual(@as(u64, 1), g.viewer_ticks);
    try testing.expectEqual(@as(u64, 1_500), g.viewer_us);
    try testing.expectEqual(@as(u64, 58), g.fps());
    try testing.expectEqual(Verdict.smooth, g.verdict());
}

test "a gap past two periods is a late frame, and one makes the glide steppy" {
    // The user's window (T2448): glide ticks 60-100 ms apart at 60 Hz.
    var g: GlideStats = .{};
    g.record(.{ .cost_us = 1_000 }, null, 16_667, .{});
    g.record(.{ .cost_us = 1_000 }, 33_000, 16_667, .{});
    try testing.expectEqual(Verdict.smooth, g.verdict());
    g.record(.{ .cost_us = 1_000 }, 80_000, 16_667, .{});
    try testing.expectEqual(@as(u64, 1), g.late);
    try testing.expectEqual(@as(u64, 80_000), g.max_gap_us);
    try testing.expectEqual(Verdict.steppy, g.verdict());
    g.reset();
    try testing.expectEqual(Verdict.no_data, g.verdict());
    try testing.expectEqual(GlideStats.Owner.none, g.worst.owner());
}

test "T2951: every tick over a frame or a period is counted, and the costliest tick is kept whole" {
    var g: GlideStats = .{};
    // 120 Hz: an 8.3 ms period, a 16.7 ms frame budget.
    g.record(.{ .cost_us = 4_000 }, null, 8_333, .{});
    g.record(.{ .cost_us = 9_000, .parts = .{ .place_us = 7_000 } }, 8_333, 8_333, .{});
    g.record(.{ .cost_us = 17_074, .parts = .{ .place_us = 10_631, .paint_us = 6_430 } }, 8_333, 8_333, .{});
    g.record(.{ .cost_us = 16_667 }, 8_333, 8_333, .{});
    // The widest gap follows a cheap tick, so `worst` and `max_tick` differ.
    g.record(.{ .cost_us = 3_000 }, 30_000, 8_333, .{});
    try testing.expectEqual(@as(u64, 1), g.over_frame); // 16_667 is on the bar, not over it
    try testing.expectEqual(@as(u64, 3), g.over_period);
    try testing.expectEqual(@as(u64, 17_074), g.max_us);
    try testing.expectEqual(g.max_us, g.max_tick.cost_us);
    try testing.expectEqual(@as(u64, 10_631), g.max_tick.parts.place_us);
    try testing.expectEqual(@as(u64, 6_430), g.max_tick.parts.paint_us);
    try testing.expectEqual(@as(u64, 16_667), g.worst.before.cost_us);
    // The agreement drag-glide.ps1 gates on: a count over the bar iff the max is.
    try testing.expectEqual(g.max_us > frame_budget_us, g.over_frame > 0);
    // An unknown period counts nothing over it rather than everything.
    g.reset();
    g.record(.{ .cost_us = 5_000 }, null, 0, .{});
    try testing.expectEqual(@as(u64, 0), g.over_period);
    try testing.expectEqual(@as(u64, 5_000), g.max_tick.cost_us);
}

test "T2455: the widest gap is owned by the tick before it, or by what ran between" {
    // A full-desk tick that overran a period, then the clock's next vblank.
    var g: GlideStats = .{};
    g.record(.{ .cost_us = 3_000 }, null, 16_250, .{});
    g.record(.{ .cost_us = 18_000, .desk_full = true }, 16_250, 16_250, .{});
    g.record(.{ .cost_us = 3_000 }, 33_500, 16_250, .{ .paints = 1, .paint_us = 1_200 });
    g.record(.{ .cost_us = 3_000 }, 20_000, 16_250, .{ .motions = 1, .motion_us = 9_000 });
    try testing.expectEqual(@as(u64, 33_500), g.worst.gap_us);
    try testing.expectEqual(@as(u64, 18_000), g.worst.before.cost_us);
    try testing.expectEqual(GlideStats.Owner.tick_full_desk, g.worst.owner());
    try testing.expectEqual(@as(u64, 33_500 - 18_000 - 1_200), g.worst.idleUs());

    // A cheap tick, then a WM_PAINT that took the frame.
    g.reset();
    g.record(.{ .cost_us = 3_000 }, null, 16_250, .{});
    g.record(.{ .cost_us = 3_000 }, 34_000, 16_250, .{ .paints = 1, .paint_us = 20_000, .motions = 2, .motion_us = 4_000 });
    try testing.expectEqual(GlideStats.Owner.wm_paint, g.worst.owner());

    // A tick that was mostly a viewer resize.
    g.reset();
    g.record(.{ .cost_us = 14_000, .viewer_us = 9_000 }, null, 16_250, .{});
    g.record(.{ .cost_us = 3_000 }, 34_000, 16_250, .{ .motions = 1, .motion_us = 2_000 });
    try testing.expectEqual(GlideStats.Owner.tick_viewer, g.worst.owner());

    // Motion ticks between two glide ticks.
    g.reset();
    g.record(.{ .cost_us = 2_000 }, null, 16_250, .{});
    g.record(.{ .cost_us = 2_000 }, 34_000, 16_250, .{ .motions = 2, .motion_us = 25_000 });
    try testing.expectEqual(GlideStats.Owner.motion, g.worst.owner());
}

/// Where a whole glide's laid ticks spent their time, as means (T3987):
/// the split `GlideStats` cannot give, since it keeps only the worst and
/// the costliest tick whole. A focus-driven fold glide (no drag) never
/// reaches `reportGlideCost`, so this is the line that names the phase a
/// glide's MEAN tick is over the frame on - without the stack trace, whose
/// stamps and landing flush move the very cost being measured. `cpu_us` is
/// the UI thread's own CPU over the tick (thread cycles): a mean cost well
/// above it is a tick that waited (on DWM, a window call), not one that
/// computed.
pub const GlideSplit = struct {
    ticks: u64 = 0,
    cost_us: u64 = 0,
    cpu_us: u64 = 0,
    step_us: u64 = 0,
    place_us: u64 = 0,
    paint_us: u64 = 0,
    cards_us: u64 = 0,
    overlay_us: u64 = 0,
    wait_us: u64 = 0,
    flush_us: u64 = 0,
    side_us: u64 = 0,

    /// The phases `top` chooses among, in the order the line prints them.
    pub const Part = enum { step, place, paint, cards, overlay, wait, flush, side, rest };

    /// One laid tick: its wall cost, its thread CPU, and its pass's parts.
    pub fn add(self: *GlideSplit, cost_us: u64, cpu_us: u64, parts: GlideStats.Parts) void {
        self.ticks += 1;
        self.cost_us +|= cost_us;
        self.cpu_us +|= cpu_us;
        self.step_us +|= parts.step_us;
        self.place_us +|= parts.place_us;
        self.paint_us +|= parts.paint_us;
        self.cards_us +|= parts.cards_us;
        self.overlay_us +|= parts.overlay_us;
        self.wait_us +|= parts.wait_us;
        self.flush_us +|= parts.flush_us;
        self.side_us +|= parts.side_us;
    }

    pub fn reset(self: *GlideSplit) void {
        self.* = .{};
    }

    fn per(self: GlideSplit, total: u64) u64 {
        if (self.ticks == 0) return 0;
        return total / self.ticks;
    }

    /// The mean of one part over the glide's laid ticks; `rest` is the cost
    /// no named part accounts for (the tick's own bookkeeping, the strip
    /// faces' pre-pass, logging), never below zero.
    pub fn mean(self: GlideSplit, p: Part) u64 {
        return switch (p) {
            .step => self.per(self.step_us),
            .place => self.per(self.place_us),
            .paint => self.per(self.paint_us),
            .cards => self.per(self.cards_us),
            .overlay => self.per(self.overlay_us),
            .wait => self.per(self.wait_us),
            .flush => self.per(self.flush_us),
            .side => self.per(self.side_us),
            .rest => self.per(self.cost_us -| (self.step_us +| self.place_us +| self.paint_us +|
                self.cards_us +| self.overlay_us +| self.wait_us +| self.flush_us +| self.side_us)),
        };
    }

    pub fn meanCostUs(self: GlideSplit) u64 {
        return self.per(self.cost_us);
    }

    pub fn meanCpuUs(self: GlideSplit) u64 {
        return self.per(self.cpu_us);
    }

    /// The mean wall time the UI thread was not running in a tick.
    pub fn meanOffCpuUs(self: GlideSplit) u64 {
        return self.per(self.cost_us -| self.cpu_us);
    }

    /// The part with the largest mean - the one to cut first. The first in
    /// `Part` order wins a tie; `rest` on an empty split.
    pub fn top(self: GlideSplit) Part {
        var best: Part = .rest;
        var best_us: u64 = 0;
        inline for (std.meta.fields(Part)) |f| {
            const p: Part = @enumFromInt(f.value);
            const us = self.mean(p);
            if (us > best_us) {
                best = p;
                best_us = us;
            }
        }
        return best;
    }
};

test "T3987: a glide's split is the mean of each part over its laid ticks" {
    var s: GlideSplit = .{};
    try testing.expectEqual(@as(u64, 0), s.meanCostUs());
    try testing.expectEqual(GlideSplit.Part.rest, s.top());
    // Two ticks off the 2026-12-01 steady fold glide, display off.
    s.add(4_000, 3_900, .{ .place_us = 2_000, .paint_us = 1_600, .cards_us = 200, .overlay_us = 40 });
    s.add(4_400, 4_100, .{ .place_us = 2_200, .paint_us = 1_800, .cards_us = 100, .overlay_us = 20, .step_us = 2 });
    try testing.expectEqual(@as(u64, 2), s.ticks);
    try testing.expectEqual(@as(u64, 4_200), s.meanCostUs());
    try testing.expectEqual(@as(u64, 4_000), s.meanCpuUs());
    try testing.expectEqual(@as(u64, 200), s.meanOffCpuUs());
    try testing.expectEqual(@as(u64, 2_100), s.mean(.place));
    try testing.expectEqual(@as(u64, 1_700), s.mean(.paint));
    try testing.expectEqual(@as(u64, 150), s.mean(.cards));
    // 8_400 - (2 + 4_200 + 3_400 + 300 + 60) = 438 over two ticks.
    try testing.expectEqual(@as(u64, 219), s.mean(.rest));
    try testing.expectEqual(GlideSplit.Part.place, s.top());
    s.reset();
    try testing.expectEqual(@as(u64, 0), s.ticks);
}

test "T3987: a tick that waited reads as off-CPU, and parts over the cost leave no negative rest" {
    var s: GlideSplit = .{};
    // A lit-display tick: 10 ms wall, 4 ms of it the thread's own.
    s.add(10_000, 4_000, .{ .place_us = 7_000, .paint_us = 2_000 });
    try testing.expectEqual(@as(u64, 6_000), s.meanOffCpuUs());
    try testing.expectEqual(GlideSplit.Part.place, s.top());
    // Timers that overlap (a wait inside a place) can sum past the cost.
    s.reset();
    s.add(5_000, 6_000, .{ .place_us = 4_000, .wait_us = 3_000 });
    try testing.expectEqual(@as(u64, 0), s.mean(.rest));
    try testing.expectEqual(@as(u64, 0), s.meanOffCpuUs());
    // A tie goes to the first part in order.
    s.reset();
    s.add(4_000, 4_000, .{ .paint_us = 1_000, .flush_us = 1_000 });
    try testing.expectEqual(GlideSplit.Part.rest, s.top()); // rest = 2_000
    s.reset();
    s.add(2_000, 2_000, .{ .paint_us = 1_000, .flush_us = 1_000 });
    try testing.expectEqual(GlideSplit.Part.paint, s.top());
}
