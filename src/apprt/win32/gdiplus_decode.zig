//! The PNG decoder behind a viewer pane's hero thumbnail (T397).
//!
//! `ICoreWebView2::CapturePreview` is the only way to get a WebView2's pixels,
//! and it hands back an ENCODED image in an `IStream` — there is no raw-bitmap
//! variant and no target size, so the browser gives us a full-page PNG and
//! something on our side has to turn it into a tile-sized DIB.
//!
//! GDI+'s flat API is that something. It ships in every Windows since XP and it
//! reads straight out of an `IStream` — where WIC would be four more COM
//! interfaces to declare for the same answer.
//!
//! `decodeScaled` flattens any alpha against opaque black and shrinks with one
//! `StretchBlt` (HALFTONE). Its source is a capture of a web page, which has
//! none, and the tile is blitted opaque. (The alpha-preserving decode the
//! feedback composer's carousel used, T646/T669, went with the composer in
//! T3962.) The big full-size intermediate never outlives the call.
//!
//! Lifetime: GDI+ wants a process-wide `GdiplusStartup` before any other call
//! and a matching `GdiplusShutdown`. Startup is lazy and happens at most once —
//! a viewer pane may never enter hero mode, and paying for GDI+ at app launch
//! for a feature most sessions never touch is the kind of cost that shows up in
//! the T53 soak and nowhere else. Shutdown is deliberately never called: the
//! only moment it would be correct is process exit, where it buys nothing and
//! risks tearing the library out from under an in-flight decode.
const std = @import("std");

const w32 = @import("win32.zig");
const rearrange_header = @import("rearrange_header.zig");

const log = std.log.scoped(.win32);

// ---------------------------------------------------------------- GDI+ flat

/// `GpStatus`; 0 is `Ok` and every other value is a failure we only log.
const GpStatus = u32;
const Ok: GpStatus = 0;

const GdiplusStartupInput = extern struct {
    GdiplusVersion: u32 = 1,
    DebugEventCallback: ?*anyopaque = null,
    SuppressBackgroundThread: w32.BOOL = 0,
    SuppressExternalCodecs: w32.BOOL = 0,
};

extern "gdiplus" fn GdiplusStartup(
    token: *usize,
    input: *const GdiplusStartupInput,
    output: ?*anyopaque,
) callconv(.winapi) GpStatus;

extern "gdiplus" fn GdipCreateBitmapFromStream(
    stream: *anyopaque,
    bitmap: *?*anyopaque,
) callconv(.winapi) GpStatus;

extern "gdiplus" fn GdipGetImageWidth(image: *anyopaque, width: *u32) callconv(.winapi) GpStatus;
extern "gdiplus" fn GdipGetImageHeight(image: *anyopaque, height: *u32) callconv(.winapi) GpStatus;

extern "gdiplus" fn GdipCreateHBITMAPFromBitmap(
    bitmap: *anyopaque,
    hbm: *?w32.HANDLE,
    background: u32,
) callconv(.winapi) GpStatus;

extern "gdiplus" fn GdipDisposeImage(image: *anyopaque) callconv(.winapi) GpStatus;

// The icon decode (T4275): draw the source, scaled, into a bitmap that wraps
// OUR premultiplied DIB's memory, so the alpha survives to `AlphaBlend`.
extern "gdiplus" fn GdipCreateBitmapFromScan0(
    width: i32,
    height: i32,
    stride: i32,
    format: u32,
    scan0: ?[*]u8,
    bitmap: *?*anyopaque,
) callconv(.winapi) GpStatus;
extern "gdiplus" fn GdipGetImageGraphicsContext(image: *anyopaque, graphics: *?*anyopaque) callconv(.winapi) GpStatus;
extern "gdiplus" fn GdipSetInterpolationMode(graphics: *anyopaque, mode: i32) callconv(.winapi) GpStatus;
extern "gdiplus" fn GdipSetPixelOffsetMode(graphics: *anyopaque, mode: i32) callconv(.winapi) GpStatus;
extern "gdiplus" fn GdipDrawImageRectI(graphics: *anyopaque, image: *anyopaque, x: i32, y: i32, w: i32, h: i32) callconv(.winapi) GpStatus;
extern "gdiplus" fn GdipDeleteGraphics(graphics: *anyopaque) callconv(.winapi) GpStatus;

/// `PixelFormat32bppPARGB` (index 11 | 32bpp | alpha | premultiplied).
const PixelFormat32bppPARGB: u32 = 0x000E200B;
/// `InterpolationModeHighQualityBicubic`, `PixelOffsetModeHighQuality`.
const InterpolationModeHighQualityBicubic: i32 = 7;
const PixelOffsetModeHighQuality: i32 = 2;

/// Nonzero once `GdiplusStartup` succeeded. Only ever touched on the GUI
/// thread (every capture completes on the thread that created the WebView2
/// environment, which is ours), so it needs no synchronization.
var gdiplus_token: usize = 0;
var gdiplus_tried: bool = false;

