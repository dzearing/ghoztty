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
const sidebar_list_motion = @import("sidebar_list_motion.zig");
const pane_roster = @import("pane_roster.zig");

const Material = PaneSidebar.Material;
const TIMER_COLUMN = PaneSidebar.TIMER_COLUMN;
const columnOwnClockKnob = PaneSidebar.columnOwnClockKnob;
const copyDesk = PaneSidebar.copyDesk;
const log = PaneSidebar.log;
const paintMaterial = PaneSidebar.paintMaterial;

// -------------------------------------------------------------------------
// Collapse and expand (T2291)
// -------------------------------------------------------------------------

/// Picture the column as it is shown now, for a collapse or expand to leave
/// from - or null when the change should simply land: animations are off, or
/// the column is not on screen. Taken mid-glide, it is the frame as drawn, so
/// a second click glides back from where the eye is.
pub fn snapshotColumn(self: *PaneSidebar) ?xf.Column {
    if (!App.clientAreaAnimationsEnabled()) return null;
    if (w32.IsWindowVisible(self.hwnd) == 0) return null;
    const size = self.surfaceSize() orelse return null;
    const screen = w32.GetDC(null) orelse return null;
    defer _ = w32.ReleaseDC(null, screen);
    const d = Dib32.create(screen, size[0], size[1]) orelse return null;
    self.paint(d.dc, size[0], size[1]);
    _ = w32.GdiFlush();
    return .{ .from_w = size[0], .to_w = size[0], .h = size[1], .old = d };
}

/// Run collapse-or-expand `c` toward a column `to_w` wide, replacing any
/// glide or list transition already running. The column is put over the
/// grid for the length of it: Mac's sidebar is an overlay on the stage, so
/// the cards gliding over glide under it.
pub fn startColumn(self: *PaneSidebar, c: xf.Column, to_w: i32) void {
    var next = c;
    self.dropColumn();
    self.dropTransition();
    next.start_ms = transition.nowMs();
    next.to_w = to_w;
    // The grid glides for this change too (T2406, Mac 7e2d0a9da): the card
    // follows it step by step rather than easing beside it on a clock of
    // its own. The grid's layout has already run, so its glide is planned.
    next.following = self.window.paneSidebarFollowLag() != null and !columnOwnClockKnob();
    if (!next.following and !FrameClock.arm(self.hwnd, TIMER_COLUMN, transition.frame_ms)) return next.deinit();
    if (std.process.parseEnvVarInt("GHOZTTY_SIDEBAR_COLUMN_MS", u32, 10)) |ms| {
        next.ms = ms;
    } else |_| {}
    self.column = next;
    // What it keeps for its frames is drawn now, before its clock is anchored
    // at the first frame (T2401), so that frame composes like every other
    // rather than paying for the panel's whole paint (T2403).
    if (w32.GetDC(null)) |screen| {
        defer _ = w32.ReleaseDC(null, screen);
        _ = self.keepColumnFrames(&self.column.?, screen, next.from_w, next.h);
    }
    // And the pictures a declared glide hands the compositor (T2872), so the
    // declaration on the grid's first step goes up in that step's frame.
    if (next.following) _ = self.columnPics(&self.column.?);
    // HWND_TOP is null: without SWP_NOZORDER, the top of the children.
    _ = w32.SetWindowPos(self.hwnd, null, 0, 0, 0, 0, w32.SWP_NOMOVE | w32.SWP_NOSIZE | w32.SWP_NOACTIVATE);
    log.info("pane sidebar column glide {s} from={d} to={d} ms={d} follows_grid={}", .{ @tagName(self.mode), next.from_w, to_w, next.ms, next.following });
}

/// The column's width now: where the grid's leading edge is drawn less the
/// gutter while it follows the grid (T2406), else its own clock's.
pub fn columnWidth(self: *PaneSidebar, c: *const xf.Column) i32 {
    // Declared (T2827): the window stays where it was placed, under the
    // visual that draws the glide.
    if (c.declared) return c.hold_w;
    if (c.following) {
        if (self.window.paneSidebarFollowLag()) |lag| return transition.followWidth(c.from_w, c.to_w, lag);
        return c.to_w;
    }
    return c.widthAt(transition.nowMs());
}

