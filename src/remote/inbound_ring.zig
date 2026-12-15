//! Per-channel inbound ring + channel table (WP3 spike, §3.4 mini-spec).
//!
//! This is the one novel concurrency primitive the remote-machines feature
//! introduces, so the design gates it behind its own spike + benchmark before
//! WP3 fans out (§3.4/§17). The problem it solves: a single connection demux
//! thread reads framed `DATA` for N panes off one socket. If it applied each
//! frame inline (as Exec's `ReadThread` does today, `Exec.zig:1358`), a flooding
//! pane would head-of-line-block the quiet panes. The fix:
//!
//!   - One **SPSC byte ring per channel**. The connection's demux thread is the
//!     single *producer*; the pane's own IO thread is the single *consumer*
//!     (which then calls `processOutput` on its own thread, restoring per-pane
//!     parallelism — no cross-pane HOL).
//!   - The producer does a **non-blocking `push`** and is therefore never stalled
//!     by a full ring: on backpressure it sends `FLOW{pause}` for that channel and
//!     keeps servicing the others. The consumer sends `FLOW{resume}` once it has
//!     drained back below the low-water mark.
//!   - A `ChannelTable` (lock-protected) maps `channel_id → *Channel`. The
//!     **lock-ordering teardown invariant** (§3.4): the producer holds the table
//!     lock for the duration of a lookup+push, so a channel can never be freed out
//!     from under a push. Teardown order is *stop consumer → join pane IO thread →
//!     deregister under the table lock → free ring*.
//!
//! This module is standalone-testable (`zig test src/remote/inbound_ring.zig`);
//! it has no dependency on xev or the rest of the termio stack. The real WP3
//! wiring supplies a `Waker` backed by the pane's `xev.Async`; here the stress
//! harness backs it with a `std.Thread.ResetEvent`. The ring stores raw decoded
//! child-output bytes (the same stream the §4.2 `byte_offset` counts).

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const Atomic = std.atomic.Value;
const runtime_safety = std.debug.runtime_safety;

/// T536: value of `InboundRing.live` while the ring owns a valid buffer. The
/// push/pop hot paths check it under runtime safety so a use-after-teardown
/// names itself ("ring used after deinit") instead of surfacing as an
/// undefined-memory bounds panic three frames deep — which is exactly how the
/// T536 flake presented (`index 0xAAAA…AB, len 0xAAAA…AA`, both the Debug
/// undefined-fill pattern) and why two incidents produced no usable diagnosis.
/// A safety-mode-only field: zero cost in ReleaseFast/ReleaseSmall.
const ring_live_canary: usize = 0x11FE_C0DE_11FE_C0DE;
/// What `deinit` stores in `live`. Distinct from the Debug 0xAA fill so a
/// tripped check can in principle tell an orderly deinit (ReleaseSafe keeps
/// this value) from stray memory reuse — either way it is `!= live`.
const ring_dead_canary: usize = 0xDEAD_0536_DEAD_0536;

/// Default ring capacity: 256 KiB. Sized ≥ the 64 KiB data-channel window (§4.3)
/// so a full in-flight window fits even after `FLOW{pause}` is sent, without the
/// producer ever having to block. Must be a power of two (index masking).
pub const default_capacity: usize = 256 * 1024;

/// Default high-water mark: pause when occupancy reaches `capacity - 64 KiB`, so
/// the remaining headroom absorbs a full window already in flight when the pause
/// is sent (§3.4).
pub const default_high_water: usize = default_capacity - 64 * 1024;

/// Default low-water mark: resume once the consumer has drained back to 16 KiB
/// (§3.4). The gap between the two marks gives hysteresis so a busy channel
/// doesn't thrash pause/resume frames.
pub const default_low_water: usize = 16 * 1024;

/// Ceiling on a channel's overflow (see `Channel.overflow`). Past it, bytes are
/// dropped — the pre-overflow behavior, now reserved for a peer that ignores
/// `FLOW{pause}`. Far above anything a well-behaved agent has in flight when it
/// sees a pause: its largest single frame is a reboot/re-attach replay, bounded
/// by its ring (`persistent-scrollback-bytes`, 16 MiB at most).
pub const max_overflow_bytes: usize = 32 * 1024 * 1024;

// -----------------------------------------------------------------------------
// Waker — abstracts the pane's wakeup mechanism
// -----------------------------------------------------------------------------

/// How the producer wakes a sleeping consumer. In WP3 proper this wraps the
/// pane's existing `xev.Async` (edge-triggered notify); the stress harness wraps
/// a `std.Thread.ResetEvent`. Modeling it as a tiny vtable keeps this module free
/// of an xev dependency.
pub const Waker = struct {
    ctx: *anyopaque,
    wakeFn: *const fn (*anyopaque) void,

    pub fn wake(self: Waker) void {
        self.wakeFn(self.ctx);
    }

    /// A no-op waker, for tests that drain synchronously.
    pub const noop: Waker = .{ .ctx = undefined, .wakeFn = noopWake };
    fn noopWake(_: *anyopaque) void {}
};

// -----------------------------------------------------------------------------
// InboundRing — lock-free SPSC byte ring
// -----------------------------------------------------------------------------

/// A single-producer / single-consumer byte ring. The producer (connection demux
/// thread) calls `push`; the consumer (pane IO thread) calls `pop`. The two sides
/// synchronize only through the atomic `head`/`tail` cursors with acquire/release
/// ordering — no lock on the hot path. Lifetime safety against teardown is
/// provided by the `ChannelTable` lock, not by the ring.
pub const InboundRing = struct {
    buf: []u8,
    /// `capacity - 1`; capacity is a power of two so `idx & mask` wraps.
    mask: usize,

    /// T536 liveness canary — see `ring_live_canary`. Runtime-safety builds
    /// only; `void` (no storage, no cost) otherwise.
    live: if (runtime_safety) usize else void =
        if (runtime_safety) ring_dead_canary else {},

    /// Absolute (monotonic, wrapping) producer cursor. Only the producer stores
    /// it; the consumer loads it to learn how much is available.
    tail: Atomic(usize) align(std.atomic.cache_line) = .init(0),
    /// Absolute (monotonic, wrapping) consumer cursor. Only the consumer stores
    /// it; the producer loads it to learn how much is free. Placed on its own
    /// cache line to avoid false sharing with `tail`.
    head: Atomic(usize) align(std.atomic.cache_line) = .init(0),

    pub fn init(alloc: Allocator, cap: usize) Allocator.Error!InboundRing {
        assert(cap >= 2);
        assert(std.math.isPowerOfTwo(cap));
        const buf = try alloc.alloc(u8, cap);
        return .{
            .buf = buf,
            .mask = cap - 1,
            .live = if (comptime runtime_safety) ring_live_canary else {},
        };
    }

    pub fn deinit(self: *InboundRing, alloc: Allocator) void {
        alloc.free(self.buf);
        self.* = undefined;
        // Stamped AFTER the poison so the dead value survives in every safety
        // mode and the field is never left `undefined` for the check to read.
        if (comptime runtime_safety) self.live = ring_dead_canary;
    }

    /// T536: fail loudly — and by name — when a producer or consumer touches
    /// a ring whose storage has been torn down or was never initialized. The
    /// §3.4 teardown invariant makes this unreachable; if it ever fires, the
    /// invariant was violated by the CALLER (deinit while still registered),
    /// which is precisely the diagnosis the T536 crash pattern could not make.
    inline fn checkLive(self: *const InboundRing, comptime who: []const u8) void {
        if (comptime runtime_safety) {
            if (self.live != ring_live_canary)
                @panic("InboundRing." ++ who ++
                    " on a torn-down ring (use-after-deinit; T536)");
        }
    }

    pub fn capacity(self: *const InboundRing) usize {
        return self.mask + 1;
    }

    /// Current occupancy in bytes. Safe to call from either side (used for the
    /// water marks); the value is a consistent snapshot for the calling side.
    pub fn len(self: *const InboundRing) usize {
        const t = self.tail.load(.acquire);
        const h = self.head.load(.acquire);
        return t -% h;
    }

    pub fn freeLen(self: *const InboundRing) usize {
        return self.capacity() - self.len();
    }

    pub fn isEmpty(self: *const InboundRing) bool {
        return self.tail.load(.acquire) == self.head.load(.acquire);
    }

    /// Producer side. Copy as many of `bytes` as fit into free space and return
    /// the count written (may be `< bytes.len`, or 0, when the ring is full —
    /// never blocks). The caller retains the unwritten remainder and is expected
    /// to send `FLOW{pause}` (see `Channel.push`).
    pub fn push(self: *InboundRing, bytes: []const u8) usize {
        self.checkLive("push");
        const t = self.tail.load(.monotonic); // producer owns tail
        const h = self.head.load(.acquire); // observe consumer progress
        const free = self.capacity() - (t -% h);
        const n = @min(free, bytes.len);
        if (n == 0) return 0;

        const start = t & self.mask;
        const first = @min(n, self.capacity() - start);
        @memcpy(self.buf[start..][0..first], bytes[0..first]);
        if (n > first) @memcpy(self.buf[0 .. n - first], bytes[first..n]);

        self.tail.store(t +% n, .release); // publish data
        return n;
    }

    /// Consumer side. Copy up to `dst.len` bytes out and return the count read
    /// (may be 0 when empty). Never blocks.
    pub fn pop(self: *InboundRing, dst: []u8) usize {
        self.checkLive("pop");
        const h = self.head.load(.monotonic); // consumer owns head
        const t = self.tail.load(.acquire); // observe producer progress
        const avail = t -% h;
        const n = @min(avail, dst.len);
        if (n == 0) return 0;

        const start = h & self.mask;
        const first = @min(n, self.capacity() - start);
        @memcpy(dst[0..first], self.buf[start..][0..first]);
        if (n > first) @memcpy(dst[first..n], self.buf[0 .. n - first]);

        self.head.store(h +% n, .release); // publish free space
        return n;
    }
};

