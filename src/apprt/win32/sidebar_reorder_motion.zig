const PaneSidebar = @import("PaneSidebar.zig");

const std = @import("std");
const builtin = @import("builtin");
const build_config = @import("../../build_config.zig");
const w32 = @import("win32.zig");
const brush_cache = @import("brush_cache.zig");
const clipboard_open = @import("clipboard_open.zig");
const FrameClock = @import("FrameClock.zig");
const frame_clock = @import("frame_clock.zig");
const pane_sidebar = @import("pane_sidebar.zig");
const outline = @import("pane_sidebar_outline.zig");
const IpcHandlers = @import("IpcHandlers.zig");
const tips = @import("pane_sidebar_tips.zig");
const sidebar_prefs = @import("pane_sidebar_prefs.zig");
const configpkg = @import("../../config.zig");
const shared_mod = @import("pane_sidebar_shared.zig");
const row_menu = @import("pane_sidebar_menu.zig");
const add_rules = @import("pane_sidebar_add.zig");
const rename_rules = @import("pane_sidebar_rename.zig");
const search_field = @import("pane_sidebar_search.zig");
const scroll_mod = @import("pane_sidebar_scroll.zig");
const motion = @import("pane_sidebar_motion.zig");
const child_comp = @import("child_comp.zig");
const sheen_comp = @import("pane_sidebar_sheen_comp.zig");
const sheen_layers = @import("pane_sidebar_sheen_layers.zig");
const reorder_comp = @import("pane_sidebar_reorder_comp.zig");
const comp_overlay = @import("../../renderer/comp_overlay.zig");
const reorder = @import("pane_sidebar_reorder.zig");
const pane_sidebar_order = @import("pane_sidebar_order.zig");
const window_order = @import("pane_sidebar_window_order.zig");
const cross_drop = @import("pane_sidebar_cross_drop.zig");
const transition = @import("pane_sidebar_transition.zig");
const xf = @import("pane_sidebar_xfade.zig");
const list_comp = @import("pane_sidebar_transition_comp.zig");
const Dib32 = @import("dib32.zig");
const rim_cache_mod = @import("pane_sidebar_rim_cache.zig");
const card_surface = @import("pane_sidebar_card_surface.zig");
const desk_palette = @import("desk_palette.zig");
const chrome_comp = @import("chrome_comp.zig");
const App = @import("App.zig");
const toc = @import("viewer_toc_layout.zig");
const color_math = @import("color_math.zig");
const pane_hue = @import("pane_hue.zig");
const chrome_theme = @import("chrome_theme.zig");
const system_colors = @import("system_colors.zig");
const tooltip_window = @import("tooltip_window.zig");
const banner_card = @import("banner_card.zig");
const type_ramp = @import("type_ramp.zig");
const list_selection = @import("list_selection.zig");
const icon_button = @import("icon_button.zig");
const icon_button_paint = @import("icon_button_paint.zig");
const pane_elevation = @import("pane_elevation.zig");
const pane_drop = @import("pane_drop.zig");
const drop_highlight = @import("drop_highlight.zig");
const PaneView = @import("PaneView.zig");
const Window = @import("Window.zig");
const PaneDesk = @import("PaneDesk.zig");
const gutter_bar = @import("gutter_bar.zig");
const gutter_bar_dc = @import("gutter_bar_dc.zig");
const sidebar_symbol = @import("sidebar_symbol.zig");
const sidebar_symbol_dc = @import("sidebar_symbol_dc.zig");
const dashed_well_dc = @import("dashed_well_dc.zig");
const busy_light = @import("busy_light.zig");
const sidebar_refresh = @import("sidebar_refresh.zig");
const sidebar_entries = @import("sidebar_entries.zig");
const sidebar_drop_paint = @import("sidebar_drop_paint.zig");
const pane_roster = @import("pane_roster.zig");

const DragMotion = PaneSidebar.DragMotion;
const TIMER_REORDER = PaneSidebar.TIMER_REORDER;
const TIMER_SETTLE = PaneSidebar.TIMER_SETTLE;
const Theme = PaneSidebar.Theme;
const join_fade_ms = PaneSidebar.join_fade_ms;
const log = PaneSidebar.log;
const trayHeaderRect = PaneSidebar.trayHeaderRect;
const tray_fade_ms = PaneSidebar.tray_fade_ms;

