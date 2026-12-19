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
const window_broadcast = @import("window_broadcast.zig");

const Allocator = Window.Allocator;
const MAX_DRAG_NODES = Window.MAX_DRAG_NODES;
const RemoteInherit = Window.RemoteInherit;
const log = Window.log;
const shell_family = Window.shell_family;

/// A split's direction, as `newSplit` takes it.
pub const SplitDirection = SplitTree(PaneView).Split.Direction;

/// Create a new split in the active tab.
pub fn newSplit(self: *Window, direction: SplitTree(PaneView).Split.Direction) !?*Surface {
    if (self.tab_count == 0) return null;
    return self.newSplitAt(self.tab_active_pane[self.active_tab], direction, 0.5);
}

/// Split at a specific surface (IPC `+split --pane`), with an explicit
/// ratio. The surface may live in a background tab; layout/focus side
/// effects only apply when its tab is active.
pub fn newSplitAt(
    self: *Window,
    at: *PaneView,
    direction: SplitTree(PaneView).Split.Direction,
    ratio: f16,
) !?*Surface {
    if (self.tab_count == 0) return null;
    const alloc = self.app.core_app.alloc;
    const tab = self.findTabIndex(at) orelse return null;
    const handle = self.findHandle(tab, at) orelse return null;
    // A split beside a STASHED pane would be invisible too (T1827, Mac
    // `restoreSplitAnchor`): the anchor comes back first, as part of the
    // split itself. The layout pass the split ends with places it.
    pane_stash.unmark(at);

    // T395: a viewer parent has no shell, so there is no parent cwd to
    // inherit — Mac takes the viewed FILE's own directory instead
    // (`splitConfigFromViewer`). Borrowed from the viewer, which outlives this
    // call; null (a website, or no usable path) means "no override".
    //
    // T538: a viewer with no file — a website, a blank browser pane — used to
    // contribute nothing and leave the answer to the core's global "last
    // focused surface", which is a pane in whatever window last had focus.
    // That is a different WINDOW's directory (or, with nothing focused at all,
    // the shell's home fallback), so a terminal split off a browser pane
    // landed somewhere the user was never working. It asks this window
    // instead. Owned here (it is read out of a live process), freed on the way
    // out — the surface init that consumes it is synchronous.
    var owned_cwd: ?[]const u8 = null;
    defer if (owned_cwd) |c| alloc.free(c);
    const viewer_cwd: ?[]const u8 = if (at.viewer()) |v| cwd: {
        if (viewer_content.splitWorkingDirectory(v.file_path)) |dir| break :cwd dir;
        owned_cwd = self.viewerSplitFallbackCwd(tab, handle, alloc);
        break :cwd owned_cwd;
    } else null;

    // T760: the same question for a TERMINAL parent on the plain-ConPTY path.
    // With no agent in play (`session-persistence = off`, or any build where
    // the local agent is not running) nothing below supplies a cwd, and the
    // core's `newConfig` answers it from `app.focusedSurface()` — an
    // app-GLOBAL value, so a split in a window that does NOT hold focus opens
    // in whatever window does. The agent path never had that hole
    // (`buildRemoteInherit` asks the split PARENT), and the two backends
    // disagreeing about what a split inherits was the real defect: the parent
    // pane is the right answer for both.
    //
    // Mutually exclusive with `viewer_cwd` by construction — a pane is a
    // viewer or a terminal — so the two compose into one local answer below.
    var owned_parent_cwd: ?[]const u8 = null;
    defer if (owned_parent_cwd) |c| alloc.free(c);
    const parent_cwd: ?[]const u8 = cwd: {
        if (viewer_cwd != null) break :cwd null;
        if (!self.app.config.@"split-inherit-working-directory") break :cwd null;
        const parent = at.surface() orelse break :cwd null;
        owned_parent_cwd = paneCwd(parent, alloc);
        // T3754: the same shell-family rule `buildRemoteInherit` applies.
        const dir = owned_parent_cwd orelse break :cwd null;
        if (parent.shell_family != .windows or Surface.defaultFamily(self.app) != .windows or
            !shell_family.isWindowsPath(dir)) break :cwd null;
        break :cwd dir;
    };

    // What a LOCAL (non-agent) new pane inherits. The remote legs below keep
    // using `viewer_cwd` alone: a local process read is a path on THIS
    // machine, which is not a directory a remote agent could open in.
    const local_cwd: ?[]const u8 = viewer_cwd orelse parent_cwd;

    // T68: a plain split in a remote window opens a fresh session on the
    // SAME machine/connection, inheriting the split-parent pane's command +
    // cwd (Mac parity). IPC-provided overrides (the pending baton) win.
    var inherit: ?RemoteInherit = null;
    defer if (inherit) |*i| i.deinit(alloc);
    // Backs the baton whenever THIS function is the one that supplies it.
    // Declared here so it outlives the (synchronous) surface init that reads
    // it. The baton itself is `*const`, so the viewer cwd is filled into a copy
    // rather than into whatever the IPC handler still owns.
    var viewer_overrides: Surface.Overrides = .{};
    var baton_ours = false;
    if (self.pending_surface_overrides) |existing| {
        // An IPC baton is already on the table (`+split`, which carries the
        // pane/window name env even with nothing else explicit). An explicit
        // `--working-directory` wins; a null one is the same "nothing said"
        // the no-baton path below treats as inheritable, so a viewer parent
        // still gets to answer it.
        //
        // T760: a terminal parent answers the same way, but only for the
        // LOCAL leg — a `.remote` baton already carries the cwd its own
        // machine resolved (`inheritedCwd`, T515), and a local path would be
        // meaningless there.
        if (local_cwd) |dir| fill: {
            viewer_overrides = existing.*;
            if (viewer_overrides.remote) |*r| {
                if (viewer_cwd == null) break :fill;
                if (r.working_directory != null) break :fill;
                r.working_directory = dir;
            } else {
                if (viewer_overrides.working_directory != null) break :fill;
                viewer_overrides.working_directory = dir;
            }
            self.pending_surface_overrides = &viewer_overrides;
            baton_ours = true;
        }
    } else {
        inherit = self.buildRemoteInherit(at.surface());
        if (inherit) |*i| {
            // The agent/remote OPEN takes its cwd here. `RemoteInherit.deinit`
            // frees only what IT allocated (`.cwd`), so a borrowed slice is
            // safe to hand it.
            if (viewer_cwd) |dir| {
                if (i.overrides.remote) |*r| r.working_directory = dir;
            }
            self.pending_surface_overrides = &i.overrides;
            baton_ours = true;
        } else if (local_cwd) |dir| {
            // Plain local ConPTY pane: the same value, through the config seam
            // `Surface.init` already applies for an IPC `--working-directory`.
            // This is the keybind/no-baton half of T760 as well as the viewer
            // case — both arrive here once the agent has declined the split.
            viewer_overrides.working_directory = dir;
            self.pending_surface_overrides = &viewer_overrides;
            baton_ours = true;
        }
    }
    defer if (baton_ours) {
        self.pending_surface_overrides = null;
    };

    // T67/T2310: every pane in a window is the same glass (Mac newSplit,
    // 157b08c48). A split takes a `--color` parent's tint unchanged, with the
    // same contrast palette the parent got (Mac applies an inherited tint
    // through `applyPaletteForColor` once the surface is up); an untinted
    // parent's split stays untinted, and so does a split off a viewer, which
    // has no tint to give. Captured before init; applied after so the core
    // terminal exists. An explicit IPC `--color` overwrites this right after
    // newSplitAt returns.
    const inherited_tint = color_math.splitTint(if (at.surface()) |s| s.background_tint else null);

    // Create new surface. Cleanup hands off in one direction and is never
    // doubled up: once `insert_tree` owns the pane, ITS deinit is the only
    // thing that frees the surface. (An `errdefer` covering the surface for
    // the whole function would run on top of that `defer` and free it twice
    // if `split` below failed.)
    const new_surface = try alloc.create(Surface);
    self.split_parent = at.surface();
    defer self.split_parent = null;
    new_surface.init(self.app, self, .split) catch |err| {
        alloc.destroy(new_surface);
        return err;
    };
    if (inherited_tint) |tint| new_surface.applyBackgroundTint(tint, true);

    // Wrap it as a pane and build a single-node tree to insert.
    const new_pane = PaneView.createTerminal(alloc, new_surface) catch |err| {
        new_surface.deinit();
        alloc.destroy(new_surface);
        return err;
    };
    try self.insertPaneAsSplit(tab, handle, direction, ratio, new_pane);
    return new_surface;
}

