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
const pane_roster = @import("pane_roster.zig");

const Allocator = PaneSidebar.Allocator;
const Group = PaneSidebar.Group;
const Rename = PaneSidebar.Rename;
const RenameTarget = PaneSidebar.RenameTarget;
const ShownOrder = PaneSidebar.ShownOrder;
const TabRef = PaneSidebar.TabRef;
const Theme = PaneSidebar.Theme;
const drawText = PaneSidebar.drawText;
const fillRect = PaneSidebar.fillRect;
const fillRound = PaneSidebar.fillRound;
const groupName = PaneSidebar.groupName;
const keepWindowPlace = PaneSidebar.keepWindowPlace;
const log = PaneSidebar.log;
const name_cap = PaneSidebar.name_cap;
const placeholder_group_name = PaneSidebar.placeholder_group_name;
const projectKey = PaneSidebar.projectKey;
const refreshScopes = PaneSidebar.refreshScopes;
const rgb = PaneSidebar.rgb;
const shade = PaneSidebar.shade;
const storeWindowOrder = PaneSidebar.storeWindowOrder;
const tabKey = PaneSidebar.tabKey;
const textWidth = PaneSidebar.textWidth;

// -------------------------------------------------------------------------
// The all-windows search field (T1877)
// -------------------------------------------------------------------------

/// The field is on screen: the all-windows scope, in the panel (the rail has
/// no room for it).
pub fn searchShown(self: *const PaneSidebar) bool {
    return self.all_windows and self.mode == .expanded;
}

/// A click in the field: the column takes the keyboard. Through the loop's
/// deferred focus (T48) like every other focus move - never a synchronous
/// SetFocus from inside a click. A click that did not activate the window
/// (another app in front) brings it forward first, or the keys would go to
/// that app.
pub fn focusSearch(self: *PaneSidebar) void {
    if (!self.searchShown()) return;
    if (w32.GetAncestor(self.hwnd, w32.GA_ROOT)) |root| {
        if (!w32.windowIsActive(root)) _ = w32.SetForegroundWindow(root);
    }
    App.deferSetFocus(self.hwnd);
    self.repaint();
}

/// Give the caret back to this window's focused pane (Mac: Escape on an empty
/// field resigns it).
pub fn releaseSearchFocus(self: *PaneSidebar) void {
    // Cleared up front, not on the WM_KILLFOCUS the deferred move brings:
    // the activation below relays the window out, which places this column
    // again, and that must not ask for the release a second time.
    self.search_focus = false;
    self.repaint();
    if (w32.GetFocus() != self.hwnd) return;
    log.info("pane sidebar search released the caret", .{});
    if (self.window.getActivePane()) |p| self.window.paneSidebarActivate(p);
}

/// The query or the caret changed: re-filter when the text did, repaint
/// either way.
pub fn searchEdited(self: *PaneSidebar, text_changed: bool) void {
    // The query is every window's (T2336); the others take it when they
    // are next activated.
    PaneSidebar.shared.search = self.search;
    PaneSidebar.shared.searchEdited();
    self.seen_gen = PaneSidebar.shared.gen;
    if (text_changed and self.all_windows) self.refresh();
    self.repaint();
}

/// Return in the field: go to the first hit, as clicking its row would (Mac
/// `revealFirstMatch`). Searching, the roster IS the hits in outline order.
pub fn submitSearch(self: *PaneSidebar) void {
    if (!self.filterActive() or self.entries.items.len == 0) return;
    log.info("pane sidebar search reveal first hit own={}", .{self.entries.items[0].own});
    self.activate(.{ .item = 0 }, false);
}

