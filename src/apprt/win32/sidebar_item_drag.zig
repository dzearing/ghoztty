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
const pane_roster = @import("pane_roster.zig");

const FoldFrom = PaneSidebar.FoldFrom;
const Group = PaneSidebar.Group;
const ItemDrag = PaneSidebar.ItemDrag;
const Theme = PaneSidebar.Theme;
const groupName = PaneSidebar.groupName;
const join_fade_ms = PaneSidebar.join_fade_ms;
const log = PaneSidebar.log;
const name_cap = PaneSidebar.name_cap;
const ownLabel = PaneSidebar.ownLabel;
const pinWindowName = PaneSidebar.pinWindowName;
const projectKey = PaneSidebar.projectKey;
const refreshScopes = PaneSidebar.refreshScopes;
const tray_fade_ms = PaneSidebar.tray_fade_ms;

// -------------------------------------------------------------------------
// Reordering windows and groups (T2337; Mac `PaneSidebarItemDrag`)
// -------------------------------------------------------------------------

/// Whether a line of group `g` belongs to the item keyed `key`: a project's
/// header, windows and panes all do; a window's own header and panes do.
/// `head` is the line's kind, null for a pane row.
pub fn belongs(g: *const Group, key: []const u8, head: ?pane_sidebar.HeadKind) bool {
    if (window_order.isProject(key)) return std.mem.eql(u8, g.pkey.slice(), key);
    if (head) |k| if (k != .window) return false;
    return std.mem.eql(u8, g.wkey.slice(), key);
}

/// Which of the drag's siblings a line of group `g` belongs to. In a window
/// drag (T2338) every row is its own: a project's header is its row, and a
/// window's header and panes are the window's.
pub fn itemSibling(d: *const ItemDrag, g: *const Group, head: ?pane_sidebar.HeadKind) ?usize {
    if (d.cross) {
        const header = head != null and head.? == .project;
        const key = if (header) g.pkey.slice() else g.wkey.slice();
        for (d.siblings[0..d.count], 0..) |*k, j| {
            if (d.row_header.isSet(j) == header and std.mem.eql(u8, k.slice(), key)) return j;
        }
        return null;
    }
    for (d.siblings[0..d.count], 0..) |*k, j| {
        if (belongs(g, k.slice(), head)) return j;
    }
    return null;
}

/// The item keyed `key` as laid out in `l`: its header and every row under
/// it. Null when nothing of it is laid out (its window just closed).
pub fn itemRect(self: *const PaneSidebar, l: *const pane_sidebar.Layout, key: []const u8) ?pane_sidebar.Rect {
    var r: ?pane_sidebar.Rect = null;
    for (l.heads[0..l.head_count]) |hd| {
        if (hd.index >= self.groups.items.len) continue;
        if (!belongs(&self.groups.items[hd.index], key, hd.kind)) continue;
        r = unionRect(r, hd.rect);
    }
    const count = @min(l.count, self.entries.items.len);
    for (0..count) |i| {
        if (!l.shown(i)) continue;
        const gi = self.entries.items[i].group;
        if (gi >= self.groups.items.len) continue;
        if (!belongs(&self.groups.items[gi], key, null)) continue;
        r = unionRect(r, l.items[i]);
    }
    return r;
}

/// Project `key`'s header as laid out in `l`, alone.
pub fn headRect(self: *const PaneSidebar, l: *const pane_sidebar.Layout, key: []const u8) ?pane_sidebar.Rect {
    for (l.heads[0..l.head_count]) |hd| {
        if (hd.kind != .project or hd.index >= self.groups.items.len) continue;
        if (std.mem.eql(u8, self.groups.items[hd.index].pkey.slice(), key)) return hd.rect;
    }
    return null;
}

pub fn unionRect(a: ?pane_sidebar.Rect, b: pane_sidebar.Rect) pane_sidebar.Rect {
    const x = a orelse return b;
    return .{ .left = @min(x.left, b.left), .top = @min(x.top, b.top), .right = @max(x.right, b.right), .bottom = @max(x.bottom, b.bottom) };
}

