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
const window_broadcast = @import("window_broadcast.zig");

const layoutRect = Window.layoutRect;
const log = Window.log;

/// Handle a left-button click in the tab bar region.
/// Dispatches to addTab, closeTab, or selectTabIndex depending on hit position.
pub fn handleTabBarClick(self: *Window, x: i16, y: i16) void {
    if (!self.tab_bar_visible) return;
    if (y >= self.tabBarHeight()) return;

    // Check the menu (≡) button first — it sits past the "+" at the far
    // right, so the two rects never overlap, but ordering the more specific
    // one first keeps a future layout change from silently swallowing it.
    if (x >= self.menu_btn_rect.left and x < self.menu_btn_rect.right) {
        self.openMenuBarAt(.strip);
        return;
    }

    // Check new-tab button.
    if (x >= self.new_tab_rect.left and x < self.new_tab_rect.right) {
        self.newTab();
        return;
    }

    // The chevron beside it drops the shell list (T3768).
    if (x >= self.new_tab_menu_rect.left and x < self.new_tab_menu_rect.right) {
        self.openNewTabShellMenu();
        return;
    }

    // Check each tab. A tab that did not fit has a zero rect (T202), so this
    // loop cannot find it — which is the point.
    const m = tab_strip.Metrics.init(self.scale);
    for (0..self.tab_count) |i| {
        const rect = self.tab_rects[i];
        if (rect.right <= rect.left) continue;
        if (x >= rect.left and x < rect.right) {
            // Check close button area (right side of tab).
            const close_left = m.closeRect(layoutRect(rect)).left;
            if (x >= close_left) {
                self.closeTabByIndex(i);
            } else {
                self.selectTabIndex(i);
                // Start tracking potential tab drag
                self.drag_tab = @intCast(i);
                self.drag_start_x = x;
                self.drag_active = false;
                if (self.hwnd) |h| _ = w32.SetCapture(h);
                self.invalidateTabBar();
            }
            return;
        }
    }
}

/// Move a tab from one index to another, shifting intermediate tabs.
pub fn moveTabTo(self: *Window, from: usize, to: usize) void {
    if (from == to) return;
    if (from >= self.tab_count or to >= self.tab_count) return;

    // Cancel any in-progress rename: the edit control's tab index
    // would otherwise point at the wrong tab after the move.
    self.cancelTabRename();

    // Save the source tab state
    const saved_tree = self.tab_trees[from];
    const saved_surface = self.tab_active_pane[from];
    const saved_uuid = self.tab_uuid[from];
    const saved_opened = self.tab_opened[from];
    const saved_title = self.tab_titles[from];
    const saved_title_len = self.tab_title_lens[from];
    const saved_title_pinned = self.tab_title_pinned[from];
    const saved_color = self.tab_colors[from];
    const saved_hero_active = self.tab_hero_active[from];
    const saved_hero_index = self.tab_hero_index[from];
    const saved_hero_ratio = self.tab_hero_ratio[from];
    const saved_hero_resized = self.tab_hero_resized[from];
    const saved_hero_width = self.tab_hero_width[from];
    const saved_hero_scroll = self.tab_hero_scroll[from];

    if (from < to) {
        // Shift left: move [from+1..to+1] to [from..to]
        var i: usize = from;
        while (i < to) : (i += 1) {
            self.tab_trees[i] = self.tab_trees[i + 1];
            self.tab_active_pane[i] = self.tab_active_pane[i + 1];
            self.tab_uuid[i] = self.tab_uuid[i + 1];
            self.tab_opened[i] = self.tab_opened[i + 1];
            self.tab_titles[i] = self.tab_titles[i + 1];
            self.tab_title_lens[i] = self.tab_title_lens[i + 1];
            self.tab_title_pinned[i] = self.tab_title_pinned[i + 1];
            self.tab_colors[i] = self.tab_colors[i + 1];
            self.tab_hero_active[i] = self.tab_hero_active[i + 1];
            self.tab_hero_index[i] = self.tab_hero_index[i + 1];
            self.tab_hero_ratio[i] = self.tab_hero_ratio[i + 1];
            self.tab_hero_resized[i] = self.tab_hero_resized[i + 1];
            self.tab_hero_width[i] = self.tab_hero_width[i + 1];
            self.tab_hero_scroll[i] = self.tab_hero_scroll[i + 1];
        }
    } else {
        // Shift right: move [to..from] to [to+1..from+1]
        var i: usize = from;
        while (i > to) : (i -= 1) {
            self.tab_trees[i] = self.tab_trees[i - 1];
            self.tab_active_pane[i] = self.tab_active_pane[i - 1];
            self.tab_uuid[i] = self.tab_uuid[i - 1];
            self.tab_opened[i] = self.tab_opened[i - 1];
            self.tab_titles[i] = self.tab_titles[i - 1];
            self.tab_title_lens[i] = self.tab_title_lens[i - 1];
            self.tab_title_pinned[i] = self.tab_title_pinned[i - 1];
            self.tab_colors[i] = self.tab_colors[i - 1];
            self.tab_hero_active[i] = self.tab_hero_active[i - 1];
            self.tab_hero_index[i] = self.tab_hero_index[i - 1];
            self.tab_hero_ratio[i] = self.tab_hero_ratio[i - 1];
            self.tab_hero_resized[i] = self.tab_hero_resized[i - 1];
            self.tab_hero_width[i] = self.tab_hero_width[i - 1];
            self.tab_hero_scroll[i] = self.tab_hero_scroll[i - 1];
        }
    }

    // Place the saved tab at the destination
    self.tab_trees[to] = saved_tree;
    self.tab_active_pane[to] = saved_surface;
    self.tab_uuid[to] = saved_uuid;
    self.tab_opened[to] = saved_opened;
    self.tab_titles[to] = saved_title;
    self.tab_title_lens[to] = saved_title_len;
    self.tab_title_pinned[to] = saved_title_pinned;
    self.tab_colors[to] = saved_color;
    self.tab_hero_active[to] = saved_hero_active;
    self.tab_hero_index[to] = saved_hero_index;
    self.tab_hero_ratio[to] = saved_hero_ratio;
    self.tab_hero_resized[to] = saved_hero_resized;
    self.tab_hero_width[to] = saved_hero_width;
    self.tab_hero_scroll[to] = saved_hero_scroll;

    self.active_tab = to;
    // T249: the grow-only marks are indexed by tab position, so the shuffle
    // above left every one of them on the wrong tab. A reorder is a structural
    // relayout — the strip is already moving — so re-fit rather than shuffle a
    // tenth parallel array.
    self.tab_sticky_key = null;
    self.invalidateTabBar();
    self.app.markLayoutDirty(); // T89f: tab reordered → re-persist the layout
}

