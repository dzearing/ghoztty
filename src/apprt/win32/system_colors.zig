//! The live system color reads the chrome palette needs (T304). Everything
//! DERIVED from them is in `chrome_theme.zig`, which is pure and unit-tested;
//! this file is only the OS lookup, kept as small as it sounds.

const std = @import("std");
const w32 = @import("win32.zig");
const chrome_theme = @import("chrome_theme.zig");
const color_math = @import("color_math.zig");
const panel_theme = @import("panel_theme.zig");

const Rgb = chrome_theme.Rgb;

/// The user's accent color, or null when the system does not say.
///
/// Two sources, both DWORDs in Windows' ABGR encoding, both of which read
/// `0xFF810068` -> `#680081` on this box (2026-08-01), matching the accent
/// T302 recorded:
///
///   1. `HKCU\Software\Microsoft\Windows\DWM\AccentColor` — what DWM itself
///      paints borders and title bars with. Authoritative.
///   2. `HKCU\...\CurrentVersion\Explorer\Accent\AccentColorMenu` — Explorer's
///      copy of the same value, and the key T203's acceptance script flips.
///
/// `AccentPalette` under the same Explorer key is deliberately NOT read for
/// the light/dark variants, even though it holds eight shades: its index
/// semantics are reverse-engineered, and on this box index 3 — the index
/// usually claimed to BE the accent — is `#A94DC1`, a color the user never
/// picked. `chrome_theme` derives the variants instead, which is deterministic
/// and testable without a registry.
///
/// `DwmGetColorizationColor` is not used either: it returns the composed
/// colorization color (blended with the afterglow and the opacity slider),
/// which is a different quantity — on this box `ColorizationColor` is
/// `0xC4680081`, whose alpha byte would be read as a channel by any caller
/// expecting an accent.
pub fn accent() ?Rgb {
    if (readDword(
        std.unicode.utf8ToUtf16LeStringLiteral("Software\\Microsoft\\Windows\\DWM"),
        std.unicode.utf8ToUtf16LeStringLiteral("AccentColor"),
    )) |v| return chrome_theme.accentFromDword(v);

    if (readDword(
        std.unicode.utf8ToUtf16LeStringLiteral(
            "Software\\Microsoft\\Windows\\CurrentVersion\\Explorer\\Accent",
        ),
        std.unicode.utf8ToUtf16LeStringLiteral("AccentColorMenu"),
    )) |v| return chrome_theme.accentFromDword(v);

    return null;
}

/// The accent to paint with: the system's, else `chrome_theme.default_accent`
/// (Windows' own default). Callers that just want a color use this; callers
/// that need to know whether the system answered use `accent()`.
pub fn accentOrDefault() Rgb {
    return accent() orelse chrome_theme.default_accent;
}

/// The cached accent, and the only entry point a PAINT path should call.
///
/// Two registry opens per painted control is the wrong shape for a value that
/// changes when the user visits Settings and never otherwise, and T305's
/// instruction is explicit: invalidate the chrome on the change notification
/// rather than re-read it on every paint. `invalidate()` is called from
/// `WM_DWMCOLORIZATIONCOLORCHANGED` (the accent itself) and
/// `WM_SETTINGCHANGE` (the light/dark flip, which arrives separately and can
/// carry an accent change with it).
///
/// Single-threaded by construction: every caller is on the UI thread, inside a
/// window procedure or a paint it drives. There is no lock because there is no
/// second thread that may read it, and adding one would imply otherwise.
var cached_accent: ?Rgb = null;

pub fn accentCached() Rgb {
    if (cached_accent) |c| return c;
    const c = accentOrDefault();
    cached_accent = c;
    return c;
}

/// Drop every cached system color: the accent AND the light/dark answer
/// (T2993). Both are read on paint paths and both move only when the user
/// visits Settings, so they share one invalidation and cannot be wired apart.
pub fn invalidate() void {
    cached_accent = null;
    cached_light = null;
}

/// The setting name Windows broadcasts when the apps light/dark theme or the
/// accent moves. Every other `WM_SETTINGCHANGE` shares the same message id.
const immersive_color_set = std.unicode.utf8ToUtf16LeStringLiteral("ImmersiveColorSet");

