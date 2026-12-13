//! Undo for closing a pane, a tab or a window, on the desktop (T1825, T1874).
//!
//! Mac's close registers an undo for `undo-timeout` (default 5s); within it
//! Cmd+Z brings the pane back with its shell still running and its agent
//! session still bound, and only when the undo expires is the session ended.
//! This is the Windows half of that, built the same way: a close PARKS what it
//! closed instead of freeing it.
//!
//!   * A pane closed out of a split keeps one reference, its HWND is hidden,
//!     and `close_undo.Anchor` records where in the tree it sat.
//!   * A tab closed out of a window keeps its whole tree (and therefore every
//!     pane's reference), hidden, plus the tab's title, colour and identity.
//!   * A closed WINDOW (T1874) is kept whole: its HWND is hidden and it leaves
//!     `App.windows` - so `+list`, IPC targeting, the session layout and the
//!     sidebars all see it gone - while every tab, pane and session in it stays
//!     exactly as it was. Undo shows it again at the same frame. Its entry is
//!     owned by `shared_owner`, because the window it would be scoped to is
//!     the one that closed: any other window's undo reaches it, in recency
//!     order with that window's own closes. The last window is never parked -
//!     with nothing left on screen there is nowhere to press undo, and the app
//!     quits with it.
//!
//! Nothing below the pane can tell it was closed: its shell keeps running, its
//! ConPTY or agent session stays attached, and the agent keeps reporting it
//! as attached - which is why the chooser's "held by this viewer" filter
//! (T1791) has something to hide. When the entry expires it is FINALIZED: the
//! pane is marked CLOSE-on-free and the parked reference dropped, which is
//! exactly the teardown an immediate close used to run. A window going away
//! (closed, or the app quitting) finalizes the entries it owns first, while
//! the HWNDs they hide under still exist.
//!
//! The pure parts - the expiring stack and the re-insertion anchor - live in
//! `close_undo.zig` and are tested in every lane; this file is the glue that
//! needs a Window.

const CloseUndo = @This();

const std = @import("std");
const Allocator = std.mem.Allocator;

const App = @import("App.zig");
const Window = @import("Window.zig");
const PaneView = @import("PaneView.zig");
const SplitTree = @import("../../datastruct/split_tree.zig").SplitTree;
const close_undo = @import("close_undo.zig");
const IpcRegistry = @import("IpcRegistry.zig");
const LayoutUndo = @import("LayoutUndo.zig");
const MoveUndo = @import("MoveUndo.zig");
const PaneSidebar = @import("PaneSidebar.zig");
const msg_timer = @import("msg_timer.zig");
const pane_id = @import("../ipc/pane_id.zig");
const pane_stash = @import("pane_stash.zig");
const pane_stack_state = @import("pane_stack_state.zig");
const tab_color = @import("tab_color.zig");
const w32 = @import("win32.zig");

const log = std.log.scoped(.close_undo);

pub const TIMER_ID: usize = msg_timer.close_undo;

const Tree = SplitTree(PaneView);
const Anchor = close_undo.Anchor(PaneView);

/// A closed pane, tab or window - or a rearranged tab's previous layout
/// (T2234) - held for its undo.
pub const Parked = union(enum) {
    pane: ParkedPane,
    tab: ParkedTab,
    window: ParkedWindow,
    layout: LayoutUndo.Parked,
    /// A pane drag's trees as they were before it (T4317). Holds no pane.
    move: MoveUndo.Record,
};

const ParkedWindow = struct {
    /// Hidden, out of `App.windows`, otherwise untouched. A single-window-mode
    /// workspace (T3200, `Window.closed_workspace`) has no HWND at all: its
    /// panes wait under the park host, and an undo puts it back on show.
    window: *Window,
    /// Every IPC name that pointed at the window or one of its panes: the
    /// registry prunes them while the window is out of the live set, and an
    /// undo registers them again. Owned.
    names: []IpcRegistry.Saved,
};

/// The owner key of an entry no window scopes: a closed window's own close.
/// Never a real window's key (`owner` is a pointer).
const shared_owner: usize = 0;

const ParkedPane = struct {
    /// Holds ONE reference: the one the tree used to.
    pane: *PaneView,
    window: *Window,
    /// The tab it was closed out of, by identity: an index would name a
    /// different tab once any tab before it closed.
    tab_uuid: pane_id.Buf,
    anchor: Anchor,
    /// The IPC name it was registered under, if any, so `--target=<name>`
    /// works again after the undo. Owned.
    name: ?[]u8,
    /// Which panes of each stacked row were on show when it closed (T2126):
    /// the undo puts the row back exactly, strips and all. Owned.
    stack: ?pane_stack_state.Saved,
};

const ParkedTab = struct {
    /// Owns the tree, and with it a reference on every pane.
    tree: Tree,
    window: *Window,
    index: usize,
    active: *PaneView,
    uuid: pane_id.Buf,
    title: [256]u16,
    title_len: u16,
    title_pinned: bool,
    color: tab_color.TabColor,
    /// Its stacked rows' collapses, as `ParkedPane.stack`. Owned.
    stack: ?pane_stack_state.Saved,
};

/// What a redo closes again. By identity, never by pointer: the pane a redo
/// names may have been closed or moved since the undo brought it back.
pub const Reclose = union(enum) {
    pane: pane_id.Buf,
    tab: pane_id.Buf,
    /// The window by pointer AND its first tab's identity: the pointer alone
    /// could name a later window allocated at the same address.
    window: struct { ptr: usize, tab0: pane_id.Buf },
    /// The rearranged layout, by identity (T2234). Owns its shape: dropped
    /// through `dropRedo`, never just forgotten.
    layout: LayoutUndo.Redo,
    /// The trees the drag made, by identity (T4317). Owned.
    move: MoveUndo.Record,
};

