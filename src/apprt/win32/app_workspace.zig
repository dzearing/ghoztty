const App = @import("App.zig");

const std = @import("std");
const thread_stack = @import("../../os/thread_stack.zig");
const apprt = @import("../../apprt.zig");
const configpkg = @import("../../config.zig");
const CoreApp = @import("../../App.zig");
const CoreSurface = @import("../../Surface.zig");
const internal_os = @import("../../os/main.zig");
const font_discovery = @import("../../font/main.zig").discovery;
const AgentIntegration = @import("AgentIntegration.zig");
const WhatsNewWindow = @import("WhatsNewWindow.zig");
const ShortcutGuideWindow = @import("ShortcutGuideWindow.zig");
const SettingsWindow = @import("SettingsWindow.zig");
const relay_suspend = @import("../../remote/relay_suspend.zig");
const AgentIntegrationsDialog = @import("AgentIntegrationsDialog.zig");
const ConfirmDialog = @import("ConfirmDialog.zig");
const pane_restart = @import("pane_restart.zig");
const restart_shell = @import("restart_shell.zig");
const DarkMode = @import("DarkMode.zig");
const bell_audio = @import("bell_audio.zig");
const PathInstaller = @import("PathInstaller.zig");
const ArpOrphanSweep = @import("ArpOrphanSweep.zig");
const IpcRegistry = @import("IpcRegistry.zig");
const IpcServer = @import("IpcServer.zig");
const IpcSessionAwait = @import("ipc_session_await.zig");
const MachineChooser = @import("MachineChooser.zig");
const SessionRoster = @import("SessionRoster.zig");
const window_title_owner = @import("window_title_owner.zig");
const hero_math = @import("hero_math.zig");
const SessionCpuProbe = @import("SessionCpuProbe.zig");
const ChooserLoad = @import("chooser_load_conn.zig");
const SessionRosterProbe = @import("SessionRosterProbe.zig");
const DirectoryProbe = @import("DirectoryProbe.zig");
const relay_directory = @import("../../remote/relay_directory.zig");
const relay_signin = @import("../../remote/relay_signin.zig");
const RestoreAllLocal = @import("RestoreAllLocal.zig");
const RestoreAllRelay = @import("RestoreAllRelay.zig");
const ActivityMonitor = @import("ActivityMonitor.zig");
const RelayAccountRow = @import("RelayAccountRow.zig");
const ShareMachineRow = @import("ShareMachineRow.zig");
const brush_cache = @import("brush_cache.zig");
const system_colors = @import("system_colors.zig");
const RenameDialog = @import("RenameDialog.zig");
const BannerDialog = @import("BannerDialog.zig");
const QuickTerminal = @import("QuickTerminal.zig");
const FrameClock = @import("FrameClock.zig");
const lab_plant = @import("lab_plant.zig");
const window_mode = @import("window_mode.zig");
const workspace_host = @import("workspace_host.zig");
const switch_timing = @import("switch_timing.zig");
const handoff_profile = @import("handoff_profile.zig");
const pane_layer_fade = @import("pane_layer_fade.zig");
const PaneView = @import("PaneView.zig");
const CloseUndo = @import("CloseUndo.zig");
const Surface = @import("Surface.zig");
const Scrollbar = @import("Scrollbar.zig");
const BannerOverlay = @import("BannerOverlay.zig").BannerOverlay;
const ViewerPane = @import("ViewerPane.zig");
const ViewerNavBar = @import("ViewerNavBar.zig");
const ViewerFindBar = @import("ViewerFindBar.zig");
const ViewerTOCPanel = @import("ViewerTOCPanel.zig");
const webview2 = @import("webview2.zig");
const Window = @import("Window.zig");
const PaneSidebar = @import("PaneSidebar.zig");
const desk_palette = @import("desk_palette.zig");
const pane_sidebar_order = @import("pane_sidebar_order.zig");
const pane_sidebar = @import("pane_sidebar.zig");
const pane_sidebar_window_order = @import("pane_sidebar_window_order.zig");
const pane_sidebar_add = @import("pane_sidebar_add.zig");
const window_pane_sidebar = @import("window_pane_sidebar.zig");
const dial_failure = @import("dial_failure.zig");
const relay_dial = @import("../../remote/relay_dial.zig");
const relay_signout = @import("relay_signout.zig");
const relay_manifest_mod = @import("relay_manifest.zig");
const RelayWindowRestore = @import("RelayWindowRestore.zig");
const tcp_dial = @import("../../remote/tcp_dial.zig");
const LocalAgent = @import("LocalAgent.zig");
const MachineConnectionPool = @import("MachineConnectionPool.zig");
const remote_connection = @import("../../remote/connection.zig");
const protocol = @import("../../remote/protocol.zig");
const tab_color = @import("tab_color.zig");
const color_math = @import("color_math.zig");
const clipboard_open = @import("clipboard_open.zig");
const IpcHandlers = @import("IpcHandlers.zig");
const SplitTree = @import("../../datastruct/split_tree.zig").SplitTree;
const update_check = @import("update_check.zig");
const update_badge = @import("update_badge.zig");
const install_location = @import("install_location.zig");
const update_apply = @import("update_apply.zig");
const update_auto_apply = @import("update_auto_apply.zig");
const update_install = @import("update_install.zig");
const quit_deadline = @import("quit_deadline.zig");
const update_sbs = @import("update_sbs.zig");
const msi_migrate = @import("msi_migrate.zig");
const config_watch = @import("config_watch.zig");
const update_reopen = @import("update_reopen.zig");
const app_restart = @import("app_restart.zig");
const update_progress = @import("update_progress.zig");
const UpdateProgress = @import("UpdateProgress.zig");
const install_prepare = @import("install_prepare.zig");
const install_maintenance = @import("install_maintenance.zig");
const install_restart = @import("install_restart.zig");
const utf16_text = @import("utf16_text.zig");
const tray_notify = @import("tray_notify.zig");
const remote_session = @import("remote_session.zig");
const display_state = @import("display_state.zig");
const occlusion = @import("occlusion.zig");
const low_power = @import("../../renderer/low_power.zig");
const comp_overlay = @import("../../renderer/comp_overlay.zig");
const msg_timer = @import("msg_timer.zig");
const orphan_notify = @import("orphan_notify.zig");
const exit_reason = @import("exit_reason.zig");
const exit_ledger = @import("../../os/exit_ledger.zig");
const crash_reopen = @import("crash_reopen.zig");
const crash_auto_send = @import("crash_auto_send.zig");
const hang_watchdog = @import("hang_watchdog.zig");
const crash = @import("../../crash/main.zig");
const palette_order = @import("palette_order.zig");
const session_layout = @import("session_layout.zig");
const pane_stash = @import("pane_stash.zig");
const pane_tabs = @import("pane_tabs.zig");
const layout_refresh = @import("layout_refresh.zig");
const layout_cost = @import("layout_cost.zig");
const layout_blobs = @import("layout_blobs.zig");
const restore_frame = @import("restore_frame.zig");
const window_placement = @import("window_placement.zig");
const agent_recovery = @import("agent_recovery.zig");
const restore_retry = @import("restore_retry.zig");
const restore_pacing = @import("restore_pacing.zig");
const restore_pane_verdict = @import("restore_pane_verdict.zig");
const resolve_defer = @import("resolve_defer.zig");
const persistence_notice = @import("persistence_notice.zig");
const restore_placeholder = @import("restore_placeholder.zig");
const startup_window_rule = @import("startup_window.zig");
const RemoteReconnect = @import("RemoteReconnect.zig");
const remote_reconnect = @import("remote_reconnect.zig");
const agent_upgrade = @import("agent_upgrade.zig");
const release_notes_bundle = @import("release_notes_bundle.zig");
const job_escape = @import("job_escape.zig");
const relaunch_guard = @import("relaunch_guard.zig");
const job_spawn = @import("job_spawn.zig");
const restart_manager = @import("restart_manager.zig");
const orphan_endpoint = @import("orphan_endpoint.zig");
const hung_owner = @import("hung_owner.zig");
const url_scheme = @import("url_scheme.zig");
const provenance = @import("provenance.zig");
const about_links = @import("about_links.zig");
const open_url_seam = @import("open_url_seam.zig");
const host_defaults = @import("host_defaults.zig");
const gui_pump = @import("gui_pump.zig");
const startup_error = @import("startup_error.zig");
const surface_reap = @import("surface_reap.zig");
const surface_window_role = @import("surface_window_role.zig");
const class_redraw = @import("class_redraw.zig");
const resize_paint = @import("resize_paint.zig");
const window_active = @import("window_active.zig");
const translate_policy = @import("translate_policy.zig");
const hero_snap_schedule = @import("hero_snap_schedule.zig");
const w32 = @import("win32.zig");
const build_config = @import("../../build_config.zig");
const input = @import("../../input.zig");
const terminal = @import("../../terminal/main.zig");
const app_lifecycle = @import("app_lifecycle.zig");
const app_launch = @import("app_launch.zig");
const app_layout_capture = @import("app_layout_capture.zig");
const app_layout_sync = @import("app_layout_sync.zig");
const app_restore = @import("app_restore.zig");
const app_restore_deferred = @import("app_restore_deferred.zig");
const app_restore_build = @import("app_restore_build.zig");
const app_agent_upgrade = @import("app_agent_upgrade.zig");
const app_agent_recovery = @import("app_agent_recovery.zig");

