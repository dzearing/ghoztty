const Window = @import("Window.zig");

const std = @import("std");
const App = @import("App.zig");
const PaneView = @import("PaneView.zig");
const SplitTree = @import("../../datastruct/split_tree.zig").SplitTree;
const pane_stash = @import("pane_stash.zig");
const pane_tabs = @import("pane_tabs.zig");
const pane_sidebar = @import("pane_sidebar.zig");
const w32 = @import("win32.zig");
const chrome_comp = @import("chrome_comp.zig");
const split_geometry = @import("split_geometry.zig");
const gutter_bar = @import("gutter_bar.zig");
const pane_stack_grid = @import("pane_stack_grid.zig");
const pane_stack_layout = @import("pane_stack_layout.zig");
const pane_stack_strip = @import("pane_stack_strip.zig");
const strip_uia = @import("strip_uia.zig");
const pane_stack_slide = @import("pane_stack_slide.zig");
const strip_face = @import("strip_face.zig");
const vacated_headers = @import("vacated_headers.zig");
const busy_light = @import("busy_light.zig");
const strip_label = @import("strip_label.zig");
const strip_close = @import("strip_close.zig");
const PaneDesk = @import("PaneDesk.zig");
const type_ramp = @import("type_ramp.zig");
const color_math = @import("color_math.zig");

const CpuLap = Window.CpuLap;
const GutterPaint = Window.GutterPaint;
const MAX_DRAG_NODES = Window.MAX_DRAG_NODES;
const PaneSlot = Window.PaneSlot;
const WM_APP_STRIP_INVOKE = Window.WM_APP_STRIP_INVOKE;
const childClientRect = Window.childClientRect;
const gutterBarReach = Window.gutterBarReach;
const headerFootprint = Window.headerFootprint;
const log = Window.log;
const paintFlatBands = Window.paintFlatBands;
const paintRearrangeHeaders = Window.paintRearrangeHeaders;
const resizeTrace = Window.resizeTrace;
const stackTrace = Window.stackTrace;
const stackTraceOn = Window.stackTraceOn;
const vacatedBoxOwedOff = Window.vacatedBoxOwedOff;
const vacatedChangedOnlyOff = Window.vacatedChangedOnlyOff;
const winRect = Window.winRect;

/// Size every STASHED pane to the slot the full layout would give it, and
/// keep it hidden (T1827, main c6826b79a). A stashed terminal is still
/// running; told it was some placeholder size it would re-render its program
/// at that size, and again on restore. Sized as the full tree lays it out, it
/// already holds the size it will come back at. Falls back to the whole grid
/// when the full layout could not be made.
pub fn placeStashed(self: *Window, tree: SplitTree(PaneView), rect: w32.RECT, hdwp: *?w32.HDWP) void {
    var full = self.stackGridOf(.all);
    defer if (full) |*g| g.deinit();
    var it = tree.iterator();
    while (it.next()) |entry| {
        const view = entry.view;
        if (!pane_stash.isStashed(view)) continue;
        const slot = if (full) |*g|
            (if (g.placement(pane_stack_grid.viewId(view))) |p| winRect(p.rect) else rect)
        else
            rect;
        // Nothing reads a stashed pane's frame: it gives back its render
        // targets (T3104, Mac e15077861).
        view.hideReleasing();
        if (view.hwnd()) |h| self.placeLeaf(hdwp, view, h, slot, false);
    }
}

/// The user's `split-divider-color`, or the fallback derived from the
/// terminal background.
///
/// Public because EVERY divider in the window reads it (T250): the split
/// dividers below and the hero/carousel divider in `HeroCarousel.paint`. Two
/// call sites resolving the same config key separately is how the hero divider
/// ended up ignoring `split-divider-color` while the divider next to it
/// honored it. The contrast floor is NOT applied here — that is
/// `split_geometry.dividerPaint`'s job, against whichever background the
/// particular divider has to read against.
///
/// T581: the fallback is `split_geometry.fallbackColor(background)`, Mac's
/// formula, not a fixed gray. It is derived from the CONFIGURED terminal
/// background — the same input Mac's `splitDividerColor` reads — so both
/// dividers still get one answer even though the hero divider goes on to floor
/// it against its own band.
pub fn dividerConfiguredColor(self: *Window) color_math.Rgb {
    if (self.app.config.@"split-divider-color") |c| return .{ .r = c.r, .g = c.g, .b = c.b };
    const bg = self.app.config.background;
    return split_geometry.fallbackColor(.{ .r = bg.r, .g = bg.g, .b = bg.b });
}

/// The post-layout `GetDC` pass: the bands a layout can MOVE (see the call
/// site in `layoutSplits`). One painter so `paintAlphaCorrect` wraps both.
pub fn paintMovedBands(self: *Window, hdc: w32.HDC) void {
    // One grid for every band below (T2994).
    self.beginPaintGrid();
    defer self.endPaintGrid();
    // The desk and the headers over it go up in one commit (T2544), as a
    // paint's do.
    const host: ?*chrome_comp.Host = if (self.chrome_host) |*h| (if (h.defer_commit) null else h) else null;
    if (host) |h| h.beginBatch();
    defer if (host) |h| {
        if (self.hwnd) |w| resizeTrace("bands-flush", w);
        h.flush() catch self.deskVisualFailed();
        if (stackTraceOn()) _ = w32.QueryPerformanceCounter(&Window.moved_band_stamps.flushed);
        if (self.hwnd) |w| resizeTrace("bands-flushed", w);
    };
    // The flat style's bands to its desk visual (T2545), strips included.
    const flat = self.flatPass(hdc, paintFlatBands, true);
    if (!flat) self.paintDividers(hdc);
    if (self.hwnd) |w| resizeTrace("bands-desk", w);
    if (stackTraceOn()) _ = w32.QueryPerformanceCounter(&Window.moved_band_stamps.desk);
    // Same moved-band argument, one level in: a pane that just slid
    // takes its header band with it (T1530). On the compositor they paint
    // the desk's overlay, and the rest of it stays (T2544).
    if (self.overlayRoute())
        // The box is the bounds of every header the painter draws (T4388).
        self.overlayPass(hdc, self.rearrangeHeadersBox(), true, paintRearrangeHeaders)
    else if (!flat)
        // The flat desk drew them with its bands (T4427).
        self.paintRearrangeHeaders(hdc);
    if (stackTraceOn()) _ = w32.QueryPerformanceCounter(&Window.moved_band_stamps.headers);
    // A strip moves with its stack, and a banner change re-lays the window
    // out, so the relabelled strip is painted here too (T2109).
    if (!flat) self.paintStackStrips(hdc);
    if (stackTraceOn()) _ = w32.QueryPerformanceCounter(&Window.moved_band_stamps.strips);
}