/// The siblings' extents in `l`, by index. False when the dragged item has
/// none; a sibling that has none (closed mid-drag) stands in as an empty
/// span where the one before it ended, so it is passed with that one.
pub fn siblingSpans(self: *const PaneSidebar, l: *const pane_sidebar.Layout, d: *const ItemDrag, out: []window_order.Span) bool {
    var prev_bottom: ?i32 = null;
    for (d.siblings[0..d.count], 0..) |*k, j| {
        // A window drag's group row is its header alone (T2338).
        const rect = if (d.cross and d.row_header.isSet(j)) self.headRect(l, k.slice()) else self.itemRect(l, k.slice());
        if (rect) |r| {
            out[j] = .{ .top = r.top, .bottom = r.bottom };
            prev_bottom = r.bottom;
        } else {
            if (j == d.source) return false;
            const y = prev_bottom orelse 0;
            out[j] = .{ .top = y, .bottom = y };
        }
    }
    return true;
}

/// A press on a window row or a project header that has travelled past the
/// drag threshold picks that item up (Mac `PaneSidebarItemDragView`), in the
/// expanded all-windows list. While a search filters it, it moves among the
/// items shown, and those the search hides keep their places
/// (`window_order.moving`). The chevron, + and x are not drag sources (they
/// are other hits). True when it did.
pub fn maybeStartItemDrag(self: *PaneSidebar, hwnd: w32.HWND, x: i32, y: i32) bool {
    if (self.item_drag != null or w32.GetCapture() != hwnd) return false;
    const k = switch (self.pressed) {
        .head => |k| k,
        else => return false,
    };
    if (!drop_highlight.exceedsThreshold(x - self.press_x, y - self.press_y, drop_highlight.thresholdPx(self.scale))) return false;
    if (!self.all_windows or self.mode != .expanded) return false;
    // Timed, and what it redrew elsewhere counted (T2423, Mac 6bd2962eb):
    // the lift redraws this window's list alone, every other window's when
    // it is next activated (`catchUp`).
    const t0 = transition.nowUs();
    const all0 = PaneSidebar.refreshes_all;
    const own0 = self.refreshes;
    const l = self.currentLayout();
    if (!l.outline or k >= l.head_count) return false;
    const hd = l.heads[k];
    if (hd.index >= self.groups.items.len) return false;
    // The Ungrouped header stays on top: a click folds it, nothing drags it
    // (T2524).
    if (self.isUngroupedHead(hd)) return false;
    const g = self.groups.items[hd.index];
    var d: ItemDrag = .{
        .key = if (hd.kind == .project) g.pkey else g.wkey,
        .kind = hd.kind,
        .pointer = y,
        .grab = self.press_y - hd.rect.top,
        .grabbed_top = hd.rect.top,
        .top = hd.rect.top,
    };
    if (hd.kind == .window) {
        // A window drag reads the whole list as rows (T2338, Mac
        // `listRows`): each group's header, its windows, the lone windows -
        // what the list shows, a search included.
        d.cross = true;
        for (l.heads[0..l.head_count]) |o| {
            if (o.index >= self.groups.items.len or d.count == d.siblings.len) continue;
            // Not a group a window can be let go into (T2524).
            if (self.isUngroupedHead(o)) continue;
            const og = &self.groups.items[o.index];
            d.siblings[d.count] = if (o.kind == .project) og.pkey else og.wkey;
            d.row_pkey[d.count] = og.pkey;
            d.row_header.setValue(d.count, o.kind == .project);
            d.count += 1;
        }
    } else for (self.groups.items, 0..) |*o, gi| {
        // A group's siblings, in the list's order: the top level - each
        // group once, by its first window, and every lone window.
        if (d.count == d.siblings.len) break;
        if (o.pkey.len == 0) {
            d.siblings[d.count] = o.wkey;
        } else if (gi == 0 or !std.mem.eql(u8, self.groups.items[gi - 1].pkey.slice(), o.pkey.slice())) {
            d.siblings[d.count] = o.pkey;
        } else continue;
        d.count += 1;
    }
    d.source = for (d.siblings[0..d.count], 0..) |*sk, j| {
        if (std.mem.eql(u8, sk.slice(), d.key.slice())) break j;
    } else return false;
    d.target = d.source;

    self.pressed = .none;
    self.hover = .none;
    self.syncHoverTint();
    self.stopReorderClock();
    self.item_drag = d;
    self.join_logged = false;
    // The list as it stands, the item lifted out of it (it is painted live,
    // under the pointer), so the folds below fold rather than snap (T2349,
    // Mac `foldAnimation`).
    const before = self.foldFrom();
    const snap = self.foldSnapshot(false);
    const held = &self.item_drag.?;
    // Every group folds to its header for a group drag, every window to its
    // row for a window drag, so each is one line high and easy to place.
    if (hd.kind == .project) {
        var projects: [pane_sidebar.max_heads]u64 = undefined;
        var np: usize = 0;
        for (held.siblings[0..held.count]) |*sk| {
            if (!window_order.isProject(sk.slice())) continue;
            projects[np] = projectKey(sk.slice()[window_order.project_prefix.len..]);
            np += 1;
        }
        held.folds_before = PaneSidebar.shared.foldProjects(self.alloc, projects[0..np]);
    } else held.unfolded_before = PaneSidebar.shared.foldWindows(self.alloc);
    self.published();
    log.info("pane sidebar item drag start kind={s} key={s} {s}={d} source={d}", .{ @tagName(hd.kind), held.key.slice(), if (held.cross) "rows" else "siblings", held.count, held.source });
    self.refresh();
    self.startFolds(snap, &before, false);
    self.itemRelayout();
    self.logLift(t0, all0, own0);
    return true;
}

