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
const sidebar_reorder_motion = @import("sidebar_reorder_motion.zig");
const sidebar_item_drag = @import("sidebar_item_drag.zig");
const pane_roster = @import("pane_roster.zig");

const TIMER_ANIM = PaneSidebar.TIMER_ANIM;
const TIMER_XFADE = PaneSidebar.TIMER_XFADE;
const log = PaneSidebar.log;

// -------------------------------------------------------------------------
// The column's composition tree (T2765)
// -------------------------------------------------------------------------

/// The debug fill seam (`GHOZTTY_DEBUG_SIDEBAR_COMP_FILL`): build the tree
/// as the column is placed and cover it with one half-magenta layer, so the
/// whole path - device, target on this window, root, a layer's surface and
/// upload - runs end to end. After a device loss (the paint noticed) it goes
/// up again on the new tree. A no-op without the seam.
pub fn syncCompFill(self: *PaneSidebar) void {
    if (!child_comp.fillSeam()) return;
    if (w32.IsWindowVisible(self.hwnd) == 0) return;
    const s = self.comp.ensure(w32.GetTickCount64(), "debug-fill") orelse return;
    if (!self.comp_fill.sync(s)) {
        log.warn("pane sidebar composition fill: the layer could not join the tree", .{});
        return;
    }
    if (self.comp_fill.hasPixels()) return;
    // Premultiplied BGRA: magenta at half alpha.
    if (!self.comp_fill.cover(0x80800080)) {
        log.warn("pane sidebar composition fill: upload failed", .{});
        return;
    }
    self.comp_fill.attach(.back);
    log.info("pane sidebar composition fill attached build={d} generation={d}", .{ self.comp.builds, s.generation });
}

// -------------------------------------------------------------------------
// Motion (T1843)
// -------------------------------------------------------------------------

/// Start the motion clock, if it is not already running. The logs keep
/// their `surface=rail` field from when the hover-open card had a clock of
/// its own (T2289); the scripts read the lines as they were.
pub fn armMotion(self: *PaneSidebar, stepped: bool) void {
    if (self.anim_armed and self.anim_slow == !stepped) return;
    // T2801: with every moving pill the compositor's, the clock only polls.
    const armed = if (stepped) blk: {
        if (self.anim_armed) _ = w32.KillTimer(self.hwnd, TIMER_ANIM);
        break :blk FrameClock.arm(self.hwnd, TIMER_ANIM, motion.frame_ms);
    } else blk: {
        FrameClock.disarm(self.hwnd, TIMER_ANIM);
        break :blk w32.SetTimer(self.hwnd, TIMER_ANIM, comp_tick_ms, null) != 0;
    };
    if (!armed) {
        self.anim_armed = false;
        return;
    }
    self.anim_slow = !stepped;
    if (self.anim_armed) return;
    self.anim_armed = true;
    self.motion_frames = 0;
    self.motion_px = 0;
    self.motion_client_px = 0;
    const m = self.marks;
    log.info("pane sidebar motion on surface=rail busy={d} comp={d}", .{ m.busy, self.sheens.count });
}

/// The slow clock's period while every moving pill is the compositor's
/// (T2801): it only re-reads the roster and takes finished fades off.
pub const comp_tick_ms: u32 = 250;

/// Ready the compositor's sheens for a paint (T2801): what this paint may
/// hand over, and where a pill is wholly on show.
pub fn beginSheenComp(self: *PaneSidebar, l: *const pane_sidebar.Layout) void {
    if (!self.paint_live) return;
    self.sheens.beginPaint();
    self.paint_comp_ok = self.paint_sheen and !sheenStepSeam() and self.column == null and self.xfade == null and self.drag == null and self.item_drag == null;
    if (!self.paint_comp_ok) self.sheens.dropAll();
    self.paint_view = l.viewport;
    self.paint_sticky = if (l.sticky) |k| l.heads[k].rect else null;
}

/// `GHOZTTY_DEBUG_SIDEBAR_NO_TEXT_LIFT`: a row's text centred on its whole
/// line box, as before T4378 - the icon-alignment oracle's negative control.
pub fn debugNoTextLift() bool {
    if (comptime !(builtin.mode == .Debug or builtin.mode == .ReleaseSafe)) return false;
    return std.process.hasNonEmptyEnvVarConstant("GHOZTTY_DEBUG_SIDEBAR_NO_TEXT_LIFT");
}