/// Latch whether the pointer is inside the tab strip (T737), repainting on the
/// way OUT so the growth the freeze deferred lands immediately.
///
/// Every move the window sees goes through here — the strip band and the pane
/// area both — because a pointer that walks down into a pane leaves the strip
/// without ever raising `WM_MOUSELEAVE` (it has not left the window). The
/// leave message covers the other half: stepping onto a pane's child window,
/// or off the window entirely.
pub fn setPointerInStrip(self: *Window, inside: bool) void {
    if (self.pointer_in_strip == inside) return;
    self.pointer_in_strip = inside;
    if (!inside) self.invalidateTabBar();
}

/// Handle mouse movement over the tab bar for hover effects.
/// Registers TrackMouseEvent on first move so we get WM_MOUSELEAVE.
pub fn handleTabBarMouseMove(self: *Window, x: i16, y: i16) void {
    if (!self.tab_bar_visible) return;

    // Register for WM_MOUSELEAVE if not already tracking.
    if (!self.tracking_mouse) {
        var tme = w32.TRACKMOUSEEVENT{
            .cbSize = @sizeOf(w32.TRACKMOUSEEVENT),
            .dwFlags = w32.TME_LEAVE,
            .hwndTrack = self.hwnd.?,
            .dwHoverTime = 0,
        };
        _ = w32.TrackMouseEvent(&tme);
        self.tracking_mouse = true;
    }

    var new_hover: isize = -1;
    var new_close = false;
    var new_new_tab = false;
    var new_new_tab_menu = false;
    var new_menu_btn = false;

    if (y < self.tabBarHeight()) {
        // Check the menu (≡) button.
        if (x >= self.menu_btn_rect.left and x < self.menu_btn_rect.right) {
            new_menu_btn = true;
        } else if (x >= self.new_tab_rect.left and x < self.new_tab_rect.right) {
            // Check new-tab button.
            new_new_tab = true;
        } else if (x >= self.new_tab_menu_rect.left and x < self.new_tab_menu_rect.right) {
            new_new_tab_menu = true;
        } else {
            // Check tabs. A tab that did not fit has a zero rect (T202).
            const m = tab_strip.Metrics.init(self.scale);
            for (0..self.tab_count) |i| {
                const rect = self.tab_rects[i];
                if (rect.right <= rect.left) continue;
                if (x >= rect.left and x < rect.right) {
                    new_hover = @intCast(i);
                    new_close = x >= m.closeRect(layoutRect(rect)).left;
                    break;
                }
            }
        }
    }

    if (new_hover != self.hover_tab or
        new_close != self.hover_close or
        new_new_tab != self.hover_new_tab or
        new_new_tab_menu != self.hover_new_tab_menu or
        new_menu_btn != self.hover_menu_btn)
    {
        // Tab-to-tab (or tab-to-nothing) movement drives the cwd tooltip;
        // movement within one tab (onto its close box) must not restart the
        // show delay.
        if (new_hover != self.hover_tab) self.tabTipOnHoverChange(new_hover);
        self.hover_tab = new_hover;
        self.hover_close = new_close;
        self.hover_new_tab = new_new_tab;
        self.hover_new_tab_menu = new_new_tab_menu;
        self.hover_menu_btn = new_menu_btn;
        self.invalidateTabBar();
        // Debug-build oracle for tab-strip.ps1's T209 hover section, the
        // `hero hover tile=` / `divider hover=` idiom. A posted WM_MOUSEMOVE
        // cannot HOLD a hover on the background test desktop — TrackMouseEvent
        // watches the real cursor, so WM_MOUSELEAVE lands within a frame
        // (T233) — which makes the TRIGGER unobservable without this line. The
        // hovered FILL is no longer a race: T282's `capture-hover` paints and
        // captures the frame on one GUI-thread stack.
        log.debug("tab hover tab={} close={} plus={} menu={} chevron={}", .{
            new_hover,
            new_close,
            new_new_tab,
            new_menu_btn,
            new_new_tab_menu,
        });
    }
}

