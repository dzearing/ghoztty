//! The GTK frontend's IPC verb handlers (T3335, Linux L6), plugged into the
//! shared dispatcher in `apprt/ipc/server.zig` exactly as win32's are. The
//! dispatcher refuses to compile a frontend that misses a verb, so every verb
//! has a handler here even before its body exists.
//!
//! Served now: `+list` (windows, tabs, the split tree, each pane's stable id,
//! name, title, cwd, shell pid and tty, plus the serving build so a caller can
//! see WHICH app answered), `+version`, `+send-keys` / `+read` (T3336),
//! `+new-window` / `+split` / `+rename` over a pane-name registry (T3370),
//! `+close` plus the `focus` action (T3367), `+rearrange` (T3368), and
//! `--view` viewer panes on `+new-window` / `+split` (T3411): a viewer is a
//! `Surface` showing a web view instead of a terminal, listed as `type:
//! viewer` with its `url`, and refused by the terminal verbs. `handoff-quit`
//! (T3595) quits for a launch of another build. `+new-remote-window`
//! (T3597) opens a window whose panes a remote `ghoztty-agent` hosts.
//! Every other verb answers a plain "not served by the Linux app yet" error
//! naming the task that brings it, so a script learns the gap instead of
//! hanging or guessing.
//!
//! ## Names (T3370)
//!
//! Win32's rules, from `apprt/ipc/target_lookup.zig` (T2250): a window name is
//! global and unique (`+new-window --target`, else a minted `window-N`); a
//! pane name (`--name`) belongs to the window the pane is in, and a lookup
//! starts in the CALLER's window (`request.caller_pane`). The names live on
//! the GTK objects themselves (`Window.ipcName`, `Surface.ipcName`) and every
//! lookup walks the live windows, so a closed pane can never be reached
//! through a stale name - the job win32's `IpcRegistry.forget` does by hand.
//!
//! Runs on the GTK main thread (`IpcServer` marshals every request there).
//! Replies are allocated with `std.heap.c_allocator`, which the transport
//! frees.
const std = @import("std");
const Allocator = std.mem.Allocator;
const adw = @import("adw");
const glib = @import("glib");
const gdk = @import("gdk");
const gio = @import("gio");
const gobject = @import("gobject");
const gtk = @import("gtk");

const apprt = @import("../../apprt.zig");
const renderer = @import("../../renderer.zig");
const CoreSurface = @import("../../Surface.zig");
const build_config = @import("../../build_config.zig");
const configpkg = @import("../../config.zig");
const input = @import("../../input.zig");
const server = apprt.ipc.server;
const List = apprt.ipc.List;
const Request = server.Request;
const verbs = apprt.ipc.verbs;
const verb_args = apprt.ipc.args;
const target_lookup = @import("../ipc/target_lookup.zig");
const viewer_scheme = @import("viewer_scheme.zig");
const capture_seam = @import("capture_seam.zig");
const pane_snapshot = @import("pane_snapshot.zig");
const wk = @import("webkit.zig");
const settings_pages = @import("../win32/settings_pages.zig");
const settings_controls = @import("../win32/settings_controls.zig");
const PaneDrag = @import("PaneDrag.zig");
const url_scheme = @import("../ipc/url_scheme.zig");
const url_activation = @import("url_activation.zig");
const gtk_url_scheme = @import("url_scheme.zig");
const terminal_osc = @import("../../terminal/osc.zig").Command;
const color_math = @import("../win32/color_math.zig");
const pane_style = @import("pane_style.zig");

const Application = @import("class/application.zig").Application;
const Window = @import("class/window.zig").Window;
const pane_drop = @import("../win32/pane_drop.zig");
const PaneDragGhost = @import("PaneDragGhost.zig");
const PaneSidebar = @import("PaneSidebar.zig");
const Workspaces = @import("Workspaces.zig");
const BannerEditor = @import("BannerEditor.zig");
const pane_banner_rules = @import("pane_banner_rules.zig");
const viewer_links = @import("viewer_links.zig");
const Tab = @import("class/tab.zig").Tab;
const pane_sidebar_all = @import("pane_sidebar_all.zig");
const Surface = @import("class/surface.zig").Surface;
const SplitTree = @import("class/split_tree.zig").SplitTree;
const ext = @import("ext.zig");
const CloseUndo = @import("CloseUndo.zig");
const ipc_stash = @import("ipc_stash.zig");
const ipc_remote_window = @import("ipc_remote_window.zig");
const RemoteLink = @import("RemoteLink.zig");
const IpcServer = @import("IpcServer.zig");
const pane_stash = @import("../win32/pane_stash.zig");

const log = std.log.scoped(.gtk_ipc);

pub const Context = *Application;
pub const log_scope = .gtk_ipc;

const c_alloc = std.heap.c_allocator;

/// The `IpcServer.Handler` this frontend hands the transport.
pub fn serve(ctx: *anyopaque, request: []const u8) ?[]u8 {
    const app: *Application = @ptrCast(@alignCast(ctx));
    return server.dispatch(@This(), app, c_alloc, request) catch null;
}

// ---------------------------------------------------------------------------
// Caller scope: pane names belong to their window (T2250), so a request's
// lookups start in the window of the pane it was run from. Everything here
// runs on the one GTK main thread, so a file-level slot is the whole state.

pub const CallerScope = ?*Window;

var caller_window: ?*Window = null;

pub fn enterCallerScope(app: Context, caller_pane: ?[]const u8) CallerScope {
    const outer = caller_window;
    caller_window = callerWindow(app, caller_pane);
    return outer;
}

pub fn leaveCallerScope(_: Context, outer: CallerScope) void {
    caller_window = outer;
}

fn callerWindow(app: Context, caller_pane: ?[]const u8) ?*Window {
    const id = server.nonEmpty(caller_pane orelse return null) orelse return null;
    var it = paneIterator(app);
    while (it.next()) |p| {
        if (std.mem.eql(u8, p.surface.paneId(), id)) return p.window;
    }
    return null;
}

// ---------------------------------------------------------------------------
// Verbs that are not served yet.

fn notYet(comptime verb: server.Verb, comptime task: []const u8) Allocator.Error!?[]u8 {
    return try server.errorResponse(
        c_alloc,
        "+{s} is not served by the Linux app yet ({s})",
        .{ verb.action(), task },
    );
}

/// `+new-remote-window` (T3597): win32's validation and dial over the GTK
/// window model, in `ipc_remote_window.zig`. The dial runs off this thread
/// (`takeDeferred`).
pub fn handleNewRemoteWindow(app: Context, request: Request) Allocator.Error!?[]u8 {
    return ipc_remote_window.handle(app, request);
}

/// `IpcServer.TakeDeferred`: work a handler left to finish off the GTK
/// thread - today only `+new-remote-window`'s dial.
pub fn takeDeferred(ctx: *anyopaque) ?IpcServer.Deferred {
    return ipc_remote_window.takeDeferred(ctx);
}

/// `--from-focused` (T68): on a window riding a remote machine, the new
/// window re-dials that machine (`ipc_remote_window.fromFocused`); null for a
/// local (or no) front window, which opens a plain local window.
pub fn newWindowFromFocused(app: Context, arena: Allocator, args: verb_args.VerbArgs) Allocator.Error!?[]u8 {
    const front = frontWindow(app) orelse return null;
    const link = remoteLinkOf(front) orelse return null;
    // Inherit the active pane's command and its REMOTE cwd (a bounded query
    // on the parent's own connection), unless the flags name their own.
    const inherited: ipc_remote_window.Inherited = if (front.getActiveSurface()) |s|
        try ipc_remote_window.inheritFrom(arena, s, link, server.nonEmpty(args.working_directory) == null)
    else
        .{};
    return try ipc_remote_window.fromFocused(app, arena, link, inherited, args);
}

/// The remote machine link `window`'s panes ride (T3597), or null for a
/// local window: the first terminal pane in it that rides one.
pub fn remoteLinkOf(window: *Window) ?*RemoteLink.Link {
    const tab_view = window.getTabView();
    const pages: usize = @intCast(@max(tab_view.getNPages(), 0));
    for (0..pages) |i| {
        const page = tab_view.getNthPage(@intCast(i));
        const tab = gobject.ext.cast(Tab, page.getChild()) orelse continue;
        const tree = tab.getSplitTree().getTree() orelse continue;
        var it = tree.iterator();
        while (it.next()) |entry| if (entry.view.remoteLink()) |l| return l;
    }
    return null;
}

/// `+stash` / `+restore` (T3596): win32's bodies over the GTK split tree,
/// in `ipc_stash.zig`.
pub fn handleStash(app: Context, request: Request) Allocator.Error!?[]u8 {
    return ipc_stash.stashOrRestore(app, request, false);
}
pub fn handleRestore(app: Context, request: Request) Allocator.Error!?[]u8 {
    return ipc_stash.stashOrRestore(app, request, true);
}

// ---------------------------------------------------------------------------
// DEBUG-ONLY test seams: not CLI verbs, compiled out of a release build, where
// the action falls through to `unknown action` (the dispatcher's contract).

/// `capture-pane` (T3359): a PNG of a pane, or with `--window` its whole
/// window, from the app's own render - the headless Weston the Linux tests
/// run in has no capture a client can ask for. Wire shape and reasons:
/// `capture_seam.zig`.
pub fn handleSeam(app: Context, request: Request) Allocator.Error!server.SeamReply {
    if (comptime !build_config.is_debug) return .unhandled;
    if (std.mem.eql(u8, request.action, "press-key")) return .{ .reply = try pressKey(app, request) };
    if (std.mem.eql(u8, request.action, "pane-sidebar")) return .{ .reply = try paneSidebar(app, request) };
    if (std.mem.eql(u8, request.action, "pane-banner")) return .{ .reply = try paneBanner(app, request) };
    if (std.mem.eql(u8, request.action, "pane-drag")) return .{ .reply = try paneDrag(app, request) };
    if (std.mem.eql(u8, request.action, "pane-mouse")) return .{ .reply = try paneMouse(app, request) };
    if (std.mem.eql(u8, request.action, "pane-stack")) return .{ .reply = try paneStack(app, request) };
    if (std.mem.eql(u8, request.action, "read-clipboard")) return .{ .reply = try readClipboard(app, request) };
    if (std.mem.eql(u8, request.action, "settings")) return .{ .reply = try settingsSeam(app, request) };
    if (std.mem.eql(u8, request.action, "shortcut-guide")) return .{ .reply = try shortcutGuideSeam(app, request) };
    if (std.mem.eql(u8, request.action, "pane-seen")) return .{ .reply = try paneSeenSeam(app, request) };
    if (std.mem.eql(u8, request.action, "workspaces")) return .{ .reply = try workspacesSeam(app, request) };
    if (std.mem.eql(u8, request.action, "close-dialog")) return .{ .reply = try closeDialogSeam(app, request) };
    if (std.mem.eql(u8, request.action, "title-dialog")) return .{ .reply = try titleDialogSeam(app, request) };
    if (std.mem.eql(u8, request.action, "window-size")) return .{ .reply = try windowSizeSeam(app, request) };
    if (std.mem.eql(u8, request.action, "main-menu")) return .{ .reply = try mainMenuSeam(app, request) };
    if (std.mem.eql(u8, request.action, "command-palette")) return .{ .reply = try commandPaletteSeam(app, request) };
    if (std.mem.eql(u8, request.action, "label-weights")) return .{ .reply = try labelWeightsSeam(app, request) };
    if (std.mem.eql(u8, request.action, "machine-chooser")) return .{ .reply = try @import("ipc_machine_chooser.zig").seam(app, request) };
    if (std.mem.eql(u8, request.action, "remote-pill")) return .{ .reply = try @import("ipc_remote_pill.zig").seam(app, request) };
    if (std.mem.eql(u8, request.action, "activity-monitor")) return .{ .reply = try @import("ipc_activity_monitor.zig").seam(app, request) };
    if (!std.mem.eql(u8, request.action, "capture-pane")) return .unhandled;
    return .{ .reply = try capturePane(app, request) };
}

/// `pane-sidebar --target=<pane|window> [--search=<text>]
/// [--search-key=enter|escape] [--hover=<row id>|]
/// [--click=toggle|scope|add|<row id>|alt:<row id>|fold:<row id>|tool:<button>:<row id>]
/// [--layout] [--lift=<row id>] [--drag=<row id>:<y>]
/// [--menu=<window row id>] [--menu-pick=create|remove|move:<group>]
/// [--edit=<text>] [--edit-key=enter|escape]`
///
/// `--menu` pops a window row's right-click menu (T3608) and the reply's
/// `menu` lists it while it is up; `--menu-pick` picks from it, through the
/// live menu's own code. `--edit` types into the in-place field that
/// Create Group... or a row's pencil (`--click=tool:rename:<row id>`: the
/// Ungrouped header's names a group, a window's, a project's or a terminal's
/// renames it, T3828) opened, replacing what it holds; `--edit-key` is
/// Return or Escape in it. The reply's `editing` describes the field while
/// it is open.
///
/// (T3557, T3558): what the target window's pane sidebar shows - its mode,
/// the shared flags, the scope and search, and every row as drawn (id,
/// label, subtitle, tooltip, selected; a header's count and fold) - after an
/// optional edit of the search field, a Return or Escape in it, and a click
/// on its mode button, its scope button, a row (a pane focuses, a window
/// raises, a header folds) or a header's fold chevron: the pointer and
/// keyboard the headless harness does not have. The reply is drawn state,
/// so the sidebar is redrawn first: a click or a change still queued is in
/// it.
///
/// `--layout` (T3607) reads the rows as they are laid out on screen instead,
/// with no redraw on either side: a redraw builds new rows, which have no
/// place until GTK's next frame, so only this read carries each row's
/// `top`/`height`. `--drag=<row id>:<y>` lets that row go at `y` of the list
/// (the coordinates `top` is in) through the live drop's own code - the
/// harness has no seat to start a pointer drag - and is read the same way.
///
/// A window row or a project header (T3697) drags in the expanded
/// all-windows list: `--lift=<row id>` is the drag's begin (every group, or
/// every window, folds to its row - read it back with `--layout` once the
/// list has redrawn), and `--drag=<row id>:<y>` its release at `y`, read
/// against the rows as then laid out, after which the folds come back.
/// The reply's `index` is where it landed among its new siblings.
///
/// `--hover=<row id>` is the pointer entering that row (its buttons show,
/// and a pane's row tints its pane, T3823); `--hover=` leaves every row. The
/// reply's `tint` is the pane holding the tint as that pane's own state says
/// it (`pane`, `rgb`, its tree `index`, the fade's `alpha` so far), in any
/// window; null when none does.
///
/// Each row's `working` is what its busy sheen is read from (T3824): a
/// pane's own `Surface.isWorking` (activity state busy, or a live OSC 9;4
/// report), a window header's or tile's panes' rolled up. `busy` is whether
/// the row's pill carries the sheen now - a window header only while folded.
///
/// `--grip=<dx>[,<dx>...]` is one drag of the edge grip (T3825): begun,
/// stepped to each `dx` from where it began (logical px, through the live
/// drag's own calls), and let go at the last - so `--grip=80,-150` pulls the
/// rail out and tucks it back in one gesture. `--grip-hover=on|off` is the
/// pointer onto or off the grip. The reply's `grip` is the grip as drawn:
/// shown, its bar's strength and opacity, where it and the card are, and the
/// shared width every window takes.
///
/// `--pane-hover=<pane id>:<y>`, `--pane-leave` and `--pane-drop=<pane
/// id>:<y>` (T3756) are a PANE drag over the list - a rearrange header, the
/// grab handle or a strip, any window's pane - through the list's pane drop
/// target's own calls (`PaneSidebar.hoverPaneAt` / `dropPaneAt`): held at y
/// (a tray head's `lit` says a release there would stash), off the list, or
/// let go. Reply `drop`: `target` (`sidebar_order|stash|join_window|none`),
/// `outcome` (`moved|not_here|none`) and `index`. Read like `--layout`.
fn paneSidebar(app: Context, request: Request) Allocator.Error![]u8 {
    var target_arg: ?[]const u8 = null;
    var click_arg: ?[]const u8 = null;
    var search_arg: ?[]const u8 = null;
    var key_arg: ?[]const u8 = null;
    var hover_arg: ?[]const u8 = null;
    var drag_arg: ?[]const u8 = null;
    var lift_arg: ?[]const u8 = null;
    var menu_arg: ?[]const u8 = null;
    var pick_arg: ?[]const u8 = null;
    var edit_arg: ?[]const u8 = null;
    var edit_key_arg: ?[]const u8 = null;
    var as_laid_out = false;
    var pane_drop_arg: ?[]const u8 = null;
    var pane_hover_arg: ?[]const u8 = null;
    var pane_leave = false;
    var grip_arg: ?[]const u8 = null;
    var grip_hover_arg: ?[]const u8 = null;
    for (request.arguments orelse &.{}) |arg| {
        if (std.mem.startsWith(u8, arg, "--grip=")) grip_arg = arg["--grip=".len..];
        if (std.mem.startsWith(u8, arg, "--grip-hover=")) grip_hover_arg = arg["--grip-hover=".len..];
        if (std.mem.startsWith(u8, arg, "--pane-drop=")) pane_drop_arg = arg["--pane-drop=".len..];
        if (std.mem.startsWith(u8, arg, "--pane-hover=")) pane_hover_arg = arg["--pane-hover=".len..];
        if (std.mem.eql(u8, arg, "--pane-leave")) pane_leave = true;
        if (std.mem.startsWith(u8, arg, "--drag=")) drag_arg = arg["--drag=".len..];
        if (std.mem.startsWith(u8, arg, "--lift=")) lift_arg = arg["--lift=".len..];
        if (std.mem.eql(u8, arg, "--layout")) as_laid_out = true;
        if (std.mem.startsWith(u8, arg, "--target=")) target_arg = arg["--target=".len..];
        if (std.mem.startsWith(u8, arg, "--click=")) click_arg = arg["--click=".len..];
        if (std.mem.startsWith(u8, arg, "--search=")) search_arg = arg["--search=".len..];
        if (std.mem.startsWith(u8, arg, "--search-key=")) key_arg = arg["--search-key=".len..];
        if (std.mem.startsWith(u8, arg, "--hover=")) hover_arg = arg["--hover=".len..];
        if (std.mem.startsWith(u8, arg, "--menu=")) menu_arg = arg["--menu=".len..];
        if (std.mem.startsWith(u8, arg, "--menu-pick=")) pick_arg = arg["--menu-pick=".len..];
        if (std.mem.startsWith(u8, arg, "--edit=")) edit_arg = arg["--edit=".len..];
        if (std.mem.startsWith(u8, arg, "--edit-key=")) edit_key_arg = arg["--edit-key=".len..];
    }
    const target_name = target_arg orelse return server.errorResponse(c_alloc, "--target is required for pane-sidebar", .{});

    var arena_state = std.heap.ArenaAllocator.init(c_alloc);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const target = switch (try resolve(arena, app, target_name)) {
        .found => |t| t,
        .ambiguous => |windows| return server.errorResponse(c_alloc, "{s}", .{
            try target_lookup.ambiguityError(arena, target_name, windows),
        }),
        .not_found => return server.errorResponse(c_alloc, "pane '{s}' not found in registry", .{target_name}),
    };
    const sidebar = target.window_().paneSidebar() orelse
        return server.errorResponse(c_alloc, "the window has no pane sidebar", .{});

    // A pane drag over this list (T3756): held at a y (the tray lights when
    // a release there would stash), leaving, or let go - through the live
    // drop target's own calls. Read like `--layout`, with no redraw.
    if (pane_drop_arg != null or pane_hover_arg != null or pane_leave) {
        const PanePoint = struct { id: []const u8, y: f64 };
        const parse = struct {
            fn f(v: []const u8) ?PanePoint {
                const colon = std.mem.lastIndexOfScalar(u8, v, ':') orelse return null;
                const y = std.fmt.parseFloat(f64, v[colon + 1 ..]) catch return null;
                return .{ .id = v[0..colon], .y = y };
            }
        }.f;
        if (pane_leave) sidebar.lightTray(false);
        if (pane_hover_arg) |h| {
            const p = parse(h) orelse return server.errorResponse(c_alloc, "--pane-hover=<pane id>:<y>", .{});
            sidebar.hoverPaneAt(p.id, p.y);
        }
        var drop: ?PaneDrag.DropResult = null;
        if (pane_drop_arg) |d| {
            const p = parse(d) orelse return server.errorResponse(c_alloc, "--pane-drop=<pane id>:<y>", .{});
            // Copied: the drop moves the pane, and its id buffer with it.
            const id = try arena.dupe(u8, p.id);
            drop = sidebar.dropPaneAt(id, p.y);
        }
        const rep = try sidebar.report(arena);
        var out: std.Io.Writer.Allocating = .init(arena);
        std.json.Stringify.value(.{ .success = true, .drop = drop, .sidebar = rep }, .{}, &out.writer) catch return error.OutOfMemory;
        return c_alloc.dupe(u8, out.written());
    }
    if (drag_arg) |d| {
        const colon = std.mem.lastIndexOfScalar(u8, d, ':') orelse
            return server.errorResponse(c_alloc, "--drag=<row id>:<y>", .{});
        const y = std.fmt.parseFloat(f64, d[colon + 1 ..]) catch
            return server.errorResponse(c_alloc, "--drag y '{s}' is not a number", .{d[colon + 1 ..]});
        const id = d[0..colon];
        const item = std.mem.startsWith(u8, id, "window:") or std.mem.startsWith(u8, id, "project:");
        const dropped = if (item) sidebar.dropItemAt(id, y) else sidebar.dropRowAt(id, y);
        // A window or group let go puts its folds back, as the drag's end does.
        if (item) PaneSidebar.endLift();
        const index = dropped orelse
            return server.errorResponse(c_alloc, "sidebar row '{s}' did not drop (not drawn here, not a pane or a window or group of the expanded all-windows list, not laid out, or refused)", .{id});
        const rep = try sidebar.report(arena);
        var out: std.Io.Writer.Allocating = .init(arena);
        std.json.Stringify.value(.{ .success = true, .index = index, .sidebar = rep }, .{}, &out.writer) catch return error.OutOfMemory;
        return c_alloc.dupe(u8, out.written());
    }
    if (lift_arg) |id| {
        if (!sidebar.liftItem(id))
            return server.errorResponse(c_alloc, "sidebar row '{s}' did not lift (not a window or group of the expanded all-windows list drawn here, or one is already lifted)", .{id});
        const rep = try sidebar.report(arena);
        var out: std.Io.Writer.Allocating = .init(arena);
        std.json.Stringify.value(.{ .success = true, .sidebar = rep }, .{}, &out.writer) catch return error.OutOfMemory;
        return c_alloc.dupe(u8, out.written());
    }
    if (as_laid_out) {
        const rep = try sidebar.report(arena);
        var out: std.Io.Writer.Allocating = .init(arena);
        std.json.Stringify.value(.{ .success = true, .sidebar = rep }, .{}, &out.writer) catch return error.OutOfMemory;
        return c_alloc.dupe(u8, out.written());
    }

    // Pending redraws first, so a click lands on the rows as they now are.
    sidebar.refresh();
    if (grip_hover_arg) |h| {
        if (std.mem.eql(u8, h, "on")) sidebar.setGripHovered(true) else if (std.mem.eql(u8, h, "off")) sidebar.setGripHovered(false) else return server.errorResponse(c_alloc, "--grip-hover must be on or off", .{});
    }
    if (grip_arg) |g| {
        // Parsed whole before the drag begins, so a bad step moves nothing.
        var steps: [16]f32 = undefined;
        var n: usize = 0;
        var it = std.mem.splitScalar(u8, g, ',');
        while (it.next()) |t| {
            if (n == steps.len) return server.errorResponse(c_alloc, "--grip takes at most {d} steps", .{steps.len});
            steps[n] = std.fmt.parseFloat(f32, t) catch
                return server.errorResponse(c_alloc, "--grip step '{s}' is not a number", .{t});
            n += 1;
        }
        if (n == 0) return server.errorResponse(c_alloc, "--grip=<dx>[,<dx>...]", .{});
        if (!sidebar.beginGrip()) return server.errorResponse(c_alloc, "the sidebar is hidden: it has no grip", .{});
        // The window's sidebar redraws on a mode step: each step acts on
        // what the last one left, as the pointer's drag does.
        for (steps[0 .. n - 1]) |dx| sidebar.stepGrip(dx);
        sidebar.endGrip(steps[n - 1]);
    }
    if (search_arg) |q| {
        if (PaneSidebar.setQuery(q)) Window.refreshAllSidebars();
    }
    if (key_arg) |k| {
        if (std.mem.eql(u8, k, "enter")) {
            if (!sidebar.searchReturn()) return server.errorResponse(c_alloc, "the search lists no pane", .{});
        } else if (std.mem.eql(u8, k, "escape")) {
            sidebar.searchEscape();
        } else return server.errorResponse(c_alloc, "--search-key must be enter or escape", .{});
    }
    if (click_arg) |click| {
        if (std.mem.eql(u8, click, "toggle")) {
            sidebar.toggleExpanded("pane-sidebar seam");
        } else if (std.mem.eql(u8, click, "scope")) {
            PaneSidebar.toggleScope(c_alloc, "pane-sidebar seam");
        } else if (std.mem.startsWith(u8, click, "fold:")) {
            if (!sidebar.clickFold(click["fold:".len..]))
                return server.errorResponse(c_alloc, "no sidebar header '{s}'", .{click["fold:".len..]});
        } else if (std.mem.eql(u8, click, "add")) {
            if (!sidebar.clickHeaderAdd()) return server.errorResponse(c_alloc, "the header's + is not shown", .{});
        } else if (std.mem.startsWith(u8, click, "tool:")) {
            // tool:<stash|restore|add|close>:<row id> (T3606).
            const rest = click["tool:".len..];
            const colon = std.mem.indexOfScalar(u8, rest, ':') orelse
                return server.errorResponse(c_alloc, "--click=tool:<name>:<row id>", .{});
            const tool = std.meta.stringToEnum(PaneSidebar.Tool, rest[0..colon]) orelse
                return server.errorResponse(c_alloc, "no sidebar button '{s}'", .{rest[0..colon]});
            if (!sidebar.clickTool(tool, rest[colon + 1 ..]))
                return server.errorResponse(c_alloc, "no '{s}' button on sidebar row '{s}'", .{ rest[0..colon], rest[colon + 1 ..] });
        } else if (std.mem.startsWith(u8, click, "alt:")) {
            // An Alt-click on a pane row (T3667): a stashed one swaps in.
            if (!sidebar.altClickRow(click["alt:".len..]))
                return server.errorResponse(c_alloc, "no sidebar pane row for '{s}'", .{click["alt:".len..]});
        } else if (!sidebar.clickRow(click)) {
            return server.errorResponse(c_alloc, "no sidebar row for '{s}'", .{click});
        }
    }
    // A window row's right-click menu (T3608): opened on the row, then an
    // item picked from it - create, remove, or move:<group>.
    if (menu_arg) |id| {
        const r = sidebar.rowById(id) orelse
            return server.errorResponse(c_alloc, "no sidebar row '{s}'", .{id});
        if (!sidebar.openWindowMenu(r, 12, 12))
            return server.errorResponse(c_alloc, "sidebar row '{s}' has no window menu", .{id});
    }
    if (pick_arg) |p| {
        const cmd: PaneSidebar.WindowCmd = if (std.mem.eql(u8, p, "create"))
            .create_group
        else if (std.mem.eql(u8, p, "remove"))
            .remove_from_group
        else if (std.mem.startsWith(u8, p, "move:")) cmd: {
            const i = sidebar.menuGroupIndex(p["move:".len..]) orelse
                return server.errorResponse(c_alloc, "the window menu lists no group '{s}'", .{p["move:".len..]});
            break :cmd .{ .move_to_group = i };
        } else return server.errorResponse(c_alloc, "--menu-pick must be create, remove or move:<group>", .{});
        if (!sidebar.menuOffers(cmd))
            return server.errorResponse(c_alloc, "the window menu is not up, or does not offer '{s}'", .{p});
        _ = sidebar.pickMenu(cmd);
    }
    // The in-place group field (T3608): typed into, then Return or Escape.
    // A queued redraw lands first, so the field is drawn when typed into.
    if (edit_arg != null or edit_key_arg != null) sidebar.refresh();
    if (edit_arg) |t| {
        if (!sidebar.typeEdit(t)) return server.errorResponse(c_alloc, "no sidebar field is open", .{});
    }
    if (edit_key_arg) |k| {
        if (sidebar.edit == null) return server.errorResponse(c_alloc, "no sidebar field is open", .{});
        if (std.mem.eql(u8, k, "enter")) {
            sidebar.commitEdit("return");
        } else if (std.mem.eql(u8, k, "escape")) {
            sidebar.cancelEdit();
        } else return server.errorResponse(c_alloc, "--edit-key must be enter or escape", .{});
    }
    sidebar.refresh();
    // The pointer over a row (its buttons show), or with an empty value off
    // every row - the motion controller's enter and leave (T3606).
    if (hover_arg) |h| sidebar.setHover(if (h.len == 0) null else h);
    const rep = try sidebar.report(arena);
    var out: std.Io.Writer.Allocating = .init(arena);
    std.json.Stringify.value(.{ .success = true, .sidebar = rep }, .{}, &out.writer) catch return error.OutOfMemory;
    return c_alloc.dupe(u8, out.written());
}

