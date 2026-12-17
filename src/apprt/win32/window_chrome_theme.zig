//! Window chrome theme plane (T3465, a T1777 plane of Window.zig).
//!
//! The chrome palette and its debug-build tint, the DWM dark/light title
//! bar, per-pixel translucency (`background-opacity`) and the GDI paint
//! path that keeps chrome alpha correct under it, the backdrop blur, the
//! config-reload re-apply, and the tab and connection-pill fonts. Moved
//! verbatim out of Window.zig; Window.zig aliases every function back under
//! its Split modules banner, so each `self.f(x)` call site is unchanged.

const Window = @import("Window.zig");

const std = @import("std");
const builtin = @import("builtin");
const PaneView = @import("PaneView.zig");
const w32 = @import("win32.zig");
const chrome_alpha = @import("chrome_alpha.zig");
const opacity_mode = @import("opacity_mode.zig");
const blur_backdrop = @import("blur_backdrop.zig");
const type_ramp = @import("type_ramp.zig");
const chrome_theme = @import("chrome_theme.zig");
const system_colors = @import("system_colors.zig");
const title_font = @import("title_font.zig");

const log = Window.log;

/// Is this a build that must announce itself as not-the-release (T43)?
///
/// Debug AND ReleaseSafe, matching the Mac gate (`TerminalView.swift:81`
/// checks `GHOSTTY_BUILD_MODE_DEBUG || GHOSTTY_BUILD_MODE_RELEASE_SAFE`) — a
/// ReleaseSafe build is a dev build too, and a marker that only Debug carries
/// tells a user running one nothing. What ships is ReleaseFast, which is
/// unmarked.
///
/// One predicate, two markers: the chrome tint (`chromePalette`) and the
/// " [DEBUG]" title suffix (`updateWindowTitle`). They were two different gates
/// for exactly one commit.
pub const debug_build = switch (builtin.mode) {
    .Debug, .ReleaseSafe => true,
    .ReleaseFast, .ReleaseSmall => false,
};

/// Is the chrome tint half of the debug marker live in this process?
///
/// `GHOZTTY_DEBUG_MARKER=0` turns it off. That hook is not a convenience: the
/// win32 acceptance suite measures chrome pixels in a DEBUG build **as the
/// proxy for what ships**, and a marker that recolors the band would leave
/// every one of those claims asserting a surface no user ever sees. tab-strip.
/// ps1 said so immediately — 8 red, including "an inactive tab is invisible
/// against the strip", because every chrome surface is a fixed-fraction wash of
/// the bar and a tinted bar is a lighter bar, so the washes step less far.
///
/// So a script that measures the shipped chrome sets this and controls its own
/// input (the T267 rule); `chrome-theme.ps1` leaves it alone and is the one
/// script that owns the marker itself. The title suffix is unaffected — it
/// costs no pixel and no script reads a title it did not set.
///
/// Read once and cached: `chromePalette` runs per paint.
var debug_marker_state: ?bool = null;

pub fn debugMarkerEnabled() bool {
    if (comptime !debug_build) return false;
    if (debug_marker_state) |v| return v;
    var buf: [16]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const v = if (std.process.getEnvVarOwned(fba.allocator(), "GHOZTTY_DEBUG_MARKER")) |s|
        // Anything but an explicit off keeps the marker: a mistyped value must
        // not silently disarm the one thing that says "this is not the release".
        !(std.mem.eql(u8, s, "0") or std.ascii.eqlIgnoreCase(s, "false") or
            std.ascii.eqlIgnoreCase(s, "off"))
    else |_|
        // Absent, or too long to be any of the off spellings.
        true;
    debug_marker_state = v;
    return v;
}

/// True when the system apps theme is light.
///
/// The registry read itself moved to `system_colors.usesLightTheme` in T308,
/// where the app's other live system-color lookups already live: the panels
/// need the same answer, and two copies of a registry read are two chances for
/// the chrome and a dialog on top of it to disagree about the theme. This name
/// stays because it is what the chrome's callers already say.
pub fn systemUsesLightTheme() bool {
    return system_colors.usesLightTheme();
}