/// The drag start's cost (T2423): how long the lift took, and how many other
/// windows' sidebars it redrew (none) or left behind to catch up.
pub fn logLift(self: *const PaneSidebar, t0: u64, all0: u64, own0: u64) void {
    const own = self.refreshes -% own0;
    var windows: usize = 0;
    var behind: usize = 0;
    for (self.window.app.windows.items) |w| {
        if (w.closing) continue;
        const sb = w.sidebar orelse continue;
        if (sb == self) continue;
        windows += 1;
        if (shared_mod.needsCatchUp(sb.seen_gen, &PaneSidebar.shared)) behind += 1;
    }
    log.info("pane sidebar item drag lifted us={d} redrawn={d} others_redrawn={d} others={d} others_behind={d}", .{
        transition.nowUs() -| t0, own, (PaneSidebar.refreshes_all -% all0) -% own, windows, behind,
    });
}

/// The pointer or the layout moved: the item follows the pointer, kept in
/// its list, the index follows the item, and the others slide to make room.
pub fn itemRelayout(self: *PaneSidebar) void {
    const d = if (self.item_drag) |*x| x else return;
    if (d.settle != null) return;
    const l = self.currentLayout();
    var frames: [pane_sidebar.max_heads]window_order.Span = undefined;
    if (!self.siblingSpans(&l, d, &frames)) return self.endItemDrag(false);
    const f = frames[0..d.count];
    if (d.cross) return self.crossRelayout(d, f);
    const top = window_order.clamp(d.pointer - d.grab, d.source, f, d.grabbed_top);
    // A group stops below the lone windows, which lead the list (T2421).
    var is_group: [pane_sidebar.max_heads]bool = undefined;
    for (d.siblings[0..d.count], 0..) |*sk, j| is_group[j] = window_order.isProject(sk.slice());
    const to = window_order.banded(window_order.target(top, d.source, f), d.source, is_group[0..d.count]);
    const pitch: f64 = @floatFromInt(window_order.pitch(d.source, f));
    const now = w32.GetTickCount64();
    const animate = App.clientAreaAnimationsEnabled();
    for (0..d.count) |j| {
        if (j == d.source) continue;
        const rows = pane_sidebar_order.shift(j, d.source, to);
        d.shifts[j].retarget(@as(f64, @floatFromInt(rows)) * pitch, now, animate);
    }
    if (to != d.target) log.info("pane sidebar item drag target={d}", .{to});
    d.target = to;
    if (top != d.top) log.debug("pane sidebar item held top={d}", .{top});
    d.top = top;
    _ = w32.InvalidateRect(self.hwnd, null, 0);
    self.armReorderClock();
}