/// `GHOZTTY_DEBUG_SIDEBAR_SHEEN_STEPPED`: the sheen stays on the frame clock
/// the way it was before T2801 - the oracle's control arm.
pub fn sheenStepSeam() bool {
    if (comptime !(builtin.mode == .Debug or builtin.mode == .ReleaseSafe)) return false;
    return std.process.hasNonEmptyEnvVarConstant("GHOZTTY_DEBUG_SIDEBAR_SHEEN_STEPPED");
}

/// Whether the pill at `r` is wholly on show this paint (T2801): inside the
/// list's viewport and clear of the head pinned over it. A pill half under
/// either is cut by the paint's clip, which a sheen on the tree would not be.
pub fn shownWhole(self: *const PaneSidebar, r: pane_sidebar.Rect) bool {
    const v = self.paint_view;
    if (v.height() > 0 and (r.top < v.top or r.bottom > v.bottom or r.left < v.left or r.right > v.right)) return false;
    if (self.paint_sticky) |s| {
        const same = s.left == r.left and s.top == r.top and s.right == r.right and s.bottom == r.bottom;
        if (!same and motion.overlaps(s, r)) return false;
    }
    return true;
}

/// The fade the sheen `key` names is on, if it has a slot.
pub fn fadeOf(self: *const PaneSidebar, key: u64) ?motion.Fade {
    for (self.fades[0..self.fade_count]) |s| if (s.key == key) return s.fade;
    return null;
}

/// How often a running motion clock re-reads the roster (`onMotionTick`).
pub const busy_poll_every_ms: u64 = 1000;

/// A motion frame: repaint while the last paint drew something that moves
/// and the window can be seen; otherwise stop. A paint that draws something
/// moving again re-arms it, so the clock never runs for a still column.
pub fn onMotionTick(self: *PaneSidebar) void {
    const hwnd = self.hwnd;
    const root = w32.GetAncestor(hwnd, w32.GA_ROOT);
    const seen = w32.IsWindowVisible(hwnd) != 0 and !(root != null and w32.IsIconic(root.?) != 0);
    if (seen and self.marks.moving(App.clientAreaAnimationsEnabled() and self.window.inUse())) {
        // A progress report that lapses without a "done" stops being work
        // by the clock alone (T2279: busy includes the report lighting the
        // border), so re-read the roster now and then while a row sheens.
        // Cheap: it hashes and returns when nothing changed.
        const now = w32.GetTickCount64();
        if (now -| self.busy_poll_ms >= busy_poll_every_ms) {
            self.busy_poll_ms = now;
            self.refresh();
        }
        // T2801: a compositor sheen that has faded out comes off the tree,
        // and its pill repaints so the next tally no longer counts it.
        var reaped: motion.Dirty = .{};
        self.sheens.reap(self.fades[0..self.fade_count], now, &reaped);
        for (reaped.items()) |r| {
            const rc: w32.RECT = .{ .left = r.left, .top = r.top, .right = r.right, .bottom = r.bottom };
            _ = w32.InvalidateRect(hwnd, &rc, 0);
        }
        if (!self.anim_slow) self.invalidateMoving();
        return;
    }
    FrameClock.disarm(hwnd, TIMER_ANIM);
    _ = w32.KillTimer(hwnd, TIMER_ANIM);
    self.anim_armed = false;
    self.anim_slow = false;
    // The run's cost (T1925): `area` is the share of the column the frames
    // painted, in percent - near 100 is the whole sidebar every frame.
    const area = if (self.motion_client_px > 0) self.motion_px * 100 / self.motion_client_px else 0;
    log.info("pane sidebar motion off surface=rail frames={d} area={d}", .{ self.motion_frames, area });
}

/// A motion frame's repaint (T1925): the pills that move, where the last
/// paint drew them - or the whole column while anything else moves it too
/// (a glide, a list transition, a drag), or when the pills were not all
/// noted.
pub fn invalidateMoving(self: *PaneSidebar) void {
    if (!self.dirty.partial() or self.column != null or self.xfade != null or self.drag != null or self.item_drag != null) {
        _ = w32.InvalidateRect(self.hwnd, null, 0);
        return;
    }
    for (self.dirty.items()) |r| {
        const rc: w32.RECT = .{ .left = r.left, .top = r.top, .right = r.right, .bottom = r.bottom };
        _ = w32.InvalidateRect(self.hwnd, &rc, 0);
    }
}

