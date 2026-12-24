const Window = @import("Window.zig");

const std = @import("std");
const builtin = @import("builtin");
const apprt = @import("../../apprt.zig");
const input = @import("../../input.zig");
const App = @import("App.zig");
const brush_cache = @import("brush_cache.zig");
const occlusion = @import("occlusion.zig");
const pace_cap = @import("../../renderer/pace.zig");
const remote_session = @import("remote_session.zig");
const CoreApp = @import("../../App.zig");
const MachineChooser = @import("MachineChooser.zig");
const ActivityMonitor = @import("ActivityMonitor.zig");
const activity_borrow = @import("activity_borrow.zig");
const activity_machines = @import("activity_machines.zig");
const ConfirmDialog = @import("ConfirmDialog.zig");
const RenameDialog = @import("RenameDialog.zig");
const BannerDialog = @import("BannerDialog.zig");
const BannerOverlay = @import("BannerOverlay.zig").BannerOverlay;
const resize_paint = @import("resize_paint.zig");
const resize_prelayout = @import("resize_prelayout.zig");
const grip_frame_hold = @import("grip_frame_hold.zig");
const size_burst = @import("size_burst.zig");
const resize_burst = @import("resize_burst.zig");
const resize_content = @import("resize_content.zig");
const Surface = @import("Surface.zig");
const WindowPresenter = @import("WindowPresenter.zig");
const gl_window_presenter = @import("../../renderer/gl_window_presenter.zig");
const gl_comp_present = @import("../../renderer/gl_comp_present.zig");
const present_stamps = @import("../../renderer/present_stamps.zig");
const pane_move_trace = @import("pane_move_trace.zig");
const window_chord = @import("window_chord.zig");
const paint_probe = @import("paint_probe.zig");
const PaneView = @import("PaneView.zig");
const CloseUndo = @import("CloseUndo.zig");
const MoveUndo = @import("MoveUndo.zig");
const ViewerPane = @import("ViewerPane.zig");
const viewer_comp = @import("viewer_comp.zig");
const ViewerNavBar = @import("ViewerNavBar.zig");
const viewer_accel = @import("viewer_accel.zig");
const crash_auto_send = @import("crash_auto_send.zig");
const tooltip_window = @import("tooltip_window.zig");
const viewer_content = @import("viewer_content.zig");
const SplitTree = @import("../../datastruct/split_tree.zig").SplitTree;
const pane_pool_rules = @import("pane_pool.zig");
const pane_stash = @import("pane_stash.zig");
const pane_tabs = @import("pane_tabs.zig");
const pane_sidebar = @import("pane_sidebar.zig");
const pane_sidebar_add = @import("pane_sidebar_add.zig");
const sidebar_order = @import("pane_sidebar_order.zig");
const sidebar_shared = @import("pane_sidebar_shared.zig");
const PaneSidebar = @import("PaneSidebar.zig");
const window_title_owner = @import("window_title_owner.zig");
const relay_manifest = @import("relay_manifest.zig");
const held_title = @import("held_title.zig");
const PaneGrabHandle = @import("PaneGrabHandle.zig");
const pane_grab_handle = @import("pane_grab_handle.zig");
const terminal = @import("../../terminal/main.zig");
const tcp_dial = @import("../../remote/tcp_dial.zig");
const relay_dial = @import("../../remote/relay_dial.zig");
const restart_manager = @import("restart_manager.zig");
const exit_reason = @import("exit_reason.zig");
const remote_connection = @import("../../remote/connection.zig");
const relay_signin = @import("../../remote/relay_signin.zig");
const RemoteReconnect = @import("RemoteReconnect.zig");
const w32 = @import("win32.zig");
const FrameClock = @import("FrameClock.zig");
const frame_clock = @import("frame_clock.zig");
const DarkMode = @import("DarkMode.zig");
const HeroCarousel = @import("HeroCarousel.zig");
const hero_math = @import("hero_math.zig");
const hero_snap_schedule = @import("hero_snap_schedule.zig");
const build_config = @import("../../build_config.zig");
const dim_math = @import("dim_math.zig");
const bell_math = @import("bell_math.zig");
const activity_attention_rule = @import("activity_attention.zig");
const chrome_alpha = @import("chrome_alpha.zig");
const opacity_mode = @import("opacity_mode.zig");
const blur_backdrop = @import("blur_backdrop.zig");
const chrome_comp = @import("chrome_comp.zig");
const paint_clip = @import("paint_clip.zig");
const blade_rides_mod = @import("blade_rides.zig");
const split_geometry = @import("split_geometry.zig");
const gutter_bar = @import("gutter_bar.zig");
const pane_elevation = @import("pane_elevation.zig");
const shadow_layer = @import("shadow_layer.zig");
const comp_tree = @import("../../renderer/comp_tree.zig");
const pane_stack_grid = @import("pane_stack_grid.zig");
const paint_memo = @import("paint_memo.zig");
const pane_stack_layout = @import("pane_stack_layout.zig");
const pane_stack_strip = @import("pane_stack_strip.zig");
const strip_uia = @import("strip_uia.zig");
const strip_uia_provider = @import("strip_uia_provider.zig");
const pane_stack_slide = @import("pane_stack_slide.zig");
const sidebar_transition = @import("pane_sidebar_transition.zig");
const glide_landing_timer = @import("glide_landing_timer.zig");
const strip_face = @import("strip_face.zig");
const trace_ring = @import("trace_ring.zig");
const resize_trace = @import("resize_trace.zig");
const drag_hold = @import("drag_hold.zig");
const vacated_headers = @import("vacated_headers.zig");
const StripFace = @import("StripFace.zig").StripFace;
const strip_face_popup = @import("StripFace.zig");
const pane_stack_state = @import("pane_stack_state.zig");
const busy_light = @import("busy_light.zig");
const strip_label = @import("strip_label.zig");
const strip_label_memo = @import("strip_label_memo.zig");
const window_active = @import("window_active.zig");
const activation_trace = @import("activation_trace.zig");
const PaneDesk = @import("PaneDesk.zig");
const comp_overlay = @import("../../renderer/comp_overlay.zig");
const desk_palette = @import("desk_palette.zig");
const desk_fade = @import("desk_fade.zig");
const chrome_glass = @import("chrome_glass.zig");
const rearrange_header = @import("rearrange_header.zig");
const pane_header_tabs = @import("pane_header_tabs.zig");
const header_drop_slot = @import("header_drop_slot.zig");
const dashed_well_dc = @import("dashed_well_dc.zig");
const pane_header_menu = @import("pane_header_menu.zig");
const pane_minimize = @import("pane_minimize.zig");
const pane_drop = @import("pane_drop.zig");
const pane_gap = @import("pane_gap.zig");
const pane_layout = @import("pane_layout.zig");
const workspace_host = @import("workspace_host.zig");
const pane_relocate = @import("pane_relocate.zig");
const inherit_cwd = @import("inherit_cwd.zig");
const drop_highlight = @import("drop_highlight.zig");
const DropHighlight = @import("DropHighlight.zig");
const PaneDragGhost = @import("PaneDragGhost.zig");
const pane_drag_ghost = @import("pane_drag_ghost.zig");
const fullscreen_exit = @import("fullscreen_exit.zig");
const FullscreenExit = @import("FullscreenExit.zig").FullscreenExit;
const split_resize = @import("split_resize.zig");
const split_ratio_shadow = @import("split_ratio_shadow.zig");
const stack_drag = @import("stack_drag.zig");
const drag_perf = @import("drag_perf.zig");
const stall_probe = @import("stall_probe.zig");
const comp_drag = @import("comp_drag.zig");
const CompDragThread = @import("CompDragThread.zig");
const commit_coherence = @import("commit_coherence.zig");
const lab_plant = @import("lab_plant.zig");
const tab_strip = @import("tab_strip_layout.zig");
const caption_layout = @import("caption_layout.zig");
const frame_size = @import("frame_size.zig");
const icon_button = @import("icon_button.zig");
const icon_paint = @import("icon_button_paint.zig");
const sidebar_symbol_dc = @import("sidebar_symbol_dc.zig");
const type_ramp = @import("type_ramp.zig");
const remote_pill = @import("remote_pill.zig");
const session_disconnect = @import("session_disconnect.zig");
const tab_shape = @import("tab_shape.zig");
const color_math = @import("color_math.zig");
const chrome_theme = @import("chrome_theme.zig");
const system_colors = @import("system_colors.zig");
const tab_color = @import("tab_color.zig");
const utf16_text = @import("utf16_text.zig");
const title_font = @import("title_font.zig");
const title_spinner = @import("title_spinner.zig");
const tab_title_width = @import("tab_title_width.zig");
const window_memory = @import("window_memory.zig");
const window_placement = @import("window_placement.zig");
const pane_id = @import("../ipc/pane_id.zig");
const ProcessTree = @import("ProcessTree.zig");
const host_defaults = @import("host_defaults.zig");
const machine_cache = @import("machine_cache.zig");
const commands = @import("commands.zig");
const menu_bar = @import("menu_bar.zig");
const shell_menu = @import("shell_menu.zig");
const new_tab_shell = @import("new_tab_shell.zig");
const settings_controls = @import("settings_controls.zig");
const update_badge = @import("update_badge.zig");
const agent_upgrade = @import("agent_upgrade.zig");
const menu_label = @import("menu_label.zig");
const overlay_zorder = @import("overlay_zorder.zig");
const background_zorder = @import("background_zorder.zig");
const chrome_fanout = @import("chrome_fanout.zig");
const tab_tooltip = @import("tab_tooltip.zig");
const internal_os = @import("../../os/main.zig");
const window_chrome_theme = @import("window_chrome_theme.zig");
const window_geometry = @import("window_geometry.zig");
const window_pane_sidebar = @import("window_pane_sidebar.zig");
const window_tab_open = @import("window_tab_open.zig");
const window_tab_close = @import("window_tab_close.zig");
const window_drop_targets = @import("window_drop_targets.zig");
const window_rearrange_drag = @import("window_rearrange_drag.zig");
const window_drop_commit = @import("window_drop_commit.zig");
const window_pane_handoff = @import("window_pane_handoff.zig");
const window_hero = @import("window_hero.zig");
const window_layout = @import("window_layout.zig");
const window_overlays = @import("window_overlays.zig");
const window_strip_faces = @import("window_strip_faces.zig");
const window_card_regions = @import("window_card_regions.zig");
const window_stack_state = @import("window_stack_state.zig");
const window_stack_slide = @import("window_stack_slide.zig");
const window_gutters_strips = @import("window_gutters_strips.zig");
const window_desk_paint = @import("window_desk_paint.zig");
const window_gutter_input = @import("window_gutter_input.zig");
const window_divider_drag = @import("window_divider_drag.zig");
const window_split_actions = @import("window_split_actions.zig");
const window_titles = @import("window_titles.zig");
const window_caption = @import("window_caption.zig");
const window_tab_bar_paint = @import("window_tab_bar_paint.zig");
const window_sizing = @import("window_sizing.zig");
const window_resize = @import("window_resize.zig");
const window_tab_bar_input = @import("window_tab_bar_input.zig");
const window_tips_rename = @import("window_tips_rename.zig");
const window_close = @import("window_close.zig");
const window_wndproc = @import("window_wndproc.zig");
const window_broadcast = @import("window_broadcast.zig");