/// Every flat color this window's chrome paints, resolved once per paint from
/// the same two inputs the OS has: the surface the chrome sits on (per
/// `window-theme`) and the accent the user picked (T305).
///
/// One call site per paint, deliberately. The colors in a `chrome_theme.
/// Palette` are only correct relative to each other, so a painter that
/// resolved half of them here and half from a literal is back to the three
/// disagreeing answers T203 was filed against.
///
/// The accent read is `system_colors.accentCached()` and the light/dark read
/// is cached the same way (T2993) — the registry is not touched per paint; `WM_DWMCOLORIZATIONCOLORCHANGED` and `WM_SETTINGCHANGE`
/// drop the cache and invalidate the chrome instead.
pub fn chromePalette(self: *const Window) chrome_theme.Palette {
    const bg = self.app.config.background;
    const base = chrome_theme.chromeBase(
        self.app.config.@"window-theme",
        .{ .r = bg.r, .g = bg.g, .b = bg.b },
        systemUsesLightTheme(),
    );
    // T43: a debug build's chrome is tinted so the window is unmistakable
    // at a glance. Applied to the BASE, so every color `resolve` derives —
    // the text ramp, the accent, the danger red — carries its contrast
    // floor against the band that is really painted.
    const painted = if (debugMarkerEnabled()) chrome_theme.debugChromeBase(base) else base;
    return chromePaletteFor(painted, system_colors.accentCached());
}

/// `chrome_theme.resolve`, memoized on its two inputs (T2993) the way
/// `system_colors.panelPalette` is: `resolve` runs a contrast search per
/// derived color, and the caption, strip and desk painters each asked for the
/// same unchanged palette on every paint. Keyed on the inputs, not invalidated
/// by a message, so a theme flip, an accent change or a config reload that
/// moves the background is simply a different key. UI thread only, like the
/// caches it sits on.
var chrome_palette_key: ?struct { base: chrome_theme.Rgb, accent: chrome_theme.Rgb } = null;
var chrome_palette_cache: chrome_theme.Palette = undefined;

pub fn chromePaletteFor(base: chrome_theme.Rgb, accent: chrome_theme.Rgb) chrome_theme.Palette {
    if (chrome_palette_key) |k| {
        if (k.base.eql(base) and k.accent.eql(accent)) return chrome_palette_cache;
    }
    chrome_palette_cache = chrome_theme.resolve(base, accent);
    chrome_palette_key = .{ .base = base, .accent = accent };
    return chrome_palette_cache;
}

test "chromePaletteFor: memoized on its inputs, a new input re-resolves (T2993)" {
    const testing = std.testing;
    const dark: chrome_theme.Rgb = .{ .r = 0x20, .g = 0x20, .b = 0x20 };
    const light: chrome_theme.Rgb = .{ .r = 0xF3, .g = 0xF3, .b = 0xF3 };
    const acc: chrome_theme.Rgb = .{ .r = 0x00, .g = 0x78, .b = 0xD4 };
    const acc2: chrome_theme.Rgb = .{ .r = 0xC4, .g = 0x2B, .b = 0x1C };
    try testing.expectEqual(chrome_theme.resolve(dark, acc), chromePaletteFor(dark, acc));
    try testing.expectEqual(chrome_theme.resolve(dark, acc), chromePaletteFor(dark, acc));
    // A light/dark flip and an accent move are each a different palette, never
    // the cached one.
    try testing.expectEqual(chrome_theme.resolve(light, acc), chromePaletteFor(light, acc));
    try testing.expectEqual(chrome_theme.resolve(light, acc2), chromePaletteFor(light, acc2));
    try testing.expectEqual(chrome_theme.resolve(dark, acc), chromePaletteFor(dark, acc));
}

