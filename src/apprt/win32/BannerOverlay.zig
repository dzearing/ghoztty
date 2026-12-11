//! Sticky pane-banner overlay (T35/T91). Windows analog of the Mac
//! `SurfacePaneBanner`: a card rendered above the terminal content of a
//! pane that persists (survives scrolling, screen clears, content updates)
//! until changed or cleared.
//!
//! Like DimOverlay/Scrollbar, the banner is a WS_EX_LAYERED popup owned by
//! its surface HWND — DWM composites it above the surface's OpenGL
//! content, which a plain child window cannot reliably do. Unlike the dim
//! overlay it is NOT click-through: `[text](url)` links are clickable
//! (hand cursor + ShellExecuteW), a multi-line banner collapses/expands on
//! click, and a click on a single-line banner focuses the pane underneath.
//!
//! The window covers the band the layout reserves above the terminal
//! (T101) and is fully OPAQUE (T131): it paints the pane background, then
//! the floating glass card inside it (`banner_card.zig`, the port of Mac's
//! `GlassCardBackground`). It used to be a translucent full-width strip,
//! which let the stale terminal pixels behind the band show through — that
//! see-through is what read as "text scrolling behind the banner".
//!
//! On the composition path (T2559) a pane whose window spans its band
//! (T2566) and publishes a composition tree takes the banner into that tree
//! instead: the same frame is rendered into a DIB and uploaded to a
//! `comp_overlay.Layer` at the top of the pane, the popup stays hidden, and
//! the pane window offers its band-area mouse input to `routeMouse`. The
//! popup comes back whenever the tree goes.
//!
//! Content comes from the pure banner_markdown block parser (unit tested
//! in every lane): text lines, headings, thematic-break rules, lists with
//! a shared marker gutter (bullets / ordered numbers / native checkbox
//! boxes), and pipe tables with bold-measured column widths, `:` alignment
//! and long-cell word wrap. This file owns only the windowing, GDI
//! measurement, and painting.

const std = @import("std");
const builtin = @import("builtin");
const w32 = @import("win32.zig");
const brush_cache = @import("brush_cache.zig");
const FrameClock = @import("FrameClock.zig");
const pane_clip = @import("pane_clip.zig");
const chrome_fanout = @import("chrome_fanout.zig");
const chrome_reposition = @import("chrome_reposition.zig");
const App = @import("App.zig");
const markdown = @import("banner_markdown.zig");
const card = @import("banner_card.zig");
const banner_layout = @import("banner_layout.zig");
const banner_glide = @import("banner_glide.zig");
const BannerFreeze = @import("BannerFreeze.zig");
const banner_card_layers = @import("banner_card_layers.zig");
const resize_paint = @import("resize_paint.zig");
const banner_link = @import("banner_link.zig");
const type_ramp = @import("type_ramp.zig");
const Surface = @import("Surface.zig");
const color_math = @import("color_math.zig");
const desk_palette = @import("desk_palette.zig");
const pane_elevation = @import("pane_elevation.zig");
const paint_probe = @import("paint_probe.zig");
const Dib32 = @import("dib32.zig");
const icon_button = @import("icon_button.zig");
const icon_paint = @import("icon_button_paint.zig");
const homedir = @import("../../os/homedir.zig");
const comp_overlay = @import("../../renderer/comp_overlay.zig");

const log = std.log.scoped(.win32_banner);

pub const WINDOW_CLASS_NAME = std.unicode.utf8ToUtf16LeStringLiteral("GhozttyBannerOverlay");

/// Window opacity (LWA_ALPHA). FULLY opaque (T131): the card's own
/// translucency is composited against the pane background in
/// `banner_card.render`, so nothing behind the window can bleed through.
/// A window-wide alpha let stale terminal pixels in the reserved band show
/// through the banner — the user-visible "text scrolling behind" bug. The
/// window stays WS_EX_LAYERED because that is what puts it above the
/// surface's OpenGL content.
const STRIP_ALPHA: u8 = 255;

/// Margin between the card and the band edges (Mac `GlassCard.outerMargin`).
const MARGIN: f32 = card.MARGIN;

/// Unscaled layout metrics. The Mac banner is a 12pt system font with
/// 12pt padding; the px metrics that mirror a Mac point value scale by
/// `FONT_H / 12`.
///
/// The base font is the type ramp's BODY as of T583 — it used to be a flat
/// 15 px, the eighth and last copy of the number T313 retired from every
/// dialog, which left the banner the one piece of Ghoztty text still set at
/// the size the rest of the app had moved off (`banner_layout`'s type
/// section has the full story).
const PAD: f32 = card.PADDING;
const FONT_H: f32 = banner_layout.body_dip;
const LINE_H: f32 = banner_layout.line_dip;
/// Vertical gap between blocks (Mac: VStack spacing 8).
const BLOCK_GAP: f32 = 8.0;
/// Vertical gap between list rows / table rows (Mac: Grid spacing 4).
const ROW_GAP: f32 = 4.0;
/// Gap between a list marker gutter and item content (Mac: 6).
const GUTTER_GAP: f32 = 6.0;
/// Horizontal gap between table columns (Mac: 18).
const COL_GAP: f32 = 18.0;
/// Native checkbox side (Mac: 12 at 12pt → the base font size at ours, so
/// a task-list box is exactly as tall as the text beside it).
const CHECK_SIDE: f32 = FONT_H;
/// Tail-truncation glyph for a cell that runs past `MAX_CELL_LINES`.
const ELLIPSIS = "…";
/// Negative-control switch (kept, deliberately): true restores the
/// pre-T123 table sizing — the fixed 360pt cap, no mid-string break, no
/// 3-line cell cap. Flipping it and re-running `pane-banner.ps1` must fail
/// exactly the 6 assertions of the T123 table block in section 6g and
/// nothing else; that is how those assertions were shown to test the fix
/// rather than the harness. (Measured 2026-08-12, T283: 6 FAILED / 109
/// passed — the >360px value wrapping on a wide pane, both narrow-pane
/// reflow assertions, the mid-string break, and both 3-line-cap
/// assertions. Nothing in 6h moves.)
///
/// T283 had to reshape it to keep that promise. It used to return the
/// single-line fast path out of `layoutInline` outright, which meant a
/// neutered build did not wrap table cells AT ALL — so the 360pt cap it
/// restores had no observable consequence and `a >360px value does not
/// wrap`, the assertion that names the user's report, could not fail no
/// matter how the flag was set. It also took T377's paragraph/heading/list
/// wrapping down with it (5 of section 6h went red), which is a control
/// reaching outside its own claim. Both halves are the `glyphCentered()`
/// shape from T209: a control that cannot adjudicate its own assertion.
const T123_NEUTERED = false;
/// The same negative control for T377: true restores the pre-T377 world
/// where ONLY table cells wrapped — a paragraph, a heading and a list row
/// were each drawn as one `drawInlineLine` at a fixed line height, and the
/// content column ran to one card padding from the band edge, i.e. straight
/// under the collapse chevron. Flipping it and re-running `pane-banner.ps1`
/// must fail exactly the section-6h assertions and nothing else.
const T377_NEUTERED = false;

/// The width a non-table block wraps against. `0` is `layoutInline`'s
/// "width unknown" signal, which is precisely the pre-T377 single-line
/// path, so the negative control needs no second code path to drift.
fn wrapWidth(content_w: i32) i32 {
    return if (T377_NEUTERED) 0 else content_w;
}
/// Collapsed content height: first line fully visible plus a sliver that
/// fades out (Mac: 24 at 12pt → one and a half of our line boxes).
const COLLAPSED_H: f32 = LINE_H * 1.5;
/// Timer id for the collapse/expand animation heartbeat (T149).
const COLLAPSE_TIMER_ID: usize = 1;
/// Timer id for the frozen-frame glide (T2252): runs alongside the collapse
/// heartbeat and on past it, until the terminal under the copy has settled.
const GLIDE_TIMER_ID: usize = 2;

/// Posted to the (hidden) popup by `invalidate` on the visual path (T2559),
/// so a burst of changes in one pass - text, colours, width - renders the
/// layer once. The popup's own class, so it shares no WM_APP registry.
const WM_APP_BANNER_VISUAL: u32 = 0x8000 + 1;

/// Negative control for `comp-present.ps1`'s T2559 section. Flipping it
/// keeps the banner a popup on the composition path, as before T2559, so the
/// section's "shown as visual" and band-click assertions go red.
const T2559_NEUTERED = false;

/// Negative control for `comp-present.ps1`'s J7-J9. Flipping it drops the
/// visual frozen copy on the composition path, as T2559 left it, so a toggle
/// there reflows in view and J7/J9 go red.
const T2617_NEUTERED = false;

/// Negative control for `pane-banner.ps1`'s T149 section, the same seam
/// `T377_NEUTERED` gives the wrap work above. Flipping it restores the
/// pre-T149 jump cut — card and terminal both snapping in one frame — and
/// re-running the script must fail exactly the 6f2 assertions that are about
/// MOTION and nothing else. (Measured 2026-08-09: 6 of the 14 go red — the
/// three frame assertions in each direction — while the eight survivors are
/// the toggle and settled-geometry ones, which are 6f's claim restated, and
/// no assertion outside 6f2 moves.)
const T149_NEUTERED = false;

/// Negative control for `pane-banner.ps1`'s T833 assertions. Flipping it
/// restores the pre-T833 behavior — the animation heartbeat ticks and logs,
/// but only `updatePosition`'s resize path ever dirties the client — so an
/// EXPAND, whose window height never changes, freezes on whichever frame the
/// toggle's own invalidate happened to catch. Re-running the script must fail
/// exactly the 6f2 "reaches the screen" assertions in the expand direction and
/// nothing else.
const T833_NEUTERED = false;

/// Negative control for `pane-banner.ps1`'s T2252 section. Flipping it
/// restores the pre-T2252 toggle: no frozen copy, no flushed resize, so the
/// terminal reflows in view under the moving card. Re-running the script must
/// fail exactly the glide assertions and nothing else. (Measured 2026-10-25:
/// the six T2252 assertions go red - one copy per click, the copy up before
/// the resize, released on landing, each direction - and all 154 others pass.)
const T2252_NEUTERED = false;
/// Negative control for `comp-present.ps1`'s T2798 rows: the card's toggle
/// stays on the stepped tick, as before T2798. (Measured 2026-11-08 through
/// the same early return under GHOZTTY_DEBUG_BANNER_COLLAPSE_STEPPED=1:
/// exactly J12/J13 go red and the 111 others pass.)
const T2798_NEUTERED = false;

/// Negative control for `pane-banner.ps1`'s T2707 section. Flipping it
/// reserves the strip's raw height again, not whole grid rows, so the last
/// row moves with each banner height and the section's "ends where it does
/// with no banner" assertions go red.
const T2707_NEUTERED = false;

/// Negative control for `pane-banner.ps1`'s T1344 assertions. Flipping it
/// restores the pre-T1344 direct paint: every stage of a frame — the band
/// fill, the card backdrop blit, each text run, the collapse fade, the
/// chevron — lands straight in the window's own DC, and DWM is free to
/// composite whatever half-drawn state it finds between two of them. That is
/// the flicker the user reported on expand/collapse, where the card resizes
/// ~11 times in 180 ms and each of those frames repaints the whole client.
/// Re-running the script must fail exactly the T1344 assertions (every
/// `banner paint` line reports `buffered=0`) and nothing else.
const T1344_NEUTERED = false;

/// An offscreen frame rendered ahead of its present (`prepareResize`, T2400).
const Prepared = struct {
    dc: w32.HDC,
    bmp: *anyopaque,
    old: ?*anyopaque,
    w: i32,
    h: i32,
    /// What the frame was drawn under; `present` hands it over only when
    /// the overlay still matches (`PrepKey`).
    key: PrepKey,
};

/// The state a prepared frame depends on beyond its size (T2400). A layout
/// pass can change any of it between `prepareResize` and the `present` that
/// follows - the first pass places a banner before `applyCardRegions` gives
/// it its glass desk and nesting - and a frame drawn under the old state
/// would be presented and then sit there, since nothing repaints a banner
/// at rest.
const PrepKey = struct {
    glass: ?BannerOverlay.GlassDesk,
    glass_at: ?[2]i32,
    nested: bool,
    card_corner: i32,
    collapsed: bool,
    scale: f32,
    bg: color_math.Rgb,
    pane_bg: color_math.Rgb,
    fg: color_math.Rgb,
};

/// Negative control for `divider-flicker.ps1`'s T2400 dark-frame count.
/// Flipping it puts the banner back in SLWA mode, where a resize is a
/// `SetWindowPos` followed by a synchronous paint, and DWM can compose the
/// grown strip between the two: the `-Live -Control banner` capture must
/// count single black strip frames again. (The T1344 control implies it - a
/// direct paint needs the window's own DC.) Measured 2026-11-02: it no
/// longer does - 0 dark frames over 7 cells, the SLWA path confirmed in the
/// app log - so the dark reading is undefended live until T2643.
const T2400_NEUTERED = false;

/// Negative control for `pane-banner.ps1`'s T758 assertions. Flipping it
/// restores the pre-T758 world — a banner's dot-relative links keep the
/// directory they were PARSED in, so a `cd` in the pane leaves them pointing
/// at wherever the text was set. Re-running the script must fail exactly the
/// two 6k assertions that are about the MOVE (the same banner text pointing
/// into the new directory, and the re-parse that puts it there) and nothing
/// else — the resolve-at-set-time assertion and the absolute-path control
/// describe behavior this flag does not touch, so they must survive.
/// (Measured 2026-09-15, T758: 2 FAILED / 146 passed, exactly those two.)
const T758_NEUTERED = false;
/// Chevron toggle glyph half-width / height.
const CHEV_W: f32 = 5.0;
const CHEV_H: f32 = 3.5;

/// Heading text DIP per level, anchored to the type ramp (T583): h1 is the
/// ramp's subtitle, h6 is its body, and the four between step evenly. Mac
/// runs 17/16/15/14/13/12pt over a 12pt base; the shape is the same six-step
/// scale, sized from OUR ramp instead of a second set of numbers.
const heading_px = blk: {
    var out: [6]f32 = undefined;
    for (&out, 0..) |*h, i| h.* = banner_layout.headingDip(i + 1);
    break :blk out;
};
/// Number of cached font size classes: base + 6 heading levels.
const size_classes = 7;

/// The task-list checkbox green (Apple systemGreen, what the Mac's
/// `Color.green` resolves near).
const GREEN = color_math.Rgb{ .r = 52, .g = 199, .b = 89 };