const HEADER_SLOT_TIMER_ID = Window.HEADER_SLOT_TIMER_ID;
const MAX_DRAG_NODES = Window.MAX_DRAG_NODES;
const PaneSlot = Window.PaneSlot;
const RearrangeHover = Window.RearrangeHover;
const log = Window.log;

/// A click on a pane header (T4273, Mac `PaneHeaderCommands.focus`): the pane
/// becomes the tab's active one NOW - so the focused header's lift and the
/// caret's pane agree on the very next paint - and the keyboard focus follows
/// out of the WndProc (T48), as every other pane click's does.
pub fn paneHeaderFocus(self: *Window, view: *PaneView) void {
    if (self.tab_count == 0) return;
    const tab = self.active_tab;
    if (self.tab_active_pane[tab] != view) {
        self.tab_active_pane[tab] = view;
        self.refreshTabTitle(tab);
        // A tab behind another (T4304): focusing it puts it on show.
        self.showFocusedPane(tab);
        self.repaintRearrangeHeaders();
    }
    if (view.hwnd()) |h| App.deferSetFocus(h);
}

/// Is the active tab in hero mode, so a pane header's maximize restores
/// (T4540, Mac `paneHeaderInHero`)? Only the hero pane wears a header there
/// (T4542), so in hero every header is the hero pane's.
pub fn paneHeaderInHero(self: *const Window) bool {
    return self.tab_count > 0 and self.tab_hero_active[self.active_tab];
}

/// The pane header's maximize/restore (T4540, Mac `toggleHeroMode(target:)`):
/// in the grid, hero mode on `view` - whichever pane is focused, since hero
/// seeds its selection from the focused pane, so this one is focused first;
/// in hero, back to the layout. The ... menu's Hero Mode takes the same path.
pub fn paneHeaderToggleHero(self: *Window, view: *PaneView) void {
    const restoring = self.paneHeaderInHero();
    if (!restoring) self.paneHeaderFocus(view);
    self.toggleHeroMode();
    log.info("pane header maximize hero={}", .{self.paneHeaderInHero()});
}