const WM_APP_SHOW_WORKSPACE = App.WM_APP_SHOW_WORKSPACE;
const log = App.log;

/// The gradient for a window the user opens BY HAND - Ctrl+Shift+N, the New
/// Window menu item or palette command (T1832; Mac a516200d2
/// `PaneDeskVariant.forNewWindow`): in the elevated style it gets its own
/// random one, the same as `+new-window --color=random`, so side-by-side
/// windows are easy to tell apart - unless `macos-window-gradient = ocean`
/// (T2589, Mac 92ab0c9f1), which leaves it on the shared ocean desk. Read at
/// the moment of opening, so a config change applies to new windows only.
/// Programmatic, moved and restored windows never call this; the flat style
/// has no desk to vary.
pub fn newWindowDeskVariant(self: *const App) ?desk_palette.Variant {
    return desk_palette.Variant.forNewWindow(
        switch (self.config.@"macos-pane-style") {
            .elevated => .elevated,
            .flat => .flat,
        },
        switch (self.config.@"macos-window-gradient") {
            .random => .random,
            .ocean => .ocean,
        },
    );
}

/// The pane sidebar's header + and a project header's (T2323; Mac
/// `newWindowFromSidebar`): exactly Ctrl+Shift+N from `parent`'s focused pane
/// - its working directory (per `window-inherit-working-directory`), a random
/// gradient, a remote parent's machine, its opacity toggle - whichever window
/// holds the keyboard. `title` pins the new window's title, as `+new-window
/// --title` does. Raised and focused: a manual surface, never the CLI's
/// background default.
pub fn newWindowFromSidebar(self: *App, parent: *Window, title: ?[]const u8) void {
    const variant = self.newWindowDeskVariant();
    const window: *Window = if (parent.remote_machine != null)
        self.openRemoteWindowFrom(parent, .{ .desk_variant = variant }) catch |err| {
            log.warn("sidebar new window on remote parent failed err={}", .{err});
            return self.showRemoteOpenFailed(parent, err);
        }
    else local: {
        // The core inherits from the FOCUSED pane, which for a project's +
        // is not the group's first window: name the directory instead.
        const alloc = self.core_app.alloc;
        var cwd: ?[]u8 = null;
        defer if (cwd) |c| alloc.free(c);
        if (apprt.surface.shouldInheritWorkingDirectory(.window, &self.config) and parent.tab_count > 0) {
            if (parent.tab_active_pane[parent.active_tab].surface()) |s| {
                cwd = s.livePwd(alloc) orelse if (s.pwd) |p| alloc.dupe(u8, p) catch null else null;
            }
        }
        const overrides: Surface.Overrides = .{ .working_directory = cwd };
        break :local self.createWindow(.{
            .force_opaque = parent.isForcedOpaque(),
            .desk_variant = variant,
            .surface_overrides = if (cwd != null) &overrides else null,
        }) catch |err| {
            log.err("sidebar new window failed err={}", .{err});
            return;
        };
    };
    if (title) |t| window.setTitleOverride(t);
    log.info("pane sidebar new window remote={} titled={}", .{ parent.remote_machine != null, title != null });
}