// -------------------------------------------------------------------------
// Reorder motion (T2304; Mac `PaneSidebarShift`, `PaneSidebarRowDrag`)
// -------------------------------------------------------------------------

/// Where a live pane drag stands for this sidebar: the pane, and - when a
/// release now would land HERE - the list or tray index it would land at, as
/// the resolver counts it. `pointer_y` (screen) moves a row held by the
/// pointer, which only a drag of this sidebar's own row has.
pub const DragAt = struct {
    pane: *const PaneView,
    list: ?usize = null,
    stash: ?usize = null,
    pointer_y: ?i32 = null,
    /// The rail tile (its group key) a release now would join (T2449).
    join: ?u64 = null,
};

/// A pane drag moved (T2304): slide the rows to make room for it, and move
/// the held row with the pointer.
pub fn noteDrag(self: *PaneSidebar, at: DragAt) void {
    if (self.drag) |d| {
        const settling = if (d.held) |h| h.settle != null else false;
        if (d.pane != at.pane or settling) {
            self.endSettleComp();
            self.drag = null;
        }
    }
    if (self.drag == null) self.drag = .{ .pane = at.pane };
    const d = &self.drag.?;
    if (d.held) |*h| if (at.pointer_y) |py| {
        var pt = w32.POINT{ .x = 0, .y = py };
        _ = w32.ScreenToClient(self.hwnd, &pt);
        h.dy = pt.y - h.press_y;
    };

    self.setJoinTile(at.join);

    // The sequence: this window's list rows, the tray's header, its tray.
    const l = self.currentLayout();
    // A stash drop here with nothing stashed lands in the empty tray, which
    // lights up for it (T2358) - the window's drop preview leaves it alone.
    self.setTrayHot(at.stash != null and l.drop_slot != null, App.clientAreaAnimationsEnabled());
    var seq: [pane_sidebar.max_items]usize = undefined;
    const q = self.dragSequence(&l, &seq);
    var in_list: ?usize = null;
    var in_tray: ?usize = null;
    for (seq[0..q.len], 0..) |ei, k| if (self.entries.items[ei].pane == at.pane) {
        if (k < q.list) in_list = k else in_tray = k - q.list;
    };
    const was = d.slide;
    d.slide = reorder.slide(
        q.list,
        in_list,
        in_tray,
        at.list,
        if (at.stash) |s| reorder.trayTargetWithout(s, in_tray) else null,
    );
    if (!std.meta.eql(was, d.slide)) {
        if (d.slide) |sl| {
            log.info("pane sidebar drag slide source={?d} target={?d} list={d}", .{ sl.source, sl.target, q.list });
        } else log.info("pane sidebar drag slide none", .{});
    }

    const now = w32.GetTickCount64();
    const animate = App.clientAreaAnimationsEnabled();
    const pitch: f64 = @floatFromInt(rowPitch(&l, seq[0..q.len]));
    const header_rows: i32 = if (d.slide) |sl| sl.rows(reorder.trayIndex(q.list, null)) else 0;
    d.header.retarget(@as(f64, @floatFromInt(header_rows)) * pitch, now, animate);
    for (seq[0..q.len], 0..) |ei, k| {
        const k_seq = if (k < q.list) k else reorder.trayIndex(q.list, k - q.list);
        const rows: i32 = if (d.slide) |sl| sl.rows(k_seq) else 0;
        const tw = shiftFor(d, self.entries.items[ei].pane) orelse continue;
        tw.retarget(@as(f64, @floatFromInt(rows)) * pitch, now, animate);
    }
    _ = w32.InvalidateRect(self.hwnd, null, 0);
    self.armReorderClock();
}

/// The entries of this window's list (`list` of them, in the list's order)
/// then of its tray, as indices into `entries`: the rows a drop here lands
/// among, and the ones that slide. A folded row has no place.
pub fn dragSequence(self: *PaneSidebar, l: *const pane_sidebar.Layout, out: []usize) struct { len: usize, list: usize } {
    var n: usize = 0;
    const count = @min(l.count, self.entries.items.len);
    for (0..count) |i| {
        const e = self.entries.items[i];
        if (!e.own or e.section != .grid or !l.shown(i) or n == out.len) continue;
        out[n] = i;
        n += 1;
    }
    const list = n;
    for (0..count) |i| {
        const e = self.entries.items[i];
        if (!e.own or e.section != .stashed or !l.shown(i) or n == out.len) continue;
        out[n] = i;
        n += 1;
    }
    return .{ .len = n, .list = list };
}