/// The pane header's close button (T4273, Mac `closeSurface`): closes the
/// pane exactly as Ctrl+Shift+W does - a terminal asks first when something is
/// running, and a window's last pane closes the window. A terminal goes
/// through its core's `close_surface` (which owns the confirm); a viewer has
/// no core and takes the viewer chord's arm. May free `view` and the window.
pub fn paneHeaderClose(self: *Window, view: *PaneView) void {
    log.info("pane header close", .{});
    switch (view.kind) {
        .terminal => |s| {
            if (!s.core_surface_ready) return self.closeSplitPane(view);
            _ = s.core_surface.performBindingAction(.{ .close_surface = {} }) catch |err| {
                log.warn("pane header close failed err={}", .{err});
            };
        },
        .viewer => _ = self.performViewerBindingAction(view, .{ .close_surface = {} }),
    }
}

/// `view`'s pane header as laid out now, or null when it wears none (zoomed
/// out of sight, hero mode, too small). The same slots the hit test walks.
pub fn paneHeaderLayoutOf(self: *Window, view: *PaneView) ?rearrange_header.Layout {
    if (self.headerStyle() == null or self.tab_count == 0) return null;
    if (self.tab_hero_active[self.active_tab]) {
        // Hero mode (T4542): only the hero pane wears one.
        const slot = self.heroPaneSlot() orelse return null;
        return if (slot.view == view) self.paneHeaderLayout(view, slot.rect) else null;
    }
    const tree = self.tab_trees[self.active_tab];
    if (tree.zoomed) |zoomed_handle| {
        var it = tree.iterator();
        while (it.next()) |entry| {
            if (entry.handle != zoomed_handle or entry.view != view) continue;
            return self.paneHeaderLayout(view, self.gridRect());
        }
        return null;
    }
    var slots: [MAX_DRAG_NODES]PaneSlot = undefined;
    const n = self.collectPaneSlots(&slots);
    for (slots[0..n]) |slot| if (slot.view == view) return self.paneHeaderLayout(view, slot.rect);
    return null;
}

/// How many panes share `view`'s place as tabs (T4304): 1 when none do.
pub fn paneTabCount(self: *Window, view: *PaneView) usize {
    const tab = self.findTabIndex(view) orelse return 1;
    var buf: [pane_tabs.max_tabs]*PaneView = undefined;
    return pane_tabs.tabsOf(self.tab_trees[tab], view, &buf).len;
}

/// What the ... menu needs to know about `view` (T4280).
pub fn paneHeaderMenuFacts(self: *Window, view: *PaneView) pane_header_menu.Facts {
    var f: pane_header_menu.Facts = .{
        .kind = if (view.viewer() != null) .viewer else .terminal,
        // The panes sharing its place (T4304): Move Tab to Own Pane, Close
        // Tab, and Stash always enabled on a tab.
        .tabs = self.paneTabCount(view),
        // Only a pane at an end of its row's run can be a blade (T4281);
        // elsewhere the row shows disabled, as Mac's does.
        .can_minimize = self.paneCanMinimize(view),
        .can_pop_out = self.paneSidebarCanPopOut(view),
        .has_sidebar = !self.is_quick_terminal,
        .can_stash = self.paneSidebarCanStash(view),
    };
    if (view.surface()) |s| {
        f.has_banner = s.banner_text != null;
        f.banner_shown = s.banner_shown;
    }
    if (view.viewer()) |v| {
        f.has_page = v.mode.isLivePage() and v.location != null;
        f.has_file = v.revealFile() != null;
        f.has_address = if (v.location) |l| l.len > 0 else false;
    }
    return f;
}

/// The pane header's ... menu (T4280, Mac `PaneHeaderCommands.menu`): opened
/// by the ... button (under it, `at` null) or by a right-click on the band
/// (at the pointer, client coords). Every row runs an existing command on
/// `view`, labelled with the chord the live config gives its action.
///
/// The menu's modal loop pumps messages, so the pane can close under it: it
/// is asked about again before the choice runs. A choice may free the pane
/// and the window; nothing touches `self` after `runPaneHeaderCommand`.
pub fn openPaneHeaderMenu(self: *Window, view: *PaneView, at: ?pane_drop.Point) void {
    if (self.menu_open) return;
    const hwnd = self.hwnd orelse return;
    var items_buf: [pane_header_menu.max_items]pane_header_menu.Item = undefined;
    const items = pane_header_menu.build(self.paneHeaderMenuFacts(view), &items_buf);

    const popup = w32.CreatePopupMenu() orelse return;
    defer _ = w32.DestroyMenu(popup);
    for (items) |item| switch (item) {
        .separator => _ = w32.AppendMenuW(popup, w32.MF_SEPARATOR, 0, null),
        .cmd => |c| {
            var accel: [64]u8 = undefined;
            const accel_len = if (c.action) |a|
                if (menu_label.accelTrigger(&self.app.config.keybind.set, a)) |t| menu_label.formatTrigger(t, &accel) else 0
            else
                0;
            var text_buf: [128]u8 = undefined;
            const text = pane_header_menu.label(&text_buf, c.title, accel[0..accel_len]);
            var wbuf: [128]u16 = undefined;
            const wn = std.unicode.utf8ToUtf16Le(wbuf[0 .. wbuf.len - 1], text) catch continue;
            wbuf[wn] = 0;
            var flags: u32 = w32.MF_STRING;
            if (!c.enabled) flags |= w32.MF_GRAYED;
            _ = w32.AppendMenuW(popup, flags, @intFromEnum(c.id), @ptrCast(&wbuf));
        },
    };

    // Under the ... (its bottom-left, the way a menu button drops), else at
    // the pointer.
    var pt: w32.POINT = if (at) |p| .{ .x = p.x, .y = p.y } else blk: {
        const l = self.paneHeaderLayoutOf(view) orelse break :blk .{ .x = 0, .y = 0 };
        const b = l.more orelse l.button;
        break :blk .{ .x = b.left, .y = b.bottom };
    };
    _ = w32.ClientToScreen(hwnd, &pt);
    log.info("pane header menu open pane={s} via={s} items={d}", .{ view.paneId(), if (at == null) "button" else "right-click", items.len });

    self.menu_open = true;
    const cmd = w32.TrackPopupMenuEx(
        popup,
        w32.TPM_LEFTALIGN | w32.TPM_TOPALIGN | w32.TPM_RETURNCMD | w32.TPM_RIGHTBUTTON,
        pt.x,
        pt.y,
        hwnd,
        null,
    );
    self.menu_open = false;

    const id = std.meta.intToEnum(pane_header_menu.Id, @as(usize, @intCast(@max(cmd, 0)))) catch return; // 0 = dismissed
    // Still here, and still a row the menu offered enabled?
    if (self.findTabIndex(view) == null) return;
    const chosen = pane_header_menu.find(items, id) orelse return;
    if (!chosen.enabled) return;
    log.info("pane header menu choice={s} pane={s}", .{ @tagName(id), view.paneId() });
    self.runPaneHeaderCommand(view, chosen);
}