// Context menu command IDs.
pub const TAB_CTX_CLOSE: usize = 9001;
pub const TAB_CTX_CLOSE_OTHERS: usize = 9002;
pub const TAB_CTX_CLOSE_RIGHT: usize = 9003;
pub const TAB_CTX_NEW_TAB: usize = 9004;
// Tab-color submenu (T72): one id per TabColor, in enum order.
pub const TAB_CTX_COLOR_BASE: usize = 9100;

// --- The menu system (T143/T190) ------------------------------------------
//
// The tree, its titles/mnemonics and the per-item state live in the pure
// `menu_bar.zig`; every row names a `commands.Id` and dispatches through
// `Surface.performCommand`, the same entry point the command palette uses
// (T189). Nothing below decides what a command DOES — it only builds the
// HMENU, tracks it, and hands the result back to that one dispatcher.

/// Which control the menu popup hangs from (T234).
///
/// Since T234 there are two hosts for one menu — the caption's "…" and, when
/// the strip is showing, its "≡" — and a popup must appear under the control
/// the user actually clicked. Anchoring both at one of them puts the menu a
/// band away from the pointer, which reads as the click having missed.
pub const MenuAnchor = enum {
    /// Whichever host this window has: the caption button when it draws its
    /// own caption, else the strip. Used by F10 / a lone Alt, which have no
    /// pointer to be near.
    auto,
    caption,
    strip,
};

/// Open the menu system, hanging the popup off whichever button opened it.
///
/// Also the target of F10 and a lone Alt press (Surface.handleKeyEvent), so
/// the classic Windows menu-bar activation lands on the same popup as the
/// click — the button is where the user is told to look.
pub fn openMenuBar(self: *Window) void {
    self.openMenuBarAt(.auto);
}