/// Is this `WM_SETTINGCHANGE` the one that carries a COLOR change?
///
/// `WM_SETTINGCHANGE` is broadcast for everything from an environment-variable
/// edit to a policy refresh — Ghoztty itself sends one from `PathInstaller`
/// after it repairs the user's PATH — and `repaintForColorChange` below is a
/// whole-window redraw. Reacting to the message id alone would put that redraw,
/// including every terminal pane, behind unrelated events.
///
/// A null `lparam` is treated as a color change: the parameter is documented as
/// optional, and a broadcast that declines to name its area is not evidence the
/// area was something else. The cost of the false positive is one repaint; the
/// cost of the false negative is chrome that stays stale until something else
/// happens to invalidate it, which is the whole defect (T307).
pub fn isColorSettingChange(lparam: isize) bool {
    if (lparam == 0) return true;
    const name: [*:0]const u16 = @ptrFromInt(@as(usize, @bitCast(lparam)));
    return w32.lstrcmpiW(name, immersive_color_set) == 0;
}

/// The one reaction a TOP-LEVEL window has to a system color change: drop the
/// process-global accent cache, then repaint the window AND EVERY CHILD.
///
/// `RDW_ALLCHILDREN` is the load-bearing half (T307). A child HWND never
/// receives the broadcast itself — `WM_SETTINGCHANGE` and
/// `WM_DWMCOLORIZATIONCOLORCHANGED` reach top-level windows only — so its owner
/// is the only place its repaint can come from. That covers the viewer's nav
/// bar and table-of-contents card (the selected row is drawn in the accent),
/// and the panels' EDIT/STATIC children, whose brushes come from a
/// `WM_CTLCOLOR*` that is only sent when the child repaints.
///
/// Whole-window rather than a rect, for the same reason: a window's accent is
/// not confined to its chrome row. `Window` paints the hero carousel's
/// selection border and hovered-tile wash from the accent well below the tab
/// strip, and a rect-limited invalidate left exactly that band stale.
///
/// Invalidate rather than paint: the caption and the strip are two disjoint
/// blits of one row (T205), and re-entering their painters from a notification
/// handler would run them outside the `WM_PAINT` ordering they were written
/// for.
///
/// And every LAYERED descendant again, on its own (T4331): a parent's
/// `RDW_ALLCHILDREN` does not cross into a child that has its own layer -
/// measured on the composition viewer, whose host takes an opaque layer for
/// the card mirror (T4084): the top-level redraw repainted nothing under the
/// host, the same redraw aimed at the host repainted its contents card.
pub fn repaintForColorChange(hwnd: w32.HWND) void {
    invalidate();
    _ = w32.RedrawWindow(
        hwnd,
        null,
        null,
        w32.RDW_INVALIDATE | w32.RDW_ERASE | w32.RDW_ALLCHILDREN,
    );
    _ = w32.EnumChildWindows(hwnd, &redrawIfLayered, 0);
}

/// `EnumChildWindows` visitor for `repaintForColorChange` (T4331): visits
/// every descendant, so a layered window nested under another is reached too.
fn redrawIfLayered(child: w32.HWND, _: isize) callconv(.winapi) i32 {
    const ex: u32 = @bitCast(w32.GetWindowLongW(child, w32.GWL_EXSTYLE));
    if (needsOwnRedraw(ex)) _ = w32.RedrawWindow(
        child,
        null,
        null,
        w32.RDW_INVALIDATE | w32.RDW_ERASE | w32.RDW_ALLCHILDREN,
    );
    return 1;
}

/// Whether a descendant with extended style `ex` is out of its parent's
/// `RDW_ALLCHILDREN` reach and needs a redraw of its own (T4331).
pub fn needsOwnRedraw(ex: u32) bool {
    return ex & w32.WS_EX_LAYERED != 0;
}

test "needsOwnRedraw: only a layered descendant is redrawn on its own (T4331)" {
    try std.testing.expect(needsOwnRedraw(w32.WS_EX_LAYERED));
    try std.testing.expect(needsOwnRedraw(w32.WS_EX_LAYERED | 0x100));
    try std.testing.expect(!needsOwnRedraw(0));
    try std.testing.expect(!needsOwnRedraw(0x100));
}

