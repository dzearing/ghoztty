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

const Allocator = App.Allocator;
const RELAY_SID_TIMER_ID = App.RELAY_SID_TIMER_ID;
const RestoreTransport = App.RestoreTransport;
const frontmostLastOrder = App.frontmostLastOrder;
const log = App.log;
const restoreWindowHasAttachableLeaf = App.restoreWindowHasAttachableLeaf;
const restoreWindowHeldByLiveViewer = App.restoreWindowHeldByLiveViewer;

/// Options for opening a remote-machine window (the shared open path below).
/// All string values are REMOTE-native and forwarded verbatim in the agent
/// OPEN (never wrapped by the local shell table). Slices are borrowed for the
/// duration of the call — `openDialedWindow` copies what it retains.
pub const RemoteOpenOptions = struct {
    /// cwd ON THE REMOTE MACHINE, or null for the agent's default.
    working_directory: ?[]const u8 = null,
    /// Shell ON THE REMOTE MACHINE, or null for the agent's default.
    shell: ?[]const u8 = null,
    /// Command to run instead of an interactive shell, or null.
    command: ?[]const u8 = null,
    /// Register the new window under this IPC name for later targeting.
    ipc_name: ?[]const u8 = null,
    /// Title override to apply to the new window, or null.
    title: ?[]const u8 = null,
    /// Bring the new window to the foreground (false ⇒ show inactive).
    activate: bool = true,
    /// The machine identity being dialed (T68): recorded on the window so
    /// "New Window" on it can re-dial the same agent. Strings borrowed;
    /// `Window.setRemoteMachine` dupes.
    machine: ?Window.RemoteMachine = null,
    /// ATTACH to this existing session instead of OPENing a fresh one (T320,
    /// resuming a browsed session). Borrowed for the duration of the call.
    /// Non-null suppresses the per-host cwd/shell defaults below: an ATTACH's
    /// shell and working directory were fixed when its session was first
    /// opened, and sending them again would describe a spawn that is not
    /// happening.
    session_id: ?[]const u8 = null,
    /// The pane id to ADOPT for an ATTACH (T1317): the id the session's
    /// still-running shell carries in `$GHOZTTY_PANE_ID`, from the far
    /// machine's layout record. Null mints a fresh one. Borrowed.
    pane_id: ?[]const u8 = null,
    /// The window's own gradient (T1832): a window opened by hand, or with
    /// `--from-focused --color=random`, in the elevated style.
    desk_variant: ?desk_palette.Variant = null,
    /// `title` was typed by the user rather than set by a script (T3352: a
    /// relaunch restoring a relay window's user-set pin).
    title_by_user: bool = false,
    /// The relay record this window supersedes (T3352): a launch restore
    /// re-attaching that entry's session. Borrowed.
    manifest_replacing: ?[]const u8 = null,
};

/// `IncompatibleVersion` is kept apart from `DialFailed` for the reason T319
/// kept `Unauthorized` apart from it in the restore path (T628): the machine
/// answered, so every sentence about reaching it is a wrong answer, and the
/// only fix is updating a side.
pub const RemoteOpenError = error{ DialFailed, IncompatibleVersion, CreateFailed } || Allocator.Error;

/// The ONE remote-window open tail (T22c decision 6): build the `.remote`
/// surface overrides from a completed dial, create the window, hand it
/// ownership of the transport, and apply title/activation. Shared by the
/// `+new-remote-window` IPC verb (both TCP and relay) and the machine chooser.
///
/// Takes ownership of `dialed`: on success the returned window owns it (torn
/// down in `Window.deinit`); on `CreateFailed` this frees it before returning,
/// so callers never double-free.
pub fn openDialedWindow(
    self: *App,
    dialed: Window.RemoteDialed,
    opts: RemoteOpenOptions,
) error{ CreateFailed, OutOfMemory }!*Window {
    const conn = switch (dialed) {
        inline else => |d| d.conn,
    };

    // Per-host defaults (T174): a NEW remote window takes this machine's stored
    // cwd + shell, and an explicit value from the caller (the chooser, or the
    // `+new-remote-window` flags, or T68's inheritance) always wins. Mac does
    // this in `Machine.applyOpenDefaults`; win32 has ONE open tail, so this is
    // the single seeding site. Only ever an OPEN — an ATTACH (T320) resumes a
    // session whose shell and cwd were fixed when it was first opened, so it
    // skips the lookup entirely rather than sending values nothing will read.
    var defaults: host_defaults.Resolved = .{};
    if (opts.session_id == null) {
        if (opts.machine) |machine| host_defaults.lookup(
            self.core_app.alloc,
            machine.hostDefaultsKey(),
            &defaults,
        );
    }

    const overrides: Surface.Overrides = .{
        .pane_id = opts.pane_id,
        .remote = .{
            .connection = conn,
            .working_directory = opts.working_directory orelse defaults.workingDirectory(),
            .shell = opts.shell orelse defaults.shell(),
            .command = opts.command,
            .session_id = opts.session_id,
        },
    };

    const window = self.createWindow(.{
        .surface_overrides = &overrides,
        .ipc_name = opts.ipc_name,
        .desk_variant = opts.desk_variant,
        // T1797: a `+new-remote-window` without `--focus` opens in the
        // background from its very first show. Re-showing it inactive AFTER a
        // normal first show was too late: that show had already activated it.
        .background = !opts.activate,
    }) catch |err| {
        log.warn("remote window: create window failed err={}", .{err});
        dialed.deinitDestroy(self.core_app.alloc);
        return error.CreateFailed;
    };
    window.setRemoteDialed(dialed);
    if (opts.machine) |machine| {
        window.setRemoteMachine(machine) catch |err| {
            // Non-fatal: the window works; only T68 "New Window inherits the
            // remote host" degrades to a local window for this one.
            log.warn("remote window: recording machine identity failed err={}", .{err});
        };
    }

    // T3352: record a relay window so it comes back at the next launch. After
    // the machine (its resolved name is what gets recorded) and before the
    // title (whose setter writes the pin into this entry).
    self.recordRelayWindow(window, opts);

    if (opts.title) |title| window.setTitleOverrideBy(title, if (opts.title_by_user) .user else .script);
    if (opts.activate) if (window.hwnd) |hwnd| {
        _ = w32.SetForegroundWindow(hwnd);
    };
    return window;
}

