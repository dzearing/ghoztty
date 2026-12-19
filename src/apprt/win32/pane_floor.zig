//! A terminal pane's floor (T4436): on a window with no redirection surface,
//! the pane's child window shows the window's background colour wherever its
//! picture does not cover it, instead of black.
//!
//! A terminal on the window's composition tree (T2553) is two things: its
//! picture, a visual in the window's pane layer that the layout pass and the
//! divider drag's composition thread place, and its child window, which is
//! there for input and is moved by `EndDeferWindowPos`. The two do not reach
//! the screen in the same compose. The drag thread moves a shrinking pane's
//! visual a step ahead of its window, and a growing pane's window lands a
//! compose before the commit that widens its visual. Either way a strip of
//! bare child window shows for a frame.
//!
//! With a redirection surface that strip was the child's share of it, which
//! the window's backstop (`backstopUnderDesk`) and the pane's own uncovered
//! strip fill (`Surface.fillUncoveredStrips`) kept in the background colour.
//! Without one there is nowhere for GDI to paint, and a plain child composes
//! black: the night film of 2026-12-19 caught ~9 px black strips down the
//! moving edge of the 4- and 9-pane grids on every divider drag.
//!
//! So each tree pane's child window gets a composition target of its own,
//! TOPMOST (over the child's own pixels), whose root is the window
//! backstop's one pixel stretched past any size. DWM composes a window's
//! targets with the window, so the floor moves and resizes with the child in
//! the same compose, whichever of window and visual is ahead. It lies under
//! the window's pane layer, so wherever the pane's picture is, the picture
//! shows; only the uncovered strip shows the floor.
//!
//! Made when a pane joins a window's tree on a window with a backstop (no
//! redirection surface), dropped when it leaves, and rooted only while a
//! divider drag is live (`show`): that is where the strip is black. A
//! window-edge drag's child windows keep their old card regions until the
//! drag ends (T2593), so the desk already shows where they run ahead of their
//! pictures. A redirected window has no
//! backstop and makes none. `GHOZTTY_PANE_FLOOR=0` turns it off, so a night
//! film can score the drag both ways on one build.
//!
//! Vtable slots are from the 10.0.26100 SDK headers (dcomp.h), the same
//! numbers `chrome_comp.zig` uses.
const std = @import("std");
const chrome_comp = @import("chrome_comp.zig");

const log = std.log.scoped(.pane_floor);

const HRESULT = std.os.windows.HRESULT;
const HWND = std.os.windows.HWND;
const Obj = chrome_comp.Obj;

const slot_dcomp_device_commit = 3;
const slot_dcomp_device_create_target = 6;
const slot_dcomp_device_create_visual = 7;
const slot_dcomp_target_set_root = 3;
const slot_dcomp_visual_set_transform_matrix = 8;
const slot_dcomp_visual_set_interpolation = 11;
const slot_dcomp_visual_set_border_mode = 12;
const slot_dcomp_visual_set_content = 15;

const DCOMPOSITION_BITMAP_INTERPOLATION_MODE_NEAREST_NEIGHBOR: u32 = 0;
const DCOMPOSITION_BORDER_MODE_HARD: u32 = 1;
const D2D_MATRIX_3X2_F = extern struct { m11: f32, m12: f32, m21: f32, m22: f32, dx: f32, dy: f32 };

/// How far the floor's one pixel is stretched: past any pane, as the
/// window backstop's is.
pub const scale: f32 = 32768;

pub const Error = error{ Unavailable, ComFailed };

/// A pane's floor: the target on its child window and the visual it roots.
/// Each holds one reference, released by `drop`.
pub const Floor = struct {
    target: Obj,
    visual: Obj,
};

var knob_state: ?bool = null;

/// Whether the floor is wanted: on unless `GHOZTTY_PANE_FLOOR` is an explicit
/// off ("0", "false", "off"). Read once.
pub fn enabled() bool {
    if (knob_state) |v| return v;
    const v = wantedWith(std.process.getEnvVarOwned(std.heap.page_allocator, "GHOZTTY_PANE_FLOOR") catch null);
    knob_state = v;
    return v;
}

/// The knob's rule, pure: anything but an explicit off keeps the floor.
pub fn wantedWith(value: ?[]const u8) bool {
    return !chrome_comp.knobOff(value);
}

/// Whether a pane joining `host`'s tree gets a floor: the knob is on and the
/// window has a backstop, which only a window with no redirection surface
/// has. A redirected window keeps painting the strip through GDI.
pub fn wanted(host: *const chrome_comp.Host, knob_on: bool) bool {
    return knob_on and host.backstop_surface != null;
}

fn slot(comptime F: type, obj: Obj, index: usize) F {
    const vtbl: *const [*]const *const anyopaque = @ptrCast(@alignCast(obj));
    return @ptrCast(vtbl.*[index]);
}

var last_hr: HRESULT = 0;
var stage: []const u8 = "";

