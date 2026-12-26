//! Submit a window-edge drag step's content in one burst, clear of DWM's
//! latch (T2666).
//!
//! T2659 measured why the terminal and the viewer's bar reach the screen on a
//! different compose from the window frame: DWM takes whatever was submitted
//! by a latch about 3.4 ms before each compose, and anything later waits a
//! whole compose. With T2578's pre-layout the terminal presents ~4.8 ms
//! BEFORE the frame change, so a latch falls between them about half the time
//! (content one compose early); without it the present comes ~9 ms after
//! (content one compose late).
//!
//! The fix keeps the drawing early - in `WM_WINDOWPOSCHANGING`, where the new
//! rect is known - but holds every pane's swap until the end of that message,
//! right before the frame changes, and releases them together. When a latch
//! would fall inside that burst it is waited out first, so the burst and the
//! frame change land in the same latch period. `GHOZTTY_RESIZE_BURST` turns it
//! on; a film decides whether it becomes the default.
//!
//! The arithmetic is here, free of win32, for the `none` lane. The compose
//! clock it reads is `DCompositionGetStatistics`' target vblank and period, in
//! QPC ticks (`DwmGetCompositionTimingInfo` cannot serve: its counters move
//! per call on this box, `comp_spike_main.zig`).

const std = @import("std");

/// How long before a compose DWM stops taking submissions for it, in
/// microseconds. Measured on 2026-11-03 at 120 Hz (T2659): a frame change
/// 3.55 ms ahead made its compose, 3.15 ms did not; a present 6.8 ms ahead
/// made it, 3.46 ms did not.
pub const latch_lead_us: u64 = 3400;

/// How long the burst takes from its first submission to the frame change,
/// in microseconds: the bar paint, the released swaps and the rest of
/// `SetWindowPos`. A latch closer than this is waited out.
pub const burst_span_us: u64 = 1500;

/// Past the latch by this much before submitting, so a burst that was
/// waiting for it does not land on its edge.
pub const latch_margin_us: u64 = 250;

/// The longest the rest of a pre-layout pass can run after a pane's frame
/// reaches its hold, in microseconds: the hold starts when the renderer lands
/// the frame DURING the pane batch, so everything the pass does after that -
/// the vacated-strip desk paint, the popups - is held time too (T2713). The
/// worst measured is a step whose desk paint outgrew the drag's canvas and
/// rebuilt it: ~2.6 ms of gradient plus ~5.8 ms of full compose, ~11.6 ms from
/// the paint's start to the bands (Debug, viewer scene, 2026-11-04).
pub const pass_tail_us: u64 = 14000;

/// The longest a renderer holds a drawn frame waiting for the release, in
/// milliseconds. Past it the frame is swapped anyway: a release that never
/// comes (the step was abandoned, the window went away) costs one frame's
/// timing, never a stuck pane - the renderer drops the hold it timed out on
/// (unless the UI thread re-armed another meanwhile), so the next frame drawn
/// at that size does not wait again.
/// Covers a frame that reached its hold first and then sat through the rest
/// of the pass, the whole gather, the latch step and the bar paint. It was 16
/// until T2713, which left out the pass: a step that rebuilt the desk ran it
/// out about one Debug run in two, and the frame went up ahead of the window.
pub const hold_timeout_ms: u32 = 32;

/// The longest the UI thread waits, in microseconds, for every armed pane's
/// renderer to reach its hold before the release. Since T2623 an edge drag
/// holds the grid, so nothing else in the pass waited for these frames; this
/// is that wait, kept under one 120 Hz compose so a slow pane costs a step's
/// sync, never the drag's rate.
pub const gather_us: u64 = 6000;

/// Whether a pane has nothing left to gather for the burst: no hold armed
/// (`hold` 0), or its renderer is already waiting in the hold with exactly
/// the held size drawn (`waiting`, 0 while it is not waiting).
pub fn gathered(hold: u64, waiting: u64) bool {
    return hold == 0 or waiting == hold;
}

/// The longest the UI thread waits after the release for the held swaps to
/// have gone through, in microseconds.
pub const settle_us: u64 = 3000;