/// Repaint the chrome ROW — the caption band plus the strip under it — after
/// the palette's inputs moved under it. Invalidate rather than paint: the two
/// are disjoint blits of one row (T205), and re-entering both painters from a
/// notification handler would run them outside the WM_PAINT ordering they were
/// written for.
///
/// This is the narrow path, used for a `WM_SETTINGCHANGE` that did NOT name a
/// color change. An actual accent or light/dark move goes through
/// `system_colors.repaintForColorChange`, which redraws the window and every
/// child: the accent is painted well outside this rect (the hero carousel
/// band) and inside child HWNDs that never receive the broadcast at all (T307).
pub fn invalidateChrome(self: *Window) void {
    const hwnd = self.hwnd orelse return;
    var r: w32.RECT = undefined;
    if (!self.layoutClientRect(hwnd, &r)) return;
    // The whole chrome row: the caption band plus the strip under it. Both
    // heights are 0 when the surface in question is not shown, so this is the
    // correct rect on a caption-less or strip-less window too.
    r.bottom = @min(r.bottom, self.captionHeight() + self.tabBarHeight());
    if (r.bottom <= r.top) return;
    _ = w32.InvalidateRect(hwnd, &r, 0);
}

/// Apply the DWM dark/light title bar, honoring `window-theme`: dark/light
/// force the mode, `system` reads the OS apps theme, and `auto`/`ghostty`
/// fall back to the terminal background luminance. The caption is tinted to
/// the terminal background only for the luminance-derived themes; for the
/// explicit dark/light/system themes the caption is reset to the system
/// default so the standard themed title bar (and legible glyphs) is drawn.
pub fn applyChromeTheme(hwnd: w32.HWND, theme: anytype, bg: anytype) void {
    // The light/dark call itself belongs to `chrome_theme` and is made in
    // exactly one place (T309) — this used to re-derive it here with its own
    // luminance weighting, which is how the DWM title bar and the band painted
    // under it could in principle land on opposite sides of the same
    // background.
    const dark = chrome_theme.isDark(
        theme,
        .{ .r = bg.r, .g = bg.g, .b = bg.b },
        systemUsesLightTheme(),
    );

    const dark_mode: u32 = if (dark) 1 else 0;
    _ = w32.DwmSetWindowAttribute(
        hwnd,
        w32.DWMWA_USE_IMMERSIVE_DARK_MODE,
        @ptrCast(&dark_mode),
        @sizeOf(u32),
    );
    // The window's own common controls take the same side as its caption
    // (T1374). This ran once at creation as a literal dark theme, so a light
    // theme - or a live flip, which re-enters here - left them dark.
    system_colors.applyControlThemeDark(hwnd, dark);

    const tint_caption = switch (theme) {
        .auto, .ghostty => true,
        else => false,
    };
    const caption_color: u32 = if (tint_caption)
        (@as(u32, bg.r)) | (@as(u32, bg.g) << 8) | (@as(u32, bg.b) << 16)
    else
        w32.DWMWA_COLOR_DEFAULT;
    _ = w32.DwmSetWindowAttribute(
        hwnd,
        w32.DWMWA_CAPTION_COLOR,
        @ptrCast(&caption_color),
        @sizeOf(u32),
    );
}

