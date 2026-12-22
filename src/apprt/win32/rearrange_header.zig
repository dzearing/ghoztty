//! The header a pane grows while rearrange mode is on (T1530). Pure geometry —
//! no OS imports — so every number here is asserted in the `none` lane, the
//! same arrangement `split_geometry.zig` and `pane_drop.zig` use.
//!
//! Mac parity: this is `macos/Sources/Features/Splits/PaneHeaderView.swift`
//! (b18ee2d77). A 24pt band at the very TOP of the pane, above the sticky
//! banner, holding a drag grip on the left, the pane's title, and a button on
//! the right that moves the pane out into its own window.
//!
//! The band takes REAL layout space rather than floating over the terminal,
//! which is why entering the mode resizes every pane in the window. That is
//! deliberate and it is Mac's choice too: a header that occludes nothing
//! cannot hide the row of output you were about to read.
//!
//! **One layout answers three questions.** The pane placement pass, the paint
//! pass and the hit test all call `layout`, so a header that is not drawn is
//! also not clickable and does not steal a pixel from the terminal. When they
//! were allowed to disagree — a band reserved by layout but suppressed by
//! paint — the result is a dead strip of window background that still swallows
//! clicks, which is the failure this shape makes unrepresentable.
//!
//! Distances are in PHYSICAL PIXELS: the constants Mac states in points are
//! scaled through `Metrics.forScale` rather than baked.

const std = @import("std");
const testing = std.testing;

/// A rectangle in win32 `RECT` terms: `right`/`bottom` exclusive.
pub const Rect = struct {
    left: i32,
    top: i32,
    right: i32,
    bottom: i32,

    pub fn width(self: Rect) i32 {
        return self.right - self.left;
    }

    pub fn height(self: Rect) i32 {
        return self.bottom - self.top;
    }

    pub fn contains(self: Rect, x: i32, y: i32) bool {
        return x >= self.left and x < self.right and y >= self.top and y < self.bottom;
    }
};

/// Point sizes, straight out of the Swift, scaled once per window.
pub const Metrics = struct {
    /// Band height. Mac's `PaneHeaderView.height`.
    height: i32,
    /// Inset from the pane's left/right edges to the first/last control.
    pad: i32,
    /// Gap between the grip, the title and the button.
    gap: i32,
    /// The grip glyph's box (three stacked rules, `line.3.horizontal`).
    grip: i32,
    /// The pop-out button's square hit box.
    button: i32,
    /// The separator rule along the band's bottom edge.
    rule: i32,

    pub fn forScale(scale: f32) Metrics {
        return forStyle(.rearrange, scale);
    }

    /// The metrics for one of the two headers this module lays out (T4273).
    /// The always-on pane header is Mac's `PaneHeaderMetrics`: a 30pt band,
    /// its leading box holding the pane's kind glyph (14pt, the sidebar
    /// row's icon) where rearrange mode's grip sits.
    pub fn forStyle(style: Style, scale: f32) Metrics {
        return switch (style) {
            .rearrange => .{
                .height = scaled(24, scale),
                .pad = scaled(8, scale),
                .gap = scaled(6, scale),
                .grip = scaled(12, scale),
                .button = scaled(20, scale),
                .rule = scaled(1, scale),
            },
            .pane => .{
                .height = scaled(30, scale),
                .pad = scaled(10, scale),
                .gap = scaled(6, scale),
                .grip = scaled(14, scale),
                .button = scaled(20, scale),
                .rule = scaled(1, scale),
            },
        };
    }

    /// The narrowest pane that can still hold the full header. Below this the
    /// pane gets no header at all rather than a squeezed one — see `layout`.
    pub fn minimumWidth(self: Metrics) i32 {
        return self.pad * 2 + self.grip + self.gap * 2 + self.button;
    }

    /// The shortest pane that can still hold a header. A header is only worth
    /// the space it takes if what is left is at least as tall as the header
    /// itself; below that the band would be most of the pane.
    pub fn minimumHeight(self: Metrics) i32 {
        return self.height * 2;
    }
};

/// Which header a pane wears (T4273).
///
/// - `rearrange`: the header rearrange mode grows (T1530, Mac
///   `PaneHeaderView`): grip, title, pop-out button.
/// - `pane`: the header every pane wears while `macos-pane-header` is on
///   (Mac `PaneHeaderBar`, e7db2f5264): kind glyph, title with its dim
///   directory, close button. With it on, rearrange mode needs no header of
///   its own, so this one wins whenever both apply (`styleFor`).
pub const Style = enum { rearrange, pane };

/// Which header the panes wear, or null for none: the pane header whenever
/// the setting is on, else rearrange mode's while that mode is on.
pub fn styleFor(pane_header: bool, rearrange_mode: bool) ?Style {
    if (pane_header) return .pane;
    if (rearrange_mode) return .rearrange;
    return null;
}

/// What a click that never travelled does on a header (T4273). On the pane
/// header it focuses the pane - Mac's `PaneHeaderCommands.focus`; on
/// rearrange mode's header it does nothing, as before.
pub fn clickFocuses(style: Style) bool {
    return style == .pane;
}