app: *App,
undo_stack: close_undo.Stack(Parked) = .{},
redo_stack: close_undo.Stack(Reclose) = .{},

/// Non-zero while one user action is closing several things (Close Other
/// Tabs), so the undo brings them all back together.
group: u64 = 0,
next_group: u64 = 1,

/// The next `goneToken` (T4322). Never 0: 0 means "a live window".
next_gone: u64 = 1,

/// True while an undo or redo is itself closing or restoring: those must not
/// throw away the redo history the way a fresh close does.
replaying: bool = false,

/// True while a close is immediate by definition - Close All Windows, whose
/// last window can never be parked (T1874) - so nothing holds the pane and
/// its session ends now rather than when the undo would expire. (The pane
/// sidebar's trash mode was the other user until T2280 removed it.)
bypass: bool = false,

pub fn init(app: *App) CloseUndo {
    return .{ .app = app };
}

/// App teardown: every window has already finalized its own entries on its
/// way out; anything left is ended here rather than leaked.
pub fn deinit(self: *CloseUndo) void {
    self.finalizeParkedWindows();
    while (self.undo_stack.takeAny()) |item| self.finalize(item.payload);
    const alloc = self.app.core_app.alloc;
    self.undo_stack.deinit(alloc);
    for (self.redo_stack.items.items) |item| self.dropRedo(item.payload);
    self.redo_stack.deinit(alloc);
    self.* = undefined;
}

fn timeoutMs(self: *const CloseUndo) ?u64 {
    return close_undo.timeoutMs(self.app.config.@"undo-timeout".duration);
}

fn now() u64 {
    return w32.GetTickCount64();
}

fn owner(window: *const Window) usize {
    return @intFromPtr(window);
}

/// Start collecting the closes of ONE user action into one undo.
pub fn beginGroup(self: *CloseUndo) void {
    self.group = self.next_group;
    self.next_group +%= 1;
    if (self.next_group == 0) self.next_group = 1;
}

pub fn endGroup(self: *CloseUndo) void {
    self.group = 0;
}

/// Whether a close of `pane` should be parked at all. A pane whose shell has
/// already exited has nothing to bring back, and a window that is itself
/// going away cannot hold anything.
pub fn parkable(self: *const CloseUndo, window: *const Window) bool {
    if (self.timeoutMs() == null) return false;
    if (self.bypass) return false;
    if (window.closing) return false;
    return true;
}

fn exited(pane: *const PaneView) bool {
    const s = pane.surface() orelse return false;
    return s.core_surface_ready and s.core_surface.child_exited;
}

/// Park `pane`, about to be removed from tab `tab` at `handle`. Called BEFORE
/// the removal (the anchor is read from the tree it is still in). True means
/// the entry took a reference and the caller must NOT mark the pane's session
/// for CLOSE; false means undo does not apply and the close is the immediate
/// one it always was.
pub fn parkPane(
    self: *CloseUndo,
    window: *Window,
    tab: usize,
    handle: Tree.Node.Handle,
    pane: *PaneView,
) bool {
    if (!self.parkable(window) or exited(pane)) return false;
    const alloc = self.app.core_app.alloc;
    var anchor = (Anchor.capture(alloc, &window.tab_trees[tab], handle) catch return false) orelse return false;
    var stack = window.stackSaved();

    const name: ?[]u8 = if (self.app.ipcNameOf(.{ .pane = pane })) |n|
        alloc.dupe(u8, n) catch null
    else
        null;

    var uuid: pane_id.Buf = undefined;
    @memcpy(&uuid, window.tabUuid(tab)[0..pane_id.len]);
    _ = pane.ref(alloc) catch unreachable; // PaneView.ref cannot fail
    self.push(window, .{ .pane = .{
        .pane = pane,
        .window = window,
        .tab_uuid = uuid,
        .anchor = anchor,
        .name = name,
        .stack = stack,
    } }) catch {
        anchor.deinit(alloc);
        if (stack) |*st| st.deinit(alloc);
        if (name) |n| alloc.free(n);
        // Undo the extra reference without tearing anything down: the tree
        // still holds the pane at this point.
        pane.unref(alloc);
        return false;
    };
    log.info("parked closed pane for undo", .{});
    return true;
}

/// Park tab `idx` of `window`, whose slot the caller removes next. True means
/// the tree now belongs to the entry (the caller must not deinit it or mark
/// its sessions); false means close it as before. The last tab is never
/// parked: its window closes with it, and a window close finalizes.
pub fn parkTab(self: *CloseUndo, window: *Window, idx: usize) bool {
    if (!self.parkable(window) or window.tab_count <= 1) return false;
    const tree = window.tab_trees[idx];
    var any_live = false;
    {
        var it = tree.iterator();
        while (it.next()) |entry| {
            if (!exited(entry.view)) any_live = true;
        }
    }
    if (!any_live) return false;

    var parked: ParkedTab = .{
        .tree = tree,
        .window = window,
        .index = idx,
        .active = window.tab_active_pane[idx],
        .uuid = undefined,
        .title = window.tab_titles[idx],
        .title_len = window.tab_title_lens[idx],
        .title_pinned = window.tab_title_pinned[idx],
        .color = window.tab_colors[idx],
        .stack = window.stackSaved(),
    };
    @memcpy(&parked.uuid, window.tabUuid(idx)[0..pane_id.len]);
    self.push(window, .{ .tab = parked }) catch {
        if (parked.stack) |*st| st.deinit(self.app.core_app.alloc);
        return false;
    };
    hideTree(&parked.tree);
    log.info("parked closed tab for undo", .{});
    return true;
}

