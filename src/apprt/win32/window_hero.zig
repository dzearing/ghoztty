const Window = @import("Window.zig");

const std = @import("std");
const builtin = @import("builtin");
const App = @import("App.zig");
const gl_comp_present = @import("../../renderer/gl_comp_present.zig");
const PaneView = @import("PaneView.zig");
const pane_stash = @import("pane_stash.zig");
const pane_tabs = @import("pane_tabs.zig");
const w32 = @import("win32.zig");
const FrameClock = @import("FrameClock.zig");
const HeroCarousel = @import("HeroCarousel.zig");
const hero_math = @import("hero_math.zig");
const hero_snap_schedule = @import("hero_snap_schedule.zig");
const build_config = @import("../../build_config.zig");
const chrome_comp = @import("chrome_comp.zig");
const split_geometry = @import("split_geometry.zig");
const strip_face = @import("strip_face.zig");
const comp_overlay = @import("../../renderer/comp_overlay.zig");

const HERO_ANIM_TICK_MS = Window.HERO_ANIM_TICK_MS;
const HERO_ANIM_TIMER_ID = Window.HERO_ANIM_TIMER_ID;
const HERO_DRAG_RESIZE_MS = Window.HERO_DRAG_RESIZE_MS;
const HERO_RECENTER_MS = Window.HERO_RECENTER_MS;
const HERO_SLIDE_MS = Window.HERO_SLIDE_MS;
const HERO_SNAP_INTERVAL_MS = Window.HERO_SNAP_INTERVAL_MS;
const HERO_SNAP_TIMER_ID = Window.HERO_SNAP_TIMER_ID;
const PaneSlot = Window.PaneSlot;
const beginPaneBatch = Window.beginPaneBatch;
const endPaneBatch = Window.endPaneBatch;
const log = Window.log;
const placePane = Window.placePane;

/// Move the hero selection (clamped), focus it, and re-layout — animated
/// (snapshot slide + carousel re-center) when possible, instant otherwise.
pub fn heroSelect(self: *Window, index: isize) void {
    const tab = self.active_tab;
    const n = self.visibleLeafCount(tab);
    if (n == 0) return;
    const clamped: usize = @intCast(@max(0, @min(index, @as(isize, @intCast(n - 1)))));
    log.debug("heroSelect req={} clamped={} cur={} n={}", .{ index, clamped, self.tab_hero_index[tab], n });
    if (clamped == self.tab_hero_index[tab]) return;
    const old_index: usize = self.tab_hero_index[tab];

    // Capture the strip's CURRENT visual position before the switch so
    // the re-center can animate from it (includes wheel scroll and any
    // still-running re-center).
    const old_top0: ?i32 = if (HeroCarousel.geometry(self)) |g| g.top0 else null;

    self.tab_hero_index[tab] = @intCast(clamped);
    const view = self.leafAt(tab, clamped) orelse return;
    self.tab_active_pane[tab] = view;
    // Mac parity: a selection change resets the wheel-scroll offset.
    self.tab_hero_scroll[tab] = 0;

    if (self.heroStartAnims(old_index, clamped, old_top0)) return;
    self.layoutSplits();
    if (view.hwnd()) |h| App.deferSetFocus(h); // T48: defer out of WndProc
}

/// Clamp/deactivate hero state after the tab's tree changed (split
/// created, pane closed, layout rearranged). Also cancels any running
/// animations and drops transient hover/drag state — leaf indices (and
/// tile geometry) are no longer what they referred to.
pub fn heroOnTreeChanged(self: *Window, tab: usize) void {
    self.resetPointerTransients();
    if (!self.tab_hero_active[tab]) return;
    const n = self.visibleLeafCount(tab);
    // Hero stays on over a single pane (T3131, Mac 997b26535): only an
    // empty tab leaves it.
    if (n == 0) {
        const column_before = self.paneSidebarColumnPx();
        self.tab_hero_active[tab] = false;
        self.noteColumnShift(column_before);
        return;
    }
    if (self.tab_hero_index[tab] >= n) self.tab_hero_index[tab] = @intCast(n - 1);
}

/// Focus-follows: clicking (or otherwise focusing) a carousel pane makes
/// it the hero. Called from the WM_SETFOCUS path. Routed through
/// heroSelect so external focus changes get the same animations as
/// keyboard/click selection (the redundant deferred SetFocus it issues is
/// a no-op — the surface already has focus).
pub fn heroOnPaneFocused(self: *Window, pane: *PaneView) void {
    const tab = self.active_tab;
    if (!self.tab_hero_active[tab]) return;
    const index = self.leafIndexOf(tab, pane) orelse return;
    log.debug("heroOnPaneFocused hwnd={?} index={} cur={}", .{ pane.hwnd(), index, self.tab_hero_index[tab] });
    if (index == self.tab_hero_index[tab]) return;
    self.heroSelect(@intCast(index));
}

/// SPI_GETCLIENTAREAANIMATION: users who disabled "animate controls and
/// elements inside windows" get instant selection swaps (T58 decision 5).
/// The switch itself is read in exactly one place (T149) — the banner's
/// collapse animation honors the same preference and must not read it from
/// a second, separately-maintained copy.
pub fn heroAnimationsEnabled() bool {
    return App.clientAreaAnimationsEnabled();
}

/// Eased 0→1 progress of an animation started at `start`, or null once
/// the duration has elapsed (or the monotonic clock is unavailable).
pub fn heroAnimProgress(start: std.time.Instant, duration_ms: f32) ?f32 {
    const now = std.time.Instant.now() catch return null;
    const ms = @as(f32, @floatFromInt(now.since(start))) / std.time.ns_per_ms;
    if (ms >= duration_ms) return null;
    return hero_math.easeInOutCubic(ms / duration_ms);
}

