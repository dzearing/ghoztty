//! Pure layout math for the sticky pane banner (T101/T123). Two jobs:
//!
//! - How much of a pane's layout slot the banner reserves ABOVE the
//!   terminal surface. The window layout shrinks/offsets the terminal
//!   HWND by this inset so the grid genuinely starts below the strip (Mac
//!   VStack parity — the banner sits above the terminal, never over it).
//! - How a table's columns divide the width the PANE has (T123), so the
//!   banner reflows live with the pane instead of wrapping at a fixed cap,
//!   plus the tail-truncation and UTF-16 break math that keeps one long
//!   cell from blowing up the banner height or overflowing its column.
//!
//! Unit tested in every app-runtime lane (the hero_math/dim_math pattern).

const std = @import("std");
const hero_math = @import("hero_math.zig");
const type_ramp = @import("type_ramp.zig");
const resize_paint = @import("resize_paint.zig");

// ---------------------------------------------------------------------
// Type (T583)
// ---------------------------------------------------------------------
//
// The banner used to carry its own base size — a flat 15 px, the last
// survivor of the seven `px(15, scale)` copies T310 counted and T313
// retired everywhere else. That left the surface directly above the
// terminal, the most-looked-at text in the app, set one step off every
// dialog: open the banner editor over a banner and the editor's text and
// the banner's text were different sizes.
//
// So the banner's body IS `type_ramp.body`, and its line box IS the ramp's
// line box. The numbers live here rather than in `BannerOverlay` because
// they are geometry — `banner_layout` is the module every other banner
// measurement is asserted in, in every app-runtime lane.

/// The banner's body text, in DIP. Markdown `code` spans keep Consolas at
/// this same size — a deliberate face choice, like the Activity Monitor's
/// numeric columns — but nothing in a banner is set at a size the ramp does
/// not name.
pub const body_dip: f32 = type_ramp.body_dip;

/// One line of banner body text, in DIP: the ramp's line box, so a banner
/// line and a dialog label row breathe the same amount.
pub const line_dip: f32 = type_ramp.body_dip + type_ramp.leading_dip;

/// The banner's markdown HEADING scale, in DIP, for level 1–6.
///
/// A banner renders markdown and markdown has six heading levels, while the
/// ramp has three sizes and says so on purpose ("the divergence bought three
/// sizes, not a licence to invent more"). The scale is therefore ANCHORED to
/// the ramp rather than declared a second one: `h1` is `subtitle`, `h6` is
/// `body`, and the four in between step evenly across that span. Six steps,
/// zero new numbers — the banner's headings move when the ramp moves, which a
/// second named ramp would not do, and which is the whole reason this task
/// existed.
///
/// Reasoning recorded in `docs/design/win32-design-system.md` §2.4.
pub fn headingDip(level: usize) f32 {
    const clamped = std.math.clamp(level, 1, 6);
    const steps: f32 = @floatFromInt(clamped - 1);
    return type_ramp.subtitle_dip -
        steps * (type_ramp.subtitle_dip - type_ramp.body_dip) / 5.0;
}

/// Height reserved above the terminal for a banner strip of `strip_h` px
/// in a pane slot `slot_h` px tall. The full strip height when it fits;
/// in degenerate short panes the reservation is capped at 3/4 of the slot
/// so the terminal always keeps at least a quarter (the strip overlay
/// bottom-clips its content instead of squeezing the grid to nothing).
pub fn clampInset(strip_h: i32, slot_h: i32) i32 {
    if (strip_h <= 0 or slot_h <= 0) return 0;
    return @min(strip_h, @divTrunc(slot_h * 3, 4));
}

/// The band reserved above a pane's terminal for a strip `strip_h` px tall
/// whose grid rows are `cell_h` px (T2707, Mac `rowAligned` db09fe480): the
/// terminal starts on a WHOLE row under the card, never part of one. The grid
/// fills from the top, so a band that took part of a row moved the last row,
/// and text resting on the pane's bottom line (a prompt, an agent's input box)
/// sat a few px lower or higher with every banner height. A band that is a
/// whole number of rows leaves the last row exactly where it is with no banner.
///
/// Rounded UP, so the card is never cut; the extra (under one row) is pane
/// background below the card. Clamped as `clampInset` does, rounded DOWN to a
/// whole row inside that cap when one fits. `cell_h` <= 0 (no grid measured
/// yet) leaves the plain clamp.
pub fn reserveInset(strip_h: i32, slot_h: i32, cell_h: i32) i32 {
    const plain = clampInset(strip_h, slot_h);
    if (plain <= 0 or cell_h <= 0) return plain;
    const aligned = rowAligned(strip_h, cell_h);
    const cap = @divTrunc(slot_h * 3, 4);
    if (aligned <= cap) return aligned;
    const fit = @divTrunc(cap, cell_h) * cell_h;
    return if (fit > 0) fit else plain;
}

/// `h` rounded up to a whole number of `cell_h` rows (T2707). `cell_h` <= 0
/// or `h` <= 0 leaves `h`.
pub fn rowAligned(h: i32, cell_h: i32) i32 {
    if (h <= 0 or cell_h <= 0) return h;
    return @divTrunc(h + cell_h - 1, cell_h) * cell_h;
}

/// How far the layout moves a pane's window down for a banner band `inset`
/// px tall (T2566). The whole band, except when the window spans its slot
/// and carves the band off its own top - the composition path, where the
/// banner is to live inside the pane's picture.
pub fn windowOffset(inset: i32, spans_band: bool) i32 {
    return if (spans_band) 0 else @max(inset, 0);
}

/// How a banner strip's columns change when it moves from
/// `[cur_left, cur_right)` to `[new_left, new_right)` (screen x; T2642).
pub const StripChange = enum { same, gains, loses };

/// The layout pass orders its popups and its GDI divider bands by this
/// (T2642): the compositor can show a popup's new rect a frame away from a
/// band painted in the same pass, either side. A strip that GAINS a column is
/// placed after the bands, or it covers the bar where it still stands; one
/// that only LOSES columns is placed before them and composed before they are
/// painted, or the bar just moved under its old rect is covered (T2414).
pub fn stripChange(cur_left: i32, cur_right: i32, new_left: i32, new_right: i32) StripChange {
    if (new_left < cur_left or new_right > cur_right) return .gains;
    if (new_left > cur_left or new_right < cur_right) return .loses;
    return .same;
}

/// Whether the banner draws as a visual in the pane's composition tree
/// (T2559) rather than as the popup. The tree needs a published composition
/// tree and a window that spans the band (T2566), and one more thing (T2749):
/// the pane's window must not be hidden under a card opening out of its strip.
/// That opening keeps the pane hidden for the whole glide while the strip face
/// draws the card (T2458), and a visual in a hidden window's tree is hidden
/// with it - so the banner popped in only when the glide landed, the user's
/// 2026-11-03 report (T2661) back on the composition path. The popup comes out
/// with the card, cut to it, so the opening rides the popup and the banner
/// goes back into the tree the moment the pane shows. A card folding into its
/// strip under its carried frame hides its pane the same way (T2674).
pub fn wantsVisual(tree: bool, band: u32, carried_hidden: bool) bool {
    return tree and band > 0 and !carried_hidden;
}

test "wantsVisual: the banner lives in the pane's tree when it can (T2559)" {
    try std.testing.expect(wantsVisual(true, 40, false));
    // No tree (no GL/D3D interop) or no band in the window: the popup.
    try std.testing.expect(!wantsVisual(false, 40, false));
    try std.testing.expect(!wantsVisual(true, 0, false));
}

