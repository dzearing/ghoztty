//! The app's restored-window builders (T3453, a T1776 child): how one
//! recorded window comes back - the per-leaf attach override, the open
//! directory and shell overrides, the leaf snapshot decode, the window /
//! tab / split-subtree builders, the pane stacks, and the leaf's restored
//! title, tint and banner. The pass that drives them is `app_restore.zig`;
//! the deferred half is `app_restore_deferred.zig`. Moved verbatim out of
//! `App.zig`; every function is aliased back under App.zig's "Split
//! modules" banner, so call sites read `self.f(x)` exactly as before.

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

const Allocator = App.Allocator;
const RestoreTransport = App.RestoreTransport;
const applyRestoreFrame = App.applyRestoreFrame;
const leafAttachSessionId = App.leafAttachSessionId;
const log = App.log;

test "T752 a restored leaf that OPENs a fresh shell opens where the pane was" {
    const leaf: session_layout.Leaf = .{
        .session_id = "gone-1",
        .working_directory = "D:\\git\\ghoztty",
    };

    // The reported defect: the recorded session is gone, so this leaf OPENs —
    // and before this it opened in the agent's default directory (the HKCU Run
    // entry's `C:\WINDOWS\system32`) while the rest of the pane came back.
    try std.testing.expectEqualStrings(
        "D:\\git\\ghoztty",
        restoreOpenWorkingDirectory(leaf, null).?,
    );

    // Re-ATTACHing to a LIVING session: the shell has been running without us
    // and knows where it is. Seeding it with a capture-time path would report a
    // directory it may have left hours ago.
    try std.testing.expect(restoreOpenWorkingDirectory(leaf, "alive-1") == null);

    // A manifest written before this field existed restores exactly as it did.
    try std.testing.expect(restoreOpenWorkingDirectory(.{ .session_id = null }, null) == null);
    // And an empty recorded value is not a directory.
    try std.testing.expect(
        restoreOpenWorkingDirectory(.{ .working_directory = "" }, null) == null,
    );
}

test "T4667 nested recovery leaves the pending window's screen alive until Surface.init" {
    var tracked = std.testing.FailingAllocator.init(std.testing.allocator, .{});
    const core = try std.testing.allocator.create(CoreApp);
    defer std.testing.allocator.destroy(core);
    core.alloc = tracked.allocator();
    const app = try std.testing.allocator.create(App);
    defer std.testing.allocator.destroy(app);
    app.core_app = core;
    app.restore_claims = .{};
    // Overrides only forward the connection; nothing dials or attaches here.
    const conn = try std.testing.allocator.create(remote_connection.Connection);
    defer std.testing.allocator.destroy(conn);
    const tr = RestoreTransport.local(conn);

    var outer = app.restoreAttachOverride(.{
        .session_id = "a",
        .screen_snapshot = "b3V0ZXI=",
        .screen_snapshot_offset = 42,
    }, tr, null);
    defer outer.deinit();
    {
        var inner = app.restoreAttachOverride(.{
            .session_id = "b",
            .screen_snapshot = "aW5uZXI=",
            .screen_snapshot_offset = 17,
        }, tr, null);
        defer inner.deinit();
        try std.testing.expectEqualStrings("inner", inner.value.remote.?.restore_snapshot.?);
        // Catch the premature free before reading from a potentially dead slice.
        try std.testing.expectEqual(@as(usize, 0), tracked.deallocations);
    }
    try std.testing.expectEqualStrings("outer", outer.value.remote.?.restore_snapshot.?);
    try std.testing.expectEqual(@as(u64, 42), outer.value.remote.?.restore_offset);
}

test "restoreViewerOpen carries the recorded pane id across the restore (T591)" {
    // The defect this fixes: the open carried location/home/origin but not the
    // identity, so `Window.createViewerPane` kept the id it had just generated
    // and the pane came back under a new one on every relaunch.
    const open = restoreViewerOpen(.{
        .kind = "viewer",
        .pane_id = "1E5F0A2C-3D4B-4A6E-8F90-ABCDEF012345",
        .viewer_location = "https://example.com/two",
        .viewer_home_location = "https://example.com/one",
        .viewer_origin_directory = "D:\\work",
    });
    try std.testing.expectEqualStrings("1E5F0A2C-3D4B-4A6E-8F90-ABCDEF012345", open.pane_id.?);
    // The rest of the open is unchanged by this — a restored pane still comes
    // back where it had navigated to, homed where it started.
    try std.testing.expectEqualStrings("https://example.com/two", open.location);
    try std.testing.expectEqualStrings("https://example.com/one", open.home_location.?);
    try std.testing.expectEqualStrings("D:\\work", open.origin_directory.?);

    // A leaf that recorded no id (a manifest written by an older build) simply
    // keeps the generated one rather than failing the restore.
    const idless = restoreViewerOpen(.{ .kind = "viewer" });
    try std.testing.expect(idless.pane_id == null);
    try std.testing.expectEqualStrings("about:blank", idless.location);
}

