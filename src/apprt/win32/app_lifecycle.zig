//! The app's lifecycle plane (T3448, a T1776 child): deferred focus, the
//! quiet and force close queues, surface reap, session/display visibility and
//! the low-power poll, config push to surfaces, startup warnings, and the IPC
//! pump. Moved verbatim out of `App.zig`; every function takes `self: *App`
//! and is aliased back under App.zig's "Split modules" banner, so call sites
//! read `self.f(x)` exactly as before.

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

const Allocator = App.Allocator;
const Config = App.Config;
const TERMINAL_CLASS_NAME = App.TERMINAL_CLASS_NAME;
const VISIBILITY_POLL_MS = App.VISIBILITY_POLL_MS;
const VISIBILITY_TIMER_ID = App.VISIBILITY_TIMER_ID;
const WM_APP_FORCE_CLOSE = App.WM_APP_FORCE_CLOSE;
const WM_APP_IPC = App.WM_APP_IPC;
const WM_APP_QUIET_CLOSE = App.WM_APP_QUIET_CLOSE;
const WM_APP_REAP_SURFACE = App.WM_APP_REAP_SURFACE;
const WM_APP_SETFOCUS = App.WM_APP_SETFOCUS;
const log = App.log;
const remote_effects = App.remote_effects;
const resolveDeferDisabled = App.resolveDeferDisabled;

/// Refresh the machine-chooser device cache in the background (T711). Nothing
/// renders the result: it lands as `WM_APP_CHOOSER_DEVICES` with the
/// `warm_only` id, matches no chooser, and updates `machine_cache` on its way
/// past.
pub fn warmMachineCache(self: *App) void {
    const msg_hwnd = self.msg_hwnd orelse return;
    const alloc = self.core_app.alloc;
    var arena = std.heap.ArenaAllocator.init(alloc);
    defer arena.deinit();
    const a = arena.allocator();
    const token = IpcHandlers.resolveToken(a) orelse return;
    const base = relay_directory.resolveBase(a) catch relay_directory.default_base;
    const account = relay_signin.signedInEmail(a) orelse "";
    _ = DirectoryProbe.start(alloc, msg_hwnd, DirectoryProbe.warm_only, base, token, account, true);
}

/// Defer a focus change to a terminal surface out of the current WndProc.
///
/// Calling `SetFocus` synchronously from inside a WndProc (mouse-button
/// handlers, WM_SETFOCUS forwarding, focus-after-popup, or performAction)
/// runs the IME/CTF activation cascade inline; that cascade does a
/// synchronous SendMessage (WM_IME_SETCONTEXT) which re-enters our
/// WindowProc, and on that nested, non-pumping stack the GUI thread can
/// `std.Thread.Condition.wait()` forever — the T48 release deadlock
/// (docs/design/t48-deadlock-dump-analysis.md). Posting WM_APP_SETFOCUS
/// makes the run loop perform the SetFocus at the top of the loop, outside
/// any nested SendMessage/hook/CTF callback, so the cascade runs where the
/// thread can pump. Use this for terminal-surface targets; plain EDIT
/// controls and dialog windows don't drive the OpenGL surface's IME/CTF
/// hook path and keep synchronous focus (immediate typing/Tab routing).
pub fn deferSetFocus(hwnd: w32.HWND) void {
    _ = w32.PostMessageW(hwnd, WM_APP_SETFOCUS, 0, 0);
}

/// An automatic top-level WM_SETFOCUS forward, tagged with the root that
/// received focus so delivery cannot undo a subsequent click on another child.
pub fn deferActivationFocus(hwnd: w32.HWND, root: w32.HWND) void {
    _ = w32.PostMessageW(hwnd, WM_APP_SETFOCUS, @intFromPtr(root), 0);
}