/// Make the window translucent the way Mac's `background-opacity` is (T1787):
/// DWM composes it by the ALPHA of its pixels, so the terminal background -
/// which the renderer writes at `background-opacity`, premultiplied - shows the
/// desktop through while glyphs, the cursor and the chrome stay fully opaque.
///
/// This replaced whole-window `WS_EX_LAYERED` + `LWA_ALPHA`, which faded text
/// with the background and, measured in T1016, defeated every DWM blur.
///
/// The switch is `DwmEnableBlurBehindWindow` with an EMPTY blur region: the
/// documented way to ask DWM to honour a window's alpha channel, which blurs
/// nothing by itself. The pane children are WGL windows whose pixel format
/// asks for composition (`PFD_SUPPORT_COMPOSITION`, `Surface.setupPixelFormat`);
/// the GDI chrome goes through `paintAlphaCorrect`, because GDI writes alpha 0
/// and would otherwise paint the caption and tab strip invisible.
pub fn setTranslucent(self: *Window, enabled: bool) void {
    const hwnd = self.hwnd orelse return;
    const rgn = w32.CreateRectRgn(0, 0, -1, -1);
    defer if (rgn) |r| {
        _ = w32.DeleteObject(r);
    };
    // The region goes with enabling only: DWM refuses a blur region on a
    // DISABLE with E_INVALIDARG (measured), which left the window translucent.
    const bb = w32.DWM_BLURBEHIND{
        .dwFlags = if (enabled) w32.DWM_BB_ENABLE | w32.DWM_BB_BLURREGION else w32.DWM_BB_ENABLE,
        .fEnable = if (enabled) 1 else 0,
        .hRgnBlur = if (enabled) rgn else null,
        .fTransitionOnMaximized = 0,
    };
    const hr = w32.DwmEnableBlurBehindWindow(hwnd, &bb);
    if (hr < 0) {
        // DWM did not change anything, so neither does the flag: the chrome
        // keeps painting for the mode the window is actually in.
        log.warn("per-pixel alpha {s} refused hr=0x{x}; window stays translucent={}", .{
            if (enabled) "enable" else "disable",
            @as(u32, @bitCast(hr)),
            self.translucent,
        });
        return;
    }
    self.translucent = enabled;
    log.info("window translucent={}", .{enabled});
    // The composition present reads the mode off each pane (T2515).
    for (0..self.tab_count) |tab| {
        var it = self.tab_trees[tab].iterator();
        while (it.next()) |entry| {
            if (entry.view.surface()) |s| s.setWindowTranslucent(enabled);
        }
    }
    // A pane with an opaque layer of its own (T2499) would hide the desktop
    // the window now shows through, so it rejoins the window's surface.
    if (enabled) for (0..self.tab_count) |tab| {
        var it = self.tab_trees[tab].iterator();
        while (it.next()) |entry| {
            if (entry.view.surface()) |s| s.dropOwnLayer();
        }
    };
    // Chrome paints differently in the two modes, and the children's alpha
    // starts or stops mattering: repaint all of it now rather than at the
    // next unrelated invalidation.
    _ = w32.RedrawWindow(
        hwnd,
        null,
        null,
        w32.RDW_ERASE | w32.RDW_INVALIDATE | w32.RDW_FRAME | w32.RDW_ALLCHILDREN,
    );
}

/// Put the window in the mode `background-opacity` and the user's toggle ask
/// for (T1789) - after `toggle_background_opacity`, and on every config
/// reload, which before this left an open window in whatever mode it was
/// created in.
///
/// Turning translucent also has to lift the GDI children that were created
/// under an opaque config onto opaque layers of their own, or the viewer's
/// chrome and an open tab-rename box would show the desktop through. Going
/// the other way leaves them layered, which is harmless on an opaque window
/// (`composeOpaqueLayer`).
pub fn syncTranslucency(self: *Window) void {
    // Panes are being torn down under a closing window (T1356's guard).
    if (self.closing) return;
    const opacity = self.app.config.@"background-opacity";
    // T2576: also on a window with no redirection surface, which a parked
    // workspace's panes arrive in at `adoptWindow` - created while parked,
    // their viewer chrome was never layered and would compose black.
    if (self.gdiChildrenLayered()) {
        self.eachPane(self, layerArrivingPane);
        if (self.rename_edit) |edit| composeOpaqueLayer(edit, "tab rename box");
    }
    const want = opacity_mode.wantsTranslucent(opacity, self.toggled_opaque);
    if (want != self.translucent) {
        self.setTranslucent(want);
    } else if (self.translucent) {
        // Same mode, new opacity: the chrome pre-fills its buffer with the
        // background AT the configured opacity (`paintAlphaCorrect`), so it
        // repaints to match the panes rather than keep the old alpha.
        if (self.hwnd) |hwnd| _ = w32.RedrawWindow(hwnd, null, null, w32.RDW_INVALIDATE | w32.RDW_FRAME);
    }
}

