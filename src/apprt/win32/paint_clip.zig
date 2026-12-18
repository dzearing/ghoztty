//! The clip a chrome paint MEANS, on a window with no redirection surface
//! (T4426).
//!
//! The chrome painters decide what to repaint from their DC's clip box
//! (`chromeBandReach`, `captionBandFinish`, `flatPass`, the overlay erase, the
//! vacated-header clear; `Window.clipBox` is the one entry). On a window created with
//! `WS_EX_NOREDIRECTIONBITMAP` there is no surface for GDI to draw into, so
//! the DC's visible region is empty and `GetClipBox` answers NULLREGION with a
//! 0,0,0,0 box on every paint - `BeginPaint`'s DC and a `GetDCEx` one alike.
//! Every painter then read "this paint reaches nothing": a tab hover, a
//! caption-button hover and a divider repaint all invalidated, painted, and
//! sent nothing to the visuals that ARE the screen on such a window. The first
//! paint after creation still drew, because an invalid mirror paints whole,
//! which is why the window looked right until anything changed.
//!
//! What the paint means is still known, just not from GDI's answer:
//!   - a `BeginPaint` DC: the update rect, read with `GetUpdateRect` just
//!     before `BeginPaint` validates it (`PAINTSTRUCT.rcPaint` is 0,0,0,0
//!     there too, measured),
//!   - a DC its caller clipped itself (`GetDCEx` + `IntersectClipRect`): the
//!     application clip region, which `GetClipRgn` reports apart from the
//!     (empty) visible region.
//! A redirected window, and any DC whose box is not NULLREGION, is answered
//! exactly as `GetClipBox` answers it.
const std = @import("std");

/// win32's RECT, field for field; this file imports no OS module, so the
/// decision below is unit-tested in every lane.
pub const Rect = extern struct { left: i32, top: i32, right: i32, bottom: i32 };

pub const ERROR: i32 = 0;
pub const NULLREGION: i32 = 1;
pub const SIMPLEREGION: i32 = 2;

/// The `BeginPaint` in progress on a no-redirection window, if any.
pub const Paint = struct {
    dc: ?*anyopaque = null,
    box: Rect = .{ .left = 0, .top = 0, .right = 0, .bottom = 0 },
};

fn empty(r: Rect) bool {
    return r.right <= r.left or r.bottom <= r.top;
}

/// The decision, apart from the GDI calls that feed it (unit-tested below).
/// `kind`/`box` are `GetClipBox`'s answer; `paint_box` is the in-progress
/// paint's update rect when `dc` is that paint's DC; `rgn` is the DC's own clip
/// region's box (and its kind) when it has one.
pub fn resolve(
    noredir: bool,
    kind: i32,
    box: Rect,
    paint_box: ?Rect,
    rgn: ?struct { kind: i32, box: Rect },
) struct { kind: i32, box: Rect } {
    if (!noredir or kind != NULLREGION) return .{ .kind = kind, .box = box };
    if (paint_box) |p| return .{ .kind = if (empty(p)) NULLREGION else SIMPLEREGION, .box = p };
    if (rgn) |r| if (r.kind > NULLREGION and !empty(r.box)) return .{ .kind = r.kind, .box = r.box };
    return .{ .kind = kind, .box = box };
}

const testing = std.testing;
const zero: Rect = .{ .left = 0, .top = 0, .right = 0, .bottom = 0 };
const band: Rect = .{ .left = 10, .top = 0, .right = 300, .bottom = 40 };

test "T4426: a redirected window's clip box is GDI's answer, whatever else is known" {
    const r = resolve(false, NULLREGION, zero, band, .{ .kind = SIMPLEREGION, .box = band });
    try testing.expectEqual(NULLREGION, r.kind);
    try testing.expectEqual(zero, r.box);
}

test "T4426: a box GDI could answer is never replaced, no-redirection or not" {
    const r = resolve(true, SIMPLEREGION, band, .{ .left = 0, .top = 0, .right = 5, .bottom = 5 }, null);
    try testing.expectEqual(SIMPLEREGION, r.kind);
    try testing.expectEqual(band, r.box);
    try testing.expectEqual(ERROR, resolve(true, ERROR, zero, band, null).kind);
}

test "T4426: a no-redirection BeginPaint reaches its update rect, not nothing" {
    const r = resolve(true, NULLREGION, zero, band, null);
    try testing.expectEqual(SIMPLEREGION, r.kind);
    try testing.expectEqual(band, r.box);
    // An empty update rect is still an empty paint.
    try testing.expectEqual(NULLREGION, resolve(true, NULLREGION, zero, zero, null).kind);
}

test "T4426: a no-redirection GetDC paint reaches its own clip region" {
    const r = resolve(true, NULLREGION, zero, null, .{ .kind = 3, .box = band });
    try testing.expectEqual(@as(i32, 3), r.kind);
    try testing.expectEqual(band, r.box);
    // No clip region of its own and no paint: nothing is known, nothing reached.
    try testing.expectEqual(NULLREGION, resolve(true, NULLREGION, zero, null, null).kind);
    try testing.expectEqual(NULLREGION, resolve(true, NULLREGION, zero, null, .{ .kind = SIMPLEREGION, .box = zero }).kind);
}