/// The grid's glide stepped, or ended (T2406; Mac `PaneStageView.didStep`
/// -> `PaneSidebarCardGlide`): a column following it takes the width the
/// grid's leading edge now gives it, painted in this frame, and lands when
/// the grid's glide is over. A no-op for a column on its own clock.
pub fn gridStepped(self: *PaneSidebar) void {
    const c = if (self.column) |*v| v else return;
    if (!c.following) return;
    if (self.window.paneSidebarFollowLag() == null) return self.landColumn();
    var cur: w32.RECT = undefined;
    if (w32.GetClientRect(self.hwnd, &cur) == 0) return;
    c.frames.step();
    // The compositor plays it (T2827): nothing to place or paint per step.
    if (c.declared) return;
    if (!c.declare_tried) {
        c.declare_tried = true;
        if (self.declareColumn(c, cur.right - cur.left, null)) return;
    }
    const w = self.columnWidth(c);
    if (w != cur.right - cur.left) {
        _ = w32.SetWindowPos(self.hwnd, null, 0, 0, w, cur.bottom - cur.top, w32.SWP_NOMOVE | w32.SWP_NOZORDER | w32.SWP_NOACTIVATE);
    }
    // Painted in THIS frame, as the clock's steps are (T2401).
    _ = w32.InvalidateRect(self.hwnd, null, 0);
    _ = w32.UpdateWindow(self.hwnd);
}

/// Whether the column following the grid's glide is played by the
/// compositor (T2827), so a grid step has nothing to place or paint for it
/// (T2828). False with no followed glide, or one stepped from frames.
pub fn columnDeclared(self: *const PaneSidebar) bool {
    const c = if (self.column) |*v| v else return false;
    return c.following and c.declared;
}

/// Hand a followed glide to the compositor (T2827), on its first grid
/// step, with the column's window `cur_w` wide: the two pictures
/// `paintColumn` crossfades - the frame it left and the frame it goes to,
/// each over the desk where it does not reach, opaque - go up whole, and
/// `Window.declareSidebarColumn` runs the cut at the card's edge and the
/// new frame's strength on the grid glide's follower. The window is then
/// placed once at the narrower of where it is and where it goes (a
/// collapse shrinks it now; an expand leaves it), so it is never seen past
/// the visual, and the grid's steps neither place nor paint it. False -
/// stepped as before - when the window cannot take it, or while the edge
/// is held: its bar is drawn on the card's moving edge every frame.
///
/// A glide on its own clock (no grid glide to follow, T2856) is declared the
/// same way on its first frame, from its start on its own ease, the part of
/// it the clock has already run cut off. `at_w` is where a re-declaration
/// (its landing moved mid-glide) starts a followed edge from: where the
/// compositor has it (`reachedWidth`); null on the first declaration.
pub fn declareColumn(self: *PaneSidebar, c: *xf.Column, cur_w: i32, at_w: ?i32) bool {
    if (self.edge != null) return false;
    if (c.old == null) return false;
    const now_ms = transition.nowMs();
    // Followed (T2872): in the commit the grid's leading card is held for,
    // the edge starts with it, from the glide's start. Declared on a later
    // tick, after the grid's commit went up, it joins the grid's follower
    // where the leading card started it - from the glide's start, the part
    // already run cut off; started where it is drawn instead, it ran a frame
    // or two behind the grid all glide. A re-declaration, or a grid with no
    // pane declared, starts where it is drawn. On its own clock, the ease
    // starts at the glide's start and the clock's part is cut off.
    const with_grid = c.following and at_w == null and self.window.columnCommitHeld();
    const grid_t0: ?std.time.Instant = if (c.following and at_w == null and !with_grid) self.window.paneSidebarFollowT0() else null;
    const w0 = if (!c.following or grid_t0 != null or with_grid) c.from_w else at_w orelse self.columnWidth(c);
    const drawn_w = if (c.following) w0 else c.widthAt(now_ms);
    if (w0 == c.to_w or c.h <= 0 or c.from_w <= 0 or drawn_w == c.to_w) return false;
    const tau_s: f64 = if (c.following) self.window.paneSidebarFollowTauS() orelse return false else 0;
    {
        const screen = w32.GetDC(null) orelse return false;
        defer _ = w32.ReleaseDC(null, screen);
        if (!self.keepColumnFrames(c, screen, @max(w0, drawn_w), c.h)) return false;
    }
    if (c.buf_w < @max(w0, c.to_w)) return false;
    if (!self.columnPics(c)) return false;
    const pics = c.pics.?;
    const bw: usize = @intCast(c.pics_w);
    const h: usize = @intCast(c.h);
    const n = bw * h;
    const px = pics.pixels;
    const inset = c.pics_inset;
    const pic = struct {
        fn f(s: []const u32, w: usize, ht: usize) chrome_comp.FacePic {
            return .{ .px = s, .stride = @intCast(w), .w = @intCast(w), .h = @intCast(ht) };
        }
    }.f;
    const p: f64 = if (c.following) transition.followProgress(c.from_w, c.to_w, w0) else 0;
    const how: Window.SidebarColumnMotion = if (c.following) .{ .follow = grid_t0 } else .{ .ease = .{ .ms = c.ms, .elapsed_ms = now_ms -| c.start_ms } };
    if (!self.window.declareSidebarColumn(self.hwnd, pic(px[0..n], bw, h), pic(px[n..], bw, h), w0, c.to_w, inset, @floatCast(p), how)) return false;
    c.declared = true;
    c.decl_t0 = grid_t0 orelse (std.time.Instant.now() catch null);
    c.decl_w0 = w0;
    c.decl_to_w = c.to_w;
    c.decl_tau_s = tau_s;
    // Never past the visual's edge: an own clock's ease is declared from the
    // glide's start, which its first frame may already have placed past.
    c.hold_w = @min(@min(cur_w, c.to_w), w0);
    if (c.hold_w != cur_w) {
        _ = w32.SetWindowPos(self.hwnd, null, 0, 0, c.hold_w, c.h, w32.SWP_NOMOVE | w32.SWP_NOZORDER | w32.SWP_NOACTIVATE);
    }
    return true;
}

