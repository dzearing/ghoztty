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
const app_actions = @import("app_actions.zig");
const app_update_check = @import("app_update_check.zig");
const app_update_apply = @import("app_update_apply.zig");
const app_notices = @import("app_notices.zig");
const app_surface_wndproc = @import("app_surface_wndproc.zig");
const app_msg_wndproc = @import("app_msg_wndproc.zig");

const LAYOUT_REFRESH_TIMER_ID = App.LAYOUT_REFRESH_TIMER_ID;
const LAYOUT_SYNC_TIMER_ID = App.LAYOUT_SYNC_TIMER_ID;
const MSG_CLASS_NAME = App.MSG_CLASS_NAME;
const PALETTE_CLASS_NAME = App.PALETTE_CLASS_NAME;
const SEARCH_BAR_CLASS_NAME = App.SEARCH_BAR_CLASS_NAME;
const STARTUP_FALLBACK_TIMER_ID = App.STARTUP_FALLBACK_TIMER_ID;
const TERMINAL_CLASS_NAME = App.TERMINAL_CLASS_NAME;
const WINDOW_CLASS_NAME = App.WINDOW_CLASS_NAME;
const WM_APP_IPC = App.WM_APP_IPC;
const WM_APP_SETFOCUS = App.WM_APP_SETFOCUS;
const armQuitDeadline = App.armQuitDeadline;
const isEditShortcutVk = App.isEditShortcutVk;
const log = App.log;
const markTeardown = App.markTeardown;
const performDeferredFocus = App.performDeferredFocus;
const surfaceParentOf = App.surfaceParentOf;

