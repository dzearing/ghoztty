//! The app's launch plane (T3449, a T1776 child): launch identity and the
//! endpoint hand-off / take-over at startup (including the hung-owner prompt
//! and the orphaned-endpoint take-over), the forwarded new-window args, IPC
//! dispatch (`performIpc`), instance auto-launch, the `.com` shim's GUI
//! respawn, and `openUrl`. Moved verbatim out of `App.zig`; every function is
//! aliased back under App.zig's "Split modules" banner, so call sites read
//! `self.f(x)` exactly as before.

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

const Allocator = App.Allocator;
const L = App.L;
const log = App.log;

/// Test hook (DEBUG BUILDS ONLY): `GHOZTTY_IPC_NO_RESOLVE_DEFER=1` turns the
/// T1688 hold off, so `test\win32\resolve-window-persist.ps1 -NegativeControl`
/// can show the pre-fix race scoring red. Read once per process; never honored
/// in a release build.
pub fn resolveDeferDisabled() bool {
    if (!build_config.is_debug) return false;
    const S = struct {
        var cached: ?bool = null;
    };
    if (S.cached) |c| return c;
    var buf: [16]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const on = if (std.process.getEnvVarOwned(fba.allocator(), "GHOZTTY_IPC_NO_RESOLVE_DEFER")) |v|
        std.mem.eql(u8, v, "1")
    else |_|
        false;
    if (on) log.warn("T1688 resolve hold DISABLED (debug test hook)", .{});
    S.cached = on;
    return on;
}

/// T487: the `+new-window` argv a second launch forwards to the running
/// instance, rebuilt from this launch's parsed config so `ghoztty -e cmd…`
/// and `--working-directory` survive the handoff. The cwd is forwarded
/// whenever it resolved to a path: config finalize resolves the Windows CLI
/// default to the launching directory (T506), so this matches both a first
/// launch and `+new-window`'s auto-inserted `--working-directory`.
///
/// It always leads with `--focus` (T1797): `+new-window` opens in the
/// background by default now, and this window is the one thing in the IPC path
/// the user asked for by hand - a shortcut, a taskbar click - so it is raised
/// like any window the user opens. Never null any more; the optional stays for
/// the send call's sake.
/// Allocations are owned by the caller; the forward path exits the process
/// immediately after sending, so it never frees them.
/// This process's build identity, for the launch handoff (T1022).
///
/// The exe path is the only part that has to be looked up at runtime, and a
/// failure to resolve it is not a reason to skip the handoff: the version and
/// commit alone still answer "is this the build you started?", and the notice
/// degrades to naming the build without a path. Allocated from `alloc`, which
/// is the app allocator — the process exits a few statements later, so nothing
/// frees it.
pub fn launchIdentity(alloc: Allocator) internal_os.ipc_handoff.Identity {
    return .{
        .version = launchVersion(alloc),
        .commit = launchCommit(alloc),
        .exe = std.fs.selfExePathAlloc(alloc) catch "",
    };
}

/// DEBUG-ONLY test seam (T1023): the version/commit a launch REPORTS.
///
/// Two copies of one lineage at different commits is the case the prompt
/// exists for, and there is no way to produce it from outside — the only exe
/// an acceptance script has is the one build in `zig-out`, and both sides of
/// the handoff would report it. Setting these makes the launch claim to be a
/// different build without pretending to be one anywhere else, which is
/// exactly the input the comparison takes. Gated on the build mode rather than
/// on an env value alone, so a release build has no such lever at all.
pub const version_override_env = "GHOZTTY_HANDOFF_VERSION";
pub const commit_override_env = "GHOZTTY_HANDOFF_COMMIT";

pub fn launchVersion(alloc: Allocator) []const u8 {
    return envOverride(alloc, version_override_env) orelse provenance.version;
}

pub fn launchCommit(alloc: Allocator) []const u8 {
    return envOverride(alloc, commit_override_env) orelse provenance.commit;
}

pub fn envOverride(alloc: Allocator, name: []const u8) ?[]const u8 {
    if (comptime !build_config.is_debug) return null;
    const value = std.process.getEnvVarOwned(alloc, name) catch return null;
    if (value.len == 0) {
        alloc.free(value);
        return null;
    }
    return value;
}

