//! Vendored from InsipidPoint/ghostty-windows (MIT, same license as upstream
//! Ghostty) and adapted for the Ghoztty fork (branding, fork apprt actions).
//! Win32 Window. Each Window is a top-level container HWND that owns
//! one or more Surface child HWNDs as tabs. The Window manages the tab
//! bar, tab switching, and window-level state (fullscreen, DPI scale).
const Window = @This();

const std = @import("std");
const builtin = @import("builtin");
pub const Allocator = std.mem.Allocator;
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

/// The two remote transports a window can ride on: a direct TCP dial to the
/// agent (T20) or a rendezvous-relay WebSocket (T21b). Both `Dialed` shapes
/// own their mux/connection; this union only dispatches teardown.
pub const RemoteDialed = union(enum) {
    tcp: *tcp_dial.Dialed,
    relay: *relay_dial.Dialed,

    /// Tear down the transport and free the heap-owned Dialed.
    pub fn deinitDestroy(self: RemoteDialed, alloc: std.mem.Allocator) void {
        switch (self) {
            inline else => |d| {
                d.deinit();
                alloc.destroy(d);
            },
        }
    }

    /// The live connection carried by either transport.
    pub fn conn(self: RemoteDialed) *remote_connection.Connection {
        return switch (self) {
            inline else => |d| d.conn,
        };
    }
};

/// How a remote window's agent was reached, recorded so "New Window" on a
/// focused remote window can dial the SAME machine again (T68). All strings
/// owned (duped by `setRemoteMachine`, freed in `deinit`).
pub const RemoteMachine = union(enum) {
    tcp: struct { host: []const u8, port: u16 },
    relay: struct {
        base: []const u8,
        device: []const u8,
        /// The bearer this window was actually dialed with (T1276), or null
        /// when the dialer had none to record. It is the FALLBACK credential
        /// for a re-dial — `remote_reconnect.chooseRelayToken` prefers whatever
        /// the account/env store answers now, because that tier renews — and it
        /// exists because a window opened by `+new-remote-window --token=…`
        /// leaves that store empty: the reconnect ladder read the emptiness as
        /// SIGNED OUT and went terminal on its first attempt, three seconds
        /// after the far agent died and without one dial reaching the relay.
        token: ?[]const u8 = null,
        /// The machine's friendly name (T1418): what the account's device
        /// directory calls it, else the hostname it reports — the name the
        /// chooser listed it under. Null when nothing has named it yet, and
        /// `displayName` then falls back to the device id. Refreshed in place
        /// by `adoptRelayNames` whenever a listing lands, so a rename on the
        /// relay reaches an open window rather than pinning the old name.
        name: ?[]const u8 = null,
        /// `name` is the CALLER's label (T1736, Mac `Machine.namePinned`):
        /// `+new-remote-window --name=X` names the machine X, and a directory
        /// listing never renames it. Only meaningful with a non-null `name`
        /// (`setRemoteMachine` drops a pin that has no name to pin, Mac's
        /// `namePinned && fallbackName != nil`). Copied by T68's inheritance,
        /// so a New Window on a pinned window keeps the caller's label.
        name_pinned: bool = false,
    },

    pub fn deinitFree(self: RemoteMachine, alloc: std.mem.Allocator) void {
        switch (self) {
            .tcp => |t| alloc.free(t.host),
            .relay => |r| {
                alloc.free(r.base);
                alloc.free(r.device);
                if (r.token) |t| alloc.free(t);
                if (r.name) |n| alloc.free(n);
            },
        }
    }

    /// How this machine is NAMED to the user (T1390): the hostname we dialed,
    /// or — for a relay machine — its friendly name, falling back to the device
    /// id when nothing has named it (T1418). Borrows this machine's strings, so
    /// it is only valid while the window holds them.
    ///
    /// It is the ONE derivation: the pill, its tooltip and the close
    /// confirmation all speak it, so a machine is named the same way in all
    /// three. For a relay machine it is the name the user picked the machine
    /// by in the chooser — the device id is a string nobody chose, which is
    /// Mac's reason for preferring the account name too (`Machine.name`).
    pub fn displayName(self: RemoteMachine) []const u8 {
        return switch (self) {
            .tcp => |t| t.host,
            .relay => |r| r.name orelse r.device,
        };
    }

    /// This machine's key in the per-host defaults store (T174): the relay
    /// DEVICE ID (stable across renames), else `host:port` — Mac's
    /// `Machine.settingsKey`. Borrows this machine's strings.
    pub fn hostDefaultsKey(self: RemoteMachine) host_defaults.Key {
        return switch (self) {
            .tcp => |t| .{ .tcp = .{ .host = t.host, .port = t.port } },
            .relay => |r| .{ .relay = r.device },
        };
    }
};
/// A client-area size in pixels (see `default_client_size`, T66).
pub const ClientSize = struct { width: u32, height: u32 };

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
pub const shell_family = apprt.ipc.shell_family;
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

/// How large a tab's split tree may be for a divider drag to compensate the
/// rest of it (T533). 128 nodes is 64 panes in one tab — far past anything a
/// person arranges — and a tree past it simply drags the old way rather than
/// costing the window a heap allocation on the message loop.
pub const MAX_DRAG_NODES: usize = 128;
/// Panes whose frame a single layout pass can wait for at once (T1343).
/// `WaitForMultipleObjects` takes at most 64 handles, and a window with more
/// than 64 visible panes is not a case worth a second wait — the overflow
/// panes simply do not hold the pass up.
pub const MAX_FRAME_WAITS: usize = 64;

/// A viewer host's placement the commit-at-frame pre-layout held back until
/// the frame change (T4083).
const FrameMove = struct { hwnd: w32.HWND, x: i32, y: i32, cx: i32, cy: i32, flags: u32 };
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

pub const log = std.log.scoped(.win32);

// -------------------------------------------------------------------------
// Split modules (T1777)
// -------------------------------------------------------------------------
//
// This file is the window: its state, construction, and window procedure.
// The planes below used to live inline here (T1777); each is imported
// back as method-call aliases so every `self.f(x)` call site reads as it
// always did. The aliases are the planes' public surface: a function the
// window calls is a function a plane promised, listed here in one place.
//
// - window_chrome_theme.zig (T3465): chrome palette, title-bar theme,
//   translucency and blur, config-reload re-apply, tab and pill fonts.
// - window_geometry.zig (T3466): strip, caption, layout and desk rects,
//   card insets, pane style, the remote pill and the Activity opener.
// - window_pane_sidebar.zig (T3467): pane sidebar mode, sync, expand,
//   width and order, its stash/pop-out/close verbs, the glide and column
//   shift notes, and the active-pane accessors.
// - window_tab_open.zig (T3468): remote machine and relay naming, the cwd
//   and remote identity a new pane inherits, addTab and viewer tabs,
//   insertPaneAsTab with its background show, and RootSpec/buildPane.
// - window_tab_close.zig (T3469): replaceTabRoot/replaceTabLeaf, the
//   close-tab and close-split paths, occlusion and pace, tab selection,
//   leaf counts and lookups, and the hero and rearrange mode toggles.
// - window_drop_targets.zig (T3470): drop geometry and slots, sidebar and
//   grab-handle drag arming, strip/rearrange drag starts, and the other
//   windows and header/strip regions a drag resolves against.
// - window_rearrange_drag.zig (T3471): the live pane drag - updateRearrangeDrag,
//   blade geometry and work areas, tab dwell, the drag cursor, header
//   repaint, and endRearrangeDrag.
// - window_hero.zig (T3474): the hero carousel - selection, slide and
//   re-center animations, the compositor slide declare, wheel, hover and
//   divider drag, the thumbnail snap tick, and layoutHero.
// - window_layout.zig (T3475): the presenter, the drag, glide and resize
//   cost reports, divider and grip frame holds, frame-wait batches,
//   layoutSplits with its vacated-band paint, overlay placement, and the
//   pane-tree re-sync.
// - window_overlays.zig (T3476): unfocused-split dim, focus glow, tree
//   shadows, blade rides, glow layers, busy lights, the desk fade, and the
//   key-state, bell-border and sidebar-hover indicators.

const window_chrome_theme = @import("window_chrome_theme.zig");
pub const debug_build = window_chrome_theme.debug_build;
pub const debugMarkerEnabled = window_chrome_theme.debugMarkerEnabled;
pub const systemUsesLightTheme = window_chrome_theme.systemUsesLightTheme;
pub const chromePalette = window_chrome_theme.chromePalette;
pub const chromePaletteFor = window_chrome_theme.chromePaletteFor;
pub const invalidateChrome = window_chrome_theme.invalidateChrome;
pub const applyChromeTheme = window_chrome_theme.applyChromeTheme;
pub const setTranslucent = window_chrome_theme.setTranslucent;
pub const syncTranslucency = window_chrome_theme.syncTranslucency;
pub const gdiChildrenLayered = window_chrome_theme.gdiChildrenLayered;
pub const layerArrivingPane = window_chrome_theme.layerArrivingPane;
pub const composeOpaqueLayer = window_chrome_theme.composeOpaqueLayer;
pub const paintAlphaCorrect = window_chrome_theme.paintAlphaCorrect;
pub const applyBackgroundBlur = window_chrome_theme.applyBackgroundBlur;
pub const setAccentBlur = window_chrome_theme.setAccentBlur;
pub const logReloadUpdateRegion = window_chrome_theme.logReloadUpdateRegion;
pub const onConfigChange = window_chrome_theme.onConfigChange;
pub const createTabFont = window_chrome_theme.createTabFont;
pub const createPillFont = window_chrome_theme.createPillFont;

const window_geometry = @import("window_geometry.zig");
pub const tabBarHeight = window_geometry.tabBarHeight;
pub const menuButtonWidth = window_geometry.menuButtonWidth;
pub const stripRect = window_geometry.stripRect;
pub const layoutRect = window_geometry.layoutRect;
pub const customCaption = window_geometry.customCaption;
pub const stripHasMenu = window_geometry.stripHasMenu;
pub const stripButtonsRight = window_geometry.stripButtonsRight;
pub const mergedChrome = window_geometry.mergedChrome;
pub const captionMetrics = window_geometry.captionMetrics;
pub const captionHeight = window_geometry.captionHeight;
pub const chromeHeight = window_geometry.chromeHeight;
pub const tabBarTop = window_geometry.tabBarTop;
pub const stripClientWidth = window_geometry.stripClientWidth;
pub const sidebarBesideTabs = window_geometry.sidebarBesideTabs;
pub const tabBarLeft = window_geometry.tabBarLeft;
pub const paneSidebarReachPx = window_geometry.paneSidebarReachPx;
pub const StripRegions = window_geometry.StripRegions;
pub const stripRegions = window_geometry.stripRegions;
pub const layoutClientRect = window_geometry.layoutClientRect;
pub const contentClientRect = window_geometry.contentClientRect;
pub const sharedWindowWhileParked = window_geometry.sharedWindowWhileParked;
pub const layoutHwnd = window_geometry.layoutHwnd;
pub const clientWidth = window_geometry.clientWidth;
pub const inTabBar = window_geometry.inTabBar;
pub const toStripY = window_geometry.toStripY;
pub const sysFrameY = window_geometry.sysFrameY;
pub const hasRemotePill = window_geometry.hasRemotePill;
pub const remotePillMode = window_geometry.remotePillMode;
pub const machineDisplayName = window_geometry.machineDisplayName;
pub const openActivityMonitor = window_geometry.openActivityMonitor;
pub const activityPanelSource = window_geometry.activityPanelSource;
pub const captionPill = window_geometry.captionPill;
pub const refreshRemotePill = window_geometry.refreshRemotePill;
pub const measurePillLabel = window_geometry.measurePillLabel;
pub const captionLayout = window_geometry.captionLayout;
pub const surfaceRect = window_geometry.surfaceRect;
pub const invalidateContentArea = window_geometry.invalidateContentArea;
pub const deskRect = window_geometry.deskRect;
pub const deskTop = window_geometry.deskTop;
pub const deskBackdrop = window_geometry.deskBackdrop;
pub const glassChromeBand = window_geometry.glassChromeBand;
pub const glassDesk = window_geometry.glassDesk;
pub const setDeskVariant = window_geometry.setDeskVariant;
pub const paneStyle = window_geometry.paneStyle;
pub const paneGlass = window_geometry.paneGlass;
pub const gridRect = window_geometry.gridRect;
pub const heroRect = window_geometry.heroRect;
pub const cardInner = window_geometry.cardInner;

const window_pane_sidebar = @import("window_pane_sidebar.zig");
pub const paneSidebarMode = window_pane_sidebar.paneSidebarMode;
pub const paneSidebarColumnPx = window_pane_sidebar.paneSidebarColumnPx;
pub const paneSidebarInsets = window_pane_sidebar.paneSidebarInsets;
pub const paneSidebarTop = window_pane_sidebar.paneSidebarTop;
pub const syncPaneSidebar = window_pane_sidebar.syncPaneSidebar;
pub const scheduleSidebarSync = window_pane_sidebar.scheduleSidebarSync;
pub const sidebarSyncTimerFire = window_pane_sidebar.sidebarSyncTimerFire;
pub const ScopeRefresh = window_pane_sidebar.ScopeRefresh;
pub const syncPaneSidebarScoped = window_pane_sidebar.syncPaneSidebarScoped;
pub const togglePaneSidebar = window_pane_sidebar.togglePaneSidebar;
pub const column_shift_ms = window_pane_sidebar.column_shift_ms;
pub const noteColumnShift = window_pane_sidebar.noteColumnShift;
pub const takeColumnShift = window_pane_sidebar.takeColumnShift;
pub const GlideRequest = window_pane_sidebar.GlideRequest;
pub const GlidePair = window_pane_sidebar.GlidePair;
pub const noteGlide = window_pane_sidebar.noteGlide;
pub const takeGlideRequest = window_pane_sidebar.takeGlideRequest;
pub const tabTakingOver = window_pane_sidebar.tabTakingOver;
pub const groupMates = window_pane_sidebar.groupMates;
pub const setPaneSidebarExpanded = window_pane_sidebar.setPaneSidebarExpanded;
pub const paneSidebarCanExpand = window_pane_sidebar.paneSidebarCanExpand;
pub const setPaneSidebarWidth = window_pane_sidebar.setPaneSidebarWidth;
pub const sidebarTickTail = window_pane_sidebar.sidebarTickTail;
pub const paintSidebarTick = window_pane_sidebar.paintSidebarTick;
pub const paneSidebarDragEnded = window_pane_sidebar.paneSidebarDragEnded;
pub const paneSidebarCatchUp = window_pane_sidebar.paneSidebarCatchUp;
pub const paneSidebarOrder = window_pane_sidebar.paneSidebarOrder;
pub const setPaneSidebarOrder = window_pane_sidebar.setPaneSidebarOrder;
pub const paneSidebarOrderLive = window_pane_sidebar.paneSidebarOrderLive;
pub const paneSidebarLayoutChanged = window_pane_sidebar.paneSidebarLayoutChanged;
pub const paneInActiveTab = window_pane_sidebar.paneInActiveTab;
pub const paneSidebarActivate = window_pane_sidebar.paneSidebarActivate;
pub const paneSidebarToggleStash = window_pane_sidebar.paneSidebarToggleStash;
pub const paneSidebarExchange = window_pane_sidebar.paneSidebarExchange;
pub const paneSidebarCloseNow = window_pane_sidebar.paneSidebarCloseNow;
pub const paneSidebarCloseTab = window_pane_sidebar.paneSidebarCloseTab;
pub const paneSidebarPopOut = window_pane_sidebar.paneSidebarPopOut;
pub const paneSidebarCanPopOut = window_pane_sidebar.paneSidebarCanPopOut;
pub const paneSidebarCanStash = window_pane_sidebar.paneSidebarCanStash;
pub const getActivePane = window_pane_sidebar.getActivePane;
pub const getActiveSurface = window_pane_sidebar.getActiveSurface;
pub const findTabIndex = window_pane_sidebar.findTabIndex;
pub const findHandle = window_pane_sidebar.findHandle;

const window_tab_open = @import("window_tab_open.zig");
pub const setRemoteMachine = window_tab_open.setRemoteMachine;
pub const resolveRelayName = window_tab_open.resolveRelayName;
pub const adoptRelayNames = window_tab_open.adoptRelayNames;
pub const RelayRename = window_tab_open.RelayRename;
pub const relayRename = window_tab_open.relayRename;
pub const RemoteInherit = window_tab_open.RemoteInherit;
pub const inheritedCwd = window_tab_open.inheritedCwd;
pub const buildRemoteInherit = window_tab_open.buildRemoteInherit;
pub const addTab = window_tab_open.addTab;
pub const addViewerTab = window_tab_open.addViewerTab;
pub const createViewerPane = window_tab_open.createViewerPane;
pub const viewerChordFromViewer = window_tab_open.viewerChordFromViewer;
pub const openPopupWindowFromViewer = window_tab_open.openPopupWindowFromViewer;
pub const closeViewerPaneFromPage = window_tab_open.closeViewerPaneFromPage;
pub const viewerParkedScale = window_tab_open.viewerParkedScale;
pub const openViewerSplitFromLink = window_tab_open.openViewerSplitFromLink;
pub const insertPaneAsTab = window_tab_open.insertPaneAsTab;
pub const showInBackground = window_tab_open.showInBackground;
pub const maximizeHidden = window_tab_open.maximizeHidden;
pub const insertPaneAsTabAt = window_tab_open.insertPaneAsTabAt;
pub const RootSpec = window_tab_open.RootSpec;
pub const buildPane = window_tab_open.buildPane;

const window_tab_close = @import("window_tab_close.zig");
pub const replaceTabRoot = window_tab_close.replaceTabRoot;
pub const replaceTabLeaf = window_tab_close.replaceTabLeaf;
pub const setTabSurfacesVisible = window_tab_close.setTabSurfacesVisible;
pub const closeTab = window_tab_close.closeTab;
pub const closeTabByIndex = window_tab_close.closeTabByIndex;
pub const removeTabSlot = window_tab_close.removeTabSlot;
pub const closeTabMode = window_tab_close.closeTabMode;
pub const closeSplitPane = window_tab_close.closeSplitPane;
pub const forceCloseSplitPane = window_tab_close.forceCloseSplitPane;
pub const forceClose = window_tab_close.forceClose;
pub const CloseSplitOpts = window_tab_close.CloseSplitOpts;
pub const closeSplitPaneOpts = window_tab_close.closeSplitPaneOpts;
pub const setActiveTabVisible = window_tab_close.setActiveTabVisible;
pub const applyView = window_tab_close.applyView;
pub const syncPace = window_tab_close.syncPace;
pub const applyOcclusion = window_tab_close.applyOcclusion;
pub const refreshOcclusion = window_tab_close.refreshOcclusion;
pub const selectTabIndex = window_tab_close.selectTabIndex;
pub const showTabIndex = window_tab_close.showTabIndex;
pub const tabIndexOfPane = window_tab_close.tabIndexOfPane;
pub const leafCount = window_tab_close.leafCount;
pub const leafIndexOf = window_tab_close.leafIndexOf;
pub const seedHeroCarousel = window_tab_close.seedHeroCarousel;
pub const leafAt = window_tab_close.leafAt;
pub const visibleLeafCount = window_tab_close.visibleLeafCount;
pub const toggleHeroMode = window_tab_close.toggleHeroMode;
pub const toggleRearrangeMode = window_tab_close.toggleRearrangeMode;
pub const leaveRearrangeMode = window_tab_close.leaveRearrangeMode;
pub const chordState = window_tab_close.chordState;

const window_drop_targets = @import("window_drop_targets.zig");
pub const MAX_DROP_WINDOWS = window_drop_targets.MAX_DROP_WINDOWS;
pub const MAX_DROP_PANES = window_drop_targets.MAX_DROP_PANES;
pub const MAX_DROP_TABS = window_drop_targets.MAX_DROP_TABS;
pub const PaneSlot = window_drop_targets.PaneSlot;
pub const dropWindowRef = window_drop_targets.dropWindowRef;
pub const dropMetrics = window_drop_targets.dropMetrics;
pub const clientOrigin = window_drop_targets.clientOrigin;
pub const toDropRect = window_drop_targets.toDropRect;
pub const collectPaneSlots = window_drop_targets.collectPaneSlots;
pub const collectDropSlots = window_drop_targets.collectDropSlots;
pub const collectSlots = window_drop_targets.collectSlots;
pub const paneById = window_drop_targets.paneById;
pub const ownedDrop = window_drop_targets.ownedDrop;
pub const copyPaneId = window_drop_targets.copyPaneId;
pub const dropDirection = window_drop_targets.dropDirection;
pub const beginSidebarDrag = window_drop_targets.beginSidebarDrag;
pub const beginForeignSidebarDrag = window_drop_targets.beginForeignSidebarDrag;
pub const cancelPaneDrag = window_drop_targets.cancelPaneDrag;
pub const noteGrabPointer = window_drop_targets.noteGrabPointer;
pub const grabHandleProbe = window_drop_targets.grabHandleProbe;
pub const grabHandleTarget = window_drop_targets.grabHandleTarget;
pub const grabTargetFor = window_drop_targets.grabTargetFor;
pub const pointerOverOwnContent = window_drop_targets.pointerOverOwnContent;
pub const grabDragging = window_drop_targets.grabDragging;
pub const beginGrabHandleDrag = window_drop_targets.beginGrabHandleDrag;
pub const beginStripDrag = window_drop_targets.beginStripDrag;
pub const noteSidebarsDrag = window_drop_targets.noteSidebarsDrag;
pub const setSidebarsDragActive = window_drop_targets.setSidebarsDragActive;
pub const armSidebarUnder = window_drop_targets.armSidebarUnder;
pub const canStashDrop = window_drop_targets.canStashDrop;
pub const beginRearrangeDrag = window_drop_targets.beginRearrangeDrag;
pub const zOrderDepth = window_drop_targets.zOrderDepth;
pub const collectDropWindows = window_drop_targets.collectDropWindows;
pub const dropCandidateFor = window_drop_targets.dropCandidateFor;
pub const dropHeaders = window_drop_targets.dropHeaders;
pub const GapBuffers = window_drop_targets.GapBuffers;
pub const paneViewId = window_drop_targets.paneViewId;
pub const dropLeavesInPlace = window_drop_targets.dropLeavesInPlace;
pub const paneViewStashed = window_drop_targets.paneViewStashed;
pub const workAreaAt = window_drop_targets.workAreaAt;
pub const newWindowFrameAt = window_drop_targets.newWindowFrameAt;
pub const canNewTabDrop = window_drop_targets.canNewTabDrop;
pub const dropStrip = window_drop_targets.dropStrip;

const window_rearrange_drag = @import("window_rearrange_drag.zig");
pub const updateRearrangeDrag = window_rearrange_drag.updateRearrangeDrag;
pub const BladeBuffers = window_rearrange_drag.BladeBuffers;
pub const MAX_SCREENS = window_rearrange_drag.MAX_SCREENS;
pub const bladeGeometry = window_rearrange_drag.bladeGeometry;
pub const workAreas = window_rearrange_drag.workAreas;
pub const DwellTarget = window_rearrange_drag.DwellTarget;
pub const armTabDwell = window_rearrange_drag.armTabDwell;
pub const DWELL_TAB_PROP = window_rearrange_drag.DWELL_TAB_PROP;
pub const setDwellLit = window_rearrange_drag.setDwellLit;
pub const unlightDwell = window_rearrange_drag.unlightDwell;
pub const onTabDwell = window_rearrange_drag.onTabDwell;
pub const DRAG_CURSOR_PROP = window_rearrange_drag.DRAG_CURSOR_PROP;
pub const applyDragCursor = window_rearrange_drag.applyDragCursor;
pub const repaintRearrangeHeaders = window_rearrange_drag.repaintRearrangeHeaders;
pub const endRearrangeDrag = window_rearrange_drag.endRearrangeDrag;

const window_drop_commit = @import("window_drop_commit.zig");
pub const commitRearrangeDrop = window_drop_commit.commitRearrangeDrop;
pub const commitTabDrop = window_drop_commit.commitTabDrop;
pub const tabAcross = window_drop_commit.tabAcross;
pub const splitPlaceWithout = window_drop_commit.splitPlaceWithout;
pub const insertIntoGap = window_drop_commit.insertIntoGap;
pub const noteStackSwap = window_drop_commit.noteStackSwap;
pub const commitStashDrop = window_drop_commit.commitStashDrop;
pub const commitListDrop = window_drop_commit.commitListDrop;
pub const placeInPaneSidebar = window_drop_commit.placeInPaneSidebar;
pub const commitReorderDrop = window_drop_commit.commitReorderDrop;
pub const commitNewTabDrop = window_drop_commit.commitNewTabDrop;
pub const commitCrossTabDrop = window_drop_commit.commitCrossTabDrop;
pub const tabIndexByKey = window_drop_commit.tabIndexByKey;
pub const commitJoinDrop = window_drop_commit.commitJoinDrop;
pub const commitCrossWindowDrop = window_drop_commit.commitCrossWindowDrop;
pub const commitCrossWindowNewTab = window_drop_commit.commitCrossWindowNewTab;
pub const commitPopOutDrop = window_drop_commit.commitPopOutDrop;

const window_pane_handoff = @import("window_pane_handoff.zig");
pub const adoptPane = window_pane_handoff.adoptPane;
pub const window_timer_ids = window_pane_handoff.window_timer_ids;
pub const WindowBound = window_pane_handoff.WindowBound;
pub const HandedBuffers = window_pane_handoff.HandedBuffers;
pub const isParked = window_pane_handoff.isParked;
pub const eachPane = window_pane_handoff.eachPane;
pub const reparentPane = window_pane_handoff.reparentPane;
pub const parkPaneHidden = window_pane_handoff.parkPaneHidden;
pub const holdParkedPanes = window_pane_handoff.holdParkedPanes;
pub const refreshPaneDpi = window_pane_handoff.refreshPaneDpi;
pub const giveBuffers = window_pane_handoff.giveBuffers;
pub const takeBuffers = window_pane_handoff.takeBuffers;
pub const paintBufferBuilds = window_pane_handoff.paintBufferBuilds;
pub const surrenderWindow = window_pane_handoff.surrenderWindow;
pub const adoptWindow = window_pane_handoff.adoptWindow;
pub const promoteToOwnWindow = window_pane_handoff.promoteToOwnWindow;
pub const collapseAfterRelocation = window_pane_handoff.collapseAfterRelocation;
pub const isForcedOpaque = window_pane_handoff.isForcedOpaque;
pub const ghostRequested = window_pane_handoff.ghostRequested;
pub const ghostBuild = window_pane_handoff.ghostBuild;
pub const ghostOpaqueRequested = window_pane_handoff.ghostOpaqueRequested;
pub const raiseForDrop = window_pane_handoff.raiseForDrop;
pub const finishStashDrop = window_pane_handoff.finishStashDrop;
pub const settleLeftTab = window_pane_handoff.settleLeftTab;
pub const firstLeaf = window_pane_handoff.firstLeaf;
pub const finishRearrangeDrop = window_pane_handoff.finishRearrangeDrop;
pub const finishRearrangeDropFocusing = window_pane_handoff.finishRearrangeDropFocusing;
pub const screenPoint = window_pane_handoff.screenPoint;
pub const showDragGhost = window_pane_handoff.showDragGhost;
pub const dragGhostCard = window_pane_handoff.dragGhostCard;
pub const showDropPreview = window_pane_handoff.showDropPreview;
pub const hideDropPreview = window_pane_handoff.hideDropPreview;
pub const pane_pop_out_supported = window_pane_handoff.pane_pop_out_supported;
pub const canPopOutPane = window_pane_handoff.canPopOutPane;
pub const popOutPane = window_pane_handoff.popOutPane;
pub const rearrangeMetrics = window_pane_handoff.rearrangeMetrics;
pub const paneHeaderOn = window_pane_handoff.paneHeaderOn;
pub const headerStyle = window_pane_handoff.headerStyle;
pub const paneHeaderLayout = window_pane_handoff.paneHeaderLayout;
pub const toHeaderRect = window_pane_handoff.toHeaderRect;
pub const rearrangeHeaderFor = window_pane_handoff.rearrangeHeaderFor;
pub const rearrangeHeaderInset = window_pane_handoff.rearrangeHeaderInset;

const window_hero = @import("window_hero.zig");
pub const heroSelect = window_hero.heroSelect;
pub const heroOnTreeChanged = window_hero.heroOnTreeChanged;
pub const heroOnPaneFocused = window_hero.heroOnPaneFocused;
pub const heroAnimationsEnabled = window_hero.heroAnimationsEnabled;
pub const heroAnimProgress = window_hero.heroAnimProgress;
pub const heroRecenterOffset = window_hero.heroRecenterOffset;
pub const heroStartAnims = window_hero.heroStartAnims;
pub const heroSlidePainted = window_hero.heroSlidePainted;
pub const heroSnapUnpaced = window_hero.heroSnapUnpaced;
pub const heroDeclareOn = window_hero.heroDeclareOn;
pub const heroEase = window_hero.heroEase;
pub const declareHeroSlide = window_hero.declareHeroSlide;
pub const heroSlideUndeclare = window_hero.heroSlideUndeclare;
pub const heroDebugStall = window_hero.heroDebugStall;
pub const heroAnimTick = window_hero.heroAnimTick;
pub const heroShowSelected = window_hero.heroShowSelected;
pub const heroCancelAnims = window_hero.heroCancelAnims;
pub const resetPointerTransients = window_hero.resetPointerTransients;
pub const heroInvalidateAnimRegions = window_hero.heroInvalidateAnimRegions;
pub const heroInvalidateCarousel = window_hero.heroInvalidateCarousel;
pub const heroHitDivider = window_hero.heroHitDivider;
pub const heroWheel = window_hero.heroWheel;
pub const heroWheelScreenCursor = window_hero.heroWheelScreenCursor;
pub const heroMouseMove = window_hero.heroMouseMove;
pub const heroMouseLeave = window_hero.heroMouseLeave;
pub const heroInvalidateTile = window_hero.heroInvalidateTile;
pub const heroInvalidateDivider = window_hero.heroInvalidateDivider;
pub const heroStartDividerDrag = window_hero.heroStartDividerDrag;
pub const heroUpdateDividerDrag = window_hero.heroUpdateDividerDrag;
pub const heroEndDividerDrag = window_hero.heroEndDividerDrag;
pub const heroSnapTick = window_hero.heroSnapTick;
pub const heroNoteInteraction = window_hero.heroNoteInteraction;
pub const heroProbeForeignInput = window_hero.heroProbeForeignInput;
pub const heroOnSnapReady = window_hero.heroOnSnapReady;
pub const heroSlot = window_hero.heroSlot;
pub const deskSlots = window_hero.deskSlots;
pub const layoutHero = window_hero.layoutHero;

const window_layout = @import("window_layout.zig");
pub const ensurePresenter = window_layout.ensurePresenter;
pub const syncPresenter = window_layout.syncPresenter;
pub const layoutSplitsLive = window_layout.layoutSplitsLive;
pub const dividerFrameHoldOn = window_layout.dividerFrameHoldOn;
pub const holdDividerFrame = window_layout.holdDividerFrame;
pub const gripFrameHoldMode = window_layout.gripFrameHoldMode;
pub const holdGripFrame = window_layout.holdGripFrame;
pub const reportDragCost = window_layout.reportDragCost;
pub const glideMark = window_layout.glideMark;
pub const glideBetween = window_layout.glideBetween;
pub const deskMeanUs = window_layout.deskMeanUs;
pub const reportGlideCost = window_layout.reportGlideCost;
pub const beginFrameWaitBatch = window_layout.beginFrameWaitBatch;
pub const addResizeUs = window_layout.addResizeUs;
pub const noteResize = window_layout.noteResize;
pub const reportResizePass = window_layout.reportResizePass;
pub const notePresentSync = window_layout.notePresentSync;
pub const noteFreshPane = window_layout.noteFreshPane;
pub const noteHeldPane = window_layout.noteHeldPane;
pub const noteStalePresent = window_layout.noteStalePresent;
pub const addFrameWait = window_layout.addFrameWait;
pub const deferFrameWait = window_layout.deferFrameWait;
pub const endFrameWaitBatch = window_layout.endFrameWaitBatch;
pub const layoutSplits = window_layout.layoutSplits;
pub const vacatedChangedOnlyOff = window_layout.vacatedChangedOnlyOff;
pub const vacatedBoxOwedOff = window_layout.vacatedBoxOwedOff;
pub const vacatedPaintIsFinal = window_layout.vacatedPaintIsFinal;
pub const movedBandsRect = window_layout.movedBandsRect;
pub const placeOverlaysBeforeBands = window_layout.placeOverlaysBeforeBands;
pub const narrowFlushOff = window_layout.narrowFlushOff;
pub const placeHeldBanners = window_layout.placeHeldBanners;
pub const placePaneOverlays = window_layout.placePaneOverlays;
pub const resyncPaneTree = window_layout.resyncPaneTree;

const window_overlays = @import("window_overlays.zig");
pub const updateDimOverlays = window_overlays.updateDimOverlays;
pub const focusGlowTarget = window_overlays.focusGlowTarget;
pub const syncFocusGlow = window_overlays.syncFocusGlow;
pub const focusGlowTick = window_overlays.focusGlowTick;
pub const debugGlowStall = window_overlays.debugGlowStall;
pub const focusGlowStep = window_overlays.focusGlowStep;
pub const glowTickRepaint = window_overlays.glowTickRepaint;
pub const GlowLayerState = window_overlays.GlowLayerState;
pub const glowOnCompositor = window_overlays.glowOnCompositor;
pub const resizeTreeShadowsLive = window_overlays.resizeTreeShadowsLive;
pub const treeShadowsOn = window_overlays.treeShadowsOn;
pub const TreeShadowKnobs = window_overlays.TreeShadowKnobs;
pub const treeShadowKnobs = window_overlays.treeShadowKnobs;
pub const syncTreeShadows = window_overlays.syncTreeShadows;
pub const syncBladeRides = window_overlays.syncBladeRides;
pub const BladeKnobs = window_overlays.BladeKnobs;
pub const bladeKnobs = window_overlays.bladeKnobs;
pub const syncGlowLayers = window_overlays.syncGlowLayers;
pub const glowAtRest = window_overlays.glowAtRest;
pub const deskGlows = window_overlays.deskGlows;
pub const glowRestOff = window_overlays.glowRestOff;
pub const GLOW_OPEN_DEFER_MS = window_overlays.GLOW_OPEN_DEFER_MS;
pub const deferOpeningGlow = window_overlays.deferOpeningGlow;
pub const dropGlowLayers = window_overlays.dropGlowLayers;
pub const glowLayersFailed = window_overlays.glowLayersFailed;
pub const busyReportFor = window_overlays.busyReportFor;
pub const syncBusyLights = window_overlays.syncBusyLights;
pub const inUse = window_overlays.inUse;
pub const inUseChanged = window_overlays.inUseChanged;
pub const busyHead = window_overlays.busyHead;
pub const busyLightTick = window_overlays.busyLightTick;
pub const paintBusyLightFrame = window_overlays.paintBusyLightFrame;
pub const deskOpacity = window_overlays.deskOpacity;
pub const beginDeskFade = window_overlays.beginDeskFade;
pub const endDeskFade = window_overlays.endDeskFade;
pub const deskFadeTick = window_overlays.deskFadeTick;
pub const repaintPaneDesk = window_overlays.repaintPaneDesk;
pub const updateKeyStateIndicators = window_overlays.updateKeyStateIndicators;
pub const updateBellBorders = window_overlays.updateBellBorders;
pub const updateHoverTints = window_overlays.updateHoverTints;

const window_strip_faces = @import("window_strip_faces.zig");
pub const updateStripFaces = window_strip_faces.updateStripFaces;
pub const commitStripFacesEarly = window_strip_faces.commitStripFacesEarly;
pub const faceTreeUp = window_strip_faces.faceTreeUp;
pub const facePreflightOn = window_strip_faces.facePreflightOn;
pub const faceCompWanted = window_strip_faces.faceCompWanted;
pub const faceClip = window_strip_faces.faceClip;
pub const faceOrderLegacy = window_strip_faces.faceOrderLegacy;
pub const stripFaceHoldOn = window_strip_faces.stripFaceHoldOn;
pub const cutOrderLegacy = window_strip_faces.cutOrderLegacy;
pub const retireStripFaces = window_strip_faces.retireStripFaces;
pub const paintStripFace = window_strip_faces.paintStripFace;
pub const declareStripFace = window_strip_faces.declareStripFace;
pub const declareMovingStrip = window_strip_faces.declareMovingStrip;
pub const logStripHandover = window_strip_faces.logStripHandover;
pub const deskStripTab = window_strip_faces.deskStripTab;
pub const stripFaceCarriedTail = window_strip_faces.stripFaceCarriedTail;

// (end of split modules)
const window_broadcast = @import("window_broadcast.zig");

/// Posted by a Surface's renderer thread when a hero-mode thumbnail
/// snapshot is ready (wparam = the leaf's HWND; validated against the
/// active tab's tree before any pointer is touched). WM_APP+1..+5 are
/// defined in App.zig.
pub const WM_APP_HERO_SNAP: u32 = w32.WM_APP + 6;

/// Posted by a surface to open the menu system (T190) from the message loop
/// rather than from inside the key WndProc. Two reasons: the key event
/// finishes being delivered to the terminal first (so alt keeps behaving as
/// a modifier for anything reading key releases), and the modal
/// TrackPopupMenuEx loop never runs nested inside a keyboard WndProc — the
/// re-entrancy class T48 was.
pub const WM_APP_OPEN_MENU: u32 = w32.WM_APP + 10;

/// DEBUG BUILDS ONLY: run the `WM_DPICHANGED` path for the DPI in wparam
/// (T1579). Windows refuses a `WM_DPICHANGED` sent from another process, and
/// this box's monitors share one scale, so without it no acceptance script
/// could ever change a window's DPI. `test\win32\dpi-change.ps1` sends it; a
/// release build ignores it.
pub const WM_APP_TEST_DPICHANGED: u32 = w32.WM_APP + 38;

/// The suggested size a `WM_APP_TEST_DPICHANGED` lparam carries (T1397):
/// `width | height << 16`, or null for 0 ("keep the size", the T1579 shape).
/// A half that is zero is no size at all, so it is null too.
pub fn testSuggestedSize(lparam: isize) ?struct { w: i32, h: i32 } {
    const v: usize = @bitCast(lparam);
    const w: i32 = @intCast(v & 0xFFFF);
    const h: i32 = @intCast((v >> 16) & 0xFFFF);
    if (w == 0 or h == 0) return null;
    return .{ .w = w, .h = h };
}

test "testSuggestedSize unpacks width and height and treats zero as keep" {
    try std.testing.expect(testSuggestedSize(0) == null);
    try std.testing.expect(testSuggestedSize(1200) == null); // no height
    const s = testSuggestedSize(1200 | (900 << 16)).?;
    try std.testing.expectEqual(@as(i32, 1200), s.w);
    try std.testing.expectEqual(@as(i32, 900), s.h);
}

/// DEBUG BUILDS ONLY: where the full-screen reveal should believe the pointer
/// is (T2011), as screen x/y in wparam/lparam. The background test desktop has
/// no cursor to move, so without it no acceptance script could push the
/// pointer against the top edge. Once one arrives the poll reads this point
/// instead of the real cursor for the rest of the window's life. A release
/// build ignores it.
pub const WM_APP_TEST_FULLSCREEN_POINTER: u32 = w32.WM_APP + 41;

/// Close the window the way a SHIFT-click on the caption X does (T1806): the
/// Disconnect / Close question of a remote window is answered with its default,
/// Disconnect, instead of being asked. The X posts it in place of SC_CLOSE when
/// Shift was down at the click; the handler then runs the ordinary SC_CLOSE, so
/// nothing about the close differs except the skipped question. Being a message
/// rather than a key state read later, it is also how an acceptance script on a
/// background desktop - where no key can be held - drives the same path.
pub const WM_APP_SHIFT_CLOSE: u32 = w32.WM_APP + 40;

/// A screen reader invoked a tucked pane's strip (T2122): lParam is the pane,
/// by address. Posted by `strip_uia_provider` from inside a UI Automation
/// call, so the pane is brought forward from the message loop, as a click is.
pub const WM_APP_STRIP_INVOKE: u32 = w32.WM_APP + 56;

/// Hero-mode carousel thumbnail refresh period (Mac parity: 0.15s).
pub const HERO_SNAP_INTERVAL_MS: u32 = 150;
pub const HERO_SNAP_TIMER_ID: usize = 0x4853; // 'HS'

/// Hero-mode animation clock (T59b): one ~16ms timer, alive only while a
/// selection slide (0.35s, Mac parity) and/or carousel re-center (0.3s)
/// runs; progress comes from a real-time clock, not tick counts.
pub const HERO_ANIM_TIMER_ID: usize = 0x4841; // 'HA'
pub const HERO_ANIM_TICK_MS: u32 = 16;

/// Delay timer for the tab cwd tooltip (T447): armed when the pointer
/// lands on a tab, cancelled when it leaves; the tooltip shows when it
/// fires. The delay itself is the system double-click time — the same
/// value native tooltips use for their initial show.
pub const TAB_TIP_TIMER_ID: usize = 0x5450; // 'TP'

/// What the window's ONE tooltip control is currently describing (T1417).
/// The tab strip and the caption band's connection pill share a single
/// comctl32 control, one delay timer and one theme-reset path; this says which
/// of them armed the timer, so the fire derives the right text and a stale
/// leave from the OTHER region cannot cancel it. `tab` reads its index from
/// `hover_tab`, `pill` its state from the reconnect ladder, `button` (the "…"
/// and the system trio, T1733) its text from `caption_hover` and the zoom
/// state, all at fire time.
const TipSubject = enum { none, tab, pill, button };

/// Dwell timer for a rearrange drag resting on a tab button (T1537): armed
/// when the pointer settles on a tab mid-drag, cancelled the moment it moves
/// to a different tab or off the strip, and it SWITCHES to that tab when it
/// fires — so a pane can be carried into a tab it is not currently looking at.
///
/// 500ms is Mac's `PaneDragTabHover.dwell`. Shorter and the strip snatches
/// tabs away while the pointer is merely crossing it on the way to the drop;
/// longer and the gesture reads as broken.
pub const TAB_DWELL_TIMER_ID: usize = 0x5457; // 'TW'
pub const TAB_DWELL_MS: u32 = 500;

/// The focused-pane glow's fade clock (T1834): ~16ms, alive only for the
/// `pane_elevation.GLOW_FADE_MS` after a focus change.
pub const FOCUS_GLOW_TIMER_ID: usize = 0x4647; // 'FG'
pub const FOCUS_GLOW_TICK_MS: u32 = 16;

/// The busy light's clock (T1899): `busy_light.FRAME_MS` while a light
/// circles, `busy_light.IDLE_TICK_MS` when Animation effects are off (only
/// the report's expiry needs a clock then), and not running at all while no
/// visible pane reports progress.
pub const BUSY_LIGHT_TIMER_ID: usize = 0x424C; // 'BL'

/// The coalesced pane-sidebar refresh a title change asks for (T1935). Claude
/// Code animates its title several times a second in every pane, and each
/// change used to rebuild this window's sidebar and every all-windows list at
/// once; now they land together at most every `SIDEBAR_SYNC_MS`.
pub const SIDEBAR_SYNC_TIMER_ID: usize = 0x5353; // 'SS'

/// The full-screen reveal poll (T2011): `fullscreen_exit.POLL_MS`, alive only
/// while this window is full screen.
pub const FULLSCREEN_POLL_TIMER_ID: usize = 0x4653; // 'FS'

/// The stacked-pane carousel slide's clock (T2102): ~16ms, alive only while
/// cards are still catching up with their slots (`pane_stack_slide.glide_ms`,
/// T2268) - a glide that has caught up under a drag stops it and rests.
pub const STACK_SLIDE_TIMER_ID: usize = 0x534C; // 'SL'
const STACK_SLIDE_TICK_MS: u32 = 16;

/// A drag's rest (T2459): re-armed on every pointer move of a divider or grip
/// drag, it fires once the hand has been still `drag_hold.quiet_ms`, and the
/// terminals held under the drag take their size.
pub const DRAG_QUIET_TIMER_ID: usize = 0x4451; // 'DQ'
/// A drag move's coalesced layout pass (T2769): armed when a move wrote the
/// pane visuals but left its pass because one ran less than a frame ago, so
/// a pointer that stops still has its windows land.
pub const COMP_DRAG_TIMER_ID: usize = 0x4344; // 'CD'
/// Writes the resize trace's ring out once a resize goes quiet (T2600).
pub const RESIZE_TRACE_FLUSH_TIMER_ID: usize = 0x5254; // 'RT'
/// A burst of size changes outside the modal size loop has gone quiet
/// (T2986): the desk's canvas goes and the desk is laid out for the window.
pub const SIZE_BURST_TIMER_ID: usize = 0x5342; // 'SB'
/// Lands a title held while nobody can see the window (T2912):
/// `held_title.interval_ms` after the first hold.
pub const HELD_TITLE_TIMER_ID: usize = 0x4854; // 'HT'
/// Single-window mode (T3193, Mac `WorkspaceHost.windowDidResize`): a resize
/// of the shared window has settled (`workspace_host.resize_settle_ms` after
/// its last size step), and every PARKED workspace is laid out at the new
/// size. Deliberately NOT in `window_timer_ids`: it belongs to the HWND, not
/// the workspace on show, so a switch inside the window keeps it armed and it
/// fires to the adopter, which lays out every parked workspace the same way -
/// the one that just surrendered included.
const PARKED_RELAYOUT_TIMER_ID: usize = 0x5052; // 'PR'
/// Single-window mode's shade crossfade (T3183, Mac `PaneDeskFade`): steps on
/// the frame clock for `desk_fade.duration_ms` after a workspace adopts the
/// window from one with another gradient. In `window_timer_ids`: the fade is
/// the workspace on show's, and a switch mid-fade ends it.
pub const DESK_FADE_TIMER_ID: usize = 0x4446; // 'DF'
/// A pane header's drop slot opening, moving or closing (T4315,
/// `header_drop_slot.slide_ms`): steps every `header_drop_slot.frame_ms`
/// while a slot moves. In `window_timer_ids`: the slots are the workspace on
/// show's.
pub const HEADER_SLOT_TIMER_ID: usize = 0x4844; // 'HD'

pub const SIDEBAR_SYNC_MS: u32 = 250;
pub const HERO_SLIDE_MS: f32 = 350.0;
pub const HERO_RECENTER_MS: f32 = 300.0;

/// During a hero divider drag the leaf resize (MoveWindow of every leaf)
/// is throttled to 80ms while the carousel repaints every tick — the Mac
/// debounces grid reflow by the same 80ms (T58 decision 4).
pub const HERO_DRAG_RESIZE_MS: i64 = 80;

/// Maximum number of tabs per window.
pub const MAX_TABS: usize = 64;

/// The strip shape a set of grow-only tab widths was fitted to (T249). See
/// `tab_sticky_key`.
const StickyKey = struct { count: usize, strip_w: i32, scale: f32 };

/// The parent App.
app: *App,

/// The top-level window handle.
hwnd: ?w32.HWND = null,

/// DWM is composing this window by per-pixel alpha (T1787): the terminal
/// background shows through at `background-opacity` while text stays opaque.
/// Off for an opaque config and for a window toggled opaque with
/// `toggle_background_opacity`. Only `setTranslucent` moves it.
translucent: bool = false,

/// Closed terminal pane windows kept hidden for the next pane in this window
/// (T2597, `pane_pool.zig`): a plain child's presents leave a window-sized GPU
/// allocation behind that only this window's destruction frees, so reusing
/// the window bounds them by the most panes it ever held. Win32 destroys
/// whatever is parked here along with this window. GUI thread only.
pane_pool: pane_pool_rules.Pool(w32.HWND) = .{},

/// The user toggled this window opaque with `toggle_background_opacity`
/// (Mac's `isBackgroundOpaque`). Kept apart from `translucent` so a config
/// reload can recompute the mode without forgetting the toggle (T1789):
/// `syncTranslucency` applies `opacity_mode.wantsTranslucent` of the two.
toggled_opaque: bool = false,

/// Tab split trees owned by this window (fixed-capacity inline array).
tab_count: usize = 0,
tab_trees: [64]SplitTree(PaneView) = undefined,
/// The exact ratios behind a tree's f16 ones (T2485 D19): written by
/// `setSplitRatio`, read by the grid. Tied to the node array of the tree it
/// was written for, so any other tree (another tab, a replaced tree) reads
/// its own f16 ratios. Ratios are only written on the active tab.
ratio_shadow: split_ratio_shadow.Shadow = .{},

/// The currently focused PANE within each tab — a terminal or a viewer
/// (T90c). Call sites that genuinely need a terminal narrow with
/// `.surface()`; the rest work on any leaf.
tab_active_pane: [64]*PaneView = undefined,

/// Each tab's stable identity (T1048) — the tab-level analogue of
/// `layout_uuid`, and the key in-place recovery pairs a captured tab with the
/// live one it came from. Generated when the tab slot is filled, travels with
/// the tab through every insert/close/reorder shuffle, and is re-adopted by a
/// restore, so the value names the same tab across a rebuild, a relaunch or a
/// crash. Before this, recovery paired tabs by POSITION, which a tab closed
/// during the seconds-long re-dial silently shifted — every later tab then
/// re-ATTACHed its neighbour's sessions. Fixed-size, so a tab always has one
/// and there is no failure path.
tab_uuid: [MAX_TABS]pane_id.Buf = [_]pane_id.Buf{[_]u8{'0'} ** pane_id.len} ** MAX_TABS,

/// Each tab's place in the order tabs were opened, app-wide (T3134; Mac
/// 5558742c6 `openedOrder`). The all-windows list orders tabs that share a
/// name (every new shell is `~`) by it, so a new one lands at the end of its
/// namesakes. Minted when the slot is filled (`mintTabOpened`) and, like
/// `tab_uuid`, travels with the tab through every insert/close/reorder
/// shuffle - a tab dragged along the strip keeps its place in the list. A
/// restore opens tabs in the saved layout's order, so a relaunch keeps it.
tab_opened: [MAX_TABS]u64 = [_]u64{0} ** MAX_TABS,

/// Index of the currently active (visible) tab.
active_tab: usize = 0,

/// Whether the tab bar is visible (shown when >1 tab).
tab_bar_visible: bool = false,

/// How many times `invalidateTabBar` has asked for a non-empty strip
/// repaint, wrapping (T1591). Only differences are meaningful: the config
/// reload logs its own delta, so a test can tell "the reload asked" from "the
/// capture repainted it anyway".
tab_bar_invalidations: u32 = 0,

/// Whether this window is in pane rearrange mode (T1524). While it is on,
/// the tab strip is forced visible because it is a drop target, and every
/// pane carries a drag header (T1525). Window-scoped, not per-tab: the mode
/// is about moving panes BETWEEN tabs, so a mode that ended at the tab
/// boundary would be the wrong shape.
rearrange_mode: bool = false,

/// Which pane header the pointer is inside, and which part of it (T1530).
/// Drives the hover treatment the same way `hover_split` drives the divider's,
/// and is cleared by `resetPointerTransients` with every other hover.
rearrange_hover: ?RearrangeHover = null,

/// The pane drag in flight, if one is (T1531). Non-null from the press on a
/// pane header until the button comes back up (or the capture is taken away),
/// and `active` only once the pointer has travelled past the click threshold.
rearrange_drag: ?RearrangeDrag = null,

/// The drop slots open in this window's pane headers (T4315, Mac
/// `PaneHeaderTabSlot`): the one a pane dragged over a header opens, and one
/// still closing in the header the pointer just left. Set by the drag's
/// window (which may be another window) on every move, cleared when any drag
/// ends.
header_slots: [2]?HeaderSlot = .{ null, null },

/// The layered popup that previews where a dragged pane would land (T1531).
/// Created on the first drag this window sees and destroyed with the window,
/// like every other overlay of ours.
drop_preview: ?*DropHighlight = null,
/// The card under the pointer during a pane drag (T2703), created on the
/// first drag that wants one and destroyed with the window.
drag_ghost: ?*PaneDragGhost = null,
/// The screen point the live pane drag last moved to (T2703), where the
/// ghost card is re-drawn when the pane's picture lands.
drag_pointer: ?pane_drag_ghost.Point = null,

/// Caption button under the pointer, if any (T254). The band's pixels are
/// client but its mouse messages arrive as NC, so this is driven by
/// `WM_NCMOUSEMOVE`/`WM_NCMOUSELEAVE`, not by the strip's tracking.
caption_hover: ?caption_layout.Button = null,
/// Caption button the left button went down on. A click only fires when the
/// release lands on the SAME button — press-then-slide-off must cancel, which
/// is what every native button does and what makes a mis-aimed close
/// recoverable.
caption_pressed: ?caption_layout.Button = null,
/// Whether `TME_NONCLIENT` tracking is armed, so a hover can un-hover.
tracking_nc_mouse: bool = false,

/// Painted width of the remote connection pill (T367), 0 when this window has
/// none. Cached rather than measured on demand because `captionLayout` runs on
/// every `WM_NCHITTEST` — i.e. on every mouse move over the band — and the
/// width follows a GDI-measured label. `refreshRemotePill` is the one writer;
/// it runs when the ladder moves and when the DPI does.
remote_pill_w: i32 = 0,
/// What the pill last SAID (T2894): a hash of its mode and label, so a change
/// that keeps the width ("Box12" -> "Box21", a same-width rename from the relay
/// directory) still repaints. `refreshRemotePill` is the one writer.
remote_pill_said: u64 = 0,
/// The pill label's font: the type ramp's CAPTION role, which is the badge
/// size, not the 16 px face the tab titles use. Owned; created and deleted
/// alongside `tab_font`.
pill_font: ?*anyopaque = null,

/// DPI scale factor (DPI / 96.0).
scale: f32 = 1.0,

/// The rung the update badge was last painted at, so a change of colour is
/// logged once rather than on every repaint (T1674). Null until a badge has
/// been painted in this window.
painted_update_urgency: ?update_badge.Urgency = null,

/// Hit-test rectangles for each tab in the tab bar. Zero-initialized
/// so input handlers that read it before the first paint (e.g., a
/// synthetic WM_LBUTTONDOWN during startup) get a no-match instead of
/// stack garbage.
tab_rects: [64]w32.RECT = std.mem.zeroes([64]w32.RECT),

/// Hit-test rectangle for the "+" (new tab) button.
new_tab_rect: w32.RECT = .{ .left = 0, .top = 0, .right = 0, .bottom = 0 },

/// Hit-test rectangle for the chevron beside the "+" that drops down the
/// shell list (T3768). Zero on a strip that has none (a remote window), which
/// every half-open hit test misses.
new_tab_menu_rect: w32.RECT = .{ .left = 0, .top = 0, .right = 0, .bottom = 0 },

/// Whether that chevron is being hovered.
hover_new_tab_menu: bool = false,

/// The shell list (T3753) is the menu tracking right now, so the chevron
/// lights as pressed and the "≡" - which lights for its own menu - does not.
shell_menu_open: bool = false,

/// Index of the tab currently being hovered (-1 = none).
hover_tab: isize = -1,

/// The tab button a pane drag is resting on while its dwell clock runs
/// (T1541), drawn in the `dwelling` surface so the tab says it is about to
/// open. -1 = none. Owned by the DRAGGING window's `armTabDwell`, which may
/// light a tab in another window's strip (T1543); cleared when the pointer
/// leaves the tab, when the dwell fires, and when the drag ends. Never set
/// outside a drag, so a plain pointer resting on a tab is still a hover.
dwell_lit_tab: isize = -1,

/// Whether the close button on the hovered tab is being hovered.
hover_close: bool = false,

/// The tab cwd tooltip (T447): a native comctl32 track-mode tooltip that
/// shows the hovered tab's focused pane's working directory (or a viewer
/// pane's location), created lazily on first show. Null until then.
tab_tip_hwnd: ?w32.HWND = null,

/// Whether the tab tooltip is currently activated (visible).
tab_tip_shown: bool = false,

/// UTF-16 text handed to the tooltip control. The control keeps the
/// POINTER it was given rather than copying, so the buffer must live as
/// long as the tool does — it lives here, on the window.
tab_tip_text: [tab_tooltip.max_tip_len + 8]u16 = undefined,

/// Which region armed or is showing the tooltip above (T1417): the tab strip
/// or the caption's connection pill. `.none` while nothing is armed.
tip_subject: TipSubject = .none,

/// Whether each tab's painted title was ELIDED at the last strip paint —
/// the laid-out tab was narrower than `preferredWidth` of its measured
/// title, which by the T235 inverse invariant is exactly "the title rect
/// could not hold the text". Read by the tooltip (T556) to decide whether
/// the full title must ride above the cwd. False until the first paint,
/// which reads as "nothing elided" — the tip then stays cwd-only, the
/// pre-T556 behavior.
tab_title_elided: [64]bool = [_]bool{false} ** 64,

/// Whether the "+" (new tab) button is being hovered.
hover_new_tab: bool = false,

/// Hit-test rectangle for the "≡" (menu) button at the right end of the tab
/// strip — the host for the menu system (T190). Zero until the first paint,
/// which reads as "no match" for the input handlers.
menu_btn_rect: w32.RECT = .{ .left = 0, .top = 0, .right = 0, .bottom = 0 },

/// Whether the "≡" (menu) button is being hovered.
hover_menu_btn: bool = false,

/// The menu is currently tracking (`TrackPopupMenuEx` is on the stack).
/// Guards against re-entering the modal loop from a second click/key while
/// it is up — the second `TrackPopupMenuEx` would nest and the first would
/// return a stale result.
menu_open: bool = false,

/// Tab drag state: which tab is being dragged (-1 = none).
drag_tab: isize = -1,
/// Starting X position of the drag.
drag_start_x: i16 = 0,
/// Whether the drag has exceeded the threshold and is active.
drag_active: bool = false,

/// Inline tab rename: Edit control HWND, font, and target tab index.
rename_edit: ?w32.HWND = null,
rename_font: ?*anyopaque = null,
rename_tab: usize = 0,

/// The "Rename Window" dialog (ctrl+shift+r), when open. Owned by
/// RenameDialog itself; this is a backreference for key routing and
/// teardown.
rename_dialog: ?*RenameDialog = null,

/// The open "Set Pane Banner" editor (T35), or null. Same lifecycle deal
/// as rename_dialog: owned by the BannerDialog itself, backreference for
/// key routing and teardown.
banner_dialog: ?*BannerDialog = null,

/// The open "New Remote Window" machine chooser (T22c), or null. Modal to
/// this window while open; a backreference for key routing and teardown.
machine_chooser: ?*MachineChooser = null,

/// UTF-16 title buffers for each tab (for painting the tab bar).
tab_titles: [64][256]u16 = undefined,

/// Length of each tab title in UTF-16 code units.
tab_title_lens: [64]u16 = undefined,

/// True while the user has pinned a tab's title ("Change Tab Title…"
/// prompt or the inline tab rename, T92). A pinned tab title ignores
/// pane-driven updates until cleared with an empty rename (Mac
/// BaseTerminalController.titleOverride parity).
tab_title_pinned: [MAX_TABS]bool = [_]bool{false} ** MAX_TABS,

/// Grow-only high-water PAINTED width per tab (T249), in tab order — what
/// `tab_strip.applySticky` ratchets and `tab_strip.layout` is actually handed.
/// A tab widens the instant its title needs the room and narrows only when
/// `tab_sticky_key` below says the strip was re-fitted; see that field.
tab_sticky_w: [MAX_TABS]i32 = [_]i32{0} ** MAX_TABS,

/// Each tab's last measured title width and the key it was measured under
/// (T3117), so a strip paint only calls `GetTextExtentPoint32W` for the tabs
/// whose title, bell prefix, font or scale actually moved.
tab_title_widths: tab_title_width.Cache(MAX_TABS) = .{},

/// The strip geometry `tab_sticky_w` was fitted to. `null` — or any
/// disagreement with the strip being painted — re-fits every tab to its
/// current title on the next paint, which is how a tab NARROWS.
///
/// The three components are the whole definition of a structural relayout: a
/// tab opened or closed (`count`), the window resized (`strip_w`), the DPI
/// changed (`scale`). Two more null it explicitly because they change none of
/// the three: a reorder (`moveTabTo`), whose per-index marks now belong to the
/// wrong tabs, and an explicit tab rename (`setTabTitlePin`), which is the user
/// changing what the tab IS while looking at it — the ratchet is for the string
/// a shell rewrites behind your back, not for one you typed.
tab_sticky_key: ?StickyKey = null,

/// True while the pointer is anywhere inside the tab strip — over a tab, over
/// the empty run, over the "+" or the menu button (T737). While it is set the
/// grow-only ratchet above stops raising, so no tab can widen and slide its
/// neighbours out from under a hand that is already resting on them.
///
/// It is deliberately wider than `hover_tab`, which only says the pointer is
/// over a TAB: the click that lands on the wrong tab is aimed at a tab the
/// pointer has not reached yet, so the empty run and the button band have to
/// count as "pointing at the strip" too.
///
/// Cleared by `WM_MOUSELEAVE` and by any move below the strip; the transition
/// back to false repaints, which is when the deferred growth lands.
pointer_in_strip: bool = false,

/// User-assigned accent color per tab (T72, Mac TerminalTabColor parity).
/// Set from the tab context menu; painted as a stripe in the tab bar.
tab_colors: [MAX_TABS]tab_color.TabColor = [_]tab_color.TabColor{.none} ** MAX_TABS,

/// Whether the window is currently in fullscreen mode.
is_fullscreen: bool = false,

/// Saved window style for restoring from fullscreen.
saved_style: u32 = 0,

/// Saved placement for restoring from fullscreen (T2011). A placement, not a
/// rect: it carries the maximized state AND the normal rect behind it, so a
/// window that was maximized comes back maximized and still un-maximizes to
/// the size it had before.
saved_placement: ?w32.WINDOWPLACEMENT = null,

/// The "Exit full screen" button (T2011), created on first entry and kept
/// for the next one.
fullscreen_exit_btn: ?*FullscreenExit = null,

/// When the entry notice expires, in `std.time.milliTimestamp` ms.
fullscreen_notice_until_ms: i64 = 0,

/// Who is asking for the NEXT fullscreen toggle, when it is not a keybind
/// (T2011). The menu and the palette set it just before performing the
/// action, and the toggle consumes it, so the log names the real trigger.
fullscreen_trigger_hint: ?fullscreen_exit.Trigger = null,

/// DEBUG BUILDS ONLY: the pointer a test posted (`WM_APP_TEST_FULLSCREEN_POINTER`).
fullscreen_test_pointer: ?w32.POINT = null,

/// Font used for painting the tab bar (Segoe UI).
tab_font: ?*anyopaque = null,

/// Whether WM_MOUSELEAVE tracking is active for the tab bar.
tracking_mouse: bool = false,

/// Whether this window is a quick terminal (borderless popup, no tabs).
is_quick_terminal: bool = false,

/// The pane sidebar (T1828): the column left of the grid listing every pane
/// of the active tab. Created on the first layout; null on the Quick
/// Terminal, which has no chrome for it (Mac leaves it out there too).
sidebar: ?*PaneSidebar = null,

/// Set by `applyOcclusion` while nobody can see this window (T1951).
occluded: bool = false,
/// The share of the client area on view at the last visibility poll, in
/// thousandths (T3761, `occlusion.View`).
seen_permille: u16 = 1000,
/// The pace this window's terminal panes were last told (T3761,
/// `renderer/pace.zig`): full in the window in use, capped elsewhere.
pace: pace_cap.Pace = .full,
/// The title (and tab-strip repaint) held while nobody can see this window
/// (T2912, `held_title`); `title_landed` says a first title has been set.
title_hold: held_title.Held = .{},
title_landed: bool = false,
/// The hover grab handle (T1830): one popup that sits on whichever pane's
/// top band holds the pointer. Created on the first mouse move; null on the
/// Quick Terminal, which has no other window or tab to drag a pane to.
grab_handle: ?*PaneGrabHandle.PaneGrabHandle = null,
/// Expanded = the flat panel; collapsed = the mini rail (T2289: one toggle
/// switches them, Mac e77422577). Hidden = no column. Layout state, so new
/// windows start from the last choice (`PaneSidebar.remembered`), as Mac's
/// do.
pane_sidebar_expanded: bool = false,
pane_sidebar_hidden: bool = false,
/// The pane sidebar's own list order (T2302, Mac `PaneSidebarState.order`):
/// stable pane ids, empty until the first reorder, which means the tree's
/// order. One list for every tab - pane ids are unique across them - read
/// through `pane_sidebar.rosterOrdered`. Layout state: it persists.
pane_sidebar_order: [sidebar_order.max_ids]pane_id.Buf = undefined,
pane_sidebar_order_len: usize = 0,
/// The expanded panel's preferred width.
pane_sidebar_width_dip: f32 = pane_sidebar.default_width_dip,
/// `tabBarLeft()` as the strip last saw it (T1900): the sidebar's column
/// moving under a strip that starts at its edge moves the tabs too.
pane_sidebar_strip_left: i32 = 0,

/// A title-driven sidebar refresh is waiting on `SIDEBAR_SYNC_TIMER_ID`
/// (T1935).
sidebar_sync_armed: bool = false,

/// The elevated pane style's desk and card bitmaps (T1831). Empty until the
/// first elevated paint; freed in `deinit`.
pane_desk: PaneDesk = .{},
/// The window's real DC while `paintAlphaCorrect` runs a painter into its
/// marker buffer (T1852). The desk carries its own alpha - the gradient at
/// `background-opacity`, the cards opaque - which the marker pass would
/// flatten to opaque, so the desk is blitted here instead, underneath the
/// chrome the buffer then blends over it.
desk_hdc: ?w32.HDC = null,
/// This window's OWN gradient (T1832; Mac `deskVariant`): set by
/// `+new-window --color=random` and by a window opened by hand, in the
/// elevated style. Null is the default ocean desk. Persisted (the seed) with
/// the window's layout, so a restore keeps it; the palette is derived per
/// theme when the desk is painted.
desk_variant: ?desk_palette.Variant = null,
/// Single-window mode's shade crossfade (T3183): the gradient of the
/// workspace that left, faded out over this one's from `desk_fade_t0_ms`.
/// Null outside a fade. The counters are the `workspaces` seam's.
desk_fade_from: ??desk_palette.Variant = null,
desk_fade_t0_ms: i64 = 0,
desk_fades_started: u32 = 0,
desk_fade_frames: u32 = 0,
desk_fade_last_keep: u8 = 0,
/// The pane style the current layout was computed for, so a config reload
/// that flips it relayouts rather than only recolouring.
applied_pane_style: pane_elevation.Style = .elevated,
/// The pane minimum the current layout was computed for (T2587), so a reload
/// that changes `macos-pane-min-width` / `-height` relayouts.
applied_pane_minimum: pane_stack_layout.Metrics.Minimum = .{},
/// Whether the current layout was computed with the pane header on (T4273),
/// so a reload that flips `macos-pane-header` resizes every pane once.
applied_pane_header: bool = false,
/// The focused-pane glow (T1834): the pane it is moving to, the pane it is
/// leaving, and when the move started. Compared by address against the
/// grid's live slots and never dereferenced, so a pane closed mid-fade
/// simply stops matching.
glow_to: ?*PaneView = null,
glow_from: ?*PaneView = null,
glow_t0_ms: i64 = 0,
/// The glow on the compositor (T2574): what each of the chrome host's two
/// glow layers is lit for, whether the current move's fade has been handed
/// to DWM yet, and the desk uploads counted when it was.
glow_layers: [2]GlowLayerState = .{ .{}, .{} },
glow_fade_declared: bool = false,
glow_fade_mark: u32 = 0,
/// T4026: whether this move's first paint left the pane the glow moves TO
/// without a layer (`GLOW_OPEN_DEFER_MS`), and whether that layer is still
/// to be built - the fade's clock keeps painting until it is.
glow_open_deferred: bool = false,
glow_layer_owed: bool = false,
/// Whether this move's debug stall has run (T2627; `debugGlowStall`).
glow_stalled: bool = false,
/// The busy light (T1899): the interval its timer runs at (0 = stopped),
/// the signature of what the last sync saw lit - which panes, which shape,
/// which state - so a report that changes nothing visible costs no repaint,
/// and the clock every light in this window turns on.
busy_timer_ms: u32 = 0,
busy_sig: u64 = 0,
busy_t0_ms: i64 = 0,
/// This window's last WM_ACTIVATE answer (T2909): half of `inUse`.
activated: bool = false,

/// Split divider drag state.
dragging_split: bool = false,
/// A pass during this divider drag left a pane's card region uncut (T2932);
/// `endDividerDrag` makes the one cut that owes.
drag_region_held: bool = false,
/// Some pane's own visual carries the card shape for this drag (T2933,
/// `holdOnOwnVisual`); the end of the drag takes it off again.
drag_card_clips: bool = false,
/// `endDividerDrag` is under way (T2874): a glide landing inside it leaves
/// the held regions to its own end pass.
divider_drag_ending: bool = false,

/// A relayout the user is watching happen frame by frame — a divider drag or
/// a banner expand/collapse (T1031).
///
/// Neither is a modal size loop, so neither raises `WM_ENTERSIZEMOVE`, and
/// before this the only thing that put a pane on the synchronous-present path
/// was a window-frame drag — which was not actually taking it either, since
/// the event that path waits on had no caller (see `signalFrameDrawn`). So all
/// three interactions were showing background and then text.
/// `Surface.handleResize` reads this alongside its own `in_live_resize`, which
/// is what gives the three of them one path instead of three.
in_live_layout: bool = false,
/// T2666 (`GHOZTTY_RESIZE_BURST`): a pre-layout is running, so each pane the
/// pass waits on also holds its new-size frame for the burst (`burst_panes`).
burst_active: bool = false,
burst_panes: [MAX_FRAME_WAITS]*Surface = undefined,
burst_len: usize = 0,
/// Inside a modal size loop (`WM_ENTERSIZEMOVE` .. `WM_EXITSIZEMOVE`), for the
/// window as a whole (T2578); the panes keep their own `in_live_resize`.
in_size_loop: bool = false,
/// The step the size loop's last left or top edge grow took (T4019), set in
/// `WM_WINDOWPOSCHANGING` and read by the `WM_SIZE` after it to size the
/// viewers' pages one step ahead (`predictViewerPages`); null for any other
/// change.
page_grow_step: ?resize_prelayout.Step = null,
/// Size changes outside that loop (T2986): a burst of them paints the desk on
/// the edge drag's canvas too (`noteSizeStep`).
desk_burst: size_burst.State = .{},
/// The client rect the layout should use instead of the window's current one
/// (T2578). Set only while `WM_WINDOWPOSCHANGING` lays the panes out at the
/// size the frame is about to take, so they are presented before it changes;
/// read through `layoutClientRect`.
pending_client: ?w32.RECT = null,
/// The client rect the last pre-layout placed the panes at (T2603), until
/// the `WM_SIZE` it was for, or any other layout pass, takes it.
prelayout_laid: ?resize_prelayout.Rect = null,
/// The client rect of the frame that pre-layout painted under (T2711): what
/// of `prelayout_laid` the old frame did not clip.
prelayout_under: ?resize_prelayout.Rect = null,
/// `GHOZTTY_RESIZE_COMMIT_AT_FRAME` (T3968): the pre-layout's chrome commits
/// are held until the `WM_WINDOWPOSCHANGED` right after the frame change.
/// The panes' new-size frames (`burst_panes`, armed without the burst's latch
/// wait and repaint) and the viewer hosts' moves (`frame_moves`) are held
/// with them since T4083, and released at the same point.
frame_hold: bool = false,
/// The divider drag's composition thread, locked out for the length of a held
/// divider pass (T4332): its tick commits the shared device, so it would put
/// up the pass's half-done writes - a page placed, a desk with its new bar -
/// ahead of the held commit. Released with the hold.
frame_hold_thread: ?*CompDragThread = null,
/// T4154: the held step is a right or bottom edge GROW under
/// `GHOZTTY_RESIZE_GROW_LATCH`, so `growLatchGuard` waits out a latch before
/// the frame changes.
frame_hold_grow: bool = false,
/// T4154: when `growLatchGuard` let the frame change go (QPC ticks), 0 when it
/// did not run; `releaseFrameHold` measures the span from here.
grow_latch_mark: i64 = 0,
/// T4154: the measured span from the end of `WM_WINDOWPOSCHANGING` to the end
/// of the held release (`resize_burst.foldSpan`), in QPC ticks; 0 = not yet.
grow_latch_span: i64 = 0,
/// T4229: held steps released since `WM_ENTERSIZEMOVE`. The first one guards
/// `resize_burst.frame_span_first_us` and stays out of `grow_latch_span`.
grow_latch_steps: u32 = 0,
/// T4083: the commit-at-frame pre-layout is running, so `placeLeaf` records a
/// shown viewer host's move in `frame_moves` instead of making it.
frame_defer_moves: bool = false,
/// T3973: a grip drag's held pass (`holdDividerFrame`, `GHOZTTY_GRIP_FRAME_HOLD`)
/// defers the terminal cards' moves too, not only the viewer hosts'.
frame_defer_cards: bool = false,
/// T3973: `releaseFrameHold` commits the desk and waits for it before it
/// moves the cards (`grip_frame_hold.Mode.desk`), instead of after.
frame_hold_desk_first: bool = false,
/// T3973's `split` order (`grip_frame_hold.Mode.split`): `releaseFrameHold`
/// moves the shrinking cards, commits the desk with the growing cards'
/// visuals already at their new rects, and only then grows their windows.
frame_hold_split: bool = false,
frame_moves: [MAX_FRAME_WAITS]FrameMove = undefined,
frame_moves_len: usize = 0,
/// T2516: a pass left a held viewer's region uncut (`applyCardRegions`), so
/// `releaseFrameHold` cuts it once the move has landed.
frame_region_owed: bool = false,
/// The flat-style gutters the last divider paint drew (T2418), in client
/// pixels. A layout that moves a divider hands its old gutter to a pane, and
/// `WS_CLIPCHILDREN` keeps every later paint off it, so the old line and bar
/// stayed in the window's surface under the pane - shown each time the pane's
/// renderer lagged its new size, one copy per drag tick. `clearVacatedGutters`
/// fills them with the background before the next band paint.
painted_gutters: [MAX_DRAG_NODES * 2]w32.RECT = undefined,
painted_gutters_len: usize = 0,
/// The pane header bands painted into the window's surface since the last
/// layout cleared them (T4295, `vacated_headers.zig`): the gutters' defect
/// one level in. A header a layout moved left its old band under a pane, and
/// a divider drag showed it in the sliver beside the divider while the pane's
/// picture ran a frame ahead of the band paint. `clearVacatedGutters` fills
/// what is no longer a band, in the flat style.
painted_headers: vacated_headers.Record(MAX_DRAG_NODES * 2) = .{},
/// The active tab's stacked grid, built once per chrome paint and lent to
/// every reader inside it (T2994, `paint_memo.zig`): the gutters, the desk's
/// slots, the tucked strips and the lit bar used to lay it out once each.
grid_memo: paint_memo.PaintMemo(pane_stack_grid.Grid) = .{},
/// `GHOZTTY_KEEP_VACATED_GUTTERS`: skip that fill (and `clearVacatedPaneStrips`'s
/// fill of what a moved pane left), so the old lines stay in the
/// window's surface the way they did before T2418. The positive control
/// `split-divider.ps1` T734 counts them with; nothing in the product sets it.
keep_vacated_gutters: bool = false,
/// The pane rects `clearVacatedPaneStrips` is filling, for the paint callback
/// it hands `paintAlphaCorrect` (T2418). Empty outside that call.
vacated_pane_strips: []const w32.RECT = &.{},
/// Set when `clearVacatedPaneStrips` painted the DESK into what the panes left
/// (T2516), so the pass's closing desk paint blits whole rather than only what
/// it composed again - the strips' paint already composed it, clipped.
vacated_desk_painted: bool = false,
/// `GHOZTTY_CLEAR_WHOLE_GUTTERS`: clear every old gutter whole, the pre-T2400
/// shape, including the parts the new bands are about to repaint and the
/// pixels of a viewer pane standing over one. The negative control for the
/// divider drag's flat-colour flash.
clear_whole_gutters: bool = false,
/// `GHOZTTY_OVERLAYS_AFTER_BANDS`: the grid pass places the per-pane popups
/// after it paints the divider bands, the pre-T2414 order, so a banner still
/// at its old rect bites a block out of the accent bar. The negative control
/// for divider-flicker.ps1's bite count - which, measured 2026-11-02, the
/// shipped order bites too (T2642), so it shows teeth again only once that
/// regression is fixed.
overlays_after_bands: bool = false,
/// While a grid pass places its popups ahead of the band paint (T2642): a
/// banner strip that would GAIN a column is held back for
/// `placeHeldBanners`, after the paint. Placed first, a grown strip covered
/// the bar where it still stood for a composed frame - T2414's order is right
/// for a strip that shrinks and wrong for one that grows.
hold_gaining_banners: bool = false,
/// A banner the hold above skipped, still to be placed this pass.
banners_held: bool = false,
/// A banner that hold placed narrower, so the pass waits for the compositor
/// to show it before painting the bands (T2642).
banners_narrowed: bool = false,
drag_split_handle: SplitTree(PaneView).Node.Handle = .root,
drag_split_layout: SplitTree(PaneView).Split.Layout = .horizontal,
drag_start_rect: w32.RECT = .{ .left = 0, .top = 0, .right = 0, .bottom = 0 },
/// Where a divider drag's pointer is along the drag, in client pixels: which
/// grip its accent bar sits on once a fold has replaced the divider (T2270).
drag_split_at: i32 = 0,

/// The active tab's tree as it was when the divider was GRABBED, flattened for
/// `split_resize.plan` (T533). Every motion tick re-solves the compensation
/// against this rather than against the last tick's answer — an `f16` ratio
/// re-derived a few hundred times drifts, and a drag that goes out and comes
/// back has to land on the pixels it started on. Zero length means "no
/// compensation this drag" (a tree too big for the buffer, or a divider whose
/// own region could not be resolved), which degrades to the pre-T533 behavior
/// rather than to a wrong one.
drag_nodes: [MAX_DRAG_NODES]split_resize.Node = undefined,
drag_node_len: usize = 0,

/// The row a divider or stack-grip drag is in, as the drag found it (T2124,
/// T2263, Mac `RowDrag`): every step makes the row what the gutter's position
/// makes of it. Null when the drag is not in a row the layout reported, which
/// leaves it an ordinary resize.
row_drag: ?stack_drag.RowDrag = null,

/// A grip on a stacked row being dragged (T2124): between two cards on show,
/// or at the edge of a narrowed run. Null when none is.
grip_drag: ?GripDrag = null,

/// What the drag the user is watching is COSTING them (T1343), accumulated per
/// motion tick and reported once at drag end. Gated on `GHOZTTY_PERF` like
/// every other measurement on this thread, so an ordinary drag pays a bool.
drag_stats: drag_perf.Stats = .{},
/// The fold glide's frames over the same drag (T2448): when each tick ran and
/// what it cost, because a drag's motion passes delay the glide queued behind
/// them and that is the stepping the user sees.
glide_stats: drag_perf.GlideStats = .{},
/// Every glide's mean phase split and thread CPU (T3987), reported as the
/// glide lands, drag or no drag - a focus-driven fold never reaches the
/// drag-end `reportGlideCost`. `GHOZTTY_PERF` only.
glide_split: drag_perf.GlideSplit = .{},
/// Set while `stackSlideTick` runs, so a glide it lands is reported after
/// that tick's own cost is added (T3987).
glide_in_tick: bool = false,
glide_tick_prev: ?std.time.Instant = null,
/// The between-tick counters as the last glide tick ended (T2455).
glide_between_mark: drag_perf.GlideStats.Between = .{},
/// What the glide's strip faces cost to paint (T2461), alongside it: a 4K
/// fold paints a whole card into its face every frame, and this is the
/// number that has to stay inside the frame.
face_paints: u32 = 0,
face_max_us: u64 = 0,
face_total_us: u64 = 0,
/// Motion ticks of this drag that left their layout to the running glide
/// (`layoutDragStep`, T2448).
drag_layout_deferred: u32 = 0,
/// A deferred motion the glide has not laid out yet.
drag_layout_pending: bool = false,
/// This drag's compositor-first moves (T2769): pane visuals written and
/// committed ahead of a layout pass that coalesces behind them.
comp_drag_stats: comp_drag.Stats = .{},
/// The drag's clock origin, for the coalescer's nanoseconds.
comp_drag_base: ?std.time.Instant = null,
/// The current move's start, for its pointer-to-commit time (perf only).
comp_drag_move_t0: ?std.time.Instant = null,
/// A sidebar-edge move whose pass (and the panel's own sync and paint after
/// it) the coalescer left to a later move or the frame timer.
comp_drag_sidebar_pending: bool = false,
/// The divider drag's composition thread (T2770): the dragged visuals follow
/// the cursor on the compositor clock while this thread is busy. Null off
/// the composition tree, with the knob off, and between drags.
comp_drag_thread: ?*CompDragThread = null,
/// The thread follows a sidebar-edge drag (T2815), not a divider's.
comp_drag_thread_sidebar: bool = false,
/// The divider whose gutter is up as its own visual (T4294,
/// `GHOZTTY_DIVIDER_GUTTER_VISUAL`): the drag thread moves that picture with
/// the panes beside it, and the desk leaves the gutter plain meanwhile, so a
/// late desk paint can show neither a blank gutter nor an old bar. Null when
/// the desk draws every gutter.
drag_gutter_handle: ?SplitTree(PaneView).Node.Handle = null,
/// Set while `paintDividers` draws the gutter visual's own picture.
drag_gutter_rendering: bool = false,
/// The most composition-hosted viewer pages one publish of this drag gave
/// the thread, and the most of them with an edge on the gutter (T4085): the
/// `drag thread viewers` perf line.
comp_drag_viewer_pages: u32 = 0,
comp_drag_viewer_moving: u32 = 0,
/// Viewer pages on the dragged gutter held to the window pass, because the
/// desk draws that gutter (T4332): the `drag thread viewers` line's `held=`.
comp_drag_viewer_held: u32 = 0,
/// This drag's moves (a divider's or a sidebar edge's), for the debug stall
/// seam's trigger.
comp_drag_moves: u32 = 0,
/// The window's own `WM_PAINT`s during this drag, and what they cost.
drag_wm_paints: u32 = 0,
drag_wm_paint_us: u64 = 0,
drag_perf_on: bool = false,
/// A window-edge drag step under `GHOZTTY_PERF` (T2603): started at the
/// step's `WM_WINDOWPOSCHANGING`, read at the end of its `WM_SIZE`, so one
/// tick is everything the UI thread spends between the size loop asking for
/// a size and taking the next pointer move - T2578's pre-layout included.
edge_step: ?std.time.Timer = null,
edge_prelayout_us: u64 = 0,
edge_stats: struct {
    prelayouts: u32 = 0,
    prelayout_us: u64 = 0,
    size_us: u64 = 0,
    /// The sidebar card's section and material counts when the drag began
    /// (T2995): the summary reports what the drag added.
    card_allocs0: u32 = 0,
    card_paints0: u32 = 0,
} = .{},

/// Frame waits owed by the layout pass currently running (T1343).
///
/// A pane on the synchronous-present path blocks the UI thread until its
/// renderer has presented at the new size, which is what keeps DWM from
/// stretching stale content across a resize. Paid per pane it is also the
/// whole reason a splitter drag got slower the more panes were open: four
/// panes meant four 16 ms waits in a row for ONE mouse move. The panes render
/// on their own threads in parallel, so the serialization was only ever in the
/// waiting — collect the events here during the pass and wait for all of them
/// ONCE at the end, and the anti-flicker guarantee survives at a flat cost.
frame_wait_events: [MAX_FRAME_WAITS]w32.HANDLE = undefined,
frame_wait_len: usize = 0,
/// The panes behind those events (T1476). The wait has to be able to ask each
/// one "was the frame you just signalled drawn at the size I resized you to?",
/// and an event handle alone cannot answer that — which is how the wait came
/// to return satisfied on a frame the renderer had started BEFORE the resize.
frame_wait_panes: [MAX_FRAME_WAITS]*Surface = undefined,
/// The panes a live grid batch resized, whose resize work waits until every
/// one of them has had its uncovered-strip fill (T2485 D18b,
/// `endPaneBatchFilled`). `held_resizes_on` is true only inside that batch's
/// `EndDeferWindowPos`.
held_resizes: resize_paint.Pending(*Surface, MAX_FRAME_WAITS) = .{},
held_resizes_on: bool = false,
/// Viewer panes whose bounds sync the same batch held (T2838): drained after
/// the terminals' held resizes, so the ~2.5 ms of nav bar and WebView2 bounds
/// work runs while their renderers draw instead of inside the batch.
held_viewers: resize_paint.Pending(*ViewerPane, MAX_FRAME_WAITS) = .{},
/// A live grid pass cuts the card regions inside `endPaneBatchFilled`, after
/// the batch and BEFORE the held resize work wakes the panes' renderers
/// (T2732): cut after it, each `SetWindowRgn` on a resized GL pane waited on
/// that pane's first present at the new size, 0.4-1.2 ms a pane, every glide
/// tick. `cut_in_batch` asks for it; `cut_in_batch_done` says it ran.
cut_in_batch: bool = false,
cut_in_batch_done: bool = false,
/// Panes whose wait ended with the renderer's last present still at the OLD
/// size (T1476). This is the blink, counted: one displayed frame in which the
/// pane holds content for a size it no longer is.
frame_wait_stale: u32 = 0,
/// Panes that handed this pass a frame event, i.e. that took the
/// synchronous-present path (T1393). `frame_wait_len` is consumed by the
/// close, so it cannot answer "did anybody wait?" afterwards, and that is the
/// question the whole-window resize oracle is made of.
frame_wait_deferred: u32 = 0,
/// Panes resized by this pass that had never presented a frame, so the
/// synchronous present was declined by the rule rather than missed (T1393).
frame_wait_fresh: u32 = 0,
/// Panes resized by this pass under a held grid (T2623): the wait is declined
/// by the rule - the text does not change, and the strips the view opened are
/// filled - so the oracle counts them apart from a pane that was missed.
frame_wait_held: u32 = 0,
/// Nesting depth of `beginFrameWaitBatch`/`endFrameWaitBatch`. Layout paths
/// call each other (a hero relayout runs inside `layoutSplits`), and only the
/// outermost pass may do the waiting — an inner one that waited would put the
/// serial cost straight back.
frame_wait_depth: u8 = 0,
/// Microseconds the last completed batch spent blocked, for the perf line.
frame_wait_last_us: u64 = 0,
/// Frame waits the current pass performed, and how many of them ran out the
/// full timeout. The COUNT is the machine-independent statement of the defect:
/// whether one wait costs 16 ms depends on whether the compositor is
/// throttling presents, but how many times the UI thread stopped to wait is a
/// property of the code and nothing else.
frame_wait_count: usize = 0,
frame_wait_timeouts: usize = 0,
/// What the layout pass of this workspace's last `adoptWindow` did about
/// frames (T4363): panes it resized, frame waits, and waits that ran out.
/// The single-window hand-off line reports them, because the switch's time
/// was once put down to the frame wait without anyone reading these counts,
/// and they were zero.
adopt_frame: struct { resized: usize = 0, waits: usize = 0, timeouts: usize = 0 } = .{},
/// Of those waits, how many a renderer's present actually woke (T1035) — see
/// `drag_perf.WaitOutcome` for why this is not `count - timeouts`.
frame_wait_woken: usize = 0,
/// Of those waits, how many blocked at all (T2506): the rest found every
/// frame already presented, so they say nothing about whether a present wakes
/// a wait.
frame_wait_blocked: usize = 0,
/// Where the rest of a motion tick goes, so the breakdown is measured instead
/// of guessed at: the dim-overlay refresh at the end of every layout pass, and
/// the sum of the panes' own `sizeCallback` (grid reflow + renderer viewport +
/// PTY SIGWINCH). Both are `GHOZTTY_PERF`-only clocks.
frame_overlay_us: u64 = 0,
frame_resize_us: u64 = 0,
/// The pane-placement batch (`BeginDeferWindowPos` .. `EndDeferWindowPos`,
/// which dispatches every pane's `WM_SIZE` synchronously) and the divider-band
/// repaint that follows it. The two halves of the layout pass that are not the
/// wait or the overlays.
frame_place_us: u64 = 0,
/// Strip faces a grid layout pass retires, hidden only once the desk has
/// painted the strips they stood for (T2485 anomaly a, `retireStripFaces`).
face_hides: [MAX_FRAME_WAITS]*PaneView = undefined,
face_hides_len: usize = 0,
face_hides_deferred: bool = false,
/// A grid layout pass committed its strip faces straight after the placement
/// batch (T2485 D15 i, `commitStripFacesEarly`), so the overlay pass later in
/// the same pass leaves them alone; `face_region_planned` is set while those
/// faces take the region the pass's cut is about to apply.
strip_faces_placed: bool = false,
face_region_planned: bool = false,
frame_paint_us: u64 = 0,
/// The elevated style's card-region cut after placement (T1906).
frame_cards_us: u64 = 0,
/// The whole layout pass a motion tick triggered. Everything in the tick that
/// is NOT this is the ratio solve and the drag's own bookkeeping.
frame_layout_us: u64 = 0,
/// Panes that actually took a `WM_SIZE` in the current pass. Reported beside
/// the wait count because "0 waits" has two very different explanations —
/// nothing resized, or resizes are no longer synchronizing — and a measurement
/// that cannot tell them apart is not a measurement.
frame_wait_resizes: usize = 0,
/// `GHOZTTY_DRAG_SERIAL_WAIT`: put the per-pane wait back, so the two shapes
/// can be measured against each other on the same build and the same box
/// rather than compared across two builds (T1343). Measurement knob only —
/// nothing in the product sets it, and `test\win32\drag-perf.ps1` is what it
/// exists for.
frame_wait_serial: bool = false,
/// `GHOZTTY_DRAG_NO_HOLD` (T2690, `drag_hold.zig`): a drag holds no grids, so
/// every step resizes every terminal and waits for its frame the way it did
/// before T2459. Measurement knob only, for `test\win32\drag-perf.ps1`.
drag_hold_off: bool = false,
/// `GHOZTTY_RESIZE_WAIT_ANY`: end the resize wait on ANY presented frame, the
/// way it worked before T1476, instead of on one presented at the new size.
/// The negative control for the blink — and the shape that made it possible.
frame_wait_any: bool = false,
/// How long the current layout pass's batched frame wait may hold the UI
/// thread (T2738). One frame for a motion tick; `drag_perf.discrete_wait_ms`
/// for a pass the user triggers once and watches (`showTabIndex`,
/// `handleDpiChanged`, a maximize or the restore out of one - T4392).
frame_wait_budget_ms: u64 = drag_perf.frame_wait_ms,

/// The keyboard's equivalent of that snapshot (T1129). `resize_split` has no
/// key-up to end a gesture on, so the gesture ends itself: it remembers the
/// ratios its last plan wrote and starts over as soon as the tree stops
/// matching them. See `split_resize.KeyboardGesture`.
kbd_resize: split_resize.KeyboardGesture = .{},

/// The split node whose divider grab band the pointer is currently over
/// (T233). Design system §5: hover is a COLOR change, not only a cursor
/// change — a cursor tells nobody who is looking at the divider, and shows
/// up on no screenshot. Active-tab state, so it is dropped alongside the
/// hero transients whenever the tab or the tree changes.
hover_split: ?SplitTree(PaneView).Node.Handle = null,
/// The stack grip (an index into the active tab's grid `stack_handles`)
/// whose gutter the pointer is over (T2253): it shows the gutter's accent
/// bar, as a hovered divider does. Dropped with `hover_split`.
hover_grip: ?usize = null,
/// The pointer is over the gutter beside the pinned pane sidebar - the
/// elevated style's grip that resizes it (T2265) - so its accent bar shows.
hover_sidebar_edge: bool = false,
/// The gutter bar the last paint showed, so the debug oracle logs a change
/// rather than every frame of a drag (T2253).
gutter_bar_logged: ?gutter_bar.Lit = null,
/// Where `logGutterBarAt` last saw a dragged bar drawn off its gutter (T2270).
gutter_bar_at_logged: ?w32.RECT = null,

/// Which panes of a stacked row are on show (T2108): the window's pane focus
/// history and the rows the user collapsed, read by `stackGrid` as the
/// layout's provider. Made on first use; ephemeral, like Mac's.
pane_stacks: ?pane_stack_state.PaneStackState = null,
/// `pane_stacks.collapseStamp()` as the session layout last saw it (T3126):
/// a layout pass that moves it re-saves the window.
stack_persisted_stamp: u64 = 0,

/// The tucked pane whose strip the pointer is over (T2109): its label takes
/// Mac's stronger hover ink. Compared, never dereferenced.
strip_hover: ?*PaneView = null,

/// The window's UI Automation root (T2122), which describes the tucked
/// strips to a screen reader. Made on the first `UiaRootObjectId` ask;
/// detached on `WM_DESTROY`.
strip_uia_root: ?*strip_uia_provider.Root = null,

/// The strips' names as drawn once (T2871, `strip_label`), laid into the
/// desk's pixels on every paint after, and what draws and measures them: a
/// memory DC and the two turns of the face at `strip_label_height` pixels.
strip_labels: strip_label.Cache = .{},
/// What each strip's name was last painted saying (T2988): a tucked pane's
/// title change repaints its strip only when the strip would read differently.
strip_label_painted: strip_label_memo.Memo = .{},
/// What each pane header last painted (T4275): title, dim part and icon, so a
/// retitle repaints the headers only when one would read differently.
header_text_painted: strip_label_memo.Memo = .{},
/// A header reads differently since it was painted; the next coalesced
/// sidebar sync repaints the headers (T4275), so a spinner title costs one
/// header pass per `SIDEBAR_SYNC_MS`, not one per frame.
pane_header_stale: bool = false,
strip_label_dc: ?w32.HDC = null,
strip_label_height: i32 = 0,
strip_label_across: ?*anyopaque = null,
strip_label_down: ?*anyopaque = null,
/// The strip band's fill and its hovered fill (T2996), kept across paints.
strip_brush: brush_cache.CachedBrush = .{},
strip_hover_brush: brush_cache.CachedBrush = .{},

/// The carousel slide under way (T2102): the cards gliding to their new slots
/// after a stack's run changed. Null at rest.
stack_slide: ?pane_stack_slide.Slide = null,
/// When the glide last stepped, while its clock runs (T2268): each frame eases
/// by the time since. Null while it rests (caught up under a drag) or is over.
stack_slide_last: ?std.time.Instant = null,
/// Whether the next step is the glide's first since its clock started
/// (T2401): that one counts at most one display period, so the layout that
/// started it is not spent as motion nobody saw.
stack_slide_fresh: bool = false,
/// What the glide under way moved, for `reportGlideMoves` (T2571): child
/// windows placed, and pane visuals moved in the composition tree instead.
/// `glide_moves_report` is the ended glide whose landing pass reports them.
glide_child_moves: u32 = 0,
glide_tree_moves: u32 = 0,
/// The glide's ticks that ran the live layout pass, and those that only
/// stepped the glide because everything on the move was declared (T2828),
/// for the landing's report.
glide_laid_ticks: u32 = 0,
glide_quiet_ticks: u32 = 0,
/// How many tree panes' card shadows were up as visuals at the last desk
/// paint (T2741), for the log line that says when it changes.
tree_shadows_up: usize = 0,
/// A window-edge drag took the tree shadows down (T4075): `WM_EXITSIZEMOVE`
/// repaints the desk so they go back up, whatever size the drag ended at.
tree_shadows_held: bool = false,
/// How many of those carried their whole card (T2793).
tree_wholes_up: usize = 0,
/// The tucked strips' blade shadows on the compositor (T2796).
blade_rides: blade_rides_mod.Set = .{},
glide_moves_report: bool = false,
/// The desk's compose counters when the stack glide began (T2793), for the
/// landing's report: how often the glide recomposed the desk, and how often
/// because a card on it had moved.
glide_desk_mark: ?struct { misses: u32, card_misses: u32, permille: u64, full_moves: u32 } = null,
/// The desk paints in which a card at its full share - one that could ride
/// whole - moved on the desk (T2793): what bodies riding their layers take
/// to zero, and what is left of a glide's desk work when they cannot. The
/// cards the last paint laid at full share, by view, to compare against.
desk_full_moves: u32 = 0,
desk_full_cards: [MAX_DRAG_NODES]struct { view: *PaneView, card: pane_elevation.Card } = undefined,
desk_full_n: usize = 0,
/// The first tick of a glide has yet to run: `GHOZTTY_DEBUG_GLIDE_STALL_MS`
/// blocks the thread right after it (T2572) - or, under
/// `GHOZTTY_DEBUG_GLIDE_STALL_AT=unfold`, after the tick an opening card's
/// content is well in (T2779).
glide_stall_due: bool = false,
/// This glide's unfold stall (`GHOZTTY_DEBUG_GLIDE_STALL_AT=unfold`) is
/// spent (T2779).
glide_unfold_stalled: bool = false,
/// A test's slow frames (T2442; `GHOZTTY_STACK_SLIDE_DT_MS`, read once): every
/// tick steps the glide as if this long had passed. Null in use.
stack_slide_dt_ms: ?f64 = null,
/// Whether the glide under way is the grid's for the pane sidebar collapsing
/// or expanding (T2406): the sidebar's card follows it step by step.
stack_slide_column: bool = false,
/// When that glide's leading pane visual went to the compositor (T2872): the
/// instant its follower started, which the sidebar column's declaration
/// joins, so the card's edge and the grid's leading card run one curve from
/// one start instead of the column's starting a frame behind. Null until the
/// leading pane of the column glide is declared.
stack_slide_column_t0: ?std.time.Instant = null,
/// The host's commits held from that leading pane's declaration until the
/// sidebar has declared its column in the same layout pass (T2872), so the
/// two go up in one commit and start moving in one frame; released by the
/// sidebar's placement, or at the latest by the glide's first tick.
column_commit_hold: bool = false,
/// The pane sidebar's column handed to the compositor for the grid glide it
/// follows (T2827, `declareSidebarColumn`): its two frames under one visual
/// in the window's face layer, the right edge on the grid's follower.
sidebar_face: chrome_comp.FaceVis = .{},
/// The hand has rested `drag_hold.quiet_ms` mid-drag (T2459): the terminals
/// took the size the layout has them at, until the next move holds them again.
drag_hold_quiet: bool = false,
/// An edge drag has sized the window in the held arm (T2623,
/// `resize_content.zig`): the terminals hold their grid like a divider
/// drag's, on the same rest clock, until the size loop ends.
edge_sizing: bool = false,
/// The pane sidebar's edge is being dragged and has moved its width (T4298;
/// Mac `PaneSidebarHost`: "each terminal resized once, after the motion"):
/// the terminals hold their grid like a divider drag's, on the same rest
/// clock, until the drag lets go (`paneSidebarDragEnded`).
sidebar_edge_dragging: bool = false,
/// The reach of the sidebar edge's gutter bar as last refreshed (T2406): a
/// glide moves the gutter, so the next refresh repaints where it was too.
sidebar_edge_shown: ?w32.RECT = null,
/// Where the last layout put each card of the active tab, the tab and the
/// grid rect it laid out in: what the next layout compares against to tell a
/// run change (a slide) from a resize or a tab switch (none).
stack_placed: [pane_stack_slide.max_cards]pane_stack_slide.Placed = undefined,
stack_placed_len: usize = 0,
stack_placed_tab: usize = 0,
stack_placed_grid: w32.RECT = .{ .left = 0, .top = 0, .right = 0, .bottom = 0 },
/// When the pane sidebar's column last changed width under a collapse,
/// expand, hide or show (T2291; Mac `PaneStackState.noteColumnShift`): the
/// next layout whose grid rect moved glides its cards over from where they
/// were rather than snapping. Taken by that layout; stale after
/// `column_shift_ms`.
column_shift_at: ?u64 = null,
/// A tab drop just changed which panes are on show (T4320; Mac
/// `PaneStackState.noteGlide(carrying:)`): the next layout glides though no
/// fold changed - the neighbours of a place the pane left grow into its room
/// - and each carried pane starts where its place was drawn. Taken by the
/// next layout; stale after `column_shift_ms`.
glide_request: ?GlideRequest = null,

/// True after the last tab has been closed and WM_CLOSE has been posted.
/// Input handlers must bail when this is set — between PostMessage(WM_CLOSE)
/// and the dispatch, queued mouse/keyboard messages can otherwise reach
/// handlers that allocate into a window about to be freed (e.g. the
/// new-tab "+" button calling addTab()).
closing: bool = false,

/// True while the user's close of this window is waiting out its undo
/// (T1874): the HWND is hidden, the window is out of `App.windows`, and every
/// tab and session in it is intact. `closing` is up alongside it. Only
/// `CloseUndo` raises or lowers it.
parked_for_undo: bool = false,

/// Non-zero once a pane move emptied this window (T4322): the token the undo
/// records naming it carry after it closes, so the window an undo opens in
/// its place inherits them. Only `CloseUndo.goneToken` sets it.
move_undo_gone: u64 = 0,

/// Single-window mode (T3200): this workspace was closed and waits out its
/// undo with NO window - its panes are hidden under the park host, it has
/// left the workspaces and `App.windows`. Up only alongside `parked_for_undo`
/// (and kept through the expiry's `closeNow`, which has no HWND to send
/// WM_DESTROY to and so runs `onDestroy` itself). Only `CloseUndo` sets it.
closed_workspace: bool = false,

/// Set by `WM_APP_SHIFT_CLOSE` for exactly the SC_CLOSE it sends, and consumed
/// by the WM_CLOSE that SC_CLOSE produces (T1806): that close takes Disconnect
/// instead of asking. Never left set — WM_CLOSE clears it before anything else.
skip_disconnect_prompt: bool = false,

/// Optional resize limits in window-rect pixels (incl. non-client).
/// 0 means "no limit" — the OS default applies. Set by .size_limit
/// and consulted from WM_GETMINMAXINFO.
min_track_w: i32 = 0,
min_track_h: i32 = 0,
max_track_w: i32 = 0,
max_track_h: i32 = 0,

/// Default client-area size in pixels for `reset_window_size` (T66):
/// the core's `initial_size` action (window-width/height × cell size).
/// Null when the config doesn't set both dimensions — reset then falls
/// back to 800×600. Updated on every action (font-size changes recompute
/// it, Mac parity) but applied live only once, at window setup.
default_client_size: ?ClientSize = null,

/// True once the window-setup `initial_size` has been applied live.
/// Later re-sends (font-zoom recompute, a new tab's surface init) only
/// update `default_client_size` — Mac and GTK both treat the action as
/// store-only, so a re-send must not resize a window in use (T66).
initial_size_applied: bool = false,

/// Transient "columns × rows" overlay shown while resizing
/// (resize-overlay config). Owned popup: destroyed with the window.
resize_overlay_hwnd: ?w32.HWND = null,

/// True once the initial WM_SIZE has been seen; resize-overlay =
/// after-first suppresses the overlay for that first layout pass.
resize_seen_first: bool = false,

/// Show the window maximized on its first ShowWindow (T85): set when the
/// remembered placement was maximized or the `maximize` config is on.
start_maximized: bool = false,

/// Set while session restore places this window at a frame already sized for
/// the monitor it lands on (T1971). A WM_DPICHANGED raised by that move keeps
/// the new scale but NOT Windows' suggested rect, which would rescale the
/// exact size a second time.
placing_exact_frame: bool = false,

/// Tracks the maximized state across WM_SIZE so only real
/// maximize/restore TRANSITIONS persist the placement memory (T85) —
/// SIZE_RESTORED fires for every programmatic resize too.
was_maximized: bool = false,

/// Open this window in the BACKGROUND (T1797, main 3081022ec): its first show
/// does not activate it, places it directly behind Ghoztty's frontmost window
/// rather than over the app the user is in, and moves no keyboard focus. Set
/// from `InitOptions.background` (a `ghoztty +new-window` without `--focus`)
/// and spent by that first show; a user-opened window never sets it.
background_first_show: bool = false,

/// A GHOST window (T2488, debug builds only, `GHOZTTY_DEBUG_GHOST=1`): on the
/// input desktop so DWM composes it and Windows.Graphics.Capture can film it,
/// and invisible to the person at the desk - layered at alpha 1/255,
/// click-through, a tool window that never activates, at the bottom of the
/// z-order. The on-screen picture of the composition present path can then be
/// checked while the user is working (the shape T2463 measured for the spike).
ghost: bool = false,
/// `GHOZTTY_DEBUG_GHOST=bottom`: the same ghost WITHOUT the layered alpha -
/// opaque, at the bottom of the z-order. T2488 measured that a DirectComposition
/// visual on a pane under a layered (alpha) top-level is not in the composed
/// picture, so the composition path is filmed this way instead.
ghost_opaque: bool = false,

/// The chrome's composition host (T2508; on by default since T3954,
/// `GHOZTTY_COMP_CHROME=0` opts out): a
/// DirectComposition target under the panes with a Direct2D context, which
/// carries the desk (T2509), the caption band above it (T2543) and what the
/// painters over the desk drew (T2544). Null when the knob is off or the
/// host could not be built, and the chrome is GDI either way.
chrome_host: ?chrome_comp.Host = null,
/// The one GL child every terminal pane of this window presents through
/// (T2610, `GHOZTTY_WINDOW_PRESENTER`). Made by the first terminal pane that
/// asks (`ensurePresenter`), re-placed after every layout pass
/// (`syncPresenter`), and null when the knob is off or it could not be built.
presenter: ?*WindowPresenter = null,
/// The knob was read for this window: `ensurePresenter` decides once.
presenter_decided: bool = false,
/// This window was created with no redirection surface (T2548,
/// `GHOZTTY_COMP_NOREDIR`): its client is exactly the chrome host's visual
/// tree and the panes' own composition, so a resize paints the chrome inside
/// the size message rather than at a later `WM_PAINT`.
noredir: bool = false,
/// The `BeginPaint` in progress on a no-redirection window (T4426).
noredir_paint: paint_clip.Paint = .{},
/// Set around a `WM_PRINTCLIENT` paint: the desk blits into the caller's DC
/// and leaves the chrome host's visual alone (T2509).
desk_printing: bool = false,
/// The caption band's persistent mirror (T2543): with a chrome host the
/// caption and tab bar paint here, and the band goes from here to the
/// host's caption visual (desk up) or to the window (desk on GDI).
caption_mirror: chrome_comp.Mirror = .{},
/// The caption's and the tab strip's own double buffers (T2987): kept across
/// paints and rebuilt only when the band's size changes. Each painter used to
/// create and destroy a full-width DC + DIB on every paint, which under a
/// spinner title is ten pairs a second for pixels nobody changed.
caption_buf: chrome_comp.Mirror = .{},
strip_buf: chrome_comp.Mirror = .{},
/// What the painters over the desk drew while the desk is on the compositor
/// (T2544): the rearrange headers, a hero tab's carousel and slide. They
/// paint `overlay_scratch` (the desk's size, prefilled with what is on
/// screen) and the difference goes up as the desk's child visual.
desk_overlay: chrome_comp.Overlay = .{},
overlay_scratch: chrome_comp.Mirror = .{},
/// The overlay oracle's second canvas (T4384, `GHOZTTY_TEST_OVERLAY_CHECK`):
/// the same painters over the bare desk, to compare against.
overlay_check_scratch: chrome_comp.Mirror = .{},
/// The desk's origin in the client area, and the parts of it the desk's own
/// blit is clipped away from (a hero tab's carousel, a running slide), in
/// desk pixels - kept by an erase, as the GDI blit leaves them.
overlay_origin: [2]i32 = .{ 0, 0 },
overlay_keep: [2]chrome_comp.Rect = undefined,
overlay_keep_n: usize = 0,
/// The rearrange header bands the last desk paint laid under (T2835), client
/// pixels. A desk paint that sends only what changed sends these too, and
/// where they were: a glass header lays no fill of its own, so ink left in
/// a band the desk did not re-send stayed - a title drawn over itself, an
/// old pop-out button's edge in a header that widened.
header_bands_last: [MAX_DRAG_NODES]w32.RECT = undefined,
header_bands_last_n: usize = 0,
/// This paint's desk is on the compositor and something paints over it.
over_desk: bool = false,
/// The rect of a translucent window's own pixels last cleared whole under its
/// desk visual (T2541); null when they were not, or the desk left the visual.
desk_cleared: ?w32.RECT = null,
/// The desk area an opaque window's GDI surface was last backstopped up to
/// under its desk visual (T2831); null when the desk left the visual.
desk_backstop: ?resize_paint.DeskRect = null,
/// The flat style's bottom layer on the compositor (T2545): the gutters,
/// divider lines, gutter bar and strips the flat style paints between the
/// panes, drawn into this mirror and sent to the desk visual by what changed.
/// `flat_live` says the desk visual is carrying it rather than `PaneDesk`.
flat_desk: chrome_comp.FlatDesk = .{},
flat_live: bool = false,

/// The NEXT split inserted into this window leaves keyboard focus where it is
/// (T1797): the pane that had it - normally the one the `+split` was run from -
/// keeps it, and the tab's active pane does not move to the new one. A baton
/// like `pending_surface_overrides`: set by the IPC handler around one
/// `newSplitAt`/`newViewerSplitAt` and cleared right after. Keybind and menu
/// splits never set it, so they focus the new pane as they always have.
split_background: bool = false,

/// The NEXT split inserted into this window joins its anchor pane's PLACE as
/// a pane tab instead of splitting it (T4305, `+split --tab`, Mac
/// 1a796976b1): on show with the caret unless `split_background` says the
/// caret stays, in which case it goes in behind the tab on show. The same
/// kind of baton as `split_background`, set and cleared around one call.
split_as_tab: bool = false,

/// When this window was last brought to the front (ms since the epoch; 0 =
/// never). Recorded into the session layout so a launch restores the
/// last-focused window first and the rest behind it (T1163, D102). A restored
/// window starts from its saved stamp (`restore_pacing.carriedStamp`).
last_activated_ms: i64 = 0,

/// IPC surface-config overrides consumed by the NEXT Surface.init in this
/// window (see Surface.Overrides). Set immediately before addTab/newSplit
/// by the IPC server; creation is synchronous so borrowed strings are fine.
pending_surface_overrides: ?*const Surface.Overrides = null,

/// The pane the NEXT Surface.init in this window is being split from (T3772),
/// set by `newSplitAt` around that synchronous init. A WSL split reads its
/// parent's Linux folder from here; without it the only answer is the app's
/// focused pane, which for a `+split --pane=<id>` aimed at another window is
/// the wrong pane (the T760 shape). Null: a tab or window, which open from the
/// focused pane.
split_parent: ?*Surface = null,

/// The dialed remote-agent transport this window rides on
/// (`+new-remote-window`), or null for a local window. OWNED: torn down in
/// deinit strictly AFTER every surface (each `termio.Remote` borrows
/// the transport's `conn`; core surface deinit joins the IO thread first).
/// Attached by the IPC handler right after createWindow succeeds.
remote_dialed: ?RemoteDialed = null,

/// The remote reconnect ladder's live state for this window (T366): what the
/// link observer, the redial worker and the ATTACH-then-DETACH swap keep between
/// them. Inert for a local window — nothing drives it unless `remote_dialed` is
/// set. Its retired-transport list is emptied by `RemoteReconnect
/// .releaseTransports` on both teardown paths, after every surface is gone.
reconnect: RemoteReconnect.State = .{},

/// The machine identity `remote_dialed` was dialed to (T68): lets New Window
/// on this window open a fresh connection to the same agent. Owned strings
/// (set via `setRemoteMachine`, freed in `deinit`). Null for local windows.
remote_machine: ?RemoteMachine = null,

/// This relay window's entry in `App.relay_manifest` (T3352), the record that
/// brings it back at the next launch. Null for local and direct-TCP windows. A
/// deliberate close (`closeNow`) removes the entry; a quit (`deinit`) keeps it.
relay_manifest_id: ?relay_manifest.Id = null,

/// The shared LOCAL session-persistence agent connection this window's
/// surfaces ride (T89d), or null when persistence is off / unavailable / this
/// is a cross-machine remote window. BORROWED — owned by `App.local_agent`
/// (app lifetime), NOT torn down in `deinit`. Set at createWindow time so the
/// initial surface AND all tabs/splits inherit it (via `buildRemoteInherit`),
/// exactly like `remote_dialed` for a cross-machine window. Mutually exclusive
/// with `remote_dialed`.
local_agent_conn: ?*remote_connection.Connection = null,

/// The banner this window's first terminal pane is still owed because the
/// window opened WITHOUT session persistence - the agent failed to start
/// (T1693). A static literal from `persistence_notice`, set by
/// `App.createEmptyWindow` and consumed by the first `addTab`, so it lands on
/// the pane the user sees rather than on a split added later. Null for every
/// window that got the agent, or never asked for it.
pending_persistence_notice: ?[]const u8 = null,

/// The window-level title pin (`+new-window --title`, `+rename`, the
/// "Change Window Title" prompt) — mirrors the Mac windowTitleOverride.
/// When set, the titlebar shows this over every tab/pane title until
/// cleared (empty title / `+rename --title=""`); precedence is window
/// pin → active tab title → active pane title (T92). Owned. Tab labels
/// still track their own (possibly pinned) tab titles.
title_override: ?[:0]u8 = null,

/// The window's last-seen activity aggregate, as far as the attention rule
/// cares: whether it was `needs_input` (T2907). `updateWindowTitle` - where
/// every activity change, from the CLI or OSC 7777, and every pane close
/// lands - moves it, and flashes the taskbar button on a transition into
/// `needs_input` while the window is in the background (Mac's Dock bounce).
activity_attention: activity_attention_rule.Tracker = .{},

/// `title_override` was typed by the user - Change Window Title, the pane
/// sidebar - not set by a script (`+rename`, `+new-window --title`). A user's
/// title outranks every script's: `+rename` leaves it until the user clears
/// it (T2404, Mac `windowTitleIsUsers`). Set only by `setTitleOverrideBy`,
/// with the pin, so it persists with it.
title_set_by_user: bool = false,

/// This window's canonical IPC name: `+new-window --target` when given,
/// else auto-generated `window-N` (Mac windowName semantics). Owned; also
/// the key it is registered under in App.ipc_targets. Null only for quick
/// terminals (not IPC-addressable) or if registration failed.
ipc_name: ?[]u8 = null,

/// The adopted name this window asked for and could not have, because another
/// target already held it (T1772) - a late-restored window whose name the
/// launch's stand-in window minted first. `reclaimWantedIpcName` takes it once
/// the holder lets go. Owned; null when the window got the name it asked for.
ipc_name_wanted: ?[]u8 = null,

/// This window's stable layout identity (T338) — the key its agent-side
/// layout blob is pushed under, and what `session_layout.Window.uuid`
/// records. Generated once here and re-adopted by every restore, because
/// nothing else about a window survives an app run: `ipc_name` is
/// auto-allocated `window-N` from a counter that restarts at 1, and a
/// `win-{index}` id is a position in this run's window list. Keyed on either
/// of those, the relaunched app's blank startup window claims the dead run's
/// blob and the topology "Restore All" exists to read is gone before anyone
/// can press it. Fixed-size (no allocation, no failure path) — a window
/// always has one, valid from the top of `init`.
layout_uuid: pane_id.Buf = [_]u8{'0'} ** pane_id.len,

/// Hero mode (fork feature, T19; TRUE port T58/T59a): per-tab presentation
/// state. The split tree is untouched — the selected leaf fills the hero
/// region on the left; every other leaf is HIDDEN (renderer kept awake)
/// and represented by a snapshot thumbnail in the owner-painted carousel
/// column on the right.
tab_hero_active: [MAX_TABS]bool = [_]bool{false} ** MAX_TABS,
tab_hero_index: [MAX_TABS]u16 = [_]u16{0} ** MAX_TABS,
/// Carousel share of the window width, per tab (Mac default 0.25,
/// clamped 0.1–0.6; adjusted by dragging the hero divider, T59b).
tab_hero_ratio: [MAX_TABS]f32 = [_]f32{hero_math.RATIO_DEFAULT} ** MAX_TABS,
/// The hero divider has been dragged in this tab (T2590, Mac
/// `HeroModeState.isCarouselResized`): its share is the user's from then on,
/// and turning hero on again keeps it instead of re-seeding from
/// `macos-hero-carousel-ratio`. A Windows tab is the Mac window's counterpart.
tab_hero_resized: [MAX_TABS]bool = [_]bool{false} ** MAX_TABS,
/// A fixed carousel width in DIPs, per tab, in place of `tab_hero_ratio`
/// (T3131, Mac 997b26535 `HeroModeState.carouselWidth`): seeded from
/// `macos-hero-carousel-width` when hero turns on and the ratio key is unset;
/// null once the divider has been dragged (a drag leaves a share).
tab_hero_width: [MAX_TABS]?f32 = [_]?f32{hero_math.WIDTH_DEFAULT} ** MAX_TABS,
/// Carousel wheel-scroll offset in px, per tab (Mac parity: clamped to
/// half the strip overflow either way; reset on selection change). T59b.
tab_hero_scroll: [MAX_TABS]i32 = [_]i32{0} ** MAX_TABS,

/// Transient hero-mode interaction state (T59b; active tab only — reset
/// on tab switch and tree change). Hovered carousel tile, or -1.
hero_hover_tile: isize = -1,
/// The hero/carousel divider is hovered (accent color + resize cursor).
hero_divider_hover: bool = false,
/// A divider drag is in progress (mouse captured).
hero_divider_drag: bool = false,
/// Thumbnail pacing (T1423): when the user last drove this window, fed by the
/// App message loop (`heroNoteInteraction`) and by the foreign-input probe in
/// `heroSnapTick`. Captures hold while it is recent.
hero_snap_sched: hero_snap_schedule.Scheduler = .{},
/// The foreign-input probe's previous sample: the session's last-input tick
/// and the pointer position, so the next tick can tell a wheel/key/click that
/// went to a WebView2 window from plain pointer drift.
hero_snap_probe_input: u32 = 0,
hero_snap_probe_pt: w32.POINT = .{ .x = 0, .y = 0 },
/// Heartbeats that declined to capture because the window was busy, since the
/// pause began; and captures asked for over the window's life. Both are what
/// the debug-log oracle in `test\win32\hero-mode.ps1` scores (T1423).
hero_snap_declined: u32 = 0,
hero_snap_paused: bool = false,
hero_snap_requests: u64 = 0,
/// The heartbeat is holding because nobody can see the window (T2982); its
/// held/unheld debug lines carry `hero_snap_requests`, which is what
/// `test\win32\hidden-new-pane.ps1` section D scores.
hero_snap_held: bool = false,
/// Wall-clock ms of the last throttled leaf resize during a divider drag.
hero_drag_resize_ms: i64 = 0,
/// How far from the band's center the drag was grabbed (T1422). The grab
/// zone is wider than the band, so a press a few DIP off the line must not
/// snap the divider under the pointer on the first move — Mac measures its
/// drag from mouse-down against the ratio captured there for the same reason.
hero_drag_grab_dx: i32 = 0,

/// Selection snapshot-slide animation (T58 decision 5): while it runs,
/// every hero-region HWND stays hidden and the region owner-paints the
/// outgoing + incoming SNAPSHOTS sliding by one strip slot; the incoming
/// surface is shown (and focused) when the slide completes.
hero_slide: ?HeroSlide = null,
/// Carousel re-center animation: a visual strip offset decaying from
/// `from_offset` to 0 (Mac: 0.3s ease, skipped on first show).
hero_recenter: ?HeroRecenter = null,
/// The running `hero_slide` is the compositor's (T2573): its pictures glide
/// on DWM's clock, and the window's paint leaves the hero rect to them.
hero_slide_declared: bool = false,
/// The slide's first tick has yet to run: `GHOZTTY_DEBUG_HERO_STALL_MS`
/// blocks the thread there (T2573).
hero_stall_due: bool = false,

pub const HeroSlide = struct {
    from_index: usize,
    to_index: usize,
    start: std.time.Instant,
};

pub const HeroRecenter = struct {
    from_offset: i32,
    start: std.time.Instant,
};

pub const InitOptions = struct {
    is_quick_terminal: bool = false,
    /// If true, start fully opaque regardless of `background-opacity`. Set
    /// when `new_window` inherits from a parent window the user had
    /// toggled to opaque via `toggle_background_opacity`.
    force_opaque: bool = false,
    /// Config overrides for the first surface (IPC `+new-window` flags).
    /// Borrowed; only read during the synchronous first addTab.
    surface_overrides: ?*const Surface.Overrides = null,
    /// Canonical IPC name for this window (`+new-window --target`).
    /// Borrowed; duped at registration. Null → auto-generated `window-N`.
    ipc_name: ?[]const u8 = null,

    /// The window's own gradient (T1832), carried in the way Mac carries
    /// `deskVariant` on the window's base config. Null is the ocean desk.
    desk_variant: ?desk_palette.Variant = null,

    /// Open in the background (T1797): see `background_first_show`. Only the
    /// IPC verbs set it, and only without `--focus`.
    background: bool = false,

    /// `+new-window --view=<url>` (T374): the window's first (and only) pane is
    /// a VIEWER opened with this, rather than a terminal. Borrowed; the pane
    /// dupes what it keeps. Mutually exclusive with `surface_overrides`, which
    /// describe a shell a viewer does not have — the IPC layer rejects `--view`
    /// with `--command`/`-e` before either is built.
    viewer_open: ?ViewerPane.Open = null,

    /// An explicit CONTENT size for the new window, in physical pixels (T163).
    /// Set only by the adopted-popup path, where the opening script asked for
    /// one — `window.open(url, name, "width=600,height=700")`. Sign-in and
    /// OAuth popups open at a deliberate small size and look broken at a full
    /// terminal-window size, which is why Mac stamps the same number onto the
    /// popup's view before wrapping it.
    ///
    /// It outranks the remembered/configured size, and the frame is added on
    /// top of it: a popup asks for the size of its PAGE, not of its titlebar.
    /// Null ⇒ the ordinary sizing rules.
    initial_size: ?ViewerPane.PopupSize = null,

    /// The stable layout identity to ADOPT instead of generating a fresh one
    /// (T338): `session_layout.Window.uuid` for the window being restored,
    /// whether from the local manifest or from an agent-held layout blob. A
    /// restored window MUST keep pushing to the key its predecessor used, or
    /// the rebuild leaves the old blob orphaned and pushes a duplicate under a
    /// new one. Borrowed for this init only (copied into the window's own
    /// buffer); ignored when malformed. Null ⇒ generate.
    layout_uuid: ?[]const u8 = null,

    /// Single-window mode (T3191): this workspace starts PARKED - no HWND of
    /// its own (`hwnd` stays null), its panes created under the app's park
    /// host, until it adopts the shared window. Decided by
    /// `App.workspaces.startsParked` before init, never by the caller.
    parked: bool = false,
};

/// The UI thread already holds `resize_paint.present_gate` for an outer
/// layout pass (T2418 experiment), so a nested pass must not take it again.
pub threadlocal var present_gate_held: bool = false;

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

fn freeWantedIpcName(self: *Window) void {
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

/// Deinitialize the Window: close all tabs, delete font, destroy HWND.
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

pub fn deinit(self: *Window) void {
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
fn releaseOwnedResources(self: *Window) void {
    self.releaseWindowBound();
    if (self.pane_stacks) |*st| st.deinit();
    self.pane_stacks = null;
}

/// The part of `releaseOwnedResources` that belongs to the HWND rather than
/// the workspace (T3191): what a workspace surrendering the shared window in
/// single-window mode gives up and the adopter builds its own of. The pane
/// stacks (which rows are folded) are the workspace's and stay.
pub fn releaseWindowBound(self: *Window) void {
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
    if (self.chrome_host) |*cc| cc.deinit();
    self.chrome_host = null;
    self.caption_mirror.deinit();
    self.caption_buf.deinit();
    self.strip_buf.deinit();
    self.desk_overlay.deinit();
    self.overlay_scratch.deinit();
    self.overlay_check_scratch.deinit();
    self.flat_desk.deinit();
    self.pane_desk.deinit();
    self.dropStripLabelFonts();
    self.strip_brush.deinit();
    self.strip_hover_brush.deinit();
    if (self.strip_label_dc) |dc| _ = w32.DeleteDC(dc);
    self.strip_label_dc = null;
    self.strip_labels.deinit(self.app.core_app.alloc);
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
}



/// Which pane header the pointer is inside, and which part of it (T1530).
pub const RearrangeHover = struct {
    view: *PaneView,
    part: rearrange_header.Hit,
    /// On a tabbed header (T4304), the tab under the pointer - for `.tab`
    /// and `.tab_close` - which may be a tab behind `view`, the one on show.
    tab: ?*PaneView = null,
};

/// A pane drag in flight (T1531).
///
/// Non-null from the press on a pane header until the button comes back up or
/// the capture is taken away. `active` is the click-vs-drag distinction: a
/// press that never travels is a click on the header and must not move
/// anything, so nothing is previewed and nothing is committed until the
/// pointer has passed the threshold.
pub const RearrangeDrag = struct {
    /// The pane being moved. Its tree handle is deliberately NOT cached — it
    /// is re-derived at commit, because a handle is an index into a node array
    /// that any other event during the drag may have rebuilt.
    view: *PaneView,

    /// The tab the pane was picked up FROM.
    ///
    /// Not the same thing as `active_tab` at release: resting on a tab button
    /// switches to it mid-drag (T1537), so by the time the button comes up the
    /// window is showing the DESTINATION and the source is only remembered
    /// here. Every commit below reads the pane out of this tab and puts it
    /// into the active one.
    source_tab: usize,

    /// The press point, in client coordinates, for the threshold.
    start_x: i32,
    start_y: i32,

    active: bool = false,

    /// The drag started on a tucked pane's strip (T2120, Mac `isBlade`): it
    /// resolves to a strip's targets (`pane_drop.resolveBlade`), not a pane's,
    /// arms no tab dwell, and a press that never travels is a click that
    /// brings the pane forward (T2109).
    blade: bool = false,

    /// The drag started on a pane HEADER's band (T4273): a press that never
    /// travels is a click on the header, which focuses the pane on the pane
    /// header (`rearrange_header.clickFocuses`).
    header: bool = false,

    /// The drag started on a tab of a tabbed header (T4314, Mac
    /// `PaneHeaderTab`'s `PaneDragSource`): it carries THAT pane, which may
    /// be a tab behind the one on show, and a press that never travels is a
    /// click on the tab - it goes on show with the caret.
    tab_press: bool = false,

    /// The drag started on one of this window's pane sidebar rows (T2303, Mac
    /// 0a547522d `isListDrag`): a LIST drag. The pointer is held to this
    /// window's sidebar (`pane_drop.listTarget`), so the row lands level with
    /// it wherever the button comes up, and the pane never leaves the window.
    /// No other window is a candidate and no tab dwell arms.
    list: bool = false,

    /// The ghost card is up and still waiting for the pane's picture
    /// (T2703): the snapshot that answers it re-draws the card once.
    ghost_waiting: bool = false,

    /// The tab button the pointer is currently resting on, and therefore the
    /// tab the dwell timer will switch to when it fires (T1537). Null when the
    /// pointer is not on a tab button at all.
    dwell_tab: ?usize = null,

    /// The window whose strip `dwell_tab` indexes (T1543). Null means this
    /// one. Re-checked against `app.windows` when the dwell fires, for the
    /// same reason `dest` is re-checked at commit.
    dwell_window: ?*Window = null,

    /// What releasing right now would do, as of the last move.
    drop: ?Drop = null,

    /// Where the preview sits for that drop, in screen coordinates.
    highlight: ?drop_highlight.Highlight = null,

    /// The window the current `drop` lands in (T1538). Null means this one.
    ///
    /// A raw pointer is safe to hold across the drag only because it is
    /// re-checked against `app.windows` at commit: a window can close under a
    /// drag (its shell exits, another session closes it), and a drop into a
    /// freed Window is the one failure this whole feature could produce that
    /// the user cannot recover from.
    dest: ?*Window = null,

    /// The other Ghoztty windows this drag may land in, FRONTMOST FIRST,
    /// snapshotted at the press.
    ///
    /// Snapshotted rather than re-derived per mouse-move because the z-order
    /// walk is the expensive half and the answer cannot change mid-drag: this
    /// window holds the mouse capture, so nothing else is being activated.
    others: [MAX_DROP_WINDOWS]*Window = undefined,
    other_count: usize = 0,

    /// This window's own depth in that z-order, so its candidate is arbitrated
    /// against the others on the same scale rather than always winning.
    self_depth: u32 = 0,
    other_depth: [MAX_DROP_WINDOWS]u32 = undefined,

    /// A resolved drop, with the pane id COPIED.
    ///
    /// `pane_drop.Target` borrows its pane id out of the candidate array, and
    /// that array is a stack temporary of the mouse-move that built it — so
    /// the borrowed form cannot outlive the move, and the drag has to hold its
    /// own. Which WINDOW these land in is `dest` beside them: the four
    /// in-window drops read identically whether the destination is this window
    /// or another one, and the commit is what branches.
    pub const Drop = union(enum) {
        split: struct { pane: pane_id.Buf, side: pane_drop.Side },
        swap: struct { pane: pane_id.Buf },
        top_level: struct { side: pane_drop.Side },
        new_tab: struct { index: usize },
        /// Released on a pane header (T4277, Mac `.tab`): a tab of the place
        /// whose pane on show is `anchor`, at `index` in its tab order.
        tab: struct { anchor: pane_id.Buf, index: usize },
        /// Released over nothing: the pane becomes a window of its own, with
        /// its frame at this screen rect (T1538).
        new_window: drop_highlight.Rect,
        /// Released on the pane sidebar: stash it there, at this index in
        /// the stash (T1844).
        stash: struct { index: usize },
        /// Released on the pane sidebar's list: that place in the list
        /// (T2303), out of the tray first if it was stashed.
        sidebar_order: struct { index: usize },
        /// Released on a collapsed all-windows rail's tile (T2449, Mac
        /// `.joinWindow`): into the grid of the window tab whose key is
        /// `tab`, at its top level on the right. `host` is the window whose
        /// sidebar shows the tile, which rings it while it is the target.
        join_window: struct { tab: u64, host: pane_drop.WindowRef },
        /// A strip released in a slot of its own row (T2120): beside the
        /// row's item made of exactly the panes `beside[0..n]`, on `side`.
        reorder: struct { beside: [MAX_BESIDE]pane_id.Buf, n: usize, side: pane_drop.Side },
        /// A strip released at a screen's edge (T2120): a window of its own
        /// covering this half of the screen.
        tile: drop_highlight.Rect,
        /// Released on a divider (T2704): into the gap between the panes
        /// `before[0..nb]` and `after[0..na]`, on `layout`'s axis. Named by
        /// its panes rather than a handle, so the commit finds the divider
        /// again in whatever tree is in front of it by then.
        insert: struct {
            before: [MAX_BESIDE]pane_id.Buf,
            nb: usize,
            after: [MAX_BESIDE]pane_id.Buf,
            na: usize,
            layout: pane_drop.RowDirection,
        },
    };

    /// The most panes one row item (a column) may hold and still be a
    /// strip's reorder slot. A bigger column is not a slot - the failure that
    /// costs nothing - rather than a buffer that grows on every mouse move.
    pub const MAX_BESIDE: usize = 16;
};

/// The record a drop's undo starts from (`endRearrangeDrag`), or null when
/// there is none to take.
pub fn moveUndoBegin(self: *Window, source_tab: usize, drop: RearrangeDrag.Drop, dest_window: ?*Window) ?MoveUndo.Pending {
    if (source_tab >= self.tab_count) return null;
    var places: [MoveUndo.max_sides]MoveUndo.Place = undefined;
    var n: usize = 0;
    places[n] = .{ .window = self, .tab = source_tab };
    n += 1;
    const dest: ?*Window = if (dest_window) |w|
        (if (w != self and self.app.hasWindow(w) and !w.closing and w.tab_count > 0) w else null)
    else
        null;
    const into = dest orelse self;
    if (into.active_tab < into.tab_count) {
        places[n] = .{ .window = into, .tab = into.active_tab };
        n += 1;
    }
    if (drop == .join_window) {
        const host = dest_window orelse self;
        if (host == self or dest != null) if (host.tabIndexByKey(drop.join_window.tab)) |t| {
            places[n] = .{ .window = host, .tab = t };
            n += 1;
        };
    }
    return MoveUndo.begin(self.app.core_app.alloc, places[0..n]) catch null;
}



pub fn updateReadonlyBadges(self: *Window) void {
    for (0..self.tab_count) |tab| {
        var it = self.tab_trees[tab].iterator();
        while (it.next()) |entry| {
            // Read-only is a terminal mode; viewers have no keyboard input
            // to drop in the first place.
            const surface = entry.view.surface() orelse continue;
            surface.updateReadonlyBadge();
        }
    }
}

/// Tell every viewer's contents card that this window's activation moved
/// (T1407). The card weights its selected row by `windowIsActive` of its root,
/// read at paint time, and a child HWND never receives `WM_ACTIVATE` - so
/// without this the row kept the old weight until something unrelated
/// repainted it. Every tab, not just the active one: a hidden card that is
/// invalidated costs nothing and paints right when it is shown.
pub fn repaintViewerCardsForActivation(self: *Window) void {
    for (0..self.tab_count) |tab| {
        var it = self.tab_trees[tab].iterator();
        while (it.next()) |entry| {
            const viewer = entry.view.viewer() orelse continue;
            if (viewer.toc) |panel| panel.onActivationChanged();
        }
    }
}

/// Re-check the z-order of every layered popup this window owns — each
/// pane's banner/dim/scrollbar plus the window's own resize overlay — and
/// heal a stray `WS_EX_TOPMOST` (T142). Cheap and idempotent: a window with
/// nothing wrong pays two `GetWindowLongW` reads per popup.
pub fn healOverlayZOrders(self: *Window) void {
    // A window on its way out has no z-order worth defending, and its panes
    // are being torn down under us.
    if (self.closing) return;
    const hwnd = self.hwnd orelse return;
    for (0..self.tab_count) |tab| {
        var it = self.tab_trees[tab].iterator();
        while (it.next()) |entry| entry.view.healOverlayZOrders();
    }
    if (self.resize_overlay_hwnd) |h| w32.healOverlayZOrder(h, hwnd);
}

/// Reposition/show/hide every pane's sticky banner strip (T35). Rides the
/// dim-overlay triggers (layoutSplits, focus changes, WM_MOVE, tab switch,
/// config reload) via updateDimOverlays. Idempotent and cheap — panes
/// without a banner pay one null check.
pub fn updatePaneBanners(self: *Window) void {
    for (0..self.tab_count) |tab| {
        var it = self.tab_trees[tab].iterator();
        while (it.next()) |entry| {
            // Banners are terminal-only (`+set-banner` rejects viewers).
            const surface = entry.view.surface() orelse continue;
            // Before the overlay check: a banner just cleared leaves a band
            // to give back (T2566).
            surface.settleGridBand();
            const overlay = surface.banner_overlay orelse continue;
            surface.refreshBannerColors();
            if (self.hold_gaining_banners) switch (overlay.placeChange()) {
                .gains => {
                    self.banners_held = true;
                    continue;
                },
                .loses => self.banners_narrowed = true,
                .same => {},
            };
            overlay.updatePosition(surface.scale);
        }
    }
}

/// Stack every dimmed pane's wash over its chrome popups (T2308, T2335).
/// Only a pane whose wash is the popup pays anything, and one already in
/// order pays a short z-order walk per shown popup.
pub fn seatDimsOverChrome(self: *Window) void {
    for (0..self.tab_count) |tab| {
        var it = self.tab_trees[tab].iterator();
        while (it.next()) |entry| {
            const surface = entry.view.surface() orelse continue;
            surface.seatDimOverChrome();
        }
    }
}

/// Place one pane child as part of a layout pass, batched when the OS gave us
/// a defer batch and direct when it did not (T1031).
///
/// Batching is the difference between "this layout pass is one frame" and
/// "this layout pass is one frame per pane". `MoveWindow` per child leaves the
/// siblings at mismatched geometry for the rest of the walk and schedules a
/// separate repaint for each one, which a slow divider drag shows as the two
/// halves tearing against each other.
///
/// The fallback is not defensive noise: `BeginDeferWindowPos` allocates, and a
/// failed `DeferWindowPos` INVALIDATES the batch handle — it must not be
/// ended, and every remaining pane still has to be placed or the layout is
/// left half-applied. So a dead batch drops to `SetWindowPos`, which is
/// exactly the pre-T1031 behavior.
/// Flags a layout pass adds to every pane placement while it runs (T2577:
/// `SWP_NOREDRAW` on a live pass with no redirection surface). UI thread only.
pub var place_extra_flags: u32 = 0;

pub fn placePane(
    hdwp: *?w32.HDWP,
    h: w32.HWND,
    x: i32,
    y: i32,
    cx: i32,
    cy: i32,
    show: bool,
) void {
    // Only a pane that stays on show takes the pass's extra flags: one being
    // shown or hidden keeps the system's redraw of what it covers or uncovers.
    const extra: u32 = if (place_extra_flags != 0 and show and w32.IsWindowVisible(h) != 0) place_extra_flags else 0;
    const flags: u32 = w32.SWP_NOZORDER | w32.SWP_NOACTIVATE | extra |
        (if (show) w32.SWP_SHOWWINDOW else w32.SWP_HIDEWINDOW);
    if (move_split) |w| if (hdwp.* != null) return w.tracedMove(h, x, y, cx, cy, flags);
    if (hdwp.*) |batch| {
        if (w32.DeferWindowPos(batch, h, null, x, y, cx, cy, flags)) |next| {
            hdwp.* = next;
            return;
        }
        hdwp.* = null;
    }
    _ = w32.SetWindowPos(h, null, x, y, cx, cy, flags);
}

/// Place one leaf's child window in its slot: inside the card's rim (T1831),
/// then below the rearrange header (T1530) and the sticky-banner strip
/// (T101) - the terminal starts below both, never under either. The zoomed
/// pane, the grid and the hidden stashed slots all come through here, so a
/// stashed pane is held at exactly the size it will come back at.
pub fn placeLeaf(self: *Window, hdwp: *?w32.HDWP, view: *PaneView, h: w32.HWND, slot: w32.RECT, show: bool) void {
    const r = self.leafRect(view, slot);
    // The banner's frame for its new width is rendered here, before the
    // batch moves anything (T2400): rendered in the overlay pass instead, it
    // held the divider paint back while a viewer's page already showed at
    // its new place.
    if (show) if (view.surface()) |s| if (s.banner_overlay) |b| b.prepareResize(s.scale, r.left, r.top, r.right - r.left);
    // A pane a glide drew in the tree away from its window (T2571) is drawn
    // over its window again - once the batch has moved it there, by
    // `syncLandedTreePanes`, so no frame shows it back at the old place.
    if (view.surface()) |s| if (s.tree_glide_at != null) {
        s.tree_glide_at = null;
        s.tree_glide_landing = true;
    };
    // T4083: under the commit-at-frame pre-layout a shown viewer host keeps
    // its place until the frame change, so its page is never a step ahead of
    // the frame it sits in. Its `WM_SIZE` (and the bounds sync in it) follows
    // the move, at `WM_WINDOWPOSCHANGED`.
    // T3973: a grip drag's held pass defers the terminal cards too.
    if (self.frame_defer_moves and show and (view.viewer() != null or self.frame_defer_cards) and w32.IsWindowVisible(h) != 0) {
        if (self.deferFrameMove(h, r)) return;
    }
    placePane(hdwp, h, r.left, r.top, @intCast(r.right - r.left), @intCast(r.bottom - r.top), show);
}

/// Record a viewer host's placement for `releaseFrameHold` (T4083). False
/// when the list is full; the caller then places it now, as before.
fn deferFrameMove(self: *Window, h: w32.HWND, r: w32.RECT) bool {
    // The pass's own flags: with no redirection surface (T2577) that is
    // `SWP_NOREDRAW`, since the desk is a composition visual that a child's
    // move uncovers as it is. Without it, the move invalidates what it
    // uncovers and `releaseFrameHold` paints that before the chrome commit.
    const flags: u32 = w32.SWP_NOZORDER | w32.SWP_NOACTIVATE | place_extra_flags | w32.SWP_SHOWWINDOW;
    const m: FrameMove = .{ .hwnd = h, .x = r.left, .y = r.top, .cx = r.right - r.left, .cy = r.bottom - r.top, .flags = flags };
    for (self.frame_moves[0..self.frame_moves_len]) |*e| if (e.hwnd == h) {
        e.* = m;
        return true;
    };
    if (self.frame_moves_len >= MAX_FRAME_WAITS) return false;
    self.frame_moves[self.frame_moves_len] = m;
    self.frame_moves_len += 1;
    return true;
}

/// Make the viewer moves `deferFrameMove` held (T4083), as one batch. True
/// when any of them redraws, so what it uncovered is left to paint.
fn applyFrameMoves(self: *Window) bool {
    const n = self.frame_moves_len;
    self.frame_moves_len = 0;
    return moveBatch(self.frame_moves[0..n]);
}

/// Make `moves` as one batch. True when any of them redraws.
fn moveBatch(moves: []const FrameMove) bool {
    const n = moves.len;
    if (n == 0) return false;
    var redraw = false;
    var batch: ?w32.HDWP = w32.BeginDeferWindowPos(@intCast(n));
    for (moves) |m| {
        if (w32.IsWindow(m.hwnd) == 0) continue;
        if (m.flags & w32.SWP_NOREDRAW == 0) redraw = true;
        placePaneFlags(&batch, m.hwnd, m.x, m.y, m.cx, m.cy, m.flags);
    }
    if (batch) |b| _ = w32.EndDeferWindowPos(b);
    return redraw;
}

fn placePaneFlags(hdwp: *?w32.HDWP, h: w32.HWND, x: i32, y: i32, cx: i32, cy: i32, flags: u32) void {
    if (hdwp.*) |batch| {
        if (w32.DeferWindowPos(batch, h, null, x, y, cx, cy, flags)) |next| {
            hdwp.* = next;
            return;
        }
        hdwp.* = null;
    }
    _ = w32.SetWindowPos(h, null, x, y, cx, cy, flags);
}

/// After a layout pass (T2571): every pane `placeLeaf` took off a glide's
/// tree placement follows its window, now that the window is there. One
/// whose window moved has already followed on `WM_WINDOWPOSCHANGED`; one
/// whose window was already in place has not, and is synced here.
pub fn syncLandedTreePanes(self: *Window) void {
    for (0..self.tab_count) |tab| {
        var it = self.tab_trees[tab].iterator();
        while (it.next()) |entry| {
            const s = entry.view.surface() orelse continue;
            if (!s.tree_glide_landing) continue;
            s.tree_glide_landing = false;
            if (s.tree_visual != null) s.syncTreeVisual();
        }
    }
}

/// Whether any pane of the active tab is drawn by a glide away from its
/// window (T2571).
fn treeGlideUnlanded(self: *Window) bool {
    if (self.tab_count == 0) return false;
    var it = self.tab_trees[self.active_tab].iterator();
    while (it.next()) |entry| {
        if (entry.view.surface()) |s| if (s.tree_glide_at != null) return true;
    }
    return false;
}

/// Where `placeLeaf` puts `view`'s child window for card `slot`.
fn leafRect(self: *Window, view: *PaneView, slot: w32.RECT) w32.RECT {
    return self.leafRectWith(view, slot, true);
}

/// `leafRect` for a rect `view`'s window is NOT being placed at: a glide's
/// card, or where a glide will land (T3987). Same geometry, with the banner
/// band the pane's own placement last committed. Measured at the card
/// instead, a folding pane's banner re-wrapped to its shrinking card on every
/// tick, the grid band jumped (156 -> 234 -> 312 px), and the pane - hidden
/// under its strip face, its window held at its old size - reflowed and then
/// waited out a whole frame timeout for a present it could never show: an
/// 18.9 ms tick and 69% of the glide's frames skipped.
pub fn cardLeafRect(self: *Window, view: *PaneView, slot: w32.RECT) w32.RECT {
    return self.leafRectWith(view, slot, false);
}

fn leafRectWith(self: *Window, view: *PaneView, slot: w32.RECT, commit: bool) w32.RECT {
    const inner = self.cardInner(slot);
    const header = self.rearrangeHeaderInset(slot);
    const top = inner.top + header;
    const avail = @max(inner.bottom - top, 1);
    // Only a placement measures (and so commits) the banner band; a query
    // against any other rect reads the band the window already has.
    const inset = if (commit)
        view.bannerLayoutInset(inner.right - inner.left, avail)
    else
        view.bannerCommittedInset();
    // On the composition path the window spans the band and its grid starts
    // below it (T2566), so the window is only moved down where it does not.
    const off = view.bannerWindowOffset(inset);
    const w = @max(inner.right - inner.left, 1);
    const ht = @max(avail - off, 1);
    return .{ .left = inner.left, .top = top + off, .right = inner.left + w, .bottom = top + off + ht };
}

/// How much of a sliding pane's window shows (T2187), in the window's own
/// coordinates: mid-slide a pane that changes size is held at its old size,
/// and its card - already at the new size - is what is seen of it. A pane
/// going into or out of its strip (T2287) is pinned to its card's far edge,
/// so its cut can start inside the window. `window` is where the pane's
/// window is, in client pixels. Null when `view` is not sliding, or its
/// window lies inside its card.
fn slideClip(self: *Window, view: *PaneView, window: pane_stack_grid.PxRect) ?pane_stack_grid.PxRect {
    const card = self.stackSlideCardRect(pane_stack_grid.viewId(view)) orelse return null;
    const r = self.cardLeafRect(view, winRect(card));
    return pane_stack_slide.clip(window, .{ .left = r.left, .top = r.top, .right = r.right, .bottom = r.bottom });
}

/// Where `view`'s pane is drawn, in `parent`'s client pixels: its child
/// window, or - mid-glide in the composition tree (T2571) - where its visual
/// is while the window stays put.
pub fn paneClientRect(parent: w32.HWND, view: *PaneView, h: w32.HWND) ?pane_stack_grid.PxRect {
    if (view.surface()) |sf| if (sf.tree_glide_at) |g| return .{ .left = g.left, .top = g.top, .right = g.right, .bottom = g.bottom };
    return childClientRect(parent, h);
}

/// Where a card region is cut for `view` (T2516): `paneClientRect`, unless
/// the pass is holding the pane's move for the frame change (T4083) - then
/// the rect it is about to be moved to. The cut runs before
/// `releaseFrameHold` makes that move, and read off the window it was a
/// step stale: after the last step of an edge drag nothing cut it again, so
/// a grown viewer kept a region that clipped its new right edge (the bar
/// stopped ~6 px short of the page, filmed 2026-12-11).
fn regionPlanRect(self: *const Window, parent: w32.HWND, view: *PaneView, h: w32.HWND) ?pane_stack_grid.PxRect {
    if (heldMoveRect(self.frame_moves[0..self.frame_moves_len], h)) |r| return r;
    return paneClientRect(parent, view, h);
}

/// The rect `moves` holds for `h`, in its parent's client pixels, or null.
/// Pure, so the lookup is testable without a window.
fn heldMoveRect(moves: []const FrameMove, h: w32.HWND) ?pane_stack_grid.PxRect {
    for (moves) |m| if (m.hwnd == h) return .{ .left = m.x, .top = m.y, .right = m.x + m.cx, .bottom = m.y + m.cy };
    return null;
}

test "T2516: a held viewer move is where its card region is cut" {
    const a: w32.HWND = @ptrFromInt(0x1000);
    const b: w32.HWND = @ptrFromInt(0x2000);
    const moves = [_]FrameMove{
        .{ .hwnd = a, .x = 10, .y = 20, .cx = 300, .cy = 400, .flags = 0 },
        .{ .hwnd = b, .x = 738, .y = 92, .cx = 630, .cy = 685, .flags = 0 },
    };
    const r = heldMoveRect(&moves, b).?;
    try std.testing.expectEqual(@as(i32, 738), r.left);
    try std.testing.expectEqual(@as(i32, 1368), r.right);
    try std.testing.expectEqual(@as(i32, 777), r.bottom);
    try std.testing.expect(heldMoveRect(moves[0..1], b) == null);
    try std.testing.expect(heldMoveRect(&.{}, a) == null);
}

/// A pane child's window rect in `parent`'s client pixels.
fn childClientRect(parent: w32.HWND, h: w32.HWND) ?pane_stack_grid.PxRect {
    var wr: w32.RECT = undefined;
    if (w32.GetWindowRect(h, &wr) == 0) return null;
    var pt: w32.POINT = .{ .x = wr.left, .y = wr.top };
    _ = w32.ScreenToClient(parent, &pt);
    return .{ .left = pt.x, .top = pt.y, .right = pt.x + (wr.right - wr.left), .bottom = pt.y + (wr.bottom - wr.top) };
}

/// A card region's identity (`PaneView.card_region_key`): what it cuts, in
/// which style. Never 0, which is "no region".
fn cardRegionKey(flat: bool, cut: pane_stack_grid.PxRect, square_top: bool) u64 {
    var hasher = std.hash.Wyhash.init(0);
    std.hash.autoHash(&hasher, .{ flat, cut.left, cut.top, cut.right, cut.bottom, square_top });
    return hasher.final() | 1;
}

/// Cut every pane's card region for the size the batch just gave it, BEFORE
/// the desk paint that follows (T1906) - which is what lets the cut skip the
/// redraw. Timed into the drag line's `cards` term.
pub fn cutCardRegions(self: *Window) void {
    var t = if (self.drag_perf_on) std.time.Timer.start() catch null else null;
    // Only the elevated style paints a desk round the panes; a flat pass
    // that drops a region it no longer wants still needs the redraw.
    const elevated = self.applied_pane_style == .elevated;
    self.applyCardRegions(elevated, if (elevated) .desk_paints_next else .redraw);
    if (t) |*tt| self.frame_cards_us +|= tt.read() / std.time.ns_per_us;
}

/// Whether `applyCardRegions` asks the system to redraw what a region change
/// exposed (T1906). `.redraw` is the self-contained shape. `.desk_paints_next`
/// is for a layout pass that paints the desk through `GetDC` straight after:
/// `WS_CLIPCHILDREN` clips that paint by the regions as they now stand, so the
/// corners a region just gave back to the parent are painted by it, and the
/// pane's own pixels come from the frame its resize is already waiting on.
/// The redraw is not free on a GL child - about 20 ms a pane in Debug, which
/// was two thirds of an elevated divider drag's mouse move.
const CardRedraw = enum { redraw, desk_paints_next };

/// Clip every visible pane child of the active tab to its card's rounded
/// shape (T1831), or give every child back its plain rectangle.
///
/// Only the corners that ARE card corners are rounded: a pane with a header
/// or a banner above it starts below the card's top edge, so its top corners
/// are square and the band above carries the curve. The window's desk paint
/// supplies the antialiased edge; see `pane_elevation.zig` for why the
/// region's staircase can never show.
///
/// `SetWindowRgn` is a window-manager transaction, so a pane whose region is
/// already the right one is left alone - a divider drag re-runs this every
/// frame, and most panes do not change size on most frames.
pub fn applyCardRegions(self: *Window, elevated: bool, redraw: CardRedraw) void {
    if (self.tab_count == 0) return;
    const parent = self.hwnd orelse return;
    var slots: [MAX_DRAG_NODES]PaneSlot = undefined;
    const n = if (elevated) self.deskSlots(&slots) else 0;
    const d = 2 * pane_elevation.childRadiusPx(self.scale);
    // Glass panes put their banner strips on the desk too (T1884).
    const banner_glass = if (elevated) self.bannerGlass() else null;
    // A tree pane's region waits for the drag to end (T2593); the key stays
    // stale, so `WM_EXITSIZEMOVE`'s cut finds it changed.
    const defer_tree = !resize_paint.liveTreeRegions() and
        resize_paint.deferRegionCut(self.noredir, self.in_size_loop, self.in_live_layout, true);
    for (0..self.tab_count) |tab| {
        var it = self.tab_trees[tab].iterator();
        while (it.next()) |entry| {
            const h = entry.view.hwnd() orelse continue;
            const plan = self.cardRegionPlan(parent, slots[0..n], tab, entry.view, h, elevated, d);
            const key = plan.key;
            const cut = plan.cut;
            if (entry.view.surface()) |s| {
                s.setBannerCardCorner(plan.banner_corner);
                s.setBannerGlass(banner_glass);
                s.setBannerNested(elevated);
                // A region does not clip a tree pane's visual, so the visual
                // takes the same shape now (T2570), drag or no drag.
                s.setTreeShape(plan.treeShape(d));
                if (defer_tree and s.tree_visual != null) {
                    if (resizeTraceOn() and entry.view.card_region_key != key)
                        resize_trace.line("resize trace region-deferred hwnd={x}", .{@intFromPtr(h)});
                    continue;
                }
            } else if (entry.view.viewer()) |vp| {
                // A composition-hosted page is a visual too (T4086): the
                // region clips the host, never the page's container.
                vp.setCompShape(plan.treeShape(d));
            }
            if (entry.view.surface()) |s| if (s.tree_glide_at) |g| {
                self.cutGlideTreeRegion(parent, entry.view, h, plan, g, d);
                continue;
            };
            if (entry.view.card_region_key == key) continue;
            // A viewer whose move waits for the frame change (T4083) keeps
            // its region until then too (T2516): a region takes effect at
            // once, so cut now it clipped the still-unmoved host to its new
            // size a frame early - the shrink drags' bar a step short.
            if (heldMoveRect(self.frame_moves[0..self.frame_moves_len], h) != null) {
                self.frame_region_owed = true;
                continue;
            }
            const hold = self.dragRegionHold(entry.view, cut == null and key != 0);
            if (hold == .own_visual and self.holdOnOwnVisual(entry.view, h, plan, d)) continue;
            if (hold == .tree) {
                // The visual already has this shape (setTreeShape above); the
                // window keeps its old region and the stale key makes the
                // end-of-drag pass cut it (T2932). The bookkeeping the banner
                // strip reads follows every frame, as a glide's does.
                entry.view.card_region_cut = null;
                entry.view.card_region_shown = plan.shown;
                if (!self.drag_region_held) log.debug("pane drag region held", .{});
                self.drag_region_held = true;
                continue;
            }
            entry.view.card_region_key = key;
            const prev_cut = entry.view.card_region_cut;
            entry.view.card_region_cut = cut;
            entry.view.card_region_shown = if (key == 0) null else cut orelse plan.shown;
            if (key == 0) {
                _ = setPaneRgnTraced(h, null, redraw == .redraw, .clear);
                continue;
            }
            if (cut) |c| {
                const rect_rgn = w32.CreateRectRgn(c.left, c.top, c.right, c.bottom) orelse continue;
                // A fold re-cuts the pane going into its strip on every frame
                // of the glide (T2415). Redrawn, each cut was a GL repaint of
                // a pane whose content had not changed - the T1906 cost, per
                // frame - and the layout pass's own paint already covers what
                // the cut gave back. Only a cut that grows has pixels to draw.
                // Nor does a hidden one, whose face carries it (T2485 D14: the
                // pass after a fold's face takes over puts the pane back where
                // its glide has it, out from under the pull that held it
                // inside its card); showing it again paints it whole.
                const visible = w32.GetWindowLongW(h, w32.GWL_STYLE) & w32.WS_VISIBLE_STYLE != 0;
                const repaint = redraw == .redraw and visible and pane_stack_slide.cutNeedsRedraw(prev_cut, c);
                // The acceptance oracle (stack-fold-slide.ps1 F14).
                log.debug("stack cut redraw={d} width={d}", .{ @intFromBool(repaint), c.width() });
                if (setPaneRgnTraced(h, rect_rgn, repaint, .rect) == 0) _ = w32.DeleteObject(rect_rgn);
                continue;
            }
            const rgn = createCardRegion(plan, d) orelse continue;
            // The system owns the region from here; it is never deleted.
            if (setPaneRgnTraced(h, rgn, redraw == .redraw, .card) == 0) _ = w32.DeleteObject(rgn);
        }
    }
}

/// What a traced region cut was (T2874), for the `stack trace rgn` line.
const RgnCutKind = enum { clear, rect, card, glide };

/// `SetWindowRgn` on a pane child, stamped into the stack trace (T2874): the
/// pane, the shape, and the QPC span of the call, so a tick whose `cards_us`
/// stalls names the pane and lines up against that pane's renderer presents
/// (`stack trace present ... began=`) on the same clock. Returns what
/// `SetWindowRgn` returned; on 0 the caller still owns `rgn`.
fn setPaneRgnTraced(h: w32.HWND, rgn: ?*anyopaque, redraw: bool, kind: RgnCutKind) i32 {
    if (!stackTraceOn()) return w32.SetWindowRgn(h, rgn, @intFromBool(redraw));
    var t0: i64 = 0;
    var t1: i64 = 0;
    var c0: u64 = 0;
    var c1: u64 = 0;
    rgn_probe = .{ .active = true };
    _ = w32.QueryThreadCycleTime(w32.GetCurrentThread(), &c0);
    _ = w32.QueryPerformanceCounter(&t0);
    const r = w32.SetWindowRgn(h, rgn, @intFromBool(redraw));
    _ = w32.QueryPerformanceCounter(&t1);
    _ = w32.QueryThreadCycleTime(w32.GetCurrentThread(), &c1);
    rgn_probe.active = false;
    // `cycles` is what the UI thread itself ran (user + kernel): a stall with
    // few cycles was spent blocked or descheduled, not computing.
    stackTrace("stack trace rgn hwnd={x} kind={s} redraw={d} qpc={d} end={d} proc_qpc={d} msgs={d} max_msg={x} max_qpc={d} cycles={d}", .{
        @intFromPtr(h),       @tagName(kind),     @intFromBool(redraw), t0,                  t1,
        rgn_probe.proc_ticks, rgn_probe.messages, rgn_probe.max_msg,    rgn_probe.max_ticks, c1 -% c0,
    });
    return r;
}

/// What the pane's window procedure did inside one traced `SetWindowRgn`
/// (T2874): set by `setPaneRgnTraced`, fed by `App.surfaceWndProc`. Tells a
/// stall spent in our own message handling from one spent in the system.
/// UI thread only.
pub var rgn_probe: struct {
    active: bool = false,
    proc_ticks: i64 = 0,
    messages: u32 = 0,
    max_msg: u32 = 0,
    max_ticks: i64 = 0,

    pub fn note(self: *@This(), msg: u32, ticks: i64) void {
        self.proc_ticks += ticks;
        self.messages += 1;
        if (ticks > self.max_ticks) {
            self.max_ticks = ticks;
            self.max_msg = msg;
        }
    }
} = .{};

test "T2874: the region-cut probe sums the pane's messages and keeps the slowest" {
    const saved = rgn_probe;
    defer rgn_probe = saved;
    rgn_probe = .{ .active = true };
    rgn_probe.note(0x46, 5);
    rgn_probe.note(0x83, 40);
    rgn_probe.note(0x47, 7);
    try std.testing.expectEqual(@as(i64, 52), rgn_probe.proc_ticks);
    try std.testing.expectEqual(@as(u32, 3), rgn_probe.messages);
    try std.testing.expectEqual(@as(u32, 0x83), rgn_probe.max_msg);
    try std.testing.expectEqual(@as(i64, 40), rgn_probe.max_ticks);
}

/// The region `applyCardRegions` gives one pane, worked out without applying
/// it - so a strip face committed before the cut (T2485 D15 i) is cut to the
/// shape its pane is about to get rather than the one it had last pass.
const CardRegionPlan = struct {
    /// `cardRegionKey`, or 0 for no region.
    key: u64 = 0,
    /// What of the window the rounded card region covers, in its own
    /// coordinates: all of it, or (mid-slide) the part in its card.
    shown: pane_stack_grid.PxRect = .{ .left = 0, .top = 0, .right = 0, .bottom = 0 },
    square_top: bool = false,
    /// A banner with no header above it is the card's top, so its strip
    /// takes the card's top corners (T1851).
    banner_corner: i32 = 0,
    /// Mid-slide, a pane held bigger than its card is cut to the card in
    /// either style (T2187), so it never covers a pane sliding in.
    cut: ?pane_stack_grid.PxRect = null,

    /// The same shape for a pane's tree visual (T2570): `createCardRegion`'s
    /// cut or rounded rect, `d` being the corner's diameter.
    fn treeShape(plan: CardRegionPlan, d: i32) comp_tree.Shape {
        if (plan.key == 0) return .{};
        if (plan.cut) |c| return .{ .rect = .{ .left = c.left, .top = c.top, .right = c.right, .bottom = c.bottom } };
        const s = plan.shown;
        return .{
            .rect = .{ .left = s.left, .top = s.top, .right = s.right, .bottom = s.bottom },
            .radius = @as(f32, @floatFromInt(d)) / 2,
            .square_top = plan.square_top,
        };
    }
};

fn cardRegionPlan(
    self: *Window,
    parent: w32.HWND,
    slots: []const PaneSlot,
    tab: usize,
    view: *PaneView,
    h: w32.HWND,
    elevated: bool,
    d: i32,
) CardRegionPlan {
    var plan: CardRegionPlan = .{};
    // Only a pane the grid placed in a card is in `slots`; a stashed,
    // hidden-by-zoom or other-tab pane keeps (or gets back) no region.
    for (slots) |slot| {
        if (slot.view != view) continue;
        if (self.rearrangeHeaderInset(slot.rect) == 0) plan.banner_corner = d;
        const at = self.regionPlanRect(parent, view, h) orelse break;
        plan.shown = .{ .left = 0, .top = 0, .right = at.width(), .bottom = at.height() };
        if (tab == self.active_tab) if (self.slideClip(view, at)) |c| {
            plan.shown = c;
        };
        // A header or banner above the pane: the band carries the card's top
        // curve, the pane's own top corners stay square.
        plan.square_top = at.top + plan.shown.top > self.cardInner(slot.rect).top;
        plan.key = cardRegionKey(false, plan.shown, plan.square_top);
        break;
    }
    if (!elevated and tab == self.active_tab) {
        if (self.regionPlanRect(parent, view, h)) |at| {
            plan.cut = self.slideClip(view, at);
            if (plan.cut) |c| plan.key = cardRegionKey(true, c, false);
        }
    }
    return plan;
}

/// A new region for `plan` (null for none): the plain cut, else the card's
/// rounded rect. The caller owns it until `SetWindowRgn` takes it.
fn createCardRegion(plan: CardRegionPlan, d: i32) ?*anyopaque {
    if (plan.key == 0) return null;
    if (plan.cut) |c| return w32.CreateRectRgn(c.left, c.top, c.right, c.bottom);
    const shown = plan.shown;
    // Square top: the rounded rect starts a whole corner ABOVE what shows, so
    // its top corners fall outside it.
    const top: i32 = if (plan.square_top) shown.top - d else shown.top;
    return w32.CreateRoundRectRgn(shown.left, top, shown.right + 1, shown.bottom + 1, d, d);
}

/// The region of a pane whose visual the glide moves while its window stays
/// put (T2571): the card shape where the VISUAL is, moved into the window's
/// own coordinates. The window paints nothing itself; what its region decides
/// is what the desk paint under it is clipped out of, so the desk fills
/// exactly what the visual has left and nothing the visual still covers.
///
/// That is the only thing the cut is for, so it is made only while the desk
/// is painted through the window's DC (T2826). With the desk on the chrome
/// host's visual nothing is clipped by it, and the key - which moves with the
/// visual's offset - made it a `SetWindowRgn` per gliding pane per frame on
/// the window thread. The bookkeeping above it still follows every frame;
/// the window keeps the region it had, and is cut once when `placeLeaf` lands
/// it (`glide_region_pending` never matches a real key).
fn cutGlideTreeRegion(
    self: *Window,
    parent: w32.HWND,
    view: *PaneView,
    h: w32.HWND,
    plan: CardRegionPlan,
    at: w32.RECT,
    d: i32,
) void {
    // The plan is in the visual's coordinates, as the visual's own clip is.
    view.card_region_cut = plan.cut;
    view.card_region_shown = if (plan.key == 0) null else plan.cut orelse plan.shown;
    if (self.glideRegionIdle(view)) {
        if (view.card_region_key != glide_region_pending) {
            view.card_region_key = glide_region_pending;
            // The acceptance oracle counts these (T2826): one per pane per glide.
            log.debug("pane glide region held hwnd={x}", .{@intFromPtr(h)});
        }
        return;
    }
    const real = childClientRect(parent, h) orelse return;
    const dx = at.left - real.left;
    const dy = at.top - real.top;
    var hasher = std.hash.Wyhash.init(2);
    std.hash.autoHash(&hasher, .{ plan.key, dx, dy, at.right - at.left, at.bottom - at.top });
    const key = hasher.final() | 1;
    if (view.card_region_key == key) return;
    view.card_region_key = key;
    const rgn = (if (plan.key != 0)
        createCardRegion(plan, d)
    else
        w32.CreateRectRgn(0, 0, at.right - at.left, at.bottom - at.top)) orelse return;
    _ = w32.OffsetRgn(rgn, dx, dy);
    // The acceptance oracle counts these (T2826).
    log.debug("pane glide region cut hwnd={x}", .{@intFromPtr(h)});
    if (setPaneRgnTraced(h, rgn, false, .glide) == 0) _ = w32.DeleteObject(rgn);
}

/// `PaneView.card_region_key` for a gliding pane whose window kept its region
/// (T2826). Even, so no `cardRegionKey` (always odd) ever equals it, and the
/// landing's pass always cuts.
const glide_region_pending: u64 = 2;

/// Whether a gliding pane's window region clips nothing anyone paints
/// (T2826): its visual draws the pane, and the desk goes to the chrome host's
/// visual rather than through the window's DC. `GHOZTTY_GLIDE_REGION_CUT=1`
/// cuts it every frame as before, the A/B for the drag line's `cards` term.
fn glideRegionIdle(self: *Window, view: *PaneView) bool {
    if (glideRegionCutForced()) return false;
    const s = view.surface() orelse return false;
    if (s.tree_visual == null) return false;
    if (self.desk_printing) return false;
    const host = if (self.chrome_host) |*hh| hh else return false;
    return host.deskLive();
}

/// Whether a divider drag leaves `view`'s window region alone this pass
/// (T2932; `resize_paint.holdDragRegion`). `GHOZTTY_DRAG_REGION_CUT=1` cuts
/// it every frame as before, the A/B for the drag line's `cards` term.
fn dragRegionHold(self: *Window, view: *PaneView, card_shape: bool) resize_paint.DragRegionHold {
    if (dragRegionCutForced()) return .cut;
    const s = view.surface();
    const p: resize_paint.DragRegionPane = .{
        // The glide the drag leaves settling stays held too (T2874).
        .dragging = resize_paint.dragRegionGesture(self.dragging_split, self.drag_region_held, self.stack_slide != null),
        .in_tree = if (s) |sf| sf.tree_visual != null else false,
        .desk_on_visual = if (self.chrome_host) |*hh| hh.deskLive() else false,
        .desk_printing = self.desk_printing,
        .card_shape = card_shape,
        // Whether the visual can take the clip is `setDragCardClip`'s answer
        // (no published swap-chain visual: the region is cut as before).
        .own_visual_clip = dragCardClipOn(),
    };
    const hold = resize_paint.dragRegionHold(p);
    // Why a drag frame still cut (T2932): the oracle for the hold.
    if (hold == .cut and p.dragging and stackTraceOn())
        stackTrace("stack trace rgn-cut-in-drag tree={d} desk_visual={d} printing={d} card={d} own_clip={d}", .{
            @intFromBool(p.in_tree),    @intFromBool(p.desk_on_visual), @intFromBool(p.desk_printing),
            @intFromBool(p.card_shape), @intFromBool(p.own_visual_clip),
        });
    return hold;
}

/// The default path's drag hold (T2933): the pane's own swap-chain visual
/// takes the card shape, and its window gives up its region once for the
/// rest of the drag - a held region would clip a growing pane's new edge. The
/// desk goes under the visual's corners after the desk paint
/// (`paintDragCardCorners`). False: the visual could not take the clip, and
/// the caller cuts the region as before.
fn holdOnOwnVisual(self: *Window, view: *PaneView, h: w32.HWND, plan: CardRegionPlan, d: i32) bool {
    const s = view.surface() orelse return false;
    // The clip goes on before the region comes off, so no frame shows the
    // swap chain's square corners.
    if (!s.setDragCardClip(plan.treeShape(d))) return false;
    if (view.card_region_key != glide_region_pending) {
        // A key no real cut ever has, so the end-of-drag pass cuts again.
        view.card_region_key = glide_region_pending;
        _ = setPaneRgnTraced(h, null, false, .clear);
        // The acceptance oracle counts these: one per pane per drag.
        log.debug("pane drag region onto its visual hwnd={x}", .{@intFromPtr(h)});
    }
    view.card_region_cut = null;
    view.card_region_shown = plan.shown;
    self.drag_region_held = true;
    self.drag_card_clips = true;
    return true;
}

/// Lay the desk under the cut-away corners of every pane whose drag clip is
/// on (T2933), through the pane's own DC: the swap-chain visual is composed
/// over the pane window's own pixels, so those are what show where the clip
/// cut it away - and with `WS_CLIPCHILDREN` no window paint reaches them.
/// `area` is where the desk's picture sits in the window.
fn paintDragCardCorners(self: *Window, area: w32.RECT) void {
    if (!self.drag_card_clips or self.tab_count == 0) return;
    const parent = self.hwnd orelse return;
    const r = pane_elevation.childRadiusPx(self.scale);
    var it = self.tab_trees[self.active_tab].iterator();
    var n: usize = 0;
    while (it.next()) |entry| {
        const s = entry.view.surface() orelse continue;
        if (!s.drag_card_clip.on) continue;
        const h = entry.view.hwnd() orelse continue;
        const shown = entry.view.card_region_shown orelse continue;
        const at = childClientRect(parent, h) orelse continue;
        var sq: [4][4]i32 = undefined;
        const k = resize_paint.cardCornerSquares(shown.width(), shown.height(), r, s.drag_card_clip.last_square_top, &sq);
        var rects: [4]busy_light.Rect = undefined;
        for (sq[0..k], 0..) |q, i| {
            // Pane pixels -> the desk's own pixels.
            const ox = at.left + shown.left - area.left;
            const oy = at.top + shown.top - area.top;
            rects[i] = .{ .left = q[0] + ox, .top = q[1] + oy, .right = q[2] + ox, .bottom = q[3] + oy };
        }
        const dc = w32.GetDC(h) orelse continue;
        defer _ = w32.ReleaseDC(h, dc);
        self.pane_desk.blitRects(dc, area.left - at.left, area.top - at.top, rects[0..k]);
        n += 1;
    }
    if (stackTraceOn()) stackTrace("stack trace drag card corners n={d}", .{n});
}

/// Take the drag's clip off every pane's own visual (T2933), once their
/// window regions are cut again.
/// Cut the card regions a divider drag held (T2932), once, at the size the
/// drag - or the glide it left settling (T2874) - left them. A tree pane's
/// visual carried the shape throughout and the desk is a visual, so those
/// regions owe no redraw. A default-path pane's region came off for the drag
/// (T2933): the corners it gives back are the window's again, so they are
/// redrawn, and only then does the visual's clip come off.
fn releaseDragRegions(self: *Window) void {
    if (!self.drag_region_held) return;
    self.drag_region_held = false;
    log.debug("pane drag region cut at end", .{});
    const own = self.drag_card_clips;
    self.applyCardRegions(self.applied_pane_style == .elevated, if (own) .redraw else .desk_paints_next);
    if (own) self.clearDragCardClips();
}

fn clearDragCardClips(self: *Window) void {
    self.drag_card_clips = false;
    for (0..self.tab_count) |tab| {
        var it = self.tab_trees[tab].iterator();
        while (it.next()) |entry| if (entry.view.surface()) |s| s.clearDragCardClip();
    }
}

/// `GHOZTTY_DRAG_CARD_CLIP=1` turns the default path's drag hold on (T2933).
/// Off by default until a mid-drag frame has been seen on the real desktop:
/// the clip is a composition commit and the corner fill a GDI blit, and
/// neither is in the window manager's transaction with the move.
var drag_card_clip_on: ?bool = null;
fn dragCardClipOn() bool {
    if (drag_card_clip_on) |v| return v;
    const v = std.process.hasNonEmptyEnvVarConstant("GHOZTTY_DRAG_CARD_CLIP");
    drag_card_clip_on = v;
    return v;
}

var drag_region_cut_forced: ?bool = null;
fn dragRegionCutForced() bool {
    if (drag_region_cut_forced) |v| return v;
    const v = std.process.hasNonEmptyEnvVarConstant("GHOZTTY_DRAG_REGION_CUT");
    drag_region_cut_forced = v;
    return v;
}

var glide_region_cut_forced: ?bool = null;
fn glideRegionCutForced() bool {
    if (glide_region_cut_forced) |v| return v;
    const v = std.process.hasNonEmptyEnvVarConstant("GHOZTTY_GLIDE_REGION_CUT");
    glide_region_cut_forced = v;
    return v;
}

/// The region the next `cutCardRegions` gives `view`'s window, for a strip
/// face committed ahead of it (T2485 D15 i). Null when the pane gets none.
pub fn plannedCardRegion(self: *Window, view: *PaneView, h: w32.HWND) ?*anyopaque {
    const parent = self.hwnd orelse return null;
    const elevated = self.applied_pane_style == .elevated;
    var slots: [MAX_DRAG_NODES]PaneSlot = undefined;
    const n = if (elevated) self.deskSlots(&slots) else 0;
    const d = 2 * pane_elevation.childRadiusPx(self.scale);
    return createCardRegion(self.cardRegionPlan(parent, slots[0..n], self.active_tab, view, h, elevated, d), d);
}

/// Hide one pane through the batch, leaving its geometry alone. Same batch as
/// the shows, so a swap (zoom, hero selection) is one frame rather than a hide
/// frame followed by a show frame with the window background in between.
pub fn hidePane(hdwp: *?w32.HDWP, h: w32.HWND) void {
    const flags: u32 = w32.SWP_NOZORDER | w32.SWP_NOACTIVATE |
        w32.SWP_NOMOVE | w32.SWP_NOSIZE | w32.SWP_HIDEWINDOW;
    if (hdwp.*) |batch| {
        if (w32.DeferWindowPos(batch, h, null, 0, 0, 0, 0, flags)) |next| {
            hdwp.* = next;
            return;
        }
        hdwp.* = null;
    }
    _ = w32.SetWindowPos(h, null, 0, 0, 0, 0, flags);
}

/// How many panes this window holds across every tab — the size hint for a
/// batch that walks all of them (T1345).
pub fn paneCountAllTabs(self: *Window) usize {
    var n: usize = 0;
    for (0..self.tab_count) |tab| n += self.leafCount(tab);
    return n;
}

/// Open a defer batch for `n` pane placements, or null when the OS says no.
pub fn beginPaneBatch(n: usize) ?w32.HDWP {
    if (n == 0) return null;
    return w32.BeginDeferWindowPos(@intCast(n));
}

/// Commit a batch opened by `beginPaneBatch`. Null is the "we already fell
/// back to direct placement" case and has nothing to commit.
pub fn endPaneBatch(hdwp: ?w32.HDWP) void {
    if (hdwp) |batch| _ = w32.EndDeferWindowPos(batch);
}

/// `endPaneBatch` for a live pass, in two phases (T2485 D18b). Inside
/// `EndDeferWindowPos` every pane gets its `WM_SIZE` in turn, and before this
/// each one did its whole resize there - grid reflow, renderer wake - so the
/// last pane's uncovered-strip fill waited behind every earlier pane's work,
/// and the compositor could show that pane's grown strip black in between.
/// Now the batch's `WM_SIZE`s only fill (`Surface.handleResize`), and the work
/// runs here for each pane once the batch has landed. Off a live pass, or with
/// the batch already fallen back to direct placement, this is `endPaneBatch`.
pub fn endPaneBatchFilled(self: *Window, hdwp: ?w32.HDWP) void {
    if (!self.in_live_layout or self.held_resizes_on or hdwp == null) return endPaneBatch(hdwp);
    self.held_resizes_on = true;
    batch_cost = .{};
    endPaneBatch(hdwp);
    stall_probe.placeLap(.end_defer);
    self.held_resizes_on = false;
    var defer_end: i64 = 0;
    if (stackTraceOn()) _ = w32.QueryPerformanceCounter(&defer_end);
    if (self.hwnd) |h| resizeTrace("defer-end", h);
    if (self.cut_in_batch and !cutOrderLegacy()) {
        self.cutCardRegions();
        self.cut_in_batch_done = true;
    }
    stall_probe.placeLap(.cut_in_batch);
    var held = self.held_resizes.take();
    if (stackTraceOn()) {
        var qpc: i64 = 0;
        _ = w32.QueryPerformanceCounter(&qpc);
        // T2732: how much of `EndDeferWindowPos` was the panes' own WM_SIZE
        // work (and of that, the uncovered-strip fill), and how much the OS.
        stackTrace("stack trace filled qpc={d} held={d} defer_end={d} sizes={d} size_qpc={d} fill_qpc={d}", .{
            qpc, held.len, defer_end, batch_cost.sizes, batch_cost.size_qpc, batch_cost.fill_qpc,
        });
    }
    for (held.entries[0..held.len]) |e| {
        // T2788: the wake each resized pane's renderer frame starts from.
        if (e.pane.hwnd) |h| traceRenderStage("held-apply", h);
        e.pane.applyResize(e.width, e.height);
    }
    stall_probe.placeLap(.apply);
    // T2946: the held terminal resizes' share of the batch, apart from the viewers'.
    if (stackTraceOn()) {
        var qpc: i64 = 0;
        _ = w32.QueryPerformanceCounter(&qpc);
        stackTrace("stack trace applied qpc={d}", .{qpc});
    }
    // T2838: the viewers last - their bounds sync is UI-thread work that the
    // woken renderers above can overlap, and nothing in the batch waits on it.
    var viewers = self.held_viewers.take();
    for (viewers.entries[0..viewers.len]) |e| e.pane.syncBoundsLive();
    stall_probe.placeLap(.viewers);
}

/// Hold a pane's resize work for `endPaneBatchFilled`, which runs it after
/// every pane of the batch has had its fill. False outside that batch, or
/// when the list is full: the caller resizes at once, as it always did.
pub fn holdResize(self: *Window, surface: *Surface, width: u32, height: u32) bool {
    if (!self.held_resizes_on) return false;
    return self.held_resizes.add(surface, width, height);
}

/// `holdResize` for a viewer pane's bounds sync (T2838): held inside a live
/// batch, run by `endPaneBatchFilled` after the terminals. False outside that
/// batch or when the list is full, and the viewer syncs at once.
pub fn holdViewerSync(self: *Window, viewer: *ViewerPane) bool {
    if (!self.held_resizes_on or viewerSyncInline()) return false;
    return self.held_viewers.add(viewer, 0, 0);
}

/// `GHOZTTY_VIEWER_SYNC_INLINE=1` syncs a viewer inside the batch as before
/// T2838 (tooltips included), the A/B for the glide probe's batch split.
var viewer_sync_inline: ?bool = null;
fn viewerSyncInline() bool {
    if (viewer_sync_inline) |v| return v;
    const v = std.process.hasNonEmptyEnvVarConstant("GHOZTTY_VIEWER_SYNC_INLINE");
    viewer_sync_inline = v;
    return v;
}

/// The active tab's grid as the stacked-panes layout lays it out (T2108,
/// `pane_stack_grid` over `pane_stack_layout`): every pane's card, which panes
/// are tucked behind a stack's run, and every divider's gutter, in client
/// pixels. Null with no tab, in hero or zoom (each owns the surface), or when
/// the layout could not allocate.
///
/// EVERY geometry walk reads this - placement, the stash's slots, the desk's
/// cards, the divider paint, hit test and drag, the rearrange headers - so a
/// header or a hit band can never sit beside a pane the layout did not put
/// there. It is the one layout function, the way `PaneLayout` is on Mac; the
/// per-split walk it replaced could not honour a pane's 300 DIP minimum or
/// stack a row, because both need to see a whole row at once.
///
/// The focused pane is noted into the stack state first, so a stack's run is
/// built around it. Pane ids are the views' addresses
/// (`pane_stack_grid.viewId`). Caller deinits.
///
/// Inside a chrome paint (`beginPaintGrid`) the grid is built once and lent:
/// a lent grid's `deinit` is a no-op, so every reader keeps its own `defer`.
pub fn stackGrid(self: *Window) ?pane_stack_grid.Grid {
    const got = self.grid_memo.get(self, buildVisibleGrid);
    var g = got.value orelse return null;
    g.lent = got.lent;
    return g;
}

fn buildVisibleGrid(self: *Window) ?pane_stack_grid.Grid {
    return self.stackGridOf(.visible);
}

/// Open a paint's grid scope (T2994): until the matching `endPaintGrid`,
/// `stackGrid` lays the grid out once and lends it. Nestable.
fn beginPaintGrid(self: *Window) void {
    self.grid_memo.begin();
}

fn endPaintGrid(self: *Window) void {
    self.grid_memo.end(self, freePaintGrid);
}

fn freePaintGrid(_: *Window, g: *pane_stack_grid.Grid) void {
    g.deinit();
}

fn stackGridOf(self: *Window, comptime panes: pane_stack_grid.Panes) ?pane_stack_grid.Grid {
    if (self.tab_count == 0) return null;
    return self.stackGridOfTab(self.active_tab, panes);
}

/// Tab `tab`'s grid as it lays out on show, for `+list`'s `minimized` field
/// (T2103): a background tab reports the strips it will show when selected.
/// Null as `stackGrid` is. Caller deinits.
pub fn stackGridForTab(self: *Window, tab: usize) ?pane_stack_grid.Grid {
    if (tab >= self.tab_count) return null;
    return self.stackGridOfTab(tab, .visible);
}

fn stackGridOfTab(self: *Window, tab: usize, comptime panes: pane_stack_grid.Panes) ?pane_stack_grid.Grid {
    return self.stackGridOfTabIn(tab, panes, self.gridRect());
}

/// The active tab's grid as it would lay out with its left edge `dx` px
/// further right - the sidebar's column `dx` px wider (T2815: the probe a
/// sidebar-edge drag's composition model is measured from). Caller deinits.
fn stackGridShifted(self: *Window, dx: i32) ?pane_stack_grid.Grid {
    if (self.tab_count == 0) return null;
    var r = self.gridRect();
    r.left += dx;
    if (r.right - r.left < 1) return null;
    return self.stackGridOfTabIn(self.active_tab, .visible, r);
}

fn stackGridOfTabIn(self: *Window, tab: usize, comptime panes: pane_stack_grid.Panes, r: w32.RECT) ?pane_stack_grid.Grid {
    var cost_t0: i64 = 0;
    if (resizeTraceOn()) _ = w32.QueryPerformanceCounter(&cost_t0);
    defer if (resizeTraceOn()) {
        var cost_t1: i64 = 0;
        _ = w32.QueryPerformanceCounter(&cost_t1);
        grid_cost.calls += 1;
        grid_cost.qpc += cost_t1 - cost_t0;
    };
    self.noteStackRows();
    if (self.tab_hero_active[tab]) return null;
    const tree = self.tab_trees[tab];
    if (tree.zoomed != null) return null;
    const gpa = self.app.core_app.alloc;
    const state = self.stackState();
    // Only the active tab's focus is noted: a background tab's was noted when
    // it was last on show, and a read must not reorder the stacks.
    if (tab == self.active_tab) {
        const focus = pane_stack_grid.viewId(self.tab_active_pane[tab]);
        if (state.recency.first() != focus) state.noteFocus(focus);
    }
    var built = pane_stack_grid.buildWith(gpa, tree, pane_stack_grid.viewId, panes) catch return null;
    defer built.deinit(gpa);
    pane_stack_grid.applyShadow(&built, tree, &self.ratio_shadow);
    return pane_stack_grid.computeBuilt(
        gpa,
        built,
        .{ .left = r.left, .top = r.top, .right = r.right, .bottom = r.bottom },
        self.scale,
        pane_stack_grid.metrics(self.stackGapDip(), self.paneMinimum()),
        state.provider(),
    ) catch null;
}

/// Carry every collapsed row over whatever changed the trees since the last
/// look (T2083): a close, a stash, a split, a drop, a move. Mac does this in
/// its tree setter; a tab's tree is replaced in a dozen places here, and every
/// one of them is followed by a layout, so the layout is where the change is
/// seen. One state serves the window, so the rows are every tab's.
pub fn noteStackRows(self: *Window) void {
    var arena = std.heap.ArenaAllocator.init(self.app.core_app.alloc);
    defer arena.deinit();
    const rows = self.stackRowsOf(arena.allocator(), null) catch return;
    self.stackState().noteRows(rows) catch |err| log.warn("stacked rows not carried over: {}", .{err});
}

/// Every stacked row's collapse as it stands, for a close's undo to put back
/// (T2126, Mac 2811a3043: the stack state is saved with the tree). Taken
/// before the tree changes, after the layout's own view is brought up to date.
/// Null when it could not be copied: the undo then carries the rows over the
/// way any tree change does.
pub fn stackSaved(self: *Window) ?pane_stack_state.Saved {
    self.noteStackRows();
    return self.stackState().saved() catch null;
}

/// An undo put tab `tab`'s panes back: its rows come back exactly as `saved`
/// had them. The tree change is noted first, as any other is, so the next
/// layout sees nothing left to carry over it; every other tab keeps what the
/// user did there while the undo waited.
pub fn restoreStackRows(self: *Window, tab: usize, saved: *const pane_stack_state.Saved) void {
    if (tab >= self.tab_count) return;
    self.noteStackRows();
    var arena = std.heap.ArenaAllocator.init(self.app.core_app.alloc);
    defer arena.deinit();
    const a = arena.allocator();
    var scope: std.ArrayListUnmanaged(pane_stack_grid.Id) = .empty;
    var it = self.tab_trees[tab].iterator();
    while (it.next()) |entry| scope.append(a, pane_stack_grid.viewId(entry.view)) catch return;
    const rows = self.stackRowsOf(a, null) catch return;
    self.stackState().restoreScoped(saved, scope.items, rows) catch |err|
        log.warn("stacked rows not restored by undo: {}", .{err});
}

/// Tab `tab`'s collapses and focus history as the session layout saves them
/// (T3126, Mac a7fe3e9f8 `persistedPaneStack`), by leaf position in screen
/// order. Null when there is nothing to keep, or no state yet. Allocated in
/// `a` (the capture's arena).
pub fn stackPersisted(self: *Window, a: Allocator, tab: usize) ?pane_stack_state.Persisted {
    if (tab >= self.tab_count) return null;
    const state = if (self.pane_stacks) |*s| s else return null;
    const leaves = self.stackLeavesOf(a, tab) catch return null;
    return state.persisted(a, leaves) catch null;
}

/// Take back a saved tab's collapses and focus history, once its tree is
/// whole and before it is shown (T3126, Mac `adoptPersistedPaneStack`).
/// Adopt the window's active tab last: its focus is then the window's.
pub fn adoptStackPersisted(self: *Window, tab: usize, saved: pane_stack_state.Persisted) void {
    if (tab >= self.tab_count) return;
    var arena = std.heap.ArenaAllocator.init(self.app.core_app.alloc);
    defer arena.deinit();
    const leaves = self.stackLeavesOf(arena.allocator(), tab) catch return;
    self.stackState().adopt(saved, leaves) catch |err| {
        log.warn("stacked rows not restored: {}", .{err});
        return;
    };
    // What is saved is what was written: a fingerprint taken now keeps the
    // first layout from re-saving an unchanged window.
    self.stack_persisted_stamp = self.stackState().collapseStamp();
}

/// Where the caret goes in a restored tab (T3126, Mac `restoredFocusTarget`):
/// the pane focused last there, unless it is stashed, and never a strip of a
/// collapsed row - focusing one would bring it back out - when it is the pane
/// on show nearest it. Sets the tab's focused pane; the tab's selection moves
/// the keyboard there.
pub fn focusRestoredPane(self: *Window, tab: usize) void {
    if (tab >= self.tab_count) return;
    const state = if (self.pane_stacks) |*s| s else return;
    var preferred: ?*PaneView = null;
    for (state.recency.items()) |id| {
        var it = self.tab_trees[tab].iterator();
        while (it.next()) |entry| {
            if (pane_stack_grid.viewId(entry.view) != id) continue;
            // A tab behind another is no more on show than a stashed pane
            // (T4306): the focus goes to a pane the user can see.
            if (!pane_tabs.isHidden(entry.view)) preferred = entry.view;
            break;
        }
        if (preferred != null) break;
    }
    if (preferred) |p| self.tab_active_pane[tab] = p;
    const on_show = self.caretPaneOnShow(tab);
    if (on_show != self.tab_active_pane[tab]) log.info("restored focus goes to the pane on show, not a blade", .{});
    self.tab_active_pane[tab] = on_show;
}

/// The collapses or run sizes changed since the session layout last saw them
/// (T3126, Mac `paneStackDidChange`): re-save the window, so a relaunch - a
/// crash's too - puts every blade back. Called after every layout pass; the
/// fingerprint keeps it to the passes that changed something.
pub fn noteStackPersistChange(self: *Window) void {
    const state = if (self.pane_stacks) |*s| s else return;
    const stamp = state.collapseStamp();
    if (stamp == self.stack_persisted_stamp) return;
    self.stack_persisted_stamp = stamp;
    self.app.markLayoutDirty();
}

/// Tab `tab`'s panes in screen order, the stash included: the positions
/// `pane_stack_state.Persisted` names panes by (Mac's `leaves()`).
fn stackLeavesOf(self: *Window, a: Allocator, tab: usize) Allocator.Error![]const pane_stack_grid.Id {
    var out: std.ArrayListUnmanaged(pane_stack_grid.Id) = .empty;
    var it = self.tab_trees[tab].leafIterator();
    while (it.next()) |entry| try out.append(a, pane_stack_grid.viewId(entry.view));
    return out.items;
}

/// Whether `pane` of tab `tab` is a strip of a collapsed row: focusing it
/// would bring it back out.
pub fn isStackMinimized(self: *Window, tab: usize, pane: *PaneView) bool {
    if (tab >= self.tab_count) return false;
    var arena = std.heap.ArenaAllocator.init(self.app.core_app.alloc);
    defer arena.deinit();
    const rows = self.stackRowsOf(arena.allocator(), tab) catch return false;
    return self.stackState().isMinimized(pane_stack_grid.viewId(pane), rows) catch false;
}

/// Where the caret of tab `tab` goes as it is handed back (window activation,
/// T2127): the tab's focused pane, unless it is a strip of a collapsed row -
/// focusing it would bring it back out - when it is the pane on show there
/// nearest it, focused last (`PaneStackState.paneOnShow` over unchanged rows).
pub fn caretPaneOnShow(self: *Window, tab: usize) *PaneView {
    const pane = self.tab_active_pane[tab];
    var arena = std.heap.ArenaAllocator.init(self.app.core_app.alloc);
    defer arena.deinit();
    const rows = self.stackRowsOf(arena.allocator(), tab) catch return pane;
    return self.paneOnShowAfter(tab, pane, rows, arena.allocator()) orelse pane;
}

/// A pane's window just took keyboard focus (a terminal's `WM_SETFOCUS`, a
/// viewer's): whether it becomes its tab's focused pane (T2127, Mac
/// `publishFocusedPane`'s `holdsKeyboardFocus` guard). Not when it is a strip
/// of a collapsed row that the tab has not made its focused pane: that is a
/// stale focus - a deferred or posted one that landed after the pane folded
/// away - and adopting it would bring the strip back out. The caret goes back
/// to the tab's focused pane instead. Every deliberate focus (a strip click,
/// goto_split, a sidebar row, IPC) sets the tab's focused pane first.
pub fn adoptsFocus(self: *Window, tab: usize, pane: *PaneView) bool {
    if (tab >= self.tab_count) return true;
    if (self.tab_active_pane[tab] != pane and self.isStackMinimized(tab, pane)) {
        log.info("stale focus on a folded strip: caret goes back to the pane on show", .{});
        if (tab == self.active_tab) if (self.tab_active_pane[tab].hwnd()) |h| App.deferSetFocus(h); // T48
        return false;
    }
    // A pane tab behind another (T4303): a stray focus is refused like a
    // folded strip's; one a focus path asked for (the tab's focused pane is
    // already it) puts the tab on show, so keys never land in a hidden pane.
    if (pane_tabs.isInactive(pane)) {
        if (self.tab_active_pane[tab] != pane) {
            log.info("stale focus on a hidden pane tab: caret goes back to the pane on show", .{});
            if (tab == self.active_tab) if (self.tab_active_pane[tab].hwnd()) |h| App.deferSetFocus(h); // T48
            return false;
        }
        self.showFocusedPane(tab);
    }
    // A change of focus ends a side pane's featuring (T2257) when it happens,
    // not at the next layout. Also for a pane the tab already made its focused
    // one: every deliberate focus path sets that before the window's focus
    // lands here.
    if (tab == self.active_tab) self.stackState().noteFocusMoved(pane_stack_grid.viewId(pane));
    return true;
}

/// Where a split that leaves the caret where it is goes in (an agent's
/// `+split`, a side pane; T2925, Mac `backgroundSplitAnchor` 251a1a1dc):
/// beside `anchor`, unless the user minimized `anchor` in a collapsed row.
/// Then it goes beside the pane on show nearest it instead. The new pane has
/// to come on show (`PaneStackState.feature`) and a row's run is contiguous,
/// so beside a strip it pulled that strip, and every strip between it and the
/// run, back out with it. Only the user brings a minimized pane back out; a
/// split that takes focus keeps its anchor (the caller does not ask here).
fn backgroundSplitAnchor(self: *Window, tab: usize, anchor: SplitTree(PaneView).Node.Handle) SplitTree(PaneView).Node.Handle {
    var view: ?*PaneView = null;
    var it = self.tab_trees[tab].iterator();
    while (it.next()) |entry| if (entry.handle == anchor) {
        view = entry.view;
        break;
    };
    const pane = view orelse return anchor;
    var arena = std.heap.ArenaAllocator.init(self.app.core_app.alloc);
    defer arena.deinit();
    const rows = self.stackRowsOf(arena.allocator(), tab) catch return anchor;
    const on_show = self.paneOnShowAfter(tab, pane, rows, arena.allocator()) orelse return anchor;
    if (on_show == pane) return anchor;
    log.info("background split off a minimized strip goes in beside the pane on show", .{});
    return self.findHandle(tab, on_show) orelse anchor;
}

/// The pane of tab `tab` the caret goes to instead of `candidate` now that
/// its rows changed from `before` (`PaneStackState.paneOnShow`). Null when
/// the answer is no pane of the tab.
pub fn paneOnShowAfter(self: *Window, tab: usize, candidate: *PaneView, before: pane_stack_state.Rows, a: Allocator) ?*PaneView {
    const after = self.stackRowsOf(a, tab) catch return null;
    const id = self.stackState().paneOnShow(pane_stack_grid.viewId(candidate), before, after) catch return null;
    var it = self.tab_trees[tab].iterator();
    while (it.next()) |entry| if (pane_stack_grid.viewId(entry.view) == id) return entry.view;
    return null;
}

/// The rows of one tab's panes on screen, or of every tab's (`tab` null).
/// Allocated in `a` (an arena).
pub fn stackRowsOf(self: *Window, a: Allocator, tab: ?usize) Allocator.Error!pane_stack_state.Rows {
    var out: std.ArrayListUnmanaged([]const []const pane_stack_grid.Id) = .empty;
    for (0..self.tab_count) |t| {
        if (tab != null and tab.? != t) continue;
        try pane_stack_grid.appendRows(a, &out, self.tab_trees[t], pane_stack_grid.viewId);
    }
    return out.items;
}

pub fn stackState(self: *Window) *pane_stack_state.PaneStackState {
    if (self.pane_stacks == null) self.pane_stacks = pane_stack_state.PaneStackState.init(self.app.core_app.alloc);
    return &self.pane_stacks.?;
}

/// The space between two side-by-side panes, in DIPs: the elevated style's
/// gap (T1831), or the flat style's 6 DIP gutter with its line down the
/// middle (T2125, Mac's `flatGap`; `split_geometry.flatGutterPx`).
///
/// Given as the gutter's whole PIXELS over the scale, not as the DIP
/// constant, so the gap the grid lays out in pixels (`Metrics.scaled`) is
/// exactly the gutter `flatGutterPx` rounds once - 8 px for 6 DIP at 125% -
/// wherever it falls.
/// `macos-pane-min-width` / `-height` (T2587, Mac 92ab0c9f1), read under
/// Mac's keys: the smallest a pane may be before its row stacks. Read on
/// every layout pass, so a reload restacks on the next one.
pub fn paneMinimum(self: *Window) pane_stack_layout.Metrics.Minimum {
    return .fromConfig(self.app.config.@"macos-pane-min-width", self.app.config.@"macos-pane-min-height");
}

fn stackGapDip(self: *Window) f64 {
    const px = self.stackGapPx();
    const scale: f64 = if (self.scale > 0) self.scale else 1;
    return @as(f64, @floatFromInt(px)) / scale;
}

/// `stackGapDip` in the whole pixels the grid lays out. It is also the band
/// the divider solver (`split_resize`) models each split with: a solver whose
/// band is narrower than the gutter on screen misplaces every nested boundary
/// by half the difference, and a held key repeats that once per press (T2125).
fn stackGapPx(self: *Window) i32 {
    return pane_elevation.gapPx(self.paneStyle(), self.scale) orelse
        split_geometry.flatGutterPx(self.scale);
}

/// Write the ratios on screen into the tree before a divider moves (T2108).
/// Where a pane's minimum overrides the ratios the user made, what is on
/// screen is `Result.displayed_ratio`, not the stored ratio; a drag or a
/// keyboard step solved against the stored one would first jump the divider
/// to where the stored ratio says it is. Only splits with a divider on screen
/// are touched: a split the stash collapsed keeps the slot its pane returns
/// to, and a row that is stacked has no ratio on screen at all.
fn adoptDisplayedRatios(self: *Window) void {
    var grid = self.stackGrid() orelse return;
    defer grid.deinit();
    const tree = &self.tab_trees[self.active_tab];
    for (grid.result.dividers.items) |d| {
        if (d.node >= tree.nodes.len or d.node >= grid.result.displayed_ratio.len) continue;
        switch (tree.nodes[d.node]) {
            .leaf => {},
            .split => |sp| {
                const shown = grid.result.displayed_ratio[d.node];
                if (@abs(shown - @as(f64, sp.ratio)) > 1e-3) self.setSplitRatio(self.active_tab, d.node, shown);
            },
        }
    }
}

pub fn winRect(r: pane_stack_grid.PxRect) w32.RECT {
    return .{ .left = r.left, .top = r.top, .right = r.right, .bottom = r.bottom };
}

/// `GHOZTTY_STACK_TRACE` (T2485 D9): log every card the layout pass places -
/// the branch `planStackSlide` took, each card's glide, and where `placeGrid`
/// put each pane and why - so a frame capture can name what moved a pane.
/// Read once and cached: it runs on every drag step.
var stack_trace_state: ?trace_ring.Mode = null;

/// `GHOZTTY_RESIZE_TRACE` (T2516): QPC stamps on a window resize's messages,
/// so a film of the window (whose frames carry the compose's QPC time) can be
/// lined up against when the pass that should have painted each one ran.
/// Kept in memory and written out once the resize is quiet (T2600,
/// `resize_trace.zig`).
pub fn resizeTraceOn() bool {
    return resize_trace.on();
}

/// What the layout grid cost since the last `resize trace grid` line (T2577):
/// every geometry walk lays the whole grid out again, so a pass pays it once
/// per walk.
var grid_cost: struct { calls: u32 = 0, qpc: i64 = 0 } = .{};

/// The panes' WM_SIZE work inside one live batch's `EndDeferWindowPos`
/// (T2732), stack trace only: UI thread, reset at each batch.
pub var batch_cost: struct { sizes: u32 = 0, size_qpc: i64 = 0, fill_qpc: i64 = 0 } = .{};

/// `stackTraceOn` for the pane's resize stamps (T2732), and the per-pane move
/// trace, which takes each pane's own WM_SIZE back out of its move (T2845).
pub fn batchCostOn() bool {
    return stackTraceOn() or pane_move_trace.on();
}

/// The window whose live pass moves its panes one batch each under
/// `GHOZTTY_PANE_MOVE_TRACE` (T2845); null otherwise. UI thread only.
pub var move_split: ?*Window = null;

/// Move one pane in a batch of its own and attribute the time (T2845,
/// `pane_move_trace.zig`). Its WM_SIZE is held exactly as the shared batch
/// holds it, so the resize work still runs in `endPaneBatchFilled`.
fn tracedMove(self: *Window, h: w32.HWND, x: i32, y: i32, cx: i32, cy: i32, flags: u32) void {
    const key = @intFromPtr(h);
    const was_held = self.held_resizes_on;
    self.held_resizes_on = true;
    defer self.held_resizes_on = was_held;
    const own0 = batch_cost.size_qpc;
    const viewer0 = ViewerPane.handler_cost;
    const before = present_stamps.table.read(key);
    const others = pane_move_trace.othersBusy(key);
    var t0: i64 = 0;
    _ = w32.QueryPerformanceCounter(&t0);
    var moved = false;
    if (w32.BeginDeferWindowPos(1)) |b| {
        if (w32.DeferWindowPos(b, h, null, x, y, cx, cy, flags)) |n| {
            _ = w32.EndDeferWindowPos(n);
            moved = true;
        }
    }
    if (!moved) _ = w32.SetWindowPos(h, null, x, y, cx, cy, flags);
    var t1: i64 = 0;
    _ = w32.QueryPerformanceCounter(&t1);
    // A viewer's own WM_SIZE / WM_MOVE run inside its move (T2866): nothing
    // holds them, so they are the pane's own time too, and named apart.
    const viewer_size = ViewerPane.handler_cost.size_qpc -% viewer0.size_qpc;
    const viewer_move = ViewerPane.handler_cost.move_qpc -% viewer0.move_qpc;
    pane_move_trace.record(key, .{
        .begin = t0,
        .end = t1,
        .own = (batch_cost.size_qpc - own0) + viewer_size + viewer_move,
        .viewer_size = viewer_size,
        .viewer_move = viewer_move,
        .before = before,
        .after = present_stamps.table.read(key),
        .others_busy = others,
    });
}

pub fn resizeTraceGrid() void {
    if (!resizeTraceOn()) return;
    resize_trace.line("resize trace grid calls={d} us={d}", .{ grid_cost.calls, @divTrunc(grid_cost.qpc, 10) });
    grid_cost = .{};
}

fn resizeTraceMsg(hwnd: w32.HWND, msg: u32) void {
    resize_trace.msg(hwnd, msg);
    // The ring is written out by this timer once the resize goes quiet
    // (T2600); armed once per batch, so a stamp never pays for a SetTimer.
    if (resize_trace.wantsTimer() and w32.SetTimer(hwnd, RESIZE_TRACE_FLUSH_TIMER_ID, @intCast(resize_trace.quiet_ms), null) != 0)
        resize_trace.armed = true;
}

/// `WM_TIMER` for `RESIZE_TRACE_FLUSH_TIMER_ID`: write the resize trace's ring
/// out once the size loop has ended and no layout pass has stamped for
/// `resize_trace.quiet_ms`, so the write lands outside every timed pass.
fn resizeTraceFlushTick(self: *Window, hwnd: w32.HWND) void {
    if (self.in_size_loop or !resize_trace.quiet()) return;
    _ = w32.KillTimer(hwnd, RESIZE_TRACE_FLUSH_TIMER_ID);
    resize_trace.armed = false;
    resize_trace.flush();
}

/// A lap timed twice under `GHOZTTY_RESIZE_TRACE` (T2712): wall clock, and
/// the UI thread's own CPU time over it. A paint that shares the box with the
/// renderer threads can read slow on the wall clock only because it was not
/// scheduled; the gap between the two numbers says how much of a lap that is.
const CpuLap = struct {
    qpc: i64 = 0,
    cycles: u64 = 0,

    /// Thread cycles per microsecond, measured once by a short busy spin:
    /// the thread runs throughout, so its cycles track the wall clock there.
    var cycles_per_us: ?f64 = null;

    fn start() CpuLap {
        if (!resizeTraceOn()) return .{};
        if (cycles_per_us == null) calibrate();
        var l: CpuLap = .{};
        _ = w32.QueryThreadCycleTime(w32.GetCurrentThread(), &l.cycles);
        _ = w32.QueryPerformanceCounter(&l.qpc);
        return l;
    }

    fn calibrate() void {
        const th = w32.GetCurrentThread();
        var c0: u64 = 0;
        var c1: u64 = 0;
        var q0: i64 = 0;
        var q1: i64 = 0;
        _ = w32.QueryThreadCycleTime(th, &c0);
        _ = w32.QueryPerformanceCounter(&q0);
        const f = qpcFreqWin();
        while (true) {
            _ = w32.QueryPerformanceCounter(&q1);
            if (@divTrunc((q1 - q0) * 1_000_000, f) >= 3000) break;
        }
        _ = w32.QueryThreadCycleTime(th, &c1);
        const us: f64 = @floatFromInt(@divTrunc((q1 - q0) * 1_000_000, f));
        cycles_per_us = @as(f64, @floatFromInt(c1 -% c0)) / @max(us, 1);
    }

    fn report(self: CpuLap, comptime what: []const u8) void {
        if (self.qpc == 0) return;
        var c: u64 = 0;
        var q: i64 = 0;
        _ = w32.QueryThreadCycleTime(w32.GetCurrentThread(), &c);
        _ = w32.QueryPerformanceCounter(&q);
        const wall_us = @divTrunc((q - self.qpc) * 1_000_000, qpcFreqWin());
        const rate = cycles_per_us orelse 1;
        const cpu_us: i64 = @intFromFloat(@as(f64, @floatFromInt(c -% self.cycles)) / @max(rate, 1));
        resize_trace.line("resize trace cpu " ++ what ++ " wall_us={d} cpu_us={d}", .{ wall_us, cpu_us });
    }
};

fn qpcFreqWin() i64 {
    var f: i64 = 0;
    _ = w32.QueryPerformanceFrequency(&f);
    return @max(f, 1);
}

pub fn resizeTrace(comptime what: []const u8, hwnd: w32.HWND) void {
    resize_trace.stamp(what, hwnd);
}

fn stackTraceMode() trace_ring.Mode {
    if (stack_trace_state) |v| return v;
    const raw = std.process.getEnvVarOwned(std.heap.page_allocator, "GHOZTTY_STACK_TRACE") catch null;
    defer if (raw) |r| std.heap.page_allocator.free(r);
    const v = trace_ring.modeOf(raw);
    stack_trace_state = v;
    return v;
}

pub fn stackTraceOn() bool {
    return stackTraceMode() != .off;
}

/// `GHOZTTY_STACK_TRACE=ring` (T2485 D17): the trace's lines, kept in memory
/// while a drag runs and written out when it ends (`flushStackTrace`), so the
/// trace no longer slows the glide it is recording. 65536 lines of 256 bytes,
/// zeroed, so the pages stay untouched unless the knob is set. A 4K drag
/// glide writes about 30k lines (T2951): at 16384 the ring dropped 13.8k of
/// them, so the per-tick lines a script read back were ~57% of the ticks.
var stack_ring: trace_ring.Ring(65536, 256) = .{};

/// `paintMovedBands`' phase ends on the QPC clock (T2732), read by the
/// vacated-strip paint's stack trace line. UI thread only.
pub var moved_band_stamps: struct { desk: i64 = 0, headers: i64 = 0, strips: i64 = 0, flushed: i64 = 0, glow: i64 = 0, under: i64 = 0, glass: i64 = 0 } = .{};
/// T2843: the desk sink's last send (`deskSinkSend`) on the QPC clock - in,
/// after the device upload, after the overlay's mirror - and what it sent.
var sink_stamps: struct { in: i64 = 0, up: i64 = 0, mirror: i64 = 0, rects: i32 = 0, px: i64 = 0, begin: i64 = 0, update: i64 = 0, end: i64 = 0, draws: u32 = 0 } = .{};
/// T2947: the glass slices `syncGlassBackdrops` sent during the stamps above,
/// and what sending them cost (QPC ticks), terminals and viewers apart.
var glass_send_stats: struct { terms: u32 = 0, term_ticks: i64 = 0, viewers: u32 = 0, viewer_ticks: i64 = 0 } = .{};

pub fn stackTrace(comptime fmt: []const u8, args: anytype) void {
    switch (stackTraceMode()) {
        .off => {},
        .log => log.info(fmt, args),
        .ring => stack_ring.add(fmt, args),
    }
}

/// The renderer threads' presents (T2485 D22): what each pane's surface
/// actually received, a swap or a dropped frame, at what size, on the frame
/// clock. Its own ring behind a lock, since every pane renders on its own
/// thread; flushed with the stack trace's.
var present_ring: trace_ring.Ring(8192, 128) = .{};
var present_ring_lock: std.Thread.Mutex = .{};

/// Renderer thread, once per frame end, when the stack trace is on.
/// `resize trace <what>` from a pane's renderer thread (T2577): where its
/// frame starts and where the swap starts, on the same clock as the pass.
pub fn traceRenderStage(comptime what: []const u8, hwnd: ?w32.HWND) void {
    if (!resizeTraceOn()) return;
    var t: i64 = 0;
    _ = w32.QueryPerformanceCounter(&t);
    const h: usize = if (hwnd) |p| @intFromPtr(p) else 0;
    resize_trace.line("resize trace " ++ what ++ " hwnd={x} qpc={d}", .{ h, t });
}

/// The window presenter's swap put pane `hwnd`'s `width` x `height` frame on
/// screen (T2621): the event that answers a layout pass waiting for that
/// pane. `GHOZTTY_RESIZE_TRACE` only.
pub fn tracePresenterShown(hwnd: ?w32.HWND, width: u32, height: u32) void {
    if (!resizeTraceOn()) return;
    var t: i64 = 0;
    _ = w32.QueryPerformanceCounter(&t);
    const h: usize = if (hwnd) |p| @intFromPtr(p) else 0;
    resize_trace.line("resize trace pres-shown hwnd={x} w={d} h={d} qpc={d}", .{ h, width, height, t });
}

/// The renderer thread's last swap began here (T2732), stack trace only.
threadlocal var swap_began_qpc: i64 = 0;

pub fn traceSwapBegin() void {
    if (!stackTraceOn()) return;
    _ = w32.QueryPerformanceCounter(&swap_began_qpc);
}

pub fn tracePresent(hwnd: ?w32.HWND, drawn: u64, swapped: bool) void {
    const stack = stackTraceOn();
    if (!stack and !resizeTraceOn()) return;
    var t: i64 = 0;
    _ = w32.QueryPerformanceCounter(&t);
    const h: usize = if (hwnd) |p| @intFromPtr(p) else 0;
    const w: u32 = @truncate(drawn >> 32);
    const ht: u32 = @truncate(drawn);
    // Each pane's present on the resize trace's clock (T2577): the pass ends
    // for the screen at the LAST of these, not at the frame wait.
    if (!stack) {
        resize_trace.line("resize trace present hwnd={x} qpc={d} size={d}x{d}", .{ h, t, w, ht });
        return;
    }
    if (stackTraceMode() == .log) {
        log.info("stack trace present hwnd={x} qpc={d} size={d}x{d} swapped={}", .{ h, t, w, ht, swapped });
        return;
    }
    present_ring_lock.lock();
    defer present_ring_lock.unlock();
    present_ring.add("stack trace present hwnd={x} qpc={d} size={d}x{d} swapped={} began={d}", .{ h, t, w, ht, swapped, if (swapped) swap_began_qpc else 0 });
}

/// QPC now when the stack trace is on, else 0 (no clock read off the trace).
pub fn traceQpc() i64 {
    if (!stackTraceOn()) return 0;
    var t: i64 = 0;
    _ = w32.QueryPerformanceCounter(&t);
    return t;
}

/// One window-presenter compose (T3970): when it began (before its lock),
/// when its swap began, and when the swap returned (now); how many panes it
/// took a fresh frame from, blitted, and composed. In the present ring,
/// beside the pane renderers' presents into their slots.
pub fn traceCompose(began: i64, swap_began: i64, fresh: usize, blitted: usize, panes: usize) void {
    if (!stackTraceOn()) return;
    var t: i64 = 0;
    _ = w32.QueryPerformanceCounter(&t);
    if (stackTraceMode() == .log) {
        log.info("stack trace compose qpc={d} began={d} swap={d} fresh={d} blitted={d} panes={d}", .{ t, began, swap_began, fresh, blitted, panes });
        return;
    }
    present_ring_lock.lock();
    defer present_ring_lock.unlock();
    present_ring.add("stack trace compose qpc={d} began={d} swap={d} fresh={d} blitted={d} panes={d}", .{ t, began, swap_began, fresh, blitted, panes });
}

/// The back-buffer check of a first frame at a new size (T2485 D22 `verify`):
/// `tries` 0 is the frame's own blit, more is a rebind-and-blit retry, and
/// `landed=false` is a swap dropped. In the present ring, beside its present.
pub fn traceVerify(hwnd: ?w32.HWND, drawn: u64, tries: u8, landed: bool) void {
    if (!stackTraceOn()) return;
    var t: i64 = 0;
    _ = w32.QueryPerformanceCounter(&t);
    const h: usize = if (hwnd) |p| @intFromPtr(p) else 0;
    const w: u32 = @truncate(drawn >> 32);
    const ht: u32 = @truncate(drawn);
    if (stackTraceMode() == .log) {
        log.info("stack trace verify hwnd={x} qpc={d} size={d}x{d} tries={d} landed={}", .{ h, t, w, ht, tries, landed });
        return;
    }
    present_ring_lock.lock();
    defer present_ring_lock.unlock();
    present_ring.add("stack trace verify hwnd={x} qpc={d} size={d}x{d} tries={d} landed={}", .{ h, t, w, ht, tries, landed });
}

/// Write out what the ring holds, oldest first, and empty it.
fn flushStackTrace() void {
    if (stackTraceMode() != .ring) return;
    {
        present_ring_lock.lock();
        defer present_ring_lock.unlock();
        if (present_ring.count > 0) {
            log.info("stack trace ring presents={d} dropped={d}", .{ present_ring.count, present_ring.dropped });
            var pit = present_ring.iterator();
            while (pit.next()) |line| log.info("{s}", .{line});
            present_ring.clear();
        }
    }
    if (stack_ring.count == 0) return;
    log.info("stack trace ring lines={d} dropped={d}", .{ stack_ring.count, stack_ring.dropped });
    var it = stack_ring.iterator();
    while (it.next()) |line| log.info("{s}", .{line});
    stack_ring.clear();
}

/// A rect for the stack trace: `left,top+wxh`, or `-` for none.
const TraceRect = struct {
    r: ?pane_stack_grid.PxRect,
    pub fn format(self: TraceRect, w: *std.Io.Writer) std.Io.Writer.Error!void {
        const r = self.r orelse return w.writeAll("-");
        try w.print("{d},{d}+{d}x{d}", .{ r.left, r.top, r.width(), r.height() });
    }
};

pub fn traceRect(r: ?pane_stack_grid.PxRect) TraceRect {
    return .{ .r = r };
}

/// Place every visible pane where `grid` puts it. A card tucked behind its
/// stack's run is hidden, at its tucked place, and held at the size it last
/// had on show (T2105; `planStackSlide` keeps the size): a row reflowing
/// around it never resizes a program nobody can see, and on glass nothing of
/// it lies under a card on show. What shows of it is its strip, which the
/// window paints (T2109). Brought forward, it takes its slot's size once.
pub fn placeGrid(self: *Window, tree: SplitTree(PaneView), grid: *const pane_stack_grid.Grid, hdwp: *?w32.HDWP) void {
    var it = tree.iterator();
    while (it.next()) |entry| {
        const view = entry.view;
        if (pane_stash.isHidden(view)) continue;
        const id = pane_stack_grid.viewId(view);
        const p = grid.placement(id) orelse continue;
        // Mid-slide a card is where the slide has it (T2102), at the larger of
        // the size it slid from and its slot's (T4385): a move, so its
        // terminal is resized at most once on each end - a growing one as the
        // glide starts, a shrinking one when it lands. A
        // card going behind the run stays on show until its slide is over
        // (T2186), and is hidden at its tucked place then.
        const sliding = self.stackSlideRect(id);
        // A card that opened out of its strip and has caught up is a live
        // pane from here on (T2458), even while the glide rests under a drag
        // that may move it again.
        if (sliding == null and view.glide_unfold) {
            if (view.glide_snap_want != null) view.glide_landed = true;
            view.glide_unfold = false;
            view.glide_snap = .none;
            view.glide_snap_want = null;
            // Shown from here: its hidden resizes did not wait (T2940), so
            // this is where a frame still behind its size is waited for.
            if (view.surface()) |s| {
                s.carried_hidden = false;
                _ = s.awaitRevealFrame();
            }
        }
        // A fold carrying its frame (T2457) is drawn by its face alone; the
        // live pane stays where the glide has it, hidden, so the face can
        // still read where it is.
        const carried = sliding != null and view.glide_snap == .ready and
            if (view.strip_face) |f| f.shown and f.carrying else false;
        // One opening out of its strip (T2458) is placed at its slot's size
        // while hidden, its renderer awake to draw the frame its card
        // carries; the live window is shown once the card is out, at the size
        // it already has.
        const opening = sliding != null and view.glide_unfold and view.glide_snap != .none;
        // Hidden under the card that carries its frame, its resizes this pass
        // do not wait for that frame (T2940).
        if (view.surface()) |s| s.carried_hidden = opening;
        const shown = (!p.is_tucked or sliding != null) and !carried and !opening;
        // An opening pane draws while hidden (a viewer's page under its
        // hidden host, T2635), so its frame at the new size can be carried.
        if (opening and !shown) view.setOpeningAwake() else view.setVisible(shown);
        var rect = sliding orelse if (!p.is_tucked)
            p.rect
        else if (view.stack_held) |s| pane_stack_slide.heldRect(p.rect, s) else p.rect;
        // A folding pane still live (its face not up yet) is moved in this
        // batch and cut only after it: kept inside its card under the region
        // it has now, so no frame shows it over the blade stack (T2485 D14).
        view.fold_pull = .{ 0, 0 };
        if (shown and sliding != null and view.glide_snap != .none and !view.glide_unfold) {
            if (self.stackSlideCardRect(id)) |card| {
                const leaf = self.leafRect(view, winRect(rect));
                const inner = self.cardLeafRect(view, winRect(card));
                const pull = pane_stack_slide.spillPull(
                    .{ .left = leaf.left, .top = leaf.top, .right = leaf.right, .bottom = leaf.bottom },
                    view.card_region_shown,
                    .{ .left = inner.left, .top = inner.top, .right = inner.right, .bottom = inner.bottom },
                );
                if (pull.dx != 0 or pull.dy != 0) {
                    rect.left += pull.dx;
                    rect.right += pull.dx;
                    rect.top += pull.dy;
                    rect.bottom += pull.dy;
                    view.fold_pull = .{ pull.dx, pull.dy };
                    // T2485's capture oracle: which fold starts were held.
                    log.debug("stack fold pulled inside its card dx={d} dy={d}", .{ pull.dx, pull.dy });
                }
            }
        }
        if (stackTraceOn()) stackTrace("stack trace place hwnd={x} grid={f} tucked={} src={s} rect={f} card={f} shown={} carried={} opening={} snap={s} face={}", .{
            if (view.hwnd()) |h| @intFromPtr(h) else 0,
            traceRect(p.rect),
            p.is_tucked,
            if (sliding != null) "slide" else if (p.is_tucked) "held" else "grid",
            traceRect(rect),
            traceRect(self.stackSlideCardRect(id)),
            shown,
            carried,
            opening,
            @tagName(view.glide_snap),
            if (view.strip_face) |f| f.shown else false,
        });
        const h = view.hwnd() orelse continue;
        // A click's glide resizes a pane on show at most once, as it starts:
        // one that grows takes its final size before it moves (T4385;
        // `pane_stack_slide.heldSize`). Reflow that one resize at once rather
        // than on the IO thread's debounce (100 ms while a program runs), so
        // the pane glides wrapped at the width it lands at. A drag's glide
        // resizes on every frame and keeps the debounce.
        if (shown and sliding != null) if (self.stack_slide) |*sl| if (!sl.resize) if (view.surface()) |s| {
            if (self.hwnd) |parent| if (childClientRect(parent, h)) |real| {
                const want = self.leafRect(view, winRect(rect));
                if (real.width() != want.right - want.left or real.height() != want.bottom - want.top)
                    s.flush_next_resize = true;
            };
        };
        // Hidden or not: a fold's face reads where the glide has its pane
        // from the same place the visual is drawn (`paneClientRect`).
        if (sliding != null and self.glideTreePane(view, h, winRect(rect), shown)) continue;
        if (sliding != null or self.glide_moves_report) self.glide_child_moves += 1;
        self.placeLeaf(hdwp, view, h, winRect(rect), shown);
    }
}

var glide_tree_state: ?bool = null;

/// Whether a glide moves tree panes' visuals instead of their windows
/// (T2571). `GHOZTTY_GLIDE_TREE=0` puts them back on the window path: the A/B
/// and the negative control of comp-glide-hold-onscreen.ps1's tree.9.
fn glideTreeOn() bool {
    if (glide_tree_state) |v| return v;
    var buf: [8]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const raw = std.process.getEnvVarOwned(fba.allocator(), "GHOZTTY_GLIDE_TREE") catch null;
    const v = if (raw) |r| !std.mem.eql(u8, r, "0") else true;
    glide_tree_state = v;
    return v;
}

/// A glide frame for a pane in the window's composition tree (T2571): its
/// visual goes where the glide has it, and its child window stays where it
/// is - no `SetWindowPos`, no `WM_SIZE`, one commit for the whole tick. Only
/// a move qualifies: a pane the glide resizes (a glide under a drag) is
/// placed through its window, as any pane off the tree is, and so is one
/// being shown or hidden on this frame (the window's show state rides on its
/// move). False when `view` takes the window path.
fn glideTreePane(self: *Window, view: *PaneView, h: w32.HWND, slot: w32.RECT, show: bool) bool {
    const sf = view.surface() orelse return false;
    if (sf.tree_visual == null) return false;
    if (!glideTreeOn()) return false;
    // T3973: a held grip-drag step moves every card through its window, in
    // the hold's batch with the desk commit (`holdGripFrame`). On the tree
    // path a card the step only moved (same width) left its window behind,
    // and its terminal body stood at the old place under a header that had
    // moved on - covering the divider bar for up to 9 frames of a fold
    // (night film t3973f frames 119-127; gone with the tree path off, t3973g).
    if (self.frame_defer_cards) return false;
    if ((w32.GetWindowLongW(h, w32.GWL_STYLE) & w32.WS_VISIBLE_STYLE != 0) != show) return false;
    const parent = self.hwnd orelse return false;
    const r = self.leafRect(view, slot);
    const real = childClientRect(parent, h) orelse return false;
    if (real.width() != r.right - r.left or real.height() != r.bottom - r.top) return false;
    if (!self.declareGlideTreePane(view, sf, r)) sf.setTreeGlideAt(r);
    self.glide_tree_moves += 1;
    return true;
}

var glide_declare_state: ?bool = null;

/// Whether a tree pane's glide is handed to the compositor whole (T2572)
/// rather than placed on every frame. `GHOZTTY_GLIDE_DECLARE=0` steps it from
/// the window's thread again: the A/B and the negative control of the
/// on-screen stall oracle (comp-glide-hold-onscreen.ps1 `-Arms stall`).
pub fn glideDeclareOn() bool {
    if (glide_declare_state) |v| return v;
    var buf: [8]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const raw = std.process.getEnvVarOwned(fba.allocator(), "GHOZTTY_GLIDE_DECLARE") catch null;
    const v = if (raw) |s| !std.mem.eql(u8, s, "0") else true;
    glide_declare_state = v;
    return v;
}

/// A tree pane's glide frame, declared (T2572): `now` is where this frame
/// has the pane's window (`glideTreePane`'s rect); the whole path from there
/// to its landing goes to the compositor once, and again only on a retarget.
/// A card going into or out of its strip stays on frames: its fade is
/// limited per frame (T2442) and its face is drawn from the window's thread,
/// so a compositor path would part from both. False: the caller places it.
fn declareGlideTreePane(self: *Window, view: *PaneView, sf: *Surface, now: w32.RECT) bool {
    if (!glideDeclareOn() or self.stack_slide_dt_ms != null) return false;
    const slide = if (self.stack_slide) |*s| s else return false;
    const id = pane_stack_grid.viewId(view);
    // A live strip card (T2822) is declared with its face: the pane here,
    // the face blended over it by `paintStripFace` on the same follower.
    if (slide.stripFace(id) != null and !self.liveFaceDeclarable(view)) return false;
    const now_card = slide.cardRect(id) orelse return false;
    const land = slide.landing(id) orelse return false;
    const land_win = self.cardLeafRect(view, winRect(land.pane));
    // The leading card of the sidebar column's glide (T2872): the gutter is
    // between it and the sidebar's card, and the other cards' paths can go
    // up a tick earlier. Its commit waits for the column's.
    const leads_column = self.stack_slide_column and self.stack_slide_column_t0 == null and slide.leadingId() == id;
    if (leads_column and self.sidebar != null and !self.column_commit_hold) {
        if (self.chrome_host) |*h| if (!h.hold) {
            h.holdCommits();
            self.column_commit_hold = true;
        };
    }
    sf.glideTreeTo(
        now,
        self.glideTreeShape(view, sf, now, now_card),
        land_win,
        self.glideTreeShape(view, sf, land_win, land.card),
        slide.tau_ms,
    );
    if (leads_column) {
        if (sf.tree_glide_decl) |d| self.stack_slide_column_t0 = d.t0;
    }
    return true;
}

/// Whether `view`'s strip card glides with its LIVE pane under a face the
/// compositor runs (T2822): a fold not carrying its frame - the frame not
/// landed yet, or never asked for - in the composition pane tree, with the
/// pane and the face both declarable. Its pane visual's offset and clip and
/// the face's blend at Mac's last-120 collapse are then handed over
/// together, so a busy window thread no longer freezes the card while its
/// neighbours glide on. False: frames step both, as before.
pub fn liveFaceDeclarable(self: *Window, view: *PaneView) bool {
    if (!faceCompWanted() or !glideDeclareOn() or !glideTreeOn()) return false;
    if (self.stack_slide_dt_ms != null or self.chrome_host == null) return false;
    if (view.glide_snap == .ready or view.openingCarried()) return false;
    const sf = view.surface() orelse return false;
    return sf.tree_visual != null;
}

/// The shape a tree pane's visual has with its window at `win` (top-level
/// client pixels) and its card at `card` (the glide's): cut to the card as
/// `slideClip` cuts it, or - inside its card - the shape it already has.
fn glideTreeShape(self: *Window, view: *PaneView, sf: *Surface, win: w32.RECT, card: pane_stack_grid.PxRect) comp_tree.Shape {
    const c = self.cardLeafRect(view, winRect(card));
    const cut = pane_stack_slide.clip(
        .{ .left = win.left, .top = win.top, .right = win.right, .bottom = win.bottom },
        .{ .left = c.left, .top = c.top, .right = c.right, .bottom = c.bottom },
    ) orelse return sf.tree_shape;
    return .{ .rect = .{ .left = cut.left, .top = cut.top, .right = cut.right, .bottom = cut.bottom } };
}

/// Compare this layout with the last one and start, carry on, or drop the
/// carousel slide (T2102; Mac `PaneStageView.apply`). Only a change in which
/// cards are on show slides, and only in the tab and grid rect the last
/// layout used: a window resize or a tab switch lays out at once, as it
/// always has. A run change mid-slide starts the next slide from where the
/// cards are on screen. With Animation effects off, or over Remote Desktop
/// (`App.clientAreaAnimationsEnabled`), nothing slides.
pub fn planStackSlide(self: *Window, tree: SplitTree(PaneView), grid: *const pane_stack_grid.Grid) void {
    var now: [pane_stack_slide.max_cards]pane_stack_slide.Placed = undefined;
    var n: usize = 0;
    var it = tree.iterator();
    while (it.next()) |entry| {
        if (n == now.len) break;
        if (pane_stash.isHidden(entry.view)) continue;
        const id = pane_stack_grid.viewId(entry.view);
        const p = grid.placement(id) orelse continue;
        // A tucked card is held at its last size on show (T2105), and slides
        // forward from there; a card on show holds nothing.
        var at = p.rect;
        if (p.is_tucked) {
            const last: ?pane_stack_slide.Placed = for (self.stack_placed[0..self.stack_placed_len]) |b| {
                if (b.id == id) break b;
            } else null;
            const s = pane_stack_slide.hold(entry.view.stack_held, last, p.rect);
            entry.view.stack_held = s;
            at = pane_stack_slide.heldRect(p.rect, s);
        } else entry.view.stack_held = null;
        // A card going behind the run glides into its strip, and one coming
        // forward glides out of it (T2287).
        now[n] = .{
            .id = id,
            .rect = at,
            .tucked = p.is_tucked,
            .strip = if (p.is_tucked) p.tab else null,
            .axis = p.tab_axis orelse .horizontal,
            // A card opens out of its strip presized (T2458), a viewer's as
            // a terminal's (T2635): its frame at the new size is the card.
            .presize = entry.view.opensCarried(),
        };
        n += 1;
    }
    const rect = self.gridRect();
    const before = self.stack_placed[0..self.stack_placed_len];
    const same_tab = self.stack_placed_tab == self.active_tab and before.len > 0;
    // A tab drop's request (T4320) is this layout's, whatever it turns out to
    // be: one that cannot glide drops it rather than leaving it for later.
    const request = self.takeGlideRequest();
    const same_view = same_tab and std.meta.eql(self.stack_placed_grid, rect);
    // The pane sidebar collapsing or expanding moved the grid (T2291; Mac
    // `PaneStageView.apply`'s column shift): every card glides over from where
    // it is on screen, as for a run change - a move at the size it had, its
    // terminal resized once when it lands; under a divider drag that tucked
    // the sidebar (T2277) the cards resize on the way, as the drag does. Any
    // other resize lays out at once.
    const shifted = same_tab and !same_view and self.takeColumnShift();
    if (shifted) {
        const current: ?*const pane_stack_slide.Slide = if (self.stack_slide) |*s| s else null;
        var next = if (App.clientAreaAnimationsEnabled())
            pane_stack_slide.plan(before, now[0..n], current, stackGlideMs(), self.stackGesturing())
        else
            pane_stack_slide.Slide{};
        next.fade = strip_face.fadeOf(self.scale);
        if (next.active()) {
            log.info("pane grid glides for the sidebar column: cards={d} strips={d}", .{ next.len, next.strips_len });
            self.markGlideDesk();
            self.stack_slide = next;
            self.syncViewerDragFade();
            self.stack_slide_column = true;
            self.stack_slide_column_t0 = null;
            self.orderStackCards(tree, grid);
            self.runStackSlide();
        } else self.endStackSlide();
    } else if (!same_view) {
        // The panel's edge dragged on while the grid glides for its expand
        // (T2406; Mac `startGlide(resized:)`): the cards go on toward where
        // the hand has the layout now, from where they are drawn, and the
        // sidebar's card with them. Ending the glide here snapped the grid -
        // and the card following it - to full width on the drag's next move.
        if (same_tab and self.stack_slide_column and self.stack_slide != null) {
            _ = self.stack_slide.?.retarget(now[0..n]);
            self.runStackSlide();
        } else self.endStackSlide();
    } else if (request != null or pane_stack_slide.runsChanged(before, now[0..n])) {
        if (App.clientAreaAnimationsEnabled()) {
            const current: ?*const pane_stack_slide.Slide = if (self.stack_slide) |*s| s else null;
            if (stackTraceOn()) if (current) |cur| self.traceStackPlan("was", cur);
            // A drag's fold or unfold resizes on the way, as the drag does
            // on every move (T2186). A tab drop's glide (T4320) carries each
            // place's new pane from where the place was drawn.
            const carries: []const pane_stack_slide.Carry = if (request) |*q| q.carries() else &.{};
            var next = pane_stack_slide.planCarried(before, now[0..n], current, carries, stackGlideMs(), self.stackGesturing());
            if (request != null) log.info("tab drop glide: cards={d} carried={d}", .{ next.len, carries.len });
            // pane-stack-strip-hold.ps1's negative control (T2328): no strip
            // is held short of its reach - the answer before T2312.
            if (comptime builtin.mode == .Debug) {
                if (std.process.hasEnvVarConstant("GHOZTTY_TEST_NO_STRIP_HOLD")) next.held_len = 0;
            }
            // The strip's fade gets three frames however slow they are (T2442).
            next.fade = strip_face.fadeOf(self.scale);
            if (stackTraceOn()) self.traceStackPlan("runs", &next);
            if (next.active()) {
                self.markGlideDesk();
                self.stack_slide = next;
                self.syncViewerDragFade();
                self.orderStackCards(tree, grid);
                self.armGlideSnaps(tree);
                // A fold that interrupts a glide under way starts a glide too
                // (T2485 D9): its first frame counts at most one period
                // (T2401), like one that starts from rest. The pass that
                // planned it moves every card and asks the folding pane for
                // its frame; counted as motion, that time put most of the
                // fold - and the run beside it - into one frame, with the
                // folding pane still live (run17 f209, run18 f211).
                if (self.stack_slide_last != null) {
                    self.stack_slide_fresh = true;
                    log.debug("stack glide replanned under way: first frame fresh", .{});
                }
                self.runStackSlide();
            } else self.endStackSlide();
        } else self.endStackSlide();
    } else if (self.stack_slide) |*s| {
        // The drag goes on under a slide: the cards ease toward where the
        // hand has the layout now, from where they are drawn (T2186, T2268),
        // and a glide resting under the drag wakes up. One that has caught up
        // once the drag is over is done.
        if (s.retarget(now[0..n])) {
            if (stackTraceOn()) self.traceStackPlan("retarget", s);
            self.runStackSlide();
        } else if (s.settled() and !self.stackGesturing()) self.endStackSlide();
    }
    @memcpy(self.stack_placed[0..n], now[0..n]);
    self.stack_placed_len = n;
    self.stack_placed_tab = self.active_tab;
    self.stack_placed_grid = rect;
}

/// Log the glide a layout pass just planned or retargeted (`GHOZTTY_STACK_TRACE`):
/// every card's from, drawn, target and whether it folds.
fn traceStackPlan(self: *Window, why: []const u8, s: *const pane_stack_slide.Slide) void {
    stackTrace("stack trace plan {s} cards={d} strips={d} resting={}", .{ why, s.len, s.strips_len, self.stack_slide_last == null });
    for (s.items()) |c| {
        const view: *PaneView = @ptrFromInt(c.id);
        stackTrace("stack trace card hwnd={x} from={f} drawn={f} to={f} strip={} into={}", .{
            if (view.hwnd()) |h| @intFromPtr(h) else 0,
            traceRect(c.from),
            traceRect(c.drawn.round()),
            traceRect(c.to),
            c.strip != null,
            if (c.strip) |st| st.into else false,
        });
    }
}

/// The glide's time constant: Mac's, for a click's glide and a drag's alike
/// (T2268). `GHOZTTY_STACK_SLIDE_MS` stretches it so an acceptance script can
/// watch a card mid-slide (`pane_stack_slide.stretchedGlideMs`; 0 is no glide).
fn stackGlideMs() f64 {
    // pane-stack-unfold.ps1 -HoldControl's knob (T4385), debug builds only:
    // every card held at the size it slid from, the shape before T4385.
    if (comptime builtin.mode == .Debug) {
        pane_stack_slide.hold_from_control = std.process.hasEnvVarConstant("GHOZTTY_TEST_GLIDE_HOLD_FROM");
    }
    if (std.process.parseEnvVarInt("GHOZTTY_STACK_SLIDE_MS", u32, 10)) |ms| {
        return pane_stack_slide.stretchedGlideMs(@floatFromInt(ms));
    } else |_| {}
    return pane_stack_slide.glide_ms;
}

/// A divider or stack-grip drag is reshaping the row (Mac
/// `PaneStackState.isGesturing`).
fn stackGesturing(self: *const Window) bool {
    return self.dragging_split or self.grip_drag != null;
}

/// Stack the pane windows in the layout's paint order, bottom first (T2186,
/// T2132; Mac `PaneStageView` orders its card views the same way), so a card
/// sliding over or under its neighbour passes on the side the layout paints
/// it: a card tucking away goes under the run, not across it. Only the panes
/// are reordered among themselves - the topmost stays where it is and the
/// rest go beneath it - so no other child window changes place.
///
/// A pane already right under its neighbour is left alone, and the ones that
/// do move go in one batch (T2485 D21). Before, every pane was re-stacked with
/// its own `SetWindowPos`, moved or not, at the start of every fold: a z-order
/// change re-inserts a layered child in the compositor's tree, and a pane that
/// had not moved at all (run50 f298, run51 f294: pane 4) showed only the desk
/// for one frame. `GHOZTTY_STACK_ORDER=legacy` keeps the old shape for an A/B.
fn orderStackCards(self: *Window, tree: SplitTree(PaneView), grid: *const pane_stack_grid.Grid) void {
    _ = self;
    var ids: [pane_stack_slide.max_cards]pane_stack_grid.Id = undefined;
    var n: usize = 0;
    var it = tree.iterator();
    while (it.next()) |entry| {
        if (n == ids.len) break;
        if (pane_stash.isHidden(entry.view)) continue;
        const id = pane_stack_grid.viewId(entry.view);
        if (grid.placement(id) == null) continue;
        ids[n] = id;
        n += 1;
    }
    if (n < 2) return;
    pane_stack_layout.paintOrder(ids[0..n], &grid.result);
    const legacy = stackOrderLegacy();
    const flags: u32 = w32.SWP_NOMOVE | w32.SWP_NOSIZE | w32.SWP_NOACTIVATE | w32.SWP_NOOWNERZORDER;
    var t0: i64 = 0;
    if (stackTraceOn()) _ = w32.QueryPerformanceCounter(&t0);
    var hdwp: ?w32.HDWP = if (legacy) null else beginPaneBatch(n);
    var moved: usize = 0;
    var above: ?w32.HWND = null;
    var i = n;
    while (i > 0) {
        i -= 1;
        const view: *PaneView = @ptrFromInt(ids[i]);
        const h = view.hwnd() orelse continue;
        defer above = h;
        const a = above orelse continue;
        if (!legacy and w32.GetWindow(h, w32.GW_HWNDPREV) == a) continue;
        moved += 1;
        if (hdwp) |batch| {
            if (w32.DeferWindowPos(batch, h, a, 0, 0, 0, 0, flags)) |next| {
                hdwp = next;
                continue;
            }
            hdwp = null;
        }
        _ = w32.SetWindowPos(h, a, 0, 0, 0, 0, flags);
    }
    endPaneBatch(hdwp);
    if (stackTraceOn()) {
        var t1: i64 = 0;
        _ = w32.QueryPerformanceCounter(&t1);
        stackTrace("stack trace order qpc={d} end={d} panes={d} moved={d} legacy={}", .{ t0, t1, n, moved, legacy });
    }
}

/// `GHOZTTY_STACK_ORDER=legacy` (T2485 D21 A/B): re-stack every pane on its
/// own, the shape before the fix.
fn stackOrderLegacy() bool {
    const S = struct {
        var v: ?bool = null;
    };
    if (S.v) |v| return v;
    const v = if (std.process.getEnvVarOwned(std.heap.page_allocator, "GHOZTTY_STACK_ORDER")) |s| blk: {
        defer std.heap.page_allocator.free(s);
        break :blk std.mem.eql(u8, s, "legacy");
    } else |_| false;
    S.v = v;
    return v;
}

/// Ask each terminal folding into its strip for its last frame (T2457), so
/// the glide can carry the card as one picture - the frame cut by the
/// narrowing card and faded out over the tween - instead of the live pane
/// under a face on its own clock. A card that is no longer folding (a fold
/// turned back mid-glide) goes back to being its live pane.
fn armGlideSnaps(self: *Window, tree: SplitTree(PaneView)) void {
    const slide = if (self.stack_slide) |*s| s else return;
    const parent = self.hwnd orelse return;
    var it = tree.iterator();
    while (it.next()) |entry| {
        const view = entry.view;
        const id = pane_stack_grid.viewId(view);
        // A pane opening out of its strip (T2458; a viewer since T2635)
        // carries the frame it draws at its new size: placed there hidden by
        // `placeGrid`, asked for that frame by `paintStripFace` once it
        // stands at that size.
        if (slide.unfolding(id) and view.opensCarried()) {
            if (!view.glide_unfold) {
                view.glide_unfold = true;
                view.glide_snap_want = null;
                view.glide_landed = false;
            }
            if (view.glide_snap == .none) view.glide_snap = .waiting;
            continue;
        }
        if (view.glide_unfold) {
            // An opening turned back: its frame is the wrong size for a fold.
            if (view.surface()) |s| s.carried_hidden = false;
            view.glide_unfold = false;
            view.glide_snap_want = null;
            view.glide_snap = .none;
        }
        if (!slide.folding(id)) {
            view.glide_snap = .none;
            continue;
        }
        if (view.glide_snap != .none) continue;
        // The live arm of comp-glide-hold-onscreen.ps1 (T2822): the fold
        // never carries a frame, so its face is blended over the live pane.
        if (chrome_comp.debugKnob("GHOZTTY_DEBUG_GLIDE_LIVE_FACE")) continue;
        const h = view.hwnd() orelse continue;
        if (w32.GetWindowLongW(h, w32.GWL_STYLE) & w32.WS_VISIBLE_STYLE == 0) continue;
        const at = childClientRect(parent, h) orelse continue;
        if (at.width() <= 0 or at.height() <= 0) continue;
        if (view.glideSnapRequest(@intCast(at.width()), @intCast(at.height()))) view.glide_snap = .waiting;
    }
}

/// Ask an opening card's pane (T2458) for the frame it draws at the size it
/// now stands at, `at`, once per size: first when `placeGrid` has just put it
/// there hidden, again only if a drag re-sizes it mid-glide. The resize count
/// it starts from is the one the oracle holds at 0.
pub fn askOpeningFrame(view: *PaneView, at: pane_stack_grid.PxRect) void {
    const w = at.width();
    const h = at.height();
    if (w <= 0 or h <= 0) return;
    if (view.glide_snap_want) |want| if (want.w == w and want.h == h) return;
    if (!view.glideSnapRequestExact(@intCast(w), @intCast(h))) return;
    if (view.glide_snap_want == null) view.glide_resizes_at = view.resizeCount();
    view.glide_snap_want = .{ .w = w, .h = h };
}

/// Where the slide under way has card `id`'s pane drawn right now, or null when
/// it is not sliding: it sits at its slot.
pub fn stackSlideRect(self: *Window, id: pane_stack_grid.Id) ?pane_stack_grid.PxRect {
    if (self.stack_slide) |*s| return s.rect(id);
    return null;
}

/// The card that card `id` shows right now: where its pane is, at the size it
/// slides to (`pane_stack_slide.cardOf`). Null when it is not sliding.
pub fn stackSlideCardRect(self: *Window, id: pane_stack_grid.Id) ?pane_stack_grid.PxRect {
    if (self.stack_slide) |*s| return s.cardRect(id);
    return null;
}

/// Start the glide's clock, or leave it running (T2268): a glide resting under
/// a drag starts again from now, so the time it rested is not one long frame.
fn runStackSlide(self: *Window) void {
    if (self.stack_slide_last != null) return;
    self.stack_slide_last = std.time.Instant.now() catch {
        self.endStackSlide();
        return;
    };
    self.stack_slide_fresh = true;
    self.glide_stall_due = !glideStallAtUnfold();
    self.glide_unfold_stalled = false;
    // T3987: the split's CPU column needs the cycle rate; measured here, at
    // arm, so no tick's cost carries the calibration spin.
    if (self.drag_perf_on) stall_probe.ensureCalibrated();
    if (self.hwnd) |h| _ = FrameClock.arm(h, STACK_SLIDE_TIMER_ID, STACK_SLIDE_TICK_MS);
    // T2480: when the glide was declared, on the clock the film's frames
    // carry (QPC), so glide-start-latency can split click-to-first-motion
    // into the click's pass, the wait for the first tick, and the compose.
    var q: i64 = 0;
    _ = w32.QueryPerformanceCounter(&q);
    log.debug("stack glide armed qpc={d}", .{q});
}

/// `GHOZTTY_DEBUG_GLIDE_STALL_AT=unfold` (debug builds, T2779): the
/// `GHOZTTY_DEBUG_GLIDE_STALL_MS` stall lands not after a glide's first
/// tick but after the tick on which an opening card's carried content is
/// well in (`paintStripFace`) - the unfold arm of
/// comp-glide-hold-onscreen.ps1, which has to see that content on film
/// before the stall to tell a declared unfold from a stepped one.
pub fn glideStallAtUnfold() bool {
    if (comptime builtin.mode != .Debug) return false;
    const S = struct {
        var v: ?bool = null;
    };
    if (S.v) |v| return v;
    const v = if (std.process.getEnvVarOwned(std.heap.page_allocator, "GHOZTTY_DEBUG_GLIDE_STALL_AT")) |raw| blk: {
        defer std.heap.page_allocator.free(raw);
        break :blk std.mem.eql(u8, std.mem.trim(u8, raw, " \t\r\n"), "unfold");
    } else |_| false;
    S.v = v;
    return v;
}

/// The glide's debug stall, if this tick owes it - always at the END of a
/// tick (T2855): a busy thread lands between frames, never between the grid's
/// commit and the sidebar column's declaration in one frame. Before T2855 it
/// sat mid-tick, so the column was declared only after the stall and the film
/// read a column frozen beside a gliding grid that no real hitch produces.
fn glideStallIfDue(self: *Window) void {
    if (!self.glide_stall_due) return;
    self.glide_stall_due = false;
    glideDebugStall();
}

/// `GHOZTTY_DEBUG_GLIDE_STALL_MS=<n>` (debug builds, T2572): block the
/// window's thread for n ms once a glide's first frame is up - the on-screen
/// oracle's stand-in for a busy UI thread (the
/// `GHOZTTY_DEBUG_BELL_FADE_STALL_MS` shape). A glide the compositor runs
/// moves on through it; one stepped from here freezes.
fn glideDebugStall() void {
    if (comptime builtin.mode != .Debug) return;
    const raw = std.process.getEnvVarOwned(std.heap.page_allocator, "GHOZTTY_DEBUG_GLIDE_STALL_MS") catch return;
    defer std.heap.page_allocator.free(raw);
    const ms = std.fmt.parseInt(u32, std.mem.trim(u8, raw, " \t\r\n"), 10) catch return;
    if (ms == 0) return;
    log.info("stack glide debug stall ms={d}", .{ms});
    std.Thread.sleep(@as(u64, @min(ms, 5000)) * std.time.ns_per_ms);
}

/// Stop the clock of a glide that has caught up under a drag (Mac: "caught up:
/// rest until the layout moves again"). The cards stay where they are - at
/// their slots - and the next layout the hand makes wakes it.
fn restStackSlide(self: *Window) void {
    self.stack_slide_last = null;
    self.glide_tick_prev = null;
    if (self.hwnd) |h| FrameClock.disarm(h, STACK_SLIDE_TIMER_ID);
}

/// The window's composition host, batching from here to its `flush`, when a
/// pane of the active tab is in its tree (T2571); null when no pane is, or a
/// batch is already open.
fn treeGlideBatch(self: *Window) ?*chrome_comp.Host {
    const h = if (self.chrome_host) |*host| host else return null;
    if (h.defer_commit or self.tab_count == 0) return null;
    var it = self.tab_trees[self.active_tab].iterator();
    while (it.next()) |entry| {
        const s = entry.view.surface() orelse continue;
        if (s.tree_visual == null) continue;
        h.beginBatch();
        return h;
    }
    return null;
}

/// The acceptance oracle for T2571, once per glide, from the pass that lands
/// it: how many times a pane's child window was moved for it (every moving
/// pane on every tick on the window path; once a pane, at the landing, in the
/// composition tree) and how many visual-only moves stood in for the rest.
pub fn reportGlideMoves(self: *Window) void {
    if (!self.glide_moves_report or self.stack_slide != null) return;
    log.debug("stack glide child moves={d} visual_moves={d} panes={d}", .{ self.glide_child_moves, self.glide_tree_moves, self.leafCount(self.active_tab) });
    if (self.glide_desk_mark) |m| log.info("stack glide desk composed={d} card_composed={d} area_permille={d} full_card_moves={d} wholes={d}", .{
        self.pane_desk.memo_misses -% m.misses,
        self.pane_desk.memo_card_misses -% m.card_misses,
        self.pane_desk.composed_permille -% m.permille,
        self.desk_full_moves -% m.full_moves,
        self.tree_wholes_up,
    });
    // T2828's oracle (comp-glide-hold-onscreen.ps1 .21): how many of the
    // glide's ticks ran the layout pass, and how many only stepped it.
    log.info("stack glide landing timer laid={d} quiet={d}", .{ self.glide_laid_ticks, self.glide_quiet_ticks });
    self.glide_desk_mark = null;
    self.glide_moves_report = false;
    self.glide_child_moves = 0;
    self.glide_tree_moves = 0;
    self.glide_laid_ticks = 0;
    self.glide_quiet_ticks = 0;
}

/// A landed glide's mean tick, split by phase, with the UI thread's own CPU
/// (T3987): `frame-clock.ps1` G2 prints it beside the stack row, so a lit
/// run that reads the tick over the frame also names the phase and whether
/// the time was work or a wait. Info, like the glide lines above: only
/// `GHOZTTY_PERF` gets here. The split starts over either way.
fn reportGlideSplit(self: *Window) void {
    const s = self.glide_split;
    self.glide_split.reset();
    if (!self.drag_perf_on or s.ticks == 0) return;
    log.info("stack glide split ticks={d} cost_mean_us={d} cpu_mean_us={d} offcpu_mean_us={d} " ++
        "step_us={d} place_us={d} paint_us={d} cards_us={d} overlay_us={d} wait_us={d} flush_us={d} side_us={d} rest_us={d} " ++
        "top={s} period_us={d}", .{
        s.ticks,
        s.meanCostUs(),
        s.meanCpuUs(),
        s.meanOffCpuUs(),
        s.mean(.step),
        s.mean(.place),
        s.mean(.paint),
        s.mean(.cards),
        s.mean(.overlay),
        s.mean(.wait),
        s.mean(.flush),
        s.mean(.side),
        s.mean(.rest),
        @tagName(s.top()),
        FrameClock.periodNs() / std.time.ns_per_us,
    });
}

/// The desk's compose counters as a stack glide starts (T2793); a glide that
/// takes over one under way keeps the first one's.
fn markGlideDesk(self: *Window) void {
    if (self.stack_slide != null and self.glide_desk_mark != null) return;
    self.glide_desk_mark = .{ .misses = self.pane_desk.memo_misses, .card_misses = self.pane_desk.memo_card_misses, .permille = self.pane_desk.composed_permille, .full_moves = self.desk_full_moves };
}

/// Give back the snapshot pixels of every pane in `tab` that nothing reads
/// any more (T3001): not while the tab is in hero mode (its carousel paints
/// them), not a pane whose glide still carries its frame, not the pane a
/// drag is carrying (its ghost may be waiting on one). At pane size the
/// landing buffer and the DIB are two full copies of the pane, kept until the
/// pane closed before this.
pub fn releaseIdleSnapshots(self: *Window, tab: usize) void {
    if (tab >= self.tab_count or self.tab_hero_active[tab]) return;
    var it = self.tab_trees[tab].iterator();
    while (it.next()) |entry| {
        const v = entry.view;
        if (v.glide_snap != .none) continue;
        if (self.rearrange_drag) |d| if (d.view == v) continue;
        v.releaseSnapshot();
    }
}

/// While a motion carries panes through the window tree, a viewer whose page
/// and address band are both composition visuals has its host window faded
/// to alpha 1 (T4074): DWM sometimes shows the host's window-tree move a
/// compose before the commit that moves the visuals, and the host's own band
/// then shows a step ahead of the page. Put back when the motion ends.
/// `GHOZTTY_VIEWER_DRAG_FADE=0` opts out. Every tab, so a pane is never left
/// faded behind a tab switch. Callers go through `syncViewerDragFade`.
fn fadeViewerHosts(self: *Window, on: bool) void {
    if (on and !viewer_comp.dragFadeEnabled()) return;
    for (0..self.tab_count) |tab| {
        var it = self.tab_trees[tab].iterator();
        while (it.next()) |entry| {
            const v = entry.view.viewer() orelse continue;
            if (on and tab != self.active_tab) continue;
            v.setDragFade(on);
        }
    }
}

/// The motions that move a viewer's host through the window tree (T4345):
/// a divider drag (T4074), the pane sidebar's edge drag, and a stack glide
/// (a fold, an unfold, the grid gliding for the sidebar column). The host
/// stays faded while ANY of them runs - a glide that outlives the divider
/// drag that started it keeps it faded until it lands - and is shown again
/// once none does. Each begin and end asks; a repeat is a no-op per viewer.
fn viewerDragFadeWanted(self: *const Window) bool {
    return self.dragging_split or self.sidebar_edge_dragging or self.stack_slide != null;
}

pub fn syncViewerDragFade(self: *Window) void {
    self.fadeViewerHosts(self.viewerDragFadeWanted());
}

fn endStackSlide(self: *Window) void {
    self.restStackSlide();
    // The pass that lands it reports what the glide moved (T2571).
    const was_sliding = self.stack_slide != null;
    if (was_sliding) self.glide_moves_report = true;
    self.stack_slide = null;
    if (was_sliding) self.syncViewerDragFade();
    self.stack_slide_column_t0 = null;
    self.releaseColumnCommitHold();
    // Ended from inside a tick, the tick reports once its own cost is in.
    if (was_sliding and !self.glide_in_tick) self.reportGlideSplit();
    if (comptime builtin.mode == .Debug) {
        if (was_sliding) self.logShownStrips("settled");
    }
    // The ring's lines go out once nothing is moving any more (T2485 D17).
    if (!self.dragging_split) flushStackTrace();
    // Every card is a live pane again (T2457), and one that opened says how
    // often it was resized on the way once it is placed (T2458).
    for (0..self.tab_count) |tab| {
        var it = self.tab_trees[tab].iterator();
        while (it.next()) |entry| {
            const v = entry.view;
            if (v.glide_unfold and v.glide_snap_want != null) v.glide_landed = true;
            if (v.surface()) |s| s.carried_hidden = false;
            v.glide_snap = .none;
            v.glide_unfold = false;
            v.glide_snap_want = null;
        }
        // The frames the glide carried are drawn for the last time (T3001).
        self.releaseIdleSnapshots(tab);
    }
    // A sidebar card following this glide lands with it (T2406).
    if (self.stack_slide_column) {
        self.stack_slide_column = false;
        if (self.sidebar) |sb| sb.gridStepped();
    }
    // The glide a divider drag left settling has landed: the regions the
    // drag held are cut now (T2874), not on each settling tick.
    if (!self.dragging_split and !self.divider_drag_ending) self.releaseDragRegions();
}

/// How far the grid's leading edge is drawn from its place while it glides
/// for the pane sidebar's collapse or expand (T2406, Mac 7e2d0a9da
/// `PaneStageView.leadingLag`), for the sidebar's card to follow; null when
/// no such glide is under way, and the card eases on its own clock.
pub fn paneSidebarFollowLag(self: *const Window) ?i32 {
    if (!self.stack_slide_column) return null;
    const s = if (self.stack_slide) |*v| v else return null;
    return s.leadingLag();
}

/// Hand the pane sidebar's column glide to the compositor whole (T2827):
/// the column window `sb_hwnd` is drawn, for the rest of the grid glide it
/// follows, by one visual in the window's face layer - `band` (the frame it
/// left, over the desk where that frame does not reach) with `content` (the
/// frame it goes to, likewise) over it at a strength running from
/// `from_opacity` to 1, both `band.w` x `band.h` and never moved, cut at the
/// column's right edge, which runs from `w0` to `to_w` on the grid glide's
/// follower. That is `PaneSidebar.paintColumn`'s crossfade by how far the
/// card is between its widths, played by the compositor: the edge goes
/// where the grid's leading card goes (both on the same follower over the
/// same distance, declared in the same tick), so the gutter between them
/// holds through a busy window thread instead of opening and closing. The
/// cut is `edge_inset` inside the column's edge - where the card's edge is,
/// the column's trailing margin past it (T2872) - and the narrower picture's
/// card reaches the whole picture, so the cut IS the card's edge. The
/// face layer is over every child window, so the column window under it is
/// placed once (`PaneSidebar.gridStepped`) and its pixels are not seen
/// until the landing drops this. False - the column is stepped as before -
/// off the composition tree, under `GHOZTTY_GLIDE_DECLARE=0`, under a test's
/// forced slow frames, or when the host cannot take it.
///
/// `motion` is the curve the edge and the strength run on (T2856): the grid
/// glide's follower (`.follow`), or - a column with no grid glide to follow -
/// its own ease (`.ease`, `PaneSidebar`'s clock: `w0`/`from_opacity` are the
/// glide's start, and what is declared is the part of the curve left
/// `elapsed_ms` into it, so the compositor picks it up where the clock has it).
pub fn declareSidebarColumn(self: *Window, sb_hwnd: w32.HWND, band: chrome_comp.FacePic, content: chrome_comp.FacePic, w0: i32, to_w: i32, edge_inset: i32, from_opacity: f32, motion: SidebarColumnMotion) bool {
    if (!faceCompWanted() or !glideDeclareOn() or !sidebarColumnDeclareOn() or self.stack_slide_dt_ms != null) return false;
    if (w0 == to_w) return false;
    const host = if (self.chrome_host) |*h| h else return false;
    if (!host.faceAvailable()) return false;
    const parent = self.hwnd orelse return false;
    if (band.w < @max(w0, to_w) or content.w != band.w or content.h != band.h or band.h <= 0) return false;
    var wr: w32.RECT = undefined;
    if (w32.GetWindowRect(sb_hwnd, &wr) == 0) return false;
    var o: w32.POINT = .{ .x = wr.left, .y = wr.top };
    if (w32.ScreenToClient(parent, &o) == 0) return false;
    const ox: f32 = @floatFromInt(o.x);
    const oy: f32 = @floatFromInt(o.y);
    const bottom = oy + @as(f32, @floatFromInt(band.h));
    const from: comp_tree.FacePose = .{
        .clip = .{ .left = ox, .top = oy, .right = ox + @as(f32, @floatFromInt(w0 - edge_inset)), .bottom = bottom },
        .content_x = ox,
        .content_y = oy,
        .opacity = std.math.clamp(from_opacity, 0, 1),
    };
    var to = from;
    to.clip.right = ox + @as(f32, @floatFromInt(to_w - edge_inset));
    to.opacity = 1;
    var segs: [comp_overlay.follower_segments]comp_overlay.Cubic = undefined;
    var curve: []const comp_overlay.Cubic = &segs;
    var span_s: f64 = 0;
    switch (motion) {
        .follow => |joined| {
            if (!self.stack_slide_column) return false;
            const slide = if (self.stack_slide) |*s| s else return false;
            const dist = comp_tree.FacePose.distance(from, to);
            var whole: [comp_overlay.follower_segments]comp_overlay.Cubic = undefined;
            const whole_s = comp_overlay.fitFollower(dist, slide.tau_ms / 1000.0, pane_stack_slide.snap_px, &whole);
            // Joined into the grid's follower where its leading card started
            // it (T2872): `from` is the glide's start, and the part already
            // run - up to now, after the pictures were made - is cut off.
            const elapsed_s: f64 = if (joined) |t0| blk: {
                const now = std.time.Instant.now() catch break :blk 0;
                break :blk @as(f64, @floatFromInt(now.since(t0))) / std.time.ns_per_s;
            } else 0;
            curve = comp_overlay.tailOf(&whole, elapsed_s, &segs);
            span_s = whole_s - elapsed_s;
        },
        .ease => |e| {
            const left = sidebar_transition.easeTail(e.ms, e.elapsed_ms, &segs);
            curve = left.curve;
            span_s = left.span_s;
        },
    }
    if (span_s <= 0 or curve.len == 0) return false;
    // T2480/T2872: stamp the commit that carries the column's path up, on the
    // film's clock, beside the grid's.
    chrome_comp.stamp_next_commit = true;
    host.faceDeclare(&self.sidebar_face, .{
        .band = band,
        .band_x = o.x,
        .band_y = o.y,
        .name = null,
        .content = content,
        .from = from,
        .to = to,
        .curve = curve,
        .span_s = span_s,
    }) catch |err| {
        const f = chrome_comp.Host.lastFailure();
        log.warn("pane sidebar column declare failed ({}) at {s}: hr=0x{x:0>8}; the column is stepped", .{ err, f.stage, chrome_comp.hex(f.hr) });
        host.faceDrop(&self.sidebar_face);
        return false;
    };
    // The acceptance oracle (pane-sidebar-glide.ps1 -Tree) reads this.
    log.info("pane sidebar column declared from={d} to={d} at={d},{d} h={d} opacity={d:.3}->1 span_ms={d:.0} motion={s}", .{ w0, to_w, o.x, o.y, band.h, from.opacity, span_s * 1000, @tagName(motion) });
    return true;
}

/// What a declared sidebar column glide runs on (T2856,
/// `declareSidebarColumn`).
pub const SidebarColumnMotion = union(enum) {
    /// The grid glide's follower, on its time constant, joined where the
    /// grid's leading card started it at this instant (T2872; null: from
    /// now).
    follow: ?std.time.Instant,
    /// Its own ease, `ms` long, `elapsed_ms` of it already run.
    ease: struct { ms: u64, elapsed_ms: u64 },
};

/// Let go of the commits held for the sidebar column's declaration (T2872,
/// `column_commit_hold`): the leading card's path and the column's go up
/// together now. A no-op with none held, so every way out may call it.
pub fn releaseColumnCommitHold(self: *Window) void {
    if (!self.column_commit_hold) return;
    self.column_commit_hold = false;
    if (self.chrome_host) |*h| h.releaseHold() catch |err| {
        log.warn("sidebar column commit hold release failed ({})", .{err});
    };
}

/// Whether the leading pane's commit is being held for the sidebar column's
/// declaration (T2872): declared now, the column goes up in that same commit,
/// so its follower starts with the grid's - from the glide's start, nothing
/// to join.
pub fn columnCommitHeld(self: *const Window) bool {
    return self.column_commit_hold;
}

/// When the grid glide the sidebar column follows started on the compositor
/// (T2872, `stack_slide_column_t0`): a followed column declared from the
/// glide's start width joins its follower this far in. Null with no such
/// glide, or none of its panes declared.
pub fn paneSidebarFollowT0(self: *const Window) ?std.time.Instant {
    if (!self.stack_slide_column) return null;
    return self.stack_slide_column_t0;
}

/// The time constant of the grid glide the sidebar column follows, in
/// seconds (T2856): what a followed declaration's follower runs on, so the
/// column can say where the compositor has its edge when its landing moves.
/// Null with no such glide.
pub fn paneSidebarFollowTauS(self: *const Window) ?f64 {
    if (!self.stack_slide_column) return null;
    const s = if (self.stack_slide) |*v| v else return null;
    return s.tau_ms / 1000.0;
}

var sidebar_column_declare_state: ?bool = null;

/// `GHOZTTY_SIDEBAR_COLUMN_DECLARE=0` (T2855) steps the sidebar column from
/// the window's thread while the grid beside it stays declared - the T2827
/// regression on its own, and the negative control of the on-screen gutter
/// film (comp-glide-hold-onscreen.ps1 `-Arms sidebar -NoColumnDeclare`).
/// `GHOZTTY_GLIDE_DECLARE=0` cannot be that control: it steps both, and two
/// shapes frozen together hold their gutter.
fn sidebarColumnDeclareOn() bool {
    if (sidebar_column_declare_state) |v| return v;
    var buf: [8]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const raw = std.process.getEnvVarOwned(fba.allocator(), "GHOZTTY_SIDEBAR_COLUMN_DECLARE") catch null;
    const v = if (raw) |s| !std.mem.eql(u8, s, "0") else true;
    sidebar_column_declare_state = v;
    return v;
}

/// Take the sidebar column's declared glide (T2827) off the compositor, if
/// one is up. Commits.
pub fn dropSidebarColumn(self: *Window) void {
    if (!self.sidebar_face.live()) return;
    if (self.chrome_host) |*h| h.faceDrop(&self.sidebar_face) else chrome_comp.Host.releaseFace(&self.sidebar_face);
}

/// Hold or release every terminal's grid for the drag under way (T2459,
/// `drag_hold.zig`). `acquire_only` is the top of a layout pass, before its
/// batch sizes anything: there a pass only takes holds, so the size it gives
/// a pane lands while still held and the pass's end releases it - the
/// motion's last size is applied once, not once before the pass and again
/// after it.
pub fn syncDragHolds(self: *Window, comptime acquire_only: bool) void {
    const gesturing = self.holdGesturing();
    const glide_resizing = if (self.stack_slide) |*s| s.resize else false;
    if (!gesturing and !glide_resizing) self.drag_hold_quiet = false;
    const want = drag_hold.wanted(.{
        .gesturing = gesturing,
        .glide_resizing = glide_resizing,
        .quiet = self.drag_hold_quiet,
        .disabled = self.drag_hold_off,
    });
    if (acquire_only and !want) return;
    var held: u32 = 0;
    var released: u32 = 0;
    for (0..self.tab_count) |tab| {
        var it = self.tab_trees[tab].iterator();
        while (it.next()) |entry| {
            const s = entry.view.surface() orelse continue;
            const on = drag_hold.holds(want, tab == self.active_tab, entry.view.glide_unfold);
            if (s.resize_held == on or (acquire_only and !on)) continue;
            s.setResizeHold(on);
            if (on) held += 1 else released += 1;
        }
    }
    // The acceptance oracle (stack-drag-hold.ps1).
    if (held + released > 0) log.debug("drag hold held={d} released={d}", .{ held, released });
}

/// A hand reshaping the panes: a divider or grip drag (T2459), the
/// window's edge in the held arm (T2623), or the pane sidebar's edge (T4298).
fn holdGesturing(self: *const Window) bool {
    return self.stackGesturing() or self.edge_sizing or self.sidebar_edge_dragging;
}

/// A step of an edge drag that sizes the window (T2623), before its
/// pre-layout sizes any pane: the terminals hold, and the rest clock starts
/// over - so the grid takes a size once per rest and once at release.
fn noteEdgeMotion(self: *Window, wp: *const w32.WINDOWPOS) void {
    if (!self.in_size_loop or wp.flags & resize_prelayout.swp_nosize != 0) return;
    if (!resize_content.edgeHolds(Surface.contentMode(), true)) return;
    self.edge_sizing = true;
    self.noteDragMotion();
}

/// A divider or grip drag moved (T2459): the terminals hold again, and the
/// rest clock starts over.
pub fn noteDragMotion(self: *Window) void {
    self.drag_hold_quiet = false;
    if (self.hwnd) |h| _ = w32.SetTimer(h, DRAG_QUIET_TIMER_ID, drag_hold.quiet_ms, null);
}

/// The hand has rested (T2459): once any glide has caught up, the terminals
/// take the size the layout has them at. After the drag the same clock is the
/// sweep that makes sure nothing is left held: it runs until nothing is live.
fn dragQuietTick(self: *Window) void {
    const gesturing = self.holdGesturing();
    const glide_resizing = if (self.stack_slide) |*s| s.resize else false;
    const glide_moving = if (self.stack_slide) |*s| self.stack_slide_last != null and !s.settled() else false;
    if (gesturing and !drag_hold.quietReleases(gesturing, glide_moving)) return;
    if (!gesturing and glide_resizing) return;
    if (self.hwnd) |h| _ = w32.KillTimer(h, DRAG_QUIET_TIMER_ID);
    if (gesturing) self.drag_hold_quiet = true;
    self.syncDragHolds(false);
}

/// A drag let go (T2268; Mac `onGestureEnd`): a glide resting under it is
/// over, and one still catching up runs on and ends when it does.
fn stackDragEnded(self: *Window) void {
    const s = &(self.stack_slide orelse return);
    if (!s.settled()) return self.runStackSlide();
    self.endStackSlide();
    // A tree pane the glide moved without its window (T2571) has its window
    // placed now, whether or not the drag's end lays out.
    if (self.treeGlideUnlanded()) self.layoutSplitsLive();
}

var landing_timer_state: ?bool = null;

/// Whether a glide's ticks may skip the live layout pass once everything on
/// the move is declared (T2828): the composition pane tree with declared
/// glides and no forced slow frames. `GHOZTTY_GLIDE_LANDING_TIMER=0` lays out
/// on every tick again - the A/B and the negative control of
/// comp-glide-hold-onscreen.ps1's .21.
fn landingTimerOn(self: *const Window) bool {
    if (!faceCompWanted() or !glideDeclareOn() or !glideTreeOn()) return false;
    if (self.stack_slide_dt_ms != null or self.chrome_host == null) return false;
    if (landing_timer_state) |v| return v;
    var buf: [8]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const raw = std.process.getEnvVarOwned(fba.allocator(), "GHOZTTY_GLIDE_LANDING_TIMER") catch null;
    const v = if (raw) |r| !std.mem.eql(u8, r, "0") else true;
    landing_timer_state = v;
    return v;
}

/// Whether everything glide `s` still moves is on the compositor (T2828):
/// every card on its way with its pane's path declared (or its pane hidden
/// under a face) and, going into or out of its strip, its face declared;
/// every moving strip on its declared face; the sidebar column it carries
/// declared; and no carried frame still on its way from a renderer, whose
/// landing declares a face again. One card or strip stepped from frames is
/// enough to keep the layout pass on every tick.
fn glideAllDeclared(self: *Window, s: *const pane_stack_slide.Slide) bool {
    if (self.stack_slide_column) {
        const sb = self.sidebar orelse return false;
        if (!sb.columnDeclared()) return false;
    }
    for (s.items()) |c| {
        if (s.rect(c.id) == null) continue;
        const view: *PaneView = @ptrFromInt(c.id);
        if (view.glide_snap == .waiting) return false;
        const sf = view.surface() orelse return false;
        if (sf.tree_visual == null) return false;
        const h = view.hwnd() orelse return false;
        const shown = w32.GetWindowLongW(h, w32.GWL_STYLE) & w32.WS_VISIBLE_STYLE != 0;
        if (shown and sf.tree_glide_decl == null) return false;
        if (c.strip != null) {
            const f = view.strip_face orelse return false;
            const d = f.decl orelse return false;
            // A frame landed since the face was declared - an opening card's
            // band-only face, or a fold's frame replaced: the pass declares
            // it again with the frame it carries now.
            if (view.glide_snap == .ready and !d.live) {
                const fr = view.glideFrame();
                const now_id: ?strip_face.FaceDecl.ContentId = if (fr) |x| .{ .ptr = @intFromPtr(x.pixels.ptr), .w = x.w, .h = x.h } else null;
                if (!strip_face.FaceDecl.ContentId.eql(now_id, d.content)) return false;
            }
        } else if (!shown) return false;
    }
    for (s.stripItems()) |g| {
        if (s.movingStrip(g.id) == null) continue;
        const view: *PaneView = @ptrFromInt(g.id);
        const f = view.strip_face orelse return false;
        if (f.decl == null or f.still == null) return false;
    }
    return true;
}

/// One frame of the glide: every card eased toward its slot by the time since
/// the last (Mac `PaneStageView.stepGlide`). Once every card has caught up the
/// glide ends and lays every card out at its slot - which is where a card that
/// changes size takes its new size, once - unless a drag is still under way,
/// when it rests instead until the hand moves the layout again.
fn stackSlideTick(self: *Window) void {
    self.releaseColumnCommitHold();
    const s = if (self.stack_slide) |*sl| sl else {
        self.restStackSlide();
        return;
    };
    const now = std.time.Instant.now() catch {
        self.endStackSlide();
        self.layoutSplits();
        return;
    };
    var dt: f64 = if (self.stack_slide_last) |last|
        @as(f64, @floatFromInt(now.since(last))) / std.time.ns_per_ms
    else
        0;
    if (self.stack_slide_fresh) {
        self.stack_slide_fresh = false;
        const period_ms = @as(f64, @floatFromInt(FrameClock.periodNs())) / std.time.ns_per_ms;
        dt = frame_clock.firstFrame(dt, period_ms);
        var q: i64 = 0;
        _ = w32.QueryPerformanceCounter(&q);
        log.debug("stack glide first tick qpc={d} period_us={d}", .{ q, FrameClock.periodNs() / std.time.ns_per_us });
    }
    self.stack_slide_last = now;
    // T2952: the tick's own CPU, its window blits and DWM's composes, for
    // the `stack trace stall` line below.
    if (stackTraceOn()) stall_probe.tickBegin();
    defer stall_probe.armed = false;
    // A test's slow frames (T2442, stack-fold-slide.ps1 -SlowFrames): the
    // frame time the user's window had under a drag, on a box whose own
    // frames are quick.
    if (self.stack_slide_dt_ms) |ms| dt = ms;
    // T2448: time this tick, and its distance from the last one, for the
    // glide line `reportGlideCost` writes when the drag ends.
    const gap_us: ?u64 = if (self.glide_tick_prev) |p| now.since(p) / std.time.ns_per_us else null;
    self.glide_tick_prev = now;
    // T2455: what the UI thread did since the last tick ended, and whether
    // this tick composes the whole desk - so the widest gap names its owner.
    const between = self.glideBetween();
    const misses0 = self.pane_desk.memo_misses;
    const partial0 = self.pane_desk.memo_partial;
    var step_us: u64 = 0;
    var flush_us: u64 = 0;
    var side_us: u64 = 0;
    // A quiet tick (T2828) ran no layout pass: the pass's parts below hold
    // the last laid tick's, so they read as nothing on this one.
    var laid = true;
    const cycles0: u64 = if (self.drag_perf_on) stall_probe.threadCycles() else 0;
    self.glide_in_tick = true;
    // Registered first, so it runs after the split's `add` below: the tick
    // that lands the glide is in the glide's split.
    defer {
        self.glide_in_tick = false;
        if (self.stack_slide == null) self.reportGlideSplit();
    }
    defer if (self.drag_perf_on) {
        const cost_us = if (std.time.Instant.now()) |e| e.since(now) / std.time.ns_per_us else |_| 0;
        // T3987: a laid tick's parts into the glide's split; a quiet one
        // (T2828) ran no pass and would only dilute the means.
        if (laid) self.glide_split.add(cost_us, stall_probe.cyclesToUs(stall_probe.threadCycles() -% cycles0), .{
            .step_us = step_us,
            .wait_us = self.frame_wait_last_us,
            .place_us = self.frame_place_us,
            .paint_us = self.frame_paint_us,
            .cards_us = self.frame_cards_us,
            .overlay_us = self.frame_overlay_us,
            .flush_us = flush_us,
            .side_us = side_us,
        });
        const vc = ViewerPane.sync_cost;
        const full = (self.pane_desk.memo_misses -% misses0) > (self.pane_desk.memo_partial -% partial0);
        self.glide_stats.record(
            .{
                .cost_us = cost_us,
                .viewer_us = if (laid and vc.count > 0) vc.total_ns / std.time.ns_per_us else null,
                .desk_full = full,
                .parts = if (laid) .{
                    .step_us = step_us,
                    .layout_us = self.frame_layout_us,
                    .resize_us = self.frame_resize_us,
                    .waits = @intCast(@min(self.frame_wait_count, std.math.maxInt(u32))),
                    .wait_us = self.frame_wait_last_us,
                    .place_us = self.frame_place_us,
                    .paint_us = self.frame_paint_us,
                    .cards_us = self.frame_cards_us,
                    .overlay_us = self.frame_overlay_us,
                    .flush_us = flush_us,
                } else .{
                    .step_us = step_us,
                    .layout_us = 0,
                    .resize_us = 0,
                    .waits = 0,
                    .wait_us = 0,
                    .place_us = 0,
                    .paint_us = 0,
                    .cards_us = 0,
                    .overlay_us = 0,
                    .flush_us = 0,
                },
            },
            gap_us,
            FrameClock.periodNs() / std.time.ns_per_us,
            between,
        );
        self.glide_between_mark = self.glideMark();
    };
    const step_t = if (self.drag_perf_on) std.time.Instant.now() catch null else null;
    const caught0 = s.caughtUp();
    const done = s.step(dt);
    if (step_t) |t0| step_us = if (std.time.Instant.now()) |e| e.since(t0) / std.time.ns_per_us else |_| 0;
    // The landing timer (T2828): with everything on the move declared to the
    // compositor, a tick that lands nothing has nothing for the layout pass
    // to place or paint - it only keeps the glide's model in step, for the
    // landing and for a retarget to start from.
    const quiet = glide_landing_timer.quiet(.{
        .enabled = self.landingTimerOn(),
        .done = done,
        .gesturing = self.stackGesturing(),
        .resizing = s.resize,
        .layout_pending = self.drag_layout_pending,
        .caught_before = caught0,
        .caught_after = s.caughtUp(),
        .all_declared = self.glideAllDeclared(s),
    });
    // The acceptance oracle (pane-sidebar-glide.ps1, T2417): a strip that
    // stays a strip moves through the glide rather than jumping.
    for (s.stripItems()) |sg| if (s.movingStrip(sg.id)) |m| {
        log.debug("stack strip glide left={d} top={d} right={d} bottom={d}", .{ m.left, m.top, m.right, m.bottom });
    };
    if (comptime builtin.mode == .Debug) self.logShownStrips("glide");
    const end_t = if (done and self.drag_perf_on) std.time.Instant.now() catch null else null;
    if (done) {
        if (self.stackGesturing()) self.restStackSlide() else self.endStackSlide();
    }
    const end_us: u64 = if (end_t) |t0| (if (std.time.Instant.now()) |e| e.since(t0) / std.time.ns_per_us else |_| 0) else 0;
    if (quiet) {
        laid = false;
        self.glide_quiet_ticks += 1;
        // The sidebar's declared column only steps its model (T2827).
        if (self.stack_slide_column) {
            if (self.sidebar) |sb| sb.gridStepped();
        }
        self.glideStallIfDue();
        return;
    }
    self.glide_laid_ticks += 1;
    self.drag_layout_pending = false;
    // Watched (T2359): the tick that lands a sidebar glide resizes each card
    // to its slot, and a glide under a drag resizes on every tick - each pane
    // waits for its frame at the new size. A tick that only moves cards
    // resizes nothing and waits for nothing.
    // In the composition tree the tick's pane moves, their card shapes and
    // the desk paint go up in one commit (T2571).
    const batch = self.treeGlideBatch();
    const live_t = if (self.drag_perf_on) std.time.Instant.now() catch null else null;
    self.layoutSplitsLive();
    const live_us: u64 = if (live_t) |t0| (if (std.time.Instant.now()) |e| e.since(t0) / std.time.ns_per_us else |_| 0) else 0;
    const flush_t = if (self.drag_perf_on and batch != null) std.time.Instant.now() catch null else null;
    if (batch) |h| h.flush() catch self.deskVisualFailed();
    if (flush_t) |t0| flush_us = if (std.time.Instant.now()) |e| e.since(t0) / std.time.ns_per_us else |_| 0;
    // The debug stall lands at the end of this tick (T2855), once the whole
    // frame is up - the sidebar column beside the grid included.
    defer self.glideStallIfDue();
    // T2485: where a glide frame's time goes, tick by tick, to set against
    // the captured frames (`stack trace batch` carries the same clock).
    if (stackTraceOn()) {
        const cost_us = if (std.time.Instant.now()) |e| e.since(now) / std.time.ns_per_us else |_| 0;
        // T2732: step, the glide's end, the whole layout pass and the flush
        // too, so a tick whose cost is not place + paint names where it went.
        stackTrace("stack trace tick gap_us={d} cost_us={d} step_us={d} end_us={d} live_us={d} flush_us={d} wait_us={d} waits={d} resizes={d} timeouts={d} resize_us={d} place_us={d} paint_us={d} cards_us={d} overlay_us={d}", .{
            gap_us orelse 0,
            cost_us,
            step_us,
            end_us,
            live_us,
            flush_us,
            self.frame_wait_last_us,
            self.frame_wait_count,
            self.frame_wait_resizes,
            self.frame_wait_timeouts,
            self.frame_resize_us,
            self.frame_place_us,
            self.frame_paint_us,
            self.frame_cards_us,
            self.frame_overlay_us,
        });
        // T2952: whether a slow tick ran or waited, which window blit it
        // waited in, and whether DWM was composing meanwhile.
        const st = stall_probe.tickEnd();
        stackTrace("stack trace stall cost_us={d} cpu_us={d} blits={d} blit_sum_us={d} blit_max_us={d} blit_max_cpu_us={d} kind={s} area={d} dwm_frames={d} dwm_gap_us={d} dwm_ids={d} dwm_age_us={d}", .{
            cost_us,            st.cpu_us,                    st.blits,         st.blit_sum_us, st.blit_max_us,
            st.blit_max_cpu_us, @tagName(st.blit_max_kind), st.blit_max_area, st.dwm_frames,  st.dwm_gap_us,
            st.dwm_ids,         st.dwm_age_us,
        });
        // T2953: the placement pass stretch by stretch, wall/cpu in us,
        // and the stretch that spent the most of it off the CPU.
        const ph = stall_probe.phases();
        const worst = stall_probe.worstOffCpu(&ph);
        stackTrace("stack trace place worst={s} off_us={d} plan={d}/{d} defer={d}/{d} end_defer={d}/{d} cut_batch={d}/{d} apply={d}/{d} viewers={d}/{d} faces={d}/{d} cut={d}/{d} clear={d}/{d}", .{
            @tagName(worst.phase), worst.off_us,
            ph[0].wall_us,         ph[0].cpu_us,
            ph[1].wall_us,         ph[1].cpu_us,
            ph[2].wall_us,         ph[2].cpu_us,
            ph[3].wall_us,         ph[3].cpu_us,
            ph[4].wall_us,         ph[4].cpu_us,
            ph[5].wall_us,         ph[5].cpu_us,
            ph[6].wall_us,         ph[6].cpu_us,
            ph[7].wall_us,         ph[7].cpu_us,
            ph[8].wall_us,         ph[8].cpu_us,
        });
    }
    // The sidebar's card follows the grid's edge in the same frame (T2406;
    // Mac `PaneStageView.didStep`), and its edge's gutter with it.
    if (self.stack_slide_column) {
        // T3992: its own part of the glide's split, not `rest`.
        const side_t = if (self.drag_perf_on) std.time.Instant.now() catch null else null;
        defer if (side_t) |t0| {
            side_us = if (std.time.Instant.now()) |e| e.since(t0) / std.time.ns_per_us else |_| 0;
        };
        if (self.sidebar) |sb| sb.gridStepped();
        self.refreshSidebarEdge();
    }
}

/// Mount every pane tab behind another (T4303, Mac `PaneGrid.slots` with
/// tabs): hidden, at its place's frame - the frame the tab on show there
/// has, under the same header - so it always holds the size it will be shown
/// at, and a switch moves no pixel and resizes no terminal. Unlike a stashed
/// pane it keeps its renderer, so the switch shows a frame at once.
pub fn placeTabs(self: *Window, tree: SplitTree(PaneView), grid: *const pane_stack_grid.Grid, hdwp: *?w32.HDWP) void {
    var it = tree.iterator();
    while (it.next()) |entry| {
        const view = entry.view;
        if (!pane_tabs.isInactive(view)) continue;
        const shown = pane_tabs.activeTab(tree, view);
        const p = grid.placement(pane_stack_grid.viewId(shown)) orelse continue;
        const rect = if (!p.is_tucked)
            p.rect
        else if (shown.stack_held) |s| pane_stack_slide.heldRect(p.rect, s) else p.rect;
        view.setVisible(false);
        if (view.hwnd()) |h| self.placeLeaf(hdwp, view, h, winRect(rect), false);
    }
}

/// Size every STASHED pane to the slot the full layout would give it, and
/// keep it hidden (T1827, main c6826b79a). A stashed terminal is still
/// running; told it was some placeholder size it would re-render its program
/// at that size, and again on restore. Sized as the full tree lays it out, it
/// already holds the size it will come back at. Falls back to the whole grid
/// when the full layout could not be made.
pub fn placeStashed(self: *Window, tree: SplitTree(PaneView), rect: w32.RECT, hdwp: *?w32.HDWP) void {
    var full = self.stackGridOf(.all);
    defer if (full) |*g| g.deinit();
    var it = tree.iterator();
    while (it.next()) |entry| {
        const view = entry.view;
        if (!pane_stash.isStashed(view)) continue;
        const slot = if (full) |*g|
            (if (g.placement(pane_stack_grid.viewId(view))) |p| winRect(p.rect) else rect)
        else
            rect;
        // Nothing reads a stashed pane's frame: it gives back its render
        // targets (T3104, Mac e15077861).
        view.hideReleasing();
        if (view.hwnd()) |h| self.placeLeaf(hdwp, view, h, slot, false);
    }
}

/// The user's `split-divider-color`, or the fallback derived from the
/// terminal background.
///
/// Public because EVERY divider in the window reads it (T250): the split
/// dividers below and the hero/carousel divider in `HeroCarousel.paint`. Two
/// call sites resolving the same config key separately is how the hero divider
/// ended up ignoring `split-divider-color` while the divider next to it
/// honored it. The contrast floor is NOT applied here — that is
/// `split_geometry.dividerPaint`'s job, against whichever background the
/// particular divider has to read against.
///
/// T581: the fallback is `split_geometry.fallbackColor(background)`, Mac's
/// formula, not a fixed gray. It is derived from the CONFIGURED terminal
/// background — the same input Mac's `splitDividerColor` reads — so both
/// dividers still get one answer even though the hero divider goes on to floor
/// it against its own band.
pub fn dividerConfiguredColor(self: *Window) color_math.Rgb {
    if (self.app.config.@"split-divider-color") |c| return .{ .r = c.r, .g = c.g, .b = c.b };
    const bg = self.app.config.background;
    return split_geometry.fallbackColor(.{ .r = bg.r, .g = bg.g, .b = bg.b });
}

/// The post-layout `GetDC` pass: the bands a layout can MOVE (see the call
/// site in `layoutSplits`). One painter so `paintAlphaCorrect` wraps both.
pub fn paintMovedBands(self: *Window, hdc: w32.HDC) void {
    // One grid for every band below (T2994).
    self.beginPaintGrid();
    defer self.endPaintGrid();
    // The desk and the headers over it go up in one commit (T2544), as a
    // paint's do.
    const host: ?*chrome_comp.Host = if (self.chrome_host) |*h| (if (h.defer_commit) null else h) else null;
    if (host) |h| h.beginBatch();
    defer if (host) |h| {
        if (self.hwnd) |w| resizeTrace("bands-flush", w);
        h.flush() catch self.deskVisualFailed();
        if (stackTraceOn()) _ = w32.QueryPerformanceCounter(&moved_band_stamps.flushed);
        if (self.hwnd) |w| resizeTrace("bands-flushed", w);
    };
    // The flat style's bands to its desk visual (T2545), strips included.
    const flat = self.flatPass(hdc, paintFlatBands, true);
    if (!flat) self.paintDividers(hdc);
    if (self.hwnd) |w| resizeTrace("bands-desk", w);
    if (stackTraceOn()) _ = w32.QueryPerformanceCounter(&moved_band_stamps.desk);
    // Same moved-band argument, one level in: a pane that just slid
    // takes its header band with it (T1530). On the compositor they paint
    // the desk's overlay, and the rest of it stays (T2544).
    if (self.overlayRoute())
        // The box is the bounds of every header the painter draws (T4388).
        self.overlayPass(hdc, self.rearrangeHeadersBox(), true, paintRearrangeHeaders)
    else if (!flat)
        // The flat desk drew them with its bands (T4427).
        self.paintRearrangeHeaders(hdc);
    if (stackTraceOn()) _ = w32.QueryPerformanceCounter(&moved_band_stamps.headers);
    // A strip moves with its stack, and a banner change re-lays the window
    // out, so the relabelled strip is painted here too (T2109).
    if (!flat) self.paintStackStrips(hdc);
    if (stackTraceOn()) _ = w32.QueryPerformanceCounter(&moved_band_stamps.strips);
}

/// Paint divider lines between split panes in the active tab.
fn paintDividers(self: *Window, hdc: w32.HDC) void {
    // Re-recorded below by a flat paint; any other shape draws no gutter.
    self.painted_gutters_len = 0;
    if (self.tab_count == 0) return;
    // An elevated hero tab sits on the desk (T2104 glass, as a card; T2149
    // solid, without one); the carousel paints its own band, and a flat
    // hero tab is the carousel's to paint whole.
    if (self.tab_hero_active[self.active_tab]) {
        if (self.paneStyle() == .elevated) self.paintPaneDesk(hdc);
        return;
    }
    // The elevated style has no divider line: the gap IS the divider, and
    // everything the window owns around the panes is the desk (T1831).
    if (self.paneStyle() == .elevated) {
        // The desk's gutters are left under a growing card the same way (T2418).
        if (self.stackGrid()) |g| {
            var desk_grid = g;
            defer desk_grid.deinit();
            self.recordPaintedGutters(&desk_grid);
        }
        return self.paintPaneDesk(hdc);
    }
    const tree = self.tab_trees[self.active_tab];
    if (!pane_stash.isVisiblySplit(tree)) return;
    if (tree.zoomed != null) return;
    const configured = self.dividerConfiguredColor();

    // T233: the hovered/dragged divider paints shaded, and which way to shade
    // is decided by the PANE background, not the OS theme — the divider has to
    // read against the two panes it separates, and a light terminal in a dark
    // Windows theme is an ordinary configuration.
    //
    // T251: the same background is what the 3:1 chrome contrast floor is
    // measured against, for BOTH states. `dividerPaint` owns all of it; the
    // config value is never rewritten, only the paint is floored.
    const cfg_bg = self.app.config.background;
    const bg: color_math.Rgb = .{ .r = cfg_bg.r, .g = cfg_bg.g, .b = cfg_bg.b };
    const rest = split_geometry.dividerPaint(configured, bg, false);
    const brush = w32.CreateSolidBrush(w32.RGB(rest.r, rest.g, rest.b)) orelse return;
    defer _ = w32.DeleteObject(brush);

    const hot_rgb = split_geometry.dividerPaint(configured, bg, true);
    const hot_brush = w32.CreateSolidBrush(w32.RGB(hot_rgb.r, hot_rgb.g, hot_rgb.b));
    defer if (hot_brush) |hb| {
        _ = w32.DeleteObject(hb);
    };
    // A drag is a held hover (design system §5), and it outranks the pointer's
    // last hover position: mid-drag the pointer can leave the band entirely.
    const hot_handle: ?SplitTree(PaneView).Node.Handle =
        if (self.dragging_split) self.drag_split_handle else self.hover_split;

    var grid = self.stackGrid() orelse return;
    defer grid.deinit();
    // A gutter up as its own visual (T4294) is left plain here: the visual
    // draws its line and bar where the panes beside it are, and a line or bar
    // the desk drew would show at the desk's older place wherever a grown
    // pane's frame has not reached yet.
    const plain: ?SplitTree(PaneView).Node.Handle = if (self.drag_gutter_rendering) null else self.drag_gutter_handle;
    // T2125 (Mac 2811a3043): the flat style's gutter is 6 DIP with the line
    // down its middle - a real gutter, because every resizer takes the mouse
    // there and nowhere else. The window never erases, so the rest of every
    // gutter (between panes, between cards, between strips) is painted the
    // terminal background here, every pixel the window owns, or an old line
    // would stay on screen where a divider used to be (T155). The lines and
    // everything a pane or strip covers are clipped out first, so no pixel is
    // painted twice and nothing flickers.
    const saved = w32.SaveDC(hdc);
    var lines: [MAX_DRAG_NODES * 2]struct { rect: w32.RECT, hot: bool } = undefined;
    var nl: usize = 0;
    for (grid.result.dividers.items, 0..) |d, i| {
        if (nl >= lines.len) break;
        if (plain) |p| if (p.idx() == d.node) continue;
        // The dragged gutter drawn by the desk (T4330): the commit-coherence
        // oracle scores it against the viewer pages whose edges it drives,
        // from the upload that carries this paint.
        if (self.dragging_split and !self.drag_gutter_rendering and self.drag_split_handle.idx() == d.node)
            self.stageDeskGutterOracle(winRect(grid.dividerGutter(i)));
        lines[nl] = .{
            .rect = self.flatLine(winRect(grid.dividerGutter(i)), d.direction),
            .hot = if (hot_handle) |h| h.idx() == d.node else false,
        };
        nl += 1;
    }
    // In the flat style the cards on show meet at a line, as panes side by
    // side do; a grip anywhere else is only a cursor (Mac `StackGrip`).
    for (grid.result.stack_handles.items, 0..) |sh, i| {
        if (nl >= lines.len) break;
        if (std.meta.activeTag(sh.kind) != .between) continue;
        lines[nl] = .{ .rect = self.flatLine(winRect(grid.stackHandleGutter(i)), sh.direction), .hot = false };
        nl += 1;
    }
    for (lines[0..nl]) |l| _ = w32.ExcludeClipRect(hdc, l.rect.left, l.rect.top, l.rect.right, l.rect.bottom);
    self.recordPaintedGutters(&grid);
    var leaves = grid.result.leaves.iterator();
    while (leaves.next()) |e| {
        // A strip held short of its reach (T2312) is painted that short, so
        // the rest of its tab is background here.
        // A card still gliding to its slot (T2415) is not there yet: the slot
        // holds whatever the glide left in it - the gap a folding pane is
        // leaving, the backdrop beside a pane held at its old size - and
        // nothing else paints it, so it is filled like any gutter. The
        // panes themselves are clipped off by `WS_CLIPCHILDREN`.
        const shown = if (e.value_ptr.tab != null)
            (if (grid.placement(e.key_ptr.*)) |p| (self.deskStripTab(e.key_ptr.*, p) orelse continue).tab else continue)
        else if (!e.value_ptr.is_tucked and self.stackSlideRect(e.key_ptr.*) == null) grid.px(e.value_ptr.frame) else continue;
        _ = w32.ExcludeClipRect(hdc, shown.left, shown.top, shown.right, shown.bottom);
    }
    if (w32.CreateSolidBrush(w32.RGB(cfg_bg.r, cfg_bg.g, cfg_bg.b))) |bg_brush| {
        var area = self.gridRect();
        _ = w32.FillRect(hdc, &area, bg_brush);
        _ = w32.DeleteObject(bg_brush);
    }
    if (saved != 0) _ = w32.RestoreDC(hdc, saved);
    for (lines[0..nl]) |*l| _ = w32.FillRect(hdc, &l.rect, if (l.hot) hot_brush orelse brush else brush);
    // The hovered or dragged gutter's accent bar over its line (T2253) -
    // the visual's to draw while one is up (T4294).
    if (self.litGutterBar(&grid)) |lit| if (plain == null) {
        var line_rects: [MAX_DRAG_NODES * 2]w32.RECT = undefined;
        var line_hot: [MAX_DRAG_NODES * 2]bool = undefined;
        for (lines[0..nl], 0..) |l, i| {
            line_rects[i] = l.rect;
            line_hot[i] = l.hot;
        }
        self.paintFlatGutterBar(hdc, lit, .{ .r = cfg_bg.r, .g = cfg_bg.g, .b = cfg_bg.b }, rest, hot_rgb, line_rects[0..nl], line_hot[0..nl]);
    };
}

/// Remember every gutter this paint draws into (T2418): the dividers' and the
/// between-card grips'. Whole gutters, not just the lines, because the bar
/// covers the gutter and the gutter is what a moved divider leaves behind.
fn recordPaintedGutters(self: *Window, grid: *const pane_stack_grid.Grid) void {
    var n: usize = 0;
    for (0..grid.result.dividers.items.len) |i| {
        if (n >= self.painted_gutters.len) break;
        self.painted_gutters[n] = winRect(grid.dividerGutter(i));
        n += 1;
    }
    for (grid.result.stack_handles.items, 0..) |sh, i| {
        if (n >= self.painted_gutters.len) break;
        if (std.meta.activeTag(sh.kind) != .between) continue;
        self.painted_gutters[n] = winRect(grid.stackHandleGutter(i));
        n += 1;
    }
    self.painted_gutters_len = n;
}

/// Fill the gutters the previous divider paint drew with the terminal
/// background, under the panes as well as around them (T2418). Runs after a
/// layout pass has placed the panes and before it paints the new bands, so a
/// gutter that is still a gutter is painted over again at once, and one that a
/// pane grew over holds plain background instead of an old copy of the line
/// and bar. A pane's renderer presents its new size a frame or two after the
/// pane moves; until it does, the window's own pixels are what show in the
/// strip it grew into, and those were the trail of bars the user reported.
pub fn clearVacatedGutters(self: *Window, hwnd: w32.HWND) void {
    // The header bands first (T4295): the same pass, the same reason.
    self.clearVacatedHeaders(hwnd);
    const n = self.painted_gutters_len;
    if (n == 0 or self.keep_vacated_gutters) return;
    const grid_rect = self.gridRect();
    var box: w32.RECT = .{ .left = std.math.maxInt(i32), .top = std.math.maxInt(i32), .right = std.math.minInt(i32), .bottom = std.math.minInt(i32) };
    for (self.painted_gutters[0..n]) |r| {
        box.left = @min(box.left, r.left);
        box.top = @min(box.top, r.top);
        box.right = @max(box.right, r.right);
        box.bottom = @max(box.bottom, r.bottom);
    }
    box.left = @max(box.left, grid_rect.left);
    box.top = @max(box.top, grid_rect.top);
    box.right = @min(box.right, grid_rect.right);
    box.bottom = @min(box.bottom, grid_rect.bottom);
    if (box.right <= box.left or box.bottom <= box.top) return;
    // No `DCX_CLIPCHILDREN`: these pixels are under a pane now (T1885 is the
    // same reach for the viewer's glass sheet). Clipped to the gutters' box so
    // the translucent path's buffer is a strip, not the window.
    const dc = w32.GetDCEx(hwnd, null, w32.DCX_CACHE | w32.DCX_CLIPSIBLINGS) orelse return;
    defer _ = w32.ReleaseDC(hwnd, dc);
    _ = w32.IntersectClipRect(dc, box.left, box.top, box.right, box.bottom);
    if (!self.clear_whole_gutters) self.excludeFromGutterClear(hwnd, dc);
    // Under the flat desk's visual the clear is the visual's (T2545).
    if (self.flatPass(dc, paintVacatedGutters, false)) return;
    self.paintAlphaCorrect(dc, paintVacatedGutters);
}

/// Keep the gutter clear off two kinds of pixel (T2400). This clear and the
/// band paint after it are separate GDI flushes, and the compositor can show
/// a frame between them - on a divider drag it did, two frames in every
/// tick: the whole old gutter flat background, no bar, no card rims.
///
/// * A gutter that is still a gutter: the new bands are painted over it
///   straight after, so clearing it first only ever shows the flash.
/// * A viewer pane: it is a GDI child, so its pixels live in this window's
///   surface, and it painted them at its new place during the batch. The
///   clear reaches under panes on purpose - a terminal's renderer covers the
///   strip once it presents - but nothing repaints a viewer, so a clear there
///   is a band of background over its address bar until its next paint.
fn excludeFromGutterClear(self: *Window, hwnd: w32.HWND, dc: w32.HDC) void {
    if (self.stackGrid()) |laid| {
        var grid = laid;
        defer grid.deinit();
        for (grid.result.dividers.items, 0..) |d, i| {
            self.excludeGutterAsShown(dc, winRect(grid.dividerGutter(i)), d.direction);
        }
        for (grid.result.stack_handles.items, 0..) |sh, i| {
            if (std.meta.activeTag(sh.kind) != .between) continue;
            self.excludeGutterAsShown(dc, winRect(grid.stackHandleGutter(i)), sh.direction);
        }
    }
    var it = self.tab_trees[self.active_tab].iterator();
    while (it.next()) |entry| {
        if (entry.view.viewer() == null) continue;
        const h = entry.view.hwnd() orelse continue;
        if (w32.IsWindowVisible(h) == 0) continue;
        const r = childClientRect(hwnd, h) orelse continue;
        _ = w32.ExcludeClipRect(dc, r.left, r.top, r.right, r.bottom);
    }
}

var gutter_clear_laid_only_state: ?bool = null;

/// `GHOZTTY_GUTTER_CLEAR_LAID_ONLY=1` keeps the gutter clear off the laid-out
/// gutters alone, as before T3969, for an A/B film.
fn gutterClearLaidOnly() bool {
    if (gutter_clear_laid_only_state == null)
        gutter_clear_laid_only_state = std.process.hasNonEmptyEnvVarConstant("GHOZTTY_GUTTER_CLEAR_LAID_ONLY");
    return gutter_clear_laid_only_state.?;
}

/// Keep the gutter clear off a gutter that is still a gutter, both where the
/// layout puts it and where it is drawn (T3969). Mid-glide - every pointer
/// move of a divider drag retargets one - the cards and the drag's bar are
/// drawn short of the laid-out gutter (`litGutterBar`, `Slide.shownGutter`),
/// so excluding the laid-out one alone let the clear wipe the bar on show,
/// and the compositor showed that frame before the band paint drew it back:
/// the bar blinking out for one frame on most pointer moves.
fn excludeGutterAsShown(self: *const Window, dc: w32.HDC, laid: w32.RECT, dir: pane_stack_layout.Direction) void {
    _ = w32.ExcludeClipRect(dc, laid.left, laid.top, laid.right, laid.bottom);
    if (gutterClearLaidOnly()) return;
    const s = if (self.stack_slide) |*sl| sl else return;
    const tol: i32 = @intFromFloat(@round(1.5 * self.scale));
    const at = s.shownGutter(
        .{ .left = laid.left, .top = laid.top, .right = laid.right, .bottom = laid.bottom },
        dir == .horizontal,
        @max(tol, 1),
    ) orelse return;
    _ = w32.ExcludeClipRect(dc, at.left, at.top, at.right, at.bottom);
}

/// Fill the header bands the window painted that are no longer bands with
/// the terminal background, under the panes as well as around them (T4295).
/// The flat style's half of T2418 for headers: a layout that moves a header
/// (a pane closed or split, a divider moved, the window resized) leaves its
/// old band in the window's surface, and where a pane now stands over it
/// `WS_CLIPCHILDREN` keeps every later paint off it. It showed on a divider
/// drag: the pane's picture narrows a frame ahead of the band paint, and the
/// sliver beside the divider showed an old header's close x at the height
/// it had before the window was last laid out.
///
/// The elevated style's desk owns those pixels and repaints them itself.
/// A band that is still a band is kept out of the clear - the band paint
/// covers it at once, and clearing it first is T2400's one-frame flash - and
/// so is a viewer pane, whose pixels are its own GDI paint.
fn clearVacatedHeaders(self: *Window, hwnd: w32.HWND) void {
    defer self.reseedPaintedHeaders();
    if (self.keep_vacated_gutters) return;
    if (self.paneStyle() == .elevated) return;
    const b = self.painted_headers.box() orelse return;
    const grid_rect = self.gridRect();
    const box: w32.RECT = .{
        .left = @max(b.left, grid_rect.left),
        .top = @max(b.top, grid_rect.top),
        .right = @min(b.right, grid_rect.right),
        .bottom = @min(b.bottom, grid_rect.bottom),
    };
    if (box.right <= box.left or box.bottom <= box.top) return;
    const dc = w32.GetDCEx(hwnd, null, w32.DCX_CACHE | w32.DCX_CLIPSIBLINGS) orelse return;
    defer _ = w32.ReleaseDC(hwnd, dc);
    _ = w32.IntersectClipRect(dc, box.left, box.top, box.right, box.bottom);
    self.excludeShownHeaders(dc);
    var it = self.tab_trees[self.active_tab].iterator();
    while (it.next()) |entry| {
        if (entry.view.viewer() == null) continue;
        const h = entry.view.hwnd() orelse continue;
        if (w32.IsWindowVisible(h) == 0) continue;
        const r = childClientRect(hwnd, h) orelse continue;
        _ = w32.ExcludeClipRect(dc, r.left, r.top, r.right, r.bottom);
    }
    var clip: w32.RECT = undefined;
    // 1 is NULLREGION: every band in the box is still a band.
    if (self.clipBox(dc, &clip) == 1) return;
    log.debug("vacated header bands cleared: {d} band(s) in {d},{d} {d}x{d}", .{
        self.painted_headers.items().len, box.left, box.top, box.right - box.left, box.bottom - box.top,
    });
    if (self.flatPass(dc, paintVacatedHeaders, false)) return;
    self.paintAlphaCorrect(dc, paintVacatedHeaders);
}

/// Keep a clear off every header band the layout shows now (T4295).
fn excludeShownHeaders(self: *Window, dc: w32.HDC) void {
    var bands: [MAX_DRAG_NODES]vacated_headers.Rect = undefined;
    for (bands[0..self.shownHeaderFootprints(&bands)]) |f| {
        _ = w32.ExcludeClipRect(dc, f.left, f.top, f.right, f.bottom);
    }
}

/// The record starts over from the bands the layout shows now (T4295): they
/// are on screen, or about to be, whether or not this pass repaints them, and
/// the next layout that moves one has to know it was there.
fn reseedPaintedHeaders(self: *Window) void {
    self.painted_headers.clear();
    var bands: [MAX_DRAG_NODES]vacated_headers.Rect = undefined;
    for (bands[0..self.shownHeaderFootprints(&bands)]) |f| self.painted_headers.add(f);
}

/// Every header band the active tab's layout shows, as `headerFootprint`s.
fn shownHeaderFootprints(self: *Window, out: []vacated_headers.Rect) usize {
    if (self.headerStyle() == null or self.tab_count == 0 or self.tab_hero_active[self.active_tab]) return 0;
    const tree = self.tab_trees[self.active_tab];
    var slots: [MAX_DRAG_NODES]PaneSlot = undefined;
    const n = if (tree.zoomed != null) blk: {
        slots[0] = .{ .view = undefined, .rect = self.gridRect() };
        break :blk @as(usize, 1);
    } else self.collectPaneSlots(&slots);
    var k: usize = 0;
    for (slots[0..n]) |slot| {
        if (k >= out.len) break;
        const l = self.rearrangeHeaderFor(slot.rect) orelse continue;
        out[k] = headerFootprint(l);
        k += 1;
    }
    return k;
}

fn paintVacatedHeaders(self: *Window, hdc: w32.HDC) void {
    const bg = self.app.config.background;
    const brush = w32.CreateSolidBrush(w32.RGB(bg.r, bg.g, bg.b)) orelse return;
    defer _ = w32.DeleteObject(brush);
    for (self.painted_headers.items()) |b| {
        var r: w32.RECT = .{ .left = b.left, .top = b.top, .right = b.right, .bottom = b.bottom };
        _ = w32.FillRect(hdc, &r, brush);
    }
}

fn paintVacatedGutters(self: *Window, hdc: w32.HDC) void {
    const bg = self.app.config.background;
    const brush = w32.CreateSolidBrush(w32.RGB(bg.r, bg.g, bg.b)) orelse return;
    defer _ = w32.DeleteObject(brush);
    for (self.painted_gutters[0..self.painted_gutters_len]) |*r| _ = w32.FillRect(hdc, r, brush);
}

/// Every shown pane of the active tab's window rect, in client pixels, into
/// `out` (T2418). Read before a layout batch, for `clearVacatedPaneStrips`.
pub fn snapshotPaneRects(self: *Window, out: []w32.RECT) usize {
    const parent = self.hwnd orelse return 0;
    var n: usize = 0;
    var it = self.tab_trees[self.active_tab].iterator();
    while (it.next()) |entry| {
        if (n >= out.len) break;
        const h = entry.view.hwnd() orelse continue;
        if (w32.GetWindowLongW(h, w32.GWL_STYLE) & w32.WS_VISIBLE_STYLE == 0) continue;
        const r = childClientRect(parent, h) orelse continue;
        out[n] = .{ .left = r.left, .top = r.top, .right = r.right, .bottom = r.bottom };
        n += 1;
    }
    return n;
}

/// Fill what the panes just left with the terminal background, the moment
/// the batch has moved them (T2418). A pane that moves leaves a strip of its
/// old frame in the window's own surface, and the band paint that covers it
/// comes after the per-pane popups have been placed - about 40 ms later on a
/// divider drag, two or three composited frames. Meanwhile the pane, already
/// presenting at its new place, sat beside that strip: the left edge of every
/// row's first glyph twice over, the user's doubled first column. The DC
/// clips to the children where they are NOW, so only uncovered pixels are
/// touched, and the band paint replaces the fill wherever a gutter, rim or
/// desk now lies.
pub fn clearVacatedPaneStrips(self: *Window, hwnd: w32.HWND, old: []const w32.RECT) void {
    if (old.len == 0 or self.keep_vacated_gutters) return;
    var box: w32.RECT = old[0];
    for (old[1..]) |r| {
        box.left = @min(box.left, r.left);
        box.top = @min(box.top, r.top);
        box.right = @max(box.right, r.right);
        box.bottom = @max(box.bottom, r.bottom);
    }
    var t_in: i64 = 0;
    if (stackTraceOn()) _ = w32.QueryPerformanceCounter(&t_in);
    const dc = w32.GetDCEx(hwnd, null, w32.DCX_CACHE | w32.DCX_CLIPSIBLINGS | w32.DCX_CLIPCHILDREN) orelse return;
    defer _ = w32.ReleaseDC(hwnd, dc);
    _ = w32.IntersectClipRect(dc, box.left, box.top, box.right, box.bottom);
    // On the desk the strips get the DESK, not the background (T2516). The
    // band paint that replaces this fill is a separate GDI flush, and the
    // compositor shows a frame between them: on a window-edge resize that was
    // one frame of flat background round every card on every step - the
    // user's "blank areas". Painted with the desk itself, the in-between frame
    // already shows the pixels the band paint will put there. The gutter
    // record is the PREVIOUS pass's until the band paint, which clears from it.
    if (self.applied_pane_style == .elevated and !self.tab_hero_active[self.active_tab]) {
        const gutters = self.painted_gutters;
        const gutters_len = self.painted_gutters_len;
        resizeTrace("vacated-dc", hwnd);
        const lap = CpuLap.start();
        // Only what the compose changed goes out (T2732), not the whole box
        // the panes left: the band paint after this blits what the box clip
        // kept off (`PaneDesk.carry`), so the two paints no longer put the
        // desk out twice on every glide tick. A desk on the compositor keeps
        // its whole-paint semantics (its overlay erase and under-desk clear).
        const gdi_desk = if (self.chrome_host) |*ch| !ch.deskLive() else true;
        const changed_only = gdi_desk and !vacatedChangedOnlyOff();
        // T2950: what this paint blits inside `box` reaches the window, so
        // only what the clip kept off stays owed to the band paint - before
        // it, the band paint blitted everything this one had (a ~600 px wide
        // column of a 4K desk, a second time, on every fold tick).
        const box_owed = changed_only and !vacatedBoxOwedOff();
        if (changed_only) {
            self.pane_desk.blit_changed_only = true;
            self.pane_desk.clip_short = true;
            if (box_owed) {
                const area = self.deskRect();
                self.pane_desk.clip_box = .{
                    .left = box.left - area.left,
                    .top = box.top - area.top,
                    .right = box.right - area.left,
                    .bottom = box.bottom - area.top,
                };
            }
        }
        defer self.pane_desk.clip_box = null;
        var t_dc: i64 = 0;
        if (stackTraceOn()) {
            _ = w32.QueryPerformanceCounter(&t_dc);
            moved_band_stamps = .{};
            sink_stamps = .{};
            glass_send_stats = .{};
            label_cost = .{};
        }
        self.pane_desk.last_stamps = .{};
        self.paintAlphaCorrect(dc, paintMovedBands);
        self.pane_desk.blit_changed_only = false;
        self.pane_desk.clip_short = false;
        if (stackTraceOn()) {
            // Where a slow vacated paint went (T2732): the DC, the desk paint's
            // phases (`PaneDesk.last_stamps`), and the bands after the desk.
            var t_out: i64 = 0;
            _ = w32.QueryPerformanceCounter(&t_out);
            const s = self.pane_desk.last_stamps;
            const b = moved_band_stamps;
            // Each stamp as QPC ticks after `in` (0 where the paint never got
            // there), so the line fits a ring slot.
            const at = struct {
                fn f(t0: i64, t: i64) i64 {
                    return if (t == 0) 0 else t - t0;
                }
            }.f;
            stackTrace("stack trace vacated in={d} dc={d} desk_in={d} ready={d} composed={d} iters={d} extent={d} textout={d} misses={d} drawn={d} named={d} desk_out={d} bands_desk={d} headers={d} out={d} hit={} why={s} cover={d} area={d} rects={d}", .{
                t_in,                 at(t_in, t_dc),    at(t_in, s.enter),  at(t_in, s.ready),
                at(t_in, s.composed), label_cost.iters,  label_cost.extent,  label_cost.out,
                label_cost.misses,    at(t_in, s.drawn), at(t_in, s.named),  at(t_in, s.done),
                at(t_in, b.desk),     at(t_in, b.headers), at(t_in, t_out), s.hit,
                @tagName(PaneDesk.full_why), PaneDesk.full_permille,
                s.area,               s.rects,
            });
            // T2946: the desk paint's tail on its own line (a ring slot cuts
            // the line above short): each stamp as ticks after the desk paint.
            const g = glass_send_stats;
            // T2774: what the paint blit (-1: the whole desk), and the window's
            // invalid box it was handed (`also_blit`, desk pixels).
            const lb = self.pane_desk.last_blit;
            var also_area: i64 = 0;
            for (self.pane_desk.also_blit) |r| also_area += @as(i64, r.right - r.left) * (r.bottom - r.top);
            stackTrace("stack trace vacated tail glow={d} under={d} glass={d} bands={d} strips={d} flushed={d} terms={d} term_ticks={d} viewers={d} viewer_ticks={d} blit={d} blit_rects={d} also={d} also_rects={d} rgn={d}/{d}", .{
                at(s.done, b.glow), at(s.done, b.under), at(s.done, b.glass), at(s.done, b.desk),
                at(b.headers, b.strips), at(b.headers, b.flushed),
                g.terms,            g.term_ticks,       g.viewers,          g.viewer_ticks,
                if (lb) |r| r.area() else -1, if (lb) |r| r.len else 0,
                also_area,          self.pane_desk.also_blit.len,
                update_rgn_probe.kind, update_rgn_probe.rects,
            });
            // T2843: the desk sink's send split - the device upload, then the
            // overlay's mirror of it - and what went up.
            const sk = sink_stamps;
            if (sk.in != 0) stackTrace("stack trace vacated sink in={d} up={d} mirror={d} rects={d} px={d} draws={d} begin={d} update={d} end={d}", .{
                at(t_in, sk.in), at(sk.in, sk.up), at(sk.up, sk.mirror), sk.rects, sk.px,
                sk.draws,        sk.begin,         sk.update,          sk.end,
            });
            if (lb) |r| for (r.slice()) |q| {
                stackTrace("stack trace vacated blit l={d} t={d} r={d} b={d}", .{ q.left, q.top, q.right, q.bottom });
            };
            if (self.pane_desk.last_rects) |lr| for (lr.slice()) |r| {
                stackTrace("stack trace vacated rect l={d} t={d} r={d} b={d}", .{ r.left, r.top, r.right, r.bottom });
            };
        }
        lap.report("vacated");
        // A changed-only paint that still put out the whole desk (T2774), so
        // `edge-drag-rate.ps1 -Trace` can count them: before T2774 the
        // window's invalid BOX (a window-edge step's vacated strips span the
        // desk) sent ~80% of steps here, and the band paint after each one.
        if (changed_only and self.pane_desk.last_blit == null) resizeTrace("vacated-whole", hwnd);
        resizeTrace("vacated-painted", hwnd);
        // The box is current now: this paint put out everything in it that
        // changed or that the window held invalid (`also_blit`). So the band
        // paint's invalid box is what lies outside it (T2950), not the column
        // the moved panes exposed, which it used to blit again.
        if (box_owed) _ = w32.ValidateRect(hwnd, &box);
        // No band paint follows to clear from the old record (T2577): this
        // paint's is the one the next pass has to clear.
        if (!self.vacatedPaintIsFinal()) {
            self.painted_gutters = gutters;
            self.painted_gutters_len = gutters_len;
        }
        self.vacated_desk_painted = true;
        return;
    }
    self.vacated_pane_strips = old;
    defer self.vacated_pane_strips = &.{};
    if (self.flatPass(dc, paintVacatedPaneStrips, false)) return;
    self.paintAlphaCorrect(dc, paintVacatedPaneStrips);
}

fn paintVacatedPaneStrips(self: *Window, hdc: w32.HDC) void {
    const bg = self.app.config.background;
    const brush = w32.CreateSolidBrush(w32.RGB(bg.r, bg.g, bg.b)) orelse return;
    defer _ = w32.DeleteObject(brush);
    for (self.vacated_pane_strips) |*r| _ = w32.FillRect(hdc, r, brush);
}

/// The flat style's gutter bar (T2253): composed over what the gutter shows
/// under it - the terminal background and the divider lines - in a small
/// buffer, and blitted. The window paints with `WS_CLIPCHILDREN`, so the
/// glow's edge over a pane is clipped off by the DC, as the desk's is.
fn paintFlatGutterBar(
    self: *Window,
    hdc: w32.HDC,
    lit: GutterPaint,
    bg: color_math.Rgb,
    rest: color_math.Rgb,
    hot: color_math.Rgb,
    lines: []const w32.RECT,
    lines_hot: []const bool,
) void {
    const reach = gutterBarReach(lit.core, self.scale);
    const w: usize = @intCast(@max(0, reach.right - reach.left));
    const h: usize = @intCast(@max(0, reach.bottom - reach.top));
    if (w == 0 or h == 0) return;
    const buf = self.app.core_app.alloc.alloc(u32, w * h) catch return;
    defer self.app.core_app.alloc.free(buf);
    const pack = struct {
        fn f(c: color_math.Rgb) u32 {
            return 0xFF00_0000 | (@as(u32, c.r) << 16) | (@as(u32, c.g) << 8) | c.b;
        }
    }.f;
    @memset(buf, pack(bg));
    for (lines, lines_hot) |l, is_hot| {
        const x0: usize = @intCast(std.math.clamp(l.left - reach.left, 0, @as(i32, @intCast(w))));
        const x1: usize = @intCast(std.math.clamp(l.right - reach.left, 0, @as(i32, @intCast(w))));
        const y0: usize = @intCast(std.math.clamp(l.top - reach.top, 0, @as(i32, @intCast(h))));
        const y1: usize = @intCast(std.math.clamp(l.bottom - reach.top, 0, @as(i32, @intCast(h))));
        var y = y0;
        while (y < y1) : (y += 1) @memset(buf[y * w + x0 .. y * w + x1], pack(if (is_hot) hot else rest));
    }
    gutter_bar.paint(buf, w, h, .{
        .left = lit.core.left - reach.left,
        .top = lit.core.top - reach.top,
        .right = lit.core.right - reach.left,
        .bottom = lit.core.bottom - reach.top,
    }, lit.color, self.scale, lit.strength);
    const bmi = w32.BITMAPINFO{ .bmiHeader = .{
        .biWidth = @intCast(w),
        .biHeight = -@as(i32, @intCast(h)),
        .biPlanes = 1,
        .biBitCount = 32,
        .biCompression = w32.BI_RGB,
    } };
    // The glow reaches ~11 px past the gutter on every side, and the buffer
    // under it is the terminal background: at the grid's top that reach is
    // the bottom of the tab bar, and nothing repaints the band after the drag
    // (T2569). The desk visual is clipped the same way (`flatPass`).
    const saved = w32.SaveDC(hdc);
    defer if (saved != 0) {
        _ = w32.RestoreDC(hdc, saved);
    };
    const clip = self.deskRect();
    _ = w32.IntersectClipRect(hdc, clip.left, @max(clip.top, self.chromeHeight()), clip.right, clip.bottom);
    _ = w32.StretchDIBits(hdc, reach.left, reach.top, @intCast(w), @intCast(h), 0, 0, @intCast(w), @intCast(h), buf.ptr, &bmi, w32.DIB_RGB_COLORS, w32.SRCCOPY);
}

/// The flat style's divider line inside `gutter` (T2125): `bandPx` wide down
/// the middle of it, along the whole gutter.
fn flatLine(self: *const Window, gutter: w32.RECT, d: pane_stack_layout.Direction) w32.RECT {
    var r = gutter;
    switch (d) {
        .horizontal => {
            const l = split_geometry.lineInGutter(gutter.left, gutter.right, self.scale);
            r.left = l.lo;
            r.right = l.hi;
        },
        .vertical => {
            const l = split_geometry.lineInGutter(gutter.top, gutter.bottom, self.scale);
            r.top = l.lo;
            r.bottom = l.hi;
        },
    }
    return r;
}

/// The strips of the panes tucked into a stack (T2109; Mac
/// `PaneStackTabView`): a dark band of the pane's own colour down the card's
/// leading edge, or across its top, with the pane's name along it - the
/// banner's title first, the same name the pane sidebar gives it
/// (`pane_sidebar.paneLabel`). Painted bottom first in the engine's paint
/// order, so where two strips overlap the one in front is the one a click
/// lands on (`Grid.stripAt`). The name is read on every paint, so a
/// `+set-banner` (whose layout pass repaints here) or a title change
/// (`onPaneTitleChanged`) shows at once.
///
/// In the elevated style the band itself is the desk's to paint
/// (`paintPaneDesk`, T2121), so its leading corners can be the card's
/// antialiased curve; only the name is laid on here - and on an opaque
/// window not even that, since the desk lays the names into its own blit
/// (`PaneDesk.names`, T2485).
fn paintStackStrips(self: *Window, hdc: w32.HDC) void {
    const elevated = self.paneStyle() == .elevated;
    // The desk just blitted the names with their bands (T2485), and in the
    // elevated style the names are all there is to lay here.
    if (elevated and self.pane_desk.names_laid) {
        self.pane_desk.names_laid = false;
        return;
    }
    self.paintStripBandsAndNames(hdc, !elevated);
}

/// The desk's `PaneDesk.Names` hook: the names alone, into its picture.
fn drawDeskStripNames(ctx: *anyopaque, hdc: w32.HDC) void {
    const self: *Window = @ptrCast(@alignCast(ctx));
    self.paintStripBandsAndNames(hdc, false);
}

fn paintStripBandsAndNames(self: *Window, hdc: w32.HDC, bands: bool) void {
    var strips: [MAX_DRAG_NODES]TuckedStrip = undefined;
    const n = self.tuckedStrips(&strips);
    if (n == 0) return;

    const bg = self.stripBackground();
    const light = color_math.isLight(bg);
    // The flat style's strip is a bar that lightens while hovered (T2121); a
    // card's is the card, whose hover changes only the ink (T2519).
    const strip_rgb = self.stripFace(bg, false);
    const hover_rgb = self.stripFace(bg, true);
    // Both kept across paints, keyed on what they were made for (T2996): this
    // runs on every paint of a window with tucked panes.
    const brush = self.strip_brush.get(w32.RGB(strip_rgb.r, strip_rgb.g, strip_rgb.b)) orelse return;
    const hover_brush = self.strip_hover_brush.get(w32.RGB(hover_rgb.r, hover_rgb.g, hover_rgb.b)) orelse return;
    // One face turned to read down a tall strip, one level for a short one.
    const across = self.stripLabelFont(false);
    const down = self.stripLabelFont(true);
    const old_mode = w32.SetBkMode(hdc, w32.TRANSPARENT);
    defer _ = w32.SetBkMode(hdc, old_mode);

    for (strips[0..n]) |s| {
        // A card on its way to or from its strip has no band or name yet:
        // its face carries the name (T2288).
        if (s.glide != null) continue;
        const hovered = if (self.strip_hover) |h| h == s.view else false;
        if (bands) {
            var band: w32.RECT = .{ .left = s.tab.left, .top = s.tab.top, .right = s.tab.right, .bottom = s.tab.bottom };
            _ = w32.FillRect(hdc, &band, if (hovered) hover_brush else brush);
        }
        // Its name rides its face (T2825).
        if (s.faced) continue;
        const ink = pane_stack_strip.inkRgb(if (hovered) hover_rgb else strip_rgb, light, hovered);
        const font = (if (s.axis == .horizontal) down else across) orelse continue;
        self.paintStripLabel(hdc, s.view, s.label, s.axis, font, ink);
    }
}

/// A tucked pane's strip, in window pixels.
pub const TuckedStrip = struct {
    view: *PaneView,
    tab: pane_stack_strip.Rect,
    axis: pane_stack_layout.Direction,
    /// The part of `tab` that shows, where its name is centred: less what
    /// reaches under the strip in front of it (T2283, Mac afc64dc53).
    label: pane_stack_strip.Rect,
    /// Whether it lies before its stack's run: its shadow leans the other way.
    leads: bool,
    /// Set for a card still gliding into or out of its strip (T2307): `tab`
    /// is the card as drawn and this how far into the strip it is. It casts
    /// the blade shadow at that strength and is no band yet.
    glide: ?f32 = null,
    /// Moving on a face declared to the compositor (T2825): `tab` is the
    /// part it covers at both ends of the glide, and the face carries its
    /// name.
    faced: bool = false,
};

/// How far into its strip card `id` is while it glides in or out (T2307;
/// `strip_face.collapseOf` of the card as drawn), with the card; null when
/// it is not gliding to or from a strip.
fn stripGlide(self: *Window, id: pane_stack_grid.Id) ?struct { card: pane_stack_grid.PxRect, axis: pane_stack_layout.Direction, leads: bool, collapse: f32 } {
    const slide = if (self.stack_slide) |*s| s else return null;
    const face = slide.stripFace(id) orelse return null;
    return .{
        .card = face.card,
        .axis = face.axis,
        .leads = face.leads,
        .collapse = @floatCast(strip_face.collapseOf(face.card, self.scale)),
    };
}

/// Where tucked card `id`'s strip shows right now: its laid-out tab, or - for
/// a strip gaining its reach under a newcomer while the glide is under way -
/// that tab held at its old length by its outer edge (T2312,
/// `pane_stack_slide.Slide.shownStrip`). Null for a card with no strip.
pub fn shownStripTab(self: *Window, id: pane_stack_grid.Id, p: pane_stack_grid.Placement) ?pane_stack_grid.PxRect {
    const t = p.tab orelse return null;
    const slide = if (self.stack_slide) |*s| s else return t;
    return slide.shownStrip(id, t, p.tab_axis orelse .horizontal, p.strip_leads orelse true);
}

/// The acceptance oracle (pane-stack-strip-hold.ps1, T2328; Mac
/// `aStripStaysPutWhenAnotherCollapsesOntoIt` samples `placedTab`): where
/// every strip of the active tab that is not a card on the move shows right
/// now (`shownStripTab`), beside its laid-out tab. `when`: "glide" for a
/// glide tick, "settled" once the glide has landed. Debug builds only.
fn logShownStrips(self: *Window, when: []const u8) void {
    if (self.tab_count == 0) return;
    if (self.tab_hero_active[self.active_tab]) return;
    const tree = self.tab_trees[self.active_tab];
    if (tree.zoomed != null) return;
    var grid = self.stackGrid() orelse return;
    defer grid.deinit();
    var it = tree.iterator();
    while (it.next()) |entry| {
        if (pane_stash.isHidden(entry.view)) continue;
        const id = pane_stack_grid.viewId(entry.view);
        const p = grid.placement(id) orelse continue;
        const laid = p.tab orelse continue;
        if (self.stackSlideRect(id) != null) continue;
        const t = self.shownStripTab(id, p) orelse continue;
        log.debug("stack strip shown when={s} hwnd={x} leads={} left={d} top={d} right={d} bottom={d} laid_left={d} laid_right={d}", .{
            when,
            if (entry.view.hwnd()) |h| @intFromPtr(h) else 0,
            p.strip_leads orelse true,
            t.left,
            t.top,
            t.right,
            t.bottom,
            laid.left,
            laid.right,
        });
    }
}

/// Every tucked pane's strip in the active tab, bottom first in the engine's
/// paint order (T2109), with the cards gliding into or out of one at their
/// place in it (T2307). None in a hero tab or a zoomed one.
fn tuckedStrips(self: *Window, out: []TuckedStrip) usize {
    if (self.tab_count == 0) return 0;
    if (self.tab_hero_active[self.active_tab]) return 0;
    const tree = self.tab_trees[self.active_tab];
    if (tree.zoomed != null) return 0;
    var grid = self.stackGrid() orelse return 0;
    defer grid.deinit();
    var ids: [MAX_DRAG_NODES]pane_stack_grid.Id = undefined;
    var n: usize = 0;
    var it = tree.iterator();
    while (it.next()) |entry| {
        if (n >= ids.len or n >= out.len) break;
        if (pane_stash.isHidden(entry.view)) continue;
        const id = pane_stack_grid.viewId(entry.view);
        const p = grid.placement(id) orelse continue;
        // Still narrowing into its strip, or widening out of it (T2287): it
        // is a card until the glide reaches the strip, and the band appears
        // then - but its shadow is already on its way to a blade's (T2307).
        if (self.stackSlideRect(id) != null) {
            if (self.stripGlide(id) == null) continue;
        } else if (p.tab == null) continue;
        ids[n] = id;
        n += 1;
    }
    if (n == 0) return 0;
    pane_stack_layout.paintOrder(ids[0..n], &grid.result);
    var m: usize = 0;
    for (ids[0..n]) |id| {
        const p = grid.placement(id) orelse continue;
        if (self.stackSlideRect(id) != null) {
            const g = self.stripGlide(id) orelse continue;
            const tab: pane_stack_strip.Rect = .{ .left = g.card.left, .top = g.card.top, .right = g.card.right, .bottom = g.card.bottom };
            out[m] = .{ .view = @ptrFromInt(id), .tab = tab, .axis = g.axis, .label = tab, .leads = g.leads, .glide = g.collapse };
            m += 1;
            continue;
        }
        const laid = p.tab orelse continue;
        const axis = p.tab_axis orelse .horizontal;
        const leads = p.strip_leads orelse true;
        // Held short of its reach until the glide is over (T2312): what it
        // has not reached yet is not under anything, so none of it is hidden.
        // Moving on its declared face (T2825), only the part it covers at
        // both ends of the glide.
        const shown = self.deskStripTab(id, p) orelse continue;
        const t = shown.tab;
        const tuck = @max(0, p.strip_tuck - (pane_stack_slide.along(laid, axis) - pane_stack_slide.along(t, axis)));
        const tab: pane_stack_strip.Rect = .{ .left = t.left, .top = t.top, .right = t.right, .bottom = t.bottom };
        out[m] = .{
            .view = @ptrFromInt(id),
            .tab = tab,
            .axis = axis,
            .label = pane_stack_strip.visiblePart(tab, axis, leads, tuck),
            .leads = leads,
            .faced = shown.faced,
        };
        m += 1;
    }
    return m;
}

/// The pane colour a strip is resolved over: the terminal background.
pub fn stripBackground(self: *Window) color_math.Rgb {
    const cfg_bg = self.app.config.background;
    return .{ .r = cfg_bg.r, .g = cfg_bg.g, .b = cfg_bg.b };
}

/// The colour a strip's name is inked against (T2519): an opaque card's own
/// fill in the elevated style, the flat style's bar otherwise. A glass card's
/// strip varies with the desk under it, so its names keep the bar's colour as
/// their reference, as they did before (T2505).
pub fn stripFace(self: *Window, bg: color_math.Rgb, hovered: bool) color_math.Rgb {
    const card = self.paneStyle() == .elevated and !self.paneGlass();
    return pane_stack_strip.faceRgb(bg, hovered, card);
}

/// The strip label's face (Mac's 11 pt semibold), turned `escapement`
/// tenths of a degree. Caller deletes it; paint paths take the cached pair
/// through `stripLabelFont` instead.
fn stripFont(self: *Window, escapement: i32) ?*anyopaque {
    const face = std.unicode.utf8ToUtf16LeStringLiteral(type_ramp.face);
    const height: i32 = @intFromFloat(@round(pane_stack_strip.label_dip * self.scale));
    // Every face made is logged (T2996): pane-stack-strip.ps1 D10 holds a
    // window to one pair at one scale, however often its strips repaint.
    log.info("strip label face made hwnd=0x{x} escapement={d} height={d}", .{ @intFromPtr(self.hwnd), escapement, height });
    return w32.CreateFontW(
        -height, // cHeight (negative = character height)
        0, // cWidth
        escapement, // cEscapement
        escapement, // cOrientation
        pane_stack_strip.label_weight, // cWeight
        0, // bItalic
        0, // bUnderline
        0, // bStrikeOut
        w32.DEFAULT_CHARSET, // iCharSet
        0, // iOutPrecision
        0, // iClipPrecision
        0, // iQuality
        0, // iPitchAndFamily
        face,
    );
}

/// One strip's name, cut in the middle until it fits the strip's length.
pub fn paintStripLabel(
    self: *Window,
    hdc: w32.HDC,
    view: *PaneView,
    tab: pane_stack_strip.Rect,
    axis: pane_stack_layout.Direction,
    font: *anyopaque,
    ink: color_math.Rgb,
) void {
    const room = pane_stack_strip.labelRoom(tab, axis, self.scale);
    if (room <= 0) return;
    var label_buf: [512]u8 = undefined;
    const label8 = self.paneStripLabel(view, &label_buf);
    self.strip_label_painted.record(@intFromPtr(view), label8);
    var wide: [256]u16 = undefined;
    const wlen = std.unicode.utf8ToUtf16Le(&wide, label8[0..@min(label8.len, wide.len)]) catch return;
    if (wlen == 0) return;
    const old_font = w32.SelectObject(hdc, font);
    defer _ = w32.SelectObject(hdc, old_font);
    const old_color = w32.SetTextColor(hdc, w32.RGB(ink.r, ink.g, ink.b));
    defer _ = w32.SetTextColor(hdc, old_color);
    // The longest middle cut that fits. An extent is measured along the
    // text's own baseline whatever the font's escapement.
    var cut_buf: [257]u16 = undefined;
    var keep: usize = wlen;
    var text: []const u16 = wide[0..wlen];
    var size: w32.SIZE = .{ .cx = 0, .cy = 0 };
    var tq0: i64 = 0;
    if (stackTraceOn()) _ = w32.QueryPerformanceCounter(&tq0);
    while (true) {
        text = pane_stack_strip.middleCut(wide[0..wlen], keep, &cut_buf);
        _ = w32.GetTextExtentPoint32W(hdc, text.ptr, @intCast(text.len), &size);
        label_cost.iters +%= 1;
        if (size.cx <= room or keep == 0) break;
        keep -= 1;
    }
    var tq1: i64 = 0;
    if (stackTraceOn()) _ = w32.QueryPerformanceCounter(&tq1);
    defer if (stackTraceOn()) {
        var tq2: i64 = 0;
        _ = w32.QueryPerformanceCounter(&tq2);
        label_cost.extent += tq1 - tq0;
        label_cost.out += tq2 - tq1;
    };
    if (size.cx > room) return;
    const o = pane_stack_strip.labelOrigin(tab, axis, size.cx, size.cy, self.scale);
    _ = w32.TextOutW(hdc, o.x, o.y, text.ptr, @intCast(text.len));
}

/// What `paintStripLabel` spent since the vacated paint's stack trace last
/// reset it (T2732): measuring the cut, and putting the text out. UI thread.
/// `misses` counts the names drawn into the cache (T2871) rather than laid
/// from it.
var label_cost: struct { iters: u32 = 0, extent: i64 = 0, out: i64 = 0, misses: u32 = 0 } = .{};

/// `GHOZTTY_STRIP_LABEL_GDI=1` puts the desk's strip names out with GDI text
/// every paint as before T2871, the A/B for the glide probe's `textout=`.
var strip_label_gdi: ?bool = null;
fn stripLabelGdi() bool {
    if (strip_label_gdi) |v| return v;
    const v = std.process.hasNonEmptyEnvVarConstant("GHOZTTY_STRIP_LABEL_GDI");
    strip_label_gdi = v;
    return v;
}

/// The desk's `PaneDesk.Names.lay` hook (T2871): the names alone, laid into
/// its picture from each name's coverage as drawn once, rather than put out
/// with GDI text on every paint - which stalled 2-6 ms about once in 170
/// glide paints. The same names `drawDeskStripNames` would draw, at the same
/// place, in the same ink; false (and GDI draws them) when the drawing DC or
/// its face cannot be had.
fn layDeskStripNames(
    ctx: *anyopaque,
    px: []u32,
    w: i32,
    h: i32,
    origin_x: i32,
    origin_y: i32,
    rects: []const busy_light.Rect,
) bool {
    const self: *Window = @ptrCast(@alignCast(ctx));
    if (stripLabelGdi()) return false;
    const dc = self.stripLabelDc() orelse return false;
    var clip: [MAX_DRAG_NODES]strip_label.Rect = undefined;
    const nc = @min(rects.len, clip.len);
    for (rects[0..nc], clip[0..nc]) |r, *c| c.* = .{ .left = r.left, .top = r.top, .right = r.right, .bottom = r.bottom };

    var strips: [MAX_DRAG_NODES]TuckedStrip = undefined;
    const n = self.tuckedStrips(&strips);
    const bg = self.stripBackground();
    const light = color_math.isLight(bg);
    const strip_rgb = self.stripFace(bg, false);
    const hover_rgb = self.stripFace(bg, true);
    for (strips[0..n]) |s| {
        // As `paintStripBandsAndNames`: a gliding card's face carries its
        // name (T2288), and so does a strip moving on a declared face (T2825).
        if (s.glide != null or s.faced) continue;
        const hovered = if (self.strip_hover) |hv| hv == s.view else false;
        const ink = pane_stack_strip.inkRgb(if (hovered) hover_rgb else strip_rgb, light, hovered);
        const placed = self.stripLabelPic(dc, s.view, s.label, s.axis) orelse continue;
        var tq0: i64 = 0;
        if (stackTraceOn()) _ = w32.QueryPerformanceCounter(&tq0);
        strip_label.blend(px, w, h, placed.pic.px, placed.pic.box.w, placed.pic.box.h, placed.x - origin_x, placed.y - origin_y, clip[0..nc], ink);
        if (stackTraceOn()) {
            var tq1: i64 = 0;
            _ = w32.QueryPerformanceCounter(&tq1);
            label_cost.out += tq1 - tq0;
        }
    }
    return true;
}

/// A strip's name as `paintStripLabel` would put it out, from the cache:
/// its picture and where the picture's top-left goes, in window pixels. The
/// cut is measured every paint (cheap, and the strip's room changes as it
/// glides); only a cut not drawn before is drawn now.
fn stripLabelPic(
    self: *Window,
    dc: w32.HDC,
    view: *PaneView,
    tab: pane_stack_strip.Rect,
    axis: pane_stack_layout.Direction,
) ?struct { pic: *strip_label.Pic, x: i32, y: i32 } {
    const room = pane_stack_strip.labelRoom(tab, axis, self.scale);
    if (room <= 0) return null;
    var label_buf: [512]u8 = undefined;
    const label8 = self.paneStripLabel(view, &label_buf);
    self.strip_label_painted.record(@intFromPtr(view), label8);
    var wide: [256]u16 = undefined;
    const wlen = std.unicode.utf8ToUtf16Le(&wide, label8[0..@min(label8.len, wide.len)]) catch return null;
    if (wlen == 0) return null;
    const rotated = axis == .horizontal;
    const font = (if (rotated) self.strip_label_down else self.strip_label_across) orelse return null;
    const old_font = w32.SelectObject(dc, font);
    defer _ = w32.SelectObject(dc, old_font);
    var cut_buf: [257]u16 = undefined;
    var keep: usize = wlen;
    var text: []const u16 = wide[0..wlen];
    var size: w32.SIZE = .{ .cx = 0, .cy = 0 };
    var tq0: i64 = 0;
    if (stackTraceOn()) _ = w32.QueryPerformanceCounter(&tq0);
    while (true) {
        text = pane_stack_strip.middleCut(wide[0..wlen], keep, &cut_buf);
        _ = w32.GetTextExtentPoint32W(dc, text.ptr, @intCast(text.len), &size);
        label_cost.iters +%= 1;
        if (size.cx <= room or keep == 0) break;
        keep -= 1;
    }
    var tq1: i64 = 0;
    if (stackTraceOn()) {
        _ = w32.QueryPerformanceCounter(&tq1);
        label_cost.extent += tq1 - tq0;
    }
    if (size.cx > room or size.cx <= 0 or size.cy <= 0) return null;
    const height = self.strip_label_height;
    const pic = self.strip_labels.find(text, height, rotated) orelse miss: {
        label_cost.misses +%= 1;
        break :miss self.drawStripLabelPic(dc, text, height, rotated, size) orelse return null;
    };
    // A miss's drawing is the name's put-out cost, as `TextOutW` was.
    if (stackTraceOn()) {
        var tq2: i64 = 0;
        _ = w32.QueryPerformanceCounter(&tq2);
        label_cost.out += tq2 - tq1;
    }
    const o = pane_stack_strip.labelOrigin(tab, axis, size.cx, size.cy, self.scale);
    return .{ .pic = pic, .x = o.x - pic.box.origin_x, .y = o.y - pic.box.origin_y };
}

/// Draw a name not in the cache: white on black into a DIB, the way a
/// declared face's name is drawn (`declareStripFace`), kept as its coverage.
/// `dc` has the name's face selected.
fn drawStripLabelPic(
    self: *Window,
    dc: w32.HDC,
    text: []const u16,
    height: i32,
    rotated: bool,
    size: w32.SIZE,
) ?*strip_label.Pic {
    const alloc = self.app.core_app.alloc;
    const b = strip_label.box(rotated, size.cx, size.cy);
    const pic = self.strip_labels.claim(alloc, text, height, rotated, b) orelse return null;
    var bits: ?*anyopaque = null;
    const bmi = w32.BITMAPINFO{ .bmiHeader = .{
        .biWidth = b.w,
        .biHeight = -b.h, // top-down
        .biPlanes = 1,
        .biBitCount = 32,
        .biCompression = w32.BI_RGB,
    } };
    const bmp = w32.CreateDIBSection(dc, &bmi, w32.DIB_RGB_COLORS, &bits, null, 0) orelse {
        self.strip_labels.drop(alloc, pic);
        return null;
    };
    defer _ = w32.DeleteObject(bmp);
    const raw = bits orelse {
        self.strip_labels.drop(alloc, pic);
        return null;
    };
    const src: [*]u32 = @ptrCast(@alignCast(raw));
    const old_bmp = w32.SelectObject(dc, bmp);
    defer _ = w32.SelectObject(dc, old_bmp);
    @memset(src[0..pic.px.len], 0);
    _ = w32.TextOutW(dc, b.origin_x, b.origin_y, text.ptr, @intCast(text.len));
    _ = w32.GdiFlush();
    for (pic.px, src[0..pic.px.len]) |*d, s| d.* = s & 0xFFFFFF;
    return pic;
}

/// The cache's memory DC, with the strip face at this window's scale
/// selected-ready in both turns; null when either cannot be had.
fn stripLabelDc(self: *Window) ?w32.HDC {
    if (self.strip_label_dc == null) {
        const dc = w32.CreateCompatibleDC(null) orelse return null;
        _ = w32.SetBkMode(dc, w32.TRANSPARENT);
        _ = w32.SetTextColor(dc, w32.RGB(255, 255, 255));
        self.strip_label_dc = dc;
    }
    if (!self.refreshStripLabelFonts()) return null;
    return self.strip_label_dc;
}

/// Make the window's pair of strip faces current for its scale: made once,
/// and again only when the scale moves the face's pixel height. False when
/// GDI will not make either.
fn refreshStripLabelFonts(self: *Window) bool {
    const height: i32 = @intFromFloat(@round(pane_stack_strip.label_dip * self.scale));
    if (height != self.strip_label_height or self.strip_label_across == null or self.strip_label_down == null) {
        self.dropStripLabelFonts();
        self.strip_label_across = self.stripFont(0);
        self.strip_label_down = self.stripFont(2700);
        self.strip_label_height = height;
    }
    return self.strip_label_across != null and self.strip_label_down != null;
}

/// The strip face for a name reading down (`down`) or across, from the
/// window's cached pair (T2996). The window owns it: never delete it.
pub fn stripLabelFont(self: *Window, down: bool) ?*anyopaque {
    if (!self.refreshStripLabelFonts()) return null;
    return if (down) self.strip_label_down else self.strip_label_across;
}

fn dropStripLabelFonts(self: *Window) void {
    if (self.strip_label_across) |f| _ = w32.DeleteObject(f);
    if (self.strip_label_down) |f| _ = w32.DeleteObject(f);
    self.strip_label_across = null;
    self.strip_label_down = null;
}

/// What a pane's strip calls it: the banner's title when it has one, else the
/// pane's own (the pane sidebar's name for it, T2085).
fn paneStripLabel(_: *Window, view: *PaneView, buf: []u8) []const u8 {
    const kind_name: []const u8 = if (view.isViewer()) "Viewer" else "Terminal";
    const surface = view.surface();
    const pwd: ?[]const u8 = if (surface) |s| (if (s.pwd) |p| p else null) else null;
    const banner: ?[]const u8 = if (surface) |s| (if (s.banner_text) |b| b else null) else null;
    return pane_sidebar.paneLabel(if (view.title()) |t| t else null, pwd, kind_name, banner, view.userTitled(), buf);
}

/// A hidden pane of the tab on show was retitled (T2988): repaint its strip,
/// if it has one and the strip would now read differently - never the whole
/// window, which an agent's spinner in a folded pane did ten times a second.
/// A stashed pane has no strip, and neither has any pane of a hero or zoomed
/// tab (`tuckedStrips`).
fn invalidateTuckedStripName(self: *Window, pane: *PaneView) void {
    const wh = self.hwnd orelse return;
    if (pane_stash.isHidden(pane)) return;
    var label_buf: [512]u8 = undefined;
    const label = self.paneStripLabel(pane, &label_buf);
    if (self.strip_label_painted.shows(@intFromPtr(pane), label)) return;
    var strips: [MAX_DRAG_NODES]TuckedStrip = undefined;
    const n = self.tuckedStrips(&strips);
    for (strips[0..n]) |s| {
        if (s.view != pane) continue;
        var r: w32.RECT = .{ .left = s.tab.left, .top = s.tab.top, .right = s.tab.right, .bottom = s.tab.bottom };
        _ = w32.InvalidateRect(wh, &r, 0);
        return;
    }
}

/// The tucked pane whose strip is under window point (x, y), if any.
pub fn stackStripAt(self: *Window, x: i32, y: i32) ?*PaneView {
    var grid = self.stackGrid() orelse return null;
    defer grid.deinit();
    const id = grid.stripAt(x, y) orelse return null;
    // Only a pane still in this tab's tree: the id is the view's address.
    var it = self.tab_trees[self.active_tab].iterator();
    while (it.next()) |entry| {
        if (pane_stack_grid.viewId(entry.view) == id) return entry.view;
    }
    return null;
}

/// A click on a tucked pane's strip (T2109; Mac `PaneStackTabView.activate`):
/// focus the pane. A stack's run follows focus (`PaneStackState`), so the
/// re-layout brings it on show, with the cards around it tucked in its place.
pub fn bringForward(self: *Window, view: *PaneView) void {
    if (self.tab_count == 0) return;
    const tab = self.active_tab;
    self.setStripHover(null);
    self.tab_active_pane[tab] = view;
    self.refreshTabTitle(tab);
    self.layoutSplits();
    if (self.hwnd) |h| _ = w32.InvalidateRect(h, null, 0);
    if (view.hwnd()) |h| App.deferSetFocus(h); // T48: defer out of WndProc
}

/// A tucked pane's strip as the window's UI Automation provider describes it
/// (T2122): the pane by address (compared, never dereferenced by the
/// provider), the strip in screen pixels, and its place in the paint order.
pub const UiaStrip = struct {
    view_addr: usize,
    rect: strip_uia.Rect,
    paint: usize,
};

/// The strips a screen reader can reach now, in reading order: every tucked
/// pane's band - not a card still gliding into or out of one, which is a card
/// until the glide ends.
pub fn uiaStrips(self: *Window, out: []UiaStrip) usize {
    const hwnd = self.hwnd orelse return 0;
    var strips: [MAX_DRAG_NODES]TuckedStrip = undefined;
    const n = self.tuckedStrips(&strips);
    var m: usize = 0;
    for (strips[0..n], 0..) |s, i| {
        if (m >= out.len) break;
        if (s.glide != null) continue;
        var tl: w32.POINT = .{ .x = s.tab.left, .y = s.tab.top };
        var br: w32.POINT = .{ .x = s.tab.right, .y = s.tab.bottom };
        _ = w32.ClientToScreen(hwnd, &tl);
        _ = w32.ClientToScreen(hwnd, &br);
        out[m] = .{
            .view_addr = @intFromPtr(s.view),
            .rect = .{ .left = tl.x, .top = tl.y, .right = br.x, .bottom = br.y },
            .paint = i,
        };
        m += 1;
    }
    std.sort.insertion(UiaStrip, out[0..m], {}, struct {
        fn lt(_: void, a: UiaStrip, b: UiaStrip) bool {
            return strip_uia.readsBefore(a.rect, b.rect);
        }
    }.lt);
    return m;
}

/// The pane at `view_addr` if it is a tucked strip on show now.
fn uiaStripView(self: *Window, view_addr: usize) ?*PaneView {
    var buf: [MAX_DRAG_NODES]UiaStrip = undefined;
    for (buf[0..self.uiaStrips(&buf)]) |s| {
        if (s.view_addr == view_addr) return @ptrFromInt(view_addr);
    }
    return null;
}

/// The name strip `view_addr` shows (`paneStripLabel`), or null when it is
/// not a strip on show any more.
pub fn uiaStripLabel(self: *Window, view_addr: usize, buf: []u8) ?[]const u8 {
    const view = self.uiaStripView(view_addr) orelse return null;
    return self.paneStripLabel(view, buf);
}

/// A screen reader invoked strip `view_addr`: post it back to the message
/// loop (`WM_APP_STRIP_INVOKE`). False when the window cannot take it.
pub fn uiaInvokeStrip(self: *Window, view_addr: usize) bool {
    const hwnd = self.hwnd orelse return false;
    return w32.PostMessageW(hwnd, WM_APP_STRIP_INVOKE, 0, @bitCast(view_addr)) != 0;
}

/// `WM_APP_STRIP_INVOKE`: bring the pane forward as a click on its strip
/// does, if it is still a strip - the layout may have moved on since the ask.
fn invokeStripFromUia(self: *Window, view_addr: usize) void {
    const view = self.uiaStripView(view_addr) orelse {
        log.info("strip invoke from UI Automation ignored: no longer a tucked strip", .{});
        return;
    };
    log.info("strip invoked from UI Automation: bringing the pane forward", .{});
    self.bringForward(view);
}

/// A focus path just made a pane its tab's focused pane (T2110): goto_split,
/// a sidebar row, a `ghoztty://focus` link, IPC `--focus`. On Mac every one
/// of them goes through `PaneStackState.noteFocus` before the relayout, so a
/// pane tucked behind a stack's run comes on show. The layout notes the focus
/// (`stackGridOf`); this runs it when the pane is tucked - hidden in the tab
/// on show - and is a no-op otherwise, so a focus move between panes already
/// on show costs nothing.
pub fn showFocusedPane(self: *Window, tab: usize) void {
    if (tab >= self.tab_count) return;
    // A pane tab behind another (T4303, Mac): any focus of it - the CLI, a
    // sidebar row, a link, directional focus - puts it on show in its place.
    // A switch is a focus change, never a tree edit: nothing else moves.
    if (self.showPaneTab(self.tab_active_pane[tab])) {
        if (tab != self.active_tab) return;
        log.info("pane tab brought on show by focus", .{});
        self.layoutSplits();
        self.syncPaneSidebar();
        if (self.hwnd) |top| _ = w32.InvalidateRect(top, null, 0);
        return;
    }
    if (tab != self.active_tab) return;
    if (self.tab_hero_active[tab] or self.tab_trees[tab].zoomed != null) return;
    const view = self.tab_active_pane[tab];
    if (pane_stash.isStashed(view)) return;
    const h = view.hwnd() orelse return;
    const top = self.hwnd orelse return;
    if (w32.IsWindowVisible(top) == 0 or w32.IsWindowVisible(h) != 0) return;
    log.info("stacked pane brought on show by focus", .{});
    self.layoutSplits();
    _ = w32.InvalidateRect(top, null, 0);
}

/// Put `pane` on show in its pane-tab group if it is a tab behind another
/// (T4303). Marks only - the caller lays out. True when it changed anything.
pub fn showPaneTab(self: *Window, pane: *PaneView) bool {
    if (!pane_tabs.isInactive(pane)) return false;
    const tab = self.findTabIndex(pane) orelse return false;
    pane_tabs.activate(self.tab_trees[tab], pane);
    self.app.markLayoutDirty();
    return true;
}

/// Light the hovered strip's label (Mac's hover ink), repainting the strips
/// when it changes.
fn setStripHover(self: *Window, view: ?*PaneView) void {
    if (self.strip_hover == view) return;
    self.strip_hover = view;
    if (self.hwnd) |h| _ = w32.InvalidateRect(h, null, 0);
}

/// `hwnd`'s invalid region as rects in content-area pixels (`ox, oy` the
/// content area's client origin), into `out` (T2774): the region's own
/// rectangles merged (`PaneDesk.alsoFromRegion`), or its bounding box when
/// it holds more than `UPDATE_RGN_MAX` or cannot be read. 0 when nothing is
/// invalid.
/// The last `updateRegionRects` read, for the vacated trace line (T2774).
var update_rgn_probe: struct { kind: i32 = 0, rects: u32 = 0 } = .{};

var also_box_state: ?bool = null;

/// `GHOZTTY_ALSO_BLIT_BOX=1` puts a changed-only desk paint back to blitting
/// the window's invalid BOX (T2774's negative control): on a window-edge
/// drag that box is most of the desk, and both of a step's desk paints go
/// back to blitting all of it.
fn alsoBlitBoxOn() bool {
    if (also_box_state == null)
        also_box_state = std.process.hasNonEmptyEnvVarConstant("GHOZTTY_ALSO_BLIT_BOX");
    return also_box_state.?;
}

fn updateRegionRects(hwnd: w32.HWND, out: []busy_light.Rect, ox: i32, oy: i32) usize {
    var box: w32.RECT = undefined;
    if (w32.GetUpdateRect(hwnd, &box, 0) == 0) return 0;
    if (alsoBlitBoxOn()) return PaneDesk.alsoFromRegion(w32.RECT, out, &.{}, box, ox, oy);
    // Three cards' vacated strips, each with its rounded corners a rect per
    // scanline: ~100 rects at 1x, more at 2x (4 KB on the stack).
    const UPDATE_RGN_MAX = 256;
    const Buf = struct { hdr: w32.RGNDATAHEADER, rects: [UPDATE_RGN_MAX]w32.RECT };
    var buf: Buf = undefined;
    var n: usize = 0;
    update_rgn_probe = .{};
    if (w32.CreateRectRgn(0, 0, 0, 0)) |rgn| {
        defer _ = w32.DeleteObject(rgn);
        // A single-rect region is its box; only a complex one is worth reading.
        const kind = w32.GetUpdateRgn(hwnd, rgn, 0);
        update_rgn_probe.kind = kind;
        if (kind == 3) {
            const size = w32.GetRegionData(rgn, 0, null);
            update_rgn_probe.rects = if (size >= @sizeOf(w32.RGNDATAHEADER)) (size - @sizeOf(w32.RGNDATAHEADER)) / @sizeOf(w32.RECT) else 0;
            if (size >= @sizeOf(w32.RGNDATAHEADER) and size <= @sizeOf(Buf) and
                w32.GetRegionData(rgn, size, &buf) != 0)
                n = @min(@as(usize, buf.hdr.nCount), buf.rects.len);        }
    }
    return PaneDesk.alsoFromRegion(w32.RECT, out, buf.rects[0..n], box, ox, oy);
}

var header_resend_off_state: ?bool = null;

/// `GHOZTTY_HEADER_RESEND_OFF=1` stops a changed-only desk paint sending the
/// header bands again (T2835's negative control): a glass header's old ink
/// stays where the desk did not change.
fn headerResendOff() bool {
    if (header_resend_off_state == null)
        header_resend_off_state = std.process.hasNonEmptyEnvVarConstant("GHOZTTY_HEADER_RESEND_OFF");
    return header_resend_off_state.?;
}

/// The header bands a changed-only desk paint must send again (T2835), in
/// desk pixels (`area`-relative): every band on show now, and every band the
/// last paint had that is not one of them. Returns how many went into `out`.
fn headerBandsDirty(now: []const w32.RECT, last: []const w32.RECT, area: w32.RECT, out: []busy_light.Rect) usize {
    var n: usize = 0;
    const H = struct {
        fn put(o: []busy_light.Rect, k: *usize, r: w32.RECT, a: w32.RECT) void {
            if (k.* >= o.len or r.right <= r.left or r.bottom <= r.top) return;
            o[k.*] = .{ .left = r.left - a.left, .top = r.top - a.top, .right = r.right - a.left, .bottom = r.bottom - a.top };
            k.* += 1;
        }
    };
    for (now) |r| H.put(out, &n, r, area);
    for (last) |r| {
        for (now) |q| {
            if (std.meta.eql(q, r)) break;
        } else H.put(out, &n, r, area);
    }
    return n;
}

test "T2835: header bands to resend are this paint's and the last one's, once each, in desk pixels" {
    const area: w32.RECT = .{ .left = 10, .top = 20, .right = 1000, .bottom = 700 };
    const a: w32.RECT = .{ .left = 100, .top = 60, .right = 560, .bottom = 90 };
    const wide: w32.RECT = .{ .left = 100, .top = 60, .right = 1040, .bottom = 90 };
    const b: w32.RECT = .{ .left = 580, .top = 60, .right = 1040, .bottom = 90 };
    var out: [8]busy_light.Rect = undefined;
    // A pane closed: the left band widened over where both were.
    const n = headerBandsDirty(&.{wide}, &.{ a, b }, area, &out);
    try std.testing.expectEqual(@as(usize, 3), n);
    try std.testing.expectEqual(busy_light.Rect{ .left = 90, .top = 40, .right = 1030, .bottom = 70 }, out[0]);
    try std.testing.expectEqual(busy_light.Rect{ .left = 90, .top = 40, .right = 550, .bottom = 70 }, out[1]);
    // Nothing moved: each band once, not twice.
    try std.testing.expectEqual(@as(usize, 2), headerBandsDirty(&.{ a, b }, &.{ a, b }, area, &out));
    // Rearrange mode went off: the old bands still go out once more.
    try std.testing.expectEqual(@as(usize, 2), headerBandsDirty(&.{}, &.{ a, b }, area, &out));
    // An empty band adds nothing, and `out` is never overrun.
    var one: [1]busy_light.Rect = undefined;
    try std.testing.expectEqual(@as(usize, 1), headerBandsDirty(&.{ a, b }, &.{}, area, &one));
    try std.testing.expectEqual(@as(usize, 0), headerBandsDirty(&.{.{ .left = 5, .top = 5, .right = 5, .bottom = 9 }}, &.{}, area, &out));
}

/// The elevated style's window-owned pixels (T1831): the ocean desk over the
/// whole content area, and on it a raised card - shadow, antialiased rounded
/// corners in the terminal's background, hairline rim - for every pane the
/// grid shows. The pane children sit on top (`WS_CLIPCHILDREN` keeps the blit
/// off them), each clipped to its card by `applyCardRegions`.
///
/// A visible pane's card is its whole slot, header and banner band included:
/// on Mac those are inside the pane's card too.
fn paintPaneDesk(self: *Window, hdc: w32.HDC) void {
    if (self.hwnd) |hw| resizeTrace("desk-enter", hw);
    // T2843: the prelude's steps on the QPC clock, under the stack trace.
    const pre_traced = stackTraceOn();
    var pre: [9]i64 = [_]i64{0} ** 9;
    if (pre_traced) _ = w32.QueryPerformanceCounter(&pre[0]);
    // The whole desk, the sidebar's column included (T1850): the window's
    // blit cannot reach under the sidebar child, but the gradient has to be
    // laid out across the full width for the sidebar's slice of it to join
    // the grid's seamlessly.
    const area = self.deskRect();
    const w = area.right - area.left;
    const h = area.bottom - area.top;
    if (w <= 0 or h <= 0) return;
    var slots: [MAX_DRAG_NODES]PaneSlot = undefined;
    const n = self.deskSlots(&slots);
    // One slot past the panes' for the sidebar's card (T1894).
    var cards: [MAX_DRAG_NODES + 1]pane_elevation.Card = undefined;
    const pal = self.chromePalette();
    // A header band is a GDI painter over the desk (T2509): on the compositor
    // it paints the desk's overlay (T2544).
    var headers = false;
    var bands_now: [MAX_DRAG_NODES]w32.RECT = undefined;
    var nbn: usize = 0;
    for (slots[0..n], 0..) |slot, i| {
        cards[i] = .{
            .left = slot.rect.left - area.left,
            .top = slot.rect.top - area.top,
            .right = slot.rect.right - area.left,
            .bottom = slot.rect.bottom - area.top,
        };
        // The card takes the colours of what sits at its edges (T1851): a
        // header band's or a viewer's nav bar across the top, a viewer's
        // page below - so its corners are curves in those colours, not a
        // terminal-coloured rim round them.
        const inner = self.cardInner(slot.rect);
        if (self.rearrangeHeaderFor(slot.rect)) |l| {
            headers = true;
            bands_now[nbn] = toWinRect(l.band);
            nbn += 1;
            cards[i].head = self.rearrangeBandRgb(slot.view, pal);
            cards[i].head_bottom = l.band.bottom - area.top;
            cards[i].head_glass = self.rearrangeBandGlass(slot.view);
        }
        if (slot.view.viewer()) |v| {
            const cc = v.cardColors();
            cards[i].fill = cc.fill;
            if (cards[i].head == null) if (cc.head) |hc| {
                cards[i].head = hc;
                cards[i].head_bottom = inner.top + cc.head_px - area.top;
                cards[i].head_glass = cc.head_glass;
            };
        }
    }
    // The focused card's glow (T1834), and mid-fade the one it is leaving.
    var glows: [2]pane_elevation.Glow = undefined;
    var ng: usize = 0;
    const level = pane_elevation.fadeLevel(std.time.milliTimestamp() - self.glow_t0_ms);
    for (slots[0..n], 0..) |slot, i| {
        if (ng >= glows.len) break;
        if (self.glow_to != null and slot.view == self.glow_to.?) {
            glows[ng] = .{ .card = i, .level = level };
            ng += 1;
        } else if (self.glow_from != null and slot.view == self.glow_from.? and level < 1) {
            glows[ng] = .{ .card = i, .level = 1 - level };
            ng += 1;
        }
    }
    const bg = self.app.config.background;
    const fill: color_math.Rgb = .{ .r = bg.r, .g = bg.g, .b = bg.b };
    const glass = self.paneGlass();
    // Each busy pane's light (T1899), round its whole card.
    var lights: [PaneDesk.MAX_LIGHTS]PaneDesk.Light = undefined;
    var nl: usize = 0;
    // Which cards carry a light: theirs is the desk's ring, so they never
    // ride whole (T2793).
    var lit_cards = [_]bool{false} ** MAX_DRAG_NODES;
    const now = std.time.milliTimestamp();
    for (slots[0..n], 0..) |slot, i| {
        if (nl >= lights.len) break;
        const r = busyReportFor(slot.view, now) orelse continue;
        const shape = busy_light.shapeFor(r) orelse continue;
        lit_cards[i] = true;
        lights[nl] = .{
            .key = @intFromPtr(slot.view),
            .card = cards[i],
            .shape = shape,
            .color = busy_light.lightColor(r.state, color_math.isLight(fill)),
        };
        nl += 1;
    }
    // A glass desk runs up under the chrome (T1886), whose painters lay
    // their own slice of it under the tabs and the title: the blit stops at
    // the chrome's bottom edge so it never paints over them.
    const desk_dc = self.desk_hdc orelse hdc;
    // In an elevated hero tab (T2104/T2149) the carousel lays its own band over
    // the desk, and a running slide owns the hero pane's pixels: the desk paint
    // stays off both, or a layout's `GetDC` pass would wipe them until the
    // next WM_PAINT.
    const hero_split: ?hero_math.Split = if (self.tab_count > 0 and self.tab_hero_active[self.active_tab])
        HeroCarousel.splitRects(self, self.heroRect())
    else
        null;
    const saved = if (area.top < self.chromeHeight() or hero_split != null) w32.SaveDC(desk_dc) else 0;
    defer if (saved != 0) {
        _ = w32.RestoreDC(desk_dc, saved);
    };
    if (saved != 0) _ = w32.IntersectClipRect(desk_dc, area.left, @max(area.top, self.chromeHeight()), area.right, area.bottom);
    if (hero_split) |sp| {
        _ = w32.ExcludeClipRect(desk_dc, sp.divider.left, sp.carousel.top, sp.carousel.right, sp.carousel.bottom);
        if (self.heroSlidePainted()) _ = w32.ExcludeClipRect(desk_dc, sp.hero.left, sp.hero.top, sp.hero.right, sp.hero.bottom);
    }
    // The tucked panes' strips (T2121): laid on the desk, bottom first, so
    // their corners are a card's antialiased curve and each blade's run-side
    // corners lie under the one in front (T2283); `paintStackStrips` lays the
    // names on after.
    var tucked: [MAX_DRAG_NODES]TuckedStrip = undefined;
    const nt = self.tuckedStrips(&tucked);
    var bands: [MAX_DRAG_NODES]pane_stack_strip.Band = undefined;
    const strip_bg = self.stripBackground();
    for (tucked[0..nt], 0..) |s, i| {
        const hovered = if (self.strip_hover) |hv| hv == s.view else false;
        bands[i] = .{
            .tab = .{
                .left = s.tab.left - area.left,
                .top = s.tab.top - area.top,
                .right = s.tab.right - area.left,
                .bottom = s.tab.bottom - area.top,
            },
            .axis = s.axis,
            // The desk is the card style's: the strip is the card (T2519).
            .rgb = pane_stack_strip.faceRgb(strip_bg, hovered, true),
            // A glass card's strip is its sheet (T2160, T2505) - every
            // pane's is the same since T2281.
            .glass = if (glass) .{ .bg = strip_bg, .sheet = .{} } else null,
            .leads = s.leads,
            .collapse = s.glide orelse 1,
            .band = s.glide == null,
        };
    }
    // A card gliding into or out of its strip trades its own shadow for the
    // blade's (T2307; Mac mixes one into the other by the collapse).
    for (slots[0..n], 0..) |slot, i| {
        const g = self.stripGlide(pane_stack_grid.viewId(slot.view)) orelse continue;
        cards[i].shadow = 1 - g.collapse;
    }
    // The sidebar's card (T1894), last so the panes' glow and light indices
    // stand: its column paints the card and the shadow inside it, but cannot
    // reach the grid margin its trailing shadow falls on. Every shadow goes
    // down before any card, so this one never lands on a pane's card, and its
    // own fill is under the sidebar child, which the blit does not reach.
    var nc = n;
    if (self.sidebar) |sb| if (sb.deskCard()) |r| {
        cards[nc] = .{
            .left = r.left - area.left,
            .top = r.top - area.top,
            .right = r.right - area.left,
            .bottom = r.bottom - area.top,
        };
        nc += 1;
    };
    if (pre_traced) _ = w32.QueryPerformanceCounter(&pre[1]);
    // The hovered or dragged gutter's accent bar (T2253).
    const bar: ?PaneDesk.Bar = blk: {
        var grid = self.stackGrid();
        defer if (grid) |*g| g.deinit();
        const lit = self.litGutterBar(if (grid) |*g| g else null) orelse break :blk null;
        // The dragged gutter's bar drawn into the desk (T4330), for the
        // commit-coherence oracle.
        if (self.dragging_split and commit_coherence.enabled()) if (grid) |*g| if (gridDivider(g, self.drag_split_handle)) |gi|
            self.stageDeskGutterOracle(winRect(g.dividerGutter(gi)));
        break :blk .{
            .core = .{
                .left = lit.core.left - area.left,
                .top = lit.core.top - area.top,
                .right = lit.core.right - area.left,
                .bottom = lit.core.bottom - area.top,
            },
            .color = lit.color,
            .strength = lit.strength,
        };
    };
    if (pre_traced) _ = w32.QueryPerformanceCounter(&pre[2]);
    // A paint that blits only what changed (T2454) also blits whatever the
    // window holds invalid right now - a region cut or a child's move this
    // pass made - which its caller is about to validate. A hero tab's split
    // is clipped out of the desk, so it blits the whole desk as before.
    self.pane_desk.also_blit = &.{};
    if (self.pane_desk.blit_changed_only) {
        if (hero_split != null) {
            self.pane_desk.blit_changed_only = false;
        } else if (self.hwnd) |hw| {
            const na = updateRegionRects(hw, &self.pane_desk.also_buf, area.left, area.top);
            self.pane_desk.also_blit = self.pane_desk.also_buf[0..na];
        }
    }
    // Every header band, where it is and where it was (T2835): the paint
    // after this lays the headers' ink again, and on glass nothing under it
    // but the desk.
    var header_dirty: [MAX_DRAG_NODES * 2]busy_light.Rect = undefined;
    const nhd = headerBandsDirty(bands_now[0..nbn], self.header_bands_last[0..self.header_bands_last_n], area, &header_dirty);
    @memcpy(self.header_bands_last[0..nbn], bands_now[0..nbn]);
    self.header_bands_last_n = nbn;
    if (self.pane_desk.blit_changed_only and nhd > 0 and !headerResendOff()) {
        var all: [PaneDesk.ALSO_MAX + MAX_DRAG_NODES * 2]busy_light.Rect = undefined;
        const prior = self.pane_desk.also_blit;
        @memcpy(all[0..prior.len], prior);
        @memcpy(all[prior.len..][0..nhd], header_dirty[0..nhd]);
        const none: busy_light.Rect = .{ .left = 0, .top = 0, .right = 0, .bottom = 0 };
        const na = PaneDesk.alsoFromRegion(busy_light.Rect, &self.pane_desk.also_buf, all[0 .. prior.len + nhd], none, 0, 0);
        self.pane_desk.also_blit = self.pane_desk.also_buf[0..na];
    }
    // The strips' names go out in the desk's own blit (T2485): laid by
    // `paintStackStrips` after it, the bands could be composited nameless.
    var name_rects: [MAX_DRAG_NODES]busy_light.Rect = undefined;
    var nn: usize = 0;
    for (tucked[0..nt]) |s| {
        if (s.glide != null) continue;
        name_rects[nn] = .{ .left = s.tab.left - area.left, .top = s.tab.top - area.top, .right = s.tab.right - area.left, .bottom = s.tab.bottom - area.top };
        nn += 1;
    }
    self.pane_desk.names = if (nn > 0) .{ .ctx = self, .rects = name_rects[0..nn], .draw = drawDeskStripNames, .lay = layDeskStripNames } else null;
    defer self.pane_desk.names = null;
    // The desk as the chrome host's bottom visual (T2509): the paint then
    // uploads what changed instead of blitting. What GDI draws over it goes
    // to the desk's overlay (T2544); a host whose overlay failed keeps such a
    // window's desk on GDI.
    const over = headers or hero_split != null;
    // A translucent window's painters over the desk stay on GDI with it: the
    // overlay would carry their pixels at GDI's zero alpha (T2541).
    const eligible = if (self.deskOpacity() != null) !over else (!over or self.overlayAvailable());
    if (pre_traced) _ = w32.QueryPerformanceCounter(&pre[3]);
    const on_visual = self.deskOnVisual(area, eligible);
    if (on_visual) self.clearUnderDesk(area);
    self.over_desk = on_visual and over;
    if (pre_traced) _ = w32.QueryPerformanceCounter(&pre[4]);
    if (on_visual) self.overlayPrepare(desk_dc, area, hero_split, over);
    // The overlay's version (T2835): every header band, where it is and where
    // it was, goes back to the desk before the headers are laid again. A
    // changed-only paint erases nothing of the overlay but what the desk
    // sends, and a whole paint erases only its clip - which under a divider
    // drag or a blade glide starts below the header row (T4384). Either way
    // the glass header, which lays no fill, drew its title over its own last
    // one: a smeared, double-struck title through the whole glide.
    if (on_visual and over and !headerResendOff()) for (header_dirty[0..nhd]) |r|
        self.desk_overlay.erase(.{ .left = r.left, .top = r.top, .right = r.right, .bottom = r.bottom }, self.overlay_keep[0..self.overlay_keep_n]);
    if (pre_traced) _ = w32.QueryPerformanceCounter(&pre[5]);
    self.pane_desk.sink = if (on_visual) .{ .ctx = self, .upload = deskSinkUpload, .lights = lightsSinkUpload } else null;
    defer self.pane_desk.sink = null;
    // On the compositor the glow is its own layers over a desk composed
    // without it (T2574), so a focus move fades there and repaints nothing.
    // Only while a fade runs, though (T2843): at rest the desk composes the
    // glow itself, below.
    const glow_capable = on_visual and self.glowOnCompositor();
    // And the busy lights go over those layers (T2626), as the window draws
    // them over the glow: a ring left in the desk sat under them.
    self.syncLightsApart(glow_capable);
    const style: pane_elevation.CardStyle = .{
        .fill = fill,
        .is_light = color_math.isLight(fill),
        .scale = self.scale,
        .glass = glass,
        .glows = if (glow_capable) glows[0..0] else glows[0..ng],
    };
    // Each tree pane's card shadow as its own visual (T2741), riding with the
    // pane's: a card whose shadow went up is composed without it. Only over
    // a desk on the compositor with nothing GDI-drawn over it - a header band
    // or a hero split would be painted over a shadow it never had, and so
    // would a lit gutter bar, which the compose lays over every shadow. The
    // tucked strips' bands go down after the cards too, so a layer keeps off
    // them as it keeps off the other cards.
    var keep_off: [MAX_DRAG_NODES * 2 + 1]pane_elevation.Card = undefined;
    var nk: usize = 0;
    for (cards[0..nc]) |c| {
        keep_off[nk] = c;
        nk += 1;
    }
    for (bands[0..nt]) |b| {
        if (!b.band or nk >= keep_off.len) continue;
        keep_off[nk] = .{ .left = b.tab.left, .top = b.tab.top, .right = b.tab.right, .bottom = b.tab.bottom };
        nk += 1;
    }
    // The glow layers go over the card layers (T2793), so each is unblended
    // against the picture under it with every shadow in it - the cards as
    // they are before their shadows leave the desk for those layers.
    var glow_cards: [MAX_DRAG_NODES + 1]pane_elevation.Card = undefined;
    @memcpy(glow_cards[0..nc], cards[0..nc]);
    var whole = [_]bool{false} ** MAX_DRAG_NODES;
    if (pre_traced) _ = w32.QueryPerformanceCounter(&pre[6]);
    // A glass card's body is composed over the desk where it lies (T2833):
    // the plain gradient this paint lays, which `paint` below finds cached.
    const body_desk: ?shadow_layer.Desk = if (glass) blk: {
        const d = self.pane_desk.backdrop(w, h, style.is_light, self.desk_variant) orelse break :blk null;
        break :blk .{ .pixels = d.pixels, .w = d.w, .h = d.h, .gen = d.gen };
    } else null;
    self.syncTreeShadows(slots[0..n], cards[0..n], keep_off[0..nk], style, on_visual and !over and bar == null, glow_capable, lit_cards[0..n], whole[0..n], body_desk);
    if (pre_traced) _ = w32.QueryPerformanceCounter(&pre[7]);
    // A card riding whole is its layer's (T2793): the desk composes without
    // it, so its memo holds while only such cards move. It stays in
    // `keep_off`, so every other layer still keeps off it, and in
    // `glow_cards` for the glow layers, which are indexed by slot.
    var desk_cards: [MAX_DRAG_NODES + 1]pane_elevation.Card = undefined;
    var nd: usize = 0;
    for (cards[0..nc], 0..) |c, i| {
        if (i < n and whole[i]) continue;
        desk_cards[nd] = c;
        nd += 1;
    }
    // At rest the glow is the desk's (T2843), as on GDI: a layer is there
    // for the compositor to FADE, and with no fade running it only cost a
    // second compose of every pixel the glow reaches that a paint changed -
    // on a fold glide, the band the lit card's moving edge sweeps, on every
    // tick. The glow is the card's backmost layer (`paintCardsWith`), so the
    // shadow and card layers over the desk lie over it in the order they
    // would be composed. Not for a lit card riding whole: the desk composes
    // without it, so its glow stays a layer.
    var desk_glows: [2]pane_elevation.Glow = undefined;
    const glow_layers = glow_capable and !self.glowAtRest(glows[0..ng], whole[0..n], &desk_glows);
    var desk_style = style;
    if (glow_capable and !glow_layers) desk_style.glows = desk_glows[0..ng];
    self.noteDeskFullCards(slots[0..n], glow_cards[0..n], whole[0..n]);
    // Each resting strip's blade shadow as its own layer (T2796), over the
    // card layers, on the same terms as theirs: the desk composes those
    // strips without it. `bands` keeps every blade for the glow layers,
    // which unblend against the picture with every shadow in it.
    var desk_bands: [MAX_DRAG_NODES]pane_stack_strip.Band = undefined;
    @memcpy(desk_bands[0..nt], bands[0..nt]);
    self.syncBladeRides(desk_bands[0..nt], tucked[0..nt], style, on_visual and !over and bar == null);
    if (pre_traced) {
        _ = w32.QueryPerformanceCounter(&pre[8]);
        stackTrace("stack trace deskpre slots={d} bar={d} also={d} visual={d} overlay={d} lights={d} shadows={d} blades={d}", .{ pre[1] - pre[0], pre[2] - pre[1], pre[3] - pre[2], pre[4] - pre[3], pre[5] - pre[4], pre[6] - pre[5], pre[7] - pre[6], pre[8] - pre[7] });
    }
    if (self.hwnd) |hw| resizeTrace("desk-pre", hw);
    self.pane_desk.paint(desk_dc, area.left, area.top, w, h, desk_cards[0..nd], desk_bands[0..nt], desk_style, self.desk_variant, lights[0..nl], self.busyHead(), bar, self.deskOpacity());
    if (self.hwnd) |hw| resizeTrace("desk-paint", hw);
    if (glow_layers) self.syncGlowLayers(slots[0..n], glow_cards[0..nc], bands[0..nt], style, bar) else {
        if (glow_capable) for (self.glow_layers) |g| {
            if (g.view == null) continue;
            log.info("focus glow at rest in the desk glows={d}", .{ng});
            break;
        };
        self.dropGlowLayers();
    }
    if (self.hwnd) |hw| resizeTrace("desk-glow", hw);
    if (stackTraceOn()) _ = w32.QueryPerformanceCounter(&moved_band_stamps.glow);
    // On the compositor the visual already lies under every pane.
    if (hero_split == null and self.deskOpacity() == null and !on_visual) self.paintDeskUnderPanes(slots[0..n], area, name_rects[0..nn]);
    // The corners a drag's visual clip cut away show the pane's own surface
    // (T2933); the desk goes there too.
    if (!on_visual) self.paintDragCardCorners(area);
    if (self.hwnd) |hw| resizeTrace("desk-under", hw);
    if (stackTraceOn()) _ = w32.QueryPerformanceCounter(&moved_band_stamps.under);
    self.syncGlassBackdrops(slots[0..n], area, glass, color_math.isLight(fill));
    if (stackTraceOn()) _ = w32.QueryPerformanceCounter(&moved_band_stamps.glass);
    if (self.hwnd) |hw| resizeTrace("desk-glass", hw);
    if (self.sidebar) |sb| sb.deskPainted(self.pane_desk.desk_gen);
}

/// Count a desk paint in which a card the desk lays at its full share moved
/// or arrived (T2793) - `cards` before their shadows left for layers, so a
/// card trading its shadow for a strip's (share below 1) is not one - and
/// remember this paint's such cards for the next.
fn noteDeskFullCards(self: *Window, slots: []const PaneSlot, cards: []const pane_elevation.Card, whole: []const bool) void {
    var next: [MAX_DRAG_NODES]@TypeOf(self.desk_full_cards[0]) = undefined;
    var nn: usize = 0;
    var moved = false;
    for (slots, cards, whole) |sl, c, wh| {
        if (wh or c.shadow < 1 or nn >= next.len) continue;
        next[nn] = .{ .view = sl.view, .card = c };
        nn += 1;
        const was = for (self.desk_full_cards[0..self.desk_full_n]) |e| {
            if (e.view == sl.view) break e.card;
        } else null;
        if (was) |w| {
            if (w.left != c.left or w.top != c.top or w.right != c.right or w.bottom != c.bottom) moved = true;
        } else moved = true;
    }
    if (moved) self.desk_full_moves +%= 1;
    @memcpy(self.desk_full_cards[0..nn], next[0..nn]);
    self.desk_full_n = nn;
}

/// Whether this paint's desk goes to the chrome host's visual (T2509),
/// placed at `area` and clipped below the caption the way the GDI blit is.
/// `eligible` is the caller's half: no GDI painter over the desk this paint.
/// A window that stops qualifying takes the desk back to GDI, whole.
fn deskOnVisual(self: *Window, area: w32.RECT, eligible: bool) bool {
    const host = if (self.chrome_host) |*h| h else return false;
    if (self.desk_printing) {
        // The visual will not hear about what this paint composes.
        if (host.deskLive()) self.pane_desk.forget();
        return false;
    }
    // The flat desk's picture is not the elevated one (T2545).
    if (self.flat_live) self.deskOffVisual();
    if (eligible and host.deskAvailable()) {
        const clip: chrome_comp.Rect = .{
            .left = area.left,
            .top = @max(area.top, self.chromeHeight()),
            .right = area.right,
            .bottom = area.bottom,
        };
        if (host.deskPlace(area.left, area.top, clip)) |_| return true else |_| self.deskVisualFailed();
    }
    self.deskOffVisual();
    return false;
}

/// The desk back on GDI: the visual goes, and the next paint composes and
/// blits the whole picture into a window that never kept it.
pub fn deskOffVisual(self: *Window) void {
    self.flat_live = false;
    const host = if (self.chrome_host) |*h| h else return;
    if (!host.deskLive()) return;
    const had_cap = host.capLive();
    host.deskHide();
    self.pane_desk.forget();
    // The lights' layer went with the desk (T2626): their next frame draws
    // them into the GDI desk again.
    _ = self.pane_desk.setLightsApart(false);
    self.desk_overlay.reset();
    self.over_desk = false;
    self.desk_cleared = null;
    self.desk_backstop = null;
    const area = self.deskRect();
    if (self.hwnd) |hw| {
        _ = w32.InvalidateRect(hw, &area, 0);
        // The caption band went with it, and the window's own band was never
        // painted while it was up. A paint already under way blits it whole
        // (`captionBandFinish`); one that comes later only reaches its clip.
        if (had_cap) {
            const band: w32.RECT = .{ .left = 0, .top = 0, .right = area.right, .bottom = self.chromeHeight() };
            _ = w32.InvalidateRect(hw, &band, 0);
        }
    }
}

/// A translucent window's own pixels under its desk visual, made fully
/// transparent (T2541). The visual's desk is premultiplied and composes over
/// them, so whatever they still held - the GDI desk it replaced, a strip a
/// resize uncovered - would show through it at 1 - opacity. A new area, or
/// the visual's first paint, clears the whole of it through its own DC; any
/// other paint that is not blitting only what changed clears its own clip.
/// The caption band is not the desk's and is left as it is.
fn clearUnderDesk(self: *Window, area: w32.RECT) void {
    const hwnd = self.hwnd orelse return;
    const r: w32.RECT = .{ .left = area.left, .top = @max(area.top, self.chromeHeight()), .right = area.right, .bottom = area.bottom };
    if (r.right <= r.left or r.bottom <= r.top) return;
    if (self.deskOpacity() == null) return self.backstopUnderDesk(hwnd, r);
    const brush = w32.GetStockObject(w32.BLACK_BRUSH) orelse return;
    const whole = if (self.desk_cleared) |c| !std.meta.eql(c, r) else true;
    if (whole) {
        const dc = w32.GetDCEx(hwnd, null, w32.DCX_CACHE | w32.DCX_CLIPSIBLINGS | w32.DCX_CLIPCHILDREN) orelse return;
        defer _ = w32.ReleaseDC(hwnd, dc);
        // GDI writes a zero alpha byte: black at zero is premultiplied clear.
        _ = w32.FillRect(dc, &r, @ptrCast(brush));
        if (self.desk_cleared == null) log.info("chrome desk visual over a translucent window: cleared {d}x{d} under it", .{ r.right - r.left, r.bottom - r.top });
        self.desk_cleared = r;
        return;
    }
    if (self.pane_desk.blit_changed_only) return;
    const dc = self.desk_hdc orelse return;
    _ = w32.FillRect(dc, &r, @ptrCast(brush));
}

/// An opaque window's own pixels under its desk visual, given the terminal
/// background where they were never painted (T2831) - the colour a window
/// with no redirection surface gets from its backstop visual. The window
/// erases nothing and its desk paint uploads to the visual, so what a window
/// grows into held DWM's default white, and every hole in the visual tree
/// showed it: a card's edge column, the room a stack glide opens between its
/// cards. Only the newly grown bands are filled (`deskBackstopFill`), so a
/// paint that changed no size fills nothing.
///
/// The fill reaches under a pane child only when that pane is on the tree
/// (`Surface.tree_visual`): its pixels are its visual, so its window's share
/// of this surface never holds a frame - and that share is where the film's
/// white was (a card's edge column, and what a gliding card's visual leaves
/// behind while its window stays put). Every other child - a pane presenting
/// into its window, a viewer, the sidebar - is clipped out, so a frame it
/// already drew is never painted over (the T1031 rule).
fn backstopUnderDesk(self: *Window, hwnd: w32.HWND, r: w32.RECT) void {
    // With no redirection surface there are no such pixels: the backstop
    // visual is the floor.
    if (self.noredir) return;
    // The film's negative control (comp-glide-hold-onscreen.ps1 -NoBackstop,
    // debug builds): the surface stays as DWM grew it.
    if (desk_nobackstop_state == null) desk_nobackstop_state = chrome_comp.debugKnob("GHOZTTY_DESK_NOBACKSTOP");
    if (desk_nobackstop_state.?) return;
    const now: resize_paint.DeskRect = .{ .left = r.left, .top = r.top, .right = r.right, .bottom = r.bottom };
    const fill = resize_paint.deskBackstopFill(self.desk_backstop, now);
    self.desk_backstop = now;
    if (fill.len == 0) return;
    const brush = self.app.bg_brush orelse return;
    const dc = w32.GetDCEx(hwnd, null, w32.DCX_CACHE | w32.DCX_CLIPSIBLINGS) orelse return;
    defer _ = w32.ReleaseDC(hwnd, dc);
    var child = w32.GetWindow(hwnd, w32.GW_CHILD);
    while (child) |c| : (child = w32.GetWindow(c, w32.GW_HWNDNEXT)) {
        if (w32.IsWindowVisible(c) == 0 or self.isTreePaneWindow(c)) continue;
        var wr: w32.RECT = undefined;
        if (w32.GetWindowRect(c, &wr) == 0) continue;
        var pts = [2]w32.POINT{ .{ .x = wr.left, .y = wr.top }, .{ .x = wr.right, .y = wr.bottom } };
        _ = w32.MapWindowPoints(null, hwnd, &pts, 2);
        _ = w32.ExcludeClipRect(dc, pts[0].x, pts[0].y, pts[1].x, pts[1].y);
    }
    for (fill.rects[0..fill.len]) |b| {
        const rc: w32.RECT = .{ .left = b.left, .top = b.top, .right = b.right, .bottom = b.bottom };
        _ = w32.FillRect(dc, &rc, brush);
    }
    log.debug("desk backstop under the visual: {d} band(s), desk {d}x{d}", .{ fill.len, r.right - r.left, r.bottom - r.top });
}

var desk_nobackstop_state: ?bool = null;

/// Whether `h` is the window of a pane whose pixels are a visual of this
/// window's tree (T2831), in any tab.
fn isTreePaneWindow(self: *Window, h: w32.HWND) bool {
    for (0..self.tab_count) |tab| {
        var it = self.tab_trees[tab].iterator();
        while (it.next()) |entry| {
            const sf = entry.view.surface() orelse continue;
            if (sf.hwnd == h) return sf.tree_visual != null;
        }
    }
    return false;
}

/// The flat style's window-owned pixels, in paint order (T2545): the
/// gutters, their lines and bar, the pane headers (T4427), then the strips of
/// tucked panes over them - the order the paint cycle lays them in.
fn paintFlatBands(self: *Window, hdc: w32.HDC) void {
    self.paintDividers(hdc);
    self.paintRearrangeHeaders(hdc);
    self.paintStackStrips(hdc);
}

/// Whether the flat style's pixels can ride the desk visual (T2545). Not under
/// a hero tab's carousel (GDI) or on a translucent window (alpha-resolved as
/// one). The pane headers ride it with the bands (T4427): the flat desk mirrors
/// the window's own pixels, and with no redirection surface the visual is the
/// only place a header, or the caption band beside it, can be seen at all.
pub fn flatEligible(self: *Window) bool {
    if (self.tab_count == 0 or self.deskOpacity() != null) return false;
    if (chrome_comp.flatHeadersGdi() and self.rearrangeHeadersBox() != null) return false;
    return !self.tab_hero_active[self.active_tab];
}

/// Run a flat painter over the flat desk (T2545) instead of the window, and
/// send what it changed to the desk visual; false when the window paints
/// it as it always has. `ref`'s clip is the painter's: its clip region when
/// it has one (the vacated-gutter clear's exclusions), else its clip box.
/// Only `bands` - the band paint itself - may put the flat desk on the
/// compositor; the clears in between just follow it there.
pub fn flatPass(self: *Window, ref: w32.HDC, comptime painter: fn (*Window, w32.HDC) void, bands: bool) bool {
    const host = if (self.chrome_host) |*h| h else return false;
    // The caller's DC wants the pixels; the visual is left as it is.
    if (self.desk_printing or self.paneStyle() == .elevated) return false;
    if (!bands and !self.flat_live) return false;
    if (!self.flatEligible() or !host.deskAvailable()) {
        if (self.flat_live) self.deskOffVisual();
        return false;
    }
    const area = self.deskRect();
    const w = area.right - area.left;
    const h = area.bottom - area.top;
    if (w <= 0 or h <= 0) return false;
    // Taking the visual over from the elevated desk: its picture goes first.
    if (!self.flat_live and host.deskLive()) self.deskOffVisual();
    const fd = &self.flat_desk;
    if (!self.flat_live or !host.deskLive()) fd.valid = false;
    const dc = fd.ensure(ref, area.left, area.top, w, h) orelse {
        if (self.flat_live) self.deskOffVisual();
        return false;
    };
    const clip: chrome_comp.Rect = .{ .left = area.left, .top = @max(area.top, self.chromeHeight()), .right = area.right, .bottom = area.bottom };
    host.deskPlace(area.left, area.top, clip) catch {
        self.deskVisualFailed();
        return false;
    };
    host.deskPremultiplied(false);
    if (!self.flat_live) log.info("chrome flat desk on the desk visual: {d}x{d}", .{ w, h });
    self.flat_live = true;
    if (!fd.valid) {
        // New, moved, or back from GDI: every pixel of it, from scratch.
        const saved = w32.SaveDC(dc);
        _ = w32.SetViewportOrgEx(dc, -area.left, -area.top, null);
        const bg = self.app.config.background;
        if (w32.CreateSolidBrush(w32.RGB(bg.r, bg.g, bg.b))) |brush| {
            _ = w32.FillRect(dc, &area, brush);
            _ = w32.DeleteObject(brush);
        }
        self.paintFlatBands(dc);
        if (saved != 0) _ = w32.RestoreDC(dc, saved);
        _ = w32.GdiFlush();
        host.deskUpload(fd.mirror.px, w, h, null) catch {
            self.deskVisualFailed();
            return false;
        };
        fd.synced();
        fd.valid = true;
        if (bands) return true;
    }
    var box: w32.RECT = undefined;
    if (self.clipBox(ref, &box) == 0) return true;
    if (box.right <= box.left or box.bottom <= box.top) return true;
    {
        const saved = w32.SaveDC(dc);
        defer if (saved != 0) {
            _ = w32.RestoreDC(dc, saved);
        };
        // The clip in the mirror's device pixels, then the painters in client
        // coordinates, as they draw into the window.
        if (w32.CreateRectRgn(0, 0, 0, 0)) |rgn| {
            defer _ = w32.DeleteObject(rgn);
            if (w32.GetClipRgn(ref, rgn) == 1) {
                _ = w32.OffsetRgn(rgn, -area.left, -area.top);
                _ = w32.SelectClipRgn(dc, rgn);
            } else _ = w32.IntersectClipRect(dc, box.left - area.left, box.top - area.top, box.right - area.left, box.bottom - area.top);
        }
        _ = w32.SetViewportOrgEx(dc, -area.left, -area.top, null);
        painter(self, dc);
    }
    _ = w32.GdiFlush();
    var buf: [64]chrome_comp.Rect = undefined;
    const rs = fd.changed(.{ .left = box.left - area.left, .top = box.top - area.top, .right = box.right - area.left, .bottom = box.bottom - area.top }, &buf);
    if (rs.len == 0 or host.flat_freeze) return true;
    const full = host.desk_full;
    host.deskUpload(fd.mirror.px, w, h, rs) catch {
        self.deskVisualFailed();
        return true;
    };
    // A new surface took the whole mirror, whatever `rs` said.
    if (host.desk_full != full) fd.synced();
    return true;
}

/// A step of the desk visual failed: say which, and leave this host's desk
/// on GDI rather than retrying on every paint.
fn deskVisualFailed(self: *Window) void {
    const host = if (self.chrome_host) |*h| h else return;
    const f = chrome_comp.Host.lastFailure();
    log.warn("chrome desk visual failed at {s}: hr=0x{x:0>8}; desk stays GDI", .{ f.stage, chrome_comp.hex(f.hr) });
    host.desk_failed = true;
    self.deskOffVisual();
}

/// The desk's `PaneDesk.Sink` hook: what changed, into the visual. Where it
/// lands, the overlay clears (T2544), as the GDI blit covers the painters.
fn deskSinkUpload(ctx: *anyopaque, px: []const u32, w: i32, h: i32, rects: ?[]const busy_light.Rect) void {
    deskSinkSend(@ptrCast(@alignCast(ctx)), px, w, h, rects, true);
}

/// A busy light's frame (T1899): into the visual, and the overlay stays.
/// Its GDI blit lays the rings over a header until the next paint draws the
/// header again, which is a flash rather than a picture.
pub fn deskSinkUploadLight(ctx: *anyopaque, px: []const u32, w: i32, h: i32, rects: ?[]const busy_light.Rect) void {
    deskSinkSend(@ptrCast(@alignCast(ctx)), px, w, h, rects, false);
}

/// Whether the busy lights go up as their own layer over the focus glow's
/// (T2626): while the glow is on the compositor, on an opaque window - a
/// translucent one's desk is `out`, re-premultiplied over the desk, and its
/// rings stay in it - and while no step of that layer has failed here.
fn syncLightsApart(self: *Window, glow_layers: bool) void {
    const host = if (self.chrome_host) |*h| h else {
        _ = self.pane_desk.setLightsApart(false);
        return;
    };
    const on = glow_layers and self.deskOpacity() == null and host.lightsAvailable();
    if (self.pane_desk.setLightsApart(on)) {
        log.debug("busy lights {s}", .{if (on) "on their own layer" else "in the desk"});
        if (!on) host.lightsHide();
    }
}

/// The desk's `PaneDesk.Sink.lights` hook (T2626): the rings' layer, or what
/// changed of it, into its visual; `w` = 0 takes it down. The overlay stays,
/// as for a light frame into the desk.
pub fn lightsSinkUpload(ctx: *anyopaque, px: []const u32, w: i32, h: i32, rects: ?[]const busy_light.Rect) void {
    const self: *Window = @ptrCast(@alignCast(ctx));
    const host = if (self.chrome_host) |*hh| hh else return;
    if (w == 0) return host.lightsHide();
    var buf: [64]chrome_comp.Rect = undefined;
    const rs: ?[]const chrome_comp.Rect = if (rects) |rr| blk: {
        if (rr.len > buf.len) break :blk null;
        for (rr, buf[0..rr.len]) |r, *o| o.* = .{ .left = r.left, .top = r.top, .right = r.right, .bottom = r.bottom };
        break :blk buf[0..rr.len];
    } else null;
    host.lightsUpload(px, w, h, rs) catch {
        // The rings go back into the desk at the next paint.
        const f = chrome_comp.Host.lastFailure();
        log.warn("busy lights layer failed at {s}: hr=0x{x:0>8}; the rings stay in the desk", .{ f.stage, chrome_comp.hex(f.hr) });
        host.lights_failed = true;
        host.lightsHide();
        if (self.hwnd) |hwnd| _ = w32.InvalidateRect(hwnd, null, 0);
    };
}

fn deskSinkSend(self: *Window, px: []const u32, w: i32, h: i32, rects: ?[]const busy_light.Rect, erase: bool) void {
    const host = if (self.chrome_host) |*hh| hh else return;
    var buf: [64]chrome_comp.Rect = undefined;
    const rs: ?[]const chrome_comp.Rect = if (rects) |rr| blk: {
        if (rr.len > buf.len) break :blk null;
        for (rr, buf[0..rr.len]) |r, *o| o.* = .{ .left = r.left, .top = r.top, .right = r.right, .bottom = r.bottom };
        break :blk buf[0..rr.len];
    } else null;
    const full = host.desk_full;
    const traced = stackTraceOn();
    if (traced) {
        sink_stamps = .{};
        chrome_comp.draw_stamps = .{ .on = true };
        _ = w32.QueryPerformanceCounter(&sink_stamps.in);
    }
    // A translucent window's desk is `out`, premultiplied (T2541).
    host.deskPremultiplied(self.deskOpacity() != null);
    host.deskUpload(px, w, h, rs) catch return self.deskVisualFailed();
    if (traced) {
        _ = w32.QueryPerformanceCounter(&sink_stamps.up);
        const ds = chrome_comp.draw_stamps;
        sink_stamps.begin = ds.begin;
        sink_stamps.update = ds.update;
        sink_stamps.end = ds.end;
        sink_stamps.draws = ds.n;
        chrome_comp.draw_stamps = .{};
    }
    // A new surface took the whole buffer, whatever `rs` said.
    const sent = if (host.desk_full != full) null else rs;
    if (traced) {
        if (sent) |ss| {
            sink_stamps.rects = @intCast(ss.len);
            for (ss) |r| sink_stamps.px += @as(i64, r.right - r.left) * (r.bottom - r.top);
        } else {
            sink_stamps.rects = -1;
            sink_stamps.px = @as(i64, w) * h;
        }
    }
    // With nothing painting over the desk the overlay is clear and hidden
    // (`overlayPrepare`), so nobody reads its mirror of the desk (T2843):
    // copying every upload into it was ~0.1 ms of each glide tick. It is
    // marked stale instead, and `overlayPrepare` sends the whole desk again
    // when a painter comes back.
    if (!self.over_desk and !overlayMirrorAlways()) {
        self.desk_overlay.deskSkipped();
    } else {
        self.desk_overlay.deskUploaded(px, w, h, sent, erase, self.overlay_keep[0..self.overlay_keep_n]) catch self.overlayFailed();
    }
    if (traced) _ = w32.QueryPerformanceCounter(&sink_stamps.mirror);
}

var overlay_mirror_always_state: ?bool = null;

/// `GHOZTTY_OVERLAY_MIRROR_ALWAYS=1`: the overlay mirrors every desk upload
/// whether or not anything paints over the desk, as before T2843 - the A/B
/// control arm.
fn overlayMirrorAlways() bool {
    if (overlay_mirror_always_state == null)
        overlay_mirror_always_state = std.process.hasNonEmptyEnvVarConstant("GHOZTTY_OVERLAY_MIRROR_ALWAYS");
    return overlay_mirror_always_state.?;
}

/// Whether this window's host can carry the overlay (T2544).
fn overlayAvailable(self: *const Window) bool {
    const host = if (self.chrome_host) |*h| h else return false;
    return !host.ovl_failed;
}

/// Before the desk's upload (T2544): where it sits, what its blit leaves
/// alone, and - with nothing painting over it any more - no overlay. A
/// paint that is not blitting only what changed covers the whole of `hdc`'s
/// clip with the desk on the GDI path, so the overlay clears there too: a
/// painter that lays no fill (a glass header's title) must draw over the
/// desk, not over its own last picture.
fn overlayPrepare(self: *Window, hdc: w32.HDC, area: w32.RECT, hero_split: ?hero_math.Split, over: bool) void {
    const host = &self.chrome_host.?;
    if (!over) {
        if (host.ovlLive()) host.ovlHide();
        self.desk_overlay.clear();
        self.overlay_keep_n = 0;
        return;
    }
    if (self.overlay_origin[0] != area.left or self.overlay_origin[1] != area.top) {
        // Moved under its pixels: start the overlay over.
        self.overlay_origin = .{ area.left, area.top };
        self.desk_overlay.reset();
    }
    // The mirror lapsed while nothing painted over the desk (T2843): this
    // paint composes and sends the whole desk, so the painters after it
    // blend against what the visual holds. A paint that reused the last
    // picture could send nothing at all.
    if (self.desk_overlay.stale) self.pane_desk.forget();
    var keep: [2]chrome_comp.Rect = undefined;
    var n: usize = 0;
    if (hero_split) |sp| {
        keep[n] = .{ .left = sp.divider.left - area.left, .top = sp.carousel.top - area.top, .right = sp.carousel.right - area.left, .bottom = sp.carousel.bottom - area.top };
        n += 1;
        if (self.heroSlidePainted()) {
            keep[n] = .{ .left = sp.hero.left - area.left, .top = sp.hero.top - area.top, .right = sp.hero.right - area.left, .bottom = sp.hero.bottom - area.top };
            n += 1;
        }
    }
    // What was kept and is not now (a slide that ended, a carousel that
    // moved) is the desk's again, which the GDI blit would have laid there.
    for (self.overlay_keep[0..self.overlay_keep_n]) |old| {
        for (keep[0..n]) |k| {
            if (std.meta.eql(k, old)) break;
        } else self.desk_overlay.erase(old, keep[0..n]);
    }
    self.overlay_keep = keep;
    self.overlay_keep_n = n;
    if (!self.pane_desk.blit_changed_only) {
        var box: w32.RECT = undefined;
        if (self.clipBox(hdc, &box) != 0) self.desk_overlay.erase(.{
            .left = box.left - area.left,
            .top = box.top - area.top,
            .right = box.right - area.left,
            .bottom = box.bottom - area.top,
        }, keep[0..n]);
    }
}

/// The overlay failed (T2544): say where, and put this host's desk back on
/// GDI while anything paints over it, where the painters reach the window.
fn overlayFailed(self: *Window) void {
    const host = if (self.chrome_host) |*h| h else return;
    const f = chrome_comp.Host.lastFailure();
    log.warn("chrome overlay visual failed at {s}: hr=0x{x:0>8}; desk stays GDI under painters", .{ f.stage, chrome_comp.hex(f.hr) });
    host.ovl_failed = true;
    host.ovlHide();
    self.desk_overlay.clear();
    if (self.over_desk) self.deskOffVisual();
}

/// Whether the painters over the desk paint its overlay this pass.
fn overlayRoute(self: *const Window) bool {
    const host = if (self.chrome_host) |*h| h else return false;
    return self.over_desk and !self.desk_printing and host.deskLive() and !host.ovl_failed and self.paneStyle() == .elevated;
}

/// Run `painter` over the desk's overlay (T2544): into a copy of what is on
/// screen over `clip` (client pixels) and everything a desk upload erased
/// since the last pass, then what it left different from the desk goes up.
/// A new overlay paints whole. `clip_bounds_painter` says `clip` holds every
/// pixel `painter` lays down, so the painting stays inside it and the rest of
/// what was erased is only uploaded (T4388, `chrome_comp.overlayPassRects`).
fn overlayPass(self: *Window, ref: w32.HDC, clip: ?chrome_comp.Rect, clip_bounds_painter: bool, comptime painter: fn (*Window, w32.HDC) void) void {
    const host = &self.chrome_host.?;
    const o = &self.desk_overlay;
    if (o.w <= 0 or o.h <= 0) return;
    const ox = self.overlay_origin[0];
    const oy = self.overlay_origin[1];
    const local: ?chrome_comp.Rect = if (clip) |c| .{ .left = c.left - ox, .top = c.top - oy, .right = c.right - ox, .bottom = c.bottom - oy } else null;
    const rects = chrome_comp.overlayPassRects(o.dirty, local, clip_bounds_painter, host.ovlLive(), o.w, o.h) orelse return;
    // Nothing of the painters' on the overlay: only the erased desk goes up.
    const r = rects.paint orelse {
        const dirty = o.takeDirty();
        host.ovlUpload(o.px.items, o.w, o.h, dirty) catch self.overlayFailed();
        return;
    };
    const dc = self.overlay_scratch.ensure(ref, o.w, o.h) orelse return self.overlayFailed();
    o.prefill(self.overlay_scratch.px, r);
    {
        const saved = w32.SaveDC(dc);
        defer _ = w32.RestoreDC(dc, saved);
        // The painters draw in client coordinates.
        _ = w32.SetViewportOrgEx(dc, -ox, -oy, null);
        _ = w32.IntersectClipRect(dc, r.left + ox, r.top + oy, r.right + ox, r.bottom + oy);
        painter(self, dc);
    }
    _ = w32.GdiFlush();
    if (overlayCheckOn()) self.overlayCheck(ref, r, painter);
    o.merge(self.overlay_scratch.px, r);
    const dirty = o.takeDirty();
    host.ovlUpload(o.px.items, o.w, o.h, if (host.ovlLive()) dirty else null) catch self.overlayFailed();
}

var overlay_check_state: ?bool = null;

/// `GHOZTTY_TEST_OVERLAY_CHECK=1` (T4384): every overlay pass is checked
/// against the same painters over the bare desk.
fn overlayCheckOn() bool {
    if (overlay_check_state == null)
        overlay_check_state = std.process.hasNonEmptyEnvVarConstant("GHOZTTY_TEST_OVERLAY_CHECK");
    return overlay_check_state.?;
}

/// The overlay oracle (T4384): paint `r` again over nothing but the desk and
/// count the pixels the real pass left different. The real pass paints over
/// what is on screen, so a difference is ink an earlier pass left that this
/// one did not lay - a header's old title under its new one, the smear of a
/// blade glide - or text drawn over its own copy. Logged as
/// `overlay check stale=<n>`, with the bounding box of the difference.
fn overlayCheck(self: *Window, ref: w32.HDC, r: chrome_comp.Rect, comptime painter: fn (*Window, w32.HDC) void) void {
    const o = &self.desk_overlay;
    const dc = self.overlay_check_scratch.ensure(ref, o.w, o.h) orelse return;
    const fresh = self.overlay_check_scratch.px;
    const real = self.overlay_scratch.px;
    const cw: usize = @intCast(o.w);
    var y = r.top;
    while (y < r.bottom) : (y += 1) {
        const a = @as(usize, @intCast(y)) * cw + @as(usize, @intCast(r.left));
        const b = a + @as(usize, @intCast(r.right - r.left));
        @memcpy(fresh[a..b], o.desk.items[a..b]);
    }
    {
        const saved = w32.SaveDC(dc);
        defer _ = w32.RestoreDC(dc, saved);
        const ox = self.overlay_origin[0];
        const oy = self.overlay_origin[1];
        _ = w32.SetViewportOrgEx(dc, -ox, -oy, null);
        _ = w32.IntersectClipRect(dc, r.left + ox, r.top + oy, r.right + ox, r.bottom + oy);
        painter(self, dc);
    }
    _ = w32.GdiFlush();
    var stale: usize = 0;
    var box: ?chrome_comp.Rect = null;
    y = r.top;
    while (y < r.bottom) : (y += 1) {
        const row = @as(usize, @intCast(y)) * cw;
        var x = r.left;
        while (x < r.right) : (x += 1) {
            const i = row + @as(usize, @intCast(x));
            if ((real[i] ^ fresh[i]) & 0x00FF_FFFF == 0) continue;
            stale += 1;
            box = chrome_comp.unite(box, .{ .left = x, .top = y, .right = x + 1, .bottom = y + 1 });
        }
    }
    if (box) |bx| {
        log.info("overlay check stale={d} box={d},{d} {d}x{d} pass={d},{d} {d}x{d}", .{
            stale,          bx.left,           bx.top,  bx.right - bx.left, bx.bottom - bx.top,
            r.left,         r.top,             r.right - r.left, r.bottom - r.top,
        });
    } else log.info("overlay check stale=0 pass={d},{d} {d}x{d}", .{ r.left, r.top, r.right - r.left, r.bottom - r.top });
}

/// The paint cycle's painters over the desk: the headers, and a hero tab's
/// carousel and running slide.
fn paintOverDesk(self: *Window, hdc: w32.HDC) void {
    self.paintRearrangeHeaders(hdc);
    if (self.tab_count > 0 and self.tab_hero_active[self.active_tab]) {
        HeroCarousel.paint(self, hdc);
        if (self.heroSlidePainted()) HeroCarousel.paintSlide(self, hdc);
    }
}

/// Every rearrange header's band (client pixels), or null with none showing
/// - what a pass that repaints the headers outside the paint cycle reaches.
pub fn rearrangeHeadersBox(self: *Window) ?chrome_comp.Rect {
    if (self.headerStyle() == null or self.tab_count == 0 or self.tab_hero_active[self.active_tab]) return null;
    const tree = self.tab_trees[self.active_tab];
    var slots: [MAX_DRAG_NODES]PaneSlot = undefined;
    const n = if (tree.zoomed != null) blk: {
        slots[0] = .{ .view = undefined, .rect = self.gridRect() };
        break :blk @as(usize, 1);
    } else self.collectPaneSlots(&slots);
    var box: ?chrome_comp.Rect = null;
    for (slots[0..n]) |slot| {
        const l = self.rearrangeHeaderFor(slot.rect) orelse continue;
        box = chrome_comp.unite(box, .{ .left = l.band.left, .top = l.band.top, .right = l.band.right, .bottom = l.band.bottom });
    }
    return box;
}

/// Keep the desk in the window's own pixels under every layered pane (T2485
/// A2). A layered pane has a surface of its own (T2499/T2502), so the window
/// never painted under it (`WS_CLIPCHILDREN`); when a drag moved the pane,
/// the strip it left showed those never-painted pixels - pure black, a full
/// column for a frame - until the desk fill after the batch reached it. Laid
/// here, after every desk paint, that strip already holds the desk the moment
/// the move lands. Only layered panes: a plain child (a translucent window,
/// `GHOZTTY_PANE_LAYER=0`) presents into these same pixels, and every other
/// visible child is clipped out, as are the strips' names, which the desk's
/// cached picture does not hold.
fn paintDeskUnderPanes(self: *Window, slots: []const PaneSlot, area: w32.RECT, names: []const busy_light.Rect) void {
    const parent = self.hwnd orelse return;
    var rects: [MAX_DRAG_NODES]busy_light.Rect = undefined;
    var under: [MAX_DRAG_NODES]w32.HWND = undefined;
    var n: usize = 0;
    for (slots) |slot| {
        if (n >= rects.len) break;
        const h = slot.view.hwnd() orelse continue;
        if (w32.GetWindowLongW(h, w32.GWL_STYLE) & w32.WS_VISIBLE_STYLE == 0) continue;
        if (w32.GetWindowLongW(h, w32.GWL_EXSTYLE) & w32.WS_EX_LAYERED == 0) continue;
        const r = childClientRect(parent, h) orelse continue;
        rects[n] = .{ .left = r.left - area.left, .top = r.top - area.top, .right = r.right - area.left, .bottom = r.bottom - area.top };
        under[n] = h;
        n += 1;
    }
    if (n == 0) return;
    const dc = w32.GetDCEx(parent, null, w32.DCX_CACHE | w32.DCX_CLIPSIBLINGS) orelse return;
    defer _ = w32.ReleaseDC(parent, dc);
    var child = w32.GetWindow(parent, w32.GW_CHILD);
    while (child) |c| : (child = w32.GetWindow(c, w32.GW_HWNDNEXT)) {
        if (std.mem.indexOfScalar(w32.HWND, under[0..n], c) != null) continue;
        if (w32.IsWindowVisible(c) == 0) continue;
        const r = childClientRect(parent, c) orelse continue;
        _ = w32.ExcludeClipRect(dc, r.left, r.top, r.right, r.bottom);
    }
    for (names) |r| _ = w32.ExcludeClipRect(dc, r.left + area.left, r.top + area.top, r.right + area.left, r.bottom + area.top);
    self.pane_desk.blitUnder(dc, area.left, area.top, rects[0..n]);
    if (stackTraceOn()) stackTrace("stack trace desk under panes n={d}", .{n});
}

/// A glass pane's renderer draws the desk itself (T1833). A pane child is
/// its own GL window, so the parent's desk can never show through it: the
/// terminal is instead handed the slice of the gradient its child covers,
/// and paints `GLASS_TINT` of its background over that (the renderer's
/// background-image pipeline), the same mix the card's rim gets here.
///
/// Every terminal the grid shows is brought up to date; one that moved,
/// or whose desk changed, gets a new slice. Off-grid panes (other tabs,
/// stashed, zoomed away) keep theirs until they are placed again. With glass
/// off, every pane that holds a slice is told to drop it.
fn syncGlassBackdrops(self: *Window, slots: []const PaneSlot, area: w32.RECT, glass: bool, is_light: bool) void {
    const parent = self.hwnd orelse return;
    const fw = area.right - area.left;
    const fh = area.bottom - area.top;
    // The banner strips' glass follows the same desk (T1884); a variant or
    // a glass toggle reaches them here, a layout in `applyCardRegions`.
    const banner_glass = if (glass) self.bannerGlass() else null;
    // The desk the paint just blitted (T1907): a terminal's slice is cropped
    // out of it instead of evaluating the gradient again for every pane on
    // every divider-drag move. Cached, so this renders nothing.
    // With its quarter-size copy (T2947), which the slices are cropped from.
    const desk = if (glass) self.pane_desk.glassBackdrop(fw, fh, is_light, self.desk_variant) else null;
    for (0..self.tab_count) |tab| {
        var it = self.tab_trees[tab].iterator();
        while (it.next()) |entry| {
            // A viewer takes the same slice and paints the sheet itself
            // (T1885): its page goes see-through over it.
            const s = entry.view.surface();
            const vw = entry.view.viewer();
            if (s == null and vw == null) continue;
            const on_grid = glass and for (slots) |slot| {
                if (slot.view == entry.view) break true;
            } else false;
            // The sheet this pane wears (T2086): the banner strip over it
            // lays the same one, and the pane draws it itself. Focused or
            // not, it is the same sheet (T2281, Mac 9da9618f8).
            const sheet: pane_elevation.Sheet = .{};
            if (s) |sf| sf.setBannerGlass(if (banner_glass) |bg| blk: {
                var g = bg;
                g.sheet = sheet;
                break :blk g;
            } else null);
            if (!glass) {
                if (s) |sf| sf.glass_fill = null;
                if (entry.view.glass_backdrop_key != 0) {
                    if (s) |sf| {
                        if (sf.setPaneBackdrop(null, null)) entry.view.glass_backdrop_key = 0;
                    } else {
                        vw.?.setGlassBackdrop(null);
                        vw.?.glass_desk = null;
                        entry.view.glass_backdrop_key = 0;
                    }
                }
                continue;
            }
            if (!on_grid) continue;
            const h = (if (s) |sf| sf.hwnd else vw.?.hwnd) orelse continue;
            var wr: w32.RECT = undefined;
            // A pane child has no frame: its window rect is its client area.
            if (w32.GetWindowRect(h, &wr) == 0) continue;
            var pts = [2]w32.POINT{ .{ .x = wr.left, .y = wr.top }, .{ .x = wr.right, .y = wr.bottom } };
            _ = w32.ScreenToClient(parent, &pts[0]);
            _ = w32.ScreenToClient(parent, &pts[1]);
            const r: [4]i32 = .{
                pts[0].x - area.left, pts[0].y - area.top,
                pts[1].x - area.left, pts[1].y - area.top,
            };
            if (r[2] <= r[0] or r[3] <= r[1]) continue;
            const words = [_]u64{
                @bitCast(@as(i64, r[0])),                 @bitCast(@as(i64, r[1])),
                @bitCast(@as(i64, r[2])),                 @bitCast(@as(i64, r[3])),
                @bitCast(@as(i64, fw)),                   @bitCast(@as(i64, fh)),
                if (self.desk_variant) |v| v.seed else 0, @intFromBool(is_light),
                @as(u32, @bitCast(sheet.t)),              @as(u32, @bitCast(sheet.fade)),
                // The desk the slice is cropped from (T2712): a drag's canvas
                // is laid out for its own size, so the window-sized desk the
                // drag's end paints is a new slice at the same rect.
                if (desk) |d| @as(u64, @as(u32, @bitCast(d.w))) << 32 | @as(u32, @bitCast(d.h)) else 0,
            };
            const spec: Surface.GlassBackdrop = .{
                .rect = r,
                .full_w = fw,
                .full_h = fh,
                .palette = desk_palette.Palette.forWindow(self.desk_variant, is_light),
                .sheet = sheet,
            };
            // The pane's own background fills lay the same sheet (T4366).
            // Before the key check: the area's origin is not in the key, and
            // a pane whose renderer is not up yet still erases.
            if (s) |sf| sf.glass_fill = .{ .spec = spec, .area_origin = .{ area.left, area.top } };
            const key = std.hash.Wyhash.hash(0x1833, std.mem.sliceAsBytes(&words)) | 1;
            if (entry.view.glass_backdrop_key == key) continue;
            var t0: i64 = 0;
            if (stackTraceOn()) _ = w32.QueryPerformanceCounter(&t0);
            if (s) |sf| {
                // A terminal still starting up has no renderer to tell; its
                // key stays stale so the next paint tries again.
                if (!sf.setPaneBackdrop(spec, desk)) continue;
            } else {
                // The desk it reads its sheet out of at paint (T1923).
                vw.?.glass_desk = &self.pane_desk;
                vw.?.setGlassBackdrop(spec);
            }
            entry.view.glass_backdrop_key = key;
            if (stackTraceOn()) {
                // T2947: what each slice cost to send, terminals and viewers apart.
                var t1: i64 = 0;
                _ = w32.QueryPerformanceCounter(&t1);
                if (s != null) {
                    glass_send_stats.terms += 1;
                    glass_send_stats.term_ticks += t1 - t0;
                } else {
                    glass_send_stats.viewers += 1;
                    glass_send_stats.viewer_ticks += t1 - t0;
                }
            }
        }
    }
}

/// Where a glass pane's banner strip finds the desk it lies on (T1884), or
/// null when the panes are not glass.
fn bannerGlass(self: *Window) ?BannerOverlay.GlassDesk {
    if (!self.paneGlass()) return null;
    const parent = self.hwnd orelse return null;
    const area = self.deskRect();
    if (area.right <= area.left or area.bottom <= area.top) return null;
    const bg = self.app.config.background;
    return .{
        .parent = parent,
        .left = area.left,
        .top = area.top,
        .full_w = area.right - area.left,
        .full_h = area.bottom - area.top,
        .palette = desk_palette.Palette.forWindow(self.desk_variant, color_math.isLight(.{ .r = bg.r, .g = bg.g, .b = bg.b })),
    };
}

/// Paint every pane's rearrange header (T1530). A no-op with the mode off, so
/// it rides the ordinary chrome paint path rather than a conditional one.
///
/// Called from BOTH `paintChromeInto` (the paint cycle, which covers an
/// exposed band) and the post-layout `GetDC` pass beside `paintDividers` —
/// exactly the pair of sites a band that MOVES needs, and for the reason
/// written out at that call site: a pane that just slid left leaves its old
/// header pixels somewhere nothing will invalidate.
pub fn paintRearrangeHeaders(self: *Window, hdc: w32.HDC) void {
    if (self.headerStyle() == null) return;
    if (self.tab_count == 0) return;
    if (self.tab_hero_active[self.active_tab]) return;
    const tree = self.tab_trees[self.active_tab];
    const rect = self.gridRect();
    const pal = self.chromePalette();
    const ib = icon_button.Metrics.init(self.scale);
    if (tree.zoomed) |zoomed_handle| {
        // A zoomed pane owns the whole surface rect, so its header does too.
        var it = tree.iterator();
        while (it.next()) |entry| {
            if (entry.handle != zoomed_handle) continue;
            self.paintRearrangeHeader(hdc, entry.view, rect, pal, ib);
            return;
        }
        return;
    }
    // The SAME slots the panes were placed in - a header computed from a
    // rect the pane was not placed in is a band floating next to its own
    // terminal.
    var slots: [MAX_DRAG_NODES]PaneSlot = undefined;
    const n = self.collectPaneSlots(&slots);
    for (slots[0..n]) |slot| self.paintRearrangeHeader(hdc, slot.view, slot.rect, pal, ib);
}

fn toIconRect(r: rearrange_header.Rect) icon_button.Rect {
    return .{ .left = r.left, .top = r.top, .right = r.right, .bottom = r.bottom };
}

fn toWinRect(r: rearrange_header.Rect) w32.RECT {
    return .{ .left = r.left, .top = r.top, .right = r.right, .bottom = r.bottom };
}

/// The pixels a header paint lays down (T4295): its band and the rule along
/// its bottom, as one rectangle.
fn headerFootprint(l: rearrange_header.Layout) vacated_headers.Rect {
    return .{
        .left = @min(l.band.left, l.rule.left),
        .top = @min(l.band.top, l.rule.top),
        .right = @max(l.band.right, l.rule.right),
        .bottom = @max(l.band.bottom, l.rule.bottom),
    };
}

/// Whether `view` is the pane in the user's hand (T1536). Only an ACTIVE drag:
/// an armed press that has not travelled is still a click, and lighting the
/// header on every click would be a flash.
fn rearrangeCarried(self: *const Window, view: *const PaneView) bool {
    // A tab is carried out of its strip, not with its header (T4314): the
    // header stays the place's, and the tab dims in it (`draggedTab`).
    return if (self.rearrange_drag) |d| d.active and d.view == view and !pane_tabs.inGroup(view) else false;
}

/// The tab being dragged out of a tabbed header, which stays in its strip
/// dimmed until the drop (T4314, Mac `PaneHeaderTab` `isDragging`).
fn draggedTab(self: *const Window) ?*PaneView {
    const d = self.rearrange_drag orelse return null;
    if (!d.active or !pane_tabs.inGroup(d.view)) return null;
    return d.view;
}

/// The colour of `view`'s header band: the chrome bar, or the accent while it
/// is carried. One answer for the band's fill and the card paint that draws
/// its rounded corners (T1851), so the two cannot disagree.
fn rearrangeBandRgb(self: *const Window, view: *const PaneView, pal: chrome_theme.Palette) color_math.Rgb {
    if (self.rearrangeCarried(view)) return pal.accent;
    // The pane header is a little brighter on the focused pane (T4273, Mac
    // `PaneHeaderPalette`): a lift of the band toward the chrome's ink, so it
    // reads on a light theme and a dark one alike.
    if (self.headerStyle() == .pane and self.paneHeaderFocused(view)) return color_math.mix(pal.bar, pal.text, 0.07);
    return pal.bar;
}

/// Whether `view` is the pane the caret is in (T4273): the focused header's
/// lift follows the tab's active pane.
fn paneHeaderFocused(self: *const Window, view: *const PaneView) bool {
    if (self.tab_count == 0) return false;
    return self.tab_active_pane[self.active_tab] == view;
}

/// Whether `view`'s header band is a material over the glass sheet rather
/// than an opaque band (T1884): Mac's header is `.regularMaterial`, which on
/// a glass pane lets the desk through. The carried pane's accent band stays
/// solid - it is a signal, and the ink on it was chosen for the accent.
/// When true the card paint draws the whole band, so the header paint lays
/// no fill of its own over it.
fn rearrangeBandGlass(self: *const Window, view: *const PaneView) bool {
    return self.paneGlass() and !self.rearrangeCarried(view);
}

/// One pane's header: the chrome band, the grip, the title and the pop-out
/// button.
///
/// There is deliberately no focus treatment here, which is Mac's call and its
/// reasoning: unfocused splits are already dimmed (`unfocused-split-opacity`),
/// and a second focus indicator is two answers to one question.
fn paintRearrangeHeader(
    self: *Window,
    hdc: w32.HDC,
    view: *PaneView,
    slot: w32.RECT,
    pal: chrome_theme.Palette,
    ib: icon_button.Metrics,
) void {
    const l = self.paneHeaderLayout(view, slot) orelse return;
    // Where this band lies in the window's surface, for the layout that moves
    // it to clear (T4295): band and rule, the two fills below.
    self.painted_headers.add(headerFootprint(l));
    const hovered: rearrange_header.Hit = if (self.rearrange_hover) |h|
        (if (h.view == view) h.part else .none)
    else
        .none;
    const carried = self.rearrangeCarried(view);
    const look = rearrange_header.treatment(carried, hovered);
    const band_rgb = self.rearrangeBandRgb(view, pal);

    // The band reads as chrome, so it is painted out of the chrome palette
    // rather than the terminal's background — Mac's `.regularMaterial`. The
    // carried pane's band takes the accent instead, and everything drawn on
    // it takes the ink that reads on the accent. On glass the desk paint
    // already laid the band down as a material over the sheet (T1884).
    if (!self.rearrangeBandGlass(view)) if (w32.CreateSolidBrush(w32.RGB(band_rgb.r, band_rgb.g, band_rgb.b))) |brush| {
        defer _ = w32.DeleteObject(@ptrCast(brush));
        const band = toWinRect(l.band);
        // Elevated (T1851): the band is the top of a rounded card, and the
        // card paint draws its corners - antialiased, in this same colour -
        // so the fill leaves the two corner squares to it. Filling them
        // would lay a square corner over the curve.
        const k: i32 = if (self.paneStyle() == .elevated)
            @min(pane_elevation.bandCornerPx(self.scale), @divTrunc(band.right - band.left, 2), band.bottom - band.top)
        else
            0;
        var mid: w32.RECT = .{ .left = band.left + k, .top = band.top, .right = band.right - k, .bottom = band.bottom };
        _ = w32.FillRect(hdc, &mid, brush);
        if (k > 0) {
            var lhs: w32.RECT = .{ .left = band.left, .top = band.top + k, .right = band.left + k, .bottom = band.bottom };
            var rhs: w32.RECT = .{ .left = band.right - k, .top = band.top + k, .right = band.right, .bottom = band.bottom };
            _ = w32.FillRect(hdc, &lhs, brush);
            _ = w32.FillRect(hdc, &rhs, brush);
        }
    };

    // The rule along the bottom is the same line the panes are separated by,
    // resolved once in `dividerConfiguredColor` so the window has ONE divider
    // color rather than a second one invented here (T250's rule).
    const cfg_bg = self.app.config.background;
    const rule_rgb = split_geometry.dividerPaint(
        self.dividerConfiguredColor(),
        .{ .r = cfg_bg.r, .g = cfg_bg.g, .b = cfg_bg.b },
        false,
    );
    if (w32.CreateSolidBrush(w32.RGB(rule_rgb.r, rule_rgb.g, rule_rgb.b))) |brush| {
        defer _ = w32.DeleteObject(@ptrCast(brush));
        var rule = toWinRect(l.rule);
        _ = w32.FillRect(hdc, &rule, brush);
    }

    if (self.headerStyle() == .pane) return self.paintPaneHeaderContent(hdc, view, l, pal, ib, look, hovered, band_rgb);

    // The grip. Mac fades it from 0.6 to full opacity while the header is
    // hovered; the chrome text ramp is this platform's version of that, so the
    // resting grip is secondary ink and a hovered one is primary.
    const grip_rgb = switch (look) {
        .resting => pal.text_secondary,
        .hovered => pal.text,
        .carried => pal.on_accent,
    };
    icon_paint.glyph(
        hdc,
        ib,
        icon_button.glyphTarget(ib, toIconRect(l.grip), .menu),
        .menu,
        w32.RGB(grip_rgb.r, grip_rgb.g, grip_rgb.b),
    );

    // The title, in the same de-emphasized ink an inactive tab's is.
    if (l.title.width() > 0) {
        if (view.title()) |t| {
            var wbuf: [256]u16 = undefined;
            const wlen = std.unicode.utf8ToUtf16Le(&wbuf, t) catch 0;
            if (wlen > 0) {
                const old_font = if (self.tab_font) |f| w32.SelectObject(hdc, f) else null;
                defer if (old_font) |f| {
                    _ = w32.SelectObject(hdc, f);
                };
                const old_mode = w32.SetBkMode(hdc, w32.TRANSPARENT);
                defer _ = w32.SetBkMode(hdc, old_mode);
                const title_rgb = if (look == .carried) pal.on_accent else pal.text_secondary;
                const old_color = w32.SetTextColor(
                    hdc,
                    w32.RGB(title_rgb.r, title_rgb.g, title_rgb.b),
                );
                defer _ = w32.SetTextColor(hdc, old_color);
                var tr = toWinRect(l.title);
                _ = w32.DrawTextW(
                    hdc,
                    &wbuf,
                    @intCast(wlen),
                    &tr,
                    w32.DT_LEFT | w32.DT_VCENTER | w32.DT_SINGLELINE | w32.DT_END_ELLIPSIS | w32.DT_NOPREFIX,
                );
            }
        }
    }

    // The pop-out button. Disabled until cross-window pane relocation exists
    // (see `pane_pop_out_supported`), and a disabled control paints no fill —
    // hover on a control that cannot act is a lie about what a click would do.
    const enabled = self.canPopOutPane();
    const btn_state: icon_button.State = if (!enabled)
        .normal
    else if (hovered == .button) .hover else .normal;
    const btn_rgb = if (look == .carried)
        pal.on_accent
    else if (enabled) pal.text_secondary else disabledInk(pal);
    paintIconButton(
        hdc,
        ib,
        toIconRect(l.button),
        .new_window,
        btn_state,
        band_rgb.r,
        band_rgb.g,
        band_rgb.b,
        w32.RGB(btn_rgb.r, btn_rgb.g, btn_rgb.b),
    );
}

/// The pane header's content over its band (T4273, Mac `PaneHeaderBar`): the
/// pane's kind glyph, its name (`paneStripLabel` - the sidebar's and the
/// strip's name for it, so the three never disagree) with the directory dim
/// beside it, the ... menu button (T4280) and the close button.
fn paintPaneHeaderContent(
    self: *Window,
    hdc: w32.HDC,
    view: *PaneView,
    l: rearrange_header.Layout,
    pal: chrome_theme.Palette,
    ib: icon_button.Metrics,
    look: rearrange_header.Treatment,
    hovered: rearrange_header.Hit,
    band_rgb: color_math.Rgb,
) void {
    const focused = self.paneHeaderFocused(view);
    const title_rgb = if (look == .carried) pal.on_accent else if (focused) pal.text else pal.text_secondary;
    const dim_rgb = if (look == .carried) pal.on_accent else disabledInk(pal);
    const glyph_rgb = if (look == .carried) pal.on_accent else pal.text_secondary;

    var label_buf: [512]u8 = undefined;
    var dir_buf: [512]u8 = undefined;
    const text = self.paneHeaderText(view, &label_buf, &dir_buf);

    // Several panes in this place (T4304): a tab each, in place of the glyph
    // and title; the (i), ... and close stay the header's.
    var ht: HeaderTabs = .{};
    self.paneHeaderTabs(view, l, &ht);
    // A pane dragged over this header (T4315): its tabs where the drop slot
    // has slid them - a lone place's title as a tab - and the slot among them.
    var slot_strip: header_drop_slot.Strip = undefined;
    const slot = self.headerSlotTabs(view, &ht, &slot_strip);
    if (ht.n > 0) {
        self.recordPaneHeaderText(view, text);
        self.paintPaneHeaderTabs(hdc, view, &ht, pal, ib, look, band_rgb);
        if (slot) |s| self.paintHeaderSlot(hdc, s.dragged, slot_strip.slot, pal, band_rgb);
    } else if (!(text.favicon != null and paintPaneHeaderFavicon(hdc, l.grip, text.favicon.?, text.favicon_px)))
        sidebar_symbol_dc.paint(
            hdc,
            .{ .left = l.grip.left, .top = l.grip.top, .right = l.grip.right, .bottom = l.grip.bottom },
            PaneSidebar.headerSymbol(view),
            14,
            self.scale,
            w32.RGB(glyph_rgb.r, glyph_rgb.g, glyph_rgb.b),
        );
    if (ht.n == 0) self.recordPaneHeaderText(view, text);

    if (ht.n == 0 and l.title.width() > 0) {
        const label = text.title;
        const dim = text.dim;

        const old_font = if (self.tab_font) |f| w32.SelectObject(hdc, f) else null;
        defer if (old_font) |f| {
            _ = w32.SelectObject(hdc, f);
        };
        const old_mode = w32.SetBkMode(hdc, w32.TRANSPARENT);
        defer _ = w32.SetBkMode(hdc, old_mode);
        const flags: u32 = w32.DT_LEFT | w32.DT_VCENTER | w32.DT_SINGLELINE | w32.DT_END_ELLIPSIS | w32.DT_NOPREFIX;

        var tr = toWinRect(l.title);
        var wbuf: [256]u16 = undefined;
        const wlen = std.unicode.utf8ToUtf16Le(&wbuf, label[0..@min(label.len, 255)]) catch 0;
        if (wlen > 0) {
            // Measure first: the dim part starts where the name ends, and the
            // name keeps the room it needs before the directory gets any.
            var calc = tr;
            _ = w32.DrawTextW(hdc, &wbuf, @intCast(wlen), &calc, flags | w32.DT_CALCRECT);
            const old_color = w32.SetTextColor(hdc, w32.RGB(title_rgb.r, title_rgb.g, title_rgb.b));
            _ = w32.DrawTextW(hdc, &wbuf, @intCast(wlen), &tr, flags);
            _ = w32.SetTextColor(hdc, old_color);
            tr.left = @min(calc.right, tr.right) + @as(i32, @intFromFloat(@round(8 * self.scale)));
        }
        if (dim) |d| if (tr.left < tr.right) {
            var dbuf: [256]u16 = undefined;
            const dlen = std.unicode.utf8ToUtf16Le(&dbuf, d[0..@min(d.len, 255)]) catch 0;
            if (dlen > 0) {
                const old_color = w32.SetTextColor(hdc, w32.RGB(dim_rgb.r, dim_rgb.g, dim_rgb.b));
                _ = w32.DrawTextW(hdc, &dbuf, @intCast(dlen), &tr, flags);
                _ = w32.SetTextColor(hdc, old_color);
            }
        };
    }

    // The banner's (i) (T4274, Mac `PaneHeaderBar`): a ringed "i", primary
    // ink while the banner shows, with an accent dot while it changed hidden.
    if (l.info) |info| self.paintPaneHeaderInfo(hdc, view, info, pal, look, hovered == .info, band_rgb);

    // The ... (T4280, Mac `PaneHeaderBar`): opens the pane's menu.
    if (l.more) |more| {
        const more_rgb = if (look == .carried) pal.on_accent else pal.text_secondary;
        paintIconButton(
            hdc,
            ib,
            toIconRect(more),
            .overflow,
            if (hovered == .more) .hover else .normal,
            band_rgb.r,
            band_rgb.g,
            band_rgb.b,
            w32.RGB(more_rgb.r, more_rgb.g, more_rgb.b),
        );
    }

    // The close button: closes the pane as Ctrl+Shift+W does (T4273).
    const btn_state: icon_button.State = if (hovered == .button) .hover else .normal;
    const btn_rgb = if (look == .carried) pal.on_accent else pal.text_secondary;
    paintIconButton(
        hdc,
        ib,
        toIconRect(l.button),
        .close,
        btn_state,
        band_rgb.r,
        band_rgb.g,
        band_rgb.b,
        w32.RGB(btn_rgb.r, btn_rgb.g, btn_rgb.b),
    );
}

/// A tabbed header's strip (T4304, Mac `PaneHeaderTab`): per tab its glyph,
/// title, the banner-changed dot (a tab behind the one on show whose banner
/// changed) and its close (the tab on show, and a hovered one). The tab on
/// show is pressed and in primary ink; a hovered one takes the hover fill.
/// Same weight throughout: which tab is on show never changes a width.
fn paintPaneHeaderTabs(
    self: *Window,
    hdc: w32.HDC,
    view: *PaneView,
    ht: *const HeaderTabs,
    pal: chrome_theme.Palette,
    ib: icon_button.Metrics,
    look: rearrange_header.Treatment,
    band_rgb: color_math.Rgb,
) void {
    const m = pane_header_tabs.Metrics.forScale(self.scale);
    const hover: ?RearrangeHover = if (self.rearrange_hover) |h| (if (h.view == view) h else null) else null;
    const carried = look == .carried;
    const old_font = if (self.tab_font) |f| w32.SelectObject(hdc, f) else null;
    defer if (old_font) |f| {
        _ = w32.SelectObject(hdc, f);
    };
    const old_mode = w32.SetBkMode(hdc, w32.TRANSPARENT);
    defer _ = w32.SetBkMode(hdc, old_mode);

    const dragged = self.draggedTab();
    for (ht.views[0..ht.n], ht.tabs[0..ht.n]) |tv, t| {
        const active = !pane_tabs.isInactive(tv);
        const hovered = if (hover) |h| h.tab == tv else false;
        // Dragged out of the strip, the tab stays behind dimmed until the
        // drop (T4314): everything it draws, at a third of its ink.
        const fade: f64 = if (dragged != null and dragged.? == tv) pane_header_tabs.dragged_opacity else 1.0;
        // The pill: pressed on show, a lighter wash on hover.
        if (!carried and (active or hovered)) {
            const fill = color_math.mix(band_rgb, pal.text, fade * @as(f64, if (active) 0.14 else 0.08));
            if (w32.CreateRoundRectRgn(t.pill.left, t.pill.top, t.pill.right + 1, t.pill.bottom + 1, m.radius * 2, m.radius * 2)) |rgn| {
                defer _ = w32.DeleteObject(rgn);
                if (brush_cache.solidBrush(w32.RGB(fill.r, fill.g, fill.b))) |brush| _ = w32.FillRgn(hdc, rgn, @ptrCast(brush));
            }
        }
        const ink = color_math.mix(band_rgb, if (carried) pal.on_accent else if (active) pal.text else pal.text_secondary, fade);
        const ink_ref = w32.RGB(ink.r, ink.g, ink.b);

        var label_buf: [512]u8 = undefined;
        var dir_buf: [512]u8 = undefined;
        const text = self.paneHeaderText(tv, &label_buf, &dir_buf);
        if (!t.glyph.isEmpty()) {
            const gbox: rearrange_header.Rect = .{ .left = t.glyph.left, .top = t.glyph.top, .right = t.glyph.right, .bottom = t.glyph.bottom };
            if (!(text.favicon != null and paintPaneHeaderFavicon(hdc, gbox, text.favicon.?, text.favicon_px)))
                sidebar_symbol_dc.paint(
                    hdc,
                    .{ .left = gbox.left, .top = gbox.top, .right = gbox.right, .bottom = gbox.bottom },
                    PaneSidebar.headerSymbol(tv),
                    14,
                    self.scale,
                    ink_ref,
                );
        }
        if (t.title.width() > 0) {
            var wbuf: [256]u16 = undefined;
            const wlen = std.unicode.utf8ToUtf16Le(&wbuf, text.title[0..@min(text.title.len, 255)]) catch 0;
            if (wlen > 0) {
                const old_color = w32.SetTextColor(hdc, ink_ref);
                defer _ = w32.SetTextColor(hdc, old_color);
                var tr: w32.RECT = .{ .left = t.title.left, .top = t.title.top, .right = t.title.right, .bottom = t.title.bottom };
                _ = w32.DrawTextW(hdc, &wbuf, @intCast(wlen), &tr, w32.DT_LEFT | w32.DT_VCENTER | w32.DT_SINGLELINE | w32.DT_END_ELLIPSIS | w32.DT_NOPREFIX);
            }
        }
        const unseen = if (tv.surface()) |ts| ts.banner_unseen else false;
        if (pane_header_tabs.dotShown(active, unseen)) {
            const dot_rgb = color_math.mix(band_rgb, if (carried) pal.on_accent else pal.accent, fade);
            const dref = w32.RGB(dot_rgb.r, dot_rgb.g, dot_rgb.b);
            if (brush_cache.solidBrush(dref)) |db| if (w32.CreatePen(w32.PS_SOLID, 1, dref)) |dp| {
                defer _ = w32.DeleteObject(@ptrCast(dp));
                const op = w32.SelectObject(hdc, @ptrCast(dp));
                const ob = w32.SelectObject(hdc, @ptrCast(db));
                _ = w32.Ellipse(hdc, t.dot.left, t.dot.top, t.dot.right, t.dot.bottom);
                _ = w32.SelectObject(hdc, ob);
                _ = w32.SelectObject(hdc, op);
            };
        }
        if (pane_header_tabs.closeShown(active, hovered)) {
            const on_close = if (hover) |h| h.tab == tv and h.part == .tab_close else false;
            const close_rgb = color_math.mix(band_rgb, if (carried) pal.on_accent else if (on_close) pal.text else pal.text_secondary, fade);
            const under = if (!carried and (active or hovered)) color_math.mix(band_rgb, pal.text, fade * @as(f64, if (active) 0.14 else 0.08)) else band_rgb;
            paintIconButton(
                hdc,
                ib,
                .{ .left = t.close.left, .top = t.close.top, .right = t.close.right, .bottom = t.close.bottom },
                .close,
                if (on_close) .hover else .normal,
                under.r,
                under.g,
                under.b,
                w32.RGB(close_rgb.r, close_rgb.g, close_rgb.b),
            );
        }
    }
    // The header suite's oracle (owner-painted chrome on the test desktop
    // cannot be screenshotted): what the strip shows, logged on change.
    log.debug("pane header tabs n={} first_left={} last_right={} dimmed={s}", .{
        ht.n,
        ht.tabs[0].box.left,
        ht.tabs[ht.n - 1].box.right,
        if (dragged) |dv| (if (std.mem.indexOfScalar(*PaneView, ht.views[0..ht.n], dv) != null) dv.paneId() else "-") else "-",
    });
}

/// The pane header's (i) over `box` (T4274). Painted here rather than as an
/// `icon_button` glyph: the ring and the letter are the chrome font's, so the
/// "i" reads at every scale the header does.
fn paintPaneHeaderInfo(
    self: *Window,
    hdc: w32.HDC,
    view: *PaneView,
    box: rearrange_header.Rect,
    pal: chrome_theme.Palette,
    look: rearrange_header.Treatment,
    hot: bool,
    band_rgb: color_math.Rgb,
) void {
    const s = view.surface() orelse return;
    const shown = s.banner_shown;
    var r = toWinRect(box);
    if (hot) if (w32.CreateSolidBrush(w32.RGB(
        color_math.mix(band_rgb, pal.text, 0.12).r,
        color_math.mix(band_rgb, pal.text, 0.12).g,
        color_math.mix(band_rgb, pal.text, 0.12).b,
    ))) |hb| {
        defer _ = w32.DeleteObject(@ptrCast(hb));
        _ = w32.FillRect(hdc, &r, hb);
    };
    const ink = if (look == .carried) pal.on_accent else if (shown or hot) pal.text else pal.text_secondary;
    const ink_ref = w32.RGB(ink.r, ink.g, ink.b);
    // The ring: a 14pt circle centred in the box, one stroke wide.
    const d: i32 = @intFromFloat(@round(14 * self.scale));
    const cx = @divTrunc(r.left + r.right, 2);
    const cy = @divTrunc(r.top + r.bottom, 2);
    const ring: w32.RECT = .{ .left = cx - @divTrunc(d, 2), .top = cy - @divTrunc(d, 2), .right = cx - @divTrunc(d, 2) + d, .bottom = cy - @divTrunc(d, 2) + d };
    const stroke: i32 = @max(1, @as(i32, @intFromFloat(@round(1.25 * self.scale))));
    if (w32.CreatePen(w32.PS_SOLID, stroke, ink_ref)) |pen| {
        defer _ = w32.DeleteObject(@ptrCast(pen));
        const old_pen = w32.SelectObject(hdc, @ptrCast(pen));
        const old_brush = w32.SelectObject(hdc, w32.GetStockObject(w32.NULL_BRUSH));
        _ = w32.Ellipse(hdc, ring.left, ring.top, ring.right, ring.bottom);
        _ = w32.SelectObject(hdc, old_brush);
        _ = w32.SelectObject(hdc, old_pen);
    }
    {
        const old_font = if (self.tab_font) |f| w32.SelectObject(hdc, f) else null;
        defer if (old_font) |f| {
            _ = w32.SelectObject(hdc, f);
        };
        const old_mode = w32.SetBkMode(hdc, w32.TRANSPARENT);
        defer _ = w32.SetBkMode(hdc, old_mode);
        const old_color = w32.SetTextColor(hdc, ink_ref);
        defer _ = w32.SetTextColor(hdc, old_color);
        var tr = ring;
        const glyph = [_]u16{'i'};
        _ = w32.DrawTextW(hdc, &glyph, 1, &tr, w32.DT_CENTER | w32.DT_VCENTER | w32.DT_SINGLELINE | w32.DT_NOPREFIX);
    }
    // The dot: the banner changed while hidden (Mac `paneBannerUnseen`).
    if (s.banner_unseen and !shown) {
        const dot = toWinRect(rearrange_header.infoDot(box, @max(4, @as(i32, @intFromFloat(@round(6 * self.scale))))));
        const dot_rgb = if (look == .carried) pal.on_accent else pal.accent;
        const dref = w32.RGB(dot_rgb.r, dot_rgb.g, dot_rgb.b);
        if (w32.CreateSolidBrush(dref)) |db| {
            defer _ = w32.DeleteObject(@ptrCast(db));
            if (w32.CreatePen(w32.PS_SOLID, 1, dref)) |dp| {
                defer _ = w32.DeleteObject(@ptrCast(dp));
                const op = w32.SelectObject(hdc, @ptrCast(dp));
                const ob = w32.SelectObject(hdc, @ptrCast(db));
                _ = w32.Ellipse(hdc, dot.left, dot.top, dot.right, dot.bottom);
                _ = w32.SelectObject(hdc, ob);
                _ = w32.SelectObject(hdc, op);
            }
        }
    }
    // pane-header.ps1's oracle (T4274): what the (i) shows, logged on paint.
    log.debug("pane header info shown={} unseen={} hot={}", .{ shown, s.banner_unseen, hot });
}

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

/// The pane header's close button (T4273, Mac `closeSurface`): closes the
/// pane exactly as Ctrl+Shift+W does - a terminal asks first when something is
/// running, and a window's last pane closes the window. A terminal goes
/// through its core's `close_surface` (which owns the confirm); a viewer has
/// no core and takes the viewer chord's arm. May free `view` and the window.
fn paneHeaderClose(self: *Window, view: *PaneView) void {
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
fn paneHeaderLayoutOf(self: *Window, view: *PaneView) ?rearrange_header.Layout {
    if (self.headerStyle() == null or self.tab_count == 0) return null;
    if (self.tab_hero_active[self.active_tab]) return null;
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
fn paneTabCount(self: *Window, view: *PaneView) usize {
    const tab = self.findTabIndex(view) orelse return 1;
    var buf: [pane_tabs.max_tabs]*PaneView = undefined;
    return pane_tabs.tabsOf(self.tab_trees[tab], view, &buf).len;
}

/// What the ... menu needs to know about `view` (T4280).
fn paneHeaderMenuFacts(self: *Window, view: *PaneView) pane_header_menu.Facts {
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
fn openPaneHeaderMenu(self: *Window, view: *PaneView, at: ?pane_drop.Point) void {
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
fn runPaneHeaderCommand(self: *Window, view: *PaneView, c: pane_header_menu.Cmd) void {
    const alloc = self.app.core_app.alloc;
    switch (c.id) {
        .rename, .banner, .split_right, .split_down, .clear, .close => {
            if (c.id == .close) return self.paneHeaderClose(view);
            const action = c.action orelse return;
            // A split splits the window's ACTIVE pane (`newSplit`), not the
            // surface that asked: make this pane the active one first, as
            // Mac's `splitPane(pane)` splits the header's own pane.
            if (c.id == .split_right or c.id == .split_down) self.paneHeaderFocus(view);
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
        .hero => {
            self.paneHeaderFocus(view);
            self.toggleHeroMode();
        },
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
/// `canMinimizePane`): it sits at an end of its row's run on show, with
/// something else on show beside it.
fn paneCanMinimize(self: *Window, view: *PaneView) bool {
    if (self.tab_count == 0 or self.tab_hero_active[self.active_tab]) return false;
    if (self.tab_trees[self.active_tab].zoomed != null) return false;
    var grid = self.stackGrid() orelse return false;
    defer grid.deinit();
    return pane_minimize.minimizingInGrid(grid.result.dividers.items, grid.result.stack_handles.items, pane_stack_grid.viewId(view)) != null;
}

/// Minimize `view` into a blade at its row's edge (T4281, Mac
/// `minimizePane`): the row collapses by one on the pane's side - the same
/// restack a gutter drag makes, so the fold glides the same way - and the
/// caret, if it was there, moves to the nearest pane still on show. False
/// when the pane is not at an end of its run (the double-click then only
/// focuses).
fn minimizePane(self: *Window, view: *PaneView) bool {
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
    log.info("pane header minimize pane={s} side={s}", .{ view.paneId(), @tagName(m.change.collapse) });
    self.layoutSplits();
    self.repaintRearrangeHeaders();
    self.app.markLayoutDirty();
    return true;
}

/// A terminal's directory for its pane header's dim part (T4273, Mac
/// `PaneHeaderText.secondary`): `~` for home, as the sidebar abbreviates it.
fn paneHeaderDirectory(view: *PaneView, buf: []u8) ?[]const u8 {
    const s = view.surface() orelse return null;
    const pwd = s.pwd orelse return null;
    return abbreviateHome(pwd, buf);
}

/// `path` with the user's home shown as `~` (Mac `abbreviatingHome`).
fn abbreviateHome(path: []const u8, buf: []u8) []const u8 {
    var home_buf: [512]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&home_buf);
    const home: ?[]const u8 = std.process.getEnvVarOwned(fba.allocator(), "USERPROFILE") catch null;
    return pane_sidebar.abbreviatePath(path, home, buf);
}

/// What a pane header says (T4273/T4275, Mac `PaneHeaderText`).
const PaneHeaderText = struct {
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
fn paneHeaderText(self: *Window, view: *PaneView, label_buf: []u8, dir_buf: []u8) PaneHeaderText {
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
fn paneHeaderKey(text: PaneHeaderText, buf: []u8) []const u8 {
    return std.fmt.bufPrint(buf, "{s}\x1f{s}\x1f{x}", .{
        text.title[0..@min(text.title.len, 400)],
        if (text.dim) |d| d[0..@min(d.len, 400)] else "",
        if (text.favicon) |f| @intFromPtr(f) else 0,
    }) catch text.title;
}

/// The header of `view` was just painted saying `text`. A viewer's change is
/// logged once per change - pane-header.ps1's oracle (T4275), since owner-
/// painted chrome on the test desktop cannot be screenshotted.
fn recordPaneHeaderText(self: *Window, view: *PaneView, text: PaneHeaderText) void {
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
fn notePaneHeaderStale(self: *Window, view: *PaneView) void {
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
fn paintPaneHeaderFavicon(hdc: w32.HDC, box: rearrange_header.Rect, dib: w32.HANDLE, px: i32) bool {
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
fn disabledInk(pal: chrome_theme.Palette) color_math.Rgb {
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
    if (self.tab_hero_active[self.active_tab]) return null;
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

fn hitTestRearrangeLeaf(self: *Window, view: *PaneView, slot: w32.RECT, x: i32, y: i32) ?RearrangeHover {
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
fn measureHeaderTabTitle(self: *Window, view: *PaneView) i32 {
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
const HeaderSlot = struct {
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

fn slotNowMs() u64 {
    return @intCast(@max(std.time.milliTimestamp(), 0));
}

/// The tabs of the place `view` is on show in, where they REST, into `out`
/// (client coordinates), and the strip they run in: what a slot in its header
/// slides. A lone place's title is its one tab (`header_drop_slot.loneTab`).
/// Null when `view` wears no header on screen now.
fn headerRestTabs(self: *Window, view: *PaneView, out: []header_drop_slot.Rect) ?HeaderRest {
    const l = self.paneHeaderLayoutOf(view) orelse return null;
    return self.headerRestTabsIn(view, l, out);
}

const HeaderRest = struct { strip: header_drop_slot.Rect, n: usize };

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
fn headerShownFor(self: *Window, pane: *PaneView) ?*PaneView {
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

fn armHeaderSlotClock(self: *Window) void {
    const h = self.hwnd orelse return;
    _ = w32.SetTimer(h, HEADER_SLOT_TIMER_ID, header_drop_slot.frame_ms, null);
    self.repaintRearrangeHeaders();
}

/// One frame of the header slots' motion: repaint, drop a slot that has
/// closed, and stop the clock once nothing moves.
fn headerSlotTick(self: *Window) void {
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
fn headerSlotTabs(self: *Window, view: *PaneView, ht: *HeaderTabs, out: *header_drop_slot.Strip) ?*const HeaderSlot {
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
fn paintHeaderSlot(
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
fn untabPane(self: *Window, pane: *PaneView) void {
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
fn updateRearrangeHover(self: *Window, x: i32, y: i32) void {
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

const DividerHit = struct {
    handle: SplitTree(PaneView).Node.Handle,
    layout: SplitTree(PaneView).Split.Layout,
};

/// Hit-test the split dividers at (x, y) in window client coords. A divider
/// takes the mouse in its gutter and nowhere else (T2125, Mac 2811a3043): a
/// click just inside a pane's edge is the pane's. The gutter lies between the
/// panes, so no surface ever has to fall through for it.
pub fn hitTestDivider(self: *Window, x: i32, y: i32) ?DividerHit {
    if (self.tab_count == 0) return null;
    // Hero mode ignores the tree layout, so tree dividers don't exist on
    // screen (the hero/carousel divider drag lands in T59b).
    if (self.tab_hero_active[self.active_tab]) return null;
    const tree = self.tab_trees[self.active_tab];
    if (!pane_stash.isVisiblySplit(tree)) return null;
    if (tree.zoomed != null) return null;
    var grid = self.stackGrid() orelse return null;
    defer grid.deinit();
    const i = grid.dividerAt(x, y) orelse return null;
    const d = grid.result.dividers.items[i];
    if (d.node >= tree.nodes.len) return null;
    return switch (tree.nodes[d.node]) {
        .leaf => null,
        .split => |s| .{ .handle = @enumFromInt(d.node), .layout = s.layout },
    };
}

/// A grip on a stacked row under the pointer (T2124): an index into the
/// grid's `stack_handles`, and the axis its row runs along (the cursor's).
pub const GripHit = struct {
    index: usize,
    direction: pane_stack_layout.Direction,
};

/// A grip drag under way (T2124).
const GripDrag = struct {
    kind: pane_stack_layout.StackHandle.Kind,
    direction: pane_stack_layout.Direction,
    /// Where the press was along the row, in client pixels.
    start: i32,
    /// Where the pointer is now along the row, in client pixels: which grip
    /// the drag's accent bar sits on once the layout has replaced the one it
    /// began on (T2253, Mac `GutterBar.replacement`).
    at: i32,
};

/// Hit-test the stack grips at (x, y) in window client coords (T2124): the
/// grips between the cards of a stack on show, and at the edge where a run the
/// user narrowed meets its strips. Like a divider, a grip takes the mouse in
/// the gutter it sits in and nowhere else (T2125).
pub fn hitTestStackGrip(self: *Window, x: i32, y: i32) ?GripHit {
    if (self.tab_count == 0) return null;
    if (self.tab_hero_active[self.active_tab]) return null;
    if (self.tab_trees[self.active_tab].zoomed != null) return null;
    var grid = self.stackGrid() orelse return null;
    defer grid.deinit();
    const i = grid.stackHandleAt(x, y) orelse return null;
    return .{ .index = i, .direction = grid.result.stack_handles.items[i].direction };
}

/// Begin a gutter drag in `row` along `d` (T2124, T2263), on the gutter
/// before item `boundary`; `offset` measures the drag's positions from the
/// row's start. Notes the ratios the row's splits have now, which is where
/// they stay while part of the row is folded away.
fn beginRowDrag(self: *Window, row: pane_stack_layout.Row, d: pane_stack_layout.Direction, boundary: usize, offset: f64) void {
    self.endRowDrag();
    const gpa = self.app.core_app.alloc;
    var rd = stack_drag.RowDrag.begin(gpa, self.stackState(), row, boundary, offset) catch |err| {
        log.warn("row drag not started: {}", .{err});
        return;
    };
    rd.direction = d;
    if (self.rowRatios(d, row.items, null)) |ratios| {
        defer gpa.free(ratios);
        rd.noteRatios(ratios) catch {};
    }
    self.row_drag = rd;
}

/// The splits of the active tab's row of `items` along `d`, with the ratios
/// that give each item its share of `shares` (null: the ratios they have).
/// Null when the tree holds no such row. Caller frees.
fn rowRatios(self: *Window, d: pane_stack_layout.Direction, items: []const []const pane_stack_layout.Id, shares: ?[]const f64) ?[]pane_stack_layout.RowRatio {
    if (self.tab_count == 0) return null;
    const gpa = self.app.core_app.alloc;
    var built = pane_stack_grid.buildWith(gpa, self.tab_trees[self.active_tab], pane_stack_grid.viewId, .visible) catch return null;
    defer built.deinit(gpa);
    pane_stack_grid.applyShadow(&built, self.tab_trees[self.active_tab], &self.ratio_shadow);
    const root = built.root orelse return null;
    return pane_stack_layout.settingRow(gpa, built.nodes, root, d, items, shares) catch null;
}

/// Set split `node` of tab `tab`'s tree to `ratio`: the tree keeps it as an
/// f16, and the grid lays it out from the exact value (T2485 D19), so a pane
/// beyond a dragged gutter does not shake by a pixel with the f16's rounding.
/// `GHOZTTY_RATIO_SHADOW=off` keeps the f16 alone for an A/B.
fn setSplitRatio(self: *Window, tab: usize, node: anytype, ratio: anytype) void {
    const tree = &self.tab_trees[tab];
    const exact: f64 = @floatCast(ratio);
    tree.resizeInPlace(@enumFromInt(node), @floatCast(exact));
    if (!ratioShadowOff()) self.ratio_shadow.note(tree.nodes.ptr, @intCast(node), exact);
}

/// `GHOZTTY_RATIO_SHADOW=off` (T2485 D19 A/B): lay the tree out from its f16
/// ratios alone, the shape before the fix.
fn ratioShadowOff() bool {
    const S = struct {
        var v: ?bool = null;
    };
    if (S.v) |v| return v;
    const v = if (std.process.getEnvVarOwned(std.heap.page_allocator, "GHOZTTY_RATIO_SHADOW")) |s| blk: {
        defer std.heap.page_allocator.free(s);
        break :blk std.mem.eql(u8, s, "off");
    } else |_| false;
    S.v = v;
    return v;
}

/// After a step of a row drag, the tree's side of it (Mac `dragRow`): all of
/// the row on show, its splits sized by the step's shares; part of it folded
/// away, its splits as the drag found them (the collapse sizes the run).
fn applyRowDrag(self: *Window, step: stack_drag.Step) void {
    if (self.tab_count == 0) return;
    const rd = &(self.row_drag orelse return);
    const tree = &self.tab_trees[self.active_tab];
    const gpa = self.app.core_app.alloc;
    const fresh = if (step.all_shown) self.rowRatios(rd.direction, rd.row.items, rd.shares) else null;
    defer if (fresh) |f| gpa.free(f);
    for (fresh orelse rd.ratios) |r| {
        // A pane closed under the drag: the noted splits may be gone.
        if (r.node >= tree.nodes.len) continue;
        switch (tree.nodes[r.node]) {
            .split => self.setSplitRatio(self.active_tab, r.node, r.ratio),
            else => {},
        }
    }
}

/// One step of a row drag, the gutter at `position` (the gesture's own
/// measure). The pane sidebar's part comes first (T2277, Mac 075d787d1
/// `sidebarAwareRow`): in a row spanning the grid, a gutter pushed past the
/// panes it has tucked away tucks the expanded sidebar into its rail, and
/// dragged back in the same drag brings it out; tucked, the row measures the
/// room it gained. Null when the step failed (logged).
fn rowDragMoved(self: *Window, position: f64) ?stack_drag.Step {
    const rd = &(self.row_drag orelse return null);
    self.rowDragSidebar(rd, position);
    return rd.moved(self.stackState(), position) catch |err| {
        log.warn("row drag step failed: {}", .{err});
        return null;
    };
}

fn rowDragSidebar(self: *Window, rd: *stack_drag.RowDrag, position: f64) void {
    if (self.pane_sidebar_hidden or self.tab_count == 0) return;
    // Only a row spanning the grid has the sidebar as its first item.
    var n: usize = 0;
    for (rd.row.items) |item| n += item.len;
    if (n != self.visibleLeafCount(self.active_tab)) return;
    const give = pane_sidebar.dividerTuckGiveDip(self.pane_sidebar_width_dip) * self.scale;
    const hysteresis = pane_sidebar.divider_tuck_hysteresis_dip * self.scale;
    switch (rd.sidebarTuck(position, give, hysteresis, self.paneSidebarMode() == .expanded)) {
        .none => {},
        .tuck => {
            const before = self.paneSidebarColumnPx();
            self.setPaneSidebarExpanded(false, "divider drag");
            const gained = before - self.paneSidebarColumnPx();
            if (gained > 0) rd.tucked_sidebar = @floatFromInt(gained);
        },
        .untuck => {
            self.setPaneSidebarExpanded(true, "divider drag back");
            // Refused (the window too narrow for the panel): still the rail,
            // and the row still has its room.
            if (self.pane_sidebar_expanded) rd.tucked_sidebar = null;
        },
    }
}

fn endRowDrag(self: *Window) void {
    if (self.row_drag) |*rd| {
        if (self.pane_stacks) |*st| rd.deinit(st) else rd.* = undefined;
    }
    self.row_drag = null;
}

/// After a step of a row drag: a pane that folded away while it had the caret
/// gives it to the nearest pane still on show (Mac `splitDidRestack`), before
/// the layout runs - a focused pane is brought back on show by the layout.
fn rowDragStepped(self: *Window, step: stack_drag.Step) void {
    if (!step.restacked or self.tab_count == 0) return;
    const rd = &(self.row_drag orelse return);
    const tab = self.active_tab;
    const focused = self.tab_active_pane[tab];
    const id = rd.focusAfterRestack(self.stackState(), pane_stack_grid.viewId(focused)) orelse return;
    var it = self.tab_trees[tab].iterator();
    while (it.next()) |entry| {
        if (pane_stack_grid.viewId(entry.view) != id) continue;
        const had_keyboard = paneHasKeyboardFocus(focused);
        self.tab_active_pane[tab] = entry.view;
        if (had_keyboard) if (entry.view.hwnd()) |h| App.deferSetFocus(h); // T48
        log.info("row drag moved focus to the pane on show", .{});
        return;
    }
}

fn startGripDrag(self: *Window, hit: GripHit, x: i32, y: i32) void {
    var grid = self.stackGrid() orelse return;
    defer grid.deinit();
    if (hit.index >= grid.result.stack_handles.items.len) return;
    const h = grid.result.stack_handles.items[hit.index];
    self.beginRowDrag(h.row, h.direction, stack_drag.gripBoundary(h), h.frame.start(h.direction) + h.position - h.row.start);
    self.grip_drag = .{
        .kind = h.kind,
        .direction = h.direction,
        .start = if (h.direction == .horizontal) x else y,
        .at = if (h.direction == .horizontal) x else y,
    };
    log.info("stack grip drag started kind={s}", .{@tagName(h.kind)});
    if (self.hwnd) |hwnd| _ = w32.SetCapture(hwnd);
}

/// A grip double-clicked (T2409, Mac `TerminalSplitOperation.evenRun`): between
/// two cards, the cards on show even out - the tree's ratios when all of the
/// row is on show, else the run's shares. A grip where the run meets its
/// strips has no double-click.
pub fn evenStackRun(self: *Window, hit: GripHit) void {
    var grid = self.stackGrid() orelse return;
    defer grid.deinit();
    if (hit.index >= grid.result.stack_handles.items.len) return;
    const h = grid.result.stack_handles.items[hit.index];
    const gpa = self.app.core_app.alloc;
    const done = (stack_drag.evenRun(gpa, self.stackState(), h) catch |err| {
        log.warn("stack run not evened: {}", .{err});
        return;
    }) orelse return;
    switch (done) {
        .run => {},
        .tree => |shares| {
            defer gpa.free(shares);
            const ratios = self.rowRatios(h.direction, h.row.items, shares) orelse return;
            defer gpa.free(ratios);
            const tree = &self.tab_trees[self.active_tab];
            for (ratios) |r| {
                if (r.node >= tree.nodes.len) continue;
                switch (tree.nodes[r.node]) {
                    .split => self.setSplitRatio(self.active_tab, r.node, r.ratio),
                    else => {},
                }
            }
        },
    }
    log.info("stack grip double-click evened the run ({s})", .{@tagName(done)});
    self.layoutSplits();
    self.app.markLayoutDirty();
}

fn updateGripDrag(self: *Window, x: i32, y: i32) void {
    const g = self.grip_drag orelse return;
    if (self.row_drag == null) return;
    const pos = if (g.direction == .horizontal) x else y;
    self.grip_drag.?.at = pos;
    const step = self.rowDragMoved(@floatFromInt(pos - g.start)) orelse return;
    self.applyRowDrag(step);
    self.rowDragStepped(step);
    self.noteDragMotion();
    self.layoutSplitsLive();
}

fn endGripDrag(self: *Window) void {
    if (self.grip_drag == null) return;
    self.grip_drag = null;
    self.endRowDrag();
    _ = w32.ReleaseCapture();
    self.stackDragEnded();
    // The hover the pointer let go over is decided BEFORE the layout pass
    // paints (T4383): that pass draws the desk once, so the drag bar gives
    // way to the hover bar in the same commit. Asked after it, the pass drew
    // the desk with neither bar (the drag gone, the hover still the stale
    // grip of the drag's start) and the hover bar landed a compose later -
    // one bar-less frame on every fold release (night film t3973m f215).
    self.primeGutterHover();
    self.layoutSplits();
    // The bar goes out with the drag, and whichever gutter the pointer let
    // go over is asked again (T2253): Mac 5e4f30144's release-then-leave.
    // After the priming above this only repaints what still differs.
    self.recheckGutterHover();
    self.app.markLayoutDirty();
    // The ring's lines go out with the drag, as a divider drag's do
    // (`endDividerDrag`); a glide still settling flushes them when it lands
    // (T3973: a grip-drag unfold's passes never reached the log).
    if (self.stack_slide == null) flushStackTrace();
}

/// The divider of split `target` in `grid`, if it is one on screen.
fn gridDivider(grid: *const pane_stack_grid.Grid, target: SplitTree(PaneView).Node.Handle) ?usize {
    for (grid.result.dividers.items, 0..) |d, i| {
        if (d.node == target.idx()) return i;
    }
    return null;
}

/// The client-coordinate rect of ONE split's divider band in the active
/// tab, or null when the handle is not a visible split there.
fn dividerBandRect(self: *Window, target: SplitTree(PaneView).Node.Handle) ?w32.RECT {
    if (self.tab_count == 0) return null;
    if (self.tab_hero_active[self.active_tab]) return null;
    const tree = self.tab_trees[self.active_tab];
    if (!pane_stash.isVisiblySplit(tree)) return null;
    if (tree.zoomed != null) return null;
    var grid = self.stackGrid() orelse return null;
    defer grid.deinit();
    // A split the stash collapsed, or one inside a stack, has no band on
    // screen: null.
    const i = gridDivider(&grid, target) orelse return null;
    return winRect(grid.dividerGutter(i));
}

/// The client-coordinate rect a split NODE subdivides — its own layout
/// region, not the whole surface (T495). Same walk as `dividerBandRectNode`,
/// returning the region instead of the band. Null when the handle is not a
/// visible split in the active tab.
fn splitRegionRect(self: *Window, target: SplitTree(PaneView).Node.Handle) ?w32.RECT {
    if (self.tab_count == 0) return null;
    if (self.tab_hero_active[self.active_tab]) return null;
    const tree = self.tab_trees[self.active_tab];
    if (!pane_stash.isVisiblySplit(tree)) return null;
    if (tree.zoomed != null) return null;
    var grid = self.stackGrid() orelse return null;
    defer grid.deinit();
    const i = gridDivider(&grid, target) orelse return null;
    return winRect(grid.px(grid.result.dividers.items[i].node_frame));
}

/// Repaint ONE divider band through the normal paint cycle (T233).
///
/// InvalidateRect + UpdateWindow, deliberately NOT the `GetDC` + `paintDividers`
/// shortcut `layoutSplits` uses. **A chrome change that alters only COLOR goes
/// through `WM_PAINT`; `GetDC` is only for a region nothing will invalidate**
/// (T252). The shortcut exists for a band that MOVED — its old pixels are
/// already covered by a child and nothing would invalidate them — and it draws
/// straight to the window DC, outside the paint cycle, so the pixels it leaves
/// are not reproducible: they exist until the first `WM_PAINT` that covers that
/// region and then whatever `paintWindow` derives from state replaces them. For
/// a state change that IS derivable from state, invalidating is both shorter and
/// self-healing. Only the band rect is invalidated, so the panes never repaint
/// and there is no flicker.
///
/// The measured reason, re-measured for T252 (2026-08-11) because the reason
/// T233 recorded was wrong and would have mis-taught the next reader: a
/// `GetDC` paint IS visible to `PrintWindow(PW_RENDERFULLCONTENT)` — with
/// `paintWindow`'s divider pass compiled out, `split-divider.ps1` still captured
/// both the startup red band and a live re-color to cyan, against a control
/// build with neither painter where the band stayed red. What actually made
/// T233's HOVER invisible to the capture is that the hover state does not
/// survive: a posted `WM_MOUSEMOVE` sets it and the OS posts `WM_MOUSELEAVE`
/// within a frame, because `TrackMouseEvent` watches a real cursor that is not
/// there (`split-divider.ps1`'s own header says so, and its hover oracle is the
/// debug log for exactly that reason). So the rule above is about which paints
/// are REPRODUCIBLE, not about which pixels a capture can see.
fn refreshDividerBand(self: *Window, handle: ?SplitTree(PaneView).Node.Handle) void {
    const hwnd = self.hwnd orelse return;
    const h = handle orelse return;
    // With the accent bar's glow round it (T2253); the panes the glow
    // reaches over are children, which the window's DC never paints.
    var r = gutterBarReach(self.dividerBandRect(h) orelse return, self.scale);
    _ = w32.InvalidateRect(hwnd, &r, 0);
    _ = w32.UpdateWindow(hwnd);
}

/// `gutter` grown by how far a gutter bar's glow reaches past it (T2253).
fn gutterBarReach(gutter: w32.RECT, scale: f32) w32.RECT {
    const g = gutter_bar.glowReach(scale);
    return .{ .left = gutter.left - g, .top = gutter.top - g, .right = gutter.right + g, .bottom = gutter.bottom + g };
}

/// Repaint stack grip `index`'s gutter and its bar's glow (T2253).
fn refreshGripBand(self: *Window, index: ?usize) void {
    const hwnd = self.hwnd orelse return;
    const i = index orelse return;
    var grid = self.stackGrid() orelse return;
    defer grid.deinit();
    if (i >= grid.result.stack_handles.items.len) return;
    var r = gutterBarReach(winRect(grid.stackHandleGutter(i)), self.scale);
    _ = w32.InvalidateRect(hwnd, &r, 0);
    _ = w32.UpdateWindow(hwnd);
}

/// Set (or clear) the hovered stack grip (T2253), repainting on a change.
fn setGripHover(self: *Window, index: ?usize) void {
    if (self.hover_grip == index) return;
    const old = self.hover_grip;
    self.hover_grip = index;
    log.debug("grip hover={?d}", .{index});
    self.refreshGripBand(old);
    self.refreshGripBand(index);
}

/// Ask again which gutter the pointer is over, from where it actually is
/// (T2253; Mac 5e4f30144): a drag's end leaves the pointer on the gutter it
/// let go of, or off it - a drag pushed to a pane's minimum leaves the gutter
/// behind - and the bar must follow the pointer, not the drag. No readable
/// cursor (a background desktop) reads as "over nothing", the safe answer.
fn recheckGutterHover(self: *Window) void {
    var pt: w32.POINT = undefined;
    const hwnd = self.hwnd orelse return;
    if (w32.GetCursorPos_(&pt) == 0) {
        self.setDividerHover(null);
        self.setGripHover(null);
        self.setSidebarEdgeHover(false);
        return;
    }
    const over = w32.WindowFromPoint(pt) == hwnd;
    _ = w32.ScreenToClient(hwnd, &pt);
    self.setSidebarEdgeHover(over and self.onSidebarEdge(pt.x, pt.y));
    const h = self.gutterHoverAt(pt.x, pt.y);
    self.setDividerHover(h.split);
    self.setGripHover(h.grip);
}

/// The divider or grip under client point (`x`, `y`), the divider first, as
/// `recheckGutterHover` lights them.
fn gutterHoverAt(self: *Window, x: i32, y: i32) struct { split: ?SplitTree(PaneView).Node.Handle, grip: ?usize } {
    const div = self.hitTestDivider(x, y);
    return .{
        .split = if (div) |hit| hit.handle else null,
        .grip = if (div == null) if (self.hitTestStackGrip(x, y)) |g| g.index else null else null,
    };
}

/// Set the divider and grip hover from where the pointer is, WITHOUT
/// repainting (T4383): for a caller about to lay out and paint the whole
/// desk anyway, so the hover bar goes out in that one paint rather than in a
/// band refresh a compose after it. The sidebar edge is left to
/// `recheckGutterHover`: its bar is outside the grid's desk. No readable
/// cursor leaves the state alone, for `recheckGutterHover` to clear.
fn primeGutterHover(self: *Window) void {
    var pt: w32.POINT = undefined;
    const hwnd = self.hwnd orelse return;
    if (w32.GetCursorPos_(&pt) == 0) return;
    _ = w32.ScreenToClient(hwnd, &pt);
    const h = self.gutterHoverAt(pt.x, pt.y);
    self.hover_split = h.split;
    if (self.hover_grip != h.grip) log.debug("grip hover={?d}", .{h.grip});
    self.hover_grip = h.grip;
}

/// The gutter beside the pane sidebar that resizes it, in client pixels
/// (T2265; Mac a81db68f9 `PaneSidebarState.pinnedEdgeGrip`, and the rail's
/// since T2299, Mac 543489bca `edgeGrip`): elevated, all of the grid's margin
/// between the sidebar's card and the panes, as every resizer lives in a
/// gutter. Null when the sidebar is hidden, or in the flat style, whose grip
/// is the card's own margin inside the column (`pane_sidebar.edgeBand`).
pub fn sidebarEdgeGutter(self: *const Window) ?w32.RECT {
    if (self.sidebar == null) return null;
    if (self.paneSidebarMode() == .hidden) return null;
    if (!pane_sidebar.pinnedGripInGutter(self.paneStyle() == .elevated)) return null;
    const surface = self.surfaceRect();
    const grid = self.gridRect();
    if (grid.left <= surface.left or surface.bottom <= surface.top) return null;
    // Mid-glide it is the gutter as DRAWN (T2406, Mac 7e2d0a9da
    // `SidePanelResizeHandle.gutterInWindow`): the card and the grid's edge
    // both lag their places by the same amount, so the gutter between them
    // does too.
    const lag = self.paneSidebarFollowLag() orelse 0;
    return .{ .left = surface.left + lag, .top = surface.top, .right = grid.left + lag, .bottom = surface.bottom };
}

fn onSidebarEdge(self: *const Window, x: i32, y: i32) bool {
    const r = self.sidebarEdgeGutter() orelse return false;
    return x >= r.left and x < r.right and y >= r.top and y < r.bottom;
}

fn sidebarEdgeDragging(self: *const Window) bool {
    const sb = self.sidebar orelse return false;
    return sb.gutterDragging();
}

/// Set (or clear) the hover on the gutter beside the pinned sidebar (T2265),
/// repainting its bar on a change.
fn setSidebarEdgeHover(self: *Window, on: bool) void {
    if (self.hover_sidebar_edge == on) return;
    self.hover_sidebar_edge = on;
    log.debug("sidebar edge hover={}", .{on});
    self.refreshSidebarEdge();
}

/// Repaint the gutter beside the pinned sidebar and its bar's glow (T2265).
fn refreshSidebarEdge(self: *Window) void {
    const hwnd = self.hwnd orelse return;
    // Where the bar was last drawn too: mid-glide the gutter moves (T2406).
    if (self.sidebar_edge_shown) |old| {
        var o = old;
        _ = w32.InvalidateRect(hwnd, &o, 0);
    }
    var r = gutterBarReach(self.sidebarEdgeGutter() orelse {
        self.sidebar_edge_shown = null;
        return;
    }, self.scale);
    self.sidebar_edge_shown = r;
    _ = w32.InvalidateRect(hwnd, &r, 0);
    _ = w32.UpdateWindow(hwnd);
}

/// A drag of the gutter beside the pinned sidebar ended (T2265): the panel
/// settles its width, the bar goes out, and the gutter the pointer let go
/// over is asked again (Mac 5e4f30144's release-then-leave). The drag is
/// cleared before the capture is released, so the WM_CAPTURECHANGED that
/// re-enters here is a no-op.
fn endSidebarEdgeDrag(self: *Window) void {
    const sb = self.sidebar orelse return;
    if (!sb.gutterDragging()) return;
    sb.gutterDragEnd();
    _ = w32.ReleaseCapture();
    self.recheckGutterHover();
    self.refreshSidebarEdge();
}

/// A gutter's accent bar to paint, in client pixels (T2253).
const GutterPaint = struct {
    core: w32.RECT,
    strength: gutter_bar.Strength,
    color: color_math.Rgb,
};

/// The one gutter bar on show in the active tab, if any (T2253; Mac
/// `GutterBar`): the dragged gutter's at full strength, else the hovered
/// one's at half. A grip drag's bar sits on the grip of its kind nearest the
/// pointer, since the layout replaces the grip the drag began on as panes
/// fold and come out (Mac `GutterBar.replacement`).
fn litGutterBar(self: *Window, grid_opt: ?*const pane_stack_grid.Grid) ?GutterPaint {
    const hovered: ?gutter_bar.Gutter = if (self.hover_split) |h|
        .{ .divider = @intCast(h.idx()) }
    else if (self.hover_grip) |g|
        .{ .grip = g }
    else if (self.hover_sidebar_edge) .sidebar_edge else null;
    const dragged: ?gutter_bar.Gutter = if (self.dragging_split)
        .{ .divider = @intCast(self.drag_split_handle.idx()) }
    else if (self.grip_drag) |g| blk: {
        const grid = grid_opt orelse break :blk null;
        break :blk if (nearestGrip(grid, g.direction, std.meta.activeTag(g.kind), g.at)) |b| .{ .grip = b } else null;
    } else if (self.sidebarEdgeDragging()) .sidebar_edge else null;
    const l = gutter_bar.lit(hovered, dragged) orelse {
        self.logGutterBar(null, .{ .r = 0, .g = 0, .b = 0 });
        return null;
    };
    const found: struct { gutter: w32.RECT, dir: pane_stack_layout.Direction } = switch (l.gutter) {
        .divider => |node| blk: {
            const grid = grid_opt orelse return null;
            for (grid.result.dividers.items, 0..) |d, i| {
                if (d.node == node) break :blk .{ .gutter = winRect(grid.dividerGutter(i)), .dir = d.direction };
            }
            // A divider drag that folded its row into one stack (T2263) is
            // dragging the grip that took the divider's place: the bar stays
            // on it, the nearest the hand along the drag (T2270; Mac
            // `GutterBar.replacement`). Before this the bar went out for the
            // whole fold.
            if (!self.dragging_split or self.row_drag == null) return null;
            const dir: pane_stack_layout.Direction = switch (self.drag_split_layout) {
                .horizontal => .horizontal,
                .vertical => .vertical,
            };
            const i = nearestGrip(grid, dir, null, self.drag_split_at) orelse return null;
            break :blk .{ .gutter = winRect(grid.stackHandleGutter(i)), .dir = dir };
        },
        .grip => |i| blk: {
            const grid = grid_opt orelse return null;
            if (i >= grid.result.stack_handles.items.len) return null;
            break :blk .{ .gutter = winRect(grid.stackHandleGutter(i)), .dir = grid.result.stack_handles.items[i].direction };
        },
        .sidebar_edge => .{ .gutter = self.sidebarEdgeGutter() orelse return null, .dir = .horizontal },
    };
    // The drag's bar stays over the gutter as it is drawn (T2270; Mac
    // `GutterBar.place` + `PaneStageView.shownGutter`): mid-glide the cards
    // beside it are still on their way to where the layout puts them, and
    // every glide frame lays out again, which repaints the bar here.
    const shown: w32.RECT = blk: {
        if (l.strength != .drag) break :blk found.gutter;
        const s = if (self.stack_slide) |*sl| sl else break :blk found.gutter;
        const g = found.gutter;
        const tol: i32 = @intFromFloat(@round(1.5 * self.scale));
        const at = s.shownGutter(
            .{ .left = g.left, .top = g.top, .right = g.right, .bottom = g.bottom },
            found.dir == .horizontal,
            @max(tol, 1),
        ) orelse break :blk g;
        break :blk winRect(at);
    };
    self.logGutterBarAt(found.gutter, shown);
    const core = gutter_bar.barIn(.{
        .left = shown.left,
        .top = shown.top,
        .right = shown.right,
        .bottom = shown.bottom,
    }, switch (found.dir) {
        .horizontal => .across_x,
        .vertical => .across_y,
    }, self.scale);
    // Mac paints `controlAccentColor` as-is; here it is held to the design
    // system's 3:1 floor against the panes' background, as every other
    // accent the window draws is (`chrome_theme.accentOn`), so a dark accent
    // on a dark terminal still shows its gutter.
    const bg = self.app.config.background;
    const color = chrome_theme.accentOn(.{ .r = bg.r, .g = bg.g, .b = bg.b }, system_colors.accentCached());
    self.logGutterBar(l, color);
    return .{
        .core = .{ .left = core.left, .top = core.top, .right = core.right, .bottom = core.bottom },
        .strength = l.strength,
        .color = color,
    };
}

/// Debug-build oracle for `split-divider.ps1`: which gutter bar a paint
/// showed, and in what colour, logged when it changes.
fn logGutterBar(self: *Window, l: ?gutter_bar.Lit, color: color_math.Rgb) void {
    const same = if (self.gutter_bar_logged) |old|
        (if (l) |new| old.gutter.eql(new.gutter) and old.strength == new.strength else false)
    else
        l == null;
    if (same) return;
    self.gutter_bar_logged = l;
    if (l) |v| {
        log.debug("gutter bar {s} {s} rgb={d},{d},{d}", .{ @tagName(v.gutter), @tagName(v.strength), color.r, color.g, color.b });
    } else log.debug("gutter bar none", .{});
}

/// The stack grip running `direction` whose gutter's middle is nearest `at`
/// along the row, of kind `kind` when one is named (T2253, T2270; Mac
/// `GutterBar.replacement`): where a drag's bar sits once the layout has
/// replaced the gutter the drag began on.
fn nearestGrip(
    grid: *const pane_stack_grid.Grid,
    direction: pane_stack_layout.Direction,
    kind: ?std.meta.Tag(pane_stack_layout.StackHandle.Kind),
    at: i32,
) ?usize {
    var best: ?usize = null;
    var best_d: i32 = std.math.maxInt(i32);
    for (grid.result.stack_handles.items, 0..) |sh, i| {
        if (sh.direction != direction) continue;
        if (kind) |k| if (std.meta.activeTag(sh.kind) != k) continue;
        const r = grid.stackHandleGutter(i);
        const mid = if (direction == .horizontal) @divFloor(r.left + r.right, 2) else @divFloor(r.top + r.bottom, 2);
        const d: i32 = @intCast(@abs(mid - at));
        if (d < best_d) {
            best_d = d;
            best = i;
        }
    }
    return best;
}

/// Debug-build oracle for `stack-fold-slide.ps1` (T2270): a dragged gutter's
/// bar drawn away from its laid-out gutter because the cards beside it are
/// still gliding, logged when that place changes.
fn logGutterBarAt(self: *Window, laid: w32.RECT, shown: w32.RECT) void {
    if (std.meta.eql(laid, shown)) {
        self.gutter_bar_at_logged = null;
        return;
    }
    if (self.gutter_bar_at_logged) |old| if (std.meta.eql(old, shown)) return;
    self.gutter_bar_at_logged = shown;
    log.debug("gutter bar gliding at {d},{d} laid out at {d},{d}", .{ shown.left, shown.top, laid.left, laid.top });
}

/// Repaint EVERY divider band of the active tab through the paint cycle
/// (T252) — `refreshDividerBand` for the whole tree, one `UpdateWindow` at the
/// end. The config reload's re-color is the caller: `split-divider-color`
/// changed, no band moved.
///
/// Band by band rather than one invalidation of the surface rect: the gaps are
/// the only thing `paintWindow` draws down there, and a rect spanning the panes
/// would hand every pane child an erase-background it does not need.
pub fn refreshAllDividerBands(self: *Window) void {
    const hwnd = self.hwnd orelse return;
    if (self.tab_count == 0) return;
    if (self.tab_hero_active[self.active_tab]) return;
    const tree = self.tab_trees[self.active_tab];
    if (!pane_stash.isVisiblySplit(tree)) return;
    if (tree.zoomed != null) return;

    var bands: usize = 0;
    for (tree.nodes, 0..) |node, i| {
        switch (node) {
            .leaf => continue,
            .split => {},
        }
        const handle: SplitTree(PaneView).Node.Handle = @enumFromInt(
            @as(SplitTree(PaneView).Node.Handle.Backing, @intCast(i)),
        );
        var r = self.dividerBandRect(handle) orelse continue;
        _ = w32.InvalidateRect(hwnd, &r, 0);
        bands += 1;
    }
    // Debug-build oracle for split-divider.ps1: the pixel probe proves the new
    // color reached the capture, and this proves THIS code is what asked for
    // it. Without it the re-color assertion passes on a build with the repaint
    // deleted - not because anything else in the reload path invalidates the
    // client area (T765 measured every step of `onConfigChange`; none of them
    // dirty a pixel), but because the probe itself is a `PrintWindow`, which
    // repaints the whole client from current state before it photographs it.
    // See `logReloadUpdateRegion`.
    log.debug("divider bands invalidated count={d}", .{bands});
    if (bands > 0) _ = w32.UpdateWindow(hwnd);
}

/// Set (or clear) the hovered split divider, repainting when it changed.
/// Idempotent — WM_MOUSEMOVE fires for every pixel of travel, and only a
/// transition is worth a repaint.
fn setDividerHover(self: *Window, handle: ?SplitTree(PaneView).Node.Handle) void {
    const same = if (self.hover_split) |old|
        (if (handle) |new| old == new else false)
    else
        handle == null;
    if (same) return;
    const old = self.hover_split;
    self.hover_split = handle;
    // Debug-build oracle for split-divider.ps1 (the hero-mode.ps1 idiom):
    // the hot state is a paint decision, so a test that cannot hold a real
    // pointer still has something to read.
    log.debug("divider hover={?d}", .{if (handle) |h| @as(?u16, @intFromEnum(h)) else null});
    self.refreshDividerBand(old);
    self.refreshDividerBand(handle);
}

/// Pointer moved over the content area (not the tab bar, not hero mode):
/// light the divider whose grab band it is in. Registers TrackMouseEvent
/// (shared `tracking_mouse` flag with the tab bar and hero chrome) so
/// WM_MOUSELEAVE puts the band back.
///
/// The band's outer edges lie OVER the pane children; they reach here
/// because those panes answer HTTRANSPARENT there (App.surfaceWndProc's
/// WM_NCHITTEST, T94) — the same fall-through the resize cursor rides on.
fn updateDividerHover(self: *Window, x: i32, y: i32) void {
    if (!self.tracking_mouse) {
        if (self.hwnd) |hwnd| {
            var tme = w32.TRACKMOUSEEVENT{
                .cbSize = @sizeOf(w32.TRACKMOUSEEVENT),
                .dwFlags = w32.TME_LEAVE,
                .hwndTrack = hwnd,
                .dwHoverTime = 0,
            };
            _ = w32.TrackMouseEvent(&tme);
            self.tracking_mouse = true;
        }
    }
    const div = self.hitTestDivider(x, y);
    self.setDividerHover(if (div) |hit| hit.handle else null);
    // A grip's gutter lights the same way (T2253); never both at once.
    self.setGripHover(if (div == null) if (self.hitTestStackGrip(x, y)) |g| g.index else null else null);
    self.setStripHover(self.stackStripAt(x, y));
}

fn startDividerDrag(self: *Window, handle: SplitTree(PaneView).Node.Handle, layout: SplitTree(PaneView).Split.Layout) void {
    self.dragging_split = true;
    // T2769: this drag's compositor moves, from its first.
    self.comp_drag_stats.reset();
    self.comp_drag_base = null;
    self.comp_drag_moves = 0;
    // T2448: the glide line covers this drag's glide, not a glide before it.
    self.glide_stats.reset();
    self.glide_between_mark = .{};
    self.drag_layout_deferred = 0;
    self.drag_wm_paints = 0;
    self.drag_wm_paint_us = 0;
    self.pane_desk.memo_hits = 0;
    self.pane_desk.memo_misses = 0;
    self.pane_desk.memo_partial = 0;
    self.pane_desk.compose_ns = 0;
    self.pane_desk.blit_ns = 0;
    self.pane_desk.partial_permille = 0;
    if (self.chrome_host) |*ch| {
        ch.desk_full = 0;
        ch.desk_partial = 0;
        ch.desk_partial_px = 0;
    }
    self.drag_split_handle = handle;
    self.drag_split_layout = layout;
    self.adoptDisplayedRatios();
    // The dragged NODE's own region, not the surface (T495): a nested
    // split's ratio is relative to its sub-rectangle, and mapping the
    // pointer against the whole surface teleported the second divider of a
    // 3-column layout ~200px right on the first motion tick.
    const region = self.splitRegionRect(handle);
    self.drag_start_rect = region orelse self.gridRect();
    // T533: freeze the tree the drag is solved against. Only when the node's
    // own region resolved — compensating against the surface rect would pin
    // boundaries to positions the layout never puts them at.
    self.drag_node_len = if (region != null) self.snapshotDragNodes() else 0;
    self.beginDividerRowDrag(handle);
    self.syncViewerDragFade();
    // Held hover: the band must not drop back to rest the instant it is
    // grabbed, and mid-drag the pointer routinely leaves the band.
    self.hover_split = handle;
    self.refreshDividerBand(handle);
    if (self.hwnd) |hwnd| _ = w32.SetCapture(hwnd);
}

/// The row the grabbed divider is in (T2124, T2263): a divider is a gutter of
/// its row like any grip, so the drag makes the row what the gutter's
/// position makes of it. Where the split starts in its row, and how many of
/// the row's items lie before it. No row drag when the divider is not one the
/// layout reported.
fn beginDividerRowDrag(self: *Window, handle: SplitTree(PaneView).Node.Handle) void {
    self.endRowDrag();
    var grid = self.stackGrid() orelse return;
    defer grid.deinit();
    const i = gridDivider(&grid, handle) orelse return;
    const d = grid.result.dividers.items[i];
    self.beginRowDrag(d.row, d.direction, d.index, d.node_frame.start(d.direction) - d.row.start);
}

/// Flatten the active tab's tree into `drag_nodes` for `split_resize.plan`.
/// Returns how many nodes were captured, or 0 when the tree does not fit —
/// which the drag reads as "no compensation", never as an error.
fn snapshotDragNodes(self: *Window) usize {
    return self.snapshotNodes(&self.drag_nodes);
}

/// Flatten the active tab's tree into `out` for `split_resize.plan`. Returns
/// how many nodes were captured, or 0 when the tree does not fit — which every
/// caller reads as "no compensation", never as an error.
///
/// Kept separate from the drag's own buffer so the keyboard path (T1129) can
/// solve against a scratch snapshot without disturbing the pre-drag one a live
/// mouse drag is still replaying against.
fn snapshotNodes(self: *Window, out: []split_resize.Node) usize {
    if (self.tab_count == 0) return 0;
    const tree = self.tab_trees[self.active_tab];
    if (tree.nodes.len == 0 or tree.nodes.len > out.len) return 0;
    for (tree.nodes, 0..) |node, i| {
        out[i] = switch (node) {
            .leaf => .leaf,
            // T1839: a split with an all-stashed side is laid out collapsed
            // (T1827), so the solver must see it collapsed too - its whole
            // range belongs to the visible side, and its ratio (the slot a
            // restored pane returns to) is never re-planned. The stashed side
            // is still described, but nothing walks into it.
            .split => |s| if (!pane_stash.splitShowing(tree, @as(SplitTree(PaneView).Node.Handle, @enumFromInt(i))))
                if (pane_stash.subtreeVisible(tree, s.left))
                    .{ .pass = @intFromEnum(s.left) }
                else if (pane_stash.subtreeVisible(tree, s.right))
                    .{ .pass = @intFromEnum(s.right) }
                else
                    .leaf
            else
                .{
                    .split = .{
                        // Exhaustive on purpose: a new SplitTree layout variant has to
                        // become a compile error here rather than a silent axis.
                        .layout = switch (s.layout) {
                            .horizontal => .horizontal,
                            .vertical => .vertical,
                        },
                        .ratio = @floatCast(s.ratio),
                        .left = @intFromEnum(s.left),
                        .right = @intFromEnum(s.right),
                    },
                },
        };
    }
    return tree.nodes.len;
}

/// Whether the snapshot still describes the tree we are about to resize. A
/// pane can exit mid-drag and rebuild the tree under us; applying stale
/// handles would then resize whatever now sits at those indices. Cheap and
/// conservative — a mismatch drops to the uncompensated path for the rest of
/// the drag, which is exactly the pre-T533 behavior.
fn dragSnapshotMatches(self: *Window) bool {
    if (self.drag_node_len == 0) return false;
    if (self.tab_count == 0) return false;
    const tree = self.tab_trees[self.active_tab];
    if (tree.nodes.len != self.drag_node_len) return false;
    const idx = self.drag_split_handle.idx();
    if (idx >= tree.nodes.len) return false;
    return switch (tree.nodes[idx]) {
        .leaf => false,
        .split => |s| s.layout == self.drag_split_layout,
    };
}

/// One tick of a drag the user is watching (T1343; the sidebar edge's too
/// since T2359), costed from the layout pass it just ran.
pub fn recordDragTick(self: *Window, tick_us: u64) void {
    const panes = if (self.tab_count == 0) 0 else self.leafCount(self.active_tab);
    self.drag_stats.record(.{
        .tick_us = tick_us,
        .wait_us = self.frame_wait_last_us,
        .panes = panes,
        .waits = self.frame_wait_count,
        .timeouts = self.frame_wait_timeouts,
        .woken = self.frame_wait_woken,
        .stale = self.frame_wait_stale,
        .resizes = self.frame_wait_resizes,
        .overlay_us = self.frame_overlay_us,
        .resize_us = self.frame_resize_us,
        .layout_us = self.frame_layout_us,
        .place_us = self.frame_place_us,
        .paint_us = self.frame_paint_us,
        .cards_us = self.frame_cards_us,
        .chrome_moves = chrome_fanout.state.counts.moves,
        .chrome_sb_moves = chrome_fanout.state.counts.moveCount(.scrollbar),
        .chrome_dim_moves = chrome_fanout.state.counts.moveCount(.dim),
        .chrome_blits = chrome_fanout.state.counts.blits,
        .chrome_heals = chrome_fanout.state.counts.heals,
        .chrome_skipped = chrome_fanout.state.counts.blits_skipped +|
            chrome_fanout.state.counts.heals_skipped,
        .chrome_move_us = chrome_fanout.state.counts.move_ns / std.time.ns_per_us,
        .viewer_syncs = ViewerPane.sync_cost.count,
        .viewer_us = ViewerPane.sync_cost.total_ns / std.time.ns_per_us,
        .viewer_nav_us = ViewerPane.sync_cost.nav_ns / std.time.ns_per_us,
        .viewer_bounds_us = ViewerPane.sync_cost.bounds_ns / std.time.ns_per_us,
        .viewer_toc_us = ViewerPane.sync_cost.toc_ns / std.time.ns_per_us,
    });
}

fn updateDividerDrag(self: *Window, x: i32, y: i32) void {
    if (!self.dragging_split) return;
    // T1343: this whole call is one frame of the drag the user is watching,
    // so time it end to end rather than timing the parts we suspect.
    var timer = if (self.drag_perf_on) std.time.Timer.start() catch null else null;
    defer if (timer) |*t| self.recordDragTick(t.read() / std.time.ns_per_us);
    // T2769: and from the same instant, the move's pointer-to-commit.
    self.comp_drag_move_t0 = if (self.drag_perf_on) std.time.Instant.now() catch null else null;
    // T2770's seam: a window-thread stall in the middle of the drag.
    self.comp_drag_moves +|= 1;
    CompDragThread.debugStall(self.comp_drag_moves);
    // T4016: the frame lab's planted `place` hold starts on its move.
    lab_plant.onDragMove(self.comp_drag_moves);
    const rect = self.drag_start_rect;
    const handle = self.drag_split_handle;

    const start, const end, const pos = switch (self.drag_split_layout) {
        .horizontal => .{ rect.left, rect.right, x },
        .vertical => .{ rect.top, rect.bottom, y },
    };
    self.drag_split_at = pos;
    // A divider is a gutter of its row (T2263, Mac `dragRow`): the row is
    // what the gutter's position makes of it - the two panes beside it
    // resizing, then the next giving way, then the outermost folding into a
    // strip once there is no room for them all at their minimums - and back
    // where the drag began it is exactly as it was.
    if (self.row_drag != null) moved: {
        const step = self.rowDragMoved(@floatFromInt(pos - start)) orelse break :moved;
        const rd = &self.row_drag.?;
        self.applyRowDrag(step);
        self.rowDragStepped(step);
        if (step.restacked) log.info("divider drag run={d}..{d} of {d}", .{ rd.run.lo, rd.run.hi, rd.row.items.len });
        self.layoutDragStep();
        return;
    }

    // On the engine's geometry (T2125): a ratio is the left side's share of
    // the pane sizes, so the pointer is mapped through the same gutters the
    // layout puts in, or the divider sits half a gutter off the pointer.
    const new_ratio = if (self.dragSnapshotMatches()) split_resize.ratioAt(
        self.drag_nodes[0..self.drag_node_len],
        @intFromEnum(handle),
        start,
        end,
        pos,
        self.stackGapPx(),
    ) else split_geometry.dragRatio(start, end, pos);

    // T533: the dragged divider exchanges space with its two adjacent PANES,
    // so every other boundary in the tab holds its absolute position. `plan`
    // returns the dragged node's ratio first and the compensating ratios
    // behind it; a tree it cannot solve returns 0 and we resize just the one
    // node, which is what this did before.
    // `replay`, not bare `plan` (T1839): each tick lands in the LIVE tree, so
    // splits this tick does not re-pin go back to the snapshot rather than
    // keeping an earlier tick's answer. Sized to the snapshot so the restores
    // never truncate.
    var adjustments: [MAX_DRAG_NODES]split_resize.Adjust = undefined;
    const n = if (self.dragSnapshotMatches()) split_resize.replay(
        self.drag_nodes[0..self.drag_node_len],
        @intFromEnum(handle),
        start,
        end,
        new_ratio,
        self.stackGapPx(),
        &adjustments,
    ) else 0;

    if (n == 0) {
        self.setSplitRatio(self.active_tab, @intFromEnum(handle), new_ratio);
    } else for (adjustments[0..n]) |a| {
        self.setSplitRatio(self.active_tab, a.handle, a.ratio);
    }
    self.layoutDragStep();
}

/// Lay out what a drag's motion tick just changed - unless the fold glide's
/// clock is running, which lays the window out on its next frame anyway
/// (T2448). A mouse move and a glide frame each used to run a full layout
/// pass, one behind the other on the UI thread, so the glide drew one frame
/// per pair of passes: 60-100 ms apart in the user's window, where a pass
/// cost 30-50. Left to the glide, the motion lands at most a frame later, in
/// the same pass that moves the cards.
fn layoutDragStep(self: *Window) void {
    self.noteDragMotion();
    if (self.stack_slide_last != null and self.stack_slide != null) {
        self.drag_layout_deferred +|= 1;
        self.drag_layout_pending = true;
        return;
    }
    // In the composition tree the panes' visuals follow the pointer first,
    // and the pass that moves their windows coalesces behind them (T2769).
    if (self.compDragMove()) return;
    self.drag_layout_pending = false;
    var lt = if (self.drag_perf_on) std.time.Timer.start() catch null else null;
    self.layoutSplitsLive();
    if (lt) |*t| self.frame_layout_us = t.read() / std.time.ns_per_us;
}

var comp_drag_serial_state: ?bool = null;

/// `GHOZTTY_COMP_DRAG_SERIAL=1`: a drag move in the composition tree runs its
/// whole layout pass before anything reaches the screen, as before T2769 -
/// the A/B, and the negative control of drag-perf.ps1's pointer-to-commit row.
fn compDragSerial() bool {
    if (comp_drag_serial_state) |v| return v;
    const v = std.process.hasNonEmptyEnvVarConstant("GHOZTTY_COMP_DRAG_SERIAL");
    comp_drag_serial_state = v;
    return v;
}

var viewer_preplace_state: ?bool = null;

/// `GHOZTTY_VIEWER_PREPLACE=1` (T4149): a divider drag move writes a
/// composition-hosted viewer page ahead of its layout pass on EVERY step, as
/// before T4149, for an A/B. By default only a step that moves the page's
/// origin out goes ahead (`comp_drag.viewerGoesAhead`). 2026-12-06 night
/// film, 1- and 4-pane vertical cells, three runs each: 8/5/3 and 2/5/5
/// NAV-VS-PAGE frames with the knob, 1/0/2 and 0/1/0 without. Read once.
fn viewerPreplaceOn() bool {
    if (viewer_preplace_state) |v| return v;
    const v = std.process.hasNonEmptyEnvVarConstant("GHOZTTY_VIEWER_PREPLACE");
    viewer_preplace_state = v;
    return v;
}

var viewer_drag_ahead_state: ?bool = null;

/// `GHOZTTY_VIEWER_DRAG_AHEAD=1` (T4332): a divider drag hands a
/// composition-hosted page on the dragged gutter to the drag thread as T4149
/// did (outward steps ahead, inward ones to the pass), for the night film's
/// A/B. By default such a page waits for the window pass, which draws the
/// gutter it rides. Read once.
fn viewerDragAheadOn() bool {
    if (viewer_drag_ahead_state) |v| return v;
    const v = std.process.hasNonEmptyEnvVarConstant("GHOZTTY_VIEWER_DRAG_AHEAD");
    viewer_drag_ahead_state = v;
    if (v) log.info("divider drag: viewer pages on the gutter ride the drag thread (GHOZTTY_VIEWER_DRAG_AHEAD, T4332)", .{});
    return v;
}

var viewer_still_ahead_state: ?bool = null;

/// `GHOZTTY_VIEWER_STILL_AHEAD=1` (T4153): a still divider-drag step hands a
/// composition-hosted page whose origin sits on the dragged gutter to the
/// drag thread, as T4149 did, for the night film's A/B. By default such a
/// page goes ahead only on a step that moves its origin out
/// (`comp_drag.viewerGoesAhead`). Read once.
fn viewerStillAheadOn() bool {
    if (viewer_still_ahead_state) |v| return v;
    const v = std.process.hasNonEmptyEnvVarConstant("GHOZTTY_VIEWER_STILL_AHEAD");
    viewer_still_ahead_state = v;
    if (v) log.info("divider drag: still steps hand the viewer page to the drag thread (GHOZTTY_VIEWER_STILL_AHEAD, T4153)", .{});
    return v;
}

/// Nanoseconds since this drag's first move, on the monotonic clock.
pub fn compDragNow(self: *Window) u64 {
    const now = std.time.Instant.now() catch return 0;
    const base = self.comp_drag_base orelse {
        self.comp_drag_base = now;
        return 0;
    };
    return now.since(base);
}

/// Whether the thread has a newer pointer move waiting: the move after this
/// one will write the visuals and decide about the pass itself.
fn newerMoveQueued() bool {
    var msg: w32.MSG = undefined;
    return w32.PeekMessageW(&msg, null, w32.WM_MOUSEMOVE, w32.WM_MOUSEMOVE, w32.PM_NOREMOVE) != 0;
}

/// One drag move in the composition tree (T2769): the pane visuals go where
/// the layout puts them and commit, then the layout pass runs now or is left
/// to the next move or the frame timer (`comp_drag.decide`). True when the
/// move was handled here, pass or no pass; false when the panes are not in a
/// tree (or the drag is the serial A/B), and the caller lays out as before.
pub fn compDragMove(self: *Window) bool {
    if (!self.preplaceDragVisuals()) {
        self.compDragThreadIdle();
        return false;
    }
    const period = FrameClock.periodNs();
    const now = self.compDragNow();
    const st = &self.comp_drag_stats;
    const pass = comp_drag.decide(now, st.last_pass_ns, st.pending_ns, period, newerMoveQueued());
    if (pass != .run) {
        st.recordSkip(pass, now);
        self.drag_layout_pending = true;
        if (pass == .skip_frame) if (self.hwnd) |h| {
            _ = w32.SetTimer(h, COMP_DRAG_TIMER_ID, comp_drag.timerDelayMs(now, st.last_pass_ns orelse now, period), null);
        };
        return true;
    }
    self.compDragPass(now, period);
    return true;
}

/// The coalesced layout pass of a drag in the composition tree (T2769), and
/// - for a sidebar-edge drag - the panel's own sync and paint behind it.
pub fn compDragPass(self: *Window, now: u64, period: u64) void {
    if (self.hwnd) |h| _ = w32.KillTimer(h, COMP_DRAG_TIMER_ID);
    self.comp_drag_stats.recordPass(now, period);
    self.drag_layout_pending = false;
    var lt = if (self.drag_perf_on) std.time.Timer.start() catch null else null;
    // Not under the composition thread's lock as a whole: the pass waits on
    // the panes' resized frames, and the thread must keep moving the edge
    // through exactly that. Each visual write takes the lock on its own
    // (`Surface.syncTreeVisual`, T2770).
    // T4149: a composition-hosted viewer page is placed by this pass alone
    // (`viewerPreplaceOn`), committed at once from its host's `WM_MOVE`.
    // Holding that commit to the pass's end was filmed (2026-12-06) and made
    // the page trail its window instead: 13 and 16 frames against 0 and 2.
    self.layoutSplitsLive();
    if (lt) |*t| self.frame_layout_us = t.read() / std.time.ns_per_us;
    if (self.comp_drag_sidebar_pending) {
        self.comp_drag_sidebar_pending = false;
        self.sidebarTickTail();
    }
}

/// The frame timer of a drag move that left its pass (T2769): the pointer
/// stopped, or no move came for the rest of the frame, and the windows still
/// have to land where the visuals already are.
fn compDragTimerTick(self: *Window) void {
    if (self.hwnd) |h| _ = w32.KillTimer(h, COMP_DRAG_TIMER_ID);
    if (!self.drag_layout_pending) return;
    if (self.stack_slide_last != null and self.stack_slide != null) return;
    self.compDragPass(self.compDragNow(), FrameClock.periodNs());
}

/// A drag in the composition tree is over (T2769): whatever pass its last
/// moves left behind runs now, and the drag's line is written.
pub fn compDragEnd(self: *Window, comptime what: []const u8) void {
    if (self.hwnd) |h| _ = w32.KillTimer(h, COMP_DRAG_TIMER_ID);
    const st = self.comp_drag_stats;
    defer {
        self.comp_drag_stats.reset();
        self.comp_drag_base = null;
        self.comp_drag_move_t0 = null;
    }
    if (st.commits == 0) return;
    if (!self.drag_perf_on) return;
    // Where the drag left things: every pane visual back over its window, and
    // every window at the slot the layout gives it - no residual offset.
    var landed: u32 = 0;
    var off: u32 = 0;
    if (self.hwnd) |parent| if (self.stackGrid()) |laid| {
        var grid = laid;
        defer grid.deinit();
        var it = self.tab_trees[self.active_tab].iterator();
        while (it.next()) |entry| {
            const view = entry.view;
            const sf = view.surface() orelse continue;
            if (sf.tree_visual == null) continue;
            const h = view.hwnd() orelse continue;
            const p = grid.placement(pane_stack_grid.viewId(view)) orelse continue;
            if (p.is_tucked) continue;
            const want = self.leafRect(view, winRect(p.rect));
            const real = childClientRect(parent, h) orelse continue;
            const at_slot = real.left == want.left and real.top == want.top and
                real.right == want.right and real.bottom == want.bottom;
            if (sf.tree_glide_at == null and at_slot) landed += 1 else off += 1;
        }
    };
    // The perf line (drag-perf.ps1 reads it). Info, as the drag line is: a
    // release run is what a drag's cost is read off.
    log.info(what ++ " drag comp landed={d} off={d}", .{ landed, off });
    log.info(
        what ++ " drag comp commits={d} mean_commit_us={d} max_commit_us={d} passes={d} " ++
            "skipped_queued={d} skipped_frame={d} passes_inside_frame={d} period_us={d}",
        .{
            st.commits,
            st.meanCommitUs(),
            st.commit_max_us,
            st.passes,
            st.skipped_queued,
            st.skipped_frame,
            st.passes_inside_frame,
            FrameClock.periodNs() / std.time.ns_per_us,
        },
    );
}

/// `WM_TIMER` for `chrome_comp.IdleTrim.timer_id` (T4176): the chrome host's
/// commits went quiet, so it gives back the composition copies the last
/// burst left. Held off while the drag thread commits on the same device.
fn chromeIdleTrimTick(self: *Window, hwnd: w32.HWND) void {
    const host = if (self.chrome_host) |*h| h else {
        _ = w32.KillTimer(hwnd, chrome_comp.IdleTrim.timer_id);
        return;
    };
    if (host.idleTrimTick(self.comp_drag_thread != null)) _ = w32.KillTimer(hwnd, chrome_comp.IdleTrim.timer_id);
}

/// Start the drag's composition thread (T2770) the first time a move writes
/// the visuals: a divider drag, or a sidebar-edge drag (T2815), with the knob
/// on.
fn compDragThreadEnsure(self: *Window, host: *chrome_comp.Host) void {
    if (self.comp_drag_thread != null) return;
    if (!self.dragging_split and !self.comp_drag_sidebar_pending) return;
    if (!CompDragThread.enabled()) return;
    self.comp_drag_thread = CompDragThread.start(self.app.core_app.alloc, host.dcomp);
    self.comp_drag_thread_sidebar = !self.dragging_split;
    if (self.comp_drag_thread != null) log.debug("{s} drag composition thread started", .{self.compDragKind()});
}

/// A move the window pass carries whole (a fold, an unfold, a glide, the
/// sidebar tucking into its rail): the composition thread's model no longer
/// describes the screen, so it is dropped and the thread writes nothing until
/// a move publishes a new one (T2815) - extrapolating the old one would fight
/// the glide over the same visuals.
pub fn compDragThreadIdle(self: *Window) void {
    const t = self.comp_drag_thread orelse return;
    const take = !t.lockedByMe();
    if (take) t.acquire();
    defer if (take) t.release();
    t.publish(.{ .axis = .x, .base = 0, .min = 0 }, &.{});
}

/// Which drag the composition thread is following, for its lines: fixed when
/// it starts, since a divider drag's end clears `dragging_split` before the
/// thread stops.
fn compDragKind(self: *const Window) []const u8 {
    return if (self.comp_drag_thread_sidebar) "sidebar" else "divider";
}

/// Stop the drag's composition thread (button-up, capture loss, window
/// close): joined before anything it held can go, its line written, and the
/// shadows it moved behind the host's back forgotten so the next placement
/// goes out.
pub fn compDragThreadStop(self: *Window) void {
    const t = self.comp_drag_thread orelse return;
    const kind = self.compDragKind();
    self.comp_drag_thread = null;
    // A held divider pass still locking the thread out (T4332) lets go first:
    // the join below waits on a tick that waits on that lock.
    if (self.frame_hold_thread == t) {
        self.frame_hold_thread = null;
        t.release();
    }
    const viewer_pages = self.comp_drag_viewer_pages;
    const viewer_moving = self.comp_drag_viewer_moving;
    const viewer_held = self.comp_drag_viewer_held;
    self.comp_drag_viewer_pages = 0;
    self.comp_drag_viewer_moving = 0;
    self.comp_drag_viewer_held = 0;
    var st = t.stop();
    // Whatever the thread extrapolated, the window lays out the truth once
    // more before the drag is over.
    if (st.writes > 0) self.drag_layout_pending = true;
    if (self.tab_count > 0) {
        var it = self.tab_trees[self.active_tab].iterator();
        while (it.next()) |entry| {
            // A viewer page the thread moved (T4085), and the band and card
            // mirror it narrowed with it, back over their host.
            if (entry.view.viewer()) |vp| {
                if (vp.comp_visual != null) vp.placeCompPage();
                continue;
            }
            const sf = entry.view.surface() orelse continue;
            sf.compDragForgetShadow();
            // Back to the window thread's own pose, wherever the thread left it.
            if (sf.tree_visual != null) sf.syncTreeVisual();
        }
    }
    // And the gutter back to the desk (T4294).
    self.dropDragGutter();
    // The drag's gutter pairs end with it, after its summary (T4330).
    defer commit_coherence.forget(commit_coherence.desk_gutter);
    if (!self.drag_perf_on) return;
    log.info(
        "{s} drag thread ticks={d} writes={d} ticks_in_stall={d} writes_in_stall={d} clamped={d} lag_p95_us={d} lag_max_us={d}",
        .{ kind, st.ticks, st.writes, st.ticks_in_stall, st.writes_in_stall, st.clamped, st.lagP95(), st.lag_max_us },
    );
    log.info(
        "{s} drag thread stall skips same={d} empty={d} dead={d} nocursor={d} commit_retries={d}",
        .{ kind, st.stall_same, st.stall_empty, st.stall_dead, st.stall_nocursor, st.commit_retries },
    );
    // T4085: composition-hosted viewer pages the thread moved with the panes;
    // T4332: and those held to the window pass with the desk-drawn gutter.
    log.info("{s} drag thread viewers pages={d} moving={d} held={d}", .{ kind, viewer_pages, viewer_moving, viewer_held });
    // T4074: commits that carried a viewer page and its riders apart.
    // T4330: and the gutter drawn apart from the viewer pages it drives.
    if (commit_coherence.enabled()) {
        const cc = commit_coherence.totals();
        log.info("{s} drag commit coherence commits={d} splits={d} gutter_splits={d} gutter_pairs={d}", .{ kind, cc.commits, cc.splits, cc.gutter_splits, cc.gutter_pairs });
    }
    // T2814: where the cursor-to-commit lag goes.
    log.info(
        "{s} drag thread lag split lock_p95_us={d} lock_max_us={d} write_p95_us={d} write_max_us={d} commit_p95_us={d} commit_max_us={d} read_p95_us={d} read_max_us={d}",
        .{ kind, st.lockP95(), st.lock_max_us, st.writeP95(), st.write_max_us, st.commitP95(), st.commit_max_us, st.readP95(), st.read_max_us },
    );
}

/// The compositor half of a drag move (T2769): every pane of the active tab
/// that is in the window's composition tree, on show and staying on show, has
/// its visual written where the layout is about to put its window, and the
/// whole move goes up in one commit. False - nothing written - when there is
/// no tree, a glide owns the visuals, the move shows or hides a pane (a fold,
/// an unfold: the window pass carries those), or the serial A/B is on.
fn preplaceDragVisuals(self: *Window) bool {
    // A move that does not put the dragged gutter up as its own visual hands
    // it back to the desk (T4294), after the batch below has gone up.
    var gutter_up = false;
    defer if (!gutter_up) self.dropDragGutter();
    if (compDragSerial()) return false;
    if (self.stack_slide != null or self.hwnd == null or self.chrome_host == null) return false;
    if (self.tab_count == 0) return false;
    // Off the tree (the knob off) a move takes the old path with nothing
    // computed for it: no pane visual, no grid.
    var in_tree = false;
    var probe = self.tab_trees[self.active_tab].iterator();
    while (probe.next()) |entry| {
        const sf = entry.view.surface() orelse continue;
        if (sf.tree_visual != null) {
            in_tree = true;
            break;
        }
    }
    if (!in_tree) return false;
    var grid = self.stackGrid() orelse return false;
    defer grid.deinit();
    const tree = self.tab_trees[self.active_tab];
    // First look, write nothing: a move that changes which panes are on show
    // is the window pass's, whole.
    var any = false;
    var it = tree.iterator();
    while (it.next()) |entry| {
        const view = entry.view;
        if (pane_stash.isHidden(view)) continue;
        const h = view.hwnd() orelse continue;
        const shown = w32.GetWindowLongW(h, w32.GWL_STYLE) & w32.WS_VISIBLE_STYLE != 0;
        const p = grid.placement(pane_stack_grid.viewId(view)) orelse continue;
        if (p.is_tucked == shown) return false;
        if (!shown) continue;
        const sf = view.surface() orelse continue;
        if (sf.tree_visual == null) continue;
        if (sf.tree_glide_decl != null) return false;
        any = true;
    }
    if (!any) return false;
    const host = self.treeGlideBatch() orelse return false;
    // A divider drag hands its visuals to a composition thread (T2770); the
    // writes below and their commit hold its device lock.
    self.compDragThreadEnsure(host);
    const cdt = self.comp_drag_thread;
    const take = if (cdt) |t| !t.lockedByMe() else false;
    if (take) cdt.?.acquire();
    defer if (take) cdt.?.release();
    const gutter: ?pane_stack_grid.PxRect = if (cdt != null and self.dragging_split) blk: {
        const gi = gridDivider(&grid, self.drag_split_handle) orelse break :blk null;
        break :blk grid.dividerGutter(gi);
    } else null;
    const axis: comp_drag.Axis = if (self.drag_split_layout == .horizontal) .x else .y;
    var models: [CompDragThread.max_panes]CompDragThread.Pane = undefined;
    var nm: usize = 0;
    var viewer_pages: u32 = 0;
    var viewer_moving: u32 = 0;
    var viewer_held: u32 = 0;
    // A sidebar-edge drag's viewer pages, as preplaced here: their model is
    // measured below, from the two layouts (T4097).
    var sb_viewers: [CompDragThread.max_panes]SidebarViewer = undefined;
    var n_sb_viewers: usize = 0;
    defer {
        self.comp_drag_viewer_pages = @max(self.comp_drag_viewer_pages, viewer_pages);
        self.comp_drag_viewer_moving = @max(self.comp_drag_viewer_moving, viewer_moving);
        self.comp_drag_viewer_held = @max(self.comp_drag_viewer_held, viewer_held);
    }
    it = tree.iterator();
    while (it.next()) |entry| {
        const view = entry.view;
        if (pane_stash.isHidden(view)) continue;
        const h = view.hwnd() orelse continue;
        if (w32.GetWindowLongW(h, w32.GWL_STYLE) & w32.WS_VISIBLE_STYLE == 0) continue;
        // A composition-hosted viewer page (T4085) is preplaced and modelled
        // like a terminal pane, so the thread moves it with its neighbours
        // instead of leaving it to follow the window pass behind them.
        if (view.viewer()) |vp| {
            if (vp.comp_visual == null) continue;
            const p = grid.placement(pane_stack_grid.viewId(view)) orelse continue;
            const to = self.leafRect(view, winRect(p.rect));
            // T4330: the oracle scores the dragged gutter against this page's
            // edge it drives, at the gap this layout puts between them -
            // whichever pass, thread or paint then writes either one.
            if (gutter) |g| if (commit_coherence.enabled()) self.pairGutterOracle(vp, axis, p.rect, g, to);
            // T4332: a page whose edge the dragged gutter drives waits for the
            // window pass whenever the desk draws that gutter - which, with a
            // viewer on show, is always (`placeDragGutter`). The pass moves
            // the page, its riders, its header and the bar in one held commit
            // (T4300's `holdDividerFrame`); handed to the thread, the page and
            // its address bar ran a tick ahead of the bar on 116 of ~300
            // commits (T4330's oracle), the T4074 frame.
            if (self.dragging_split and !viewerDragAheadOn()) if (gutter) |g| {
                const e = gutterEdges(axis, p.rect, g);
                if (e.lo or e.hi) {
                    viewer_held += 1;
                    continue;
                }
            };
            // T4149: a step that moves the page's origin in leaves it to the
            // pass that moves its window and the divider bar - written ahead,
            // it led both by a frame (`comp_drag.viewerGoesAhead`). A
            // sidebar-edge drag keeps T4097's measured model.
            if (self.dragging_split and !viewerPreplaceOn()) {
                const cur = childClientRect(self.hwnd.?, h) orelse continue;
                // T4153: a still step does not hand a page whose origin the
                // drag moves to the thread, which would walk it in ahead.
                const origin_on_gutter = if (gutter) |g| gutterEdges(axis, p.rect, g).lo else false;
                if (!comp_drag.viewerGoesAhead(cur.left, cur.top, to.left, to.top, origin_on_gutter and !viewerStillAheadOn())) continue;
            }
            const cv = vp.preplaceCompAt(to) orelse continue;
            if (cdt != null and !self.dragging_split and n_sb_viewers < sb_viewers.len) {
                sb_viewers[n_sb_viewers] = .{ .id = pane_stack_grid.viewId(view), .cv = cv };
                n_sb_viewers += 1;
            }
            const g = gutter orelse continue;
            const e = gutterEdges(axis, p.rect, g);
            const model: comp_drag.PaneModel = .{
                .pose = cv.pose,
                .size = @floatFromInt(if (axis == .x) cv.w else cv.h),
                .lo_moves = e.lo,
                .hi_moves = e.hi,
            };
            // The page, then the band and the card mirror on its offset: one
            // model each, so all three land together on every tick.
            if (nm == models.len) continue;
            models[nm] = CompDragThread.pane(cv.page, cv.rounded, null, 0, 0, model);
            nm += 1;
            viewer_pages += 1;
            if (model.moves()) viewer_moving += 1;
            for (cv.riders) |rider| if (rider) |rv| {
                if (nm == models.len) break;
                models[nm] = CompDragThread.pane(rv, cv.rounded, null, 0, 0, model);
                nm += 1;
            };
            continue;
        }
        const sf = view.surface() orelse continue;
        if (sf.tree_visual == null) continue;
        const p = grid.placement(pane_stack_grid.viewId(view)) orelse continue;
        sf.preplaceTreeAt(self.leafRect(view, winRect(p.rect)));
        const g = gutter orelse continue;
        if (nm == models.len) continue;
        const cp = sf.compDragPane() orelse continue;
        const e = gutterEdges(axis, p.rect, g);
        models[nm] = CompDragThread.pane(cp.vis, cp.rounded, cp.shadow, cp.sdx, cp.sdy, .{
            .pose = cp.pose,
            .size = @floatFromInt(if (axis == .x) cp.w else cp.h),
            .lo_moves = e.lo,
            .hi_moves = e.hi,
        });
        nm += 1;
    }
    // The gutter between the panes goes up in the same commit, and rides the
    // thread with them (T4294).
    if (cdt != null and self.dragging_split and nm < models.len) if (gutter) |g| {
        if (self.placeDragGutter(host, g, axis)) |gp| {
            models[nm] = gp;
            nm += 1;
            gutter_up = true;
        }
    };
    host.flush() catch self.deskVisualFailed();
    // A sidebar-edge drag (T2815): every pane moves, each edge by its share
    // of the width the panel takes, measured from the layout itself.
    if (cdt) |t| if (!self.dragging_split) {
        if (self.sidebarDragModel(&grid, sb_viewers[0..n_sb_viewers], &models)) |pub_| {
            viewer_pages += pub_.viewer_pages;
            viewer_moving += pub_.viewer_moving;
            t.publish(pub_.p, models[0..pub_.n]);
        } else {
            // No linear model here (a fold or tuck a few px away): the thread
            // holds nothing, so it writes nothing until a move that has one.
            t.publish(.{ .axis = .x, .base = 0, .min = 0 }, models[0..0]);
        }
    };
    if (cdt) |t| if (gutter != null) if (self.hwnd) |hw| {
        var origin: w32.POINT = .{ .x = 0, .y = 0 };
        _ = w32.ClientToScreen(hw, &origin);
        const min = self.paneMinimum();
        const min_px: f32 = @floatCast(@as(f64, if (axis == .x) min.width else min.height) * self.scale);
        t.publish(.{
            .axis = axis,
            .base = self.drag_split_at + if (axis == .x) origin.x else origin.y,
            .min = min_px,
        }, models[0..nm]);
    };
    if (self.comp_drag_move_t0) |t0| {
        if (std.time.Instant.now()) |t1| self.comp_drag_stats.recordCommit(t1.since(t0) / std.time.ns_per_us) else |_| {}
        self.comp_drag_move_t0 = null;
    } else self.comp_drag_stats.recordCommit(0);
    return true;
}

/// Pair the dragged gutter `g` with viewer `vp`'s page for the
/// commit-coherence oracle (T4330), when the gutter drives one of the page's
/// edges: the near one (the page lies past the gutter) or the far one. The
/// gutter is the desk's paint - with a viewer on show it has no visual of its
/// own (`placeDragGutter`) - recorded at its leading edge, and the delta is
/// this layout's own gap from that edge to the page's, which every coherent
/// frame of the drag keeps.
fn pairGutterOracle(self: *Window, vp: *ViewerPane, axis: comp_drag.Axis, r: pane_stack_grid.PxRect, g: pane_stack_grid.PxRect, to: w32.RECT) void {
    _ = self;
    const page = vp.comp_visual orelse return;
    const e = gutterEdges(axis, r, g);
    if (!e.lo and !e.hi) return;
    const pose = vp.compPoseAt(to) orelse return;
    const gr = winRect(g);
    const g_at: f32 = @floatFromInt(if (axis == .x) gr.left else gr.top);
    const near = if (axis == .x) pose.x else pose.y;
    const far = near + if (axis == .x) pose.clip.right else pose.clip.bottom;
    const oaxis: commit_coherence.Axis = if (axis == .x) .x else .y;
    // The page past the gutter is scored on its near edge, the page before
    // it on its far one.
    if (e.lo) commit_coherence.pairEdge(@intFromPtr(page), commit_coherence.desk_gutter, oaxis, false, g_at - near);
    if (e.hi) commit_coherence.pairEdge(@intFromPtr(page), commit_coherence.desk_gutter, oaxis, true, g_at - far);
}

/// A desk paint drew the dragged gutter at client rect `gr` (T4330): stage
/// it for the commit-coherence oracle, which writes it when the desk upload
/// that carries this paint reaches it. Upload rects are the desk surface's
/// own pixels, so the reach test gets `gr` in those.
fn stageDeskGutterOracle(self: *Window, gr: w32.RECT) void {
    if (!commit_coherence.enabled()) return;
    const area = self.deskRect();
    commit_coherence.stageDesk(gr.left, gr.top, .{
        .left = gr.left - area.left,
        .top = gr.top - area.top,
        .right = gr.right - area.left,
        .bottom = gr.bottom - area.top,
    });
}

var divider_gutter_visual_state: ?bool = null;

/// T4294: a divider drag puts its gutter up as its own visual that the drag
/// thread moves with the panes. On by default since the 2026-12-18 night film
/// (bleed 34 -> 4, unlocated 11 -> 2 over three cells); `=0` opts out. Read once.
fn dividerGutterVisualOn() bool {
    if (divider_gutter_visual_state) |v| return v;
    const v = if (std.process.getEnvVarOwned(std.heap.page_allocator, "GHOZTTY_DIVIDER_GUTTER_VISUAL")) |s| blk: {
        defer std.heap.page_allocator.free(s);
        break :blk !chrome_comp.knobOff(s);
    } else |_| true;
    divider_gutter_visual_state = v;
    return v;
}

/// The dragged gutter `g` up as its own visual (T4294), drawn as the desk
/// draws it, in the batch `preplaceDragVisuals` commits with the pane visuals,
/// and its model for the drag thread: both edges ride the pointer, so the
/// thread slides it whole with the panes it divides. Null - and the desk
/// draws the gutter, as before - with the knob off, in the elevated style
/// (whose gap is the desk itself), with a viewer on show (a host window still
/// moves at the pass, T4300), or when the visual cannot go up.
///
/// Before this the panes rode the thread and the window pass's preplace
/// commit while the gutter's line and bar waited for the desk paint after the
/// layout pass: filmed 2026-12-11, two frames with the gutter blank between
/// panes already at their new place, and a frame with the old bar's fringe
/// showing through a grown pane's not-yet-presented strip.
fn placeDragGutter(self: *Window, host: *chrome_comp.Host, g: pane_stack_grid.PxRect, axis: comp_drag.Axis) ?CompDragThread.Pane {
    if (!dividerGutterVisualOn() or !host.gutterAvailable()) return null;
    if (self.paneStyle() != .flat or self.anyViewerShown()) return null;
    const r = winRect(g);
    const w = r.right - r.left;
    const h = r.bottom - r.top;
    if (w <= 0 or h <= 0) return null;
    const px = self.renderDragGutter(r) orelse return null;
    defer self.app.core_app.alloc.free(px);
    const vis = host.gutterUpload(px, r.left, r.top, w, h) catch return null;
    if (self.drag_gutter_handle == null) log.debug("divider gutter visual up at {d},{d} {d}x{d}", .{ r.left, r.top, w, h });
    self.drag_gutter_handle = self.drag_split_handle;
    return CompDragThread.pane(vis, null, null, 0, 0, .{
        .pose = .{
            .x = @floatFromInt(r.left),
            .y = @floatFromInt(r.top),
            .clip = .{ .right = @floatFromInt(w), .bottom = @floatFromInt(h) },
        },
        .size = @floatFromInt(if (axis == .x) w else h),
        .lo_moves = true,
        .hi_moves = true,
    });
}

/// Whether a viewer pane of the active tab is on show.
fn anyViewerShown(self: *Window) bool {
    if (self.tab_count == 0) return false;
    var it = self.tab_trees[self.active_tab].iterator();
    while (it.next()) |entry| {
        if (entry.view.viewer() == null) continue;
        const h = entry.view.hwnd() orelse continue;
        if (w32.IsWindowVisible(h) != 0) return true;
    }
    return false;
}

/// The gutter `r` (client px) as `paintDividers` draws it, into an opaque
/// buffer the caller frees (T4294). Null when it could not be drawn.
fn renderDragGutter(self: *Window, r: w32.RECT) ?[]u32 {
    const w: usize = @intCast(r.right - r.left);
    const h: usize = @intCast(r.bottom - r.top);
    const out = self.app.core_app.alloc.alloc(u32, w * h) catch return null;
    var ok = false;
    defer if (!ok) self.app.core_app.alloc.free(out);
    const dc = w32.CreateCompatibleDC(null) orelse return null;
    defer _ = w32.DeleteDC(dc);
    var bits: ?*anyopaque = null;
    const bmi = w32.BITMAPINFO{ .bmiHeader = .{
        .biWidth = @intCast(w),
        .biHeight = -@as(i32, @intCast(h)),
        .biPlanes = 1,
        .biBitCount = 32,
        .biCompression = w32.BI_RGB,
    } };
    const bmp = w32.CreateDIBSection(dc, &bmi, w32.DIB_RGB_COLORS, &bits, null, 0) orelse return null;
    defer _ = w32.DeleteObject(bmp);
    const src = @as([*]const u32, @ptrCast(@alignCast(bits orelse return null)))[0 .. w * h];
    const old = w32.SelectObject(dc, bmp);
    defer _ = w32.SelectObject(dc, old);
    _ = w32.SetViewportOrgEx(dc, -r.left, -r.top, null);
    // The desk's own record of what it painted is not this picture's.
    const gutters = self.painted_gutters;
    const gutters_len = self.painted_gutters_len;
    self.drag_gutter_rendering = true;
    self.paintDividers(dc);
    self.drag_gutter_rendering = false;
    self.painted_gutters = gutters;
    self.painted_gutters_len = gutters_len;
    _ = w32.GdiFlush();
    // GDI leaves the alpha byte zero; the picture is opaque.
    for (out, src) |*d, s| d.* = s | 0xFF00_0000;
    ok = true;
    return out;
}

/// Hand the dragged gutter back to the desk (T4294): the desk paints it with
/// its line again first, under the visual, and only then does the visual go,
/// so no frame shows the gutter plain. A no-op when none is up.
fn dropDragGutter(self: *Window) void {
    const handle = self.drag_gutter_handle orelse return;
    self.drag_gutter_handle = null;
    self.refreshDividerBand(handle);
    if (self.chrome_host) |*h| h.gutterHide();
    log.debug("divider gutter visual down", .{});
}

/// Which of a placement's edges sit on the dragged gutter `g`, along `axis`
/// (client px; the layout's rounding absorbed).
fn gutterEdges(axis: comp_drag.Axis, r: pane_stack_grid.PxRect, g: pane_stack_grid.PxRect) comp_drag.Edges {
    const tol: i32 = 2;
    return switch (axis) {
        .x => comp_drag.classify(r.left, r.right, g.left, g.right, r.top < g.bottom and r.bottom > g.top, tol),
        .y => comp_drag.classify(r.top, r.bottom, g.top, g.bottom, r.left < g.right and r.right > g.left, tol),
    };
}

const SidebarDragModel = struct {
    p: CompDragThread.Publish,
    n: usize,
    /// Composition-hosted viewer pages in the model, and how many of them
    /// have an edge that moves (T4097): the `drag thread viewers` line.
    viewer_pages: u32 = 0,
    viewer_moving: u32 = 0,
};

/// A viewer page a sidebar-edge drag move preplaced (T4097), by its grid id.
const SidebarViewer = struct { id: pane_stack_grid.Id, cv: ViewerPane.CompDragVisuals };

/// The composition thread's model of a sidebar-edge drag (T2815), after the
/// move's visuals are placed. Unlike a divider's, the drag moves every pane:
/// the grid's left edge goes with the pointer and the rest share the width it
/// takes or gives, by however the grid divides it. So the layout is asked
/// twice - here and with its left edge a few px on (`stackGridShifted`) - and
/// each pane edge's rate is what moved between the two. Null when there is
/// no live edge drag, or no linear model either way (a pane tucked, folded or
/// moved across the axis between the two): the thread then moves nothing.
/// A composition-hosted viewer page in `viewers` (T4097) is measured the same
/// way and goes in with the band and card mirror riding its offset, so the
/// page moves with the terminals instead of standing still through a stall.
fn sidebarDragModel(
    self: *Window,
    grid: *const pane_stack_grid.Grid,
    viewers: []const SidebarViewer,
    out: *[CompDragThread.max_panes]CompDragThread.Pane,
) ?SidebarDragModel {
    if (self.paneSidebarMode() != .expanded) return null;
    const sb = self.sidebar orelse return null;
    const base = sb.edgePointerX(self.pane_sidebar_width_dip) orelse return null;
    const tree = self.tab_trees[self.active_tab];
    // Narrowing the grid first; a pane at its minimum there, widening.
    const probes = [_]i32{ 8, -8 };
    probe: for (probes) |dx| {
        var shifted = self.stackGridShifted(dx) orelse continue;
        defer shifted.deinit();
        var n: usize = 0;
        var viewer_pages: u32 = 0;
        var viewer_moving: u32 = 0;
        var it = tree.iterator();
        while (it.next()) |entry| {
            const view = entry.view;
            if (pane_stash.isHidden(view)) continue;
            const sv: ?*const SidebarViewer = if (view.viewer() != null) found: {
                const vid = pane_stack_grid.viewId(view);
                for (viewers) |*v| if (v.id == vid) break :found v;
                continue;
            } else null;
            const sf = view.surface();
            if (sv == null) {
                const surf = sf orelse continue;
                if (surf.tree_visual == null) continue;
            }
            const h = view.hwnd() orelse continue;
            if (w32.GetWindowLongW(h, w32.GWL_STYLE) & w32.WS_VISIBLE_STYLE == 0) continue;
            const id = pane_stack_grid.viewId(view);
            const p = grid.placement(id) orelse continue;
            const q = shifted.placement(id) orelse continue :probe;
            if (p.is_tucked != q.is_tucked) continue :probe;
            if (p.rect.top != q.rect.top or p.rect.bottom != q.rect.bottom) continue :probe;
            const lo_k = comp_drag.coefficient(p.rect.left, q.rect.left, dx) orelse continue :probe;
            const hi_k = comp_drag.coefficient(p.rect.right, q.rect.right, dx) orelse continue :probe;
            if (n == out.len) continue;
            if (sv) |v| {
                // The page, then the band and the card mirror on its offset:
                // one model each, so all three land together on every tick.
                const model: comp_drag.PaneModel = .{
                    .pose = v.cv.pose,
                    .size = @floatFromInt(v.cv.w),
                    .lo_moves = lo_k != 0,
                    .hi_moves = hi_k != 0,
                    .lo_k = lo_k,
                    .hi_k = hi_k,
                };
                out[n] = CompDragThread.pane(v.cv.page, v.cv.rounded, null, 0, 0, model);
                n += 1;
                viewer_pages += 1;
                if (model.moves()) viewer_moving += 1;
                for (v.cv.riders) |rider| if (rider) |rv| {
                    if (n == out.len) break;
                    out[n] = CompDragThread.pane(rv, v.cv.rounded, null, 0, 0, model);
                    n += 1;
                };
                continue;
            }
            const cp = sf.?.compDragPane() orelse continue;
            out[n] = CompDragThread.pane(cp.vis, cp.rounded, cp.shadow, cp.sdx, cp.sdy, .{
                .pose = cp.pose,
                .size = @floatFromInt(cp.w),
                .lo_moves = lo_k != 0,
                .hi_moves = hi_k != 0,
                .lo_k = lo_k,
                .hi_k = hi_k,
            });
            n += 1;
        }
        const min = self.paneMinimum();
        const min_px: f32 = @floatCast(@as(f64, min.width) * self.scale);
        const s = self.scale;
        const w = self.pane_sidebar_width_dip;
        return .{ .n = n, .viewer_pages = viewer_pages, .viewer_moving = viewer_moving, .p = .{
            .axis = .x,
            .base = base,
            .min = min_px,
            // The panel's own width range: past it the edge stops, and under
            // the minimum the panel tucks into its rail - the window thread's.
            .bound = .{
                .lo = @min((pane_sidebar.min_width_dip - w) * s, 0),
                .hi = @max((pane_sidebar.max_width_dip - w) * s, 0),
            },
        } };
    }
    return null;
}

fn endDividerDrag(self: *Window) void {
    if (!self.dragging_split) return;
    self.dragging_split = false;
    // A glide that lands inside `stackDragEnded` leaves the cut to the end
    // of this function, after the composition thread has let go.
    self.divider_drag_ending = true;
    self.drag_node_len = 0;
    self.endRowDrag();
    self.stackDragEnded();
    // The composition thread lets go first: the last pass below must not be
    // overwritten by a tick behind it (T2770).
    self.compDragThreadStop();
    // A motion left to a glide that has now ended is laid out here (T2448),
    // and so is one the compositor coalescer left to its timer (T2769).
    if (self.drag_layout_pending and self.stack_slide_last == null) self.layoutSplitsLive();
    self.drag_layout_pending = false;
    // The held regions are cut here unless the glide is still settling, whose
    // landing cuts them instead (T2874).
    self.divider_drag_ending = false;
    if (self.stack_slide == null) self.releaseDragRegions();
    self.compDragEnd("divider");
    self.syncViewerDragFade();
    // Nothing left moving: the terminals take their size (T2459).
    self.syncDragHolds(false);
    self.reportDragCost("divider");
    // A glide still settling flushes the trace's ring when it ends.
    if (self.stack_slide == null) flushStackTrace();
    _ = w32.ReleaseCapture();
    // Re-derive hover from where the pointer actually ended up: the ratio is
    // clamped to [0.1, 0.9], so a drag pushed to the limit leaves the band
    // behind and it must go back to rest. No readable cursor (a background
    // desktop) reads as "not hovered", which is the safe answer.
    var pt: w32.POINT = undefined;
    var hover: ?SplitTree(PaneView).Node.Handle = null;
    if (w32.GetCursorPos_(&pt) != 0) {
        if (self.hwnd) |hwnd| {
            _ = w32.ScreenToClient(hwnd, &pt);
            if (self.hitTestDivider(pt.x, pt.y)) |hit| hover = hit.handle;
        }
    }
    const was = self.drag_split_handle;
    self.hover_split = hover;
    self.refreshDividerBand(was);
    self.refreshDividerBand(hover);
    // A gutter bar never stays lit after release (T2253): log what the drag
    // left lit, which is the oracle `split-divider.ps1` reads.
    log.debug("divider drag released hover={?d}", .{if (hover) |h| @as(?u16, @intFromEnum(h)) else null});
    if (hover == null) {
        if (w32.GetCursorPos_(&pt) != 0) if (self.hwnd) |hwnd| {
            _ = w32.ScreenToClient(hwnd, &pt);
            self.setGripHover(if (self.hitTestStackGrip(pt.x, pt.y)) |g| g.index else null);
        };
    } else self.setGripHover(null);
    // T110: persist the dragged split ratio. Armed at drag END (not on every
    // motion tick) so a drag is one debounced write, the same coalescing
    // `persistPlacement` does for window frames at WM_EXITSIZEMOVE.
    self.app.markLayoutDirty();
}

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
fn tabPlace(self: *Window, tab: usize, handle: SplitTree(PaneView).Node.Handle) SplitTree(PaneView).Node.Handle {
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
fn insertPaneAsSplit(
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
fn paneHasKeyboardFocus(pane: *PaneView) bool {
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
fn anyTerminalSurface(self: *Window) ?*Surface {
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
fn paneIsTerminal(pane: *PaneView) bool {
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
fn viewerSplitFallbackCwd(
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
fn paneCwd(source: *Surface, alloc: Allocator) ?[]const u8 {
    if (source.livePwd(alloc)) |live| return live;
    return source.core_surface.pwd(alloc) catch null;
}

/// Navigate to a tab by GotoTab target (previous, next, last, or index).
/// Whether this window is a single-window-mode workspace (T3182): it has
/// no tabs of its own - a new tab is a new workspace, and `goto_tab` walks
/// the workspaces.
pub fn isWorkspace(self: *const Window) bool {
    return self.app.workspaces.manages(@constCast(self));
}

/// The `new_tab` action, the strip's + and its menu (T3182, Mac `newTab`):
/// a tab of this window, or in single-window mode a new workspace, which a
/// manual open puts on show.
pub fn newTab(self: *Window) void {
    if (self.isWorkspace()) {
        log.info("new_tab opens a workspace", .{});
        return self.app.newWindowFrom(self);
    }
    _ = self.addTab() catch |err| {
        log.err("failed to create new tab: {}", .{err});
    };
}

/// The `goto_tab` action (T3182): this window's tabs, or in single-window
/// mode the workspaces in the all-windows list's order.
pub fn gotoTab(self: *Window, target: apprt.action.GotoTab) bool {
    if (self.isWorkspace()) return self.app.gotoWorkspaceTab(self, @intFromEnum(target));
    return self.selectTab(target);
}

pub fn selectTab(self: *Window, target: apprt.action.GotoTab) bool {
    if (self.tab_count <= 1) return false;
    const idx: usize = switch (target) {
        .previous => if (self.active_tab > 0) self.active_tab - 1 else self.tab_count - 1,
        .next => if (self.active_tab + 1 < self.tab_count) self.active_tab + 1 else 0,
        .last => self.tab_count - 1,
        _ => blk: {
            // GotoTab carries a c_int; clamp positive before casting so a
            // negative sentinel doesn't panic the @intCast. The configured
            // value is 1-indexed (goto_tab:1 = first tab) and out-of-range
            // selects the last tab, matching the Mac (TerminalController
            // onGotoTab) and GTK behavior.
            const raw = @intFromEnum(target);
            if (raw < 1) return false;
            const n: usize = @intCast(raw);
            break :blk @min(n - 1, self.tab_count - 1);
        },
    };
    self.selectTabIndex(idx);
    self.invalidateTabBar();
    return true;
}

/// Move the active tab by a relative offset, wrapping cyclically.
pub fn moveTab(self: *Window, amount: isize) void {
    if (self.tab_count <= 1) return;
    const n: isize = @intCast(self.active_tab);
    const count: isize = @intCast(self.tab_count);
    const new_index: usize = @intCast(@mod(n + amount, count));
    if (new_index == self.active_tab) return;

    // Swap all tab state between active_tab and new_index.
    std.mem.swap(SplitTree(PaneView), &self.tab_trees[self.active_tab], &self.tab_trees[new_index]);
    std.mem.swap(*PaneView, &self.tab_active_pane[self.active_tab], &self.tab_active_pane[new_index]);
    std.mem.swap(pane_id.Buf, &self.tab_uuid[self.active_tab], &self.tab_uuid[new_index]);
    std.mem.swap(u64, &self.tab_opened[self.active_tab], &self.tab_opened[new_index]);
    std.mem.swap([256]u16, &self.tab_titles[self.active_tab], &self.tab_titles[new_index]);
    std.mem.swap(u16, &self.tab_title_lens[self.active_tab], &self.tab_title_lens[new_index]);
    std.mem.swap(bool, &self.tab_title_pinned[self.active_tab], &self.tab_title_pinned[new_index]);
    std.mem.swap(tab_color.TabColor, &self.tab_colors[self.active_tab], &self.tab_colors[new_index]);
    // Hero state travels with the tab too (was missed when hero mode
    // landed — moveTabTo already handles it; this path didn't).
    std.mem.swap(bool, &self.tab_hero_active[self.active_tab], &self.tab_hero_active[new_index]);
    std.mem.swap(u16, &self.tab_hero_index[self.active_tab], &self.tab_hero_index[new_index]);
    std.mem.swap(f32, &self.tab_hero_ratio[self.active_tab], &self.tab_hero_ratio[new_index]);
    std.mem.swap(bool, &self.tab_hero_resized[self.active_tab], &self.tab_hero_resized[new_index]);
    std.mem.swap(?f32, &self.tab_hero_width[self.active_tab], &self.tab_hero_width[new_index]);
    std.mem.swap(i32, &self.tab_hero_scroll[self.active_tab], &self.tab_hero_scroll[new_index]);
    self.active_tab = new_index;
    self.invalidateTabBar();
}

/// Update the top-level window title to match the active tab's title.
/// The OS apps color scheme, as the core's `apprt.ColorScheme`.
pub fn systemColorScheme() apprt.ColorScheme {
    return if (systemUsesLightTheme()) .light else .dark;
}

/// Report the OS color scheme to every pane in this window (T26). Drives
/// OSC 10/11 light/dark queries and `light:`/`dark:` conditional config —
/// the terminal-side signal, distinct from the DWM chrome theme.
pub fn reportColorScheme(self: *Window) void {
    const scheme = systemColorScheme();
    for (0..self.tab_count) |i| {
        var it = self.tab_trees[i].iterator();
        while (it.next()) |entry| {
            // A viewer pane takes the same signal through its profile's
            // `PreferredColorScheme`, which is what the bundled viewer CSS and
            // the hljs themes key on (T90a design §14) — the viewer half of
            // the same OS report, not a second mechanism.
            if (entry.view.viewer()) |v| {
                v.setColorScheme(scheme == .dark);
                continue;
            }
            const surface = entry.view.surface() orelse continue;
            if (!surface.core_surface_ready) continue;
            surface.core_surface.colorSchemeCallback(scheme) catch |err| {
                log.warn("color scheme callback failed err={}", .{err});
            };
        }
    }
}

/// Forward a top-level-only message to every pane in every tab (T1579).
///
/// A terminal pane is a `WS_CHILD` and is never sent `WM_DPICHANGED` or the
/// `WM_SETTINGCHANGE` broadcast; before this it heard them only through its
/// search/palette popups, i.e. only while one was open. Hidden tabs included:
/// they are on the new monitor too, and nothing re-reads the scale when a tab
/// is shown. `dpi` is required for `.dpi_changed`. Returns how many panes
/// were owed something, for the debug oracle.
fn forwardToPanes(self: *Window, event: window_broadcast.Event, dpi: ?u32) usize {
    var reached: usize = 0;
    for (0..self.tab_count) |i| {
        var it = self.tab_trees[i].iterator();
        while (it.next()) |entry| {
            if (entry.view.viewer()) |v| {
                const action = window_broadcast.actionFor(event, .viewer);
                if (action.rescale) {
                    if (dpi) |d| v.setDpi(d);
                }
                if (action.recheck_hosting) v.recheckHosting();
                if (action.any()) reached += 1;
                continue;
            }
            const surface = entry.view.surface() orelse continue;
            const action = window_broadcast.actionFor(event, .terminal);
            if (action.rescale) surface.handleDpiChange(dpi);
            if (action.reread_scrollbar) surface.handleSettingsChange();
            if (action.any()) reached += 1;
        }
    }
    return reached;
}

/// Adopt a new DPI for the whole window (T1579): the chrome's scale and fonts,
/// every pane, and the size Windows suggests for the new monitor.
fn handleDpiChanged(self: *Window, hwnd: w32.HWND, dpi: u32, suggested: ?*const w32.RECT) void {
    self.scale = window_broadcast.scaleFromDpi(dpi);
    self.createTabFont();
    // Panes first, so the relayout the resize below causes sizes every grid
    // with the new font rather than the old one.
    const panes = self.forwardToPanes(.dpi_changed, dpi);
    // DISCRETE (T4392), as the tab switch is (T2738): a DPI flip happens once
    // and every pane's next frame is a cold one - a font rasterized at a new
    // scale, at a new size. One motion tick's budget ran out on it under box
    // load (25-29 ms spent of 16, 3 of 3 runs) and showed panes at the old
    // size. Covers the WM_SIZE the suggested rect raises as well as the
    // relayout below.
    const budget_was = self.frame_wait_budget_ms;
    self.frame_wait_budget_ms = drag_perf.discrete_wait_ms;
    defer self.frame_wait_budget_ms = budget_was;
    if (self.placing_exact_frame) {
        log.debug("window dpi changed during an exact placement; keeping the placed rect", .{});
    } else if (self.is_fullscreen) {
        // Full screen covers the monitor, not the size Windows suggests for
        // a framed window there (T2011).
        self.fitFullscreenToMonitor();
    } else if (suggested) |r| {
        _ = w32.SetWindowPos(
            hwnd,
            null,
            r.left,
            r.top,
            r.right - r.left,
            r.bottom - r.top,
            w32.SWP_NOZORDER | w32.SWP_NOACTIVATE,
        );
    }
    // Always relayout: the chrome's band height moved with the scale even when
    // the outer size did not, and an unchanged size raises no WM_SIZE.
    self.handleResize("dpi", false);
    self.invalidateChrome();
    // The oracle for dpi-change.ps1: a DPI change cannot be photographed on a
    // box whose monitors share a scale, so the window states what it adopted
    // and how many panes it told.
    log.debug("window dpi changed dpi={} panes={}", .{ dpi, panes });
}

/// Highest-priority activity state across every pane in every tab
/// (needs_input > busy > idle).
pub fn activityAggregate(self: *Window) terminal.osc.Command.ActivityState {
    var aggregate: terminal.osc.Command.ActivityState = .idle;
    for (0..self.tab_count) |i| {
        var it = self.tab_trees[i].iterator();
        while (it.next()) |entry| {
            const surface = entry.view.surface() orelse continue;
            switch (surface.activity_state) {
                .needs_input => return .needs_input,
                .busy => aggregate = .busy,
                .idle => {},
            }
        }
    }
    return aggregate;
}

/// The bell glyph tab `i`'s title leads with, or nothing (T1890). Keyed on the
/// tab's focused pane, the one whose title the tab shows - Mac reads the bell
/// of the surface it takes the title from.
fn tabBellPrefix(self: *const Window, i: usize) []const u16 {
    const surface = self.tab_active_pane[i].surface() orelse return &.{};
    return bell_math.titlePrefix(self.app.config.@"bell-features".title, surface.bell);
}

/// A pane's bell mark moved (T1890): the sidebar dot, the pane's frame (T1919),
/// and - when that pane is the one a tab is titled after - the window title
/// and its tab's label.
pub fn onPaneBellChanged(self: *Window) void {
    self.updateWindowTitle(); // also re-syncs the sidebar
    self.updateBellBorders();
    if (self.tab_count > 0) log.info("bell title prefix={} tab={d}", .{
        self.tabBellPrefix(self.active_tab).len > 0,
        self.active_tab,
    });
    self.invalidateTabBar();
}

/// Feed the window's activity aggregate to the attention rule (T2907) and
/// flash the taskbar button when it says so - the Windows translation of Mac's
/// `requestUserAttention(.informationalRequest)` Dock bounce, with the same
/// flash the bell's `attention` feature uses. Logs every move into or out of
/// `needs_input` (a repeat set logs nothing), which is the oracle for
/// set-state-attention.ps1.
///
/// A parked workspace (T3186) moves its tracker exactly the same - its state
/// never pauses - and asks on the shared window on show (`attentionHwnd`):
/// on Mac its `window` is nil, so never key, so a parked workspace that starts
/// waiting on a question always requests attention for the app's one window.
fn noteActivityAggregate(
    self: *Window,
    aggregate: terminal.osc.Command.ActivityState,
) void {
    const needs_input = aggregate == .needs_input;
    if (needs_input == self.activity_attention.needs_input) return;
    const target = self.attentionHwnd();
    const active = if (target) |h| w32.windowIsActive(h) else false;
    const flash = self.activity_attention.observe(needs_input, active) and target != null;
    if (flash) {
        var fwi: w32.FLASHWINFO = .{
            .cbSize = @sizeOf(w32.FLASHWINFO),
            .hwnd = target.?,
            .dwFlags = w32.FLASHW_ALL | w32.FLASHW_TIMERNOFG,
            .uCount = 2,
            .dwTimeout = 0,
        };
        _ = w32.FlashWindowEx(&fwi);
    }
    log.info("activity attention needs_input={} active={} flash={} parked={} target={d}", .{
        needs_input, active, flash, self.hwnd == null, if (target) |h| @intFromPtr(h) else 0,
    });
}

/// The top-level an attention request from this window flashes (T3186): its
/// own, or - a parked workspace has none - the shared window, which belongs
/// to the workspace on show. Null when nothing has a window yet.
pub fn attentionHwnd(self: *Window) ?w32.HWND {
    if (self.hwnd) |h| return h;
    const target = self.app.workspaces.attentionTarget(self) orelse return null;
    return target.hwnd;
}

pub fn updateWindowTitle(self: *Window) void {
    // Activity first, window or not: a parked workspace has no title to set,
    // but its state never pauses (T3186) - it can still ask for attention,
    // and the shared window reports the most urgent of every workspace.
    const aggregate = self.activityAggregate();
    self.noteActivityAggregate(aggregate);
    if (self.app.workspaces.manages(self)) self.app.refreshWindowActivity();

    const hwnd = self.hwnd orelse return;
    // An activity change lands here from both the OSC and the CLI paths; the
    // sidebar shows it per pane (T1828). Coalesced (T1935): this runs on every
    // title change, and a spinner title changes ten times a second.
    defer self.scheduleSidebarSync();

    var buf: [title_buf_len]u16 = undefined;
    const title = self.composeTitle(&buf, aggregate) orelse return;

    // Nobody can see this window: hold the title (T2912, Mac 68a8344f0). It
    // lands when the window shows, or `held_title.interval_ms` after the
    // first hold, so the taskbar and screen readers are never far behind.
    // `+list` reads the held title at once (`currentTitle`).
    switch (held_title.decide(self.titleHidden(hwnd), self.title_landed)) {
        .hold => {
            if (self.title_hold.hold(title)) self.armHeldTitleTimer(hwnd);
            return;
        },
        .apply => {},
    }
    // Seen: whatever was held is replaced by this title, and an owed strip
    // repaint is paid now.
    const owed = self.title_hold.take();
    if (owed.disarm) _ = w32.KillTimer(hwnd, HELD_TITLE_TIMER_ID);
    if (owed.tab_bar) self.invalidateTabBar();
    self.setWindowTextNow(hwnd, title);
}

const title_buf_len = 288;

/// The title this window shows, composed from its own state: the bell glyph,
/// the pin or the active tab's title, the activity suffix, the debug mark.
/// Null when there is nothing to show (no pin and no tabs). Needs no HWND, so
/// a parked workspace (T3185) has a title to report while it has no window.
fn composeTitle(
    self: *Window,
    buf: *[title_buf_len]u16,
    aggregate: terminal.osc.Command.ActivityState,
) ?[:0]const u16 {
    // A rung pane's bell glyph leads the title (`bell-features = title`,
    // T1890) - over a pinned title too, as Mac's computeTitle does.
    var len: usize = 0;
    if (self.tab_count > 0) {
        const prefix = self.tabBellPrefix(self.active_tab);
        @memcpy(buf[0..prefix.len], prefix);
        len = prefix.len;
    }

    // Base title: the override if set, else the active tab's title.
    if (self.title_override) |override| {
        len += std.unicode.utf8ToUtf16Le(buf[len..][0..256], override) catch 0;
    } else {
        if (self.tab_count == 0) return null;
        const n = self.tab_title_lens[self.active_tab];
        @memcpy(buf[len..][0..n], self.tab_titles[self.active_tab][0..n]);
        len += n;
    }

    // Activity suffix (`+set-state` / OSC 7777), matching the Mac's
    // " (busy)" / " (question)" title decoration. The title shows the state's
    // HUMAN name (`displayLabel`), never its machine token — `needs_input`
    // reads " (question)" here while the CLI flag, the OSC payload and the
    // accessibility attribute keep saying `needs_input` (T465).
    const suffix: ?[]const u16 = switch (aggregate) {
        .idle => null,
        inline else => |state| comptime std.unicode.utf8ToUtf16LeStringLiteral(
            " (" ++ state.displayLabel() ++ ")",
        ),
    };
    if (suffix) |s| {
        @memcpy(buf[len..][0..s.len], s);
        len += s.len;
    }

    // Debug builds mark themselves in the title (and thus the taskbar) so
    // a dev instance is never mistaken for the installed release. The other
    // half of that marking is the tinted chrome band (T43, `chromePalette`);
    // this one reaches the taskbar and Alt-Tab, where no pixel of ours does.
    if (comptime debug_build) {
        const dbg = std.unicode.utf8ToUtf16LeStringLiteral(" [DEBUG]");
        @memcpy(buf[len..][0..dbg.len], dbg);
        len += dbg.len;
    }

    buf[len] = 0;
    return buf[0..len :0];
}

/// Set the window text and dirty what is painted from it.
fn setWindowTextNow(self: *Window, hwnd: w32.HWND, text: [:0]const u16) void {
    _ = w32.SetWindowTextW(hwnd, text.ptr);
    self.title_landed = true;

    // T265: merged, a PINNED title is painted in the row's drag band by
    // `paintTabBar`, from this window text — so any change to it (the pin
    // itself, an activity suffix) has to dirty the strip's half of the band.
    // Unpinned nothing is painted there, and the transitions are
    // `setTitleOverride`'s to invalidate.
    if (self.mergedChrome() and self.title_override != null) self.invalidateTabBar();
}

/// Nobody can see this window's caption or tab strip: the visibility poll
/// says it is covered, cloaked or the session is locked (`occluded`), or it is
/// minimized - which WM_SIZE knows before the next poll does.
fn titleHidden(self: *const Window, hwnd: w32.HWND) bool {
    return self.occluded or w32.IsIconic(hwnd) != 0;
}

fn armHeldTitleTimer(self: *Window, hwnd: w32.HWND) void {
    if (w32.SetTimer(hwnd, HELD_TITLE_TIMER_ID, held_title.interval_ms, null) == 0) {
        // No timer: never leave a title stranded - land it now.
        self.landHeldTitle();
        return;
    }
    log.debug("title held: window hidden", .{});
}

/// Land a title (and tab-strip repaint) held while the window was hidden:
/// on reveal, on restore from minimized, and when the interval runs out.
pub fn landHeldTitle(self: *Window) void {
    const hwnd = self.hwnd orelse return;
    const owed = self.title_hold.take();
    if (owed.disarm) _ = w32.KillTimer(hwnd, HELD_TITLE_TIMER_ID);
    if (owed.title) |t| self.setWindowTextNow(hwnd, t);
    if (owed.tab_bar) self.invalidateTabBar();
    if (owed.title != null or owed.tab_bar) log.debug("title landed title={} tab_bar={}", .{ owed.title != null, owed.tab_bar });
}

/// The window's title as of now, a held one included (T2912): what `+list`
/// and copy-title report, so a reader that bypasses the screen is never
/// behind. Returns a slice of `out` or of the held buffer.
///
/// A parked workspace (T3185, Mac 9b05b54a4) has no window text to read, so
/// its title is composed from its own state - the one it shows when it next
/// comes on show - rather than reported empty.
pub fn currentTitle(self: *Window, out: []u16) []const u16 {
    const hwnd = self.hwnd orelse {
        var buf: [title_buf_len]u16 = undefined;
        const t = self.composeTitle(&buf, self.activityAggregate()) orelse return out[0..0];
        const n = @min(t.len, out.len);
        @memcpy(out[0..n], t[0..n]);
        return out[0..n];
    };
    const n = w32.GetWindowTextW(hwnd, out.ptr, @intCast(out.len));
    const held = self.title_hold.current(out[0..@intCast(@max(n, 0))]);
    return held[0..@min(held.len, out.len)];
}

/// Set (or clear, with null) the window title pin. Owned copy; wins over
/// tab/pane titles until cleared, like the Mac windowTitleOverride. An
/// empty title clears too (T92) — "pin empty" is never meaningful.
/// A script's pin (`+rename`, `+new-window --title`); see `setTitleOverrideBy`.
pub fn setTitleOverride(self: *Window, title: ?[]const u8) void {
    self.setTitleOverrideBy(title, .script);
}

/// Set (or clear) the pin as `setter` - the user's outranks a script's
/// `+rename` until cleared (T2404, `window_title_owner`).
pub fn setTitleOverrideBy(self: *Window, title: ?[]const u8, setter: window_title_owner.Setter) void {
    const alloc = self.app.core_app.alloc;
    const copy: ?[:0]u8 = if (title) |t|
        (if (t.len == 0) null else alloc.dupeZ(u8, t) catch return)
    else
        null;
    if (self.title_override) |old| alloc.free(old);
    self.title_override = copy;
    self.title_set_by_user = window_title_owner.byUserAfterSet(title, setter);
    self.updateWindowTitle();
    // T265: the pin appearing or clearing changes what the band shows — the
    // standalone caption's title text, or the merged row's drag-band title.
    // `updateWindowTitle` only dirties the band WHILE pinned, so the clear
    // transition (painted title → bare band) is erased here. The whole band:
    // merged, the painted title lives in the STRIP's half, which
    // `invalidateCaption` no longer reaches (T3143).
    self.invalidateChrome();
    self.app.markLayoutDirty(); // T89f: window title pin changed → re-persist
    // T3352: a relay window keeps its pin across a relaunch too (Mac
    // `updateWindowTitleOverride`); the local layout above skips it.
    if (self.relay_manifest_id) |*id|
        self.app.relay_manifest.setTitle(id, self.title_override, self.title_set_by_user);
    // The pin is the window's name on every all-windows list (T1829).
    self.syncPaneSidebar();
}

/// Called when a pane's title changes. Updates the stored tab title
/// and refreshes the window title bar / tab bar if needed. T92: a
/// user-pinned tab title ignores pane-driven updates, and only the
/// tab's focused pane drives the tab title (Mac parity — background
/// panes keep their own pane title without relabeling the tab).
///
/// Takes the LEAF, not a Surface: a viewer names itself too (T383), and it was
/// the `*Surface` in this signature that made "pane" and "terminal" the same
/// word here — the exact thing `PaneView` exists to separate.
pub fn onPaneTitleChanged(self: *Window, pane: *PaneView, title: [:0]const u8) void {
    // Every pane's title is on the sidebar, not only the focused one's (T1828).
    // Coalesced (T1935): a spinner title changes ten times a second.
    self.scheduleSidebarSync();
    const tab_idx = self.findTabIndex(pane) orelse return;
    // And on its header (T4275), on the same coalesced beat.
    if (tab_idx == self.active_tab) self.notePaneHeaderStale(pane);
    // A tucked pane's strip carries its name (T2109). Only a hidden pane of
    // the tab on show can have one, so a spinner in a pane on show costs
    // nothing here - and a hidden one costs its strip alone (T2988).
    if (tab_idx == self.active_tab) if (pane.hwnd()) |h| if (w32.IsWindowVisible(h) == 0)
        self.invalidateTuckedStripName(pane);
    if (self.tab_title_pinned[tab_idx]) return;
    if (self.tab_active_pane[tab_idx] != pane) return;
    var wbuf: [256]u16 = undefined;
    const wlen = std.unicode.utf8ToUtf16Le(&wbuf, title) catch 0;
    const len: u16 = @intCast(@min(wlen, 255));
    // The caption and the tab label already say this: re-setting the caption
    // is a frame repaint for nothing (T2428), the same guard refreshTabTitle
    // has.
    if (len == self.tab_title_lens[tab_idx] and
        std.mem.eql(u16, self.tab_titles[tab_idx][0..len], wbuf[0..len]))
        return;
    @memcpy(self.tab_titles[tab_idx][0..len], wbuf[0..len]);
    self.tab_title_lens[tab_idx] = len;
    if (tab_idx == self.active_tab) self.updateWindowTitle();
    self.invalidateTabLabel();
}

/// Re-derive a tab's title from its focused pane (no-op while the tab
/// title is user-pinned). Called when the focused pane within a tab
/// changes so the tab label / titlebar follow the active pane (T92).
pub fn refreshTabTitle(self: *Window, tab_idx: usize) void {
    if (tab_idx >= self.tab_count) return;
    if (self.tab_title_pinned[tab_idx]) return;
    const title = self.tab_active_pane[tab_idx].title() orelse return;
    var wbuf: [256]u16 = undefined;
    const wlen = std.unicode.utf8ToUtf16Le(&wbuf, title) catch 0;
    const len: u16 = @intCast(@min(wlen, 255));
    if (len == self.tab_title_lens[tab_idx] and
        std.mem.eql(u16, self.tab_titles[tab_idx][0..len], wbuf[0..len]))
        return;
    @memcpy(self.tab_titles[tab_idx][0..len], wbuf[0..len]);
    self.tab_title_lens[tab_idx] = len;
    if (tab_idx == self.active_tab) self.updateWindowTitle();
    self.invalidateTabLabel();
}

/// A tab's label text changed. The text (`tab_titles`) is already current
/// for `+list`; the strip's repaint waits while nobody can see the window
/// (T2912) and is paid when the held title lands.
fn invalidateTabLabel(self: *Window) void {
    if (self.hwnd) |wh| if (self.title_landed and self.titleHidden(wh)) {
        if (self.title_hold.oweTabBar()) self.armHeldTitleTimer(wh);
        return;
    };
    self.invalidateTabBar();
}

/// Set (or clear, with null) the user's pinned tab title ("Change Tab
/// Title…" prompt / inline tab rename, T92). While pinned, pane-driven
/// title updates leave the tab title alone; clearing re-derives it from
/// the tab's focused pane.
pub fn setTabTitlePin(self: *Window, tab_idx: usize, title: ?[]const u8) void {
    if (tab_idx >= self.tab_count) return;
    if (title) |t| {
        var wbuf: [256]u16 = undefined;
        const wlen = std.unicode.utf8ToUtf16Le(&wbuf, t) catch 0;
        const len: u16 = @intCast(@min(wlen, 255));
        @memcpy(self.tab_titles[tab_idx][0..len], wbuf[0..len]);
        self.tab_title_lens[tab_idx] = len;
        self.tab_title_pinned[tab_idx] = true;
    } else {
        self.tab_title_pinned[tab_idx] = false;
        self.refreshTabTitle(tab_idx);
    }
    if (tab_idx == self.active_tab) self.updateWindowTitle();
    // T249: an explicit rename is a structural act, not title churn — the user
    // is changing what the tab IS and is looking straight at it, so the width
    // follows immediately in BOTH directions. The grow-only ratchet exists for
    // the string a shell rewrites behind your back, not for one you typed.
    self.tab_sticky_key = null;
    self.invalidateTabBar();
    self.app.markLayoutDirty(); // T89f: tab title pin changed → re-persist
    self.syncPaneSidebar(); // a tab's name on the all-windows lists (T1829)
}

/// Update tab bar visibility based on config and tab count.
/// Inputs to the tab-strip visibility decision, split out so the rule can be
/// tested without a live window (T1524 added a third input to it and there
/// was nowhere to assert the combination).
pub const TabBarInputs = struct {
    show_config: @import("../../config.zig").Config.WindowShowTabBar,
    tab_count: usize,
    /// Whether the window draws its own caption, which is where the menu
    /// button lives when the strip is gone.
    custom_caption: bool,
    is_quick_terminal: bool = false,
    rearrange_mode: bool = false,
    /// A single-window-mode workspace (T3182): it has no tabs to show.
    workspace: bool = false,
};

/// Whether the tab strip should be showing, given everything that has a say.
pub fn tabBarShouldShow(in: TabBarInputs) bool {
    if (in.is_quick_terminal) return false;
    // A workspace has one tab, always (Mac: no native tabs in single mode,
    // `tabbingMode = .disallowed`), and its rearrange drop targets are the
    // sidebar's - except where the strip is the only menu host (no caption).
    if (in.workspace) return !in.custom_caption;
    return switch (in.show_config) {
        .always => true,
        // `auto` means "show the strip when it has something to show", which
        // is tabs — a strip at one tab spends 40 DIP (2-3 terminal rows, of
        // every window, forever) displaying a choice that does not exist.
        // Mac has never shown one, so this is parity.
        //
        // The catch, and why this was `=> true` between T190 and T234: on
        // Windows there is no system menu bar, so the strip was ALSO the
        // app's only menu host, and a menu you can reach only by opening a
        // second tab is the "there's no way to get to the menu" report that
        // put the "≡" there in the first place. T234 moved that duty to the
        // caption's "…", so the strip is free to go — but ONLY on a window
        // that draws its own caption. A `window-decoration = none` window has
        // no caption to host the button, so there the strip stays and keeps
        // being the menu host.
        //
        // (The quick terminal returned above, and `never` remains the opt-out
        // — F10 / a lone Alt / the command palette still reach the menu.)
        .auto => in.tab_count > 1 or !in.custom_caption,
        .never => false,
    } or
        // Rearrange mode overrides every one of the above, `never` included
        // (T1524): the strip is where you drop a pane to move it to another
        // tab, so a hidden strip is a missing drop target rather than a
        // tidier window. It goes back to whatever the config asked for the
        // moment the mode is switched off.
        in.rearrange_mode;
}

pub fn updateTabBarVisibility(self: *Window) void {
    const should_show = tabBarShouldShow(.{
        .show_config = self.app.config.@"window-show-tab-bar",
        .tab_count = self.tab_count,
        .custom_caption = self.customCaption(),
        .is_quick_terminal = self.is_quick_terminal,
        .rearrange_mode = self.rearrange_mode,
        .workspace = self.isWorkspace(),
    });
    if (should_show != self.tab_bar_visible) {
        self.tab_bar_visible = should_show;
        self.handleResize("tabbar", false);
    }
}

/// The spans `invalidateTabBar` / `invalidateCaption` dirty (T3143): merged,
/// each stops at the seam so neither reaches the other band's painter.
fn chromeDirtySpans(self: *const Window) caption_layout.DirtySpans {
    const merged = self.mergedChrome();
    const band_left: ?i32 = if (merged) (if (self.captionLayout()) |l| l.band_left else null) else null;
    return caption_layout.dirtySpans(merged, band_left);
}

/// Invalidate the tab bar region so it gets repainted. Merged, only the
/// strip's half of the row (T3143): the caption's half is not this painter's.
pub fn invalidateTabBar(self: *Window) void {
    const hwnd = self.hwnd orelse return;
    var rect = w32.RECT{
        .left = 0,
        .top = self.tabBarTop(),
        .right = self.chromeDirtySpans().strip_right,
        .bottom = self.tabBarTop() + self.tabBarHeight(),
    };
    _ = w32.InvalidateRect(hwnd, &rect, 0);
    // Counted only when there is a strip to repaint (T1591; read by
    // `onConfigChange`'s debug line).
    if (rect.bottom > rect.top) self.tab_bar_invalidations +%= 1;
}

/// Invalidate the caption band so it gets repainted (T254).
///
/// `InvalidateRect`, never a `GetDC` paint: a GetDC paint does not mark the
/// region dirty, so nothing will ever reproduce it — the pixels stand until the
/// first `WM_PAINT` that covers the caption band and are then replaced by
/// whatever `paintCaption` derives from state. A caption whose CONTENT changed
/// therefore has to ask for a repaint; `GetDC` is only for a region nothing
/// will invalidate (T252, which re-measured T233's claim that such pixels are
/// invisible to `PrintWindow` — they are not; see `refreshDividerBand`).
///
/// Merged, only `[band_left, row end)` (T3143) - what `paintCaption` blits -
/// so a caption-button hover no longer re-lays out the tab run. Anything that
/// changes the strip's half too (the pinned title, a resize moving the seam)
/// uses `invalidateChrome`.
pub fn invalidateCaption(self: *Window) void {
    const hwnd = self.hwnd orelse return;
    const h = self.captionHeight();
    if (h <= 0) return;
    var rect = w32.RECT{ .left = self.chromeDirtySpans().caption_left, .top = 0, .right = caption_layout.row_end, .bottom = h };
    _ = w32.InvalidateRect(hwnd, &rect, 0);
}

/// `WM_NCCALCSIZE`: hand the caption band and the top border to the client
/// area, keeping the left/right/bottom sizing borders (T254).
///
/// Returns null when the OS should keep doing its own thing.
fn handleNcCalcSize(self: *Window, wparam: usize, lparam: isize) ?isize {
    if (wparam == 0) return null;
    if (!self.customCaption()) return null;
    const hwnd = self.hwnd orelse return null;
    const params: *w32.NCCALCSIZE_PARAMS = @ptrFromInt(@as(usize, @bitCast(lparam)));

    // Let DefWindowProc compute the standard frame first, then take the top
    // back. Doing the arithmetic ourselves would mean re-deriving the border
    // widths for every DPI and every Windows build; this way only the one
    // edge we actually want differs from stock.
    const original_top = params.rgrc[0].top;
    _ = w32.DefWindowProcW(hwnd, w32.WM_NCCALCSIZE, wparam, lparam);
    params.rgrc[0].top = original_top;

    // Maximized, a window's frame deliberately hangs off every edge of the
    // monitor so the borders are not visible. Reclaiming the top unmodified
    // would put the caption — and its close button — under the screen edge,
    // which is the classic custom-titlebar bug: the window looks fine and the
    // top row of controls is simply unreachable.
    if (w32.IsZoomed(hwnd) != 0) params.rgrc[0].top += self.sysFrameY();

    return 0;
}

/// `WM_NCHITTEST` for the caption band. Null = not ours, let the caller fall
/// through to `DefWindowProc` (which still owns the side and bottom borders).
fn handleCaptionHitTest(self: *Window, lparam: isize) ?isize {
    const hwnd = self.hwnd orelse return null;
    const l = self.captionLayout() orelse return null;
    const m = self.captionMetrics();

    var pt: w32.POINT = .{
        .x = @as(i16, @truncate(lparam & 0xFFFF)),
        .y = @as(i16, @truncate((lparam >> 16) & 0xFFFF)),
    };
    if (w32.ScreenToClient(hwnd, &pt) == 0) return null;

    return switch (caption_layout.ncHitTestBeside(
        m,
        l,
        pt.x,
        pt.y,
        self.sysFrameY(),
        w32.IsZoomed(hwnd) != 0,
        // Beside the pane sidebar (T1900) the strip starts at its edge, and
        // the band left of it is caption the sidebar only draws on.
        if (self.mergedChrome()) self.tabBarLeft() else 0,
        // The strip's own controls in the merged band, from the rect the
        // strip PUBLISHED at its last paint — the same rect
        // `handleTabBarClick` reads. Deriving a second copy here is how what
        // you see and what you can click drift apart; and before the first
        // paint it is 0, which means "the caption owns the whole band", the
        // safe answer.
        if (self.mergedChrome()) self.stripButtonsRight() else 0,
    )) {
        .client => null,
        .top => w32.HTTOP,
        .top_left => w32.HTTOPLEFT,
        .top_right => w32.HTTOPRIGHT,
        .caption => w32.HTCAPTION,
        // HTSYSMENU is Windows' own code for "the control that opens this
        // window's menu" — normally the icon at the top LEFT. Reusing it
        // rather than inventing a private code is what makes the button
        // announce itself correctly to assistive tech and take the same
        // non-client mouse path as its three neighbours. Its one piece of
        // DefWindowProc baggage (double-click closes the window) is swallowed
        // at the `WM_NCLBUTTONDBLCLK` site.
        .overflow => w32.HTSYSMENU,
        .minimize => w32.HTMINBUTTON,
        // HTMAXBUTTON is not decoration: the Snap Layouts flyout is triggered
        // by the OS watching for this hit-test code. Return anything else and
        // the flyout silently stops existing.
        .maximize => w32.HTMAXBUTTON,
        .close => w32.HTCLOSE,
        // The connection pill (T367) is the app's own control with no system
        // counterpart to borrow, so it takes `HTOBJECT` — the code Windows
        // reserves for exactly that, "an object in the non-client area", and
        // the one code `DefWindowProc` attaches no behavior of its own to. It
        // is only ever returned while the pill is a BUTTON: `caption_layout`
        // gives a quiet pill no hit box, so a quiet one never reaches here and
        // stays draggable titlebar.
        .pill => w32.HTOBJECT,
    };
}

/// Which caption button a non-client mouse message is over, from the hit-test
/// code Windows already computed for us in `wparam`.
fn captionButtonFor(code: usize) ?caption_layout.Button {
    return switch (@as(isize, @bitCast(code))) {
        w32.HTOBJECT => .pill,
        w32.HTSYSMENU => .overflow,
        w32.HTMINBUTTON => .minimize,
        w32.HTMAXBUTTON => .maximize,
        w32.HTCLOSE => .close,
        else => null,
    };
}

/// `WM_NCMOUSEMOVE`: hover feedback for the caption buttons.
fn handleNcMouseMove(self: *Window, wparam: usize) void {
    const hwnd = self.hwnd orelse return;
    if (!self.customCaption()) return;

    // TME_NONCLIENT, not the strip's plain TME_LEAVE. The band's PIXELS are
    // client, but its mouse messages are non-client (that is what returning
    // HTCAPTION & co. from the hit test does), so a plain TME_LEAVE never
    // fires and the last hovered button stays lit forever.
    if (!self.tracking_nc_mouse) {
        var tme = w32.TRACKMOUSEEVENT{
            .cbSize = @sizeOf(w32.TRACKMOUSEEVENT),
            .dwFlags = w32.TME_LEAVE | w32.TME_NONCLIENT,
            .hwndTrack = hwnd,
            .dwHoverTime = 0,
        };
        _ = w32.TrackMouseEvent(&tme);
        self.tracking_nc_mouse = true;
    }

    const hovered = captionButtonFor(wparam);
    if (hovered == self.caption_hover) return;
    self.caption_hover = hovered;
    // Under the hover hold (below) no tooltip is armed: the held hover lives
    // on a ghost on the input desktop, and a tip is a window of its own that
    // would pop up over whatever the person at the desk is doing.
    if (!holdCaptionHover()) {
        self.pillTipOnHoverChange(hovered);
        self.buttonTipOnHoverChange(hovered);
    }
    self.invalidateCaption();
}

/// `GHOZTTY_COMP_CHROME_HOLD_HOVER` (T2547, debug builds only): the caption
/// hover survives `WM_NCMOUSELEAVE`. `TrackMouseEvent` watches the REAL cursor,
/// so a posted `WM_NCMOUSEMOVE` on a window the pointer is not over is undone
/// within a frame and the hovered band is never painted (the T209 lesson).
/// scripts\comp-desk-onscreen.ps1 holds it so the hovered band can be filmed
/// through the compositor and scored against GDI's.
fn holdCaptionHover() bool {
    return chrome_comp.debugKnob("GHOZTTY_COMP_CHROME_HOLD_HOVER");
}

/// `WM_NCMOUSELEAVE`: the pointer left the non-client area entirely.
///
/// Clears the HOVER only. `caption_pressed` deliberately survives, for the
/// same reason a native button's does: press-and-drag-off then back on is one
/// click, not a cancelled one, and the release is where the decision is made
/// (`handleNcLButtonUp` fires only when the codes match). Clearing it here
/// also made the buttons unclickable outright whenever the real pointer was
/// not sitting on the window — `TrackMouseEvent` watches the REAL cursor, so
/// on a background test desktop the leave lands within one frame of the arm,
/// between the press and the release (T233's lesson, in a new place).
fn handleNcMouseLeave(self: *Window) void {
    self.tracking_nc_mouse = false;
    self.tipHideFor(.pill);
    self.tipHideFor(.button);
    if (self.caption_hover == null) return;
    if (holdCaptionHover()) return;
    self.caption_hover = null;
    self.invalidateCaption();
}

/// A left-button release anywhere in the CLIENT area ends a caption press
/// that never came back to the caption. Without this the press would latch
/// until the next caption click, and that click would fire the LATCHED
/// button rather than the one under the pointer.
fn clearCaptionPress(self: *Window) void {
    if (self.caption_pressed == null) return;
    self.caption_pressed = null;
    self.invalidateCaption();
}

/// `WM_NCLBUTTONDOWN` on a caption button. Returns true when consumed.
///
/// Consuming it matters for more than the visuals: `DefWindowProc` would
/// enter its own modal button-tracking loop for HTMINBUTTON/HTMAXBUTTON/
/// HTCLOSE and try to paint system buttons that no longer exist.
fn handleNcLButtonDown(self: *Window, wparam: usize) bool {
    if (!self.customCaption()) return false;
    const btn = captionButtonFor(wparam) orelse return false;
    // A press is an answer to "what is this" — the pill's tooltip (T1417)
    // has nothing left to add, the same as a click on a tab. Nor has a
    // button's name (T1733) once the button has been pressed.
    self.tipHideFor(.pill);
    self.tipHideFor(.button);

    // A menu button opens on PRESS, not on release — every Windows menu bar
    // does, and so does the strip's own "≡", which this button duplicates.
    // `openMenuBar` blocks in `TrackPopupMenuEx` and the popup swallows the
    // matching release, so there is no press state to arm and nothing to
    // clear afterwards. Nothing touches `self` after this call: a menu
    // command can be Close Window, which frees this allocation.
    if (btn == .overflow) {
        self.openMenuBarAt(.caption);
        return true;
    }

    self.caption_pressed = btn;
    // Deliberately does NOT set `caption_hover`. Hover belongs to
    // `WM_NCMOUSEMOVE` alone; setting it here latched a hover fill that
    // nothing cleared once the press ended, because the only thing that
    // clears hover is the pointer moving — and the pointer had never
    // reported being there in the first place.
    self.invalidateCaption();
    return true;
}

/// `WM_NCLBUTTONUP`: fire the command only if the release lands on the same
/// button the press did.
fn handleNcLButtonUp(self: *Window, wparam: usize) bool {
    if (!self.customCaption()) return false;
    const pressed = self.caption_pressed orelse return false;
    self.caption_pressed = null;
    self.invalidateCaption();

    const released = captionButtonFor(wparam) orelse return true;
    if (released != pressed) return true;

    const hwnd = self.hwnd orelse return true;
    // Through WM_SYSCOMMAND rather than ShowWindow/DestroyWindow directly, so
    // the window goes down exactly the path the system buttons used: the same
    // close confirmation, the same animation, the same accessibility events.
    const cmd: usize = switch (caption_layout.command(pressed, w32.IsZoomed(hwnd) != 0)) {
        .minimize => w32.SC_MINIMIZE,
        .maximize => w32.SC_MAXIMIZE,
        .restore => w32.SC_RESTORE,
        .close => blk: {
            // Shift is read HERE, at the release that fires the close (T1806),
            // never when the posted close is processed — the user may have let
            // go of it by then.
            if (w32.GetKeyState(w32.VK_SHIFT) < 0) {
                _ = w32.PostMessageW(hwnd, WM_APP_SHIFT_CLOSE, 0, 0);
                return true;
            }
            break :blk w32.SC_CLOSE;
        },
        // The "…" never arms a press (it opened on the way down), so its
        // release has nothing to fire. Handled rather than `unreachable`: a
        // stray release is a message-ordering accident, not a bug worth
        // crashing a terminal over.
        .menu => return true,
        // The connection pill. WHAT it does is asked of the LIVE state rather
        // than trusted from the press, because the ladder runs on a timer and
        // the link can come back between the two — a release that fired
        // `manualReconnect` on a window that had just reconnected would tear
        // down a working transport to rebuild it.
        .pill => {
            switch (remote_pill.clickAction(self.remotePillMode())) {
                .reconnect => RemoteReconnect.manualReconnect(self.app, self),
                .activity => self.openActivityMonitor(),
            }
            return true;
        },
    };
    _ = w32.PostMessageW(hwnd, w32.WM_SYSCOMMAND, cmd, 0);
    return true;
}

/// The title font's em in physical pixels — literally the number
/// `createTabFont` hands `CreateFontW`, so the spinner cell (T60) scales with
/// the font it is measured and drawn in rather than with a constant that
/// happens to agree at 100%.
///
/// The size comes from `title_font.em`, which is the type ramp's body role
/// (T584). It used to be a bare `16.0 * self.scale` here AND a second copy of
/// the same literal in `createTabFont` — a size that is not on the ramp,
/// spelled twice, on the app's most-looked-at chrome.
pub fn titleFontEm(self: *Window) i32 {
    return title_font.em(self.scale);
}

/// Measure a title the way `drawTitleText` will paint it (T60): a leading
/// spinner glyph occupies a fixed-width cell instead of contributing its own
/// per-frame advance.
///
/// Anything that sizes a box around a title has to come through here rather
/// than measuring the raw string — a tab measured one way and painted the
/// other is sized for a layout it does not use, which is the T235 inverse
/// (`preferredWidth`/`titleRect`) breaking from the outside.
/// Plain extent of `text` in the DC's current font; 0 for an empty string.
fn textWidth(hdc: w32.HDC, text: []const u16) i32 {
    if (text.len == 0) return 0;
    var size: w32.SIZE = undefined;
    if (w32.GetTextExtentPoint32W(hdc, text.ptr, @intCast(text.len), &size) == 0) return 0;
    return size.cx;
}

fn measureTitleText(hdc: w32.HDC, title: []const u16, em: i32) i32 {
    if (title.len == 0) return 0;
    const s = title_spinner.forPaint(title);
    const rest: []const u16 = if (s) |sp| title[sp.rest..] else title;
    var w: i32 = 0;
    if (rest.len > 0) {
        var size: w32.SIZE = undefined;
        if (w32.GetTextExtentPoint32W(hdc, rest.ptr, @intCast(rest.len), &size) != 0) {
            w = size.cx;
        }
    }
    if (s != null) w += title_spinner.cellWidth(em);
    return w;
}

/// Draw a window/tab title into `rect` (T60).
///
/// An ordinary title is one `DrawTextW`, exactly as before. A title that
/// leads with an animated glyph is two: the glyph CENTERED in a fixed-width
/// cell at the left, and the rest of the string starting at that cell's right
/// edge — so the spinner animates in place and no frame of it can move the
/// text, the tab, the "+" or the tabs after it.
fn drawTitleText(hdc: w32.HDC, title: []const u16, rect: w32.RECT, em: i32, flags: u32) void {
    if (title.len == 0) return;
    const s = title_spinner.forPaint(title) orelse {
        var r = rect;
        _ = w32.DrawTextW(hdc, title.ptr, @intCast(title.len), &r, flags);
        return;
    };

    const cell = title_spinner.cellWidth(em);
    var gr = w32.RECT{
        .left = rect.left,
        .top = rect.top,
        .right = @min(rect.left + cell, rect.right),
        .bottom = rect.bottom,
    };
    if (gr.right > gr.left) {
        // No DT_END_ELLIPSIS: a glyph that overruns its cell is meant to
        // overhang into the gap before the text (see `cellWidth`), and an
        // ellipsized spinner would read as a rendering bug.
        _ = w32.DrawTextW(
            hdc,
            title.ptr,
            @intCast(s.glyph_len),
            &gr,
            w32.DT_CENTER | w32.DT_VCENTER | w32.DT_SINGLELINE | w32.DT_NOPREFIX,
        );
    }

    var tr = w32.RECT{
        .left = rect.left + cell,
        .top = rect.top,
        .right = rect.right,
        .bottom = rect.bottom,
    };
    if (tr.right <= tr.left) return;
    const rest = title[s.rest..];
    _ = w32.DrawTextW(hdc, rest.ptr, @intCast(rest.len), &tr, flags);
}

/// Paint the caption band: background, window title, and the three system
/// buttons (T254).
///
/// Double-buffered like the strip. Same background color as the strip on
/// purpose — the two are one continuous chrome surface, and T205 will merge
/// them into one row entirely.
fn paintCaption(self: *Window, hdc_screen: w32.HDC) void {
    const hwnd = self.hwnd orelse return;
    const cap_h = self.captionHeight();
    if (cap_h <= 0) return;

    var client_rect: w32.RECT = undefined;
    if (w32.GetClientRect(hwnd, &client_rect) == 0) return;
    const client_w = client_rect.right - client_rect.left;
    if (client_w <= 0) return;

    const m = self.captionMetrics();
    const l = caption_layout.layout(m, client_w, self.captionPill());

    // A DIB section, so a glass band (T1886) can be written as pixels; GDI
    // draws the title and the buttons on top of the same memory. Kept across
    // paints (T2987): every pixel is rewritten below, so nothing stale shows.
    const mem_dc = self.caption_buf.ensure(hdc_screen, client_w, cap_h) orelse return;
    const pixels: []u32 = self.caption_buf.px;
    paint_probe.painter(.caption, self.caption_buf.builds);

    // Same source as the strip's band: `chromePalette().bar`. Not a second
    // constant and no longer a second derivation — a caption that shaded from
    // its own number would be a visibly different grey one row above the
    // strip, which is what `background + 20` computed here and there used to
    // risk on every edit.
    const pal = self.chromePalette();
    const cap_r: u8 = pal.bar.r;
    const cap_g: u8 = pal.bar.g;
    const cap_b: u8 = pal.bar.b;

    // With glass panes the band is the desk under it (T1886); written as
    // pixels either way, so nothing GDI draws next can race the fill.
    if (!self.glassChromeBand(pixels, client_w, cap_h, 0, pal)) {
        @memset(pixels, (@as(u32, cap_r) << 16) | (@as(u32, cap_g) << 8) | cap_b);
    }

    // --- Title ---
    if (!l.title.isEmpty()) {
        var title_buf: [256]u16 = undefined;
        const n = w32.GetWindowTextW(hwnd, &title_buf, title_buf.len);
        if (n > 0) {
            const old_font = if (self.tab_font) |f| w32.SelectObject(mem_dc, f) else null;
            defer if (old_font) |f| {
                _ = w32.SelectObject(mem_dc, f);
            };
            _ = w32.SetBkMode(mem_dc, w32.TRANSPARENT);
            // Matches the ACTIVE tab's label, for the same reason the
            // background matches the strip's: one chrome surface, one text
            // color. A caption that picked its own grey would read as a
            // different app's titlebar.
            _ = w32.SetTextColor(mem_dc, w32.RGB(pal.text.r, pal.text.g, pal.text.b));
            drawTitleText(
                mem_dc,
                title_buf[0..@intCast(n)],
                stripRect(l.title),
                self.titleFontEm(),
                w32.DT_LEFT | w32.DT_VCENTER | w32.DT_SINGLELINE | w32.DT_END_ELLIPSIS,
            );
        }
    }

    // --- Buttons ---
    // Through `paintIconButton`, the same one path the strip's "+", "≡" and
    // "×" go through. Three controls with three independently invented
    // treatments is the exact report the design system exists to answer.
    const buttons = [_]struct {
        b: caption_layout.Button,
        rect: caption_layout.Rect,
        glyph: icon_button.Glyph,
    }{
        .{ .b = .overflow, .rect = l.overflow, .glyph = .overflow },
        .{ .b = .minimize, .rect = l.minimize, .glyph = .minimize },
        .{
            .b = .maximize,
            .rect = l.maximize,
            .glyph = if (w32.IsZoomed(hwnd) != 0) .restore else .maximize,
        },
        .{ .b = .close, .rect = l.close, .glyph = .close },
    };
    for (buttons) |btn| {
        const state: icon_button.State = if (self.caption_pressed == btn.b)
            .pressed
        else if (btn.b == .overflow and self.menu_open)
            // Stays lit for the life of the popup, the Windows menu-button
            // idiom the strip's "≡" already follows. Without it the button
            // goes dark the instant the menu it opened appears.
            .active
        else if (self.caption_hover == btn.b)
            .hover
        else
            .normal;

        // The split T496 draws the line on: the "…" is OURS, so it paints
        // the app's rounded-square icon button; the system trio is the OS's,
        // so it paints native Win11 slabs. Edge and Explorer make the same
        // split between their own controls and the caption trio.
        if (btn.b == .overflow) {
            paintIconButton(
                mem_dc,
                m.ib,
                btn.rect,
                btn.glyph,
                state,
                cap_r,
                cap_g,
                cap_b,
                w32.RGB(pal.text.r, pal.text.g, pal.text.b),
            );
            // The pending-update badge (T1673). On a merged-chrome window the
            // strip's "≡" rect is zero and THIS is the only host the menu has,
            // so the mark has to be paintable in both places or it is a mark
            // half the windows on the box never show.
            self.paintUpdateDot(mem_dc, m.ib, btn.rect, .{ .r = cap_r, .g = cap_g, .b = cap_b });
        } else {
            paintCaptionSlab(mem_dc, m.ib, btn.rect, btn.glyph, state, pal);
        }
    }

    // The connection pill, left of that cluster. After the buttons because it
    // is the newest thing in the band and painting order here is arbitrary —
    // the rects are disjoint by construction (`captionButtonHitBoxesNeverOverlap`
    // and its pill sibling).
    self.paintRemotePill(mem_dc, l);

    // Merged (T205), the caption owns only `[band_left, client_w)` of the row —
    // the tab strip paints the rest, and blitting the full width here would
    // erase the tabs on every caption repaint (a hover on close would blank
    // them). Both painters fill the identical chrome background, so the seam
    // itself is invisible; what this buys is that the two BitBlts are disjoint
    // and their ORDER stops mattering.
    const blit_x = l.band_left;
    const blit_w = client_w - blit_x;
    if (blit_w <= 0) return;
    _ = w32.BitBlt(hdc_screen, blit_x, 0, blit_w, cap_h, mem_dc, blit_x, 0, w32.SRCCOPY);
}

/// Paint the remote connection pill (T367) into the caption band.
///
/// One capsule, three presentations, all resolved by `remote_pill`: this
/// function only turns rects and colors into GDI calls. The capsule is filled
/// as a region rather than a `RoundRect` for the same reason
/// `paintIconButton` is — no pen to reconcile, and it composes with a clip the
/// caller may already hold.
fn paintRemotePill(self: *Window, mem_dc: w32.HDC, l: caption_layout.Layout) void {
    if (l.pill.isEmpty()) return;
    const pm = remote_pill.Metrics.init(self.scale);
    const mode = self.remotePillMode();
    const pal = self.chromePalette();

    // Every state lights, because every state with a machine behind it is a
    // button (T610). A pill with no machine to act on is not, and `captionPill`
    // has already kept it out of the hit test, so no hover can reach it.
    const state: icon_button.State = if (self.caption_pressed == .pill)
        .pressed
    else if (self.caption_hover == .pill)
        .hover
    else
        .normal;

    const ink = remote_pill.ink(pal.bar, pal, mode, state);
    var label_buf: [remote_pill.label_cap]u8 = undefined;
    const parts = remote_pill.parts(&label_buf, self.reconnect.ladder, self.machineDisplayName());
    const inner = remote_pill.layout(
        pm,
        l.pill,
        mode,
        self.measurePillLabel(parts.name),
        self.measurePillLabel(parts.status),
    );
    if (inner.mark.isEmpty()) return;

    // The capsule.
    if (w32.CreateRoundRectRgn(
        l.pill.left,
        l.pill.top,
        l.pill.right + 1,
        l.pill.bottom + 1,
        pm.radius * 2,
        pm.radius * 2,
    )) |rgn| {
        defer _ = w32.DeleteObject(rgn);
        if (w32.CreateSolidBrush(w32.RGB(ink.fill.r, ink.fill.g, ink.fill.b))) |brush| {
            defer _ = w32.DeleteObject(@ptrCast(brush));
            _ = w32.FillRgn(mem_dc, rgn, @ptrCast(brush));
        }
    }

    // The mark: a status dot, or the shared refresh glyph on the button.
    switch (remote_pill.mark(mode)) {
        .dot => {
            const d = inner.mark;
            // A round rect whose ellipse is the box IS a circle, and it is the
            // one fill primitive the rest of the chrome already uses — an
            // `Ellipse` here would need a pen selected and would draw a
            // one-pixel outline nobody asked for.
            if (w32.CreateRoundRectRgn(
                d.left,
                d.top,
                d.right + 1,
                d.bottom + 1,
                d.width(),
                d.height(),
            )) |rgn| {
                defer _ = w32.DeleteObject(rgn);
                if (w32.CreateSolidBrush(w32.RGB(ink.mark.r, ink.mark.g, ink.mark.b))) |brush| {
                    defer _ = w32.DeleteObject(@ptrCast(brush));
                    _ = w32.FillRgn(mem_dc, rgn, @ptrCast(brush));
                }
            }
        },
        .refresh => icon_paint.glyph(
            mem_dc,
            pm.ib,
            inner.mark,
            .refresh,
            w32.RGB(ink.mark.r, ink.mark.g, ink.mark.b),
        ),
    }

    // The label, in its two halves. They are drawn separately and not as one
    // string because `DT_END_ELLIPSIS` cuts the FAR end, and the far end here is
    // the status — the half a squeezed pill most needs to keep (D93). `layout`
    // has already decided who gave way; each half just fills the box it was
    // given, ellipsizing its own characters.
    const old_font = if (self.pill_font) |f| w32.SelectObject(mem_dc, f) else null;
    defer if (old_font) |f| {
        _ = w32.SelectObject(mem_dc, f);
    };
    _ = w32.SetBkMode(mem_dc, w32.TRANSPARENT);
    _ = w32.SetTextColor(mem_dc, w32.RGB(ink.text.r, ink.text.g, ink.text.b));
    drawPillText(mem_dc, inner.name, parts.name);
    drawPillText(mem_dc, inner.status, parts.status);
}

/// One half of the pill's label, tail-ellipsized into `box`. A no-op for an
/// empty box or an empty string, which is how a connected pill draws no status
/// and a nameless window draws no name without either caller asking.
fn drawPillText(mem_dc: w32.HDC, box: remote_pill.Rect, text: []const u8) void {
    if (box.isEmpty() or text.len == 0) return;
    var wide: [remote_pill.label_cap]u16 = undefined;
    const n = std.unicode.utf8ToUtf16Le(&wide, text) catch return;
    if (n == 0) return;
    var tr = stripRect(box);
    _ = w32.DrawTextW(
        mem_dc,
        &wide,
        @intCast(n),
        &tr,
        w32.DT_LEFT | w32.DT_VCENTER | w32.DT_SINGLELINE | w32.DT_END_ELLIPSIS,
    );
}

/// Paint one NATIVE caption slab — minimize, maximize/restore or close — the
/// way Windows 11 draws its own (T496): a rectangular hover/pressed fill
/// covering the whole slab (square corners, no inset), the glyph centered in
/// it. At rest the slab is bare band background, exactly like the OS's.
///
/// Close keeps Windows' red hover: every Windows user reads the red as "this
/// one is destructive", and the glyph flips to `on_danger` on it, which
/// clears 4.5:1 against #C42B1C. `danger` comes from the palette rather than
/// a literal spelled here, so this fill and the tab strip's close-hover glyph
/// are the same red. Minimize/maximize shade the bar color through the shared
/// `fillDelta`, so their hover strength matches every other chrome button.
fn paintCaptionSlab(
    mem_dc: w32.HDC,
    ib: icon_button.Metrics,
    slab: caption_layout.Rect,
    glyph: icon_button.Glyph,
    state: icon_button.State,
    pal: chrome_theme.Palette,
) void {
    const red = glyph == .close;
    if (icon_button.paintsFill(state)) {
        const color = if (red) blk: {
            // Pressed firms up the way every other button does, just from
            // the danger base instead of the bar.
            const d: i32 = if (state == .pressed) -25 else 0;
            break :blk w32.RGB(
                icon_button.shadeChannel(pal.danger.r, d),
                icon_button.shadeChannel(pal.danger.g, d),
                icon_button.shadeChannel(pal.danger.b, d),
            );
        } else blk: {
            const d = icon_button.fillDelta(state, true);
            break :blk w32.RGB(
                icon_button.shadeChannel(pal.bar.r, d),
                icon_button.shadeChannel(pal.bar.g, d),
                icon_button.shadeChannel(pal.bar.b, d),
            );
        };
        var rect = w32.RECT{
            .left = slab.left,
            .top = slab.top,
            .right = slab.right,
            .bottom = slab.bottom,
        };
        if (w32.CreateSolidBrush(color)) |brush| {
            defer _ = w32.DeleteObject(@ptrCast(brush));
            _ = w32.FillRect(mem_dc, &rect, @ptrCast(brush));
        }
    }

    const lit = red and icon_button.paintsFill(state);
    const glyph_color = if (lit)
        w32.RGB(pal.on_danger.r, pal.on_danger.g, pal.on_danger.b)
    else
        w32.RGB(pal.text.r, pal.text.g, pal.text.b);
    // The whole slab is the glyph's target: the mark centers in it on both
    // axes, which is all "centered in a 46-wide slab" means.
    icon_paint.glyph(mem_dc, ib, slab, glyph, glyph_color);
}

/// WM_PAINT: one BeginPaint/EndPaint cycle covering both the tab bar and
/// (when hero mode is active) the owner-painted carousel column.
fn paintWindow(self: *Window) void {
    const hwnd = self.hwnd orelse return;

    // T1405: counted HERE and not in `WM_PRINTCLIENT`, because a frame the
    // camera asked for is the one thing that must not read as the window
    // repainting itself. See `paint_probe.zig`.
    paint_probe.record(.window);
    // T2508: a lost device is noticed here and the host rebuilt.
    const rebuilds_before: ?u32 = if (self.chrome_host) |h| h.epoch else null;
    chrome_comp.poll(&self.chrome_host);
    // T2553: a rebuilt host lost every pane visual; re-adopt them.
    const rebuilds_after: ?u32 = if (self.chrome_host) |h| h.epoch else null;
    if (rebuilds_before != null and !std.meta.eql(rebuilds_before, rebuilds_after)) self.resyncPaneTree();

    // T4426: with no surface the paint DC's clip box AND rcPaint are empty, so
    // what this paint means is the update rect, read before BeginPaint takes it.
    var update: w32.RECT = .{ .left = 0, .top = 0, .right = 0, .bottom = 0 };
    if (self.noredir) _ = w32.GetUpdateRect(hwnd, &update, 0);
    var ps: w32.PAINTSTRUCT = undefined;
    const hdc_screen = w32.BeginPaint(hwnd, &ps) orelse return;
    defer _ = w32.EndPaint(hwnd, &ps);
    if (self.noredir) self.noredir_paint = .{ .dc = @ptrCast(hdc_screen), .box = @bitCast(update) };
    defer self.noredir_paint = .{};

    // T2448: a paint between two glide frames is time the glide waits for.
    var t = if (self.drag_perf_on and self.dragging_split) std.time.Timer.start() catch null else null;
    self.paintChromeInto(hdc_screen);
    if (t) |*tt| {
        self.drag_wm_paints +|= 1;
        self.drag_wm_paint_us +|= tt.read() / std.time.ns_per_us;
    }
}

/// Every owner-painted pixel of the window chrome, into whichever DC it is
/// handed — the paint cycle's own, or a caller's under WM_PRINTCLIENT.
/// Alpha-correct on a translucent window (T1787).
/// `GetClipBox` as a chrome paint means it, with or without a surface (T4426).
pub fn clipBox(self: *const Window, dc: w32.HDC, out: *w32.RECT) i32 {
    const kind = w32.GetClipBox(dc, out);
    if (!self.noredir or kind != paint_clip.NULLREGION) return kind;
    const p = self.noredir_paint;
    const paint_box: ?paint_clip.Rect = if (p.dc == @as(?*anyopaque, @ptrCast(dc))) p.box else null;
    var rgn_box: w32.RECT = .{ .left = 0, .top = 0, .right = 0, .bottom = 0 };
    var rgn_kind: i32 = paint_clip.ERROR; // a GetDCEx DC's own clip (IntersectClipRect)
    if (paint_box == null) if (w32.CreateRectRgn(0, 0, 0, 0)) |rgn| {
        defer _ = w32.DeleteObject(rgn);
        if (w32.GetClipRgn(dc, rgn) == 1) rgn_kind = w32.GetRgnBox(rgn, &rgn_box);
    };
    const r = paint_clip.resolve(true, kind, @bitCast(out.*), paint_box, if (rgn_kind > paint_clip.NULLREGION) .{ .kind = rgn_kind, .box = @bitCast(rgn_box) } else null);
    out.* = @bitCast(r.box);
    return r.kind;
}

fn paintChromeInto(self: *Window, hdc_screen: w32.HDC) void {
    self.paintAlphaCorrect(hdc_screen, paintChromeRaw);
}

fn paintChromeRaw(self: *Window, hdc_screen: w32.HDC) void {
    // One grid for every band this paint draws (T2994).
    self.beginPaintGrid();
    defer self.endPaintGrid();
    // T2543: with a chrome host the caption band paints into its mirror, and
    // `captionBandFinish` sends it on once this paint knows where the desk is.
    const band_dc = self.captionBandTarget(hdc_screen);
    const cap_was_live = if (self.chrome_host) |*h| h.capLive() else false;
    if (band_dc != null) self.chrome_host.?.beginBatch();
    // T2987: each band painter runs only when this paint's clip reaches the
    // band it blits. A pane-area or divider invalidation used to rebuild the
    // whole caption and re-lay out every tab for pixels the clip then threw
    // away. Into the mirror, a skip leaves the band as the mirror last held
    // it, so it is only allowed while the mirror holds the last paint.
    const reach = self.chromeBandReach(hdc_screen);
    const may_skip = band_dc == null or self.caption_mirror.valid;
    if (!may_skip or reach.caption) self.paintCaption(band_dc orelse hdc_screen);
    if (!may_skip or reach.strip) self.paintTabBar(band_dc orelse hdc_screen);
    // Painted straight to the window, the mirror missed this paint's pixels.
    self.caption_mirror.valid = band_dc != null;
    defer if (band_dc != null) self.captionBandFinish(hdc_screen, cap_was_live);
    // Dividers are part of the paint cycle (T155). BeginPaint clips to the
    // invalid region, so this covers an exposed band; the post-layout
    // GetDC pass in layoutSplits is what updates a band that MOVED without
    // anything invalidating the old spot.
    // The flat style's own pixels go to its desk visual when it has one
    // (T2545), the strips with them.
    const flat = self.flatPass(hdc_screen, paintFlatBands, true);
    if (!flat) self.paintDividers(hdc_screen);
    // The desk on the compositor (T2544): the headers and a hero tab's
    // carousel paint its overlay, over this paint's clip.
    const overlay = self.overlayRoute();
    if (overlay) {
        var box: w32.RECT = undefined;
        const clip: ?chrome_comp.Rect = if (self.clipBox(hdc_screen, &box) != 0)
            .{ .left = box.left, .top = box.top, .right = box.right, .bottom = box.bottom }
        else
            null;
        self.overlayPass(hdc_screen, clip, false, paintOverDesk);
    }
    // Pane headers ride the same cycle as the dividers (T1530): both are
    // window-owned pixels in the band between children. The flat desk drew
    // them with its bands (T4427).
    if (!overlay and !flat) self.paintRearrangeHeaders(hdc_screen);
    // So are the strips of tucked panes (T2109).
    if (!flat) self.paintStackStrips(hdc_screen);
    if (!overlay and self.tab_count > 0 and self.tab_hero_active[self.active_tab]) {
        HeroCarousel.paint(self, hdc_screen);
        // While a selection slide runs every hero HWND is hidden and the
        // hero region is owner-painted (outgoing/incoming snapshots).
        if (self.heroSlidePainted()) HeroCarousel.paintSlide(self, hdc_screen);
    }
}

/// Which of the two band painters this paint's clip reaches (T2987). The bands
/// are the painters' own BLIT rects, derived the way each painter derives them
/// - merged (T205), the caption owns `[band_left, client_w)` of the row and
/// the strip `[0, band_left)` - so a hover on the caption cluster no longer
/// re-lays out the tab run, and a skip can never hide pixels a painter would
/// have put on screen.
fn chromeBandReach(self: *Window, hdc: w32.HDC) struct { caption: bool, strip: bool } {
    const hwnd = self.hwnd orelse return .{ .caption = true, .strip = true };
    var client: w32.RECT = undefined;
    if (w32.GetClientRect(hwnd, &client) == 0) return .{ .caption = true, .strip = true };
    const client_w = client.right - client.left;

    var box: w32.RECT = undefined;
    const clip: ?chrome_comp.Rect = if (self.clipBox(hdc, &box) != 0)
        .{ .left = box.left, .top = box.top, .right = box.right, .bottom = box.bottom }
    else
        null;

    const cap_h = self.captionHeight();
    const caption = cap_h > 0 and client_w > 0 and chrome_comp.reaches(clip, .{
        .left = caption_layout.layout(self.captionMetrics(), client_w, self.captionPill()).band_left,
        .top = 0,
        .right = client_w,
        .bottom = cap_h,
    });

    const bar_h = self.tabBarHeight();
    const strip_right = if (self.mergedChrome()) blk: {
        const l = self.captionLayout() orelse break :blk client_w;
        break :blk @min(l.band_left, client_w);
    } else client_w;
    const strip = bar_h > 0 and chrome_comp.reaches(clip, .{
        .left = 0,
        .top = self.tabBarTop(),
        .right = strip_right,
        .bottom = self.tabBarTop() + bar_h,
    });
    return .{ .caption = caption, .strip = strip };
}

/// Where this paint's caption band goes (T2543): the mirror's DC when the
/// window has a chrome host that can carry the desk, else null and the band
/// paints the window as it always has. Never under `WM_PRINTCLIENT` (the
/// caller's DC wants the pixels) or on a translucent window (its band is
/// alpha-resolved with the rest of the chrome, T2541).
fn captionBandTarget(self: *Window, hdc: w32.HDC) ?w32.HDC {
    const host = if (self.chrome_host) |*h| h else return null;
    const dc: ?w32.HDC = blk: {
        if (self.translucent or self.desk_printing or !host.deskAvailable()) break :blk null;
        const hwnd = self.hwnd orelse break :blk null;
        var rc: w32.RECT = undefined;
        if (w32.GetClientRect(hwnd, &rc) == 0) break :blk null;
        break :blk self.caption_mirror.ensure(hdc, rc.right - rc.left, self.chromeHeight());
    };
    // No band to carry (no caption, no strip): nothing stays up for it.
    if (dc == null and !self.desk_printing) host.capHide();
    return dc;
}

/// The painted mirror, on: into the caption visual by this paint's dirty
/// rect while the desk is up, else into the window. Then the batch's one
/// commit, so the band and the desk land in the same frame.
fn captionBandFinish(self: *Window, hdc: w32.HDC, cap_was_live: bool) void {
    const host = if (self.chrome_host) |*h| h else return;
    const m = &self.caption_mirror;
    // GDI batches; its writes must be in the bits before they are read.
    _ = w32.GdiFlush();
    var box: w32.RECT = undefined;
    const clip: chrome_comp.Rect = if (self.clipBox(hdc, &box) != 0)
        .{ .left = box.left, .top = box.top, .right = box.right, .bottom = box.bottom }
    else
        .{ .left = 0, .top = 0, .right = m.w, .bottom = m.h };
    if (host.deskLive() and !host.cap_failed) {
        host.capUpload(m.px, m.w, m.h, clip) catch {
            const f = chrome_comp.Host.lastFailure();
            log.warn("chrome caption visual failed at {s}: hr=0x{x:0>8}; caption stays GDI", .{ f.stage, chrome_comp.hex(f.hr) });
            host.cap_failed = true;
            host.capHide();
            self.blitCaptionBandWhole();
        };
    } else if (cap_was_live) {
        // The band just came off the compositor, and the window's own band
        // was never painted while it was up: all of it, not just the clip.
        self.blitCaptionBandWhole();
    } else if (chrome_comp.bandDirty(clip, m.w, m.h)) |d| {
        _ = w32.BitBlt(hdc, d.left, d.top, d.right - d.left, d.bottom - d.top, m.dc.?, d.left, d.top, w32.SRCCOPY);
    }
    host.flush() catch self.deskVisualFailed();
}

/// The whole mirror into the window, outside any paint's clip. Children in
/// the band (the rename box) are clipped out.
fn blitCaptionBandWhole(self: *Window) void {
    const hwnd = self.hwnd orelse return;
    const src = self.caption_mirror.dc orelse return;
    const dc = w32.GetDCEx(hwnd, null, w32.DCX_CACHE | w32.DCX_CLIPSIBLINGS | w32.DCX_CLIPCHILDREN) orelse return;
    defer _ = w32.ReleaseDC(hwnd, dc);
    _ = w32.BitBlt(dc, 0, 0, self.caption_mirror.w, self.caption_mirror.h, src, 0, 0, w32.SRCCOPY);
}

/// Light a strip button ("+" or "≡") the way Windows 11 does: a rounded rect
/// inset inside the hit box, not a full-bleed square across it (T202).
/// Paint the pending-update badge over a menu button that has just been drawn
/// (T1673).
///
/// `box` is the button's HIT box — the same rect `paintIconButton` was handed
/// — so the badge lands on the square that was actually painted, whichever of
/// the two hosts is carrying the menu today.
///
/// The ring is the band color, not a shade of it: the dot sits on the ≡ glyph's
/// top bar, and without a hole punched around it the two marks merge into one
/// smudge at 1.0x. Every badged menu button in Windows' own shell does the
/// same thing.
///
/// Draws nothing when nothing is pending, and nothing when the button is too
/// small to hold the badge without clipping — the menu row is what carries the
/// meaning in words, and it is there either way.
fn paintUpdateDot(
    self: *Window,
    mem_dc: w32.HDC,
    ib: icon_button.Metrics,
    box: icon_button.Rect,
    band: color_math.Rgb,
) void {
    if (box.isEmpty()) return;
    const pending = self.app.pendingUpdate() orelse return;
    const dot = update_badge.dotRect(icon_button.targetBox(ib, box), self.scale);
    if (dot.isEmpty()) return;

    const m = update_badge.Metrics.init(self.scale);
    const ink = update_badge.dotColor(band, pending.urgency);
    if (self.painted_update_urgency != pending.urgency) {
        // The colour the user can actually see changed. Logged at the paint,
        // not at the decision, because the defect this watches for (T1674) is
        // a rung that was due and never reached the screen.
        log.info("update badge painted {t} for win-v{s}", .{ pending.urgency, pending.version });
        self.painted_update_urgency = pending.urgency;
    }

    // The band-colored moat first, then the dot inside it.
    fillEllipse(mem_dc, .{
        .left = dot.left - m.ring,
        .top = dot.top - m.ring,
        .right = dot.right + m.ring,
        .bottom = dot.bottom + m.ring,
    }, band);
    fillEllipse(mem_dc, dot, ink);
}

/// A filled circle in `color`, no outline of its own — the pen matches the
/// brush so the rim cannot read as a second color at fractional scales.
fn fillEllipse(hdc: w32.HDC, r: icon_button.Rect, color: color_math.Rgb) void {
    const ref = w32.RGB(color.r, color.g, color.b);
    // Cached (T2998): the strip paints these dots every frame.
    const brush = brush_cache.solidBrush(ref) orelse return;
    const pen = brush_cache.pen(w32.PS_SOLID, 1, ref) orelse return;
    const ob = w32.SelectObject(hdc, brush);
    const op = w32.SelectObject(hdc, pen);
    _ = w32.Ellipse(hdc, r.left, r.top, r.right, r.bottom);
    _ = w32.SelectObject(hdc, ob);
    _ = w32.SelectObject(hdc, op);
}

/// Paint ONE icon button: the shared rounded fill for its state, then its
/// glyph stroked centered in the shared square (T204).
///
/// Every icon button in the strip goes through here — the "+", the "≡", and
/// the close "×". That is the whole point: the user's report was three
/// controls with three independently invented treatments ("icon buttons
/// should have a consistent design with consistent hover and centered
/// icons"), and the fix is not three careful edits, it is one code path they
/// all have to use.
///
/// `base` is the color the fill shades FROM, so the strip and the banner can
/// light the same button shape against their own backgrounds.
fn paintIconButton(
    mem_dc: w32.HDC,
    ib: icon_button.Metrics,
    box: tab_strip.Rect,
    glyph: icon_button.Glyph,
    state: icon_button.State,
    base_r: u8,
    base_g: u8,
    base_b: u8,
    glyph_color: u32,
) void {
    // FillRgn, not SelectClipRgn+FillRect: the close button is painted inside
    // the tab loop, which already holds the chiclet clip, and clearing that
    // clip here would un-clip everything drawn after it.
    // `lightsFill(glyph)`, not the old global `universalHover()`: the neuter
    // has to leave the "+" lit, because that is the acceptance scripts'
    // positive control (T282).
    if (icon_button.paintsFill(state) and icon_button.lightsFill(glyph)) {
        const d = icon_button.fillDelta(state, true);
        const color = w32.RGB(
            icon_button.shadeChannel(base_r, d),
            icon_button.shadeChannel(base_g, d),
            icon_button.shadeChannel(base_b, d),
        );
        const f = icon_button.fillRegion(ib, box);
        if (w32.CreateRoundRectRgn(f.left, f.top, f.right, f.bottom, f.ellipse, f.ellipse)) |rgn| {
            defer _ = w32.DeleteObject(rgn);
            if (brush_cache.solidBrush(color)) |brush| {
                _ = w32.FillRgn(mem_dc, rgn, @ptrCast(brush));
            }
        }
    }

    // `glyphTarget`, not `targetBox`: the two differ only when T204_NEUTERED
    // is set, and that difference is what the centering assertions in
    // tab-strip.ps1 measure (T209).
    icon_paint.glyph(mem_dc, ib, icon_button.glyphTarget(ib, box, glyph), glyph, glyph_color);
}

/// Paint the tab bar using double-buffered GDI painting.
/// Draws tab backgrounds, text labels, close buttons (x), and the new-tab (+) button.
fn paintTabBar(self: *Window, hdc_screen: w32.HDC) void {
    const hwnd = self.hwnd orelse return;

    // If the tab bar is not visible, there is nothing to paint here.
    if (!self.tab_bar_visible) return;

    const bar_h = self.tabBarHeight();
    if (bar_h <= 0) return;

    // Get client rect width.
    var client_rect: w32.RECT = undefined;
    if (w32.GetClientRect(hwnd, &client_rect) == 0) return;
    const client_w = client_rect.right - client_rect.left;
    if (client_w <= 0) return;

    // Double-buffer into a DIB SECTION, not a compatible bitmap: T206
    // composites the tab silhouettes into these pixels directly. GDI has no
    // antialiased shape, no gradient rim and no concave corner, so the tabs
    // are drawn the way the banner card is — per pixel — and the GDI text/icon
    // passes then draw on top of the same memory. Top-down, so row 0 is the
    // top of the strip. Kept across paints and rebuilt only on a new size
    // (T2987); the band fill below rewrites every pixel first.
    const mem_dc = self.strip_buf.ensure(hdc_screen, client_w, bar_h) orelse return;
    const pixels: []u32 = self.strip_buf.px;
    paint_probe.painter(.strip, self.strip_buf.builds);

    // --- Colors ---
    //
    // All of them from ONE `chrome_theme.Palette` (T305). The strip used to
    // derive its band as `background + 20` per channel and then spell four
    // greys and a red as literals — an arithmetic that clamps toward white on
    // a light background (band, hover and active converge) and a text ramp
    // that cannot follow it. The wash direction now follows the chrome
    // background's own luminance and every color carries a contrast floor.
    const bg = self.app.config.background;
    const pal = self.chromePalette();
    const bar_r: u8 = pal.bar.r;
    const bar_g: u8 = pal.bar.g;
    const bar_b: u8 = pal.bar.b;
    // The base an icon button's fill shades from; the TABS' own hover is
    // `tab_shape.Surface.hovered`, which lifts a surface rather than swapping
    // a flat color.
    const hover_r: u8 = pal.hover.r;
    const hover_g: u8 = pal.hover.g;
    const hover_b: u8 = pal.hover.b;

    // NOTE: the selected tab's fill and the inter-tab hairline used to be
    // computed here. T206 moved both into `tab_shape.zig` — the fill because
    // it is now composited with an antialiased silhouette and a rim, and the
    // hairline because gaps replaced it.

    // Text colors.
    const active_text_color = w32.RGB(pal.text.r, pal.text.g, pal.text.b);
    const inactive_text_color = w32.RGB(
        pal.text_secondary.r,
        pal.text_secondary.g,
        pal.text_secondary.b,
    );

    // Close button colors. The hover red is the palette's `danger_ink` — the
    // same red as the caption close button's fill, resolved for a MARK on the
    // band instead of a fill under a white glyph (T528): this one has to lift
    // 3:1 off the bar, and nothing is ever drawn on top of it.
    const close_normal_color = inactive_text_color;
    const close_hover_color = w32.RGB(pal.danger_ink.r, pal.danger_ink.g, pal.danger_ink.b);

    // --- Fill bar background ---
    // Straight into the DIB rather than FillRect: the tab compositing below
    // reads these pixels back, and GDI writes are not guaranteed visible to a
    // direct read without a GdiFlush. Writing them ourselves removes the
    // ordering hazard instead of documenting it.
    // With glass panes the strip is the desk under it (T1886), and the tabs
    // composite over that instead of over the bar.
    if (!self.glassChromeBand(pixels, client_w, bar_h, self.tabBarTop(), pal)) {
        const bar_packed: u32 = (@as(u32, bar_r) << 16) | (@as(u32, bar_g) << 8) | bar_b;
        @memset(pixels, bar_packed);
    }

    // --- Select font and set text mode ---
    var old_font: ?*anyopaque = null;
    if (self.tab_font) |font| {
        old_font = w32.SelectObject(mem_dc, font);
    }
    defer {
        if (old_font) |f| _ = w32.SelectObject(mem_dc, f);
    }
    _ = w32.SetBkMode(mem_dc, w32.TRANSPARENT);

    // --- Resolve the strip's geometry (T202) ---
    //
    // Pure, unit-tested module (`tab_strip_layout.zig`); the measured target
    // it paints to is `docs/design/win32-tab-strip.md`. The hit tests read
    // the same rects back out of `tab_rects` / `new_tab_rect` /
    // `menu_btn_rect`, so what you see and what you can click cannot drift.
    const m = tab_strip.Metrics.init(self.scale);
    // The icon buttons' own metrics (T204). Separate from the strip's because
    // the pane banner's chevron needs exactly these numbers and has no
    // business importing the tab strip to get them.
    const ib = icon_button.Metrics.init(self.scale);
    var tabs: [MAX_TABS]tab_strip.Rect = undefined;

    // T235: each tab asks for the width its own title needs, and the layout
    // decides whether the strip can afford it. The measurement has to happen
    // HERE and not in the layout module — that module owns no HDC and no font,
    // which is exactly why it is unit-testable at four DPI scales with no
    // window. Its input grows by one array; it still measures no text.
    //
    // `mem_dc` already has `tab_font` selected (above), so this is the same
    // font `DrawTextW` renders the titles in a few lines further down. Measure
    // with a different font and every tab is sized for a string it will not
    // draw.
    //
    // Through `measureTitleText`, not `GetTextExtentPoint32W` directly, so an
    // animated leading glyph is measured as the fixed cell the painter gives
    // it (T60). Measuring the raw string here would keep the chiclet — and
    // the "+" and every tab right of it — re-sizing on every spinner frame
    // even though the text itself no longer moved.
    //
    // T3117: and only for the tabs whose measured string, font or scale moved
    // since the last paint. A spinner title repaints the strip ten times a
    // second; before the cache every tab was re-measured on each of them.
    const em = self.titleFontEm();
    const TitleMeasure = struct {
        win: *const Window,
        dc: w32.HDC,
        em: i32,
        pub fn measure(c: @This(), i: usize) i32 {
            return textWidth(c.dc, c.win.tabBellPrefix(i)) +
                measureTitleText(c.dc, c.win.tab_titles[i][0..c.win.tab_title_lens[i]], c.em);
        }
    };
    const measure_ctx: TitleMeasure = .{ .win = self, .dc = mem_dc, .em = em };
    const font_key: usize = if (self.tab_font) |f| @intFromPtr(f) else 0;
    var prefer: [MAX_TABS]i32 = undefined;
    for (0..self.tab_count) |i| {
        const key = tab_title_width.keyFor(
            self.tabBellPrefix(i),
            self.tab_titles[i][0..self.tab_title_lens[i]],
            font_key,
            em,
            self.scale,
        );
        prefer[i] = m.preferredWidth(self.tab_title_widths.width(i, key, measure_ctx));
    }
    // NOT `client_w` when the caption shares this row (T205): the run has to
    // stop at the seam, and `stripClientWidth` is the one place that width is
    // decided. Everything downstream — the chiclets, the "+", every published
    // hit rect — falls out of it unchanged.
    // Beside the pane sidebar (T1900) the run starts at its edge: laid out
    // in the width that leaves, then moved over (`tab_strip.shiftX`).
    const strip_left = @min(self.tabBarLeft(), self.stripClientWidth(client_w));
    const strip_client_w = self.stripClientWidth(client_w) - strip_left;
    const has_menu = self.stripHasMenu();
    // T3768: the shell-list chevron beside the "+", wherever the "+" has a
    // list to offer (not on a remote window, whose shells are not ours).
    const controls: tab_strip.Controls = .{
        .menu = has_menu,
        .chevron = new_tab_shell.offered(self),
    };

    // T249: the widths handed to the layout are RATCHETED, not the raw
    // measurements above. A shell retitles itself per command — cmd.exe does it
    // with no configuration at all — and before this the strip moved out and
    // back by ~190 px for every command, walking a tab out from under a
    // stationary pointer. `applySticky` keeps the outward move (a title must
    // never ellipsize with strip to spare) and drops the return trip; the marks
    // are re-fitted here whenever the strip's shape actually changed.
    const sticky_key: StickyKey = .{
        .count = self.tab_count,
        .strip_w = strip_client_w,
        .scale = self.scale,
    };
    if (self.tab_sticky_key == null or !std.meta.eql(self.tab_sticky_key.?, sticky_key)) {
        self.tab_sticky_key = sticky_key;
        @memcpy(self.tab_sticky_w[0..self.tab_count], prefer[0..self.tab_count]);
    }
    // T737: and while the pointer is inside the strip the ratchet stops
    // raising as well, so no tab can widen under a hand that is already
    // resting there. The deferred grow lands on the repaint `setPointerInStrip`
    // fires when the pointer leaves.
    //
    // T1577: a tab whose pane nobody has typed into yet is still settling onto
    // its shell's real title (the launch command first, the prompt's own a
    // beat later), so its mark follows that title down as well as up. A pinned
    // title is the user's, not the shell's, and already re-fits on its own.
    var fresh: [MAX_TABS]bool = [_]bool{false} ** MAX_TABS;
    for (0..self.tab_count) |i| {
        if (self.tab_title_pinned[i]) continue;
        const s = self.tab_active_pane[i].surface() orelse continue;
        fresh[i] = !s.core_surface_ready or !s.core_surface.user_input_sent;
    }
    tab_strip.releaseFresh(
        prefer[0..self.tab_count],
        self.tab_sticky_w[0..self.tab_count],
        fresh[0..self.tab_count],
        self.pointer_in_strip,
    );
    const effective = tab_strip.applySticky(
        m,
        tab_strip.runWidthFor(m, strip_client_w, controls),
        prefer[0..self.tab_count],
        self.tab_sticky_w[0..self.tab_count],
        self.pointer_in_strip,
    );
    // Debug-build oracle for tab-strip.ps1's T737 section. The freeze cannot be
    // seen in pixels off the test desktop — a posted WM_MOUSEMOVE is chased by
    // WM_MOUSELEAVE within a frame (T233) — so the script pairs this line with
    // `capture-hover`, which sends the move and paints on ONE stack. `deferred`
    // counts the tabs whose title wants more room than the freeze is handing
    // them, which is the residual actually being refused.
    // Logged on EVERY strip paint, including the unfrozen ones: a control that
    // only asserts "no freeze=1 line appeared" would score a pass against a
    // build that painted nothing at all.
    {
        var deferred: usize = 0;
        for (prefer[0..self.tab_count], effective) |p, e| {
            if (p > e) deferred += 1;
        }
        log.debug("tab strip freeze={d} deferred={d}", .{
            @intFromBool(tab_strip.freezeActive(self.pointer_in_strip)),
            deferred,
        });
    }
    var strip = tab_strip.layoutFor(m, strip_client_w, controls, effective, &tabs);
    tab_strip.shiftX(&strip, tabs[0..self.tab_count], strip_left);

    // Publish hit-test rects. Tabs past `strip.visible` did not fit and get a
    // ZERO rect on purpose — invisible and unhittable — instead of being laid
    // out under the button band the way the old last-tab remainder rule was.
    for (0..self.tab_count) |i| self.tab_rects[i] = stripRect(tabs[i]);
    self.new_tab_rect = stripRect(strip.new_tab);
    self.new_tab_menu_rect = stripRect(strip.new_tab_menu);
    self.menu_btn_rect = stripRect(strip.menu);

    // T556: remember which titles the layout ELIDED, for the tooltip. A tab
    // narrower than its preferred width cannot hold its measured title —
    // `preferredWidth` is the exact inverse of `titleRect`, so this is the
    // same verdict `DT_END_ELLIPSIS` reaches at draw time, computed where
    // the measurement already exists. Overflow tabs (zero rect) read as
    // elided, which is moot: a zero rect is unhoverable.
    for (0..self.tab_count) |i| {
        self.tab_title_elided[i] = (tabs[i].right - tabs[i].left) < prefer[i];
    }

    // --- Composite the tab SHAPES (T206) ---
    //
    // Per-pixel, before any GDI: rounded top corners, a specular rim that
    // fades top→bottom with the banner card's own constants, a visible
    // surface on unselected tabs, and the selected tab's bottom corners
    // flaring out into the strip baseline. None of those are expressible with
    // FillRect + CreateRoundRectRgn, which is what the strip used to be.
    //
    // Unselected first, selected LAST: the selected tab's flares reach into
    // the gaps on either side of it, and they have to land on top of whatever
    // is there rather than under it.
    {
        const sm = tab_shape.Metrics.init(self.scale);
        const strip_rgb = tab_shape.Rgb{ .r = bar_r, .g = bar_g, .b = bar_b };
        const content_rgb = tab_shape.Rgb{ .r = bg.r, .g = bg.g, .b = bg.b };
        var pass: usize = 0;
        while (pass < 2) : (pass += 1) {
            for (0..strip.visible) |i| {
                const active = (i == self.active_tab);
                if ((pass == 1) != active) continue;
                const hovered = (@as(isize, @intCast(i)) == self.hover_tab);
                const dwelling = (@as(isize, @intCast(i)) == self.dwell_lit_tab);
                tab_shape.renderTab(pixels, client_w, bar_h, .{
                    .left = tabs[i].left,
                    .top = tabs[i].top,
                    .right = tabs[i].right,
                    .bottom = tabs[i].bottom,
                    .surface = tab_shape.surfaceFor(active, dwelling, hovered),
                }, sm, strip_rgb, content_rgb);
            }
        }
    }

    // --- Draw each tab's CONTENT ---
    for (0..strip.visible) |i| {
        const is_active = (i == self.active_tab);
        const is_hovered = (@as(isize, @intCast(i)) == self.hover_tab);
        const tab = tabs[i];

        // Everything inside a tab is clipped to its rounded-top chiclet, so
        // the fill AND the T72 color tag take the corners instead of the tag
        // squaring the tab back off. CreateSolidBrush/CreateRoundRectRgn
        // failures are rare (GDI handle exhaustion) and must never `continue`
        // — the geometry is precomputed now, but the clip still has to be
        // released on every path, which is what the defer is for.
        const rr = tab_strip.chicletRegion(m, tab);
        const rgn = w32.CreateRoundRectRgn(rr.left, rr.top, rr.right, rr.bottom, rr.ellipse, rr.ellipse);
        defer if (rgn) |r| {
            _ = w32.SelectClipRgn(mem_dc, null);
            _ = w32.DeleteObject(r);
        };
        if (rgn) |r| _ = w32.SelectClipRgn(mem_dc, r);

        // The fill is already composited (T206, above). What still needs the
        // chiclet clip is the color tag, which runs across the tab's top edge
        // and would otherwise square the rounded corners back off.
        //
        // The user-assigned accent-color tag (T72, Mac tab-color parity),
        // across the top of the chiclet. Painted on active and inactive tabs
        // alike — the tag identifies the tab, not focus.
        if (tab_color.rgb(self.tab_colors[i])) |tc| {
            var stripe_rect = w32.RECT{
                .left = tab.left,
                .top = tab.top,
                .right = tab.right,
                .bottom = tab.top + m.stripe_h,
            };
            if (w32.CreateSolidBrush(w32.RGB(tc.r, tc.g, tc.b))) |brush| {
                _ = w32.FillRect(mem_dc, &stripe_rect, brush);
                _ = w32.DeleteObject(@ptrCast(brush));
            }
        }

        // Draw tab title text.
        const title_len = self.tab_title_lens[i];
        var title_rect = stripRect(m.titleRect(tab));
        // A rung pane's bell glyph leads the label (T1890). Drawn on its own
        // so the title after it keeps its animated-glyph cell (T60): a
        // prefixed string would no longer START with the spinner.
        const bell_prefix = self.tabBellPrefix(i);
        if (bell_prefix.len > 0) {
            _ = w32.SetTextColor(mem_dc, if (is_active) active_text_color else inactive_text_color);
            var pr = title_rect;
            _ = w32.DrawTextW(
                mem_dc,
                bell_prefix.ptr,
                @intCast(bell_prefix.len),
                &pr,
                w32.DT_LEFT | w32.DT_VCENTER | w32.DT_SINGLELINE | w32.DT_NOPREFIX,
            );
            title_rect.left = @min(title_rect.left + textWidth(mem_dc, bell_prefix), title_rect.right);
        }
        if (title_len > 0) {
            _ = w32.SetTextColor(mem_dc, if (is_active) active_text_color else inactive_text_color);
            drawTitleText(
                mem_dc,
                self.tab_titles[i][0..title_len],
                title_rect,
                em,
                w32.DT_LEFT | w32.DT_VCENTER | w32.DT_SINGLELINE | w32.DT_END_ELLIPSIS | w32.DT_NOPREFIX,
            );
        }

        // Draw close button (×) — visible on active or hovered tabs.
        //
        // T204: this is a real icon button now. It used to be the odd one out
        // — the only strip control whose hover was a color change rather than
        // a lit fill ("why doesn't the x to close a tab have a similar
        // hover?"), and drawn as a U+00D7 text character in the tab TITLE
        // font, left-aligned in its box.
        if (is_active or is_hovered) {
            const close_hot = is_hovered and self.hover_close and
                @as(isize, @intCast(i)) == self.hover_tab;
            // A close button lights against whatever the tab under it is
            // filled with, not against the strip — otherwise its hover would
            // be computed off a surface it is not sitting on.
            const under: struct { r: u8, g: u8, b: u8 } = if (is_active)
                .{ .r = bg.r, .g = bg.g, .b = bg.b }
            else
                .{ .r = hover_r, .g = hover_g, .b = hover_b };
            paintIconButton(
                mem_dc,
                ib,
                m.closeRect(tab),
                .close,
                if (close_hot) .hover else .normal,
                under.r,
                under.g,
                under.b,
                if (close_hot) close_hover_color else close_normal_color,
            );
        }

        // T206 removed the inter-tab hairline: it existed only because
        // adjacent transparent tabs read as one run of text, and tabs now
        // have a real GAP and a real surface, so a rule between them would be
        // a third separator doing a job two others already do.
    }

    // --- Draw the strip's buttons ---
    //
    // The "+" travels with the last tab (WinUI `AddTabButton`) and the menu
    // button is pinned to the right edge (WinUI `TabStripFooter`), separated
    // by a real gap — pinning both right made them read as one slab. Tabs can
    // no longer overrun into this band at any count (see the layout module),
    // so there is nothing to repaint over first.
    paintIconButton(
        mem_dc,
        ib,
        strip.new_tab,
        .add,
        if (self.hover_new_tab) .hover else .normal,
        bar_r,
        bar_g,
        bar_b,
        inactive_text_color,
    );
    // T3768: the chevron beside it - Windows Terminal's split button, so the
    // shell list is visible rather than behind a right-click. Lit as pressed
    // while that list is open, the way the menu button is for its own menu.
    if (!strip.new_tab_menu.isEmpty()) {
        paintIconButton(
            mem_dc,
            ib,
            strip.new_tab_menu,
            .chevron_down,
            if (self.shell_menu_open)
                .active
            else if (self.hover_new_tab_menu) .hover else .normal,
            bar_r,
            bar_g,
            bar_b,
            inactive_text_color,
        );
    }

    // --- Draw menu (≡) button (T190, conditional since T260) ---
    // The menu being OPEN keeps it lit, which is how every Windows menu
    // button signals its popup belongs to it.
    //
    // The rect is ZERO on a window whose caption hosts the menu, and a zero
    // rect is asked about here rather than assumed harmless: `paintIconButton`
    // would happily paint a degenerate square at the origin, which is a glyph
    // in the top-left corner of the strip.
    if (!strip.menu.isEmpty()) {
        paintIconButton(
            mem_dc,
            ib,
            strip.menu,
            .menu,
            if (self.menu_open and !self.shell_menu_open)
                .active
            else if (self.hover_menu_btn) .hover else .normal,
            bar_r,
            bar_g,
            bar_b,
            inactive_text_color,
        );
        // The pending-update badge, on top of the glyph it marks (T1673).
        self.paintUpdateDot(mem_dc, ib, strip.menu, .{ .r = bar_r, .g = bar_g, .b = bar_b });
    }

    // --- The PINNED window title, in the drag band (T265) ---
    // Merged, `caption_layout` lays out no title on purpose — tabs are the
    // title, matching Windows Terminal — but a title the user explicitly
    // pinned (`--title`, `+rename`, Ctrl+Shift+R) is a documented feature
    // that would otherwise have NO on-screen affordance at 2+ tabs. It paints
    // in the empty band between the "+" and the seam, which is the STRIP's
    // half of the row (the caption's blit starts at the seam and could never
    // show it), and only while the pin exists: the fallback chain never
    // paints here, so an unpinned window still reads like the reference.
    // The text is the full composed window text (suffixes and all) — what
    // the titlebar would show if the strip went away.
    if (self.mergedChrome() and self.title_override != null) blk: {
        const cl = self.captionLayout() orelse break :blk;
        // The pair's right end when the chevron is there (T3768).
        const plus_paint = icon_button.targetBox(
            ib,
            if (strip.new_tab_menu.isEmpty()) strip.new_tab else strip.new_tab_menu,
        );
        const trect = caption_layout.mergedTitleRect(
            self.captionMetrics(),
            cl,
            plus_paint.right,
        );
        if (trect.isEmpty()) break :blk;
        var title_buf: [300]u16 = undefined;
        const n = w32.GetWindowTextW(hwnd, &title_buf, title_buf.len);
        if (n <= 0) break :blk;
        // The standalone caption title's color (`pal.text`), not a tab
        // label's: this is the WINDOW's title, and one chrome surface keeps
        // one title color.
        _ = w32.SetTextColor(mem_dc, active_text_color);
        drawTitleText(
            mem_dc,
            title_buf[0..@intCast(n)],
            stripRect(trect),
            em,
            w32.DT_LEFT | w32.DT_VCENTER | w32.DT_SINGLELINE | w32.DT_END_ELLIPSIS | w32.DT_NOPREFIX,
        );
    }

    // --- BitBlt to screen ---
    // The strip's whole coordinate space still has its own top at 0; this is
    // the single place it is placed in the client area, under the caption band
    // (T254). Keeping the offset here rather than threading it through every
    // rect is what stops the paint and the hit tests from drifting apart —
    // `handleTabBarClick` and friends subtract the same `tabBarTop()`.
    //
    // Merged (T205) the strip owns only `[0, band_left)` of the row and the
    // caption owns the rest — the mirror image of `paintCaption`'s blit, and
    // the reason a caption repaint cannot erase a tab.
    const blit_w = if (self.mergedChrome()) blk: {
        const l = self.captionLayout() orelse break :blk client_w;
        break :blk @min(l.band_left, client_w);
    } else client_w;
    if (blit_w <= 0) return;
    _ = w32.BitBlt(hdc_screen, 0, self.tabBarTop(), blit_w, bar_h, mem_dc, 0, 0, w32.SRCCOPY);
}

/// Toggle fullscreen mode on the top-level window. The trigger is a keybind
/// (or other core action) unless the menu or palette said otherwise through
/// `fullscreen_trigger_hint`.
pub fn toggleFullscreen(self: *Window) void {
    const trigger = self.fullscreen_trigger_hint orelse .action;
    self.fullscreen_trigger_hint = null;
    self.toggleFullscreenFrom(trigger);
}

pub fn toggleFullscreenFrom(self: *Window, trigger: fullscreen_exit.Trigger) void {
    if (self.is_fullscreen) self.leaveFullscreen(trigger) else self.enterFullscreen(trigger);
}

/// Enter full screen: the caption and frame go and the window covers its
/// monitor. That leaves nothing on screen that says how to leave, so this
/// also puts up the entry notice and starts the top-edge reveal poll
/// (T2011, `fullscreen_exit.zig`).
///
/// Raymond Chen's recipe: keep the window's own style minus the overlapped
/// frame bits rather than replacing it wholesale, so WS_CLIPCHILDREN and the
/// rest survive the round trip.
fn enterFullscreen(self: *Window, trigger: fullscreen_exit.Trigger) void {
    const hwnd = self.hwnd orelse return;
    if (self.is_fullscreen) return;
    var wp = std.mem.zeroes(w32.WINDOWPLACEMENT);
    wp.length = @sizeOf(w32.WINDOWPLACEMENT);
    self.saved_placement = if (w32.GetWindowPlacement(hwnd, &wp) != 0) wp else null;
    self.saved_style = w32.GetWindowLongW(hwnd, w32.GWL_STYLE);
    _ = w32.SetWindowLongW(hwnd, w32.GWL_STYLE, self.saved_style & ~w32.WS_OVERLAPPEDWINDOW);
    self.is_fullscreen = true;
    self.fitFullscreenToMonitor();
    log.info("fullscreen enter trigger={t} placement_saved={}", .{ trigger, self.saved_placement != null });

    self.fullscreen_notice_until_ms = std.time.milliTimestamp() + fullscreen_exit.NOTICE_MS;
    _ = w32.SetTimer(hwnd, FULLSCREEN_POLL_TIMER_ID, fullscreen_exit.POLL_MS, null);
    self.fullscreenPollTick();
}

/// Leave full screen: style, placement and frame back exactly as they were.
pub fn leaveFullscreen(self: *Window, trigger: fullscreen_exit.Trigger) void {
    const hwnd = self.hwnd orelse return;
    if (!self.is_fullscreen) return;
    _ = w32.KillTimer(hwnd, FULLSCREEN_POLL_TIMER_ID);
    self.fullscreen_notice_until_ms = 0;
    if (self.fullscreen_exit_btn) |b| b.hide();
    self.is_fullscreen = false;

    _ = w32.SetWindowLongW(hwnd, w32.GWL_STYLE, self.saved_style);
    if (self.saved_placement) |wp| {
        _ = w32.SetWindowPlacement(hwnd, &wp);
    }
    _ = w32.SetWindowPos(
        hwnd,
        null,
        0,
        0,
        0,
        0,
        w32.SWP_NOMOVE | w32.SWP_NOSIZE | w32.SWP_NOZORDER | w32.SWP_NOOWNERZORDER | w32.SWP_FRAMECHANGED,
    );
    log.info("fullscreen exit trigger={t}", .{trigger});
}

/// Cover the window's monitor. Also re-run on a display or DPI change while
/// full screen, so a Remote Desktop resize or reconnect never leaves the
/// window at the old size with nothing to grab.
fn fitFullscreenToMonitor(self: *Window) void {
    const hwnd = self.hwnd orelse return;
    if (!self.is_fullscreen) return;
    const monitor = w32.MonitorFromWindow(hwnd, w32.MONITOR_DEFAULTTONEAREST);
    var mi: w32.MONITORINFO = undefined;
    mi.cbSize = @sizeOf(w32.MONITORINFO);
    if (w32.GetMonitorInfoW(monitor, &mi) == 0) return;
    _ = w32.SetWindowPos(
        hwnd,
        null,
        mi.rcMonitor.left,
        mi.rcMonitor.top,
        mi.rcMonitor.right - mi.rcMonitor.left,
        mi.rcMonitor.bottom - mi.rcMonitor.top,
        w32.SWP_NOZORDER | w32.SWP_NOOWNERZORDER | w32.SWP_FRAMECHANGED,
    );
}

/// One tick of the full-screen way-out (T2011): decide what the "Exit full
/// screen" button shows, from the pointer and the notice clock, and show it.
fn fullscreenPollTick(self: *Window) void {
    const hwnd = self.hwnd orelse return;
    if (!self.is_fullscreen) {
        _ = w32.KillTimer(hwnd, FULLSCREEN_POLL_TIMER_ID);
        return;
    }
    if (self.fullscreen_exit_btn == null) {
        self.fullscreen_exit_btn = FullscreenExit.create(
            self.app.core_app.alloc,
            self,
            hwnd,
            self.app.hinstance,
        ) catch |err| {
            log.warn("fullscreen exit button create failed err={}", .{err});
            return;
        };
    }
    const btn = self.fullscreen_exit_btn.?;

    var wr: w32.RECT = undefined;
    if (w32.GetWindowRect(hwnd, &wr) == 0) return;
    var pt = w32.POINT{ .x = 0, .y = 0 };
    var over = false;
    if (comptime builtin.mode == .Debug) {
        if (self.fullscreen_test_pointer) |tp| {
            pt = tp;
            over = tp.x >= wr.left and tp.x < wr.right and tp.y >= wr.top and tp.y < wr.bottom;
        }
    }
    if (self.fullscreen_test_pointer == null) {
        if (w32.GetCursorPos_(&pt) != 0) {
            if (w32.WindowFromPoint(pt)) |under| {
                const root = w32.GetAncestor(under, w32.GA_ROOT) orelse under;
                // The button is a top-level popup of its own; its owner is us.
                over = root == hwnd or root == btn.hwnd;
            }
        }
    }

    const mode = fullscreen_exit.decide(btn.mode, .{
        .fullscreen = true,
        .pointer_over = over,
        .pointer_y = pt.y - wr.top,
        .now_ms = std.time.milliTimestamp(),
        .notice_until_ms = self.fullscreen_notice_until_ms,
        .card_bottom = btn.card_bottom,
        .scale = self.scale,
    });

    var key_buf: [64]u8 = undefined;
    const key: ?[]const u8 = if (self.app.config.keybind.set.getTrigger(.toggle_fullscreen)) |t|
        key_buf[0..menu_label.formatTrigger(t, &key_buf)]
    else
        null;
    const config = &self.app.config;
    btn.show(mode, key, self.scale, .{
        .r = config.background.r,
        .g = config.background.g,
        .b = config.background.b,
    });
}

/// Resize so the CLIENT area is exactly `size` pixels, keeping position
/// and z-order. Used to apply the window-setup `initial_size` and by
/// `reset_window_size` (T66).
pub fn setClientSize(self: *Window, size: ClientSize) void {
    const hwnd = self.hwnd orelse return;
    const wanted = frame_size.Size{
        .w = @intCast(size.width),
        .h = @intCast(size.height),
    };

    // Derive the outer size from THIS window's own measured frame, not from
    // AdjustWindowRectEx: T254 took over WM_NCCALCSIZE and keeps the caption
    // band inside the client area, so the stock WS_OVERLAPPEDWINDOW
    // prediction lands the client a caption band too tall (T360). The
    // measured outer−client delta is exact for whatever frame this window
    // actually has. Minimized, the rects describe the minimized shell rather
    // than the frame, so fall back to the stock prediction there.
    var outer: ?frame_size.Size = null;
    if (w32.IsIconic(hwnd) == 0) {
        var wr: w32.RECT = undefined;
        var cr: w32.RECT = undefined;
        if (w32.GetWindowRect(hwnd, &wr) != 0 and w32.GetClientRect(hwnd, &cr) != 0) {
            outer = frame_size.outerForClient(
                wanted,
                .{ .w = wr.right - wr.left, .h = wr.bottom - wr.top },
                .{ .w = cr.right - cr.left, .h = cr.bottom - cr.top },
            );
        }
    }
    if (outer == null) {
        var rect = w32.RECT{ .left = 0, .top = 0, .right = wanted.w, .bottom = wanted.h };
        _ = w32.AdjustWindowRectEx(&rect, w32.WS_OVERLAPPEDWINDOW, 0, 0);
        outer = .{ .w = rect.right - rect.left, .h = rect.bottom - rect.top };
    }
    _ = w32.SetWindowPos(
        hwnd,
        null,
        0,
        0,
        outer.?.w,
        outer.?.h,
        w32.SWP_NOZORDER | w32.SWP_NOMOVE,
    );
}

/// Return the client area to this window's configured default size — the
/// `reset_window_size` action (T66). 800×600 only when the config never set
/// one. Shared by the App action arm (which addresses the window through a
/// core surface) and the viewer-chord dispatch (which has no surface to
/// address it through, T682), so the fallback is spelled exactly once.
pub fn resetToDefaultSize(self: *Window) void {
    // The fallback is 800x600 DIP at the window's own scale (T1971), the same
    // default a new window opens at.
    const dpi: u32 = if (self.hwnd) |h| w32.GetDpiForWindow(h) else 0;
    self.setClientSize(self.default_client_size orelse .{
        .width = @intCast(window_placement.scaleDim(window_placement.DEFAULT_DIP_W, window_placement.BASE_DPI, dpi)),
        .height = @intCast(window_placement.scaleDim(window_placement.DEFAULT_DIP_H, window_placement.BASE_DPI, dpi)),
    });
}

/// Toggle window decorations (title bar + borders) on/off.
pub fn toggleWindowDecorations(self: *Window) void {
    const hwnd = self.hwnd orelse return;
    const style = w32.GetWindowLongW(hwnd, w32.GWL_STYLE);
    const has_decorations = (style & w32.WS_CAPTION) != 0;

    if (has_decorations) {
        // Remove decorations: strip caption and thick frame.
        const new_style = style & ~@as(u32, w32.WS_CAPTION | w32.WS_THICKFRAME);
        _ = w32.SetWindowLongW(hwnd, w32.GWL_STYLE, new_style);
    } else {
        // Restore decorations.
        const new_style = style | w32.WS_CAPTION | w32.WS_THICKFRAME;
        _ = w32.SetWindowLongW(hwnd, w32.GWL_STYLE, new_style);
    }
    // Force frame recalculation.
    _ = w32.SetWindowPos(hwnd, null, 0, 0, 0, 0, w32.SWP_NOZORDER | w32.SWP_FRAMECHANGED | w32.SWP_NOMOVE | w32.SWP_NOSIZE);
}

/// Handle WM_SIZE: re-layout the active tab's split panes and repaint tab bar.
/// Timer id used to auto-hide the resize overlay.
pub const RESIZE_OVERLAY_TIMER_ID: usize = 0x5247; // 'RG'

fn handleResize(self: *Window, cause: []const u8, from_size: bool) void {
    // LIVE, not the plain pass (T1393). A whole-window WM_SIZE is by
    // definition a relayout the user is watching happen — a frame drag, a
    // maximize, a snap, a title-bar double-click — and only the first of those
    // raises `WM_ENTERSIZEMOVE`. Gating the panes' synchronous present on the
    // size loop therefore left maximize/restore/snap resizing panes with the
    // anti-flicker path switched off, which is one displayed frame of flat
    // background per gesture. Declaring the pass live is what covers the
    // gestures that have no loop to be inside of; `resize_paint` still
    // declines the wait for a pane with nothing presented yet, so the initial
    // layout does not pay a frame per pane for pixels that do not exist.
    // Unless a pre-layout already laid them out at this very size (T2603).
    const prelaid = from_size and if (self.hwnd) |h| self.finishPrelaidSize(h) else false;
    if (!prelaid) self.layoutSplitsLive();
    // T1393's oracle, and the only one there is for this half of the report.
    //
    // T1031 gave the ERASE decision a voice (`surface erase ... fill=`) and
    // that is still the right answer for mechanism 2 — but it says nothing
    // about mechanism 4, the "block until the renderer has presented at the
    // new size" path, and mechanism 4 is a SCHEDULE: no pixel a cross-process
    // probe can photograph tells you whether a pane waited for its frame or
    // shipped the old one. So the pass states it. `sync` is how many panes
    // took the synchronous path, out of `panes` that were actually resized:
    // `sync=0 panes=2` is a relayout the user watched with no anti-flicker
    // guarantee at all, which is exactly what maximize, Aero-snap and a
    // title-bar double-click were doing — none of them raises
    // WM_ENTERSIZEMOVE, so `in_live_resize` stayed false through a resize the
    // user was looking straight at.
    self.reportResizePass(cause);
    // The caption band too, and not only because its right-anchored buttons
    // moved: `updateTabBarVisibility` routes through here, and since T205 the
    // strip appearing or disappearing CHANGES THE BAND — 36 DIP with a title
    // becomes 40 DIP of tabs and back. Invalidating only the strip's own rect
    // leaves the band showing the other mode's pixels until something else
    // happens to dirty it.
    self.invalidateCaption();
    self.invalidateTabBar();
    // T2548: with no redirection surface DWM shows the new frame with
    // whatever tree is committed, and there is no stale surface to stand in
    // for a late one. Paint the chrome now, inside the size message, so the
    // desk and caption reach the compositor in the same breath as the size.
    if (self.noredir) if (self.hwnd) |h| {
        _ = w32.UpdateWindow(h);
    };
    self.showResizeOverlay();
}

var prelayout_off_state: ?bool = null;

/// `GHOZTTY_RESIZE_NOPRELAYOUT` turns T2578's pre-layout off, so a film can
/// score the drag both ways on one build. Read once.
fn prelayoutOff() bool {
    if (prelayout_off_state) |v| return v;
    const v = std.process.hasNonEmptyEnvVarConstant("GHOZTTY_RESIZE_NOPRELAYOUT");
    prelayout_off_state = v;
    return v;
}

var prelayout_shrink_state: ?bool = null;

/// `GHOZTTY_RESIZE_PRELAYOUT_SHRINK` lays shrinking changes out ahead too
/// (T2580). Read once.
fn prelayoutShrink() bool {
    if (prelayout_shrink_state) |v| return v;
    const v = std.process.hasNonEmptyEnvVarConstant("GHOZTTY_RESIZE_PRELAYOUT_SHRINK");
    prelayout_shrink_state = v;
    return v;
}

/// `WM_WINDOWPOSCHANGING` under an edge drag (T2578): lay the panes out and
/// present them at the client size the frame is about to take, so the frame
/// change follows the last present inside one compose instead of the content
/// landing a compose behind it (`resize_prelayout` has the rule and why only a
/// right or bottom edge). When the frame lands at exactly that size, the
/// `WM_SIZE` after it only paints the desk (`finishPrelaidSize`, T2603).
fn prelayoutForPos(self: *Window, wp: *const w32.WINDOWPOS) void {
    // A change that never reached its `WM_SIZE` leaves no claim behind.
    self.prelayout_laid = null;
    self.page_grow_step = null;
    if (self.hwnd) |h| self.releaseFrameHold(h);
    self.frame_hold_grow = false;
    self.grow_latch_mark = 0;
    if (self.tab_count == 0 or prelayoutOff()) return;
    const hwnd = self.hwnd orelse return;
    var wr: w32.RECT = undefined;
    var cr: w32.RECT = undefined;
    if (w32.GetWindowRect(hwnd, &wr) == 0 or w32.GetClientRect(hwnd, &cr) == 0) return;
    const in: resize_prelayout.Input = .{
        .window = .{ .left = wr.left, .top = wr.top, .right = wr.right, .bottom = wr.bottom },
        .client = .{ .left = cr.left, .top = cr.top, .right = cr.right, .bottom = cr.bottom },
        .x = wp.x,
        .y = wp.y,
        .cx = wp.cx,
        .cy = wp.cy,
        .flags = wp.flags,
        .in_size_loop = self.in_size_loop,
        .iconic = w32.IsIconic(hwnd) != 0,
        // T2666: the burst is what T2580's shrink lacked - its content landed
        // a compose EARLY because nothing held it to the frame change.
        .shrink = prelayoutShrink() or burstOn() or commitAtFrame() or shrinkLatchOn(),
        // T3968: a left or top edge step is held like a right or bottom one.
        .moved = movedLatchOn() and !burstOn(),
    };
    const pc = resize_prelayout.pendingClient(in) orelse {
        // A left or top edge grow (T4019): only the pages go ahead.
        if (resize_prelayout.movedGrowClient(in)) |mc| {
            self.page_grow_step = resize_prelayout.growStep(in);
            self.preSizeViewerPages(hwnd, mc, pageAheadFlush());
        }
        return;
    };
    // T4150: a right or bottom edge grow records its step, so the `WM_SIZE`
    // after it sizes the pages one step ahead (`predictViewerPages`), the way
    // T4019 does for a left or top grow.
    const edge_grow = resize_prelayout.edgeGrowStep(in);
    if (edgeGrowPredictOn()) self.page_grow_step = edge_grow;
    resizeTrace("prelayout-begin", hwnd);
    defer resizeTrace("prelayout-end", hwnd);
    var pt = if (self.edge_step != null) std.time.Timer.start() catch null else null;
    defer if (pt) |*t| {
        self.edge_prelayout_us = t.read() / std.time.ns_per_us;
    };
    self.pending_client = .{ .left = pc.left, .top = pc.top, .right = pc.right, .bottom = pc.bottom };
    defer self.pending_client = null;
    const burst = burstOn();
    // T4083: commit-at-frame holds the panes' frames and the viewer moves too.
    // T4150: a shrink only. On a grow the frame uncovers the new strip AT the
    // change, so content held to the `WM_WINDOWPOSCHANGED` after it lands a
    // compose late (the 2026-12-06 film: bar and page one step short, bare
    // desk in the strip). Presented here instead, a grow's overhang is
    // clipped by the old frame until it lands - T2578's grow, unchanged.
    // T4154: the grow latch (on by default, `GHOZTTY_RESIZE_GROW_LATCH=0`
    // turns it off) holds a grow too, on its own, and `growLatchGuard` then
    // aims the release into the band where frame and page share a compose.
    // T3968: the shrink latch does the same for a right or bottom shrink.
    const grow_latch = !burst and edge_grow != null and growLatchOn();
    const shrink_latch = !burst and edge_grow == null and shrinkLatchOn();
    const at_frame = grow_latch or shrink_latch or
        (!burst and commitAtFrame() and (edge_grow == null or growHoldOn()));
    self.frame_hold_grow = grow_latch or shrink_latch;
    self.burst_len = 0;
    self.burst_active = burst or at_frame;
    self.frame_moves_len = 0;
    self.frame_defer_moves = at_frame;
    defer self.frame_defer_moves = false;
    // The chrome's commits are held with the panes' frames (T3968): on the
    // 2026-11-30 film the burst held the terminal to the frame change while
    // the desk and bands the pass painted went up at once, a compose ahead
    // of it, so the second frame at every width showed the NEXT step. Declared
    // first so it runs last: `releaseBurst` releases it in step with the
    // swaps, and this is the backstop for a pass that held no pane.
    defer if (burst) self.releaseChromeHold(hwnd);
    if (burst and chromeHoldOn()) if (self.chrome_host) |*h| h.holdCommits();
    // T3968: without the burst, hold the chrome past the end of the pass and
    // commit it at the first message after the frame change, so the frame and
    // the content it was laid out for meet at one DWM latch instead of
    // straddling one (the 2026-12-04 film: ~45% of shrink steps did).
    if (at_frame) {
        if (self.chrome_host) |*h| h.holdCommits();
        self.frame_hold = true;
    }
    // Released on every way out, so no pane is ever left holding.
    defer if (burst) self.releaseBurst(hwnd);
    self.layoutSplitsLive();
    self.burst_active = false;
    // After the pass: `layoutSplits` clears it, so any other pass between
    // here and the `WM_SIZE` makes that one lay out again (T2603). The grid
    // only: the hero and zoom paths paint the desk on their own terms.
    if (!self.tab_hero_active[self.active_tab] and self.tab_trees[self.active_tab].zoomed == null) {
        self.prelayout_laid = pc;
        self.prelayout_under = .{ .left = cr.left, .top = cr.top, .right = cr.right, .bottom = cr.bottom };
    }
}

var page_ahead_flush_state: ?bool = null;

fn pageAheadFlush() bool {
    if (page_ahead_flush_state) |v| return v;
    const v = std.process.hasNonEmptyEnvVarConstant("GHOZTTY_RESIZE_PAGEAHEAD_FLUSH");
    page_ahead_flush_state = v;
    return v;
}

var page_ahead_off_state: ?bool = null;

/// `GHOZTTY_RESIZE_NOPAGEAHEAD` turns T4019's page pre-size off, so a film can
/// score a left-edge grow both ways on one build. Read once.
fn pageAheadOff() bool {
    if (page_ahead_off_state) |v| return v;
    const v = std.process.hasNonEmptyEnvVarConstant("GHOZTTY_RESIZE_NOPAGEAHEAD");
    page_ahead_off_state = v;
    return v;
}

/// A left or top edge grow (T4019): the panes cannot be laid out ahead - the
/// origin moves with the frame, so they would be drawn at the old one and
/// jump - but each visible viewer's PAGE can be sized ahead to the host it is
/// about to get. Its host clips the larger page until the frame lands, and
/// the browser, which draws a new size a compose after it is asked for one,
/// has that compose before the frame instead of after it. Nothing is moved,
/// painted or committed; the `WM_SIZE` pass lays everything out as before,
/// and its own bounds sync then asks for the size already asked for.
fn preSizeViewerPages(self: *Window, hwnd: w32.HWND, client: resize_prelayout.Rect, flush: bool) void {
    if (pageAheadOff() or self.tab_count == 0) return;
    if (self.tab_hero_active[self.active_tab]) return;
    const tree = self.tab_trees[self.active_tab];
    if (tree.zoomed != null) return;
    // Any viewer in the tab at all? A terminal-only drag pays nothing.
    var any = false;
    var probe = tree.iterator();
    while (probe.next()) |entry| if (entry.view.viewer() != null) {
        any = true;
        break;
    };
    if (!any) return;
    resizeTrace("page-ahead-begin", hwnd);
    defer resizeTrace("page-ahead-end", hwnd);
    self.pending_client = .{ .left = client.left, .top = client.top, .right = client.right, .bottom = client.bottom };
    defer self.pending_client = null;
    var grid = self.stackGrid() orelse return;
    defer grid.deinit();
    var it = tree.iterator();
    while (it.next()) |entry| {
        const view = entry.view;
        const v = view.viewer() orelse continue;
        if (pane_stash.isHidden(view)) continue;
        const id = pane_stack_grid.viewId(view);
        const p = grid.placement(id) orelse continue;
        if (p.is_tucked or self.stackSlideRect(id) != null) continue;
        const r = self.cardLeafRect(view, winRect(p.rect));
        v.preSizePage(r.right - r.left, r.bottom - r.top);
    }
    // `GHOZTTY_RESIZE_PAGEAHEAD_FLUSH` (film A/B only, T4019): wait one
    // compose before the frame changes, so the browser has that compose of
    // lead. Filmed 2026-12-02: left-grow bad 3/13/23 of 30 against 18-30
    // without it, but the step grew ~4 ms -> ~11 ms, so it is not the default.
    if (flush) {
        resizeTrace("page-ahead-flush", hwnd);
        _ = w32.DwmFlush();
    }
}

var page_predict_state: ?bool = null;

/// T4019's page prediction: after each left or top edge grow step, size the
/// viewers' pages to the step after it. On by default since the 2026-12-04
/// night films (ReleaseSafe, after T4075): left-grow 10/11/13/16 bad frames
/// of ~62 against 20-29 without it, the other three edge drags at parity, the
/// drag step ~4.0 ms against ~4.4 ms, and the settled frame exact. Between
/// steps the overshoot (one step, at most `page_predict_cap_px`) is clipped
/// at the page's right or bottom edge until the frame catches up.
/// `GHOZTTY_RESIZE_NOPAGEPREDICT=1` turns it off for an A/B. Read once.
fn pagePredictOn() bool {
    if (page_predict_state) |v| return v;
    const v = !std.process.hasNonEmptyEnvVarConstant("GHOZTTY_RESIZE_NOPAGEPREDICT");
    page_predict_state = v;
    return v;
}

/// The most one predicted step may run ahead of the host, in physical pixels.
const page_predict_cap_px: i32 = 64;

/// Right after a step's `WM_SIZE` (T4019): a left or top edge grow is most
/// likely to take the same step again, so the viewers' pages are sized to it
/// now. The browser then has the whole step period to draw that size, where
/// the `WM_WINDOWPOSCHANGING` pre-size gave it ~0.3 ms (filmed 2026-12-02: one
/// compose of lead took left-grow from 18-30 bad frames of 30 to 3-23). A
/// guess that misses costs nothing new: the next `WM_SIZE` sync places the
/// page exactly, and `ViewerPane.settleMove` drops a guess the drag never
/// reached. Any step that was not a left or top grow drops the guesses now.
fn predictViewerPages(self: *Window, hwnd: w32.HWND) void {
    if (!pagePredictOn() or !self.in_size_loop or pageAheadOff()) return;
    const step = self.page_grow_step orelse {
        self.dropViewerPagesAhead();
        return;
    };
    var cr: w32.RECT = undefined;
    if (w32.GetClientRect(hwnd, &cr) == 0) return;
    const next = resize_prelayout.predictedClient(
        .{ .left = cr.left, .top = cr.top, .right = cr.right, .bottom = cr.bottom },
        step,
        page_predict_cap_px,
    ) orelse return;
    resizeTrace("page-predict", hwnd);
    self.preSizeViewerPages(hwnd, next, false);
}

fn dropViewerPagesAhead(self: *Window) void {
    if (self.tab_count == 0) return;
    var it = self.tab_trees[self.active_tab].iterator();
    while (it.next()) |entry| if (entry.view.viewer()) |v| v.dropPageAhead();
}

var burst_state: ?bool = null;
var chrome_hold_state: ?bool = null;

/// T3968's chrome hold inside a burst: on unless
/// `GHOZTTY_RESIZE_BURST_CHROME_HOLD=0`, so a film can score the burst with
/// and without it. Read once.
fn chromeHoldOn() bool {
    if (chrome_hold_state) |v| return v;
    const v = if (std.process.getEnvVarOwned(std.heap.page_allocator, "GHOZTTY_RESIZE_BURST_CHROME_HOLD")) |s| blk: {
        defer std.heap.page_allocator.free(s);
        break :blk !chrome_comp.knobOff(s);
    } else |_| true;
    chrome_hold_state = v;
    return v;
}

var commit_at_frame_state: ?bool = null;
var grow_hold_state: ?bool = null;
var edge_grow_predict_state: ?bool = null;

/// `GHOZTTY_RESIZE_GROW_HOLD` (T4150): commit-at-frame holds a right or
/// bottom edge GROW to the frame change too, the T4083 shape, so a film can
/// score the grow both ways on one build. Off: a grow presents ahead. Read
/// once.
fn growHoldOn() bool {
    if (grow_hold_state) |v| return v;
    const v = std.process.hasNonEmptyEnvVarConstant("GHOZTTY_RESIZE_GROW_HOLD");
    grow_hold_state = v;
    return v;
}

/// T4150's right/bottom grow page prediction: on unless
/// `GHOZTTY_RESIZE_NOEDGEPREDICT`, so a film can score it both ways. Read once.
fn edgeGrowPredictOn() bool {
    if (edge_grow_predict_state) |v| return v;
    const v = !std.process.hasNonEmptyEnvVarConstant("GHOZTTY_RESIZE_NOEDGEPREDICT");
    edge_grow_predict_state = v;
    return v;
}

/// `GHOZTTY_RESIZE_COMMIT_AT_FRAME` (T3968): every edge step is laid out
/// ahead in `WM_WINDOWPOSCHANGING` (shrinks included) with the chrome's
/// commits held, and the hold is released on `WM_WINDOWPOSCHANGED`. Off until
/// a night film shows it beating the default. Read once.
fn commitAtFrame() bool {
    if (commit_at_frame_state) |v| return v;
    const v = std.process.hasNonEmptyEnvVarConstant("GHOZTTY_RESIZE_COMMIT_AT_FRAME");
    commit_at_frame_state = v;
    return v;
}

var grow_latch_state: ?bool = null;
var shrink_latch_state: ?bool = null;
var moved_latch_state: ?bool = null;
var opening_hold_state: ?bool = null;

/// The moved latch (T3968): a left or top edge step is laid out ahead and
/// held to the frame change too (the grow latch holds a grow, the shrink
/// latch a shrink), so its content reaches the screen with the moved frame
/// instead of a compose after it. On by default since the 2026-12-09 night
/// film (left-shrink 0 and 1 bad of 63 against 13-16, left-grow 3 against
/// 12-15); `GHOZTTY_RESIZE_MOVED_LATCH=0` turns it off for an A/B. Read once.
fn movedLatchOn() bool {
    if (moved_latch_state) |v| return v;
    const v = envSwitchOn("GHOZTTY_RESIZE_MOVED_LATCH");
    moved_latch_state = v;
    return v;
}

/// A default-on switch: on unless the variable is exactly "0".
pub fn envSwitchOn(comptime name: []const u8) bool {
    var buf: [8]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const raw = std.process.getEnvVarOwned(fba.allocator(), name) catch null;
    return if (raw) |r| !std.mem.eql(u8, r, "0") else true;
}

/// The shrink latch (T3968): an edge SHRINK is laid out ahead and held to the
/// frame change the way the grow latch holds a grow, and `growLatchGuard`
/// aims its release into the same band. On by default since the 2026-12-09
/// night film (right-shrink 0, 0, 0 and 1 bad of ~63 against 14 without it);
/// `GHOZTTY_RESIZE_SHRINK_LATCH=0` turns it off for an A/B. Read once.
fn shrinkLatchOn() bool {
    if (shrink_latch_state) |v| return v;
    const v = envSwitchOn("GHOZTTY_RESIZE_SHRINK_LATCH");
    shrink_latch_state = v;
    return v;
}

/// The grow latch (T4154): a right or bottom edge GROW is held to the frame
/// change (as `GHOZTTY_RESIZE_GROW_HOLD` does under commit-at-frame), and the
/// end of `WM_WINDOWPOSCHANGING` first waits until the release will land in
/// the band ahead of a compose where frame and page share it. On by default
/// since the 2026-12-09 night film (right-grow 2 and 4 bad of 62, all on the
/// drag's first steps, against 15 and 17 without it; right-shrink 14 against
/// 15); `GHOZTTY_RESIZE_GROW_LATCH=0` turns it off for an A/B. Read once.
fn growLatchOn() bool {
    if (grow_latch_state) |v| return v;
    var buf: [8]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const raw = std.process.getEnvVarOwned(fba.allocator(), "GHOZTTY_RESIZE_GROW_LATCH") catch null;
    const v = if (raw) |r| !std.mem.eql(u8, r, "0") else true;
    grow_latch_state = v;
    return v;
}

/// The end of a held grow's `WM_WINDOWPOSCHANGING` (T4154). Filmed
/// 2026-12-06: a grow presented before the frame change showed a step AHEAD
/// on 11 of 63 frames, and one held to `WM_WINDOWPOSCHANGED` a step BEHIND on
/// 13. Filmed 2026-12-09: every BEHIND frame had its release 6.1-8.3 ms ahead
/// of the compose that showed the new frame (early enough for the frame, too
/// late for the page), so the frame change waits here until the release -
/// now plus the span measured each step (`noteGrowLatchSpan`) - lands inside
/// `resize_burst.releaseWait`'s band. A no-op unless the step is held.
fn growLatchGuard(self: *Window, hwnd: w32.HWND) void {
    self.grow_latch_mark = 0;
    if (!self.frame_hold or !self.frame_hold_grow) return;
    var freq: i64 = 0;
    if (w32.QueryPerformanceFrequency(&freq) == 0 or freq <= 0) return;
    const f: u64 = @intCast(freq);
    var now: i64 = 0;
    _ = w32.QueryPerformanceCounter(&now);
    // T4229: a drag's first step is slower than the rest, so it guards its own.
    const span = resize_burst.guardSpan(
        self.grow_latch_span,
        self.grow_latch_steps == 0,
        @intCast(resize_burst.ticks(resize_burst.frame_span_first_us, f)),
        @intCast(resize_burst.ticks(resize_burst.frame_span_default_us, f)),
    );
    // Second film (2026-12-09): the frame and the page share a compose when
    // the release lands inside a band ahead of it, so aim the release there
    // (`resize_burst.releaseWait`) rather than only keeping a latch out of
    // the span.
    const wait = resize_burst.releaseWait(
        now,
        composeClock(),
        span,
        @intCast(resize_burst.ticks(resize_burst.release_ahead_min_us, f)),
        @intCast(resize_burst.ticks(resize_burst.release_ahead_max_us, f)),
        @intCast(resize_burst.ticks(resize_burst.release_ahead_aim_us, f)),
    );
    if (wait > 0) {
        resizeTrace("grow-latch-wait", hwnd);
        if (resizeTraceOn()) resize_trace.line("resize trace grow-latch-wait-us wait_us={d} span_us={d}", .{
            @divTrunc(wait * std.time.us_per_s, freq),
            @divTrunc(span * std.time.us_per_s, freq),
        });
        // Spin: bounded by one compose period, far finer than the timer
        // tick.
        const until = now + wait;
        while (true) {
            var t: i64 = 0;
            _ = w32.QueryPerformanceCounter(&t);
            if (t >= until) break;
            std.atomic.spinLoopHint();
        }
    }
    resizeTrace("grow-latch-go", hwnd);
    var mark: i64 = 0;
    _ = w32.QueryPerformanceCounter(&mark);
    self.grow_latch_mark = mark;
}

/// The opening hold (T4229): on a held grow's first `opening_steps` steps
/// the window frame reaches the screen one compose after the content
/// released with it (2026-12-16 night films: the terminal grown under the old
/// frame on f0000-f0005, with every release in the band), so this waits out
/// that compose and releases ahead of the one the frame takes. OFF by default
/// since the 2026-12-17 night films on an idle GPU: with it, right-grow and
/// right-shrink scored 8-9 bad of ~62 (f0000-f0010); without it, 1-2 (f0000,
/// the pre-drag frame). `GHOZTTY_RESIZE_OPENING_HOLD=1` turns it on for an
/// A/B. Read once.
fn openingHoldOn() bool {
    if (opening_hold_state) |v| return v;
    var buf: [8]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const raw = std.process.getEnvVarOwned(fba.allocator(), "GHOZTTY_RESIZE_OPENING_HOLD") catch null;
    const v = if (raw) |r| std.mem.eql(u8, r, "1") else false;
    opening_hold_state = v;
    return v;
}

/// `WM_WINDOWPOSCHANGED` on one of a held grow's opening steps (T4229): the
/// frame change has been issued and will miss the next compose, so hold the
/// release until it lands `release_ahead_aim_us` ahead of the compose after
/// it. The wait is moved out of the step's measured span (the mark moves with
/// it), so the guard's estimate stays the frame change's own.
fn openingHold(self: *Window, hwnd: w32.HWND) void {
    if (!self.frame_hold or !self.frame_hold_grow) return;
    if (self.grow_latch_steps >= resize_burst.opening_steps) return;
    if (!openingHoldOn()) return;
    var freq: i64 = 0;
    if (w32.QueryPerformanceFrequency(&freq) == 0 or freq <= 0) return;
    const f: u64 = @intCast(freq);
    var now: i64 = 0;
    _ = w32.QueryPerformanceCounter(&now);
    const wait = resize_burst.openingWait(
        now,
        composeClock(),
        @intCast(resize_burst.ticks(resize_burst.release_ahead_aim_us, f)),
    );
    if (wait <= 0) return;
    resizeTrace("opening-hold", hwnd);
    if (resizeTraceOn()) resize_trace.line("resize trace opening-hold-us wait_us={d} step={d}", .{
        @divTrunc(wait * std.time.us_per_s, freq),
        self.grow_latch_steps,
    });
    // Spin: at most two compose periods, on three steps of a drag.
    const until = now + wait;
    while (true) {
        var t: i64 = 0;
        _ = w32.QueryPerformanceCounter(&t);
        if (t >= until) break;
        std.atomic.spinLoopHint();
    }
    if (self.grow_latch_mark != 0) self.grow_latch_mark += wait;
}

/// After a held grow's release (T4154): fold the span from `growLatchGuard`'s
/// go to now into `grow_latch_span`, so the next step guards what this one
/// actually took.
fn noteGrowLatchSpan(self: *Window, hwnd: w32.HWND) void {
    const mark = self.grow_latch_mark;
    if (mark == 0) return;
    self.grow_latch_mark = 0;
    var freq: i64 = 0;
    if (w32.QueryPerformanceFrequency(&freq) == 0 or freq <= 0) return;
    const f: u64 = @intCast(freq);
    var now: i64 = 0;
    _ = w32.QueryPerformanceCounter(&now);
    resizeTrace("grow-latch-released", hwnd);
    self.grow_latch_span = resize_burst.foldStep(
        self.grow_latch_span,
        now - mark,
        self.grow_latch_steps == 0,
        @intCast(resize_burst.ticks(resize_burst.frame_span_min_us, f)),
        @intCast(resize_burst.ticks(resize_burst.frame_span_max_us, f)),
    );
    // The step just measured, counted from 0, so the trace's `step=0` is the
    // drag's first.
    defer self.grow_latch_steps +|= 1;
    if (resizeTraceOn()) resize_trace.line("resize trace grow-latch-span sample_us={d} est_us={d} step={d}", .{
        @divTrunc((now - mark) * std.time.us_per_s, freq),
        @divTrunc(self.grow_latch_span * std.time.us_per_s, freq),
        self.grow_latch_steps,
    });
}

/// Commit what `prelayoutForPos` held for the frame change (T3968). A no-op
/// when nothing is held, so every way out of a step may call it.
pub fn releaseFrameHold(self: *Window, hwnd: w32.HWND) void {
    if (!self.frame_hold) return;
    self.frame_hold = false;
    gripStamp("release");
    defer self.noteGrowLatchSpan(hwnd);
    // T4332: the drag thread `holdDividerFrame` locked out goes on after the
    // held commit below, never before it.
    const ht = self.frame_hold_thread;
    self.frame_hold_thread = null;
    defer if (ht) |t| t.release();
    // T3973's `desk` order: the desk the pass painted commits, and DWM has
    // taken it, before any card moves - so no compose can show the moved
    // cards over the old desk. The moves below then land on the new desk.
    if (self.frame_hold_desk_first) {
        self.frame_hold_desk_first = false;
        if (self.chrome_host) |*host| {
            resizeTrace("frame-commit-first", hwnd);
            host.releaseHold() catch self.deskVisualFailed();
            host.waitCommit();
            resizeTrace("frame-commit-taken", hwnd);
        }
    }
    // T3973: the terminal cards this hold moved resize at `applyFrameMoves`,
    // outside the pass's frame-wait batch. One is opened for them here and
    // closed after the chrome commit, so their wait for a frame at the new
    // size never stands between the moves and the desk commit (and never
    // waits pane by pane).
    const cards = self.frame_defer_cards and self.frame_moves_len > 0;
    if (cards) self.beginFrameWaitBatch();
    defer if (cards) self.endFrameWaitBatch();
    // T3973's `split` order: no card window is ever outside its visual.
    if (self.frame_hold_split) {
        self.frame_hold_split = false;
        if (cards and self.releaseSplitMoves(hwnd)) return;
    }
    // T4083: the viewer hosts move first, and the desk they uncover is
    // painted into the still-held chrome, so all of it commits below at once.
    if (self.frame_moves_len > 0) {
        resizeTrace("frame-moves", hwnd);
        gripStamp("moves");
        const redraw = self.applyFrameMoves();
        gripStamp("moved");
        resizeTrace("frame-moves-placed", hwnd);
        // The regions the pass left for these moves (T2516), cut now that the
        // hosts are where they were cut for - before the desk paint below,
        // which clips to them.
        if (self.frame_region_owed) {
            self.frame_region_owed = false;
            self.cutCardRegions();
        }
        // Only a redrawing move left anything invalid (measured: a whole
        // `RDW_UPDATENOW` desk paint here cost ~2.1 ms of each viewer step).
        // T4093: only the desk's own paint belongs in the held commit. Without
        // `RDW_NOCHILDREN` the update ran on into the moved children's paints
        // too - ~1.3 ms of the 2.1 after the desk's `WM_PAINT` had returned -
        // which reach the screen through their own queued `WM_PAINT`, as they
        // did when the move was not held at all.
        if (redraw) {
            _ = w32.RedrawWindow(hwnd, null, null, w32.RDW_UPDATENOW | w32.RDW_NOCHILDREN);
            resizeTrace("frame-moves-painted", hwnd);
            gripStamp("painted");
        }
    }
    // Then the panes' held frames swap, in step with the chrome commit.
    const n = self.burst_len;
    self.burst_len = 0;
    if (n > 0) {
        resizeTrace("frame-swaps", hwnd);
        for (self.burst_panes[0..n]) |s| s.releaseSwapHold();
    }
    const h = if (self.chrome_host) |*host| host else return;
    resizeTrace("frame-commit", hwnd);
    gripStamp("commit");
    h.releaseHold() catch self.deskVisualFailed();
    gripStamp("committed");
}

/// `releaseFrameHold` in T3973's `split` order (`grip_frame_hold.zig` says
/// why). The desk target composes under the pane child windows and the card
/// target over them, so a card window outside its visual shows its own GDI
/// erase there, and a window move reaches the screen a compose before the
/// composition commit (t3973l frame 279: the growing card's erase strip over
/// the old bar, its text unmoved). So: (1) the moves that only shrink a
/// window, each still under its old visual; (2) the growing cards' visuals
/// placed at their new rects, in the held commit with the desk; (3) that
/// commit, waited until DWM has it; (4) the growing windows moved into
/// visuals that already cover them. False, with nothing done, when no held
/// move grows a card on the tree path - the `moves` order then runs.
fn releaseSplitMoves(self: *Window, hwnd: w32.HWND) bool {
    const host = if (self.chrome_host) |*h| h else return false;
    const n = self.frame_moves_len;
    var shrink: [MAX_FRAME_WAITS]FrameMove = undefined;
    var grow: [MAX_FRAME_WAITS]FrameMove = undefined;
    var grow_s: [MAX_FRAME_WAITS]*Surface = undefined;
    var sn: usize = 0;
    var gn: usize = 0;
    for (self.frame_moves[0..n]) |m| {
        if (self.splitGrowingCard(hwnd, m)) |s| {
            grow[gn] = m;
            grow_s[gn] = s;
            gn += 1;
        } else {
            shrink[sn] = m;
            sn += 1;
        }
    }
    if (gn == 0) return false;
    gripStamp("split-shrinks");
    const redraw = moveBatch(shrink[0..sn]);
    // Only the growing moves stay held, so the region cut plans them at the
    // rects they are about to take.
    @memcpy(self.frame_moves[0..gn], grow[0..gn]);
    self.frame_moves_len = gn;
    if (self.frame_region_owed) {
        self.frame_region_owed = false;
        self.cutCardRegions();
    }
    for (grow[0..gn], grow_s[0..gn]) |m, s| s.setTreeGlideAt(.{ .left = m.x, .top = m.y, .right = m.x + m.cx, .bottom = m.y + m.cy });
    if (redraw) _ = w32.RedrawWindow(hwnd, null, null, w32.RDW_UPDATENOW | w32.RDW_NOCHILDREN);
    const bn = self.burst_len;
    self.burst_len = 0;
    for (self.burst_panes[0..bn]) |s| s.releaseSwapHold();
    resizeTrace("frame-commit", hwnd);
    gripStamp("split-commit");
    host.releaseHold() catch self.deskVisualFailed();
    host.waitCommit();
    gripStamp("split-taken");
    // The visuals are where the windows are going: the windows follow, and
    // each visual is placed over its window again (the same rect).
    for (grow_s[0..gn]) |s| s.tree_glide_at = null;
    self.frame_moves_len = 0;
    _ = moveBatch(grow[0..gn]);
    for (grow_s[0..gn]) |s| if (s.tree_visual != null) s.syncTreeVisual();
    gripStamp("split-grown");
    return true;
}

/// The terminal card a held move grows out of its window's current rect,
/// when the card presents on the window's tree (`split` can only cover a
/// window with its own visual); null for everything else.
fn splitGrowingCard(self: *Window, parent: w32.HWND, m: FrameMove) ?*Surface {
    if (self.tab_count == 0) return null;
    var it = self.tab_trees[self.active_tab].iterator();
    const s = while (it.next()) |entry| {
        const sf = entry.view.surface() orelse continue;
        if (sf.hwnd == m.hwnd) break sf;
    } else return null;
    if (s.tree_visual == null or s.tree_glide_decl != null or s.tree_glide_at != null) return null;
    const cur = childClientRect(parent, m.hwnd) orelse return null;
    return if (grip_frame_hold.growsOutOf(
        .{ .left = cur.left, .top = cur.top, .right = cur.right, .bottom = cur.bottom },
        .{ .left = m.x, .top = m.y, .right = m.x + m.cx, .bottom = m.y + m.cy },
    )) s else null;
}

/// One QPC stamp of `releaseFrameHold`'s steps in the stack trace (T3973).
fn gripStamp(comptime what: []const u8) void {
    if (!stackTraceOn()) return;
    var qpc: i64 = 0;
    _ = w32.QueryPerformanceCounter(&qpc);
    stackTrace("stack trace hold " ++ what ++ " qpc={d}", .{qpc});
}

/// Commit what the burst pre-layout held back on the chrome host (T3968).
/// Idempotent: a no-op once released or when nothing was held.
fn releaseChromeHold(self: *Window, hwnd: w32.HWND) void {
    const h = if (self.chrome_host) |*host| host else return;
    if (!h.hold) return;
    resizeTrace("burst-chrome-release", hwnd);
    h.releaseHold() catch self.deskVisualFailed();
}

/// `GHOZTTY_RESIZE_BURST` (T2666): hold each pane's new-size frame in an edge
/// drag's pre-layout and release them together at the end of
/// `WM_WINDOWPOSCHANGING`, clear of DWM's latch. Off until a film shows it
/// beating the baseline. Read once.
fn burstOn() bool {
    if (burst_state) |v| return v;
    const v = std.process.hasNonEmptyEnvVarConstant("GHOZTTY_RESIZE_BURST");
    burst_state = v;
    return v;
}

/// `Surface.handleResize` inside a burst pre-layout (T2666): hold this pane's
/// frame at the size the pass is about to wait for. False when the pane
/// cannot hold (no event, or the list is full); it then swaps as before.
pub fn burstHold(self: *Window, surface: *Surface, size: u64) bool {
    if (!self.burst_active) return false;
    for (self.burst_panes[0..self.burst_len]) |s| if (s == surface) return surface.armSwapHold(size);
    if (self.burst_len >= MAX_FRAME_WAITS) return false;
    if (!surface.armSwapHold(size)) return false;
    self.burst_panes[self.burst_len] = surface;
    self.burst_len += 1;
    return true;
}

/// The compose clock as DWM last reported it (T2666): the target time of the
/// last completed compose and the period, in QPC ticks. Null where
/// `DCompositionGetStatistics` is missing (before Windows 11) or answers
/// nothing - the burst then goes without a latch step.
fn composeClock() ?resize_burst.Clock {
    const S = struct {
        const FrameStats = extern struct { start: u64, target: u64, period: u64 };
        const GetIdFn = *const fn (u32, *u64) callconv(.winapi) i32;
        const GetStatsFn = *const fn (u64, *FrameStats, u32, ?*anyopaque, ?*u32) callconv(.winapi) i32;
        var loaded = false;
        var get_id: ?GetIdFn = null;
        var get_stats: ?GetStatsFn = null;
    };
    if (!S.loaded) {
        S.loaded = true;
        if (w32.LoadLibraryExW(
            std.unicode.utf8ToUtf16LeStringLiteral("dcomp.dll"),
            null,
            w32.LOAD_LIBRARY_SEARCH_SYSTEM32,
        )) |lib| {
            if (w32.GetProcAddress(lib, "DCompositionGetFrameId")) |p| S.get_id = @ptrCast(p);
            if (w32.GetProcAddress(lib, "DCompositionGetStatistics")) |p| S.get_stats = @ptrCast(p);
        }
    }
    const get_id = S.get_id orelse return null;
    const get_stats = S.get_stats orelse return null;
    var id: u64 = 0;
    // COMPOSITION_FRAME_ID_COMPLETED: the last frame DWM finished composing.
    if (get_id(2, &id) < 0 or id == 0) return null;
    var st: S.FrameStats = undefined;
    if (get_stats(id, &st, 0, null, null) < 0 or st.period == 0) return null;
    return .{ .target = @intCast(st.target), .period = @intCast(st.period) };
}

/// The end of a burst pre-layout (T2666): every held pane has drawn its
/// new-size frame. Step past a latch that would split the burst, paint what
/// the pass left invalid (the viewer's bar among it) so it goes up with the
/// panes rather than after the compose, then release every held swap and
/// give them a moment to go through - all right before `SetWindowPos`
/// changes the frame.
fn releaseBurst(self: *Window, hwnd: w32.HWND) void {
    self.burst_active = false;
    const n = self.burst_len;
    self.burst_len = 0;
    if (n == 0) return;
    // Gather: under T2623's held grid nothing in the pass waited for a frame,
    // so each armed pane's renderer may still be drawing its new-size frame.
    // Wait - bounded - until every one is sitting in its hold, so the release
    // below has something to release. A pane that does not make it swaps on
    // its own when its frame lands (the hold is cleared by then).
    var ready: [MAX_FRAME_WAITS]bool = undefined;
    {
        var gather = std.time.Timer.start() catch null;
        while (true) {
            var all = true;
            for (self.burst_panes[0..n], 0..) |s, i| {
                ready[i] = s.burstGathered();
                if (!ready[i]) all = false;
            }
            if (all) {
                resizeTrace("burst-gathered", hwnd);
                break;
            }
            const t = if (gather) |*g| g.read() / std.time.ns_per_us else resize_burst.gather_us;
            if (t >= resize_burst.gather_us) {
                resizeTrace("burst-gather-timeout", hwnd);
                break;
            }
            std.atomic.spinLoopHint();
        }
    }
    var freq: i64 = 0;
    _ = w32.QueryPerformanceFrequency(&freq);
    if (freq > 0) {
        const f: u64 = @intCast(freq);
        var now: i64 = 0;
        _ = w32.QueryPerformanceCounter(&now);
        const wait = resize_burst.latchWait(
            now,
            composeClock(),
            @intCast(resize_burst.ticks(resize_burst.latch_lead_us, f)),
            @intCast(resize_burst.ticks(resize_burst.burst_span_us, f)),
            @intCast(resize_burst.ticks(resize_burst.latch_margin_us, f)),
        );
        if (wait > 0) {
            resizeTrace("burst-latch-wait", hwnd);
            // Spin, not Sleep: the wait is under two milliseconds and the
            // timer tick is far coarser than that.
            const until = now + wait;
            while (true) {
                var t: i64 = 0;
                _ = w32.QueryPerformanceCounter(&t);
                if (t >= until) break;
                std.atomic.spinLoopHint();
            }
        }
    }
    resizeTrace("burst-paint", hwnd);
    if (resizeTraceOn()) {
        // What the paint below is for (T2711).
        var ur: w32.RECT = undefined;
        if (w32.GetUpdateRect(hwnd, &ur, 0) != 0)
            resize_trace.line("resize trace burst-invalid l={d} t={d} r={d} b={d}", .{ ur.left, ur.top, ur.right, ur.bottom })
        else
            resize_trace.line("resize trace burst-invalid none", .{});
    }
    // The window's own invalid area, then each viewer's bar - by name, not
    // `RDW_ALLCHILDREN`: that walks into the WebView2 host's cross-process
    // children and cost ~7 ms a step in the off-desktop viewer drag.
    const sheet_before = ViewerPane.glass_cost;
    _ = w32.RedrawWindow(hwnd, null, null, w32.RDW_UPDATENOW);
    resizeTrace("burst-window-painted", hwnd);
    if (resizeTraceOn()) {
        const sheet_after = ViewerPane.glass_cost;
        // `render_us` is the pixels alone (T2702); the rest of `us` is the
        // buffer and the blit.
        resize_trace.line("resize trace burst-sheet paints={d} px={d} us={d} render_us={d}", .{
            sheet_after.paints -| sheet_before.paints,
            sheet_after.pixels -| sheet_before.pixels,
            (sheet_after.ns -| sheet_before.ns) / 1000,
            (sheet_after.render_ns -| sheet_before.render_ns) / 1000,
        });
    }
    // The bars' share of this paint, split (T2695): the pass's own
    // `resize trace viewer` line was logged before this paint ran.
    const nav_before = ViewerNavBar.place_cost;
    if (self.tab_count > 0) {
        var it = self.tab_trees[self.active_tab].iterator();
        while (it.next()) |entry| {
            const v = entry.view.viewer() orelse continue;
            // A drag-hidden bar's band is the host's to paint (T2767).
            if (v.nav) |nav| _ = w32.UpdateWindow(if (nav.deferred) (v.hwnd orelse nav.hwnd) else nav.hwnd);
        }
    }
    if (resizeTraceOn()) {
        const nav_after = ViewerNavBar.place_cost;
        resize_trace.line("resize trace burst-nav paints={d} glass_us={d} rest_us={d}", .{
            nav_after.paints -| nav_before.paints,
            (nav_after.glass_ns -| nav_before.glass_ns) / 1000,
            (nav_after.buttons_ns -| nav_before.buttons_ns) / 1000,
        });
    }
    var seqs: [MAX_FRAME_WAITS]u32 = undefined;
    for (self.burst_panes[0..n], 0..) |s, i| seqs[i] = s.swap_seq.load(.acquire);
    // The chrome the pass and the paint above painted goes up with the
    // swaps, clear of the latch the wait above stepped past (T3968).
    self.releaseChromeHold(hwnd);
    resizeTrace("burst-release", hwnd);
    for (self.burst_panes[0..n]) |s| s.releaseSwapHold();
    // Only a pane that had a held frame waiting moves its count; one whose
    // frame never came is not waited for at all.
    var settle = std.time.Timer.start() catch null;
    while (settle) |*t| {
        var pending = false;
        for (self.burst_panes[0..n], 0..) |s, i| {
            if (ready[i] and s.swap_seq.load(.acquire) == seqs[i]) pending = true;
        }
        if (!pending or t.read() / std.time.ns_per_us >= resize_burst.settle_us) break;
        std.atomic.spinLoopHint();
    }
    resizeTrace("burst-settled", hwnd);
}

/// `WM_SIZE` after a pre-layout at exactly the client rect that landed
/// (T2603): the panes, cuts and popups are already where this size puts them,
/// and the origin did not move, so only the desk is left to paint - over the
/// strip the old frame clipped when the pre-layout painted it. The whole
/// second pass used to cost 2.5-3 ms of a ~16 ms growing step.
fn finishPrelaidSize(self: *Window, hwnd: w32.HWND) bool {
    const laid = self.prelayout_laid orelse return false;
    const under = self.prelayout_under;
    self.prelayout_laid = null;
    self.prelayout_under = null;
    if (prelaidFullPass()) return false;
    var cr: w32.RECT = undefined;
    if (w32.GetClientRect(hwnd, &cr) == 0) return false;
    if (resize_prelayout.sizePassNeeded(laid, .{ .left = cr.left, .top = cr.top, .right = cr.right, .bottom = cr.bottom })) return false;
    // A shrink (T2711): the pre-layout's paint covered the whole new client,
    // so the desk is current; only the validation is left, for T2448's
    // reason. `GHOZTTY_RESIZE_PRELAID_FULL` keeps the old paint as the A/B.
    if (!resize_prelayout.deskPaintNeeded(laid, under)) {
        resizeTrace("prelaid-skip", hwnd);
        if (self.movedBandsRect()) |done| _ = w32.ValidateRect(hwnd, &done);
        return true;
    }
    resizeTrace("prelaid-paint", hwnd);
    var paint_timer = if (self.drag_perf_on) std.time.Timer.start() catch null else null;
    if (w32.GetDC(hwnd)) |dc| {
        self.paintAlphaCorrect(dc, paintMovedBands);
        _ = w32.ReleaseDC(hwnd, dc);
        if (self.movedBandsRect()) |done| _ = w32.ValidateRect(hwnd, &done);
    }
    if (paint_timer) |*t| self.frame_paint_us +|= t.read() / std.time.ns_per_us;
    resizeTrace("prelaid-painted", hwnd);
    return true;
}

var prelaid_full_state: ?bool = null;

/// `GHOZTTY_RESIZE_PRELAID_FULL`: the `WM_SIZE` after a pre-layout runs its
/// whole pass again, as before T2603 - the A/B control.
fn prelaidFullPass() bool {
    if (prelaid_full_state) |v| return v;
    const v = std.process.hasNonEmptyEnvVarConstant("GHOZTTY_RESIZE_PRELAID_FULL");
    prelaid_full_state = v;
    return v;
}

/// `WM_WINDOWPOSCHANGING` inside a size loop (T2603): a step of an edge drag
/// begins - its clock starts before T2578's pre-layout runs.
fn edgeStepBegin(self: *Window, wp: *const w32.WINDOWPOS) void {
    if (!self.drag_perf_on or !self.in_size_loop or self.edge_step != null) return;
    if (wp.flags & resize_prelayout.swp_nosize != 0) return;
    self.edge_prelayout_us = 0;
    self.edge_step = std.time.Timer.start() catch null;
}

/// The end of a step's `WM_SIZE` (T2603): the step is one drag tick.
fn edgeStepEnd(self: *Window, size_us: u64) void {
    var t = self.edge_step orelse return;
    self.edge_step = null;
    const pre = self.edge_prelayout_us;
    if (pre > 0) self.edge_stats.prelayouts +|= 1;
    self.edge_stats.prelayout_us +|= pre;
    self.edge_stats.size_us +|= size_us;
    self.recordDragTick(t.read() / std.time.ns_per_us);
}

/// `WM_EXITSIZEMOVE` (T2603): what the edge drag cost, in the divider drag's
/// line plus one of its own saying how a step split between T2578's
/// pre-layout and the `WM_SIZE` pass.
/// The desk's canvas goes - an edge drag ended, or a size burst went quiet -
/// and the desk is laid out for the window again on the next paint (T2577).
/// A canvas that already matches the window owes nothing.
fn dropDeskCanvas(self: *Window, hwnd: w32.HWND) void {
    const canvas = self.pane_desk.live;
    self.pane_desk.liveResize(false);
    if (canvas) |c| if (self.paneStyle() == .elevated) {
        const area = self.deskRect();
        if (c[0] != area.right - area.left or c[1] != area.bottom - area.top)
            _ = w32.InvalidateRect(hwnd, &area, 0);
    };
}

/// A `WM_SIZE` (T2986): a second size change close behind the first, outside
/// the modal size loop, arms the edge drag's desk canvas for the burst, and
/// every change re-arms the quiet timer that drops it (`size_burst`).
fn noteSizeStep(self: *Window, hwnd: w32.HWND) void {
    var cr: w32.RECT = undefined;
    if (w32.GetClientRect(hwnd, &cr) == 0) return;
    const now: i64 = @intCast(w32.GetTickCount64());
    switch (self.desk_burst.step(now, cr.right - cr.left, cr.bottom - cr.top, self.in_size_loop)) {
        .none => return,
        .arm => {
            self.desk_burst.gen_at_arm = self.pane_desk.desk_gen;
            self.pane_desk.liveResize(true);
        },
        .extend => {},
    }
    if (w32.SetTimer(hwnd, SIZE_BURST_TIMER_ID, size_burst.quiet_ms, null) == 0) {
        // No timer, no settle: never leave the canvas up without one.
        _ = self.desk_burst.settle();
        self.dropDeskCanvas(hwnd);
    }
}

/// `WM_TIMER` for `SIZE_BURST_TIMER_ID` (T2986): the burst went quiet.
fn settleSizeBurst(self: *Window, hwnd: w32.HWND) void {
    _ = w32.KillTimer(hwnd, SIZE_BURST_TIMER_ID);
    const steps = self.desk_burst.steps;
    if (!self.desk_burst.settle() or self.in_size_loop) return;
    const renders = self.pane_desk.desk_gen -% self.desk_burst.gen_at_arm;
    self.dropDeskCanvas(hwnd);
    if (!self.drag_perf_on) return;
    // Paint the settle now, so the report can say what it laid out.
    _ = w32.UpdateWindow(hwnd);
    const area = self.deskRect();
    const d = self.pane_desk.desk;
    log.info("size burst steps={d} desk_renders={d} settled_desk={d}x{d} area={d}x{d}", .{
        steps,
        renders,
        if (d) |x| x.w else 0,
        if (d) |x| x.h else 0,
        area.right - area.left,
        area.bottom - area.top,
    });
}

fn edgeDragEnded(self: *Window) void {
    self.edge_step = null;
    const e = self.edge_stats;
    self.edge_stats = .{};
    const ticks: u64 = self.drag_stats.ticks;
    // What the drag cost the sidebar's card (T2995): repaints of its
    // material, and new sections - which a drag the column does not outgrow
    // must not make.
    const card_allocs: u32, const card_paints: u32 = if (self.sidebar) |sb|
        .{ sb.card.allocs -% e.card_allocs0, sb.card.paints -% e.card_paints0 }
    else
        .{ 0, 0 };
    if (self.drag_perf_on and ticks > 0) log.info(
        "window drag steps={d} prelayouts={d} mean_prelayout_us={d} mean_size_us={d} mean_us={d} fps={d} sidebar_card_allocs={d} sidebar_card_paints={d}",
        .{
            ticks,
            e.prelayouts,
            e.prelayout_us / ticks,
            e.size_us / ticks,
            self.drag_stats.meanUs(),
            self.drag_stats.fps(),
            card_allocs,
            card_paints,
        },
    );
    self.reportDragCost("window");
}

/// Persist the window's outer size + maximized flag as the placement
/// memory for future windows (T85). When maximized, the RESTORED size is
/// stored (WINDOWPLACEMENT.rcNormalPosition, Windows convention) so a
/// later un-maximized window opens at the last real user size.
fn savePlacement(self: *Window, maximized: bool) void {
    if (self.is_quick_terminal) return;
    const hwnd = self.hwnd orelse return;

    var w: i32 = 0;
    var h: i32 = 0;
    if (maximized) {
        var wp: w32.WINDOWPLACEMENT = undefined;
        wp.length = @sizeOf(w32.WINDOWPLACEMENT);
        if (w32.GetWindowPlacement(hwnd, &wp) == 0) return;
        w = wp.rcNormalPosition.right - wp.rcNormalPosition.left;
        h = wp.rcNormalPosition.bottom - wp.rcNormalPosition.top;
    } else {
        var r: w32.RECT = .{ .left = 0, .top = 0, .right = 0, .bottom = 0 };
        if (w32.GetWindowRect(hwnd, &r) == 0) return;
        w = r.right - r.left;
        h = r.bottom - r.top;
    }
    if (w < window_memory.MIN_DIM or h < window_memory.MIN_DIM) return;
    if (w > window_memory.MAX_DIM or h > window_memory.MAX_DIM) return;

    // T220: two stores record window geometry — the placement memory (one
    // global "last user-chosen size", read by NEW windows) and the
    // session-layout manifest (a per-window frame, replayed by restore).
    // The manifest is authoritative for a RESTORED window's frame, so it
    // must never be staler than the placement memory: a debounced write
    // here (the old `markLayoutDirty`) left a 250ms window in which a
    // crash/kill stranded the manifest — and the agent's layout blobs — at
    // the pre-resize frame, and the relaunch "forgot" the resize even
    // though the placement file already knew it. User geometry gestures
    // are already coalesced to their end (drag end, maximize/restore
    // transition), so both stores are written in the same breath: manifest
    // FIRST, placement second — a crash between the two writes then leaves
    // only the store restore does not read stale.
    // T412: `.reuse` — a drag moved the FRAME, not the content, and this call
    // is synchronous on the UI thread at the end of every gesture. Re-dumping
    // eight busy panes' screens here measured 991 ms, which is the drag
    // visibly sticking when the user lets go.
    if (self.app.config.@"session-persistence") self.app.syncSessionLayout(.reuse);
    const dpi = w32.GetDpiForWindow(hwnd);
    window_memory.save(self.app.core_app.alloc, .{
        .width = w,
        .height = h,
        .maximized = maximized,
        // T1971: the scale these pixels mean, so the next window converts.
        .dpi = if (dpi >= window_memory.MIN_DPI and dpi <= window_memory.MAX_DPI) dpi else null,
    });
}

/// The DPI a new top-level window will open at (T1971): the monitor of the
/// window it cascades from when there is one, else the primary monitor - which
/// is where `CW_USEDEFAULT` puts it - read as it is NOW. `GetDpiForSystem` is
/// only the last resort: for a per-monitor-aware process it is the scale at
/// sign-in, which a Remote Desktop reconnect at another scale leaves stale.
fn creationDpi(app: *const App) u32 {
    if (app.windows.items.len > 0) {
        if (app.windows.items[app.windows.items.len - 1].hwnd) |ph| {
            const d = w32.GetDpiForWindow(ph);
            if (d != 0) return d;
        }
    }
    if (w32.MonitorFromPoint(.{ .x = 0, .y = 0 }, w32.MONITOR_DEFAULTTOPRIMARY)) |mon| {
        var dx: u32 = 0;
        var dy: u32 = 0;
        if (w32.GetDpiForMonitor(mon, w32.MDT_EFFECTIVE_DPI, &dx, &dy) == 0 and dx != 0) return dx;
    }
    const sys = w32.GetDpiForSystem();
    return if (sys != 0) sys else window_placement.BASE_DPI;
}

/// Show the transient "columns × rows" overlay during a resize, honoring
/// the resize-overlay / -position / -duration config. Auto-hides via a
/// timer that each subsequent resize re-arms.
fn showResizeOverlay(self: *Window) void {
    switch (self.app.config.@"resize-overlay") {
        .never => return,
        .@"after-first" => if (!self.resize_seen_first) {
            // Suppress for the initial layout pass at window creation.
            self.resize_seen_first = true;
            return;
        },
        .always => {},
    }
    self.resize_seen_first = true;
    const hwnd = self.hwnd orelse return;

    // Grid dimensions from the active surface.
    const surface = self.getActiveSurface() orelse return;
    if (!surface.core_surface_ready) return;
    const grid = surface.core_surface.size.grid();

    var buf8: [32]u8 = undefined;
    const text8 = std.fmt.bufPrint(&buf8, "{d} \u{00D7} {d}", .{
        grid.columns,
        grid.rows,
    }) catch return;
    var buf16: [32]u16 = undefined;
    const len16 = std.unicode.utf8ToUtf16Le(&buf16, text8) catch return;
    buf16[len16] = 0;

    if (self.resize_overlay_hwnd == null) {
        self.resize_overlay_hwnd = w32.CreateWindowExW(
            w32.WS_EX_TOOLWINDOW | w32.WS_EX_NOACTIVATE,
            std.unicode.utf8ToUtf16LeStringLiteral("STATIC"),
            std.unicode.utf8ToUtf16LeStringLiteral(""),
            w32.WS_POPUP | w32.WS_BORDER | w32.SS_CENTER | w32.SS_CENTERIMAGE,
            0,
            0,
            10,
            10,
            hwnd,
            null,
            self.app.hinstance,
            null,
        );
        if (self.resize_overlay_hwnd) |h| {
            if (self.tab_font) |f| {
                _ = w32.SendMessageW(h, w32.WM_SETFONT, @intFromPtr(f), 1);
            }
        }
    }
    const overlay = self.resize_overlay_hwnd orelse return;
    _ = w32.SetWindowTextW(overlay, @ptrCast(&buf16));

    // Position within the client area per resize-overlay-position.
    const s = self.scale;
    const ow: i32 = @intFromFloat(@round(110.0 * s));
    const oh: i32 = @intFromFloat(@round(34.0 * s));
    const margin: i32 = @intFromFloat(@round(16.0 * s));
    var client: w32.RECT = .{ .left = 0, .top = 0, .right = 0, .bottom = 0 };
    _ = w32.GetClientRect(hwnd, &client);
    const cw = client.right - client.left;
    const ch = client.bottom - client.top;
    const cx = @divTrunc(cw - ow, 2);
    const cy = @divTrunc(ch - oh, 2);
    var pt: w32.POINT = switch (self.app.config.@"resize-overlay-position") {
        .center => .{ .x = cx, .y = cy },
        .@"top-left" => .{ .x = margin, .y = margin },
        .@"top-center" => .{ .x = cx, .y = margin },
        .@"top-right" => .{ .x = cw - ow - margin, .y = margin },
        .@"bottom-left" => .{ .x = margin, .y = ch - oh - margin },
        .@"bottom-center" => .{ .x = cx, .y = ch - oh - margin },
        .@"bottom-right" => .{ .x = cw - ow - margin, .y = ch - oh - margin },
    };
    _ = w32.ClientToScreen(hwnd, &pt);
    _ = w32.SetWindowPos(overlay, null, pt.x, pt.y, ow, oh, w32.SWP_NOACTIVATE | w32.SWP_NOZORDER);
    // Every reposition re-checks the z-order instead of leaving it to
    // whatever last touched it (T142).
    w32.healOverlayZOrder(overlay, hwnd);
    _ = w32.ShowWindow(overlay, w32.SW_SHOWNOACTIVATE);

    // (Re-)arm the auto-hide timer. asMilliseconds saturates, so huge
    // configured durations don't overflow the u32 SetTimer argument.
    const dur_ms: u32 = @max(1, self.app.config.@"resize-overlay-duration".asMilliseconds());
    _ = w32.SetTimer(hwnd, RESIZE_OVERLAY_TIMER_ID, dur_ms, null);
}

/// Handle a left-button click in the tab bar region.
/// Dispatches to addTab, closeTab, or selectTabIndex depending on hit position.
fn handleTabBarClick(self: *Window, x: i16, y: i16) void {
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
fn handleTabBarMouseMove(self: *Window, x: i16, y: i16) void {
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
const TAB_CTX_CLOSE: usize = 9001;
const TAB_CTX_CLOSE_OTHERS: usize = 9002;
const TAB_CTX_CLOSE_RIGHT: usize = 9003;
const TAB_CTX_NEW_TAB: usize = 9004;
// Tab-color submenu (T72): one id per TabColor, in enum order.
const TAB_CTX_COLOR_BASE: usize = 9100;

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
fn performMenuCommand(self: *Window, id: commands.Id) void {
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
fn menuBarState(self: *Window) menu_bar.State {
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
fn buildMenuNodes(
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
fn menuItemLabel(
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
fn appendNewTabShellRows(self: *Window, menu: w32.HMENU, shells: []const settings_controls.ShellEntry) void {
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
fn openNewTabShellMenu(self: *Window) void {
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
fn handleTabBarRightClick(self: *Window, x: i16, y: i16) void {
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
fn buildTabColorMenu(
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
fn makeSwatchBitmap(self: *Window, c: tab_color.TabColor) ?w32.HANDLE {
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

/// Handle WM_MOUSELEAVE: reset all hover state and repaint.
fn handleTabBarMouseLeave(self: *Window) void {
    self.tracking_mouse = false;
    // Only a TAB tip: the pointer leaving the strip for the caption band posts
    // this leave in the same breath as the band's first WM_NCMOUSEMOVE, and in
    // either order — an unconditional hide here cancelled a pill tip the band
    // had just armed (T1417).
    self.tipHideFor(.tab);
    // T737: the pointer is off the window (or on a pane's child window), so
    // the strip is free to take any width its titles grew to want. This
    // repaints on the transition, which is where a deferred grow lands.
    self.setPointerInStrip(false);
    if (self.hover_tab != -1 or self.hover_new_tab or self.hover_new_tab_menu or self.hover_menu_btn) {
        self.hover_tab = -1;
        self.hover_close = false;
        self.hover_new_tab = false;
        self.hover_new_tab_menu = false;
        self.hover_menu_btn = false;
        self.invalidateTabBar();
    }
}

// --- The tab cwd tooltip (T447) --------------------------------------------
//
// Hovering a tab answers "which folder is this one in": a native track-mode
// tooltip under the tab shows the focused pane's working directory (or a
// viewer pane's current location), home-abbreviated to `~` and
// middle-elided — the Windows-native translation of the Mac titlebar proxy
// icon. Text derivation is pure (`tab_tooltip.zig`, none-lane tested); this
// block is only the control plumbing: a delay timer armed by the strip's
// existing hover tracking, and a comctl32 tooltip the system draws itself
// (design system: a native tooltip inherits the OS styling and is left
// alone, not owner-drawn).

/// The tooltip text for tab `idx`'s focused pane, written into `out`, or
/// null when the pane has nothing to say — a terminal whose pwd was never
/// reported, a viewer with no location. No tooltip is the honest answer
/// there, the way an empty pane reads as an answer, not an error (T181).
fn tabTipTextFor(self: *Window, idx: usize, out: []u8) ?[]const u8 {
    if (idx >= self.tab_count) return null;
    const pane = self.tab_active_pane[idx];
    var home_buf: [512]u8 = undefined;
    const home: ?[]const u8 = internal_os.home(&home_buf) catch null;

    // T556: when the strip ELIDED this tab's painted title, the tip carries
    // the full title as a first line above the location — the one thing a
    // hover could not previously rescue. A title that fit stays off the tip.
    var title_buf: [768]u8 = undefined; // 256 UTF-16 units × ≤3 bytes each
    const tlen = self.tab_title_lens[idx];
    // Measured above, and converted with the bounded helper (T990) so the
    // measurement is enforced rather than remembered.
    const title: []const u8 = if (tlen > 0)
        title_buf[0..utf16_text.toUtf8Truncating(
            &title_buf,
            self.tab_titles[idx][0..tlen],
        )]
    else
        "";
    const elided = self.tab_title_elided[idx];

    if (pane.surface()) |s| {
        // The OS-read live cwd first — a shell that never reports OSC 7
        // (cmd.exe) keeps the cached seed frozen at its starting directory
        // forever (T185) — then the OSC-7 cache. The same composition
        // `+list` answers with, and `livePwd` is lock-free by design
        // (T111b), so a hover can afford it.
        const alloc = self.app.core_app.alloc;
        const live = s.livePwd(alloc);
        defer if (live) |p| alloc.free(p);
        const location: []const u8 = live orelse (s.pwd orelse "");
        return tab_tooltip.tipTextTitled(out, title, elided, location, home);
    }
    if (pane.viewer()) |v| {
        const location = v.location orelse "";
        return tab_tooltip.tipTextTitled(out, title, elided, location, home);
    }
    return null;
}

/// The TOOLINFOW naming this window's single tab tool. Rebuilt per call —
/// the control identifies the tool by (hwnd, uId); everything else rides
/// along.
fn tabTipToolInfo(self: *Window) w32.TOOLINFOW {
    return .{
        .cbSize = @sizeOf(w32.TOOLINFOW),
        .uFlags = w32.TTF_TRACK | w32.TTF_ABSOLUTE,
        .hwnd = self.hwnd,
        .uId = 1,
        .rect = .{ .left = 0, .top = 0, .right = 0, .bottom = 0 },
        .hinst = null,
        .lpszText = @ptrCast(&self.tab_tip_text),
        .lParam = 0,
        .lpReserved = null,
    };
}

/// Create the tooltip control on first use. The dark theme is the window's own
/// (`chrome_theme.isDark`, the single light/dark answer this chrome has —
/// `system` following the OS apps theme) and applied at creation; the value it
/// used to unpack out of `DarkMode.modeForTheme` was that same answer routed
/// through the menu modes and back (T309). A mid-session flip catches up
/// because `tabTipReset` destroys the control, so the next show re-runs
/// this with the fresh answer (T557).
fn tabTipEnsure(self: *Window) ?w32.HWND {
    if (self.tab_tip_hwnd) |h| return h;
    // No window, no tools to attach a tip to (the tools name `self.hwnd`).
    if (self.hwnd == null) return null;

    // Unowned (`tooltip_window.zig`, T1866): a hover over a tab of a window
    // the user is not in must not lift that window. Not owned means not torn
    // down with the window either, so `releaseWindowBound` destroys it.
    const tip = tooltip_window.create(self.app.hinstance) orelse return null;

    const tip_bg = self.app.config.background;
    const dark = chrome_theme.isDark(
        self.app.config.@"window-theme",
        .{ .r = tip_bg.r, .g = tip_bg.g, .b = tip_bg.b },
        systemUsesLightTheme(),
    );
    system_colors.applyControlThemeDark(tip, dark);

    self.tab_tip_text[0] = 0;
    var ti = self.tabTipToolInfo();
    _ = w32.SendMessageW(tip, w32.TTM_ADDTOOLW, 0, @bitCast(@intFromPtr(&ti)));
    // A max width is what makes `\n` break lines (the T556 two-line
    // title+cwd tip); without one the control renders everything on one
    // line. Wide enough to never wrap on its own — the text is already
    // length-capped upstream (`tab_tooltip.max_len` per line).
    _ = w32.SendMessageW(tip, w32.TTM_SETMAXTIPWIDTH, 0, 0x7FFF);
    self.tab_tip_hwnd = tip;
    return tip;
}

/// Destroy the tooltip control so the next show recreates it (T557). The
/// dark theme is applied once, at creation (`tabTipEnsure`), so an OS
/// apps-theme flip or a `window-theme` reload would otherwise leave an
/// existing control on the stale palette for the window's lifetime. Safe
/// from any state; a pending show timer is cancelled with the hide.
pub fn tabTipReset(self: *Window) void {
    self.tabTipHide();
    // Logged before the control check: the WIRING (theme flip / config
    // reload reaches the reset) is what `test\win32\tab-tooltip.ps1`
    // section F scores, and the background test desktop cannot hold a
    // hover long enough to have created a control first (T233).
    log.debug("tab tooltip reset had_control={}", .{self.tab_tip_hwnd != null});
    const tip = self.tab_tip_hwnd orelse return;
    self.tab_tip_hwnd = null;
    _ = w32.DestroyWindow(tip);
}

/// Hide the tooltip and cancel any pending show. Safe to call from any
/// state — "no tooltip and none scheduled" is the postcondition.
pub fn tabTipHide(self: *Window) void {
    if (self.hwnd) |h| _ = w32.KillTimer(h, TAB_TIP_TIMER_ID);
    self.tip_subject = .none;
    if (!self.tab_tip_shown) return;
    self.tab_tip_shown = false;
    const tip = self.tab_tip_hwnd orelse return;
    var ti = self.tabTipToolInfo();
    _ = w32.SendMessageW(tip, w32.TTM_TRACKACTIVATE, 0, @bitCast(@intFromPtr(&ti)));
}

/// The pointer moved onto a different tab (or off the tabs): hide the tip,
/// and arm a fresh delay when a tab is under the pointer. Also the debug
/// oracle for `test\win32\tab-tooltip.ps1`: the derived text is logged at
/// hover time, because the background test desktop cannot HOLD a hover
/// across the show delay — TrackMouseEvent watches the real cursor and
/// WM_MOUSELEAVE lands within a frame there (T233), so the TRIGGER is read
/// from this line while the timing stays unobserved.
fn tabTipOnHoverChange(self: *Window, new_hover: isize) void {
    // Leaving the tabs for empty strip only drops a TAB tip; a pill tip
    // belongs to the caption band's own hover and leave (T1417).
    if (new_hover < 0) return self.tipHideFor(.tab);
    self.tabTipHide();
    const hwnd = self.hwnd orelse return;
    self.tip_subject = .tab;
    _ = w32.SetTimer(hwnd, TAB_TIP_TIMER_ID, w32.GetDoubleClickTime(), null);
    var buf: [tab_tooltip.max_tip_len + 8]u8 = undefined;
    if (self.tabTipTextFor(@intCast(new_hover), &buf)) |txt| {
        // The oracle stays ONE line: a two-line tip (T556) logs its newline
        // as the literal `\n`, because `tab-tooltip.ps1` greps this line and
        // a real newline would split the evidence across two.
        var esc: [2 * (tab_tooltip.max_tip_len + 8)]u8 = undefined;
        var n: usize = 0;
        for (txt) |c| {
            if (c == '\n') {
                esc[n] = '\\';
                esc[n + 1] = 'n';
                n += 2;
            } else {
                esc[n] = c;
                n += 1;
            }
        }
        log.debug("tab tooltip tab={d} text={s}", .{ new_hover, esc[0..n] });
    } else {
        log.debug("tab tooltip tab={d} text=<none>", .{new_hover});
    }
}

/// The show delay elapsed with the pointer still on a tab: place the tip
/// just below the strip at the tab's left edge and activate it.
fn tabTipTimerFire(self: *Window) void {
    const hwnd = self.hwnd orelse return;
    _ = w32.KillTimer(hwnd, TAB_TIP_TIMER_ID);
    switch (self.tip_subject) {
        .none => return,
        .pill => return self.pillTipShow(),
        .button => return self.buttonTipShow(),
        .tab => {},
    }
    if (self.hover_tab < 0) return;
    const idx: usize = @intCast(self.hover_tab);
    if (idx >= self.tab_count) return;

    var buf: [tab_tooltip.max_tip_len + 8]u8 = undefined;
    const text = self.tabTipTextFor(idx, &buf) orelse return;
    // The control before the text (T1417): creating it empties the buffer its
    // tool points at, which blanked the first tip after every (re)creation —
    // the first hover of a window's life, and the first after a theme reset.
    const tip = self.tabTipEnsure() orelse return;
    const len16 = std.unicode.utf8ToUtf16Le(
        self.tab_tip_text[0 .. self.tab_tip_text.len - 1],
        text,
    ) catch return;
    self.tab_tip_text[len16] = 0;
    var ti = self.tabTipToolInfo();
    _ = w32.SendMessageW(tip, w32.TTM_UPDATETIPTEXTW, 0, @bitCast(@intFromPtr(&ti)));

    // Just below the strip at the hovered tab's left edge — the reading
    // position for a label about that tab — with the design system's 4 DIP
    // clearance off the strip's painted bottom edge.
    const gap: i32 = @intFromFloat(@round(4.0 * self.scale));
    var pt = w32.POINT{
        .x = self.tab_rects[idx].left,
        .y = self.tabBarHeight() + gap,
    };
    _ = w32.ClientToScreen(hwnd, &pt);
    trackTipAt(tip, pt.x, pt.y);
    _ = w32.SendMessageW(tip, w32.TTM_TRACKACTIVATE, 1, @bitCast(@intFromPtr(&ti)));
    self.tab_tip_shown = true;
    log.debug("tab tooltip shown tab={d}", .{idx});
}

/// Hide the tooltip only when `subject` is what it is about (T1417). The strip
/// and the caption band report their leaves independently, and a leave from
/// the region the pointer just LEFT must not cancel the tip the region it
/// entered has armed.
fn tipHideFor(self: *Window, subject: TipSubject) void {
    if (self.tip_subject != subject) return;
    self.tabTipHide();
}

// --- The connection pill's tooltip (T1417) ---------------------------------
//
// Hovering a remote window's connection pill says what it is: which machine,
// and while the link is down, what the ladder is doing about it. The text is
// `remote_pill.tooltip` — pure and none-lane tested — and the control is the
// strip's (`tabTipEnsure`): one tooltip per window, so one theme reset path.
// The band's hover arrives as WM_NCMOUSEMOVE (its pixels are client, its mouse
// messages are not), so the trigger is `handleNcMouseMove` and the anchor is
// the pill's laid-out rect rather than a pointer position.

/// The pill tooltip's text, written into `out`.
fn pillTipText(self: *const Window, out: []u8) []const u8 {
    return remote_pill.tooltip(out, self.reconnect.ladder, self.machineDisplayName());
}

/// The caption hover moved to `hovered`: arm the shared delay when it landed
/// on the pill, drop a pill tip when it left it. Also the debug oracle for
/// `test\win32\remote-pill.ps1` section 6, for the reason `tabTipOnHoverChange`
/// logs its own: the background test desktop cannot hold a hover across the
/// show delay.
fn pillTipOnHoverChange(self: *Window, hovered: ?caption_layout.Button) void {
    if (hovered != .pill or !self.hasRemotePill()) return self.tipHideFor(.pill);
    self.tabTipHide();
    const hwnd = self.hwnd orelse return;
    self.tip_subject = .pill;
    _ = w32.SetTimer(hwnd, TAB_TIP_TIMER_ID, w32.GetDoubleClickTime(), null);
    var buf: [tab_tooltip.max_tip_len]u8 = undefined;
    log.debug("pill tooltip text={s}", .{self.pillTipText(&buf)});
}

/// Copy the pill's current tooltip text into the control's buffer. False when
/// it does not fit, which `remote_pill`'s caps make unreachable in practice.
fn pillTipLoadText(self: *Window) bool {
    var buf: [tab_tooltip.max_tip_len]u8 = undefined;
    const text = self.pillTipText(&buf);
    if (text.len >= self.tab_tip_text.len) return false;
    const len16 = std.unicode.utf8ToUtf16Le(
        self.tab_tip_text[0 .. self.tab_tip_text.len - 1],
        text,
    ) catch return false;
    self.tab_tip_text[len16] = 0;
    return true;
}

/// The delay elapsed with the pointer still on the pill: show the tip just
/// below the capsule, left-aligned to it, pulled back inside the window when
/// the capsule sits too near the right edge for the bubble to fit — which,
/// beside the caption buttons, is the usual case. Shown first and placed
/// second, as `KeyStateIndicator.tipShow` does: track mode positions by the
/// top-left corner, and only the control's own window rect, once it is up,
/// reports the size that is actually on screen.
fn pillTipShow(self: *Window) void {
    if (self.caption_hover != .pill or !self.hasRemotePill()) return;
    const hwnd = self.hwnd orelse return;
    const l = self.captionLayout() orelse return;
    if (l.pill.isEmpty()) return;

    // The control FIRST: creating it empties the text buffer its tool points
    // at, so text loaded before a first-ever show was wiped and the bubble
    // came up blank (T1417).
    const tip = self.tabTipEnsure() orelse return;
    if (!self.pillTipLoadText()) return;
    var ti = self.tabTipToolInfo();
    _ = w32.SendMessageW(tip, w32.TTM_UPDATETIPTEXTW, 0, @bitCast(@intFromPtr(&ti)));

    const gap: i32 = @intFromFloat(@round(4.0 * self.scale));
    var pt = w32.POINT{ .x = l.pill.left, .y = l.pill.bottom + gap };
    _ = w32.ClientToScreen(hwnd, &pt);
    var client: w32.RECT = undefined;
    var right_edge = w32.POINT{ .x = 0, .y = 0 };
    if (w32.GetClientRect(hwnd, &client) != 0) {
        right_edge.x = client.right;
        _ = w32.ClientToScreen(hwnd, &right_edge);
    }
    trackTipAt(tip, pt.x, pt.y);
    _ = w32.SendMessageW(tip, w32.TTM_TRACKACTIVATE, 1, @bitCast(@intFromPtr(&ti)));
    self.tab_tip_shown = true;

    var r: w32.RECT = undefined;
    var x = pt.x;
    var bw: i32 = 0;
    if (w32.GetWindowRect(tip, &r) != 0) bw = r.right - r.left;
    if (right_edge.x > 0 and x + bw > right_edge.x) {
        x = right_edge.x - bw;
        trackTipAt(tip, x, pt.y);
    }
    // The placement is logged because a hidden comctl32 tip reports a 0x0
    // window, and on the test desktop the hover's leave hides it at once.
    var buf: [tab_tooltip.max_tip_len]u8 = undefined;
    log.debug("pill tooltip shown x={d} y={d} w={d} text={s}", .{ x, pt.y, bw, self.pillTipText(&buf) });
}

/// The ladder moved while the pill's tip is up: re-read the text, so the
/// attempt count in the bubble is the one the pill is painting.
pub fn pillTipRefresh(self: *Window) void {
    if (self.tip_subject != .pill or !self.tab_tip_shown) return;
    if (!self.hasRemotePill()) return self.tabTipHide();
    const tip = self.tab_tip_hwnd orelse return;
    if (!self.pillTipLoadText()) return;
    var ti = self.tabTipToolInfo();
    _ = w32.SendMessageW(tip, w32.TTM_UPDATETIPTEXTW, 0, @bitCast(@intFromPtr(&ti)));
}

// --- The caption buttons' tooltips (T1733) ---------------------------------
//
// Windows' own caption buttons name themselves on hover; ours are custom-drawn,
// so they say nothing unless we say it. Same control, same delay timer and
// same hover source as the pill's (`handleNcMouseMove`); the text is
// `caption_layout.tooltip` — pure and none-lane tested — read at fire time so
// maximize says "Restore Down" exactly when its click would restore.

/// The tooltip text for the button under the pointer, or null when there is
/// none (nothing hovered, or the pill, which has its own).
fn buttonTipText(self: *const Window) ?[]const u8 {
    const b = self.caption_hover orelse return null;
    const hwnd = self.hwnd orelse return null;
    return caption_layout.tooltip(b, w32.IsZoomed(hwnd) != 0);
}

/// The caption hover moved to `hovered`: arm the shared delay when it landed on
/// a button that names itself, drop a button tip otherwise. Also the debug
/// oracle for `test\win32\caption-bar.ps1`'s tooltip section, for the reason
/// `tabTipOnHoverChange` logs its own.
fn buttonTipOnHoverChange(self: *Window, hovered: ?caption_layout.Button) void {
    const b = hovered orelse return self.tipHideFor(.button);
    const hwnd = self.hwnd orelse return;
    const text = caption_layout.tooltip(b, w32.IsZoomed(hwnd) != 0) orelse
        return self.tipHideFor(.button);
    self.tabTipHide();
    self.tip_subject = .button;
    _ = w32.SetTimer(hwnd, TAB_TIP_TIMER_ID, w32.GetDoubleClickTime(), null);
    log.debug("caption tooltip button={s} text={s}", .{ @tagName(b), text });
}

/// The delay elapsed with the pointer still on a button: show its name just
/// below it, left-aligned, pulled back inside the window when it would run off
/// the right edge — which, for close in the corner, it always would. Shown
/// first and placed second, for the reason `pillTipShow` gives.
fn buttonTipShow(self: *Window) void {
    const b = self.caption_hover orelse return;
    const text = self.buttonTipText() orelse return;
    const hwnd = self.hwnd orelse return;
    const l = self.captionLayout() orelse return;
    const anchor: caption_layout.Rect = switch (b) {
        .overflow => l.overflow,
        .minimize => l.minimize,
        .maximize => l.maximize,
        .close => l.close,
        .pill => return,
    };

    // The control FIRST: creating it empties the buffer its tool points at.
    const tip = self.tabTipEnsure() orelse return;
    if (text.len >= self.tab_tip_text.len) return;
    const len16 = std.unicode.utf8ToUtf16Le(
        self.tab_tip_text[0 .. self.tab_tip_text.len - 1],
        text,
    ) catch return;
    self.tab_tip_text[len16] = 0;
    var ti = self.tabTipToolInfo();
    _ = w32.SendMessageW(tip, w32.TTM_UPDATETIPTEXTW, 0, @bitCast(@intFromPtr(&ti)));

    const gap: i32 = @intFromFloat(@round(4.0 * self.scale));
    var pt = w32.POINT{ .x = anchor.left, .y = anchor.bottom + gap };
    _ = w32.ClientToScreen(hwnd, &pt);
    var client: w32.RECT = undefined;
    var right_edge = w32.POINT{ .x = 0, .y = 0 };
    if (w32.GetClientRect(hwnd, &client) != 0) {
        right_edge.x = client.right;
        _ = w32.ClientToScreen(hwnd, &right_edge);
    }
    trackTipAt(tip, pt.x, pt.y);
    _ = w32.SendMessageW(tip, w32.TTM_TRACKACTIVATE, 1, @bitCast(@intFromPtr(&ti)));
    self.tab_tip_shown = true;

    var r: w32.RECT = undefined;
    var x = pt.x;
    var bw: i32 = 0;
    if (w32.GetWindowRect(tip, &r) != 0) bw = r.right - r.left;
    if (right_edge.x > 0 and x + bw > right_edge.x) {
        x = right_edge.x - bw;
        trackTipAt(tip, x, pt.y);
    }
    log.debug("caption tooltip shown button={s} x={d} y={d} w={d} text={s}", .{ @tagName(b), x, pt.y, bw, text });
}

/// `TTM_TRACKPOSITION` at a screen point, packed the way the message wants it.
fn trackTipAt(tip: w32.HWND, x: i32, y: i32) void {
    const pos: isize = @bitCast(@as(usize, @as(u16, @bitCast(@as(i16, @truncate(x))))) |
        (@as(usize, @as(u16, @bitCast(@as(i16, @truncate(y))))) << 16));
    _ = w32.SendMessageW(tip, w32.TTM_TRACKPOSITION, 0, pos);
}

/// Rename edit control child ID.
const RENAME_EDIT_ID: u16 = 300;

/// Open the "Change Window Title" dialog (ctrl+shift+r /
/// prompt_window_title). The title set here pins the titlebar for the
/// whole window until cleared with an empty commit (T50 dialog, T92
/// semantics). The inline tab-rename Edit remains the double-click
/// affordance on visible tabs.
pub fn promptRenameWindow(self: *Window) void {
    RenameDialog.open(self, .window, null);
}

/// Open the "Change Tab Title" dialog for the tab containing `surface`
/// (prompt_tab_title, T92). Commits via setTabTitlePin.
pub fn promptTabTitle(self: *Window, surface: *Surface) void {
    RenameDialog.open(self, .tab, surface);
}

/// Open the "Change Pane Title" dialog for `surface`
/// (prompt_surface_title, T92). Commits via Surface.setUserTitle.
pub fn promptPaneTitle(self: *Window, surface: *Surface) void {
    RenameDialog.open(self, .pane, surface);
}

/// Open the "New Remote Window" machine chooser (ctrl+shift+n / palette).
pub fn openMachineChooser(self: *Window) void {
    MachineChooser.open(self);
}

/// Start inline editing of a tab title. Creates a small Edit control
/// overlay on the tab and pre-fills it with the current title.
pub fn startTabRename(self: *Window, tab_idx: usize) void {
    // Cancel any existing rename
    self.cancelTabRename();

    const hwnd = self.hwnd orelse return;

    // With the tab bar hidden (e.g. a single tab under the default
    // window-show-tab-bar = auto) there is no tab rect to anchor to —
    // tab_rects is zeroed/stale and the editor would be created invisible
    // while still stealing keyboard focus (an un-dismissable "mystery
    // box"). Anchor a visible strip at the top of the client area instead.
    // A tab that did not fit in the strip (T202) also has no rect, and takes
    // the same fallback as a hidden bar for the same reason.
    const has_rect = self.tab_bar_visible and
        self.tab_rects[tab_idx].right > self.tab_rects[tab_idx].left;
    // Strip rects are strip-local (their top at 0); the Edit is a child of the
    // window, so it wants CLIENT coordinates — hence `tabBarTop()` (T254).
    // Without it the editor would open UNDER the caption band, over the first
    // row of the terminal.
    const strip_top = self.tabBarTop();
    const rect: w32.RECT = if (has_rect) blk: {
        const r = self.tab_rects[tab_idx];
        break :blk .{
            .left = r.left,
            .top = r.top + strip_top,
            .right = r.right,
            .bottom = r.bottom + strip_top,
        };
    } else blk: {
        var client: w32.RECT = undefined;
        if (w32.GetClientRect(hwnd, &client) == 0) return;
        const h: i32 = @intFromFloat(@round(32.0 * self.scale));
        const max_w: i32 = @intFromFloat(@round(400.0 * self.scale));
        const w: i32 = @min(client.right - client.left - 8, max_w);
        if (w <= 8) return;
        break :blk .{
            .left = 4,
            .top = strip_top + 4,
            .right = 4 + w,
            .bottom = strip_top + 4 + h,
        };
    };

    // tab_titles stores only `tab_title_lens` valid u16s; the rest is
    // uninitialized. CreateWindowExW reads a NUL-terminated wide string,
    // so a NUL-terminated copy avoids the Edit displaying garbage past
    // the real title.
    var title_buf: [257]u16 = undefined;
    const tlen = self.tab_title_lens[tab_idx];
    @memcpy(title_buf[0..tlen], self.tab_titles[tab_idx][0..tlen]);
    title_buf[tlen] = 0;

    // Create an Edit control overlaid on the tab
    const edit = w32.CreateWindowExW(
        0,
        std.unicode.utf8ToUtf16LeStringLiteral("EDIT"),
        @ptrCast(&title_buf),
        w32.WS_CHILD | w32.WS_VISIBLE_STYLE | w32.ES_AUTOHSCROLL | w32.WS_BORDER,
        rect.left + 2,
        rect.top + 2,
        rect.right - rect.left - 4,
        rect.bottom - rect.top - 4,
        hwnd,
        @ptrFromInt(@as(usize, RENAME_EDIT_ID)),
        self.app.hinstance,
        null,
    ) orelse return;

    // A GDI child of a per-pixel-alpha window (T1787).
    if (self.gdiChildrenLayered()) composeOpaqueLayer(edit, "tab rename box");

    // The box takes the same side as the tab strip it sits on (T1374) - it was
    // pinned dark, with a DWM dark-mode attribute that does nothing on a child.
    const rename_bg = self.app.config.background;
    system_colors.applyControlThemeDark(edit, chrome_theme.isDark(
        self.app.config.@"window-theme",
        .{ .r = rename_bg.r, .g = rename_bg.g, .b = rename_bg.b },
        systemUsesLightTheme(),
    ));

    // Set font — stored for cleanup
    // The ramp's body - the size of the tab title it stands in for
    // (`title_font.em`), so the text does not shrink as the box opens (T2885).
    const rename_ramp = type_ramp.body(self.scale);
    self.rename_font = w32.CreateFontW(
        -rename_ramp.height,
        0,
        0,
        0,
        rename_ramp.weight,
        0,
        0,
        0,
        0,
        0,
        0,
        0,
        0,
        std.unicode.utf8ToUtf16LeStringLiteral("Segoe UI"),
    );
    if (self.rename_font) |f| {
        _ = w32.SendMessageW(edit, w32.WM_SETFONT, @intFromPtr(f), 1);
    }

    // Select all text
    _ = w32.SendMessageW(edit, 0x00B1, 0, -1); // EM_SETSEL(0, -1)

    _ = w32.SetFocus(edit);
    self.rename_edit = edit;
    self.rename_tab = tab_idx;
}

/// Apply the edit text as the new tab title and destroy the edit control.
pub fn finishTabRename(self: *Window) void {
    const edit = self.rename_edit orelse return;
    const tab_idx = self.rename_tab;

    // Read the edit control text
    var wbuf: [256]u16 = undefined;
    const wlen: usize = @intCast(w32.GetWindowTextW(edit, &wbuf, 256));
    if (wlen > 0) {
        // T92: a user rename pins the tab title against pane-driven
        // updates until cleared with an empty rename.
        const len: u16 = @intCast(@min(wlen, 255));
        @memcpy(self.tab_titles[tab_idx][0..len], wbuf[0..len]);
        self.tab_title_lens[tab_idx] = len;
        self.tab_title_pinned[tab_idx] = true;
        if (tab_idx == self.active_tab) self.updateWindowTitle();
    } else {
        // Empty clears the pin and restores the pane-driven title (T92).
        self.tab_title_pinned[tab_idx] = false;
        self.refreshTabTitle(tab_idx);
        if (tab_idx == self.active_tab) self.updateWindowTitle();
    }
    self.app.markLayoutDirty(); // T89f: inline tab rename → re-persist

    // Clear our state BEFORE DestroyWindow: the Edit synchronously emits
    // EN_KILLFOCUS as it's torn down, which re-enters this function via
    // the WM_COMMAND handler. The early `orelse return` then makes that
    // re-entrant call a no-op.
    self.rename_edit = null;
    _ = w32.DestroyWindow(edit);
    if (self.rename_font) |f| {
        _ = w32.DeleteObject(f);
        self.rename_font = null;
    }
    self.invalidateTabBar();

    // Return focus to the active surface
    if (self.getActiveSurface()) |s| {
        if (s.hwnd) |h| App.deferSetFocus(h); // T48: defer out of WndProc
    }
}

/// Cancel inline rename without applying changes.
pub fn cancelTabRename(self: *Window) void {
    if (self.rename_edit) |edit| {
        // Same re-entry concern as finishTabRename: null before destroy.
        self.rename_edit = null;
        _ = w32.DestroyWindow(edit);
        if (self.rename_font) |f| {
            _ = w32.DeleteObject(f);
            self.rename_font = null;
        }
        if (self.getActiveSurface()) |s| {
            if (s.hwnd) |h| App.deferSetFocus(h); // T48: defer out of WndProc
        }
    }
}

/// Return true if it is safe to close this whole window. If any tab still
/// has a running process, show a single aggregate confirmation dialog
/// (mirroring macOS/GTK, which confirm once per window) and return whether
/// the user approved. Whole-window close paths (title-bar X, Alt+F4,
/// close_window) previously skipped this check entirely; the per-surface
/// close path (Ctrl+Shift+W) still confirms separately in Surface.close.
/// When the last tab has already been closed (tab_count == 0) there is
/// nothing to confirm, so this returns true silently.
pub fn confirmCloseIfNeeded(self: *Window) bool {
    return self.confirmCloseIfNeededOpts(false);
}

/// `confirmCloseIfNeeded`, with `skip_disconnect_prompt` set for a Shift-click
/// on the caption X (T1806): a remote window then takes Disconnect - the
/// dialog's default, which ends nothing - without showing the dialog.
pub fn confirmCloseIfNeededOpts(self: *Window, skip_disconnect_prompt: bool) bool {
    // One process snapshot for the whole window: `shellIsIdle` is asked once
    // per pane and Toolhelp32 is not cheap enough to walk per tab (T41).
    const alloc = self.app.core_app.alloc;
    var pid_map = ProcessTree.snapshot(alloc) catch ProcessTree.PidMap.empty;
    defer pid_map.deinit(alloc);

    // A cross-machine window can offer DISCONNECT (T1390): close the window
    // here while its agent sessions, and the processes inside them, keep
    // running on the box that hosts them. A LOCAL session-persistence window
    // carries no `remote_machine` and is excluded on purpose - "closing a pane
    // ends its session" is that feature's documented contract.
    const offerable = session_disconnect.machineIsDisconnectable(self.remote_machine != null);

    var needs = false;
    var disconnectable: usize = 0;
    for (0..self.tab_count) |i| {
        var it = self.tab_trees[i].iterator();
        while (it.next()) |entry| {
            if (offerable and session_disconnect.isDisconnectable(entry.view.disconnectFacts()))
                disconnectable += 1;
            // Viewers run no process, so they never gate a close (Mac
            // parity: `+close` never prompts for a viewer pane).
            const surface = entry.view.surface() orelse continue;
            // The core's verdict is `cursorIsAtPrompt`, and on Windows the
            // OSC 133 marks behind it come from ConPTY rather than from the
            // shell: it says "running" for an idle prompt (T41) and "idle" for
            // a running command (T1398). `closeNeedsConfirm` puts the process
            // table in front of it and keeps the core's verdict only for what
            // the process table cannot see.
            if (surface.closeNeedsConfirm(
                &pid_map,
                surface.core_surface_ready and surface.core_surface.needsConfirmQuit(),
            )) {
                needs = true;
            }
        }
    }

    // The idle gate is WIDENED for a remote window (T1390): ending a process on
    // another machine is not the recoverable thing an idle local shell is, and
    // an idle remote shell is precisely the one worth walking away from. It is
    // widened HERE, at an interactive caller, and never inside the programmatic
    // close path - a modal there would wedge every later `ghoztty +...`.
    const step = session_disconnect.closeStep(needs, disconnectable, skip_disconnect_prompt);
    switch (step) {
        .close => return true,
        .disconnect => {
            log.info("close: shift-click takes Disconnect without asking ({d} session(s))", .{disconnectable});
            self.pinDisconnect();
            return true;
        },
        .ask_running, .ask_disconnect => {},
    }

    // A parked workspace (T3184) has no window to ask over: it goes on show
    // first, so the dialog has an owner and the person sees what closes.
    if (self.isParked()) _ = self.app.showWorkspace(self);

    const refocus: ?w32.HWND = if (self.getActiveSurface()) |s| s.hwnd else null;

    if (step == .ask_running) {
        const result = ConfirmDialog.show(
            self.app,
            self.hwnd,
            self.scale,
            refocus,
            .{
                .title = std.unicode.utf8ToUtf16LeStringLiteral("Ghoztty"),
                .text = std.unicode.utf8ToUtf16LeStringLiteral(
                    "Processes are still running in this window.\nClose anyway?",
                ),
            },
        );
        return result == .ok;
    }

    var text_buf: [session_disconnect.text_cap]u8 = undefined;
    const text = session_disconnect.informativeText(
        &text_buf,
        if (self.remote_machine) |m| m.displayName() else null,
        disconnectable,
    );
    var wide: [session_disconnect.text_cap * 2:0]u16 = undefined;
    const wlen = std.unicode.utf8ToUtf16Le(&wide, text) catch 0;
    wide[wlen] = 0;

    const result = ConfirmDialog.show(
        self.app,
        self.hwnd,
        self.scale,
        refocus,
        .{
            .title = std.unicode.utf8ToUtf16LeStringLiteral("Ghoztty"),
            .text = wide[0..wlen :0],
            .ok_label = std.unicode.utf8ToUtf16LeStringLiteral("Close"),
            .alt_label = std.unicode.utf8ToUtf16LeStringLiteral("Disconnect"),
            // Disconnect is the default: the answer that ends nothing.
            .default_alt = true,
        },
    );
    switch (result) {
        .cancel => return false,
        .ok => return true,
        .alt => {
            self.pinDisconnect();
            return true;
        },
    }
}

/// Record the user's **Disconnect** on every pane a Disconnect would spare
/// (T1390). Pinning is what survives the close: `Window.close`,
/// `closeTabByIndex` and `closeSplitPane` all mark CLOSE-on-free
/// unconditionally, from paths whose order varies, and the pin is what refuses
/// those markings instead of racing them.
///
/// Only the panes the OFFER covered are pinned - an exited pane has nothing to
/// keep, and a viewer never had a session - so those still close normally.
fn pinDisconnect(self: *Window) void {
    for (self.tab_trees[0..self.tab_count]) |*tree| {
        var it = tree.iterator();
        while (it.next()) |entry| {
            if (session_disconnect.isDisconnectable(entry.view.disconnectFacts()))
                entry.view.pinDetach();
        }
    }
}

/// Handle WM_CLOSE: clean up all tabs, then destroy the window.
/// OpenGL contexts and DCs must be released BEFORE DestroyWindow,
/// because Win32 destroys child HWNDs during DestroyWindow and the
/// OpenGL driver crashes if contexts are still active on destroyed windows.
pub fn close(self: *Window) void {
    // A drag live at the close ends first, while its panes still exist
    // (T2816): `onDestroy` never runs `deinit`, so a divider drag's
    // composition thread used to outlive the window - leaked, ticking on a
    // device whose host was gone (`dcomp_refs_left=5` at teardown). A parked
    // window keeps no drag either.
    if (self.dragging_split) self.endDividerDrag();
    self.compDragThreadStop();
    // Its dialogs end too, parked or not (T3012): a parked window is hidden,
    // and a dialog left over it would float alone - or, for a modal one, keep
    // the window disabled when an undo brings it back.
    self.dismissDialogs();
    // T1874: with `undo-timeout`, the window is PARKED - hidden, with all of
    // its tabs and sessions intact - and only ended when the undo expires.
    // A window that is already parked and is closed again (its last shell
    // exited while it waited) drops its undo and closes for real.
    //
    // A single-window-mode workspace (T3200) parks WITHOUT the shared
    // window: it hands the window on as a plain close would (T3184) and
    // waits, hidden under the park host, for an undo that puts it back on
    // show (Mac window-modes.md Closing).
    if (self.parked_for_undo) {
        self.app.close_undo.forgetParkedWindow(self);
    } else if (self.app.close_undo.parkWindowOrWorkspace(self)) {
        return;
    }
    self.closeNow();
}

/// The immediate close: every session ends and the HWND is destroyed. What
/// `close` always did; `CloseUndo` runs it when a parked window's undo
/// expires.
pub fn closeNow(self: *Window) void {
    // T89e: this is a USER window-close (title-bar X, Alt+F4, close_window,
    // close_all_windows, +close window). Every pane's agent session must END
    // (CLOSE), not detach. Mark before cleanupAllSurfaces reads the flag.
    // The app-quit teardown path is Window.deinit (which also calls
    // cleanupAllSurfaces but deliberately does NOT mark), so quitting keeps
    // sessions alive for re-attach.
    //
    // `closing` goes up FIRST (T1356). Everything below can pump messages — a
    // viewer pane's WebView2 `close()` does it outright — and this flag is what
    // tells the arms that run during that pump that the window has no layout
    // left worth maintaining. Until now only the last-tab path
    // (`closeTabByIndex`) ever raised it, so a title-bar X on a window that
    // still had tabs tore itself down with the flag still false.
    self.closing = true;
    // Every caller (an undo expiring, `+close --force`, the app's own close
    // paths) reaches here without `close`, so the dialogs go here as well,
    // while the HWND they are owned by still exists (T3012).
    self.dismissDialogs();
    // Single-window mode (T3184): a workspace closes without the shared
    // window - on show, it hands the window to the one shown before it
    // first; parked, it never had one.
    const in_place = self.app.closeWorkspace(self) == .in_place;
    // Closes parked in this window (T1825) hide under its HWND: end them while
    // it still exists, before the surfaces' GL contexts are torn down.
    self.app.close_undo.finalizeWindow(self);
    self.markAllSessionsClose();
    // T3352: a deliberate close (the user's, a Disconnect, the remote shell
    // exiting) means the window does not come back at the next launch. A quit
    // never reaches here (`deinit`), and a sign-out's close keeps the entry so
    // a later launch can still re-attach (Mac `isSigningOut`).
    if (self.relay_manifest_id) |*id| if (!self.app.relay_signing_out) {
        self.app.relay_manifest.remove(id);
        self.relay_manifest_id = null;
    };

    // First, cleanly shut down all surfaces (renderer/IO threads, WGL, DC).
    self.cleanupAllSurfaces();

    // Now safe to destroy the parent HWND (children already cleaned up).
    if (self.hwnd) |hwnd| {
        _ = w32.DestroyWindow(hwnd);
    } else if (in_place or self.closed_workspace) {
        // No HWND to send WM_DESTROY: the same teardown, run directly (the
        // manifest drops it, its names go, the controller is freed). A
        // closed workspace whose undo ran out (T3200) is one too.
        self.onDestroy();
    }
}

/// Deinit and free all tab trees (which unrefs and frees surfaces).
fn cleanupAllSurfaces(self: *Window) void {
    // DETACH FIRST, then tear down (T1356). This used to deinit each tree in
    // place and reset the slot afterwards, which left the window observable
    // holding a tree whose panes were being freed underneath it — and a viewer
    // pane's `deinit` closes its WebView2 controller, which PUMPS MESSAGES.
    // A WM_SETFOCUS dispatched during that pump reached
    // `Window.updateDimOverlays`, which walked exactly those slots and
    // dereferenced a half-freed surface. Taking the trees off the window first
    // means anything that runs during the teardown sees a window with no tabs,
    // which is the truth by then anyway.
    //
    // The copies are values: `SplitTree` owns an arena plus a node slice, so
    // moving the struct out moves the ownership with it. (The old in-place
    // form existed because `SplitTree.deinit` sets `self.*` to undefined and
    // deinit'ing a local COPY of a still-installed tree would leave the slot
    // holding stale arena/node pointers — that hazard is gone here precisely
    // because the slot is reset to `.empty` before anything is freed.)
    const count = self.tab_count;
    self.tab_count = 0;
    for (self.tab_trees[0..count]) |*slot| {
        var tree = slot.*;
        slot.* = .empty;
        tree.deinit();
    }
}

/// Mark every pane in every tab to END its agent session (CLOSE) rather than
/// DETACH when freed (T89e). Called from the user window-close path
/// (Window.close) BEFORE the surfaces are torn down. The app-quit teardown
/// (Window.deinit) deliberately does NOT call this, so app quit / logoff /
/// crash / upgrade leave sessions alive for the next launch. No-op for local
/// exec panes (session-persistence off) — setSessionCloseIntent no-ops there.
fn markAllSessionsClose(self: *Window) void {
    for (self.tab_trees[0..self.tab_count]) |*tree| {
        var it = tree.iterator();
        while (it.next()) |entry| entry.view.setSessionCloseIntent(true);
    }
}

/// Handle WM_DESTROY: remove this window from the App's list,
/// free resources, and start the quit timer if no windows remain.
/// Surfaces are already cleaned up by close() before DestroyWindow.
fn onDestroy(self: *Window) void {
    const app = self.app;

    // A DestroyWindow that did not come through `closeNow` (a quick terminal's
    // included) has already taken the dialogs' HWNDs - owned windows go
    // before their owner - but not their heap state, fonts or the chooser's
    // pool lease (T3012).
    self.dismissDialogs();

    // Quick terminal windows are managed by QuickTerminal, not the windows list.
    if (self.is_quick_terminal) {
        self.releaseOwnedResources();
        self.hwnd = null;
        // QuickTerminal handles the rest of cleanup (freeing self, quit timer).
        if (app.quick_terminal) |qt| {
            qt.onWindowDestroyed();
        }
        return;
    }

    // The sidebar is a child HWND that DestroyWindow is taking down with us;
    // free what it owns while its back-pointer can still be cleared first.
    if (self.sidebar) |sb| {
        sb.destroy();
        self.sidebar = null;
    }
    // The grab handle is an owned popup DestroyWindow takes down with us
    // (T1830); free it while its timer can still be killed.
    if (self.grab_handle) |gh| {
        gh.destroy();
        self.grab_handle = null;
    }

    // Remove from App's window list.
    for (app.windows.items, 0..) |w, i| {
        if (w == self) {
            _ = app.windows.orderedRemove(i);
            break;
        }
    }
    // Single-window mode (T3191): the shared window closing under parked
    // workspaces hands it on - the next one loads a window of its own.
    app.forgetWorkspace(self);
    // Its group leaves every all-windows list now (T1829) - before anything
    // could click a row that names it.
    PaneSidebar.refreshScopes(app.windows.items, null);
    // T1003: a stand-in window the user closed first is no longer the deferred
    // restore's to close.
    if (app.restore_placeholder_window == self) app.restore_placeholder_window = null;

    // T89f: this window is gone → re-persist the layout so it drops from the
    // manifest (a no-op during app-quit teardown, where msg_hwnd is already
    // down and terminate() did the authoritative capture first).
    app.markLayoutDirty();

    // T147 (non-destructive agent upgrade): a persistent window just closed, so
    // the agent may have gone idle — the one moment a stale agent can be
    // adopted with nothing to lose. Posted, not called: this window is off the
    // list but its surfaces are still unwinding below, and the check counts
    // what is live.
    if (self.local_agent_conn != null) app.scheduleAgentUpgradeCheck();

    // Drop IPC names before the allocation is freed below (deinit() is not
    // called on this path).
    app.ipcForget(.{ .window = self });
    if (self.ipc_name) |n| {
        app.core_app.alloc.free(n);
        self.ipc_name = null;
    }
    self.freeWantedIpcName();
    if (self.title_override) |t| {
        app.core_app.alloc.free(t);
        self.title_override = null;
    }

    // Tear down the remote-agent transport (T81: this path used to LEAK it —
    // the connection, its ws socket, and all its threads outlived every
    // window close). Safe here for the same reason as in deinit(): close()
    // already ran cleanupAllSurfaces() before DestroyWindow, so no termio
    // backend borrows the conn anymore. Same for the reconnect ladder's
    // retired transports (T366), which are borrowed by the same surfaces.
    RemoteReconnect.releaseTransports(self, app.core_app.alloc);
    if (self.remote_dialed) |d| {
        d.deinitDestroy(app.core_app.alloc);
        self.remote_dialed = null;
    }
    if (self.remote_machine) |m| {
        m.deinitFree(app.core_app.alloc);
        self.remote_machine = null;
    }

    // Clean up Window-level resources.
    self.releaseOwnedResources();
    self.hwnd = null;

    // Free the Window allocation.
    app.core_app.alloc.destroy(self);

    // If no windows remain (and no quick terminal), start the quit timer.
    if (app.windows.items.len == 0 and app.quick_terminal == null) {
        app.startQuitTimer();
    }
}

/// Window procedure for top-level container HWNDs (GhosttyWindow class).
/// GWLP_USERDATA stores a *Window pointer.
pub fn windowWndProc(
    hwnd: w32.HWND,
    msg: u32,
    wparam: usize,
    lparam: isize,
) callconv(.winapi) isize {
    const userdata = w32.GetWindowLongPtrW(hwnd, w32.GWLP_USERDATA);
    const window: *Window = if (userdata != 0)
        @ptrFromInt(@as(usize, @bitCast(userdata)))
    else
        return w32.DefWindowProcW(hwnd, msg, wparam, lparam);

    // Once the last tab is closed and WM_CLOSE has been posted, drop any
    // input messages still queued for this window. They could otherwise
    // mutate state (allocate, capture mouse, start drags) on a window
    // about to be destroyed. WM_CLOSE/WM_DESTROY/paint/size still flow
    // through so close itself can complete cleanly.
    if (window.closing) switch (msg) {
        w32.WM_LBUTTONDOWN,
        w32.WM_LBUTTONUP,
        w32.WM_LBUTTONDBLCLK,
        w32.WM_RBUTTONUP,
        w32.WM_MBUTTONDOWN,
        w32.WM_MOUSEMOVE,
        w32.WM_MOUSELEAVE,
        w32.WM_MOUSEWHEEL,
        w32.WM_MOUSEHWHEEL,
        w32.WM_KEYDOWN,
        w32.WM_KEYUP,
        w32.WM_SYSKEYDOWN,
        w32.WM_SYSKEYUP,
        w32.WM_CHAR,
        w32.WM_SETFOCUS,
        w32.WM_SETCURSOR,
        => return w32.DefWindowProcW(hwnd, msg, wparam, lparam),
        else => {},
    };

    if (resizeTraceOn()) resizeTraceMsg(hwnd, msg);

    switch (msg) {
        // --- Custom caption bar (T254) ---------------------------------
        //
        // WM_NCCALCSIZE runs before GWLP_USERDATA is set on the very first
        // messages of a window's life; the `window` lookup above already
        // sends those to DefWindowProc, which is the correct stock behavior
        // for a frame we have not configured yet. The SWP_FRAMECHANGED in
        // `init` is what re-asks once we are ready.
        w32.WM_NCCALCSIZE => {
            if (wparam != 0) resizeTrace("nccalc", hwnd);
            if (window.handleNcCalcSize(wparam, lparam)) |r| return r;
            return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        w32.WM_NCHITTEST => {
            if (window.handleCaptionHitTest(lparam)) |r| return r;
            return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        w32.WM_NCMOUSEMOVE => {
            window.handleNcMouseMove(wparam);
            return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        w32.WM_NCMOUSELEAVE => {
            window.handleNcMouseLeave();
            return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        w32.WM_NCLBUTTONDOWN => {
            if (window.handleNcLButtonDown(wparam)) return 0;
            return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        w32.WM_NCLBUTTONUP => {
            if (window.handleNcLButtonUp(wparam)) return 0;
            return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        w32.WM_NCLBUTTONDBLCLK => {
            // A double-click on a caption BUTTON is two clicks, not a
            // maximize: Windows sends DOWN, UP, DBLCLK, UP for the pair, and
            // letting DefWindowProc see the DBLCLK over our close button
            // would maximize the window out from under the second click.
            if (captionButtonFor(wparam)) |btn| {
                if (window.customCaption()) {
                    // The "…" is HTSYSMENU, and DefWindowProc's meaning for a
                    // double-click there is SC_CLOSE — the app-icon idiom.
                    // Swallowed outright rather than re-opened: the first
                    // press already opened the menu (and blocked), so this
                    // message only ever arrives out of that order.
                    if (btn != .overflow) _ = window.handleNcLButtonDown(wparam);
                    return 0;
                }
            }
            return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
        },

        // The window's OWN keyboard (T746). Focus sits here whenever no child
        // has taken it — after a control the app created is destroyed, and on
        // the first messages of a window's life. `window_chord` is the one
        // definition of a chord that has no binding action to be looked up
        // from; everything else still belongs to whichever child has focus,
        // so anything that is not a window chord falls straight through.
        w32.WM_KEYDOWN => {
            // First press only — bit 30 of lparam is the previous key state,
            // set on autorepeat (the same rule Surface.handleKeyEvent uses).
            if ((lparam & (1 << 30)) == 0) {
                const vk: u16 = @intCast(wparam & 0xFFFF);
                if (window_chord.classify(vk, Surface.getModifiers(), window.chordState())) |chord| switch (chord) {
                    .new_remote_window => {
                        log.info("machine chooser: opening via ctrl+shift+n (window focus)", .{});
                        window.openMachineChooser();
                        return 0;
                    },
                    .leave_rearrange_mode => {
                        _ = window.leaveRearrangeMode();
                        return 0;
                    },
                };
            }
            return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
        },

        remote_session.WM_WTSSESSION_CHANGE => {
            // Windows sends the real one to the app's message window, which
            // registered for it (T1951). One that reaches a top-level window
            // was posted by an acceptance script driving the test seam - the
            // message window is not findable from another desktop - so hand
            // it to the same handler.
            window.app.onSessionChange(wparam);
            return 0;
        },

        w32.WM_SETTINGCHANGE => {
            // An OS light/dark flip arrives here (a WM_SETTINGCHANGE
            // broadcast reaches TOP-LEVEL windows only — never the child
            // surface procs). Re-report the scheme to every pane so OSC
            // 10/11 queries and `light:`/`dark:` conditional config react
            // live (T26), and re-apply the DWM chrome theme for
            // `window-theme = system`. The core no-ops when the scheme is
            // unchanged, so reacting to every setting change is safe.
            //
            // Drop the cached light/dark answer (and the accent) FIRST: every
            // read below - the scheme report, the DWM caption, the menu theme -
            // must see the flip this broadcast may carry, and since T2993 they
            // read a cache rather than the registry.
            system_colors.invalidate();
            window.reportColorScheme();
            // The scrollbar mode is a setting too, and a child terminal never
            // hears the broadcast (T1579).
            const panes = window.forwardToPanes(.setting_changed, null);
            log.debug("window setting change forwarded panes={}", .{panes});
            applyChromeTheme(
                hwnd,
                window.app.config.@"window-theme",
                window.app.config.background,
            );
            // Flush the USER menu theme cache so context menus track the
            // flip too (`system` runs in allow-dark mode — the mode value
            // is unchanged, but menus already created cached the old
            // palette) (T79).
            DarkMode.apply(
                window.app.config.@"window-theme",
                window.app.config.background,
                systemUsesLightTheme(),
            );
            // The client-painted chrome derives from the same light/dark
            // signal (`chrome_theme.chromeBase` under `window-theme = system`),
            // and a personalization change can carry the accent with it — so
            // drop the cached accent and repaint rather than waiting for the
            // next thing that happens to invalidate the row (T305). The whole
            // window and its children, not just the chrome row: the accent also
            // paints the hero carousel band and the viewer's own child HWNDs,
            // and neither of those ever sees this message (T307).
            if (system_colors.isColorSettingChange(lparam)) {
                system_colors.repaintForColorChange(hwnd);
                // The tab tooltip's dark theme was applied at creation; an
                // OS apps-theme flip lands here, so drop the control and
                // let the next show recreate it with the fresh answer
                // (T557).
                window.tabTipReset();
            } else {
                // Not a color broadcast — the work above is cheap and safe to
                // run on any setting change, but a whole-window redraw is not.
                system_colors.invalidate();
                window.invalidateChrome();
            }
            return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        w32.WM_DPICHANGED => {
            // The window crossed onto a monitor with a different scale. Only
            // the top-level window is told; every pane hears it from here
            // (T1579). lparam is the size Windows suggests at the new DPI; a
            // zero one (never sent by the OS) keeps the current size.
            const dpi = window_broadcast.dpiFromWparam(wparam) orelse return 0;
            const suggested: ?*const w32.RECT = if (lparam == 0)
                null
            else
                @ptrFromInt(@as(usize, @bitCast(lparam)));
            window.handleDpiChanged(hwnd, dpi, suggested);
            return 0;
        },
        WM_APP_TEST_DPICHANGED => {
            if (comptime builtin.mode != .Debug) return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
            const dpi = window_broadcast.dpiFromWparam(wparam) orelse return 0;
            // lparam 0 keeps the size; otherwise it is the size Windows would
            // suggest, packed width | height << 16, at the window's current
            // origin (T1397) - a RECT pointer cannot cross a process.
            var rect: w32.RECT = undefined;
            const suggested: ?*const w32.RECT = if (testSuggestedSize(lparam)) |sz| blk: {
                if (w32.GetWindowRect(hwnd, &rect) == 0) break :blk null;
                rect.right = rect.left + sz.w;
                rect.bottom = rect.top + sz.h;
                break :blk &rect;
            } else null;
            window.handleDpiChanged(hwnd, dpi, suggested);
            return 0;
        },
        WM_APP_TEST_FULLSCREEN_POINTER => {
            if (comptime builtin.mode != .Debug) return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
            window.fullscreen_test_pointer = .{
                .x = @truncate(@as(isize, @bitCast(wparam))),
                .y = @truncate(lparam),
            };
            window.fullscreenPollTick();
            return 0;
        },
        w32.WM_DISPLAYCHANGE => {
            // A resolution change - a Remote Desktop client resized or
            // reconnected at a new size - leaves a full-screen window at the
            // OLD monitor size: part of the screen uncovered, or the window
            // hanging past the edge with nothing to grab. Re-cover the
            // monitor (T2011). A framed window is the OS's to re-fit.
            if (window.is_fullscreen) {
                log.info("fullscreen refit on display change", .{});
                window.fitFullscreenToMonitor();
                window.fullscreenPollTick();
            }
            return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        w32.WM_DWMCOLORIZATIONCOLORCHANGED => {
            // The accent itself changed. DWM hands the new color in wparam,
            // but as the COMPOSED colorization value (blended with the
            // afterglow and the opacity slider) — a different quantity from
            // the accent, and the reason `system_colors` reads the registry
            // instead. So this message is used only as the SIGNAL: drop the
            // cache, let the next paint read the authoritative value.
            system_colors.repaintForColorChange(hwnd);
            return 0;
        },
        w32.WM_GETOBJECT => {
            // Opt out of MSAA accessibility for OBJID_CLIENT on the
            // top-level window too. See the matching handler in
            // App.surfaceWndProc for the rationale: returning 0 here
            // prevents oleacc from creating an AccWrap proxy whose
            // later destruction can re-enter our WindowProc via
            // SetFocus and deadlock on a COM marshaling reply.
            if (lparam == w32.OBJID_CLIENT) return 0;
            // UI Automation's own question (T2122): answered with the
            // provider that describes the tucked strips. It is not the MSAA
            // client object above and builds no oleacc proxy.
            if (@as(i32, @truncate(lparam)) == strip_uia_provider.UiaRootObjectId) {
                if (window.strip_uia_root == null)
                    window.strip_uia_root = strip_uia_provider.Root.create(window.app.core_app.alloc, window, hwnd) catch null;
                if (window.strip_uia_root) |r| return r.lresult(wparam, lparam);
            }
            return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        WM_APP_STRIP_INVOKE => {
            window.invokeStripFromUia(@bitCast(lparam));
            return 0;
        },
        w32.WM_TIMER => {
            if (wparam == RESIZE_TRACE_FLUSH_TIMER_ID) {
                window.resizeTraceFlushTick(hwnd);
                return 0;
            }
            if (wparam == SIZE_BURST_TIMER_ID) {
                window.settleSizeBurst(hwnd);
                return 0;
            }
            if (wparam == PARKED_RELAYOUT_TIMER_ID) {
                _ = w32.KillTimer(hwnd, PARKED_RELAYOUT_TIMER_ID);
                window.app.layoutParkedWorkspaces("resize-settled");
                return 0;
            }
            if (wparam == RESIZE_OVERLAY_TIMER_ID) {
                if (window.resize_overlay_hwnd) |h| _ = w32.ShowWindow(h, w32.SW_HIDE);
                _ = w32.KillTimer(hwnd, RESIZE_OVERLAY_TIMER_ID);
                return 0;
            }
            if (wparam == HERO_SNAP_TIMER_ID) {
                window.heroSnapTick();
                return 0;
            }
            if (wparam == SIDEBAR_SYNC_TIMER_ID) {
                window.sidebarSyncTimerFire();
                return 0;
            }
            if (wparam == HELD_TITLE_TIMER_ID) {
                window.landHeldTitle();
                return 0;
            }
            if (wparam == HERO_ANIM_TIMER_ID) {
                window.heroAnimTick();
                return 0;
            }
            if (wparam == TAB_TIP_TIMER_ID) {
                window.tabTipTimerFire();
                return 0;
            }
            if (wparam == TAB_DWELL_TIMER_ID) {
                window.onTabDwell();
                return 0;
            }
            if (wparam == FOCUS_GLOW_TIMER_ID) {
                window.focusGlowTick();
                return 0;
            }
            if (wparam == HEADER_SLOT_TIMER_ID) {
                window.headerSlotTick();
                return 0;
            }
            if (wparam == DESK_FADE_TIMER_ID) {
                window.deskFadeTick();
                return 0;
            }
            if (wparam == BUSY_LIGHT_TIMER_ID) {
                window.busyLightTick();
                return 0;
            }
            if (wparam == STACK_SLIDE_TIMER_ID) {
                window.stackSlideTick();
                return 0;
            }
            if (wparam == DRAG_QUIET_TIMER_ID) {
                window.dragQuietTick();
                return 0;
            }
            if (wparam == COMP_DRAG_TIMER_ID) {
                window.compDragTimerTick();
                return 0;
            }
            if (wparam == FULLSCREEN_POLL_TIMER_ID) {
                window.fullscreenPollTick();
                return 0;
            }
            if (wparam == chrome_comp.IdleTrim.timer_id) {
                window.chromeIdleTrimTick(hwnd);
                return 0;
            }
            return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        WM_APP_HERO_SNAP => {
            window.heroOnSnapReady(wparam);
            return 0;
        },
        WM_APP_SHIFT_CLOSE => {
            // The ordinary SC_CLOSE, synchronously, so the WM_CLOSE it produces
            // is the one that consumes the flag (T1806).
            if (window.closing) return 0;
            window.skip_disconnect_prompt = true;
            _ = w32.SendMessageW(hwnd, w32.WM_SYSCOMMAND, w32.SC_CLOSE, 0);
            // `window` is freed once the close destroys the HWND; only touch it
            // when the window is still there (a close that never reached
            // WM_CLOSE), so a stray flag cannot outlive this message.
            if (w32.IsWindow(hwnd) != 0) window.skip_disconnect_prompt = false;
            return 0;
        },
        WM_APP_OPEN_MENU => {
            window.openMenuBar();
            return 0;
        },

        w32.WM_CTLCOLORSTATIC => {
            // Theming for the STATIC popups owned by this window (hovered-URL
            // link preview, resize overlay). Static controls send this to
            // their owner, i.e. here — not to surfaceWndProc.
            //
            // The colors used to be the literals `RGB(220,220,220)` on
            // `RGB(45,45,45)` — hardcoded dark, and worse, a background that
            // DISAGREED with the brush actually returned below (the terminal
            // background). On a light terminal the label was pale grey on the
            // light pane, i.e. invisible. Both now come from the surface the
            // control really sits on (T305).
            const hdc_static: w32.HDC = @ptrFromInt(wparam);
            const sbg = window.app.config.background;
            const surface: chrome_theme.Rgb = .{ .r = sbg.r, .g = sbg.g, .b = sbg.b };
            const fg = chrome_theme.textOn(surface);
            _ = w32.SetTextColor(hdc_static, w32.RGB(fg.r, fg.g, fg.b));
            _ = w32.SetBkColor(hdc_static, w32.RGB(surface.r, surface.g, surface.b));
            if (window.app.bg_brush) |brush| {
                return @bitCast(@intFromPtr(@as(*const anyopaque, @ptrCast(brush))));
            }
            return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
        },

        w32.WM_SIZE => {
            // Minimizing does not hide child surface HWNDs, so tell the core
            // to stop rendering the active tab while minimized. Return early:
            // the client rect is 0x0 while minimized, so re-laying-out would
            // both re-mark the surfaces visible (undoing the occlusion) and
            // collapse the grid, and the resize overlay would flash offscreen.
            if (wparam == w32.SIZE_MINIMIZED) {
                // Hidden at once, not at the next poll, so a layout pass
                // meanwhile (a +split into it) holds its panes (T2914).
                window.applyOcclusion(true);
                return 0;
            }
            // Out of minimized (or a first show): the visibility poll may be
            // parked with every window minimized (T2991) - re-arm it.
            window.app.armVisibilityPoll();
            // Re-ask only for a window held hidden - back from minimized, or
            // covered - never on the size steps of a window on view (T2982):
            // SIZE_RESTORED fires for every programmatic resize, and the
            // visible path re-showed the panes behind a zoom or in the stash
            // on each step, undoing their release (T3104).
            if ((wparam == w32.SIZE_RESTORED or wparam == w32.SIZE_MAXIMIZED) and window.occluded) {
                window.refreshOcclusion();
                // Back from minimized: a title held meanwhile lands now
                // (T2912), unless the poll still has the window covered.
                if (!window.occluded) window.landHeldTitle();
            }
            // DISCRETE (T4392), as the tab switch (T2738) and a DPI flip are:
            // a maximize, and the restore out of one, happen once on a click,
            // and every pane's next frame is a cold draw at a size it has not
            // had - on the far monitor, a far larger one. A motion tick's one
            // frame ran out on it with nothing else loading the box (27 ms of
            // 16, all four panes shown at their old size). Read before the
            // transition below clears `was_maximized`. A frame drag's steps
            // are SIZE_RESTORED of a window that was not maximized, so they
            // keep the motion budget.
            const discrete = wparam == w32.SIZE_MAXIMIZED or
                (wparam == w32.SIZE_RESTORED and window.was_maximized);
            const budget_was = window.frame_wait_budget_ms;
            if (discrete) window.frame_wait_budget_ms = drag_perf.discrete_wait_ms;
            defer window.frame_wait_budget_ms = budget_was;
            // T85: persist maximize/restore TRANSITIONS only —
            // SIZE_RESTORED also fires for every programmatic resize
            // (initial_size, reset_window_size), which must not write
            // the placement memory.
            if (wparam == w32.SIZE_MAXIMIZED and !window.was_maximized) {
                window.was_maximized = true;
                window.savePlacement(true);
            } else if (wparam == w32.SIZE_RESTORED and window.was_maximized) {
                window.was_maximized = false;
                window.savePlacement(false);
            }
            // The caption spans the full width and its maximize glyph flips
            // to "restore", so both a resize and a maximize/restore change
            // what it should be showing (T254). The whole chrome row: a resize
            // moves the merged seam, so the strip's half changes too (T3143).
            window.invalidateChrome();
            window.noteSizeStep(hwnd);
            resizeTrace("size-begin", hwnd);
            var st = if (window.edge_step != null) std.time.Timer.start() catch null else null;
            window.handleResize(switch (wparam) {
                w32.SIZE_MAXIMIZED => "maximized",
                w32.SIZE_RESTORED => "restored",
                else => "other",
            }, true);
            if (st) |*t| window.edgeStepEnd(t.read() / std.time.ns_per_us);
            resizeTrace("size-end", hwnd);
            // T4019 (film knob): the pages go one step ahead of the next grow.
            window.predictViewerPages(hwnd);
            // Single-window mode (T3193): every size step re-arms the settle
            // timer, so the parked workspaces are laid out once, at the size
            // the window comes to rest at - not on every drag tick.
            if (window.app.workspaces.count() > 1)
                _ = w32.SetTimer(hwnd, PARKED_RELAYOUT_TIMER_ID, workspace_host.resize_settle_ms, null);
            return 0;
        },
        w32.WM_MOVE => {
            // Top-level move: child surface HWNDs do NOT receive WM_MOVE
            // (their position relative to the parent is unchanged), but the
            // scrollbar is a screen-positioned popup that must follow its
            // owner. Reposition every surface's scrollbar across all tabs
            // so hidden tabs don't surface a stale position when activated.
            for (0..window.tab_count) |i| {
                var it = window.tab_trees[i].iterator();
                while (it.next()) |entry| {
                    const surface = entry.view.surface() orelse continue;
                    if (surface.scrollbar) |sb| _ = sb.repositionAndResize();
                }
            }
            // The dim overlays are screen-positioned popups too (T74).
            window.updateDimOverlays();
            return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        w32.WM_GETMINMAXINFO => {
            // Apply user-configured size limits if any. lparam points
            // to a MINMAXINFO the OS will consult for resize clamping.
            if (window.min_track_w > 0 or window.min_track_h > 0 or
                window.max_track_w > 0 or window.max_track_h > 0)
            {
                const mmi: *w32.MINMAXINFO = @ptrFromInt(@as(usize, @bitCast(lparam)));
                if (window.min_track_w > 0) mmi.ptMinTrackSize.x = window.min_track_w;
                if (window.min_track_h > 0) mmi.ptMinTrackSize.y = window.min_track_h;
                if (window.max_track_w > 0) mmi.ptMaxTrackSize.x = window.max_track_w;
                if (window.max_track_h > 0) mmi.ptMaxTrackSize.y = window.max_track_h;
                return 0;
            }
            // No limits → fall through to DefWindowProc.
            return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        w32.WM_WINDOWPOSCHANGING => {
            // DefWindowProc first: it clamps the new size to the min/max track
            // size, and the panes must be laid out for the size that lands.
            const wp: *const w32.WINDOWPOS = @ptrFromInt(@as(usize, @bitCast(lparam)));
            window.edgeStepBegin(wp);
            window.noteEdgeMotion(wp);
            const r = w32.DefWindowProcW(hwnd, msg, wparam, lparam);
            window.prelayoutForPos(wp);
            // T4154: a held grow keeps a latch out of the frame change.
            window.growLatchGuard(hwnd);
            return r;
        },
        w32.WM_WINDOWPOSCHANGED => {
            // The frame change has just happened (T3968): what the pre-layout
            // held goes up now, before DefWindowProc sends the `WM_SIZE` -
            // on a grow's opening steps, one compose later (T4229).
            window.openingHold(hwnd);
            window.releaseFrameHold(hwnd);
            return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        w32.WM_ENTERSIZEMOVE => {
            window.in_size_loop = true;
            window.grow_latch_steps = 0;
            if (window.tab_count > 0) {
                var it = window.tab_trees[window.active_tab].iterator();
                while (it.next()) |entry| {
                    if (entry.view.surface()) |s| s.in_live_resize = true;
                    if (entry.view.viewer()) |v| v.in_size_loop = true;
                }
            }
            // The desk paints on a canvas that holds still under the drag (T2577).
            // A size burst that was holding one hands it to the drag (T2986).
            _ = w32.KillTimer(hwnd, SIZE_BURST_TIMER_ID);
            _ = window.desk_burst.settle();
            window.pane_desk.liveResize(true);
            if (window.sidebar) |sb| {
                window.edge_stats.card_allocs0 = sb.card.allocs;
                window.edge_stats.card_paints0 = sb.card.paints;
            }
            return 0;
        },
        w32.WM_EXITSIZEMOVE => {
            window.in_size_loop = false;
            window.releaseFrameHold(hwnd);
            window.edgeDragEnded();
            // The release (T2623): every grid the edge held takes its size now,
            // once - nothing if the last rest already gave it.
            if (window.edge_sizing) {
                window.edge_sizing = false;
                window.syncDragHolds(false);
            }
            if (window.tab_count > 0) {
                var it = window.tab_trees[window.active_tab].iterator();
                while (it.next()) |entry| {
                    if (entry.view.surface()) |s| s.endLiveResize();
                    if (entry.view.viewer()) |v| v.settleMove();
                }
                // The tree panes' regions the drag left as they were (T2593),
                // and a held viewer's that no release cut (T2516).
                if (window.noredir or window.frame_region_owed) {
                    window.frame_region_owed = false;
                    window.cutCardRegions();
                }
            }
            // The drag's canvas goes, and the desk is laid out for the window
            // again on the next paint (T2577). A move never left the window's
            // own size, and has nothing to lay out again.
            window.dropDeskCanvas(hwnd);
            // The shadow layers the drag kept on the desk go back up (T4075).
            if (window.tree_shadows_held) {
                window.tree_shadows_held = false;
                const area = window.deskRect();
                _ = w32.InvalidateRect(hwnd, &area, 0);
            }
            // T85: the user finished an interactive resize/move — remember
            // the outer size. Drag-to-top ("aero snap" maximize) can zoom
            // the window before this arrives, so read the live state and
            // keep the WM_SIZE transition tracker in sync.
            const zoomed = w32.IsZoomed(hwnd) != 0;
            window.was_maximized = zoomed;
            window.savePlacement(zoomed);
            return 0;
        },
        w32.WM_CLOSE => {
            // Title-bar X / Alt+F4 / close_all_windows land here. Confirm
            // once for the whole window if any tab has a running process.
            // window.close() then marks every pane's session CLOSE (T89e).
            //
            // A Shift-click on the X (T1806) arrives with the flag up: it is
            // read and lowered first, so it can only ever apply to this close.
            const skip = window.skip_disconnect_prompt;
            window.skip_disconnect_prompt = false;
            if (!window.confirmCloseIfNeededOpts(skip)) return 0;
            window.close();
            return 0;
        },
        w32.WM_QUERYENDSESSION => {
            // Logoff / shutdown / reboot (T89e), and since T1204 an installer
            // asking us to close so it can replace our files: allow it (return
            // TRUE). This is an app-EXIT path, NOT a user window-close — we
            // deliberately do NOT mark sessions CLOSE here, so the local agent
            // keeps its pinned sessions + ring snapshots and they re-attach on
            // the next launch. (WM_QUERYENDSESSION never routes through
            // window.close.)
            return 1;
        },
        w32.WM_ENDSESSION => {
            // The session is ending; the process is about to die. Sessions
            // survive because the agent owns the PTYs and we sent no CLOSE.
            // Flush the layout manifest NOW (synchronously — there may be no
            // more message pump) so re-attach restores the window geometry
            // after the logoff/reboot (T89f).
            //
            // wParam FALSE means the session end was cancelled after we agreed
            // to it; nothing is ending, so there is nothing to flush and
            // certainly nothing to exit.
            if (wparam == 0) return 0;
            // The last write before the session ends, so the screens must be
            // current (T412) — this is what a post-reboot restore paints. And
            // it must be ON DISK before we return (T3106): the Restart Manager
            // branch below exits the process, and a logoff ends it from outside.
            window.app.flushSessionLayout();

            // T1686: a logoff or shutdown ends this process from outside once
            // we return, so this is the last moment it can say why.
            exit_reason.recordExit("session-end");

            // T1204: when this is the RESTART MANAGER closing us for an
            // installer, somebody is WAITING on this process to end — and an
            // app that says "yes I can close" and then keeps running is worse
            // than one that refuses, because the installer waits out its
            // timeout and falls back to files-in-use (or to demanding a
            // reboot) anyway. A logoff needs none of this: Windows terminates
            // us itself, and exiting early would only race the rest of the
            // shutdown, so this is deliberately narrowed to the RM case.
            if (restart_manager.isCloseAppRequest(@bitCast(lparam))) {
                log.info("restart manager asked us to close for an update; exiting", .{});
                // T1208: leave word for the relaunch, so the user is told why
                // their windows just blinked out and back.
                App.recordUpdateClose(window.app.core_app.alloc, .installer);
                exit_reason.recordExit("restart-manager");
                std.process.exit(0);
            }
            return 0;
        },
        w32.WM_DESTROY => {
            // The resize trace's ring goes out with the window (T2600).
            if (resize_trace.armed) {
                _ = w32.KillTimer(hwnd, RESIZE_TRACE_FLUSH_TIMER_ID);
                resize_trace.armed = false;
            }
            resize_trace.flush();
            // A property left on a destroyed window leaks its entry (T1536).
            _ = w32.RemovePropW(hwnd, DRAG_CURSOR_PROP);
            // A screen reader may hold the strips' provider long after this
            // (T2122): from here on it answers "element not available".
            if (window.strip_uia_root) |r| {
                window.strip_uia_root = null;
                r.detach();
            }
            _ = w32.SetWindowLongPtrW(hwnd, w32.GWLP_USERDATA, 0);
            window.onDestroy();
            return 0;
        },
        w32.WM_PAINT => {
            window.paintWindow();
            return 0;
        },
        // The same chrome, drawn into a DC somebody else owns — which is how
        // an acceptance script photographs this window without the photo
        // tearing (T835/T940).
        //
        // `Get-TestWindowPixels` captures through
        // `PrintWindow(PW_RENDERFULLCONTENT)` by default, and that asks DWM
        // for an ASYNCHRONOUS copy of the composited surface: three
        // back-to-back captures of one UNCHANGED window put the end of the
        // same row at 1062, 1283 and 1179 px while the app's own paint was
        // byte-identical every time. A whole P0 investigation went looking for
        // that in the layout code. `-Sync` is `PrintWindow` with no flags,
        // which is this message and nothing else, so the window draws the
        // frame itself before the call returns.
        //
        // A handler going missing here does not fail loudly in the app — it
        // quietly puts every pixel assertion over this window back onto a
        // capture that measures noise. The harness makes that visible from its
        // side: the capture bitmap is pre-filled with a sentinel colour, and
        // one that comes back entirely sentinel is a hard failure rather than
        // a blank frame handed to an assertion.
        w32.WM_PRINTCLIENT => {
            if (wparam == 0) return 0;
            // The caller's DC wants the desk's pixels, visual or not (T2509).
            window.desk_printing = true;
            defer window.desk_printing = false;
            window.paintChromeInto(@ptrFromInt(wparam));
            return 0;
        },
        w32.WM_COMMAND => {
            const notification: u16 = @intCast((wparam >> 16) & 0xFFFF);
            const control_id: u16 = @intCast(wparam & 0xFFFF);
            // Tab rename Edit lost focus — commit (standard Win32
            // convention, matches Explorer file rename and Edge tabs).
            // Esc still cancels via the message-loop intercept that
            // catches VK_ESCAPE before it reaches the Edit.
            if (control_id == RENAME_EDIT_ID and notification == w32.EN_KILLFOCUS) {
                window.finishTabRename();
                return 0;
            }
            return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        w32.WM_SETFOCUS => {
            // Forward keyboard focus to the active child surface.
            // Without this, keyboard input stays on the parent and
            // is never delivered to the terminal. Never into a strip of a
            // collapsed row (T2127, Mac `windowDidBecomeKey`): the pane on
            // show nearest it takes the caret instead.
            if (window.tab_count == 0) return 0;
            const tab = window.active_tab;
            const was = window.tab_active_pane[tab];
            const pane = window.caretPaneOnShow(tab);
            if (pane != was) {
                window.tab_active_pane[tab] = pane;
                log.info("activation moved the caret off a folded strip", .{});
            }
            if (pane.surface()) |s| {
                if (s.hwnd) |h| App.deferSetFocus(h); // T48: defer out of WndProc
            } else if (pane != was) {
                if (pane.hwnd()) |h| App.deferSetFocus(h);
            }
            return 0;
        },
        // Deliberately still "erased nothing" (T155). Painting the divider
        // bands from here was tried and REVERTED: it regressed
        // pane-banner.ps1 (the banner overlay is a layered window above this
        // area, and erase-time painting into the parent DC disturbs its
        // composite). It is also unnecessary — the panes and the band now
        // TILE the content area, so a moved band's old pixels are covered by
        // a child window and there is no parent-owned region left to hold a
        // stale line. The band itself is painted in WM_PAINT and after layout.
        w32.WM_ERASEBKGND => return 1,
        // A capture taken away mid-drag (Alt+Tab, a system modal, a menu) is
        // not a drop: there was no button-up, so the drag CANCELS rather than
        // committing wherever the pointer happened to be (T1531).
        w32.WM_CAPTURECHANGED => {
            if (window.rearrange_drag != null) window.endRearrangeDrag(false);
            // The sidebar's gutter drag ends where it stands (T2265).
            window.endSidebarEdgeDrag();
            // A grip drag keeps what it has folded so far (T2124): there is
            // no snapshot to cancel to that the user would recognise, and a
            // drag left armed would go on resizing with no button held.
            if (window.grip_drag != null) window.endGripDrag();
            // The divider drags the same way (T2130): the ratio already
            // follows the pointer live, so the drag ends where it stands.
            // Both end functions clear their flag before ReleaseCapture, so
            // the WM_CAPTURECHANGED that re-enters here is a no-op.
            if (window.hero_divider_drag) window.heroEndDividerDrag();
            if (window.dragging_split) window.endDividerDrag();
            return 0;
        },
        w32.WM_LBUTTONDOWN => {
            const x: i32 = @as(i16, @truncate(lparam & 0xFFFF));
            const y: i32 = @as(i16, @truncate((lparam >> 16) & 0xFFFF));
            // The gutter beside the pinned sidebar resizes it (T2265).
            if (window.onSidebarEdge(x, y)) {
                if (window.sidebar) |sb| {
                    sb.gutterDragBegin(hwnd, x, y);
                    window.refreshSidebarEdge();
                    return 0;
                }
            }
            if (window.heroHitDivider(x, y)) {
                window.heroStartDividerDrag(x);
                return 0;
            }
            if (window.hitTestDivider(x, y)) |hit| {
                window.startDividerDrag(hit.handle, hit.layout);
                return 0;
            }
            // A tucked pane's strip: a click brings it forward (T2109), a
            // press that travels picks the pane up (T2120).
            if (window.stackStripAt(x, y)) |view| {
                window.beginStripDrag(view, x, y);
                return 0;
            }
            // A stack grip drags (T2124). After the strips: a grip's band is
            // wider than its gutter, and where it reaches a strip the strip's
            // click is the one meant.
            if (window.hitTestStackGrip(x, y)) |hit| {
                window.startGripDrag(hit, x, y);
                return 0;
            }
            // A press inside a pane header belongs to the header (T1530) and
            // is CLAIMED here, so it can never fall through to the chrome
            // underneath. The drag (T1531) and the pop-out button (T1538) are
            // both arms on this one hit.
            if (window.hitTestRearrangeHeader(x, y)) |hit| {
                log.debug("pane header press part={s} style={?}", .{ @tagName(hit.part), window.headerStyle() });
                switch (hit.part) {
                    // T1538 landed the relocation this button asks for, so
                    // the press now does it rather than being swallowed.
                    // On the pane header (T4273) the button is the close.
                    // It may free the pane and the window: nothing after it.
                    .button => if (window.headerStyle() == .pane)
                        window.paneHeaderClose(hit.view)
                    else
                        window.popOutPane(hit.view),
                    // The banner's (i) (T4274): show or hide it.
                    .info => if (hit.view.surface()) |s| s.toggleBannerShown(),
                    // The ... (T4280): the pane's menu, under the button.
                    // Runs a command that may free the pane and the window:
                    // nothing after it.
                    .more => window.openPaneHeaderMenu(hit.view, null),
                    // The whole band is the drag surface (T1531). The press
                    // only ARMS the drag — nothing moves and nothing is
                    // previewed until the pointer passes the threshold, so a
                    // click on a header stays a click.
                    .drag => {
                        window.beginRearrangeDrag(hit.view, x, y);
                        if (window.rearrange_drag) |*d| d.header = true;
                    },
                    // A tab (T4304, T4314): a drag source of its own - the
                    // press arms a drag of THAT pane, on show or behind it,
                    // and a press that never travels is a click on the tab,
                    // which brings it on show with the caret.
                    .tab => if (hit.tab) |t| {
                        window.beginRearrangeDrag(t, x, y);
                        if (window.rearrange_drag) |*d| {
                            d.header = true;
                            d.tab_press = true;
                        }
                    },
                    // A tab's close (T4304): closes that tab's pane as the
                    // header's close does. May free the pane and window.
                    .tab_close => if (hit.tab) |t| window.paneHeaderClose(t),
                    .none => {},
                }
                return 0;
            }
            if (window.inTabBar(y)) {
                // A click is an answer to "which tab" — the cwd tooltip
                // (T447) has nothing left to add.
                window.tabTipHide();
                window.handleTabBarClick(@truncate(x), @truncate(window.toStripY(y)));
            }
            return 0;
        },
        w32.WM_LBUTTONUP => {
            window.clearCaptionPress();
            if (window.rearrange_drag != null) {
                window.endRearrangeDrag(true);
                return 0;
            }
            if (window.sidebarEdgeDragging()) {
                // The release lands where the last move did.
                const x: i32 = @as(i16, @truncate(lparam & 0xFFFF));
                const y: i32 = @as(i16, @truncate((lparam >> 16) & 0xFFFF));
                if (window.sidebar) |sb| sb.gutterDragMove(hwnd, x, y);
                window.endSidebarEdgeDrag();
                return 0;
            }
            if (window.hero_divider_drag) {
                window.heroEndDividerDrag();
                return 0;
            }
            if (window.dragging_split) {
                window.endDividerDrag();
                return 0;
            }
            if (window.grip_drag != null) {
                window.endGripDrag();
                return 0;
            }
            if (window.drag_tab >= 0) {
                window.drag_tab = -1;
                window.drag_active = false;
                _ = w32.ReleaseCapture();
                return 0;
            }
            // Hero carousel: clicking a thumbnail selects it (the Mac
            // selects on mouse-up inside a tile).
            if (window.tab_count > 0 and window.tab_hero_active[window.active_tab]) {
                const x: i32 = @as(i16, @truncate(lparam & 0xFFFF));
                const y: i32 = @as(i16, @truncate((lparam >> 16) & 0xFFFF));
                if (HeroCarousel.hitTest(window, x, y)) |index| {
                    window.heroSelect(@intCast(index));
                    return 0;
                }
            }
            return 0;
        },
        w32.WM_LBUTTONDBLCLK => {
            const x: i32 = @as(i16, @truncate(lparam & 0xFFFF));
            const y: i32 = @as(i16, @truncate((lparam >> 16) & 0xFFFF));
            // Double-click the hero divider: reset the carousel ratio to
            // the configured share (the hero's counterpart of evening out a
            // tree divider's panes). T2590: that is `macos-hero-carousel-ratio`,
            // and the reset hands the tab back to it, so the next activation
            // re-seeds from config again as if the divider was never dragged.
            if (window.heroHitDivider(x, y)) {
                window.seedHeroCarousel(window.active_tab, false);
                window.tab_hero_resized[window.active_tab] = false;
                window.layoutSplits();
                if (window.hwnd) |h| _ = w32.InvalidateRect(h, null, 0);
                return 0;
            }
            // Double-click on tab bar starts inline rename
            if (window.inTabBar(y)) {
                for (0..window.tab_count) |i| {
                    const rect = window.tab_rects[i];
                    if (rect.right <= rect.left) continue;
                    if (x >= rect.left and x < rect.right) {
                        window.startTabRename(i);
                        return 0;
                    }
                }
                return 0;
            }
            // Double-click a tree divider: even out the panes across it - every
            // split laid out its way - and leave the other direction as set
            // (T2285, Mac 6362115c8). Setting just this split to 0.5 gave
            // three panes in a row 50/25/25.
            if (window.hitTestDivider(x, y)) |hit| {
                window.equalizeSplitsOnly(hit.layout);
                return 0;
            }
            // Double-click a grip between two stacked cards: even out the run
            // on show, folded blades keeping their strips (T2409, Mac
            // 7e2d0a9da `evenRun`). The second press arrives here, not at
            // WM_LBUTTONDOWN, so it never starts a grip drag.
            if (window.hitTestStackGrip(x, y)) |hit| {
                window.evenStackRun(hit);
                return 0;
            }
            // Double-click a pane header's band: the pane minimizes into a
            // blade when it is at an end of its row's run (T4281, Mac
            // `minimizePane`); elsewhere the first press already focused it.
            // Its buttons keep their own clicks.
            if (window.headerStyle() == .pane) if (window.hitTestRearrangeHeader(x, y)) |hit| {
                // The tab on show is the band's (T4304, Mac `tabClicked`).
                const on_band = hit.part == .drag or
                    (hit.part == .tab and if (hit.tab) |t| !pane_tabs.isInactive(t) else false);
                if (on_band) {
                    if (!window.minimizePane(hit.view)) log.info("pane header double-click focuses only (not at a run's end)", .{});
                }
                return 0;
            };
            return 0;
        },
        w32.WM_RBUTTONUP => {
            const x: i16 = @truncate(lparam & 0xFFFF);
            const y: i16 = @truncate((lparam >> 16) & 0xFFFF);
            if (window.inTabBar(y)) {
                window.handleTabBarRightClick(x, @truncate(window.toStripY(y)));
                return 0;
            }
            // A right-click anywhere on a pane header opens its ... menu
            // (T4280, Mac), at the pointer. May free the pane and window.
            if (window.headerStyle() == .pane) if (window.hitTestRearrangeHeader(x, y)) |hit| {
                // A tab's menu is its own pane's (T4304, Mac).
                window.openPaneHeaderMenu(hit.tab orelse hit.view, .{ .x = x, .y = y });
                return 0;
            };
            return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        w32.WM_MOUSEMOVE => {
            const x: i32 = @as(i16, @truncate(lparam & 0xFFFF));
            const y: i32 = @as(i16, @truncate((lparam >> 16) & 0xFFFF));
            if (window.rearrange_drag != null) {
                window.updateRearrangeDrag(x, y);
                return 0;
            }
            if (window.sidebarEdgeDragging()) {
                if (window.sidebar) |sb| sb.gutterDragMove(hwnd, x, y);
                return 0;
            }
            if (window.hero_divider_drag) {
                window.heroUpdateDividerDrag(x);
                return 0;
            }
            if (window.dragging_split) {
                window.updateDividerDrag(x, y);
                return 0;
            }
            if (window.grip_drag != null) {
                window.updateGripDrag(x, y);
                return 0;
            }
            // Handle tab drag reorder
            if (window.drag_tab >= 0) {
                const xi16: i16 = @truncate(x);
                const dx = if (xi16 > window.drag_start_x) xi16 - window.drag_start_x else window.drag_start_x - xi16;
                if (!window.drag_active and dx > 5) {
                    window.drag_active = true;
                }
                if (window.drag_active and window.tab_count > 1) {
                    // Tab slots are uniform (T202 removed the last-tab
                    // remainder rule), so the first tab's rect gives both the
                    // slot width AND the strip's left inset — the inset is
                    // why this cannot assume the run starts at x = 0.
                    const from: usize = @intCast(window.drag_tab);
                    const first = window.tab_rects[0];
                    const first_w = first.right - first.left;
                    if (first_w <= 0) return 0;
                    var target: usize = 0;
                    for (0..window.tab_count) |i| {
                        const slot_left = first.left + @as(i32, @intCast(i)) * first_w;
                        const slot_mid = slot_left + @divTrunc(first_w, 2);
                        if (x >= slot_mid) {
                            target = i;
                        }
                    }
                    // Clamp to valid range
                    if (target >= window.tab_count) target = window.tab_count - 1;
                    if (target != from) {
                        window.moveTabTo(from, target);
                        window.drag_tab = @intCast(target);
                        if (window.hwnd) |h| _ = w32.UpdateWindow(h);
                    }
                }
                return 0;
            }
            // T737: every move answers "is the pointer in the strip", not just
            // the ones that land in it — walking down into a pane leaves the
            // strip without ever raising WM_MOUSELEAVE.
            window.setPointerInStrip(window.inTabBar(y));
            window.setSidebarEdgeHover(!window.inTabBar(y) and window.onSidebarEdge(x, y));
            if (window.inTabBar(y)) {
                window.handleTabBarMouseMove(@truncate(x), @truncate(window.toStripY(y)));
                // Leaving the content area upward is a divider un-hover: the
                // pointer never crosses WM_MOUSELEAVE to get here. The pane
                // headers un-hover for the same reason (T1530).
                window.setDividerHover(null);
                window.setGripHover(null);
                window.updateRearrangeHover(x, y);
            } else if (window.tab_count > 0 and window.tab_hero_active[window.active_tab]) {
                window.heroMouseMove(x, y);
            } else {
                window.updateDividerHover(x, y);
                // The pane headers live in the same band the dividers do
                // (T1530), so they track the same move.
                window.updateRearrangeHover(x, y);
            }
            return 0;
        },
        w32.WM_MOUSEWHEEL => {
            // Wheel over the owner-painted carousel scrolls it. The
            // message lands here (not on a child surface) via Win10+
            // hover routing; wheel coords are SCREEN coords.
            var pt: w32.POINT = .{
                .x = @as(i16, @truncate(lparam & 0xFFFF)),
                .y = @as(i16, @truncate((lparam >> 16) & 0xFFFF)),
            };
            _ = w32.ScreenToClient(hwnd, &pt);
            const raw: i16 = @bitCast(@as(u16, @intCast((wparam >> 16) & 0xFFFF)));
            if (window.heroWheel(pt.x, pt.y, raw)) return 0;
            return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        w32.WM_SETCURSOR => {
            var pt: w32.POINT = undefined;
            if (w32.GetCursorPos_(&pt) != 0) {
                if (window.hwnd) |h| _ = w32.ScreenToClient(h, &pt);
                // A live pane drag owns the pointer wherever it is (T1536).
                // Normally the capture keeps this message away for the whole
                // drag; this arm covers the moments it does not.
                if (window.rearrange_drag) |d| {
                    if (d.active) {
                        if (rearrange_header.cursorFor(true, .none)) |c| {
                            if (w32.LoadCursorW(null, c.idc())) |hc| _ = w32.SetCursor(hc);
                        }
                        return 1;
                    }
                }
                // The gutter beside the pinned sidebar is its sizer (T2265).
                if (window.sidebarEdgeDragging() or window.onSidebarEdge(pt.x, pt.y)) {
                    if (w32.LoadCursorW(null, w32.IDC_SIZEWE)) |hc| _ = w32.SetCursor(hc);
                    return 1;
                }
                if (window.heroHitDivider(pt.x, pt.y) or window.hero_divider_drag) {
                    if (w32.LoadCursorW(null, split_geometry.HERO_DIVIDER_CURSOR.idc())) |cursor| {
                        _ = w32.SetCursor(cursor);
                    }
                    return 1;
                }
                if (window.hitTestDivider(pt.x, pt.y)) |hit| {
                    // Which glyph is a named, tested decision (T228) rather
                    // than a conditional here: no on-box test can read the
                    // cursor off a background desktop, so a swap would be
                    // invisible to the whole acceptance suite.
                    const cursor_id: usize = split_geometry.dividerCursor(switch (hit.layout) {
                        .horizontal => .horizontal,
                        .vertical => .vertical,
                    }).idc();
                    if (w32.LoadCursorW(null, cursor_id)) |cursor| {
                        _ = w32.SetCursor(cursor);
                    }
                    return 1;
                }
                // A strip is a button (Mac's pointing hand, T2109).
                if (window.grip_drag == null and window.stackStripAt(pt.x, pt.y) != null) {
                    if (w32.LoadCursorW(null, w32.IDC_HAND)) |hc| _ = w32.SetCursor(hc);
                    return 1;
                }
                // A stack grip resizes along its row, like a divider (T2124).
                const grip_dir: ?pane_stack_layout.Direction = if (window.grip_drag) |g|
                    g.direction
                else if (window.hitTestStackGrip(pt.x, pt.y)) |hit| hit.direction else null;
                if (grip_dir) |dir| {
                    const cursor_id: usize = split_geometry.dividerCursor(switch (dir) {
                        .horizontal => .horizontal,
                        .vertical => .vertical,
                    }).idc();
                    if (w32.LoadCursorW(null, cursor_id)) |cursor| _ = w32.SetCursor(cursor);
                    return 1;
                }
                // Over a pane header's grab surface: the pointer says the
                // band moves before the user tries it — Mac's open hand
                // (T1536). The pop-out button keeps the arrow.
                const part: rearrange_header.Hit = if (window.hitTestRearrangeHeader(pt.x, pt.y)) |hit| hit.part else .none;
                if (rearrange_header.cursorFor(false, part)) |c| {
                    if (w32.LoadCursorW(null, c.idc())) |hc| _ = w32.SetCursor(hc);
                    return 1;
                }
            }
            return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        w32.WM_MOUSELEAVE => {
            window.handleTabBarMouseLeave();
            window.heroMouseLeave();
            window.setDividerHover(null);
            window.setGripHover(null);
            window.setStripHover(null);
            window.setSidebarEdgeHover(false);
            return 0;
        },
        w32.WM_ACTIVATE => {
            const activated = @as(u16, @truncate(wparam & 0xFFFF));
            // T3272: name what activated the window, so a reported focus
            // steal ("hovering brought it forward") can be read off the log.
            // A high bit in GetAsyncKeyState means the button is down now.
            if (activated != w32.WA_INACTIVE) {
                const held = w32.GetAsyncKeyState(0x01) < 0 or // VK_LBUTTON
                    w32.GetAsyncKeyState(0x02) < 0 or // VK_RBUTTON
                    w32.GetAsyncKeyState(0x04) < 0; // VK_MBUTTON
                const cause = window_active.activationCause(activated, held);
                log.info("window activated hwnd={x} cause={s} input_desktop={}", .{
                    @intFromPtr(hwnd),
                    @tagName(cause),
                    w32.onInputDesktop(),
                });
                // The cause the log could not explain: say who was calling,
                // what the pointer was over, and who lost activation, so the
                // next reproduction names the trigger.
                if (cause == .program_no_button) {
                    const prev: ?w32.HWND = if (lparam != 0) @ptrFromInt(@as(usize, @bitCast(lparam))) else null;
                    activation_trace.logSteal(hwnd, prev);
                }
            }
            // The sidebar every window shares: take what changed while
            // another window was in use (T2336).
            if (activated != w32.WA_INACTIVE) window.paneSidebarCatchUp();
            // T2909: the busy light and the sidebar sheen move only in the
            // window in use, so both directions start or still them.
            const now_active = activated != w32.WA_INACTIVE;
            if (now_active != window.activated) {
                window.activated = now_active;
                window.inUseChanged();
            }
            // Raised over what covered it: present now, not at the next
            // visibility poll (T2914). Free when it was not hidden.
            if (now_active and window.occluded) window.refreshOcclusion();
            // T1163: the restore brings the last-focused window back first,
            // so the layout has to learn which one that is. The sync is
            // debounced, so alt-tabbing costs one capture, not one per switch.
            if (activated != w32.WA_INACTIVE and !window.is_quick_terminal) {
                window.last_activated_ms = std.time.milliTimestamp();
                window.app.markLayoutDirty();
            }
            // Either direction: a window brought forward over this one sends
            // the column no leave, so its hover is asked again (T2341).
            if (window.sidebar) |sb| sb.queueHoverResync(activated != w32.WA_INACTIVE);
            // Either direction: a viewer's contents card weights its selected
            // row by this window's activation and cannot hear it itself.
            window.repaintViewerCardsForActivation();
            // Either direction: this is the event at which a stray topmost
            // overlay becomes visible as "the background window's banner is
            // over the foreground", so it is the event that must heal it
            // (T142). Idempotent and cheap when nothing is wrong.
            window.healOverlayZOrders();
            if (activated == w32.WA_INACTIVE and window.is_quick_terminal) {
                if (window.app.quick_terminal) |qt| {
                    qt.onFocusLost();
                }
                return 0;
            }
            return w32.DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        else => return w32.DefWindowProcW(hwnd, msg, wparam, lparam),
    }
}

test "T228: split_geometry's divider cursor ids ARE the OS's IDC_* values" {
    // The other half of `DividerCursor`'s trade. `split_geometry` carries the
    // numbers so its tests run in every lane (no OS imports); this lane is
    // where the numbers meet the constants `WM_SETCURSOR` actually loads, so a
    // drift between the two is a red test rather than a wrong glyph nobody can
    // observe on a background desktop.
    try std.testing.expectEqual(w32.IDC_SIZEWE, split_geometry.DividerCursor.size_we.idc());
    try std.testing.expectEqual(w32.IDC_SIZENS, split_geometry.DividerCursor.size_ns.idc());
    try std.testing.expectEqual(w32.IDC_SIZEWE, split_geometry.HERO_DIVIDER_CURSOR.idc());
}

test "T1536: rearrange_header's drag cursor id IS the OS's IDC_SIZEALL" {
    try std.testing.expectEqual(w32.IDC_SIZEALL, rearrange_header.Cursor.move.idc());
}

test "T1524: rearrange mode forces the tab strip, and only while it is on" {
    // `auto` on a single-tab window that draws its own caption is the case
    // that hides the strip, and it is also the case where a rearrange drag
    // has nowhere to drop a pane for another tab. So this pair is the whole
    // point of the override.
    const hidden: TabBarInputs = .{
        .show_config = .auto,
        .tab_count = 1,
        .custom_caption = true,
    };
    try std.testing.expect(!tabBarShouldShow(hidden));

    var rearranging = hidden;
    rearranging.rearrange_mode = true;
    try std.testing.expect(tabBarShouldShow(rearranging));

    // `never` is an explicit opt-out and the mode overrides it too - a drop
    // target you cannot see is the same defect whichever setting hid it.
    var never_on: TabBarInputs = .{
        .show_config = .never,
        .tab_count = 3,
        .custom_caption = true,
    };
    try std.testing.expect(!tabBarShouldShow(never_on));
    never_on.rearrange_mode = true;
    try std.testing.expect(tabBarShouldShow(never_on));

    // The quick terminal has no strip at all and the mode does not give it
    // one: it is a single-surface drop-down, so there is nothing to arrange.
    try std.testing.expect(!tabBarShouldShow(.{
        .show_config = .always,
        .tab_count = 1,
        .custom_caption = true,
        .is_quick_terminal = true,
        .rearrange_mode = true,
    }));

    // T3182: a single-window-mode workspace has no tabs to show, whatever
    // the config or the mode says - unless the strip is its only menu host.
    try std.testing.expect(!tabBarShouldShow(.{
        .show_config = .always,
        .tab_count = 1,
        .custom_caption = true,
        .rearrange_mode = true,
        .workspace = true,
    }));
    try std.testing.expect(tabBarShouldShow(.{
        .show_config = .never,
        .tab_count = 1,
        .custom_caption = false,
        .workspace = true,
    }));

    // And nothing about the ordinary answers moved.
    try std.testing.expect(tabBarShouldShow(.{
        .show_config = .auto,
        .tab_count = 2,
        .custom_caption = true,
    }));
    try std.testing.expect(tabBarShouldShow(.{
        .show_config = .auto,
        .tab_count = 1,
        .custom_caption = false,
    }));
}

test "T1420: a panel titled by a device id adopts the name a listing gives it" {
    const entries = [_]machine_cache.Entry{
        .{ .id = "dev-abc", .name = "Studio PC" },
        .{ .id = "dev-host", .name = "", .hostname = "studio-host" },
        .{ .id = "dev-blank", .name = "" },
    };

    // Opened from the window before anything named the machine: renamed.
    const by_id: ActivityMonitor.Source = .{ .remote = .{ .id = "dev-abc", .name = "dev-abc" } };
    try std.testing.expectEqualStrings("Studio PC", activity_machines.sourceRename(by_id, &entries).?);

    // The directory's hostname fallback names it too, the way the window's
    // pill is named (`machine_cache.nameFor`).
    const host: ActivityMonitor.Source = .{ .remote = .{ .id = "dev-host", .name = "dev-host" } };
    try std.testing.expectEqualStrings("studio-host", activity_machines.sourceRename(host, &entries).?);

    // Already showing that name: nothing to do (no retitle churn per listing).
    const done: ActivityMonitor.Source = .{ .remote = .{ .id = "dev-abc", .name = "Studio PC" } };
    try std.testing.expect(activity_machines.sourceRename(done, &entries) == null);

    // A listing that names it with nothing, or does not list it, is not
    // evidence the current name is wrong.
    const blank: ActivityMonitor.Source = .{ .remote = .{ .id = "dev-blank", .name = "Old" } };
    try std.testing.expect(activity_machines.sourceRename(blank, &entries) == null);
    const absent: ActivityMonitor.Source = .{ .remote = .{ .id = "127.0.0.1:47913", .name = "127.0.0.1:47913" } };
    try std.testing.expect(activity_machines.sourceRename(absent, &entries) == null);

    // Local is never renamed.
    try std.testing.expect(activity_machines.sourceRename(.local, &entries) == null);

    // A name too long to hold whole keeps the old title rather than clipping.
    const long = "y" ** (ActivityMonitor.max_source_label + 1);
    const long_entries = [_]machine_cache.Entry{.{ .id = "dev-abc", .name = long }};
    try std.testing.expect(activity_machines.sourceRename(by_id, &long_entries) == null);

    // relayLabel: the id stands in for an empty or oversized name.
    try std.testing.expectEqualStrings("dev-abc", activity_machines.relayLabel("", "dev-abc"));
    try std.testing.expectEqualStrings("dev-abc", activity_machines.relayLabel(long, "dev-abc"));
    try std.testing.expectEqualStrings("Studio PC", activity_machines.relayLabel("Studio PC", "dev-abc"));
}