pub const BannerOverlay = struct {
    alloc: std.mem.Allocator,
    /// The pane this banner belongs to. Supplies the viewer-split target and
    /// the origin directory for the link action menu (T165) — the win32
    /// analog of Mac's weak `BannerLinkOpener.surface`. The Surface owns the
    /// overlay and destroys it in its own deinit, so the pointer cannot
    /// outlive the pane.
    ///
    /// Optional because the class-behavior tests below drive a bare overlay
    /// against a plain owner window, with no pane behind it. Everything a
    /// link action needs from a pane degrades to "hand it to the shell"
    /// rather than to a null deref — the same fallback Mac takes when its
    /// weak surface or controller is gone.
    surface: ?*Surface,
    /// The surface HWND this banner sits on top of (popup owner).
    owner: w32.HWND,
    hwnd: w32.HWND,
    /// Arena holding the parsed blocks and their text (reset per setText).
    arena: std.heap.ArenaAllocator,
    blocks: []const markdown.Block = &.{},

    /// Does this banner's text carry a dot-relative autolink, i.e. does a
    /// `cd` in the pane change where one of its links points (T758)? Mac
    /// re-resolves on every render pass; the overlay caches parsed blocks
    /// and repaints far more often than the cwd moves, so it re-parses on
    /// the cwd change instead — and only for the banners that can care.
    cwd_dependent: bool = false,

    /// Multi-line banners collapse/expand on click (Mac chevron parity).
    collapsible: bool = false,
    /// Is the pointer over the collapse chevron? (T204 — the chevron had no
    /// hover state at all, which is why the user asked "why doesn't the
    /// chevron in the banner have a similar hover?". It is an icon button
    /// like every other one now, so it needs the hot-tracking every other one
    /// already had.)
    hover_chevron: bool = false,
    /// Whether `TrackMouseEvent` is armed, so WM_MOUSELEAVE arrives and the
    /// hover can be dropped when the pointer leaves the overlay.
    mouse_tracked: bool = false,
    collapsed: bool = false,
    /// Hidden under the pane header until its (i) shows it (T4274, Mac
    /// `SurfacePaneBanner.hidden`): the card's settled height is 0, so the
    /// layout reserves no band and the window comes down once a hide has
    /// finished animating. Written by the owning surface
    /// (`Surface.bannerLayoutInset`, `setBannerShown`), never by a click here.
    hidden: bool = false,
    /// The in-flight collapse/expand, if any (T149): the card height the
    /// toggle started from, and when it started. Null when settled.
    ///
    /// The TARGET height is deliberately not stored — it is whatever
    /// `cardHeight()` answers for the (already flipped) `collapsed` state,
    /// so a banner whose text changes mid-flight animates to the new
    /// settled height instead of to a stale one.
    collapse_anim: ?struct {
        from_h: i32,
        start: std.time.Instant,
    } = null,
    /// The frozen copy of the terminal standing in for it while a toggle's
    /// one resize lands (T2252), and the window that shows it.
    freeze: BannerFreeze,
    glide: ?struct {
        start: std.time.Instant,
        /// Total travel of the copy, px down (`banner_glide.travel`).
        delta: i32,
        /// The last `present_seq` seen, and when it last moved.
        seq: u32,
        seq_at: std.time.Instant,
        /// Frames the terminal presented while the copy was up.
        frames: u32 = 0,
        /// The copy's glide was declared to the compositor (T2763) and the
        /// tick only watches for the release.
        compositor: bool = false,
        /// Ticks that moved the copy on this thread (the stepped path).
        ui_steps: u32 = 0,
    } = null,
    hinstance: w32.HINSTANCE,
    /// Expanded content height in px (excludes padding), lazily computed;
    /// -1 means stale (recompute on next use).
    content_h: i32 = -1,

    /// The card height the LAST paint actually put on the screen (T833), or
    /// -1 before the first one. `paintedCardHeight()` is what the next paint
    /// would draw; this is what the pixels currently show, which is the only
    /// thing that can answer "is the card stale?" — during an expand the
    /// window keeps the settled band the whole way, so its size cannot.
    painted_h: i32 = -1,

    /// Did the LAST frame render offscreen (T1344)? Observed from the DC the
    /// stages were actually handed — `WindowFromDC` names the window for a
    /// screen DC and nothing for a memory one — so this is a reading rather
    /// than a copy of the flag that decided it. The unit lane asserts it; the
    /// same observation is what `banner paint ... buffered=` logs.
    last_frame_buffered: bool = false,

    /// The opacity the LAST paint gave the banner body (T677), 0–255. 255
    /// whenever nothing is animating, which is every frame but the ~11 after
    /// a toggle. Read by the unit lane and logged as `banner body alpha=`,
    /// the same shape `banner collapse h=` uses for the card's travel — the
    /// fade is a per-frame number, so it is asserted as one rather than
    /// eyeballed.
    last_body_alpha: u8 = 255,

    /// Height the window layout reserved for this strip ABOVE the owner
    /// pane (T101). The layout shrinks/offsets the owner HWND by this and
    /// `updatePosition` glues the strip into the vacated band, so the
    /// terminal grid starts below the banner instead of under it. 0 until
    /// a layout pass ran (then the strip falls back to overlapping the
    /// owner top so it is never lost). A whole number of grid rows (T2707).
    inset: i32 = 0,
    /// The (natural, band) pair `logStrip` last reported (T2707).
    strip_logged: [2]i32 = .{ -1, -1 },

    /// Width of the pane slot the banner spans, fed TOP-DOWN by the window
    /// layout (T123). Table columns are sized from it, so the banner
    /// reflows live with the pane and can never act as a minimum pane
    /// width. 0 until a layout pass ran — then column sizing falls back to
    /// the old fixed cap so the first paint is never absurdly wide.
    pane_w: i32 = 0,

    scale: f32 = 1.0,
    bg: u32 = 0, // COLORREF card fill
    bg_rgb: color_math.Rgb = .{ .r = 0, .g = 0, .b = 0 },
    /// The pane's own background — what the band around the card shows,
    /// and the backdrop the card's wash is composited over (T131).
    pane_bg_rgb: color_math.Rgb = .{ .r = 0, .g = 0, .b = 0 },
    fg: u32 = 0xFFFFFF,
    fg_rgb: color_math.Rgb = .{ .r = 255, .g = 255, .b = 255 },
    link_fg: u32 = 0xFF9C4F, // COLORREF is 0x00BBGGRR
    divider: u32 = 0,
    bg_brush: ?w32.HBRUSH = null,
    /// The window is in `SetLayeredWindowAttributes` mode: every frame goes
    /// through WM_PAINT into its redirection surface. False (the default)
    /// means frames are PRESENTED with `UpdateLayeredWindow` (T2400), which
    /// a window that ever took an SLWA call refuses - so a test that claims
    /// the alpha slot, or a ULW Windows will not take, lands here.
    alpha_set: bool = false,
    /// While `present` renders a frame for a size the window has not taken
    /// yet, the client rect every paint stage measures against (T2400).
    present_size: ?w32.RECT = null,
    /// A frame `prepareResize` rendered before the layout pass moved any
    /// window, waiting for the `present` that hands it over (T2400). Rendering
    /// is most of a resize's cost, and done inside the pass it sat between
    /// the pane moves and the divider paint, the gap in which a viewer's page
    /// is composed at its new place while every GDI pixel is still at its old
    /// one. Dropped by the first `present` that runs, used or not.
    prepared: ?Prepared = null,
    /// While `prepareResize` renders, where the window is about to be, in its
    /// glass desk's parent's client pixels: the glass slice is read from
    /// there rather than from where the window still is.
    present_at: ?[2]i32 = null,
    /// The elevated card's corner diameter for the strip's top corners, 0
    /// for square ones (T1851), and the region last applied for it.
    card_corner: i32 = 0,
    card_region_key: u64 = 0,
    /// The columns of the strip on show while its pane is cut - a blade
    /// gliding out of its strip, a card past the window's edge (T2661) -
    /// null while all of it is. The window region cuts the strip to them.
    clip_span: ?banner_layout.Span = null,
    /// The cut the window region last applied (T2857) - `clip_span` names
    /// the cut WANTED, which moves ahead of the region during a place.
    region_span: ?banner_layout.Span = null,
    /// The banner sits inside an elevated pane's rounded card, so its own
    /// card's corners are concentric with the pane's (T1900,
    /// `banner_card.nestedRadius`) rather than the shared card radius.
    nested: bool = false,

    /// Cached card backdrop (T131): the band background + elevation shadow
    /// + card fill/sheen/rim, rendered by `banner_card` into a DIB section
    /// and blitted under the text. Regenerated only when the band size, the
    /// pane background, or the DPI scale changes — a banner repaint (hover,
    /// collapse, content update) reuses it.
    card_dc: ?w32.HDC = null,
    card_bmp: ?*anyopaque = null,
    card_bits: ?[*]u32 = null,
    card_w: i32 = 0,
    card_h: i32 = 0,
    /// Rows the DIB section behind `card_dc` holds (T1349), at least
    /// `card_h`. A collapse or expand renders the card at a new height on
    /// every frame; the section is sized to the window's client up front, so
    /// those frames re-render into it instead of creating a fresh one each.
    card_cap_h: i32 = 0,
    /// How many times the section has been (re)created — what the unit lane
    /// reads to prove an animation reuses it.
    card_allocs: u32 = 0,
    card_bg: color_math.Rgb = .{ .r = 0, .g = 0, .b = 0 },
    card_scale: f32 = 0,
    /// `nested` the cached backdrop was rendered for (T1900).
    card_nested: bool = false,
    /// The glass the cached card was built over (T1884): the desk it was
    /// cut from and where on it the strip sat. A move on the desk is a new
    /// slice of the gradient, so it is a rebuild like a resize.
    card_glass: ?GlassDesk = null,
    card_glass_at: [2]i32 = .{ 0, 0 },
    /// Scratch for the sheet thinned under a glass card (T2255).
    card_thin: []u32 = &.{},

    /// The window's desk while its panes are glass (T1884), null otherwise.
    /// Mac draws no base fill under a glass pane's banner, so the band round
    /// the card is the pane's glass sheet, and the card is that sheet thinned
    /// with a rim and a shadow (T2255); this window is a popup of its own over the pane's card, so it lays
    /// that sheet down itself from the same gradient.
    glass: ?GlassDesk = null,
    /// The card's colour at its middle when it was last built over glass -
    /// what the marks drawn on the card (a checkbox, secondary ink, the
    /// collapse fade) blend against in place of the solid card fill.
    glass_strip: ?color_math.Rgb = null,

    /// Lazy font cache: size class (0 base, 1–6 headings) × style bits
    /// (bold | italic<<1 | ul<<2 | code<<3).
    fonts: [size_classes * 16]?*anyopaque = @splat(null),

    /// The pane's composition tree, when it publishes one (T2559), and the
    /// banner's layer on it. `on_visual`: the banner is drawn by the layer
    /// and the popup is hidden.
    slot: ?*comp_overlay.Slot = null,
    layer: comp_overlay.Layer = .{ .rank = .banner },
    on_visual: bool = false,
    /// The layer's pixels are out of date; the next placement re-renders.
    visual_dirty: bool = true,
    /// A WM_APP_BANNER_VISUAL is in the popup's queue.
    visual_posted: bool = false,
    /// Which button went down on the visual, so its release is the
    /// banner's wherever the pointer went and a drag that began in the grid
    /// keeps its release.
    visual_press: enum { none, left, right } = .none,
    /// A toggle's card as compositor pieces over the layer (T2798), and the
    /// overrides `renderOverride` cuts them with.
    pieces: banner_card_layers.CardLayers = .{},
    force_card_h: ?i32 = null,
    force_body_alpha: ?u8 = null,
    force_no_tail: bool = false,
    /// The running toggle's card was declared to the compositor (T2798), and
    /// how many ticks re-rendered it on this thread instead.
    collapse_on_comp: bool = false,
    collapse_ui_steps: u32 = 0,

    /// Link hit rects, rebuilt on every paint (client coordinates).
    links: std.ArrayList(LinkRect) = .empty,

    /// Which link the pointer is over, identified by its URL slice's POINTER
    /// (T165). Not an index into `links`: one `[text](url)` occurrence can
    /// produce several hit rects — nested styling splits it, and so does a
    /// wrap — and the whole link must go solid together, the way Mac keys its
    /// hover on the link's character range. The parser `arena.dupe`s the URL
    /// once per occurrence, so the slice's `.ptr` IS that occurrence's
    /// identity, and two `[a](x)`/`[b](x)` links with the same text are still
    /// two different pointers. Cleared on `setText` — the arena reset that
    /// frees the URLs is what makes the pointer meaningless.
    hover_link: ?[*]const u8 = null,

    /// Scratch for the decoded path a file link hands to a viewer pane
    /// (T165). The viewer dupes what it keeps, so the buffer only has to
    /// outlive the call.
    viewer_path_buf: [std.fs.max_path_bytes]u8 = undefined,

    const LinkRect = struct {
        rect: w32.RECT,
        /// Arena-owned (lives until the next setText).
        url: []const u8,
    };

    /// Where a window's desk lies (T1884): `parent` is the top-level window,
    /// (`left`, `top`) the desk's origin in its client area, and the desk is
    /// `full_w` x `full_h` of `palette`.
    pub const GlassDesk = struct {
        parent: w32.HWND,
        left: i32,
        top: i32,
        full_w: i32,
        full_h: i32,
        palette: desk_palette.Palette,
        /// The pane's sheet under the strip (T2086): thin, and faded, on an
        /// unfocused pane among several, as its card is round it.
        sheet: pane_elevation.Sheet = .{},
    };

    pub fn create(
        alloc: std.mem.Allocator,
        surface: ?*Surface,
        owner: w32.HWND,
        hinstance: w32.HINSTANCE,
    ) !*BannerOverlay {
        try registerClassOnce(hinstance);

        const self = try alloc.create(BannerOverlay);
        errdefer alloc.destroy(self);

        self.* = .{
            .alloc = alloc,
            .surface = surface,
            .owner = owner,
            .hwnd = undefined,
            .arena = std.heap.ArenaAllocator.init(alloc),
            .freeze = BannerFreeze.init(alloc),
            .hinstance = hinstance,
            .slot = if (surface) |s| &s.comp_overlay_slot else null,
        };

        // WS_EX_LAYERED — DWM-composited above OpenGL content.
        // WS_EX_NOACTIVATE — clicks never move activation to the popup.
        // WS_EX_TOOLWINDOW — out of the taskbar / Alt-Tab list.
        // Deliberately not WS_EX_TRANSPARENT: links/collapse are clickable.
        const ex_style: u32 = w32.WS_EX_LAYERED | w32.WS_EX_NOACTIVATE |
            w32.WS_EX_TOOLWINDOW;

        const hwnd = w32.CreateWindowExW(
            ex_style,
            WINDOW_CLASS_NAME,
            std.unicode.utf8ToUtf16LeStringLiteral(""),
            w32.WS_POPUP,
            0,
            0,
            1,
            1, // placeholder — updatePosition glues to the owner
            owner,
            null,
            hinstance,
            null,
        ) orelse return error.Win32Error;

        _ = w32.SetWindowLongPtrW(hwnd, w32.GWLP_USERDATA, @bitCast(@intFromPtr(self)));
        self.hwnd = hwnd;
        return self;
    }

    pub fn destroy(self: *BannerOverlay) void {
        _ = w32.SetWindowLongPtrW(self.hwnd, w32.GWLP_USERDATA, 0);
        _ = w32.DestroyWindow(self.hwnd);
        // Children before the layer they hang on (T2798).
        self.pieces.drop();
        self.layer.deinit();
        self.dropPrepared();
        self.freeze.deinit();
        self.clearFonts();
        self.releaseCardSurface();
        self.alloc.free(self.card_thin);
        if (self.bg_brush) |b| _ = w32.DeleteObject(@ptrCast(b));
        self.links.deinit(self.alloc);
        self.arena.deinit();
        self.alloc.destroy(self);
    }

    /// Replace the banner source text (raw markdown) and repaint. The
    /// caller keeps ownership of `text`; empty text is the caller's cue to
    /// destroy/hide instead — here it just paints an empty strip.
    pub fn setText(self: *BannerOverlay, text: []const u8) void {
        _ = self.arena.reset(.retain_capacity);
        self.links.clearRetainingCapacity();
        // The reset above freed every URL, so the hover's identity pointer
        // now names nothing (T165).
        self.hover_link = null;
        // Bare relative paths in the text resolve against the pane, here
        // and not at click time, because the parser is what decides whether
        // they are links at all: with nothing to resolve against they stay
        // plain text rather than becoming a link that goes nowhere (T539).
        var home_buf: [std.fs.max_path_bytes]u8 = undefined;
        self.blocks = markdown.parseBlocks(
            self.arena.allocator(),
            .{
                .cwd = if (self.surface) |s| s.pwd else null,
                .home = homedir.home(&home_buf) catch null,
            },
            text,
        ) catch &.{};
        self.cwd_dependent = markdown.dependsOnCwd(text);
        self.collapsible = std.mem.indexOfScalar(u8, text, '\n') != null;
        if (!self.collapsible) self.collapsed = false;
        self.content_h = -1;
        // The ONLY repaint a same-height text change gets on the popup path:
        // the layout pass that follows presents nothing when the band keeps
        // its size. pane-banner.ps1 2c went 0 -> 0 without it (T4046).
        self.invalidate();
    }

    /// The pane's working directory moved (T758). Re-parse the SAME source
    /// text so `.\…`/`..\…` links point where that text means NOW, which is
    /// what Mac gets for free by taking `cwd` on every render pass.
    ///
    /// Returns whether it re-parsed. A banner with no dot-relative link
    /// cannot have changed, so it is left alone — a shell reports its cwd on
    /// every prompt, and re-parsing every banner on every prompt is work
    /// nobody asked for.
    pub fn refreshForCwd(self: *BannerOverlay, text: []const u8) bool {
        if (T758_NEUTERED or !self.cwd_dependent) return false;
        // Same text, so the collapsed/expanded state and the strip height
        // survive; only the link targets move.
        self.setText(text);
        log.debug("banner cwd re-resolve len={d}", .{text.len});
        return true;
    }

    /// Refresh card colors from the pane's effective background (per-pane
    /// tint or config background) and the config foreground. The fill is
    /// Mac's glass wash — `lighten(0.06)` on a dark pane, `darken(0.04)` on
    /// a light one (T131) — composited, not translucent.
    pub fn setColors(self: *BannerOverlay, pane_bg: color_math.Rgb, fg: color_math.Rgb) void {
        const light = color_math.isLight(pane_bg);
        const strip = card.fillColor(pane_bg);
        // The band around the card is the pane's own background, so a pane
        // background change repaints even when the card fill rounds to the
        // same value.
        const bg_changed = !std.meta.eql(self.pane_bg_rgb, pane_bg);
        self.pane_bg_rgb = pane_bg;
        const div = if (light)
            color_math.darken(pane_bg, 0.25)
        else
            color_math.lighten(pane_bg, 0.25);
        const bg_ref = w32.RGB(strip.r, strip.g, strip.b);
        const fg_ref = w32.RGB(fg.r, fg.g, fg.b);
        const link_ref: u32 = if (light) w32.RGB(0, 102, 204) else w32.RGB(90, 160, 255);
        const div_ref = w32.RGB(div.r, div.g, div.b);
        if (!bg_changed and bg_ref == self.bg and fg_ref == self.fg and
            link_ref == self.link_fg and div_ref == self.divider and
            self.bg_brush != null) return;
        self.bg = bg_ref;
        self.bg_rgb = strip;
        self.fg = fg_ref;
        self.fg_rgb = fg;
        self.link_fg = link_ref;
        self.divider = div_ref;
        if (self.bg_brush) |b| _ = w32.DeleteObject(@ptrCast(b));
        self.bg_brush = w32.CreateSolidBrush(bg_ref);
        self.invalidate();
    }

    /// How the next `updatePosition` changes the shown popup's columns
    /// (T2642): `gains` when its owner pane grew or moved, `loses` when it
    /// only narrowed. The layout pass orders the popup against its divider
    /// paint by it (`banner_layout.stripChange`). `same` on the visual path,
    /// which the pane's window clips, and for a hidden popup.
    pub fn placeChange(self: *const BannerOverlay) banner_layout.StripChange {
        if (self.on_visual or w32.IsWindowVisible_(self.hwnd) == 0) return .same;
        var cur: w32.RECT = undefined;
        var owner: w32.RECT = undefined;
        if (w32.GetWindowRect(self.hwnd, &cur) == 0) return .same;
        if (!self.ownerRect(&owner)) return .same;
        return banner_layout.stripChange(cur.left, cur.right, owner.left, owner.right);
    }

    /// Where the owner pane is drawn, in screen coordinates (T2817): its
    /// window, or mid-glide in the composition tree its visual - the window
    /// stays parked there (at the strip, unfolding), so a popup placed over
    /// the window sat at the tuck, cut to the sliver of it in view, while
    /// the card it belongs to came out.
    fn ownerRect(self: *const BannerOverlay, out: *w32.RECT) bool {
        const s = self.surface orelse return w32.GetWindowRect(self.owner, out) != 0;
        return pane_clip.drawnRect(self.owner, s.tree_glide_at, s.parent_window.hwnd, out);
    }

    /// Glue the strip into the band the window layout reserved above the
    /// owner pane (T101; screen coordinates). Hides when the owner is not
    /// visible (hidden split, other tab, hero carousel), or when part of it
    /// lies outside its window - a folding card sliding past the edge
    /// (T2227): the window clips the pane, never this popup. Idempotent —
    /// doubles as the reposition call.
    pub fn updatePosition(self: *BannerOverlay, scale: f32) void {
        // A frame rendered ahead (`prepareResize`) lives for this pass only,
        // so a later present can never hand over content it predates.
        defer self.dropPrepared();
        // Hidden under the pane header (T4274) and done animating there: the
        // window comes down. A glide still standing in for the terminal is
        // left to finish on its own clock (`hide` would end it).
        if (self.hidden and self.collapse_anim == null) {
            _ = w32.ShowWindow(self.hwnd, w32.SW_HIDE);
            if (self.on_visual) self.layer.setVisible(false);
            return;
        }
        // In the pane's own tree the window clips it and hides it with the
        // pane, so a fold, a hidden split or another tab needs nothing here.
        if (self.syncPath()) return self.placeVisual(scale);
        var rect: w32.RECT = undefined;
        if (!self.ownerRect(&rect)) return;
        // A pane partly cut - mid-glide out of (or into) its strip, or past
        // the window's edge - takes its banner cut to the same columns
        // (T2661). It used to hide it for the whole glide (T2227), so a blade
        // dragged back out came back without its banner.
        const span = self.shownSpan(rect) orelse {
            self.hide();
            return;
        };
        self.clip_span = if (span.isWhole(rect.right - rect.left)) null else span;
        // The acceptance oracle (stack-fold-slide.ps1): a cut banner shown.
        if (self.clip_span != null or w32.IsWindowVisible_(self.owner) == 0) log.debug("banner cut span left={d} right={d} width={d} at={d} owner_shown={}", .{
            span.left,
            span.right,
            rect.right - rect.left,
            rect.left,
            w32.IsWindowVisible_(self.owner) != 0,
        });
        // The owner spans the pane slot's full width (the layout only ever
        // offsets its TOP by the band), so its rect is the pane width the
        // banner content must size itself to (T123).
        const strip = self.insetHeight(scale, rect.right - rect.left);
        // `inset` > 0: the layout moved the owner down by that much; the
        // strip fills the vacated band exactly (bottom-clipped when the
        // clamp engaged in a degenerate short pane), the whole-row rounding
        // under the card included (T2707). `inset` == 0: no layout pass ran
        // yet — fall back to overlapping the owner top so the strip is
        // never lost.
        const settled = self.settledHeight(strip);
        self.logStrip(strip, settled);
        // While the card animates (T149) the popup has to cover BOTH the
        // band the layout reserved and the card's height right now.
        // Collapsing, the terminal has ALREADY snapped up under the settled
        // (short) band while the card is still tall, so the card overhangs
        // the terminal for the length of the animation — exactly what Mac's
        // overlay does, and the reason the inset can snap at all. Expanding,
        // the card is shorter than the band and the window keeps the band.
        // Capped at the pane slot so a degenerate short pane is never
        // covered outright.
        const height = if (self.collapse_anim == null) settled else blk: {
            const anim = banner_layout.bandHeight(self.paintedCardHeight(), self.px(MARGIN));
            const slot = self.ownerLift() + (rect.bottom - rect.top);
            break :blk @max(settled, @min(anim, slot));
        };
        const top = rect.top - self.ownerLift();
        const new_w = @max(rect.right - rect.left, 1);
        const new_h = @max(height, 1);

        // Cheap enough to ask every pass (one flag read), and it is what
        // decides whether this reposition owes a z-order heal (T1345).
        const was_shown = w32.IsWindowVisible_(self.hwnd) != 0;
        chrome_fanout.noteMove(.banner);

        // A RESIZE is presented: the frame is rendered offscreen at the new
        // size and handed to the compositor together WITH that size, in one
        // `UpdateLayeredWindow` (T2400). Resizing first and painting second -
        // even synchronously, as `place` does - leaves a window between the
        // two in which DWM can compose the grown surface with its new pixels
        // still unwritten: one black strip-wide frame on ~1 drag tick in 12.
        const resized = chrome_reposition.decide(
            chrome_reposition.currentSize(self.hwnd),
            .{ .w = new_w, .h = new_h },
        ).resized;

        if (resized or !was_shown) {
            // The new size's corner region goes in FIRST, without a redraw, so
            // the synchronous paint `place` does on a resize covers every pixel
            // the strip gains (T2400). `applyCardCorner` below is then a no-op.
            self.applyCardCornerSized(new_w, new_h, false);
        } else {
            // A shown strip MOVING at its size - a cut banner gliding with its
            // card - holds the overlap of its old and new cut across the move
            // (T2857): either cut alone shows, for the moment between region
            // and move, columns past the window's edge at one of the two
            // places. `applyCardCorner` below applies the new cut once moved.
            const want = self.clip_span orelse banner_layout.Span{ .left = 0, .right = new_w };
            self.applyCardRegion(new_w, new_h, banner_layout.interimSpan(self.appliedSpan(new_w), want), false);
        }
        if (resized and self.present(.{ .x = rect.left, .y = top }, .{ .cx = new_w, .cy = new_h }, null)) {
            _ = w32.SetWindowPos(self.hwnd, null, 0, 0, 0, 0, w32.SWP_NOMOVE | w32.SWP_NOSIZE |
                w32.SWP_NOZORDER | w32.SWP_NOACTIVATE | w32.SWP_SHOWWINDOW);
        } else {
            // Is this a RESIZE or just a move? (T456) A resize restyles every
            // pixel of the card; a move restyles none of them — so a resize
            // drops the stale blit (SWP_NOCOPYBITS) and repaints NOW rather
            // than on the next pumped WM_PAINT, and a move keeps both. That
            // decision, and the reason for it, now lives in
            // `chrome_reposition` so the viewer's chrome shares it instead of
            // relearning it one bar at a time (T1392). A presented window
            // keeps its last frame across a move, so it takes this path too.
            _ = chrome_reposition.place(
                self.hwnd,
                rect.left,
                top,
                new_w,
                new_h,
                w32.SWP_SHOWWINDOW,
            );
        }
        // Every reposition re-checks the z-order instead of leaving it to
        // whatever last touched it (T142) — except inside a live layout pass,
        // where an already-shown popup cannot have moved in the z-order and
        // the walk is the fan-out's biggest per-pane cost (T1345).
        w32.healOverlayZOrderAfterMove(self.hwnd, self.owner, was_shown);
        // A new size needs the corner region re-cut (T1851); the same size
        // leaves it alone - but for a moved strip's new cut (T2857), which
        // goes in only now that it is in its new place. Its columns were all
        // painted already (the region only masks), so no redraw.
        if (resized or !was_shown) self.applyCardCorner() else self.applyCardCornerSized(new_w, new_h, false);
        // On glass a MOVE restyles every pixel too: the strip now sits over
        // another part of the gradient (T1884). The kept blit is the old
        // slice, so repaint.
        if (self.glassAt()) |at| {
            if (self.card_glass != null and !std.meta.eql(at, self.card_glass_at))
                self.invalidate();
        }
    }

    /// How far above its owner's window the band starts (T2566): the whole
    /// inset where the layout moved the window down by it, 0 where the window
    /// spans the band and carves it off its own top (the composition path).
    fn ownerLift(self: *const BannerOverlay) i32 {
        if (self.surface) |s| if (s.gridBand() > 0) return 0;
        return @max(self.inset, 0);
    }

    /// Take the banner onto the pane's composition tree, or back to the
    /// popup (T2559). The visual path needs both a published tree and a
    /// window that spans the band (T2566): the tree's root sits at the grid
    /// top, and the band above it must be the pane's own pixels.
    fn syncPath(self: *BannerOverlay) bool {
        const tree = if (self.slot) |s| self.layer.sync(s) else false;
        const band = if (self.surface) |s| s.gridBand() else 0;
        // A card opening out of (or folding into) its strip hides its pane
        // for the glide, and the tree's visual with it: the popup rides the
        // card instead (T2749, T2674, banner_layout.wantsVisual).
        const carried_hidden = w32.IsWindowVisible_(self.owner) == 0 and self.faceCarried();
        const want = !T2559_NEUTERED and banner_layout.wantsVisual(tree, band, carried_hidden);
        if (want != self.on_visual) {
            // A copy is on the path being left - a popup that would cover a
            // card drawn inside the pane, or a visual under a card that is a
            // popup again - so the live terminal takes over (T2617).
            self.endGlide(if (want) "visual" else "popup");
            self.dropPieces("path");
            if (want) {
                _ = w32.ShowWindow(self.hwnd, w32.SW_HIDE);
            } else {
                // A retracted tree already took the visual with it.
                self.layer.setVisible(false);
                // The popup sat hidden while the tree drew the card, so what
                // it last painted may predate the text (T2749): repaint it.
                _ = w32.InvalidateRect(self.hwnd, null, 1);
            }
            self.on_visual = want;
            self.visual_dirty = true;
            self.visual_press = .none;
            self.clearHover();
            log.info("banner path visual={}", .{want});
            // An unfocused pane's wash covers a card in the tree from the
            // tree, and a popup card only as a popup (T2618).
            if (self.surface) |s| s.bannerPathChanged();
        }
        return want;
    }

    /// The visual path's `updatePosition` (T2559): the same size the popup
    /// would take, at the top of the pane's tree. Re-rendered only when
    /// something changed; a pane move is nothing to it.
    fn placeVisual(self: *BannerOverlay, scale: f32) void {
        var rect: w32.RECT = undefined;
        if (w32.GetClientRect(self.owner, &rect) == 0) return;
        const slot = rect.bottom - rect.top;
        const strip = self.insetHeight(scale, rect.right - rect.left);
        const settled = self.settledHeight(strip);
        self.logStrip(strip, settled);
        // A running collapse overhangs the grid, as the popup does.
        const height = if (self.collapse_anim == null) settled else @max(
            settled,
            @min(banner_layout.bandHeight(self.paintedCardHeight(), self.px(MARGIN)), slot),
        );
        const w: u32 = @intCast(@max(rect.right - rect.left, 1));
        const h: u32 = @intCast(@max(height, 1));
        const band: i32 = @intCast(if (self.surface) |s| s.gridBand() else 0);
        // The tree's root sits at the grid top; the card is the band above.
        _ = self.layer.setOffset(0, -band);
        // A toggle on the compositor (T2798): the pieces ARE the card until
        // it lands. Anything they cannot stand for - a new width, a new
        // tree, a changed frame - puts the stepped card back, rendered
        // before the pieces come off so no frame shows neither.
        var stale_pieces: ?[]const u8 = null;
        if (self.pieces.active) {
            if (self.pieces.current(&self.layer, w) and !self.visual_dirty) return;
            stale_pieces = if (self.visual_dirty) "dirty" else "stale";
            self.visual_dirty = true;
        }
        defer if (stale_pieces) |r| {
            self.pieces.drop();
            self.piecesDropped(r);
        };
        const fresh = !self.layer.hasPixels() or !self.layer.attached or
            w != self.layer.width or h != self.layer.height;
        if (!fresh and !self.visual_dirty) {
            // On glass a move is a new slice of the desk (T1884).
            self.present_at = self.ownerOnDesk();
            const at = self.glassAt();
            self.present_at = null;
            if (at) |a| if (self.card_glass != null and !std.meta.eql(a, self.card_glass_at)) self.renderVisual(w, h);
            return;
        }
        self.renderVisual(w, h);
    }

    /// Render the frame into a DIB and hand it to the layer (T2559). The
    /// frame is opaque (T131); GDI leaves the alpha byte clear, so it is set.
    fn renderVisual(self: *BannerOverlay, w: u32, h: u32) void {
        const screen = w32.GetDC(null) orelse return;
        defer _ = w32.ReleaseDC(null, screen);
        const dib = Dib32.create(screen, @intCast(w), @intCast(h)) orelse return;
        defer dib.destroy();
        self.present_size = .{ .left = 0, .top = 0, .right = @intCast(w), .bottom = @intCast(h) };
        self.present_at = self.ownerOnDesk();
        self.paintFrame(dib.dc);
        self.present_size = null;
        self.present_at = null;
        _ = w32.GdiFlush();
        for (dib.pixels) |*p| p.* |= 0xFF000000;
        chrome_fanout.noteBlit();
        if (!self.layer.setPixels(dib.pixels, w, h)) {
            log.warn("banner visual upload failed", .{});
            return;
        }
        self.visual_dirty = false;
        // Debug-build oracle for banner-resize-repaint.ps1 section D (T2028):
        // every re-render names the width it was cut to, so a sampled divider
        // drag can check the card took its pane's new width in the same pass.
        log.debug("banner visual render w={d} h={d}", .{ w, h });
        if (!self.layer.attached) {
            self.layer.setVisible(true);
            // Debug-build oracle for comp-present.ps1's T2559 section.
            log.info("banner shown as visual w={d} h={d}", .{ w, h });
        }
    }

    /// The pane window's top-left on its glass desk's parent, in that
    /// parent's client pixels: where a visual card reads its glass slice.
    fn ownerOnDesk(self: *const BannerOverlay) ?[2]i32 {
        const g = self.glass orelse return null;
        var wr: w32.RECT = undefined;
        if (w32.GetWindowRect(self.owner, &wr) == 0) return null;
        var pt: w32.POINT = .{ .x = wr.left, .y = wr.top };
        if (w32.ScreenToClient(g.parent, &pt) == 0) return null;
        return .{ pt.x, pt.y };
    }

    /// The next frame differs from the one on screen: repaint the popup,
    /// or on the visual path re-render the layer once the current pass is
    /// done (T2559).
    fn invalidate(self: *BannerOverlay) void {
        if (!self.on_visual) {
            _ = w32.InvalidateRect(self.hwnd, null, 1);
            return;
        }
        self.visual_dirty = true;
        if (!self.visual_posted)
            self.visual_posted = w32.PostMessageW(self.hwnd, WM_APP_BANNER_VISUAL, 0, 0) != 0;
    }

    /// Bring the pixels - and the link hit rects a paint rebuilds - up to
    /// date now, rather than on the next pumped paint.
    fn flush(self: *BannerOverlay) void {
        if (!self.on_visual) {
            _ = w32.UpdateWindow(self.hwnd);
            return;
        }
        if (self.visual_dirty) self.updatePosition(self.scale);
    }

    /// The pane's composition tree was published or retracted (T2559):
    /// take the card onto it, or back to the popup.
    pub fn onTreeChanged(self: *BannerOverlay) void {
        self.updatePosition(self.scale);
    }

    /// The window the banner's mouse input arrives on, and whose client
    /// coordinates its hit rects are in: the popup's, or the pane's on the
    /// visual path, whose top is the band's top.
    fn inputHwnd(self: *const BannerOverlay) w32.HWND {
        return if (self.on_visual) self.owner else self.hwnd;
    }

    fn clientWidth(self: *const BannerOverlay) i32 {
        if (self.on_visual) return @intCast(self.layer.width);
        var client: w32.RECT = undefined;
        if (w32.GetClientRect(self.hwnd, &client) == 0) return 0;
        return client.right;
    }

    pub const MouseEvent = enum { left_down, left_up, right_down, right_up, move, leave };

    /// Whether a pane client point is on the card's visual (T2559).
    pub fn hitVisual(self: *const BannerOverlay, x: i32, y: i32) bool {
        if (!self.on_visual or !self.layer.attached) return false;
        return x >= 0 and y >= 0 and x < @as(i32, @intCast(self.layer.width)) and
            y < @as(i32, @intCast(self.layer.height));
    }

    /// Mouse input on the pane window, offered to the banner first on the
    /// visual path (T2559). `x`/`y` are pane client coordinates, which are
    /// the card's. True: it was the banner's and the terminal must not see
    /// it - what the popup's own window gave it before.
    pub fn routeMouse(self: *BannerOverlay, ev: MouseEvent, x: i32, y: i32, wparam: usize) bool {
        if (!self.on_visual) return false;
        const on = self.hitVisual(x, y);
        switch (ev) {
            .move => {
                if (on) {
                    self.onMouseMove(x, y);
                    return true;
                }
                self.clearHover();
                return self.visual_press != .none;
            },
            .leave => {
                self.onMouseLeave();
                return false;
            },
            .left_down, .right_down => {
                if (!on) return false;
                self.visual_press = if (ev == .left_down) .left else .right;
                return true;
            },
            .left_up => {
                if (self.visual_press != .left) return false;
                self.visual_press = .none;
                if (on) self.onLeftUp(x, y, wparam);
                return true;
            },
            .right_up => {
                if (self.visual_press != .right) return false;
                self.visual_press = .none;
                if (on) _ = self.onRightUp(x, y);
                return true;
            },
        }
    }

    /// The cursor over a point of the card: the hand on a link.
    pub fn cursorAt(self: *const BannerOverlay, x: i32, y: i32) ?w32.HCURSOR {
        return if (self.linkAt(x, y) != null)
            w32.LoadCursorW(null, w32.IDC_HAND)
        else
            w32.LoadCursorW(null, w32.IDC_ARROW);
    }

    // T204: the chevron is an icon button, so it hot-tracks like one.
    fn onMouseMove(self: *BannerOverlay, x: i32, y: i32) void {
        if (!self.mouse_tracked) {
            var tme = w32.TRACKMOUSEEVENT{
                .cbSize = @sizeOf(w32.TRACKMOUSEEVENT),
                .dwFlags = w32.TME_LEAVE,
                .hwndTrack = self.inputHwnd(),
                .dwHoverTime = 0,
            };
            if (w32.TrackMouseEvent(&tme) != 0) self.mouse_tracked = true;
        }
        var dirty = self.updateChevronHover(x, y);
        // Not short-circuited: BOTH hovers must be updated on every move,
        // or moving straight from the chevron onto a link leaves the
        // first one latched lit.
        if (self.updateLinkHover(x, y)) dirty = true;
        if (dirty) self.invalidate();
    }

    fn onMouseLeave(self: *BannerOverlay) void {
        self.mouse_tracked = false;
        self.clearHover();
    }

    fn clearHover(self: *BannerOverlay) void {
        if (self.hover_link != null) {
            self.hover_link = null;
            log.debug("banner link hover={}", .{false});
            self.invalidate();
        }
        if (self.hover_chevron) {
            self.hover_chevron = false;
            // Logged here as well as in `updateChevronHover` (T209): the
            // un-hover reaches the state through EITHER path, and on the
            // background test desktop it is almost always this one. A
            // clear that happens without being reported reads, from the
            // outside, exactly like a hover that latched forever.
            log.debug("banner chevron hover={}", .{false});
            self.invalidate();
        }
    }

    /// Right-click a link → the action menu (T165). False anywhere else:
    /// the banner has no menu of its own.
    fn onRightUp(self: *BannerOverlay, x: i32, y: i32) bool {
        self.syncLinksToCwd();
        const url = self.linkAt(x, y) orelse return false;
        self.openLinkMenu(url, x, y);
        return true;
    }

    fn onLeftUp(self: *BannerOverlay, x: i32, y: i32, wparam: usize) void {
        self.syncLinksToCwd();
        // Debug-build oracle for comp-present.ps1's T2559 section: which
        // window the click arrived on.
        log.debug("banner click x={} y={} visual={}", .{ x, y, self.on_visual });
        if (self.linkAt(x, y)) |url| {
            // MK_CONTROL / MK_SHIFT ride in wparam, which is the state at
            // the time of the click — GetKeyState would answer for now
            // instead, and a modifier released between the button-up and
            // this handler would silently downgrade the action.
            const ctrl = (wparam & w32.MK_CONTROL) != 0;
            const shift = (wparam & w32.MK_SHIFT) != 0;
            self.performLinkAction(
                banner_link.clickAction(banner_link.kindOf(url), ctrl, shift),
                url,
            );
        } else if (self.collapsible) {
            // Mac parity: a tap anywhere on a multi-line banner
            // toggles collapse.
            self.toggleCollapsed();
        } else {
            // A click on a single-line strip focuses the pane under
            // it, like a click on the pane itself (T48: never
            // SetFocus in a WndProc).
            App.deferSetFocus(self.owner);
        }
    }

    /// Render, now, the frame the coming `updatePosition` will present at
    /// `pane_w` wide (T2400), for a layout pass that is about to move its
    /// panes: it calls this while building its batch, before any window has
    /// moved. The size is the one `updatePosition` derives - its width, and
    /// the settled band height from the `inset` the pass just reserved - and
    /// a frame of any other size is simply not used. `left`/`top` are the
    /// pane's new top-left in the window's client pixels, which is where a
    /// glass strip reads its slice of the desk. Skipped while the card
    /// animates, where the frame depends on more than its size, and when the
    /// size is not changing, where nothing is presented.
    pub fn prepareResize(self: *BannerOverlay, scale: f32, left: i32, top: i32, pane_w: i32) void {
        if (self.alpha_set or T2400_NEUTERED or T1344_NEUTERED) return;
        if (self.collapse_anim != null) return;
        // A card drawn in the pane's tree presents nothing (T2559); the
        // hidden popup's size would ask for a frame on every pass.
        if (self.on_visual) return;
        const strip = self.insetHeight(scale, pane_w);
        const w = @max(pane_w, 1);
        const h = @max(self.settledHeight(strip), 1);
        const now = chrome_reposition.currentSize(self.hwnd);
        if (!chrome_reposition.decide(now, .{ .w = w, .h = h }).resized) return;
        self.dropPrepared();
        const screen = w32.GetDC(null) orelse return;
        defer _ = w32.ReleaseDC(null, screen);
        const dc = w32.CreateCompatibleDC(screen) orelse return;
        const bmp = w32.CreateCompatibleBitmap(screen, w, h) orelse {
            _ = w32.DeleteDC(dc);
            return;
        };
        const old = w32.SelectObject(dc, bmp);
        self.present_size = .{ .left = 0, .top = 0, .right = w, .bottom = h };
        self.present_at = .{ left, top - self.ownerLift() };
        self.paintFrame(dc);
        const key = self.prepKey(self.glassAt());
        self.present_size = null;
        self.present_at = null;
        self.prepared = .{ .dc = dc, .bmp = bmp, .old = old, .w = w, .h = h, .key = key };
    }

    fn prepKey(self: *const BannerOverlay, glass_at: ?[2]i32) PrepKey {
        return .{
            .glass = self.glass,
            .glass_at = glass_at,
            .nested = self.nested,
            .card_corner = self.card_corner,
            .collapsed = self.collapsed,
            .scale = self.scale,
            .bg = self.bg_rgb,
            .pane_bg = self.pane_bg_rgb,
            .fg = self.fg_rgb,
        };
    }

    /// The prepared frame's DC when it was drawn at `w` x `h` under the
    /// state the overlay is in now, the window landing at screen `pos`.
    fn preparedFor(self: *const BannerOverlay, w: i32, h: i32, pos: ?w32.POINT) ?w32.HDC {
        const p = self.prepared orelse return null;
        if (p.w != w or p.h != h) return null;
        const at: ?[2]i32 = blk: {
            const g = self.glass orelse break :blk null;
            const screen = pos orelse break :blk self.glassAt();
            var pt = screen;
            if (w32.ScreenToClient(g.parent, &pt) == 0) return null;
            break :blk .{ pt.x - g.left, pt.y - g.top };
        };
        if (!std.meta.eql(p.key, self.prepKey(at))) return null;
        return p.dc;
    }

    fn dropPrepared(self: *BannerOverlay) void {
        const p = self.prepared orelse return;
        self.prepared = null;
        _ = w32.SelectObject(p.dc, p.old);
        _ = w32.DeleteObject(p.bmp);
        _ = w32.DeleteDC(p.dc);
    }

    /// The strip's natural height at `scale` in a `pane_w`-wide pane slot,
    /// for the window layout to reserve above the owner pane (T101). Syncs
    /// the overlay's scale and pane width first, so a DPI change measures
    /// with the right fonts and a resize re-measures at the width the
    /// content will actually be painted into (T123 — a table that rewraps
    /// narrower gets a taller band, and one that unwraps gets a shorter
    /// one, instead of the band and the paint disagreeing).
    pub fn insetHeight(self: *BannerOverlay, scale: f32, pane_w: i32) i32 {
        if (scale != self.scale) {
            self.scale = scale;
            self.clearFonts();
            self.content_h = -1;
            self.invalidate();
        }
        const w = @max(pane_w, 0);
        if (w != self.pane_w) {
            self.pane_w = w;
            self.content_h = -1;
            self.invalidate();
        }
        return self.stripHeight();
    }

    /// The band the layout reserves above the terminal in a `slot_w` x
    /// `slot_h` pane slot (T2707): the strip's height rounded up to whole grid
    /// rows (`banner_layout.reserveInset`), so text on the pane's last row
    /// holds still as the banner comes, goes, collapses or expands. The one
    /// rule `Surface.bannerLayoutInset` reserves and `beginGlide` predicts.
    pub fn reservedInset(self: *BannerOverlay, scale: f32, slot_w: i32, slot_h: i32) i32 {
        return banner_layout.reserveInset(self.insetHeight(scale, slot_w), slot_h, self.cellHeight());
    }

    /// The height the strip window takes in a band the layout reserved
    /// (T2707): the whole band - the rows rounding added are pane background
    /// under the card - bottom-clipped in a degenerate short pane. `inset` 0
    /// (no layout pass yet) is the strip's own height.
    fn settledHeight(self: *BannerOverlay, strip: i32) i32 {
        if (self.inset <= 0) return strip;
        return @min(self.inset, banner_layout.rowAligned(strip, self.cellHeight()));
    }

    /// pane-banner.ps1's oracle (T2707): the strip's own height (card plus
    /// margins) beside the band it fills, which is that rounded up to whole
    /// grid rows - so a harness measuring the CARD never reads the band's
    /// rounding as content. Logged on change only.
    fn logStrip(self: *BannerOverlay, strip: i32, band: i32) void {
        if (self.strip_logged[0] == strip and self.strip_logged[1] == band) return;
        self.strip_logged = .{ strip, band };
        log.debug("banner strip hwnd={d} natural={d} band={d}", .{ @intFromPtr(self.hwnd), strip, band });
    }

    /// The pane's grid row height in px, or 0 before the terminal has one.
    fn cellHeight(self: *const BannerOverlay) i32 {
        if (T2707_NEUTERED) return 0;
        const s = self.surface orelse return 0;
        if (!s.core_surface_ready) return 0;
        return @intCast(s.core_surface.size.cell.height);
    }

    pub fn hide(self: *BannerOverlay) void {
        self.endGlide("hidden");
        _ = w32.ShowWindow(self.hwnd, w32.SW_HIDE);
        // Off the tree too; the next placement puts it back (T2559).
        if (self.on_visual) self.layer.setVisible(false);
    }

    /// Round the strip's top corners with a `diameter` corner, or square
    /// them with 0 (T1851). In the elevated pane style a banner with no
    /// header above it IS the top of the pane's rounded card, and an opaque
    /// rectangle there would lay square corners over the card's curve. The
    /// window paints the card under it in the strip's own colour (the pane
    /// background), so the region's staircase falls on matching pixels - the
    /// same arrangement the pane child's region relies on.
    pub fn setCardCorner(self: *BannerOverlay, diameter: i32) void {
        if (diameter == self.card_corner) return;
        self.card_corner = diameter;
        self.applyCardCorner();
    }

    /// Nest the card in an elevated pane (T1900), or (false) give it the
    /// shared card radius back. Idempotent; a change repaints.
    pub fn setNested(self: *BannerOverlay, nested: bool) void {
        if (nested == self.nested) return;
        self.nested = nested;
        self.invalidate();
    }

    /// The card's corner radius, unscaled px: concentric with an elevated
    /// pane's corner when nested in one (T1900), else the shared radius.
    fn cardRadius(self: *const BannerOverlay) f32 {
        return if (self.nested) card.nestedRadius(pane_elevation.CORNER_RADIUS_DIP) else card.RADIUS;
    }

    /// Put the strip on the window's glass (T1884), or (null) back on the
    /// pane's solid background. Idempotent; a change repaints.
    pub fn setGlassDesk(self: *BannerOverlay, desk: ?GlassDesk) void {
        if (std.meta.eql(self.glass, desk)) return;
        self.glass = desk;
        if (desk == null) self.glass_strip = null;
        self.invalidate();
    }

    /// The strip's top-left on the desk, or null without glass (or a window
    /// that cannot be measured).
    fn glassAt(self: *const BannerOverlay) ?[2]i32 {
        const g = self.glass orelse return null;
        if (self.present_at) |at| return .{ at[0] - g.left, at[1] - g.top };
        var wr: w32.RECT = undefined;
        if (w32.GetWindowRect(self.hwnd, &wr) == 0) return null;
        var pt: w32.POINT = .{ .x = wr.left, .y = wr.top };
        if (w32.ScreenToClient(g.parent, &pt) == 0) return null;
        return .{ pt.x - g.left, pt.y - g.top };
    }

    /// The colour the card's marks blend against: the card over glass when
    /// it was last built there, else the solid card fill.
    fn stripRgb(self: *const BannerOverlay) color_math.Rgb {
        return self.glass_strip orelse self.bg_rgb;
    }

    /// The strip's columns on show, for an owner `w` wide (T2661): cut by the
    /// window where the pane runs past its edge, and by the pane's card
    /// mid-slide. Null when none of it is, or the owner is hidden.
    fn shownSpan(self: *const BannerOverlay, rect: w32.RECT) ?banner_layout.Span {
        const w = rect.right - rect.left;
        // A card opening out of its strip keeps its pane window hidden for
        // the whole glide while the strip face draws it (T2458); the banner
        // comes out with the card, over it, rather than popping in when the
        // glide lands (T2661). A card folding into its strip under its
        // carried frame (T2457) hides its window the same way, and its banner
        // rides the card in rather than vanishing at the first frame (T2674).
        if (w32.IsWindowVisible_(self.owner) == 0 and !self.faceCarried()) return null;
        // Clipped where the pane is drawn (`ownerRect`), not at its window.
        const view: ?banner_layout.ViewPart = switch (pane_clip.rectClip(self.owner, rect)) {
            .whole => null,
            .none => return null,
            .part => |p| .{ .left = p.left, .top = p.top, .right = p.right },
        };
        const cut: ?banner_layout.Span = blk: {
            const s = self.surface orelse break :blk null;
            const pv = s.pane_view orelse break :blk null;
            const shown = pv.card_region_shown orelse break :blk null;
            break :blk .{ .left = shown.left, .right = shown.right };
        };
        return banner_layout.stripSpan(w, view, cut);
    }

    fn faceCarried(self: *const BannerOverlay) bool {
        const s = self.surface orelse return false;
        const pv = s.pane_view orelse return false;
        return pv.faceCarried();
    }

    fn applyCardCorner(self: *BannerOverlay) void {
        var wr: w32.RECT = undefined;
        if (w32.GetWindowRect(self.hwnd, &wr) == 0) return;
        self.applyCardCornerSized(wr.right - wr.left, wr.bottom - wr.top, true);
    }

    /// Cut the corner region for a window of `w` x `h` (T1851). `redraw`
    /// false is for a region set AHEAD of the resize it belongs to (T2400):
    /// the resize's own synchronous paint then lands inside the new region.
    /// Set after that paint instead, the paint was clipped to the OLD region,
    /// so every pixel a widening strip gained stayed unpainted - black on
    /// screen - until a pumped WM_PAINT, several frames of a divider drag
    /// later: the black band beside the banner the user reported.
    fn applyCardCornerSized(self: *BannerOverlay, w: i32, h: i32, redraw: bool) void {
        self.applyCardRegion(w, h, self.clip_span orelse .{ .left = 0, .right = w }, redraw);
    }

    /// The columns the region applied last left on show, for a strip `w`
    /// wide: the whole strip when no cut was applied.
    fn appliedSpan(self: *const BannerOverlay, w: i32) banner_layout.Span {
        return self.region_span orelse .{ .left = 0, .right = w };
    }

    fn applyCardRegion(self: *BannerOverlay, w: i32, h: i32, span: banner_layout.Span, redraw: bool) void {
        const d = self.card_corner;
        self.region_span = if (span.isWhole(w)) null else span;
        const key = banner_layout.stripRegionKey(w, h, d, span);
        if (key == self.card_region_key) return;
        self.card_region_key = key;
        const r: w32.BOOL = if (redraw) 1 else 0;
        if (key == 0) {
            _ = w32.SetWindowRgn(self.hwnd, null, r);
            return;
        }
        // The rounded rect runs a whole corner past the strip's bottom, so
        // only its top corners fall inside the window. Square, it is the
        // plain rect.
        const rgn = (if (d > 0)
            w32.CreateRoundRectRgn(0, 0, w + 1, h + d + 1, d, d)
        else
            w32.CreateRectRgn(0, 0, w, h)) orelse return;
        // A cut strip keeps only the columns on show (T2661).
        if (!span.isWhole(w)) {
            if (w32.CreateRectRgn(span.left, 0, span.right, h)) |cut| {
                _ = w32.CombineRgn(rgn, rgn, cut, w32.RGN_AND);
                _ = w32.DeleteObject(cut);
            }
        }
        // The system owns the region from here; it is never deleted.
        if (w32.SetWindowRgn(self.hwnd, rgn, r) == 0) _ = w32.DeleteObject(rgn);
    }

    /// Total band height: the floating card (padding + content) plus the
    /// margin it leaves on the top AND bottom, so the terminal content
    /// below always starts a breath under the card (Mac parity — its
    /// bottom margin is part of the measured banner height too).
    fn stripHeight(self: *BannerOverlay) i32 {
        // Hidden under the pane header (T4274): no band at all.
        if (self.hidden) return 0;
        return banner_layout.bandHeight(
            self.cardHeight(),
            self.px(MARGIN),
        );
    }

    /// Height of the card itself: uniform inner padding around the content.
    /// The SETTLED height — what the window layout reserves, and what a
    /// running collapse/expand is heading for. `paintedCardHeight` is what
    /// gets drawn.
    fn cardHeight(self: *BannerOverlay) i32 {
        // Hidden (T4274): a hide animates the card down to nothing and a show
        // grows it from nothing, on the collapse's clock and curve.
        if (self.hidden) return 0;
        const content = if (self.collapsed)
            self.px(COLLAPSED_H)
        else
            self.ensureContentHeight();
        return self.px(PAD) * 2 + content;
    }

    /// The card height with a running collapse/expand applied (T149) — the
    /// settled height when nothing is animating, which is every paint but
    /// the ~11 frames after a toggle.
    fn paintedCardHeight(self: *BannerOverlay) i32 {
        if (self.force_card_h) |h| return h;
        const target = self.cardHeight();
        const a = self.collapse_anim orelse return target;
        const p = self.collapseProgress() orelse return target;
        return banner_layout.collapseHeight(a.from_h, target, p);
    }

    /// Linear 0→1 progress of the collapse animation, or null when none is
    /// running, it has run out, or the monotonic clock is unavailable — in
    /// every one of those the caller uses the settled height, which is the
    /// pre-T149 behavior.
    fn collapseProgress(self: *const BannerOverlay) ?f32 {
        const a = self.collapse_anim orelse return null;
        const now = std.time.Instant.now() catch return null;
        const ms = @as(f32, @floatFromInt(now.since(a.start))) / std.time.ns_per_ms;
        if (ms >= banner_layout.COLLAPSE_MS) return null;
        return ms / banner_layout.COLLAPSE_MS;
    }

    /// Width available to the content INSIDE the card: the pane slot less
    /// the card's margin and padding on both sides, and less the collapse
    /// chevron's reserved column when the banner has one (T377). 0 while
    /// the pane width is still unknown, which is the signal for the
    /// fixed-cap fallback.
    ///
    /// The measuring pass and the paint MUST agree here, so both go
    /// through `contentWidthFor` — a band reserved from one width and
    /// painted at another is exactly how a banner ends up over the
    /// terminal.
    fn contentWidth(self: *const BannerOverlay) i32 {
        if (self.pane_w <= 0) return 0;
        return self.contentWidthFor(self.pane_w);
    }

    fn contentWidthFor(self: *const BannerOverlay, client_w: i32) i32 {
        const margin = self.px(MARGIN);
        return banner_layout.contentWidth(
            client_w,
            margin + self.px(PAD),
            margin,
            if (self.collapsible and !T377_NEUTERED) icon_button.Metrics.init(self.scale).target else 0,
            self.px(banner_layout.CHEVRON_GAP),
        );
    }

    /// Expanded content height, measured via a window DC when stale. The
    /// measure runs at the SAME content width the paint will use, so the
    /// reserved band always matches what gets drawn into it (T123).
    fn ensureContentHeight(self: *BannerOverlay) i32 {
        if (self.content_h >= 0) return self.content_h;
        const hdc = w32.GetDC(self.hwnd) orelse {
            return self.px(LINE_H); // degrade: one-line strip
        };
        defer _ = w32.ReleaseDC(self.hwnd, hdc);
        self.content_h = self.renderContent(hdc, 0, 0, self.contentWidth(), false);
        return self.content_h;
    }

    fn px(self: *const BannerOverlay, v: f32) i32 {
        return @intFromFloat(@round(v * self.scale));
    }

    fn clearFonts(self: *BannerOverlay) void {
        for (&self.fonts) |*f| {
            if (f.*) |font| _ = w32.DeleteObject(font);
            f.* = null;
        }
    }

    /// Font for a style at a size class (0 = base text, 1–6 = heading
    /// levels). Headings render semibold (Mac parity), so class > 0
    /// forces bold.
    fn fontFor(self: *BannerOverlay, style: markdown.Style, size_class: usize) ?*anyopaque {
        const bold = style.bold or size_class > 0;
        const bits: usize = @as(usize, @intFromBool(bold)) |
            (@as(usize, @intFromBool(style.italic)) << 1) |
            (@as(usize, @intFromBool(style.underline)) << 2) |
            (@as(usize, @intFromBool(style.code)) << 3);
        const idx = size_class * 16 + bits;
        if (self.fonts[idx]) |f| return f;
        const face = if (style.code)
            std.unicode.utf8ToUtf16LeStringLiteral("Consolas")
        else
            std.unicode.utf8ToUtf16LeStringLiteral(type_ramp.face);
        const height = if (size_class == 0) FONT_H else heading_px[size_class - 1];
        self.fonts[idx] = w32.CreateFontW(
            -self.px(height),
            0,
            0,
            0,
            if (bold) 700 else 400,
            @intFromBool(style.italic),
            @intFromBool(style.underline),
            0,
            w32.DEFAULT_CHARSET,
            0,
            0,
            0,
            0,
            face,
        );
        return self.fonts[idx];
    }

    /// Blend `c` toward the strip background by `1 - t` (t = opacity of c
    /// over the strip), the GDI stand-in for Mac's alpha-composited marks.
    fn overStrip(self: *const BannerOverlay, c: color_math.Rgb, t: f32) u32 {
        const blend = struct {
            fn ch(a: u8, b: u8, tt: f32) u8 {
                const v = @as(f32, @floatFromInt(b)) * (1.0 - tt) +
                    @as(f32, @floatFromInt(a)) * tt;
                return @intFromFloat(@max(0.0, @min(255.0, @round(v))));
            }
        };
        const s = self.stripRgb();
        return w32.RGB(
            blend.ch(c.r, s.r, t),
            blend.ch(c.g, s.g, t),
            blend.ch(c.b, s.b, t),
        );
    }

    /// Secondary text/marker color (Mac `.secondary`): fg at ~55% over bg.
    fn secondary(self: *const BannerOverlay) u32 {
        return self.overStrip(self.fg_rgb, 0.55);
    }

    // -----------------------------------------------------------------
    // Measure + draw walker. One code path computes geometry for both the
    // measuring pass (draw=false → returns content height) and painting
    // (draw=true → also fills link rects), so height and pixels can't
    // drift apart.
    // -----------------------------------------------------------------

    /// The style a run is actually rendered with. A LINK drops the parser's
    /// `underline` flag (T165): its rule is drawn by hand below, dotted at
    /// rest and solid on hover, and GDI's own `lfUnderline` is only ever
    /// solid — leaving it on would make every link look permanently hovered.
    /// A non-link `__underline__` keeps its solid font underline, exactly as
    /// Mac does. Applied in the MEASURE path too so the two passes select the
    /// identical font and can never disagree about a width.
    fn renderStyle(style: markdown.Style, link: ?[]const u8, force_bold: bool) markdown.Style {
        var s = style;
        if (force_bold) s.bold = true;
        if (link != null) s.underline = false;
        return s;
    }

    fn measureSeg(
        self: *BannerOverlay,
        hdc: w32.HDC,
        text: []const u8,
        style: markdown.Style,
        link: ?[]const u8,
        size_class: usize,
        force_bold: bool,
    ) w32.SIZE {
        const s = renderStyle(style, link, force_bold);
        var wbuf: [1024]u16 = undefined;
        const wlen = std.unicode.utf8ToUtf16Le(&wbuf, text) catch return .{ .cx = 0, .cy = 0 };
        if (wlen == 0) return .{ .cx = 0, .cy = 0 };
        const font = self.fontFor(s, size_class);
        const prev = w32.SelectObject(hdc, font);
        defer _ = w32.SelectObject(hdc, prev);
        var size: w32.SIZE = .{ .cx = 0, .cy = 0 };
        _ = w32.GetTextExtentPoint32W(hdc, &wbuf, @intCast(wlen), &size);
        return size;
    }

    fn drawSegText(
        self: *BannerOverlay,
        hdc: w32.HDC,
        x: i32,
        y: i32,
        line_h: i32,
        text: []const u8,
        style: markdown.Style,
        link: ?[]const u8,
        size_class: usize,
        force_bold: bool,
        draw: bool,
    ) i32 {
        const s = renderStyle(style, link, force_bold);
        var wbuf: [1024]u16 = undefined;
        const wlen = std.unicode.utf8ToUtf16Le(&wbuf, text) catch return 0;
        if (wlen == 0) return 0;
        const font = self.fontFor(s, size_class);
        const prev = w32.SelectObject(hdc, font);
        defer _ = w32.SelectObject(hdc, prev);
        var size: w32.SIZE = .{ .cx = 0, .cy = 0 };
        _ = w32.GetTextExtentPoint32W(hdc, &wbuf, @intCast(wlen), &size);
        if (draw) {
            const ty = y + @divTrunc(line_h - size.cy, 2);
            _ = w32.SetTextColor(hdc, if (link != null) self.link_fg else self.fg);
            _ = w32.TextOutW(hdc, x, ty, &wbuf, @intCast(wlen));
            if (link) |url| {
                self.links.append(self.alloc, .{
                    .rect = .{ .left = x, .top = y, .right = x + size.cx, .bottom = y + line_h },
                    .url = url,
                }) catch {};
                self.drawLinkUnderline(
                    hdc,
                    x,
                    ty,
                    size.cx,
                    size.cy,
                    self.hover_link == url.ptr,
                );
            }
        }
        return size.cx;
    }

    /// The link hover affordance (T165): a dotted rule under the run at rest,
    /// a solid one while the pointer is over this link. Filled rects, not a
    /// `LineTo` pen — the design system's rule, and here it also buys exact
    /// dot boundaries, which a styled pen's phase does not guarantee.
    fn drawLinkUnderline(
        self: *BannerOverlay,
        hdc: w32.HDC,
        x: i32,
        text_y: i32,
        w: i32,
        text_h: i32,
        solid: bool,
    ) void {
        if (w <= 0) return;
        const u = banner_layout.linkUnderline(text_y, text_h, self.scale);
        const brush = brush_cache.solidBrush(self.link_fg) orelse return;
        if (solid) {
            var r: w32.RECT = .{
                .left = x,
                .top = u.y,
                .right = x + w,
                .bottom = u.y + u.thickness,
            };
            _ = w32.FillRect(hdc, &r, brush);
            return;
        }
        // Dot phase is keyed to the CLIENT x, not to this run's left edge.
        // One link is drawn as many runs — the wrap tokenizer splits it per
        // word, and nested styling splits it again — so a per-run phase would
        // put two dots hard against each other at every word boundary and
        // read as a dirty line. An absolute phase makes every fragment part
        // of one continuous rule.
        const end = x + w;
        var dx: i32 = x - @mod(x, u.period);
        while (dx < end) : (dx += u.period) {
            const left = @max(x, dx);
            const right = @min(end, dx + u.dot);
            if (right <= left) continue;
            var r: w32.RECT = .{
                .left = left,
                .top = u.y,
                .right = right,
                .bottom = u.y + u.thickness,
            };
            _ = w32.FillRect(hdc, &r, brush);
        }
    }

    /// Draw a native task-list checkbox centered on the line; returns its
    /// advance width.
    fn drawCheckbox(self: *BannerOverlay, hdc: w32.HDC, x: i32, y: i32, line_h: i32, checked: bool, draw: bool) i32 {
        const side = self.px(CHECK_SIDE);
        if (!draw) return side;
        const top = y + @divTrunc(line_h - side, 2);
        const radius = self.px(3.0);

        const strip = self.stripRgb();
        const fill_ref = if (checked) self.overStrip(GREEN, 0.16) else w32.RGB(strip.r, strip.g, strip.b);
        const border_ref = if (checked)
            self.overStrip(GREEN, 0.55)
        else
            self.overStrip(self.fg_rgb, 0.55);

        const fill = brush_cache.solidBrush(fill_ref);
        const pen = brush_cache.pen(0, 1, border_ref); // PS_SOLID
        if (fill != null and pen != null) {
            const prev_brush = w32.SelectObject(hdc, @ptrCast(fill.?));
            const prev_pen = w32.SelectObject(hdc, pen.?);
            _ = w32.RoundRect(hdc, x, top, x + side, top + side, radius, radius);
            _ = w32.SelectObject(hdc, prev_pen);
            _ = w32.SelectObject(hdc, prev_brush);
        }

        if (checked) {
            const check_pen = brush_cache.pen(0, @max(1, self.px(1.6)), w32.RGB(GREEN.r, GREEN.g, GREEN.b));
            if (check_pen) |p| {
                const prev_pen = w32.SelectObject(hdc, p);
                const fx: f32 = @floatFromInt(x);
                const fy: f32 = @floatFromInt(top);
                const fs: f32 = @floatFromInt(side);
                _ = w32.MoveToEx(hdc, @intFromFloat(fx + fs * 0.26), @intFromFloat(fy + fs * 0.54), null);
                _ = w32.LineTo(hdc, @intFromFloat(fx + fs * 0.44), @intFromFloat(fy + fs * 0.72));
                _ = w32.LineTo(hdc, @intFromFloat(fx + fs * 0.76), @intFromFloat(fy + fs * 0.30));
                _ = w32.SelectObject(hdc, prev_pen);
            }
        }
        return side;
    }

    /// Lay out one single-display-line run of inline content at (x, y);
    /// returns the total advance width.
    fn drawInlineLine(
        self: *BannerOverlay,
        hdc: w32.HDC,
        x0: i32,
        y: i32,
        line_h: i32,
        segs: []const markdown.Inline,
        size_class: usize,
        force_bold: bool,
        draw: bool,
    ) i32 {
        var x = x0;
        for (segs) |inl| switch (inl) {
            .seg => |s| x += self.drawSegText(hdc, x, y, line_h, s.text, s.style, s.link, size_class, force_bold, draw),
            .checkbox => |checked| x += self.drawCheckbox(hdc, x, y, line_h, checked, draw),
        };
        return x - x0;
    }

    fn hasCheckbox(segs: []const markdown.Inline) bool {
        for (segs) |inl| if (inl == .checkbox) return true;
        return false;
    }

    /// A word/space token of a wrapping table cell.
    const Token = struct {
        text: []const u8 = "", // empty for a checkbox token
        style: markdown.Style = .{},
        link: ?[]const u8 = null,
        checkbox: ?bool = null,
        is_space: bool = false,
        width: f32 = 0,
    };

    /// Split inline content into word/space tokens with measured widths.
    /// `size_class` is the font size class the run renders at (0 base,
    /// 1–6 heading levels) — a heading has to be tokenized in ITS font or
    /// the wrap breaks at the wrong words (T377).
    fn tokenizeCell(
        self: *BannerOverlay,
        arena: std.mem.Allocator,
        hdc: w32.HDC,
        segs: []const markdown.Inline,
        size_class: usize,
        force_bold: bool,
    ) std.mem.Allocator.Error![]Token {
        var out: std.ArrayList(Token) = .empty;
        for (segs) |inl| switch (inl) {
            .checkbox => |checked| try out.append(arena, .{
                .checkbox = checked,
                .width = @floatFromInt(self.px(CHECK_SIDE)),
            }),
            .seg => |s| {
                var i: usize = 0;
                while (i < s.text.len) {
                    const is_space = s.text[i] == ' ';
                    var j = i;
                    while (j < s.text.len and (s.text[j] == ' ') == is_space) j += 1;
                    const word = s.text[i..j];
                    const size = self.measureSeg(hdc, word, s.style, s.link, size_class, force_bold);
                    try out.append(arena, .{
                        .text = word,
                        .style = s.style,
                        .link = s.link,
                        .is_space = is_space,
                        .width = @floatFromInt(size.cx),
                    });
                    i = j;
                }
            },
        };
        return out.items;
    }

    /// Natural (single-line) width of a run of inline content.
    fn cellNaturalWidth(
        self: *BannerOverlay,
        hdc: w32.HDC,
        segs: []const markdown.Inline,
        size_class: usize,
        force_bold: bool,
    ) i32 {
        var total: i32 = 0;
        for (segs) |inl| switch (inl) {
            .seg => |s| total += self.measureSeg(hdc, s.text, s.style, s.link, size_class, force_bold).cx,
            .checkbox => total += self.px(CHECK_SIDE),
        };
        return total;
    }

    /// Replace every non-space token wider than `max_w` with a run of
    /// sub-tokens that each fit, so a long unbroken string breaks
    /// mid-string instead of overflowing its column (T123 / docs/claude/cli.md:
    /// "even a long unbroken token breaks mid-string"). Returns `tokens`
    /// untouched — no allocation — when nothing is too wide, which is the
    /// overwhelmingly common case.
    fn breakWideTokens(
        self: *BannerOverlay,
        arena: std.mem.Allocator,
        hdc: w32.HDC,
        tokens: []const Token,
        max_w: i32,
        size_class: usize,
    ) std.mem.Allocator.Error![]const Token {
        if (max_w <= 0) return tokens;
        const limit: f32 = @floatFromInt(max_w);
        const too_wide = struct {
            fn f(t: Token, lim: f32) bool {
                return t.checkbox == null and !t.is_space and t.width > lim;
            }
        }.f;
        var any = false;
        for (tokens) |t| {
            if (too_wide(t, limit)) {
                any = true;
                break;
            }
        }
        if (!any) return tokens;

        var out: std.ArrayList(Token) = .empty;
        for (tokens) |t| {
            if (!too_wide(t, limit)) {
                try out.append(arena, t);
                continue;
            }
            var rest = t.text;
            while (rest.len > 0) {
                const fit = self.prefixFitting(
                    hdc,
                    rest,
                    renderStyle(t.style, t.link, false),
                    max_w,
                    size_class,
                );
                // Always consume at least one codepoint: a column too
                // narrow for even a single glyph must still terminate.
                const take = if (fit > 0)
                    fit
                else
                    (std.unicode.utf8ByteSequenceLength(rest[0]) catch 1);
                const chunk = rest[0..@min(take, rest.len)];
                try out.append(arena, .{
                    .text = chunk,
                    .style = t.style,
                    .link = t.link,
                    .width = @floatFromInt(self.measureSeg(hdc, chunk, t.style, t.link, size_class, false).cx),
                });
                rest = rest[chunk.len..];
            }
        }
        return out.items;
    }

    /// Byte length of the longest prefix of `text` that renders within
    /// `max_w` px in `style`. 0 when nothing fits (or on failure).
    fn prefixFitting(
        self: *BannerOverlay,
        hdc: w32.HDC,
        text: []const u8,
        style: markdown.Style,
        max_w: i32,
        size_class: usize,
    ) usize {
        var wbuf: [1024]u16 = undefined;
        const wlen = std.unicode.utf8ToUtf16Le(&wbuf, text) catch return 0;
        if (wlen == 0) return 0;
        const font = self.fontFor(style, size_class);
        const prev = w32.SelectObject(hdc, font);
        defer _ = w32.SelectObject(hdc, prev);
        var fit: i32 = 0;
        var size: w32.SIZE = .{ .cx = 0, .cy = 0 };
        if (w32.GetTextExtentExPointW(hdc, &wbuf, @intCast(wlen), max_w, &fit, null, &size) == 0) return 0;
        if (fit <= 0) return 0;
        var units: usize = @min(@as(usize, @intCast(fit)), wlen);
        // Never break inside a surrogate pair.
        if (units > 0 and units < wlen and wbuf[units - 1] >= 0xD800 and wbuf[units - 1] <= 0xDBFF) units -= 1;
        return banner_layout.utf16PrefixBytes(text, units);
    }

    /// One run of inline content laid out into display lines. Used by
    /// EVERY block that holds inline content — paragraphs, headings, list
    /// rows and table cells (T377) — so they cannot wrap by different
    /// rules.
    const InlineLayout = struct {
        tokens: []const Token = &.{},
        lines: []markdown.WrapLine = &.{},
        /// Single-line fast path when the run fits (or holds a checkbox).
        single: bool = true,
        /// The run went past MAX_CELL_LINES and its last visible line
        /// tail-truncates with an ellipsis.
        truncated: bool = false,

        /// Display lines this run occupies.
        fn lineCount(self: InlineLayout) i32 {
            return if (self.single) 1 else @intCast(self.lines.len);
        }
    };

    /// Which of T123's two cell rules apply to a run. Taken as DATA rather
    /// than read off the comptime flag inside `layoutInline`, for the reason
    /// `icon_button.glyphTarget` is: a unit test can then assert that the two
    /// worlds produce DIFFERENT output, and the neuter reaches TABLE CELLS
    /// only — a paragraph, a heading and a list row keep wrapping by T377's
    /// rules whatever T123 is set to, so a control cannot fail assertions
    /// outside its own claim (T283).
    const CellWrap = struct {
        /// Break a token wider than its column mid-string.
        break_wide: bool = true,
        /// Cap the run at `MAX_CELL_LINES` display lines, tail-truncating
        /// the last visible one.
        cap_lines: bool = true,

        /// The shipped rules, and what every non-table block always uses.
        const shipped: CellWrap = .{};

        /// The world the neuter restores: a cell still wraps (at the fixed
        /// fallback cap `columnWidths` hands it), and does neither of the
        /// two things T123 added.
        const pre_t123: CellWrap = .{ .break_wide = false, .cap_lines = false };

        /// What a TABLE cell gets.
        fn forCell() CellWrap {
            return if (T123_NEUTERED) pre_t123 else shipped;
        }
    };

    /// Wrap `segs` into at most `MAX_CELL_LINES` display lines within
    /// `max_w` px. Returns the single-line fast path when the run already
    /// fits, when the width is not known yet, or when the run holds an
    /// inline checkbox — a native checkbox box cannot reflow around
    /// wrapping text, so such a run stays on one line (a LIST checkbox is
    /// the item's marker, drawn in the gutter, and never lands here, so a
    /// task-list row wraps like any other).
    fn layoutInline(
        self: *BannerOverlay,
        arena: std.mem.Allocator,
        hdc: w32.HDC,
        segs: []const markdown.Inline,
        max_w: i32,
        size_class: usize,
        force_bold: bool,
        rules: CellWrap,
    ) InlineLayout {
        if (max_w <= 0) return .{};
        if (hasCheckbox(segs)) return .{};
        if (self.cellNaturalWidth(hdc, segs, size_class, force_bold) <= max_w) return .{};

        const raw = self.tokenizeCell(arena, hdc, segs, size_class, force_bold) catch return .{};
        const tokens: []const Token = if (rules.break_wide)
            self.breakWideTokens(arena, hdc, raw, max_w, size_class) catch return .{}
        else
            raw;
        const tw = arena.alloc(f32, tokens.len) catch return .{};
        const ts = arena.alloc(bool, tokens.len) catch return .{};
        for (tokens, 0..) |t, ti| {
            tw[ti] = t.width;
            ts[ti] = t.is_space;
        }
        var lines = markdown.wrapTokens(arena, tw, ts, @floatFromInt(max_w)) catch return .{};
        // Capped at MAX_CELL_LINES display lines; past that the last
        // visible line tail-truncates, so one nasty run can't blow up the
        // banner height (Mac parity).
        const truncated = rules.cap_lines and lines.len > banner_layout.MAX_CELL_LINES;
        if (truncated) lines = lines[0..banner_layout.MAX_CELL_LINES];
        return .{
            .tokens = tokens,
            .lines = lines,
            .single = false,
            .truncated = truncated,
        };
    }

    /// Paint (or just measure) a laid-out run in a `slot_w`-wide slot at
    /// (`x0`, `y0`). Returns the height it occupies, which is what the
    /// caller must report upward — the band height, the pane inset and the
    /// display cap all derive from it, so a wrap that does not report its
    /// height paints over the terminal.
    fn drawWrapped(
        self: *BannerOverlay,
        arena: std.mem.Allocator,
        hdc: w32.HDC,
        lay: InlineLayout,
        segs: []const markdown.Inline,
        x0: i32,
        y0: i32,
        line_h: i32,
        slot_w: i32,
        alignment: ?markdown.ColumnAlignment,
        size_class: usize,
        force_bold: bool,
        draw: bool,
    ) i32 {
        if (lay.single) {
            const cw = self.cellNaturalWidth(hdc, segs, size_class, force_bold);
            _ = self.drawInlineLine(
                hdc,
                alignedX(x0, slot_w, cw, alignment),
                y0,
                line_h,
                segs,
                size_class,
                force_bold,
                draw,
            );
            return line_h;
        }

        for (lay.lines, 0..) |wl, li| {
            var run = lay.tokens[wl.start..wl.end];
            // Tail-truncate the last visible line of a capped run: drop
            // whatever no longer fits beside the ellipsis, then draw the
            // ellipsis itself.
            const ellipsis = lay.truncated and li + 1 == lay.lines.len;
            var ell_w: i32 = 0;
            if (ellipsis) {
                ell_w = self.measureSeg(hdc, ELLIPSIS, .{}, null, size_class, force_bold).cx;
                if (arena.alloc(f32, run.len)) |tw2| {
                    for (run, 0..) |t, ti| tw2[ti] = t.width;
                    const keep = banner_layout.fitWithEllipsis(
                        tw2,
                        @floatFromInt(ell_w),
                        @floatFromInt(slot_w),
                    );
                    run = run[0..keep];
                    while (run.len > 0 and run[run.len - 1].is_space) run = run[0 .. run.len - 1];
                } else |_| {}
            }
            var lw: f32 = @floatFromInt(ell_w);
            for (run) |t| lw += t.width;
            var tx = alignedX(x0, slot_w, @intFromFloat(@round(lw)), alignment);
            const ly = y0 + @as(i32, @intCast(li)) * line_h;
            for (run) |t| {
                if (t.checkbox) |checked| {
                    tx += self.drawCheckbox(hdc, tx, ly, line_h, checked, draw);
                } else {
                    tx += self.drawSegText(hdc, tx, ly, line_h, t.text, t.style, t.link, size_class, force_bold, draw);
                }
            }
            if (ellipsis) {
                _ = self.drawSegText(hdc, tx, ly, line_h, ELLIPSIS, .{}, null, size_class, force_bold, draw);
            }
        }
        return @as(i32, @intCast(lay.lines.len)) * line_h;
    }

    /// Height + draw of one table block in `avail_w` px of content width.
    /// Column widths come from the widest cell's natural width (+slack)
    /// with header cells measured bold — the Mac's exact scheme, so bold
    /// labels never force-wrap — divided against the PANE's width rather
    /// than a fixed cap (T123), so a wide pane is used and a narrow one
    /// rewraps instead of being blocked from shrinking.
    fn renderTable(
        self: *BannerOverlay,
        arena: std.mem.Allocator,
        hdc: w32.HDC,
        table: markdown.Table,
        x0: i32,
        y0: i32,
        avail_w: i32,
        draw: bool,
    ) i32 {
        const columns = table.header.len;
        if (columns == 0) return 0;

        const line_h = self.px(LINE_H);
        const row_gap = self.px(ROW_GAP);
        const col_gap = self.px(COL_GAP);
        const slack = self.px(2.0);
        const show_header = table.hasVisibleHeader();

        const natural = arena.alloc(f32, columns) catch return 0;
        @memset(natural, 0);
        if (show_header) {
            for (table.header, 0..) |cell, col| {
                natural[col] = @max(natural[col], @as(f32, @floatFromInt(self.cellNaturalWidth(hdc, cell, 0, true))));
            }
        }
        for (table.rows) |row| {
            for (row, 0..) |cell, col| {
                if (col >= columns) break;
                natural[col] = @max(natural[col], @as(f32, @floatFromInt(self.cellNaturalWidth(hdc, cell, 0, false))));
            }
        }
        for (natural) |*n| n.* += @floatFromInt(slack);

        const shares = arena.alloc(f32, columns) catch return 0;
        banner_layout.columnWidths(
            natural,
            shares,
            if (T123_NEUTERED) 0 else @floatFromInt(@max(avail_w, 0)),
            @floatFromInt(col_gap),
        );
        const widths = arena.alloc(i32, columns) catch return 0;
        for (shares, 0..) |s, col| widths[col] = @max(1, @as(i32, @intFromFloat(@floor(s))));

        // Wrap layout per body cell (checkbox cells stay single-line).
        const layouts = arena.alloc(InlineLayout, table.rows.len * columns) catch return 0;
        @memset(layouts, .{});
        for (table.rows, 0..) |row, r| {
            for (row, 0..) |cell, col| {
                if (col >= columns) break;
                layouts[r * columns + col] = self.layoutInline(arena, hdc, cell, widths[col], 0, false, CellWrap.forCell());
            }
        }

        var y = y0;

        if (show_header) {
            for (table.header, 0..) |cell, col| {
                var cx = x0;
                for (widths[0..col]) |wd| cx += wd + col_gap;
                const cw = self.inlineLineWidth(hdc, cell, true);
                _ = self.drawInlineLine(hdc, alignedX(cx, widths[col], cw, table.alignments[col]), y, line_h, cell, 0, true, draw);
            }
            y += line_h + row_gap;
            // Divider spanning the table's content width.
            if (draw) {
                var tw: i32 = 0;
                for (widths, 0..) |wd, col| {
                    tw += wd;
                    if (col + 1 < columns) tw += col_gap;
                }
                self.drawHLine(hdc, x0, x0 + tw, y);
            }
            y += 1 + row_gap;
        }

        for (table.rows, 0..) |row, r| {
            var row_h: i32 = line_h;
            for (0..columns) |col| {
                row_h = @max(row_h, layouts[r * columns + col].lineCount() * line_h);
            }
            var cx = x0;
            for (0..columns) |col| {
                const cell: []const markdown.Inline = if (col < row.len) row[col] else &.{};
                _ = self.drawWrapped(
                    arena,
                    hdc,
                    layouts[r * columns + col],
                    cell,
                    cx,
                    y,
                    line_h,
                    widths[col],
                    table.alignments[col],
                    0,
                    false,
                    draw,
                );
                cx += widths[col] + col_gap;
            }
            y += row_h;
            if (r + 1 < table.rows.len) y += row_gap;
        }

        return y - y0;
    }

    fn inlineLineWidth(self: *BannerOverlay, hdc: w32.HDC, segs: []const markdown.Inline, force_bold: bool) i32 {
        return self.cellNaturalWidth(hdc, segs, 0, force_bold);
    }

    fn alignedX(x0: i32, col_w: i32, content_w: i32, alignment: ?markdown.ColumnAlignment) i32 {
        const a = alignment orelse .leading;
        return switch (a) {
            .leading => x0,
            .center => x0 + @max(0, @divTrunc(col_w - content_w, 2)),
            .trailing => x0 + @max(0, col_w - content_w),
        };
    }

    fn drawHLine(self: *BannerOverlay, hdc: w32.HDC, x1: i32, x2: i32, y: i32) void {
        const pen = brush_cache.pen(0, 1, self.divider); // PS_SOLID
        if (pen) |p| {
            const prev = w32.SelectObject(hdc, p);
            _ = w32.MoveToEx(hdc, x1, y, null);
            _ = w32.LineTo(hdc, x2, y);
            _ = w32.SelectObject(hdc, prev);
        }
    }

    /// Height + draw of one list block: markers share a gutter sized to
    /// the widest marker so all item content left-aligns. An item whose
    /// content is wider than what is left of `avail_w` wraps, and its
    /// continuation lines start at the SAME gutter-relative x as its first
    /// line — never back under the marker (T377).
    fn renderList(
        self: *BannerOverlay,
        arena: std.mem.Allocator,
        hdc: w32.HDC,
        items: []const markdown.ListItem,
        x0: i32,
        y0: i32,
        avail_w: i32,
        draw: bool,
    ) i32 {
        const line_h = self.px(LINE_H);
        const row_gap = self.px(ROW_GAP);
        const dot = self.px(5.0);
        const check = self.px(CHECK_SIDE);

        var gutter: i32 = 0;
        for (items) |item| {
            const wd: i32 = switch (item.marker) {
                .checkbox => check,
                .bullet => dot,
                .ordered => |n| blk: {
                    var buf: [12]u8 = undefined;
                    const s = std.fmt.bufPrint(&buf, "{d}.", .{n}) catch break :blk 0;
                    break :blk self.measureSeg(hdc, s, .{}, null, 0, false).cx;
                },
            };
            gutter = @max(gutter, wd);
        }

        // Content column: everything right of the shared marker gutter.
        const content_x = x0 + gutter + self.px(GUTTER_GAP);
        const content_w = @max(avail_w - (content_x - x0), 0);

        var y = y0;
        for (items, 0..) |item, idx| {
            if (draw) {
                switch (item.marker) {
                    .checkbox => |checked| {
                        const mx = x0 + @divTrunc(gutter - check, 2);
                        _ = self.drawCheckbox(hdc, mx, y, line_h, checked, true);
                    },
                    .bullet => {
                        // A drawn dot sizes predictably vs the "•" glyph
                        // (Mac parity). RoundRect with full corner radius
                        // is a filled circle.
                        const mx = x0 + @divTrunc(gutter - dot, 2);
                        const my = y + @divTrunc(line_h - dot, 2);
                        const brush = brush_cache.solidBrush(self.secondary());
                        const pen = brush_cache.pen(0, 1, self.secondary());
                        if (brush != null and pen != null) {
                            const pb = w32.SelectObject(hdc, @ptrCast(brush.?));
                            const pp = w32.SelectObject(hdc, pen.?);
                            _ = w32.RoundRect(hdc, mx, my, mx + dot, my + dot, dot, dot);
                            _ = w32.SelectObject(hdc, pp);
                            _ = w32.SelectObject(hdc, pb);
                        }
                    },
                    .ordered => |n| {
                        var buf: [12]u8 = undefined;
                        if (std.fmt.bufPrint(&buf, "{d}.", .{n})) |s| {
                            const mw = self.measureSeg(hdc, s, .{}, null, 0, false).cx;
                            const mx = x0 + @divTrunc(gutter - mw, 2);
                            const prev_color = w32.SetTextColor(hdc, self.secondary());
                            var wbuf: [24]u16 = undefined;
                            const wlen = std.unicode.utf8ToUtf16Le(&wbuf, s) catch 0;
                            if (wlen > 0) {
                                const font = self.fontFor(.{}, 0);
                                const prev_font = w32.SelectObject(hdc, font);
                                var size: w32.SIZE = .{ .cx = 0, .cy = 0 };
                                _ = w32.GetTextExtentPoint32W(hdc, &wbuf, @intCast(wlen), &size);
                                _ = w32.TextOutW(hdc, mx, y + @divTrunc(line_h - size.cy, 2), &wbuf, @intCast(wlen));
                                _ = w32.SelectObject(hdc, prev_font);
                            }
                            _ = w32.SetTextColor(hdc, prev_color);
                        } else |_| {}
                    },
                }
            }
            const lay = self.layoutInline(arena, hdc, item.content, wrapWidth(content_w), 0, false, CellWrap.shipped);
            y += self.drawWrapped(
                arena,
                hdc,
                lay,
                item.content,
                content_x,
                y,
                line_h,
                content_w,
                .leading,
                0,
                false,
                draw,
            );
            if (idx + 1 < items.len) y += row_gap;
        }
        return y - y0;
    }

    /// Walk all blocks: measure (draw=false) or paint (draw=true).
    /// Returns total content height. (`x0`, `y0`) is the content origin in
    /// client coords (the card's inner top-left) and `content_w` is the
    /// width available to it (bounds the rule width).
    fn renderContent(
        self: *BannerOverlay,
        hdc: w32.HDC,
        x0: i32,
        y0: i32,
        content_w: i32,
        draw: bool,
    ) i32 {
        const line_h = self.px(LINE_H);
        const block_gap = self.px(BLOCK_GAP);
        _ = w32.SetBkMode(hdc, w32.TRANSPARENT);

        // One scratch arena for the whole walk: every block's wrap pass
        // allocates its tokens and line ranges here and they only have to
        // outlive this call.
        var scratch = std.heap.ArenaAllocator.init(self.alloc);
        defer scratch.deinit();
        const arena = scratch.allocator();

        var y: i32 = y0;
        for (self.blocks, 0..) |block, bi| {
            if (bi > 0) y += block_gap;
            const h: i32 = switch (block) {
                .text => |segs| blk: {
                    const lay = self.layoutInline(arena, hdc, segs, wrapWidth(content_w), 0, false, CellWrap.shipped);
                    break :blk self.drawWrapped(arena, hdc, lay, segs, x0, y, line_h, content_w, .leading, 0, false, draw);
                },
                .heading => |h| blk: {
                    const hpx = heading_px[@min(h.level - 1, 5)];
                    const hl = self.px(hpx * 4.0 / 3.0);
                    const sc = @min(h.level, 6);
                    const lay = self.layoutInline(arena, hdc, h.content, wrapWidth(content_w), sc, false, CellWrap.shipped);
                    break :blk self.drawWrapped(arena, hdc, lay, h.content, x0, y, hl, content_w, .leading, sc, false, draw);
                },
                .rule => blk: {
                    if (draw) self.drawHLine(hdc, x0, x0 + content_w, y);
                    break :blk 1;
                },
                .list => |items| self.renderList(arena, hdc, items, x0, y, content_w, draw),
                .table => |t| self.renderTable(arena, hdc, t, x0, y, content_w, draw),
            };
            y += h;
        }
        return y - y0;
    }

    /// Chevron toggle hit rect (the card's top-right corner), in client
    /// coords — inside the card, not the band (T131).
    /// The chevron button's box — ONE definition, used by both the paint and
    /// the hit test. Keeping these in two places is precisely how a button
    /// ends up looking right and being unclickable (T204 deliverable 5).
    fn chevronBox(self: *BannerOverlay, client_w: i32) icon_button.Rect {
        // The shared chrome icon-button target (T204), not a local 24px
        // guess — this button has to be the same size and shape as the tab
        // strip's, because the user reads them as one set of controls.
        const side = icon_button.Metrics.init(self.scale).target;
        const margin = self.px(MARGIN);
        // Vertically centered on the card's first content line, which is
        // where the chevron has always sat.
        const cy = margin + self.px(PAD) + @divTrunc(self.px(LINE_H), 2);
        const top = cy - @divTrunc(side, 2);
        return .{
            .left = client_w - margin - side,
            .top = top,
            .right = client_w - margin,
            .bottom = top + side,
        };
    }

    /// Render one frame OFFSCREEN and put it on the target in a single blit
    /// (T1344). Everything below draws in stages — pane background over the
    /// whole client, the card backdrop over that, then the content, the fade
    /// and the chevron — and each stage is a state a compositor can show. At
    /// rest nobody sees it, but a collapse or an expand repaints the whole
    /// client ~11 times in 180 ms, which is when the user sees the card flash.
    ///
    /// Both entry points come through here — WM_PAINT and WM_PRINTCLIENT — so
    /// what a capture reads is byte for byte what the screen gets, which is
    /// the property `WM_PRINTCLIENT draws the card into the caller's DC`
    /// asserts and T835 depends on.
    fn paint(self: *BannerOverlay, hdc: w32.HDC) void {
        if (T1344_NEUTERED) {
            self.paintFrame(hdc);
            return;
        }
        var rect: w32.RECT = undefined;
        if (!self.clientRect(&rect)) return;
        const w = @max(rect.right - rect.left, 1);
        const h = @max(rect.bottom - rect.top, 1);

        // A buffer we cannot make is not a reason to skip the frame: fall
        // back to the direct paint, which is what every frame did before this.
        const mem_dc = w32.CreateCompatibleDC(hdc) orelse return self.paintFrame(hdc);
        defer _ = w32.DeleteDC(mem_dc);
        const bmp = w32.CreateCompatibleBitmap(hdc, w, h) orelse return self.paintFrame(hdc);
        defer _ = w32.DeleteObject(bmp);
        const old_bmp = w32.SelectObject(mem_dc, bmp);
        defer _ = w32.SelectObject(mem_dc, old_bmp);

        self.paintFrame(mem_dc);
        _ = w32.BitBlt(hdc, 0, 0, w, h, mem_dc, 0, 0, w32.SRCCOPY);
    }

    /// The client rect every paint stage lays out against: the size a
    /// `present` is rendering for, else the window's own.
    fn clientRect(self: *const BannerOverlay, out: *w32.RECT) bool {
        if (self.present_size) |r| {
            out.* = r;
            return true;
        }
        return w32.GetClientRect(self.hwnd, out) != 0;
    }

    /// Render one frame offscreen and hand it to the compositor with
    /// `UpdateLayeredWindow` - at `pos`/`size` when given, which moves and
    /// resizes the window in the SAME call (T2400). That is the property a
    /// resize needs: DWM never holds the new size without the pixels for it.
    /// The popup has no title bar or border, so its client size is its
    /// window size.
    ///
    /// False when the window is in SLWA mode or Windows refused the call;
    /// the caller then paints the old way. A refusal flips the window to
    /// SLWA mode for good, since a layered window that has had neither call
    /// is invisible.
    fn present(self: *BannerOverlay, pos: ?w32.POINT, size: ?w32.SIZE, also: ?w32.HDC) bool {
        if (self.alpha_set) return false;
        if (T2400_NEUTERED or T1344_NEUTERED) return self.presentRefused();
        // A frame rendered ahead is good for this present only (T2400).
        defer self.dropPrepared();
        const sz: w32.SIZE = size orelse blk: {
            var wr: w32.RECT = undefined;
            if (w32.GetWindowRect(self.hwnd, &wr) == 0) return self.presentRefused();
            break :blk .{ .cx = wr.right - wr.left, .cy = wr.bottom - wr.top };
        };
        const w = @max(sz.cx, 1);
        const h = @max(sz.cy, 1);
        const screen = w32.GetDC(null) orelse return self.presentRefused();
        defer _ = w32.ReleaseDC(null, screen);
        const ready = self.preparedFor(w, h, pos);
        const mem_dc = ready orelse w32.CreateCompatibleDC(screen) orelse return self.presentRefused();
        defer if (ready == null) {
            _ = w32.DeleteDC(mem_dc);
        };
        const bmp = if (ready != null) null else w32.CreateCompatibleBitmap(screen, w, h) orelse return self.presentRefused();
        defer if (bmp) |b| {
            _ = w32.DeleteObject(b);
        };
        const old_bmp = if (bmp) |b| w32.SelectObject(mem_dc, b) else null;
        defer if (bmp != null) {
            _ = w32.SelectObject(mem_dc, old_bmp);
        };

        if (ready == null) {
            self.present_size = .{ .left = 0, .top = 0, .right = w, .bottom = h };
            self.paintFrame(mem_dc);
            self.present_size = null;
        }

        const src: w32.POINT = .{ .x = 0, .y = 0 };
        const real: w32.SIZE = .{ .cx = w, .cy = h };
        // Constant alpha, no per-pixel alpha: the frame is opaque (T131),
        // exactly what LWA_ALPHA at STRIP_ALPHA showed.
        const blend: w32.BLENDFUNCTION = .{ .SourceConstantAlpha = STRIP_ALPHA, .AlphaFormat = 0 };
        if (w32.UpdateLayeredWindow(self.hwnd, screen, if (pos) |*p| p else null, &real, mem_dc, &src, 0, &blend, w32.ULW_ALPHA) == 0)
            return self.presentRefused();
        // Debug-build oracle for pane-banner.ps1's opacity assertion: a
        // presented window has no SLWA attributes to read cross-process, so
        // the blend it was handed is reported from here.
        log.debug("banner present w={} h={} alpha={} per_pixel={} moved={} prepared={}", .{
            w, h, blend.SourceConstantAlpha, blend.AlphaFormat, @intFromBool(pos != null), @intFromBool(ready != null),
        });
        // The screen ignores this copy; a `PrintWindow` capture, which
        // repaints through WM_PAINT into its own DC, reads it.
        if (also) |dc| _ = w32.BitBlt(dc, 0, 0, w, h, mem_dc, 0, 0, w32.SRCCOPY);
        return true;
    }

    fn presentRefused(self: *BannerOverlay) bool {
        log.debug("banner present refused; painting through SLWA", .{});
        _ = w32.SetLayeredWindowAttributes(self.hwnd, 0, STRIP_ALPHA, w32.LWA_ALPHA);
        self.alpha_set = true;
        self.invalidate();
        return false;
    }

    /// Draw the band into `hdc`: the glass card backdrop (pane background +
    /// shadow + card), then the blocks inside the card, then collapse fade +
    /// chevron. Rebuilds the link hit rects as a side effect. Every caller
    /// but the neutered control hands this a memory DC — see `paint`.
    fn paintFrame(self: *BannerOverlay, hdc: w32.HDC) void {
        var client: w32.RECT = undefined;
        if (!self.clientRect(&client)) return;

        // Debug-build oracle for pane-banner.ps1's T833 assertions, and the
        // record of what the pixels now show. `banner collapse h=` says which
        // frame the animation WANTED; this says which frame was drawn, and
        // the two only agreed in the collapse direction before T833.
        self.painted_h = self.paintedCardHeight();
        // `buffered=` is OBSERVED, not restated (T1344): `WindowFromDC`
        // answers null for a memory DC and the owning window for one handed
        // out by BeginPaint/GetDC, so a 0 here means this frame's stages
        // really are landing on the screen one at a time. That is the whole
        // claim, and it is the thing the negative control flips.
        self.last_frame_buffered = w32.WindowFromDC(hdc) == null;
        // A T2798 piece is not a frame on the screen: the oracles read only
        // the frames that are.
        if (self.force_card_h == null) log.debug("banner paint h={} cw={} pw={} buffered={}", .{
            self.painted_h,
            client.right,
            self.pane_w,
            @intFromBool(self.last_frame_buffered),
        });

        // The band the CARD occupies. While the card animates OPEN it is
        // shorter than the window, which is already sized to the taller
        // settled band (T149); settled, the window is the band rounded up to
        // whole grid rows (T2707), and the card keeps its own height above
        // the rest of that last row.
        var band = client;
        {
            const h = banner_layout.bandHeight(
                self.paintedCardHeight(),
                self.px(MARGIN),
            );
            if (h < band.bottom) {
                band.bottom = h;
                // Whatever the shrunken card no longer covers is band
                // background — the pane's own color, the same thing the
                // margins around the card show.
                self.fillBand(hdc, client);
            }
        }

        self.paintCardBackdrop(hdc, band);

        self.links.clearRetainingCapacity();

        // Content lives inside the card: one margin, then one padding —
        // and stops short of the chevron's reserved column (T377).
        const inner = self.px(MARGIN) + self.px(PAD);
        const content_w = self.contentWidthFor(client.right);

        // Clip everything the content walker draws to the card's own
        // rounded shape, so a collapsed banner's overflow (and any block
        // wider than the card) stops at the card edge instead of spilling
        // across the margin the terminal sees.
        const clip = self.cardClipRegion(band);
        defer if (clip) |rgn| {
            _ = w32.SelectClipRgn(hdc, null);
            _ = w32.DeleteObject(rgn);
        };
        if (clip) |rgn| _ = w32.SelectClipRgn(hdc, rgn);

        _ = self.renderContent(hdc, inner, inner, content_w, true);

        // The body cross-fades while the card travels (T677, Mac parity).
        // AFTER the content pass, deliberately: the fade is applied to the
        // pixels the walk just laid down, so the walk itself — and the link
        // hit rects it builds as a side effect — is the settled one.
        self.paintBodyFade(hdc, band);

        // Content overflows the card — collapsed, and every frame of a
        // collapse or expand on the way there — so its tail dissolves into
        // the card fill instead of being guillotined by the clip region
        // (Mac mask parity). ONE rule for all three states: the card is
        // shorter than the content wants.
        const wanted = self.px(PAD) * 2 + self.ensureContentHeight();
        const shown = (band.bottom - band.top) - self.px(MARGIN) * 2;
        if (shown < wanted and !self.force_no_tail) self.paintCollapseFade(hdc, band);

        if (self.collapsible) self.paintChevron(hdc, client);
    }

    /// The body opacity the NEXT paint would use (T677), 0–255 — the fade's
    /// analog of `paintedCardHeight`, and read by the collapse tick for the
    /// same reason it reads that: a toggle's last frame can land the card on
    /// its settled height while the body is still one step short of solid,
    /// and a tick watching only the height calls that frame clean and leaves
    /// the text permanently washed out.
    fn paintedBodyAlpha(self: *BannerOverlay) u8 {
        if (self.force_body_alpha) |a| return a;
        const anim = self.collapse_anim orelse return 255;
        const p = self.collapseProgress() orelse return 255;
        return banner_layout.collapseBodyAlpha(anim.from_h, self.cardHeight(), p);
    }

    /// Cross-fade the banner BODY — everything below the first line — while
    /// a collapse or expand runs (T677).
    ///
    /// Mac hides the body behind an `if !collapsed`, so SwiftUI dissolves it
    /// with the default opacity transition under the same easing that moves
    /// the card. win32 had the motion and the soft cut edge but not this: the
    /// body stayed at full strength until the shrinking card's edge reached
    /// it, so the text was uncovered rather than dissolved.
    ///
    /// It is done by blending the CARD BACKDROP back over the body at
    /// `255 - alpha` rather than by re-rendering the content into an
    /// offscreen surface at a constant alpha. The body was drawn at full
    /// strength over exactly those backdrop pixels one call ago, so laying
    /// them back over it at `1 - a` leaves the text at `a` — the same result,
    /// one blit, and — the reason it matters — no second content pass, so the
    /// link hit rects stay the ones the settled walk built.
    ///
    /// `AlphaFormat` is 0 here on purpose: `banner_card.render` composites
    /// the shadow, rim and sheen down into opaque RGB, so the surface's own
    /// alpha channel says nothing and only the constant alpha should count.
    fn paintBodyFade(self: *BannerOverlay, hdc: w32.HDC, band: w32.RECT) void {
        const alpha = self.paintedBodyAlpha();
        self.last_body_alpha = alpha;
        if (self.force_card_h == null) log.debug("banner body alpha={}", .{alpha});
        if (alpha >= 255) return;

        // Without the cached card surface there is nothing to fade back over
        // the text, so the frame keeps the pre-T677 clipped reveal. A missing
        // backdrop already means a flat fallback card; losing the dissolve
        // too is the right end of that trade.
        const mem = self.card_dc orelse return;

        const margin = self.px(MARGIN);
        // The first line survives the whole animation — it is what a
        // collapsed banner shows — so the fade starts under it.
        const top = band.top + margin + self.px(PAD) + self.px(COLLAPSED_H);
        const bottom = band.bottom - margin;
        const left = band.left + margin;
        const right = band.right - margin;
        const w = right - left;
        const h = bottom - top;
        if (w <= 0 or h <= 0) return;

        const blend = w32.BLENDFUNCTION{
            .SourceConstantAlpha = 255 - alpha,
            .AlphaFormat = 0,
        };
        _ = w32.AlphaBlend(
            hdc,
            left,
            top,
            w,
            h,
            mem,
            // The card surface is built for the band and blitted at its
            // origin, so its coordinates ARE the band's.
            left - band.left,
            top - band.top,
            w,
            h,
            blend,
        );
    }

    /// Fill `rect` with the pane's own background — the color the band
    /// around the card shows. Only needed while the card animates SHORTER
    /// than the window (T149): every settled paint has the card backdrop
    /// covering every pixel of the client already.
    fn fillBand(self: *BannerOverlay, hdc: w32.HDC, rect: w32.RECT) void {
        // On glass the band is the pane's sheet, not a colour (T1884).
        if (self.glassAt()) |at| if (self.fillGlass(hdc, rect, at)) return;
        const brush = w32.CreateSolidBrush(w32.RGB(
            self.pane_bg_rgb.r,
            self.pane_bg_rgb.g,
            self.pane_bg_rgb.b,
        )) orelse return;
        defer _ = w32.DeleteObject(@ptrCast(brush));
        var r = rect;
        _ = w32.FillRect(hdc, &r, brush);
    }

    /// Lay the glass sheet over `rect` (client coords) from the strip's
    /// slice of the desk at `at` (T1884). False when no buffer could be made,
    /// and the caller falls back to the flat fill.
    fn fillGlass(self: *BannerOverlay, hdc: w32.HDC, rect: w32.RECT, at: [2]i32) bool {
        const g = self.glass orelse return false;
        const w = rect.right - rect.left;
        const h = rect.bottom - rect.top;
        if (w <= 0 or h <= 0) return true;
        const dib = Dib32.create(hdc, w, h) orelse return false;
        defer dib.destroy();
        pane_elevation.glassSheetRegion(dib.pixels, @intCast(w), @intCast(h), at[0] + rect.left, at[1] + rect.top, g.full_w, g.full_h, g.palette, self.pane_bg_rgb, g.sheet);
        _ = w32.BitBlt(hdc, rect.left, rect.top, w, h, dib.dc, 0, 0, w32.SRCCOPY);
        return true;
    }

    /// The card's rounded shape as a GDI region (client coords), for
    /// clipping content to it. Null when the region cannot be created —
    /// callers then draw unclipped rather than not at all.
    fn cardClipRegion(self: *BannerOverlay, client: w32.RECT) ?*anyopaque {
        const margin = self.px(MARGIN);
        const r = self.px(self.cardRadius());
        const left = client.left + margin;
        const top = client.top + margin;
        const right = client.right - margin;
        const bottom = client.bottom - margin;
        if (right <= left or bottom <= top) return null;
        return w32.CreateRoundRectRgn(left, top, right + 1, bottom + 1, r * 2, r * 2);
    }

    /// Blit the cached glass-card backdrop, regenerating it when the band
    /// size, the pane background, or the DPI scale changed (T131). Falls
    /// back to a flat card-fill rect if the DIB cannot be created.
    fn paintCardBackdrop(self: *BannerOverlay, hdc: w32.HDC, client: w32.RECT) void {
        const w = @max(client.right - client.left, 1);
        const h = @max(client.bottom - client.top, 1);

        const glass_at = self.glassAt();
        const stale = self.card_dc == null or self.card_w != w or self.card_h != h or
            !std.meta.eql(self.card_bg, self.pane_bg_rgb) or self.card_scale != self.scale or
            self.card_nested != self.nested or
            !std.meta.eql(self.card_glass, if (glass_at != null) self.glass else null) or
            (glass_at != null and !std.meta.eql(glass_at.?, self.card_glass_at));
        if (stale) self.buildCardSurface(hdc, w, h, glass_at);

        if (self.card_dc) |mem| {
            _ = w32.BitBlt(hdc, 0, 0, w, h, mem, 0, 0, w32.SRCCOPY);
            return;
        }
        if (self.bg_brush) |brush| _ = w32.FillRect(hdc, &client, brush);
    }

    fn buildCardSurface(self: *BannerOverlay, hdc: w32.HDC, w: i32, h: i32, glass_at: ?[2]i32) void {
        // A top-down section `w` wide holds a `w` x `h` image in its first
        // `w * h` pixels, so one at least `h` rows tall is reused as is
        // (T1349): a toggle's ~11 frames each re-render, none re-allocate.
        const reuse = self.card_dc != null and self.card_bits != null and
            self.card_w == w and self.card_cap_h >= h;
        if (reuse) {
            // The section has been read by GDI since it was last written
            // (every blit of it); its memory is only ours again once that
            // batch is flushed.
            _ = w32.GdiFlush();
        } else if (!self.allocCardSurface(hdc, w, h)) return;
        const pixels = self.card_bits.?;
        const count: usize = @intCast(w * h);
        var metrics = card.Metrics.init(w, h, self.scale);
        metrics.radius = self.cardRadius() * self.scale;
        self.card_nested = self.nested;
        self.card_glass = null;
        self.glass_strip = null;
        if (glass_at) |at| {
            // Glass (T1884): the pane's sheet over this slice of the desk.
            // The card is a pane of glass of its own (T2255, Mac a81db68f9):
            // the sheet thinned under it, plus its rim and shadow.
            const g = self.glass.?;
            pane_elevation.glassSheetRegion(pixels[0..count], @intCast(w), @intCast(h), at[0], at[1], g.full_w, g.full_h, g.palette, self.pane_bg_rgb, g.sheet);
            // Without the scratch the card shows the pane's own sheet: the
            // right look, one shade thicker.
            const thin: []const u32 = if (self.thinSheet(count)) |t| blk: {
                pane_elevation.glassSheetRegion(t, @intCast(w), @intCast(h), at[0], at[1], g.full_w, g.full_h, g.palette, self.pane_bg_rgb, g.sheet.underBanner());
                break :blk t;
            } else pixels[0..count];
            card.renderGlassOn(pixels[0..count], thin, metrics, self.pane_bg_rgb);
            const mid = pixels[@as(usize, @intCast(@divTrunc(h, 2) * w + @divTrunc(w, 2)))];
            self.glass_strip = .{
                .r = @intCast((mid >> 16) & 0xFF),
                .g = @intCast((mid >> 8) & 0xFF),
                .b = @intCast(mid & 0xFF),
            };
            self.card_glass = g;
            self.card_glass_at = at;
        } else {
            card.render(pixels[0..count], metrics, self.pane_bg_rgb);
        }

        self.card_h = h;
        self.card_bg = self.pane_bg_rgb;
        self.card_scale = self.scale;
    }

    /// A fresh top-down DIB section `w` wide for the card, tall enough for
    /// `h` and for the whole client — the tallest band an animation can ask
    /// for — so the frames that follow reuse it (T1349). False when GDI
    /// would not make one; the caller then paints the flat fallback.
    fn allocCardSurface(self: *BannerOverlay, hdc: w32.HDC, w: i32, h: i32) bool {
        self.releaseCardSurface();

        var client: w32.RECT = .{ .left = 0, .top = 0, .right = 0, .bottom = 0 };
        _ = self.clientRect(&client);
        const cap_h = @max(h, client.bottom - client.top);

        var bmi = std.mem.zeroes(w32.BITMAPINFO);
        bmi.bmiHeader.biSize = @sizeOf(w32.BITMAPINFOHEADER);
        bmi.bmiHeader.biWidth = w;
        bmi.bmiHeader.biHeight = -cap_h; // top-down
        bmi.bmiHeader.biPlanes = 1;
        bmi.bmiHeader.biBitCount = 32;

        const mem_dc = w32.CreateCompatibleDC(hdc) orelse return false;
        var bits: ?*anyopaque = null;
        const bmp = w32.CreateDIBSection(mem_dc, &bmi, w32.DIB_RGB_COLORS, &bits, null, 0) orelse {
            _ = w32.DeleteDC(mem_dc);
            return false;
        };
        const raw = bits orelse {
            _ = w32.DeleteObject(bmp);
            _ = w32.DeleteDC(mem_dc);
            return false;
        };
        _ = w32.SelectObject(mem_dc, bmp);

        self.card_dc = mem_dc;
        self.card_bmp = bmp;
        self.card_bits = @as([*]u32, @ptrCast(@alignCast(raw)));
        self.card_w = w;
        self.card_cap_h = cap_h;
        self.card_allocs +%= 1;
        return true;
    }

    /// `count` pixels of scratch for the sheet thinned under a glass card
    /// (T2255), kept across frames like the card's own section so a toggle's
    /// re-renders do not allocate. Null when it cannot be had.
    fn thinSheet(self: *BannerOverlay, count: usize) ?[]u32 {
        if (self.card_thin.len < count) {
            const grown = self.alloc.realloc(self.card_thin, count) catch return null;
            self.card_thin = grown;
        }
        return self.card_thin[0..count];
    }

    fn releaseCardSurface(self: *BannerOverlay) void {
        if (self.card_dc) |dc| _ = w32.DeleteDC(dc);
        if (self.card_bmp) |b| _ = w32.DeleteObject(b);
        self.card_dc = null;
        self.card_bmp = null;
        self.card_bits = null;
        self.card_w = 0;
        self.card_h = 0;
        self.card_cap_h = 0;
        self.card_scale = 0;
    }

    /// Fade the tail of collapsed content into the card fill: an
    /// alpha-ramp DIB of the fill color blended over the lower portion of
    /// the CARD (Mac: linear mask opaque→clear from 55% to 100%). Spans the
    /// card, not the band — the margins around it are pane background.
    fn paintCollapseFade(self: *BannerOverlay, hdc: w32.HDC, client: w32.RECT) void {
        const margin = self.px(MARGIN);
        const card_top = client.top + margin;
        const card_bottom = client.bottom - margin;
        const card_h = card_bottom - card_top;
        if (card_h <= 0) return;
        const fade_top = card_top + @divTrunc(card_h * 45, 100);
        const fade_h = card_bottom - fade_top;
        if (fade_h <= 0) return;

        // On glass the card is not one colour (T1884): fade into the card's
        // own pixels, ramped row by row, instead of into a flat fill.
        if (self.card_glass != null) if (self.card_bits) |bits| {
            const w = client.right - client.left;
            if (w > 0 and w == self.card_w and fade_top >= 0 and card_bottom <= self.card_h) {
                const dib = Dib32.create(hdc, w, fade_h) orelse return;
                defer dib.destroy();
                const uw: usize = @intCast(w);
                for (0..@intCast(fade_h)) |row| {
                    const a: u32 = @min(255, (row * 255) / @as(usize, @intCast(fade_h)));
                    const src = bits[(@as(usize, @intCast(fade_top)) + row) * uw ..][0..uw];
                    for (dib.pixels[row * uw ..][0..uw], src) |*p, s| {
                        // Premultiplied BGRA of the card pixel at alpha a.
                        const r = (((s >> 16) & 0xFF) * a) / 255;
                        const g = (((s >> 8) & 0xFF) * a) / 255;
                        const b = ((s & 0xFF) * a) / 255;
                        p.* = (a << 24) | (r << 16) | (g << 8) | b;
                    }
                }
                _ = w32.AlphaBlend(hdc, client.left, fade_top, w, fade_h, dib.dc, 0, 0, w, fade_h, .{
                    .SourceConstantAlpha = 255,
                    .AlphaFormat = w32.AC_SRC_ALPHA,
                });
                return;
            }
        };

        var bmi = std.mem.zeroes(w32.BITMAPINFO);
        bmi.bmiHeader.biSize = @sizeOf(w32.BITMAPINFOHEADER);
        bmi.bmiHeader.biWidth = 1;
        bmi.bmiHeader.biHeight = -fade_h; // top-down
        bmi.bmiHeader.biPlanes = 1;
        bmi.bmiHeader.biBitCount = 32;

        const mem_dc = w32.CreateCompatibleDC(hdc) orelse return;
        defer _ = w32.DeleteDC(mem_dc);
        var bits: ?*anyopaque = null;
        const bmp = w32.CreateDIBSection(mem_dc, &bmi, w32.DIB_RGB_COLORS, &bits, null, 0) orelse return;
        defer _ = w32.DeleteObject(bmp);
        const pixels = @as([*]u32, @ptrCast(@alignCast(bits orelse return)))[0..@intCast(fade_h)];
        for (pixels, 0..) |*p, row| {
            const a: u32 = @min(255, (row * 255) / @as(usize, @intCast(fade_h)));
            // Premultiplied BGRA of the strip bg at alpha a.
            const r = (@as(u32, self.bg_rgb.r) * a) / 255;
            const g = (@as(u32, self.bg_rgb.g) * a) / 255;
            const b = (@as(u32, self.bg_rgb.b) * a) / 255;
            p.* = (a << 24) | (r << 16) | (g << 8) | b;
        }

        const old = w32.SelectObject(mem_dc, bmp);
        defer _ = w32.SelectObject(mem_dc, old);
        const blend = w32.BLENDFUNCTION{ .SourceConstantAlpha = 255 };
        _ = w32.AlphaBlend(
            hdc,
            client.left,
            fade_top,
            client.right - client.left,
            fade_h,
            mem_dc,
            0,
            0,
            1,
            fade_h,
            blend,
        );
    }

    /// The collapse/expand chevron in the top-right corner (Mac parity:
    /// chevron.up when expanded, chevron.down when collapsed).
    fn paintChevron(self: *BannerOverlay, hdc: w32.HDC, client: w32.RECT) void {
        const ib = icon_button.Metrics.init(self.scale);
        const box = self.chevronBox(client.right);

        // T204: the same lit fill every other icon button gets. The chevron
        // used to have none, so it was the one control in the chrome that
        // gave no feedback that it was a button at all.
        const state: icon_button.State = if (self.hover_chevron) .hover else .normal;
        const glyph: icon_button.Glyph = if (self.collapsed) .chevron_down else .chevron_up;
        if (icon_button.paintsFill(state) and icon_button.lightsFill(glyph)) {
            // Shade from the CARD's fill, not the pane background: the
            // chevron sits on the card, so that is the surface its hover has
            // to lift off.
            const base = self.glass_strip orelse card.fillColor(self.pane_bg_rgb);
            const d = icon_button.fillDelta(state, !color_math.isLight(self.pane_bg_rgb));
            const color = w32.RGB(
                icon_button.shadeChannel(base.r, d),
                icon_button.shadeChannel(base.g, d),
                icon_button.shadeChannel(base.b, d),
            );
            const f = icon_button.fillRegion(ib, box);
            if (w32.CreateRoundRectRgn(f.left, f.top, f.right, f.bottom, f.ellipse, f.ellipse)) |rgn| {
                defer _ = w32.DeleteObject(rgn);
                if (brush_cache.solidBrush(color)) |brush| {
                    _ = w32.FillRgn(hdc, rgn, @ptrCast(brush));
                }
            }
        }

        // `glyphTarget`, not `targetBox` — see the note at Window.paintIconButton
        // (T209): centering has to be something T204_NEUTERED can take away.
        icon_paint.glyph(hdc, ib, icon_button.glyphTarget(ib, box, glyph), glyph, self.secondary());
    }

    /// Hot-track the chevron. Returns true when the hover changed, so the
    /// caller can repaint only then — a banner that invalidates on every
    /// WM_MOUSEMOVE would repaint its whole composited card continuously.
    fn updateChevronHover(self: *BannerOverlay, x: i32, y: i32) bool {
        const hot = self.collapsible and self.chevronBox(self.clientWidth()).containsPoint(x, y);
        if (hot == self.hover_chevron) return false;
        self.hover_chevron = hot;
        // Debug-build oracle for pane-banner.ps1's T209 chevron section. Same
        // reason as the strip's (`tab hover ...` in Window.zig): the hover
        // cannot survive to a capture on the background test desktop, so the
        // TRIGGER is read from the log and the FILL is probed separately.
        log.debug("banner chevron hover={}", .{hot});
        return true;
    }

    fn toggleCollapsed(self: *BannerOverlay) void {
        if (!self.collapsible) return;
        // Start the animation from where the card IS, not from the settled
        // height of the state being left: a second click mid-flight has to
        // reverse out of the current frame, or the card jumps before it
        // moves.
        const from = self.paintedCardHeight();
        const old_inset = self.inset;
        self.collapsed = !self.collapsed;
        // Debug-build oracle for pane-banner.ps1's T149 section, logged HERE
        // rather than inside `startCollapseAnim`: the toggle happens whether
        // or not an animation follows it, so its line is what tells a release
        // build (no oracle at all — skip) apart from a build whose animation
        // stopped working (a toggle with no frames after it — fail). Same
        // deal as `banner chevron hover=`: 180ms of card heights cannot
        // survive to a screen capture on the background test desktop.
        log.debug("banner collapse from={} to={}", .{ from, self.cardHeight() });
        self.startCollapseAnim(from);
        // Before the layout resizes anything: put a copy of the terminal's
        // last frame up over it, and have the one resize flushed rather than
        // debounced (T2252). The copy glides with the card to where the
        // content will land, so the reflow below is never seen happening.
        self.beginGlide(from, old_inset);
        // The strip height changed: re-run the owning window's layout so
        // the terminal band under the strip grows/shrinks to match (T101).
        // The layout pass repositions this popup via updatePaneBanners.
        //
        // What it reserves is the SETTLED height, so the terminal reflows
        // in ONE step per toggle while the card animates over it (T149,
        // Mac 89465f320). An inset that tracked the animation would drag
        // the whole grid through eleven resizes per click — the flicker
        // Mac's hidden measurement copy exists to avoid.
        App.relayoutOwnerWindow(self.owner);
        // A toggle that resized nothing must not flush some later resize.
        if (self.surface) |s| s.flush_next_resize = false;
        self.invalidate();
        // The card's own motion goes to the compositor too (T2798), or back
        // to the stepped tick when it cannot.
        if (!(self.collapse_anim != null and self.declareCollapse())) self.dropPieces("stepped");
        glideDebugStall();
    }

    /// Show or hide the banner under the pane header (T4274, Mac
    /// `bannerTargetChanged` with a hidden banner's target height 0). The same
    /// shape as a collapse toggle: the terminal is resized EXACTLY ONCE, at the
    /// start, behind a frozen copy of its last frame that glides to where the
    /// content lands, while the card animates from where it is to its new
    /// height. `animate` false (a restore, a setting flip) just relays out.
    pub fn setHidden(self: *BannerOverlay, hidden: bool, animate: bool) void {
        if (self.hidden == hidden) return;
        if (!animate) {
            self.stopCollapseAnim();
            self.hidden = hidden;
            self.invalidate();
            return;
        }
        // From where the card IS, so a second click mid-flight reverses out
        // of the current frame instead of jumping.
        const from = if (self.hidden and self.collapse_anim == null) 0 else self.paintedCardHeight();
        const old_inset = self.inset;
        self.hidden = hidden;
        // pane-header-banner.ps1's oracle: one toggle, from -> to.
        log.debug("banner shown={} from={} to={}", .{ !hidden, from, self.cardHeight() });
        self.startCollapseAnim(from);
        self.beginGlide(from, old_inset);
        App.relayoutOwnerWindow(self.owner);
        if (self.surface) |s| s.flush_next_resize = false;
        self.invalidate();
        // Stepped on this thread: the compositor's pieces assume a card that
        // is still there when they land.
        self.dropPieces("stepped");
        glideDebugStall();
    }

    /// Freeze the terminal for a toggle whose card just started moving from
    /// `from_h` (T2252, Mac `bannerTargetChanged`). Called after `collapsed`
    /// flipped and before the layout pass, while the terminal is still at its
    /// old size: the frame is captured, the grid's own row shift for the new
    /// size is predicted, and the copy goes up over the pane. Leaves the
    /// pre-T2252 toggle (the terminal reflowing in view) when there is no
    /// animation to ride or no frame to show.
    fn beginGlide(self: *BannerOverlay, from_h: i32, old_inset: i32) void {
        self.endGlide("retoggled");
        if (T2252_NEUTERED) return;
        // A card drawn inside the pane (T2559) would be covered by a popup
        // copy, so there the copy is a visual at the back of the pane's
        // overlays instead (T2617). The negative control puts back the
        // T2559 stopgap: no copy, the terminal reflows in view.
        if (self.on_visual and T2617_NEUTERED) return;
        const s = self.surface orelse return;
        if (!s.core_surface_ready) return;
        s.flush_next_resize = true;
        if (self.collapse_anim == null) return;

        // Measured off the GRID (T2568): a window spanning the band (T2566)
        // carries it on its own top, and the grid below it is the same rect
        // the knob-off window has. `band` is 0 knob off.
        const band = s.gridBand();
        var client: w32.RECT = undefined;
        var screen: w32.RECT = undefined;
        if (w32.GetClientRect(self.owner, &client) == 0) return;
        if (w32.GetWindowRect(self.owner, &screen) == 0) return;
        screen.top = banner_layout.gridTop(screen.top, screen.bottom, band);
        client.top = banner_layout.gridTop(client.top, client.bottom, band);
        const w = client.right - client.left;
        const h = client.bottom - client.top;
        if (w <= 0 or h <= 0) return;

        // The inset the layout pass is about to reserve, by the same rule it
        // uses (`Surface.bannerLayoutInset`), so the predicted height is the
        // height the grid actually gets.
        const slot_h = @max(old_inset, 0) + h;
        const new_inset = self.reservedInset(self.scale, screen.right - screen.left, slot_h);
        const new_h = banner_glide.resizedHeight(h, @max(old_inset, 0), new_inset);
        const shift = s.core_surface.predictResizeShift(new_h);
        const delta = banner_glide.travel(@max(old_inset, 0), new_inset, shift);

        const buf = self.freeze.buffer(@intCast(w), @intCast(h)) orelse return;
        s.captureContent(@intCast(w), @intCast(h), buf, 50) catch |err| {
            log.debug("banner glide skip reason={}", .{err});
            return;
        };
        // On the card's clock, not the capture's: the copy and the card are
        // one motion, and the cap counts from the click.
        const now = self.collapse_anim.?.start;
        const bg =@as(u32, self.pane_bg_rgb.r) | (@as(u32, self.pane_bg_rgb.g) << 8) | (@as(u32, self.pane_bg_rgb.b) << 16);
        const dim = self.shownDim();
        if (self.on_visual) {
            // The frame's row in the pane window is the band above the grid.
            const slot = self.slot orelse return;
            if (!self.freeze.showVisual(slot, @intCast(w), @intCast(h), @intCast(band), delta, band, bg)) {
                log.debug("banner glide skip reason=visual-failed", .{});
                return;
            }
        } else if (!self.freeze.show(self.hinstance, self.owner, self.hwnd, dim, @intCast(w), @intCast(h), .{
            .left = screen.left,
            .top = screen.top - @max(old_inset, 0),
            .width = w,
            .height = slot_h,
            .img_top = @max(old_inset, 0),
            .edge = banner_layout.bandHeight(from_h, self.px(MARGIN)),
        }, bg)) return;
        self.glide = .{ .start = now, .delta = delta, .seq = s.present_seq.load(.acquire), .seq_at = now };
        // Debug-build oracle for pane-banner.ps1's T2252 section: where the
        // copy is going and why (the inset change plus the grid's shift).
        log.debug("banner glide begin delta={} shift={} inset={}->{} w={} h={}->{}", .{ delta, shift, old_inset, new_inset, w, h, new_h });
        // comp-present.ps1 J9's oracle (T2617): which copy stands in.
        log.debug("banner glide copy={s}", .{if (self.freeze.on_visual) "visual" else "popup"});
        // T2261 oracle: an unfocused pane's dim is stacked over the copy, as
        // Mac stacks it over its frozen terminal.
        log.debug("banner glide dim={s}", .{@tagName(self.freeze.dimOver(self.owner, dim))});
        if (self.freeze.on_visual and self.declareGlide(delta)) {
            // DWM moves the copy (T2763). What is left on this thread is the
            // release, which waits on the terminal, not on the display: a
            // plain timer, not the frame clock.
            self.glide.?.compositor = true;
            _ = w32.SetTimer(self.hwnd, GLIDE_TIMER_ID, banner_layout.COLLAPSE_TICK_MS, null);
        } else {
            _ = FrameClock.arm(self.hwnd, GLIDE_TIMER_ID, banner_layout.COLLAPSE_TICK_MS);
        }
    }

    /// Declare the visual copy's whole glide to the compositor (T2763), on
    /// the card's clock: the part of it the capture already used is skipped,
    /// so the copy is exactly as far along as the card. False: the caller
    /// steps it.
    fn declareGlide(self: *BannerOverlay, delta: i32) bool {
        // `GHOZTTY_DEBUG_BANNER_GLIDE_STEPPED=1` (debug builds): step the
        // visual copy on this thread instead - the oracle's A/B arm.
        if (comptime builtin.mode == .Debug) {
            if (std.process.hasNonEmptyEnvVarConstant("GHOZTTY_DEBUG_BANNER_GLIDE_STEPPED")) return false;
        }
        const g = self.glide orelse return false;
        const now = std.time.Instant.now() catch return false;
        const elapsed_s = @as(f64, @floatFromInt(now.since(g.start))) / std.time.ns_per_s;
        const dur_s: f64 = banner_layout.COLLAPSE_MS / 1000.0;
        if (!self.freeze.glideOnCompositor(delta, elapsed_s, dur_s)) {
            log.warn("banner glide could not go on the compositor; stepping it", .{});
            return false;
        }
        // comp-present.ps1's T2763 oracle: the glide was handed over whole.
        // from/to (T2799): the layer offsets DWM was told to travel between,
        // which the stepped arm's `banner glide end ... top=` must reach.
        log.info("banner glide on compositor delta={d} ms={d} skipped_ms={d} from={d} to={d}", .{
            delta,
            @as(u32, @intFromFloat(banner_layout.COLLAPSE_MS)),
            @as(u32, @intFromFloat(elapsed_s * 1000)),
            self.freeze.visualTopAt(0),
            self.freeze.visualTopAt(delta),
        });
        return true;
    }

    /// `GHOZTTY_DEBUG_BANNER_GLIDE_STALL_MS=<n>` (debug builds, T2763): block
    /// this thread for n ms the moment a glide starts - the oracle's stand-in
    /// for a busy UI thread. A compositor glide moves through it; a stepped
    /// one freezes.
    fn glideDebugStall() void {
        if (comptime builtin.mode != .Debug) return;
        const raw = std.process.getEnvVarOwned(std.heap.page_allocator, "GHOZTTY_DEBUG_BANNER_GLIDE_STALL_MS") catch return;
        defer std.heap.page_allocator.free(raw);
        const ms = std.fmt.parseInt(u32, std.mem.trim(u8, raw, " \t\r\n"), 10) catch return;
        if (ms == 0) return;
        log.info("banner glide debug stall ms={d}", .{ms});
        std.Thread.sleep(@as(u64, @min(ms, 5000)) * std.time.ns_per_ms);
    }

    /// The pane's unfocused dim, when it is on screen: the frozen copy goes
    /// under it (T2261).
    fn shownDim(self: *const BannerOverlay) ?w32.HWND {
        const s = self.surface orelse return null;
        const d = s.dim_overlay orelse return null;
        return d.shownPopup();
    }

    /// Take the copy down and hand the pane back to the live terminal.
    fn endGlide(self: *BannerOverlay, reason: []const u8) void {
        const g = self.glide orelse return;
        self.glide = null;
        FrameClock.disarm(self.hwnd, GLIDE_TIMER_ID);
        // Where the copy stood when it came down (T2799), read before `hide`
        // resets it: a stepped glide's last step, which a compositor glide's
        // declared `to` must equal.
        const end_off = self.freeze.offset;
        const end_top = self.freeze.visualTopAt(end_off);
        self.freeze.hide();
        const ms = if (std.time.Instant.now()) |now| now.since(g.start) / std.time.ns_per_ms else |_| 0;
        log.debug("banner glide end reason={s} ms={} frames={} offset={} top={}", .{ reason, ms, g.frames, end_off, end_top });
        // comp-present.ps1's T2763 oracle: who moved the copy.
        log.info("banner glide done compositor={} ui_steps={d}", .{ g.compositor, g.ui_steps });
    }

    /// One step of the glide (T2252): move the copy with the card, and once
    /// the card has stopped and the terminal has redrawn at its new size and
    /// gone quiet (or the cap has passed), take the copy down.
    fn onGlideTick(self: *BannerOverlay) void {
        if (self.glide == null) {
            FrameClock.disarm(self.hwnd, GLIDE_TIMER_ID);
            return;
        }
        const g = &self.glide.?;
        const s = self.surface orelse return self.endGlide("no-surface");
        const now = std.time.Instant.now() catch return self.endGlide("no-clock");
        const p = self.collapseProgress();
        const off = banner_glide.offset(g.delta, p orelse 1.0);
        if (!g.compositor and off != self.freeze.offset) g.ui_steps +%= 1;
        if (self.freeze.on_visual)
            self.freeze.updateVisual(off, s.gridBand())
        else
            self.freeze.update(self.owner, self.hwnd, self.shownDim(), off, banner_layout.bandHeight(self.paintedCardHeight(), self.px(MARGIN)));

        const seq = s.present_seq.load(.acquire);
        if (seq != g.seq) {
            g.frames +%= seq -% g.seq;
            g.seq = seq;
            g.seq_at = now;
        }
        // The renderer presents the grid, below any band the window spans.
        var client: w32.RECT = undefined;
        const landed = w32.GetClientRect(self.owner, &client) != 0 and
            s.presented_size.load(.acquire) == resize_paint.packSize(
                @intCast(@max(client.right - client.left, 0)),
                banner_layout.gridHeight(@intCast(@max(client.bottom - client.top, 0)), s.gridBand()),
            );
        const elapsed = now.since(g.start) / std.time.ns_per_ms;
        if (banner_glide.shouldRelease(.{
            .anim_done = p == null,
            .elapsed_ms = elapsed,
            .landed = landed,
            .quiet_ms = now.since(g.seq_at) / std.time.ns_per_ms,
        })) self.endGlide(if (elapsed >= banner_glide.SETTLE_CAP_MS) "cap" else "landed");
    }

    /// Begin a card resize from `from_h` to the settled `cardHeight()`.
    /// Silently does nothing (leaving the instant toggle) when the user has
    /// turned in-window animation off, when the clock is unavailable, or
    /// when there is no distance to cover.
    fn startCollapseAnim(self: *BannerOverlay, from_h: i32) void {
        self.stopCollapseAnim();
        if (T149_NEUTERED) return;
        if (from_h == self.cardHeight()) return;
        if (!App.clientAreaAnimationsEnabled()) return;
        const start = std.time.Instant.now() catch return;
        self.collapse_anim = .{ .from_h = from_h, .start = start };
        self.collapse_on_comp = false;
        self.collapse_ui_steps = 0;
        _ = FrameClock.arm(self.hwnd, COLLAPSE_TIMER_ID, banner_layout.COLLAPSE_TICK_MS);
    }

    fn stopCollapseAnim(self: *BannerOverlay) void {
        if (self.collapse_anim == null) return;
        self.collapse_anim = null;
        FrameClock.disarm(self.hwnd, COLLAPSE_TIMER_ID);
        // comp-present.ps1's T2798 oracle: who moved the card.
        log.info("banner collapse done compositor={} ui_steps={d} visual={}", .{ self.collapse_on_comp, self.collapse_ui_steps, self.on_visual });
    }

    /// Hand the running toggle's card to the compositor (T2798): render it
    /// once as `banner_card_layers` pieces, declare their motion, and put
    /// the band's own fill under them at the settled size. False: the card
    /// stays on the stepped tick.
    fn declareCollapse(self: *BannerOverlay) bool {
        // `GHOZTTY_DEBUG_BANNER_COLLAPSE_STEPPED=1` (debug builds): step the
        // card on this thread instead - the oracle's A/B arm.
        if (comptime builtin.mode == .Debug) {
            if (std.process.hasNonEmptyEnvVarConstant("GHOZTTY_DEBUG_BANNER_COLLAPSE_STEPPED")) return false;
        }
        if (T2798_NEUTERED or !self.on_visual or !self.layer.attached) return false;
        const a = self.collapse_anim orelse return false;
        const slot = self.slot orelse return false;
        const now = std.time.Instant.now() catch return false;
        const elapsed_s = @as(f64, @floatFromInt(now.since(a.start))) / std.time.ns_per_s;
        const dur_s: f64 = banner_layout.COLLAPSE_MS / 1000.0;
        const margin = self.px(MARGIN);
        const wanted = self.px(PAD) * 2 + self.ensureContentHeight();
        const p = banner_card_layers.plan(a.from_h, self.cardHeight(), margin, self.px(PAD), wanted) orelse return false;
        const w = self.layer.width;
        if (w == 0) return false;
        var rect: w32.RECT = undefined;
        if (w32.GetClientRect(self.owner, &rect) == 0) return false;
        const settled: u32 = @intCast(@max(self.settledHeight(self.insetHeight(self.scale, rect.right - rect.left)), 1));

        const no_body = self.renderOverride(w, @intCast(p.bigBand(margin)), p.big_h, 0, false) orelse return false;
        defer no_body.destroy();
        const full = self.renderOverride(w, @intCast(p.bigBand(margin)), p.big_h, 255, false) orelse return false;
        defer full.destroy();
        // Last, so the cached card surface is the short frame's: on glass
        // the ramp fades into its rows.
        const short = self.renderOverride(w, @intCast(p.smallBand(margin)), p.small_h, 0, true) orelse return false;
        defer short.destroy();
        const uw: usize = w;
        const edge = self.alloc.alloc(u32, uw * @as(usize, @intCast(p.edgeHeight()))) catch return false;
        defer self.alloc.free(edge);
        const ramp_top = p.smallBand(margin) - p.edge_rows - p.ramp_rows;
        const src: banner_card_layers.RampSource = blk: {
            if (self.card_glass != null) if (self.card_bits) |bits| {
                if (self.card_w == @as(i32, @intCast(w)) and self.card_h >= p.smallBand(margin) and ramp_top >= 0)
                    break :blk .{ .rows = bits[@as(usize, @intCast(ramp_top)) * uw .. @as(usize, @intCast(self.card_h)) * uw] };
            };
            break :blk .{ .flat = (@as(u32, self.bg_rgb.r) << 16) | (@as(u32, self.bg_rgb.g) << 8) | self.bg_rgb.b };
        };
        if (!banner_card_layers.fillEdge(edge, uw, p, margin, short.pixels, src)) return false;

        // The band's own fill, settled: what an expanding card uncovers.
        const base = self.renderBase(w, settled) orelse return false;
        defer base.destroy();
        if (!self.pieces.declare(slot, &self.layer, p, margin, w, .{ .no_body = no_body.pixels, .full = full.pixels, .edge = edge }, elapsed_s, dur_s)) {
            log.warn("banner collapse could not go on the compositor; stepping it", .{});
            return false;
        }
        if (!self.layer.setPixels(base.pixels, w, settled)) {
            self.pieces.drop();
            return false;
        }
        self.visual_dirty = false;
        self.collapse_on_comp = true;
        // DWM moves the card. What is left on this thread is noticing it
        // landed: a plain timer, not the frame clock.
        FrameClock.disarm(self.hwnd, COLLAPSE_TIMER_ID);
        _ = w32.SetTimer(self.hwnd, COLLAPSE_TIMER_ID, banner_layout.COLLAPSE_TICK_MS, null);
        log.info("banner collapse on compositor from={d} to={d} ms={d} skipped_ms={d}", .{ a.from_h, self.cardHeight(), @as(u32, @intFromFloat(banner_layout.COLLAPSE_MS)), @as(u32, @intFromFloat(elapsed_s * 1000)) });
        return true;
    }

    /// One frame `w` x `h` at card height `card_h` with the body at
    /// `body_alpha` and the tail fade on or off (T2798), into a fresh opaque
    /// DIB the caller destroys. What the screen shows is not touched.
    fn renderOverride(self: *BannerOverlay, w: u32, h: u32, card_h: i32, body_alpha: u8, tail: bool) ?Dib32 {
        const screen = w32.GetDC(null) orelse return null;
        defer _ = w32.ReleaseDC(null, screen);
        const dib = Dib32.create(screen, @intCast(w), @intCast(h)) orelse return null;
        const keep_h = self.painted_h;
        const keep_a = self.last_body_alpha;
        self.force_card_h = card_h;
        self.force_body_alpha = body_alpha;
        self.force_no_tail = !tail;
        self.present_size = .{ .left = 0, .top = 0, .right = @intCast(w), .bottom = @intCast(h) };
        self.present_at = self.ownerOnDesk();
        self.paintFrame(dib.dc);
        self.present_size = null;
        self.present_at = null;
        self.force_card_h = null;
        self.force_body_alpha = null;
        self.force_no_tail = false;
        self.painted_h = keep_h;
        self.last_body_alpha = keep_a;
        _ = w32.GdiFlush();
        for (dib.pixels) |*pix| pix.* |= 0xFF000000;
        return dib;
    }

    /// The band's own fill, `w` x `h`, opaque (T2798).
    fn renderBase(self: *BannerOverlay, w: u32, h: u32) ?Dib32 {
        const screen = w32.GetDC(null) orelse return null;
        defer _ = w32.ReleaseDC(null, screen);
        const dib = Dib32.create(screen, @intCast(w), @intCast(h)) orelse return null;
        self.present_at = self.ownerOnDesk();
        self.fillBand(dib.dc, .{ .left = 0, .top = 0, .right = @intCast(w), .bottom = @intCast(h) });
        self.present_at = null;
        _ = w32.GdiFlush();
        for (dib.pixels) |*pix| pix.* |= 0xFF000000;
        return dib;
    }

    /// Take the pieces off now (T2798) and put the card back on the stepped
    /// tick if a toggle is still running.
    fn dropPieces(self: *BannerOverlay, reason: []const u8) void {
        if (!self.pieces.active) return;
        self.pieces.drop();
        self.visual_dirty = true;
        self.piecesDropped(reason);
    }

    fn piecesDropped(self: *BannerOverlay, reason: []const u8) void {
        log.info("banner collapse pieces dropped reason={s}", .{reason});
        if (self.collapse_anim != null and self.collapse_on_comp) {
            self.collapse_on_comp = false;
            FrameClock.disarm(self.hwnd, COLLAPSE_TIMER_ID);
            _ = FrameClock.arm(self.hwnd, COLLAPSE_TIMER_ID, banner_layout.COLLAPSE_TICK_MS);
        }
    }

    /// The toggle on the compositor has landed (T2798): render the settled
    /// card under the pieces, then take them off.
    fn finishPieces(self: *BannerOverlay) void {
        if (!self.pieces.active) return;
        self.pieces.active = false;
        self.visual_dirty = true;
        self.updatePosition(self.scale);
        self.pieces.drop();
    }

    /// ~60Hz heartbeat while the card resizes (T149): re-glue the popup to
    /// the animated height and repaint. The band the LAYOUT reserved does
    /// not move — only this window does, which is what keeps the terminal
    /// grid out of the animation.
    fn onCollapseTick(self: *BannerOverlay) void {
        if (self.collapse_on_comp and self.collapse_anim != null) {
            // DWM is moving the card (T2798): only watch for it landing.
            const landed = self.collapseProgress() == null;
            log.debug("banner collapse h={}", .{self.paintedCardHeight()});
            if (landed) {
                self.stopCollapseAnim();
                self.finishPieces();
            }
            return;
        }
        const done = self.collapseProgress() == null;
        // The frame this tick is about to draw, for pane-banner.ps1's T149
        // section (the other half of the oracle `toggleCollapsed` opens).
        // Read BEFORE the animation is retired, so the last line logged is
        // the settled height rather than a frame short of it.
        log.debug("banner collapse h={}", .{self.paintedCardHeight()});
        if (done) self.stopCollapseAnim();
        // Dirty the client for THIS frame's card height (T833). The window
        // resize `updatePosition` relies on to repaint only happens in the
        // collapse direction: expanding, the layout reserved the settled
        // (taller) band in one step at the toggle, so every frame is drawn
        // inside a window whose size never changes — no CS_VREDRAW
        // invalidate, no repaint, and the card froze on whichever frame the
        // toggle's own invalidate happened to catch. The user saw an expand
        // that left a stale, half-open card behind.
        //
        // Keyed on the height that was actually PAINTED, not on the one the
        // last tick wanted, so a frame that rounds to the same height still
        // has nothing to draw — the property the resize path had for free.
        //
        // The body's fade counts too (T677): the last frame of a toggle
        // routinely settles the card on its target height while the body is
        // still a step short of solid, and height alone calls that frame
        // clean.
        const dirty = !T833_NEUTERED and (self.paintedCardHeight() != self.painted_h or
            self.paintedBodyAlpha() != self.last_body_alpha);
        if (dirty) self.collapse_ui_steps +%= 1;
        if (dirty) self.invalidate();
        // `updatePosition` invalidates and repaints synchronously whenever
        // the height actually changed, which is every frame of a COLLAPSE.
        self.updatePosition(self.scale);
        // ...and an expand frame is still dirty here, so finish it in the
        // same tick rather than leaving the card a pumped WM_PAINT behind
        // the geometry it is glued to (T456's reasoning, one direction over).
        if (dirty) self.flush();
    }

    /// Bring the link targets up to date with the pane's CURRENT directory,
    /// immediately before one of them is acted on (T758).
    ///
    /// The reported-cwd path (`Surface.setPwd`) already covers every shell
    /// with integration; this covers the ones that report nothing, where the
    /// only way to know the prompt has moved is to ask the OS. Free for the
    /// banners that carry no dot-relative link, which is nearly all of them.
    ///
    /// A re-parse throws away the hit rects this click is about to be tested
    /// against — they are rebuilt by the paint — so the paint is forced here
    /// rather than left to arrive after the click has been resolved against
    /// an empty list.
    fn syncLinksToCwd(self: *BannerOverlay) void {
        if (T758_NEUTERED or !self.cwd_dependent) return;
        const surface = self.surface orelse return;
        surface.syncPwdFromOs();
        self.flush();
    }

    fn linkAt(self: *const BannerOverlay, x: i32, y: i32) ?[]const u8 {
        for (self.links.items) |l| {
            if (x >= l.rect.left and x < l.rect.right and
                y >= l.rect.top and y < l.rect.bottom) return l.url;
        }
        return null;
    }

    /// Hot-track the links (T165). Returns true when the hover CHANGED, so
    /// the caller repaints only then — the same contract `updateChevronHover`
    /// keeps, and for the same reason: a card that invalidates on every
    /// WM_MOUSEMOVE repaints its whole composite continuously.
    fn updateLinkHover(self: *BannerOverlay, x: i32, y: i32) bool {
        const hot: ?[*]const u8 = if (self.linkAt(x, y)) |url| url.ptr else null;
        if (hot == self.hover_link) return false;
        self.hover_link = hot;
        // Debug-build oracle for pane-banner.ps1's T165 section, the same
        // deal as `banner chevron hover=`: the affordance cannot survive to a
        // capture on the background test desktop, so the TRIGGER is read from
        // the log and the RULE is probed separately.
        log.debug("banner link hover={}", .{hot != null});
        return true;
    }

    /// Right-click on a link: the action menu (T165). Every verb the modifier
    /// scheme can reach, plus Copy, which has no chord — the discoverable
    /// form of `banner_link.clickAction`, with the left-click default first
    /// by contract.
    fn openLinkMenu(self: *BannerOverlay, url: []const u8, x: i32, y: i32) void {
        const menu = w32.CreatePopupMenu() orelse return;
        defer _ = w32.DestroyMenu(menu);

        const kind = banner_link.kindOf(url);
        var buf: [banner_link.MAX_ITEMS]banner_link.Item = undefined;
        for (banner_link.build(kind, &buf)) |item| switch (item) {
            .separator => _ = w32.AppendMenuW(menu, w32.MF_SEPARATOR, 0, null),
            .cmd => |c| _ = w32.AppendMenuW(
                menu,
                w32.MF_STRING,
                @intFromEnum(c.id),
                c.title.ptr,
            ),
        };

        var pt = w32.POINT{ .x = x, .y = y };
        _ = w32.ClientToScreen(self.inputHwnd(), &pt);

        // The overlay is WS_EX_NOACTIVATE and answers WM_MOUSEACTIVATE with
        // MA_NOACTIVATE, so the right-click that got us here did NOT bring
        // its window forward. A tracked menu whose owner is not the
        // foreground window is the documented case where an outside click
        // fails to dismiss it — hence the two halves of the MSDN workaround:
        // foreground the top-level window before, post it a message after.
        // This is `SetForegroundWindow`, not `SetFocus`: the T48 deadlock was
        // re-entrant IME/CTF focus routing, which this does not enter.
        const top: ?w32.HWND = if (self.surface) |s| s.parent_window.hwnd else null;
        if (top) |t| _ = w32.SetForegroundWindow(t);
        const cmd = w32.TrackPopupMenuEx(
            menu,
            w32.TPM_LEFTALIGN | w32.TPM_TOPALIGN | w32.TPM_RETURNCMD,
            pt.x,
            pt.y,
            // Owned by the SURFACE window, not by this popup: a menu owned by
            // a never-active window gets no keyboard.
            self.owner,
            null,
        );
        if (top) |t| _ = w32.PostMessageW(t, w32.WM_NULL, 0, 0);

        const id = std.meta.intToEnum(
            banner_link.Id,
            @as(usize, @intCast(cmd)),
        ) catch return; // 0 = dismissed without choosing
        self.performLinkAction(banner_link.action(id), url);
    }

    /// Run one link action. The single dispatch point for both the click
    /// scheme and the menu, so a row can never do something its chord does
    /// not (`banner_link` maps both onto this enum for exactly that reason).
    fn performLinkAction(self: *BannerOverlay, act: banner_link.Action, url: []const u8) void {
        switch (act) {
            .open_with_system => self.shellExecute(null, url),
            .reveal_in_explorer => {
                // `explorer /select,<path>` opens the containing folder with
                // the file SELECTED — the Windows analog of Mac's
                // `activateFileViewerSelecting`. A click reveals, never
                // opens, so it can't launch whatever app claims the
                // extension. A path that no longer exists — a deleted file,
                // or one the autolinker matched by its shape alone — opens its
                // nearest surviving folder rather than a dead click (T1802).
                var path_buf: [std.fs.max_path_bytes]u8 = undefined;
                const path = banner_link.filePath(url, &path_buf) orelse return;
                var arg_buf: [std.fs.max_path_bytes + 16]u8 = undefined;
                const args = banner_link.revealArgs(
                    &arg_buf,
                    banner_link.revealTarget(path, &banner_link.pathExists),
                ) orelse return;
                self.shellExecuteArgs("explorer.exe", args);
            },
            .open_in_side_pane => {
                // No pane to split off ⇒ hand it to the shell rather than
                // dropping the click on the floor (Mac's `guard … else
                // { openWithSystem(url); return }`).
                const surface = self.surface orelse return self.shellExecute(null, url);
                surface.openViewerSplitBeside(self.viewerLocation(url) orelse return, false);
            },
            .open_in_new_window => self.openViewerWindow(url),
            .copy => self.copyLink(url),
            .focus_target => self.focusTarget(url),
        }
    }

    /// A `ghoztty://` link: raise the window or pane it names, in process
    /// (T695). Never leaves the app, so a link clicked in a debug build's
    /// banner focuses a window of THAT build rather than whichever one
    /// registered the scheme with the shell.
    fn focusTarget(self: *BannerOverlay, url: []const u8) void {
        const surface = self.surface orelse return;
        // The banner's own window owns the warning if the target is gone, so
        // it reads as "that link failed" rather than as an app-wide problem.
        _ = surface.app.handleUrlSchemeLink(
            surface.parent_window.hwnd,
            self.scale,
            url,
        );
    }

    /// What a viewer pane is pointed at. `ViewerPane` reads any
    /// non-`http`/`about` location as a literal filesystem path (Mac's
    /// `viewerLocation` makes the same call), so a file link hands over its
    /// decoded path — `file:///C:/a.md` would send it looking for a file by
    /// that name. Returns a slice into `self.viewer_path_buf`, valid until
    /// the next call.
    fn viewerLocation(self: *BannerOverlay, url: []const u8) ?[]const u8 {
        if (banner_link.kindOf(url) != .file) return url;
        return banner_link.filePath(url, &self.viewer_path_buf);
    }

    /// A new one-pane Ghoztty viewer window — the same tree `+new-window
    /// --view=<location>` builds.
    fn openViewerWindow(self: *BannerOverlay, url: []const u8) void {
        const surface = self.surface orelse return self.shellExecute(null, url);
        const location = self.viewerLocation(url) orelse return;
        _ = surface.app.createWindow(.{ .viewer_open = .{
            .location = location,
            // A pane with no known folder caches "" (T1586); that is no
            // origin at all, not the root of the current drive.
            .origin_directory = if (surface.pwd) |p| (if (p.len > 0) p else null) else null,
        } }) catch |err| {
            log.warn("banner link: viewer window failed err={}", .{err});
        };
    }

    /// Copy the link: a plain path for a file (a `file://` string is useless
    /// in a shell or another editor), the full URL for anything web — Mac's
    /// `pasteboardString(for:)` rule.
    fn copyLink(self: *BannerOverlay, url: []const u8) void {
        const surface = self.surface orelse return;
        var path_buf: [std.fs.max_path_bytes]u8 = undefined;
        const text = if (banner_link.kindOf(url) == .file)
            (banner_link.filePath(url, &path_buf) orelse return)
        else
            url;
        // `ClipboardContent.data` is sentinel-terminated, so the slice is
        // copied into a terminated buffer rather than passed through.
        var z_buf: [std.fs.max_path_bytes + 1]u8 = undefined;
        if (text.len >= z_buf.len) return;
        @memcpy(z_buf[0..text.len], text);
        z_buf[text.len] = 0;
        const z: [:0]const u8 = z_buf[0..text.len :0];
        // `confirm = false`: this is the user's own menu choice, not a
        // program writing the clipboard behind their back — the case
        // `clipboard-write = ask` exists to gate.
        surface.setClipboard(
            .standard,
            &.{.{ .mime = "text/plain", .data = z }},
            false,
        ) catch |err| log.warn("banner link: copy failed err={}", .{err});
    }

    fn shellExecute(self: *BannerOverlay, verb: ?[*:0]const u16, target: []const u8) void {
        _ = self;
        var wtarget: [2048:0]u16 = undefined;
        const wlen = std.unicode.utf8ToUtf16Le(&wtarget, target) catch return;
        if (wlen >= wtarget.len) return;
        wtarget[wlen] = 0;
        _ = w32.ShellExecuteW(
            null,
            verb orelse std.unicode.utf8ToUtf16LeStringLiteral("open"),
            @ptrCast(&wtarget),
            null,
            null,
            w32.SW_SHOW,
        );
    }

    fn shellExecuteArgs(self: *BannerOverlay, exe: []const u8, args: []const u8) void {
        _ = self;
        var wexe: [260:0]u16 = undefined;
        const elen = std.unicode.utf8ToUtf16Le(&wexe, exe) catch return;
        if (elen >= wexe.len) return;
        wexe[elen] = 0;
        var wargs: [2048:0]u16 = undefined;
        const alen = std.unicode.utf8ToUtf16Le(&wargs, args) catch return;
        if (alen >= wargs.len) return;
        wargs[alen] = 0;
        _ = w32.ShellExecuteW(
            null,
            std.unicode.utf8ToUtf16LeStringLiteral("open"),
            @ptrCast(&wexe),
            @ptrCast(&wargs),
            null,
            w32.SW_SHOW,
        );
    }
};