/// What a losing launch does with the window it asked for (T1023).
/// Another instance owns the IPC endpoint: forward this launch's window to it
/// and exit (Mac single-app behavior) - or, when the user answers "Switch" on
/// the different-build question (T1070), take the endpoint over and RETURN, so
/// `init` carries on and this process starts as the app.
///
/// Everything the handoff allocates lives in one arena. The forward paths exit
/// the process and never free it; the takeover returns into a long-lived app,
/// so there the arena is what keeps the handoff from leaking into it.
pub fn handOffOrTakeOver(self: *App, app_alloc: Allocator) void {
    var arena_state = std.heap.ArenaAllocator.init(app_alloc);
    defer arena_state.deinit();
    const alloc = arena_state.allocator();

    log.info("another instance owns the IPC pipe; forwarding new-window", .{});
    // T487: forward what THIS launch asked for, not a bare verb. A null
    // payload threw away `-e`/`--command` and the working directory after
    // they were parsed — exit 0, nothing logged, the command just never ran
    // (the same silent-drop shape T406 fixed on the restore path).
    const fwd_args = forwardedNewWindowArgs(
        alloc,
        self.config.@"initial-command",
        self.config.@"working-directory",
    ) catch null;
    // T1022: and say WHICH build asked. Two copies of one lineage (the
    // installed release and the Desktop portable) share this endpoint by
    // design, so the window the user gets belongs to whichever was started
    // first — D79 chose that, and named the shortcut-looks-wrong case as its
    // one con. The running instance compares this identity with its own and is
    // loud when they differ; when they match it stays silent, because two
    // copies of the same build are indistinguishable and the join is invisible
    // on purpose.
    // T1023: and ASK first when the build that owns the endpoint is not the
    // build the user started. D79's mitigation says two different versions
    // must not quietly become one app; they cannot become two apps either (the
    // local agent and the saved layout are shared on purpose, so they survive
    // an upgrade), so what the mitigation buys the user is the CHOICE — take
    // the window from the build already running, back out, or (T1070) switch.
    // T4372: give the owner a moment to answer BEFORE the handoff's own
    // exchanges, each of which waits out the 30 s IPC bound against a hung
    // owner. A launch that waited those out and then the T2892 120 s on top
    // showed the user nothing for three minutes and exited.
    const mode = self.hungMode(alloc);
    if (mode != .wait) {
        if (OwnerProbe.start()) |probe| {
            if (!probe.wait(hung_owner.grace_ms)) {
                switch (self.resolveHungOwner(alloc, mode, probe)) {
                    .became_app => return,
                    // It was slow, not hung: hand off exactly as before.
                    .owner_answered => {},
                }
            }
        }
    }

    var id = launchIdentity(alloc);
    switch (self.handoffChoice(alloc, &id)) {
        .cancel => {
            log.info("launch cancelled: a different build owns the endpoint", .{});
            exit_reason.recordExit("handoff-cancelled");
            std.process.exit(0);
        },
        // T1070: the running build quits and THIS launch carries on starting
        // as the app, so its own launch restore re-attaches the sessions that
        // build just detached. Anything short of owning the endpoint falls
        // through to the ordinary handoff below.
        .switch_build => |running_pid| {
            if (self.takeOverEndpoint(alloc, id, running_pid)) return;
        },
        .join => {},
    }
    const sent = internal_os.ipc_client.sendActionWithHandoff(
        alloc,
        "new-window",
        fwd_args,
        id,
    );
    // This launch opened a ledger entry in init and is about to end by design;
    // closing it here is what keeps the next launch from reporting every
    // forwarded second click as a vanished app (T1686).
    switch (orphan_endpoint.classify(sent)) {
        .delivered => {
            exit_reason.recordExit("forwarded");
            std.process.exit(0);
        },
        .refused => {
            exit_reason.recordExit("forward-failed");
            std.process.exit(1);
        },
        // T2892: nobody answered. The live case is Windows' own crash relaunch
        // (T2839), which starts this process while the crashed instance is
        // still alive under Windows Error Reporting writing its dump: the pipe
        // name is still taken, and nothing on the other end will ever open a
        // window. Exiting here left the user with no terminal at all for 42
        // minutes on 2026-11-10. Wait for that endpoint to come free and start
        // as the app instead.
        .unanswered => {
            if (mode == .wait) {
                if (self.takeOverOrphanedEndpoint(alloc)) return;
                exit_reason.recordExit("forward-unanswered");
                std.process.exit(1);
            }
            // T4372: say so instead of waiting silently.
            switch (self.resolveHungOwner(alloc, mode, null)) {
                .became_app => return,
                .owner_answered => {
                    // Only a probe reports an answer, and there is none here.
                    exit_reason.recordExit("forward-unanswered");
                    std.process.exit(1);
                },
            }
        },
    }
}

/// T4372: how this launch treats an owner that does not answer.
pub fn hungMode(self: *App, alloc: Allocator) hung_owner.Mode {
    const raw = std.process.getEnvVarOwned(alloc, hung_owner.mode_env) catch null;
    const mode = hung_owner.parseMode(raw);
    if (raw != null) return mode;
    // An unattended relaunch (the delivery's) has nobody to ask: it keeps the
    // T2892 behavior, which never ends anything.
    if (self.unattendedRefreshActive()) return .wait;
    return mode;
}

/// The identity query, asked on a worker thread so the launch can tell the
/// user what is happening while it is outstanding (T4372). Heap-allocated and
/// never freed: the worker may still be blocked on a hung pipe when the launch
/// moves on (it unblocks when that owner exits, or dies with this process), and
/// it is one small allocation per launch.
pub const OwnerProbe = struct {
    finished: std.atomic.Value(bool) = .init(false),
    answered: std.atomic.Value(bool) = .init(false),
    event: std.Thread.ResetEvent = .{},

    fn start() ?*OwnerProbe {
        const p = std.heap.page_allocator.create(OwnerProbe) catch return null;
        p.* = .{};
        const t = std.Thread.spawn(.{ .stack_size = 256 * 1024 }, work, .{p}) catch {
            std.heap.page_allocator.destroy(p);
            return null;
        };
        t.detach();
        return p;
    }

    fn work(p: *OwnerProbe) void {
        var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer arena.deinit();
        const got = internal_os.ipc_client.queryIdentity(arena.allocator()) != null;
        p.answered.store(got, .release);
        p.finished.store(true, .release);
        p.event.set();
    }

    /// True when the query finished (answered or failed) within `ms`.
    fn wait(p: *OwnerProbe, ms: u64) bool {
        p.event.timedWait(ms * std.time.ns_per_ms) catch return false;
        return true;
    }

    fn hasAnswered(p: *OwnerProbe) bool {
        return p.finished.load(.acquire) and p.answered.load(.acquire);
    }
};

pub const HungOutcome = enum {
    /// This process now owns the endpoint; `init` carries on as the app.
    became_app,
    /// The owner answered after all; hand off as usual.
    owner_answered,
};

/// What the "not responding" prompt watches while it is up (T4372).
pub const HungWatch = struct {
    probe: ?*OwnerProbe,
    exit_handle: ?std.os.windows.HANDLE,
    why: enum { none, answered, exited } = .none,

    fn done(ctx: *anyopaque) bool {
        const w: *HungWatch = @ptrCast(@alignCast(ctx));
        if (w.probe) |p| if (p.hasAnswered()) {
            w.why = .answered;
            return true;
        };
        if (w.exit_handle) |h| if (hung_owner.exited(h)) {
            w.why = .exited;
            return true;
        };
        return false;
    }
};

