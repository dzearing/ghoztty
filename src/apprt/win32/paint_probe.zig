//! The one thing an acceptance script cannot photograph: that a window
//! REPAINTED ITSELF (T1405).
//!
//! Every pixel oracle in `test/win32/` reads a window by handing it a DC and
//! asking for a frame — `WM_PRINTCLIENT` under `-Sync`, `PrintWindow(
//! PW_RENDERFULLCONTENT)` otherwise. That frame is drawn on demand, from the
//! current state, so it looks identical whether the app invalidated the window
//! a moment ago or has not drawn anything since it launched. Measured rather
//! than reasoned: `system_colors.repaintForColorChange` was cut down to a bare
//! cache drop with no `RedrawWindow` at all, and `chrome-theme.ps1` still
//! reported ALL PASS across 129 assertions.
//!
//! So the repaint is counted where it happens instead. A `WM_PAINT` handler
//! calls `record`, and under `GHOZTTY_PAINT_PROBE` each call prints one line:
//!
//!     paint-probe surface=viewer_toc n=3
//!
//! A script reads those lines out of the app's stderr, which is a channel the
//! camera cannot contaminate: `WM_PRINTCLIENT` deliberately does NOT record,
//! because a paint the harness asked for is exactly the thing that must not
//! count as the app repainting on its own. That asymmetry is the whole oracle
//! — leave it alone. `test/win32/printclient-audit.ps1` section D enforces it
//! (T1406): no `WM_PRINTCLIENT` arm may reach `record`, directly or through a
//! helper, and every `Surface` must be recorded from a `WM_PAINT` arm.
//!
//! That covers `-Sync` only. A COMPOSED capture of the top-level window
//! (`PrintWindow(PW_RENDERFULLCONTENT)`, i.e. `Get-TestChromePixels` on the
//! default composition chrome) is answered with a real `WM_PAINT`, which this
//! counts: T2894 measured two `window` paints per `Get-TestChromePixels`
//! (it reads twice). So a composed capture repaints the chrome before reading
//! it, exactly like `-Sync` - and a count that spans one is contaminated. Take
//! the count across the state change with no capture in between
//! (close-glyph-white.ps1 and tab-color.ps1 have the shape).
//!
//! The counters are UI-thread only, like `system_colors`' accent cache, and
//! for the same reason: every `WM_PAINT` is delivered on the thread that owns
//! the window. There is no lock because there is no second reader, and adding
//! one would imply otherwise.
//!
//! Cost when the env var is absent: one already-resolved bool test per paint.
//! The counters still advance so a probe enabled by a later build of the same
//! run cannot report a count that never started at zero.

const std = @import("std");

const log = std.log.scoped(.paint_probe);

/// The surfaces worth counting. Small on purpose: a probe is added when a
/// claim about repainting needs an oracle, not preemptively.
pub const Surface = enum {
    /// The top-level `GhozttyWindow` chrome — caption, tab strip, dividers.
    /// Note for anyone writing an assertion on it: the hero carousel
    /// refreshes its thumbnails on a 150ms timer, so this counter advances
    /// on its own while hero mode is active. `viewer_toc` is the quiet
    /// surface.
    window,
    /// The viewer's contents card (`GhozttyViewerTOC`), a real child HWND.
    /// It repaints only when something invalidates it, which is what makes it
    /// the surface T1405's assertion is written against — a child never
    /// receives a color-change broadcast itself, so its repaint can only have
    /// come from its owner's `RDW_ALLCHILDREN`.
    viewer_toc,
    /// The pane banner popup (`GhozttyBannerOverlay`, T4046) on its popup
    /// path - the fallback where no composition present is available. Quiet
    /// at rest: only the collapse and glide timers repaint it, and only while
    /// a toggle is animating. On the composition path the card is a visual
    /// rendered by `WM_APP_BANNER_VISUAL`, never by `WM_PAINT`, so this
    /// counter does not move there; that path's oracle is its own log lines.
    banner,
};

const surface_count = @typeInfo(Surface).@"enum".fields.len;

var counts = [_]u64{0} ** surface_count;
var enabled_cache: ?bool = null;

/// Count one paint of `surface` and return the new total. Pure but for the
/// module-level counters, so the arithmetic is testable without a window.
pub fn bump(surface: Surface) u64 {
    const i = @intFromEnum(surface);
    counts[i] += 1;
    return counts[i];
}

/// How many paints of `surface` have been counted so far.
pub fn count(surface: Surface) u64 {
    return counts[@intFromEnum(surface)];
}

/// Read the gate once. Env lookups are not free and a paint handler is a hot
/// path.
pub fn enabled() bool {
    if (enabled_cache) |e| return e;
    const e = std.process.hasNonEmptyEnvVarConstant("GHOZTTY_PAINT_PROBE");
    enabled_cache = e;
    return e;
}

/// Called from a `WM_PAINT` handler, and from nowhere else — see the module
/// comment for why `WM_PRINTCLIENT` must not call this.
pub fn record(surface: Surface) void {
    const n = bump(surface);
    if (!enabled()) return;
    log.info("paint-probe surface={s} n={d}", .{ @tagName(surface), n });
}

