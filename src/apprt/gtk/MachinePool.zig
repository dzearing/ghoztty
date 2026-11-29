//! One warm, shared connection per REMOTE machine on GTK (T3811, Linux
//! L11a-3) - the GTK translation of win32's `MachineConnectionPool.zig`
//! (T461), itself Mac's `MachineConnectionPool.swift` (60ccd4f45).
//!
//! Before it, the GTK chooser dialed a relay machine, read its roster and
//! freed the connection on EVERY roster fetch - a WebSocket upgrade and a
//! relay authentication per 5 s poll tick - and had nowhere to hang the
//! pushed roster, which needs a connection that outlives one RPC.
//!
//! The RULES - the endpoint key, the lease refcount, the re-dial cooldown,
//! the generation check, the settle window - are win32's pure
//! `machine_pool.zig`, imported as-is and unit-tested in the `none` lane.
//! This file is the resources, translated rather than copied:
//!
//!   win32                                  GTK
//!   PostMessageW(msg_hwnd, ..._DIALED)     g_idle_add(onDialedIdle, result)
//!   PostMessageW(..._NOTIFY, entry, st)    g_idle_add(onLinkIdle, note)
//!   PostMessageW(..._NOTIFY, 0, slot)      g_idle_add(onReplayIdle, slot)
//!   App.machine_pool                       `MachinePool.shared` (module)
//!
//! ## Threading
//!
//! Every function here is GTK-MAIN-THREAD ONLY except `Entry.release`, which
//! is atomic on purpose: a pooled connection is used for blocking calls
//! (`LIST_SESSIONS`, `CLOSE_SESSION`) on worker threads, where the last lease
//! can go mid-call. The pool holds one reference and each `borrow` one more,
//! and whoever drops the last frees the transport (win32's replacement for
//! Mac's ARC retain).
//!
//! ## What it does not own
//!
//! The LOCAL agent: `LocalAgent` already holds its warm connection for the
//! app's life. And `tcp:` endpoints: the GTK chooser lists relay machines
//! only, so `acquire` refuses one (null - the caller's pre-pool path) rather
//! than carrying a dial path nothing reaches.
const MachinePool = @This();

const std = @import("std");
const Allocator = std.mem.Allocator;
const wk = @import("webkit.zig");

const machine_pool = @import("../win32/machine_pool.zig");
const dial_failure = @import("../win32/dial_failure.zig");
const agent_recovery = @import("../win32/agent_recovery.zig");
const relay_dial = @import("../../remote/relay_dial.zig");
const connection = @import("../../remote/connection.zig");

const log = std.log.scoped(.gtk_machine_pool);

pub const Endpoint = machine_pool.Endpoint;

/// The app's one pool. GTK main thread only.
pub var shared: MachinePool = .{ .alloc = std.heap.c_allocator };

/// How many subscribers the pool tracks at once (win32's number).
pub const max_leases: usize = 32;

/// Why a machine is not usable - three different sentences to the user -
/// plus `redialing`: the handle a lease holds is being REPLACED and must be
/// dropped now; a fresh connection (or a real failure) follows (T1636).
pub const Failure = enum { none, offline, unauthorized, incompatible, redialing };

/// One live pooled connection, refcounted (see the header).
pub const Entry = struct {
    alloc: Allocator,
    dialed: *relay_dial.Dialed,
    /// Pool-wide identity, monotonic for the app's life: the link callback
    /// carries it rather than a pointer, so a freed entry whose address was
    /// reused cannot be mistaken for the one whose link moved.
    id: u64,
    refs: std.atomic.Value(u32),
    /// How long this link has been down, for `sweep` (T1636). Main thread.
    down: machine_pool.DownWatch = .{},

    pub fn conn(self: *Entry) *connection.Connection {
        return self.dialed.conn;
    }

    fn retain(self: *Entry) void {
        _ = self.refs.fetchAdd(1, .monotonic);
    }

    /// Give a reference back; the last one frees the transport. Any thread.
    pub fn release(self: *Entry) void {
        if (self.refs.fetchSub(1, .acq_rel) != 1) return;
        const alloc = self.alloc;
        self.dialed.deinit();
        alloc.destroy(self.dialed);
        alloc.destroy(self);
    }
};