/// `createWindow` can synchronously recover an agent and build other leaves
/// before the first `Surface.init` copies its inputs (T4667). Keep the decoded
/// screen and shell argv with each pending override, not in a shared App slot.
const RestoreOverride = struct {
    scratch: std.heap.ArenaAllocator,
    value: Surface.Overrides,

    pub fn deinit(self: *RestoreOverride) void {
        self.scratch.deinit();
    }
};

/// The ATTACH override for one restored leaf: ride the local agent, and set
/// `session_id` iff the session is attachable — alive (same-PID re-attach) or a
/// relaunchable tombstone (RELAUNCH per policy), or the roster is unknown. A
/// genuinely-gone / id-less leaf gets a null session_id — the surface OPENs a
/// fresh agent-backed pane.
pub fn restoreAttachOverride(
    self: *App,
    leaf: session_layout.Leaf,
    tr: RestoreTransport,
    attach: ?*const std.StringHashMap(void),
) RestoreOverride {
    var scratch = std.heap.ArenaAllocator.init(self.core_app.alloc);
    const value = buildOverride(self, scratch.allocator(), leaf, tr, attach);
    return .{ .scratch = scratch, .value = value };
}

fn buildOverride(
    self: *App,
    arena: Allocator,
    leaf: session_layout.Leaf,
    tr: RestoreTransport,
    attach: ?*const std.StringHashMap(void),
) Surface.Overrides {
    // No connection (T398): there is nothing to ATTACH over, so this leaf opens
    // as a plain local ConPTY pane. It still ADOPTs its recorded pane id — the
    // id is ghoztty's own, not the agent's, and dropping it would break every
    // `--target=$GHOZTTY_PANE_ID` the pane's own processes were baked with —
    // and it still opens where the pane was (T752). A recorded directory that
    // has since been deleted costs nothing here: the exec spawn already logs it
    // and inherits instead of failing the pane.
    //
    // T3755: and on the shell it was opened on, when it recorded one.
    const conn = tr.conn orelse {
        if (restoreShellOverrides(arena, leaf, null, leaf.pane_id)) |ov| return ov;
        return .{
            .pane_id = leaf.pane_id,
            .working_directory = leaf.working_directory,
        };
    };

    // T1684: the attach rule, then the one-pane-per-session rule. A session the
    // pass has already handed to another leaf is treated exactly like a
    // positively-gone one — this pane OPENs a fresh shell — because attaching
    // it twice would not show the shell in two places, it would move it, and
    // leave the first pane a frozen picture the user can still type into.
    //
    // T1687: and the pane SAYS so. `taken` tells the backend this OPEN is not
    // an ordinary fresh pane, so it paints the restored-elsewhere notice the
    // way a gone session paints the session-interrupted one.
    var taken = false;
    const sid: ?[]const u8 = blk: {
        const candidate = leafAttachSessionId(leaf, attach) orelse break :blk null;
        if (self.claimRestoreSession(candidate)) break :blk candidate;
        log.warn(
            "session-restore: session {s} is already being restored into another pane; " ++
                "opening a fresh shell here instead of taking it",
            .{candidate},
        );
        taken = true;
        break :blk null;
    };
    // T109: the recorded screen goes with the SESSION we are re-attaching to.
    // A leaf whose session is gone OPENs a fresh shell, and painting the dead
    // session's last screen over it would be a lie about what the pane is —
    // exactly the case `termio.Remote` refuses on the relaunch path.
    const snap: ?Snapshot = if (sid != null) decodeLeafSnapshot(arena, leaf) else null;
    // T3755: a pane that has to OPEN a fresh shell opens the one it was on - a
    // WSL distro at its own Linux folder - not the default. One that re-attaches
    // keeps the shell it already has and only goes on remembering its name.
    const fresh_shell: ?Surface.Overrides = if (sid == null)
        restoreShellOverrides(arena, leaf, conn, null)
    else
        null;
    const fresh_remote: ?Surface.Overrides.Remote = if (fresh_shell) |f| f.remote else null;
    return .{
        .shell_spec = if (fresh_shell) |f| f.shell_spec else leaf.shell,
        // T113: hand back the RECORDED pane id. The process we are re-attaching
        // to still holds it in `$GHOZTTY_PANE_ID`; generating a fresh one here
        // would silently break every pane's ability to name itself across an
        // app restart — the exact class of breakage T112 hit with pids.
        //
        // T1687: except when the session went to ANOTHER pane. The process
        // holding this id is over there, and so is the pane that adopts it, so
        // adopting it here too would give two panes one id - every
        // `--target=<id>` and `+read --name=<id>` would reach whichever the
        // registry found first. This pane's fresh shell gets a fresh id.
        .pane_id = if (taken) null else leaf.pane_id,
        .remote = .{
            .connection = conn,
            .local_agent = tr.local_agent,
            .session_id = sid,
            .working_directory = if (fresh_remote) |f| f.working_directory else restoreOpenWorkingDirectory(leaf, sid),
            .shell = if (fresh_remote) |f| f.shell else null,
            .command_argv = if (fresh_remote) |f| f.command_argv else null,
            .restore_snapshot = if (snap) |s| s.data else null,
            .restore_offset = if (snap) |s| s.offset else 0,
            // T422: `restoreLeafPresentation` puts this banner back on the GUI
            // thread; telling the backend keeps the session-interrupted notice
            // from claiming the same slot from the IO thread moments later.
            // Independent of `sid` — the notice only ever fires on the paths
            // where the pane is NOT on its recorded session: gone (T230), or
            // taken by another pane (T1687).
            .pane_banner_restored = if (leaf.banner) |b| b.len > 0 else false,
            .session_restored_elsewhere = taken,
        },
    };
}