/// Park `window`, which the user just closed (T1874). True means it is now
/// hidden and out of `App.windows`, with every tab and session in it intact,
/// and the caller must NOT run the close; false means close it as before.
///
/// Refused - so the close is the immediate one it always was - when undo is
/// off, for the quick terminal, for a window already parked, when nothing in
/// it is still running, and for the last window: with no other window on
/// screen there is nowhere to press undo, and the app is about to quit.
pub fn parkWindow(self: *CloseUndo, window: *Window) bool {
    if (!self.parkable(window)) return false;
    if (window.is_quick_terminal or window.parked_for_undo) return false;
    const hwnd = window.hwnd orelse return false;
    if (!self.app.hasWindow(window)) return false;
    const others = for (self.app.windows.items) |w| {
        if (w != window and !w.closing) break true;
    } else false;
    if (!others) return false;
    var any_live = false;
    for (window.tab_trees[0..window.tab_count]) |*tree| {
        var it = tree.iterator();
        while (it.next()) |entry| {
            if (!exited(entry.view)) any_live = true;
        }
    }
    if (!any_live) return false;

    const alloc = self.app.core_app.alloc;
    const names = self.app.ipc_registry.save(alloc, window, ownsTarget) catch return false;
    self.pushOwned(shared_owner, .{ .window = .{ .window = window, .names = names } }) catch {
        IpcRegistry.freeSaved(alloc, names);
        return false;
    };

    // Anything modal on it goes first, while the HWND that owns it is still
    // up (one teardown for every close path, T3012).
    window.dismissDialogs();
    window.cancelTabRename();

    // `closing` is the window's own "I am gone" flag - input is dropped and no
    // layout is maintained while it is up, which is exactly right for a
    // window nobody can see. An undo lowers it again.
    window.parked_for_undo = true;
    window.closing = true;
    window.setActiveTabVisible(false);
    // Hiding the window does not hide the popups its panes own (T2012).
    for (window.tab_trees[0..window.tab_count]) |*tree| {
        var it = tree.iterator();
        while (it.next()) |entry| entry.view.hideOverlays();
    }
    _ = w32.ShowWindow(hwnd, w32.SW_HIDE);
    self.removeFromApp(window);
    log.info("parked closed window for undo", .{});
    return true;
}

/// The close of `window` as the user made it: a single-window-mode workspace
/// parks as a workspace (`parkWorkspace`), anything else as a window
/// (`parkWindow`). Same contract as both: true means it is parked and the
/// caller must NOT run the close.
pub fn parkWindowOrWorkspace(self: *CloseUndo, window: *Window) bool {
    if (self.app.workspaces.manages(window)) return self.parkWorkspace(window);
    return self.parkWindow(window);
}

/// Park a single-window-mode workspace the user just closed (T3200; Mac
/// window-modes.md "Undo of a close brings the workspace back on show").
/// The shared window is never hidden: the close first runs exactly as an
/// immediate one would (`App.closeWorkspace` - the one on show hands the
/// window to the workspace shown before it; a parked one closes in place),
/// and the controller then waits with no window, its panes hidden under the
/// park host and every session in them still running, out of the
/// workspaces and `App.windows` alike. Undo admits it again and puts it on
/// show; the expiry runs the rest of the close.
///
/// Refused - the close is the immediate one - on the same terms as
/// `parkWindow`: undo off, nothing still running, and the LAST workspace,
/// whose close closes the window and leaves nowhere to press undo.
pub fn parkWorkspace(self: *CloseUndo, window: *Window) bool {
    if (!self.parkable(window)) return false;
    if (window.is_quick_terminal or window.parked_for_undo) return false;
    if (!self.app.hasWindow(window)) return false;
    if (self.app.workspaces.count() < 2) return false;
    if (!anyLive(window)) return false;

    const alloc = self.app.core_app.alloc;
    const names = self.app.ipc_registry.save(alloc, window, ownsTarget) catch return false;
    self.pushOwned(shared_owner, .{ .window = .{ .window = window, .names = names } }) catch {
        IpcRegistry.freeSaved(alloc, names);
        return false;
    };

    window.dismissDialogs();
    window.cancelTabRename();

    // The window goes on to the next workspace now, as on any close; this
    // controller is left with none. A refusal here (no park host) leaves it
    // holding the window, which the close below then cannot hide - so the
    // park is backed out and the close runs as an immediate one.
    switch (self.app.closeWorkspace(window)) {
        .in_place => {},
        .as_window => {
            if (self.undo_stack.takeMatching(window, isWindowEntry)) |item|
                IpcRegistry.freeSaved(alloc, item.payload.window.names);
            self.arm();
            return false;
        },
    }
    if (window.hwnd != null) {
        // `closeWorkspace` could not take the window off it (no park host):
        // the workspace has already left the host, so it closes for real.
        if (self.undo_stack.takeMatching(window, isWindowEntry)) |item|
            IpcRegistry.freeSaved(alloc, item.payload.window.names);
        self.arm();
        return false;
    }

    window.parked_for_undo = true;
    window.closed_workspace = true;
    window.closing = true;
    // Its panes are already hidden under the park host: surrendering the
    // window hid them, and a workspace parked all along never showed them
    // (T3192 holds a parked workspace's new panes from their first frame).
    self.removeFromApp(window);
    log.info("parked closed workspace for undo name={s}", .{window.ipc_name orelse "?"});
    return true;
}