/// Read `HKCU\...\Themes\Personalize\AppsUseLightTheme`. True when the system
/// apps theme is light. A missing or erroring value is treated as light, which
/// is how the Personalize key reads before it is ever written.
///
/// Lives here rather than in `Window` because it is a live system color read
/// and this file is where those are — `Window.systemUsesLightTheme` delegates
/// to it, so the panels and the chrome cannot end up asking the OS two
/// different questions.
///
/// Cached (T2993): the chrome's caption, strip and desk painters each asked
/// this per paint, which was three registry open/query/close round trips per
/// elevated chrome paint. The cache shares `invalidate()` with the accent, and
/// every place that can learn of a flip calls it: each top-level window's
/// `WM_SETTINGCHANGE` (first thing, before anything in that handler reads the
/// answer), every dialog's color broadcast via `repaintForColorChange`, and
/// `Window.init` (a flip while no window was open to hear it).
var cached_light: ?bool = null;

pub fn usesLightTheme() bool {
    if (cached_light) |v| return v;
    const v = usesLightThemeLive();
    cached_light = v;
    return v;
}

/// The uncached registry read behind `usesLightTheme`. Paint paths never call
/// this directly.
pub fn usesLightThemeLive() bool {
    const subkey = std.unicode.utf8ToUtf16LeStringLiteral(
        "Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize",
    );
    const valname = std.unicode.utf8ToUtf16LeStringLiteral("AppsUseLightTheme");
    const v = readDword(subkey, valname) orelse return true;
    return v != 0; // 0 = dark, nonzero = light
}

/// The palette a PANEL paints from (T308): the Activity Monitor, the machine
/// chooser, the hero carousel band.
///
/// The two inputs are the same ones `Window.chromePalette` resolves the chrome
/// from — the surface `window-theme` puts the app on, and the accent the user
/// picked — so a panel and the window behind it cannot disagree about which
/// theme is in force. `theme` is `anytype` for the reason `chrome_theme.
/// chromeBase`'s is: it keeps the pure module free of a config import.
///
/// Deliberately NOT debug-tinted. T43's marker is the chrome band, which is the
/// surface a user looks at to tell a dev build from their own terminal; a
/// tinted dialog would put amber on surfaces the acceptance scripts measure as
/// the proxy for what ships.
/// Memoized on its INPUTS rather than invalidated by a message, unlike the
/// accent above. `resolve` runs a contrast search per derived color and the
/// panels call this per painted row, so re-deriving an unchanged palette is
/// pure waste. The light/dark input comes from `usesLightTheme`, whose cache
/// shares the accent's one `invalidate()` (T2993), so keying on the resolved
/// base still sees a flip on the next paint.
var panel_key: ?struct { base: Rgb, accent: Rgb } = null;
var panel_cache: panel_theme.Panel = undefined;

pub fn panelPalette(theme: anytype, terminal_bg: Rgb) panel_theme.Panel {
    const base = chrome_theme.chromeBase(theme, terminal_bg, usesLightTheme());
    const acc = accentCached();
    if (panel_key) |k| {
        if (k.base.eql(base) and k.accent.eql(acc)) return panel_cache;
    }
    panel_cache = panel_theme.resolve(base, acc);
    panel_key = .{ .base = base, .accent = acc };
    return panel_cache;
}

/// The panel palette for an APP: its `window-theme` and its terminal
/// background, which is what every panel and dialog in the app paints from
/// (T563).
///
/// `app` is `anytype` so this stays where the other live theme reads are
/// without importing `App.zig` back into it — a dependency that would be a
/// cycle, since `App` reaches this file through the dialogs. Every caller
/// passes `*App`.
///
/// Before T563 each panel wrote this two-line resolve out for itself; there
/// are now nine surfaces that need it (five small dialogs, the agent
/// integrations list, the update window, the command palette and the search
/// bar), and nine copies of a theme read is how two of them end up asking
/// different questions.
pub fn panelFor(app: anytype) panel_theme.Panel {
    const bg = app.config.background;
    return panelPalette(
        app.config.@"window-theme",
        .{ .r = bg.r, .g = bg.g, .b = bg.b },
    );
}