// -------------------------------------------------------------------------
// List transitions (T1880)
// -------------------------------------------------------------------------

/// The column's size as its paints see it.
pub fn surfaceSize(self: *PaneSidebar) ?[2]i32 {
    var r: w32.RECT = undefined;
    if (w32.GetClientRect(self.hwnd, &r) == 0 or r.right <= r.left or r.bottom <= r.top) return null;
    return .{ r.right - r.left, r.bottom - r.top };
}

/// Picture the panel as it is now, before a change to its list - or null
/// when the change should simply land: animations are off (Mac's Reduce
/// Motion), the column is not on screen, or it shows no list (the rail's
/// tiles). The picture is the frame as presented, so a switch made
/// mid-transition leaves from where the eye is.
pub fn snapshot(self: *PaneSidebar, kind: xf.Kind) ?xf.Xfade {
    if (!App.clientAreaAnimationsEnabled()) return null;
    if (w32.IsWindowVisible(self.hwnd) == 0) return null;
    const l = self.currentLayout();
    if (l.mode != .expanded) return null;
    const size = self.surfaceSize() orelse return null;
    const screen = w32.GetDC(null) orelse return null;
    defer _ = w32.ReleaseDC(null, screen);
    const d = Dib32.create(screen, size[0], size[1]) orelse return null;
    self.paint(d.dc, size[0], size[1]);
    _ = w32.GdiFlush();
    return .{ .kind = kind, .w = size[0], .h = size[1], .old = d };
}

/// A header as a fold of many groups matches it from one frame to the next
/// (T2349): whose header it is, and where it was laid out.
pub const HeadId = struct { kind: pane_sidebar.HeadKind, key: window_order.Key, top: i32, bottom: i32 };

/// The list's headers, where its content ends, and its scroll: what a fold
/// of many groups is measured from, taken on each side of the change.
pub const FoldFrom = struct {
    ids: [pane_sidebar.max_heads]HeadId = undefined,
    n: usize = 0,
    end: i32 = 0,
    scroll: i32 = 0,
};

pub fn foldFrom(self: *PaneSidebar) FoldFrom {
    const l = self.currentLayout();
    var f: FoldFrom = .{ .end = scroll_mod.contentBottom(&l, l.viewport.top), .scroll = l.scroll };
    for (l.heads[0..l.head_count]) |hd| {
        if (hd.index >= self.groups.items.len or f.n == f.ids.len) continue;
        const g = &self.groups.items[hd.index];
        f.ids[f.n] = .{ .kind = hd.kind, .key = if (hd.kind == .project) g.pkey else g.wkey, .top = hd.rect.top, .bottom = hd.rect.bottom };
        f.n += 1;
    }
    return f;
}

/// Picture the list for a drag's fold (T2349): without the held item,
/// which is painted live over the fold.
pub fn foldSnapshot(self: *PaneSidebar, opening: bool) ?xf.Xfade {
    self.paint_no_held = true;
    defer self.paint_no_held = false;
    return self.snapshot(.{ .folds = .{ .opening = opening, .scroll = 0 } });
}

/// The change from `before` has been made: fold the groups it folded (or
/// unfold those it opened) from picture `snap`, or - the frames are not one
/// fold apart, the list re-scrolled - let it land.
pub fn startFolds(self: *PaneSidebar, snap: ?xf.Xfade, before: *const FoldFrom, opening: bool) void {
    var x = snap orelse return;
    const after = self.foldFrom();
    const f = foldsBetween(before, &after, opening) orelse {
        log.info("pane sidebar transition folds lands: not one fold apart", .{});
        return x.deinit();
    };
    x.kind = .{ .folds = f };
    log.info("pane sidebar transition folds bands={d} opening={}", .{ f.count, opening });
    self.startTransition(x);
}

