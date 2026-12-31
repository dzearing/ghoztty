//! The viewer pane's navigation bar (T159, design P3): an owner-painted
//! native child window carrying back / forward / reload / home and a real
//! `EDIT` control for the address field.
//!
//! Native, not web content, by pinned decision: chrome rendered inside the
//! WebView2 would have to be injected into arbitrary third-party pages, would
//! fight their CSS and z-index, and would put the address field inside the
//! very content it navigates. Precedents for the shape of this file are
//! `RenameDialog.zig` (the EDIT handling) and `BannerOverlay.zig` (the
//! icon-button painting); the geometry lives in `viewer_nav_layout.zig` where
//! it asserts at every scale without a window.
//!
//! ## Who does what
//!
//! The bar OWNS its controls and their painting. The PANE owns the content
//! inset the bar's band costs, and what the buttons mean —
//! every click lands back on `ViewerPane` (`goBack`, `goForward`,
//! `reloadFromChrome`, `goHome`, `navigateFromAddress`). The main message
//! loop owns the two keystrokes an EDIT cannot see the house way
//! (Enter/Escape, routed via `owningEdit` exactly like the rename dialog's
//! `handleKey`) and the click-selects-all ordering (see `noteClick`).
const ViewerNavBar = @This();

const std = @import("std");
const Allocator = std.mem.Allocator;

const w32 = @import("win32.zig");
const system_colors = @import("system_colors.zig");
// Test-only (T467): the class-level resize/redraw probe. Imported at file
// scope so its own positive and negative controls are queued into the win32
// test lane along with the class test below.
const class_redraw = @import("class_redraw.zig");
const color_math = @import("color_math.zig");
const chrome_theme = @import("chrome_theme.zig");
const banner_card = @import("banner_card.zig");
const pane_elevation = @import("pane_elevation.zig");
const type_ramp = @import("type_ramp.zig");
const icon_button = @import("icon_button.zig");
const icon_paint = @import("icon_button_paint.zig");
const chrome_button_paint = @import("chrome_button_paint.zig");
const layout_mod = @import("viewer_nav_layout.zig");
const field_mod = @import("viewer_nav_field.zig");
const viewer_nav = @import("viewer_nav.zig");
const viewer_accel = @import("viewer_accel.zig");
const tooltip_window = @import("tooltip_window.zig");
const ViewerPane = @import("ViewerPane.zig");
const input = @import("../../input.zig");
const utf16_text = @import("utf16_text.zig");
const resize_paint = @import("resize_paint.zig");
const viewer_comp = @import("viewer_comp.zig");

const log = std.log.scoped(.viewer_nav);

pub const CLASS_NAME = std.unicode.utf8ToUtf16LeStringLiteral("GhozttyViewerNav");
const class_name_utf8 = "GhozttyViewerNav";

/// Select the whole address once a focus-gaining click has fully finished.
/// Posted by the main loop's `WM_LBUTTONUP` intercept, never sent: the EDIT
/// must finish its own click tracking (which places a caret and would wipe
/// the selection) before this arrives — the same ordering lesson Mac's
/// `selectAddressWhenClickCompletes` encodes.
pub const WM_APP_SELECT_ALL: u32 = w32.WM_APP + 1;

/// Open the "…" overflow menu (T1159). POSTED from the button's mouse-up
/// rather than tracked inside it: `TrackPopupMenuEx` runs its own modal loop,
/// and starting one from inside a click handler that still owns the bar's
/// press state leaves that state frozen under the menu for as long as it is
/// up. The same reason `ViewerPane` posts its own menu openers.
pub const WM_APP_OVERFLOW_MENU: u32 = w32.WM_APP + 2;

const edit_id: usize = 1;

/// The idle EDIT's deferred move (T2538, `syncEdit`): one beat after the band
/// last moved, so a drag's steps never pay for it.
const edit_sync_timer: usize = 0x2538;
const edit_sync_ms: u32 = 120;

/// The drag-hidden bar's return (T2767, `settle`): the same beat after the
/// band last moved. `WM_EXITSIZEMOVE` settles it at once; this covers a drag
/// that pauses, and a size loop whose end never arrives.
const bar_settle_timer: usize = 0x2767;

/// Bytes the tooltip log line may hold: every button in the strip, each a name
/// and two rects at roughly 70 bytes. Sized with headroom because the writer
/// that fills it drops what does not fit WITHOUT saying so — and this line is
/// the acceptance script's only oracle, so a silent truncation would read as a
/// missing tooltip rather than as a short buffer (T817 took the strip from
/// seven buttons to ten).
const tip_log_cap: usize = 1024;

/// A button's tooltip tool id, in this bar's own tool space. Keyed on the
/// button so the strip's shape can change without renumbering anything: the
/// contents toggle, Reveal and the diff controls all come and go.
fn tipId(b: layout_mod.Button) usize {
    // Widened BEFORE the offset: the enum's tag is a small unsigned int, and
    // `+ 2` on the last button overflows it rather than producing the next id.
    return @as(usize, @intFromEnum(b)) + 2;
}

/// UTF-16 units one tooltip's text may hold. "Reveal in File Explorer — " or
/// "Home — back to " plus a full path, with room to spare.
const tip_text_cap: usize = 320;

/// Bytes of home location the bar keeps for Home's tooltip. A destination too
/// long to hold is dropped rather than truncated (`setHome`), the same rule
/// `setRevealFile` applies to an over-long path.
const home_cap: usize = 512;

hwnd: w32.HWND,
edit: w32.HWND,
pane: *ViewerPane,
alloc: Allocator,

/// History state, pushed by the pane from `HistoryChanged`. A button with
/// nowhere to go paints dim and answers no click.
can_back: bool = false,
can_forward: bool = false,

/// Whether the leading contents toggle is shown (T160): true only while the
/// pane's TOC is in its compact overlay layout, pushed by the pane.
show_contents: bool = false,

/// Where the Home button would go (T639), pushed by the pane whenever its
/// recorded home changes. Empty => no recorded home, and Home's tooltip drops
/// its destination clause.
home: [home_cap]u8 = undefined,
home_len: usize = 0,

/// Whether the compact contents card is open, and whether this pane is a diff
/// (T639). Both are the contents toggle's tooltip talking: the toggle names
/// the action it would perform, and a diff pane's card lists files.
contents_open: bool = false,
diff_mode: bool = false,

/// Whether the diff pane is rendering side by side (T817), pushed by the pane
/// with `diff_mode` through `setDiffControls`. The layout toggle paints the
/// arrangement the pane is IN and its tooltip names the one it would go to, so
/// this is both the glyph and half the wording.
diff_split: bool = false,

/// The local file the Reveal in File Explorer button would show (T1802),
/// pushed by the pane on every location change. Empty => the pane is showing a
/// website, a diff, or nothing, and the button is ABSENT: a button that could
/// do nothing would be a lie.
reveal_file: [std.fs.max_path_bytes]u8 = undefined,
reveal_file_len: usize = 0,

/// The bar's tooltips, and the one control that shows them all. ONE TOOL PER
/// PRESENT BUTTON (T639): a strip where one of six buttons explains itself and
/// five do not is a defect by the design system's one-treatment-per-control
/// rule, even though each button in isolation looked fine. Created on first
/// use and kept for the bar's life; `tip_text` is the buffer comctl32 reads
/// through, so it must outlive every message the control sends itself.
tip: ?w32.HWND = null,
tip_text: [layout_mod.button_count][tip_text_cap:0]u16 = undefined,
tip_added: [layout_mod.button_count]bool = [_]bool{false} ** layout_mod.button_count,

/// The last tooltip line handed to the log, so a bounds sync that changes
/// nothing does not repeat it. The line is the acceptance script's only oracle
/// (see `logTips`).
tip_log: [tip_log_cap]u8 = undefined,
tip_log_len: usize = 0,

hover: ?layout_mod.Button = null,
pressed: ?layout_mod.Button = null,
tracking: bool = false,

/// Set by the main loop's `WM_LBUTTONDOWN` intercept when the click landed
/// on an UNFOCUSED address field; consumed on the matching `WM_LBUTTONUP`.
/// A click into an already-focused field just places the caret (the browser
/// omnibox rule, both halves).
select_on_up: bool = false,

/// The scale the font and layout were last built for; rebuilt when the
/// pane's monitor changes.
scale: f32 = 0,
font: ?*anyopaque = null, // HFONT (CreateFontW's own return shape)
/// The glass band's pixels (T2521), kept across paints. A divider or
/// window-edge drag repaints the bar at a new width on every step, so the
/// band is blitted from memory rather than from a DIB section made and
/// destroyed per paint - and since T2695 a repaint with nothing under the bar
/// moved (hover, press, an address change) reuses them without rendering.
glass: pane_elevation.GlassHeadCache = .{},
edit_brush: ?w32.HBRUSH = null,

/// Whether the address field is a live window on screen (T2538). Only while it
/// holds focus: the rest of the time the EDIT is HIDDEN and the bar paints it
/// itself, by having the hidden control print into the band (`paintField`), so
/// a window-edge drag moves one visible window and paints once. Two visible
/// child windows were ~0.33 ms of every layout pass in the EDIT's move and show
/// alone. The hidden EDIT is still moved with the bar - a hidden move is cheap
/// - so its rect, its text and its scroll stay the truth every reader uses,
/// and the field it prints is the field the user would see.
editing: bool = false,

/// Where `place` last laid the field out (bar-local), and whether the hidden
/// EDIT has not been moved there yet (`syncEdit`).
field_rect: ?w32.RECT = null,
edit_stale: bool = false,

/// Whether a window-edge drag has the bar window hidden (T2767), and the width
/// its band was last laid out at. While it is, the viewer host paints the band
/// in its own paint (`paintDeferred`) and the bar window is neither moved nor
/// painted: as a child window it cost ~0.2 ms of move and a BeginPaint/EndPaint
/// of its own on every pass. `settle` puts it back at its true rect.
deferred: bool = false,
deferred_w: i32 = 0,
deferred_h: i32 = 0,
/// A live layout pass (divider drag, fold glide) left the tooltip rects for
/// the settle timer (T2838): ~0.4 ms a pass for tips nobody can hover while
/// the mouse is dragging. `tip_w` is the width they are owed at.
tip_owed: bool = false,
tip_w: i32 = 0,

/// The idle field's pixels (T2538): the EDIT printed once, `cache_w` wide -
/// wide enough for all of its text - and re-printed only when its text,
/// theme, font or height changes. A paint at any narrower width is two blits
/// (`field_cache.compose`), never a print, so a drag repaints the field from
/// memory. `cache_k` is the right margin plus border the narrower field ends in.
cache_dc: ?w32.HDC = null,
cache_bmp: ?*anyopaque = null,
cache_old: ?*anyopaque = null,
cache_w: i32 = 0,
cache_h: i32 = 0,
cache_k: i32 = 0,
cache_dirty: bool = true,

/// The band's back buffer (T2550): a top-down 32bpp DIB section the whole bar
/// is painted into, then put on screen with ONE blit. Painting straight into
/// the window DC cost a GDI call per button against the redirection surface
/// plus a `StretchDIBits` of the glass; here the glass is copied into the
/// section's own pixels and the window DC sees a single `BitBlt`. Grown in
/// `back_step` columns and never shrunk, so a drag does not reallocate per step.
back_dc: ?w32.HDC = null,
back_bmp: ?*anyopaque = null,
back_old: ?*anyopaque = null,
back_bits: ?[*]u32 = null,
back_w: i32 = 0,
back_h: i32 = 0,

// Theme, derived from the pane's background in `applyTheme`.
bar_rgb: color_math.Rgb = .{ .r = 0x20, .g = 0x20, .b = 0x20 },
field_rgb: color_math.Rgb = .{ .r = 0x1A, .g = 0x1A, .b = 0x1A },
text_ref: u32 = 0x00FFFFFF,
secondary_ref: u32 = 0x00AAAAAA,
dark: bool = true,