// -----------------------------------------------------------------------------
// Channel — a ring plus its flow-control state + consumer waker
// -----------------------------------------------------------------------------

/// What the producer must do after a `push`: how many bytes landed and whether
/// this push crossed the high-water mark and should emit `FLOW{pause}`.
pub const PushResult = struct {
    written: usize,
    /// True exactly once per flowing→paused transition (edge-triggered) so the
    /// caller emits a single `FLOW{pause}` per episode.
    send_pause: bool,
};

/// What the consumer must do after a `pop`: how many bytes it got and whether
/// this drain crossed back under the low-water mark and should emit
/// `FLOW{resume}`.
pub const PopResult = struct {
    read: usize,
    /// True exactly once per paused→flowing transition (edge-triggered).
    send_resume: bool,
};

/// A per-pane channel: its inbound ring, its flow-pause flag, its water marks,
/// and the waker that nudges the pane's IO thread after a push. Owned by the pane
/// (freed only after the pane's IO thread has joined — see the teardown invariant
/// in `ChannelTable`).
pub const Channel = struct {
    id: u128,
    ring: InboundRing,
    waker: Waker,
    high_water: usize,
    low_water: usize,

    /// Bytes that arrived when the ring had no room for them, in arrival order,
    /// waiting for the consumer. Without it the remainder of any frame larger than
    /// the ring's free space was DROPPED: `FLOW{pause}` only stops what the agent
    /// sends NEXT, not what is already on the wire, and an agent's single frames
    /// are routinely bigger than the whole 256 KiB ring — a reboot replay is up to
    /// 2 MB in ONE frame. The pane got the first 256 KiB of its restored history
    /// and lost the rest, including the "session was lost" notice at its tail,
    /// and the fresh shell's prompt behind it: the restored pane that looked dead.
    ///
    /// Ordering rule: once anything is in `overflow`, every later push appends
    /// here too (never to the ring), and the consumer only reads `overflow` after
    /// the ring is empty — so ring bytes always precede overflow bytes.
    /// `overflow_mutex` serializes the producer's push against the consumer's
    /// overflow reads; the ring itself stays lock-free SPSC.
    overflow: std.ArrayListUnmanaged(u8) = .empty,
    /// Consumed prefix of `overflow` (compacted when it empties), so a pop does
    /// not shift the whole buffer.
    overflow_head: usize = 0,
    /// Unread overflow bytes, readable without the lock (water marks, the
    /// consumer's empty check).
    overflow_len: Atomic(usize) = .init(0),
    overflow_mutex: std.Thread.Mutex = .{},
    /// Bytes dropped because `max_overflow_bytes` was exceeded (a peer ignoring
    /// FLOW). Diagnostics only.
    dropped: Atomic(usize) = .init(0),
    alloc: Allocator,

    /// Flow-pause state. Written by the producer (false→true at high-water) and
    /// the consumer (true→false at low-water), so it is atomic and transitions
    /// are claimed via CAS to make each `FLOW` edge fire exactly once.
    paused: Atomic(bool) = .init(false),

    /// Set true once the connection's control reader observes the agent's `EXIT`
    /// frame for this channel (`signalExit`). The pane's consumer (the Remote
    /// backend's drain) reads it via `isExited` AFTER it has drained the ring for
    /// a wake, so the shell's final output renders before the pane is closed
    /// (EXIT is wire-ordered after the final DATA, §6.4 — and the consumer drains
    /// before checking this, preserving that ordering end-to-end).
    ///
    /// Written by the producer (control reader) with release ordering and read by
    /// the consumer (pane IO thread) with acquire ordering, so `exit_code` /
    /// `runtime_ms` — plain fields stored BEFORE the atomic store — are visible to
    /// any consumer that observes `exited == true`.
    exited: Atomic(bool) = .init(false),
    /// The agent-reported exit code (i64 on the wire). Valid only once `exited` is
    /// observed true. Producer-written before the `exited` release store.
    exit_code: i64 = 0,
    /// The agent-reported child runtime in ms. Valid only once `exited` is true.
    runtime_ms: u64 = 0,
    /// The EXIT said the child's HOST died rather than the child exiting
    /// (`protocol.Exit.lost`, T1793): the session is an interrupted tombstone the
    /// consumer respawns in place instead of closing the pane. Same publication
    /// rule as `exit_code`. `lost_command` is what was running, for the notice.
    exit_lost: bool = false,
    lost_command_buf: [max_lost_command_len]u8 = undefined,
    lost_command_len: usize = 0,

    /// Set once the agent says another viewer ATTACHed this session and it no
    /// longer streams here (`DETACHED{taken}` on this channel, T1506). Written by
    /// the control reader (`signalTaken`), read by the pane's IO thread during
    /// its drain, which then says so in the pane and stops sending input. Sticky:
    /// a pane that wants the session back attaches again as a new pane.
    taken: Atomic(bool) = .init(false),

    /// The session's live FOREGROUND pid, pushed by the agent as
    /// `META{foreground_pid}` whenever the pty's foreground process group
    /// changes (wp3 complete-semantics: `tcgetpgrp` parity with local Exec).
    /// 0 = never reported (older agent / Windows ConPTY / no change yet — the
    /// consumer falls back to the child pid). Written by the control reader
    /// (`signalForegroundPid`), read by the pane's IO thread during drain,
    /// which republishes it on the stable Remote backend for GUI reads.
    fg_pid: Atomic(i64) = .init(0),

    /// Whether the session's child currently has any live DESCENDANT process —
    /// i.e. whether something is running in front of the shell — pushed by the
    /// agent as `META{has_descendants}` on change (T356). Tri-state, because
    /// "we were never told" and "nothing is running" must not be the same
    /// value: the second skips the close confirmation and the first must not.
    /// Written by the control reader (`signalHasDescendants`), read by the
    /// pane's IO thread during drain, which republishes it on the stable Remote
    /// backend for GUI reads.
    busy_state: Atomic(u8) = .init(@intFromEnum(BusyState.unknown)),

    /// The session's working directory as last pushed by the agent in
    /// `META{cwd}` (T1583) — how a pane whose shell reports no OSC 7 hears
    /// about a `cd`. A path is not atomic-sized, so it lives in an inline
    /// buffer under `cwd_mutex`; `cwd_gen` bumps on every write so the
    /// consumer can tell "new value" from "the one I already applied" without
    /// taking the lock. Inline rather than allocated so the producer (the
    /// control reader, on the connection's allocator) and the owner (the pane,
    /// on its own) never have to agree on who frees it.
    cwd_mutex: std.Thread.Mutex = .{},
    cwd_buf: [max_cwd_len]u8 = undefined,
    cwd_len: usize = 0,
    cwd_gen: Atomic(u32) = .init(0),

    /// The tri-state carried by `busy_state`. `unknown` is the initial value and
    /// the answer for any agent too old to advertise `capability.session_busy`.
    pub const BusyState = enum(u8) { unknown = 0, idle = 1, busy = 2 };

    /// Longest pushed path we keep. Anything longer is dropped whole — a
    /// truncated directory is a WRONG directory, and the pane keeps its last
    /// good value instead.
    pub const max_cwd_len = 4096;
    /// Longer than the notice will ever print (`session_notice` truncates), so a
    /// command is cut here only when the notice would cut it anyway.
    pub const max_lost_command_len = 512;

    pub const InitOptions = struct {
        capacity: usize = default_capacity,
        /// Pause threshold; defaults to `capacity * 3/4` (== 192 KiB at the
        /// 256 KiB default capacity, matching `default_high_water`).
        high_water: ?usize = null,
        /// Resume threshold; defaults to `capacity / 16` (== 16 KiB at the
        /// 256 KiB default capacity, matching `default_low_water`).
        low_water: ?usize = null,
        waker: Waker = Waker.noop,
    };

    pub fn init(alloc: Allocator, id: u128, opts: InitOptions) Allocator.Error!Channel {
        const high = opts.high_water orelse opts.capacity * 3 / 4;
        const low = opts.low_water orelse opts.capacity / 16;
        assert(low < high);
        assert(high <= opts.capacity);
        return .{
            .id = id,
            .ring = try InboundRing.init(alloc, opts.capacity),
            .waker = opts.waker,
            .high_water = high,
            .low_water = low,
            .alloc = alloc,
        };
    }

    pub fn deinit(self: *Channel, alloc: Allocator) void {
        self.ring.deinit(alloc);
        self.overflow.deinit(self.alloc);
        self.* = undefined;
    }

    /// Everything waiting for the consumer: the ring plus the overflow.
    pub fn pendingLen(self: *const Channel) usize {
        return self.ring.len() + self.overflow_len.load(.acquire);
    }

    /// Producer entry point. Pushes (non-blocking), wakes the consumer if any
    /// bytes landed, and reports whether to send `FLOW{pause}`. Bytes that do not
    /// fit in the ring go to `overflow` instead of being dropped.
    pub fn push(self: *Channel, bytes: []const u8) PushResult {
        var written: usize = 0;
        {
            self.overflow_mutex.lock();
            defer self.overflow_mutex.unlock();
            if (self.overflow_len.load(.monotonic) == 0) written = self.ring.push(bytes);
            const rest = bytes[written..];
            if (rest.len > 0) {
                const unread = self.overflow.items.len - self.overflow_head;
                const room = max_overflow_bytes -| unread;
                const take = @min(room, rest.len);
                self.overflow.appendSlice(self.alloc, rest[0..take]) catch {
                    _ = self.dropped.fetchAdd(rest.len, .monotonic);
                    return self.finishPush(written);
                };
                if (take < rest.len) _ = self.dropped.fetchAdd(rest.len - take, .monotonic);
                written += take;
                self.overflow_len.store(self.overflow.items.len - self.overflow_head, .release);
            }
        }
        return self.finishPush(written);
    }

    fn finishPush(self: *Channel, written: usize) PushResult {
        if (written > 0) self.waker.wake();

        var send_pause = false;
        if (self.pendingLen() >= self.high_water) {
            // Claim the flowing→paused edge: CAS succeeds (returns null) for the
            // single producer that first crosses high-water.
            if (self.paused.cmpxchgStrong(false, true, .acq_rel, .monotonic) == null) {
                send_pause = true;
            }
        }
        return .{ .written = written, .send_pause = send_pause };
    }

    /// Consumer entry point. Pops into `dst` and reports whether to send
    /// `FLOW{resume}` now that the ring has drained.
    pub fn pop(self: *Channel, dst: []u8) PopResult {
        var read = self.ring.pop(dst);
        // Ring empty: anything still pending is in the overflow, and it is all
        // NEWER than what the ring held (see `overflow`).
        if (read == 0 and self.overflow_len.load(.acquire) > 0) {
            self.overflow_mutex.lock();
            defer self.overflow_mutex.unlock();
            const unread = self.overflow.items[self.overflow_head..];
            read = @min(unread.len, dst.len);
            @memcpy(dst[0..read], unread[0..read]);
            self.overflow_head += read;
            if (self.overflow_head == self.overflow.items.len) {
                self.overflow.clearRetainingCapacity();
                self.overflow_head = 0;
                // Give a huge one-off burst's memory back rather than holding it
                // for the pane's lifetime.
                if (self.overflow.capacity > 4 * self.ring.capacity()) {
                    self.overflow.clearAndFree(self.alloc);
                }
            }
            self.overflow_len.store(self.overflow.items.len - self.overflow_head, .release);
        }
        var send_resume = false;
        if (read > 0 and self.pendingLen() <= self.low_water) {
            if (self.paused.cmpxchgStrong(true, false, .acq_rel, .monotonic) == null) {
                send_resume = true;
            }
        }
        return .{ .read = read, .send_resume = send_resume };
    }

    pub fn isPaused(self: *const Channel) bool {
        return self.paused.load(.acquire);
    }

    /// Producer entry point: record that the agent reported this session exited,
    /// then wake the consumer so its next drain observes `isExited` and turns it
    /// into the surface "child exited → close pane" message (mirroring local
    /// Exec). Stores `code`/`runtime` BEFORE the `exited` release store so the
    /// consumer, which loads `exited` with acquire, sees them. Idempotent at the
    /// caller's discretion (the control reader only signals once per `EXIT`).
    pub fn signalExit(self: *Channel, code: i64, runtime: u64) void {
        self.exit_code = code;
        self.runtime_ms = runtime;
        self.exit_lost = false;
        self.exited.store(true, .release);
        self.waker.wake();
    }

    /// Producer entry point for `EXIT{lost}` (T1793): the session's host died
    /// and it is a relaunchable tombstone. Published exactly like `signalExit`,
    /// with the lost flag and command stored before the release.
    pub fn signalLost(self: *Channel, runtime: u64, command: ?[]const u8) void {
        self.exit_code = 0;
        self.runtime_ms = runtime;
        self.exit_lost = true;
        const cmd = command orelse "";
        const n = @min(cmd.len, self.lost_command_buf.len);
        @memcpy(self.lost_command_buf[0..n], cmd[0..n]);
        self.lost_command_len = n;
        self.exited.store(true, .release);
        self.waker.wake();
    }

    /// Producer entry point for `DETACHED{taken}` (T1506): another viewer took
    /// this session. Wakes the consumer so its next drain observes `isTaken`.
    pub fn signalTaken(self: *Channel) void {
        self.taken.store(true, .release);
        self.waker.wake();
    }

    /// Consumer entry point: has the agent said another viewer took this session?
    pub fn isTaken(self: *const Channel) bool {
        return self.taken.load(.acquire);
    }

    /// Consumer entry point, valid once `isExited` is true: was it a lost host?
    pub fn exitWasLost(self: *const Channel) bool {
        return self.exit_lost;
    }

    /// Consumer entry point, valid once `isExited` and `exitWasLost`: the command
    /// that was running, or null when the agent recorded none.
    pub fn lostCommand(self: *const Channel) ?[]const u8 {
        if (self.lost_command_len == 0) return null;
        return self.lost_command_buf[0..self.lost_command_len];
    }

    /// Consumer entry point: the session was respawned in place, so the exit
    /// that was observed belongs to the PREVIOUS child (T1793). Re-arms the
    /// flag for the respawned child's own EXIT. Called on the consumer thread
    /// after it has consumed the exit and before the respawn RPC is sent, so the
    /// respawned child's EXIT cannot be published before this store.
    pub fn clearExit(self: *Channel) void {
        self.exited.store(false, .release);
        self.exit_lost = false;
        self.lost_command_len = 0;
    }

    /// Consumer entry point: has the agent reported this session exited? Acquire
    /// load so that, if true, `exit_code`/`runtime_ms` are visible.
    pub fn isExited(self: *const Channel) bool {
        return self.exited.load(.acquire);
    }

    /// Producer entry point (control reader, on `META{foreground_pid}`): record
    /// the session's current foreground pid and wake the consumer so its next
    /// drain republishes it for GUI reads. Mirrors `signalExit`'s wake pattern.
    pub fn signalForegroundPid(self: *Channel, pid: i64) void {
        self.fg_pid.store(pid, .release);
        self.waker.wake();
    }

    /// Consumer entry point: the last agent-reported foreground pid (0 = never
    /// reported; fall back to the child pid).
    pub fn foregroundPid(self: *const Channel) i64 {
        return self.fg_pid.load(.acquire);
    }

    /// Producer entry point (control reader, on `META{has_descendants}`): record
    /// whether anything is running under the session's shell and wake the
    /// consumer so its next drain republishes it for GUI reads. Mirrors
    /// `signalForegroundPid`'s wake pattern.
    pub fn signalHasDescendants(self: *Channel, has: bool) void {
        self.busy_state.store(
            @intFromEnum(if (has) BusyState.busy else BusyState.idle),
            .release,
        );
        self.waker.wake();
    }

    /// Consumer entry point: the last agent-reported answer, or `.unknown` when
    /// none has arrived (an older agent, or a session not sampled yet).
    pub fn busyState(self: *const Channel) BusyState {
        return @enumFromInt(self.busy_state.load(.acquire));
    }

    /// Producer entry point (control reader, on `META{cwd}`): record the
    /// session's new working directory and wake the consumer. An empty or
    /// over-long path is ignored (see `max_cwd_len`).
    pub fn signalCwd(self: *Channel, path: []const u8) void {
        if (path.len == 0 or path.len > max_cwd_len) return;
        {
            self.cwd_mutex.lock();
            defer self.cwd_mutex.unlock();
            @memcpy(self.cwd_buf[0..path.len], path);
            self.cwd_len = path.len;
            _ = self.cwd_gen.fetchAdd(1, .release);
        }
        self.waker.wake();
    }

    /// Consumer entry point: if a directory newer than generation `seen.*` has
    /// been pushed, copy it into `out`, advance `seen.*`, and return the copy.
    /// Null when nothing new arrived (the common case: one atomic load).
    pub fn takeCwd(self: *Channel, seen: *u32, out: *[max_cwd_len]u8) ?[]const u8 {
        if (self.cwd_gen.load(.acquire) == seen.*) return null;
        self.cwd_mutex.lock();
        defer self.cwd_mutex.unlock();
        seen.* = self.cwd_gen.load(.acquire);
        @memcpy(out[0..self.cwd_len], self.cwd_buf[0..self.cwd_len]);
        return out[0..self.cwd_len];
    }
};