/// The `window-theme` values `chrome_theme.chromeBase` switches on, for the
/// callers that have no app config to read one from.
pub const SystemTheme = enum { auto, system, light, dark, ghostty };

/// The panel palette for a surface with NO app behind it: the standalone
/// update window and the startup-failure dialog, which run before (or without)
/// an `App` and therefore have no `window-theme` and no configured background
/// to derive from. `system` is the honest answer there — follow the OS apps
/// theme, which is what any app-less Windows dialog does.
pub fn panelSystem() panel_theme.Panel {
    return panelPalette(SystemTheme.system, .{ .r = 0, .g = 0, .b = 0 });
}

/// Put a top-level panel's DWM chrome on the same side of light/dark as the
/// surface it paints (T563).
///
/// Every dialog and panel used to set this attribute to a literal 1, which is
/// how a light-themed dialog ended up under a black title bar: the body
/// followed the theme and the caption did not. `Window.applyChromeTheme` has
/// derived it since T304; this is the same decision for the windows that are
/// not the main one, read off the palette they already resolved so the two
/// cannot disagree.
pub fn applyPanelChrome(hwnd: w32.HWND, p: panel_theme.Panel) void {
    const dark: u32 = if (color_math.isLight(p.bg)) 0 else 1;
    _ = w32.DwmSetWindowAttribute(
        hwnd,
        w32.DWMWA_USE_IMMERSIVE_DARK_MODE,
        @ptrCast(&dark),
        @sizeOf(u32),
    );
}

/// The uxtheme sub-app a common control (scrollbar, button, edit, list, combo)
/// is themed with, for a surface that is dark or light (T1374).
///
/// Pure, so the decision table is a unit test. A combo box takes the `CFD`
/// pair, which is the only sub-app whose drop-down list follows the theme;
/// every other control takes the `Explorer` pair. The light half is a NAMED
/// theme rather than "no theme" so the same call flips a control both ways -
/// a null sub-app would leave the dark one in force on a dark->light flip.
pub fn controlSubApp(dark: bool, combo: bool) [*:0]const u16 {
    const L = std.unicode.utf8ToUtf16LeStringLiteral;
    if (combo) return if (dark) L("DarkMode_CFD") else L("CFD");
    return if (dark) L("DarkMode_Explorer") else L("Explorer");
}

/// Is this window a combo box? Read off its class so every call site takes
/// the same answer without having to say which kind of control it made.
fn isComboBox(hwnd: w32.HWND) bool {
    var buf: [32]u16 = undefined;
    const n = w32.GetClassNameW(hwnd, &buf, buf.len);
    if (n <= 0) return false;
    const want = std.unicode.utf8ToUtf16LeStringLiteral("ComboBox");
    if (@as(usize, @intCast(n)) != want.len) return false;
    for (buf[0..want.len], want) |a, b| {
        if (std.ascii.toLower(@intCast(a & 0x7F)) != std.ascii.toLower(@intCast(b))) return false;
    }
    return true;
}

/// Theme one common control for a dark or light surface (T1374). Every
/// `SetWindowTheme` in the win32 frontend goes through here, so no surface can
/// pin its controls to a side the surface itself is not on.
pub fn applyControlThemeDark(hwnd: w32.HWND, dark: bool) void {
    _ = w32.SetWindowTheme(hwnd, controlSubApp(dark, isComboBox(hwnd)), null);
}

/// Theme one common control from the panel palette it sits on (T1374) — the
/// same light/dark reading `applyPanelChrome` takes for the frame, so the
/// caption, the surface and the controls on it cannot disagree.
pub fn applyControlTheme(hwnd: w32.HWND, p: panel_theme.Panel) void {
    applyControlThemeDark(hwnd, !color_math.isLight(p.bg));
}