/// `pane-banner --target=<pane> [--click=card|chevron]
/// [--editor-text=<text>] [--editor-key=return|ctrl+return|escape]` (T3559):
/// the pointer and keyboard the headless harness does not have, for the
/// banner card and its editor. `--click=card` is a click on the card away
/// from any link (what its release queues), `--click=chevron` the chevron's
/// own `clicked`. `--editor-text` replaces the open editor's text and
/// `--editor-key` presses one key in it through the text box's handler -
/// `pass` in the reply means the key was left to the text view (Return: a
/// newline). Reply: the card (`shown`, `collapsible`, `collapsed`) and the
/// editor (`open`, its `pane`, its `text`), after the clicks and keys.
///
/// The link menu (T3561): `--link-menu=<target>` is a right-click on a banner
/// link to `<target>` (the label's own gesture finds the link under a real
/// pointer; there is none here), and `--menu-pick=<row>` runs a row of the
/// last one (`open_browser`, `reveal`, `side_pane`, `new_window`,
/// `open_default_app`, `copy`, `focus`). Under `GHOZTTY_TEST_VIEWER_LINKS`
/// the menu is recorded, not popped (`menu <kind> <target> rows=...`), and
/// the rows' hand-offs are recorded the way the viewer's are.
fn paneBanner(app: Context, request: Request) Allocator.Error![]u8 {
    var target_arg: ?[]const u8 = null;
    var click_arg: ?[]const u8 = null;
    var text_arg: ?[]const u8 = null;
    var key_arg: ?[]const u8 = null;
    var menu_arg: ?[]const u8 = null;
    var pick_arg: ?[]const u8 = null;
    for (request.arguments orelse &.{}) |arg| {
        if (std.mem.startsWith(u8, arg, "--link-menu=")) menu_arg = arg["--link-menu=".len..];
        if (std.mem.startsWith(u8, arg, "--menu-pick=")) pick_arg = arg["--menu-pick=".len..];
        if (std.mem.startsWith(u8, arg, "--target=")) target_arg = arg["--target=".len..];
        if (std.mem.startsWith(u8, arg, "--click=")) click_arg = arg["--click=".len..];
        if (std.mem.startsWith(u8, arg, "--editor-text=")) text_arg = arg["--editor-text=".len..];
        if (std.mem.startsWith(u8, arg, "--editor-key=")) key_arg = arg["--editor-key=".len..];
    }
    const target_name = target_arg orelse return server.errorResponse(c_alloc, "--target is required for pane-banner", .{});

    var arena_state = std.heap.ArenaAllocator.init(c_alloc);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const target = switch (try resolve(arena, app, target_name)) {
        .found => |t| t,
        .ambiguous => |windows| return server.errorResponse(c_alloc, "{s}", .{
            try target_lookup.ambiguityError(arena, target_name, windows),
        }),
        .not_found => return server.errorResponse(c_alloc, "pane '{s}' not found in registry", .{target_name}),
    };
    const surface = target.surface() orelse
        return server.errorResponse(c_alloc, "pane '{s}' is no longer alive", .{target_name});
    const card = surface.paneBannerCard();

    if (click_arg) |click| {
        const c = card orelse return server.errorResponse(c_alloc, "pane '{s}' has no banner", .{target_name});
        if (std.mem.eql(u8, click, "card")) {
            c.cardClicked();
        } else if (std.mem.eql(u8, click, "chevron")) {
            c.chevronClicked();
        } else return server.errorResponse(c_alloc, "--click must be card or chevron", .{});
    }

    if (menu_arg) |m| {
        const c = card orelse return server.errorResponse(c_alloc, "pane '{s}' has no banner", .{target_name});
        c.linkMenu(m, 0, 0);
    }
    if (pick_arg) |p| {
        const id = viewer_links.idFromActionName(p) orelse
            return server.errorResponse(c_alloc, "--menu-pick: no menu row '{s}'", .{p});
        if (!surface.pickBannerMenuRow(id))
            return server.errorResponse(c_alloc, "no banner link menu was opened on '{s}'", .{target_name});
    }

    var effect: ?pane_banner_rules.EditorKey = null;
    if (text_arg != null or key_arg != null) {
        const editor = BannerEditor.current() orelse
            return server.errorResponse(c_alloc, "no banner editor is open", .{});
        if (text_arg) |t| editor.setText(t);
        if (key_arg) |k| {
            const r = pane_banner_rules;
            const press: [2]c_uint = if (std.mem.eql(u8, k, "return"))
                .{ r.key_return, 0 }
            else if (std.mem.eql(u8, k, "ctrl+return"))
                .{ r.key_return, r.mod_control }
            else if (std.mem.eql(u8, k, "escape"))
                .{ r.key_escape, 0 }
            else
                return server.errorResponse(c_alloc, "--editor-key must be return, ctrl+return or escape", .{});
            effect = editor.key(press[0], press[1]);
        }
    }

    const editor = BannerEditor.current();
    const shown = if (card) |c| c.getText() != null else false;
    const rep = .{
        .success = true,
        .banner = .{
            .shown = shown,
            .collapsible = if (card) |c| c.isCollapsible() else false,
            .collapsed = if (card) |c| shown and c.isCollapsible() and c.collapsed else false,
            .text = surface.getPaneBanner(),
        },
        .editor = .{
            .open = editor != null,
            .pane = if (editor) |e| e.surface.paneId() else null,
            .text = if (editor) |e| try e.text(arena) else null,
        },
        .key_effect = if (effect) |e| @tagName(e) else null,
    };
    var out: std.Io.Writer.Allocating = .init(arena);
    std.json.Stringify.value(rep, .{}, &out.writer) catch return error.OutOfMemory;
    return c_alloc.dupe(u8, out.written());
}

/// `pane-stack --target=<pane> [--press=<x>,<y>] [--drag=<dx>,<dy>]...
/// [--release=<dx>,<dy>]` (T3567): the stacked-panes stage of the target's
/// tab - each pane's frame, whether it is minimized and the strip that shows,
/// and every gutter that takes the mouse (`divider`, `grip`, `edge`) - after
/// an optional press, drag steps and release, in order, at the stage's
/// coordinates, through the same `SplitTree.stagePress`/`stageDrag`/
/// `stageRelease` the stage's real drag gesture calls. The headless harness
/// has no seat, so no pointer can press. Reply `press`: what the press took
/// hold of (`none|divider|grip|strip`, or `even` for the second press of a
/// double-click on a divider or a grip between cards, T3626); `stage`: null
/// when the tab shows one pane. `--hover=<x>,<y>` puts the pointer over the
/// stage there and `--leave` takes it off (the motion controller's calls),
/// and the stage's `bar` is the gutter bar as lit (T3626). Arguments run in
/// order, so `--press=P --release=0,0 --press=P` is a double-click.
fn paneStack(app: Context, request: Request) Allocator.Error![]u8 {
    var target_arg: ?[]const u8 = null;
    for (request.arguments orelse &.{}) |arg| {
        if (std.mem.startsWith(u8, arg, "--target=")) target_arg = arg["--target=".len..];
    }
    const target_name = target_arg orelse return server.errorResponse(c_alloc, "--target is required for pane-stack", .{});

    var arena_state = std.heap.ArenaAllocator.init(c_alloc);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const target = switch (try resolve(arena, app, target_name)) {
        .found => |t| t,
        .ambiguous => |windows| return server.errorResponse(c_alloc, "{s}", .{
            try target_lookup.ambiguityError(arena, target_name, windows),
        }),
        .not_found => return server.errorResponse(c_alloc, "pane '{s}' not found in registry", .{target_name}),
    };
    const surface = target.surface() orelse
        return server.errorResponse(c_alloc, "pane '{s}' is no longer alive", .{target_name});
    const tree = ext.getAncestor(SplitTree, surface.as(gtk.Widget)) orelse
        return server.errorResponse(c_alloc, "pane '{s}' is not in a split tree", .{target_name});

    const pair = struct {
        fn parse(s: []const u8) ?[2]f64 {
            var parts = std.mem.splitScalar(u8, s, ',');
            const a = std.fmt.parseFloat(f64, parts.next() orelse return null) catch return null;
            const b = std.fmt.parseFloat(f64, parts.next() orelse return null) catch return null;
            return .{ a, b };
        }
    }.parse;

    tree.layoutNow();
    var press: ?[]const u8 = null;
    for (request.arguments orelse &.{}) |arg| {
        if (std.mem.startsWith(u8, arg, "--press=")) {
            const p = pair(arg["--press=".len..]) orelse return server.errorResponse(c_alloc, "--press must be <x>,<y>", .{});
            press = @tagName(tree.stagePress(p[0], p[1]));
        } else if (std.mem.startsWith(u8, arg, "--drag=")) {
            const p = pair(arg["--drag=".len..]) orelse return server.errorResponse(c_alloc, "--drag must be <dx>,<dy>", .{});
            tree.stageDrag(p[0], p[1]);
            tree.layoutNow();
        } else if (std.mem.startsWith(u8, arg, "--release=")) {
            const p = pair(arg["--release=".len..]) orelse return server.errorResponse(c_alloc, "--release must be <dx>,<dy>", .{});
            tree.stageRelease(p[0], p[1]);
            tree.layoutNow();
        } else if (std.mem.startsWith(u8, arg, "--hover=")) {
            const p = pair(arg["--hover=".len..]) orelse return server.errorResponse(c_alloc, "--hover must be <x>,<y>", .{});
            tree.stageHover(p);
        } else if (std.mem.eql(u8, arg, "--leave")) {
            tree.stageHover(null);
        }
    }

    const Rep = struct {
        success: bool = true,
        press: ?[]const u8,
        stage: ?SplitTree.StageReport,
    };
    const rep: Rep = .{ .press = press, .stage = try tree.stageReport(arena) };
    var out: std.Io.Writer.Allocating = .init(c_alloc);
    defer out.deinit();
    std.json.Stringify.value(rep, .{}, &out.writer) catch return error.OutOfMemory;
    return c_alloc.dupe(u8, out.written());
}

/// `pane-drag --target=<pane> [--key=escape]
/// [--drop-on=<pane> --fx=<0..1> --fy=<0..1> | --drop-at=<x>,<y> |
/// --drop-tab=<n>] [--hover-tab=<n> | --hover-leave]` (T3564, T3615):
/// the target window's rearrange mode as drawn - the mode, the tab bar's
/// visible/autohide, and every pane's header (shown, laid-out height, title,
/// and the pane's content height under it) - after an optional Escape through
/// the window's own key handler and an optional drop of the TARGET pane,
/// through the same `SplitTree.dropPaneAt` / `Window.dropOnTabBar` a real
/// release calls. The headless harness has no seat, so no pointer drag can
/// start; this is the drop half of one. `--drop-on` names a point as a
/// fraction of a pane's drawn rect, in THAT pane's tab (so a drop can land in
/// a tab the dwell switched to), `--drop-at` one in the selected tab's split
/// area, `--drop-tab` the middle of the n-th tab's button on the bar.
/// `--hover-tab` moves the drag onto the n-th tab's button (the dwell clock,
/// `Window.tabDwellAt`); `--hover-leave` takes it off the bar.
/// `--bar-of=<pane>` aims `--drop-tab`, `--hover-tab` and `--hover-leave`
/// at the tab bar of THAT pane's window instead of the target's - a drag
/// that ends in another window (T3616). Reply `drop`:
/// the resolved `target` kind, its `side`/`pane`/`index`, and `outcome`
/// (`moved|in_place|not_here|none`); `tab_count`, `selected_tab`,
/// `dwell_tab` and `tab_buttons` (the bar's buttons the resolver reads),
/// all of the window the target pane is in AFTER any drop, and
/// `window_count`, the app's windows (a window a drop emptied is gone).
/// `--release-nowhere` is a drag of the target let go over nothing, and
/// `--pop-out` a click of its header's pop-out button (T3618): both move it
/// into a new window of its own through the very call the drag's no-target
/// cancel and the button make, and report as a drop (`target` new_window,
/// `outcome` moved|refused|not_here; `none` when `--pop-out` met a disabled
/// or missing button). Each header reports `pop_out`, its button enabled.
/// `--blade` makes a `--drop-on`/`--drop-at` drop a STRIP drag's (T3629):
/// the target pane's strip picked up, resolved with a strip's own targets
/// (`pane_drop.resolveBlade`: `reorder` with its `side` and first `pane`,
/// `top_level`, or nothing).
/// `--hover-on=<pane> --hx= --hy=` / `--hover-at=<x>,<y>` / `--hover-end`
/// (T3708) are the split area's drag-motion and drag-leave calls
/// (`SplitTree.hoverAt` / `hoverEnd`) for the target pane; the reply's
/// `preview` is that area's live drop preview, `dwell_lit` the tab button
/// wearing the dwell's light, and each header carries its pane's `rect`.
/// `--grab-at=<x>,<y>` / `--grab-leave` (T3709) are the target pane's hover
/// grab handle's motion and leave calls (`PaneGrabHandle.pointerAt` /
/// `pointerLeft`), in the pane's own coordinates; `--grab-begin` /
/// `--grab-end` run what a drag from that handle runs as it begins and ends
/// (`PaneDrag.Source.begin` / `end`: the pane becomes the drag in flight,
/// the ghost card is set as the icon); `--via-grab` makes
/// `--release-nowhere` the handle's release over nothing instead of the
/// header's. Each header entry carries its pane's `grab`: `state`
/// (hidden|hinted|engaged), `shown`, `dragging`, the `planned` hit box and
/// `band`, and `widget`, the picture as laid out on the last frame.
fn paneDrag(app: Context, request: Request) Allocator.Error![]u8 {
    var target_arg: ?[]const u8 = null;
    var key_arg: ?[]const u8 = null;
    var on_arg: ?[]const u8 = null;
    var at_arg: ?[]const u8 = null;
    var tab_arg: ?[]const u8 = null;
    var hover_arg: ?[]const u8 = null;
    var bar_of_arg: ?[]const u8 = null;
    var hover_leave = false;
    var release_nowhere = false;
    var pop_out = false;
    var blade = false;
    var ghost_arg = false;
    var ghost_png: ?[]const u8 = null;
    var fx: f64 = 0.5;
    var fy: f64 = 0.5;
    var hover_on_arg: ?[]const u8 = null;
    var hover_at_arg: ?[]const u8 = null;
    var hover_end = false;
    var hx: f64 = 0.5;
    var hy: f64 = 0.5;
    var grab_at_arg: ?[]const u8 = null;
    var grab_leave = false;
    var grab_begin = false;
    var grab_end = false;
    var via_grab = false;
    for (request.arguments orelse &.{}) |arg| {
        if (std.mem.startsWith(u8, arg, "--grab-at=")) grab_at_arg = arg["--grab-at=".len..];
        if (std.mem.eql(u8, arg, "--grab-leave")) grab_leave = true;
        if (std.mem.eql(u8, arg, "--grab-begin")) grab_begin = true;
        if (std.mem.eql(u8, arg, "--grab-end")) grab_end = true;
        if (std.mem.eql(u8, arg, "--via-grab")) via_grab = true;
        if (std.mem.startsWith(u8, arg, "--hover-on=")) hover_on_arg = arg["--hover-on=".len..];
        if (std.mem.startsWith(u8, arg, "--hover-at=")) hover_at_arg = arg["--hover-at=".len..];
        if (std.mem.eql(u8, arg, "--hover-end")) hover_end = true;
        if (std.mem.startsWith(u8, arg, "--hx=")) hx = std.fmt.parseFloat(f64, arg["--hx=".len..]) catch hx;
        if (std.mem.startsWith(u8, arg, "--hy=")) hy = std.fmt.parseFloat(f64, arg["--hy=".len..]) catch hy;
        if (std.mem.startsWith(u8, arg, "--target=")) target_arg = arg["--target=".len..];
        if (std.mem.startsWith(u8, arg, "--key=")) key_arg = arg["--key=".len..];
        if (std.mem.startsWith(u8, arg, "--drop-on=")) on_arg = arg["--drop-on=".len..];
        if (std.mem.startsWith(u8, arg, "--drop-at=")) at_arg = arg["--drop-at=".len..];
        if (std.mem.startsWith(u8, arg, "--drop-tab=")) tab_arg = arg["--drop-tab=".len..];
        if (std.mem.startsWith(u8, arg, "--hover-tab=")) hover_arg = arg["--hover-tab=".len..];
        if (std.mem.eql(u8, arg, "--hover-leave")) hover_leave = true;
        if (std.mem.eql(u8, arg, "--release-nowhere")) release_nowhere = true;
        if (std.mem.eql(u8, arg, "--pop-out")) pop_out = true;
        if (std.mem.eql(u8, arg, "--blade")) blade = true;
        if (std.mem.startsWith(u8, arg, "--bar-of=")) bar_of_arg = arg["--bar-of=".len..];
        if (std.mem.eql(u8, arg, "--ghost")) ghost_arg = true;
        if (std.mem.startsWith(u8, arg, "--ghost-png=")) {
            ghost_arg = true;
            ghost_png = arg["--ghost-png=".len..];
        }
        if (std.mem.startsWith(u8, arg, "--fx=")) fx = std.fmt.parseFloat(f64, arg["--fx=".len..]) catch fx;
        if (std.mem.startsWith(u8, arg, "--fy=")) fy = std.fmt.parseFloat(f64, arg["--fy=".len..]) catch fy;
    }
    const target_name = target_arg orelse return server.errorResponse(c_alloc, "--target is required for pane-drag", .{});

    var arena_state = std.heap.ArenaAllocator.init(c_alloc);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const target = switch (try resolve(arena, app, target_name)) {
        .found => |t| t,
        .ambiguous => |windows| return server.errorResponse(c_alloc, "{s}", .{
            try target_lookup.ambiguityError(arena, target_name, windows),
        }),
        .not_found => return server.errorResponse(c_alloc, "pane '{s}' not found in registry", .{target_name}),
    };
    var window = target.window_();
    const surface = target.surface() orelse
        return server.errorResponse(c_alloc, "pane '{s}' is no longer alive", .{target_name});

    // The card a drag of the target would carry, built before any drop the
    // way a drag builds it at drag-begin (T3617).
    const ghost_rep: ?GhostRep = if (ghost_arg) ghostReport(arena, surface, ghost_png) else null;

    // The hover grab handle (T3709): the pointer over the target pane, and
    // a drag from its handle beginning or ending.
    if (grab_at_arg != null or grab_leave or grab_begin or grab_end) {
        const g = surface.grabHandle() orelse
            return server.errorResponse(c_alloc, "pane '{s}' has no grab handle", .{target_name});
        if (grab_at_arg) |at| {
            var parts = std.mem.splitScalar(u8, at, ',');
            const x = std.fmt.parseFloat(f64, parts.next() orelse "") catch
                return server.errorResponse(c_alloc, "--grab-at must be <x>,<y>", .{});
            const y = std.fmt.parseFloat(f64, parts.next() orelse "") catch
                return server.errorResponse(c_alloc, "--grab-at must be <x>,<y>", .{});
            g.pointerAt(x, y);
        }
        if (grab_leave) g.pointerLeft();
        if (grab_begin) g.drag.begin();
        if (grab_end) g.drag.end();
    }

    var key_effect: ?[]const u8 = null;
    if (key_arg) |k| {
        if (!std.mem.eql(u8, k, "escape")) return server.errorResponse(c_alloc, "--key must be escape", .{});
        key_effect = if (window.rearrangeKey(0xff1b, 0)) "consumed" else "passed";
    }

    // The middle of the n-th tab's button, in the bar's coordinates.
    const buttonPoint = struct {
        fn f(w: *Window, arg: []const u8) ?struct { x: f64, y: f64 } {
            const n = std.fmt.parseInt(usize, arg, 10) catch return null;
            var buf: [Window.max_tab_buttons]pane_drop.Rect = undefined;
            const cand = w.tabBarCandidate(&buf) orelse return null;
            if (n >= cand.tab_button_rects.len) return null;
            const r = cand.tab_button_rects[n];
            return .{
                .x = @as(f64, @floatFromInt(r.left + @divTrunc(r.width(), 2))),
                .y = @as(f64, @floatFromInt(r.top + @divTrunc(r.height(), 2))),
            };
        }
    }.f;

    // The window whose tab bar the drag is over: the target's own, or the
    // one `--bar-of` names.
    const bar_window: *Window = if (bar_of_arg) |b| switch (try resolve(arena, app, b)) {
        .found => |t| t.window_(),
        else => return server.errorResponse(c_alloc, "--bar-of: pane '{s}' not found", .{b}),
    } else window;

    if (hover_leave) bar_window.cancelTabDwell();
    if (hover_arg) |h| {
        const p = buttonPoint(bar_window, h) orelse
            return server.errorResponse(c_alloc, "--hover-tab: no tab button {s} on a visible tab bar", .{h});
        bar_window.tabDwellAt(p.x, p.y);
    }

    // The live drop preview (T3708): the drag moved over a point of a split
    // area, through the same `SplitTree.hoverAt` the drop target's motion
    // handler calls. `--hover-on` names it as a fraction (`--hx`/`--hy`) of
    // a pane's drawn rect in that pane's tab, `--hover-at` a point in the
    // selected tab's split area; `--hover-end` is the drag leaving it.
    var hover_tree: ?*SplitTree = null;
    if (hover_on_arg != null or hover_at_arg != null or hover_end) {
        var tree: *SplitTree = tree: {
            const sel = window.getSelectedTab() orelse
                return server.errorResponse(c_alloc, "the window has no tab on show", .{});
            break :tree sel.getSplitTree();
        };
        var x: f64 = 0;
        var y: f64 = 0;
        if (hover_on_arg) |on| {
            const other = switch (try resolve(arena, app, on)) {
                .found => |t| t.surface() orelse return server.errorResponse(c_alloc, "pane '{s}' is no longer alive", .{on}),
                else => return server.errorResponse(c_alloc, "--hover-on: pane '{s}' not found", .{on}),
            };
            tree = ext.getAncestor(SplitTree, other.as(gtk.Widget)) orelse
                return server.errorResponse(c_alloc, "--hover-on: pane '{s}' is not in a split tree", .{on});
            const r = tree.paneRect(other) orelse
                return server.errorResponse(c_alloc, "--hover-on: pane '{s}' is not on screen in its tab", .{on});
            x = @as(f64, @floatFromInt(r.left)) + hx * @as(f64, @floatFromInt(r.width()));
            y = @as(f64, @floatFromInt(r.top)) + hy * @as(f64, @floatFromInt(r.height()));
        } else if (hover_at_arg) |at| {
            var parts = std.mem.splitScalar(u8, at, ',');
            x = std.fmt.parseFloat(f64, parts.next() orelse "") catch
                return server.errorResponse(c_alloc, "--hover-at must be <x>,<y>", .{});
            y = std.fmt.parseFloat(f64, parts.next() orelse "") catch
                return server.errorResponse(c_alloc, "--hover-at must be <x>,<y>", .{});
        }
        if (hover_end) tree.hoverEnd() else tree.hoverAt(surface.paneId(), x, y, blade);
        hover_tree = tree;
    }

    const Drop = struct { target: []const u8, outcome: []const u8, side: ?[]const u8, pane: ?[]const u8, index: ?usize, x: f64, y: f64 };
    var drop: ?Drop = null;
    if (tab_arg) |t| {
        const p = buttonPoint(bar_window, t) orelse
            return server.errorResponse(c_alloc, "--drop-tab: no tab button {s} on a visible tab bar", .{t});
        const id = try arena.dupe(u8, surface.paneId());
        const r = bar_window.dropOnTabBar(id, p.x, p.y);
        drop = .{ .target = r.target, .outcome = r.outcome, .side = null, .pane = null, .index = r.index, .x = p.x, .y = p.y };
    }
    if (on_arg != null or at_arg != null) {
        // The tab under the drop: the named pane's, else the one on show.
        var tree: *SplitTree = tree: {
            const sel = window.getSelectedTab() orelse
                return server.errorResponse(c_alloc, "the window has no tab on show", .{});
            break :tree sel.getSplitTree();
        };
        var x: f64 = 0;
        var y: f64 = 0;
        if (on_arg) |on| {
            const other = switch (try resolve(arena, app, on)) {
                .found => |t| t.surface() orelse return server.errorResponse(c_alloc, "pane '{s}' is no longer alive", .{on}),
                else => return server.errorResponse(c_alloc, "--drop-on: pane '{s}' not found", .{on}),
            };
            tree = ext.getAncestor(SplitTree, other.as(gtk.Widget)) orelse
                return server.errorResponse(c_alloc, "--drop-on: pane '{s}' is not in a split tree", .{on});
            const r = tree.paneRect(other) orelse
                return server.errorResponse(c_alloc, "--drop-on: pane '{s}' is not on screen in its tab", .{on});
            x = @as(f64, @floatFromInt(r.left)) + fx * @as(f64, @floatFromInt(r.width()));
            y = @as(f64, @floatFromInt(r.top)) + fy * @as(f64, @floatFromInt(r.height()));
        } else if (at_arg) |at| {
            var parts = std.mem.splitScalar(u8, at, ',');
            x = std.fmt.parseFloat(f64, parts.next() orelse "") catch
                return server.errorResponse(c_alloc, "--drop-at must be <x>,<y>", .{});
            y = std.fmt.parseFloat(f64, parts.next() orelse "") catch
                return server.errorResponse(c_alloc, "--drop-at must be <x>,<y>", .{});
        }
        // The id is the pane's own buffer; copy it, the drop rebuilds the tree.
        const id = try arena.dupe(u8, surface.paneId());
        // A release first takes the preview down, as `PaneDrag.onDrop` does.
        tree.hoverEnd();
        const r = tree.dropPaneAt(id, x, y, blade);
        drop = .{
            .target = r.target,
            .outcome = r.outcome,
            .side = r.side,
            .pane = if (r.pane) |p| try arena.dupe(u8, p) else null,
            .index = r.index,
            .x = x,
            .y = y,
        };
    }
    // A release over nothing, or the header's pop-out button (T3618): the
    // pane into a new window. Both need the header, as a real one does - a
    // drag starts from it and the button is on it.
    if (release_nowhere and via_grab) {
        // A drag from the hover grab handle let go over nothing (T3709).
        const g = surface.grabHandle() orelse
            return server.errorResponse(c_alloc, "pane '{s}' has no grab handle", .{target_name});
        const r = g.drag.releaseOverNothing();
        drop = .{ .target = r.target, .outcome = r.outcome, .side = null, .pane = null, .index = null, .x = 0, .y = 0 };
    } else if (release_nowhere or pop_out) {
        const h = surface.rearrangeHeader() orelse
            return server.errorResponse(c_alloc, "pane '{s}' has no rearrange header (the mode was never on)", .{target_name});
        const r: PaneDrag.DropResult = if (release_nowhere)
            h.releaseOverNothing()
        else
            h.pressPopOut() orelse .{ .target = "new_window", .outcome = "none" };
        drop = .{ .target = r.target, .outcome = r.outcome, .side = null, .pane = null, .index = null, .x = 0, .y = 0 };
    }

    // A drop can carry the pane into another window, and close the one it
    // left: report the window it is in now. Found by its tree, not by
    // widget ancestry - the tree it landed in rebuilds its widgets later.
    if (drop != null) window = landed: {
        var it = windowIterator(app);
        while (it.next()) |w| if (w.splitTreeHolding(surface.paneId()) != null) break :landed w;
        return server.errorResponse(c_alloc, "pane '{s}' is in no window after the drop", .{target_name});
    };
    var window_count: usize = 0;
    var wins = windowIterator(app);
    while (wins.next()) |_| window_count += 1;

    var bar_buf: [Window.max_tab_buttons]pane_drop.Rect = undefined;
    const bar = window.tabBarCandidate(&bar_buf);

    // `rect`: the pane as drawn in its split area (T3708), `[left, top, right, bottom]`.
    const GrabRep = struct { state: []const u8, shown: bool, dragging: bool, planned: ?[4]i32, band: [4]i32, widget: ?[4]i32 };
    const HeaderRep = struct { pane: []const u8, shown: bool, height: c_int, title: []const u8, content_height: c_int, is_split: bool, pop_out: bool, rect: ?[4]i32, grab: ?GrabRep };
    var headers: std.ArrayList(HeaderRep) = .empty;
    var panes = paneIterator(app);
    while (panes.next()) |p| {
        if (p.window != window) continue;
        const h = p.surface.rearrangeHeader();
        try headers.append(arena, .{
            .pane = p.surface.paneId(),
            .shown = if (h) |v| v.isShown() else false,
            .height = if (h) |v| v.height() else 0,
            .title = if (h) |v| try arena.dupe(u8, v.title()) else "",
            .content_height = p.surface.contentHeight(),
            .is_split = p.surface.isSplit(),
            .pop_out = if (h) |v| v.popOutEnabled() else false,
            .rect = rect: {
                const t = ext.getAncestor(SplitTree, p.surface.as(gtk.Widget)) orelse break :rect null;
                const r = t.paneRect(p.surface) orelse break :rect null;
                break :rect .{ r.left, r.top, r.right, r.bottom };
            },
            .grab = grab: {
                const g = p.surface.grabHandle() orelse break :grab null;
                const b = g.band();
                break :grab .{
                    .state = @tagName(g.state()),
                    .shown = wk.gtk_widget_get_visible(g.pic) != 0,
                    .dragging = g.dragging,
                    .planned = if (g.planned()) |r| .{ r.left, r.top, r.right, r.bottom } else null,
                    .band = .{ b.left, b.top, b.right, b.bottom },
                    .widget = if (g.laidOut()) |r| .{ r.left, r.top, r.right, r.bottom } else null,
                };
            },
        });
    }
    const Rep = struct {
        success: bool = true,
        mode: bool,
        tabs_visible: bool,
        tabs_autohide: bool,
        key_effect: ?[]const u8,
        headers: []const HeaderRep,
        drop: ?Drop,
        tab_count: c_int,
        selected_tab: ?usize,
        dwell_tab: ?usize,
        tab_buttons: usize,
        window_count: usize,
        ghost: ?GhostRep,
        preview: ?SplitTree.PreviewReport,
        dwell_lit: ?usize,
    };
    // The preview of the split area the drag hovered, else the selected
    // tab's. `widget` is its allocation as of the last frame: a hover's
    // new place is laid out on the next one, so read it again after.
    const preview_tree: ?*SplitTree = hover_tree orelse if (window.getSelectedTab()) |t| t.getSplitTree() else null;
    const preview: ?SplitTree.PreviewReport = if (preview_tree) |t| try t.previewReport(arena) else null;
    const rep: Rep = .{
        .ghost = ghost_rep,
        .mode = window.rearrangeMode(),
        .tabs_visible = window.getTabsVisible(),
        .tabs_autohide = window.getTabsAutohide(),
        .key_effect = key_effect,
        .headers = headers.items,
        .drop = drop,
        .tab_count = window.getTabView().getNPages(),
        .selected_tab = window.selectedTabIndex(),
        .dwell_tab = window.tabDwell(),
        .tab_buttons = if (bar) |b| b.tab_button_rects.len else 0,
        .window_count = window_count,
        .preview = preview,
        .dwell_lit = bar_window.tabDwellLit(),
    };
    var out: std.Io.Writer.Allocating = .init(c_alloc);
    defer out.deinit();
    std.json.Stringify.value(rep, .{}, &out.writer) catch return error.OutOfMemory;
    return c_alloc.dupe(u8, out.written());
}