// -----------------------------------------------------------------------------
// ChannelTable — the lock-protected registry (lifetime / teardown invariant)
// -----------------------------------------------------------------------------

/// Maps `channel_id → *Channel` for one connection. The map is guarded by `mutex`.
/// The crucial invariant (§3.4): the producer holds `mutex` for the *entire*
/// lookup+push, and deregistration also takes `mutex`, so the producer can never
/// push into a `Channel` that is being torn down. The table does **not** own the
/// `Channel` storage — the pane does — so `deregister` only unlinks; the pane
/// frees the ring after its IO thread has joined.
pub const ChannelTable = struct {
    mutex: std.Thread.Mutex = .{},
    map: std.AutoHashMapUnmanaged(u128, *Channel) = .empty,
    /// Pre-registration buffer for DATA that arrives on the data lane BEFORE its
    /// channel is registered (the ATTACH/OPEN replay race, §7.3). The agent frames
    /// its reply (ATTACHED/OPENED) on the control lane and the replay/initial DATA
    /// on the data lane; the client only calls `register` after the control-lane
    /// reply unblocks the caller. Because the two lanes are independent streams
    /// with no cross-stream ordering, the data thread can `pushTo` the channel id
    /// before `register` runs — those bytes would otherwise be dropped as
    /// `.unknown` (seen live as missing scrollback on some restored panes, T06c).
    /// Instead we stash them here and `register` flushes them into the ring, in
    /// arrival order, atomically under `mutex`. Bounded (see the caps below) so a
    /// never-claimed id (stale/hostile) can't grow without limit; freed in
    /// `deinit`. Keyed by channel id like `map`.
    pending: std.AutoHashMapUnmanaged(u128, std.ArrayListUnmanaged(u8)) = .empty,
    alloc: Allocator,

    /// Per-channel prebuffer cap. The race window is microseconds (rpc reply →
    /// `register`), but what lands in it is the agent's replay — a reboot or
    /// re-attach replay is ONE frame as large as the agent's ring (2 MB by
    /// default). Sized like the channel overflow so that frame is never cut;
    /// `max_pending_channels` still bounds a stale/hostile id.
    const max_pending_bytes_per_channel: usize = max_overflow_bytes;
    /// Cap on distinct un-claimed channels buffered at once (hostile-input bound):
    /// once this many are pending, further unknown channels are dropped (not
    /// buffered) until one is claimed or the connection tears down.
    const max_pending_channels: usize = 16;

    pub fn init(alloc: Allocator) ChannelTable {
        return .{ .alloc = alloc };
    }

    pub fn deinit(self: *ChannelTable) void {
        self.map.deinit(self.alloc);
        var it = self.pending.valueIterator();
        while (it.next()) |buf| buf.deinit(self.alloc);
        self.pending.deinit(self.alloc);
        self.* = undefined;
    }

    /// Register a pane's channel. The pointer must outlive every `pushTo` until
    /// `deregister` returns (guaranteed by the teardown order). If any DATA raced
    /// in before registration (see `pending`), it is flushed into the channel's
    /// ring here — under the same lock `pushTo` takes, so buffered (pre-register)
    /// bytes always precede live (post-register) bytes and none are lost.
    ///
    /// A channel id that is already registered is refused with
    /// `error.ChannelInUse`, and the channel that holds it keeps it (T4373).
    /// The agent replies to an ATTACH on the session's OWN channel, so a second
    /// ATTACH of a session this connection already shows comes back on a live
    /// channel id. A plain `put` replaced the live pane's ring with the new one:
    /// the old pane stopped getting output with no word said, and the new pane
    /// showed a shell that was already running. That is the user's "a new pane
    /// attached to an existing process". Every legitimate re-register
    /// (a relaunch on a dead ATTACH's channel) deregisters first.
    pub fn register(self: *ChannelTable, ch: *Channel) (Allocator.Error || error{ChannelInUse})!void {
        self.mutex.lock();
        defer self.mutex.unlock();
        const gop = try self.map.getOrPut(self.alloc, ch.id);
        if (gop.found_existing) return error.ChannelInUse;
        gop.value_ptr.* = ch;
        if (self.pending.fetchRemove(ch.id)) |kv| {
            var buf = kv.value;
            // Flush the raced-in prefix (whatever does not fit in the ring goes
            // to the channel's overflow). We ignore the pause edge: any real
            // backpressure re-fires on the next live push.
            _ = ch.push(buf.items);
            buf.deinit(self.alloc);
        }
    }

    /// Unlink a channel. After this returns, no in-flight `pushTo` can be touching
    /// it (both hold `mutex`), so the caller may free the `Channel` — but only
    /// after its consumer IO thread has been joined (teardown order).
    pub fn deregister(self: *ChannelTable, id: u128) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        _ = self.map.remove(id);
        // Drop any never-claimed prebuffer for this id (e.g. an attach that failed
        // after data raced in). Normally `register` consumes it first; this frees
        // the leftover on the failure path.
        if (self.pending.fetchRemove(id)) |kv| {
            var buf = kv.value;
            buf.deinit(self.alloc);
        }
    }

    pub fn count(self: *ChannelTable) usize {
        self.mutex.lock();
        defer self.mutex.unlock();
        return self.map.count();
    }

    /// Look up `id` and run `f` against the `*Channel` under the table lock, so the
    /// channel cannot be freed mid-call (the §3.4 teardown invariant — exactly the
    /// guarantee `pushTo` relies on). Returns true if the channel existed (and `f`
    /// ran), false if unknown (stale/hostile id — dropped, never a crash). Used by
    /// the control reader to deliver an `EXIT` signal to a live channel. `f` must
    /// take no other lock that could invert against the table lock (`signalExit`
    /// only stores fields + wakes — no lock), preserving the §3.4 lock ordering.
    pub fn withChannel(
        self: *ChannelTable,
        id: u128,
        ctx: anytype,
        comptime f: fn (@TypeOf(ctx), *Channel) void,
    ) bool {
        self.mutex.lock();
        defer self.mutex.unlock();
        const ch = self.map.get(id) orelse return false;
        f(ctx, ch);
        return true;
    }

    /// The result of routing a frame's bytes to a channel.
    pub const RouteResult = union(enum) {
        /// No such channel (already torn down, or a hostile/stale `channel` id —
        /// §15 M3). The demux drops the frame; never a crash.
        unknown,
        /// The channel is not registered YET but the bytes were held in the
        /// pre-registration buffer to be flushed by `register` (the replay race,
        /// §7.3). Like `.unknown` the caller emits no FLOW — no channel to pause.
        buffered,
        /// Routed; carries the push outcome (written count + pause edge).
        routed: PushResult,
    };

    /// Producer entry point: look up `id` and push under the table lock so the
    /// `Channel` cannot be freed mid-push (the load-bearing teardown invariant).
    /// IMPORTANT: nothing else may be locked while `mutex` is held that could in
    /// turn be held while waiting on the renderer mutex — the push path takes no
    /// other lock, preserving the §3.4 lock ordering (no inversion).
    ///
    /// If `id` is not (yet) registered, the bytes are stashed in the
    /// pre-registration buffer (`pending`) rather than dropped, so DATA that races
    /// ahead of `register` on the independent data lane is not lost (T06c). A
    /// truly-stale/hostile id also lands here but is bounded by
    /// `max_pending_channels` / `max_pending_bytes_per_channel` and freed on
    /// `deregister`/`deinit`.
    pub fn pushTo(self: *ChannelTable, id: u128, bytes: []const u8) RouteResult {
        self.mutex.lock();
        defer self.mutex.unlock();
        if (self.map.get(id)) |ch| return .{ .routed = ch.push(bytes) };
        self.bufferPendingLocked(id, bytes);
        return .buffered;
    }

    /// Append `bytes` to `id`'s pre-registration buffer, honoring the caps. Caller
    /// holds `mutex`. Silent best-effort: on OOM or an over-cap condition the excess
    /// is dropped (the same failure mode as the old `.unknown` drop, just far rarer).
    fn bufferPendingLocked(self: *ChannelTable, id: u128, bytes: []const u8) void {
        const gop = self.pending.getOrPut(self.alloc, id) catch return;
        if (!gop.found_existing) {
            // New pending channel: enforce the channel-count cap. If we're already
            // at the cap, back the entry out and drop (don't buffer unbounded ids).
            if (self.pending.count() > max_pending_channels) {
                _ = self.pending.remove(id);
                return;
            }
            gop.value_ptr.* = .empty;
        }
        const buf = gop.value_ptr;
        const room = max_pending_bytes_per_channel -| buf.items.len;
        if (room == 0) return;
        const take = @min(room, bytes.len);
        buf.appendSlice(self.alloc, bytes[0..take]) catch return;
    }
};

