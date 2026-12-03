//! Hovered-frame capture (T282): the pure half of the debug-only
//! `capture-hover` IPC action — argument parsing, the client/non-client
//! routing decision, the `lparam` point packing, and the pixel transform that
//! turns a `PrintWindow` DIB into something `png_encode` accepts.
//!
//! ## The problem this exists for
//!
//! Every hover FILL in the win32 chrome was unassertable in pixels, and three
//! tasks paid for it separately (T233 split divider, T209 the tab close "×"
//! and the banner chevron, and by extension anything else the design system
//! says must light on hover). The reason is an ORDERING one, not a timing one:
//!
//!   * the acceptance suite runs on a BACKGROUND desktop, where there is no
//!     real cursor, so `TrackMouseEvent` — which watches the real cursor —
//!     makes the OS post `WM_MOUSELEAVE` within a frame of every posted
//!     `WM_MOUSEMOVE`;
//!   * `WM_PAINT` is the LOWEST-priority message in a thread's queue, so the
//!     posted leave is always drained BEFORE the paint the move dirtied.
//!
//! So the hovered frame is never painted at all. T209 measured 300 posted
//! moves in bursts of 25, interleaved with `PrintWindow` captures, and never
//! once caught a lit fill — not on the close "×", not on the "+" that has lit
//! a fill since long before T204. No faster capture wins that race, because it
//! is not a race.
//!
//! ## The fix, and why the guarantee is a guarantee
//!
//! The app does the whole probe itself, inside ONE handler on the GUI thread:
//! hit-test the point, SEND the move (a sent message is a direct call to the
//! window procedure when sender and target share a thread), force the repaint
//! with `RedrawWindow(RDW_UPDATENOW)` (also synchronous), and `PrintWindow`
//! the result. The thread never returns to its message loop between the move
//! and the capture, and a POSTED message is only ever drained by the message
//! loop — so the `WM_MOUSELEAVE` the move armed cannot land in the middle. The
//! ordering is a property of who is on the stack, not of how fast anything is.
//!
//! Nothing has to be un-done afterwards: the leave arrives on the next pump
//! and clears the hover exactly as it does today, so the probe leaves no
//! latched state behind for the next assertion to trip over. That is the whole
//! reason this is a capture rather than a "hold the hover" flag.
//!
//! ## What is pure and what is not
//!
//! Everything in this file is arithmetic and string work, so it asserts in the
//! `-Dapp-runtime=none` lane. The five Win32 calls that make up the actual
//! probe live in `ipc_hover.zig`, which is where the ordering above is
//! sequenced.
const std = @import("std");
const Allocator = std.mem.Allocator;

/// Largest window dimension accepted. A capture allocates `w*h*4` for the DIB
/// plus `w*h*3` for the RGB it becomes; a window reporting more than this is a
/// metric read wrong, not a request.
pub const max_dimension: i32 = 16384;

pub const Error = error{
    /// `--hwnd=` was absent, empty, zero, or not a number.
    BadHwnd,
    /// `--path=` was absent or empty.
    MissingPath,
    /// `--x=`/`--y=` was absent or not a number.
    BadCoord,
    /// Exactly one of `--retitle-target=`/`--retitle=` was given, or the
    /// target was empty (T1576). Half a retitle is refused rather than
    /// guessed at: a probe that silently skipped the title change would
    /// photograph the very frame it exists to rule out.
    BadRetitle,
};

/// A parsed `capture-hover` request.
///
/// `x`/`y` are SCREEN coordinates — the same space `Send-TestMouse` takes and
/// the same math every migrated pixel probe already does with `GetWindowRect`.
/// The conversion to client coordinates happens on the client path only, which
/// is exactly what the harness does, so a caller never has to know which path
/// its point will take.
pub const Request = struct {
    hwnd: usize,
    x: i32,
    y: i32,
    path: []const u8,
    /// Force the CLIENT message even where the window hit-tests the point as
    /// non-client — the server-side twin of `Send-TestMouse -Client`, for a
    /// probe whose subject IS that path.
    client_only: bool = false,
    /// T3981: photograph what DWM COMPOSES (`PW_RENDERFULLCONTENT`) rather than
    /// a GDI repaint. A window on the composition chrome (T3954's default)
    /// draws its desk - the stack strips among it - into a DirectComposition
    /// visual that a flags-0 `PrintWindow` never sees. The composed copy is
    /// asynchronous (T845), so the after-frame is re-read, still without
    /// reaching the message loop, until it has settled: see `composedStep`.
    composed: bool = false,
    /// T1576: a pane (any `+list` identity spelling) whose title is changed
    /// AFTER the move and BEFORE the paint, through the same path a terminal's
    /// OSC title takes. This is the "state X arrives while the pointer is
    /// somewhere" half a hover probe could not hold on its own: a title change
    /// from outside is asynchronous and lands on a different stack, after the
    /// leave has already cleared the hover. Null = no retitle.
    retitle_target: ?[]const u8 = null,
    /// The title to apply to `retitle_target`. May be empty (an empty title is
    /// a title). Set exactly when `retitle_target` is.
    retitle: ?[]const u8 = null,
};

