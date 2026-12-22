const server = @import("server.zig");

const std = @import("std");
const thread_stack = @import("../../os/thread_stack.zig");
const builtin = @import("builtin");
const protocol = @import("../protocol.zig");
const session = @import("session.zig");
const metrics = @import("metrics.zig");
const proc = @import("proc.zig");
const viewer_grants_mod = @import("viewer_grants.zig");
const web_tunnel_mod = @import("web_tunnel.zig");
const descendants = @import("descendants.zig");
const proc_control = @import("proc_control.zig");
const relay_perf = @import("relay_perf.zig");
const server_io = @import("server_io.zig");
const server_open_attach = @import("server_open_attach.zig");
const server_session_verbs = @import("server_session_verbs.zig");
const server_roster = @import("server_roster.zig");
const server_relaunch = @import("server_relaunch.zig");
const waitUntil = @import("test_util.zig").waitUntil;

const Server = server.Server;

// --- Host metrics push (§9.3) --------------------------------------------

/// `METRICS_SUB`: record the requested interval and lazily spawn the pump thread
/// (one per connection). A re-subscription just updates the interval; the running
/// pump picks it up on its next loop. A malformed payload is ignored (untrusted).
pub fn handleMetricsSub(self: *Server, payload: []const u8) void {
    var parsed = protocol.parseJson(protocol.MetricsSub, self.alloc, payload) catch return;
    defer parsed.deinit();
    // Clamp to a sane floor so a hostile/zero interval can't busy-spin the pump.
    const interval = @max(parsed.value.interval_ms, 50);

    // The spawn and the handle assignment happen UNDER the mutex, together
    // with the stop flag they pair with. Assigning outside it (as this used
    // to) let `stopMetricsPump` read a still-null handle, skip the join, and
    // leave a pump running past the Server's death — see `pumps_closed`.
    self.metrics_mutex.lock();
    defer self.metrics_mutex.unlock();
    self.metrics_interval_ms = interval;
    self.metrics_cond.signal(); // wake an existing pump to pick up a new interval
    if (self.metrics_thread != null) return;
    if (self.pumps_closed.load(.acquire)) return;
    self.metrics_stop = false;
    self.metrics_thread = std.Thread.spawn(thread_stack.config, metricsPumpLoop, .{self}) catch null;
}

/// `METRICS_UNSUB`: stop + join the pump (idempotent).
pub fn handleMetricsUnsub(self: *Server) void {
    self.stopMetricsPump();
}

/// Signal the pump to stop, wake its timed wait, and join it. Idempotent and
/// safe to call with no pump running. Called by `metrics_unsub` and `shutdown`.
pub fn stopMetricsPump(self: *Server) void {
    self.metrics_mutex.lock();
    self.metrics_stop = true;
    self.metrics_interval_ms = 0;
    self.metrics_cond.signal();
    // TAKE the handle under the lock: exactly one caller can ever see it, so
    // two concurrent stops cannot both join the same thread and a concurrent
    // sub cannot slip a new one in behind us.
    const t = self.metrics_thread;
    self.metrics_thread = null;
    self.metrics_mutex.unlock();
    if (t) |th| th.join();
}

/// The metrics pump: own a `metrics.Sampler`, and until stopped, sample the host
/// and push a `metrics` frame on the control channel, then wait `interval_ms`
/// (a timed cond wait so stop wakes us immediately). Exits on stop or `closed`.
pub fn metricsPumpLoop(self: *Server) void {
    var sampler = metrics.Sampler.init();
    while (true) {
        // Snapshot the interval + stop flag under the lock.
        self.metrics_mutex.lock();
        if (self.metrics_stop or self.closed) {
            self.metrics_mutex.unlock();
            return;
        }
        const interval_ms = self.metrics_interval_ms;
        self.metrics_mutex.unlock();

        const host = sampler.sample();
        self.sendJson(.metrics, protocol.control_channel, protocol.Metrics{
            .host = host,
        }) catch {};

        // Timed wait: wake early if stop is signalled mid-interval.
        self.metrics_mutex.lock();
        if (!self.metrics_stop and !self.closed) {
            self.metrics_cond.timedWait(
                &self.metrics_mutex,
                @as(u64, interval_ms) * std.time.ns_per_ms,
            ) catch {};
        }
        const stop = self.metrics_stop or self.closed;
        self.metrics_mutex.unlock();
        if (stop) return;
    }
}

// --- Per-session CPU push stream (`session_cpu`) --------------------------