/// How far a row slides to make room: one row's place - from one row's top
/// to the next's, the gap between them included - else a row's height.
pub fn rowPitch(l: *const pane_sidebar.Layout, seq: []const usize) i32 {
    var best: i32 = 0;
    var k: usize = 1;
    while (k < seq.len) : (k += 1) {
        const d = l.items[seq[k]].top - l.items[seq[k - 1]].top;
        if (d > 0 and (best == 0 or d < best)) best = d;
    }
    if (best > 0) return best;
    return if (seq.len > 0) l.items[seq[0]].height() else 0;
}

/// The slide of `pane`'s row, made when first asked for.
pub fn shiftFor(d: *DragMotion, pane: *const PaneView) ?*reorder.Tween {
    for (d.shifts[0..d.shift_count]) |*s| if (s.pane == pane) return &s.tween;
    if (d.shift_count == d.shifts.len) return null;
    d.shifts[d.shift_count] = .{ .pane = pane, .tween = .{} };
    d.shift_count += 1;
    return &d.shifts[d.shift_count - 1].tween;
}

/// The drag ended - dropped or cancelled. Nothing slides back: the drop
/// re-lays the list out where the rows were drawn (Mac: no animation once the
/// drag ends). A held row glides from where it was drawn to where it lands,
/// read off the layout each frame, so it arrives at the place the drop gave
/// it whenever the roster catches up.
pub fn endDragMotion(self: *PaneSidebar) void {
    if (self.drag) |*d| {
        d.slide = null;
        d.shift_count = 0;
        d.header = .{};
        if (d.held) |*h| if (h.drawn_top) |top| if (h.settle == null) {
            const origin = h.laid_top orelse top;
            h.settle = .{ .from = top, .origin = origin, .start_ms = w32.GetTickCount64() };
            // T2848: a held row already on the tree settles there.
            self.settle_comp = self.reorders.holds(@intFromPtr(d.pane));
            log.info("pane sidebar row settle from={d} origin={d} comp={d}", .{ top, origin, @intFromBool(self.settle_comp) });
            _ = w32.InvalidateRect(self.hwnd, null, 0);
            if (self.settle_comp) self.armSettleTimer(reorder.settle_hold_ms) else self.armReorderClock();
            return;
        };
        self.drag = null;
        _ = w32.InvalidateRect(self.hwnd, null, 0);
    }
}

/// Slide `l`'s rows (and the tray's header) where the drag has them at
/// `now`, and answer the row it lifts out: the dragged pane's own, while it
/// is held, or while a drop here would take it from its place.
pub fn applyDragMotion(self: *PaneSidebar, l: *pane_sidebar.Layout, now: u64) ?usize {
    const d = if (self.drag) |*x| x else return null;
    const count = @min(l.count, self.entries.items.len);
    const lifts = d.held != null or (if (d.slide) |sl| sl.source != null else false);
    var lifted: ?usize = null;
    for (0..count) |i| {
        const pane = self.entries.items[i].pane;
        if (pane == d.pane and lifts) lifted = i;
        for (d.shifts[0..d.shift_count]) |s| if (s.pane == pane) {
            const dy: i32 = @intFromFloat(@round(s.tween.at(now)));
            l.items[i].top += dy;
            l.items[i].bottom += dy;
        };
    }
    const hy: i32 = @intFromFloat(@round(d.header.at(now)));
    if (hy != 0 and !l.outline) {
        if (l.section_rule) |*r| {
            r.top += hy;
            r.bottom += hy;
        }
        if (l.stashed_caption) |*r| {
            r.top += hy;
            r.bottom += hy;
        }
    }
    return lifted;
}