/// Create, track, and populate a new Window (with its first tab). Shared by
/// the .new_window action and the IPC server.
pub fn createWindow(self: *App, opts: Window.InitOptions) !*Window {
    // Refuse before allocating a window or registering its IPC target: a new
    // terminal cannot probe WGL while another pane's device is resetting.
    if (opts.viewer_open == null and @import("../../renderer/gl_robust.zig").recovering())
        return error.GraphicsDeviceRecovering;
    const window = try self.createEmptyWindow(opts);
    errdefer {
        self.forgetWorkspace(window);
        _ = self.windows.pop();
        window.deinit();
        self.core_app.alloc.destroy(window);
    }
    // `--view` (T374): the window's one pane is a viewer, not a terminal. It
    // goes through the same `addTab` bookkeeping — a viewer is a normal tab, so
    // there is no second tab-creation path to keep in step.
    if (opts.viewer_open) |open| {
        _ = try window.addViewerTab(open);
    } else {
        _ = try window.addTab();
    }
    self.presentWorkspace(window, !opts.background);
    return window;
}

// ---- Single-window mode (T3191) ---------------------------------------------

/// The hidden top-level parked workspaces' panes live under. Null only when
/// it cannot be made, in which case nothing parks (the caller keeps or gets a
/// window of its own).
pub fn parkHost(self: *App) ?w32.HWND {
    if (self.park_host) |h| return h;
    self.park_host = w32.CreateWindowExW(
        w32.WS_EX_TOOLWINDOW,
        std.unicode.utf8ToUtf16LeStringLiteral("STATIC"),
        std.unicode.utf8ToUtf16LeStringLiteral("ghoztty park host"),
        w32.WS_POPUP | w32.WS_CLIPCHILDREN,
        0,
        0,
        1,
        1,
        null,
        null,
        self.hinstance,
        null,
    );
    if (self.park_host == null) log.warn("workspace park host could not be created", .{});
    return self.park_host;
}