/// Whether a pane's live window is hidden under the strip face that carries
/// its card through a glide, so its banner rides the card on its popup
/// instead of hiding with the window: a card opening out of its strip from
/// the moment its frame is asked for (T2458, T2661), or one folding into it
/// once its face draws the frame it carries (T2457, T2674). `armed` is a
/// frame asked for or in hand, `ready` one in hand.
pub fn faceCarried(unfold: bool, armed: bool, ready: bool, face_carrying: bool) bool {
    if (unfold) return armed;
    return ready and face_carrying;
}

test "faceCarried: an opening card carries from the first frame asked (T2661)" {
    try std.testing.expect(faceCarried(true, true, false, false));
    try std.testing.expect(faceCarried(true, true, true, true));
    // Not armed: no glide carries it.
    try std.testing.expect(!faceCarried(true, false, false, false));
}

test "faceCarried: a folding card carries once its face draws its frame (T2674)" {
    try std.testing.expect(faceCarried(false, true, true, true));
    // Frame asked, not in hand: the live pane is still on show.
    try std.testing.expect(!faceCarried(false, true, false, false));
    // Frame in hand, face not up yet: the live pane is still on show.
    try std.testing.expect(!faceCarried(false, true, true, false));
    // No glide at all.
    try std.testing.expect(!faceCarried(false, false, false, false));
}

test "wantsVisual: a card opening out of its strip rides the popup (T2749)" {
    // Its pane is hidden for the glide; the tree's visual would be too.
    try std.testing.expect(!wantsVisual(true, 40, true));
    // Landed: the pane shows again, and the banner goes back into the tree.
    try std.testing.expect(wantsVisual(true, 40, false));
}

/// The band a pane's grid sits below INSIDE its own window (T2566): the
/// inset when the window spans it, 0 when the layout moved the window down
/// instead. `windowOffset` + `gridBand` is always the inset.
pub fn gridBand(inset: i32, spans_band: bool) u32 {
    return if (spans_band) @intCast(@max(inset, 0)) else 0;
}

/// The grid's height under a band: `resize_paint.gridHeight` (T2566), which
/// the renderer shares.
pub const gridHeight = resize_paint.gridHeight;

/// A window-client y as the grid reads it (T2567): the grid starts `band` px
/// below the window's top, so every point the core is told about moves up by
/// the band. A point above the band comes out negative, which is what a drag
/// held past the top of a knob-off window already reports.
pub fn gridY(client_y: i32, band: u32) i32 {
    return client_y - @as(i32, @intCast(band));
}

/// A grid y back in window-client space (T2567): the inverse of `gridY`, for
/// anything the grid measures that is then placed on screen (IME window,
/// keyboard context menu, link preview).
pub fn clientY(grid_y: i32, band: u32) i32 {
    return grid_y + @as(i32, @intCast(band));
}

/// The top of a pane window's grid, in whatever frame `top`/`bottom` (the
/// window's own edges) are measured in (T2568): `band` px down, never past
/// the one row `gridHeight` always leaves. Every overlay glued to the grid
/// (scrollbar, bell frame, key pill, badge) is placed off this edge, so a
/// window spanning the band puts them where the moved window had them.
pub fn gridTop(top: i32, bottom: i32, band: u32) i32 {
    const h: u32 = @intCast(@max(bottom - top, 0));
    if (h == 0) return top;
    return top + @as(i32, @intCast(h - gridHeight(h, band)));
}

/// Total height of the banner BAND for a card `card_h` px tall that floats
/// `margin` px inside it (T131). The margin counts on the top AND the
/// bottom, so the terminal content below the band always starts a breath
/// under the card instead of hard against it — Mac parity, where the card's
/// bottom margin is part of the measured banner height that pads the
/// terminal down.
/// The identity of the strip's rounded-corner window region (T1851): its
/// size and corner diameter, or 0 for no region (a square corner). Equal keys
/// mean the region in place is already the right one. Set ahead of a resize
/// and again after it (T2400), the second call must find the first's key.
pub fn cornerRegionKey(w: i32, h: i32, d: i32) u64 {
    if (d <= 0) return 0;
    return (@as(u64, @intCast(@max(w, 0))) << 40) |
        (@as(u64, @intCast(@max(h, 0))) << 16) | @as(u64, @intCast(@min(d, 0xFFFF)));
}

/// The columns of a pane's banner strip that are on show (T2661), in the
/// strip's own coordinates (0 = the pane's left edge).
pub const Span = struct {
    left: i32,
    right: i32,

    pub fn isWhole(s: Span, w: i32) bool {
        return s.left <= 0 and s.right >= w;
    }
};

/// What clips a banner strip of width `w` sitting in the band above its pane
/// (T2661): `view`, the part of the pane its window does not clip (null: all
/// of it; `top` > 0 means the pane's top runs above the window, and the band
/// above it with it), and `card`, the columns of the pane its card shows
/// mid-slide (null: all of them). Null when none of the strip is on show.
///
/// A pane unfolding out of its strip is held at its full size, rides the
/// card's far edge and is cut to the card, and past a window edge is cut by
/// the window too. Its banner used to HIDE for every such frame (T2227), so a
/// blade dragged back out came back without it and the banner popped in when
/// the glide landed. Cut to the same columns, it comes out with the pane.
pub const ViewPart = struct { left: i32, top: i32, right: i32 };
pub fn stripSpan(w: i32, view: ?ViewPart, card: ?Span) ?Span {
    if (w <= 0) return null;
    var s: Span = .{ .left = 0, .right = w };
    if (view) |v| {
        if (v.top > 0) return null;
        s.left = @max(s.left, v.left);
        s.right = @min(s.right, v.right);
    }
    if (card) |c| {
        s.left = @max(s.left, c.left);
        s.right = @min(s.right, c.right);
    }
    if (s.right <= s.left) return null;
    return s;
}

/// The cut a moving strip holds while its popup goes from where it was to
/// where it is going (T2857): the columns both its old and its new cut show,
/// in window-relative coordinates. A region and a move cannot be applied in
/// one call, so for the moment between them the popup shows one cut at the
/// other place. The old cut at the old place and the new cut at the new place
/// each lie in the window; their overlap lies in it at EITHER place. The new
/// cut applied first instead showed, mid-unfold, the wider span at the old
/// spot further right - past the window's edge for as long as a starved app
/// thread took to reach the move. Empty (`left == right`) when they share no
/// column: the strip shows nothing for that moment, never something outside.
pub fn interimSpan(old: Span, new: Span) Span {
    const left = @max(old.left, new.left);
    const right = @min(old.right, new.right);
    if (right <= left) return .{ .left = 0, .right = 0 };
    return .{ .left = left, .right = right };
}

test "interim span: an unfolding strip widens only after its move (T2857)" {
    // A 320-wide strip sliding left past the window's right edge: it showed
    // 120 columns, the step shows 200. At the old place 200 would overhang
    // by 80; the interim keeps the 120 both share.
    const s = interimSpan(.{ .left = 0, .right = 120 }, .{ .left = 0, .right = 200 });
    try std.testing.expectEqual(@as(i32, 0), s.left);
    try std.testing.expectEqual(@as(i32, 120), s.right);
    // Folding (sliding right) narrows: the new, narrower cut is the overlap.
    const f = interimSpan(.{ .left = 0, .right = 200 }, .{ .left = 0, .right = 120 });
    try std.testing.expectEqual(@as(i32, 120), f.right);
    // A card cut on the left as well.
    const c = interimSpan(.{ .left = 280, .right = 400 }, .{ .left = 200, .right = 380 });
    try std.testing.expectEqual(@as(i32, 280), c.left);
    try std.testing.expectEqual(@as(i32, 380), c.right);
}

