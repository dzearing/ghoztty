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
const sidebar_column = @import("sidebar_column.zig");
const sidebar_paint_rows = @import("sidebar_paint_rows.zig");
const sidebar_paint_heads = @import("sidebar_paint_heads.zig");
const sidebar_paint_tiles = @import("sidebar_paint_tiles.zig");
const sidebar_hover_tips = @import("sidebar_hover_tips.zig");
const sidebar_search_rename = @import("sidebar_search_rename.zig");
const pane_roster = @import("pane_roster.zig");

const Entry = PaneSidebar.Entry;
const Group = PaneSidebar.Group;
const ShownOrder = PaneSidebar.ShownOrder;
const TabRef = PaneSidebar.TabRef;
const arrangeAll = PaneSidebar.arrangeAll;
const fitUtf8 = PaneSidebar.fitUtf8;
const gatherAll = PaneSidebar.gatherAll;
const groupName = PaneSidebar.groupName;
const inProject = PaneSidebar.inProject;
const log = PaneSidebar.log;
const moveWindowToGroup = PaneSidebar.moveWindowToGroup;
const name_cap = PaneSidebar.name_cap;
const refreshScopes = PaneSidebar.refreshScopes;
const tabKey = PaneSidebar.tabKey;
const windowTitle = PaneSidebar.windowTitle;

/// The window an entry's pane lives in, if it is still open: this sidebar's
/// own, or - for another window's row - that one, asked about first.
pub fn rowWindow(self: *PaneSidebar, e: Entry) ?*Window {
    if (e.own) return self.window;
    if (!self.window.app.hasWindow(e.window)) return null;
    return e.window;
}

/// A row's or tile's right-click menu (T1845, Mac `PaneSidebarRow
/// .contextMenu`). The menu's modal loop pumps messages, so the roster can be
/// rebuilt while it is up: the pane and its window are captured first and
/// asked about again before the chosen command runs.
pub fn openRowMenu(self: *PaneSidebar, hwnd: w32.HWND, i: usize, x: i32, y: i32) void {
    if (i >= self.entries.items.len) return;
    const e = self.entries.items[i];
    const w = self.rowWindow(e) orelse return;
    var items: [row_menu.max_items]row_menu.Item = undefined;
    const list = row_menu.build(.{
        .section = e.section,
        .own = e.own,
        .can_stash = w.paneSidebarCanStash(e.pane),
        .can_pop_out = w.paneSidebarCanPopOut(e.pane),
    }, &items);

    const popup = w32.CreatePopupMenu() orelse return;
    defer _ = w32.DestroyMenu(popup);
    for (list) |item| switch (item) {
        .separator => _ = w32.AppendMenuW(popup, w32.MF_SEPARATOR, 0, null),
        .cmd => |c| {
            var wbuf: [64]u16 = undefined;
            const n = std.unicode.utf8ToUtf16Le(wbuf[0 .. wbuf.len - 1], c.title) catch continue;
            wbuf[n] = 0;
            var flags: u32 = w32.MF_STRING;
            if (!c.enabled) flags |= w32.MF_GRAYED;
            _ = w32.AppendMenuW(popup, flags, @intFromEnum(c.id), @ptrCast(&wbuf));
        },
    };

    var pt = w32.POINT{ .x = x, .y = y };
    _ = w32.ClientToScreen(hwnd, &pt);
    log.info("pane sidebar row menu open section={s} own={}", .{ @tagName(e.section), e.own });
    const cmd = w32.TrackPopupMenuEx(
        popup,
        w32.TPM_LEFTALIGN | w32.TPM_TOPALIGN | w32.TPM_RETURNCMD | w32.TPM_RIGHTBUTTON,
        pt.x,
        pt.y,
        hwnd,
        null,
    );

    const id = std.meta.intToEnum(row_menu.Id, @as(usize, @intCast(cmd))) catch return; // 0 = dismissed
    // Still open, and the pane still in it?
    if (!self.window.app.hasWindow(w) or w.findTabIndex(e.pane) == null) return;
    log.info("pane sidebar row menu choice={s}", .{@tagName(id)});
    switch (id) {
        .restore => if (e.own) w.paneSidebarActivate(e.pane) else self.focusForeign(e),
        .exchange => w.paneSidebarExchange(e.pane),
        .stash => w.paneSidebarToggleStash(e.pane),
        .show => self.focusForeign(e),
        .pop_out => w.paneSidebarPopOut(e.pane),
        // The x's close (T2298): no confirmation, no focus taken. May free
        // the pane, and close its window: nothing after.
        .close => w.paneSidebarCloseNow(e.pane),
    }
}

