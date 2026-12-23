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
const pane_roster = @import("pane_roster.zig");

const Entry = PaneSidebar.Entry;
const Group = PaneSidebar.Group;
const WM_RESYNC_HOVER = PaneSidebar.WM_RESYNC_HOVER;
const groupName = PaneSidebar.groupName;
const log = PaneSidebar.log;
const name_cap = PaneSidebar.name_cap;
const saveRemembered = PaneSidebar.saveRemembered;
const toolButton = PaneSidebar.toolButton;
const toolClose = PaneSidebar.toolClose;
const toolHead = PaneSidebar.toolHead;
const toolHeadAdd = PaneSidebar.toolHeadAdd;
const toolHeadClose = PaneSidebar.toolHeadClose;
const toolHeadRename = PaneSidebar.toolHeadRename;
const toolItem = PaneSidebar.toolItem;
const toolRowRename = PaneSidebar.toolRowRename;
const tool_add = PaneSidebar.tool_add;
const tool_rail_add = PaneSidebar.tool_rail_add;
const tool_scope = PaneSidebar.tool_scope;
const tool_search = PaneSidebar.tool_search;
const tool_search_clear = PaneSidebar.tool_search_clear;
const tool_toggle = PaneSidebar.tool_toggle;

// -------------------------------------------------------------------------
// Input
// -------------------------------------------------------------------------

pub fn hitAt(self: *PaneSidebar, x: i32, y: i32) pane_sidebar.Hit {
    const l = self.currentLayout();
    return pane_sidebar.hitTest(&l, x, y, self.scale);
}

pub fn setHover(self: *PaneSidebar, hit: pane_sidebar.Hit) void {
    if (std.meta.eql(self.hover, hit)) return;
    self.hover = hit;
    self.syncHoverTint();
    _ = w32.InvalidateRect(self.hwnd, null, 0);
}

/// This sidebar's window was activated or deactivated (T2341, Mac
/// 8faf92148): ask the hover again once the windows have changed places.
/// Posted rather than run, so the z-order the click or the switch set up has
/// settled by the time the pointer's window is read.
pub fn queueHoverResync(self: *PaneSidebar, activated: bool) void {
    _ = w32.PostMessageW(self.hwnd, WM_RESYNC_HOVER, @intFromBool(activated), 0);
}

/// Re-read the hover from where the pointer really is. A row clicked through
/// to another window brings that window forward over this one and sends no
/// WM_MOUSELEAVE - the press held the capture, so the leave tracking was not
/// watching - and the row kept its hover look, and its pane its tint, until
/// the pointer next moved over the column.
pub fn resyncHover(self: *PaneSidebar, reason: []const u8) void {
    const held = self.item_drag != null or self.edge != null or self.thumb_drag != null;
    var pt: w32.POINT = undefined;
    const under = self.pointerOn() and w32.GetCursorPos_(&pt) != 0 and w32.ScreenToClient(self.hwnd, &pt) != 0;
    const on_edge = under and self.onEdgeAt(pt.x, pt.y);
    const there: pane_sidebar.Hit = if (under and !on_edge) self.hitAt(pt.x, pt.y) else .none;
    const was = self.hover;
    self.setHover(pane_sidebar.resyncedHover(self.hover, held, under, there));
    if (!held) self.setEdgeHover(on_edge);
    // Off the column, the next move over it arms the leave tracking afresh.
    if (!under) self.tracking = false;
    log.info("pane sidebar hover resync reason={s} window={d} was={s} hover={s} under={}", .{
        reason,
        if (self.window.hwnd) |h| @intFromPtr(h) else 0,
        @tagName(was),
        @tagName(self.hover),
        under,
    });
}

// -------------------------------------------------------------------------
// Edge drag (T1846; Mac `PaneSidebarChrome.resizeHandle`)
// -------------------------------------------------------------------------

