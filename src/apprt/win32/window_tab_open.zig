//! Window tab open plane (T3468, a T1777 plane of Window.zig).
//!
//! How a window opens a tab: the remote machine and relay naming it carries
//! (setRemoteMachine, the relay-name adopt and pin rules), the working
//! directory and remote identity a new pane inherits, addTab and the viewer
//! tab path with the callbacks a viewer page fires back into its window,
//! insertPaneAsTab/insertPaneAsTabAt with the background-show and hidden
//! maximize they need, and RootSpec/buildPane for the in-place rebuilds.
//! Moved verbatim out of Window.zig; Window.zig aliases every declaration
//! back under its Split modules banner, so each `self.f(x)` call site is
//! unchanged.
const Window = @import("Window.zig");

const std = @import("std");
const apprt = @import("../../apprt.zig");
const input = @import("../../input.zig");
const App = @import("App.zig");
const activity_machines = @import("activity_machines.zig");
const Surface = @import("Surface.zig");
const PaneView = @import("PaneView.zig");
const ViewerPane = @import("ViewerPane.zig");
const SplitTree = @import("../../datastruct/split_tree.zig").SplitTree;
const relay_manifest = @import("relay_manifest.zig");
const terminal = @import("../../terminal/main.zig");
const remote_connection = @import("../../remote/connection.zig");
const relay_signin = @import("../../remote/relay_signin.zig");
const w32 = @import("win32.zig");
const hero_math = @import("hero_math.zig");
const window_active = @import("window_active.zig");
const inherit_cwd = @import("inherit_cwd.zig");
const window_placement = @import("window_placement.zig");
const pane_id = @import("../ipc/pane_id.zig");
const host_defaults = @import("host_defaults.zig");
const machine_cache = @import("machine_cache.zig");
const background_zorder = @import("background_zorder.zig");
const window_broadcast = @import("window_broadcast.zig");

const Allocator = Window.Allocator;
const MAX_TABS = Window.MAX_TABS;
const RemoteMachine = Window.RemoteMachine;
const deinit = Window.deinit;
const log = Window.log;
const mintTabOpened = Window.mintTabOpened;
const shell_family = Window.shell_family;

/// Record the machine identity this window's remote transport was dialed to
/// (T68). Dupes all strings; call once right after attaching `remote_dialed`.
pub fn setRemoteMachine(self: *Window, machine: RemoteMachine) Allocator.Error!void {
    const alloc = self.app.core_app.alloc;
    self.remote_machine = switch (machine) {
        .tcp => |t| .{ .tcp = .{
            .host = try alloc.dupe(u8, t.host),
            .port = t.port,
        } },
        .relay => |r| relay: {
            const base = try alloc.dupe(u8, r.base);
            errdefer alloc.free(base);
            const device = try alloc.dupe(u8, r.device);
            errdefer alloc.free(device);
            // Duped like the rest: the caller's token is usually an arena
            // string that dies with the dial that produced it (T1276).
            const token = if (r.token) |t| try alloc.dupe(u8, t) else null;
            errdefer if (token) |t| alloc.free(t);
            break :relay .{
                .relay = .{
                    .base = base,
                    .device = device,
                    .token = token,
                    // A name the caller carried (T68's inheritance copies the
                    // parent window's) wins; otherwise ask what we already know.
                    .name = if (r.name) |n| try alloc.dupe(u8, n) else self.resolveRelayName(r.device),
                    // A pin needs a name the caller gave (Mac: `namePinned &&
                    // fallbackName != nil`); a resolved one is never pinned.
                    .name_pinned = r.name_pinned and r.name != null,
                },
            };
        },
    };
    // The name IS the connected pill's label (T610), so the record arriving is
    // a width change. Without this the pill keeps the mark-only width it was
    // measured at by `setRemoteDialed`, which runs first — the same "the two
    // belong together" shape that comment describes, one step further along.
    self.refreshRemotePill();
}

/// The friendly name for relay `device` as far as this window can tell at
/// record time (T1418), owned by the app allocator, or null to fall back to
/// the device id.
///
/// Mac's order: the account's name for the device (here, the remembered
/// directory for the signed-in account — the list the chooser seeds from), then
/// the hostname the agent reported in its HELLO. A window restored at startup
/// or opened from the CLI has never seen a listing, and this is what names it
/// before one lands; `adoptRelayNames` keeps it current afterwards.
pub fn resolveRelayName(self: *const Window, device: []const u8) ?[]const u8 {
    const alloc = self.app.core_app.alloc;
    remembered: {
        const account = relay_signin.signedInEmail(alloc);
        defer if (account) |a| alloc.free(a);
        return machine_cache.loadName(alloc, account orelse "", device) orelse break :remembered;
    }
    // `setRemoteDialed` runs before this, and a dial hands over a connection
    // whose handshake has completed, so the HELLO field is settled.
    const dialed = self.remote_dialed orelse return null;
    const host = dialed.conn().peer_hostname orelse return null;
    if (host.len == 0) return null;
    return alloc.dupe(u8, host) catch null;
}