/// Perform a queued WM_APP_SETFOCUS: SetFocus the target surface, but only
/// while its top-level window still holds foreground. A deferred assert is a
/// *forward* of focus the window already received — never a grab. Without this
/// guard, two windows created back-to-back (session restore, T89f2) each queue
/// an assert whose execution steals activation from the other window; every
/// steal re-fires the loser's top-level WM_SETFOCUS forwarding, queueing the
/// next assert — a perpetual foreground ping-pong that makes the app
/// uncontrollable. Stale asserts are dropped; the surface gets focus on the
/// next genuine activation of its window.
pub fn performDeferredFocus(hwnd: w32.HWND, restore_root: usize) void {
    const root = w32.GetAncestor(hwnd, w32.GA_ROOT) orelse return;
    const root_id = @intFromPtr(root);
    const activation = w32.activation();
    if (restore_root != 0) {
        // The posted root must still own this target, and still hold keyboard
        // focus. A click on a viewer child after posting wins the race.
        if (restore_root != root_id) return;
        const focus = if (w32.GetFocus()) |h| @intFromPtr(h) else 0;
        if (!window_active.shouldRestoreFocus(activation, root_id, focus)) return;
    } else {
        // Explicit pane focus changes retain the original activation guard.
        if (!window_active.shouldForwardFocus(activation, root_id)) return;
    }
    _ = w32.SetFocus(hwnd);
}

/// Hand a closed pane's child HWND over to be destroyed from the top of the
/// message loop (T681).
///
/// `Surface.deinit` cannot call `DestroyWindow` on its own stack — the first
/// win32 commit recorded a segfault inside OPENGL32.dll's window-destruction
/// hook when it did — and leaving the handle for the parent window's teardown
/// leaks one USER object per closed pane for the life of the app. USER objects
/// are a per-process quota (10k) and this box's sessions run for days, so the
/// leak matters even though each close leaks only one.
///
/// The caller has already cleared `GWLP_USERDATA`, which is both what stops
/// `surfaceWndProc` touching the freed `*Surface` and the second factor
/// `performSurfaceReap` checks before it destroys anything.
///
/// With no `msg_hwnd` there is nowhere to defer TO — that is only true after
/// `terminate` has torn the app down, at which point every window is going
/// away anyway, so the handle is simply left to Win32.
/// One window tab a sidebar header's x closes (T2298): the window, and the
/// tab by its identity.
pub const QuietClose = struct {
    window: *Window,
    tab: @import("../ipc/pane_id.zig").Buf,
};

/// Close `targets` on the next loop turn (T2298, Mac
/// `closeWindowsFromSidebar`): no confirmation, no window raised, every
/// session in them ended - undoable as one close. A request while one is
/// pending joins it.
pub fn closeTabsQuietly(self: *App, targets: []const QuietClose) void {
    const room = self.quiet_closes.len - self.quiet_close_count;
    const n = @min(targets.len, room);
    @memcpy(self.quiet_closes[self.quiet_close_count..][0..n], targets[0..n]);
    const was_empty = self.quiet_close_count == 0;
    self.quiet_close_count += n;
    if (!was_empty or n == 0) return;
    const msg = self.msg_hwnd orelse return self.performQuietCloses();
    _ = w32.PostMessageW(msg, WM_APP_QUIET_CLOSE, 0, 0);
}

pub const ForceClose = struct {
    window: *Window,
    /// Null for a window target.
    pane: ?*PaneView,
};

/// Run `target`'s `+close --force` on the next loop turn (T2938). Used only
/// when the force had to dismiss a dialog over the window: that dialog's modal
/// loop is still on the stack below this IPC dispatch, and tearing the window
/// down from inside it would free what its caller is about to return to. The
/// posted message is handled only after that loop has seen its answer and
/// unwound. False when the queue is full (the caller then fails the request).
pub fn forceCloseDeferred(self: *App, target: ForceClose) bool {
    if (self.force_close_count == self.force_closes.len) return false;
    self.force_closes[self.force_close_count] = target;
    self.force_close_count += 1;
    if (self.force_close_count > 1) return true; // already posted
    const msg = self.msg_hwnd orelse {
        self.performForceCloses();
        return true;
    };
    _ = w32.PostMessageW(msg, WM_APP_FORCE_CLOSE, 0, 0);
    return true;
}

