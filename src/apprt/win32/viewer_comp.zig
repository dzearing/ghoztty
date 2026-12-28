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
//! On by default since T4081: `GHOZTTY_VIEWER_COMP=0` (or "false"/"off")
//! opts a viewer out, back to the child-window page. Every step that cannot
//! build the composition page (no composition host on the window, a runtime
//! without `ICoreWebView2Environment3`, a failed creation, a container the
//! tree will not take) falls back to the child-window page and logs which
//! step it was (`ViewerPane.startCompController`/`onCompControllerCompleted`).
const std = @import("std");
const builtin = @import("builtin");

/// The environment knob that opts a viewer OUT. Read once per pane, at the
/// moment its web view is created.
pub const env_knob = "GHOZTTY_VIEWER_COMP";

/// Whether a test hook's value asks for it: "1", "true" or "on".
pub fn knobOn(value: ?[]const u8) bool {
    const v = std.mem.trim(u8, value orelse return false, " \t\r\n");
    return std.mem.eql(u8, v, "1") or
        std.ascii.eqlIgnoreCase(v, "true") or
        std.ascii.eqlIgnoreCase(v, "on");
}

/// Whether `env_knob`'s value leaves the composition page on (T4081): unset,
/// or anything but "0"/"false"/"off" - the `pane_layer.knobAllows` shape.
pub fn knobAllows(value: ?[]const u8) bool {
    const v = std.mem.trim(u8, value orelse return true, " \t\r\n");
    return !(std.mem.eql(u8, v, "0") or
        std.ascii.eqlIgnoreCase(v, "false") or
        std.ascii.eqlIgnoreCase(v, "off"));
}

pub fn enabled() bool {
    if (comptime builtin.os.tag != .windows) return false;
    const raw = std.process.getEnvVarOwned(std.heap.page_allocator, env_knob) catch return knobAllows(null);
    defer std.heap.page_allocator.free(raw);
    return knobAllows(raw);
}

// ---------------------------------------------------------------------------
// The host faded across a divider drag (T4074)
// ---------------------------------------------------------------------------
//
// With the page and its address band both composition visuals, the viewer's
// host window still paints the same band with GDI underneath them, into the
// window tree. A divider drag moves that window with the window tree and the
// visuals with a composition commit, and DWM sometimes shows the window-tree
// move one compose before the commit: on the leg where the viewer grows, the
// host's band shows in the gutter a step ahead of the page and its bar
// (night-window films 2026-12-14: 18/1/0 such frames in the 1/4/9-pane
// vertical cells). Faded to alpha 1 for the drag, the host is still there
// for hit testing and focus but has nothing to show; it goes back to how it
// was when the drag ends.

/// Opt-out for the drag fade: "0"/"false"/"off" keeps the host opaque.
pub const drag_fade_knob = "GHOZTTY_VIEWER_DRAG_FADE";

pub fn dragFadeEnabled() bool {
    if (comptime builtin.os.tag != .windows) return false;
    const raw = std.process.getEnvVarOwned(std.heap.page_allocator, drag_fade_knob) catch return knobAllows(null);
    defer std.heap.page_allocator.free(raw);
    return knobAllows(raw);
}

/// What a viewer looks like when a divider drag starts.
pub const DragFadeState = struct {
    /// The page is a visual in the window's composition tree.
    comp_page: bool,
    /// The window has a composition host, and it is the one the page hangs in.
    host_current: bool,
    /// The address band visual is up over the page.
    band_live: bool,
    /// The address field is being edited, so its real EDIT must show.
    edit_hole: bool,
};

/// Why the host must stay as it is for this drag, or null when it may be
/// faded: only while every pixel it would show is drawn by a visual over it.
pub fn dragFadeRefusal(s: DragFadeState) ?[]const u8 {
    if (!s.comp_page) return "the page is a child window";
    if (!s.host_current) return "no current composition host";
    if (!s.band_live) return "the address band is GDI";
    if (s.edit_hole) return "the address field is being edited";
    return null;
}

test "T4074: the host fades for a drag only while visuals draw all of it" {
    const all: DragFadeState = .{ .comp_page = true, .host_current = true, .band_live = true, .edit_hole = false };
    try std.testing.expect(dragFadeRefusal(all) == null);
    var s = all;
    s.comp_page = false;
    try std.testing.expect(dragFadeRefusal(s) != null);
    s = all;
    s.host_current = false;
    try std.testing.expect(dragFadeRefusal(s) != null);
    s = all;
    s.band_live = false;
    try std.testing.expect(dragFadeRefusal(s) != null);
    s = all;
    s.edit_hole = true;
    try std.testing.expect(dragFadeRefusal(s) != null);
    // The opt-out reads like the composition page's own.
    try std.testing.expect(knobAllows(null));
    try std.testing.expect(!knobAllows("0"));
    try std.testing.expect(!knobAllows("off"));
}

