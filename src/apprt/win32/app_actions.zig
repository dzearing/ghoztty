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
const app_workspace = @import("app_workspace.zig");
const app_remote = @import("app_remote.zig");

const Config = App.Config;
const applyRemoteEffects = App.applyRemoteEffects;
const deferSetFocus = App.deferSetFocus;
const effectsReducedWanted = App.effectsReducedWanted;
const log = App.log;


pub fn performAction(
    self: *App,
    target: apprt.Target,
    comptime action: apprt.Action.Key,
    value: apprt.Action.Value(action),
) !bool {
    switch (action) {
        .quit => {
            self.quit_requested = true;
            w32.PostQuitMessage(0);
            return true;
        },

        .new_window => {
            self.newWindowFrom(switch (target) {
                .app => null,
                .surface => |cs| cs.rt_surface.parent_window,
            });
            return true;
        },

        .set_title => {
            switch (target) {
                .app => {},
                .surface => |core_surface| {
                    const rt_surface = core_surface.rt_surface;
                    rt_surface.setTitle(value.title);
                },
            }
            return true;
        },

        .ring_bell => {
            // `bell-features` as Mac reads it (AppDelegate.ringBell, T1843):
            // `system` is the system alert sound - off by default, so a BEL
            // is silent unless asked for - and `attention` flashes the
            // taskbar button while the window is in the background.
            const features = self.config.@"bell-features";
            if (features.system) _ = w32.MessageBeep(0xFFFFFFFF);
            // `audio` plays the user's own sound file at its own volume
            // (T1890), alongside `system` when both are on, as on Mac.
            if (features.audio) if (self.config.@"bell-audio-path") |p| {
                const path = switch (p) {
                    .optional, .required => |s| s,
                };
                bell_audio.play(self.core_app.alloc, path, self.config.@"bell-audio-volume");
            };
            switch (target) {
                .app => {},
                .surface => |core_surface| {
                    // The pane remembers it rang, whatever is enabled: a
                    // stashed pane's sidebar row keeps a dot until it is
                    // looked at (Mac SurfaceView.bell).
                    core_surface.rt_surface.setBell(true);
                    if (!features.attention) return true;
                    // A parked workspace's bell flashes the shared window
                    // (T3186): a bell never pauses while parked.
                    if (core_surface.rt_surface.parent_window.attentionHwnd()) |win_hwnd| {
                        if (!w32.windowIsActive(win_hwnd)) {
                            var fwi: w32.FLASHWINFO = .{
                                .cbSize = @sizeOf(w32.FLASHWINFO),
                                .hwnd = win_hwnd,
                                .dwFlags = w32.FLASHW_ALL | w32.FLASHW_TIMERNOFG,
                                .uCount = 2,
                                .dwTimeout = 0,
                            };
                            _ = w32.FlashWindowEx(&fwi);
                        }
                    }
                },
            }
            return true;
        },

        .quit_timer => {
            switch (value) {
                .start => self.startQuitTimer(),
                .stop => self.stopQuitTimer(),
            }
            return true;
        },

        .config_change => {
            // Only the APP-scoped notification is app-wide work (T1590). The
            // core's `App.updateConfig` sends one `config_change` per surface
            // and then one for the app, and this arm used to run the whole
            // per-window rebuild (chrome theme, blur, dim overlays, divider
            // bands, two HFONTs recreated, tab bar) for every one of them: a
            // six-pane window rebuilt its chrome seven times per reload. The
            // surface's core has already taken its own derived config by the
            // time it notifies, and everything below reads the APP config,
            // which the app-scoped call that ends every hard reload delivers.
            //
            // It was also wrong, not just slow: a surface-only soft reload
            // (one surface's conditional color-scheme state flipped) carries
            // THAT surface's derived config, and cloning it into `self.config`
            // made one pane's conditional theme the app's config - the one new
            // windows and the chrome are built from. Mac's `configChange`
            // makes the same split: a surface target updates that surface
            // only.
            switch (target) {
                .surface => return true,
                .app => {},
            }
            log.debug("config_change applied app-wide windows={d}", .{self.windows.items.len});

            // Update our stored config with the new one.
            const policy_before = self.updatePolicy();
            if (value.config.clone(self.core_app.alloc)) |new_config| {
                self.config.deinit();
                self.config = new_config;
                self.noteUpdatePolicyChange(policy_before);

                // Recreate the background brush from the new config.
                if (self.bg_brush) |old_brush| {
                    _ = w32.DeleteObject(@ptrCast(old_brush));
                }
                const bg = new_config.background;
                self.bg_brush = w32.CreateSolidBrush(w32.RGB(bg.r, bg.g, bg.b));

                // Refresh DWM chrome (dark/light, caption color) on
                // every live window so a config reload that changes
                // the background color updates the title bar.
                for (self.windows.items) |w| w.onConfigChange();

                // The shortcut guide lists the live bindings (T2591).
                ShortcutGuideWindow.configChanged();
                // Settings re-reads the file, load order and live values
                // (T2675), so a change made anywhere shows on its rows.
                SettingsWindow.configChanged();

                // `macos-pane-sidebar` (T2588): a reload that CHANGES it
                // starts the shared sidebar over that way in every window;
                // one that leaves it alone keeps the user's toggles.
                if (PaneSidebar.applyStart(self.config.@"macos-pane-sidebar")) {
                    for (self.windows.items) |w| w.paneSidebarCatchUp();
                }

                // Keep USER menu dark mode in sync with the (possibly
                // changed) window-theme/background (T79).
                DarkMode.apply(
                    self.config.@"window-theme",
                    self.config.background,
                    Window.systemUsesLightTheme(),
                );

                // Re-register global hotkeys against the new keybinds.
                for (self.global_hotkeys.items) |hk| _ = w32.UnregisterHotKey(null, hk.id);
                self.global_hotkeys.clearRetainingCapacity();
                self.registerGlobalHotkey();

                // Update quick terminal config.
                if (self.quick_terminal) |qt| {
                    qt.onConfigChange(&self.config);
                }

                // What the whole reload left dirty (T765). Empty is the
                // measured, wanted answer; see `Window.logReloadUpdateRegion`
                // for why it is logged rather than asserted here.
                for (self.windows.items) |w| w.logReloadUpdateRegion();
            } else |err| {
                log.err("error updating app config err={}", .{err});
            }
            return true;
        },

        .toggle_fullscreen => {
            switch (target) {
                .app => {},
                .surface => |core_surface| {
                    core_surface.rt_surface.toggleFullscreen();
                },
            }
            return true;
        },

        .toggle_maximize => {
            switch (target) {
                .app => {},
                .surface => |core_surface| {
                    if (core_surface.rt_surface.parent_window.hwnd) |hwnd| {
                        if (w32.IsZoomed(hwnd) != 0) {
                            _ = w32.ShowWindow(hwnd, w32.SW_RESTORE);
                        } else {
                            _ = w32.ShowWindow(hwnd, w32.SW_MAXIMIZE);
                        }
                    }
                },
            }
            return true;
        },

        .close_window => {
            switch (target) {
                .app => {},
                .surface => |core_surface| {
                    // Close the entire window (all tabs), not just one tab.
                    // Confirm first if any tab still has a running process.
                    const win = core_surface.rt_surface.parent_window;
                    if (win.confirmCloseIfNeeded()) win.close();
                },
            }
            return true;
        },

        // The Settings window (T2675; Mac 9287de0ff): Ctrl+, / the menu bar's
        // Settings item / the palette's Open Config. App-scoped, like the
        // shortcut guide; the window it came from is where it centers. The
        // raw file stays one click away inside it ("Open Config File...").
        .open_config => {
            const owner: ?*Window = switch (target) {
                .surface => |core_surface| core_surface.rt_surface.parent_window,
                .app => if (self.core_app.focusedSurface()) |s|
                    s.rt_surface.parent_window
                else if (self.windows.items.len > 0)
                    self.windows.items[0]
                else
                    null,
            };
            SettingsWindow.open(self, owner);
            return true;
        },

        .scrollbar => {
            switch (target) {
                .app => {},
                .surface => |core_surface| {
                    core_surface.rt_surface.setScrollbar(value);
                },
            }
            return true;
        },

        .mouse_shape => {
            switch (target) {
                .app => {},
                .surface => |core_surface| {
                    core_surface.rt_surface.setMouseShape(value);
                },
            }
            return true;
        },

        .open_url => {
            self.openUrl(value.url);
            return true;
        },

        .mouse_over_link => {
            // Show the hovered URL in a small status bubble at the bottom
            // of the surface (cursor shape is handled by mouse_shape).
            switch (target) {
                .app => {},
                .surface => |core_surface| {
                    core_surface.rt_surface.setMouseOverLink(value.url);
                },
            }
            return true;
        },

        .start_search => {
            switch (target) {
                .app => {},
                .surface => |core_surface| {
                    core_surface.rt_surface.setSearchActive(true, value.needle);
                },
            }
            return true;
        },

        .end_search => {
            switch (target) {
                .app => {},
                .surface => |core_surface| {
                    core_surface.rt_surface.setSearchActive(false, "");
                },
            }
            return true;
        },

        .search_total => {
            switch (target) {
                .app => {},
                .surface => |core_surface| {
                    core_surface.rt_surface.setSearchTotal(value.total);
                },
            }
            return true;
        },

        .search_selected => {
            switch (target) {
                .app => {},
                .surface => |core_surface| {
                    core_surface.rt_surface.setSearchSelected(value.selected);
                },
            }
            return true;
        },

        .desktop_notification => {
            self.showDesktopNotification(target, value);
            return true;
        },

        .new_tab => {
            // Add a new tab to the parent window of the focused surface.
            switch (target) {
                .app => {},
                .surface => |core_surface| core_surface.rt_surface.parent_window.newTab(),
            }
            return true;
        },

        .close_tab => {
            switch (target) {
                .app => {},
                .surface => |core_surface| {
                    if (core_surface.rt_surface.pane_view) |pv| {
                        core_surface.rt_surface.parent_window.closeTabMode(value, pv);
                    }
                },
            }
            return true;
        },

        .goto_tab => {
            switch (target) {
                .app => {},
                .surface => |core_surface| {
                    // Previous/next tab steps the pane's own tabs first
                    // (T4304, Mac `Ghostty.App.gotoTab`): a place with
                    // several panes switches among them; a pane alone leaves
                    // the key to the window's tabs as before.
                    if (value == .previous or value == .next) if (core_surface.rt_surface.pane_view) |pv| {
                        if (core_surface.rt_surface.parent_window.stepPaneTab(pv, if (value == .next) 1 else -1)) return true;
                    };
                    _ = core_surface.rt_surface.parent_window.gotoTab(value);
                },
            }
            return true;
        },

        .set_tab_title => {
            switch (target) {
                .app => {},
                .surface => |core_surface| {
                    const rt = core_surface.rt_surface;
                    if (rt.pane_view) |pv| {
                        rt.parent_window.onPaneTitleChanged(pv, value.title);
                    }
                },
            }
            return true;
        },

        .move_tab => {
            switch (target) {
                .app => {},
                .surface => |core_surface| {
                    core_surface.rt_surface.parent_window.moveTab(value.amount);
                },
            }
            return true;
        },

        // The pane overview on this platform IS hero mode (T708): a
        // full-window carousel of every pane in the tab, each with its own
        // live thumbnail, with the selected one blown up beside it. This arm
        // used to return true and do nothing, which made a bound
        // `toggle_tab_overview` a dead key - the app claimed the chord from
        // every pane and then showed the user silence. Routing it here is
        // what makes the claim honest; the palette and menu already carry
        // the same thing under its own name ("Toggle Hero Mode"), so nothing
        // is added there.
        .toggle_tab_overview => switch (target) {
            .app => return false,
            .surface => |core_surface| {
                core_surface.rt_surface.parent_window.toggleHeroMode();
                return true;
            },
        },

        .initial_size => {
            switch (target) {
                .app => {},
                .surface => |core_surface| {
                    const win = core_surface.rt_surface.parent_window;
                    // Store as the window's default size — reset_window_size
                    // returns to it, and font-size changes recompute it (T66).
                    win.default_client_size = .{
                        .width = value.width,
                        .height = value.height,
                    };
                    // Apply live only at window setup. Later re-sends (a
                    // font-zoom recompute, a new tab's surface init) are
                    // store-only on Mac and GTK: they must not resize a
                    // window the user is already working in.
                    if (!win.initial_size_applied) {
                        win.initial_size_applied = true;
                        win.setClientSize(win.default_client_size.?);
                    }
                },
            }
            return true;
        },

        .reload_config => {
            // Reload config and push to the core, which triggers
            // config_change actions on the target surface(s).
            //
            // The target matters (GTK apprt semantics): a SURFACE-scoped
            // soft reload (e.g. one surface's color-scheme conditional
            // state changed) must re-derive ONLY that surface. Re-deriving
            // every surface from the app config would wipe per-surface
            // config overrides (`+new-remote-window --command` sets
            // `wait-after-command` on its surface only — a wipe made the
            // window close underneath the user when the command exited).
            const alloc = self.core_app.alloc;
            if (value.soft) {
                // Soft reload: re-apply existing config (for conditional
                // state changes).
                switch (target) {
                    .app => self.pushConfigToSurfaces(&self.config) catch |err| {
                        log.err("soft config reload error: {}", .{err});
                    },
                    // T1957: the one-pane push keeps that pane's own
                    // values, which the app config does not carry.
                    .surface => |core_surface| self.pushConfigToSurface(core_surface, &self.config),
                }
            } else {
                // Hard reload: read config from disk. The files are
                // fingerprinted BEFORE the read (T4071), so an edit that lands
                // while it runs still reads as new to the next re-check.
                const fp_before = self.configDiskFingerprint(&self.config);
                var new_config = Config.load(alloc) catch |err| {
                    log.err("failed to reload config: {}", .{err});
                    return true;
                };
                defer new_config.deinit();
                applyRemoteEffects(alloc, &new_config, effectsReducedWanted());
                self.pushConfigToSurfaces(&new_config) catch |err| {
                    log.err("config update error: {}", .{err});
                };
                self.rearmConfigWatch(&new_config, fp_before);

                // A hard reload re-parses the file: surface any
                // diagnostics like startup does (T69).
                const owner: ?*Window = switch (target) {
                    .surface => |core_surface| core_surface.rt_surface.parent_window,
                    .app => if (self.core_app.focusedSurface()) |s|
                        s.rt_surface.parent_window
                    else if (self.windows.items.len > 0)
                        self.windows.items[0]
                    else
                        null,
                };
                self.showConfigErrorsIfAny(&new_config, owner);
            }
            return true;
        },

        // Return false so the core draws its in-terminal child-exited UI
        // (press-any-key notice on clean exits, rich abnormal-exit
        // diagnostic with command + runtime). A modal MessageBox here both
        // suppressed that fallback (clean exit + wait-after-command showed
        // nothing) and blocked the GUI thread. A native non-modal banner
        // (Mac ChildExitedMessage parity) rides on the T35 pane-banner
        // infrastructure.
        .show_child_exited => return false,

        .toggle_window_decorations => {
            switch (target) {
                .app => {},
                .surface => |core_surface| {
                    core_surface.rt_surface.toggleWindowDecorations();
                },
            }
            return true;
        },

        .close_all_windows => {
            // Close every window (honoring confirm-close-surface), which is
            // distinct from `quit`: if a window's confirmation is declined,
            // the app stays up with that window. The quit timer starts on
            // its own once the last window is gone.
            //
            // Not undoable (T1874): the last window can never be parked, so
            // the app quits with it and the parked rest would end with it.
            // They end now instead of waiting on a timer nobody can answer.
            //
            // Iterate over a snapshot: Window.close destroys the HWND, whose
            // WM_DESTROY handler removes it from self.windows.
            const alloc = self.core_app.alloc;
            const snapshot = alloc.dupe(*Window, self.windows.items) catch |err| {
                log.err("close_all_windows: allocation failed err={}", .{err});
                return true;
            };
            defer alloc.free(snapshot);
            self.close_undo.bypass = true;
            defer self.close_undo.bypass = false;
            for (snapshot) |window| {
                if (window.confirmCloseIfNeeded()) window.close();
            }
            return true;
        },

        .toggle_background_opacity => {
            switch (target) {
                .app => {},
                .surface => |core_surface| {
                    // Per-pixel alpha on and off (T1787). Mac toggles only a
                    // window whose config is translucent in the first place.
                    // The toggle is its own flag (T1789), so a later config
                    // reload recomputes the mode without forgetting it.
                    if (self.config.@"background-opacity" >= 1.0) return true;
                    const window = core_surface.rt_surface.parent_window;
                    window.toggled_opaque = !window.toggled_opaque;
                    window.syncTranslucency();
                },
            }
            return true;
        },

        .goto_window => switch (target) {
            .app => return false,
            .surface => |core_surface| {
                self.gotoWindow(core_surface.rt_surface.parent_window, value);
                return true;
            },
        },

        .reset_window_size => {
            switch (target) {
                .app => {},
                .surface => |core_surface| {
                    // Return to the configured default (window-width/height
                    // × cell size, Mac returnToDefaultSize parity); 800×600
                    // only when the config never set one (T66). The viewer
                    // chord path reaches the same method (T682).
                    core_surface.rt_surface.parent_window.resetToDefaultSize();
                },
            }
            return true;
        },

        .copy_title_to_clipboard => {
            switch (target) {
                .app => {},
                .surface => |core_surface| {
                    if (core_surface.rt_surface.parent_window.hwnd) |_| {
                        // Get the window title and put it on the clipboard -
                        // the current one, held or shown (T2912).
                        var wbuf: [512]u16 = undefined;
                        const wtitle = core_surface.rt_surface.parent_window.currentTitle(&wbuf);
                        const wlen = wtitle.len;
                        if (wlen > 0) {
                            // 512 units can need 1536 bytes, so a long CJK
                            // title used to panic here — copying a title is
                            // the last thing that should end the app (T990).
                            var utf8_buf: [1024]u8 = undefined;
                            const utf8_len = utf16_text.toUtf8Truncating(&utf8_buf, wtitle);
                            if (utf8_len > 0) {
                                // Copy to clipboard via the core surface
                                const alloc = self.core_app.alloc;
                                const text = alloc.dupeZ(u8, utf8_buf[0..utf8_len]) catch return true;
                                defer alloc.free(text);
                                core_surface.rt_surface.setClipboard(
                                    .standard,
                                    &.{.{ .mime = "text/plain", .data = text }},
                                    false,
                                ) catch {};
                            }
                        }
                    }
                },
            }
            return true;
        },

        .render => {
            switch (target) {
                .app => {},
                .surface => |core_surface| {
                    if (core_surface.rt_surface.core_surface_ready) {
                        // An explicit request for a frame: present it even if
                        // nothing in the render state moved (T1935).
                        core_surface.rt_surface.core_surface.renderer_thread.force_frame.store(true, .release);
                        core_surface.rt_surface.core_surface.renderer_thread.wakeup.notify() catch {};
                    }
                },
            }
            return true;
        },

        // The pane's working directory changed (OSC 7 / shell integration).
        // Cache it on the rt surface so `+list` never has to take that
        // pane's renderer mutex to report it (T111b) — the same thing GTK
        // does with this action.
        .pwd => {
            switch (target) {
                .app => {},
                .surface => |core_surface| {
                    const surface = core_surface.rt_surface;
                    if (surface.core_surface_ready) {
                        surface.setPwd(value.pwd);
                        // T185: this action only ever fires on a REAL OSC 7
                        // report (the initial termio seed pushes no action),
                        // so its arrival is the signal that this shell
                        // tracks its cwd live and the OS-level fallback
                        // (`livePwd`) must stand down.
                        surface.pwd_reported = true;
                    }
                },
            }
            return true;
        },

        // A sequenced binding started, continued or resolved (T446). Each
        // pending key is appended to the pane's key-state model and shown as a
        // key cap in the pill at the pane's bottom; `.end` clears it.
        //
        // This used to be acknowledged and dropped, which meant a pane waiting
        // for the second half of a chord looked exactly like a pane that had
        // ignored the first half.
        .key_sequence => switch (target) {
            .app => return false,
            .surface => |core_surface| {
                const surface = core_surface.rt_surface;
                switch (value) {
                    .trigger => |t| surface.key_state_model.pushTrigger(t),
                    .end => surface.key_state_model.endSequence(),
                }
                surface.updateKeyStateIndicator();
                return true;
            },
        },

        // A key table was entered or left (T446). Tables NEST, so this is a
        // stack: `.activate` pushes, `.deactivate` pops one, `.deactivate_all`
        // clears — mirroring `Surface.keyboard.table_stack` in the core, which
        // the apprt never sees directly.
        .key_table => switch (target) {
            .app => return false,
            .surface => |core_surface| {
                const surface = core_surface.rt_surface;
                switch (value) {
                    .activate => |name| surface.key_state_model.activate(name),
                    .deactivate => surface.key_state_model.deactivate(),
                    .deactivate_all => surface.key_state_model.deactivateAll(),
                }
                surface.updateKeyStateIndicator();
                return true;
            },
        },

        // Undo/redo a pane or tab close (T1825; Mac's NSUndoManager). A
        // surface target scopes it to that window, as Mac's per-window undo
        // manager does; the app target takes the most recent close anywhere.
        // Nothing to undo answers "not performed".
        .undo => return self.close_undo.undo(switch (target) {
            .app => null,
            .surface => |core_surface| core_surface.rt_surface.parent_window,
        }),
        .redo => return self.close_undo.redo(switch (target) {
            .app => null,
            .surface => |core_surface| core_surface.rt_surface.parent_window,
        }),

        // Pane stash (T1827, main 597a193cc). A refused stash - the last
        // pane on screen - or an empty stash answers "not performed", the
        // Windows stand-in for Mac's beep, so the key is not swallowed.
        .stash_pane => switch (target) {
            .app => return false,
            .surface => |core_surface| {
                const pane = core_surface.rt_surface.pane_view orelse return false;
                pane.parentWindow().stashPane(pane) catch |err| {
                    log.info("stash_pane refused: {}", .{err});
                    return false;
                };
                return true;
            },
        },
        .restore_stashed_pane => switch (target) {
            .app => return false,
            .surface => |core_surface| return core_surface.rt_surface.parent_window.restoreTopStashedPane(),
        },

        // The pane sidebar (T1828, main 597a193cc): hide or show the column.
        // The Quick Terminal has none (Mac disables it there too), so the
        // binding falls through rather than claiming it did something.
        .toggle_pane_sidebar => switch (target) {
            .app => return false,
            .surface => |core_surface| {
                const window = core_surface.rt_surface.parent_window;
                if (window.is_quick_terminal) return false;
                window.togglePaneSidebar();
                return true;
            },
        },

        // The keyboard shortcut guide (T2591; Mac 1b7ebbcc8). App-scoped, so
        // it opens from a viewer pane or with no window at all; the window it
        // came from is where its Run button sends actions.
        .show_keyboard_shortcuts => {
            const owner: ?*Window = switch (target) {
                .surface => |core_surface| core_surface.rt_surface.parent_window,
                .app => if (self.core_app.focusedSurface()) |s|
                    s.rt_surface.parent_window
                else if (self.windows.items.len > 0)
                    self.windows.items[0]
                else
                    null,
            };
            ShortcutGuideWindow.open(self, owner);
            return true;
        },

        // A new font size moves the rows under a banner (T2707, Mac
        // `.onChange(of: cellSize)`): the band above the terminal is a whole
        // number of rows, so a pane with one re-lays out its window.
        .cell_size => switch (target) {
            .app => return true,
            .surface => |core_surface| {
                const rt = core_surface.rt_surface;
                if (rt.banner_overlay != null and rt.core_surface_ready) rt.parent_window.layoutSplits();
                return true;
            },
        },

        // Platform-specific actions that don't apply on Windows; we just
        // confirm receipt:
        .secure_input, // macOS EnableSecureEventInput
        .show_gtk_inspector, // GTK-only
        .show_on_screen_keyboard, // GTK/mobile
        .inspector, // Not yet implemented (debug overlay)
        .render_inspector, // Not yet implemented (debug overlay)
        => return true,

        // Read-only mode changed (T445). The core has already flipped
        // `core_surface.readonly`; all this has to do is let the pane
        // re-derive its badge from that state. It used to be acknowledged
        // and dropped, which is why a read-only pane on Windows was
        // indistinguishable from a wedged one.
        .readonly => switch (target) {
            .app => return false,
            .surface => |core_surface| {
                core_surface.rt_surface.updateReadonlyBadge();
                return true;
            },
        },

        // Sticky pane banner (T35): OSC 7778 / `+set-banner` / the editor
        // dialog all funnel through the core surface to here.
        .pane_banner => switch (target) {
            .app => return false,
            .surface => |core_surface| {
                const text: []const u8 = value.text;
                core_surface.rt_surface.setPaneBanner(
                    if (text.len == 0) null else text,
                );
                return true;
            },
        },

        .prompt_banner => switch (target) {
            .app => return false,
            .surface => |core_surface| {
                BannerDialog.open(core_surface.rt_surface);
                return true;
            },
        },

        .renderer_health => {
            // Surface a warning when the GPU renderer degrades so a frozen
            // display is explainable (macOS shows an in-window message).
            switch (value) {
                .healthy => {},
                .unhealthy => {
                    self.notif_desktop_surface_id = 0;
                    self.showDesktopNotificationText(
                        "Renderer Unhealthy",
                        "The GPU renderer is in an unhealthy state; terminal output may stop updating.",
                    );
                },
            }
            return true;
        },

        .progress_report => {
            // Reflect shell/TUI progress (OSC 9;4) in the pane itself - a light
            // circling its border, or a line across its top (T1899) - and on
            // the taskbar button, the Windows equivalent of the macOS Dock
            // progress. Gated on progress-style, as on Mac.
            if (!self.config.@"progress-style") return true;
            switch (target) {
                .app => {},
                .surface => |core_surface| {
                    core_surface.rt_surface.setProgress(.{
                        .state = switch (value.state) {
                            .remove => .remove,
                            .set => .set,
                            .@"error" => .@"error",
                            .indeterminate => .indeterminate,
                            .pause => .pause,
                        },
                        .progress = value.progress,
                    });
                    const hwnd = core_surface.rt_surface.parent_window.hwnd orelse
                        return true;
                    const tb = self.taskbarList() orelse return true;
                    switch (value.state) {
                        .remove => tb.SetProgressState(hwnd, w32.TBPF_NOPROGRESS),
                        .indeterminate => tb.SetProgressState(hwnd, w32.TBPF_INDETERMINATE),
                        .set => {
                            tb.SetProgressState(hwnd, w32.TBPF_NORMAL);
                            if (value.progress) |p| tb.SetProgressValue(hwnd, p, 100);
                        },
                        .@"error" => {
                            tb.SetProgressState(hwnd, w32.TBPF_ERROR);
                            if (value.progress) |p| tb.SetProgressValue(hwnd, p, 100);
                        },
                        .pause => {
                            tb.SetProgressState(hwnd, w32.TBPF_PAUSED);
                            if (value.progress) |p| tb.SetProgressValue(hwnd, p, 100);
                        },
                    }
                },
            }
            return true;
        },

        .color_change => {
            // Foreground/cursor changes (OSC 10/12) retint the themed
            // scrollbar overlay, which is drawn by us rather than the
            // renderer (T28). Palette entries need no chrome update.
            switch (value.kind) {
                .foreground => {
                    const fg: terminal.color.RGB = .{ .r = value.r, .g = value.g, .b = value.b };
                    for (self.windows.items) |w| {
                        for (0..w.tab_count) |i| {
                            var it = w.tab_trees[i].iterator();
                            while (it.next()) |entry| {
                                const surface = entry.view.surface() orelse continue;
                                if (surface.scrollbar) |sb| {
                                    sb.setTheme(self.config.background.toTerminalRGB(), fg);
                                }
                            }
                        }
                    }
                    return true;
                },
                .cursor => return true,
                .background => {},
                else => return true,
            }

            // Background: keep the class brush in sync so the resize flash
            // matches the terminal. The renderer paints the client area via
            // OpenGL; the brush only shows during resize before it catches
            // up. The scrollbar tracks the new background too.
            if (self.bg_brush) |old_brush| {
                _ = w32.DeleteObject(@ptrCast(old_brush));
            }
            self.bg_brush = w32.CreateSolidBrush(w32.RGB(value.r, value.g, value.b));
            {
                const bg: terminal.color.RGB = .{ .r = value.r, .g = value.g, .b = value.b };
                for (self.windows.items) |w| {
                    for (0..w.tab_count) |i| {
                        var it = w.tab_trees[i].iterator();
                        while (it.next()) |entry| {
                            const s2 = entry.view.surface() orelse continue;
                            if (s2.scrollbar) |sb| {
                                sb.setTheme(bg, self.config.foreground.toTerminalRGB());
                            }
                        }
                    }
                }
            }
            // SetClassLongPtrW propagates the new brush to all existing
            // windows of the class, not just future ones.
            for (self.windows.items) |w| {
                if (w.hwnd) |h| {
                    if (self.bg_brush) |b| {
                        _ = w32.SetClassLongPtrW(
                            h,
                            w32.GCLP_HBRBACKGROUND,
                            @intCast(@intFromPtr(b)),
                        );
                    }
                }
            }
            return true;
        },

        .size_limit => {
            switch (target) {
                .app => {},
                .surface => |core_surface| {
                    const win = core_surface.rt_surface.parent_window;
                    win.min_track_w = @intCast(value.min_width);
                    win.min_track_h = @intCast(value.min_height);
                    win.max_track_w = @intCast(value.max_width);
                    win.max_track_h = @intCast(value.max_height);
                },
            }
            return true;
        },

        .toggle_visibility => {
            // Hide all visible top-level Ghostty windows; if any are
            // already hidden, show + restore them. Equivalent to macOS
            // NSApp hide / show.
            var any_visible = false;
            for (self.windows.items) |w| {
                if (w.hwnd) |h| {
                    if (w32.IsWindowVisible_(h) != 0) {
                        any_visible = true;
                        break;
                    }
                }
            }
            for (self.windows.items) |w| {
                if (w.hwnd) |h| {
                    if (any_visible) {
                        _ = w32.ShowWindow(h, w32.SW_HIDE);
                    } else {
                        _ = w32.ShowWindow(h, w32.SW_SHOWNOACTIVATE);
                    }
                }
            }
            // The quick terminal manages its own visibility separately.
            return true;
        },

        .float_window => {
            // Toggle WS_EX_TOPMOST so the window stays above non-topmost
            // windows. Equivalent to macOS NSWindow.level = .floating.
            switch (target) {
                .app => {},
                .surface => |core_surface| {
                    const window = core_surface.rt_surface.parent_window;
                    // The quick terminal topmosts itself as part of how it
                    // works; letting this action fight it would leave it
                    // sliding under other windows. Mac refuses for the same
                    // reason (`validateMenuItem` in AppDelegate.swift), and
                    // the menu row is grayed here to match — this is the
                    // guard for the palette and a keybind, which are not.
                    if (window.is_quick_terminal) return true;
                    const win_hwnd = window.hwnd orelse return true;
                    const ex = w32.GetWindowLongPtrW(win_hwnd, w32.GWL_EXSTYLE);
                    const is_topmost = (ex & @as(isize, w32.WS_EX_TOPMOST)) != 0;
                    const want: bool = switch (value) {
                        .on => true,
                        .off => false,
                        .toggle => !is_topmost,
                    };
                    if (want == is_topmost) return true;
                    // Not a bare SetWindowPos: the API reports success on a
                    // band change it did not make when there is no foreground
                    // window, which is what made this action look like it did
                    // nothing from a keybind while working from the menu
                    // (T277). `setTopmost` reads the ex-style back.
                    _ = w32.setTopmost(win_hwnd, want);
                    // Changing bands moves every popup this window owns —
                    // the OS drags them along, but only as far as the band,
                    // not to the seat directly above their owner. Re-check
                    // them so a banner cannot end up over another app on the
                    // way in, or under a foreign window on the way out (the
                    // T142 invariant, from the other direction).
                    window.healOverlayZOrders();
                },
            }
            return true;
        },

        .command_finished => {
            // The core emits this for every finished command; all gating is
            // apprt-side (config notify-on-command-finish*), matching the
            // GTK and macOS runtimes.
            switch (target) {
                .app => {},
                .surface => |core_surface| {
                    switch (self.config.@"notify-on-command-finish") {
                        .never => return true,
                        .unfocused => if (core_surface.focused) return true,
                        .always => {},
                    }
                    if (value.duration.lte(self.config.@"notify-on-command-finish-after"))
                        return true;

                    const act = self.config.@"notify-on-command-finish-action";
                    if (act.bell) {
                        _ = w32.MessageBeep(0xFFFFFFFF);
                        // Flash the taskbar button when backgrounded so the
                        // bell is visible too - the shared window's, for a
                        // parked workspace (T3186).
                        if (core_surface.rt_surface.parent_window.attentionHwnd()) |win_hwnd| {
                            if (!w32.windowIsActive(win_hwnd)) {
                                var fwi: w32.FLASHWINFO = .{
                                    .cbSize = @sizeOf(w32.FLASHWINFO),
                                    .hwnd = win_hwnd,
                                    .dwFlags = w32.FLASHW_ALL | w32.FLASHW_TIMERNOFG,
                                    .uCount = 3,
                                    .dwTimeout = 0,
                                };
                                _ = w32.FlashWindowEx(&fwi);
                            }
                        }
                    }
                    if (act.notify) {
                        const title: []const u8 = if (value.exit_code) |code|
                            (if (code == 0) "Command Succeeded" else "Command Failed")
                        else
                            "Command Finished";
                        var body_buf: [128]u8 = undefined;
                        const body: []const u8 = if (value.exit_code) |code|
                            std.fmt.bufPrint(
                                &body_buf,
                                "Command took {f} and exited with code {d}.",
                                .{ value.duration.round(std.time.ns_per_ms), code },
                            ) catch "Command finished."
                        else
                            std.fmt.bufPrint(
                                &body_buf,
                                "Command took {f}.",
                                .{value.duration.round(std.time.ns_per_ms)},
                            ) catch "Command finished.";
                        self.notif_desktop_surface_id = core_surface.id;
                        self.showDesktopNotificationText(title, body);
                    }
                },
            }
            return true;
        },

        .mouse_visibility => {
            switch (target) {
                .app => {},
                .surface => |core_surface| {
                    const visible = value == .visible;
                    core_surface.rt_surface.mouse_visible = visible;
                    // Force the next WM_SETCURSOR to apply the new state
                    // by issuing SetCursor immediately if the cursor is
                    // currently in our client area.
                    if (!visible) {
                        _ = w32.SetCursor(null);
                    } else if (core_surface.rt_surface.current_cursor) |c| {
                        _ = w32.SetCursor(c);
                    }
                },
            }
            return true;
        },

        .present_terminal => {
            // Raise the window containing the target surface and select
            // its tab. Restores from minimized/iconic state if necessary.
            switch (target) {
                .app => {},
                .surface => |core_surface| {
                    const win = core_surface.rt_surface.parent_window;
                    // A pane in a parked workspace (T3186: a notification
                    // click, Mac `bringForward`) puts that workspace on show
                    // first - it has no window to raise until it does.
                    if (self.workspaces.isParked(win)) {
                        const shown = self.showWorkspace(win);
                        log.info("present_terminal put a parked workspace on show name={s} shown={}", .{ win.ipc_name orelse "?", shown });
                    }
                    if (win.hwnd) |hwnd| {
                        // ShowWindow(SW_RESTORE) brings back from minimize.
                        _ = w32.ShowWindow(hwnd, w32.SW_RESTORE);
                        _ = w32.SetForegroundWindow(hwnd);
                        // Make sure the tab containing this surface is active.
                        if (core_surface.rt_surface.pane_view) |pane| {
                            if (win.findTabIndex(pane)) |idx| {
                                if (idx != win.active_tab) win.selectTabIndex(idx);
                            }
                        }
                        // Focus the surface's child HWND (deferred — T48).
                        if (core_surface.rt_surface.hwnd) |sh| {
                            deferSetFocus(sh);
                        }
                    }
                },
            }
            return true;
        },

        .new_split => {
            switch (target) {
                .app => {},
                .surface => |core_surface| {
                    const dir: SplitTree(Surface).Split.Direction = switch (value) {
                        .left => .left,
                        .right => .right,
                        .up => .up,
                        .down => .down,
                    };
                    // Only a split asked for by hand comes this way (keybind,
                    // palette, a pane's context menu): the sidebar's + repeats
                    // its direction (T2323). `+split` calls `newSplit` itself.
                    pane_sidebar_add.noteManualSplit(dir);
                    _ = core_surface.rt_surface.parent_window.newSplit(dir) catch |err| blk: {
                        log.err("failed to create split: {}", .{err});
                        break :blk null;
                    };
                },
            }
            return true;
        },

        .goto_split => {
            switch (target) {
                .app => {},
                .surface => |core_surface| {
                    core_surface.rt_surface.parent_window.gotoSplit(value);
                },
            }
            return true;
        },

        .resize_split => {
            switch (target) {
                .app => {},
                .surface => |core_surface| {
                    core_surface.rt_surface.parent_window.resizeSplit(value);
                },
            }
            return true;
        },

        .equalize_splits => {
            switch (target) {
                .app => {},
                .surface => |core_surface| {
                    core_surface.rt_surface.parent_window.equalizeSplits();
                },
            }
            return true;
        },

        .toggle_split_zoom => {
            switch (target) {
                .app => {},
                .surface => |core_surface| {
                    core_surface.rt_surface.parent_window.toggleSplitZoom();
                },
            }
            return true;
        },

        .prompt_title => {
            switch (target) {
                .app => {},
                .surface => |core_surface| {
                    // T92: branch on the PromptTitle payload — the pane,
                    // tab, and window prompts edit different levels of
                    // the title model (window pin → tab title → pane
                    // title). All three open the T50-style dialog.
                    const rt_surface = core_surface.rt_surface;
                    const window = rt_surface.parent_window;
                    switch (value) {
                        .surface => window.promptPaneTitle(rt_surface),
                        .tab => window.promptTabTitle(rt_surface),
                        .window => window.promptRenameWindow(),
                    }
                },
            }
            return true;
        },

        .check_for_updates => {
            self.startUpdateCheck(.manual);
            return true;
        },

        .toggle_command_palette => {
            switch (target) {
                .app => {},
                .surface => |core_surface| {
                    const active = core_surface.rt_surface.palette_active;
                    core_surface.rt_surface.setCommandPaletteActive(!active);
                },
            }
            return true;
        },

        .toggle_quick_terminal => {
            if (self.quick_terminal) |qt| {
                qt.toggle();
            } else {
                const qt = QuickTerminal.init(self) catch |err| {
                    log.err("failed to create quick terminal: {}", .{err});
                    return true;
                };
                self.quick_terminal = qt;
                qt.toggle();
            }
            return true;
        },

        // OSC 7777 / `+set-state`: per-pane activity state, surfaced as a
        // window-title suffix aggregated across panes (T14).
        .activity_state => switch (target) {
            .app => return false,
            .surface => |core_surface| {
                const surface = core_surface.rt_surface;
                surface.activity_state = value;
                surface.parent_window.updateWindowTitle();
                return true;
            },
        },

        // Swap the focused pane with a neighbor (fork feature, T18).
        .swap_split => switch (target) {
            .app => return false,
            .surface => |core_surface| {
                core_surface.rt_surface.parent_window.swapSplit(value);
                return true;
            },
        },

        // Hero mode: focused pane full-size left, carousel right (fork
        // feature, T19).
        .toggle_hero_mode => switch (target) {
            .app => return false,
            .surface => |core_surface| {
                core_surface.rt_surface.parent_window.toggleHeroMode();
                return true;
            },
        },

        // Rearrange mode: every pane grows a drag header and the tab strip
        // is forced visible because it is a drop target (T1524). The drag
        // itself is T1525 - this arm owns the mode, so a bound chord is an
        // honest claim the day the headers arrive rather than a dead key.
        .toggle_rearrange_mode => switch (target) {
            .app => return false,
            .surface => |core_surface| {
                core_surface.rt_surface.parent_window.toggleRearrangeMode();
                return true;
            },
        },
    }
}