/// Run one ... menu row on `view` (T4280). The binding rows go through the
/// pane exactly as their chord would - a terminal's core, a viewer's chord
/// arm - so the menu and the keyboard cannot drift. May free the pane and
/// the window.
pub fn runPaneHeaderCommand(self: *Window, view: *PaneView, c: pane_header_menu.Cmd) void {
    const alloc = self.app.core_app.alloc;
    switch (c.id) {
        .rename, .banner, .split_left, .split_up, .clear, .close => {
            if (c.id == .close) return self.paneHeaderClose(view);
            const action = c.action orelse return;
            // A split splits the window's ACTIVE pane (`newSplit`), not the
            // surface that asked: make this pane the active one first, as
            // Mac's `splitPane(pane)` splits the header's own pane.
            if (c.id == .split_left or c.id == .split_up) self.paneHeaderFocus(view);
            switch (view.kind) {
                .terminal => |s| {
                    if (!s.core_surface_ready) return;
                    _ = s.core_surface.performBindingAction(action) catch |err| {
                        log.warn("pane header menu {s} failed err={}", .{ @tagName(c.id), err });
                    };
                },
                .viewer => _ = self.performViewerBindingAction(view, action),
            }
        },
        .toggle_banner => if (view.surface()) |s| s.toggleBannerShown(),
        .color => if (view.surface()) |s| s.pickBackgroundColor(),
        // Hero mode seeds its selection from the focused pane: focus this one
        // first, so the tile on show is the pane the menu was opened on (Mac
        // `toggleHeroMode(target:)`).
        .hero => self.paneHeaderToggleHero(view),
        .pop_out => self.popOutPane(view),
        .stash => self.stashPane(view) catch |err| {
            log.warn("pane header menu stash failed err={}", .{err});
        },
        .copy_id => ViewerPane.clipboardWriteText(alloc, view.paneId()),
        .open_browser => if (view.viewer()) |v| {
            // A website opens at its address; a local HTML page opens its
            // file, which the shell hands to the default browser.
            const target = if (v.mode == .web) v.location else v.revealFile();
            if (target) |t| v.shellOpen(alloc, t);
        },
        .reveal => if (view.viewer()) |v| v.revealFileInExplorer(),
        .copy_address => if (view.viewer()) |v| if (v.location) |l| ViewerPane.clipboardWriteText(alloc, l),
        .minimize => _ = self.minimizePane(view),
        .untab => self.untabPane(view),
    }
}

/// Whether `view` can be minimized into a blade from its header (T4281, Mac
/// `canMinimizePane`): it is on show in its row, with something else on show
/// beside it (anywhere in the run since T4577).
pub fn paneCanMinimize(self: *Window, view: *PaneView) bool {
    if (self.tab_count == 0 or self.tab_hero_active[self.active_tab]) return false;
    if (self.tab_trees[self.active_tab].zoomed != null) return false;
    var grid = self.stackGrid() orelse return false;
    defer grid.deinit();
    return pane_minimize.minimizingInGrid(grid.result.dividers.items, grid.result.stack_handles.items, pane_stack_grid.viewId(view)) != null;
}

/// Minimize `view` into a blade where it stands (T4281, Mac `minimizePane`;
/// T4577, Mac 9bc4487641): at its row's edge from an end of the run, between
/// its neighbours from the middle - a restack like a gutter drag's, so the
/// fold glides the same way - and the caret, if it was there, moves to the
/// nearest pane still on show. False when the pane is the last on show (the
/// double-click then only focuses).
pub fn minimizePane(self: *Window, view: *PaneView) bool {
    if (!self.paneCanMinimize(view)) return false;
    var grid = self.stackGrid() orelse return false;
    defer grid.deinit();
    const id = pane_stack_grid.viewId(view);
    const m = pane_minimize.minimizingInGrid(grid.result.dividers.items, grid.result.stack_handles.items, id) orelse return false;
    const state = self.stackState();
    state.restack(m.row, m.change, 1) catch |err| {
        log.warn("pane minimize failed err={}", .{err});
        return false;
    };
    const tab = self.active_tab;
    // The caret leaves the blade BEFORE the layout notes focus: a focused
    // pane is brought on show (`noteFocus`), which would undo the fold.
    if (self.tab_active_pane[tab] == view) {
        if (pane_minimize.focusAfter(state, m, id)) |next_id| {
            var it = self.tab_trees[tab].iterator();
            while (it.next()) |entry| {
                if (pane_stack_grid.viewId(entry.view) != next_id) continue;
                self.tab_active_pane[tab] = entry.view;
                self.refreshTabTitle(tab);
                // Unconditionally: a double-click's first press queued the
                // blade's own SetFocus (`paneHeaderFocus`), not yet performed,
                // and this one lands after it. The deferred focus only ever
                // forwards within a foreground window (T48).
                if (entry.view.hwnd()) |h| App.deferSetFocus(h);
                break;
            }
        }
    }
    const at = m.change.minimize;
    const side: []const u8 = if (at == m.row.run.lo) "leading" else if (at == m.row.run.hi) "trailing" else "middle";
    log.info("pane header minimize pane={s} side={s}", .{ view.paneId(), side });
    self.layoutSplits();
    self.repaintRearrangeHeaders();
    self.app.markLayoutDirty();
    return true;
}

/// A terminal's directory for its pane header's dim part (T4273, Mac
/// `PaneHeaderText.secondary`): `~` for home, as the sidebar abbreviates it.
pub fn paneHeaderDirectory(view: *PaneView, buf: []u8) ?[]const u8 {
    const s = view.surface() orelse return null;
    const pwd = s.pwd orelse return null;
    return abbreviateHome(pwd, buf);
}

/// `path` with the user's home shown as `~` (Mac `abbreviatingHome`).
pub fn abbreviateHome(path: []const u8, buf: []u8) []const u8 {
    var home_buf: [512]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&home_buf);
    const home: ?[]const u8 = std.process.getEnvVarOwned(fba.allocator(), "USERPROFILE") catch null;
    return pane_sidebar.abbreviatePath(path, home, buf);
}