pub fn run(self: *App) !void {
    // T406: a launch command (`ghoztty -e cmd…`, or `initial-command` in the
    // config) is something the user asked for on THIS launch; the windows a
    // restore rebuilds are what they left behind last time. Neither may
    // silently swallow the other, so when both are present we do BOTH — and
    // the requested window is created FIRST, before restore, for a mechanical
    // reason: core `Surface.init` hands `initial-command` to whichever surface
    // is `app.first`, and a restored pane would otherwise eat it and have
    // nowhere to run it (it ATTACHes to a session that already exists, so the
    // command would vanish with no window, no error and no log line — the
    // whole defect).
    const launch_command = self.config.@"initial-command" != null;

    // A staged update installs NOW, before any window or shell exists (T1934):
    // there is nothing open to interrupt, and the applier reopens the app on
    // the new build a few seconds later. Returning ends this process, which is
    // what the applier is waiting for.
    if (self.maybeAutoApplyUpdate(.launch)) return;

    var startup_window: ?*Window = null;
    if (launch_command) {
        startup_window = try self.createWindow(.{});
        log.info("launch command: opened its window before session restore", .{});
    }

    // Session re-attach (T89f2): if a layout manifest survives and its agent
    // sessions are still alive, rebuild those windows and SUPPRESS the default
    // blank window. Any failure (no manifest, persistence off, agent gone,
    // all-dead) returns false and we open one blank window as usual.
    const restored = self.restoreSessionLayout();

    // Create the initial Window container with one tab. Route through
    // createWindow so the session-persistence injection (T89d) applies to the
    // startup window exactly as it does to every later `new_window`. Skipped
    // when restore already opened at least one window, and when the launch
    // command above already opened one.
    //
    // The TEST SEAM (T1177, debug builds only) suppresses this last window so
    // the guard below meets the real state it exists for: a launch that ends
    // with nothing on screen. Seaming HERE rather than short-circuiting the
    // guard is the point — an acceptance run then exercises the guard, the
    // error, `main_ghostty`'s reporter and the dialog, which is the whole
    // chain that used to be a silent exit. Unset (every real launch) leaves
    // the code below byte-identical.
    //
    // `initial-window = false` (T2162) defers this window rather than dropping
    // it: the `+new-window` auto-launch passes it so the caller gets the one
    // window it asked for, not that one plus a stray blank `window-1`. A grace
    // timer opens the blank window after all if nothing else has, because a
    // Windows app with no window is the invisible start T1177 refuses.
    const force_no_window = self.startupFailSeam("no-window");
    switch (startup_window_rule.plan(
        self.config.@"initial-window",
        startup_window != null or restored,
        force_no_window,
    )) {
        .create => {
            startup_window = try self.createWindow(.{});
            // T1003: when the restore is still waiting on the agent, this window is
            // a stand-in for the ones it will rebuild. Remember it so the deferred
            // pass can put it away if the user never touched it. A launch-command
            // window never takes this branch: it is the user's, not a stand-in.
            if (self.restore_retry_armed) self.restore_placeholder_window = startup_window;
        },
        .deferred => if (self.msg_hwnd) |mh| {
            self.startup_fallback_armed = true;
            _ = w32.SetTimer(mh, STARTUP_FALLBACK_TIMER_ID, startup_window_rule.grace_ms, null);
            log.info("initial-window=false: deferring the startup window {d}ms", .{startup_window_rule.grace_ms});
        } else {
            // No message window means no timer to keep the promise with.
            startup_window = try self.createWindow(.{});
        },
        .none => {},
    }

    // Restore's windows were created after the launch-command window and are
    // sitting on top of it. The command is what the user just typed, so give it
    // the foreground back.
    if (launch_command and restored) {
        if (startup_window) |w| {
            if (w.hwnd) |hwnd| _ = w32.SetForegroundWindow(hwnd);
        }
    }

    // T3352: the relay windows the last run left open come back too (Mac
    // `restoreRemoteWindows`). Dialing is network work, so a worker does it and
    // the windows open as each machine answers - never blocking this launch.
    _ = RelayWindowRestore.start(self);

    // T1177: a launch that reaches this point with NO WINDOW is the silent
    // startup failure, and it is silent precisely because nothing errored — the
    // restore reported success, or a window was created and never materialized,
    // and the process then sat in a message loop with nothing on screen. There
    // is no error to propagate here, so this MAKES one: `main_ghostty` turns it
    // into a dialog naming the failure instead of an exit nobody sees.
    if (self.windows.items.len == 0 and !self.startup_fallback_armed) {
        log.err("startup finished with no window; refusing to run headless", .{});
        return error.NoStartupWindow;
    }

    // T1204: tell Windows to bring this terminal BACK after an installer
    // closes it. An upgrade over a running Ghoztty is the normal case — it is
    // what the in-app updater does every time — and without this registration
    // the Restart Manager's best outcome is "your terminal is gone now".
    // Registered here, after a window exists, so a launch that never got that
    // far is not a thing Windows would relaunch into the same failure.
    restart_manager.register();

    // T1208: if the process before this one was closed FOR an update, say so.
    // After the first window exists, so the notice lands beside the terminal
    // it is about rather than before anything is on screen.
    self.announceUpdateReopen();

    // T2862: if the process before this one crashed, say so - Windows'
    // crash relaunch (T2839) brings the windows back silently otherwise.
    self.announceCrashReopen();

    // T2344: an update msiexec refused is told HERE, by the app the applier
    // reopened, rather than by the windowless applier whose modal opened
    // behind this terminal where nobody saw it.
    self.announceUpdateFailure();

    // Surface config load diagnostics once at startup (T69). After the
    // first window exists so the dialog has an owner to center on; the
    // dialog pumps its own modal loop, so startup messages (paints, IPC)
    // keep flowing while it is up. Owner is the blank startup window, or the
    // first restored window when restore suppressed it.
    const diag_owner: ?*Window = startup_window orelse
        (if (self.windows.items.len > 0) self.windows.items[0] else null);
    if (!self.startup_fallback_armed) {
        if (diag_owner) |w| self.showConfigErrorsIfAny(&self.config, w);
        self.showStartupWarningsIfAny(diag_owner);
    }

    // T145: start watching the shared local-agent link, now that the startup
    // windows (restored or blank) have resolved a connection. From here a dead
    // agent is NOTICED and the local windows rebuild in place, instead of the
    // panes sitting frozen until the user quits and relaunches.
    self.installLocalAgentWatch();
    gui_pump.pump();

    // T147: restore has settled, so this is a safe moment to adopt a newer
    // bundled agent build. Idle ⇒ silent restart; live sessions ⇒ the mandatory
    // confirmation. This is what un-sticks an agent that survived several app
    // upgrades on an old binary (the upgrade script deliberately never kills
    // it), instead of waiting for a reboot.
    self.refreshLocalAgentIfStale("launch restore finished");

    // T188: the last pump before the loop takes over. Everything above this
    // line runs with the loop not yet started, so without it a request that
    // arrived during the final startup steps would wait on them too.
    gui_pump.pump();

    // T4104: from here a GUI thread that stops answering for long enough
    // leaves a hang report in the crash folder, which the crash-report send
    // uploads tagged as a hang. Stopped when the loop ends, so a slow
    // teardown is not reported as one.
    if (self.msg_hwnd) |mh| hang_watchdog.start(self.core_app.alloc, mh);
    defer hang_watchdog.stop();

    // Enter the Win32 message loop
    var msg: w32.MSG = undefined;
    loop: while (true) {
        const result = w32.GetMessageW(&msg, null, 0, 0);
        if (result == 0) {
            // WM_QUIT received. Check if it's still wanted — stopQuitTimer()
            // resets quit_requested if a new surface opened after
            // PostQuitMessage was called (e.g. during startup).
            // GetMessageW consumes the quit flag, so the next call will
            // block normally for real messages.
            if (!self.quit_requested) continue;
            break;
        }
        if (result < 0) return error.Win32Error;
        if (self.quit_requested) {
            // T4144: this message is already off the queue, so the shutdown
            // drain in IpcServer.deinit will never see it. An IPC request
            // dropped here leaves its listener waiting on an answer that
            // cannot come, and quit then waited on that listener forever
            // (the half-quit auto-update: a +set-banner from a pane's hook
            // landed in the same instant the updater asked the app to quit).
            // Answer it the way the drain would have.
            if (msg.message == WM_APP_IPC) _ = w32.DispatchMessageW(&msg);
            break;
        }

        // Deferred focus (T48). Perform SetFocus here — at the top of the
        // message loop, outside any nested SendMessage/hook/CTF callback —
        // rather than synchronously inside a WndProc. SetFocus runs the
        // IME/CTF activation cascade inline; from a deep WndProc stack that
        // cascade re-enters our WindowProc and the GUI thread can then
        // Condition.wait() forever (the release deadlock, see deferSetFocus
        // and docs/design/t48-deadlock-dump-analysis.md). We never dispatch
        // this message; the target is the posted window (msg.hwnd), whose
        // queued messages the OS drops if it was destroyed meanwhile.
        if (msg.message == WM_APP_SETFOCUS) {
            if (msg.hwnd) |h| performDeferredFocus(h);
            continue;
        }

        // Dispatch a global hotkey to its bound action.
        if (msg.message == w32.WM_HOTKEY) {
            const id: i32 = @intCast(msg.wParam);
            for (self.global_hotkeys.items) |hk| {
                if (hk.id != id) continue;
                // apprt.App is this win32 App, so `self` is the rt_app.
                self.core_app.performAllAction(self, hk.action) catch |err| {
                    log.warn("global hotkey action failed err={}", .{err});
                };
                break;
            }
            continue;
        }

        // Intercept keystrokes destined for popup edit controls so
        // Enter/Escape/Arrow keys can be handled by our code.
        if (msg.message == w32.WM_KEYDOWN and msg.hwnd != null) {
            const vk: u16 = @intCast(msg.wParam & 0xFFFF);

            // Escape cancels a live pane drag (T1844, Mac's dragging session
            // does). The window holds the mouse capture but the keyboard is
            // still on whatever pane had it - a drag from the sidebar starts
            // without rearrange mode, whose own Escape would not apply.
            if (vk == w32.VK_ESCAPE and self.cancelPaneDrag()) continue :loop;

            // Modal "Rename Window" dialog: Enter/Escape/Tab are handled
            // by our code; every other key reaches the native controls
            // via Translate/Dispatch below. Checked first and exclusive —
            // the Surface-cast intercepts below must never run for dialog
            // children (their parent's GWLP_USERDATA is not a Surface),
            // and no global keybind bubbles out of a modal dialog.
            if (self.renameDialogOwning(msg.hwnd.?)) |dlg| {
                if (dlg.handleKey(vk)) continue :loop;
            } else if (self.bannerDialogOwning(msg.hwnd.?)) |dlg| {
                // Modal "Set Pane Banner" editor (T35): Escape/Tab and
                // Ctrl+Enter handled by our code; plain Enter falls through
                // to the multi-line edit as a newline. Exclusive, same
                // reasoning as the rename dialog above.
                if (dlg.handleKey(vk)) continue :loop;
            } else if (ActivityMonitor.owning(msg.hwnd.?)) |monitor| {
                // The Activity Monitor panel (T285): Escape closes and the
                // arrow/page/home/end keys drive the table. Typing falls
                // through to the filter EDIT. Exclusive for the same reason as
                // the dialogs above — its children must never reach the
                // Surface-cast popup-edit intercepts.
                if (monitor.handleKey(vk)) continue :loop;
            } else if (self.machineChooserOwning(msg.hwnd.?)) |chooser| {
                // Modal machine chooser: Enter/Escape/Tab/Up/Down handled by
                // our code (typing falls through to the filter EDIT). Like the
                // rename dialog, exclusive — its children must never reach the
                // Surface-cast intercepts (their parent is a *MachineChooser).
                if (chooser.handleKey(vk)) continue :loop;
            } else {
                // A viewer pane's address field (T159): Enter navigates,
                // Escape reverts — the same main-loop routing every popup
                // edit uses, because an EDIT control never sees these keys
                // itself. Everything else falls through so typing works.
                // The pane-scoped viewer chords (T161: ctrl+r reload,
                // ctrl+l/alt+d re-select the address) are live in the
                // field too — the chords belong to the PANE, and the bar is
                // inside the pane.
                if (vk == w32.VK_RETURN or vk == w32.VK_ESCAPE) {
                    if (ViewerNavBar.owningEdit(msg.hwnd.?)) |nav| {
                        if (nav.handleEditKey(vk)) continue :loop;
                    }
                }
                if (ViewerNavBar.owningEdit(msg.hwnd.?)) |nav| {
                    if (nav.handleEditChord(vk)) continue :loop;
                    // Then the app's keybinds (T2116): ctrl+d splits from the
                    // field as it does from the page, the way Mac's menu key
                    // equivalents fire from a focused text field.
                    if (nav.pane.claimFieldChord(vk, msg.lParam)) continue :loop;
                }
                // A viewer pane's find field (T1184): Enter/Shift-Enter step
                // matches and Escape closes the card, none of which an EDIT
                // delivers itself. The pane-scoped chords are live in the field
                // too, for the same reason they are in the address bar — they
                // belong to the PANE, and the card is inside the pane.
                if (ViewerFindBar.owningEdit(msg.hwnd.?)) |bar| {
                    if (bar.handleEditKey(vk)) continue :loop;
                    if (bar.handleEditChord(vk)) continue :loop;
                    if (bar.pane.claimFieldChord(vk, msg.lParam)) continue :loop;
                }
                // A diff pane's file filter (T1336): Return opens the top hit
                // and Escape puts the whole list back, neither of which an
                // EDIT delivers itself; the pane-scoped chords are live in it
                // for the reason they are in the find field.
                if (ViewerTOCPanel.owningEdit(msg.hwnd.?)) |panel| {
                    if (panel.handleEditKey(vk)) continue :loop;
                    if (panel.handleEditChord(vk)) continue :loop;
                    if (panel.pane.claimFieldChord(vk, msg.lParam)) continue :loop;
                }
                // Check if this edit is a tab rename edit
                if (vk == w32.VK_RETURN or vk == w32.VK_ESCAPE) {
                    for (self.windows.items) |win| {
                        if (win.rename_edit != null and win.rename_edit.? == msg.hwnd) {
                            if (vk == w32.VK_RETURN) {
                                win.finishTabRename();
                            } else {
                                win.cancelTabRename();
                            }
                            continue :loop;
                        }
                    }
                }

                // Find the parent surface of this edit control
                if (surfaceParentOf(msg.hwnd.?)) |surface| {
                    if (surface.search_active and surface.search_edit == msg.hwnd) {
                        if (surface.handleSearchKey(vk)) continue;
                    }
                    if (surface.palette_active and surface.palette_edit == msg.hwnd) {
                        if (surface.handlePaletteKey(vk)) continue;
                    }
                }

                // Bubble global keybindings from popup edit controls (tab
                // rename, command palette, search) up to the surface so that
                // e.g. `Ctrl+Shift+P` while renaming actually toggles the
                // palette instead of being eaten by the Edit. Excludes
                // Ctrl-only A/C/V/X/Y/Z so standard text-edit shortcuts keep
                // working inside the popup.
                const ctrl_held = w32.GetKeyState(@as(i32, w32.VK_CONTROL)) < 0;
                const shift_held = w32.GetKeyState(@as(i32, w32.VK_SHIFT)) < 0;
                const route_key = ctrl_held and (shift_held or !isEditShortcutVk(vk));
                if (route_key) {
                    const target_surface: ?*Surface = blk: {
                        // Tab rename edit lives on the Window, not a surface.
                        // Commit (not cancel) — matches standard Win32 inline
                        // rename convention (Explorer, Edge): any action that
                        // takes focus away saves the typed title.
                        for (self.windows.items) |win| {
                            if (win.rename_edit != null and win.rename_edit.? == msg.hwnd) {
                                win.finishTabRename();
                                break :blk win.getActiveSurface();
                            }
                        }
                        // Palette/search edits are children of a surface HWND.
                        const surface = surfaceParentOf(msg.hwnd.?) orelse break :blk null;
                        if (surface.palette_active and surface.palette_edit == msg.hwnd) {
                            surface.setCommandPaletteActive(false);
                            break :blk surface;
                        }
                        if (surface.search_active and surface.search_edit == msg.hwnd) {
                            surface.setSearchActive(false, &[_:0]u8{});
                            break :blk surface;
                        }
                        break :blk null;
                    };
                    if (target_surface) |s| {
                        s.handleKeyEvent(msg.wParam, msg.lParam, .press);
                        continue :loop;
                    }
                }
            }
        }

        // Alt chords arrive as WM_SYSKEYDOWN, which the intercept above never
        // sees. The viewer address field's alt+d (T161, the Windows-native
        // address-bar alias) is the one such chord we claim; everything else
        // falls through so alt-menu access keeps working.
        if (msg.message == w32.WM_SYSKEYDOWN and msg.hwnd != null) {
            const sys_vk: u16 = @intCast(msg.wParam & 0xFFFF);
            if (ViewerNavBar.owningEdit(msg.hwnd.?)) |nav| {
                if (nav.handleEditChord(sys_vk)) continue :loop;
                if (nav.pane.claimFieldChord(sys_vk, msg.lParam)) continue :loop;
            }
            if (ViewerFindBar.owningEdit(msg.hwnd.?)) |bar| {
                if (bar.handleEditChord(sys_vk)) continue :loop;
                if (bar.pane.claimFieldChord(sys_vk, msg.lParam)) continue :loop;
            }
            if (ViewerTOCPanel.owningEdit(msg.hwnd.?)) |panel| {
                if (panel.handleEditChord(sys_vk)) continue :loop;
                if (panel.pane.claimFieldChord(sys_vk, msg.lParam)) continue :loop;
            }
        }

        // A click landing on a viewer address field (T159): the browser
        // omnibox rule. A focus-GAINING click selects the whole address, and
        // the selection has to land AFTER the EDIT's own click tracking —
        // which runs through mouse-up and ends by placing a caret, wiping any
        // selection applied earlier (the exact ordering Mac's
        // `selectAddressWhenClickCompletes` exists for). Noting the DOWN and
        // posting from the UP is what gets the order right; the messages
        // still dispatch to the EDIT normally.
        if ((msg.message == w32.WM_LBUTTONDOWN or msg.message == w32.WM_LBUTTONUP) and
            msg.hwnd != null)
        {
            if (ViewerNavBar.owningEdit(msg.hwnd.?)) |nav| {
                if (msg.message == w32.WM_LBUTTONDOWN) nav.noteClickDown() else nav.noteClickUp();
            }
            if (ViewerFindBar.owningEdit(msg.hwnd.?)) |bar| {
                if (msg.message == w32.WM_LBUTTONDOWN) bar.noteClickDown() else bar.noteClickUp();
            }
        }

        // Hero thumbnail pacing (T1423): interaction ANYWHERE in a window —
        // typing in the hero terminal, dragging the divider, wheeling the
        // carousel — holds that window's thumbnail captures. Read here rather
        // than in any one WndProc because the event that matters most goes
        // to the hero pane's own child window, which the carousel never sees
        // (the Mac bug's exact shape). One switch for every other message.
        if (msg.hwnd != null and hero_snap_schedule.isInteractionMessage(msg.message, msg.wParam)) {
            if (w32.GetAncestor(msg.hwnd.?, w32.GA_ROOT)) |root| {
                for (self.windows.items) |win| {
                    if (win.hwnd == root) {
                        win.heroNoteInteraction();
                        break;
                    }
                }
            }
        }

        // The pane grab handle (T1830) follows the pointer over ANY of a
        // window's HWNDs - terminal surfaces, viewer bars, banner strips, the
        // handle itself, the window's own chrome - so it is fed here rather
        // than taught to a dozen WndProcs.
        if (msg.hwnd != null and (msg.message == w32.WM_MOUSEMOVE or msg.message == w32.WM_NCMOUSEMOVE)) {
            self.routeGrabPointer(msg.hwnd.?, msg.message, msg.lParam);
        }
        // ...and hears the leave its watch asked for (T2992): with the handle
        // shown over a still terminal the sampling timer stops, and a leave
        // on the window under the pointer is what restarts it.
        if (msg.hwnd != null and msg.message == w32.WM_MOUSELEAVE) {
            self.routeGrabLeave(msg.hwnd.?);
        }

        // Skip TranslateMessage for keyboard events on terminal surface
        // windows: handleKeyEvent (and sendWin32InputEvent in Win32 input
        // mode) calls ToUnicode directly, and TranslateMessage's internal
        // ToUnicodeEx mutates the same per-queue dead-key state — racing
        // it broke dead-key composition on ABNT2 (`~`+`a` → `~a`). Edit
        // controls (search, palette, tab rename) still need it, and so do
        // VK_PROCESSKEY (IME) and VK_PACKET (injected text) — the rules and
        // their reasons live in `translate_policy.zig`, which is where they
        // are asserted (T222). The only thing that needs the OS here is the
        // target window's class.
        const skip_translate = blk: {
            // The class lookup is a syscall on the message loop's hot path, so
            // it runs only for the messages the policy can answer "skip" for
            // at all — every other message translates unconditionally.
            if (!translate_policy.isKeyMessage(msg.message)) break :blk false;
            const class_atom: u16 = if (msg.hwnd) |h|
                @truncate(w32.GetClassLongW(h, w32.GCW_ATOM))
            else
                0;
            break :blk translate_policy.skipTranslate(
                msg.message,
                msg.wParam,
                class_atom,
                self.terminal_class_atom,
            );
        };
        if (!skip_translate) _ = w32.TranslateMessage(&msg);
        _ = w32.DispatchMessageW(&msg);
    }
}