fn isWindowEntry(target: *Window, p: *const Parked) bool {
    return switch (p.*) {
        .window => |w| w.window == target,
        else => false,
    };
}

fn anyLive(window: *Window) bool {
    for (window.tab_trees[0..window.tab_count]) |*tree| {
        var it = tree.iterator();
        while (it.next()) |entry| {
            if (!exited(entry.view)) return true;
        }
    }
    return false;
}

/// How many closed workspaces are waiting out their undo (T3200) - the
/// `workspaces` seam's `closed_for_undo`.
pub fn closedWorkspaceCount(self: *const CloseUndo) usize {
    var n: usize = 0;
    for (self.undo_stack.items.items) |it| switch (it.payload) {
        .window => |w| if (w.window.closed_workspace) {
            n += 1;
        },
        else => {},
    };
    return n;
}

/// A closed workspace's last shell exited while it waited (T3200): there is
/// nothing left to bring back, so its undo runs out on the next timer turn -
/// never from inside the tree edit that emptied it.
pub fn expireParkedWindow(self: *CloseUndo, window: *Window) void {
    for (self.undo_stack.items.items) |*it| switch (it.payload) {
        .window => |w| if (w.window == window) {
            it.deadline = 0;
        },
        else => {},
    };
    self.arm();
}

/// Whether an IPC registration points at `window` or at a pane inside it.
fn ownsTarget(window: *Window, target: IpcRegistry.Target) bool {
    return switch (target) {
        .window => |w| w == window,
        .pane => |p| window.findTabIndex(p) != null,
    };
}

/// Take a parked window off every live list, as its WM_DESTROY would.
fn removeFromApp(self: *CloseUndo, window: *Window) void {
    const app = self.app;
    for (app.windows.items, 0..) |w, i| {
        if (w == window) {
            _ = app.windows.orderedRemove(i);
            break;
        }
    }
    PaneSidebar.refreshScopes(app.windows.items, null);
    if (app.restore_placeholder_window == window) app.restore_placeholder_window = null;
    app.markLayoutDirty();
}

/// Hold a rearranged tab's previous layout for its undo (`LayoutUndo.apply`,
/// which checked `parkable`). On failure nothing was taken over.
pub fn parkLayout(self: *CloseUndo, window: *Window, parked: LayoutUndo.Parked) Allocator.Error!void {
    return self.push(window, .{ .layout = parked });
}

/// Hold a pane drag's previous trees for its undo (`MoveUndo.commit`, which
/// checked `parkable`), under `key` (`MoveUndo.Record.ownerKey`: the window
/// it happened in, or the shared key for one across windows - T4321). On
/// failure nothing was taken over.
pub fn parkMove(self: *CloseUndo, key: usize, rec: MoveUndo.Record) Allocator.Error!void {
    return self.pushOwned(key, .{ .move = rec });
}

/// The key no window owns, which every window's undo reaches.
pub fn sharedOwner(_: *const CloseUndo) usize {
    return shared_owner;
}

/// The token `window` goes by once a pane move has emptied it (T4322): the
/// same one every time it is asked, so the record that emptied it and every
/// record `finalizeWindow` rewrites when it closes agree on which window
/// they mean. Asking is what marks the window as emptied by a move.
pub fn goneToken(self: *CloseUndo, window: *Window) u64 {
    if (window.move_undo_gone == 0) {
        window.move_undo_gone = self.next_gone;
        self.next_gone +%= 1;
        if (self.next_gone == 0) self.next_gone = 1;
    }
    return window.move_undo_gone;
}

/// An undo opened `window` in place of the gone window `gone` (T4322): every
/// pane-move record still naming the token names the window now, so the next
/// undo reaches the moves made in it before it closed.
pub fn windowBack(self: *CloseUndo, gone: u64, window: *Window) void {
    const from: close_undo.Where(MoveUndo.Side) = .{ .window = null, .gone = gone };
    const to: close_undo.Where(MoveUndo.Side) = .{ .window = window, .gone = 0 };
    for (self.undo_stack.items.items) |*it| switch (it.payload) {
        .move => |*m| _ = close_undo.retarget(MoveUndo.Side, m.sides[0..m.n], from, to),
        else => {},
    };
    for (self.redo_stack.items.items) |*it| switch (it.payload) {
        .move => |*m| _ = close_undo.retarget(MoveUndo.Side, m.sides[0..m.n], from, to),
        else => {},
    };
}

fn push(self: *CloseUndo, window: *Window, payload: Parked) Allocator.Error!void {
    return self.pushOwned(owner(window), payload);
}

fn pushOwned(self: *CloseUndo, key: usize, payload: Parked) Allocator.Error!void {
    const ms = self.timeoutMs() orelse unreachable; // parkable() checked
    try self.undo_stack.push(self.app.core_app.alloc, .{
        .payload = payload,
        .owner = key,
        .deadline = now() +| ms,
        .group = self.group,
    });
    // A fresh close is a new branch of history: what was undone before it can
    // no longer be redone (every undo manager, Mac's included).
    if (!self.replaying) {
        for (self.redo_stack.items.items) |item| self.dropRedo(item.payload);
        self.redo_stack.items.clearRetainingCapacity();
    }
    self.arm();
}

/// Hide a parked pane. Its renderer parks, its HWND leaves the screen, and
/// nothing else about it changes.
pub fn hidePane(pane: *PaneView) void {
    pane.setVisible(false);
    if (pane.hwnd()) |h| _ = w32.ShowWindow(h, w32.SW_HIDE);
    // Its banner, dim wash, bell frame, badges and scrollbar are popups the
    // pane OWNS, and hiding an owner leaves its owned windows up: they stood
    // over the neighbour for the whole undo window (T2012).
    pane.hideOverlays();
}

