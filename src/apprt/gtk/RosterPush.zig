//! The GTK machine chooser's PUSHED session roster (T3811) - win32's
//! `SessionRosterProbe.zig` (T710), Mac's `subscribeLocalPush` (bf318f55b).
//!
//! The agent sends the roster once on subscribe and again on every change
//! (create, exit, close, attach, detach), so the list changes the moment a
//! session does instead of on the next 5 s poll. The payload is the same
//! frame a `LIST_SESSIONS` reply carries, decoded by the same
//! `connection.decodeSessions` and adopted by the same `adoptRoster` - a
//! pushed roster and a fetched one cannot drift apart.
//!
//! One subscription, following the SELECTED machine, on a connection this
//! never owns: the local agent's shared one, or the warm one `MachinePool`
//! holds for the chooser's lease. An agent that never advertised
//! `capability.sessions_push` makes `subscribeSessions` return
//! `error.Unsupported` (an unknown opcode is fatal framing to it), and the
//! chooser keeps polling exactly as before.
//!
//! Threading: the handler runs on the connection's control-reader thread,
//! parks the decoded roster under `mutex` (newest wins - a roster is a whole
//! snapshot) and hands a wake-up to the GTK main thread through
//! `g_idle_add`, tagged with the chooser id so a chooser that closed in the
//! meantime matches nothing.
const RosterPush = @This();

const std = @import("std");
const wk = @import("webkit.zig");
const connection = @import("../../remote/connection.zig");

const log = std.log.scoped(.gtk_chooser);

/// Borrowed; nulled the moment its owner says it is going away.
conn: ?*connection.Connection = null,
pending: ?connection.OwnedSessions = null,
mutex: std.Thread.Mutex = .{},
/// Who the wake-up is for. Written before subscribing, read by the handler.
chooser_id: u64 = 0,
/// Runs on the main thread with the chooser id as its data.
on_push: ?*const fn (?*anyopaque) callconv(.c) c_int = null,

/// The roster is served by pushes right now (a refetch tells nothing new).
pub fn live(self: *const RosterPush) bool {
    return self.conn != null;
}

/// Point the subscription at `conn` (null: nothing to ride). The same live
/// connection twice keeps the subscription. Returns true when `live()` moved.
pub fn retarget(
    self: *RosterPush,
    chooser_id: u64,
    on_push: *const fn (?*anyopaque) callconv(.c) c_int,
    conn: ?*connection.Connection,
) bool {
    if (self.conn == conn and conn != null) return false;
    const was = self.live();
    self.stop();
    const c = conn orelse return was != self.live();
    // Identity BEFORE subscribing: the first roster arrives at once.
    self.chooser_id = chooser_id;
    self.on_push = on_push;
    c.subscribeSessions(self, onRoster) catch |err| {
        log.info("chooser roster: no pushed roster from this agent err={}", .{err});
        return was != self.live();
    };
    self.conn = c;
    log.info("chooser roster: subscribed to the pushed roster", .{});
    return was != self.live();
}

/// Unsubscribe (no handler runs after this returns) and drop anything
/// parked. Must run BEFORE the pool lease is released: the pool may free the
/// connection with the last lease.
pub fn stop(self: *RosterPush) void {
    if (self.conn) |c| c.unsubscribeSessions();
    self.conn = null;
    self.clearPending();
}

/// The owner is freeing the connection: forget it WITHOUT writing to it.
pub fn forget(self: *RosterPush) void {
    self.conn = null;
    self.clearPending();
}

fn clearPending(self: *RosterPush) void {
    self.mutex.lock();
    defer self.mutex.unlock();
    if (self.pending) |*p| p.deinit();
    self.pending = null;
}

/// Main thread: the newest parked roster, owned by the caller (`deinit`).
pub fn take(self: *RosterPush) ?connection.OwnedSessions {
    self.mutex.lock();
    defer self.mutex.unlock();
    const out = self.pending;
    self.pending = null;
    return out;
}

/// Control-reader thread: decode the BORROWED payload, park it, wake the
/// main thread. Touches no GTK state.
fn onRoster(ctx: *anyopaque, json: []const u8) void {
    const self: *RosterPush = @ptrCast(@alignCast(ctx));
    const owned = connection.decodeSessions(std.heap.c_allocator, json) catch |err| {
        log.warn("chooser roster: pushed roster unreadable err={}", .{err});
        return;
    };
    const count = owned.sessions.len;
    {
        self.mutex.lock();
        defer self.mutex.unlock();
        if (self.pending) |*old| old.deinit();
        self.pending = owned;
    }
    // The acceptance oracle: said as a PUSH, because "the list is live" and
    // "the list was fetched again" are what this exists to tell apart.
    log.info("chooser roster: pushed {d} session(s)", .{count});
    if (self.on_push) |f| _ = wk.g_idle_add(f, @ptrFromInt(self.chooser_id));
}
