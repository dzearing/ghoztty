//! The pane layer's cross-fade on a single-window workspace switch (T4622).
//!
//! Before this a switch was a hard cut: the leaving workspace's pane pictures
//! came out of the window's pane layer and the adopter's went in, in one held
//! commit (T4607). The user's bar is "rendered invisibly and quickly cross
//! faded", so the leaving layer now stays up OVER the adopter's and fades out.
//!
//! The pane target's root is a container of our own (`Fade.top`) instead of
//! `pane_root` itself. `pane_root` hangs in it at the back. On a surrender the
//! leaving `pane_root` is detached into `Fade.leaving` - still in the tree,
//! over the adopter's root, at full opacity - before the panes park, so the
//! park takes each pane's reference but leaves its visual where it hangs. A
//! pane visual's content is its swap chain's last Present, which a flip
//! chain keeps across the hidden shrink (`gl_comp_present.shrinkSwap`), so the
//! leaving pictures stay whole. Once the adopter's held commit has put its
//! own layer up underneath, `fadeOut` declares a DWM-run opacity animation
//! over `duration_ms` (50 ms since T4634; easeInOut) and a
//! timer on the window drops the leaving layer when it is over. A switch
//! inside a fade ends the running one first, so there is never more than one
//! leaving layer.
const std = @import("std");
const w32 = @import("win32.zig");
const chrome_comp = @import("chrome_comp.zig");
const comp_overlay = @import("../../renderer/comp_overlay.zig");
const desk_fade = @import("desk_fade.zig");
const bell_math = @import("bell_math.zig");

const log = std.log.scoped(.pane_layer_fade);
const HRESULT = std.os.windows.HRESULT;
const Obj = chrome_comp.Obj;
const Host = chrome_comp.Host;
const slot = chrome_comp.slot;
const check = chrome_comp.check;

/// `WM_TIMER` id on the shared window: the leaving layer's fade is over.
pub const timer_id: usize = 0x504C; // 'PL'

pub const Fade = struct {
    /// The pane target's root: `pane_root` at the back, `leaving` over it.
    top: ?Obj = null,
    /// The leaving workspace's pane layer, fading out over the adopter's.
    leaving: ?Obj = null,
    /// `leaving`'s opacity.
    effect: ?Obj = null,
    /// Cross-fades declared on this host, for the log and the harness.
    fades: u32 = 0,
    /// Runs as the leaving layer drops: the viewer pages held in it park
    /// (T4624, `viewer_fade_park.drain`). Set by the first page held.
    after_end: ?*const fn (w32.HWND) void = null,
};

/// Whether a switch cross-fades its panes: always, but for the OS's
/// "Animation effects" being off, when every in-window motion is instant.
/// Unlike the shade (`desk_fade.owed`), the flat style fades too: it has
/// panes to swap even with no desk, and the cut is what the user reported.
pub fn owed(animations: bool) bool {
    return animations and !cutRequested();
}

var cut_state: ?bool = null;

/// `GHOZTTY_TEST_PANE_CUT=1` (a seam build): switches cut again, as before
/// T4622 - the harness's negative control, and an A/B for frame timing.
fn cutRequested() bool {
    if (cut_state == null) cut_state = chrome_comp.debugKnob("GHOZTTY_TEST_PANE_CUT");
    return cut_state.?;
}

/// The fade's length (T4634): 50 ms, the user's ceiling ("keep the cross
/// fade to something fast like 50ms"). It was the shade's 350 ms, which held
/// the LEAVING panes over the new workspace for a third of a second and read
/// as lag. The Mac fades only the desk shade under the content
/// (`PaneDeskEntrance`); the shade keeps its own 350 ms (`desk_fade`), and the
/// panes only blend across about three frames, run by DWM, blocking nothing.
pub const duration_ms: u32 = 50;

pub fn durationS() f64 {
    return @as(f64, @floatFromInt(duration_ms)) / 1000.0;
}

/// Hang a fresh `pane_root` in the pane target, under any leaving layer.
/// The first call makes `top` and sets it as the target's root.
pub fn attachRoot(h: *Host, root: Obj) chrome_comp.Error!void {
    const target = h.pane_target orelse return error.Unavailable;
    const f = &h.pane_fade;
    if (f.top == null) {
        const top = try h.newVisual();
        errdefer chrome_comp.release(top);
        try check(slot(*const fn (Obj, ?Obj) callconv(.winapi) HRESULT, target, chrome_comp.slot_dcomp_target_set_root)(target, top));
        f.top = top;
    }
    try check(slot(*const fn (Obj, Obj, i32, ?Obj) callconv(.winapi) HRESULT, f.top.?, chrome_comp.slot_dcomp_visual_add_visual)(f.top.?, root, chrome_comp.at_back, null));
}