fn hideTree(tree: *const Tree) void {
    var it = tree.iterator();
    while (it.next()) |entry| hidePane(entry.view);
}

/// Bring back the most recent close in `window` (or, with no window, the most
/// recent close anywhere). False when there is nothing to undo.
pub fn undo(self: *CloseUndo, window: ?*Window) bool {
    // A window's undo also reaches a closed window's entry (shared_owner).
    const first = if (window) |w|
        self.undo_stack.popForEither(owner(w), shared_owner) orelse return false
    else blk: {
        const top = self.undo_stack.topOwner() orelse return false;
        break :blk self.undo_stack.popFor(top) orelse return false;
    };
    const key = first.owner;
    self.replaying = true;
    defer self.replaying = false;

    const redo_group: u64 = if (first.group != 0) self.takeGroupId() else 0;
    var item = first;
    while (true) {
        if (self.restore(item.payload)) |again| {
            self.redo_stack.push(self.app.core_app.alloc, .{
                .payload = again,
                .owner = key,
                .deadline = now() +| (self.timeoutMs() orelse 0),
                .group = redo_group,
            }) catch {};
        }
        item = self.undo_stack.popGroupFor(key, first.group) orelse break;
    }
    self.arm();
    return true;
}

/// Close again what the last undo in `window` brought back.
pub fn redo(self: *CloseUndo, window: ?*Window) bool {
    const first = if (window) |w|
        self.redo_stack.popForEither(owner(w), shared_owner) orelse return false
    else blk: {
        const top = self.redo_stack.topOwner() orelse return false;
        break :blk self.redo_stack.popFor(top) orelse return false;
    };
    const key = first.owner;
    self.replaying = true;
    defer self.replaying = false;

    if (first.group != 0) self.beginGroup();
    defer if (first.group != 0) self.endGroup();
    var item = first;
    while (true) {
        self.closeAgain(key, item.payload);
        item = self.redo_stack.popGroupFor(key, first.group) orelse break;
    }
    self.arm();
    return true;
}

fn takeGroupId(self: *CloseUndo) u64 {
    const g = self.next_group;
    self.next_group +%= 1;
    if (self.next_group == 0) self.next_group = 1;
    return g;
}

pub fn canUndo(self: *const CloseUndo, window: *const Window) bool {
    return self.undo_stack.hasFor(owner(window)) or self.undo_stack.hasFor(shared_owner);
}

pub fn canRedo(self: *const CloseUndo, window: *const Window) bool {
    return self.redo_stack.hasFor(owner(window)) or self.redo_stack.hasFor(shared_owner);
}

fn findWindow(self: *CloseUndo, key: usize) ?*Window {
    for (self.app.windows.items) |w| if (owner(w) == key) return w;
    return null;
}

fn closeAgain(self: *CloseUndo, key: usize, what: Reclose) void {
    // A redo moves the pane again: what it replaces is the next undo. It
    // names its own windows, so it needs none from `key` (T4321: the shared
    // key names no window).
    if (what == .move) {
        if (MoveUndo.apply(self.app, what.move)) |again| {
            self.parkMove(again.ownerKey(shared_owner), again) catch {
                var a = again;
                a.deinit(self.app.core_app.alloc);
            };
        }
        return;
    }
    if (what == .window) {
        const w = self.findWindow(what.window.ptr) orelse return;
        if (w.tab_count == 0 or !pane_id.eql(w.tabUuid(0), &what.window.tab0)) return;
        // No confirmation: a redo repeats a close the user already made.
        w.close();
        return;
    }
    const window = self.findWindow(key) orelse {
        self.dropRedo(what);
        return;
    };
    switch (what) {
        .pane => |id| {
            for (0..window.tab_count) |t| {
                var it = window.tab_trees[t].iterator();
                while (it.next()) |entry| {
                    if (pane_id.eql(entry.view.paneId(), &id)) {
                        window.closeSplitPane(entry.view);
                        return;
                    }
                }
            }
        },
        .tab => |uuid| {
            for (0..window.tab_count) |t| {
                if (pane_id.eql(window.tabUuid(t), &uuid)) {
                    window.closeTab(window.tab_active_pane[t]);
                    return;
                }
            }
        },
        .layout => |r| LayoutUndo.reapply(self.app, window, r),
        .move, .window => unreachable, // handled above
    }
}

/// Let go of a redo nobody will run: what it owns is freed.
fn dropRedo(self: *CloseUndo, what: Reclose) void {
    switch (what) {
        .layout => |r| {
            var shape = r.after;
            shape.deinit(self.app.core_app.alloc);
        },
        .move => |r| {
            var rec = r;
            rec.deinit(self.app.core_app.alloc);
        },
        .pane, .tab, .window => {},
    }
}

/// Put a parked close back. Returns what a redo would close again, or null
/// when it could not be restored - in which case it has been finalized
/// instead, so a failed undo never strands a hidden live pane.
fn restore(self: *CloseUndo, parked: Parked) ?Reclose {
    switch (parked) {
        .pane => |p| return self.restorePane(p),
        .tab => |t| return self.restoreTab(t),
        .window => |w| return self.restoreWindow(w),
        .layout => |l| return if (LayoutUndo.restore(self.app, l)) |r| .{ .layout = r } else null,
        .move => |m| return if (MoveUndo.apply(self.app, m)) |r| .{ .move = r } else null,
    }
}