pub fn openMenuBarAt(self: *Window, anchor: MenuAnchor) void {
    const hwnd = self.hwnd orelse return;
    if (self.menu_open) return;

    const use_caption = switch (anchor) {
        .caption => true,
        // T260: the strip only paints a "≡" when there is no caption to host
        // the menu, so a `.strip` request on a caption window means a hit test
        // found a button that is not painted. Unreachable by construction —
        // `menu_btn_rect` is zeroed there and every strip hit test is a
        // half-open range — asserted so it stays that way, and still anchored
        // somewhere the user is looking in a release build.
        .strip => blk: {
            std.debug.assert(self.stripHasMenu());
            break :blk !self.stripHasMenu();
        },
        .auto => self.customCaption(),
    };

    // Bottom-left of the button, so the popup hangs off it the way a menu
    // bar's does. Before the first paint the rect is zeroed; the top-left of
    // the client area is the sane fallback and still lands under the strip.
    var pt = if (use_caption) blk: {
        const l = self.captionLayout() orelse break :blk w32.POINT{ .x = 0, .y = self.captionHeight() };
        break :blk w32.POINT{ .x = l.overflow.left, .y = self.captionHeight() };
    } else w32.POINT{
        .x = self.menu_btn_rect.left,
        // Strip-local → client: every strip rect has the strip's own top at
        // 0, and `tabBarTop()` is the one place that offset is applied.
        .y = self.tabBarTop() + if (self.menu_btn_rect.bottom > 0)
            self.menu_btn_rect.bottom
        else
            self.tabBarHeight(),
    };
    _ = w32.ClientToScreen(hwnd, &pt);

    const menu = w32.CreatePopupMenu() orelse return;
    defer _ = w32.DestroyMenu(menu); // recursively frees the submenus too

    const state = self.menuBarState();

    // The pending-update row, at the TOP and above everything else (T1673).
    //
    // Position is the whole point. The offer that put the dot on this button
    // is the reason the user opened this menu, and burying the way to act on
    // it three levels down in Help — where "Check for Updates…" lives, and
    // where it belongs — would be a badge that points at nothing. Chrome, Edge
    // and VS Code all put the same row in the same place for the same reason.
    //
    // Built here rather than in `menu_bar.root` because the row is
    // conditional and its label names a version, and the static tree is
    // comptime UTF-16 literals.
    if (self.app.pendingUpdate()) |pending| blk: {
        var utf8: [update_badge.label_cap]u8 = undefined;
        var wide: [update_badge.label_cap + 1]u16 = undefined;
        const text = update_badge.menuLabel(&utf8, pending.version, pending.staged, pending.failed);
        const n = std.unicode.utf8ToUtf16Le(wide[0 .. wide.len - 1], text) catch break :blk;
        wide[n] = 0;
        _ = w32.AppendMenuW(
            menu,
            w32.MF_STRING,
            menu_bar.menuCommandId(.install_update),
            @ptrCast(&wide),
        );
        _ = w32.AppendMenuW(menu, w32.MF_SEPARATOR, 0, null);
    }

    // The waiting background-process update (T1068), directly beneath. No dot
    // on the button for it: the wait costs the user nothing, so this is a row
    // to find when they look, not a badge asking them to.
    if (self.app.pendingAgentUpdate() != null) {
        _ = w32.AppendMenuW(
            menu,
            w32.MF_STRING,
            menu_bar.menuCommandId(.install_agent_update),
            std.unicode.utf8ToUtf16LeStringLiteral(agent_upgrade.pending_menu_label),
        );
        _ = w32.AppendMenuW(menu, w32.MF_SEPARATOR, 0, null);
    }

    // File > New Tab is a submenu of the installed shells (T3753) on a window
    // on this machine. Read per open, like everything else the menu shows, so
    // a shell installed while the app runs is in the next one.
    var shells_arena = std.heap.ArenaAllocator.init(self.app.core_app.alloc);
    defer shells_arena.deinit();
    const shells: []const settings_controls.ShellEntry = if (new_tab_shell.offered(self))
        new_tab_shell.catalog(shells_arena.allocator())
    else
        &.{};

    self.buildMenuNodes(menu, &menu_bar.root, state, shells);

    // Keep the button lit for the life of the popup (Windows menu-button
    // idiom) and repaint immediately — TrackPopupMenuEx blocks below.
    self.menu_open = true;
    self.invalidateTabBar();
    self.invalidateCaption(); // the "…" latches too, and it may be the only host
    _ = w32.UpdateWindow(hwnd);

    const cmd = w32.TrackPopupMenuEx(
        menu,
        w32.TPM_LEFTALIGN | w32.TPM_TOPALIGN | w32.TPM_RETURNCMD,
        pt.x,
        pt.y,
        hwnd,
        null,
    );

    // Drop the lit state HERE, not in a defer. Close Window / Close All
    // Windows / Exit run `Window.close()` inside the dispatch below, which
    // calls `DestroyWindow` synchronously — `onDestroy` then frees this very
    // allocation. Anything touching `self` after `performCommand` is a
    // use-after-free, so nothing does.
    self.menu_open = false;
    self.invalidateTabBar();
    self.invalidateCaption();

    if (cmd <= 0) return; // 0 = dismissed without choosing
    if (shell_menu.indexOf(@intCast(cmd), shells.len)) |i| {
        log.debug("menu new tab on shell {s}", .{shells[i].spec});
        return new_tab_shell.open(self, shells[i].spec);
    }
    const id = menu_bar.fromMenuCommandId(@intCast(cmd)) orelse {
        log.warn("menu returned an unknown command id={}", .{cmd});
        return;
    };
    log.debug("menu command id={s}", .{@tagName(id)});
    self.performMenuCommand(id);
}