/// The re-center animation's current visual strip offset (0 when idle).
pub fn heroRecenterOffset(self: *Window) i32 {
    const rc = self.hero_recenter orelse return 0;
    const p = heroAnimProgress(rc.start, HERO_RECENTER_MS) orelse return 0;
    const f: f32 = @floatFromInt(rc.from_offset);
    return @intFromFloat(@round(f * (1.0 - p)));
}

/// Begin the selection snapshot-slide + carousel re-center. Returns false
/// when animations should not run (OS reduced-motion, missing snapshots,
/// no window) — the caller then falls back to the instant swap. Call
/// AFTER tab_hero_index/scroll have been updated to the new selection.
pub fn heroStartAnims(self: *Window, old_index: usize, new_index: usize, old_top0: ?i32) bool {
    if (!heroAnimationsEnabled()) return false;
    const hwnd = self.hwnd orelse return false;
    const tab = self.active_tab;
    const out_view = self.leafAt(tab, old_index) orelse return false;
    const in_view = self.leafAt(tab, new_index) orelse return false;
    // The slide owner-paints both SNAPSHOTS; without both DIBs (e.g.
    // immediately after entering hero mode) swap instantly instead.
    //
    // Asked KIND-GENERICALLY, through the same accessor `paintSlideSnap`
    // resolves its frames with (T126). This used to narrow through
    // `surface()`, which is the T397 defect one level up: a viewer produces a
    // thumbnail of its own now (`ICoreWebView2::CapturePreview`) and paints a
    // real carousel tile, but every selection change touching one still fell
    // out here and swapped instantly — so navigating past a viewer animated
    // on some steps of the same strip and not others.
    if (out_view.heroSnapshot() == null or in_view.heroSnapshot() == null) return false;
    const start = std.time.Instant.now() catch return false;

    self.hero_slide = .{ .from_index = old_index, .to_index = new_index, .start = start };
    // Both hero HWNDs stay hidden for the whole slide; the incoming one
    // is shown (and focused) by heroAnimTick when the slide completes.
    if (out_view.hwnd()) |h| _ = w32.ShowWindow(h, w32.SW_HIDE);

    // Re-center: decay from the old strip position to the new centered
    // one (Mac: 0.3s, skipped on first show — entering hero mode never
    // lands here). Clear any previous re-center BEFORE computing the
    // target so geometry() yields the settled position.
    self.hero_recenter = null;
    if (old_top0) |old| recenter: {
        const geo = HeroCarousel.geometry(self) orelse break :recenter;
        const delta = old - geo.top0;
        if (delta != 0) self.hero_recenter = .{ .from_offset = delta, .start = start };
    }

    self.heroSlideUndeclare();
    self.hero_slide_declared = self.declareHeroSlide(old_index, new_index);
    self.hero_stall_due = true;
    _ = FrameClock.arm(hwnd, HERO_ANIM_TIMER_ID, HERO_ANIM_TICK_MS);
    self.heroInvalidateAnimRegions(true, self.hero_recenter != null);
    return true;
}

/// Whether the window's paint draws the running hero slide: one is up and
/// the compositor is not carrying it (T2573).
pub fn heroSlidePainted(self: *const Window) bool {
    return self.hero_slide != null and !self.hero_slide_declared;
}

pub var hero_snap_unpaced_state: ?bool = null;

/// `GHOZTTY_HERO_SNAP_UNPACED=1`, debug builds only (T1737): the window never
/// hears about interaction, so the T1423 quiet gate never closes and every
/// heartbeat captures every tile through a gesture - the pre-T1423 behavior.
/// It is the "before" arm of `test/win32/frame-pacing.ps1`'s A/B; a shipped
/// build ignores the variable.
pub fn heroSnapUnpaced() bool {
    if (comptime !build_config.is_debug) return false;
    if (hero_snap_unpaced_state) |v| return v;
    var buf: [8]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const raw = std.process.getEnvVarOwned(fba.allocator(), "GHOZTTY_HERO_SNAP_UNPACED") catch null;
    const v = if (raw) |r| std.mem.eql(u8, r, "1") else false;
    if (v) log.info("hero snap pacing DISABLED (GHOZTTY_HERO_SNAP_UNPACED=1)", .{});
    hero_snap_unpaced_state = v;
    return v;
}

pub var hero_declare_state: ?bool = null;

/// Whether a hero slide may be handed to the compositor whole (T2573): in
/// the composition pane tree, unless `GHOZTTY_HERO_DECLARE=0` paints it from
/// the window's thread again - the A/B and the negative control of the
/// on-screen stall oracle.
pub fn heroDeclareOn() bool {
    if (hero_declare_state) |v| return v;
    var buf: [8]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const raw = std.process.getEnvVarOwned(fba.allocator(), "GHOZTTY_HERO_DECLARE") catch null;
    const v = gl_comp_present.treeEnabled() and if (raw) |s| !std.mem.eql(u8, s, "0") else true;
    hero_declare_state = v;
    return v;
}

pub fn heroEase(t: f64) f64 {
    return hero_math.easeInOutCubic(@floatCast(t));
}