/// Make the two pictures a declared glide hands the compositor
/// (`Column.pics`, T2872), unless the ones made already still match the kept
/// frames: the frame it left and the frame it goes to, each over the desk
/// where it does not reach, opaque, the narrower one's card widened to the
/// whole picture (`widenNarrowFrame`) - ONE card whose width glides (Mac
/// `PaneSidebarChrome`), so the cut at the moving edge shows the card there
/// from the first frame, however faint the wider frame still is - and where
/// that card reads as ending, which is where the cut goes: inside the
/// column's edge by its trailing margin, less the shadow the eye counts as
/// card. Cut at the column's edge, the gutter ran a margin short all glide.
/// Made as the glide starts, so the declaration on the grid's first step
/// only uploads them. False when the frames are not there to make them from.
pub fn columnPics(self: *PaneSidebar, c: *xf.Column) bool {
    if (c.pics != null and c.pics_w == c.buf_w) return true;
    if (c.pics) |d| d.destroy();
    c.pics = null;
    c.pics_w = 0;
    const old = c.old orelse return false;
    const new = c.new orelse return false;
    const under = c.under orelse return false;
    if (c.buf_w <= 0 or c.h <= 0 or c.buf_w < @max(c.from_w, c.new_w)) return false;
    const bw: usize = @intCast(c.buf_w);
    const h: usize = @intCast(c.h);
    const ow: usize = @intCast(c.from_w);
    const nw: usize = @intCast(c.new_w);
    if (old.pixels.len < ow * h or new.pixels.len < nw * h) return false;
    _ = w32.GdiFlush();
    const d = blk: {
        const screen = w32.GetDC(null) orelse return false;
        defer _ = w32.ReleaseDC(null, screen);
        break :blk Dib32.create(screen, c.buf_w, c.h * 2) orelse return false;
    };
    const n = bw * h;
    const px = d.pixels;
    const opaque_ = 0xFF000000;
    for (0..h) |y| {
        const u_row = under.pixels[y * bw ..][0..bw];
        const band = px[y * bw ..][0..bw];
        const content = px[n + y * bw ..][0..bw];
        for (0..bw) |x| {
            band[x] = (if (x < ow) old.pixels[y * ow + x] else u_row[x]) | opaque_;
            content[x] = (if (x < nw) new.pixels[y * nw + x] else u_row[x]) | opaque_;
        }
    }
    const trail = pane_sidebar.railInsets(self.elevated()).trailingPx(self.scale);
    c.pics_inset = self.widenNarrowFrame(px[0..n], px[n..], under.pixels, bw, h, ow, nw, c.from_w < c.to_w) orelse trail;
    c.pics = d;
    c.pics_w = c.buf_w;
    return true;
}