/// Split at `at` with a VIEWER pane showing `location` (T374, `+split
/// --view`). The terminal path's command/cwd inheritance has no meaning for a
/// viewer — it runs no shell — so none of that machinery runs here; what is
/// shared is the tree surgery, which `insertPaneAsSplit` owns.
pub fn newViewerSplitAt(
    self: *Window,
    at: *PaneView,
    direction: SplitTree(PaneView).Split.Direction,
    ratio: f16,
    open: ViewerPane.Open,
) !?*PaneView {
    if (self.tab_count == 0) return null;
    const alloc = self.app.core_app.alloc;
    const tab = self.findTabIndex(at) orelse return null;
    const handle = self.findHandle(tab, at) orelse return null;
    // A split beside a STASHED pane would be invisible too (T1827, Mac
    // `restoreSplitAnchor`): the anchor comes back first, as part of the
    // split itself. The layout pass the split ends with places it.
    pane_stash.unmark(at);

    const viewer = try self.createViewerPane(open);
    const new_pane = PaneView.createViewer(alloc, viewer) catch |err| {
        viewer.deinit(alloc);
        alloc.destroy(viewer);
        return err;
    };
    try self.insertPaneAsSplit(tab, handle, direction, ratio, new_pane);
    return new_pane;
}

/// The node a split beside `handle` splits (T4303): its pane-tab group's
/// span when the leaf there is a tab, so the group stays one place.
pub fn tabPlace(self: *Window, tab: usize, handle: SplitTree(PaneView).Node.Handle) SplitTree(PaneView).Node.Handle {
    const tree = self.tab_trees[tab];
    if (handle.idx() >= tree.nodes.len) return handle;
    return switch (tree.nodes[handle.idx()]) {
        .leaf => |v| if (pane_tabs.inGroup(v)) pane_tabs.placeOf(tree, v) orelse handle else handle,
        .split => handle,
    };
}

/// Shared tail of `newSplitAt`/`newViewerSplitAt`: insert `new_pane` into
/// `tab`'s tree beside `handle`, then focus or hide it depending on whether its
/// tab is the active one. Takes ownership of `new_pane` on success AND on
/// failure — the single-node tree it wraps it in cleans up either way.
pub fn insertPaneAsSplit(
    self: *Window,
    tab: usize,
    handle: SplitTree(PaneView).Node.Handle,
    direction: SplitTree(PaneView).Split.Direction,
    ratio: f16,
    new_pane: *PaneView,
) !void {
    const alloc = self.app.core_app.alloc;

    // Cleanup hands off in one direction and is never doubled up: once
    // `insert_tree` owns the pane, ITS deinit is the only thing that frees the
    // leaf underneath. (An `errdefer` covering the leaf for the whole function
    // would run on top of that `defer` and free it twice if `split` failed.)
    var insert_tree = SplitTree(PaneView).init(alloc, new_pane) catch |err| {
        new_pane.destroyUnowned(alloc);
        return err;
    };
    defer insert_tree.deinit();

    // Split the current tree at the target pane - or, for a split that leaves
    // the caret where it is, beside the pane on show nearest it (T2925).
    // A split of a pane tab splits its PLACE (T4303, Mac): the new pane goes
    // beside the whole group, never into the middle of its tabs.
    // `+split --tab` (T4305) joins the anchor's own place as a tab instead:
    // right after the tab on show, and on show itself only when the caret
    // goes with it (Mac `tabbing(_:onto:at:activate:)`).
    const as_tab = self.split_as_tab;
    const new_tree = if (as_tab) tabbed: {
        const anchor_view = switch (self.tab_trees[tab].nodes[handle.idx()]) {
            .leaf => |v| v,
            .split => return error.NotInTree,
        };
        break :tabbed pane_tabs.tab(self.tab_trees[tab], alloc, new_pane, anchor_view, null, !self.split_background) catch |err| {
            // Marks may have moved before the failure (`pane_tabs.tab`).
            pane_tabs.normalize(&self.tab_trees[tab]);
            return err;
        };
    } else split: {
        const anchor = if (self.split_background) self.backgroundSplitAnchor(tab, handle) else handle;
        break :split try self.tab_trees[tab].split(
            alloc,
            self.tabPlace(tab, anchor),
            direction,
            ratio,
            &insert_tree,
        );
    };

    // Replace old tree, swap-then-release (T1356): the window must never be
    // observable holding a freed tree, and `old_tree.deinit()` frees the arena
    // the old node array lives in.
    var old_tree = self.tab_trees[tab];
    self.tab_trees[tab] = new_tree;
    old_tree.deinit();

    // Focus the new pane - unless the split was asked for in the background
    // (T1797), where the pane that had the keyboard keeps it and stays the
    // tab's active pane, so the user's typing keeps landing where it was.
    const background = self.split_background;
    if (!background) self.tab_active_pane[tab] = new_pane;
    // A split that leaves the caret where it was has to come on show without
    // it (T2257, Mac `PaneStackState.featured`): in a row with no room it is
    // the caller that becomes the strip, caret and all.
    // The history is brought up to the caret first: it is noted at layout, so
    // it can lag a focus move, and the caller's own focus coming back must not
    // read as a change that ends the featuring (`noteFocusMoved`).
    // A tab behind the one on show is not on show at all, so there is nothing
    // to feature (T4305): the place it joined keeps its frame.
    if (as_tab) log.info("pane tabbed by split pane={s} shown={}", .{ new_pane.paneId(), !background });
    if (background and !as_tab) {
        const state = self.stackState();
        if (tab == self.active_tab) {
            const focus = pane_stack_grid.viewId(self.tab_active_pane[tab]);
            if (state.recency.first() != focus) state.noteFocus(focus);
        }
        state.feature(pane_stack_grid.viewId(new_pane));
    }
    // ...and relabel the tab after it, for the reason `insertPaneAsTab` does:
    // the focused pane drives the tab title (T92), and a viewer was named
    // before this tree existed so its own `setTitle` had nobody to tell (T383).
    self.refreshTabTitle(tab);
    self.heroOnTreeChanged(tab);
    if (!background and self.tab_hero_active[tab]) {
        if (self.leafIndexOf(tab, new_pane)) |index| {
            self.tab_hero_index[tab] = @intCast(index);
        }
    }

    if (tab == self.active_tab) {
        self.layoutSplits();
        if (!background) if (new_pane.hwnd()) |h| App.deferSetFocus(h); // T48: defer out of WndProc
    } else {
        // Both leaf kinds create their child hwnd visible; this pane belongs to
        // a background tab, so hide it until its tab is selected.
        if (new_pane.hwnd()) |h| _ = w32.ShowWindow(h, w32.SW_HIDE);
    }
    self.app.markLayoutDirty(); // T89f: split added → re-persist the layout
}

