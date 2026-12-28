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
const window_pane_header_cmds = @import("window_pane_header_cmds.zig");
const window_pane_header = @import("window_pane_header.zig");
const window_broadcast = @import("window_broadcast.zig");

const InitOptions = Window.InitOptions;
const MAX_TABS = Window.MAX_TABS;
const RemoteDialed = Window.RemoteDialed;
const applyBackgroundBlur = Window.applyBackgroundBlur;
const applyChromeTheme = Window.applyChromeTheme;
const creationDpi = Window.creationDpi;
const ghostOpaqueRequested = Window.ghostOpaqueRequested;
const ghostRequested = Window.ghostRequested;
const log = Window.log;

/// Initialize the Window by creating the top-level HWND and tab bar font.
pub fn init(self: *Window, app: *App, options: InitOptions) !void {
    // The new-window sidebar defaults persist across a restart (T1847).
    // `macos-pane-sidebar` decides how they start (T2588).
    PaneSidebar.loadRemembered(app.core_app.alloc, app.config.@"macos-pane-sidebar");
    // A light/dark or accent change made while no window was open had nobody
    // to hear its broadcast, so a new window starts from a live read (T2993).
    system_colors.invalidate();
    self.* = .{
        .app = app,
        .is_quick_terminal = options.is_quick_terminal,
        .pending_surface_overrides = options.surface_overrides,
        .background_first_show = options.background or ghostRequested(),
        .ghost = ghostRequested(),
        .ghost_opaque = ghostOpaqueRequested(),
        .pane_sidebar_expanded = PaneSidebar.remembered.expanded,
        .pane_sidebar_hidden = PaneSidebar.remembered.hidden,
        .pane_sidebar_width_dip = PaneSidebar.remembered.width_dip,
        .desk_variant = options.desk_variant,
    };

    // T1343 measurement switches, read once per window: `GHOZTTY_PERF` turns
    // the drag clock on (same env every other measurement on this thread uses),
    // `GHOZTTY_DRAG_SERIAL_WAIT` puts the pre-T1343 per-pane frame wait back so
    // the harness can measure both shapes on one build.
    self.drag_perf_on = std.process.hasNonEmptyEnvVarConstant("GHOZTTY_PERF");
    self.frame_wait_serial = std.process.hasNonEmptyEnvVarConstant("GHOZTTY_DRAG_SERIAL_WAIT");
    self.drag_hold_off = std.process.hasNonEmptyEnvVarConstant(drag_hold.no_hold_env);
    self.frame_wait_any = std.process.hasNonEmptyEnvVarConstant("GHOZTTY_RESIZE_WAIT_ANY");
    self.keep_vacated_gutters = std.process.hasNonEmptyEnvVarConstant("GHOZTTY_KEEP_VACATED_GUTTERS");
    self.clear_whole_gutters = std.process.hasNonEmptyEnvVarConstant("GHOZTTY_CLEAR_WHOLE_GUTTERS");
    self.overlays_after_bands = std.process.hasNonEmptyEnvVarConstant("GHOZTTY_OVERLAYS_AFTER_BANDS");
    // T2442's slow frames, for stack-fold-slide.ps1 -SlowFrames.
    if (std.process.parseEnvVarInt("GHOZTTY_STACK_SLIDE_DT_MS", u32, 10)) |ms| {
        self.stack_slide_dt_ms = @floatFromInt(ms);
    } else |_| {}
    // T1345's control, read the same way and for the same reason: the pre-fix
    // chrome fan-out, so both shapes are measurable on one build.
    chrome_fanout.state.legacy = std.process.hasNonEmptyEnvVarConstant(
        "GHOZTTY_CHROME_FANOUT_LEGACY",
    );

    // Stable layout identity (T338), before anything can capture a layout.
    // A malformed recorded value is discarded rather than adopted: a bad key
    // costs the user this window's restorability either way, and generating a
    // fresh one at least keeps the store's keys well-formed.
    if (options.layout_uuid) |u| {
        if (pane_id.isValid(u)) {
            @memcpy(&self.layout_uuid, u);
        } else {
            log.warn("ignoring malformed layout uuid (len={d})", .{u.len});
            _ = pane_id.generate(&self.layout_uuid);
        }
    } else {
        _ = pane_id.generate(&self.layout_uuid);
    }

    // A workspace that starts PARKED in single-window mode (T3191) has no
    // window of its own: it adopts the shared one when it is put on show.
    // Its panes are created under the app's park host meanwhile.
    if (!options.parked) try self.createTopLevel(app, .{
        .is_quick_terminal = options.is_quick_terminal,
        .initial_size = options.initial_size,
        .force_opaque = options.force_opaque,
    }) else if (app.workspaces.active) |shared| {
        // Born parked (T3193): it is laid out at the shared window's size,
        // so it takes that window's scale too - the one it will be shown at.
        self.scale = shared.scale;
    }

    // Don't show the window yet — addTab() will show the child
    // surface which triggers ShowWindow on the parent as needed.
    // Showing the parent before the terminal is ready can cause
    // timing issues with ConPTY.

    // Every regular window is IPC-addressable under one canonical name:
    // `+new-window --target` when given, else auto-generated `window-N`
    // (Mac windowName semantics). Quick terminals are not listable targets.
    if (!options.is_quick_terminal) register: {
        const gpa = app.core_app.alloc;

        // T121: an ADOPTED name — a persisted session-restore name, or an
        // explicit `+new-window --target=` — RESERVES its number before
        // anything is minted. The auto allocator restarts at zero every app
        // launch while restore re-adopts names minted by a PREVIOUS run, so
        // without this a run that restored `window-3` mints `window-3` again
        // on its third fresh window: two live windows holding one target
        // name, with `+close`/`+rename` routed to whichever registered first.
        // An adopted name of "" is not a name (T896). A manifest entry can
        // record an empty `ipc_name` — a hand-edited file, or a producer that
        // spells "no name" as a blank string — and adopting it registers the
        // empty string: the window then reports a blank `target` in `+list`
        // that no `--target=` can reach, which is the same nameless-window
        // symptom the collision fallback below exists to prevent. Treat it as
        // absent and mint one.
        const adopted: ?[]const u8 = if (options.ipc_name) |n|
            (if (n.len == 0) null else n)
        else
            null;

        if (adopted) |n| app.ipcReserveWindowName(n);

        // Claim a name this window actually HOLDS. `register` keeps the
        // incumbent when a name is already taken, so recording the string
        // regardless would leave `+list` reporting a `target` that routes to
        // a different window — the same duplicate, one step further along.
        // An adopted name that is already held falls back to a minted one
        // (the Mac's restored window likewise keeps its own name rather than
        // becoming a second holder). Bounded, because a PANE can be named
        // `window-N` too and the allocator does not know about pane names.
        const claimed: []u8 = claim: for (0..8) |attempt| {
            const name: []u8 = if (attempt == 0 and adopted != null)
                gpa.dupe(u8, adopted.?) catch break :register
            else
                app.ipcNextWindowName() catch break :register;
            const result = app.ipcRegisterChecked(name, .{ .window = self }) catch |err| {
                log.warn("IPC window registration failed err={}", .{err});
                gpa.free(name);
                break :register;
            };
            switch (result) {
                .registered => break :claim name,
                .already_held => {
                    log.warn(
                        "IPC window name '{s}' is already held by another target; minting a fresh one",
                        .{name},
                    );
                    // T1772: remember the adopted name it was refused, so the
                    // window can take it back if the holder goes (the late
                    // restore's stand-in window, closed right after).
                    if (attempt == 0 and adopted != null and self.ipc_name_wanted == null)
                        self.ipc_name_wanted = name
                    else
                        gpa.free(name);
                },
            }
        } else break :register;
        self.ipc_name = claimed;
    }
}

