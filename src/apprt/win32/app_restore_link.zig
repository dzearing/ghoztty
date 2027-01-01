//! The link a restore pass builds on, and keeping it true (T4670).
//!
//! A pass picks its connection to the local agent and reads the roster once,
//! then answers queued IPC before each window (T188). A request answered there
//! can replace the agent under it: `LocalAgent.sharedConnection` finds the old
//! process dead and recovers on the spot (T1473). The old connection is then
//! retired and the old roster describes an agent that is gone, so every window
//! still to come would be refused (`StaleLocalAgentConnection`, T4667) and left
//! for the next launch.
//!
//! So the pass asks `RestoreLink.ensure` after each yield, before it decides
//! anything about the next window. An unchanged link costs a pointer compare; a
//! replaced one is probed afresh; with none to be had the window is carried and
//! the deferred pass (T976) finishes it when an agent is back.

const std = @import("std");
const App = @import("App.zig");
const session_layout = @import("session_layout.zig");
const remote_connection = @import("../../remote/connection.zig");

const Allocator = std.mem.Allocator;
const AttachProbe = App.AttachProbe;
const Connection = remote_connection.Connection;
const log = App.log;

/// What a yield did to the link.
pub const Change = enum {
    /// Still the link the roster was read on, or a launch that never had one.
    /// A link that is down but still the app's own counts: recovery owns it,
    /// and rebuilds the panes riding it (T4667).
    same,
    /// Another connection took its place: read a fresh roster on it.
    replaced,
    /// It is gone and nothing usable has replaced it.
    gone,
};

/// `probed` is the link the roster came from, `usable` what a new pane would be
/// handed now, `shared` the app's own link after asking for that, and `alive`
/// whether the process at the other end of `shared` still runs.
pub fn change(probed: ?*Connection, usable: ?*Connection, shared: ?*Connection, alive: bool) Change {
    const was = probed orelse return .same;
    if (usable) |now| return if (now == was) .same else .replaced;
    return if (shared == was and alive) .same else .gone;
}

/// What a pass that lost its link leaves for the one that finishes it.
pub const Unfinished = struct {
    /// The last pass left windows behind for want of a link.
    waiting: bool = false,
    /// Sessions another instance was showing (owned keys). A successor's roster
    /// lists them as free until that instance is back for them, and a later
    /// pass has no roster of its own from before to know better.
    held: std.StringHashMapUnmanaged(void) = .empty,

    pub fn note(self: *Unfinished, gpa: Allocator, probe: *const AttachProbe) void {
        self.waiting = true;
        const held = probe.heldSet() orelse return;
        var it = held.keyIterator();
        while (it.next()) |id| {
            if (self.held.contains(id.*)) continue;
            const own = gpa.dupe(u8, id.*) catch continue;
            self.held.put(gpa, own, {}) catch gpa.free(own);
        }
    }

    pub fn apply(self: *const Unfinished, probe: *AttachProbe) void {
        var it = self.held.keyIterator();
        while (it.next()) |id| probe.withhold(id.*);
    }

    pub fn deinit(self: *Unfinished, gpa: Allocator) void {
        var it = self.held.keyIterator();
        while (it.next()) |id| gpa.free(id.*);
        self.held.deinit(gpa);
        self.* = .{};
    }
};

pub const RestoreLink = struct {
    conn: ?*Connection,
    probe: AttachProbe,
    /// The last `ensure` found no link to build a terminal on.
    missing: bool = false,
    /// A window was left behind for want of a link at some point in the pass,
    /// so the pass is unfinished whatever the link looks like at its end.
    left_any: bool = false,
    /// A replacement whose roster did not land. Not asked again in this pass:
    /// each try can block for the whole probe timeout.
    unanswered: ?*Connection = null,

    /// Bring the link up to date after an IPC yield. Call it with no further
    /// yield before the build it is for. GUI thread.
    pub fn ensure(self: *RestoreLink, app: *App) void {
        if (self.conn == null) return;
        // The first ask may start a new agent and wait for it. Once that has
        // failed, later windows only look, or each would wait as long again.
        // A dead agent's link can still read as live for a moment.
        const usable = if (!self.missing)
            app.local_agent.sharedConnection()
        else if (app.local_agent.sharedAgentAlive())
            app.local_agent.sharedConnectionIfLive()
        else
            null;
        const shared = if (app.local_agent.shared) |d| d.conn else null;
        self.missing = switch (change(self.conn, usable, shared, app.local_agent.sharedAgentAlive())) {
            .same => false,
            .gone => true,
            .replaced => replaced: {
                const now = usable.?;
                if (self.unanswered == now) break :replaced true;
                if (!self.probe.refresh(app.core_app.alloc, now)) {
                    self.unanswered = now;
                    break :replaced true;
                }
                self.conn = now;
                log.info("session-restore: the local agent was replaced mid-restore; continuing on a fresh roster", .{});
                break :replaced false;
            },
        };
    }

    /// Whether `win` has to wait for a link: there is none, and it holds a
    /// terminal. A window of pages alone needs no agent (T398).
    pub fn blocks(self: *const RestoreLink, win: session_layout.Window) bool {
        return self.missing and hasTerminal(win);
    }

    pub fn transport(self: *const RestoreLink) App.RestoreTransport {
        const conn = self.conn orelse return .agentless();
        return if (self.missing) .agentless() else .local(conn);
    }

    /// The agent answered, for the link the pass is on now. What a drop means
    /// hangs on it (T590).
    pub fn adjudicated(self: *const RestoreLink) bool {
        return self.conn != null and !self.missing and self.probe.roster != null;
    }
};