/// Paint divider lines between split panes in the active tab.
pub fn paintDividers(self: *Window, hdc: w32.HDC) void {
    // Re-recorded below by a flat paint; any other shape draws no gutter.
    self.painted_gutters_len = 0;
    if (self.tab_count == 0) return;
    // An elevated hero tab sits on the desk (T2104 glass, as a card; T2149
    // solid, without one); the carousel paints its own band, and a flat
    // hero tab is the carousel's to paint whole.
    if (self.tab_hero_active[self.active_tab]) {
        if (self.paneStyle() == .elevated) self.paintPaneDesk(hdc);
        return;
    }
    // The elevated style has no divider line: the gap IS the divider, and
    // everything the window owns around the panes is the desk (T1831).
    if (self.paneStyle() == .elevated) {
        // The desk's gutters are left under a growing card the same way (T2418).
        if (self.stackGrid()) |g| {
            var desk_grid = g;
            defer desk_grid.deinit();
            self.recordPaintedGutters(&desk_grid);
        }
        return self.paintPaneDesk(hdc);
    }
    const tree = self.tab_trees[self.active_tab];
    if (!pane_stash.isVisiblySplit(tree)) return;
    if (tree.zoomed != null) return;
    const configured = self.dividerConfiguredColor();

    // T233: the hovered/dragged divider paints shaded, and which way to shade
    // is decided by the PANE background, not the OS theme — the divider has to
    // read against the two panes it separates, and a light terminal in a dark
    // Windows theme is an ordinary configuration.
    //
    // T251: the same background is what the 3:1 chrome contrast floor is
    // measured against, for BOTH states. `dividerPaint` owns all of it; the
    // config value is never rewritten, only the paint is floored.
    const cfg_bg = self.app.config.background;
    const bg: color_math.Rgb = .{ .r = cfg_bg.r, .g = cfg_bg.g, .b = cfg_bg.b };
    const rest = split_geometry.dividerPaint(configured, bg, false);
    const brush = w32.CreateSolidBrush(w32.RGB(rest.r, rest.g, rest.b)) orelse return;
    defer _ = w32.DeleteObject(brush);

    const hot_rgb = split_geometry.dividerPaint(configured, bg, true);
    const hot_brush = w32.CreateSolidBrush(w32.RGB(hot_rgb.r, hot_rgb.g, hot_rgb.b));
    defer if (hot_brush) |hb| {
        _ = w32.DeleteObject(hb);
    };
    // A drag is a held hover (design system §5), and it outranks the pointer's
    // last hover position: mid-drag the pointer can leave the band entirely.
    const hot_handle: ?SplitTree(PaneView).Node.Handle =
        if (self.dragging_split) self.drag_split_handle else self.hover_split;

    var grid = self.stackGrid() orelse return;
    defer grid.deinit();
    // A gutter up as its own visual (T4294) is left plain here: the visual
    // draws its line and bar where the panes beside it are, and a line or bar
    // the desk drew would show at the desk's older place wherever a grown
    // pane's frame has not reached yet.
    const plain: ?SplitTree(PaneView).Node.Handle = if (self.drag_gutter_rendering) null else self.drag_gutter_handle;
    // T2125 (Mac 2811a3043): the flat style's gutter is 6 DIP with the line
    // down its middle - a real gutter, because every resizer takes the mouse
    // there and nowhere else. The window never erases, so the rest of every
    // gutter (between panes, between cards, between strips) is painted the
    // terminal background here, every pixel the window owns, or an old line
    // would stay on screen where a divider used to be (T155). The lines and
    // everything a pane or strip covers are clipped out first, so no pixel is
    // painted twice and nothing flickers.
    const saved = w32.SaveDC(hdc);
    var lines: [MAX_DRAG_NODES * 2]struct { rect: w32.RECT, hot: bool } = undefined;
    var nl: usize = 0;
    for (grid.result.dividers.items, 0..) |d, i| {
        if (nl >= lines.len) break;
        if (plain) |p| if (p.idx() == d.node) continue;
        // The dragged gutter drawn by the desk (T4330): the commit-coherence
        // oracle scores it against the viewer pages whose edges it drives,
        // from the upload that carries this paint.
        if (self.dragging_split and !self.drag_gutter_rendering and self.drag_split_handle.idx() == d.node)
            self.stageDeskGutterOracle(winRect(grid.dividerGutter(i)));
        lines[nl] = .{
            .rect = self.flatLine(winRect(grid.dividerGutter(i)), d.direction),
            .hot = if (hot_handle) |h| h.idx() == d.node else false,
        };
        nl += 1;
    }
    // In the flat style the cards on show meet at a line, as panes side by
    // side do; a grip anywhere else is only a cursor (Mac `StackGrip`).
    for (grid.result.stack_handles.items, 0..) |sh, i| {
        if (nl >= lines.len) break;
        if (std.meta.activeTag(sh.kind) != .between) continue;
        lines[nl] = .{ .rect = self.flatLine(winRect(grid.stackHandleGutter(i)), sh.direction), .hot = false };
        nl += 1;
    }
    for (lines[0..nl]) |l| _ = w32.ExcludeClipRect(hdc, l.rect.left, l.rect.top, l.rect.right, l.rect.bottom);
    self.recordPaintedGutters(&grid);
    var leaves = grid.result.leaves.iterator();
    while (leaves.next()) |e| {
        // A strip held short of its reach (T2312) is painted that short, so
        // the rest of its tab is background here.
        // A card still gliding to its slot (T2415) is not there yet: the slot
        // holds whatever the glide left in it - the gap a folding pane is
        // leaving, the backdrop beside a pane held at its old size - and
        // nothing else paints it, so it is filled like any gutter. The
        // panes themselves are clipped off by `WS_CLIPCHILDREN`.
        const shown = if (e.value_ptr.tab != null)
            (if (grid.placement(e.key_ptr.*)) |p| (self.deskStripTab(e.key_ptr.*, p) orelse continue).tab else continue)
        else if (!e.value_ptr.is_tucked and self.stackSlideRect(e.key_ptr.*) == null) grid.px(e.value_ptr.frame) else continue;
        _ = w32.ExcludeClipRect(hdc, shown.left, shown.top, shown.right, shown.bottom);
    }
    if (w32.CreateSolidBrush(w32.RGB(cfg_bg.r, cfg_bg.g, cfg_bg.b))) |bg_brush| {
        var area = self.gridRect();
        _ = w32.FillRect(hdc, &area, bg_brush);
        _ = w32.DeleteObject(bg_brush);
    }
    if (saved != 0) _ = w32.RestoreDC(hdc, saved);
    for (lines[0..nl]) |*l| _ = w32.FillRect(hdc, &l.rect, if (l.hot) hot_brush orelse brush else brush);
    // The hovered or dragged gutter's accent bar over its line (T2253) -
    // the visual's to draw while one is up (T4294).
    if (self.litGutterBar(&grid)) |lit| if (plain == null) {
        var line_rects: [MAX_DRAG_NODES * 2]w32.RECT = undefined;
        var line_hot: [MAX_DRAG_NODES * 2]bool = undefined;
        for (lines[0..nl], 0..) |l, i| {
            line_rects[i] = l.rect;
            line_hot[i] = l.hot;
        }
        self.paintFlatGutterBar(hdc, lit, .{ .r = cfg_bg.r, .g = cfg_bg.g, .b = cfg_bg.b }, rest, hot_rgb, line_rects[0..nl], line_hot[0..nl]);
    };
}

/// Remember every gutter this paint draws into (T2418): the dividers' and the
/// between-card grips'. Whole gutters, not just the lines, because the bar
/// covers the gutter and the gutter is what a moved divider leaves behind.
pub fn recordPaintedGutters(self: *Window, grid: *const pane_stack_grid.Grid) void {
    var n: usize = 0;
    for (0..grid.result.dividers.items.len) |i| {
        if (n >= self.painted_gutters.len) break;
        self.painted_gutters[n] = winRect(grid.dividerGutter(i));
        n += 1;
    }
    for (grid.result.stack_handles.items, 0..) |sh, i| {
        if (n >= self.painted_gutters.len) break;
        if (std.meta.activeTag(sh.kind) != .between) continue;
        self.painted_gutters[n] = winRect(grid.stackHandleGutter(i));
        n += 1;
    }
    self.painted_gutters_len = n;
}

/// Fill the gutters the previous divider paint drew with the terminal
/// background, under the panes as well as around them (T2418). Runs after a
/// layout pass has placed the panes and before it paints the new bands, so a
/// gutter that is still a gutter is painted over again at once, and one that a
/// pane grew over holds plain background instead of an old copy of the line
/// and bar. A pane's renderer presents its new size a frame or two after the
/// pane moves; until it does, the window's own pixels are what show in the
/// strip it grew into, and those were the trail of bars the user reported.
pub fn clearVacatedGutters(self: *Window, hwnd: w32.HWND) void {
    // The header bands first (T4295): the same pass, the same reason.
    self.clearVacatedHeaders(hwnd);
    const n = self.painted_gutters_len;
    if (n == 0 or self.keep_vacated_gutters) return;
    const grid_rect = self.gridRect();
    var box: w32.RECT = .{ .left = std.math.maxInt(i32), .top = std.math.maxInt(i32), .right = std.math.minInt(i32), .bottom = std.math.minInt(i32) };
    for (self.painted_gutters[0..n]) |r| {
        box.left = @min(box.left, r.left);
        box.top = @min(box.top, r.top);
        box.right = @max(box.right, r.right);
        box.bottom = @max(box.bottom, r.bottom);
    }
    box.left = @max(box.left, grid_rect.left);
    box.top = @max(box.top, grid_rect.top);
    box.right = @min(box.right, grid_rect.right);
    box.bottom = @min(box.bottom, grid_rect.bottom);
    if (box.right <= box.left or box.bottom <= box.top) return;
    // No `DCX_CLIPCHILDREN`: these pixels are under a pane now (T1885 is the
    // same reach for the viewer's glass sheet). Clipped to the gutters' box so
    // the translucent path's buffer is a strip, not the window.
    const dc = w32.GetDCEx(hwnd, null, w32.DCX_CACHE | w32.DCX_CLIPSIBLINGS) orelse return;
    defer _ = w32.ReleaseDC(hwnd, dc);
    _ = w32.IntersectClipRect(dc, box.left, box.top, box.right, box.bottom);
    if (!self.clear_whole_gutters) self.excludeFromGutterClear(hwnd, dc);
    // Under the flat desk's visual the clear is the visual's (T2545).
    if (self.flatPass(dc, paintVacatedGutters, false)) return;
    self.paintAlphaCorrect(dc, paintVacatedGutters);
}

/// Keep the gutter clear off two kinds of pixel (T2400). This clear and the
/// band paint after it are separate GDI flushes, and the compositor can show
/// a frame between them - on a divider drag it did, two frames in every
/// tick: the whole old gutter flat background, no bar, no card rims.
///
/// * A gutter that is still a gutter: the new bands are painted over it
///   straight after, so clearing it first only ever shows the flash.
/// * A viewer pane: it is a GDI child, so its pixels live in this window's
///   surface, and it painted them at its new place during the batch. The
///   clear reaches under panes on purpose - a terminal's renderer covers the
///   strip once it presents - but nothing repaints a viewer, so a clear there
///   is a band of background over its address bar until its next paint.
pub fn excludeFromGutterClear(self: *Window, hwnd: w32.HWND, dc: w32.HDC) void {
    if (self.stackGrid()) |laid| {
        var grid = laid;
        defer grid.deinit();
        for (grid.result.dividers.items, 0..) |d, i| {
            self.excludeGutterAsShown(dc, winRect(grid.dividerGutter(i)), d.direction);
        }
        for (grid.result.stack_handles.items, 0..) |sh, i| {
            if (std.meta.activeTag(sh.kind) != .between) continue;
            self.excludeGutterAsShown(dc, winRect(grid.stackHandleGutter(i)), sh.direction);
        }
    }
    var it = self.tab_trees[self.active_tab].iterator();
    while (it.next()) |entry| {
        if (entry.view.viewer() == null) continue;
        const h = entry.view.hwnd() orelse continue;
        if (w32.IsWindowVisible(h) == 0) continue;
        const r = childClientRect(hwnd, h) orelse continue;
        _ = w32.ExcludeClipRect(dc, r.left, r.top, r.right, r.bottom);
    }
}