/// The dim second part of a pane header's title (Mac
/// `PaneHeaderText.secondary`): the directory, dropped when it only repeats
/// the title (a shell that titles itself by its directory) or is empty.
pub fn secondary(title: []const u8, dir: ?[]const u8) ?[]const u8 {
    const d = std.mem.trim(u8, dir orelse return null, " \t");
    if (d.len == 0) return null;
    const t = std.mem.trim(u8, title, " \t");
    if (std.ascii.eqlIgnoreCase(d, t)) return null;
    return d;
}

/// What a viewer pane is showing, as far as its header cares (T4275, Mac
/// `PaneHeaderText.viewerSecondary`). Kept apart from `viewer_content.Mode`
/// so this file stays free of the viewer's imports.
pub const ViewerKind = enum {
    /// A website: named by its `<title>`, the host dim beside it.
    web,
    /// A local HTML file loaded as a page: named by its `<title>`, its file
    /// dim beside it - or, untitled, named by its file with the folder dim.
    html,
    /// A template page (markdown, code, image): its file, the folder dim.
    document,
    /// A git diff: no dim part.
    diff,

    /// A page that names itself (Mac `isLivePage`).
    pub fn isLive(self: ViewerKind) bool {
        return self == .web or self == .html;
    }
};

/// The header's title for a viewer (T4273/T4275, Mac `PaneHeaderText.title`):
/// a live page's own `<title>` when it declared one, else the name the strip
/// and sidebar give the pane.
pub fn viewerTitle(kind: ViewerKind, page_title: ?[]const u8, label: []const u8) []const u8 {
    if (kind.isLive()) if (page_title) |t| if (std.mem.trim(u8, t, " \t\r\n").len > 0) return t;
    return label;
}

/// The dim part for a viewer, before the repeat-of-the-title check
/// `secondary` makes (Mac `viewerSecondary`): a website's host with any port,
/// an HTML page's file name (its folder when the page has no title), a
/// document's folder, nothing for a diff. `folder` is the file's folder
/// already shortened for show (`~` for home) - the caller owns that.
pub fn viewerSecondary(
    kind: ViewerKind,
    location: ?[]const u8,
    file_path: ?[]const u8,
    folder: ?[]const u8,
    has_page_title: bool,
) ?[]const u8 {
    return switch (kind) {
        .web => if (location) |l| hostPort(l) else null,
        .diff => null,
        .html => if (has_page_title)
            (if (file_path) |p| baseName(p) else null)
        else
            folder,
        .document => folder,
    };
}

/// `host[:port]` of a URL, the userinfo dropped (Mac `url.host` plus
/// `url.port`). A URL with no authority (`about:blank`, `data:`) comes back
/// whole, as Mac's `absoluteString` fallback does.
pub fn hostPort(url: []const u8) []const u8 {
    const sep = std.mem.indexOf(u8, url, "://") orelse return url;
    const rest = url[sep + 3 ..];
    const end = std.mem.indexOfAny(u8, rest, "/?#") orelse rest.len;
    var auth = rest[0..end];
    if (std.mem.lastIndexOfScalar(u8, auth, '@')) |at| auth = auth[at + 1 ..];
    if (auth.len == 0) return url;
    return auth;
}

/// The last component of a path, either separator.
pub fn baseName(path: []const u8) []const u8 {
    const trimmed = std.mem.trimRight(u8, path, "/\\");
    const i = std.mem.lastIndexOfAny(u8, trimmed, "/\\") orelse return trimmed;
    return trimmed[i + 1 ..];
}

/// The folder a path sits in, either separator; null for a bare name. A
/// drive root keeps its separator (`C:\`), as Mac's `/` does.
pub fn folderOf(path: []const u8) ?[]const u8 {
    const trimmed = std.mem.trimRight(u8, path, "/\\");
    const i = std.mem.lastIndexOfAny(u8, trimmed, "/\\") orelse return null;
    if (i == 0) return trimmed[0..1];
    if (i == 2 and trimmed[1] == ':') return trimmed[0..3];
    return trimmed[0..i];
}

/// Coverage (0..1) of pixel (x, y) in a `size` square whose corners are
/// rounded by `radius` - the favicon's clip (Mac `RoundedRectangle(cornerRadius:
/// 3)`). Pixel centres are sampled, with a one-pixel ramp on the arc.
pub fn roundedCoverage(x: i32, y: i32, size: i32, radius: f32) f32 {
    if (radius <= 0) return 1;
    const px: f32 = @as(f32, @floatFromInt(x)) + 0.5;
    const py: f32 = @as(f32, @floatFromInt(y)) + 0.5;
    const s: f32 = @floatFromInt(size);
    const cx: f32 = if (px < radius) radius else if (px > s - radius) s - radius else return 1;
    const cy: f32 = if (py < radius) radius else if (py > s - radius) s - radius else return 1;
    const d = @sqrt((px - cx) * (px - cx) + (py - cy) * (py - cy));
    return std.math.clamp(radius - d + 0.5, 0, 1);
}

fn scaled(points: i32, scale: f32) i32 {
    const v: f32 = @round(@as(f32, @floatFromInt(points)) * scale);
    return @max(@as(i32, @intFromFloat(v)), 1);
}