pub fn onEdgeAt(self: *PaneSidebar, x: i32, y: i32) bool {
    const l = self.currentLayout();
    return pane_sidebar.onEdgeIn(&l, x, y, self.scale, self.elevated());
}

pub fn screenX(hwnd: w32.HWND, x: i32, y: i32) i32 {
    var pt = w32.POINT{ .x = x, .y = y };
    _ = w32.ClientToScreen(hwnd, &pt);
    return pt.x;
}

pub fn setSizeCursor() void {
    _ = w32.SetCursor(w32.LoadCursorW(null, w32.IDC_SIZEWE));
}

/// The log keeps its `surface=rail` field (see `armMotion`).
pub fn edgeBegin(self: *PaneSidebar, hwnd: w32.HWND, x: i32, y: i32) void {
    self.pressed = .none;
    const start = pane_sidebar.edgeStartDip(self.mode, self.window.pane_sidebar_width_dip);
    self.edge = .{ .start_dip = start, .start_x = screenX(hwnd, x, y) };
    _ = w32.SetCapture(hwnd);
    _ = w32.InvalidateRect(self.hwnd, null, 0);
    setSizeCursor();
    log.info("pane sidebar edge drag start surface=rail mode={s} from={d:.0}", .{ @tagName(self.mode), start });
}

pub fn edgeMove(self: *PaneSidebar, hwnd: w32.HWND, x: i32, y: i32) void {
    const d = self.edge orelse return;
    setSizeCursor();
    const dx = @as(f32, @floatFromInt(screenX(hwnd, x, y) - d.start_x)) / self.scale;
    // The mode as it is NOW: a rail expanded earlier in this drag is the
    // panel from here on, and a panel tucked earlier is the rail (T2299).
    const drag = pane_sidebar.edgeDrag(self.mode, d.start_dip, dx) orelse return;
    if (drag.expanded and !self.window.paneSidebarCanExpand()) return;
    // The width first, so expanding glides the grid to it (Mac 543489bca).
    if (drag.width) |w| if (w != self.window.pane_sidebar_width_dip) self.window.setPaneSidebarWidth(w);
    if (drag.expanded != self.window.pane_sidebar_expanded) {
        log.info("pane sidebar edge drag expanded={} dx={d:.0}", .{ drag.expanded, dx });
        self.window.setPaneSidebarExpanded(drag.expanded, "edge drag");
    }
}

/// The drag ended - released, or the capture was taken away.
pub fn edgeEnd(self: *PaneSidebar) void {
    const d = self.edge orelse return;
    self.edge = null;
    // The bar goes out with the drag, and the edge the pointer let go over
    // is asked again from where it is (T2265; Mac 5e4f30144).
    if (!d.gutter) self.recheckEdgeHover();
    // The drag moved `PaneSidebar.remembered.width_dip` live; the file is written once,
    // when it settles (T1847).
    saveRemembered(self.window.app.core_app.alloc);
    log.info("pane sidebar edge drag end expanded={} width={d:.0}", .{ self.window.pane_sidebar_expanded, self.window.pane_sidebar_width_dip });
    self.window.paneSidebarDragEnded();
}

/// Ask again whether the pointer is on the edge, from where it is. No
/// readable cursor (a background desktop) reads as "off it".
pub fn recheckEdgeHover(self: *PaneSidebar) void {
    var pt: w32.POINT = undefined;
    const on = self.pointerOn() and w32.GetCursorPos_(&pt) != 0 and
        w32.ScreenToClient(self.hwnd, &pt) != 0 and self.onEdgeAt(pt.x, pt.y);
    self.setEdgeHover(on);
    _ = w32.InvalidateRect(self.hwnd, null, 0);
}

/// Whether the real pointer is on the column (window regions honored).
pub fn pointerOn(self: *PaneSidebar) bool {
    var pt: w32.POINT = undefined;
    if (w32.GetCursorPos_(&pt) == 0) return false;
    return w32.WindowFromPoint(pt) == self.hwnd;
}