// =============================================================================
// Tests
// =============================================================================

const testing = std.testing;
const test_util = @import("test_util.zig");

test "InboundRing: single-threaded push/pop round-trip with wrap" {
    const alloc = testing.allocator;
    var ring = try InboundRing.init(alloc, 16); // tiny, forces wrap
    defer ring.deinit(alloc);

    try testing.expect(ring.isEmpty());
    try testing.expectEqual(@as(usize, 16), ring.freeLen());

    // Push 10, pop 10, repeatedly — exercises the wrap boundary every round.
    var seed: u8 = 0;
    var round: usize = 0;
    while (round < 100) : (round += 1) {
        var src: [10]u8 = undefined;
        for (&src) |*b| {
            b.* = seed;
            seed +%= 1;
        }
        try testing.expectEqual(@as(usize, 10), ring.push(&src));

        var dst: [10]u8 = undefined;
        try testing.expectEqual(@as(usize, 10), ring.pop(&dst));
        try testing.expectEqualSlices(u8, &src, &dst);
    }
}

test "T536: the liveness canary is armed by init and torn down by deinit" {
    // The canary's panic itself cannot be exercised by a unit test (a Zig test
    // cannot survive a @panic), so this covers the state machine around it:
    // init arms it, deinit disarms it. The negative half — push/pop tripping
    // the labeled panic on a dead ring — is what the check EXISTS for in the
    // field: the next T536-shaped crash either names use-after-deinit here or
    // proves the corruption came from somewhere else (the T443 ghost).
    if (comptime !runtime_safety) return error.SkipZigTest;

    const alloc = testing.allocator;
    var ring = try InboundRing.init(alloc, 16);
    try testing.expectEqual(ring_live_canary, ring.live);
    // A round-trip leaves it armed.
    _ = ring.push("abc");
    var dst: [8]u8 = undefined;
    _ = ring.pop(&dst);
    try testing.expectEqual(ring_live_canary, ring.live);

    // Deinit disarms: the dead stamp lands after the undefined-poison, so
    // this is a defined read in every safety mode.
    ring.deinit(alloc);
    try testing.expectEqual(ring_dead_canary, ring.live);
}

