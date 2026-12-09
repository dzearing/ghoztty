//! Which client rect is a window about to take, so the panes can be laid out
//! and presented at it before the frame changes? (T2578)
//!
//! T2575 timed a window-edge drag: the frame change reaches the screen about
//! one compose after it happens, and the content presented in `WM_SIZE` lands
//! a full compose behind it, because the pass from frame change to last
//! present is about twice a 120 Hz period. Laying the panes out in
//! `WM_WINDOWPOSCHANGING` - the new rect is known and nothing has moved yet -
//! puts the last present about a millisecond before the frame change, inside
//! the same latch period, so both go up together.
//!
//! The client rect is always 0-based, but a left or top edge drag moves its
//! origin on screen: panes placed before the frame moves would be drawn at the
//! old origin and jump. So only a change that keeps the window's top-left
//! corner (a right or bottom edge drag) and grows is laid out ahead (see the
//! shrink note in `pendingClient`); anything else
//! answers null and takes the ordinary `WM_SIZE` pass alone. The borders do
//! not change size with the window, so the new client rect is the current one
//! grown by the change in the outer size. Pure, for the `none` lane.

const std = @import("std");

pub const Rect = struct {
    left: i32,
    top: i32,
    right: i32,
    bottom: i32,

    fn width(r: Rect) i32 {
        return r.right - r.left;
    }

    fn height(r: Rect) i32 {
        return r.bottom - r.top;
    }
};

/// `SWP_NOSIZE` / `SWP_NOMOVE`, restated so the rule stays free of win32.
pub const swp_nosize: u32 = 0x0001;
pub const swp_nomove: u32 = 0x0002;

pub const Input = struct {
    /// The window's outer rect now (screen).
    window: Rect,
    /// The client rect now (0-based).
    client: Rect,
    /// The `WINDOWPOS` the change asks for, after DefWindowProc's clamp.
    x: i32,
    y: i32,
    cx: i32,
    cy: i32,
    flags: u32,
    /// Inside a modal size loop: an edge drag, the one gesture this is for.
    in_size_loop: bool,
    /// Minimized now, or about to be: no layout means anything there.
    iconic: bool,
    /// Lay a shrinking change out ahead too (T2580).
    shrink: bool = false,
    /// Lay a change that moves the origin (a left or top edge) out ahead too
    /// (T3968). Only for a step whose content is HELD to the frame change:
    /// nothing laid out here reaches the screen before the frame moves, so
    /// nothing is drawn at the old origin.
    moved: bool = false,
};

/// The client rect to lay the panes out at before the frame changes, or null
/// when this change should not be laid out ahead.
pub fn pendingClient(in: Input) ?Rect {
    if (!in.in_size_loop or in.iconic) return null;
    if (in.flags & swp_nosize != 0) return null;
    if (!in.moved and in.flags & swp_nomove == 0 and
        (in.x != in.window.left or in.y != in.window.top)) return null;
    const dw = in.cx - in.window.width();
    const dh = in.cy - in.window.height();
    if (dw == 0 and dh == 0) return null;
    // Growing only. Filmed on 2026-10-31 (T2578), a grow laid out ahead went
    // from 2.5 to 1.5-2.0 bad frames per step and lost all 40 flat frames: a
    // miss is clipped by the old frame and never seen. A shrink did not get
    // better (1.2 -> 1.5): its miss shows the strip the panes left, and the
    // terminal still trails the page by a step either way. Re-filmed with
    // `shrink` (T2580): the page is the surface out of step, not the
    // terminal - see the task for the timing.
    if (!in.shrink and (dw < 0 or dh < 0)) return null;
    const w = in.client.width() + dw;
    const h = in.client.height() + dh;
    if (w <= 0 or h <= 0) return null;
    return .{ .left = 0, .top = 0, .right = w, .bottom = h };
}

/// The client rect a left or top edge GROW is about to take (T4019) - the
/// changes `pendingClient` refuses because the origin moves - or null for
/// anything else. Nothing is laid out at it: the panes would be drawn at the
/// old origin and jump. Only the viewers' pages are sized to it ahead
/// (`Window.preSizeViewerPages`), inside hosts that clip them until the frame
/// lands, because the browser draws a new size a compose after it is asked
/// for one: filmed 2026-12-02, a left-edge grow showed the page one step
/// short of its address bar on the first compose at all 30 widths, and right
/// on the second. A shrink is left alone: a page made smaller ahead uncovers
/// its host before the frame moves.
pub fn movedGrowClient(in: Input) ?Rect {
    if (!in.in_size_loop or in.iconic) return null;
    if (in.flags & swp_nosize != 0) return null;
    if (in.flags & swp_nomove != 0) return null;
    if (in.x == in.window.left and in.y == in.window.top) return null;
    const dw = in.cx - in.window.width();
    const dh = in.cy - in.window.height();
    if (dw < 0 or dh < 0 or (dw == 0 and dh == 0)) return null;
    const w = in.client.width() + dw;
    const h = in.client.height() + dh;
    if (w <= 0 or h <= 0) return null;
    return .{ .left = 0, .top = 0, .right = w, .bottom = h };
}