/// A window row's right-click menu (T2527, Mac `PaneSidebarView.windowMenu`),
/// in either list: Create Group..., Move to Group with every other group the
/// all-windows list shows, and - grouped - Remove from Group. A project
/// header has none, as on Mac. The window is asked about again by its key
/// after the menu's modal loop, which can rebuild the roster under it.
pub fn openWindowMenu(self: *PaneSidebar, hwnd: w32.HWND, k: usize, x: i32, y: i32) void {
    const l = self.currentLayout();
    if (k >= l.head_count) return;
    const hd = l.heads[k];
    if (hd.kind != .window or hd.index >= self.groups.items.len) return;
    const g = self.groups.items[hd.index];
    const app = self.window.app;
    var tb: [name_cap]u8 = undefined;
    const title = windowTitle(app, g.key, &tb) orelse return;

    // Every window's group, as the all-windows list shows them.
    var refs: [pane_sidebar.max_heads]TabRef = undefined;
    var names_buf: [pane_sidebar.max_heads][name_cap]u8 = undefined;
    var names: [pane_sidebar.max_heads][]const u8 = undefined;
    var wkey_bufs: [pane_sidebar.max_heads]window_order.Key = undefined;
    var wkeys: [pane_sidebar.max_heads][]const u8 = undefined;
    const nref = gatherAll(app, &refs, &names_buf, &names, &wkey_bufs, &wkeys);
    var placed: [pane_sidebar.max_heads]outline.Placed = undefined;
    const np = arrangeAll(names[0..nref], wkeys[0..nref], &placed);
    var listed: [pane_sidebar.max_heads]?[]const u8 = undefined;
    for (placed[0..np], 0..) |p, i| listed[i] = p.project;
    var groups_buf: [row_menu.max_groups][]const u8 = undefined;
    const groups = row_menu.movingTo(title, listed[0..np], &groups_buf);

    const popup = w32.CreatePopupMenu() orelse return;
    defer _ = w32.DestroyMenu(popup);
    appendMenuText(popup, w32.MF_STRING, row_menu.create_group_id, row_menu.create_group_title);
    if (groups.len > 0) if (w32.CreatePopupMenu()) |sub| {
        for (groups, 0..) |p, i| {
            var mb: [name_cap * 2]u8 = undefined;
            appendMenuText(sub, w32.MF_STRING, row_menu.move_base + i, row_menu.menuText(&mb, p));
        }
        // Destroyed with `popup`, as every MF_POPUP child is.
        appendMenuText(popup, w32.MF_POPUP, @intFromPtr(sub), row_menu.move_to_group_title);
    };
    const remove = row_menu.offersRemove(title);
    if (remove) appendMenuText(popup, w32.MF_STRING, row_menu.remove_from_group_id, row_menu.remove_from_group_title);

    var pt = w32.POINT{ .x = x, .y = y };
    _ = w32.ClientToScreen(hwnd, &pt);
    log.info("pane sidebar window menu open title={s} groups={d} remove={}", .{ title, groups.len, remove });
    const cmd = w32.TrackPopupMenuEx(
        popup,
        w32.TPM_LEFTALIGN | w32.TPM_TOPALIGN | w32.TPM_RETURNCMD | w32.TPM_RIGHTBUTTON,
        pt.x,
        pt.y,
        hwnd,
        null,
    );
    const choice = row_menu.windowCmd(@intCast(cmd), groups.len) orelse return;
    // Still listed? The menu's loop may have closed it.
    var cb: [name_cap]u8 = undefined;
    if (windowTitle(app, g.key, &cb) == null) return;
    log.info("pane sidebar window menu choice={s}", .{@tagName(choice)});
    switch (choice) {
        .create_group => self.beginRename(.{ .group_for = g.key }, ""),
        .move_to_group, .remove_from_group => {
            // The group's name is copied: the move rebuilds the rosters.
            var pb: [name_cap]u8 = undefined;
            const project: ?[]const u8 = switch (choice) {
                .move_to_group => |i| blk: {
                    const n = fitUtf8(groups[i], pb.len);
                    @memcpy(pb[0..n], groups[i][0..n]);
                    break :blk pb[0..n];
                },
                else => null,
            };
            var shown: ShownOrder = .{};
            shown.take(app);
            moveWindowToGroup(app, g.key, project, &shown);
            refreshScopes(app.windows.items, null);
        },
    }
}