/// Undo of a single-window-mode workspace close (T3200): it joins the
/// workspaces again and goes on show in the shared window - the one on show
/// hands it over, exactly as a switch does. With nothing on show any more
/// (the rest closed while it waited) it loads a window of its own.
fn restoreWorkspace(self: *CloseUndo, parked: ParkedWindow) ?Reclose {
    const app = self.app;
    const alloc = app.core_app.alloc;
    const window = parked.window;
    defer IpcRegistry.freeSaved(alloc, parked.names);

    app.windows.append(alloc, window) catch |err| {
        log.warn("undo: workspace restore failed: {}", .{err});
        window.parked_for_undo = false;
        window.closeNow();
        return null;
    };
    app.armVisibilityPoll(); // T2991: it may be the only window on view
    app.workspaces.admit(alloc, window, true) catch |err| {
        log.warn("undo: workspace restore failed: {}", .{err});
        _ = app.windows.pop();
        window.parked_for_undo = false;
        window.closeNow();
        return null;
    };
    window.parked_for_undo = false;
    window.closed_workspace = false;
    window.closing = false;
    for (parked.names) |n| app.ipcRegister(n.name, n.target) catch {};

    const shown = app.showWorkspace(window);
    if (!shown and window.hwnd == null) {
        // Nothing had the window to hand over.
        window.promoteToOwnWindow() catch |err| log.warn("undo: workspace promotion failed: {}", .{err});
        app.workspaces.didLoadWindow(window);
    }
    PaneSidebar.refreshScopes(app.windows.items, null);
    app.refreshWindowActivity();
    app.stopQuitTimer();
    app.markLayoutDirty();
    log.info("undo: workspace restored on show name={s} hwnd={}", .{ window.ipc_name orelse "?", window.hwnd != null });

    if (window.tab_count == 0) return null;
    var again: Reclose = .{ .window = .{ .ptr = owner(window), .tab0 = undefined } };
    @memcpy(&again.window.tab0, window.tabUuid(0)[0..pane_id.len]);
    return again;
}

fn restoreWindow(self: *CloseUndo, parked: ParkedWindow) ?Reclose {
    if (parked.window.closed_workspace) return self.restoreWorkspace(parked);
    const app = self.app;
    const alloc = app.core_app.alloc;
    const window = parked.window;
    defer IpcRegistry.freeSaved(alloc, parked.names);

    const hwnd = window.hwnd orelse return null;
    app.windows.append(alloc, window) catch |err| {
        log.warn("undo: window restore failed: {}", .{err});
        window.parked_for_undo = false;
        window.closeNow();
        return null;
    };
    app.armVisibilityPoll(); // T2991: it may be the only window on view
    window.parked_for_undo = false;
    window.closing = false;
    for (parked.names) |n| app.ipcRegister(n.name, n.target) catch {};
    PaneSidebar.refreshScopes(app.windows.items, null);

    // Back where it was: SW_HIDE kept the frame and the maximized state, so
    // showing it is the whole restore. A window closed while minimized comes
    // back restored - undo is asking to see it.
    _ = w32.ShowWindow(hwnd, if (w32.IsIconic(hwnd) != 0) w32.SW_RESTORE else w32.SW_SHOW);
    _ = w32.SetForegroundWindow(hwnd);
    // Shown again: re-ask whether anybody can see it (T2914) - the layout
    // below holds a hidden window's panes, and the poll last saw it parked.
    window.refreshOcclusion();
    window.layoutSplits();
    window.invalidateTabBar();
    if (window.tab_count > 0) {
        if (window.tab_active_pane[window.active_tab].hwnd()) |h| App.deferSetFocus(h);
    }
    app.stopQuitTimer();
    app.markLayoutDirty();
    log.info("undo: window restored with {} tab(s)", .{window.tab_count});

    if (window.tab_count == 0) return null;
    var again: Reclose = .{ .window = .{ .ptr = owner(window), .tab0 = undefined } };
    @memcpy(&again.window.tab0, window.tabUuid(0)[0..pane_id.len]);
    return again;
}

fn restorePane(self: *CloseUndo, parked: ParkedPane) ?Reclose {
    var p = parked;
    const alloc = self.app.core_app.alloc;
    const window = p.window;
    const pane = p.pane;
    defer {
        p.anchor.deinit(alloc);
        if (p.name) |n| alloc.free(n);
        if (p.stack) |*st| st.deinit(alloc);
    }

    var again: Reclose = .{ .pane = undefined };
    @memcpy(&again.pane, pane.paneId()[0..pane_id.len]);

    const tab: ?usize = for (0..window.tab_count) |t| {
        if (pane_id.eql(window.tabUuid(t), &p.tab_uuid)) break t;
    } else null;

    if (tab) |t| {
        const tree = &window.tab_trees[t];
        const place = (p.anchor.locate(alloc, tree) catch null) orelse placement: {
            // Every neighbour it had is gone; it goes back beside whatever is
            // focused in that tab, on the side it was closed from.
            const h = window.findHandle(t, window.tab_active_pane[t]) orelse break :placement null;
            break :placement Anchor.Placement{ .at = h, .exact = false };
        };
        if (place) |pl| {
            if (p.anchor.restore(alloc, tree, pl.at, pane)) |new_tree| {
                var old = window.tab_trees[t];
                window.tab_trees[t] = new_tree;
                old.deinit();
                pane.unref(alloc); // the tree holds it now
                if (p.stack) |*st| window.restoreStackRows(t, st);
                // A pane that comes back as a strip stays one: focusing it
                // would bring it out, and the row is meant to be exactly as
                // it was. The caret stays where it is.
                const strip = window.isStackMinimized(t, pane);
                if (!strip) window.tab_active_pane[t] = pane;
                if (t != window.active_tab) {
                    window.selectTabIndex(t);
                } else {
                    window.heroOnTreeChanged(t);
                    window.layoutSplits();
                    if (!strip) if (pane.hwnd()) |h| App.deferSetFocus(h);
                }
                self.app.markLayoutDirty();
                self.reregister(pane, p.name);
                log.info("undo: pane restored (exact={})", .{pl.exact});
                return again;
            } else |err| log.warn("undo: pane restore failed: {}", .{err});
        }
    } else {
        // The tab it came from has closed since: it comes back as a tab.
        if (Tree.init(alloc, pane)) |tree| {
            window.insertPaneAsTab(pane, tree);
            pane.unref(alloc);
            self.reregister(pane, p.name);
            log.info("undo: pane restored as a new tab", .{});
            return again;
        } else |err| log.warn("undo: pane restore failed: {}", .{err});
    }

    pane.setSessionCloseIntent(true);
    pane.unref(alloc);
    return null;
}