var class_registered: bool = false;

fn registerClassOnce(hinstance: w32.HINSTANCE) !void {
    if (class_registered) return;

    const wc = w32.WNDCLASSEXW{
        .cbSize = @sizeOf(w32.WNDCLASSEXW),
        // CS_HREDRAW | CS_VREDRAW (T456): every pixel of the card is laid
        // out against the CURRENT band size — the rounded rim and its
        // shadow sit on the edges, the chevron column is measured in from
        // the right, and each block is word-wrapped to the content width.
        // So a size change makes the whole card stale, and repainting only
        // the sliver Windows uncovers leaves the rest drawn at the old
        // geometry. That is the "unpainted gap around the banner" a
        // divider drag shows. DimOverlay gets away with `.style = 0`
        // because it is a flat fill, where a partial repaint is
        // indistinguishable from a full one; a card is not.
        .style = w32.CS_HREDRAW | w32.CS_VREDRAW,
        .lpfnWndProc = bannerWndProc,
        .cbClsExtra = 0,
        .cbWndExtra = 0,
        .hInstance = hinstance,
        .hIcon = null,
        .hCursor = w32.LoadCursorW(null, w32.IDC_ARROW),
        .hbrBackground = null, // painted in WM_PAINT with the cached brush
        .lpszMenuName = null,
        .lpszClassName = WINDOW_CLASS_NAME,
        .hIconSm = null,
    };

    if (w32.RegisterClassExW(&wc) == 0) return error.Win32Error;
    class_registered = true;
}

