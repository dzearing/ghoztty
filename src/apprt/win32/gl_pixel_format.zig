//! The terminal pane's OpenGL pixel format (T2981).
//!
//! One request and one pick, taken by every window that ever holds a pane's GL
//! context: the 1x1 helper a pane renders on, the pane window itself on the
//! SwapBuffers fallback, and the window presenter (T2610) - which must carry
//! the same format so its context and the panes' can share one group. The
//! pick is deterministic for a given driver, so they all land on one format.
//!
//! It asks for colour and alpha and nothing else. The renderer draws into its
//! own offscreen renderbuffer and blits colour only; it never enables a depth
//! or stencil test or clears either buffer. Asking for a 24-bit depth and an
//! 8-bit stencil buffer (as this did until T2981) cost nothing on the default
//! composition path, where the format sits on a 1x1 helper window, but on the
//! SwapBuffers fallback - no WGL_NV_DX_interop2: Mesa, some Intel and AMD
//! drivers, Remote Desktop - every pane carried a pane-sized D24S8 buffer,
//! about 5 MB at 1400x900, on exactly the machines with the least video
//! memory to spare.
//!
//! Asking for zero is not enough on its own: `ChoosePixelFormat` treats the
//! sizes as a preference, and this box's NVIDIA driver answers a zero-depth
//! request with a depth-24 format anyway (format 10 of 308 on 2026-12-03;
//! format 14 is the same one with depth 0). So `choose` takes the driver's
//! pick and then looks for that SAME format without the depth and stencil
//! buffers - identical in every other field, accumulation included, so
//! nothing else about how the pane presents can change. A driver that has no
//! such twin keeps its own pick, which is no worse than the D24S8 the pane
//! asked for before.

const std = @import("std");
const builtin = @import("builtin");
const w32 = @import("win32.zig");
const gl_loader = @import("../../renderer/gl_loader.zig");

const log = std.log.scoped(.gl_pixel_format);

/// The pane pixel format request.
pub fn descriptor() w32.PIXELFORMATDESCRIPTOR {
    return std.mem.zeroInit(w32.PIXELFORMATDESCRIPTOR, .{
        .nSize = @sizeOf(w32.PIXELFORMATDESCRIPTOR),
        .nVersion = 1,
        .dwFlags = w32.PFD_DRAW_TO_WINDOW | w32.PFD_SUPPORT_OPENGL | w32.PFD_DOUBLEBUFFER | w32.PFD_SUPPORT_COMPOSITION,
        .iPixelType = w32.PFD_TYPE_RGBA,
        .cColorBits = 32,
        .cAlphaBits = 8,
        .cDepthBits = 0,
        .cStencilBits = 0,
        .iLayerType = 0, // PFD_MAIN_PLANE
    });
}

/// True when `cand` carries no depth or stencil buffer and is otherwise the
/// same format as `pick`: every flag, the colour and alpha layout, the
/// accumulation fields, aux buffers and layer. (NVIDIA lists a 64-bit
/// accumulation field on every window format it offers; it is the pick's
/// already, so keeping it equal changes nothing.) Pure, so the rule is
/// unit-tested on descriptors rather than on whichever driver the box has.
pub fn isLeanTwin(pick: w32.PIXELFORMATDESCRIPTOR, cand: w32.PIXELFORMATDESCRIPTOR) bool {
    if (cand.cDepthBits != 0 or cand.cStencilBits != 0) return false;
    var a = pick;
    var b = cand;
    a.cDepthBits = 0;
    a.cStencilBits = 0;
    return std.mem.eql(u8, std.mem.asBytes(&a), std.mem.asBytes(&b));
}

/// Pick the pane's pixel format on `hdc`: the driver's choice for
/// `descriptor()`, swapped for its lean twin when the driver has one.
/// Returns 0 when the driver offers nothing at all.
pub fn choose(api: *const gl_loader.Api, hdc: w32.HDC, pfd: *const w32.PIXELFORMATDESCRIPTOR) i32 {
    const picked = api.choosePixelFormat(@ptrCast(hdc), pfd);
    if (picked == 0) return 0;
    const describe = api.describePixelFormat orelse return picked;

    const size: u32 = @sizeOf(w32.PIXELFORMATDESCRIPTOR);
    var pick: w32.PIXELFORMATDESCRIPTOR = undefined;
    const count = describe(@ptrCast(hdc), picked, size, &pick);
    if (count <= 0) return picked;
    if (pick.cDepthBits == 0 and pick.cStencilBits == 0) return picked;

    var i: i32 = 1;
    while (i <= count) : (i += 1) {
        if (i == picked) continue;
        var cand: w32.PIXELFORMATDESCRIPTOR = undefined;
        if (describe(@ptrCast(hdc), i, size, &cand) == 0) continue;
        if (isLeanTwin(pick, cand)) {
            logOnce(picked, pick, i);
            return i;
        }
    }
    logOnce(picked, pick, 0);
    return picked;
}