/// Where the header's controls sit, in the same coordinate space as the pane
/// slot that produced them.
pub const Layout = struct {
    /// The whole band, including the separator rule along its bottom.
    band: Rect,
    /// The drag grip glyph's box.
    grip: Rect,
    /// Where the pane title is drawn, clipped to this box.
    title: Rect,
    /// The pop-out button's hit box.
    button: Rect,
    /// The separator rule along the band's bottom edge.
    rule: Rect,
    /// The pane header's banner button (T4274, Mac's (i)), just left of the
    /// close button, or null when the pane has no banner - see `withInfo`.
    info: ?Rect = null,
    /// The pane header's ... button (T4280, Mac `PaneHeaderBar`'s menu), just
    /// left of the close button, or null on rearrange mode's header - see
    /// `withMore`.
    more: ?Rect = null,
    /// The pane header's maximize/restore button (T4540, Mac `PaneHeaderBar`:
    /// hero mode on this pane), just left of the close button, or null on
    /// rearrange mode's header - see `withMax`.
    max: ?Rect = null,
};

/// `l` with the pane header's maximize/restore button placed (T4540, Mac
/// fdde386cd7: ⓘ, ⋯, maximize, ✕ from the left): a `m.button` square one gap
/// left of the close button, the title giving up the room. Placed first, so
/// `withMore` and `withInfo` then sit left of it.
pub fn withMax(l: Layout, m: Metrics) Layout {
    var out = l;
    const right = l.button.left - m.gap;
    const max: Rect = .{ .left = right - m.button, .top = l.button.top, .right = right, .bottom = l.button.bottom };
    // Too narrow for the title to keep anything: no maximize rather than one
    // painted over the glyph. The ... menu's Hero Mode still has it.
    if (max.left < l.grip.right + m.gap) return l;
    out.max = max;
    out.title.right = @max(out.title.left, max.left - m.gap);
    return out;
}

/// `l` with the pane header's ... button placed (T4280, Mac `PaneHeaderBar`:
/// ⓘ, ⋯, ✕ from the left): a `m.button` square one gap left of the close
/// button, the title giving up the room. Placed before `withInfo`, which then
/// sits the (i) left of it.
pub fn withMore(l: Layout, m: Metrics) Layout {
    var out = l;
    // Left of the maximize when the header carries one (T4540), else of the close.
    const right = (l.max orelse l.button).left - m.gap;
    const more: Rect = .{ .left = right - m.button, .top = l.button.top, .right = right, .bottom = l.button.bottom };
    // Too narrow for the title to keep anything: no ... rather than one
    // painted over the glyph. The right-click still opens the menu.
    if (more.left < l.grip.right + m.gap) return l;
    out.more = more;
    out.title.right = @max(out.title.left, more.left - m.gap);
    return out;
}

/// `l` with the pane header's banner button placed (T4274, Mac
/// `PaneHeaderBar`'s (i)): a `m.button` square one gap left of the close
/// button, the title giving up the room. Mac shows it only on a pane that
/// has a banner, so the caller asks only then.
pub fn withInfo(l: Layout, m: Metrics) Layout {
    var out = l;
    // Left of the ... when the header carries one (T4280), else of the close.
    const anchor = l.more orelse l.max orelse l.button;
    const right = anchor.left - m.gap;
    const info: Rect = .{ .left = right - m.button, .top = l.button.top, .right = right, .bottom = l.button.bottom };
    // Too narrow for the title to keep anything: no (i) rather than one
    // painted over the glyph.
    if (info.left < l.grip.right + m.gap) return l;
    out.info = info;
    out.title.right = @max(out.title.left, info.left - m.gap);
    return out;
}

/// Where a tabbed header's strip goes (T4304, Mac `PaneHeaderBar`): from the
/// glyph's left edge - each tab carries its own glyph, so the header's one
/// goes - to a gap short of the (i). The (i) keeps its room in a tabbed
/// header even when the tab on show has no banner, so switching between a
/// tab with one and a tab without never moves the strip.
pub fn tabStrip(l: Layout, m: Metrics) Rect {
    const r = if (l.info != null) l else withInfo(l, m);
    return .{
        .left = l.grip.left,
        .top = l.band.top,
        .right = @max(l.grip.left, r.title.right),
        .bottom = l.rule.top,
    };
}

/// Where the (i)'s "changed while hidden" dot sits inside its box (T4274):
/// a `d`-px disc against the box's top-right corner.
pub fn infoDot(info: Rect, d: i32) Rect {
    return .{ .left = info.right - d, .top = info.top, .right = info.right, .bottom = info.top + d };
}

/// What is under a point inside the header.
pub const Hit = enum {
    /// Not on this header at all.
    none,
    /// The drag surface. The WHOLE band is draggable, not just the grip —
    /// Mac's `PaneDragSource` fills the header and the grip is a hint rather
    /// than the only target, so a user who grabs the title gets what they
    /// obviously meant.
    drag,
    /// The pop-out button.
    button,
    /// The pane header's banner button (T4274): shows or hides the banner.
    info,
    /// The pane header's ... button (T4280): opens the pane's menu.
    more,
    /// The pane header's maximize/restore button (T4540): toggles hero mode
    /// on this pane.
    max,
    /// A tab in a tabbed header's strip (T4304): its own click target and,
    /// for the tab on show, the drag surface. Which tab rides beside the hit
    /// (`Window.RearrangeHover.tab`); this module only knows the band.
    tab,
    /// A tab's close button (T4304): closes that tab's pane.
    tab_close,
};