pub fn performForceCloses(self: *App) void {
    const n = self.force_close_count;
    var batch: [8]ForceClose = undefined;
    @memcpy(batch[0..n], self.force_closes[0..n]);
    self.force_close_count = 0;
    var waiting = false;
    for (batch[0..n]) |c| {
        // Asked again: an earlier close may have taken the window, or the
        // pane, already.
        if (!self.hasWindow(c.window) or c.window.closing) continue;
        // The dismissed dialog is still unwinding: the message was dispatched
        // by ANOTHER window's dialog nested inside it. Try again shortly.
        if (c.window.hwnd) |h| if (ConfirmDialog.openOver(h) > 0) {
            self.force_closes[self.force_close_count] = c;
            self.force_close_count += 1;
            waiting = true;
            continue;
        };
        if (c.pane) |pane| {
            if (c.window.findTabIndex(pane) == null) continue;
            log.info("IPC: +close --force (deferred past a dismissed dialog): pane", .{});
            c.window.forceCloseSplitPane(pane);
        } else {
            log.info("IPC: +close --force (deferred past a dismissed dialog): window", .{});
            c.window.forceClose();
        }
    }
    if (waiting) if (self.msg_hwnd) |msg| {
        _ = w32.SetTimer(msg, msg_timer.force_close_retry, 50, null);
    };
}

pub fn performQuietCloses(self: *App) void {
    const n = self.quiet_close_count;
    var batch: [@import("pane_sidebar.zig").max_heads]QuietClose = undefined;
    @memcpy(batch[0..n], self.quiet_closes[0..n]);
    self.quiet_close_count = 0;
    log.info("sidebar quiet close tabs={d}", .{n});
    self.close_undo.beginGroup();
    defer self.close_undo.endGroup();
    for (batch[0..n]) |c| {
        // Asked again: each close may have closed the window already.
        if (!self.hasWindow(c.window) or c.window.closing) continue;
        c.window.paneSidebarCloseTab(c.tab);
    }
}

pub fn reapSurfaceHwnd(self: *App, hwnd: w32.HWND) void {
    const msg = self.msg_hwnd orelse return;
    _ = w32.PostMessageW(msg, WM_APP_REAP_SURFACE, @intFromPtr(hwnd), 0);
}

/// Perform a queued `WM_APP_REAP_SURFACE`: destroy the pane window, but only
/// once the two facts `surface_reap.reapable` asks for still hold. By the time
/// this runs the handle may have been freed with its parent window and even
/// recycled onto something else — see `surface_reap.zig`.
pub fn performSurfaceReap(hwnd: w32.HWND) void {
    var cls: [40]u16 = undefined;
    const n = w32.GetClassNameW(hwnd, &cls, cls.len);
    const class_matches = n > 0 and
        std.mem.eql(u16, cls[0..@intCast(n)], TERMINAL_CLASS_NAME);
    const userdata = w32.GetWindowLongPtrW(hwnd, w32.GWLP_USERDATA);
    if (!surface_reap.reapable(.{
        .class_matches = class_matches,
        .userdata = @bitCast(userdata),
    })) return;

    _ = w32.DestroyWindow(hwnd);
}

/// Re-run the split layout of the window owning the given terminal-surface
/// HWND — used when a pane's banner strip height changed (T101 collapse/
/// expand) so the terminal band under the strip grows/shrinks to match.
/// Resolves the Surface via GWLP_USERDATA with the same guard as
/// surfaceWndProc; silently no-ops for anything else.
/// Swap in the remote-session defaults when `remote` (T1951; see
/// `config/remote_effects.zig`) and remember which state the config now
/// reflects. Every config this app loads from disk goes through here, so the
/// effects follow the session and a value the user set by name is left alone.
pub fn applyRemoteEffects(alloc: Allocator, config: *Config, reduce: bool) void {
    remote_session.setReduced(reduce);
    const applied = remote_effects.apply(alloc, config, reduce) catch |err| {
        log.warn("low-power: could not turn the effects off err={}", .{err});
        return;
    };
    if (!reduce) return;
    var buf: [256]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    remote_effects.formatApplied(applied, &w) catch {};
    log.info("low-power: visual effects off (swapped: {s})", .{w.buffered()});
}