/// Hand the selection slide `paintSlide` would draw to the compositor
/// (T2573; Mac PaneStage hero glide): both pictures go up once, at the
/// sizes and strip distance `paintSlide` uses, and their offsets run the
/// same ease over `HERO_SLIDE_MS` on DWM's clock. False when it cannot
/// (no desk visual, knob off, a step failed): the paint draws it.
pub fn declareHeroSlide(self: *Window, from: usize, to: usize) bool {
    if (!heroDeclareOn()) return false;
    const host = if (self.chrome_host) |*h| h else return false;
    if (!host.deskLive()) return false;
    const hero = HeroCarousel.splitRects(self, self.heroRect()).hero;
    const w = hero.width();
    const h = hero.height();
    if (w <= 0 or h <= 0) return false;
    const n = @as(usize, @intCast(w)) * @as(usize, @intCast(h));
    const alloc = self.app.core_app.alloc;
    const px = alloc.alloc(u32, 2 * n) catch return false;
    defer alloc.free(px);
    if (!HeroCarousel.slidePicture(self, self.active_tab, from, w, h, px[0..n])) return false;
    if (!HeroCarousel.slidePicture(self, self.active_tab, to, w, h, px[n..])) return false;
    const gap: f32 = @round(40.0 * self.scale);
    const distance = @as(f32, @floatFromInt(h)) + gap;
    const dir: f32 = if (to > from) 1 else -1;
    var segs: [comp_overlay.ease_segments]comp_overlay.Cubic = undefined;
    const span_s: f64 = HERO_SLIDE_MS / 1000.0;
    comp_overlay.fitCurve(heroEase, span_s, &segs);
    host.heroSlide(
        .{ px[0..n], px[n..] },
        w,
        h,
        .{ .left = hero.left, .top = hero.top, .right = hero.right, .bottom = hero.bottom },
        .{ .{ 0, -dir * distance }, .{ dir * distance, 0 } },
        &segs,
        span_s,
    ) catch {
        const f = chrome_comp.Host.lastFailure();
        log.warn("hero slide declare failed at {s}: hr=0x{x:0>8}; the paint draws it", .{ f.stage, chrome_comp.hex(f.hr) });
        return false;
    };
    // The on-screen oracle reads this (hero-glide-onscreen.ps1).
    log.debug("hero slide declared from={d} to={d} hero={d},{d} {d}x{d} distance={d:.0} span_ms={d:.0} slides={d}", .{ from, to, hero.left, hero.top, w, h, distance, HERO_SLIDE_MS, host.hero_slides });
    return true;
}

/// Take a declared hero slide off the compositor.
pub fn heroSlideUndeclare(self: *Window) void {
    if (!self.hero_slide_declared) return;
    self.hero_slide_declared = false;
    if (self.chrome_host) |*h| h.heroSlideHide();
}

/// `GHOZTTY_DEBUG_HERO_STALL_MS=<n>` (debug builds, T2573): block the
/// window's thread for n ms at a hero slide's first tick - the on-screen
/// oracle's stand-in for a busy UI thread (`glideDebugStall`'s shape). A
/// slide the compositor runs moves on through it; a painted one freezes.
pub fn heroDebugStall() void {
    if (comptime builtin.mode != .Debug) return;
    const raw = std.process.getEnvVarOwned(std.heap.page_allocator, "GHOZTTY_DEBUG_HERO_STALL_MS") catch return;
    defer std.heap.page_allocator.free(raw);
    const ms = std.fmt.parseInt(u32, std.mem.trim(u8, raw, " \t\r\n"), 10) catch return;
    if (ms == 0) return;
    log.info("hero slide debug stall ms={d}", .{ms});
    std.Thread.sleep(@as(u64, @min(ms, 5000)) * std.time.ns_per_ms);
}

/// ~16ms animation heartbeat: repaint the animating regions; finish the
/// slide (show + focus the incoming pane) and the re-center when their
/// clocks run out; kill the timer once nothing animates.
pub fn heroAnimTick(self: *Window) void {
    const hwnd = self.hwnd orelse return;
    if (self.tab_count == 0 or !self.tab_hero_active[self.active_tab]) {
        self.heroCancelAnims();
        return;
    }
    if (self.hero_stall_due) {
        self.hero_stall_due = false;
        heroDebugStall();
    }
    // A declared slide's pictures move on their own; only its landing is
    // this tick's (T2573).
    const had_slide = self.heroSlidePainted();
    const had_recenter = self.hero_recenter != null;
    var any = false;
    if (self.hero_slide) |s| {
        if (heroAnimProgress(s.start, HERO_SLIDE_MS) == null) {
            self.hero_slide = null;
            self.heroShowSelected(true);
            self.heroSlideUndeclare();
        } else any = true;
    }
    if (self.hero_recenter) |rc| {
        if (heroAnimProgress(rc.start, HERO_RECENTER_MS) == null) {
            self.hero_recenter = null;
        } else any = true;
    }
    self.heroInvalidateAnimRegions(had_slide, had_recenter);
    if (!any) FrameClock.disarm(hwnd, HERO_ANIM_TIMER_ID);
}

/// Show (and optionally focus) the selected hero pane. Used at the end
/// of a slide — while one runs, every hero HWND is hidden.
pub fn heroShowSelected(self: *Window, focus: bool) void {
    const tab = self.active_tab;
    if (!self.tab_hero_active[tab]) return;
    const view = self.leafAt(tab, self.tab_hero_index[tab]) orelse return;
    if (view.hwnd()) |h| {
        _ = w32.ShowWindow(h, w32.SW_SHOW);
        if (focus) App.deferSetFocus(h); // T48: defer out of WndProc
    }
}

/// Drop animation state without waiting for it to complete. If a slide
/// was mid-flight its panes are all hidden — reveal the selected one
/// (without stealing focus; every caller either re-layouts right after
/// or is tearing the tab down).
pub fn heroCancelAnims(self: *Window) void {
    if (self.hero_slide == null and self.hero_recenter == null) return;
    const had_slide = self.hero_slide != null;
    self.hero_slide = null;
    self.hero_recenter = null;
    if (self.hwnd) |h| FrameClock.disarm(h, HERO_ANIM_TIMER_ID);
    self.hero_stall_due = false;
    if (had_slide) self.heroShowSelected(false);
    self.heroSlideUndeclare();
}