/// The header for a pane occupying `slot`, or null when the pane is too small
/// to carry one.
///
/// Returning null rather than a squeezed band is the deliberate choice: a
/// 30px-tall pane with a 24px header is a header with a terminal accident
/// underneath it, and the user's grip on that pane is the window divider, not
/// a control they cannot read.
pub fn layout(slot: Rect, m: Metrics) ?Layout {
    if (slot.width() < m.minimumWidth()) return null;
    if (slot.height() < m.minimumHeight()) return null;

    const band: Rect = .{
        .left = slot.left,
        .top = slot.top,
        .right = slot.right,
        .bottom = slot.top + m.height,
    };
    const grip = centeredVertically(band, slot.left + m.pad, m.grip, m.grip);
    const button = centeredVertically(
        band,
        slot.right - m.pad - m.button,
        m.button,
        m.button,
    );
    return .{
        .band = band,
        .grip = grip,
        .title = .{
            .left = grip.right + m.gap,
            .top = band.top,
            .right = button.left - m.gap,
            .bottom = band.bottom,
        },
        .button = button,
        .rule = .{
            .left = band.left,
            .top = band.bottom - m.rule,
            .right = band.right,
            .bottom = band.bottom,
        },
    };
}

fn centeredVertically(band: Rect, left: i32, w: i32, h: i32) Rect {
    const top = band.top + @divFloor(band.height() - h, 2);
    return .{ .left = left, .top = top, .right = left + w, .bottom = top + h };
}

/// How much vertical space the header takes out of `slot`, which is what the
/// layout pass insets the pane by. Zero when the pane carries no header.
pub fn inset(slot: Rect, m: Metrics) i32 {
    const l = layout(slot, m) orelse return 0;
    return l.band.height();
}

/// What a point in the pane's own coordinate space means.
///
/// The button is tested BEFORE the drag surface, because it sits inside the
/// band: a press on it must be a press on the button and never the start of a
/// drag that happens to begin on a control.
pub fn hitTest(l: Layout, x: i32, y: i32) Hit {
    if (!l.band.contains(x, y)) return .none;
    if (l.button.contains(x, y)) return .button;
    if (l.info) |i| if (i.contains(x, y)) return .info;
    if (l.more) |m| if (m.contains(x, y)) return .more;
    if (l.max) |m| if (m.contains(x, y)) return .max;
    return .drag;
}

/// The pointer a pane header asks for (T1536).
///
/// Mac shows `NSCursor.openHand` over the grab handle and `closedHand` for the
/// whole drag (`SurfaceDragSource`). Windows has no hand pair — `IDC_HAND` is
/// the LINK pointer, which would promise a click — so both states take the
/// system's "this moves" pointer, `IDC_SIZEALL`: the one Windows itself shows
/// when a window is being moved from the keyboard. The ids are carried as
/// numbers so this stays OS-free; `Window.zig` pins them to `w32.IDC_*`.
pub const Cursor = enum {
    /// Four-headed move arrow (`IDC_SIZEALL`).
    move,

    pub fn idc(self: Cursor) usize {
        return switch (self) {
            .move => 32646,
        };
    }
};

/// Which pointer the header wants, or null to leave the stock arrow alone.
///
/// `dragging` is a drag that has passed the click threshold — an armed press
/// that has not travelled is still a click and keeps whatever the hover said.
/// The pop-out button is a button: it keeps the arrow, so the one control in
/// the band that does NOT drag never wears the drag pointer.
pub fn cursorFor(dragging: bool, hover: Hit) ?Cursor {
    if (dragging) return .move;
    return switch (hover) {
        .drag, .tab => .move,
        .button, .info, .more, .max, .tab_close, .none => null,
    };
}

/// Whether a press on `hit` may start a pane drag (T4542, Mac
/// `PaneDragSource.canDrag`): the band and the tabs do, except in hero mode,
/// which changes no layout - there is no grid on screen to drop into, so a
/// press there only focuses (the band) or brings the tab on show.
pub fn canDrag(in_hero: bool, hit: Hit) bool {
    return !in_hero and (hit == .drag or hit == .tab);
}

/// The pointer over `hover` when nothing is carried (T4542): the move cursor
/// only where a press can drag.
pub fn hoverCursor(in_hero: bool, hover: Hit) ?Cursor {
    if (in_hero and (hover == .drag or hover == .tab)) return null;
    return cursorFor(false, hover);
}