/// A key while the column holds the keyboard. True when the field used it.
pub fn searchKey(self: *PaneSidebar, vk: u16, wparam: usize, lparam: isize) bool {
    const ctrl = w32.GetKeyState(@as(i32, w32.VK_CONTROL)) < 0;
    const shift = w32.GetKeyState(@as(i32, w32.VK_SHIFT)) < 0;
    switch (vk) {
        w32.VK_RETURN => self.submitSearch(),
        w32.VK_ESCAPE => switch (search_field.escapeVerb(self.search.isEmpty())) {
            .clear => {
                log.info("pane sidebar search cleared by escape", .{});
                self.searchEdited(self.search.clear());
            },
            .release => self.releaseSearchFocus(),
        },
        w32.VK_BACK => self.searchEdited(self.search.backspace(ctrl)),
        w32.VK_DELETE => self.searchEdited(self.search.delete(ctrl)),
        w32.VK_LEFT, w32.VK_RIGHT, w32.VK_HOME, w32.VK_END => {
            const m: search_field.Move = switch (vk) {
                w32.VK_LEFT => if (ctrl) .word_left else .left,
                w32.VK_RIGHT => if (ctrl) .word_right else .right,
                w32.VK_HOME => .home,
                else => .end,
            };
            if (self.search.move(m)) self.repaint();
        },
        'V' => {
            if (!ctrl) return false;
            self.pasteSearch();
        },
        else => {
            // The window's own chords (Ctrl+Shift+...) still work with the
            // caret here, as they do from the tab-rename and palette edits.
            // Plain Ctrl chords stay with the field: Ctrl+C or Ctrl+D handed
            // to a shell would interrupt or end it.
            if (!(ctrl and shift)) return false;
            const s = self.window.getActiveSurface() orelse return false;
            s.handleKeyEvent(wparam, lparam, .press);
        },
    }
    return true;
}

/// Ctrl+V: the clipboard's text, as one line (`Field.insert`).
pub fn pasteSearch(self: *PaneSidebar) void {
    // Retried (T850): a single attempt silently pastes nothing whenever
    // another app is holding the clipboard for a few milliseconds.
    if (!clipboard_open.open(self.hwnd)) return;
    defer _ = w32.CloseClipboard();
    const mem = w32.GetClipboardData(w32.CF_UNICODETEXT) orelse return;
    const p = w32.GlobalLock(mem) orelse return;
    defer _ = w32.GlobalUnlock(mem);
    const units: [*]const u16 = @ptrCast(@alignCast(p));
    var n: usize = 0;
    while (n < 4 * search_field.cap and units[n] != 0) n += 1;
    self.searchEdited(self.search.insert(units[0..n]));
}

// -------------------------------------------------------------------------
// Rename in place (T2339; Mac 379a352ef, a13bf6f43)
// -------------------------------------------------------------------------

/// A terminal row's pencil: the field opens on the name the row shows.
pub fn beginRenamePane(self: *PaneSidebar, i: usize) void {
    if (i >= self.entries.items.len) return;
    const e = self.entries.items[i];
    if (!rename_rules.offersPencil(.pane, e.viewer)) return;
    var b: [Rename.initial_cap]u8 = undefined;
    const n = std.unicode.utf16LeToUtf8(&b, e.title[0..@min(e.title.len, search_field.cap)]) catch 0;
    self.beginRename(.{ .pane = e.pane }, b[0..n]);
}

/// A header's pencil: a window's field opens on its own name - a grouped
/// one's without its `<project>: ` (T2525) - and a project's on the project
/// as its titles spell it.
pub fn beginRenameHead(self: *PaneSidebar, k: usize) void {
    const l = self.currentLayout();
    if (k >= l.head_count) return;
    const hd = l.heads[k];
    if (hd.index >= self.groups.items.len) return;
    const g = self.groups.items[hd.index];
    if (!self.window.app.hasWindow(g.window) or g.tab >= g.window.tab_count) return;
    var b: [name_cap]u8 = undefined;
    switch (hd.kind) {
        .window => self.beginRename(.{ .window = g.key }, rename_rules.windowName(groupName(g.window, g.tab, &b))),
        .project => {
            // The Ungrouped header's opens empty: it names a new group.
            if (self.isUngroupedHead(hd)) return self.beginRename(.ungrouped, "");
            const project = self.headProject(hd, &b) orelse return;
            self.beginRename(.{ .project = g.project_key }, project);
        },
    }
}

