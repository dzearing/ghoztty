//! Who frees a worker job when its pane closes mid-job (T3311, PA-V31).
//!
//! A viewer pane's document read, picture decode and resource read run on
//! pooled workers. Closing the pane used to JOIN them on the GUI thread, so a
//! read of a slow or dead network path held the close - and every terminal in
//! the window - until the file system answered. That is the freeze the
//! workers were added to remove (T3224, T3245), moved from the open to the
//! close.
//!
//! Now the close does not wait. Each job carries one of these. The worker
//! calls `workerDone` when its work returns, the closing pane calls
//! `abandon`, and the atomic swap says which side got there first:
//!
//! - the pane first: the worker is still busy. The pane detaches its thread
//!   handle and forgets the job; the worker sees `abandoned`, skips its
//!   completion post (the window is going) and frees the job itself.
//! - the worker first: the job is finished and the worker is only posting.
//!   The pane joins (which returns at once) and frees the job as before.
//!
//! Exactly one side frees the job either way. Anything that must happen on
//! the GUI thread - completing a WebView2 deferral, releasing its args - is
//! done by the pane BEFORE it abandons, on fields the worker never reads.
const std = @import("std");

pub const Handoff = struct {
    state: std.atomic.Value(u8) = .init(running),

    const running: u8 = 0;
    const done: u8 = 1;
    const abandoned: u8 = 2;

    /// The worker's work returned. True means the pane has already let go:
    /// the worker owns the job now, posts nothing and frees it.
    pub fn workerDone(self: *Handoff) bool {
        return self.state.swap(done, .acq_rel) == abandoned;
    }

    /// The pane is closing. True means the worker is still running and will
    /// free the job: detach, do not join. False means the work already
    /// returned: join (immediate) and free the job here.
    pub fn abandon(self: *Handoff) bool {
        return self.state.swap(abandoned, .acq_rel) == running;
    }
};

/// Jobs freed by a worker after their pane let go, process-wide. Tests wait
/// on it; the log can read it.
pub var abandoned_freed: std.atomic.Value(u32) = .init(0);
/// Jobs a pane has let go of that their worker has not freed yet. A test that
/// closes a pane under its leak-checked allocator waits for this to reach 0
/// (`waitIdle`) before it ends, or the checker would count a job still being
/// read as leaked.
pub var outstanding: std.atomic.Value(u32) = .init(0);

/// The pane side, BEFORE it lets go: the worker may free the job the moment
/// `abandon` returns, so the count goes up first.
pub fn noteAbandoned() void {
    _ = outstanding.fetchAdd(1, .acq_rel);
}

/// The pane side, when `abandon` said the worker had already finished.
pub fn cancelAbandoned() void {
    _ = outstanding.fetchSub(1, .acq_rel);
}

/// The worker side: an abandoned job (and whatever it owned) is gone.
pub fn noteAbandonedFreed() void {
    noteFreedBatch(1);
}

/// The worker side for a hand-off that carried `jobs` jobs at once (a
/// resource queue's core, which may hold none if the close came before the
/// worker took one). Counted after everything is freed.
pub fn noteFreedBatch(jobs: u32) void {
    _ = abandoned_freed.fetchAdd(jobs, .acq_rel);
    _ = outstanding.fetchSub(1, .acq_rel);
}

/// Wait up to `timeout_ms` for every abandoned job to be freed. Tests only.
pub fn waitIdle(timeout_ms: u32) bool {
    var waited: u32 = 0;
    while (outstanding.load(.acquire) != 0) {
        if (waited >= timeout_ms) return false;
        std.Thread.sleep(5 * std.time.ns_per_ms);
        waited += 5;
    }
    return true;
}

/// Wait up to `timeout_ms` for `abandoned_freed` to reach `want`. Tests only:
/// a detached job is freed on its worker, after the test's own `deinit`.
pub fn waitFreed(want: u32, timeout_ms: u32) bool {
    var waited: u32 = 0;
    while (abandoned_freed.load(.acquire) < want) {
        if (waited >= timeout_ms) return false;
        std.Thread.sleep(5 * std.time.ns_per_ms);
        waited += 5;
    }
    return true;
}

test "worker_handoff: the pane first means the worker frees the job" {
    var h: Handoff = .{};
    try std.testing.expect(h.abandon());
    try std.testing.expect(h.workerDone());
}

test "worker_handoff: the worker first means the pane frees the job" {
    var h: Handoff = .{};
    try std.testing.expect(!h.workerDone());
    try std.testing.expect(!h.abandon());
}
