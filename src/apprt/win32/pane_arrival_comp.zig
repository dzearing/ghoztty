//! The compositor half of a new pane's two-beat arrival (T4580; Mac
//! 9bc4487641 `PaneStageView.arrivalOpacity`). `pane_arrival.zig` decides
//! which panes are arriving and when the room is made; this file holds each
//! arriving terminal's visual in the window's tree at opacity 0 while its
//! neighbours glide aside, then hands DWM the 0.32s ease-out to 1 - declared
//! in one commit, so no step of the fade waits on the window thread.
//!
//! The opacity rides an effect group on the pane's own visual
//! (`Surface.tree_visual`). An arriving pane whose visual is not adopted yet
//! is held from the moment it is (`adopted`). With no glide to make room - it
//! ended, the tab changed, Animation effects are off - a waiting pane is
//! simply there (`land`). A pane with no tree visual (a viewer, the child
//! window path) appears where it lands, as before.
const std = @import("std");
const arrival = @import("pane_arrival.zig");
const comp_overlay = @import("../../renderer/comp_overlay.zig");
const chrome_comp = @import("chrome_comp.zig");
const pane_stack_grid = @import("pane_stack_grid.zig");
const pane_stack_slide = @import("pane_stack_slide.zig");
const Window = @import("Window.zig");
const Surface = @import("Surface.zig");
const w32 = @import("win32.zig");

const log = std.log.scoped(.pane_arrival);
const Obj = comp_overlay.Obj;
const slot = comp_overlay.slot;
const Id = pane_stack_grid.Id;
const HRESULT = i32;

// IDCompositionDevice CreateEffectGroup 23, CreateAnimation 25;
// IDCompositionVisual SetEffect 10; IDCompositionEffectGroup SetOpacity
// (animation) 3 / (float) 4; IDCompositionAnimation AddCubic 5, End 8 - the
// slots chrome_comp's glow fade uses.
const slot_device_create_effect_group = 23;
const slot_device_create_animation = 25;
const slot_visual_set_effect = 10;
const slot_effect_set_opacity_anim = 3;
const slot_effect_set_opacity_float = 4;
const slot_anim_add_cubic = 5;
const slot_anim_end = 8;

const max = arrival.max_arrivals;

/// Whether splits arrive in two beats at all (T4580): off until the
/// harnesses that time a split's layout have been taught to wait for the
/// glide (T4593). `GHOZTTY_PANE_ARRIVAL=1` turns it on.
pub fn enabled() bool {
    const S = struct {
        var cached: ?bool = null;
    };
    if (S.cached) |c| return c;
    const on = if (std.process.getEnvVarOwned(std.heap.page_allocator, "GHOZTTY_PANE_ARRIVAL")) |v| blk: {
        defer std.heap.page_allocator.free(v);
        break :blk std.mem.eql(u8, v, "1");
    } else |_| false;
    S.cached = on;
    return on;
}

/// What a window keeps of its arriving panes: the pure `Set`, and beside
/// each entry the visual it holds (its own reference) and the effect on it.
pub const Arrivals = struct {
    set: arrival.Set = .{},
    vis: [max]?Obj = @splat(null),
    effect: [max]?Obj = @splat(null),
    /// When the last arrival was planned, for the log's room-made delay.
    noted_ms: f64 = 0,

    /// Drop entry `i`'s references; `detach` first takes the effect off the
    /// visual, which leaves the pane at full strength.
    fn release(self: *Arrivals, i: usize, detach: bool) void {
        if (self.vis[i]) |v| {
            if (detach) _ = slot(*const fn (Obj, ?Obj) callconv(.winapi) HRESULT, v, slot_visual_set_effect)(v, null);
            comRelease(v);
        }
        if (self.effect[i]) |e| comRelease(e);
        self.vis[i] = null;
        self.effect[i] = null;
    }

    /// Keep the entries `keep` says to, in order; the rest are released.
    fn compact(self: *Arrivals, keep: *const fn (*Arrivals, usize, f64) bool, now_ms: f64) void {
        var w: usize = 0;
        for (0..self.set.len) |i| {
            if (!keep(self, i, now_ms)) {
                self.release(i, true);
                continue;
            }
            self.set.ids[w] = self.set.ids[i];
            self.set.began[w] = self.set.began[i];
            self.vis[w] = self.vis[i];
            self.effect[w] = self.effect[i];
            w += 1;
        }
        for (w..self.set.len) |i| {
            self.vis[i] = null;
            self.effect[i] = null;
        }
        self.set.len = w;
    }

    fn fadeNotOver(self: *Arrivals, i: usize, now_ms: f64) bool {
        const b = self.set.began[i] orelse return true;
        return now_ms - b < arrival.fade_ms;
    }

    fn fading(self: *Arrivals, i: usize, _: f64) bool {
        return self.set.began[i] != null;
    }

    /// Window teardown: every reference goes, nothing is committed.
    pub fn deinit(self: *Arrivals) void {
        for (0..self.set.len) |i| self.release(i, false);
        self.set.clear();
    }
};