test "T4542: in hero mode no header part drags or shows the move pointer" {
    for ([_]Hit{ .drag, .tab }) |h| {
        try std.testing.expect(canDrag(false, h));
        try std.testing.expect(!canDrag(true, h));
        try std.testing.expectEqual(@as(?Cursor, .move), hoverCursor(false, h));
        try std.testing.expectEqual(@as(?Cursor, null), hoverCursor(true, h));
    }
    for ([_]Hit{ .button, .info, .more, .max, .tab_close, .none }) |h| {
        try std.testing.expect(!canDrag(false, h));
        try std.testing.expect(!canDrag(true, h));
        try std.testing.expectEqual(hoverCursor(false, h), hoverCursor(true, h));
    }
}

/// How a header is painted (T1536).
pub const Treatment = enum {
    /// Chrome band, secondary grip.
    resting,
    /// The pointer is over it: the grip takes primary ink.
    hovered,
    /// This pane is the one being dragged. The band takes the accent, so in a
    /// window of four panes the one in your hand is the one that is lit — it
    /// answers "which pane am I moving" without the user having to remember
    /// where they grabbed.
    carried,
};

/// `carried` wins over hover: during a drag the pointer is somewhere else
/// entirely, and the source must stay marked wherever it goes.
pub fn treatment(carried: bool, hovered: Hit) Treatment {
    if (carried) return .carried;
    return if (hovered == .none) .resting else .hovered;
}

// -------------------------------------------------------------------------
// Tests
// -------------------------------------------------------------------------

test "T1536: a live drag wears the move pointer wherever the pointer is" {
    try testing.expectEqual(Cursor.move, cursorFor(true, .none).?);
    try testing.expectEqual(Cursor.move, cursorFor(true, .drag).?);
    // Even over a button: the gesture in progress is a move, not a click.
    try testing.expectEqual(Cursor.move, cursorFor(true, .button).?);
}

test "T1536: at rest, only the drag surface offers the move pointer" {
    try testing.expectEqual(Cursor.move, cursorFor(false, .drag).?);
    try testing.expect(cursorFor(false, .button) == null);
    try testing.expect(cursorFor(false, .none) == null);
}

test "T1536: Cursor.idc is the OS id, pinned by number" {
    try testing.expectEqual(@as(usize, 32646), Cursor.move.idc());
}

test "T1536: the carried pane is marked, and the mark beats hover" {
    try testing.expectEqual(Treatment.carried, treatment(true, .none));
    try testing.expectEqual(Treatment.carried, treatment(true, .drag));
    try testing.expectEqual(Treatment.carried, treatment(true, .button));
    try testing.expectEqual(Treatment.hovered, treatment(false, .drag));
    try testing.expectEqual(Treatment.hovered, treatment(false, .button));
    try testing.expectEqual(Treatment.resting, treatment(false, .none));
}

const slot_1x: Rect = .{ .left = 100, .top = 50, .right = 900, .bottom = 650 };

test "T1530: the band sits at the very top of the pane and is 24pt tall" {
    const m = Metrics.forScale(1.0);
    const l = layout(slot_1x, m).?;
    try testing.expectEqual(@as(i32, 50), l.band.top);
    try testing.expectEqual(@as(i32, 74), l.band.bottom);
    try testing.expectEqual(@as(i32, 100), l.band.left);
    try testing.expectEqual(@as(i32, 900), l.band.right);
    // It spans the pane, so no pixel of the pane's top row belongs to the
    // terminal while the mode is on.
    try testing.expectEqual(slot_1x.width(), l.band.width());
}

test "T1530: the inset a pane is placed by is exactly the band height" {
    const m = Metrics.forScale(1.0);
    try testing.expectEqual(m.height, inset(slot_1x, m));
}

test "T1530: point sizes scale, and a 150% band is taller than a 100% one" {
    const one = Metrics.forScale(1.0);
    const one_five = Metrics.forScale(1.5);
    try testing.expectEqual(@as(i32, 24), one.height);
    try testing.expectEqual(@as(i32, 36), one_five.height);
    try testing.expect(one_five.button > one.button);
    try testing.expect(one_five.pad > one.pad);
    // The hairline rule never rounds away to nothing.
    try testing.expect(Metrics.forScale(0.1).rule >= 1);
}

test "T1530: grip left, button right, title between them" {
    const m = Metrics.forScale(1.0);
    const l = layout(slot_1x, m).?;
    try testing.expectEqual(slot_1x.left + m.pad, l.grip.left);
    try testing.expectEqual(slot_1x.right - m.pad, l.button.right);
    try testing.expect(l.title.left > l.grip.right);
    try testing.expect(l.title.right < l.button.left);
    try testing.expect(l.title.width() > 0);
}

test "T4274: the banner button sits left of close, takes the title's room and its own hit" {
    const m = Metrics.forStyle(.pane, 1.0);
    const base = layout(slot_1x, m).?;
    try testing.expect(base.info == null);
    const l = withInfo(base, m);
    const i = l.info.?;
    try testing.expectEqual(base.button.left - m.gap, i.right);
    try testing.expectEqual(m.button, i.width());
    try testing.expectEqual(base.button.top, i.top);
    try testing.expect(l.title.right <= i.left - m.gap);
    try testing.expectEqual(Hit.info, hitTest(l, i.left + 1, i.top + 1));
    try testing.expectEqual(Hit.button, hitTest(l, l.button.left + 1, l.button.top + 1));
    // Without it the same point is band: a drag, as before.
    try testing.expectEqual(Hit.drag, hitTest(base, i.left + 1, i.top + 1));
    // A button, not a grab surface.
    try testing.expect(cursorFor(false, .info) == null);
    // The dot hugs the box's top-right corner.
    const d = infoDot(i, 6);
    try testing.expectEqual(i.right, d.right);
    try testing.expectEqual(i.top, d.top);
}