/// The first terminal window opened while none is open reads
/// `macos-window-mode` again (T3212, `window_mode.relatchIdle`): the resident
/// instance with no window looks quit to the user, so this window is their
/// next launch, and a mode chosen in Settings takes effect here. Never while
/// any terminal window - shown, parked, or a closed workspace waiting out its
/// undo - is still built for the old mode, nor inside a destructive agent
/// refresh, whose empty window list is about to be rebuilt as it was.
pub fn relatchWindowModeIfIdle(self: *App) void {
    if (self.agent_refresh_depth > 0) return;
    for (self.windows.items) |w| {
        if (!w.is_quick_terminal) return;
    }
    if (self.workspaces.count() != 0) return;
    if (self.close_undo.closedWorkspaceCount() != 0) return;
    const now = self.config.@"macos-window-mode";
    if (window_mode.relatchIdle(now)) |old| {
        log.info("window mode: {s} -> {s} (re-read with no window open)", .{ @tagName(old), @tagName(now) });
    }
}

/// Asked before a window is built (Mac `startsParked`): in single-window mode
/// every window but the first is a workspace that starts with no HWND. Always
/// false in `separate` mode and for the quick terminal.
pub fn workspaceStartsParked(self: *App, opts: Window.InitOptions) bool {
    if (!window_mode.isSingle() or opts.is_quick_terminal) return false;
    if (!self.workspaces.startsParked()) return false;
    return self.parkHost() != null;
}

/// A new workspace's first presentation (Mac `present`), once its first tab
/// is in. `activate`: a manual open or `--focus` puts it on show; a
/// programmatic open leaves it parked behind the one on show.
pub fn presentWorkspace(self: *App, window: *Window, activate: bool) void {
    switch (self.workspaces.present(window, activate)) {
        .not_managed, .own_window_background, .promote_background => {},
        // Parked from birth: laid out at the shared window's size (T3193,
        // Mac `prepareParkedContent`), so its terminals have the grid they
        // will have on show; the pass leaves every pane held (T3192) - its
        // fresh surfaces start out drawing, and nobody can see them.
        .stay_parked => {
            window.layoutSplits();
            PaneSidebar.refreshScopes(self.windows.items, null);
        },
        .show => _ = self.showWorkspace(window),
    }
}

/// Put a workspace on show (Mac `WorkspaceHost.show`): the one on show
/// surrenders the shared window and `target` adopts it. In `separate` mode,
/// or for a window that is not a workspace, it is nothing. Returns whether
/// `target` now has the window.
pub fn showWorkspace(self: *App, target: *Window) bool {
    switch (self.workspaces.show(target)) {
        .refused => return false,
        .already, .own_window => return target.hwnd != null,
        .load_first => return false,
        .hand_off => |ho| {
            const park = self.parkHost() orelse return false;
            // Mac `leavingShade`: the adopter fades from it (T3183).
            const leaving = ho.from.desk_variant;
            // What a switch costs (T3304, PA-W20): the two halves timed
            // apart, so a regression names the side that grew.
            handoff_profile.begin();
            const t0 = std.time.Instant.now() catch null;
            const given = ho.from.surrenderWindow(park) orelse {
                log.warn("workspace hand-off: the one on show had no window", .{});
                return false;
            };
            const t1 = std.time.Instant.now() catch null;
            ho.to.adoptWindow(given.hwnd, given.bound, leaving);
            PaneSidebar.refreshScopes(self.windows.items, null);
            self.refreshWindowActivity();
            self.markLayoutDirty();
            // The workspace pushed out of the retained set sleeps (T4636).
            for (self.windows.items) |w| w.evictIfCold();
            handoff_profile.lap(.after);
            if (t0) |a| if (t1) |b| if (std.time.Instant.now() catch null) |c| {
                // And whether the adopter's layout waited on its panes'
                // frames (T4363): it does not, since a parked workspace is
                // laid out at the window's size (T3193); a wait here would be
                // a regression worth a whole frame budget.
                const af = ho.to.adopt_frame;
                log.info("workspace hand-off surrender_us={d} adopt_us={d} total_us={d} adopt_resized={d} adopt_frame_waits={d} adopt_frame_timeouts={d}", .{
                    b.since(a) / std.time.ns_per_us,
                    c.since(b) / std.time.ns_per_us,
                    c.since(a) / std.time.ns_per_us,
                    af.resized,
                    af.waits,
                    af.timeouts,
                });
            };
            // And which step (T4635), so the fix lands where the time is.
            var steps_buf: [768]u8 = undefined;
            log.info("workspace hand-off steps {s}", .{handoff_profile.current.format(&steps_buf)});
            // And inside its biggest step, the adopt's show-tab pass (T4640).
            log.info("workspace hand-off show_tab {s}", .{handoff_profile.show.format(&steps_buf)});
            // And what it made the viewer pages redo (T4636): a retained
            // workspace coming back reads navs=0 wakes=0.
            var counts_buf: [384]u8 = undefined;
            log.info("workspace hand-off viewer work {s}", .{handoff_profile.counts.format(&handoff_profile.totals, &counts_buf)});
            // From the user's side (T4634): click to the vblank that can
            // carry the adopter's commit. Only a sidebar click is stamped.
            if (self.switch_clicked_qpc != 0) {
                const m = switch_timing.measure(self.switch_clicked_qpc);
                self.switch_clicked_qpc = 0;
                log.info("workspace switch timing click_to_commit_us={d} click_to_present_us={d} pane_fade_ms={d}", .{
                    m.click_to_commit_us,
                    m.click_to_present_us,
                    pane_layer_fade.duration_ms,
                });
            }
            return true;
        },
    }
}