/// Perform a command picked from the menu, whatever has focus (T2356).
///
/// A ready focused terminal performs it exactly as the palette does. Without
/// one — a viewer focused, a terminal still starting, or no pane — this used
/// to return without a word, which is how "Check for Updates…" did nothing
/// at all from a window whose focus sat in a viewer. Now a binding command
/// takes the keyboard's route from a viewer (`viewer_accel.menuRoute`), the
/// app-local kinds run through any terminal in the window, and anything
/// still left over is logged by name rather than dropped silently.
///
/// Callers beware: a closing command frees this window before returning.
pub fn performMenuCommand(self: *Window, id: commands.Id) void {
    if (self.getActiveSurface()) |s| if (s.core_surface_ready) {
        s.performCommand(id);
        return;
    };

    const cmd = commands.get(id);
    const host = self.anyTerminalSurface();
    if (cmd.kind != .binding) {
        if (host) |s| {
            s.performCommand(id);
            return;
        }
        // A window of nothing but viewers: the kinds that need only the app.
        switch (cmd.kind) {
            .install_update => {
                if (!self.app.offerUpdate()) self.app.startUpdateCheck(.manual);
                return;
            },
            .dismiss_update => {
                self.app.dismissUpdate();
                return;
            },
            .help => {
                self.app.openUrl(commands.help_url);
                return;
            },
            .report_problem => {
                crash_auto_send.reportProblem(self.app, self.hwnd, self.scale, null);
                return;
            },
            else => {},
        }
    } else {
        const pane = self.getActivePane();
        const viewer_pane: ?*PaneView = if (pane) |p| (if (p.viewer() != null) p else null) else null;
        const focus: viewer_accel.MenuFocus = if (viewer_pane != null) .viewer else .none;
        switch (viewer_accel.menuRoute(cmd.action, focus, host != null)) {
            .native => if (viewer_pane) |p| {
                if (self.performViewerBindingAction(p, cmd.action)) return;
            },
            .core => if (self.app.core_app.performActionForNonTerminal(
                self.app,
                if (host) |s| &s.core_surface else null,
                cmd.action,
            )) return,
            .pass => {},
        }
    }
    log.warn("menu command dropped id={s}: nothing focused in this window can perform it", .{@tagName(id)});
}

/// Fill `menu_bar.State` from the focused surface and this window. Read at
/// open time only — the menu is built fresh per open, so there is no stale
/// state to invalidate.
pub fn menuBarState(self: *Window) menu_bar.State {
    var state: menu_bar.State = .{
        .tab_count = self.tab_count,
        .pane_count = if (self.tab_count > 0) self.leafCount(self.active_tab) else 1,
        .session_persistence = self.app.config.@"session-persistence",
        .is_quick_terminal = self.is_quick_terminal,
        .can_undo = self.app.close_undo.canUndo(self),
        .can_redo = self.app.close_undo.canRedo(self),
        .has_pane_sidebar = !self.is_quick_terminal,
        .pane_sidebar_hidden = self.pane_sidebar_hidden,
    };
    if (self.tab_count > 0) {
        state.visible_pane_count = self.visibleLeafCount(self.active_tab);
        state.stashed_count = pane_stash.stashedCount(self.tab_trees[self.active_tab]);
    }
    // T191: read the topmost bit off the window rather than tracking it —
    // the OS owns it (it propagates to owned popups, and another process can
    // set it), so a mirrored flag could only ever be a second version of the
    // truth.
    if (self.hwnd) |hwnd| state.float_on_top =
        overlay_zorder.isTopmost(w32.GetWindowLongW(hwnd, w32.GWL_EXSTYLE));
    if (self.getActiveSurface()) |surface| {
        state.search_active = surface.search_active;
        if (surface.core_surface_ready) {
            state.has_selection = surface.core_surface.hasSelection();
            state.readonly = surface.core_surface.readonly;
        }
    }
    return state;
}