var gutter_clear_laid_only_state: ?bool = null;

/// `GHOZTTY_GUTTER_CLEAR_LAID_ONLY=1` keeps the gutter clear off the laid-out
/// gutters alone, as before T3969, for an A/B film.
pub fn gutterClearLaidOnly() bool {
    if (gutter_clear_laid_only_state == null)
        gutter_clear_laid_only_state = std.process.hasNonEmptyEnvVarConstant("GHOZTTY_GUTTER_CLEAR_LAID_ONLY");
    return gutter_clear_laid_only_state.?;
}

/// Keep the gutter clear off a gutter that is still a gutter, both where the
/// layout puts it and where it is drawn (T3969). Mid-glide - every pointer
/// move of a divider drag retargets one - the cards and the drag's bar are
/// drawn short of the laid-out gutter (`litGutterBar`, `Slide.shownGutter`),
/// so excluding the laid-out one alone let the clear wipe the bar on show,
/// and the compositor showed that frame before the band paint drew it back:
/// the bar blinking out for one frame on most pointer moves.
pub fn excludeGutterAsShown(self: *const Window, dc: w32.HDC, laid: w32.RECT, dir: pane_stack_layout.Direction) void {
    _ = w32.ExcludeClipRect(dc, laid.left, laid.top, laid.right, laid.bottom);
    if (gutterClearLaidOnly()) return;
    const s = if (self.stack_slide) |*sl| sl else return;
    const tol: i32 = @intFromFloat(@round(1.5 * self.scale));
    const at = s.shownGutter(
        .{ .left = laid.left, .top = laid.top, .right = laid.right, .bottom = laid.bottom },
        dir == .horizontal,
        @max(tol, 1),
    ) orelse return;
    _ = w32.ExcludeClipRect(dc, at.left, at.top, at.right, at.bottom);
}

/// Fill the header bands the window painted that are no longer bands with
/// the terminal background, under the panes as well as around them (T4295).
/// The flat style's half of T2418 for headers: a layout that moves a header
/// (a pane closed or split, a divider moved, the window resized) leaves its
/// old band in the window's surface, and where a pane now stands over it
/// `WS_CLIPCHILDREN` keeps every later paint off it. It showed on a divider
/// drag: the pane's picture narrows a frame ahead of the band paint, and the
/// sliver beside the divider showed an old header's close x at the height
/// it had before the window was last laid out.
///
/// The elevated style's desk owns those pixels and repaints them itself.
/// A band that is still a band is kept out of the clear - the band paint
/// covers it at once, and clearing it first is T2400's one-frame flash - and
/// so is a viewer pane, whose pixels are its own GDI paint.
pub fn clearVacatedHeaders(self: *Window, hwnd: w32.HWND) void {
    defer self.reseedPaintedHeaders();
    if (self.keep_vacated_gutters) return;
    if (self.paneStyle() == .elevated) return;
    const b = self.painted_headers.box() orelse return;
    const grid_rect = self.gridRect();
    const box: w32.RECT = .{
        .left = @max(b.left, grid_rect.left),
        .top = @max(b.top, grid_rect.top),
        .right = @min(b.right, grid_rect.right),
        .bottom = @min(b.bottom, grid_rect.bottom),
    };
    if (box.right <= box.left or box.bottom <= box.top) return;
    const dc = w32.GetDCEx(hwnd, null, w32.DCX_CACHE | w32.DCX_CLIPSIBLINGS) orelse return;
    defer _ = w32.ReleaseDC(hwnd, dc);
    _ = w32.IntersectClipRect(dc, box.left, box.top, box.right, box.bottom);
    self.excludeShownHeaders(dc);
    var it = self.tab_trees[self.active_tab].iterator();
    while (it.next()) |entry| {
        if (entry.view.viewer() == null) continue;
        const h = entry.view.hwnd() orelse continue;
        if (w32.IsWindowVisible(h) == 0) continue;
        const r = childClientRect(hwnd, h) orelse continue;
        _ = w32.ExcludeClipRect(dc, r.left, r.top, r.right, r.bottom);
    }
    var clip: w32.RECT = undefined;
    // 1 is NULLREGION: every band in the box is still a band.
    if (self.clipBox(dc, &clip) == 1) return;
    log.debug("vacated header bands cleared: {d} band(s) in {d},{d} {d}x{d}", .{
        self.painted_headers.items().len, box.left, box.top, box.right - box.left, box.bottom - box.top,
    });
    if (self.flatPass(dc, paintVacatedHeaders, false)) return;
    self.paintAlphaCorrect(dc, paintVacatedHeaders);
}

/// Keep a clear off every header band the layout shows now (T4295).
pub fn excludeShownHeaders(self: *Window, dc: w32.HDC) void {
    var bands: [MAX_DRAG_NODES]vacated_headers.Rect = undefined;
    for (bands[0..self.shownHeaderFootprints(&bands)]) |f| {
        _ = w32.ExcludeClipRect(dc, f.left, f.top, f.right, f.bottom);
    }
}

/// The record starts over from the bands the layout shows now (T4295): they
/// are on screen, or about to be, whether or not this pass repaints them, and
/// the next layout that moves one has to know it was there.
pub fn reseedPaintedHeaders(self: *Window) void {
    self.painted_headers.clear();
    var bands: [MAX_DRAG_NODES]vacated_headers.Rect = undefined;
    for (bands[0..self.shownHeaderFootprints(&bands)]) |f| self.painted_headers.add(f);
}

/// Every header band the active tab's layout shows, as `headerFootprint`s.
pub fn shownHeaderFootprints(self: *Window, out: []vacated_headers.Rect) usize {
    if (self.headerStyle() == null or self.tab_count == 0 or self.tab_hero_active[self.active_tab]) return 0;
    const tree = self.tab_trees[self.active_tab];
    var slots: [MAX_DRAG_NODES]PaneSlot = undefined;
    const n = if (tree.zoomed != null) blk: {
        slots[0] = .{ .view = undefined, .rect = self.gridRect() };
        break :blk @as(usize, 1);
    } else self.collectPaneSlots(&slots);
    var k: usize = 0;
    for (slots[0..n]) |slot| {
        if (k >= out.len) break;
        const l = self.rearrangeHeaderFor(slot.rect) orelse continue;
        out[k] = headerFootprint(l);
        k += 1;
    }
    return k;
}

pub fn paintVacatedHeaders(self: *Window, hdc: w32.HDC) void {
    const bg = self.app.config.background;
    const brush = w32.CreateSolidBrush(w32.RGB(bg.r, bg.g, bg.b)) orelse return;
    defer _ = w32.DeleteObject(brush);
    for (self.painted_headers.items()) |b| {
        var r: w32.RECT = .{ .left = b.left, .top = b.top, .right = b.right, .bottom = b.bottom };
        _ = w32.FillRect(hdc, &r, brush);
    }
}

pub fn paintVacatedGutters(self: *Window, hdc: w32.HDC) void {
    const bg = self.app.config.background;
    const brush = w32.CreateSolidBrush(w32.RGB(bg.r, bg.g, bg.b)) orelse return;
    defer _ = w32.DeleteObject(brush);
    for (self.painted_gutters[0..self.painted_gutters_len]) |*r| _ = w32.FillRect(hdc, r, brush);
}

/// Every shown pane of the active tab's window rect, in client pixels, into
/// `out` (T2418). Read before a layout batch, for `clearVacatedPaneStrips`.
pub fn snapshotPaneRects(self: *Window, out: []w32.RECT) usize {
    const parent = self.hwnd orelse return 0;
    var n: usize = 0;
    var it = self.tab_trees[self.active_tab].iterator();
    while (it.next()) |entry| {
        if (n >= out.len) break;
        const h = entry.view.hwnd() orelse continue;
        if (w32.GetWindowLongW(h, w32.GWL_STYLE) & w32.WS_VISIBLE_STYLE == 0) continue;
        const r = childClientRect(parent, h) orelse continue;
        out[n] = .{ .left = r.left, .top = r.top, .right = r.right, .bottom = r.bottom };
        n += 1;
    }
    return n;
}