/// The endpoint's owner is not answering (T4372). Tell the user, offer to end
/// it, and keep waiting meanwhile. Returns only when this launch should carry
/// on; every other outcome records its exit and ends the process here.
pub fn resolveHungOwner(
    self: *App,
    alloc: Allocator,
    mode: hung_owner.Mode,
    probe: ?*OwnerProbe,
) HungOutcome {
    const owner_pid = internal_os.ipc_client.endpointServerPid(alloc) orelse 0;
    log.warn("hung owner: the endpoint's owner (pid={d}) is not answering; mode={s}", .{ owner_pid, @tagName(mode) });

    var answer: ConfirmDialog.Result = .ok;
    if (mode == .ask) {
        var watch: HungWatch = .{
            .probe = probe,
            .exit_handle = hung_owner.openExitWatch(owner_pid),
        };
        defer if (watch.exit_handle) |h| hung_owner.closeHandle(h);

        var text_buf: [1024]u8 = undefined;
        const text = hung_owner.promptText(&text_buf, owner_pid);
        const text_w = std.unicode.utf8ToUtf16LeAllocZ(alloc, text) catch L("Another Ghoztty is running but has stopped responding.");
        const dpi: f32 = @floatFromInt(if (self.msg_hwnd) |h| w32.GetDpiForWindow(h) else 96);
        log.warn("hung owner: asking whether to end pid={d}", .{owner_pid});
        answer = ConfirmDialog.show(self, null, @max(1.0, dpi / 96.0), null, .{
            .title = L(hung_owner.prompt_title),
            .text = text_w,
            .icon = .warning,
            .ok_label = L(hung_owner.end_label),
            // Ending a process is the destructive answer: Enter backs out.
            .default_cancel = true,
            .watch = .{ .ctx = &watch, .done = HungWatch.done },
        });
        switch (watch.why) {
            .answered => {
                log.info("hung owner: pid={d} answered while the prompt was up; handing off", .{owner_pid});
                return .owner_answered;
            },
            .exited => {
                log.warn("hung owner: pid={d} exited while the prompt was up; starting as the app", .{owner_pid});
                if (self.bindBefore(std.time.milliTimestamp() + hung_owner.rebind_ms)) {
                    log.warn("forward unanswered: the endpoint came free; this launch is now the app", .{});
                    return .became_app;
                }
                log.warn("hung owner: the endpoint never came free after pid={d} exited", .{owner_pid});
                exit_reason.recordExit("forward-unanswered");
                std.process.exit(1);
            },
            .none => {},
        }
        if (answer != .ok) {
            log.info("hung owner: the user chose not to end pid={d}", .{owner_pid});
            exit_reason.recordExit("hung-owner-cancelled");
            std.process.exit(0);
        }
    }

    var image_buf: [1024]u8 = undefined;
    switch (hung_owner.endOwner(owner_pid, &image_buf)) {
        .ended => |image| {
            log.warn("hung owner: ended pid={d} ({s}); starting as the app", .{ owner_pid, image });
            if (self.bindBefore(std.time.milliTimestamp() + hung_owner.rebind_ms)) {
                log.warn("forward unanswered: the endpoint came free; this launch is now the app", .{});
                return .became_app;
            }
            log.warn("hung owner: the endpoint never came free after ending pid={d}", .{owner_pid});
            self.hungNotice(hung_owner.EndRefusal.terminate_failed.describe(), mode);
            exit_reason.recordExit("forward-unanswered");
            std.process.exit(1);
        },
        .refused => |why| {
            log.warn("hung owner: refused to end pid={d}: {s}", .{ owner_pid, @tagName(why) });
            self.hungNotice(why.describe(), mode);
            exit_reason.recordExit("hung-owner-refused");
            std.process.exit(1);
        },
    }
}

/// Tell the user why the launch is ending without a window (T4372). Only when
/// somebody was asked; a scripted `end` logs and exits.
pub fn hungNotice(self: *App, sentence: []const u8, mode: hung_owner.Mode) void {
    if (mode != .ask) return;
    var buf: [512]u8 = undefined;
    const text = std.fmt.bufPrint(&buf, "{s}\n\nRestart Windows or end Ghoztty in Task Manager, then start it again.", .{sentence}) catch sentence;
    const text_w = std.unicode.utf8ToUtf16LeAllocZ(std.heap.page_allocator, text) catch return;
    const dpi: f32 = @floatFromInt(if (self.msg_hwnd) |h| w32.GetDpiForWindow(h) else 96);
    _ = ConfirmDialog.show(self, null, @max(1.0, dpi / 96.0), null, .{
        .title = L("Ghoztty could not start"),
        .text = text_w,
        .style = .ok_only,
        .icon = .warning,
    });
}

/// DEBUG-ONLY test seam: `GHOZTTY_ORPHAN_WAIT_MS` shortens the T2892 wait, so
/// `test\win32\orphan-endpoint.ps1` can show a HUNG owner (one that never
/// exits) ending in a give-up without sitting out two minutes. A release build
/// has no such lever (`envOverride` is debug-gated).
pub fn orphanWaitMs(alloc: Allocator) i64 {
    return orphan_endpoint.parseWaitMs(envOverride(alloc, orphan_endpoint.wait_env));
}

/// Become the app once the instance that holds the endpoint without answering
/// on it is gone (T2892). True when this process now owns the endpoint (or runs
/// without one) and `init` should carry on; false when it never came free.
pub fn takeOverOrphanedEndpoint(self: *App, alloc: Allocator) bool {
    const owner_pid = internal_os.ipc_client.endpointServerPid(alloc) orelse 0;
    const wait_ms = orphanWaitMs(alloc);
    log.warn("forward unanswered: the endpoint's owner (pid={d}) is not answering; waiting up to {d}ms for it to exit, then starting as the app", .{ owner_pid, wait_ms });
    const deadline = std.time.milliTimestamp() + wait_ms;
    if (self.bindBefore(deadline)) {
        log.warn("forward unanswered: the endpoint came free; this launch is now the app", .{});
        return true;
    }
    log.warn("forward unanswered: the endpoint never came free (owner pid={d}); giving up", .{owner_pid});
    return false;
}

/// Retry binding the IPC endpoint until it succeeds or `deadline` (a
/// `milliTimestamp`) passes. True when this process now owns it, or runs
/// without one because the pipe could not be created at all - either way it
/// should carry on as THE app.
pub fn bindBefore(self: *App, deadline: i64) bool {
    while (true) {
        self.ipc_server.?.init(self) catch |err| switch (err) {
            error.AlreadyRunning => {
                if (std.time.milliTimestamp() >= deadline) return false;
                std.Thread.sleep(orphan_endpoint.poll_ms * std.time.ns_per_ms);
                continue;
            },
            error.OutOfMemory => return false,
            error.BindFailed => {
                self.ipc_server = null;
                log.warn("took over without an IPC endpoint (bind failed)", .{});
                return true;
            },
        };
        return true;
    }
}

pub const HandoffChoice = union(enum) {
    /// Open it in the instance that already owns the endpoint.
    join,
    /// Open nothing: the user would rather quit that instance and start this
    /// copy themselves.
    cancel,
    /// Quit the running instance and become the app (T1070). Carries its pid,
    /// which the takeover waits on before it retries the endpoint (0 = it did
    /// not say, and the retry alone has to find the moment it is free).
    switch_build: u32,
};

/// Test/automation hook: `join` skips the T1023 prompt and hands off exactly
/// as the build before it did. An acceptance script that drives a deliberate
/// mismatch has no one to answer a modal dialog, and a scripted launch must
/// never be able to block on one. `switch` (T1070) answers "Switch" without
/// asking - but only where the running instance offers it, exactly as the
/// dialog would; against one that does not, it joins.
pub const handoff_prompt_env = "GHOZTTY_HANDOFF_PROMPT";