/// New Window from `parent` (null: no window asked): the `new_window` action,
/// and in single-window mode `new_tab` too (T3182, Mac `newTab`: a new tab is
/// a new workspace). T68: from a REMOTE window it opens on the SAME machine
/// (fresh dial, inherited command/cwd - Mac `newWindowInheritingRemote`), and
/// a failed re-dial says so instead of silently opening a local window the
/// user would mistake for the remote one. A forced-opaque parent's new window
/// starts opaque too (upstream e5c31e8b3, #11583), and a window opened by
/// hand gets its own gradient (T1832).
pub fn newWindowFrom(self: *App, parent: ?*Window) void {
    if (parent) |pw| if (pw.remote_machine != null) {
        _ = self.openRemoteWindowFrom(pw, .{
            .desk_variant = self.newWindowDeskVariant(),
        }) catch |err| {
            log.warn("new window on remote parent failed err={}", .{err});
            self.showRemoteOpenFailed(pw, err);
        };
        return;
    };
    _ = self.createWindow(.{
        .force_opaque = if (parent) |pw| pw.isForcedOpaque() else false,
        .desk_variant = self.newWindowDeskVariant(),
    }) catch |err| {
        log.err("failed to create new window err={}", .{err});
    };
}

/// `goto_tab` in single-window mode (T3182; Mac `onGotoTab` over
/// `sidebarOrder`): there are no tabs, so previous/next/last/N walk the
/// workspaces in the pane sidebar's all-windows order, and going to one puts
/// it on show. `raw` is `apprt.action.GotoTab`'s value. Returns whether a
/// workspace other than `window` was put on show.
pub fn gotoWorkspaceTab(self: *App, window: *Window, raw: c_int) bool {
    var order: [pane_sidebar.max_heads]PaneSidebar.TabRef = undefined;
    const n = PaneSidebar.allWindowsOrder(self, &order);
    const at: ?usize = for (order[0..n], 0..) |r, i| {
        if (r.window == window) break i;
    } else null;
    const to = pane_sidebar_window_order.gotoTab(n, at, raw) orelse {
        log.info("goto_tab {d} over workspaces: nowhere else to go ({d} listed)", .{ raw, n });
        return false;
    };
    const dest = order[to].window;
    log.info("goto_tab {d} over workspaces: {d} -> {d} of {d} name={s}", .{ raw, at orelse n, to, n, dest.ipc_name orelse "?" });
    IpcHandlers.focusTarget(.{ .window = dest });
    return true;
}

/// Put a PARKED workspace on show on the next loop turn rather than now
/// (T3182): a click on its row in the pane sidebar's all-windows list. The
/// hand-off transfers sidebar ownership, so it must wait until the sidebar's
/// click callback has returned. The latest request wins; each request posts a
/// wake so a lost message cannot strand it. Extra wakes see a cleared slot.
/// Pointers are re-checked before use, never trusted.
pub fn showWorkspaceLater(self: *App, window: *Window, pane: ?*PaneView) void {
    self.pending_show = .{ .window = window, .pane = pane, .clicked_qpc = switch_timing.nowQpc() };
    const msg = self.msg_hwnd orelse {
        self.performPendingShow();
        return;
    };
    if (w32.PostMessageW(msg, WM_APP_SHOW_WORKSPACE, 0, 0) == 0) self.performPendingShow();
}

pub const PendingShow = struct { window: *Window, pane: ?*PaneView, clicked_qpc: u64 = 0 };

pub fn performPendingShow(self: *App) void {
    const req = self.pending_show orelse return;
    self.pending_show = null;
    // Asked again: the workspace (or the pane) may have closed meanwhile.
    if (!self.hasWindow(req.window) or req.window.closing) return;
    log.info("workspace switch from the sidebar name={s}", .{req.window.ipc_name orelse "?"});
    // The hand-off this click causes is timed from the click (T4634).
    self.switch_clicked_qpc = req.clicked_qpc;
    defer self.switch_clicked_qpc = 0;
    if (req.pane) |p| {
        if (req.window.tabIndexOfPane(p) != null) {
            IpcHandlers.focusTarget(.{ .pane = p });
            return;
        }
    }
    IpcHandlers.focusTarget(.{ .window = req.window });
}

