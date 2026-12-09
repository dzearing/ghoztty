//! The session-layout manifest's DISK half, off the UI thread (T3106; Mac
//! 2a4388ee4).
//!
//! `App.syncSessionLayout` captures the live topology on the UI thread — it has
//! to, every window and pane it reads lives there — and used to WRITE it there
//! too: a temp file, a `FlushFileBuffers`, and a publish rename whose retry loop
//! may sleep up to five seconds on a contended rename (`atomic_write`, T508).
//! Every banner change, tab, split, rename and frame change paid that on the
//! thread that has to repaint.
//!
//! This owns the disk half instead: one background thread and ONE pending slot.
//!
//!   * **Latest wins.** A job submitted while another is still pending REPLACES
//!     it (the superseded body is freed unwritten). The manifest is a snapshot,
//!     not a log: the only body worth writing is the newest one, so a burst of
//!     banner changes costs one write, not one per change.
//!   * **Ordered.** A delete (persistence turned off, nothing left to restore)
//!     goes through the same slot, so it can never be overtaken by an older
//!     write that resurrects the file it just removed.
//!   * **Flushed at quit.** `flush` blocks until the slot is empty AND nothing
//!     is in flight. The quit and session-end paths call it after their final
//!     capture, because both can end the process (`std.process.exit`) the moment
//!     they return.
//!   * **Failures are reported, not remembered as success.** The caller skips a
//!     capture whose body matches the last one it SUBMITTED. A job that did not
//!     land latches `failed`, and `takeFailure` hands that to the next capture so
//!     it writes again instead of skipping a body that never reached disk — the
//!     same rule `session_layout.writeIfChanged` kept synchronously.
//!
//! The disk operation itself is a `Sink` so the threading is unit tested without
//! touching a file (`session_layout.persistJob` is the production sink). If the
//! thread cannot be spawned the job runs inline, exactly the pre-T3106 path.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// One unit of disk work. Both slices are owned by the job (allocated from the
/// writer's allocator) and freed by the writer once it is done with them.
pub const Job = struct {
    path: []u8,
    /// The body to publish atomically at `path`; null deletes `path`.
    body: ?[]u8,

    fn deinit(self: Job, alloc: Allocator) void {
        alloc.free(self.path);
        if (self.body) |b| alloc.free(b);
    }
};

/// Performs a job; returns whether it LANDED (a delete of a missing file has).
/// Runs on the writer thread, so it must not touch UI state.
pub const Sink = *const fn (alloc: Allocator, job: Job) bool;

pub const LayoutWriter = struct {
    alloc: Allocator,
    sink: Sink,

    mutex: std.Thread.Mutex = .{},
    /// Signalled when a job is queued or `stop` is set.
    work: std.Thread.Condition = .{},
    /// Signalled whenever the writer goes idle (nothing pending, nothing in flight).
    idle: std.Thread.Condition = .{},

    pending: ?Job = null,
    busy: bool = false,
    stop: bool = false,
    failed: bool = false,
    thread: ?std.Thread = null,

    /// Jobs a newer submission replaced before they were written. Diagnostics
    /// and tests: it is the latest-wins rule, counted.
    superseded: u64 = 0,
    /// Jobs the sink ran.
    performed: u64 = 0,

    pub fn init(alloc: Allocator, sink: Sink) LayoutWriter {
        return .{ .alloc = alloc, .sink = sink };
    }

    /// Queue `job`, replacing any job still pending. Takes ownership of the
    /// job's slices. Never blocks on disk I/O.
    pub fn submit(self: *LayoutWriter, job: Job) void {
        self.mutex.lock();
        if (self.stop) {
            // Torn down already: nothing would ever write it.
            self.mutex.unlock();
            job.deinit(self.alloc);
            return;
        }
        if (self.thread == null) {
            // The thread serializes nothing itself: it hands a finished body
            // to the atomic write, so a small stack is plenty (T3075 rule:
            // every spawn names its stack).
            self.thread = std.Thread.spawn(.{ .stack_size = 256 * 1024 }, run, .{self}) catch null;
            if (self.thread == null) {
                // No thread to hand it to: do it here, the pre-T3106 way.
                self.mutex.unlock();
                self.perform(job);
                return;
            }
        }
        if (self.pending) |old| {
            old.deinit(self.alloc);
            self.superseded += 1;
        }
        self.pending = job;
        self.mutex.unlock();
        self.work.signal();
    }

    /// Block until every submitted job has been written (or failed). Called at
    /// quit / session end, after the final capture.
    pub fn flush(self: *LayoutWriter) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        while (self.pending != null or self.busy) self.idle.wait(&self.mutex);
    }

    /// Whether a job failed to land since the last call; clears the latch.
    pub fn takeFailure(self: *LayoutWriter) bool {
        self.mutex.lock();
        defer self.mutex.unlock();
        const f = self.failed;
        self.failed = false;
        return f;
    }

    /// Flush, then stop and join the thread. Safe to call more than once.
    pub fn deinit(self: *LayoutWriter) void {
        self.flush();
        self.mutex.lock();
        self.stop = true;
        const t = self.thread;
        self.thread = null;
        self.mutex.unlock();
        self.work.broadcast();
        if (t) |th| th.join();
    }

    fn perform(self: *LayoutWriter, job: Job) void {
        const landed = self.sink(self.alloc, job);
        job.deinit(self.alloc);
        self.mutex.lock();
        self.performed += 1;
        if (!landed) self.failed = true;
        self.mutex.unlock();
    }

    fn run(self: *LayoutWriter) void {
        self.mutex.lock();
        while (true) {
            while (self.pending == null and !self.stop) self.work.wait(&self.mutex);
            const job = self.pending orelse break; // stop, and nothing left
            self.pending = null;
            self.busy = true;
            self.mutex.unlock();

            const landed = self.sink(self.alloc, job);
            job.deinit(self.alloc);

            self.mutex.lock();
            self.busy = false;
            self.performed += 1;
            if (!landed) self.failed = true;
            if (self.pending == null) self.idle.broadcast();
        }
        self.mutex.unlock();
    }
};

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