test "interim span: no shared column shows nothing, never a stray column (T2857)" {
    const s = interimSpan(.{ .left = 0, .right = 50 }, .{ .left = 100, .right = 300 });
    try std.testing.expectEqual(s.left, s.right);
    try std.testing.expect(!s.isWhole(320));
}

/// The strip's window-region key (T1851, T2661): the corner key while the
/// whole strip shows - 0, no region, for a square one - and a key that also
/// names the span while only part of it does.
pub fn stripRegionKey(w: i32, h: i32, d: i32, span: Span) u64 {
    if (span.isWhole(w)) return cornerRegionKey(w, h, d);
    var hasher = std.hash.Wyhash.init(0x2661);
    std.hash.autoHash(&hasher, .{ w, h, d, span.left, span.right });
    return hasher.final() | 1;
}

test "strip span: a pane wholly in view shows the whole strip" {
    const s = stripSpan(400, null, null).?;
    try std.testing.expect(s.isWhole(400));
    try std.testing.expectEqual(@as(?Span, null), stripSpan(0, null, null));
}

test "strip span: an unfolding pane's banner is cut to its card, not hidden (T2661)" {
    // Held at 400 wide, riding the card's far edge: only the card's 120
    // columns on the right show.
    const s = stripSpan(400, null, .{ .left = 280, .right = 400 }).?;
    try std.testing.expectEqual(@as(i32, 280), s.left);
    try std.testing.expectEqual(@as(i32, 400), s.right);
    try std.testing.expect(!s.isWhole(400));
    // Past the window's right edge as well: both cuts apply.
    const t = stripSpan(400, .{ .left = 0, .top = 0, .right = 350 }, .{ .left = 280, .right = 400 }).?;
    try std.testing.expectEqual(@as(i32, 280), t.left);
    try std.testing.expectEqual(@as(i32, 350), t.right);
}

test "strip span: nothing on show hides the strip" {
    // The card and the window's view do not meet.
    try std.testing.expectEqual(@as(?Span, null), stripSpan(400, .{ .left = 0, .top = 0, .right = 100 }, .{ .left = 200, .right = 400 }));
    // An empty card.
    try std.testing.expectEqual(@as(?Span, null), stripSpan(400, null, .{ .left = 50, .right = 50 }));
    // The pane's top runs above the window: the band above it is gone.
    try std.testing.expectEqual(@as(?Span, null), stripSpan(400, .{ .left = 0, .top = 4, .right = 400 }, null));
}

test "strip region key: whole strips keep the corner key, cut ones name their span" {
    const whole: Span = .{ .left = 0, .right = 400 };
    try std.testing.expectEqual(cornerRegionKey(400, 40, 12), stripRegionKey(400, 40, 12, whole));
    try std.testing.expectEqual(@as(u64, 0), stripRegionKey(400, 40, 0, whole));
    const a = stripRegionKey(400, 40, 0, .{ .left = 280, .right = 400 });
    try std.testing.expect(a != 0);
    try std.testing.expect(a != stripRegionKey(400, 40, 0, .{ .left = 270, .right = 400 }));
    try std.testing.expect(a != cornerRegionKey(400, 40, 0));
}

test "corner region key: size and diameter identify it, a square corner is none" {
    try std.testing.expectEqual(@as(u64, 0), cornerRegionKey(400, 40, 0));
    const a = cornerRegionKey(400, 40, 12);
    try std.testing.expect(a != 0);
    try std.testing.expectEqual(a, cornerRegionKey(400, 40, 12));
    // A widening strip (a divider drag) is a new region every tick.
    try std.testing.expect(cornerRegionKey(406, 40, 12) != a);
    try std.testing.expect(cornerRegionKey(400, 41, 12) != a);
    try std.testing.expect(cornerRegionKey(400, 40, 13) != a);
}

pub fn bandHeight(card_h: i32, margin: i32) i32 {
    if (card_h <= 0) return 0;
    return card_h + @max(margin, 0) * 2;
}

/// A table cell's fallback max width before the pane width is known
/// (Mac `maxCellWidth`). Only used on a measuring pass that runs before
/// any layout pass has fed a pane width down; every real paint sizes
/// columns from the pane instead (T123).
pub const FALLBACK_CELL_W: f32 = 360.0;

/// Max display lines a wrapped run may occupy before it tail-truncates
/// with an ellipsis (Mac `maxCellWrapLines`), so one nasty cell — or one
/// nasty paragraph, heading or list row (T377) — cannot blow up the
/// banner height at a skinny pane width. ONE number for all of them on
/// purpose: a list row and a table cell wrapping by different rules is
/// the same class of defect as not wrapping at all.
pub const MAX_CELL_LINES: usize = 3;

/// Clear space the design system requires between two painted elements
/// (win32-design-system.md: "nothing touches anything", >= 4 DIP),
/// unscaled. The gap between the content column and the reserved chevron
/// column below.
pub const CHEVRON_GAP: f32 = 4.0;

/// Width available to banner CONTENT inside the card, with the collapse
/// chevron's column reserved (T377).
///
/// Content starts `inner` px in from the band's left edge (the card's
/// margin plus its padding) and, with no chevron, stops the same `inner`
/// in from the right. When the banner is collapsible the chevron button
/// sits in the card's top-right corner — a `chevron_side` px square whose
/// right edge is `margin` px from the band edge — and the whole strip it
/// occupies belongs to it: content stops `gap` px short of the chevron's
/// left edge, for EVERY block, so no paragraph, heading, list row or
/// table cell can ever paint under it (user, 2026-08-04: "the whole right
/// side should be dedicated to the chevron column so that text never
/// overlaps the chevron").
///
/// The reservation applies to the whole content column, not just the
/// first line: reserving only the chevron's own row would make the
/// content width depend on which line you are on, which no wrap pass can
/// act on and no test can pin.
///
/// Never returns less than 1 — a pane squeezed narrower than its own
/// chrome still has to lay out rather than divide by zero.
pub fn contentWidth(
    client_w: i32,
    inner: i32,
    margin: i32,
    chevron_side: i32,
    gap: i32,
) i32 {
    const plain = client_w - inner;
    const right = if (chevron_side > 0)
        @min(plain, client_w - margin - chevron_side - @max(gap, 0))
    else
        plain;
    return @max(right - inner, 1);
}

/// How long a collapse/expand takes, in ms — Mac's
/// `withAnimation(.easeInOut(duration: 0.18))` in
/// `SurfacePaneBanner.toggleCollapsed` (T149).
///
/// Only the CARD animates. The band this module's `bandHeight` reserves —
/// and therefore the terminal grid below it — moves to the settled height
/// in ONE step per toggle, because a terminal that tracked the animation
/// would reflow its grid eleven times per click. Mac reaches the same
/// place from the other side: it drives its inset off a hidden,
/// animation-free copy of the banner content so the Metal surface never
/// chases intermediate frames.
pub const COLLAPSE_MS: f32 = 180.0;