/// The subscriber callback: the live connection when the machine becomes
/// usable, null when it stops being. A state feed - it may fire repeatedly.
pub const OnChange = *const fn (ctx: *anyopaque, conn: ?*connection.Connection, failure: Failure) void;

/// A borrow on one machine's warm connection. Holding it keeps the machine
/// dialed; releasing the last one tears the connection down.
pub const Lease = struct {
    key_buf: [machine_pool.max_key]u8 = undefined,
    key_len: usize = 0,
    ctx: *anyopaque,
    on_change: OnChange,
    released: bool = false,

    pub fn key(self: *const Lease) []const u8 {
        return self.key_buf[0..self.key_len];
    }
};

/// How a slot is (re)dialed, owned; the token is refreshed on every acquire
/// (a rotated relay token is the same endpoint).
const Recipe = struct {
    base: []u8,
    device: []u8,
    token: []u8,

    fn dupe(alloc: Allocator, base: []const u8, device: []const u8, token: []const u8) ?Recipe {
        const b = alloc.dupe(u8, base) catch return null;
        const d = alloc.dupe(u8, device) catch {
            alloc.free(b);
            return null;
        };
        const t = alloc.dupe(u8, token) catch {
            alloc.free(b);
            alloc.free(d);
            return null;
        };
        return .{ .base = b, .device = d, .token = t };
    }

    fn deinit(self: Recipe, alloc: Allocator) void {
        alloc.free(self.base);
        alloc.free(self.device);
        alloc.free(self.token);
    }
};

alloc: Allocator,
ledger: machine_pool.Ledger = .{},
entries: [machine_pool.max_entries]?*Entry = @splat(null),
recipes: [machine_pool.max_entries]?Recipe = @splat(null),
leases: [max_leases]?*Lease = @splat(null),
next_entry_id: u64 = 1,

// ---------------------------------------------------------------------
// Acquire / release
// ---------------------------------------------------------------------

/// Take a warm connection for `ep`, dialing if this is the first borrower.
/// Readiness arrives through `on_change`, never as a return value. Null when
/// the pool cannot serve `ep` (a tcp endpoint, a key too long, no slot, no
/// memory): the caller keeps its pre-pool behavior.
pub fn acquire(self: *MachinePool, ep: Endpoint, token: []const u8, ctx: *anyopaque, on_change: OnChange) ?*Lease {
    const r = switch (ep) {
        .relay => |r| r,
        .tcp => return null,
    };
    var kbuf: [machine_pool.max_key]u8 = undefined;
    const k = machine_pool.key(&kbuf, ep) orelse {
        log.warn("machine pool: endpoint key does not fit; not pooling it", .{});
        return null;
    };
    const lease_slot = self.freeLeaseSlot() orelse {
        log.warn("machine pool: no free lease slot ({d} held)", .{max_leases});
        return null;
    };
    const out = self.ledger.acquire(k);
    if (out.decision == .no_capacity) {
        log.warn("machine pool: every slot is taken; not pooling {s}", .{k});
        return null;
    }
    const lease = self.alloc.create(Lease) catch {
        _ = self.ledger.release(k);
        return null;
    };
    lease.* = .{ .key_len = k.len, .ctx = ctx, .on_change = on_change };
    @memcpy(lease.key_buf[0..k.len], k);
    self.leases[lease_slot] = lease;

    if (Recipe.dupe(self.alloc, r.base, r.device, token)) |next| {
        if (self.recipes[out.slot]) |old| old.deinit(self.alloc);
        self.recipes[out.slot] = next;
    }

    switch (out.decision) {
        .dial => self.startDial(out.slot, out.generation),
        .wait => {},
        // Async, so the caller has stored its lease before the callback runs.
        .deliver_ready => _ = wk.g_idle_add(&onReplayIdle, slotPtr(out.slot)),
        .hold, .no_capacity => {},
    }
    return lease;
}

/// Give a lease back; the last one tears the connection down. Idempotent;
/// the pointer is invalid afterwards.
pub fn release(self: *MachinePool, lease: *Lease) void {
    if (lease.released) return;
    lease.released = true;
    const k = lease.key();
    const slot = self.ledger.find(k);
    const teardown = self.ledger.release(k);
    for (&self.leases) |*s| {
        if (s.* == lease) s.* = null;
    }
    self.alloc.destroy(lease);
    if (teardown) if (slot) |i| {
        log.info("machine pool: last lease released; dropping the connection slot={d}", .{i});
        self.dropSlot(i);
    };
}