/// Append a UTF-8 item to `menu`; a `MF_POPUP` item's `id` is its submenu.
pub fn appendMenuText(menu: w32.HMENU, flags: u32, id: usize, text: []const u8) void {
    var wbuf: [name_cap * 2 + 1]u16 = undefined;
    const n = std.unicode.utf8ToUtf16Le(wbuf[0 .. wbuf.len - 1], text) catch return;
    wbuf[n] = 0;
    _ = w32.AppendMenuW(menu, flags, id, @ptrCast(&wbuf));
}

/// A header click: a project header folds its windows; a window header's
/// chevron - or THIS window's header anywhere - folds its panes; another
/// window's header raises that window (Mac `PaneSidebarWindowHeader`).
pub fn activateHead(self: *PaneSidebar, k: usize, fold: bool) void {
    const l = self.currentLayout();
    if (k >= l.head_count) return;
    const hd = l.heads[k];
    if (hd.index >= self.groups.items.len) return;
    const g = self.groups.items[hd.index];
    if (hd.kind == .project or fold or g.own) self.startTransition(self.snapshot(.{ .fold = .{
        .head = k,
        .y0 = hd.rect.bottom,
        .bottom = scroll_mod.contentBottom(&l, l.viewport.top),
        .scroll = l.scroll,
    } }));
    if (hd.kind == .project) return self.toggleFold(.project, g.project_key);
    if (fold or g.own) return self.toggleFold(.window, g.key);
    // Drawn accent here at once (T2446, Mac `clickedWindow`), while its
    // window comes forward.
    self.clicked_window = g.key;
    self.signature = 0;
    self.raiseGroup(g);
    self.refresh();
}