/// Should the expensive effects be off? Over Remote Desktop, or when the GL
/// the panes draw with is rasterized on the CPU (T1951).
pub fn effectsReducedWanted() bool {
    return remote_session.isRemote() or low_power.isSoftware();
}

/// `WM_WTSSESSION_CHANGE`: the session connected, disconnected, locked or
/// unlocked. Nobody can see a locked or disconnected session, so every window
/// stops presenting until it comes back; then re-check low-power mode.
pub fn onSessionChange(self: *App, code: usize) void {
    // Lock, unlock and connect switch the input desktop (T3274).
    w32.invalidateInputDesktop();
    if (remote_session.sessionHiddenAfter(code)) |hidden| {
        if (hidden != self.session_hidden) {
            log.info("session {s}: windows {s}", .{
                remote_session.eventName(code),
                if (hidden) "stop presenting" else "present again",
            });
        }
        self.session_hidden = hidden;
    }
    self.refreshLowPower();
    self.pollVisibility();
}

/// The monitor went to sleep, woke, or dimmed (T4240). Asleep, nobody can see
/// any window, and presenting into the dark display costs whole cores (the GL
/// driver spin-waits on occluded presents), so every window stops presenting
/// the way a locked session does; on waking each draws one catch-up frame.
pub fn onDisplayState(self: *App, state: display_state.State) void {
    const off = display_state.hides(state);
    if (off != self.display_off) {
        log.info("display {s}: windows {s}", .{
            @tagName(state),
            if (off) "stop presenting" else "present again",
        });
    }
    self.display_off = off;
    self.pollVisibility();
}

/// Nobody can see any window: the session is locked or disconnected, or the
/// monitor is asleep.
pub fn nothingSeen(self: *const App) bool {
    return self.session_hidden or self.display_off;
}

/// The visibility poll (every `VISIBILITY_POLL_MS`, and on session changes):
/// low-power mode follows the session and the renderer, and each window's
/// panes present only while somebody can see it.
pub fn pollVisibility(self: *App) void {
    self.refreshLowPower();
    if (occlusion.disabled()) return;
    // Counted over windows that own an HWND: a single-window-mode workspace
    // off show has none, and nothing it does can be seen.
    var with_hwnd: usize = 0;
    var iconic: usize = 0;
    for (self.windows.items) |w| {
        const h = w.hwnd orelse continue;
        with_hwnd += 1;
        if (w32.IsIconic(h) != 0) iconic += 1;
        const view = occlusion.windowView(h);
        const hidden = self.nothingSeen() or view.state != .visible;
        w.applyView(hidden, if (hidden) 0 else view.seen_permille);
    }
    // T2991: with nothing anybody could see, the next tick can only give the
    // same answer, so stop ticking - four wakeups a second for the life of a
    // minimized or locked process. Every way out of that state re-arms it
    // (`armVisibilityPoll`). This tick has already hidden every window.
    // A display asleep parks it the same way: waking is a WM_POWERBROADCAST.
    if (visibilityPollParks(self.nothingSeen(), with_hwnd, iconic)) {
        self.parkVisibilityPoll(if (self.session_hidden) "session hidden" else if (self.display_off) "display off" else "every window minimized");
    } else self.armVisibilityPoll();
}

/// The visibility poll may stop (T2991) when its answer cannot change until
/// an event this app is told about: the session is locked or disconnected
/// (`WM_WTSSESSION_CHANGE` ends that), or every window is minimized (a restore
/// is a `WM_SIZE`). No windows at all counts too - a new one re-arms it. A
/// covered window is NOT one of these: nothing says "uncovered", so only the
/// poll can see it come back.
pub fn visibilityPollParks(session_hidden: bool, windows: usize, iconic: usize) bool {
    return session_hidden or iconic >= windows;
}