/// The held row, over everything else: at its laid-out place moved by the
/// pointer's travel, up or down only and kept inside the bar, lifted on clear
/// glass with a shadow - or, let go, held where it was let go until the list
/// lays out its new place, then gliding there while the lift fades (Mac
/// `ghost`, 6bd2962eb). Drawn with its own row's indent, as the list draws it.
pub fn paintHeld(self: *PaneSidebar, hdc: w32.HDC, laid: *const pane_sidebar.Layout, height: i32, t: Theme) void {
    const d = if (self.drag) |*x| x else return;
    const h = if (d.held) |*x| x else return;
    const count = @min(laid.count, self.entries.items.len);
    const i = for (0..count) |k| {
        if (self.entries.items[k].pane == d.pane) break k;
    } else return;
    const r = laid.items[i];
    if (r.width() <= 0) return;
    const clip = laid.viewport.height() > 0;
    const lo = if (clip) laid.viewport.top else 0;
    const hi = if (clip) laid.viewport.bottom else height;
    if (h.settle == null) h.laid_top = r.top;
    const gliding = if (h.settle) |s| s.glide_ms != null else false;
    const top = if (h.settle) |*s|
        s.top(r.top, self.paint_ms)
    else
        reorder.heldTop(r.top, h.dy, r.height(), lo, hi);
    if (h.settle) |s| if (!gliding and s.glide_ms != null)
        log.info("pane sidebar row glide from={d} to={d} held_ms={d}", .{ s.from, r.top, self.paint_ms -| s.start_ms });
    if (h.drawn_top != top) log.debug("pane sidebar row held top={d} indent={d}", .{ top, laid.indent[i] });
    h.drawn_top = top;
    const lift: f64 = if (h.settle) |s| 1 - transition.progress(self.paint_ms -| s.start_ms, reorder.settle_ms) else 1;
    const at: pane_sidebar.Rect = .{ .left = r.left, .top = top, .right = r.right, .bottom = top + r.height() };
    // T2803: the tree carries it; the pointer only moves it.
    if (self.paint_held_comp) {
        const s = if (h.settle) |*x| x else {
            self.reorders.moveHeld(at.left, at.top);
            return;
        };
        // T2848: let go, the tree plays the fade and the glide.
        if (self.reorders.settle(s.from, r.top, self.paint_ms -| s.start_ms, s.glide_ms, self.paint_ms)) {
            if (!gliding) if (s.glide_ms) |g| self.armSettleTimer((g + reorder.settle_ms) -| self.paint_ms + 1);
            return;
        }
        // Nothing more could be declared: the clock steps the rest.
        log.info("pane sidebar reorder comp settle refused - stepped", .{});
        self.settle_comp = false;
        _ = w32.InvalidateRect(self.hwnd, null, 0);
        self.armReorderClock();
        return;
    }
    const saved = w32.SaveDC(hdc);
    defer _ = w32.RestoreDC(hdc, saved);
    if (clip) _ = w32.IntersectClipRect(hdc, laid.viewport.left, laid.viewport.top, laid.viewport.right, laid.viewport.bottom);
    if (lift > 0) {
        const g = reorder.liftInset(at.width(), at.height());
        self.paintLiftBacking(hdc, .{
            .left = at.left - g.x,
            .top = at.top - g.y,
            .right = at.right + g.x,
            .bottom = at.bottom + g.y,
        }, lift, t);
    }
    if (laid.mode == .mini)
        self.paintTile(hdc, i, at, false, self.isEmphasized(), t)
    else
        self.paintRow(hdc, laid, i, at, false, self.isEmphasized(), t);
}

/// Under a held item - a pane's row, or a window or group - so it reads as
/// lifted over the rows it passes (Mac `PaneSidebarLiftBacking`, 6bd2962eb):
/// clear glass, untinted, so they show through it, its rim lit from above,
/// and a shadow drawn by its shape alone - all at `lift` of full strength.
pub fn paintLiftBacking(self: *PaneSidebar, hdc: w32.HDC, back: pane_sidebar.Rect, lift: f64, t: Theme) void {
    const radius = pane_sidebar.px(toc.row_corner_dip, self.scale);
    self.paintHeldShadow(hdc, back, radius, lift);
    const w = back.width();
    const h = back.height();
    if (w <= 0 or h <= 0) return;
    var o = motion.Overlay.init(@floatFromInt(w), @floatFromInt(h), @floatFromInt(radius), motion.rim_dip * @as(f64, self.scale), t.dark);
    o.tile_rim = motion.tileRim(t.dark, true);
    const dib = Dib32.create(hdc, w, h) orelse return;
    defer dib.destroy();
    const uw: usize = @intCast(w);
    for (0..@intCast(h)) |y| {
        for (dib.pixels[y * uw ..][0..uw], 0..) |*p, x| {
            const px = o.pixel(x, y);
            const a: u32 = @intFromFloat(@round(std.math.clamp(px.alpha * lift, 0, 1) * 255));
            const c: u32 = @intFromFloat(@round(std.math.clamp(px.white * lift, 0, px.alpha * lift) * 255));
            p.* = (a << 24) | (c << 16) | (c << 8) | c;
        }
    }
    _ = w32.AlphaBlend(hdc, back.left, back.top, w, h, dib.dc, 0, 0, w, h, .{
        .SourceConstantAlpha = 255,
        .AlphaFormat = w32.AC_SRC_ALPHA,
    });
}