/// The cwd a restored leaf's remote OPEN should carry (T752): the directory the
/// pane was recorded in, and only on the path that actually OPENs a shell.
///
/// The same rule `decodeLeafSnapshot` is applied under, for a related reason.
/// This value is the OPEN's cwd; on an ATTACH it would instead seed the pane's
/// reported pwd (`termio.Remote.threadEnter`) with a capture-time path the
/// still-living shell may have `cd`'d away from hours ago — a restore has no
/// business telling a session that outlived it where it is. A
/// dead-but-relaunchable tombstone (`sid` set, the agent respawns) needs nothing
/// from us either: the agent reports that session's OWN last cwd and the
/// relaunch opens there, which is a fresher answer than the manifest's.
///
/// A leaf from a pre-T752 manifest records none and this is null — the agent's
/// default, i.e. exactly today's behavior.
pub fn restoreOpenWorkingDirectory(
    leaf: session_layout.Leaf,
    sid: ?[]const u8,
) ?[]const u8 {
    if (sid != null) return null;
    const wd = leaf.working_directory orelse return null;
    return if (wd.len > 0) wd else null;
}

/// The overrides that open a restored terminal leaf on the shell it RECORDED
/// (T3755), or null when it recorded none (the default shell, as before) or
/// the scratch could not be had. Built by `pane_restart.shellOverrides`, the
/// builder a "… with Shell" pick and Restart Pane with Shell use, so a restore
/// cannot open one choice a third way: a WSL spec opens `wsl.exe -d <distro>
/// --cd <the pane's recorded Linux folder, else ~>`, a Windows shell opens in
/// its recorded Windows folder. `conn` is the restore's local agent, or null
/// for a plain ConPTY pane.
fn restoreShellOverrides(
    arena: Allocator,
    leaf: session_layout.Leaf,
    conn: ?*remote_connection.Connection,
    pane_id: ?[]const u8,
) ?Surface.Overrides {
    const spec = leaf.shell orelse return null;
    if (spec.len == 0 or leaf.isViewer()) return null;
    const cwd = restart_shell.restoredCwd(spec, leaf.working_directory);
    // A WSL pane's folder is a Linux one, for `wsl --cd`; a Windows shell's is
    // the process cwd (T3754 split the two).
    const wsl = restart_shell.isWslSpec(spec);
    const ov = pane_restart.shellOverrides(
        arena,
        conn,
        spec,
        if (wsl) null else cwd,
        if (wsl) cwd else null,
        pane_id,
        &.{},
    ) catch |err| {
        log.warn("session-restore: shell {s} overrides failed err={}; default shell", .{ spec, err });
        return null;
    };
    log.info("session-restore: leaf reopens on its own shell {s} (cwd={s})", .{ spec, cwd orelse "<shell default>" });
    return ov;
}

const Snapshot = struct { data: []const u8, offset: u64 };