/// An edge drag begun in the WINDOW's gutter beside the expanded panel
/// (T2265: the elevated style's grip, Mac `pinnedEdgeGrip`). `hwnd` is the
/// window's, which takes the capture; the drag is the panel's own from there
/// on.
pub fn gutterDragBegin(self: *PaneSidebar, hwnd: w32.HWND, x: i32, y: i32) void {
    self.edgeBegin(hwnd, x, y);
    if (self.edge) |*d| d.gutter = true;
}

pub fn gutterDragMove(self: *PaneSidebar, hwnd: w32.HWND, x: i32, y: i32) void {
    self.edgeMove(hwnd, x, y);
}

pub fn gutterDragEnd(self: *PaneSidebar) void {
    self.edgeEnd();
}

/// Where the pointer is, in screen px along x, for an edge drag that has
/// the panel at `width_dip` now (T2815): the travel the drag's composition
/// thread measures from. Null when no edge drag is live.
pub fn edgePointerX(self: *const PaneSidebar, width_dip: f32) ?i32 {
    const d = self.edge orelse return null;
    return d.start_x + @as(i32, @intFromFloat(@round((width_dip - d.start_dip) * self.scale)));
}

pub fn gutterDragging(self: *const PaneSidebar) bool {
    return if (self.edge) |d| d.gutter else false;
}

// -------------------------------------------------------------------------
// Tooltips (Mac `.help`)
// -------------------------------------------------------------------------

pub fn tipEnsure(self: *PaneSidebar) ?w32.HWND {
    if (self.tip) |h| return h;
    // Unowned (`tooltip_window.zig`, T1842/T1866): owned by this window, the
    // topmost tip dragged it up the z-order on the first layout of a window
    // opened in the background (cli-focus-policy.ps1 arm R: new window at
    // z=6 over Ghoztty's frontmost at z=9; unowned, 5 under 4).
    const tip = tooltip_window.create(null) orelse return null;
    // A tile's tip is two lines (the title, then the hint): a max width is
    // what makes the control honor the line break at all.
    _ = w32.SendMessageW(tip, w32.TTM_SETMAXTIPWIDTH, 0, pane_sidebar.px(320, self.scale));
    system_colors.applyControlThemeDark(tip, self.theme().dark);
    self.tip = tip;
    return tip;
}

pub fn toolInfo(hwnd: w32.HWND, id: usize, r: pane_sidebar.Rect, text: [*:0]const u16) w32.TOOLINFOW {
    return .{
        .cbSize = @sizeOf(w32.TOOLINFOW),
        .uFlags = w32.TTF_SUBCLASS,
        .hwnd = hwnd,
        .uId = id,
        .rect = .{ .left = r.left, .top = r.top, .right = r.right, .bottom = r.bottom },
        .hinst = null,
        .lpszText = @ptrCast(@constCast(text)),
        .lParam = 0,
        .lpReserved = null,
    };
}

pub fn addTool(tip: w32.HWND, hwnd: w32.HWND, id: usize, r: pane_sidebar.Rect, text: [*:0]const u16) void {
    var ti = toolInfo(hwnd, id, r, text);
    // Delete first: re-adding an existing id would leave the old rect live.
    _ = w32.SendMessageW(tip, w32.TTM_DELTOOLW, 0, @bitCast(@intFromPtr(&ti)));
    _ = w32.SendMessageW(tip, w32.TTM_ADDTOOLW, 0, @bitCast(@intFromPtr(&ti)));
}

pub fn delTool(tip: w32.HWND, hwnd: w32.HWND, id: usize) void {
    var ti = toolInfo(hwnd, id, .{}, std.unicode.utf8ToUtf16LeStringLiteral(""));
    _ = w32.SendMessageW(tip, w32.TTM_DELTOOLW, 0, @bitCast(@intFromPtr(&ti)));
}

