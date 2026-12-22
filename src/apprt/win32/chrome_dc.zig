//! The window DC a chrome paint takes outside the paint cycle (T4505).
//!
//! A bare `GetDC(hwnd)` means "the whole client" on a redirected window. On a
//! window with no redirection surface (`WS_EX_NOREDIRECTIONBITMAP`, the
//! default since T4418) its clip box is empty, and `Window.clipBox` (T4426)
//! reads such a DC as reaching nothing unless it carries its own clip region -
//! so the painter it was handed to drew nothing (T4430: a grip drag's desk
//! never moved). `clientClipped` gives the DC the client as that region, so
//! every caller means the same thing on either kind of window.

const std = @import("std");
const builtin = @import("builtin");
const w32 = @import("win32.zig");

/// `GetDC(hwnd)`, clipped to the client when the window has no surface.
/// Release it with `ReleaseDC(hwnd, dc)`.
pub fn clientClipped(hwnd: w32.HWND, noredir: bool) ?w32.HDC {
    const dc = w32.GetDC(hwnd) orelse return null;
    if (noredir) {
        var client: w32.RECT = undefined;
        if (w32.GetClientRect(hwnd, &client) != 0)
            _ = w32.IntersectClipRect(dc, client.left, client.top, client.right, client.bottom);
    }
    return dc;
}

/// The DC's own clip region box, as `Window.clipBox` reads it; null for none.
fn clipRegionBox(dc: w32.HDC) ?w32.RECT {
    const rgn = w32.CreateRectRgn(0, 0, 0, 0) orelse return null;
    defer _ = w32.DeleteObject(rgn);
    if (w32.GetClipRgn(dc, rgn) != 1) return null;
    var box: w32.RECT = undefined;
    if (w32.GetRgnBox(rgn, &box) <= 1) return null; // ERROR or NULLREGION
    return box;
}

test "a no-surface window's chrome DC carries the client as its clip; a bare DC carries none" {
    if (builtin.os.tag != .windows) return error.SkipZigTest;
    const hinst = w32.GetModuleHandleW(null);
    // Never shown: the clip region is the DC's own state, not the screen's.
    const hwnd = w32.CreateWindowExW(
        w32.WS_EX_NOREDIRECTIONBITMAP | w32.WS_EX_NOACTIVATE | w32.WS_EX_TOOLWINDOW,
        std.unicode.utf8ToUtf16LeStringLiteral("STATIC"),
        std.unicode.utf8ToUtf16LeStringLiteral(""),
        w32.WS_POPUP,
        0,
        0,
        240,
        120,
        null,
        null,
        hinst,
        null,
    ) orelse return error.SkipZigTest;
    defer _ = w32.DestroyWindow(hwnd);

    var client: w32.RECT = undefined;
    if (w32.GetClientRect(hwnd, &client) == 0) return error.SkipZigTest;

    // The shape T4430 found: no region of its own, so `clipBox` has nothing.
    {
        const dc = w32.GetDC(hwnd) orelse return error.SkipZigTest;
        defer _ = w32.ReleaseDC(hwnd, dc);
        try std.testing.expect(clipRegionBox(dc) == null);
    }
    // The fix: the client, exactly.
    {
        const dc = clientClipped(hwnd, true) orelse return error.SkipZigTest;
        defer _ = w32.ReleaseDC(hwnd, dc);
        const box = clipRegionBox(dc) orelse return error.TestExpectedClip;
        try std.testing.expectEqual(client.left, box.left);
        try std.testing.expectEqual(client.top, box.top);
        try std.testing.expectEqual(client.right, box.right);
        try std.testing.expectEqual(client.bottom, box.bottom);
    }
    // A redirected window's DC is left as it was: its clip box already works.
    {
        const dc = clientClipped(hwnd, false) orelse return error.SkipZigTest;
        defer _ = w32.ReleaseDC(hwnd, dc);
        try std.testing.expect(clipRegionBox(dc) == null);
    }
}