/// Decode one leaf's recorded screen into its override arena (T109).
/// Null for a leaf that recorded none, recorded only half the pair, or whose base64 does
/// not decode — every one of which just means "restore this pane the pre-T109
/// way", never an error: the snapshot is a speed/fidelity win layered on a
/// restore that already works without it.
///
/// The two fields travel together on purpose. An offset with no screen would
/// have the agent skip everything at or below it with nothing painted in its
/// place — a pane blank above the gap — so a missing half voids the pair.
fn decodeLeafSnapshot(arena: Allocator, leaf: session_layout.Leaf) ?Snapshot {
    const encoded = leaf.screen_snapshot orelse return null;
    const offset = leaf.screen_snapshot_offset orelse return null;
    if (encoded.len == 0 or offset == 0) return null;

    const decoder = std.base64.standard.Decoder;
    const len = decoder.calcSizeForSlice(encoded) catch |err| {
        log.warn("session-restore: snapshot length invalid err={}", .{err});
        return null;
    };
    if (len == 0) return null;
    const buf = arena.alloc(u8, len) catch return null;
    decoder.decode(buf, encoded) catch |err| {
        log.warn("session-restore: snapshot decode failed err={}", .{err});
        return null;
    };
    return .{ .data = buf, .offset = offset };
}

/// How to re-open one recorded VIEWER leaf (T90h). A viewer has no session to
/// ATTACH to — re-opening its location IS its restore — so this is the viewer
/// twin of `restoreAttachOverride`.
///
/// A leaf that says `kind: viewer` but records no location still opens, as a
/// blank browser pane: the tree shape and the pane's identity are the parts a
/// restore must not silently drop, and `about:blank` is a real product state
/// (design P11) rather than an error placeholder. A location whose FILE has
/// since been deleted needs nothing special here — the file viewer renders its
/// in-page error card, exactly as it does when `--view` first names a missing
/// path.
pub fn restoreViewerOpen(leaf: session_layout.Leaf) ViewerPane.Open {
    return .{
        .location = leaf.viewer_location orelse "about:blank",
        // T591: hand back the RECORDED id, the same rule `restoreAttachOverride`
        // applies to a terminal leaf (T113). A viewer has no shell holding
        // `$GHOZTTY_PANE_ID`, but everything OUTSIDE the pane does — a script's
        // `--target=<id>`, a `+reload`, the `+list --json` join key — and a
        // freshly generated id breaks all of them once per app restart.
        .pane_id = leaf.pane_id,
        // Restore-only: without this the pane would re-home to wherever it had
        // navigated by capture time, quietly moving what Home means.
        .home_location = leaf.viewer_home_location,
        .origin_directory = leaf.viewer_origin_directory,
    };
}

/// The first (leftmost-deepest) leaf reachable from `idx` in a flat manifest
/// node array — the leaf whose session the surface occupying that subtree's
/// position ATTACHes to. Null on a corrupt array (out-of-range index or a cycle).
pub fn restoreFirstLeaf(nodes: []const session_layout.Node, idx: usize) ?session_layout.Leaf {
    var i = idx;
    var guard: usize = 0;
    while (guard <= nodes.len) : (guard += 1) {
        if (i >= nodes.len) return null;
        if (nodes[i].leaf) |lf| return lf;
        const sp = nodes[i].split orelse return null;
        i = sp.left;
    }
    return null; // cycle guard tripped
}

/// Whether the launch restore's next window is built PARKED behind the one on
/// show (T3187): single-window mode, once a workspace has the window. Separate
/// mode keeps building each window activated, as it always has.
pub fn restoreParksBehindShown(self: *const App) bool {
    return window_mode.isSingle() and self.workspaces.active != null;
}

/// The end of a Restore All rebuild (T3206): the window that was in front,
/// built last and parked like the rest, goes on show in ONE switch. Building
/// each workspace on show in turn ended in the same place, through a hand-off
/// and a shade fade per rebuilt window. Nothing in `separate` mode, where every
/// window was built activated and the last one is already in front.
pub fn showRestoredFront(self: *App, front: ?*Window) void {
    const w = front orelse return;
    if (!window_mode.isSingle() or !self.hasWindow(w) or !w.isParked()) return;
    // Its first commit waits for its terminals' pictures (T4664).
    w.restore_handoff.cold = true;
    defer w.restore_handoff.cold = false;
    const shown = self.showWorkspace(w);
    log.info("restore all: the frontmost workspace is on show name={s} shown={}", .{ w.ipc_name orelse "?", shown });
}

/// Rebuild ONE manifest window (its tabs, split trees, per-leaf ATTACH, and
/// presentation state) as a live `Window`. Errors propagate so the caller skips
/// just this window.
pub fn restoreWindow(
    self: *App,
    win: session_layout.Window,
    tr: RestoreTransport,
    attach: ?*const std.StringHashMap(void),
) !void {
    _ = try self.restoreWindowShown(win, tr, attach, false);
}