/// Frame interval of the collapse animation's timer, ms (~60Hz) — the same
/// heartbeat the hero slide and the scrollbar fade already run on.
pub const COLLAPSE_TICK_MS: u32 = 16;

/// The card height to PAINT at linear progress `linear` (0→1) of a
/// collapse or expand that started the card at `from` px and settles it at
/// `to` px. The easing is applied here rather than by the caller, so the
/// curve has one home and one test.
///
/// Endpoints are exact in both directions (a card that stops one pixel
/// short of its settled height leaves a seam against the terminal), and
/// the eased value never leaves `[from, to]`, so the card cannot overshoot
/// past the band the layout already reserved.
pub fn collapseHeight(from: i32, to: i32, linear: f32) i32 {
    const p = hero_math.easeInOutCubic(linear);
    if (p <= 0.0) return from;
    if (p >= 1.0) return to;
    const f: f32 = @floatFromInt(from);
    const t: f32 = @floatFromInt(to);
    return @intFromFloat(@round(f + (t - f) * p));
}

/// The opacity (0–255) the banner BODY — everything below the first line —
/// is painted at during a collapse or expand (T677).
///
/// Mac's `SurfacePaneBanner` puts the body behind an `if !collapsed`, so
/// SwiftUI gives it the default insertion/removal transition — an opacity
/// fade — running under the same `easeInOut(0.18)` as the card height. The
/// body therefore DISSOLVES while the card closes over it, rather than being
/// uncovered by a moving edge.
///
/// The direction comes from the heights, not from a flag: a card heading
/// somewhere shorter than it started is collapsing (the body fades OUT), one
/// heading taller is expanding (the body fades IN). That is the same source
/// of truth `collapseHeight` already reads, so the two cannot disagree about
/// which way a toggle is going — and a toggle with nowhere to go leaves the
/// body alone.
///
/// The curve is `collapseHeight`'s, so the text is exactly as far through its
/// fade as the card is through its travel.
pub fn collapseBodyAlpha(from: i32, to: i32, linear: f32) u8 {
    if (to == from) return 255;
    const p = std.math.clamp(hero_math.easeInOutCubic(linear), 0.0, 1.0);
    // Fraction of the body still showing: `p` of the way into an expand,
    // `1 - p` of the way into a collapse.
    const shown = if (to > from) p else 1.0 - p;
    return @intFromFloat(@round(shown * 255.0));
}

/// The hover affordance for a banner link (T165, Mac `BannerText`'s
/// `drawLinkUnderline`): a **dotted** rule at rest that becomes a **solid**
/// one while the pointer is over that link. Drawn by hand rather than left to
/// the font's own `lfUnderline`, because GDI has exactly one underline and it
/// is solid — so a link would either always look hovered or never look like a
/// link at all.
///
/// Geometry, all derived so it scales with the DPI instead of being tuned at
/// 1.0 and left wrong at 1.25:
///
/// - `y` is the rule's top, `thickness` px below the text box. Sitting the
///   rule INSIDE the line box (rather than under it) is what keeps a wrapped
///   link's rules evenly spaced and stops the last line's rule from painting
///   into the block gap.
/// - `dot`/`period` are the dotted pattern: a `dot`-wide mark every `period`
///   px. Round numbers of pixels on purpose — a fractional period beats
///   against the pixel grid and reads as an uneven, dirty line.
pub const LinkUnderline = struct {
    y: i32,
    thickness: i32,
    dot: i32,
    period: i32,
};

/// Underline metrics for text drawn at `text_y` with box height `text_h`.
pub fn linkUnderline(text_y: i32, text_h: i32, scale: f32) LinkUnderline {
    const thickness = @max(1, scaled(1.0, scale));
    const dot = thickness;
    // The rule hugs the bottom of the text box, one thickness of clear space
    // under the descenders.
    const y = text_y + @max(1, text_h - thickness);
    return .{
        .y = y,
        .thickness = thickness,
        .dot = dot,
        // 1 on, 2 off. Wider than a 1-on-1-off pattern, which at 1.0 renders
        // as a 50% grey line rather than as dots.
        .period = dot * 3,
    };
}

/// The overlay's own px rounding (`BannerOverlay.px`), repeated here so the
/// underline lands on the same pixel grid as everything else on the card.
fn scaled(v: f32, scale: f32) i32 {
    return @intFromFloat(@round(v * scale));
}

/// Size table columns to the width the pane can actually give them (T123,
/// the port of Mac's `columnWidths(natural:available:)`). `natural[i]` is
/// column i's single-line content width; results land in `out` (same
/// length). `col_gap` is the space between adjacent columns.
///
/// - Everything fits: each column gets its exact natural width, so a wide
///   pane is used instead of wrapping at a fixed cap.
/// - Overflow: max-min fair share. Narrow columns (the bold labels) keep
///   their natural width and hand their slack to the wider columns, which
///   split what is left — so each column wraps only at the width the pane
///   really has, and the banner can never act as a minimum pane width.
/// - Pane width not known yet (`available <= 0`): the old fixed cap, so
///   the first paint is never absurdly wide.
pub fn columnWidths(
    natural: []const f32,
    out: []f32,
    available: f32,
    col_gap: f32,
) void {
    const columns = @min(natural.len, out.len);
    if (columns == 0) return;

    // Budget for cell CONTENT: the inter-column gaps are not negotiable.
    const gaps = col_gap * @as(f32, @floatFromInt(columns - 1));
    const budget = available - gaps;

    if (budget <= 0) {
        if (available > 0) {
            // Known but tiny width: stay bounded (equal shares) so the
            // pane is never blocked from shrinking further.
            const share = @max(1.0, available / @as(f32, @floatFromInt(columns)));
            for (out[0..columns]) |*o| o.* = share;
        } else {
            for (0..columns) |i| out[i] = @min(natural[i], FALLBACK_CELL_W);
        }
        return;
    }

    var total: f32 = 0;
    for (natural[0..columns]) |n| total += n;
    if (total <= budget) {
        for (0..columns) |i| out[i] = natural[i];
        return;
    }

    // Max-min fair share, narrowest column first. A column that fits its
    // equal share of the remaining budget takes its natural width and
    // gives the slack to the wider columns still to be sized; the first
    // column that does not fit takes its share — and so does every
    // column after it, since all of them are at least as wide.
    for (out[0..columns]) |*o| o.* = -1; // -1 marks "not yet sized"
    var remaining = budget;
    var left: usize = columns;
    while (left > 0) {
        const share = remaining / @as(f32, @floatFromInt(left));
        var min_i: ?usize = null;
        for (0..columns) |i| {
            if (out[i] >= 0) continue;
            if (min_i == null or natural[i] < natural[min_i.?]) min_i = i;
        }
        const i = min_i orelse break;
        if (natural[i] > share) {
            // Everything unsized is at least this wide: all take the share.
            for (0..columns) |j| if (out[j] < 0) {
                out[j] = share;
            };
            return;
        }
        out[i] = natural[i];
        remaining -= natural[i];
        left -= 1;
    }
}

/// How many leading tokens of a wrapped line still fit once an ellipsis
/// `ell_w` px wide must sit at its end within `max_w` (T123 tail
/// truncation). Always allows at least the ellipsis itself (0 tokens).
pub fn fitWithEllipsis(widths: []const f32, ell_w: f32, max_w: f32) usize {
    var x: f32 = 0;
    for (widths, 0..) |w, i| {
        if (x + w + ell_w > max_w) return i;
        x += w;
    }
    return widths.len;
}

