//! The composition-hosted viewer page (T4077, a step of T4074): whether a
//! viewer's web view is created through
//! `ICoreWebView2Environment3::CreateCoreWebView2CompositionController`, so
//! its page is a visual in the window's pane layer and moves in the same
//! DirectComposition commit as the terminal panes and the divider bar, and
//! the arithmetic of forwarding the host window's mouse to it. Pure, so the
//! none lane holds the rules.
//!
//! Why: the HWND-hosted page is WebView2's own child window inside the
//! viewer's host window, and DWM composes it on its own schedule, about four
//! frames behind the window's commit and now and then a frame apart from the
//! address bar above it (T4074's Summary). A page in the window's own tree
//! has no schedule of its own.
//!
//! Off by default until T4081: `GHOZTTY_VIEWER_COMP=1` turns it on.
const std = @import("std");
const builtin = @import("builtin");

/// The environment knob that opts a viewer IN. Read once per pane, at the
/// moment its web view is created.
pub const env_knob = "GHOZTTY_VIEWER_COMP";

/// Whether the knob's value asks for it: "1", "true" or "on".
pub fn knobOn(value: ?[]const u8) bool {
    const v = std.mem.trim(u8, value orelse return false, " \t\r\n");
    return std.mem.eql(u8, v, "1") or
        std.ascii.eqlIgnoreCase(v, "true") or
        std.ascii.eqlIgnoreCase(v, "on");
}

pub fn enabled() bool {
    if (comptime builtin.os.tag != .windows) return false;
    const raw = std.process.getEnvVarOwned(std.heap.page_allocator, env_knob) catch return false;
    defer std.heap.page_allocator.free(raw);
    return knobOn(raw);
}

pub const Rect = struct { left: i32, top: i32, right: i32, bottom: i32 };
pub const Point = struct { x: i32, y: i32 };

/// Where a host-window mouse message goes, if it goes to the page: `at`
/// (host client pixels) made relative to the page's bounds origin, which is
/// what `SendMouseInput` takes. A point outside the page forwards only while
/// the page holds the mouse (a button went down on it), so a drag that leaves
/// the page still ends there.
pub fn pagePoint(page: Rect, at: Point, captured: bool) ?Point {
    const inside = at.x >= page.left and at.x < page.right and
        at.y >= page.top and at.y < page.bottom;
    if (!inside and !captured) return null;
    return .{ .x = at.x - page.left, .y = at.y - page.top };
}

/// A message's `MK_*` button bits (the low word of its WPARAM); the
/// runtime's virtual-key flags are the same bits.
pub const mk_buttons: u32 = 0x0001 | 0x0002 | 0x0010 | 0x0020 | 0x0040;

/// The `mouseData` a message forwards: the wheel delta (signed, high word)
/// for the two wheels, the X button (high word) for the X button messages,
/// and 0 otherwise.
pub fn mouseData(msg: u32, wparam: usize) u32 {
    const hi: u16 = @truncate(wparam >> 16);
    return switch (msg) {
        0x020A, 0x020E => @bitCast(@as(i32, @as(i16, @bitCast(hi)))),
        0x020B, 0x020C, 0x020D => hi,
        else => 0,
    };
}

/// Whether a message's point is in SCREEN coordinates (the wheels) rather
/// than the window's client area.
pub fn screenPoint(msg: u32) bool {
    return msg == 0x020A or msg == 0x020E;
}

// ---------------------------------------------------------------------------
// The address band over the page (T4078)
// ---------------------------------------------------------------------------
//
// With the page in the pane layer, the nav band's GDI paint (the host's
// layered surface) is still a window-tree surface DWM composes on its own
// schedule, so page and bar could split the other way. The band's paint is
// uploaded into a visual over the page's container instead, placed by the
// same pass that places the page and committed with it. The pane layer
// composes over every child window, so while the address field is being
// edited its real EDIT (a child window) would be under the band: the band's
// picture is shown as up to four pieces around the field's rect, and the
// hole shows the GDI layer, where the live EDIT is.

pub const empty: Rect = .{ .left = 0, .top = 0, .right = 0, .bottom = 0 };

pub fn isEmpty(r: Rect) bool {
    return r.right <= r.left or r.bottom <= r.top;
}