/// Take the adopted name this window was refused at registration, now that
/// whoever held it may have let go (T1772). True when the window now holds
/// it - `ipc_name` then names it and the minted fallback is dropped. False,
/// with nothing changed, when it wanted nothing or the name is still held.
pub fn reclaimWantedIpcName(self: *Window) bool {
    const wanted = self.ipc_name_wanted orelse return false;
    const current = self.ipc_name orelse return false;
    const result = self.app.ipcRename(.{ .window = self }, current, wanted) catch return false;
    if (result != .registered) return false;
    log.info("IPC window '{s}' takes back its restored name '{s}'", .{ current, wanted });
    self.app.core_app.alloc.free(current);
    self.ipc_name = wanted;
    self.ipc_name_wanted = null;
    return true;
}

pub fn freeWantedIpcName(self: *Window) void {
    if (self.ipc_name_wanted) |n| {
        self.app.core_app.alloc.free(n);
        self.ipc_name_wanted = null;
    }
}

/// What `createTopLevel` needs from the options a window was built with.
pub const TopLevelOptions = struct {
    is_quick_terminal: bool = false,
    initial_size: ?ViewerPane.PopupSize = null,
    force_opaque: bool = false,
};

/// Create this controller's own top-level HWND and bind it (T3191, split out
/// of `init`): every window's, and in single-window mode the first
/// workspace's, or one promoted after the shared window closed under the
/// others. A parked workspace never calls it - it adopts the shared HWND.
pub fn createTopLevel(self: *Window, app: *App, options: TopLevelOptions) !void {
    // WS_CLIPCHILDREN is load-bearing, not hygiene (T1031). Without it the
    // container's own drawing — the caption, the tab strip, the divider bands,
    // and every parent-side erase Windows schedules when a child moves — is
    // free to land on the pixels a pane child owns. During a divider drag or a
    // window-edge drag that is a flat background flash over the terminal on
    // every motion tick, which is exactly what "the panes flicker fairly
    // badly" was. The panes and the bands TILE the content area (T155), so
    // clipping children out of the parent DC removes nothing the parent needs
    // to paint: a band lives in a parent-owned gap, never under a pane.
    const clip = w32.WS_CLIPCHILDREN;
    const style: u32 = clip | if (options.is_quick_terminal)
        w32.WS_POPUP
    else if (app.config.@"window-decoration" == .none)
        // Borderless but still resizable: thin sizing frame, no title bar.
        w32.WS_POPUP | w32.WS_THICKFRAME
    else
        w32.WS_OVERLAPPEDWINDOW;
    const ex_style: u32 = if (options.is_quick_terminal)
        w32.WS_EX_TOOLWINDOW
    else if (self.ghost and self.ghost_opaque)
        w32.WS_EX_TOOLWINDOW | w32.WS_EX_NOACTIVATE
    else if (self.ghost)
        w32.WS_EX_LAYERED | w32.WS_EX_TRANSPARENT | w32.WS_EX_TOOLWINDOW | w32.WS_EX_NOACTIVATE
    else
        0;

    // Cascade non-quick-terminal windows: stack each new window 30px
    // down/right of the most recently created window. Stops once the
    // offset would push the window off the work area, then resets.
    // Quick terminals are positioned by QuickTerminal.calculateRects.
    const cascade_step: i32 = 30;
    var cx: i32 = w32.CW_USEDEFAULT;
    var cy: i32 = w32.CW_USEDEFAULT;

    // Outer creation size (T85): explicit window-width/height config wins
    // (the core sends `initial_size` which resizes after creation, so keep
    // the plain default and let it), else the remembered last user-chosen
    // size (clamped to the primary work area), else the built-in default.
    //
    // Both sizes are converted to the scale the window opens at (T1971): the
    // default is 800x600 DEVICE-INDEPENDENT pixels, and the memory records the
    // DPI it was measured at. Before, both were raw pixels, so on a 200%
    // desktop - the user's Cloud PC - every unrecorded window opened at a
    // quarter of the intended area, and a size remembered from a 100% Remote
    // Desktop connection came back at half size on the next one.
    const open_dpi = creationDpi(app);
    var width: i32 = window_placement.scaleDim(window_placement.DEFAULT_DIP_W, window_placement.BASE_DPI, open_dpi);
    var height: i32 = window_placement.scaleDim(window_placement.DEFAULT_DIP_H, window_placement.BASE_DPI, open_dpi);
    var remembered_maximized: ?bool = null;
    if (!options.is_quick_terminal) {
        const config_sized = app.config.@"window-width" > 0 and
            app.config.@"window-height" > 0;
        if (!config_sized) {
            if (window_memory.load(app.core_app.alloc)) |loaded| {
                var remembered = loaded;
                if (loaded.dpi) |d| {
                    remembered.width = window_placement.scaleDim(loaded.width, d, open_dpi);
                    remembered.height = window_placement.scaleDim(loaded.height, d, open_dpi);
                }
                var work: w32.RECT = .{ .left = 0, .top = 0, .right = 0, .bottom = 0 };
                const clamped = if (w32.SystemParametersInfoW(
                    w32.SPI_GETWORKAREA,
                    0,
                    @ptrCast(&work),
                    0,
                ) != 0) window_memory.clampToWorkArea(
                    remembered,
                    work.right - work.left,
                    work.bottom - work.top,
                ) else remembered;
                width = clamped.width;
                height = clamped.height;
                remembered_maximized = remembered.maximized;
            }
        }
    }
    // An adopted popup asked for a specific PAGE size (T163), which outranks
    // everything above — including `maximize`, because a maximized sign-in
    // popup is exactly the "looks broken" case the request exists to avoid.
    // `AdjustWindowRectEx` turns the content size into the outer size; a
    // failure there leaves the content size, which is small by at most the
    // frame.
    if (options.initial_size) |want| {
        var rc: w32.RECT = .{ .left = 0, .top = 0, .right = want.w, .bottom = want.h };
        if (w32.AdjustWindowRectEx(&rc, style, 0, ex_style) != 0) {
            width = rc.right - rc.left;
            height = rc.bottom - rc.top;
        } else {
            width = want.w;
            height = want.h;
        }
    }
    // `maximize` config (on by default since T2342) outranks the memory; the
    // remembered/config size stays the restored size underneath.
    self.start_maximized = window_placement.startMaximized(.{
        .config_maximize = app.config.maximize,
        .remembered_maximized = remembered_maximized,
        .is_quick_terminal = options.is_quick_terminal,
        .has_initial_size = options.initial_size != null,
    });
    // Honor an explicit configured window position; it takes precedence over
    // the cascade below. Only when BOTH coordinates are set — passing
    // CW_USEDEFAULT for one axis is not a valid literal coordinate (Win32
    // only special-cases it on x, and would use a huge negative y or treat
    // y as nCmdShow), so a partial config falls back to full default.
    if (!options.is_quick_terminal) {
        if (app.config.@"window-position-x") |px| {
            if (app.config.@"window-position-y") |py| {
                cx = px;
                cy = py;
            }
        }
    }
    if (!options.is_quick_terminal and
        cx == w32.CW_USEDEFAULT and cy == w32.CW_USEDEFAULT and
        app.windows.items.len > 0)
    {
        // Find the previously created window's position and bump.
        const prev = app.windows.items[app.windows.items.len - 1];
        if (prev.hwnd) |ph| {
            var prev_rect: w32.RECT = .{ .left = 0, .top = 0, .right = 0, .bottom = 0 };
            if (w32.GetWindowRect(ph, &prev_rect) != 0) {
                cx = prev_rect.left + cascade_step;
                cy = prev_rect.top + cascade_step;
                // Reset the cascade if it would push off-screen.
                if (cx + width > w32.GetSystemMetrics(0) or
                    cy + height > w32.GetSystemMetrics(1))
                {
                    cx = w32.CW_USEDEFAULT;
                    cy = w32.CW_USEDEFAULT;
                }
            }
        }
    }

    // T2548: a window with no redirection surface, when asked for and the
    // chrome and panes can both live without one. Not on a translucent ghost
    // (alpha-layered windows blend against that surface).
    var noredir = chrome_comp.noredirWanted(
        chrome_comp.noredirAsked(),
        chrome_comp.enabled(),
        // T2514: the renderer owns the knob, and since the flip it is an
        // opt-out - one reader, so the window and its panes cannot disagree.
        gl_comp_present.enabled(),
        app.config.@"background-opacity" >= 1.0 and !(self.ghost and !self.ghost_opaque),
    );
    const backstop: u32 = (@as(u32, app.config.background.r) << 16) |
        (@as(u32, app.config.background.g) << 8) | app.config.background.b;

    // Create the top-level container window using the GhosttyWindow class.
    // A no-redirection window whose host cannot be built would show nothing
    // but what is behind it, so it is created again with the surface.
    const hwnd = while (true) {
        const h = w32.CreateWindowExW(
            ex_style | (if (noredir) w32.WS_EX_NOREDIRECTIONBITMAP else 0),
            App.WINDOW_CLASS_NAME,
            if (comptime builtin.mode == .Debug)
                std.unicode.utf8ToUtf16LeStringLiteral("Ghoztty [DEBUG]")
            else
                std.unicode.utf8ToUtf16LeStringLiteral("Ghoztty"),
            style,
            cx,
            cy,
            width,
            height,
            null,
            null,
            app.hinstance,
            null,
        ) orelse return error.Win32Error;
        if (!noredir) break h;
        self.chrome_host = chrome_comp.create(h, 0, backstop);
        if (self.chrome_host != null) break h;
        log.warn("no-redirection window refused: the chrome host could not be built; created with a redirection surface", .{});
        _ = w32.DestroyWindow(h);
        noredir = false;
    };
    self.noredir = noredir;
    if (noredir) log.info("window created with no redirection surface (T2548)", .{});

    self.hwnd = hwnd;
    errdefer {
        _ = w32.DestroyWindow(hwnd);
        self.hwnd = null;
    }
    if (self.ghost and !self.ghost_opaque) _ = w32.SetLayeredWindowAttributes(hwnd, 0, 1, w32.LWA_ALPHA);
    if (self.chrome_host == null and chrome_comp.enabled()) self.chrome_host = chrome_comp.create(hwnd, 0, null);

    // Store the Window pointer in GWLP_USERDATA for the WndProc.
    _ = w32.SetWindowLongPtrW(hwnd, w32.GWLP_USERDATA, @bitCast(@intFromPtr(self)));

    applyChromeTheme(hwnd, app.config.@"window-theme", app.config.background);

    // T254: the first WM_NCCALCSIZE arrives before GWLP_USERDATA is set, so
    // the frame the window was created with is still the stock one. Ask for a
    // recalculation now that the wndproc can answer — without this the caption
    // band is painted into client area the OS has not given us yet, i.e. under
    // the DWM caption.
    _ = w32.SetWindowPos(
        hwnd,
        null,
        0,
        0,
        0,
        0,
        w32.SWP_NOMOVE | w32.SWP_NOSIZE | w32.SWP_NOZORDER |
            w32.SWP_NOACTIVATE | w32.SWP_FRAMECHANGED,
    );

    // If background opacity is less than 1.0, make the window transparent.
    // Skip when force_opaque (parent window was toggled to opaque via
    // toggle_background_opacity — inherit that state for the new window).
    self.toggled_opaque = options.force_opaque;
    if (opacity_mode.wantsTranslucent(app.config.@"background-opacity", self.toggled_opaque)) {
        self.setTranslucent(true);
    }
    if (app.config.@"background-blur".enabled()) {
        applyBackgroundBlur(hwnd, true);
    }

    // Query DPI scale.
    const dpi = w32.GetDpiForWindow(hwnd);
    if (dpi != 0) {
        self.scale = @as(f32, @floatFromInt(dpi)) / 96.0;
    }

    // Create the tab bar font (window-title-font-family, scaled).
    self.createTabFont();
}