/// The `pane-drag --ghost` report (T3617): the card's planned geometry, the
/// texture the renderer actually produced, and pixels sampled from it - the
/// shadow margin, the shadow under the card, the strip against the colour it
/// was planned in, the body, and how many of the strip's pixels the title's
/// ink changed. `built` false means the drag would keep GTK's own icon.
const GhostRep = struct {
    built: bool,
    title: []const u8 = "",
    image_w: i32 = 0,
    image_h: i32 = 0,
    card_w: i32 = 0,
    card_h: i32 = 0,
    hot_x: i32 = 0,
    hot_y: i32 = 0,
    title_top: i32 = 0,
    title_bottom: i32 = 0,
    scale: c_int = 0,
    texture_w: c_int = 0,
    texture_h: c_int = 0,
    // u16, not u8: std.json writes a `[N]u8` that happens to be valid UTF-8
    // as a STRING, so the colour 40,44,52 arrived as "(,4".
    bg: [3]u16 = .{ 0, 0, 0 },
    strip_planned: [3]u16 = .{ 0, 0, 0 },
    margin_px: ?[4]u16 = null,
    shadow_px: ?[4]u16 = null,
    strip_px: ?[4]u16 = null,
    body_px: ?[4]u16 = null,
    title_ink_px: usize = 0,
    png: ?[]const u8 = null,
};

fn wide4(v: ?[4]u8) ?[4]u16 {
    const x = v orelse return null;
    return .{ x[0], x[1], x[2], x[3] };
}

fn ghostReport(arena: Allocator, surface: *Surface, png_path: ?[]const u8) GhostRep {
    const b = surface.dragGhost() orelse return .{ .built = false };
    defer b.deinit();
    const p = b.plan;
    const lay = p.lay;
    var rep: GhostRep = .{
        .built = true,
        .title = if (surface.rearrangeHeader()) |h| arena.dupe(u8, h.title()) catch "" else "",
        .image_w = p.image.w,
        .image_h = p.image.h,
        .card_w = p.card.w,
        .card_h = p.card.h,
        .hot_x = p.hot_x,
        .hot_y = p.hot_y,
        .title_top = lay.title.top,
        .title_bottom = lay.title.bottom,
        .scale = b.scale,
        .texture_w = wk.gdk_texture_get_width(b.texture),
        .texture_h = wk.gdk_texture_get_height(b.texture),
        .bg = .{ p.bg.r, p.bg.g, p.bg.b },
        .strip_planned = .{ p.strip.r, p.strip.g, p.strip.b },
    };
    if (PaneDragGhost.Pixels.of(b)) |px| {
        defer px.deinit();
        rep.margin_px = wide4(px.at(1, 1));
        rep.shadow_px = wide4(px.at(@divTrunc(p.image.w, 2), lay.card.bottom + 3));
        const strip_y = lay.title.top + @divTrunc(lay.title.height(), 2);
        rep.strip_px = wide4(px.at(lay.card.right - 4, strip_y));
        rep.body_px = wide4(px.at(lay.body.right - 12, lay.body.bottom - 12));
        // The title's ink: strip pixels in the left half (where the label
        // starts) that are far from the strip's own colour.
        var y = lay.title.top + 2;
        while (y < lay.title.bottom - 2) : (y += 1) {
            var x = lay.title.left + 8;
            while (x < lay.title.left + @divTrunc(lay.title.width(), 2)) : (x += 1) {
                const v = px.at(x, y) orelse continue;
                const d = @max(@abs(@as(i32, v[0]) - p.strip.r), @max(@abs(@as(i32, v[1]) - p.strip.g), @abs(@as(i32, v[2]) - p.strip.b)));
                if (d > 48) rep.title_ink_px += 1;
            }
        }
    }
    if (png_path) |path| {
        const bytes = wk.gdk_texture_save_to_png_bytes(b.texture);
        defer wk.g_bytes_unref(bytes);
        var len: usize = 0;
        if (wk.g_bytes_get_data(bytes, &len)) |data| {
            if (std.fs.cwd().writeFile(.{ .sub_path = path, .data = data[0..len] })) |_| {
                rep.png = path;
            } else |err| log.warn("pane-drag --ghost-png: {s}: {}", .{ path, err });
        }
    }
    return rep;
}

/// `window-size --target=<pane|window> [--size=<W>x<H>]` (T3630): resize the
/// target's window to W x H logical px as dragging its edge would (the
/// window's default size, which GTK keeps as the size of a window that is
/// not maximized or fullscreen), then report the window's laid-out size. A
/// window resize is a resize source of its own (docs/reference/
/// terminal-resize.md) and the headless harness has no seat to drag an edge
/// with. The reply is the size as of NOW; the new one is laid out on GTK's
/// next frame, so a caller polls a later read for it.
/// `workspaces [--show=<pane|window>]` (T3648): single-window mode's
/// bookkeeping. `mode` is the latched mode; `toplevel` the workspace whose
/// GtkWindow the person sees; `active` the one on show; `content` the
/// workspace whose content root is the toplevel's content right now (the
/// hand-off's oracle); `order` every workspace, on show first, each with
/// `parked`, `held` (its content out of every window), `seen`, and
/// `owner_ok` (every pane in it resolves to it through the owner-of
/// lookup). `--show` puts the target's workspace on show without raising.
fn workspacesSeam(app: Context, request: Request) Allocator.Error![]u8 {
    const window_mode = @import("../win32/window_mode.zig");
    var show_arg: ?[]const u8 = null;
    for (request.arguments orelse &.{}) |arg| {
        if (std.mem.startsWith(u8, arg, "--show=")) show_arg = arg["--show=".len..];
    }

    var arena_state = std.heap.ArenaAllocator.init(c_alloc);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var shown: ?bool = null;
    if (show_arg) |name| {
        const target = switch (try resolve(arena, app, name)) {
            .found => |t| t,
            .ambiguous => |windows| return server.errorResponse(c_alloc, "{s}", .{
                try target_lookup.ambiguityError(arena, name, windows),
            }),
            .not_found => return server.errorResponse(c_alloc, "pane '{s}' not found in registry", .{name}),
        };
        shown = Workspaces.show(target.window_(), false);
    }

    const Grid = struct { pane: []const u8, grid: ?[]const u8 };
    const Row = struct {
        window: ?[]const u8,
        parked: bool,
        held: bool,
        seen: bool,
        /// Its OWN GtkWindow is mapped (only the toplevel's ever is).
        mapped: bool,
        panes: usize,
        /// Its tab count: a new tab is a new workspace (T3649), so 1.
        tabs: usize,
        owner_ok: bool,
        /// T3650: each pane's grid as "<cols>x<rows>" (null before its
        /// terminal started), by pane id, tree order.
        grids: []const Grid,
        /// T3651: the seed of its own gradient (0: the ocean).
        desk_seed: u64,
        /// T3654: its own panes' most urgent state, parked or not.
        activity: []const u8,
    };
    const snap = Workspaces.snapshot();
    var rows: std.ArrayListUnmanaged(Row) = .empty;
    for (snap.order) |w| {
        var panes: usize = 0;
        var owner_ok = true;
        var grids: std.ArrayListUnmanaged(Grid) = .empty;
        const tab_view = w.getTabView();
        const n: usize = @intCast(@max(tab_view.getNPages(), 0));
        for (0..n) |i| {
            const page = tab_view.getNthPage(@intCast(i));
            const tab = gobject.ext.cast(Tab, page.getChild()) orelse continue;
            const tree = tab.getSurfaceTree() orelse continue;
            var it = tree.iterator();
            while (it.next()) |entry| {
                panes += 1;
                const owner = ext.getAncestor(Window, entry.view.as(gtk.Widget));
                if (owner != w) owner_ok = false;
                try grids.append(arena, .{
                    .pane = entry.view.paneId(),
                    .grid = if (entry.view.gridSize()) |g|
                        try std.fmt.allocPrint(arena, "{d}x{d}", .{ g.cols, g.rows })
                    else
                        null,
                });
            }
        }
        try rows.append(arena, .{
            .window = windowName(app, w),
            .parked = Workspaces.isParked(w),
            .held = w.isContentHeld(),
            .seen = w.isSeen(),
            .mapped = w.as(gtk.Widget).getMapped() != 0,
            .panes = panes,
            .tabs = n,
            .owner_ok = owner_ok,
            .grids = grids.items,
            .desk_seed = w.deskSeed(),
            .activity = @tagName(w.activityAggregate()),
        });
    }

    const content_name: ?[]const u8 = content: {
        const t = snap.toplevel orelse break :content null;
        const root = t.as(adw.ApplicationWindow).getContent() orelse break :content null;
        const p = root.as(gobject.Object).getData(Window.workspace_qdata_key) orelse break :content null;
        const owner: *Window = @ptrCast(@alignCast(p));
        break :content windowName(app, owner);
    };
    const toplevel_title: ?[]const u8 = if (snap.toplevel) |t|
        (if (t.as(gtk.Window).getTitle()) |c| std.mem.span(c) else null)
    else
        null;
    // T3649: the workspace whose pane has the toplevel's keyboard focus,
    // and the all-windows list's order (what goto_tab / goto_window walk).
    const focus_window: ?[]const u8 = focus: {
        const t = snap.toplevel orelse break :focus null;
        const f = t.as(gtk.Window).getFocus() orelse break :focus null;
        const owner = ext.getAncestor(Window, f) orelse break :focus null;
        break :focus windowName(app, owner);
    };
    var list_names: std.ArrayListUnmanaged(?[]const u8) = .empty;
    // T3784: each list stop's tab too - its position in its window's strip
    // and whether it is that window's selected tab (separate-mode
    // goto_window stops on every tab).
    const Stop = struct { window: ?[]const u8, tab: c_int, selected: bool };
    var stops: std.ArrayListUnmanaged(Stop) = .empty;
    for (try @import("PaneSidebar.zig").listOrder(arena)) |f| {
        try list_names.append(arena, windowName(app, f.win));
        const tv = f.win.getTabView();
        try stops.append(arena, .{
            .window = windowName(app, f.win),
            .tab = tv.getPagePosition(tv.getPage(f.tab.as(gtk.Widget))),
            .selected = f.win.getSelectedTab() == f.tab,
        });
    }
    const counts: struct { all: usize, mapped: usize } = counts: {
        var all: usize = 0;
        var mapped: usize = 0;
        var node: ?*glib.List = app.as(gtk.Application).getWindows();
        while (node) |n| : (node = n.f_next) {
            const obj: *gobject.Object = @ptrCast(@alignCast(n.f_data orelse continue));
            const w = gobject.ext.cast(Window, obj) orelse continue;
            if (w.isQuickTerminal()) continue;
            all += 1;
            if (w.as(gtk.Widget).getMapped() != 0) mapped += 1;
        }
        break :counts .{ .all = all, .mapped = mapped };
    };

    var out: std.Io.Writer.Allocating = .init(c_alloc);
    defer out.deinit();
    std.json.Stringify.value(.{
        .success = true,
        .data = .{
            .mode = @tagName(window_mode.current()),
            .toplevel = if (snap.toplevel) |t| (if (t.isFrame()) null else windowName(app, t)) else null,
            .toplevel_mapped = if (snap.toplevel) |t| t.as(gtk.Widget).getMapped() != 0 else false,
            // T3652: the toplevel is only the frame - its own workspace
            // closed while others were open.
            .toplevel_frame = if (snap.toplevel) |t| t.isFrame() else false,
            // T3652: every terminal GtkWindow of the app (frames included)
            // and how many of them are mapped - one window, whatever closed.
            .gtk_windows = counts.all,
            .mapped_windows = counts.mapped,
            // T3790: closed workspaces waiting out their undo, out of the
            // order above.
            .closed_for_undo = CloseUndo.closedWorkspaceCount(),
            .toplevel_title = toplevel_title,
            // T3654: the shared window's activity, the most urgent of
            // every workspace's (`Workspaces.refreshActivity`).
            .activity = @tagName(Workspaces.activity()),
            .active = if (snap.active) |a| windowName(app, a) else null,
            .content = content_name,
            .shown = shown,
            .focus_window = focus_window,
            .list = list_names.items,
            .stops = stops.items,
            .order = rows.items,
            // T3651: the toplevel's desk - the seed it last drew (the
            // workspace on show's) and its shade crossfade.
            .desk = if (snap.toplevel) |t| t.deskState() else null,
        },
    }, .{}, &out.writer) catch return error.OutOfMemory;
    return c_alloc.dupe(u8, out.written());
}

fn windowSizeSeam(app: Context, request: Request) Allocator.Error![]u8 {
    var target_arg: ?[]const u8 = null;
    var size_arg: ?[]const u8 = null;
    for (request.arguments orelse &.{}) |arg| {
        if (std.mem.startsWith(u8, arg, "--target=")) target_arg = arg["--target=".len..];
        if (std.mem.startsWith(u8, arg, "--size=")) size_arg = arg["--size=".len..];
    }
    const target_name = target_arg orelse return server.errorResponse(c_alloc, "--target is required for window-size", .{});

    var arena_state = std.heap.ArenaAllocator.init(c_alloc);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const target = switch (try resolve(arena, app, target_name)) {
        .found => |t| t,
        .ambiguous => |windows| return server.errorResponse(c_alloc, "{s}", .{
            try target_lookup.ambiguityError(arena, target_name, windows),
        }),
        .not_found => return server.errorResponse(c_alloc, "pane '{s}' not found in registry", .{target_name}),
    };
    const w: *wk.GtkWidget = @ptrCast(target.window_().as(gtk.Widget));

    if (size_arg) |s| {
        var it = std.mem.splitScalar(u8, s, 'x');
        const rw = std.fmt.parseInt(c_int, it.next() orelse "", 10) catch 0;
        const rh = std.fmt.parseInt(c_int, it.next() orelse "", 10) catch 0;
        if (rw <= 0 or rh <= 0 or rw > 16384 or rh > 16384)
            return server.errorResponse(c_alloc, "--size must be <W>x<H>, each 1..16384", .{});
        wk.gtk_window_set_default_size(w, rw, rh);
    }

    var out: std.Io.Writer.Allocating = .init(c_alloc);
    defer out.deinit();
    std.json.Stringify.value(.{
        .success = true,
        .width = wk.gtk_widget_get_width(w),
        .height = wk.gtk_widget_get_height(w),
    }, .{}, &out.writer) catch return error.OutOfMemory;
    return c_alloc.dupe(u8, out.written());
}

const LabelWeight = struct {
    text: []const u8,
    weight: c_int,
    mapped: bool,
    /// The label's own CSS classes, then its parent's CSS node name and
    /// classes - what a style rule selects it by.
    classes: []const []const u8,
    parent: []const u8,
    parent_classes: []const []const u8,
};

fn cssClasses(arena: Allocator, w: *wk.GtkWidget) Allocator.Error![]const []const u8 {
    var list: std.ArrayList([]const u8) = .empty;
    const v = wk.gtk_widget_get_css_classes(w);
    defer wk.g_strfreev(v);
    if (v) |arr| {
        var i: usize = 0;
        while (arr[i]) |c| : (i += 1) try list.append(arena, try arena.dupe(u8, std.mem.span(c)));
    }
    return list.items;
}

fn collectLabelWeights(arena: Allocator, w: *wk.GtkWidget, out: *std.ArrayList(LabelWeight)) Allocator.Error!void {
    if (wk.g_type_check_instance_is_a(@ptrCast(w), wk.gtk_label_get_type()) != 0) {
        const desc = wk.pango_context_get_font_description(wk.gtk_widget_get_pango_context(w));
        const parent = wk.gtk_widget_get_parent(w);
        try out.append(arena, .{
            .text = try arena.dupe(u8, std.mem.span(wk.gtk_label_get_text(w))),
            .weight = if (desc) |d| wk.pango_font_description_get_weight(d) else 0,
            .mapped = wk.gtk_widget_get_mapped(w) != 0,
            .classes = try cssClasses(arena, w),
            .parent = if (parent) |p| try arena.dupe(u8, std.mem.span(wk.gtk_widget_get_css_name(p))) else "",
            .parent_classes = if (parent) |p| try cssClasses(arena, p) else &.{},
        });
    }
    var child = wk.gtk_widget_get_first_child(w);
    while (child) |c| : (child = wk.gtk_widget_get_next_sibling(c)) try collectLabelWeights(arena, c, out);
}

/// `label-weights --target=<pane> [--of=window|settings|guide]` (T3791):
/// every label in the target's window (or the open Settings window, or the
/// open shortcut guide), with the font weight its CSS computed (Pango's
/// scale: 400 regular, 600 semibold, 700 bold), whether it is mapped, and
/// the classes a rule selects it by. The harness has no screen to look at
/// stem widths on; this is the weight GTK will draw with.
fn labelWeightsSeam(app: Context, request: Request) Allocator.Error![]u8 {
    var target_arg: ?[]const u8 = null;
    var of: []const u8 = "window";
    for (request.arguments orelse &.{}) |arg| {
        if (std.mem.startsWith(u8, arg, "--target=")) target_arg = arg["--target=".len..];
        if (std.mem.startsWith(u8, arg, "--of=")) of = arg["--of=".len..];
    }
    var arena_state = std.heap.ArenaAllocator.init(c_alloc);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const root: *wk.GtkWidget = if (std.mem.eql(u8, of, "window")) root: {
        switch (try seamWindow(arena, app, target_arg, "label-weights")) {
            .window => |w| break :root @ptrCast(w.as(gtk.Widget)),
            .reply => |r| return r,
        }
    } else if (std.mem.eql(u8, of, "settings"))
        (@import("SettingsWindow.zig").current() orelse
            return server.errorResponse(c_alloc, "the Settings window is not open", .{})).window
    else if (std.mem.eql(u8, of, "guide"))
        (@import("ShortcutGuideWindow.zig").current() orelse
            return server.errorResponse(c_alloc, "the shortcut guide is not open", .{})).window
    else
        return server.errorResponse(c_alloc, "--of must be window, settings or guide", .{});

    var labels: std.ArrayList(LabelWeight) = .empty;
    try collectLabelWeights(arena, root, &labels);
    var out: std.Io.Writer.Allocating = .init(arena);
    std.json.Stringify.value(.{ .success = true, .labels = labels.items }, .{}, &out.writer) catch return error.OutOfMemory;
    return c_alloc.dupe(u8, out.written());
}

/// The target pane's window for a seam that acts on a window, or the error
/// reply to send instead.
fn seamWindow(arena: Allocator, app: Context, target_arg: ?[]const u8, verb: []const u8) Allocator.Error!union(enum) { window: *Window, reply: []u8 } {
    const target_name = target_arg orelse
        return .{ .reply = try server.errorResponse(c_alloc, "--target is required for {s}", .{verb}) };
    return switch (try resolve(arena, app, target_name)) {
        .found => |t| .{ .window = t.window_() },
        .ambiguous => |windows| .{ .reply = try server.errorResponse(c_alloc, "{s}", .{
            try target_lookup.ambiguityError(arena, target_name, windows),
        }) },
        .not_found => .{ .reply = try server.errorResponse(c_alloc, "pane '{s}' not found in registry", .{target_name}) },
    };
}

/// `enabled` is the item's action state as the open menu reads it: a
/// `hidden-when: action-disabled` row (T3691's Background Update Ready…) is
/// on screen exactly when it is true. Null for an item with no `app.`/`win.`
/// action.
const MenuEntry = struct {
    label: []const u8,
    action: ?[]const u8,
    section: usize,
    enabled: ?bool = null,
    /// The item's string target (T3789: a shell row's path), or null.
    target: ?[]const u8 = null,
    /// The label of the submenu holding the item (T3789), or null for a
    /// top-level item.
    submenu: ?[]const u8 = null,
    /// The label of the section holding the item, when it has one (T3789:
    /// the dropdown's "New Tab" / "New Split").
    section_label: ?[]const u8 = null,
};

fn menuActionEnabled(window: *Window, detailed: []const u8) ?bool {
    var buf: [128]u8 = undefined;
    if (std.mem.startsWith(u8, detailed, "app.")) {
        const name = std.fmt.bufPrintZ(&buf, "{s}", .{detailed["app.".len..]}) catch return null;
        const group = Application.default().as(gio.ActionGroup);
        if (group.hasAction(name.ptr) == 0) return null;
        return group.getActionEnabled(name.ptr) != 0;
    }
    if (std.mem.startsWith(u8, detailed, "win.")) {
        const name = std.fmt.bufPrintZ(&buf, "{s}", .{detailed["win.".len..]}) catch return null;
        const group = window.as(gio.ActionGroup);
        if (group.hasAction(name.ptr) == 0) return null;
        return group.getActionEnabled(name.ptr) != 0;
    }
    return null;
}

/// Every item of `menu`, sections flattened in order (`section` counts them).
/// A submenu is listed as its own item, then its items follow carrying its
/// label in `submenu` (T3789).
fn collectMenu(arena: Allocator, menu: *gio.MenuModel, out: *std.ArrayList(MenuEntry), section: *usize) Allocator.Error!void {
    try collectMenuIn(arena, menu, out, section, null, null);
}

/// A menu item's string attribute `name`, or null when it has none (or
/// one of another type: `getString` on a non-string is a GLib critical).
fn menuStringAttr(arena: Allocator, menu: *gio.MenuModel, idx: c_int, name: [*:0]const u8) Allocator.Error!?[]const u8 {
    const v = menu.getItemAttributeValue(idx, name, null) orelse return null;
    defer v.unref();
    if (!std.mem.eql(u8, std.mem.span(v.getTypeString()), "s")) return null;
    return try arena.dupe(u8, std.mem.span(v.getString(null)));
}

fn collectMenuIn(
    arena: Allocator,
    menu: *gio.MenuModel,
    out: *std.ArrayList(MenuEntry),
    section: *usize,
    submenu: ?[]const u8,
    section_label: ?[]const u8,
) Allocator.Error!void {
    const n: usize = @intCast(@max(menu.getNItems(), 0));
    for (0..n) |i| {
        const idx: c_int = @intCast(i);
        if (menu.getItemLink(idx, "section")) |sub| {
            defer sub.unref();
            section.* += 1;
            const sl = try menuStringAttr(arena, menu, idx, "label");
            try collectMenuIn(arena, sub, out, section, submenu, sl);
            continue;
        }
        const label = try menuStringAttr(arena, menu, idx, "label") orelse continue;
        try out.append(arena, .{
            .label = label,
            .action = try menuStringAttr(arena, menu, idx, "action"),
            .section = section.*,
            .target = try menuStringAttr(arena, menu, idx, "target"),
            .submenu = submenu,
            .section_label = section_label,
        });
        if (menu.getItemLink(idx, "submenu")) |sub| {
            defer sub.unref();
            try collectMenuIn(arena, sub, out, section, label, null);
        }
    }
}

/// `main-menu --target=<pane> [--menu=main|split] [--submenu=<label>]
/// [--activate=<label>]` (T3640): the target window's main menu
/// (window.blp's `main_menu`, which both its menu buttons show;
/// `--menu=split` the new-tab split buttons' dropdown instead, T3789) as
/// `items[]` of label, action, target, section and submenu, and with
/// `--activate` the item with that label (inside `--submenu`'s submenu when
/// given) activated, with its target, the way the open menu activates it:
/// its action name resolved from the window (`gtk_widget_activate_action`),
/// so an `app.` item reaches the application's action group through the
/// window's muxer exactly as a click does. The harness has no seat to open
/// the popover itself.
fn mainMenuSeam(app: Context, request: Request) Allocator.Error![]u8 {
    var target_arg: ?[]const u8 = null;
    var activate_arg: ?[]const u8 = null;
    var menu_arg: []const u8 = "main";
    var submenu_arg: ?[]const u8 = null;
    for (request.arguments orelse &.{}) |arg| {
        if (std.mem.startsWith(u8, arg, "--target=")) target_arg = arg["--target=".len..];
        if (std.mem.startsWith(u8, arg, "--activate=")) activate_arg = arg["--activate=".len..];
        if (std.mem.startsWith(u8, arg, "--menu=")) menu_arg = arg["--menu=".len..];
        if (std.mem.startsWith(u8, arg, "--submenu=")) submenu_arg = arg["--submenu=".len..];
    }
    const split_menu = if (std.mem.eql(u8, menu_arg, "split"))
        true
    else if (std.mem.eql(u8, menu_arg, "main"))
        false
    else
        return server.errorResponse(c_alloc, "unknown --menu '{s}' (main or split)", .{menu_arg});
    var arena_state = std.heap.ArenaAllocator.init(c_alloc);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const window = switch (try seamWindow(arena, app, target_arg, "main-menu")) {
        .window => |w| w,
        .reply => |r| return r,
    };

    // What opening a menu does first (T3789): re-check which rows apply.
    window.seamSyncActions();

    var items: std.ArrayList(MenuEntry) = .{};
    var section: usize = 0;
    try collectMenu(arena, if (split_menu) window.seamSplitMenu() else window.seamMainMenu(), &items, &section);
    for (items.items) |*it| {
        if (it.action) |a| it.enabled = menuActionEnabled(window, a);
    }

    var activated: ?bool = null;
    if (activate_arg) |want| {
        const item = for (items.items) |it| {
            if (!std.mem.eql(u8, it.label, want)) continue;
            if (submenu_arg) |sm| {
                const in = it.submenu orelse continue;
                if (!std.mem.eql(u8, in, sm)) continue;
            }
            break it;
        } else return server.errorResponse(c_alloc, "the {s} menu has no item '{s}'", .{ menu_arg, want });
        const action = item.action orelse
            return server.errorResponse(c_alloc, "{s} menu item '{s}' has no action", .{ menu_arg, want });
        // A disabled row is hidden (`hidden-when`) or greyed: a click
        // cannot reach it, so neither does the seam.
        if (item.enabled == false) {
            activated = false;
        } else {
            const param: ?*glib.Variant = if (item.target) |t|
                glib.Variant.newString((try arena.dupeZ(u8, t)).ptr)
            else
                null;
            activated = window.as(gtk.Widget).activateActionVariant(try arena.dupeZ(u8, action), param) != 0;
        }
    }

    var out: std.Io.Writer.Allocating = .init(c_alloc);
    defer out.deinit();
    std.json.Stringify.value(.{
        .success = true,
        .data = .{ .items = items.items, .activated = activated },
    }, .{}, &out.writer) catch return error.OutOfMemory;
    return c_alloc.dupe(u8, out.written());
}

