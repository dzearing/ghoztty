//! Settings' buttons (T4560): the text push buttons on Advanced > Config file
//! and Remote Machines, and the (i) / Reset marks on a row - every one of
//! them painted by the shared components (`text_button_paint` for a label,
//! `chrome_button_paint` for a mark) and lit by the pointer.
//!
//! Before this the two pages each carried a private `button()` that drew a
//! bordered field-coloured box with no hover, and the window drew its marks
//! as bare coloured glyphs: the only buttons on the platform that did not
//! answer the pointer. Split from `SettingsWindow.zig`, which sits at its
//! line ceiling.

const std = @import("std");

const SettingsWindow = @import("SettingsWindow.zig");
const layout = @import("settings_window_layout.zig");
const panel_theme = @import("panel_theme.zig");
const text_button = @import("text_button.zig");
const text_button_paint = @import("text_button_paint.zig");
const chrome_button_paint = @import("chrome_button_paint.zig");
const w32 = @import("win32.zig");

const Rect = layout.Rect;
const Hit = SettingsWindow.Hit;

/// Which hit the pointer is over, kept by identity rather than by the hit
/// itself: a hit's `key` borrows a slice from state a refresh can free.
pub const HotId = struct {
    kind: Hit.Kind,
    index: usize,
    key_hash: u64,

    pub fn of(h: Hit) HotId {
        return .{ .kind = h.kind, .index = h.index, .key_hash = std.hash.Wyhash.hash(0, h.key) };
    }

    pub fn eql(a: HotId, b: HotId) bool {
        return a.kind == b.kind and a.index == b.index and a.key_hash == b.key_hash;
    }
};

/// Record the hit now under the pointer (`over`, null when none). True when
/// it changed, so the window repaints the button it left and the one it is
/// on.
pub fn track(w: *SettingsWindow, over: ?Hit) bool {
    const next: ?HotId = if (over) |h| HotId.of(h) else null;
    const same = if (w.hot_hit) |a| (if (next) |b| a.eql(b) else false) else next == null;
    if (same) return false;
    w.hot_hit = next;
    return true;
}

fn isHot(w: *const SettingsWindow, h: Hit) bool {
    const a = w.hot_hit orelse return false;
    return a.eql(HotId.of(h));
}

/// What a button records when clicked: the hit, without the rect this module
/// lays out for it.
pub const Target = struct {
    kind: Hit.Kind,
    key: []const u8 = "",
    index: usize = 0,

    fn hit(t: Target, r: Rect) Hit {
        return .{ .rect = r, .kind = t.kind, .key = t.key, .index = t.index };
    }
};

fn surface(p: panel_theme.Panel) text_button.Surface {
    return .{ .color = p.bg, .accent = p.accent };
}

fn box(r: Rect) text_button.Rect {
    return .{ .left = r.x, .top = r.y, .right = r.x + r.w, .bottom = r.y + r.h };
}

/// A text push button whose RIGHT edge is `right`, centred on `band`, that
/// records `t`. Returns its width.
pub fn text(w: *SettingsWindow, hdc: w32.HDC, p: panel_theme.Panel, right: i32, top: i32, band: i32, label: []const u8, t: Target, draw: bool) i32 {
    const tw = w.text.measure(hdc, label, .{}, .caption).cx;
    const bw = text_button.width(tw, w.scale);
    const bh = text_button.height(w.scale);
    const r: Rect = .{ .x = right - bw, .y = top + @divTrunc(band - bh, 2), .w = bw, .h = bh };
    if (draw) {
        const hh = t.hit(r);
        const sp = text_button_paint.frame(hdc, w.scale, box(r), .right, tw, .{
            .state = if (isHot(w, hh)) .hover else .normal,
            .surface = surface(p),
        });
        const ch = w.text.lineHeight(.caption);
        _ = w.text.drawText(hdc, sp.text_left, r.y + @divTrunc(r.h - ch, 2), label, .{}, .caption, text_button_paint.inkRef(sp), true);
        w.hit(hh);
    }
    return bw;
}

/// A row's mark button - the (i) doc toggle or Reset - at `x`, centred on
/// `band`, `size` square; `active` latches it on (the doc it toggles is
/// shown). Records `t`. Returns the width it took, with the gap after it.
pub fn mark(w: *SettingsWindow, hdc: w32.HDC, p: panel_theme.Panel, x: i32, top: i32, band: i32, size: i32, glyph: []const u8, active: bool, t: Target) i32 {
    const r: Rect = .{ .x = x, .y = top + @divTrunc(band - size, 2), .w = size, .h = size };
    const hh = t.hit(r);
    const st: chrome_button_paint.State = if (isHot(w, hh)) .hover else if (active) .active else .normal;
    const sp = chrome_button_paint.frame(hdc, w.scale, box(r), .{
        .variant = .compact,
        .state = st,
        .surface = surface(p),
    });
    const gw = w.text.measure(hdc, glyph, .{}, .body).cx;
    const lh = w.text.lineHeight(.body);
    const sq = sp.square;
    _ = w.text.drawText(hdc, sq.left + @divTrunc(sq.width() - gw, 2), sq.top + @divTrunc(sq.height() - lh, 2), glyph, .{}, .body, chrome_button_paint.inkRef(sp), true);
    w.hit(hh);
    return size + layout.px(layout.dip.tight, w.scale);
}