/// QPC ticks in `us` microseconds at `freq` ticks per second.
pub fn ticks(us: u64, freq: u64) u64 {
    return us * freq / std.time.us_per_s;
}

/// The compose clock as last read: a compose's target time and the period
/// between composes, in QPC ticks.
pub const Clock = struct {
    target: i64,
    period: i64,
};

/// How long to wait, in QPC ticks, before starting a burst at `now` that
/// spans `span` ticks, so that no latch (`lead` ticks before a compose) falls
/// inside it. Zero when the next latch is clear of the burst - or when the
/// clock is unknown, since a guess would only add a wait.
pub fn latchWait(now: i64, clock: ?Clock, lead: i64, span: i64, margin: i64) i64 {
    const c = clock orelse return 0;
    if (c.period <= 0 or lead < 0 or span <= 0) return 0;
    // The first latch at or after `now`: composes are `target + k*period` for
    // every integer k, and each one's latch is `lead` before it. `target` may
    // be in the past (the usual case) or ahead of `now`.
    const first = c.target - lead;
    const k = std.math.divCeil(i64, now - first, c.period) catch return 0;
    const latch = first + k * c.period;
    const until = latch - now;
    if (until >= span) return 0;
    return until + margin;
}

/// T4154: a held right or bottom edge GROW (`GHOZTTY_RESIZE_GROW_LATCH`)
/// keeps its content back until `WM_WINDOWPOSCHANGED`, right after the frame
/// change, and waits out any latch that would fall between the end of
/// `WM_WINDOWPOSCHANGING` and the end of that release, so the frame and the
/// content it was drawn for reach the same compose. The span it guards is
/// measured on every step (`foldSpan`); this is the guess before the first.
/// T4229: the 2026-12-09 films measured 2.4-2.9 ms on every step after a
/// drag's first, so the guess sits there; it was 1.5 ms.
pub const frame_span_default_us: u64 = 3000;

/// T4229: a drag's FIRST step costs more than the rest - its viewer sync and
/// its desk run cold - and the 2026-12-09 films measured 3.7, 4.3 and 4.5 ms
/// for it against a 1.5 ms guess, so its release landed 0.7 ms ahead of the
/// compose instead of the 3.5 ms aimed for, and the drag's first frame showed
/// bare background. The first step guards this much, or the estimate when
/// that is longer.
///
/// It was 4.5 ms until the 2026-12-17 idle-GPU night films, where the first
/// step measured 5.95-6.63 ms on seven drags of eight (one 9.37 ms): each
/// first release landed about 1.3 ms later than aimed, at ~1.1-1.3 ms ahead of
/// its compose, and every film's f0000 showed bare background. It now guards
/// the measured median, which is also the span ceiling, so the first release
/// lands at the aim and the next film says whether f0000 is this timing or
/// the opening steps' longer frame latency (T4229).
pub const frame_span_first_us: u64 = 6000;

/// The span a step's guard covers (T4229), in ticks: on a drag's first step
/// the longer of `first` and the estimate, after it the estimate, or
/// `default` until there is one.
pub fn guardSpan(est: i64, first_step: bool, first: i64, default: i64) i64 {
    if (first_step) return @max(est, first);
    return if (est > 0) est else default;
}

/// Fold a step's measured span (T4229): a drag's first step is left out,
/// since what makes it slow is paid once, and taking its sample at once (a
/// longer step raises the estimate at once) pushed the next four releases
/// 1-1.3 ms earlier than aimed on every 2026-12-09 film.
pub fn foldStep(prev: i64, sample: i64, first_step: bool, lo: i64, hi: i64) i64 {
    if (first_step) return prev;
    return foldSpan(prev, sample, lo, hi);
}

/// The measured span is kept inside these bounds, in microseconds: under the
/// floor a guard would be no guard at all, and over the ceiling the wait it
/// buys (up to the span) would cost the drag its rate.
pub const frame_span_min_us: u64 = 300;
pub const frame_span_max_us: u64 = 6000;

