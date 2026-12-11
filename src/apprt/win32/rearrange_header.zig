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
};

/// `l` with the pane header's banner button placed (T4274, Mac
/// `PaneHeaderBar`'s (i)): a `m.button` square one gap left of the close
/// button, the title giving up the room. Mac shows it only on a pane that
/// has a banner, so the caller asks only then.
pub fn withInfo(l: Layout, m: Metrics) Layout {
    var out = l;
    const right = l.button.left - m.gap;
    const info: Rect = .{ .left = right - m.button, .top = l.button.top, .right = right, .bottom = l.button.bottom };
    // Too narrow for the title to keep anything: no (i) rather than one
    // painted over the glyph.
    if (info.left < l.grip.right + m.gap) return l;
    out.info = info;
    out.title.right = @max(out.title.left, info.left - m.gap);
    return out;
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
        .drag => .move,
        .button, .info, .none => null,
    };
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