/// A window drag's relayout (T2338, Mac `relayoutRows`): it follows the
/// pointer anywhere in the list, every row slides on its own, and the slot
/// and destination follow it - the header of a group it would join, not its
/// own, outlined.
pub fn crossRelayout(self: *PaneSidebar, d: *ItemDrag, f: []const window_order.Span) void {
    // Grabbed below its row's middle, it is held by that middle: folded to
    // its row, it would otherwise hang above the pointer.
    const grab = @min(d.grab, @divTrunc(f[d.source].height(), 2));
    const top = window_order.clamp(d.pointer - grab, d.source, f, d.grabbed_top);
    d.pitch = window_order.pitch(d.source, f);
    var rows: [pane_sidebar.max_heads]cross_drop.Row = undefined;
    for (f, 0..) |span, j| rows[j] = .{ .project = d.rowProject(j), .header = d.row_header.isSet(j), .span = span };
    const r = cross_drop.resolve(rows[0..d.count], d.source, d.pitch, top);
    const now = w32.GetTickCount64();
    const animate = App.clientAreaAnimationsEnabled();
    const pitch: f64 = @floatFromInt(d.pitch);
    for (0..d.count) |j| {
        if (j == d.source) continue;
        const n = pane_sidebar_order.shift(j, d.source, r.slot);
        d.shifts[j].retarget(@as(f64, @floatFromInt(n)) * pitch, now, animate);
    }
    if (r.slot != d.target) log.info("pane sidebar item drag target={d}", .{r.slot});
    d.target = r.slot;
    if (top != d.top) log.debug("pane sidebar item held top={d}", .{top});
    d.top = top;
    // The project's row: its header, else (a search hides it) any row of it.
    const dest: ItemDrag.CrossDest = switch (r.dest) {
        .top_level => |i| .{ .top_level = i },
        .group => |g| .{ .group = .{ .row = projectRow(d, g.project) orelse d.source, .index = g.index } },
    };
    if (d.dest == null or !std.meta.eql(d.dest.?, dest)) {
        switch (r.dest) {
            .group => |g| log.info("pane sidebar item drag dest=group:{s}@{d}", .{ g.project, g.index }),
            .top_level => |i| log.info("pane sidebar item drag dest=top@{d}", .{i}),
        }
    }
    d.dest = dest;
    // Joining a group it is not in already: that group's header says so.
    const joining: ?usize = switch (dest) {
        .group => |g| if (sameName(d.destProject(dest), d.ownProject())) null else g.row,
        .top_level => null,
    };
    const was: ?usize = if (d.join_in) |j| j.row else null;
    if (!std.meta.eql(joining, was)) {
        if (d.join_in) |j| d.join_out = .{ .row = j.row, .start_ms = now };
        d.join_in = if (joining) |row| .{ .row = row, .start_ms = now } else null;
        if (!animate) {
            if (d.join_in) |*j| j.start_ms = now -| join_fade_ms;
            d.join_out = null;
        }
        log.info("pane sidebar item drag join={s}", .{if (joining) |row| d.rowProject(row) orelse "?" else "none"});
    }
    _ = w32.InvalidateRect(self.hwnd, null, 0);
    self.armReorderClock();
}