/// Lay every PARKED workspace out at the shared window's current size (T3193;
/// Mac `WorkspaceHost.windowDidResize` -> `layoutParkedContent`): run once a
/// resize of the shared window has settled, so each is ready when shown. The
/// pass sizes the panes and leaves them held (`Window.layoutSplits`). Logs
/// what it did, the oracle for single-window-mode.ps1.
pub fn layoutParkedWorkspaces(self: *App, why: []const u8) void {
    var buf: [64]*Window = undefined;
    const parked = self.workspaces.parkedInto(&buf);
    // Each takes the shared sidebar's column first (T4535): a collapse, a
    // hide or a width drag in the one on show is a size change for them.
    var columns: usize = 0;
    for (parked) |w| {
        if (window_pane_sidebar.takeSharedColumnWhileParked(w)) columns += 1;
        w.layoutSplits();
    }
    log.info("parked workspaces laid out why={s} count={d} sidebar_columns={d} expanded={} hidden={} width={d:.0}", .{
        why,
        parked.len,
        columns,
        PaneSidebar.remembered.expanded,
        PaneSidebar.remembered.hidden,
        PaneSidebar.remembered.width_dip,
    });
}

/// Roll every workspace's activity up into the shared window's (Mac
/// `WorkspaceHost.refreshWindowActivity`, T3186). Called on every activity
/// change of a workspace, parked or not, and whenever membership or the one on
/// show changes. Logs a move, the oracle for single-window-mode.ps1.
pub fn refreshWindowActivity(self: *App) void {
    const rolled = self.workspaces.rolledUpActivity(self, workspaceActivity);
    if (rolled == self.window_activity) return;
    self.window_activity = rolled;
    log.info("window activity rolled up state={s} workspaces={d}", .{ @tagName(rolled), self.workspaces.count() });
}

pub fn workspaceActivity(_: *App, w: *Window) workspace_host.Activity {
    return switch (w.activityAggregate()) {
        .idle => .idle,
        .busy => .busy,
        .needs_input => .needs_input,
    };
}

/// What closing a workspace does to the shared window (T3184).
pub const WorkspaceClose = enum {
    /// Not a single-mode workspace, or the last one: close it as a window
    /// (its HWND is destroyed; `forgetWorkspace` then drops it).
    as_window,
    /// It closes without a window - it was parked, or it was on show and has
    /// just handed the window to the one shown before it. The caller tears
    /// the controller down without a DestroyWindow.
    in_place,
};

/// Close a workspace (Mac `WorkspaceHost.close`, T3184). The one on show
/// hands the window to the workspace shown before it, which adopts it at
/// once - the same HWND, so the window never blinks; a parked one closes in
/// place. Decided and carried out before the closing controller tears down,
/// so the adopter is on show by the time its panes go.
pub fn closeWorkspace(self: *App, window: *Window) WorkspaceClose {
    if (!self.workspaces.manages(window)) return .as_window;
    switch (self.workspaces.close(window)) {
        .not_managed, .close_window => return .as_window,
        .in_place => {
            log.info("workspace closed in place name={s}", .{window.ipc_name orelse "?"});
            self.refreshWindowActivity();
            return .in_place;
        },
        .hand_to => |next| {
            const park = self.parkHost() orelse return .in_place;
            if (window.surrenderWindow(park)) |given| {
                next.adoptWindow(given.hwnd, given.bound, window.desk_variant);
                PaneSidebar.refreshScopes(self.windows.items, null);
                log.info("workspace close handed the window to name={s}", .{next.ipc_name orelse "?"});
            } else if (next.hwnd == null) {
                // The one on show had no window to give: the next one loads
                // its own rather than staying parked under nothing.
                next.promoteToOwnWindow() catch |err| log.warn("workspace promotion failed err={}", .{err});
            }
            self.refreshWindowActivity();
            return .in_place;
        },
    }
}

/// A workspace whose last pane went while it was parked (T3184): nothing can
/// post it a WM_CLOSE, so it closes on the next loop turn - not from inside
/// the tree edit that emptied it.
pub fn closeParkedWorkspaceLater(self: *App, window: *Window) void {
    if (!self.forceCloseDeferred(.{ .window = window, .pane = null }))
        log.warn("parked workspace close could not be queued", .{});
}

/// A window leaving `windows` leaves the workspaces too (T3191). When it
/// held the shared window and others are still open, the most recently shown
/// one loads a window of its own (Mac `windowDidClose`), so the app never
/// sits with workspaces and nothing on screen.
pub fn forgetWorkspace(self: *App, window: *Window) void {
    if (!self.workspaces.manages(window)) return;
    defer self.refreshWindowActivity();
    const next = self.workspaces.windowDidClose(window, false) orelse return;
    if (next.hwnd != null) return;
    next.promoteToOwnWindow() catch |err| {
        log.warn("workspace promotion failed err={}", .{err});
        return;
    };
    self.workspaces.didLoadWindow(next);
}