/// A directory listing landed (T1418): rename every open relay window it names,
/// so the pill, its tooltip and the close confirmation follow a rename on the
/// relay — and a window restored before any listing picks up the name as soon
/// as the launch warm answers.
///
/// A machine the listing does not name, or names with nothing but blanks,
/// keeps whatever it had: a listing is not evidence the old name was wrong.
pub fn adoptRelayNames(app: *App, entries: []const machine_cache.Entry) void {
    const alloc = app.core_app.alloc;
    for (app.windows.items) |win| {
        if (win.remote_machine == null) continue;
        const relay = switch (win.remote_machine.?) {
            .relay => |*r| r,
            .tcp => continue,
        };
        const name = machine_cache.nameFor(entries, relay.device) orelse continue;
        switch (relayRename(relay.name_pinned, relay.name, name)) {
            .keep => continue,
            .pinned => {
                log.info("remote machine name pinned, directory rename skipped device={s} name={s} listed={s}", .{ relay.device, relay.name.?, name });
                continue;
            },
            .rename => {},
        }
        const owned = alloc.dupe(u8, name) catch continue;
        if (relay.name) |old| alloc.free(old);
        relay.name = owned;
        log.info("remote machine renamed from directory device={s} name={s}", .{ relay.device, owned });
        win.refreshRemotePill();
    }
    // T3352: and every RECORDED relay window, open or waiting for the next
    // launch, so a restored window comes back under the machine's current name
    // (Mac `RemoteSessionManifest.updateName`; pinned entries keep theirs).
    for (entries) |e| {
        const name = machine_cache.nameFor(entries, e.id) orelse continue;
        app.relay_manifest.updateName(e.id, name);
    }
    // And every open Activity panel titled by a machine this listing names
    // (T1420) — outside the window loop, because a panel opened before any
    // window learned the name is titled by the device id even when no window
    // needs renaming.
    activity_machines.adoptSourceNames(entries);
}

/// What a listing that names a relay machine `listed` does to a window that
/// calls it `current` (T1736). Pure, so the pin rule is unit-tested without an
/// app: a pinned name is the caller's and a listing never overwrites it (Mac
/// `if !machine.namePinned { machine.name = renamed.name }`); otherwise a
/// differing name is adopted and an equal one is left alone.
pub const RelayRename = enum { keep, pinned, rename };

pub fn relayRename(pinned: bool, current: ?[]const u8, listed: []const u8) RelayRename {
    if (current) |old| {
        if (std.mem.eql(u8, old, listed)) return .keep;
        if (pinned) return .pinned;
    }
    return .rename;
}

/// Remote inheritance for one new tab/split in a REMOTE window (T68, Mac
/// BaseTerminalController.newSplit / §WP4 parity): the synthesized surface
/// overrides (same shared connection, the parent pane's command, the parent
/// pane's cwd) plus the owned cwd string they borrow. The cwd is a bounded
/// agent RPC (GET_CWD); on any failure the new pane simply opens in the
/// agent's default cwd. Freed by the caller after Surface.init consumed the
/// overrides (termio.Remote dupes what it keeps).
pub const RemoteInherit = struct {
    overrides: Surface.Overrides,
    cwd: ?[]const u8,
    /// Backs `overrides.remote.shell` when it came from the per-host defaults
    /// store (T174). Owned like `cwd` — and heap-owned rather than an inline
    /// buffer BECAUSE this struct is returned by value: a pointer into its own
    /// bytes would dangle the moment it was copied out.
    shell: ?[]u8 = null,

    /// Tight bound for the on-demand cwd RPC (Mac remoteCwdQueryTimeoutMs).
    /// A healthy agent replies in single-digit ms; the bound caps how long a
    /// wedged agent can hold the GUI thread (the same synchronous-GUI-dial
    /// trade the ≤10s remote open already makes on win32).
    const cwd_timeout_ns: u64 = 1500 * std.time.ns_per_ms;

    pub fn deinit(self: *RemoteInherit, alloc: Allocator) void {
        if (self.cwd) |c| alloc.free(c);
        if (self.shell) |s| alloc.free(s);
        self.* = undefined;
    }
};