var class_registered: bool = false;

fn registerClass(hinstance: ?w32.HINSTANCE) void {
    if (class_registered) return;
    const wc = w32.WNDCLASSEXW{
        .cbSize = @sizeOf(w32.WNDCLASSEXW),
        // CS_HREDRAW | CS_VREDRAW (T467): the bar's whole layout is
        // `Layout.init(scale, width, shown)` - the buttons are anchored to the
        // right edge and the address field stretches between them - so a width
        // change makes every pixel stale, not just the strip the resize
        // uncovers. `place()` moves with `SWP_NOREDRAW` and repaints the
        // whole band itself in THIS frame (T1392/T2531), so the class style
        // is the backstop for any other resize: it makes the region the
        // whole client rather than the sliver the widen uncovered.
        .style = w32.CS_HREDRAW | w32.CS_VREDRAW,
        .lpfnWndProc = &wndProc,
        .cbClsExtra = 0,
        .cbWndExtra = 0,
        .hInstance = hinstance,
        .hIcon = null,
        .hCursor = w32.LoadCursorW(null, w32.IDC_ARROW),
        .hbrBackground = null, // every pixel painted in WM_PAINT
        .lpszMenuName = null,
        .lpszClassName = CLASS_NAME,
        .hIconSm = null,
    };
    if (w32.RegisterClassExW(&wc) == 0) {
        log.warn("viewer nav class registration failed", .{});
        return;
    }
    class_registered = true;
}

/// Create the bar as a VISIBLE child of the pane's host window. Null when any
/// window cannot be created — the pane then simply has no chrome, which
/// degrades to the pre-T159 world rather than to a crash.
///
/// Visible from birth since T1185: the bar is part of every viewer pane's
/// frame, so there is no state in which it is created and not shown, and no
/// `setVisible` to get that wrong from.
pub fn create(
    alloc: Allocator,
    pane: *ViewerPane,
    hinstance: ?w32.HINSTANCE,
    parent: w32.HWND,
) ?*ViewerNavBar {
    registerClass(hinstance);
    if (!class_registered) return null;

    const self = alloc.create(ViewerNavBar) catch return null;

    const hwnd = w32.CreateWindowExW(
        0,
        CLASS_NAME,
        std.unicode.utf8ToUtf16LeStringLiteral(""),
        w32.WS_CHILD | w32.WS_VISIBLE_STYLE,
        0,
        0,
        0,
        0,
        parent,
        null,
        hinstance,
        null,
    ) orelse {
        alloc.destroy(self);
        return null;
    };

    const edit = w32.CreateWindowExW(
        0,
        std.unicode.utf8ToUtf16LeStringLiteral("EDIT"),
        std.unicode.utf8ToUtf16LeStringLiteral(""),
        // Hidden from birth (T2538): the field is a window on screen only
        // while it is being edited - see `editing`.
        w32.WS_CHILD | w32.ES_AUTOHSCROLL | w32.WS_BORDER,
        0,
        0,
        0,
        0,
        hwnd,
        @ptrFromInt(edit_id),
        hinstance,
        null,
    ) orelse {
        _ = w32.DestroyWindow(hwnd);
        alloc.destroy(self);
        return null;
    };

    // The placeholder a blank browser pane shows ("Enter URL", Mac parity).
    // wparam TRUE keeps it visible while the empty field is focused, which is
    // exactly the blank pane's opening state.
    _ = w32.SendMessageW(
        edit,
        w32.EM_SETCUEBANNER,
        1,
        @bitCast(@intFromPtr(std.unicode.utf8ToUtf16LeStringLiteral("Enter URL"))),
    );

    self.* = .{
        .hwnd = hwnd,
        .edit = edit,
        .pane = pane,
        .alloc = alloc,
    };
    for (&self.tip_text) |*t| t[0] = 0;
    _ = w32.SetWindowLongPtrW(hwnd, w32.GWLP_USERDATA, @bitCast(@intFromPtr(self)));
    self.applyTheme();
    return self;
}

pub fn destroy(self: *ViewerNavBar) void {
    // Clear the back-pointer FIRST: DestroyWindow delivers messages
    // (WM_KILLFOCUS, WM_COMMAND) synchronously, and they must not find a
    // half-dead object.
    _ = w32.SetWindowLongPtrW(self.hwnd, w32.GWLP_USERDATA, 0);
    // The tooltip is a POPUP owned by the bar, not a child of it, so
    // DestroyWindow(self.hwnd) does not take it down — and it subclassed the
    // bar, so it has to go first.
    if (self.tip) |t| {
        _ = w32.DestroyWindow(t);
        self.tip = null;
    }
    _ = w32.DestroyWindow(self.hwnd); // destroys the EDIT with it
    if (self.font) |f| _ = w32.DeleteObject(@ptrCast(f));
    if (self.edit_brush) |b| _ = w32.DeleteObject(@ptrCast(b));
    self.freeCache();
    self.freeBack();
    self.glass.deinit(self.alloc);
    self.alloc.destroy(self);
}

fn fromHwnd(hwnd: w32.HWND) ?*ViewerNavBar {
    const v = w32.GetWindowLongPtrW(hwnd, w32.GWLP_USERDATA);
    if (v == 0) return null;
    return @ptrFromInt(@as(usize, @bitCast(v)));
}

/// The bar whose ADDRESS FIELD is `hwnd`, if any. The main message loop's
/// routing hook: an EDIT's parent of our class carries the bar in its
/// userdata, so no window list has to be walked (there is one nav bar per
/// viewer pane, not one per app).
pub fn owningEdit(hwnd: w32.HWND) ?*ViewerNavBar {
    const parent = w32.GetParent(hwnd) orelse return null;
    var name: [24:0]u16 = undefined;
    const n = w32.GetClassNameW(parent, &name, name.len);
    if (n <= 0) return null;
    const expect = std.unicode.utf8ToUtf16LeStringLiteral(class_name_utf8);
    if (!std.mem.eql(u16, name[0..@intCast(n)], expect)) return null;
    const self = fromHwnd(parent) orelse return null;
    if (self.edit != hwnd) return null;
    return self;
}

// -------------------------------------------------------------------------
// Theme & layout
// -------------------------------------------------------------------------

/// Re-derive every color from the pane's background. Called at creation and
/// whenever the pane's color scheme changes — the same one-source rule the
/// banner card follows (its fill IS this fill).
pub fn applyTheme(self: *ViewerNavBar) void {
    const bg = self.pane.bg;
    self.dark = !color_math.isLight(bg);
    self.bar_rgb = banner_card.fillColor(bg);
    const text = chrome_theme.textOn(self.bar_rgb);
    const secondary = chrome_theme.textSecondaryOn(self.bar_rgb);
    self.text_ref = w32.RGB(text.r, text.g, text.b);
    self.secondary_ref = w32.RGB(secondary.r, secondary.g, secondary.b);
    // The field sits a step off the band — darker in dark mode, lighter in
    // light — so it reads as a well, not as paint missing from the band.
    const d: i32 = if (self.dark) -14 else 14;
    self.field_rgb = .{
        .r = icon_button.shadeChannel(self.bar_rgb.r, d),
        .g = icon_button.shadeChannel(self.bar_rgb.g, d),
        .b = icon_button.shadeChannel(self.bar_rgb.b, d),
    };
    if (self.edit_brush) |b| _ = w32.DeleteObject(@ptrCast(b));
    self.edit_brush = w32.CreateSolidBrush(w32.RGB(
        self.field_rgb.r,
        self.field_rgb.g,
        self.field_rgb.b,
    ));
    system_colors.applyControlThemeDark(self.edit, self.dark);
    self.cache_dirty = true;
    _ = w32.InvalidateRect(self.hwnd, null, 1);
}

/// Which conditional buttons this bar is currently showing — the one place
/// the two flags become the layout's input, so the paint, the hit test and the
/// placement cannot disagree about the strip they are describing.
pub fn shown(self: *const ViewerNavBar) layout_mod.Shown {
    return .{
        .contents = self.show_contents,
        .diff = self.diff_mode,
        .reveal = self.reveal_file_len > 0,
    };
}

/// What `place` and the paint it forces cost (T2521), summed over a layout
/// pass for `GHOZTTY_RESIZE_TRACE`'s `resize trace viewer` line: the window
/// resets it when a pass opens, beside `ViewerPane.sync_cost`. The bar is
/// moved and repainted on every step of a window-edge drag, so each part of
/// that is a share of a frame. `bar_ns` and `edit_ns` are the two moves,
/// `paint_ns` the one repaint of the band they share (T2531); `glass_ns` and
/// `buttons_ns` are the bar's part of that paint, split.
pub const PlaceCost = struct {
    bar_ns: u64 = 0,
    edit_ns: u64 = 0,
    tip_ns: u64 = 0,
    paint_ns: u64 = 0,
    glass_ns: u64 = 0,
    buttons_ns: u64 = 0,
    paints: u32 = 0,
};
pub var place_cost: PlaceCost = .{};

/// What the hosts' paints of drag-hidden bands cost (T2767), summed until the
/// window's next `resize trace viewer` line reads and clears it: that paint
/// runs after the pass that laid the band out, so `place_cost` (reset when a
/// pass opens) never sees it.
pub const HostBandCost = struct {
    ns: u64 = 0,
    paints: u32 = 0,
};
pub var host_band_cost: HostBandCost = .{};

fn tnow() ?std.time.Instant {
    return std.time.Instant.now() catch null;
}

fn tsince(from: ?std.time.Instant) u64 {
    const s = from orelse return 0;
    const now = std.time.Instant.now() catch return 0;
    return now.since(s);
}

/// The bar's and the field's rects, bar-relative for the field, as `place`
/// last left them or as Windows reports them now.
pub const Placement = struct {
    bar: w32.RECT,
    edit: w32.RECT,
};

/// Whether `place` owes the band a repaint (T2531): any change to either rect
/// - size OR position - or a rect Windows would not report. The moves go out
/// with `SWP_NOREDRAW`, so nothing else repaints a field that only slid
/// sideways; a pure-function answer keeps that from being forgotten.
pub fn placementChanged(old: ?Placement, new: Placement) bool {
    const o = old orelse return true;
    return !std.meta.eql(o, new);
}

/// The bar as Windows reports it, and the field as `place` last laid it out.
/// The field is NOT read back from the EDIT (T2538): an idle EDIT is moved
/// late, by `syncEdit`, so its rect may legitimately trail the band's.
fn currentPlacement(self: *const ViewerNavBar) ?Placement {
    var br: w32.RECT = undefined;
    if (w32.GetWindowRect(self.hwnd, &br) == 0) return null;
    const f = self.field_rect orelse return null;
    return .{
        .bar = .{ .left = 0, .top = 0, .right = br.right - br.left, .bottom = br.bottom - br.top },
        .edit = f,
    };
}

/// Move the EDIT to the field `place` last laid out, if it is not there yet.
/// Immediate while the field is being edited; otherwise deferred to
/// `edit_sync_timer` so a drag moves no EDIT at all (T2538) - the rect is
/// still the truth a beat after the band stops moving, and `beginEdit` syncs
/// it before the control is ever shown.
fn syncEdit(self: *ViewerNavBar) void {
    _ = w32.KillTimer(self.hwnd, edit_sync_timer);
    if (!self.edit_stale) return;
    const f = self.field_rect orelse return;
    self.edit_stale = false;
    const flags = w32.SWP_NOACTIVATE | w32.SWP_NOZORDER | w32.SWP_NOREDRAW | w32.SWP_NOCOPYBITS;
    _ = w32.SetWindowPos(self.edit, null, f.left, f.top, f.right - f.left, f.bottom - f.top, flags);
}