/// Open the field on `initial8`, selected, and give it the keyboard - through
/// the loop's deferred focus (T48), as the search field takes it.
pub fn beginRename(self: *PaneSidebar, target: RenameTarget, initial8: []const u8) void {
    if (self.mode != .expanded) return;
    // One field at a time: another open one keeps what it holds.
    if (self.rename != null) self.endRename(true, "another");
    // The caret moves from the search field to this one.
    if (self.search_focus) self.search_focus = false;
    self.rename = .{ .target = target };
    const r = &self.rename.?;
    const n = fitUtf8(initial8, r.initial.len);
    @memcpy(r.initial[0..n], initial8[0..n]);
    r.initial_len = n;
    var units: [search_field.cap]u16 = undefined;
    r.field.setSelected(toUnits(&units, initial8));
    log.info("pane sidebar rename begin kind={s} text={s}", .{ @tagName(target), r.initialText() });
    if (w32.GetAncestor(self.hwnd, w32.GA_ROOT)) |root| {
        if (!w32.windowIsActive(root)) _ = w32.SetForegroundWindow(root);
    }
    App.deferSetFocus(self.hwnd);
    self.repaint();
}

/// Close the field: `commit` applies what was typed (Return, clicking away),
/// otherwise nothing changes (Escape, the item went away). Cleared FIRST:
/// the renames below refresh every sidebar, this one included, and a focus
/// move can arrive while they do.
pub fn endRename(self: *PaneSidebar, commit: bool, why: []const u8) void {
    const r = self.rename orelse return;
    self.rename = null;
    self.repaint();
    var tb: [search_field.cap * 3]u8 = undefined;
    const typed = r.field.utf8(&tb);
    // A window's commit is measured against its whole title as it is now, so
    // a grouped one keeps its `<project>: ` (T2525).
    var wb: [name_cap]u8 = undefined;
    var gb: [name_cap + 64]u8 = undefined;
    const outcome: rename_rules.Outcome = if (!commit) .keep else switch (r.target) {
        .window => |key| if (windowTitle(self.window.app, key, &wb)) |title|
            rename_rules.decideWindow(&gb, title, typed)
        else
            .keep,
        // Opened empty: nothing typed changes nothing.
        .group_for => rename_rules.decide(typed, ""),
        else => rename_rules.decide(typed, r.initialText()),
    };
    log.info("pane sidebar rename end why={s} kind={s} outcome={s} text={s}", .{ why, @tagName(r.target), @tagName(outcome), typed });
    const name: ?[]const u8 = switch (outcome) {
        .keep => return,
        .clear => null,
        .set => |v| v,
    };
    const app = self.window.app;
    // The list as it shows, before the names change (T2405).
    var shown: ShownOrder = .{};
    if (r.target != .pane) shown.take(app);
    switch (r.target) {
        .pane => |p| renamePane(app, p, name),
        .window => |key| if (renameWindowGroup(app, key, name)) |ref| {
            // A window-wide pin renamed every tab of the window.
            const whole = if (ref.window.title_override) |o| o.len > 0 else false;
            keepWindowPlace(app, ref.window, if (whole) null else ref.tab, &shown, "a sidebar window rename");
        },
        .project => |key| {
            // The fold follows the group to its new name, as its windows do.
            // One set for every window's sidebar (T2336).
            if (name) |nm| if (PaneSidebar.shared.folded_projects.contains(key)) {
                PaneSidebar.shared.toggleProject(self.alloc, key);
                const to = projectKey(nm);
                if (!PaneSidebar.shared.folded_projects.contains(to)) PaneSidebar.shared.toggleProject(self.alloc, to);
                self.published();
            };
            keepProjectPlace(self.alloc, &shown, r.initialText(), name orelse "");
            renameProject(app, r.initialText(), name orelse "");
        },
        // Empty never gets here: nothing typed is `.keep`.
        .ungrouped => if (name) |nm| self.groupUngrouped(&shown, nm),
        .group_for => |key| if (name) |nm| moveWindowToGroup(app, key, nm, &shown),
    }
    // Any window rename redraws every sidebar (Mac `PaneRoster.changed`).
    refreshScopes(app.windows.items, null);
}