fn bannerWndProc(
    hwnd: w32.HWND,
    msg: u32,
    wparam: usize,
    lparam: isize,
) callconv(.winapi) isize {
    const ud = w32.GetWindowLongPtrW(hwnd, w32.GWLP_USERDATA);
    const self_opt: ?*BannerOverlay = if (ud == 0) null else @ptrFromInt(@as(usize, @bitCast(ud)));
    const self = self_opt orelse return w32.DefWindowProcW(hwnd, msg, wparam, lparam);

    switch (msg) {
        w32.WM_MOUSEACTIVATE => return w32.MA_NOACTIVATE,

        w32.WM_ERASEBKGND => return 1, // WM_PAINT covers everything

        w32.WM_TIMER => {
            if (wparam == COLLAPSE_TIMER_ID) self.onCollapseTick();
            if (wparam == GLIDE_TIMER_ID) self.onGlideTick();
            return 0;
        },

        w32.WM_PAINT => {
            var ps: w32.PAINTSTRUCT = undefined;
            const hdc = w32.BeginPaint(hwnd, &ps) orelse return 0;
            defer _ = w32.EndPaint(hwnd, &ps);
            // Counted here and never under WM_PRINTCLIENT below: the count is
            // the card repainting on its own, which a capture cannot fake
            // (T4046, `paint_probe.zig`).
            paint_probe.record(.banner);
            // The screen takes the presented frame (T2400); the copy in this
            // DC is for a `PrintWindow` capture, and the BeginPaint/EndPaint
            // pair is still what validates the window.
            if (!self.present(null, null, hdc)) self.paint(hdc);
            return 0;
        },

        // The same card, rendered into somebody else's DC on demand — which
        // is how a test captures this window EXACTLY (T835). Without it, a
        // capture has to go through `PrintWindow(PW_RENDERFULLCONTENT)`,
        // whose DWM copy of a layered window returns before the copy has
        // finished: the banner's own paint was byte-identical across ten
        // renders while three back-to-back captures of that unchanged window
        // read the table's value text as ending at 1062, 1283 and 1179 px.
        // The stunted column was in the CAPTURE, and every pixel assertion
        // against this overlay inherited the flake.
        w32.WM_PRINTCLIENT => {
            if (wparam == 0) return 0;
            self.paint(@ptrFromInt(wparam));
            return 0;
        },

        // The shared handlers (T2559): on the visual path the same calls
        // arrive from the pane window through `routeMouse`.
        w32.WM_MOUSEMOVE => {
            const x: i32 = @as(i16, @bitCast(@as(u16, @truncate(@as(usize, @bitCast(lparam))))));
            const y: i32 = @as(i16, @bitCast(@as(u16, @truncate(@as(usize, @bitCast(lparam)) >> 16))));
            self.onMouseMove(x, y);
            return 0;
        },

        w32.WM_MOUSELEAVE => {
            self.onMouseLeave();
            return 0;
        },

        w32.WM_SETCURSOR => {
            var pt: w32.POINT = undefined;
            if (w32.GetCursorPos_(&pt) != 0) {
                _ = w32.ScreenToClient(hwnd, &pt);
                _ = w32.SetCursor(self.cursorAt(pt.x, pt.y));
                return 1;
            }
            return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
        },

        // Anywhere but a link is left to DefWindowProc: swallowing the click
        // would only make the card feel dead.
        w32.WM_RBUTTONUP => {
            const x: i32 = @as(i16, @bitCast(@as(u16, @truncate(@as(usize, @bitCast(lparam))))));
            const y: i32 = @as(i16, @bitCast(@as(u16, @truncate(@as(usize, @bitCast(lparam)) >> 16))));
            if (self.onRightUp(x, y)) return 0;
            return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
        },

        w32.WM_LBUTTONUP => {
            const x: i32 = @as(i16, @bitCast(@as(u16, @truncate(@as(usize, @bitCast(lparam))))));
            const y: i32 = @as(i16, @bitCast(@as(u16, @truncate(@as(usize, @bitCast(lparam)) >> 16))));
            self.onLeftUp(x, y, wparam);
            return 0;
        },

        // `invalidate` on the visual path (T2559): render the layer once
        // for whatever changed since it was posted.
        WM_APP_BANNER_VISUAL => {
            self.visual_posted = false;
            if (self.on_visual and self.visual_dirty) self.updatePosition(self.scale);
            return 0;
        },

        else => return w32.DefWindowProcW(hwnd, msg, wparam, lparam),
    }
}

