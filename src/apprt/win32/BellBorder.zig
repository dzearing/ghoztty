//! The `bell-features = border` frame (T1919): Mac's
//! `SurfaceView.BellBorderOverlay`, a soft yellow stroke around a pane that
//! rang its bell, there until the pane is looked at.
//!
//! Like DimOverlay it is a WS_EX_LAYERED popup owned by the surface HWND, so
//! DWM composites it above the pane's OpenGL content, and WS_EX_TRANSPARENT
//! makes it click-through (Mac's `.allowsHitTesting(false)`). Unlike the dim
//! wash it is HOLLOW, so it paints with per-pixel alpha through
//! UpdateLayeredWindow (the ReadonlyBadge/Scrollbar path): the frame pixels
//! carry the 50% yellow, the interior is fully transparent.
//!
//! The 0.3s easeInOut fade is the blend's `SourceConstantAlpha`, stepped by a
//! timer on this popup's own HWND. A fade step re-issues UpdateLayeredWindow
//! with no source DC - the documented way to change only the blend - so it
//! never re-renders the frame. Pure logic (stroke width, frame pixels, the
//! curve) is in bell_math.zig and unit-tested in every lane.
//!
//! When the pane presents through a composition swap chain (T2466) the frame
//! is a child visual of the pane's visual instead (T2467, comp_overlay.zig):
//! same pixels, same fade (the visual's opacity), but pane-local, so a pane
//! that moves takes it along with no window move at all. The popup stays as
//! the path for a pane on SwapBuffers.
//!
//! On the visual path the fade is not stepped here at all (T2469): the whole
//! easeInOut is declared to the compositor as one animation, which DWM runs at
//! the display's refresh however busy this thread is. The timer then fires
//! once, at the end, for the bookkeeping (the `fade done` line, hiding a frame
//! that faded out).

const std = @import("std");
const builtin = @import("builtin");
const w32 = @import("win32.zig");
const FrameClock = @import("FrameClock.zig");
const pane_clip = @import("pane_clip.zig");
const bell_math = @import("bell_math.zig");
const chrome_fanout = @import("chrome_fanout.zig");
const comp_overlay = @import("../../renderer/comp_overlay.zig");
const banner_layout = @import("banner_layout.zig");

const log = std.log.scoped(.win32_bell_border);

pub const WINDOW_CLASS_NAME = std.unicode.utf8ToUtf16LeStringLiteral("GhozttyBellBorder");

/// The fade tick, on this popup's own HWND (its own timer-id space).
const FADE_TIMER_ID: usize = 1;
const FADE_TICK_MS: u32 = 16;