/// How far a left or top edge grow just moved the client (T4019), so the page
/// can be sized one step AHEAD of the next one.
pub const Step = struct { dw: i32, dh: i32 };

/// The step `movedGrowClient` answered for, or null when it answered null.
pub fn growStep(in: Input) ?Step {
    const grown = movedGrowClient(in) orelse return null;
    return .{
        .dw = grown.width() - in.client.width(),
        .dh = grown.height() - in.client.height(),
    };
}

/// The step a right or bottom edge GROW is taking (T4150): the change
/// `pendingClient` lays out ahead, when neither axis shrinks. Null for a
/// shrink, a moved origin, or anything `pendingClient` refuses. Like the left
/// edge's `growStep`, it lets the page be sized one step AHEAD of the next
/// step: the browser draws a new size a compose after it is asked for one,
/// and filmed 2026-12-06 that left a right-edge grow's page (and, with the
/// commit-at-frame holds, its bar) one step short on ~10 of 63 frames.
pub fn edgeGrowStep(in: Input) ?Step {
    var probe = in;
    probe.shrink = false;
    const grown = pendingClient(probe) orelse return null;
    return .{
        .dw = grown.width() - in.client.width(),
        .dh = grown.height() - in.client.height(),
    };
}

/// The client a left or top edge grow will most likely take NEXT (T4019): the
/// one it has now grown by the step it just took, each axis capped at `cap`
/// (a fling must not leave the page far past its host). Sizing the page to it
/// right after a step's `WM_SIZE` gives the browser a whole step period of
/// lead, instead of the ~0.3 ms the `WM_WINDOWPOSCHANGING` pre-size gets; the
/// host clips the overshoot, and the next `WM_SIZE` sync puts the page back to
/// exactly the host it got. Null when there is nothing to predict.
pub fn predictedClient(client: Rect, step: Step, cap: i32) ?Rect {
    const dw = std.math.clamp(step.dw, 0, @max(cap, 0));
    const dh = std.math.clamp(step.dh, 0, @max(cap, 0));
    if (dw == 0 and dh == 0) return null;
    if (client.width() <= 0 or client.height() <= 0) return null;
    return .{ .left = 0, .top = 0, .right = client.width() + dw, .bottom = client.height() + dh };
}

/// Whether the `WM_SIZE` that follows a pre-layout still has to lay the panes
/// out (T2603). `laid` is the client rect the pre-layout placed them at (null
/// when none ran, or another pass ran since); `landed` is the client rect the
/// frame change actually produced. The same rect means the panes are already
/// where this size puts them, and the window's origin did not move, so the
/// pass only has the desk to paint over the strip the old frame clipped - a
/// whole second layout pass was about a fifth of a growing step.
pub fn sizePassNeeded(laid: ?Rect, landed: Rect) bool {
    const l = laid orelse return true;
    return l.width() != landed.width() or l.height() != landed.height() or
        l.left != landed.left or l.top != landed.top;
}

/// Whether the `WM_SIZE` that skipped its pass (`sizePassNeeded` false) still
/// has the desk to paint (T2711). The pre-layout painted the desk at `laid`
/// through the frame it ran under, whose client was `under`, so only the part
/// of `laid` outside `under` was clipped away. A shrink loses nothing: every
/// pixel of the smaller rect went out with the pre-layout, and painting it
/// again after the frame change was 2-2.5 ms of a burst shrink step.
pub fn deskPaintNeeded(laid: Rect, under: ?Rect) bool {
    const u = under orelse return true;
    return laid.left < u.left or laid.top < u.top or
        laid.right > u.right or laid.bottom > u.bottom;
}

const testing = std.testing;

