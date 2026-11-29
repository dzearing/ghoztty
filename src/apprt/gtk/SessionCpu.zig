//! The GTK machine chooser's live per-session CPU (T3812) - win32's
//! `SessionCpuProbe.zig` (T462, T813), Mac's `SessionCPUProbe.swift`.
//!
//! The agent PUSHES one `session_cpu` frame per cadence it chose (it floors
//! what we ask for and stretches it under its own load), so the meter costs
//! the far machine nothing the agent did not agree to. Every rule about how
//! a reading becomes a meter - the one-core bar, the 40% warn tone, the
//! whole-percent number, the hover sentence, the staleness window - is
//! win32's pure `chooser_cpu.zig`, shared as-is, so the three seats cannot
//! drift.
//!
//! One subscription, following the SELECTED machine, on a connection this
//! never owns: the local agent's shared one, or the warm one `MachinePool`
//! holds for the chooser's lease (T3811). Exactly `RosterPush`'s shape, and
//! retargeted at the same points. An agent that never advertised
//! `capability.session_cpu` makes `subscribeSessionCpu` return
//! `error.Unsupported` (an unknown opcode is fatal framing to it): no meter
//! column at all, never a stale or invented number.
//!
//! A stream can die with its connection nominally up (T813): `supported()`
//! goes false once the newest frame is older than the agent's own cadence
//! allows (`chooser_cpu.isStale`), so the column is taken away rather than
//! freezing the last readings on screen, and comes back with the next frame.
//!
//! Threading: the handler runs on the connection's control-reader thread,
//! copies the borrowed rows into `store` (its own mutex) and wakes the GTK
//! main thread through `g_idle_add`, tagged with the chooser id so a
//! chooser that closed in the meantime matches nothing.
const SessionCpu = @This();

const std = @import("std");
const wk = @import("webkit.zig");
const connection = @import("../../remote/connection.zig");
const protocol = @import("../../remote/protocol.zig");
const chooser_cpu = @import("../win32/chooser_cpu.zig");

const log = std.log.scoped(.gtk_chooser);

/// The cadence we ASK for (Mac's and win32's); the agent decides.
pub const requested_interval_ms: u32 = chooser_cpu.default_interval_ms;

store: chooser_cpu.Store = .{},
/// Borrowed; nulled the moment its owner says it is going away.
conn: ?*connection.Connection = null,
/// False after the peer refused the stream (`error.Unsupported`).
peer_supports: bool = true,
/// Who the wake-up is for. Written before subscribing, read by the handler.
chooser_id: u64 = 0,
/// Runs on the main thread with the chooser id as its data.
on_frame: ?*const fn (?*anyopaque) callconv(.c) c_int = null,

/// Whether the meter column is reserved and drawn: a peer that serves the
/// stream, a live subscription on it, and frames still arriving.
pub fn supported(self: *SessionCpu) bool {
    if (!self.peer_supports or self.conn == null) return false;
    return !self.store.stale(std.time.milliTimestamp());
}

/// This session's newest reading, or null (no column, or the last frame did
/// not name it - a dead session has no tree to roll up).
pub fn get(self: *SessionCpu, id: []const u8) ?f32 {
    if (!self.supported()) return null;
    return self.store.get(id);
}

/// The cadence the AGENT chose, or 0 before the first frame. The meter's
/// tooltip says when it has been stretched (T812).
pub fn intervalMs(self: *SessionCpu) u32 {
    if (!self.supported()) return 0;
    return self.store.intervalMs();
}

pub fn frames(self: *SessionCpu) u64 {
    return self.store.frameCount();
}

/// Point the subscription at `conn` (null: nothing to ride). The same live
/// connection twice keeps the subscription and its readings. Returns true
/// when `supported()` moved, i.e. the column appeared or went.
pub fn retarget(
    self: *SessionCpu,
    chooser_id: u64,
    on_frame: *const fn (?*anyopaque) callconv(.c) c_int,
    conn: ?*connection.Connection,
) bool {
    if (self.conn == conn and conn != null) return false;
    const was = self.supported();
    self.stop();
    const c = conn orelse return was != self.supported();
    // Identity BEFORE subscribing: the first frame can land at once.
    self.chooser_id = chooser_id;
    self.on_frame = on_frame;
    c.subscribeSessionCpu(requested_interval_ms, self, onCpu) catch |err| {
        self.peer_supports = false;
        log.info("chooser cpu: no per-session CPU stream from this agent err={}", .{err});
        return was != self.supported();
    };
    self.conn = c;
    self.peer_supports = true;
    log.info("chooser cpu: subscribed interval_hint={d}ms", .{requested_interval_ms});
    return was != self.supported();
}

/// Unsubscribe (no handler runs after this returns) and forget every
/// reading: a reading is a statement about ONE agent. Must run BEFORE the
/// pool lease is released - the pool may free the connection with it.
pub fn stop(self: *SessionCpu) void {
    if (self.conn) |c| c.unsubscribeSessionCpu();
    self.conn = null;
    self.store.reset();
    self.peer_supports = true;
}

/// The owner is freeing the connection: forget it WITHOUT writing to it.
pub fn forget(self: *SessionCpu) void {
    self.conn = null;
    self.store.reset();
    self.peer_supports = true;
}

/// Control-reader thread: copy the BORROWED rows, wake the main thread.
/// Touches no GTK state. The log line is the acceptance oracle (win32's
/// exact wording): what ARRIVED, with the cadence the agent chose.
fn onCpu(ctx: *anyopaque, rows: []const protocol.SessionCpuRow, interval_ms: u32) void {
    const self: *SessionCpu = @ptrCast(@alignCast(ctx));
    var ids: [chooser_cpu.max_rows][]const u8 = undefined;
    var pcts: [chooser_cpu.max_rows]f32 = undefined;
    var n: usize = 0;
    for (rows) |r| {
        if (n >= ids.len) break;
        ids[n] = r.id;
        pcts[n] = r.cpu_pct;
        n += 1;
    }
    self.store.ingest(ids[0..n], pcts[0..n], interval_ms);

    var buf: [512]u8 = undefined;
    var fbs = std.io.fixedBufferStream(&buf);
    const w = fbs.writer();
    for (ids[0..@min(n, 8)], pcts[0..@min(n, 8)], 0..) |id, pct, i| {
        w.print("{s}{s}={d:.1}", .{ if (i == 0) "" else " ", id, pct }) catch break;
    }
    log.info("chooser cpu: frame rows={d} interval_ms={d} [{s}]", .{ n, interval_ms, buf[0..fbs.pos] });
    if (self.on_frame) |f| _ = wk.g_idle_add(f, @ptrFromInt(self.chooser_id));
}