/// Append `nodes` to `menu`, recursing into submenus. Item ids come from
/// `menu_bar.menuCommandId`, so a TPM_RETURNCMD result maps straight back
/// with `fromMenuCommandId`.
pub fn buildMenuNodes(
    self: *Window,
    menu: w32.HMENU,
    nodes: []const menu_bar.Node,
    state: menu_bar.State,
    shells: []const settings_controls.ShellEntry,
) void {
    for (nodes) |node| switch (node) {
        .separator => _ = w32.AppendMenuW(menu, w32.MF_SEPARATOR, 0, null),

        .item => |item| {
            // T3753: New Tab opens onto the shell list - the default shell
            // first, under the New Tab chord, then one row per shell. With no
            // list (a remote window, or nothing found) it stays one row.
            if (item.cmd == .new_tab and shells.len > 0) {
                if (w32.CreatePopupMenu()) |child| {
                    self.appendNewTabShellRows(child, shells);
                    _ = w32.AppendMenuW(menu, w32.MF_POPUP, @intFromPtr(child), item.title);
                    continue;
                }
                log.warn("new tab shell submenu creation failed", .{});
            }
            const f = menu_bar.flags(item.cmd, state);
            var mf: u32 = w32.MF_STRING;
            if (!f.enabled) mf |= w32.MF_GRAYED;
            if (f.checked) mf |= w32.MF_CHECKED;
            // AppendMenuW copies the string, so a per-item stack buffer is
            // enough to carry the accelerator label.
            var label: menu_label.Buf = undefined;
            _ = w32.AppendMenuW(
                menu,
                mf,
                menu_bar.menuCommandId(item.cmd),
                self.menuItemLabel(item.cmd, menu_bar.title(item, state), &label),
            );
        },

        .submenu => |sub| {
            const child = w32.CreatePopupMenu() orelse {
                log.warn("submenu creation failed", .{});
                continue;
            };
            self.buildMenuNodes(child, sub.items, state, shells);
            // Ownership passes to `menu`: DestroyMenu on the parent frees
            // every popup attached with MF_POPUP.
            _ = w32.AppendMenuW(menu, w32.MF_POPUP, @intFromPtr(child), sub.title);
        },
    };
}

/// `title`, plus a tab and the accelerator when the LIVE keybind set has a
/// trigger for this command's action (T129) — so a rebind relabels the menu
/// and an unbound command shows no hint. Commands with no binding behind
/// them (the machine chooser, About, the agent setup, Help) carry a
/// placeholder action in the registry and must never be labeled from it.
pub fn menuItemLabel(
    self: *const Window,
    id: commands.Id,
    title: [:0]const u16,
    buf: *menu_label.Buf,
) [*:0]const u16 {
    const cmd = commands.get(id);
    if (cmd.kind != .binding) return title.ptr;
    return menu_label.withAccel(
        title,
        menu_label.accelTrigger(&self.app.config.keybind.set, cmd.action),
        buf,
    );
}

/// The new-tab shell rows (T3753), the same in both menus that carry them:
/// the default shell first, labelled with the live New Tab chord and sent as
/// the `new_tab` command itself, a separator, then one row per `shells` entry
/// (ids from `shell_menu.commandId`).
pub fn appendNewTabShellRows(self: *Window, menu: w32.HMENU, shells: []const settings_controls.ShellEntry) void {
    var label: menu_label.Buf = undefined;
    _ = w32.AppendMenuW(
        menu,
        w32.MF_STRING,
        menu_bar.menuCommandId(.new_tab),
        self.menuItemLabel(.new_tab, std.unicode.utf8ToUtf16LeStringLiteral(shell_menu.default_label), &label),
    );
    if (shells.len == 0) return;
    _ = w32.AppendMenuW(menu, w32.MF_SEPARATOR, 0, null);
    for (shells, 0..) |entry, i| {
        if (i >= shell_menu.max_entries) break;
        var esc: [256]u8 = undefined;
        var wide: [257]u16 = undefined;
        const n = std.unicode.utf8ToUtf16Le(wide[0 .. wide.len - 1], shell_menu.escapeMnemonics(&esc, entry.label)) catch continue;
        wide[n] = 0;
        _ = w32.AppendMenuW(menu, w32.MF_STRING, shell_menu.commandId(i), @ptrCast(&wide));
    }
}