test "T3968: a moved-origin change is laid out ahead only when it is held" {
    const in: Input = .{
        .window = .{ .left = 100, .top = 50, .right = 1500, .bottom = 850 },
        .client = .{ .left = 0, .top = 0, .right = 1384, .bottom = 792 },
        .x = 88,
        .y = 50,
        .cx = 1412,
        .cy = 800,
        .flags = 0,
        .in_size_loop = true,
        .iconic = false,
    };
    // A left-edge grow: refused unless held, then the grown client.
    try testing.expect(pendingClient(in) == null);
    var held = in;
    held.moved = true;
    const r = pendingClient(held).?;
    try testing.expectEqual(@as(i32, 1396), r.right);
    try testing.expectEqual(@as(i32, 792), r.bottom);
    try testing.expectEqual(@as(i32, 12), edgeGrowStep(held).?.dw);
    // A left-edge shrink still needs `shrink` as well.
    var shrink = held;
    shrink.x = 112;
    shrink.cx = 1388;
    try testing.expect(pendingClient(shrink) == null);
    try testing.expect(edgeGrowStep(shrink) == null);
    shrink.shrink = true;
    try testing.expectEqual(@as(i32, 1372), pendingClient(shrink).?.right);
}

test "deskPaintNeeded: only a rect the old frame clipped is painted again" {
    const under: Rect = .{ .left = 0, .top = 0, .right = 1300, .bottom = 800 };
    // A shrink on either axis or both: all of it was painted.
    try testing.expect(!deskPaintNeeded(.{ .left = 0, .top = 0, .right = 1290, .bottom = 800 }, under));
    try testing.expect(!deskPaintNeeded(.{ .left = 0, .top = 0, .right = 1300, .bottom = 790 }, under));
    try testing.expect(!deskPaintNeeded(.{ .left = 0, .top = 0, .right = 1290, .bottom = 790 }, under));
    try testing.expect(!deskPaintNeeded(under, under));
    // A grow on any axis left a strip outside the old frame.
    try testing.expect(deskPaintNeeded(.{ .left = 0, .top = 0, .right = 1310, .bottom = 800 }, under));
    try testing.expect(deskPaintNeeded(.{ .left = 0, .top = 0, .right = 1290, .bottom = 810 }, under));
    // Not known: paint, as before.
    try testing.expect(deskPaintNeeded(under, null));
}

test "sizePassNeeded: only the rect the pre-layout laid out skips the pass" {
    const r: Rect = .{ .left = 0, .top = 0, .right = 1396, .bottom = 792 };
    try testing.expect(!sizePassNeeded(r, r));
    try testing.expect(sizePassNeeded(null, r));
    var other = r;
    other.right = 1400;
    try testing.expect(sizePassNeeded(r, other));
    other = r;
    other.bottom = 790;
    try testing.expect(sizePassNeeded(r, other));
}

fn base() Input {
    return .{
        .window = .{ .left = 100, .top = 50, .right = 1500, .bottom = 850 },
        .client = .{ .left = 0, .top = 0, .right = 1384, .bottom = 792 },
        .x = 100,
        .y = 50,
        .cx = 1412,
        .cy = 800,
        .flags = 0,
        .in_size_loop = true,
        .iconic = false,
    };
}

test "right-edge grow lays out at the client grown by the same step" {
    var in = base();
    in.cx = 1412;
    const r = pendingClient(in).?;
    try testing.expectEqual(@as(i32, 1396), r.right);
    try testing.expectEqual(@as(i32, 792), r.bottom);
    try testing.expectEqual(@as(i32, 0), r.left);
}

test "a shrink, or a grow on one axis with a shrink on the other, is not laid out ahead" {
    var shrink = base();
    shrink.cx = 1388;
    try testing.expect(pendingClient(shrink) == null);
    var in = base();
    in.cx = 1412;
    in.cy = 790;
    try testing.expect(pendingClient(in) == null);
}

test "with shrink set, a right-edge shrink is laid out ahead (T2580 A/B)" {
    var in = base();
    in.cx = 1388;
    in.shrink = true;
    const r = pendingClient(in).?;
    try testing.expectEqual(@as(i32, 1372), r.right);
    try testing.expectEqual(@as(i32, 792), r.bottom);
}

test "bottom-edge grow, origin left alone with SWP_NOMOVE" {
    var in = base();
    in.cx = 1400;
    in.cy = 830;
    in.x = 0;
    in.y = 0;
    in.flags = swp_nomove;
    const r = pendingClient(in).?;
    try testing.expectEqual(@as(i32, 1384), r.right);
    try testing.expectEqual(@as(i32, 822), r.bottom);
}

test "a left or top edge drag moves the origin and is not laid out ahead" {
    var in = base();
    in.x = 112;
    in.cx = 1412;
    try testing.expect(pendingClient(in) == null);
    in = base();
    in.y = 40;
    in.cy = 810;
    try testing.expect(pendingClient(in) == null);
}

