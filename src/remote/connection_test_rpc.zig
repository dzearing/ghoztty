//! connection.zig's RPC and input tests (T4475): the process-snapshot,
//! kill and spawn round-trips, closeSession and its timeout and capability
//! refusal, OPEN timeouts and cancellation, concurrent OPENs, and writeInput
//! with the T3028 outbound queue bound. Test-only: connection.zig pulls this
//! file into its `test { }` block, and the lifecycle harness it drives lives
//! in connection_test_harness.zig.

const connection = @import("connection.zig");

const std = @import("std");
const protocol = @import("protocol.zig");
const test_util = @import("test_util.zig");
const test_harness = @import("connection_test_harness.zig");

const Connection = connection.Connection;
const LifecycleHarness = test_harness.LifecycleHarness;
const Pane = connection.Pane;
const RpcCanceller = connection.RpcCanceller;
const testing = std.testing;

test "requestProcSnapshot: owned deep copy round-trips and frees clean" {
    const alloc = testing.allocator;
    const h = try LifecycleHarness.create(alloc);
    defer h.destroy();
    const a = h.configure();
    try h.start();

    var snap = try h.conn.requestProcSnapshot(null, 25, 2 * std.time.ns_per_s);
    defer snap.deinit(); // testing.allocator flags any leak in the owned copy

    try testing.expect(a.saw_proc_list.load(.monotonic));
    try testing.expect(snap.truncated);
    try testing.expectEqual(@as(u32, 8), snap.host.ncpu);
    try testing.expectEqual(@as(f32, 7.5), snap.host.cpu_pct);
    try testing.expectEqual(@as(usize, 2), snap.procs.len);

    // First row: pid 1 init, owned strings duped out of the parsed arena.
    try testing.expectEqual(@as(i64, 1), snap.procs[0].pid);
    try testing.expectEqualStrings("init", snap.procs[0].name);
    try testing.expectEqualStrings("root", snap.procs[0].user.?);
    try testing.expect(snap.procs[0].cmd == null);

    // Second row: pid 4242, with a cmd string.
    try testing.expectEqual(@as(i64, 4242), snap.procs[1].pid);
    try testing.expectEqual(@as(i64, 1), snap.procs[1].ppid);
    try testing.expectEqualStrings("ghoztty-agent", snap.procs[1].name);
    try testing.expectEqual(@as(f32, 12.5), snap.procs[1].cpu_pct);
    try testing.expectEqualStrings("ghoztty-agent --listen", snap.procs[1].cmd.?);
    try testing.expect(a.err == null);
}

test "killProc: round-trips ok and surfaces the agent error string" {
    const alloc = testing.allocator;
    const h = try LifecycleHarness.create(alloc);
    defer h.destroy();
    const a = h.configure();
    try h.start();

    // A normal pid: ok=true, no error.
    var ok = try h.conn.killProc(4242, "TERM", 2 * std.time.ns_per_s);
    defer ok.deinit();
    try testing.expect(a.saw_proc_kill.load(.monotonic));
    try testing.expectEqual(@as(i64, 4242), ok.pid);
    try testing.expect(ok.ok);
    try testing.expect(ok.error_msg == null);

    // The sentinel "fail" pid: ok=false with an owned error string.
    var bad = try h.conn.killProc(a.kill_fail_pid, null, 2 * std.time.ns_per_s);
    defer bad.deinit();
    try testing.expect(!bad.ok);
    try testing.expectEqualStrings("no such process", bad.error_msg.?);
    try testing.expect(a.err == null);
}

test "spawnProc: round-trips ok with the agent-reported pid" {
    const alloc = testing.allocator;
    const h = try LifecycleHarness.create(alloc);
    defer h.destroy();
    const a = h.configure();
    try h.start();

    var out = try h.conn.spawnProc("sleep 1", "/tmp", 2 * std.time.ns_per_s);
    defer out.deinit();
    try testing.expect(a.saw_proc_spawn.load(.monotonic));
    try testing.expect(out.ok);
    try testing.expectEqual(@as(i64, 99001), out.pid.?);
    try testing.expect(out.error_msg == null);
    try testing.expect(a.err == null);
}