/// The first row of the drag naming group `project`: its header row first.
pub fn projectRow(d: *const ItemDrag, project: []const u8) ?usize {
    var any: ?usize = null;
    for (0..d.count) |j| {
        const p = d.rowProject(j) orelse continue;
        if (!std.mem.eql(u8, p, project)) continue;
        if (d.row_header.isSet(j)) return j;
        if (any == null) any = j;
    }
    return any;
}

pub fn sameName(a: ?[]const u8, b: ?[]const u8) bool {
    const x = a orelse return b == null;
    const y = b orelse return false;
    return std.mem.eql(u8, x, y);
}

/// The join glow's strength on project header row `row` at `now`: 0 when
/// it is not outlined.
pub fn joinAlpha(d: *const ItemDrag, row: usize, now: u64) f64 {
    if (d.settle != null) return 0;
    if (d.join_in) |j| if (j.row == row) return transition.progress(now -| j.start_ms, join_fade_ms);
    if (d.join_out) |j| if (j.row == row) {
        const p = transition.progress(now -| j.start_ms, join_fade_ms);
        return if (p >= 1) 0 else 1 - p;
    };
    return 0;
}

/// Light or dim the empty tray (T2358). A change restarts the fade - from
/// where the last one had got to, so a pointer flicking across the tray's
/// edge never jumps - and is logged for the acceptance script.
/// Ring the rail tile a release would join, or none (T2449).
pub fn setJoinTile(self: *PaneSidebar, key: ?u64) void {
    if (std.meta.eql(self.join_tile, key)) return;
    self.join_tile = key;
    log.info("pane sidebar join tile={s}", .{if (key != null) "on" else "off"});
    _ = w32.InvalidateRect(self.hwnd, null, 0);
}

pub fn setTrayHot(self: *PaneSidebar, hot: bool, animate: bool) void {
    if (self.tray_hot == hot) return;
    const now = w32.GetTickCount64();
    // Re-enter the curve at the strength already showing.
    const shown = self.trayHotAmount(now);
    self.tray_hot = hot;
    self.tray_hot_ms = if (!animate) now -| tray_fade_ms else blk: {
        const from = if (hot) shown else 1 - shown;
        break :blk now -| @as(u64, @intFromFloat(@round(from * @as(f64, @floatFromInt(tray_fade_ms)))));
    };
    log.info("pane sidebar tray hot={d}", .{@intFromBool(hot)});
    _ = w32.InvalidateRect(self.hwnd, null, 0);
    self.armReorderClock();
}

/// How lit the empty tray is at `now`, 0..1.
pub fn trayHotAmount(self: *const PaneSidebar, now: u64) f64 {
    const p = transition.progress(now -| self.tray_hot_ms, tray_fade_ms);
    return if (self.tray_hot) p else 1 - p;
}

/// Let go - or, `commit` false, cancelled (Escape, the capture taken): the
/// order changes in every window's list, and the item glides from where it
/// was drawn to its place. Moved, nothing else slides: the new order is laid
/// out where the others were drawn. Unmoved, they ease back with it.
pub fn endItemDrag(self: *PaneSidebar, commit: bool) void {
    const d = if (self.item_drag) |*x| x else return;
    if (d.settle != null) return;
    const regroups = d.cross and commit and d.dest != null and !sameName(d.destProject(d.dest.?), d.ownProject());
    const moved = commit and (d.target != d.source or regroups);
    log.info("pane sidebar item drag end commit={} from={d} to={d}", .{ commit, d.source, if (moved) d.target else d.source });
    const now = w32.GetTickCount64();
    const animate = App.clientAreaAnimationsEnabled();
    for (d.shifts[0..d.count]) |*tw| {
        if (moved) tw.* = .{} else tw.retarget(0, now, animate);
    }
    d.settle = .{ .from = d.top, .start_ms = now };
    if (moved) {
        if (d.cross) self.placeWindow(d) else self.placeItem(d);
    }
    if (!animate) return self.finishItemDrag();
    _ = w32.InvalidateRect(self.hwnd, null, 0);
    self.armReorderClock();
}