fn hasTerminal(win: session_layout.Window) bool {
    for (win.tabs) |tab| for (tab.nodes) |node| {
        const leaf = node.leaf orelse continue;
        if (!leaf.isViewer()) return true;
    };
    return false;
}

test "T4670: a yield is judged by what the app's link is now" {
    const gpa = std.testing.allocator;
    // Identity only; neither is ever read as a connection.
    const old = try gpa.create(Connection);
    defer gpa.destroy(old);
    const new = try gpa.create(Connection);
    defer gpa.destroy(new);

    try std.testing.expectEqual(Change.same, change(old, old, old, true));
    // Down, but still ours: recovery owns it, and no roster is read again.
    try std.testing.expectEqual(Change.same, change(old, null, old, true));
    try std.testing.expectEqual(Change.replaced, change(old, new, new, true));
    // Its process is gone and recovery could not replace it: nothing heals it.
    try std.testing.expectEqual(Change.gone, change(old, null, old, false));
    // No successor, or one that is not usable yet.
    try std.testing.expectEqual(Change.gone, change(old, null, null, true));
    try std.testing.expectEqual(Change.gone, change(old, null, new, true));
    // A launch with no agent stays one; the deferred pass is its way back.
    try std.testing.expectEqual(Change.same, change(null, new, new, true));
}

test "T4670: with no link a terminal waits and a page does not" {
    const term = [_]session_layout.Node{.{ .leaf = .{ .session_id = "a" } }};
    const page = [_]session_layout.Node{.{ .leaf = .{ .kind = "viewer", .viewer_location = "https://example.com/" } }};
    const term_tabs = [_]session_layout.Tab{.{ .nodes = &term, .active = true }};
    const page_tabs = [_]session_layout.Tab{.{ .nodes = &page, .active = true }};
    var link: RestoreLink = .{ .conn = null, .probe = .{}, .missing = true };
    try std.testing.expect(link.blocks(.{ .id = "w", .tabs = &term_tabs }));
    try std.testing.expect(!link.blocks(.{ .id = "w", .tabs = &page_tabs }));
    link.missing = false;
    try std.testing.expect(!link.blocks(.{ .id = "w", .tabs = &term_tabs }));
}

test "T4670: a later pass still leaves alone what another instance was showing" {
    const gpa = std.testing.allocator;
    const testRoster = @import("app_layout_capture.zig").testRoster;
    var left: Unfinished = .{};
    defer left.deinit(gpa);
    {
        var probe = AttachProbe.fromRoster(gpa, try testRoster(gpa, &.{
            .{ "ours", false }, .{ "theirs", true },
        }), .skip_live_holders);
        defer probe.deinit();
        left.note(gpa, &probe);
        left.note(gpa, &probe);
    }
    try std.testing.expect(left.waiting);
    // The first roster is gone; the successor's shows both as free.
    var next = AttachProbe.fromRoster(gpa, try testRoster(gpa, &.{
        .{ "ours", false }, .{ "theirs", false },
    }), .skip_live_holders);
    defer next.deinit();
    left.apply(&next);
    try std.testing.expect(next.attachSet().?.contains("ours"));
    try std.testing.expect(!next.attachSet().?.contains("theirs"));
    try std.testing.expect(next.heldSet().?.contains("theirs"));
}