/// Ask the user before handing this launch's window to a DIFFERENT build, and
/// report what they chose. `id` is this launch's identity; on an answered
/// prompt it is marked `prompted` so the running instance does not repeat the
/// fact as a balloon.
///
/// Everything here fails toward the old behavior. Same build, no answer from
/// the running instance, a request to skip the prompt, or an allocation
/// failure all return `.join` — the case this exists for is rare (it needs two
/// copies of one lineage at different commits), and a launch that cannot ask
/// must still open a window rather than die on the question.
pub fn handoffChoice(
    self: *App,
    alloc: Allocator,
    id: *internal_os.ipc_handoff.Identity,
) HandoffChoice {
    var scripted_switch = false;
    if (std.process.getEnvVarOwned(alloc, handoff_prompt_env)) |mode| {
        defer alloc.free(mode);
        if (std.mem.eql(u8, mode, "join")) return .join;
        scripted_switch = std.mem.eql(u8, mode, "switch");
    } else |_| {}

    // T1120: the morning delivery relaunches this exe with nobody in front of
    // it, and it kills only the instances running from the install dir — so a
    // Desktop-portable or share copy of the SAME lineage keeps the endpoint,
    // which is precisely the version mismatch this prompt exists for. Asking
    // there is the worst shape available: this process shows a modal and then
    // exits, so the terminal the delivery promised to bring back never appears
    // until somebody clicks. Join instead, which is the non-destructive answer
    // and the one this whole function already fails toward.
    if (self.unattendedRefreshActive()) {
        log.info("launch of a different build during an unattended refresh; joining without asking", .{});
        return .join;
    }

    const running = internal_os.ipc_client.queryIdentity(alloc) orelse return .join;
    const prompt = (internal_os.ipc_handoff.mismatchPrompt(alloc, id.*, running.id, running.offer) catch
        return .join) orelse return .join;
    log.warn(
        "launch of a different build: launcher={s} running={s} pid={d} switch={t}; asking",
        .{ id.version, running.id.version, running.pid, running.offer },
    );

    if (scripted_switch) {
        if (prompt.switch_label == null) {
            log.warn("handoff: switch requested but the running build cannot be switched; joining", .{});
            return .join;
        }
        id.prompted = true;
        return .{ .switch_build = running.pid };
    }

    const title_w = std.unicode.utf8ToUtf16LeAllocZ(alloc, prompt.title) catch return .join;
    const text_w = std.unicode.utf8ToUtf16LeAllocZ(alloc, prompt.text) catch return .join;
    const ok_w = std.unicode.utf8ToUtf16LeAllocZ(alloc, prompt.ok_label) catch return .join;
    const cancel_w = std.unicode.utf8ToUtf16LeAllocZ(alloc, prompt.cancel_label) catch return .join;
    // A failed conversion costs the third button, never the dialog: the two
    // answers T1023 shipped still work against any build.
    const switch_w: ?[:0]const u16 = if (prompt.switch_label) |l|
        std.unicode.utf8ToUtf16LeAllocZ(alloc, l) catch null
    else
        null;

    // There is no window to own the dialog — this process lost the race before
    // it created one — so it centers on the screen and takes the foreground it
    // is entitled to as the process the user just started. The scale comes from
    // the message-only window rather than the 1.0 an ownerless caller would
    // otherwise pass, so the dialog is sized for the display it lands on.
    const dpi: f32 = @floatFromInt(if (self.msg_hwnd) |h| w32.GetDpiForWindow(h) else 96);
    const result = ConfirmDialog.show(self, null, @max(1.0, dpi / 96.0), null, .{
        .title = title_w.ptr,
        .text = text_w,
        .icon = .warning,
        // The affirmative is the non-destructive one — it opens a window and
        // touches nothing else — so Enter takes it and Escape backs out.
        .default_cancel = false,
        .ok_label = ok_w,
        .cancel_label = cancel_w,
        // T1070: [Switch] [Open Window] [Cancel]. Enter stays on Open Window,
        // the answer that closes nothing.
        .alt_label = switch_w,
    });
    switch (result) {
        .cancel => return .cancel,
        .ok => {
            id.prompted = true;
            return .join;
        },
        .alt => {
            id.prompted = true;
            return .{ .switch_build = running.pid };
        },
    }
}

/// How long a switching launch waits for the instance it asked to quit (T1070).
/// A quit with persistence on detaches every pane and flushes the layout, which
/// is a second or two on a busy app; past this the launch stops waiting and
/// hands its window to whatever owns the endpoint then.
pub const handoff_exit_wait_ms: u32 = 20_000;
/// And how long it keeps retrying the bind once that process is gone: the pipe
/// can outlive its server by a moment while the kernel tears it down.
pub const handoff_bind_retry_ms: u64 = 5_000;

/// Take the endpoint over from the instance that was just asked to quit
/// (T1070). True when this process now owns it (or runs without one, as any
/// launch does when the pipe cannot be created) and should carry on starting
/// as THE app; false when the running instance refused, never left, or someone
/// else took the endpoint first - the caller then hands its window over, the
/// answer every failure here falls back to.
pub fn takeOverEndpoint(
    self: *App,
    alloc: Allocator,
    id: internal_os.ipc_handoff.Identity,
    running_pid: u32,
) bool {
    if (!internal_os.ipc_client.requestHandoffQuit(alloc, id)) {
        log.warn("handoff: the running instance did not agree to quit; handing the window over", .{});
        return false;
    }
    log.warn("handoff: the running instance (pid={d}) is quitting; waiting to take over", .{running_pid});

    if (running_pid != 0) {
        if (w32.OpenProcess(w32.SYNCHRONIZE, 0, running_pid)) |h| {
            defer _ = w32.CloseHandle(h);
            if (w32.WaitForSingleObject(h, handoff_exit_wait_ms) != w32.WAIT_OBJECT_0) {
                log.warn("handoff: pid={d} still running after {d}ms", .{ running_pid, handoff_exit_wait_ms });
            }
        }
        // A null handle means it is already gone (or never was ours to see);
        // the bind retry below answers which.
    }

    const deadline = std.time.milliTimestamp() + @as(i64, @intCast(handoff_bind_retry_ms));
    if (!self.bindBefore(deadline)) {
        log.warn("handoff: the endpoint never came free; handing the window over", .{});
        return false;
    }
    log.warn("handoff: this launch is now the app ({s})", .{id.version});
    return true;
}