/// Put the dragged item at its target among its siblings in the PaneSidebar.shared
/// order, store it, and lay the list out again (Mac
/// `placeInAllWindowsList`). The list only: nothing moves on screen.
pub fn placeItem(self: *PaneSidebar, d: *const ItemDrag) void {
    var without: [pane_sidebar.max_heads][]const u8 = undefined;
    var nw: usize = 0;
    for (d.siblings[0..d.count], 0..) |*k, j| {
        if (j == d.source) continue;
        without[nw] = k.slice();
        nw += 1;
    }
    // Every key the list has - every window's, whatever a search shows:
    // anything else in the order is a closed window, pruned now.
    var key_bufs: [pane_sidebar.max_heads * 2]window_order.Key = undefined;
    var existing: [pane_sidebar.max_heads * 2][]const u8 = undefined;
    const ne = self.allOrderKeys(&key_bufs, &existing);
    var cur_buf: [window_order.max_keys][]const u8 = undefined;
    const cur = PaneSidebar.shared.windowOrder(&cur_buf);
    var out: [window_order.max_keys][]const u8 = undefined;
    const n = window_order.moving(d.key.slice(), d.target, without[0..nw], cur, existing[0..ne], &out);
    if (PaneSidebar.shared.setWindowOrder(self.alloc, out[0..n])) {
        var saved: [window_order.max_keys][]const u8 = undefined;
        window_order.save(self.alloc, PaneSidebar.shared.windowOrder(&saved));
        log.info("pane sidebar window order saved keys={d}", .{n});
    }
    self.published();
    self.refresh();
}

/// A window let go (T2338, Mac `endWindow`): moved among its own group's
/// windows (or the top level) it only reorders; into another group, or out
/// of its own, it is renamed to say so - `<project>: <name>`, or its name
/// alone, pinned as Change Window Title pins it - and lands where it was let
/// go, in every window's list.
pub fn placeWindow(self: *PaneSidebar, d: *const ItemDrag) void {
    const dest = d.dest orelse return;
    const app = self.window.app;
    const project = d.destProject(dest);
    // Its new siblings, in the list's order, without it: the group's
    // windows, or the top level - each group once, and every lone window.
    var among: [pane_sidebar.max_heads][]const u8 = undefined;
    var na: usize = 0;
    const gkey: window_order.Key = if (project) |p| window_order.projectKey(p) else .{};
    for (self.groups.items, 0..) |*o, gi| {
        if (na == among.len) break;
        const dragged = std.mem.eql(u8, o.wkey.slice(), d.key.slice());
        if (project != null) {
            if (dragged or !std.mem.eql(u8, o.pkey.slice(), gkey.slice())) continue;
            among[na] = o.wkey.slice();
        } else if (o.pkey.len == 0) {
            if (dragged) continue;
            among[na] = o.wkey.slice();
        } else if (gi == 0 or !std.mem.eql(u8, self.groups.items[gi - 1].pkey.slice(), o.pkey.slice())) {
            among[na] = o.pkey.slice();
        } else continue;
        na += 1;
    }
    const index = switch (dest) {
        .group => |g| g.index,
        .top_level => |i| i,
    };
    if (!sameName(project, d.ownProject())) {
        // Its own name - a grouped window's part after `<project>: ` - under
        // its new group's, or alone.
        for (self.groups.items) |*o| {
            if (!std.mem.eql(u8, o.wkey.slice(), d.key.slice())) continue;
            if (!app.hasWindow(o.window) or o.tab >= o.window.tab_count) break;
            var nb: [name_cap]u8 = undefined;
            const name = groupName(o.window, o.tab, &nb);
            var tb: [name_cap + 64]u8 = undefined;
            // Copied before the pin replaces the title it was read from.
            const title = rename_rules.groupTitle(&tb, project orelse "", ownLabel(name));
            log.info("pane sidebar window regrouped from={s} to={s} title={s}", .{ d.ownProject() orelse "", project orelse "", title });
            pinWindowName(o.window, o.tab, title);
            break;
        }
    }
    var key_bufs: [pane_sidebar.max_heads * 2]window_order.Key = undefined;
    var existing: [pane_sidebar.max_heads * 2][]const u8 = undefined;
    const ne = self.allOrderKeys(&key_bufs, &existing);
    var cur_buf: [window_order.max_keys][]const u8 = undefined;
    const cur = PaneSidebar.shared.windowOrder(&cur_buf);
    var out: [window_order.max_keys][]const u8 = undefined;
    const n = window_order.moving(d.key.slice(), index, among[0..na], cur, existing[0..ne], &out);
    if (PaneSidebar.shared.setWindowOrder(self.alloc, out[0..n])) {
        var saved: [window_order.max_keys][]const u8 = undefined;
        window_order.save(self.alloc, PaneSidebar.shared.windowOrder(&saved));
        log.info("pane sidebar window order saved keys={d}", .{n});
    }
    self.published();
    // Any window rename redraws every sidebar (Mac `PaneRoster.changed`).
    refreshScopes(app.windows.items, null);
    self.refresh();
}