/// This window's stable layout identity (T338). Valid from the top of `init`
/// onward; the same value for the window's whole life, including across a
/// restore that re-adopted it.
pub fn layoutUuid(self: *const Window) []const u8 {
    return &self.layout_uuid;
}

/// One tab's stable layout identity (T1048). Valid for any index below
/// `tab_count`; an out-of-range index answers the empty string, which is the
/// spelling `session_layout.pairTabs` reads as "no identity" and refuses to
/// match — so a caller that walks past the end cannot pair anything by
/// accident.
pub fn tabUuid(self: *const Window, index: usize) []const u8 {
    if (index >= self.tab_count or index >= MAX_TABS) return "";
    return &self.tab_uuid[index];
}

/// The next place in the order tabs open (T3134, `tab_opened`). Main
/// thread only, like every tab-slot write.
var next_tab_opened: u64 = 0;

pub fn mintTabOpened() u64 {
    next_tab_opened += 1;
    return next_tab_opened;
}

/// Re-adopt a tab identity recorded by a previous run (T1048), so a restored
/// tab keeps pairing under the key its predecessor used instead of a fresh one.
/// A value of the wrong length is ignored and the generated id stands: the
/// restore is the only caller and its input is a manifest, which may have been
/// written by any build.
pub fn adoptTabUuid(self: *Window, index: usize, uuid: []const u8) void {
    if (index >= self.tab_count or index >= MAX_TABS) return;
    if (uuid.len != pane_id.len) return;
    @memcpy(&self.tab_uuid[index], uuid);
}