/// What `place` asks `RedrawWindow` for (T2550): the whole band, painted now,
/// and the field's own frame and client only while the field is a live window.
pub fn redrawFlags(editing: bool) u32 {
    const band = w32.RDW_INVALIDATE | w32.RDW_UPDATENOW;
    return if (editing) band | w32.RDW_FRAME | w32.RDW_ALLCHILDREN else band;
}

/// Whether `place` hides the bar window and leaves its band to the host
/// (T2767): inside a window-edge drag's size loop, and never while the field
/// is being edited - the live EDIT is a child of the bar and has to stay on
/// screen and move with the band under the user's typing. Pure, so the rule is
/// testable without a window.
pub fn deferWhileSizing(in_size_loop: bool, editing: bool) bool {
    return in_size_loop and !editing;
}

/// Whether `place` hides the bar for a LIVE layout pass too (T2922): the
/// held bounds sync of a divider drag or a fold glide (T2838), where the bar's
/// own move and paint were ~0.5 ms of every pass that resized the viewer. The
/// host paints the band synchronously in that same pass (`place`), so the band
/// moves with the pane exactly as the bar window did. Never while editing, and
/// `GHOZTTY_LIVE_NAV_NODEFER` keeps the bar live there for an A/B on one build.
pub fn deferWhileLive(live_layout: bool, editing: bool, nodefer: bool) bool {
    return live_layout and !editing and !nodefer;
}

var live_nodefer_state: ?bool = null;
fn liveNavStaysLive() bool {
    if (live_nodefer_state) |v| return v;
    const v = std.process.hasNonEmptyEnvVarConstant("GHOZTTY_LIVE_NAV_NODEFER");
    live_nodefer_state = v;
    return v;
}

/// Put a drag-hidden bar back (T2767): at the rect `place` last laid out, shown
/// without activation, painted now, its tooltips moved. A no-op when the bar is
/// not hidden, so the pane can call it at every `WM_EXITSIZEMOVE`.
pub fn settle(self: *ViewerNavBar) void {
    _ = w32.KillTimer(self.hwnd, bar_settle_timer);
    if (!self.deferred) {
        // A live pass's owed tooltips (T2838), the bar itself never hidden.
        if (self.tip_owed) {
            self.tip_owed = false;
            self.syncTip(layout_mod.Layout.init(self.scale, self.tip_w, self.shown()));
        }
        return;
    }
    self.tip_owed = false;
    self.deferred = false;
    const l = layout_mod.Layout.init(self.scale, self.deferred_w, self.shown());
    const flags = w32.SWP_NOACTIVATE | w32.SWP_NOZORDER | w32.SWP_NOREDRAW | w32.SWP_NOCOPYBITS | w32.SWP_SHOWWINDOW;
    _ = w32.SetWindowPos(self.hwnd, null, 0, 0, self.deferred_w, l.bar_h, flags);
    _ = w32.RedrawWindow(self.hwnd, null, null, redrawFlags(self.editing));
    self.syncTip(l);
}

/// The band, into the viewer host's own paint DC at its top-left, while a drag
/// has the bar window hidden (T2767). The same `paintBuffered` the bar's own
/// WM_PAINT runs - the band is a pure function of its width and state, and on
/// glass its slice of the sheet is the host's top-left - so the pixels are the
/// pixels the window would have painted. False (nothing drawn) otherwise.
pub fn paintDeferred(self: *ViewerNavBar, hdc: w32.HDC) bool {
    if (!self.deferred or self.deferred_w <= 0) return false;
    const t = tnow();
    const l = layout_mod.Layout.init(self.scale, self.deferred_w, self.shown());
    self.paintBuffered(hdc, self.deferred_w, l.bar_h);
    host_band_cost.paints +|= 1;
    host_band_cost.ns +|= tsince(t);
    return true;
}

/// Position the bar across the top of the pane and its EDIT inside it.
/// Idempotent and cheap; the pane calls it from every bounds sync while the
/// bar is visible.
///
/// Both moves go out with `SWP_NOREDRAW` and the band is then painted ONCE,
/// bar and field together, in this frame (T2531). The T1392 contract still
/// holds - a drag never shows the bar a frame late, because the repaint is
/// synchronous (`RDW_UPDATENOW`) rather than left to the next idle - but it
/// used to be met twice over: `chrome_reposition.place` on the bar forced its
/// paint, then the same call on the field forced a second one, each with its
/// own BeginPaint/EndPaint and GDI flush. On a window-edge drag (ReleaseSafe,
/// `resize-sync-onscreen.ps1`, 128 passes) that took the bar's share of a
/// pass from ~1.45 ms to ~1.14 ms median.
pub fn place(self: *ViewerNavBar, width: i32, scale: f32) void {
    const sizing = deferWhileSizing(self.pane.in_size_loop, self.editing);
    const live = !sizing and deferWhileLive(self.pane.live_layout, self.editing, liveNavStaysLive());
    const hide = (sizing or live) and !resize_paint.navStaysLive();
    // Leaving a drag by any road other than `settle` (the field took focus, a
    // pass after the loop ended): the window comes back first, and the
    // ordinary path below compares against where it really is.
    if (!hide and self.deferred) self.settle();
    const l = layout_mod.Layout.init(scale, width, self.shown());
    const field_w = @max(l.address.right - l.address.left, 0);
    const want: Placement = .{
        .bar = .{ .left = 0, .top = 0, .right = width, .bottom = l.bar_h },
        .edit = .{
            .left = l.address.left,
            .top = l.address.top,
            .right = l.address.left + field_w,
            .bottom = l.address.bottom,
        },
    };
    const changed = placementChanged(self.currentPlacement(), want);
    const flags = w32.SWP_NOACTIVATE | w32.SWP_NOZORDER | w32.SWP_NOREDRAW | w32.SWP_NOCOPYBITS;
    var t = tnow();
    if (self.field_rect == null or !std.meta.eql(self.field_rect.?, want.edit)) {
        if (self.field_rect) |old| {
            if (old.bottom - old.top != want.edit.bottom - want.edit.top) self.cache_dirty = true;
        }
        self.field_rect = want.edit;
        self.edit_stale = true;
        // The field first: shrinking the bar first would clip it for nothing.
        if (self.editing) self.syncEdit() else _ = w32.SetTimer(self.hwnd, edit_sync_timer, edit_sync_ms, null);
    }
    // Shown only while it is being edited (T2538); otherwise the band paints
    // it. In the minimum band the field is not painted at all (T1159), and an
    // EDIT moved to zero width is still a focusable control that draws a caret
    // at the band's left edge, so it stays hidden there even while focused.
    self.syncEditVisible(field_w);
    place_cost.edit_ns +|= tsince(t);
    if (self.scale != scale) self.applyScaleFont(scale);
    if (hide) {
        // A window-edge drag (T2767): no move, no paint of the bar's own, no
        // tooltip sync - the host paints the band, and `settle` does the rest
        // a beat after the band stops moving. Hiding is paid once a drag.
        t = tnow();
        const first = !self.deferred;
        if (first) {
            self.deferred = true;
            _ = w32.ShowWindow(self.hwnd, w32.SW_HIDE);
        }
        const resized = self.deferred_w != width or self.deferred_h != l.bar_h;
        self.deferred_w = width;
        self.deferred_h = l.bar_h;
        _ = w32.SetTimer(self.hwnd, bar_settle_timer, edit_sync_ms, null);
        // Only a band that changed size is asked for: every host paint lays
        // the band (`paintDeferred`) over its own sheet whatever else it was
        // painting for, so an unchanged band is never left stale - and
        // invalidating it on every pass bought a whole-client glass paint
        // for passes that resized nothing in this pane (measured: +26 sheet
        // paints over a 128-pass film).
        if (first or resized) if (self.pane.hwnd) |host| {
            const band = w32.RECT{ .left = 0, .top = 0, .right = width, .bottom = l.bar_h };
            // A live pass (T2922) has no size loop pumping the host's paint
            // between steps: the band is painted now, in the pass that moved
            // the pane, straight into the host's DC - only the band, which is
            // all the bar's own `RDW_UPDATENOW` paint ever drew. (A host
            // WM_PAINT here lays the whole client: measured ~0.45 ms dearer
            // than the bar it replaced.) The first pass also has the hide's
            // own invalidation under the bar, and the band covers it.
            if (live) {
                if (w32.GetDC(host)) |hdc| {
                    defer _ = w32.ReleaseDC(host, hdc);
                    _ = self.paintDeferred(hdc);
                    _ = w32.ValidateRect(host, &band);
                } else _ = w32.InvalidateRect(host, &band, 0);
            } else _ = w32.InvalidateRect(host, &band, 0);
        };
        place_cost.bar_ns +|= tsince(t);
        return;
    }
    t = tnow();
    // The move is ~0.2 ms of a pass whatever the flags say (T2550 measured
    // SWP_NOSENDCHANGING plus a handled WM_WINDOWPOSCHANGED: no change) - it
    // is the cost of being a child window at all.
    if (changed) _ = w32.SetWindowPos(self.hwnd, null, 0, 0, width, l.bar_h, flags);
    place_cost.bar_ns +|= tsince(t);
    t = tnow();
    // `CS_HREDRAW | CS_VREDRAW` is what used to make a width change stale
    // everywhere; with `SWP_NOREDRAW` that is now said here, explicitly: the
    // whole bar, painted now. The field's frame and client (`RDW_FRAME |
    // RDW_ALLCHILDREN`) only while it is a window on screen - an idle field is
    // the band's own paint (T2538), and walking a hidden child is paid for
    // nothing (T2550).
    if (changed) _ = w32.RedrawWindow(self.hwnd, null, null, redrawFlags(self.editing));
    place_cost.paint_ns +|= tsince(t);
    t = tnow();
    if (deferTipWhileLive(self.pane.live_layout)) {
        self.tip_owed = true;
        self.tip_w = width;
        _ = w32.SetTimer(self.hwnd, bar_settle_timer, edit_sync_ms, null);
    } else {
        self.tip_owed = false;
        self.syncTip(l);
    }
    place_cost.tip_ns +|= tsince(t);
}

/// Whether `place` leaves the tooltip rects to the settle timer (T2838):
/// inside a live layout pass, where the mouse is busy dragging and nobody
/// can hover a button. Pure, so the rule is testable without a window.
pub fn deferTipWhileLive(live_layout: bool) bool {
    return live_layout;
}

fn applyScaleFont(self: *ViewerNavBar, scale: f32) void {
    {
        self.scale = scale;
        if (self.font) |f| _ = w32.DeleteObject(@ptrCast(f));
        const ramp = type_ramp.body(scale);
        self.font = w32.CreateFontW(
            -ramp.height,
            0,
            0,
            0,
            ramp.weight,
            0,
            0,
            0,
            0,
            0,
            0,
            0,
            0,
            std.unicode.utf8ToUtf16LeStringLiteral(type_ramp.face),
        );
        if (self.font) |f| _ = w32.SendMessageW(self.edit, w32.WM_SETFONT, @intFromPtr(f), 1);
        self.fieldChanged();
    }
}

// -------------------------------------------------------------------------
// State pushed by the pane
// -------------------------------------------------------------------------

/// New back/forward availability (from `HistoryChanged`).
pub fn setHistory(self: *ViewerNavBar, back: bool, forward: bool) void {
    if (self.can_back == back and self.can_forward == forward) return;
    self.can_back = back;
    self.can_forward = forward;
    _ = w32.InvalidateRect(self.hwnd, null, 1);
}