/// The pick `choose` made, kept for every later window (T4506).
///
/// `choose` is not cheap for the driver: `ChoosePixelFormat` describes every
/// format the driver offers (308 on this box's NVIDIA driver), and the lean
/// twin search describes them all again, so one pane cost the GUI thread
/// about 600 entries into `nvoglv64` - each of which runs the driver's own
/// pass over its worker threads (`GetExitCodeThread`). Both crash dumps of
/// T4506 catch the GUI thread inside exactly that pass while a driver worker
/// faults in `DrvPresentBuffers`, so every entry is another roll of a race
/// that lives in the driver. The pick is the same for every window on the
/// adapter, so after the first one a window costs one `DescribePixelFormat`
/// (to check the cached format is still that format on this DC) instead of
/// ~600. A DC on which it differs - another adapter, a driver swap, a
/// different implementation - falls back to a full `choose`, and that answer
/// becomes the cache.
const Cached = struct {
    /// Which implementation picked it: `implKey`. Not the `Api` pointer,
    /// which stays the same when the loader swaps to the Mesa fallback.
    impl: usize = 0,
    format: i32 = 0,
    desc: w32.PIXELFORMATDESCRIPTOR = std.mem.zeroes(w32.PIXELFORMATDESCRIPTOR),
};

var cache_mutex: std.Thread.Mutex = .{};
var cache: Cached = .{};
/// Full picks `chooseCached` has made; read by the tests to tell a hit from a miss.
var full_picks: u32 = 0;

/// True when `cached` may be reused for `api`, given what describing the
/// cached format on the new DC returned (`null`: the describe failed). Pure,
/// so the rule is unit-tested without a driver.
pub fn reusable(cached: Cached, impl: usize, got: ?w32.PIXELFORMATDESCRIPTOR) bool {
    if (cached.format == 0 or cached.impl != impl) return false;
    const g = got orelse return false;
    return std.mem.eql(u8, std.mem.asBytes(&cached.desc), std.mem.asBytes(&g));
}

/// `choose`, remembered (T4506): the first call per implementation picks,
/// later calls check the pick with one describe and reuse it. An
/// implementation with no `DescribePixelFormat` cannot be checked, so it is
/// never cached and always takes the full `choose`.
pub fn chooseCached(api: *const gl_loader.Api, hdc: w32.HDC, pfd: *const w32.PIXELFORMATDESCRIPTOR) i32 {
    const describe = api.describePixelFormat orelse return choose(api, hdc, pfd);
    const size: u32 = @sizeOf(w32.PIXELFORMATDESCRIPTOR);

    const impl = implKey(api);

    cache_mutex.lock();
    defer cache_mutex.unlock();

    if (cache.format != 0 and cache.impl == impl) {
        var got: w32.PIXELFORMATDESCRIPTOR = undefined;
        const ok = describe(@ptrCast(hdc), cache.format, size, &got) != 0;
        if (reusable(cache, impl, if (ok) got else null)) return cache.format;
    }

    full_picks += 1;
    const picked = choose(api, hdc, pfd);
    if (picked == 0) return 0;
    var desc: w32.PIXELFORMATDESCRIPTOR = undefined;
    if (describe(@ptrCast(hdc), picked, size, &desc) != 0) {
        cache = .{ .impl = impl, .format = picked, .desc = desc };
    }
    return picked;
}

/// The implementation an `Api` speaks for: its `ChoosePixelFormat`, which is
/// gdi32's for the system ICD and the module's own for a standalone fallback.
fn implKey(api: *const gl_loader.Api) usize {
    return @intFromPtr(api.choosePixelFormat);
}

var logged = std.atomic.Value(bool).init(false);

fn logOnce(picked: i32, pick: w32.PIXELFORMATDESCRIPTOR, lean: i32) void {
    if (logged.swap(true, .acq_rel)) return;
    if (lean != 0) {
        log.info("pane pixel format: driver picked {} (depth {} stencil {}); using its twin {} with neither (T2981)", .{ picked, pick.cDepthBits, pick.cStencilBits, lean });
    } else {
        log.info("pane pixel format: driver picked {} (depth {} stencil {}) and offers no twin without them; keeping it (T2981)", .{ picked, pick.cDepthBits, pick.cStencilBits });
    }
}