pub const W = std.unicode.utf8ToUtf16LeStringLiteral;
pub const tip_collapse = W(tips.toggleTip(true, true));
pub const tip_expand = W(tips.toggleTip(false, true));
pub const tip_too_narrow = W(tips.toggleTip(false, false));
pub const tip_focus = W(tips.rowHint(.grid));
pub const tip_restore = W(tips.rowHint(.stashed));
pub const tip_stash_btn = W(tips.buttonTip(.grid));
pub const tip_restore_btn = W(tips.buttonTip(.stashed));
// Mac's `.help` strings for the all-windows scope (T1829).
pub const tip_scope_on = W("Show panes from all windows");
pub const tip_scope_off = W("Show only this window\u{2019}s panes");
pub const tip_head_this = W("This window \u{2014} click to hide or show its panes");
pub const tip_head_other = W("Raise this window");
pub const tip_head_project = W("Hide or show this project\u{2019}s windows");
// The Ungrouped header (T2524): it folds and never drags.
pub const tip_head_ungrouped = W("Hide or show the ungrouped windows");
pub const tip_rename_ungrouped = W("Name these windows as a group");
pub const ungrouped_caption = W("UNGROUPED");
pub const placeholder_group_name = W("Group name");
// In the all-windows list a header also drags (T2337, Mac's help text).
pub const tip_head_this_drag = W("This window \u{2014} drag to reorder");
pub const tip_head_other_drag = W("Raise this window \u{2014} drag to reorder");
pub const tip_head_project_drag = W("Hide or show this project\u{2019}s windows \u{2014} drag to reorder");
pub const tip_search = W("Search windows and panes \u{2014} every word must match");
pub const tip_search_clear = W("Clear search");
pub const tip_close = W(row_menu.close_tip);
pub const tip_add = W(add_rules.new_window_tip);
pub const tip_new_pane = W(add_rules.new_pane_tip);
pub const tip_rename_window = W(rename_rules.tip(.window));
pub const tip_rename_group = W(rename_rules.tip(.project));
pub const tip_rename_pane = W(rename_rules.tip(.pane));
pub const tip_restore_row = W(tips.stashed_row_tip);

/// A header x's tip (Mac's `.help`): "Close window", or a project's "Close
/// its N windows".
/// A header +'s tip: a window's "New pane", a project's "New window in
/// <project>".
pub fn headAddTip(self: *PaneSidebar, k: usize, hd: pane_sidebar.Head) [*:0]const u16 {
    const buf = &self.head_add_tip_text[k];
    var pb: [name_cap]u8 = undefined;
    var nb: [name_cap + 16]u8 = undefined;
    const text8 = if (hd.kind == .window) add_rules.new_pane_tip else if (self.headProject(hd, &pb)) |project|
        add_rules.projectAddTip(project, &nb)
    else
        add_rules.new_window_tip;
    const n = std.unicode.utf8ToUtf16Le(buf[0 .. buf.len - 1], text8[0..@min(text8.len, buf.len - 1)]) catch 0;
    buf[n] = 0;
    return buf[0..n :0];
}

pub fn headCloseTip(self: *PaneSidebar, k: usize, hd: pane_sidebar.Head) [*:0]const u16 {
    const buf = &self.head_tip_text[k];
    var nb: [40]u8 = undefined;
    const text8 = if (hd.kind == .window) row_menu.close_window_tip else row_menu.projectCloseTip(if (hd.index < self.groups.items.len) self.groups.items[hd.index].project_size else 0, &nb);
    const n = std.unicode.utf8ToUtf16Le(buf[0 .. buf.len - 1], text8) catch 0;
    buf[n] = 0;
    return buf[0..n :0];
}

/// The toggle's tip: what a click does, or why it does nothing.
pub fn toggleTipText(self: *const PaneSidebar) [*:0]const u16 {
    if (self.mode == .expanded) return tip_collapse;
    return if (self.can_expand) tip_expand else tip_too_narrow;
}