/// Show or drop the leading contents toggle (T160), and say what it would do
/// (T639): `open` is whether the card is showing, `diff` whether this pane's
/// card lists changed files rather than headings. The pane follows a presence
/// change with a bounds sync, whose `place` re-lays the strip around it; the
/// other two only re-word the tooltip, so they are synced here.
pub fn setContentsButton(self: *ViewerNavBar, show: bool, open: bool, diff: bool) void {
    if (self.show_contents == show and self.contents_open == open and
        self.diff_mode == diff) return;
    self.show_contents = show;
    self.contents_open = open;
    self.diff_mode = diff;
    self.syncTip(self.currentLayout());
    _ = w32.InvalidateRect(self.hwnd, null, 1);
}

/// Whether this pane is a diff, and which layout it is rendering in (T817).
/// The first decides whether the three diff controls exist at all, so a change
/// to it changes the STRIP's shape — which is why this returns whether the
/// presence moved, exactly like `setRevealFile`: the pane then pays for one
/// re-layout, and a style flip (the common case) costs a repaint.
pub fn setDiffControls(self: *ViewerNavBar, diff: bool, split: bool) bool {
    if (self.diff_mode == diff and self.diff_split == split) return false;
    const was = self.diff_mode;
    self.diff_mode = diff;
    self.diff_split = split;
    self.syncTip(self.currentLayout());
    _ = w32.InvalidateRect(self.hwnd, null, 1);
    return was != diff;
}

/// Point the Home button's tooltip at where Home would go (T639), or take the
/// destination away. Pushed by the pane the way `setRevealFile` is, and for the
/// same reason: the bar cannot derive it, and a pane that browses away from
/// its home keeps the button while only the ANSWER changes.
///
/// A home too long to hold reads as none — an unadorned "Home" is honest,
/// while a truncated path names somewhere the button would not go.
pub fn setHome(self: *ViewerNavBar, home: ?[]const u8) void {
    const next: []const u8 = if (home) |h|
        (if (h.len <= self.home.len) h else "")
    else
        "";
    if (next.len == self.home_len and
        std.mem.eql(u8, self.home[0..self.home_len], next)) return;
    @memcpy(self.home[0..next.len], next);
    self.home_len = next.len;
    self.syncTip(self.currentLayout());
}

/// Point the Reveal button at the file this pane is showing, or take it away
/// (null / a path too long to hold). Returns whether the button's PRESENCE
/// changed, so the pane re-lays the strip only when its shape moved — the same
/// contract as `setDiffControls`.
pub fn setRevealFile(self: *ViewerNavBar, file: ?[]const u8) bool {
    const had = self.reveal_file_len > 0;
    const next: []const u8 = if (file) |f|
        (if (f.len <= self.reveal_file.len) f else "")
    else
        "";
    if (next.len == self.reveal_file_len and
        std.mem.eql(u8, self.reveal_file[0..self.reveal_file_len], next))
    {
        return false;
    }
    @memcpy(self.reveal_file[0..next.len], next);
    self.reveal_file_len = next.len;
    // Re-synced here as well as from `place`: a pane that moves between two
    // files keeps the button and only changes what its tooltip names.
    self.syncTip(self.currentLayout());
    _ = w32.InvalidateRect(self.hwnd, null, 1);
    return had != (next.len > 0);
}

// -------------------------------------------------------------------------
// Tooltips
// -------------------------------------------------------------------------

/// A rect tool in SUBCLASS mode, not the track mode the tab strip uses
/// (`Window.tabTipEnsure`): the strip already tracks its own hover to paint
/// tabs, so it has the hover state to drive a tip by hand, while this is one
/// small rect whose whole behavior — the delay, the placement, the dismissal —
/// is exactly what comctl32 does for free. Fewer moving parts, and the timing
/// is the system's rather than ours.
fn tipEnsure(self: *ViewerNavBar) ?w32.HWND {
    if (self.tip) |h| return h;

    // Unowned (`tooltip_window.zig`, T1866): it is created on the bar's first
    // layout, which can be in a window the user is not in.
    const tip = tooltip_window.create(null) orelse return null;

    // The bar's own theme decides the tip's, the way the dialogs decide theirs
    // — the bar is already dark or light for this pane's background.
    system_colors.applyControlThemeDark(tip, self.dark);
    self.tip = tip;
    return tip;
}

fn tipToolInfo(
    self: *ViewerNavBar,
    b: layout_mod.Button,
    rect: w32.RECT,
) w32.TOOLINFOW {
    return .{
        .cbSize = @sizeOf(w32.TOOLINFOW),
        .uFlags = w32.TTF_SUBCLASS,
        .hwnd = self.hwnd,
        .uId = tipId(b),
        .rect = rect,
        .hinst = null,
        .lpszText = @ptrCast(&self.tip_text[@intFromEnum(b)]),
        .lParam = 0,
        .lpReserved = null,
    };
}

/// What the labels need beyond the geometry. Assembled here so the strings
/// themselves stay in the pure module, where they are unit-tested.
fn labelState(self: *const ViewerNavBar) layout_mod.Labels {
    return .{
        .contents_open = self.contents_open,
        .diff = self.diff_mode,
        .diff_split = self.diff_split,
        .home = self.home[0..self.home_len],
        .file = self.reveal_file[0..self.reveal_file_len],
    };
}

/// Bring every button's tooltip in line with the strip's shape, rects and
/// wording. Idempotent, and safe to call before the tip control exists.
///
/// One pass over the whole enum rather than a call per button: the two
/// conditional buttons come and go, and the overflow control takes whichever
/// commands this width could not pay for, so "which buttons exist" is the
/// layout's answer and not a thing to track separately. An absent button has
/// an empty rect, and its tool is DELETED rather than left pointing at a
/// rectangle nothing paints.
fn syncTip(self: *ViewerNavBar, l: layout_mod.Layout) void {
    const state = self.labelState();
    const m = icon_button.Metrics.init(self.scale);

    var line: [tip_log_cap]u8 = undefined;
    var fbs = std.io.fixedBufferStream(&line);
    const w = fbs.writer();

    for (std.enums.values(layout_mod.Button)) |b| {
        const i = @intFromEnum(b);
        const box = l.button(b);
        var text_buf: [tip_text_cap]u8 = undefined;
        const text: []const u8 = if (box.width() <= 0)
            ""
        else
            layout_mod.label(&text_buf, b, state);

        if (text.len == 0) {
            self.tipDelete(b);
            continue;
        }

        const n = std.unicode.utf8ToUtf16Le(self.tip_text[i][0 .. tip_text_cap - 1], text) catch 0;
        self.tip_text[i][n] = 0;
        // A label that would not fit is no label: an empty tip pops an empty
        // box, which reads as a rendering fault rather than as a quiet button.
        if (n == 0) {
            self.tipDelete(b);
            continue;
        }

        const tip = self.tipEnsure() orelse return;
        // The HIT box, not the paint: the tip should follow the same forgiving
        // target a click does (design system — a hit box may exceed its paint).
        const hit = icon_button.hitBox(m, box);
        var ti = self.tipToolInfo(b, .{
            .left = hit.left,
            .top = hit.top,
            .right = hit.right,
            .bottom = hit.bottom,
        });
        if (!self.tip_added[i]) {
            if (w32.SendMessageW(tip, w32.TTM_ADDTOOLW, 0, @bitCast(@intFromPtr(&ti))) == 0) continue;
            self.tip_added[i] = true;
        } else {
            _ = w32.SendMessageW(tip, w32.TTM_NEWTOOLRECTW, 0, @bitCast(@intFromPtr(&ti)));
            _ = w32.SendMessageW(tip, w32.TTM_UPDATETIPTEXTW, 0, @bitCast(@intFromPtr(&ti)));
        }
        w.print(" {s}:paint={d},{d},{d},{d}:tool={d},{d},{d},{d}", .{
            @tagName(b),
            box.left,    box.top,  box.right,  box.bottom,
            hit.left,    hit.top,  hit.right,  hit.bottom,
        }) catch {};
    }

    self.logTips(line[0..fbs.pos]);
}

/// Drop `b`'s tool, if it has one. The half that keeps an absent button from
/// answering a hover over the rectangle it used to occupy.
fn tipDelete(self: *ViewerNavBar, b: layout_mod.Button) void {
    const i = @intFromEnum(b);
    if (!self.tip_added[i]) return;
    var ti = self.tipToolInfo(b, .{ .left = 0, .top = 0, .right = 0, .bottom = 0 });
    if (self.tip) |t| _ = w32.SendMessageW(t, w32.TTM_DELTOOLW, 0, @bitCast(@intFromPtr(&ti)));
    self.tip_added[i] = false;
}

/// State this bar's tooltips in the GUI's own stderr, once per CHANGE.
///
/// The acceptance script's only oracle: the bar is native owner-painted chrome inside a WebView2 host, running on
/// the background test desktop where nothing can screenshot it. The paint box
/// is logged beside the tool rect so the script can check the tip follows the
/// HIT box rather than merely being present. Every `place` re-syncs, so this
/// is de-duplicated against the last line or a pane resize would flood the log.
fn logTips(self: *ViewerNavBar, line: []const u8) void {
    if (line.len == self.tip_log_len and
        std.mem.eql(u8, self.tip_log[0..self.tip_log_len], line)) return;
    if (line.len <= self.tip_log.len) {
        @memcpy(self.tip_log[0..line.len], line);
        self.tip_log_len = line.len;
    } else {
        self.tip_log_len = 0;
    }
    log.info("viewer nav tips pane={s}{s}", .{ self.pane.paneId(), line });
}

/// Show `text` in the address field — unless the user is EDITING it, whose
/// keystrokes must never be stomped by a page redirect arriving mid-thought.
pub fn setAddress(self: *ViewerNavBar, text: []const u8) void {
    if (w32.GetFocus() == @as(?w32.HWND, self.edit)) return;
    self.forceAddress(text);
}

/// `setAddress` without the focus guard: the Escape path WANTS to overwrite
/// the abandoned edit while the field still holds focus.
pub fn forceAddress(self: *ViewerNavBar, text: []const u8) void {
    var buf: [address_cap_utf16]u16 = undefined;
    const n = std.unicode.utf8ToUtf16Le(buf[0 .. buf.len - 1], text) catch 0;
    buf[n] = 0;
    _ = w32.SetWindowTextW(self.edit, buf[0..n :0]);
    // A hidden EDIT repaints nothing; the band carries its pixels (T2538).
    self.fieldChanged();
}

/// UTF-16 buffer bound for the field's text: the address module's own cap
/// plus the terminator (UTF-16 units never outnumber UTF-8 bytes).
const address_cap_utf16 = viewer_nav.max_address + 1;

/// Put the caret in the address field with the whole address selected — the
/// keyboard entry point (the blank browser pane's palette command, and later
/// the ctrl+l / alt+d chords).
pub fn focusAddress(self: *ViewerNavBar) void {
    self.beginEdit();
    _ = w32.SetFocus(self.edit);
    _ = w32.SendMessageW(self.edit, w32.EM_SETSEL, 0, -1);
}

/// The field's current text, UTF-8, into `buf`.
pub fn addressText(self: *ViewerNavBar, buf: []u8) []const u8 {
    var wide: [address_cap_utf16]u16 = undefined;
    const n = w32.GetWindowTextW(self.edit, &wide, wide.len);
    if (n <= 0) return "";
    // The in-repo caller sizes `buf` at `address_cap_utf16 * 3`, which cannot
    // truncate — but the bound belongs here, where every caller gets it (T990).
    const len = utf16_text.toUtf8Truncating(buf, wide[0..@intCast(n)]);
    return buf[0..len];
}

// -------------------------------------------------------------------------
// Main-loop hooks (the EDIT's keys and clicks)
// -------------------------------------------------------------------------