fn testFormat(depth: u8, stencil: u8) w32.PIXELFORMATDESCRIPTOR {
    var f = descriptor();
    f.dwFlags |= 0x8000; // PFD_SWAP_EXCHANGE, as a driver reports it
    f.cRedBits = 8;
    f.cRedShift = 16;
    f.cGreenBits = 8;
    f.cGreenShift = 8;
    f.cBlueBits = 8;
    f.cDepthBits = depth;
    f.cStencilBits = stencil;
    return f;
}

test "the pane pixel format asks for no depth or stencil buffer (T2981)" {
    const pfd = descriptor();
    try std.testing.expectEqual(@as(u8, 0), pfd.cDepthBits);
    try std.testing.expectEqual(@as(u8, 0), pfd.cStencilBits);
    try std.testing.expectEqual(@as(u8, 32), pfd.cColorBits);
    try std.testing.expectEqual(@as(u8, 8), pfd.cAlphaBits);
    try std.testing.expect(pfd.dwFlags & w32.PFD_DOUBLEBUFFER != 0);
}

test "isLeanTwin takes the same format without depth/stencil and nothing else (T2981)" {
    const pick = testFormat(24, 8);
    // The twin: identical but for depth and stencil.
    try std.testing.expect(isLeanTwin(pick, testFormat(0, 0)));
    // Still carries one of the buffers.
    try std.testing.expect(!isLeanTwin(pick, testFormat(24, 0)));
    try std.testing.expect(!isLeanTwin(pick, testFormat(0, 8)));
    // Gaining an accumulation buffer the pick did not have is a different
    // format, not a twin.
    var accum = testFormat(0, 0);
    accum.cAccumBits = 64;
    try std.testing.expect(!isLeanTwin(pick, accum));
    // A different swap method, alpha, colour layout or flag set is a
    // different format, not a twin.
    var swap = testFormat(0, 0);
    swap.dwFlags &= ~@as(u32, 0x8000);
    try std.testing.expect(!isLeanTwin(pick, swap));
    var no_alpha = testFormat(0, 0);
    no_alpha.cAlphaBits = 0;
    try std.testing.expect(!isLeanTwin(pick, no_alpha));
    var bgr = testFormat(0, 0);
    bgr.cRedShift = 0;
    try std.testing.expect(!isLeanTwin(pick, bgr));
    var gdi = testFormat(0, 0);
    gdi.dwFlags |= 0x40; // PFD_GENERIC_FORMAT
    try std.testing.expect(!isLeanTwin(pick, gdi));
    // NVIDIA's shape (format 10 -> 14 on this box): the pick carries a 64-bit
    // accumulation field, and its twin keeps it.
    var accum_pick = testFormat(24, 0);
    accum_pick.cAccumBits = 64;
    accum_pick.cAccumRedBits = 16;
    var accum_twin = testFormat(0, 0);
    accum_twin.cAccumBits = 64;
    accum_twin.cAccumRedBits = 16;
    try std.testing.expect(isLeanTwin(accum_pick, accum_twin));
    // ... and the twin must not drop it either: that is a different format.
    try std.testing.expect(!isLeanTwin(accum_pick, testFormat(0, 0)));
}

test "a cached pixel format is reused only on the same implementation and the same format (T4506)" {
    const api_a: usize = 0x1000;
    const api_b: usize = 0x2000;
    const desc = testFormat(0, 0);
    const cached: Cached = .{ .impl = api_a, .format = 14, .desc = desc };
    // Same implementation, the format describes the same on the new DC.
    try std.testing.expect(reusable(cached, api_a, desc));
    // The describe failed on the new DC: pick again.
    try std.testing.expect(!reusable(cached, api_a, null));
    // The index names a different format there (another adapter or driver).
    try std.testing.expect(!reusable(cached, api_a, testFormat(24, 8)));
    // A different implementation (the Mesa fallback) never reuses it.
    try std.testing.expect(!reusable(cached, api_b, desc));
    // Nothing cached yet.
    try std.testing.expect(!reusable(.{}, api_a, desc));
}

