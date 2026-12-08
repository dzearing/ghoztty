//! The machine chooser's per-row LOAD probes: the connections (T2900).
//!
//! `chooser_load.zig` is the pure half - the subline text, which rows get a
//! probe, and the per-machine retry memory. This file is everything with a
//! socket in it, held BY VALUE inside the chooser (`MachineChooser.load`), so
//! `&probes[i]` and `&selected` are stable callback contexts for the dialog's
//! whole life.
//!
//! Three sources feed the rows, one per kind of row:
//!
//!   * **Visible relay rows** get a PROBE: a connection of their own, dialed on
//!     a detached thread, with a metrics subscription on it. Mac's
//!     `MachineMetricsProbe`, shaped exactly like the Activity Monitor's
//!     (`activity_probe_conn.zig`) - the same budget, the same backoff, the same
//!     teardown order.
//!   * **The selected machine** is never dialed a second time: its reading rides
//!     the chooser's pooled connection (`MachineConnectionPool`, T461) as one
//!     more metrics subscriber - the stream multiplexes since T1632 - and it
//!     follows the selection with the session meter and the pushed roster
//!     (`MachineChooser.retargetStreams`).
//!   * **The Local row** is sampled in-process (`remote_metrics.Sampler`): the
//!     box is right here, so it needs no connection at all.
//!
//! The ownership rules, each of which leaks a connection or writes into freed
//! memory when it is got wrong:
//!
//!   * **Unsubscribe before free.** `dropLink` takes the handler off FIRST - its
//!     return is the guarantee no further callback fires into the slot - and
//!     only then tears the transport down.
//!   * **A dial that lands late frees itself.** The result is posted to the
//!     APP's message-only window and routed by chooser id (as `SessionCpuProbe`
//!     does): the chooser is short-lived and a dialog HWND can be recycled. A
//!     result whose chooser is gone, whose generation moved on, or whose slot
//!     now names another machine is destroyed, which closes its connection.
//!   * **The pooled connection is never freed here.** It is borrowed; the
//!     subscription comes off it before the chooser's lease goes, and when the
//!     pool says it is freeing the connection the handler is FORGOTTEN, not
//!     unsubscribed, exactly as `SessionCpuProbe.forget` does.
//!
//! Failures go into `chooser_load.Backoff`, keyed by machine, never into the
//! slot: a slot dies the moment its row is filtered out, and a count kept there
//! would let one keystroke reset a refused machine's five-minute wait.

const ChooserLoad = @This();

const std = @import("std");
const thread_stack = @import("../../os/thread_stack.zig");
const Allocator = std.mem.Allocator;

const Window = @import("Window.zig");
const chooser_load = @import("chooser_load.zig");
const probe_mod = @import("activity_probe.zig");
const relay_dial = @import("../../remote/relay_dial.zig");
const remote_connection = @import("../../remote/connection.zig");
const remote_metrics = @import("../../remote/agent/metrics.zig");
const remote_protocol = @import("../../remote/protocol.zig");
const w32 = @import("win32.zig");

const log = std.log.scoped(.win32);

/// A probe dial finished: `wparam` = heap `*DialResult`, owned by the handler.
/// Lands on the app's MESSAGE-ONLY window (see the file header).
pub const WM_APP_CHOOSER_LOAD: u32 = w32.WM_APP + 58;

const max_id = chooser_load.max_id;

/// One visible relay row's probe.
pub const Probe = struct {
    /// Back-pointer for the metrics callback. Null only for an unused slot.
    owner: ?*ChooserLoad = null,
    id: [max_id]u8 = @splat(0),
    id_len: usize = 0,
    /// The connection this probe OWNS, or null (never dialed, refused, retired).
    link: ?Window.RemoteDialed = null,
    /// A dial is in flight for this slot. Keeps a tick from starting a second.
    dialing: bool = false,
    /// Earliest ms this slot may try again after a reason that says nothing
    /// about the machine (no message window, an allocation, a thread spawn).
    /// Kept apart from `Backoff`, which is for what the MACHINE said.
    defer_until_ms: i64 = 0,

    /// Written by the control-reader thread, read by the GUI thread - both
    /// under `owner.mutex`.
    reading: chooser_load.Reading = .none,
    last_ms: i64 = 0,

    pub fn idSlice(self: *const Probe) []const u8 {
        return self.id[0..self.id_len];
    }
};