// ---------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------

// T283: every negative control in this module ships CLEAR, and the T123 one
// has something to change when it is set. Four of the eight `*_NEUTERED`
// flags in `src/apprt/win32/` pinned their shipped value with a unit test
// and four did not — including all three here, so a flag left `true` by an
// experiment would have shipped a degraded banner and gone red only in an
// acceptance script somebody remembered to run.
//
// The second assertion is the part that is not bookkeeping: a control whose
// two worlds are the SAME value cannot adjudicate anything, which is the
// `glyphCentered()`/`universalHover()` failure (T209, T282) expressed as
// data rather than as a call-site audit.
test "T283: the banner's negative controls are clear and non-empty" {
    try std.testing.expect(!T123_NEUTERED);
    try std.testing.expect(!T377_NEUTERED);
    try std.testing.expect(!T149_NEUTERED);
    try std.testing.expect(!T758_NEUTERED);
    // T788: T833 and T1344 arrived after T283 swept this module by hand and
    // neither was pinned, which is the whole reason that sweep is an analyzer
    // now (`test\win32\neuter-audit.ps1`) instead of a thing somebody
    // remembers to redo.
    try std.testing.expect(!T833_NEUTERED);
    try std.testing.expect(!T1344_NEUTERED);
    try std.testing.expect(!T2252_NEUTERED);
    try std.testing.expect(!T2400_NEUTERED);
    try std.testing.expect(!T2559_NEUTERED);
    try std.testing.expect(!T2617_NEUTERED);
    try std.testing.expect(!T2707_NEUTERED);
    try std.testing.expect(!T2798_NEUTERED);
    try std.testing.expect(!BannerFreeze.T2261_NEUTERED);

    const CellWrap = BannerOverlay.CellWrap;
    try std.testing.expectEqual(CellWrap.shipped, CellWrap.forCell());
    try std.testing.expect(!std.meta.eql(CellWrap.shipped, CellWrap.pre_t123));
    try std.testing.expect(CellWrap.shipped.break_wide and CellWrap.shipped.cap_lines);
}