/// Fill what the panes just left with the terminal background, the moment
/// the batch has moved them (T2418). A pane that moves leaves a strip of its
/// old frame in the window's own surface, and the band paint that covers it
/// comes after the per-pane popups have been placed - about 40 ms later on a
/// divider drag, two or three composited frames. Meanwhile the pane, already
/// presenting at its new place, sat beside that strip: the left edge of every
/// row's first glyph twice over, the user's doubled first column. The DC
/// clips to the children where they are NOW, so only uncovered pixels are
/// touched, and the band paint replaces the fill wherever a gutter, rim or
/// desk now lies.
pub fn clearVacatedPaneStrips(self: *Window, hwnd: w32.HWND, old: []const w32.RECT) void {
    if (old.len == 0 or self.keep_vacated_gutters) return;
    var box: w32.RECT = old[0];
    for (old[1..]) |r| {
        box.left = @min(box.left, r.left);
        box.top = @min(box.top, r.top);
        box.right = @max(box.right, r.right);
        box.bottom = @max(box.bottom, r.bottom);
    }
    var t_in: i64 = 0;
    if (stackTraceOn()) _ = w32.QueryPerformanceCounter(&t_in);
    const dc = w32.GetDCEx(hwnd, null, w32.DCX_CACHE | w32.DCX_CLIPSIBLINGS | w32.DCX_CLIPCHILDREN) orelse return;
    defer _ = w32.ReleaseDC(hwnd, dc);
    _ = w32.IntersectClipRect(dc, box.left, box.top, box.right, box.bottom);
    // On the desk the strips get the DESK, not the background (T2516). The
    // band paint that replaces this fill is a separate GDI flush, and the
    // compositor shows a frame between them: on a window-edge resize that was
    // one frame of flat background round every card on every step - the
    // user's "blank areas". Painted with the desk itself, the in-between frame
    // already shows the pixels the band paint will put there. The gutter
    // record is the PREVIOUS pass's until the band paint, which clears from it.
    if (self.applied_pane_style == .elevated and !self.tab_hero_active[self.active_tab]) {
        const gutters = self.painted_gutters;
        const gutters_len = self.painted_gutters_len;
        resizeTrace("vacated-dc", hwnd);
        const lap = CpuLap.start();
        // Only what the compose changed goes out (T2732), not the whole box
        // the panes left: the band paint after this blits what the box clip
        // kept off (`PaneDesk.carry`), so the two paints no longer put the
        // desk out twice on every glide tick. A desk on the compositor keeps
        // its whole-paint semantics (its overlay erase and under-desk clear).
        const gdi_desk = if (self.chrome_host) |*ch| !ch.deskLive() else true;
        const changed_only = gdi_desk and !vacatedChangedOnlyOff();
        // T2950: what this paint blits inside `box` reaches the window, so
        // only what the clip kept off stays owed to the band paint - before
        // it, the band paint blitted everything this one had (a ~600 px wide
        // column of a 4K desk, a second time, on every fold tick).
        const box_owed = changed_only and !vacatedBoxOwedOff();
        if (changed_only) {
            self.pane_desk.blit_changed_only = true;
            self.pane_desk.clip_short = true;
            if (box_owed) {
                const area = self.deskRect();
                self.pane_desk.clip_box = .{
                    .left = box.left - area.left,
                    .top = box.top - area.top,
                    .right = box.right - area.left,
                    .bottom = box.bottom - area.top,
                };
            }
        }
        defer self.pane_desk.clip_box = null;
        var t_dc: i64 = 0;
        if (stackTraceOn()) {
            _ = w32.QueryPerformanceCounter(&t_dc);
            Window.moved_band_stamps = .{};
            Window.sink_stamps = .{};
            Window.glass_send_stats = .{};
            label_cost = .{};
        }
        self.pane_desk.last_stamps = .{};
        self.paintAlphaCorrect(dc, paintMovedBands);
        self.pane_desk.blit_changed_only = false;
        self.pane_desk.clip_short = false;
        if (stackTraceOn()) {
            // Where a slow vacated paint went (T2732): the DC, the desk paint's
            // phases (`PaneDesk.last_stamps`), and the bands after the desk.
            var t_out: i64 = 0;
            _ = w32.QueryPerformanceCounter(&t_out);
            const s = self.pane_desk.last_stamps;
            const b = Window.moved_band_stamps;
            // Each stamp as QPC ticks after `in` (0 where the paint never got
            // there), so the line fits a ring slot.
            const at = struct {
                fn f(t0: i64, t: i64) i64 {
                    return if (t == 0) 0 else t - t0;
                }
            }.f;
            stackTrace("stack trace vacated in={d} dc={d} desk_in={d} ready={d} composed={d} iters={d} extent={d} textout={d} misses={d} drawn={d} named={d} desk_out={d} bands_desk={d} headers={d} out={d} hit={} why={s} cover={d} area={d} rects={d}", .{
                t_in,                 at(t_in, t_dc),    at(t_in, s.enter),  at(t_in, s.ready),
                at(t_in, s.composed), label_cost.iters,  label_cost.extent,  label_cost.out,
                label_cost.misses,    at(t_in, s.drawn), at(t_in, s.named),  at(t_in, s.done),
                at(t_in, b.desk),     at(t_in, b.headers), at(t_in, t_out), s.hit,
                @tagName(PaneDesk.full_why), PaneDesk.full_permille,
                s.area,               s.rects,
            });
            // T2946: the desk paint's tail on its own line (a ring slot cuts
            // the line above short): each stamp as ticks after the desk paint.
            const g = Window.glass_send_stats;
            // T2774: what the paint blit (-1: the whole desk), and the window's
            // invalid box it was handed (`also_blit`, desk pixels).
            const lb = self.pane_desk.last_blit;
            var also_area: i64 = 0;
            for (self.pane_desk.also_blit) |r| also_area += @as(i64, r.right - r.left) * (r.bottom - r.top);
            stackTrace("stack trace vacated tail glow={d} under={d} glass={d} bands={d} strips={d} flushed={d} terms={d} term_ticks={d} viewers={d} viewer_ticks={d} blit={d} blit_rects={d} also={d} also_rects={d} rgn={d}/{d}", .{
                at(s.done, b.glow), at(s.done, b.under), at(s.done, b.glass), at(s.done, b.desk),
                at(b.headers, b.strips), at(b.headers, b.flushed),
                g.terms,            g.term_ticks,       g.viewers,          g.viewer_ticks,
                if (lb) |r| r.area() else -1, if (lb) |r| r.len else 0,
                also_area,          self.pane_desk.also_blit.len,
                Window.update_rgn_probe.kind, Window.update_rgn_probe.rects,
            });
            // T2843: the desk sink's send split - the device upload, then the
            // overlay's mirror of it - and what went up.
            const sk = Window.sink_stamps;
            if (sk.in != 0) stackTrace("stack trace vacated sink in={d} up={d} mirror={d} rects={d} px={d} draws={d} begin={d} update={d} end={d}", .{
                at(t_in, sk.in), at(sk.in, sk.up), at(sk.up, sk.mirror), sk.rects, sk.px,
                sk.draws,        sk.begin,         sk.update,          sk.end,
            });
            if (lb) |r| for (r.slice()) |q| {
                stackTrace("stack trace vacated blit l={d} t={d} r={d} b={d}", .{ q.left, q.top, q.right, q.bottom });
            };
            if (self.pane_desk.last_rects) |lr| for (lr.slice()) |r| {
                stackTrace("stack trace vacated rect l={d} t={d} r={d} b={d}", .{ r.left, r.top, r.right, r.bottom });
            };
        }
        lap.report("vacated");
        // A changed-only paint that still put out the whole desk (T2774), so
        // `edge-drag-rate.ps1 -Trace` can count them: before T2774 the
        // window's invalid BOX (a window-edge step's vacated strips span the
        // desk) sent ~80% of steps here, and the band paint after each one.
        if (changed_only and self.pane_desk.last_blit == null) resizeTrace("vacated-whole", hwnd);
        resizeTrace("vacated-painted", hwnd);
        // The box is current now: this paint put out everything in it that
        // changed or that the window held invalid (`also_blit`). So the band
        // paint's invalid box is what lies outside it (T2950), not the column
        // the moved panes exposed, which it used to blit again.
        if (box_owed) _ = w32.ValidateRect(hwnd, &box);
        // No band paint follows to clear from the old record (T2577): this
        // paint's is the one the next pass has to clear.
        if (!self.vacatedPaintIsFinal()) {
            self.painted_gutters = gutters;
            self.painted_gutters_len = gutters_len;
        }
        self.vacated_desk_painted = true;
        return;
    }
    self.vacated_pane_strips = old;
    defer self.vacated_pane_strips = &.{};
    if (self.flatPass(dc, paintVacatedPaneStrips, false)) return;
    self.paintAlphaCorrect(dc, paintVacatedPaneStrips);
}

pub fn paintVacatedPaneStrips(self: *Window, hdc: w32.HDC) void {
    const bg = self.app.config.background;
    const brush = w32.CreateSolidBrush(w32.RGB(bg.r, bg.g, bg.b)) orelse return;
    defer _ = w32.DeleteObject(brush);
    for (self.vacated_pane_strips) |*r| _ = w32.FillRect(hdc, r, brush);
}