/// Whether a GDI child of this window needs a surface of its own: in a
/// translucent-capable window (T1787), and in one with no redirection surface
/// for it to paint into (T2548) - there a plain GDI child composes black.
pub fn gdiChildrenLayered(self: *const Window) bool {
    return self.noredir or self.app.config.@"background-opacity" < 1.0;
}

/// Lift a pane's GDI chrome (the viewer host and everything it parents: nav,
/// find, feedback and contents bars) onto an opaque layer when it is in, or
/// arrives in, a window that needs one (T2576). A pane is born layered only
/// if the window it was born in needed it; a pane dragged in from a
/// redirected window, or a workspace's panes made while it was parked, come
/// without. A terminal pane paints nothing with GDI on the paths that allow
/// no redirection surface, so only a viewer is touched.
pub fn layerArrivingPane(self: *Window, view: *PaneView) void {
    if (!self.gdiChildrenLayered()) return;
    if (view.viewer()) |v| v.composeOpaque();
}

/// Compose a GDI-painted CHILD window fully opaque inside a per-pixel-alpha
/// top-level (T1787) - the viewer host, the inline tab-rename box.
///
/// A child paints into its top-level's surface by default, and GDI writes
/// alpha 0 there, so on a translucent window it would show the desktop
/// through with only its ink left. A LAYERED child (Windows 8+, which the
/// manifest declares) gets a surface of its own, and one with a constant
/// alpha of 255 is composed opaque whatever alpha its pixels carry. Harmless
/// on an opaque window, so it follows the config rather than the toggle.
pub fn composeOpaqueLayer(hwnd: w32.HWND, what: []const u8) void {
    const ex = w32.GetWindowLongW(hwnd, w32.GWL_EXSTYLE);
    _ = w32.SetWindowLongW(hwnd, w32.GWL_EXSTYLE, ex | @as(i32, @bitCast(w32.WS_EX_LAYERED)));
    if (w32.SetLayeredWindowAttributes(hwnd, 0, 255, w32.LWA_ALPHA) == 0) {
        log.warn("{s} could not be made an opaque layer; it may show the desktop through", .{what});
    }
}