/// Where `SplitTree.goto` lands from `pane`, over the panes ON SCREEN
/// (T1827). With nothing stashed it is `goto` on the tab's own tree; with
/// panes stashed it runs on `pane_stash.visibleClone`, so directional focus
/// and swap see the arrangement the user sees - a stashed pane's slot is
/// still in the full tree and `goto` would happily land on it. The answer is
/// a VIEW: the clone numbers its nodes differently from the tab's tree.
pub fn gotoVisible(
    self: *Window,
    tab: usize,
    pane: *PaneView,
    target: SplitTree(PaneView).Goto,
) ?*PaneView {
    const alloc = self.app.core_app.alloc;
    const tree = self.tab_trees[tab];
    if (pane_stash.stashedCount(tree) == 0) {
        const from = self.findHandle(tab, pane) orelse return null;
        const dest = (tree.goto(alloc, from, target) catch return null) orelse return null;
        return switch (tree.nodes[dest.idx()]) {
            .leaf => |v| v,
            .split => null,
        };
    }
    var vis = pane_stash.visibleClone(tree, alloc) catch return null;
    defer vis.deinit();
    var from: ?SplitTree(PaneView).Node.Handle = null;
    var it = vis.iterator();
    while (it.next()) |entry| {
        if (entry.view == pane) from = entry.handle;
    }
    const dest = (vis.goto(alloc, from orelse return null, target) catch return null) orelse return null;
    return switch (vis.nodes[dest.idx()]) {
        .leaf => |v| v,
        .split => null,
    };
}

/// Hero mode's previous/next pane, for a chord hero takes first
/// (`goto_window`, T3132: Mac 997b26535 "hero mode still takes the chord for
/// its panes"). False when hero is off in the active tab: the chord is the
/// caller's.
pub fn heroStep(self: *Window, forward: bool) bool {
    if (self.tab_count == 0) return false;
    const tab = self.active_tab;
    if (!self.tab_hero_active[tab]) return false;
    const at: isize = @intCast(self.tab_hero_index[tab]);
    self.heroSelect(if (forward) at + 1 else at - 1);
    return true;
}

/// Navigate to a split in the given direction.
pub fn gotoSplit(self: *Window, goto_target: apprt.action.GotoSplit) void {
    if (self.tab_count == 0) return;
    const tab = self.active_tab;

    // Hero mode intercepts prev/next and vertical navigation to move the
    // carousel selection (Mac behavior); horizontal spatial navigation
    // still walks the real tree.
    if (self.tab_hero_active[tab]) {
        switch (goto_target) {
            .previous, .up => return self.heroSelect(@as(isize, self.tab_hero_index[tab]) - 1),
            .next, .down => return self.heroSelect(@as(isize, self.tab_hero_index[tab]) + 1),
            .left, .right => {},
        }
    }

    const tree = &self.tab_trees[tab];

    const active_pane = self.tab_active_pane[tab];

    const target: SplitTree(PaneView).Goto = switch (goto_target) {
        .previous => .previous,
        .next => .next,
        .up => .{ .spatial = .up },
        .down => .{ .spatial = .down },
        .left => .{ .spatial = .left },
        .right => .{ .spatial = .right },
    };

    const surface = self.gotoVisible(tab, active_pane, target) orelse return;
    if (surface == active_pane) return;
    const dest_handle = self.findHandle(tab, surface) orelse return;

    switch (tree.nodes[dest_handle.idx()]) {
        .leaf => {
            self.tab_active_pane[tab] = surface;

            // Navigating away from a zoomed split must not focus a hidden
            // pane (T77). Match Mac/GTK `split-preserve-zoom`: clear the
            // zoom by default, or carry it to the target under
            // `split-preserve-zoom = navigation`.
            if (tree.zoomed != null) {
                if (self.app.config.@"split-preserve-zoom".navigation) {
                    tree.zoom(dest_handle);
                } else {
                    tree.zoom(null);
                }
                self.layoutSplits();
            }
            self.showFocusedPane(tab); // T2110

            if (surface.hwnd()) |h| App.deferSetFocus(h); // T48: defer out of WndProc
        },
        .split => {},
    }
}