/// Parse the argument vector of a `capture-hover` request.
///
/// Unknown arguments are IGNORED rather than refused, matching every other
/// verb the win32 server handles (see `pane_capture.parse` for why).
pub fn parse(args: ?[]const []const u8) Error!Request {
    var hwnd: ?usize = null;
    var x: ?i32 = null;
    var y: ?i32 = null;
    var path: ?[]const u8 = null;
    var client_only = false;
    var composed = false;
    var retitle_target: ?[]const u8 = null;
    var retitle: ?[]const u8 = null;

    if (args) |list| for (list) |arg| {
        if (drop(arg, "--hwnd=")) |v| {
            hwnd = std.fmt.parseInt(usize, v, 10) catch return Error.BadHwnd;
        } else if (drop(arg, "--x=")) |v| {
            x = std.fmt.parseInt(i32, v, 10) catch return Error.BadCoord;
        } else if (drop(arg, "--y=")) |v| {
            y = std.fmt.parseInt(i32, v, 10) catch return Error.BadCoord;
        } else if (drop(arg, "--path=")) |v| {
            path = v;
        } else if (std.mem.eql(u8, arg, "--client")) {
            client_only = true;
        } else if (std.mem.eql(u8, arg, "--composed")) {
            composed = true;
        } else if (drop(arg, "--retitle-target=")) |v| {
            retitle_target = v;
        } else if (drop(arg, "--retitle=")) |v| {
            retitle = v;
        }
    };

    if ((retitle_target == null) != (retitle == null)) return Error.BadRetitle;
    if (retitle_target) |t| if (t.len == 0) return Error.BadRetitle;

    const h = hwnd orelse return Error.BadHwnd;
    if (h == 0) return Error.BadHwnd;
    const p = path orelse return Error.MissingPath;
    if (p.len == 0) return Error.MissingPath;

    return .{
        .hwnd = h,
        .x = x orelse return Error.BadCoord,
        .y = y orelse return Error.BadCoord,
        .path = p,
        .client_only = client_only,
        .composed = composed,
        .retitle_target = retitle_target,
        .retitle = retitle,
    };
}

/// How often, and for how long, a `--composed` probe re-reads the composed
/// surface after the hovered paint (T3981). DWM picks a commit up on its next
/// frame, so a few frames is the normal wait; the cap is what a probe aimed at
/// dead space (nothing to change) costs before it reports `changed=false`.
pub const composed_poll_ms: u32 = 16;
pub const composed_max_polls: u32 = 60;

pub const ComposedStep = enum { keep_polling, settled, gave_up };

/// One decision of the `--composed` settle loop (T3981), given the frame just
/// read. A frame is SETTLED when it differs from the before-frame (the hover
/// reached what DWM shows) and is byte-identical to the read before it (DWM
/// is not mid-way between two commits - the torn read T835 measured is a
/// frame that differs from both its neighbours). Out of polls, the probe gives
/// up and reports the last frame as it stands, with `changed` saying whether
/// it moved at all, so dead space still answers `changed=false`.
pub fn composedStep(differs_from_before: bool, same_as_previous: bool, polls: u32) ComposedStep {
    if (differs_from_before and same_as_previous) return .settled;
    if (polls >= composed_max_polls) return .gave_up;
    return .keep_polling;
}

fn drop(arg: []const u8, prefix: []const u8) ?[]const u8 {
    if (!std.mem.startsWith(u8, arg, prefix)) return null;
    return arg[prefix.len..];
}