fn comRelease(obj: Obj) void {
    _ = slot(*const fn (Obj) callconv(.winapi) u32, obj, 2)(obj);
}

fn comAddRef(obj: Obj) void {
    _ = slot(*const fn (Obj) callconv(.winapi) u32, obj, 1)(obj);
}

fn nowMs() f64 {
    return @floatFromInt(std.time.milliTimestamp());
}

fn hostOf(win: *Window) ?*chrome_comp.Host {
    return if (win.chrome_host) |*h| h else null;
}

/// The arriving terminal `id`'s visual, if it has one yet.
fn visualOf(id: Id) ?Obj {
    const view: *@import("PaneView.zig") = @ptrFromInt(id);
    const sf = view.surface() orelse return null;
    return sf.tree_visual;
}

/// Put a fresh effect group at opacity 0 on entry `i`'s visual `vis`.
fn hold(a: *Arrivals, h: *chrome_comp.Host, i: usize, vis: Obj) !void {
    var made: ?Obj = null;
    if (slot(*const fn (Obj, *?Obj) callconv(.winapi) HRESULT, h.dcomp, slot_device_create_effect_group)(h.dcomp, &made) < 0) return error.ComFailed;
    const e = made orelse return error.ComFailed;
    errdefer comRelease(e);
    if (slot(*const fn (Obj, f32) callconv(.winapi) HRESULT, e, slot_effect_set_opacity_float)(e, 0) < 0) return error.ComFailed;
    if (slot(*const fn (Obj, ?Obj) callconv(.winapi) HRESULT, vis, slot_visual_set_effect)(vis, e) < 0) return error.ComFailed;
    comAddRef(vis);
    a.vis[i] = vis;
    a.effect[i] = e;
}

/// Hand DWM entry `i`'s fade: 0 to 1 along Mac's ease-out over `fade_ms`.
fn fade(a: *Arrivals, h: *chrome_comp.Host, i: usize) !void {
    const e = a.effect[i] orelse return;
    var segs: [comp_overlay.ease_segments]comp_overlay.Cubic = undefined;
    const dur_s = arrival.fade_ms / 1000;
    comp_overlay.fitCurve(arrival.easeOut, dur_s, &segs);
    var made: ?Obj = null;
    if (slot(*const fn (Obj, *?Obj) callconv(.winapi) HRESULT, h.dcomp, slot_device_create_animation)(h.dcomp, &made) < 0) return error.ComFailed;
    const anim = made orelse return error.ComFailed;
    // The effect keeps its own snapshot of the function once it is set.
    defer comRelease(anim);
    const add = slot(*const fn (Obj, f64, f32, f32, f32, f32) callconv(.winapi) HRESULT, anim, slot_anim_add_cubic);
    for (segs) |c| if (add(anim, c.begin_s, @floatCast(c.c0), @floatCast(c.c1), @floatCast(c.c2), @floatCast(c.c3)) < 0) return error.ComFailed;
    if (slot(*const fn (Obj, f64, f32) callconv(.winapi) HRESULT, anim, slot_anim_end)(anim, dur_s, 1) < 0) return error.ComFailed;
    if (slot(*const fn (Obj, Obj) callconv(.winapi) HRESULT, e, slot_effect_set_opacity_anim)(e, anim) < 0) return error.ComFailed;
    // The curve DWM was handed, read back at a quarter, a half and the end:
    // the off-desktop harness cannot sample the composed pixels, so this is
    // how pane-arrival-fade.ps1 sees the ease-out it runs (T4581).
    log.info("pane arrival fade curve: dur_ms={d:.0} q1={d:.3} mid={d:.3} end={d:.3}", .{
        arrival.fade_ms,
        comp_overlay.curveAt(&segs, dur_s * 0.25),
        comp_overlay.curveAt(&segs, dur_s * 0.5),
        comp_overlay.curveAt(&segs, dur_s),
    });
}

/// pane-arrival-fade.ps1's negative control (T4581): no pane is held unseen
/// while the room is made - the answer before T4580. Debug builds only.
fn holdSkipped() bool {
    if (comptime @import("builtin").mode != .Debug) return false;
    return std.process.hasEnvVarConstant("GHOZTTY_TEST_NO_ARRIVAL_HOLD");
}