test "closeSession: the agent's CLOSE_SESSION_RESULT wakes the RPC (T96)" {
    const alloc = testing.allocator;
    const h = try LifecycleHarness.create(alloc);
    defer h.destroy();
    const a = h.configure();
    try h.start();

    // The whole point of the test is that this returns on the REPLY, not on the
    // timeout: a generous bound would pass either way, so the bound is far below
    // any plausible round trip over a loopback.
    const ok = try h.conn.closeSession("0123456789abcdef0123456789abcdef", 2 * std.time.ns_per_s);
    try testing.expect(a.saw_close_session.load(.monotonic));
    try testing.expect(ok);

    // An id the agent doesn't have answers definitively (found=false ⇒ ok=false)
    // rather than going quiet — the caller must be able to tell "already gone"
    // from "never answered".
    try testing.expect(!try h.conn.closeSession(a.close_session_miss_id, 2 * std.time.ns_per_s));
    try testing.expect(a.err == null);
}

test "closeSession: a silent agent times out instead of wedging the caller (T96)" {
    const alloc = testing.allocator;
    const h = try LifecycleHarness.create(alloc);
    defer h.destroy();
    const a = h.configure();
    a.silent_close_session = true;
    try h.start();

    try testing.expectError(
        error.Timeout,
        h.conn.closeSession("0123456789abcdef0123456789abcdef", 50 * std.time.ns_per_ms),
    );
    try testing.expect(a.saw_close_session.load(.monotonic));
    try testing.expect(a.err == null);
}

test "closeSession: an agent that never advertised the capability is refused (T96)" {
    const alloc = testing.allocator;
    const h = try LifecycleHarness.create(alloc);
    defer h.destroy();
    const a = h.configure();
    a.advertise_close_session = false;
    try h.start();

    // Gate the opcode rather than emit one an older agent would treat as a fatal
    // framing error — and fail INSTANTLY, without burning the RPC timeout.
    try testing.expectError(
        error.Unsupported,
        h.conn.closeSession("0123456789abcdef0123456789abcdef", 2 * std.time.ns_per_s),
    );
    try testing.expect(!a.saw_close_session.load(.monotonic));
    try testing.expect(a.err == null);
}

test "openChannel: a silent agent (no OPENED) times out instead of deadlocking" {
    const alloc = testing.allocator;
    // Tiny RPC timeout so the test is fast; the agent receives OPEN but never
    // replies OPENED (the real-world cause was a bad command/cwd making the
    // remote session fail to spawn — the WP4 GUI stall/hung-quit regression).
    const h = try LifecycleHarness.createWithTimeout(alloc, 50 * std.time.ns_per_ms);
    defer h.destroy();
    h.configure().silent_open = true;
    try h.start();

    const t = std.time.milliTimestamp();
    try testing.expectError(error.Timeout, h.conn.openChannel(.{ .rows = 24, .cols = 80 }));
    const elapsed = std.time.milliTimestamp() - t;

    // It returned (did not hang) and roughly respected the bound. Generous upper
    // bound to stay robust on a loaded CI host.
    try testing.expect(elapsed < 5_000);
    // The agent did see the OPEN (so we exercised the no-reply path, not a drop).
    try testing.expect(h.agent.saw_request.isSet());
    // No pane/channel was registered on the failed OPEN (caller owns nothing).
    h.conn.panes_mutex.lock();
    const pane_count = h.conn.panes.count();
    h.conn.panes_mutex.unlock();
    try testing.expectEqual(@as(usize, 0), pane_count);
}