/// The flat style's gutter bar (T2253): composed over what the gutter shows
/// under it - the terminal background and the divider lines - in a small
/// buffer, and blitted. The window paints with `WS_CLIPCHILDREN`, so the
/// glow's edge over a pane is clipped off by the DC, as the desk's is.
pub fn paintFlatGutterBar(
    self: *Window,
    hdc: w32.HDC,
    lit: GutterPaint,
    bg: color_math.Rgb,
    rest: color_math.Rgb,
    hot: color_math.Rgb,
    lines: []const w32.RECT,
    lines_hot: []const bool,
) void {
    const reach = gutterBarReach(lit.core, self.scale);
    const w: usize = @intCast(@max(0, reach.right - reach.left));
    const h: usize = @intCast(@max(0, reach.bottom - reach.top));
    if (w == 0 or h == 0) return;
    const buf = self.app.core_app.alloc.alloc(u32, w * h) catch return;
    defer self.app.core_app.alloc.free(buf);
    const pack = struct {
        fn f(c: color_math.Rgb) u32 {
            return 0xFF00_0000 | (@as(u32, c.r) << 16) | (@as(u32, c.g) << 8) | c.b;
        }
    }.f;
    @memset(buf, pack(bg));
    for (lines, lines_hot) |l, is_hot| {
        const x0: usize = @intCast(std.math.clamp(l.left - reach.left, 0, @as(i32, @intCast(w))));
        const x1: usize = @intCast(std.math.clamp(l.right - reach.left, 0, @as(i32, @intCast(w))));
        const y0: usize = @intCast(std.math.clamp(l.top - reach.top, 0, @as(i32, @intCast(h))));
        const y1: usize = @intCast(std.math.clamp(l.bottom - reach.top, 0, @as(i32, @intCast(h))));
        var y = y0;
        while (y < y1) : (y += 1) @memset(buf[y * w + x0 .. y * w + x1], pack(if (is_hot) hot else rest));
    }
    gutter_bar.paint(buf, w, h, .{
        .left = lit.core.left - reach.left,
        .top = lit.core.top - reach.top,
        .right = lit.core.right - reach.left,
        .bottom = lit.core.bottom - reach.top,
    }, lit.color, self.scale, lit.strength);
    const bmi = w32.BITMAPINFO{ .bmiHeader = .{
        .biWidth = @intCast(w),
        .biHeight = -@as(i32, @intCast(h)),
        .biPlanes = 1,
        .biBitCount = 32,
        .biCompression = w32.BI_RGB,
    } };
    // The glow reaches ~11 px past the gutter on every side, and the buffer
    // under it is the terminal background: at the grid's top that reach is
    // the bottom of the tab bar, and nothing repaints the band after the drag
    // (T2569). The desk visual is clipped the same way (`flatPass`).
    const saved = w32.SaveDC(hdc);
    defer if (saved != 0) {
        _ = w32.RestoreDC(hdc, saved);
    };
    const clip = self.deskRect();
    _ = w32.IntersectClipRect(hdc, clip.left, @max(clip.top, self.chromeHeight()), clip.right, clip.bottom);
    _ = w32.StretchDIBits(hdc, reach.left, reach.top, @intCast(w), @intCast(h), 0, 0, @intCast(w), @intCast(h), buf.ptr, &bmi, w32.DIB_RGB_COLORS, w32.SRCCOPY);
}

/// The flat style's divider line inside `gutter` (T2125): `bandPx` wide down
/// the middle of it, along the whole gutter.
pub fn flatLine(self: *const Window, gutter: w32.RECT, d: pane_stack_layout.Direction) w32.RECT {
    var r = gutter;
    switch (d) {
        .horizontal => {
            const l = split_geometry.lineInGutter(gutter.left, gutter.right, self.scale);
            r.left = l.lo;
            r.right = l.hi;
        },
        .vertical => {
            const l = split_geometry.lineInGutter(gutter.top, gutter.bottom, self.scale);
            r.top = l.lo;
            r.bottom = l.hi;
        },
    }
    return r;
}

/// The strips of the panes tucked into a stack (T2109; Mac
/// `PaneStackTabView`): a dark band of the pane's own colour down the card's
/// leading edge, or across its top, with the pane's name along it - the
/// banner's title first, the same name the pane sidebar gives it
/// (`pane_sidebar.paneLabel`). Painted bottom first in the engine's paint
/// order, so where two strips overlap the one in front is the one a click
/// lands on (`Grid.stripAt`). The name is read on every paint, so a
/// `+set-banner` (whose layout pass repaints here) or a title change
/// (`onPaneTitleChanged`) shows at once.
///
/// In the elevated style the band itself is the desk's to paint
/// (`paintPaneDesk`, T2121), so its leading corners can be the card's
/// antialiased curve; only the name is laid on here - and on an opaque
/// window not even that, since the desk lays the names into its own blit
/// (`PaneDesk.names`, T2485).
pub fn paintStackStrips(self: *Window, hdc: w32.HDC) void {
    const elevated = self.paneStyle() == .elevated;
    // The desk just blitted the names with their bands (T2485), and in the
    // elevated style the names are all there is to lay here.
    if (elevated and self.pane_desk.names_laid) {
        self.pane_desk.names_laid = false;
        return;
    }
    self.paintStripBandsAndNames(hdc, !elevated);
}

/// The desk's `PaneDesk.Names` hook: the names alone, into its picture.
pub fn drawDeskStripNames(ctx: *anyopaque, hdc: w32.HDC) void {
    const self: *Window = @ptrCast(@alignCast(ctx));
    self.paintStripBandsAndNames(hdc, false);
}

pub fn paintStripBandsAndNames(self: *Window, hdc: w32.HDC, bands: bool) void {
    var strips: [MAX_DRAG_NODES]TuckedStrip = undefined;
    const n = self.tuckedStrips(&strips);
    if (n == 0) return;

    const bg = self.stripBackground();
    const light = color_math.isLight(bg);
    // The flat style's strip is a bar that lightens while hovered (T2121); a
    // card's is the card, whose hover changes only the ink (T2519).
    const strip_rgb = self.stripFace(bg, false);
    const hover_rgb = self.stripFace(bg, true);
    // Both kept across paints, keyed on what they were made for (T2996): this
    // runs on every paint of a window with tucked panes.
    const brush = self.strip_brush.get(w32.RGB(strip_rgb.r, strip_rgb.g, strip_rgb.b)) orelse return;
    const hover_brush = self.strip_hover_brush.get(w32.RGB(hover_rgb.r, hover_rgb.g, hover_rgb.b)) orelse return;
    // One face turned to read down a tall strip, one level for a short one.
    const across = self.stripLabelFont(false);
    const down = self.stripLabelFont(true);
    const old_mode = w32.SetBkMode(hdc, w32.TRANSPARENT);
    defer _ = w32.SetBkMode(hdc, old_mode);

    for (strips[0..n]) |s| {
        // A card on its way to or from its strip has no band or name yet:
        // its face carries the name (T2288).
        if (s.glide != null) continue;
        const hovered = if (self.strip_hover) |h| h == s.view else false;
        if (bands) {
            var band: w32.RECT = .{ .left = s.tab.left, .top = s.tab.top, .right = s.tab.right, .bottom = s.tab.bottom };
            _ = w32.FillRect(hdc, &band, if (hovered) hover_brush else brush);
        }
        // Its name rides its face (T2825).
        if (s.faced) continue;
        const ink = pane_stack_strip.inkRgb(if (hovered) hover_rgb else strip_rgb, light, hovered);
        // Its close button (T4533): the shared button, on the strip it sits on.
        strip_close.paintGdi(self, hdc, s, if (hovered) hover_rgb else strip_rgb);
        const font = (if (s.axis == .horizontal) down else across) orelse continue;
        self.paintStripLabel(hdc, s.view, s.label, s.axis, font, ink);
    }
}

/// A tucked pane's strip, in window pixels.
pub const TuckedStrip = struct {
    view: *PaneView,
    tab: pane_stack_strip.Rect,
    axis: pane_stack_layout.Direction,
    /// The part of `tab` that shows, where its name is centred: less what
    /// reaches under the strip in front of it (T2283, Mac afc64dc53).
    label: pane_stack_strip.Rect,
    /// Whether it lies before its stack's run: its shadow leans the other way.
    leads: bool,
    /// Set for a card still gliding into or out of its strip (T2307): `tab`
    /// is the card as drawn and this how far into the strip it is. It casts
    /// the blade shadow at that strength and is no band yet.
    glide: ?f32 = null,
    /// Moving on a face declared to the compositor (T2825): `tab` is the
    /// part it covers at both ends of the glide, and the face carries its
    /// name.
    faced: bool = false,
};

/// How far into its strip card `id` is while it glides in or out (T2307;
/// `strip_face.collapseOf` of the card as drawn), with the card; null when
/// it is not gliding to or from a strip.
pub fn stripGlide(self: *Window, id: pane_stack_grid.Id) ?struct { card: pane_stack_grid.PxRect, axis: pane_stack_layout.Direction, leads: bool, collapse: f32 } {
    const slide = if (self.stack_slide) |*s| s else return null;
    const face = slide.stripFace(id) orelse return null;
    return .{
        .card = face.card,
        .axis = face.axis,
        .leads = face.leads,
        .collapse = @floatCast(strip_face.collapseOf(face.card, self.scale)),
    };
}

/// Where tucked card `id`'s strip shows right now: its laid-out tab, or - for
/// a strip gaining its reach under a newcomer while the glide is under way -
/// that tab held at its old length by its outer edge (T2312,
/// `pane_stack_slide.Slide.shownStrip`). Null for a card with no strip.
pub fn shownStripTab(self: *Window, id: pane_stack_grid.Id, p: pane_stack_grid.Placement) ?pane_stack_grid.PxRect {
    const t = p.tab orelse return null;
    const slide = if (self.stack_slide) |*s| s else return t;
    return slide.shownStrip(id, t, p.tab_axis orelse .horizontal, p.strip_leads orelse true);
}