/// Bring the tools in line with the layout. Idempotent; cheap enough for
/// every place/refresh (a handful of tool messages).
pub fn syncTips(self: *PaneSidebar) void {
    const tip = self.tipEnsure() orelse return;
    const hwnd = self.hwnd;
    // How many rows and tiles got a tip because they are in view (T1878):
    // a scrolled-away row has none. Logged ahead of the counts.
    var in_view: usize = 0;
    const live = self.mode != .hidden;
    const l = self.currentLayout();
    const n = if (live) @min(l.count, self.entries.items.len) else 0;
    // Drop the tools of rows and heads that are gone.
    if (self.tip_items > n) for (n..self.tip_items) |i| {
        delTool(tip, hwnd, toolItem(i));
        delTool(tip, hwnd, toolButton(i));
        delTool(tip, hwnd, toolClose(i));
        delTool(tip, hwnd, toolRowRename(i));
    };
    const nh = if (live) l.head_count else 0;
    if (self.tip_heads > nh) for (nh..self.tip_heads) |k| {
        delTool(tip, hwnd, toolHead(k));
        delTool(tip, hwnd, toolHeadClose(k));
        delTool(tip, hwnd, toolHeadAdd(k));
        delTool(tip, hwnd, toolHeadRename(k));
    };
    self.tip_heads = nh;
    // The search field (T1877, Mac's `.toolTip` and "Clear search"):
    // the field's tip stops short of the clear button, so the two
    // never claim the same point.
    if (live and l.search.width() > 0) {
        var field = l.search;
        if (l.search_text) {
            field.right = l.search_clear.left;
            addTool(tip, hwnd, tool_search_clear, l.search_clear, tip_search_clear);
        } else delTool(tip, hwnd, tool_search_clear);
        addTool(tip, hwnd, tool_search, field, tip_search);
    } else {
        delTool(tip, hwnd, tool_search);
        delTool(tip, hwnd, tool_search_clear);
    }
    // The rail's + (T2324, T2407), while its slot is in view: "New pane" in
    // Panes, "New window" in all windows.
    const rail_add = if (live) scroll_mod.visible(&l, l.rail_add) else pane_sidebar.Rect{};
    const rail_tip = switch (add_rules.railAdd(self.all_windows)) {
        .new_window => tip_add,
        .new_pane => tip_new_pane,
    };
    if (rail_add.height() > 0) addTool(tip, hwnd, tool_rail_add, rail_add, rail_tip) else delTool(tip, hwnd, tool_rail_add);
    if (!live) {
        delTool(tip, hwnd, tool_toggle);
        delTool(tip, hwnd, tool_scope);
        delTool(tip, hwnd, tool_add);
    } else {
        addTool(tip, hwnd, tool_toggle, l.toggle, self.toggleTipText());
        const rows = l.mode == .expanded;
        if (rows) {
            if (l.scope.width() > 0) addTool(tip, hwnd, tool_scope, l.scope, if (self.all_windows) tip_scope_off else tip_scope_on) else delTool(tip, hwnd, tool_scope);
            addTool(tip, hwnd, tool_add, l.add, tip_add);
        } else {
            delTool(tip, hwnd, tool_scope);
            delTool(tip, hwnd, tool_add);
        }
        for (l.heads[0..nh], 0..) |hd, k| {
            const own = hd.index < self.groups.items.len and self.groups.items[hd.index].own;
            const drags = self.all_windows and rows;
            const text = if (self.isUngroupedHead(hd))
                tip_head_ungrouped
            else if (hd.kind == .project)
                (if (drags) tip_head_project_drag else tip_head_project)
            else if (own)
                (if (drags) tip_head_this_drag else tip_head_this)
            else if (drags) tip_head_other_drag else tip_head_other;
            // Only the part of a head in view tips (T1878).
            const v = scroll_mod.visible(&l, hd.rect);
            if (v.height() > 0) addTool(tip, hwnd, toolHead(k), v, text) else delTool(tip, hwnd, toolHead(k));
            const x = if (rows) scroll_mod.visible(&l, l.headClose(k, self.scale)) else pane_sidebar.Rect{};
            if (x.height() > 0) {
                addTool(tip, hwnd, toolHeadClose(k), x, self.headCloseTip(k, hd));
            } else delTool(tip, hwnd, toolHeadClose(k));
            const a = if (rows) scroll_mod.visible(&l, l.headAdd(k, self.scale)) else pane_sidebar.Rect{};
            if (a.height() > 0) {
                addTool(tip, hwnd, toolHeadAdd(k), a, self.headAddTip(k, hd));
            } else delTool(tip, hwnd, toolHeadAdd(k));
            const pr = if (rows) scroll_mod.visible(&l, l.headRename(k, self.scale)) else pane_sidebar.Rect{};
            if (pr.height() > 0) {
                addTool(tip, hwnd, toolHeadRename(k), pr, if (self.isUngroupedHead(hd)) tip_rename_ungrouped else if (hd.kind == .project) tip_rename_group else tip_rename_window);
            } else delTool(tip, hwnd, toolHeadRename(k));
        }
        for (self.entries.items[0..n], 0..) |e, i| {
            if (!l.shown(i) or scroll_mod.visible(&l, l.items[i]).height() <= 0) {
                // Folded away, or scrolled out of view (T1878): no
                // row on screen, so no tip.
                delTool(tip, hwnd, toolItem(i));
                delTool(tip, hwnd, toolButton(i));
                delTool(tip, hwnd, toolClose(i));
                delTool(tip, hwnd, toolRowRename(i));
                continue;
            }
            if (rows) {
                // Only this window's stashed rows can swap (T1845).
                const row_tip = if (e.section != .stashed) tip_focus else if (e.own) tip_restore_row else tip_restore;
                addTool(tip, hwnd, toolItem(i), scroll_mod.visible(&l, l.items[i]), row_tip);
                in_view += 1;
                const btn_tip = if (e.section == .stashed) tip_restore_btn else tip_stash_btn;
                const b = scroll_mod.visible(&l, l.rowButton(i, self.scale));
                if (b.height() > 0) addTool(tip, hwnd, toolButton(i), b, btn_tip) else delTool(tip, hwnd, toolButton(i));
                const x = scroll_mod.visible(&l, l.rowClose(i, self.scale));
                if (x.height() > 0) addTool(tip, hwnd, toolClose(i), x, tip_close) else delTool(tip, hwnd, toolClose(i));
                const pr = scroll_mod.visible(&l, l.rowRename(i, self.scale));
                if (pr.height() > 0) addTool(tip, hwnd, toolRowRename(i), pr, tip_rename_pane) else delTool(tip, hwnd, toolRowRename(i));
            } else {
                // Another window's tile names its window too (Mac: "in
                // the mini rail ... the hover label names the window").
                var named: [tips.tip_cap]u16 = undefined;
                const len = if (self.tileGroup(i)) |g|
                    self.windowTileTip(g, &self.tip_text[i])
                else
                    tips.tileTip(&self.tip_text[i], self.tileTitle(e, &named), e.section);
                addTool(tip, hwnd, toolItem(i), scroll_mod.visible(&l, l.items[i]), self.tip_text[i][0..len :0]);
                in_view += 1;
                delTool(tip, hwnd, toolButton(i));
                delTool(tip, hwnd, toolClose(i));
            }
        }
    }
    self.tip_items = n;
    // The line keeps its two-surface shape (`view=<rail>,<card>`,
    // `rail=<n>`): the hover-open card was the second surface until
    // T2289, and the scripts read the line as it was. The toggle's
    // tip text rides at the end, so a script can tell a disabled
    // rail button from an enabled one.
    var full: [300]u8 = undefined;
    const toggle8 = if (self.mode == .expanded) tips.toggleTip(true, true) else tips.toggleTip(false, self.can_expand);
    const counts = std.fmt.bufPrint(&full, " view={d},0 rail={d} toggle=\"{s}\"", .{ in_view, if (live) n + 1 else 0, toggle8 }) catch "";
    self.logTips(counts);
}