/// `command-palette --target=<pane> [--op=state|open|close|run|escape]
/// [--query=<text>] [--title=<row title>]` (T3640): the target window's
/// command palette. `open`/`close` toggle it through `win.toggle-command-
/// palette` (its keybind's and menu item's action); `--query` types into its
/// search field; `run` activates the shown row titled `--title` the way a
/// click on it does (the palette closes and emits `trigger`). The reply is
/// `open`, `pending` (the incremental filter has not finished: read again)
/// and the shown rows' `title`/`action_key`. `escape` presses Escape in the
/// search field, and `shell_step` names the "... with Shell" row whose shell
/// list is up (T3737).
fn commandPaletteSeam(app: Context, request: Request) Allocator.Error![]u8 {
    var target_arg: ?[]const u8 = null;
    var op: []const u8 = "state";
    var query: ?[]const u8 = null;
    var title: ?[]const u8 = null;
    for (request.arguments orelse &.{}) |arg| {
        if (std.mem.startsWith(u8, arg, "--target=")) target_arg = arg["--target=".len..];
        if (std.mem.startsWith(u8, arg, "--op=")) op = arg["--op=".len..];
        if (std.mem.startsWith(u8, arg, "--query=")) query = arg["--query=".len..];
        if (std.mem.startsWith(u8, arg, "--title=")) title = arg["--title=".len..];
    }
    var arena_state = std.heap.ArenaAllocator.init(c_alloc);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const window = switch (try seamWindow(arena, app, target_arg, "command-palette")) {
        .window => |w| w,
        .reply => |r| return r,
    };
    const widget = window.as(gtk.Widget);

    const is_open = struct {
        fn f(w: *Window) bool {
            const p = w.seamCommandPalette() orelse return false;
            defer p.unref();
            return p.seamIsOpen();
        }
    }.f;
    var ran: ?bool = null;
    if (std.mem.eql(u8, op, "open")) {
        if (!is_open(window)) _ = widget.activateAction("win.toggle-command-palette", null);
    } else if (std.mem.eql(u8, op, "close")) {
        if (is_open(window)) _ = widget.activateAction("win.toggle-command-palette", null);
    } else if (!std.mem.eql(u8, op, "state") and !std.mem.eql(u8, op, "run") and !std.mem.eql(u8, op, "escape")) {
        return server.errorResponse(c_alloc, "unknown --op '{s}'", .{op});
    }

    // A closed palette frees itself (its dialog's `closed` drops the last
    // ref), so no palette is a closed one, not an error - unless the request
    // needs one to act on.
    const palette = window.seamCommandPalette() orelse {
        if (query != null or std.mem.eql(u8, op, "run") or std.mem.eql(u8, op, "escape"))
            return server.errorResponse(c_alloc, "the command palette is not open", .{});
        return c_alloc.dupe(u8, "{\"success\":true,\"data\":{\"open\":false,\"pending\":false,\"ran\":null,\"shell_step\":null,\"rows\":[]}}");
    };
    defer palette.unref();
    // `escape` (T3737): Escape in the search field - out of a "... with
    // Shell" row's shell list back to the commands, else the palette closes.
    if (std.mem.eql(u8, op, "escape")) palette.seamEscape();
    if (query) |q| palette.seamSetQuery(try arena.dupeZ(u8, q));

    if (std.mem.eql(u8, op, "run")) {
        const want = title orelse return server.errorResponse(c_alloc, "--title=<row title> is required for --op=run", .{});
        if (!palette.seamIsOpen()) return server.errorResponse(c_alloc, "the command palette is not open", .{});
        if (palette.seamFilterPending()) return server.errorResponse(c_alloc, "the palette is still filtering; read again", .{});
        const pos = for (0..palette.seamVisibleCount()) |i| {
            const row = palette.seamVisibleAt(i) orelse continue;
            if (std.mem.eql(u8, row.title, want)) break i;
        } else return server.errorResponse(c_alloc, "the palette shows no row titled '{s}'", .{want});
        palette.seamActivate(pos);
        ran = true;
    }

    const Row = struct { title: []const u8, action_key: ?[]const u8 };
    var rows: std.ArrayList(Row) = .{};
    for (0..palette.seamVisibleCount()) |i| {
        const row = palette.seamVisibleAt(i) orelse continue;
        try rows.append(arena, .{
            .title = try arena.dupe(u8, row.title),
            .action_key = if (row.action_key) |k| try arena.dupe(u8, k) else null,
        });
    }
    var out: std.Io.Writer.Allocating = .init(c_alloc);
    defer out.deinit();
    std.json.Stringify.value(.{
        .success = true,
        .data = .{
            .open = palette.seamIsOpen(),
            .pending = palette.seamFilterPending(),
            .ran = ran,
            // T3737: the "... with Shell" step on show (its row key), else null.
            .shell_step = palette.seamShellStep(),
            .rows = rows.items,
        },
    }, .{}, &out.writer) catch return error.OutOfMemory;
    return c_alloc.dupe(u8, out.written());
}

/// `close-dialog --target=<pane|window> [--op=pane|tab|window]
/// [--answer=disconnect|close|cancel]` (T3563): start an INTERACTIVE close
/// the way the pane keybind, a tab's x or the window's x does (`--op`), then
/// report the close confirmation up over the target's window - whether there
/// is one, whether it offers Disconnect, its body - and optionally answer it
/// as a press of that button would. Wayland gives the headless harness no
/// pointer to click a dialog with.
fn closeDialogSeam(app: Context, request: Request) Allocator.Error![]u8 {
    var target_arg: ?[]const u8 = null;
    var op_arg: ?[]const u8 = null;
    var answer_arg: ?[]const u8 = null;
    for (request.arguments orelse &.{}) |arg| {
        if (std.mem.startsWith(u8, arg, "--target=")) target_arg = arg["--target=".len..];
        if (std.mem.startsWith(u8, arg, "--op=")) op_arg = arg["--op=".len..];
        if (std.mem.startsWith(u8, arg, "--answer=")) answer_arg = arg["--answer=".len..];
    }
    const target_name = target_arg orelse return server.errorResponse(c_alloc, "--target is required for close-dialog", .{});
    // A dialog answered in the same main-loop turn that presented it never
    // leaves the window's dialog stack: start the close and answer it in two
    // requests, as a person would.
    if (op_arg != null and answer_arg != null)
        return server.errorResponse(c_alloc, "close-dialog: --op and --answer go in separate requests", .{});
    var arena_state = std.heap.ArenaAllocator.init(c_alloc);
    defer arena_state.deinit();
    const target = switch (try resolve(arena_state.allocator(), app, target_name)) {
        .found => |t| t,
        .ambiguous => |windows| return server.errorResponse(c_alloc, "{s}", .{
            try target_lookup.ambiguityError(arena_state.allocator(), target_name, windows),
        }),
        .not_found => return server.errorResponse(c_alloc, "'{s}' not found in registry", .{target_name}),
    };
    const window = target.window_();
    if (op_arg) |op| {
        if (std.mem.eql(u8, op, "window")) {
            // T3652: the TARGET's own close, as its close button would ask
            // (a request on the shared toplevel would close the workspace
            // on show instead). `--op=frame` is the toplevel's close button.
            window.requestClose();
        } else if (std.mem.eql(u8, op, "frame")) {
            const t = @import("Workspaces.zig").physical() orelse window;
            t.as(gtk.Window).close();
        } else if (std.mem.eql(u8, op, "tab")) {
            const tab = window.getSelectedTab() orelse
                return server.errorResponse(c_alloc, "the window has no tab", .{});
            const tab_view = window.getTabView();
            tab_view.closePage(tab_view.getPage(tab.as(gtk.Widget)));
        } else if (std.mem.eql(u8, op, "pane")) {
            const surface = target.surface() orelse
                return server.errorResponse(c_alloc, "--op=pane needs a pane --target", .{});
            surface.close();
        } else return server.errorResponse(c_alloc, "--op must be pane, tab, window or frame", .{});
    }
    const Rep = struct {
        success: bool = true,
        open: bool,
        disconnect: bool = false,
        body: []const u8 = "",
        answered: ?[]const u8 = null,
        /// What the dialog closes: app, tab, window or surface.
        scope: ?[]const u8 = null,
        /// Some OTHER dialog is up over the window (its type name).
        other: ?[]const u8 = null,
    };
    var rep: Rep = .{ .open = false };
    if (window.openCloseConfirmation() == null) if (window.openDialogTypeName()) |n| {
        rep.other = n;
    };
    if (window.openCloseConfirmation()) |dialog| {
        rep.open = true;
        rep.disconnect = dialog.offersDisconnect();
        rep.scope = dialog.scopeName();
        rep.body = try arena_state.allocator().dupe(u8, std.mem.span(dialog.bodyText()));
        if (answer_arg) |a| {
            const id: [*:0]const u8 = if (std.mem.eql(u8, a, "disconnect"))
                "disconnect"
            else if (std.mem.eql(u8, a, "close"))
                "close"
            else if (std.mem.eql(u8, a, "cancel"))
                "cancel"
            else
                return server.errorResponse(c_alloc, "--answer must be disconnect, close or cancel", .{});
            log.info("close-dialog target={s}: answering {s}", .{ target_name, a });
            dialog.answer(id);
            rep.answered = a;
        }
    }
    var out: std.Io.Writer.Allocating = .init(c_alloc);
    defer out.deinit();
    std.json.Stringify.value(rep, .{}, &out.writer) catch return error.OutOfMemory;
    return c_alloc.dupe(u8, out.written());
}

/// `title-dialog --target=<pane|window> [--text=<title>] [--answer=ok|cancel]`
/// (T3837): the title prompt up over the target's window - Change Terminal,
/// Tab or Window Title - as `open`, `target` (surface, tab or window),
/// `heading` and the entry's `text`. `--text` replaces what the entry holds,
/// as typing over its selected text does, and `--answer` presses OK or
/// Cancel. Open the prompt in an earlier request (`main-menu --activate`
/// or `press-key`): one presented and answered in the same main-loop turn
/// never finishes presenting. `other` names any other dialog that is up.
fn titleDialogSeam(app: Context, request: Request) Allocator.Error![]u8 {
    var target_arg: ?[]const u8 = null;
    var text_arg: ?[]const u8 = null;
    var answer_arg: ?[]const u8 = null;
    for (request.arguments orelse &.{}) |arg| {
        if (std.mem.startsWith(u8, arg, "--target=")) target_arg = arg["--target=".len..];
        if (std.mem.startsWith(u8, arg, "--text=")) text_arg = arg["--text=".len..];
        if (std.mem.startsWith(u8, arg, "--answer=")) answer_arg = arg["--answer=".len..];
    }
    var arena_state = std.heap.ArenaAllocator.init(c_alloc);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const window = switch (try seamWindow(arena, app, target_arg, "title-dialog")) {
        .window => |w| w,
        .reply => |r| return r,
    };
    const Rep = struct {
        success: bool = true,
        open: bool = false,
        target: ?[]const u8 = null,
        heading: ?[]const u8 = null,
        text: ?[]const u8 = null,
        answered: ?[]const u8 = null,
        other: ?[]const u8 = null,
    };
    var rep: Rep = .{};
    if (window.openTitleDialog()) |dialog| {
        rep.open = true;
        rep.target = @tagName(dialog.targetOf());
        rep.heading = std.mem.span(dialog.targetOf().title());
        if (text_arg) |t| dialog.typeText(try arena.dupeZ(u8, t));
        rep.text = try arena.dupe(u8, dialog.entryText());
        if (answer_arg) |a| {
            const id: [*:0]const u8 = if (std.mem.eql(u8, a, "ok"))
                "ok"
            else if (std.mem.eql(u8, a, "cancel"))
                "cancel"
            else
                return server.errorResponse(c_alloc, "--answer must be ok or cancel", .{});
            log.info("title-dialog target={s}: answering {s} text={s}", .{ target_arg.?, a, rep.text.? });
            dialog.answer(id);
            rep.answered = a;
        }
    } else {
        if (text_arg != null or answer_arg != null)
            return server.errorResponse(c_alloc, "title-dialog: no title prompt is open", .{});
        rep.other = window.openDialogTypeName();
    }
    var out: std.Io.Writer.Allocating = .init(c_alloc);
    defer out.deinit();
    std.json.Stringify.value(rep, .{}, &out.writer) catch return error.OutOfMemory;
    return c_alloc.dupe(u8, out.written());
}

/// `press-key --target=<pane> --key=<trigger>` (T3384): one press and release
/// of a key chord (`ctrl+shift+z`, the keybind syntax) on a terminal pane, fed
/// through its core `keyCallback` - so the configured binding table decides
/// what it does, exactly as a real key would. Wayland has no global input
/// injection and the headless harness has no seat, so this is how a Linux
/// test reaches a keyboard-only action (undo, redo). Reply: `effect` is the
/// press's `InputEffect` (`consumed`, `ignored`, `closed`).
fn pressKey(app: Context, request: Request) Allocator.Error![]u8 {
    var target_arg: ?[]const u8 = null;
    var key_arg: ?[]const u8 = null;
    for (request.arguments orelse &.{}) |arg| {
        if (std.mem.startsWith(u8, arg, "--target=")) target_arg = arg["--target=".len..];
        if (std.mem.startsWith(u8, arg, "--key=")) key_arg = arg["--key=".len..];
    }
    const target_name = target_arg orelse return server.errorResponse(c_alloc, "--target is required for press-key", .{});
    const key_name = key_arg orelse return server.errorResponse(c_alloc, "--key is required for press-key", .{});
    const trigger = input.Binding.Trigger.parse(key_name) catch
        return server.errorResponse(c_alloc, "--key '{s}' is not a key chord", .{key_name});

    var arena_state = std.heap.ArenaAllocator.init(c_alloc);
    defer arena_state.deinit();
    const target = switch (try resolve(arena_state.allocator(), app, target_name)) {
        .found => |t| t,
        .ambiguous => |windows| return server.errorResponse(c_alloc, "{s}", .{
            try target_lookup.ambiguityError(arena_state.allocator(), target_name, windows),
        }),
        .not_found => return server.errorResponse(c_alloc, "pane '{s}' not found in registry", .{target_name}),
    };
    const surface = target.surface() orelse
        return server.errorResponse(c_alloc, "pane '{s}' is no longer alive", .{target_name});
    const core = surface.core() orelse
        return server.errorResponse(c_alloc, "pane '{s}' has no terminal to type into", .{target_name});

    var event: input.KeyEvent = .{ .action = .press, .mods = trigger.mods };
    switch (trigger.key) {
        .physical => |k| event.key = k,
        .unicode => |cp| event.unshifted_codepoint = cp,
        .catch_all => return server.errorResponse(c_alloc, "--key '{s}' names no key", .{key_name}),
    }
    const effect = core.keyCallback(event) catch |err|
        return server.errorResponse(c_alloc, "press-key failed ({s})", .{@errorName(err)});
    // The press may have closed the pane; only a surviving one gets its release.
    if (effect != .closed) {
        event.action = .release;
        _ = core.keyCallback(event) catch {};
    }
    log.info("press-key target={s} key={s} effect={s}", .{ target_name, key_name, @tagName(effect) });
    return std.fmt.allocPrint(c_alloc, "{{\"success\":true,\"effect\":\"{s}\"}}", .{@tagName(effect)});
}

/// The terminal pane a seam request names (`--target=`), or the error reply
/// that says why there is none.
const TerminalTarget = union(enum) {
    ok: struct { surface: *Surface, core: *CoreSurface },
    reply: []u8,
};

fn terminalTarget(app: Context, target_name: []const u8) Allocator.Error!TerminalTarget {
    var arena_state = std.heap.ArenaAllocator.init(c_alloc);
    defer arena_state.deinit();
    const target = switch (try resolve(arena_state.allocator(), app, target_name)) {
        .found => |t| t,
        .ambiguous => |windows| return .{ .reply = try server.errorResponse(c_alloc, "{s}", .{
            try target_lookup.ambiguityError(arena_state.allocator(), target_name, windows),
        }) },
        .not_found => return .{ .reply = try server.errorResponse(c_alloc, "pane '{s}' not found in registry", .{target_name}) },
    };
    const surface = target.surface() orelse
        return .{ .reply = try server.errorResponse(c_alloc, "pane '{s}' is no longer alive", .{target_name}) };
    const core = surface.core() orelse
        return .{ .reply = try server.errorResponse(c_alloc, "pane '{s}' has no terminal", .{target_name}) };
    return .{ .ok = .{ .surface = surface, .core = core } };
}

/// `pane-mouse --target=<pane> [--cell=<col>,<row>] [--mods=ctrl|shift|none]
/// [--button=press|release|click]` (T3565): the pointer the headless harness
/// does not have, over a terminal pane. `--cell` moves it to the CENTRE of
/// that viewport cell (0-based, converted through the pane's own cell size
/// and padding, so it lands where a real pointer over that glyph would),
/// delivered as a motion event with `--mods` held; `--button` then presses,
/// releases or clicks (press + release) the left button there with the same
/// mods. One request can do both, in that order; a drag is a press at one
/// cell and a release at another. Reply: `over_link` (the hover state a
/// link highlight and Copy URL key on) and the pixel position used.
fn paneMouse(app: Context, request: Request) Allocator.Error![]u8 {
    var target_arg: ?[]const u8 = null;
    var cell_arg: ?[]const u8 = null;
    var mods_arg: []const u8 = "none";
    var button_arg: ?[]const u8 = null;
    for (request.arguments orelse &.{}) |arg| {
        if (std.mem.startsWith(u8, arg, "--target=")) target_arg = arg["--target=".len..];
        if (std.mem.startsWith(u8, arg, "--cell=")) cell_arg = arg["--cell=".len..];
        if (std.mem.startsWith(u8, arg, "--mods=")) mods_arg = arg["--mods=".len..];
        if (std.mem.startsWith(u8, arg, "--button=")) button_arg = arg["--button=".len..];
    }
    const target_name = target_arg orelse return server.errorResponse(c_alloc, "--target is required for pane-mouse", .{});
    var mods: input.Mods = .{};
    if (std.mem.eql(u8, mods_arg, "ctrl")) {
        mods.ctrl = true;
    } else if (std.mem.eql(u8, mods_arg, "shift")) {
        mods.shift = true;
    } else if (!std.mem.eql(u8, mods_arg, "none")) {
        return server.errorResponse(c_alloc, "--mods must be ctrl, shift or none", .{});
    }

    const t = switch (try terminalTarget(app, target_name)) {
        .ok => |ok| ok,
        .reply => |r| return r,
    };

    if (cell_arg) |cell| {
        const comma = std.mem.indexOfScalar(u8, cell, ',') orelse
            return server.errorResponse(c_alloc, "--cell must be <col>,<row>", .{});
        const col = std.fmt.parseInt(u32, cell[0..comma], 10) catch
            return server.errorResponse(c_alloc, "--cell must be <col>,<row>", .{});
        const row = std.fmt.parseInt(u32, cell[comma + 1 ..], 10) catch
            return server.errorResponse(c_alloc, "--cell must be <col>,<row>", .{});
        const size = t.core.size;
        const corner = (renderer.Coordinate{ .grid = .{ .x = @intCast(col), .y = @intCast(row) } })
            .convert(.surface, size).surface;
        const pos: apprt.CursorPos = .{
            .x = @floatCast(corner.x + @as(f64, @floatFromInt(size.cell.width)) / 2),
            .y = @floatCast(corner.y + @as(f64, @floatFromInt(size.cell.height)) / 2),
        };
        if (!t.surface.testPointerMove(pos, mods))
            return server.errorResponse(c_alloc, "pane-mouse could not move the pointer", .{});
    }

    if (button_arg) |button| {
        const press = std.mem.eql(u8, button, "press") or std.mem.eql(u8, button, "click");
        const release = std.mem.eql(u8, button, "release") or std.mem.eql(u8, button, "click");
        if (!press and !release) return server.errorResponse(c_alloc, "--button must be press, release or click", .{});
        if (press) _ = t.core.mouseButtonCallback(.press, .left, mods) catch |err|
            return server.errorResponse(c_alloc, "pane-mouse press failed ({s})", .{@errorName(err)});
        if (release) _ = t.core.mouseButtonCallback(.release, .left, mods) catch |err|
            return server.errorResponse(c_alloc, "pane-mouse release failed ({s})", .{@errorName(err)});
    }

    const pos = t.surface.getCursorPos();
    log.info("pane-mouse target={s} x={d} y={d} over_link={}", .{ target_name, pos.x, pos.y, t.core.mouse.over_link });
    return std.fmt.allocPrint(c_alloc, "{{\"success\":true,\"over_link\":{},\"x\":{d},\"y\":{d}}}", .{
        t.core.mouse.over_link, pos.x, pos.y,
    });
}

/// `read-clipboard --target=<pane> --out=<file> [--primary]` (T3565): read
/// back what a copy in that pane offered - the standard clipboard, or with
/// `--primary` the PRIMARY selection copy-on-select fills - from the same
/// `GdkClipboard` the copy set (`Surface.testClipboard`). The headless Weston
/// the tests run in has no seat, so no OTHER Wayland client can be offered a
/// selection there at all; this is the reader that remains. GDK reads are
/// asynchronous and this runs on the main loop, so the reply only says the
/// read started: the text lands in `<out>` (written beside it and renamed
/// into place, so a waiter never sees half of it), or `<out>.err` with the
/// reason.
fn readClipboard(app: Context, request: Request) Allocator.Error![]u8 {
    var target_arg: ?[]const u8 = null;
    var out_arg: ?[]const u8 = null;
    var primary = false;
    for (request.arguments orelse &.{}) |arg| {
        if (std.mem.startsWith(u8, arg, "--target=")) target_arg = arg["--target=".len..];
        if (std.mem.startsWith(u8, arg, "--out=")) out_arg = arg["--out=".len..];
        if (std.mem.eql(u8, arg, "--primary")) primary = true;
    }
    const target_name = target_arg orelse return server.errorResponse(c_alloc, "--target is required for read-clipboard", .{});
    const out = out_arg orelse return server.errorResponse(c_alloc, "--out is required for read-clipboard", .{});
    if (out.len == 0 or out[0] != '/') return server.errorResponse(c_alloc, "--out must be an absolute path", .{});

    const t = switch (try terminalTarget(app, target_name)) {
        .ok => |ok| ok,
        .reply => |r| return r,
    };
    const clipboard = t.surface.testClipboard(if (primary) .selection else .standard) orelse
        return server.errorResponse(c_alloc, "the pane has no clipboard", .{});

    const path = try c_alloc.dupeZ(u8, out);
    clipboard.readTextAsync(null, readClipboardDone, path.ptr);
    log.info("read-clipboard target={s} primary={} local={} -> {s}", .{ target_name, primary, clipboard.isLocal() != 0, out });
    return std.fmt.allocPrint(c_alloc, "{{\"success\":true,\"started\":true,\"local\":{}}}", .{clipboard.isLocal() != 0});
}