/// The cadence the agent actually uses for the per-session CPU stream.
///
/// The client's `requested_ms` is a HINT, not a mandate. This is a push
/// stream precisely so the machine doing the work decides how much work to
/// do: the chooser has no idea whether the agent is idle or pinned, and a
/// fixed client-side poll would hammer a box exactly when it can least
/// afford it.
///
/// So: clamp up to a floor (a hostile or zero interval must not busy-spin the
/// pump), then stretch under load, then cap. The cap matters as much as the
/// backoff — a throttle with no ceiling silently becomes a hang, and the
/// client is told the real interval in every frame so it can distinguish a
/// slow stream from a dead one.
pub fn throttledIntervalMs(requested_ms: u32, host_cpu_pct: f32) u32 {
    const floor_ms: u32 = 500;
    const cap_ms: u32 = 10_000;
    var v: u32 = @max(requested_ms, floor_ms);
    if (host_cpu_pct >= 85) {
        v *|= 4;
    } else if (host_cpu_pct >= 60) {
        v *|= 2;
    }
    return @min(v, cap_ms);
}

/// `SESSION_CPU_SUB`: start (or re-interval) the per-session CPU pump.
///
/// The spawn happens UNDER `session_cpu_mutex`, together with the
/// `thread == null` test it depends on. Outside the lock, a concurrent
/// `stopSessionCpuPump` could read the handle between the test and the
/// assignment and either miss the new pump (it outlives the Server) or race
/// the store. Spawning while holding the mutex does not deadlock: the new
/// thread's first act is to take the same mutex, so it simply waits for the
/// unlock below.
pub fn handleSessionCpuSub(self: *Server, payload: []const u8) void {
    var parsed = protocol.parseJson(protocol.SessionCpuSub, self.alloc, payload) catch return;
    defer parsed.deinit();

    // Spawn + assign under the mutex, and never after shutdown latched
    // `pumps_closed` — same lifetime discipline as the metrics pump.
    self.session_cpu_mutex.lock();
    defer self.session_cpu_mutex.unlock();
    self.session_cpu_interval_ms = parsed.value.interval_ms;
    self.session_cpu_cond.broadcast(); // wake an existing pump for the new hint
    if (self.session_cpu_thread != null) return;
    if (self.pumps_closed.load(.acquire)) return;

    // A fresh pump gets a fresh generation, so any PREDECESSOR still winding
    // down exits on its own even though `stop` has just gone back to false.
    self.session_cpu_generation +%= 1;
    self.session_cpu_stop = false;
    self.session_cpu_thread = std.Thread.spawn(
        thread_stack.config,
        sessionCpuPumpLoop,
        .{ self, self.session_cpu_generation },
    ) catch null;
}

/// `SESSION_CPU_UNSUB`: stop + join the pump (idempotent).
pub fn handleSessionCpuUnsub(self: *Server) void {
    self.stopSessionCpuPump();
}

/// Signal the per-session CPU pump to stop, wake its timed wait, and join it.
/// Idempotent and safe with no pump running. Called by `session_cpu_unsub` and
/// `shutdown` — the pump MUST NOT outlive the Server.
///
/// The handle is TAKEN under the mutex and joined outside it. Both halves
/// matter:
///
///   * Taking it under the lock means two concurrent stoppers cannot both see
///     the same non-null handle. `Thread.join` on an already-joined handle
///     returns `EINVAL`, which std maps to `unreachable` — an agent PANIC, in a
///     process whose whole job is to outlive the app. The two stoppers are
///     real and adjacent: `session_cpu_unsub` arrives on the control-reader
///     thread while `shutdown` runs on the serve thread, which is exactly what
///     a client does when it unsubscribes and then drops the connection.
///   * Joining outside the lock is required for progress: the pump takes this
///     same mutex every iteration, so joining while holding it would deadlock.
pub fn stopSessionCpuPump(self: *Server) void {
    self.session_cpu_mutex.lock();
    self.session_cpu_stop = true;
    self.session_cpu_interval_ms = 0;
    // Retire this generation too, so a pump that somehow misses the `stop`
    // flag (a re-subscribe flipping it back to false before the old pump has
    // observed it) still terminates.
    self.session_cpu_generation +%= 1;
    const thread = self.session_cpu_thread;
    self.session_cpu_thread = null;
    // `broadcast`, not `signal`: during a stop/re-subscribe overlap there can
    // briefly be two pumps waiting, and waking only one leaves the other
    // sleeping out its full interval before it notices it must exit.
    self.session_cpu_cond.broadcast();
    self.session_cpu_mutex.unlock();
    if (thread) |t| t.join();
}