/// Reset every transient pointer interaction: hero animations, hero hover
/// chrome, a hero divider drag (releasing the mouse capture), and the split
/// divider hover (T233). Called on tab switch, tree change, and hero-mode
/// exit — all three invalidate the handles and leaf indices this state
/// refers to.
pub fn resetPointerTransients(self: *Window) void {
    self.heroCancelAnims();
    self.tabTipHide();
    self.hero_hover_tile = -1;
    self.hero_divider_hover = false;
    self.hover_split = null;
    self.hover_grip = null;
    self.rearrange_hover = null;
    if (self.hero_divider_drag) {
        self.hero_divider_drag = false;
        _ = w32.ReleaseCapture();
    }
}

/// Invalidate the regions the animations paint: the hero rect for the
/// slide, the divider + carousel column for the re-center.
pub fn heroInvalidateAnimRegions(self: *Window, slide: bool, recenter: bool) void {
    const hwnd = self.hwnd orelse return;
    if (!slide and !recenter) return;
    const split = HeroCarousel.splitRects(self, self.heroRect());
    if (slide) {
        var r: w32.RECT = .{
            .left = split.hero.left,
            .top = split.hero.top,
            .right = split.hero.right,
            .bottom = split.hero.bottom,
        };
        _ = w32.InvalidateRect(hwnd, &r, 0);
    }
    if (recenter) {
        var r: w32.RECT = .{
            .left = split.divider.left,
            .top = split.carousel.top,
            .right = split.carousel.right,
            .bottom = split.carousel.bottom,
        };
        _ = w32.InvalidateRect(hwnd, &r, 0);
    }
}

/// Repaint the divider + carousel column (hover chrome, wheel scroll,
/// divider drag).
pub fn heroInvalidateCarousel(self: *Window) void {
    self.heroInvalidateAnimRegions(false, true);
}

/// Is the point (client coords) inside the hero/carousel divider's GRAB zone?
/// That zone is wider than the drawn band (T1422, Mac 83e6359be): it reaches
/// the split divider's grab half into the hero pane and the carousel, so its
/// hero-side edge lies over the hero surface — which answers HTTRANSPARENT
/// there (App.surfaceWndProc's WM_NCHITTEST) so the hit reaches this window.
/// The cursor, the hover, the drag and the double-click all ask this one
/// question, so the resize cursor can never promise a target that is not there.
pub fn heroHitDivider(self: *Window, x: i32, y: i32) bool {
    if (self.tab_count == 0 or !self.tab_hero_active[self.active_tab]) return false;
    if (self.visibleLeafCount(self.active_tab) == 0) return false;
    const split = HeroCarousel.splitRects(self, self.heroRect());
    return hero_math.dividerGrab(split, split_geometry.grabHalfPx(self.scale)).contains(x, y);
}

/// Wheel over the carousel column (divider band included) scrolls the
/// thumbnail strip — clamped to half the strip overflow either way (Mac
/// parity). Client coords; returns true when the event was consumed.
pub fn heroWheel(self: *Window, x: i32, y: i32, raw_delta: i16) bool {
    if (self.tab_count == 0 or !self.tab_hero_active[self.active_tab]) return false;
    const geo = HeroCarousel.geometry(self) orelse return false;
    if (x < geo.split.divider.left or y < geo.split.carousel.top) return false;
    // One detent scrolls half a tile step — proportional to tile size so
    // the feel is stable across carousel widths and DPI.
    const step: f32 = @as(f32, @floatFromInt(geo.layout.thumb_h + geo.layout.gap)) / 2.0;
    const notches: f32 = @as(f32, @floatFromInt(raw_delta)) /
        @as(f32, @floatFromInt(w32.WHEEL_DELTA));
    // Manual scrolling takes over from a running re-center animation.
    self.hero_recenter = null;
    const tab = self.active_tab;
    const cur = hero_math.clampScroll(
        self.tab_hero_scroll[tab],
        geo.split.carousel,
        geo.layout,
        geo.count,
    );
    const next = hero_math.clampScroll(
        cur + @as(i32, @intFromFloat(@round(notches * step))),
        geo.split.carousel,
        geo.layout,
        geo.count,
    );
    self.tab_hero_scroll[tab] = next;
    // Debug-build oracle for hero-mode.ps1 (wheel reaches the carousel).
    log.debug("hero wheel scroll={} raw={}", .{ next, raw_delta });
    self.heroInvalidateCarousel();
    return true;
}

/// Surface-side wheel fallback (T58 decision 4): without Win10+ hover
/// routing, wheel messages follow keyboard focus (= the hero pane), so
/// the hero surface forwards wheel events that happen over the carousel.
/// Returns true when consumed.
pub fn heroWheelScreenCursor(self: *Window, raw_delta: i16) bool {
    if (self.tab_count == 0 or !self.tab_hero_active[self.active_tab]) return false;
    const hwnd = self.hwnd orelse return false;
    var pt: w32.POINT = undefined;
    if (w32.GetCursorPos_(&pt) == 0) return false;
    _ = w32.ScreenToClient(hwnd, &pt);
    return self.heroWheel(pt.x, pt.y, raw_delta);
}

