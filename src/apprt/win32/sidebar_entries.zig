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
const pane_roster = @import("pane_roster.zig");

const Group = PaneSidebar.Group;
const TabRef = PaneSidebar.TabRef;
const glyph = PaneSidebar.glyph;
const glyph_photo = PaneSidebar.glyph_photo;
const isWorking = PaneSidebar.isWorking;
const log = PaneSidebar.log;
const name_cap = PaneSidebar.name_cap;
const symbol = PaneSidebar.symbol;

/// Whether window group `key` is folded now (`shared_mod.folded`).
pub fn groupFolded(self: *const PaneSidebar, key: u64, searching: bool) bool {
    return shared_mod.folded(self.all_windows, &self.unfolded, &self.folded_this, key, searching);
}

/// Whether `v`'s row is drawn selected: this window's focused pane - or, in
/// the all-windows list, another window's row just clicked here (T2336).
pub fn rowSelected(self: *const PaneSidebar, own: bool, v: *const PaneView, active: *const PaneView) bool {
    if (self.all_windows) if (self.clicked) |c| return v == c;
    return own and v == active;
}

pub fn countTerms(q: []const u8) usize {
    var n: usize = 0;
    var it = outline.terms(q);
    while (it.next()) |_| n += 1;
    return n;
}

/// Whether the search filters the roster now (`pane_sidebar_search.filters`).
pub fn filterActive(self: *const PaneSidebar) bool {
    return search_field.filters(!self.search.isEmpty(), self.all_windows, self.mode == .expanded);
}

/// Whether `query` matches pane `v` of the window called `window_name`: every
/// term in the window's name or in what the pane's row says about it - its
/// title, its banner line, and its directory or location both as shown and
/// in full (Mac `PaneSidebarText.searchFields`), so `~\git` and
/// `C:\Users\me\git` each find it.
pub fn paneMatches(query: []const u8, window_name: []const u8, v: *PaneView, home: ?[]const u8) bool {
    const kind_name: []const u8 = if (v.isViewer()) "Viewer" else "Terminal";
    const pwd: ?[]const u8 = if (v.surface()) |s| (if (s.pwd) |p| p else null) else null;
    var title_buf: [512]u8 = undefined;
    const label8 = pane_sidebar.paneLabel(if (v.title()) |t| t else null, pwd, kind_name, bannerOf(v), v.userTitled(), &title_buf);
    // The pane's own title still finds it when a banner title hides it (T2085).
    const own8: ?[]const u8 = if (v.title()) |t| t else null;
    var line_buf: [512]u8 = undefined;
    const banner = pane_sidebar.bannerLine(bannerOf(v), &line_buf);
    const location: ?[]const u8 = if (v.viewer()) |vp| (if (vp.location) |l| l else null) else null;
    var pwd_buf: [512]u8 = undefined;
    var loc_buf: [512]u8 = undefined;
    const pwd_short: ?[]const u8 = if (pwd) |p| pane_sidebar.abbreviatePath(p, home, &pwd_buf) else null;
    const loc_short: ?[]const u8 = if (location) |l| pane_sidebar.abbreviatePath(l, home, &loc_buf) else null;
    return outline.matches(query, &.{ window_name, label8, own8, banner, pwd, pwd_short, location, loc_short });
}

/// A terminal pane's banner text; a viewer has none.
pub fn bannerOf(v: *PaneView) ?[]const u8 {
    return switch (v.kind) {
        .terminal => |s| if (s.banner_text) |b| b else null,
        .viewer => null,
    };
}

pub fn isOwn(self: *const PaneSidebar, r: TabRef) bool {
    return r.window == self.window and r.tab == self.window.active_tab;
}

/// A window's name as a person would say it (Mac `windowTitle(of:)`): a title
/// the user set - the window's, else the tab's - and otherwise what its
/// focused pane is called. Never the raw title with its activity suffix.
pub fn groupName(w: *Window, t: usize, buf: *[name_cap]u8) []const u8 {
    if (w.title_override) |o| {
        if (o.len > 0) return o;
    }
    if (w.tab_title_pinned[t]) {
        const n = std.unicode.utf16LeToUtf8(buf, w.tab_titles[t][0..w.tab_title_lens[t]]) catch 0;
        if (n > 0) return buf[0..n];
    }
    const pane = w.tab_active_pane[t];
    const pwd: ?[]const u8 = if (pane.surface()) |s| (if (s.pwd) |p| p else null) else null;
    return pane_sidebar.displayTitle(if (pane.title()) |x| x else null, pwd, "Window");
}

