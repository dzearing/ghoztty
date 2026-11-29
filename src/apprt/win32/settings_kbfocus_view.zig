//! The Settings window's keyboard focus (T2678) - the window half: which of
//! the painted controls Tab reaches, landing on one, Space/Enter acting on it,
//! and the focus ring. The walk itself (reading order, scroll-when-off-the-end)
//! is `settings_kbfocus.zig`, which is unit tested in every lane.
//!
//! A text control Tab lands on is edited, exactly as a click on it would edit
//! it; any other control (info, Reset, a chip's remove, a toggle, a menu...)
//! takes focus without acting, draws the design system's focus ring, and acts
//! on Space or Enter through the same path a click takes.
const std = @import("std");
const w32 = @import("win32.zig");
const SettingsWindow = @import("SettingsWindow.zig");
const kbfocus = @import("settings_kbfocus.zig");
const layout = @import("settings_window_layout.zig");
const notes_render = @import("whats_new_notes.zig");

const Hit = SettingsWindow.Hit;
const Rect = layout.Rect;

/// The focused control, by identity rather than by pointer: the hit list is
/// rebuilt on every paint and a refresh frees the keys it pointed into.
pub const Target = struct {
    kind: Hit.Kind = .field,
    key_buf: [128]u8 = undefined,
    key_len: usize = 0,
    index: usize = 0,
    /// The control's vertical centre in list-content coordinates (scroll
    /// added), so a walk from a control that vanished - Reset, once the key
    /// is reset - carries on from where it was.
    anchor: i32 = 0,

    pub fn key(self: *const Target) []const u8 {
        return self.key_buf[0..self.key_len];
    }

    pub fn matches(self: *const Target, h: Hit) bool {
        return h.kind == self.kind and h.index == self.index and std.mem.eql(u8, h.key, self.key());
    }

    fn of(h: Hit, scroll: i32) Target {
        var t: Target = .{ .kind = h.kind, .index = h.index, .anchor = h.rect.y + @divTrunc(h.rect.h, 2) + scroll };
        t.key_len = @min(h.key.len, t.key_buf.len);
        @memcpy(t.key_buf[0..t.key_len], h.key[0..t.key_len]);
        return t;
    }
};

/// The controls Tab reaches: everything in the list a click acts on, except
/// a slider's track (its stepper or field is the keyboard's way to change the
/// value) and the change toast, which times out from under a walk.
pub fn focusable(kind: Hit.Kind) bool {
    return switch (kind) {
        .filter, .field, .add_field, .reset, .info, .open, .chip_remove, .toggle, .choice, .reveal, .guide_link => true,
        .check_updates, .pane_style => true,
        .open_editor, .reveal_file, .open_source, .restore_menu, .show_file => true,
        .theme_mode, .theme_tab, .theme_filter, .theme_tile, .theme_all => true,
        .step_up, .step_down, .color_well, .color_reset, .flag => true,
        .new_remote_window, .host_settings => true,
        .sf_add, .sf_shell, .sf_folder, .sf_remove => true,
        .page, .config_link, .search_clear, .slider => false,
        .toast_body, .toast_show, .toast_undo, .toast_dismiss => false,
    };
}

fn box(r: Rect) kbfocus.Box {
    return .{ .x = r.x, .y = r.y, .w = r.w, .h = r.h };
}

fn visibleIn(r: Rect, view: Rect) bool {
    return r.y + r.h > view.y and r.y < view.y + view.h and r.x + r.w > view.x and r.x < view.x + view.w;
}

/// The painted hit the target names, if it is painted.
pub fn focusedHit(w: *const SettingsWindow) ?Hit {
    const t = w.kb orelse return null;
    for (w.hits.items) |h| if (t.matches(h)) return h;
    return null;
}