/// What a pane header says (T4273/T4275, Mac `PaneHeaderText`).
pub const PaneHeaderText = struct {
    title: []const u8,
    /// Null when there is none, or it only repeats the title.
    dim: ?[]const u8,
    /// A live page's icon (premultiplied DIB), else null for the kind glyph.
    favicon: ?w32.HANDLE = null,
    favicon_px: i32 = 0,
};

/// A pane header's title, dim part and icon. A terminal: its strip name and
/// directory. A viewer (T4275): a live page's own `<title>` and the host or
/// file beside it, its favicon; a template page's file and folder.
pub fn paneHeaderText(self: *Window, view: *PaneView, label_buf: []u8, dir_buf: []u8) PaneHeaderText {
    const label = self.paneStripLabel(view, label_buf);
    const v = view.viewer() orelse return .{
        .title = label,
        .dim = rearrange_header.secondary(label, paneHeaderDirectory(view, dir_buf)),
    };
    const kind: rearrange_header.ViewerKind = switch (v.mode) {
        .web => .web,
        .html => .html,
        .diff => .diff,
        .markdown, .code, .image => .document,
    };
    const page_title = v.pageTitle();
    const title = rearrange_header.viewerTitle(kind, page_title, label);
    const folder: ?[]const u8 = if (v.file_path) |fp|
        (if (rearrange_header.folderOf(fp)) |f| abbreviateHome(f, dir_buf) else null)
    else
        null;
    const raw = rearrange_header.viewerSecondary(kind, v.location, v.file_path, folder, page_title != null);
    const live = kind.isLive() and v.favicon != null;
    return .{
        .title = title,
        .dim = rearrange_header.secondary(title, raw),
        .favicon = if (live) v.favicon else null,
        .favicon_px = if (live) v.favicon_px else 0,
    };
}

/// One key for everything a header shows, for `header_text_painted`.
pub fn paneHeaderKey(text: PaneHeaderText, buf: []u8) []const u8 {
    return std.fmt.bufPrint(buf, "{s}\x1f{s}\x1f{x}", .{
        text.title[0..@min(text.title.len, 400)],
        if (text.dim) |d| d[0..@min(d.len, 400)] else "",
        if (text.favicon) |f| @intFromPtr(f) else 0,
    }) catch text.title;
}

/// The header of `view` was just painted saying `text`. A viewer's change is
/// logged once per change - pane-header.ps1's oracle (T4275), since owner-
/// painted chrome on the test desktop cannot be screenshotted.
pub fn recordPaneHeaderText(self: *Window, view: *PaneView, text: PaneHeaderText) void {
    var key_buf: [1024]u8 = undefined;
    const key = paneHeaderKey(text, &key_buf);
    if (self.header_text_painted.shows(@intFromPtr(view), key)) return;
    self.header_text_painted.record(@intFromPtr(view), key);
    if (view.viewer()) |v| log.info("pane header viewer pane={s} title=\"{s}\" dim=\"{s}\" icon={s}", .{
        v.paneId(),
        text.title,
        text.dim orelse "",
        if (text.favicon != null) "favicon" else "glyph",
    });
}

/// A pane's header may read differently now (a retitle, a page's `<title>` or
/// icon, T4275): repaint the headers on the next coalesced sidebar sync, and
/// only when this one would actually change.
pub fn notePaneHeaderStale(self: *Window, view: *PaneView) void {
    if (self.headerStyle() != .pane) return;
    if (view.hwnd()) |h| if (w32.IsWindowVisible(h) == 0) return;
    var label_buf: [512]u8 = undefined;
    var dir_buf: [512]u8 = undefined;
    var key_buf: [1024]u8 = undefined;
    const key = paneHeaderKey(self.paneHeaderText(view, &label_buf, &dir_buf), &key_buf);
    if (self.header_text_painted.shows(@intFromPtr(view), key)) return;
    self.pane_header_stale = true;
    self.scheduleSidebarSync();
}

/// A viewer's page retitled itself or changed its icon (T4275).
pub fn onPaneHeaderChanged(self: *Window, view: *PaneView) void {
    const tab_idx = self.findTabIndex(view) orelse return;
    if (tab_idx != self.active_tab) return;
    self.notePaneHeaderStale(view);
}

/// The favicon, `px` square, centred in the glyph's box. False when it could
/// not be drawn, so the caller falls back to the glyph.
pub fn paintPaneHeaderFavicon(hdc: w32.HDC, box: rearrange_header.Rect, dib: w32.HANDLE, px: i32) bool {
    if (px <= 0) return false;
    const mem = w32.CreateCompatibleDC(hdc) orelse return false;
    defer _ = w32.DeleteDC(mem);
    const old = w32.SelectObject(mem, dib);
    defer _ = w32.SelectObject(mem, old);
    const x = box.left + @divTrunc(box.width() - px, 2);
    const y = box.top + @divTrunc((box.bottom - box.top) - px, 2);
    return w32.AlphaBlend(hdc, x, y, px, px, mem, 0, 0, px, px, .{}) != 0;
}

/// Ink for a disabled chrome control: secondary text taken halfway back to the
/// band it sits on. Mac's `.tertiary` in the one place this app needs one.
pub fn disabledInk(pal: chrome_theme.Palette) color_math.Rgb {
    return .{
        .r = @intCast((@as(u16, pal.text_secondary.r) + pal.bar.r) / 2),
        .g = @intCast((@as(u16, pal.text_secondary.g) + pal.bar.g) / 2),
        .b = @intCast((@as(u16, pal.text_secondary.b) + pal.bar.b) / 2),
    };
}

/// Which pane header (if any) the client point `(x, y)` is inside, and which
/// part of it — the same `layout` the paint and placement passes used.
pub fn hitTestRearrangeHeader(self: *Window, x: i32, y: i32) ?RearrangeHover {
    if (self.headerStyle() == null) return null;
    if (self.tab_count == 0) return null;
    if (self.tab_hero_active[self.active_tab]) {
        // Hero mode (T4542): the hero pane's header, in its slot.
        const slot = self.heroPaneSlot() orelse return null;
        return self.hitTestRearrangeLeaf(slot.view, slot.rect, x, y);
    }
    const tree = self.tab_trees[self.active_tab];
    const rect = self.gridRect();
    if (tree.zoomed) |zoomed_handle| {
        var it = tree.iterator();
        while (it.next()) |entry| {
            if (entry.handle != zoomed_handle) continue;
            return self.hitTestRearrangeLeaf(entry.view, rect, x, y);
        }
        return null;
    }
    var slots: [MAX_DRAG_NODES]PaneSlot = undefined;
    const n = self.collectPaneSlots(&slots);
    for (slots[0..n]) |slot| {
        const r = slot.rect;
        if (x < r.left or x >= r.right or y < r.top or y >= r.bottom) continue;
        return self.hitTestRearrangeLeaf(slot.view, slot.rect, x, y);
    }
    return null;
}