test "InboundRing: push is bounded by free space (no overrun)" {
    const alloc = testing.allocator;
    var ring = try InboundRing.init(alloc, 8);
    defer ring.deinit(alloc);

    const big = "0123456789ABCDEF"; // 16 bytes into an 8-byte ring
    try testing.expectEqual(@as(usize, 8), ring.push(big)); // only 8 fit
    try testing.expectEqual(@as(usize, 0), ring.freeLen());
    try testing.expectEqual(@as(usize, 0), ring.push("x")); // full → 0

    var dst: [8]u8 = undefined;
    try testing.expectEqual(@as(usize, 8), ring.pop(&dst));
    try testing.expectEqualSlices(u8, "01234567", &dst);
}

test "Channel: flow pause/resume edges fire exactly once each" {
    const alloc = testing.allocator;
    var ch = try Channel.init(alloc, 1, .{
        .capacity = 1024,
        .high_water = 768,
        .low_water = 128,
    });
    defer ch.deinit(alloc);

    const block = [_]u8{0} ** 256;

    // Push up to just under high-water: no pause yet.
    _ = ch.push(&block); // 256
    _ = ch.push(&block); // 512
    try testing.expect(!ch.isPaused());

    // This push reaches 768 == high-water → exactly one pause edge.
    const r1 = ch.push(&block); // 768
    try testing.expect(r1.send_pause);
    try testing.expect(ch.isPaused());

    // Further pushes while paused do NOT re-emit pause.
    const r2 = ch.push(&block); // 1024 (full)
    try testing.expect(!r2.send_pause);

    // Drain toward low-water. The pop that brings occupancy to <=128 emits one
    // resume edge; subsequent pops do not.
    var dst: [256]u8 = undefined;
    var resumes: usize = 0;
    while (!ch.ring.isEmpty()) {
        const p = ch.pop(&dst);
        if (p.send_resume) resumes += 1;
    }
    try testing.expectEqual(@as(usize, 1), resumes);
    try testing.expect(!ch.isPaused());
}

/// Drain everything pending on `ch` (ring then overflow) into `out`.
fn drainAll(ch: *Channel, out: *std.ArrayList(u8)) !void {
    var dst: [100]u8 = undefined; // deliberately small: many pops, both sources
    while (true) {
        const p = ch.pop(&dst);
        if (p.read == 0) break;
        try out.appendSlice(testing.allocator, dst[0..p.read]);
    }
}