// T456: a WIDTH change makes the whole card stale, not just the strip
// Windows uncovers. The card's rounded rim, its shadow, its chevron column
// and every wrapped line are laid out against the full width — repaint the
// exposed sliver only, as a class with no CS_HREDRAW/CS_VREDRAW does, and
// the rest of the card keeps the geometry it had before the drag. That is
// the "unpainted gap around the banner" a divider drag shows.
//
// Asserted against a real window because this IS window-class behavior:
// the thing under test is what Windows invalidates, which no pure function
// can stand in for.
test "banner class: a resize invalidates the whole card, not the exposed strip" {
    const hinst = w32.GetModuleHandleW(null) orelse return error.SkipZigTest;
    registerClassOnce(hinst) catch return error.SkipZigTest;

    // ON-SCREEN and shown, at layered alpha 0. Both halves are load-bearing:
    // a window parked outside every monitor has an empty visible region, so
    // Windows invalidates nothing on a resize and the test passes for the
    // wrong reason (measured — that is what this test did first). Alpha 0
    // keeps it genuinely visible to the window manager while painting
    // nothing a user could see, so a test run never flashes a card.
    const hwnd = w32.CreateWindowExW(
        w32.WS_EX_LAYERED | w32.WS_EX_NOACTIVATE | w32.WS_EX_TOOLWINDOW,
        WINDOW_CLASS_NAME,
        std.unicode.utf8ToUtf16LeStringLiteral(""),
        w32.WS_POPUP,
        0,
        0,
        400,
        200,
        null,
        null,
        hinst,
        null,
    ) orelse return error.SkipZigTest;
    defer _ = w32.DestroyWindow(hwnd);
    _ = w32.SetLayeredWindowAttributes(hwnd, 0, 0, w32.LWA_ALPHA);
    _ = w32.ShowWindow(hwnd, w32.SW_SHOWNOACTIVATE);

    // Start from a clean slate: nothing pending, so whatever the resize
    // invalidates is the only thing in the update region afterwards.
    _ = w32.ValidateRect(hwnd, null);
    try std.testing.expectEqual(@as(i32, 0), w32.GetUpdateRect(hwnd, null, 0));

    // Widen by 40px — the amount a divider drag moves in a few frames.
    _ = w32.SetWindowPos(
        hwnd,
        null,
        0,
        0,
        440,
        200,
        w32.SWP_NOMOVE | w32.SWP_NOZORDER | w32.SWP_NOACTIVATE,
    );

    var upd: w32.RECT = undefined;
    try std.testing.expect(w32.GetUpdateRect(hwnd, &upd, 0) != 0);
    var client: w32.RECT = undefined;
    try std.testing.expect(w32.GetClientRect(hwnd, &client) != 0);
    // The whole client, not the 40px sliver.
    try std.testing.expectEqual(client.right - client.left, upd.right - upd.left);
    try std.testing.expectEqual(client.bottom - client.top, upd.bottom - upd.top);
}