test "cancelRpcsFor: wakes a parked OPEN promptly with error.Cancelled" {
    const alloc = testing.allocator;
    // LONG timeout: a pass proves the CANCEL woke the caller, not the timeout.
    // This is the surface-teardown path: the GUI thread must be able to wake a
    // pane's IO thread out of a doomed OPEN/ATTACH before joining it.
    const h = try LifecycleHarness.createWithTimeout(alloc, 60 * std.time.ns_per_s);
    defer h.destroy();
    h.configure().silent_open = true; // the agent never replies OPENED
    try h.start();

    var canceller: RpcCanceller = .{};
    const Worker = struct {
        conn: *Connection,
        canceller: *const RpcCanceller,
        result: ?anyerror = null,
        fn run(self: *@This()) void {
            _ = self.conn.openChannelCancellable(
                .{ .rows = 24, .cols = 80 },
                self.canceller,
            ) catch |e| {
                self.result = e;
                return;
            };
        }
    };
    var w: Worker = .{ .conn = h.conn, .canceller = &canceller };
    const thread = try std.Thread.spawn(.{}, Worker.run, .{&w});
    // T536 audit: a failed wait below must not leave the worker parked on the
    // RPC — it would later write `result` into this dead stack frame. Shutdown
    // fails every pending RPC, so the join is prompt.
    var worker_joined = false;
    errdefer if (!worker_joined) {
        h.conn.shutdown();
        thread.join();
    };

    // Wait until the OPEN is on the wire (the slot is registered before the
    // send), then cancel: flag first, then the slot walk (the required order).
    try test_util.waitEvent(&h.agent.saw_request);
    const t = std.time.milliTimestamp();
    canceller.cancel();
    h.conn.cancelRpcsFor(&canceller);
    thread.join();
    worker_joined = true;
    const elapsed = std.time.milliTimestamp() - t;

    try testing.expectEqual(@as(anyerror, error.Cancelled), w.result.?);
    // Woke promptly (well under the 60s RPC timeout). Generous for loaded CI.
    try testing.expect(elapsed < 5_000);
    // Nothing was registered for the cancelled OPEN (caller owns nothing).
    h.conn.panes_mutex.lock();
    const pane_count = h.conn.panes.count();
    h.conn.panes_mutex.unlock();
    try testing.expectEqual(@as(usize, 0), pane_count);
}

test "rpcCall: an already-cancelled canceller fails fast (register-vs-cancel race)" {
    const alloc = testing.allocator;
    const h = try LifecycleHarness.createWithTimeout(alloc, 60 * std.time.ns_per_s);
    defer h.destroy();
    h.configure().silent_open = true;
    try h.start();

    // Cancel BEFORE issuing the RPC: models the GUI thread tearing the surface
    // down just as (or before) the IO thread reaches its OPEN/ATTACH.
    var canceller: RpcCanceller = .{};
    canceller.cancel();
    h.conn.cancelRpcsFor(&canceller);

    const t = std.time.milliTimestamp();
    try testing.expectError(error.Cancelled, h.conn.openChannelCancellable(
        .{ .rows = 24, .cols = 80 },
        &canceller,
    ));
    try testing.expect(std.time.milliTimestamp() - t < 5_000);
}