/// `settings --op=<op>` (T3569): the Settings window, by the op names
/// win32's `ipc_settings.zig` uses, so the two acceptance scripts read
/// alike. Every op calls what the window's own signal handlers call.
///
///   --op=action                  perform `open_config` (the app action)
///   --op=state [--key=<k>]       open?, file, query, row count, and one key
///   --op=search --value=<q>      typing in the search field: the results
///                                page (T3760) - state's `search` lists its
///                                sections, keys and the drawn headings
///   --op=search-link --index=<i> click result section i's "<Page> >" link
///   --op=search-stop             Esc in the search field
///   --op=set --key=<k> --value=<v>   typing in the row + Return
///   --op=reset --key=<k>         the row's Reset button
///   --op=close                   the window's close button
///
/// The curated pages (T3631). Each op moves the row's WIDGET, and the
/// widget's own signal writes - so a test proves the wiring, not a shortcut
/// around it; the reply then reads the widgets back:
///
///   --page=<id> / --filter=all|changed|uncovered   on any op: a sidebar
///                                click / the All Settings filter dropdown
///   --op=toggle --key=<k>        flip the switch
///   --op=choose --key=<k> --value=<v>   pick the popup item ("" = unset;
///                                a shell row types anything else into Other...)
///   --op=step --key=<k> --value=up|down  one spin-row arrow
///   --op=slide --key=<k> --value=<n>     drag the slider (written on settle)
///   --op=flag --key=<k> --value=<flag>:true|false   one flag's switch
///   --op=text --key=<k> --value=<v>      type into a curated text row + Return
///   --op=curated-reset --key=<k> the row's reset button
///   --op=reveal --key=<k>        All Settings' "<Page> >" link
///
/// List keys (T3632), Mac's `ListControl` - chips and an "add a value" field:
///
///   --op=add --key=<k> --value=<v>     All Settings: type into the list
///                                row's field + Return (the row must be
///                                listed: --op=search first), win32's op name
///   --op=remove --key=<k> --index=<i>  All Settings: the i-th chip's x
///   --op=list-add / --op=list-remove   the same on a curated list row
///                                (on the Font row: its fallback chips, so
///                                index 0 is the file's SECOND value)
///   --op=choose --key=font-family --value=<family>   the Font picker (T3765);
///                                "" is Default; its "choices" are the items
///   state's "key" adds "list": {chips[],field,in_effect,removable} for an
///   All Settings list row as drawn, and a curated list row "field"; the
///   Font row adds "fallback" ("+N fallback" or null), "fallback_tooltip"
///   and "fallback_chips"
/// Advanced > Config file and the change toast (T3633), win32's op names;
/// each clicks the button the window draws:
///
///   --op=open_editor / reveal_file     the file row's two buttons
///   --op=open_source --index=<i>       the i-th other file's Open
///   --op=backups_folder                Restore...'s "Show Backups in Folder"
///   --op=current_file                  open / close the Current file row
///   --op=restore-ask --index=<i>       pick Restore...'s i-th backup: the
///                                      confirmation opens ("confirm" in state)
///   --op=restore-answer --value=restore|cancel   answer it
///   --op=restore --index=<i>           the confirmed half, directly
///   --op=undo / show_change / dismiss  the toast's Undo, Show Change, x
///   --op=toast_ms --value=<ms>         the toast's untouched lifetime
///   state adds "advanced":{path,display,title,target,link,error,file_error,
///   sources:[{path,name,kind,drawn,note}],backups:[{path,label}],menu[],
///   backed_up,backups_note,show_file,current_file,last_shell,confirm,undo},
///   "toast" ({message,detail,removed,added,expanded,refused,leaving,shown,
///   drawn:{message,detail,show,diff[],refused}} or null) and "toast_motion"
///   ({animates,leaving,shown,completed,instant,frames[]}: the alphas the
///   last timed exit painted)
///
/// Sessions & Agent and Remote Machines (T3635) - showing the page
/// (--page=session / --page=remote) is what re-reads them, as on Mac:
///
///   --op=host_settings --value=<device id>   click that row's Host Settings...
///   --op=host-settings-fill --key=working_directory|shell --value=<text>
///   --op=host-settings-preset --index=<i>    pick the shell field's i-th preset
///   --op=host-settings-answer --value=save|cancel   (a separate request
///                                from the one that opened it)
///   state adds "live":{agent:{running,pid,running_build,bundled_build,
///   socket,caption,drawn:{status,dot,running_build,bundled,socket,titles[]}},
///   remote:{snapped,fetching,fetched,account,email,title,caption,drawn,
///   machines:[{id,name,presence,working_directory,shell,caption,
///   drawn:{title,caption,dot,button}}],rows_drawn},host_dialog,
///   host_last_answer}
///
/// Appearance's theme picker and live preview (T3636), win32's op names:
///
///   --op=theme-mode --value=true|false   click Light & dark themes / One theme
///   --op=theme-tab --value=light|dark    click a tab
///   --op=theme-filter --value=<text>     type into the filter field
///   --op=theme-all                       click "All N <kind> themes..."
///   --op=theme-tile --value=<name>       click that drawn tile
///   --op=theme-pick --key=light|dark --value=<name>   pick for a slot
///                                        directly (no tile needed)
///   state adds "theme":{follows,light,dark,mismatch,light_count,dark_count,
///   load_ms,system_dark,editable,tab,filter,show_all,selected,kind_total,
///   matched,more,tiles[],catalog:[{name,light,user,background}],drawn:{
///   follow_active,one_active,mode_sensitive,use_caption,tab_labels[],
///   tab_active,tab_caption,filter,notices[],tiles:[{name,light,picked,
///   sensitive,background,rect,name_rect}],scale,all,empty}} and "preview":{theme,from_catalog,
///   background,foreground,cursor_color,family,size,opacity,pad_x,pad_y,
///   elevated,ligatures,cursor_style,blink,cursor_opacity,caption,drawn:{
///   caption,term_rule,elevated,lines[],text_margin,mapped,blinking,
///   term_rect,desk_rect}} - each rect [x,y,w,h] in the window's logical px,
///   where --op=shot drew it (T3769)
///
///   --op=shot --path=<file.png>   the window from its own render (T3769,
///                                win32's shot); the reply is the state
///
///   state adds "page", "visible_page", "filter", "pages":[{id,title,count}],
///   "groups":[{page,title,drawn}] and, with --key, "key.curated":
///   {page,label,kind,display,expected,dot,reset,sensitive,enabled,subtitle,
///    choices[],other_visible}
fn settingsSeam(app: Context, request: Request) Allocator.Error![]u8 {
    const SettingsWindow = @import("SettingsWindow.zig");
    var op: []const u8 = "state";
    var key: ?[]const u8 = null;
    var val: ?[]const u8 = null;
    var page_arg: ?[]const u8 = null;
    var filter_arg: ?[]const u8 = null;
    var index_arg: usize = 0;
    var shot_path: ?[]const u8 = null;
    for (request.arguments orelse &.{}) |arg| {
        if (std.mem.startsWith(u8, arg, "--path=")) shot_path = arg["--path=".len..];
        if (std.mem.startsWith(u8, arg, "--index=")) index_arg = std.fmt.parseInt(usize, arg["--index=".len..], 10) catch
            return server.errorResponse(c_alloc, "--index must be a non-negative integer", .{});
        if (std.mem.startsWith(u8, arg, "--op=")) op = arg["--op=".len..];
        if (std.mem.startsWith(u8, arg, "--key=")) key = arg["--key=".len..];
        if (std.mem.startsWith(u8, arg, "--value=")) val = arg["--value=".len..];
        if (std.mem.startsWith(u8, arg, "--page=")) page_arg = arg["--page=".len..];
        if (std.mem.startsWith(u8, arg, "--filter=")) filter_arg = arg["--filter=".len..];
    }

    var ok: ?bool = null;
    if (SettingsWindow.current()) |w| {
        if (page_arg) |p| {
            const id = std.meta.stringToEnum(SettingsWindow.PageId, p) orelse
                return server.errorResponse(c_alloc, "no page named '{s}'", .{p});
            if (!w.setPage(id)) return server.errorResponse(c_alloc, "the window does not show page '{s}'", .{p});
        }
        if (filter_arg) |f| w.setFilter(std.meta.stringToEnum(SettingsWindow.Filter, f) orelse
            return server.errorResponse(c_alloc, "--filter must be all, changed or uncovered", .{}));
    }
    const gestures = [_][]const u8{ "toggle", "choose", "step", "slide", "flag", "text", "curated-reset", "reveal", "add", "remove", "list-add", "list-remove", "color", "color-use", "folder-choose", "folder-answer" };
    var is_gesture = false;
    for (gestures) |g| is_gesture = is_gesture or std.mem.eql(u8, op, g);
    if (std.mem.eql(u8, op, "action")) {
        _ = app.performAction(.app, .open_config, {}) catch |err|
            return server.errorResponse(c_alloc, "open_config failed: {}", .{err});
    } else if (std.mem.eql(u8, op, "close")) {
        if (SettingsWindow.current()) |w| w.close();
    } else if (is_gesture) {
        const w = SettingsWindow.current() orelse
            return server.errorResponse(c_alloc, "the Settings window is not open", .{});
        const k = key orelse return server.errorResponse(c_alloc, "--key is required for --op={s}", .{op});
        const v = val orelse "";
        const result: SettingsWindow.GestureError!void = if (std.mem.eql(u8, op, "toggle"))
            w.gestureToggle(k)
        else if (std.mem.eql(u8, op, "choose"))
            w.gestureChoose(k, v)
        else if (std.mem.eql(u8, op, "step"))
            w.gestureStep(k, if (std.mem.eql(u8, v, "down")) -1 else 1)
        else if (std.mem.eql(u8, op, "slide"))
            w.gestureSlide(k, std.fmt.parseFloat(f64, v) catch return server.errorResponse(c_alloc, "--value=<number> is required for --op=slide", .{}))
        else if (std.mem.eql(u8, op, "flag")) blk: {
            const colon = std.mem.indexOfScalar(u8, v, ':') orelse return server.errorResponse(c_alloc, "--value must be <flag>:true|false", .{});
            break :blk w.gestureFlag(k, v[0..colon], std.mem.eql(u8, v[colon + 1 ..], "true"));
        } else if (std.mem.eql(u8, op, "text"))
            w.gestureText(k, v)
        else if (std.mem.eql(u8, op, "curated-reset"))
            w.gestureReset(k)
        else if (std.mem.eql(u8, op, "add"))
            w.gestureRowAdd(k, v)
        else if (std.mem.eql(u8, op, "remove"))
            w.gestureRowRemove(k, index_arg)
        else if (std.mem.eql(u8, op, "list-add"))
            w.gestureListAdd(k, v)
        else if (std.mem.eql(u8, op, "list-remove"))
            w.gestureListRemove(k, index_arg)
        else if (std.mem.eql(u8, op, "color"))
            w.gestureColor(k, settings_controls.parseHex(v) orelse
                return server.errorResponse(c_alloc, "--value=#rrggbb is required for --op=color", .{}))
        else if (std.mem.eql(u8, op, "color-use"))
            w.gestureColorUse(k)
        else if (std.mem.eql(u8, op, "folder-choose"))
            w.gestureFolderChoose(k)
        else if (std.mem.eql(u8, op, "folder-answer"))
            w.gestureFolderAnswer(if (std.mem.eql(u8, v, "cancel")) null else v)
        else if (w.reveal(k)) {} else error.NotCurated;
        result catch |err| return server.errorResponse(c_alloc, "--op={s} on '{s}': {s}", .{ op, k, switch (err) {
            error.NotCurated => "no curated row has that key on a page this window shows",
            error.WrongControl => "that row is not drawn with this control",
            error.BadValue => "that row has no such value",
            error.NotListed => "All Settings does not list that key as a list row (search for it first)",
            error.NotOpen => "no Choose Folder dialog is open (--op=folder-choose first)",
        } });
        // The write (and its redraw) run now, so the reply reads the result.
        w.flush();
        ok = w.problem(k) == null;
    } else if (liveOp(op)) {
        const HostSettingsDialog = @import("HostSettingsDialog.zig");
        const w = SettingsWindow.current() orelse
            return server.errorResponse(c_alloc, "the Settings window is not open", .{});
        if (std.mem.eql(u8, op, "host_settings")) {
            // Click the machine row's Host Settings... (by device id).
            const id = val orelse return server.errorResponse(c_alloc, "--value=<device id> is required", .{});
            const i = w.live.indexOf(id) orelse return server.errorResponse(c_alloc, "no machine row has id '{s}'", .{id});
            ok = w.live.clickHostSettings(i);
        } else if (std.mem.eql(u8, op, "new_remote_window")) {
            // Click the account row's New Remote Window... (T3674).
            ok = w.live.clickNewRemoteWindow();
        } else {
            const d = HostSettingsDialog.current() orelse
                return server.errorResponse(c_alloc, "no Host Settings dialog is open", .{});
            if (std.mem.eql(u8, op, "host-settings-fill")) {
                const k = key orelse return server.errorResponse(c_alloc, "--key=working_directory|shell is required", .{});
                d.fill(if (std.mem.eql(u8, k, "shell")) .shell else .working_directory, val orelse "");
            } else if (std.mem.eql(u8, op, "host-settings-preset")) {
                ok = d.pickPreset(index_arg);
            } else {
                const v = val orelse return server.errorResponse(c_alloc, "--value=save|cancel is required", .{});
                d.answer(if (std.mem.eql(u8, v, "save")) "save" else "cancel");
            }
        }
    } else if (themeOp(op)) {
        const w = SettingsWindow.current() orelse
            return server.errorResponse(c_alloc, "the Settings window is not open", .{});
        const th = &w.theme;
        const result: SettingsWindow.SettingsTheme.GestureError!void = if (std.mem.eql(u8, op, "theme-mode")) blk: {
            const v = val orelse return server.errorResponse(c_alloc, "--value=true|false is required for --op=theme-mode", .{});
            break :blk th.gestureMode(std.mem.eql(u8, v, "true"));
        } else if (std.mem.eql(u8, op, "theme-tab")) blk: {
            const tab = std.meta.stringToEnum(SettingsWindow.SettingsTheme.Tab, val orelse "") orelse
                return server.errorResponse(c_alloc, "--value must be light or dark for --op=theme-tab", .{});
            break :blk th.gestureTab(tab);
        } else if (std.mem.eql(u8, op, "theme-filter"))
            th.gestureFilter(val orelse "")
        else if (std.mem.eql(u8, op, "theme-all"))
            th.gestureAll()
        else if (std.mem.eql(u8, op, "theme-tile"))
            th.gestureTile(val orelse return server.errorResponse(c_alloc, "--value=<theme name> is required for --op=theme-tile", .{}))
        else blk: {
            // theme-pick: win32's direct pick for a slot (no tile needed).
            const slot = std.meta.stringToEnum(@import("../win32/theme_catalog.zig").Slot, key orelse "light") orelse
                return server.errorResponse(c_alloc, "--key must be light or dark for --op=theme-pick", .{});
            const name = val orelse return server.errorResponse(c_alloc, "--value=<theme name> is required for --op=theme-pick", .{});
            ok = th.pick(name, slot);
            break :blk {};
        };
        result catch |err| return server.errorResponse(c_alloc, "--op={s}: {s}", .{ op, switch (err) {
            error.NotDrawn => "the section does not draw that control now",
            error.Insensitive => "that control is not editable (a later file sets theme)",
        } });
        w.flush();
        if (ok == null) ok = w.problem("theme") == null;
    } else if (configFileOp(op)) {
        const w = SettingsWindow.current() orelse
            return server.errorResponse(c_alloc, "the Settings window is not open", .{});
        const cf = &w.config_file;
        if (std.mem.eql(u8, op, "open_editor")) {
            cf.click(.editor);
        } else if (std.mem.eql(u8, op, "reveal_file")) {
            cf.click(.reveal);
        } else if (std.mem.eql(u8, op, "open_source")) {
            ok = cf.clickIndexed(.source, index_arg);
        } else if (std.mem.eql(u8, op, "backups_folder")) {
            cf.click(.folder);
        } else if (std.mem.eql(u8, op, "current_file")) {
            cf.toggleCurrentFile();
        } else if (std.mem.eql(u8, op, "restore-ask")) {
            ok = cf.clickIndexed(.backup, index_arg);
        } else if (std.mem.eql(u8, op, "restore-answer")) {
            const v = val orelse return server.errorResponse(c_alloc, "--value=restore|cancel is required", .{});
            ok = cf.answerRestore(if (std.mem.eql(u8, v, "restore")) "restore" else "cancel");
        } else if (std.mem.eql(u8, op, "restore")) {
            ok = cf.restoreBackupAt(w, index_arg);
        } else if (std.mem.eql(u8, op, "undo")) {
            cf.click(.undo);
        } else if (std.mem.eql(u8, op, "show_change")) {
            cf.click(.show);
        } else if (std.mem.eql(u8, op, "dismiss")) {
            cf.click(.dismiss);
        } else if (std.mem.eql(u8, op, "toast_ms")) {
            const v = val orelse return server.errorResponse(c_alloc, "--value=<ms> is required for --op=toast_ms", .{});
            cf.toast_ms = std.fmt.parseInt(u32, v, 10) catch return server.errorResponse(c_alloc, "--value must be a number of milliseconds", .{});
        }
    } else if (!std.mem.eql(u8, op, "state")) {
        const w = SettingsWindow.current() orelse
            return server.errorResponse(c_alloc, "the Settings window is not open", .{});
        if (std.mem.eql(u8, op, "shot")) {
            // The window from its own render (`pane_snapshot`), as win32's
            // `--op=shot` (T3769): flush first so the PNG is the state the
            // reply reports, not the frame before the last gesture.
            const path = shot_path orelse return server.errorResponse(c_alloc, "--path=<file.png> is required for --op=shot", .{});
            w.flush();
            const bytes = pane_snapshot.png(w.window) orelse
                return server.errorResponse(c_alloc, "the Settings window produced no frame to capture", .{});
            defer wk.g_bytes_unref(bytes);
            var len: usize = 0;
            const data = wk.g_bytes_get_data(bytes, &len) orelse
                return server.errorResponse(c_alloc, "the Settings window produced no frame to capture", .{});
            writeCapture(path, data[0..len]) catch |err|
                return server.errorResponse(c_alloc, "could not write '{s}' ({s})", .{ path, @errorName(err) });
        } else if (std.mem.eql(u8, op, "search")) {
            w.typeQuery(val orelse "");
        } else if (std.mem.eql(u8, op, "search-stop")) {
            w.stopSearch();
        } else if (std.mem.eql(u8, op, "search-link")) {
            if (!w.clickSearchLink(index_arg)) return server.errorResponse(c_alloc, "search result {d} has no page link", .{index_arg});
        } else if (std.mem.eql(u8, op, "set") or std.mem.eql(u8, op, "reset")) {
            const k = key orelse return server.errorResponse(c_alloc, "--key is required for --op={s}", .{op});
            const result = if (std.mem.eql(u8, op, "set"))
                w.setValue(k, val orelse return server.errorResponse(c_alloc, "--value is required for --op=set", .{}))
            else
                w.resetKey(k);
            ok = result catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                error.UnknownKey => return server.errorResponse(c_alloc, "no setting named '{s}'", .{k}),
                error.Overridden => return server.errorResponse(c_alloc, "'{s}' is set by a file that loads later", .{k}),
                error.List => return server.errorResponse(c_alloc, "'{s}' is a list; use --op=add / --op=remove", .{k}),
            };
        } else return server.errorResponse(c_alloc, "unknown --op '{s}'", .{op});
    }
    if (SettingsWindow.current()) |w| w.flush();

    var arena_state = std.heap.ArenaAllocator.init(c_alloc);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var out: std.Io.Writer.Allocating = .init(c_alloc);
    errdefer out.deinit();
    var jws: std.json.Stringify = .{ .writer = &out.writer };
    writeSettingsState(&jws, arena, SettingsWindow.current(), key, ok) catch return error.OutOfMemory;
    return out.toOwnedSlice();
}

fn rowTitle(row: *wk.GtkWidget) []const u8 {
    return std.mem.span(wk.adw_preferences_row_get_title(row) orelse "");
}

/// The dot's presence as drawn: which of the three classes it carries.
fn dotDrawn(dot: *wk.GtkWidget) []const u8 {
    if (wk.gtk_widget_has_css_class(dot, "success") != 0) return "online";
    if (wk.gtk_widget_has_css_class(dot, "warning") != 0) return "checking";
    if (wk.gtk_widget_has_css_class(dot, "dim-label") != 0) return "offline";
    return "none";
}

/// Sessions & Agent and Remote Machines (T3635): the snapshot beside what
/// each row draws, and the Host Settings dialog while one is open.
fn writeLiveState(jws: *std.json.Stringify, w: anytype) !void {
    const live = @import("../win32/settings_live.zig");
    const HostSettingsDialog = @import("HostSettingsDialog.zig");
    const lv = &w.live;
    const a = lv.agent;
    try jws.objectField("live");
    try jws.beginObject();
    try jws.objectField("agent");
    try jws.beginObject();
    try jws.objectField("running");
    try jws.write(a.running);
    try jws.objectField("pid");
    try jws.write(a.pid);
    try jws.objectField("running_build");
    try jws.write(a.running_build);
    try jws.objectField("bundled_build");
    try jws.write(a.bundled_build);
    try jws.objectField("socket");
    try jws.write(lv.socket);
    try jws.objectField("caption");
    try jws.write(@TypeOf(lv.*).caption);
    try jws.objectField("drawn");
    if (lv.agent_rows) |r| {
        try jws.beginObject();
        try jws.objectField("status");
        try jws.write(std.mem.span(wk.gtk_label_get_text(r.status_value)));
        try jws.objectField("dot");
        try jws.write(if (wk.gtk_widget_has_css_class(r.status_dot, "success") != 0) "green" else "grey");
        try jws.objectField("running_build");
        try jws.write(if (wk.gtk_widget_get_visible(r.running_build) != 0) std.mem.span(wk.gtk_label_get_text(r.running_build_value)) else null);
        try jws.objectField("bundled");
        try jws.write(if (wk.gtk_widget_get_visible(r.bundled) != 0) std.mem.span(wk.gtk_label_get_text(r.bundled_value)) else null);
        try jws.objectField("socket");
        try jws.write(std.mem.span(wk.gtk_label_get_text(r.socket_value)));
        try jws.objectField("titles");
        try jws.beginArray();
        for ([_]*wk.GtkWidget{ r.status, r.running_build, r.bundled, r.socket }) |row| try jws.write(rowTitle(row));
        try jws.endArray();
        try jws.endObject();
    } else try jws.write(null);
    try jws.endObject();

    try jws.objectField("remote");
    try jws.beginObject();
    try jws.objectField("snapped");
    try jws.write(lv.snapped);
    try jws.objectField("fetching");
    try jws.write(lv.fetching);
    try jws.objectField("fetched");
    try jws.write(lv.fetched);
    try jws.objectField("account");
    try jws.write(@tagName(lv.account));
    try jws.objectField("email");
    try jws.write(lv.email);
    var tb: [200]u8 = undefined;
    try jws.objectField("title");
    try jws.write(live.accountTitle(&tb, lv.account, lv.email));
    try jws.objectField("caption");
    try jws.write(live.accountCaption(lv.account));
    try jws.objectField("drawn");
    if (lv.account_row) |row| {
        try jws.beginObject();
        try jws.objectField("title");
        try jws.write(rowTitle(row));
        try jws.objectField("caption");
        try jws.write(std.mem.span(wk.adw_action_row_get_subtitle(row) orelse ""));
        try jws.endObject();
    } else try jws.write(null);
    try jws.objectField("machines");
    try jws.beginArray();
    for (lv.machines, 0..) |m, i| {
        var cb: [1100]u8 = undefined;
        try jws.beginObject();
        try jws.objectField("id");
        try jws.write(m.id);
        try jws.objectField("name");
        try jws.write(m.name);
        try jws.objectField("presence");
        try jws.write(@tagName(m.presence));
        try jws.objectField("working_directory");
        try jws.write(m.working_directory);
        try jws.objectField("shell");
        try jws.write(m.shell);
        try jws.objectField("caption");
        try jws.write(live.machineCaption(&cb, m));
        try jws.objectField("drawn");
        if (i < lv.machine_rows.items.len) {
            const mr = lv.machine_rows.items[i];
            try jws.beginObject();
            try jws.objectField("title");
            try jws.write(rowTitle(mr.row));
            try jws.objectField("caption");
            try jws.write(std.mem.span(wk.adw_action_row_get_subtitle(mr.row) orelse ""));
            try jws.objectField("dot");
            try jws.write(dotDrawn(mr.dot));
            try jws.objectField("button");
            try jws.write(std.mem.span(wk.gtk_button_get_label(mr.button) orelse ""));
            try jws.endObject();
        } else try jws.write(null);
        try jws.endObject();
    }
    try jws.endArray();
    try jws.objectField("rows_drawn");
    try jws.write(lv.machine_rows.items.len);
    try jws.endObject();

    try jws.objectField("host_dialog");
    if (HostSettingsDialog.current()) |d| {
        try jws.beginObject();
        try jws.objectField("id");
        try jws.write(d.deviceId());
        try jws.objectField("title");
        try jws.write(std.mem.span(wk.adw_alert_dialog_get_heading(d.dialog) orelse ""));
        try jws.objectField("body");
        try jws.write(std.mem.span(wk.adw_alert_dialog_get_body(d.dialog) orelse ""));
        try jws.objectField("working_directory");
        try jws.write(d.workingDirectory());
        try jws.objectField("shell");
        try jws.write(d.shellText());
        try jws.endObject();
    } else try jws.write(null);
    try jws.objectField("host_last_answer");
    try jws.write(HostSettingsDialog.lastAnswer());
    try jws.endObject();
}

/// The Remote Machines / Host Settings ops (T3635).
fn liveOp(op: []const u8) bool {
    const ops = [_][]const u8{ "host_settings", "new_remote_window", "host-settings-fill", "host-settings-preset", "host-settings-answer" };
    for (ops) |o| if (std.mem.eql(u8, op, o)) return true;
    return false;
}

/// Appearance > Theme (T3636), win32's op names plus theme-tile.
fn themeOp(op: []const u8) bool {
    const ops = [_][]const u8{ "theme-mode", "theme-pick", "theme-tab", "theme-filter", "theme-all", "theme-tile" };
    for (ops) |o| if (std.mem.eql(u8, op, o)) return true;
    return false;
}

fn configFileOp(op: []const u8) bool {
    const ops = [_][]const u8{ "open_editor", "reveal_file", "open_source", "backups_folder", "current_file", "restore-ask", "restore-answer", "restore", "undo", "show_change", "dismiss", "toast_ms" };
    for (ops) |o| if (std.mem.eql(u8, op, o)) return true;
    return false;
}

fn rowSubtitle(row: *wk.GtkWidget) []const u8 {
    return std.mem.span(wk.adw_action_row_get_subtitle(row) orelse "");
}

/// Advanced > Config file and the toast (T3633): the model's words beside
/// what each widget draws.
fn writeConfigFileState(jws: *std.json.Stringify, arena: Allocator, w: anytype) !void {
    const adv = @import("../win32/settings_advanced.zig");
    const W = @TypeOf(w.*);
    const cf = &w.config_file;
    try jws.objectField("advanced");
    try jws.beginObject();
    try jws.objectField("path");
    try jws.write(w.mainPath());
    try jws.objectField("display");
    try jws.write(rowSubtitle(cf.file_row));
    try jws.objectField("title");
    try jws.write(W.firstLabelText(cf.file_row));
    try jws.objectField("target");
    try jws.write(cf.target_display);
    try jws.objectField("link");
    try jws.write(if (wk.gtk_widget_get_visible(cf.link_row) != 0) rowSubtitle(cf.link_row) else null);
    try jws.objectField("error");
    try jws.write(if (wk.gtk_widget_get_visible(cf.error_row) != 0) W.firstLabelText(cf.error_row) else null);
    try jws.objectField("file_error");
    try jws.write(w.model.file_error);
    try jws.objectField("sources");
    try jws.beginArray();
    for (cf.sources.items, 0..) |*src, i| {
        try jws.beginObject();
        try jws.objectField("path");
        try jws.write(src.path);
        try jws.objectField("name");
        try jws.write(src.name());
        try jws.objectField("kind");
        try jws.write(src.kind.tag());
        const row: ?*wk.GtkWidget = if (i < cf.source_rows.items.len) cf.source_rows.items[i] else null;
        try jws.objectField("drawn");
        try jws.write(if (row) |r| W.firstLabelText(r) else null);
        try jws.objectField("note");
        try jws.write(if (row) |r| rowSubtitle(r) else null);
        try jws.endObject();
    }
    try jws.endArray();
    try jws.objectField("backups");
    try jws.beginArray();
    var label_buf: [64]u8 = undefined;
    for (cf.backups()) |b| {
        try jws.beginObject();
        try jws.objectField("path");
        try jws.write(b);
        try jws.objectField("label");
        try jws.write(adv.backupLabel(&label_buf, b));
        try jws.endObject();
    }
    try jws.endArray();
    try jws.objectField("menu");
    try jws.write(try cf.menuLabels(arena));
    try jws.objectField("backed_up");
    try jws.write(w.store.backup_path != null);
    try jws.objectField("backups_note");
    try jws.write(rowSubtitle(cf.backups_row));
    try jws.objectField("show_file");
    try jws.write(cf.showFile());
    try jws.objectField("current_file");
    try jws.write(std.mem.span(wk.gtk_label_get_text(cf.current_label)));
    try jws.objectField("last_shell");
    try jws.write(cf.last_shell);
    try jws.objectField("confirm");
    if (cf.confirm) |d| {
        try jws.beginObject();
        try jws.objectField("heading");
        try jws.write(std.mem.span(wk.adw_alert_dialog_get_heading(d) orelse ""));
        try jws.objectField("body");
        try jws.write(std.mem.span(wk.adw_alert_dialog_get_body(d) orelse ""));
        try jws.endObject();
    } else try jws.write(null);
    try jws.objectField("undo");
    try jws.write(if (cf.last_undo) |u| @tagName(u) else null);
    try jws.endObject();

    try jws.objectField("toast");
    if (w.model.last_change) |c| {
        try jws.beginObject();
        try jws.objectField("message");
        try jws.write(c.message);
        try jws.objectField("detail");
        try jws.write(adv.toastDetail(c.backed_up_to != null));
        try jws.objectField("removed");
        try jws.write(c.removed);
        try jws.objectField("added");
        try jws.write(c.added);
        try jws.objectField("expanded");
        try jws.write(cf.expanded);
        try jws.objectField("refused");
        try jws.write(cf.refused);
        try jws.objectField("leaving");
        try jws.write(cf.leaving());
        try jws.objectField("shown");
        try jws.write(cf.shown());
        try jws.objectField("drawn");
        try jws.beginObject();
        try jws.objectField("message");
        try jws.write(std.mem.span(wk.gtk_label_get_text(cf.toast_message)));
        try jws.objectField("detail");
        try jws.write(std.mem.span(wk.gtk_label_get_text(cf.toast_detail)));
        try jws.objectField("show");
        try jws.write(std.mem.span(wk.gtk_button_get_label(cf.show_button) orelse ""));
        try jws.objectField("diff");
        try jws.beginArray();
        if (wk.gtk_widget_get_visible(cf.diff_box) != 0) {
            var child = wk.gtk_widget_get_first_child(cf.diff_box);
            while (child) |ch| : (child = wk.gtk_widget_get_next_sibling(ch)) try jws.write(std.mem.span(wk.gtk_label_get_text(ch)));
        }
        try jws.endArray();
        try jws.objectField("refused");
        try jws.write(if (wk.gtk_widget_get_visible(cf.refused_label) != 0) std.mem.span(wk.gtk_label_get_text(cf.refused_label)) else null);
        try jws.endObject();
        try jws.endObject();
    } else try jws.write(null);

    try jws.objectField("toast_motion");
    try jws.beginObject();
    try jws.objectField("animates");
    try jws.write(cf.animates());
    try jws.objectField("leaving");
    try jws.write(cf.leaving());
    try jws.objectField("shown");
    try jws.write(cf.shown());
    try jws.objectField("completed");
    try jws.write(cf.trace.completed);
    try jws.objectField("instant");
    try jws.write(cf.trace.instant);
    try jws.objectField("frames");
    try jws.beginArray();
    for (cf.trace.frames()) |a| try jws.write(a);
    try jws.endArray();
    try jws.endObject();
}