/// Start the visibility poll if it is parked. The caller answers its own
/// window at once where that matters (a restore runs `refreshOcclusion`); the
/// poll takes over from the next tick. A no-op while it runs, so callers on
/// hot paths (every `WM_SIZE`) cost a branch.
pub fn armVisibilityPoll(self: *App) void {
    if (self.visibility_armed) return;
    const hwnd = self.msg_hwnd orelse return;
    if (w32.SetTimer(hwnd, VISIBILITY_TIMER_ID, VISIBILITY_POLL_MS, null) == 0) return;
    self.visibility_armed = true;
    if (self.visibility_parked_ms != 0) {
        log.debug("visibility poll resumed after {d} ms ticks={d}", .{
            std.time.milliTimestamp() - self.visibility_parked_ms, self.visibility_ticks,
        });
        self.visibility_parked_ms = 0;
    }
}

pub fn parkVisibilityPoll(self: *App, why: []const u8) void {
    if (!self.visibility_armed) return;
    const hwnd = self.msg_hwnd orelse return;
    _ = w32.KillTimer(hwnd, VISIBILITY_TIMER_ID);
    self.visibility_armed = false;
    self.visibility_parked_ms = std.time.milliTimestamp();
    log.debug("visibility poll parked ({s}) ticks={d}", .{ why, self.visibility_ticks });
}

test "visibility poll parks only when nothing can be seen (T2991)" {
    const t = std.testing;
    try t.expect(visibilityPollParks(true, 3, 0)); // locked
    try t.expect(visibilityPollParks(false, 2, 2)); // all minimized
    try t.expect(visibilityPollParks(false, 0, 0)); // no windows
    try t.expect(!visibilityPollParks(false, 2, 1)); // one on screen
    try t.expect(!visibilityPollParks(false, 1, 0)); // covered or shown: only the poll can tell
}

/// Bring the remote input of low-power mode, and the effects-off config, in
/// line with what the session and the renderer say now. Re-reads the config
/// and pushes it to every window and pane - live, no restart - only when the
/// effects decision changes, and says so once.
pub fn refreshLowPower(self: *App) void {
    const remote = remote_session.isRemote();
    const remote_changed = remote != low_power.isRemote();
    low_power.setRemote(remote);
    const want = remote or low_power.isSoftware();
    if (want == remote_session.reduced()) return;
    log.info("low-power: visual effects {s} ({s})", .{
        if (want) "off" else "back on",
        if (remote) "remote session" else if (low_power.isSoftware()) "software renderer" else "console",
    });
    const reduce = want;

    const alloc = self.core_app.alloc;
    const fp_before = self.configDiskFingerprint(&self.config);
    var new_config = Config.load(alloc) catch |err| {
        log.err("low-power: failed to reload config err={}", .{err});
        return;
    };
    defer new_config.deinit();
    applyRemoteEffects(alloc, &new_config, reduce);
    self.pushConfigToSurfaces(&new_config) catch |err| {
        log.err("low-power: config update error err={}", .{err});
    };
    // This read the files too (T4071): it is the load the watch compares to.
    self.rearmConfigWatch(&new_config, fp_before);
    // config_change re-laid every window out; the sidebar's shimmer reads the
    // motion switch at paint, so ask it for one.
    for (self.windows.items) |w| if (w.sidebar) |sb| sb.repaint();

    // Say so on a live session switch only: a machine with no GPU is found
    // to be one on every launch, and a balloon each time is noise.
    if (remote_changed) {
        const notice = remote_session.noticeText(reduce, remote);
        self.showDesktopNotificationText(notice.title, notice.body);
    }
}

