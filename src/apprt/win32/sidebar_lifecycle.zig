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
const sidebar_menus = @import("sidebar_menus.zig");
const sidebar_wndproc = @import("sidebar_wndproc.zig");
const pane_roster = @import("pane_roster.zig");

const Allocator = PaneSidebar.Allocator;
const CLASS_NAME = PaneSidebar.CLASS_NAME;
const log = PaneSidebar.log;
const wndProc = PaneSidebar.wndProc;

/// sidebar's WM_MOUSELEAVE takes effect n ms late. A posted hover on a window
/// the real cursor is not over is answered by a leave within a frame, so the
/// pane tint it gives fades in and straight back out; the on-screen film
/// (scripts\hover-tint-fade-onscreen.ps1) needs the tint held long enough to
/// photograph the whole fade in, and then the whole fade out. 0: no knob.
pub fn debugLeaveDelayMs() u32 {
    if (comptime builtin.mode != .Debug) return 0;
    const raw = std.process.getEnvVarOwned(std.heap.page_allocator, "GHOZTTY_DEBUG_SIDEBAR_LEAVE_DELAY_MS") catch return 0;
    defer std.heap.page_allocator.free(raw);
    const ms = std.fmt.parseInt(u32, std.mem.trim(u8, raw, " \t\r\n"), 10) catch return 0;
    return @min(ms, 10_000);
}

/// Tooltip tool ids: the toggle, then one per item, then one per row button.
pub const tool_toggle: usize = 0;
pub fn toolItem(i: usize) usize {
    return 1 + i;
}
pub fn toolButton(i: usize) usize {
    return 1 + pane_sidebar.max_items + i;
}
pub fn toolHead(k: usize) usize {
    return 1 + 2 * pane_sidebar.max_items + k;
}
pub const tool_scope: usize = 1 + 2 * pane_sidebar.max_items + pane_sidebar.max_heads;
pub const tool_search: usize = tool_scope + 1;
pub const tool_search_clear: usize = tool_scope + 2;
/// A row's hover x (T2280), after every fixed tool.
pub fn toolClose(i: usize) usize {
    return tool_search_clear + 1 + i;
}
/// A header's hover x (T2298), after the rows'.
pub fn toolHeadClose(k: usize) usize {
    return toolClose(pane_sidebar.max_items) + k;
}
/// A header's hover + (T2323), after the x's; then the header's +.
pub fn toolHeadAdd(k: usize) usize {
    return toolHeadClose(pane_sidebar.max_heads) + k;
}
pub const tool_add: usize = toolHeadAdd(pane_sidebar.max_heads);
/// The rail's + in this window's header slot (T2324).
pub const tool_rail_add: usize = tool_add + 1;
/// A row's hover pencil (T2339), then a header's.
pub fn toolRowRename(i: usize) usize {
    return tool_rail_add + 1 + i;
}
pub fn toolHeadRename(k: usize) usize {
    return toolRowRename(pane_sidebar.max_items) + k;
}

/// Read the persisted defaults into `PaneSidebar.remembered`, once per process, and
/// start the sidebar as `macos-pane-sidebar` says. Called by `Window.init`
/// before it seeds a window from them, so a restored window starts as
/// configured too (Mac `applicationWillFinishLaunching`).
pub fn loadRemembered(alloc: std.mem.Allocator, start: configpkg.Config.MacPaneSidebar) void {
    if (PaneSidebar.remembered_loaded) return;
    if (sidebar_prefs.load(alloc)) |p| PaneSidebar.remembered = p;
    PaneSidebar.start_state = .init(PaneSidebar.remembered);
    PaneSidebar.remembered_loaded = true;
    _ = applyStart(start);
    // The scope (T2564, Mac 8aefd0c91): all windows unless the user last left
    // it off - every window folded, no search, as turning it on does.
    // Single-window mode always lists every workspace (T4554).
    const launch_all = @import("pane_sidebar_scope.zig").shownScope(PaneSidebar.remembered.all_windows, @import("window_mode.zig").isSingle());
    PaneSidebar.shared.launchScope(launch_all);
    log.info("pane sidebar scope at launch all_windows={}", .{launch_all});
    // The all-windows list's order (T2337), kept with the PaneSidebar.shared state.
    if (window_order.load(alloc)) |text| {
        defer alloc.free(text);
        var keys: [window_order.max_keys][]const u8 = undefined;
        const n = window_order.parse(text, &keys);
        _ = PaneSidebar.shared.setWindowOrder(alloc, keys[0..n]);
    }
}