test "T4274: a header too narrow for the title keeps no banner button" {
    const m = Metrics.forStyle(.pane, 1.0);
    const narrow: Rect = .{ .left = 0, .top = 0, .right = m.minimumWidth(), .bottom = 400 };
    const base = layout(narrow, m).?;
    try testing.expect(withInfo(base, m).info == null);
}

test "T4280: the ... sits one gap left of close, the (i) one gap left of it, and each is its own hit" {
    const m = Metrics.forStyle(.pane, 1.0);
    const slot: Rect = .{ .left = 0, .top = 0, .right = 600, .bottom = 400 };
    const base = layout(slot, m).?;
    const with_more = withMore(base, m);
    const more = with_more.more.?;
    try testing.expectEqual(base.button.left - m.gap, more.right);
    try testing.expectEqual(m.button, more.width());
    try testing.expectEqual(base.button.top, more.top);
    try testing.expectEqual(more.left - m.gap, with_more.title.right);
    // Mac's order: (i), ..., x.
    const full = withInfo(with_more, m);
    const info = full.info.?;
    try testing.expectEqual(more.left - m.gap, info.right);
    try testing.expectEqual(info.left - m.gap, full.title.right);
    const cy = @divTrunc(more.top + more.bottom, 2);
    try testing.expectEqual(Hit.more, hitTest(full, @divTrunc(more.left + more.right, 2), cy));
    try testing.expectEqual(Hit.info, hitTest(full, @divTrunc(info.left + info.right, 2), cy));
    try testing.expectEqual(Hit.button, hitTest(full, @divTrunc(base.button.left + base.button.right, 2), cy));
    try testing.expectEqual(Hit.drag, hitTest(full, full.title.left + 1, cy));
    // A button, not a drag surface: it keeps the arrow.
    try testing.expect(cursorFor(false, .more) == null);
}

test "T4540: maximize sits one gap left of close, the ... and (i) left of it, each its own hit" {
    const m = Metrics.forStyle(.pane, 1.0);
    const slot: Rect = .{ .left = 0, .top = 0, .right = 600, .bottom = 400 };
    const base = layout(slot, m).?;
    const full = withInfo(withMore(withMax(base, m), m), m);
    const max = full.max.?;
    const more = full.more.?;
    const info = full.info.?;
    // Mac's order: (i), ..., maximize, x - each one gap apart.
    try testing.expectEqual(base.button.left - m.gap, max.right);
    try testing.expectEqual(m.button, max.width());
    try testing.expectEqual(max.left - m.gap, more.right);
    try testing.expectEqual(more.left - m.gap, info.right);
    try testing.expectEqual(info.left - m.gap, full.title.right);
    const cy = @divTrunc(max.top + max.bottom, 2);
    try testing.expectEqual(Hit.max, hitTest(full, @divTrunc(max.left + max.right, 2), cy));
    try testing.expectEqual(Hit.more, hitTest(full, @divTrunc(more.left + more.right, 2), cy));
    try testing.expectEqual(Hit.button, hitTest(full, @divTrunc(base.button.left + base.button.right, 2), cy));
    // A button, not a drag surface: it keeps the arrow.
    try testing.expect(cursorFor(false, .max) == null);
    // Too narrow for the title: no maximize (the ... menu keeps Hero Mode).
    const narrow = layout(.{ .left = 0, .top = 0, .right = m.minimumWidth(), .bottom = 400 }, m).?;
    try testing.expect(withMax(narrow, m).max == null);
}

test "T4280: a header too narrow for the title keeps no ... (the right-click still has the menu)" {
    const m = Metrics.forStyle(.pane, 1.0);
    const narrow: Rect = .{ .left = 0, .top = 0, .right = m.minimumWidth(), .bottom = 400 };
    const base = layout(narrow, m).?;
    try testing.expect(withMore(base, m).more == null);
}

test "T1530: the controls are centered in the band" {
    const m = Metrics.forScale(1.0);
    const l = layout(slot_1x, m).?;
    for ([_]Rect{ l.grip, l.button }) |r| {
        try testing.expectEqual(r.top - l.band.top, l.band.bottom - r.bottom);
        try testing.expect(r.top >= l.band.top);
        try testing.expect(r.bottom <= l.band.bottom);
    }
}

test "T1530: the separator rule is the bottom edge of the band, not below it" {
    const m = Metrics.forScale(1.0);
    const l = layout(slot_1x, m).?;
    try testing.expectEqual(l.band.bottom, l.rule.bottom);
    try testing.expectEqual(m.rule, l.rule.height());
    // Drawn INSIDE the reserved band, so it never overwrites a terminal row.
    try testing.expect(l.rule.top >= l.band.top);
}