/// A header's x (T2298, Mac 345be6b02): a window's closes that window - the
/// tab, when its window has others - and a project's every window it shows
/// (while searching, only the matching ones it counts). Nothing is asked and
/// no window is raised; the sessions end, undoable as one close.
///
/// The targets are captured before anything closes: each close rebuilds this
/// roster, and one of them may be this sidebar's own window. The closes
/// themselves run on the next loop turn (`App.closeTabsQuietly`), so a window
/// can close itself from its own sidebar.
pub fn closeHead(self: *PaneSidebar, k: usize) void {
    const l = self.currentLayout();
    if (k >= l.head_count) return;
    const hd = l.heads[k];
    if (hd.index >= self.groups.items.len) return;
    const head = self.groups.items[hd.index];
    var targets: [pane_sidebar.max_heads]App.QuietClose = undefined;
    var n: usize = 0;
    // This window's own list holds one group; its project's header closes
    // every window the header counts (T2350).
    var pb: [name_cap]u8 = undefined;
    if (!self.all_windows and hd.kind == .project) if (self.headProject(hd, &pb)) |project| {
        // Copied: the name may be read from the first window's own title.
        var copy: [name_cap]u8 = undefined;
        const p = copy[0..@min(project.len, name_cap)];
        @memcpy(p, project[0..p.len]);
        for (self.window.app.windows.items) |w| for (0..w.tab_count) |t| {
            if (n == targets.len or !inProject(w, t, p)) continue;
            targets[n] = .{ .window = w, .tab = w.tab_uuid[t] };
            n += 1;
        };
        log.info("pane sidebar close {s} windows={d}", .{ @tagName(hd.kind), n });
        return self.window.app.closeTabsQuietly(targets[0..n]);
    };
    for (self.groups.items) |g| {
        const mine = if (hd.kind == .project) g.project_key == head.project_key else g.key == head.key;
        if (!mine or n == targets.len) continue;
        if (g.tab >= g.window.tab_count) continue;
        targets[n] = .{ .window = g.window, .tab = g.window.tab_uuid[g.tab] };
        n += 1;
    }
    log.info("pane sidebar close {s} windows={d}", .{ @tagName(hd.kind), n });
    self.window.app.closeTabsQuietly(targets[0..n]);
}

/// A header's + (T2323, Mac 44aa923f0). A project's opens a new window from
/// the group's first window as listed, titled into the group under a free
/// placeholder name - checked against every window at click time, so two
/// quick clicks never share one. A window's raises that window and splits
/// its focused pane the way the user last split one by hand. Both take focus,
/// as Ctrl+Shift+N / a split keybind would.
pub fn addFromHead(self: *PaneSidebar, k: usize) void {
    const l = self.currentLayout();
    if (k >= l.head_count) return;
    const hd = l.heads[k];
    if (hd.index >= self.groups.items.len) return;
    const g = self.groups.items[hd.index];
    if (!self.window.app.hasWindow(g.window)) return;
    if (hd.kind == .window) return self.addPaneIn(g);
    // The Ungrouped header's: an untitled window, so it lands among them
    // (T2524).
    if (self.isUngroupedHead(hd)) {
        log.info("pane sidebar add ungrouped window", .{});
        return self.window.app.newWindowFromSidebar(g.window, null);
    }
    var pb: [name_cap]u8 = undefined;
    const project = self.headProject(hd, &pb) orelse return;
    var names: [pane_sidebar.max_heads][name_cap]u8 = undefined;
    var taken: [pane_sidebar.max_heads][]const u8 = undefined;
    var n: usize = 0;
    for (self.window.app.windows.items) |w| for (0..w.tab_count) |t| {
        if (n == taken.len) break;
        // `groupName` may hand back the window's own string: copy it.
        const name = groupName(w, t, &names[n]);
        const c = @min(name.len, name_cap);
        if (name.ptr != &names[n]) std.mem.copyForwards(u8, names[n][0..c], name[0..c]);
        taken[n] = names[n][0..c];
        n += 1;
    };
    var tb: [name_cap + 16]u8 = undefined;
    const title = add_rules.newWindowTitle(&tb, project, taken[0..n]);
    if (title.len == 0) return;
    self.window.app.newWindowFromSidebar(g.window, title);
}

/// A window's + - its header's, or the rail's slot (T2324): raise the window
/// and split its focused pane the way the user last split one by hand.
pub fn addPaneIn(self: *PaneSidebar, g: Group) void {
    if (!self.window.app.hasWindow(g.window)) return;
    const dir = add_rules.split_memory.last;
    log.info("pane sidebar add pane dir={s}", .{@tagName(dir)});
    self.raiseGroup(g);
    _ = g.window.newSplit(add_rules.as(Window.SplitDirection, dir)) catch |err| {
        log.err("pane sidebar add pane failed err={}", .{err});
    };
}