/// Fold one measured frame-change span into the running estimate, in ticks.
/// A longer step raises the estimate at once - the guard must cover the slow
/// steps, since one that runs past the estimate can straddle a latch - while
/// shorter ones lower it a quarter of the gap at a time. Clamped to
/// `[lo, hi]`; a `prev` of 0 or less takes the sample as it is.
pub fn foldSpan(prev: i64, sample: i64, lo: i64, hi: i64) i64 {
    const s = std.math.clamp(sample, lo, hi);
    if (prev <= 0) return s;
    if (s >= prev) return s;
    return std.math.clamp(prev - @divTrunc(prev - s, 4), lo, hi);
}

/// T4154, second night film (2026-12-09, 120 Hz, viewer scene): where a held
/// grow's release lands against the compose decides the frame. Measured from
/// the release to the compose that first showed the new frame, every bad frame
/// (the page a step BEHIND the frame) had its release 6.1 to 8.3 ms ahead of
/// that compose - early enough for the frame, too late for the page, which
/// needs about 8.7 ms - and every release 0.2 to 5.6 ms ahead put frame and
/// page on one compose. So the guard aims the release into that band: a
/// release predicted more than `release_ahead_max_us` ahead of its compose is
/// pushed back to `release_ahead_aim_us`, and one under `release_ahead_min_us`
/// (it would miss the frame's compose and straddle the next) likewise.
///
/// T4229, third night film (2026-12-16, ReleaseSafe, right-grow): the frame
/// now makes a compose from 4.35 ms ahead, so releases 4.35-5.15 ms ahead
/// (all inside the old 5.5 ms ceiling, none waited) showed the page a step
/// behind (f0013, f0022, f0035), and releases 0.15 ms ahead and 0.2 ms after a
/// compose (inside the old 0.3 ms floor once the span ran long) did the same
/// (f0002, f0004). Every release 0.71-4.30 ms ahead was clean. The band is now
/// what BOTH films call clean (0.2-5.6 and 0.71-4.30). A tighter 1.2-3.8 ms
/// band filmed the same (0 bad mid-drag) but waited on more steps and cost
/// the viewer scene's grow step ~3 ms (44 -> 39 fps, edge-drag-rate J); this
/// one waits less and still filmed 0 bad mid-drag.
pub const release_ahead_max_us: u64 = 4000;
pub const release_ahead_min_us: u64 = 800;
/// Mid-band, so a span estimate that is off by a millisecond either way still
/// lands inside it.
pub const release_ahead_aim_us: u64 = 2400;

// Not a higher aim (T4389, rejected): aiming steps after a drag's first one
// 3.1 ms ahead instead of 2.4 ms shortened each waited spin by 0.7 ms (viewer
// grow 73-77 -> 82-85 fps off-desktop), but the 2026-12-21 night film showed
// mid-drag bad frames with it (left-grow f0031; right-shrink f0008, f0010)
// and none mid-drag without it. The spin's cost is T4231's to take back.

/// How long to wait, in QPC ticks, before a held grow's frame change at `now`
/// whose release lands `span` ticks later, so the release is between `lo` and
/// `hi` ticks ahead of the compose that follows it (T4154). A release outside
/// that band is moved to `aim` ticks ahead of a compose. Zero when the band
/// already holds it, or when the clock is unknown or the band does not fit in
/// a period.
pub fn releaseWait(now: i64, clock: ?Clock, span: i64, lo: i64, hi: i64, aim: i64) i64 {
    const c = clock orelse return 0;
    if (c.period <= 0 or span < 0 or lo < 0 or !(lo < aim and aim < hi)) return 0;
    if (aim >= c.period) return 0;
    const r = now + span;
    // The first compose at or after the release.
    const k = std.math.divCeil(i64, r - c.target, c.period) catch return 0;
    const ahead = c.target + k * c.period - r;
    if (ahead >= lo and ahead <= hi) return 0;
    // Too early (`ahead > hi`): wait until `aim` ahead of this compose. Too
    // late (`ahead < lo`): aim at the next one instead.
    const wait = if (ahead > hi) ahead - aim else ahead + c.period - aim;
    return @max(wait, 0);
}