pub fn forwardedNewWindowArgs(
    alloc: Allocator,
    initial_command: ?configpkg.Config.Command,
    working_directory: ?configpkg.Config.WorkingDirectory,
) Allocator.Error!?[]const [:0]const u8 {
    var args: std.ArrayList([:0]const u8) = .empty;
    errdefer args.deinit(alloc);

    // Ahead of everything: after a `-e` it would be part of the command.
    try args.append(alloc, try alloc.dupeZ(u8, "--focus"));

    if (working_directory) |wd| {
        if (wd.value()) |path| {
            try args.append(alloc, try std.fmt.allocPrintSentinel(
                alloc,
                "--working-directory={s}",
                .{path},
                0,
            ));
        }
    }

    if (initial_command) |cmd| switch (cmd) {
        // `-e argv…` parses to `.direct`; the IPC verb's own `-e` carries an
        // argv the server execs without shell wrapping, so the shape maps 1:1.
        .direct => |argv| {
            try args.append(alloc, try alloc.dupeZ(u8, "-e"));
            for (argv) |arg| try args.append(alloc, try alloc.dupeZ(u8, arg));
        },
        // `initial-command = <string>` is shell-expanded; `--command=` is the
        // verb's shell-expanded form.
        .shell => |command| try args.append(alloc, try std.fmt.allocPrintSentinel(
            alloc,
            "--command={s}",
            .{command},
            0,
        )),
    };

    return try args.toOwnedSlice(alloc);
}

test "forwardedNewWindowArgs: nothing else to forward is --focus alone (T487, T1797)" {
    const testing = std.testing;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    // `.inherit` and `.home` resolve to no path, so they add nothing either.
    for ([_]?configpkg.Config.WorkingDirectory{ null, .inherit, .home }) |wd| {
        const args = (try forwardedNewWindowArgs(alloc, null, wd)).?;
        try testing.expectEqual(@as(usize, 1), args.len);
        try testing.expectEqualStrings("--focus", args[0]);
    }
}

test "forwardedNewWindowArgs: -e argv and the launch cwd survive the handoff (T487)" {
    const testing = std.testing;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const args = (try forwardedNewWindowArgs(
        alloc,
        .{ .direct = &.{ "pwsh", "-NoExit", "-Command", "echo hi" } },
        .{ .path = "D:\\proj" },
    )).?;
    try testing.expectEqual(@as(usize, 7), args.len);
    try testing.expectEqualStrings("--focus", args[0]);
    try testing.expectEqualStrings("--working-directory=D:\\proj", args[1]);
    try testing.expectEqualStrings("-e", args[2]);
    try testing.expectEqualStrings("pwsh", args[3]);
    try testing.expectEqualStrings("-NoExit", args[4]);
    try testing.expectEqualStrings("-Command", args[5]);
    try testing.expectEqualStrings("echo hi", args[6]);
}

test "forwardedNewWindowArgs: a shell-form initial-command maps to --command (T487)" {
    const testing = std.testing;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const args = (try forwardedNewWindowArgs(alloc, .{ .shell = "htop -d 5" }, null)).?;
    try testing.expectEqual(@as(usize, 2), args.len);
    try testing.expectEqualStrings("--focus", args[0]);
    try testing.expectEqualStrings("--command=htop -d 5", args[1]);
}

/// The IPC endpoint this app's server actually BOUND, or null when the bind
/// failed and we serve no IPC at all (T118). Every pane is baked with this as
/// `$GHOZTTY_IPC_SOCKET` so a CLI run inside it drives THIS instance instead
/// of whichever build `ghoztty` on `$PATH` happens to be. Null leaves the pane
/// unbaked, i.e. on the CLI's own derivation — the pre-T118 behavior, which is
/// also the only sensible answer when we own no endpoint to name.
pub fn ipcEndpoint(self: *const App) ?[]const u8 {
    if (self.ipc_server) |*server| return server.path;
    return null;
}

/// The next auto-generated window name (`window-N`). Caller owns the slice.
pub fn ipcNextWindowName(self: *App) Allocator.Error![]u8 {
    return self.ipc_registry.nextWindowName(self.core_app.alloc);
}

/// IPC client: runs in a CLI process (`ghoztty +new-window`, `+split`, ...)
/// and sends the action to the running instance's named pipe. The server
/// side lives in the pipe listener owned by this App.
///
/// `+new-window` with no running instance auto-launches one: spawn our own
/// exe detached and retry the send with backoff until the new instance's
/// pipe server answers (parity with the Mac flow).
pub fn performIpc(
    alloc: Allocator,
    _: apprt.ipc.Target,
    comptime action: apprt.ipc.Action.Key,
    value: apprt.ipc.Action.Value(action),
) (Allocator.Error || apprt.ipc.Errors)!bool {
    return internal_os.ipc_client.sendAction(
        alloc,
        comptime action.wireName(),
        value.arguments,
    ) catch |err| switch (err) {
        error.NoRunningInstance => switch (comptime action) {
            .new_window => {
                // T132: launch the GUI IN the requested directory. The app the
                // request wakes up inherits the CLI's cwd, and everything it
                // starts inherits it in turn — the startup window, any
                // `working-directory = inherit` pane, and (crucially) the
                // session-persistence agent it spawns, whose cwd is where a
                // later RELAUNCH lands a session that recorded none. A detached
                // launcher script sits in `C:\Windows\System32`, so without this
                // the auto-launched instance and its agent do too.
                const launched = try autoLaunchInstance(
                    alloc,
                    apprt.ipc.args.autoLaunchDirectory(value.arguments),
                );
                defer std.os.windows.CloseHandle(launched);
                // T118: the instance we just launched is OUR exe, so it binds
                // the DERIVED endpoint — never the one baked into this pane by
                // some other app. Drop the baked value for the retry, or a
                // command run from a surviving pane whose app is gone (session
                // persistence outlives the app by design) would spend the whole
                // backoff dialing a pipe nothing will ever answer on again.
                // Safe to mutate: this is a one-shot CLI process.
                _ = internal_os.unsetenv(apprt.ipc.socket_env);

                // The new instance needs to create its window and bind the
                // pipe; a cold debug start on a busy box can take a while.
                //
                // T755: the budget is a DEADLINE (`ipc_timeout.auto_launch_ms`)
                // rather than a fixed attempt count, and it is nearly three
                // times what the old 20-attempts-of-500ms came to. That budget
                // was reached in the wild — `ipc-p1.ps1`'s first section lost
                // three assertions to one cold auto-launch and passed clean on
                // the re-run, which is indistinguishable from a real
                // regression to whoever runs the floor next.
                //
                // Waiting longer is only safe because the wait now WATCHES the
                // process it started: an instance that dies during startup ends
                // the wait immediately instead of burning the whole budget on a
                // peer that is never coming. A patient wait for a live process
                // and a fast answer about a dead one are the same policy.
                const timeout = internal_os.ipc_timeout;
                var waited_ms: u32 = 0;
                while (true) {
                    std.Thread.sleep(timeout.auto_launch_poll_ms * std.time.ns_per_ms);
                    waited_ms += timeout.auto_launch_poll_ms;
                    return internal_os.ipc_client.sendAction(
                        alloc,
                        comptime action.wireName(),
                        value.arguments,
                    ) catch |retry_err| switch (retry_err) {
                        error.NoRunningInstance => {
                            if (instanceExited(launched)) {
                                log.warn(
                                    "auto-launched instance exited before it answered after {d}ms",
                                    .{waited_ms},
                                );
                                return error.NoRunningInstance;
                            }
                            if (waited_ms < timeout.auto_launch_ms) continue;
                            log.warn(
                                "auto-launched instance did not answer within {d}ms",
                                .{timeout.auto_launch_ms},
                            );
                            return error.NoRunningInstance;
                        },
                        else => return retry_err,
                    };
                }
            },
            else => return err,
        },
        else => return err,
    };
}