// Hit-test answers this module has to reason about. Duplicated from `win32.zig`
// rather than imported so this file stays OS-free and asserts in the none lane;
// they are ABI constants and cannot drift.
const HTNOWHERE: i32 = 0;
const HTCLIENT: i32 = 1;
const HTTRANSPARENT: i32 = -1;
const HTERROR: i32 = -2;

/// Does a `WM_NCHITTEST` answer mean the NON-CLIENT twin of a mouse message?
///
/// The rule mirrors `Send-TestMouse`'s (T263) exactly, including the three
/// answers that are deliberately NOT converted: `HTNOWHERE`, `HTTRANSPARENT`
/// and `HTERROR` all mean "not me", which is a z-order question this probe
/// does not ask — it aims at the hwnd the caller NAMED.
pub fn isNonClient(code: i32) bool {
    return code != HTCLIENT and code != HTNOWHERE and
        code != HTTRANSPARENT and code != HTERROR;
}

/// Pack a point into a mouse message's `lparam`: x in the low word, y in the
/// high word, both as SIGNED 16-bit.
///
/// The truncation is the point rather than an accident: a window on a monitor
/// left of or above the primary one has negative screen coordinates, and
/// `MAKELPARAM` has always carried them as `i16`. Building the word from the
/// unsigned value instead sets the sign bit of the OTHER field and lands the
/// probe on a coordinate nobody named.
pub fn packPoint(x: i32, y: i32) isize {
    const lo: u32 = @as(u16, @bitCast(@as(i16, @truncate(x))));
    const hi: u32 = @as(u16, @bitCast(@as(i16, @truncate(y))));
    return @as(isize, @as(i32, @bitCast((hi << 16) | lo)));
}

pub const Size = struct { w: u32, h: u32 };

/// The size a capture is taken at: the window's own rect, refused when it is
/// empty (a window mid-layout, or one that has been destroyed under us) or
/// beyond `max_dimension`.
pub fn resolveSize(win_w: i32, win_h: i32) ?Size {
    if (win_w <= 0 or win_h <= 0) return null;
    if (win_w > max_dimension or win_h > max_dimension) return null;
    return .{ .w = @intCast(win_w), .h = @intCast(win_h) };
}

/// Byte length of the 32-bit DIB `PrintWindow` writes for this size.
pub fn dibLen(size: Size) usize {
    return @as(usize, size.w) * @as(usize, size.h) * 4;
}

/// Byte length of the RGB image that DIB becomes.
pub fn rgbLen(size: Size) usize {
    return @as(usize, size.w) * @as(usize, size.h) * 3;
}

/// Convert a TOP-DOWN BGRA DIB into the top-down RGB `png_encode` takes.
///
/// Top-down in and top-down out, unlike `pane_capture.toRgbTopDown`: the DIB
/// section is created with a NEGATIVE height, so `PrintWindow` writes rows in
/// the order the encoder wants and nothing has to flip. The fourth byte is
/// dropped for the reason `screen_capture.crop` and
/// `clipboard_image.normalize` drop theirs — a GDI window grab's alpha is not
/// an alpha anybody wrote, and honouring it turns a good capture into a
/// transparent rectangle.
pub fn toRgb(dst: []u8, src: []const u8, size: Size) error{BadPixels}!void {
    if (dst.len != rgbLen(size) or src.len != dibLen(size)) return error.BadPixels;
    const n: usize = @as(usize, size.w) * @as(usize, size.h);
    var i: usize = 0;
    while (i < n) : (i += 1) {
        const s = i * 4;
        const d = i * 3;
        dst[d + 0] = src[s + 2]; // R
        dst[d + 1] = src[s + 1]; // G
        dst[d + 2] = src[s + 0]; // B
    }
}