/// This window's own list names it as the all-windows list does (T2339, Mac
/// a13bf6f43): `<name>` for a `<project>: <name>` window.
pub fn ownLabel(name: []const u8) []const u8 {
    return if (outline.splitWindowTitle(name)) |sp| sp.worktree else name;
}

/// Whether window group `w`/`t` is listed under project `project` - the
/// windows the all-windows list gathers (`refreshAll`), grouped by the same
/// split of the same name.
pub fn inProject(w: *Window, t: usize, project: []const u8) bool {
    if (w.closing or w.is_quick_terminal) return false;
    var nb: [name_cap]u8 = undefined;
    const sp = outline.splitWindowTitle(groupName(w, t, &nb)) orelse return false;
    return std.mem.eql(u8, sp.project, project);
}

/// How many windows project `project` holds: its header's count, in this
/// window's own list as in all windows (T2350).
pub fn projectWindowCount(app: *App, project: []const u8) usize {
    var n: usize = 0;
    for (app.windows.items) |w| for (0..w.tab_count) |t| {
        if (inProject(w, t, project)) n += 1;
    };
    return n;
}

pub fn tabKey(w: *const Window, t: usize) u64 {
    return std.hash.Wyhash.hash(0x746162, &w.tab_uuid[t]);
}

pub fn projectKey(name: []const u8) u64 {
    return std.hash.Wyhash.hash(0x70726f6a, name);
}

/// The Ungrouped header's fold, in the project fold set (T2524): a lone
/// window's `project_key`, which no project's hash is taken to be. Shared by
/// every window's list and never persisted, as the project folds are (Mac
/// `isUngroupedFolded`); a group drag folds the projects it names, so it
/// leaves this one as it is.
pub const ungrouped_key: u64 = 0;

/// Whether `hd` is the Ungrouped header (T2524): a project head over a
/// window with no project.
pub fn isUngroupedHead(self: *const PaneSidebar, hd: pane_sidebar.Head) bool {
    return hd.kind == .project and hd.index < self.groups.items.len and self.groups.items[hd.index].project.len == 0;
}

pub fn appendGroup(self: *PaneSidebar, g_in: Group, label8: []const u8, project8: ?[]const u8) void {
    var g = g_in;
    g.label = std.unicode.utf8ToUtf16LeAlloc(self.alloc, label8) catch return;
    var up: [name_cap]u8 = undefined;
    const p8 = project8 orelse "";
    const pn = @min(p8.len, up.len);
    for (p8[0..pn], 0..) |c, i| up[i] = std.ascii.toUpper(c);
    g.project = std.unicode.utf8ToUtf16LeAlloc(self.alloc, up[0..pn]) catch {
        self.alloc.free(g.label);
        return;
    };
    self.groups.append(self.alloc, g) catch {
        self.alloc.free(g.label);
        self.alloc.free(g.project);
    };
}

pub fn clearEntries(self: *PaneSidebar) void {
    for (self.entries.items) |e| {
        self.alloc.free(e.title);
        self.alloc.free(e.subtitle);
    }
    self.entries.clearRetainingCapacity();
}

pub fn clearGroups(self: *PaneSidebar) void {
    for (self.groups.items) |g| {
        self.alloc.free(g.label);
        self.alloc.free(g.project);
    }
    self.groups.clearRetainingCapacity();
}

pub fn clearAll(self: *PaneSidebar) void {
    self.clearEntries();
    self.clearGroups();
    self.lines.clearRetainingCapacity();
}