fn writeSettingsState(jws: *std.json.Stringify, arena: Allocator, w_opt: anytype, key: ?[]const u8, ok: ?bool) !void {
    try jws.beginObject();
    try jws.objectField("success");
    try jws.write(true);
    if (ok) |o| {
        try jws.objectField("ok");
        try jws.write(o);
    }
    try jws.objectField("open");
    try jws.write(w_opt != null);
    if (w_opt) |w| {
        try jws.objectField("file");
        try jws.write(w.mainPath());
        try jws.objectField("query");
        try jws.write(w.query.items);
        const keys = try w.visibleKeys(arena);
        try jws.objectField("matched");
        try jws.write(keys.len);
        try jws.objectField("rows");
        try jws.write(w.rows.items.len);
        try jws.objectField("page");
        try jws.write(@tagName(w.page));
        try jws.objectField("visible_page");
        try jws.write(w.visiblePageName());
        try jws.objectField("filter");
        try jws.write(@tagName(w.filter));
        // The sidebar, in order, with each page's changed count as drawn.
        try jws.objectField("pages");
        try jws.beginArray();
        for (w.shown_pages.items, w.counts.items) |id, label| {
            try jws.beginObject();
            try jws.objectField("id");
            try jws.write(@tagName(id));
            try jws.objectField("title");
            try jws.write(settings_pages.page(id).title);
            try jws.objectField("count");
            try jws.write(w.changedOn(id));
            try jws.objectField("drawn");
            try jws.write(std.mem.span(wk.gtk_label_get_text(label)));
            try jws.endObject();
        }
        try jws.endArray();
        // Each section group: its title, and the words the group draws.
        try jws.objectField("groups");
        try jws.beginArray();
        for (w.groups.items) |g| {
            try jws.beginObject();
            try jws.objectField("page");
            try jws.write(@tagName(g.page));
            try jws.objectField("title");
            try jws.write(g.title);
            try jws.objectField("drawn");
            try jws.write(if (g.title != null) @TypeOf(w.*).firstLabelText(g.widget) else null);
            try jws.endObject();
        }
        try jws.endArray();
        try jws.objectField("curated");
        try jws.write(w.curated.items.len);
        // The search results (T3760): Mac's `searchResults`, as built.
        try jws.objectField("searching");
        try jws.write(w.searching());
        try jws.objectField("listed");
        try jws.beginArray();
        for (w.rows.items) |row| try jws.write(row.key);
        try jws.endArray();
        try jws.objectField("search");
        try jws.beginObject();
        try jws.objectField("shown");
        try jws.write(w.search_page != null and std.mem.eql(u8, w.visiblePageName(), "search"));
        try jws.objectField("sections");
        try jws.beginArray();
        var curated_hits: usize = 0;
        for (w.search_hits.items) |h| {
            try jws.beginObject();
            try jws.objectField("page");
            try jws.write(@tagName(h.page));
            try jws.objectField("title");
            try jws.write(h.title);
            try jws.objectField("drawn");
            try jws.write(@TypeOf(w.*).firstLabelText(h.group));
            try jws.objectField("keys");
            try jws.write(h.keys);
            try jws.objectField("custom");
            try jws.write(if (h.custom) |c| @tagName(c) else null);
            try jws.endObject();
            curated_hits += h.keys.len;
        }
        try jws.endArray();
        try jws.objectField("curated_hits");
        try jws.write(curated_hits);
        try jws.objectField("more");
        try jws.write(w.searchMoreText());
        try jws.objectField("empty");
        try jws.write(w.searchEmptyText());
        try jws.endObject();
        try writeConfigFileState(jws, arena, w);
        try writeLiveState(jws, w);
        // Appearance's theme picker and preview (T3636).
        try w.theme.writeState(jws, arena);
        if (key) |k| {
            try jws.objectField("key");
            try jws.beginObject();
            try jws.objectField("name");
            try jws.write(k);
            try jws.objectField("value");
            try jws.write(w.value(k));
            try jws.objectField("shown");
            try jws.write(w.shownValue(k));
            try jws.objectField("set_in_file");
            try jws.write(w.isSetInFile(k));
            try jws.objectField("modified");
            try jws.write(w.isModified(k));
            try jws.objectField("problem");
            try jws.write(w.problem(k));
            try jws.objectField("override");
            try jws.write(try w.overrideFor(arena, k));
            try jws.objectField("list");
            if (try w.listShown(arena, k)) |l| {
                try jws.beginObject();
                try jws.objectField("chips");
                try jws.write(l.chips);
                try jws.objectField("field");
                try jws.write(l.field);
                try jws.objectField("in_effect");
                try jws.write(l.in_effect);
                try jws.objectField("removable");
                try jws.write(l.removable);
                try jws.endObject();
            } else try jws.write(null);
            try jws.objectField("curated");
            if (w.curatedFor(k)) |c| {
                const W = @TypeOf(w.*);
                var b1: [4096]u8 = undefined;
                var b2: [4096]u8 = undefined;
                try jws.beginObject();
                try jws.objectField("page");
                try jws.write(if (settings_pages.pageFor(k)) |id| @tagName(id) else null);
                // The row's widget sits in the search results (T3760).
                try jws.objectField("in_search");
                try jws.write(@TypeOf(w.*).inSearch(c));
                try jws.objectField("in_place");
                try jws.write(w.rowInPlace(c));
                try jws.objectField("label");
                try jws.write(c.def.label);
                try jws.objectField("kind");
                try jws.write(@tagName(c.kind));
                // What the widget shows, read back from it, and what the
                // model says it should show.
                try jws.objectField("display");
                try jws.write(w.widgetDisplay(&b1, c));
                try jws.objectField("expected");
                try jws.write(w.expectedDisplay(&b2, c));
                try jws.objectField("dot");
                try jws.write(wk.gtk_widget_get_visible(c.dot) != 0);
                try jws.objectField("reset");
                try jws.write(wk.gtk_widget_get_visible(c.reset) != 0);
                try jws.objectField("sensitive");
                try jws.write(W.widgetSensitive(c));
                try jws.objectField("enabled");
                try jws.write(w.rowEnabled(c.def));
                try jws.objectField("subtitle");
                try jws.write(c.subtitle);
                try jws.objectField("choices");
                try jws.beginArray();
                for (c.choices) |o| {
                    try jws.beginObject();
                    try jws.objectField("value");
                    try jws.write(o.value);
                    try jws.objectField("label");
                    try jws.write(o.label);
                    try jws.endObject();
                }
                try jws.endArray();
                try jws.objectField("field");
                try jws.write(W.listField(c));
                try jws.objectField("other_visible");
                try jws.write(if (c.other_row) |o| wk.gtk_widget_get_visible(o) != 0 else null);
                // A color row (T3759): the well's color, the default's name
                // and "Use <default>" as drawn (null when hidden).
                if (c.well) |well| {
                    var hb: [7]u8 = undefined;
                    const rgba = wk.gtk_color_dialog_button_get_rgba(well).*;
                    const ch = struct {
                        fn f(x: f32) u32 {
                            return @intFromFloat(@round(std.math.clamp(x, 0, 1) * 255));
                        }
                    }.f;
                    try jws.objectField("well");
                    try jws.write(settings_controls.formatHex(&hb, (ch(rgba.red) << 16) | (ch(rgba.green) << 8) | ch(rgba.blue)));
                    try jws.objectField("none_text");
                    try jws.write(if (wk.gtk_widget_get_visible(c.none_text.?) != 0) std.mem.span(wk.gtk_label_get_text(c.none_text.?)) else null);
                    try jws.objectField("use");
                    try jws.write(if (wk.gtk_widget_get_visible(c.use_button.?) != 0) if (wk.gtk_button_get_label(c.use_button.?)) |l| std.mem.span(l) else "" else null);
                }
                // The folder row (T3759): whether Choose Folder...'s dialog
                // is up, and which item the popup selects.
                if (c.kind == .folder) {
                    try jws.objectField("folder_dialog");
                    try jws.write(w.folderDialogOpen());
                    try jws.objectField("selected");
                    try jws.write(wk.adw_combo_row_get_selected(c.row));
                }
                // The Font row (T3765): "+N fallback" as drawn (null when
                // hidden), its tooltip, and the fallback chips.
                if (c.fallback_label) |fb| {
                    try jws.objectField("fallback");
                    try jws.write(if (wk.gtk_widget_get_visible(fb) != 0) std.mem.span(wk.gtk_label_get_text(fb)) else null);
                    try jws.objectField("fallback_tooltip");
                    try jws.write(if (wk.gtk_widget_get_tooltip_text(fb)) |t| std.mem.span(t) else null);
                    try jws.objectField("fallback_chips");
                    try jws.write(try W.chipValues(arena, c.chips.?));
                }
                try jws.endObject();
            } else try jws.write(null);
            try jws.endObject();
        }
    }
    try jws.endObject();
}

/// `shortcut-guide --op=<op>` (T3570): the keyboard shortcut guide, by the op
/// names and reply shape of win32's `ipc_shortcut_guide.zig`, so the two
/// acceptance scripts read alike. Every op calls what the window's own
/// signal handlers call.
///
///   --op=action      perform `show_keyboard_shortcuts` (the app action)
///   --op=open        open the guide directly
///   --op=state       the model it shows
///   --op=select --down=<n>   Up/Down
///   --op=run         Return
///   --op=hover --row=<id|none>   the pointer enters that row / leaves (T3639)
///   --op=escape      Escape
///   --op=cheat-sheet write the cheat sheet (never opens it); reply names it
///   --op=shot --path=<file.png>   the window from its own render
///   --op=close       the title bar's close button
///   filters on any op: --query=<q> --category=<all|name> --unbound=<0|1>
/// `pane-seen --target=<pane|window> [--toplevel=minimized|suspended|shown|real] [--reset-draw]`
/// (T3571, docs/reference/background-windows.md): whether the target's
/// window and each of its panes can be seen, and the window's title as set
/// on the window beside the one it is holding. `--toplevel` stands in for
/// the compositor's toplevel state (`real` reads it again): the headless
/// Weston the harness runs in never minimizes or suspends a window, and the
/// reply's `reported` says what the compositor itself reports.
fn paneSeenSeam(app: Context, request: Request) Allocator.Error![]u8 {
    const window_seen = @import("window_seen.zig");
    var target_arg: ?[]const u8 = null;
    var toplevel_arg: ?[]const u8 = null;
    var reset_draw = false;
    for (request.arguments orelse &.{}) |arg| {
        if (std.mem.startsWith(u8, arg, "--target=")) target_arg = arg["--target=".len..];
        if (std.mem.startsWith(u8, arg, "--toplevel=")) toplevel_arg = arg["--toplevel=".len..];
        if (std.mem.eql(u8, arg, "--reset-draw")) reset_draw = true;
    }
    const target_name = target_arg orelse return server.errorResponse(c_alloc, "--target is required for pane-seen", .{});

    var arena_state = std.heap.ArenaAllocator.init(c_alloc);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const target = switch (try resolve(arena, app, target_name)) {
        .found => |t| t,
        .ambiguous => |windows| return server.errorResponse(c_alloc, "{s}", .{
            try target_lookup.ambiguityError(arena, target_name, windows),
        }),
        .not_found => return server.errorResponse(c_alloc, "pane '{s}' not found in registry", .{target_name}),
    };
    const window = target.window_();

    if (toplevel_arg) |t| {
        const state: ?window_seen.Toplevel = if (std.mem.eql(u8, t, "minimized"))
            .{ .minimized = true }
        else if (std.mem.eql(u8, t, "suspended"))
            .{ .suspended = true }
        else if (std.mem.eql(u8, t, "shown"))
            .{}
        else if (std.mem.eql(u8, t, "real"))
            null
        else
            return server.errorResponse(c_alloc, "--toplevel must be minimized, suspended, shown or real", .{});
        window.setToplevelOverride(state);
    }

    // What the compositor reports, with any stand-in set aside.
    const reported = window.reportedToplevelState();

    var out: std.Io.Writer.Allocating = .init(c_alloc);
    defer out.deinit();
    var jws: std.json.Stringify = .{ .writer = &out.writer };
    (struct {
        fn write(j: *std.json.Stringify, a: Context, w: *Window, rep: window_seen.Toplevel, reset: bool) !void {
            try j.beginObject();
            try j.objectField("success");
            try j.write(true);
            try j.objectField("data");
            try j.beginObject();
            try j.objectField("window");
            try j.beginObject();
            try j.objectField("seen");
            try j.write(w.isSeen());
            try j.objectField("mapped");
            try j.write(w.as(gtk.Widget).getMapped() != 0);
            try j.objectField("override");
            try j.write(w.hasToplevelOverride());
            try j.objectField("reported");
            try j.beginObject();
            try j.objectField("minimized");
            try j.write(rep.minimized);
            try j.objectField("suspended");
            try j.write(rep.suspended);
            try j.endObject();
            try j.objectField("title");
            try j.write(cstr(w.as(gtk.Window).getTitle()));
            try j.objectField("held_title");
            try j.write(w.heldTitle());
            try j.endObject();
            try j.objectField("panes");
            try j.beginArray();
            var it = paneIterator(a);
            while (it.next()) |p| {
                if (p.window != w) continue;
                try j.beginObject();
                try j.objectField("pane");
                try j.write(p.surface.paneId());
                try j.objectField("seen");
                try j.write(p.surface.isSeen());
                try j.objectField("mapped");
                try j.write(p.surface.as(gtk.Widget).getMapped() != 0);
                // A terminal pane's frames (T3645): what their render
                // targets and font atlas copies hold, and whether they have
                // been given back since the last draw.
                if (p.surface.frameMemory()) |fm| {
                    try j.objectField("frames");
                    try j.beginObject();
                    try j.objectField("target_bytes");
                    try j.write(fm.target_bytes);
                    try j.objectField("atlas_bytes");
                    try j.write(fm.atlas_bytes);
                    try j.objectField("released");
                    try j.write(fm.released);
                    try j.endObject();
                    // What its draws and resizes cost (T3792), in us;
                    // `--reset-draw` starts a fresh measurement.
                    const ds = p.surface.drawStats(reset);
                    try j.objectField("draw");
                    try j.beginObject();
                    inline for (.{ "draws", "resizes", "resize_gaps" }) |name| {
                        const s = @field(ds, name);
                        try j.objectField(name);
                        try j.beginObject();
                        try j.objectField("count");
                        try j.write(s.count);
                        try j.objectField("mean_us");
                        try j.write(s.meanUs());
                        try j.objectField("max_us");
                        try j.write(s.maxUs());
                        try j.endObject();
                    }
                    try j.endObject();
                }
                // A viewer pane (T3643): whether it is on show, whether its
                // web view is mapped (what WebKit reads as the page being
                // visible), and its working-tree poll's counters.
                if (p.surface.getViewer()) |v| {
                    const wkv = @import("webkit.zig");
                    try j.objectField("viewer");
                    try j.beginObject();
                    try j.objectField("on_show");
                    try j.write(v.isOnShow());
                    try j.objectField("page_mapped");
                    try j.write(wkv.gtk_widget_get_mapped(wkv.asWidget(v.view)) != 0);
                    try j.objectField("polling");
                    try j.write(v.diff.poll_id != 0);
                    try j.objectField("skipped_polls");
                    try j.write(v.diff.skipped_polls);
                    try j.objectField("catch_ups");
                    try j.write(v.diff.catch_ups);
                    try j.objectField("git");
                    try j.write(if (v.diff.probe) |*pr| pr.git_processes else 0);
                    try j.endObject();
                }
                try j.endObject();
            }
            try j.endArray();
            try j.endObject();
            try j.endObject();
        }
    }).write(&jws, app, window, reported, reset_draw) catch return error.OutOfMemory;
    return c_alloc.dupe(u8, out.written());
}

fn shortcutGuideSeam(app: Context, request: Request) Allocator.Error![]u8 {
    const Guide = @import("ShortcutGuideWindow.zig");
    var op: []const u8 = "state";
    var q: ?[]const u8 = null;
    var cat: ?[]const u8 = null;
    var unbound: ?bool = null;
    var down: i32 = 1;
    var shot_path: ?[]const u8 = null;
    var hover_row: ?[]const u8 = null;
    for (request.arguments orelse &.{}) |arg| {
        if (std.mem.startsWith(u8, arg, "--op=")) op = arg["--op=".len..];
        if (std.mem.startsWith(u8, arg, "--row=")) hover_row = arg["--row=".len..];
        if (std.mem.startsWith(u8, arg, "--path=")) shot_path = arg["--path=".len..];
        if (std.mem.startsWith(u8, arg, "--query=")) q = arg["--query=".len..];
        if (std.mem.startsWith(u8, arg, "--category=")) cat = arg["--category=".len..];
        if (std.mem.startsWith(u8, arg, "--unbound=")) unbound = std.mem.eql(u8, arg["--unbound=".len..], "1");
        if (std.mem.startsWith(u8, arg, "--down=")) down = std.fmt.parseInt(i32, arg["--down=".len..], 10) catch
            return server.errorResponse(c_alloc, "--down must be an integer", .{});
    }
    const category: ?Guide.Category = if (cat) |c|
        (if (std.mem.eql(u8, c, "all")) null else std.meta.stringToEnum(Guide.Category, c) orelse
            return server.errorResponse(c_alloc, "--category must be all or a category name", .{}))
    else
        null;

    if (std.mem.eql(u8, op, "action")) {
        _ = app.performAction(.app, .show_keyboard_shortcuts, {}) catch |err|
            return server.errorResponse(c_alloc, "show_keyboard_shortcuts failed: {}", .{err});
    } else if (std.mem.eql(u8, op, "open")) {
        Guide.open(app);
    } else if (std.mem.eql(u8, op, "close")) {
        if (Guide.current()) |w| w.close();
        return writeGuideState(null, null, null);
    }
    const w = Guide.current() orelse
        return server.errorResponse(c_alloc, "the keyboard shortcut guide is not open", .{});

    // Filters apply in win32's fixed order: the toggle, the category, the
    // query (a query clears the category, so it goes last - as typing does).
    if (unbound) |u| w.setIncludeUnbound(u);
    if (cat != null) w.setCategory(category);
    if (q) |text| w.setQuery(text);

    var ran: ?bool = null;
    var sheet: ?[]u8 = null;
    defer if (sheet) |s| c_alloc.free(s);
    if (std.mem.eql(u8, op, "select")) {
        w.moveSelection(down);
    } else if (std.mem.eql(u8, op, "run")) {
        ran = w.runSelection();
    } else if (std.mem.eql(u8, op, "hover")) {
        // What the row's motion controller does on enter/leave.
        const id = hover_row orelse return server.errorResponse(c_alloc, "--row=<id|none> is required for --op=hover", .{});
        if (std.mem.eql(u8, id, "none")) {
            w.setHover(null);
        } else {
            const index = for (w.rows, 0..) |r, i| {
                if (std.mem.eql(u8, r.id, id)) break i;
            } else return server.errorResponse(c_alloc, "no row '{s}' is shown", .{id});
            w.setHover(index);
        }
    } else if (std.mem.eql(u8, op, "escape")) {
        w.escape();
    } else if (std.mem.eql(u8, op, "cheat-sheet")) {
        sheet = w.writeCheatSheet(c_alloc) catch |err|
            return server.errorResponse(c_alloc, "cheat sheet failed ({s})", .{@errorName(err)});
    } else if (std.mem.eql(u8, op, "shot")) {
        // The window from its own render (`pane_snapshot`), as win32's `shot`.
        const path = shot_path orelse return server.errorResponse(c_alloc, "--path=<file.png> is required for --op=shot", .{});
        const bytes = pane_snapshot.png(w.window) orelse
            return server.errorResponse(c_alloc, "the guide produced no frame to capture", .{});
        defer wk.g_bytes_unref(bytes);
        var len: usize = 0;
        const data = wk.g_bytes_get_data(bytes, &len) orelse
            return server.errorResponse(c_alloc, "the guide produced no frame to capture", .{});
        writeCapture(path, data[0..len]) catch |err|
            return server.errorResponse(c_alloc, "could not write '{s}' ({s})", .{ path, @errorName(err) });
    } else if (!std.mem.eql(u8, op, "state") and !std.mem.eql(u8, op, "open") and !std.mem.eql(u8, op, "action")) {
        return server.errorResponse(c_alloc, "unknown --op '{s}'", .{op});
    }
    return writeGuideState(Guide.current(), ran, sheet);
}

fn writeGuideState(w_opt: ?*const @import("ShortcutGuideWindow.zig"), ran: ?bool, sheet: ?[]const u8) Allocator.Error![]u8 {
    const catalog_mod = @import("../win32/shortcut_catalog.zig");
    var arena_state = std.heap.ArenaAllocator.init(c_alloc);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var out: std.Io.Writer.Allocating = .init(c_alloc);
    errdefer out.deinit();
    var jws: std.json.Stringify = .{ .writer = &out.writer };
    (struct {
        fn write(j: *std.json.Stringify, a: Allocator, wo: anytype, r: ?bool, s: ?[]const u8) !void {
            try j.beginObject();
            try j.objectField("success");
            try j.write(true);
            try j.objectField("data");
            try j.beginObject();
            try j.objectField("open");
            try j.write(wo != null);
            if (r) |v| {
                try j.objectField("ran");
                try j.write(v);
            }
            if (s) |v| {
                try j.objectField("cheat_sheet");
                try j.write(v);
            }
            if (wo) |w| {
                try j.objectField("query");
                try j.write(w.query());
                try j.objectField("category");
                try j.write(if (w.category) |c| @tagName(c) else null);
                try j.objectField("include_unbound");
                try j.write(w.include_unbound);
                try j.objectField("bound");
                try j.write(w.bound_total);
                try j.objectField("customized");
                try j.write(w.customized_total);
                try j.objectField("all_count");
                try j.write(w.all_count);
                try j.objectField("selected");
                try j.write(if (w.selectedRow()) |row| row.id else null);
                try j.objectField("hovered");
                try j.write(if (w.hoveredRow()) |row| row.id else null);
                // The rows whose Run button is showing, read off the widgets.
                try j.objectField("run_shown");
                try j.beginArray();
                for (w.rows, 0..) |row, i| if (w.runShown(i)) try j.write(row.id);
                try j.endArray();
                try j.objectField("last_run");
                try j.write(w.lastRun());
                try j.objectField("counts");
                try j.beginObject();
                for (std.enums.values(catalog_mod.Category)) |c| {
                    try j.objectField(@tagName(c));
                    try j.write(w.counts[@intFromEnum(c)]);
                }
                try j.endObject();
                try j.objectField("rows");
                try j.beginArray();
                for (w.rows) |row| {
                    try j.beginObject();
                    try j.objectField("id");
                    try j.write(row.id);
                    try j.objectField("kind");
                    try j.write(@tagName(row.kind));
                    try j.objectField("title");
                    try j.write(row.title);
                    try j.objectField("category");
                    try j.write(@tagName(row.category));
                    try j.objectField("keys");
                    try j.beginArray();
                    for (row.bindings) |b| try j.write(try catalog_mod.bindingText(a, b));
                    try j.endArray();
                    try j.objectField("customized");
                    try j.write(row.customized);
                    try j.objectField("unbound_by_user");
                    try j.write(row.unbound_by_user);
                    try j.objectField("global");
                    try j.write(row.isGlobal());
                    try j.objectField("table");
                    try j.write(row.table());
                    try j.objectField("runnable");
                    try j.write(row.runnable);
                    try j.endObject();
                }
                try j.endArray();
            }
            try j.endObject();
            try j.endObject();
        }
    }).write(&jws, arena, w_opt, ran, sheet) catch return error.OutOfMemory;
    return out.toOwnedSlice();
}

fn readClipboardDone(source: ?*gobject.Object, res: *gio.AsyncResult, ud: ?*anyopaque) callconv(.c) void {
    const path_ptr: [*:0]u8 = @ptrCast(ud orelse return);
    const path = std.mem.sliceTo(path_ptr, 0);
    defer c_alloc.free(path_ptr[0 .. path.len + 1]);
    const clipboard = gobject.ext.cast(gdk.Clipboard, source orelse return) orelse return;

    var gerr: ?*glib.Error = null;
    const text_ = clipboard.readTextFinish(res, &gerr);
    if (gerr) |err| {
        defer err.free();
        writeSeamFile(path, ".err", std.mem.sliceTo(err.f_message orelse "(no message)", 0));
        return;
    }
    const text = text_ orelse {
        writeSeamFile(path, ".err", "the clipboard holds no text");
        return;
    };
    defer glib.free(text);
    writeSeamFile(path, "", std.mem.sliceTo(text, 0));
}

/// Write `data` to `<path><suffix>` by way of a `.part` file renamed into
/// place, so a test polling for the file never reads a partial write.
fn writeSeamFile(path: []const u8, suffix: []const u8, data: []const u8) void {
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const final = std.fmt.bufPrint(&buf, "{s}{s}", .{ path, suffix }) catch return;
    var part_buf: [std.fs.max_path_bytes]u8 = undefined;
    const part = std.fmt.bufPrint(&part_buf, "{s}.part", .{final}) catch return;
    const f = std.fs.createFileAbsolute(part, .{ .truncate = true }) catch return;
    f.writeAll(data) catch {
        f.close();
        return;
    };
    f.close();
    std.fs.renameAbsolute(part, final) catch {};
}

fn capturePane(app: Context, request: Request) Allocator.Error![]u8 {
    const req = capture_seam.parse(request.arguments) catch |err| return switch (err) {
        error.MissingTarget => server.errorResponse(c_alloc, "--target is required for capture-pane", .{}),
        error.MissingPath => server.errorResponse(c_alloc, "--path is required for capture-pane", .{}),
        error.BadDimension => server.errorResponse(c_alloc, "--width/--height must be 1..{d}", .{capture_seam.max_dimension}),
    };

    var arena_state = std.heap.ArenaAllocator.init(c_alloc);
    defer arena_state.deinit();
    const target = switch (try resolve(arena_state.allocator(), app, req.target)) {
        .found => |t| t,
        .ambiguous => |windows| return server.errorResponse(c_alloc, "{s}", .{
            try target_lookup.ambiguityError(arena_state.allocator(), req.target, windows),
        }),
        .not_found => return server.errorResponse(c_alloc, "pane '{s}' not found in registry", .{req.target}),
    };

    // Every failure names a different state, as win32's do: a harness that
    // cannot tell "no such pane" from "never drew" reports a product bug for
    // a fixture mistake.
    const window = target.window_();
    const widget: *gtk.Widget = if (req.window) window.as(gtk.Widget) else widget: {
        const surface = target.surface() orelse
            return server.errorResponse(c_alloc, "pane '{s}' is no longer alive", .{req.target});
        if (!surface.isViewer() and surface.core() == null)
            return server.errorResponse(c_alloc, "pane '{s}' is not capturable: its terminal never finished starting up", .{req.target});
        break :widget surface.as(gtk.Widget);
    };
    const w: *wk.GtkWidget = @ptrCast(widget);

    const scale = wk.gtk_widget_get_scale_factor(w);
    const p = capture_seam.plan(wk.gtk_widget_get_width(w), wk.gtk_widget_get_height(w), scale, .{
        .target = req.target,
        .path = req.path,
        .width = req.width,
        .height = req.height,
    }) orelse return server.errorResponse(c_alloc, "pane '{s}' has no content area to capture", .{req.target});

    const bytes = pane_snapshot.render(w, p.w, p.h, p.sx, p.sy) orelse
        return server.errorResponse(c_alloc, "pane '{s}' produced no frame to capture", .{req.target});
    defer wk.g_bytes_unref(bytes);
    var len: usize = 0;
    const data = wk.g_bytes_get_data(bytes, &len) orelse
        return server.errorResponse(c_alloc, "pane '{s}' produced no frame to capture", .{req.target});
    const png = data[0..len];

    writeCapture(req.path, png) catch |err|
        return server.errorResponse(c_alloc, "could not write '{s}' ({s})", .{ req.path, @errorName(err) });

    // Where the widget sits in its window, device pixels (Wayland has no
    // screen coordinates; a window capture is at 0,0 by definition).
    const s: f32 = @floatFromInt(@max(1, scale));
    var bounds: wk.GrapheneRect = .{};
    if (!req.window) _ = wk.gtk_widget_compute_bounds(w, @ptrCast(window.as(gtk.Widget)), &bounds);
    const client_w: u32 = @intCast(@max(1, wk.gtk_widget_get_width(w)) * @max(1, scale));
    const client_h: u32 = @intCast(@max(1, wk.gtk_widget_get_height(w)) * @max(1, scale));

    log.info("capture-pane target={s} scope={s} {d}x{d} -> {s} ({d} bytes)", .{
        req.target, if (req.window) "window" else "pane", p.w, p.h, req.path, png.len,
    });
    return capture_seam.successJson(c_alloc, .{
        .path = req.path,
        .width = p.w,
        .height = p.h,
        .bytes = png.len,
        .x = @intFromFloat(@round(bounds.x * s)),
        .y = @intFromFloat(@round(bounds.y * s)),
        .client_width = client_w,
        .client_height = client_h,
        .window = req.window,
    });
}