test "T1530: a pane too short for a header gets none, and pays no inset" {
    const m = Metrics.forScale(1.0);
    const short: Rect = .{ .left = 0, .top = 0, .right = 800, .bottom = m.minimumHeight() - 1 };
    try testing.expect(layout(short, m) == null);
    try testing.expectEqual(@as(i32, 0), inset(short, m));
    // And the pane one pixel taller does get one, so the threshold is where
    // it claims to be rather than somewhere nearby.
    const ok: Rect = .{ .left = 0, .top = 0, .right = 800, .bottom = m.minimumHeight() };
    try testing.expect(layout(ok, m) != null);
}

test "T1530: a pane too narrow for the controls gets no header" {
    const m = Metrics.forScale(1.0);
    const narrow: Rect = .{ .left = 0, .top = 0, .right = m.minimumWidth() - 1, .bottom = 600 };
    try testing.expect(layout(narrow, m) == null);
    try testing.expectEqual(@as(i32, 0), inset(narrow, m));
    const ok: Rect = .{ .left = 0, .top = 0, .right = m.minimumWidth(), .bottom = 600 };
    const l = layout(ok, m).?;
    // At the exact minimum the title collapses to nothing but the grip and
    // the button still do not overlap, which is what the minimum means.
    try testing.expect(l.grip.right <= l.button.left);
}

test "T1530: the whole band drags, and the button is not part of it" {
    const m = Metrics.forScale(1.0);
    const l = layout(slot_1x, m).?;
    // The title area drags: the grip is a hint, not the only target.
    try testing.expectEqual(Hit.drag, hitTest(l, l.title.left + 4, l.band.top + 6));
    try testing.expectEqual(Hit.drag, hitTest(l, l.grip.left + 1, l.band.top + 6));
    // The button is itself, not the start of a drag.
    try testing.expectEqual(
        Hit.button,
        hitTest(l, l.button.left + @divFloor(m.button, 2), l.button.top + @divFloor(m.button, 2)),
    );
}

test "T1530: a point below the band is the terminal's, not the header's" {
    const m = Metrics.forScale(1.0);
    const l = layout(slot_1x, m).?;
    try testing.expectEqual(Hit.none, hitTest(l, 400, l.band.bottom));
    try testing.expectEqual(Hit.none, hitTest(l, 400, l.band.top - 1));
    try testing.expectEqual(Hit.none, hitTest(l, l.band.left - 1, l.band.top + 2));
    try testing.expectEqual(Hit.none, hitTest(l, l.band.right, l.band.top + 2));
}

test "T1530: two stacked panes each get their own band, at their own top" {
    const m = Metrics.forScale(1.0);
    const top: Rect = .{ .left = 0, .top = 0, .right = 800, .bottom = 300 };
    const bottom: Rect = .{ .left = 0, .top = 305, .right = 800, .bottom = 605 };
    const lt = layout(top, m).?;
    const lb = layout(bottom, m).?;
    try testing.expectEqual(@as(i32, 0), lt.band.top);
    try testing.expectEqual(@as(i32, 305), lb.band.top);
    // A point in the lower pane's band is not in the upper pane's.
    try testing.expectEqual(Hit.none, hitTest(lt, 400, 310));
    try testing.expectEqual(Hit.drag, hitTest(lb, 400, 310));
}

test "T4273: the pane header is 30pt, taller than rearrange mode's 24pt" {
    try testing.expectEqual(@as(i32, 30), Metrics.forStyle(.pane, 1.0).height);
    try testing.expectEqual(@as(i32, 45), Metrics.forStyle(.pane, 1.5).height);
    try testing.expectEqual(Metrics.forScale(1.0), Metrics.forStyle(.rearrange, 1.0));
    const slot: Rect = .{ .left = 0, .top = 0, .right = 800, .bottom = 600 };
    try testing.expectEqual(@as(i32, 30), inset(slot, Metrics.forStyle(.pane, 1.0)));
}

test "T4273: the pane header wins over rearrange mode's, and neither shows by default" {
    try testing.expectEqual(@as(?Style, .pane), styleFor(true, false));
    try testing.expectEqual(@as(?Style, .pane), styleFor(true, true));
    try testing.expectEqual(@as(?Style, .rearrange), styleFor(false, true));
    try testing.expectEqual(@as(?Style, null), styleFor(false, false));
}

test "T4273: a click on the pane header focuses; on rearrange mode's it does not" {
    try testing.expect(clickFocuses(.pane));
    try testing.expect(!clickFocuses(.rearrange));
}

test "T4273: the dim directory is dropped when it only repeats the title" {
    try testing.expectEqualStrings("~/src", secondary("vim", "~/src").?);
    try testing.expectEqual(@as(?[]const u8, null), secondary("~/src", "~/src"));
    try testing.expectEqual(@as(?[]const u8, null), secondary("C:/Work", "c:/work"));
    try testing.expectEqual(@as(?[]const u8, null), secondary("vim", null));
    try testing.expectEqual(@as(?[]const u8, null), secondary("vim", "  "));
}