/// Swap the active pane with the pane in the given direction (fork
/// feature; core SplitTree.swap does the tree work). Focus follows the
/// active surface to its new position.
pub fn swapSplit(self: *Window, goto_target: apprt.action.GotoSplit) void {
    if (self.tab_count == 0) return;
    const alloc = self.app.core_app.alloc;
    const tab = self.active_tab;

    // Hero mode intercepts swap_split: the tree's spatial geometry is
    // invisible while hero is active, so a spatial swap silently mutates
    // the layout the user gets back on exit (reported 2026-07-16 — panes
    // came back in the wrong places, and focus-follows made the selection
    // chase the swapped pane to a surprise tile). up/down move the
    // carousel selection instead — ctrl+shift+arrows is the natural
    // Windows mirror of the Mac hero-nav chord (cmd+shift+arrows) —
    // and left/right do nothing.
    if (self.tab_hero_active[tab]) {
        switch (goto_target) {
            .previous, .up => return self.heroSelect(@as(isize, self.tab_hero_index[tab]) - 1),
            .next, .down => return self.heroSelect(@as(isize, self.tab_hero_index[tab]) + 1),
            .left, .right => return,
        }
    }

    const tree = &self.tab_trees[tab];

    const active_pane = self.tab_active_pane[tab];
    const handle = self.findHandle(tab, active_pane) orelse return;

    const target: SplitTree(PaneView).Goto = switch (goto_target) {
        .previous => .previous,
        .next => .next,
        .up => .{ .spatial = .up },
        .down => .{ .spatial = .down },
        .left => .{ .spatial = .left },
        .right => .{ .spatial = .right },
    };
    // Over the panes on screen (T1827): a swap with a stashed pane would put
    // the focused pane out of sight.
    const dest_view = self.gotoVisible(tab, active_pane, target) orelse return;
    if (dest_view == active_pane) return;
    const dest = self.findHandle(tab, dest_view) orelse return;

    const new_tree = tree.swap(alloc, handle, dest) catch |err| {
        log.err("failed to swap splits: {}", .{err});
        return;
    };
    var old_tree = self.tab_trees[tab];
    self.tab_trees[tab] = new_tree;
    old_tree.deinit();
    // A swap trades places in a pane-tab group (T4303, Mac).
    pane_tabs.tradeMarks(active_pane, dest_view);

    self.layoutSplits();
    if (active_pane.hwnd()) |h| App.deferSetFocus(h); // T48: defer out of WndProc
}

/// Resize the nearest split in the given direction by the given pixel amount.
///
/// T1129: this is a divider drag arriving by keyboard, so it goes through the
/// SAME solver a mouse drag does — the divider moves by `rs.amount` pixels
/// inside its own region and every OTHER boundary in the tab holds its
/// absolute position. It used to hand `SplitTree.resize` a ratio delta, which
/// rescales the moved node's whole subtree: in three columns, ctrl+win+arrow
/// slid divider 2 along under divider 1 — exactly the defect T533 fixed for
/// the mouse and exactly what main's 77d21cb48 fixed on the Mac side.
pub fn resizeSplit(self: *Window, rs: apprt.action.ResizeSplit) void {
    if (self.tab_count == 0) return;
    const tab = self.active_tab;
    const tree = &self.tab_trees[tab];

    const active_pane = self.tab_active_pane[tab];
    const handle = self.findHandle(tab, active_pane) orelse return;

    const layout: SplitTree(PaneView).Split.Layout = switch (rs.direction) {
        .left, .right => .horizontal,
        .up, .down => .vertical,
    };

    // The split this gesture moves: the nearest ancestor of the focused pane
    // whose divider lies on this axis. Same node `SplitTree.resize` picked,
    // stepping over splits a stash collapsed (T1827) - their divider is not
    // on screen, and moving one would only shift a stashed pane's slot.
    const target = pane_stash.nearestShowingSplit(tree.*, layout, handle) orelse return;
    self.adoptDisplayedRatios();
    const ratio: f32 = switch (tree.nodes[target.idx()]) {
        .leaf => return,
        .split => |sp| @floatCast(sp.ratio),
    };

    // The node's OWN region, never the surface (T495): a nested split's ratio
    // is relative to its sub-rectangle, so a step measured against the whole
    // window would move a nested divider by the wrong distance.
    const region = self.splitRegionRect(target) orelse return;
    const start, const end = switch (layout) {
        .horizontal => .{ region.left, region.right },
        .vertical => .{ region.top, region.bottom },
    };
    const sign: i32 = switch (rs.direction) {
        .left, .up => -1,
        .right, .down => 1,
    };
    // A held key is ONE gesture: every press re-solves from the tree as it was
    // when the run began, so eighty presses out and back land on the pixels
    // they started on instead of drifting an f16's worth each time.
    var nodes: [MAX_DRAG_NODES]split_resize.Node = undefined;
    const n = self.snapshotNodes(&nodes);
    var adjustments: [split_resize.MAX_ADJUSTMENTS]split_resize.Adjust = undefined;
    const count = if (n > 0) self.kbd_resize.step(
        nodes[0..n],
        @intCast(tab),
        @intFromEnum(target),
        start,
        end,
        self.stackGapPx(),
        sign * @as(i32, rs.amount),
        &adjustments,
    ) else 0;

    if (count == 0) {
        // No gesture (a tree too big to snapshot): move this one divider by
        // itself, which is still right for a single split and is what this did
        // before the gesture existed.
        const solo = split_resize.nudgeRatio(
            &.{},
            0,
            start,
            end,
            ratio,
            self.stackGapPx(),
            sign * @as(i32, rs.amount),
        );
        self.setSplitRatio(self.active_tab, @intFromEnum(target), solo);
    } else for (adjustments[0..count]) |a| {
        self.setSplitRatio(self.active_tab, a.handle, a.ratio);
    }

    self.layoutSplits();
    // T110: a divider moved by keyboard is as much a layout change as one
    // moved by the mouse (which persists at drag end), so it has to survive a
    // restore too.
    self.app.markLayoutDirty();
}

/// Equalize all splits in the active tab.
pub fn equalizeSplits(self: *Window) void {
    self.equalizeSplitsOnly(null);
}