/// Borrow the machine's warm connection for a BLOCKING call, or null when it
/// has none. The caller MUST `Entry.release()` it (any thread) when done.
pub fn borrow(self: *MachinePool, ep: Endpoint) ?*Entry {
    var kbuf: [machine_pool.max_key]u8 = undefined;
    const k = machine_pool.key(&kbuf, ep) orelse return null;
    const slot = self.ledger.find(k) orelse return null;
    const entry = self.entries[slot] orelse return null;
    entry.retain();
    return entry;
}

/// A borrower proved the warm connection `entry_id` dead (its RPC failed
/// with the link closed or past `degraded`): condemn it and dial again now,
/// past the cooldown (T859). A no-op when that entry is already gone.
pub fn redialNow(self: *MachinePool, ep: Endpoint, entry_id: u64) bool {
    var kbuf: [machine_pool.max_key]u8 = undefined;
    const k = machine_pool.key(&kbuf, ep) orelse return false;
    const slot = self.ledger.find(k) orelse return false;
    const entry = self.entries[slot] orelse return false;
    if (entry.id != entry_id) return false;
    log.info("machine pool: a borrower proved the warm connection dead {s} entry={d}; redialing", .{ k, entry_id });
    return self.condemn(slot);
}

/// Replace every pooled connection whose link stayed down past the settle
/// window (T1636): a dropped socket produces ONE edge and then silence, so
/// the chooser's poll comes back and looks.
pub fn sweep(self: *MachinePool) void {
    const now = std.time.milliTimestamp();
    for (0..machine_pool.max_entries) |slot| {
        const entry = self.entries[slot] orelse continue;
        const state = entry.conn().state();
        switch (entry.down.observe(agent_recovery.isDown(state), now)) {
            .healthy, .watching => {},
            .condemn => {
                log.info("machine pool: warm connection stayed {s} for {d}ms {s} entry={d}; redialing", .{
                    @tagName(state), machine_pool.settle_ms, self.ledger.keyOf(slot), entry.id,
                });
                _ = self.condemn(slot);
            },
        }
    }
}

/// Live pooled connections right now (the seam reports it).
pub fn warmCount(self: *const MachinePool) usize {
    var n: usize = 0;
    for (self.entries) |e| {
        if (e != null) n += 1;
    }
    return n;
}

fn freeLeaseSlot(self: *const MachinePool) ?usize {
    for (self.leases, 0..) |l, i| {
        if (l == null) return i;
    }
    return null;
}

/// Drop `slot`'s connection and dial its replacement now, keeping every
/// lease. The leases hear `redialing` BEFORE the free, so a subscription on
/// the old handle comes off while it is still alive.
fn condemn(self: *MachinePool, slot: usize) bool {
    var kbuf: [machine_pool.max_key]u8 = undefined;
    const live_key = self.ledger.keyOf(slot);
    const k = kbuf[0..live_key.len];
    @memcpy(k, live_key);
    const gen = self.ledger.generationOf(k) orelse return false;
    const out = self.ledger.redial(k, gen);
    if (out.decision != .dial) return false;
    self.notify(k, null, .redialing);
    self.freeEntry(slot);
    // The last lease may have gone inside that notification.
    if (self.ledger.generationOf(k) != out.generation) return false;
    self.startDial(out.slot, out.generation);
    return true;
}

/// Free the entry, keeping the ledger and the recipe (a dead link keeps its
/// leases and its way back).
fn freeEntry(self: *MachinePool, slot: usize) void {
    const entry = self.entries[slot] orelse return;
    self.entries[slot] = null;
    // Stop it observing FIRST: after this no link callback references it.
    entry.conn().clearStateHandler();
    entry.release();
}

fn dropSlot(self: *MachinePool, slot: usize) void {
    self.freeEntry(slot);
    if (self.recipes[slot]) |r| r.deinit(self.alloc);
    self.recipes[slot] = null;
}

// ---------------------------------------------------------------------
// Dialing (a worker thread)
// ---------------------------------------------------------------------

