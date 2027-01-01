//! Which machine's session agent a new window's panes ride, stated by whoever
//! opens the window instead of guessed from its first pane (T4671).
//!
//! The guess was "the first pane's overrides name a connection, or else this is
//! a local window". A window that starts with a page (a viewer) has no such
//! overrides, so a Restore All of ANOTHER machine opened it as a local one: it
//! recorded this box's agent, and a local outage then retried for it and put a
//! "your shell is frozen" notice on panes whose shells were fine elsewhere.

const std = @import("std");
const LocalAgent = @import("LocalAgent.zig");
const Surface = @import("Surface.zig");
const remote_connection = @import("../../remote/connection.zig");
const tcp_dial = @import("../../remote/tcp_dial.zig");

const Connection = remote_connection.Connection;

pub const SessionLink = union(enum) {
    /// Nobody has chosen one: an ordinary local window, which asks the local
    /// agent for its shared connection.
    resolve,
    /// This box's agent, over this connection. A restore has already probed it;
    /// resolving again could answer another link or none (T4667, T4670).
    local: *Connection,
    /// Another machine's agent. The window owns that transport
    /// (`setRemoteDialed`) and must never record a local one.
    other_machine,

    /// The opener's choice, or what the first pane's override says when the
    /// opener left it open.
    pub fn of(stated: SessionLink, first: ?*const Surface.Overrides) SessionLink {
        if (stated != .resolve) return stated;
        const ov = first orelse return .resolve;
        const r = ov.remote orelse return .resolve;
        return if (r.local_agent) .{ .local = r.connection } else .other_machine;
    }

    /// The connection to record as the window's `local_agent_conn`.
    pub fn localConnection(
        self: SessionLink,
        agent: *LocalAgent,
    ) error{StaleLocalAgentConnection}!?*Connection {
        switch (self) {
            .other_machine => return null,
            .resolve => return agent.sharedConnection(),
            // The first pane already selected its transport. Resolving again can
            // synchronously rebuild other windows during handoff (T1473),
            // leaving this window and its first pane on different connections
            // (T4667).
            //
            // Identity, not health: a temporarily disconnected shared link still
            // belongs to recovery. A replaced/retired link must never be
            // recorded on a new window, nor swapped for a freshly resolved one.
            .local => |conn| {
                if (agent.shared) |shared| {
                    if (shared.conn == conn) return conn;
                }
                return error.StaleLocalAgentConnection;
            },
        }
    }
};

test "T4667: a stated local link is accepted only while it is the one we own" {
    const testing = std.testing;
    var agent = LocalAgent.init(testing.allocator);
    defer agent.deinit();
    // Only pointer identity is used; neither fixture is read as a connection.
    // Clear the synthetic shared entry before agent.deinit (no fake teardown).
    const current = try testing.allocator.create(Connection);
    defer testing.allocator.destroy(current);
    const retired = try testing.allocator.create(Connection);
    defer testing.allocator.destroy(retired);
    var dialed: tcp_dial.Dialed = undefined;
    dialed.conn = current;
    agent.shared = dialed;
    defer agent.shared = null;
    agent.resolving = true; // A second resolve would not dial or spawn.

    try testing.expect((try (SessionLink{ .local = current }).localConnection(&agent)) == current);
    try testing.expectError(error.StaleLocalAgentConnection, (SessionLink{ .local = retired }).localConnection(&agent));
    // T4671: another machine's window records none, though one is there to take.
    try testing.expect((try (SessionLink{ .other_machine = {} }).localConnection(&agent)) == null);
    agent.shared = null;
    try testing.expectError(error.StaleLocalAgentConnection, (SessionLink{ .local = current }).localConnection(&agent));
    try testing.expect((try (SessionLink{ .resolve = {} }).localConnection(&agent)) == null);
}

test "T4671: what the opener states outranks the first pane, and a page leaves it standing" {
    const testing = std.testing;
    const conn = try testing.allocator.create(Connection);
    defer testing.allocator.destroy(conn);
    const here: Surface.Overrides = .{ .remote = .{ .connection = conn, .local_agent = true } };
    const there: Surface.Overrides = .{ .remote = .{ .connection = conn, .local_agent = false } };
    const plain: Surface.Overrides = .{};

    // A page has no overrides: only the opener can say where the window lives.
    try testing.expect(SessionLink.of(.other_machine, null) == .other_machine);
    try testing.expect(SessionLink.of(.{ .local = conn }, null).local == conn);
    try testing.expect(SessionLink.of(.resolve, null) == .resolve);
    // Left open, a terminal's own connection answers.
    try testing.expect(SessionLink.of(.resolve, &here).local == conn);
    try testing.expect(SessionLink.of(.resolve, &there) == .other_machine);
    try testing.expect(SessionLink.of(.resolve, &plain) == .resolve);
    // Another machine's window stays so, whatever its first pane carries.
    try testing.expect(SessionLink.of(.other_machine, &plain) == .other_machine);
}