fn restoreTab(self: *CloseUndo, parked: ParkedTab) ?Reclose {
    var stack = parked.stack;
    defer if (stack) |*st| st.deinit(self.app.core_app.alloc);
    const window = parked.window;
    const pos = @min(parked.index, window.tab_count);
    window.insertPaneAsTabAt(parked.active, parked.tree, pos);
    if (stack) |*st| {
        window.restoreStackRows(pos, st);
        window.layoutSplits();
    }
    window.adoptTabUuid(pos, &parked.uuid);
    window.tab_colors[pos] = parked.color;
    if (parked.title_pinned) {
        window.tab_titles[pos] = parked.title;
        window.tab_title_lens[pos] = parked.title_len;
        window.tab_title_pinned[pos] = true;
    }
    window.refreshTabTitle(pos);
    window.invalidateTabBar();
    log.info("undo: tab restored at index {}", .{pos});
    return .{ .tab = parked.uuid };
}

fn reregister(self: *CloseUndo, pane: *PaneView, name: ?[]u8) void {
    const n = name orelse return;
    self.app.ipcRegister(n, .{ .pane = pane }) catch {};
}

/// End a parked close for good: the teardown an immediate close would have
/// run, CLOSE intent and all.
fn finalize(self: *CloseUndo, parked: Parked) void {
    const alloc = self.app.core_app.alloc;
    switch (parked) {
        .pane => |p| {
            var pp = p;
            pp.anchor.deinit(alloc);
            if (pp.name) |n| alloc.free(n);
            if (pp.stack) |*st| st.deinit(alloc);
            pp.pane.setSessionCloseIntent(true);
            pp.pane.unref(alloc);
        },
        .tab => |t| {
            var stack = t.stack;
            if (stack) |*st| st.deinit(alloc);
            var tree = t.tree;
            var it = tree.iterator();
            while (it.next()) |entry| entry.view.setSessionCloseIntent(true);
            tree.deinit();
        },
        .window => |w| {
            IpcRegistry.freeSaved(alloc, w.names);
            // The close the user asked for, run now: every session ends and
            // the HWND is destroyed (whose WM_DESTROY frees the window).
            w.window.parked_for_undo = false;
            w.window.closeNow();
        },
        .layout => |l| LayoutUndo.finalize(self.app, l),
        .move => |m| {
            var rec = m;
            rec.deinit(alloc);
        },
    }
}

/// App teardown: every parked window is closed for real while `App.windows`
/// and the agent link still exist (its WM_DESTROY reads both). Called before
/// the live windows are torn down.
pub fn finalizeParkedWindows(self: *CloseUndo) void {
    const pred = struct {
        fn f(_: void, p: *const Parked) bool {
            return p.* == .window;
        }
    }.f;
    while (self.undo_stack.takeMatching({}, pred)) |item| self.finalize(item.payload);
}

/// A parked window is being closed for real by something other than its
/// expiry (its last shell exited while it waited): drop its entry without
/// running the close, which the caller is already doing.
pub fn forgetParkedWindow(self: *CloseUndo, window: *Window) void {
    const pred = struct {
        fn f(target: *Window, p: *const Parked) bool {
            return switch (p.*) {
                .window => |w| w.window == target,
                else => false,
            };
        }
    }.f;
    if (self.undo_stack.takeMatching(window, pred)) |item| {
        IpcRegistry.freeSaved(self.app.core_app.alloc, item.payload.window.names);
    }
    window.parked_for_undo = false;
    self.arm();
}

/// The expiry timer fired: finalize everything whose undo ran out.
pub fn onTimer(self: *CloseUndo) void {
    const t = now();
    var ended: usize = 0;
    while (self.undo_stack.takeExpired(t)) |item| {
        self.finalize(item.payload);
        ended += 1;
    }
    while (self.redo_stack.takeExpired(t)) |item| self.dropRedo(item.payload);
    if (ended > 0) log.info("undo expired: {} close(s) finalized", .{ended});
    self.arm();
}