pub fn foldsBetween(before: *const FoldFrom, after: *const FoldFrom, opening: bool) ?xf.Folds {
    if (before.scroll != after.scroll) return null;
    const tall = if (opening) after else before;
    const short = if (opening) before else after;
    // Every header the short frame shows, the tall one shows too, in order;
    // the tall frame's others are inside a band.
    var pairs: [pane_sidebar.max_heads]transition.HeadPair = undefined;
    var np: usize = 0;
    var ti: usize = 0;
    for (short.ids[0..short.n]) |*s| {
        while (ti < tall.n and !sameHead(&tall.ids[ti], s)) ti += 1;
        if (ti == tall.n) return null;
        pairs[np] = .{ .tall_top = tall.ids[ti].top, .tall_bottom = tall.ids[ti].bottom, .short_top = s.top };
        np += 1;
        ti += 1;
    }
    var f: xf.Folds = .{ .opening = opening, .scroll = after.scroll };
    f.count = transition.foldBands(pairs[0..np], tall.end, short.end, &f.bands);
    return if (f.count == 0) null else f;
}

pub fn sameHead(a: *const HeadId, b: *const HeadId) bool {
    return a.kind == b.kind and std.mem.eql(u8, a.key.slice(), b.key.slice());
}

/// The held item moved off its place, or is settling: a drag's fold would
/// fight it, so the fold lands.
pub fn heldMoved(self: *const PaneSidebar) bool {
    const d = if (self.item_drag) |*x| x else return false;
    return d.settle != null or d.target != d.source;
}

/// Run `snap`, replacing any transition already running. The logs keep
/// their `surface=rail` field (see `armMotion`).
pub fn startTransition(self: *PaneSidebar, snap: ?xf.Xfade) void {
    var x = snap orelse return;
    self.dropTransition();
    if (!FrameClock.arm(self.hwnd, TIMER_XFADE, transition.frame_ms)) return x.deinit();
    x.start_ms = w32.GetTickCount64();
    self.xfade = x;
    log.info("pane sidebar transition {s} surface=rail ms={d}", .{ @tagName(x.kind), x.duration() });
}

/// Stop the transition, if one runs, without a repaint.
pub fn dropTransition(self: *PaneSidebar) void {
    self.list_layers.drop();
    if (self.xfade) |*x| x.deinit();
    self.xfade = null;
    FrameClock.disarm(self.hwnd, TIMER_XFADE);
}

pub fn onTransitionTick(self: *PaneSidebar) void {
    const x = self.xfade orelse {
        FrameClock.disarm(self.hwnd, TIMER_XFADE);
        return;
    };
    if (w32.GetTickCount64() -| x.start_ms >= x.duration()) {
        self.finishTransition();
    } else if (x.on_comp and self.list_layers.current(&self.comp.slot)) {
        // DWM plays it: nothing to draw until it lands.
        return;
    }
    _ = w32.InvalidateRect(self.hwnd, null, 0);
}

/// The transition ran its time out: stop it and say who moved it. Both ends
/// of a run come through here - the frame clock's tick, and a paint that
/// arrives after the deadline because a busy UI thread let the tick slip
/// (T2877: that paint used to drop it without the line, so a loaded box read
/// as a transition that never landed).
pub fn finishTransition(self: *PaneSidebar) void {
    const x = self.xfade orelse return;
    self.dropTransition();
    // sidebar-transition-comp.ps1's oracle: who moved it.
    log.info("pane sidebar transition done surface=rail compositor={} ui_steps={d}", .{ x.on_comp, x.ui_steps });
}