test "Channel: a frame larger than the ring is never cut (overflow)" {
    // The reboot bug: the agent sends the whole restored history as ONE frame
    // (up to 2 MB) into a 256 KiB ring. Everything past the ring's free space —
    // the tail of the history, the "session was lost" notice, the new shell's
    // prompt — used to be dropped on the floor.
    const alloc = testing.allocator;
    var ch = try Channel.init(alloc, 1, .{ .capacity = 64 });
    defer ch.deinit(alloc);

    var big: [1000]u8 = undefined;
    for (&big, 0..) |*b, i| b.* = @intCast(i % 251);
    const r = ch.push(&big);
    try testing.expectEqual(big.len, r.written);
    try testing.expect(r.send_pause); // still asks the agent to stop sending
    try testing.expectEqual(big.len, ch.pendingLen());

    // Pushes while the overflow is non-empty queue BEHIND it, even when the
    // ring has drained enough to have room.
    var dst: [32]u8 = undefined;
    _ = ch.pop(&dst);
    _ = ch.push("TAIL");

    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(alloc);
    try out.appendSlice(alloc, dst[0..32]);
    try drainAll(&ch, &out);
    try testing.expectEqualSlices(u8, &big, out.items[0..big.len]);
    try testing.expectEqualSlices(u8, "TAIL", out.items[big.len..]);
    try testing.expectEqual(@as(usize, 0), ch.pendingLen());
    try testing.expect(!ch.isPaused()); // drained below low-water → resumed
    try testing.expectEqual(@as(usize, 0), ch.dropped.load(.monotonic));

    // Once fully drained the ring is used directly again.
    _ = ch.push("again");
    try testing.expectEqual(@as(usize, 5), ch.ring.len());
    try testing.expectEqual(@as(usize, 0), ch.overflow_len.load(.monotonic));
}

test "ChannelTable: a large raced-in replay survives registration intact" {
    // The same frame arriving BEFORE the channel is registered (the replay race)
    // must not be cut to one ring's worth either.
    const alloc = testing.allocator;
    var table = ChannelTable.init(alloc);
    defer table.deinit();
    var big: [5000]u8 = undefined;
    for (&big, 0..) |*b, i| b.* = @intCast(i % 249);
    try testing.expect(table.pushTo(0x77, &big) == .buffered);

    var ch = try Channel.init(alloc, 0x77, .{ .capacity = 256 });
    defer ch.deinit(alloc);
    try table.register(&ch);
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(alloc);
    try drainAll(&ch, &out);
    try testing.expectEqualSlices(u8, &big, out.items);
}

test "ChannelTable: register / route / deregister; unregistered id is buffered then dropped" {
    const alloc = testing.allocator;
    var table = ChannelTable.init(alloc);
    defer table.deinit();

    var ch = try Channel.init(alloc, 0xABCD, .{ .capacity = 64 });
    defer ch.deinit(alloc);

    // Routing before registration → buffered (no crash): the bytes are held in the
    // pre-registration buffer for the replay race (§7.3 / T06c), not dropped.
    try testing.expect(table.pushTo(0xABCD, "hi") == .buffered);

    try table.register(&ch);
    try testing.expectEqual(@as(usize, 1), table.count());
    // register flushed the raced-in "hi" into the ring.
    try testing.expectEqual(@as(usize, 2), ch.ring.len());

    const res = table.pushTo(0xABCD, "hello");
    try testing.expect(res == .routed);
    try testing.expectEqual(@as(usize, 5), res.routed.written);
    // Ring now holds the buffered prefix THEN the live push, in order.
    try testing.expectEqual(@as(usize, 7), ch.ring.len());

    table.deregister(0xABCD);
    try testing.expectEqual(@as(usize, 0), table.count());
    // After deregister, routing is buffered again (a fresh pending entry). The pane
    // frees `ch` only after its consumer thread has joined (teardown order §3.4);
    // an un-claimed buffer is freed by table.deinit.
    try testing.expect(table.pushTo(0xABCD, "x") == .buffered);
}

test "T4373: registering a live channel id again is refused, and the live pane keeps its output" {
    const alloc = testing.allocator;
    var table = ChannelTable.init(alloc);
    defer table.deinit();

    var live = try Channel.init(alloc, 0x5E55, .{ .capacity = 64 });
    defer live.deinit(alloc);
    try table.register(&live);

    // A second pane bound to the same session comes back on the same channel id.
    var second = try Channel.init(alloc, 0x5E55, .{ .capacity = 64 });
    defer second.deinit(alloc);
    try testing.expectError(error.ChannelInUse, table.register(&second));
    try testing.expectEqual(@as(usize, 1), table.count());

    // The session's output still reaches the pane that had it, never the newcomer.
    try testing.expect(table.pushTo(0x5E55, "prompt>") == .routed);
    try testing.expectEqual(@as(usize, 7), live.ring.len());
    try testing.expectEqual(@as(usize, 0), second.ring.len());

    // Once the live one is gone the id is free again (relaunch on a dead
    // ATTACH's channel deregisters first, then registers).
    table.deregister(0x5E55);
    try table.register(&second);
    try testing.expectEqual(@as(usize, 1), table.count());
}

test "ChannelTable: pre-register buffer flushes raced-in DATA in order (T06c)" {
    const alloc = testing.allocator;
    var table = ChannelTable.init(alloc);
    defer table.deinit();

    // Simulate the ATTACH replay race: multiple DATA frames land on the data lane
    // for a channel id BEFORE the caller registers it (the reply came on the
    // separate control lane).
    try testing.expect(table.pushTo(0x1234, "line-one\r\n") == .buffered);
    try testing.expect(table.pushTo(0x1234, "line-two\r\n") == .buffered);
    try testing.expect(table.pushTo(0x1234, "line-three\r\n") == .buffered);

    var ch = try Channel.init(alloc, 0x1234, .{ .capacity = 4096 });
    defer ch.deinit(alloc);
    try table.register(&ch);

    // All three frames survived and appear in arrival order.
    var dst: [64]u8 = undefined;
    const got = ch.pop(&dst);
    try testing.expectEqualSlices(u8, "line-one\r\nline-two\r\nline-three\r\n", dst[0..got.read]);
    // The pending entry was consumed (no leak, nothing left to flush).
    try testing.expectEqual(@as(usize, 0), table.pending.count());
}

test "ChannelTable: pre-register buffer respects the per-channel byte cap" {
    const alloc = testing.allocator;
    var table = ChannelTable.init(alloc);
    defer table.deinit();

    // Push more than one channel-ring's worth into an unregistered id; only the
    // cap is retained (excess dropped, matching the old bounded-drop behavior).
    const chunk = [_]u8{'x'} ** 4096;
    var pushed: usize = 0;
    while (pushed < ChannelTable.max_pending_bytes_per_channel + 4096 * 4) : (pushed += chunk.len) {
        _ = table.pushTo(0x99, &chunk);
    }
    const buf = table.pending.get(0x99).?;
    try testing.expectEqual(ChannelTable.max_pending_bytes_per_channel, buf.items.len);
}

test "ChannelTable: pre-register buffer bounds the number of pending channels" {
    const alloc = testing.allocator;
    var table = ChannelTable.init(alloc);
    defer table.deinit();

    // Beyond max_pending_channels distinct un-claimed ids, further ids are dropped
    // (hostile-input bound), never buffered.
    var id: u128 = 1;
    while (id <= ChannelTable.max_pending_channels) : (id += 1) {
        try testing.expect(table.pushTo(id, "a") == .buffered);
    }
    try testing.expectEqual(ChannelTable.max_pending_channels, table.pending.count());
    // One past the cap: still reported buffered (best-effort) but not retained.
    _ = table.pushTo(9999, "a");
    try testing.expectEqual(ChannelTable.max_pending_channels, table.pending.count());
    try testing.expect(table.pending.get(9999) == null);
}

test "Channel: signalExit sets isExited, publishes code/runtime, and wakes" {
    const alloc = testing.allocator;

    // A waker that records it fired, so we prove signalExit nudges the consumer.
    const Flag = struct {
        woke: bool = false,
        fn wake(ctx: *anyopaque) void {
            const self: *@This() = @ptrCast(@alignCast(ctx));
            self.woke = true;
        }
    };
    var flag: Flag = .{};

    var ch = try Channel.init(alloc, 7, .{
        .capacity = 64,
        .waker = .{ .ctx = &flag, .wakeFn = Flag.wake },
    });
    defer ch.deinit(alloc);

    // Before any signal: not exited.
    try testing.expect(!ch.isExited());
    try testing.expect(!flag.woke);

    ch.signalExit(137, 4242);

    // After signal: exited is observable, the cached code/runtime are visible
    // (acquire/release pairing), and the consumer was woken.
    try testing.expect(ch.isExited());
    try testing.expectEqual(@as(i64, 137), ch.exit_code);
    try testing.expectEqual(@as(u64, 4242), ch.runtime_ms);
    try testing.expect(flag.woke);
    try testing.expect(!ch.exitWasLost());
}