/// Enter/Escape while the address field holds focus, routed here by the main
/// message loop (an EDIT control never delivers these itself — the same
/// arrangement every popup edit in App.run uses). Returns true when consumed.
pub fn handleEditKey(self: *ViewerNavBar, vk: u16) bool {
    switch (vk) {
        w32.VK_RETURN => {
            var buf: [address_cap_utf16 * 3]u8 = undefined;
            const text = self.addressText(&buf);
            self.pane.navigateFromAddress(text);
            return true;
        },
        w32.VK_ESCAPE => {
            self.pane.cancelAddressEdit();
            return true;
        },
        else => return false,
    }
}

/// The pane-scoped chords while the address field holds focus (T161): the
/// chords are live anywhere inside the viewer pane — its page OR its bar —
/// so ctrl+r still reloads and ctrl+l/alt+d re-select the address from
/// inside the field. Routed by the main message loop like `handleEditKey`
/// (an EDIT never delivers modifier chords itself). Zoom is deliberately NOT
/// here: Mac scopes ctrl+plus/minus/0 to focused CONTENT, and the field is
/// chrome. Returns true when consumed.
pub fn handleEditChord(self: *ViewerNavBar, vk: u16) bool {
    const mods: input.Mods = .{
        .ctrl = w32.GetKeyState(@as(i32, w32.VK_CONTROL)) < 0,
        .shift = w32.GetKeyState(@as(i32, w32.VK_SHIFT)) < 0,
        .alt = w32.GetKeyState(@as(i32, w32.VK_MENU)) < 0,
        .super = w32.GetKeyState(@as(i32, w32.VK_LWIN)) < 0 or
            w32.GetKeyState(@as(i32, w32.VK_RWIN)) < 0,
    };
    const chord = viewer_accel.paneChord(vk, mods) orelse return false;
    // Dispatched by the PANE rather than switched on here, so a chord added to
    // the table reaches this control for free — the exhaustive switch this used
    // to be made every new chord a compile error in three files that have
    // nothing to say about it (T1184 added three).
    self.pane.handlePaneChord(chord);
    return true;
}

/// The main loop saw a `WM_LBUTTONDOWN` headed for the address field. If the
/// field is not yet focused, arm select-on-up; the matching `noteClickUp`
/// posts the selection so it lands AFTER the EDIT's own click tracking.
pub fn noteClickDown(self: *ViewerNavBar) void {
    self.select_on_up = w32.GetFocus() != @as(?w32.HWND, self.edit);
}

pub fn noteClickUp(self: *ViewerNavBar) void {
    if (!self.select_on_up) return;
    self.select_on_up = false;
    _ = w32.PostMessageW(self.hwnd, WM_APP_SELECT_ALL, 0, 0);
}

// -------------------------------------------------------------------------
// Painting & input
// -------------------------------------------------------------------------

fn buttonEnabled(self: *const ViewerNavBar, b: layout_mod.Button) bool {
    return switch (b) {
        .contents => true,
        .back => self.can_back,
        .forward => self.can_forward,
        // Never disabled: the overflow control is only ever placed when it
        // has something in it.
        // The three diff controls are never disabled: the page answers a
        // step with nowhere to go by rolling into the adjacent file, and
        // running out of files is a no-op rather than a state the bar can see
        // from here (Mac does not disable them either).
        // Reveal is absent rather than disabled when there is no file.
        .reload, .home, .reveal, .overflow => true,
        .prev_change, .next_change, .diff_style => true,
    };
}

fn buttonGlyph(b: layout_mod.Button, split: bool) icon_button.Glyph {
    return switch (b) {
        .contents => .contents,
        .back => .back,
        .forward => .forward,
        .reload => .refresh,
        .home => .home,
        .reveal => .folder,
        .overflow => .overflow,
        .prev_change => .chevron_up,
        .next_change => .chevron_down,
        // The mark shows the arrangement the pane is IN — Mac swaps the same
        // two symbols on the same condition. On win32 it is the only state
        // this button has: the bar paints no latched tint, so a single glyph
        // would leave the control saying nothing about the pane.
        .diff_style => if (split) .diff_split else .diff_unified,
    };
}

/// The menu label for a command that did not fit on the strip. Written the way
/// the tooltip would read, not the way the enum is spelled: this is the only
/// place these commands are ever WORDS rather than glyphs.
fn overflowTitle(b: layout_mod.Button) [:0]const u16 {
    const L = std.unicode.utf8ToUtf16LeStringLiteral;
    return switch (b) {
        .contents => L("Contents"),
        .back => L("Back"),
        .forward => L("Forward"),
        .reload => L("Reload"),
        .home => L("Home"),
        .reveal => L("Reveal in File Explorer"),
        .prev_change => L("Previous change"),
        .next_change => L("Next change"),
        // Wordier than the tooltip on purpose: a menu item is read cold,
        // without the pane's layout in front of the reader to explain it.
        .diff_style => L("Switch diff layout"),
        // Never in its own menu.
        .overflow => L("More"),
    };
}

/// Show the commands this width could not paint. The menu is the whole reason
/// the strip is allowed to drop a button at all (T1159): before it, a pane
/// narrow enough to shed `home` simply had no way to go home.
fn openOverflowMenu(self: *ViewerNavBar) void {
    const l = self.currentLayout();
    var buf: [layout_mod.button_count]layout_mod.Button = undefined;
    const items = l.overflowItems(&buf);
    if (items.len == 0) return;

    const menu = w32.CreatePopupMenu() orelse return;
    defer _ = w32.DestroyMenu(menu);
    for (items) |b| {
        // A command with nowhere to go is GRAYED here rather than omitted: the
        // menu stands in for the strip, and the strip dims those buttons too —
        // an item that came and went with history would make the menu's own
        // length jump around.
        const flags: u32 = w32.MF_STRING |
            (if (self.buttonEnabled(b)) @as(u32, 0) else w32.MF_GRAYED);
        _ = w32.AppendMenuW(menu, flags, @intFromEnum(b) + 1, overflowTitle(b).ptr);
    }

    // Under the control's own left edge, so the menu reads as belonging to the
    // "…" rather than to the cursor.
    const box = l.button(.overflow);
    var pt = w32.POINT{ .x = box.left, .y = l.bar_h };
    _ = w32.ClientToScreen(self.hwnd, &pt);

    // The MSDN pair for a tracked menu whose owner is not foreground (the same
    // one `ViewerPane.openLinkMenu` uses): foreground the top-level window
    // first so an outside click dismisses the menu, and post it a message
    // after so the menu's own loop exits cleanly.
    const top: ?w32.HWND = if (self.pane.pane_view) |pv| pv.parentWindow().hwnd else null;
    if (top) |t| _ = w32.SetForegroundWindow(t);
    const cmd = w32.TrackPopupMenuEx(
        menu,
        w32.TPM_LEFTALIGN | w32.TPM_TOPALIGN | w32.TPM_RETURNCMD,
        pt.x,
        pt.y,
        self.hwnd,
        null,
    );
    if (top) |t| _ = w32.PostMessageW(t, w32.WM_NULL, 0, 0);
    if (cmd <= 0) return; // dismissed without choosing
    const idx: usize = @intCast(cmd - 1);
    if (idx >= layout_mod.button_count) return;
    const chosen: layout_mod.Button = @enumFromInt(idx);
    if (chosen == .overflow) return;
    self.activate(chosen);
}

fn paint(self: *ViewerNavBar, hdc: w32.HDC, width: i32, height: i32, bits: ?Bits) void {
    place_cost.paints +|= 1;
    var tp = tnow();
    defer place_cost.buttons_ns +|= tsince(tp);
    // The colour actually under the buttons: the glass band's own mean when
    // the band is glass, else the flat bar (T4557). The glass is a tinted blur
    // of the page and reads lighter than `bar_rgb`, so a fill shaded from
    // `bar_rgb` all but vanished over it (a 1-2 level hover).
    const glass_surface = self.paintGlass(hdc, width, height, bits);
    const surface = glass_surface orelse self.bar_rgb;
    place_cost.glass_ns +|= tsince(tp);
    tp = tnow();
    if (glass_surface == null) {
        const bar_ref = w32.RGB(self.bar_rgb.r, self.bar_rgb.g, self.bar_rgb.b);
        if (w32.CreateSolidBrush(bar_ref)) |brush| {
            defer _ = w32.DeleteObject(@ptrCast(brush));
            var r = w32.RECT{ .left = 0, .top = 0, .right = width, .bottom = height };
            _ = w32.FillRect(hdc, &r, brush);
        }
    }

    const l = layout_mod.Layout.init(self.scale, width, self.shown());
    for (std.enums.values(layout_mod.Button)) |b| {
        const box = l.button(b);
        if (box.width() <= 0) continue; // an absent conditional button

        // The shared button (T4557): the bar names the state and the surface
        // the button sits on; fill, corner and ink are the component's. A
        // disabled button never lights and its glyph dims toward the bar.
        const state: chrome_button_paint.State = st: {
            if (!self.buttonEnabled(b)) break :st .disabled;
            if (self.pressed == b) break :st .pressed;
            if (self.hover == b and self.pressed == null) break :st .hover;
            break :st .normal;
        };
        chrome_button_paint.paint(hdc, self.scale, box, buttonGlyph(b, self.diff_split), .{
            .state = state,
            .surface = .{ .color = surface },
        });
    }
    if (!self.editing) self.paintField(hdc, l.address);
}

/// The address field while it is NOT being edited (T2538), painted from the
/// cached print of the hidden EDIT - border, colours via `WM_CTLCOLOREDIT`,
/// text or the cue banner - so the idle field is the control's own pixels and
/// cannot drift from what the focused one shows. Two blits; the EDIT is only
/// printed again when `cache_dirty` or the field outgrew the cache.
fn paintField(self: *ViewerNavBar, hdc: w32.HDC, field: layout_mod.Rect) void {
    const w = field.width();
    const h = field.height();
    if (w <= 0 or h <= 0) return;
    if (!self.ensureCache(w, h)) return;
    const src = self.cache_dc orelse return;
    for (field_mod.blits(w, self.cache_w, self.cache_k)) |b| {
        if (b.w <= 0) continue;
        _ = w32.BitBlt(hdc, field.left + b.dst_x, field.top, b.w, h, src, b.src_x, 0, w32.SRCCOPY);
    }
}

/// Upper bound on the cache's width in pixels: an address longer than this
/// runs into the cached edge rather than growing the bitmap without limit.
const cache_cap: i32 = 8192;

/// Print the hidden EDIT into the cache if a paint at `w` x `h` needs it. The
/// EDIT is moved to the cache's width for the print and left marked stale, so
/// `syncEdit` brings it back to the field a beat later (or at once, if editing
/// starts first).
fn ensureCache(self: *ViewerNavBar, w: i32, h: i32) bool {
    if (!field_mod.needsReprint(self.cache_dirty, self.cache_w, self.cache_h, w, h)) return true;
    const screen = w32.GetDC(null) orelse return false;
    defer _ = w32.ReleaseDC(null, screen);
    const g = cacheGeometry(self.edit, self.font, screen, w);

    if (self.cache_dc == null) self.cache_dc = w32.CreateCompatibleDC(screen);
    const dc = self.cache_dc orelse return false;
    if (g.cw != self.cache_w or h != self.cache_h or self.cache_bmp == null) {
        const bmp = w32.CreateCompatibleBitmap(screen, g.cw, h) orelse return false;
        const prev = w32.SelectObject(dc, bmp);
        if (self.cache_bmp) |old| {
            _ = w32.DeleteObject(old);
        } else {
            self.cache_old = prev;
        }
        self.cache_bmp = bmp;
    }

    const f = self.field_rect orelse return false;
    const flags = w32.SWP_NOACTIVATE | w32.SWP_NOZORDER | w32.SWP_NOREDRAW | w32.SWP_NOCOPYBITS;
    _ = w32.SetWindowPos(self.edit, null, f.left, f.top, g.cw, h, flags);
    self.edit_stale = true;
    _ = w32.SetTimer(self.hwnd, edit_sync_timer, edit_sync_ms, null);
    printEdit(self.edit, dc);
    self.cache_w = g.cw;
    self.cache_h = h;
    self.cache_k = clipTail(self.edit);
    self.cache_dirty = false;
    return true;
}