/// The window classes whose look comes from a uxtheme sub-app. Only these are
/// re-themed on a flip: a static is painted from `WM_CTLCOLORSTATIC`, and a
/// custom class (a WebView host, our own painted controls) is not ours to
/// re-theme from a parent.
fn isThemedControlClass(hwnd: w32.HWND) bool {
    var buf: [32]u16 = undefined;
    const n = w32.GetClassNameW(hwnd, &buf, buf.len);
    if (n <= 0) return false;
    var name: [32]u8 = undefined;
    for (buf[0..@intCast(n)], 0..) |c, i| name[i] = std.ascii.toLower(@intCast(c & 0x7F));
    return isThemedControlName(name[0..@intCast(n)]);
}

fn isThemedControlName(lower: []const u8) bool {
    const names = [_][]const u8{
        "button",        "edit",           "combobox", "listbox", "scrollbar",
        "syslistview32", "systreeview32", "msctls_trackbar32", "msctls_updown32",
    };
    for (names) |want| if (std.mem.eql(u8, lower, want)) return true;
    return false;
}

/// Re-theme every direct child control of `parent` for palette `p` (T1374).
///
/// The theme is applied once at creation, so without this an OS apps-theme
/// flip repaints the surface and its text in the new palette while every
/// scrollbar, button and combo keeps the old side - the half-themed look this
/// task exists to remove. Called from each panel's color-change handler,
/// before its repaint.
pub fn rethemeControls(parent: w32.HWND, p: panel_theme.Panel) void {
    const dark = !color_math.isLight(p.bg);
    var child = w32.GetWindow(parent, w32.GW_CHILD);
    while (child) |c| : (child = w32.GetWindow(c, w32.GW_HWNDNEXT)) {
        if (isThemedControlClass(c)) applyControlThemeDark(c, dark);
    }
}

/// A `panel_theme` color as the COLORREF every GDI call wants.
pub fn cr(c: panel_theme.Rgb) u32 {
    return w32.RGB(c.r, c.g, c.b);
}

test "controlSubApp: dark and light, combo and not (T1374)" {
    const testing = std.testing;
    const L = std.unicode.utf8ToUtf16LeStringLiteral;
    const span = std.mem.span;
    try testing.expectEqualSlices(u16, L("DarkMode_Explorer"), span(controlSubApp(true, false)));
    try testing.expectEqualSlices(u16, L("Explorer"), span(controlSubApp(false, false)));
    try testing.expectEqualSlices(u16, L("DarkMode_CFD"), span(controlSubApp(true, true)));
    try testing.expectEqualSlices(u16, L("CFD"), span(controlSubApp(false, true)));
}

test "isThemedControlName: common controls in, statics and custom classes out (T1374)" {
    const testing = std.testing;
    try testing.expect(isThemedControlName("button"));
    try testing.expect(isThemedControlName("combobox"));
    try testing.expect(isThemedControlName("syslistview32"));
    try testing.expect(!isThemedControlName("static"));
    try testing.expect(!isThemedControlName("chrome_widgetwin_0"));
    try testing.expect(!isThemedControlName(""));
}

test "the control theme takes the same side as the panel it sits on (T1374)" {
    const testing = std.testing;
    const dark_p = panel_theme.resolve(chrome_theme.surface_dark, chrome_theme.default_accent);
    try testing.expect(!color_math.isLight(dark_p.bg));
    const light_base: Rgb = .{ .r = 0xF3, .g = 0xF3, .b = 0xF3 };
    const light_p = panel_theme.resolve(light_base, chrome_theme.default_accent);
    try testing.expect(color_math.isLight(light_p.bg));
}

test "panelPalette: memoized on its inputs, and it follows them" {
    const testing = std.testing;
    const Theme = enum { auto, system, light, dark, ghostty };
    const term: Rgb = .{ .r = 0x1E, .g = 0x1E, .b = 0x2E };

    const dark = panelPalette(Theme.dark, term);
    try testing.expectEqual(dark, panelPalette(Theme.dark, term));
    // A different base is a different palette, not the cached one.
    const light = panelPalette(Theme.light, term);
    try testing.expect(!light.bg.eql(dark.bg));
    try testing.expect(!light.text.eql(dark.text));
    // ...and going back re-resolves rather than handing back the light one.
    try testing.expectEqual(dark, panelPalette(Theme.dark, term));
}