/// Tab (`back` false) or Shift+Tab, from wherever focus is now.
pub fn tab(w: *SettingsWindow, back: bool) void {
    // From a field: Tab is the field's own way out (it commits), then on.
    if (w.edit_key) |k| if (w.kb == null) {
        for (w.hits.items) |h| if ((h.kind == .field or h.kind == .add_field) and std.mem.eql(u8, h.key, k)) {
            w.kb = Target.of(h, w.scroll);
            break;
        };
    };
    if (w.focus == .theme_filter and w.kb == null) {
        for (w.hits.items) |h| if (h.kind == .theme_filter) {
            w.kb = Target.of(h, w.scroll);
            break;
        };
    }
    var boxes: std.ArrayListUnmanaged(kbfocus.Box) = .empty;
    defer boxes.deinit(w.gpa);
    var which: std.ArrayListUnmanaged(usize) = .empty;
    defer which.deinit(w.gpa);
    var order: std.ArrayListUnmanaged(usize) = .empty;
    defer order.deinit(w.gpa);

    // Each pass sees the controls as last painted; a scroll repaints before
    // the next pass. Sixteen page-scrolls covers the longest page.
    var pass: usize = 0;
    while (pass < 16) : (pass += 1) {
        w.paintNow();
        const f = w.frame();
        boxes.clearRetainingCapacity();
        which.clearRetainingCapacity();
        for (w.hits.items, 0..) |h, i| {
            if (!focusable(h.kind) or !visibleIn(h.rect, f.list)) continue;
            boxes.append(w.gpa, box(h.rect)) catch return;
            which.append(w.gpa, i) catch return;
        }
        order.resize(w.gpa, boxes.items.len) catch return;
        kbfocus.readingOrder(boxes.items, order.items, layout.px(6, w.scale));

        var current: ?usize = null;
        var anchor: ?i32 = null;
        if (w.kb) |t| {
            anchor = t.anchor - w.scroll;
            for (order.items, 0..) |o, pos| if (t.matches(w.hits.items[which.items[o]])) {
                current = pos;
                break;
            };
        }
        const max_scroll = @max(0, w.content_h - f.list.h);
        const more = if (back) w.scroll > 0 else w.scroll < max_scroll;
        switch (kbfocus.step(boxes.items, order.items, current, anchor, !back, more)) {
            .stop => |pos| return land(w, w.hits.items[which.items[order.items[pos]]]),
            .search => return toSearch(w),
            .scroll => {
                const before = w.scroll;
                const page: i32 = @max(1, @divTrunc(f.list.h * 3, 4));
                w.scrollBy(if (back) -page else page);
                if (w.scroll == before) return toSearch(w);
            },
        }
    }
    toSearch(w);
}

/// Focus `h`: edit it if it is a text control, else hold the focus ring on it.
fn land(w: *SettingsWindow, h: Hit) void {
    // Copied first: leaving a field commits it, and the write's refresh
    // frees the key `h` points into.
    const t = Target.of(h, w.scroll);
    const same_field = (t.kind == .field or t.kind == .add_field) and w.edit_key != null and std.mem.eql(u8, w.edit_key.?, t.key());
    // A refused value holds its field: Tab does not walk off it (T3907).
    if (!same_field and w.commitHolds()) return;
    w.kb = t;
    switch (t.kind) {
        .field, .add_field => {
            if (!same_field and !w.beginEdit(t.key())) w.focus = .control;
        },
        .theme_filter => {
            w.focus = .theme_filter;
            w.theme_filter.end();
        },
        else => w.focus = .control,
    }
    const f = w.frame();
    const d = kbfocus.intoView(box(h.rect), f.list.y, f.list.y + f.list.h, layout.px(layout.dip.gap, w.scale));
    if (d != 0) w.scrollBy(d);
    w.invalidate();
}

/// Back to the Search box (the walk's two ends, and Esc on a control).
pub fn toSearch(w: *SettingsWindow) void {
    if (w.commitHolds()) return;
    w.kb = null;
    w.focus = .search;
    w.invalidate();
}

/// Space or Enter on the focused control: what a click on it does.
pub fn activate(w: *SettingsWindow) void {
    w.paintNow();
    const h = focusedHit(w) orelse return;
    const pt = w.reachablePoint(h) orelse return;
    w.onLeftDown(pt.x, pt.y);
    // A slider is not focusable, so a press never starts a drag here.
}

/// The mouse took over: no ring until the next Tab (Windows' own focus-visual
/// rule, `UISF_HIDEFOCUS`).
pub fn dropForMouse(w: *SettingsWindow) void {
    w.kb = null;
    if (w.focus == .control) w.focus = .search;
}

/// The design system's focused state (win32-design-system.md, "Keyboard focus
/// is always visible"): a 2 DIP accent ring inset 1 DIP inside the control's
/// painted square. Text fields draw their own focused border, so they get no
/// second ring.
pub fn paintRing(w: *SettingsWindow, hdc: w32.HDC, accent: u32) void {
    if (w.focus != .control) return;
    const h = focusedHit(w) orelse return;
    const f = w.frame();
    const saved = w32.SaveDC(hdc);
    defer _ = w32.RestoreDC(hdc, saved);
    _ = w32.IntersectClipRect(hdc, f.list.x, f.list.y, f.list.x + f.list.w, f.list.y + f.list.h);
    const inset = layout.px(1, w.scale);
    const t = @max(2, layout.px(2, w.scale));
    const r: Rect = .{ .x = h.rect.x + inset, .y = h.rect.y + inset, .w = h.rect.w - 2 * inset, .h = h.rect.h - 2 * inset };
    if (r.w <= 2 * t or r.h <= 2 * t) return;
    const fill = notes_render.fillRect;
    fill(hdc, .{ .x = r.x, .y = r.y, .w = r.w, .h = t }, accent);
    fill(hdc, .{ .x = r.x, .y = r.y + r.h - t, .w = r.w, .h = t }, accent);
    fill(hdc, .{ .x = r.x, .y = r.y + t, .w = t, .h = r.h - 2 * t }, accent);
    fill(hdc, .{ .x = r.x + r.w - t, .y = r.y + t, .w = t, .h = r.h - 2 * t }, accent);
}