/// Window group `key` moved into group `project` - null: out of any - as the
/// user, keeping its own name and its place in the list (T2527, Mac
/// `moveToGroupFromSidebar`): Create Group..., Move to Group, Remove from
/// Group. A name that cannot head a group changes nothing. `before` is the
/// list as it showed, taken ahead of the move (T2405).
pub fn moveWindowToGroup(app: *App, key: u64, project: ?[]const u8, before: *const ShownOrder) void {
    var wb: [name_cap]u8 = undefined;
    const title = windowTitle(app, key, &wb) orelse return;
    var gb: [name_cap + 64]u8 = undefined;
    const titled = rename_rules.titleInGroup(&gb, title, project) orelse
        return log.info("pane sidebar window group unchanged: not a group name", .{});
    if (std.mem.eql(u8, titled, title)) return;
    // Copied: `title` may be the window's own pin, which the pin replaces.
    var cb: [name_cap + 64]u8 = undefined;
    const n = fitUtf8(titled, cb.len);
    @memcpy(cb[0..n], titled[0..n]);
    log.info("pane sidebar window group move to={s} title={s}", .{ project orelse "", cb[0..n] });
    const ref = renameWindowGroup(app, key, cb[0..n]) orelse return;
    const whole = if (ref.window.title_override) |o| o.len > 0 else false;
    keepWindowPlace(app, ref.window, if (whole) null else ref.tab, before, "a sidebar group move");
}

/// A renamed group keeps its place in the all-windows list (T2405, after
/// T2339/T2338; Mac `renameGroupFromSidebar`): the list as it showed
/// (`before`) becomes the order, its new name taking the old one's key where
/// it stood - merged into a group it now names, or, emptied, its windows
/// standing where it was (`window_order.renamingProject`). Never dragged or
/// not, nothing re-sorts by the new name.
pub fn keepProjectPlace(alloc: Allocator, before: *const ShownOrder, old: []const u8, new: []const u8) void {
    const old_key = window_order.projectKey(old);
    const new_key = window_order.projectKey(new);
    var out: [window_order.max_keys][]const u8 = undefined;
    const n = window_order.renamingProject(before.slice(), old_key.slice(), new_key.slice(), new.len == 0, &out);
    storeWindowOrder(alloc, out[0..n], "a sidebar group rename");
}

/// A pane's name, as Change Pane Title sets it: pinned against the
/// terminal's own titles, `null` back to them. Found again among the live
/// windows first - the field may have outlived the pane.
pub fn renamePane(app: *App, p: *PaneView, name: ?[]const u8) void {
    for (app.windows.items) |w| {
        if (w.findTabIndex(p) == null) continue;
        if (p.surface()) |s| s.setUserTitle(name);
        return;
    }
}

/// A window group's name (Mac `setWindowTitle`). A Mac window is a tab here,
/// so it is the tab's title that is pinned - unless the window carries a
/// window-wide pin, which is what its rows show and so what was edited.
pub fn pinWindowName(w: *Window, t: usize, name: ?[]const u8) void {
    // The user typed it (or dragged it into a group), so it outranks a
    // script's `+rename` (T2404).
    if (w.title_override) |o| if (o.len > 0) return w.setTitleOverrideBy(name, .user);
    w.setTabTitlePin(t, name);
}

/// The title window group `key` shows, if it is still there.
pub fn windowTitle(app: *App, key: u64, buf: *[name_cap]u8) ?[]const u8 {
    for (app.windows.items) |w| for (0..w.tab_count) |t| {
        if (tabKey(w, t) == key) return groupName(w, t, buf);
    };
    return null;
}

/// The window group renamed, if it is still there.
pub fn renameWindowGroup(app: *App, key: u64, name: ?[]const u8) ?TabRef {
    for (app.windows.items) |w| for (0..w.tab_count) |t| {
        if (tabKey(w, t) != key) continue;
        pinWindowName(w, t, name);
        return .{ .window = w, .tab = t };
    };
    return null;
}