/// `restoreWindow`, plus HOW it is shown and the window it built. A
/// `background` window (T1163: every window after the first in a paced launch
/// restore) is shown behind Ghoztty's frontmost window without activating, the
/// way `+new-window` without `--focus` opens one (T1797).
///
/// Single-window mode has no tabs (T3182), so a saved window with several
/// comes back as a workspace per tab (T3187, Mac: tab-group siblings become
/// workspaces of their own): its active tab first, as `background` says and
/// keeping the window's identity, then each other tab parked behind it. The
/// workspace returned is the active tab's. A cross-machine window (`tr.dialed`,
/// one connection owned by one window) is built whole.
pub fn restoreWindowShown(
    self: *App,
    win: session_layout.Window,
    tr: RestoreTransport,
    attach: ?*const std.StringHashMap(void),
    background: bool,
) !*Window {
    if (!window_mode.isSingle() or win.tabs.len < 2 or tr.dialed != null)
        return self.restoreWindowWhole(win, tr, attach, background);
    const active = session_layout.activeTabIndex(win);
    const first = try self.restoreWindowWhole(session_layout.tabAsWindow(win, active), tr, attach, background);
    var built: usize = 1;
    for (0..win.tabs.len) |ti| {
        if (ti == active) continue;
        _ = self.restoreWindowWhole(session_layout.tabAsWindow(win, ti), tr, attach, true) catch |err| {
            log.warn("session-restore: tab {d} of '{s}' failed as a workspace err={}", .{ ti, win.id, err });
            continue;
        };
        built += 1;
    }
    log.info(
        "session-restore: '{s}' had {d} tabs; single-window mode brought back {d} workspace(s), tab {d} on show",
        .{ win.id, win.tabs.len, built, active },
    );
    return first;
}

/// One manifest window built as ONE window, tabs and all: the body of
/// `restoreWindowShown`.
pub fn restoreWindowWhole(
    self: *App,
    win: session_layout.Window,
    tr: RestoreTransport,
    attach: ?*const std.StringHashMap(void),
    background: bool,
) !*Window {
    if (win.tabs.len == 0) {
        if (tr.dialed) |d| d.deinitDestroy(self.core_app.alloc);
        return error.CorruptLayout;
    }

    // Tab 0's first surface is created by createWindow's initial addTab; hand it
    // that leaf's ATTACH override up front. `ov0` must outlive createWindow.
    const first_leaf = restoreFirstLeaf(win.tabs[0].nodes, 0) orelse {
        if (tr.dialed) |d| d.deinitDestroy(self.core_app.alloc);
        return error.CorruptLayout;
    };
    // A viewer first pane takes the viewer arm of createWindow and NO surface
    // overrides — they describe a shell it does not have, the same split the
    // `+new-window --view` path makes.
    const first_viewer = first_leaf.isViewer();
    var ov0 = self.restoreAttachOverride(first_leaf, tr, attach);
    const creation = self.createWindow(.{
        .surface_overrides = if (first_viewer) null else &ov0.value,
        .viewer_open = if (first_viewer) restoreViewerOpen(first_leaf) else null,
        .session_link = tr.sessionLink(),
        // A local restore re-adopts its persisted target (a held one falls back
        // to a fresh name in `Window.init`); a cross-machine one mints fresh,
        // since that name is the far machine's (T1883). Either way every pane
        // bakes the name the window ends up HOLDING as `GHOZTTY_WINDOW_NAME`
        // (T492), which is what an agent RELAUNCH of a tombstone forwards.
        .ipc_name = session_layout.adoptableName(win.ipc_name, tr.local_agent),
        // Re-adopt the layout identity (T338) so the rebuilt window keeps
        // pushing to the key its predecessor used, instead of orphaning that
        // blob and adding a duplicate under a fresh one. Applies to both
        // rebuild sources — the local manifest and an agent-held blob — since
        // both arrive here as a `session_layout.Window`.
        .layout_uuid = win.uuid,
        // The window's own gradient comes back with it (T1832). A zero seed
        // is not one any build writes; treat it as absent.
        .desk_variant = if (win.desk_variant) |seed|
            (if (seed != 0) desk_palette.Variant{ .seed = seed } else null)
        else
            null,
        .background = background,
    });
    ov0.deinit();
    const window = creation catch |err| {
        // Ownership transfers to the window, so a window that was never created
        // leaves the dial to us — the same contract `openDialedWindow` keeps,
        // for the same reason: the caller must never have to guess.
        if (tr.dialed) |d| d.deinitDestroy(self.core_app.alloc);
        return err;
    };
    // From here the WINDOW owns the transport: every later failure leaves a
    // partially built window alive, and `Window.deinit` is what frees it.
    if (tr.dialed) |d| window.setRemoteDialed(d);
    if (tr.machine) |m| window.setRemoteMachine(m) catch |err| {
        // Non-fatal: only T68's "New Window inherits the remote host" degrades.
        log.warn("session-restore: recording machine identity failed err={}", .{err});
    };
    // T3352: a relay window the chooser rebuilt is recorded like a dialed one
    // (Mac registers on its restore path too), so it also survives a relaunch.
    // Its first pane's session id is captured once the pane has attached.
    if (tr.dialed != null) self.recordRelayWindow(window, .{});
    try self.restoreTab(window, 0, win.tabs[0], tr, attach);

    // Remaining tabs, appended in manifest order (addTab activates each new tab,
    // so consecutive inserts keep the recorded order regardless of
    // window-new-tab-position).
    for (win.tabs[1..], 1..) |tab, ti| {
        const lf = restoreFirstLeaf(tab.nodes, 0) orelse return error.CorruptLayout;
        if (lf.isViewer()) {
            _ = try window.addViewerTab(restoreViewerOpen(lf));
        } else {
            var ov = self.restoreAttachOverride(lf, tr, attach);
            defer ov.deinit();
            window.pending_surface_overrides = &ov.value;
            _ = window.addTab() catch |err| {
                window.pending_surface_overrides = null;
                return err;
            };
        }
        try self.restoreTab(window, ti, tab, tr, attach);
    }

    // Window-level presentation: title pin, active tab, outer placement.
    // T2404: a user's pin comes back as the user's; absent is a script's.
    if (win.title_override) |t| window.setTitleOverrideBy(t, window_title_owner.restoredSetter(win.title_set_by_user));
    // Only the sidebar's per-window part is restored (T2336, Mac
    // b07b7fa0b): its expanded and hidden flags are every window's, from
    // the defaults - the copy each window records is for an older build, or
    // windows restored one after another would fight over the shared flags.
    if (win.pane_sidebar_order) |order| window.setPaneSidebarOrder(order);
    if (window.tab_count > 0) {
        const active: usize = @min(@as(usize, win.active_tab), window.tab_count - 1);
        restoreStacks(window, win.tabs, active);
        window.selectTabIndex(active);
    }
    applyRestoreFrame(window, win.frame, win.frame_dpi, win.maximized, tr.reanchor);
    // A parked workspace has no visible pane to pay the deferred start.
    // Prepare only the tab the first switch will reveal (T4633); background
    // tabs still wait for selection, and no pane needs to be shown here.
    if (window.isParked() and window.tab_count != 0) {
        var it = window.tab_trees[window.active_tab].iterator();
        while (it.next()) |entry| {
            if (entry.view.viewer()) |viewer| _ = viewer.payDeferredStart();
        }
    }
    // T1163: keep the saved focus stamp, so a launch nobody touches restores
    // in the same order next time; a window activated while being rebuilt
    // keeps that newer moment.
    window.last_activated_ms = restore_pacing.carriedStamp(window.last_activated_ms, win.last_focused_ms);
    return window;
}