fn check(hr: HRESULT) Error!void {
    if (hr < 0) {
        last_hr = hr;
        return error.ComFailed;
    }
}

fn release(obj: Obj) void {
    _ = slot(*const fn (Obj) callconv(.winapi) u32, obj, 2)(obj);
}

/// Commit on `host`'s device, or leave it to the batch or hold open there
/// (`Host.holdCommits`), whose own commit then carries it.
fn commitOn(host: *chrome_comp.Host) void {
    const open = host.defer_commit;
    host.defer_commit = true;
    host.commit_pending = true;
    if (!open) host.flush() catch {};
}

/// Make a floor for `child`, a pane window of `host`'s window: a topmost
/// target on it and a visual showing the backstop's pixel, not yet its root
/// (`show`). `error.Unavailable` when the window has no backstop.
pub fn make(host: *chrome_comp.Host, child: HWND) Error!Floor {
    const surf = host.backstop_surface orelse return error.Unavailable;
    stage = "pane-floor-target";
    var target: ?Obj = null;
    // topmost: over the child window's own pixels, which is all it covers;
    // the window's pane layer still lies over it.
    try check(slot(*const fn (Obj, HWND, i32, *?Obj) callconv(.winapi) HRESULT, host.dcomp, slot_dcomp_device_create_target)(host.dcomp, child, 1, &target));
    const tg = target orelse return error.ComFailed;
    errdefer release(tg);

    stage = "pane-floor-visual";
    var visual: ?Obj = null;
    try check(slot(*const fn (Obj, *?Obj) callconv(.winapi) HRESULT, host.dcomp, slot_dcomp_device_create_visual)(host.dcomp, &visual));
    const vis = visual orelse return error.ComFailed;
    errdefer release(vis);
    try check(slot(*const fn (Obj, ?Obj) callconv(.winapi) HRESULT, vis, slot_dcomp_visual_set_content)(vis, surf));
    try check(slot(*const fn (Obj, u32) callconv(.winapi) HRESULT, vis, slot_dcomp_visual_set_interpolation)(vis, DCOMPOSITION_BITMAP_INTERPOLATION_MODE_NEAREST_NEIGHBOR));
    try check(slot(*const fn (Obj, u32) callconv(.winapi) HRESULT, vis, slot_dcomp_visual_set_border_mode)(vis, DCOMPOSITION_BORDER_MODE_HARD));
    const m: D2D_MATRIX_3X2_F = .{ .m11 = scale, .m12 = 0, .m21 = 0, .m22 = scale, .dx = 0, .dy = 0 };
    try check(slot(*const fn (Obj, *const D2D_MATRIX_3X2_F) callconv(.winapi) HRESULT, vis, slot_dcomp_visual_set_transform_matrix)(vis, &m));
    stage = "";
    // Unrooted: a divider drag roots it for its length (`show`).
    return .{ .target = tg, .visual = vis };
}

/// Root (`on`) or unroot `f`'s visual on its target, without committing: the
/// caller commits every pane's at once (`commit`). Only a divider drag shows
/// it. A window-edge drag defers its panes' region cuts to the drag's end
/// (T2593), so a child window outside its picture already shows the desk
/// there; a floor would lay the flat background over it instead (2026-12-19
/// edge films: 4/2/7/4 bad with it, 0/1/0/1 without).
pub fn show(f: Floor, on: bool) void {
    _ = slot(*const fn (Obj, ?Obj) callconv(.winapi) HRESULT, f.target, slot_dcomp_target_set_root)(f.target, if (on) f.visual else null);
}

/// Commit on `host`'s device, or leave it to its open batch or hold.
pub fn commit(host: *chrome_comp.Host) void {
    commitOn(host);
}

/// Take `f` off its child window. `host` is the host that made it, or null
/// when that host is gone or rebuilt (its device's objects are only
/// released, nothing committed on it).
pub fn drop(f: Floor, host: ?*chrome_comp.Host) void {
    _ = slot(*const fn (Obj, ?Obj) callconv(.winapi) HRESULT, f.target, slot_dcomp_target_set_root)(f.target, null);
    release(f.visual);
    release(f.target);
    if (host) |h| commitOn(h);
}

/// The stage and HRESULT of the last failure here, for the caller's log line.
pub fn lastFailure() struct { stage: []const u8, hr: u32 } {
    return .{ .stage = stage, .hr = @bitCast(last_hr) };
}

test "T4436: the floor is on unless the knob says off" {
    try std.testing.expect(wantedWith(null));
    try std.testing.expect(wantedWith("1"));
    try std.testing.expect(wantedWith(""));
    try std.testing.expect(!wantedWith("0"));
    try std.testing.expect(!wantedWith("false"));
    try std.testing.expect(!wantedWith("off"));
}

test "T4436: the floor's stretch reaches past any pane, as the backstop's does" {
    // A 4K monitor at 400% is 15360 px; the stretch must outrun any child.
    try std.testing.expect(scale >= 16384);
}