pub fn hitTestRearrangeLeaf(self: *Window, view: *PaneView, slot: w32.RECT, x: i32, y: i32) ?RearrangeHover {
    const l = self.paneHeaderLayout(view, slot) orelse return null;
    const hit = rearrange_header.hitTest(l, x, y);
    if (hit == .none) return null;
    // A tabbed header (T4304): the strip sits on the band's drag surface,
    // and a point on a tab is that tab's.
    if (hit == .drag) {
        var ht: HeaderTabs = .{};
        self.paneHeaderTabs(view, l, &ht);
        if (pane_header_tabs.hitTest(ht.tabs[0..ht.n], x, y)) |th|
            return .{ .view = view, .part = if (th.close) .tab_close else .tab, .tab = ht.views[th.index] };
    }
    return .{ .view = view, .part = hit };
}

/// A tabbed header's strip (T4304, Mac `PaneHeaderTabStrip`): the panes
/// sharing a place, in tab order, and where each one's tab lies. Empty when
/// the place holds one pane - its header reads as a title.
pub const HeaderTabs = struct {
    views: [pane_header_tabs.max_tabs]*PaneView = undefined,
    tabs: [pane_header_tabs.max_tabs]pane_header_tabs.Tab = undefined,
    n: usize = 0,
};

/// Lay out `view`'s place's tabs in its header `l`, into `out`. The ONE
/// answer the paint and the hit test share, so a tab drawn is the tab hit.
pub fn paneHeaderTabs(self: *Window, view: *PaneView, l: rearrange_header.Layout, out: *HeaderTabs) void {
    out.n = 0;
    if (self.headerStyle() != .pane or self.tab_count == 0) return;
    if (!pane_tabs.inGroup(view)) return;
    var buf: [pane_tabs.max_tabs]*PaneView = undefined;
    const ms = pane_tabs.tabsOf(self.tab_trees[self.active_tab], view, &buf);
    if (ms.len < 2) return;
    const n = @min(ms.len, pane_header_tabs.max_tabs);
    var title_px: [pane_header_tabs.max_tabs]i32 = undefined;
    for (ms[0..n], 0..) |m, i| title_px[i] = self.measureHeaderTabTitle(m);
    const strip = rearrange_header.tabStrip(l, self.rearrangeMetrics());
    const laid = pane_header_tabs.layout(
        pane_header_tabs.Metrics.forScale(self.scale),
        .{ .left = strip.left, .top = strip.top, .right = strip.right, .bottom = strip.bottom },
        title_px[0..n],
        &out.tabs,
    );
    for (ms[0..laid.len], 0..) |m, i| out.views[i] = m;
    out.n = laid.len;
}

/// The width of `view`'s header title in the header's font (T4304): a tab's
/// content width. 0 when there is no window or font to measure with.
pub fn measureHeaderTabTitle(self: *Window, view: *PaneView) i32 {
    const hwnd = self.hwnd orelse return 0;
    const font = self.tab_font orelse return 0;
    var label_buf: [512]u8 = undefined;
    var dir_buf: [512]u8 = undefined;
    const title = self.paneHeaderText(view, &label_buf, &dir_buf).title;
    var wide: [256]u16 = undefined;
    const n = std.unicode.utf8ToUtf16Le(&wide, title[0..@min(title.len, 255)]) catch return 0;
    if (n == 0) return 0;
    const hdc = w32.GetDC(hwnd) orelse return 0;
    defer _ = w32.ReleaseDC(hwnd, hdc);
    const old = w32.SelectObject(hdc, font);
    defer _ = w32.SelectObject(hdc, old);
    var size: w32.SIZE = undefined;
    if (w32.GetTextExtentPoint32W(hdc, &wide, @intCast(n), &size) == 0) return 0;
    return size.cx;
}

/// A drop slot in one pane header (T4315, Mac `PaneHeaderTabSlot`): where a
/// dragged pane would become a tab, the tabs sliding aside for it.
pub const HeaderSlot = struct {
    /// The pane the header is painted for. Compared, never dereferenced
    /// before it is found again among the panes on show, so a pane closed
    /// since costs nothing.
    place: *PaneView,
    /// The pane being dragged: the slot's glyph and title are its. Alive for
    /// as long as the slot is - every drag's end clears every window's slots.
    dragged: *PaneView,
    /// The index among the place's tabs it is open (or closing) at.
    index: usize,
    anim: header_drop_slot.Anim,
    /// Going back to nothing; dropped when it gets there.
    closing: bool = false,
    /// Its arrival at the current index has been logged (the acceptance
    /// script's oracle: where the slot and the first tab came to rest).
    settled: bool = false,
};

pub fn slotNowMs() u64 {
    return @intCast(@max(std.time.milliTimestamp(), 0));
}

/// The tabs of the place `view` is on show in, where they REST, into `out`
/// (client coordinates), and the strip they run in: what a slot in its header
/// slides. A lone place's title is its one tab (`header_drop_slot.loneTab`).
/// Null when `view` wears no header on screen now.
pub fn headerRestTabs(self: *Window, view: *PaneView, out: []header_drop_slot.Rect) ?HeaderRest {
    const l = self.paneHeaderLayoutOf(view) orelse return null;
    return self.headerRestTabsIn(view, l, out);
}

pub const HeaderRest = struct { strip: header_drop_slot.Rect, n: usize };

/// `headerRestTabs` for a header already laid out as `l`.
pub fn headerRestTabsIn(self: *Window, view: *PaneView, l: rearrange_header.Layout, out: []header_drop_slot.Rect) ?HeaderRest {
    const st = rearrange_header.tabStrip(l, self.rearrangeMetrics());
    const strip: header_drop_slot.Rect = .{ .left = st.left, .top = st.top, .right = st.right, .bottom = st.bottom };
    var ht: HeaderTabs = .{};
    self.paneHeaderTabs(view, l, &ht);
    if (ht.n == 0) {
        if (out.len == 0) return null;
        out[0] = header_drop_slot.loneTab(pane_header_tabs.Metrics.forScale(self.scale), strip, self.measureHeaderTabTitle(view));
        return .{ .strip = strip, .n = 1 };
    }
    const n = @min(ht.n, out.len);
    for (ht.tabs[0..n], 0..) |t, i| out[i] = t.box;
    return .{ .strip = strip, .n = n };
}

/// The pane on show whose header stands for `pane`'s place: `pane` itself,
/// or the tab of its group the header is painted for.
pub fn headerShownFor(self: *Window, pane: *PaneView) ?*PaneView {
    if (self.tab_count == 0) return null;
    var slots: [MAX_DRAG_NODES]PaneSlot = undefined;
    const n = self.collectPaneSlots(&slots);
    for (slots[0..n]) |slot| if (slot.view == pane) return pane;
    for (slots[0..n]) |slot| if (pane_tabs.sameGroup(slot.view, pane)) return slot.view;
    return null;
}