/// T4511, night films of 2026-12-26 (t4511-n11-vh1..vh3, 120 Hz, both grow
/// drags): DWM shows a held grow's new window frame at the SECOND compose
/// after the frame change goes (`grow-latch-go`). When the go lands just
/// before a compose, that is only ~9.5 ms later, the step's commit (6.4-13
/// ms after the go on that box) lands under 3 ms ahead of it, and DWM shows
/// the new frame with the old scene clipped at the old width: 11 px of BLACK
/// at the window edge. All 23 black frames of six drags had their go 0.8-1.7
/// ms before a compose; none of the 153 steps whose go came after a compose
/// was black. So a go inside `go_guard_us` of the next compose waits until
/// `go_past_us` after it, which gives the step a whole period more.
pub const go_guard_us: u64 = 3000;
pub const go_past_us: u64 = 300;

/// How long to hold a held grow's frame change at `go`, in QPC ticks, so it
/// does not go inside `guard` ticks before a compose (T4511): the wait ends
/// `past` ticks after that compose. Zero when the go is clear of it, or when
/// the clock is unknown or the guard does not fit in a period.
pub fn goGuardWait(go: i64, clock: ?Clock, guard: i64, past: i64) i64 {
    const c = clock orelse return 0;
    if (c.period <= 0 or guard <= 0 or past < 0 or guard + past >= c.period) return 0;
    // The first compose at or after the go.
    const k = std.math.divCeil(i64, go - c.target, c.period) catch return 0;
    const until = c.target + k * c.period - go;
    if (until >= guard) return 0;
    return until + past;
}

test "T4511: a frame change about to go just before a compose waits until just after it" {
    const c: Clock = .{ .target = 1_000_000, .period = t_period };
    const guard: i64 = @intCast(go_guard_us * 10); // 10 MHz QPC
    const past: i64 = @intCast(go_past_us * 10);
    // The films' black steps: the go 0.8-1.7 ms before a compose.
    try testing.expectEqual(@as(i64, 12_000 + past), goGuardWait(1_000_000 - 12_000, c, guard, past));
    try testing.expectEqual(@as(i64, 8_000 + past), goGuardWait(1_000_000 + t_period - 8_000, c, guard, past));
    // The films' clean steps: the go just after a compose, or well before one.
    try testing.expectEqual(@as(i64, 0), goGuardWait(1_000_000 + 500, c, guard, past));
    try testing.expectEqual(@as(i64, 0), goGuardWait(1_000_000 - 35_000, c, guard, past));
    // A go exactly on a compose is inside the guard.
    try testing.expectEqual(past, goGuardWait(1_000_000, c, guard, past));
    // Whatever the go, it then goes clear of the guard, never more than
    // `guard + past` later, so the second compose after it is at least a
    // period and `guard` away.
    var go: i64 = 700_000;
    while (go < 700_000 + 3 * t_period) : (go += 3_331) {
        const w = goGuardWait(go, c, guard, past);
        try testing.expect(w >= 0 and w <= guard + past);
        try testing.expectEqual(@as(i64, 0), goGuardWait(go + w, c, guard, past));
    }
    // No clock, or a guard that does not fit in a period: no wait.
    try testing.expectEqual(@as(i64, 0), goGuardWait(1_000_000 - 100, null, guard, past));
    try testing.expectEqual(@as(i64, 0), goGuardWait(1_000_000 - 100, .{ .target = 1_000_000, .period = guard }, guard, past));
}

/// T4229: how many of a drag's first steps take the opening hold. The
/// 2026-12-16 night films: on steps 0-2 the window frame reached the screen
/// one compose after the content released with it, even with the release in
/// the band; from step 3 the frame made the next compose with 1.4 ms to spare.
pub const opening_steps: u32 = 3;

/// How long to wait, in QPC ticks, before releasing an opening step's held
/// content at `now` (T4229), so it lands `aim` ticks ahead of the compose
/// AFTER the next one - the compose the frame change, issued just before,
/// actually reaches on a drag's first steps. Zero when the clock is unknown
/// or `aim` does not fit in a period: without a clock the release goes as it
/// always did.
pub fn openingWait(now: i64, clock: ?Clock, aim: i64) i64 {
    const c = clock orelse return 0;
    if (c.period <= 0 or aim < 0 or aim >= c.period) return 0;
    // The first compose at or after `now`, then the one after it.
    const k = std.math.divCeil(i64, now - c.target, c.period) catch return 0;
    const skip = c.target + (k + 1) * c.period;
    return @max(skip - aim - now, 0);
}