/// Write `PaneSidebar.remembered` back - with the user's own flags, never a forced
/// start's (T2588). Best-effort, like every chrome preference.
pub fn saveRemembered(alloc: std.mem.Allocator) void {
    sidebar_prefs.save(alloc, PaneSidebar.start_state.toSave(PaneSidebar.remembered));
}

/// Start the sidebar as `macos-pane-sidebar` says (T2588, Mac
/// `PaneSidebarSharedState.applyStart`): at launch, and on a config change
/// only when the value changed, so a reload never undoes the user's toggles.
/// True when the flags every window draws moved; windows then catch up.
pub fn applyStart(start: configpkg.Config.MacPaneSidebar) bool {
    // Before the first window there is nothing to start: `loadRemembered`
    // applies the config it opens with.
    if (!PaneSidebar.remembered_loaded) return false;
    const s = std.meta.stringToEnum(sidebar_prefs.Start, @tagName(start)) orelse .remember;
    const moved = PaneSidebar.start_state.apply(&PaneSidebar.remembered, s);
    log.info("pane sidebar start={s} moved={} expanded={} hidden={}", .{ @tagName(s), moved, PaneSidebar.remembered.expanded, PaneSidebar.remembered.hidden });
    return moved;
}

/// The user set the expanded and hidden flags (a toggle, a hide or show, an
/// edge drag across the rail): theirs, so the ones that changed are kept.
pub fn userSetFlags(alloc: std.mem.Allocator, expanded: bool, hidden: bool) void {
    PaneSidebar.start_state.userSet(&PaneSidebar.remembered, expanded, hidden);
    saveRemembered(alloc);
}

var class_registered: bool = false;

pub fn registerOne(hinstance: ?w32.HINSTANCE, name: [*:0]const u16) bool {
    const wc = w32.WNDCLASSEXW{
        .cbSize = @sizeOf(w32.WNDCLASSEXW),
        // CS_HREDRAW | CS_VREDRAW (design system §5c): the panel's rule and
        // the cards are drawn against the window's own bounds.
        .style = w32.CS_HREDRAW | w32.CS_VREDRAW,
        .lpfnWndProc = &wndProc,
        .cbClsExtra = 0,
        .cbWndExtra = 0,
        .hInstance = hinstance,
        .hIcon = null,
        .hCursor = w32.LoadCursorW(null, w32.IDC_ARROW),
        .hbrBackground = null, // every pixel painted in WM_PAINT
        .lpszMenuName = null,
        .lpszClassName = name,
        .hIconSm = null,
    };
    if (w32.RegisterClassExW(&wc) == 0) {
        log.warn("pane sidebar class registration failed", .{});
        return false;
    }
    return true;
}

pub fn registerClass(hinstance: ?w32.HINSTANCE) void {
    if (!class_registered) class_registered = registerOne(hinstance, CLASS_NAME);
}