test "Channel: signalLost is an exit the consumer can tell apart, and clearExit re-arms it (T1793)" {
    const alloc = testing.allocator;
    const Flag = struct {
        woke: bool = false,
        fn wake(ctx: *anyopaque) void {
            const self: *@This() = @ptrCast(@alignCast(ctx));
            self.woke = true;
        }
    };
    var flag: Flag = .{};
    var ch = try Channel.init(alloc, 9, .{
        .capacity = 64,
        .waker = .{ .ctx = &flag, .wakeFn = Flag.wake },
    });
    defer ch.deinit(alloc);

    ch.signalLost(1500, "claude --resume");
    try testing.expect(ch.isExited());
    try testing.expect(ch.exitWasLost());
    try testing.expectEqualStrings("claude --resume", ch.lostCommand().?);
    try testing.expectEqual(@as(u64, 1500), ch.runtime_ms);
    try testing.expect(flag.woke);

    // The respawned child starts with no exit on record...
    ch.clearExit();
    try testing.expect(!ch.isExited());
    try testing.expect(ch.lostCommand() == null);

    // ...and its own ordinary exit is not mistaken for another loss.
    ch.signalExit(0, 10);
    try testing.expect(ch.isExited());
    try testing.expect(!ch.exitWasLost());

    // A loss with no recorded command carries none.
    ch.clearExit();
    ch.signalLost(1, null);
    try testing.expect(ch.exitWasLost());
    try testing.expect(ch.lostCommand() == null);
}

test "Channel: signalCwd hands each new directory to the consumer exactly once (T1583)" {
    const alloc = testing.allocator;
    const Flag = struct {
        woke: bool = false,
        fn wake(ctx: *anyopaque) void {
            const self: *@This() = @ptrCast(@alignCast(ctx));
            self.woke = true;
        }
    };
    var flag: Flag = .{};
    var ch = try Channel.init(alloc, 9, .{
        .capacity = 64,
        .waker = .{ .ctx = &flag, .wakeFn = Flag.wake },
    });
    defer ch.deinit(alloc);

    var seen: u32 = 0;
    var out: [Channel.max_cwd_len]u8 = undefined;

    // Nothing pushed yet: nothing to take.
    try testing.expect(ch.takeCwd(&seen, &out) == null);

    ch.signalCwd("C:\\work\\a");
    try testing.expect(flag.woke);
    try testing.expectEqualStrings("C:\\work\\a", ch.takeCwd(&seen, &out).?);
    // Taken once; the same value is not handed out again.
    try testing.expect(ch.takeCwd(&seen, &out) == null);

    // Two pushes between drains: the consumer sees only the latest.
    ch.signalCwd("C:\\work\\b");
    ch.signalCwd("C:\\work\\c");
    try testing.expectEqualStrings("C:\\work\\c", ch.takeCwd(&seen, &out).?);

    // Empty and over-long paths are dropped whole, never truncated.
    flag.woke = false;
    ch.signalCwd("");
    var long: [Channel.max_cwd_len + 1]u8 = @splat('x');
    ch.signalCwd(&long);
    try testing.expect(!flag.woke);
    try testing.expect(ch.takeCwd(&seen, &out) == null);
}

test "ChannelTable: withChannel delivers to a registered channel; unknown is graceful" {
    const alloc = testing.allocator;
    var table = ChannelTable.init(alloc);
    defer table.deinit();

    var ch = try Channel.init(alloc, 0xBEEF, .{ .capacity = 64 });
    defer ch.deinit(alloc);

    const Sig = struct {
        code: i64,
        runtime: u64,
        fn apply(self: @This(), c: *Channel) void {
            c.signalExit(self.code, self.runtime);
        }
    };

    // Unknown id (not yet registered): no crash, returns false.
    try testing.expect(!table.withChannel(0xBEEF, Sig{ .code = 1, .runtime = 0 }, Sig.apply));
    try testing.expect(!ch.isExited());

    try table.register(&ch);
    // Registered: the callback runs under the table lock and reaches the channel.
    try testing.expect(table.withChannel(0xBEEF, Sig{ .code = 9, .runtime = 11 }, Sig.apply));
    try testing.expect(ch.isExited());
    try testing.expectEqual(@as(i64, 9), ch.exit_code);
    try testing.expectEqual(@as(u64, 11), ch.runtime_ms);

    table.deregister(0xBEEF);
    // After deregister: unknown again (graceful).
    try testing.expect(!table.withChannel(0xBEEF, Sig{ .code = 0, .runtime = 0 }, Sig.apply));
}

// --- Concurrent SPSC integrity ------------------------------------------------

const SpscCtx = struct {
    ring: *InboundRing,
    total: usize,
    /// Set when the producer made no progress for the whole liveness bound —
    /// the consumer's post-join assert turns that into a red failure instead
    /// of the unbounded-loop wedge (T498; the T258 shape).
    timed_out: bool = false,
};

fn spscProducer(ctx: *SpscCtx) void {
    var produced: usize = 0;
    var timer = std.time.Timer.start() catch unreachable;
    while (produced < ctx.total) {
        // Pattern byte = low 8 bits of the absolute stream position.
        var chunk: [997]u8 = undefined; // odd size to misalign with capacity
        const want = @min(chunk.len, ctx.total - produced);
        for (0..want) |i| chunk[i] = @truncate(produced + i);
        var off: usize = 0;
        while (off < want) {
            const n = ctx.ring.push(chunk[off..want]);
            off += n;
            if (n == 0) {
                // Bounded on STALL, not on total duration: the timer resets on
                // every successful push, so a slow loaded box cannot spend it —
                // it fires only when the consumer NEVER drains again.
                if (timer.read() >= test_util.liveness_ns) {
                    ctx.timed_out = true;
                    return;
                }
                std.Thread.yield() catch {};
            } else timer.reset();
        }
        produced += want;
    }
}

test "InboundRing: concurrent SPSC streams 4 MiB without loss or corruption" {
    const alloc = testing.allocator;
    var ring = try InboundRing.init(alloc, 4096); // small ring, lots of backpressure
    defer ring.deinit(alloc);

    const total: usize = 4 * 1024 * 1024;
    var ctx: SpscCtx = .{ .ring = &ring, .total = total };

    // Started BEFORE the spawn: it is the only fallible step of the consumer
    // loop, and a failure after the spawn would return past the join and free
    // the ring under the live producer (T1505).
    var timer = try std.time.Timer.start();
    const producer = try std.Thread.spawn(.{}, spscProducer, .{&ctx});

    // Consumer runs on this thread: verify every byte matches its stream position.
    // The wait is bounded on STALL (timer resets on progress): if the producer
    // never pushes again, break out and fail red after the join, rather than
    // spinning forever with no failure text (T498; the T258 wedge shape).
    var consumed: usize = 0;
    var stalled = false;
    var corrupt = false;
    var dst: [577]u8 = undefined; // odd size, different from producer chunk
    while (consumed < total) {
        const n = ring.pop(&dst);
        if (n == 0) {
            if (timer.read() >= test_util.liveness_ns) {
                stalled = true;
                break;
            }
            std.Thread.yield() catch {};
            continue;
        }
        timer.reset();
        for (0..n) |i| {
            const expected: u8 = @truncate(consumed + i);
            if (dst[i] != expected) {
                corrupt = true;
                break;
            }
        }
        if (corrupt) break;
        consumed += n;
    }
    // Join BEFORE asserting: the producer's own stall bound guarantees it
    // exits, and an early `try` here would free the ring under a live thread.
    producer.join();
    try testing.expect(!corrupt);
    try testing.expect(!stalled);
    try testing.expect(!ctx.timed_out);
    try testing.expectEqual(total, consumed);
}