/// The selected machine's reading, riding the pooled connection.
pub const Selected = struct {
    owner: ?*ChooserLoad = null,
    /// BORROWED from the pool, never freed here.
    conn: ?*remote_connection.Connection = null,
    id: [max_id]u8 = @splat(0),
    id_len: usize = 0,
    /// Guarded by `owner.mutex`, like a probe's.
    reading: chooser_load.Reading = .none,
    last_ms: i64 = 0,

    pub fn idSlice(self: *const Selected) []const u8 {
        return self.id[0..self.id_len];
    }
};

/// A finished dial, in flight to the GUI thread. Owned by the handler.
pub const DialResult = struct {
    alloc: Allocator,
    chooser_id: u64,
    gen: u32,
    index: usize,
    id: [max_id]u8 = @splat(0),
    id_len: usize = 0,
    link: ?Window.RemoteDialed = null,

    pub fn idSlice(self: *const DialResult) []const u8 {
        return self.id[0..self.id_len];
    }

    pub fn destroy(self: *DialResult) void {
        const alloc = self.alloc;
        if (self.link) |l| l.deinitDestroy(alloc);
        alloc.destroy(self);
    }
};

/// Everything a dial needs, heap-owned so it outlives the call that spawned it.
const DialRequest = struct {
    alloc: Allocator,
    hwnd: w32.HWND,
    chooser_id: u64,
    gen: u32,
    index: usize,
    id: []u8,
    base: []u8,
    token: []u8,

    fn destroy(self: *DialRequest) void {
        const alloc = self.alloc;
        alloc.free(self.id);
        alloc.free(self.base);
        alloc.free(self.token);
        alloc.destroy(self);
    }
};

probes: [chooser_load.max_probes]Probe = @splat(.{}),
selected: Selected = .{},
/// Guards every probe's and the selected subscription's `reading`/`last_ms`.
mutex: std.Thread.Mutex = .{},
/// Bumped by `stopAll`: a dial that began under an older generation frees its
/// connection when it lands instead of adopting it.
gen: u32 = 0,
backoff: chooser_load.Backoff = .{},

/// The Local row's in-process sampler. Its first sample has no previous tick
/// to difference against (CPU 0% by construction), so it is never shown.
local_sampler: remote_metrics.Sampler = remote_metrics.Sampler.init(),
local_samples: u32 = 0,
local: ?chooser_load.Load = null,

/// What one sync is told about the chooser. Strings are borrowed for the call.
pub const Context = struct {
    alloc: Allocator,
    /// The app's message-only window, or null while it does not exist.
    msg_hwnd: ?w32.HWND,
    chooser_id: u64,
    /// Relay credentials. A null token means signed out: nothing is dialed.
    base: []const u8,
    token: ?[]const u8,
};

// ---------------------------------------------------------------------
// The tick
// ---------------------------------------------------------------------

/// Bring the probe set in line with what the user can see. GUI thread; cheap,
/// idempotent, and called on every chooser tick and on every filter change.
///
/// `visible` is the relay rows in display order whose machine might answer;
/// `selected` is the selected row's device id, or null when that is Local.
pub fn sync(
    self: *ChooserLoad,
    ctx: Context,
    visible: []const []const u8,
    selected: ?[]const u8,
) void {
    self.sampleLocal();

    var wanted: [chooser_load.max_probes]probe_mod.Target = undefined;
    const nw = if (ctx.token == null) 0 else chooser_load.plan(visible, selected, &wanted);

    // Retire probes nobody wants. Slots are freed IN PLACE, never compacted:
    // `&probes[i]` is the metrics callback's context.
    for (&self.probes) |*p| {
        if (p.owner == null) continue;
        var still = false;
        for (wanted[0..nw]) |w| {
            if (std.mem.eql(u8, w.id, p.idSlice())) {
                still = true;
                break;
            }
        }
        if (!still) {
            log.info("chooser load: probe retired machine={s}", .{p.idSlice()});
            self.stopProbe(ctx.alloc, p);
        }
    }

    // A slot for anything new.
    for (wanted[0..nw]) |w| {
        if (w.id.len == 0 or w.id.len > max_id) continue;
        if (self.probeFor(w.id) != null) continue;
        const p = self.freeProbe() orelse break;
        p.* = .{ .owner = self };
        p.id_len = w.id.len;
        @memcpy(p.id[0..p.id_len], w.id);
        log.info("chooser load: probe slot opened machine={s}", .{w.id});
    }

    const now = std.time.milliTimestamp();
    for (&self.probes) |*p| {
        if (p.owner == null) continue;
        // A link that stopped pushing is a link that is gone: retire it and
        // let the backoff bring it back, rather than leaving the row frozen on
        // a reading nobody is refreshing.
        if (p.link != null) {
            self.mutex.lock();
            const live = p.reading == .live;
            const last = p.last_ms;
            self.mutex.unlock();
            if (live and chooser_load.isStale(now, last)) {
                const next = self.backoff.failed(p.idSlice(), now);
                log.info("chooser load: probe went quiet machine={s} next_in_ms={d}", .{
                    p.idSlice(),
                    next - now,
                });
                dropLink(ctx.alloc, p);
                self.setReading(p, .failed);
            }
        }
        if (p.link == null and !p.dialing and now >= p.defer_until_ms and
            self.backoff.due(p.idSlice(), now))
        {
            self.startDial(ctx, p, now);
        }
    }
}