/// The tooltip set, once per CHANGE, for the acceptance script: tools are
/// windows of comctl32's that a background desktop can never show, so what is
/// scored is that every tile, row and the toggle got one.
pub fn logTips(self: *PaneSidebar, counts: []const u8) void {
    // The first tile's text, so the script can check it names the pane. Part
    // of what is compared: the same counts in another mode is another set.
    var first: [tips.tip_cap * 3]u8 = undefined;
    var first_len: usize = 0;
    if (self.mode == .mini and self.tip_items > 0) {
        const t = std.mem.sliceTo(&self.tip_text[0], 0);
        first_len = std.unicode.utf16LeToUtf8(&first, t) catch 0;
        for (first[0..first_len]) |*ch| if (ch.* == 0x0A) {
            ch.* = '|';
        };
    }
    var buf: [tips.tip_cap * 3 + 256]u8 = undefined;
    const line = std.fmt.bufPrint(&buf, "{s} mode={s} tile0={s}", .{ counts, @tagName(self.mode), first[0..first_len] }) catch counts;
    const key = line[0..@min(line.len, self.tip_log.len)];
    if (key.len == self.tip_log_len and std.mem.eql(u8, self.tip_log[0..self.tip_log_len], key)) return;
    @memcpy(self.tip_log[0..key.len], key);
    self.tip_log_len = key.len;
    log.debug("pane sidebar tips{s}", .{line});
}