/// Paint `painter`'s GDI chrome into `hdc` with correct alpha (T1787).
///
/// An opaque window ignores alpha, so it paints straight through. A
/// translucent one paints into a 32bpp buffer the size of the DC's clip box,
/// pre-filled with the terminal background at `background-opacity`; whatever
/// the painter touched is made opaque and the rest transparent
/// (`chrome_alpha`), and the buffer is alpha-blended over the same clip.
/// `WS_CLIPCHILDREN` keeps that blend off the panes.
pub fn paintAlphaCorrect(
    self: *Window,
    hdc: w32.HDC,
    comptime painter: fn (*Window, w32.HDC) void,
) void {
    if (!self.translucent) return painter(self, hdc);

    var box: w32.RECT = undefined;
    if (w32.GetClipBox(hdc, &box) == 0) return; // ERROR
    const w = box.right - box.left;
    const h = box.bottom - box.top;
    if (w <= 0 or h <= 0) return;

    const mem_dc = w32.CreateCompatibleDC(hdc) orelse return painter(self, hdc);
    defer _ = w32.DeleteDC(mem_dc);
    var bits: ?*anyopaque = null;
    const bmi = w32.BITMAPINFO{
        .bmiHeader = .{
            .biWidth = w,
            .biHeight = -h, // top-down
            .biPlanes = 1,
            .biBitCount = 32,
            .biCompression = w32.BI_RGB,
        },
    };
    const bmp = w32.CreateDIBSection(mem_dc, &bmi, w32.DIB_RGB_COLORS, &bits, null, 0) orelse
        return painter(self, hdc);
    const old_bmp = w32.SelectObject(mem_dc, bmp);
    defer {
        _ = w32.SelectObject(mem_dc, old_bmp);
        _ = w32.DeleteObject(bmp);
    }
    const p = bits orelse return;
    const pixels = @as([*]u32, @ptrCast(@alignCast(p)))[0..@intCast(w * h)];

    const bg = self.app.config.background;
    const fill = chrome_alpha.marker(bg.r, bg.g, bg.b, self.app.config.@"background-opacity");
    @memset(pixels, fill);

    // The painters work in client coordinates; shift so the clip box's
    // corner lands on the buffer's (0, 0).
    _ = w32.SetViewportOrgEx(mem_dc, -box.left, -box.top, null);
    // The desk goes straight to the window with its own alpha (T1852); it
    // leaves the buffer at the marker, which resolves to "leave it alone".
    self.desk_hdc = hdc;
    painter(self, mem_dc);
    self.desk_hdc = null;
    // GDI batches; its writes must be in the bits before they are read.
    _ = w32.GdiFlush();
    chrome_alpha.resolve(pixels, fill);

    // Source-over, not a copy: an unpainted pixel is 0 and leaves the window
    // as it was, so a pass that paints only some bands cannot erase others.
    _ = w32.AlphaBlend(hdc, box.left, box.top, w, h, mem_dc, box.left, box.top, w, h, .{});
}

/// Blur what is behind the window (`background-blur`), T1788.
///
/// The documented Windows 11 acrylic backdrop first (`blur_backdrop` says why
/// acrylic and not Mica); where the attribute does not exist (below 22H2) DWM
/// refuses it and the accent blur-behind carries the blur instead. Either one
/// shows only where the window is translucent - the per-pixel alpha
/// `setTranslucent` switches on - which is also where Mac's blur shows.
///
/// Mac takes a radius (`background-blur = 20`); acrylic's is fixed, so any
/// enabled value gets the same blur here. Recorded in the design system.
pub fn applyBackgroundBlur(hwnd: w32.HWND, enabled: bool) void {
    const want: u32 = @intFromEnum(blur_backdrop.requested(enabled));
    const hr = w32.DwmSetWindowAttribute(
        hwnd,
        w32.DWMWA_SYSTEMBACKDROP_TYPE,
        @ptrCast(&want),
        @sizeOf(u32),
    );
    const mechanism = blur_backdrop.resolve(enabled, hr);
    setAccentBlur(hwnd, mechanism.accentOn());
    log.info("background-blur mechanism={s} backdrop_hr=0x{x}", .{
        @tagName(mechanism),
        @as(u32, @bitCast(hr)),
    });
}

/// The accent blur-behind (undocumented `SetWindowCompositionAttribute`): the
/// fallback for a Windows without the system backdrop attribute.
pub fn setAccentBlur(hwnd: w32.HWND, enabled: bool) void {
    var policy: w32.ACCENT_POLICY = .{
        .AccentState = if (enabled) w32.ACCENT_ENABLE_BLURBEHIND else w32.ACCENT_DISABLED,
        .AccentFlags = 0,
        .GradientColor = 0,
        .AnimationId = 0,
    };
    var data: w32.WINDOWCOMPOSITIONATTRIBDATA = .{
        .Attrib = w32.WCA_ACCENT_POLICY,
        .pvData = @ptrCast(&policy),
        .cbData = @sizeOf(w32.ACCENT_POLICY),
    };
    _ = w32.SetWindowCompositionAttribute(hwnd, &data);
}

