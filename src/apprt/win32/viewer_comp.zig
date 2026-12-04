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