/// Every key of the all-windows list, unfiltered (Mac
/// `PaneSidebarWindowGrouping.keys`): each window's, and each project's
/// once. Keys go into `bufs`; returns how many were written to `out`.
pub fn allOrderKeys(self: *const PaneSidebar, bufs: []window_order.Key, out: [][]const u8) usize {
    var n: usize = 0;
    for (self.window.app.windows.items) |w| {
        if (w.closing or w.is_quick_terminal) continue;
        for (0..w.tab_count) |t| {
            if (n + 2 > out.len) return n;
            bufs[n] = window_order.windowKey(&w.tab_uuid[t]);
            out[n] = bufs[n].slice();
            n += 1;
            var name_buf: [name_cap]u8 = undefined;
            const split = outline.splitWindowTitle(groupName(w, t, &name_buf)) orelse continue;
            const pk = window_order.projectKey(split.project);
            const seen = for (out[0..n]) |k| {
                if (std.mem.eql(u8, k, pk.slice())) break true;
            } else false;
            if (seen) continue;
            bufs[n] = pk;
            out[n] = bufs[n].slice();
            n += 1;
        }
    }
    return n;
}

/// The glide is over (or the window is going): the drag ends, the folds it
/// took come back as they were, and every row re-syncs from the pointer.
pub fn finishItemDrag(self: *PaneSidebar) void {
    var d = self.item_drag orelse return;
    self.item_drag = null;
    // The folds come back as a fold too (T2349): pictured folded, first.
    const refolds = d.folds_before != null or d.unfolded_before != null;
    const before: FoldFrom = if (refolds) self.foldFrom() else .{};
    const snap = if (refolds) self.foldSnapshot(true) else null;
    if (d.folds_before) |*b| PaneSidebar.shared.restoreFolds(self.alloc, .projects, b);
    if (d.unfolded_before) |*b| PaneSidebar.shared.restoreFolds(self.alloc, .windows, b);
    self.published();
    log.info("pane sidebar item drag settled", .{});
    self.refresh();
    if (refolds) self.startFolds(snap, &before, true);
    var pt: w32.POINT = undefined;
    const over = self.pointerOn() and w32.GetCursorPos_(&pt) != 0 and w32.ScreenToClient(self.hwnd, &pt) != 0;
    self.setHover(if (over) self.hitAt(pt.x, pt.y) else .none);
    _ = w32.InvalidateRect(self.hwnd, null, 0);
}

/// Escape (routed by the app's run loop, which sees the key whichever pane
/// has the keyboard): cancel a held item. True when there was one.
pub fn cancelItemDrag(self: *PaneSidebar) bool {
    const d = self.item_drag orelse return false;
    if (d.settle != null) return false;
    self.endItemDrag(false);
    _ = w32.ReleaseCapture();
    return true;
}

