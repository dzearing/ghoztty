//! A minimized strip's close button (T4533, Mac f679433763 `PaneStackTabFace`
//! `closeFrame` + `PaneHeaderCloseButton`): every tucked pane's strip wears
//! the pane header's own close button - at the top of a vertical blade, at the
//! right end of a horizontal strip, centred in a peek-sided square there
//! (`pane_stack_strip.closeRect`), always showing.
//!
//! - A press on it closes that pane where it is, on the header's close path
//!   (`paneHeaderClose`: the "Close Terminal?" for a running process, undo,
//!   session teardown). The strip is never brought out first and the caret
//!   stays where it is (`closeSplitPane` moves the caret only when the
//!   closed pane had it, T4534).
//! - The press is the button's: it neither brings the pane out nor starts a
//!   strip drag (`window_wndproc` asks `closeAt` before the strip).
//! - The strip's name stops before it (`pane_stack_strip.labelSpan`).
//!
//! A screen reader finds it too (T4537): the strip's UI Automation element
//! (`strip_uia_provider`) has it as its one child, a Button named like Mac's
//! (`strip_uia.closeName`) whose Invoke posts `WM_APP_STRIP_CLOSE_INVOKE` back
//! to the message loop, where `invokeFromUia` presses it as a click does.
//!
//! It is the shared chrome button (T4559): the GDI fallback paints it with
//! `chrome_button_paint.paint` (`paintGdi`), and the desk, which lays names
//! into its picture from cached coverage (T2871, `layDeskStripNames`), lays
//! the button the same way (`lay`) - its glyph and hover fill drawn once by
//! `chrome_button_paint.coverage` and blended in the component's own colours
//! for the strip's face. Neither path picks a colour, a radius or a size.

const std = @import("std");
const builtin = @import("builtin");
const w32 = @import("win32.zig");
const Window = @import("Window.zig");
const PaneView = @import("PaneView.zig");
const pane_stack_strip = @import("pane_stack_strip.zig");
const strip_label = @import("strip_label.zig");
const icon_button = @import("icon_button.zig");
const chrome_button = @import("chrome_button.zig");
const chrome_button_paint = @import("chrome_button_paint.zig");
const color_math = @import("color_math.zig");
const window_gutters_strips = @import("window_gutters_strips.zig");
const strip_uia = @import("strip_uia.zig");

const TuckedStrip = window_gutters_strips.TuckedStrip;
const Rgb = color_math.Rgb;
const log = std.log.scoped(.win32_strip_close);

const Logged = struct { view: usize = 0, key: u64 = 0 };

/// The window's close-button state: which strip's button is hovered, and the
/// button's glyph and hover fill as coverage, drawn once at `side` pixels.
pub const State = struct {
    /// The tucked pane whose close button the pointer is over. Compared,
    /// never dereferenced.
    hover: ?*PaneView = null,
    glyph: []u32 = &.{},
    fill: []u32 = &.{},
    side: i32 = 0,
    /// The buttons last logged for the acceptance oracle (`noteLaid`), by
    /// pane, so a repaint that moves nothing logs nothing.
    logged: [16]Logged = [_]Logged{.{}} ** 16,
    logged_next: usize = 0,

    pub fn deinit(self: *State, alloc: std.mem.Allocator) void {
        if (self.glyph.len > 0) alloc.free(self.glyph);
        if (self.fill.len > 0) alloc.free(self.fill);
        self.glyph = &.{};
        self.fill = &.{};
        self.side = 0;
    }
};

/// The close button of the strip at rest that is `view`'s, in window pixels.
fn buttonOf(s: TuckedStrip, scale: f32) ?pane_stack_strip.Rect {
    if (s.glide != null) return null;
    return pane_stack_strip.closeRect(s.label, s.axis, scale);
}

fn contains(r: pane_stack_strip.Rect, x: i32, y: i32) bool {
    return x >= r.left and x < r.right and y >= r.top and y < r.bottom;
}

/// A screen reader invoked a strip's close button (T4537): lParam is the pane,
/// by address. Posted from inside a UI Automation call, so the press runs from
/// the message loop, as a click's does.
pub const WM_APP_STRIP_CLOSE_INVOKE: u32 = w32.WM_APP + 62;