test "T4656: a lost workspace wake does not strand a later destination" {
    const testing = std.testing;
    const hwnd = w32.CreateWindowExW(
        0,
        std.unicode.utf8ToUtf16LeStringLiteral("STATIC"),
        std.unicode.utf8ToUtf16LeStringLiteral(""),
        0,
        0,
        0,
        0,
        0,
        w32.HWND_MESSAGE,
        null,
        null,
        null,
    ) orelse return error.Win32Error;
    // Only this private HWND's show messages are drained; never pump the app.
    defer {
        var leftover: w32.MSG = undefined;
        while (w32.PeekMessageW(&leftover, hwnd, WM_APP_SHOW_WORKSPACE, WM_APP_SHOW_WORKSPACE, w32.PM_REMOVE) != 0) {}
        _ = w32.DestroyWindow(hwnd);
    }

    // These are identity-only destinations. If posting fails and synchronously
    // falls back to performPendingShow, the empty list rejects them safely.
    const app = try testing.allocator.create(App);
    defer testing.allocator.destroy(app);
    app.msg_hwnd = hwnd;
    app.pending_show = null;
    app.windows = .empty;
    const first = try testing.allocator.create(Window);
    defer testing.allocator.destroy(first);
    const second = try testing.allocator.create(Window);
    defer testing.allocator.destroy(second);

    app.showWorkspaceLater(first, null);
    try testing.expect(app.pending_show != null);
    try testing.expect(app.pending_show.?.window == first);
    var wake: w32.MSG = undefined;
    try testing.expect(w32.PeekMessageW(&wake, hwnd, WM_APP_SHOW_WORKSPACE, WM_APP_SHOW_WORKSPACE, w32.PM_REMOVE) != 0);
    try testing.expect(wake.hwnd == hwnd);
    try testing.expectEqual(WM_APP_SHOW_WORKSPACE, wake.message);
    // The first REAL wake was removed without dispatch; pending_show remains.
    try testing.expectEqual(@as(i32, 0), w32.PeekMessageW(&wake, hwnd, WM_APP_SHOW_WORKSPACE, WM_APP_SHOW_WORKSPACE, w32.PM_NOREMOVE));

    app.showWorkspaceLater(second, null);
    try testing.expect(app.pending_show != null);
    try testing.expect(app.pending_show.?.window == second);
    try testing.expect(w32.PeekMessageW(&wake, hwnd, WM_APP_SHOW_WORKSPACE, WM_APP_SHOW_WORKSPACE, w32.PM_REMOVE) != 0);
    try testing.expect(wake.hwnd == hwnd);
    try testing.expectEqual(WM_APP_SHOW_WORKSPACE, wake.message);
}

test "T4667: local override accepts only the currently owned connection" {
    var agent = LocalAgent.init(std.testing.allocator);
    defer agent.deinit();
    // Only pointer identity is used; neither fixture is read as a connection.
    // Clear the synthetic shared entry before agent.deinit (no fake teardown).
    const current = try std.testing.allocator.create(remote_connection.Connection);
    defer std.testing.allocator.destroy(current);
    const retired = try std.testing.allocator.create(remote_connection.Connection);
    defer std.testing.allocator.destroy(retired);
    var dialed: tcp_dial.Dialed = undefined;
    dialed.conn = current;
    agent.shared = dialed;
    defer agent.shared = null;
    agent.resolving = true; // A second resolve would not dial or spawn.

    try std.testing.expect((try windowLocalConnection(&agent, .{ .connection = current, .local_agent = true })) == current);
    try std.testing.expectError(error.StaleLocalAgentConnection, windowLocalConnection(&agent, .{ .connection = retired, .local_agent = true }));
    try std.testing.expect((try windowLocalConnection(&agent, .{ .connection = retired, .local_agent = false })) == null);
    agent.shared = null;
    try std.testing.expectError(error.StaleLocalAgentConnection, windowLocalConnection(&agent, .{ .connection = current, .local_agent = true }));
    try std.testing.expect((try windowLocalConnection(&agent, null)) == null);
}

fn windowLocalConnection(agent: *LocalAgent, first: ?Surface.Overrides.Remote) error{StaleLocalAgentConnection}!?*remote_connection.Connection {
    // The first pane already selected its transport. Resolving again can
    // synchronously rebuild other windows during handoff (T1473), leaving
    // this window and its first pane on different connections (T4667).
    if (first) |r| {
        if (!r.local_agent) return null;
        // Identity, not health: a temporarily disconnected shared link still
        // belongs to recovery. A replaced/retired link must never be recorded
        // on a new window, nor swapped for a freshly resolved one.
        if (agent.shared) |shared| {
            if (shared.conn == r.connection) return r.connection;
        }
        return error.StaleLocalAgentConnection;
    }
    return agent.sharedConnection();
}