/// The cwd a new agent/remote pane should inherit from `parent`: that pane's
/// LIVE working directory, asked of the agent that owns its session (GET_CWD,
/// bounded by `RemoteInherit.cwd_timeout_ns`). Null when the parent runs no
/// agent session or the query fails — the caller then opens in the agent's
/// default cwd, which is the pre-existing behavior.
///
/// One resolution site on purpose (T515). The other answer to "where does a new
/// pane start" is the CORE's inheritance, and that one is app-GLOBAL —
/// `apprt/surface.zig` `newConfig` reads `app.focusedSurface` — so it answers
/// with whatever pane last had focus anywhere, or with the shell's home when
/// the app is in the background. A split must open where ITS parent is, so
/// every path that builds a `.remote` override resolves the cwd here rather
/// than leaving it null and hoping the focused surface happens to be the right
/// pane.
///
/// A LOCAL session-persistence pane answers without the round trip (T3135, Mac
/// e76f7d380): its shell runs on this box, so the process read of its cwd, or
/// its own OSC 7 report, is already the answer, and the GET_CWD it replaces
/// cost a blocking agent hop on the GUI thread for every tab and split. The
/// agent is asked only when neither is known, and always for a pane on another
/// machine. The rule is `inherit_cwd.choose`.
///
/// The returned slice is owned by `alloc` (the connection's own copy is freed
/// here), so a caller may hand it an arena and forget about it.
pub fn inheritedCwd(
    alloc: Allocator,
    conn: *remote_connection.Connection,
    parent: *Surface,
) ?[]const u8 {
    const sid = parent.core_surface.remoteSessionId() orelse return null;
    var timer = std.time.Timer.start() catch null;

    const local = parent.remote_is_local_agent;
    const live: ?[]u8 = if (local) parent.livePwd(alloc) else null;
    const reported: ?[]const u8 = if (local and live == null and parent.pwd_reported)
        (parent.core_surface.pwd(alloc) catch null)
    else
        null;
    const source = inherit_cwd.choose(.{
        .local_agent = local,
        .live = if (live) |l| l.len > 0 else false,
        .reported = if (reported) |r| r.len > 0 else false,
    });
    const cwd: ?[]const u8 = switch (source) {
        .live => live,
        .reported => reported,
        .agent => agent: {
            if (live) |l| alloc.free(l);
            if (reported) |r| alloc.free(r);
            const owned = conn.queryCwdTimeout(sid, RemoteInherit.cwd_timeout_ns) catch |err| {
                log.debug("remote inherit: cwd query failed err={}", .{err});
                break :agent null;
            };
            defer conn.alloc.free(owned);
            break :agent alloc.dupe(u8, owned) catch null;
        },
    };
    // One line per tab/split, so a harness can tell which answer was used and
    // what it cost (the before/after number on T3135).
    const us: u64 = if (timer) |*t| t.read() / std.time.ns_per_us else 0;
    log.info("inherit cwd: source={s} local_agent={} us={d} found={}", .{
        @tagName(source), local, us, cwd != null,
    });
    return cwd;
}

/// Build the T68 remote-inheriting overrides for the NEXT surface in this
/// window, or null if this window is local. `parent` is the pane the new
/// frame conceptually splits from (the active surface for tabs); null skips
/// command/cwd inheritance and opens the agent's default shell in its
/// default cwd.
pub fn buildRemoteInherit(self: *Window, parent: ?*Surface) ?RemoteInherit {
    // Two flavors ride the same inheritance seam: a cross-machine
    // `remote_dialed` transport (T68), or the LOCAL session-persistence agent
    // (T89d, `local_agent = true`). They are mutually exclusive.
    const conn: *remote_connection.Connection, const is_local_agent: bool =
        if (self.remote_dialed) |dialed|
            .{ dialed.conn(), false }
        else if (self.local_agent_conn) |c|
            .{ c, true }
        else
            return null;

    var command: ?[]const u8 = null;
    var cwd: ?[]const u8 = null;
    if (parent) |p| {
        // Command inheritance is for GENUINE remote machines ONLY (T148, the
        // Mac's cdb689025). There, re-running the parent's command on a new
        // tab/split is the intended §WP4 behavior. It must NOT apply to the
        // LOCAL session-persistence agent: every local window/tab/split rides
        // it (default-on), so inheriting the parent's explicit `--command`
        // would make a split of a `--command=…` window RE-RUN that command
        // instead of opening a plain shell — `-e`/`--command` is one-shot for
        // the surface it was given (upstream semantics). The cwd inheritance
        // below stays for both flavors: a local split still opens where its
        // parent is.
        if (!is_local_agent) command = p.core_surface.remoteCommand();
        cwd = inheritedCwd(self.app.core_app.alloc, conn, p);
        // T3754: on THIS machine a folder crosses only within its shell
        // family. The new pane runs the default shell; a WSL parent's folder
        // (a Linux report, or the Windows folder wsl.exe started in) means
        // nothing to it, and a WSL default shell takes its folder from its
        // own `--cd`, never the process cwd. A cross-machine pane's folder is
        // that machine's business and is left alone.
        if (is_local_agent and cwd != null) {
            const c = cwd.?;
            const keep = p.shell_family == .windows and
                Surface.defaultFamily(self.app) == .windows and
                shell_family.isWindowsPath(c);
            if (!keep) {
                log.info("inherit cwd: dropped across shell families parent={s}", .{@tagName(p.shell_family)});
                self.app.core_app.alloc.free(c);
                cwd = null;
            }
        }
    }

    // T174: a tab/split OPENs a fresh session on the same machine, so the
    // per-host default SHELL applies — but NOT the default cwd, which would
    // yank the new pane away from where its parent is (Mac
    // `BaseTerminalController.newSplit` / `TerminalController`: shell only, the
    // cwd inherits above). Cross-machine windows only: the local
    // session-persistence agent is this machine, not a "host" with defaults.
    var shell: ?[]u8 = null;
    if (!is_local_agent) {
        if (self.remote_machine) |machine| {
            const alloc = self.app.core_app.alloc;
            var defaults: host_defaults.Resolved = .{};
            host_defaults.lookup(alloc, machine.hostDefaultsKey(), &defaults);
            if (defaults.shell()) |s| shell = alloc.dupe(u8, s) catch null;
        }
    }

    return .{
        .overrides = .{ .remote = .{
            .connection = conn,
            .working_directory = cwd,
            .shell = shell,
            .command = command,
            .local_agent = is_local_agent,
        } },
        .cwd = cwd,
        .shell = shell,
    };
}