/// How wide to print `edit` for a `w`-wide field, and how many trailing
/// columns (right margin plus border) the field ends in.
fn cacheGeometry(edit: w32.HWND, font: ?*anyopaque, screen: w32.HDC, w: i32) struct { cw: i32, k: i32 } {
    // How wide the text is in the field's font.
    var text: [address_cap_utf16]u16 = undefined;
    const n = w32.GetWindowTextW(edit, &text, text.len);
    var size: w32.SIZE = .{ .cx = 0, .cy = 0 };
    if (n > 0) {
        const old_font = if (font) |f| w32.SelectObject(screen, f) else null;
        _ = w32.GetTextExtentPoint32W(screen, &text, n, &size);
        if (old_font) |f| _ = w32.SelectObject(screen, f);
    }
    const margins: usize = @bitCast(w32.SendMessageW(edit, w32.EM_GETMARGINS, 0, 0));
    const margin_l: i32 = @intCast(margins & 0xFFFF);
    const margin_r: i32 = @intCast((margins >> 16) & 0xFFFF);
    // The border's width on each side: the EDIT's window rect against its
    // client rect, which `WS_BORDER` (and its theme) decide.
    var wr: w32.RECT = undefined;
    var cr: w32.RECT = undefined;
    const border: i32 = if (w32.GetWindowRect(edit, &wr) != 0 and w32.GetClientRect(edit, &cr) != 0)
        @max(@divTrunc((wr.right - wr.left) - (cr.right - cr.left), 2), 0)
    else
        1;
    // `k` here only widens the cache, so its own edge is clear of text; the
    // edge the splice keeps is read off the control (`clipTail`).
    return .{ .cw = field_mod.cacheWidth(w, border + margin_l, size.cx, margin_r + border, cache_cap), .k = margin_r + border };
}

/// How many columns at the right end of the EDIT its text is never drawn
/// into: the control's inner inset (its border plus padding), which it clips
/// text to on BOTH sides. Read off the control as its formatting rect's left
/// edge less its left margin, since the right margin does not clip: a long
/// address has ink in the right-margin columns. comctl32 v6 also draws a
/// `WS_BORDER` edit's border inside the client rect, so the window and client
/// rects agree and cannot say this. Both found by T2538's test, which holds
/// the splice to the EDIT's own print.
fn clipTail(edit: w32.HWND) i32 {
    var fr: w32.RECT = .{ .left = 0, .top = 0, .right = 0, .bottom = 0 };
    _ = w32.SendMessageW(edit, w32.EM_GETRECT, 0, @bitCast(@intFromPtr(&fr)));
    const margins: usize = @bitCast(w32.SendMessageW(edit, w32.EM_GETMARGINS, 0, 0));
    const margin_l: i32 = @intCast(margins & 0xFFFF);
    return @max(fr.left - margin_l, 0);
}

/// The EDIT, whole - border, background, text or cue banner - into `dc`.
fn printEdit(edit: w32.HWND, dc: w32.HDC) void {
    _ = w32.SendMessageW(
        edit,
        w32.WM_PRINT,
        @intFromPtr(dc),
        w32.PRF_NONCLIENT | w32.PRF_CLIENT | w32.PRF_ERASEBKGND,
    );
}

/// Columns the back buffer grows by, so a widening drag reallocates once per
/// `back_step` pixels rather than on every step.
const back_step: i32 = 256;

/// The back buffer, at least `w` x `h`; null when GDI could not make one (the
/// caller then paints straight into the window DC, as before T2550).
fn ensureBack(self: *ViewerNavBar, w: i32, h: i32) ?w32.HDC {
    if (w <= 0 or h <= 0) return null;
    if (self.back_dc != null and self.back_bits != null and w <= self.back_w and h == self.back_h) return self.back_dc;
    const bw = std.mem.alignForward(i32, w, back_step);
    if (self.back_dc == null) {
        const screen = w32.GetDC(null) orelse return null;
        defer _ = w32.ReleaseDC(null, screen);
        self.back_dc = w32.CreateCompatibleDC(screen);
    }
    const dc = self.back_dc orelse return null;
    const bmi = w32.BITMAPINFO{ .bmiHeader = .{
        .biWidth = bw,
        .biHeight = -h,
        .biPlanes = 1,
        .biBitCount = 32,
        .biCompression = w32.BI_RGB,
    } };
    var bits: ?*anyopaque = null;
    const bmp = w32.CreateDIBSection(dc, &bmi, w32.DIB_RGB_COLORS, &bits, null, 0) orelse return null;
    const ptr = bits orelse {
        _ = w32.DeleteObject(bmp);
        return null;
    };
    const prev = w32.SelectObject(dc, bmp);
    if (self.back_bmp) |old| {
        _ = w32.DeleteObject(old);
    } else {
        self.back_old = prev;
    }
    self.back_bmp = bmp;
    self.back_bits = @ptrCast(@alignCast(ptr));
    self.back_w = bw;
    self.back_h = h;
    return dc;
}

fn freeBack(self: *ViewerNavBar) void {
    if (self.back_dc) |dc| {
        if (self.back_old) |o| _ = w32.SelectObject(dc, o);
        _ = w32.DeleteDC(dc);
    }
    if (self.back_bmp) |b| _ = w32.DeleteObject(b);
    self.back_dc = null;
    self.back_bmp = null;
    self.back_old = null;
    self.back_bits = null;
    self.back_w = 0;
    self.back_h = 0;
}

/// The whole band into `hdc` at `width` x `height`: through the back buffer
/// and one blit when there is one (T2550), straight into `hdc` otherwise.
///
/// Every band paint goes through here, so this is also where a
/// composition-hosted page's band visual takes its picture (T4078,
/// `ViewerPane.navBandPainted`; a no-op on the HWND path).
fn paintBuffered(self: *ViewerNavBar, hdc: w32.HDC, width: i32, height: i32) void {
    const back = self.ensureBack(width, height) orelse {
        self.paint(hdc, width, height, null);
        self.pane.navBandPainted(null, 0, width, height);
        return;
    };
    self.paint(back, width, height, .{ .bits = self.back_bits.?, .stride = @intCast(self.back_w) });
    _ = w32.BitBlt(hdc, 0, 0, width, height, back, 0, 0, w32.SRCCOPY);
    const n: usize = @as(usize, @intCast(self.back_w)) * @as(usize, @intCast(self.back_h));
    self.pane.navBandPainted(self.back_bits.?[0..n], self.back_w, width, height);
}

/// The live EDIT's rect in `host`'s client pixels while it is on screen
/// (T4078) - the hole a composition-hosted band visual leaves for it, since
/// that visual composes over every child window. Null while the field is the
/// band's own printed paint.
pub fn editHole(self: *const ViewerNavBar, host: w32.HWND) ?viewer_comp.Rect {
    if (!self.editing or w32.IsWindowVisible(self.edit) == 0) return null;
    var wr: w32.RECT = undefined;
    if (w32.GetWindowRect(self.edit, &wr) == 0) return null;
    var pts = [2]w32.POINT{ .{ .x = wr.left, .y = wr.top }, .{ .x = wr.right, .y = wr.bottom } };
    _ = w32.MapWindowPoints(null, host, &pts, 2);
    return .{ .left = pts[0].x, .top = pts[0].y, .right = pts[1].x, .bottom = pts[1].y };
}

/// The back buffer's pixels, for a glass band copied in without a GDI call.
const Bits = struct { bits: [*]u32, stride: usize };

/// `src`, `w` x `h` and packed, into `dst` whose rows are `stride` pixels
/// apart (the back buffer is wider than the band it holds). Pure, so the
/// stride arithmetic is testable without a window.
pub fn copyRows(dst: [*]u32, stride: usize, src: []const u32, w: usize, h: usize) void {
    std.debug.assert(stride >= w and src.len >= w * h);
    for (0..h) |y| @memcpy(dst[y * stride ..][0..w], src[y * w ..][0..w]);
}

fn freeCache(self: *ViewerNavBar) void {
    if (self.cache_dc) |dc| {
        if (self.cache_old) |o| _ = w32.SelectObject(dc, o);
        _ = w32.DeleteDC(dc);
    }
    if (self.cache_bmp) |b| _ = w32.DeleteObject(b);
    self.cache_dc = null;
    self.cache_bmp = null;
    self.cache_old = null;
}

/// The idle field's pixels are stale: re-print before the next paint, and ask
/// for that paint.
fn fieldChanged(self: *ViewerNavBar) void {
    self.cache_dirty = true;
    if (!self.editing) _ = w32.InvalidateRect(self.hwnd, null, 0);
}

/// Whether the EDIT should be on screen: being edited, and with room to be
/// legible. Pure, so the rule is testable without a window.
pub fn editVisible(editing: bool, field_w: i32) bool {
    return editing and field_w > 0;
}

fn syncEditVisible(self: *ViewerNavBar, field_w: i32) void {
    const want = editVisible(self.editing, field_w);
    if ((w32.IsWindowVisible(self.edit) != 0) == want) return;
    _ = w32.ShowWindow(self.edit, if (want) w32.SW_SHOWNA else w32.SW_HIDE);
}

fn fieldWidth(self: *ViewerNavBar) i32 {
    return @max(self.currentLayout().address.width(), 0);
}

/// The field became the focus (a click, a chord, a restored focus): put the
/// real control on screen over its printed image.
fn beginEdit(self: *ViewerNavBar) void {
    // A drag-hidden bar comes back before its field goes live (T2767).
    self.settle();
    self.syncEdit();
    self.editing = true;
    self.syncEditVisible(self.fieldWidth());
    // A composition band visual cuts the live field out (T4078).
    self.pane.navEditChanged();
}

/// The field lost focus: back to the printed image. The scroll returns to the
/// start of the address first, so a long address reads from its beginning the
/// way a browser omnibox does after a blur.
fn endEdit(self: *ViewerNavBar) void {
    self.editing = false;
    _ = w32.SendMessageW(self.edit, w32.EM_SETSEL, 0, 0);
    self.syncEditVisible(self.fieldWidth());
    // Typing may have changed the text; the print is stale either way.
    self.fieldChanged();
    // ...and a composition band visual closes the hole over it (T4078).
    self.pane.navEditChanged();
}

/// Whether bar-local (x, y) is over the painted address field.
fn overField(self: *ViewerNavBar, x: i32, y: i32) bool {
    const f = self.currentLayout().address;
    return f.width() > 0 and x >= f.left and x < f.right and y >= f.top and y < f.bottom;
}

/// On a glass pane the band is a material over the sheet rather than a solid
/// band (T1916): Mac's `ChromeBarBackground` is glass / `.ultraThinMaterial`,
/// so the desk's light reads through the bar the way it does through the
/// rearrange header (T1884). The bar sits at the host's top-left
/// (`place`), so its slice of the desk is the host's own. Website panes take
/// it too - on Mac the chrome is glass whatever the page is. False off glass
/// or when no buffer could be made: the caller fills `bar_rgb`. Otherwise the
/// band's mean colour, the surface its buttons are shaded from (T4557).
fn paintGlass(self: *ViewerNavBar, hdc: w32.HDC, width: i32, height: i32, bits: ?Bits) ?color_math.Rgb {
    const g = self.pane.glass orelse return null;
    if (width <= 0 or height <= 0) return self.bar_rgb;
    // Rendered only when the size, the slice or a colour moved (T2695).
    const px = self.glass.render(self.alloc, @intCast(width), @intCast(height), g, self.pane.bg, self.bar_rgb) orelse return null;
    const mean = meanRgb(px);
    // Into the back buffer's own pixels when painting there (T2550): rows
    // copied, no GDI call. GdiFlush first, since GDI may still be writing the
    // section from the last paint.
    if (bits) |b| {
        _ = w32.GdiFlush();
        copyRows(b.bits, b.stride, px, @intCast(width), @intCast(height));
        return mean;
    }
    const bmi = w32.BITMAPINFO{ .bmiHeader = .{
        .biWidth = width,
        .biHeight = -height,
        .biPlanes = 1,
        .biBitCount = 32,
        .biCompression = w32.BI_RGB,
    } };
    _ = w32.StretchDIBits(hdc, 0, 0, width, height, 0, 0, width, height, px.ptr, &bmi, w32.DIB_RGB_COLORS, w32.SRCCOPY);
    return mean;
}