/// Dial an enrolled relay device and open a window on it. The relay half of
/// the shared open path (T22c): both the `--relay`/`--device` IPC verb and the
/// machine chooser route through here so there is ONE relay-open path. The
/// caller resolves the bearer `token` (so it can shape its own no-credential
/// UX) and maps the two failure modes onto its own messaging.
pub fn openRelayWindow(
    self: *App,
    relay_base: []const u8,
    device: []const u8,
    token: []const u8,
    opts: RemoteOpenOptions,
) RemoteOpenError!*Window {
    const alloc = self.core_app.alloc;
    const dialed = try alloc.create(relay_dial.Dialed);
    dialed.* = relay_dial.dial(alloc, relay_base, device, token, .raw) catch |err| {
        log.warn(
            "remote window: relay dial failed relay={s} device={s} err={}",
            .{ relay_base, device, err },
        );
        alloc.destroy(dialed);
        return remoteOpenErrorFor(err);
    };
    var opts_with_machine = opts;
    opts_with_machine.machine = .{ .relay = .{ .base = relay_base, .device = device, .token = token } };
    return self.openDialedWindow(.{ .relay = dialed }, opts_with_machine);
}

/// Record a just-opened RELAY window in `relay_manifest` (T3352) so the next
/// launch can re-attach it. Direct-TCP and local windows are not recorded (Mac
/// records relay windows only: a TCP endpoint is not an account resource and
/// has no stable identity to come back to). `opts.manifest_replacing` is the
/// entry a launch restore is superseding, dropped in the same write.
pub fn recordRelayWindow(self: *App, window: *Window, opts: RemoteOpenOptions) void {
    const machine = window.remote_machine orelse return;
    const relay = switch (machine) {
        .relay => |r| r,
        .tcp => return,
    };
    const id = self.relay_manifest.register(.{
        .relay_base = relay.base,
        .device = relay.device,
        .session_id = opts.session_id,
        .name = relay.name,
        .name_pinned = relay.name_pinned,
        .ipc_name = opts.ipc_name,
    }, opts.manifest_replacing) catch |err| {
        log.warn("relay window record: register failed err={}", .{err});
        return;
    };
    window.relay_manifest_id = id;
    log.info("relay window record: registered device={s} session={s} name={s} pinned={}", .{
        relay.device,
        opts.session_id orelse "(pending)",
        relay.name orelse "",
        relay.name_pinned,
    });
    if (opts.session_id == null) self.armRelaySidCapture();
}

/// Poll every 500 ms, for up to 30 s, for the session ids recorded relay
/// windows are still missing (T3352). The pane learns its id only once the far
/// agent has answered the OPEN, a network round trip after the window exists;
/// Mac polls the same way (`RemoteSessionManifest.captureSessionID`).
pub fn armRelaySidCapture(self: *App) void {
    self.relay_sid_ticks = 60;
    const mh = self.msg_hwnd orelse return;
    _ = w32.SetTimer(mh, RELAY_SID_TIMER_ID, 500, null);
}

pub fn tickRelaySidCapture(self: *App) void {
    var pending: usize = 0;
    for (self.windows.items) |win| {
        const id = &(win.relay_manifest_id orelse continue);
        const entry = self.relay_manifest.find(id) orelse continue;
        if (entry.session_id != null) continue;
        if (firstPaneSessionId(win)) |sid| {
            self.relay_manifest.setSessionId(id, sid);
            log.info("relay window record: session captured session={s}", .{sid});
        } else pending += 1;
    }
    if (self.relay_sid_ticks > 0) self.relay_sid_ticks -= 1;
    if (pending == 0 or self.relay_sid_ticks == 0) {
        if (self.msg_hwnd) |mh| _ = w32.KillTimer(mh, RELAY_SID_TIMER_ID);
        if (pending > 0) log.warn("relay window record: {d} window(s) never reported a session id", .{pending});
    }
}

/// Whether a live target already answers to `name` (T3352: a restored relay
/// window must not steal a name somebody registered while it was gone).
pub fn ipcNameTaken(self: *App, name: []const u8) bool {
    for (self.ipc_registry.entries.items) |e| {
        if (std.mem.eql(u8, e.name, name)) return true;
    }
    return false;
}

/// The session id of `win`'s first terminal pane (Mac: `surfaceTree.first`),
/// or null while it has none.
pub fn firstPaneSessionId(win: *Window) ?[]const u8 {
    if (win.tab_count == 0) return null;
    var it = win.tab_trees[0].iterator();
    while (it.next()) |entry| {
        const surface = entry.view.surface() orelse continue;
        if (!surface.core_surface_ready) continue;
        const sid = surface.core_surface.remoteSessionId() orelse continue;
        if (sid.len == 0) continue;
        return sid;
    }
    return null;
}