fn ensureStarted() bool {
    if (gdiplus_token != 0) return true;
    if (gdiplus_tried) return false;
    gdiplus_tried = true;
    const input: GdiplusStartupInput = .{};
    var token: usize = 0;
    const status = GdiplusStartup(&token, &input, null);
    if (status != Ok or token == 0) {
        log.warn("GdiplusStartup failed status={}; viewer thumbnails unavailable", .{status});
        return false;
    }
    gdiplus_token = token;
    return true;
}

// ------------------------------------------------------------------ decode

/// A decoded thumbnail: a 32-bit DIB section the caller owns and must
/// `DeleteObject`.
pub const Thumbnail = struct {
    dib: w32.HANDLE,
    w: i32,
    h: i32,
    /// The DIB section's own pixels, valid for as long as `dib` is, bottom-up
    /// (`scaleInto`). A blit goes through a DC and never wants them, but a
    /// decode whose whole point is which bytes came out cannot be asserted on
    /// from the outside, and a viewer's fold (T2460) carries the scaled ones
    /// as its frame.
    bits: ?[*]u8 = null,
    /// The encoded image's own size, before the scale (T2635): a viewer
    /// opening out of its strip takes only a capture of the page laid out at
    /// its new size, and the scaled `w` x `h` cannot say which one it was.
    src_w: i32 = 0,
    src_h: i32 = 0,
};

/// Decode the encoded image in `stream` and scale it into a fresh
/// `dst_w` x `dst_h` DIB. Null on any failure — a thumbnail that could not be
/// produced is a tile that keeps its placeholder, never a crash and never a
/// half-painted bitmap.
///
/// Any alpha in the source is FLATTENED against opaque black here, which is the
/// right answer for this function's one caller: the hero thumbnail (T397) is a
/// capture of a web page, which has no transparency, and the result is blitted
/// with `BitBlt`.
///
/// `stream` must be positioned at the START of the image; the caller rewinds
/// it, for the same reason `ViewerPane.respond` does.
pub fn decodeScaled(stream: *anyopaque, dst_w: i32, dst_h: i32) ?Thumbnail {
    if (dst_w <= 0 or dst_h <= 0) return null;
    if (!ensureStarted()) return null;

    var bitmap: ?*anyopaque = null;
    const create = GdipCreateBitmapFromStream(stream, &bitmap);
    if (create != Ok or bitmap == null) {
        log.warn("GdipCreateBitmapFromStream failed status={}", .{create});
        return null;
    }
    defer _ = GdipDisposeImage(bitmap.?);

    // A zero-dimension capture is a real answer from the runtime (a view that
    // has not laid out yet), and blitting from it would divide by zero.
    var src_w: u32 = 0;
    var src_h: u32 = 0;
    if (GdipGetImageWidth(bitmap.?, &src_w) != Ok) return null;
    if (GdipGetImageHeight(bitmap.?, &src_h) != Ok) return null;
    if (src_w == 0 or src_h == 0) return null;

    var hbm: ?w32.HANDLE = null;
    const to_hbm = GdipCreateHBITMAPFromBitmap(bitmap.?, &hbm, 0xFF000000);
    if (to_hbm != Ok or hbm == null) {
        log.warn("GdipCreateHBITMAPFromBitmap failed status={}", .{to_hbm});
        return null;
    }
    defer _ = w32.DeleteObject(hbm.?);

    var t = scaleInto(hbm.?, @intCast(src_w), @intCast(src_h), dst_w, dst_h) orelse return null;
    t.src_w = @intCast(src_w);
    t.src_h = @intCast(src_h);
    return t;
}

/// Shrink `src` into a new DIB of exactly `dst_w` x `dst_h`.
///
/// Positive `biHeight` (bottom-up) so the result matches what a terminal's
/// snapshot DIB is, and both kinds can be blitted by the same carousel code
/// without one of them arriving upside down. Writing through a DC rather than
/// by hand is what makes the orientation a non-issue: GDI presents a bottom-up
/// DIB in ordinary top-down logical coordinates on both sides of the blit.
fn scaleInto(src: w32.HANDLE, src_w: i32, src_h: i32, dst_w: i32, dst_h: i32) ?Thumbnail {
    const screen = w32.GetDC(null) orelse return null;
    defer _ = w32.ReleaseDC(null, screen);

    var bits: ?*anyopaque = null;
    const bmi: w32.BITMAPINFO = .{ .bmiHeader = .{ .biWidth = dst_w, .biHeight = dst_h } };
    const dst = w32.CreateDIBSection(null, &bmi, w32.DIB_RGB_COLORS, &bits, null, 0) orelse return null;
    var ok = false;
    defer if (!ok) {
        _ = w32.DeleteObject(dst);
    };

    const src_dc = w32.CreateCompatibleDC(screen) orelse return null;
    defer _ = w32.DeleteDC(src_dc);
    const dst_dc = w32.CreateCompatibleDC(screen) orelse return null;
    defer _ = w32.DeleteDC(dst_dc);

    const old_src = w32.SelectObject(src_dc, src);
    defer _ = w32.SelectObject(src_dc, old_src);
    const old_dst = w32.SelectObject(dst_dc, dst);
    defer _ = w32.SelectObject(dst_dc, old_dst);

    // HALFTONE is the only mode that averages rather than dropping rows, and a
    // dropped-row downscale of a text page reads as noise at tile size. It
    // needs the brush origin reset, per its own contract.
    _ = w32.SetStretchBltMode(dst_dc, w32.HALFTONE);
    _ = w32.SetBrushOrgEx(dst_dc, 0, 0, null);
    if (w32.StretchBlt(dst_dc, 0, 0, dst_w, dst_h, src_dc, 0, 0, src_w, src_h, w32.SRCCOPY) == 0) {
        return null;
    }

    // The pixels are read by hand as well as blitted - a viewer's fold carries
    // them as its frame (T2460) - so the stretch must have landed in them.
    _ = w32.GdiFlush();
    const px: [*]u8 = @ptrCast(bits orelse return null);
    ok = true;
    return .{ .dib = dst, .w = dst_w, .h = dst_h, .bits = px };
}