/// The per-session CPU pump: sample the process table, roll each session's
/// whole subtree up into one number, push a `session_cpu` frame, wait, repeat.
///
/// Owns its OWN `ProcSampler`, deliberately. Per-process CPU% is a delta
/// against per-pid baselines that each `sample()` REPLACES, so sharing the
/// Server's request/reply `proc_sampler` would make this pump and `proc_list`
/// silently destroy each other's deltas whenever their timings interleaved —
/// the exact bug that made the local activity monitor report 0% for every row.
/// `metricsPumpLoop` owns its own `metrics.Sampler` for the same reason.
///
/// `generation` is the pump's identity. A stop retires the generation, so a
/// pump whose `stop` flag was flipped back to false by a re-subscribe landing
/// before it woke still exits — otherwise it would keep pushing frames beside
/// its replacement, and the `join` waiting on it would never return.
pub fn sessionCpuPumpLoop(self: *Server, generation: u64) void {
    var sampler = proc.ProcSampler.init(self.alloc);
    defer sampler.deinit();
    var host_sampler = metrics.Sampler.init();

    while (true) {
        self.session_cpu_mutex.lock();
        if (self.session_cpu_stop or self.closed or
            self.session_cpu_generation != generation)
        {
            self.session_cpu_mutex.unlock();
            return;
        }
        const requested = self.session_cpu_interval_ms;
        self.session_cpu_mutex.unlock();

        // How loaded are we? This decides the cadence, so sample it first.
        const host = host_sampler.sample();
        const interval_ms = throttledIntervalMs(requested, host.cpu_pct);

        self.pushSessionCpu(&sampler, interval_ms);

        self.session_cpu_mutex.lock();
        if (!self.session_cpu_stop and !self.closed and
            self.session_cpu_generation == generation)
        {
            self.session_cpu_cond.timedWait(
                &self.session_cpu_mutex,
                @as(u64, interval_ms) * std.time.ns_per_ms,
            ) catch {};
        }
        const stop = self.session_cpu_stop or self.closed or
            self.session_cpu_generation != generation;
        self.session_cpu_mutex.unlock();
        if (stop) return;
    }
}

/// One pump iteration: enumerate, roll up per session, send. Split out of the
/// loop so every allocation is scoped to a single arena that dies here.
pub fn pushSessionCpu(self: *Server, sampler: *proc.ProcSampler, interval_ms: u32) void {
    var arena = std.heap.ArenaAllocator.init(self.alloc);
    defer arena.deinit();
    const aa = arena.allocator();

    var procs: std.ArrayListUnmanaged(protocol.Proc) = .empty;
    // The enumeration runs UNLOCKED — it queries the whole machine and touches
    // no session-store state (same discipline as `handleProcList`).
    _ = sampler.sample(aa, &procs, 0) catch return;

    // Snapshot session id + root pid under the store lock, copying the ids into
    // the arena. We must NOT hold the store mutex across the socket write, and
    // `id_str` lives on a session that could be reaped the moment we let go.
    var ids: std.ArrayListUnmanaged([]const u8) = .empty;
    var roots: std.ArrayListUnmanaged(i64) = .empty;
    {
        self.store.mutex.lock();
        defer self.store.mutex.unlock();
        var it = self.store.table.by_id.valueIterator();
        while (it.next()) |sp| {
            const s = sp.*;
            // A dead session has no tree to roll up; reporting 0 for it would
            // be indistinguishable from an idle live one.
            if (!s.alive) continue;
            const id = aa.dupe(u8, s.id_str[0..]) catch break;
            ids.append(aa, id) catch break;
            roots.append(aa, s.pid) catch break;
        }
    }
    // NOTE: an empty roster still sends a frame. Skipping the push would mean
    // the client cannot tell a live-but-idle stream from a dead one, and — worse
    // — a client that had sessions and now has none would keep rendering the
    // last roster forever, because nothing ever told it they went away.
    const totals = aa.alloc(f32, roots.items.len) catch return;
    proc.rollUpByRoot(aa, procs.items, roots.items, totals);

    const rows = aa.alloc(protocol.SessionCpuRow, ids.items.len) catch return;
    for (ids.items, totals, 0..) |id, cpu, i| {
        rows[i] = .{ .id = id, .cpu_pct = cpu };
    }

    self.sendJson(.session_cpu, protocol.control_channel, protocol.SessionCpu{
        .interval_ms = interval_ms,
        .sessions = rows,
    }) catch {};
}