test "accentCached: first read populates, invalidate forces a re-read" {
    const testing = std.testing;
    invalidate();
    try testing.expect(cached_accent == null);
    const first = accentCached();
    try testing.expectEqual(first, cached_accent.?);
    // Same answer from the cache as from the live read — the cache may not be
    // a different value, only a cheaper one.
    try testing.expectEqual(accentOrDefault(), accentCached());
    invalidate();
    try testing.expect(cached_accent == null);
    try testing.expectEqual(first, accentCached());
}

test "usesLightTheme: cached after the first read, invalidate drops it (T2993)" {
    const testing = std.testing;
    invalidate();
    try testing.expect(cached_light == null);
    const first = usesLightTheme();
    try testing.expectEqual(first, cached_light.?);
    // The cache answers what the registry answers - only cheaper.
    try testing.expectEqual(usesLightThemeLive(), usesLightTheme());
    // A stale value survives until invalidate, which is the point of a
    // cache - and invalidate is what makes the next read live again.
    cached_light = !first;
    try testing.expectEqual(!first, usesLightTheme());
    invalidate();
    try testing.expect(cached_light == null);
    try testing.expect(cached_accent == null);
    try testing.expectEqual(first, usesLightTheme());
}

test "isColorSettingChange: only the color broadcast, and case-insensitively" {
    const testing = std.testing;
    const L = std.unicode.utf8ToUtf16LeStringLiteral;
    const p = struct {
        fn f(s: [*:0]const u16) isize {
            return @bitCast(@intFromPtr(s));
        }
    }.f;

    try testing.expect(isColorSettingChange(p(L("ImmersiveColorSet"))));
    // Windows is not consistent about the casing across versions, and neither
    // is every third party that re-broadcasts it.
    try testing.expect(isColorSettingChange(p(L("immersivecolorset"))));
    // A broadcast that does not name its area could be anything, including a
    // color change — repainting once beats painting the old accent forever.
    try testing.expect(isColorSettingChange(0));

    // The noisy ones, which must NOT cost a whole-window redraw. "Environment"
    // is the one Ghoztty itself sends, from `PathInstaller`.
    try testing.expect(!isColorSettingChange(p(L("Environment"))));
    try testing.expect(!isColorSettingChange(p(L("Policy"))));
    try testing.expect(!isColorSettingChange(p(L("intl"))));
    // A prefix is not a match: the compare is whole-string.
    try testing.expect(!isColorSettingChange(p(L("Immersive"))));
    try testing.expect(!isColorSettingChange(p(L("ImmersiveColorSetExtra"))));
}

test "accentOrDefault falls back exactly when the system does not answer" {
    // Runs on the box, so it exercises the real registry read — but it cannot
    // assert a PARTICULAR accent without failing on anyone else's machine.
    // What is always true is the relationship between the two entry points,
    // and asserting it is what makes this file compile in the win32 lane.
    const testing = std.testing;
    if (accent()) |a| {
        try testing.expectEqual(a, accentOrDefault());
    } else {
        try testing.expectEqual(chrome_theme.default_accent, accentOrDefault());
    }
}

fn readDword(subkey: [*:0]const u16, valname: [*:0]const u16) ?u32 {
    var hkey: w32.HKEY = undefined;
    if (w32.RegOpenKeyExW(w32.HKEY_CURRENT_USER, subkey, 0, w32.KEY_READ, &hkey) !=
        w32.ERROR_SUCCESS) return null;
    defer _ = w32.RegCloseKey(hkey);

    var kind: u32 = 0;
    var val: u32 = 0;
    var cb: u32 = @sizeOf(u32);
    if (w32.RegQueryValueExW(hkey, valname, null, &kind, @ptrCast(&val), &cb) !=
        w32.ERROR_SUCCESS) return null;
    // A REG_DWORD that is not four bytes is not a color; treating a short read
    // as one would hand back three channels of uninitialized stack.
    if (kind != w32.REG_DWORD or cb != @sizeOf(u32)) return null;
    return val;
}