/// Add a new tab surface to this window. The surface is created,
/// initialized, and inserted at the position dictated by config.
pub fn addTab(self: *Window) !*Surface {
    if (@import("../../renderer/gl_robust.zig").recovering()) return error.GraphicsDeviceRecovering;
    if (self.closing) return error.WindowClosing;
    if (self.tab_count >= MAX_TABS) return error.TooManyTabs;
    self.cancelTabRename();

    const alloc = self.app.core_app.alloc;

    // T68: a plain new tab in a remote window opens a fresh session on the
    // SAME machine/connection, inheriting the active pane's command + cwd
    // (Mac parity). IPC-provided overrides (the pending baton) win.
    var inherit: ?RemoteInherit = null;
    defer if (inherit) |*i| i.deinit(alloc);
    if (self.pending_surface_overrides == null) {
        const parent: ?*Surface = if (self.tab_count > 0)
            self.tab_active_pane[self.active_tab].surface()
        else
            null;
        inherit = self.buildRemoteInherit(parent);
        if (inherit) |*i| self.pending_surface_overrides = &i.overrides;
    }
    // Surface.init consumes the baton; clear it on every exit path so a
    // failed init can never leave a dangling pointer to our stack.
    defer if (inherit != null) {
        self.pending_surface_overrides = null;
    };

    const surface = try alloc.create(Surface);
    // T2999: a failed init frees the allocation, as the sibling callers do.
    surface.init(self.app, self, .tab) catch |err| {
        alloc.destroy(surface);
        return err;
    };
    // After surface.init succeeds, wrap it as a pane and create the SplitTree,
    // which takes ownership via ref(). If either fails, clean up by hand.
    const pane = PaneView.createTerminal(alloc, surface) catch |err| {
        surface.deinit();
        alloc.destroy(surface);
        return err;
    };
    const tree = SplitTree(PaneView).init(alloc, pane) catch |err| {
        pane.destroyUnowned(alloc);
        return err;
    };

    self.insertPaneAsTab(pane, tree);

    // T1693: this window opened without the agent because the agent failed to
    // start, and nothing else on screen would say so. Once, on the first
    // terminal pane, and never over a banner something else already put there
    // (an IPC `--banner`, a restored one): theirs is the more specific sentence.
    if (self.pending_persistence_notice) |notice| {
        self.pending_persistence_notice = null;
        if (surface.banner_text == null) surface.setPaneBanner(notice);
    }
    return surface;
}

/// Add a new tab whose single pane is a VIEWER showing `location` (T374,
/// `+new-window --view`). Mirrors `addTab` exactly — same guards, same
/// insertion, same focus — with a viewer leaf in place of a terminal one.
///
/// Returns the LEAF, not the `ViewerPane`, because that is what a caller
/// actually does something with: register it under an IPC name, focus it, find
/// it in the tree. (`addTab` returns its `*Surface` for the opposite reason —
/// its callers tint and configure the terminal, and `Surface.pane_view` gets
/// them back to the leaf.)
pub fn addViewerTab(self: *Window, open: ViewerPane.Open) !*PaneView {
    if (self.closing) return error.WindowClosing;
    if (self.tab_count >= MAX_TABS) return error.TooManyTabs;
    self.cancelTabRename();

    const alloc = self.app.core_app.alloc;

    // Cleanup hands off in one direction, exactly as it does for a terminal:
    // once the tree owns the pane, ITS deinit is the only thing that frees the
    // viewer underneath.
    const viewer = try self.createViewerPane(open);
    const pane = PaneView.createViewer(alloc, viewer) catch |err| {
        viewer.deinit(alloc);
        alloc.destroy(viewer);
        return err;
    };
    const tree = SplitTree(PaneView).init(alloc, pane) catch |err| {
        pane.destroyUnowned(alloc);
        return err;
    };

    self.insertPaneAsTab(pane, tree);
    return pane;
}