const testing = std.testing;

test "T4229: an opening step's release skips the next compose and aims ahead of the one after" {
    const c: Clock = .{ .target = 1_000_000, .period = t_period };
    const aim: i64 = 24_000;
    // Released at the guard's aim ahead of the 1_000_000 compose: the wait
    // carries it to the same aim ahead of 1_083_333 - one whole period.
    try testing.expectEqual(t_period, openingWait(1_000_000 - aim, c, aim));
    // Released just after a compose: the next one is a period out, so the
    // release lands aim ahead of the one after that.
    const w = openingWait(1_000_100, c, aim);
    try testing.expectEqual(@as(i64, 1_000_000 + 2 * t_period - aim - 1_000_100), w);
    // Whatever `now`, the wait ends exactly `aim` ahead of a compose, never
    // more than two periods out, and never inside the next compose's band.
    var now: i64 = 900_000;
    while (now < 900_000 + 2 * t_period) : (now += 7_919) {
        const wait = openingWait(now, c, aim);
        try testing.expect(wait >= t_period - aim);
        try testing.expect(wait < 2 * t_period);
        try testing.expectEqual(@as(i64, 0), @mod(now + wait + aim - c.target, t_period));
    }
}

test "T4229: no clock, or an aim that does not fit a period, never waits" {
    try testing.expectEqual(@as(i64, 0), openingWait(1_000_000, null, 24_000));
    const c: Clock = .{ .target = 1_000_000, .period = t_period };
    try testing.expectEqual(@as(i64, 0), openingWait(1_000_000, c, t_period));
    try testing.expectEqual(@as(i64, 0), openingWait(1_000_000, .{ .target = 1_000_000, .period = 0 }, 24_000));
    // The shipped aim fits a 120 Hz period, so the hold has room to act.
    try testing.expect(release_ahead_aim_us < 8333);
    try testing.expect(opening_steps >= 1);
}

// 120 Hz at a 10 MHz QPC: 83_333 ticks a t_period, t_lead 34_000, t_span 15_000.
const t_period: i64 = 83_333;
const t_lead: i64 = 34_000;
const t_span: i64 = 15_000;
const t_margin: i64 = 2_500;

test "ticks converts microseconds at the counter's frequency" {
    try testing.expectEqual(@as(u64, 34_000), ticks(latch_lead_us, 10_000_000));
    try testing.expectEqual(@as(u64, 15_000), ticks(burst_span_us, 10_000_000));
}

test "a latch well ahead of the burst is not waited for" {
    // The compose targets t=1_000_000, its latch at 966_000; now 900_000 is
    // 66_000 ticks before it, far more than the burst needs.
    const c: Clock = .{ .target = 1_000_000, .period = t_period };
    try testing.expectEqual(@as(i64, 0), latchWait(900_000, c, t_lead, t_span, t_margin));
}

test "a latch inside the burst is waited out, plus the t_margin" {
    const c: Clock = .{ .target = 1_000_000, .period = t_period };
    // 10_000 ticks before the latch at 966_000: the burst would straddle it.
    try testing.expectEqual(@as(i64, 10_000 + t_margin), latchWait(956_000, c, t_lead, t_span, t_margin));
    // Exactly on the latch: wait only the t_margin.
    try testing.expectEqual(@as(i64, t_margin), latchWait(966_000, c, t_lead, t_span, t_margin));
}

test "a target in the past projects forward by whole periods" {
    // The last compose read was ten periods ago; the latch it implies now is
    // at 1_000_000 + 10 * period - lead.
    const c: Clock = .{ .target = 1_000_000, .period = t_period };
    const latch: i64 = 1_000_000 + 10 * t_period - t_lead;
    try testing.expectEqual(@as(i64, 5_000 + t_margin), latchWait(latch - 5_000, c, t_lead, t_span, t_margin));
    try testing.expectEqual(@as(i64, 0), latchWait(latch - t_span, c, t_lead, t_span, t_margin));
    // Just past a latch: the next one is a whole period away.
    try testing.expectEqual(@as(i64, 0), latchWait(latch + 1, c, t_lead, t_span, t_margin));
}