/// Equalize the active tab's splits laid out `only` that way (every split
/// when null); the other direction keeps its ratios. A divider's
/// double-click passes its own layout (T2285, Mac 6362115c8).
pub fn equalizeSplitsOnly(self: *Window, only: ?SplitTree(PaneView).Split.Layout) void {
    if (self.tab_count == 0) return;
    const alloc = self.app.core_app.alloc;
    const tab = self.active_tab;

    if (pane_stash.stashedCount(self.tab_trees[tab]) > 0) {
        // Equalize what is ON SCREEN (T1827, Mac `applyingToVisible`): the
        // shared `equalize` weighs every leaf, so a stashed pane would still
        // claim its share of the window. Equalize the visible arrangement,
        // then lift its ratios back; collapsed splits keep theirs, so a
        // restored pane returns at the size it left.
        var vis = pane_stash.visibleClone(self.tab_trees[tab], alloc) catch return;
        defer vis.deinit();
        var eq = vis.equalizeOnly(alloc, only) catch return;
        defer eq.deinit();
        pane_stash.liftRatios(&self.tab_trees[tab], eq);
        self.layoutSplits();
        self.app.markLayoutDirty();
        return;
    }
    const new_tree = self.tab_trees[tab].equalizeOnly(alloc, only) catch return;
    // Swap-then-release (T1356), same rule as everywhere else.
    var old_tree = self.tab_trees[tab];
    self.tab_trees[tab] = new_tree;
    old_tree.deinit();
    self.layoutSplits();
    self.app.markLayoutDirty(); // T110: equalized ratios must survive restore
}

/// Toggle zoom on the active split surface.
pub fn toggleSplitZoom(self: *Window) void {
    if (self.tab_count == 0) return;
    const tab = self.active_tab;
    var tree = &self.tab_trees[tab];

    // More than one pane ON SCREEN (T1827): zooming the only visible pane of
    // a tab whose others are stashed would zoom into what is already shown.
    if (!pane_stash.isVisiblySplit(tree.*)) return;

    const active_pane = self.tab_active_pane[tab];
    const handle = self.findHandle(tab, active_pane) orelse return;

    if (tree.zoomed) |z| {
        if (z == handle) {
            tree.zoom(null);
        } else {
            tree.zoom(handle);
        }
    } else {
        tree.zoom(handle);
    }
    self.layoutSplits();
}

/// Stash `pane`: take it out of its tab's layout without ending it (T1827,
/// Mac `stashPane`). It stays a leaf of the tree - still running, still
/// targetable by every verb, still listed - and its split collapses into the
/// sibling. Idempotent: stashing a stashed pane succeeds and changes nothing,
/// which is Mac's `+stash` contract.
///
/// Refused when it would leave nothing on screen (`LastVisiblePane`). When
/// the pane held keyboard focus, focus moves to the neighbor a close would
/// pick; when it did not (a CLI stash of a background pane), focus is left
/// exactly where it is, like every `ghoztty +...` verb.
pub fn stashPane(self: *Window, pane: *PaneView) StashError!void {
    // Mac refuses here too: the Quick Terminal has no pane sidebar, so a
    // pane stashed in it would have nowhere to be seen or brought back from.
    if (self.is_quick_terminal) return error.QuickTerminal;
    const tab = self.findTabIndex(pane) orelse return error.NotInTree;
    if (pane_stash.isStashed(pane)) return;
    try pane_stash.checkStash(self.tab_trees[tab], pane);

    // A pane tab is untabbed first (T4303, Mac): it leaves its group for a
    // place of its own beside it, so it comes back from the stash as a pane
    // and the group's span stays its tabs alone. The tab before it comes on
    // show in the group's place, and takes the caret if it had it.
    var tab_heir: ?*PaneView = null;
    if (pane_tabs.inGroup(pane)) {
        // The heir by `leave`'s rule, read before the group can dissolve.
        var buf: [pane_tabs.max_tabs]*PaneView = undefined;
        const ms = pane_tabs.members(self.tab_trees[tab], pane.tab_group, &buf);
        if (pane.tab_shown) if (std.mem.indexOfScalar(*PaneView, ms, pane)) |at| {
            tab_heir = if (at > 0) ms[at - 1] else if (at + 1 < ms.len) ms[at + 1] else null;
        };
        const untabbed = pane_tabs.untab(self.tab_trees[tab], self.app.core_app.alloc, pane, .right) catch |err| {
            log.err("stash: untab failed: {}", .{err});
            return error.NotInTree;
        };
        var old_tree = self.tab_trees[tab];
        self.tab_trees[tab] = untabbed;
        old_tree.deinit();
    }

    // Decide focus against the CURRENT layout, before the pane leaves it.
    const was_active = self.tab_active_pane[tab] == pane;
    var next: ?*PaneView = if (was_active) blk: {
        if (tab_heir) |h| break :blk h;
        const n = self.gotoVisible(tab, pane, .previous) orelse self.gotoVisible(tab, pane, .next);
        break :blk if (n == pane) null else n;
    } else null;
    const had_keyboard = paneHasKeyboardFocus(pane);

    // The tab's rows before the stash, for where the caret may go (T2127).
    var rows_arena = std.heap.ArenaAllocator.init(self.app.core_app.alloc);
    defer rows_arena.deinit();
    const rows_before = if (next != null) self.stackRowsOf(rows_arena.allocator(), tab) catch null else null;

    pane_stash.mark(pane);
    _ = pane_stash.normalize(&self.tab_trees[tab]);
    // Never into a strip of a collapsed row (T2127, Mac 2811a3043): focusing
    // it would bring it back out. The close's rule, `closeSplitPane`.
    if (next) |candidate| if (rows_before) |before| {
        next = self.paneOnShowAfter(tab, candidate, before, rows_arena.allocator()) orelse candidate;
    };
    if (next) |n| self.tab_active_pane[tab] = n;
    self.heroOnTreeChanged(tab);
    if (tab == self.active_tab) self.layoutSplits();
    if (had_keyboard) if (next) |n| if (n.hwnd()) |h| App.deferSetFocus(h); // T48
    self.app.markLayoutDirty();
    log.info("stashed pane in tab={} visible={}", .{ tab, self.visibleLeafCount(tab) });
}

/// Why `stashPane` refused.
pub const StashError = pane_stash.StashError || error{QuickTerminal};

/// Put a stashed `pane` back in the slot it left (T1827, Mac `restorePane`).
/// With `focus` it also becomes the tab's active pane, its tab is selected and
/// its window raised; without it nothing about focus changes (a CLI restore
/// without `--focus`). Restoring a pane that is not stashed succeeds.
pub fn restorePane(self: *Window, pane: *PaneView, focus: bool) void {
    const tab = self.findTabIndex(pane) orelse return;
    if (pane_stash.isStashed(pane)) {
        pane_stash.unmark(pane);
        self.heroOnTreeChanged(tab);
        if (tab == self.active_tab) self.layoutSplits();
        self.app.markLayoutDirty();
        log.info("restored pane in tab={} visible={}", .{ tab, self.visibleLeafCount(tab) });
    }
    if (focus) {
        self.tab_active_pane[tab] = pane;
        if (tab != self.active_tab) {
            _ = self.showPaneTab(pane); // T4303: a hidden pane tab comes on show
            self.selectTabIndex(tab);
        } else {
            self.showFocusedPane(tab); // T2110: a sidebar row's tucked pane
            if (pane.hwnd()) |h| App.deferSetFocus(h); // T48
        }
    }
}