/// Every blade stays a blade (T3126, Mac a7fe3e9f8): each tab takes back the
/// rows the user collapsed and its focus history, once every tree is whole,
/// and the caret goes to the pane focused last there - never a blade, which
/// focusing would bring back out. The active tab goes last, so its focus is
/// the window's. A tab saved without any (an older manifest) is left as it
/// was built.
pub fn restoreStacks(window: *Window, tabs: []const session_layout.Tab, active: usize) void {
    const n = @min(tabs.len, window.tab_count);
    for (0..n) |ti| {
        if (ti == active) continue;
        const saved = tabs[ti].pane_stack orelse continue;
        window.adoptStackPersisted(ti, saved);
        window.focusRestoredPane(ti);
    }
    if (active < n) if (tabs[active].pane_stack) |saved| {
        window.adoptStackPersisted(active, saved);
        window.focusRestoredPane(active);
    };
}

/// `restoreStacks` for in-place recovery (T3177, Mac dd77885aa: "in-place
/// recovery keeps the window's collapses and focuses a pane on show"): each
/// tab takes back the collapses and focus history carried across its rebuild
/// (`saved[ti]`, panes by leaf position), and the caret goes to the pane
/// focused last there - never a blade. The active tab goes last.
pub fn adoptStacks(window: *Window, saved: []const ?session_layout.PaneStack, active: usize) void {
    const n = @min(saved.len, window.tab_count);
    for (0..n) |ti| {
        if (ti == active) continue;
        const s = saved[ti] orelse continue;
        window.adoptStackPersisted(ti, s);
        window.focusRestoredPane(ti);
    }
    if (active < n) if (saved[active]) |s| {
        window.adoptStackPersisted(active, s);
        window.focusRestoredPane(active);
    };
}