/// Byte length of the longest prefix of UTF-8 `text` that encodes at most
/// `units` UTF-16 code units — the bridge from what GDI counts (UTF-16)
/// back to the byte slices the banner tokens hold, so a mid-string break
/// can never land inside a codepoint or split a surrogate pair (T123).
pub fn utf16PrefixBytes(text: []const u8, units: usize) usize {
    if (units == 0) return 0;
    var it = std.unicode.Utf8Iterator{ .bytes = text, .i = 0 };
    var u: usize = 0;
    while (true) {
        const start = it.i;
        const cp = it.nextCodepoint() orelse return it.i;
        const need: usize = if (cp >= 0x10000) 2 else 1;
        if (u + need > units) return start;
        u += need;
        if (u == units) return it.i;
    }
}

// The metrics `BannerOverlay` feeds `contentWidth`, recomputed here the
// same way it does (`px` = round(v * scale)) so the reservation can be
// asserted at every scaling the design system requires.
const TestChrome = struct {
    inner: i32,
    margin: i32,
    chevron: i32,
    gap: i32,

    fn px(v: f32, scale: f32) i32 {
        return @intFromFloat(@round(v * scale));
    }

    fn init(scale: f32) TestChrome {
        return .{
            // card.MARGIN + card.PADDING, both 12 unscaled.
            .inner = px(12.0, scale) + px(12.0, scale),
            .margin = px(12.0, scale),
            // icon_button.Metrics.init(scale).target — 28 unscaled.
            .chevron = px(28.0, scale),
            .gap = px(CHEVRON_GAP, scale),
        };
    }
};

const TEST_SCALES = [_]f32{ 1.0, 1.25, 1.5, 2.0 };

fn scaledPx(v: f32, scale: f32) i32 {
    return @intFromFloat(@round(v * scale));
}

test "T583: the banner's body text is the ramp's body, at every scale" {
    try std.testing.expectEqual(type_ramp.body_dip, body_dip);
    for (TEST_SCALES) |s| {
        try std.testing.expectEqual(
            type_ramp.body(s).height,
            scaledPx(body_dip, s),
        );
    }
}

test "T583: a banner line is the ramp's line box, at every scale" {
    for (TEST_SCALES) |s| {
        try std.testing.expectEqual(
            type_ramp.lineBox(type_ramp.body(s), s),
            scaledPx(line_dip, s),
        );
        // A line box always clears the text it holds — the banner's own
        // restatement of the assertion the ramp makes about dialogs.
        try std.testing.expect(scaledPx(line_dip, s) > type_ramp.body(s).height);
    }
}

test "T583: the heading scale spans the ramp, h1 subtitle down to h6 body" {
    try std.testing.expectEqual(type_ramp.subtitle_dip, headingDip(1));
    try std.testing.expectEqual(type_ramp.body_dip, headingDip(6));

    // Six steps, monotonically decreasing, none outside the ramp's own span.
    // A heading bigger than the app's biggest text — or smaller than its
    // body — is the divergence the anchoring exists to make impossible.
    var prev = headingDip(1);
    for (2..7) |level| {
        const h = headingDip(level);
        try std.testing.expect(h < prev);
        try std.testing.expect(h >= type_ramp.body_dip);
        try std.testing.expect(h <= type_ramp.subtitle_dip);
        prev = h;
    }

    // Evenly stepped: every gap is the same, so the scale reads as one
    // progression rather than a list of tuned numbers.
    const step = headingDip(1) - headingDip(2);
    for (2..6) |level| {
        try std.testing.expectApproxEqAbs(
            step,
            headingDip(level) - headingDip(level + 1),
            0.0001,
        );
    }

    // Out-of-range levels clamp rather than run off the scale — markdown
    // has six, and a `#######` line must not produce a seventh size.
    try std.testing.expectEqual(headingDip(1), headingDip(0));
    try std.testing.expectEqual(headingDip(6), headingDip(9));
}

test "T583: headings order and stay on the ramp at every scale" {
    for (TEST_SCALES) |s| {
        try std.testing.expectEqual(
            type_ramp.subtitle(s).height,
            scaledPx(headingDip(1), s),
        );
        try std.testing.expectEqual(
            type_ramp.body(s).height,
            scaledPx(headingDip(6), s),
        );
        // The ordering must survive rounding at 1.25 — an inverted step is
        // exactly the defect the design system calls out.
        var prev = scaledPx(headingDip(1), s);
        for (2..7) |level| {
            const h = scaledPx(headingDip(level), s);
            try std.testing.expect(h <= prev);
            prev = h;
        }
        // And the smallest heading is never smaller than the body it sits over.
        try std.testing.expect(
            scaledPx(headingDip(6), s) >= scaledPx(body_dip, s),
        );
    }
}

test "contentWidth: no chevron — symmetric inner margins at every scale" {
    for (TEST_SCALES) |s| {
        const c = TestChrome.init(s);
        const w = 800;
        try std.testing.expectEqual(w - c.inner * 2, contentWidth(w, c.inner, c.margin, 0, c.gap));
    }
}

test "contentWidth: the chevron column is reserved, and never overlapped" {
    for (TEST_SCALES) |s| {
        const c = TestChrome.init(s);
        const w = 800;
        const got = contentWidth(w, c.inner, c.margin, c.chevron, c.gap);
        // The content column ends at least `gap` px left of the chevron's
        // painted left edge — the assertion the user's report reduces to.
        const chevron_left = w - c.margin - c.chevron;
        try std.testing.expect(c.inner + got + c.gap <= chevron_left);
        // ...and it is narrower than the un-reserved width, i.e. the
        // reservation actually engaged (28 + 4 > 12 padding at every scale).
        try std.testing.expect(got < w - c.inner * 2);
    }
}

test "contentWidth: reservation is exactly the chevron strip, no more" {
    // 1.0: inner 24, margin 12, chevron 28, gap 4.
    // right = min(800-24, 800-12-28-4) = 756; width = 756-24 = 732.
    try std.testing.expectEqual(@as(i32, 732), contentWidth(800, 24, 12, 28, 4));
    // 2.0: inner 48, margin 24, chevron 56, gap 8.
    // right = min(1600-48, 1600-24-56-8) = 1512; width = 1512-48 = 1464.
    try std.testing.expectEqual(@as(i32, 1464), contentWidth(1600, 48, 24, 56, 8));
}

test "contentWidth: a banner never blocks the pane from shrinking" {
    for (TEST_SCALES) |s| {
        const c = TestChrome.init(s);
        // Narrower than the chrome itself: still positive and finite.
        for ([_]i32{ 0, 1, 40, 80 }) |w| {
            const got = contentWidth(w, c.inner, c.margin, c.chevron, c.gap);
            try std.testing.expect(got >= 1);
        }
    }
}

test "contentWidth: a negative gap is treated as none, not as slack" {
    try std.testing.expectEqual(
        contentWidth(800, 24, 12, 28, 0),
        contentWidth(800, 24, 12, 28, -10),
    );
}

test "linkUnderline: the rule stays inside the text box at every scale" {
    for (TEST_SCALES) |s| {
        // A 20px base line at 1.0, scaled the way the overlay scales it.
        const h: i32 = @intFromFloat(@round(20.0 * s));
        const u = linkUnderline(100, h, s);
        // Below the text's top and not past its bottom: a rule that spilled
        // out of the box would paint into the block gap on the last wrapped
        // line and crowd the next line on every other one.
        try std.testing.expect(u.y > 100);
        try std.testing.expect(u.y + u.thickness <= 100 + h);
        try std.testing.expect(u.thickness >= 1);
    }
}