/// Mouse move below the tab bar while hero mode is active: tile hover
/// chrome + divider hover accent. Registers TrackMouseEvent (shared
/// `tracking_mouse` flag with the tab bar) so WM_MOUSELEAVE clears state.
pub fn heroMouseMove(self: *Window, x: i32, y: i32) void {
    if (!self.tracking_mouse) {
        var tme = w32.TRACKMOUSEEVENT{
            .cbSize = @sizeOf(w32.TRACKMOUSEEVENT),
            .dwFlags = w32.TME_LEAVE,
            .hwndTrack = self.hwnd orelse return,
            .dwHoverTime = 0,
        };
        _ = w32.TrackMouseEvent(&tme);
        self.tracking_mouse = true;
    }
    const new_tile: isize = if (HeroCarousel.hitTest(self, x, y)) |i| @intCast(i) else -1;
    if (new_tile != self.hero_hover_tile) {
        self.heroInvalidateTile(self.hero_hover_tile);
        self.heroInvalidateTile(new_tile);
        self.hero_hover_tile = new_tile;
        // Debug-build oracle for hero-mode.ps1 (hover chrome reacts).
        log.debug("hero hover tile={}", .{new_tile});
    }
    const new_div = self.heroHitDivider(x, y);
    if (new_div != self.hero_divider_hover) {
        self.hero_divider_hover = new_div;
        // Debug-build oracle for hero-mode.ps1, the `divider hover=` idiom
        // (T233/T250): a POSTED WM_MOUSEMOVE cannot hold a hover on the
        // background test desktop, because TrackMouseEvent watches the real
        // cursor and WM_MOUSELEAVE lands within a frame — so the TRIGGER is
        // unobservable without this line. (The hovered PAINT is capturable
        // since T282, through the `capture-hover` action, which holds the
        // whole probe on one GUI-thread stack; that is a different question
        // from "did the state change", which is what this answers.)
        log.debug("hero divider hover={}", .{new_div});
        self.heroInvalidateDivider();
    }
}

/// WM_MOUSELEAVE: drop hover chrome (tile + divider).
pub fn heroMouseLeave(self: *Window) void {
    if (self.hero_hover_tile != -1) {
        self.heroInvalidateTile(self.hero_hover_tile);
        self.hero_hover_tile = -1;
    }
    if (self.hero_divider_hover) {
        self.hero_divider_hover = false;
        self.heroInvalidateDivider();
    }
}

pub fn heroInvalidateTile(self: *Window, index: isize) void {
    if (index < 0) return;
    const hwnd = self.hwnd orelse return;
    if (HeroCarousel.tileRect(self, @intCast(index))) |r| {
        var inv = r;
        _ = w32.InvalidateRect(hwnd, &inv, 0);
    }
}

pub fn heroInvalidateDivider(self: *Window) void {
    const hwnd = self.hwnd orelse return;
    const split = HeroCarousel.splitRects(self, self.heroRect());
    var r: w32.RECT = .{
        .left = split.divider.left,
        .top = split.divider.top,
        .right = split.divider.right,
        .bottom = split.divider.bottom,
    };
    _ = w32.InvalidateRect(hwnd, &r, 0);
}

/// Begin a hero divider drag (mouse captured until WM_LBUTTONUP). `x` is the
/// press, in client coords, anywhere in the grab zone.
pub fn heroStartDividerDrag(self: *Window, x: i32) void {
    self.hero_divider_drag = true;
    self.hero_drag_resize_ms = 0;
    const div = HeroCarousel.splitRects(self, self.heroRect()).divider;
    self.hero_drag_grab_dx = x - @divTrunc(div.left + div.right, 2);
    if (self.hwnd) |h| _ = w32.SetCapture(h);
    self.heroInvalidateDivider();
}

/// Divider drag tick: recompute the per-tab ratio from the absolute
/// cursor position (no incremental deltas — the Mac measures in global
/// coords for the same no-oscillation reason). The carousel repaints
/// every tick; the leaf resize is throttled to 80ms (T58 decision 4).
pub fn heroUpdateDividerDrag(self: *Window, x: i32) void {
    if (!self.hero_divider_drag) return;
    const tab = self.active_tab;
    const rect = self.heroRect();
    const w: f32 = @floatFromInt(@max(rect.right - rect.left, 1));
    const band: f32 = @floatFromInt(HeroCarousel.splitRects(self, rect).divider.width());
    // The band center rides the cursor, offset by where it was grabbed; the
    // carousel starts at the band's right edge.
    const center = x - self.hero_drag_grab_dx;
    const carousel_w: f32 = @as(f32, @floatFromInt(rect.right - center)) - band / 2.0;
    self.tab_hero_ratio[tab] = hero_math.clampDraggedRatio(carousel_w / w);
    self.tab_hero_width[tab] = null;
    self.tab_hero_resized[tab] = true;

    const now = std.time.milliTimestamp();
    if (now - self.hero_drag_resize_ms >= HERO_DRAG_RESIZE_MS) {
        self.hero_drag_resize_ms = now;
        self.layoutHero(rect);
        // T1324: `layoutHero` moves the leaves and nothing else. Every piece of
        // per-pane chrome — the sticky banner strip, the dim overlay, the
        // read-only badge, the key-state pill — is a separate layered popup that
        // only `updateDimOverlays` re-glues, and on every OTHER layout path that
        // call rides `layoutSplits`'s trailing `defer`. This path calls
        // `layoutHero` DIRECTLY (to get the 80 ms throttle), so it skipped it:
        // the hero pane narrowed under the drag while its banner kept the
        // pre-drag width and left its old strip pixels behind, which is exactly
        // the "the banner doesn't resize and I get artifacts" the user reported.
        // The final `layoutSplits` in `heroEndDividerDrag` is why it looked
        // correct the moment the button came up.
        self.updateDimOverlays();
    }
    // Repaint the whole content region: the divider/carousel boundary
    // moves every tick even between throttled leaf resizes.
    if (self.hwnd) |h| {
        var inv = rect;
        _ = w32.InvalidateRect(h, &inv, 0);
    }
}