/// Build a viewer pane parented to this window, point it at `location`, and
/// start its web view. The host window is born at the surface rect, which is
/// only somewhere to BE — the layout pass moves it to its real slot as soon as
/// the tab is up.
pub fn createViewerPane(self: *Window, open: ViewerPane.Open) !*ViewerPane {
    const alloc = self.app.core_app.alloc;
    // A parked workspace (T3191) creates its panes under the park host.
    const hwnd = self.hwnd orelse self.app.parkHost() orelse return error.WindowClosing;
    const viewer = try ViewerPane.create(alloc, self);
    // T591: before the host window, the navigation and `start` — a restored
    // viewer must never be observable under the id `create` just generated.
    viewer.adoptPaneId(open.pane_id);
    errdefer {
        viewer.deinit(alloc);
        alloc.destroy(viewer);
    }
    // The pane's clicked-markdown-link trampoline (T392). Installed here
    // rather than called by the pane, so ViewerPane never references the
    // split machinery at comptime — see the field's own doc for why that
    // matters.
    viewer.open_link_split = &openViewerSplitFromLink;
    viewer.viewer_chord = &viewerChordFromViewer;
    viewer.open_popup_window = &openPopupWindowFromViewer;
    viewer.close_from_page = &closeViewerPaneFromPage;
    // Before the host window, whose creation reads the scale (T3218).
    viewer.parked_scale = &viewerParkedScale;
    // Taken BEFORE the first fallible step below (T163), so every failure from
    // here on unwinds through the `errdefer` above — and `ViewerPane.deinit`
    // releasing the pane's reference is what answers the opening script. A
    // transfer done later would leave a window of failures that drop the
    // request on the floor and hang the page.
    if (open.popup) |req| {
        req.retain();
        viewer.popup = req;
    }
    try viewer.createHostWindow(self.app.hinstance, hwnd, self.surfaceRect());
    // A translucent-capable window composes by per-pixel alpha, and the
    // viewer's chrome is GDI, which writes alpha 0 (T1787).
    if (self.gdiChildrenLayered()) viewer.composeOpaque();
    // Before `start`, so the location is already recorded when the controller
    // arrives and `adoptController` replays it. A viewer that is told where to
    // go only after its browser process is up would race its own creation.
    try viewer.navigate(alloc, open.location);
    // After `navigate`: a restore's recorded home has to land ON TOP of the
    // home that navigation seeds from the location, not under it.
    viewer.applyOpenMetadata(alloc, open);
    // T3036 (PA-V04): not `start`. A pane built into what becomes a background
    // tab - every restored tab but the last - would pay a renderer process and
    // a full page load nobody sees; this one starts when it is first shown.
    viewer.startWhenShown(alloc, &self.app.webview2_host);
    return viewer;
}

/// A viewer pane's clicked markdown link opens as a split to its RIGHT
/// (T392, Mac `openViewerSplit`). This is the target of
/// `ViewerPane.open_link_split`; the signature carries the pane's leaf and
/// its origin directory because those are the two things the pane knows that
/// the split needs.
/// A viewer pane's accelerator chord is routed and performed (T394, T1803).
/// This is the target of `ViewerPane.viewer_chord`; the indirection
/// keeps the renderer world out of ViewerPane's unit-test binary, same as
/// `openViewerSplitFromLink` above.
pub fn viewerChordFromViewer(pv: *PaneView, event: input.KeyEvent, perform: bool) bool {
    return pv.parentWindow().viewerChord(pv, event, perform);
}

/// A viewer pane's `window.open()` becomes its own ghoztty window (T163, Mac's
/// `createWebViewWith` → `TerminalController.newWindow`). The target of
/// `ViewerPane.open_popup_window`, and the indirection is the same one
/// `openViewerSplitFromLink` documents.
///
/// The window's ONE pane carries the parked request; it answers the runtime
/// when its own controller arrives. A failure here is not silent — the request
/// is still released on the way out (the caller's `defer`), which turns the
/// script's `window.open()` into a null return rather than a permanent wait.
pub fn openPopupWindowFromViewer(v: *ViewerPane, open: ViewerPane.PopupOpen) void {
    const window = v.parent_window;
    _ = window.app.createWindow(.{
        .viewer_open = .{
            .location = open.location,
            .origin_directory = open.origin_directory,
            .popup = open.req,
        },
        .initial_size = open.size,
    }) catch |err| {
        log.warn("popup window from viewer failed err={}", .{err});
        return;
    };
}

/// A viewer pane's page called `window.close()` (T163, Mac's
/// `webViewDidClose`). Routed through the same binding action a close chord
/// performs, so an adopted popup closing itself and a user closing it are one
/// path: for the single-pane popup window that is the whole window, and if the
/// user has since split it, only the popup pane goes. A viewer owns no process,
/// so nothing is confirmed.
pub fn closeViewerPaneFromPage(v: *ViewerPane) void {
    const pv = v.pane_view orelse return;
    _ = v.parent_window.performViewerBindingAction(pv, .{ .close_surface = {} });
}