/// The held item's shadow (Mac: radius 6 pt, 3 pt down, 0.25 black), blended
/// over whatever lies under it at `strength` of its full weight - outside its
/// shape only, which is clear glass.
pub fn paintHeldShadow(self: *PaneSidebar, hdc: w32.HDC, r: pane_sidebar.Rect, radius: i32, strength: f64) void {
    const blur = pane_sidebar.px(reorder.shadow_radius_dip, self.scale);
    const dy = pane_sidebar.px(reorder.shadow_y_dip, self.scale);
    const box: pane_sidebar.Rect = .{ .left = r.left - blur, .top = r.top - blur + dy, .right = r.right + blur, .bottom = r.bottom + blur + dy };
    const w = box.width();
    const bh = box.height();
    if (w <= 0 or bh <= 0) return;
    const dib = Dib32.create(hdc, w, bh) orelse return;
    defer dib.destroy();
    const uw: usize = @intCast(w);
    for (0..@intCast(bh)) |y| {
        for (dib.pixels[y * uw ..][0..uw], 0..) |*p, x| {
            const dist = roundRectDistance(@as(i32, @intCast(x)) - blur, @as(i32, @intCast(y)) - blur, r.width(), r.height(), radius);
            // The shape itself sits `dy` above its shadow.
            const inside = roundRectDistance(@as(i32, @intCast(x)) - blur, @as(i32, @intCast(y)) - blur + dy, r.width(), r.height(), radius) <= 0;
            const a = reorder.shadowAlpha(dist, @floatFromInt(blur), inside) * strength;
            // Black, premultiplied: only the alpha.
            p.* = @as(u32, @intFromFloat(@round(std.math.clamp(a, 0, 1) * 255))) << 24;
        }
    }
    _ = w32.AlphaBlend(hdc, box.left, box.top, w, bh, dib.dc, 0, 0, w, bh, .{
        .SourceConstantAlpha = 255,
        .AlphaFormat = w32.AC_SRC_ALPHA,
    });
}

/// How far pixel (`x`, `y`) lies outside a `w` x `h` box with corners rounded
/// to `radius` (0 inside it).
pub fn roundRectDistance(x: i32, y: i32, w: i32, h: i32, radius: i32) f64 {
    const fx = @as(f64, @floatFromInt(x)) + 0.5;
    const fy = @as(f64, @floatFromInt(y)) + 0.5;
    const rr: f64 = @floatFromInt(@max(radius, 0));
    const fw: f64 = @floatFromInt(w);
    const fh: f64 = @floatFromInt(h);
    // From the inner box the corners are drawn round, less the radius.
    const dx = @max(@max(rr - fx, fx - (fw - rr)), 0);
    const dy = @max(@max(rr - fy, fy - (fh - rr)), 0);
    return @max(@sqrt(dx * dx + dy * dy) - rr, 0);
}

/// `GHOZTTY_DEBUG_SIDEBAR_REORDER_STEPPED`: a drag's rows stay on the reorder
/// clock the way they were before T2803 - the oracle's control arm.
pub fn reorderStepSeam() bool {
    if (comptime !(builtin.mode == .Debug or builtin.mode == .ReleaseSafe)) return false;
    return std.process.hasNonEmptyEnvVarConstant("GHOZTTY_DEBUG_SIDEBAR_REORDER_STEPPED");
}