/// End a hero divider drag: release capture and do the final,
/// un-throttled layout at the exact ratio.
pub fn heroEndDividerDrag(self: *Window) void {
    if (!self.hero_divider_drag) return;
    self.hero_divider_drag = false;
    _ = w32.ReleaseCapture();
    log.debug("hero ratio={d:.3}", .{self.tab_hero_ratio[self.active_tab]});
    self.layoutSplits();
    if (self.hwnd) |h| _ = w32.InvalidateRect(h, null, 0);
}

/// 150ms heartbeat while hero mode is active: offer every leaf a thumbnail
/// capture at the current tile size, and let `hero_snap_schedule` decide which
/// ones take it (T1423). While the user is driving the window nothing
/// captures — a terminal's capture is a synchronous GPU readback on its own
/// renderer thread, a viewer's is a full-page paint in the browser process,
/// and either one landing on the hero pane mid-gesture is a dropped frame. The
/// heartbeat keeps ticking through the gesture and declines, so the first
/// quiet tick is the trailing refresh.
pub fn heroSnapTick(self: *Window) void {
    if (self.tab_count == 0 or !self.tab_hero_active[self.active_tab]) {
        if (self.hwnd) |h| if (w32.KillTimer(h, HERO_SNAP_TIMER_ID) != 0) self.releaseIdleSnapshots(self.active_tab);
        return;
    }
    // Minimized or covered: nobody sees the carousel, and the panes are
    // held hidden - don't wake every renderer thread each tick for a
    // snapshot nobody looks at (T53 bar, T2982). The reveal relays out and
    // the next tick catches the tiles up.
    const hidden = self.occluded or if (self.hwnd) |h| w32.IsIconic(h) != 0 else false;
    if (hidden != self.hero_snap_held) {
        self.hero_snap_held = hidden;
        log.debug("hero snap {s} requests={}", .{ if (hidden) "held (window hidden)" else "unheld (window shown)", self.hero_snap_requests });
    }
    if (hidden) return;
    const geo = HeroCarousel.geometry(self) orelse return;
    const now = std.time.milliTimestamp();
    self.heroProbeForeignInput(now);

    if (!self.hero_snap_sched.isQuiet(now)) {
        if (!self.hero_snap_paused) {
            self.hero_snap_paused = true;
            self.hero_snap_declined = 0;
            log.debug("hero snap paused (interaction) requests={}", .{self.hero_snap_requests});
        }
        self.hero_snap_declined +|= 1;
        return;
    }
    if (self.hero_snap_paused) {
        self.hero_snap_paused = false;
        log.debug("hero snap resumed declined={} requests={}", .{
            self.hero_snap_declined,
            self.hero_snap_requests,
        });
    }

    var it = self.tab_trees[self.active_tab].iterator();
    while (it.next()) |entry| {
        // Every leaf kind, terminal and viewer alike (T397); each keeps its
        // own pacing state and asks only when its kind's cadence is due.
        if (entry.view.heroSnapRequest(
            @intCast(@max(geo.layout.thumb_w, 1)),
            @intCast(@max(geo.layout.thumb_h, 1)),
            &self.hero_snap_sched,
            now,
        )) self.hero_snap_requests +%= 1;
    }
}

/// The App message loop saw an interaction-type message (a key, a wheel, a
/// click, a drag) for a window inside this one (T1423).
pub fn heroNoteInteraction(self: *Window) void {
    if (self.tab_count == 0 or !self.tab_hero_active[self.active_tab]) return;
    if (heroSnapUnpaced()) return;
    self.hero_snap_sched.noteInteraction(std.time.milliTimestamp());
}

/// Input this process never receives: a wheel or a keystroke over a hero
/// VIEWER goes to the browser process's windows. See
/// `hero_snap_schedule.foreignInputIsInteraction` for the rule; this is the
/// sampling half. The interaction is dated to when it happened, from the
/// last-input tick, not to when this tick noticed it.
pub fn heroProbeForeignInput(self: *Window, now: i64) void {
    var lii: w32.LASTINPUTINFO = .{};
    if (w32.GetLastInputInfo(&lii) == 0) return;
    var pt: w32.POINT = .{ .x = 0, .y = 0 };
    if (w32.GetCursorPos_(&pt) == 0) return;
    const input_moved = lii.dwTime != self.hero_snap_probe_input;
    const pointer_moved = pt.x != self.hero_snap_probe_pt.x or pt.y != self.hero_snap_probe_pt.y;
    const had_sample = self.hero_snap_probe_input != 0;
    self.hero_snap_probe_input = lii.dwTime;
    self.hero_snap_probe_pt = pt;
    if (!had_sample) return;
    const fg = w32.windowIsActive(self.hwnd);
    if (!hero_snap_schedule.foreignInputIsInteraction(input_moved, fg, pointer_moved)) return;
    if (heroSnapUnpaced()) return;
    // Both ticks are the same 32-bit wrapping clock, so the difference is exact.
    const ago: i64 = @intCast(w32.GetTickCount() -% lii.dwTime);
    self.hero_snap_sched.noteInteraction(now - ago);
}