/// One frame of the transition into `hdc`: the frame after the change
/// painted live, the material alone, and the picture from before, composed
/// by `transition`. False when there is nothing to compose - the transition
/// has run out or the surface changed size under it - and the plain frame is
/// painted instead. A fold whose head moved (the list re-scrolled under it)
/// is dropped the same way: the fold just lands.
///
/// Since T2802 the first frame hands the whole transition to the compositor
/// (`declareTransitionComp`) and later paints are the plain frame under its
/// layers; the stepped compose is the fallback when the tree cannot be had,
/// and takes over mid-way when the device is lost.
pub fn paintTransition(self: *PaneSidebar, hdc: w32.HDC, w: i32, h: i32) bool {
    const x = &(self.xfade.?);
    const old = x.old orelse return false;
    const elapsed = w32.GetTickCount64() -| x.start_ms;
    if (elapsed >= x.duration()) {
        self.finishTransition();
        return false;
    }
    if (x.w != w or x.h != h) {
        self.dropTransition();
        return false;
    }
    const l = self.currentLayout();
    const vp = l.viewport;
    const bottom = if (vp.height() > 0) vp.bottom else l.height;
    var fold: ?TransitionFold = null;
    switch (x.kind) {
        .scope => {},
        .fold => |f| {
            const nb = scroll_mod.contentBottom(&l, vp.top);
            if (f.head >= l.head_count or l.heads[f.head].rect.bottom != f.y0 or l.scroll != f.scroll or nb == f.bottom) {
                log.info("pane sidebar transition fold lands: the list moved under it", .{});
                self.dropTransition();
                return false;
            }
            const opening = nb > f.bottom;
            fold = .{ .y0 = f.y0, .group_h = if (opening) nb - f.bottom else f.bottom - nb, .opening = opening };
        },
        .folds => |*f| {
            if (l.scroll != f.scroll or self.heldMoved()) {
                log.info("pane sidebar transition folds lands: the list or the held item moved", .{});
                self.dropTransition();
                return false;
            }
        },
    }
    if (x.on_comp) {
        // The compositor plays it; the live frame goes under its layers.
        if (self.list_layers.current(&self.comp.slot)) return false;
        self.list_layers.drop();
        x.on_comp = false;
        log.info("pane sidebar transition {s} left the compositor (tree lost); stepping the rest", .{@tagName(x.kind)});
    }
    const p = transition.progress(elapsed, x.duration());
    const bg = Dib32.create(hdc, w, h) orelse return false;
    defer bg.destroy();
    const new = Dib32.create(hdc, w, h) orelse return false;
    defer new.destroy();
    // The material first, so the motion tally the live frame leaves is the
    // one that stands. A drag's fold leaves the held item out of both: it is
    // painted live over the fold (T2349).
    const folds = x.kind == .folds;
    self.paint_no_held = folds;
    self.paint_bare = true;
    self.paintFrame(bg.dc, w, h);
    self.paint_bare = false;
    self.paintFrame(new.dc, w, h);
    self.paint_no_held = false;
    _ = w32.GdiFlush();
    const scope_region: transition.Region = .{
        .left = l.header.left,
        .top = l.header.bottom,
        .right = l.header.right,
        .bottom = bottom,
    };
    const fold_region: transition.Region = .{ .left = vp.left, .top = vp.top, .right = vp.right, .bottom = bottom };
    if (!x.comp_tried) {
        x.comp_tried = true;
        if (self.declareTransitionComp(x, bg, old, new, if (fold != null) fold_region else scope_region, fold, elapsed)) {
            x.on_comp = true;
            _ = w32.BitBlt(hdc, 0, 0, w, h, new.dc, 0, 0, w32.SRCCOPY);
            return true;
        }
    }
    x.ui_steps += 1;
    const out = Dib32.create(hdc, w, h) orelse return false;
    defer out.destroy();
    switch (x.kind) {
        .scope => |to_all| transition.composeSlide(out.pixels, bg.pixels, old.pixels, new.pixels, w, h, scope_region, p, to_all, pane_sidebar.px(transition.scope_slide_dip, self.scale)),
        .fold => {
            const f = fold.?;
            transition.composeFold(
                out.pixels,
                bg.pixels,
                if (f.opening) new.pixels else old.pixels,
                if (f.opening) old.pixels else new.pixels,
                new.pixels,
                w,
                h,
                fold_region,
                f.y0,
                f.group_h,
                f.opening,
                p,
            );
        },
        .folds => |*f| transition.composeFolds(
            out.pixels,
            bg.pixels,
            if (f.opening) new.pixels else old.pixels,
            if (f.opening) old.pixels else new.pixels,
            new.pixels,
            w,
            h,
            fold_region,
            f.slice(),
            f.opening,
            p,
        ),
    }
    if (folds and self.item_drag != null) {
        // The held item over the folding list, where the pointer has it.
        const laid = self.currentLayout();
        _ = w32.SetBkMode(out.dc, w32.TRANSPARENT);
        self.paintHeldItem(out.dc, &laid, self.theme());
    }
    _ = w32.BitBlt(hdc, 0, 0, w, h, out.dc, 0, 0, w32.SRCCOPY);
    return true;
}

/// A fold measured against the list after it: where the group's rows begin
/// (its header's bottom), how tall they are open, and which way it goes.
pub const TransitionFold = struct { y0: i32, group_h: i32, opening: bool };