/// `window` is going away (closed, or the app is quitting). Its parked panes
/// are children of its HWND, so they are finalized now, before that HWND and
/// the GL contexts under it are destroyed.
pub fn finalizeWindow(self: *CloseUndo, window: *Window) void {
    const key = owner(window);
    // A window a pane move emptied (T4322): its pane-move records are not
    // ended with it. The undo of that move opens a window in its place, and
    // `windowBack` hands them to it - so they name its token for now, and
    // belong to no window (the key `owner(window)` dies with it, and a later
    // window could be given the same address).
    if (window.move_undo_gone != 0) {
        const from: close_undo.Where(MoveUndo.Side) = .{ .window = window, .gone = 0 };
        const to: close_undo.Where(MoveUndo.Side) = .{ .window = null, .gone = window.move_undo_gone };
        var kept: usize = 0;
        for (self.undo_stack.items.items) |*it| switch (it.payload) {
            .move => |*m| {
                if (close_undo.retarget(MoveUndo.Side, m.sides[0..m.n], from, to)) kept += 1;
                if (it.owner == key) it.owner = shared_owner;
            },
            else => {},
        };
        for (self.redo_stack.items.items) |*it| switch (it.payload) {
            .move => |*m| {
                _ = close_undo.retarget(MoveUndo.Side, m.sides[0..m.n], from, to);
                if (it.owner == key) it.owner = shared_owner;
            },
            else => {},
        };
        if (kept > 0) log.info("window emptied by a pane move closed: {} move undo(s) kept for its return", .{kept});
    }
    while (self.undo_stack.takeOwnedBy(key)) |item| self.finalize(item.payload);
    while (self.redo_stack.takeOwnedBy(key)) |item| self.dropRedo(item.payload);
    // A move across windows (T4321) is shared, and names this one: with the
    // window gone it could put nothing back where it was.
    const undo_pred = struct {
        fn f(w: *Window, p: *const Parked) bool {
            return p.* == .move and p.move.references(w);
        }
    }.f;
    const redo_pred = struct {
        fn f(w: *Window, p: *const Reclose) bool {
            return p.* == .move and p.move.references(w);
        }
    }.f;
    while (self.undo_stack.takeMatching(window, undo_pred)) |item| self.finalize(item.payload);
    while (self.redo_stack.takeMatching(window, redo_pred)) |item| self.dropRedo(item.payload);
    self.arm();
}

/// Take back a `parkPane` whose close then failed: the pane never left its
/// tree, so the entry lets go of its reference WITHOUT marking the session.
pub fn cancelPark(self: *CloseUndo, pane: *PaneView) void {
    const pred = struct {
        fn f(target: *PaneView, p: *const Parked) bool {
            return switch (p.*) {
                .pane => |pp| pp.pane == target,
                .tab, .window, .layout, .move => false,
            };
        }
    }.f;
    const item = self.undo_stack.takeMatching(pane, pred) orelse return;
    const alloc = self.app.core_app.alloc;
    var pp = item.payload.pane;
    pp.anchor.deinit(alloc);
    if (pp.name) |n| alloc.free(n);
    if (pp.stack) |*st| st.deinit(alloc);
    pp.pane.unref(alloc);
    self.arm();
}

/// A parked pane's shell exited while it waited for its undo (its surface
/// asked to close, and found no tree to close out of). The entry holding it
/// lets go now: nothing is left to bring back. True when one did.
pub fn paneGone(self: *CloseUndo, pane: *PaneView) bool {
    const pred = struct {
        fn f(target: *PaneView, p: *const Parked) bool {
            return switch (p.*) {
                .pane => |pp| pp.pane == target,
                .tab, .window, .layout, .move => false,
            };
        }
    }.f;
    if (self.undo_stack.takeMatching(pane, pred)) |item| {
        self.finalize(item.payload);
        self.arm();
        return true;
    }

    // In a parked tab: take it out of that tab's tree; an emptied tab goes.
    // Left out by a rearrange (T2234): its layout entry lets it go.
    const alloc = self.app.core_app.alloc;
    for (self.undo_stack.items.items, 0..) |*item, i| {
        switch (item.payload) {
            .pane, .window, .move => {},
            .layout => |*l| if (LayoutUndo.paneGone(self.app, l, pane)) return true,
            .tab => |*t| {
                var it = t.tree.iterator();
                const handle = while (it.next()) |entry| {
                    if (entry.view == pane) break entry.handle;
                } else continue;
                pane.setSessionCloseIntent(true);
                if (handle == .root) {
                    const gone = self.undo_stack.items.orderedRemove(i);
                    self.finalize(gone.payload);
                } else if (t.tree.remove(alloc, handle)) |smaller| {
                    var old = t.tree;
                    t.tree = smaller;
                    // The top-left pane on screen inherits it, not the
                    // first in storage order (T1371); a tab left with only
                    // stashed panes still names one of its own.
                    if (t.active == pane) {
                        var leaves = t.tree.leafIterator();
                        const top_left = leaves.next();
                        if (pane_stash.keepOrFirstVisible(t.tree, null) orelse
                            (if (top_left) |e| e.view else null)) |v| t.active = v;
                    }
                    old.deinit();
                } else |_| {
                    const gone = self.undo_stack.items.orderedRemove(i);
                    self.finalize(gone.payload);
                }
                self.arm();
                return true;
            },
        }
    }
    return false;
}

/// (Re-)arm the expiry timer for the soonest deadline on either stack, or
/// stop it when both are empty.
fn arm(self: *CloseUndo) void {
    const hwnd = self.app.msg_hwnd orelse return;
    const a = self.undo_stack.nextDeadline();
    const b = self.redo_stack.nextDeadline();
    const next: ?u64 = if (a) |x| (if (b) |y| @min(x, y) else x) else b;
    if (next) |d| {
        _ = w32.SetTimer(hwnd, TIMER_ID, close_undo.timerDelay(d, now()), null);
    } else {
        _ = w32.KillTimer(hwnd, TIMER_ID);
    }
}