/// A window tile's tip (T2445, Mac `PaneSidebarWindowTile.help`): the
/// window's full title - `<project>: <name>` too, since the rail has no group
/// headers to say the project.
pub fn windowTileTip(self: *const PaneSidebar, g: Group, out: *[tips.tip_cap]u16) usize {
    _ = self;
    var nb: [name_cap]u8 = undefined;
    const name = groupName(g.window, g.tab, &nb);
    // Whole, then cut to fit: the last unit is the terminator.
    var cut = @min(name.len, name_cap);
    while (cut > 0 and cut < name.len and name[cut] & 0xC0 == 0x80) cut -= 1;
    var wide: [name_cap]u16 = undefined;
    const all = std.unicode.utf8ToUtf16Le(&wide, name[0..cut]) catch 0;
    const n = @min(all, tips.tip_cap - 1);
    @memcpy(out[0..n], wide[0..n]);
    out[n] = 0;
    return n;
}

/// A rail tile's tip title: the pane's, and for another window's pane also
/// " \u{2014} <window>".
pub fn tileTitle(self: *const PaneSidebar, e: Entry, buf: *[tips.tip_cap]u16) []const u16 {
    if (e.own or e.group >= self.groups.items.len) return e.title;
    const label = self.groups.items[e.group].label;
    const sep = std.unicode.utf8ToUtf16LeStringLiteral(" \u{2014} ");
    var n: usize = 0;
    for ([_][]const u16{ e.title, sep, label }) |part| {
        const take = @min(part.len, buf.len - n);
        @memcpy(buf[n .. n + take], part[0..take]);
        n += take;
    }
    return buf[0..n];
}