/// The close button of strip `s` in screen pixels, for the strip's UI
/// Automation element (`Window.uiaStrips`); null where it lays none.
pub fn screenRect(hwnd: w32.HWND, s: TuckedStrip, scale: f32) ?strip_uia.Rect {
    const r = buttonOf(s, scale) orelse return null;
    var tl: w32.POINT = .{ .x = r.left, .y = r.top };
    var br: w32.POINT = .{ .x = r.right, .y = r.bottom };
    _ = w32.ClientToScreen(hwnd, &tl);
    _ = w32.ClientToScreen(hwnd, &br);
    return .{ .left = tl.x, .top = tl.y, .right = br.x, .bottom = br.y };
}

/// The accessible name of strip `view_addr`'s close button, or null when it is
/// not a strip on show any more.
pub fn uiaName(win: *Window, view_addr: usize) ?[]const u8 {
    const view = win.uiaStripView(view_addr) orelse return null;
    return strip_uia.closeName(win.paneTabCount(view));
}

/// A screen reader invoked strip `view_addr`'s close button: post it back to
/// the message loop. False when the window cannot take it.
pub fn uiaInvoke(win: *Window, view_addr: usize) bool {
    const hwnd = win.hwnd orelse return false;
    return w32.PostMessageW(hwnd, WM_APP_STRIP_CLOSE_INVOKE, 0, @bitCast(view_addr)) != 0;
}

/// `WM_APP_STRIP_CLOSE_INVOKE`: press the close button of strip `view_addr`,
/// if it is still a strip - the layout may have moved on since the ask. May
/// free the pane and the window: nothing after.
pub fn invokeFromUia(win: *Window, view_addr: usize) void {
    const view = win.uiaStripView(view_addr) orelse {
        log.info("strip close invoke from UI Automation ignored: no longer a tucked strip", .{});
        return;
    };
    log.info("strip close invoked from UI Automation", .{});
    press(win, view);
}

/// The tucked pane whose close button is under window point (x, y): only the
/// strip on top there (`stackStripAt`), so a button under the strip in front
/// of it is never pressed through it.
pub fn closeAt(win: *Window, x: i32, y: i32) ?*PaneView {
    const view = win.stackStripAt(x, y) orelse return null;
    var strips: [Window.MAX_DRAG_NODES]TuckedStrip = undefined;
    const n = win.tuckedStrips(&strips);
    for (strips[0..n]) |s| {
        if (s.view != view) continue;
        const r = buttonOf(s, win.scale) orelse return null;
        return if (contains(r, x, y)) view else null;
    }
    return null;
}

/// A press on a strip's close button: close that pane where it is, on the
/// pane header's close path. May free the pane and the window: nothing after.
pub fn press(win: *Window, view: *PaneView) void {
    log.info("strip close pressed", .{});
    win.strip_close.hover = null;
    win.paneHeaderClose(view);
}

/// Light the hovered strip's close button, repainting when it changes.
pub fn setHover(win: *Window, view: ?*PaneView) void {
    if (win.strip_close.hover == view) return;
    win.strip_close.hover = view;
    if (win.hwnd) |h| _ = w32.InvalidateRect(h, null, 0);
}

fn stateOf(win: *Window, s: TuckedStrip) chrome_button.State {
    return if (win.strip_close.hover == s.view) .hover else .normal;
}

/// The GDI fallback (`paintStripBandsAndNames`): the shared button, on the
/// strip's face `base`.
pub fn paintGdi(win: *Window, hdc: w32.HDC, s: TuckedStrip, base: Rgb) void {
    const r = buttonOf(s, win.scale) orelse return;
    noteLaid(win, s, r);
    chrome_button_paint.paint(hdc, win.scale, toIcon(r), .close, .{
        .state = stateOf(win, s),
        .surface = .{ .color = base },
    });
}

fn toIcon(r: pane_stack_strip.Rect) icon_button.Rect {
    return .{ .left = r.left, .top = r.top, .right = r.right, .bottom = r.bottom };
}