test "the driver's pick for the pane pixel format has no depth or stencil buffer (T2981)" {
    if (comptime builtin.os.tag != .windows) return error.SkipZigTest;

    // A hidden window, never shown, so the test takes no focus.
    const class = std.unicode.utf8ToUtf16LeStringLiteral("STATIC");
    const title = std.unicode.utf8ToUtf16LeStringLiteral("");
    const hwnd = w32.CreateWindowExW(
        0,
        class,
        title,
        w32.WS_POPUP,
        0,
        0,
        16,
        16,
        null,
        null,
        w32.GetModuleHandleW(null),
        null,
    ) orelse return error.SkipZigTest;
    defer _ = w32.DestroyWindow(hwnd);
    const hdc = w32.GetDC(hwnd) orelse return error.SkipZigTest;
    defer _ = w32.ReleaseDC(hwnd, hdc);

    // No OpenGL at all (a stripped-down Server Core) is a skip, not a fail.
    const api = gl_loader.active();
    const pfd = descriptor();
    const format = choose(api, hdc, &pfd);
    if (format == 0) return error.SkipZigTest;
    const describe = api.describePixelFormat orelse return error.SkipZigTest;

    var got: w32.PIXELFORMATDESCRIPTOR = undefined;
    if (describe(@ptrCast(hdc), format, @sizeOf(w32.PIXELFORMATDESCRIPTOR), &got) == 0)
        return error.SkipZigTest;

    // GDI Generic (Remote Desktop, no driver) offers only depth-carrying
    // formats; the renderer refuses that implementation anyway, so it is a
    // skip here rather than a red.
    if (got.dwFlags & PFD_GENERIC_FORMAT != 0 and got.dwFlags & PFD_GENERIC_ACCELERATED == 0)
        return error.SkipZigTest;

    try std.testing.expectEqual(@as(u8, 0), got.cDepthBits);
    try std.testing.expectEqual(@as(u8, 0), got.cStencilBits);
    try std.testing.expect(got.cColorBits >= 24);
    try std.testing.expectEqual(@as(u8, 8), got.cAlphaBits);
    try std.testing.expect(got.dwFlags & w32.PFD_SUPPORT_OPENGL != 0);
    try std.testing.expect(got.dwFlags & w32.PFD_DOUBLEBUFFER != 0);
    try std.testing.expect(got.dwFlags & w32.PFD_DRAW_TO_WINDOW != 0);

    // And the GL context still comes up on it.
    if (api.setPixelFormat(@ptrCast(hdc), format, &pfd) == 0) return error.SetPixelFormatFailed;
    const ctx = api.createContext(@ptrCast(hdc)) orelse return error.CreateContextFailed;
    defer _ = api.deleteContext(ctx);
}

const PFD_GENERIC_FORMAT: u32 = 0x40;
const PFD_GENERIC_ACCELERATED: u32 = 0x1000;

fn hiddenTestWindow() ?w32.HWND {
    // Hidden and never shown, so the test takes no focus.
    return w32.CreateWindowExW(
        0,
        std.unicode.utf8ToUtf16LeStringLiteral("STATIC"),
        std.unicode.utf8ToUtf16LeStringLiteral(""),
        w32.WS_POPUP,
        0,
        0,
        16,
        16,
        null,
        null,
        w32.GetModuleHandleW(null),
        null,
    );
}

test "a second window reuses the first window's pixel format pick (T4506)" {
    if (comptime builtin.os.tag != .windows) return error.SkipZigTest;

    const api = gl_loader.active();
    if (api.describePixelFormat == null) return error.SkipZigTest;
    const pfd = descriptor();

    const first = hiddenTestWindow() orelse return error.SkipZigTest;
    defer _ = w32.DestroyWindow(first);
    const first_dc = w32.GetDC(first) orelse return error.SkipZigTest;
    defer _ = w32.ReleaseDC(first, first_dc);
    const picked = chooseCached(api, first_dc, &pfd);
    if (picked == 0) return error.SkipZigTest;

    // The full pick is what got cached.
    try std.testing.expectEqual(choose(api, first_dc, &pfd), picked);
    try std.testing.expectEqual(picked, cache.format);
    try std.testing.expectEqual(implKey(api), cache.impl);

    // Another window on the same adapter answers from the cache, with the
    // same format the full pick gives it.
    const second = hiddenTestWindow() orelse return error.SkipZigTest;
    defer _ = w32.DestroyWindow(second);
    const second_dc = w32.GetDC(second) orelse return error.SkipZigTest;
    defer _ = w32.ReleaseDC(second, second_dc);
    const picks_before = full_picks;
    try std.testing.expectEqual(choose(api, second_dc, &pfd), chooseCached(api, second_dc, &pfd));
    try std.testing.expectEqual(picks_before, full_picks);
    try std.testing.expectEqual(picked, cache.format);
}