/// The scale a viewer's workspace is laid out at while it is parked, or null
/// while it has a window (T3218): the viewer-side half of what
/// `window_broadcast.initialScale` / `adoptDpi` answer for terminals (T3203).
/// Read through `parent_window` at call time, so a pane moved between
/// workspaces, and a workspace shown or parked, needs nobody to update it.
pub fn viewerParkedScale(v: *ViewerPane) ?f32 {
    const w = v.parent_window;
    if (w.hwnd != null or w.scale <= 0) return null;
    return w.scale;
}

/// The split is a SIDE PANE (T3748; Mac `newViewerSplit`, which never moves
/// focus): the pane the link was clicked in keeps the caret and stays the
/// tab's active pane, and the new pane is featured so it comes on show even
/// in a full row - the same background road an agent's `+split` takes.
pub fn openViewerSplitFromLink(pv: *PaneView, location: []const u8, origin: ?[]const u8) void {
    const window = pv.parentWindow();
    window.split_background = true;
    defer window.split_background = false;
    _ = window.newViewerSplitAt(pv, .right, 0.5, .{
        .location = location,
        .origin_directory = origin,
    }) catch |err| {
        log.warn("viewer split from link failed err={}", .{err});
        return;
    };
}

/// Shared tail of `addTab`/`addViewerTab`: place a ready single-leaf tree at
/// the configured position and bring the tab up.
///
/// Takes ownership of `tree` and cannot fail. That is the point of the split —
/// every fallible step happens before it, so each constructor owns its own
/// cleanup and there is exactly one copy of the tab bookkeeping.
pub fn insertPaneAsTab(self: *Window, pane: *PaneView, tree: SplitTree(PaneView)) void {
    // Determine insert position based on config.
    const pos: usize = switch (self.app.config.@"window-new-tab-position") {
        .current => if (self.tab_count > 0) self.active_tab + 1 else 0,
        .end => self.tab_count,
    };
    self.insertPaneAsTabAt(pane, tree, pos);
}

/// The first show of a window opened in the BACKGROUND (T1797): visible,
/// never activated, and placed directly behind Ghoztty's frontmost window
/// rather than at the top of the z-order, where a no-activate show still lands
/// - over whatever app the user is in. `background_zorder.place` is the rule;
/// this only describes the live z-order to it.
///
/// The frame is the one a focused window gets (T1966, the win32 half of main
/// ec6c793d7): size and cascade position are decided at `CreateWindowExW`,
/// before either show path runs, so only the MAXIMIZED half of the placement
/// memory needs this path's own handling. Windows has no show command that
/// maximizes without activating (`SW_SHOWMAXIMIZED` is the only maximize
/// spelling, and it activates), so `maximizeHidden` maximizes by style and the
/// window is shown "in its current state" with `SW_SHOWNA`. Until T1966 the
/// maximized state was simply dropped here, and a user who works maximized got
/// every script-opened window at its restored size.
pub fn showInBackground(self: *Window, h: w32.HWND) void {
    const restore_down: ?w32.WINDOWPLACEMENT = if (self.start_maximized) self.maximizeHidden(h) else null;
    const maximized = restore_down != null;
    _ = w32.ShowWindow(h, if (maximized) w32.SW_SHOWNA else w32.SW_SHOWNOACTIVATE);
    if (restore_down) |placement| {
        // The maximize move overwrote the restore-down rect with the maximized
        // one (measured: restoring then went nowhere). Hand back the created
        // frame, still without activating.
        var wp = placement;
        wp.flags = 0;
        wp.showCmd = w32.SW_SHOWNA;
        _ = w32.SetWindowPlacement(h, &wp);
    }

    const cap = 512;
    var entries: [cap]background_zorder.Entry = undefined;
    var hwnds: [cap]w32.HWND = undefined;
    var n: usize = 0;
    // foreground-audit: this asks which window of ANY process the user is in,
    // so the new one can sit behind it - not "is one of our windows active",
    // which is window_active's question. Off the input desktop there is no
    // foreground window, and the rule's ours-first branch is the answer.
    const fg = w32.GetForegroundWindow();
    var cur = w32.GetWindow(h, w32.GW_HWNDFIRST);
    while (cur) |c| : (cur = w32.GetWindow(c, w32.GW_HWNDNEXT)) {
        if (n == cap) break;
        if (c == h or w32.IsWindowVisible(c) == 0) continue;
        var ours = false;
        for (self.app.windows.items) |w| {
            if (w != self and w.hwnd == c) ours = true;
        }
        const ex = w32.GetWindowLongW(c, w32.GWL_EXSTYLE);
        entries[n] = .{ .ours = ours, .topmost = ex & w32.WS_EX_TOPMOST != 0, .foreground = fg == c };
        hwnds[n] = c;
        n += 1;
    }

    const after: ?w32.HWND = switch (background_zorder.place(entries[0..n])) {
        .after => |i| hwnds[i],
        .top => null, // HWND_TOP
    };
    _ = w32.SetWindowPos(
        h,
        after,
        0,
        0,
        0,
        0,
        w32.SWP_NOMOVE | w32.SWP_NOSIZE | w32.SWP_NOACTIVATE | w32.SWP_NOOWNERZORDER,
    );
    log.info("window opened in the background (T1797): placed behind {?} maximized={}", .{ after, maximized });
}