/// The acceptance oracle (pane-stack-strip-hold.ps1, T2328; Mac
/// `aStripStaysPutWhenAnotherCollapsesOntoIt` samples `placedTab`): where
/// every strip of the active tab that is not a card on the move shows right
/// now (`shownStripTab`), beside its laid-out tab. `when`: "glide" for a
/// glide tick, "settled" once the glide has landed. Debug builds only.
pub fn logShownStrips(self: *Window, when: []const u8) void {
    if (self.tab_count == 0) return;
    if (self.tab_hero_active[self.active_tab]) return;
    const tree = self.tab_trees[self.active_tab];
    if (tree.zoomed != null) return;
    var grid = self.stackGrid() orelse return;
    defer grid.deinit();
    var it = tree.iterator();
    while (it.next()) |entry| {
        if (pane_stash.isHidden(entry.view)) continue;
        const id = pane_stack_grid.viewId(entry.view);
        const p = grid.placement(id) orelse continue;
        const laid = p.tab orelse continue;
        if (self.stackSlideRect(id) != null) continue;
        const t = self.shownStripTab(id, p) orelse continue;
        log.debug("stack strip shown when={s} hwnd={x} leads={} left={d} top={d} right={d} bottom={d} laid_left={d} laid_right={d}", .{
            when,
            if (entry.view.hwnd()) |h| @intFromPtr(h) else 0,
            p.strip_leads orelse true,
            t.left,
            t.top,
            t.right,
            t.bottom,
            laid.left,
            laid.right,
        });
    }
}

/// Every tucked pane's strip in the active tab, bottom first in the engine's
/// paint order (T2109), with the cards gliding into or out of one at their
/// place in it (T2307). None in a hero tab or a zoomed one.
pub fn tuckedStrips(self: *Window, out: []TuckedStrip) usize {
    if (self.tab_count == 0) return 0;
    if (self.tab_hero_active[self.active_tab]) return 0;
    const tree = self.tab_trees[self.active_tab];
    if (tree.zoomed != null) return 0;
    var grid = self.stackGrid() orelse return 0;
    defer grid.deinit();
    var ids: [MAX_DRAG_NODES]pane_stack_grid.Id = undefined;
    var n: usize = 0;
    var it = tree.iterator();
    while (it.next()) |entry| {
        if (n >= ids.len or n >= out.len) break;
        if (pane_stash.isHidden(entry.view)) continue;
        const id = pane_stack_grid.viewId(entry.view);
        const p = grid.placement(id) orelse continue;
        // Still narrowing into its strip, or widening out of it (T2287): it
        // is a card until the glide reaches the strip, and the band appears
        // then - but its shadow is already on its way to a blade's (T2307).
        if (self.stackSlideRect(id) != null) {
            if (self.stripGlide(id) == null) continue;
        } else if (p.tab == null) continue;
        ids[n] = id;
        n += 1;
    }
    if (n == 0) return 0;
    pane_stack_layout.paintOrder(ids[0..n], &grid.result);
    var m: usize = 0;
    for (ids[0..n]) |id| {
        const p = grid.placement(id) orelse continue;
        if (self.stackSlideRect(id) != null) {
            const g = self.stripGlide(id) orelse continue;
            const tab: pane_stack_strip.Rect = .{ .left = g.card.left, .top = g.card.top, .right = g.card.right, .bottom = g.card.bottom };
            out[m] = .{ .view = @ptrFromInt(id), .tab = tab, .axis = g.axis, .label = tab, .leads = g.leads, .glide = g.collapse };
            m += 1;
            continue;
        }
        const laid = p.tab orelse continue;
        const axis = p.tab_axis orelse .horizontal;
        const leads = p.strip_leads orelse true;
        // Held short of its reach until the glide is over (T2312): what it
        // has not reached yet is not under anything, so none of it is hidden.
        // Moving on its declared face (T2825), only the part it covers at
        // both ends of the glide.
        const shown = self.deskStripTab(id, p) orelse continue;
        const t = shown.tab;
        const tuck = @max(0, p.strip_tuck - (pane_stack_slide.along(laid, axis) - pane_stack_slide.along(t, axis)));
        const tab: pane_stack_strip.Rect = .{ .left = t.left, .top = t.top, .right = t.right, .bottom = t.bottom };
        out[m] = .{
            .view = @ptrFromInt(id),
            .tab = tab,
            .axis = axis,
            .label = pane_stack_strip.visiblePart(tab, axis, leads, tuck),
            .leads = leads,
            .faced = shown.faced,
        };
        m += 1;
    }
    return m;
}

/// The pane colour a strip is resolved over: the terminal background.
pub fn stripBackground(self: *Window) color_math.Rgb {
    const cfg_bg = self.app.config.background;
    return .{ .r = cfg_bg.r, .g = cfg_bg.g, .b = cfg_bg.b };
}

/// The colour a strip's name is inked against (T2519): an opaque card's own
/// fill in the elevated style, the flat style's bar otherwise. A glass card's
/// strip varies with the desk under it, so its names keep the bar's colour as
/// their reference, as they did before (T2505).
pub fn stripFace(self: *Window, bg: color_math.Rgb, hovered: bool) color_math.Rgb {
    const card = self.paneStyle() == .elevated and !self.paneGlass();
    return pane_stack_strip.faceRgb(bg, hovered, card);
}

/// The strip label's face (Mac's 11 pt semibold), turned `escapement`
/// tenths of a degree. Caller deletes it; paint paths take the cached pair
/// through `stripLabelFont` instead.
pub fn stripFont(self: *Window, escapement: i32) ?*anyopaque {
    const face = std.unicode.utf8ToUtf16LeStringLiteral(type_ramp.face);
    const height: i32 = @intFromFloat(@round(pane_stack_strip.label_dip * self.scale));
    // Every face made is logged (T2996): pane-stack-strip.ps1 D10 holds a
    // window to one pair at one scale, however often its strips repaint.
    log.info("strip label face made hwnd=0x{x} escapement={d} height={d}", .{ @intFromPtr(self.hwnd), escapement, height });
    return w32.CreateFontW(
        -height, // cHeight (negative = character height)
        0, // cWidth
        escapement, // cEscapement
        escapement, // cOrientation
        pane_stack_strip.label_weight, // cWeight
        0, // bItalic
        0, // bUnderline
        0, // bStrikeOut
        w32.DEFAULT_CHARSET, // iCharSet
        0, // iOutPrecision
        0, // iClipPrecision
        0, // iQuality
        0, // iPitchAndFamily
        face,
    );
}

/// One strip's name, cut in the middle until it fits the strip's length.
pub fn paintStripLabel(
    self: *Window,
    hdc: w32.HDC,
    view: *PaneView,
    strip: pane_stack_strip.Rect,
    axis: pane_stack_layout.Direction,
    font: *anyopaque,
    ink: color_math.Rgb,
) void {
    // The name stops before the strip's close button (T4533).
    const tab = pane_stack_strip.labelSpan(strip, axis, self.scale);
    const room = pane_stack_strip.labelRoom(tab, axis, self.scale);
    if (room <= 0) return;
    var label_buf: [512]u8 = undefined;
    const label8 = self.paneStripLabel(view, &label_buf);
    self.strip_label_painted.record(@intFromPtr(view), label8);
    var wide: [256]u16 = undefined;
    const wlen = std.unicode.utf8ToUtf16Le(&wide, label8[0..@min(label8.len, wide.len)]) catch return;
    if (wlen == 0) return;
    const old_font = w32.SelectObject(hdc, font);
    defer _ = w32.SelectObject(hdc, old_font);
    const old_color = w32.SetTextColor(hdc, w32.RGB(ink.r, ink.g, ink.b));
    defer _ = w32.SetTextColor(hdc, old_color);
    // The longest middle cut that fits. An extent is measured along the
    // text's own baseline whatever the font's escapement.
    var cut_buf: [257]u16 = undefined;
    var keep: usize = wlen;
    var text: []const u16 = wide[0..wlen];
    var size: w32.SIZE = .{ .cx = 0, .cy = 0 };
    var tq0: i64 = 0;
    if (stackTraceOn()) _ = w32.QueryPerformanceCounter(&tq0);
    while (true) {
        text = pane_stack_strip.middleCut(wide[0..wlen], keep, &cut_buf);
        _ = w32.GetTextExtentPoint32W(hdc, text.ptr, @intCast(text.len), &size);
        label_cost.iters +%= 1;
        if (size.cx <= room or keep == 0) break;
        keep -= 1;
    }
    var tq1: i64 = 0;
    if (stackTraceOn()) _ = w32.QueryPerformanceCounter(&tq1);
    defer if (stackTraceOn()) {
        var tq2: i64 = 0;
        _ = w32.QueryPerformanceCounter(&tq2);
        label_cost.extent += tq1 - tq0;
        label_cost.out += tq2 - tq1;
    };
    if (size.cx > room) return;
    const o = pane_stack_strip.labelOrigin(tab, axis, size.cx, size.cy, self.scale);
    _ = w32.TextOutW(hdc, o.x, o.y, text.ptr, @intCast(text.len));
}

/// What `paintStripLabel` spent since the vacated paint's stack trace last
/// reset it (T2732): measuring the cut, and putting the text out. UI thread.
/// `misses` counts the names drawn into the cache (T2871) rather than laid
/// from it.
var label_cost: struct { iters: u32 = 0, extent: i64 = 0, out: i64 = 0, misses: u32 = 0 } = .{};

/// `GHOZTTY_STRIP_LABEL_GDI=1` puts the desk's strip names out with GDI text
/// every paint as before T2871, the A/B for the glide probe's `textout=`.
var strip_label_gdi: ?bool = null;
pub fn stripLabelGdi() bool {
    if (strip_label_gdi) |v| return v;
    const v = std.process.hasNonEmptyEnvVarConstant("GHOZTTY_STRIP_LABEL_GDI");
    strip_label_gdi = v;
    return v;
}