/// Hand this window the transport it rides on, and start WATCHING that
/// transport (T366). The two belong together: a `remote_dialed` set without an
/// observer is a window that goes dead silently, which is the whole defect the
/// reconnect ladder exists to fix. Every site that installs a dial goes through
/// here so none can forget the second half.
pub fn setRemoteDialed(self: *Window, dialed: RemoteDialed) void {
    self.remote_dialed = dialed;
    RemoteReconnect.install(self);
    // ...and the third half: this is the moment the window acquires a
    // connection to have a status ABOUT, so it is the moment its pill appears
    // (T367). Without this the band shows nothing until the first state change,
    // i.e. a healthy remote window would never have a green dot at all.
    self.refreshRemotePill();
}

/// Deinitialize the Window: close all tabs, delete font, destroy HWND.
pub fn deinit(self: *Window) void {
    // A pane hide owed to it after a hand-off (T4642) names it no longer.
    window_pane_handoff.forgetParkHide(self);
    // A drag's composition thread holds the window's device (T2770).
    self.compDragThreadStop();
    // The window's dialogs go first, while its HWND is still alive.
    self.dismissDialogs();

    // App quit with a close still undoable (T1825): the user closed it, so
    // it ENDS - unlike the live panes below, which detach for re-attach.
    self.app.close_undo.finalizeWindow(self);

    // Drop IPC names pointing at this window before the memory can be
    // recycled.
    self.app.ipcForget(.{ .window = self });
    if (self.ipc_name) |n| {
        self.app.core_app.alloc.free(n);
        self.ipc_name = null;
    }
    self.freeWantedIpcName();

    if (self.title_override) |t| {
        self.app.core_app.alloc.free(t);
        self.title_override = null;
    }

    // Close all tab surfaces.
    self.cleanupAllSurfaces();

    // Tear down the remote-agent transport AFTER every surface is gone:
    // each remote surface's termio backend borrows the transport's `conn`,
    // and its IO thread (joined by core surface deinit above) uses it.
    // The reconnect ladder's RETIRED transports are borrowed by exactly the
    // same things and go at exactly the same moment (T366).
    RemoteReconnect.releaseTransports(self, self.app.core_app.alloc);
    if (self.remote_dialed) |d| {
        d.deinitDestroy(self.app.core_app.alloc);
        self.remote_dialed = null;
    }
    if (self.remote_machine) |m| {
        m.deinitFree(self.app.core_app.alloc);
        self.remote_machine = null;
    }

    // The chrome fonts, the desk's bitmaps, the pane stacks and the
    // full-screen exit button (owned by this HWND; destroyed first so its
    // WndProc can never run against a freed window, T2011).
    self.releaseOwnedResources();

    // Clear GWLP_USERDATA before destroying to prevent stale pointer access.
    if (self.hwnd) |hwnd| {
        // A quit has moved any parked workspace's panes out of it already
        // (T4641, `App` teardown); here the list may hold freed windows.
        _ = w32.SetWindowLongPtrW(hwnd, w32.GWLP_USERDATA, 0);
        _ = w32.DestroyWindow(hwnd);
        self.hwnd = null;
    }
}

