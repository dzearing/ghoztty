//! The Activity Monitor's parked threads for its network work (T3122).
//!
//! Three workers used to `std.Thread.spawn` + `detach` a fresh OS thread per
//! request: the per-card metrics probe (`activity_probe_conn.zig`, which
//! re-dials an unreachable machine on a 30 s..5 min backoff for as long as the
//! panel is open), the source dial (`activity_dial.zig`) and the relay
//! machine-list fetch (`activity_machines.zig`). Every thread the process
//! creates while a GL context is alive strands ~64 KB in the NVIDIA driver
//! (T2644), so each of those requests leaked a little, forever. T2990 moved the
//! 1.5 s sampler onto a `reusable_thread` pool; this is the same cure for the
//! rest of the panel's workers.
//!
//! One pool serves all three: they are all short network requests that post
//! their result to the GUI thread and return, so a thread parked by one kind
//! serves the next request of any kind. The pool grows to the most requests
//! ever in flight at once (one per probing card, plus a dial and a fetch) and
//! parks up to `max_idle` of them; beyond that a thread exits, which costs what
//! the old shape cost and no more.
const std = @import("std");

const reusable_thread = @import("../../os/main.zig").reusable_thread;

var pool: reusable_thread.Pool = .{ .name = "activity-net", .max_idle = 8 };

/// Requests ever handed to the pool. Paired with `threadsCreated` so the
/// acceptance census can see reuse: with fresh threads the two are equal.
var jobs = std.atomic.Value(u32).init(0);

/// Run `f(args...)` on a parked thread and forget it, like the
/// `std.Thread.spawn` + `detach` it replaces. The worker owns its request.
pub fn spawnDetached(comptime f: anytype, args: anytype) std.Thread.SpawnError!void {
    const h = try pool.spawn(f, args);
    h.detach();
    _ = jobs.fetchAdd(1, .monotonic);
}

/// OS threads this pool has ever created.
pub fn threadsCreated() u32 {
    pool.mutex.lock();
    defer pool.mutex.unlock();
    return pool.created;
}

/// Requests this pool has ever run.
pub fn jobsStarted() u32 {
    return jobs.load(.monotonic);
}

const test_util = @import("../../remote/test_util.zig");

test "activity pool reuses its parked thread across detached requests" {
    const Done = struct {
        var ev: std.Thread.ResetEvent = .{};
        fn work(n: *u32) void {
            n.* += 1;
            ev.set();
        }
    };
    var n: u32 = 0;
    const created_before = threadsCreated();
    const jobs_before = jobsStarted();
    for (0..5) |_| {
        Done.ev.reset();
        try spawnDetached(Done.work, .{&n});
        Done.ev.wait();
        // Let the worker re-park before the next request, so the count below
        // measures reuse rather than the scheduler.
        var deadline = test_util.Deadline.start("the activity pool's worker to park again");
        while (pool.idleCount() == 0) {
            if (deadline.expired()) return error.Timeout;
            std.Thread.sleep(std.time.ns_per_ms);
        }
    }
    try std.testing.expectEqual(@as(u32, 5), n);
    try std.testing.expectEqual(jobs_before + 5, jobsStarted());
    try std.testing.expect(threadsCreated() - created_before <= 1);
}