/// The surrendering workspace's half (call under its hold, before its panes
/// park): its pane layer becomes the leaving layer, still up at full opacity,
/// and the host has no `pane_root` until the adopter's first pane makes one.
/// Without the animation the layer goes as it always did.
pub fn detachLeaving(h: *Host, animations: bool) void {
    const root = h.pane_root orelse {
        // Nothing of the leaving workspace is in the window's tree: its panes
        // present on their own child windows (born parked, T4627).
        if (animations) log.info("workspace pane cross-fade skipped why=no-tree", .{});
        return;
    };
    end(h, "superseded");
    const f = &h.pane_fade;
    // Everything below `pane_root` that the host keeps a reference to goes
    // with it: those visuals hang in the leaving layer now.
    if (h.face_root) |r| chrome_comp.release(r);
    h.face_root = null;
    Host.releaseGlow(&h.gutter_vis);
    h.pane_root = null;
    if (!owed(animations) or f.top == null) {
        removeFromTop(h, root);
        chrome_comp.release(root);
        return;
    }
    const effect = makeOpaque(h, root) catch {
        log.warn("pane layer fade: the leaving layer's opacity could not be set; it goes at once", .{});
        removeFromTop(h, root);
        chrome_comp.release(root);
        return;
    };
    f.leaving = root;
    f.effect = effect;
}

/// The adopter's half, after its held commit put its own layer up under the
/// leaving one: fade the leaving layer out, and arm the timer that drops it.
pub fn fadeOut(h: *Host) void {
    const f = &h.pane_fade;
    const effect = f.effect orelse return;
    declare(h, effect) catch {
        log.warn("pane layer fade: the animation could not be declared; the leaving layer goes at once", .{});
        end(h, "failed");
        return;
    };
    f.fades +%= 1;
    const ms: u32 = duration_ms + 34;
    _ = w32.SetTimer(h.hwnd, timer_id, ms, null);
    log.info("workspace pane cross-fade started duration_ms={d} fades={d}", .{ duration_ms, f.fades });
}

/// Drop the leaving layer (the fade is over, a new switch supersedes it, or
/// the host is going). Commits, which a hold defers.
pub fn end(h: *Host, why: []const u8) void {
    const f = &h.pane_fade;
    _ = w32.KillTimer(h.hwnd, timer_id);
    const leaving = f.leaving orelse return;
    removeFromTop(h, leaving);
    if (f.effect) |e| chrome_comp.release(e);
    chrome_comp.release(leaving);
    f.leaving = null;
    f.effect = null;
    // The viewer pages held in it let go in the same commit (T4624).
    if (f.after_end) |cb| cb(h.hwnd);
    h.commit() catch {};
    log.info("workspace pane cross-fade ended why={s}", .{why});
}

/// Whether a leaving layer is up (the harness's and the log's question).
pub fn active(h: *const Host) bool {
    return h.pane_fade.leaving != null;
}

/// Take the target's root off, so the window falls back to its own pixels in
/// the same commit (the host's teardown).
pub fn detachTarget(h: *Host) void {
    const pt = h.pane_target orelse return;
    _ = slot(*const fn (Obj, ?Obj) callconv(.winapi) HRESULT, pt, chrome_comp.slot_dcomp_target_set_root)(pt, null);
    _ = slot(*const fn (Obj) callconv(.winapi) HRESULT, h.dcomp, chrome_comp.slot_dcomp_device_commit)(h.dcomp);
}

/// Release every reference this module and `pane_root` hold (teardown).
pub fn deinit(h: *Host) void {
    _ = w32.KillTimer(h.hwnd, timer_id);
    const f = &h.pane_fade;
    if (f.leaving != null) if (f.after_end) |cb| cb(h.hwnd);
    if (f.effect) |e| chrome_comp.release(e);
    if (f.leaving) |l| chrome_comp.release(l);
    if (h.pane_root) |r| chrome_comp.release(r);
    if (f.top) |t| chrome_comp.release(t);
    h.pane_root = null;
    f.* = .{};
}