/// The mean colour of a packed 0x00RRGGBB band, over at most ~1024 evenly
/// spaced samples. Pure, so it is unit-tested without a window.
pub fn meanRgb(px: []const u32) color_math.Rgb {
    if (px.len == 0) return .{ .r = 0, .g = 0, .b = 0 };
    const step = @max(px.len / 1024, 1);
    var r: u64 = 0;
    var g: u64 = 0;
    var b: u64 = 0;
    var n: u64 = 0;
    var i: usize = 0;
    while (i < px.len) : (i += step) {
        const v = px[i];
        r += (v >> 16) & 0xFF;
        g += (v >> 8) & 0xFF;
        b += v & 0xFF;
        n += 1;
    }
    return .{ .r = @intCast(r / n), .g = @intCast(g / n), .b = @intCast(b / n) };
}

test "meanRgb: a flat band is its own colour, and a two-tone band averages" {
    const flat = [_]u32{0x00102030} ** 8;
    try std.testing.expectEqual(color_math.Rgb{ .r = 0x10, .g = 0x20, .b = 0x30 }, meanRgb(&flat));
    const two = [_]u32{ 0x00000000, 0x00FEFEFE };
    try std.testing.expectEqual(color_math.Rgb{ .r = 0x7F, .g = 0x7F, .b = 0x7F }, meanRgb(&two));
    try std.testing.expectEqual(color_math.Rgb{ .r = 0, .g = 0, .b = 0 }, meanRgb(&[_]u32{}));
}

fn updateHover(self: *ViewerNavBar, x: i32, y: i32) void {
    const l = self.currentLayout();
    const hot = l.hitButton(self.scale, x, y);
    const hot_enabled: ?layout_mod.Button = if (hot) |b|
        (if (self.buttonEnabled(b)) b else null)
    else
        null;
    if (hot_enabled == self.hover) return;
    self.hover = hot_enabled;
    _ = w32.InvalidateRect(self.hwnd, null, 1);
}

fn currentLayout(self: *ViewerNavBar) layout_mod.Layout {
    var r: w32.RECT = undefined;
    const w = if (w32.GetClientRect(self.hwnd, &r) != 0) r.right - r.left else 0;
    return layout_mod.Layout.init(self.scale, w, self.shown());
}

fn wndProc(
    hwnd: w32.HWND,
    msg: u32,
    wparam: usize,
    lparam: isize,
) callconv(.winapi) isize {
    const self = fromHwnd(hwnd) orelse
        return w32.DefWindowProcW(hwnd, msg, wparam, lparam);

    switch (msg) {
        w32.WM_ERASEBKGND => return 1,

        w32.WM_PAINT => {
            var ps: w32.PAINTSTRUCT = undefined;
            const hdc = w32.BeginPaint(hwnd, &ps) orelse return 0;
            defer _ = w32.EndPaint(hwnd, &ps);
            var r: w32.RECT = undefined;
            if (w32.GetClientRect(hwnd, &r) != 0) {
                self.paintBuffered(hdc, r.right - r.left, r.bottom - r.top);
            }
            return 0;
        },
        // The same bar into a caller's DC, so a pixel probe can photograph it
        // synchronously rather than through DWM's asynchronous copy of the
        // composited surface, which tears mid-row (T835/T940).
        w32.WM_PRINTCLIENT => {
            if (wparam == 0) return 0;
            var r: w32.RECT = undefined;
            if (w32.GetClientRect(hwnd, &r) == 0) return 0;
            self.paintBuffered(@ptrFromInt(wparam), r.right - r.left, r.bottom - r.top);
            return 0;
        },

        w32.WM_MOUSEMOVE => {
            const x: i32 = @intCast(@as(i16, @bitCast(@as(u16, @intCast(lparam & 0xFFFF)))));
            const y: i32 = @intCast(@as(i16, @bitCast(@as(u16, @intCast((lparam >> 16) & 0xFFFF)))));
            self.updateHover(x, y);
            if (!self.tracking) {
                var tme = w32.TRACKMOUSEEVENT{
                    .cbSize = @sizeOf(w32.TRACKMOUSEEVENT),
                    .dwFlags = w32.TME_LEAVE,
                    .hwndTrack = hwnd,
                    .dwHoverTime = 0,
                };
                if (w32.TrackMouseEvent(&tme) != 0) self.tracking = true;
            }
            return 0;
        },

        w32.WM_MOUSELEAVE => {
            self.tracking = false;
            if (self.hover != null or self.pressed != null) {
                self.hover = null;
                self.pressed = null;
                _ = w32.InvalidateRect(hwnd, null, 1);
            }
            return 0;
        },

        w32.WM_LBUTTONDOWN => {
            const x: i32 = @intCast(@as(i16, @bitCast(@as(u16, @intCast(lparam & 0xFFFF)))));
            const y: i32 = @intCast(@as(i16, @bitCast(@as(u16, @intCast((lparam >> 16) & 0xFFFF)))));
            // A click on the printed field (T2538) is a click into an
            // unfocused field: the control comes up with the whole address
            // selected, the omnibox rule `noteClickDown` keeps for the
            // visible one.
            if (!self.editing and self.overField(x, y)) {
                self.beginEdit();
                _ = w32.SetFocus(self.edit);
                _ = w32.SendMessageW(self.edit, w32.EM_SETSEL, 0, -1);
                return 0;
            }
            const l = self.currentLayout();
            if (l.hitButton(self.scale, x, y)) |b| {
                if (self.buttonEnabled(b)) {
                    self.pressed = b;
                    _ = w32.SetCapture(hwnd);
                    _ = w32.InvalidateRect(hwnd, null, 1);
                }
            }
            return 0;
        },

        w32.WM_LBUTTONUP => {
            const x: i32 = @intCast(@as(i16, @bitCast(@as(u16, @intCast(lparam & 0xFFFF)))));
            const y: i32 = @intCast(@as(i16, @bitCast(@as(u16, @intCast((lparam >> 16) & 0xFFFF)))));
            _ = w32.ReleaseCapture();
            const was = self.pressed;
            self.pressed = null;
            _ = w32.InvalidateRect(hwnd, null, 1);
            if (was) |b| {
                const l = self.currentLayout();
                if (l.hitButton(self.scale, x, y) == b) self.activate(b);
            }
            return 0;
        },

        w32.WM_TIMER => {
            if (wparam == edit_sync_timer) {
                self.syncEdit();
                return 0;
            }
            if (wparam == bar_settle_timer) {
                self.settle();
                return 0;
            }
            return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
        },

        // The I-beam over the printed field, as over the control itself.
        w32.WM_SETCURSOR => {
            if ((lparam & 0xFFFF) == w32.HTCLIENT and !self.editing) {
                var pt: w32.POINT = undefined;
                if (w32.GetCursorPos_(&pt) != 0 and w32.ScreenToClient(hwnd, &pt) != 0 and
                    self.overField(pt.x, pt.y))
                {
                    _ = w32.SetCursor(w32.LoadCursorW(null, w32.IDC_IBEAM));
                    return 1;
                }
            }
            return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
        },

        WM_APP_SELECT_ALL => {
            _ = w32.SendMessageW(self.edit, w32.EM_SETSEL, 0, -1);
            return 0;
        },

        WM_APP_OVERFLOW_MENU => {
            self.openOverflowMenu();
            return 0;
        },

        w32.WM_CTLCOLOREDIT => {
            const hdc: w32.HDC = @ptrFromInt(wparam);
            _ = w32.SetTextColor(hdc, self.text_ref);
            _ = w32.SetBkColor(hdc, w32.RGB(self.field_rgb.r, self.field_rgb.g, self.field_rgb.b));
            if (self.edit_brush) |b| {
                return @bitCast(@intFromPtr(@as(*const anyopaque, @ptrCast(b))));
            }
            return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
        },

        w32.WM_COMMAND => {
            const code: u16 = @intCast((wparam >> 16) & 0xFFFF);
            const id: u16 = @intCast(wparam & 0xFFFF);
            if (id == edit_id and code == w32.EN_KILLFOCUS) self.endEdit();
            if (id == edit_id and code == w32.EN_SETFOCUS) {
                // The native EDIT is a child of the bar, not the page: neither
                // the host's WM_SETFOCUS nor WebView2 GotFocus sees this route.
                // Update the owning pane without moving keyboard focus away
                // from the EDIT or disturbing its address selection.
                self.pane.becomeActivePane();
                self.beginEdit();
                // A KEYBOARD arrival (tab, palette command) should select all,
                // and a click arrival is handled by noteClickDown/Up. The
                // click case is distinguishable: the mouse is down over us.
                if (w32.GetKeyState(w32.VK_LBUTTON) >= 0) {
                    _ = w32.SendMessageW(self.edit, w32.EM_SETSEL, 0, -1);
                }
            }
            return 0;
        },

        else => return w32.DefWindowProcW(hwnd, msg, wparam, lparam),
    }
}

/// A button click, delivered on mouse-up over the same button it went down
/// on. Everything routes to the pane — the bar knows how to paint a back
/// button, not what "back" means.
fn activate(self: *ViewerNavBar, b: layout_mod.Button) void {
    switch (b) {
        .contents => self.pane.toggleTOCPanel(),
        .back => self.pane.goBack(),
        .forward => self.pane.goForward(),
        .reload => self.pane.reloadFromChrome(),
        .home => self.pane.goHome(),
        .reveal => self.pane.revealFileInExplorer(),
        .prev_change => self.pane.diffNav(false),
        .next_change => self.pane.diffNav(true),
        .diff_style => self.pane.toggleDiffStyle(),
        // Posted, never tracked inline — see WM_APP_OVERFLOW_MENU.
        .overflow => _ = w32.PostMessageW(self.hwnd, WM_APP_OVERFLOW_MENU, 0, 0),
    }
}

// T467: the bar's buttons are anchored to its right edge and the address field
// spans what is left, so a pane width change re-lays out every one of them.
// `place()` repaints the whole band synchronously itself (T1392/T2531); for
// any other resize the class is what decides that the region is the whole bar
// and not the sliver the widen uncovered.
test "viewer nav class: a resize invalidates the whole bar" {
    const hinst = w32.GetModuleHandleW(null) orelse return error.SkipZigTest;
    registerClass(hinst);
    if (!class_registered) return error.SkipZigTest;
    try class_redraw.expectResizeInvalidatesWholeClient(CLASS_NAME);
}

// T2531: the band is repainted only when a rect actually moved. A field that
// slid sideways without changing size is a change too - the moves go out with
// `SWP_NOREDRAW`, so nothing else would repaint it.
// T2538: the EDIT is a window on screen only while it is being edited, and
// never in the minimum band, focused or not.
test "T2538: editVisible only while editing and wide enough" {
    try std.testing.expect(editVisible(true, 200));
    try std.testing.expect(!editVisible(false, 200));
    try std.testing.expect(!editVisible(true, 0));
    try std.testing.expect(!editVisible(false, 0));
}