/// The desk's `PaneDesk.Names.lay` hook (T2871): the names alone, laid into
/// its picture from each name's coverage as drawn once, rather than put out
/// with GDI text on every paint - which stalled 2-6 ms about once in 170
/// glide paints. The same names `drawDeskStripNames` would draw, at the same
/// place, in the same ink; false (and GDI draws them) when the drawing DC or
/// its face cannot be had.
pub fn layDeskStripNames(
    ctx: *anyopaque,
    px: []u32,
    w: i32,
    h: i32,
    origin_x: i32,
    origin_y: i32,
    rects: []const busy_light.Rect,
) bool {
    const self: *Window = @ptrCast(@alignCast(ctx));
    if (stripLabelGdi()) return false;
    const dc = self.stripLabelDc() orelse return false;
    var clip: [MAX_DRAG_NODES]strip_label.Rect = undefined;
    const nc = @min(rects.len, clip.len);
    for (rects[0..nc], clip[0..nc]) |r, *c| c.* = .{ .left = r.left, .top = r.top, .right = r.right, .bottom = r.bottom };

    var strips: [MAX_DRAG_NODES]TuckedStrip = undefined;
    const n = self.tuckedStrips(&strips);
    const bg = self.stripBackground();
    const light = color_math.isLight(bg);
    const strip_rgb = self.stripFace(bg, false);
    const hover_rgb = self.stripFace(bg, true);
    for (strips[0..n]) |s| {
        // As `paintStripBandsAndNames`: a gliding card's face carries its
        // name (T2288), and so does a strip moving on a declared face (T2825).
        if (s.glide != null or s.faced) continue;
        const hovered = if (self.strip_hover) |hv| hv == s.view else false;
        const ink = pane_stack_strip.inkRgb(if (hovered) hover_rgb else strip_rgb, light, hovered);
        strip_close.lay(self, px, w, h, origin_x, origin_y, clip[0..nc], s, if (hovered) hover_rgb else strip_rgb);
        const placed = self.stripLabelPic(dc, s.view, s.label, s.axis) orelse continue;
        var tq0: i64 = 0;
        if (stackTraceOn()) _ = w32.QueryPerformanceCounter(&tq0);
        strip_label.blend(px, w, h, placed.pic.px, placed.pic.box.w, placed.pic.box.h, placed.x - origin_x, placed.y - origin_y, clip[0..nc], ink);
        if (stackTraceOn()) {
            var tq1: i64 = 0;
            _ = w32.QueryPerformanceCounter(&tq1);
            label_cost.out += tq1 - tq0;
        }
    }
    return true;
}

/// A strip's name as `paintStripLabel` would put it out, from the cache:
/// its picture and where the picture's top-left goes, in window pixels. The
/// cut is measured every paint (cheap, and the strip's room changes as it
/// glides); only a cut not drawn before is drawn now.
pub fn stripLabelPic(
    self: *Window,
    dc: w32.HDC,
    view: *PaneView,
    strip: pane_stack_strip.Rect,
    axis: pane_stack_layout.Direction,
) ?struct { pic: *strip_label.Pic, x: i32, y: i32 } {
    // As `paintStripLabel`: the name stops before the close button (T4533).
    const tab = pane_stack_strip.labelSpan(strip, axis, self.scale);
    const room = pane_stack_strip.labelRoom(tab, axis, self.scale);
    if (room <= 0) return null;
    var label_buf: [512]u8 = undefined;
    const label8 = self.paneStripLabel(view, &label_buf);
    self.strip_label_painted.record(@intFromPtr(view), label8);
    var wide: [256]u16 = undefined;
    const wlen = std.unicode.utf8ToUtf16Le(&wide, label8[0..@min(label8.len, wide.len)]) catch return null;
    if (wlen == 0) return null;
    const rotated = axis == .horizontal;
    const font = (if (rotated) self.strip_label_down else self.strip_label_across) orelse return null;
    const old_font = w32.SelectObject(dc, font);
    defer _ = w32.SelectObject(dc, old_font);
    var cut_buf: [257]u16 = undefined;
    var keep: usize = wlen;
    var text: []const u16 = wide[0..wlen];
    var size: w32.SIZE = .{ .cx = 0, .cy = 0 };
    var tq0: i64 = 0;
    if (stackTraceOn()) _ = w32.QueryPerformanceCounter(&tq0);
    while (true) {
        text = pane_stack_strip.middleCut(wide[0..wlen], keep, &cut_buf);
        _ = w32.GetTextExtentPoint32W(dc, text.ptr, @intCast(text.len), &size);
        label_cost.iters +%= 1;
        if (size.cx <= room or keep == 0) break;
        keep -= 1;
    }
    var tq1: i64 = 0;
    if (stackTraceOn()) {
        _ = w32.QueryPerformanceCounter(&tq1);
        label_cost.extent += tq1 - tq0;
    }
    if (size.cx > room or size.cx <= 0 or size.cy <= 0) return null;
    const height = self.strip_label_height;
    const pic = self.strip_labels.find(text, height, rotated) orelse miss: {
        label_cost.misses +%= 1;
        break :miss self.drawStripLabelPic(dc, text, height, rotated, size) orelse return null;
    };
    // A miss's drawing is the name's put-out cost, as `TextOutW` was.
    if (stackTraceOn()) {
        var tq2: i64 = 0;
        _ = w32.QueryPerformanceCounter(&tq2);
        label_cost.out += tq2 - tq1;
    }
    const o = pane_stack_strip.labelOrigin(tab, axis, size.cx, size.cy, self.scale);
    return .{ .pic = pic, .x = o.x - pic.box.origin_x, .y = o.y - pic.box.origin_y };
}

/// Draw a name not in the cache: white on black into a DIB, the way a
/// declared face's name is drawn (`declareStripFace`), kept as its coverage.
/// `dc` has the name's face selected.
pub fn drawStripLabelPic(
    self: *Window,
    dc: w32.HDC,
    text: []const u16,
    height: i32,
    rotated: bool,
    size: w32.SIZE,
) ?*strip_label.Pic {
    const alloc = self.app.core_app.alloc;
    const b = strip_label.box(rotated, size.cx, size.cy);
    const pic = self.strip_labels.claim(alloc, text, height, rotated, b) orelse return null;
    var bits: ?*anyopaque = null;
    const bmi = w32.BITMAPINFO{ .bmiHeader = .{
        .biWidth = b.w,
        .biHeight = -b.h, // top-down
        .biPlanes = 1,
        .biBitCount = 32,
        .biCompression = w32.BI_RGB,
    } };
    const bmp = w32.CreateDIBSection(dc, &bmi, w32.DIB_RGB_COLORS, &bits, null, 0) orelse {
        self.strip_labels.drop(alloc, pic);
        return null;
    };
    defer _ = w32.DeleteObject(bmp);
    const raw = bits orelse {
        self.strip_labels.drop(alloc, pic);
        return null;
    };
    const src: [*]u32 = @ptrCast(@alignCast(raw));
    const old_bmp = w32.SelectObject(dc, bmp);
    defer _ = w32.SelectObject(dc, old_bmp);
    @memset(src[0..pic.px.len], 0);
    _ = w32.TextOutW(dc, b.origin_x, b.origin_y, text.ptr, @intCast(text.len));
    _ = w32.GdiFlush();
    for (pic.px, src[0..pic.px.len]) |*d, s| d.* = s & 0xFFFFFF;
    return pic;
}

/// The cache's memory DC, with the strip face at this window's scale
/// selected-ready in both turns; null when either cannot be had.
pub fn stripLabelDc(self: *Window) ?w32.HDC {
    if (self.strip_label_dc == null) {
        const dc = w32.CreateCompatibleDC(null) orelse return null;
        _ = w32.SetBkMode(dc, w32.TRANSPARENT);
        _ = w32.SetTextColor(dc, w32.RGB(255, 255, 255));
        self.strip_label_dc = dc;
    }
    if (!self.refreshStripLabelFonts()) return null;
    return self.strip_label_dc;
}

/// Make the window's pair of strip faces current for its scale: made once,
/// and again only when the scale moves the face's pixel height. False when
/// GDI will not make either.
pub fn refreshStripLabelFonts(self: *Window) bool {
    const height: i32 = @intFromFloat(@round(pane_stack_strip.label_dip * self.scale));
    if (height != self.strip_label_height or self.strip_label_across == null or self.strip_label_down == null) {
        self.dropStripLabelFonts();
        self.strip_label_across = self.stripFont(0);
        self.strip_label_down = self.stripFont(2700);
        self.strip_label_height = height;
    }
    return self.strip_label_across != null and self.strip_label_down != null;
}

/// The strip face for a name reading down (`down`) or across, from the
/// window's cached pair (T2996). The window owns it: never delete it.
pub fn stripLabelFont(self: *Window, down: bool) ?*anyopaque {
    if (!self.refreshStripLabelFonts()) return null;
    return if (down) self.strip_label_down else self.strip_label_across;
}

pub fn dropStripLabelFonts(self: *Window) void {
    if (self.strip_label_across) |f| _ = w32.DeleteObject(f);
    if (self.strip_label_down) |f| _ = w32.DeleteObject(f);
    self.strip_label_across = null;
    self.strip_label_down = null;
}