/// The "+" button's dropdown (T3753): a right-click on "+" hangs the shell
/// list from the button, the way Windows Terminal's new-tab dropdown does. A
/// left-click still opens a tab on the default shell at once.
pub fn openNewTabShellMenu(self: *Window) void {
    const hwnd = self.hwnd orelse return;
    if (self.menu_open) return;
    if (!new_tab_shell.offered(self)) return self.newTab();

    var arena_state = std.heap.ArenaAllocator.init(self.app.core_app.alloc);
    defer arena_state.deinit();
    const shells = new_tab_shell.catalog(arena_state.allocator());

    const menu = w32.CreatePopupMenu() orelse return;
    defer _ = w32.DestroyMenu(menu);
    self.appendNewTabShellRows(menu, shells);

    // Bottom-left of the "+", strip-local -> client as `openMenuBarAt` does.
    var pt = w32.POINT{
        .x = self.new_tab_rect.left,
        .y = self.tabBarTop() + if (self.new_tab_rect.bottom > 0)
            self.new_tab_rect.bottom
        else
            self.tabBarHeight(),
    };
    _ = w32.ClientToScreen(hwnd, &pt);

    self.menu_open = true;
    self.shell_menu_open = true;
    self.invalidateTabBar();
    log.debug("+ dropdown open rows={d}", .{shells.len});
    const cmd = w32.TrackPopupMenuEx(
        menu,
        w32.TPM_LEFTALIGN | w32.TPM_TOPALIGN | w32.TPM_RETURNCMD,
        pt.x,
        pt.y,
        hwnd,
        null,
    );
    self.menu_open = false;
    self.shell_menu_open = false;
    self.invalidateTabBar();

    if (cmd <= 0) return;
    if (shell_menu.indexOf(@intCast(cmd), shells.len)) |i| {
        log.debug("+ dropdown new tab on shell {s}", .{shells[i].spec});
        return new_tab_shell.open(self, shells[i].spec);
    }
    if (menu_bar.fromMenuCommandId(@intCast(cmd)) == .new_tab) self.newTab();
}

/// Handle a right-button click in the tab bar region.
/// Shows a context menu for the clicked tab.
pub fn handleTabBarRightClick(self: *Window, x: i16, y: i16) void {
    if (!self.tab_bar_visible) return;
    if (y >= self.tabBarHeight()) return;

    // T3753: the "+" has its own menu - the shells a new tab can open on -
    // and so does the chevron beside it (T3768), on either button.
    if ((x >= self.new_tab_rect.left and x < self.new_tab_rect.right) or
        (x >= self.new_tab_menu_rect.left and x < self.new_tab_menu_rect.right))
    {
        return self.openNewTabShellMenu();
    }

    // Hit-test to find which tab was right-clicked.
    var clicked_tab: ?usize = null;
    for (0..self.tab_count) |i| {
        const rect = self.tab_rects[i];
        if (rect.right <= rect.left) continue;
        if (x >= rect.left and x < rect.right) {
            clicked_tab = i;
            break;
        }
    }

    // If clicked on empty area (not a tab), only show "New Tab".
    const menu = w32.CreatePopupMenu() orelse return;
    defer _ = w32.DestroyMenu(menu);

    if (clicked_tab) |tab| {
        _ = w32.AppendMenuW(menu, w32.MF_STRING, TAB_CTX_CLOSE, std.unicode.utf8ToUtf16LeStringLiteral("Close Tab"));
        _ = w32.AppendMenuW(menu, if (self.tab_count > 1) w32.MF_STRING else w32.MF_GRAYED, TAB_CTX_CLOSE_OTHERS, std.unicode.utf8ToUtf16LeStringLiteral("Close Other Tabs"));
        _ = w32.AppendMenuW(menu, if (tab + 1 < self.tab_count) w32.MF_STRING else w32.MF_GRAYED, TAB_CTX_CLOSE_RIGHT, std.unicode.utf8ToUtf16LeStringLiteral("Close Tabs to the Right"));
        _ = w32.AppendMenuW(menu, w32.MF_SEPARATOR, 0, null);
    }
    _ = w32.AppendMenuW(menu, w32.MF_STRING, TAB_CTX_NEW_TAB, std.unicode.utf8ToUtf16LeStringLiteral("New Tab"));

    // "Tab Color" submenu (T72): one swatch item per color, checkmark on
    // the current assignment. Swatch DIBs are app-owned — DestroyMenu does
    // not free hbmpItem bitmaps, so they are deleted after the menu closes.
    var swatches: [tab_color.count]?w32.HANDLE = [_]?w32.HANDLE{null} ** tab_color.count;
    defer for (swatches) |maybe_bmp| {
        if (maybe_bmp) |bmp| _ = w32.DeleteObject(bmp);
    };
    if (clicked_tab) |tab| {
        _ = w32.AppendMenuW(menu, w32.MF_SEPARATOR, 0, null);
        if (self.buildTabColorMenu(tab, &swatches)) |submenu| {
            _ = w32.AppendMenuW(menu, w32.MF_POPUP, @intFromPtr(submenu), std.unicode.utf8ToUtf16LeStringLiteral("Tab Color"));
        } else {
            log.warn("tab color submenu creation failed", .{});
        }
    }

    // Convert client coords to screen coords for the popup.
    var pt = w32.POINT{ .x = @intCast(x), .y = @intCast(y) };
    if (self.hwnd) |h| _ = w32.ClientToScreen(h, &pt);

    const cmd = w32.TrackPopupMenuEx(
        menu,
        w32.TPM_LEFTALIGN | w32.TPM_TOPALIGN | w32.TPM_RETURNCMD,
        pt.x,
        pt.y,
        self.hwnd.?,
        null,
    );

    switch (@as(usize, @intCast(cmd))) {
        TAB_CTX_CLOSE => {
            if (clicked_tab) |tab| self.closeTabByIndex(tab);
        },
        TAB_CTX_CLOSE_OTHERS => {
            if (clicked_tab) |tab| {
                var current = tab;
                var i: usize = self.tab_count;
                while (i > 0) {
                    i -= 1;
                    if (i != current) {
                        self.closeTabByIndex(i);
                        if (i < current) current -= 1;
                    }
                }
            }
        },
        TAB_CTX_CLOSE_RIGHT => {
            if (clicked_tab) |tab| {
                var i: usize = self.tab_count;
                while (i > tab + 1) {
                    i -= 1;
                    self.closeTabByIndex(i);
                }
            }
        },
        TAB_CTX_NEW_TAB => self.newTab(),
        else => |c| {
            if (c >= TAB_CTX_COLOR_BASE and c < TAB_CTX_COLOR_BASE + tab_color.count) {
                if (clicked_tab) |tab| {
                    self.tab_colors[tab] = @enumFromInt(c - TAB_CTX_COLOR_BASE);
                    log.debug("tab {} color set to {}", .{ tab, self.tab_colors[tab] });
                    self.invalidateTabBar();
                    self.app.markLayoutDirty(); // T89f: tab color changed → re-persist
                }
            }
        },
    }
}