pub fn appendEntries(self: *PaneSidebar, views: []const *PaneView, window: *Window, tab: usize, group: u16, own: bool, active: *PaneView) void {
    var home_buf: [512]u8 = undefined;
    const home = std.process.getEnvVarOwned(self.alloc, "USERPROFILE") catch null;
    defer if (home) |hm| self.alloc.free(hm);
    const now_ms = std.time.milliTimestamp();
    for (views) |v| {
        const kind_name: []const u8 = if (v.isViewer()) "Viewer" else "Terminal";
        const pwd: ?[]const u8 = if (v.surface()) |s| (if (s.pwd) |p| p else null) else null;
        // The banner's title names the row (and so the tile's tip) when it
        // has one (T2085).
        var title_buf: [512]u8 = undefined;
        const title8 = pane_sidebar.paneLabel(if (v.title()) |t| t else null, pwd, kind_name, bannerOf(v), v.userTitled(), &title_buf);

        var line_buf: [512]u8 = undefined;
        const subtitle8: ?[]const u8 = blk: {
            switch (v.kind) {
                .terminal => |s| {
                    if (pane_sidebar.bannerSubtitle(if (s.banner_text) |b| b else null, &line_buf)) |l| break :blk l;
                    if (pwd) |p| {
                        // A shell titled by its own directory (cmd and pwsh
                        // do that) would show the same place twice.
                        if (pane_sidebar.samePath(p, title8)) break :blk null;
                        break :blk pane_sidebar.abbreviatePath(p, home, &home_buf);
                    }
                    break :blk null;
                },
                .viewer => |vp| break :blk if (vp.location) |l| l else null,
            }
        };
        const sub8 = pane_sidebar.distinct(subtitle8, title8) orelse "";

        const title = std.unicode.utf8ToUtf16LeAlloc(self.alloc, title8) catch continue;
        const subtitle = std.unicode.utf8ToUtf16LeAlloc(self.alloc, sub8) catch {
            self.alloc.free(title);
            continue;
        };
        self.entries.append(self.alloc, .{
            .pane = v,
            .window = window,
            .tab = tab,
            .group = group,
            .own = own,
            .section = if (v.stash_seq != 0) .stashed else .grid,
            .title = title,
            .subtitle = subtitle,
            .icon = iconFor(v),
            .hue = @intCast(@min(pane_hue.treeIndex(window.tab_trees[tab], v), std.math.maxInt(u16))),
            .busy = isWorking(v, now_ms),
            .bell = if (v.surface()) |s| s.bell else false,
            .viewer = v.isViewer(),
            // Only THIS window has a selection (Mac 55352e377): another
            // window's focus is not focus here - unless its row was just
            // clicked here (T2336).
            .selected = self.rowSelected(own, v, active),
        }) catch {
            self.alloc.free(title);
            self.alloc.free(subtitle);
        };
    }
}

/// Every OTHER sidebar showing all windows re-reads its roster: something in
/// `except` (or a window that just closed, with `except` null) changed what
/// they list. Cheap - each hashes and returns when nothing it shows moved.
///
/// `refreshScopesLive` (T2347) is the coalesced title/activity flavour:
/// only the window in use re-reads; see `pane_roster`.
pub fn refreshScopes(windows: []const *Window, except: ?*Window) void {
    refreshScopesWith(windows, except, .every);
}

/// Titles and activity changed somewhere (T1935's coalesced refresh): the
/// window in use re-reads now, every other window when it is next activated
/// (T2347, Mac `PaneRoster` / `PaneSidebarState.isLive`).
pub fn refreshScopesLive(windows: []const *Window) void {
    refreshScopesWith(windows, null, .live);
}

pub fn refreshScopesWith(windows: []const *Window, except: ?*Window, policy: pane_roster.Policy) void {
    for (windows) |w| {
        if (w == except or w.closing) continue;
        const sb = w.sidebar orelse continue;
        if (!sb.all_windows) continue;
        switch (pane_roster.scopeAction(policy, w.activated, sb.roster_stale)) {
            .refresh => sb.refresh(),
            .defer_first => {
                sb.roster_stale = true;
                log.info("pane sidebar roster deferred window={d}", .{if (w.hwnd) |h| @intFromPtr(h) else 0});
            },
            .already_stale => {},
        }
    }
}

test {
    _ = pane_roster;
}

/// A row's icon: one of Mac's drawn symbols, or an icon-font glyph where Mac
/// uses an SF Symbol (an image pane).
pub const Icon = union(enum) {
    symbol: sidebar_symbol.Symbol,
    glyph: u16,
};