test "linkUnderline: the dotted pattern is whole pixels, and really dotted" {
    for (TEST_SCALES) |s| {
        const u = linkUnderline(0, 20, s);
        try std.testing.expect(u.dot >= 1);
        // Strictly more gap than mark, or it reads as a grey solid line.
        try std.testing.expect(u.period > u.dot * 2);
        // Exact at the scales the design system pins.
        try std.testing.expectEqual(u.dot * 3, u.period);
    }
    // 1.0 → 1px dots on a 3px period; 2.0 → 2px dots on a 6px period.
    try std.testing.expectEqual(@as(i32, 1), linkUnderline(0, 20, 1.0).dot);
    try std.testing.expectEqual(@as(i32, 3), linkUnderline(0, 20, 1.0).period);
    try std.testing.expectEqual(@as(i32, 2), linkUnderline(0, 40, 2.0).dot);
    try std.testing.expectEqual(@as(i32, 6), linkUnderline(0, 40, 2.0).period);
    // 1.25 and 1.5 round to a whole pixel rather than beating against the grid.
    try std.testing.expectEqual(@as(i32, 1), linkUnderline(0, 25, 1.25).dot);
    try std.testing.expectEqual(@as(i32, 2), linkUnderline(0, 30, 1.5).dot);
}

test "linkUnderline: a degenerate line height still yields a drawable rule" {
    for ([_]i32{ 0, 1, 2 }) |h| {
        const u = linkUnderline(7, h, 1.0);
        try std.testing.expect(u.thickness >= 1);
        try std.testing.expect(u.y >= 7);
    }
}

test "columnWidths: everything fits — exact natural widths, no cap" {
    // The T123 bug: 500 used to be clipped to 360 on a pane with room.
    var out: [2]f32 = undefined;
    columnWidths(&.{ 80, 500 }, &out, 900, 18);
    try std.testing.expectEqual(@as(f32, 80), out[0]);
    try std.testing.expectEqual(@as(f32, 500), out[1]);
}

test "columnWidths: overflow — narrow label keeps its width, wide cell takes the rest" {
    var out: [2]f32 = undefined;
    // budget = 400 - 18 = 382; share = 191, the 80 label fits it.
    columnWidths(&.{ 80, 900 }, &out, 400, 18);
    try std.testing.expectEqual(@as(f32, 80), out[0]);
    try std.testing.expectEqual(@as(f32, 302), out[1]);
}

test "columnWidths: every column too wide — equal shares" {
    var out: [3]f32 = undefined;
    // budget = 336 - 36 = 300; share = 100, none of the naturals fit it.
    columnWidths(&.{ 400, 500, 600 }, &out, 336, 18);
    for (out) |w| try std.testing.expectEqual(@as(f32, 100), w);
}

test "columnWidths: a banner never blocks the pane from shrinking" {
    // Squeezed past the gaps: bounded equal shares, not the naturals.
    var out: [3]f32 = undefined;
    columnWidths(&.{ 400, 500, 600 }, &out, 30, 18);
    for (out) |w| try std.testing.expectEqual(@as(f32, 10), w);
    // And at an absurd squeeze it still stays positive and finite.
    columnWidths(&.{ 400, 500, 600 }, &out, 1, 18);
    for (out) |w| try std.testing.expectEqual(@as(f32, 1), w);
}

test "columnWidths: unused width is granted to the wide column, at every scale (T745)" {
    // The reported symptom was a two-column banner table — a bold label and a
    // long value — that stopped near the HALFWAY mark of a ~1900px pane with
    // the rest of the row empty. The property that rules that out is exact and
    // has nothing to do with the DPI: whatever the narrow label does not need
    // belongs to the wide column, so the pair spans the whole content width
    // and nothing is stranded.
    for ([_]f32{ 1.0, 1.25, 1.5, 2.0 }) |scale| {
        const gap = 18.0 * scale;
        const label = 80.0 * scale; // "Prompt"
        const value = 4000.0 * scale; // a long line: far past the pane
        const available = 1900.0 * scale;
        var out: [2]f32 = undefined;
        columnWidths(&.{ label, value }, &out, available, gap);
        try std.testing.expectApproxEqAbs(label, out[0], 0.01);
        try std.testing.expectApproxEqAbs(available - gap - label, out[1], 0.01);
        // Restated as the thing a reader of the banner sees: the row uses the
        // whole width, and the value column is nowhere near half of it.
        try std.testing.expectApproxEqAbs(available, out[0] + out[1] + gap, 0.01);
        try std.testing.expect(out[1] > available * 0.9);
    }
}

test "columnWidths: several wide columns split the slack and still spend it all (T745)" {
    // Same property with the slack shared: two labels hand their unused width
    // to the two wide columns, which take equal shares of what is left. The
    // sum is still the full content width at every scale.
    for ([_]f32{ 1.0, 1.25, 1.5, 2.0 }) |scale| {
        const gap = 12.0 * scale;
        const naturals = [_]f32{ 60.0 * scale, 90.0 * scale, 3000.0 * scale, 2500.0 * scale };
        const available = 1600.0 * scale;
        var out: [4]f32 = undefined;
        columnWidths(&naturals, &out, available, gap);
        try std.testing.expectApproxEqAbs(naturals[0], out[0], 0.01);
        try std.testing.expectApproxEqAbs(naturals[1], out[1], 0.01);
        try std.testing.expectApproxEqAbs(out[2], out[3], 0.01);
        const gaps = gap * 3.0;
        try std.testing.expectApproxEqAbs(available, out[0] + out[1] + out[2] + out[3] + gaps, 0.01);
    }
}

test "columnWidths: width unknown — the old fixed cap" {
    var out: [2]f32 = undefined;
    columnWidths(&.{ 80, 900 }, &out, 0, 18);
    try std.testing.expectEqual(@as(f32, 80), out[0]);
    try std.testing.expectEqual(FALLBACK_CELL_W, out[1]);
}

test "columnWidths: single column takes the whole width" {
    var out: [1]f32 = undefined;
    columnWidths(&.{900}, &out, 500, 18);
    try std.testing.expectEqual(@as(f32, 500), out[0]);
    columnWidths(&.{300}, &out, 500, 18);
    try std.testing.expectEqual(@as(f32, 300), out[0]);
}

test "columnWidths: zero columns is a no-op" {
    var out: [0]f32 = undefined;
    columnWidths(&.{}, &out, 500, 18);
}

test "fitWithEllipsis" {
    const w = [_]f32{ 40, 30, 30, 30 };
    // 40+30 = 70, +10 ellipsis = 80 <= 100; adding the third would be 110.
    try std.testing.expectEqual(@as(usize, 2), fitWithEllipsis(&w, 10, 100));
    try std.testing.expectEqual(@as(usize, 4), fitWithEllipsis(&w, 10, 1000));
    // Not even one token fits beside the ellipsis.
    try std.testing.expectEqual(@as(usize, 0), fitWithEllipsis(&w, 10, 20));
}

test "utf16PrefixBytes: ascii is one unit per byte" {
    try std.testing.expectEqual(@as(usize, 0), utf16PrefixBytes("hello", 0));
    try std.testing.expectEqual(@as(usize, 3), utf16PrefixBytes("hello", 3));
    try std.testing.expectEqual(@as(usize, 5), utf16PrefixBytes("hello", 9));
}

