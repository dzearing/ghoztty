//! Coalescing for output-driven renderer wakeups (T3061, audit finding PA-C04).
//!
//! Every output batch the IO thread parses asks the renderer to draw. The
//! renderer builds at most one frame per wakeup, so under a flood (measured by
//! T3059: ~30k batches/s against ~120 frames/s) nearly every request is
//! redundant. On IOCP each one is a PostQueuedCompletionStatus plus a packet
//! the loop dequeues and throws away, and libxev's `Async.notify` takes a
//! guard mutex first. Upstream libxev is not forked; the coalescing lives here.
//!
//! The contract is one flag per renderer wakeup:
//!
//! - a producer (`request`) sets the flag and notifies only when it was CLEAR,
//!   so N requests with no wakeup in between cost one notify;
//! - the renderer (`consume`) clears the flag when it starts BUILDING a
//!   frame, BEFORE that frame reads the terminal. Any output parsed after
//!   that point finds the flag clear and notifies again, so the frame for it
//!   is never lost. Clearing after the read would open exactly the window a
//!   frozen pane needs (T40: a lost wakeup is a pane that stops repainting
//!   until something else wakes it).
//! - a renderer that is woken but builds nothing - its pane is hidden, or the
//!   pace cap holds the frame for a timer - leaves the flag SET (T3298).
//!   Clearing it at the top of every wakeup, as T3061 first did, let a
//!   background-tab flood wake the thread once per output batch for nothing.
//!   The flag is a promise that a frame is still coming, and both of those
//!   keep it: the pace timer builds one, and becoming visible arrives by its
//!   own wakeup and builds one.
//!
//! Both sides use an acq_rel swap: the renderer's clear reads the producer's
//! set and so synchronizes with it, which orders the producer's terminal
//! unlock before the renderer's terminal lock for the frame that follows.
//!
//! Wakeups that do not go through `request` (resize, focus, config, mailbox
//! producers) still notify the Async directly. That is safe: they only ever
//! ADD wakeups. A wakeup does NOT always clear the flag (T3298): it is cleared
//! only when a frame is built, so a hidden or paced pane keeps it set.
//!
//! The mailbox is the other half of that bargain (T4349). Before T3298 every
//! output batch's wakeup drained the renderer mailbox too, so a producer that
//! pushed without notifying - Termio's cursor-blink reset, every 500 ms of
//! output - was drained for free. A hidden pane gets no such wakeups now, so
//! that producer filled the 64-slot mailbox in about 32 s, and the next
//! `.forever` push (the GUI thread's `.visible` when the pane is shown) parked
//! forever. Such producers use `pushBestEffort`, which notifies once the
//! mailbox is half full, and the GUI-side pushes use `pushNotified`, which
//! wakes the renderer before it ever blocks.

const std = @import("std");

pub const Pending = std.atomic.Value(bool);

/// Ask for a render. `notifier` is anything with `notify() !void` (an
/// `xev.Async` in the app, a counter in tests). With no flag the request is
/// passed straight through, which is the behavior before T3061.
///
/// A failed notify clears the flag again so the next request retries it rather
/// than believing a wakeup is already on its way.
///
/// Returns whether a notify was actually posted (for GHOZTTY_PERF telemetry).
pub fn request(pending: ?*Pending, notifier: anytype) !bool {
    const flag = pending orelse {
        try notifier.notify();
        return true;
    };
    if (flag.swap(true, .acq_rel)) return false;
    notifier.notify() catch |err| {
        flag.store(false, .release);
        return err;
    };
    return true;
}

/// Called by the renderer when it starts BUILDING a frame, before that frame
/// reads any state the request was about (T3298 moved it there from the top of
/// the wakeup callback; a wakeup that builds nothing leaves the flag set).
pub fn consume(pending: *Pending) void {
    _ = pending.swap(false, .acq_rel);
}

/// Push a message that may be dropped (T4349), for a producer that does not
/// otherwise wake the renderer. `mailbox` is a `*BlockingQueue`; `notifier`
/// is anything with `notify() !void`. Notifies the renderer directly - not
/// through the coalescing flag, which a hidden pane keeps set - once the
/// mailbox is half full or the push failed, so this producer can never fill
/// the mailbox and starve a `.forever` push behind it. Returns whether it
/// notified.
pub fn pushBestEffort(mailbox: anytype, msg: anytype, notifier: anytype) bool {
    const Q = @TypeOf(mailbox.*);
    const len = mailbox.push(msg, .{ .instant = {} });
    if (len != 0 and len < Q.max_len / 2) return false;
    notifier.notify() catch {};
    return true;
}

/// Push a message that must arrive (T4349): try instantly, and if the mailbox
/// is full, wake the renderer to drain it BEFORE blocking on it. A bare
/// `.forever` push with no notify parks the caller until somebody else wakes
/// the renderer, which for a hidden pane may be never. The same shape as
/// `StreamHandler.rendererMessageWriter`.
pub fn pushNotified(mailbox: anytype, msg: anytype, notifier: anytype) void {
    if (mailbox.push(msg, .{ .instant = {} }) > 0) return;
    notifier.notify() catch {};
    _ = mailbox.push(msg, .{ .forever = {} });
}

const CountingNotifier = struct {
    count: u32 = 0,
    fail: bool = false,

    pub fn notify(self: *CountingNotifier) !void {
        if (self.fail) return error.NotifyFailed;
        self.count += 1;
    }
};

const TestQueue = @import("../datastruct/blocking_queue.zig").BlockingQueue(u8, 64);