/// A project group renamed from `old` to `project` (Mac
/// `renameGroupFromSidebar`): each of its windows becomes `<project>: <name>`
/// - or, emptied, just `<name>`.
pub fn renameProject(app: *App, old: []const u8, project: []const u8) void {
    for (app.windows.items) |w| for (0..w.tab_count) |t| {
        var nb: [name_cap]u8 = undefined;
        const split = outline.splitWindowTitle(groupName(w, t, &nb)) orelse continue;
        if (!std.mem.eql(u8, split.project, old)) continue;
        var tb: [name_cap + 64]u8 = undefined;
        // Copied before the pin replaces the title it was read from.
        pinWindowName(w, t, rename_rules.groupTitle(&tb, project, split.worktree));
    };
}

/// The Ungrouped header's pencil committed `name` (T2524, Mac
/// `groupUngroupedFromSidebar`): each window it lists - the matching ones
/// while searching - is retitled `<name>: <its title>`, pinned as the user's.
/// A new group stands where they were, first among the groups; named as a
/// group the list has, they join it ahead of its windows
/// (`window_order.renamingWindow` from the first of them, which inserts the
/// group's key there or leaves the order as it is). A name that could not
/// read back as a group (too long, a `: ` of its own) changes nothing.
pub fn groupUngrouped(self: *PaneSidebar, before: *const ShownOrder, name: []const u8) void {
    var tb: [name_cap + 64]u8 = undefined;
    if (!rename_rules.namesGroup(name)) return log.info("pane sidebar ungrouped not grouped: not a group name", .{});
    const app = self.window.app;
    // The targets first: each pin rebuilds the rosters.
    var targets: [pane_sidebar.max_heads]Group = undefined;
    var n: usize = 0;
    for (self.groups.items) |g| {
        if (g.project.len != 0 or n == targets.len) continue;
        targets[n] = g;
        n += 1;
    }
    if (n == 0) return;
    const first = targets[0];
    if (app.hasWindow(first.window) and first.tab < first.window.tab_count) {
        var kb: window_order.Key = .{};
        var out: [window_order.max_keys][]const u8 = undefined;
        const k = window_order.windowKey(&first.window.tab_uuid[first.tab]);
        const m = window_order.renamingWindow(before.slice(), k.slice(), name, &kb, &out);
        storeWindowOrder(self.alloc, out[0..m], "a sidebar ungrouped naming");
    }
    var grouped: usize = 0;
    for (targets[0..n]) |g| {
        if (!app.hasWindow(g.window) or g.tab >= g.window.tab_count) continue;
        var nb: [name_cap]u8 = undefined;
        const own = groupName(g.window, g.tab, &nb);
        pinWindowName(g.window, g.tab, rename_rules.groupTitle(&tb, name, own));
        grouped += 1;
    }
    log.info("pane sidebar ungrouped grouped windows={d}", .{grouped});
}

/// Whether what the field edits is still listed here.
pub fn renameTargetLive(self: *const PaneSidebar) bool {
    const r = if (self.rename) |*x| x else return false;
    switch (r.target) {
        .pane => |p| for (self.entries.items) |e| {
            if (e.pane == p) return true;
        },
        .window, .group_for => |key| for (self.groups.items) |g| {
            if (g.key == key) return true;
        },
        .project => |key| for (self.groups.items) |g| {
            if (g.project.len > 0 and g.project_key == key) return true;
        },
        // Its header is up while the list holds a lone window beside a group.
        .ungrouped => if (self.all_windows) {
            var lone = false;
            var grouped = false;
            for (self.groups.items) |g| {
                if (g.project.len == 0) lone = true else grouped = true;
            }
            return lone and grouped;
        },
    }
    return false;
}

pub fn renamingPane(self: *const PaneSidebar, p: *const PaneView) bool {
    const r = if (self.rename) |*x| x else return false;
    return switch (r.target) {
        .pane => |q| q == p,
        else => false,
    };
}

pub fn renamingHead(self: *const PaneSidebar, hd: pane_sidebar.Head, g: Group) bool {
    const r = if (self.rename) |*x| x else return false;
    return switch (r.target) {
        .window, .group_for => |key| hd.kind == .window and g.key == key,
        .project => |key| hd.kind == .project and g.project.len > 0 and g.project_key == key,
        .ungrouped => hd.kind == .project and g.project.len == 0,
        .pane => false,
    };
}