/// Create the sidebar as a hidden child of `parent`. Null when the window
/// cannot be created: the window then lays its grid out without a column,
/// which is the pre-T1828 world rather than a crash.
pub fn create(alloc: Allocator, window: *Window, parent: w32.HWND) ?*PaneSidebar {
    const hinstance = w32.GetModuleHandleW(null);
    registerClass(hinstance);
    if (!class_registered) return null;
    const self = alloc.create(PaneSidebar) catch return null;
    const hwnd = w32.CreateWindowExW(
        0,
        CLASS_NAME,
        std.unicode.utf8ToUtf16LeStringLiteral(""),
        w32.WS_CHILD | w32.WS_CLIPSIBLINGS,
        0,
        0,
        0,
        0,
        parent,
        null,
        hinstance,
        null,
    ) orelse {
        alloc.destroy(self);
        return null;
    };
    self.* = .{ .hwnd = hwnd, .window = window, .alloc = alloc, .comp = child_comp.Host.init(hwnd, "pane sidebar") };
    _ = w32.SetWindowLongPtrW(hwnd, w32.GWLP_USERDATA, @bitCast(@intFromPtr(self)));
    // A new window's sidebar is the one every window shows (T2336).
    self.takeShared();
    return self;
}

// -------------------------------------------------------------------------
// The state every window shares (T2336)
// -------------------------------------------------------------------------

/// Draw the PaneSidebar.shared state from now on: copy it into this sidebar.
pub fn takeShared(self: *PaneSidebar) void {
    // Always every workspace in single-window mode, which has no scope button (T4554).
    self.all_windows = @import("pane_sidebar_scope.zig").shownScope(PaneSidebar.shared.all_windows, @import("window_mode.zig").isSingle());
    self.search = PaneSidebar.shared.search;
    shared_mod.copySet(self.alloc, &self.unfolded, &PaneSidebar.shared.unfolded);
    shared_mod.copySet(self.alloc, &self.folded_this, &PaneSidebar.shared.folded_this);
    shared_mod.copySet(self.alloc, &self.folded_projects, &PaneSidebar.shared.folded_projects);
    self.seen_gen = PaneSidebar.shared.gen;
}

/// This sidebar's window was just activated (Mac `catchUp`, from
/// `windowDidBecomeKey`): take whatever another window changed meanwhile,
/// show this window's own selection again, and take up the all-windows
/// list's scroll where the last list scrolled left it. Cheap when nothing
/// changed.
pub fn catchUp(self: *PaneSidebar) void {
    const behind = shared_mod.needsCatchUp(self.seen_gen, &PaneSidebar.shared);
    const clicked = self.clicked != null or self.clicked_window != null;
    self.clicked = null;
    self.clicked_window = null;
    if (behind) {
        const scope_was = self.all_windows;
        self.takeShared();
        if (self.search_focus and !self.searchShown()) self.releaseSearchFocus();
        if (scope_was != self.all_windows) {
            self.hover = .none;
            self.syncHoverTint();
        }
        log.info("pane sidebar catch up window={d} all_windows={} search={d} unfolded={d} folded_this={d} projects={d} gen={d}", .{
            if (self.window.hwnd) |h| @intFromPtr(h) else 0,
            self.all_windows,
            self.search.len,
            self.unfolded.count(),
            self.folded_this.count(),
            self.folded_projects.count(),
            self.seen_gen,
        });
    }
    if (self.roster_stale) log.info("pane sidebar roster caught up window={d}", .{
        if (self.window.hwnd) |h| @intFromPtr(h) else 0,
    });
    if (behind or clicked) {
        self.signature = 0;
        self.refresh();
    } else if (self.roster_stale) {
        // The hash still decides whether anything repaints.
        self.refresh();
    }
    self.takeScroll();
}

/// A change made here is the PaneSidebar.shared one: take it back as this sidebar's own
/// copy so this window does not count itself behind.
pub fn published(self: *PaneSidebar) void {
    self.takeShared();
}

/// The all-windows list appears or its window is activated: scroll to where
/// the last list scrolled in this layout (Mac `PaneSidebarScrollSync`). Never
/// called mid-scroll, so nothing moves under the pointer.
pub fn takeScroll(self: *PaneSidebar) void {
    if (!self.all_windows or self.mode == .hidden) return;
    const want = PaneSidebar.shared.scrollFor(shared_mod.Surface.of(self.mode == .expanded)) orelse return;
    if (want == self.scroll) return;
    self.scrollTo(want);
    log.info("pane sidebar scroll synced window={d} offset={d}", .{ if (self.window.hwnd) |h| @intFromPtr(h) else 0, self.scroll });
}