/// The same, STOPPING before the first tab: a tracked, empty window waiting for
/// a pane to be put in it.
///
/// Split out for cross-window pane relocation (T1538), which has the pane
/// already — it is the live one being carried out of another window, with its
/// process and its agent session — and must NOT open a shell that would be torn
/// down a millisecond later. Every caller other than the pop-out is
/// `createWindow` above, which adds the tab and is the only shape the rest of
/// the app uses.
///
/// The window is SHOWN by `insertPaneAsTabAt` when its first tab arrives, so an
/// empty one is never on screen; a caller that fails to fill it must take it
/// back off `self.windows` and tear it down.
pub fn createEmptyWindow(self: *App, opts: Window.InitOptions) !*Window {
    const alloc = self.core_app.alloc;
    const window = try alloc.create(Window);
    errdefer alloc.destroy(window);
    if (!opts.is_quick_terminal) self.relatchWindowModeIfIdle();
    var init_opts = opts;
    init_opts.parked = self.workspaceStartsParked(opts);
    try window.init(self, init_opts);
    errdefer window.deinit();
    if (window_mode.isSingle() and !opts.is_quick_terminal) {
        try self.workspaces.admit(alloc, window, init_opts.parked);
        if (!init_opts.parked) self.workspaces.didLoadWindow(window);
    }
    errdefer _ = self.workspaces.windowDidClose(window, true);

    // Session persistence (T89d): route a fresh LOCAL window's surfaces through
    // the local agent so their processes survive this app (quit/crash/upgrade)
    // and can be re-attached (T89f). Only for a NON-remote window (a
    // `+new-remote-window` carries `surface_overrides.remote`, and its
    // tabs/splits inherit that cross-machine connection instead). Bounded +
    // non-fatal: a broken/unspawnable agent yields null and the window opens as
    // plain exec surfaces (`buildRemoteInherit` returns null → local ConPTY).
    // A CROSS-MACHINE remote window carries a `.remote` override with
    // `local_agent = false`; its tabs/splits inherit that connection, so it must
    // NOT also get a local agent. A LOCAL-agent first-pane override (T99, the
    // IPC `+new-window` path) has `local_agent = true` and does NOT count as
    // remote here — the window still needs `local_agent_conn` set so its later
    // tabs/splits inherit the same agent via `buildRemoteInherit`.
    if (self.config.@"session-persistence") {
        const first: ?Surface.Overrides.Remote = if (opts.surface_overrides) |ov|
            ov.remote
        else if (opts.restore_local_conn) |c|
            .{ .connection = c, .local_agent = true }
        else
            null;
        window.local_agent_conn = try windowLocalConnection(&self.local_agent, first);
        // T1693: no connection because the agent FAILED to start (this resolve,
        // or one in the cooldown before it) - the window's shells will not
        // survive a restart, and its first pane says so instead of passing for
        // a persisted one. Every other reason for null gets nothing here.
        if (first == null and window.local_agent_conn == null) {
            if (self.local_agent.failedStartCause()) |f| {
                window.pending_persistence_notice =
                    persistence_notice.bannerFor(persistence_notice.causeFromTag(@tagName(f)));
                if (window.pending_persistence_notice != null) log.warn(
                    "window opened without session persistence: the session agent {s}",
                    .{@tagName(f)},
                );
            }
        }
    }

    try self.windows.append(alloc, window);
    // A new window may be the first anybody can see (T2991).
    self.armVisibilityPoll();
    return window;
}

/// Is `window` still one of ours?
///
/// Asked by anything holding a `*Window` across time it does not control
/// (T1538: a pane drag records the window under the pointer and commits into
/// it when the button comes up, and that window can close in between). Pointer
/// identity is the whole test — a freed Window's slot is gone from this list
/// before its memory is reused.
pub fn hasWindow(self: *const App, window: *const Window) bool {
    for (self.windows.items) |w| {
        if (w == window) return true;
    }
    return false;
}

/// The live window a pane drop's `WindowRef` (its HWND) names, or null once
/// it has gone (T2449: a rail tile's window need not be a drop candidate).
pub fn windowByDropRef(self: *const App, ref: u64) ?*Window {
    if (ref == 0) return null;
    for (self.windows.items) |w| {
        const h = w.hwnd orelse continue;
        if (@intFromPtr(h) == ref) return w;
    }
    return null;
}

/// Cancel whichever window's pane drag is live (T1844). One drag at a time
/// exists - it holds the mouse capture - so the first one found is it.
pub fn cancelPaneDrag(self: *App) bool {
    for (self.windows.items) |w| {
        if (w.cancelPaneDrag()) return true;
        // A window or group held in a sidebar's all-windows list (T2337).
        if (w.sidebar) |sb| if (sb.cancelItemDrag()) return true;
    }
    return false;
}

/// Tear down a window from `createEmptyWindow` that never got its pane.
///
/// Not `Window.close`: that path marks every session in the window CLOSE, and
/// this window has no panes at all — the pane it was made for is still in the
/// window it came from. Nothing was ever shown, either, so there is no close
/// animation or confirmation to run.
pub fn discardEmptyWindow(self: *App, window: *Window) void {
    _ = self.workspaces.windowDidClose(window, true);
    for (self.windows.items, 0..) |w, i| {
        if (w != window) continue;
        _ = self.windows.orderedRemove(i);
        break;
    }
    window.deinit();
    self.core_app.alloc.destroy(window);
}