const DialJob = struct {
    alloc: Allocator,
    /// Key + generation by VALUE: the slot can be freed and re-claimed while
    /// the dial blocks, so they are the only identity that cannot drift.
    key_buf: [machine_pool.max_key]u8,
    key_len: usize,
    generation: u64,
    recipe: Recipe,
    /// Filled by the worker.
    dialed: ?*relay_dial.Dialed = null,
    failure: Failure = .offline,

    fn key(self: *const DialJob) []const u8 {
        return self.key_buf[0..self.key_len];
    }

    fn destroy(self: *DialJob) void {
        if (self.dialed) |d| {
            d.deinit();
            self.alloc.destroy(d);
        }
        self.recipe.deinit(self.alloc);
        self.alloc.destroy(self);
    }
};

fn startDial(self: *MachinePool, slot: usize, generation: u64) void {
    const k = self.ledger.keyOf(slot);
    const recipe = self.recipes[slot] orelse return self.failDial(k, generation);
    const owned = Recipe.dupe(self.alloc, recipe.base, recipe.device, recipe.token) orelse
        return self.failDial(k, generation);
    const job = self.alloc.create(DialJob) catch {
        owned.deinit(self.alloc);
        return self.failDial(k, generation);
    };
    job.* = .{
        .alloc = self.alloc,
        .key_buf = undefined,
        .key_len = k.len,
        .generation = generation,
        .recipe = owned,
    };
    @memcpy(job.key_buf[0..k.len], k);
    const t = std.Thread.spawn(.{}, dialWorker, .{job}) catch |err| {
        log.warn("machine pool: dial thread spawn failed err={}", .{err});
        job.destroy();
        return self.failDial(k, generation);
    };
    t.detach();
    log.info("machine pool: dialing {s}", .{k});
}

fn failDial(self: *MachinePool, k: []const u8, generation: u64) void {
    _ = self.ledger.dialFailed(k, generation, std.time.milliTimestamp());
    self.notify(k, null, .offline);
}

fn failureFor(err: anyerror) Failure {
    if (err == error.Unauthorized) return .unauthorized;
    return switch (dial_failure.classify(err)) {
        .unreachable_machine => .offline,
        .unauthorized => .unauthorized,
        .incompatible => .incompatible,
    };
}

/// Worker: the blocking dial. Touches no GTK state and no pool state; lands
/// through `g_idle_add`, which owns the job from then on.
fn dialWorker(job: *DialJob) void {
    defer _ = wk.g_idle_add(&onDialedIdle, job);
    const r = job.recipe;
    const d = job.alloc.create(relay_dial.Dialed) catch return;
    if (relay_dial.dial(job.alloc, r.base, r.device, r.token, .raw)) |ok| {
        d.* = ok;
        job.dialed = d;
        job.failure = .none;
    } else |err| {
        log.warn("machine pool: relay dial failed device={s} err={}", .{ r.device, err });
        job.failure = failureFor(err);
        job.alloc.destroy(d);
    }
}

// ---------------------------------------------------------------------
// Landing (GTK main thread)
// ---------------------------------------------------------------------

fn onDialedIdle(ud: ?*anyopaque) callconv(.c) c_int {
    const job: *DialJob = @ptrCast(@alignCast(ud orelse return 0));
    shared.onDialed(job);
    return 0;
}

/// A dial finished. Takes ownership of `job`.
fn onDialed(self: *MachinePool, job: *DialJob) void {
    defer job.destroy();
    const k = job.key();
    const d = job.dialed orelse {
        if (self.ledger.dialFailed(k, job.generation, std.time.milliTimestamp())) {
            log.info("machine pool: dial failed {s} failure={s}", .{ k, @tagName(job.failure) });
            self.notify(k, null, job.failure);
        }
        return;
    };
    // Released, invalidated or re-dialed while it blocked: nobody's; the
    // deferred destroy frees it.
    if (!self.ledger.dialSucceeded(k, job.generation)) {
        log.info("machine pool: a dial landed after its machine moved on; freeing it {s}", .{k});
        return;
    }
    const slot = self.ledger.find(k) orelse return;
    const entry = self.alloc.create(Entry) catch {
        _ = self.ledger.dialFailed(k, job.generation, std.time.milliTimestamp());
        self.notify(k, null, .offline);
        return;
    };
    entry.* = .{ .alloc = self.alloc, .dialed = d, .id = self.next_entry_id, .refs = .init(1) };
    self.next_entry_id +%= 1;
    job.dialed = null; // adopted
    self.freeEntry(slot);
    self.entries[slot] = entry;
    entry.conn().setStateHandler(entry, onLinkChange);
    log.info("machine pool: warm connection ready {s} entry={d}", .{ k, entry.id });
    self.notify(k, entry.conn(), .none);
    // The link can die between the handshake and the handler going on.
    if (entry.conn().state() == .dead) self.onLink(entry.id, .dead);
}