/// Spawn a detached GUI instance of our own executable. Raw CreateProcessW
/// with bInheritHandles=FALSE: std.process.Child inherits handles, and a
/// GUI that inherits the CLI's redirected stdout/stderr keeps the caller's
/// pipes open — any script capturing `ghoztty +new-window` output would
/// block until the GUI exits.
///
/// `cwd` (T132) is the directory to start the instance in — the request's
/// `--working-directory` when it named a real path. Null, or a path we cannot
/// encode, falls back to inheriting our own cwd (the pre-T132 behavior); the
/// re-sent IPC request still carries the flag, so the worst case is the old one.
///
/// The directory travels on TWO channels, and both are load-bearing (T236):
///
/// - `lpCurrentDirectory` sets the new PROCESS's cwd, which is what the
///   session-persistence agent it spawns inherits — a RELAUNCH of a session
///   that recorded no cwd lands in the agent's directory.
/// - `--working-directory=` on the command line is what the STARTUP window
///   actually honors. Its working directory comes from the resolved config,
///   and since T144 that resolved value is forwarded to the local agent on
///   OPEN — so the process cwd alone never reaches the startup pane. T132
///   shipped with only the first channel and B3 held because the OPEN then
///   carried no cwd at all; T144 closed that hole and exposed this. The
///   resolved default is no longer unconditionally `home` (T506), but this
///   spawn is detached and carries no CLI marker, so it still resolves to
///   `home` — the argument is what makes the answer explicit either way.
/// Returns the new process's handle (T755) so the caller can tell "still
/// starting" from "already dead" while it waits. The caller owns it and must
/// `CloseHandle` it.
/// The argument that keeps an auto-launched instance from opening a blank
/// window beside the requested one (T2162).
pub const auto_launch_initial_window_arg = "--initial-window=false";

pub fn autoLaunchInstance(alloc: Allocator, cwd: ?[]const u8) apprt.ipc.Errors!std.os.windows.HANDLE {
    const windows = std.os.windows;

    var exe_buf: [std.fs.max_path_bytes]u8 = undefined;
    // Our own exe, and a TEST binary's own exe is the test runner: launching it
    // starts a second copy of the suite instead of an app, detached and outside
    // the lane that made it (T933). The refusal reads as an IPC failure, which
    // is exactly what "no instance could be launched" already means here.
    const exe = internal_os.self_exe.productExePath(&exe_buf) catch return error.IPCFailed;

    // The explicit config argument for the startup window (see above). Best-
    // effort like the wide-encode below: an unrepresentable path just drops
    // the argument, never fails the launch.
    var cwd_arg_buf: [std.fs.max_path_bytes + 64]u8 = undefined;
    const cwd_arg: ?[]const u8 = if (cwd) |c|
        apprt.ipc.args.autoLaunchCwdArg(&cwd_arg_buf, c)
    else
        null;

    // Quoted, mutable (CreateProcessW may rewrite lpCommandLine), NUL-
    // terminated wide command line.
    var cmd_utf8_buf: [2 * std.fs.max_path_bytes + 128]u8 = undefined;
    //
    // `--initial-window=false` (T2162): this instance exists to serve the
    // request we are about to re-send, so it must not open its own blank window
    // beside the one asked for. It still opens one if the request never lands
    // (`startup_window.zig`).
    const cmd_utf8 = (if (cwd_arg) |a|
        std.fmt.bufPrint(&cmd_utf8_buf, "\"{s}\" {s} {s}", .{ exe, auto_launch_initial_window_arg, a })
    else
        std.fmt.bufPrint(&cmd_utf8_buf, "\"{s}\" {s}", .{ exe, auto_launch_initial_window_arg })) catch
        return error.IPCFailed;
    var cmd_w: [2 * std.fs.max_path_bytes + 129]u16 = undefined;
    const cmd_len = std.unicode.utf8ToUtf16Le(cmd_w[0 .. cmd_w.len - 1], cmd_utf8) catch
        return error.IPCFailed;
    cmd_w[cmd_len] = 0;

    // Working directory for the new instance, NUL-terminated wide. Best-effort:
    // an unencodable path just leaves it null (inherit ours) rather than
    // failing the launch.
    const cwd_w: ?[:0]const u16 = if (cwd) |c|
        (std.unicode.utf8ToUtf16LeAllocZ(alloc, c) catch null)
    else
        null;
    defer if (cwd_w) |w| alloc.free(w);

    var si: windows.STARTUPINFOW = std.mem.zeroes(windows.STARTUPINFOW);
    si.cb = @sizeOf(windows.STARTUPINFOW);
    var pi: windows.PROCESS_INFORMATION = undefined;
    if (windows.kernel32.CreateProcessW(
        null,
        @ptrCast(&cmd_w),
        null,
        null,
        windows.FALSE, // no handle inheritance (see above)
        .{ .detached_process = true, .create_new_process_group = true },
        null,
        if (cwd_w) |w| w.ptr else null,
        &si,
        &pi,
    ) == 0) return error.IPCFailed;
    windows.CloseHandle(pi.hThread);
    return pi.hProcess;
}