/// Dismiss every dialog this window has open - the rename and banner
/// dialogs and the machine chooser - without applying them and without
/// handing focus back to the window. The ONE place a window's teardown
/// releases them (T3012): `deinit` (app quit), `close`/`closeNow` (a user
/// close, `+close`, an undo expiring), `surrenderWindow` (single-window mode),
/// CloseUndo's two parks and `onDestroy` (a backstop for a DestroyWindow that
/// came some other way) all call it. Before, four hand-written copies of these
/// three lines covered every path but `closeNow`, so `+close --force`, a close
/// with undo off and the restore stand-in's retirement left them behind. Each dialog owns heap state, fonts and - for the chooser - a
/// machine-pool lease and push/cpu subscriptions whose callbacks hold the
/// chooser, which holds this window: left behind, they outlived the window
/// and the next roster change called into freed memory. Idempotent: each
/// dismissal clears its own field.
pub fn dismissDialogs(self: *Window) void {
    if (self.rename_dialog) |dlg| dlg.dismiss();
    if (self.banner_dialog) |dlg| dlg.dismiss();
    if (self.machine_chooser) |ch| ch.dismiss();
}

/// Free everything the window owns that is not a pane: GDI objects, the
/// desk's cached bitmaps, the pane-stack bookkeeping and the owned chrome
/// windows. Both ends of a window's life run it - `deinit` (app quit) and
/// `onDestroy` (a user close) - and those two paths are disjoint, since
/// `deinit` clears GWLP_USERDATA before its DestroyWindow. Idempotent.
///
/// T2498: it exists because the two paths had drifted. `onDestroy` freed
/// the fonts and nothing else, so every closed window kept the desk's
/// DC+DIB pairs (4 GDI objects and several MB of pixels at a default size),
/// its PaneStackState, an armed row drag, the rename font and the
/// full-screen exit button - for the life of the app.
pub fn releaseOwnedResources(self: *Window) void {
    self.releaseWindowBound();
    if (self.pane_stacks) |*st| st.deinit();
    self.pane_stacks = null;
}