/// A glide was planned that makes room for `ids` (beat 1): each waits at
/// opacity 0 where it already is. Committed with the glide's first pass.
pub fn note(win: *Window, ids: []const Id) void {
    if (ids.len == 0) return;
    const a = &win.stack_arrivals;
    a.compact(Arrivals.fadeNotOver, nowMs());
    a.set.note(ids);
    a.noted_ms = nowMs();
    const h = hostOf(win) orelse return;
    var held: usize = 0;
    if (holdSkipped()) {
        log.info("pane arrival waits for room: arriving={d} held=0 (test: hold skipped)", .{ids.len});
        return;
    }
    for (ids) |id| {
        const i = a.set.find(id) orelse continue;
        if (a.vis[i] != null or a.set.began[i] != null) continue;
        const vis = visualOf(id) orelse continue;
        hold(a, h, i, vis) catch |err| {
            log.warn("pane arrival hold failed ({}); the pane shows at once", .{err});
            continue;
        };
        held += 1;
    }
    if (held > 0) h.commit() catch {};
    log.info("pane arrival waits for room: arriving={d} held={d}", .{ ids.len, held });
}

/// Window thread, from `Surface.syncTreeVisual`: `sf` just adopted its
/// visual. An arriving pane is held at 0 if it is still waiting, or fades
/// from now if the room was made before it had a visual. Before the place
/// that follows commits it, so it is never drawn at full strength first.
pub fn adopted(win: *Window, sf: *Surface) void {
    const a = &win.stack_arrivals;
    if (a.set.len == 0) return;
    const vis = sf.tree_visual orelse return;
    const h = hostOf(win) orelse return;
    var it = win.tab_trees[win.active_tab].iterator();
    const id: Id = while (it.next()) |entry| {
        if (entry.view.surface() == sf) break pane_stack_grid.viewId(entry.view);
    } else return;
    const i = a.set.find(id) orelse return;
    if (holdSkipped()) return;
    if (a.vis[i] != null) a.release(i, false);
    hold(a, h, i, vis) catch return;
    if (a.set.began[i] != null) {
        a.set.began[i] = nowMs();
        fade(a, h, i) catch {};
        armSweep(win);
    }
    log.info("pane arrival visual adopted: fading={}", .{a.set.began[i] != null});
}

/// One glide tick (beat 2's trigger): once every other card is within
/// `landed_dip` of its place, the waiting panes fade in where they are.
pub fn tick(win: *Window, s: *const pane_stack_slide.Slide) void {
    const a = &win.stack_arrivals;
    if (a.set.len == 0) return;
    var buf: [max]Id = undefined;
    const waiting = a.set.waiting(&buf);
    if (waiting.len == 0) return;
    if (!arrival.roomMade(s, waiting, arrival.landedPx(win.scale))) return;
    const t = nowMs();
    const started = a.set.start(t);
    const h = hostOf(win) orelse return;
    var fades: usize = 0;
    for (waiting) |id| {
        const i = a.set.find(id) orelse continue;
        if (a.effect[i] == null) continue;
        fade(a, h, i) catch |err| {
            log.warn("pane arrival fade failed ({}); the pane shows at once", .{err});
            a.release(i, true);
            continue;
        };
        fades += 1;
    }
    h.commit() catch {};
    if (fades > 0) armSweep(win);
    log.info("pane arrival room made: fades begin started={d} declared={d} after_ms={d:.0}", .{ started, fades, t - a.noted_ms });
}

/// No glide makes room any more (it landed, the tab changed, it was cut
/// short): a pane still waiting is simply there; a fade under way runs on.
pub fn land(win: *Window) void {
    const a = &win.stack_arrivals;
    if (a.set.len == 0) return;
    const before = a.set.len;
    a.compact(Arrivals.fading, nowMs());
    if (a.set.len != before) {
        if (hostOf(win)) |h| h.commit() catch {};
        log.info("pane arrival shown at landing without a fade: count={d}", .{before - a.set.len});
    }
}

/// Once every fade under way has run its course, take its effect off the
/// pane: an opacity effect left on a visual at 1 is still an effect, and
/// keeps the compositor composing the pane through it for nothing.
fn armSweep(win: *Window) void {
    const hwnd = win.hwnd orelse return;
    _ = w32.SetTimer(hwnd, Window.ARRIVAL_FADE_TIMER_ID, @intFromFloat(arrival.fade_ms + 40), null);
}

/// `ARRIVAL_FADE_TIMER_ID`: drop the fades that are over, and come back for
/// any still running.
pub fn fadeOver(win: *Window) void {
    const hwnd = win.hwnd orelse return;
    _ = w32.KillTimer(hwnd, Window.ARRIVAL_FADE_TIMER_ID);
    const a = &win.stack_arrivals;
    const before = a.set.len;
    a.compact(Arrivals.fadeNotOver, nowMs());
    if (a.set.len != before) if (hostOf(win)) |h| h.commit() catch {};
    for (a.set.began[0..a.set.len]) |b| if (b != null) return armSweep(win);
}