/// Hand a mouse move to the grab handle of the window it happened in (T1830).
/// The point is taken from the message, not the cursor, so posted input moves
/// the handle the way real input does.
pub fn routeGrabPointer(self: *App, hwnd: w32.HWND, msg: u32, lparam: isize) void {
    var pt: w32.POINT = .{
        .x = @as(i16, @truncate(lparam & 0xFFFF)),
        .y = @as(i16, @truncate((lparam >> 16) & 0xFFFF)),
    };
    // WM_NCMOUSEMOVE already carries screen coordinates.
    if (msg == w32.WM_MOUSEMOVE) _ = w32.ClientToScreen(hwnd, &pt);
    const root = w32.GetAncestor(hwnd, w32.GA_ROOT) orelse return;
    // A child's root is its window; a passive popup's (a banner strip, the
    // handle itself) is its owner.
    const owner = w32.GetWindow(root, w32.GW_OWNER);
    for (self.windows.items) |win| {
        const wh = win.hwnd orelse continue;
        if (wh == root or (owner != null and wh == owner.?)) {
            win.noteGrabPointer(pt);
            return;
        }
    }
}

/// Hand a `WM_MOUSELEAVE` to the grab handle of the window it happened in
/// (T2992); the handle ignores any it did not ask for.
pub fn routeGrabLeave(self: *App, hwnd: w32.HWND) void {
    const root = w32.GetAncestor(hwnd, w32.GA_ROOT) orelse return;
    const owner = w32.GetWindow(root, w32.GW_OWNER);
    for (self.windows.items) |win| {
        const wh = win.hwnd orelse continue;
        if (wh == root or (owner != null and wh == owner.?)) {
            if (win.grab_handle) |gh| gh.noteLeave(hwnd);
            return;
        }
    }
}