/// GUI thread (T3352): reopen the relay windows a `RelayWindowRestore` worker
/// dialed and found alive, and settle every other entry's fate. Each restored
/// window's registration supersedes its old entry in one write; a session the
/// far agent no longer knows is removed; anything the worker could not reach
/// is released and stays for the next launch. Returns how many reopened.
pub fn adoptRelayWindowRestore(self: *App, job: *RelayWindowRestore.Job) usize {
    var restored: usize = 0;
    for (job.items) |*item| {
        const id = item.entry.id;
        switch (item.fate) {
            .drop => {
                self.relay_manifest.remove(id);
                continue;
            },
            .keep => {
                self.relay_manifest.releaseRestore(id);
                continue;
            },
            .restore => {},
        }
        const sid = item.entry.session_id orelse {
            self.relay_manifest.remove(id);
            continue;
        };
        const machine: Window.RemoteMachine = .{ .relay = .{
            .base = item.entry.relay_base,
            .device = item.entry.device,
            .token = job.token,
            .name = item.entry.name,
            .name_pinned = item.entry.name_pinned,
        } };
        // The app is leaving, or a live pane already holds this session (a
        // second ATTACH would evict it): leave the entry for a later launch.
        if (self.quit_requested or self.paneForSession(sid, machine) != null) {
            log.info("relay window restore: session={s} skipped (quitting or already open)", .{sid});
            self.relay_manifest.releaseRestore(id);
            continue;
        }
        const dialed = item.dialed orelse {
            self.relay_manifest.releaseRestore(id);
            continue;
        };
        // Ownership moves to the window (or `openDialedWindow` frees it).
        item.dialed = null;
        // A name somebody else has taken since stays theirs; the window comes
        // back unnamed rather than stealing the target.
        const ipc_name: ?[]const u8 = if (item.entry.ipc_name) |n|
            (if (self.ipcNameTaken(n)) null else n)
        else
            null;
        _ = self.openDialedWindow(dialed, .{
            .session_id = sid,
            .ipc_name = ipc_name,
            .title = item.entry.window_title,
            .title_by_user = item.entry.title_by_user,
            .machine = machine,
            .activate = false,
            .manifest_replacing = id,
        }) catch |err| {
            log.warn("relay window restore: reopen failed session={s} err={}", .{ sid, err });
            self.relay_manifest.releaseRestore(id);
            continue;
        };
        log.info("relay window restore: reattached device={s} session={s} name={s}", .{
            item.entry.device,
            sid,
            ipc_name orelse "",
        });
        restored += 1;
    }
    log.info("relay window restore: {d} of {d} window(s) reopened", .{ restored, job.items.len });
    return restored;
}

/// Resume ONE browsed session of the LOCAL agent (T320): open a window whose
/// first pane ATTACHes to `session_id` instead of OPENing a fresh shell. The
/// machine chooser's session roster produces the id; this is the same override
/// shape launch-time restore builds (`restoreAttachOverride`), which is the
/// point — a resume is a restore of one leaf, on demand.
///
/// `pane_id` is the layout manifest's recorded id for that session when the
/// caller found one (T113: the shell we are attaching to still carries it in
/// `$GHOZTTY_PANE_ID`). Both slices are borrowed for the duration of the call.
/// Give a window built by a single-session resume the name its layout record
/// carries (T1296). A resume is a restore of ONE leaf, and until this it was the
/// only restore path that rebuilt a pane without rebuilding what the pane was
/// called — so a user who resumed three sessions on another machine got three
/// windows they could not tell apart.
///
/// The two kinds of name are applied differently, and deliberately so:
///
///   * a PINNED name is the one the user typed (`+rename` / the rename dialog),
///     so it goes back as a pin and outranks whatever the shell says next;
///   * an unpinned one is the pane's last terminal-reported title, so it goes in
///     on the terminal-reported path and the first title the resumed shell emits
///     replaces it normally — the same rule `restoreLeafPresentation` follows
///     for a full restore, and the reason a shell title can never masquerade as
///     a name the user chose.
pub fn applyResumeName(window: *Window, name: ?SessionRoster.WindowName) void {
    const n = name orelse return;
    if (n.text.len == 0) return;
    if (n.pinned) {
        window.setTitleOverrideBy(n.text, if (n.by_user) .user else .script);
        return;
    }
    if (window.tab_count == 0) return;
    const surface = window.tab_active_pane[window.active_tab].surface() orelse return;
    const alloc = window.app.core_app.alloc;
    const z = alloc.dupeZ(u8, n.text) catch return;
    defer alloc.free(z);
    surface.setTitle(z);
}

pub fn resumeLocalSession(
    self: *App,
    session_id: []const u8,
    pane_id: ?[]const u8,
    /// The name the machine's layout record has for this session's window, or
    /// null when it has none (persistence off, a session no window recorded).
    name: ?SessionRoster.WindowName,
) !*Window {
    // No agent ⇒ nothing to attach to. Opening a plain window instead would
    // silently give the user a fresh shell in place of the session they picked.
    const conn = self.local_agent.sharedConnection() orelse {
        log.warn("resume session: no local agent connection", .{});
        return error.NoAgent;
    };
    var ov: Surface.Overrides = .{
        .pane_id = pane_id,
        .remote = .{
            .connection = conn,
            .local_agent = true,
            .session_id = session_id,
        },
    };
    log.info("resume session: attaching local session id={s}", .{session_id});
    const window = try self.createWindow(.{ .surface_overrides = &ov });
    applyResumeName(window, name);
    if (window.hwnd) |hwnd| _ = w32.SetForegroundWindow(hwnd);
    return window;
}