test "a target ahead of now is handled the same way" {
    const c: Clock = .{ .target = 2_000_000, .period = t_period };
    // The latch one t_period before that compose is 2_000_000 - t_period - t_lead.
    const latch: i64 = 2_000_000 - t_period - t_lead;
    try testing.expectEqual(@as(i64, 1 + t_margin), latchWait(latch - 1, c, t_lead, t_span, t_margin));
}

test "a pane is gathered once its renderer waits at the held size" {
    const size: u64 = (@as(u64, 800) << 32) | 600;
    const old: u64 = (@as(u64, 780) << 32) | 600;
    // Nothing armed: nothing to wait for.
    try testing.expect(gathered(0, 0));
    try testing.expect(gathered(0, old));
    // Armed and the renderer still drawing: not yet.
    try testing.expect(!gathered(size, 0));
    // Waiting, but at a stale size: not the frame the burst wants.
    try testing.expect(!gathered(size, old));
    try testing.expect(gathered(size, size));
}

test "a held frame outlasts the gather plus the latch step" {
    try testing.expect(@as(u64, hold_timeout_ms) * 1000 > gather_us + burst_span_us + latch_margin_us);
}

test "T2713: a held frame outlasts the rest of the pass too, a desk rebuild included" {
    // The hold starts inside the pane batch; the pass tail runs before the
    // gather even begins.
    try testing.expect(@as(u64, hold_timeout_ms) * 1000 > pass_tail_us + gather_us + burst_span_us + latch_margin_us);
    // The step that went red: an ~11.6 ms desk rebuild is inside the tail.
    try testing.expect(pass_tail_us >= 11_600);
}

test "no clock, or a nonsense one, never adds a wait" {
    try testing.expectEqual(@as(i64, 0), latchWait(5, null, t_lead, t_span, t_margin));
    try testing.expectEqual(@as(i64, 0), latchWait(5, .{ .target = 10, .period = 0 }, t_lead, t_span, t_margin));
    try testing.expectEqual(@as(i64, 0), latchWait(5, .{ .target = 10, .period = -4 }, t_lead, t_span, t_margin));
}

test "the wait never exceeds the burst span plus the margin" {
    const c: Clock = .{ .target = 123_456, .period = t_period };
    var now: i64 = 0;
    while (now < 3 * t_period) : (now += 997) {
        const w = latchWait(now, c, t_lead, t_span, t_margin);
        try testing.expect(w >= 0);
        try testing.expect(w <= t_span + t_margin);
    }
}

test "T4154: foldSpan rises at once, falls by a quarter, stays in bounds" {
    const lo: i64 = 3_000;
    const hi: i64 = 60_000;
    // The first sample is taken as it is.
    try testing.expectEqual(@as(i64, 12_000), foldSpan(0, 12_000, lo, hi));
    // A slower step raises it at once.
    try testing.expectEqual(@as(i64, 20_000), foldSpan(12_000, 20_000, lo, hi));
    // A faster one lowers it a quarter of the gap.
    try testing.expectEqual(@as(i64, 17_000), foldSpan(20_000, 8_000, lo, hi));
    // Clamped both ways, the sample and the result.
    try testing.expectEqual(@as(i64, hi), foldSpan(12_000, 900_000, lo, hi));
    try testing.expectEqual(@as(i64, lo), foldSpan(0, 10, lo, hi));
    try testing.expectEqual(@as(i64, lo), foldSpan(lo, -5, lo, hi));
    // A run of fast steps converges on them.
    var e: i64 = hi;
    var i: usize = 0;
    while (i < 64) : (i += 1) e = foldSpan(e, 9_000, lo, hi);
    try testing.expect(e >= 9_000 and e <= 9_010);
}