/// Where two same-sized BGRA DIBs differ (T4005): the bounding box of every
/// pixel whose COLOUR changed, window-relative, `right`/`bottom` exclusive,
/// plus how many pixels changed. The fourth byte is ignored for the reason
/// `toRgb` drops it: a window grab's alpha is not an alpha anybody wrote, the
/// PNG the caller gets never carries it, and a `changed` that a byte nobody
/// can see flips is a `changed` that means nothing. Null when no colour moved
/// (or the buffers do not match the size, which the caller cannot produce).
///
/// `mask` lists window-relative rects (right/bottom exclusive) whose pixels
/// are not compared at all. A `--composed` probe masks the window's terminal
/// panes: DWM composes their GL content too, and a caret that blinks during
/// the second a dead-space probe polls reads as the hover having painted
/// (T4005: caption-bar's drag band "changed" one 12x26 cell inside the pane).
/// The hover is the window's paint; a pane's frame is its renderer's.
pub const Bounds = struct { left: u32, top: u32, right: u32, bottom: u32, pixels: u64 };
pub const Rect = struct { left: i32, top: i32, right: i32, bottom: i32 };

/// Most panes a probe masks. A window with more (none today) has the rest
/// compared, which can only make `changed` read true more often - the safe
/// direction for every `changed == true` oracle, and named in the log.
pub const max_mask: usize = 64;

pub fn diffBounds(a: []const u8, b: []const u8, size: Size) ?Bounds {
    return diffBoundsMasked(a, b, size, &.{});
}

fn masked(mask: []const Rect, x: u32, y: u32) bool {
    const xi: i64 = x;
    const yi: i64 = y;
    for (mask) |r| {
        if (xi >= r.left and xi < r.right and yi >= r.top and yi < r.bottom) return true;
    }
    return false;
}

pub fn diffBoundsMasked(a: []const u8, b: []const u8, size: Size, mask: []const Rect) ?Bounds {
    if (a.len != dibLen(size) or b.len != dibLen(size)) return null;
    var out: Bounds = .{ .left = size.w, .top = size.h, .right = 0, .bottom = 0, .pixels = 0 };
    var y: u32 = 0;
    while (y < size.h) : (y += 1) {
        const row = @as(usize, y) * @as(usize, size.w) * 4;
        var x: u32 = 0;
        while (x < size.w) : (x += 1) {
            const s = row + @as(usize, x) * 4;
            if (a[s] == b[s] and a[s + 1] == b[s + 1] and a[s + 2] == b[s + 2]) continue;
            if (mask.len > 0 and masked(mask, x, y)) continue;
            out.pixels += 1;
            out.left = @min(out.left, x);
            out.top = @min(out.top, y);
            out.right = @max(out.right, x + 1);
            out.bottom = @max(out.bottom, y + 1);
        }
    }
    return if (out.pixels == 0) null else out;
}

/// Make `after` the frame the screen would actually show (T2896): pixels
/// inside `repainted` (window-relative rects, right/bottom exclusive, clipped
/// to the frame) keep `after`'s colour, and every other pixel takes `before`'s.
///
/// Why: a `PrintWindow` with no flags repaints the WHOLE window into its own
/// surface, so the raw after-frame shows the window's hover STATE whether or
/// not the hover handler ever invalidated the pixels that state changes. On
/// screen, only the invalidated region is repainted, and a handler that forgot
/// its `InvalidateRect` leaves the old pixels up. Compositing the two frames
/// through the region the app really invalidated is what makes a fill
/// assertion able to fail on that bug.
///
/// `scratch` is caller-provided (`dibLen(size)` bytes) so this stays
/// allocation-free and testable. Returns false (and leaves `after` alone) on
/// a size mismatch.
pub fn keepRepainted(
    after: []u8,
    before: []const u8,
    scratch: []u8,
    size: Size,
    repainted: []const Rect,
) bool {
    const len = dibLen(size);
    if (after.len != len or before.len != len or scratch.len != len) return false;
    @memcpy(scratch, before);
    const w: i64 = size.w;
    const h: i64 = size.h;
    for (repainted) |r| {
        const l = std.math.clamp(@as(i64, r.left), 0, w);
        const rt = std.math.clamp(@as(i64, r.right), 0, w);
        const t = std.math.clamp(@as(i64, r.top), 0, h);
        const b = std.math.clamp(@as(i64, r.bottom), 0, h);
        if (rt <= l or b <= t) continue;
        var y = t;
        while (y < b) : (y += 1) {
            const row: usize = @intCast(y * w * 4);
            const s = row + @as(usize, @intCast(l)) * 4;
            const e = row + @as(usize, @intCast(rt)) * 4;
            @memcpy(scratch[s..e], after[s..e]);
        }
    }
    @memcpy(after, scratch);
    return true;
}