pub fn terminate(self: *App) void {
    // Close this run's ledger entry FIRST (T1686). Teardown is long and
    // touches every subsystem, so a reason recorded at the end of it is a
    // reason that is missing exactly when teardown is what killed us; a
    // quit that began is the fact worth keeping, and a crash partway
    // through still writes its own line after this one.
    exit_reason.recordExit("user-quit");
    // T4147: the stage a quit deadline names if teardown hangs from here.
    markTeardown(.flush);
    // T4371: and EVERY quit gets the deadline, not only the ones an update is
    // waiting on. A hung ordinary quit is the same half-quit - it keeps the
    // IPC endpoint, so each later launch forwards into it, waits out the
    // orphan wait and exits with no window - and the user's only way out was
    // a reboot. A quit-to-install armed it already; arming is idempotent.
    armQuitDeadline("quit");

    self.stopQuitTimer();

    // Activity Monitor panels (T285) are independent top-level windows, so they
    // are not torn down with any terminal window. Close them here so a sampling
    // thread can never outlive the allocator it is writing into.
    ActivityMonitor.closeAll();

    // Same argument for the What's New window (T624): its own top-level
    // window holding notes parsed out of the app allocator.
    WhatsNewWindow.closeAll();
    ShortcutGuideWindow.closeAll();
    SettingsWindow.closeAll();

    // The bell sound device (T1890), if a bell ever played one.
    bell_audio.deinit(self.core_app.alloc);

    // Flush the session-layout manifest while every window/surface is still
    // alive (T89f). Quit DETACHES sessions (they survive under the agent), so
    // the topology we capture here is exactly what the next launch re-attaches.
    // Kill any pending debounce timer first so it can't fire mid-teardown.
    if (self.msg_hwnd) |hwnd| {
        _ = w32.KillTimer(hwnd, LAYOUT_SYNC_TIMER_ID);
        _ = w32.KillTimer(hwnd, LAYOUT_REFRESH_TIMER_ID); // T922
    }
    // T145: no in-place recovery during teardown — the windows are about to go.
    self.endAgentSettleWatch();
    // T976: nor a deferred restore — a window built mid-teardown would be one
    // the quit path has already walked past.
    self.cancelRestoreRetry();
    // The authoritative last write before the app goes away, so the screens
    // it records must be the ones the user was actually looking at (T412) -
    // and on disk before teardown goes on (T3106).
    self.flushSessionLayout();

    // A window the user closed and could still have undone (T1874) is closed
    // for real now - its sessions END, unlike the live windows' below - while
    // the window list, the message window and the agent link its teardown
    // reads are all still up.
    self.close_undo.finalizeParkedWindows();

    if (self.update_latest_ver) |v| {
        self.core_app.alloc.free(v);
        self.update_latest_ver = null;
    }
    if (self.update_asset_url) |v| {
        self.core_app.alloc.free(v);
        self.update_asset_url = null;
    }
    if (self.update_staged_msi) |v| {
        self.core_app.alloc.free(v);
        self.update_staged_msi = null;
    }
    if (self.update_asset_digest) |v| {
        self.core_app.alloc.free(v);
        self.update_asset_digest = null;
    }

    // Unregister all global hotkeys.
    for (self.global_hotkeys.items) |hk| _ = w32.UnregisterHotKey(null, hk.id);
    self.global_hotkeys.deinit(self.core_app.alloc);

    // Release the taskbar COM object if we created one.
    if (self.taskbar) |tb| {
        tb.Release();
        self.taskbar = null;
    }

    // Destroy quick terminal if active.
    if (self.quick_terminal) |qt| {
        qt.deinit();
        self.quick_terminal = null;
    }

    // T188: no more pumping from here. The IPC drain below owns the remaining
    // in-flight requests, and the window it peeks is about to be destroyed.
    gui_pump.uninstall();

    markTeardown(.ipc_drain);
    // Stop the IPC listener while msg_hwnd is still alive (a request could
    // be mid-marshal; deinit joins the listener thread).
    if (self.ipc_server) |*server| {
        server.deinit();
        self.ipc_server = null;
    }

    // T4071: the watcher threads post to msg_hwnd; join them before it goes.
    markTeardown(.config_watch);
    self.config_watch_set.stop();

    markTeardown(.msg_window);
    if (self.msg_hwnd) |hwnd| {
        // T992: stop handing this window out as the clipboard owner before it
        // is destroyed — a stale handle there would fail every later open.
        clipboard_open.setDefaultOwner(null);
        remote_session.unregister(hwnd);
        display_state.unregister();
        FrameClock.stop(); // T2365: its worker posts to this window
        self.local_agent.detachVersionProbeNotify(); // T3027: so does this one
        // Clear GWLP_USERDATA before destroying so msgWndProc sees
        // userdata=0 and falls through to DefWindowProc for any
        // messages during destruction (e.g. WM_DESTROY).
        _ = w32.SetWindowLongPtrW(hwnd, w32.GWLP_USERDATA, 0);
        _ = w32.DestroyWindow(hwnd);
        self.msg_hwnd = null;
    }

    // Deinit and free all Window containers.
    markTeardown(.windows);
    const alloc = self.core_app.alloc;
    // Parked workspaces keep their panes in the shared window (T4641), which
    // the first deinit below may destroy: every one moves to the park host
    // while all the windows are still alive to be asked.
    for (self.windows.items) |window| window.evacuateParked();
    for (self.windows.items) |window| {
        window.deinit();
        alloc.destroy(window);
    }
    self.windows.deinit(alloc);
    // Parked workspaces' panes went with their windows above (T3191).
    self.workspaces.deinit(alloc);
    if (self.park_host) |h| {
        _ = w32.DestroyWindow(h);
        self.park_host = null;
    }

    // Every window finalized its own parked closes on the way out (T1825);
    // this ends anything left over, while the agent link is still up to
    // carry the CLOSE.
    markTeardown(.agent_link);
    self.close_undo.deinit();

    // Tear down the shared local-agent connection AFTER every window (and its
    // surfaces) that borrowed it is gone. This is a pipe disconnect, not a
    // CLOSE — the agent keeps its pinned sessions + snapshots rings so they
    // re-attach on the next launch (T89d; the close-vs-quit split is T89e).
    self.local_agent.deinit();

    // Same ordering rule for the remote machines' warm connections (T461): every
    // chooser is gone with its window above, so every lease is released and this
    // is only mopping up an entry a borrow still held.
    markTeardown(.bookkeeping);
    self.machine_pool.deinit();

    // Free the IPC target registry (keys are owned).
    self.ipc_registry.deinit(alloc);

    // T713: whatever a sign-out suspended and no sign-in came back for. The
    // sessions it names outlive us on the far agent, which is the point.
    self.relay_suspended.deinit(alloc);
    // T3352: the file stays on disk - it is what the next launch restores from.
    self.relay_manifest.deinit();

    // Layout-blob bookkeeping (T334): the agent KEEPS the blobs on purpose —
    // they are what makes this machine restorable after we exit — so this frees
    // only our own key strings.
    self.clearPushedLayouts();
    self.pushed_layouts.deinit(alloc);
    self.pushed_layouts_conn = null;

    // T1163: a paced restore still building windows owns its copy and probe.
    self.cancelPacedRestore();

    // T3106: write whatever the teardown above queued, then join the writer.
    // Any sync after this point writes inline (`layoutWriter`).
    if (self.layout_writer) |*w| w.deinit();
    self.layout_writer_joined = true;

    // T590: the carried-window keys are gpa-owned dupes of manifest keys.
    self.clearCarriedLayouts();
    self.carried_layout_windows.deinit(alloc);

    // T1684: same shape — gpa-owned dupes of session ids.
    self.restore_claims.deinit(alloc);

    // T109: the last restored leaf's decoded screen. Every surface that
    // borrowed it is long gone by now (they dupe what they keep).
    if (self.restore_snapshot_scratch) |s| {
        alloc.free(s);
        self.restore_snapshot_scratch = null;
    }
    // T3755: the last restored leaf's shell argv (Surface.init dupes it).
    if (self.restore_shell_scratch) |*s| {
        s.deinit();
        self.restore_shell_scratch = null;
    }

    if (self.bg_brush) |brush| {
        _ = w32.DeleteObject(@ptrCast(brush));
        self.bg_brush = null;
    }

    // Releases the shared environment; the client DLL stays loaded on purpose
    // (see `webview2.Host.client_dll`).
    markTeardown(.webview);
    self.webview2_host.deinit();

    markTeardown(.finishing);

    if (self.viewer_class_atom != 0) {
        _ = w32.UnregisterClassW(ViewerPane.CLASS_NAME, self.hinstance);
        self.viewer_class_atom = 0;
    }
    if (self.msg_class_atom != 0) {
        _ = w32.UnregisterClassW(MSG_CLASS_NAME, self.hinstance);
        self.msg_class_atom = 0;
    }
    if (self.search_bar_class_atom != 0) {
        _ = w32.UnregisterClassW(SEARCH_BAR_CLASS_NAME, self.hinstance);
        self.search_bar_class_atom = 0;
    }
    if (self.palette_class_atom != 0) {
        _ = w32.UnregisterClassW(PALETTE_CLASS_NAME, self.hinstance);
        self.palette_class_atom = 0;
    }
    if (self.terminal_class_atom != 0) {
        _ = w32.UnregisterClassW(TERMINAL_CLASS_NAME, self.hinstance);
        self.terminal_class_atom = 0;
    }
    if (self.class_atom != 0) {
        _ = w32.UnregisterClassW(WINDOW_CLASS_NAME, self.hinstance);
        self.class_atom = 0;
    }

    self.config.deinit();
    markTeardown(.after_terminate);
}