/// Slide `l`'s lines where the drag has them at `now`, and mark the dragged
/// item's lines for `paintHeldItem` to draw instead. The sticky header and
/// the hairlines stand down while an item is held: neither follows a slide.
pub fn applyItemMotion(self: *PaneSidebar, l: *pane_sidebar.Layout, now: u64) void {
    const d = if (self.item_drag) |*x| x else return;
    l.sticky = null;
    l.rule_count = 0;
    for (l.heads[0..l.head_count], 0..) |*hd, k| {
        if (hd.index >= self.groups.items.len) continue;
        const j = itemSibling(d, &self.groups.items[hd.index], hd.kind) orelse continue;
        if (j == d.source) {
            self.lifted_heads.set(k);
            continue;
        }
        const dy: i32 = @intFromFloat(@round(d.shifts[j].at(now)));
        hd.rect.top += dy;
        hd.rect.bottom += dy;
        hd.chevron.top += dy;
        hd.chevron.bottom += dy;
    }
    const count = @min(l.count, self.entries.items.len);
    for (0..count) |i| {
        if (!l.shown(i)) continue;
        const gi = self.entries.items[i].group;
        if (gi >= self.groups.items.len) continue;
        const j = itemSibling(d, &self.groups.items[gi], null) orelse continue;
        if (j == d.source) {
            self.lifted_items.set(i);
            continue;
        }
        const dy: i32 = @intFromFloat(@round(d.shifts[j].at(now)));
        l.items[i].top += dy;
        l.items[i].bottom += dy;
    }
}

/// The held item over everything else (Mac `PaneSidebarItemShift`'s lift):
/// its header and rows moved to where the pointer has it, lifted on clear
/// glass with a shadow - or, let go, gliding to its laid-out place while the lift
/// fades. The dragged header keeps its hover controls.
pub fn paintHeldItem(self: *PaneSidebar, hdc: w32.HDC, laid: *const pane_sidebar.Layout, t: Theme) void {
    const d = if (self.item_drag) |*x| x else return;
    const r = self.itemRect(laid, d.key.slice()) orelse return;
    const top = if (d.settle) |st| reorder.settleTop(st.from, r.top, self.paint_ms -| st.start_ms) else d.top;
    const dy = top - r.top;
    const lift: f64 = if (d.settle) |st| 1 - transition.progress(self.paint_ms -| st.start_ms, reorder.settle_ms) else 1;
    const saved = w32.SaveDC(hdc);
    defer _ = w32.RestoreDC(hdc, saved);
    const vp = laid.viewport;
    if (vp.height() > 0) _ = w32.IntersectClipRect(hdc, vp.left, vp.top, vp.right, vp.bottom);
    if (lift > 0) {
        const g = reorder.liftInset(r.width(), r.height());
        self.paintLiftBacking(hdc, .{ .left = r.left - g.x, .top = top - g.y, .right = r.right + g.x, .bottom = top + r.height() + g.y }, lift, t);
    }
    const hover_was = self.hover;
    defer self.hover = hover_was;
    for (laid.heads[0..laid.head_count], 0..) |hd, k| {
        if (hd.index >= self.groups.items.len) continue;
        if (!belongs(&self.groups.items[hd.index], d.key.slice(), hd.kind)) continue;
        var moved = hd;
        moved.rect.top += dy;
        moved.rect.bottom += dy;
        moved.chevron.top += dy;
        moved.chevron.bottom += dy;
        self.hover = .{ .head = k };
        self.paintHead(hdc, moved, k, self.groups.items[hd.index], t);
    }
    self.hover = hover_was;
    const count = @min(laid.count, self.entries.items.len);
    for (0..count) |i| {
        if (!laid.shown(i)) continue;
        const gi = self.entries.items[i].group;
        if (gi >= self.groups.items.len or !belongs(&self.groups.items[gi], d.key.slice(), null)) continue;
        var at = laid.items[i];
        at.top += dy;
        at.bottom += dy;
        self.paintRow(hdc, laid, i, at, false, self.isEmphasized(), t);
    }
}