/// The narrower of a declared glide's two pictures (`band`, the frame it
/// left, `ow` of it drawn; `content`, the frame it goes to, `nw`; both `bw` x
/// `h`, opaque) with its card widened to the picture's width (T2872,
/// `transition.widenCardRow`): the rail's when expanding, which is the frame
/// it left. The card's material is drawn alone at both widths for it - once
/// a glide, at its declaration. Returns how far inside the column's edge the
/// card reads as ending at rest (`transition.visibleEnd` on that material's
/// middle row against `under`, `bw` wide, at the film's 6-level threshold):
/// where the cut goes, so the card's edge in the glide is the one at rest.
/// Null, and the picture left as it was, when that cannot be drawn.
pub fn widenNarrowFrame(self: *PaneSidebar, band: []u32, content: []u32, under: []const u32, bw: usize, h: usize, ow: usize, nw: usize, expanding: bool) ?i32 {
    const pic = if (expanding) band else content;
    const fw = if (expanding) ow else nw;
    if (fw == 0 or fw >= bw or h == 0 or under.len < bw * h) return null;
    const bare_n = self.alloc.alloc(u32, fw * h) catch return null;
    defer self.alloc.free(bare_n);
    const bare_w = self.alloc.alloc(u32, bw * h) catch return null;
    defer self.alloc.free(bare_w);
    const desk = self.window.deskBackdrop();
    const material: Material = if (desk != null) .{ .pane = self.window.paneGlass() } else .card;
    const bg = self.theme().bg;
    // The card's top and bottom are the same in both modes; its right edge
    // is the trailing inset in from the frame's.
    const l = self.currentLayout();
    const trail = pane_sidebar.railInsets(self.elevated()).trailingPx(self.scale);
    const hi: i32 = @intCast(h);
    var card = l.card;
    card.right = @as(i32, @intCast(fw)) - trail;
    paintMaterial(bare_n, @intCast(fw), hi, bg, self.scale, material, desk, card);
    card.right = @as(i32, @intCast(bw)) - trail;
    paintMaterial(bare_w, @intCast(bw), hi, bg, self.scale, material, desk, card);
    // The frame sits in the picture's first `fw` columns of each row, over
    // the desk past them; it is copied out first, since the row is written
    // over in place.
    const row = self.alloc.alloc(u32, fw) catch return null;
    defer self.alloc.free(row);
    for (0..h) |y| {
        const out = pic[y * bw ..][0..bw];
        @memcpy(row, out[0..fw]);
        transition.widenCardRow(out, row, bare_n[y * fw ..][0..fw], bare_w[y * bw ..][0..bw]);
        for (out) |*p| p.* |= 0xFF000000;
    }
    const mid = h / 2;
    const end = transition.visibleEnd(bare_n[mid * fw ..][0..fw], under[mid * bw ..][0..fw], 6);
    if (end == 0) return null;
    return @intCast(fw - end);
}

/// Where the compositor has a declared glide's edge now (T2856): a followed
/// one on the follower it was declared on, one on its own clock where that
/// clock has it. The window's width when it is not declared.
pub fn reachedWidth(self: *PaneSidebar, c: *const xf.Column) i32 {
    if (!c.declared) return self.columnWidth(c);
    if (!c.following) return c.widthAt(transition.nowMs());
    const t0 = c.decl_t0 orelse return c.decl_to_w;
    const now = std.time.Instant.now() catch return c.decl_to_w;
    const t_s = @as(f64, @floatFromInt(now.since(t0))) / std.time.ns_per_s;
    return transition.followedEdgeAt(c.decl_w0, c.decl_to_w, c.decl_tau_s, t_s);
}

/// The glide is over: the column at the width it went to, repainted plain.
pub fn landColumn(self: *PaneSidebar) void {
    const c = self.column orelse return;
    // A declared glide's visual comes down only once the window under it
    // shows the column as it lands (T2827), so no frame shows the window at
    // the width it held.
    self.column.?.declared = false;
    self.dropColumn();
    const f = c.frames;
    log.info("pane sidebar column glide done width={d} frames={d} steps={d} gap_max_us={d} paint_max_us={d} drawn={d} followed={} declared={}", .{ c.to_w, f.count, f.steps, f.gap_max_us, f.cost_max_us, c.drawn, c.following, c.declared });
    var cur: w32.RECT = undefined;
    if (w32.GetClientRect(self.hwnd, &cur) != 0 and cur.right - cur.left != c.to_w) {
        _ = w32.SetWindowPos(self.hwnd, null, 0, 0, c.to_w, cur.bottom - cur.top, w32.SWP_NOMOVE | w32.SWP_NOZORDER | w32.SWP_NOACTIVATE);
    }
    _ = w32.InvalidateRect(self.hwnd, null, 0);
    _ = w32.UpdateWindow(self.hwnd);
    if (c.declared) self.window.dropSidebarColumn();
}