const LinkNote = struct { entry_id: u64, state: connection.LinkState.State };

/// The connection's reader thread, under its state mutex: may not re-enter
/// the Connection or touch GTK/pool state, so it hands the edge over.
fn onLinkChange(ctx: *anyopaque, _: *connection.Connection, _: connection.LinkState.State, new: connection.LinkState.State) void {
    const entry: *Entry = @ptrCast(@alignCast(ctx));
    const note = std.heap.c_allocator.create(LinkNote) catch return;
    note.* = .{ .entry_id = entry.id, .state = new };
    _ = wk.g_idle_add(&onLinkIdle, note);
}

fn onLinkIdle(ud: ?*anyopaque) callconv(.c) c_int {
    const note: *LinkNote = @ptrCast(@alignCast(ud orelse return 0));
    defer std.heap.c_allocator.destroy(note);
    shared.onLink(note.entry_id, note.state);
    return 0;
}

/// Only `dead` is acted on at once; every other edge is stamped for
/// `sweep`, because `reconnecting` is also a dropped socket, forever.
fn onLink(self: *MachinePool, entry_id: u64, state: connection.LinkState.State) void {
    const slot = self.slotForEntry(entry_id) orelse return;
    const entry = self.entries[slot] orelse return;
    if (state != .dead) {
        _ = entry.down.observe(agent_recovery.isDown(state), std.time.milliTimestamp());
        return;
    }
    const k = self.ledger.keyOf(slot);
    const gen = self.ledger.generationOf(k) orelse return;
    if (!self.ledger.invalidate(k, gen, std.time.milliTimestamp())) return;
    log.info("machine pool: warm connection died {s}; dropping it", .{k});
    self.notify(k, null, .offline);
    self.freeEntry(slot);
}

fn slotPtr(slot: usize) *anyopaque {
    return @ptrFromInt(slot + 1);
}

/// Replay a warm connection to a lease that arrived after the dial.
fn onReplayIdle(ud: ?*anyopaque) callconv(.c) c_int {
    const slot = @intFromPtr(ud) -% 1;
    if (slot >= machine_pool.max_entries) return 0;
    const self = &shared;
    const entry = self.entries[slot] orelse return 0;
    if (self.ledger.phaseOf(self.ledger.keyOf(slot)) != .ready) return 0;
    self.notify(self.ledger.keyOf(slot), entry.conn(), .none);
    return 0;
}

fn slotForEntry(self: *const MachinePool, entry_id: u64) ?usize {
    for (self.entries, 0..) |maybe, i| {
        const e = maybe orelse continue;
        if (e.id == entry_id) return i;
    }
    return null;
}

/// Report `k`'s current truth to every lease on it, over a SNAPSHOT: a
/// subscriber may release its lease inside its own callback.
fn notify(self: *MachinePool, k: []const u8, conn: ?*connection.Connection, failure: Failure) void {
    var snap: [max_leases]?*Lease = @splat(null);
    for (self.leases, 0..) |maybe, i| {
        const l = maybe orelse continue;
        if (l.released) continue;
        if (!std.mem.eql(u8, l.key(), k)) continue;
        snap[i] = l;
    }
    for (snap) |maybe| {
        const l = maybe orelse continue;
        // Still registered? `release` FREES the lease, so an earlier callback
        // in this sweep that released it leaves a dangling pointer in `snap`;
        // membership is asked without dereferencing it.
        if (!self.holds(l)) continue;
        l.on_change(l.ctx, conn, failure);
    }
}

fn holds(self: *const MachinePool, lease: *Lease) bool {
    for (self.leases) |l| {
        if (l == lease) return true;
    }
    return false;
}