/// Refresh the Local row's reading: two OS calls, not an enumeration.
fn sampleLocal(self: *ChooserLoad) void {
    const host = self.local_sampler.sample();
    self.local_samples +|= 1;
    if (self.local_samples < 2) return;
    self.local = .{ .cpu_pct = host.cpu_pct, .mem_used = host.mem_used, .mem_total = host.mem_total };
}

fn probeFor(self: *ChooserLoad, id: []const u8) ?*Probe {
    for (&self.probes) |*p| {
        if (p.owner != null and std.mem.eql(u8, p.idSlice(), id)) return p;
    }
    return null;
}

fn freeProbe(self: *ChooserLoad) ?*Probe {
    for (&self.probes) |*p| {
        if (p.owner == null) return p;
    }
    return null;
}

/// How many probe slots are in use. Derived, never tracked.
pub fn probeCount(self: *const ChooserLoad) usize {
    var n: usize = 0;
    for (&self.probes) |*p| {
        if (p.owner != null) n += 1;
    }
    return n;
}

fn setReading(self: *ChooserLoad, p: *Probe, r: chooser_load.Reading) void {
    self.mutex.lock();
    defer self.mutex.unlock();
    p.reading = r;
    if (r != .live) p.last_ms = 0;
}

/// Hold a slot off one retry period for a reason that says nothing about the
/// machine, so the next 1 s tick does not simply ask again.
fn deferSlot(p: *Probe, now: i64) void {
    p.defer_until_ms = now + @as(i64, @intCast(probe_mod.retry_floor_ms));
}

// ---------------------------------------------------------------------
// Dialing
// ---------------------------------------------------------------------

fn startDial(self: *ChooserLoad, ctx: Context, p: *Probe, now: i64) void {
    const alloc = ctx.alloc;
    const hwnd = ctx.msg_hwnd orelse return deferSlot(p, now);
    const token = ctx.token orelse return deferSlot(p, now);
    const index = (@intFromPtr(p) - @intFromPtr(&self.probes[0])) / @sizeOf(Probe);

    const req = alloc.create(DialRequest) catch return deferSlot(p, now);
    req.* = .{
        .alloc = alloc,
        .hwnd = hwnd,
        .chooser_id = ctx.chooser_id,
        .gen = self.gen,
        .index = index,
        .id = &.{},
        .base = &.{},
        .token = &.{},
    };
    // `DialRequest.destroy` frees each field, and freeing an empty slice is a
    // no-op, so a partial build unwinds through the one function.
    req.id = alloc.dupe(u8, p.idSlice()) catch return failReq(req, p, now);
    req.base = alloc.dupe(u8, ctx.base) catch return failReq(req, p, now);
    req.token = alloc.dupe(u8, token) catch return failReq(req, p, now);

    const thread = std.Thread.spawn(thread_stack.config, worker, .{req}) catch |err| {
        log.warn("chooser load: dial thread spawn failed err={}", .{err});
        return failReq(req, p, now);
    };
    thread.detach();
    p.dialing = true;
    self.setReading(p, .connecting);
    log.info("chooser load: probing machine={s}", .{p.idSlice()});
}

fn failReq(req: *DialRequest, p: *Probe, now: i64) void {
    req.destroy();
    deferSlot(p, now);
}