/// Build the "Tab Color" submenu (T72): ten items in TabColor order, each
/// with a rendered swatch bitmap, the current color checked. The created
/// swatch DIB handles are returned via `swatches` so the caller can delete
/// them after the menu closes (they outlive this function — the menu holds
/// only weak references). Returns null if menu creation fails.
pub fn buildTabColorMenu(
    self: *Window,
    tab: usize,
    swatches: *[tab_color.count]?w32.HANDLE,
) ?w32.HMENU {
    const submenu = w32.CreatePopupMenu() orelse return null;
    const current = self.tab_colors[tab];
    inline for (comptime std.meta.tags(tab_color.TabColor), 0..) |c, idx| {
        var flags: u32 = w32.MF_STRING;
        if (c == current) flags |= w32.MF_CHECKED;
        const id = TAB_CTX_COLOR_BASE + idx;
        _ = w32.AppendMenuW(submenu, flags, id, tab_color.labelW(c));
        if (self.makeSwatchBitmap(c)) |bmp| {
            swatches[idx] = bmp;
            const mii = w32.MENUITEMINFOW{
                .fMask = w32.MIIM_BITMAP,
                .hbmpItem = bmp,
            };
            _ = w32.SetMenuItemInfoW(submenu, @intCast(id), 0, &mii);
        }
    }
    return submenu;
}

/// Create a DPI-scaled 32bpp premultiplied-ARGB DIB swatch for a tab color
/// (rendered by the pure tab_color.writeSwatch). Caller owns the handle.
pub fn makeSwatchBitmap(self: *Window, c: tab_color.TabColor) ?w32.HANDLE {
    const size_f = @round(16.0 * self.scale);
    const size: usize = @intFromFloat(@max(size_f, 8.0));
    var bits: ?*anyopaque = null;
    const bmi = w32.BITMAPINFO{
        .bmiHeader = .{
            .biWidth = @intCast(size),
            .biHeight = -@as(i32, @intCast(size)), // top-down
        },
    };
    const bmp = w32.CreateDIBSection(null, &bmi, w32.DIB_RGB_COLORS, &bits, null, 0) orelse return null;
    const pixels = @as([*]u32, @ptrCast(@alignCast(bits orelse {
        _ = w32.DeleteObject(bmp);
        return null;
    })))[0 .. size * size];
    tab_color.writeSwatch(pixels, size, tab_color.rgb(c));
    return bmp;
}