/// What a config reload left dirty in this window's client area (T765).
///
/// The answer, measured step by step on 2026-09-15, is **nothing**: the update
/// region is empty before `onConfigChange` and after every step of it, and the
/// one invalidation the reload makes - `refreshAllDividerBands`, a band three
/// pixels tall - is `UpdateWindow`ed away inside the same call. A reload does
/// not repaint the client area.
///
/// That corrects what T252 recorded. It inferred, from the divider's re-color
/// pixel assertion surviving the deletion of its own subject, that "something
/// else in the reload path invalidates the client area". Nothing in the reload
/// path does. The full-client repaint it saw belongs to the ACCEPTANCE HARNESS:
/// `Get-TestWindowPixels -Sync` is a `PrintWindow`, and a `PrintWindow` paints
/// the whole client from current state before it hands the caller a bitmap. So
/// the probe repaints the thing it is about to photograph, and a pixel
/// assertion taken after ANY state change cannot tell "the product asked for
/// this repaint" from "the product would paint this if it were asked". The
/// remedy is T252's own second oracle, and the rule is in
/// `docs/claude/testing.md`.
///
/// Logged rather than asserted in-process because what is worth watching is a
/// REGRESSION: a reload step that starts invalidating the whole client would
/// cost a full-window repaint per reload and nothing else would notice.
/// `test\win32\split-divider.ps1` scores this line, with the divider-band
/// line from the same reload as its in-band control - a reload that
/// invalidated nothing at all would be a broken measurement, not a pass.
pub fn logReloadUpdateRegion(self: *Window) void {
    const hwnd = self.hwnd orelse return;
    var r: w32.RECT = .{ .left = 0, .top = 0, .right = 0, .bottom = 0 };
    const any = w32.GetUpdateRect(hwnd, &r, 0);
    var client: w32.RECT = undefined;
    _ = w32.GetClientRect(hwnd, &client);
    log.debug(
        "config reload left update region any={} l={} t={} r={} b={} client={}x{}",
        .{ any, r.left, r.top, r.right, r.bottom, client.right - client.left, client.bottom - client.top },
    );
}

/// Called from App.config_change so the title bar and the blur track live
/// config reloads (background color in particular).
pub fn onConfigChange(self: *Window) void {
    const tab_bar_asks_before = self.tab_bar_invalidations;
    defer {
        // Debug-build oracle for title-font.ps1 (T1591): how many times THIS
        // reload asked for the strip to be repainted. Its pixel probe cannot
        // tell - it is a `PrintWindow`, which repaints the strip from current
        // state before it photographs it - and neither can the update region,
        // because the elevated pane style's desk repaint already dirties a
        // rect that touches the strip. Zero with the strip visible means a
        // user on a real desktop keeps the old font until something else
        // dirties the strip.
        log.debug("config reload tab bar repaints asked={d} visible={}", .{
            self.tab_bar_invalidations -% tab_bar_asks_before,
            self.tab_bar_visible,
        });
    }
    if (self.hwnd) |hwnd| {
        applyChromeTheme(hwnd, self.app.config.@"window-theme", self.app.config.background);
        applyBackgroundBlur(hwnd, self.app.config.@"background-blur".enabled());
    }
    // `background-opacity` takes effect on open windows, the way Mac's
    // `syncAppearance` re-runs on reload (T1789).
    self.syncTranslucency();
    // `macos-pane-style` applies to every open window, as on Mac (T1831).
    // A flip moves every pane, so it is a relayout plus a full repaint of the
    // content area; in the elevated style a reload can also recolour the
    // cards (their fill is the terminal background), which is a repaint.
    // So does `macos-pane-min-width` / `-height` (T2587): a new minimum can
    // stack a row or bring one back out, which is a relayout too.
    if (self.paneStyle() != self.applied_pane_style or
        !std.meta.eql(self.paneMinimum(), self.applied_pane_minimum) or
        // `macos-pane-header` (T4273): the band is real layout space, so a
        // flip resizes every terminal once, as on Mac.
        self.paneHeaderOn() != self.applied_pane_header)
    {
        self.layoutSplits();
        self.invalidateContentArea();
    } else if (self.applied_pane_style == .elevated) {
        self.invalidateContentArea();
    }
    // Re-apply unfocused-split-opacity/-fill (T74).
    self.updateDimOverlays();
    // Re-color split dividers so `split-divider-color` takes effect live
    // (T73), through the paint cycle rather than the `GetDC` shortcut
    // `layoutSplits` uses (T252): this is a COLOR change to bands that are
    // exactly where they were, so the repaint is something to ASK for, not
    // something to do behind the paint cycle's back. See
    // `refreshDividerBand` for the whole rule.
    self.refreshAllDividerBands();
    // Recreate the tab-bar font so window-title-font-family reloads live
    // (T78).
    self.createTabFont();
    self.invalidateTabBar();
    // Drop the tab tooltip control so a `window-theme` change re-themes the
    // next tip shown, instead of keeping the palette decided at creation
    // (T557).
    self.tabTipReset();
}