fn removeFromTop(h: *Host, vis: Obj) void {
    const top = h.pane_fade.top orelse return;
    _ = slot(*const fn (Obj, Obj) callconv(.winapi) HRESULT, top, chrome_comp.slot_dcomp_visual_remove_visual)(top, vis);
}

/// Give `vis` an effect group at opacity 1 (no change on screen) and move it
/// to the front of `top`, over the root the adopter will make.
fn makeOpaque(h: *Host, vis: Obj) chrome_comp.Error!Obj {
    var e: ?Obj = null;
    try check(slot(*const fn (Obj, *?Obj) callconv(.winapi) HRESULT, h.dcomp, chrome_comp.slot_dcomp_device_create_effect_group)(h.dcomp, &e));
    const effect = e orelse return error.ComFailed;
    errdefer chrome_comp.release(effect);
    try check(slot(*const fn (Obj, f32) callconv(.winapi) HRESULT, effect, chrome_comp.slot_dcomp_effect_set_opacity_float)(effect, 1));
    try check(slot(*const fn (Obj, ?Obj) callconv(.winapi) HRESULT, vis, chrome_comp.slot_dcomp_visual_set_effect)(vis, effect));
    return effect;
}

/// The 1 -> 0 opacity animation on `effect`, run by DWM from the commit.
fn declare(h: *Host, effect: Obj) chrome_comp.Error!void {
    var segs: [comp_overlay.ease_segments]comp_overlay.Cubic = undefined;
    const span = durationS();
    comp_overlay.fitCurve(leftOf, span, &segs);
    var made: ?Obj = null;
    try check(slot(*const fn (Obj, *?Obj) callconv(.winapi) HRESULT, h.dcomp, chrome_comp.slot_dcomp_device_create_animation)(h.dcomp, &made));
    const anim = made orelse return error.ComFailed;
    defer chrome_comp.release(anim);
    const add = slot(*const fn (Obj, f64, f32, f32, f32, f32) callconv(.winapi) HRESULT, anim, chrome_comp.slot_dcomp_anim_add_cubic);
    for (segs) |c| try check(add(anim, c.begin_s, @floatCast(c.c0), @floatCast(c.c1), @floatCast(c.c2), @floatCast(c.c3)));
    try check(slot(*const fn (Obj, f64, f32) callconv(.winapi) HRESULT, anim, chrome_comp.slot_dcomp_anim_end)(anim, span, 0));
    try check(slot(*const fn (Obj, Obj) callconv(.winapi) HRESULT, effect, chrome_comp.slot_dcomp_effect_set_opacity_anim)(effect, anim));
    try h.commit();
}

/// How much of the leaving layer shows at time fraction `t`: the shade's
/// curve (`desk_fade.keep`), 1 at the start, 0 at the end.
fn leftOf(t: f64) f64 {
    return 1.0 - bell_math.easeInOut(t);
}

test "T4634: the pane cross-fade is 50 ms at most, from whole to gone, far shorter than the shade" {
    try std.testing.expect(owed(true));
    try std.testing.expect(!owed(false));
    try std.testing.expect(duration_ms <= 50);
    try std.testing.expectApproxEqAbs(@as(f64, 0.05), durationS(), 1e-9);
    try std.testing.expect(duration_ms < desk_fade.duration_ms);
    try std.testing.expectApproxEqAbs(@as(f64, 1), leftOf(0), 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 0), leftOf(1), 1e-9);
    // The shade's curve (easeInOut), only shorter.
    const mid = desk_fade.keep(@divTrunc(desk_fade.duration_ms, 2)).?;
    try std.testing.expectApproxEqAbs(@as(f64, @floatFromInt(mid)) / 255.0, leftOf(0.5), 1.0 / 255.0);
}

test "T4622: the fitted fade starts whole, ends gone and never rises" {
    var segs: [comp_overlay.ease_segments]comp_overlay.Cubic = undefined;
    comp_overlay.fitCurve(leftOf, durationS(), &segs);
    try std.testing.expectApproxEqAbs(@as(f64, 1), segs[0].c0, 1e-9);
    var prev: f64 = 2;
    var i: usize = 0;
    while (i <= 35) : (i += 1) {
        const v = comp_overlay.curveAt(&segs, durationS() * @as(f64, @floatFromInt(i)) / 35.0);
        try std.testing.expect(v <= prev + 1e-6);
        prev = v;
    }
    try std.testing.expect(prev < 0.01);
}