// T456, second half: the repaint must land in the SAME layout pass that
// resized the strip. `updatePosition` runs inside `Window.layoutSplits`,
// which a divider drag re-runs per mouse-move — so a card left waiting for
// the next pumped WM_PAINT is drawn a whole drag frame behind the pane it
// is glued to. Asserting "nothing still pending" is how you check that from
// the outside: an update region surviving the call IS the lag.
test "banner overlay: a size-changing updatePosition repaints in the same pass" {
    const hinst = w32.GetModuleHandleW(null) orelse return error.SkipZigTest;
    registerClassOnce(hinst) catch return error.SkipZigTest;

    // Stand-in owner — `updatePosition` reads only its visibility and rect.
    // Alpha 0, on-screen, for the reason the class test documents.
    const owner = w32.CreateWindowExW(
        w32.WS_EX_LAYERED | w32.WS_EX_NOACTIVATE | w32.WS_EX_TOOLWINDOW,
        WINDOW_CLASS_NAME,
        std.unicode.utf8ToUtf16LeStringLiteral(""),
        w32.WS_POPUP,
        0,
        300,
        600,
        200,
        null,
        null,
        hinst,
        null,
    ) orelse return error.SkipZigTest;
    defer _ = w32.DestroyWindow(owner);
    _ = w32.SetLayeredWindowAttributes(owner, 0, 0, w32.LWA_ALPHA);
    _ = w32.ShowWindow(owner, w32.SW_SHOWNOACTIVATE);

    const overlay = BannerOverlay.create(std.testing.allocator, null, owner, hinst) catch
        return error.SkipZigTest;
    defer overlay.destroy();
    // Claim the alpha slot before updatePosition can set STRIP_ALPHA, so the
    // card stays invisible to a human watching the test run.
    _ = w32.SetLayeredWindowAttributes(overlay.hwnd, 0, 0, w32.LWA_ALPHA);
    overlay.alpha_set = true;

    overlay.setText("**Build status**\nA paragraph long enough that its wrap point moves when the pane width does.");

    // Every scale the win32 design system requires: the band height is
    // scale-derived, so a resize at 2.0 moves far more pixels than one at
    // 1.0 and is the case a partial repaint disfigures worst.
    for ([_]f32{ 1.0, 1.25, 1.5, 2.0 }) |scale| {
        overlay.inset = @intFromFloat(120.0 * scale);
        _ = w32.SetWindowPos(owner, null, 0, 300, 600, 200, w32.SWP_NOZORDER | w32.SWP_NOACTIVATE);
        overlay.updatePosition(scale);
        _ = w32.UpdateWindow(overlay.hwnd); // settle the first paint

        // The divider-drag case: the owner pane's WIDTH changes.
        _ = w32.SetWindowPos(owner, null, 0, 300, 380, 200, w32.SWP_NOZORDER | w32.SWP_NOACTIVATE);
        overlay.updatePosition(scale);

        try std.testing.expectEqual(@as(i32, 0), w32.GetUpdateRect(overlay.hwnd, null, 0));
    }
}

// T833: the OTHER direction of the same seam, and the one nothing covered.
//
// `updatePosition` repaints when the popup's SIZE changes, which is every frame
// of a COLLAPSE — the card shrinks and the window shrinks with it. An EXPAND
// gets no such thing: the toggle relayouts the grid ONCE, to the settled
// (taller) band, so the window is already at its final size before the first
// animated frame and never changes again. Nothing else dirtied the client, so
// the card stayed on whichever frame the toggle's own invalidate happened to
// catch and the user was left looking at a stale, half-open card in a
// full-height band.
//
// The assertion is the painted height MOVING while the window height does not:
// `painted_h` is written by `paint`, so it only advances if a WM_PAINT really
// ran. `GetUpdateRect` == 0 after every tick is the T456 half restated — the
// frame is drawn IN the tick, not a pumped paint later.
test "banner overlay: an expanding card repaints while the window keeps its size" {
    const hinst = w32.GetModuleHandleW(null) orelse return error.SkipZigTest;
    registerClassOnce(hinst) catch return error.SkipZigTest;

    const owner = w32.CreateWindowExW(
        w32.WS_EX_LAYERED | w32.WS_EX_NOACTIVATE | w32.WS_EX_TOOLWINDOW,
        WINDOW_CLASS_NAME,
        std.unicode.utf8ToUtf16LeStringLiteral(""),
        w32.WS_POPUP,
        0,
        300,
        600,
        200,
        null,
        null,
        hinst,
        null,
    ) orelse return error.SkipZigTest;
    defer _ = w32.DestroyWindow(owner);
    _ = w32.SetLayeredWindowAttributes(owner, 0, 0, w32.LWA_ALPHA);
    _ = w32.ShowWindow(owner, w32.SW_SHOWNOACTIVATE);

    const overlay = BannerOverlay.create(std.testing.allocator, null, owner, hinst) catch
        return error.SkipZigTest;
    defer overlay.destroy();
    _ = w32.SetLayeredWindowAttributes(overlay.hwnd, 0, 0, w32.LWA_ALPHA);
    overlay.alpha_set = true;

    overlay.setText("**Build status**\nsecond line\nthird line\nfourth line");

    // Settle COLLAPSED, the state a first click leaves behind: the layout has
    // already given the band back to the grid and the card is painted short.
    overlay.collapsed = true;
    overlay.updatePosition(1.0); // teaches it the pane width
    overlay.inset = overlay.stripHeight();
    overlay.updatePosition(1.0);
    _ = w32.InvalidateRect(overlay.hwnd, null, 1);
    _ = w32.UpdateWindow(overlay.hwnd);
    const collapsed_h = overlay.painted_h;
    try std.testing.expect(collapsed_h > 0);

    // The second click: the flip, plus the ONE relayout the toggle issues.
    overlay.collapsed = false;
    overlay.inset = overlay.stripHeight();
    const target = overlay.cardHeight();
    try std.testing.expect(target > collapsed_h);
    overlay.updatePosition(1.0);
    _ = w32.InvalidateRect(overlay.hwnd, null, 1);
    _ = w32.UpdateWindow(overlay.hwnd);

    var before: w32.RECT = undefined;
    try std.testing.expect(w32.GetWindowRect(overlay.hwnd, &before) != 0);
    // T1349: the backdrop section exists, sized to the whole client.
    const allocs_before = overlay.card_allocs;
    try std.testing.expect(allocs_before > 0);
    try std.testing.expectEqual(before.bottom - before.top, overlay.card_cap_h);

    // Drive the animation by hand rather than through `startCollapseAnim`: no
    // timer to pump, and no dependency on the system's client-area animation
    // setting, which would legitimately turn the whole thing off.
    overlay.collapse_anim = .{
        .from_h = collapsed_h,
        .start = std.time.Instant.now() catch return error.SkipZigTest,
    };

    var saw_intermediate = false;
    // Bounded on the WALL CLOCK, not on a tick count (T738): the animation
    // itself is timed off `Instant` (COLLAPSE_MS), so what this guard has to
    // out-wait is a duration, and a count of 10ms sleeps only approximates one
    // — the shape that made `connection.zig`'s drain flake (T472). Generous on
    // purpose: an upper bound on a stuck animation, never a frame-rate
    // assertion.
    var guard = try std.time.Timer.start();
    const anim_budget_ns: u64 = 20 * @as(u64, @intFromFloat(banner_layout.COLLAPSE_MS)) * std.time.ns_per_ms;
    while (overlay.collapse_anim != null and guard.read() < anim_budget_ns) {
        std.Thread.sleep(10 * std.time.ns_per_ms);
        overlay.onCollapseTick();
        if (overlay.painted_h > collapsed_h and overlay.painted_h < target) {
            saw_intermediate = true;
        }
        try std.testing.expectEqual(@as(i32, 0), w32.GetUpdateRect(overlay.hwnd, null, 0));
    }

    var after: w32.RECT = undefined;
    try std.testing.expect(w32.GetWindowRect(overlay.hwnd, &after) != 0);
    // The premise: the window really did hold still for the whole animation.
    try std.testing.expectEqual(before.bottom - before.top, after.bottom - after.top);
    try std.testing.expect(saw_intermediate);
    // And it ends up showing the card it settled at, not a frame short of it.
    try std.testing.expectEqual(target, overlay.painted_h);
    // T1349: every one of those frames re-rendered the card at its own
    // height into the SAME section — none of them made a new one.
    try std.testing.expectEqual(allocs_before, overlay.card_allocs);
    try std.testing.expectEqual(banner_layout.bandHeight(target, overlay.px(MARGIN)), overlay.card_h);
}