/// WM_APP_HERO_SNAP: a renderer thread finished a thumbnail capture.
/// wparam carries the leaf HWND; it is validated against the active
/// tab's tree before any Surface pointer is dereferenced (the pane may
/// have closed between post and delivery).
pub fn heroOnSnapReady(self: *Window, leaf_hwnd_int: usize) void {
    // The pane being dragged sent the picture its ghost card asked for
    // (T2703): the card is drawn again, once, with it.
    if (self.rearrange_drag) |*d| if (d.ghost_waiting) if (d.view.hwnd()) |h| if (@intFromPtr(h) == leaf_hwnd_int) {
        d.ghost_waiting = false;
        _ = d.view.heroSnapPublish();
        // At the pointer the drag last saw, not the live cursor: a probe that
        // drives the drag by message moves no real one.
        if (self.drag_ghost) |g| if (g.shown) if (self.drag_pointer) |at| {
            if (self.dragGhostCard(d.view, true)) |card| g.show(card, at);
        };
        return;
    };
    if (self.tab_count == 0) return;
    // A fold waiting for its card's picture (T2457): the next frame of the
    // glide draws the card from it and hides the live pane.
    if (!self.tab_hero_active[self.active_tab]) {
        var git = self.tab_trees[self.active_tab].iterator();
        while (git.next()) |entry| {
            const h = entry.view.hwnd() orelse continue;
            if (@intFromPtr(h) != leaf_hwnd_int) continue;
            if (entry.view.glide_snap == .none) return;
            _ = entry.view.heroSnapPublish();
            const fr = entry.view.glideFrame() orelse return;
            // An opening card (T2458) takes only the frame drawn at the size
            // it asked for - never an older capture that answered late.
            // A viewer's capture is scaled to the size asked, so it says
            // itself whether its page was laid out there (T2635).
            if (entry.view.glide_unfold) if (entry.view.glide_snap_want) |want| {
                if (!entry.view.openingFrameLanded(want.w, want.h)) return;
            };
            // `colors` is the acceptance oracle's (viewer-fold-carried.ps1):
            // a page's frame holds its text over its ground, a capture that
            // came back black holds one colour.
            if (entry.view.glide_snap != .ready) log.info("stack {s} carries its frame hwnd={x} size={d}x{d} kind={s} colors={d}", .{
                if (entry.view.glide_unfold) "unfold" else "fold",
                leaf_hwnd_int,
                fr.w,
                fr.h,
                if (entry.view.surface() != null) "terminal" else "viewer",
                strip_face.sampleColors(fr.pixels, fr.w, fr.h),
            });
            entry.view.glide_snap = .ready;
            return;
        }
        return;
    }
    var it = self.tab_trees[self.active_tab].iterator();
    var index: usize = 0;
    while (it.next()) |entry| : (index += 1) {
        const h = entry.view.hwnd() orelse continue;
        if (@intFromPtr(h) != leaf_hwnd_int) continue;
        if (entry.view.heroSnapPublish()) {
            if (self.hwnd) |wh| {
                if (HeroCarousel.tileRect(self, index)) |r| {
                    var inv: w32.RECT = .{ .left = r.left, .top = r.top, .right = r.right, .bottom = r.bottom };
                    _ = w32.InvalidateRect(wh, &inv, 0);
                }
            }
        }
        return;
    }
}

/// Hero layout (T58 true port): the selected leaf fills the hero region
/// on the left; every OTHER leaf is hidden (SW_HIDE) but kept renderer-
/// visible so it keeps producing frames for its carousel thumbnail. ALL
/// leaves — hidden included — are MoveWindow'd to the hero rect: the
/// thumbnails inherit the hero aspect ratio for free and a selection swap
/// needs no grid reflow (the Mac keeps all strip slots hero-sized for
/// exactly this reason). The carousel column itself has no child HWNDs;
/// it is owner-painted by HeroCarousel.
///
/// Moves LEAVES ONLY. The per-pane layered chrome (banner strip, dim overlay,
/// read-only badge, key-state pill) is re-glued by `updateDimOverlays`, which
/// `layoutSplits` runs on the way out — so a caller that reaches this function
/// directly, bypassing `layoutSplits`, owes that call itself (T1324).
pub fn heroSlot(split: hero_math.Split) w32.RECT {
    return .{ .left = split.hero.left, .top = split.hero.top, .right = split.hero.right, .bottom = split.hero.bottom };
}

/// The cards the desk paints, cuts and lights: the grid's slots, or - in a
/// glass hero tab (T2104; Mac 89848fd59 wraps `HeroPaneView` in the same
/// `PaneCard`) - the one hero pane's. Kept apart from `collectPaneSlots`,
/// whose other callers are drop targets and hit tests that hero mode, having
/// no grid, must keep answering with nothing.
pub fn deskSlots(self: *Window, out: []PaneSlot) usize {
    if (self.tab_count == 0 or !self.tab_hero_active[self.active_tab]) return self.collectPaneSlots(out);
    if (!self.paneGlass() or out.len == 0) return 0;
    out[0] = self.heroPaneSlot() orelse return 0;
    return 1;
}

/// The hero pane and the slot its card takes, or null outside hero mode
/// (T4542). The one slot a hero tab's pane header is laid out, painted and
/// hit in - the slot `layoutHero` places the panes in.
pub fn heroPaneSlot(self: *Window) ?PaneSlot {
    if (self.tab_count == 0 or !self.tab_hero_active[self.active_tab]) return null;
    const tab = self.active_tab;
    if (self.visibleLeafCount(tab) == 0) return null;
    const view = self.leafAt(tab, self.tab_hero_index[tab]) orelse return null;
    return .{ .view = view, .rect = heroSlot(HeroCarousel.splitRects(self, self.heroRect())) };
}

/// Where a hero tab's panes go inside `slot` (T2104): one rim inside it with
/// glass panes, the same box a grid card's child gets; the slot itself
/// otherwise. Its top carries the hero pane's header (T4542).
pub fn heroLeafBox(self: *const Window, slot: w32.RECT) w32.RECT {
    return if (self.paneGlass()) self.cardInner(slot) else slot;
}