pub const BellBorder = struct {
    alloc: std.mem.Allocator,
    /// The surface HWND this frame surrounds (popup owner).
    owner: w32.HWND,
    hwnd: w32.HWND,

    /// The frame is up (it may be mid fade-out at any alpha), as the popup
    /// or - when `on_visual` - as the pane's child visual.
    shown: bool = false,
    on_visual: bool = false,
    /// The pane renderer's composition tree (T2467) and the frame's layer on
    /// it; the layer is inactive while the pane presents with SwapBuffers.
    slot: *comp_overlay.Slot,
    layer: comp_overlay.Layer = .{ .rank = .bell },
    /// Where the frame was last placed, in screen pixels.
    placed: w32.RECT = .{ .left = 0, .top = 0, .right = 0, .bottom = 0 },
    /// The stroke width the frame was last rendered at.
    width_px: i32 = 0,
    /// The blend's current whole-window opacity, and the fade under way.
    alpha: u8 = 0,
    fade_from: u8 = 0,
    fade_to: u8 = 0,
    fade_t0_ms: i64 = 0,
    /// A fade is under way (its timer is armed), and whether the compositor
    /// runs it (declared once) rather than this thread stepping it.
    fading: bool = false,
    fade_on_compositor: bool = false,
    /// UI-thread steps the current fade took: 0 when the compositor ran it.
    fade_steps: u32 = 0,
    /// The owner's region the frame was last clipped to; see
    /// `DimOverlay.matchOwnerRegion` (T1831).
    region_key: u64 = 0,
    /// The band that region was shifted up by (T2568).
    region_band: u32 = 0,
    /// The px the owner's grid sits below its window's top - the banner band
    /// a spanning window carries (`Surface.grid_band`, T2568). The frame
    /// rings the grid, not the band. Null (no band) until the pane sets it.
    grid_band: ?*const std.atomic.Value(u32) = null,
    /// Render scratch, grown to the largest pane seen.
    px: []u32 = &.{},

    pub fn create(
        alloc: std.mem.Allocator,
        owner: w32.HWND,
        hinstance: w32.HINSTANCE,
        slot: *comp_overlay.Slot,
    ) !*BellBorder {
        try registerClassOnce(hinstance);

        const self = try alloc.create(BellBorder);
        errdefer alloc.destroy(self);
        self.* = .{ .alloc = alloc, .owner = owner, .hwnd = undefined, .slot = slot };

        // The DimOverlay set: composited above OpenGL, click-through, never
        // activates, out of the taskbar and Alt-Tab.
        const ex_style: u32 = w32.WS_EX_LAYERED | w32.WS_EX_TRANSPARENT |
            w32.WS_EX_NOACTIVATE | w32.WS_EX_TOOLWINDOW;
        const hwnd = w32.CreateWindowExW(
            ex_style,
            WINDOW_CLASS_NAME,
            std.unicode.utf8ToUtf16LeStringLiteral(""),
            w32.WS_POPUP,
            0,
            0,
            1,
            1, // placeholder - update() glues it to the owner
            owner,
            null,
            hinstance,
            null,
        ) orelse return error.Win32Error;

        _ = w32.SetWindowLongPtrW(hwnd, w32.GWLP_USERDATA, @bitCast(@intFromPtr(self)));
        self.hwnd = hwnd;
        return self;
    }

    pub fn destroy(self: *BellBorder) void {
        FrameClock.disarm(self.hwnd, FADE_TIMER_ID);
        self.layer.deinit();
        _ = w32.DestroyWindow(self.hwnd);
        if (self.px.len > 0) self.alloc.free(self.px);
        self.alloc.destroy(self);
    }

    /// Bring the frame in line with `want` (the feature is on and the pane
    /// has an unacknowledged bell). Idempotent, so it rides every layout,
    /// focus, move and config event the dim overlays do: it also keeps the
    /// frame glued to the pane through a resize, a divider drag and a move.
    pub fn update(self: *BellBorder, want: bool, scale: f32) void {
        const visual = self.layer.sync(self.slot);
        if (visual != self.on_visual) {
            // The pane gained or lost its composition tree: the frame leaves
            // the old path at once and is put up afresh on the new one.
            // (A retracted tree already took the visual with it.)
            if (self.shown) {
                if (!self.on_visual) _ = w32.ShowWindow(self.hwnd, w32.SW_HIDE);
                self.shown = false;
            }
            self.on_visual = visual;
            self.width_px = 0;
            self.fade_to = 0;
            FrameClock.disarm(self.hwnd, FADE_TIMER_ID);
            self.alpha = 0;
            self.fading = false;
            self.fade_on_compositor = false;
        }
        if (visual) return self.updateVisual(want, scale);

        // A pane on a background tab, behind a zoom or being torn down has
        // nothing to frame: gone at once, no fade (there is nothing to watch).
        // Nor has one partly outside its window, mid-slide (T2227): the
        // window clips the pane, not this frame.
        if (!pane_clip.ownerWhollyInView(self.owner)) {
            self.hideNow();
            return;
        }
        if (!want) {
            if (self.shown) self.startFade(0);
            return;
        }

        var rect: w32.RECT = undefined;
        if (w32.GetWindowRect(self.owner, &rect) == 0) return;
        rect.top = banner_layout.gridTop(rect.top, rect.bottom, self.gridBand());
        const w = rect.right - rect.left;
        const h = rect.bottom - rect.top;
        if (w <= 0 or h <= 0) {
            self.hideNow();
            return;
        }
        const width_px = bell_math.borderWidthPx(scale);
        const resized = w != self.placed.right - self.placed.left or
            h != self.placed.bottom - self.placed.top or width_px != self.width_px;
        const moved = !std.meta.eql(rect, self.placed);
        const was_shown = self.shown;

        if (!was_shown or resized) {
            // A new shape: render and place in one UpdateLayeredWindow.
            if (!self.render(rect, width_px)) return;
        } else if (moved) {
            chrome_fanout.noteMove(.dim);
            _ = w32.SetWindowPos(
                self.hwnd,
                null,
                rect.left,
                rect.top,
                0,
                0,
                w32.SWP_NOACTIVATE | w32.SWP_NOZORDER | w32.SWP_NOSIZE,
            );
        }
        self.placed = rect;
        self.width_px = width_px;

        if (!was_shown) {
            _ = w32.ShowWindow(self.hwnd, w32.SW_SHOWNOACTIVATE);
            self.shown = true;
            log.info("bell border shown px={d} rect={d},{d},{d}x{d}", .{ width_px, rect.left, rect.top, w, h });
        }
        if (self.fade_to != 255) self.startFade(255);
        w32.healOverlayZOrderAfterMove(self.hwnd, self.owner, was_shown);
    }

    /// The visual path: the frame is pane-local at (0,0), clipped by the pane
    /// window itself, so neither a move nor a partly-hidden pane mid-slide is
    /// anything to it - only a new size re-renders it.
    fn updateVisual(self: *BellBorder, want: bool, scale: f32) void {
        if (!want) {
            if (self.shown) self.startFade(0);
            return;
        }
        var rect: w32.RECT = undefined;
        if (w32.GetClientRect(self.owner, &rect) == 0) return;
        // The pane's visual already sits below the band: only the height
        // loses it.
        rect.top = banner_layout.gridTop(rect.top, rect.bottom, self.gridBand());
        const w = rect.right - rect.left;
        const h = rect.bottom - rect.top;
        if (w <= 0 or h <= 0) {
            self.hideNow();
            return;
        }
        const width_px = bell_math.borderWidthPx(scale);
        const uw: u32 = @intCast(w);
        const uh: u32 = @intCast(h);
        if (!self.layer.hasPixels() or uw != self.layer.width or uh != self.layer.height or width_px != self.width_px) {
            const n: usize = @as(usize, uw) * uh;
            if (!self.ensurePx(n)) return;
            bell_math.renderFrame(self.px[0..n], w, h, width_px);
            if (!self.layer.setPixels(self.px[0..n], uw, uh)) {
                log.warn("bell border visual upload failed {d}x{d}", .{ w, h });
                return;
            }
        }
        self.width_px = width_px;
        // A rebuilt tree (the renderer remade its chain) is a fresh layer
        // under a frame that is still up: attach it again.
        if (!self.shown or !self.layer.attached) {
            // A rebuilt layer starts from where the fade has got to, and a
            // fade in flight is declared again on it from there.
            self.alpha = self.currentAlpha();
            self.layer.setOpacity(self.alpha);
            self.layer.setVisible(true);
            self.shown = true;
            log.info("bell border shown as visual px={d} size={d}x{d} top={d} pane={d}", .{ width_px, w, h, rect.top, @intFromPtr(self.owner) });
            if (self.fading and self.fade_on_compositor) self.redeclareFade();
        }
        if (self.fade_to != 255) self.startFade(255);
    }

    fn ensurePx(self: *BellBorder, n: usize) bool {
        if (self.px.len >= n) return true;
        if (self.px.len > 0) self.alloc.free(self.px);
        self.px = self.alloc.alloc(u32, n) catch {
            self.px = &.{};
            return false;
        };
        return true;
    }

    /// Clip the frame to the owner's window region - an elevated pane is a
    /// rounded card (T1831). Same contract as `DimOverlay.matchOwnerRegion`.
    pub fn matchOwnerRegion(self: *BellBorder, key: u64) void {
        const band = self.gridBand();
        if (key == self.region_key and band == self.region_band) return;
        self.region_key = key;
        self.region_band = band;
        if (key == 0) {
            _ = w32.SetWindowRgn(self.hwnd, null, 1);
            return;
        }
        const rgn = w32.CreateRectRgn(0, 0, 0, 0) orelse return;
        if (w32.GetWindowRgn(self.owner, rgn) == 0) {
            _ = w32.DeleteObject(rgn);
            self.region_key = 0;
            return;
        }
        // The frame starts at the grid's top, `band` below the owner's.
        if (band != 0) _ = w32.OffsetRgn(rgn, 0, -@as(i32, @intCast(band)));
        if (w32.SetWindowRgn(self.hwnd, rgn, 1) == 0) {
            _ = w32.DeleteObject(rgn);
            self.region_key = 0;
        }
    }

    fn gridBand(self: *const BellBorder) u32 {
        const b = self.grid_band orelse return 0;
        return b.load(.acquire);
    }

    /// The uniform name `Surface.hideOverlays` calls on every pane popup
    /// (T2012): a pane leaving the layout drops its frame with no fade.
    pub fn hide(self: *BellBorder) void {
        self.hideNow();
    }

    /// Off screen now, with no fade.
    pub fn hideNow(self: *BellBorder) void {
        FrameClock.disarm(self.hwnd, FADE_TIMER_ID);
        self.alpha = 0;
        self.fade_from = 0;
        self.fade_to = 0;
        self.fading = false;
        self.fade_on_compositor = false;
        if (!self.shown) return;
        if (self.on_visual) self.layer.setVisible(false) else _ = w32.ShowWindow(self.hwnd, w32.SW_HIDE);
        self.shown = false;
        log.info("bell border hidden visual={} pane={d}", .{ self.on_visual, @intFromPtr(self.owner) });
    }

    fn startFade(self: *BellBorder, to: u8) void {
        if (self.fade_to == to) return;
        // A compositor fade's value lives in DWM; this side knows it from the
        // clock. A stepped fade's `alpha` is already the value on screen.
        if (self.fade_on_compositor) self.alpha = self.currentAlpha();
        self.fade_from = self.alpha;
        self.fade_to = to;
        self.fade_t0_ms = std.time.milliTimestamp();
        self.fade_steps = 0;
        self.fading = true;
        FrameClock.disarm(self.hwnd, FADE_TIMER_ID);
        self.fade_on_compositor = self.on_visual and self.declareFade();
        if (self.fade_on_compositor) {
            log.info("bell border fade on compositor from={d} to={d}", .{ self.fade_from, to });
            _ = w32.SetTimer(self.hwnd, FADE_TIMER_ID, @intCast(bell_math.fade_ms), null);
        } else {
            _ = FrameClock.arm(self.hwnd, FADE_TIMER_ID, FADE_TICK_MS);
        }
        debugStall();
    }

    /// `GHOZTTY_DEBUG_BELL_FADE_STALL_MS=<n>` (debug builds, T2469): block
    /// this thread for n ms the moment a fade starts - the on-screen oracle's
    /// stand-in for a busy UI thread (`scripts\bell-fade-onscreen.ps1`). A
    /// compositor fade keeps moving through it; a stepped one freezes.
    fn debugStall() void {
        if (comptime builtin.mode != .Debug) return;
        const raw = std.process.getEnvVarOwned(std.heap.page_allocator, "GHOZTTY_DEBUG_BELL_FADE_STALL_MS") catch return;
        defer std.heap.page_allocator.free(raw);
        const ms = std.fmt.parseInt(u32, std.mem.trim(u8, raw, " \t\r\n"), 10) catch return;
        if (ms == 0) return;
        log.info("bell border debug stall ms={d}", .{ms});
        std.Thread.sleep(@as(u64, @min(ms, 5000)) * std.time.ns_per_ms);
    }

    /// Declare `fade_from` -> `fade_to` to the compositor as one eased
    /// animation. False: the layer could not take it, so the caller steps it.
    fn declareFade(self: *BellBorder) bool {
        var segs: [comp_overlay.ease_segments]comp_overlay.Cubic = undefined;
        const dur_s = @as(f64, @floatFromInt(bell_math.fade_ms)) / 1000.0;
        comp_overlay.fitCurve(bell_math.easeInOut, dur_s, &segs);
        // `GHOZTTY_DEBUG_BELL_FADE_STEPPED=1` (debug builds): step the
        // visual's fade on this thread instead - the on-screen oracle's A/B
        // arm, the same visual driven the old way.
        if (comptime builtin.mode == .Debug) {
            if (std.process.hasNonEmptyEnvVarConstant("GHOZTTY_DEBUG_BELL_FADE_STEPPED")) return false;
        }
        if (self.layer.animateOpacity(self.fade_from, self.fade_to, &segs, dur_s)) return true;
        log.warn("bell border fade could not go on the compositor; stepping it", .{});
        return false;
    }

    /// The renderer rebuilt the tree mid-fade: carry on from the value the
    /// fade had reached, over a fresh full curve (what a retarget does too).
    fn redeclareFade(self: *BellBorder) void {
        const to = self.fade_to;
        self.fade_to = self.alpha;
        self.fade_on_compositor = false;
        self.startFade(to);
    }

    /// Where the fade is now: read off its curve by the clock.
    fn currentAlpha(self: *const BellBorder) u8 {
        if (!self.fading) return self.alpha;
        return bell_math.fadeAlpha(self.fade_from, self.fade_to, std.time.milliTimestamp() - self.fade_t0_ms);
    }

    fn fadeTick(self: *BellBorder) void {
        const elapsed = std.time.milliTimestamp() - self.fade_t0_ms;
        if (self.fade_on_compositor) {
            // The one end-of-fade tick. A timer that came in early waits out
            // the rest; the compositor already holds the final value.
            if (elapsed < bell_math.fade_ms) {
                _ = w32.SetTimer(self.hwnd, FADE_TIMER_ID, @intCast(bell_math.fade_ms - elapsed), null);
                return;
            }
            self.alpha = self.fade_to;
        } else {
            self.fade_steps += 1;
            const a = bell_math.fadeAlpha(self.fade_from, self.fade_to, elapsed);
            self.setAlpha(a);
            if (a != self.fade_to) return;
        }
        FrameClock.disarm(self.hwnd, FADE_TIMER_ID);
        self.fading = false;
        log.info("bell border fade done alpha={d} ms={d} compositor={} ui_steps={d}", .{ self.alpha, elapsed, self.fade_on_compositor, self.fade_steps });
        if (self.alpha == 0) self.hideNow();
    }

    /// Change only the blend: no source DC, so the frame is not re-rendered.
    fn setAlpha(self: *BellBorder, a: u8) void {
        if (a == self.alpha) return;
        self.alpha = a;
        if (self.on_visual) return self.layer.setOpacity(a);
        const blend = w32.BLENDFUNCTION{ .SourceConstantAlpha = a };
        _ = w32.UpdateLayeredWindow(self.hwnd, null, null, null, null, null, 0, &blend, w32.ULW_ALPHA);
    }

    /// Render the frame at `rect` (screen pixels) and place the popup there,
    /// at the current fade alpha.
    fn render(self: *BellBorder, rect: w32.RECT, width_px: i32) bool {
        const w = rect.right - rect.left;
        const h = rect.bottom - rect.top;
        const n: usize = @intCast(w * h);
        if (!self.ensurePx(n)) return false;
        bell_math.renderFrame(self.px[0..n], w, h, width_px);

        const screen_dc = w32.GetDC(null) orelse return false;
        defer _ = w32.ReleaseDC(null, screen_dc);
        const mem_dc = w32.CreateCompatibleDC(screen_dc) orelse return false;
        defer _ = w32.DeleteDC(mem_dc);
        var bits: ?*anyopaque = null;
        const bmi = w32.BITMAPINFO{ .bmiHeader = .{ .biWidth = w, .biHeight = -h } };
        const bitmap = w32.CreateDIBSection(mem_dc, &bmi, w32.DIB_RGB_COLORS, &bits, null, 0) orelse return false;
        defer _ = w32.DeleteObject(bitmap);
        const old_bmp = w32.SelectObject(mem_dc, bitmap) orelse return false;
        defer _ = w32.SelectObject(mem_dc, old_bmp);
        const dst: [*]u32 = @ptrCast(@alignCast(bits.?));
        @memcpy(dst[0..n], self.px[0..n]);

        chrome_fanout.noteMove(.dim);
        const dst_pt = w32.POINT{ .x = rect.left, .y = rect.top };
        const dst_size = w32.SIZE{ .cx = w, .cy = h };
        const src_pt = w32.POINT{ .x = 0, .y = 0 };
        const blend = w32.BLENDFUNCTION{ .SourceConstantAlpha = self.alpha };
        return w32.UpdateLayeredWindow(
            self.hwnd,
            screen_dc,
            &dst_pt,
            &dst_size,
            mem_dc,
            &src_pt,
            0,
            &blend,
            w32.ULW_ALPHA,
        ) != 0;
    }
};