/// Open, move or close this window's header drop slot (T4315): open in the
/// header of `place`'s place, at `index` among its tabs, for `dragged`; null
/// closes whatever is open. Called on every drag move, so a slot already
/// going where it is sent is left alone.
pub fn noteHeaderSlot(self: *Window, place: ?*PaneView, index: usize, dragged: *PaneView) void {
    const now = slotNowMs();
    const m = pane_header_tabs.Metrics.forScale(self.scale);
    const shown: ?*PaneView = if (place) |p| self.headerShownFor(p) else null;
    var rest: [header_drop_slot.max_tabs]header_drop_slot.Rect = undefined;
    var changed = false;
    // Every slot not in that header closes: one slot per header, and the
    // pointer is in one header at a time.
    for (&self.header_slots) |*e| {
        const s = if (e.*) |*s| s else continue;
        if (shown != null and s.place == shown.?) continue;
        if (s.closing) continue;
        const r = self.headerRestTabs(s.place, &rest) orelse {
            e.* = null;
            changed = true;
            continue;
        };
        s.anim.retarget(header_drop_slot.closedLayout(rest[0..r.n], s.index), now);
        s.closing = true;
        changed = true;
    }
    if (shown) |sv| open: {
        const r = self.headerRestTabs(sv, &rest) orelse break :open;
        const title_px = self.measureHeaderTabTitle(dragged);
        const open = header_drop_slot.openLayout(m, r.strip, rest[0..r.n], index, header_drop_slot.slotWidth(m, title_px));
        for (&self.header_slots) |*e| {
            const s = if (e.*) |*s| s else continue;
            if (s.place != sv) continue;
            if (s.index != index or s.closing) {
                changed = true;
                s.settled = false;
            }
            s.anim.retarget(open, now);
            s.index = index;
            s.closing = false;
            s.dragged = dragged;
            break :open;
        }
        // A new slot: in a free entry, else in place of the other one, which
        // was only closing.
        const at: usize = if (self.header_slots[0] == null) 0 else if (self.header_slots[1] == null) 1 else (if (self.header_slots[0].?.closing) 0 else 1);
        self.header_slots[at] = .{
            .place = sv,
            .dragged = dragged,
            .index = index,
            .anim = header_drop_slot.Anim.opening(header_drop_slot.closedLayout(rest[0..r.n], index), open, now),
        };
        log.info("pane header slot opens pane={s} index={} tabs={} width={}", .{ sv.paneId(), index, r.n, open.slot.width() });
        changed = true;
    }
    if (changed) self.armHeaderSlotClock();
}

pub fn armHeaderSlotClock(self: *Window) void {
    const h = self.hwnd orelse return;
    _ = w32.SetTimer(h, HEADER_SLOT_TIMER_ID, header_drop_slot.frame_ms, null);
    self.repaintRearrangeHeaders();
}

/// One frame of the header slots' motion: repaint, drop a slot that has
/// closed, and stop the clock once nothing moves.
pub fn headerSlotTick(self: *Window) void {
    const now = slotNowMs();
    var moving = false;
    for (&self.header_slots) |*e| {
        const s = if (e.*) |*s| s else continue;
        if (!s.anim.done(now)) {
            moving = true;
        } else if (s.closing) {
            log.info("pane header slot closed index={}", .{s.index});
            e.* = null;
        } else if (!s.settled) {
            s.settled = true;
            const st = s.anim.to;
            const t0 = if (st.n > 0) st.tabs[0] else st.slot;
            log.info("pane header slot settled index={} tabs={} slot_left={} slot_right={} slot_top={} slot_bottom={} first_tab_left={} first_tab_right={}", .{
                s.index,                st.n,
                st.slot.left,           st.slot.right,
                st.slot.top,            st.slot.bottom,
                t0.left,                t0.right,
            });
        }
    }
    if (!moving) if (self.hwnd) |h| {
        _ = w32.KillTimer(h, HEADER_SLOT_TIMER_ID);
    };
    self.repaintRearrangeHeaders();
}

/// Every slot gone at once: the drag that opened them ended (the drop lays
/// the place out anew; a cancel leaves the tabs where they rest).
pub fn clearHeaderSlots(self: *Window) void {
    if (self.header_slots[0] == null and self.header_slots[1] == null) return;
    self.header_slots = .{ null, null };
    if (self.hwnd) |h| _ = w32.KillTimer(h, HEADER_SLOT_TIMER_ID);
    self.repaintRearrangeHeaders();
}

/// The slot open (or closing) in `view`'s header, drawn where it is now:
/// `ht` becomes the place's tabs where the slot has slid them - a lone
/// place's title as a tab - and `out` the whole strip. Null, and `ht`
/// untouched, when there is none.
pub fn headerSlotTabs(self: *Window, view: *PaneView, ht: *HeaderTabs, out: *header_drop_slot.Strip) ?*const HeaderSlot {
    for (&self.header_slots) |*e| {
        const s = if (e.*) |*s| s else continue;
        if (s.place != view) continue;
        out.* = s.anim.at(slotNowMs());
        const want: usize = if (ht.n == 0) 1 else ht.n;
        if (out.n != want) return null;
        if (ht.n == 0) ht.views[0] = view;
        const m = pane_header_tabs.Metrics.forScale(self.scale);
        for (out.tabs[0..out.n], 0..) |box, i| ht.tabs[i] = pane_header_tabs.tabParts(m, box);
        ht.n = out.n;
        return s;
    }
    return null;
}