/// Re-stash a just-restored tab the way the session manifest recorded it
/// (T1838). `recorded` pairs each restored pane with its recorded stash
/// index; it is reordered in place. Panes go straight to stashed without the
/// focus dance `stashPane` does — nothing has been shown yet — but the tab's
/// active pane must not be one of them, or the tab would come up focused on a
/// pane nobody can see. The first layout pass sizes each stashed pane to its
/// real slot (`placeStashed`), exactly as for a pane stashed live. Session
/// close intent is never touched: this is layout, not a close.
pub fn applyRecordedStash(self: *Window, tab: usize, recorded: []pane_stash.Recorded(PaneView)) void {
    if (recorded.len == 0 or tab >= self.tab_count) return;
    _ = pane_stash.applyRecorded(&self.tab_trees[tab], recorded);
    if (pane_stash.isHidden(self.tab_active_pane[tab])) {
        var it = self.tab_trees[tab].iterator();
        while (it.next()) |entry| {
            if (pane_stash.isStashed(entry.view)) continue;
            self.tab_active_pane[tab] = entry.view;
            break;
        }
    }
    self.heroOnTreeChanged(tab);
    if (tab == self.active_tab) self.layoutSplits();
    log.info("restored stash in tab={} stashed={} visible={}", .{
        tab,
        pane_stash.stashedCount(self.tab_trees[tab]),
        self.visibleLeafCount(tab),
    });
}

/// Re-group a just-restored tab's pane tabs the way the session manifest
/// recorded them (T4306, Mac `withTabs`). Call it after `applyRecordedStash`.
/// The tab's focused pane must be on show, so a pane that came back as a tab
/// behind another hands the focus to its group's shown one. Like the stash,
/// this is layout, so session close intent is never touched.
pub fn applyRecordedTabs(self: *Window, tab: usize, recorded: []const pane_tabs.Recorded(PaneView)) void {
    if (recorded.len == 0 or tab >= self.tab_count) return;
    pane_tabs.applyRecorded(&self.tab_trees[tab], recorded);
    const active = self.tab_active_pane[tab];
    if (pane_tabs.isInactive(active))
        self.tab_active_pane[tab] = pane_tabs.activeTab(self.tab_trees[tab], active);
    self.heroOnTreeChanged(tab);
    if (tab == self.active_tab) self.layoutSplits();
    var grouped: usize = 0;
    var it = self.tab_trees[tab].iterator();
    while (it.next()) |entry| {
        if (pane_tabs.inGroup(entry.view)) grouped += 1;
    }
    log.info("restored pane tabs in tab={} recorded={} grouped={} visible={}", .{
        tab,
        recorded.len,
        grouped,
        self.visibleLeafCount(tab),
    });
}

/// The `stash_pane` keybind: stash the active tab's focused pane. False -
/// "not performed", so the key falls through - when there is nothing to
/// stash or it is the last pane on screen (Mac beeps; a refused binding is
/// the Windows equivalent the rest of the actions use).
pub fn stashFocusedPane(self: *Window) bool {
    if (self.tab_count == 0) return false;
    self.stashPane(self.tab_active_pane[self.active_tab]) catch return false;
    return true;
}

/// The `restore_stashed_pane` keybind: bring back the top of the active
/// tab's stash and focus it. False when nothing is stashed.
pub fn restoreTopStashedPane(self: *Window) bool {
    if (self.tab_count == 0) return false;
    const top = pane_stash.topStashed(self.tab_trees[self.active_tab]) orelse return false;
    self.restorePane(top, true);
    return true;
}

/// Whether keyboard focus is in `pane` (its HWND or a child of it). GUI
/// thread only: `GetFocus` answers for the calling thread's input queue.
pub fn paneHasKeyboardFocus(pane: *PaneView) bool {
    const h = pane.hwnd() orelse return false;
    const f = w32.GetFocus() orelse return false;
    return f == h or w32.IsChild(h, f) != 0;
}

/// The action tags `performViewerBindingAction` has an arm for, spelled once
/// so the comptime block below can hold them against
/// `viewer_accel.nativeTag`. Keep this in step with that switch.
pub const viewer_dispatch_tags = [_]std.meta.Tag(input.Binding.Action){
    .quit,
    .new_window,
    .new_tab,
    .close_surface,
    .close_tab,
    .close_window,
    .close_all_windows,
    .previous_tab,
    .next_tab,
    .last_tab,
    .goto_tab,
    .move_tab,
    .new_split,
    .goto_split,
    .swap_split,
    .resize_split,
    .equalize_splits,
    .toggle_split_zoom,
    .toggle_hero_mode,
    .goto_window,
    .toggle_rearrange_mode,
    .toggle_pane_sidebar,
    .stash_pane,
    .restore_stashed_pane,
    .toggle_fullscreen,
    .toggle_maximize,
    .toggle_window_decorations,
    .reset_window_size,
    .toggle_tab_overview,
    .toggle_command_palette,
    .open_config,
    .reload_config,
    .prompt_window_title,
};

comptime {
    // The forwarded set and the switch below are two spellings of one
    // decision, and they used to be kept in step by hand with a runtime
    // `log.warn` in the `else` arm as the only alarm. That alarm fires into a
    // log nobody reads while the user's chord does nothing, which is exactly
    // how `reset_window_size` and `toggle_tab_overview` stayed unreachable
    // from a focused viewer after T126 added `toggle_hero_mode` beside them
    // (T682). Asserted here instead: a forwarded action with no arm — or an
    // arm for something the list does not admit — fails the win32 build.
    //
    // The sweep is |actions| × |arms| ≈ 4k branches, well past the default
    // quota.
    @setEvalBranchQuota(50_000);
    for (std.enums.values(std.meta.Tag(input.Binding.Action))) |tag| {
        var dispatched = false;
        for (viewer_dispatch_tags) |handled| {
            if (handled == tag) dispatched = true;
        }
        if (viewer_accel.nativeTag(tag) != dispatched) @compileError(
            "viewer_accel.native and Window.performViewerBindingAction " ++
                "disagree about ." ++ @tagName(tag),
        );
    }
}