/// Hand transition `x` to the compositor (T2802): its pieces rendered once
/// from the material `bg`, the picture before (`old`) and the frame after
/// (`new`), and their motion declared to DirectComposition on the column's
/// own tree. False: nothing went on the tree and the caller steps it -
/// the tree could not be had, or the stepped knob asks for the A/B arm.
pub fn declareTransitionComp(
    self: *PaneSidebar,
    x: *const xf.Xfade,
    bg: Dib32,
    old: Dib32,
    new: Dib32,
    region: transition.Region,
    fold: ?TransitionFold,
    elapsed_ms: u64,
) bool {
    if (transitionSteppedKnob()) {
        log.info("pane sidebar transition {s} stepped: the stepped knob is set", .{@tagName(x.kind)});
        return false;
    }
    // Many bands at once, the held item drawn live over them (T2349): the
    // UI thread steps it.
    if (x.kind == .folds) {
        log.info("pane sidebar transition folds stepped: many bands", .{});
        return false;
    }
    const band: list_comp.Rect = .{ .left = region.left, .top = region.top, .right = region.right, .bottom = region.bottom };
    const fold_plan: ?list_comp.FoldPlan = if (fold) |f| list_comp.foldPlan(band, f.y0, f.group_h, f.opening) else null;
    const r: list_comp.Rect = switch (x.kind) {
        .scope => band,
        .fold => (fold_plan orelse return false).rect,
        .folds => return false,
    };
    if (!r.fits(x.w, x.h)) return false;
    const s = self.comp.ensure(w32.GetTickCount64(), "list-transition") orelse return false;
    const scratch = self.alloc.alloc(u32, r.area()) catch return false;
    defer self.alloc.free(scratch);
    const elapsed_s: f64 = @as(f64, @floatFromInt(elapsed_ms)) / 1000.0;
    const dur_s: f64 = @as(f64, @floatFromInt(x.duration())) / 1000.0;
    const ok = switch (x.kind) {
        .scope => |to_all| self.list_layers.declareSlide(s, r, .{ .w = x.w, .h = x.h, .bg = bg.pixels, .a = old.pixels, .b = new.pixels }, to_all, pane_sidebar.px(transition.scope_slide_dip, self.scale), elapsed_s, dur_s, scratch),
        .fold => blk: {
            const f = fold.?;
            const tall = if (f.opening) new.pixels else old.pixels;
            const short = if (f.opening) old.pixels else new.pixels;
            break :blk self.list_layers.declareFold(s, fold_plan.?, .{ .w = x.w, .h = x.h, .bg = bg.pixels, .a = tall, .b = short }, elapsed_s, dur_s, scratch);
        },
        .folds => unreachable,
    };
    if (!ok) {
        log.warn("pane sidebar transition {s} could not go on the compositor; stepping it", .{@tagName(x.kind)});
        return false;
    }
    // sidebar-transition-comp.ps1's oracle: the transition was handed over whole.
    log.info("pane sidebar transition {s} on compositor layers=3 band={d}x{d} skipped_ms={d} generation={d}", .{ @tagName(x.kind), r.width(), r.height(), elapsed_ms, s.generation });
    return true;
}

/// `GHOZTTY_DEBUG_SIDEBAR_TRANSITION_STEPPED=1` (debug builds, T2802): step
/// the list transitions on the frame clock as before, the A/B arm of
/// sidebar-transition-comp.ps1.
pub fn transitionSteppedKnob() bool {
    if (comptime builtin.mode != .Debug) return false;
    return std.process.hasNonEmptyEnvVarConstant("GHOZTTY_DEBUG_SIDEBAR_TRANSITION_STEPPED");
}

/// `GHOZTTY_DEBUG_SIDEBAR_COLUMN_OWN_CLOCK=1` (debug builds, T2856): the
/// column eases on its own clock even with a grid glide to follow - the arm
/// of pane-sidebar-glide.ps1 `-Tree -OwnClock` that drives the own-clock
/// declaration, which in use comes only when no grid glide is planned.
pub fn columnOwnClockKnob() bool {
    if (comptime builtin.mode != .Debug) return false;
    return std.process.hasNonEmptyEnvVarConstant("GHOZTTY_DEBUG_SIDEBAR_COLUMN_OWN_CLOCK");
}