/// Hand this drag's sliding rows, and its held row, to the tree (T2803):
/// a row is captured the first time it has somewhere to slide and declared
/// once per retarget after that, the tray's header with them (T2849); the
/// held row is captured once and moved by `paintHeld`; let go, the held row
/// alone stays to settle (T2848). Anything that cannot go on the tree -
/// motion off, a transition, a window or group drag (T4012) - leaves the
/// whole drag to the paint, as before.
pub fn composeDrag(self: *PaneSidebar, laid: *const pane_sidebar.Layout, width: i32, height: i32, t: Theme) void {
    self.paint_comp_rows = .initEmpty();
    self.paint_held_comp = false;
    self.paint_header_comp = false;
    if (!self.paint_live) return;
    const d = if (self.drag) |*x| x else {
        self.reorders.dropAll();
        self.reorder_comp_all = false;
        return;
    };
    const settling = if (d.held) |h| h.settle != null else false;
    const eligible = self.paint_motion and !reorderStepSeam() and self.column == null and self.xfade == null and
        self.item_drag == null and (!settling or self.settle_comp) and laid.mode != .hidden and !(laid.mode == .mini and laid.windowTiles());
    const view: pane_sidebar.Rect = if (laid.viewport.height() > 0) laid.viewport else .{ .right = width, .bottom = height };
    if (!eligible or !self.reorders.begin(&self.comp, view, self.paint_ms)) return self.stepDrag();
    // T2848: let go, only the held row is left on the tree - the drop laid
    // the rows out where they were drawn, and the paint has them back.
    if (settling) {
        if (!self.reorders.holds(@intFromPtr(d.pane))) return self.stepDrag();
        self.reorders.dropRows();
        self.paint_held_comp = true;
        self.reorder_comp_all = true;
        return;
    }
    const emphasized = self.isEmphasized();
    const count = @min(laid.count, self.entries.items.len);
    // The held row first: were it the paint's, every composed row would
    // pass over it.
    if (d.held != null) {
        const key = @intFromPtr(d.pane);
        if (!self.reorders.holds(key)) {
            const i = for (0..count) |k| {
                if (self.entries.items[k].pane == d.pane) break k;
            } else return self.stepDrag();
            const back = self.captureDrag(laid, i, .lift, emphasized, t) orelse return self.stepDrag();
            defer self.alloc.free(back.px);
            const row = self.captureDrag(laid, i, .lifted_row, emphasized, t) orelse return self.stepDrag();
            defer self.alloc.free(row.px);
            if (!self.reorders.setHeld(&self.comp, key, back.px, row.px, back.w, back.h, back.pad, self.paint_ms)) return self.stepDrag();
        }
        self.paint_held_comp = true;
    }
    var all = true;
    for (0..count) |i| {
        if (!laid.shown(i)) continue;
        const pane = self.entries.items[i].pane;
        if (pane == d.pane) continue;
        const tw = for (d.shifts[0..d.shift_count]) |sh| {
            if (sh.pane == pane) break sh.tween;
        } else continue;
        const key = @intFromPtr(pane);
        const r = laid.items[i];
        if (self.reorders.has(key)) {
            self.reorders.follow(key, r, tw, self.paint_ms);
        } else {
            if (tw.to == 0 and tw.done(self.paint_ms)) continue;
            const c = self.captureDrag(laid, i, .row, emphasized, t) orelse {
                all = false;
                continue;
            };
            defer self.alloc.free(c.px);
            if (!self.reorders.addRow(&self.comp, key, c.px, r, tw, self.paint_ms)) {
                all = false;
                continue;
            }
        }
        self.paint_comp_rows.set(i);
    }
    if (!self.composeTrayHeader(d, laid, emphasized, t)) all = false;
    self.reorder_comp_all = all;
    if (!all) self.armReorderClock();
}

/// The tree's key for the tray's header: no pane's address is 1.
pub const tray_header_key: usize = 1;

/// The tray's header slides with the rows (`applyDragMotion`): on the tree
/// beside them (T2849), captured the first time it has somewhere to go and
/// declared once per retarget after that. False: it slides and the tree
/// cannot take it, so the clock steps it. The outline's tray never slides.
pub fn composeTrayHeader(self: *PaneSidebar, d: *const DragMotion, laid: *const pane_sidebar.Layout, emphasized: bool, t: Theme) bool {
    if (laid.outline) return true;
    const r = trayHeaderRect(laid) orelse return true;
    if (self.reorders.has(tray_header_key)) {
        self.reorders.follow(tray_header_key, r, d.header, self.paint_ms);
    } else {
        if (d.header.to == 0 and d.header.done(self.paint_ms)) return true;
        const c = self.captureDrag(laid, 0, .header, emphasized, t) orelse return false;
        defer self.alloc.free(c.px);
        if (!self.reorders.addRow(&self.comp, tray_header_key, c.px, r, d.header, self.paint_ms)) return false;
        log.info("pane sidebar reorder comp header size={d}x{d} caption={d}", .{ r.width(), r.height(), @intFromBool(laid.mode == .expanded and laid.stashed_caption != null) });
    }
    self.paint_header_comp = true;
    return true;
}