/// A project head's project as the window title spells it (the header shows
/// it upper-cased): read again from its first window's name.
pub fn headProject(self: *const PaneSidebar, hd: pane_sidebar.Head, buf: *[name_cap]u8) ?[]const u8 {
    if (hd.kind != .project or hd.index >= self.groups.items.len) return null;
    const g = self.groups.items[hd.index];
    if (!self.window.app.hasWindow(g.window) or g.tab >= g.window.tab_count) return null;
    const name = groupName(g.window, g.tab, buf);
    const split = outline.splitWindowTitle(name) orelse return null;
    return split.project;
}

/// Flip a project's fold, or a window group's (`groupFolded`) - in every
/// window's list (T2336).
pub fn toggleFold(self: *PaneSidebar, kind: enum { project, window }, key: u64) void {
    switch (kind) {
        .project => PaneSidebar.shared.toggleProject(self.alloc, key),
        .window => PaneSidebar.shared.toggleGroup(self.alloc, self.all_windows, key),
    }
    self.published();
    const folded = switch (kind) {
        .project => self.folded_projects.contains(key),
        .window => self.groupFolded(key, self.filterActive()),
    };
    log.info("pane sidebar {s}", .{if (folded) "fold" else "unfold"});
    self.refresh();
}

/// Raise another window and show the tab the group is (`ghoztty://focus`'s
/// own verb, `IpcHandlers.focusTarget`). The tab is found again by its
/// identity: tabs reorder, and the window may have closed since the refresh.
pub fn raiseTile(self: *PaneSidebar, g: Group) void {
    log.info("pane sidebar window tile click own={}", .{g.own});
    if (g.own) return;
    self.clicked_window = g.key;
    _ = w32.InvalidateRect(self.hwnd, null, 0);
    self.raiseGroup(g);
}

pub fn raiseGroup(self: *PaneSidebar, g: Group) void {
    if (!self.window.app.hasWindow(g.window)) return;
    const w = g.window;
    const tab = for (0..w.tab_count) |t| {
        if (tabKey(w, t) == g.key) break t;
    } else return;
    log.info("pane sidebar raise window tab={d} active={d}", .{ tab, w.active_tab });
    // A parked workspace (single-window mode, T3182): the switch tears this
    // sidebar down, so it waits for this click's handler to return.
    if (w.app.workspaces.isParked(w)) return w.app.showWorkspaceLater(w, null);
    IpcHandlers.focusTarget(.{ .window = w });
    if (tab != w.active_tab) w.selectTabIndex(tab);
}

/// Another window's row: raise that window and focus the pane - restoring it
/// there if it is stashed, selecting its tab if it is in the background - the
/// same verb as `ghoztty://focus` (Mac `IPCServer.focusTarget`).
pub fn focusForeign(self: *PaneSidebar, e: Entry) void {
    if (!self.window.app.hasWindow(e.window)) return;
    if (e.window.tabIndexOfPane(e.pane) == null) return;
    log.info("pane sidebar focus other window section={s}", .{@tagName(e.section)});
    // Drawn selected here at once (T2336, Mac `clickedPane`), while its
    // window comes forward.
    self.clicked = e.pane;
    self.signature = 0;
    // A parked workspace (T3182): as `raiseGroup`, the switch waits.
    if (e.window.app.workspaces.isParked(e.window)) {
        self.refresh();
        return e.window.app.showWorkspaceLater(e.window, e.pane);
    }
    IpcHandlers.focusTarget(.{ .pane = e.pane });
    self.refresh();
}

/// Alt, from the queue's key state as of the message being handled - mouse
/// messages carry no MK_ flag for it.
pub fn altDown() bool {
    return w32.GetKeyState(@as(i32, w32.VK_MENU)) < 0;
}

pub fn xOf(lparam: isize) i32 {
    return @as(i16, @bitCast(@as(u16, @intCast(lparam & 0xFFFF))));
}
pub fn yOf(lparam: isize) i32 {
    return @as(i16, @bitCast(@as(u16, @intCast((lparam >> 16) & 0xFFFF))));
}