test "movedGrowClient: a left or top edge grow answers the grown client (T4019)" {
    var in = base();
    in.x = 88;
    in.cx = 1412;
    const r = movedGrowClient(in).?;
    try testing.expectEqual(@as(i32, 0), r.left);
    try testing.expectEqual(@as(i32, 1396), r.right);
    try testing.expectEqual(@as(i32, 792), r.bottom);
    in = base();
    in.cx = 1400;
    in.y = 40;
    in.cy = 810;
    const t = movedGrowClient(in).?;
    try testing.expectEqual(@as(i32, 1384), t.right);
    try testing.expectEqual(@as(i32, 802), t.bottom);
}

test "movedGrowClient: shrinks, right/bottom edges and non-drags answer null (T4019)" {
    // Left-edge shrink.
    var in = base();
    in.x = 112;
    in.cx = 1388;
    try testing.expect(movedGrowClient(in) == null);
    // A right-edge grow is pendingClient's, not this one's.
    in = base();
    in.cx = 1412;
    try testing.expect(movedGrowClient(in) == null);
    in = base();
    in.x = 88;
    in.cx = 1412;
    in.flags = swp_nomove;
    try testing.expect(movedGrowClient(in) == null);
    in.flags = swp_nosize;
    try testing.expect(movedGrowClient(in) == null);
    in.flags = 0;
    in.in_size_loop = false;
    try testing.expect(movedGrowClient(in) == null);
    in.in_size_loop = true;
    in.iconic = true;
    try testing.expect(movedGrowClient(in) == null);
    // A pure move.
    in = base();
    in.cx = 1400;
    in.x = 88;
    try testing.expect(movedGrowClient(in) == null);
}

test "growStep: the step a left or top edge grow took, null otherwise (T4019)" {
    var in = base();
    in.x = 88;
    in.cx = 1412;
    const s = growStep(in).?;
    try testing.expectEqual(@as(i32, 12), s.dw);
    try testing.expectEqual(@as(i32, 0), s.dh);
    in = base();
    in.cx = 1412; // right edge: pendingClient's
    try testing.expect(growStep(in) == null);
    in = base();
    in.x = 112;
    in.cx = 1388; // left-edge shrink
    try testing.expect(growStep(in) == null);
}

test "edgeGrowStep: the step a right or bottom edge grow took, null otherwise (T4150)" {
    var in = base();
    in.cx = 1412; // right-edge grow
    const s = edgeGrowStep(in).?;
    try testing.expectEqual(@as(i32, 12), s.dw);
    try testing.expectEqual(@as(i32, 0), s.dh);
    in = base();
    in.cx = 1388; // right-edge shrink, even with shrink laid out ahead
    in.shrink = true;
    try testing.expect(edgeGrowStep(in) == null);
    in = base();
    in.x = 88;
    in.cx = 1412; // left edge: growStep's
    try testing.expect(edgeGrowStep(in) == null);
    in = base();
    in.in_size_loop = false;
    in.cx = 1412;
    try testing.expect(edgeGrowStep(in) == null);
}

test "predictedClient: grows by the last step, capped, null for nothing (T4019)" {
    const c: Rect = .{ .left = 0, .top = 0, .right = 1000, .bottom = 700 };
    const p = predictedClient(c, .{ .dw = 7, .dh = 0 }, 64).?;
    try testing.expectEqual(@as(i32, 1007), p.right);
    try testing.expectEqual(@as(i32, 700), p.bottom);
    const capped = predictedClient(c, .{ .dw = 200, .dh = 90 }, 64).?;
    try testing.expectEqual(@as(i32, 1064), capped.right);
    try testing.expectEqual(@as(i32, 764), capped.bottom);
    try testing.expect(predictedClient(c, .{ .dw = 0, .dh = 0 }, 64) == null);
    try testing.expect(predictedClient(c, .{ .dw = -5, .dh = -3 }, 64) == null);
    try testing.expect(predictedClient(c, .{ .dw = 5, .dh = 0 }, 0) == null);
    const empty: Rect = .{ .left = 0, .top = 0, .right = 0, .bottom = 700 };
    try testing.expect(predictedClient(empty, .{ .dw = 5, .dh = 0 }, 64) == null);
}

test "outside a size loop, minimized, no size, or no change: null" {
    var in = base();
    in.in_size_loop = false;
    try testing.expect(pendingClient(in) == null);
    in = base();
    in.iconic = true;
    try testing.expect(pendingClient(in) == null);
    in = base();
    in.flags = swp_nosize;
    try testing.expect(pendingClient(in) == null);
    in = base();
    in.cx = 1400;
    try testing.expect(pendingClient(in) == null);
}