/// What can go wrong rebuilding a machine's whole topology. Both arms are
/// user-facing (the chooser turns them into a footer hint), which is why "the
/// agent had nothing for us" is NOT one of them — that is a successful pull with
/// a count of zero, and it deserves a different sentence.
pub const RestoreAllError = error{
    /// No connection to the local agent, so there is nothing to pull from.
    NoAgent,
    /// GET_LAYOUTS failed or came back unreadable — a transport fault, not an
    /// empty machine. Answering "nothing to restore" here would be a lie.
    PullFailed,
    /// The relay refused the dial outright (T336): the machine is unreachable
    /// or its agent is down.
    DialFailed,
    /// The relay rejected our bearer (401/403). Distinct from `DialFailed`
    /// because the fix is the account row, not the network — the same split
    /// T319 drew for the roster.
    Unauthorized,
    /// The far agent answered and disagrees about the protocol version (T628).
    /// Distinct for the third time and for the third reason: the fix is an
    /// update, and the machine this is said about is demonstrably up.
    IncompatibleVersion,
};

/// GUI thread (T618): rebuild the windows a `RestoreAllLocal` worker pulled —
/// THIS machine's whole topology, sourced from the layout blobs its own agent
/// holds (T335, Mac's `resumeAllSessions`). Returns how many windows were
/// rebuilt (0 is a valid answer — the agent may hold nothing, or everything it
/// holds may already be open here).
///
/// The point of the exercise is the SOURCE: the topology comes from the AGENT's
/// copy, not from this box's `session-layout.json`. That is what makes it work
/// after the manifest is gone — a crash, a wiped profile, a first run on a
/// machine whose agent outlived its app — which is exactly when a user wants
/// their windows back and exactly when launch-time restore can do nothing. Mac
/// states the same property (`SessionLayoutRestore.swift:586-588`).
///
/// The BLOCKING half already happened, on a worker thread: `GET_LAYOUTS` and the
/// `LIST_SESSIONS` liveness probe, each carrying a `restore_probe_timeout_ns`
/// budget, so a wedged agent used to cost ~4 s of stopped message loop right
/// here (T618 — T339 is the same move for the cross-machine arm). What must
/// still happen on THIS thread is the deciding: `createWindow` and everything
/// under it is GUI-thread-only, and the double-attach guard has to be re-applied
/// against the LIVE panes, because the worker's probe is a snapshot and a pane
/// can have attached to one of these sessions in between.
pub fn adoptRestoreAllLocal(self: *App, job: *RestoreAllLocal.Job) RestoreAllError!usize {
    // The app is on its way out: building windows now would race teardown, and
    // the user is not going to see them.
    if (self.quit_requested) {
        log.info("restore all: reply landed while quitting; dropping the rebuild", .{});
        return 0;
    }

    // RE-RESOLVE rather than rebuilding over the pointer the worker borrowed.
    // The agent can have crashed and been re-dialed while that worker was
    // blocked, and `LocalAgent.retire` keeps the replaced allocation alive
    // precisely so the pointer stays safe to HOLD (T145) — not current to use.
    // Windows attached over a retired connection would be dead on arrival.
    const conn = self.local_agent.sharedConnection() orelse {
        log.warn("restore all: the local agent went away while its layouts were being read", .{});
        return error.NoAgent;
    };

    // The worker only ever leaves this null alongside an `err` the chooser has
    // already turned into a sentence; treating it as a failed pull rather than
    // an empty machine keeps "nothing to restore" honest.
    const decoded = job.decoded orelse return error.PullFailed;

    const attach_ptr = job.probe.attachSet();
    const held_ptr = job.probe.heldSet();

    // T3137: the window that was in front is built last, so it ends in front.
    const gpa = self.core_app.alloc;
    const order_buf: ?[]usize = gpa.alloc(usize, decoded.windows.len) catch null;
    defer if (order_buf) |b| gpa.free(b);
    if (order_buf) |ob| frontmostLastOrder(gpa, decoded.windows, ob);

    var restored: usize = 0;
    // T3206: the last window built - the frontmost - goes on show at the end.
    var front: ?*Window = null;
    for (0..decoded.windows.len) |pos| {
        const win = decoded.windows[if (order_buf) |ob| ob[pos] else pos];
        // Mac's double-attach guard (`SessionLayoutRestore.swift:695-699`) in the
        // identity win32 actually has: the agent rebinds a session to the NEWEST
        // attach, so rebuilding a window whose panes are already on screen would
        // quietly steal them from the window that has them — and the user would
        // watch their own terminal go blank to make a copy of itself.
        //
        // It runs FIRST, ahead of the liveness gates: our own open window's
        // sessions read as held by a live viewer (they are — by us), and a skip
        // that says "you are already looking at this" is a better answer than a
        // silent drop for the same fact.
        if (self.windowIsOpenOn(win, null)) {
            log.info("restore all: '{s}' is already open here, skipping", .{win.id});
            continue;
        }
        // T851: the same window open in ANOTHER running instance. Rebuilding it
        // here would take it off their screen, so say so and leave it.
        if (restoreWindowHeldByLiveViewer(win, held_ptr)) {
            log.info(
                "restore all: '{s}' is open in another running instance; leaving it there",
                .{win.id},
            );
            continue;
        }
        if (!restoreWindowHasAttachableLeaf(win, attach_ptr)) continue;
        const tr: RestoreTransport = .local(conn);
        // T3206: in single-window mode each is built PARKED behind the one on
        // show, the launch restore's rule (T3187), not switched to in turn.
        front = self.restoreWindowShown(win, tr, attach_ptr, self.restoreParksBehindShown()) catch |err| {
            log.warn("restore all: window '{s}' failed err={}", .{ win.id, err });
            continue;
        };
        restored += 1;
    }
    self.showRestoredFront(front);

    if (restored > 0) {
        log.info("restore all: rebuilt {d} window(s) from the agent's layouts", .{restored});
        // The rebuilt windows are this box's again: record them locally so the
        // NEXT launch restores them from the manifest without the round trip
        // (Mac's `bindLocal`). Deliberately NOT done for a cross-machine
        // rebuild — those windows are not ours to promise back, and
        // `captureSessionLayout` skips them anyway.
        self.markLayoutDirty();
    } else {
        log.info("restore all: nothing to rebuild ({d} layout(s) held)", .{decoded.windows.len});
    }
    return restored;
}