/// The drag is the paint's this time: nothing of it on the tree, and the
/// reorder clock steps whatever moves.
pub fn stepDrag(self: *PaneSidebar) void {
    self.reorders.dropAll();
    self.paint_comp_rows = .initEmpty();
    self.paint_held_comp = false;
    self.paint_header_comp = false;
    if (self.settle_comp) {
        log.info("pane sidebar reorder comp settle left the tree - stepped", .{});
        self.settle_comp = false;
        self.reorder_comp_all = true;
    }
    if (self.reorder_comp_all) {
        self.reorder_comp_all = false;
        self.armReorderClock();
    }
}

pub const DragCapture = struct { px: []u32, w: i32, h: i32, pad: [2]i32 };

/// What `captureDrag` takes of a row: the row alone at its size (a row that
/// slides), or - held, padded for its lift - the lift's glass and shadow, or
/// the row over nothing at its place on them (T2848: the lift fades on its
/// own once let go).
/// `header`: the tray's header across the viewport (T2849), not a row.
pub const CapturePart = enum { row, lift, lifted_row, header };

/// Row `i` as `paintRows` (or `paintMini`) draws it at its laid-out place,
/// as premultiplied pixels (T2803) - held, padded by `pad` around the row
/// for its lift, `part` saying which of the two pictures. The caller frees
/// `px`.
pub fn captureDrag(self: *PaneSidebar, laid: *const pane_sidebar.Layout, i: usize, part: CapturePart, emphasized: bool, t: Theme) ?DragCapture {
    const held = part == .lift or part == .lifted_row;
    const r = if (part == .header) trayHeaderRect(laid) orelse return null else laid.items[i];
    if (r.width() <= 0 or r.height() <= 0) return null;
    const g = reorder.liftInset(r.width(), r.height());
    const blur = pane_sidebar.px(reorder.shadow_radius_dip, self.scale);
    const sdy = pane_sidebar.px(reorder.shadow_y_dip, self.scale);
    const pad: [2]i32 = if (held) .{ g.x + blur, g.y + blur } else .{ 0, 0 };
    const pad_bottom: i32 = if (held) g.y + blur + sdy else 0;
    const w = r.width() + 2 * pad[0];
    const h = r.height() + pad[1] + pad_bottom;
    const screen = w32.GetDC(self.hwnd) orelse return null;
    defer _ = w32.ReleaseDC(self.hwnd, screen);
    const black = Dib32.create(screen, w, h) orelse return null;
    defer black.destroy();
    const white = Dib32.create(screen, w, h) orelse return null;
    defer white.destroy();
    @memset(black.pixels, 0);
    @memset(white.pixels, 0x00ffffff);
    for ([_]Dib32{ black, white }) |dib| {
        _ = w32.SetBkMode(dib.dc, w32.TRANSPARENT);
        _ = w32.SetViewportOrgEx(dib.dc, pad[0] - r.left, pad[1] - r.top, null);
        if (part == .lift) {
            self.paintLiftBacking(dib.dc, .{
                .left = r.left - g.x,
                .top = r.top - g.y,
                .right = r.right + g.x,
                .bottom = r.bottom + g.y,
            }, 1, t);
            continue;
        }
        if (part == .header) {
            self.paintTrayHeader(dib.dc, laid, t);
            continue;
        }
        if (laid.mode == .mini)
            self.paintTile(dib.dc, i, r, false, emphasized, t)
        else
            self.paintRow(dib.dc, laid, i, r, false, emphasized, t);
    }
    _ = w32.GdiFlush();
    const px = self.alloc.alloc(u32, black.pixels.len) catch return null;
    reorder_comp.matte(black.pixels, white.pixels, px);
    return .{ .px = px, .w = w, .h = h, .pad = pad };
}