/// `a` cut to `b`; `empty` when they do not meet.
pub fn intersect(a: Rect, b: Rect) Rect {
    const r: Rect = .{
        .left = @max(a.left, b.left),
        .top = @max(a.top, b.top),
        .right = @min(a.right, b.right),
        .bottom = @min(a.bottom, b.bottom),
    };
    return if (isEmpty(r)) empty else r;
}

/// The band's picture as clip pieces (band-local pixels): the whole `w` x
/// `h` band in piece 0 when there is no hole, else the parts of it above,
/// below, left and right of `hole` - which together cover the band less the
/// hole exactly, without overlapping. A hidden host (`shown` false) shows no
/// piece at all. Unused pieces are `empty`.
pub fn bandPieces(w: i32, h: i32, shown: bool, hole: ?Rect) [4]Rect {
    var out: [4]Rect = .{ empty, empty, empty, empty };
    if (!shown or w <= 0 or h <= 0) return out;
    const band: Rect = .{ .left = 0, .top = 0, .right = w, .bottom = h };
    const cut = intersect(band, hole orelse empty);
    if (isEmpty(cut)) {
        out[0] = band;
        return out;
    }
    const pieces = [4]Rect{
        .{ .left = 0, .top = 0, .right = w, .bottom = cut.top },
        .{ .left = 0, .top = cut.bottom, .right = w, .bottom = h },
        .{ .left = 0, .top = cut.top, .right = cut.left, .bottom = cut.bottom },
        .{ .left = cut.right, .top = cut.top, .right = w, .bottom = cut.bottom },
    };
    for (pieces, 0..) |p, i| out[i] = if (isEmpty(p)) empty else p;
    return out;
}

/// The band's shown size: its last picture, cut to the host's client as it
/// is now. A pass that moved and narrowed the host places the band before
/// the bar repaints it at the new width; uncut, the old wider picture would
/// stand past the pane's edge over its neighbour for that commit.
pub fn bandExtent(band_w: i32, band_h: i32, host_w: i32, host_h: i32) [2]i32 {
    return .{ @max(@min(band_w, host_w), 0), @max(@min(band_h, host_h), 0) };
}

/// Whether the band's surface must be made again before an upload of a
/// `stride` x `h` buffer: none yet, or a different size. The surface is the
/// upload buffer's size (its rows are `stride` wide, grown in steps), so a
/// drag that only narrows or widens the band within a step reuses it.
pub fn bandSurfaceStale(have: bool, sw: i32, sh: i32, stride: i32, h: i32) bool {
    return !have or sw != stride or sh != h;
}

/// The part of the band surface an upload sends: all of it when the surface
/// is new (a DirectComposition surface's first draw must cover it whole),
/// else only the band's own `w` columns.
pub fn bandUploadRect(fresh: bool, stride: i32, w: i32, h: i32) Rect {
    return .{ .left = 0, .top = 0, .right = if (fresh) stride else @min(w, stride), .bottom = h };
}

test "T4078: bandPieces is the whole band with no hole, nothing when hidden" {
    const p = bandPieces(800, 40, true, null);
    try std.testing.expectEqual(Rect{ .left = 0, .top = 0, .right = 800, .bottom = 40 }, p[0]);
    for (p[1..]) |r| try std.testing.expect(isEmpty(r));
    for (bandPieces(800, 40, false, null)) |r| try std.testing.expect(isEmpty(r));
    for (bandPieces(0, 40, true, null)) |r| try std.testing.expect(isEmpty(r));
    // A hole outside the band (or empty) cuts nothing.
    const off = bandPieces(800, 40, true, .{ .left = 900, .top = 0, .right = 950, .bottom = 40 });
    try std.testing.expectEqual(Rect{ .left = 0, .top = 0, .right = 800, .bottom = 40 }, off[0]);
}

test "T4078: bandPieces cuts the field out and covers the rest exactly once" {
    const w = 640;
    const h = 40;
    const hole: Rect = .{ .left = 120, .top = 6, .right = 500, .bottom = 34 };
    const p = bandPieces(w, h, true, hole);
    var covered: usize = 0;
    var y: i32 = 0;
    while (y < h) : (y += 1) {
        var x: i32 = 0;
        while (x < w) : (x += 1) {
            var n: usize = 0;
            for (p) |r| {
                if (x >= r.left and x < r.right and y >= r.top and y < r.bottom) n += 1;
            }
            const in_hole = x >= hole.left and x < hole.right and y >= hole.top and y < hole.bottom;
            try std.testing.expectEqual(@as(usize, if (in_hole) 0 else 1), n);
            covered += n;
        }
    }
    try std.testing.expectEqual(@as(usize, w * h - 380 * 28), covered);
}