/// Push an app-wide config to every pane, keeping what each pane was opened
/// with (T1957). `core.App.updateConfig` re-derives every pane from the APP
/// config, which clears a value only one pane carries - a `--command` pane's
/// `wait-after-command` - so its window closed under the user when the command
/// ended, after any low-power switch or reload. Each such pane is then
/// re-derived once more from the same config with its own values laid on top
/// (`surface_sticky`); a pane that carries none is derived exactly once.
pub fn pushConfigToSurfaces(self: *App, config: *const Config) !void {
    try self.core_app.updateConfig(self, config);
    for (self.core_app.surfaces.items) |s| {
        if (!s.sticky.any()) continue;
        self.pushConfigToSurface(s.core(), config);
    }
}

/// The one-pane form of `pushConfigToSurfaces`: re-derive `core_surface` from
/// `config` with the pane's own values (`Surface.sticky`) laid on top.
pub fn pushConfigToSurface(self: *App, core_surface: *CoreSurface, config: *const Config) void {
    const sticky = core_surface.rt_surface.sticky;
    if (!sticky.any()) {
        core_surface.updateConfig(config) catch |err| {
            log.err("surface config update error err={}", .{err});
        };
        return;
    }
    // A shallow copy: the scalar is ours, everything else still points into
    // `config`'s arena, which outlives this call.
    var own = config.shallowClone(self.core_app.alloc);
    defer own.deinit();
    sticky.apply(&own);
    core_surface.updateConfig(&own) catch |err| {
        log.err("surface config update error (sticky) err={}", .{err});
    };
}

/// Does the user want in-window motion at all? `SPI_GETCLIENTAREAANIMATION`
/// is the OS switch behind Settings ▸ Accessibility ▸ Visual effects ▸
/// "Animation effects" ("animate controls and elements inside windows"), and
/// turning it off means every chrome animation degrades to the instant state
/// swap it animates between (T58 decision 5, T149).
///
/// ONE resolution site on purpose: an accessibility preference honored by
/// some of the chrome and not the rest is worse than one honored by none of
/// it, because the half that keeps moving is the half the setting exists for.
/// Fails OPEN — an SPI call that errors leaves animations on, which is the
/// default every Windows install ships with.
pub fn clientAreaAnimationsEnabled() bool {
    // Over Remote Desktop every animated frame is a frame sent over the wire
    // (T1951): motion stops there, the same as with the setting off.
    if (remote_session.reduced()) return false;
    var enabled: i32 = 1;
    if (w32.SystemParametersInfoW(
        w32.SPI_GETCLIENTAREAANIMATION,
        0,
        @ptrCast(&enabled),
        0,
    ) == 0) return true;
    return enabled != 0;
}

pub fn relayoutOwnerWindow(hwnd: w32.HWND) void {
    const userdata = w32.GetWindowLongPtrW(hwnd, w32.GWLP_USERDATA);
    if (userdata == 0) return;
    const surface: *Surface = @ptrFromInt(@as(usize, @bitCast(userdata)));
    if (surface.hwnd == null or surface.hwnd.? != hwnd) return;
    // Live: this is the banner expanding or collapsing under the user's
    // click, so the pane below it resizes while they watch (T1031).
    surface.parent_window.layoutSplitsLive();
}

/// Open the config file in the default editor.
pub fn openConfigFile(self: *App) void {
    const config_path = configpkg.preferredDefaultFilePath(
        self.core_app.alloc,
    ) catch |err| {
        log.err("failed to get config path: {}", .{err});
        return;
    };
    defer self.core_app.alloc.free(config_path);

    // Convert to wide string for ShellExecuteW.
    var wbuf: [512]u16 = undefined;
    const wlen = std.unicode.utf8ToUtf16Le(&wbuf, config_path) catch return;
    if (wlen < wbuf.len) {
        wbuf[wlen] = 0;
        _ = w32.ShellExecuteW(
            null,
            std.unicode.utf8ToUtf16LeStringLiteral("open"),
            @ptrCast(&wbuf),
            null,
            null,
            w32.SW_SHOW,
        );
    }
}