// --- The headline test: 4 channels, one firehose, no cross-pane HOL ----------

/// A ResetEvent-backed waker so the harness models the pane's `xev.Async`.
const EventWaker = struct {
    event: std.Thread.ResetEvent = .{},
    fn waker(self: *EventWaker) Waker {
        return .{ .ctx = self, .wakeFn = wakeImpl };
    }
    fn wakeImpl(ctx: *anyopaque) void {
        const self: *EventWaker = @ptrCast(@alignCast(ctx));
        self.event.set();
    }
};

const PaneConsumer = struct {
    ch: *Channel,
    waker: *EventWaker,
    quota: usize,
    // Drain gate: a slow pane waits on this before it starts draining, modeling
    // a deprioritized/congested pane. The firehose pane uses it to prove the
    // single-producer demux still services the quiet panes while it is blocked.
    gate: ?*std.Thread.ResetEvent,
    // Outputs:
    received: usize = 0,
    corrupt: bool = false,
    stalled: bool = false,
    resume_edges: usize = 0,

    fn run(self: *PaneConsumer) void {
        if (self.gate) |g| {
            // Congested pane: wait before draining — bounded, so a producer
            // that never releases the gate fails the test red instead of
            // wedging the join (T498; the T258 shape).
            g.timedWait(test_util.liveness_ns) catch {
                self.stalled = true;
                return;
            };
        }

        // The drain wait is bounded on STALL (timer resets on progress), so a
        // slow loaded box cannot spend it — it fires only when the producer
        // NEVER pushes to this pane again.
        var timer = std.time.Timer.start() catch unreachable;
        var dst: [8192]u8 = undefined;
        while (self.received < self.quota) {
            const p = self.ch.pop(&dst);
            if (p.read == 0) {
                if (timer.read() >= test_util.liveness_ns) {
                    self.stalled = true;
                    return;
                }
                self.waker.event.timedWait(2 * std.time.ns_per_ms) catch {};
                self.waker.event.reset();
                continue;
            }
            timer.reset();
            if (p.send_resume) self.resume_edges += 1;
            // Verify the per-channel byte pattern (continuity == no loss/reorder).
            for (0..p.read) |i| {
                const expected: u8 = @truncate(self.received + i);
                if (dst[i] != expected) {
                    self.corrupt = true;
                    return;
                }
            }
            self.received += p.read;
        }
    }
};

test "stress: 4 channels, one firehose, quiet panes are not HOL-blocked" {
    const alloc = testing.allocator;

    // Channel 0 is the firehose with a *gated* (congested) consumer; channels
    // 1..3 are quiet with fast consumers. A naive *blocking* producer would stall
    // inside channel 0's full ring and never service the quiet panes — and since
    // channel 0's consumer only starts draining after the quiet panes finish,
    // that design would deadlock this exact harness. The non-blocking `push` here
    // keeps the single demux thread servicing every channel, so it completes.
    const n_channels = 4;
    const fire_quota: usize = 1024 * 1024; // 1 MiB firehose
    const quiet_quota: usize = 256 * 1024; // 256 KiB each

    var channels: [n_channels]Channel = undefined;
    var wakers: [n_channels]EventWaker = .{ .{}, .{}, .{}, .{} };
    for (&channels, 0..) |*c, i| {
        c.* = try Channel.init(alloc, @intCast(i + 1), .{
            .capacity = default_capacity,
            .waker = wakers[i].waker(),
        });
    }
    defer for (&channels) |*c| c.deinit(alloc);

    // The firehose consumer waits on this gate until the quiet panes are done.
    var fire_gate: std.Thread.ResetEvent = .{};

    var consumers: [n_channels]PaneConsumer = undefined;
    for (&consumers, 0..) |*pc, i| {
        pc.* = .{
            .ch = &channels[i],
            .waker = &wakers[i],
            .quota = if (i == 0) fire_quota else quiet_quota,
            .gate = if (i == 0) &fire_gate else null,
        };
    }

    // Started BEFORE the consumers: a failure after them would return past the
    // joins and free `channels` under live threads (T1505).
    var stall_timer = try std.time.Timer.start();

    var threads: [n_channels]std.Thread = undefined;
    // A spawn that fails part-way leaves the earlier consumers running: open
    // the firehose gate and join them. Each one exits on its own stall bound,
    // so the join is bounded and the spawn error is what gets reported.
    var spawned: usize = 0;
    errdefer if (spawned < n_channels) {
        fire_gate.set();
        for (threads[0..spawned]) |t| t.join();
    };
    for (&threads, 0..) |*t, i| {
        t.* = try std.Thread.spawn(.{}, PaneConsumer.run, .{&consumers[i]});
        spawned = i + 1;
    }

    // The single demux/producer thread (this thread). Round-robin generate data
    // for all channels; never block on a full ring — hold the remainder and move
    // on (exactly what `FLOW{pause}` + "service the others" does in WP3).
    var produced: [n_channels]usize = .{0} ** n_channels;
    var pending: [n_channels]usize = .{0} ** n_channels; // bytes generated, not yet pushed
    var scratch: [n_channels][8192]u8 = undefined;
    var pause_edges: usize = 0;
    var quiet_done_announced = false;

    const quotas = [n_channels]usize{ fire_quota, quiet_quota, quiet_quota, quiet_quota };

    // Bounded on STALL like the consumers: if no ring accepts a single byte
    // for the whole liveness bound, break out and fail red after the joins
    // instead of spinning forever (T498).
    var producer_stalled = false;
    while (true) {
        var any_progress = false;
        var all_done = true;
        for (0..n_channels) |i| {
            const quota = quotas[i];
            // (Re)fill this channel's pending chunk from its quota if empty.
            if (pending[i] == 0 and produced[i] < quota) {
                const want = @min(scratch[i].len, quota - produced[i]);
                for (0..want) |k| scratch[i][k] = @truncate(produced[i] + k);
                pending[i] = want;
            }
            if (pending[i] > 0) {
                const chunk = scratch[i][0..pending[i]];
                const res = channels[i].push(chunk);
                if (res.send_pause) pause_edges += 1;
                if (res.written > 0) {
                    any_progress = true;
                    // Shift remainder to the front of the scratch chunk.
                    const rem = pending[i] - res.written;
                    if (rem > 0) {
                        std.mem.copyForwards(
                            u8,
                            scratch[i][0..rem],
                            scratch[i][res.written..pending[i]],
                        );
                    }
                    pending[i] = rem;
                    produced[i] += res.written;
                }
            }
            if (produced[i] < quota or pending[i] > 0) all_done = false;
        }

        // Once the three quiet channels are fully pushed, release the firehose
        // consumer so it can drain channel 0 and let the producer finish it.
        if (!quiet_done_announced and
            produced[1] == quiet_quota and pending[1] == 0 and
            produced[2] == quiet_quota and pending[2] == 0 and
            produced[3] == quiet_quota and pending[3] == 0)
        {
            quiet_done_announced = true;
            fire_gate.set();
        }

        if (all_done) break;
        if (any_progress) {
            stall_timer.reset();
        } else if (stall_timer.read() >= test_util.liveness_ns) {
            producer_stalled = true;
            break;
        }
        // If we couldn't push anything this round (all rings full), yield so the
        // consumers make progress instead of spinning hot.
        std.Thread.yield() catch {};
    }

    // Safety: if the quiet channels somehow never completed, still release the
    // gate so consumer threads can exit rather than hang the test.
    fire_gate.set();

    for (&threads) |t| t.join();

    // Every channel delivered its full quota with an intact byte pattern: proves
    // no loss, no reorder, and — critically — that the quiet panes completed
    // despite the firehose congestion (no cross-pane head-of-line blocking).
    try testing.expect(!producer_stalled);
    for (&consumers, 0..) |*pc, i| {
        try testing.expect(!pc.corrupt);
        try testing.expect(!pc.stalled);
        try testing.expectEqual(quotas[i], pc.received);
    }
    // The quiet panes were announced done before the firehose was even allowed to
    // drain — the structural proof that they were not HOL-blocked.
    try testing.expect(quiet_done_announced);
    // The firehose channel filled its ring and exercised the pause path.
    try testing.expect(pause_edges > 0);
}