/// GUI thread (T339): rebuild the windows a `RestoreAllRelay` worker prepared,
/// each on the transport that worker dialed for it. Returns how many were
/// rebuilt; the job's remaining dials are freed by `Job.destroy`, so every early
/// return here is safe rather than a leaked connection per window.
///
/// The dials are already open, so nothing in this function blocks on the
/// network. What it must still do on this thread is the DECIDING — `createWindow`
/// and everything under it is GUI-thread-only — and re-applying the
/// double-attach guard against the LIVE panes: the worker filtered against a
/// snapshot taken before it dialed, and a pane can have attached to one of these
/// sessions in between (a second chooser, an IPC resume, the reconnect ladder).
pub fn adoptRestoreAll(self: *App, job: *RestoreAllRelay.Job) usize {
    // The app is on its way out: building windows now would race teardown, and
    // the user is not going to see them. Every dial the job holds is freed with
    // it.
    if (self.quit_requested) {
        log.info("restore all: reply landed while quitting; dropping the rebuild", .{});
        return 0;
    }

    const attach_ptr = job.probe.attachSet();
    const machine = job.machine();
    // T3137: the window that was in front is built last, so it ends in front.
    const gpa = self.core_app.alloc;
    const order_buf: ?[]usize = order: {
        const buf = gpa.alloc(usize, job.prepared.len) catch break :order null;
        const front = gpa.alloc(bool, job.prepared.len) catch {
            gpa.free(buf);
            break :order null;
        };
        defer gpa.free(front);
        for (job.prepared, front) |p, *f| f.* = session_layout.isFront(p.win);
        restore_pacing.frontmostLast(front, buf);
        break :order buf;
    };
    defer if (order_buf) |b| gpa.free(b);

    var restored: usize = 0;
    // T3206: the last window built - the frontmost - goes on show at the end.
    var front: ?*Window = null;
    for (0..job.prepared.len) |pos| {
        const p = &job.prepared[if (order_buf) |ob| ob[pos] else pos];
        if (self.windowIsOpenOn(p.win, machine)) {
            log.info("restore all: '{s}' is already open here, skipping", .{p.win.id});
            continue;
        }
        const dialed = p.dialed orelse continue;
        const tr: RestoreTransport = .{
            .conn = dialed.conn(),
            .local_agent = false,
            .dialed = dialed,
            .machine = machine,
            // The far machine's monitors are not ours (T336).
            .reanchor = true,
        };
        // Ownership moves with the transport: `restoreWindow` hands it to the
        // window it builds and frees it itself on every failure path, so the
        // job must not free it a second time.
        p.dialed = null;
        // T3206: parked behind the one on show in single-window mode.
        front = self.restoreWindowShown(p.win, tr, attach_ptr, self.restoreParksBehindShown()) catch |err| {
            log.warn("restore all: window '{s}' failed err={}", .{ p.win.id, err });
            continue;
        };
        restored += 1;
        // T3389: the window just rebuilt registered a fresh record entry; the
        // ones the sign-out kept for its sessions are now duplicates, and the
        // record replay that follows this sign-in must not attach them again.
        if (job.signin) self.supersedeRecordFor(job.base, job.device, p.win);
    }
    self.showRestoredFront(front);

    if (restored > 0) {
        log.info("restore all: rebuilt {d} window(s) from the agent's layouts", .{restored});
    } else {
        log.info("restore all: nothing to rebuild ({d} layout(s) held)", .{job.held});
    }
    return restored;
}

/// Snapshot the session ids our panes currently hold on `scope` (null ⇒ this
/// box's agent), deep-copied so a worker thread can use them after this returns.
/// Caller frees each id and the slice — `RestoreAllRelay.Job.destroy` does.
///
/// GUI thread only: it walks the live window tree, which is exactly what a
/// worker may not do.
pub fn openSessionIdsOn(
    self: *const App,
    alloc: Allocator,
    scope: ?Window.RemoteMachine,
) ![][]u8 {
    var out: std.ArrayList([]u8) = .empty;
    errdefer {
        for (out.items) |id| alloc.free(id);
        out.deinit(alloc);
    }
    for (self.windows.items) |win| {
        if (!windowIsOn(win, scope)) continue;
        for (0..win.tab_count) |t| {
            var it = win.tab_trees[t].iterator();
            while (it.next()) |entry| {
                const surface = entry.view.surface() orelse continue;
                if (!surface.core_surface_ready) continue;
                const sid = surface.core_surface.remoteSessionId() orelse continue;
                if (sid.len == 0) continue;
                try out.append(alloc, try alloc.dupe(u8, sid));
            }
        }
    }
    return out.toOwnedSlice(alloc);
}