/// Decode the image in `stream` (a page's favicon, T4275) into a fresh
/// `size` x `size` 32-bit DIB with PREMULTIPLIED alpha, ready for
/// `AlphaBlend(AC_SRC_ALPHA)`: fitted with its aspect kept, centred, and its
/// corners rounded by `radius` pixels (Mac clips the icon to a 3pt rounded
/// rectangle). The caller owns the DIB and `DeleteObject`s it. Null on any
/// failure - a page whose icon cannot be read keeps the kind glyph.
pub fn decodeIcon(stream: *anyopaque, size: i32, radius: f32) ?w32.HANDLE {
    if (size <= 0) return null;
    if (!ensureStarted()) return null;

    var src: ?*anyopaque = null;
    const create = GdipCreateBitmapFromStream(stream, &src);
    if (create != Ok or src == null) {
        log.warn("favicon decode: GdipCreateBitmapFromStream failed status={}", .{create});
        return null;
    }
    defer _ = GdipDisposeImage(src.?);
    var src_w: u32 = 0;
    var src_h: u32 = 0;
    if (GdipGetImageWidth(src.?, &src_w) != Ok or GdipGetImageHeight(src.?, &src_h) != Ok) return null;
    if (src_w == 0 or src_h == 0) return null;

    // Top-down (negative height), so row 0 of the memory is the top row for
    // both GDI+ and the corner mask below.
    var bits: ?*anyopaque = null;
    const bmi: w32.BITMAPINFO = .{ .bmiHeader = .{ .biWidth = size, .biHeight = -size } };
    const dib = w32.CreateDIBSection(null, &bmi, w32.DIB_RGB_COLORS, &bits, null, 0) orelse return null;
    var ok = false;
    defer if (!ok) {
        _ = w32.DeleteObject(dib);
    };
    const px: [*]u8 = @ptrCast(bits orelse return null);

    var dst: ?*anyopaque = null;
    if (GdipCreateBitmapFromScan0(size, size, size * 4, PixelFormat32bppPARGB, px, &dst) != Ok or dst == null) return null;
    defer _ = GdipDisposeImage(dst.?);
    var g: ?*anyopaque = null;
    if (GdipGetImageGraphicsContext(dst.?, &g) != Ok or g == null) return null;
    {
        defer _ = GdipDeleteGraphics(g.?);
        _ = GdipSetInterpolationMode(g.?, InterpolationModeHighQualityBicubic);
        _ = GdipSetPixelOffsetMode(g.?, PixelOffsetModeHighQuality);
        // Fit, aspect kept, centred: a wide icon is letterboxed, not squashed.
        const sw: f32 = @floatFromInt(src_w);
        const sh: f32 = @floatFromInt(src_h);
        const s: f32 = @floatFromInt(size);
        const k = @min(s / sw, s / sh);
        const w: i32 = @max(1, @as(i32, @intFromFloat(@round(sw * k))));
        const h: i32 = @max(1, @as(i32, @intFromFloat(@round(sh * k))));
        if (GdipDrawImageRectI(g.?, src.?, @divTrunc(size - w, 2), @divTrunc(size - h, 2), w, h) != Ok) return null;
    }

    // The rounded corners: premultiplied, so every channel scales together.
    var y: i32 = 0;
    while (y < size) : (y += 1) {
        var x: i32 = 0;
        while (x < size) : (x += 1) {
            const c = rearrange_header.roundedCoverage(x, y, size, radius);
            if (c >= 1) continue;
            const i: usize = @intCast((y * size + x) * 4);
            for (px[i .. i + 4]) |*b| b.* = @intFromFloat(@round(@as(f32, @floatFromInt(b.*)) * c));
        }
    }
    ok = true;
    return dib;
}