// ---------------------------------------------------------------------------
// The screen-reader fallback (T4092, decision D112)
// ---------------------------------------------------------------------------
//
// WebView2's automation provider for a composition-hosted page is empty
// (runtime 158, measured on T4080: no properties, no children), so a
// composition-hosted page is silent to Narrator, NVDA and JAWS. Until a
// runtime carries the page, a viewer created while a screen reader is running
// is window-hosted - readable, with the divider-drag lag the composition path
// fixes - and every other viewer gets the composition path.
//
// The signal is `SPI_GETSCREENREADER`, which Narrator, NVDA and JAWS all set.
// NOT `UiaClientsAreListening()`: measured TRUE on this box with no screen
// reader running (2026-12-05) - some client is always registered for events
// on a Windows 11 desktop - so keying on it would turn the composition path
// off for everyone and bring the flicker back. It is logged beside the choice
// and never decides it.

/// Test hook: "1" makes a viewer read a screen reader as running, so an
/// acceptance script can drive the fallback on a box with none
/// (viewer-comp.ps1 arm SR). Read once per pane, like `env_knob`. Debug
/// builds only.
pub const screen_reader_test_knob = "GHOZTTY_TEST_SCREEN_READER";

/// How a viewer's page is hosted, and why.
pub const Hosting = enum {
    /// A visual in the window's composition tree.
    composition,
    /// WebView2's own child window, because `GHOZTTY_VIEWER_COMP=0` opted
    /// the viewer out.
    window_knob_off,
    /// WebView2's own child window, because a screen reader is running and
    /// a composition-hosted page would be silent to it.
    window_screen_reader,

    pub fn composed(self: Hosting) bool {
        return self == .composition;
    }
};

/// The hosting a new viewer gets: composition only when asked for and no
/// screen reader is running. A screen reader outranks the knob, so the
/// T4081 default flip cannot silence a page.
pub fn choose(knob: bool, screen_reader: bool) Hosting {
    if (!knob) return .window_knob_off;
    if (screen_reader) return .window_screen_reader;
    return .composition;
}

/// Test hook (T4084): "1" withholds the card mirror, so a viewer's cards sit
/// under a composition-hosted page the way they did before T4084 - the
/// negative control of `divider-flicker.ps1 -Live -FindCard -Control cards`.
/// Debug builds only.
pub const no_card_mirror_test_knob = "GHOZTTY_TEST_NO_CARD_MIRROR";

pub fn cardMirrorWithheld() bool {
    if (comptime builtin.os.tag != .windows) return false;
    if (comptime builtin.mode != .Debug) return false;
    const a = std.heap.page_allocator;
    const raw = std.process.getEnvVarOwned(a, no_card_mirror_test_knob) catch return false;
    defer a.free(raw);
    return knobOn(raw);
}

/// Test hook (T4099): the path of a file whose contents read like the knob
/// ("1" = a screen reader is running). Read at every ask, so a script can
/// START or STOP the stand-in screen reader under a running app, then post
/// the `WM_SETTINGCHANGE` a real one sends. Debug builds only.
pub const screen_reader_test_file = "GHOZTTY_TEST_SCREEN_READER_FILE";

/// Whether the screen-reader test hook is set (by `knobOn`'s values): the
/// env knob, or the file it names (T4099).
pub fn screenReaderForced() bool {
    if (comptime builtin.os.tag != .windows) return false;
    // A test hook: debug builds only, like every GHOZTTY_TEST_* seam.
    if (comptime builtin.mode != .Debug) return false;
    const a = std.heap.page_allocator;
    if (std.process.getEnvVarOwned(a, screen_reader_test_knob)) |raw| {
        defer a.free(raw);
        if (knobOn(raw)) return true;
    } else |_| {}
    const path = std.process.getEnvVarOwned(a, screen_reader_test_file) catch return false;
    defer a.free(path);
    var buf: [16]u8 = undefined;
    const file = std.fs.cwd().openFile(path, .{}) catch return false;
    defer file.close();
    const n = file.readAll(&buf) catch return false;
    return knobOn(buf[0..n]);
}