/// Close every window this account opened, remembering what they were holding
/// (T713). Called on a successful relay SIGN-OUT, from the GUI thread.
///
/// Returns how many windows were closed. The sessions are DETACHED, never
/// ended: they keep running on the machines that host them, which is what makes
/// `restoreRelayWindowsForSignIn` a restore rather than a fresh start, and what
/// keeps a sign-out from killing work on somebody else's box.
///
/// Direct-TCP remote windows and local windows are untouched — nobody signed in
/// to open them (`relay_signout.isAccountBacked`).
pub fn suspendRelayWindowsForSignOut(self: *App) usize {
    const alloc = self.core_app.alloc;

    // Snapshot first: `Window.close` destroys the HWND, whose WM_DESTROY
    // handler removes it from `self.windows` (the `close_all_windows` rule).
    const snapshot = alloc.dupe(*Window, self.windows.items) catch |err| {
        log.err("relay sign-out: window snapshot failed err={}", .{err});
        return 0;
    };
    defer alloc.free(snapshot);

    var closed: usize = 0;
    for (snapshot) |window| {
        const machine = window.remote_machine orelse continue;
        if (!relay_signout.isAccountBacked(machine)) continue;
        const relay = machine.relay;

        // Read the sessions BEFORE the close: after it the panes are gone.
        const sessions = self.openSessionIdsOn(alloc, machine) catch &.{};
        defer {
            for (sessions) |s| alloc.free(s);
            if (sessions.len > 0) alloc.free(sessions);
        }
        self.relay_suspended.add(alloc, relay.base, relay.device, sessions) catch |err| {
            // The close still happens: leaving an authenticated window open
            // because we could not write a note about it would be the wrong way
            // to fail. The user's way back is the chooser's Restore All.
            log.warn("relay sign-out: could not record device={s} err={}", .{ relay.device, err });
        };

        relay_signout.pinDetachAll(window);
        // Sign-out's close, not the user's: nothing to undo (T1874). Its relay
        // record stays, so a later launch can still re-attach (T3352).
        self.relay_signing_out = true;
        defer self.relay_signing_out = false;
        window.closeNow();
        closed += 1;
    }

    if (closed > 0) log.info(
        "relay sign-out: closed {d} account window(s); their sessions keep running",
        .{closed},
    );
    return closed;
}

/// Replay what the last sign-out suspended (T713), then the relay-window record
/// (T3389). Called on a successful relay SIGN-IN, from the GUI thread. Returns
/// how many machines a layout rebuild was started for.
///
/// Two passes, in order, so they can never both attach one session:
///
///   1. each suspended machine rebuilds asynchronously through
///      `RestoreAllRelay` from its own layouts, which keeps a multi-pane window
///      whole (there is no chooser to report to — `chooser_id` 0 matches none,
///      the same path a restore whose chooser closed takes). Every window it
///      rebuilds supersedes the record entries for its sessions
///      (`supersedeRecordFor`);
///   2. once the last of those has landed (`signInRebuildLanded`), the record
///      is replayed through `RelayWindowRestore` - Mac's sign-in path - which
///      brings back what the far layouts never described: a window opened with
///      `+new-remote-window`, or one left open at a quit while signed out.
///
/// The suspended set is CONSUMED whatever happens. A restore that cannot start
/// is not retried on the next sign-in: by then the user has had every chance to
/// decide those windows are gone, and the chooser's Restore All is the button
/// that says otherwise. The record is mark-don't-drain, so what it cannot reach
/// stays for the next launch or sign-in.
pub fn restoreRelayWindowsForSignIn(self: *App) usize {
    const started = self.startSignInRebuilds();
    self.relay_signin_pending += started;
    if (started > 0) {
        log.info("relay sign-in: restoring windows on {d} machine(s)", .{started});
    }
    // Nothing to wait for: replay the record now.
    if (self.relay_signin_pending == 0) self.replayRecordForSignIn();
    return started;
}

pub fn startSignInRebuilds(self: *App) usize {
    const alloc = self.core_app.alloc;
    if (self.relay_suspended.isEmpty()) return 0;

    const entries = self.relay_suspended.take(alloc) catch |err| {
        log.warn("relay sign-in: could not take the suspended set err={}", .{err});
        return 0;
    };
    defer relay_signout.Store.freeEntries(alloc, entries);

    var arena_state = std.heap.ArenaAllocator.init(alloc);
    defer arena_state.deinit();
    const token = IpcHandlers.resolveToken(arena_state.allocator()) orelse {
        log.warn("relay sign-in: no credential after sign-in; {d} machine(s) not restored", .{entries.len});
        return 0;
    };

    var started: usize = 0;
    for (entries) |e| {
        if (e.sessions.len == 0) continue;
        const sessions: []const []const u8 = @ptrCast(e.sessions);
        if (RestoreAllRelay.start(self, 0, .{
            .base = e.base,
            .device = e.device,
            .token = token,
            .only = sessions,
            .signin = true,
        })) {
            started += 1;
        } else {
            log.warn("relay sign-in: restore did not start device={s}", .{e.device});
        }
    }
    return started;
}

/// GUI thread (T3389): one sign-in layout rebuild has landed, whatever its
/// outcome. The last one starts the record replay.
pub fn signInRebuildLanded(self: *App) void {
    if (self.relay_signin_pending > 0) self.relay_signin_pending -= 1;
    if (self.relay_signin_pending == 0) self.replayRecordForSignIn();
}

pub fn replayRecordForSignIn(self: *App) void {
    if (self.quit_requested) return;
    if (RelayWindowRestore.start(self)) {
        log.info("relay sign-in: replaying the relay window record", .{});
    } else {
        log.info("relay sign-in: no recorded relay window to replay", .{});
    }
}