/// The chrome's two band painters (T2987). Not `Surface`s: a surface is a
/// WM_PAINT the window received, and these run inside one - under
/// `WM_PRINTCLIENT` too, so they are not part of the camera-proof oracle
/// above. What they answer is narrower: did THIS paint redraw the caption or
/// the strip, and how many buffers has that painter ever built? A paint whose
/// clip misses a band must not advance its count, and `builds` must hold still
/// across paints at one size.
pub const Painter = enum { caption, strip };

const painter_count = @typeInfo(Painter).@"enum".fields.len;

var painter_runs = [_]u64{0} ** painter_count;

/// Count one run of `p` and return the new total.
pub fn bumpPainter(p: Painter) u64 {
    const i = @intFromEnum(p);
    painter_runs[i] += 1;
    return painter_runs[i];
}

/// Called by a band painter once it has committed to drawing. `builds` is its
/// buffer's lifetime build count, printed alongside so one line carries both
/// halves of T2987's claim.
pub fn painter(p: Painter, builds: u32) void {
    const n = bumpPainter(p);
    if (!enabled()) return;
    log.info("chrome-painter name={s} n={d} builds={d}", .{ @tagName(p), n, builds });
}

/// Window-owned animation that paints from its own clock, through `GetDC`,
/// with no `WM_PAINT` at all (T2897). A capture cannot see these paths: it
/// sends the window a `WM_PAINT` (or `WM_PRINTCLIENT`), whose full paint
/// re-derives the right frame from the clock, so a harness reading pixels
/// passes whether or not the timer ever ran. Counted from the `WM_TIMER`
/// tick that paints, and from nowhere a capture reaches - printclient-audit
/// section D holds both halves:
///
///     timer-paint name=busy_ring n=12
pub const Tick = enum {
    /// One frame of the busy light's turning ring (`busyLightTick`): only
    /// while a light is lit and the window is in use. Holds still at rest.
    busy_ring,
    /// One timer-driven desk repaint for the focus glow's move
    /// (`focusGlowStep`): at least one per focus change - the compositor
    /// declares its fade from the first - then every step on the stepped arm.
    focus_glow,
};

const tick_count = @typeInfo(Tick).@"enum".fields.len;

var tick_runs = [_]u64{0} ** tick_count;

/// Count one timer-driven paint of `t` and return the new total.
pub fn bumpTick(t: Tick) u64 {
    const i = @intFromEnum(t);
    tick_runs[i] += 1;
    return tick_runs[i];
}

/// Called from a `WM_TIMER` tick that has just painted, and from nowhere a
/// `WM_PAINT` or `WM_PRINTCLIENT` reaches (see `Tick`).
pub fn tick(t: Tick) void {
    const n = bumpTick(t);
    if (!enabled()) return;
    log.info("timer-paint name={s} n={d}", .{ @tagName(t), n });
}

/// Test-only: the counters are module state, so a test that asserts on them
/// has to start from a known point.
fn resetForTest() void {
    counts = [_]u64{0} ** surface_count;
    painter_runs = [_]u64{0} ** painter_count;
    tick_runs = [_]u64{0} ** tick_count;
}

test "timer paints are counted apart from window paints" {
    resetForTest();
    defer resetForTest();

    try std.testing.expectEqual(@as(u64, 1), bumpTick(.busy_ring));
    tick(.busy_ring);
    try std.testing.expectEqual(@as(u64, 3), bumpTick(.busy_ring));
    try std.testing.expectEqual(@as(u64, 1), bumpTick(.focus_glow));
    try std.testing.expectEqual(@as(u64, 0), count(.window));
}

test "painter runs are counted apart from window paints" {
    resetForTest();
    defer resetForTest();

    try std.testing.expectEqual(@as(u64, 1), bumpPainter(.caption));
    try std.testing.expectEqual(@as(u64, 1), bumpPainter(.strip));
    painter(.strip, 1);
    try std.testing.expectEqual(@as(u64, 3), bumpPainter(.strip));
    try std.testing.expectEqual(@as(u64, 0), count(.window));
}

test "bump counts each surface independently" {
    resetForTest();
    defer resetForTest();

    try std.testing.expectEqual(@as(u64, 0), count(.window));
    try std.testing.expectEqual(@as(u64, 1), bump(.window));
    try std.testing.expectEqual(@as(u64, 2), bump(.window));
    try std.testing.expectEqual(@as(u64, 1), bump(.viewer_toc));
    try std.testing.expectEqual(@as(u64, 2), count(.window));
    try std.testing.expectEqual(@as(u64, 1), count(.viewer_toc));
}

test "record still counts when the probe is off" {
    resetForTest();
    defer resetForTest();

    // The line is what the env var gates, not the counting: a probe turned on
    // by an env var this process never saw would otherwise report totals that
    // silently began mid-run.
    record(.viewer_toc);
    record(.viewer_toc);
    try std.testing.expectEqual(@as(u64, 2), count(.viewer_toc));
}