/// Perform a bound action ON BEHALF OF a viewer pane (T394). This is the
/// dispatch half of viewer accelerator forwarding: a viewer has no core
/// surface, so a matched chord cannot ride `performBindingAction` — instead
/// the actions land here, on the SAME Window/App machinery the core path
/// reaches, addressed at the viewer's own pane (`close_surface` closes the
/// viewer, `new_split` splits off it).
///
/// The action vocabulary is `viewer_accel.native` — the actions with a
/// handler that knows the focused pane may be a viewer — and this switch
/// must handle everything that list admits, which `viewer_dispatch_tags`
/// asserts at compile time. Returns false for an action outside it; the
/// rest of the non-terminal actions reach the core through
/// `viewerChord` (T1803).
///
/// Callers beware: the closing arms (`close_surface`, `close_tab`,
/// `close_window`, …) free the pane — and with it the ViewerPane and its
/// HWND — before returning. Nothing pane-owned may be touched afterwards.
pub fn performViewerBindingAction(
    self: *Window,
    pane: *PaneView,
    action: input.Binding.Action,
) bool {
    if (!viewer_accel.native(action)) return false;
    switch (action) {
        .quit => _ = self.app.performAction(.app, .quit, {}) catch |err| {
            log.err("viewer chord quit failed err={}", .{err});
        },

        // Mirrors the App arm: New Window on a remote window opens on the
        // SAME machine, and a failed re-dial says so rather than silently
        // opening a local window (T68).
        .new_window => {
            // A window opened by hand gets its own gradient (T1832).
            const variant = self.app.newWindowDeskVariant();
            if (self.remote_machine != null) {
                _ = self.app.openRemoteWindowFrom(self, .{ .desk_variant = variant }) catch |err| {
                    log.warn("viewer chord: new window on remote parent failed err={}", .{err});
                    self.app.showRemoteOpenFailed(self, err);
                };
            } else _ = self.app.createWindow(.{ .desk_variant = variant }) catch |err| {
                log.err("viewer chord: new window failed err={}", .{err});
            };
        },

        .new_tab => self.newTab(),

        .close_surface => self.closeSplitPane(pane),
        .close_tab => |mode| self.closeTabMode(switch (mode) {
            .this => .this,
            .other => .other,
            .right => .right,
        }, pane),
        .close_window => {
            if (self.confirmCloseIfNeeded()) self.close();
        },
        .close_all_windows => _ = self.app.performAction(.app, .close_all_windows, {}) catch |err| {
            log.err("viewer chord close_all_windows failed err={}", .{err});
        },

        // A viewer's own tabs first (T4304, Mac `ViewerKeyFallback`): a pane
        // tab group steps; a pane alone leaves the key to the window's tabs.
        .previous_tab => if (!self.stepPaneTab(pane, -1)) {
            _ = self.selectTab(.previous);
        },
        .next_tab => if (!self.stepPaneTab(pane, 1)) {
            _ = self.selectTab(.next);
        },
        .last_tab => _ = self.selectTab(.last),
        .goto_tab => |n| _ = self.gotoTab(@enumFromInt(n)),
        .move_tab => |amount| self.moveTab(amount),

        .new_split => |direction| {
            // `.auto` splits along the pane's larger axis, the same rule the
            // core applies from its screen size — read here off the host
            // window, falling back to `right` when there is nothing to
            // measure yet.
            const dir: SplitTree(PaneView).Split.Direction = switch (direction) {
                .right => .right,
                .left => .left,
                .down => .down,
                .up => .up,
                .auto => auto: {
                    const hwnd = pane.hwnd() orelse break :auto .right;
                    var r: w32.RECT = undefined;
                    if (w32.GetClientRect(hwnd, &r) == 0) break :auto .right;
                    break :auto if (r.bottom - r.top > r.right - r.left) .down else .right;
                },
            };
            // A split by hand: the sidebar's + repeats it (T2323).
            pane_sidebar_add.noteManualSplit(dir);
            _ = self.newSplitAt(pane, dir, 0.5) catch |err| {
                log.err("viewer chord: split failed err={}", .{err});
            };
        },
        .goto_split => |direction| self.gotoSplit(switch (direction) {
            .previous => .previous,
            .next => .next,
            .up => .up,
            .left => .left,
            .down => .down,
            .right => .right,
        }),
        .swap_split => |direction| self.swapSplit(switch (direction) {
            .previous => .previous,
            .next => .next,
            .up => .up,
            .left => .left,
            .down => .down,
            .right => .right,
        }),
        .resize_split => |param| self.resizeSplit(.{
            .amount = param[1],
            .direction = switch (param[0]) {
                .up => .up,
                .down => .down,
                .left => .left,
                .right => .right,
            },
        }),
        .equalize_splits => self.equalizeSplits(),
        .toggle_split_zoom => self.toggleSplitZoom(),
        // Hero mode is window-scoped and needs no terminal underneath: a
        // viewer already gets a carousel tile (T397) and already answers the
        // hero nav chords, so the toggle belongs here too (T126).
        .toggle_hero_mode => self.toggleHeroMode(),
        .goto_window => |step| self.app.gotoWindow(self, switch (step) {
            .previous => .previous,
            .next => .next,
        }),
        // Rearrange mode is window-scoped for the same reason, and a viewer
        // pane is one of the panes you would want to move (T1524).
        .toggle_rearrange_mode => self.toggleRearrangeMode(),
        .toggle_pane_sidebar => self.togglePaneSidebar(),
        // The viewer itself is put away, not the host terminal the core
        // would perform it through (T1803). Refused (last pane on screen)
        // is not performed, as from a terminal.
        .stash_pane => self.stashPane(pane) catch |err| {
            log.info("viewer chord stash_pane refused: {}", .{err});
            return false;
        },
        .restore_stashed_pane => return self.restoreTopStashedPane(),

        .toggle_fullscreen => self.toggleFullscreenFrom(.viewer_chord),
        .toggle_maximize => {
            if (self.hwnd) |hwnd| {
                _ = w32.ShowWindow(hwnd, if (w32.IsZoomed(hwnd) != 0)
                    w32.SW_RESTORE
                else
                    w32.SW_MAXIMIZE);
            }
        },
        .toggle_window_decorations => self.toggleWindowDecorations(),

        // The App arm reaches the window through a core surface, which a
        // viewer has not — so this performs the same action on `self`, via
        // the one method both paths share, rather than restating the default
        // (T682).
        .reset_window_size => self.resetToDefaultSize(),

        // The overview on this platform is hero mode (T708), and hero mode is
        // window-scoped - so this takes the same route `toggle_hero_mode`
        // does above rather than the App arm, which reaches a window through
        // a core surface a viewer has not got.
        .toggle_tab_overview => self.toggleHeroMode(),

        // The palette UI is owned by a terminal Surface, so it opens on one
        // of this window's terminals (the active tab's first, by preference).
        // A window with no terminal pane at all has nowhere to draw it —
        // logged, not fatal, and the chord stays claimed either way.
        .toggle_command_palette => {
            if (self.anyTerminalSurface()) |s| {
                s.setCommandPaletteActive(!s.palette_active);
            } else log.info("viewer chord: no terminal pane to host the palette", .{});
        },

        .open_config => _ = self.app.performAction(.app, .open_config, {}) catch |err| {
            log.err("viewer chord open_config failed err={}", .{err});
        },
        .reload_config => _ = self.app.performAction(.app, .reload_config, .{ .soft = false }) catch |err| {
            log.err("viewer chord reload_config failed err={}", .{err});
        },

        .prompt_window_title => self.promptRenameWindow(),

        // `native` admitted it, so this arm being reached is a drift
        // between that list and this switch — visible in the log rather
        // than a silently swallowed chord.
        else => {
            log.warn("viewer chord: unhandled forwarded action {s}", .{@tagName(action)});
            return false;
        },
    }
    return true;
}