/// The dashed slot itself (T4315, Mac `PaneHeaderTabSlot`): an accent wash
/// at 12% under a dashed accent outline, the tab's pill shape, with the
/// dragged pane's glyph and title in secondary ink at 75% - the tab the
/// pane will be, laid out as one, so the drop moves nothing else.
pub fn paintHeaderSlot(
    self: *Window,
    hdc: w32.HDC,
    dragged: *PaneView,
    box: header_drop_slot.Rect,
    pal: chrome_theme.Palette,
    band_rgb: color_math.Rgb,
) void {
    if (box.width() <= 0) return;
    const m = pane_header_tabs.Metrics.forScale(self.scale);
    const t = pane_header_tabs.tabParts(m, box);
    const stroke = color_math.mix(band_rgb, pal.accent, header_drop_slot.stroke_mix);
    dashed_well_dc.paint(self.app.core_app.alloc, hdc, .{ .left = t.pill.left, .top = t.pill.top, .right = t.pill.right, .bottom = t.pill.bottom }, .{
        .w = 0,
        .h = 0,
        .radius = @floatFromInt(m.radius),
        .line = header_drop_slot.line_dip * self.scale,
        .on = header_drop_slot.dash_on_dip * self.scale,
        .off = header_drop_slot.dash_off_dip * self.scale,
    }, w32.RGB(stroke.r, stroke.g, stroke.b), w32.RGB(pal.accent.r, pal.accent.g, pal.accent.b), header_drop_slot.fill_alpha);

    const ink = color_math.mix(band_rgb, pal.text_secondary, header_drop_slot.content_opacity);
    const ink_ref = w32.RGB(ink.r, ink.g, ink.b);
    var label_buf: [512]u8 = undefined;
    var dir_buf: [512]u8 = undefined;
    const text = self.paneHeaderText(dragged, &label_buf, &dir_buf);
    if (!t.glyph.isEmpty()) {
        const gbox: rearrange_header.Rect = .{ .left = t.glyph.left, .top = t.glyph.top, .right = t.glyph.right, .bottom = t.glyph.bottom };
        if (!(text.favicon != null and paintPaneHeaderFavicon(hdc, gbox, text.favicon.?, text.favicon_px)))
            sidebar_symbol_dc.paint(
                hdc,
                .{ .left = gbox.left, .top = gbox.top, .right = gbox.right, .bottom = gbox.bottom },
                PaneSidebar.headerSymbol(dragged),
                14,
                self.scale,
                ink_ref,
            );
    }
    if (t.title.width() > 0) {
        var wbuf: [256]u16 = undefined;
        const wlen = std.unicode.utf8ToUtf16Le(&wbuf, text.title[0..@min(text.title.len, 255)]) catch 0;
        if (wlen > 0) {
            const old_font = if (self.tab_font) |f| w32.SelectObject(hdc, f) else null;
            defer if (old_font) |f| {
                _ = w32.SelectObject(hdc, f);
            };
            const old_mode = w32.SetBkMode(hdc, w32.TRANSPARENT);
            defer _ = w32.SetBkMode(hdc, old_mode);
            const old_color = w32.SetTextColor(hdc, ink_ref);
            defer _ = w32.SetTextColor(hdc, old_color);
            var tr: w32.RECT = .{ .left = t.title.left, .top = t.title.top, .right = t.title.right, .bottom = t.title.bottom };
            _ = w32.DrawTextW(hdc, &wbuf, @intCast(wlen), &tr, w32.DT_LEFT | w32.DT_VCENTER | w32.DT_SINGLELINE | w32.DT_END_ELLIPSIS | w32.DT_NOPREFIX);
        }
    }
}

/// A click on a tab (T4304, Mac `PaneHeaderCommands.tabClicked`): it goes
/// on show with the caret - a focus change, not an edit, so nothing else
/// moves. A click on the tab already on show only focuses it.
pub fn paneHeaderTabClicked(self: *Window, tab_view: *PaneView) void {
    log.info("pane header tab click pane={s} hidden={}", .{ tab_view.paneId(), pane_tabs.isInactive(tab_view) });
    self.paneHeaderFocus(tab_view);
}

/// Step the tabs of `from`'s place by `delta`, wrapping (T4304,
/// Ctrl+Shift+[ / ], Mac `stepTab`): from the pane the key came from. False
/// - nothing done, the key left to the window's tabs - when that pane's
/// place holds one pane.
pub fn stepPaneTab(self: *Window, from: *PaneView, delta: isize) bool {
    const tab = self.findTabIndex(from) orelse return false;
    if (tab != self.active_tab) return false;
    const next = pane_tabs.step(self.tab_trees[tab], from, delta) orelse return false;
    log.info("pane tab step delta={} to pane={s}", .{ delta, next.paneId() });
    self.paneHeaderFocus(next);
    return true;
}

/// "Move Tab to Own Pane" (T4304, Mac `untabPane`): `pane` leaves its group
/// and is laid out beside it, with the caret. The tab before it comes on show
/// in the group's place if it was the one on show.
pub fn untabPane(self: *Window, pane: *PaneView) void {
    const tab = self.findTabIndex(pane) orelse return;
    if (!pane_tabs.inGroup(pane)) return;
    const untabbed = pane_tabs.untab(self.tab_trees[tab], self.app.core_app.alloc, pane, .right) catch |err| {
        log.err("untab failed: {}", .{err});
        return;
    };
    var old_tree = self.tab_trees[tab];
    self.tab_trees[tab] = untabbed;
    old_tree.deinit();
    self.tab_active_pane[tab] = pane;
    self.heroOnTreeChanged(tab);
    log.info("pane untabbed pane={s} tab={} visible={}", .{ pane.paneId(), tab, self.visibleLeafCount(tab) });
    if (tab == self.active_tab) {
        self.refreshTabTitle(tab);
        self.layoutSplits();
        self.repaintRearrangeHeaders();
        if (pane.hwnd()) |h| App.deferSetFocus(h); // T48
    }
    self.app.markLayoutDirty();
}

/// Track the pointer over the pane headers, repainting only when the answer
/// CHANGED (T1530) — the same idempotence the divider hover has, and for the
/// same reason: `WM_MOUSEMOVE` fires for every pixel of travel.
pub fn updateRearrangeHover(self: *Window, x: i32, y: i32) void {
    const next = self.hitTestRearrangeHeader(x, y);
    const same = blk: {
        if (self.rearrange_hover) |a| {
            if (next) |b| break :blk a.view == b.view and a.part == b.part and a.tab == b.tab;
            break :blk false;
        }
        break :blk next == null;
    };
    if (same) return;
    self.rearrange_hover = next;
    self.repaintRearrangeHeaders();
}

test "T4433: a header's key changes with its title, its dim part and its icon" {
    var a_buf: [1024]u8 = undefined;
    var b_buf: [1024]u8 = undefined;
    const plain = paneHeaderKey(.{ .title = "build", .dim = null }, &a_buf);
    const dimmed = paneHeaderKey(.{ .title = "build", .dim = "~\\src" }, &b_buf);
    try std.testing.expect(!std.mem.eql(u8, plain, dimmed));
    // The title and the dim part cannot run together into one another.
    var c_buf: [1024]u8 = undefined;
    const shifted = paneHeaderKey(.{ .title = "build~\\src", .dim = null }, &c_buf);
    try std.testing.expect(!std.mem.eql(u8, dimmed, shifted));
    // Too small a buffer falls back to the title rather than failing.
    var tiny: [4]u8 = undefined;
    try std.testing.expectEqualStrings("build", paneHeaderKey(.{ .title = "build", .dim = null }, &tiny));
}