/// Create/truncate, not atomic: the reader is the harness that asked for this
/// exact path a moment ago (win32's `ipc_capture.writeFile`).
fn writeCapture(path: []const u8, bytes: []const u8) !void {
    var file = if (std.fs.path.isAbsolute(path))
        try std.fs.createFileAbsolute(path, .{ .truncate = true })
    else
        try std.fs.cwd().createFile(path, .{ .truncate = true });
    defer file.close();
    try file.writeAll(bytes);
}

// ---------------------------------------------------------------------------
// +set-state and +set-banner (T3339): the shared bodies in
// `apprt/ipc/verbs.zig` (T3374), over the two model functions below.

pub fn handleSetState(app: Context, request: Request) Allocator.Error!?[]u8 {
    return verbs.setState(@This(), app, request);
}

pub fn handleSetBanner(app: Context, request: Request) Allocator.Error!?[]u8 {
    return verbs.setBanner(@This(), app, request);
}

/// A pane target sets that pane; a window target every terminal pane in the
/// window (the Mac's `handleSetState`). A viewer pane has no state to carry.
pub fn setActivityState(target: Target, state: verbs.ActivityState) bool {
    const core_state: terminal_osc.ActivityState = switch (state) {
        .idle => .idle,
        .busy => .busy,
        .needs_input => .needs_input,
    };
    switch (target) {
        .pane => |p| {
            if (p.surface.isViewer()) return false;
            p.surface.setActivityState(core_state);
        },
        .window => |w| {
            var it = paneIterator(Application.default());
            while (it.next()) |p| {
                if (p.window != w or p.surface.isViewer()) continue;
                p.surface.setActivityState(core_state);
            }
        },
    }
    return true;
}

/// The pane's banner, or a window's focused pane's (banners are per pane).
pub fn setPaneBanner(target: Target, text: ?[]const u8) verbs.BannerSet {
    const s = target.surface() orelse return .no_pane;
    if (s.isViewer()) return .viewer;
    s.setPaneBanner(text);
    return .set;
}

// ---------------------------------------------------------------------------
// Walking the live windows and panes.

const WindowIterator = struct {
    node: ?*glib.List,

    fn next(self: *WindowIterator) ?*Window {
        while (self.node) |n| {
            self.node = n.f_next;
            const obj: *gobject.Object = @ptrCast(@alignCast(n.f_data orelse continue));
            const w = gobject.ext.cast(Window, obj) orelse continue;
            // T3652: the shared toplevel kept as a frame after its own
            // workspace closed is no window anybody can name or list.
            if (w.isFrame()) continue;
            return w;
        }
        return null;
    }
};

fn windowIterator(app: Context) WindowIterator {
    return .{ .node = app.as(gtk.Application).getWindows() };
}

/// The windows in the order the CLI sees them (T3653; Mac
/// `everyControllerFrontToBack`, win32 T3185 `listOrder`). In single-window
/// mode every workspace is a window to the CLI: the one on show first, then
/// the parked ones most recently shown first (`Workspaces.order`). GTK's own
/// list cannot say that - only the shared toplevel is ever focused, so it
/// would rank workspaces by creation. Anything the host does not manage
/// (every window, in `separate` mode; the quick terminal) follows in GTK's
/// order, most recently focused first.
fn listOrder(arena: Allocator, app: Context) Allocator.Error![]const *Window {
    var out: std.ArrayList(*Window) = .empty;
    for (Workspaces.order()) |w| {
        if (!w.isFrame()) try out.append(arena, w);
    }
    var it = windowIterator(app);
    while (it.next()) |w| {
        if (!Workspaces.manages(w)) try out.append(arena, w);
    }
    return out.items;
}

/// Whether `window` is the window the person is typing into (T3653). A
/// workspace is active when it is on show and the shared toplevel is active:
/// the toplevel's GtkWindow belongs to whichever workspace loaded it, so its
/// own bit would call that workspace active while another is on show in it,
/// and never the one actually on show.
fn windowActive(window: *Window) bool {
    if (!Workspaces.manages(window)) return window.as(gtk.Window).isActive() != 0;
    if (Workspaces.active() != window) return false;
    const t = Workspaces.physical() orelse return false;
    return t.as(gtk.Window).isActive() != 0;
}

pub const PaneAt = struct { window: *Window, surface: *Surface };

/// Every terminal pane in every window and tab, in order.
const PaneIterator = struct {
    windows: WindowIterator,
    window: ?*Window = null,
    tab: usize = 0,
    tree: ?*const Surface.Tree = null,
    leaf: usize = 0,

    fn next(self: *PaneIterator) ?PaneAt {
        while (true) {
            if (self.tree) |tree| {
                while (self.leaf < tree.nodes.len) {
                    const i = self.leaf;
                    self.leaf += 1;
                    switch (tree.nodes[i]) {
                        .leaf => |s| return .{ .window = self.window.?, .surface = s },
                        .split => {},
                    }
                }
                self.tree = null;
            }
            const window = self.window orelse {
                self.window = self.windows.next() orelse return null;
                self.tab = 0;
                continue;
            };
            const tab_view = window.getTabView();
            const pages: usize = @intCast(@max(tab_view.getNPages(), 0));
            if (self.tab >= pages) {
                self.window = null;
                continue;
            }
            const page = tab_view.getNthPage(@intCast(self.tab));
            self.tab += 1;
            const tab = gobject.ext.cast(Tab, page.getChild()) orelse continue;
            self.tree = tab.getSplitTree().getTree() orelse continue;
            self.leaf = 0;
        }
    }
};

fn paneIterator(app: Context) PaneIterator {
    return .{ .windows = windowIterator(app) };
}

/// One tab's terminal panes, in split order (T3818): the unit the Activity
/// Monitor's "Window / Pane" column names panes within (win32
/// `activity_view.collectPanes`, one (window, tab) group at a time).
pub const TabGroup = struct {
    window: *Window,
    tab_index: usize,
    tab_count: usize,
    /// Borrowed from the tab; valid until the GTK main loop runs again.
    tab_title: []const u8,
    surfaces: []const *Surface,
};

/// Every tab of every window, in the CLI's window order, with its panes.
pub fn tabGroups(arena: Allocator, app: Context) Allocator.Error![]const TabGroup {
    var out: std.ArrayList(TabGroup) = .empty;
    for (try listOrder(arena, app)) |window| {
        const tab_view = window.getTabView();
        const pages: usize = @intCast(@max(tab_view.getNPages(), 0));
        for (0..pages) |i| {
            const page = tab_view.getNthPage(@intCast(i));
            const tab = gobject.ext.cast(Tab, page.getChild()) orelse continue;
            const tree = tab.getSplitTree().getTree() orelse continue;
            var surfaces: std.ArrayList(*Surface) = .empty;
            for (tree.nodes) |node| switch (node) {
                .leaf => |s| try surfaces.append(arena, s),
                .split => {},
            };
            try out.append(arena, .{
                .window = window,
                .tab_index = i,
                .tab_count = pages,
                .tab_title = cstr(page.getTitle()),
                .surfaces = surfaces.items,
            });
        }
    }
    return out.items;
}

/// A window's IPC name, minting `window-N` the first time one is asked for
/// (win32 mints at creation; the name a caller sees is the same either way).
/// Null only on OOM.
var window_counter: u64 = 0;

pub fn windowName(app: Context, window: *Window) ?[]const u8 {
    if (window.ipcName()) |n| return n;
    var buf: [32]u8 = undefined;
    // Bounded: a pane can be named `window-N` too.
    for (0..64) |_| {
        window_counter += 1;
        const name = std.fmt.bufPrint(&buf, "window-{d}", .{window_counter}) catch return null;
        if (nameTaken(app, name)) continue;
        window.setIpcName(name);
        return window.ipcName();
    }
    return null;
}

/// Whether any window or pane already holds `name` (for minting, and for a
/// restored relay window that must not steal a name, T3671).
pub fn nameTaken(app: Context, name: []const u8) bool {
    var windows = windowIterator(app);
    while (windows.next()) |w| {
        if (w.ipcName()) |n| if (std.mem.eql(u8, n, name)) return true;
    }
    var panes = paneIterator(app);
    while (panes.next()) |p| {
        if (p.surface.ipcName()) |n| if (std.mem.eql(u8, n, name)) return true;
    }
    return false;
}

/// A window or a pane: the window-or-pane verbs' `Target` (verbs.zig, T3374).
pub const Target = union(enum) {
    window: *Window,
    pane: PaneAt,

    pub fn window_(self: Target) *Window {
        return switch (self) {
            .window => |w| w,
            .pane => |p| p.window,
        };
    }

    /// The pane a target means: the pane, or a window's active pane.
    fn surface(self: Target) ?*Surface {
        return switch (self) {
            .window => |w| w.getActiveSurface(),
            .pane => |p| p.surface,
        };
    }
};

pub const Resolved = union(enum) {
    found: Target,
    /// Panes in several windows hold the name, none of them the caller's.
    ambiguous: []const []const u8,
    not_found,
};

/// What `name` means, by T2250's order: a pane id first (an id names exactly
/// one pane), then `target_lookup.pick` over the named windows and panes.
pub fn resolve(arena: Allocator, app: Context, name: []const u8) Allocator.Error!Resolved {
    var panes = paneIterator(app);
    while (panes.next()) |p| {
        if (std.mem.eql(u8, p.surface.paneId(), name)) return .{ .found = .{ .pane = p } };
    }

    var candidates: std.ArrayList(target_lookup.Candidate) = .empty;
    var targets: std.ArrayList(Target) = .empty;
    var windows = windowIterator(app);
    while (windows.next()) |w| {
        const wn = windowName(app, w) orelse continue;
        if (!std.mem.eql(u8, wn, name)) continue;
        try candidates.append(arena, .{ .kind = .window, .window_name = wn });
        try targets.append(arena, .{ .window = w });
    }
    panes = paneIterator(app);
    while (panes.next()) |p| {
        const n = p.surface.ipcName() orelse continue;
        if (!std.mem.eql(u8, n, name)) continue;
        try candidates.append(arena, .{
            .kind = .pane,
            .window_name = windowName(app, p.window) orelse "",
            .in_caller_window = caller_window != null and p.window == caller_window.?,
        });
        try targets.append(arena, .{ .pane = p });
    }

    return switch (try target_lookup.pick(arena, candidates.items)) {
        .found => |i| .{ .found = targets.items[i] },
        .ambiguous => |w| .{ .ambiguous = w },
        .not_found => .not_found,
    };
}

/// `resolve` with no caller window: what a GLOBAL name (a window's) means.
fn resolveGlobal(arena: Allocator, app: Context, name: []const u8) Allocator.Error!Resolved {
    const saved = caller_window;
    caller_window = null;
    defer caller_window = saved;
    return resolve(arena, app, name);
}

/// The reply for a name `resolve` did not find: the ambiguity sentence when
/// several windows hold it, else the handler's own not-found text.
pub fn missingResponse(
    arena: Allocator,
    resolved: Resolved,
    name: []const u8,
    comptime fmt: []const u8,
    args: anytype,
) Allocator.Error![]u8 {
    switch (resolved) {
        .ambiguous => |windows| {
            const msg = try target_lookup.ambiguityError(arena, name, windows);
            return try server.errorResponse(c_alloc, "{s}", .{msg});
        },
        else => return try server.errorResponse(c_alloc, fmt, args),
    }
}

/// The window a default-target verb means: the active one, else the most
/// recently created (the head of GTK's window list is the most recent).
/// The pane of ours that holds agent session `session_id` (T3674, the
/// machine chooser's Show): with `device` null a LOCAL pane (no remote link),
/// else a pane riding relay device `device`. A session id is only unique on
/// its own agent, so the machine is part of the question.
pub fn paneHoldingSession(app: Context, session_id: []const u8, device: ?[]const u8) ?PaneAt {
    if (session_id.len == 0) return null;
    var it = paneIterator(app);
    while (it.next()) |p| {
        const sid = p.surface.agentSessionId() orelse continue;
        if (!std.mem.eql(u8, sid, session_id)) continue;
        const link = p.surface.remoteLink();
        if (device) |d| {
            const l = link orelse continue;
            switch (l.machine) {
                .relay => |r| if (std.mem.eql(u8, r.device, d)) return p,
                .tcp => {},
            }
        } else if (link == null) return p;
    }
    return null;
}

/// Bring `p`'s pane forward: its tab, its window, the keyboard.
pub fn focusPane(p: PaneAt) void {
    if (tabOf(p.window, p.surface)) |tab| tab.getSplitTree().focusSurface(p.surface);
    p.surface.present();
}

/// The window a seam with no `--target` acts on: the active one, else the
/// first.
pub fn frontWindowOf(app: Context) ?*Window {
    return frontWindow(app);
}

/// In single-window mode a workspace is "active" only on show (T3653), and
/// the fallback is the workspace on show, never the parked one whose own
/// GtkWindow is the shared toplevel.
fn frontWindow(app: Context) ?*Window {
    var arena_state = std.heap.ArenaAllocator.init(c_alloc);
    defer arena_state.deinit();
    const windows = listOrder(arena_state.allocator(), app) catch return null;
    for (windows) |w| if (windowActive(w)) return w;
    return if (windows.len > 0) windows[0] else null;
}

// ---------------------------------------------------------------------------
// The pane a new window or split runs.

/// The shell `--command` runs in: `--shell`, then `command-shell`, then
/// `$SHELL`, then `/bin/sh` (the Mac's `resolveShell`, less its passwd
/// lookup: a pane without `$SHELL` is a broken login anyway).
fn resolveShell(app: Context, shell_flag: ?[]const u8) []const u8 {
    if (server.nonEmpty(shell_flag)) |s| return s;
    const config = app.getConfig();
    defer config.unref();
    if (config.get().@"command-shell") |s| if (s.len > 0) return s;
    if (std.posix.getenv("SHELL")) |s| if (s.len > 0) return s;
    return "/bin/sh";
}

/// The command a new pane runs (null: the configured shell). `-e` execs its
/// argv verbatim; `--command` runs in a login shell that stays open after it
/// (the Mac's `wrapCommandInShell`: `<sh> -lic '<cmd>; exec <sh> -li'`), so a
/// pane opened to run something is still a pane `+send-keys` can drive;
/// `--shell` alone opens that shell (T1665).
fn paneCommand(
    arena: Allocator,
    app: Context,
    e_args: []const [:0]const u8,
    command: ?[]const u8,
    shell_flag: ?[]const u8,
) Allocator.Error!?configpkg.Command {
    if (e_args.len > 0) return .{ .direct = e_args };
    if (server.nonEmpty(command)) |cmd| {
        const sh = resolveShell(app, shell_flag);
        var escaped: std.ArrayList(u8) = .empty;
        for (cmd) |ch| {
            if (ch == '\'') try escaped.appendSlice(arena, "'\\''") else try escaped.append(arena, ch);
        }
        return .{ .shell = try std.fmt.allocPrintSentinel(
            arena,
            "{s} -lic '{s}; exec {s} -li'",
            .{ sh, escaped.items, sh },
            0,
        ) };
    }
    if (server.nonEmpty(shell_flag)) |sh| {
        const argv = try arena.alloc([:0]const u8, 1);
        argv[0] = try arena.dupeZ(u8, sh);
        return .{ .direct = argv };
    }
    return null;
}

/// `--env` plus the pane/window name variables, as `KEY=VALUE` strings.
fn paneEnv(
    arena: Allocator,
    env: []const verb_args.EnvVar,
    window_name: ?[]const u8,
    pane_name: ?[]const u8,
) Allocator.Error![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    for (env) |e| try out.append(arena, try std.fmt.allocPrint(arena, "{s}={s}", .{ e.key, e.value }));
    if (window_name) |w| try out.append(arena, try std.fmt.allocPrint(arena, "GHOZTTY_WINDOW_NAME={s}", .{w}));
    if (pane_name) |p| try out.append(arena, try std.fmt.allocPrint(arena, "GHOZTTY_PANE_NAME={s}", .{p}));
    return out.items;
}

fn workingDirectory(arena: Allocator, wd: ?[]const u8) Allocator.Error!?[:0]const u8 {
    const v = server.nonEmpty(wd) orelse return null;
    return try arena.dupeZ(u8, v);
}

/// A `ghoztty://` link clicked in a viewer pane (T3415; win32's
/// `handleUrlSchemeLink`): the scheme's one action, `focus`, run in THIS app
/// through the shared verb body - so the name is looked up from the clicking
/// pane's window first and an unknown or ambiguous name fails the way the
/// CLI's does. Never handed to the desktop, which would reach whichever build
/// registered the scheme. A link that focuses nothing - a malformed one, or a
/// name nothing (or more than one window) holds - says so in the scheme's
/// `Can't focus` dialog (T3579), as the Mac's `GhozttyURLScheme.Failure` and
/// win32's `handleInApp` do; it never logs alone.
pub fn focusLink(app: Context, url: []const u8, caller_pane: ?[]const u8) void {
    var name_buf: [url_activation.max_target]u8 = undefined;
    const cmd = url_scheme.parse(url, &name_buf) orelse {
        log.info("viewer link: unsupported ghoztty link {s}", .{url});
        return gtk_url_scheme.present(.{ .unsupported_link = url }, app);
    };
    switch (cmd) {
        .focus => |name| {
            var arg_buf: [600]u8 = undefined;
            const arg = std.fmt.bufPrint(&arg_buf, "--target={s}", .{name}) catch
                return gtk_url_scheme.present(.{ .unsupported_link = url }, app);
            const argv = [_][]const u8{arg};
            const reply = verbs.focus(@This(), app, .{
                .action = "focus",
                .arguments = &argv,
                .caller_pane = caller_pane,
            }) catch return;
            const r = reply orelse return;
            defer replyAllocator(app).free(r);
            log.info("viewer link: focus {s}: {s}", .{ name, r });
            const outcome = url_activation.replyOutcome(r);
            if (url_activation.failureFor(outcome, name)) |f| gtk_url_scheme.present(f, app);
        },
    }
}

/// Raise and focus a target: `--focus` on a verb, and the `focus` action. A
/// pane goes through the surface's own present request, which selects its
/// tab first (a pane in a background tab is otherwise focused out of sight,
/// win32's T555) and then raises the window - the one path a bell or a
/// notification click takes too. Raising is `gtk_window_present`, which on
/// Wayland is an xdg-activation request the compositor may decline; inside
/// the app the pane is focused either way. The default (no `--focus`) never
/// asks. Whether the compositor said yes is logged a moment later
/// (`watchActivation`), since it answers after the reply has gone (T3381).
pub fn focusTarget(target: Target) void {
    const window = target.window_();
    if (target.surface()) |s| {
        if (tabOf(window, s)) |tab| tab.getSplitTree().focusSurface(s);
        s.present();
    } else window.bringForward();
    // A pane just made (`+split --focus`) can be asked before its window
    // has connected its present request: a parked workspace still goes on
    // show (T3649), its pane focused by the hand-off.
    if (Workspaces.isParked(window)) window.bringForward();
    // In single-window mode the window the compositor activates is the
    // shared toplevel, never a workspace's own (T3649).
    watchActivation(if (Workspaces.manages(window)) Workspaces.physical() orelse window else window);
}

/// The note a `--focus` reply carries when the request cannot be expected to
/// raise anything: no window of this app holds the keyboard, so the
/// activation request goes out with no recent input of ours behind it, and a
/// Wayland compositor (or an X11 window manager's focus-stealing prevention)
/// may keep the window behind the active app. Null when one of ours is
/// active, which is the usual case of a command run from a Ghoztty pane.
/// Read BEFORE anything is created or raised (T3381).
pub fn focusNote(app: Context) ?[]const u8 {
    var windows = windowIterator(app);
    while (windows.next()) |w| if (w.as(gtk.Window).isActive() != 0) return null;
    // T3653: the shared toplevel kept as a frame (T3652) is no listed window,
    // and it is still the window holding the keyboard.
    if (Workspaces.physical()) |t| if (t.as(gtk.Window).isActive() != 0) return null;
    return focus_may_be_declined;
}

pub const focus_may_be_declined = "--focus: Ghoztty is not the active app, so the compositor may keep the window behind the app that is (it asks through xdg-activation); the pane is focused inside its window either way";

/// How long the compositor gets to answer an activation request before the
/// app logs what it decided.
const activation_check_ms = 1000;

/// Log, once the compositor has had time to answer, whether `--focus`
/// actually activated `window` - the only place a declined request shows,
/// since `present` returns before the compositor decides (T3381).
fn watchActivation(window: *Window) void {
    _ = window.as(gobject.Object).ref();
    _ = glib.timeoutAdd(activation_check_ms, activationChecked, window);
}

fn activationChecked(ud: ?*anyopaque) callconv(.c) c_int {
    const window: *Window = @ptrCast(@alignCast(ud orelse return @intFromBool(glib.SOURCE_REMOVE)));
    defer window.as(gobject.Object).unref();
    if (window.as(gtk.Window).isActive() != 0)
        log.info("focus: the compositor activated the window", .{})
    else
        log.info("focus: the compositor declined to activate the window; the pane is focused inside it", .{});
    return @intFromBool(glib.SOURCE_REMOVE);
}

// ---------------------------------------------------------------------------
// focus (the `ghoztty://` scheme's one action) and +close

/// `focus` (the `ghoztty://` scheme's one action) and `+close` are the shared
/// bodies in `apprt/ipc/verbs.zig` (T3374), over the model below: the same
/// arguments, the same sentences and the same idempotence as win32.
pub fn handleFocus(app: Context, request: Request) Allocator.Error!?[]u8 {
    return verbs.focus(@This(), app, request);
}

pub fn handleClose(app: Context, request: Request) Allocator.Error!?[]u8 {
    return verbs.close(@This(), app, request);
}

/// `+reload` (T3413): the shared body in `apprt/ipc/verbs.zig`, win32's
/// arguments and sentences. A viewer pane (or a window's focused one) reloads
/// in place, bypassing caches; `--config` reloads the app's configuration.
pub fn handleReload(app: Context, request: Request) Allocator.Error!?[]u8 {
    return verbs.reload(@This(), app, request);
}

/// `+reload --config` (T3369): the GTK `reload_config` action, hard (the
/// config files are read again, as SIGUSR2 and the menu item do), app-wide -
/// win32's T893 body, so both answer with the same sentence on failure. The
/// action propagates through `config_change` to every window and terminal.
pub fn reloadConfig(app: Context, arena: Allocator) Allocator.Error!?[]const u8 {
    _ = app.performAction(.app, .reload_config, .{ .soft = false }) catch |err| {
        return try std.fmt.allocPrint(arena, "config reload failed: {}", .{err});
    };
    return null;
}

pub fn reloadViewer(target: Target) verbs.ReloadOutcome {
    const s = target.surface() orelse return .gone;
    const viewer = s.getViewer() orelse return switch (target) {
        .pane => .terminal,
        .window => .focused_terminal,
    };
    viewer.reloadContent(.chrome);
    return .reloaded;
}

/// What a name means, by T2250's order (`resolve`), or the ambiguity sentence.
pub fn lookupTarget(app: Context, arena: Allocator, name: []const u8) Allocator.Error!verbs.TargetLookup(Target) {
    return switch (try resolve(arena, app, name)) {
        .found => |t| .{ .found = t },
        .ambiguous => |windows| .{ .ambiguous = try target_lookup.ambiguityError(arena, name, windows) },
        .not_found => .not_found,
    };
}

/// A dialog is up over the window (T2938, Mac `attachedSheet`).
pub fn closeConfirmationOpen(target: Target) bool {
    return target.window_().hasOpenDialog();
}

/// `--force` dismisses it unanswered. GTK dialogs are not modal loops on this
/// stack (win32's are), so the close follows at once.
pub fn dismissConfirmations(_: Context, target: Target, name: []const u8) verbs.Dismissed {
    const window = target.window_();
    // Bounded: a dialog may still read as visible while it animates out.
    for (0..8) |_| if (!window.dismissOpenDialog()) break;
    log.info("IPC: +close --force '{s}': dismissed the confirmation", .{name});
    return .close_now;
}

/// Close a pane (its window too, when it was the last one) or a window, with
/// no confirmation. A pane is parked for undo like a keyboard close (T3384),
/// unless `--force` (T2938, Mac `forceCloseSurface`): no undo, it ends now.
pub fn closeTarget(_: Context, target: Target, force: bool) bool {
    switch (target) {
        .pane => |p| {
            const tab = tabOf(p.window, p.surface) orelse return false;
            const was = CloseUndo.bypass;
            CloseUndo.bypass = force;
            defer CloseUndo.bypass = was;
            return tab.getSplitTree().closeSurfaceNow(p.surface);
        },
        // T3652: through the workspace close, so the shared toplevel's own
        // workspace closing keeps the window for the others.
        // T3665: parked for undo like any window close, unless `--force`.
        .window => |w| {
            const was = CloseUndo.bypass;
            CloseUndo.bypass = force;
            defer CloseUndo.bypass = was;
            w.closeNow();
        },
    }
    return true;
}

// ---------------------------------------------------------------------------
// +new-window, +split, +rename: the shared bodies in `apprt/ipc/verbs.zig`
// (T3375) - win32's argument checks, idempotence, name collisions, anchor
// precedence, sentences and replies - over the model below, which only builds
// the window or the pane.

pub fn handleNewWindow(app: Context, request: Request) Allocator.Error!?[]u8 {
    return verbs.newWindow(@This(), app, request);
}

pub fn handleSplit(app: Context, request: Request) Allocator.Error!?[]u8 {
    return verbs.split(@This(), app, request);
}

pub fn handleRename(app: Context, request: Request) Allocator.Error!?[]u8 {
    return verbs.rename(@This(), app, request);
}

/// What a WINDOW name means: `resolve` with no caller window, since window
/// names are global (T2250). A name panes hold is refused as a window name
/// whatever they are, so the ambiguity needs no sentence.
pub fn lookupWindowName(app: Context, arena: Allocator, name: []const u8) Allocator.Error!verbs.TargetLookup(Target) {
    return switch (try resolveGlobal(arena, app, name)) {
        .found => |t| .{ .found = t },
        .ambiguous => .{ .ambiguous = "" },
        .not_found => .not_found,
    };
}

pub fn isPane(target: Target) bool {
    return target == .pane;
}