pub fn armReorderClock(self: *PaneSidebar) void {
    if (self.reorder_armed) return;
    if (!self.reorderMoving(w32.GetTickCount64())) return;
    if (!FrameClock.arm(self.hwnd, TIMER_REORDER, reorder.frame_ms)) return;
    self.reorder_armed = true;
    self.reorder_frames = 0;
}

pub fn stopReorderClock(self: *PaneSidebar) void {
    if (!self.reorder_armed) return;
    FrameClock.disarm(self.hwnd, TIMER_REORDER);
    self.reorder_armed = false;
    log.info("pane sidebar reorder clock off frames={d}", .{self.reorder_frames});
}

/// Whether anything of the drag's motion is still on its way at `now`.
pub fn reorderMoving(self: *PaneSidebar, now: u64) bool {
    if (self.item_drag) |*d| {
        if (d.settle) |st| if (now -| st.start_ms < reorder.settle_ms) return true;
        if (d.join_in) |f| if (now -| f.start_ms < join_fade_ms) return true;
        if (d.join_out) |f| if (now -| f.start_ms < join_fade_ms) return true;
        for (d.shifts[0..d.count]) |tw| if (!tw.done(now)) return true;
        if (d.settle != null) return false;
    }
    if (now -| self.tray_hot_ms < tray_fade_ms) return true;
    const d = self.drag orelse return false;
    if (d.held) |h| if (h.settle) |s| return !self.settle_comp and (s.moving(now) or now -| s.start_ms < reorder.settle_ms);
    // T2803/T2849: the tree plays the rows' slides and the tray header's;
    // the clock is not theirs.
    if (self.reorder_comp_all) return false;
    if (!d.header.done(now)) return true;
    for (d.shifts[0..d.shift_count]) |s| if (!s.tween.done(now)) return true;
    return false;
}

pub fn armSettleTimer(self: *PaneSidebar, ms: u64) void {
    _ = w32.SetTimer(self.hwnd, TIMER_SETTLE, @intCast(@max(ms, 1)), null);
}

/// The settle on the tree is over or abandoned: its timer off, and the held
/// row off the tree (the paint draws it, if anything still does).
pub fn endSettleComp(self: *PaneSidebar) void {
    if (!self.settle_comp) return;
    self.settle_comp = false;
    _ = w32.KillTimer(self.hwnd, TIMER_SETTLE);
    self.reorders.dropAll();
}

/// The tree's settle at one of its two edges (T2848): the hold over - a
/// paint starts the glide where the list has the row now - or the glide and
/// the fade done, and the row back in the list.
pub fn onSettleTick(self: *PaneSidebar) void {
    _ = w32.KillTimer(self.hwnd, TIMER_SETTLE);
    if (!self.settle_comp) return;
    const d = if (self.drag) |*x| x else return self.endSettleComp();
    const h = if (d.held) |*x| x else return self.endSettleComp();
    const s = h.settle orelse return self.endSettleComp();
    const now = w32.GetTickCount64();
    _ = w32.InvalidateRect(self.hwnd, null, 0);
    const g = s.glide_ms orelse {
        // The paint starts the glide; until one has, look again shortly.
        self.armSettleTimer(reorder.frame_ms);
        return;
    };
    const end = @max(g + reorder.settle_ms, s.start_ms + reorder.settle_ms);
    if (now < end) return self.armSettleTimer(end - now + 1);
    log.info("pane sidebar row settled comp=1", .{});
    self.settle_comp = false;
    self.drag = null;
}

/// A frame of the reorder motion: repaint, and stop the clock - and let a
/// settled row back into the list - once nothing moves.
pub fn onReorderTick(self: *PaneSidebar) void {
    self.reorder_frames +|= 1;
    _ = w32.InvalidateRect(self.hwnd, null, 0);
    if (self.reorderMoving(w32.GetTickCount64())) return;
    self.stopReorderClock();
    // A settle on the tree ends on its own timer (T2848), not this clock.
    if (!self.settle_comp) if (self.drag) |d| if (d.held) |h| if (h.settle != null) {
        log.info("pane sidebar row settled", .{});
        self.drag = null;
    };
    if (self.item_drag) |d| if (d.settle != null) self.finishItemDrag();
}