/// Has the process behind `handle` already exited? A zero-millisecond wait is
/// the cheapest "is it still alive" there is, and anything other than a clean
/// signal is answered as "still alive" — a wait we cannot perform must never be
/// the reason a healthy startup is abandoned.
pub fn instanceExited(handle: std.os.windows.HANDLE) bool {
    const windows = std.os.windows;
    return windows.kernel32.WaitForSingleObject(handle, 0) == windows.WAIT_OBJECT_0;
}

// Not in zig std's kernel32 as of 0.15.2.
extern "kernel32" fn GetCommandLineW() callconv(.winapi) [*:0]u16;

/// T245: this process may be `ghoztty.com`, the console-subsystem twin of
/// ghoztty.exe (see src/cli/com_shim.zig). A GUI launch through the twin —
/// no `+action` on the command line — must NOT run the GUI in-process: the
/// caller's shell is WAITING on a console-subsystem child, and a shell must
/// never block on the terminal it just launched. Respawn the sibling
/// ghoztty.exe detached with our command-line tail passed through verbatim,
/// and return true so main exits 0 immediately.
///
/// Called from main_ghostty before the App exists (alongside the relaunch
/// guard). Returns false — run the GUI here after all, a degraded but
/// functional fallback — when this process is not the twin or the respawn
/// cannot be arranged.
pub fn runComShimGuiRespawn(alloc: Allocator) bool {
    const windows = std.os.windows;
    const com_shim = @import("../../cli/com_shim.zig");

    var exe_buf: [std.fs.max_path_bytes]u8 = undefined;
    const self_path = internal_os.self_exe.productExePath(&exe_buf) catch return false;
    if (!com_shim.isComShim(self_path)) return false;

    const dir = std.fs.path.dirname(self_path) orelse return false;
    const sibling = std.fs.path.join(alloc, &.{ dir, "ghoztty.exe" }) catch
        return false;
    defer alloc.free(sibling);
    const sibling_w = std.unicode.utf8ToUtf16LeAllocZ(alloc, sibling) catch
        return false;
    defer alloc.free(sibling_w);

    // `"<sibling>" <tail>` — our raw command line minus argv[0], spliced
    // verbatim so `-e`/`--config` arguments survive byte-exact. Mutable:
    // CreateProcessW may rewrite lpCommandLine.
    const raw_cmd = GetCommandLineW();
    const raw_len = std.mem.len(raw_cmd);
    const tail = raw_cmd[com_shim.commandLineTailIndex(raw_cmd[0..raw_len])..raw_len];
    var cmd: std.ArrayList(u16) = .empty;
    defer cmd.deinit(alloc);
    build: {
        cmd.append(alloc, '"') catch break :build;
        cmd.appendSlice(alloc, sibling_w) catch break :build;
        cmd.append(alloc, '"') catch break :build;
        if (tail.len > 0) {
            cmd.append(alloc, ' ') catch break :build;
            cmd.appendSlice(alloc, tail) catch break :build;
        }
        cmd.append(alloc, 0) catch break :build;

        // T506: tell the child it was launched from a command line, so its
        // `working-directory` default resolves to the directory the user was
        // standing in rather than to home. It cannot work this out for itself:
        // the spawn below is DETACHED, so the child has no console, and the
        // only process that could vouch for it — this one — exits moments
        // later. The child inherits our environment, so the variable is set on
        // US for the duration of the spawn, exactly as `relaunch_guard.arm`
        // does it; the child consumes and clears it (`os.cli_launch`).
        //
        // Best-effort: if the variable cannot be set the respawn still happens
        // and the child just falls back to the pre-T506 default.
        const cli_env_w = std.unicode.utf8ToUtf16LeStringLiteral(
            internal_os.cli_launch.env_var,
        );
        _ = w32.SetEnvironmentVariableW(
            cli_env_w,
            std.unicode.utf8ToUtf16LeStringLiteral("1"),
        );
        defer _ = w32.SetEnvironmentVariableW(cli_env_w, null);

        // T901: spawn the GUI ALREADY OUTSIDE the pane's job, rather than
        // letting it be born inside and re-exec itself a millisecond later.
        // `ghoztty` typed in a pane is the commonest launch there is, and
        // until now it cost three process starts: this shim, a jailed GUI,
        // and the twin T675's startup escape respawned. The escape tiers here
        // are the ones that respawn would have used, so the outcome is
        // identical and one process start cheaper.
        //
        // `GHOZTTY_JOB_ESCAPED` is set for the spawn and ONLY when a tier
        // actually got the child out. It is not bookkeeping: the child
        // inherits this pane's `GHOZTTY_PANE_ID`, and pane lineage is a
        // hazard signal the startup probe trusts on its own — this box
        // compat-jails GUI launches, so an escaped child still reads
        // `in_job`, and without the marker it would re-exec anyway and the
        // hop would be right back. With it, the child reports where it landed
        // and carries on as THE app.
        //
        // When NO tier can escape, the marker is cleared again and the child
        // is spawned plainly, inside the job: its own startup escape is then
        // the backstop, exactly as before this change. Degraded, never
        // absent.
        //
        // Safe for the same reasons the old spawn was: no handle inheritance
        // (a GUI child holding the caller's pipes would keep them open for
        // its whole life), and DETACHED_PROCESS with no
        // CREATE_NEW_PROCESS_GROUP — the group flag is inherited by every
        // descendant and disables Ctrl-C for all of them (T84), which is why
        // `job_escape` omits it too. It bought nothing here: `App.init` only
        // ever had to CLEAR what it set.
        var arena_state = std.heap.ArenaAllocator.init(alloc);
        defer arena_state.deinit();
        const escaped_env_w = std.unicode.utf8ToUtf16LeStringLiteral(
            job_escape.env_var,
        );
        _ = w32.SetEnvironmentVariableW(
            escaped_env_w,
            std.unicode.utf8ToUtf16LeStringLiteral("1"),
        );
        defer _ = w32.SetEnvironmentVariableW(escaped_env_w, null);

        if (job_spawn.spawnEscapedOnly(
            arena_state.allocator(),
            @ptrCast(cmd.items.ptr),
            job_spawn.DETACHED_PROCESS,
            "com shim gui respawn",
        )) |spawned| {
            // The PID is not decoration: it is what says the process the twin
            // started is the process still running, i.e. that no second hop
            // happened after it (T901).
            log.info("ghoztty.com respawned the GUI sibling as pid {d} (escape={s})", .{
                w32.GetProcessId(spawned.pi.hProcess),
                spawned.tier.name(),
            });
            windows.CloseHandle(spawned.pi.hProcess);
            windows.CloseHandle(spawned.pi.hThread);
            return true;
        } else |_| {
            // No tier available. The child must NOT think it is the escape
            // attempt, or the backstop it needs is disarmed.
            _ = w32.SetEnvironmentVariableW(escaped_env_w, null);
            log.warn(
                "ghoztty.com: no escape tier for the GUI sibling; spawning it inside the job " ++
                    "(its own startup escape is the backstop)",
                .{},
            );
        }

        var si: windows.STARTUPINFOW = std.mem.zeroes(windows.STARTUPINFOW);
        si.cb = @sizeOf(windows.STARTUPINFOW);
        var pi: windows.PROCESS_INFORMATION = undefined;
        if (windows.kernel32.CreateProcessW(
            null,
            @ptrCast(cmd.items.ptr),
            null,
            null,
            windows.FALSE,
            .{ .detached_process = true },
            null,
            null,
            &si,
            &pi,
        ) == 0) break :build;
        windows.CloseHandle(pi.hProcess);
        windows.CloseHandle(pi.hThread);
        return true;
    }

    log.warn(
        "ghoztty.com could not respawn the GUI sibling; running the GUI in-process",
        .{},
    );
    return false;
}