const testing = std.testing;

/// A sink that records what reached "disk", optionally holding every write on
/// a gate so a test can pile submissions up behind an in-flight one.
const TestDisk = struct {
    var mutex: std.Thread.Mutex = .{};
    var gate: std.Thread.ResetEvent = .{};
    var entered: std.Thread.ResetEvent = .{};
    var gated: bool = false;
    var fail_next: bool = false;
    var last_body: [64]u8 = undefined;
    var last_len: usize = 0;
    var deleted: bool = false;
    var writes: usize = 0;

    fn reset() void {
        gate.reset();
        entered.reset();
        gated = false;
        fail_next = false;
        last_len = 0;
        deleted = false;
        writes = 0;
    }

    fn sink(_: Allocator, job: Job) bool {
        entered.set();
        if (gated) gate.wait();
        mutex.lock();
        defer mutex.unlock();
        if (fail_next) {
            fail_next = false;
            return false;
        }
        if (job.body) |b| {
            @memcpy(last_body[0..b.len], b);
            last_len = b.len;
            deleted = false;
        } else {
            deleted = true;
        }
        writes += 1;
        return true;
    }

    fn last() []const u8 {
        return last_body[0..last_len];
    }
};

fn testJob(alloc: Allocator, body: ?[]const u8) !Job {
    return .{
        .path = try alloc.dupe(u8, "session-layout-test.json"),
        .body = if (body) |b| try alloc.dupe(u8, b) else null,
    };
}

test "T3106: a submitted body reaches disk once flushed" {
    TestDisk.reset();
    var w = LayoutWriter.init(testing.allocator, TestDisk.sink);
    defer w.deinit();

    w.submit(try testJob(testing.allocator, "one"));
    w.flush();
    try testing.expectEqualStrings("one", TestDisk.last());
    try testing.expectEqual(@as(usize, 1), TestDisk.writes);
    try testing.expect(!w.takeFailure());
}

test "T3106: latest wins - a burst behind an in-flight write costs one more write, the newest" {
    TestDisk.reset();
    TestDisk.gated = true;
    var w = LayoutWriter.init(testing.allocator, TestDisk.sink);
    defer w.deinit();

    // The first write is held on the gate, in flight.
    w.submit(try testJob(testing.allocator, "first"));
    TestDisk.entered.wait();
    // Five banner changes land while it is stuck: each replaces the last.
    w.submit(try testJob(testing.allocator, "b1"));
    w.submit(try testJob(testing.allocator, "b2"));
    w.submit(try testJob(testing.allocator, "b3"));
    w.submit(try testJob(testing.allocator, "b4"));
    w.submit(try testJob(testing.allocator, "b5"));
    try testing.expectEqual(@as(u64, 4), w.superseded);

    TestDisk.gated = false;
    TestDisk.gate.set();
    w.flush();
    try testing.expectEqualStrings("b5", TestDisk.last());
    try testing.expectEqual(@as(usize, 2), TestDisk.writes);
}

test "T3106: a delete is ordered behind the write it follows, never overtaken" {
    TestDisk.reset();
    var w = LayoutWriter.init(testing.allocator, TestDisk.sink);
    defer w.deinit();

    w.submit(try testJob(testing.allocator, "body"));
    w.submit(try testJob(testing.allocator, null));
    w.flush();
    try testing.expect(TestDisk.deleted);
}

test "T3106: a write that did not land is reported once, so the next capture rewrites" {
    TestDisk.reset();
    TestDisk.fail_next = true;
    var w = LayoutWriter.init(testing.allocator, TestDisk.sink);
    defer w.deinit();

    w.submit(try testJob(testing.allocator, "lost"));
    w.flush();
    try testing.expect(w.takeFailure());
    try testing.expect(!w.takeFailure());
    try testing.expectEqual(@as(usize, 0), TestDisk.writes);
}

test "T3106: flush with nothing submitted returns, and deinit is idempotent" {
    TestDisk.reset();
    var w = LayoutWriter.init(testing.allocator, TestDisk.sink);
    w.flush();
    w.deinit();
    w.deinit();
    // A job submitted after teardown is dropped (freed), not leaked or written.
    w.submit(try testJob(testing.allocator, "late"));
    try testing.expectEqual(@as(usize, 0), TestDisk.writes);
}