test "T2531: placementChanged sees size, position, and an unknown rect" {
    const at: Placement = .{
        .bar = .{ .left = 0, .top = 0, .right = 600, .bottom = 36 },
        .edit = .{ .left = 80, .top = 6, .right = 500, .bottom = 30 },
    };
    try std.testing.expect(!placementChanged(at, at));
    try std.testing.expect(placementChanged(null, at));
    var wider = at;
    wider.bar.right = 612;
    wider.edit.right = 512;
    try std.testing.expect(placementChanged(at, wider));
    var slid = at;
    slid.edit.left = 110;
    slid.edit.right = 530;
    try std.testing.expect(placementChanged(at, slid));
    var taller = at;
    taller.bar.bottom = 44;
    try std.testing.expect(placementChanged(at, taller));
}

// T2538: the idle field is the hidden EDIT printed once, wide, and spliced to
// the field's width with `field_mod.blits`. The splice has to be exactly what
// the EDIT prints at that width, border and partly-clipped glyphs included,
// or a drag shows a field that is not the control's. Out of process this
// cannot be asked (PrintWindow refuses a hidden window), so it is asked here,
// of a real EDIT with the bar's styles, at widths that clip a long address
// mid-glyph and that hold a short one whole.
test "T2538: the cache spliced to a narrower width is the EDIT's own print there" {
    const L = std.unicode.utf8ToUtf16LeStringLiteral;
    // The app's EDIT is comctl32 v6's (the app manifest asks for it); the
    // test exe has no manifest and would get user32's classic EDIT, which
    // prints nothing. So the test borrows the app's manifest for its windows.
    const ActCtx = struct {
        const ACTCTXW = extern struct {
            cbSize: u32 = @sizeOf(@This()),
            dwFlags: u32 = 0,
            lpSource: [*:0]const u16,
            wProcessorArchitecture: u16 = 0,
            wLangId: u16 = 0,
            lpAssemblyDirectory: ?[*:0]const u16 = null,
            lpResourceName: ?[*:0]const u16 = null,
            lpApplicationName: ?[*:0]const u16 = null,
            hModule: ?*anyopaque = null,
        };
        extern "kernel32" fn CreateActCtxW(*const ACTCTXW) callconv(.winapi) isize;
        extern "kernel32" fn ActivateActCtx(isize, *usize) callconv(.winapi) i32;
        extern "kernel32" fn DeactivateActCtx(u32, usize) callconv(.winapi) i32;
        extern "kernel32" fn ReleaseActCtx(isize) callconv(.winapi) void;
    };
    const manifest = std.fs.cwd().realpathAlloc(std.testing.allocator, "dist/windows/ghostty.manifest") catch
        return error.SkipZigTest;
    defer std.testing.allocator.free(manifest);
    const manifest_w = try std.unicode.utf8ToUtf16LeAllocZ(std.testing.allocator, manifest);
    defer std.testing.allocator.free(manifest_w);
    const actx = ActCtx.CreateActCtxW(&.{ .lpSource = manifest_w.ptr });
    if (actx == -1) return error.SkipZigTest;
    defer ActCtx.ReleaseActCtx(actx);
    var cookie: usize = 0;
    if (ActCtx.ActivateActCtx(actx, &cookie) == 0) return error.SkipZigTest;
    defer _ = ActCtx.DeactivateActCtx(0, cookie);

    const hinst = w32.GetModuleHandleW(null) orelse return error.SkipZigTest;
    const parent = w32.CreateWindowExW(0, L("STATIC"), L(""), w32.WS_POPUP, 0, 0, 10, 10, null, null, hinst, null) orelse
        return error.SkipZigTest;
    defer _ = w32.DestroyWindow(parent);
    const edit = w32.CreateWindowExW(0, L("EDIT"), L(""), w32.WS_CHILD | w32.ES_AUTOHSCROLL | w32.WS_BORDER, 0, 0, 900, 28, parent, null, hinst, null) orelse
        return error.SkipZigTest;
    const font = w32.CreateFontW(-15, 0, 0, 0, 400, 0, 0, 0, 0, 0, 0, 0, 0, L("Segoe UI"));
    defer if (font) |f| {
        _ = w32.DeleteObject(@ptrCast(f));
    };
    if (font) |f| _ = w32.SendMessageW(edit, w32.WM_SETFONT, @intFromPtr(f), 0);
    const screen = w32.GetDC(null) orelse return error.SkipZigTest;
    defer _ = w32.ReleaseDC(null, screen);
    const h: i32 = 28;
    const flags = w32.SWP_NOACTIVATE | w32.SWP_NOZORDER | w32.SWP_NOREDRAW;

    const texts = [_][:0]const u16{
        L("D:\\git\\ghoztty\\README.md"),
        L("https://example.com/a/rather/long/address/that/runs/well/past/the/field/it/sits/in?q=1"),
        L(""),
    };
    var compared: usize = 0;
    for (texts) |text| {
        _ = w32.SetWindowTextW(edit, text);
        for ([_]i32{ 41, 133, 250, 377 }) |w| {
            const g = cacheGeometry(edit, font, screen, w);
            try std.testing.expect(g.cw >= w);

            const wide_dc = w32.CreateCompatibleDC(screen) orelse return error.SkipZigTest;
            defer _ = w32.DeleteDC(wide_dc);
            const wide_bmp = w32.CreateCompatibleBitmap(screen, g.cw, h) orelse return error.SkipZigTest;
            defer _ = w32.DeleteObject(wide_bmp);
            const wide_old = w32.SelectObject(wide_dc, wide_bmp);
            defer _ = w32.SelectObject(wide_dc, wide_old);
            _ = w32.SetWindowPos(edit, null, 0, 0, g.cw, h, flags);
            printEdit(edit, wide_dc);

            const own_dc = w32.CreateCompatibleDC(screen) orelse return error.SkipZigTest;
            defer _ = w32.DeleteDC(own_dc);
            const own_bmp = w32.CreateCompatibleBitmap(screen, w, h) orelse return error.SkipZigTest;
            defer _ = w32.DeleteObject(own_bmp);
            const own_old = w32.SelectObject(own_dc, own_bmp);
            defer _ = w32.SelectObject(own_dc, own_old);
            _ = w32.SetWindowPos(edit, null, 0, 0, w, h, flags);
            printEdit(edit, own_dc);

            const out_dc = w32.CreateCompatibleDC(screen) orelse return error.SkipZigTest;
            defer _ = w32.DeleteDC(out_dc);
            const out_bmp = w32.CreateCompatibleBitmap(screen, w, h) orelse return error.SkipZigTest;
            defer _ = w32.DeleteObject(out_bmp);
            const out_old = w32.SelectObject(out_dc, out_bmp);
            defer _ = w32.SelectObject(out_dc, out_old);
            const k = clipTail(edit);
            for (field_mod.blits(w, g.cw, k)) |b| {
                if (b.w <= 0) continue;
                _ = w32.BitBlt(out_dc, b.dst_x, 0, b.w, h, wide_dc, b.src_x, 0, w32.SRCCOPY);
            }

            // Positive control: the EDIT really printed (its border, and its
            // text where there is any), so two blank bitmaps cannot agree.
            const fill = w32.GetPixel(own_dc, @divTrunc(w, 2), 1);
            var ink: usize = 0;
            var y: i32 = 0;
            while (y < h) : (y += 1) {
                var x: i32 = 0;
                while (x < w) : (x += 1) {
                    if (w32.GetPixel(own_dc, x, y) != fill) ink += 1;
                }
            }
            if (text.len > 0 and w > 100) try std.testing.expect(ink > @as(usize, @intCast(2 * (w + h))) + 20);

            y = 0;
            while (y < h) : (y += 1) {
                var x: i32 = 0;
                while (x < w) : (x += 1) {
                    const want = w32.GetPixel(own_dc, x, y);
                    const got = w32.GetPixel(out_dc, x, y);
                    if (want != got) {
                        std.debug.print("T2538 splice differs: text len {d}, w {d} (cache {d}, k {d}) at {d},{d}: want {x} got {x}\n", .{ text.len, w, g.cw, k, x, y, want, got });
                        return error.TestExpectedEqual;
                    }
                    compared += 1;
                }
            }
        }
    }
    try std.testing.expect(compared > 0);
}

// T2550: the band goes into the back buffer row by row; the buffer is wider
// than the band, so each row lands at its own stride and the columns past the
// band are left alone.
test "T2550: copyRows lands each row at the buffer's stride" {
    const src = [_]u32{ 1, 2, 3, 4, 5, 6 }; // 3 x 2
    var dst = [_]u32{0xAA} ** 10; // stride 5, two rows
    copyRows(&dst, 5, &src, 3, 2);
    try std.testing.expectEqualSlices(u32, &.{ 1, 2, 3, 0xAA, 0xAA, 4, 5, 6, 0xAA, 0xAA }, &dst);
}

// T2550: an idle field is the band's own paint, so a move repaints the band
// alone; the field's frame and client are walked only while it is a live EDIT.
test "T2550: redrawFlags walks the field only while it is being edited" {
    const band = w32.RDW_INVALIDATE | w32.RDW_UPDATENOW;
    try std.testing.expectEqual(band, redrawFlags(false));
    try std.testing.expectEqual(band | w32.RDW_FRAME | w32.RDW_ALLCHILDREN, redrawFlags(true));
}

// T2767: the bar window steps aside only inside a size loop, and never under
// the user's typing - the live EDIT is its child.
test "T2767: deferWhileSizing hides the bar in a drag, never while editing" {
    try std.testing.expect(deferWhileSizing(true, false));
    try std.testing.expect(!deferWhileSizing(true, true));
    try std.testing.expect(!deferWhileSizing(false, false));
    try std.testing.expect(!deferWhileSizing(false, true));
}

test "T2922: deferWhileLive hides the bar in a live pass, never while editing or under the A/B knob" {
    try std.testing.expect(deferWhileLive(true, false, false));
    try std.testing.expect(!deferWhileLive(true, true, false));
    try std.testing.expect(!deferWhileLive(true, false, true));
    try std.testing.expect(!deferWhileLive(false, false, false));
}

// T2550: the back buffer is grown in `back_step` columns and reused for any
// narrower band, so a drag does not make a bitmap per step; a new height makes
// a new one.
test "T2550: the back buffer grows in steps and is reused for narrower bands" {
    var bar: ViewerNavBar = undefined;
    bar.back_dc = null;
    bar.back_bmp = null;
    bar.back_old = null;
    bar.back_bits = null;
    bar.back_w = 0;
    bar.back_h = 0;
    defer bar.freeBack();

    const dc1 = bar.ensureBack(300, 32) orelse return error.SkipZigTest;
    try std.testing.expectEqual(@as(i32, 512), bar.back_w);
    const bmp1 = bar.back_bmp;
    try std.testing.expectEqual(dc1, bar.ensureBack(120, 32).?);
    try std.testing.expectEqual(bmp1, bar.back_bmp); // narrower: same bitmap
    _ = bar.ensureBack(513, 32) orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(@as(i32, 768), bar.back_w);
    _ = bar.ensureBack(100, 40) orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(@as(i32, 40), bar.back_h);
    try std.testing.expect(bar.ensureBack(0, 40) == null);

    // The pixels GDI draws are the pixels `back_bits` sees.
    const dc = bar.back_dc.?;
    const brush = w32.CreateSolidBrush(w32.RGB(0x12, 0x34, 0x56)) orelse return error.SkipZigTest;
    defer _ = w32.DeleteObject(@ptrCast(brush));
    var px = w32.RECT{ .left = 7, .top = 3, .right = 8, .bottom = 4 };
    _ = w32.FillRect(dc, &px, brush);
    _ = w32.GdiFlush();
    try std.testing.expectEqual(@as(u32, 0x123456), bar.back_bits.?[3 * @as(usize, @intCast(bar.back_w)) + 7] & 0xFFFFFF);
}