/// The detached dial. Owns `req`; hands its outcome to the GUI thread.
fn worker(req: *DialRequest) void {
    defer req.destroy();
    const alloc = req.alloc;

    var link: ?Window.RemoteDialed = null;
    if (alloc.create(relay_dial.Dialed)) |d| {
        if (relay_dial.dial(alloc, req.base, req.id, req.token, .raw)) |ok| {
            d.* = ok;
            link = .{ .relay = d };
        } else |err| {
            log.warn("chooser load: dial failed machine={s} err={}", .{ req.id, err });
            alloc.destroy(d);
        }
    } else |_| {}

    const res = alloc.create(DialResult) catch {
        if (link) |l| l.deinitDestroy(alloc);
        return;
    };
    res.* = .{
        .alloc = alloc,
        .chooser_id = req.chooser_id,
        .gen = req.gen,
        .index = req.index,
        .link = link,
    };
    res.id_len = @min(req.id.len, res.id.len);
    @memcpy(res.id[0..res.id_len], req.id[0..res.id_len]);

    if (w32.PostMessageW(req.hwnd, WM_APP_CHOOSER_LOAD, @intFromPtr(res), 0) == 0) {
        // The app is going away; nothing will ever collect this.
        res.destroy();
    }
}

/// GUI thread: adopt (or mourn) one finished dial. Does NOT free `res`; the
/// caller does, which closes the connection whenever it was not adopted.
/// Returns true when a row's reading may have changed.
pub fn adopt(self: *ChooserLoad, res: *DialResult) bool {
    // Three ways this result belongs to nothing any more: the set was torn
    // down and rebuilt, the slot was retired, or it now holds another machine.
    if (res.gen != self.gen or res.index >= self.probes.len) {
        log.info("chooser load: dial landed for a retired probe machine={s}", .{res.idSlice()});
        return false;
    }
    const p = &self.probes[res.index];
    if (p.owner == null or !std.mem.eql(u8, p.idSlice(), res.idSlice())) {
        log.info("chooser load: dial landed for a retired probe machine={s}", .{res.idSlice()});
        return false;
    }
    // Already connected: a second landing is freed, never written over the
    // first (that would leak a subscribed connection nothing points at).
    if (p.link != null) return false;
    p.dialing = false;

    const now = std.time.milliTimestamp();
    const link = res.link orelse {
        const next = self.backoff.failed(p.idSlice(), now);
        log.info("chooser load: dial refused machine={s} attempts={d} next_in_ms={d}", .{
            p.idSlice(),
            self.backoff.attemptsFor(p.idSlice()),
            next - now,
        });
        self.setReading(p, .failed);
        return true;
    };

    // Publish the starting state BEFORE subscribing: the first push can land
    // the instant the subscription is live, and `.connecting` written after it
    // would clobber the `.live` it set.
    self.setReading(p, .connecting);
    link.conn().subscribeMetrics(chooser_load.interval_ms, p, onProbeMetrics) catch |err| {
        const next = self.backoff.failed(p.idSlice(), now);
        log.warn("chooser load: subscribe failed machine={s} err={} next_in_ms={d}", .{
            p.idSlice(),
            err,
            next - now,
        });
        self.setReading(p, .failed);
        return true;
    };
    res.link = null; // adopted; the slot frees it now
    p.link = link;
    self.backoff.succeeded(p.idSlice());
    log.info("chooser load: probe connected machine={s}", .{p.idSlice()});
    return true;
}

/// Control-reader thread: park a probe's newest reading. Touches nothing but
/// this probe's guarded fields; the chooser repaints on its own tick.
fn onProbeMetrics(ctx: *anyopaque, host: remote_protocol.HostMetrics) void {
    const p: *Probe = @ptrCast(@alignCast(ctx));
    const self = p.owner orelse return;
    self.mutex.lock();
    defer self.mutex.unlock();
    p.reading = .{ .live = loadOf(host) };
    p.last_ms = std.time.milliTimestamp();
}

fn loadOf(host: remote_protocol.HostMetrics) chooser_load.Load {
    return .{ .cpu_pct = host.cpu_pct, .mem_used = host.mem_used, .mem_total = host.mem_total };
}

/// Free one probe's connection: unsubscribe FIRST, then the transport.
fn dropLink(alloc: Allocator, p: *Probe) void {
    const link = p.link orelse return;
    p.link = null;
    link.conn().unsubscribeMetrics(p);
    link.deinitDestroy(alloc);
    log.info("chooser load: probe link closed machine={s}", .{p.idSlice()});
}