var class_registered: bool = false;

fn registerClassOnce(hinstance: w32.HINSTANCE) !void {
    if (class_registered) return;
    const wc = w32.WNDCLASSEXW{
        .cbSize = @sizeOf(w32.WNDCLASSEXW),
        .style = 0,
        .lpfnWndProc = borderWndProc,
        .cbClsExtra = 0,
        .cbWndExtra = 0,
        .hInstance = hinstance,
        .hIcon = null,
        .hCursor = w32.LoadCursorW(null, w32.IDC_ARROW),
        .hbrBackground = null,
        .lpszMenuName = null,
        .lpszClassName = WINDOW_CLASS_NAME,
        .hIconSm = null,
    };
    if (w32.RegisterClassExW(&wc) == 0) return error.Win32Error;
    class_registered = true;
}

fn borderWndProc(
    hwnd: w32.HWND,
    msg: u32,
    wparam: usize,
    lparam: isize,
) callconv(.winapi) isize {
    const ud = w32.GetWindowLongPtrW(hwnd, w32.GWLP_USERDATA);
    const self_opt: ?*BellBorder = if (ud == 0) null else @ptrFromInt(@as(usize, @bitCast(ud)));
    const self = self_opt orelse return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
    switch (msg) {
        w32.WM_MOUSEACTIVATE => return w32.MA_NOACTIVATE,
        w32.WM_TIMER => {
            if (wparam == FADE_TIMER_ID) self.fadeTick();
            return 0;
        },
        else => return w32.DefWindowProcW(hwnd, msg, wparam, lparam),
    }
}