/// What a pane's strip calls it: the banner's title when it has one, else the
/// pane's own (the pane sidebar's name for it, T2085).
pub fn paneStripLabel(_: *Window, view: *PaneView, buf: []u8) []const u8 {
    const kind_name: []const u8 = if (view.isViewer()) "Viewer" else "Terminal";
    const surface = view.surface();
    const pwd: ?[]const u8 = if (surface) |s| (if (s.pwd) |p| p else null) else null;
    const banner: ?[]const u8 = if (surface) |s| (if (s.banner_text) |b| b else null) else null;
    return pane_sidebar.paneLabel(if (view.title()) |t| t else null, pwd, kind_name, banner, view.userTitled(), buf);
}

/// A hidden pane of the tab on show was retitled (T2988): repaint its strip,
/// if it has one and the strip would now read differently - never the whole
/// window, which an agent's spinner in a folded pane did ten times a second.
/// A stashed pane has no strip, and neither has any pane of a hero or zoomed
/// tab (`tuckedStrips`).
pub fn invalidateTuckedStripName(self: *Window, pane: *PaneView) void {
    const wh = self.hwnd orelse return;
    if (pane_stash.isHidden(pane)) return;
    var label_buf: [512]u8 = undefined;
    const label = self.paneStripLabel(pane, &label_buf);
    if (self.strip_label_painted.shows(@intFromPtr(pane), label)) return;
    var strips: [MAX_DRAG_NODES]TuckedStrip = undefined;
    const n = self.tuckedStrips(&strips);
    for (strips[0..n]) |s| {
        if (s.view != pane) continue;
        var r: w32.RECT = .{ .left = s.tab.left, .top = s.tab.top, .right = s.tab.right, .bottom = s.tab.bottom };
        _ = w32.InvalidateRect(wh, &r, 0);
        return;
    }
}

/// The tucked pane whose strip is under window point (x, y), if any.
pub fn stackStripAt(self: *Window, x: i32, y: i32) ?*PaneView {
    var grid = self.stackGrid() orelse return null;
    defer grid.deinit();
    const id = grid.stripAt(x, y) orelse return null;
    // Only a pane still in this tab's tree: the id is the view's address.
    var it = self.tab_trees[self.active_tab].iterator();
    while (it.next()) |entry| {
        if (pane_stack_grid.viewId(entry.view) == id) return entry.view;
    }
    return null;
}

/// A click on a tucked pane's strip (T2109; Mac `PaneStackTabView.activate`):
/// focus the pane. A stack's run follows focus (`PaneStackState`), so the
/// re-layout brings it on show, with the cards around it tucked in its place.
pub fn bringForward(self: *Window, view: *PaneView) void {
    if (self.tab_count == 0) return;
    const tab = self.active_tab;
    self.setStripHover(null);
    self.tab_active_pane[tab] = view;
    self.refreshTabTitle(tab);
    self.layoutSplits();
    if (self.hwnd) |h| _ = w32.InvalidateRect(h, null, 0);
    if (view.hwnd()) |h| App.deferSetFocus(h); // T48: defer out of WndProc
}

/// A tucked pane's strip as the window's UI Automation provider describes it
/// (T2122): the pane by address (compared, never dereferenced by the
/// provider), the strip in screen pixels, and its place in the paint order.
pub const UiaStrip = struct {
    view_addr: usize,
    rect: strip_uia.Rect,
    paint: usize,
    /// Its close button (T4537), in screen pixels; null where none is laid.
    close: ?strip_uia.Rect = null,
};

/// The strips a screen reader can reach now, in reading order: every tucked
/// pane's band - not a card still gliding into or out of one, which is a card
/// until the glide ends.
pub fn uiaStrips(self: *Window, out: []UiaStrip) usize {
    const hwnd = self.hwnd orelse return 0;
    var strips: [MAX_DRAG_NODES]TuckedStrip = undefined;
    const n = self.tuckedStrips(&strips);
    var m: usize = 0;
    for (strips[0..n], 0..) |s, i| {
        if (m >= out.len) break;
        if (s.glide != null) continue;
        var tl: w32.POINT = .{ .x = s.tab.left, .y = s.tab.top };
        var br: w32.POINT = .{ .x = s.tab.right, .y = s.tab.bottom };
        _ = w32.ClientToScreen(hwnd, &tl);
        _ = w32.ClientToScreen(hwnd, &br);
        out[m] = .{
            .view_addr = @intFromPtr(s.view),
            .rect = .{ .left = tl.x, .top = tl.y, .right = br.x, .bottom = br.y },
            .paint = i,
            .close = strip_close.screenRect(hwnd, s, self.scale),
        };
        m += 1;
    }
    std.sort.insertion(UiaStrip, out[0..m], {}, struct {
        fn lt(_: void, a: UiaStrip, b: UiaStrip) bool {
            return strip_uia.readsBefore(a.rect, b.rect);
        }
    }.lt);
    return m;
}

/// The pane at `view_addr` if it is a tucked strip on show now.
pub fn uiaStripView(self: *Window, view_addr: usize) ?*PaneView {
    var buf: [MAX_DRAG_NODES]UiaStrip = undefined;
    for (buf[0..self.uiaStrips(&buf)]) |s| {
        if (s.view_addr == view_addr) return @ptrFromInt(view_addr);
    }
    return null;
}

/// The name strip `view_addr` shows (`paneStripLabel`), or null when it is
/// not a strip on show any more.
pub fn uiaStripLabel(self: *Window, view_addr: usize, buf: []u8) ?[]const u8 {
    const view = self.uiaStripView(view_addr) orelse return null;
    return self.paneStripLabel(view, buf);
}

/// A screen reader invoked strip `view_addr`: post it back to the message
/// loop (`WM_APP_STRIP_INVOKE`). False when the window cannot take it.
pub fn uiaInvokeStrip(self: *Window, view_addr: usize) bool {
    const hwnd = self.hwnd orelse return false;
    return w32.PostMessageW(hwnd, WM_APP_STRIP_INVOKE, 0, @bitCast(view_addr)) != 0;
}

/// `WM_APP_STRIP_INVOKE`: bring the pane forward as a click on its strip
/// does, if it is still a strip - the layout may have moved on since the ask.
pub fn invokeStripFromUia(self: *Window, view_addr: usize) void {
    const view = self.uiaStripView(view_addr) orelse {
        log.info("strip invoke from UI Automation ignored: no longer a tucked strip", .{});
        return;
    };
    log.info("strip invoked from UI Automation: bringing the pane forward", .{});
    self.bringForward(view);
}

/// A focus path just made a pane its tab's focused pane (T2110): goto_split,
/// a sidebar row, a `ghoztty://focus` link, IPC `--focus`. On Mac every one
/// of them goes through `PaneStackState.noteFocus` before the relayout, so a
/// pane tucked behind a stack's run comes on show. The layout notes the focus
/// (`stackGridOf`); this runs it when the pane is tucked - hidden in the tab
/// on show - and is a no-op otherwise, so a focus move between panes already
/// on show costs nothing.
pub fn showFocusedPane(self: *Window, tab: usize) void {
    if (tab >= self.tab_count) return;
    // A pane tab behind another (T4303, Mac): any focus of it - the CLI, a
    // sidebar row, a link, directional focus - puts it on show in its place.
    // A switch is a focus change, never a tree edit: nothing else moves.
    if (self.showPaneTab(self.tab_active_pane[tab])) {
        if (tab != self.active_tab) return;
        log.info("pane tab brought on show by focus", .{});
        self.layoutSplits();
        self.syncPaneSidebar();
        if (self.hwnd) |top| _ = w32.InvalidateRect(top, null, 0);
        return;
    }
    if (tab != self.active_tab) return;
    if (self.tab_hero_active[tab] or self.tab_trees[tab].zoomed != null) return;
    const view = self.tab_active_pane[tab];
    if (pane_stash.isStashed(view)) return;
    const h = view.hwnd() orelse return;
    const top = self.hwnd orelse return;
    if (w32.IsWindowVisible(top) == 0 or w32.IsWindowVisible(h) != 0) return;
    log.info("stacked pane brought on show by focus", .{});
    self.layoutSplits();
    _ = w32.InvalidateRect(top, null, 0);
}

/// Put `pane` on show in its pane-tab group if it is a tab behind another
/// (T4303). Marks only - the caller lays out. True when it changed anything.
pub fn showPaneTab(self: *Window, pane: *PaneView) bool {
    if (!pane_tabs.isInactive(pane)) return false;
    const tab = self.findTabIndex(pane) orelse return false;
    pane_tabs.activate(self.tab_trees[tab], pane);
    self.app.markLayoutDirty();
    return true;
}

/// Light the hovered strip's label (Mac's hover ink), repainting the strips
/// when it changes.
pub fn setStripHover(self: *Window, view: ?*PaneView) void {
    if (self.strip_hover == view) return;
    self.strip_hover = view;
    if (self.hwnd) |h| _ = w32.InvalidateRect(h, null, 0);
}

const testing = std.testing;

test "T3481: the gutter-clear and strip-label switches answer from their cached state" {
    const clear_saved = gutter_clear_laid_only_state;
    const gdi_saved = strip_label_gdi;
    defer {
        gutter_clear_laid_only_state = clear_saved;
        strip_label_gdi = gdi_saved;
    }
    gutter_clear_laid_only_state = false;
    strip_label_gdi = true;
    try testing.expect(!gutterClearLaidOnly());
    try testing.expect(stripLabelGdi());
    gutter_clear_laid_only_state = true;
    strip_label_gdi = false;
    try testing.expect(gutterClearLaidOnly());
    try testing.expect(!stripLabelGdi());
}