fn stopProbe(self: *ChooserLoad, alloc: Allocator, p: *Probe) void {
    dropLink(alloc, p);
    self.mutex.lock();
    p.* = .{};
    self.mutex.unlock();
}

/// Tear down every probe AND the selected subscription. Idempotent. Must run
/// before the chooser's pool lease is released (the selected subscription
/// rides that connection). Bumping the generation is what makes a dial still in
/// flight free its connection when it lands.
pub fn stopAll(self: *ChooserLoad, alloc: Allocator) void {
    for (&self.probes) |*p| {
        if (p.owner == null) continue;
        self.stopProbe(alloc, p);
    }
    self.gen +%= 1;
    self.stopSelected();
}

// ---------------------------------------------------------------------
// The selected machine
// ---------------------------------------------------------------------

/// Point the selected machine's reading at `conn` (its pooled connection), or
/// at nothing. Idempotent on the same connection and machine.
pub fn retargetSelected(
    self: *ChooserLoad,
    conn: ?*remote_connection.Connection,
    id: ?[]const u8,
) void {
    const want_id = id orelse "";
    if (conn != null and self.selected.conn == conn and
        std.mem.eql(u8, self.selected.idSlice(), want_id)) return;
    self.stopSelected();
    const c = conn orelse return;
    if (want_id.len == 0 or want_id.len > max_id) return;

    self.mutex.lock();
    self.selected.owner = self;
    self.selected.id_len = want_id.len;
    @memcpy(self.selected.id[0..want_id.len], want_id);
    self.selected.reading = .connecting;
    self.selected.last_ms = 0;
    self.mutex.unlock();

    c.subscribeMetrics(chooser_load.interval_ms, &self.selected, onSelectedMetrics) catch |err| {
        log.warn("chooser load: selected subscribe failed machine={s} err={}", .{ want_id, err });
        self.mutex.lock();
        self.selected.reading = .failed;
        self.mutex.unlock();
        return;
    };
    self.selected.conn = c;
    log.info("chooser load: selected machine={s} rides the pooled connection", .{want_id});
}

/// Take the selected subscription off its (still live) connection.
pub fn stopSelected(self: *ChooserLoad) void {
    if (self.selected.conn) |c| c.unsubscribeMetrics(&self.selected);
    self.forgetSelected();
}

/// The pool is freeing the connection: forget it WITHOUT writing to it.
pub fn forgetSelected(self: *ChooserLoad) void {
    self.mutex.lock();
    defer self.mutex.unlock();
    self.selected = .{};
}

fn onSelectedMetrics(ctx: *anyopaque, host: remote_protocol.HostMetrics) void {
    const s: *Selected = @ptrCast(@alignCast(ctx));
    const self = s.owner orelse return;
    self.mutex.lock();
    defer self.mutex.unlock();
    s.reading = .{ .live = loadOf(host) };
    s.last_ms = std.time.milliTimestamp();
}

// ---------------------------------------------------------------------
// What a row shows
// ---------------------------------------------------------------------

/// The reading for relay machine `id`: the selected subscription's when it is
/// the selected machine, else its probe's, else `.none`. A live reading that
/// has gone quiet reads as `.failed` at once, ahead of the tick that retires it.
pub fn readingFor(self: *ChooserLoad, id: []const u8) chooser_load.Reading {
    const now = std.time.milliTimestamp();
    self.mutex.lock();
    defer self.mutex.unlock();
    if (self.selected.owner != null and std.mem.eql(u8, self.selected.idSlice(), id)) {
        return fresh(self.selected.reading, self.selected.last_ms, now);
    }
    for (&self.probes) |*p| {
        if (p.owner != null and std.mem.eql(u8, p.idSlice(), id)) {
            return fresh(p.reading, p.last_ms, now);
        }
    }
    return .none;
}

fn fresh(r: chooser_load.Reading, last_ms: i64, now: i64) chooser_load.Reading {
    return switch (r) {
        .live => if (chooser_load.isStale(now, last_ms)) .failed else r,
        else => r,
    };
}

/// The Local row's reading.
pub fn localReading(self: *const ChooserLoad) chooser_load.Reading {
    const l = self.local orelse return .none;
    return .{ .live = l };
}