/// `alt`: Alt was down on the click (Mac's Option-click swap, T1845).
pub fn activate(self: *PaneSidebar, hit: pane_sidebar.Hit, alt: bool) void {
    switch (hit) {
        .none => {},
        // A disabled rail toggle (a window too narrow for the panel) takes
        // the click and does nothing, as Mac's `.disabled` button does.
        .toggle => if (self.toggleEnabled()) self.window.setPaneSidebarExpanded(self.mode != .expanded, if (self.mode == .expanded) "header button" else "rail button"),
        .scope => self.toggleScope(),
        // The header's + (T2323): Ctrl+Shift+N from this window.
        .add => self.window.app.newWindowFromSidebar(self.window, null),
        .search => self.focusSearch(),
        .search_clear => {
            log.info("pane sidebar search cleared by button", .{});
            self.searchEdited(self.search.clear());
        },
        .item => |i| {
            if (i >= self.entries.items.len) return;
            // A window's rail tile raises its window (T2445, Mac
            // `PaneSidebarWindowTile`), selected here at once while it
            // comes forward; this window's own does nothing more.
            if (self.tileGroup(i)) |g| return self.raiseTile(g);
            const e = self.entries.items[i];
            switch (row_menu.clickVerb(e.section, e.own, alt)) {
                .focus, .restore => self.window.paneSidebarActivate(e.pane),
                .exchange => self.window.paneSidebarExchange(e.pane),
                .reveal => self.focusForeign(e),
            }
        },
        .item_button => |i| {
            if (i >= self.entries.items.len) return;
            const e = self.entries.items[i];
            // Only this window's rows have one (`rowOffersStash`).
            if (row_menu.rowOffersStash(e.own)) self.window.paneSidebarToggleStash(e.pane);
        },
        // The x (T2280, T2298): close the pane, in this window or another,
        // asking nothing and taking no focus. That can close this very
        // window (its last pane), so nothing here is touched after.
        .item_close => |i| {
            if (i >= self.entries.items.len) return;
            const e = self.entries.items[i];
            const w = self.rowWindow(e) orelse return;
            return w.paneSidebarCloseNow(e.pane);
        },
        .head, .head_fold => |k| self.activateHead(k, std.meta.activeTag(hit) == .head_fold),
        .head_close => |k| self.closeHead(k),
        .head_add => |k| self.addFromHead(k),
        // The pencils (T2339): the name turns into a field.
        .item_rename => |i| self.beginRenamePane(i),
        .head_rename => |k| self.beginRenameHead(k),
        // The rail's + follows the scope (T2324, T2407): this window's
        // header's own + in Panes, the panel header's in all windows.
        .rail_add => switch (add_rules.railAdd(self.all_windows)) {
            .new_window => self.window.app.newWindowFromSidebar(self.window, null),
            .new_pane => if (self.groups.items.len > 0) self.addPaneIn(self.groups.items[0]),
        },
    }
}

/// The all-windows switch (T1829). The scope itself persists (T2564, Mac
/// `PaneSidebarShowsAllWindows`); its search and folds do not. Each look
/// starts from the default folds (T1924): this window open, every other
/// folded. Project folds survive a round trip, as Mac's do.
pub fn toggleScope(self: *PaneSidebar) void {
    // Started before the switch, so the paint the refresh below brings is
    // already the transition's first frame rather than the new list.
    self.startTransition(self.snapshot(.{ .scope = !self.all_windows }));
    // The list the field sat in is going: what was typed is kept (T2339).
    if (self.rename != null) self.endRename(true, "scope");
    // One switch for every window (T2336). On folds every window to its row,
    // this one included (T2408, Mac 7e2d0a9da); off, the search belongs to the scope (Mac clears
    // the filter with it): the field is gone, so its query and its caret go
    // too - and so do the window folds the user flipped.
    _ = PaneSidebar.shared.setAllWindows(!self.all_windows);
    PaneSidebar.remembered.all_windows = PaneSidebar.shared.all_windows;
    saveRemembered(self.alloc);
    self.published();
    self.hover = .none;
    self.syncHoverTint();
    self.signature = 0;
    if (!self.all_windows) {
        if (self.search_focus) self.releaseSearchFocus();
    }
    log.info("pane sidebar scope all_windows={}", .{self.all_windows});
    self.refresh();
    self.takeScroll();
}