/// A renderer that drains the whole mailbox on every wakeup (drainMailbox).
const DrainingNotifier = struct {
    queue: *TestQueue,
    count: u32 = 0,

    pub fn notify(self: *DrainingNotifier) !void {
        self.count += 1;
        while (self.queue.pop()) |_| {}
    }
};

test "a hidden pane's best-effort producer never fills the mailbox (T4349)" {
    // The renderer is never woken by output (hidden, flag held set), so the
    // only wakeups are the ones pushBestEffort posts itself.
    const alloc = std.testing.allocator;
    const q = try TestQueue.create(alloc);
    defer q.destroy(alloc);
    var n: DrainingNotifier = .{ .queue = q };
    var max_len: u32 = 0;
    for (0..10_000) |_| {
        _ = pushBestEffort(q, 1, &n);
        q.mutex.lock();
        const len = q.len;
        q.mutex.unlock();
        max_len = @max(max_len, len);
    }
    try std.testing.expect(max_len < TestQueue.max_len / 2);
    try std.testing.expect(n.count > 0);
    // Room is always left for a message that must arrive.
    try std.testing.expect(q.push(2, .{ .instant = {} }) > 0);
}

test "a best-effort push that finds the mailbox full notifies instead of dropping silently" {
    const alloc = std.testing.allocator;
    const q = try TestQueue.create(alloc);
    defer q.destroy(alloc);
    for (0..TestQueue.max_len) |_| _ = q.push(0, .{ .instant = {} });
    var n: CountingNotifier = .{};
    try std.testing.expect(pushBestEffort(q, 1, &n));
    try std.testing.expectEqual(@as(u32, 1), n.count);
}

test "a must-arrive push into a full mailbox wakes the renderer before it blocks" {
    // Before T4349 this was a bare .forever push: with nobody to drain the
    // mailbox it parked forever (the GUI thread, showing a hidden pane).
    const alloc = std.testing.allocator;
    const q = try TestQueue.create(alloc);
    defer q.destroy(alloc);
    for (0..TestQueue.max_len) |_| _ = q.push(0, .{ .instant = {} });
    var n: DrainingNotifier = .{ .queue = q };
    pushNotified(q, 7, &n);
    try std.testing.expectEqual(@as(u32, 1), n.count);
    try std.testing.expectEqual(@as(?u8, 7), q.pop());
}

test "a must-arrive push with room does not wake the renderer" {
    const alloc = std.testing.allocator;
    const q = try TestQueue.create(alloc);
    defer q.destroy(alloc);
    var n: CountingNotifier = .{};
    pushNotified(q, 7, &n);
    try std.testing.expectEqual(@as(u32, 0), n.count);
}

test "requests with no wakeup in between notify once" {
    var pending: Pending = .init(false);
    var n: CountingNotifier = .{};
    for (0..1000) |_| _ = try request(&pending, &n);
    try std.testing.expectEqual(@as(u32, 1), n.count);
    try std.testing.expect(pending.load(.acquire));
}

test "a request after the wakeup cleared the flag notifies again" {
    var pending: Pending = .init(false);
    var n: CountingNotifier = .{};
    _ = try request(&pending, &n);
    _ = try request(&pending, &n);
    consume(&pending);
    _ = try request(&pending, &n);
    _ = try request(&pending, &n);
    try std.testing.expectEqual(@as(u32, 2), n.count);
}

test "no flag passes every request through" {
    var n: CountingNotifier = .{};
    for (0..5) |_| _ = try request(null, &n);
    try std.testing.expectEqual(@as(u32, 5), n.count);
}

test "a failed notify leaves the flag clear so the next request retries" {
    var pending: Pending = .init(false);
    var n: CountingNotifier = .{ .fail = true };
    try std.testing.expectError(error.NotifyFailed, request(&pending, &n));
    try std.testing.expect(!pending.load(.acquire));
    n.fail = false;
    _ = try request(&pending, &n);
    try std.testing.expectEqual(@as(u32, 1), n.count);
}

test "concurrent producers against a consuming renderer never strand a request" {
    // The renderer consumes one wakeup per notify it was sent. Once every
    // producer has finished and every notify has been consumed, a flag still
    // set would be a request with no wakeup coming: the frozen pane.
    const Shared = struct {
        pending: Pending = .init(false),
        notifies: std.atomic.Value(u32) = .init(0),
        finished: std.atomic.Value(u32) = .init(0),

        pub fn notify(self: *@This()) !void {
            _ = self.notifies.fetchAdd(1, .acq_rel);
        }
    };
    const producers = 4;
    const per = 20_000;
    const Producer = struct {
        fn run(sh: *Shared) void {
            for (0..per) |_| _ = request(&sh.pending, sh) catch unreachable;
            _ = sh.finished.fetchAdd(1, .acq_rel);
        }
    };
    var s: Shared = .{};
    var threads: [producers]std.Thread = undefined;
    // thread-join-audit: array of handles, each joined by the `t.join()` loop below; producers end after `per` requests
    for (&threads) |*t| t.* = try std.Thread.spawn(.{}, Producer.run, .{&s});
    var consumed: u32 = 0;
    while (true) {
        const all_done = s.finished.load(.acquire) == producers;
        if (s.notifies.load(.acquire) > consumed) {
            consumed += 1;
            consume(&s.pending);
        } else if (all_done) break else std.Thread.yield() catch {};
    }
    for (&threads) |*t| t.join();
    try std.testing.expectEqual(s.notifies.load(.acquire), consumed);
    try std.testing.expect(!s.pending.load(.acquire));
    try std.testing.expect(consumed >= 1);
}