/// The pane header's kind glyph (T4273, Mac: the sidebar's icon set). A drawn
/// symbol always: an image pane, whose row icon is a font glyph, wears the
/// document symbol there.
pub fn headerSymbol(v: *const PaneView) sidebar_symbol.Symbol {
    return switch (iconFor(v)) {
        .symbol => |s| s,
        .glyph => .document,
    };
}

/// Mac `PaneSidebarIcon.symbol(for:)`, case for case.
pub fn iconFor(v: *const PaneView) Icon {
    const vp = v.viewer() orelse return .{ .symbol = .terminal };
    return switch (vp.mode) {
        .markdown, .code, .html => .{ .symbol = .document },
        .diff => .{ .symbol = .diff },
        .image => .{ .glyph = glyph_photo },
        .web => .{ .symbol = .globe },
    };
}

// -------------------------------------------------------------------------
// Layout
// -------------------------------------------------------------------------

/// The layout as it is on screen: laid out, then scrolled to the offset
/// (T1878) - which is clamped here, so a list that shrank never leaves the
/// offset pointing past its end. Everything that paints, hits, drops or tips
/// goes through this one funnel, so they cannot disagree about where a
/// scrolled row is.
pub fn currentLayout(self: *PaneSidebar) pane_sidebar.Layout {
    var l = self.rawLayout();
    scroll_mod.apply(&l, self.scroll, self.scale);
    self.scroll = l.scroll;
    return l;
}

/// The layout before the scroll pass: every row where it would sit in a
/// column as tall as its content.
pub fn rawLayout(self: *PaneSidebar) pane_sidebar.Layout {
    var r: w32.RECT = undefined;
    if (w32.GetClientRect(self.hwnd, &r) == 0) return .{};
    // Mid-glide the column is drawn narrower or wider than its mode lays out
    // (T2291): the layout - what is painted, hit and scrolled - is the one it
    // is going to.
    if (self.column) |c| r.right = r.left + c.to_w;
    var items: [pane_sidebar.max_items]pane_sidebar.Item = undefined;
    const n = @min(self.entries.items.len, items.len);
    for (self.entries.items[0..n], 0..) |e, i| {
        items[i] = .{ .section = e.section, .two_line = e.subtitle.len > 0, .group = e.group, .own = e.own, .renamable = rename_rules.offersPencil(.pane, e.viewer) };
    }
    self.ensureFonts();
    const lines: ?[]const pane_sidebar.Line = if (self.all_windows) self.lines.items else null;
    const insets = self.window.paneSidebarInsets();
    var l = pane_sidebar.layoutIn(self.mode, r.right - r.left, r.bottom - r.top, items[0..n], lines, self.metrics, self.scale, insets);
    // One window holds everything: no other window to show (T4554).
    if (@import("window_mode.zig").isSingle()) @import("pane_sidebar_scope.zig").dropScope(&l);
    // This window's header over its panes, or the rail's + in its slot
    // (T2324) - before the tray, which follows the rows it moves.
    if (lines == null and self.groups.items.len > 0) {
        // Under its group's header when it is in one (T2350).
        const g = self.groups.items[0];
        const group: ?bool = if (g.project.len > 0) self.folded_projects.contains(g.project_key) else null;
        pane_sidebar.addThisWindowHeads(&l, self.groupFolded(g.key, false), group, self.metrics, self.scale);
    }
    // The empty tray is always there (T2276, Mac 543489bca): a drop target
    // says so before a drag starts, not only once one is under way.
    pane_sidebar.addEmptyTray(&l, self.metrics, self.scale);
    // All windows: the well only while a pane is dragged (T2313, Mac
    // b7de64ce8) - at rest the list is every window's panes and nothing else.
    if (self.drag_active) pane_sidebar.addDragWell(&l, self.metrics, self.scale);
    l.search_text = !self.search.isEmpty();
    return l;
}

// -------------------------------------------------------------------------
// Scrolling (T1878)
// -------------------------------------------------------------------------

/// The selected pane's entry: this window's focused pane.
pub fn selectedIndex(self: *const PaneSidebar) ?usize {
    for (self.entries.items, 0..) |e, i| {
        if (e.selected) return i;
    }
    return null;
}