// ---------------------------------------------------------------------------
// Re-hosting an open viewer (T4099)
// ---------------------------------------------------------------------------
//
// `choose` runs when a viewer's web view is created. A screen reader started
// or stopped AFTER that leaves the page on the wrong path - a composition
// page a screen reader reads as empty, or a child-window page that lags the
// divider once nobody needs it. On the `WM_SETTINGCHANGE` such a change
// raises, each open viewer asks again, and one whose answer moved rebuilds
// its web view on the new path, at the address it is showing now and at the
// scroll offset it had.

/// `SPI_SETSCREENREADER`: the `WM_SETTINGCHANGE` wparam a screen reader
/// starting or stopping raises.
pub const spi_setscreenreader: usize = 0x0047;

/// Whether a viewer whose web view was made as `chosen` must be rebuilt now
/// that `choose` says `now`. Only the composed/window line matters: the two
/// window reasons put the page in the same place.
pub fn needsRehost(chosen: Hosting, now: Hosting) bool {
    return chosen.composed() != now.composed();
}

/// The script that reads the page's scroll offset before a re-host. Its
/// `ExecuteScript` result is the JSON `[x,y]`.
pub const scroll_read_js = "[window.scrollX, window.scrollY]";

pub const Scroll = struct { x: i32 = 0, y: i32 = 0 };

/// Parse `scroll_read_js`'s result: `[x,y]`, either number possibly
/// fractional (a zoomed page). Null for anything else - `null` from a page
/// that threw, a string - and the re-host then lands at the top.
pub fn parseScroll(json: []const u8) ?Scroll {
    const t = std.mem.trim(u8, json, " \t\r\n");
    if (t.len < 5 or t[0] != '[' or t[t.len - 1] != ']') return null;
    var it = std.mem.splitScalar(u8, t[1 .. t.len - 1], ',');
    const xs = it.next() orelse return null;
    const ys = it.next() orelse return null;
    if (it.next() != null) return null;
    const x = std.fmt.parseFloat(f64, std.mem.trim(u8, xs, " ")) catch return null;
    const y = std.fmt.parseFloat(f64, std.mem.trim(u8, ys, " ")) catch return null;
    if (!std.math.isFinite(x) or !std.math.isFinite(y)) return null;
    const clamp = struct {
        fn f(v: f64) i32 {
            return @intFromFloat(std.math.clamp(@round(v), 0, 1e9));
        }
    }.f;
    return .{ .x = clamp(x), .y = clamp(y) };
}

/// The script that puts the page back at `s` once the rebuilt web view has
/// loaded. A rendered document can still be growing (pictures, a diff the
/// worker is reading), so it tries again every 50 ms for two seconds until
/// the offset holds. Its result is where the page is right after the first
/// try, as `[x,y]`, for the log.
pub fn scrollRestoreJs(buf: []u8, s: Scroll) ![]const u8 {
    return std.fmt.bufPrint(buf,
        "(function(x,y){{var n=0;function go(){{window.scrollTo(x,y);" ++
        "if(Math.abs(window.scrollY-y)>1&&n++<40)setTimeout(go,50);}}go();" ++
        "return [window.scrollX,window.scrollY];}})({d},{d})", .{ s.x, s.y });
}

test "T4099: only a move across the composed/window line rebuilds" {
    try std.testing.expect(needsRehost(.composition, .window_screen_reader));
    try std.testing.expect(needsRehost(.window_screen_reader, .composition));
    try std.testing.expect(!needsRehost(.composition, .composition));
    try std.testing.expect(!needsRehost(.window_screen_reader, .window_screen_reader));
    try std.testing.expect(!needsRehost(.window_knob_off, .window_screen_reader));
}

test "T4099: a screen reader starting or stopping moves an open viewer, knob on" {
    try std.testing.expect(needsRehost(choose(true, false), choose(true, true)));
    try std.testing.expect(needsRehost(choose(true, true), choose(true, false)));
    // Knob off: a screen reader changes nothing.
    try std.testing.expect(!needsRehost(choose(false, false), choose(false, true)));
}

test "T4099: the scroll read parses whole and fractional offsets" {
    try std.testing.expectEqual(Scroll{ .x = 0, .y = 120 }, parseScroll("[0,120]").?);
    try std.testing.expectEqual(Scroll{ .x = 3, .y = 241 }, parseScroll(" [2.6, 240.5] ").?);
    try std.testing.expectEqual(Scroll{ .x = 0, .y = 0 }, parseScroll("[-4,0]").?);
}