/// True when the `GHOZTTY_STARTUP_FAIL` test seam names `which` (T1177).
///
/// Debug builds only, like every other seam in this file: a stray environment
/// variable must never be able to stop a user's terminal from opening. It
/// forces a startup state that is real in the field (a half-laid-down install,
/// a window class that would not register) and that an acceptance script has no
/// other way to build — there is no supported way to make window creation fail
/// from outside the process.
pub fn startupFailSeam(self: *App, which: []const u8) bool {
    if (comptime !build_config.is_debug) return false;
    const alloc = self.core_app.alloc;
    const value = std.process.getEnvVarOwned(alloc, "GHOZTTY_STARTUP_FAIL") catch return false;
    defer alloc.free(value);
    if (!std.mem.eql(u8, value, which)) return false;
    log.warn("startup failure seam active: {s} (debug test hook)", .{which});
    return true;
}

/// Present a fatal startup failure to the user (T1177), called by
/// `main_ghostty.zig` when any step of startup returns an error.
///
/// A free function with no `self`, because most of the failures it reports
/// happen BEFORE an App exists — `App.create` running out of memory is one of
/// them. `main_ghostty` discovers it with `@hasDecl`, which is how the win32
/// apprt gets a dialog while the apprts with a console keep stderr.
pub fn reportStartupFailure(stage: []const u8, err: anyerror) void {
    // A startup that ends in the dialog is still an ending, and the ledger
    // records it as one (T1686) - otherwise the next launch would read this
    // run's open entry and accuse it of having vanished, when in fact it
    // said exactly what went wrong.
    exit_reason.recordExit("startup-failed");
    startup_error.reportFatal(stage, err);
}

/// Tell the user, once, when the app came up but a startup precondition did
/// NOT (T1177). Today that is exactly one condition: the session agent is not
/// in the installation, which is what a half-laid-down install looks like from
/// in here (T1175). The terminal works without it, so this is a notice rather
/// than a refusal — but silence was the defect, and "session persistence
/// silently stopped existing" is precisely the kind of thing the user has to
/// discover the hard way otherwise.
pub fn showStartupWarningsIfAny(self: *App, owner: ?*Window) void {
    const failure = self.local_agent.resolveFailure() orelse return;
    if (failure != .agent_binary_missing) return;

    var buf: [startup_error.max_message]u8 = undefined;
    const text = startup_error.describeDegraded(
        &buf,
        "Ghoztty's session agent is missing from this installation.",
        "Terminals will still open, but they will not survive quitting or " ++
            "restarting Ghoztty, and the session chooser will be empty.",
        "Reinstall Ghoztty to restore it.",
    );
    startup_error.reportDegraded(
        self,
        if (owner) |w| w.hwnd else null,
        if (owner) |w| w.scale else 1.0,
        std.unicode.utf8ToUtf16LeStringLiteral("Session persistence unavailable"),
        text,
    );
}

/// Show the given config's load diagnostics in a dialog, if it has any
/// (T69). Without this the diagnostics only reach `log.err`, which is
/// invisible in a GUI-subsystem release build — the user just silently
/// gets defaults (Mac shows ConfigurationErrorsController, GTK the
/// config-errors dialog). "Open Config" launches the editor, "Ignore"
/// carries on with the settings that did parse.
pub fn showConfigErrorsIfAny(
    self: *App,
    config: *const Config,
    owner: ?*Window,
) void {
    const diags = &config._diagnostics;
    if (diags.empty()) return;

    const alloc = self.core_app.alloc;
    var buf: std.Io.Writer.Allocating = .init(alloc);
    defer buf.deinit();
    const items = diags.items();
    // Cap the list so a wildly broken file can't build a dialog taller
    // than the screen.
    const shown = @min(items.len, 8);
    buf.writer.print(
        "{d} issue{s} found while loading the configuration:\n\n",
        .{ items.len, if (items.len == 1) "" else "s" },
    ) catch return;
    for (items[0..shown]) |*diag| {
        diag.format(&buf.writer) catch return;
        buf.writer.writeByte('\n') catch return;
    }
    if (items.len > shown) {
        buf.writer.print(
            "\u{2026}and {d} more.\n",
            .{items.len - shown},
        ) catch return;
    }
    buf.writer.writeAll(
        "\nGhoztty is running with the remaining settings.",
    ) catch return;

    const text = buf.toOwnedSliceSentinel(0) catch return;
    defer alloc.free(text);
    const text_w = std.unicode.utf8ToUtf16LeAllocZ(alloc, text) catch return;
    defer alloc.free(text_w);

    const refocus: ?w32.HWND = if (owner) |win|
        (if (win.getActiveSurface()) |s| s.hwnd else null)
    else
        null;
    const result = ConfirmDialog.show(
        self,
        if (owner) |win| win.hwnd else null,
        if (owner) |win| win.scale else 1.0,
        refocus,
        .{
            .title = std.unicode.utf8ToUtf16LeStringLiteral("Configuration Errors"),
            .text = text_w,
            .icon = .warning,
            .ok_label = std.unicode.utf8ToUtf16LeStringLiteral("Open Config"),
            .cancel_label = std.unicode.utf8ToUtf16LeStringLiteral("Ignore"),
        },
    );
    if (result == .ok) self.openConfigFile();
}