/// Bring the selected row into view, once per NEW selection: focus moving
/// to a pane whose row is past the fold scrolls to it (Mac's list follows
/// the selection), while a roster refresh for anything else leaves the
/// user's own scrolling alone.
pub fn revealSelected(self: *PaneSidebar) void {
    const i = self.selectedIndex() orelse return;
    const pane = self.entries.items[i].pane;
    if (self.revealed == pane) return;
    self.revealed = pane;
    self.revealItem(i);
}

/// Scroll the least that shows item `i` (a no-op when it shows). The log
/// keeps its `surface=rail` field: the hover-open card was the other
/// surface until T2289, and the scripts read the line as it was.
pub fn revealItem(self: *PaneSidebar, i: usize) void {
    const raw = self.rawLayout();
    if (i >= raw.count or !raw.shown(i)) return;
    const before = self.scroll;
    self.scroll = scroll_mod.revealOffset(&raw, raw.items[i], before, self.scale);
    if (self.scroll != before) log.info("pane sidebar reveal surface=rail item={d} scroll={d}", .{ i, self.scroll });
}

/// Scroll to `want` (clamped), and follow everything that hangs off a row's
/// position: the paint, the tips, the hover under a pointer that did not
/// move, and the geometry line the acceptance script reads.
pub fn scrollTo(self: *PaneSidebar, want: i32) void {
    const before = self.scroll;
    self.scroll = want;
    const l = self.currentLayout();
    if (l.scroll == before) return;
    // The all-windows list scrolls as one (T2336): the last list scrolled
    // is where every other takes up when it is next activated.
    if (self.all_windows) PaneSidebar.shared.recordScroll(shared_mod.Surface.of(self.mode == .expanded), l.scroll);
    _ = w32.InvalidateRect(self.hwnd, null, 0);
    self.scroll_paint_pending = true;
    self.syncTips();
    log.info("pane sidebar scroll surface=rail offset={d}/{d}", .{ l.scroll, l.max_scroll });
    self.logOutline();
    var pt: w32.POINT = undefined;
    if (self.thumb_drag == null and w32.GetCursorPos_(&pt) != 0 and w32.ScreenToClient(self.hwnd, &pt) != 0) {
        var cr: w32.RECT = undefined;
        if (w32.GetClientRect(self.hwnd, &cr) != 0 and pt.x >= 0 and pt.y >= 0 and pt.x < cr.right and pt.y < cr.bottom) {
            self.setHover(self.hitAt(pt.x, pt.y));
        }
    }
}

pub const SPI_GETWHEELSCROLLLINES: u32 = 0x0068;
pub const WHEEL_PAGESCROLL: u32 = 0xFFFF_FFFF;

/// A wheel notch: the system's lines per notch, a line being one pane row
/// and its gap, on the rail or the panel; "one screen" scrolls by the
/// viewport.
pub fn onWheel(self: *PaneSidebar, delta: i32) void {
    const l = self.currentLayout();
    if (l.max_scroll <= 0) return;
    var lines: u32 = 3;
    _ = w32.SystemParametersInfoW(SPI_GETWHEELSCROLLLINES, 0, @ptrCast(&lines), 0);
    // A line is one pane row - a full row and a tile are one height (T2279).
    var line_h = pane_sidebar.pillHeight(self.metrics, self.scale) + pane_sidebar.rowGap(self.scale);
    if (lines == WHEEL_PAGESCROLL) {
        lines = 1;
        line_h = l.viewport.height();
    }
    self.scrollTo(self.scroll + self.wheel.step(delta, lines, line_h));
}

/// Where in the thumb a press at (`x`, `y`) took it, or null off it. The
/// target is wider than the thin thumb - out to the viewport's edge - and
/// wins over the resize band on its own height only.
pub fn thumbAt(self: *PaneSidebar, x: i32, y: i32) ?i32 {
    const l = self.currentLayout();
    const t = scroll_mod.thumb(&l, self.scale) orelse return null;
    const slop = pane_sidebar.px(4, self.scale);
    if (x < t.left - slop or x >= l.viewport.right or y < t.top or y >= t.bottom) return null;
    return y - t.top;
}