// T677: the body's opacity really MOVES during a toggle, and the links do not.
//
// The card's travel was already asserted (T149/T833); the body's fade was not,
// because before this it did not exist — the content was drawn at full
// strength every frame and simply uncovered by the moving edge. `painted_h`
// could not have caught that, which is why this needs a number of its own.
//
// Two claims, and the second is the one the implementation could plausibly
// break: the fade is applied to the pixels AFTER the content walk rather than
// by a second, faded walk, so the link hit rects must be the settled ones on
// every animated frame. A click landing in the wrong place for a fifth of a
// second is a worse bug than the one being fixed.
test "banner overlay: the body fades while the card travels, and the links hold still" {
    const hinst = w32.GetModuleHandleW(null) orelse return error.SkipZigTest;
    registerClassOnce(hinst) catch return error.SkipZigTest;

    const owner = w32.CreateWindowExW(
        w32.WS_EX_LAYERED | w32.WS_EX_NOACTIVATE | w32.WS_EX_TOOLWINDOW,
        WINDOW_CLASS_NAME,
        std.unicode.utf8ToUtf16LeStringLiteral(""),
        w32.WS_POPUP,
        0,
        300,
        600,
        200,
        null,
        null,
        hinst,
        null,
    ) orelse return error.SkipZigTest;
    defer _ = w32.DestroyWindow(owner);
    _ = w32.SetLayeredWindowAttributes(owner, 0, 0, w32.LWA_ALPHA);
    _ = w32.ShowWindow(owner, w32.SW_SHOWNOACTIVATE);

    const overlay = BannerOverlay.create(std.testing.allocator, null, owner, hinst) catch
        return error.SkipZigTest;
    defer overlay.destroy();
    _ = w32.SetLayeredWindowAttributes(overlay.hwnd, 0, 0, w32.LWA_ALPHA);
    overlay.alpha_set = true;
    overlay.collapsible = true;
    overlay.setText("**Build status**\nsecond line\n[a link](https://example.invalid)\nfourth line");

    overlay.collapsed = true;
    overlay.updatePosition(1.0);
    overlay.inset = overlay.stripHeight();
    overlay.updatePosition(1.0);
    _ = w32.InvalidateRect(overlay.hwnd, null, 1);
    _ = w32.UpdateWindow(overlay.hwnd);
    const collapsed_h = overlay.painted_h;
    try std.testing.expect(collapsed_h > 0);

    // Settled paints leave the body alone — the fade is a toggle's business
    // and nothing else's.
    try std.testing.expectEqual(@as(u8, 255), overlay.last_body_alpha);

    overlay.collapsed = false;
    overlay.inset = overlay.stripHeight();
    const target = overlay.cardHeight();
    try std.testing.expect(target > collapsed_h);
    overlay.updatePosition(1.0);
    _ = w32.InvalidateRect(overlay.hwnd, null, 1);
    _ = w32.UpdateWindow(overlay.hwnd);

    // The settled link geometry, captured before a single animated frame.
    var settled: std.ArrayList(w32.RECT) = .empty;
    defer settled.deinit(std.testing.allocator);
    for (overlay.links.items) |l| try settled.append(std.testing.allocator, l.rect);
    try std.testing.expect(settled.items.len > 0);

    overlay.collapse_anim = .{
        .from_h = collapsed_h,
        .start = std.time.Instant.now() catch return error.SkipZigTest,
    };

    var saw_partial = false;
    var prev: u8 = 0;
    var monotonic = true;
    // Wall clock, not a tick count, for the reason in the T149 test above (T738).
    var guard = try std.time.Timer.start();
    const anim_budget_ns: u64 = 20 * @as(u64, @intFromFloat(banner_layout.COLLAPSE_MS)) * std.time.ns_per_ms;
    while (overlay.collapse_anim != null and guard.read() < anim_budget_ns) {
        std.Thread.sleep(10 * std.time.ns_per_ms);
        overlay.onCollapseTick();
        const a = overlay.last_body_alpha;
        if (a > 0 and a < 255) saw_partial = true;
        if (a < prev) monotonic = false;
        prev = a;

        // Every frame, not just the last one: the hit rects are the settled
        // walk's on the way through, or a click mid-animation misses.
        try std.testing.expectEqual(settled.items.len, overlay.links.items.len);
        for (overlay.links.items, settled.items) |got, want| {
            try std.testing.expectEqual(want.left, got.rect.left);
            try std.testing.expectEqual(want.top, got.rect.top);
            try std.testing.expectEqual(want.right, got.rect.right);
            try std.testing.expectEqual(want.bottom, got.rect.bottom);
        }
    }

    // The body was somewhere between invisible and solid at least once — the
    // whole point — it only ever grew, and it settles fully opaque rather
    // than a step short, which would leave the text permanently washed out.
    try std.testing.expect(saw_partial);
    try std.testing.expect(monotonic);
    try std.testing.expectEqual(@as(u8, 255), overlay.last_body_alpha);
}

// T165: the link hover affordance, in PIXELS.
//
// This asserts the transition with no pointer, no desktop and no timing at
// all: the same banner painted twice into a DIB with only `hover_link`
// different.
//
// It was written because the acceptance script could not reach the hovered
// frame — on the background test desktop there is no real pointer, so Windows
// delivers WM_MOUSELEAVE a frame after every posted WM_MOUSEMOVE and the
// hovered paint never happened. T282 removed that limit (`capture-hover` holds
// the probe on one GUI-thread stack) and `pane-banner.ps1` now asserts the
// solid rule on the real composited overlay. This test stays: it is the
// cheapest form of the claim, it runs in the win32 unit lane with no GUI to
// launch, and a DIB comparison isolates the underline from everything else
// that could make a capture differ.
// T835: the overlay draws its card into a DC handed to it by WM_PRINTCLIENT,
// and draws the SAME card it would paint itself.
//
// This is the shipped half of the fix for a flake that cost a P0 investigation
// aimed at the wrong code. `Get-TestWindowPixels -Sync` — the capture every
// pixel assertion in pane-banner.ps1 now uses — is `PrintWindow` with no flags,
// which is this message and nothing else. The alternative it replaces asks DWM
// for an asynchronous copy of the layered window's composited surface, and that
// copy tears: three back-to-back captures of one unchanged overlay put the end
// of the same table row at 1062, 1283 and 1179 px while the app's own paint was
// identical every time. So a handler going missing here does not fail loudly in
// the app — it quietly makes a whole acceptance script measure noise again.
//
// Asserted against `paint` itself rather than against any particular pixel: the
// claim is "the message routes to the real paint", which is exactly what a
// byte-for-byte match with a direct paint into the same DIB proves.
test "banner overlay: WM_PRINTCLIENT draws the card into the caller's DC" {
    const hinst = w32.GetModuleHandleW(null) orelse return error.SkipZigTest;
    registerClassOnce(hinst) catch return error.SkipZigTest;

    const owner = w32.CreateWindowExW(
        w32.WS_EX_LAYERED | w32.WS_EX_NOACTIVATE | w32.WS_EX_TOOLWINDOW,
        WINDOW_CLASS_NAME,
        std.unicode.utf8ToUtf16LeStringLiteral(""),
        w32.WS_POPUP,
        0,
        300,
        600,
        120,
        null,
        null,
        hinst,
        null,
    ) orelse return error.SkipZigTest;
    defer _ = w32.DestroyWindow(owner);
    _ = w32.SetLayeredWindowAttributes(owner, 0, 0, w32.LWA_ALPHA);
    _ = w32.ShowWindow(owner, w32.SW_SHOWNOACTIVATE);

    const overlay = BannerOverlay.create(std.testing.allocator, null, owner, hinst) catch
        return error.SkipZigTest;
    defer overlay.destroy();
    _ = w32.SetLayeredWindowAttributes(overlay.hwnd, 0, 0, w32.LWA_ALPHA);
    overlay.alpha_set = true;

    // A two-column table with a long value: the exact shape whose right-hand
    // edge the torn capture kept moving.
    overlay.setText("|  |  |\n|---|---|\n| **Prompt** | the quick brown fox jumps over the lazy dog and keeps on running |");
    overlay.inset = 80;
    overlay.updatePosition(1.0);

    var client: w32.RECT = undefined;
    if (w32.GetClientRect(overlay.hwnd, &client) == 0) return error.SkipZigTest;
    const w = @max(client.right - client.left, 1);
    const h = @max(client.bottom - client.top, 1);
    const count: usize = @intCast(w * h);

    var bmi = std.mem.zeroes(w32.BITMAPINFO);
    bmi.bmiHeader.biSize = @sizeOf(w32.BITMAPINFOHEADER);
    bmi.bmiHeader.biWidth = w;
    bmi.bmiHeader.biHeight = -@as(i32, h);
    bmi.bmiHeader.biPlanes = 1;
    bmi.bmiHeader.biBitCount = 32;

    const wnd_dc = w32.GetDC(overlay.hwnd) orelse return error.SkipZigTest;
    defer _ = w32.ReleaseDC(overlay.hwnd, wnd_dc);

    // Two DIBs, so the direct paint and the printed one can be compared
    // without either overwriting the other.
    const dc_a = w32.CreateCompatibleDC(wnd_dc) orelse return error.SkipZigTest;
    defer _ = w32.DeleteDC(dc_a);
    var bits_a: ?*anyopaque = null;
    const bmp_a = w32.CreateDIBSection(dc_a, &bmi, w32.DIB_RGB_COLORS, &bits_a, null, 0) orelse
        return error.SkipZigTest;
    defer _ = w32.DeleteObject(bmp_a);
    _ = w32.SelectObject(dc_a, bmp_a);

    const dc_b = w32.CreateCompatibleDC(wnd_dc) orelse return error.SkipZigTest;
    defer _ = w32.DeleteDC(dc_b);
    var bits_b: ?*anyopaque = null;
    const bmp_b = w32.CreateDIBSection(dc_b, &bmi, w32.DIB_RGB_COLORS, &bits_b, null, 0) orelse
        return error.SkipZigTest;
    defer _ = w32.DeleteObject(bmp_b);
    _ = w32.SelectObject(dc_b, bmp_b);

    const px_a = @as([*]u32, @ptrCast(@alignCast(bits_a orelse return error.SkipZigTest)))[0..count];
    const px_b = @as([*]u32, @ptrCast(@alignCast(bits_b orelse return error.SkipZigTest)))[0..count];

    overlay.paint(dc_a);
    _ = w32.SendMessageW(overlay.hwnd, w32.WM_PRINTCLIENT, @intFromPtr(dc_b), 0);

    // It drew SOMETHING: an unhandled WM_PRINTCLIENT leaves the DIB at its
    // zero-initialized state, which would match nothing but itself.
    var painted: usize = 0;
    for (px_a) |p| {
        if (p & 0x00FFFFFF != 0) painted += 1;
    }
    try std.testing.expect(painted > count / 4);
    try std.testing.expectEqualSlices(u32, px_a, px_b);
}

// T1344: a frame is assembled offscreen and reaches the window in one blit.
//
// The user's report was "when i expand/contract banners, they flicker". The
// card is drawn in stages — pane background across the whole client, the card
// backdrop over that, the content, the collapse fade, the chevron — and before
// this every one of those stages landed in the window's own DC. At rest that
// costs nothing, because a settled banner repaints only when something about
// it changes; a collapse or an expand repaints the whole client on every one
// of ~11 frames in 180 ms, and each of those frames gave the compositor a
// window of time in which the card was a bare band of pane background.
//
// Asserted from `WindowFromDC`, which is the same observation the
// `banner paint ... buffered=` oracle logs: it answers the owning window for a
// DC that BeginPaint or GetDC handed out, and null for a memory DC. So this
// reads what the paint was actually given rather than restating the flag that
// decided it, and it goes red the moment a stage is drawn on the screen again.
test "banner overlay: a frame is assembled offscreen, not on the window" {
    const hinst = w32.GetModuleHandleW(null) orelse return error.SkipZigTest;
    registerClassOnce(hinst) catch return error.SkipZigTest;

    const owner = w32.CreateWindowExW(
        w32.WS_EX_LAYERED | w32.WS_EX_NOACTIVATE | w32.WS_EX_TOOLWINDOW,
        WINDOW_CLASS_NAME,
        std.unicode.utf8ToUtf16LeStringLiteral(""),
        w32.WS_POPUP,
        0,
        300,
        600,
        120,
        null,
        null,
        hinst,
        null,
    ) orelse return error.SkipZigTest;
    defer _ = w32.DestroyWindow(owner);
    _ = w32.SetLayeredWindowAttributes(owner, 0, 0, w32.LWA_ALPHA);
    _ = w32.ShowWindow(owner, w32.SW_SHOWNOACTIVATE);

    const overlay = BannerOverlay.create(std.testing.allocator, null, owner, hinst) catch
        return error.SkipZigTest;
    defer overlay.destroy();
    _ = w32.SetLayeredWindowAttributes(overlay.hwnd, 0, 0, w32.LWA_ALPHA);
    overlay.alpha_set = true;

    // Multi-line, so the banner is collapsible and the mid-animation frame
    // below is a real one rather than a no-op.
    overlay.setText("# Heading\n\nfirst line of body text\n\nsecond line of body text");
    overlay.inset = 100;
    overlay.updatePosition(1.0);

    const wnd_dc = w32.GetDC(overlay.hwnd) orelse return error.SkipZigTest;
    defer _ = w32.ReleaseDC(overlay.hwnd, wnd_dc);

    // A settled frame drawn onto the window's OWN DC still renders offscreen.
    overlay.last_frame_buffered = false;
    overlay.paint(wnd_dc);
    try std.testing.expect(overlay.last_frame_buffered);

    // And so does a frame mid-collapse, which is the one the user sees flicker:
    // the band fill runs there, so it is the frame with the most stages.
    overlay.collapse_anim = .{
        .from_h = overlay.cardHeight(),
        .start = std.time.Instant.now() catch return error.SkipZigTest,
    };
    defer overlay.stopCollapseAnim();
    overlay.collapsed = true;
    overlay.last_frame_buffered = false;
    overlay.paint(wnd_dc);
    try std.testing.expect(overlay.last_frame_buffered);

    // The observation is a reading, not a constant. Drive the stage renderer
    // straight at the window DC — what the neutered control does for every
    // frame — and it reports the truth about that too, so a green assertion
    // above means the buffer is really there.
    overlay.last_frame_buffered = true;
    overlay.paintFrame(wnd_dc);
    try std.testing.expect(!overlay.last_frame_buffered);
}

test "banner overlay: a link's underline is dotted at rest and solid on hover" {
    const hinst = w32.GetModuleHandleW(null) orelse return error.SkipZigTest;
    registerClassOnce(hinst) catch return error.SkipZigTest;

    const owner = w32.CreateWindowExW(
        w32.WS_EX_LAYERED | w32.WS_EX_NOACTIVATE | w32.WS_EX_TOOLWINDOW,
        WINDOW_CLASS_NAME,
        std.unicode.utf8ToUtf16LeStringLiteral(""),
        w32.WS_POPUP,
        0,
        300,
        600,
        120,
        null,
        null,
        hinst,
        null,
    ) orelse return error.SkipZigTest;
    defer _ = w32.DestroyWindow(owner);
    _ = w32.SetLayeredWindowAttributes(owner, 0, 0, w32.LWA_ALPHA);
    _ = w32.ShowWindow(owner, w32.SW_SHOWNOACTIVATE);

    const overlay = BannerOverlay.create(std.testing.allocator, null, owner, hinst) catch
        return error.SkipZigTest;
    defer overlay.destroy();
    _ = w32.SetLayeredWindowAttributes(overlay.hwnd, 0, 0, w32.LWA_ALPHA);
    overlay.alpha_set = true;

    // ALL CAPS label: no descender can drop glyph ink onto the underline row
    // and make a dotted rule score as a solid one.
    overlay.setText("[LINKLINKLINK](https://example.com/pr/1)");

    for ([_]f32{ 1.0, 1.25, 1.5, 2.0 }) |scale| {
        overlay.inset = @intFromFloat(80.0 * scale);
        overlay.updatePosition(scale);

        var client: w32.RECT = undefined;
        if (w32.GetClientRect(overlay.hwnd, &client) == 0) return error.SkipZigTest;
        const w = @max(client.right - client.left, 1);
        const h = @max(client.bottom - client.top, 1);

        // A top-down 32bpp DIB to paint into, so the pixels can be counted
        // directly (the same shape `buildCardSurface` uses).
        var bmi = std.mem.zeroes(w32.BITMAPINFO);
        bmi.bmiHeader.biSize = @sizeOf(w32.BITMAPINFOHEADER);
        bmi.bmiHeader.biWidth = w;
        bmi.bmiHeader.biHeight = -@as(i32, h);
        bmi.bmiHeader.biPlanes = 1;
        bmi.bmiHeader.biBitCount = 32;

        const wnd_dc = w32.GetDC(overlay.hwnd) orelse return error.SkipZigTest;
        defer _ = w32.ReleaseDC(overlay.hwnd, wnd_dc);
        const mem_dc = w32.CreateCompatibleDC(wnd_dc) orelse return error.SkipZigTest;
        defer _ = w32.DeleteDC(mem_dc);
        var bits: ?*anyopaque = null;
        const bmp = w32.CreateDIBSection(mem_dc, &bmi, w32.DIB_RGB_COLORS, &bits, null, 0) orelse
            return error.SkipZigTest;
        defer _ = w32.DeleteObject(bmp);
        _ = w32.SelectObject(mem_dc, bmp);
        const pixels = @as([*]u32, @ptrCast(@alignCast(bits orelse return error.SkipZigTest)));
        const count: usize = @intCast(w * h);

        // Ink on the underline row, plus that row's span. The underline is
        // the BOTTOM-most row carrying link-colored pixels: it sits at the
        // foot of the text box, under every capital glyph.
        const Rule = struct { ink: i32, span: i32 };
        const measure = struct {
            fn run(px: []const u32, width: i32, height: i32) ?Rule {
                var y: i32 = height - 1;
                while (y >= 0) : (y -= 1) {
                    var ink: i32 = 0;
                    var lo: i32 = -1;
                    var hi: i32 = -1;
                    var x: i32 = 0;
                    while (x < width) : (x += 1) {
                        const p = px[@intCast(y * width + x)];
                        const r: i32 = @intCast((p >> 16) & 0xFF);
                        const b: i32 = @intCast(p & 0xFF);
                        // link_fg is a blue; the card wash is near-neutral.
                        if (b - r > 40) {
                            ink += 1;
                            if (lo < 0) lo = x;
                            hi = x;
                        }
                    }
                    if (ink > 0) return .{ .ink = ink, .span = hi - lo + 1 };
                }
                return null;
            }
        }.run;

        overlay.hover_link = null;
        overlay.paint(mem_dc);
        const rest = measure(pixels[0..count], w, h) orelse return error.SkipZigTest;

        // The paint above rebuilt the hit rects, so the link's identity
        // pointer is available now — the same value `updateLinkHover` stores.
        try std.testing.expect(overlay.links.items.len > 0);
        overlay.hover_link = overlay.links.items[0].url.ptr;
        overlay.paint(mem_dc);
        const hot = measure(pixels[0..count], w, h) orelse return error.SkipZigTest;
        overlay.hover_link = null;

        // Hovered: SOLID — every pixel from the run's first to its last.
        try std.testing.expect(hot.span > @as(i32, @intFromFloat(20.0 * scale)));
        try std.testing.expectEqual(hot.span, hot.ink);

        // At rest: the SAME rule in the same place — but dots are phased on
        // the client x (so the fragments of one link line up), which means
        // the first and last dot need not fall exactly on the run's ends. It
        // is short by less than one period, never more.
        const period = banner_layout.linkUnderline(0, 20, scale).period;
        try std.testing.expect(rest.span <= hot.span);
        try std.testing.expect(rest.span >= hot.span - period);
        // ...and it is DOTTED: 1 on, 2 off, so roughly a third of the span.
        try std.testing.expect(rest.ink > 0);
        try std.testing.expect(rest.ink <= @divTrunc(hot.span * 3, 5));
        try std.testing.expect(hot.ink > rest.ink);
    }
}

// T571: the chevron's hovered FILL, proved by arithmetic rather than by a
// photograph of a desktop.
//
// `pane-banner.ps1` 6f3 can photograph the hovered chevron today — T282/T845
// moved the capture onto the app's own GUI-thread stack, so the posted
// WM_MOUSELEAVE can no longer be drained between the move and the paint — but
// what that section is really checking is a rule about colors and a rounded
// region, and neither needs a window manager to be true. Before T845 the same
// section spent months printing `SKIP T209 chevron fill` on every run, because
// on a background test desktop there is no real pointer to hold a hover with.
//
// So the rule gets an oracle in this lane too, the one T165 built for the link
// underline: paint the identical overlay twice into a memory DC with only
// `hover_chevron` different, and read the two frames. No pointer, no desktop,
// no timing. The three things asserted are the three the user's report asked
// for ("why doesn't the chevron in the banner have a similar hover?") — a fill
// that is NOT there at rest, that is lit off the CARD's own color, and whose
// corner is rounded away.
//
// Its negative control is `icon_button.T204_NEUTERED`: flip that to `true` and
// `lightsFill(.chevron_up)` answers false, the chevron paints no fill at all,
// and the hover assertion below must go red.
test "banner overlay: the chevron's fill lights on hover and is rounded" {
    const hinst = w32.GetModuleHandleW(null) orelse return error.SkipZigTest;
    registerClassOnce(hinst) catch return error.SkipZigTest;

    const owner = w32.CreateWindowExW(
        w32.WS_EX_LAYERED | w32.WS_EX_NOACTIVATE | w32.WS_EX_TOOLWINDOW,
        WINDOW_CLASS_NAME,
        std.unicode.utf8ToUtf16LeStringLiteral(""),
        w32.WS_POPUP,
        0,
        300,
        600,
        120,
        null,
        null,
        hinst,
        null,
    ) orelse return error.SkipZigTest;
    defer _ = w32.DestroyWindow(owner);
    _ = w32.SetLayeredWindowAttributes(owner, 0, 0, w32.LWA_ALPHA);
    _ = w32.ShowWindow(owner, w32.SW_SHOWNOACTIVATE);

    const overlay = BannerOverlay.create(std.testing.allocator, null, owner, hinst) catch
        return error.SkipZigTest;
    defer overlay.destroy();
    _ = w32.SetLayeredWindowAttributes(overlay.hwnd, 0, 0, w32.LWA_ALPHA);
    overlay.alpha_set = true;

    // Multi-line: only a collapsible banner HAS a chevron, so a single-line
    // text would make every assertion below vacuous.
    overlay.setText("chev1\nchev2\nchev3");
    try std.testing.expect(overlay.collapsible);

    for ([_]f32{ 1.0, 1.25, 1.5, 2.0 }) |scale| {
        overlay.inset = @intFromFloat(80.0 * scale);
        overlay.updatePosition(scale);

        var client: w32.RECT = undefined;
        if (w32.GetClientRect(overlay.hwnd, &client) == 0) return error.SkipZigTest;
        const w = @max(client.right - client.left, 1);
        const h = @max(client.bottom - client.top, 1);

        // Top-down 32bpp, so a pixel is one index rather than a row flip.
        var bmi = std.mem.zeroes(w32.BITMAPINFO);
        bmi.bmiHeader.biSize = @sizeOf(w32.BITMAPINFOHEADER);
        bmi.bmiHeader.biWidth = w;
        bmi.bmiHeader.biHeight = -@as(i32, h);
        bmi.bmiHeader.biPlanes = 1;
        bmi.bmiHeader.biBitCount = 32;

        const wnd_dc = w32.GetDC(overlay.hwnd) orelse return error.SkipZigTest;
        defer _ = w32.ReleaseDC(overlay.hwnd, wnd_dc);
        const mem_dc = w32.CreateCompatibleDC(wnd_dc) orelse return error.SkipZigTest;
        defer _ = w32.DeleteDC(mem_dc);
        var bits: ?*anyopaque = null;
        const bmp = w32.CreateDIBSection(mem_dc, &bmi, w32.DIB_RGB_COLORS, &bits, null, 0) orelse
            return error.SkipZigTest;
        defer _ = w32.DeleteObject(bmp);
        _ = w32.SelectObject(mem_dc, bmp);
        const pixels = @as([*]u32, @ptrCast(@alignCast(bits orelse return error.SkipZigTest)));

        // The same two probes 6f3 takes, from the same geometry the paint uses:
        // the fill's top edge at its horizontal center (lit), and the corner
        // pixel the rounding cuts away (never lit). Asking `fillRegion` rather
        // than re-deriving the inset is the point — a test that recomputed the
        // geometry could agree with itself while disagreeing with the paint.
        const ib = icon_button.Metrics.init(overlay.scale);
        const f = icon_button.fillRegion(ib, overlay.chevronBox(client.right));
        const edge_x = @divTrunc(f.left + f.right, 2);
        const edge_y = f.top + 1;
        // A witness well away from the button, on the same row: the card's own
        // surface, which the chevron's hover has no business touching.
        const far_x = @divTrunc(f.left, 2);
        if (f.left <= 2 or edge_x >= w or edge_y < 0 or edge_y >= h) return error.SkipZigTest;

        const at = struct {
            fn run(px: [*]const u32, width: i32, x: i32, y: i32) i32 {
                return @intCast((px[@intCast(y * width + x)] >> 16) & 0xFF);
            }
        }.run;

        overlay.hover_chevron = false;
        overlay.paint(mem_dc);
        const rest_edge = at(pixels, w, edge_x, edge_y);
        const rest_corner = at(pixels, w, f.left, f.top);
        const rest_far = at(pixels, w, far_x, edge_y);

        overlay.hover_chevron = true;
        overlay.paint(mem_dc);
        const hot_edge = at(pixels, w, edge_x, edge_y);
        const hot_corner = at(pixels, w, f.left, f.top);
        const hot_far = at(pixels, w, far_x, edge_y);
        overlay.hover_chevron = false;

        // Lit off the CARD's fill, not the pane background — the whole reason
        // `paintChevron` shades `card.fillColor` and not `pane_bg_rgb`. The
        // expected value is exact because a `FillRgn` with a solid brush is,
        // so this pins the color rather than merely noticing a change.
        const base = card.fillColor(overlay.pane_bg_rgb);
        const delta = icon_button.fillDelta(.hover, !color_math.isLight(overlay.pane_bg_rgb));
        try std.testing.expectEqual(
            @as(i32, icon_button.shadeChannel(base.r, delta)),
            hot_edge,
        );

        // ...and it was NOT there at rest. Signed by the same rule the paint
        // uses, so a light theme (which darkens on hover) reads correctly
        // instead of needing the assertion inverted by hand.
        if (delta > 0) {
            try std.testing.expect(hot_edge >= rest_edge + 6);
        } else {
            try std.testing.expect(hot_edge <= rest_edge - 6);
        }

        // ROUNDED: the corner pixel is outside the region, so the hover leaves
        // it exactly as it was while the edge beside it moved. Stated as an
        // equality rather than as "the corner is darker" — that is the version
        // a square fill cannot pass by accident.
        try std.testing.expectEqual(rest_corner, hot_corner);
        try std.testing.expect(@abs(hot_edge - hot_corner) > 4);

        // And the fill is the CHEVRON's: nothing else on that row changed.
        try std.testing.expectEqual(rest_far, hot_far);
    }
}