/// The shared window moves to another workspace (T4606, single-window mode):
/// this sidebar stays on show and belongs to `to` from now on, as Mac's sidebar
/// belongs to the window and not to a workspace. Before T4606 the surrendering
/// workspace destroyed it and the adopter built a new one, so the left nav
/// vanished and came back on every switch. What it held of the workspace that
/// left (a drag, a rename, the hover tint, a clicked row, a press, its roster)
/// is let go here. The roster is re-read at the adopter's first sync, and the
/// desk slice is repainted at its first desk paint. Its HWND, composition tree,
/// fonts and card stay.
pub fn handOver(self: *PaneSidebar, to: *Window) void {
    // These still answer to the workspace that left: its panes and titles.
    self.finishItemDrag();
    self.drag = null;
    self.paint_lifted = null;
    self.reorders.dropAll();
    self.settle_comp = false;
    self.reorder_comp_all = false;
    if (self.rename != null) self.endRename(false, "workspace switch");
    // The adopter's layout puts the caret on its own focused pane; handing
    // it to the leaving workspace's pane here would be wrong.
    self.search_focus = false;
    self.hover = .none;
    self.syncHoverTint();
    self.pressed = .none;
    self.edge = null;
    self.thumb_drag = null;
    self.clicked = null;
    self.clicked_window = null;
    self.revealed = null;
    const from = self.window;
    self.window = to;
    // The next sync reads `to`'s roster and repaints, whatever it hashes to.
    self.signature = 0;
    self.roster_stale = true;
    // `to` counts its desk generations from its own start: any value it
    // paints next is new to this column.
    self.last_desk_gen = std.math.maxInt(u32);
    // The card material too (T4640): `to` keeps its desk across a park, so
    // its generation can equal the one this card was composited over.
    self.card.desk_gen = std.math.maxInt(u32);
    log.info("pane sidebar handed over window={d} from={s} to={s}", .{
        if (to.hwnd) |h| @intFromPtr(h) else 0,
        from.ipc_name orelse "?",
        to.ipc_name orelse "?",
    });
}

pub fn destroy(self: *PaneSidebar) void {
    // A drag cut short by the window closing still gives the folds back.
    self.finishItemDrag();
    // Let go of the tint this sidebar handed out (T2278).
    self.hover = .none;
    self.syncHoverTint();
    // The composition tree goes while its window is still there (T2765):
    // layers first, then the target and the devices.
    self.sheens.dropAll();
    self.reorders.dropAll();
    self.comp_fill.deinit();
    self.list_layers.drop();
    self.comp.deinit();
    for (self.rim_cache.drain()) |s| s.value.destroy();
    // Clear the back-pointer FIRST: DestroyWindow delivers messages
    // synchronously and they must not find a half-dead object.
    _ = w32.SetWindowLongPtrW(self.hwnd, w32.GWLP_USERDATA, 0);
    if (self.tip) |t| _ = w32.DestroyWindow(t);
    _ = w32.DestroyWindow(self.hwnd);
    self.clearEntries();
    self.entries.deinit(self.alloc);
    self.clearGroups();
    self.groups.deinit(self.alloc);
    self.lines.deinit(self.alloc);
    self.unfolded.deinit(self.alloc);
    self.folded_this.deinit(self.alloc);
    self.folded_projects.deinit(self.alloc);
    if (self.xfade) |*v| v.deinit();
    self.xfade = null;
    if (self.column) |*v| v.deinit();
    self.column = null;
    self.card.release();
    self.releaseFonts();
    self.alloc.destroy(self);
}

pub fn fromHwnd(hwnd: w32.HWND) ?*PaneSidebar {
    const v = w32.GetWindowLongPtrW(hwnd, w32.GWLP_USERDATA);
    if (v == 0) return null;
    return @ptrFromInt(@as(usize, @bitCast(v)));
}