test "T4078: a hole at the band's edge leaves empty pieces, never negative ones" {
    // A field flush with the band's top and left (the minimum band's corner).
    const p = bandPieces(300, 40, true, .{ .left = -5, .top = 0, .right = 100, .bottom = 50 });
    try std.testing.expect(isEmpty(p[0])); // nothing above
    try std.testing.expect(isEmpty(p[1])); // nothing below
    try std.testing.expect(isEmpty(p[2])); // nothing left
    try std.testing.expectEqual(Rect{ .left = 100, .top = 0, .right = 300, .bottom = 40 }, p[3]);
}

test "T4078: a band wider than its host is cut to it until the bar repaints" {
    try std.testing.expectEqual([2]i32{ 430, 45 }, bandExtent(876, 45, 430, 600));
    try std.testing.expectEqual([2]i32{ 876, 45 }, bandExtent(876, 45, 1200, 600));
    // A host shorter than the band (a pane folded to a sliver).
    try std.testing.expectEqual([2]i32{ 300, 20 }, bandExtent(300, 45, 300, 20));
    try std.testing.expectEqual([2]i32{ 0, 0 }, bandExtent(300, 45, -1, -1));
}

test "T4078: the band surface is remade only for a new buffer size" {
    try std.testing.expect(bandSurfaceStale(false, 0, 0, 768, 40));
    try std.testing.expect(!bandSurfaceStale(true, 768, 40, 768, 40));
    try std.testing.expect(bandSurfaceStale(true, 768, 40, 1024, 40));
    try std.testing.expect(bandSurfaceStale(true, 768, 40, 768, 44));
    // A fresh surface takes the whole buffer; after that only the band.
    try std.testing.expectEqual(Rect{ .left = 0, .top = 0, .right = 768, .bottom = 40 }, bandUploadRect(true, 768, 700, 40));
    try std.testing.expectEqual(Rect{ .left = 0, .top = 0, .right = 700, .bottom = 40 }, bandUploadRect(false, 768, 700, 40));
    try std.testing.expectEqual(Rect{ .left = 0, .top = 0, .right = 768, .bottom = 40 }, bandUploadRect(false, 768, 900, 40));
}

test "knobOn is off unless the knob says on" {
    try std.testing.expect(!knobOn(null));
    try std.testing.expect(!knobOn(""));
    try std.testing.expect(!knobOn("0"));
    try std.testing.expect(!knobOn("off"));
    try std.testing.expect(knobOn("1"));
    try std.testing.expect(knobOn(" ON\r\n"));
    try std.testing.expect(knobOn("true"));
}

test "pagePoint forwards inside the page, relative to its origin" {
    const page: Rect = .{ .left = 0, .top = 40, .right = 800, .bottom = 600 };
    try std.testing.expectEqual(Point{ .x = 10, .y = 0 }, pagePoint(page, .{ .x = 10, .y = 40 }, false).?);
    try std.testing.expectEqual(Point{ .x = 799, .y = 559 }, pagePoint(page, .{ .x = 799, .y = 599 }, false).?);
    // The address band above the page is not the page's.
    try std.testing.expect(pagePoint(page, .{ .x = 10, .y = 39 }, false) == null);
    try std.testing.expect(pagePoint(page, .{ .x = 800, .y = 100 }, false) == null);
    // A drag the page holds keeps going there, outside it too.
    try std.testing.expectEqual(Point{ .x = 10, .y = -50 }, pagePoint(page, .{ .x = 10, .y = -10 }, true).?);
}

test "mouseData carries the signed wheel delta and the X button" {
    try std.testing.expectEqual(@as(u32, 120), mouseData(0x020A, 120 << 16));
    const down: u16 = @bitCast(@as(i16, -120));
    try std.testing.expectEqual(@as(u32, @bitCast(@as(i32, -120))), mouseData(0x020A, @as(usize, down) << 16 | 0x0008));
    try std.testing.expectEqual(@as(u32, 2), mouseData(0x020B, 2 << 16));
    try std.testing.expectEqual(@as(u32, 0), mouseData(0x0200, 0xFFFF_0001));
    try std.testing.expect(screenPoint(0x020A));
    try std.testing.expect(!screenPoint(0x0201));
}