/// True while `pumpIpc` is draining, so a handler that reaches a pump point of
/// its own (an IPC-created window that resolves the agent, say) does not recurse
/// into the drain it is already inside.
var ipc_pumping: bool = false;

/// The `gui_pump` hook (T188). `ctx` is the `*App`.
pub fn pumpIpcHook(ctx: ?*anyopaque) void {
    const self: *App = @ptrCast(@alignCast(ctx orelse return));
    self.pumpIpc();
}

/// Serve every IPC request already marshalled to the GUI thread, then return.
///
/// Deliberately narrow: `PeekMessageW` is filtered to `WM_APP_IPC` on the
/// message-only window, so this never dispatches paint, focus, timer or input
/// messages and therefore cannot re-enter a WndProc the way a general nested
/// pump would (which is the T48 deadlock's shape). `IpcServer.deinit` runs the
/// identical drain for the same reason.
///
/// Called from the blocking stretches of startup — see `gui_pump` — where the
/// alternative is a listener thread parked on `Pending.done` for the whole
/// restore while its client waits.
pub fn pumpIpc(self: *App) void {
    const hwnd = self.msg_hwnd orelse return;
    if (ipc_pumping) return;
    ipc_pumping = true;
    defer ipc_pumping = false;

    // T1688: a request that would resolve the local agent is not served from
    // inside the resolve that is already doing it — it would get "none" and
    // open a window that is never persisted. Hold those back and put them on
    // the queue again AFTER the drain (re-posting inside the loop would hand
    // them straight back to it), so the main loop serves them once the resolve
    // returns. Bounded: past eight held at once the rest are served as before,
    // which is the old race and never a stuck caller.
    var deferred: [8]*IpcServer.Pending = undefined;
    var n_deferred: usize = 0;
    const resolving = self.local_agent.resolving;
    const persistence = self.config.@"session-persistence" and !resolveDeferDisabled();

    var msg: w32.MSG = undefined;
    while (w32.PeekMessageW(&msg, hwnd, WM_APP_IPC, WM_APP_IPC, w32.PM_REMOVE) != 0) {
        if (msg.wParam != 0) {
            const pending: *IpcServer.Pending = @ptrFromInt(msg.wParam);
            if (n_deferred < deferred.len and
                resolve_defer.shouldDefer(pending.request_json, resolving, persistence))
            {
                deferred[n_deferred] = pending;
                n_deferred += 1;
                continue;
            }
            IpcServer.serveOnGuiThread(pending);
        }
    }

    for (deferred[0..n_deferred]) |pending| {
        log.info("IPC: new-window held until the local-agent resolve finishes", .{});
        if (w32.PostMessageW(hwnd, WM_APP_IPC, @intFromPtr(pending), 0) == 0) {
            // The queue refused it: serving it now, without persistence, beats
            // leaving its listener thread waiting forever.
            IpcServer.serveOnGuiThread(pending);
        }
    }
}