/// Open the window `+new-window` asked for, once the shared checks passed.
/// A `--from-focused` window on a REMOTE front window never reaches here:
/// `newWindowFromFocused` opens it on that machine (T3597).
pub fn openWindow(
    app: Context,
    arena: Allocator,
    request: Request,
    args: verb_args.VerbArgs,
    plan: verbs.WindowPlan,
) Allocator.Error!verbs.Opened {
    _ = request;
    // `--focus` (T1797, T3381): only then is the window presented (an
    // activation request); without it the window is shown in the background.
    // Whether the request can be expected to work is read before the window
    // exists, since the new window is not active yet either.
    const note: ?[]const u8 = if (args.focus) focusNote(app) else null;
    // `--view` (T3411): the first pane is a VIEWER, with no shell to build a
    // command, cwd or environment for. The inline split's pane is still a
    // terminal, as on win32.
    const view = try viewLocation(arena, args);
    // A viewer keeps the cwd, though: it is the repository a `git-diff:` /
    // `git-status:` view diffs (T3417).
    const window = if (view) |location|
        app.newWindowForIpc(null, try workingDirectory(arena, args.working_directory), &.{}, location, args.focus)
    else
        app.newWindowForIpc(
            try paneCommand(arena, app, args.e_args, args.command, args.shell),
            try workingDirectory(arena, args.working_directory),
            try paneEnv(arena, args.env, args.target, plan.first_pane_env_name),
            null,
            args.focus,
        );
    if (args.focus) watchActivation(window);

    if (args.target) |t| window.setIpcName(t) else _ = windowName(app, window);
    if (plan.first_pane_name) |n| if (window.getActiveSurface()) |s| s.setIpcName(n);

    // T92: an empty `--title=` means "no pin".
    if (args.title) |title| if (title.len > 0) window.setTitleOverride(title);

    // The window's gradient desk (T3566): a programmatic window is on the
    // shared ocean unless `--color=random` in the elevated style gives it
    // its OWN gradient - and then the terminal keeps its theme colour.
    // Otherwise `--color` (T67, T3382) tints the window's first pane -
    // background, contrast foreground and adjusted palette (Mac
    // applyColorScheme).
    const style = style: {
        const config = app.getConfig();
        defer config.unref();
        break :style Window.paneStyleOf(config.get());
    };
    window.setDeskVariant(pane_style.variantForColor(args.color, style));
    if (!pane_style.colorIsWindowGradient(args.color, style)) {
        if (resolveColor(args.color)) |tint| if (window.getActiveSurface()) |s| s.applyBackgroundTint(tint);
    }

    // DEBUG-ONLY test seam (T3367): the window named by
    // GHOZTTY_TEST_ASK_TO_CLOSE opens with its close confirmation up, so
    // `+close` over a dialog can be tested with no input to raise one.
    if (comptime build_config.is_debug) if (std.posix.getenv("GHOZTTY_TEST_ASK_TO_CLOSE")) |want| {
        if (args.target) |t| if (std.mem.eql(u8, t, want)) window.testAskToClose();
    };

    // The inline split. One that fails leaves the window, which is what was
    // asked for, so the reply stays `created` (win32's answer).
    if (plan.split) |dir| split: {
        const tab = window.getSelectedTab() orelse {
            log.warn("IPC inline split failed: the new window has no tab", .{});
            break :split;
        };
        const parent = window.getActiveSurface();
        const split_cmd = server.nonEmpty(args.split_command);
        const s = tab.getSplitTree().newSplitAt(treeDirection(dir), parent, .{
            .command = if (split_cmd) |cmd| try paneCommand(arena, app, &.{}, cmd, args.shell) else null,
            .env = try paneEnv(arena, &.{}, args.target, args.name),
            .at = parent,
            .focus = args.focus,
        }) catch |err| {
            log.warn("IPC inline split failed err={}", .{err});
            break :split;
        };
        // `--split-color` (T67): the inline split's own tint, over the one
        // it inherited from the first pane.
        if (resolveColor(args.split_color)) |tint| s.applyBackgroundTint(tint);
        if (args.name) |n| s.setIpcName(n);
    }

    return .{ .created = note };
}

pub const WindowHandle = *Window;
pub const PaneHandle = PaneAt;

pub fn windowOfTarget(target: Target) *Window {
    return target.window_();
}

pub fn paneOfTarget(target: Target) ?PaneAt {
    return switch (target) {
        .pane => |p| p,
        .window => null,
    };
}

pub fn paneTarget(pane: PaneAt) Target {
    return .{ .pane = pane };
}

pub fn paneWindow(pane: PaneAt) *Window {
    return pane.window;
}

pub fn activePane(window: *Window) ?PaneAt {
    const surface = window.getActiveSurface() orelse return null;
    return .{ .window = window, .surface = surface };
}

pub fn defaultWindow(app: Context) ?*Window {
    return frontWindow(app);
}

pub fn callerPane(app: Context, args: verb_args.VerbArgs) ?PaneAt {
    return callerAnchor(app, args);
}

pub fn paneId(pane: PaneAt) []const u8 {
    return pane.surface.paneId();
}

/// What holds `name` where a `+split --name` into `window` would put it, for
/// `split_name_collision`: a window of that name anywhere (window names are
/// global), else a pane of that name in `window`.
pub fn nameHolderIn(app: Context, name: []const u8, window: *Window) ?verbs.NameHolder(Target) {
    var windows = windowIterator(app);
    while (windows.next()) |w| {
        const wn = windowName(app, w) orelse continue;
        if (std.mem.eql(u8, wn, name)) return .{
            .target = .{ .window = w },
            .existing = .{ .kind = .window, .window_name = wn },
        };
    }
    const p = namedPaneIn(window, app, name) orelse return null;
    // A viewer of that name is "already what was asked for" only when it
    // shows the same thing (T2184's reuse rule, decided in the shared code).
    const kind: @FieldType(verbs.NameHolder(Target), "existing").Kind = if (p.surface.getViewer()) |v|
        .{ .viewer = .{ .location = v.currentLocation(), .home_location = v.location } }
    else
        .terminal;
    return .{
        .target = .{ .pane = p },
        .existing = .{ .kind = kind, .window_name = windowName(app, window) orelse "" },
    };
}

/// The resolved `--view` location, or null when this is not a viewer
/// request (T3411). Relative paths resolve against `--working-directory`,
/// which the CLI seeds with the caller's cwd; `git-*:` specs, URLs and
/// `about:blank` pass through.
fn viewLocation(arena: Allocator, args: verb_args.VerbArgs) Allocator.Error!?[:0]const u8 {
    const view = server.nonEmpty(args.view) orelse return null;
    return try viewer_scheme.resolveLocation(arena, view, server.nonEmpty(args.working_directory));
}

fn treeDirection(dir: verbs.SplitDirection) Surface.Tree.Split.Direction {
    return switch (dir) {
        .right => .right,
        .down => .down,
        .left => .left,
        .up => .up,
    };
}

/// Open the pane `+split` asked for at `at`, named `--name` (not for
/// `--from-focused`, which mirrors the keyboard split: it inherits everything
/// and names nothing). Null when none opened.
pub fn createSplit(
    app: Context,
    arena: Allocator,
    args: verb_args.VerbArgs,
    window: *Window,
    at: PaneAt,
    spec: verbs.SplitSpec,
) Allocator.Error!?PaneAt {
    const tab = tabOf(window, at.surface) orelse return null;
    const inherit = spec.inherit;
    const name: ?[]const u8 = if (inherit) null else args.name;

    // `--view` (T3411): a VIEWER split. None of the shell plumbing below
    // applies - no command, cwd or environment to give a pane with no pty.
    if (try viewLocation(arena, args)) |location| {
        const surface = tab.getSplitTree().newSplitAt(treeDirection(spec.direction), at.surface, .{
            .view = location,
            // The repository a diff view diffs (T3417).
            .working_directory = try workingDirectory(arena, args.working_directory),
            .at = at.surface,
            .ratio = spec.ratio,
            .focus = args.focus,
        }) catch |err| {
            log.warn("IPC viewer split failed err={}", .{err});
            return null;
        };
        if (name) |n| surface.setIpcName(n);
        return .{ .window = window, .surface = surface };
    }

    const command = args.split_command orelse args.command;
    const surface = tab.getSplitTree().newSplitAt(treeDirection(spec.direction), at.surface, .{
        .command = if (inherit) null else try paneCommand(arena, app, args.e_args, command, args.shell),
        .working_directory = if (inherit) null else try workingDirectory(arena, args.working_directory),
        .env = if (inherit) &.{} else try paneEnv(arena, args.env, windowName(app, window), name),
        .at = at.surface,
        .ratio = spec.ratio,
        .focus = args.focus,
        // T3597: off a remote machine's pane, `--command` is that machine's
        // to run, verbatim - never the local shell wrapping above.
        .remote_command = if (inherit) null else server.nonEmpty(command),
    }) catch |err| {
        log.warn("IPC split failed err={}", .{err});
        return null;
    };
    // `--color` (T67): the new pane's own tint, over the one it inherited.
    if (resolveColor(args.color)) |tint| surface.applyBackgroundTint(tint);
    if (name) |n| surface.setIpcName(n);
    return .{ .window = window, .surface = surface };
}

/// A `--color` / `--split-color` value: `#rgb`, `#rrggbb`, or `random` (a
/// fresh dark muted color, the Mac randomDarkColor). Null for none or for
/// anything else (win32 `resolveColor`).
fn resolveColor(value: ?[]const u8) ?color_math.Rgb {
    const v = value orelse return null;
    if (std.mem.eql(u8, v, "random")) return color_math.randomDark(std.crypto.random);
    return color_math.parseHex(v);
}

/// Pin `title` on the target's window (null clears it, T92). T3702 (win32
/// T2404, Mac `windowTitleIsUsers`): a title the user put up - a window pin
/// the sidebar set, or any tab's pin - outranks a script's, so it is left
/// alone and reported (`pane_sidebar_all.renameKept`). Checked and set on
/// this one main-loop turn, so a user rename cannot land between them.
pub fn renameWindow(_: Context, target: Target, title: ?[]const u8) verbs.Renamed {
    const window = target.window_();
    const target_tab: ?*Tab = switch (target) {
        .window => |w| w.getSelectedTab(),
        .pane => |p| tabOf(p.window, p.surface),
    };
    var other_pin: ?[]const u8 = null;
    const tab_view = window.getTabView();
    const pages: usize = @intCast(@max(tab_view.getNPages(), 0));
    for (0..pages) |i| {
        const tab = gobject.ext.cast(Tab, tab_view.getNthPage(@intCast(i)).getChild()) orelse continue;
        if (target_tab != null and tab == target_tab.?) continue;
        if (tab.titleOverride()) |t| if (t.len > 0) {
            other_pin = t;
            break;
        };
    }
    const target_pin: ?[]const u8 = if (target_tab) |t| t.titleOverride() else null;
    if (pane_sidebar_all.renameKept(window.titleOverride(), window.titleSetByUser(), target_pin, other_pin)) |kept| {
        log.info("IPC rename kept the user's title={s}", .{kept});
        return .{ .kept = kept };
    }
    window.setTitleOverride(title);
    return .renamed;
}

/// The pane in `window` named `name`.
fn namedPaneIn(window: *Window, app: Context, name: []const u8) ?PaneAt {
    var it = paneIterator(app);
    while (it.next()) |p| {
        if (p.window != window) continue;
        const n = p.surface.ipcName() orelse continue;
        if (std.mem.eql(u8, n, name)) return p;
    }
    return null;
}

/// The tab holding `surface` in `window`.
pub fn tabOf(window: *Window, surface: *Surface) ?*Tab {
    const tab_view = window.getTabView();
    const pages: usize = @intCast(@max(tab_view.getNPages(), 0));
    for (0..pages) |i| {
        const page = tab_view.getNthPage(@intCast(i));
        const tab = gobject.ext.cast(Tab, page.getChild()) orelse continue;
        const tree = tab.getSplitTree().getTree() orelse continue;
        var it = tree.iterator();
        while (it.next()) |entry| {
            if (entry.view == surface) return tab;
        }
    }
    return null;
}

/// The pane a command with no explicit anchor splits off: the one it was run
/// from (`--caller-pane`, T1079), when it still exists.
fn callerAnchor(app: Context, args: verb_args.VerbArgs) ?PaneAt {
    const id = verb_args.callerAnchorPane(args, app, paneAlive) orelse return null;
    var it = paneIterator(app);
    while (it.next()) |p| {
        if (std.mem.eql(u8, p.surface.paneId(), id)) return p;
    }
    return null;
}

fn paneAlive(app: Context, id: []const u8) bool {
    var it = paneIterator(app);
    while (it.next()) |p| {
        if (std.mem.eql(u8, p.surface.paneId(), id)) return true;
    }
    return false;
}

// ---------------------------------------------------------------------------
// +rearrange (T3368)

/// `+rearrange --layout=<json>`: replace the active tab's whole split layout
/// with one whose every leaf names a pane already in it, so panes MOVE rather
/// than being created. Win32's `handleRearrange` order and sentences: the
/// shared `validateLayout` / `firstDuplicate` checks first, then the window
/// (`--target`, else the caller's window, T1079, else the front one), then
/// every pane against that window's active tab. A pane the layout omits is
/// closed (T128) - parked for `undo-timeout` first, so Ctrl+Shift+Z puts the
/// previous layout back with it (T3384, `CloseUndo.rearrange`).
pub fn handleRearrange(app: Context, request: Request) Allocator.Error!?[]u8 {
    var arena_state = std.heap.ArenaAllocator.init(c_alloc);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const args = try verb_args.parseVerbArgs(arena, request.arguments);
    const layout_json = args.layout orelse
        return try server.errorResponse(c_alloc, "--layout is required for +rearrange", .{});

    const layout = std.json.parseFromSliceLeaky(std.json.Value, arena, layout_json, .{}) catch
        return try server.errorResponse(c_alloc, "invalid layout JSON", .{});

    var names: std.ArrayList([]const u8) = .empty;
    if (try verb_args.validateLayout(arena, layout, &names)) |msg|
        return try server.errorResponse(c_alloc, "{s}", .{msg});
    if (names.items.len == 0)
        return try server.errorResponse(c_alloc, "layout must contain at least one pane", .{});
    if (verb_args.firstDuplicate(names.items)) |dupe|
        return try server.errorResponse(c_alloc, "duplicate pane name in layout: '{s}'", .{dupe});

    const window: *Window = if (args.target) |target| window: {
        const resolved = try resolve(arena, app, target);
        break :window switch (resolved) {
            .found => |e| e.window_(),
            else => return try missingResponse(arena, resolved, target, "target window '{s}' not found", .{target}),
        };
    } else if (callerAnchor(app, args)) |caller|
        // T1079: "rearrange this window" is the caller's window, not the one
        // the user clicked into since - the layout names ITS panes.
        caller.window
    else
        frontWindow(app) orelse
            return try server.errorResponse(c_alloc, "no focused window found", .{});

    const tab = window.getSelectedTab() orelse
        return try server.errorResponse(c_alloc, "no focused window found", .{});
    const split_tree = tab.getSplitTree();
    const tree = split_tree.getTree() orelse
        return try server.errorResponse(c_alloc, "no focused window found", .{});

    // Every leaf, resolved inside THIS tab. A pane name belongs to its window
    // (T2250), so a name is looked up in the target window rather than from
    // the caller's; a pane id names one pane wherever it is.
    var surfaces: std.StringHashMapUnmanaged(*Surface) = .empty;
    for (names.items) |name| {
        const surface = layoutPane(app, window, name) orelse
            return try server.errorResponse(c_alloc, "pane '{s}' not found in registry", .{name});
        if (!treeHas(tree, surface))
            return try server.errorResponse(c_alloc, "pane '{s}' is not in the target window", .{name});
        try surfaces.put(arena, name, surface);
    }

    // The replacement tree borrows the kept surfaces in a scratch arena;
    // `rearrange` clones it, taking the tree's own references (the boxed
    // copy clones with this arena's child allocator, so it is the app's -
    // the one every other tree in the widget is built with).
    var nodes: std.ArrayList(Surface.Tree.Node) = .empty;
    _ = try buildLayoutNode(arena, &nodes, layout, &surfaces);
    const borrowed: Surface.Tree = .{
        .arena = std.heap.ArenaAllocator.init(app.allocator()),
        .nodes = nodes.items,
        .zoomed = null,
    };
    CloseUndo.rearrange(split_tree, &borrowed);

    log.info("IPC +rearrange: window={s} panes={d}", .{ window.ipcName() orelse "-", names.items.len });
    return try c_alloc.dupe(u8, "{\"success\":true}");
}

/// The pane a `+rearrange` leaf names: a pane id anywhere, else a pane of
/// that name in `window`, else the same name in another window (which the
/// caller then refuses as "not in the target window").
fn layoutPane(app: Context, window: *Window, name: []const u8) ?*Surface {
    var it = paneIterator(app);
    while (it.next()) |p| {
        if (std.mem.eql(u8, p.surface.paneId(), name)) return p.surface;
    }
    if (namedPaneIn(window, app, name)) |p| return p.surface;
    it = paneIterator(app);
    while (it.next()) |p| {
        const n = p.surface.ipcName() orelse continue;
        if (std.mem.eql(u8, n, name)) return p.surface;
    }
    return null;
}

fn treeHas(tree: *const Surface.Tree, surface: *Surface) bool {
    var it = tree.iterator();
    while (it.next()) |entry| {
        if (entry.view == surface) return true;
    }
    return false;
}

/// Append the nodes for `node` (already passed `validateLayout`) preorder,
/// so the root lands at index 0; win32's `buildLayoutNode`. Returns its
/// handle.
fn buildLayoutNode(
    arena: Allocator,
    nodes: *std.ArrayList(Surface.Tree.Node),
    node: std.json.Value,
    surfaces: *const std.StringHashMapUnmanaged(*Surface),
) Allocator.Error!Surface.Tree.Node.Handle {
    const handle: Surface.Tree.Node.Handle = @enumFromInt(nodes.items.len);
    try nodes.append(arena, undefined);
    const obj = node.object;

    if (obj.get("pane")) |pane| {
        nodes.items[handle.idx()] = .{ .leaf = surfaces.get(pane.string).? };
        return handle;
    }

    // The ratio arrives as a percent (default 50), clamped like the Mac.
    const ratio_percent: f64 = switch (obj.get("ratio") orelse std.json.Value{ .float = 50 }) {
        .float => |v| v,
        .integer => |v| @floatFromInt(v),
        else => 50,
    };
    const ratio: f16 = @floatCast(@min(0.9, @max(0.1, ratio_percent / 100.0)));
    const split_layout: Surface.Tree.Split.Layout = if (std.ascii.eqlIgnoreCase(
        obj.get("direction").?.string,
        "horizontal",
    )) .horizontal else .vertical;

    const left = try buildLayoutNode(arena, nodes, obj.get("left").?, surfaces);
    const right = try buildLayoutNode(arena, nodes, obj.get("right").?, surfaces);
    nodes.items[handle.idx()] = .{ .split = .{
        .layout = split_layout,
        .ratio = ratio,
        .left = left,
        .right = right,
    } };
    return handle;
}

// ---------------------------------------------------------------------------
// +send-keys and +read: the shared bodies in apprt/ipc/verbs.zig (T3361),
// over the model below - the same argument handling, sentences and replies
// win32 answers with. A POSIX pty takes a bare LF as a line end, so nothing
// is rewritten on the way in; that mapping is a ConPTY necessity only win32
// has.

pub fn handleSendKeys(app: Context, request: Request) Allocator.Error!?[]u8 {
    return verbs.sendKeys(@This(), app, request);
}

pub fn handleRead(app: Context, request: Request) Allocator.Error!?[]u8 {
    return verbs.read(@This(), app, request);
}

pub const Terminal = apprt.ipc.CoreTerminal;
pub const input_line_ends: verbs.LineEnds = .pty;

pub fn replyAllocator(_: Context) Allocator {
    return c_alloc;
}

/// A pane id, a pane name or a window name (its active pane). A surface
/// whose core never came up is the "never finished starting up" state.
pub fn lookupTerminal(app: Context, name: []const u8) verbs.Lookup(Terminal) {
    var arena_state = std.heap.ArenaAllocator.init(c_alloc);
    defer arena_state.deinit();
    const resolved = resolve(arena_state.allocator(), app, name) catch return .not_found;
    const entry = switch (resolved) {
        .found => |e| e,
        else => return .not_found,
    };
    const surface = entry.surface() orelse return .gone;
    // A viewer pane has no pty to read or type into (T3411).
    if (surface.isViewer()) return .viewer;
    const core = surface.core() orelse return .not_started;
    return .{ .ready = .{ .core = core } };
}

/// A name nothing answers to may be one several windows hold (T2250).
pub fn notFoundResponse(app: Context, name: []const u8, fallback: []const u8) Allocator.Error![]u8 {
    var arena_state = std.heap.ArenaAllocator.init(c_alloc);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    return missingResponse(arena, try resolve(arena, app, name), name, "{s}", .{fallback});
}

// ---------------------------------------------------------------------------
// +version

/// The build's comptime identity, the same constants win32's provenance
/// reads (T3361).
const build_identity = @import("../ipc/build_identity.zig");

fn selfExe(buf: []u8) []const u8 {
    return std.fs.selfExePath(buf) catch "";
}

/// `handoff-quit` (win32's T1070, shared refusal in `os/ipc_handoff.zig`): a
/// launch of a DIFFERENT build asks this instance to quit so it can start in
/// its place. Not a CLI verb - only a launch carries the `handoff` identity -
/// and refused when the launch is this same build (quitting would close the
/// user's app for nothing). The quit itself is deferred until the reply is out.
pub fn handleHandoffQuit(app: Context, request: Request) Allocator.Error!?[]u8 {
    const own: ipc_handoff.Identity = .{
        .version = build_identity.version,
        .commit = build_identity.commit,
    };
    if (ipc_handoff.refuseHandoffQuit(request.handoff, own)) |why| {
        log.warn("handoff-quit refused: {s}", .{why});
        return try server.errorResponse(c_alloc, "{s}", .{why});
    }
    const launcher = request.handoff.?;
    log.warn("handoff-quit: quitting so the launch of {s} ({s}) can take over (persistence={})", .{
        launcher.version, launcher.exe, app.getConfig().get().@"session-persistence",
    });
    app.scheduleHandoffQuit();
    return try c_alloc.dupe(u8, "{\"success\":true}");
}

const ipc_handoff = @import("../../os/ipc_handoff.zig");

pub fn handleVersion(app: Context, _: Request) Allocator.Error!?[]u8 {
    var exe_buf: [std.fs.max_path_bytes]u8 = undefined;
    const exe = selfExe(&exe_buf);

    var out: std.Io.Writer.Allocating = .init(c_alloc);
    errdefer out.deinit();
    var jws: std.json.Stringify = .{ .writer = &out.writer };
    write: {
        jws.beginObject() catch break :write;
        jws.objectField("success") catch break :write;
        jws.write(true) catch break :write;
        jws.objectField("data") catch break :write;
        jws.beginObject() catch break :write;
        jws.objectField("version") catch break :write;
        jws.write(build_identity.version) catch break :write;
        jws.objectField("commit") catch break :write;
        jws.write(build_identity.commit) catch break :write;
        jws.objectField("mode") catch break :write;
        jws.write(build_identity.mode) catch break :write;
        jws.objectField("runtime") catch break :write;
        jws.write(build_identity.runtime) catch break :write;
        jws.objectField("update_check") catch break :write;
        jws.write(false) catch break :write;
        jws.objectField("exe") catch break :write;
        jws.write(exe) catch break :write;
        jws.objectField("pid") catch break :write;
        jws.write(@as(i64, std.c.getpid())) catch break :write;
        // T3399a: what a launch of another build reads before it offers
        // "Switch" (win32's T1070 fields): this app serves `handoff-quit`,
        // and whether quitting keeps the terminals (agent-hosted) or ends them.
        jws.objectField("handoff_quit") catch break :write;
        jws.write(true) catch break :write;
        jws.objectField("session_persistence") catch break :write;
        jws.write(app.getConfig().get().@"session-persistence") catch break :write;
        jws.endObject() catch break :write;
        jws.endObject() catch break :write;
        return try out.toOwnedSlice();
    }
    return error.OutOfMemory;
}

// ---------------------------------------------------------------------------
// +list

pub fn handleList(app: Context, request: Request) Allocator.Error!?[]u8 {
    // `--pid` is the Windows spelling of "which pane is this process in";
    // Linux has real ttys and the CLI answers `--tty` from the tree below.
    if (request.arguments) |argv| for (argv) |a| {
        if (std.mem.startsWith(u8, a, "--pid")) return try server.errorResponse(
            c_alloc,
            "--pid is the Windows form; on Linux use --tty=$(tty), or $GHOZTTY_PANE_ID names the pane directly",
            .{},
        );
    };

    var arena_state = std.heap.ArenaAllocator.init(c_alloc);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    // T3653: every workspace, the one on show first (`listOrder`).
    var windows: std.ArrayList(List.Window) = .empty;
    for (try listOrder(arena, app)) |window| {
        try windows.append(arena, try buildWindow(arena, app, window));
    }

    var exe_buf: [std.fs.max_path_bytes]u8 = undefined;
    const list: List = .{
        .windows = windows.items,
        .build = .{
            .version = build_identity.version,
            .commit = build_identity.commit,
            .mode = build_identity.mode,
            .runtime = build_identity.runtime,
            .exe = try arena.dupe(u8, selfExe(&exe_buf)),
            .exe_modified = "",
            .pid = std.c.getpid(),
        },
    };
    return try list.serializeResponse(c_alloc);
}

fn cstr(p: ?[*:0]const u8) []const u8 {
    return if (p) |s| std.mem.span(s) else "";
}

fn buildWindow(arena: Allocator, app: Context, window: *Window) Allocator.Error!List.Window {
    const tab_view = window.getTabView();
    const selected = tab_view.getSelectedPage();
    const n: usize = @intCast(@max(tab_view.getNPages(), 0));

    const tabs = try arena.alloc(List.Tab, n);
    for (tabs, 0..) |*t, i| {
        const page = tab_view.getNthPage(@intCast(i));
        const tab = gobject.ext.cast(Tab, page.getChild());
        const active: ?*Surface = if (tab) |tb| tb.getActiveSurface() else null;
        const splits: *const List.Node = if (tab) |tb| splits: {
            if (tb.getSplitTree().getTree()) |tree|
                break :splits try verbs.listSplitNode(Surface.Tree, arena, tree, .root, ListLeaves{ .active = active });
            break :splits try emptyNode(arena);
        } else try emptyNode(arena);
        t.* = .{
            .id = try std.fmt.allocPrint(arena, "{d}", .{i}),
            .title = try arena.dupe(u8, cstr(page.getTitle())),
            .index = @intCast(i),
            .selected = selected == page,
            .splits = splits,
        };
    }

    const name: ?[]const u8 = if (windowName(app, window)) |wn| try arena.dupe(u8, wn) else null;
    const remote = remoteLinkOf(window);
    return .{
        .id = try std.fmt.allocPrint(arena, "{d}", .{
            window.as(gtk.ApplicationWindow).getId(),
        }),
        // A parked workspace's title is its own, held (T3653).
        .title = try arena.dupe(u8, cstr(window.currentTitle())),
        .target = name,
        // Only the workspace on show, in single-window mode (T3653).
        .focused = windowActive(window),
        .tabs = tabs,
        // T3702: the window's pinned title is the user's (Mac
        // `windowTitleSetByUser`), so a script's `+rename` is refused.
        .title_set_by_user = window.titleSetByUser(),
        // T3597: a cross-machine window names its machine (T1557) and its
        // link's state (T609); a local window has neither field.
        .machine = if (remote) |l| List.machineField(try arena.dupe(u8, l.machine.displayName())) else null,
        // T3675: the reconnect ladder's state, not the raw transport's.
        .connection = if (remote) |l| l.listConnection() else null,
    };
}

fn emptyNode(arena: Allocator) Allocator.Error!*const List.Node {
    const node = try arena.create(List.Node);
    node.* = .{ .leaf = List.empty_terminal };
    return node;
}

/// The leaves of one tab's `+list` split tree, for the shared walk
/// (`verbs.listSplitNode`, T3375).
const ListLeaves = struct {
    active: ?*Surface,

    pub fn terminal(self: ListLeaves, arena: Allocator, surface: *Surface) Allocator.Error!List.Terminal {
        const id = try arena.dupe(u8, surface.paneId());
        const shell = surface.shellInfo();
        return .{
            .id = id,
            .title = try arena.dupe(u8, surface.getTitle() orelse ""),
            .working_directory = try arena.dupe(u8, surface.getPwd() orelse ""),
            .pid = shell.pid,
            .tty = try arena.dupe(u8, shell.tty),
            // An unnamed pane answers to its id, the Mac's fallback.
            .name = if (surface.ipcName()) |nm| try arena.dupe(u8, nm) else id,
            .focused = surface == self.active,
            // T3596: out of the layout, still in the tree (win32 T1827).
            .stashed = pane_stash.isStashed(surface),
            // T3567: minimized into a stacked row's strip (win32 T2103).
            .minimized = if (ext.getAncestor(SplitTree, surface.as(gtk.Widget))) |t| t.isMinimized(surface) else false,
            .exit_code = null,
            // T3411: a viewer leaf says so, with what it shows now (the Mac's
            // `type`/`url`; `+list` prints it as `view: <title>  <url>`).
            .pane_type = if (surface.isViewer()) "viewer" else "terminal",
            .url = if (surface.getViewer()) |v| try arena.dupe(u8, v.currentLocation()) else null,
            // T3339: the banner's source (absent with none) and the activity
            // state's token - for every terminal pane, never a viewer (Mac).
            .banner = if (surface.getPaneBanner()) |b| try arena.dupe(u8, b) else null,
            .state = if (surface.isViewer()) null else surface.getActivityState().token(),
            // T3382: the pane's tint, absent without one (additive, T67).
            .background_tint = if (surface.backgroundTint()) |tint| tint: {
                const buf = try arena.alloc(u8, 7);
                break :tint color_math.hexString(tint, buf[0..7]);
            } else null,
        };
    }
};

comptime {
    server.checkFrontend(@This());
}