/// The desk's pixel path (`layDeskStripNames`): the button's hover fill and
/// glyph laid into the desk picture `px` (`w` x `h`, its top-left at window
/// `origin`), inside `clip`, from coverage drawn once, in the shared button's
/// colours on the strip's face `base`.
pub fn lay(win: *Window, px: []u32, w: i32, h: i32, origin_x: i32, origin_y: i32, clip: []const strip_label.Rect, s: TuckedStrip, base: Rgb) void {
    const r = buttonOf(s, win.scale) orelse return;
    noteLaid(win, s, r);
    const side = r.right - r.left;
    if (!ensureCoverage(win, side)) return;
    const st = &win.strip_close;
    const x = r.left - origin_x;
    const y = r.top - origin_y;
    if (icon_button.lightsFill(.close)) {
        if (chrome_button.fillColor(base, stateOf(win, s))) |fill|
            strip_label.blend(px, w, h, st.fill, side, side, x, y, clip, fill);
    }
    strip_label.blend(px, w, h, st.glyph, side, side, x, y, clip, chrome_button.inkOn(base));
}

/// Draw the button's glyph and hover fill white on black at `side` pixels,
/// kept as coverage; a no-op while they are current.
fn ensureCoverage(win: *Window, side: i32) bool {
    const st = &win.strip_close;
    if (st.side == side and st.glyph.len > 0) return true;
    if (side <= 0) return false;
    const alloc = win.app.core_app.alloc;
    st.deinit(alloc);
    const dc = win.stripLabelDc() orelse return false;
    const count: usize = @intCast(side * side);
    const glyph = alloc.alloc(u32, count) catch return false;
    const fill = alloc.alloc(u32, count) catch {
        alloc.free(glyph);
        return false;
    };
    const box: icon_button.Rect = .{ .left = 0, .top = 0, .right = side, .bottom = side };
    const ok = drawCoverage(dc, side, glyph, win.scale, box, .close) and
        drawCoverage(dc, side, fill, win.scale, box, null);
    if (!ok) {
        alloc.free(glyph);
        alloc.free(fill);
        return false;
    }
    st.glyph = glyph;
    st.fill = fill;
    st.side = side;
    return true;
}

fn drawCoverage(
    dc: w32.HDC,
    side: i32,
    out: []u32,
    scale: f32,
    box: icon_button.Rect,
    glyph: ?icon_button.Glyph,
) bool {
    var bits: ?*anyopaque = null;
    const bmi = w32.BITMAPINFO{ .bmiHeader = .{
        .biWidth = side,
        .biHeight = -side, // top-down
        .biPlanes = 1,
        .biBitCount = 32,
        .biCompression = w32.BI_RGB,
    } };
    const bmp = w32.CreateDIBSection(dc, &bmi, w32.DIB_RGB_COLORS, &bits, null, 0) orelse return false;
    defer _ = w32.DeleteObject(bmp);
    const raw = bits orelse return false;
    const src: [*]u32 = @ptrCast(@alignCast(raw));
    const old_bmp = w32.SelectObject(dc, bmp);
    defer _ = w32.SelectObject(dc, old_bmp);
    @memset(src[0..out.len], 0);
    chrome_button_paint.coverage(dc, scale, box, .standard, glyph);
    _ = w32.GdiFlush();
    for (out, src[0..out.len]) |*d, v| d.* = v & 0xFFFFFF;
    return true;
}

/// The acceptance oracle (`strip-close.ps1`): a strip's close button as laid,
/// in window client pixels, with its pane's window - logged when it first
/// paints and whenever it moves. Debug builds only.
fn noteLaid(win: *Window, s: TuckedStrip, r: pane_stack_strip.Rect) void {
    if (comptime builtin.mode != .Debug) return;
    const st = &win.strip_close;
    const view = @intFromPtr(s.view);
    var key: u64 = 0;
    inline for (.{ r.left, r.top, r.right, r.bottom }) |v| key = key *% 1_000_003 +% @as(u64, @bitCast(@as(i64, v)));
    const seen = for (&st.logged) |*e| {
        if (e.view != view) continue;
        if (e.key == key) return;
        e.key = key;
        break true;
    } else false;
    if (!seen) {
        st.logged[st.logged_next] = .{ .view = view, .key = key };
        st.logged_next = (st.logged_next + 1) % st.logged.len;
    }
    const hwnd: usize = if (s.view.hwnd()) |h| @intFromPtr(h) else 0;
    log.info("strip close button hwnd={x} axis={s} left={d} top={d} right={d} bottom={d}", .{ hwnd, @tagName(s.axis), r.left, r.top, r.right, r.bottom });
}