/// T3389: drop the record entries a sign-in rebuild of `win` has superseded -
/// every session one of its leaves names, on the machine it was rebuilt from.
pub fn supersedeRecordFor(
    self: *App,
    relay_base: []const u8,
    device: []const u8,
    win: session_layout.Window,
) void {
    const alloc = self.core_app.alloc;
    var ids: std.ArrayList([]const u8) = .empty;
    defer ids.deinit(alloc);
    for (win.tabs) |tab| {
        for (tab.nodes) |node| {
            const leaf = node.leaf orelse continue;
            const sid = leaf.session_id orelse continue;
            if (sid.len == 0) continue;
            ids.append(alloc, sid) catch return;
        }
    }
    const n = self.relay_manifest.supersedeSessions(relay_base, device, ids.items);
    if (n > 0) log.info("relay sign-in: {d} record entr(y/ies) superseded by a layout rebuild", .{n});
}

/// Whether any leaf of `win` names a session one of our panes already has open
/// ON THE SAME MACHINE. One leaf is enough: a window is restored as a unit, so a
/// partial rebuild would either steal that pane or come back missing it.
///
/// `scope` null means the LOCAL agent's sessions; a machine means panes dialed
/// to that machine. Without the scoping a remote id could collide with a local
/// one and silently drop a window from the rebuild.
pub fn windowIsOpenOn(
    self: *const App,
    win: session_layout.Window,
    scope: ?Window.RemoteMachine,
) bool {
    for (win.tabs) |tab| {
        for (tab.nodes) |node| {
            const leaf = node.leaf orelse continue;
            const sid = leaf.session_id orelse continue;
            if (sid.len == 0) continue;
            if (self.paneForSession(sid, scope) != null) return true;
        }
    }
    return false;
}

/// The open pane ATTACHed to `id` on the machine named by `scope`, or null.
/// Reads the LIVE id off the pane's remote backend — the same source
/// `captureLeaf` writes the manifest from — so a freshly OPENed persistent pane
/// counts, not just a re-attached one.
pub fn paneForSession(
    self: *const App,
    id: []const u8,
    scope: ?Window.RemoteMachine,
) ?*Surface {
    for (self.windows.items) |win| {
        if (!windowIsOn(win, scope)) continue;
        for (0..win.tab_count) |t| {
            var it = win.tab_trees[t].iterator();
            while (it.next()) |entry| {
                const surface = entry.view.surface() orelse continue;
                if (!surface.core_surface_ready) continue;
                const sid = surface.core_surface.remoteSessionId() orelse continue;
                if (std.mem.eql(u8, sid, id)) return surface;
            }
        }
    }
    return null;
}

/// Whether `win`'s panes live on the machine named by `scope` (null ⇒ this box).
/// A window with no dial is local; a dialed one is identified by the machine it
/// was opened against, which is exactly what T68 already records.
pub fn windowIsOn(win: *const Window, scope: ?Window.RemoteMachine) bool {
    const want = scope orelse return win.remote_dialed == null;
    const have = win.remote_machine orelse return false;
    return switch (want) {
        .relay => |w| switch (have) {
            .relay => |h| std.mem.eql(u8, w.base, h.base) and std.mem.eql(u8, w.device, h.device),
            .tcp => false,
        },
        .tcp => |w| switch (have) {
            .tcp => |h| w.port == h.port and std.mem.eql(u8, w.host, h.host),
            .relay => false,
        },
    };
}

/// Resume ONE browsed session of a RELAY machine (T320): dial that machine and
/// open a local window whose pane ATTACHes to `session_id` over the new
/// transport. The relay half of the same story — one dial, then the shared
/// open tail, so a resumed remote window owns its connection exactly like a
/// `+new-remote-window` one and re-dials the same machine for its own "New
/// Window" (T68).
pub fn resumeRelaySession(
    self: *App,
    relay_base: []const u8,
    device: []const u8,
    token: []const u8,
    session_id: []const u8,
    /// The pane id the FAR machine's layout record has for this session
    /// (T1317), or null: the resumed pane adopts it, exactly as
    /// `resumeLocalSession` does with this box's record (T113).
    pane_id: ?[]const u8,
    /// The name the FAR machine's layout record has for this session's window
    /// (T1296), or null when it has none.
    name: ?SessionRoster.WindowName,
) RemoteOpenError!*Window {
    const alloc = self.core_app.alloc;
    const dialed = try alloc.create(relay_dial.Dialed);
    dialed.* = relay_dial.dial(alloc, relay_base, device, token, .raw) catch |err| {
        log.warn(
            "resume session: relay dial failed relay={s} device={s} err={}",
            .{ relay_base, device, err },
        );
        alloc.destroy(dialed);
        return remoteOpenErrorFor(err);
    };
    log.info("resume session: attaching remote session id={s} device={s}", .{ session_id, device });
    // The PINNED half rides `openDialedWindow`'s own `title` option (it applies
    // it as an override, which is exactly what a pin is); the unpinned half is
    // applied here, after the window exists, so it lands on the pane's
    // terminal-reported title instead of freezing over it.
    const pinned: ?[]const u8 = if (name) |n| (if (n.pinned) n.text else null) else null;
    const window = try self.openDialedWindow(.{ .relay = dialed }, .{
        .session_id = session_id,
        .pane_id = pane_id,
        .machine = .{ .relay = .{ .base = relay_base, .device = device, .token = token } },
        .title = pinned,
    });
    if (pinned == null) applyResumeName(window, name);
    return window;
}

