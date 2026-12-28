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
const window_broadcast = @import("window_broadcast.zig");

const log = Window.log;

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
pub fn pinDisconnect(self: *Window) void {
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
        // Parked workspaces' panes live in it (T4641): out first.
        self.evacuateParked();
        _ = w32.DestroyWindow(hwnd);
    } else if (in_place or self.closed_workspace) {
        // No HWND to send WM_DESTROY: the same teardown, run directly (the
        // manifest drops it, its names go, the controller is freed). A
        // closed workspace whose undo ran out (T3200) is one too.
        self.onDestroy();
    }
}

/// Deinit and free all tab trees (which unrefs and frees surfaces).
pub fn cleanupAllSurfaces(self: *Window) void {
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
pub fn markAllSessionsClose(self: *Window) void {
    for (self.tab_trees[0..self.tab_count]) |*tree| {
        var it = tree.iterator();
        while (it.next()) |entry| entry.view.setSessionCloseIntent(true);
    }
}

/// Handle WM_DESTROY: remove this window from the App's list,
/// free resources, and start the quit timer if no windows remain.
/// Surfaces are already cleaned up by close() before DestroyWindow.
pub fn onDestroy(self: *Window) void {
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