test "utf16PrefixBytes: never splits a codepoint or a surrogate pair" {
    // "é" (2 bytes, 1 unit) then "😀" (4 bytes, a surrogate PAIR).
    const s = "aé😀b";
    try std.testing.expectEqual(@as(usize, 1), utf16PrefixBytes(s, 1));
    try std.testing.expectEqual(@as(usize, 3), utf16PrefixBytes(s, 2));
    // 3 units would land INSIDE the surrogate pair — stop before it.
    try std.testing.expectEqual(@as(usize, 3), utf16PrefixBytes(s, 3));
    try std.testing.expectEqual(@as(usize, 7), utf16PrefixBytes(s, 4));
    try std.testing.expectEqual(@as(usize, 8), utf16PrefixBytes(s, 5));
}

test "bandHeight: a margin on both sides of the card" {
    try std.testing.expectEqual(@as(i32, 79), bandHeight(55, 12));
    // 2x DPI: the margin scales with the card.
    try std.testing.expectEqual(@as(i32, 158), bandHeight(110, 24));
}

test "bandHeight: degenerate inputs" {
    try std.testing.expectEqual(@as(i32, 0), bandHeight(0, 12));
    try std.testing.expectEqual(@as(i32, 0), bandHeight(-4, 12));
    try std.testing.expectEqual(@as(i32, 30), bandHeight(30, 0));
    try std.testing.expectEqual(@as(i32, 30), bandHeight(30, -5));
}

test "clampInset: strip fits — full reservation" {
    try std.testing.expectEqual(@as(i32, 31), clampInset(31, 400));
    try std.testing.expectEqual(@as(i32, 251), clampInset(251, 1000));
}

test "clampInset: short pane — capped at 3/4 of the slot" {
    try std.testing.expectEqual(@as(i32, 75), clampInset(251, 100));
    try std.testing.expectEqual(@as(i32, 0), clampInset(251, 1));
}

test "windowOffset/gridBand: the band is carved off exactly once (T2566)" {
    // The knob-off layout moves the window down by the whole band.
    try std.testing.expectEqual(@as(i32, 40), windowOffset(40, false));
    try std.testing.expectEqual(@as(u32, 0), gridBand(40, false));
    // Spanning, the window stays at the slot top and the grid carves it.
    try std.testing.expectEqual(@as(i32, 0), windowOffset(40, true));
    try std.testing.expectEqual(@as(u32, 40), gridBand(40, true));
    // No banner is no band either way.
    try std.testing.expectEqual(@as(i32, 0), windowOffset(0, true));
    try std.testing.expectEqual(@as(u32, 0), gridBand(0, true));
    try std.testing.expectEqual(@as(u32, 0), gridBand(-3, true));
    try std.testing.expectEqual(@as(i32, 0), windowOffset(-3, false));
}

test "gridHeight: a spanning window's grid matches the moved window's (T2566)" {
    // Slot 400 tall, band 40: knob off the window is 360 and carries no
    // band; knob on it is 400 and carries 40. Same grid both ways.
    const slot: u32 = 400;
    const inset: i32 = 40;
    const off_h = slot - @as(u32, @intCast(windowOffset(inset, false)));
    const on_h = slot - @as(u32, @intCast(windowOffset(inset, true)));
    try std.testing.expectEqual(
        gridHeight(off_h, gridBand(inset, false)),
        gridHeight(on_h, gridBand(inset, true)),
    );
    try std.testing.expectEqual(@as(u32, 360), gridHeight(on_h, 40));
    // A stale size under a new band never yields a zero-row grid.
    try std.testing.expectEqual(@as(u32, 1), gridHeight(30, 40));
    try std.testing.expectEqual(@as(u32, 1), gridHeight(40, 40));
    try std.testing.expectEqual(@as(u32, 500), gridHeight(500, 0));
}

test "gridTop: a spanning window's overlays sit where the moved window's did (T2568)" {
    // Slot top 100 on screen, band 40, slot 400 tall: knob off the window
    // starts at 140 with no band, knob on at 100 with 40. Same grid top.
    const inset: i32 = 40;
    const off_top = 100 + windowOffset(inset, false);
    const on_top = 100 + windowOffset(inset, true);
    try std.testing.expectEqual(
        gridTop(off_top, 500, gridBand(inset, false)),
        gridTop(on_top, 500, gridBand(inset, true)),
    );
    try std.testing.expectEqual(@as(i32, 140), gridTop(on_top, 500, 40));
    // No band moves nothing; a window shorter than its band keeps one row.
    try std.testing.expectEqual(@as(i32, 7), gridTop(7, 90, 0));
    try std.testing.expectEqual(@as(i32, 29), gridTop(0, 30, 40));
    try std.testing.expectEqual(@as(i32, 5), gridTop(5, 5, 40));
}

test "gridY/clientY: a spanning window's points land on the moved window's cells (T2567)" {
    // Knob off, the window sits 40 px down and carries no band; knob on it
    // spans the slot and carries 40. The same slot point must reach the core
    // as the same grid y both ways.
    const inset: i32 = 40;
    const slot_y: i32 = 100;
    const off = gridY(slot_y - windowOffset(inset, false), gridBand(inset, false));
    const on = gridY(slot_y - windowOffset(inset, true), gridBand(inset, true));
    try std.testing.expectEqual(off, on);
    try std.testing.expectEqual(@as(i32, 60), on);
    // Inverse both ways, band or none.
    try std.testing.expectEqual(slot_y, clientY(gridY(slot_y, 40), 40));
    try std.testing.expectEqual(@as(i32, 7), gridY(7, 0));
    // Above the band reads as above the grid, like a drag past the top.
    try std.testing.expectEqual(@as(i32, -10), gridY(30, 40));
}

test "clampInset: degenerate inputs" {
    try std.testing.expectEqual(@as(i32, 0), clampInset(0, 400));
    try std.testing.expectEqual(@as(i32, 0), clampInset(-5, 400));
    try std.testing.expectEqual(@as(i32, 0), clampInset(31, 0));
    try std.testing.expectEqual(@as(i32, 0), clampInset(31, -10));
}

test "reserveInset: the band is a whole number of rows (T2707)" {
    // 17px rows: a 58px strip takes 4 rows (68), never 3.4 of them.
    try std.testing.expectEqual(@as(i32, 68), reserveInset(58, 800, 17));
    // Already whole: unchanged.
    try std.testing.expectEqual(@as(i32, 68), reserveInset(68, 800, 17));
    // One px over a row boundary takes the next whole row.
    try std.testing.expectEqual(@as(i32, 85), reserveInset(69, 800, 17));
    // Never shorter than the strip: the card is not cut.
    var h: i32 = 1;
    while (h < 300) : (h += 1) {
        const r = reserveInset(h, 2000, 19);
        try std.testing.expect(r >= h and r - h < 19);
        try std.testing.expectEqual(@as(i32, 0), @mod(r, 19));
    }
}

test "reserveInset: the last row rests where it does with no banner (T2707)" {
    // The grid fills from the top under the band; its last row's bottom is
    // band + rows * cell. Whatever the strip height, that bottom must equal the
    // no-banner one minus whole rows covered - i.e. the same pixel.
    const slot: i32 = 613;
    const cell: i32 = 17;
    const plain_bottom = @divTrunc(slot, cell) * cell;
    var strip: i32 = 1;
    while (strip < 200) : (strip += 1) {
        const band = reserveInset(strip, slot, cell);
        const bottom = band + @divTrunc(slot - band, cell) * cell;
        try std.testing.expectEqual(plain_bottom, bottom);
    }
}