/// Route, and with `perform` carry out, the app keybind chord `event` from
/// the focused VIEWER `pane` (T1803, Mac `ViewerKeyFallback.perform`).
/// Returns whether the chord is (or was) taken from the page.
///
/// `perform = false` is the accelerator handler's question, asked while the
/// browser waits; `perform = true` runs when the posted message lands, after
/// the binding is resolved again against the current config. The decision
/// itself is `viewer_accel.route`: our native dispatch for the actions that
/// act on the viewer, the core's non-terminal perform for the other app and
/// window actions, and the page for anything that needs a terminal.
///
/// Callers beware, as for `performViewerBindingAction`: a closing action can
/// free `pane` before this returns.
pub fn viewerChord(self: *Window, pane: *PaneView, event: input.KeyEvent, perform: bool) bool {
    const leaf = CoreApp.bindingForEvent(&self.app.config, event) orelse return false;
    const host = self.anyTerminalSurface();
    const r = viewer_accel.route(&leaf, host != null);
    if (!perform) return r != .pass;
    switch (r) {
        .pass => return false,
        .native => _ = self.performViewerBindingAction(pane, leaf.actionsSlice()[0]),
        .core => _ = self.app.core_app.performBindingForNonTerminal(
            self.app,
            if (host) |s| &s.core_surface else null,
            event,
        ),
    }
    return true;
}

/// The first terminal surface in this window, preferring the active tab —
/// the palette host for a focused viewer (T394), and the surface the core
/// performs a viewer's window-scoped bindings through (T1803). Null in a
/// viewer-only window, and skips a surface whose core is not up yet.
pub fn anyTerminalSurface(self: *Window) ?*Surface {
    if (self.tab_count == 0) return null;
    var it = self.tab_trees[self.active_tab].iterator();
    while (it.next()) |entry| {
        if (entry.view.surface()) |s| if (s.core_surface_ready) return s;
    }
    for (0..self.tab_count) |tab| {
        if (tab == self.active_tab) continue;
        var it2 = self.tab_trees[tab].iterator();
        while (it2.next()) |entry| {
            if (entry.view.surface()) |s| if (s.core_surface_ready) return s;
        }
    }
    return null;
}

/// True for a pane that runs a shell — the predicate `nearestLeaf` searches
/// with when a viewer needs a terminal to inherit from (T538).
pub fn paneIsTerminal(pane: *PaneView) bool {
    return pane.surface() != null;
}

/// The working directory a terminal split off the VIEWER at `handle` should
/// start in, when the viewer itself contributes none (T538). Caller owns the
/// returned slice; null means "nothing here can answer", which leaves the
/// pre-T538 behavior (the core's inheritance, then the shell's own default).
///
/// Two legs, in order:
///
///  1. The app's focused surface, IF it belongs to this window. That is the
///     terminal the user was last typing in, which is what macOS inherits
///     from (`newConfig` → `app.focusedSurface`), and keeping it first means
///     the ordinary case behaves exactly as it did.
///  2. Otherwise the nearest terminal pane in the viewer's own tab. The
///     global focused surface is a poor answer when it names a pane in
///     ANOTHER window — its directory has nothing to do with the window being
///     split, and when nothing is focused at all there is no answer — while
///     the pane the viewer sits beside is almost always the pane it was split
///     off in the first place.
///
/// The directory itself follows T185's rule: the shell's real, current cwd
/// when the shell does not report one (cmd.exe has no prompt hook, so the
/// terminal's own pwd is frozen at its starting directory), else the reported
/// pwd. A cross-machine pane has no local pid to walk, so it answers with the
/// pwd its agent reported — a path on the machine the new session will open
/// on, which is the only one that could be valid there.
pub fn viewerSplitFallbackCwd(
    self: *Window,
    tab: usize,
    handle: SplitTree(PaneView).Node.Handle,
    alloc: Allocator,
) ?[]const u8 {
    const source: *Surface = source: {
        if (self.app.core_app.focusedSurface()) |core| {
            const rt = core.rt_surface;
            if (rt.parent_window == self) break :source rt;
        }
        const pane = self.tab_trees[tab].nearestLeaf(handle, paneIsTerminal) orelse
            return null;
        break :source pane.surface() orelse return null;
    };
    return paneCwd(source, alloc);
}

/// The working directory a new pane should start in when it inherits from
/// `source` — T185's rule, at one site: the shell process's REAL cwd when the
/// shell reports no OSC 7 (cmd.exe has no prompt hook, so the terminal's own
/// pwd stays frozen at its starting directory forever), else the reported one.
/// Null when neither is available.
///
/// Owned by `alloc`. This is the LOCAL answer; a pane whose shell lives behind
/// an agent has its cwd resolved by `inheritedCwd` instead, which asks the
/// machine the new session will actually open on.
pub fn paneCwd(source: *Surface, alloc: Allocator) ?[]const u8 {
    if (source.livePwd(alloc)) |live| return live;
    return source.core_surface.pwd(alloc) catch null;
}

test "T3485 viewer_dispatch_tags names each forwarded action once" {
    // A tag listed twice is a forwarded action the switch below handles
    // once: harmless today, but it means the list stopped being the one
    // spelling of the forwarded set the comptime block relies on.
    for (viewer_dispatch_tags, 0..) |a, i| {
        for (viewer_dispatch_tags[i + 1 ..]) |b| try std.testing.expect(a != b);
    }
    try std.testing.expect(viewer_dispatch_tags.len > 0);
}