/// The part of `releaseOwnedResources` that belongs to the HWND rather than
/// the workspace (T3191): what a workspace surrendering the shared window in
/// single-window mode gives up and the adopter builds its own of. The pane
/// stacks (which rows are folded) are the workspace's and stay.
pub fn releaseWindowBound(self: *Window) void {
    var host = releaseWindowBoundKeepHost(self);
    if (host) |*cc| cc.deinit();
    // The desk goes with the window here; a surrender keeps it (T4640).
    self.pane_desk.deinit();
}

/// `releaseWindowBound`, except the chrome host (T4607): every layer this
/// workspace hung in it is released, and the host itself - the window's
/// device and targets - is handed back instead of torn down, for the
/// single-window adopter to reset and keep. Null when there was none.
pub fn releaseWindowBoundKeepHost(self: *Window) ?chrome_comp.Host {
    // A drag's composition thread holds the device the chrome host below
    // owns (T2770): joined before the host goes, whatever path got here
    // (T2816). No pane walk - the surfaces may already be gone.
    if (self.comp_drag_thread) |t| {
        self.comp_drag_thread = null;
        _ = t.stop();
    }
    self.endRowDrag();
    // Before the children go: the presenter's thread has its context current
    // on the presenter window's DC until it is stopped.
    if (self.presenter) |p| p.destroy(self.app.core_app.alloc);
    self.presenter = null;
    self.blade_rides.dropAll(null);
    self.dropSidebarColumn();
    // Off the backstop, which a handed host keeps (T4607).
    @import("desk_edge_backstop.zig").detach(&self.desk_edge, if (self.chrome_host) |*cc| cc else null);
    // A new pane's held visual (T4580) goes before the device it lives on.
    self.stack_arrivals.deinit();
    const host = self.chrome_host;
    self.chrome_host = null;
    self.caption_mirror.deinit();
    self.caption_buf.deinit();
    self.strip_buf.deinit();
    self.desk_overlay.deinit();
    self.overlay_scratch.deinit();
    self.overlay_check_scratch.deinit();
    self.flat_desk.deinit();
    // Not the pane desk (T4640): it is the workspace's picture at the
    // window's size, plain CPU buffers that name no HWND and no host. A
    // retained workspace keeps it parked, so its adoption paints from the
    // memo instead of rendering the gradient and composing every card again
    // (the adopt layout's band paint, ~7 ms of `a_show_tab`).
    // `releaseWindowBound` frees it with the window, `evictIfCold` when the
    // workspace leaves the retained set.
    self.dropStripLabelFonts();
    self.strip_brush.deinit();
    self.strip_hover_brush.deinit();
    if (self.strip_label_dc) |dc| _ = w32.DeleteDC(dc);
    self.strip_label_dc = null;
    self.strip_labels.deinit(self.app.core_app.alloc);
    self.strip_close.deinit(self.app.core_app.alloc);
    if (self.drop_preview) |dp| {
        dp.destroy();
        self.drop_preview = null;
    }
    if (self.drag_ghost) |g| {
        g.destroy();
        self.drag_ghost = null;
    }
    if (self.fullscreen_exit_btn) |b| {
        b.destroy();
        self.fullscreen_exit_btn = null;
    }
    // The tab tooltip is unowned (T1866), so the window's own teardown does
    // not take it: an un-destroyed one would outlive the window.
    if (self.tab_tip_hwnd) |t| {
        self.tab_tip_hwnd = null;
        _ = w32.DestroyWindow(t);
    }
    inline for (.{ "tab_font", "pill_font", "rename_font" }) |field| {
        if (@field(self, field)) |font| {
            _ = w32.DeleteObject(font);
            @field(self, field) = null;
        }
    }
    return host;
}

test "T3494: a tab identity answers empty past the tabs and keeps its own over a wrong-length adopt" {
    var w: Window = undefined;
    w.tab_count = 1;
    w.tab_uuid[0] = [_]u8{'a'} ** pane_id.len;
    // Past the last tab (and past MAX_TABS) there is no identity to pair.
    try std.testing.expectEqualStrings("", tabUuid(&w, 1));
    try std.testing.expectEqualStrings("", tabUuid(&w, MAX_TABS + 3));
    // A manifest value of the wrong length leaves the generated id standing.
    adoptTabUuid(&w, 0, "short");
    try std.testing.expectEqualStrings(&([_]u8{'a'} ** pane_id.len), tabUuid(&w, 0));
    // The right length is adopted verbatim.
    const id = [_]u8{'b'} ** pane_id.len;
    adoptTabUuid(&w, 0, &id);
    try std.testing.expectEqualStrings(&id, tabUuid(&w, 0));
    // An index past the tabs writes nothing.
    w.tab_uuid[1] = [_]u8{'c'} ** pane_id.len;
    adoptTabUuid(&w, 1, &id);
    try std.testing.expectEqual(@as(u8, 'c'), w.tab_uuid[1][0]);
}