/// Stop the glide, if one runs, without placing or repainting.
pub fn dropColumn(self: *PaneSidebar) void {
    if (self.column) |*c| if (c.declared) self.window.dropSidebarColumn();
    if (self.column) |*c| c.deinit();
    self.column = null;
    FrameClock.disarm(self.hwnd, TIMER_COLUMN);
}

/// A frame of the glide: the column a step wider or narrower and repainted;
/// once it is over, placed at its new width by the window, as any layout
/// places it.
pub fn onColumnTick(self: *PaneSidebar) void {
    const c = self.column orelse {
        FrameClock.disarm(self.hwnd, TIMER_COLUMN);
        return;
    };
    const now = transition.nowMs();
    if (!c.anchored) {
        // The first frame (T2401): the layout that started the glide does not
        // count against it.
        const period_ms = @max(1, FrameClock.periodNs() / std.time.ns_per_ms);
        const at = now - frame_clock.firstFrame(now -| c.start_ms, period_ms);
        if (at != c.start_ms) log.info("pane sidebar column glide first frame {d} ms after its start, counted as {d}", .{ now -| c.start_ms, now - at });
        self.column.?.start_ms = at;
        self.column.?.anchored = true;
        return self.onColumnTick();
    }
    if (c.done(now)) {
        // A declared glide's visual comes down only once the window under it
        // shows the column as it lands (T2856, as `landColumn`).
        self.column.?.declared = false;
        self.dropColumn();
        const f = c.frames;
        log.info("pane sidebar column glide done width={d} frames={d} steps={d} gap_max_us={d} paint_max_us={d} drawn={d} followed={} declared={}", .{ c.to_w, f.count, f.steps, f.gap_max_us, f.cost_max_us, c.drawn, c.following, c.declared });
        self.window.syncPaneSidebar();
        _ = w32.InvalidateRect(self.hwnd, null, 0);
        _ = w32.UpdateWindow(self.hwnd);
        if (c.declared) self.window.dropSidebarColumn();
        return;
    }
    // The compositor plays it (T2856): the clock only waits for its end.
    if (c.declared) return;
    var cur: w32.RECT = undefined;
    if (w32.GetClientRect(self.hwnd, &cur) == 0) return;
    if (!c.declare_tried) {
        self.column.?.declare_tried = true;
        if (self.declareColumn(&self.column.?, cur.right - cur.left, null)) return;
    }
    const w = c.widthAt(now);
    self.column.?.frames.step();
    if (w != cur.right - cur.left) {
        _ = w32.SetWindowPos(self.hwnd, null, 0, 0, w, cur.bottom - cur.top, w32.SWP_NOMOVE | w32.SWP_NOZORDER | w32.SWP_NOACTIVATE);
    }
    // Painted in THIS frame (T2401, the chrome_reposition rule): WM_PAINT is
    // only made when the queue is empty, and under the edge drag that flips
    // the column the mouse moves and the frame clock's posts never let it
    // be - the user's log had collapses ending with frames=0.
    _ = w32.InvalidateRect(self.hwnd, null, 0);
    _ = w32.UpdateWindow(self.hwnd);
}

/// How much wider than the width it goes to a kept frame an edge drag has
/// outgrown is drawn again (T2729): room for the moves of a pull that keeps
/// going outward, so it is drawn a few times a glide rather than on every one.
pub const column_headroom_dip: f32 = 96;