test "T4154: a release inside the band is not delayed" {
    const c: Clock = .{ .target = 1_000_000, .period = t_period };
    const lo: i64 = 3_000;
    const hi: i64 = 55_000;
    const aim: i64 = 35_000;
    // span 25_000; release at 950_000 is 50_000 ahead of the 1_000_000 compose.
    try testing.expectEqual(@as(i64, 0), releaseWait(925_000, c, 25_000, lo, hi, aim));
    // Exactly on either edge still counts as inside.
    try testing.expectEqual(@as(i64, 0), releaseWait(1_000_000 - hi - 25_000, c, 25_000, lo, hi, aim));
    try testing.expectEqual(@as(i64, 0), releaseWait(1_000_000 - lo - 25_000, c, 25_000, lo, hi, aim));
}

test "T4154: a release too far ahead of its compose is pushed to the aim" {
    const c: Clock = .{ .target = 1_000_000, .period = t_period };
    // Release 70_000 ahead (the night film's bad zone): wait 35_000 so it
    // lands 35_000 ahead.
    const now: i64 = 1_000_000 - 70_000 - 25_000;
    try testing.expectEqual(@as(i64, 35_000), releaseWait(now, c, 25_000, 3_000, 55_000, 35_000));
}

test "T4154: a release just before a compose aims at the next one" {
    const c: Clock = .{ .target = 1_000_000, .period = t_period };
    // Release 1_000 ahead: wait so it is 35_000 ahead of the compose after.
    const now: i64 = 1_000_000 - 1_000 - 25_000;
    try testing.expectEqual(@as(i64, 1_000 + t_period - 35_000), releaseWait(now, c, 25_000, 3_000, 55_000, 35_000));
    // A release exactly on a compose (0 ahead) is too late as well.
    try testing.expectEqual(@as(i64, t_period - 35_000), releaseWait(1_000_000 - 25_000, c, 25_000, 3_000, 55_000, 35_000));
}

test "T4154: after the wait, every release lands inside the band" {
    const c: Clock = .{ .target = 123_457, .period = t_period };
    const lo: i64 = 3_000;
    const hi: i64 = 55_000;
    const aim: i64 = 35_000;
    var now: i64 = 0;
    while (now < 3 * t_period) : (now += 613) {
        const w = releaseWait(now, c, 25_000, lo, hi, aim);
        try testing.expect(w >= 0);
        try testing.expect(w < t_period);
        // Waiting again from where the wait ends asks for nothing more.
        try testing.expectEqual(@as(i64, 0), releaseWait(now + w, c, 25_000, lo, hi, aim));
    }
}

test "T4154: no clock, a nonsense band, or a band wider than a period never waits" {
    try testing.expectEqual(@as(i64, 0), releaseWait(5, null, 25_000, 3_000, 55_000, 35_000));
    const c: Clock = .{ .target = 1_000_000, .period = t_period };
    // aim outside (lo, hi)
    try testing.expectEqual(@as(i64, 0), releaseWait(900_000, c, 25_000, 3_000, 55_000, 60_000));
    // 240 Hz: the aim is past a whole period.
    const fast: Clock = .{ .target = 1_000_000, .period = 41_666 };
    try testing.expectEqual(@as(i64, 0), releaseWait(900_000, fast, 25_000, 3_000, 55_000, 45_000));
    try testing.expect(releaseWait(900_000, fast, 25_000, 3_000, 55_000, 35_000) >= 0);
}

test "T4154: release-band constants are ordered and fit a 120 Hz period" {
    try testing.expect(release_ahead_min_us < release_ahead_aim_us);
    try testing.expect(release_ahead_aim_us < release_ahead_max_us);
    try testing.expect(release_ahead_max_us < 8333);
}