/// Rebuild one tab: replay the split tree onto its (already-created) first
/// surface, then reapply the tab's color / hero ratio / pinned title.
pub fn restoreTab(
    self: *App,
    window: *Window,
    tab_index: usize,
    tab: session_layout.Tab,
    tr: RestoreTransport,
    attach: ?*const std.StringHashMap(void),
) !void {
    if (tab.nodes.len == 0) return error.CorruptLayout;
    // The anchor is the LEAF, not a surface: a tab's first pane is a viewer
    // whenever its first recorded leaf was one, and narrowing to `*Surface`
    // here would fail the whole tab on a null (T90h).
    const first_pane = window.tab_active_pane[tab_index];
    // Re-adopt the tab's layout identity (T1048) before anything else can
    // capture this window again, so the rebuilt tab keeps the key its
    // predecessor used rather than the fresh one `insertPaneAsTab` just made.
    // Absent in a pre-T1048 manifest, and then the fresh id stands.
    if (tab.uuid) |u| window.adoptTabUuid(tab_index, u);
    var stash: RestoredStash = .{};
    defer stash.deinit(self.core_app.alloc);
    window.holdStackRows();
    defer window.releaseStackRows();
    try self.restoreBuildSubtree(window, tab.nodes, 0, first_pane, tr, attach, &stash, 0);
    window.applyRecordedStash(tab_index, stash.entries.items);
    window.applyRecordedTabs(tab_index, stash.tabs.items);

    if (tab.color) |c| {
        if (std.meta.stringToEnum(tab_color.TabColor, c)) |tc| window.tab_colors[tab_index] = tc;
    }
    if (tab.hero_ratio) |r| {
        // A recorded ratio is a dragged one: the drag floor, and no fixed
        // width (T3131).
        window.tab_hero_ratio[tab_index] = hero_math.clampDraggedRatio(r);
        window.tab_hero_resized[tab_index] = hero_math.restoredRatioIsResized(r);
        if (window.tab_hero_resized[tab_index]) window.tab_hero_width[tab_index] = null;
    }
    if (tab.title) |t| window.setTabTitlePin(tab_index, t);
}

/// Recursively reproduce a manifest subtree by splitting. `anchor` is the live
/// pane currently occupying this subtree's whole region (the first leaf of the
/// subtree). A leaf node registers its IPC pane name on `anchor`; a split node
/// creates the right subtree's first pane — `newSplitAt` for a terminal
/// (ATTACHing it to that subtree's first leaf), `newViewerSplitAt` for a viewer
/// (re-opening its recorded location) — then recurses into both children.
/// Bounded by `nodes.len` against a corrupt (cyclic / out-of-range) manifest.
pub fn restoreBuildSubtree(
    self: *App,
    window: *Window,
    nodes: []const session_layout.Node,
    idx: usize,
    anchor: *PaneView,
    tr: RestoreTransport,
    attach: ?*const std.StringHashMap(void),
    stash: *RestoredStash,
    depth: usize,
) !void {
    if (depth > nodes.len or idx >= nodes.len) return error.CorruptLayout;
    const node = nodes[idx];
    if (node.leaf) |lf| {
        if (session_layout.leafAdoptableName(lf, tr.local_agent)) |n|
            self.ipcRegister(n, .{ .pane = anchor }) catch |err|
                log.warn("session-restore: pane IPC register '{s}' failed err={}", .{ n, err });
        restoreLeafPresentation(anchor, lf);
        stash.note(self.core_app.alloc, anchor, lf);
        return;
    }
    const sp = node.split orelse return error.CorruptLayout;
    if (sp.left >= nodes.len or sp.right >= nodes.len) return error.CorruptLayout;

    // `.right`/`.down` put the OLD (anchor) pane on the left/top with `ratio`
    // as its share — the exact inverse of the capture (which stored the left
    // child's ratio). horizontal → right, vertical → down.
    const dir: SplitTree(PaneView).Split.Direction =
        if (std.mem.eql(u8, sp.layout, "vertical")) .down else .right;

    // The NEW pane takes the right/bottom position — restore it from the first
    // leaf of the right subtree.
    const right_leaf = restoreFirstLeaf(nodes, sp.right) orelse return error.CorruptLayout;
    const new_pane: *PaneView = if (right_leaf.isViewer())
        try window.newViewerSplitAt(
            anchor,
            dir,
            @floatCast(sp.ratio),
            restoreViewerOpen(right_leaf),
        ) orelse return error.CorruptLayout
    else pane: {
        var ov = self.restoreAttachOverride(right_leaf, tr, attach);
        defer ov.deinit();
        window.pending_surface_overrides = &ov.value;
        const new_surface = window.newSplitAt(anchor, dir, @floatCast(sp.ratio)) catch |err| {
            window.pending_surface_overrides = null;
            return err;
        } orelse {
            window.pending_surface_overrides = null;
            return error.CorruptLayout;
        };
        break :pane new_surface.pane_view orelse return error.CorruptLayout;
    };

    try self.restoreBuildSubtree(window, nodes, sp.left, anchor, tr, attach, stash, depth + 1);
    try self.restoreBuildSubtree(window, nodes, sp.right, new_pane, tr, attach, stash, depth + 1);
}