/// Open a URL in the user's default browser — the native Windows way.
/// `internal_os.open()` uses `std.process.Child`, which can hit unreachable
/// on Windows, so this goes straight to `ShellExecuteW`.
///
/// Shared by the core's `open_url` action and the Help command (T189), which
/// has no binding to route through.
pub fn openUrl(self: *App, url: []const u8) void {
    _ = tryOpenUrl(self, url, .normal);
}

/// A terminal link needs a verdict for the user, not a fallback to another
/// launcher. Document callers already validated the decoded path's shape.
pub fn tryOpenUrl(self: *App, url: []const u8, kind: enum { normal, terminal_document }) bool {
    _ = self;
    var wbuf: [2048]u16 = undefined;
    const wlen = std.unicode.calcUtf16LeLen(url) catch return false;
    if (wlen >= wbuf.len) return false;
    _ = std.unicode.utf8ToUtf16Le(&wbuf, url) catch return false;
    wbuf[wlen] = 0;
    if (kind == .terminal_document and !@import("terminal_link.zig").localDocumentExists(wbuf[0..wlen :0])) return false;

    // T1555: record only targets that passed the same checks as a real launch.
    if (open_url_seam.logPath(std.heap.page_allocator)) |path| {
        defer std.heap.page_allocator.free(path);
        open_url_seam.record(path, url);
        log.info("openUrl recorded (test seam): {s}", .{url});
        return true;
    }

    // T801: a linkified `%USERPROFILE%\src\app` is the text the pane shows,
    // literal percents and all — the matcher does not expand it, the same
    // way the POSIX side hands `$HOME/...` over untouched. ShellExecuteW
    // does not substitute either, so a click would open nothing unless we
    // resolve it here. Only a path that STARTS with a `%NAME%` separator
    // pair is expanded, so percent-encoding inside a real URL
    // (`https://example.com/a%20b`) is never touched.
    var ebuf: [2048]u16 = undefined;
    const target: [*:0]const u16 = if (envPathNeedsExpansion(url)) expanded: {
        const n = w32.ExpandEnvironmentStringsW(@ptrCast(&wbuf), &ebuf, ebuf.len);
        // 0 is failure; n counts the terminating NUL, so n > len means it
        // was truncated. Either way the literal is the safer thing to pass.
        if (n == 0 or n > ebuf.len) break :expanded @ptrCast(&wbuf);
        break :expanded @ptrCast(&ebuf);
    } else @ptrCast(&wbuf);

    return w32.ShellExecuteW(
        null,
        std.unicode.utf8ToUtf16LeStringLiteral("open"),
        target,
        null,
        null,
        w32.SW_SHOW,
    ) > 32;
}

/// True when `url` is a Windows environment-variable path — `%NAME%\rest`
/// or `%NAME%/rest` — the shape `config.url`'s T801 branch linkifies.
///
/// This is the same question that branch's prefix asks, kept deliberately
/// narrow: the string must OPEN with the sigil, the name must be a
/// plausible variable, and a separator must follow the closing percent.
/// Anything else (a scheme URL carrying `%20`, a drive path, prose) is
/// handed to the shell exactly as the pane showed it.
pub fn envPathNeedsExpansion(url: []const u8) bool {
    if (url.len < 4 or url[0] != '%') return false;
    switch (url[1]) {
        'A'...'Z', 'a'...'z', '_' => {},
        else => return false,
    }
    var i: usize = 2;
    while (i < url.len) : (i += 1) switch (url[i]) {
        'A'...'Z', 'a'...'z', '0'...'9', '_', '(', ')' => {},
        '%' => {
            if (i + 1 >= url.len) return false;
            return url[i + 1] == '\\' or url[i + 1] == '/';
        },
        else => return false,
    };
    return false;
}

test "envPathNeedsExpansion recognises the T801 link shape" {
    const testing = std.testing;

    try testing.expect(envPathNeedsExpansion("%USERPROFILE%\\src\\app"));
    try testing.expect(envPathNeedsExpansion("%LOCALAPPDATA%/ghoztty/ghoztty.log"));
    try testing.expect(envPathNeedsExpansion("%ProgramFiles(x86)%\\app\\run.exe"));

    // A bare variable with nothing after it is not a path.
    try testing.expect(!envPathNeedsExpansion("%USERPROFILE%"));
    try testing.expect(!envPathNeedsExpansion("%USERPROFILE% and more"));
    // Percent-encoding in a real URL must survive untouched.
    try testing.expect(!envPathNeedsExpansion("https://example.com/a%20b"));
    try testing.expect(!envPathNeedsExpansion("file:///C:/a%25b"));
    // Ordinary paths and prose.
    try testing.expect(!envPathNeedsExpansion("D:\\Users\\David\\clip.mp4"));
    try testing.expect(!envPathNeedsExpansion("50% done"));
    try testing.expect(!envPathNeedsExpansion("%"));
    try testing.expect(!envPathNeedsExpansion("%1%\\foo"));
}