test "control reader exit fails a parked RPC promptly (no reply can ever arrive)" {
    const alloc = testing.allocator;
    // LONG timeout again: the parked OPEN must be failed by the control
    // reader's exit (link death), NOT by waiting out the timeout.
    const h = try LifecycleHarness.createWithTimeout(alloc, 60 * std.time.ns_per_s);
    defer h.destroy();
    h.configure().silent_open = true;
    try h.start();

    const Worker = struct {
        conn: *Connection,
        result: ?anyerror = null,
        fn run(self: *@This()) void {
            _ = self.conn.openChannel(.{ .rows = 24, .cols = 80 }) catch |e| {
                self.result = e;
                return;
            };
        }
    };
    var w: Worker = .{ .conn = h.conn };
    const thread = try std.Thread.spawn(.{}, Worker.run, .{&w});
    // T536 audit: disarming errdefer — see the cancelRpcsFor test above.
    var worker_joined = false;
    errdefer if (!worker_joined) {
        h.conn.shutdown();
        thread.join();
    };

    // Once the OPEN is on the wire, kill the control lane (models the
    // transport dying mid-RPC). The control reader sees EOF and exits; its
    // exit must fail the parked caller immediately.
    try test_util.waitEvent(&h.agent.saw_request);
    const t = std.time.milliTimestamp();
    h.ctrl_lb.clientStream().close();
    thread.join();
    worker_joined = true;
    const elapsed = std.time.milliTimestamp() - t;

    try testing.expectEqual(@as(anyerror, error.ConnectionClosed), w.result.?);
    try testing.expect(elapsed < 5_000);

    // The connection is latched closed for RPCs: a later call fails fast
    // instead of parking for its full timeout on the dead link.
    const t2 = std.time.milliTimestamp();
    try testing.expectError(
        error.ConnectionClosed,
        h.conn.openChannel(.{ .rows = 24, .cols = 80 }),
    );
    try testing.expect(std.time.milliTimestamp() - t2 < 5_000);
}

test "openChannel: N concurrent OPENs on one Connection all succeed (rapid remote splits)" {
    // Regression (rapid remote split panes crashed on the ~3rd pane): each remote
    // pane's IO thread calls `openChannel` on the SHARED Connection concurrently.
    // The single by-type `pending_opened` slot used to reject all-but-one with
    // `error.RpcInFlight`, leaving panes non-functional. OPENs must now serialize
    // safely so every concurrent split gets a live pane.
    const alloc = testing.allocator;
    const h = try LifecycleHarness.create(alloc);
    defer h.destroy();
    // The agent mints a fresh session id per OPEN so every pane is distinct.
    const a = h.configure();
    a.unique_sessions = true;
    try h.start();

    const N = 6;
    const Worker = struct {
        conn: *Connection,
        result: ?anyerror = null,
        pane: ?*Pane = null,
        fn run(self: *@This()) void {
            self.pane = self.conn.openChannel(.{ .rows = 24, .cols = 80, .command = "bash" }) catch |e| {
                self.result = e;
                return;
            };
        }
    };
    var workers: [N]Worker = undefined;
    var threads: [N]std.Thread = undefined;
    var spawned: usize = 0;
    // T536 audit: if spawn i fails, workers 0..i are parked on their OPENs and
    // would outlive this frame — shutdown fails those RPCs so the joins are
    // prompt. Once all N spawned, the join loop below owns them (spawned == N
    // keeps this errdefer inert on later error returns).
    errdefer if (spawned < N) {
        h.conn.shutdown();
        for (threads[0..spawned]) |t| t.join();
    };
    for (&workers, 0..) |*w, i| {
        w.* = .{ .conn = h.conn };
        threads[i] = try std.Thread.spawn(.{}, Worker.run, .{w});
        spawned = i + 1;
    }
    for (threads) |t| t.join();

    // Every concurrent OPEN must have produced a live pane (no RpcInFlight).
    for (workers) |w| {
        if (w.result) |e| {
            std.debug.print("concurrent OPEN failed: {}\n", .{e});
            return e;
        }
        try testing.expect(w.pane != null);
    }
    // All N panes are tracked and distinct.
    h.conn.panes_mutex.lock();
    const pane_count = h.conn.panes.count();
    h.conn.panes_mutex.unlock();
    try testing.expectEqual(@as(usize, N), pane_count);

    // Teardown every pane explicitly (the test owns them; no consumer is draining).
    for (workers) |w| if (w.pane) |p| h.conn.closeChannel(p);
}