/// Maximize a window that has not been shown yet, without activating it
/// (T1966): set `WS_MAXIMIZE` and move it to the maximized rect of the monitor
/// it was created on. Answers the placement from BEFORE the move - its
/// `rcNormalPosition` is the created (remembered) frame, which the move
/// overwrites and the caller puts back once the window is shown. Null when the
/// monitor or the placement cannot be read; the caller then opens it restored.
pub fn maximizeHidden(self: *Window, h: w32.HWND) ?w32.WINDOWPLACEMENT {
    var before: w32.WINDOWPLACEMENT = undefined;
    before.length = @sizeOf(w32.WINDOWPLACEMENT);
    if (w32.GetWindowPlacement(h, &before) == 0) return null;
    const mon = w32.MonitorFromWindow(h, w32.MONITOR_DEFAULTTONEAREST);
    var mi: w32.MONITORINFO = undefined;
    mi.cbSize = @sizeOf(w32.MONITORINFO);
    if (w32.GetMonitorInfoW(mon, &mi) == 0) return null;
    const dpi = w32.GetDpiForWindow(h);
    const pad = w32.GetSystemMetricsForDpi(w32.SM_CXPADDEDBORDER, dpi);
    const r = window_placement.maximizedFrame(
        .{
            .x = mi.rcWork.left,
            .y = mi.rcWork.top,
            .w = mi.rcWork.right - mi.rcWork.left,
            .h = mi.rcWork.bottom - mi.rcWork.top,
        },
        w32.GetSystemMetricsForDpi(w32.SM_CXSIZEFRAME, dpi) + pad,
        w32.GetSystemMetricsForDpi(w32.SM_CYSIZEFRAME, dpi) + pad,
    ) orelse return null;
    const style = w32.GetWindowLongW(h, w32.GWL_STYLE);
    _ = w32.SetWindowLongW(h, w32.GWL_STYLE, style | w32.WS_MAXIMIZE);
    // The rect is exact for the monitor it is on: keep it through any
    // WM_DPICHANGED the move provokes (the same guard a restore uses).
    self.placing_exact_frame = true;
    defer self.placing_exact_frame = false;
    _ = w32.SetWindowPos(
        h,
        null,
        r.x,
        r.y,
        r.w,
        r.h,
        w32.SWP_NOZORDER | w32.SWP_NOACTIVATE | w32.SWP_FRAMECHANGED,
    );
    return before;
}