/// (Re)create the tab bar font at the current DPI scale, honoring
/// `window-title-font-family` (T78). The DWM caption font of a
/// standard-frame window is not app-controllable, so on Windows the config
/// drives the owner-drawn tab bar (and the resize overlay, which shares the
/// font — it is re-pushed here so a config reload never leaves it holding a
/// deleted HFONT). GDI maps unknown face names to a usable fallback font.
pub fn createTabFont(self: *Window) void {
    if (self.tab_font) |font| {
        _ = w32.DeleteObject(font);
        self.tab_font = null;
    }
    var face: [title_font.face_cap]u16 = undefined;
    title_font.faceName(self.app.config.@"window-title-font-family", &face);
    // Negated: CreateFontW reads a negative cHeight as a CHARACTER height,
    // which is what the ramp deals in. The size itself lives in
    // `title_font.em` (T584) rather than here, so the strip and everything
    // that measures against it cannot hold two different opinions of it.
    const font_height: i32 = -self.titleFontEm();
    self.tab_font = w32.CreateFontW(
        font_height, // cHeight (negative = character height)
        0, // cWidth
        0, // cEscapement
        0, // cOrientation
        w32.FW_NORMAL, // cWeight
        0, // bItalic
        0, // bUnderline
        0, // bStrikeOut
        w32.DEFAULT_CHARSET, // iCharSet
        0, // iOutPrecision
        0, // iClipPrecision
        0, // iQuality
        0, // iPitchAndFamily
        @ptrCast(&face),
    );
    if (self.resize_overlay_hwnd) |h| {
        if (self.tab_font) |f| {
            _ = w32.SendMessageW(h, w32.WM_SETFONT, @intFromPtr(f), 1);
        }
    }

    // The pill's label rides the type ramp, not the title face: it is a badge,
    // and §2.4 sets badges at the caption role. Recreated here so the one place
    // that reacts to a DPI or config change carries both chrome fonts.
    self.createPillFont();
    self.refreshRemotePill();
}

/// (Re)create the connection pill's label font at the current DPI scale.
pub fn createPillFont(self: *Window) void {
    if (self.pill_font) |font| {
        _ = w32.DeleteObject(font);
        self.pill_font = null;
    }
    const f = type_ramp.caption(self.scale);
    const face = std.unicode.utf8ToUtf16LeStringLiteral(type_ramp.face);
    self.pill_font = w32.CreateFontW(
        -f.height, // cHeight (negative = character height)
        0, // cWidth
        0, // cEscapement
        0, // cOrientation
        f.weight, // cWeight
        0, // bItalic
        0, // bUnderline
        0, // bStrikeOut
        w32.DEFAULT_CHARSET, // iCharSet
        0, // iOutPrecision
        0, // iClipPrecision
        0, // iQuality
        0, // iPitchAndFamily
        face,
    );
}