/// T68: the "New Window" action on a focused REMOTE window — dial the same
/// machine again (a fresh connection; win32 windows each own their
/// transport) and open the new window with the parent pane's command + cwd
/// inherited (Mac newWindowInheritingRemote semantics; the cwd is a bounded
/// GET_CWD RPC on the parent's still-live connection). Relay windows resolve
/// a fresh bearer token (account tier, then env), falling back to the bearer
/// the parent was dialed with (T1277) — no credential anywhere ⇒ error, like
/// the Mac's WP-B2 rule.
pub fn openRemoteWindowFrom(
    self: *App,
    parent: *Window,
    /// Explicit REMOTE-native values that beat inheritance (the IPC
    /// `+new-window --from-focused` flags); all-null for the keybind path.
    explicit: struct {
        working_directory: ?[]const u8 = null,
        shell: ?[]const u8 = null,
        command: ?[]const u8 = null,
        /// Raise and focus the new window (T1797). The keybind path is the
        /// user's own New Window and keeps the default; the IPC
        /// `--from-focused` path passes its `--focus`.
        activate: bool = true,
        /// The new window's own gradient (T1832).
        desk_variant: ?desk_palette.Variant = null,
    },
) RemoteOpenError!*Window {
    const machine = parent.remote_machine orelse return error.DialFailed;

    var arena_state = std.heap.ArenaAllocator.init(self.core_app.alloc);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    // Inheritance snapshot from the parent's active pane (cheap, lock-free),
    // then the bounded cwd RPC on the parent's existing connection. Explicit
    // values suppress the corresponding inheritance (Mac rule).
    var command: ?[]const u8 = explicit.command;
    var cwd: ?[]const u8 = explicit.working_directory;
    if (parent.tab_count > 0) {
        const pane = parent.tab_active_pane[parent.active_tab].surface() orelse
            return error.CreateFailed;
        if (command == null) command = pane.core_surface.remoteCommand();
        if (cwd == null) {
            if (parent.remote_dialed) |dialed| {
                if (pane.core_surface.remoteSessionId()) |sid| {
                    if (dialed.conn().queryCwdTimeout(
                        sid,
                        1500 * std.time.ns_per_ms,
                    )) |path| {
                        cwd = try arena.dupe(u8, path);
                        self.core_app.alloc.free(path);
                    } else |err| {
                        log.debug("new window remote inherit: cwd query failed err={}", .{err});
                    }
                }
            }
        }
    }

    const opts: RemoteOpenOptions = .{
        .working_directory = cwd,
        .shell = explicit.shell,
        .command = command,
        .machine = machine,
        .activate = explicit.activate,
        .desk_variant = explicit.desk_variant,
    };

    switch (machine) {
        .tcp => |t| {
            const alloc = self.core_app.alloc;
            const dialed = try alloc.create(tcp_dial.Dialed);
            dialed.* = tcp_dial.dial(alloc, t.host, t.port, .raw) catch |err| {
                log.warn(
                    "new window remote inherit: dial failed host={s} port={d} err={}",
                    .{ t.host, t.port, err },
                );
                alloc.destroy(dialed);
                return remoteOpenErrorFor(err);
            };
            return self.openDialedWindow(.{ .tcp = dialed }, opts);
        },
        .relay => |r| {
            // The store's renewable bearer first, then the one this window was
            // dialed with (T1277, the T1276 rule): a `--token` window leaves the
            // store empty, and that emptiness is not "signed out".
            const token = remote_reconnect.chooseRelayToken(
                IpcHandlers.resolveToken(arena),
                r.token,
            ) orelse {
                log.warn("new window remote inherit: no relay credential (signed out)", .{});
                return error.DialFailed;
            };
            return self.openRelayWindow(r.base, r.device, token, opts);
        },
    }
}

/// Which `RemoteOpenError` a dial error is. One classification for every remote
/// open path, so the chooser, the CLI and the inheriting re-dial cannot end up
/// telling the user three different things about one machine (T628).
pub fn remoteOpenErrorFor(err: anyerror) RemoteOpenError {
    return switch (dial_failure.classify(err)) {
        .incompatible => error.IncompatibleVersion,
        .unreachable_machine, .unauthorized => error.DialFailed,
    };
}

/// Show the T68 "couldn't reach the machine" dialog (T80 dark ConfirmDialog,
/// OK-only) over `owner` after a failed inheriting re-dial. `err` is what the
/// re-dial came back with: a version skew gets its own sentence, because every
/// word of the other one is wrong about a machine that answered (T628).
pub fn showRemoteOpenFailed(self: *App, owner: *Window, err: RemoteOpenError) void {
    const machine = owner.remote_machine orelse return;
    const label: [:0]const u16 = if (err == error.IncompatibleVersion)
        std.unicode.utf8ToUtf16LeStringLiteral(
            "That machine runs a different version of Ghoztty.\nUpdate one side, then try again.",
        )
    else switch (machine) {
        .tcp => std.unicode.utf8ToUtf16LeStringLiteral(
            "Couldn't open a new window on the remote machine.\nIs its agent still running?",
        ),
        .relay => std.unicode.utf8ToUtf16LeStringLiteral(
            "Couldn't open a new window on the remote machine.\nIs its agent still running (and are you signed in)?",
        ),
    };
    const refocus: ?w32.HWND = if (owner.getActiveSurface()) |s| s.hwnd else null;
    _ = ConfirmDialog.show(self, owner.hwnd, owner.scale, refocus, .{
        .title = std.unicode.utf8ToUtf16LeStringLiteral("Ghoztty"),
        .text = label,
        .style = .ok_only,
        .icon = .warning,
    });
}