test "T4229: the 2026-12-16 film's releases - every bad one is outside the band, every clean one inside" {
    // Microseconds a release landed ahead of the compose after it, from the
    // right-grow film's trace (resize-film-align + grow-latch-released).
    const bad = [_]u64{ 150, 4_350, 4_490, 5_150, 8_130 };
    const clean = [_]u64{ 1_250, 1_860, 2_460, 3_420, 3_750, 4_090, 4_300 };
    for (bad) |a| try testing.expect(a < release_ahead_min_us or a > release_ahead_max_us);
    // The clean ones the band takes; those under its floor or over its ceiling
    // are margin for a span that runs off its estimate, not a defect.
    var inside: usize = 0;
    for (clean) |a| {
        if (a >= release_ahead_min_us and a <= release_ahead_max_us) inside += 1;
    }
    try testing.expect(inside >= 5);
    // The aim leaves more than the film's worst span error (850 us) on both sides.
    try testing.expect(release_ahead_aim_us - release_ahead_min_us >= 850);
    try testing.expect(release_ahead_max_us - release_ahead_aim_us >= 850);
}

test "T4229: a drag's first step guards the first-step span, later ones the estimate" {
    const first: i64 = 45_000;
    const default: i64 = 30_000;
    // No estimate yet: the first step guards `first`, a later one `default`.
    try testing.expectEqual(first, guardSpan(0, true, first, default));
    try testing.expectEqual(default, guardSpan(0, false, first, default));
    // An estimate carried from an earlier drag: the first step still guards
    // at least `first`, and more when the estimate is longer.
    try testing.expectEqual(first, guardSpan(27_000, true, first, default));
    try testing.expectEqual(@as(i64, 52_000), guardSpan(52_000, true, first, default));
    try testing.expectEqual(@as(i64, 27_000), guardSpan(27_000, false, first, default));
}

test "T4229: the first step's sample never moves the estimate" {
    const lo: i64 = 3_000;
    const hi: i64 = 60_000;
    // The banda film: a 42_790-tick first step, then 25_300, 30_580, 24_860.
    // Taken as it is, the first step held the estimate over 33_000 for four
    // steps; left out, the estimate is the later steps' own.
    try testing.expectEqual(@as(i64, 0), foldStep(0, 42_790, true, lo, hi));
    try testing.expectEqual(@as(i64, 27_000), foldStep(27_000, 42_790, true, lo, hi));
    var e = foldStep(0, 42_790, true, lo, hi);
    for ([_]i64{ 25_300, 30_580, 24_860 }) |s| e = foldStep(e, s, false, lo, hi);
    try testing.expect(e < 31_000);
    // Every later step folds exactly as `foldSpan` does.
    try testing.expectEqual(foldSpan(20_000, 8_000, lo, hi), foldStep(20_000, 8_000, false, lo, hi));
}

test "T4229: the span guesses sit inside the fold's bounds, the first step's above the rest" {
    try testing.expect(frame_span_min_us <= frame_span_default_us);
    try testing.expect(frame_span_default_us < frame_span_first_us);
    try testing.expect(frame_span_first_us <= frame_span_max_us);
}

test "T4229: the first-step guess covers what the 2026-12-17 films' first steps measured" {
    // sample_us of every step=0 in the six idle-GPU films (grow, then shrink).
    const samples = [_]u64{ 5958, 6364, 9366, 6067, 6626, 5954, 6271, 6031 };
    var sorted = samples;
    std.mem.sort(u64, &sorted, {}, std.sort.asc(u64));
    const median = (sorted[3] + sorted[4]) / 2;
    // Within half a millisecond of the median: a release planned on the guess
    // lands within half a millisecond of the aim, inside the band either way.
    try testing.expect(frame_span_first_us + 500 >= median);
    try testing.expect(frame_span_first_us <= median + 500);
    try testing.expect(release_ahead_aim_us - 500 > release_ahead_min_us);
}

test "T4154: a grow's guard waits out a latch inside the measured span" {
    // The same arithmetic as the burst, over the frame-change span: a latch
    // 5_000 ticks ahead of a 12_000-tick span is waited out, one 20_000
    // ahead is not.
    const c: Clock = .{ .target = 1_000_000, .period = t_period };
    const latch: i64 = 1_000_000 - t_lead;
    try testing.expectEqual(@as(i64, 5_000 + t_margin), latchWait(latch - 5_000, c, t_lead, 12_000, t_margin));
    try testing.expectEqual(@as(i64, 0), latchWait(latch - 20_000, c, t_lead, 12_000, t_margin));
}