/// The same, at an index the CALLER chose rather than the one the config
/// implies: a pane dropped on the tab strip becomes a tab exactly where it was
/// dropped (T1537), which is a position the user pointed at and not a policy.
pub fn insertPaneAsTabAt(
    self: *Window,
    pane: *PaneView,
    tree: SplitTree(PaneView),
    at: usize,
) void {
    const pos: usize = @min(at, self.tab_count);

    // Shift elements right to make room at pos.
    var i: usize = self.tab_count;
    while (i > pos) : (i -= 1) {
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
    self.tab_trees[pos] = tree;
    self.tab_active_pane[pos] = pane;
    // A fresh slot gets a fresh identity (T1048). A restore overwrites it with
    // the recorded one right after, via `adoptTabUuid`.
    _ = pane_id.generate(&self.tab_uuid[pos]);
    self.tab_opened[pos] = mintTabOpened();
    self.tab_title_pinned[pos] = false;
    self.tab_colors[pos] = .none;
    self.tab_hero_active[pos] = false;
    self.tab_hero_index[pos] = 0;
    self.tab_hero_ratio[pos] = hero_math.RATIO_DEFAULT;
    self.tab_hero_resized[pos] = false;
    self.tab_hero_width[pos] = hero_math.WIDTH_DEFAULT;
    self.tab_hero_scroll[pos] = 0;
    // The shift moved the ACTIVE tab along with everything else at or after
    // `pos`, so the index naming it has to move too (T1537). `insertPaneAsTab`
    // never noticed, because its two configured positions are both strictly
    // after the active tab; a pane dropped on the strip can land anywhere,
    // and at index 0 the stale index named the NEW tab — so the tab that was
    // on screen was never hidden and its panes stayed painted over the one
    // that replaced them.
    if (self.tab_count > 0 and pos <= self.active_tab) self.active_tab += 1;
    self.tab_count += 1;

    // Set default title.
    const default_title = std.unicode.utf8ToUtf16LeStringLiteral("Ghoztty");
    @memcpy(self.tab_titles[pos][0..default_title.len], default_title);
    self.tab_title_lens[pos] = @intCast(default_title.len);
    // ...then let a pane that ALREADY has a name overwrite it (T383). A viewer
    // is named the moment it is pointed at a location, which is before the tree
    // or this tab exists — so its `setTitle` had no leaf to notify and the
    // default would otherwise stand for the pane's whole life. A terminal has
    // no title yet here, so this is a no-op on that path and the shell's first
    // OSC still drives it.
    self.refreshTabTitle(pos);

    if (self.tab_count == 1) {
        // First tab — show the parent window now that the pane is ready.
        // Quick terminal windows are shown by QuickTerminal.animateIn() instead.
        if (!self.is_quick_terminal) {
            if (self.hwnd) |h| {
                if (self.ghost) {
                    _ = w32.ShowWindow(h, w32.SW_SHOWNOACTIVATE);
                    _ = w32.SetWindowPos(h, @ptrFromInt(1), 0, 0, 0, 0, w32.SWP_NOMOVE | w32.SWP_NOSIZE | w32.SWP_NOACTIVATE); // HWND_BOTTOM
                } else if (self.background_first_show) {
                    self.showInBackground(h);
                } else {
                    // T85: first show honors the remembered/config maximized
                    // state. The pre-show size (remembered or initial_size)
                    // remains the restored size underneath.
                    _ = w32.ShowWindow(
                        h,
                        if (self.start_maximized) w32.SW_MAXIMIZE else w32.SW_SHOW,
                    );
                }
                _ = w32.UpdateWindow(h);
            }
        }
        self.active_tab = pos;
        self.updateWindowTitle();
        // Set keyboard focus to the child pane so it receives input. Not for a
        // background window (T1797): SetFocus on a child of an inactive
        // top-level ACTIVATES that top-level, which is the very raise the
        // background show avoided. The frame's WM_SETFOCUS hands focus to the
        // active pane whenever the user does activate it.
        if (!self.is_quick_terminal and !self.background_first_show) {
            if (pane.hwnd()) |h| App.deferSetFocus(h); // T48: defer out of WndProc
        }
        self.background_first_show = false;
    } else {
        self.selectTabIndex(pos);
    }
    self.updateTabBarVisibility();
    self.app.markLayoutDirty(); // T89f: tab added → re-persist the layout
}

/// What a replacement tab root should BE. The two arms mirror the two ways a
/// tab's first pane comes into existence at all (`addTab` / `addViewerTab`), so
/// a rebuild reproduces the KIND the manifest recorded instead of turning every
/// tab into a terminal (T90h).
pub const RootSpec = union(PaneView.Kind) {
    terminal: *Surface.Overrides,
    viewer: ViewerPane.Open,
};

/// Build one detached pane from a `RootSpec`: a fresh leaf that belongs to this
/// window but is not in any tree yet, so the caller still owns it (release with
/// `destroyUnowned` if the insert fails). Shared by the two rebuild entry points
/// below, which differ only in WHERE the pane goes.
pub fn buildPane(self: *Window, spec: RootSpec) !*PaneView {
    const alloc = self.app.core_app.alloc;
    return switch (spec) {
        .terminal => |overrides| term: {
            self.pending_surface_overrides = overrides;
            defer self.pending_surface_overrides = null;

            const surface = try alloc.create(Surface);
            surface.init(self.app, self, .tab) catch |err| {
                alloc.destroy(surface);
                return err;
            };
            break :term PaneView.createTerminal(alloc, surface) catch |err| {
                surface.deinit();
                alloc.destroy(surface);
                return err;
            };
        },
        .viewer => |open| view: {
            const viewer = try self.createViewerPane(open);
            break :view PaneView.createViewer(alloc, viewer) catch |err| {
                viewer.deinit(alloc);
                alloc.destroy(viewer);
                return err;
            };
        },
    };
}

test "T1736: a caller-pinned relay name survives a directory listing; an unpinned one follows it" {
    // Unpinned (T1418): a listing that names the machine differently renames
    // the window, and the same name is left alone.
    try std.testing.expectEqual(RelayRename.rename, relayRename(false, "Old Box", "New Box"));
    try std.testing.expectEqual(RelayRename.keep, relayRename(false, "Same", "Same"));
    try std.testing.expectEqual(RelayRename.rename, relayRename(false, null, "Named"));

    // Pinned (`+new-remote-window --name=X`): the listing is reported, never
    // adopted. An equal listing is still a plain keep, not a skipped rename.
    try std.testing.expectEqual(RelayRename.pinned, relayRename(true, "build-box", "MaximusHome"));
    try std.testing.expectEqual(RelayRename.keep, relayRename(true, "build-box", "build-box"));
}