test "writeInput: bytes reach the agent as DATA with monotonic byte_offset" {
    const alloc = testing.allocator;
    const h = try LifecycleHarness.create(alloc);
    defer h.destroy();
    try h.start();

    const pane = try h.conn.openChannel(.{ .rows = 24, .cols = 80 });
    try test_util.waitEvent(&h.agent.saw_request);

    // Two writes; the agent should see them as DATA with offsets 0 then 5.
    try h.conn.writeInput(pane, "hello");
    try h.conn.writeInput(pane, "world!");

    const f1 = (try h.data_agent.nextFrame()) orelse return error.NoData;
    try testing.expectEqual(protocol.FrameType.data, f1.type);
    try testing.expectEqual(pane.id, f1.channel);
    const dp1 = try protocol.DataPayload.decode(f1.payload);
    try testing.expectEqual(@as(u64, 0), dp1.byte_offset);
    try testing.expectEqualStrings("hello", dp1.bytes);

    const f2 = (try h.data_agent.nextFrame()) orelse return error.NoData;
    const dp2 = try protocol.DataPayload.decode(f2.payload);
    try testing.expectEqual(@as(u64, 5), dp2.byte_offset); // advanced by "hello".len
    try testing.expectEqualStrings("world!", dp2.bytes);

    h.conn.closeChannel(pane);
}

test "writeInput: a full outbound queue refuses the write and leaves the input offset where it was (T3028)" {
    // PA-I14: an agent that stops reading used to let every keystroke, paste
    // and ping pile up in this queue with no limit. Past the bound the write
    // now fails, and since the frame was never queued the pane's offset must
    // not move - otherwise the agent would see a hole in the input stream.
    const alloc = testing.allocator;
    const h = try LifecycleHarness.create(alloc);
    defer h.destroy();
    try h.start();

    const pane = try h.conn.openChannel(.{ .rows = 24, .cols = 80 });
    try test_util.waitEvent(&h.agent.saw_request);

    // Stand in for an agent that has stopped reading: the queue is at its
    // bound (the loopback never blocks the writer). A paste-sized write is
    // larger than anything the writer could still be giving back.
    h.conn.write_mutex.lock();
    h.conn.queued_bytes = h.conn.queue_limit_bytes;
    h.conn.write_mutex.unlock();
    var paste: [4096]u8 = undefined;
    @memset(&paste, 'p');
    try testing.expectError(error.WriteQueueFull, h.conn.writeInput(pane, &paste));
    try testing.expectEqual(@as(u64, 0), pane.out_offset.value);

    // The agent reads again: the next write goes, at the offset the refused
    // one never took.
    h.conn.write_mutex.lock();
    h.conn.queued_bytes = 0;
    h.conn.write_mutex.unlock();
    try h.conn.writeInput(pane, "after");
    const f = (try h.data_agent.nextFrame()) orelse return error.NoData;
    const dp = try protocol.DataPayload.decode(f.payload);
    try testing.expectEqual(@as(u64, 0), dp.byte_offset);
    try testing.expectEqualStrings("after", dp.bytes);
    try testing.expectEqual(@as(u64, 5), pane.out_offset.value);

    h.conn.closeChannel(pane);
}

test "outbound queue: an empty queue still takes one frame larger than the bound (T3028)" {
    const alloc = testing.allocator;
    const h = try LifecycleHarness.create(alloc);
    defer h.destroy();
    try h.start();
    const pane = try h.conn.openChannel(.{ .rows = 24, .cols = 80 });
    try test_util.waitEvent(&h.agent.saw_request);

    h.conn.write_mutex.lock();
    h.conn.queue_limit_bytes = 16;
    h.conn.write_mutex.unlock();
    // Bigger than the bound, into an empty queue: it goes (one paste is
    // never refused outright). Read it back so the writer has given its room
    // back before the next step.
    var big: [64]u8 = undefined;
    @memset(&big, 'b');
    try h.conn.writeInput(pane, &big);
    const f = (try h.data_agent.nextFrame()) orelse return error.NoData;
    try testing.expectEqual(@as(usize, 64), (try protocol.DataPayload.decode(f.payload)).bytes.len);
    try testing.expectEqual(@as(u64, 64), pane.out_offset.value);

    h.conn.closeChannel(pane);
}