/// Whether (`x`, `y`) is in the open field, as last painted.
pub fn inRenameField(self: *const PaneSidebar, x: i32, y: i32) bool {
    const r = if (self.rename) |*v| v else return false;
    return r.box.width() > 0 and renameWell(r.box, self.scale).contains(x, y);
}

/// The field's well round its text box: a step out on each side, so the
/// text sits where the name it replaces sat.
pub fn renameWell(box: pane_sidebar.Rect, scale: f32) pane_sidebar.Rect {
    const pad = pane_sidebar.px(4, scale);
    const v = pane_sidebar.px(2, scale);
    return .{ .left = box.left - pad, .top = box.top - v, .right = box.right, .bottom = box.bottom + v };
}

/// How far the field's text is scrolled left so its caret stays in view.
pub fn renameScroll(r: *const Rename, hdc: w32.HDC) i32 {
    const caret_x = textWidth(hdc, r.field.text()[0..r.field.caret]);
    return search_field.scrollFor(caret_x, r.box.width() - 1);
}

/// The field (T2339): the search field's input shape - a rounded well a step
/// off what it sits on, the accent underline while it holds the keyboard -
/// with the text selected as it opens, then a caret.
pub fn paintRenameField(self: *PaneSidebar, hdc: w32.HDC, box: pane_sidebar.Rect, font: ?*anyopaque, under: color_math.Rgb, t: Theme) void {
    const r = if (self.rename) |*x| x else return;
    r.box = box;
    r.font = font;
    const s = self.scale;
    const well_r = renameWell(box, s);
    const radius = pane_sidebar.px(4, s);
    const well = shade(under, if (t.dark) -14 else 14);
    fillRound(hdc, well_r, radius, rgb(well));
    const focused = w32.GetFocus() == self.hwnd;
    if (focused) {
        const line = @max(pane_sidebar.px(2, s), 1);
        fillRect(hdc, .{ .left = well_r.left + radius, .top = well_r.bottom - line, .right = well_r.right - radius, .bottom = well_r.bottom }, rgb(t.accent));
    }
    const text = r.field.text();
    const off = renameScroll(r, hdc);
    const saved = w32.SaveDC(hdc);
    _ = w32.IntersectClipRect(hdc, box.left, well_r.top, box.right, well_r.bottom);
    if (r.field.all) {
        const sel_w = textWidth(hdc, text);
        fillRect(hdc, .{ .left = box.left - off, .top = box.top, .right = box.left - off + sel_w, .bottom = box.bottom }, rgb(color_math.mix(well, t.accent, 0.45)));
    }
    // The Ungrouped header's field, and Create Group...'s (T2527), start
    // empty and say what they are for (T2524, Mac's placeholder).
    const names_group = switch (r.target) {
        .ungrouped, .group_for => true,
        else => false,
    };
    if (text.len == 0 and names_group) {
        drawText(hdc, placeholder_group_name, .{ .left = box.left, .top = box.top, .right = box.right, .bottom = box.bottom }, t.secondary, w32.DT_VCENTER | w32.DT_END_ELLIPSIS);
    }
    drawText(hdc, text, .{ .left = box.left - off, .top = box.top, .right = box.left - off + 100000, .bottom = box.bottom }, t.text, w32.DT_VCENTER);
    _ = w32.RestoreDC(hdc, saved);
    if (focused and !r.field.all) {
        const cx = box.left + textWidth(hdc, text[0..r.field.caret]) - off;
        fillRect(hdc, .{ .left = cx, .top = box.top, .right = cx + @max(pane_sidebar.px(1, s), 1), .bottom = box.bottom }, t.text);
    }
}