test "reserveInset: short pane keeps the cap, on a whole row when one fits" {
    // Cap 75 (3/4 of 100): 4 rows of 17 = 68 fit.
    try std.testing.expectEqual(@as(i32, 68), reserveInset(251, 100, 17));
    // Cap 15 with 17px rows: no whole row fits, so the plain clamp stands.
    try std.testing.expectEqual(@as(i32, 15), reserveInset(251, 20, 17));
    // No grid measured yet: the plain clamp.
    try std.testing.expectEqual(@as(i32, 58), reserveInset(58, 800, 0));
    try std.testing.expectEqual(@as(i32, 0), reserveInset(0, 800, 17));
    try std.testing.expectEqual(@as(i32, 0), reserveInset(58, 0, 17));
}

// T149: the collapse/expand animation's card height.

test "collapseHeight: endpoints are exact in both directions" {
    // Collapsing 156 -> 54 and expanding back. An endpoint that lands a
    // pixel short leaves a seam between the card and the terminal that
    // snapped to the settled band a frame earlier.
    try std.testing.expectEqual(@as(i32, 156), collapseHeight(156, 54, 0.0));
    try std.testing.expectEqual(@as(i32, 54), collapseHeight(156, 54, 1.0));
    try std.testing.expectEqual(@as(i32, 54), collapseHeight(54, 156, 0.0));
    try std.testing.expectEqual(@as(i32, 156), collapseHeight(54, 156, 1.0));
    // A tick that arrives late (or a clock that jumped) is past the end,
    // not beyond it.
    try std.testing.expectEqual(@as(i32, 54), collapseHeight(156, 54, 2.5));
    try std.testing.expectEqual(@as(i32, 156), collapseHeight(156, 54, -1.0));
}

test "collapseHeight: eased, symmetric, and never overshooting" {
    // easeInOutCubic is symmetric about its midpoint, so half the time is
    // half the distance — the property that makes a collapse and the
    // expand that undoes it read as the same motion played backwards.
    try std.testing.expectEqual(@as(i32, 105), collapseHeight(156, 54, 0.5));
    try std.testing.expectEqual(@as(i32, 105), collapseHeight(54, 156, 0.5));

    // Monotonic and in range across the whole run, both directions. An
    // overshoot would push the card past the band the layout reserved.
    var prev_down: i32 = 156;
    var prev_up: i32 = 54;
    var i: usize = 1;
    while (i <= 20) : (i += 1) {
        const t = @as(f32, @floatFromInt(i)) / 20.0;
        const down = collapseHeight(156, 54, t);
        const up = collapseHeight(54, 156, t);
        try std.testing.expect(down <= prev_down and down >= 54);
        try std.testing.expect(up >= prev_up and up <= 156);
        prev_down = down;
        prev_up = up;
    }
    try std.testing.expectEqual(@as(i32, 54), prev_down);
    try std.testing.expectEqual(@as(i32, 156), prev_up);
}

test "collapseHeight: a toggle with nowhere to go stays put" {
    // A banner whose collapsed and expanded heights coincide (content
    // shorter than the collapsed preview) animates over a zero distance
    // rather than dividing by it.
    try std.testing.expectEqual(@as(i32, 54), collapseHeight(54, 54, 0.0));
    try std.testing.expectEqual(@as(i32, 54), collapseHeight(54, 54, 0.5));
    try std.testing.expectEqual(@as(i32, 54), collapseHeight(54, 54, 1.0));
}

test "collapseBodyAlpha: endpoints are exact in both directions" {
    // A collapse starts with the body fully painted and ends with none of
    // it; an expand is the same walk backwards. Endpoints are exact because
    // a body that settles at 254 leaves the text permanently one step washed
    // out against the card.
    try std.testing.expectEqual(@as(u8, 255), collapseBodyAlpha(156, 54, 0.0));
    try std.testing.expectEqual(@as(u8, 0), collapseBodyAlpha(156, 54, 1.0));
    try std.testing.expectEqual(@as(u8, 0), collapseBodyAlpha(54, 156, 0.0));
    try std.testing.expectEqual(@as(u8, 255), collapseBodyAlpha(54, 156, 1.0));
}

test "collapseBodyAlpha: monotonic, and mirrors the card's own curve" {
    // The body is exactly as far through its fade as the card is through its
    // travel — the thing that makes the two read as one motion rather than
    // two. Asserted against `collapseHeight` rather than against a copy of
    // the easing, so the pair cannot drift apart.
    var prev_down: u8 = 255;
    var prev_up: u8 = 0;
    var i: usize = 0;
    while (i <= 20) : (i += 1) {
        const t = @as(f32, @floatFromInt(i)) / 20.0;

        const down = collapseBodyAlpha(156, 54, t);
        try std.testing.expect(down <= prev_down);
        prev_down = down;

        const up = collapseBodyAlpha(54, 156, t);
        try std.testing.expect(up >= prev_up);
        prev_up = up;

        // The card's height and the body's opacity are the same fraction of
        // the way along, within a rounding step of each other.
        const h = collapseHeight(54, 156, t);
        const h_frac = @as(f32, @floatFromInt(h - 54)) / @as(f32, @floatFromInt(156 - 54));
        const a_frac = @as(f32, @floatFromInt(up)) / 255.0;
        try std.testing.expect(@abs(h_frac - a_frac) < 0.02);
    }
    try std.testing.expectEqual(@as(u8, 0), prev_down);
    try std.testing.expectEqual(@as(u8, 255), prev_up);
}

test "collapseBodyAlpha: a toggle with nowhere to go leaves the body alone" {
    // Same degenerate banner `collapseHeight` guards against: collapsed and
    // expanded heights coincide, so there is no direction to fade in and
    // nothing to fade. Washing it out anyway would blink text that never
    // moved.
    try std.testing.expectEqual(@as(u8, 255), collapseBodyAlpha(54, 54, 0.0));
    try std.testing.expectEqual(@as(u8, 255), collapseBodyAlpha(54, 54, 0.5));
    try std.testing.expectEqual(@as(u8, 255), collapseBodyAlpha(54, 54, 1.0));
}

test "stripChange: unchanged is same, a narrowing on either side loses" {
    try std.testing.expectEqual(StripChange.same, stripChange(100, 500, 100, 500));
    try std.testing.expectEqual(StripChange.loses, stripChange(100, 500, 108, 500));
    try std.testing.expectEqual(StripChange.loses, stripChange(100, 500, 100, 492));
    try std.testing.expectEqual(StripChange.loses, stripChange(100, 500, 108, 492));
}

test "stripChange: a strip that gains a column on either side gains" {
    // Grown at its right edge (the bar to its right moved right, T2642's
    // frame 53) or its left edge; and a move, which gains on the side it
    // moves to even as it loses the other.
    try std.testing.expectEqual(StripChange.gains, stripChange(100, 500, 100, 508));
    try std.testing.expectEqual(StripChange.gains, stripChange(100, 500, 92, 500));
    try std.testing.expectEqual(StripChange.gains, stripChange(100, 500, 108, 508));
    try std.testing.expectEqual(StripChange.gains, stripChange(100, 500, 92, 492));
}