/// Draw what glide `c` keeps for its frames (T2403), unless it already
/// holds them: the frame it goes to, the backdrop and the buffer they are
/// composed in, for a column drawn `w` wide. False when one cannot be made.
pub fn keepColumnFrames(self: *PaneSidebar, c: *xf.Column, hdc: w32.HDC, w: i32, h: i32) bool {
    // The frame it goes to and the backdrop are drawn once for the glide and
    // only composed per frame (T2403): drawn afresh every frame they cost
    // more than a 120 Hz period. A frame wider than the width it now goes to
    // (an edge drag pulling back mid-glide) is kept and cut at the column's
    // edge, the way Mac's host clips its panel; only one too narrow to reach
    // the edge is drawn again, and then with headroom (T2729) so a pull that
    // keeps going outward does not outgrow it again on its next move. The
    // column is repainted plain as it lands.
    const kept_w: i32 = if (c.new != null) c.new_w else 0;
    const headroom: i32 = @intFromFloat(@round(column_headroom_dip * self.scale));
    const cap = pane_sidebar.columnPxFor(.expanded, pane_sidebar.max_width_dip, self.scale, self.elevated());
    if (transition.keptColumnWidth(kept_w, c.to_w, headroom, cap)) |nw| {
        if (c.new) |d| d.destroy();
        c.new = null;
        const d = Dib32.create(hdc, nw, h) orelse return false;
        c.new = d;
        c.new_w = nw;
        c.drawn += 1;
        // Laid out at the width it is drawn at, not the one it goes to
        // (`rawLayout` reads `to_w`): drawn with headroom, the card reaches
        // the kept frame's edge and is cut at the column's, so the column
        // never shows the card's edge short of its own.
        const to_w = c.to_w;
        c.to_w = nw;
        defer c.to_w = to_w;
        self.paintFrame(d.dc, nw, h);
        _ = w32.GdiFlush();
    }
    const buf_w = @max(@max(c.from_w, c.new_w), w);
    if (c.under == null or c.out == null or c.buf_w != buf_w) {
        inline for (.{ "under", "out" }) |f| {
            if (@field(c, f)) |d| d.destroy();
            @field(c, f) = null;
        }
        c.buf_w = 0;
        c.under = Dib32.create(hdc, buf_w, h) orelse return false;
        c.out = Dib32.create(hdc, buf_w, h) orelse return false;
        c.buf_w = buf_w;
        // What the window draws where neither card reaches: the desk in the
        // elevated style, else the terminal background.
        const t = self.theme();
        if (self.window.deskBackdrop()) |d| copyDesk(c.under.?.pixels, buf_w, h, d, t.bg) else {
            @memset(c.under.?.pixels, (@as(u32, t.bg.r) << 16) | (@as(u32, t.bg.g) << 8) | t.bg.b);
        }
    }
    return true;
}

/// One frame of the glide into `hdc` (`w` x `h`, the column as wide as it is
/// drawn now): the frame it left fading out and the new mode's - drawn once
/// at the width it goes to (`keepColumnFrames`) - fading in, both cut at the column's edge
/// (`transition.composeColumn`). False when there is nothing to compose and
/// the plain frame is painted instead.
pub fn paintColumn(self: *PaneSidebar, hdc: w32.HDC, w: i32, h: i32) bool {
    const c = &(self.column.?);
    const old = c.old orelse return false;
    if (c.h != h or w <= 0 or h <= 0 or c.to_w <= 0) return false;
    const t0 = transition.nowUs();
    defer c.frames.note(t0, transition.nowUs() -| t0);
    // Followed, by how far the card is between its two widths (T2406).
    const p = if (c.following) transition.followProgress(c.from_w, c.to_w, w) else c.progress(t0 / std.time.us_per_ms);
    if (!self.keepColumnFrames(c, hdc, w, h)) return false;
    const buf_w = c.buf_w;
    const out = c.out.?;
    // Last frame's edge bar was drawn into it by GDI: finished before the
    // pixels are written here.
    _ = w32.GdiFlush();
    transition.composeColumnStrided(out.pixels, buf_w, w, h, old.pixels, c.from_w, c.new.?.pixels, c.new_w, c.under.?.pixels, p);
    // The edge's bar on the card's DRAWN edge (T2406, Mac 7e2d0a9da
    // `gripInWindow`): laid out at the width the column goes to, shifted to
    // the one it is drawn at. Painted into the new frame it was cut off
    // expanding and stood inside the card collapsing.
    _ = w32.SetViewportOrgEx(out.dc, w - c.to_w, 0, null);
    self.paintEdgeBar(out.dc, c.to_w, h);
    _ = w32.SetViewportOrgEx(out.dc, 0, 0, null);
    _ = w32.BitBlt(hdc, 0, 0, w, h, out.dc, 0, 0, w32.SRCCOPY);
    return true;
}