/// Allocating form of `toRgb`. Caller frees.
pub fn allocRgb(
    alloc: Allocator,
    src: []const u8,
    size: Size,
) (Allocator.Error || error{BadPixels})![]u8 {
    const dst = try alloc.alloc(u8, rgbLen(size));
    errdefer alloc.free(dst);
    try toRgb(dst, src, size);
    return dst;
}

// -----------------------------------------------------------------------
// Tests (none lane)
// -----------------------------------------------------------------------

test "diffBounds: colour changes box up, alpha-only changes do not count (T4005)" {
    const testing = std.testing;
    const size: Size = .{ .w = 4, .h = 3 };
    var a = [_]u8{0} ** (4 * 3 * 4);
    var b = a;
    try testing.expect(diffBounds(&a, &b, size) == null);
    // Alpha alone: the PNG never carries it, so it is no change.
    b[(1 * 4 + 2) * 4 + 3] = 0xff;
    try testing.expect(diffBounds(&a, &b, size) == null);
    // Two coloured pixels at (1,0) and (3,2).
    b[(0 * 4 + 1) * 4 + 0] = 1;
    b[(2 * 4 + 3) * 4 + 2] = 9;
    const r = diffBounds(&a, &b, size).?;
    try testing.expectEqual(@as(u32, 1), r.left);
    try testing.expectEqual(@as(u32, 0), r.top);
    try testing.expectEqual(@as(u32, 4), r.right);
    try testing.expectEqual(@as(u32, 3), r.bottom);
    try testing.expectEqual(@as(u64, 2), r.pixels);
    // A buffer of the wrong size is not a diff.
    try testing.expect(diffBounds(a[0..4], &b, size) == null);
}

test "diffBoundsMasked: a change inside a masked pane is not a change; one beside it is (T4005)" {
    const testing = std.testing;
    const size: Size = .{ .w = 6, .h = 4 };
    var a = [_]u8{0} ** (6 * 4 * 4);
    var b = a;
    // A "caret" pixel at (3,2), inside a pane at x 2..5, y 1..4.
    b[(2 * 6 + 3) * 4 + 1] = 200;
    const pane = [_]Rect{.{ .left = 2, .top = 1, .right = 5, .bottom = 4 }};
    try testing.expect(diffBoundsMasked(&a, &b, size, &pane) == null);
    try testing.expect(diffBounds(&a, &b, size) != null);
    // The pane's right edge is exclusive: (5,2) is chrome and counts.
    b[(2 * 6 + 5) * 4 + 0] = 7;
    const r = diffBoundsMasked(&a, &b, size, &pane).?;
    try testing.expectEqual(@as(u32, 5), r.left);
    try testing.expectEqual(@as(u32, 6), r.right);
    try testing.expectEqual(@as(u64, 1), r.pixels);
    // A rect hanging off the window (negative origin) still masks what it covers.
    const off = [_]Rect{.{ .left = -10, .top = -10, .right = 6, .bottom = 4 }};
    try testing.expect(diffBoundsMasked(&a, &b, size, &off) == null);
}

test "parse: hwnd, both coordinates and a path are all required" {
    const testing = std.testing;
    try testing.expectError(Error.BadHwnd, parse(null));
    try testing.expectError(Error.BadHwnd, parse(&.{ "--x=1", "--y=2", "--path=a.png" }));
    try testing.expectError(Error.BadHwnd, parse(&.{ "--hwnd=0", "--x=1", "--y=2", "--path=a.png" }));
    try testing.expectError(Error.MissingPath, parse(&.{ "--hwnd=5", "--x=1", "--y=2" }));
    try testing.expectError(Error.MissingPath, parse(&.{ "--hwnd=5", "--x=1", "--y=2", "--path=" }));
    try testing.expectError(Error.BadCoord, parse(&.{ "--hwnd=5", "--y=2", "--path=a.png" }));
    try testing.expectError(Error.BadCoord, parse(&.{ "--hwnd=5", "--x=1", "--path=a.png" }));
}

test "parse: a full request, and negative screen coordinates survive" {
    const testing = std.testing;
    const req = try parse(&.{ "--hwnd=123456", "--x=-1920", "--y=-40", "--path=C:\\t\\a.png" });
    try testing.expectEqual(@as(usize, 123456), req.hwnd);
    try testing.expectEqual(@as(i32, -1920), req.x);
    try testing.expectEqual(@as(i32, -40), req.y);
    try testing.expectEqualStrings("C:\\t\\a.png", req.path);
    try testing.expect(!req.client_only);
}