/// The stash a restore walk found in the manifest (T1838): each restored pane
/// whose leaf carried a `stash_index`, collected as the walk meets them and
/// applied once the tab's tree is whole (`Window.applyRecordedStash`), because
/// stash order is not tree order and a half-built tree cannot be normalized.
/// A failed append drops that one pane's stash and nothing else: it comes back
/// on screen, which is what every pane did before the field existed.
///
/// The same walk collects the pane-tab groups (T4306, Mac `withTabs`), applied
/// right after the stash for the same reason; a failed append drops that pane
/// from its group, and the group's other members still regroup or dissolve.
pub const RestoredStash = struct {
    entries: std.ArrayList(pane_stash.Recorded(PaneView)) = .empty,
    tabs: std.ArrayList(pane_tabs.Recorded(PaneView)) = .empty,

    fn note(self: *RestoredStash, gpa: Allocator, pane: *PaneView, lf: session_layout.Leaf) void {
        if (lf.pane_tab) |pt| self.tabs.append(gpa, .{ .view = pane, .mark = .{
            .group = pt.group,
            .index = pt.index,
            .active = pt.active,
        } }) catch |err| log.warn("session-restore: pane tab entry dropped err={}", .{err});
        const index = lf.stash_index orelse return;
        self.entries.append(gpa, .{ .view = pane, .index = index }) catch |err|
            log.warn("session-restore: stash entry dropped err={}", .{err});
    }

    pub fn deinit(self: *RestoredStash, gpa: Allocator) void {
        self.entries.deinit(gpa);
        self.tabs.deinit(gpa);
    }
};

/// Put back the app-side presentation a restored terminal pane carries in the
/// manifest and NOWHERE else (T422): its last title and its sticky banner.
///
/// Neither rides the agent's PTY replay — the banner is a native overlay the
/// viewer owns, and the title is the app's cached copy of the last OSC 0/2 — so
/// a restore that skipped this left every pane blank-titled and bannerless.
/// That is the reported loss: the user's banners carry live task state (goal,
/// status, PR links) and came back replaced by the session-interrupted notice,
/// which had simply found the slot empty.
///
/// Terminal leaves only: `+set-banner` rejects viewers, and a viewer's title
/// comes from the content it re-opens. The title goes in on the
/// terminal-reported path, so the first OSC title the restored shell emits
/// takes over normally (Mac `SessionLayoutRestore` does the same) - unless the
/// user typed it, which pins it again; and the pane's tint comes back (T3176).
pub fn restoreLeafPresentation(pane: *PaneView, lf: session_layout.Leaf) void {
    const surface = switch (pane.kind) {
        .terminal => |s| s,
        .viewer => return,
    };
    const alloc = surface.app.core_app.alloc;

    if (lf.title) |t| {
        if (t.len > 0) {
            if (lf.title_set_by_user orelse false) {
                // T3176: the user typed it, so it is pinned again - the
                // shell's OSC titles are remembered behind it, as before the
                // relaunch (Mac `setUserTitle`).
                surface.setUserTitle(t);
            } else if (alloc.dupeZ(u8, t)) |z| {
                // `setTitle` wants a sentinel-terminated slice and dupes it
                // itself, so this copy is scratch: freed when the call returns.
                defer alloc.free(z);
                surface.setTitle(z);
            } else |err| {
                log.warn("session-restore: pane title restore failed err={}", .{err});
            }
        }
    }

    // T3176: the pane's own tint, applied the way `--color` applies one
    // (background, contrast foreground, adjusted palette). An unreadable value
    // leaves the pane on the theme background, as an older manifest does.
    if (lf.tint) |hex| {
        if (color_math.parseHex(hex)) |rgb| surface.applyBackgroundTint(rgb, true);
    }

    // T4274: shown under the pane header, set BEFORE the banner so it comes
    // up the way it went down - and a restored banner is no news, so no dot.
    surface.banner_shown = lf.banner_shown orelse false;
    if (lf.banner) |b| {
        if (b.len > 0) {
            surface.setPaneBanner(b);
            surface.banner_unseen = false;
        }
    }
}