/// A press in the field at `x`: the caret goes to the nearest boundary,
/// measured the way `paintRenameField` lays the text out.
pub fn renameClick(self: *PaneSidebar, x: i32) void {
    const r = if (self.rename) |*v| v else return;
    const dc = w32.CreateCompatibleDC(null) orelse return;
    defer _ = w32.DeleteDC(dc);
    if (r.font) |f| _ = w32.SelectObject(dc, @ptrCast(f));
    // Measured as painted: before the click ends a selection, the text has
    // not scrolled for a caret it did not show.
    const off = renameScroll(r, dc);
    const text = r.field.text();
    const target = x - r.box.left + off;
    var at: usize = text.len;
    var prev: i32 = 0;
    for (1..text.len + 1) |i| {
        const wdt = textWidth(dc, text[0..i]);
        if (wdt >= target) {
            at = if (target - prev < wdt - target) i - 1 else i;
            break;
        }
        prev = wdt;
    }
    r.field.setCaret(at);
    // Clicked back into it after the keyboard went elsewhere: take it again.
    if (w32.GetFocus() != self.hwnd) App.deferSetFocus(self.hwnd);
    self.repaint();
}

/// A key while a name is being edited. True when the field used it.
pub fn renameKey(self: *PaneSidebar, vk: u16, wparam: usize, lparam: isize) bool {
    _ = wparam;
    _ = lparam;
    const r = if (self.rename) |*v| v else return false;
    const ctrl = w32.GetKeyState(@as(i32, w32.VK_CONTROL)) < 0;
    switch (vk) {
        w32.VK_RETURN, w32.VK_ESCAPE => {
            self.endRename(vk == w32.VK_RETURN, if (vk == w32.VK_RETURN) "return" else "escape");
            // Done with the keyboard: back to this window's focused pane, as
            // the search field gives it back.
            if (w32.GetFocus() == self.hwnd) {
                if (self.window.getActivePane()) |p| self.window.paneSidebarActivate(p);
            }
            return true;
        },
        w32.VK_BACK => if (r.field.backspace(ctrl)) self.repaint(),
        w32.VK_DELETE => if (r.field.delete(ctrl)) self.repaint(),
        w32.VK_LEFT, w32.VK_RIGHT, w32.VK_HOME, w32.VK_END => {
            const m: search_field.Move = switch (vk) {
                w32.VK_LEFT => if (ctrl) .word_left else .left,
                w32.VK_RIGHT => if (ctrl) .word_right else .right,
                w32.VK_HOME => .home,
                else => .end,
            };
            if (r.field.move(m)) self.repaint();
        },
        'A' => {
            if (!ctrl) return false;
            r.field.selectAll();
            self.repaint();
        },
        'V' => {
            if (!ctrl) return false;
            var units: [search_field.cap]u16 = undefined;
            if (r.field.insert(self.clipboardText(&units))) self.repaint();
        },
        else => return false,
    }
    return true;
}

/// The clipboard's text, up to `out.len` units (empty when there is none).
pub fn clipboardText(self: *PaneSidebar, out: []u16) []const u16 {
    if (!clipboard_open.open(self.hwnd)) return out[0..0];
    defer _ = w32.CloseClipboard();
    const mem = w32.GetClipboardData(w32.CF_UNICODETEXT) orelse return out[0..0];
    const p = w32.GlobalLock(mem) orelse return out[0..0];
    defer _ = w32.GlobalUnlock(mem);
    const units: [*]const u16 = @ptrCast(@alignCast(p));
    var n: usize = 0;
    while (n < out.len and units[n] != 0) : (n += 1) out[n] = units[n];
    return out[0..n];
}

/// `s` (valid UTF-8: every caller converted it) as UTF-16 into `out`, as
/// much as fits whole.
pub fn toUnits(out: []u16, s: []const u8) []const u16 {
    var n: usize = 0;
    var it = std.unicode.Utf8View.initUnchecked(s).iterator();
    while (it.nextCodepoint()) |cp| {
        if (cp >= 0x10000) {
            if (n + 2 > out.len) break;
            const v = cp - 0x10000;
            out[n] = @intCast(0xD800 + (v >> 10));
            out[n + 1] = @intCast(0xDC00 + (v & 0x3FF));
            n += 2;
        } else {
            if (n + 1 > out.len) break;
            out[n] = @intCast(cp);
            n += 1;
        }
    }
    return out[0..n];
}

/// How many leading bytes of `s` fit in `room` without cutting a character.
pub fn fitUtf8(s: []const u8, room: usize) usize {
    if (s.len <= room) return s.len;
    var n = room;
    while (n > 0 and (s[n] & 0xC0) == 0x80) n -= 1;
    return n;
}