pub fn layoutHero(self: *Window, rect: w32.RECT) void {
    // A re-layout mid-animation (window resize, tab ops) invalidates the
    // animation's captured geometry — finish instantly and lay out the
    // settled state.
    self.heroCancelAnims();
    const tab = self.active_tab;
    const n = self.visibleLeafCount(tab);
    if (self.tab_hero_index[tab] >= n) self.tab_hero_index[tab] = @intCast(n - 1);
    const hero_index: usize = self.tab_hero_index[tab];

    const split = HeroCarousel.splitRects(self, rect);
    // With glass panes the hero is a card (T2104): every leaf goes one rim
    // inside it, the same box a grid pane's child gets, so the rim and the
    // rounded corners the desk paints show round it.
    const box = self.heroLeafBox(heroSlot(split));
    // The hero pane's header (T4542, Mac `HeroPaneHeader`) sits over the
    // box, and EVERY leaf is placed under it: laid out with the panes from
    // the first pass, so entering, leaving and stepping each resize a
    // terminal once (Mac `eachTransitionResizesTheTerminalOnce`).
    const header = self.rearrangeHeaderInset(heroSlot(split));
    const hero: w32.RECT = .{ .left = box.left, .top = box.top + header, .right = box.right, .bottom = @max(box.bottom, box.top + header + 1) };
    const hero_w = @max(hero.right - hero.left, 1);
    const hero_h = @max(hero.bottom - hero.top, 1);

    // One batch for every leaf: the hero swap moves ALL of them to the hero
    // rect and flips which one is shown, and doing that a window at a time
    // shows background between the hide and the show (T1031).
    var hdwp = beginPaneBatch(self.leafCount(tab));
    // Screen order (T560), so `leaf_i` means the same thing here as it does
    // in the carousel strip and in `leafAt`.
    var it = self.tab_trees[tab].leafIterator();
    var leaf_i: usize = 0;
    while (it.next()) |entry| {
        if (pane_stash.isHidden(entry.view)) {
            // Stashed (T1827): no tile, never shown, but kept at the size
            // it would take on screen so its program never re-renders at a
            // placeholder size (main c6826b79a). Nothing reads its frame
            // (no tile, no hero slot), so it gives back its targets (T3104).
            // A tab behind another (T4303) is the same, minus the release:
            // hero mode shows one tile per place, and the tab stays mounted
            // so a switch to it shows a frame at once.
            if (pane_tabs.isInactive(entry.view)) entry.view.setVisible(false) else entry.view.hideReleasing();
            if (entry.view.hwnd()) |h| {
                const off = entry.view.bannerWindowOffset(entry.view.bannerLayoutInset(@intCast(hero_w), hero_h));
                placePane(&hdwp, h, hero.left, hero.top + off, @intCast(hero_w), @intCast(@max(hero_h - off, 1)), false);
            }
            continue;
        }
        defer leaf_i += 1;
        // Renderer stays awake even for hidden leaves (thumbnail source).
        entry.view.setVisible(true);
        if (entry.view.hwnd()) |h| {
            // Banner strip band above the hero-sized terminal (T101);
            // hidden leaves get the same inset so their thumbnail aspect
            // matches what selection will show.
            const off = entry.view.bannerWindowOffset(entry.view.bannerLayoutInset(@intCast(hero_w), hero_h));
            placePane(
                &hdwp,
                h,
                hero.left,
                hero.top + off,
                @intCast(hero_w),
                @intCast(@max(hero_h - off, 1)),
                leaf_i == hero_index,
            );
        }
    }
    endPaneBatch(hdwp);

    if (self.hwnd) |h| {
        // Repaint the owner-painted divider + carousel column.
        var inv: w32.RECT = .{
            .left = split.divider.left,
            .top = rect.top,
            .right = rect.right,
            .bottom = rect.bottom,
        };
        _ = w32.InvalidateRect(h, &inv, 0);
        // And the hero's header band (T4542): a step puts another pane's
        // title, tabs and buttons in it without moving it.
        if (header > 0) {
            var band: w32.RECT = .{ .left = box.left, .top = box.top, .right = box.right, .bottom = box.top + header };
            _ = w32.InvalidateRect(h, &band, 0);
        }
        // Thumbnail refresh heartbeat while hero is active (Mac: 0.15s).
        _ = w32.SetTimer(h, HERO_SNAP_TIMER_ID, HERO_SNAP_INTERVAL_MS, null);
    }
}

test "T3474: the hero slot is the split's hero rect, and the hero ease runs 0 to 1" {
    // `layoutHero` places the hero pane in `heroSlot(split)`, and the desk
    // cuts and lights the same card, so each edge must land on its own edge.
    const r = heroSlot(.{
        .hero = .{ .left = 3, .top = 5, .right = 70, .bottom = 90 },
        .divider = .{ .left = 70, .top = 5, .right = 74, .bottom = 90 },
        .carousel = .{ .left = 74, .top = 5, .right = 120, .bottom = 90 },
    });
    try std.testing.expectEqual(@as(i32, 3), r.left);
    try std.testing.expectEqual(@as(i32, 5), r.top);
    try std.testing.expectEqual(@as(i32, 70), r.right);
    try std.testing.expectEqual(@as(i32, 90), r.bottom);
    // The compositor slide (`declareHeroSlide`) and the painted one share
    // this curve: it starts at rest, ends at rest, and is symmetric.
    try std.testing.expectApproxEqAbs(@as(f64, 0), heroEase(0), 1e-6);
    try std.testing.expectApproxEqAbs(@as(f64, 1), heroEase(1), 1e-6);
    try std.testing.expectApproxEqAbs(@as(f64, 0.5), heroEase(0.5), 1e-6);
}