test "parse: --client forces the client path, and unknown flags are ignored" {
    const testing = std.testing;
    const req = try parse(&.{ "--hwnd=8", "--x=3", "--y=4", "--path=a.png", "--client", "--future=1" });
    try testing.expect(req.client_only);
    try testing.expect(!req.composed);
    try testing.expectEqual(@as(i32, 3), req.x);
}

test "parse: --composed asks for the composed surface (T3981)" {
    const testing = std.testing;
    const req = try parse(&.{ "--hwnd=8", "--x=3", "--y=4", "--path=a.png", "--composed" });
    try testing.expect(req.composed);
    try testing.expect(!req.client_only);
}

test "composedStep: settles only on a changed frame that held for two reads (T3981)" {
    const testing = std.testing;
    // The hover has not reached DWM yet: keep reading.
    try testing.expectEqual(ComposedStep.keep_polling, composedStep(false, true, 1));
    // Changed, but not the same as the read before: mid-commit, read again.
    try testing.expectEqual(ComposedStep.keep_polling, composedStep(true, false, 2));
    // Changed and held: that is the hovered frame.
    try testing.expectEqual(ComposedStep.settled, composedStep(true, true, 3));
    // Settling wins even on the last poll.
    try testing.expectEqual(ComposedStep.settled, composedStep(true, true, composed_max_polls));
    // Dead space never changes: the probe gives up at the cap, not before.
    try testing.expectEqual(ComposedStep.keep_polling, composedStep(false, true, composed_max_polls - 1));
    try testing.expectEqual(ComposedStep.gave_up, composedStep(false, true, composed_max_polls));
}

test "parse: a retitle needs both its target and its text (T1576)" {
    const testing = std.testing;
    try testing.expectError(Error.BadRetitle, parse(&.{ "--hwnd=8", "--x=3", "--y=4", "--path=a.png", "--retitle=wide" }));
    try testing.expectError(Error.BadRetitle, parse(&.{ "--hwnd=8", "--x=3", "--y=4", "--path=a.png", "--retitle-target=p1" }));
    try testing.expectError(Error.BadRetitle, parse(&.{ "--hwnd=8", "--x=3", "--y=4", "--path=a.png", "--retitle-target=", "--retitle=wide" }));

    const none = try parse(&.{ "--hwnd=8", "--x=3", "--y=4", "--path=a.png" });
    try testing.expectEqual(@as(?[]const u8, null), none.retitle_target);
    try testing.expectEqual(@as(?[]const u8, null), none.retitle);

    const both = try parse(&.{ "--hwnd=8", "--x=3", "--y=4", "--path=a.png", "--retitle-target=p1", "--retitle=a wider title" });
    try testing.expectEqualStrings("p1", both.retitle_target.?);
    try testing.expectEqualStrings("a wider title", both.retitle.?);

    // An empty title is a title, not a missing one.
    const empty = try parse(&.{ "--hwnd=8", "--x=3", "--y=4", "--path=a.png", "--retitle-target=p1", "--retitle=" });
    try testing.expectEqualStrings("", empty.retitle.?);
}

test "parse: a nonsense number is refused, not clamped" {
    const testing = std.testing;
    try testing.expectError(Error.BadHwnd, parse(&.{ "--hwnd=nope", "--x=1", "--y=2", "--path=a.png" }));
    try testing.expectError(Error.BadCoord, parse(&.{ "--hwnd=8", "--x=1.5", "--y=2", "--path=a.png" }));
}

test "isNonClient: the three not-me answers keep the client delivery" {
    const testing = std.testing;
    try testing.expect(!isNonClient(HTCLIENT));
    try testing.expect(!isNonClient(HTNOWHERE));
    try testing.expect(!isNonClient(HTTRANSPARENT));
    try testing.expect(!isNonClient(HTERROR));
    try testing.expect(isNonClient(2)); // HTCAPTION
    try testing.expect(isNonClient(8)); // HTMINBUTTON
    try testing.expect(isNonClient(20)); // HTCLOSE
}