test "T4099: anything but [x,y] is no scroll" {
    try std.testing.expect(parseScroll("null") == null);
    try std.testing.expect(parseScroll("\"[0,1]\"") == null);
    try std.testing.expect(parseScroll("[1]") == null);
    try std.testing.expect(parseScroll("[1,2,3]") == null);
    try std.testing.expect(parseScroll("[a,b]") == null);
    try std.testing.expect(parseScroll("") == null);
}

test "T4099: the restore script carries the offset" {
    var buf: [512]u8 = undefined;
    const js = try scrollRestoreJs(&buf, .{ .x = 0, .y = 340 });
    try std.testing.expect(std.mem.endsWith(u8, js, "(0,340)"));
    try std.testing.expect(std.mem.indexOf(u8, js, "window.scrollTo(x,y)") != null);
}

test "T4092: composition only when asked for and no screen reader is running" {
    try std.testing.expectEqual(Hosting.composition, choose(true, false));
    try std.testing.expect(choose(true, false).composed());
}

test "T4092: a screen reader outranks the knob" {
    try std.testing.expectEqual(Hosting.window_screen_reader, choose(true, true));
    try std.testing.expect(!choose(true, true).composed());
}

test "T4092: knob off is the window page whatever the screen reader says" {
    try std.testing.expectEqual(Hosting.window_knob_off, choose(false, false));
    try std.testing.expectEqual(Hosting.window_knob_off, choose(false, true));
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

/// Where the page's own visual sits inside its container (T4151): at the
/// page's Bounds origin (host client pixels), (0, 0) before there are any. A
/// composition-hosted web view takes its size from the Bounds and its
/// position from the visual it hangs on, so this is what puts the page under
/// the address band - and lines its drawn pixels up with `pagePoint`, which
/// maps input relative to the same origin.
pub fn pageVisualAt(page: ?Rect) Point {
    const p = page orelse return .{ .x = 0, .y = 0 };
    return .{ .x = p.left, .y = p.top };
}

/// The flat colour laid behind a composition-hosted page inside its
/// container (T4152), from the page's top down: the page's own background,
/// 0xRRGGBB. A divider drag places the container at the slot's new size a
/// frame or more before the web view has rendered that size, so a page that
/// grew leaves a strip past its old edge; without this the strip shows
/// whatever is under the pane layer - the host's own surface, which as an
/// opaque layer (the card mirror's, T4084) is unpainted black there. This is
/// the composition-tree form of the HWND path's grown-strip paint (T2654):
/// the lag reads as page. Null - nothing laid - while the page is not an
/// opaque, ready page: on glass the host's sheet must show through a
/// see-through page, before ready the host's own paint is what shows, and
/// over the error card the page is down anyway.
pub const Backdrop = struct { rgb: u32, top: i32 };

pub fn pageBackdrop(ready: bool, on_glass: bool, fill_rgb: u32, page: ?Rect) ?Backdrop {
    if (!ready or on_glass) return null;
    const p = page orelse return null;
    return .{ .rgb = fill_rgb & 0xFFFFFF, .top = p.top };
}

test "T4152: an opaque ready page gets its own colour behind it, from its top" {
    const page: Rect = .{ .left = 0, .top = 45, .right = 800, .bottom = 1039 };
    try std.testing.expectEqual(Backdrop{ .rgb = 0xE8E0C0, .top = 45 }, pageBackdrop(true, false, 0xE8E0C0, page).?);
    // Only the colour bits.
    try std.testing.expectEqual(@as(u32, 0xFFFFFF), pageBackdrop(true, false, 0xFFFFFFFF, page).?.rgb);
    // No bar: from the host's top.
    try std.testing.expectEqual(@as(i32, 0), pageBackdrop(true, false, 0, .{ .left = 0, .top = 0, .right = 8, .bottom = 8 }).?.top);
}

test "T4152: no backdrop on glass, before ready, or with no page bounds" {
    const page: Rect = .{ .left = 0, .top = 45, .right = 800, .bottom = 1039 };
    try std.testing.expect(pageBackdrop(true, true, 0xFFFFFF, page) == null);
    try std.testing.expect(pageBackdrop(false, false, 0xFFFFFF, page) == null);
    try std.testing.expect(pageBackdrop(true, false, 0xFFFFFF, null) == null);
}

test "T4151: the page's visual sits at its Bounds origin, under the band" {
    // The T4084 film's page: Bounds top=45, host 1039 tall.
    const page: Rect = .{ .left = 0, .top = 45, .right = 800, .bottom = 1039 };
    const at = pageVisualAt(page);
    try std.testing.expectEqual(Point{ .x = 0, .y = 45 }, at);
    // Drawn from there at the Bounds' size, the page ends at the host's
    // bottom - no see-through strip under it.
    try std.testing.expectEqual(page.bottom, at.y + (page.bottom - page.top));
    // And the drawn page's top-left pixel is the one input maps to (0, 0).
    try std.testing.expectEqual(Point{ .x = 0, .y = 0 }, pagePoint(page, at, false).?);
    try std.testing.expectEqual(Point{ .x = 0, .y = 0 }, pageVisualAt(null));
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

/// Whether an upload (a repaint of the bar) writes the band's offset. Only
/// the first one, which hangs a fresh visual at the origin: after that the
/// offset belongs to whoever moves the page - the layout pass's
/// `placeCompPage`, or the divider drag's thread writing the page and its
/// riders on the compositor clock - and a repaint that wrote back the last
/// pass's copy, with a commit, put the bar a drag step behind the page on
/// the frames it landed (T4078's night-window film, Le 7-8 a drag).
pub fn bandUploadMoves(first: bool) bool {
    return first;
}

test "T4078: a repaint of the bar never moves the band, except the first" {
    try std.testing.expect(bandUploadMoves(true));
    try std.testing.expect(!bandUploadMoves(false));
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

// ---------------------------------------------------------------------------
// The contents card's slide over the page (T4095)
// ---------------------------------------------------------------------------

/// Where the compact contents card's compositor slide hangs: on the viewer
/// host's own DirectComposition target (`viewer_toc_comp.Host`), or in the
/// window's pane layer in front of the page (`chrome_comp.Host.slideUpload`).
pub const SlideLayer = enum { host, pane };

/// A composition-hosted page is a visual in the pane layer, which composes
/// over everything the host's own target shows - so with the page there the
/// slide must hang there too, or it runs under the page and the card pops
/// in when it ends (T4095). Only while the page's container is in the
/// host's current tree: a rebuilt host re-attaches the page at its next
/// placement, and until then the host target is the card's only stage.
pub fn slideLayer(page_composed: bool, page_current: bool) SlideLayer {
    return if (page_composed and page_current) .pane else .host;
}

test "T4095: a composed page takes the slide into the pane layer" {
    try std.testing.expectEqual(SlideLayer.pane, slideLayer(true, true));
    // The HWND path keeps the host's own target, over its child page.
    try std.testing.expectEqual(SlideLayer.host, slideLayer(false, false));
    try std.testing.expectEqual(SlideLayer.host, slideLayer(false, true));
    // A page container from a rebuilt host's tree is no stage to hang in.
    try std.testing.expectEqual(SlideLayer.host, slideLayer(true, false));
}

// ---------------------------------------------------------------------------
// The viewer's own cards over the page (T4084)
// ---------------------------------------------------------------------------
//
// The pane layer composes over every child window, so the find card, the
// contents card and anything else the host parents over the page would be
// under it. A mirror of the host's own surface (its children draw into it)
// hangs in front of the page, shown only where those cards are.

/// How many cards the mirror can show at once: one piece visual each.
pub const max_cards = 4;

/// One card the mirror shows (T4094): its window rect in host-client
/// pixels, and the corner radius of the rounded region its window is cut to
/// (0 for a square card). The radius is the region's own number - the find
/// card's `viewer_find.cornerRegion`, the compact contents card's `RgnKey.r`
/// - so the mirror rounds exactly where the window does.
pub const Card = struct {
    rect: Rect,
    radius: f32 = 0,
};

/// One piece of the mirror: the card cut to the host, with a radius per
/// corner - top-left, top-right, bottom-left, bottom-right.
pub const Piece = struct {
    rect: Rect = empty,
    radii: [4]f32 = .{ 0, 0, 0, 0 },
};

/// The mirror's pieces (host-client pixels): each of `cards` cut to the
/// host's `w` x `h` client, the empty ones dropped, at most `max_cards` of
/// them. A hidden host shows none. Unused pieces are `empty`. `dropped`
/// counts the cards past the limit, which stay under the page.
///
/// Inside a rounded card's corners the host's surface holds the host's own
/// fill, not the page (the card window's region keeps them unpainted), so a
/// square piece would put four specks of pane colour over the page (T4094).
/// Each piece rounds at its card's radius - except a corner the host's edge
/// cut away, which is no corner of the card's.
pub fn cardPieces(cards: []const Card, w: i32, h: i32, shown: bool, dropped: *usize) [max_cards]Piece {
    var out: [max_cards]Piece = .{Piece{}} ** max_cards;
    dropped.* = 0;
    if (!shown) return out;
    const client: Rect = .{ .left = 0, .top = 0, .right = w, .bottom = h };
    var n: usize = 0;
    for (cards) |c| {
        const r = intersect(c.rect, client);
        if (isEmpty(r)) continue;
        if (n == max_cards) {
            dropped.* += 1;
            continue;
        }
        out[n] = .{ .rect = r, .radii = pieceRadii(c, r) };
        n += 1;
    }
    return out;
}

/// The corner radii of `piece`, `card` cut to the host: a corner whose two
/// edges are both the card's own keeps the card's radius, never more than
/// half the piece's shortest side; a corner on a cut edge is square.
pub fn pieceRadii(card: Card, piece: Rect) [4]f32 {
    if (!(card.radius > 0)) return .{ 0, 0, 0, 0 };
    const shortest: f32 = @floatFromInt(@max(@min(piece.right - piece.left, piece.bottom - piece.top), 0));
    const r = @min(card.radius, shortest / 2);
    const l = piece.left == card.rect.left;
    const t = piece.top == card.rect.top;
    const rt = piece.right == card.rect.right;
    const b = piece.bottom == card.rect.bottom;
    return .{
        if (t and l) r else 0,
        if (t and rt) r else 0,
        if (b and l) r else 0,
        if (b and rt) r else 0,
    };
}

/// The page container's clip: the host's whole client while it shows a
/// page, nothing while it is hidden or shows the error card instead - the
/// card is painted into the host, under the pane layer, so a page left up
/// would cover it.
pub fn pageShows(host_shown: bool, failed: bool) bool {
    return host_shown and !failed;
}

/// Whether a `WM_WINDOWPOSCHANGED` on the host owes the page a placement
/// (T4647): a show or hide by a position call. The page's clip reads the
/// host's visibility (`pageShows`), and until now it was written only on
/// `WM_SIZE`/`WM_MOVE` - which a show or hide at the same rect never sends.
/// Hero mode stacks every leaf at the hero rect and steps by flipping
/// `SWP_SHOWWINDOW`/`SWP_HIDEWINDOW` alone, so the pane stepped away from
/// kept its page on screen over the new hero, and the pane stepped to drew
/// nothing, until a workspace switch re-placed every page. A terminal's tree
/// visual has followed the same message since T2553.
pub fn placeOnPosChange(flags: u32, hosted: bool) bool {
    const show_hide: u32 = 0x0040 | 0x0080; // SWP_SHOWWINDOW | SWP_HIDEWINDOW
    return hosted and flags & show_hide != 0;
}

test "T4647: a show or hide by a position call places a hosted page; a plain move or an HWND page does not" {
    try std.testing.expect(placeOnPosChange(0x0080 | 0x0001 | 0x0002, true)); // hide, no size, no move
    try std.testing.expect(placeOnPosChange(0x0040 | 0x0001 | 0x0002, true)); // show, no size, no move
    try std.testing.expect(!placeOnPosChange(0x0001 | 0x0004, true)); // a move: WM_MOVE places it
    try std.testing.expect(!placeOnPosChange(0x0080, false)); // the HWND path has no page visual
}

test "T4084: cardPieces keeps the cards on the host, at most four" {
    var dropped: usize = 0;
    const find_card: Rect = .{ .left = 500, .top = 50, .right = 790, .bottom = 110 };
    const toc_card: Rect = .{ .left = 0, .top = 45, .right = 240, .bottom = 600 };
    const p = cardPieces(&.{ .{ .rect = find_card }, .{ .rect = toc_card } }, 800, 600, true, &dropped);
    try std.testing.expectEqual(find_card, p[0].rect);
    try std.testing.expectEqual(toc_card, p[1].rect);
    try std.testing.expect(isEmpty(p[2].rect) and isEmpty(p[3].rect));
    try std.testing.expectEqual(@as(usize, 0), dropped);
    // A card past the host's edge (a pane narrowing under a divider drag) is
    // cut to it; one wholly off it shows nothing.
    const q = cardPieces(&.{ .{ .rect = .{ .left = 700, .top = 50, .right = 990, .bottom = 110 } }, .{ .rect = .{ .left = 900, .top = 0, .right = 950, .bottom = 40 } } }, 800, 600, true, &dropped);
    try std.testing.expectEqual(Rect{ .left = 700, .top = 50, .right = 800, .bottom = 110 }, q[0].rect);
    try std.testing.expect(isEmpty(q[1].rect));
}

test "T4084: cardPieces shows nothing for a hidden host and counts what it drops" {
    var dropped: usize = 0;
    const c: Rect = .{ .left = 0, .top = 0, .right = 10, .bottom = 10 };
    for (cardPieces(&.{.{ .rect = c }}, 800, 600, false, &dropped)) |r| try std.testing.expect(isEmpty(r.rect));
    const five = [_]Card{.{ .rect = c }} ** 5;
    const p = cardPieces(&five, 800, 600, true, &dropped);
    for (p) |r| try std.testing.expectEqual(c, r.rect);
    try std.testing.expectEqual(@as(usize, 1), dropped);
}

test "T4094: a rounded card's piece rounds at the card's radius, a square one does not" {
    var dropped: usize = 0;
    const find_card: Card = .{ .rect = .{ .left = 500, .top = 50, .right = 790, .bottom = 110 }, .radius = 14 };
    const gutter: Card = .{ .rect = .{ .left = 0, .top = 45, .right = 240, .bottom = 600 } };
    const p = cardPieces(&.{ find_card, gutter }, 800, 600, true, &dropped);
    try std.testing.expectEqual([4]f32{ 14, 14, 14, 14 }, p[0].radii);
    try std.testing.expectEqual([4]f32{ 0, 0, 0, 0 }, p[1].radii);
    // Unused pieces are square and empty.
    try std.testing.expectEqual([4]f32{ 0, 0, 0, 0 }, p[2].radii);
}

test "T4094: a corner the host's edge cut away is square" {
    var dropped: usize = 0;
    // Past the right edge: the left corners are the card's, the right ones
    // are the host's edge running through the card.
    const p = cardPieces(&.{.{ .rect = .{ .left = 700, .top = 50, .right = 990, .bottom = 110 }, .radius = 14 }}, 800, 600, true, &dropped);
    try std.testing.expectEqual([4]f32{ 14, 0, 14, 0 }, p[0].radii);
    // Past the top: only the bottom corners stay round.
    const q = cardPieces(&.{.{ .rect = .{ .left = 10, .top = -20, .right = 300, .bottom = 40 }, .radius = 14 }}, 800, 600, true, &dropped);
    try std.testing.expectEqual([4]f32{ 0, 0, 14, 14 }, q[0].radii);
}

test "T4094: a piece never rounds past half its shortest side" {
    // A card cut down to a 10 px sliver keeps its own corners at 5, the
    // stadium the region degrades to (viewer_find.cornerRegion clamps the
    // same way), never a radius larger than the piece.
    const r = pieceRadii(.{ .rect = .{ .left = 0, .top = 0, .right = 200, .bottom = 10 }, .radius = 14 }, .{ .left = 0, .top = 0, .right = 200, .bottom = 10 });
    try std.testing.expectEqual([4]f32{ 5, 5, 5, 5 }, r);
    // An empty piece has nothing to round.
    try std.testing.expectEqual([4]f32{ 0, 0, 0, 0 }, pieceRadii(.{ .rect = empty, .radius = 14 }, empty));
}

test "T4084: the page hides under the error card" {
    try std.testing.expect(pageShows(true, false));
    try std.testing.expect(!pageShows(true, true));
    try std.testing.expect(!pageShows(false, false));
}

test "T4081: the composition page is the default; only 0, false or off opts out" {
    try std.testing.expect(knobAllows(null));
    try std.testing.expect(knobAllows(""));
    try std.testing.expect(knobAllows("1"));
    try std.testing.expect(knobAllows(" on\r\n"));
    try std.testing.expect(!knobAllows("0"));
    try std.testing.expect(!knobAllows(" FALSE\r\n"));
    try std.testing.expect(!knobAllows("off"));
    // The default reaches `choose` as a composed page, and the screen reader
    // still outranks it (T4092).
    try std.testing.expectEqual(Hosting.composition, choose(knobAllows(null), false));
    try std.testing.expectEqual(Hosting.window_screen_reader, choose(knobAllows(null), true));
    try std.testing.expectEqual(Hosting.window_knob_off, choose(knobAllows("0"), false));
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

// ---------------------------------------------------------------------------
// The rest of the page's input (T4079)
// ---------------------------------------------------------------------------
//
// A composition-hosted page gets no window messages, so touch and pen
// (`SendPointerInput`) and OLE drag and drop (`ICoreWebView2CompositionController3`)
// are forwarded by the host the way the mouse is. All of it is in page
// coordinates: relative to the page's bounds origin.

/// Whether a `WM_POINTER*` message goes to the page: inside it, or wherever
/// it is while the contact that went down on the page is still down (`held`),
/// and always for the up and leave that end one, so the page never keeps a
/// pointer that left it in contact.
pub fn pointerPoint(page: Rect, at: Point, msg: u32, held: bool) ?Point {
    const ends = msg == 0x0247 or msg == 0x024A; // WM_POINTERUP, WM_POINTERLEAVE
    return pagePoint(page, at, held or ends);
}

/// `r` moved by `-dx`, `-dy`: a screen rectangle made relative to a page
/// whose origin is at `dx`, `dy` on screen.
pub fn toPage(r: Rect, dx: i32, dy: i32) Rect {
    return .{ .left = r.left - dx, .top = r.top - dy, .right = r.right - dx, .bottom = r.bottom - dy };
}

/// A page-relative pixel point in the digitizer's HIMETRIC units: scaled by
/// the device rectangle over the display rectangle `GetPointerDeviceRects`
/// gives, as the WebView2 sample host does. A degenerate display rectangle
/// (a device that reported none) leaves the point unscaled.
pub fn himetric(p: Point, display: Rect, device: Rect) Point {
    const dw: i64 = display.right - display.left;
    const dh: i64 = display.bottom - display.top;
    if (dw <= 0 or dh <= 0) return p;
    const hw: i64 = device.right - device.left;
    const hh: i64 = device.bottom - device.top;
    return .{
        .x = @intCast(@divTrunc(@as(i64, p.x) * hw, dw)),
        .y = @intCast(@divTrunc(@as(i64, p.y) * hh, dh)),
    };
}

/// The OLE drop effects a forwarded drag answers with when the page has
/// none to give (no controller revision 3, or the call failed): nothing.
pub const drop_effect_none: u32 = 0;

test "T4079: pointerPoint forwards inside the page and ends a contact anywhere" {
    const page: Rect = .{ .left = 0, .top = 40, .right = 300, .bottom = 240 };
    // Inside: page-relative.
    const in = pointerPoint(page, .{ .x = 10, .y = 50 }, 0x0246, false).?;
    try std.testing.expectEqual(@as(i32, 10), in.x);
    try std.testing.expectEqual(@as(i32, 10), in.y);
    // Over the address band, no contact held: not the page's.
    try std.testing.expect(pointerPoint(page, .{ .x = 10, .y = 5 }, 0x0246, false) == null);
    try std.testing.expect(pointerPoint(page, .{ .x = 10, .y = 5 }, 0x0245, false) == null);
    // A held contact dragged out still updates the page.
    try std.testing.expectEqual(@as(i32, -35), pointerPoint(page, .{ .x = 10, .y = 5 }, 0x0245, true).?.y);
    // The up and the leave always go, so the page never strands a contact.
    try std.testing.expect(pointerPoint(page, .{ .x = 900, .y = 5 }, 0x0247, false) != null);
    try std.testing.expect(pointerPoint(page, .{ .x = 900, .y = 5 }, 0x024A, false) != null);
}

test "T4079: toPage makes a screen rectangle page-relative" {
    const r = toPage(.{ .left = 110, .top = 220, .right = 130, .bottom = 250 }, 100, 200);
    try std.testing.expectEqual(Rect{ .left = 10, .top = 20, .right = 30, .bottom = 50 }, r);
}

test "T4079: himetric scales by device over display and survives a blank display" {
    // A 1920x1080 display over a 50800x28575 HIMETRIC digitizer (~26.46/px).
    const display: Rect = .{ .left = 0, .top = 0, .right = 1920, .bottom = 1080 };
    const device: Rect = .{ .left = 0, .top = 0, .right = 50800, .bottom = 28575 };
    const h = himetric(.{ .x = 100, .y = 40 }, display, device);
    try std.testing.expectEqual(@as(i32, 2645), h.x);
    try std.testing.expectEqual(@as(i32, 1058), h.y);
    const same = himetric(.{ .x = 7, .y = 9 }, .{ .left = 0, .top = 0, .right = 0, .bottom = 0 }, device);
    try std.testing.expectEqual(@as(i32, 7), same.x);
    try std.testing.expectEqual(@as(i32, 9), same.y);
}