test "T4273: the pane header's glyph, title and close button keep their order" {
    const m = Metrics.forStyle(.pane, 1.0);
    const l = layout(.{ .left = 0, .top = 0, .right = 600, .bottom = 400 }, m).?;
    try testing.expect(l.grip.right <= l.title.left);
    try testing.expect(l.title.right <= l.button.left);
    try testing.expectEqual(@as(i32, 600 - 10), l.button.right);
    try testing.expectEqual(Hit.button, hitTest(l, l.button.left + 2, l.button.top + 2));
    try testing.expectEqual(Hit.drag, hitTest(l, l.title.left + 2, 15));
}

test "T4275: a live page is named by its own <title>; a template page by its file" {
    try testing.expectEqualStrings("Example Domain", viewerTitle(.web, "Example Domain", "example.com"));
    try testing.expectEqualStrings("My Page", viewerTitle(.html, "My Page", "page.html"));
    // No title yet (or a blank one): the strip's name stands.
    try testing.expectEqualStrings("page.html", viewerTitle(.html, null, "page.html"));
    try testing.expectEqualStrings("page.html", viewerTitle(.html, "  ", "page.html"));
    // A template page's <title> names the renderer, never the document.
    try testing.expectEqualStrings("README.md", viewerTitle(.document, "viewer", "README.md"));
    try testing.expectEqualStrings("Changes", viewerTitle(.diff, "viewer", "Changes"));
}

test "T4275: the dim part is the host, the file, the folder, or nothing" {
    try testing.expectEqualStrings("localhost:8080", viewerSecondary(.web, "http://localhost:8080/a/b?q=1", null, null, true).?);
    try testing.expectEqualStrings("example.com", viewerSecondary(.web, "https://example.com", null, null, false).?);
    // A titled page: its file. Untitled: the file is the title, so the folder.
    try testing.expectEqualStrings("page.html", viewerSecondary(.html, null, "C:\\Users\\me\\site\\page.html", "~\\site", true).?);
    try testing.expectEqualStrings("~\\site", viewerSecondary(.html, null, "C:\\Users\\me\\site\\page.html", "~\\site", false).?);
    try testing.expectEqualStrings("~\\docs", viewerSecondary(.document, null, "C:\\Users\\me\\docs\\a.md", "~\\docs", false).?);
    try testing.expectEqual(@as(?[]const u8, null), viewerSecondary(.diff, "git-status:", null, null, false));
}

test "T4275: host and port come out of a URL, userinfo and path left behind" {
    try testing.expectEqualStrings("127.0.0.1:5173", hostPort("http://127.0.0.1:5173/"));
    try testing.expectEqualStrings("example.com", hostPort("https://user:pw@example.com/x#y"));
    try testing.expectEqualStrings("[::1]:80", hostPort("http://[::1]:80/"));
    try testing.expectEqualStrings("about:blank", hostPort("about:blank"));
    try testing.expectEqualStrings("file:///C:/x", hostPort("file:///C:/x"));
}

test "T4275: a path's file and folder, either separator, drive roots kept" {
    try testing.expectEqualStrings("page.html", baseName("C:\\site\\page.html"));
    try testing.expectEqualStrings("page.html", baseName("/srv/site/page.html"));
    try testing.expectEqualStrings("C:\\site", folderOf("C:\\site\\page.html").?);
    try testing.expectEqualStrings("C:\\", folderOf("C:\\page.html").?);
    try testing.expectEqualStrings("/", folderOf("/page.html").?);
    try testing.expectEqual(@as(?[]const u8, null), folderOf("page.html"));
}

test "T4275: the favicon's corners are rounded and its middle is whole" {
    try testing.expectEqual(@as(f32, 1), roundedCoverage(10, 10, 21, 4));
    try testing.expectEqual(@as(f32, 1), roundedCoverage(0, 10, 21, 4));
    try testing.expectEqual(@as(f32, 0), roundedCoverage(0, 0, 21, 4));
    try testing.expectEqual(@as(f32, 0), roundedCoverage(20, 20, 21, 4));
    try testing.expectEqual(@as(f32, 1), roundedCoverage(0, 0, 21, 0));
    const edge = roundedCoverage(1, 1, 21, 4);
    try testing.expect(edge > 0 and edge <= 1);
}

test "T4304: a tabbed header's strip runs from the glyph to short of the (i), which keeps its room" {
    for ([_]f32{ 1.0, 1.25, 1.5, 2.0 }) |scale| {
        const m = Metrics.forStyle(.pane, scale);
        const base = withMore(layout(.{ .left = 0, .top = 0, .right = 800, .bottom = 600 }, m).?, m);
        const strip = tabStrip(base, m);
        const with_info = withInfo(base, m);
        try testing.expectEqual(base.grip.left, strip.left);
        // No banner on show: the strip still stops where it would with one.
        try testing.expectEqual(with_info.title.right, strip.right);
        try testing.expectEqual(strip, tabStrip(with_info, m));
        try testing.expect(strip.right + m.gap <= with_info.info.?.left);
        // Above the rule, inside the band.
        try testing.expectEqual(base.rule.top, strip.bottom);
    }
}

test "T4304: the tab is a drag surface, its close a button" {
    try testing.expectEqual(Cursor.move, cursorFor(false, .tab).?);
    try testing.expect(cursorFor(false, .tab_close) == null);
}