test "packPoint: fields are 16-bit and negatives do not bleed across" {
    const testing = std.testing;
    try testing.expectEqual(@as(isize, 0x0004_0003), packPoint(3, 4));
    // -1 in the low word must leave the high word alone.
    try testing.expectEqual(@as(isize, 0x0002_FFFF), packPoint(-1, 2));
    // ...and a negative y must not spill into x.
    const p = packPoint(7, -1);
    try testing.expectEqual(@as(u16, 7), @as(u16, @truncate(@as(usize, @bitCast(p)))));
    try testing.expectEqual(@as(i16, -1), @as(i16, @bitCast(@as(u16, @truncate(@as(usize, @bitCast(p)) >> 16)))));
}

test "resolveSize: an empty or absurd window has no capture" {
    const testing = std.testing;
    try testing.expectEqual(@as(?Size, null), resolveSize(0, 100));
    try testing.expectEqual(@as(?Size, null), resolveSize(100, 0));
    try testing.expectEqual(@as(?Size, null), resolveSize(-5, 100));
    try testing.expectEqual(@as(?Size, null), resolveSize(100, max_dimension + 1));
    const s = resolveSize(800, 600).?;
    try testing.expectEqual(@as(u32, 800), s.w);
    try testing.expectEqual(@as(u32, 600), s.h);
}

test "toRgb: BGRA becomes RGB with the row order kept" {
    const testing = std.testing;
    const size: Size = .{ .w = 2, .h = 2 };
    // Row 0: red, green. Row 1: blue, white. BGRA, top-down.
    const src = [_]u8{
        0,   0,   255, 255, 0,   255, 0,   255,
        255, 0,   0,   255, 255, 255, 255, 255,
    };
    var dst: [12]u8 = undefined;
    try toRgb(&dst, &src, size);
    try testing.expectEqualSlices(u8, &.{
        255, 0,   0,   0,   255, 0,
        0,   0,   255, 255, 255, 255,
    }, &dst);
}

test "toRgb: a short buffer is refused rather than partially filled" {
    const testing = std.testing;
    const size: Size = .{ .w = 2, .h = 2 };
    var dst: [12]u8 = undefined;
    const short = [_]u8{0} ** 8;
    try testing.expectError(error.BadPixels, toRgb(&dst, &short, size));
    var small: [6]u8 = undefined;
    const full = [_]u8{0} ** 16;
    try testing.expectError(error.BadPixels, toRgb(&small, &full, size));
}

test "keepRepainted: only the repainted rects keep the after-frame" {
    const testing = std.testing;
    const size: Size = .{ .w = 4, .h = 3 };
    var before: [4 * 3 * 4]u8 = @splat(1);
    var after: [4 * 3 * 4]u8 = @splat(9);
    var scratch: [4 * 3 * 4]u8 = undefined;
    // One 2x1 rect at (1,1), plus one that spills off the right/bottom edge
    // and one that is empty after clipping.
    try testing.expect(keepRepainted(&after, &before, &scratch, size, &.{
        .{ .left = 1, .top = 1, .right = 3, .bottom = 2 },
        .{ .left = 3, .top = 2, .right = 99, .bottom = 99 },
        .{ .left = -5, .top = 0, .right = 0, .bottom = 3 },
    }));
    var y: usize = 0;
    while (y < 3) : (y += 1) {
        var x: usize = 0;
        while (x < 4) : (x += 1) {
            const inside = (y == 1 and (x == 1 or x == 2)) or (y == 2 and x == 3);
            const s = (y * 4 + x) * 4;
            try testing.expectEqual(@as(u8, if (inside) 9 else 1), after[s]);
            try testing.expectEqual(@as(u8, if (inside) 9 else 1), after[s + 3]);
        }
    }
}

test "keepRepainted: nothing repainted reads as the before-frame, a bad size is refused" {
    const testing = std.testing;
    const size: Size = .{ .w = 2, .h = 2 };
    var before: [16]u8 = @splat(1);
    var after: [16]u8 = @splat(9);
    var scratch: [16]u8 = undefined;
    try testing.expect(keepRepainted(&after, &before, &scratch, size, &.{}));
    try testing.expect(diffBounds(&before, &after, size) == null);

    var short: [12]u8 = @splat(9);
    try testing.expect(!keepRepainted(&short, &before, &scratch, size, &.{}));
    try testing.expectEqual(@as(u8, 9), short[0]);
}
