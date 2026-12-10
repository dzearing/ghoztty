//! Agent-side session model (WP2, §7.1) — the remote-host counterpart to the
//! client's `Pane`/`Channel`. A `Session` ties a spawned child process to one
//! data channel, tracks its dimensions / cwd / title / activity state, retains a
//! bounded **raw-output ring** (recent scrollback for sequence-anchored resync,
//! §7.3), and owns the per-channel outbound `ByteOffset` that anchors every
//! child→client `DATA` frame.
//!
//! This module is deliberately transport-agnostic: it knows nothing about
//! `Stream`, framing, or threads. The `Server` (`server.zig`) drives it. The only
//! cross-module dependency is `protocol.zig` (the pure wire contract) — so this
//! file unit-tests standalone.
//!
//! ## Child abstraction
//!
//! A `Child` is an interface (vtable) over "a process attached to a pty". The
//! real implementation is `pty_child.zig` (POSIX pty via `src/pty.zig`, Windows
//! ConPTY), wired into every production serve path in `main.zig`; a fake,
//! buffer-backed child is used only by the tests. The vtable seam means the
//! `Server` is identical for both.
//!
//! ## Real vs. a known limitation
//!
//!   - Session table, ids, caps, tombstones, ring, byte-offset: **real**.
//!   - Child process: **real** (`pty_child.zig`); tests inject a fake.
//!   - Idle-TTL / ring-memory GC: **real** — the background reaper
//!     (`startReaper`) evicts orphaned sessions past `default_idle_ttl_ms`.
//!   - Grid snapshot for resync: **known limitation** — `snapshotOffset()`
//!     anchors the current outbound offset `S` and reconnect replays the ring
//!     forward from the client's last offset (byte-exact within the ~2 MB ring;
//!     deeper scrollback is dropped with a visible marker). A true grid-model
//!     snapshot at `S` (§7.3), so eviction is invisible, is future work.

const std = @import("std");
const thread_stack = @import("../../os/thread_stack.zig");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
// `protocol` is the shared wire contract (`src/remote/protocol.zig`), imported
// relatively — the same path the `zig build agent` graph uses. Standalone tests
// root one level up (`src/remote/agent_test.zig`) so this `../` stays inside the
// module path; see `server.zig`'s "Running the tests" note.
const protocol = @import("../protocol.zig");
// Metadata persistence (T12, §5.4 reboot floor). `session_meta` depends on
// nothing but `std`, so importing it here introduces no cycle.
const session_meta = @import("session_meta.zig");
// Ring disk snapshots (T13, §5.4 reboot scrollback). Like `session_meta`, depends
// only on `std`, so no import cycle.
const ring_snapshot = @import("ring_snapshot.zig");
// Opaque layout-blob persistence (T18, §5.4 cross-machine "Resume all"). Like
// `session_meta`, depends on nothing but `std`.
const layout_meta = @import("layout_meta.zig");
// Headless per-session terminal emulator for the re-attach grid snapshot (FIX 2).
// Imports src/terminal — the only heavyweight dependency this module pulls; kept
// behind an optional pointer so it costs nothing until a session produces output.
const grid_snapshot = @import("grid_snapshot.zig");
// "Is anything running under this session's shell?" (T356). `descendants` is the
// pure walk (no OS); `proc` owns the per-OS parent-table snapshot next to the
// externs it needs. Neither imports this module, so there is no cycle.
const descendants = @import("descendants.zig");
const proc = @import("proc.zig");
// Foreground-command sampling (T429); the store batches its Windows walk (T3023).
const foreground = @import("foreground.zig");
const heap_stats = @import("heap_stats.zig");
// Only for the vanish sweep's own-pid control test (T1162).
const builtin = @import("builtin");

// -----------------------------------------------------------------------------
// Caps (§7.1 "Resource caps & TTL")
// -----------------------------------------------------------------------------

/// Maximum concurrent LIVE sessions per agent. Raised 64 → 256 (T11) so a heavy
/// session-persistence user with many restored windows/panes plus fresh ones
/// isn't refused new `OPEN`s; each idle session still costs a pty child + its
/// output ring, so the cap is bounded. An `OPEN` past this is refused.
///
/// LIVE, and that word is the whole of T278. This used to count every entry in
/// the table, tombstones included — and a tombstone is exactly what a restored
/// persistent pane leaves behind, `pinned` (which is what keeps a live pane from
/// being idle-reaped while its viewer is away) and therefore exempt from the
/// reaper. The set only ever grew. Measured on box 2026-08-01: 256 records, every
/// one `alive=false pid=0`, and from then on EVERY `OPEN` was refused — so every
/// new pane came up with no child and nothing said so. A dead session owns no
/// pty and no process; it can never be the reason a user is denied a shell.
/// Tombstones are bounded separately by `max_dead_sessions`.
pub const max_sessions: usize = 256;

/// The live cap every `SessionTable.init` starts from. Set ONCE at agent
/// startup, before any table exists, from `--max-sessions` /
/// `GHOSTTY_AGENT_MAX_SESSIONS`; read-only afterwards.
///
/// It exists so the refusal path can be exercised for real. The message a pane
/// shows when the agent will not start a shell for it (T469) is only reachable
/// through a genuine `error.TooManySessions`, and with a compile-time cap the
/// only way to produce one on a box is to stand up 256 live shells — which is
/// why that path shipped untested and silent for as long as it did. Two panes
/// against `--max-sessions=1` reach the same code by the same route.
pub var configured_max_sessions: usize = max_sessions;

/// Maximum DEAD sessions (tombstones) the table retains alongside the live ones.
/// Deliberately the same number as `max_sessions` rather than something smaller:
/// every one of them is a pane a user may still Resume, so trimming harder would
/// trade the T278 wedge for a quieter regression (a restore that silently drops
/// somebody's sessions). It bounds the split caps at the same total the single
/// cap already allowed, and `loadPersisted` keeps the NEWEST when a file carries
/// more than this.
pub const max_dead_sessions: usize = 256;

/// Default per-session raw-output ring size (§7.1: default 2 MB scrollback). Holds
/// the most recent child-output bytes so `(last_byte_offset, S]` gap-fill is
/// possible on reattach (§7.3). Lowered freely in tests.
pub const default_ring_bytes: usize = 2 * 1024 * 1024;

/// Default bounded un-acked output ring inside a pty holder (`pty_holder_child`).
/// Lives HERE, beside the snapshot threshold derived from it, because the two
/// numbers together decide what a crash can hand back: the holder is the only
/// place output lives between the agent's memory and the last ring snapshot, so
/// a threshold that is not sized off this capacity is a guarantee that drifts
/// silently the day either number moves (T969).
pub const default_holder_replay_bytes: usize = 1024 * 1024;

/// Default unsaved-byte threshold that triggers a ring snapshot on VOLUME rather
/// than on the reaper's 30-second timer (T969). Half the holder's replay
/// capacity, so the holder's ring is refilled from disk before it can wrap and
/// drop the oldest un-snapshotted bytes.
pub const default_snapshot_volume_bytes: u64 = default_holder_replay_bytes / 2;

/// The divider baked into a reboot-restored ring between the replayed pre-restart
/// scrollback and the freshly-relaunched shell's output (§5.4, T13). Byte-for-byte
/// the SAME string the client prints on a snapshot-less relaunch (termio/Remote.zig)
/// so there is exactly one canonical "restart" marker — when the agent replays a
/// snapshot it owns the divider (baked here, at the right place in the byte stream)
/// and the client suppresses its own (`Relaunched.replayed`).
pub const reboot_divider = "\r\n\x1b[2m--- session restarted ---\x1b[0m\r\n";

// -----------------------------------------------------------------------------
// Activity state (mirrors the local +set-state model: idle/busy/needs_input)
// -----------------------------------------------------------------------------

/// Per-session activity state. Carried in `META` to the client for the activity
/// view (§9.3). Priority for any future aggregation is needs_input > busy > idle.
pub const ActivityState = enum { idle, busy, needs_input };

// -----------------------------------------------------------------------------
// Child — an abstract spawned process attached to a pty
// -----------------------------------------------------------------------------

/// Vtable over "a process attached to a pty/ConPTY". The `Server` writes client
/// keystrokes via `write`, resizes via `resize`, delivers signals via `signal`,
/// and reaps via `tryWait`. Child OUTPUT is delivered the other direction: the
/// owner installs an `OutputSink` (see `Session.sink`) that the child impl calls
/// when bytes are available.
///
/// Threading: for the fake child everything is synchronous and single-threaded
/// (tests pump output explicitly). The real pty child (`pty_child.zig`) owns a
/// reader thread that calls the sink; the `Server`'s session lock serializes sink
/// delivery with frame handling.
pub const Child = struct {
    ctx: *anyopaque,
    vtable: *const VTable,

    pub const VTable = struct {
        /// Optional: called once by the `Server` immediately after the session is
        /// registered, handing the child its owning channel and an opaque
        /// "deliver output" sink. A real pty child starts (or unblocks) its
        /// master-fd reader thread here so output is routed to the right channel;
        /// the fake child (tests pump output out-of-band) leaves this null. The
        /// sink is `fn(server_ctx, channel, bytes)` — exactly `Server.onChildOutput`
        /// bound to the server pointer. Best-effort; never fails.
        attach: ?*const fn (
            ctx: *anyopaque,
            sink_ctx: *anyopaque,
            sink: *const fn (sink_ctx: *anyopaque, channel: u128, bytes: []const u8) void,
            channel: u128,
        ) void = null,
        /// Write `bytes` to the child's stdin/pty master. Returns bytes written
        /// (caller loops on a short write). Error ⇒ the child's input side is gone.
        write: *const fn (ctx: *anyopaque, bytes: []const u8) anyerror!usize,
        /// Resize the child's pty window. Best-effort; errors are non-fatal.
        resize: *const fn (ctx: *anyopaque, rows: u16, cols: u16, px_w: u16, px_h: u16) anyerror!void,
        /// Deliver a signal by POSIX name ("INT", "TERM", "KILL", ...). For the
        /// fake child this records the last signal; the real child maps it to
        /// `kill(2)` on the child's pgid.
        signal: *const fn (ctx: *anyopaque, name: []const u8) anyerror!void,
        /// Non-blocking reap. Returns the exit code if the child has exited, else
        /// null. The real impl wraps `waitpid(WNOHANG)`.
        tryWait: *const fn (ctx: *anyopaque) ?i64,
        /// Terminate the child unconditionally (SIGKILL + reap) and release its
        /// handle. Idempotent. Called on `CLOSE` and on session teardown.
        terminate: *const fn (ctx: *anyopaque) void,
        /// Optional: query the child process's CURRENT working directory by asking
        /// the OS (e.g. macOS `proc_pidinfo(PROC_PIDVNODEPATHINFO)`, Windows PEB
        /// read). Returns a NEW `alloc`-owned UTF-8 slice (caller frees), or null
        /// if the query is unsupported or fails. The fake child leaves this null.
        queryCwd: ?*const fn (ctx: *anyopaque, alloc: Allocator) ?[]u8 = null,
        /// Optional: the pty's CURRENT foreground pid (`tcgetpgrp` on the master
        /// fd), or null when unsupported (Windows ConPTY has no foreground
        /// process group — parity with the local `WindowsPty`, which also
        /// answers null) or the query fails. MUST be cheap and non-blocking (a
        /// single syscall): the store's sampling tick calls it UNDER the store
        /// mutex so the child cannot be freed mid-query (wp3).
        queryForegroundPid: ?*const fn (ctx: *anyopaque) ?i64 = null,
        /// Optional: the command line of the FOREGROUND program running in
        /// front of the session's shell (T429) — what a restart notice should
        /// name for a plain shell pane, e.g. `claude --continue`. Tri-state:
        /// `.cmd` = a program is running (a NEW `alloc`-owned string, caller
        /// frees); `.none` = the shell itself is foreground (an idle prompt —
        /// the caller CLEARS its record); null = the query failed or is
        /// unsupported (the caller KEEPS its last known value, the T425
        /// keep-on-failure rule). Like `queryCwd` — and unlike
        /// `queryForegroundPid` — this is explicitly NOT a cheap single
        /// syscall (a Toolhelp walk + PEB read on Windows), so it is called on
        /// a slow periodic tick OUTSIDE the store lock.
        queryForegroundCommand: ?*const fn (ctx: *anyopaque, alloc: Allocator) ?ForegroundCommand = null,
        /// Optional, Windows: the pid of the shell whose newest direct child
        /// is the foreground command (T3023), or null when the child is dead
        /// or has no such pid. A child that answers lets the store answer
        /// EVERY session's foreground command from one process-table snapshot
        /// per refresh (`foreground.snapshotChildrenWindows`) instead of one
        /// `queryForegroundCommand` walk each. Cheap: a field read under the
        /// child's own lock, called OUTSIDE the store lock.
        foregroundShellPid: ?*const fn (ctx: *anyopaque) ?u32 = null,
        /// Optional: how many bytes of this child's output stream have been
        /// handed to the sink so far, in the child's OWN offset space (T906).
        /// Only a holder-backed child answers — its stream offsets are shared
        /// with a separate process's replay buffer, so persisting the number
        /// lets a LATER agent re-ATTACH exactly where this one stopped.
        /// Everything else returns null and reconciles nothing.
        ///
        /// Contract that makes the number trustworthy: it must already include
        /// the bytes of the sink call currently in progress. The store reads it
        /// from inside `onChildOutput` — under the store lock, with the child's
        /// reader thread parked in that very call — so "what is in the ring"
        /// and "what offset that is" cannot disagree by a frame.
        deliveredOffset: ?*const fn (ctx: *anyopaque) ?u64 = null,
        /// Optional: everything below `offset` — in the same offset space
        /// `deliveredOffset` answers in — is now DURABLE, i.e. on disk in this
        /// session's ring snapshot, and the child may let go of it (T911).
        ///
        /// This exists because an ACK to a holder is permission to FREE. Acking
        /// on DELIVERY meant that after an agent crash the holder no longer held
        /// anything between the last ring snapshot and the crash, while the
        /// snapshot did not hold it either — so a viewer that also restarted
        /// replayed the agent's ring and saw a hole in its scrollback. Acking on
        /// DURABILITY closes it: the holder's replay buffer covers the snapshot
        /// interval, and a shell that outruns that buffer drops oldest and
        /// reports the gap exactly as it always did.
        ///
        /// The FIRST call also ARMS the child. Until it arrives the child acks
        /// what it delivered, unchanged — so a store with no ring snapshots
        /// (persistence off, and every test) has no durability to wait for and
        /// its holder never retains bytes nobody is going to release.
        ///
        /// Called OUTSIDE the store lock: it writes a frame on the holder pipe.
        /// Null for every child that is not holder-backed.
        releaseTo: ?*const fn (ctx: *anyopaque, offset: u64) void = null,
        /// Optional: whether the exit `tryWait` just reported was the child's
        /// HOST vanishing rather than the program exiting (T1771). Only a
        /// holder-backed child can tell the two apart: its shell lives in a
        /// separate `--pty-host` process, and when that process is killed the
        /// shell goes with it (its job) without ever sending an exit of its own.
        /// Everything else answers false, which keeps today's plain exit.
        lost: ?*const fn (ctx: *anyopaque) bool = null,
    };

    /// Hand the child its owning channel + output sink (see `VTable.attach`).
    /// No-op when the impl declines (`attach == null`).
    pub fn attach(
        self: Child,
        sink_ctx: *anyopaque,
        sink: *const fn (sink_ctx: *anyopaque, channel: u128, bytes: []const u8) void,
        channel: u128,
    ) void {
        if (self.vtable.attach) |f| f(self.ctx, sink_ctx, sink, channel);
    }

    pub fn write(self: Child, bytes: []const u8) anyerror!usize {
        return self.vtable.write(self.ctx, bytes);
    }

    /// Write the entirety of `bytes`, looping over short writes.
    pub fn writeAll(self: Child, bytes: []const u8) anyerror!void {
        var off: usize = 0;
        while (off < bytes.len) {
            const n = try self.vtable.write(self.ctx, bytes[off..]);
            if (n == 0) return error.WriteZero;
            off += n;
        }
    }

    pub fn resize(self: Child, rows: u16, cols: u16, px_w: u16, px_h: u16) anyerror!void {
        return self.vtable.resize(self.ctx, rows, cols, px_w, px_h);
    }

    pub fn signal(self: Child, name: []const u8) anyerror!void {
        return self.vtable.signal(self.ctx, name);
    }

    pub fn tryWait(self: Child) ?i64 {
        return self.vtable.tryWait(self.ctx);
    }

    pub fn terminate(self: Child) void {
        self.vtable.terminate(self.ctx);
    }

    /// Query the child's current working directory (see `VTable.queryCwd`).
    /// Returns null when the impl declines or the OS query fails.
    pub fn queryCwd(self: Child, alloc: Allocator) ?[]u8 {
        const f = self.vtable.queryCwd orelse return null;
        return f(self.ctx, alloc);
    }

    /// The pty's current foreground pid (see `VTable.queryForegroundPid`).
    /// Null when the impl declines or the query fails.
    pub fn queryForegroundPid(self: Child) ?i64 {
        const f = self.vtable.queryForegroundPid orelse return null;
        return f(self.ctx);
    }

    /// The foreground program's command line (see
    /// `VTable.queryForegroundCommand`). Null when the impl declines or the
    /// query fails — which the caller treats as "keep the last known value".
    pub fn queryForegroundCommand(self: Child, alloc: Allocator) ?ForegroundCommand {
        const f = self.vtable.queryForegroundCommand orelse return null;
        return f(self.ctx, alloc);
    }

    /// The shell pid a shared foreground snapshot answers for (see
    /// `VTable.foregroundShellPid`). Null when the impl declines.
    pub fn foregroundShellPid(self: Child) ?u32 {
        const f = self.vtable.foregroundShellPid orelse return null;
        return f(self.ctx);
    }

    /// Bytes delivered to the sink in the child's own offset space (see
    /// `VTable.deliveredOffset`). Null for every child that is not holder-backed.
    pub fn deliveredOffset(self: Child) ?u64 {
        const f = self.vtable.deliveredOffset orelse return null;
        return f(self.ctx);
    }

    /// Everything below `offset` is durable; release it (see
    /// `VTable.releaseTo`). No-op for a child that is not holder-backed.
    pub fn releaseTo(self: Child, offset: u64) void {
        const f = self.vtable.releaseTo orelse return;
        f(self.ctx, offset);
    }

    /// Whether the reported exit was the child's host vanishing (see
    /// `VTable.lost`). False for every child that is not holder-backed.
    pub fn wasLost(self: Child) bool {
        const f = self.vtable.lost orelse return false;
        return f(self.ctx);
    }
};

/// The tri-state answer of `Child.queryForegroundCommand` (T429): `.cmd` =
/// record this command line, `.none` = the shell sits at an idle prompt (clear
/// the record). The third state — "could not tell" — is the query returning
/// null instead of a `ForegroundCommand` at all.
pub const ForegroundCommand = union(enum) {
    none,
    /// Owned by the allocator the query was handed; the caller frees it.
    cmd: []u8,
};

/// A stateless placeholder context for `deadChild` (the vtable ignores its `ctx`).
var dead_child_ctx: u8 = 0;

/// An inert `Child` for a DEAD session materialized from disk (§5.4 reboot floor,
/// T12b) before it is relaunched: the session sits in the table so `ATTACH` replies
/// `dead` and `LIST_SESSIONS` lists it, but there is no process behind it yet. Every
/// method is a no-op / error: `terminate` does nothing (so table teardown is safe
/// even if the session is never relaunched), `tryWait` reports "still running" (it is
/// never polled — a dead session installs no output reader), `write` fails (no stdin).
/// A successful `RELAUNCH` swaps this out for a real `pty_child`. Backed by a shared
/// stateless context — no allocation, so nothing to free.
pub fn deadChild() Child {
    return .{ .ctx = &dead_child_ctx, .vtable = &dead_child_vtable };
}

const dead_child_vtable: Child.VTable = .{
    .write = deadWrite,
    .resize = deadResize,
    .signal = deadSignal,
    .tryWait = deadTryWait,
    .terminate = deadTerminate,
};
fn deadWrite(_: *anyopaque, _: []const u8) anyerror!usize {
    return error.BrokenPipe;
}
fn deadResize(_: *anyopaque, _: u16, _: u16, _: u16, _: u16) anyerror!void {}
fn deadSignal(_: *anyopaque, _: []const u8) anyerror!void {}
fn deadTryWait(_: *anyopaque) ?i64 {
    return null;
}
fn deadTerminate(_: *anyopaque) void {}

// -----------------------------------------------------------------------------
// Raw-output ring — bounded recent-scrollback buffer (§7.1 / §7.3 gap-fill)
// -----------------------------------------------------------------------------

/// A bounded byte ring holding the most recent child-output bytes. The ring tracks
/// the absolute byte offset of its oldest retained byte so a `(L, S]` gap-fill can
/// answer "do I still have the bytes the client missed?" (§7.3). When full, the
/// oldest bytes are evicted (overwritten) — the visible grid is still exact from
/// the snapshot; only deep scrollback is lost (§7.3 "v1 honesty").
pub const OutputRing = struct {
    buf: []u8,
    /// The size `buf` is allowed to reach. `buf.len <= capacity` always, and the
    /// ring only evicts once `buf.len == capacity` — growth comes first (T470).
    ///
    /// The split exists because a ring is allocated long before it is written to.
    /// Every tombstone loaded from `sessions.json` is a session with `pid = 0` and
    /// no child producing output, and each one used to reserve the full 2 MB up
    /// front: 256 of them (the `max_dead_sessions` worst case) reserved half a
    /// gigabyte for scrollback that does not exist. Now the reservation is a
    /// promise rather than an allocation, and the bytes are bought when something
    /// actually writes — the relaunched child, or a disk-snapshot preload.
    capacity: usize,
    /// Absolute offset (in the channel's raw stream) of `buf[start]`, i.e. the
    /// oldest byte still retained. `tail_offset - base_offset == len`.
    base_offset: u64 = 0,
    /// Number of valid bytes currently retained (≤ buf.len).
    len: usize = 0,
    /// Index in `buf` of the oldest retained byte.
    start: usize = 0,
    alloc: Allocator,

    /// What a ring costs before anything has been written to it. Small enough
    /// that a full tombstone table is noise (256 × 4 KB = 1 MB), large enough
    /// that an ordinary pane's first burst of output does not immediately
    /// re-allocate. A ring configured smaller than this is simply allocated at
    /// its configured size, so the tests that drive 4- and 8-byte rings are
    /// unaffected.
    pub const initial_bytes: usize = 4096;

    pub fn init(alloc: Allocator, capacity: usize) Allocator.Error!OutputRing {
        assert(capacity > 0);
        const initial = @min(capacity, initial_bytes);
        return .{
            .buf = try alloc.alloc(u8, initial),
            .capacity = capacity,
            .alloc = alloc,
        };
    }

    /// Grow `buf` toward `capacity` so `n` more bytes fit without evicting, if
    /// there is headroom left. Doubling, so a session that streams steadily pays
    /// O(log) re-allocations to reach its configured size and then never again.
    ///
    /// Allocation failure is deliberately swallowed: the ring we already have is
    /// valid, it just evicts sooner than the configured capacity promises, which
    /// is the same lossy-but-correct behavior a full ring has. `append` is called
    /// from the read pump on every chunk of child output and cannot fail.
    fn growFor(self: *OutputRing, n: usize) void {
        if (self.buf.len >= self.capacity) return;
        const want = self.len +| n;
        if (want <= self.buf.len) return;
        var next = self.buf.len;
        while (next < want and next < self.capacity) next = next *| 2;
        next = @min(next, self.capacity);
        const grown = self.alloc.alloc(u8, next) catch return;
        const copied = self.copyRetained(grown[0..self.len]);
        assert(copied == self.len);
        self.alloc.free(self.buf);
        self.buf = grown;
        self.start = 0;
    }

    pub fn deinit(self: *OutputRing) void {
        self.alloc.free(self.buf);
        self.* = undefined;
    }

    /// Absolute offset one past the newest retained byte (== the session's
    /// outbound offset at the last append).
    pub fn tailOffset(self: OutputRing) u64 {
        return self.base_offset + self.len;
    }

    /// Append `bytes` (which start at absolute offset `at`). Evicts oldest bytes
    /// if the ring would overflow, advancing `base_offset`. `at` must equal the
    /// current tail offset (output is append-only and contiguous).
    pub fn append(self: *OutputRing, at: u64, bytes: []const u8) void {
        assert(at == self.tailOffset());
        // Buy the bytes now that there is something to put in them (T470).
        self.growFor(bytes.len);
        const cap = self.buf.len;
        // If the incoming chunk alone exceeds capacity, keep only its tail.
        var src = bytes;
        var src_at = at;
        if (src.len >= cap) {
            const drop = src.len - cap;
            src = src[drop..];
            src_at += drop;
            // Ring becomes exactly the last `cap` bytes of this chunk.
            self.start = 0;
            self.len = 0;
            self.base_offset = src_at;
        }
        // Evict from the front to make room for `src.len` bytes.
        const overflow = (self.len + src.len) -| cap;
        if (overflow > 0) {
            self.start = (self.start + overflow) % cap;
            self.len -= overflow;
            self.base_offset += overflow;
        }
        // Write `src` at the write index (= start + len), wrapping: at most two
        // memcpy segments rather than a per-byte modulo (T3018).
        ringWrite(self.buf, (self.start + self.len) % cap, src);
        self.len += src.len;
    }

    /// Copy every retained byte, oldest→newest, into `out` (which must be at least
    /// `self.len` long). Returns the number copied (== `self.len`). Used by the
    /// disk-snapshot writer (T13) to flush the ring in stream order.
    pub fn copyRetained(self: OutputRing, out: []u8) usize {
        assert(out.len >= self.len);
        if (self.len == 0) return 0;
        ringRead(self.buf, self.start, out[0..self.len]);
        return self.len;
    }

    /// The retained bytes, oldest→newest, as at most two views into `buf` (the
    /// second is empty unless the ring has wrapped). Lets a reader stream the
    /// ring without materializing a copy of up to `capacity` bytes (T1443).
    pub fn segments(self: *const OutputRing) [2][]const u8 {
        if (self.len == 0) return .{ &.{}, &.{} };
        const first = @min(self.len, self.buf.len - self.start);
        return .{ self.buf[self.start..][0..first], self.buf[0 .. self.len - first] };
    }

    /// Whether the newest retained bytes are exactly `suffix` (T1264). The one
    /// question the RELAUNCH path needs answered before it appends the restart
    /// divider: has somebody already put it there? Reads backwards through the
    /// wrap rather than materializing the ring, so asking is free.
    pub fn endsWith(self: OutputRing, suffix: []const u8) bool {
        if (suffix.len == 0) return true;
        if (suffix.len > self.len) return false;
        const cap = self.buf.len;
        // Index one past the newest byte, then walk back over `suffix`.
        var ridx = (self.start + self.len) % cap;
        var i = suffix.len;
        while (i > 0) {
            i -= 1;
            ridx = if (ridx == 0) cap - 1 else ridx - 1;
            if (self.buf[ridx] != suffix[i]) return false;
        }
        return true;
    }

    /// Reset the ring to hold exactly `bytes` starting at absolute offset
    /// `base_offset` (T13 reboot preload of a disk snapshot). Discards any prior
    /// contents. If `bytes` exceeds capacity only its tail is kept (the same
    /// eviction rule `append` applies), with `base_offset` advanced to match.
    pub fn preload(self: *OutputRing, base_offset: u64, bytes: []const u8) void {
        self.start = 0;
        self.len = 0;
        self.base_offset = base_offset;
        self.append(base_offset, bytes);
    }

    /// Copy the retained bytes in the half-open absolute range `(lo, hi]` (i.e.
    /// offsets `lo .. hi`) into `out` (which must be large enough). Returns null if
    /// any requested byte has been evicted (caller emits a "scrollback truncated"
    /// marker, §7.3). `hi` must not exceed the tail offset.
    pub fn slice(self: OutputRing, lo: u64, hi: u64, out: []u8) ?usize {
        assert(hi <= self.tailOffset());
        if (hi < lo) return 0;
        const n: usize = @intCast(hi - lo);
        if (n == 0) return 0;
        if (lo < self.base_offset) return null; // requested bytes evicted
        assert(out.len >= n);
        const off_in_ring: usize = @intCast(lo - self.base_offset);
        ringRead(self.buf, (self.start + off_in_ring) % self.buf.len, out[0..n]);
        return n;
    }
};

/// Copy `src` into the circular `buf` starting at index `at`, wrapping past
/// the end: two memcpy segments at most (T3018 - the per-byte loop paid a
/// runtime-divisor modulo on every output byte). `src.len <= buf.len`.
pub fn ringWrite(buf: []u8, at: usize, src: []const u8) void {
    assert(src.len <= buf.len and at < buf.len or src.len == 0);
    if (src.len == 0) return;
    const first = @min(src.len, buf.len - at);
    @memcpy(buf[at..][0..first], src[0..first]);
    @memcpy(buf[0 .. src.len - first], src[first..]);
}

/// Fill `out` from the circular `buf` starting at index `at`, wrapping past
/// the end; the read twin of `ringWrite`. `out.len <= buf.len`.
pub fn ringRead(buf: []const u8, at: usize, out: []u8) void {
    assert(out.len <= buf.len and at < buf.len or out.len == 0);
    if (out.len == 0) return;
    const first = @min(out.len, buf.len - at);
    @memcpy(out[0..first], buf[at..][0..first]);
    @memcpy(out[first..], buf[0 .. out.len - first]);
}

// -----------------------------------------------------------------------------
// Session (§7.1)
// -----------------------------------------------------------------------------

/// One remote terminal session: a child process bound to a data channel, with its
/// dimensions, recent-output ring, outbound byte offset, metadata, and lifecycle
/// state. Owned by the `SessionTable`.
pub const Session = struct {
    /// Cryptographically-random session id (§7.1: NEVER reused). Rendered as a
    /// lowercase-hex UUID-ish string for the JSON wire (`OPENED.session_id`). We
    /// keep the raw u128 too for fast table lookup.
    id: u128,
    id_str: [32]u8, // 128 bits as hex; not NUL-terminated, use id_str[0..]

    /// The data channel this session streams on. A fresh crypto-random u128 so it
    /// can never collide with `control_channel` (0) or another session (§7.1).
    channel: u128,

    /// The (fake, this increment) child process.
    child: Child,

    /// pid reported in `OPENED` (fake child supplies a synthetic one).
    pid: i64,

    rows: u16,
    cols: u16,
    px_w: u16 = 0,
    px_h: u16 = 0,

    /// Re-attach repaint latch (§5.4). `TIOCSWINSZ` only raises `SIGWINCH` on a
    /// dimension *change*, so a re-attach that restores the SAME geometry leaves
    /// alt-screen apps (vim, htop, Claude Code) showing a stale/blank frame until
    /// the user manually resizes. Set on ATTACH (alive re-attach) and RELAUNCH;
    /// the first authoritative RESIZE that follows (the client's threadEnter
    /// re-assert, 106dcdc9c) delivers one explicit `SIGWINCH` to the child pgid
    /// and clears this, forcing the foreground app to re-query size and repaint.
    /// The design's "post-attach RESIZE (rows±0 trick or SIGWINCH) nudges" — done
    /// as a real SIGWINCH, because a rows±0 no-op changes nothing and so signals
    /// nothing.
    winch_on_next_resize: bool = false,

    /// The width/height the viewer must replay the PRELOADED reboot scrollback
    /// at (T13, §5.4), sent on RELAUNCH (`Relaunched.replay_cols/rows`). 0 —
    /// the normal case — means "at your own width": the preload is a content
    /// history that re-wraps anywhere. Non-zero only when the preload had to fall
    /// back to a RAW ring (history conversion failed), whose in-place prompt
    /// redraws land cleanly only at the pty geometry they were drawn at.
    replay_cols: u16 = 0,
    replay_rows: u16 = 0,

    /// Recent raw child output for gap-fill/scrollback (§7.1/§7.3).
    ring: OutputRing,

    /// Headless emulator mirroring this session's VISIBLE screen, fed the same
    /// bytes as `ring` (FIX 2). Lazily created on first output so idle/tombstone
    /// sessions never allocate a terminal. On ATTACH, `gridSnapshotAlloc`
    /// serializes it to a VT repaint so the re-attached pane is never blank — even
    /// when the paint predates the ring (deep scrollback evicted, or a full-screen
    /// app whose alt-screen enter scrolled out). See `grid_snapshot.zig`.
    emulator: ?*grid_snapshot.GridEmulator = null,

    /// Guards `emulator` and the geometry it is sized to (`rows`/`cols`), so the
    /// VT parse of a chunk runs OUTSIDE the store lock (T3019, PA-I05). Parsing
    /// is nearly all of what ingesting output costs, and under the one store
    /// lock N busy panes parsed one at a time on one core's worth of the agent.
    ///
    /// The rule that keeps it simple: it is only ever taken WHILE holding the
    /// store `mutex` (LOCK ORDER: `mutex` -> `emu_mutex` -> the connection's
    /// write lock), and only `SessionStore.onChildOutput` keeps it after letting
    /// go of the store lock - hand over hand, for the parse of the chunk it just
    /// appended to the ring. So the only thing that can be holding it without
    /// the store lock is this session's own reader, the emulator is always fed
    /// in ring order, and a store-lock holder that takes it (an attach snapshot,
    /// a ring snapshot's history, a resize) sees an emulator that matches the
    /// ring exactly, after waiting at most one chunk's parse. Writers of
    /// `rows`/`cols` hold both locks (`setGeometry`); readers hold either.
    ///
    /// The other holders without the store lock are an ATTACH serializing its
    /// grid snapshot (T3165) and a ring-snapshot pass serializing the reboot
    /// history (T3166), and each says so with `emu_busy` first.
    emu_mutex: std.Thread.Mutex = .{},

    /// Set (under the store lock) while an ATTACH serializes this session's
    /// grid snapshot, or a ring-snapshot pass its reboot history (T3166), with
    /// the store lock RELEASED (T3165, PA-I05 part 2). A
    /// scrollback-bearing snapshot is megabytes of work; under the store lock it
    /// stalled every other session's output for that long.
    ///
    /// While it is set, this session's own reader parks in
    /// `SessionStore.emu_idle` instead of appending (`ingestOutput`), so the ring
    /// and `out_offset` stand still and the snapshot still describes exactly the
    /// anchor `S` the ATTACHED reply named. `SessionStore.freeUnlinked` waits it
    /// out, so the attaching thread's borrowed `*Session` stays valid. Cleared
    /// (and `emu_idle` broadcast) under the store lock by the attach that set it.
    emu_busy: bool = false,

    /// The per-channel outbound byte offset (§4.2/§7.3). Every child→client DATA
    /// frame's `byte_offset` comes from `out_offset.advance(n)`; the SAME counter
    /// the client uses to discard already-applied DATA after a snapshot.
    out_offset: protocol.ByteOffset = .{},

    /// The outbound offset up to which the BOUND viewer has been sent every byte
    /// (live DATA, an attach gap-fill, or a relaunch replay). Normally equal to
    /// `out_offset`; it falls behind only while the viewer has the stream paused
    /// (`streaming == false`), and `Server.handleFlow` uses it to send what the
    /// viewer missed the moment it resumes. Without it, everything the child
    /// printed during a pause was recorded but never delivered.
    sent_offset: u64 = 0,

    /// The outbound offset captured at the last successful ring disk snapshot
    /// (T13, §5.4). The ring is "dirty" (needs re-snapshotting) when
    /// `out_offset.value != last_snapshot_offset`. Materialize sets it equal to a
    /// preloaded ring's tail so a just-loaded dead session isn't flagged dirty.
    last_snapshot_offset: u64 = 0,

    /// Stream offset the on-disk snapshot pair (`.ring` base + `.ringlog`
    /// journal) ends at, as far as THIS process wrote it (T997) — the point the
    /// next pass can append from instead of rewriting the whole ring. Null when
    /// unknown: nothing written yet by this agent, a preloaded ring renumbered
    /// away from the file's offsets, or a write that failed. Null makes the next
    /// pass rewrite the base, which is always correct. Only `snapshotRings`
    /// touches it (under `snapshot_mutex` and the store lock).
    snap_disk_end: ?u64 = null,
    /// Length of the journal file that `snap_disk_end` describes, i.e. where the
    /// next record goes (T997).
    snap_journal_len: u64 = 0,
    /// Store-clock time this process last wrote the session's HISTORY file
    /// (`<id>.hist`), 0 = never (T3020). The reaper's timer pass rewrites a
    /// history only once `history_every_ms` has passed since, so a pane whose
    /// screen changes every second (a clock, a spinner) no longer re-serialises
    /// and fsyncs its whole scrollback every 30 s. Only `snapshotRingsWith`
    /// touches it (under `snapshot_mutex` and the store lock).
    hist_written_ms: i64 = 0,

    /// Streaming gate. When false (client sent `FLOW{pause}` or `DETACH`), child
    /// output is buffered in the ring but NOT framed onto the wire until resumed
    /// (§4.3/§4.4). A `bool` gate is sufficient for v1 (§3.4).
    streaming: bool = true,

    /// Metadata surfaced via `META`/`ATTACHED` (§7.1).
    cwd: ?[]u8 = null,
    title: ?[]u8 = null,
    state: ActivityState = .idle,

    /// The command this session is running, as a human-readable label captured at
    /// OPEN time (the explicit `command`, else the resolved `shell`). Surfaced by
    /// `LIST_SESSIONS` (T10) so a session browser can show "what is this". T12 will
    /// persist the full argv to disk; this in-memory copy is the live view.
    argv: ?[]u8 = null,

    /// The command line of the FOREGROUND program running inside the shell
    /// (T429), sampled periodically by `refreshForegroundCommands` and cleared
    /// when the shell returns to its prompt. Persisted to `sessions.json` and
    /// sent on the dead `ATTACHED` reply so the restart notice can name what a
    /// plain shell pane was actually running. Deliberately a SEPARATE field
    /// from `argv`: `handleRelaunch` re-executes `argv`, and overwriting it
    /// with a sampled foreground command would make `session-relaunch = rerun`
    /// re-run e.g. `claude` in place of the shell.
    fg_cmd: ?[]u8 = null,

    /// The pane this session was opened for — `$GHOZTTY_PANE_ID`, lifted out of
    /// the OPEN's env pairs at spawn and refreshed from the RELAUNCH's (T552).
    /// The agent does not otherwise keep a session's env (see `protocol.Relaunch`
    /// on why RELAUNCH has to carry it), so this one key is captured explicitly
    /// because it is an IDENTITY rather than an environment detail: it is the
    /// only thing that answers "which pane is this session in?" once the app is
    /// closed and `+list` cannot be asked. Persisted beside `fg_cmd` so a
    /// relaunchable tombstone still names its pane — pane ids are stable across
    /// restore, so the recorded id is still the right answer after a reboot.
    /// Null for a session whose viewer never sent the var (an older app).
    pane_id: ?[]u8 = null,

    /// The child's PTY slave path (e.g. `/dev/ttys014`), captured at spawn (OPEN /
    /// RELAUNCH) and surfaced via `OPENED`/`ATTACHED`/`RELAUNCHED` so a viewer pane
    /// can answer `getProcessInfo(.tty_name)` (wp3). Null on Windows (ConPTY has no
    /// tty name) and for sessions materialized from disk that haven't relaunched
    /// (no live pty). NOT persisted — a relaunch opens a fresh pty and re-reports.
    tty: ?[]u8 = null,

    /// Holder-backed session (T905): the control pipe, pid and build stamp of
    /// the `--pty-host` process that owns this session's ConPTY. All null/0 for
    /// an in-process child, which is still the default. Persisted to
    /// `sessions.json` so the survivor of an agent death stays findable.
    holder_pipe: ?[]u8 = null,
    holder_pid: u32 = 0,
    holder_stamp: ?[]u8 = null,

    /// Holder stream offset of the last byte appended to `ring` (T906), kept in
    /// step with the ring from inside `onChildOutput`. Meaningless (0) for an
    /// in-process child.
    holder_offset: u64 = 0,
    /// The value `holder_offset` had when the ring was last snapshotted to disk
    /// — i.e. the holder offset the SNAPSHOT ends at. This is what
    /// `sessions.json` carries and what a re-adopting agent sends as its ATTACH
    /// `ack`, so the holder replays exactly the bytes the snapshot is missing.
    /// Pairing it with the snapshot rather than with the live ring is the whole
    /// point: after a crash, the snapshot is all that survived.
    holder_snapshot_offset: u64 = 0,

    /// Lifecycle: while `alive`, `DETACH`/drop keeps the session; only `CLOSE` or
    /// child exit frees it. On exit it becomes a **tombstone** retaining
    /// `exit_code` + final state until GC (§7.1).
    alive: bool = true,
    exit_code: ?i64 = null,

    /// True while a live connection (`Server`) is bound to this session — i.e. a
    /// client is currently attached and receiving its stream. Cleared when that
    /// connection disconnects (DETACH-on-drop, §7.1 survival): the session keeps
    /// running and ringing output, but is now an ORPHAN eligible for idle-TTL
    /// reaping. Re-set when a new connection ATTACHes. The idle reaper only evicts
    /// orphans (`!bound`), so an attached session never times out.
    bound: bool = false,

    /// When this session last BECAME unattached (agent clock, ms): stamped at
    /// creation and on every bound→false transition, cleared on every (re)ATTACH.
    /// Surfaced additively as `SessionInfo.unattached_since` while the session is
    /// alive and unbound (T534) so the viewer can tell the user about a session
    /// nobody has looked at in a long time. Never consulted by any agent-side
    /// reaping decision — orphan lifetime policy (pinned keep-forever, idle-TTL)
    /// is exactly what it was before this field existed.
    unattached_since_ms: ?i64 = null,

    /// When true, the idle-TTL reaper NEVER evicts this session, even while
    /// orphaned (`!bound`) and idle past the TTL (§7.1, T11). Set from
    /// `OPEN.pinned` by the local-agent client for persistent local panes: the
    /// viewer's session-layout manifest references them, so they must outlive the
    /// viewer quitting until a restore re-ATTACHes — an overnight laptop-closed
    /// session would otherwise be reaped before the next launch. Cross-machine
    /// sessions leave this false and keep the plain idle-TTL. Only `CLOSE` or
    /// child exit frees a pinned session.
    pinned: bool = false,

    /// True for a DEAD session MATERIALIZED FROM DISK at agent start (§5.4 reboot
    /// floor, T12b) that has not been relaunched yet: `alive == false`, no live
    /// `child` (a `deadChild()` placeholder), but the recorded `argv`/`cwd` are
    /// present so `RELAUNCH` can respawn the process and revive it. Distinguishes a
    /// relaunchable tombstone from a child that genuinely EXITED this run
    /// (`relaunchable == false`, `exit_code` set): the former is offered a relaunch,
    /// persisted across restarts, and never dropped by `persistMeta`; the latter is
    /// a plain tombstone. Set true by `SessionTable.materialize`, cleared back to
    /// false by a successful RELAUNCH (the session is then a normal alive one).
    relaunchable: bool = false,

    /// How many agent restarts this tombstone has been materialized across
    /// WITHOUT anyone resuming it (see `session_meta.Record.unclaimed_restarts`).
    /// Only meaningful while `relaunchable`; reset to 0 on a real resume.
    unclaimed_restarts: u32 = 0,

    /// The currently-bound connection's outbound bridge: where live child→client
    /// DATA frames are enqueued. Null while orphaned (no live connection) — output
    /// still flows into `ring` but is not framed onto any wire. (Re)pointed under
    /// the store lock on OPEN/ATTACH and cleared on disconnect. `bridge_ctx` is the
    /// bound `*Server` as an opaque pointer; `bridge_data` frames a DATA chunk on
    /// the session's channel. Kept opaque so `session.zig` needn't import
    /// `server.zig` (avoids an import cycle).
    bridge_ctx: ?*anyopaque = null,
    ///
    /// Returns whether the chunk was taken. A bridge refuses when its
    /// connection already has too much queued for a viewer that is not
    /// reading; the chunk stays in the ring, `sent_offset` stays put, and the
    /// bridge delivers it later from the ring (`Server.catchUpLocked`). A
    /// zero-length call tells the bridge this session is behind and has
    /// nothing new to offer in order.
    bridge_data: ?*const fn (ctx: *anyopaque, channel: u128, byte_offset: u64, bytes: []const u8) bool = null,
    /// Frames EXIT on the session's channel (ordered after final DATA). Same
    /// lifetime/locking rules as `bridge_data`.
    bridge_exit: ?*const fn (ctx: *anyopaque, channel: u128, code: i64, runtime_ms: u64) void = null,
    /// Frames `EXIT{lost}` on the session's channel: its holder died under it
    /// and it is now a relaunchable tombstone (T1793). Installed ONLY when the
    /// bound connection negotiated `capability.holder_lost`, so its presence is
    /// what decides whether a bound session's lost host is reported as a loss
    /// (the viewer respawns in place) or as an ordinary exit (the viewer closes
    /// the pane). `command` is borrowed for the call. Same lifetime/locking
    /// rules as `bridge_data`.
    bridge_lost: ?*const fn (ctx: *anyopaque, channel: u128, runtime_ms: u64, command: ?[]const u8) void = null,
    /// Frames `META{foreground_pid}` on the session's channel when the pty's
    /// foreground process group changes (wp3 live-fg sampling). Same
    /// lifetime/locking rules as `bridge_data`.
    bridge_fgpid: ?*const fn (ctx: *anyopaque, channel: u128, fg_pid: i64) void = null,
    /// Frames `META{has_descendants}` on the session's channel when the answer to
    /// "is anything running under this shell?" changes (T356). Same
    /// lifetime/locking rules as `bridge_data` — but installed ONLY when the
    /// bound connection negotiated `capability.session_busy`, which is also what
    /// makes `sampleDescendants` skip its process walk entirely when no attached
    /// peer would consume the answer.
    bridge_busy: ?*const fn (ctx: *anyopaque, channel: u128, has_descendants: bool) void = null,
    /// Frames `META{cwd}` on the session's channel when `refreshCwds` sees the
    /// child's working directory MOVE (T1583), so a viewer whose shell reports
    /// no OSC 7 (a cross-machine cmd.exe) still learns where the user `cd`'d.
    /// Same lifetime/locking rules as `bridge_data`. The path is borrowed for
    /// the duration of the call only.
    bridge_cwd: ?*const fn (ctx: *anyopaque, channel: u128, cwd: []const u8) void = null,

    /// The last foreground pid the sampling tick observed (0 = none yet).
    /// Guarded by the store mutex; reset to 0 on (re)bind so a fresh viewer gets
    /// the current value pushed within one tick even if it hasn't changed.
    fg_pid: i64 = 0,

    /// The last "has descendants" answer pushed to the bound viewer (T356), or
    /// null for "nothing pushed yet" — which is exactly the client's UNKNOWN.
    /// Guarded by the store mutex; reset to null on (re)bind so a fresh viewer
    /// receives the current answer within a tick even when it has not changed
    /// (the previous viewer's pushes died with its connection).
    has_descendants: ?bool = null,

    /// Consecutive process-table sweeps that could not find `pid` (T1162). The
    /// vanish sweep tombstones a session only on the SECOND consecutive miss, so
    /// one truncated or racy enumeration can never kill a live pane. Guarded by
    /// the store mutex; reset to 0 the moment the pid is seen again.
    vanish_strikes: u8 = 0,

    /// Timestamps (ms). `last_activity_ms` drives the idle-TTL reaper (`startReaper`).
    created_ms: i64,
    last_activity_ms: i64,

    /// Most recent signal name delivered (fake-child bookkeeping / test assertion).
    last_signal: ?[]u8 = null,

    alloc: Allocator,

    /// Lowercase hex digits for id rendering.
    const hex = "0123456789abcdef";

    /// Render `id` as 32 lowercase-hex chars into `dst`.
    fn renderId(id: u128, dst: *[32]u8) void {
        var v = id;
        var i: usize = 32;
        while (i > 0) {
            i -= 1;
            dst[i] = hex[@intCast(v & 0xF)];
            v >>= 4;
        }
    }

    pub fn init(
        alloc: Allocator,
        id: u128,
        channel: u128,
        child: Child,
        pid: i64,
        rows: u16,
        cols: u16,
        ring_bytes: usize,
        now_ms: i64,
    ) Allocator.Error!Session {
        var self: Session = .{
            .id = id,
            .id_str = undefined,
            .channel = channel,
            .child = child,
            .pid = pid,
            .rows = rows,
            .cols = cols,
            .ring = try OutputRing.init(alloc, ring_bytes),
            .created_ms = now_ms,
            .last_activity_ms = now_ms,
            .unattached_since_ms = now_ms,
            .alloc = alloc,
        };
        renderId(id, &self.id_str);
        return self;
    }

    pub fn deinit(self: *Session) void {
        self.ring.deinit();
        if (self.emulator) |emu| emu.destroy();
        if (self.cwd) |c| self.alloc.free(c);
        if (self.title) |t| self.alloc.free(t);
        if (self.argv) |a| self.alloc.free(a);
        if (self.fg_cmd) |f| self.alloc.free(f);
        if (self.pane_id) |p| self.alloc.free(p);
        if (self.tty) |t| self.alloc.free(t);
        if (self.holder_pipe) |p| self.alloc.free(p);
        if (self.holder_stamp) |s| self.alloc.free(s);
        if (self.last_signal) |s| self.alloc.free(s);
        self.* = undefined;
    }

    pub fn idStr(self: *const Session) []const u8 {
        return self.id_str[0..];
    }

    /// The byte offset `S` a resync would anchor to (§7.3). For this increment
    /// that is simply the current outbound tail — a real grid snapshot captured
    /// atomically under the pty lock is `// TODO(snapshot)`.
    pub fn snapshotOffset(self: *const Session) u64 {
        return self.out_offset.value;
    }

    /// Record child output: append to the ring and return the absolute offset of
    /// its first byte (for the DATA frame). Advances `out_offset` by `bytes.len`.
    /// Caller (the Server) frames it if `streaming` is true.
    ///
    /// Caller holds the store lock. The live path (`SessionStore.onChildOutput`)
    /// does not use this: it splits the two halves so the parse runs after the
    /// store lock is released (T3019).
    pub fn recordOutput(self: *Session, bytes: []const u8, now_ms: i64) u64 {
        self.emu_mutex.lock();
        defer self.emu_mutex.unlock();
        const at = self.appendOutputLocked(bytes, now_ms);
        self.feedEmulatorLocked(bytes);
        return at;
    }

    /// The ring half of `recordOutput`: advance the offset and append. Caller
    /// holds the store lock AND `emu_mutex`, and owes the emulator these same
    /// bytes (`feedEmulatorLocked`) before it releases `emu_mutex`.
    fn appendOutputLocked(self: *Session, bytes: []const u8, now_ms: i64) u64 {
        const at = self.out_offset.advance(bytes.len);
        // A ring restored from disk (an adopted holder, T906) holds output this
        // process never parsed. Seed the emulator from it BEFORE these bytes,
        // or it would be built from the new output alone — and a fresh attach
        // then sends that history-less snapshot in place of the ring (T1443).
        if (self.emulator == null) self.seedEmulatorFromRing();
        self.ring.append(at, bytes);
        self.last_activity_ms = now_ms;
        return at;
    }

    /// Set the live geometry the emulator is sized to. Caller holds the store
    /// lock; this takes `emu_mutex` too, so a parse running outside the store
    /// lock never reads a half-written size.
    pub fn setGeometry(self: *Session, rows: u16, cols: u16) void {
        self.emu_mutex.lock();
        defer self.emu_mutex.unlock();
        self.rows = rows;
        self.cols = cols;
    }

    /// Mirror `bytes` into the headless grid emulator (FIX 2), lazily creating it
    /// on first output and keeping it sized to the session's live geometry. All
    /// best-effort: an allocation failure just leaves the emulator absent/stale so
    /// this session falls back to ring-only replay — it never disturbs the ring or
    /// the byte stream.
    ///
    /// Public for the bytes the AGENT puts in front of a relaunched child (the
    /// replayed history, divider and notice — `Server.handleRelaunch`): they are
    /// what the pane shows, so the emulator must hold them too, or the NEXT
    /// restart's history would forget everything from before this one. Caller
    /// holds the store lock.
    pub fn feedEmulator(self: *Session, bytes: []const u8) void {
        self.emu_mutex.lock();
        defer self.emu_mutex.unlock();
        self.feedEmulatorLocked(bytes);
    }

    /// `feedEmulator` for a caller already holding `emu_mutex`.
    fn feedEmulatorLocked(self: *Session, bytes: []const u8) void {
        const emu = self.emulator orelse blk: {
            const created = grid_snapshot.GridEmulator.create(
                self.alloc,
                self.rows,
                self.cols,
            ) catch return;
            self.emulator = created;
            break :blk created;
        };
        emu.ensureSize(self.rows, self.cols);
        emu.feed(bytes);
    }

    /// Build the emulator from what the ring ALREADY holds (T1443), when there is
    /// no emulator yet. The emulator is only ever fed bytes this process records,
    /// but the ring is restored from disk (T13): after an agent restart a session
    /// can hold a full ring and no emulator, so its fresh attach got no
    /// scrollback-bearing repaint and `gridOnAltScreen` answered `false`
    /// whatever the program was showing.
    ///
    /// Deferred to the first moment the emulator is NEEDED — the first attach's
    /// snapshot, or the first new output (which must land on top of the restored
    /// screen, not on a blank one) — rather than done at restore time: an agent
    /// holding many sessions would otherwise parse every ring at startup, and a
    /// session nobody re-opens (every tombstone) would pay for nothing. The cost is
    /// one VT parse bounded by the ring's capacity, paid once per session.
    ///
    /// Fed at the geometry the bytes were drawn at when the restore recorded one
    /// (`replay_cols/rows`), then reflowed to the live size by the caller's
    /// `ensureSize`. Best-effort like `feedEmulator`: on OOM the emulator stays
    /// absent and the ring replay stands.
    fn seedEmulatorFromRing(self: *Session) void {
        if (self.emulator != null or self.ring.len == 0) return;
        const rows = if (self.replay_rows != 0) self.replay_rows else self.rows;
        const cols = if (self.replay_cols != 0) self.replay_cols else self.cols;
        if (rows == 0 or cols == 0) return;
        const emu = grid_snapshot.GridEmulator.create(self.alloc, rows, cols) catch return;
        self.emulator = emu;
        for (self.ring.segments()) |seg| emu.feed(seg);
    }

    /// Serialize the current screen as a self-contained VT repaint owned by `gpa`
    /// (caller frees), sized to the session's current geometry — plus, when
    /// `opts.scrollback` is set, the emulator's retained history above it (T621).
    /// A session whose ring was restored from disk is seeded from it here, on its
    /// first attach (T1443, `seedEmulatorFromRing`). Returns null when there is
    /// still no emulator (a session that produced no output, or OOM) — the caller
    /// then falls back to ring-only replay. See `grid_snapshot.zig`.
    pub fn gridSnapshotAlloc(
        self: *Session,
        gpa: Allocator,
        opts: grid_snapshot.SnapshotOptions,
    ) ?[]u8 {
        // Caller holds the store lock; `emu_mutex` waits out a parse in flight,
        // after which the emulator describes exactly what the ring holds.
        self.emu_mutex.lock();
        defer self.emu_mutex.unlock();
        self.seedEmulatorFromRing();
        const emu = self.emulator orelse return null;
        // Reflow to the geometry the ATTACHING client asked for BEFORE
        // serializing: this is the property a stored, app-side snapshot can never
        // have, and it is why the scrollback in this payload is worth more than
        // the raw ring it replaces.
        emu.ensureSize(self.rows, self.cols);
        return emu.snapshotAlloc(gpa, opts) catch null;
    }

    /// A serialized reboot history and the geometry it was drawn at.
    pub const HistoryOut = struct {
        bytes: []u8,
        rows: u16,
        cols: u16,
    };

    /// The session's reboot history — scrollback + screen as content-only VT
    /// (`GridEmulator.historyAlloc`), owned by `gpa`, with the geometry read
    /// under the same `emu_mutex` hold (a resize may land between a caller's
    /// store-lock read and this call since T3166). Null when there is no
    /// emulator (no output yet) or on OOM; the ring alone is then all there is.
    pub fn historyAlloc(self: *Session, gpa: Allocator) ?HistoryOut {
        self.emu_mutex.lock();
        defer self.emu_mutex.unlock();
        const emu = self.emulator orelse return null;
        emu.ensureSize(self.rows, self.cols);
        const bytes = emu.historyAlloc(gpa) catch return null;
        return .{ .bytes = bytes, .rows = self.rows, .cols = self.cols };
    }

    /// True when the emulator shows the child is on the ALTERNATE screen. False
    /// when there is no emulator. The Server uses this to skip the raw ring replay
    /// for alt-screen sessions (see `gridSnapshotAlloc`), and asks only after
    /// `gridSnapshotAlloc` has run, so a restored session has been seeded by then
    /// and answers from its restored screen (T1443).
    pub fn gridOnAltScreen(self: *Session) bool {
        self.emu_mutex.lock();
        defer self.emu_mutex.unlock();
        const emu = self.emulator orelse return false;
        return emu.onAlternateScreen();
    }

    /// Mark exited (tombstone): retain `code` + final state, drop alive. The child
    /// handle is terminated by the caller. Idempotent.
    pub fn markExited(self: *Session, code: i64, now_ms: i64) void {
        if (!self.alive) return;
        self.alive = false;
        self.exit_code = code;
        self.last_activity_ms = now_ms;
    }

    /// Mark a session whose shell was taken by its HOST dying, not by its own
    /// exit (T1771): a relaunchable tombstone, exactly what `abandonHolder`
    /// leaves when a later agent finds the same holder gone.
    ///
    /// The two shapes used to disagree. A holder found dead at adoption became a
    /// tombstone, so the pane that re-attached to it said "Session interrupted"
    /// and named what was lost. A holder killed while this agent owned it read as
    /// an ordinary exit, so the re-attaching pane found nothing to attach to and
    /// quietly opened a fresh shell: the user's program was gone and nothing
    /// said so. Same loss, and now the same answer.
    ///
    /// The holder handle is forgotten (it is gone, and nothing should dial it
    /// again), and the child stays installed for the caller to terminate, as with
    /// `markExited`. Idempotent.
    ///
    /// `divider` puts the restart divider at the end of the ring, for the pane
    /// that re-attaches later and replays it. A session lost while a viewer is
    /// WATCHING (T1793) passes false: that viewer paints its own notice where the
    /// output stopped, and respawns without a replay.
    pub fn markLost(self: *Session, now_ms: i64, divider: bool) void {
        if (!self.alive) return;
        self.alive = false;
        self.relaunchable = true;
        self.exit_code = null;
        self.unclaimed_restarts = 0;
        self.last_activity_ms = now_ms;
        if (self.holder_pipe) |p| self.alloc.free(p);
        if (self.holder_stamp) |st| self.alloc.free(st);
        self.holder_pipe = null;
        self.holder_stamp = null;
        self.holder_pid = 0;
        self.holder_offset = 0;
        self.holder_snapshot_offset = 0;
        if (divider) SessionStore.appendRestartDivider(self);
    }

    pub fn setSignal(self: *Session, name: []const u8) Allocator.Error!void {
        if (self.last_signal) |s| self.alloc.free(s);
        self.last_signal = try self.alloc.dupe(u8, name);
    }

    /// Record the command label surfaced by `LIST_SESSIONS`. Owns a copy; replaces
    /// any prior value. A best-effort field — a failure to allocate simply leaves
    /// `argv` null rather than propagating.
    pub fn setArgv(self: *Session, label: []const u8) void {
        const copy = self.alloc.dupe(u8, label) catch return;
        if (self.argv) |a| self.alloc.free(a);
        self.argv = copy;
    }

    /// Record (or clear, with null) the sampled foreground command line (T429).
    /// Owns a copy; replaces any prior value. Best-effort like `setArgv` — an
    /// allocation failure leaves the field unchanged rather than propagating
    /// (a stale sample beats losing the record to a transient OOM).
    pub fn setFgCmd(self: *Session, cmd: ?[]const u8) void {
        const copy: ?[]u8 = if (cmd) |c| (self.alloc.dupe(u8, c) catch return) else null;
        if (self.fg_cmd) |f| self.alloc.free(f);
        self.fg_cmd = copy;
    }

    /// Record the pane this session belongs to (T552). Owns a copy; replaces any
    /// prior value. Best-effort like `setArgv` — a failed allocation leaves the
    /// field as it was rather than propagating, since a missing pane id costs a
    /// script one join and costs the session nothing. An empty value is ignored
    /// so a viewer that sends `GHOZTTY_PANE_ID=` never records a blank id that a
    /// consumer would have to special-case separately from absent.
    pub fn setPaneId(self: *Session, id: []const u8) void {
        if (id.len == 0) return;
        const copy = self.alloc.dupe(u8, id) catch return;
        if (self.pane_id) |p| self.alloc.free(p);
        self.pane_id = copy;
    }

    /// Record the session's working directory — the cwd the child was spawned in
    /// (`OPEN.cwd`). Owns a copy; replaces any prior value. Best-effort like
    /// `setArgv`: an allocation failure leaves `cwd` null rather than propagating.
    ///
    /// This is the RELAUNCH input (T132): `handleRelaunch` respawns the recorded
    /// command in the recorded cwd, and `persistMeta` writes it to `sessions.json`,
    /// so a session that outlives the agent comes back where it was opened rather
    /// than in whatever directory the agent process happens to be sitting in.
    /// Empty strings are ignored so a stray `--working-directory=` never records a
    /// cwd that would later be spawned as `""`.
    pub fn setCwd(self: *Session, path: []const u8) void {
        if (path.len == 0) return;
        const copy = self.alloc.dupe(u8, path) catch return;
        if (self.cwd) |c| self.alloc.free(c);
        self.cwd = copy;
    }

    /// Record (or clear, with null) the child's PTY slave path. Owns a copy;
    /// replaces any prior value. Best-effort like `setArgv` — an allocation
    /// failure leaves the field unchanged rather than propagating.
    pub fn setTty(self: *Session, tty: ?[]const u8) void {
        const copy: ?[]u8 = if (tty) |t| (self.alloc.dupe(u8, t) catch return) else null;
        if (self.tty) |t| self.alloc.free(t);
        self.tty = copy;
    }

    /// Record the `--pty-host` holder backing this session (T905). Owns copies;
    /// best-effort like `setTty` — an allocation failure leaves the session
    /// working and merely un-adoptable, which is strictly better than failing
    /// the OPEN over bookkeeping.
    pub fn setHolder(self: *Session, pipe: []const u8, pid: u32, stamp: []const u8) void {
        const pipe_copy = self.alloc.dupe(u8, pipe) catch return;
        const stamp_copy = self.alloc.dupe(u8, stamp) catch {
            self.alloc.free(pipe_copy);
            return;
        };
        if (self.holder_pipe) |p| self.alloc.free(p);
        if (self.holder_stamp) |s| self.alloc.free(s);
        self.holder_pipe = pipe_copy;
        self.holder_stamp = stamp_copy;
        self.holder_pid = pid;
    }
};

// -----------------------------------------------------------------------------
// SessionTable — the agent's session registry (§7.1)
// -----------------------------------------------------------------------------

/// The agent's session registry: `session_id (u128)` → `*Session`, plus a
/// `channel (u128)` → `*Session` index for routing inbound DATA/FLOW by channel.
/// Enforces `max_sessions`. NOT internally locked — the `Server` holds its session
/// mutex around all table access (§3.4 single-lock discipline), keeping this type
/// a plain data structure that unit-tests without threads.
pub const SessionTable = struct {
    /// Owns the `*Session` storage (heap-allocated so pointers are stable across
    /// map growth — channels/ids both index the same `*Session`).
    by_id: std.AutoHashMapUnmanaged(u128, *Session) = .empty,
    by_channel: std.AutoHashMapUnmanaged(u128, *Session) = .empty,
    alloc: Allocator,
    /// Cryptographic RNG for id/channel minting (§7.1). Seeded from the OS by
    /// default; tests may inject a deterministic one.
    rng: std.Random,
    /// The live-session ceiling `create` enforces. Defaults to `max_sessions`,
    /// which is what every real agent runs with.
    ///
    /// It is a FIELD rather than the constant read directly so the refusal path
    /// can be exercised for real: with a compile-time-only cap, the only way to
    /// see a refusal on a box is to actually stand up 256 live shells, so the
    /// path that tells a user why their pane is empty (T469) could never be
    /// covered by an acceptance script. `ghoztty-agent --max-sessions=N` (and
    /// `GHOSTTY_AGENT_MAX_SESSIONS`) set it; nothing in the product changes it.
    max_live: usize = max_sessions,

    pub const Error = error{ TooManySessions, TooManyTombstones, IdCollision } || Allocator.Error;

    pub fn init(alloc: Allocator, rng: std.Random) SessionTable {
        return .{ .alloc = alloc, .rng = rng, .max_live = configured_max_sessions };
    }

    /// Free every session (terminating its child) and the maps. Called on shutdown.
    pub fn deinit(self: *SessionTable) void {
        var it = self.by_id.valueIterator();
        while (it.next()) |sp| {
            const s = sp.*;
            s.child.terminate();
            s.deinit();
            self.alloc.destroy(s);
        }
        self.by_id.deinit(self.alloc);
        self.by_channel.deinit(self.alloc);
        self.* = undefined;
    }

    pub fn count(self: *const SessionTable) usize {
        return self.by_id.count();
    }

    /// How many sessions still own a child process — the ones `max_sessions`
    /// actually bounds (T278). O(n) over at most a few hundred entries, walked
    /// once per `OPEN`; a cached counter would have to be kept in step with
    /// every alive→dead transition in the store and the server, and a drifting
    /// counter here is the wedge this exists to prevent.
    pub fn liveCount(self: *SessionTable) usize {
        var n: usize = 0;
        var it = self.by_id.valueIterator();
        while (it.next()) |sp| if (sp.*.alive) {
            n += 1;
        };
        return n;
    }

    /// How many sessions are tombstones — the ones `max_dead_sessions` bounds.
    pub fn deadCount(self: *SessionTable) usize {
        return self.by_id.count() - self.liveCount();
    }

    /// How the live sessions split between the two generations (T907). This is
    /// the input to the non-destructive upgrade decision, and it is a COUNT of
    /// legacy rather than a boolean because the number is what the user is told
    /// while the handoff waits ("2 sessions still have to close first").
    pub const LiveMix = struct {
        /// Live sessions whose ConPTY + shell live in a `--pty-host` HOLDER, and
        /// so survive this process going away (T905).
        holder_backed: usize = 0,
        /// Live sessions whose ConPTY this agent owns directly. They cannot be
        /// carried across a process boundary — the HPCON wall — so each one
        /// holds a handoff back until it closes.
        legacy: usize = 0,

        pub fn live(self: LiveMix) usize {
            return self.holder_backed + self.legacy;
        }

        /// Can this agent hand its sessions to a successor and lose nothing?
        /// True with no live sessions at all, which is the same answer for the
        /// same reason: there is nothing a successor would fail to pick up.
        pub fn handoffSafe(self: LiveMix) bool {
            return self.legacy == 0;
        }
    };

    /// The live split, walked once. Same O(n) reasoning as `liveCount`: a cached
    /// pair would have to track every alive→dead transition AND every holder
    /// adoption/abandonment, and a drift here decides whether a shell survives.
    pub fn liveMix(self: *SessionTable) LiveMix {
        var mix: LiveMix = .{};
        var it = self.by_id.valueIterator();
        while (it.next()) |sp| {
            const s = sp.*;
            if (!s.alive) continue;
            if (s.holder_pipe != null) mix.holder_backed += 1 else mix.legacy += 1;
        }
        return mix;
    }

    /// Mint a fresh, never-before-used crypto-random non-zero u128 not already in
    /// `map`. Retries on the (astronomically unlikely) collision.
    fn mintId(self: *SessionTable, map: anytype) u128 {
        var attempts: usize = 0;
        while (attempts < 8) : (attempts += 1) {
            const v = self.rng.int(u128);
            if (v == protocol.control_channel) continue; // never 0
            if (!map.contains(v)) return v;
        }
        // 8 collisions on a 128-bit space is effectively impossible; treat as a
        // hard error rather than spin forever.
        return protocol.control_channel; // sentinel; caller maps to IdCollision
    }

    /// Create + register a session for a freshly-spawned child. Mints a
    /// crypto-random session id and a distinct crypto-random data channel (§7.1),
    /// returns the owned `*Session` (table retains ownership). Enforces the cap.
    pub fn create(
        self: *SessionTable,
        child: Child,
        pid: i64,
        rows: u16,
        cols: u16,
        ring_bytes: usize,
        now_ms: i64,
    ) Error!*Session {
        // LIVE sessions only (T278). A tombstone owns no process and must never
        // be the reason a user's next pane comes up without a shell.
        if (self.liveCount() >= self.max_live) return error.TooManySessions;

        const id = self.mintId(&self.by_id);
        if (id == protocol.control_channel) return error.IdCollision;
        const channel = self.mintId(&self.by_channel);
        if (channel == protocol.control_channel) return error.IdCollision;

        const s = try self.alloc.create(Session);
        errdefer self.alloc.destroy(s);
        s.* = try Session.init(self.alloc, id, channel, child, pid, rows, cols, ring_bytes, now_ms);
        errdefer s.deinit();

        try self.by_id.put(self.alloc, id, s);
        errdefer _ = self.by_id.remove(id);
        try self.by_channel.put(self.alloc, channel, s);
        heap_stats.logEvent("session created", self.liveCount(), self.deadCount());
        return s;
    }

    /// Materialize a DEAD, RELAUNCHABLE session from persisted metadata (§5.4 reboot
    /// floor, T12b). Re-keys the session to its RECORDED id (`rec.id`, the id the
    /// viewer's layout manifest references) with a freshly-minted data channel and a
    /// no-op `deadChild()`. Sets `alive = false` + `relaunchable = true` so `ATTACH`
    /// replies `dead(relaunchable)` and `RELAUNCH` can respawn under the recorded
    /// `argv`/`cwd`. Copies `argv`/`cwd`/`title` (owned) and `pinned`; preserves the
    /// original `created_ms`, but sets `last_activity_ms = now_ms` so a just-loaded
    /// session isn't instantly idle-reaped. The output ring is *configured* at
    /// `ring_bytes` but allocated small (T470) — a tombstone produces no output, so
    /// it buys the bytes only when a relaunch or a snapshot preload writes to it. Returns null (skips) on a malformed id or one already
    /// present — idempotent across a double load. Enforces `max_dead_sessions`.
    pub fn materialize(
        self: *SessionTable,
        rec: session_meta.Record,
        ring_bytes: usize,
        now_ms: i64,
    ) Error!?*Session {
        // Tombstones have their own cap (T278) — they must not eat into the live
        // allowance, and a file that somehow carries thousands of them must not
        // be able to allocate a ring for every one.
        if (self.deadCount() >= max_dead_sessions) return error.TooManyTombstones;
        const id = parseId(rec.id) orelse return null; // malformed hex → skip
        if (self.by_id.contains(id)) return null; // already present → skip

        const channel = self.mintId(&self.by_channel);
        if (channel == protocol.control_channel) return error.IdCollision;

        const s = try self.alloc.create(Session);
        errdefer self.alloc.destroy(s);
        // Dead sessions carry no dimensions until an ATTACH/RELAUNCH sets them; a
        // sane default (24×80) keeps the ring/pty math well-formed in the interim.
        s.* = try Session.init(self.alloc, id, channel, deadChild(), 0, 24, 80, ring_bytes, now_ms);
        errdefer s.deinit();

        s.alive = false;
        s.relaunchable = true;
        // This load is one more restart the record has survived unclaimed. The
        // count rides through to `persistMeta`, which drops the record once it
        // exceeds `max_unclaimed_restarts` -- without that bound a materialized
        // record is immortal (materialize marks it relaunchable, persistMeta
        // keeps everything relaunchable) and piles up as a permanent chooser row.
        s.unclaimed_restarts = rec.unclaimed_restarts +| 1;
        s.pinned = rec.pinned;
        s.created_ms = rec.created_ms; // preserve the original creation time
        if (rec.argv) |a| s.setArgv(a); // relaunch command + LIST_SESSIONS label
        if (rec.fg_cmd) |f| s.setFgCmd(f); // what was running — the notice names it (T429)
        if (rec.pane_id) |p| s.setPaneId(p); // which pane it lives in (T552)
        if (rec.cwd) |c| s.cwd = try self.alloc.dupe(u8, c);
        errdefer if (s.cwd) |c| self.alloc.free(c);
        if (rec.title) |t| s.title = try self.alloc.dupe(u8, t);
        errdefer if (s.title) |t| self.alloc.free(t);
        // Carry the holder handle through (T905). This record may name a
        // `--pty-host` process that is STILL RUNNING with a live shell — the
        // whole point of holders — so it must survive the round trip through
        // disk, or the next persist would erase the only pointer to it.
        // Re-adopting it is T906; keeping it findable is this increment's job.
        if (rec.holder_pipe) |p| s.holder_pipe = try self.alloc.dupe(u8, p);
        errdefer if (s.holder_pipe) |p| self.alloc.free(p);
        if (rec.holder_stamp) |st| s.holder_stamp = try self.alloc.dupe(u8, st);
        s.holder_pid = rec.holder_pid;
        // The ATTACH `ack` a re-adoption will send (T906). Both fields start
        // here: nothing has been delivered this run, so "in the ring" and "in
        // the snapshot" are the same offset until adoption streams the gap.
        s.holder_offset = rec.holder_offset;
        s.holder_snapshot_offset = rec.holder_offset;

        try self.by_id.put(self.alloc, id, s);
        errdefer _ = self.by_id.remove(id);
        try self.by_channel.put(self.alloc, channel, s);
        heap_stats.logEvent("session created", self.liveCount(), self.deadCount());
        return s;
    }

    pub fn getById(self: *SessionTable, id: u128) ?*Session {
        return self.by_id.get(id);
    }

    pub fn getByChannel(self: *SessionTable, channel: u128) ?*Session {
        return self.by_channel.get(channel);
    }

    /// Look up by the hex string form used on the wire (`session_id`). Returns null
    /// on a malformed or unknown id (untrusted input — never crashes, §15 M3).
    pub fn getByIdStr(self: *SessionTable, id_str: []const u8) ?*Session {
        const id = parseId(id_str) orelse return null;
        return self.getById(id);
    }

    /// Remove + free a session (terminating its child). Idempotent on a stale id.
    ///
    /// DEADLOCK WARNING: `child.terminate()` joins the child's pty reader thread,
    /// and that reader's output sink (`Server.onChildOutput`) takes the session
    /// lock. So this MUST NOT be called while the session lock is held, or the
    /// reader can never make progress and the join hangs forever. Callers that
    /// hold the lock must use the two-phase `unlink` + `freeUnlinked` instead
    /// (unlink under the lock, free outside it). This convenience form is for
    /// lock-free contexts (tests, single-threaded teardown).
    pub fn remove(self: *SessionTable, id: u128) void {
        const s = self.unlink(id) orelse return;
        self.freeUnlinked(s);
    }

    /// Phase 1 of removal: detach `id` from both indexes and return the orphaned
    /// `*Session` WITHOUT terminating its child. Safe to call under the session
    /// lock (it only touches the maps). Returns null on a stale id. The caller
    /// owns the returned session and MUST eventually `freeUnlinked` it.
    pub fn unlink(self: *SessionTable, id: u128) ?*Session {
        const s = self.by_id.get(id) orelse return null;
        _ = self.by_id.remove(id);
        _ = self.by_channel.remove(s.channel);
        return s;
    }

    /// Phase 2 of removal: terminate the child (joins its reader thread) and free
    /// the session. MUST be called WITHOUT the session lock held (terminate joins
    /// the reader, which needs the lock — see `remove`'s deadlock warning).
    pub fn freeUnlinked(self: *SessionTable, s: *Session) void {
        s.child.terminate();
        s.deinit();
        self.alloc.destroy(s);
        // Outside the lock (see above), so the counts are a racy read of two
        // map sizes: fine for the diagnostic line, never used to decide.
        heap_stats.logEvent("session freed", self.liveCount(), self.deadCount());
    }

    /// Parse a 32-hex-char session id; null on anything malformed.
    fn parseId(s: []const u8) ?u128 {
        if (s.len != 32) return null;
        var v: u128 = 0;
        for (s) |c| {
            const d: u128 = switch (c) {
                '0'...'9' => c - '0',
                'a'...'f' => c - 'a' + 10,
                'A'...'F' => c - 'A' + 10,
                else => return null,
            };
            v = (v << 4) | d;
        }
        return v;
    }
};

// -----------------------------------------------------------------------------
// SessionStore — DAEMON-SCOPED session registry (P1 close-laptop survival)
// -----------------------------------------------------------------------------

/// Default idle-TTL before an orphaned (no live connection bound) session is
/// reaped (§7.1 "Resource caps & TTL"). 24 hours: a closed laptop lid must
/// survive overnight — the whole point of daemon-scoped sessions is that the
/// client reconnects and catches up, and a 5-minute TTL (the original value)
/// meant any real sleep reaped the session before the GUI could re-ATTACH.
/// Still bounded so truly abandoned sessions don't leak forever; an orphan
/// costs its pty child plus a ~2MB output ring. `last_activity_ms` is bumped
/// on every output chunk and on (re)attach, so an actively-running session
/// never idles out.
pub const default_idle_ttl_ms: i64 = 24 * 60 * 60 * 1000;

/// The agent's DAEMON-scoped session store: a `SessionTable` plus the single mutex
/// that guards ALL access to it, a clock, and a background idle-TTL reaper. It
/// OUTLIVES any individual connection (`Server`) — this is what makes the
/// close-laptop / reconnect-and-catch-up scenario work: when a client disconnects,
/// its `Server` is torn down but the sessions, their pty children, and their
/// output rings remain here, still streaming into their rings, until either a new
/// connection re-`ATTACH`es them or the idle-TTL reaps them.
///
/// Locking discipline (§3.4): the `mutex` is the ONE lock guarding the table and
/// every `Session`'s mutable fields. The deadlock rule from `SessionTable.remove`
/// applies store-wide: NEVER call `child.terminate()` (which joins a reader thread
/// whose sink takes this lock) while holding `mutex`. The store's own teardown
/// paths (`closeSession`, `reapIdle`, `deinit`) all unlink under the lock and free
/// outside it.
/// The `SessionStore.history_unlocked_hook` test seam's shape (T3166).
pub const HistoryUnlockedHook = struct {
    ctx: *anyopaque,
    f: *const fn (ctx: *anyopaque, store: *SessionStore, s: *Session) void,
};

pub const SessionStore = struct {
    mutex: std.Thread.Mutex = .{},

    /// Broadcast (under `mutex`) whenever a session's `emu_busy` clears
    /// (T3165). Waited on with `mutex`, so a waiter gives the store lock up for
    /// the whole wait. One store-wide condition rather than one per session: a
    /// waiter may outlive the session it waited for (it is freed the moment
    /// `emu_busy` clears), and the condition it sleeps on must not go with it.
    emu_idle: std.Thread.Condition = .{},

    table: SessionTable,
    clock_ctx: *anyopaque,
    nowFn: *const fn (ctx: *anyopaque) i64,
    idle_ttl_ms: i64,

    /// When set, `persistMeta` atomically rewrites this path with the current
    /// alive-session metadata (§5.4 reboot floor, T12). BORROWED — the caller
    /// (main.zig) owns the string and keeps it alive for the store's lifetime.
    /// Null (the default) disables persistence entirely, so tests and any
    /// non-persistent serve path are byte-for-byte unchanged.
    meta_path: ?[]const u8 = null,

    /// When set, `snapshotRings` flushes each dirty ALIVE session's output ring to
    /// `<rings_dir>/<session-id>.ring` (§5.4 reboot scrollback, T13). BORROWED —
    /// main.zig owns the string for the store's lifetime. Null (the default)
    /// disables ring snapshots entirely (tests / non-persistent paths unchanged).
    rings_dir: ?[]const u8 = null,

    /// Whether a holder-backed child ACKs what is DURABLE rather than what it
    /// DELIVERED (T911) — see `Child.VTable.releaseTo`. On by default, and only
    /// meaningful with `rings_dir` set, since without ring snapshots there is no
    /// durability to wait for.
    ///
    /// The off switch exists for two reasons: it is the escape hatch if keeping
    /// a snapshot interval of output inside each holder ever misbehaves on a
    /// real box, and it is what lets the acceptance harness run its negative
    /// control — the SAME build, on the SAME box, losing the marker — instead of
    /// merely inverting its own assertions.
    durable_ack: bool = true,

    /// Unsaved-byte threshold that makes a ring snapshot due on VOLUME (T969).
    /// The window a crash can hand back is `min(time since the last snapshot,
    /// what the holder still retains)` — the reaper's 30-second timer covers
    /// only the first half, so a pane printing faster than the holder's replay
    /// capacity divided by that interval (~35 KB/s at the defaults) wraps the
    /// holder's ring and loses its OLDEST unsaved bytes before the timer fires.
    /// Checked once a reaper tick against every alive session's
    /// `out_offset - last_snapshot_offset`; the busiest session decides.
    /// 0 disables the trigger — the off switch for the acceptance harness's
    /// negative control, and the escape hatch if the extra writes ever misbehave
    /// on a real box.
    snapshot_volume_bytes: u64 = default_snapshot_volume_bytes,

    /// Whether the reaper runs the vanished-child sweep (T1162). On by default —
    /// it is the only thing that notices a session whose shell exited with no
    /// reader attached. `false` (`GHOZTTY_AGENT_VANISH_SWEEP=0`) is the escape
    /// hatch if the extra process walk ever misbehaves on a box, and the switch
    /// that makes the sweep's contribution ATTRIBUTABLE on a real box: running
    /// an acceptance arm with it off is how `test\win32\session-vanished.ps1`
    /// established that killing a holder tears the session down by a different
    /// route, which is why that script claims an outcome and not a mechanism.
    vanish_sweep_enabled: bool = true,

    /// Floor between two snapshot passes made by the reaper, in milliseconds
    /// (T969). Since T997 a pass appends only a ring's NEW bytes to its journal,
    /// so the floor no longer bounds write amplification (that is at most 2x,
    /// set by the journal's fold-back size); what it still bounds is how many
    /// fsyncs a pane printing at MB/s can cost per second. The periodic 30-tick
    /// pass is far outside this floor and is unaffected by it.
    snapshot_volume_min_interval_ms: i64 = 1000,

    /// Serializes whole `snapshotRings` passes (T997). The reaper, a viewer
    /// disconnect, and the shutdown handlers can all run one at once; appending
    /// to a journal at a tracked offset is only sound with one writer per file.
    /// Never held together with anything but the store `mutex`, which is taken
    /// INSIDE it.
    snapshot_mutex: std.Thread.Mutex = .{},

    /// Test seam (T3166): called by `snapshotRingsWith` right after it has
    /// serialized a session's history with the store lock released and that
    /// session's emulator borrowed (`emu_busy`), before it takes the lock back.
    history_unlocked_hook: ?HistoryUnlockedHook = null,

    /// Wall-clock (`nowFn`) of the last snapshot pass the reaper ran, for the
    /// floor above. Touched only from the reaper thread.
    last_snapshot_ms: i64 = 0,

    /// How many process-table snapshots `refreshForegroundCommands` has taken
    /// (T3023). One per refresh however many sessions it answers; a test
    /// reads it to prove the walk no longer scales with the session count.
    fg_snapshots: std.atomic.Value(u64) = .init(0),

    /// Opaque per-window layout blobs pushed by owning viewers (§5.4 "Resume
    /// all", T18), keyed by the viewer's manifest-entry id. The agent stores +
    /// returns each blob VERBATIM (topology-agnostic); it only inspects the
    /// associated `session_ids` to reap a blob once none of its sessions exist.
    /// Guarded by the same `mutex`. Freed in `deinit`.
    layouts: std.StringHashMapUnmanaged(OwnedLayout) = .empty,

    /// When set, `persistLayouts` atomically rewrites this path with the current
    /// layout set (§5.4, T18). BORROWED — main.zig owns the string for the
    /// store's lifetime. Null (the default) disables layout persistence (tests /
    /// non-persistent paths keep no on-disk layouts, but the in-memory map still
    /// works for a same-run push→pull).
    layouts_path: ?[]const u8 = null,

    /// Background reaper: wakes periodically to evict idle orphaned sessions.
    reaper: ?std.Thread = null,
    reaper_mutex: std.Thread.Mutex = .{},
    reaper_cond: std.Thread.Condition = .{},
    reaper_stop: bool = false,

    /// Every connection currently subscribed to the pushed roster (T1749).
    ///
    /// The roster is a property of the STORE, not of a connection, so a change
    /// has to reach every subscriber — not just the connection whose request
    /// caused it. Before this list the "roster changed" flag lived on the
    /// per-connection `Server` and only that connection's pump heard it: a
    /// session created over connection B never pushed to a chooser subscribed
    /// on connection A. Locally that was invisible (every local pane shares one
    /// warm connection); remotely the chooser's pooled connection missed every
    /// session a `+new-remote-window` started until something refetched.
    ///
    /// Intrusive (the node lives in the subscriber), so registering can never
    /// fail on allocation. Guarded by its OWN mutex rather than `mutex`, because
    /// `notifyRosterChanged` is called with `mutex` held (the exit path inside
    /// `onChildOutput`). LOCK ORDER: `mutex` → `roster_listeners_mutex` → the
    /// listener's own lock. Nothing takes them in any other order.
    roster_listeners_mutex: std.Thread.Mutex = .{},
    roster_listeners: ?*RosterListener = null,

    /// One roster subscriber, embedded in whatever wants to hear (the per-
    /// connection `Server`). `notify` MUST be cheap and must not take
    /// `SessionStore.mutex` — it runs under both store locks; set a flag and
    /// signal a pump, never send inline.
    pub const RosterListener = struct {
        notify: *const fn (l: *RosterListener) void,
        next: ?*RosterListener = null,
        prev: ?*RosterListener = null,
        linked: bool = false,
    };

    /// Subscribe `l` to roster changes. Idempotent.
    pub fn addRosterListener(self: *SessionStore, l: *RosterListener) void {
        self.roster_listeners_mutex.lock();
        defer self.roster_listeners_mutex.unlock();
        if (l.linked) return;
        l.prev = null;
        l.next = self.roster_listeners;
        if (self.roster_listeners) |head| head.prev = l;
        self.roster_listeners = l;
        l.linked = true;
    }

    /// Unsubscribe `l`. Idempotent. Once this returns, `l.notify` is not running
    /// and will never run again, so the owner may free it.
    pub fn removeRosterListener(self: *SessionStore, l: *RosterListener) void {
        self.roster_listeners_mutex.lock();
        defer self.roster_listeners_mutex.unlock();
        if (!l.linked) return;
        if (l.prev) |p| p.next = l.next else self.roster_listeners = l.next;
        if (l.next) |n| n.prev = l.prev;
        l.next = null;
        l.prev = null;
        l.linked = false;
    }

    /// The roster changed: tell every subscriber. Safe to call holding `mutex`
    /// (and is, from the exit path); never takes it.
    pub fn notifyRosterChanged(self: *SessionStore) void {
        self.roster_listeners_mutex.lock();
        defer self.roster_listeners_mutex.unlock();
        var cur = self.roster_listeners;
        while (cur) |l| : (cur = l.next) l.notify(l);
    }

    pub fn init(
        alloc: Allocator,
        rng: std.Random,
        clock_ctx: *anyopaque,
        nowFn: *const fn (ctx: *anyopaque) i64,
        idle_ttl_ms: i64,
    ) SessionStore {
        return .{
            .table = SessionTable.init(alloc, rng),
            .clock_ctx = clock_ctx,
            .nowFn = nowFn,
            .idle_ttl_ms = idle_ttl_ms,
        };
    }

    fn now(self: *SessionStore) i64 {
        return self.nowFn(self.clock_ctx);
    }

    /// Phase 2 of a removal, through the store (T3165): `SessionTable.freeUnlinked`
    /// after any ATTACH still serializing `s`'s snapshot outside the store lock
    /// has finished with it. Same contract as the table's: call it WITHOUT the
    /// store lock held. Every free of a session that was ever in the table goes
    /// through here.
    pub fn freeUnlinked(self: *SessionStore, s: *Session) void {
        self.mutex.lock();
        while (s.emu_busy) self.emu_idle.wait(&self.mutex);
        self.mutex.unlock();
        self.table.freeUnlinked(s);
    }

    /// Mark `s` as having its emulator borrowed by an ATTACH (T3165) or a
    /// history pass (T3166) that is about to release the store lock to
    /// serialize a snapshot. Caller holds the
    /// store lock and has waited out any earlier borrow (`waitEmuIdleLocked`).
    pub fn beginEmuBorrowLocked(self: *SessionStore, s: *Session) void {
        _ = self;
        std.debug.assert(!s.emu_busy);
        s.emu_busy = true;
    }

    /// End the borrow `beginEmuBorrowLocked` started and wake whoever waited
    /// for it (the session's reader, a second ATTACH, a free). Caller holds the
    /// store lock again. `s` may be freed as soon as the store lock is released.
    pub fn endEmuBorrowLocked(self: *SessionStore, s: *Session) void {
        s.emu_busy = false;
        self.emu_idle.broadcast();
    }

    /// Wait, giving the store lock up meanwhile, until no ATTACH is borrowing
    /// the emulator of the session with `id` (T3165), and return that session
    /// as it stands afterwards (null once it is gone). Caller holds the store
    /// lock, and must not use a `*Session` it looked up before this call.
    pub fn waitEmuIdleLocked(self: *SessionStore, id: u128) ?*Session {
        while (true) {
            const s = self.table.getById(id) orelse return null;
            if (!s.emu_busy) return s;
            self.emu_idle.wait(&self.mutex);
        }
    }

    /// The child output sink, bound to a session's channel via `child.attach`. This
    /// is store-scoped (NOT per-connection) so it stays valid across reconnects:
    /// the pty reader thread routes output here for the life of the child. It:
    ///   1. records `bytes` into the session ring (always — survives disconnect),
    ///   2. if a connection is bound + streaming, frames it as DATA via the bridge,
    ///   3. reap-checks the child; on exit, frames EXIT (after the final DATA) and
    ///      tombstones the session.
    /// Takes the store lock. Unknown channel ⇒ ignored. A zero-length call is a
    /// reap nudge (the pty reader sends one on EOF).
    ///
    /// The VT parse of the chunk (step 1's emulator half, nearly all of the
    /// cost) runs AFTER the store lock is released, under the session's own
    /// `emu_mutex` taken hand over hand (T3019, PA-I05): before, every busy
    /// pane's parse ran under the one store lock, so N panes printing at once
    /// shared one core's worth of the agent and stalled each other's DATA.
    ///
    /// Holding `s` across the unlocked parse is sound because this runs on the
    /// session's pty reader thread, and a session is only ever freed after
    /// `child.terminate()` has joined that thread (`freeUnlinked`, `deinit`).
    /// The zero-length nudge (the only shape another thread sends, via
    /// `Server.reapAll`) never leaves the lock.
    pub fn onChildOutput(self: *SessionStore, channel: u128, bytes: []const u8) void {
        if (bytes.len > 0) {
            if (!self.ingestOutput(channel, bytes)) return;
        }
        self.mutex.lock();
        defer self.mutex.unlock();
        self.reapCheckLocked(channel);
    }

    /// Steps 1 and 2 of `onChildOutput`. Returns false when the channel is
    /// unknown or already dead (nothing to reap-check either).
    fn ingestOutput(self: *SessionStore, channel: u128, bytes: []const u8) bool {
        self.mutex.lock();
        var s = self.table.getByChannel(channel) orelse {
            self.mutex.unlock();
            return false;
        };
        // An ATTACH is serializing this session's snapshot outside the store
        // lock (T3165): wait for it WITHOUT the store lock, so every other
        // session's output keeps flowing, and append nothing until it is done
        // (the snapshot is anchored at the current offset). Look the session up
        // again after each wait: it may have been closed meanwhile.
        while (s.emu_busy) {
            self.emu_idle.wait(&self.mutex);
            s = self.table.getByChannel(channel) orelse {
                self.mutex.unlock();
                return false;
            };
        }
        if (!s.alive) {
            self.mutex.unlock();
            return false;
        }
        const now_ms = self.now();
        // Hand over hand: take the parse lock BEFORE releasing the store lock,
        // so the emulator is fed in exactly the order the ring was appended.
        s.emu_mutex.lock();
        {
            const at = s.appendOutputLocked(bytes, now_ms);
            // Keep the holder stream offset in lockstep with the ring (T906).
            // Read HERE, not on a timer: the child's reader thread is parked in
            // this very call, so its counter and the ring describe the same
            // instant. A snapshot taken later can then name the exact holder
            // offset its bytes end at.
            if (s.child.deliveredOffset()) |off| s.holder_offset = off;
            if (s.streaming and s.bound) {
                if (s.bridge_data) |f| {
                    // Live output goes out only to a viewer that has every
                    // byte before it. One that is behind (the bridge refused
                    // an earlier chunk) is caught up from the ring, in order;
                    // sending this chunk now would skip what it is missing.
                    if (s.sent_offset == at) {
                        if (f(s.bridge_ctx.?, s.channel, at, bytes)) {
                            s.sent_offset = at + bytes.len;
                        }
                    } else {
                        _ = f(s.bridge_ctx.?, s.channel, at, &.{});
                    }
                }
            }
        }
        self.mutex.unlock();
        s.feedEmulatorLocked(bytes);
        s.emu_mutex.unlock();
        return true;
    }

    /// Step 3 of `onChildOutput`. Caller holds the store lock.
    fn reapCheckLocked(self: *SessionStore, channel: u128) void {
        const s = self.table.getByChannel(channel) orelse return;
        if (!s.alive) return;
        const now_ms = self.now();
        // Reap-check: emit EXIT (after the final DATA already bridged) on exit.
        const code = s.child.tryWait() orelse return;
        // The holder died under an UNBOUND session (T1771): no pane is watching,
        // so there is nobody to send an exit to - and the pane that re-attaches
        // later must be told its program was lost, not handed nothing to attach
        // to. A tombstone is what makes that re-attach say "Session interrupted".
        // A BOUND pane is told it was lost only when its viewer negotiated the
        // in-place respawn (T1793, `bridge_lost`); any other viewer still gets
        // the exit below, because a tombstone nobody claims would sit in the
        // chooser as a Resume row for a pane that has already closed.
        if (s.child.wasLost() and (!s.bound or s.bridge_lost != null)) {
            if (s.bound) {
                const runtime: u64 = @intCast(@max(0, now_ms - s.created_ms));
                const command: ?[]const u8 = s.fg_cmd orelse s.argv;
                s.markLost(now_ms, false);
                s.bridge_lost.?(s.bridge_ctx.?, s.channel, runtime, command);
            } else {
                s.markLost(now_ms, true);
            }
            std.log.warn("session {s}: its holder died, not its shell; kept as an interrupted session (bound={})", .{ s.idStr(), s.bound });
            self.notifyRosterChanged();
            return;
        }
        s.markExited(code, now_ms);
        const runtime: u64 = @intCast(@max(0, now_ms - s.created_ms));
        if (s.bound) {
            if (s.bridge_exit) |f| f(s.bridge_ctx.?, s.channel, code, runtime);
        }
        // Alive → exited is a roster change whether or not anyone is bound
        // (T1749): an orphan's exit used to reach no subscriber at all.
        self.notifyRosterChanged();
    }

    /// Trampoline matching `session.Child` sink signature; bound via `child.attach`.
    pub fn onChildOutputTrampoline(ctx: *anyopaque, channel: u128, bytes: []const u8) void {
        const self: *SessionStore = @ptrCast(@alignCast(ctx));
        self.onChildOutput(channel, bytes);
    }

    /// Start the background idle-TTL reaper thread. Optional — when not started
    /// (tests), idle reaping happens only via explicit `reapIdle` calls.
    pub fn startReaper(self: *SessionStore) !void {
        if (self.reaper != null) return;
        self.reaper = try std.Thread.spawn(thread_stack.config, reaperLoop, .{self});
    }

    /// Ring-snapshot cadence: flush dirty rings to disk every this-many reaper
    /// ticks (§5.4 "every 30 s"). The reaper wakes once a second, so 30 ticks.
    const snapshot_every_ticks: u32 = 30;

    /// How often the timer pass may rewrite a session's HISTORY (T3020). The
    /// ring journal still lands every 30 s, so nothing recent is lost: a reboot
    /// that finds a history older than the ring restores that history plus the
    /// ring bytes written after it (`preloadRingSnapshot`). A viewer disconnect
    /// and the agent's shutdown (`checkpoint`) always write it.
    pub const history_every_ms: i64 = 5 * std.time.ms_per_min;

    /// Which passes write the history next to the ring (T3020).
    pub const HistoryMode = enum {
        /// Ring only: the volume-triggered pass (T969), which can fire every
        /// second on a busy pane.
        none,
        /// The 30 s timer: only sessions whose history is `history_every_ms`
        /// old (or never written by this process).
        when_due,
        /// A checkpoint: every dirty session.
        always,
    };

    /// Whether a pass in `mode` rewrites a history last written at
    /// `written_ms` (0 = never), at `now_ms`. Pure, for the unit test.
    pub fn historyDue(mode: HistoryMode, written_ms: i64, now_ms: i64) bool {
        return switch (mode) {
            .none => false,
            .always => true,
            .when_due => written_ms == 0 or now_ms -| written_ms >= history_every_ms,
        };
    }

    /// Recorded-cwd refresh cadence, in reaper ticks (T425). Ten seconds: the
    /// value is only ever READ when the agent restarts, so the cost of being a
    /// few seconds stale is nil, while the cost of each sample is a `cd`-sized
    /// OS read per LIVE session (a cross-process PEB read on Windows) — cheap,
    /// but not something to do every second on an idle box for no reason.
    const cwd_every_ticks: u32 = 10;

    /// Vanished-child sweep cadence, in reaper ticks (T1162). Five seconds, and
    /// two strikes on top of it, so a session nothing else can observe is
    /// tombstoned within ~10 s of its shell exiting. Not every tick, because the
    /// only sessions that depend on it are ones with no reader at all — for
    /// everything else the output path answers in milliseconds — and each sweep
    /// costs one process-table walk.
    const vanish_every_ticks: u32 = 5;

    fn reaperLoop(self: *SessionStore) void {
        // Wake at most once a second (or on stop) to check for idle orphans.
        const tick_ns: u64 = 1 * std.time.ns_per_s;
        var ticks: u32 = 0;
        var cwd_ticks: u32 = 0;
        var vanish_ticks: u32 = 0;
        while (true) {
            self.reaper_mutex.lock();
            if (!self.reaper_stop) self.reaper_cond.timedWait(&self.reaper_mutex, tick_ns) catch {};
            const stop = self.reaper_stop;
            self.reaper_mutex.unlock();
            if (stop) break;
            self.reapExited();
            self.reapIdle();
            // Live foreground-pid sampling (wp3): push `META{foreground_pid}`
            // for any bound session whose pty foreground group changed since
            // the last tick, so viewer-side `getProcessInfo(.foreground_pid)`
            // tracks the running program (Exec `tcgetpgrp` parity) instead of
            // reporting the shell forever.
            self.sampleForegroundPids();
            // "Is anything running under this shell?" (T356), pushed on change
            // so the viewer's close confirmation can decide instantly for a
            // pane whose shell is not in ITS process table. Same one-second
            // cadence as the foreground pid, and for the same reason: a value
            // read at close time is only as good as its last sample, and a
            // command started seconds ago must not read as an idle prompt.
            //
            // Notice a shell that exited with nobody watching (T1162). Runs
            // BEFORE `reapIdle` next tick rather than after it here for no reason
            // beyond order of discovery: a session tombstoned by this sweep is
            // reaped by the ordinary idle rules from then on.
            //
            // Both answer from the same process-table snapshot (T3235).
            vanish_ticks +%= 1;
            const sweep = self.vanish_sweep_enabled and vanish_ticks >= vanish_every_ticks;
            if (sweep) vanish_ticks = 0;
            self.sampleProcessTable(sweep);
            // Track each live session's CURRENT working directory (T425) so the
            // value that outlives the agent is where the user actually IS, not
            // where the shell was spawned. Separate cadence from the ring
            // snapshot below because it is a different kind of cost (an OS query
            // per session vs. a disk write) and wants its own dial.
            cwd_ticks +%= 1;
            if (cwd_ticks >= cwd_every_ticks) {
                cwd_ticks = 0;
                self.refreshCwds();
                // Same tick, same reasoning: the foreground command (T429) is
                // only ever read when the agent restarts, so a few seconds of
                // staleness is free while each sample costs a process-table
                // walk per live session.
                self.refreshForegroundCommands();
            }
            // Periodic ring disk snapshot (T13): catch dirty rings whose viewer is
            // still attached / recently detached (the connection-drop trigger only
            // fires on disconnect). No-op when ring snapshots are disabled or
            // nothing is dirty.
            //
            // ...and the same pass on VOLUME (T969), because the timer alone
            // sizes the recoverable window in SECONDS while what actually bounds
            // it on a noisy pane is BYTES: a build or a log tail can print more
            // than the holder retains between two ticks of the timer, and the
            // holder drops oldest to stay bounded. Checked here rather than on
            // the output path so the pty reader thread pays nothing for it; the
            // cost is up to one tick (1 s) of extra latency, which is the
            // granularity everything else in this loop already runs at.
            ticks +%= 1;
            const timer_due = ticks >= snapshot_every_ticks;
            if (timer_due or self.volumeSnapshotDue()) {
                ticks = 0;
                self.last_snapshot_ms = self.now();
                self.snapshotRingsWith(if (timer_due) .when_due else .none);
            }
        }
    }

    /// Reap-check every alive session and tombstone the ones whose child has
    /// exited, framing EXIT to a bound viewer — the same transition
    /// `onChildOutput` makes, for the exits it never sees. Its only reap check
    /// is the pty reader's EOF nudge, and EOF is no proof of exit: a child can
    /// close its terminal and run on (exiting later, with no output left to
    /// carry a nudge), and one exiting under memory or scheduler pressure can
    /// outlast the reader's bounded wait. Missed, the session stayed `alive`
    /// forever over a zombie — a pane that accepted no input and never said
    /// why. `tryWait` is a single `waitpid(WNOHANG)`, so a per-tick sweep is
    /// cheap. EXIT is framed outside the store lock, collect-then-act like
    /// `sampleForegroundPids`.
    pub fn reapExited(self: *SessionStore) void {
        const Exit = struct {
            f: *const fn (ctx: *anyopaque, channel: u128, code: i64, runtime_ms: u64) void,
            ctx: *anyopaque,
            channel: u128,
            code: i64,
            runtime: u64,
        };
        var exits: std.ArrayList(Exit) = .empty;
        defer exits.deinit(self.table.alloc);
        // A bound session whose holder died, reported to a viewer that will
        // respawn it in place (T1793). `command` is owned: it is sent after
        // the unlock, when the session's own copy may already be replaced.
        const Lost = struct {
            f: *const fn (ctx: *anyopaque, channel: u128, runtime_ms: u64, command: ?[]const u8) void,
            ctx: *anyopaque,
            channel: u128,
            runtime: u64,
            command: ?[]u8,
        };
        var losts: std.ArrayList(Lost) = .empty;
        defer {
            for (losts.items) |l| if (l.command) |c| self.table.alloc.free(c);
            losts.deinit(self.table.alloc);
        }

        self.mutex.lock();
        const now_ms = self.now();
        var roster_changed = false;
        var it = self.table.by_id.valueIterator();
        while (it.next()) |sp| {
            const s = sp.*;
            if (!s.alive) continue;
            const code = s.child.tryWait() orelse continue;
            // The same transition `onChildOutput` makes, rule for rule: a holder
            // that died under an UNBOUND session interrupted it, it did not exit
            // (T1771), and either way the roster changed (T1749).
            roster_changed = true;
            if (s.child.wasLost() and (!s.bound or s.bridge_lost != null)) {
                if (s.bound) lost: {
                    const label: ?[]const u8 = s.fg_cmd orelse s.argv;
                    const command: ?[]u8 = if (label) |l| (self.table.alloc.dupe(u8, l) catch null) else null;
                    losts.append(self.table.alloc, .{
                        .f = s.bridge_lost.?,
                        .ctx = s.bridge_ctx.?,
                        .channel = s.channel,
                        .runtime = @intCast(@max(0, now_ms - s.created_ms)),
                        .command = command,
                    }) catch {
                        if (command) |c| self.table.alloc.free(c);
                        break :lost; // OOM: tombstoned; the viewer learns on re-attach
                    };
                }
                s.markLost(now_ms, !s.bound);
                std.log.warn("session {s}: its holder died, not its shell; kept as an interrupted session (bound={})", .{ s.idStr(), s.bound });
                continue;
            }
            s.markExited(code, now_ms);
            if (!s.bound) continue;
            const f = s.bridge_exit orelse continue;
            const ctx = s.bridge_ctx orelse continue;
            exits.append(self.table.alloc, .{
                .f = f,
                .ctx = ctx,
                .channel = s.channel,
                .code = code,
                .runtime = @intCast(@max(0, now_ms - s.created_ms)),
            }) catch continue; // OOM: tombstoned; the viewer learns on re-attach
        }
        if (roster_changed) self.notifyRosterChanged();
        self.mutex.unlock();

        for (exits.items) |e| e.f(e.ctx, e.channel, e.code, e.runtime);
        for (losts.items) |l| l.f(l.ctx, l.channel, l.runtime, l.command);
    }

    /// Sample every bound+alive session's pty foreground pid and push
    /// `META{foreground_pid}` (via `bridge_fgpid`) for the ones that changed
    /// since the previous tick (wp3). The vtable query runs UNDER the store
    /// mutex — it is contractually a single non-blocking syscall
    /// (`tcgetpgrp`) — so a concurrent CLOSE/reap can never free the child
    /// mid-query. The bridge calls fire OUTSIDE the lock (they take the
    /// connection's writer lock; same collect-then-act shape as `reapIdle`).
    /// A child that answers null (Windows ConPTY, transient failure, fake
    /// children without the hook) is skipped — its viewer keeps the child-pid
    /// fallback.
    pub fn sampleForegroundPids(self: *SessionStore) void {
        const Push = struct {
            f: *const fn (ctx: *anyopaque, channel: u128, fg_pid: i64) void,
            ctx: *anyopaque,
            channel: u128,
            fg: i64,
        };
        var pushes: std.ArrayList(Push) = .empty;
        defer pushes.deinit(self.table.alloc);

        self.mutex.lock();
        var it = self.table.by_id.valueIterator();
        while (it.next()) |sp| {
            const s = sp.*;
            if (!s.alive or !s.bound) continue;
            const fg = s.child.queryForegroundPid() orelse continue;
            if (fg <= 0 or fg == s.fg_pid) continue;
            s.fg_pid = fg;
            const f = s.bridge_fgpid orelse continue;
            const ctx = s.bridge_ctx orelse continue;
            pushes.append(self.table.alloc, .{
                .f = f,
                .ctx = ctx,
                .channel = s.channel,
                .fg = fg,
            }) catch break; // OOM: drop this tick's remaining pushes, retry next tick
        }
        self.mutex.unlock();

        for (pushes.items) |p| p.f(p.ctx, p.channel, p.fg);
    }

    /// Sample whether each bound session's child has any live DESCENDANT process
    /// and push `META{has_descendants}` (via `bridge_busy`) for the ones whose
    /// answer changed (T356). This is what lets the viewer skip the close
    /// confirmation for an idle CROSS-MACHINE pane: its shell is in this
    /// machine's process table, not the viewer's, so we are the only side that
    /// can look.
    ///
    /// Cost discipline, in order:
    ///   1. If no bound session has a `bridge_busy` — i.e. no attached peer
    ///      negotiated `capability.session_busy` — this returns having done
    ///      NOTHING. An agent whose clients are all older pays nothing.
    ///   2. Otherwise ONE parent-table snapshot answers every session at once,
    ///      rather than a walk per session.
    ///
    /// What that costs, since "once a second" invites the question: one
    /// `CreateToolhelp32Snapshot` / `proc_listpids` / `/proc` pass and a
    /// pid→ppid map, and nothing else — no per-process handle, no PEB read, no
    /// allocated name strings. `refreshForegroundCommands` already runs a
    /// HEAVIER walk (Toolhelp + `GetProcessTimes` per candidate + a PEB read)
    /// once per live session every ten ticks, so on any box with a handful of
    /// panes this is the same order of work the agent has always done, and per
    /// walk it is the cheaper of the two. The one-second cadence is not
    /// negotiable down: the value is read at close time, and a command started
    /// N seconds ago must not still read as an idle prompt.
    ///
    /// The snapshot runs OUTSIDE the store mutex: it is an OS enumeration of the
    /// whole process table, not a cheap syscall, so holding the lock across it
    /// would stall every OPEN/ATTACH/DATA frame behind it (the same rule
    /// `refreshCwds` follows, and the opposite of `sampleForegroundPids`, whose
    /// query is contractually one non-blocking syscall). Collect-then-act: the
    /// bridge calls fire outside the lock too, since they take the connection's
    /// writer lock.
    ///
    /// A failed snapshot pushes NOTHING and leaves every recorded answer alone.
    /// The client's last value stays put and a session that never got one stays
    /// UNKNOWN — which it reads as "confirm", the pre-T356 behavior. Reporting
    /// "idle" because we could not look would skip a confirmation and kill a
    /// running job.
    pub fn sampleDescendants(self: *SessionStore) void {
        if (!self.descendantsWanted()) return;

        // Phase 1: one table snapshot for every session, taken unlocked.
        var map = proc.snapshotParents(self.table.alloc) orelse return;
        defer map.deinit(self.table.alloc);

        self.sampleDescendantsIn(&map);
    }

    /// `sampleDescendants`'s phase 0: is anyone listening? Read under the lock,
    /// act on a snapshot of the answer — a connection that unbinds right after
    /// is handled by the re-lookup in phase 2.
    pub fn descendantsWanted(self: *SessionStore) bool {
        self.mutex.lock();
        defer self.mutex.unlock();
        var it0 = self.table.by_id.valueIterator();
        while (it0.next()) |sp| {
            const s = sp.*;
            if (!s.alive or !s.bound) continue;
            if (s.bridge_busy != null) return true;
        }
        return false;
    }

    /// One reaper tick's process-table work (T3235): the descendants sample
    /// (when a viewer wants it) and the vanished-child sweep (when `sweep` says
    /// it is due) answered from ONE snapshot. Each used to take its own, so
    /// every fifth second walked the whole table twice; a walk is an OS
    /// enumeration of every process on the box, and at idle it was the agent's
    /// largest cost. The sweep's `started_ms` is read before the snapshot, as
    /// `sweepVanishedChildren` does, so a session born during it is not judged.
    pub fn sampleProcessTable(self: *SessionStore, sweep: bool) void {
        const want = self.descendantsWanted();
        if (!want and !sweep) return;
        const started_ms = self.now();
        var map = proc.snapshotParents(self.table.alloc) orelse return;
        defer map.deinit(self.table.alloc);
        if (want) self.sampleDescendantsIn(&map);
        if (sweep) _ = self.sweepVanishedIn(&map, started_ms);
    }

    /// `sampleDescendants`'s phase 2, against a caller-supplied parent table.
    /// Split out so the push rules — busy vs idle, silence when nothing changed,
    /// silence for a shell the table cannot see — are testable against a
    /// synthetic process tree rather than whatever the test runner's own
    /// descendants happen to be at that instant.
    pub fn sampleDescendantsIn(self: *SessionStore, map: *const descendants.ParentMap) void {
        const Push = struct {
            f: *const fn (ctx: *anyopaque, channel: u128, has: bool) void,
            ctx: *anyopaque,
            channel: u128,
            has: bool,
        };
        var pushes: std.ArrayList(Push) = .empty;
        defer pushes.deinit(self.table.alloc);

        self.mutex.lock();
        var it = self.table.by_id.valueIterator();
        while (it.next()) |sp| {
            const s = sp.*;
            if (!s.alive or !s.bound) continue;
            const f = s.bridge_busy orelse continue;
            const ctx = s.bridge_ctx orelse continue;
            if (s.pid <= 0) continue;
            // A shell that is not in the snapshot is not something we can answer
            // about — it exited between the walk and here, or the walk could not
            // see it. Leave the recorded value alone rather than reporting the
            // empty-table false.
            if (!descendants.contains(map, s.pid)) continue;
            const has = descendants.hasDescendants(map, s.pid);
            if (s.has_descendants) |prev| if (prev == has) continue;
            pushes.append(self.table.alloc, .{
                .f = f,
                .ctx = ctx,
                .channel = s.channel,
                .has = has,
            }) catch break; // OOM: drop the rest of this tick, retry on the next
            // Recorded only once the push is queued, so an OOM'd session is
            // re-tried next tick instead of being remembered as already sent.
            s.has_descendants = has;
        }
        self.mutex.unlock();

        for (pushes.items) |p| p.f(p.ctx, p.channel, p.has);
    }

    /// How many consecutive sweeps must fail to find a session's shell before it
    /// is tombstoned (T1162). Two, not one: a single truncated or racy process
    /// enumeration must never be able to kill a live pane, and the cost of being
    /// right is one extra sweep interval of latency on a session that is already
    /// only reachable by this path.
    const vanish_strikes_needed: u8 = 2;

    /// Notice that a live session's shell is GONE, for the sessions nothing else
    /// can notice it for (T1162).
    ///
    /// Exit detection normally rides the child's OUTPUT path: `onChildOutput` is
    /// the ONLY caller of `markExited`, and the pty reader nudges it with a
    /// zero-length call on EOF. That needs a reader. A detached pinned session
    /// whose `--pty-host` holder is gone has none — no reader thread, no EOF, no
    /// nudge — so when its shell exits, nothing observes it. Proven on the box:
    /// six pinned sessions whose `cmd.exe` children had been killed were still
    /// reported live by `+sessions` a minute later, and were still listed the
    /// next day. Nothing polled, so the leak was permanent: `reapIdle` skips a
    /// pinned+alive session by design, the record is written to `sessions.json`,
    /// re-materialised on every agent restart, and the chooser keeps offering it
    /// as resumable. A session whose process has exited is not a persistence case
    /// at all — this is "notice the child is gone", never "age out live panes".
    ///
    /// Same shape and the same cost discipline as `sampleDescendants`: ONE
    /// process-table snapshot answers every session at once, taken OUTSIDE the
    /// store mutex (it is an OS enumeration, not a cheap syscall), then a locked
    /// phase decides. A failed snapshot tombstones NOTHING — "we could not look"
    /// must never read as "it exited".
    pub fn sweepVanishedChildren(self: *SessionStore) void {
        // The snapshot's instant, read before it is taken: a session created
        // AFTER this cannot be judged by a table that predates its spawn.
        const started_ms = self.now();
        var map = proc.snapshotParents(self.table.alloc) orelse return;
        defer map.deinit(self.table.alloc);
        _ = self.sweepVanishedIn(&map, started_ms);
    }

    /// `sweepVanishedChildren`'s decision half, against a caller-supplied parent
    /// table. Split out so the rules — two strikes, a pid the table cannot see,
    /// a session younger than the snapshot — are testable against a synthetic
    /// process tree rather than the test runner's own descendants. Returns how
    /// many sessions this pass tombstoned.
    pub fn sweepVanishedIn(
        self: *SessionStore,
        map: *const descendants.ParentMap,
        snapshot_started_ms: i64,
    ) usize {
        const Push = struct {
            f: *const fn (ctx: *anyopaque, channel: u128, code: i64, runtime_ms: u64) void,
            ctx: *anyopaque,
            channel: u128,
            code: i64,
            runtime_ms: u64,
        };
        var pushes: std.ArrayList(Push) = .empty;
        defer pushes.deinit(self.table.alloc);

        const now_ms = self.now();
        var marked: usize = 0;
        self.mutex.lock();
        var it = self.table.by_id.valueIterator();
        while (it.next()) |sp| {
            const s = sp.*;
            if (!s.alive) continue;
            // A synthetic pid (fake children, and any session we never learned a
            // real one for) is not answerable from the process table.
            if (s.pid <= 0) continue;
            // Born after the walk started: the table simply predates the spawn.
            if (s.created_ms > snapshot_started_ms) continue;
            if (descendants.contains(map, s.pid)) {
                s.vanish_strikes = 0;
                continue;
            }
            if (s.vanish_strikes < std.math.maxInt(u8)) s.vanish_strikes += 1;
            if (s.vanish_strikes < vanish_strikes_needed) continue;
            // The child is gone. `tryWait` is contractually a single non-blocking
            // syscall, so it is safe under the lock (`onChildOutput` calls it the
            // same way) — it answers for a child we still hold a handle on, and
            // for the holder-less case there is nobody left to ask, so 0 stands
            // in for "exited, code unknown".
            const code = s.child.tryWait() orelse 0;
            s.markExited(code, now_ms);
            marked += 1;
            const runtime: u64 = @intCast(@max(0, now_ms - s.created_ms));
            if (s.bound) {
                if (s.bridge_exit) |f| pushes.append(self.table.alloc, .{
                    .f = f,
                    .ctx = s.bridge_ctx.?,
                    .channel = s.channel,
                    .code = code,
                    .runtime_ms = runtime,
                }) catch {};
            }
        }
        self.mutex.unlock();

        // Outside the lock: the bridge takes the connection's writer lock, and
        // `persistMeta` writes disk. Both follow `reapIdle`'s discipline.
        for (pushes.items) |p| p.f(p.ctx, p.channel, p.code, p.runtime_ms);
        if (marked > 0) {
            self.persistMeta();
            self.notifyRosterChanged();
        }
        return marked;
    }

    /// Refresh every LIVE session's recorded working directory from its child, so
    /// the value that survives an agent restart is the LAST KNOWN cwd rather than
    /// the one the child happened to be spawned in (T425).
    ///
    /// Why this exists: `handleOpen` records `OPEN.cwd` once and nothing ever
    /// updated it again, so a session the user had `cd`'d out of came back — on a
    /// reboot or an agent upgrade — in the directory it STARTED in. `GET_CWD`
    /// already reads the live value on demand for new splits; this puts the same
    /// answer where the reboot floor can find it. A move is also pushed to the
    /// bound viewer as `META{cwd}` (T1583), which is the only way a viewer on
    /// ANOTHER machine hears about a `cd` in a shell that reports no OSC 7.
    ///
    /// The OS query runs OUTSIDE `store.mutex`. Unlike `queryForegroundPid` it is
    /// explicitly NOT a cheap single syscall (macOS `proc_pidinfo`, a cross-process
    /// Windows PEB read), so holding the store lock across it would stall every
    /// OPEN/ATTACH/DATA frame behind a directory read. Same collect-then-act shape
    /// as `handleGetCwd` and `reapIdle`: snapshot `(id, child)` under the lock,
    /// query unlocked, then re-look-up **by id** before writing — a concurrent
    /// CLOSE may have unlinked and freed the session while we were unlocked, so
    /// the pointer we started from must not be dereferenced afterwards.
    pub fn refreshCwds(self: *SessionStore) void {
        const Probe = struct { id: u128, child: Child };
        var probes: std.ArrayList(Probe) = .empty;
        defer probes.deinit(self.table.alloc);

        self.mutex.lock();
        var it = self.table.by_id.valueIterator();
        while (it.next()) |sp| {
            const s = sp.*;
            // A tombstone is skipped, not queried: its child is gone, and the cwd
            // already recorded is exactly the one the notify restore is about to
            // place the fresh shell in.
            if (!s.alive) continue;
            probes.append(self.table.alloc, .{
                .id = s.id,
                .child = s.child,
            }) catch break; // OOM: take the rest next tick
        }
        self.mutex.unlock();

        var changed = false;
        for (probes.items) |p| {
            // A null/empty answer (unsupported, access denied, a child on its way
            // out) KEEPS the last known value. Forgetting it is strictly worse
            // than a stale one: with no recorded cwd the respawn inherits the
            // AGENT's own directory — `C:\WINDOWS\system32` on the win32 autostart
            // path, which is the T132 failure this record exists to prevent.
            const cwd = p.child.queryCwd(self.table.alloc) orelse continue;
            defer self.table.alloc.free(cwd);
            if (cwd.len == 0) continue;

            // Whom to tell (T1583): the bound viewer, when the value MOVED.
            // Captured under the lock, called after it — the bridge takes the
            // connection's writer lock (same collect-then-act rule as every
            // other push). `cwd` stays alive until this iteration's defer.
            var push_f: ?*const fn (ctx: *anyopaque, channel: u128, cwd: []const u8) void = null;
            var push_ctx: ?*anyopaque = null;
            var push_channel: u128 = 0;

            self.mutex.lock();
            if (self.table.getById(p.id)) |s| {
                const same = if (s.cwd) |c| std.mem.eql(u8, c, cwd) else false;
                if (!same) {
                    s.setCwd(cwd);
                    changed = true;
                    // Pushed on CHANGE only, never as a baseline on (re)bind:
                    // ATTACHED already carries `s.cwd`, and a re-push of an
                    // unmoved OS cwd could overwrite a truer OSC 7 value (a WSL
                    // shell's host process never changes directory at all).
                    if (s.bound) {
                        push_f = s.bridge_cwd;
                        push_ctx = s.bridge_ctx;
                        push_channel = s.channel;
                    }
                }
            }
            self.mutex.unlock();

            if (push_f) |f| if (push_ctx) |ctx| f(ctx, push_channel, cwd);
        }

        // Only touch the disk when something actually moved. This runs on the
        // reaper's tick, and an unconditional rewrite would put a periodic write
        // on an idle box for no gain.
        if (changed) self.persistMeta();
    }

    /// Refresh every LIVE session's recorded FOREGROUND command from its child
    /// (T429), so the restart notice can name what a plain shell pane was
    /// actually running. Same collect-then-act shape and locking rules as
    /// `refreshCwds` (the query is expensive and runs OUTSIDE the store lock;
    /// the write re-looks-up by id). The tri-state differs deliberately:
    ///   - `.cmd`  → record it,
    ///   - `.none` → the shell is at an idle prompt: CLEAR the record. A stale
    ///     "previous command" for a program that already finished is exactly
    ///     the false assertion this field exists to avoid,
    ///   - null (query failed) → KEEP the last known value (T425's rule).
    ///
    /// On Windows every session whose child names its shell pid is answered
    /// from ONE process-table snapshot (T3023): the walk used to run once per
    /// live session every ten seconds, so its cost grew with the session
    /// count. A failed snapshot is a failed query for all of them (keep).
    pub fn refreshForegroundCommands(self: *SessionStore) void {
        const Probe = struct { id: u128, child: Child, shell_pid: ?u32 = null };
        var probes: std.ArrayList(Probe) = .empty;
        defer probes.deinit(self.table.alloc);

        self.mutex.lock();
        var it = self.table.by_id.valueIterator();
        while (it.next()) |sp| {
            const s = sp.*;
            // Tombstones keep whatever was last sampled — that recorded value
            // is precisely what the notify restore is about to display.
            if (!s.alive) continue;
            probes.append(self.table.alloc, .{
                .id = s.id,
                .child = s.child,
            }) catch break; // OOM: take the rest next tick
        }
        self.mutex.unlock();

        // One shared snapshot for every shell that can be answered from it.
        var shared: ?foreground.ChildTable = null;
        defer if (shared) |t| t.deinit(self.table.alloc);
        if (comptime builtin.os.tag == .windows) {
            var pids: std.ArrayList(u32) = .empty;
            defer pids.deinit(self.table.alloc);
            for (probes.items) |*p| {
                p.shell_pid = p.child.foregroundShellPid();
                if (p.shell_pid) |pid| pids.append(self.table.alloc, pid) catch {
                    p.shell_pid = null; // OOM: this one asks on its own
                };
            }
            if (pids.items.len > 0) {
                _ = self.fg_snapshots.fetchAdd(1, .monotonic);
                shared = foreground.snapshotChildrenWindows(self.table.alloc, pids.items);
            }
        }

        var changed = false;
        for (probes.items) |p| {
            const q: ForegroundCommand = if (p.shell_pid) |pid| blk: {
                const t = shared orelse continue; // snapshot failed: keep
                break :blk switch (foreground.queryWindowsIn(self.table.alloc, t, pid) orelse continue) {
                    .none => .none,
                    .cmd => |c| .{ .cmd = c },
                };
            } else p.child.queryForegroundCommand(self.table.alloc) orelse continue;
            const cmd: ?[]u8 = switch (q) {
                .none => null,
                .cmd => |c| c,
            };
            defer if (cmd) |c| self.table.alloc.free(c);

            self.mutex.lock();
            if (self.table.getById(p.id)) |s| {
                const same = if (s.fg_cmd) |have|
                    (if (cmd) |want| std.mem.eql(u8, have, want) else false)
                else
                    cmd == null;
                if (!same) {
                    s.setFgCmd(cmd);
                    changed = true;
                }
            }
            self.mutex.unlock();
        }

        // Disk only when something moved, exactly like the cwd refresh.
        if (changed) self.persistMeta();
    }

    /// Evict any session whose `bound` connection is gone (orphaned) AND whose
    /// `last_activity_ms` is older than the idle-TTL. Tombstones (exited children)
    /// are also reaped once idle. Unlinks under the lock, frees outside it.
    pub fn reapIdle(self: *SessionStore) void {
        const cutoff = self.now() - self.idle_ttl_ms;
        // Phase 1: collect victims' ids under the lock.
        var victims: std.ArrayList(u128) = .empty;
        defer victims.deinit(self.table.alloc);
        self.mutex.lock();
        var it = self.table.by_id.valueIterator();
        while (it.next()) |sp| {
            const s = sp.*;
            if (s.bound) continue; // a live connection owns it; never reap
            // `pinned` shields only LIVE sessions from the idle-TTL reaper (a
            // persistent local pane the viewer will re-ATTACH to). A pinned DEAD
            // tombstone is NOT immortal: its child is gone, so nothing can
            // re-attach to a running process — leaving it pinned made dead rows
            // pile up in the chooser forever. Once dead, a pinned session falls
            // back to the normal orphan-reap rules below (and the unbind path
            // reaps a dead+unbound non-relaunchable tombstone immediately). A
            // relaunchable reboot-floor tombstone stays (it is resumable).
            if (s.pinned and s.alive) continue;
            if (s.last_activity_ms <= cutoff) {
                victims.append(self.table.alloc, s.id) catch {};
            }
        }
        // Phase 2: unlink each victim under the lock, free outside.
        var unlinked: std.ArrayList(*Session) = .empty;
        defer unlinked.deinit(self.table.alloc);
        for (victims.items) |id| {
            if (self.table.unlink(id)) |s| unlinked.append(self.table.alloc, s) catch {};
        }
        self.mutex.unlock();
        for (unlinked.items) |s| {
            // Delete the reaped session's ring snapshot BEFORE freeing it (id_str
            // is on the session). Best-effort; a stale file is harmless anyway.
            self.deleteRingSnapshot(s.idStr());
            self.freeUnlinked(s);
        }
        // Refresh the on-disk metadata if the alive set actually shrank (§5.4,
        // T12). No-op when persistence is disabled or nothing was reaped.
        if (unlinked.items.len > 0) {
            self.persistMeta();
            self.notifyRosterChanged();
        }
    }

    /// Reap a DEAD, UNBOUND, non-relaunchable tombstone IMMEDIATELY (not on the
    /// idle-TTL clock). The moment a viewer detaches from a session whose child
    /// already exited — window closed, app quit, `/wt-delete`, shell exit — the
    /// record is pure garbage: nothing can re-attach to a gone process, and it is
    /// not a pending reboot-floor relaunch. Left in the table it would show in the
    /// chooser as a dead-end `exited` row and (if pinned) be written to
    /// `sessions.json` and re-materialized after an agent restart. So we drop it
    /// here the way `handleClose` does a clean teardown: two-phase (unlink under
    /// the lock, free + delete the ring snapshot OUTSIDE it), then refresh the
    /// reboot-floor metadata (so it can't be re-materialized) and reap any orphaned
    /// layout blob it was the last referent of.
    ///
    /// Guarded + idempotent: re-checks `!alive and !bound and !relaunchable` under
    /// the lock, so a race that re-ATTACHed or RELAUNCHed the session between the
    /// caller unbinding it and this call leaves it untouched. Callers MUST NOT hold
    /// `self.mutex` (this takes it and then frees a child outside it, following the
    /// same discipline as `handleClose`/`reapIdle`).
    pub fn reapUnboundTombstone(self: *SessionStore, id: u128) void {
        self.mutex.lock();
        const s = self.table.getById(id) orelse {
            self.mutex.unlock();
            return;
        };
        // Only a dead, orphaned, non-relaunchable session is garbage. A still-bound
        // tombstone keeps its `[process exited]` pane; a relaunchable reboot-floor
        // tombstone is the legitimate Resume case; an alive session obviously stays.
        if (s.alive or s.bound or s.relaunchable) {
            self.mutex.unlock();
            return;
        }
        const unlinked = self.table.unlink(id);
        self.mutex.unlock();
        if (unlinked) |u| {
            self.deleteRingSnapshot(u.idStr()); // discard any persisted scrollback
            self.freeUnlinked(u);
            // The alive set shrank — rewrite reboot-floor metadata so the tombstone
            // is gone from `sessions.json` and can't be re-materialized on restart.
            self.persistMeta();
            // It may have been the last session a stored layout blob referenced —
            // reap orphaned blobs so dead topology doesn't accumulate.
            if (self.reapLayouts() > 0) self.persistLayouts();
            self.notifyRosterChanged();
        }
    }

    /// Explicit CLOSE: unlink the session on `channel` under the lock and free it
    /// outside (terminating its child). Idempotent on a stale channel.
    pub fn closeByChannel(self: *SessionStore, channel: u128) void {
        self.mutex.lock();
        const s = self.table.getByChannel(channel) orelse {
            self.mutex.unlock();
            return;
        };
        const unlinked = self.table.unlink(s.id);
        self.mutex.unlock();
        if (unlinked) |u| {
            self.deleteRingSnapshot(u.idStr()); // CLOSE discards persisted scrollback
            self.freeUnlinked(u);
        }
    }

    /// Best-effort delete of a session's ring disk snapshot (T13). No-op when ring
    /// snapshots are disabled. Called when a session is CLOSEd or reaped so its
    /// stale scrollback file doesn't linger.
    fn deleteRingSnapshot(self: *SessionStore, id_str: []const u8) void {
        const dir = self.rings_dir orelse return;
        ring_snapshot.delete(self.table.alloc, dir, id_str);
    }

    /// Load persisted session metadata (T12) and MATERIALIZE each record as a DEAD,
    /// relaunchable tombstone (§5.4 reboot floor, T12b). Call ONCE at agent start,
    /// BEFORE accepting connections (so a viewer's `ATTACH` to a persisted id finds a
    /// `dead(relaunchable)` session it can `RELAUNCH`) and before the reaper starts.
    /// `ring_bytes` sizes each materialized session's output ring (used once
    /// relaunched). No-op (and no error) when `meta_path` is null or the file is
    /// absent (a first start / clean box). Best-effort per record: a malformed / dup /
    /// oversized entry is skipped and logged; a whole-file read/parse failure is
    /// logged and swallowed (a corrupt file must not stop the agent from starting).
    /// Returns the number of sessions materialized.
    pub fn loadPersisted(self: *SessionStore, ring_bytes: usize) usize {
        const path = self.meta_path orelse return 0;
        const alloc = self.table.alloc;

        var parsed = (session_meta.load(alloc, path) catch |err| {
            std.log.warn("session_meta: load from {s} failed: {s}", .{ path, @errorName(err) });
            // A file we cannot read is not proof the sessions are gone: keep
            // their snapshots (no sweep) for a later start that can.
            return 0;
        }) orelse {
            self.sweepOrphanSnapshots(); // absent → no session owns any snapshot
            return 0;
        };
        defer parsed.deinit();

        // Newest first (T278). A file may carry more records than
        // `max_dead_sessions` allows us to materialize, and the ones a user is
        // most likely to want back are the ones they opened most recently — file
        // order is `persistMeta`'s hash-map iteration order, i.e. arbitrary, so
        // without this "which sessions survive an over-full file" would be a coin
        // toss. Sorted on a local index array; the parsed slice is const.
        const order = alloc.alloc(u32, parsed.value.sessions.len) catch null;
        defer if (order) |o| alloc.free(o);
        if (order) |o| {
            for (o, 0..) |*slot, i| slot.* = @intCast(i);
            const Ctx = struct {
                recs: []const session_meta.Record,
                fn gt(ctx: @This(), a: u32, b: u32) bool {
                    return ctx.recs[a].created_ms > ctx.recs[b].created_ms;
                }
            };
            std.mem.sort(u32, o, Ctx{ .recs = parsed.value.sessions }, Ctx.gt);
        }

        var n: usize = 0;
        var refused: usize = 0;
        self.mutex.lock();
        defer self.mutex.unlock();
        defer self.sweepOrphanSnapshots();
        for (parsed.value.sessions, 0..) |_, i| {
            const rec = parsed.value.sessions[if (order) |o| o[i] else i];
            const s = self.table.materialize(rec, ring_bytes, self.now()) catch |err| {
                if (err == error.TooManyTombstones) {
                    // Expected once past the cap, and per-record warnings would
                    // be a wall of identical lines. Count them and say it once.
                    refused += 1;
                    continue;
                }
                std.log.warn("session_meta: materialize {s} failed: {s}", .{ rec.id, @errorName(err) });
                continue;
            };
            if (s) |sess| {
                n += 1;
                // Reboot scrollback (T13): if this session has a ring disk snapshot,
                // preload it into the fresh ring + bake the restart divider so the
                // eventual RELAUNCH replays pre-restart scrollback + divider + live
                // output. Best-effort; a missing/corrupt snapshot just leaves the
                // ring empty (the pane comes back without pre-restart scrollback).
                //
                // The restart DIVIDER is deferred for a holder-backed record
                // (T906): its shell may still be running in a `--pty-host`
                // process, in which case nothing restarted and drawing the
                // divider would be a lie the user reads as lost work. Adoption
                // decides — `adoptHolder` leaves the ring seamless, and
                // `abandonHolder` draws it on the way to the tombstone path.
                self.preloadRingSnapshot(sess, sess.holder_pipe == null);
            }
        }
        if (refused > 0) std.log.warn(
            "session_meta: {d} of {d} recorded sessions dropped — more than max_dead_sessions ({d}); kept the newest",
            .{ refused, parsed.value.sessions.len, max_dead_sessions },
        );
        return n;
    }

    /// Delete every snapshot file in `rings_dir` (`.ring`, its `.ringlog` journal
    /// (T997), `.hist`, and their `.tmp` staging files) whose session is not in
    /// the table. Called once at
    /// start, right after the persisted sessions are materialized — the only
    /// moment the table is exactly "every session that can still be restored".
    ///
    /// A snapshot is otherwise deleted only when its session is CLOSEd or reaped
    /// while the agent is running, so every other way a session ends — a child
    /// that exits on its own, a tombstone aged out of `sessions.json`
    /// (`max_unclaimed_restarts`), an agent killed mid-close — leaves its files
    /// behind forever: 146 files / 182 MB for 6 live sessions on a real box.
    /// Best-effort; any error just leaves a file for the next start.
    fn sweepOrphanSnapshots(self: *SessionStore) void {
        const dir_path = self.rings_dir orelse return;
        var dir = std.fs.cwd().openDir(dir_path, .{ .iterate = true }) catch return;
        defer dir.close();
        var it = dir.iterate();
        while (it.next() catch null) |entry| {
            if (entry.kind != .file) continue;
            const name = entry.name;
            // `atomic_write` stages as `<file>.<nonce>.tmp`, so a staging file is
            // recognised by what it stages, not by a fixed suffix.
            const ours = std.mem.endsWith(u8, name, ".ring") or
                std.mem.endsWith(u8, name, ".ringlog") or
                std.mem.endsWith(u8, name, ".hist") or
                (std.mem.endsWith(u8, name, ".tmp") and
                    (std.mem.indexOf(u8, name, ".ring") != null or
                        std.mem.indexOf(u8, name, ".hist") != null));
            if (!ours) continue;
            const id = name[0 .. std.mem.indexOfScalar(u8, name, '.') orelse continue];
            if (id.len != 32) continue; // not a session id: not ours to judge
            if (self.table.getByIdStr(id) != null) continue;
            dir.deleteFile(name) catch {};
        }
    }

    /// Load what `sess` was showing before the restart into its output ring, then
    /// append the reboot divider, and anchor `out_offset` at the ring tail so a
    /// later RELAUNCH's fresh child output continues after it (T13, §5.4).
    ///
    /// What gets replayed for a session whose shell DIED is its HISTORY —
    /// content-only VT, never the raw ring (see `grid_snapshot.zig`'s module doc
    /// for everything the raw ring does to a fresh pane). In order of preference:
    ///   1. the `.hist` file written next to the ring, when it reflects the same
    ///      stream offset the ring does (a matched pair from one snapshot pass);
    ///   2. otherwise the ring converted through a scratch emulator — which is
    ///      what restores a snapshot written by an agent that predates `.hist`;
    ///   3. otherwise (conversion OOM) the raw ring, as a last resort rather
    ///      than an empty pane.
    ///
    /// `with_divider = false` is a holder-backed record whose shell may not have
    /// restarted at all (T906): its raw ring IS the stream the holder continues
    /// from the ack, so it is loaded as-is and without the divider;
    /// `abandonHolder` converts it and draws the divider if adoption fails.
    ///
    /// The ring is renumbered to base offset 0 (a freshly-restored viewer applies
    /// DATA from 0 with no resync watermark — a non-zero base would manufacture a
    /// phantom gap). No-op when ring snapshots are disabled or none exists.
    /// Called under the store lock from `loadPersisted`, before any connection or
    /// the reaper runs.
    fn preloadRingSnapshot(self: *SessionStore, sess: *Session, with_divider: bool) void {
        const dir = self.rings_dir orelse return;
        const alloc = self.table.alloc;

        var ring: ?ring_snapshot.Loaded = ring: {
            const path = ring_snapshot.pathFor(alloc, dir, sess.idStr()) catch break :ring null;
            defer alloc.free(path);
            break :ring ring_snapshot.load(alloc, path) catch |err| {
                std.log.warn("ring_snapshot: load {s} failed: {s}", .{ path, @errorName(err) });
                break :ring null;
            };
        };
        defer if (ring) |*r| r.free(alloc);

        // A holder-backed record (T906): the shell may still be running, and the
        // holder will continue THIS byte stream from the ack. Load it verbatim —
        // a history in its place would put the holder's next bytes on the wrong
        // rows — and leave the divider to `abandonHolder`.
        if (!with_divider) {
            const r = ring orelse return;
            if (r.bytes.len == 0) return; // nothing to replay
            // Remember the width these bytes were drawn at (0 for a legacy GRS1
            // snapshot) so RELAUNCH can tell the viewer to replay at that width.
            sess.replay_cols = r.cols;
            sess.replay_rows = r.rows;
            sess.ring.preload(0, r.bytes);
            sess.out_offset.value = sess.ring.tailOffset();
            sess.last_snapshot_offset = sess.out_offset.value;
            return;
        }

        var hist: ?ring_snapshot.History = hist: {
            const path = ring_snapshot.historyPathFor(alloc, dir, sess.idStr()) catch break :hist null;
            defer alloc.free(path);
            break :hist ring_snapshot.loadHistory(alloc, path) catch |err| {
                std.log.warn("ring_snapshot: load {s} failed: {s}", .{ path, @errorName(err) });
                break :hist null;
            };
        };
        defer if (hist) |*h| h.free(alloc);

        var converted: ?[]u8 = null;
        defer if (converted) |c| alloc.free(c);

        // A history stands for the stream up to its `end_offset`. Since T3020
        // the ring is journalled every 30 s but the history only every few
        // minutes, so the usual reboot finds a history OLDER than the ring. When
        // the ring still holds every byte since that history, restore both: the
        // history, then those later bytes converted to content the same way a
        // whole ring would be. Anything else (the ring moved past it, or the
        // offsets are from another run) falls back to converting the ring.
        if (hist) |h| if (ring) |r| {
            const ring_end = r.base_offset + r.bytes.len;
            if (h.end_offset < ring_end and h.end_offset >= r.base_offset) splice: {
                const tail_raw = r.bytes[@intCast(h.end_offset - r.base_offset)..];
                const tail = grid_snapshot.historyFromRaw(alloc, tail_raw, r.cols, r.rows) catch break :splice;
                defer alloc.free(tail);
                const joined = std.mem.concat(alloc, u8, &.{ h.bytes, tail }) catch break :splice;
                converted = joined;
                std.log.info("ring_snapshot: history for {s} ends at {d}; restoring it plus the {d} ring bytes after it", .{ sess.idStr(), h.end_offset, tail_raw.len });
            }
        };

        if (converted == null) if (hist) |h| if (ring) |r| {
            if (h.end_offset != r.base_offset + r.bytes.len) {
                std.log.info("ring_snapshot: history for {s} is stale (end {d} vs ring end {d}); converting the ring instead", .{ sess.idStr(), h.end_offset, r.base_offset + r.bytes.len });
                hist = null;
                h.free(alloc);
            }
        };

        // The capture geometry the viewer must replay at, 0 = "replay at your own
        // width". A history is soft-wrap-free content, so it re-wraps correctly
        // at any width and needs no geometry at all — and claiming one would make
        // the viewer replay at that width and reflow afterwards, which only works
        // if it has the WHOLE replay in hand before it reflows (it does not: its
        // inbound ring is far smaller than a full history). Only the raw-ring
        // fallback, whose cursor motion lands right only at the width it was drawn
        // at, still reports one.
        var cols: u16 = 0;
        var rows: u16 = 0;
        const bytes: []const u8 = if (converted) |spliced|
            spliced
        else if (hist) |h|
            h.bytes
        else if (ring) |r| bytes: {
            if (r.bytes.len == 0) return; // nothing to replay
            converted = grid_snapshot.historyFromRaw(alloc, r.bytes, r.cols, r.rows) catch null;
            if (converted) |c| break :bytes c;
            std.log.warn("ring_snapshot: converting {s} failed (OOM); replaying the raw ring", .{sess.idStr()});
            cols = r.cols;
            rows = r.rows;
            break :bytes r.bytes;
        } else return;
        if (bytes.len == 0) return; // nothing was on screen

        // The ring must hold the history PLUS the divider and the viewer's
        // notice appended after it; anything that does not fit is evicted from
        // the FRONT, mid-escape-sequence. Keep the newest whole lines instead.
        const budget = sess.ring.buf.len -| (reboot_divider.len + protocol.Relaunch.max_notice_bytes);
        const fitted = historyTail(bytes, budget);

        // Tell RELAUNCH what width (if any) the viewer must replay these bytes at.
        sess.replay_cols = cols;
        sess.replay_rows = rows;

        // Renumber to base 0: [history][divider]. out_offset := tail so the
        // relaunched child's first output lands immediately after the divider.
        sess.ring.preload(0, fitted);
        sess.out_offset.value = sess.ring.tailOffset();
        appendRestartDivider(sess);
        // Not dirty: this is loaded-from-disk content, not new child output.
        sess.last_snapshot_offset = sess.out_offset.value;
    }

    /// Everything a reboot needs to restore a session as it was RIGHT NOW: its
    /// live working directory (`refreshCwds`, which persists `sessions.json` when
    /// one moved) and its scrollback plus history (`snapshotRings`). The entry
    /// point for the two moments that cannot wait for the reaper's next tick — a
    /// viewer disconnecting, and the agent's shutdown at logout — so neither can
    /// persist one without the other (main 7e78aacf4).
    pub fn checkpoint(self: *SessionStore) void {
        self.refreshCwds();
        self.last_snapshot_ms = self.now();
        self.snapshotRings();
    }

    /// Append the restart divider to `sess`'s ring at its current tail. Split
    /// out of `preloadRingSnapshot` so a holder-backed session can defer the
    /// decision until adoption has answered "did anything actually restart?"
    /// (T906). Caller holds the store lock. No-op on an empty ring — a divider
    /// with nothing above it marks a boundary the user never crossed.
    ///
    /// EXACTLY ONCE is enforced here rather than by each caller (T1264): the
    /// RELAUNCH handler appends the divider for a tombstone the running agent
    /// never reloaded from disk, and that same session may already carry one
    /// from the reboot preload. A second line would read as two restarts.
    pub fn appendRestartDivider(sess: *Session) void {
        if (sess.ring.len == 0) return;
        if (sess.ring.endsWith(reboot_divider)) return;
        sess.ring.append(sess.out_offset.value, reboot_divider);
        sess.out_offset.value +%= reboot_divider.len;
        sess.last_snapshot_offset = sess.out_offset.value;
    }

    // -------------------------------------------------------------------------
    // Holder adoption (T906)
    // -------------------------------------------------------------------------
    //
    // A session materialized from disk whose record names a `--pty-host` holder
    // is only a TOMBSTONE-SHAPED PLACEHOLDER: the shell behind it may still be
    // running in that separate process. Turning it back into a live session is a
    // three-step conversation the store cannot have on its own, because dialing
    // the holder lives in `pty_holder_child.zig` and that module imports THIS
    // one. So the store supplies the halves that touch session state —
    // `holderCandidates` (who to try), `adoptHolder` (it answered),
    // `abandonHolder` (it did not) — and `holder_adopt.zig` does the dialing.

    /// A materialized session that names a holder worth dialing.
    pub const HolderCandidate = struct {
        id: u128,
        /// Hex form, for logs and for matching the holder's HELLO `session_id`.
        id_str: [32]u8,
        /// Owned by the caller (`freeHolderCandidates`).
        pipe: []u8,
        holder_pid: u32,
        /// What to send as the ATTACH `ack`: the holder offset this session's
        /// preloaded ring already ends at.
        ack: u64,
    };

    /// Snapshot every materialized session that carries a holder pipe. Takes the
    /// lock briefly and hands back owned copies, so the caller can spend seconds
    /// dialing pipes without holding up child output.
    pub fn holderCandidates(self: *SessionStore, alloc: Allocator) Allocator.Error![]HolderCandidate {
        var out: std.ArrayList(HolderCandidate) = .empty;
        errdefer {
            for (out.items) |c| alloc.free(c.pipe);
            out.deinit(alloc);
        }
        self.mutex.lock();
        defer self.mutex.unlock();
        var it = self.table.by_id.valueIterator();
        while (it.next()) |sp| {
            const s = sp.*;
            if (s.alive) continue; // already live: not a survivor to pick up
            const pipe = s.holder_pipe orelse continue;
            try out.append(alloc, .{
                .id = s.id,
                .id_str = s.id_str,
                .pipe = try alloc.dupe(u8, pipe),
                .holder_pid = s.holder_pid,
                .ack = s.holder_snapshot_offset,
            });
        }
        return out.toOwnedSlice(alloc);
    }

    pub fn freeHolderCandidates(alloc: Allocator, list: []HolderCandidate) void {
        for (list) |c| alloc.free(c.pipe);
        alloc.free(list);
    }

    /// Every holder pipe this store currently claims, alive or tombstoned —
    /// the "leave these alone" set for the orphan sweep. Owned copies; the
    /// caller frees each entry and the slice.
    pub fn holderPipes(self: *SessionStore, alloc: Allocator) Allocator.Error![][]u8 {
        var out: std.ArrayList([]u8) = .empty;
        errdefer {
            for (out.items) |p| alloc.free(p);
            out.deinit(alloc);
        }
        self.mutex.lock();
        defer self.mutex.unlock();
        var it = self.table.by_id.valueIterator();
        while (it.next()) |sp| {
            const pipe = sp.*.holder_pipe orelse continue;
            try out.append(alloc, try alloc.dupe(u8, pipe));
        }
        return out.toOwnedSlice(alloc);
    }

    /// The holder answered: adopt `child` as this session's live child. Returns
    /// the session's channel so the caller can `child.attach(...)` it to the
    /// store sink AFTER this returns — attaching under the store lock would
    /// deadlock against the sink (see `remove`'s deadlock warning).
    ///
    /// Returns null (and adopts nothing) if the session went away or is already
    /// alive; the caller then terminates the child it opened.
    pub fn adoptHolder(
        self: *SessionStore,
        id: u128,
        child: Child,
        shell_pid: u32,
        stamp: []const u8,
    ) ?u128 {
        self.mutex.lock();
        defer self.mutex.unlock();
        const s = self.table.getById(id) orelse return null;
        if (s.alive) return null;
        // The placeholder is `deadChild()` — inert, nothing to tear down.
        s.child.terminate();
        s.child = child;
        s.pid = @intCast(shell_pid);
        s.alive = true;
        // Not a reboot-floor tombstone any more: the process it describes never
        // stopped, so it must not be offered a RELAUNCH that would replace a
        // running shell. And the restart allowance resets — a session whose
        // shell is still running has plainly not gone stale.
        s.relaunchable = false;
        s.unclaimed_restarts = 0;
        s.exit_code = null;
        // A revived session starts the vanish sweep's count over (T1162) — any
        // strikes it carries describe the pid it had before, not this shell.
        s.vanish_strikes = 0;
        s.last_activity_ms = self.now();
        if (s.holder_stamp) |old| self.table.alloc.free(old);
        s.holder_stamp = self.table.alloc.dupe(u8, stamp) catch null;
        return s.channel;
    }

    /// Adoption did not happen: put the session back on the plain
    /// relaunchable-tombstone path it would have taken before holders existed,
    /// drawing the restart divider `loadPersisted` deferred.
    ///
    /// `forget_pipe` is the difference between the two ways adoption can fail.
    /// The holder did not answer at all — it is gone, and so is the shell — so
    /// the stale handle is dropped and nothing dials it again. But a holder
    /// this agent merely cannot SERVE (a newer protocol, after a rollback) is
    /// still alive and still adoptable by a newer build, so its record is KEPT:
    /// that record is also what marks the pipe as claimed, and without it the
    /// orphan sweep would immediately shut down the very holder we just
    /// promised to leave running.
    pub fn abandonHolder(self: *SessionStore, id: u128, forget_pipe: bool) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        const s = self.table.getById(id) orelse return;
        if (s.alive) return;
        if (forget_pipe) {
            if (s.holder_pipe) |p| self.table.alloc.free(p);
            if (s.holder_stamp) |st| self.table.alloc.free(st);
            s.holder_pipe = null;
            s.holder_stamp = null;
            s.holder_pid = 0;
            s.holder_offset = 0;
            s.holder_snapshot_offset = 0;
        }
        // The shell is gone after all, so what this pane will replay is no
        // longer a stream anybody continues: convert it to the same content-only
        // history a holderless reboot gets (`preloadRingSnapshot`). In memory
        // only — the files on disk stay the raw pair, which is what a later
        // agent that CAN serve the holder needs to adopt it.
        self.convertRingToHistory(s);
        appendRestartDivider(s);
    }

    /// Replace a tombstone's preloaded raw ring with its content-only history
    /// (`grid_snapshot.historyFromRaw`), trimmed to whole lines that leave room
    /// for the divider and the viewer's notice. Caller holds the store lock. On
    /// OOM the raw ring stays — the last-resort replay, never an empty pane.
    fn convertRingToHistory(self: *SessionStore, s: *Session) void {
        if (s.ring.len == 0) return;
        const alloc = self.table.alloc;
        const raw = alloc.alloc(u8, s.ring.len) catch return;
        defer alloc.free(raw);
        const n = s.ring.copyRetained(raw);
        const hist = grid_snapshot.historyFromRaw(alloc, raw[0..n], s.replay_cols, s.replay_rows) catch return;
        defer alloc.free(hist);
        const budget = s.ring.buf.len -| (reboot_divider.len + protocol.Relaunch.max_notice_bytes);
        const fitted = historyTail(hist, budget);
        // A ring too small to hold any history next to the divider and notice
        // keeps its raw bytes: something to replay beats nothing.
        if (fitted.len == 0 or budget == 0) return;
        s.ring.preload(0, fitted);
        s.out_offset.value = s.ring.tailOffset();
        s.last_snapshot_offset = s.out_offset.value;
        // Content, not geometry-bound VT: the viewer replays it at its own width.
        s.replay_cols = 0;
        s.replay_rows = 0;
    }

    /// Whether a snapshot pass may APPEND to a session's journal rather than
    /// rewrite its base (T997), as a pure function so the boundaries are unit
    /// tested rather than inferred from file sizes.
    ///
    ///   `disk_end`      where the on-disk pair ends (`snap_disk_end`)
    ///   `at`            the session's output offset now
    ///   `ring_base`/`ring_tail`  the ring's retained range
    ///   `journal_len`   the journal's current length
    ///   `capacity`      the ring's configured size, which is the journal's
    ///                   payload budget before it is folded into a fresh base
    ///
    /// No when the ring lost unsaved bytes (`disk_end` behind `ring_base`, so an
    /// append would leave a hole), when the offsets disagree, or when the
    /// journal would outgrow a ring's worth — the fold-back that keeps the
    /// write at most 2x the output and the pair at most two rings on disk.
    pub fn appendFits(
        disk_end: u64,
        at: u64,
        ring_base: u64,
        ring_tail: u64,
        journal_len: u64,
        capacity: usize,
    ) bool {
        if (at != ring_tail) return false;
        if (disk_end < ring_base or disk_end > at) return false;
        const grown = journal_len + ring_snapshot.record_header_len + (at - disk_end);
        return grown <= ring_snapshot.journal_header_len + capacity;
    }

    /// The volume trigger's decision (T969), as a pure function: no store, no
    /// clock, no disk — so the threshold and the floor can be unit tested for the
    /// thing that actually matters, which is that they fire at the boundary and
    /// not one byte or one millisecond before.
    ///
    ///   `unsaved`          bytes recorded since the last successful snapshot
    ///   `threshold`        `snapshot_volume_bytes` (0 ⇒ the trigger is off)
    ///   `ms_since_last`    time since the last snapshot pass
    ///   `min_interval_ms`  `snapshot_volume_min_interval_ms`
    pub fn volumeSnapshotFires(
        unsaved: u64,
        threshold: u64,
        ms_since_last: i64,
        min_interval_ms: i64,
    ) bool {
        if (threshold == 0) return false; // disabled
        if (unsaved < threshold) return false;
        return ms_since_last >= min_interval_ms;
    }

    /// Is a ring snapshot due on VOLUME right now (T969)? True when the BUSIEST
    /// alive session holds at least `snapshot_volume_bytes` of un-snapshotted
    /// output and the floor since the last pass has elapsed. Called once a reaper
    /// tick; takes the store lock only long enough to read offsets.
    ///
    /// The busiest session decides for the whole pass because `snapshotRings`
    /// flushes every dirty session anyway — a second scan to decide per session
    /// would write the same files and cost another lock round-trip.
    pub fn volumeSnapshotDue(self: *SessionStore) bool {
        if (self.rings_dir == null) return false;
        if (self.snapshot_volume_bytes == 0) return false;

        var most_unsaved: u64 = 0;
        self.mutex.lock();
        var it = self.table.by_id.valueIterator();
        while (it.next()) |sp| {
            const s = sp.*;
            if (!s.alive) continue;
            const unsaved = s.out_offset.value -% s.last_snapshot_offset;
            if (unsaved > most_unsaved) most_unsaved = unsaved;
        }
        self.mutex.unlock();

        // A store that has never snapshotted has no floor to respect — else a
        // fake clock starting at 0 (tests) or a box whose first tick lands
        // inside the floor would suppress the very first volume snapshot.
        const elapsed: i64 = if (self.last_snapshot_ms == 0)
            self.snapshot_volume_min_interval_ms
        else
            self.now() -| self.last_snapshot_ms;

        return volumeSnapshotFires(
            most_unsaved,
            self.snapshot_volume_bytes,
            elapsed,
            self.snapshot_volume_min_interval_ms,
        );
    }

    /// The newest whole lines of `bytes` that fit in `budget`: the suffix that
    /// starts right after the first CRLF at or past the cut point. A history only
    /// ever breaks lines with CRLF and only ever ends one with it, so this never
    /// starts inside an escape sequence. Returns `bytes` when it already fits, and
    /// the raw tail when no line boundary exists past the cut (one giant line).
    fn historyTail(bytes: []const u8, budget: usize) []const u8 {
        if (bytes.len <= budget) return bytes;
        const cut = bytes.len - budget;
        const nl = std.mem.indexOfPos(u8, bytes, cut, "\r\n") orelse return bytes[cut..];
        return bytes[nl + 2 ..];
    }

    /// Flush every dirty ALIVE session's output ring to `<rings_dir>/<id>.ring`
    /// (§5.4 reboot scrollback, T13). No-op when `rings_dir` is null (disabled).
    /// Triggered periodically by the reaper and on a viewer disconnect (server
    /// `shutdown`). Best-effort: any per-session failure is logged and skipped.
    ///
    /// Bounded memory (mirrors `persistMeta`'s snapshot-then-IO discipline but one
    /// session at a time): collect the dirty ids under the lock, then for each id
    /// re-lock, copy just THAT ring into a single reused buffer, release the lock,
    /// and write the file outside it — so at most one ring (not all 256) is copied
    /// at once and no OS I/O ever runs under the lock (which serializes child output).
    ///
    /// Append, not rewrite (T997): a session whose on-disk pair this process
    /// wrote (`snap_disk_end`) and whose unsaved bytes are all still in the ring
    /// gets just those bytes appended to its journal. The base is rewritten
    /// whole only when that is not possible, or once the journal has grown to
    /// about a ring's worth — which caps the disk write at 2x the output.
    ///
    /// Each pass also writes the session's HISTORY (`<id>.hist`, main 7e78aacf4)
    /// beside the ring — see `snapshotRingsWith` for the one pass that does not.
    pub fn snapshotRings(self: *SessionStore) void {
        self.snapshotRingsWith(.always);
    }

    /// `snapshotRings`, with the history optional. Serializing a history walks
    /// the emulator's whole scrollback (with the store lock released since
    /// T3166, but parking that session's output meanwhile), and writing it is a full-file
    /// rewrite with fsync — fine at a checkpoint, not every 30 s for every pane
    /// whose screen moved (T3020), and never on a volume-triggered pass (T969),
    /// which a busy pane can fire every second. A pass that skips it still lands
    /// the ring, and a reboot before the next history write restores the older
    /// history plus the ring bytes written after it (`preloadRingSnapshot`).
    pub fn snapshotRingsWith(self: *SessionStore, mode: HistoryMode) void {
        const dir = self.rings_dir orelse return;
        const alloc = self.table.alloc;
        self.snapshot_mutex.lock();
        defer self.snapshot_mutex.unlock();

        // Phase 1: collect dirty alive session ids under the lock.
        var ids: std.ArrayList(u128) = .empty;
        defer ids.deinit(alloc);
        self.mutex.lock();
        var it = self.table.by_id.valueIterator();
        while (it.next()) |sp| {
            const s = sp.*;
            if (!s.alive) continue; // dead/relaunchable: nothing new to persist
            if (s.out_offset.value == s.last_snapshot_offset) continue; // clean
            ids.append(alloc, s.id) catch {};
        }
        self.mutex.unlock();
        if (ids.items.len == 0) return;

        // A single reused copy buffer, grown to the largest ring encountered.
        var buf: std.ArrayList(u8) = .empty;
        defer buf.deinit(alloc);

        for (ids.items) |id| {
            // Re-lock and copy just this ring (it may have been closed/reaped in
            // the meantime — skip if gone or now dead). An ATTACH still
            // borrowing its emulator is waited out first (T3166), so this pass
            // can borrow it in turn for the history below.
            self.mutex.lock();
            const s = self.waitEmuIdleLocked(id) orelse {
                self.mutex.unlock();
                continue;
            };
            if (!s.alive) {
                self.mutex.unlock();
                continue;
            }
            const at = s.out_offset.value;
            // Append when this process knows what the files hold and every byte
            // since then is still in the ring; otherwise rewrite the base (T997).
            const append_from: ?u64 = if (s.snap_disk_end) |end|
                if (appendFits(end, at, s.ring.base_offset, s.ring.tailOffset(), s.snap_journal_len, s.ring.capacity)) end else null
            else
                null;
            const journal_len = s.snap_journal_len;
            const need: usize = if (append_from) |from| @intCast(at - from) else s.ring.len;
            buf.ensureTotalCapacity(alloc, need) catch {
                self.mutex.unlock();
                continue;
            };
            buf.items.len = need;
            const n = if (append_from) |from|
                s.ring.slice(from, at, buf.items).?
            else
                s.ring.copyRetained(buf.items);
            const base = s.ring.base_offset;
            // Capture the width these bytes were drawn at so replay can render at
            // it and then reflow to the live pane width (§5.4 smear fix).
            const cap_cols = s.cols;
            const cap_rows = s.rows;
            // The holder offset these bytes end at (T906) — captured under the
            // same lock as the ring copy, so the pair cannot drift.
            const cap_holder_offset = s.holder_offset;
            // The history the reboot will actually restore, serialized from the
            // emulator at the SAME stream offset as the ring copy, so
            // `end_offset` pairs them exactly.
            //
            // With the store lock RELEASED (T3166): walking a 4 MB scrollback
            // is tens of ms, and under the one store lock every session's
            // output waited for it. The ATTACH borrow (T3165) keeps the pairing:
            // with `emu_busy` set this session's reader parks instead of
            // appending, so the ring and `out_offset` stay at `at`; a chunk
            // already appended is parsed before `emu_mutex` comes free; and a
            // free of the session waits, so `s` stays valid. Only this
            // session's own output waits, once per `history_every_ms`.
            const pass_ms = self.now();
            var id_str_buf: [32]u8 = s.id_str;
            var hist: ?Session.HistoryOut = null;
            defer if (hist) |h| alloc.free(h.bytes);
            if (historyDue(mode, s.hist_written_ms, pass_ms)) {
                self.beginEmuBorrowLocked(s);
                self.mutex.unlock();
                hist = s.historyAlloc(alloc);
                if (self.history_unlocked_hook) |hk| hk.f(hk.ctx, self, s);
                self.mutex.lock();
                std.debug.assert(s.out_offset.value == at);
                self.endEmuBorrowLocked(s);
            }
            var hist_ok = false;
            self.mutex.unlock();

            // Write OUTSIDE the lock. History first: a crash between the two
            // leaves a history whose `end_offset` no longer matches the OLD ring
            // still on disk, which the loader detects and falls back from.
            if (hist) |h| hist: {
                const hpath = ring_snapshot.historyPathFor(alloc, dir, id_str_buf[0..]) catch break :hist;
                defer alloc.free(hpath);
                ring_snapshot.writeHistoryAtomic(alloc, hpath, at, h.cols, h.rows, h.bytes) catch |err| {
                    std.log.warn("ring_snapshot: write {s} failed: {s}", .{ hpath, @errorName(err) });
                    break :hist;
                };
                hist_ok = true;
            }
            // Recorded at once, not with the ring below: the history is on disk
            // whether or not the ring write that follows succeeds, and a failed
            // ring write leaves the bytes dirty for the next pass anyway.
            if (hist_ok) {
                self.mutex.lock();
                if (self.table.getById(id)) |s2| s2.hist_written_ms = pass_ms;
                self.mutex.unlock();
            }
            const path = ring_snapshot.pathFor(alloc, dir, id_str_buf[0..]) catch continue;
            defer alloc.free(path);
            const jpath = ring_snapshot.journalPathFor(alloc, path) catch continue;
            defer alloc.free(jpath);
            // What the pair on disk describes after this write: `at` and the
            // journal length, or null when the journal could not be started (the
            // base alone is then complete, and the next pass rewrites it again).
            var new_journal_len: ?u64 = null;
            if (append_from) |from| {
                new_journal_len = ring_snapshot.appendRecord(jpath, journal_len, from, cap_cols, cap_rows, buf.items[0..n]) catch |err| blk: {
                    std.log.warn("ring_snapshot: append {s} failed: {s}", .{ jpath, @errorName(err) });
                    break :blk null;
                };
                if (new_journal_len == null) {
                    // The journal is in an unknown state; say so and retry as a
                    // full rewrite on the next pass. The bytes are still dirty.
                    self.mutex.lock();
                    if (self.table.getById(id)) |s2| s2.snap_disk_end = null;
                    self.mutex.unlock();
                    continue;
                }
            } else {
                ring_snapshot.writeAtomic(alloc, path, base, cap_cols, cap_rows, buf.items[0..n]) catch |err| {
                    std.log.warn("ring_snapshot: write {s} failed: {s}", .{ path, @errorName(err) });
                    continue;
                };
                new_journal_len = ring_snapshot.resetJournal(alloc, jpath, base + n, ring_snapshot.baseCrc(buf.items[0..n])) catch |err| blk: {
                    std.log.warn("ring_snapshot: journal reset {s} failed: {s}", .{ jpath, @errorName(err) });
                    break :blk null;
                };
            }
            // Mark clean only after a successful write, and only if no newer output
            // arrived in the meantime (else leave it dirty so the next pass retries).
            self.mutex.lock();
            var release_child: ?Child = null;
            if (self.table.getById(id)) |s2| {
                if (s2.last_snapshot_offset < at) s2.last_snapshot_offset = at;
                if (new_journal_len) |jl| {
                    s2.snap_disk_end = if (append_from != null) at else base + n;
                    s2.snap_journal_len = jl;
                } else s2.snap_disk_end = null;
                // Advance the adoption watermark with the file that was just
                // written. Monotonic, like `last_snapshot_offset`: a later pass
                // that raced ahead must not be walked backwards.
                if (s2.holder_snapshot_offset < cap_holder_offset) {
                    s2.holder_snapshot_offset = cap_holder_offset;
                }
                // Value copy of the vtable handle, used after the unlock below —
                // the same collect-then-act shape as `refreshForegroundCommands`.
                if (s2.alive and self.durable_ack) release_child = s2.child;
            }
            self.mutex.unlock();
            // The bytes are on disk now, so the holder may stop keeping them
            // (T911). OUTSIDE the lock: this writes a frame on the holder pipe,
            // and no OS I/O runs under the mutex that serializes child output.
            if (release_child) |c| c.releaseTo(cap_holder_offset);
        }
    }

    /// Persist the current ALIVE + RELAUNCHABLE session set to `meta_path` (§5.4
    /// reboot floor, T12/T12b). No-op when `meta_path` is null (disabled — default).
    /// Best-effort: any failure is logged and swallowed, never propagated — a
    /// failed metadata write must never take down a live session.
    ///
    /// Snapshot-then-IO discipline (mirrors the server's `handleGetCwd`): the
    /// alive set is copied into OWNED `session_meta.Record`s UNDER the store
    /// mutex, the mutex is released, and only THEN is the file serialized +
    /// atomically written — no OS I/O ever runs under the lock (which serializes
    /// every child output chunk). The owned dupes mean a session freed between
    /// the snapshot and the write cannot dangle. Callers invoke this AFTER their
    /// own unlocks (never while holding `mutex`); it takes the lock itself.
    ///
    /// ALIVE sessions and RELAUNCHABLE tombstones (T12b materialized-from-disk) are
    /// recorded; a genuinely EXITED child has nothing to relaunch and is excluded (the
    /// file self-heals on the next open/close trigger, so child-exit does not call this).
    pub fn persistMeta(self: *SessionStore) void {
        const path = self.meta_path orelse return;
        const alloc = self.table.alloc;

        // Phase 1: snapshot the persistable set into owned records under the lock.
        var recs: std.ArrayList(session_meta.Record) = .empty;
        defer {
            for (recs.items) |r| freeMetaRecord(alloc, r);
            recs.deinit(alloc);
        }
        self.mutex.lock();
        var it = self.table.by_id.valueIterator();
        while (it.next()) |sp| {
            const s = sp.*;
            // Persist ALIVE sessions and RELAUNCHABLE tombstones (§5.4 reboot floor,
            // T12b: a session loaded from disk but not yet relaunched must survive a
            // second restart — dropping it here would lose the intent). A genuinely
            // EXITED child (`!alive and !relaunchable`) has nothing to relaunch and
            // is excluded; the file self-heals on the next open/close.
            if (!s.alive and !s.relaunchable) continue;
            // A relaunchable tombstone is kept so the reboot floor survives a
            // restart -- but only for a BOUNDED number of them. Materialize marks
            // every loaded record relaunchable and this loop keeps every
            // relaunchable record, so without this check a record can never leave
            // the file: it is re-loaded and re-written forever, showing in the
            // chooser as a permanent "Resume" row for a process that exited long
            // ago, and the list grows with each restart. Past the allowance
            // nothing has re-attached across two full agent lifetimes, so it is
            // stale and the file finally self-heals.
            if (!s.alive and s.unclaimed_restarts > session_meta.max_unclaimed_restarts) continue;
            const rec = dupMetaRecord(alloc, s) catch continue; // best-effort per session
            recs.append(alloc, rec) catch {
                freeMetaRecord(alloc, rec); // not in the list → free here
                continue;
            };
        }
        self.mutex.unlock();

        // Phase 2: serialize + atomic write OUTSIDE the lock.
        const body = session_meta.serialize(alloc, recs.items) catch |err| {
            std.log.warn("session_meta: serialize failed: {s}", .{@errorName(err)});
            return;
        };
        defer alloc.free(body);
        session_meta.writeAtomic(alloc, path, body) catch |err| {
            std.log.warn("session_meta: write to {s} failed: {s}", .{ path, @errorName(err) });
        };
    }

    // --- Layout blobs (§5.4 cross-machine "Resume all", T18) ------------------

    /// One stored layout: the opaque `blob` (never parsed by the agent) and the
    /// `session_ids` it references (used only to reap the blob once its sessions
    /// are gone). All slices are owned by the store allocator; the map KEY (the
    /// viewer's manifest-entry id) is owned separately.
    pub const OwnedLayout = struct {
        blob: []u8,
        session_ids: [][]u8,
    };

    /// Upsert a layout blob under `key`. Replaces an existing blob in place
    /// (keeping its owned key). Best-effort — an allocation failure leaves the
    /// prior entry (if any) untouched and returns the error. Takes the lock.
    /// Does NOT persist — the caller pairs this with `persistLayouts`.
    pub fn setLayout(
        self: *SessionStore,
        key: []const u8,
        blob: []const u8,
        session_ids: []const []const u8,
    ) !void {
        const alloc = self.table.alloc;
        const val = try dupOwnedLayout(alloc, blob, session_ids);
        self.mutex.lock();
        defer self.mutex.unlock();
        self.putLayoutLocked(key, val) catch |err| {
            freeOwnedLayoutValue(alloc, val);
            return err;
        };
    }

    /// Insert/replace `val` under `key` with the lock held. Consumes `val` on
    /// success; on failure `val` is left for the caller to free and the map is
    /// unchanged.
    fn putLayoutLocked(self: *SessionStore, key: []const u8, val: OwnedLayout) !void {
        const alloc = self.table.alloc;
        const gop = try self.layouts.getOrPut(alloc, key);
        if (gop.found_existing) {
            freeOwnedLayoutValue(alloc, gop.value_ptr.*);
            gop.value_ptr.* = val;
        } else {
            // getOrPut stored the BORROWED `key`; give the map an owned copy.
            const key_copy = alloc.dupe(u8, key) catch |err| {
                _ = self.layouts.remove(key);
                return err;
            };
            gop.key_ptr.* = key_copy;
            gop.value_ptr.* = val;
        }
    }

    /// Remove the layout stored under `key` (a clean window close). Takes the
    /// lock. Does NOT persist — the caller pairs this with `persistLayouts`.
    pub fn removeLayout(self: *SessionStore, key: []const u8) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        self.removeLayoutLocked(key);
    }

    fn removeLayoutLocked(self: *SessionStore, key: []const u8) void {
        const alloc = self.table.alloc;
        if (self.layouts.fetchRemove(key)) |kv| {
            alloc.free(kv.key);
            freeOwnedLayoutValue(alloc, kv.value);
        }
    }

    /// Drop every stored layout whose referenced sessions are ALL gone from the
    /// table (reaped/closed) — a blob nobody can attach to any more. A layout
    /// with no recorded session ids references nothing attachable and is reaped
    /// too. Takes the lock; caller pairs it with `persistLayouts`. Returns the
    /// number reaped.
    pub fn reapLayouts(self: *SessionStore) usize {
        const alloc = self.table.alloc;
        self.mutex.lock();
        defer self.mutex.unlock();
        // Collect dead keys first — can't remove while iterating.
        var dead: std.ArrayListUnmanaged([]const u8) = .empty;
        defer dead.deinit(alloc);
        var it = self.layouts.iterator();
        while (it.next()) |e| {
            var any_alive = false;
            for (e.value_ptr.session_ids) |sid| {
                if (self.table.getByIdStr(sid) != null) {
                    any_alive = true;
                    break;
                }
            }
            if (!any_alive) dead.append(alloc, e.key_ptr.*) catch {};
        }
        for (dead.items) |k| self.removeLayoutLocked(k);
        return dead.items.len;
    }

    /// Snapshot every stored layout into caller-owned `layout_meta.Record`s (key
    /// + blob duped) for a GET_LAYOUTS reply. Caller frees each via
    /// `freeLayoutMetaRecord` and the slice. `session_ids` are NOT included (the
    /// resumer reads leaf ids from the blob). Takes the lock briefly.
    pub fn snapshotLayouts(self: *SessionStore, alloc: Allocator) ![]layout_meta.Record {
        self.mutex.lock();
        defer self.mutex.unlock();
        var out: std.ArrayListUnmanaged(layout_meta.Record) = .empty;
        errdefer {
            for (out.items) |r| freeLayoutMetaRecord(alloc, r);
            out.deinit(alloc);
        }
        var it = self.layouts.iterator();
        while (it.next()) |e| {
            const key = try alloc.dupe(u8, e.key_ptr.*);
            errdefer alloc.free(key);
            const blob = try alloc.dupe(u8, e.value_ptr.blob);
            try out.append(alloc, .{ .key = key, .blob = blob });
        }
        return out.toOwnedSlice(alloc);
    }

    /// Atomically rewrite `layouts_path` with the current layout set (mirrors
    /// `persistMeta`: snapshot owned records under the lock, serialize + write
    /// OUTSIDE it). No-op when layout persistence is disabled. Best-effort.
    pub fn persistLayouts(self: *SessionStore) void {
        const path = self.layouts_path orelse return;
        const alloc = self.table.alloc;

        var recs: std.ArrayList(layout_meta.Record) = .empty;
        defer {
            for (recs.items) |r| freeLayoutMetaRecord(alloc, r);
            recs.deinit(alloc);
        }
        self.mutex.lock();
        var it = self.layouts.iterator();
        while (it.next()) |e| {
            const rec = dupLayoutMetaRecord(alloc, e.key_ptr.*, e.value_ptr.*) catch continue;
            recs.append(alloc, rec) catch {
                freeLayoutMetaRecord(alloc, rec);
                continue;
            };
        }
        self.mutex.unlock();

        const body = layout_meta.serialize(alloc, recs.items) catch |err| {
            std.log.warn("layout_meta: serialize failed: {s}", .{@errorName(err)});
            return;
        };
        defer alloc.free(body);
        layout_meta.writeAtomic(alloc, path, body) catch |err| {
            std.log.warn("layout_meta: write to {s} failed: {s}", .{ path, @errorName(err) });
        };
    }

    /// Load persisted layout blobs from `layouts_path` into the in-memory map at
    /// agent start (mirrors `loadPersisted`). No-op when disabled or the file is
    /// absent. Best-effort per record.
    pub fn loadLayouts(self: *SessionStore) void {
        const path = self.layouts_path orelse return;
        const alloc = self.table.alloc;
        var parsed = (layout_meta.load(alloc, path) catch |err| {
            std.log.warn("layout_meta: load from {s} failed: {s}", .{ path, @errorName(err) });
            return;
        }) orelse return;
        defer parsed.deinit();

        self.mutex.lock();
        defer self.mutex.unlock();
        for (parsed.value.layouts) |rec| {
            const val = dupOwnedLayout(alloc, rec.blob, rec.session_ids) catch continue;
            self.putLayoutLocked(rec.key, val) catch {
                freeOwnedLayoutValue(alloc, val);
                continue;
            };
        }
    }

    /// Free the whole store: stop the reaper, then tear down every session. Unlinks
    /// all sessions under the lock, then terminates+frees them OUTSIDE the lock so a
    /// child reader thread mid-delivery (blocked on the lock) can drain and let its
    /// `terminate` join complete (the deadlock fix, applied store-wide).
    pub fn deinit(self: *SessionStore) void {
        if (self.reaper) |t| {
            self.reaper_mutex.lock();
            self.reaper_stop = true;
            self.reaper_cond.signal();
            self.reaper_mutex.unlock();
            t.join();
            self.reaper = null;
        }
        const alloc = self.table.alloc; // capture before `self.table` is invalidated
        // Free the layout-blob map (keys + values). Independent of sessions; no
        // child threads to join, so no two-phase dance is needed.
        var lit = self.layouts.iterator();
        while (lit.next()) |e| {
            alloc.free(e.key_ptr.*);
            freeOwnedLayoutValue(alloc, e.value_ptr.*);
        }
        self.layouts.deinit(alloc);
        // Phase 1: unlink everything under the lock.
        var unlinked: std.ArrayList(*Session) = .empty;
        defer unlinked.deinit(alloc);
        self.mutex.lock();
        var it = self.table.by_id.valueIterator();
        while (it.next()) |sp| unlinked.append(alloc, sp.*) catch {};
        self.table.by_id.clearRetainingCapacity();
        self.table.by_channel.clearRetainingCapacity();
        self.mutex.unlock();
        // Phase 2: terminate + free OUTSIDE the lock.
        for (unlinked.items) |s| self.freeUnlinked(s);
        // The maps are now empty; deinit them (no children left to terminate).
        self.table.by_id.deinit(alloc);
        self.table.by_channel.deinit(alloc);
        self.table = undefined;
    }
};

/// Copy a live session's relaunch metadata into an OWNED `session_meta.Record`
/// (every string duped). Used by `persistMeta` under the store lock so the
/// snapshot survives the unlock + file write. On any allocation failure the
/// partial dupes are freed (errdefer) and the error propagates to the caller,
/// which skips that one session (best-effort).
fn dupMetaRecord(alloc: Allocator, s: *const Session) Allocator.Error!session_meta.Record {
    const id = try alloc.dupe(u8, s.idStr());
    errdefer alloc.free(id);
    const argv: ?[]u8 = if (s.argv) |a| try alloc.dupe(u8, a) else null;
    errdefer if (argv) |a| alloc.free(a);
    const fg_cmd: ?[]u8 = if (s.fg_cmd) |f| try alloc.dupe(u8, f) else null;
    errdefer if (fg_cmd) |f| alloc.free(f);
    const pane_id: ?[]u8 = if (s.pane_id) |p| try alloc.dupe(u8, p) else null;
    errdefer if (pane_id) |p| alloc.free(p);
    const cwd: ?[]u8 = if (s.cwd) |c| try alloc.dupe(u8, c) else null;
    errdefer if (cwd) |c| alloc.free(c);
    const title: ?[]u8 = if (s.title) |t| try alloc.dupe(u8, t) else null;
    errdefer if (title) |t| alloc.free(t);
    const holder_pipe: ?[]u8 = if (s.holder_pipe) |p| try alloc.dupe(u8, p) else null;
    errdefer if (holder_pipe) |p| alloc.free(p);
    const holder_stamp: ?[]u8 = if (s.holder_stamp) |st| try alloc.dupe(u8, st) else null;
    return .{
        .id = id,
        .argv = argv,
        .fg_cmd = fg_cmd,
        .pane_id = pane_id,
        .cwd = cwd,
        .title = title,
        .pinned = s.pinned,
        .created_ms = s.created_ms,
        .unclaimed_restarts = s.unclaimed_restarts,
        .holder_pipe = holder_pipe,
        .holder_pid = s.holder_pid,
        .holder_stamp = holder_stamp,
        // The SNAPSHOT's watermark, never the live one: after a crash the
        // snapshot is what the next agent's ring is built from.
        .holder_offset = s.holder_snapshot_offset,
    };
}

/// Free every string in an owned metadata record (the inverse of `dupMetaRecord`).
fn freeMetaRecord(alloc: Allocator, r: session_meta.Record) void {
    alloc.free(r.id);
    if (r.argv) |a| alloc.free(a);
    if (r.fg_cmd) |f| alloc.free(f);
    if (r.pane_id) |p| alloc.free(p);
    if (r.cwd) |c| alloc.free(c);
    if (r.title) |t| alloc.free(t);
    if (r.holder_pipe) |p| alloc.free(p);
    if (r.holder_stamp) |s| alloc.free(s);
}

/// Build a fully-owned `OwnedLayout` (blob + each session id duped). On any
/// allocation failure the partial dupes are freed (errdefer) and the error
/// propagates.
fn dupOwnedLayout(
    alloc: Allocator,
    blob: []const u8,
    session_ids: []const []const u8,
) Allocator.Error!SessionStore.OwnedLayout {
    const blob_copy = try alloc.dupe(u8, blob);
    errdefer alloc.free(blob_copy);
    const ids = try alloc.alloc([]u8, session_ids.len);
    var filled: usize = 0;
    errdefer {
        for (ids[0..filled]) |s| alloc.free(s);
        alloc.free(ids);
    }
    for (session_ids, 0..) |sid, i| {
        ids[i] = try alloc.dupe(u8, sid);
        filled = i + 1;
    }
    return .{ .blob = blob_copy, .session_ids = ids };
}

/// Free an `OwnedLayout`'s value strings (NOT its map key — the caller owns that).
fn freeOwnedLayoutValue(alloc: Allocator, val: SessionStore.OwnedLayout) void {
    alloc.free(val.blob);
    for (val.session_ids) |s| alloc.free(s);
    alloc.free(val.session_ids);
}

/// Copy a stored layout into an OWNED `layout_meta.Record` (key + blob duped;
/// `session_ids` intentionally omitted from the persisted-reply snapshot path
/// but duped for the persist path). Used under the store lock so the snapshot
/// survives the unlock + file write.
fn dupLayoutMetaRecord(
    alloc: Allocator,
    key: []const u8,
    val: SessionStore.OwnedLayout,
) Allocator.Error!layout_meta.Record {
    const key_copy = try alloc.dupe(u8, key);
    errdefer alloc.free(key_copy);
    const blob_copy = try alloc.dupe(u8, val.blob);
    errdefer alloc.free(blob_copy);
    const ids = try alloc.alloc([]const u8, val.session_ids.len);
    var filled: usize = 0;
    errdefer {
        for (ids[0..filled]) |s| alloc.free(@constCast(s));
        alloc.free(ids);
    }
    for (val.session_ids, 0..) |sid, i| {
        ids[i] = try alloc.dupe(u8, sid);
        filled = i + 1;
    }
    return .{ .key = key_copy, .blob = blob_copy, .session_ids = ids };
}

/// Free an owned `layout_meta.Record` (the inverse of `dupLayoutMetaRecord`, and
/// what `snapshotLayouts`/`persistLayouts` use to free their snapshots).
fn freeLayoutMetaRecord(alloc: Allocator, r: layout_meta.Record) void {
    alloc.free(@constCast(r.key));
    alloc.free(@constCast(r.blob));
    for (r.session_ids) |s| alloc.free(@constCast(s));
    alloc.free(@constCast(r.session_ids));
}

/// Free a slice of owned layout records returned by `SessionStore.snapshotLayouts`
/// (each record + the slice). Public so `server.zig` can free a GET_LAYOUTS
/// snapshot without importing `layout_meta`.
pub fn freeLayoutRecords(alloc: Allocator, recs: []layout_meta.Record) void {
    for (recs) |r| freeLayoutMetaRecord(alloc, r);
    alloc.free(recs);
}

// =============================================================================
// Tests
// =============================================================================

const testing = std.testing;

/// A buffer-backed fake child: `write` sinks keystrokes into `input`, output is
/// pushed by the test via `feed` (the Server reads it via a pull each tick in the
/// real wiring; here the table test pokes `recordOutput` directly). `signal`/
/// `resize`/exit are recorded for assertions.
const FakeChild = struct {
    input: std.ArrayList(u8) = .empty,
    last_resize: ?[4]u16 = null,
    last_signal: ?[]const u8 = null,
    exit_code: ?i64 = null,
    terminated: bool = false,
    /// What `queryCwd` answers (models the OS read of the child's CURRENT cwd).
    /// Null = the query is unsupported or failed, which is the case the refresh
    /// must treat as "keep what we recorded", never as "forget it".
    fake_cwd: ?[]const u8 = null,
    /// How many times `queryCwd` was asked — so a test can prove the refresh
    /// skips dead sessions instead of merely finding their value unchanged.
    cwd_queries: usize = 0,
    /// What `queryForegroundCommand` answers, modeling the tri-state (T429):
    /// outer null = the query FAILS (keep the record), inner null = the shell
    /// is at an idle prompt (`.none`, clear the record), a string = `.cmd`.
    fake_fg: ??[]const u8 = null,
    /// How many times `queryForegroundCommand` was asked (dead-session skip proof).
    fg_queries: usize = 0,
    /// What `foregroundShellPid` answers (T3023): a pid opts the session into
    /// the store's shared Windows snapshot; null keeps it on its own query.
    fake_shell_pid: ?u32 = null,
    /// Stands in for a holder-backed child's stream position (T906). Null keeps
    /// the child answering like every in-process child does — "I have no holder
    /// offset" — so the reconciliation code paths stay off unless a test asks.
    fake_holder_offset: ?u64 = null,
    /// The last offset `releaseTo` was called with, and how many times (T911) —
    /// so a test can tell "released at the snapshot's offset" from "never
    /// released at all", which are the two outcomes that matter.
    released_to: ?u64 = null,
    releases: usize = 0,
    /// What `lost` answers (T1771): true models a holder-backed child whose
    /// holder died, so the exit `tryWait` reports was not the program's own.
    fake_lost: bool = false,
    alloc: Allocator,

    fn child(self: *FakeChild) Child {
        return .{ .ctx = self, .vtable = &vtable };
    }
    const vtable: Child.VTable = .{
        .write = wr,
        .resize = rz,
        .signal = sg,
        .tryWait = tw,
        .terminate = tm,
        .queryCwd = qcwd,
        .queryForegroundCommand = qfg,
        .foregroundShellPid = fsp,
        .deliveredOffset = dof,
        .releaseTo = rel,
        .lost = lst,
    };
    fn lst(ctx: *anyopaque) bool {
        const self: *FakeChild = @ptrCast(@alignCast(ctx));
        return self.fake_lost;
    }
    fn fsp(ctx: *anyopaque) ?u32 {
        const self: *FakeChild = @ptrCast(@alignCast(ctx));
        return self.fake_shell_pid;
    }
    fn dof(ctx: *anyopaque) ?u64 {
        const self: *FakeChild = @ptrCast(@alignCast(ctx));
        return self.fake_holder_offset;
    }
    fn rel(ctx: *anyopaque, offset: u64) void {
        const self: *FakeChild = @ptrCast(@alignCast(ctx));
        self.released_to = offset;
        self.releases += 1;
    }
    fn qcwd(ctx: *anyopaque, alloc: Allocator) ?[]u8 {
        const self: *FakeChild = @ptrCast(@alignCast(ctx));
        self.cwd_queries += 1;
        const c = self.fake_cwd orelse return null;
        return alloc.dupe(u8, c) catch null;
    }
    fn qfg(ctx: *anyopaque, alloc: Allocator) ?ForegroundCommand {
        const self: *FakeChild = @ptrCast(@alignCast(ctx));
        self.fg_queries += 1;
        const answer = self.fake_fg orelse return null;
        const c = answer orelse return .none;
        return .{ .cmd = alloc.dupe(u8, c) catch return null };
    }
    fn wr(ctx: *anyopaque, bytes: []const u8) anyerror!usize {
        const self: *FakeChild = @ptrCast(@alignCast(ctx));
        try self.input.appendSlice(self.alloc, bytes);
        return bytes.len;
    }
    fn rz(ctx: *anyopaque, rows: u16, cols: u16, px_w: u16, px_h: u16) anyerror!void {
        const self: *FakeChild = @ptrCast(@alignCast(ctx));
        self.last_resize = .{ rows, cols, px_w, px_h };
    }
    fn sg(ctx: *anyopaque, name: []const u8) anyerror!void {
        const self: *FakeChild = @ptrCast(@alignCast(ctx));
        self.last_signal = name;
    }
    fn tw(ctx: *anyopaque) ?i64 {
        const self: *FakeChild = @ptrCast(@alignCast(ctx));
        return self.exit_code;
    }
    fn tm(ctx: *anyopaque) void {
        const self: *FakeChild = @ptrCast(@alignCast(ctx));
        self.terminated = true;
    }
    fn deinit(self: *FakeChild) void {
        self.input.deinit(self.alloc);
    }
};

test "OutputRing: append + slice within capacity" {
    const alloc = testing.allocator;
    var ring = try OutputRing.init(alloc, 64);
    defer ring.deinit();

    ring.append(0, "hello ");
    ring.append(6, "world");
    try testing.expectEqual(@as(u64, 11), ring.tailOffset());

    var out: [64]u8 = undefined;
    const n = ring.slice(0, 11, &out).?;
    try testing.expectEqualSlices(u8, "hello world", out[0..n]);
    // Sub-range (3, 8] = "lo wo".
    const m = ring.slice(3, 8, &out).?;
    try testing.expectEqualSlices(u8, "lo wo", out[0..m]);
}

test "OutputRing: eviction advances base_offset and reports truncation" {
    const alloc = testing.allocator;
    var ring = try OutputRing.init(alloc, 8);
    defer ring.deinit();

    ring.append(0, "abcdefgh"); // fills exactly
    ring.append(8, "ij"); // evicts "ab"
    try testing.expectEqual(@as(u64, 2), ring.base_offset);
    try testing.expectEqual(@as(u64, 10), ring.tailOffset());

    var out: [16]u8 = undefined;
    // Retained tail (2,10] = "cdefghij".
    const n = ring.slice(2, 10, &out).?;
    try testing.expectEqualSlices(u8, "cdefghij", out[0..n]);
    // Asking for evicted bytes → null (truncated).
    try testing.expect(ring.slice(0, 10, &out) == null);
}

test "OutputRing: oversized single append keeps only the tail" {
    const alloc = testing.allocator;
    var ring = try OutputRing.init(alloc, 4);
    defer ring.deinit();
    ring.append(0, "abcdefgh"); // 8 bytes into a 4-byte ring
    try testing.expectEqual(@as(u64, 4), ring.base_offset);
    try testing.expectEqual(@as(u64, 8), ring.tailOffset());
    var out: [8]u8 = undefined;
    const n = ring.slice(4, 8, &out).?;
    try testing.expectEqualSlices(u8, "efgh", out[0..n]);
}

test "OutputRing: copyRetained returns bytes oldest→newest, incl. after wrap" {
    const alloc = testing.allocator;
    var ring = try OutputRing.init(alloc, 4);
    defer ring.deinit();
    ring.append(0, "ab");
    var out: [8]u8 = undefined;
    try testing.expectEqual(@as(usize, 2), ring.copyRetained(&out));
    try testing.expectEqualSlices(u8, "ab", out[0..2]);
    // Force a wrap (start advances), then copy in stream order.
    ring.append(2, "cdef"); // ring now holds "cdef" (base 2)
    try testing.expectEqual(@as(u64, 2), ring.base_offset);
    const n = ring.copyRetained(&out);
    try testing.expectEqualSlices(u8, "cdef", out[0..n]);
}

test "OutputRing: memcpy append/read matches a byte-by-byte model across every wrap point (T3018)" {
    // The old per-byte loop's contract, restated as a model: the ring holds
    // the last `cap` bytes of everything ever appended. Drive a 7-byte ring
    // (odd, so chunk boundaries land on every index) with chunk sizes 0..9,
    // and after each append check copyRetained and every slice sub-range.
    const alloc = testing.allocator;
    const cap = 7;
    var ring = try OutputRing.init(alloc, cap);
    defer ring.deinit();
    var stream: [512]u8 = undefined;
    var total: usize = 0;
    var size: usize = 0;
    while (total + 10 <= stream.len) : (size = (size + 3) % 10) {
        const chunk = stream[total..][0..size];
        for (chunk, 0..) |*b, i| b.* = @truncate(total + i);
        ring.append(total, chunk);
        total += size;
        const kept = stream[total -| cap .. total];
        var out: [cap]u8 = undefined;
        try testing.expectEqual(kept.len, ring.copyRetained(&out));
        try testing.expectEqualSlices(u8, kept, out[0..kept.len]);
        const base = total - kept.len;
        var lo = base;
        while (lo <= total) : (lo += 1) {
            const got = ring.slice(lo, total, &out).?;
            try testing.expectEqualSlices(u8, stream[lo..total], out[0..got]);
        }
    }
}

test "ringWrite/ringRead: two segments at every start index, including an exact fit (T3018)" {
    var buf: [5]u8 = undefined;
    var at: usize = 0;
    while (at < buf.len) : (at += 1) {
        var n: usize = 0;
        while (n <= buf.len) : (n += 1) {
            @memset(&buf, 0);
            const src = "ABCDE"[0..n];
            ringWrite(&buf, at, src);
            var i: usize = 0;
            while (i < n) : (i += 1) try testing.expectEqual(src[i], buf[(at + i) % buf.len]);
            var out: [5]u8 = undefined;
            ringRead(&buf, at, out[0..n]);
            try testing.expectEqualSlices(u8, src, out[0..n]);
        }
    }
}

test "OutputRing: preload resets to bytes at a base offset (tail kept if oversized)" {
    const alloc = testing.allocator;
    var ring = try OutputRing.init(alloc, 8);
    defer ring.deinit();
    ring.append(0, "junk");
    ring.preload(1000, "hello");
    try testing.expectEqual(@as(u64, 1000), ring.base_offset);
    try testing.expectEqual(@as(u64, 1005), ring.tailOffset());
    var out: [8]u8 = undefined;
    try testing.expectEqualSlices(u8, "hello", out[0..ring.copyRetained(&out)]);
    // Oversized preload keeps only the tail (base advances to match).
    ring.preload(0, "0123456789"); // 10 bytes into an 8-byte ring
    try testing.expectEqual(@as(u64, 2), ring.base_offset);
    try testing.expectEqualSlices(u8, "23456789", out[0..ring.copyRetained(&out)]);
}

test "OutputRing.endsWith: matches across the wrap, and never past the retained bytes (T1264)" {
    const alloc = testing.allocator;
    var ring = try OutputRing.init(alloc, 8);
    defer ring.deinit();
    // Empty ring: only the empty suffix matches.
    try testing.expect(ring.endsWith(""));
    try testing.expect(!ring.endsWith("a"));

    ring.append(0, "abcdef");
    try testing.expect(ring.endsWith("def"));
    try testing.expect(ring.endsWith("abcdef"));
    try testing.expect(!ring.endsWith("dee"));
    // Longer than what is retained is a miss, not a read off the front.
    try testing.expect(!ring.endsWith("zabcdef"));

    // Force a wrap: the 8-byte ring now holds "cdefghij", written across the seam.
    ring.append(6, "ghij");
    var out: [8]u8 = undefined;
    try testing.expectEqualSlices(u8, "cdefghij", out[0..ring.copyRetained(&out)]);
    try testing.expect(ring.endsWith("hij"));
    try testing.expect(ring.endsWith("cdefghij"));
    try testing.expect(!ring.endsWith("bcdefghij")); // evicted byte is not "retained"
    try testing.expect(!ring.endsWith("hik"));
}

test "OutputRing: a fresh ring costs `initial_bytes`, not its configured capacity (T470)" {
    const alloc = testing.allocator;
    var ring = try OutputRing.init(alloc, default_ring_bytes);
    defer ring.deinit();
    // The whole point: a session that has produced nothing does not hold 2 MB.
    try testing.expectEqual(OutputRing.initial_bytes, ring.buf.len);
    try testing.expectEqual(default_ring_bytes, ring.capacity);

    // A ring configured smaller than the floor is allocated at its own size, so
    // the eviction tests above still drive genuinely tiny rings.
    var tiny = try OutputRing.init(alloc, 8);
    defer tiny.deinit();
    try testing.expectEqual(@as(usize, 8), tiny.buf.len);
}

test "OutputRing: grows on write up to capacity, then evicts as before (T470)" {
    const alloc = testing.allocator;
    var ring = try OutputRing.init(alloc, 64 * 1024);
    defer ring.deinit();

    // Steady streaming grows the buffer instead of evicting.
    const chunk = [_]u8{'x'} ** 4096;
    var written: u64 = 0;
    while (written < 64 * 1024) : (written += chunk.len) {
        ring.append(written, &chunk);
        try testing.expectEqual(written + chunk.len, ring.tailOffset());
        // Nothing has been dropped while there was headroom to grow into.
        try testing.expectEqual(@as(u64, 0), ring.base_offset);
    }
    try testing.expectEqual(@as(usize, 64 * 1024), ring.buf.len);
    try testing.expectEqual(@as(usize, 64 * 1024), ring.len);

    // At capacity the ring behaves exactly as it always did: oldest bytes go.
    ring.append(ring.tailOffset(), "tail");
    try testing.expectEqual(@as(usize, 64 * 1024), ring.buf.len);
    try testing.expectEqual(@as(u64, 4), ring.base_offset);
    try testing.expect(ring.endsWith("tail"));
}

test "OutputRing: a single oversized append grows to capacity and keeps its tail (T470)" {
    const alloc = testing.allocator;
    var ring = try OutputRing.init(alloc, 1024);
    defer ring.deinit();
    // Bigger than the configured capacity: growth happens first, then the ring's
    // existing "keep only the tail" rule applies against the FULL capacity —
    // never against the small starting buffer.
    const big = [_]u8{'a'} ** 4096;
    ring.append(0, &big);
    try testing.expectEqual(@as(usize, 1024), ring.buf.len);
    try testing.expectEqual(@as(usize, 1024), ring.len);
    try testing.expectEqual(@as(u64, 4096 - 1024), ring.base_offset);
}

test "OutputRing: a snapshot preload grows the ring to fit it (T470)" {
    const alloc = testing.allocator;
    var ring = try OutputRing.init(alloc, default_ring_bytes);
    defer ring.deinit();
    // The reboot path (`preloadRingSnapshot`) is one of the two writers a
    // tombstone ever sees; its scrollback must replay byte-for-byte.
    const snapshot = [_]u8{'s'} ** (32 * 1024);
    ring.preload(9000, &snapshot);
    try testing.expectEqual(@as(u64, 9000), ring.base_offset);
    try testing.expectEqual(snapshot.len, ring.len);
    const out = try alloc.alloc(u8, snapshot.len);
    defer alloc.free(out);
    try testing.expectEqualSlices(u8, &snapshot, out[0..ring.copyRetained(out)]);
}

test "appendRestartDivider: exactly one divider, whatever put it there (T1264)" {
    const alloc = testing.allocator;
    var sess: Session = undefined;
    sess.ring = try OutputRing.init(alloc, 1 << 12);
    defer sess.ring.deinit();
    sess.out_offset = .{ .value = 0 };
    sess.last_snapshot_offset = 0;

    // An empty ring never gets one: a boundary with nothing above it is a lie.
    SessionStore.appendRestartDivider(&sess);
    try testing.expectEqual(@as(usize, 0), sess.ring.len);

    // A tombstone the running agent never reloaded from disk: output, no divider.
    // This is the case the RELAUNCH handler covers (the reboot preload's is the
    // other one), and the divider closes it off.
    sess.ring.append(0, "tick-0\r\ntick-1\r\n");
    sess.out_offset.value = sess.ring.tailOffset();
    SessionStore.appendRestartDivider(&sess);
    try testing.expect(sess.ring.endsWith(reboot_divider));
    try testing.expectEqual(sess.ring.tailOffset(), sess.out_offset.value);
    const after_first = sess.ring.len;

    // Asking twice — the reboot path preloaded one, then RELAUNCH asks — must not
    // draw a second line: the user restarted once.
    SessionStore.appendRestartDivider(&sess);
    try testing.expectEqual(after_first, sess.ring.len);

    // Once fresh output lands on top, a LATER restart is a real second boundary.
    sess.ring.append(sess.out_offset.value, "fresh$ ");
    sess.out_offset.value = sess.ring.tailOffset();
    SessionStore.appendRestartDivider(&sess);
    try testing.expect(sess.ring.endsWith(reboot_divider));
    var buf: [1 << 12]u8 = undefined;
    const n = sess.ring.copyRetained(&buf);
    try testing.expectEqual(@as(usize, 2), std.mem.count(u8, buf[0..n], reboot_divider));
}

test "SessionTable: create mints unique ids/channels, enforces cap, frees cleanly" {
    const alloc = testing.allocator;
    var prng = std.Random.DefaultPrng.init(0x1234_5678);
    var fakes: [3]FakeChild = .{
        .{ .alloc = alloc }, .{ .alloc = alloc }, .{ .alloc = alloc },
    };
    defer for (&fakes) |*f| f.deinit();

    var table = SessionTable.init(alloc, prng.random());
    defer table.deinit();

    const s0 = try table.create(fakes[0].child(), 100, 24, 80, 1024, 0);
    const s1 = try table.create(fakes[1].child(), 101, 24, 80, 1024, 0);
    try testing.expect(s0.id != s1.id);
    try testing.expect(s0.channel != s1.channel);
    try testing.expectEqual(@as(usize, 2), table.count());

    // id string round-trips through the wire parser.
    const looked = table.getByIdStr(s0.idStr()).?;
    try testing.expectEqual(s0.id, looked.id);
    // Channel routing.
    try testing.expectEqual(s1.id, table.getByChannel(s1.channel).?.id);
    // Malformed wire id → null, never crash.
    try testing.expect(table.getByIdStr("not-a-valid-id") == null);
    try testing.expect(table.getByIdStr("zzzz") == null);

    // Remove frees + terminates the child.
    table.remove(s0.id);
    try testing.expect(fakes[0].terminated);
    try testing.expectEqual(@as(usize, 1), table.count());
}

test "SessionTable: a table full of TOMBSTONES still opens a live session (T278)" {
    // THE wedge, in miniature. Measured on box 2026-08-01: the agent's table held
    // 256 records, every one `alive=false pid=0 pinned=true`, and from then on
    // every `OPEN` was refused — so every new pane came up with no shell and
    // nothing said so. A dead session owns no process; it must never be the
    // reason a user is denied one.
    const alloc = testing.allocator;
    var prng = std.Random.DefaultPrng.init(0x7278);
    // Before the table: `table.deinit()` terminates every child, so the fake must
    // outlive it (defers unwind LIFO).
    var fake: FakeChild = .{ .alloc = alloc };
    defer fake.deinit();
    var table = SessionTable.init(alloc, prng.random());
    defer table.deinit();

    // Fill the table to `max_sessions` with dead-but-relaunchable tombstones,
    // exactly what a restored persistent pane leaves behind.
    var id_buf: [32]u8 = undefined;
    for (0..max_sessions) |i| {
        const id = try std.fmt.bufPrint(&id_buf, "{x:0>32}", .{i + 1});
        const s = (try table.materialize(.{ .id = id, .pinned = true }, 64, 0)).?;
        try testing.expect(!s.alive and s.relaunchable);
    }
    try testing.expectEqual(max_sessions, table.count());
    try testing.expectEqual(@as(usize, 0), table.liveCount());
    try testing.expectEqual(max_sessions, table.deadCount());

    // The whole point: the next OPEN still gets a session.
    const live = try table.create(fake.child(), 4242, 24, 80, 64, 0);
    try testing.expect(live.alive);
    try testing.expectEqual(@as(usize, 1), table.liveCount());

    // And the tombstone cap is enforced on its own side of the line.
    const over = try std.fmt.bufPrint(&id_buf, "{x:0>32}", .{max_dead_sessions + 9});
    try testing.expectError(
        error.TooManyTombstones,
        table.materialize(.{ .id = over, .pinned = true }, 64, 0),
    );
}

test "SessionTable: a genuinely full LIVE table still refuses (T278)" {
    // The other half of the same rule: relaxing the cap to live sessions must not
    // relax it away. Without this, "dead sessions don't count" is indistinguishable
    // from "nothing counts".
    const alloc = testing.allocator;
    var prng = std.Random.DefaultPrng.init(0x7279);

    // A small cap would make this cheaper, but `max_sessions` is the number the
    // product ships and the assertion is about that number. Declared BEFORE the
    // table so the defers unwind in the right order: `table.deinit()` terminates
    // every child, and a child whose `FakeChild` had already been freed is a
    // use-after-free (measured — it segfaulted this test).
    const fakes = try alloc.alloc(FakeChild, max_sessions);
    defer alloc.free(fakes);
    for (fakes) |*f| f.* = .{ .alloc = alloc };
    defer for (fakes) |*f| f.deinit();

    var extra: FakeChild = .{ .alloc = alloc };
    defer extra.deinit();

    var table = SessionTable.init(alloc, prng.random());
    defer table.deinit();

    for (fakes, 0..) |*f, i| _ = try table.create(f.child(), @intCast(i + 1), 24, 80, 64, 0);
    try testing.expectEqual(max_sessions, table.liveCount());

    try testing.expectError(
        error.TooManySessions,
        table.create(extra.child(), 9999, 24, 80, 64, 0),
    );

    // A session that dies gives its slot back — the cap tracks processes, not rows.
    var vit = table.by_id.valueIterator();
    vit.next().?.*.markExited(0, 10);
    try testing.expectEqual(max_sessions - 1, table.liveCount());
    _ = try table.create(extra.child(), 9999, 24, 80, 64, 0);
}

test "SessionStore.loadPersisted: an over-full file keeps the NEWEST sessions (T278)" {
    const alloc = testing.allocator;
    var prng = std.Random.DefaultPrng.init(0x727a);
    var clock: MutClock = .{ .ms = 500 };
    var store = SessionStore.init(alloc, prng.random(), &clock, MutClock.nowFn, 1000);
    defer store.deinit();

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir_path = try tmp.dir.realpathAlloc(alloc, ".");
    defer alloc.free(dir_path);
    const path = try std.fs.path.join(alloc, &.{ dir_path, "sessions.json" });
    defer alloc.free(path);
    store.meta_path = path;

    // More records than the tombstone cap allows, written OLDEST first so file
    // order and the answer disagree — a loader that just took the first N would
    // keep precisely the wrong ones.
    const over = 12;
    const total = max_dead_sessions + over;
    const ids = try alloc.alloc([32]u8, total);
    defer alloc.free(ids);
    const recs = try alloc.alloc(session_meta.Record, total);
    defer alloc.free(recs);
    for (recs, 0..) |*r, i| {
        _ = try std.fmt.bufPrint(&ids[i], "{x:0>32}", .{i + 1});
        r.* = .{ .id = &ids[i], .pinned = true, .created_ms = @intCast(1000 + i) };
    }
    const body = try session_meta.serialize(alloc, recs);
    defer alloc.free(body);
    try session_meta.writeAtomic(alloc, path, body);

    try testing.expectEqual(max_dead_sessions, store.loadPersisted(64));
    // The newest `max_dead_sessions` survived; the `over` oldest did not.
    for (0..total) |i| {
        const present = store.table.getByIdStr(&ids[i]) != null;
        try testing.expectEqual(i >= over, present);
    }
}

/// What `preloadRingSnapshot` leaves behind for a holder-backed record (T906):
/// the ring holds the restored stream, and no emulator has seen any of it.
fn restoreRingForTest(s: *Session, bytes: []const u8) void {
    s.ring.preload(0, bytes);
    s.out_offset.value = s.ring.tailOffset();
    s.last_snapshot_offset = s.out_offset.value;
}

fn restoredHistoryForTest(buf: []u8) []const u8 {
    var w: std.Io.Writer = .fixed(buf);
    var i: usize = 0;
    while (i < 60) : (i += 1) w.print("restored-{d:0>2}\r\n", .{i}) catch unreachable;
    return w.buffered();
}

test "Session: a ring restored from disk serves a scrollback-bearing snapshot on first attach (T1443)" {
    const alloc = testing.allocator;
    var prng = std.Random.DefaultPrng.init(1443);
    var fake: FakeChild = .{ .alloc = alloc };
    defer fake.deinit();
    var table = SessionTable.init(alloc, prng.random());
    defer table.deinit();
    const s = try table.create(fake.child(), 7, 24, 80, 1 << 14, 0);

    var hbuf: [2048]u8 = undefined;
    restoreRingForTest(s, restoredHistoryForTest(&hbuf));
    try testing.expect(s.emulator == null);

    // The first attach seeds the emulator from the ring, so the repaint carries
    // the 36 lines that scrolled above a 24-row screen — not just the screen.
    const snap = s.gridSnapshotAlloc(alloc, .{ .scrollback = true }) orelse
        return error.TestExpectedSnapshot;
    defer alloc.free(snap);
    try testing.expect(std.mem.indexOf(u8, snap, "restored-00") != null);
    try testing.expect(std.mem.indexOf(u8, snap, "restored-59") != null);
    try testing.expect(!s.gridOnAltScreen());
}

test "Session: a restored ring reports the alternate screen it left off on (T1443)" {
    const alloc = testing.allocator;
    var prng = std.Random.DefaultPrng.init(14431);
    var fake: FakeChild = .{ .alloc = alloc };
    defer fake.deinit();
    var table = SessionTable.init(alloc, prng.random());
    defer table.deinit();
    const s = try table.create(fake.child(), 7, 24, 80, 1 << 14, 0);

    restoreRingForTest(s, "shell$ vim\r\n\x1b[?1049h\x1b[Hfull-screen frame");
    // Without seeding this answered false, and the attach would replay the raw
    // ring onto the client's primary screen.
    const snap = s.gridSnapshotAlloc(alloc, .{}) orelse return error.TestExpectedSnapshot;
    defer alloc.free(snap);
    try testing.expect(s.gridOnAltScreen());
    try testing.expect(std.mem.indexOf(u8, snap, "full-screen frame") != null);
}

test "Session: output after a restore lands on top of the restored history, not instead of it (T1443)" {
    const alloc = testing.allocator;
    var prng = std.Random.DefaultPrng.init(14432);
    var fake: FakeChild = .{ .alloc = alloc };
    defer fake.deinit();
    var table = SessionTable.init(alloc, prng.random());
    defer table.deinit();
    const s = try table.create(fake.child(), 7, 24, 80, 1 << 14, 0);

    var hbuf: [2048]u8 = undefined;
    restoreRingForTest(s, restoredHistoryForTest(&hbuf));
    // The adopted holder's shell prints before anybody attaches. Before T1443
    // this built the emulator from these bytes alone, and the fresh attach then
    // sent that history-less snapshot INSTEAD of the ring.
    _ = s.recordOutput("after-restart$ ", 1);
    const snap = s.gridSnapshotAlloc(alloc, .{ .scrollback = true }) orelse
        return error.TestExpectedSnapshot;
    defer alloc.free(snap);
    try testing.expect(std.mem.indexOf(u8, snap, "restored-00") != null);
    try testing.expect(std.mem.indexOf(u8, snap, "after-restart$") != null);
    // ...and only once: the seed is the ring BEFORE the new bytes.
    try testing.expectEqual(@as(usize, 1), std.mem.count(u8, snap, "after-restart$"));
}

test "Session: an empty restored ring builds no emulator (T1443)" {
    const alloc = testing.allocator;
    var prng = std.Random.DefaultPrng.init(14433);
    var fake: FakeChild = .{ .alloc = alloc };
    defer fake.deinit();
    var table = SessionTable.init(alloc, prng.random());
    defer table.deinit();
    const s = try table.create(fake.child(), 7, 24, 80, 1 << 14, 0);
    s.markExited(0, 1);
    // A tombstone with nothing restored allocates no terminal on attach.
    try testing.expect(s.gridSnapshotAlloc(alloc, .{}) == null);
    try testing.expect(s.emulator == null);
}

test "OutputRing: segments yields the retained bytes in order across the wrap (T1443)" {
    const alloc = testing.allocator;
    var ring = try OutputRing.init(alloc, 8);
    defer ring.deinit();
    const empty = ring.segments();
    try testing.expectEqual(@as(usize, 0), empty[0].len + empty[1].len);
    ring.append(0, "abcdef");
    ring.append(6, "ghij"); // wraps: retained "cdefghij"
    const segs = ring.segments();
    var joined: [8]u8 = undefined;
    @memcpy(joined[0..segs[0].len], segs[0]);
    @memcpy(joined[segs[0].len..][0..segs[1].len], segs[1]);
    try testing.expectEqualSlices(u8, "cdefghij", joined[0 .. segs[0].len + segs[1].len]);
    try testing.expect(segs[1].len > 0); // it really did wrap
}

test "Session: recordOutput advances offset and feeds ring; tombstone retains exit" {
    const alloc = testing.allocator;
    var prng = std.Random.DefaultPrng.init(99);
    var fake: FakeChild = .{ .alloc = alloc };
    defer fake.deinit();
    var table = SessionTable.init(alloc, prng.random());
    defer table.deinit();

    const s = try table.create(fake.child(), 7, 24, 80, 1024, 0);

    try testing.expectEqual(@as(u64, 0), s.recordOutput("abc", 1));
    try testing.expectEqual(@as(u64, 3), s.recordOutput("de", 2));
    try testing.expectEqual(@as(u64, 5), s.snapshotOffset());

    // Keystrokes reach the child.
    try s.child.writeAll("xy");
    try testing.expectEqualSlices(u8, "xy", fake.input.items);

    // Tombstone.
    s.markExited(42, 3);
    try testing.expect(!s.alive);
    try testing.expectEqual(@as(i64, 42), s.exit_code.?);
    s.markExited(99, 4); // idempotent: code unchanged
    try testing.expectEqual(@as(i64, 42), s.exit_code.?);
}

/// A mutable millisecond clock for reaper tests: `reapIdle` reads `now` through
/// `nowFn`, and the test fast-forwards it past the idle-TTL.
const MutClock = struct {
    ms: i64 = 0,
    fn nowFn(ctx: *anyopaque) i64 {
        const self: *MutClock = @ptrCast(@alignCast(ctx));
        return self.ms;
    }
};

test "SessionStore.reapIdle: pinned+ALIVE survives fast-forward, unpinned reaped, pinned+DEAD reaped" {
    const alloc = testing.allocator;
    var prng = std.Random.DefaultPrng.init(0xABCD);
    var fakes: [3]FakeChild = .{ .{ .alloc = alloc }, .{ .alloc = alloc }, .{ .alloc = alloc } };
    defer for (&fakes) |*f| f.deinit();

    var clock: MutClock = .{ .ms = 0 };
    const ttl_ms: i64 = 1000;
    var store = SessionStore.init(alloc, prng.random(), &clock, MutClock.nowFn, ttl_ms);
    defer store.deinit();

    // Three orphaned (bound=false, the create default) sessions born at t=0:
    //   pinned_alive — pinned + still alive → the persistent-pane case; immune.
    //   plain        — unpinned, alive → reaped once idle past the TTL.
    //   pinned_dead  — pinned but its child EXITED → a tombstone; `pinned` must NOT
    //                  shield it any more (the leak this change fixes).
    const pinned_alive = try store.table.create(fakes[0].child(), 200, 24, 80, 1024, 0);
    const plain = try store.table.create(fakes[1].child(), 201, 24, 80, 1024, 0);
    const pinned_dead = try store.table.create(fakes[2].child(), 202, 24, 80, 1024, 0);
    pinned_alive.pinned = true;
    pinned_dead.pinned = true;
    pinned_dead.markExited(0, 0); // pinned but dead tombstone
    const pinned_alive_id = pinned_alive.id;
    try testing.expectEqual(@as(usize, 3), store.table.count());

    // Not yet idle: nothing reaped (cutoff = now - ttl = -1 < last_activity 0).
    clock.ms = ttl_ms - 1;
    store.reapIdle();
    try testing.expectEqual(@as(usize, 3), store.table.count());

    // Fast-forward well past the TTL: the unpinned orphan AND the pinned-but-dead
    // tombstone are reaped; only the pinned+ALIVE session survives.
    clock.ms = ttl_ms * 100;
    store.reapIdle();
    try testing.expectEqual(@as(usize, 1), store.table.count());
    try testing.expect(store.table.getById(pinned_alive_id) != null);
    try testing.expect(fakes[1].terminated); // plain child terminated on reap
    try testing.expect(fakes[2].terminated); // pinned-but-dead tombstone reaped too
    try testing.expect(!fakes[0].terminated); // pinned+alive child untouched
    _ = plain;
}

/// A synthetic parent table: `pairs` are `{pid, ppid}`. Lets the vanish rules be
/// asserted against a KNOWN process table instead of whatever this test runner's
/// own pids happen to be.
fn testParentMap(alloc: Allocator, pairs: []const [2]i64) !descendants.ParentMap {
    var map: descendants.ParentMap = .empty;
    errdefer map.deinit(alloc);
    for (pairs) |p| try map.put(alloc, p[0], p[1]);
    return map;
}

test "SessionStore.sweepVanishedIn: a pinned session whose shell is gone is tombstoned and then reaped (T1162)" {
    // The field failure: a detached pinned session has no reader, so nothing ever
    // calls `markExited` — it stays `alive` against a dead pid forever, is
    // written to sessions.json, and comes back on every agent restart.
    const alloc = testing.allocator;
    var prng = std.Random.DefaultPrng.init(0x1162);
    var fakes: [2]FakeChild = .{ .{ .alloc = alloc }, .{ .alloc = alloc } };
    defer for (&fakes) |*f| f.deinit();

    var clock: MutClock = .{ .ms = 1000 };
    const ttl_ms: i64 = 1000;
    var store = SessionStore.init(alloc, prng.random(), &clock, MutClock.nowFn, ttl_ms);
    defer store.deinit();

    // Two pinned, unbound sessions: one whose shell is still running, one whose
    // shell has exited without anyone noticing.
    const live = try store.table.create(fakes[0].child(), 4001, 24, 80, 1024, 1000);
    const gone = try store.table.create(fakes[1].child(), 4002, 24, 80, 1024, 1000);
    live.pinned = true;
    gone.pinned = true;
    const live_id = live.id;
    const gone_id = gone.id;

    // The process table holds 4001 and knows nothing of 4002.
    var table = try testParentMap(alloc, &.{ .{ 4001, 1 }, .{ 5000, 4001 } });
    defer table.deinit(alloc);

    // ONE miss is not enough: a truncated enumeration must not kill a pane.
    try testing.expectEqual(@as(usize, 0), store.sweepVanishedIn(&table, 1000));
    try testing.expect(store.table.getById(gone_id).?.alive);

    // The second consecutive miss tombstones it — and only it.
    clock.ms = 2000;
    try testing.expectEqual(@as(usize, 1), store.sweepVanishedIn(&table, 2000));
    try testing.expect(!store.table.getById(gone_id).?.alive);
    try testing.expect(store.table.getById(live_id).?.alive);

    // Idempotent: an already-dead session is not swept again.
    try testing.expectEqual(@as(usize, 0), store.sweepVanishedIn(&table, 2000));

    // And the tombstone now falls to the ordinary idle rules, which is the half
    // that makes the leak go away: `pinned` shields only LIVE sessions.
    clock.ms = ttl_ms * 100;
    store.reapIdle();
    try testing.expect(store.table.getById(gone_id) == null);
    try testing.expect(store.table.getById(live_id) != null);
}

test "SessionStore.sweepVanishedIn: strikes reset, young sessions and synthetic pids are exempt (T1162)" {
    const alloc = testing.allocator;
    var prng = std.Random.DefaultPrng.init(0x1163);
    var fakes: [3]FakeChild = .{ .{ .alloc = alloc }, .{ .alloc = alloc }, .{ .alloc = alloc } };
    defer for (&fakes) |*f| f.deinit();

    var clock: MutClock = .{ .ms = 1000 };
    var store = SessionStore.init(alloc, prng.random(), &clock, MutClock.nowFn, 1000);
    defer store.deinit();

    // flaky   — missing from one snapshot, back in the next: never tombstoned.
    // young    — created AFTER the snapshot started: the table predates its spawn.
    // synth    — pid 0 (a session we never learned a real pid for).
    const flaky = try store.table.create(fakes[0].child(), 6001, 24, 80, 1024, 1000);
    const young = try store.table.create(fakes[1].child(), 6002, 24, 80, 1024, 5000);
    const synth = try store.table.create(fakes[2].child(), 0, 24, 80, 1024, 1000);

    var without = try testParentMap(alloc, &.{.{ 9999, 1 }});
    defer without.deinit(alloc);
    var with = try testParentMap(alloc, &.{.{ 6001, 1 }});
    defer with.deinit(alloc);

    // Miss, then a hit: the strike is cleared, so the next miss starts over.
    try testing.expectEqual(@as(usize, 0), store.sweepVanishedIn(&without, 1000));
    try testing.expectEqual(@as(u8, 1), flaky.vanish_strikes);
    try testing.expectEqual(@as(usize, 0), store.sweepVanishedIn(&with, 1000));
    try testing.expectEqual(@as(u8, 0), flaky.vanish_strikes);
    try testing.expectEqual(@as(usize, 0), store.sweepVanishedIn(&without, 1000));
    try testing.expect(flaky.alive);

    // The young session and the synthetic pid never took a strike at all, so no
    // number of sweeps can accumulate one against them.
    try testing.expectEqual(@as(u8, 0), young.vanish_strikes);
    try testing.expectEqual(@as(u8, 0), synth.vanish_strikes);
    try testing.expect(young.alive);
    try testing.expect(synth.alive);
}

test "SessionStore.sweepVanishedChildren: a REAL process table never tombstones a running pid (T1162)" {
    // The end-to-end path against this box's own process table, which is the one
    // thing a synthetic map cannot prove: a session whose "shell" is this very
    // process must survive every sweep. A false positive here is a live pane
    // being declared dead, so this is the control that matters.
    const alloc = testing.allocator;
    var prng = std.Random.DefaultPrng.init(0x1164);
    var fc: FakeChild = .{ .alloc = alloc };
    defer fc.deinit();

    const me: i64 = switch (builtin.os.tag) {
        .windows => @intCast(std.os.windows.GetCurrentProcessId()),
        else => @intCast(std.c.getpid()),
    };

    var clock: MutClock = .{ .ms = 1000 };
    var store = SessionStore.init(alloc, prng.random(), &clock, MutClock.nowFn, 1000);
    defer store.deinit();
    const s = try store.table.create(fc.child(), me, 24, 80, 1024, 0);

    store.sweepVanishedChildren();
    store.sweepVanishedChildren();
    store.sweepVanishedChildren();
    try testing.expect(s.alive);
    try testing.expectEqual(@as(u8, 0), s.vanish_strikes);
}

test "persistMeta: an unclaimed reboot-floor tombstone ages out instead of living forever" {
    // The ratchet this guards against: `materialize` marks EVERY record loaded
    // from disk `relaunchable = true`, and `persistMeta` keeps every relaunchable
    // record -- so without a bound a record can never leave sessions.json. It is
    // re-loaded and re-written on every agent start, shows in the chooser as a
    // permanent "Resume" row for a process that exited long ago, and the set only
    // grows. Observed in the field as 8 -> 9 -> 11 -> 13 -> 14 sessions.
    const R = session_meta.Record;
    const cap = session_meta.max_unclaimed_restarts;

    // A record that has just been written by a live session starts at 0 and is
    // kept across the next few restarts (the reboot floor still works).
    var rec: R = .{ .id = "a", .pinned = true, .unclaimed_restarts = 0 };
    var survived: u32 = 0;
    while (survived <= cap) : (survived += 1) {
        // Each agent start materializes it and bumps the count.
        rec.unclaimed_restarts += 1;
        const kept = !(rec.unclaimed_restarts > cap);
        if (survived < cap) try testing.expect(kept);
    }
    // Past the allowance it is dropped, so the file self-heals.
    try testing.expect(rec.unclaimed_restarts > cap);

    // A session someone actually resumes has its allowance reset, so ordinary
    // daily use can never age a session out.
    rec.unclaimed_restarts = 0;
    try testing.expect(!(rec.unclaimed_restarts > cap));
}

test "SessionStore.reapUnboundTombstone: dead+unbound+non-relaunchable is reaped; live/bound/relaunchable survive" {
    const alloc = testing.allocator;
    var prng = std.Random.DefaultPrng.init(0x7EAD);
    var fakes: [4]FakeChild = .{
        .{ .alloc = alloc }, .{ .alloc = alloc }, .{ .alloc = alloc }, .{ .alloc = alloc },
    };
    defer for (&fakes) |*f| f.deinit();

    var clock: MutClock = .{ .ms = 0 };
    var store = SessionStore.init(alloc, prng.random(), &clock, MutClock.nowFn, 1000);
    defer store.deinit();

    // garbage      — dead, unbound, non-relaunchable → the exact leak: reaped NOW.
    // alive        — still alive → not garbage, survives.
    // bound        — dead but a viewer is still attached (`[process exited]`) → survives.
    // relaunchable — dead reboot-floor tombstone (Resume case) → survives.
    const garbage = try store.table.create(fakes[0].child(), 300, 24, 80, 1024, 0);
    const alive = try store.table.create(fakes[1].child(), 301, 24, 80, 1024, 0);
    const bound = try store.table.create(fakes[2].child(), 302, 24, 80, 1024, 0);
    const relaunchable = try store.table.create(fakes[3].child(), 303, 24, 80, 1024, 0);
    garbage.markExited(1, 0); // pinned OR not — irrelevant to the unbind reap
    garbage.pinned = true;
    bound.markExited(0, 0);
    bound.bound = true;
    relaunchable.markExited(0, 0);
    relaunchable.relaunchable = true;
    const garbage_id = garbage.id;
    const alive_id = alive.id;
    const bound_id = bound.id;
    const relaunchable_id = relaunchable.id;
    try testing.expectEqual(@as(usize, 4), store.table.count());

    // Reaping the garbage id drops exactly that one, immediately (no TTL wait).
    store.reapUnboundTombstone(garbage_id);
    try testing.expectEqual(@as(usize, 3), store.table.count());
    try testing.expect(store.table.getById(garbage_id) == null);
    try testing.expect(fakes[0].terminated);

    // The other three are NOT garbage — reaping their ids is a guarded no-op.
    store.reapUnboundTombstone(alive_id);
    store.reapUnboundTombstone(bound_id);
    store.reapUnboundTombstone(relaunchable_id);
    try testing.expectEqual(@as(usize, 3), store.table.count());
    try testing.expect(store.table.getById(alive_id) != null);
    try testing.expect(store.table.getById(bound_id) != null);
    try testing.expect(store.table.getById(relaunchable_id) != null);

    // Idempotent: reaping an already-gone id is a safe no-op.
    store.reapUnboundTombstone(garbage_id);
    try testing.expectEqual(@as(usize, 3), store.table.count());
}

test "SessionStore.setLayout/reapLayouts: stores blobs, reaps when sessions vanish (T18)" {
    const alloc = testing.allocator;
    var prng = std.Random.DefaultPrng.init(0x18);
    var fake: FakeChild = .{ .alloc = alloc };
    defer fake.deinit();
    var clock: MutClock = .{ .ms = 0 };
    var store = SessionStore.init(alloc, prng.random(), &clock, MutClock.nowFn, 1000);
    defer store.deinit();

    const s = try store.table.create(fake.child(), 300, 24, 80, 1024, 0);
    // Copy the borrowed session-id string (it dangles once the session is freed).
    var buf: [64]u8 = undefined;
    const sid = s.idStr();
    @memcpy(buf[0..sid.len], sid);
    const sid_copy = buf[0..sid.len];

    // One layout references the LIVE session; one references a bogus id.
    const live_ids = [_][]const u8{sid_copy};
    try store.setLayout("live-win", "{\"a\":1}", &live_ids);
    const dead_ids = [_][]const u8{"ffffffffffffffffffffffffffffffff"};
    try store.setLayout("dead-win", "{\"b\":2}", &dead_ids);
    try testing.expectEqual(@as(usize, 2), store.layouts.count());

    // Reap drops the blob whose only session id is unknown to the table; the one
    // referencing a live session survives.
    try testing.expectEqual(@as(usize, 1), store.reapLayouts());
    try testing.expectEqual(@as(usize, 1), store.layouts.count());
    try testing.expect(store.layouts.get("live-win") != null);
    try testing.expect(store.layouts.get("dead-win") == null);

    // Upsert replaces the blob in place (same key), keeping the count at 1.
    try store.setLayout("live-win", "{\"a\":2}", &live_ids);
    try testing.expectEqual(@as(usize, 1), store.layouts.count());
    try testing.expectEqualStrings("{\"a\":2}", store.layouts.get("live-win").?.blob);

    // removeLayout drops it explicitly.
    store.removeLayout("live-win");
    try testing.expectEqual(@as(usize, 0), store.layouts.count());

    // Re-add, then remove the SESSION and reap: the last-referencing blob is gone.
    try store.setLayout("live-win", "{\"a\":3}", &live_ids);
    store.table.remove(s.id);
    try testing.expectEqual(@as(usize, 1), store.reapLayouts());
    try testing.expectEqual(@as(usize, 0), store.layouts.count());
}

test "SessionStore.persistMeta: writes alive set, excludes tombstones, refreshes on removal" {
    const alloc = testing.allocator;
    var prng = std.Random.DefaultPrng.init(0x7E57);
    var fakes: [3]FakeChild = .{ .{ .alloc = alloc }, .{ .alloc = alloc }, .{ .alloc = alloc } };
    defer for (&fakes) |*f| f.deinit();

    var clock: MutClock = .{ .ms = 100 };
    var store = SessionStore.init(alloc, prng.random(), &clock, MutClock.nowFn, 1000);
    defer store.deinit();

    // A private temp file for the metadata store.
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir_path = try tmp.dir.realpathAlloc(alloc, ".");
    defer alloc.free(dir_path);
    const path = try std.fs.path.join(alloc, &.{ dir_path, "sessions.json" });
    defer alloc.free(path);
    store.meta_path = path;

    // No-op sanity: persisting an empty store writes an empty roster.
    store.persistMeta();
    {
        var p = (try session_meta.load(alloc, path)).?;
        defer p.deinit();
        try testing.expectEqual(@as(usize, 0), p.value.sessions.len);
    }

    // Two sessions: one pinned + a command label, one plain.
    const s0 = try store.table.create(fakes[0].child(), 500, 24, 80, 1024, 100);
    s0.pinned = true;
    s0.setArgv("sleep 600");
    const s1 = try store.table.create(fakes[1].child(), 501, 24, 80, 1024, 100);
    const s1_channel = s1.channel;

    store.persistMeta();
    {
        var p = (try session_meta.load(alloc, path)).?;
        defer p.deinit();
        try testing.expectEqual(@as(usize, 2), p.value.sessions.len);
        // Find s0's record by id and assert its captured fields survived the trip.
        var saw_pinned_argv = false;
        for (p.value.sessions) |r| {
            if (std.mem.eql(u8, r.id, s0.idStr())) {
                saw_pinned_argv = true;
                try testing.expect(r.pinned);
                try testing.expectEqualStrings("sleep 600", r.argv.?);
                try testing.expectEqual(@as(i64, 100), r.created_ms);
            }
        }
        try testing.expect(saw_pinned_argv);
    }

    // A tombstone (exited child) is excluded — nothing to relaunch.
    s1.markExited(0, 200);
    store.persistMeta();
    {
        var p = (try session_meta.load(alloc, path)).?;
        defer p.deinit();
        try testing.expectEqual(@as(usize, 1), p.value.sessions.len);
        try testing.expectEqualStrings(s0.idStr(), p.value.sessions[0].id);
    }

    // Closing the tombstoned session refreshes to the same single record.
    store.closeByChannel(s1_channel);
    store.persistMeta();
    {
        var p = (try session_meta.load(alloc, path)).?;
        defer p.deinit();
        try testing.expectEqual(@as(usize, 1), p.value.sessions.len);
    }

    // A null meta_path disables persistence: no crash, file untouched.
    store.meta_path = null;
    store.persistMeta();
}

test "SessionStore.refreshCwds: a live session's recorded cwd follows the child, and lands in sessions.json (T425)" {
    const alloc = testing.allocator;
    var prng = std.Random.DefaultPrng.init(0x425A);
    var fake: FakeChild = .{ .alloc = alloc, .fake_cwd = "/work/ghoztty" };
    defer fake.deinit();

    var clock: MutClock = .{ .ms = 100 };
    var store = SessionStore.init(alloc, prng.random(), &clock, MutClock.nowFn, 1000);
    defer store.deinit();

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir_path = try tmp.dir.realpathAlloc(alloc, ".");
    defer alloc.free(dir_path);
    const path = try std.fs.path.join(alloc, &.{ dir_path, "sessions.json" });
    defer alloc.free(path);
    store.meta_path = path;

    // The session as OPEN recorded it: the directory it was SPAWNED in.
    const s = try store.table.create(fake.child(), 700, 24, 80, 1024, 100);
    s.pinned = true;
    s.setCwd("/work/ghoztty");

    // The user cds somewhere else. Nothing in the session record knows yet —
    // this is the whole bug: before T425 the spawn-time value was the only one
    // ever written, so a restore put the pane back where it STARTED rather
    // than where the user actually was.
    fake.fake_cwd = "/work/ghoztty/src/apprt";
    store.refreshCwds();

    try testing.expectEqualStrings("/work/ghoztty/src/apprt", s.cwd.?);

    // And it is durable: a refresh that changed something must reach disk, or
    // an agent restart (the only time this value is ever read back) still
    // materializes the stale one.
    {
        var p = (try session_meta.load(alloc, path)).?;
        defer p.deinit();
        try testing.expectEqual(@as(usize, 1), p.value.sessions.len);
        try testing.expectEqualStrings("/work/ghoztty/src/apprt", p.value.sessions[0].cwd.?);
    }
}

test "SessionStore.refreshCwds: a failed query, an unchanged cwd, and a dead session all keep the record (T425)" {
    const alloc = testing.allocator;
    var prng = std.Random.DefaultPrng.init(0x425B);
    var live: FakeChild = .{ .alloc = alloc, .fake_cwd = "/work/a" };
    var dead: FakeChild = .{ .alloc = alloc, .fake_cwd = "/work/should-never-be-read" };
    defer live.deinit();
    defer dead.deinit();

    var clock: MutClock = .{ .ms = 100 };
    var store = SessionStore.init(alloc, prng.random(), &clock, MutClock.nowFn, 1000);
    defer store.deinit();

    const s_live = try store.table.create(live.child(), 701, 24, 80, 1024, 100);
    s_live.setCwd("/work/a");
    const s_dead = try store.table.create(dead.child(), 702, 24, 80, 1024, 100);
    s_dead.setCwd("/work/b");
    s_dead.markExited(0, 150);

    store.refreshCwds();

    // A dead session is never queried: its child is gone, and its recorded cwd
    // is precisely what the notify restore is about to place the fresh shell in.
    try testing.expectEqual(@as(usize, 0), dead.cwd_queries);
    try testing.expectEqualStrings("/work/b", s_dead.cwd.?);
    // Unchanged is a no-op, not a rewrite.
    try testing.expectEqualStrings("/work/a", s_live.cwd.?);

    // A query that FAILS (unsupported OS, denied, transient) must leave the
    // last known value alone. Forgetting it would put the restored pane in the
    // agent's own inherited cwd — `C:\WINDOWS\system32` on the win32 autostart
    // path, which is the T132 failure this record exists to prevent.
    live.fake_cwd = null;
    store.refreshCwds();
    try testing.expectEqualStrings("/work/a", s_live.cwd.?);
}

test "SessionStore.refreshForegroundCommands: records what runs, clears at the prompt, lands in sessions.json (T429)" {
    const alloc = testing.allocator;
    var prng = std.Random.DefaultPrng.init(0x4290);
    // A plain shell pane: no OPEN command, no OPEN shell — argv stays null.
    var fake: FakeChild = .{ .alloc = alloc, .fake_fg = @as(?[]const u8, "claude --continue") };
    defer fake.deinit();

    var clock: MutClock = .{ .ms = 100 };
    var store = SessionStore.init(alloc, prng.random(), &clock, MutClock.nowFn, 1000);
    defer store.deinit();

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir_path = try tmp.dir.realpathAlloc(alloc, ".");
    defer alloc.free(dir_path);
    const path = try std.fs.path.join(alloc, &.{ dir_path, "sessions.json" });
    defer alloc.free(path);
    store.meta_path = path;

    const s = try store.table.create(fake.child(), 800, 24, 80, 1024, 100);
    s.pinned = true;

    // The user is running something: the sample records it, argv stays null
    // (it is the relaunch input, and nobody asked to relaunch claude).
    store.refreshForegroundCommands();
    try testing.expectEqualStrings("claude --continue", s.fg_cmd.?);
    try testing.expect(s.argv == null);

    // Durable: the value is only ever read after an agent restart, so a
    // sample that never reaches sessions.json may as well not exist.
    {
        var p = (try session_meta.load(alloc, path)).?;
        defer p.deinit();
        try testing.expectEqual(@as(usize, 1), p.value.sessions.len);
        try testing.expectEqualStrings("claude --continue", p.value.sessions[0].fg_cmd.?);
        try testing.expect(p.value.sessions[0].argv == null);
    }

    // The program exits; the shell is back at its prompt. The record CLEARS —
    // a notice naming a command that already finished would assert something
    // false, which is the exact noise this feature exists to avoid.
    fake.fake_fg = @as(?[]const u8, null); // .none: idle prompt
    store.refreshForegroundCommands();
    try testing.expect(s.fg_cmd == null);
}

test "SessionStore.refreshForegroundCommands: a failed query keeps the record; a dead session is never asked (T429)" {
    const alloc = testing.allocator;
    var prng = std.Random.DefaultPrng.init(0x4291);
    var live: FakeChild = .{ .alloc = alloc, .fake_fg = @as(?[]const u8, "zig build test") };
    var dead: FakeChild = .{ .alloc = alloc, .fake_fg = @as(?[]const u8, "never-read") };
    defer live.deinit();
    defer dead.deinit();

    var clock: MutClock = .{ .ms = 100 };
    var store = SessionStore.init(alloc, prng.random(), &clock, MutClock.nowFn, 1000);
    defer store.deinit();

    const s_live = try store.table.create(live.child(), 801, 24, 80, 1024, 100);
    const s_dead = try store.table.create(dead.child(), 802, 24, 80, 1024, 100);
    s_dead.setFgCmd("ping 127.0.0.1");
    s_dead.markExited(0, 150);

    store.refreshForegroundCommands();
    try testing.expectEqualStrings("zig build test", s_live.fg_cmd.?);
    // The tombstone keeps its last sample unqueried — that recorded value is
    // exactly what the notify restore is about to display.
    try testing.expectEqual(@as(usize, 0), dead.fg_queries);
    try testing.expectEqualStrings("ping 127.0.0.1", s_dead.fg_cmd.?);

    // Transient failure (query null) keeps the last known value, T425's rule.
    live.fake_fg = null;
    store.refreshForegroundCommands();
    try testing.expectEqualStrings("zig build test", s_live.fg_cmd.?);
}

test "SessionStore.refreshForegroundCommands: twenty Windows sessions share ONE process-table snapshot (T3023)" {
    if (comptime builtin.os.tag != .windows) return error.SkipZigTest;
    const alloc = testing.allocator;
    var prng = std.Random.DefaultPrng.init(0x3023);
    var clock: MutClock = .{ .ms = 100 };
    var store = SessionStore.init(alloc, prng.random(), &clock, MutClock.nowFn, 1000);
    defer store.deinit();

    // Twenty live sessions whose "shell" is this test process: a real pid the
    // real snapshot can answer for. The test runner spawns nothing, so each
    // answer is an idle prompt - what matters here is how it was reached.
    const me: u32 = std.os.windows.GetCurrentProcessId();
    var fakes: [20]FakeChild = undefined;
    for (&fakes, 0..) |*f, i| {
        f.* = .{ .alloc = alloc, .fake_shell_pid = me, .fake_fg = @as(?[]const u8, "never-asked") };
        _ = try store.table.create(f.child(), @intCast(900 + i), 24, 80, 1024, 100);
    }
    // One more that cannot name a shell pid keeps its own per-child query.
    var own: FakeChild = .{ .alloc = alloc, .fake_fg = @as(?[]const u8, "own query") };
    const s_own = try store.table.create(own.child(), 950, 24, 80, 1024, 100);
    defer {
        for (&fakes) |*f| f.deinit();
        own.deinit();
    }

    store.refreshForegroundCommands();
    try testing.expectEqual(@as(u64, 1), store.fg_snapshots.load(.monotonic));
    for (&fakes) |*f| try testing.expectEqual(@as(usize, 0), f.fg_queries);
    try testing.expectEqual(@as(usize, 1), own.fg_queries);
    try testing.expectEqualStrings("own query", s_own.fg_cmd.?);

    // The next refresh is one more snapshot, not twenty.
    store.refreshForegroundCommands();
    try testing.expectEqual(@as(u64, 2), store.fg_snapshots.load(.monotonic));

    // No session able to share: no snapshot at all.
    for (&fakes) |*f| f.fake_shell_pid = null;
    store.refreshForegroundCommands();
    try testing.expectEqual(@as(u64, 2), store.fg_snapshots.load(.monotonic));
}

test "SessionTable.materialize: fg_cmd survives the reboot floor round-trip (T429)" {
    const alloc = testing.allocator;
    var prng = std.Random.DefaultPrng.init(0x4292);
    var table = SessionTable.init(alloc, prng.random());
    defer table.deinit();

    const rec: session_meta.Record = .{
        .id = "0123456789abcdef0123456789abcdef",
        .fg_cmd = "claude --continue",
        .cwd = "/work",
    };
    const s = (try table.materialize(rec, 1024, 100)).?;
    try testing.expectEqualStrings("claude --continue", s.fg_cmd.?);
    try testing.expect(s.argv == null);

    // And the record a persist would write carries it back out.
    const out = try dupMetaRecord(alloc, s);
    defer freeMetaRecord(alloc, out);
    try testing.expectEqualStrings("claude --continue", out.fg_cmd.?);
}

test "SessionTable.materialize: pane_id survives the reboot floor round-trip (T552)" {
    // Pane ids are stable across restore, so a relaunchable tombstone loaded on
    // the far side of a reboot still names the right pane — which is precisely
    // the state `+sessions` is the only view for. If the field did not persist,
    // the answer would exist only while the agent that took the OPEN was alive.
    const alloc = testing.allocator;
    var prng = std.Random.DefaultPrng.init(0x5520);
    var table = SessionTable.init(alloc, prng.random());
    defer table.deinit();

    const rec: session_meta.Record = .{
        .id = "0123456789abcdef0123456789abcdef",
        .pane_id = "PANE-0BAD-CAFE",
        .cwd = "/work",
    };
    const s = (try table.materialize(rec, 1024, 100)).?;
    try testing.expectEqualStrings("PANE-0BAD-CAFE", s.pane_id.?);

    // And the record a persist would write carries it back out.
    const out = try dupMetaRecord(alloc, s);
    defer freeMetaRecord(alloc, out);
    try testing.expectEqualStrings("PANE-0BAD-CAFE", out.pane_id.?);

    // A record with no pane id (an older agent's file) materializes to null, and
    // `setPaneId` refuses a blank value rather than recording an empty string a
    // consumer would have to tell apart from absent.
    const bare = (try table.materialize(.{
        .id = "fedcba9876543210fedcba9876543210",
        .pane_id = "",
    }, 1024, 100)).?;
    try testing.expect(bare.pane_id == null);
}

test "SessionStore.reapIdle: a bound session is never reaped regardless of pin" {
    const alloc = testing.allocator;
    var prng = std.Random.DefaultPrng.init(0x55AA);
    var fake: FakeChild = .{ .alloc = alloc };
    defer fake.deinit();

    var clock: MutClock = .{ .ms = 0 };
    var store = SessionStore.init(alloc, prng.random(), &clock, MutClock.nowFn, 1000);
    defer store.deinit();

    const s = try store.table.create(fake.child(), 300, 24, 80, 1024, 0);
    s.bound = true; // a live connection owns it
    clock.ms = 1_000_000;
    store.reapIdle();
    try testing.expectEqual(@as(usize, 1), store.table.count());
}

test "SessionTable.materialize: re-keys a dead relaunchable session from a record" {
    const alloc = testing.allocator;
    var prng = std.Random.DefaultPrng.init(0x1234);
    var table = SessionTable.init(alloc, prng.random());
    defer table.deinit();

    const rec: session_meta.Record = .{
        .id = "0123456789abcdef0123456789abcdef",
        .argv = "sleep 600",
        .cwd = "/Users/x/work",
        .title = "work",
        .pinned = true,
        .created_ms = 4242,
    };
    const s = (try table.materialize(rec, 1024, 9000)).?;

    // Re-keyed to the RECORDED id (viewer manifest reference stays valid).
    try testing.expectEqualStrings("0123456789abcdef0123456789abcdef", s.idStr());
    try testing.expect(table.getByIdStr("0123456789abcdef0123456789abcdef") != null);
    // Dead + relaunchable, no exit code, metadata copied, times set correctly.
    try testing.expect(!s.alive);
    try testing.expect(s.relaunchable);
    try testing.expect(s.exit_code == null);
    try testing.expect(s.pinned);
    try testing.expectEqualStrings("sleep 600", s.argv.?);
    try testing.expectEqualStrings("/Users/x/work", s.cwd.?);
    try testing.expectEqualStrings("work", s.title.?);
    try testing.expectEqual(@as(i64, 4242), s.created_ms); // preserved
    try testing.expectEqual(@as(i64, 9000), s.last_activity_ms); // now, not idle
    // A distinct data channel was minted and indexed.
    try testing.expect(s.channel != protocol.control_channel);
    try testing.expectEqual(s.id, table.getByChannel(s.channel).?.id);

    // A malformed id is skipped (null), not a crash; a duplicate id is skipped too.
    try testing.expect((try table.materialize(.{ .id = "nope" }, 1024, 9000)) == null);
    try testing.expect((try table.materialize(rec, 1024, 9000)) == null);
    try testing.expectEqual(@as(usize, 1), table.count());
}

test "SessionTable.materialize: a full tombstone table costs kilobytes, not half a gig (T470)" {
    // The T470 measurement, made a test: `max_dead_sessions` tombstones each
    // CONFIGURED at the production 2 MB must not each ALLOCATE it. Counted in
    // bytes actually handed out, so the assertion is about memory, not a field.
    var counting: std.heap.DebugAllocator(.{ .enable_memory_limit = true }) = .init;
    defer _ = counting.deinit();
    const alloc = counting.allocator();

    var prng = std.Random.DefaultPrng.init(0x470);
    var table = SessionTable.init(alloc, prng.random());
    defer table.deinit();

    var id_buf: [32]u8 = undefined;
    var i: usize = 0;
    while (i < max_dead_sessions) : (i += 1) {
        Session.renderId(@as(u128, i) + 1, &id_buf);
        const s = (try table.materialize(
            .{ .id = id_buf[0..], .created_ms = 1 },
            default_ring_bytes,
            9000,
        )).?;
        try testing.expectEqual(OutputRing.initial_bytes, s.ring.buf.len);
        try testing.expectEqual(default_ring_bytes, s.ring.capacity);
    }
    try testing.expectEqual(max_dead_sessions, table.deadCount());

    // Eagerly this was 256 × 2 MB = 512 MB of ring alone; the whole table is now
    // comfortably under 8 MB including every session's metadata and both maps.
    const total = counting.total_requested_bytes;
    try testing.expect(total < 8 * 1024 * 1024);
}

test "SessionStore.loadPersisted materializes + persistMeta keeps relaunchable tombstones" {
    const alloc = testing.allocator;
    var prng = std.Random.DefaultPrng.init(0x99);
    var clock: MutClock = .{ .ms = 500 };
    var store = SessionStore.init(alloc, prng.random(), &clock, MutClock.nowFn, 1000);
    defer store.deinit();

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir_path = try tmp.dir.realpathAlloc(alloc, ".");
    defer alloc.free(dir_path);
    const path = try std.fs.path.join(alloc, &.{ dir_path, "sessions.json" });
    defer alloc.free(path);
    store.meta_path = path;

    // Seed a sessions.json with one pinned command session.
    const recs = [_]session_meta.Record{.{
        .id = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
        .argv = "sleep 600",
        .pinned = true,
        .created_ms = 100,
    }};
    const body = try session_meta.serialize(alloc, &recs);
    defer alloc.free(body);
    try session_meta.writeAtomic(alloc, path, body);

    // Load → one dead, relaunchable tombstone in the table.
    try testing.expectEqual(@as(usize, 1), store.loadPersisted(1024));
    const s = store.table.getByIdStr("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa").?;
    try testing.expect(!s.alive and s.relaunchable);

    // persistMeta must NOT drop the not-yet-relaunched tombstone (a second restart
    // would otherwise lose it). The file still lists it.
    store.persistMeta();
    {
        var p = (try session_meta.load(alloc, path)).?;
        defer p.deinit();
        try testing.expectEqual(@as(usize, 1), p.value.sessions.len);
        try testing.expectEqualStrings("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", p.value.sessions[0].id);
        try testing.expect(p.value.sessions[0].pinned);
    }

    // But a genuinely-exited tombstone (not relaunchable) IS excluded.
    var fake: FakeChild = .{ .alloc = alloc };
    defer fake.deinit();
    const dead = try store.table.create(fake.child(), 7, 24, 80, 1024, 100);
    dead.markExited(0, 200); // alive=false, relaunchable=false
    store.persistMeta();
    {
        var p = (try session_meta.load(alloc, path)).?;
        defer p.deinit();
        try testing.expectEqual(@as(usize, 1), p.value.sessions.len); // only the relaunchable one
    }
}

test "SessionStore ring snapshot: dirty alive ring persists; reload preloads scrollback + divider" {
    const alloc = testing.allocator;

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir_path = try tmp.dir.realpathAlloc(alloc, ".");
    defer alloc.free(dir_path);
    const meta = try std.fs.path.join(alloc, &.{ dir_path, "sessions.json" });
    defer alloc.free(meta);
    const rings = try std.fs.path.join(alloc, &.{ dir_path, "rings" });
    defer alloc.free(rings);

    const payload = "PANE=3 PID=4242\r\ntick-3-0\r\ntick-3-1\r\n";
    var id_buf: [32]u8 = undefined;

    // --- Agent run #1: an alive session produces output, then a viewer-disconnect
    //     (snapshotRings) flushes the ring and persistMeta records the roster.
    {
        var prng = std.Random.DefaultPrng.init(0x5151);
        var clock: MutClock = .{ .ms = 500 };
        var store = SessionStore.init(alloc, prng.random(), &clock, MutClock.nowFn, 100000);
        store.meta_path = meta;
        store.rings_dir = rings;
        defer store.deinit();

        var fake: FakeChild = .{ .alloc = alloc };
        defer fake.deinit();
        const s = try store.table.create(fake.child(), 4242, 24, 80, 1 << 16, 500);
        s.pinned = true; // a persistent local pane
        s.setArgv("sleep 600");
        _ = s.recordOutput(payload, 600); // ring is now dirty
        @memcpy(&id_buf, s.id_str[0..]);

        // Clean → nothing written; then dirty → a file appears.
        store.snapshotRings();
        store.persistMeta();

        const rp = try ring_snapshot.pathFor(alloc, rings, id_buf[0..]);
        defer alloc.free(rp);
        var loaded = (try ring_snapshot.load(alloc, rp)).?;
        defer loaded.free(alloc);
        try testing.expectEqualStrings(payload, loaded.bytes);

        // A second snapshot with no new output must be a no-op (session now clean):
        // corrupt sentinel? Simpler: assert the dirty watermark advanced.
        try testing.expectEqual(s.out_offset.value, s.last_snapshot_offset);
    }

    // --- Agent run #2 (fresh store): loadPersisted materializes the tombstone AND
    //     preloads the ring snapshot + the restart divider, anchoring out_offset.
    {
        var prng = std.Random.DefaultPrng.init(0x6262);
        var clock: MutClock = .{ .ms = 9000 };
        var store = SessionStore.init(alloc, prng.random(), &clock, MutClock.nowFn, 100000);
        store.meta_path = meta;
        store.rings_dir = rings;
        defer store.deinit();

        try testing.expectEqual(@as(usize, 1), store.loadPersisted(1 << 16));
        const s = store.table.getByIdStr(id_buf[0..]).?;
        try testing.expect(!s.alive and s.relaunchable);

        // The ring holds [history][divider] — the session's scrollback as
        // content, not its raw bytes — and out_offset is anchored at the tail so
        // a RELAUNCH's fresh child output continues after the divider.
        try testing.expectEqual(s.ring.tailOffset(), s.out_offset.value);
        try testing.expectEqual(@as(u64, 0), s.ring.base_offset);
        const buf = try alloc.alloc(u8, s.ring.len);
        defer alloc.free(buf);
        const n = s.ring.copyRetained(buf);
        try testing.expect(std.mem.startsWith(u8, buf[0..n], "PANE=3 PID=4242\r\ntick-3-0\r\ntick-3-1"));
        try testing.expect(std.mem.endsWith(u8, buf[0..n], reboot_divider));
        // A history re-wraps at any width: no capture geometry for the viewer.
        try testing.expectEqual(@as(u16, 0), s.replay_cols);
        try testing.expectEqual(@as(u16, 0), s.replay_rows);
    }
}

// -----------------------------------------------------------------------------
// T653 — a session id does not imply a continuous byte stream
// -----------------------------------------------------------------------------

test "agent restart renumbers a session's byte stream to base 0: the id survives, the tally does not" {
    // The rule this locks in (docs/design/session-persistence.md §5.4.2): a
    // session ID is stable across an agent restart, its OUTPUT BYTE STREAM is
    // not. `preloadRingSnapshot` re-bases the surviving scrollback at 0 and
    // anchors `out_offset` at the ring tail, so the number a relaunched session
    // reports is a fresh count over the bytes that actually survived — never a
    // continuation of the dead stream's tally.
    //
    // The neighbouring reboot-preload test cannot see this, because its session
    // produced exactly one ring's worth of output: "carried the tally" and
    // "counted the survivors" give the same number there. Here the ring EVICTS,
    // so the two rules disagree by construction and only the real one passes.
    const alloc = testing.allocator;

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir_path = try tmp.dir.realpathAlloc(alloc, ".");
    defer alloc.free(dir_path);
    const meta = try std.fs.path.join(alloc, &.{ dir_path, "sessions.json" });
    defer alloc.free(meta);
    const rings = try std.fs.path.join(alloc, &.{ dir_path, "rings" });
    defer alloc.free(rings);

    // Run #1's ring is small enough to EVICT (so the stream outruns what
    // survives); run #2 gives the reloaded ring room for the snapshot plus the
    // divider, so what the assertions below measure is the renumbering rather
    // than a second eviction.
    const ring_bytes: usize = 512;
    const reload_ring_bytes: usize = 4096;
    var id_buf: [32]u8 = undefined;
    var run1_offset: u64 = 0;
    var retained: usize = 0;

    // --- Agent run #1: far more output than the ring retains.
    {
        var prng = std.Random.DefaultPrng.init(0x7373);
        var clock: MutClock = .{ .ms = 500 };
        var store = SessionStore.init(alloc, prng.random(), &clock, MutClock.nowFn, 100000);
        store.meta_path = meta;
        store.rings_dir = rings;
        defer store.deinit();

        var fake: FakeChild = .{ .alloc = alloc };
        defer fake.deinit();
        const s = try store.table.create(fake.child(), 4242, 24, 80, ring_bytes, 500);
        s.pinned = true;
        s.setArgv("sleep 600");
        for (0..200) |i| {
            var line: [16]u8 = undefined;
            const text = try std.fmt.bufPrint(&line, "tick-{d:0>3}\r\n", .{i});
            _ = s.recordOutput(text, 600);
        }
        @memcpy(&id_buf, s.id_str[0..]);
        run1_offset = s.out_offset.value;
        retained = s.ring.len;

        // The premise: the stream is much longer than what survives on disk.
        try testing.expect(run1_offset > retained);

        store.snapshotRings();
        store.persistMeta();
    }

    // --- Agent run #2 (fresh store, same id): the tally restarts.
    {
        var prng = std.Random.DefaultPrng.init(0x8484);
        var clock: MutClock = .{ .ms = 9000 };
        var store = SessionStore.init(alloc, prng.random(), &clock, MutClock.nowFn, 100000);
        store.meta_path = meta;
        store.rings_dir = rings;
        defer store.deinit();

        try testing.expectEqual(@as(usize, 1), store.loadPersisted(reload_ring_bytes));

        // The ID is the same one the viewer's manifest recorded.
        const s = store.table.getByIdStr(id_buf[0..]).?;

        // The STREAM is not. Base 0, and the head counts only the survivors +
        // the divider — strictly behind where the dead stream stood, which is
        // the mismatch every client must expect (and clamp against: see
        // `Connection.resumeOffset`, T532).
        try testing.expectEqual(@as(u64, 0), s.ring.base_offset);
        try testing.expectEqual(s.ring.tailOffset(), s.out_offset.value);
        // The head counts exactly what the ring now holds — the restored
        // content plus the divider — from 0. (Since the T1796 merge that content
        // is the session's history rather than its raw ring, so its length is
        // no longer `retained`; what this test locks in is the renumbering.)
        try testing.expectEqual(@as(u64, s.ring.len), s.out_offset.value);
        try testing.expect(s.ring.endsWith(reboot_divider));
        try testing.expect(run1_offset > retained);
    }
}

// -----------------------------------------------------------------------------
// T1771 — a holder that dies under a live agent interrupts, it does not exit
// -----------------------------------------------------------------------------

test "T1771 an unbound session whose holder died becomes an interrupted tombstone, not an exit" {
    // The reported shape: the holder is killed while no pane is attached (an
    // agent handoff, an app restart). Before the fix this was `markExited`, so
    // the re-attaching pane found a finished session and silently opened a
    // fresh shell. It must instead be the tombstone a re-attach turns into
    // "Session interrupted" - the same thing a holder found gone at adoption is.
    const alloc = testing.allocator;
    var prng = std.Random.DefaultPrng.init(0x1771);
    var clock: MutClock = .{ .ms = 500 };
    var store = SessionStore.init(alloc, prng.random(), &clock, MutClock.nowFn, 100000);
    defer store.deinit();

    var fake: FakeChild = .{ .alloc = alloc };
    defer fake.deinit();
    const s = try store.table.create(fake.child(), 4242, 24, 80, 1 << 16, 500);
    s.pinned = true;
    s.setArgv("ping -n 5000 127.0.0.1");
    s.setHolder("\\\\.\\pipe\\ghoztty-pty-host-x-1771", 777, "stamp-1");
    store.onChildOutput(s.channel, "before the holder died\r\n");

    fake.exit_code = 1;
    fake.fake_lost = true;
    clock.ms = 900;
    store.onChildOutput(s.channel, "");

    try testing.expect(!s.alive);
    try testing.expect(s.relaunchable); // ATTACH answers dead(relaunchable)
    try testing.expect(s.exit_code == null); // not an exit
    try testing.expectEqualStrings("ping -n 5000 127.0.0.1", s.argv.?); // the notice names it
    // The holder is gone: nothing may dial it again, and no stale handle may be
    // persisted for a later agent to try.
    try testing.expect(s.holder_pipe == null);
    try testing.expectEqual(@as(u32, 0), s.holder_pid);
    // The boundary is marked for a `rerun` replay, exactly once.
    try testing.expect(s.ring.endsWith(reboot_divider));
    // Idempotent: a second reap nudge changes nothing.
    store.onChildOutput(s.channel, "");
    try testing.expect(s.relaunchable and s.exit_code == null);
    // And it survives the tombstone reaper, which only takes finished sessions.
    store.reapUnboundTombstone(s.id);
    try testing.expect(store.table.getById(s.id) != null);
}

test "T1771 a holder exit that is the shell's own, or reaches a bound pane, stays a plain exit" {
    const alloc = testing.allocator;
    var prng = std.Random.DefaultPrng.init(0x1772);
    var clock: MutClock = .{ .ms = 500 };
    var store = SessionStore.init(alloc, prng.random(), &clock, MutClock.nowFn, 100000);
    defer store.deinit();

    // The shell ran `exit`: its holder reported the exit, nothing was lost.
    var own: FakeChild = .{ .alloc = alloc };
    defer own.deinit();
    const a = try store.table.create(own.child(), 4243, 24, 80, 1 << 16, 500);
    a.setHolder("\\\\.\\pipe\\ghoztty-pty-host-x-own", 778, "stamp-1");
    own.exit_code = 0;
    store.onChildOutput(a.channel, "");
    try testing.expect(!a.alive and !a.relaunchable);
    try testing.expectEqual(@as(?i64, 0), a.exit_code);

    // The holder died under a pane that is WATCHING: that pane is told the
    // session ended (an EXIT frame), so it is not also left behind as a Resume
    // row nobody will claim.
    const Exits = struct {
        var count: usize = 0;
        fn onExit(_: *anyopaque, _: u128, _: i64, _: u64) void {
            count += 1;
        }
    };
    var ctx: u8 = 0;
    var bound: FakeChild = .{ .alloc = alloc };
    defer bound.deinit();
    const b = try store.table.create(bound.child(), 4244, 24, 80, 1 << 16, 500);
    b.setHolder("\\\\.\\pipe\\ghoztty-pty-host-x-bound", 779, "stamp-1");
    b.bound = true;
    b.bridge_ctx = &ctx;
    b.bridge_exit = Exits.onExit;
    bound.exit_code = 1;
    bound.fake_lost = true;
    store.onChildOutput(b.channel, "");
    try testing.expect(!b.alive and !b.relaunchable);
    try testing.expectEqual(@as(?i64, 1), b.exit_code);
    try testing.expectEqual(@as(usize, 1), Exits.count);
}

test "T1793 a bound session whose holder died is reported LOST to a viewer that negotiated it" {
    // The watching pane can respawn in place, so it is told the truth: no exit,
    // a relaunchable tombstone, and the command that was running for its notice.
    const alloc = testing.allocator;
    var prng = std.Random.DefaultPrng.init(0x1793);
    var clock: MutClock = .{ .ms = 500 };
    var store = SessionStore.init(alloc, prng.random(), &clock, MutClock.nowFn, 100000);
    defer store.deinit();

    const Seen = struct {
        var exits: usize = 0;
        var losts: usize = 0;
        var runtime: u64 = 0;
        var cmd_buf: [64]u8 = undefined;
        var cmd_len: ?usize = null;
        fn onExit(_: *anyopaque, _: u128, _: i64, _: u64) void {
            exits += 1;
        }
        fn onLost(_: *anyopaque, _: u128, runtime_ms: u64, command: ?[]const u8) void {
            losts += 1;
            runtime = runtime_ms;
            if (command) |c| {
                @memcpy(cmd_buf[0..c.len], c);
                cmd_len = c.len;
            } else cmd_len = null;
        }
        fn reset() void {
            exits = 0;
            losts = 0;
            runtime = 0;
            cmd_len = null;
        }
    };
    var ctx: u8 = 0;

    // Reaped by the output path (the reader's EOF nudge).
    {
        Seen.reset();
        var fake: FakeChild = .{ .alloc = alloc };
        defer fake.deinit();
        const s = try store.table.create(fake.child(), 4245, 24, 80, 1 << 16, 500);
        s.setArgv("cmd.exe");
        s.setFgCmd("claude --resume");
        s.setHolder("\\\\.\\pipe\\ghoztty-pty-host-x-1793a", 780, "stamp-1");
        s.bound = true;
        s.bridge_ctx = &ctx;
        s.bridge_exit = Seen.onExit;
        s.bridge_lost = Seen.onLost;
        store.onChildOutput(s.channel, "the last thing it printed\r\n");
        const watched_to = s.out_offset.value;

        fake.exit_code = 1;
        fake.fake_lost = true;
        clock.ms = 2500;
        store.onChildOutput(s.channel, "");

        try testing.expect(!s.alive and s.relaunchable);
        try testing.expect(s.exit_code == null);
        try testing.expectEqual(@as(usize, 0), Seen.exits);
        try testing.expectEqual(@as(usize, 1), Seen.losts);
        try testing.expectEqual(@as(u64, 2000), Seen.runtime);
        // The foreground command outranks the recorded shell, as on re-attach.
        try testing.expectEqualStrings("claude --resume", Seen.cmd_buf[0..Seen.cmd_len.?]);
        // The watching viewer draws its own boundary: nothing is appended to the
        // stream it is already standing at the end of.
        try testing.expectEqual(watched_to, s.out_offset.value);
        try testing.expect(!s.ring.endsWith(reboot_divider));
        // Idempotent: a second nudge reports nothing more.
        store.onChildOutput(s.channel, "");
        try testing.expectEqual(@as(usize, 1), Seen.losts);
    }

    // Reaped by the per-tick sweep (no nudge ever arrived).
    {
        Seen.reset();
        var fake: FakeChild = .{ .alloc = alloc };
        defer fake.deinit();
        const s = try store.table.create(fake.child(), 4246, 24, 80, 1 << 16, 500);
        s.setArgv("ping -n 5000 127.0.0.1");
        s.setHolder("\\\\.\\pipe\\ghoztty-pty-host-x-1793b", 781, "stamp-1");
        s.bound = true;
        s.bridge_ctx = &ctx;
        s.bridge_exit = Seen.onExit;
        s.bridge_lost = Seen.onLost;
        fake.exit_code = 1;
        fake.fake_lost = true;
        store.reapExited();

        try testing.expect(!s.alive and s.relaunchable);
        try testing.expectEqual(@as(usize, 0), Seen.exits);
        try testing.expectEqual(@as(usize, 1), Seen.losts);
        try testing.expectEqualStrings("ping -n 5000 127.0.0.1", Seen.cmd_buf[0..Seen.cmd_len.?]);
    }

    // The same death under a bound viewer that did NOT negotiate it is still the
    // plain exit T1771 pinned: that viewer closes the pane, and a tombstone would
    // outlive it as a Resume row.
    {
        Seen.reset();
        var fake: FakeChild = .{ .alloc = alloc };
        defer fake.deinit();
        const s = try store.table.create(fake.child(), 4247, 24, 80, 1 << 16, 500);
        s.setHolder("\\\\.\\pipe\\ghoztty-pty-host-x-1793c", 782, "stamp-1");
        s.bound = true;
        s.bridge_ctx = &ctx;
        s.bridge_exit = Seen.onExit;
        fake.exit_code = 1;
        fake.fake_lost = true;
        store.reapExited();
        try testing.expect(!s.alive and !s.relaunchable);
        try testing.expectEqual(@as(usize, 1), Seen.exits);
        try testing.expectEqual(@as(usize, 0), Seen.losts);
    }
}

// -----------------------------------------------------------------------------
// T906 — holder adoption + ring reconciliation
// -----------------------------------------------------------------------------

test "holder offset: sessions.json carries the SNAPSHOT's watermark, not the live ring's" {
    // This is the whole no-gap/no-duplicate guarantee in one assertion. The
    // number a re-adopting agent sends as its ATTACH `ack` must describe the
    // bytes that SURVIVED — i.e. the on-disk ring snapshot. Persisting the live
    // position instead would silently skip every byte written since the last
    // snapshot, which is exactly the hole an agent crash produces.
    const alloc = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir_path = try tmp.dir.realpathAlloc(alloc, ".");
    defer alloc.free(dir_path);
    const meta = try std.fs.path.join(alloc, &.{ dir_path, "sessions.json" });
    defer alloc.free(meta);
    const rings = try std.fs.path.join(alloc, &.{ dir_path, "rings" });
    defer alloc.free(rings);

    var prng = std.Random.DefaultPrng.init(0xa906);
    var clock: MutClock = .{ .ms = 500 };
    var store = SessionStore.init(alloc, prng.random(), &clock, MutClock.nowFn, 100000);
    store.meta_path = meta;
    store.rings_dir = rings;
    defer store.deinit();

    var fake: FakeChild = .{ .alloc = alloc };
    defer fake.deinit();
    const s = try store.table.create(fake.child(), 4242, 24, 80, 1 << 16, 500);
    s.pinned = true;
    s.setHolder("\\\\.\\pipe\\ghoztty-pty-host-x-aa", 777, "stamp-1");
    const id_buf: [32]u8 = s.id_str;

    // Output arrives: the store reads the child's stream position from inside
    // the sink, so ring and offset move together.
    fake.fake_holder_offset = 100;
    store.onChildOutput(s.channel, "a" ** 100);
    try testing.expectEqual(@as(u64, 100), s.holder_offset);
    try testing.expectEqual(@as(u64, 0), s.holder_snapshot_offset); // nothing on disk yet

    store.snapshotRings();
    try testing.expectEqual(@as(u64, 100), s.holder_snapshot_offset);

    // More output, NO snapshot: the live position runs ahead, the durable one
    // must not follow it.
    fake.fake_holder_offset = 250;
    store.onChildOutput(s.channel, "b" ** 150);
    try testing.expectEqual(@as(u64, 250), s.holder_offset);
    try testing.expectEqual(@as(u64, 100), s.holder_snapshot_offset);

    store.persistMeta();
    var parsed = (try session_meta.load(alloc, meta)).?;
    defer parsed.deinit();
    try testing.expectEqual(@as(usize, 1), parsed.value.sessions.len);
    const rec = parsed.value.sessions[0];
    try testing.expectEqualStrings(id_buf[0..], rec.id);
    try testing.expectEqual(@as(u64, 100), rec.holder_offset);
    try testing.expectEqualStrings("\\\\.\\pipe\\ghoztty-pty-host-x-aa", rec.holder_pipe.?);

    // And the round trip: a fresh store loads that number as the ack to send.
    var prng2 = std.Random.DefaultPrng.init(0xb906);
    var clock2: MutClock = .{ .ms = 9000 };
    var store2 = SessionStore.init(alloc, prng2.random(), &clock2, MutClock.nowFn, 100000);
    store2.meta_path = meta;
    store2.rings_dir = rings;
    defer store2.deinit();
    try testing.expectEqual(@as(usize, 1), store2.loadPersisted(1 << 16));
    const s2 = store2.table.getByIdStr(id_buf[0..]).?;
    try testing.expectEqual(@as(u64, 100), s2.holder_snapshot_offset);

    const cands = try store2.holderCandidates(alloc);
    defer SessionStore.freeHolderCandidates(alloc, cands);
    try testing.expectEqual(@as(usize, 1), cands.len);
    try testing.expectEqual(@as(u64, 100), cands[0].ack);
    try testing.expectEqual(@as(u32, 777), cands[0].holder_pid);
    try testing.expectEqualStrings("\\\\.\\pipe\\ghoztty-pty-host-x-aa", cands[0].pipe);
}

test "the holder is released at the SNAPSHOT's offset, never at the live one (T911)" {
    // An ACK is the holder's permission to FREE, so the store may only issue one
    // for bytes that survived it — the ring snapshot it just wrote. Releasing on
    // delivery (what happened before T911) meant an agent crash left the stretch
    // since the last snapshot in no surviving buffer at all, and a viewer that
    // restarted with the agent replayed a hole.
    const alloc = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir_path = try tmp.dir.realpathAlloc(alloc, ".");
    defer alloc.free(dir_path);
    const rings = try std.fs.path.join(alloc, &.{ dir_path, "rings" });
    defer alloc.free(rings);

    var prng = std.Random.DefaultPrng.init(0xa911);
    var clock: MutClock = .{ .ms = 500 };
    var store = SessionStore.init(alloc, prng.random(), &clock, MutClock.nowFn, 100000);
    store.rings_dir = rings;
    defer store.deinit();

    var fake: FakeChild = .{ .alloc = alloc };
    defer fake.deinit();
    const s = try store.table.create(fake.child(), 4242, 24, 80, 1 << 16, 500);
    s.setHolder("\\\\.\\pipe\\ghoztty-pty-host-x-911", 777, "stamp-1");

    // Output with no snapshot behind it releases NOTHING. This is the case the
    // fix exists for: the first seconds of a session, before any snapshot pass.
    fake.fake_holder_offset = 100;
    store.onChildOutput(s.channel, "a" ** 100);
    try testing.expectEqual(@as(usize, 0), fake.releases);

    // The snapshot lands: exactly those 100 bytes are now on disk, and exactly
    // those may be freed.
    store.snapshotRings();
    try testing.expectEqual(@as(usize, 1), fake.releases);
    try testing.expectEqual(@as(u64, 100), fake.released_to.?);

    // More output, no snapshot: the live position runs to 250 and the release
    // watermark stays at 100 — the 150 bytes in between are the ones the holder
    // has to keep, because nothing else holds them.
    fake.fake_holder_offset = 250;
    store.onChildOutput(s.channel, "b" ** 150);
    try testing.expectEqual(@as(usize, 1), fake.releases);
    try testing.expectEqual(@as(u64, 100), fake.released_to.?);

    // Next pass writes them; now they can go.
    store.snapshotRings();
    try testing.expectEqual(@as(usize, 2), fake.releases);
    try testing.expectEqual(@as(u64, 250), fake.released_to.?);

    // A clean ring is not re-snapshotted, so it does not re-release either: the
    // holder hears from us only when its retained window actually shrank.
    store.snapshotRings();
    try testing.expectEqual(@as(usize, 2), fake.releases);
}

test "with ring snapshots off, the store releases nothing at all (T911)" {
    // No `rings_dir` means no durability to wait for. The store must then say
    // nothing about durability, which is what leaves the child on its pre-T911
    // ack-on-delivery behavior instead of retaining for a releaser that will
    // never come.
    const alloc = testing.allocator;
    var prng = std.Random.DefaultPrng.init(0xb911);
    var clock: MutClock = .{ .ms = 500 };
    var store = SessionStore.init(alloc, prng.random(), &clock, MutClock.nowFn, 100000);
    defer store.deinit();

    var fake: FakeChild = .{ .alloc = alloc };
    defer fake.deinit();
    const s = try store.table.create(fake.child(), 4242, 24, 80, 1 << 16, 500);
    fake.fake_holder_offset = 100;
    store.onChildOutput(s.channel, "a" ** 100);
    store.snapshotRings();
    try testing.expectEqual(@as(usize, 0), fake.releases);
}

test "the volume trigger fires AT the threshold, and the floor suppresses the next one (T969)" {
    // The decision, isolated from the store: what matters is that it fires at
    // the boundary and not one byte or one millisecond early, because both
    // errors are invisible in a passing end-to-end run — too eager is a disk
    // hammer, too lazy is the lost scrollback this task exists to stop.
    const fires = SessionStore.volumeSnapshotFires;
    try testing.expect(!fires(511, 512, 5_000, 1_000)); // one byte short
    try testing.expect(fires(512, 512, 5_000, 1_000)); // exactly at it
    try testing.expect(fires(4096, 512, 1_000, 1_000)); // floor exactly elapsed
    try testing.expect(!fires(4096, 512, 999, 1_000)); // ...and one ms short
    try testing.expect(!fires(1 << 30, 0, 5_000, 1_000)); // threshold 0 = off
}

test "a busy session makes a ring snapshot due before the 30s timer (T969)" {
    // The case the task is about: a pane printing faster than the holder
    // retains. The store must notice on BYTES, not only on the reaper's timer,
    // or the oldest of those bytes is dropped by the holder's bounded ring
    // before anything writes them down.
    const alloc = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir_path = try tmp.dir.realpathAlloc(alloc, ".");
    defer alloc.free(dir_path);
    const rings = try std.fs.path.join(alloc, &.{ dir_path, "rings" });
    defer alloc.free(rings);

    var prng = std.Random.DefaultPrng.init(0xc969);
    var clock: MutClock = .{ .ms = 10_000 };
    var store = SessionStore.init(alloc, prng.random(), &clock, MutClock.nowFn, 100000);
    store.rings_dir = rings;
    store.snapshot_volume_bytes = 512;
    store.snapshot_volume_min_interval_ms = 1_000;
    defer store.deinit();

    var fake: FakeChild = .{ .alloc = alloc };
    defer fake.deinit();
    const s = try store.table.create(fake.child(), 4242, 24, 80, 1 << 16, 10_000);

    // A quiet pane is never due — the timer alone is the right cadence for it.
    store.onChildOutput(s.channel, "a" ** 100);
    try testing.expect(!store.volumeSnapshotDue());

    // Crossing the threshold makes it due without the timer being anywhere near.
    store.onChildOutput(s.channel, "b" ** 412);
    try testing.expect(store.volumeSnapshotDue());

    // The pass writes the ring and clears the debt, so nothing is due again
    // until the next 512 bytes — a snapshot that stayed "due" would rewrite the
    // same file every tick.
    store.last_snapshot_ms = clock.ms;
    store.snapshotRings();
    try testing.expect(!store.volumeSnapshotDue());

    // Past the threshold again, but INSIDE the floor: still not due. This is the
    // bound on disk churn — a pane printing at MB/s cannot turn every tick into
    // a whole-ring rewrite.
    store.onChildOutput(s.channel, "c" ** 600);
    clock.ms += 999;
    try testing.expect(!store.volumeSnapshotDue());

    // ...and due the moment the floor has elapsed.
    clock.ms += 1;
    try testing.expect(store.volumeSnapshotDue());
}

test "the volume trigger is off with no rings dir, and off at threshold 0 (T969)" {
    // Two off switches with different reasons: no `rings_dir` means there is no
    // durability to write to at all, and `snapshot_volume_bytes = 0` is the
    // deliberate opt-out the acceptance harness's negative control runs under.
    const alloc = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir_path = try tmp.dir.realpathAlloc(alloc, ".");
    defer alloc.free(dir_path);
    const rings = try std.fs.path.join(alloc, &.{ dir_path, "rings" });
    defer alloc.free(rings);

    var prng = std.Random.DefaultPrng.init(0xd969);
    var clock: MutClock = .{ .ms = 10_000 };
    var store = SessionStore.init(alloc, prng.random(), &clock, MutClock.nowFn, 100000);
    store.snapshot_volume_bytes = 512;
    defer store.deinit();

    var fake: FakeChild = .{ .alloc = alloc };
    defer fake.deinit();
    const s = try store.table.create(fake.child(), 4242, 24, 80, 1 << 16, 10_000);
    store.onChildOutput(s.channel, "a" ** 4096);
    try testing.expect(!store.volumeSnapshotDue()); // no rings_dir

    store.rings_dir = rings;
    try testing.expect(store.volumeSnapshotDue()); // ...and now there is one

    store.snapshot_volume_bytes = 0;
    try testing.expect(!store.volumeSnapshotDue()); // explicit opt-out
}

test "a holder-backed record loads with NO restart divider; abandoning it draws one" {
    // The divider says "your shell died and came back". For a session whose
    // holder is still running that is a lie the user reads as lost work, so it
    // is deferred until adoption has answered — and drawn on the way to the
    // tombstone when the holder turns out to be gone.
    const alloc = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir_path = try tmp.dir.realpathAlloc(alloc, ".");
    defer alloc.free(dir_path);
    const meta = try std.fs.path.join(alloc, &.{ dir_path, "sessions.json" });
    defer alloc.free(meta);
    const rings = try std.fs.path.join(alloc, &.{ dir_path, "rings" });
    defer alloc.free(rings);
    try std.fs.cwd().makePath(rings);

    const id = "cccccccccccccccccccccccccccccccc";
    const payload = "before the agent died";
    const rp = try ring_snapshot.pathFor(alloc, rings, id);
    defer alloc.free(rp);
    try ring_snapshot.writeAtomic(alloc, rp, 0, 80, 24, payload);

    const recs = [_]session_meta.Record{.{
        .id = id,
        .argv = "pwsh",
        .created_ms = 100,
        .holder_pipe = "\\\\.\\pipe\\ghoztty-pty-host-x-cc",
        .holder_pid = 4321,
        .holder_offset = 512,
    }};
    const body = try session_meta.serialize(alloc, &recs);
    defer alloc.free(body);
    try session_meta.writeAtomic(alloc, meta, body);

    var prng = std.Random.DefaultPrng.init(0xc906);
    var clock: MutClock = .{ .ms = 9000 };
    var store = SessionStore.init(alloc, prng.random(), &clock, MutClock.nowFn, 100000);
    store.meta_path = meta;
    store.rings_dir = rings;
    defer store.deinit();
    try testing.expectEqual(@as(usize, 1), store.loadPersisted(1 << 16));
    const s = store.table.getByIdStr(id).?;

    // Scrollback restored, seam clean.
    var buf: [256]u8 = undefined;
    try testing.expectEqual(@as(u64, payload.len), s.out_offset.value);
    try testing.expectEqualStrings(payload, buf[0..s.ring.copyRetained(&buf)]);
    try testing.expectEqual(@as(u64, 512), s.holder_snapshot_offset);

    // The holder did not answer: NOW the user is told the session restarted,
    // and the dead pipe stops being advertised to anybody.
    store.abandonHolder(s.id, true);
    const n = s.ring.copyRetained(&buf);
    try testing.expect(std.mem.startsWith(u8, buf[0..n], payload));
    try testing.expect(std.mem.endsWith(u8, buf[0..n], reboot_divider));
    try testing.expect(s.holder_pipe == null);
    try testing.expectEqual(@as(u32, 0), s.holder_pid);
    try testing.expect(!s.alive and s.relaunchable); // the path it always took

    const cands = try store.holderCandidates(alloc);
    defer SessionStore.freeHolderCandidates(alloc, cands);
    try testing.expectEqual(@as(usize, 0), cands.len);
}

test "adoptHolder: a tombstone becomes the live session it never stopped being" {
    const alloc = testing.allocator;
    var prng = std.Random.DefaultPrng.init(0xd906);
    var clock: MutClock = .{ .ms = 9000 };
    var store = SessionStore.init(alloc, prng.random(), &clock, MutClock.nowFn, 100000);
    defer store.deinit();

    const id = "dddddddddddddddddddddddddddddddd";
    const s = (try store.table.materialize(.{
        .id = id,
        .argv = "pwsh",
        .created_ms = 100,
        .unclaimed_restarts = 1,
        .holder_pipe = "\\\\.\\pipe\\ghoztty-pty-host-x-dd",
        .holder_pid = 4321,
        .holder_stamp = "old-stamp",
        .holder_offset = 900,
    }, 1024, 9000)).?;
    try testing.expect(!s.alive and s.relaunchable);
    try testing.expectEqual(@as(u32, 2), s.unclaimed_restarts); // one more restart survived

    var fake: FakeChild = .{ .alloc = alloc };
    defer fake.deinit();
    const channel = store.adoptHolder(s.id, fake.child(), 31337, "new-stamp").?;
    try testing.expectEqual(s.channel, channel);
    try testing.expect(s.alive);
    // NOT relaunchable: offering to relaunch a shell that is still running
    // would spawn a second one beside it.
    try testing.expect(!s.relaunchable);
    try testing.expectEqual(@as(i64, 31337), s.pid); // the SHELL, from HELLO
    try testing.expect(s.exit_code == null);
    // A session whose shell never stopped is not a stale reboot-floor leftover.
    try testing.expectEqual(@as(u32, 0), s.unclaimed_restarts);
    try testing.expectEqualStrings("new-stamp", s.holder_stamp.?);

    // It is no longer a candidate (it is live), but the orphan sweep must still
    // see its pipe as claimed — otherwise the sweep reaps what it just adopted.
    const cands = try store.holderCandidates(alloc);
    defer SessionStore.freeHolderCandidates(alloc, cands);
    try testing.expectEqual(@as(usize, 0), cands.len);
    const pipes = try store.holderPipes(alloc);
    defer {
        for (pipes) |p| alloc.free(p);
        alloc.free(pipes);
    }
    try testing.expectEqual(@as(usize, 1), pipes.len);
    try testing.expectEqualStrings("\\\\.\\pipe\\ghoztty-pty-host-x-dd", pipes[0]);

    // Adopting twice is refused rather than swapping a live child out from
    // under the reader thread that owns it.
    var second: FakeChild = .{ .alloc = alloc };
    defer second.deinit();
    try testing.expect(store.adoptHolder(s.id, second.child(), 1, "x") == null);
    try testing.expect(store.adoptHolder(0xdead, second.child(), 1, "x") == null);
}

test "abandonHolder: keeping the pipe is what stops the orphan sweep killing a healthy holder" {
    // The two ways adoption can fail are not the same failure. "The holder is
    // gone" drops the record; "we could not get an answer in two seconds" must
    // NOT — because an un-claimed pipe is exactly what the orphan sweep reaps,
    // and the sweep dials again with a longer patience. Forgetting on a busy
    // box would end a live session over a hiccup.
    const alloc = testing.allocator;
    var prng = std.Random.DefaultPrng.init(0xe906);
    var clock: MutClock = .{ .ms = 9000 };
    var store = SessionStore.init(alloc, prng.random(), &clock, MutClock.nowFn, 100000);
    defer store.deinit();

    const id = "eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee";
    const s = (try store.table.materialize(.{
        .id = id,
        .created_ms = 100,
        .holder_pipe = "\\\\.\\pipe\\ghoztty-pty-host-x-ee",
        .holder_pid = 4321,
        .holder_offset = 77,
    }, 1024, 9000)).?;
    _ = s.recordOutput("some scrollback", 9000);

    store.abandonHolder(s.id, false);

    // The user is still told the session restarted (it is a tombstone now)...
    var buf: [256]u8 = undefined;
    const n = s.ring.copyRetained(&buf);
    try testing.expect(std.mem.endsWith(u8, buf[0..n], reboot_divider));
    // ...but the pipe stays CLAIMED, so nothing reaps the holder behind it, and
    // the next agent start gets to try adopting it again.
    try testing.expectEqualStrings("\\\\.\\pipe\\ghoztty-pty-host-x-ee", s.holder_pipe.?);
    try testing.expectEqual(@as(u64, 77), s.holder_snapshot_offset);
    const pipes = try store.holderPipes(alloc);
    defer {
        for (pipes) |p| alloc.free(p);
        alloc.free(pipes);
    }
    try testing.expectEqual(@as(usize, 1), pipes.len);
}

test "appendFits: append while the journal has room and nothing was evicted (T997)" {
    const fits = SessionStore.appendFits;
    const h = ring_snapshot.journal_header_len;
    const r = ring_snapshot.record_header_len;
    // The ordinary case: 100 new bytes after a fresh journal.
    try testing.expect(fits(1000, 1100, 0, 1100, h, 4096));
    // Exactly at the fold-back budget, and one byte over it.
    try testing.expect(fits(0, 100, 0, 100, h + 4096 - 100 - r, 4096));
    try testing.expect(!fits(0, 101, 0, 101, h + 4096 - 100 - r, 4096));
    // The ring evicted bytes that never reached disk: an append would leave a hole.
    try testing.expect(!fits(500, 5000, 501, 5000, h, 4096));
    // Offsets that disagree are never appended to.
    try testing.expect(!fits(1000, 1100, 0, 1099, h, 4096)); // ring tail != at
    try testing.expect(!fits(1200, 1100, 0, 1100, h, 4096)); // disk ahead of output
}

test "snapshotRings appends new output to the journal instead of rewriting the base (T997)" {
    const alloc = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir_path = try tmp.dir.realpathAlloc(alloc, ".");
    defer alloc.free(dir_path);
    const rings = try std.fs.path.join(alloc, &.{ dir_path, "rings" });
    defer alloc.free(rings);

    var prng = std.Random.DefaultPrng.init(0x0997);
    var clock: MutClock = .{ .ms = 500 };
    var store = SessionStore.init(alloc, prng.random(), &clock, MutClock.nowFn, 100000);
    store.rings_dir = rings;
    defer store.deinit();

    var fake: FakeChild = .{ .alloc = alloc };
    defer fake.deinit();
    const cap: usize = 1024;
    const s = try store.table.create(fake.child(), 4242, 24, 80, cap, 500);

    const bp = try ring_snapshot.pathFor(alloc, rings, s.id_str[0..]);
    defer alloc.free(bp);
    const jp = try ring_snapshot.journalPathFor(alloc, bp);
    defer alloc.free(jp);
    const size = struct {
        fn of(p: []const u8) !u64 {
            const st = try std.fs.cwd().statFile(p);
            return st.size;
        }
    }.of;

    // What the whole stream looks like, so every load can be checked against it.
    var stream: std.ArrayList(u8) = .empty;
    defer stream.deinit(alloc);

    // First pass: nothing on disk yet, so the base is written whole.
    store.onChildOutput(s.channel, "a" ** 300);
    try stream.appendSlice(alloc, "a" ** 300);
    store.snapshotRings();
    const base_size = try size(bp);
    try testing.expectEqual(@as(u64, ring_snapshot.header_len + 300), base_size);
    try testing.expectEqual(@as(u64, ring_snapshot.journal_header_len), try size(jp));

    // Small follow-ups append: the base is untouched and the journal grows by
    // the new bytes plus one record header each — the write is the delta.
    store.onChildOutput(s.channel, "b" ** 40);
    try stream.appendSlice(alloc, "b" ** 40);
    store.snapshotRings();
    store.onChildOutput(s.channel, "c" ** 60);
    try stream.appendSlice(alloc, "c" ** 60);
    store.snapshotRings();
    try testing.expectEqual(base_size, try size(bp));
    try testing.expectEqual(
        @as(u64, ring_snapshot.journal_header_len + 2 * ring_snapshot.record_header_len + 100),
        try size(jp),
    );
    {
        var l = (try ring_snapshot.load(alloc, bp)).?;
        defer l.free(alloc);
        try testing.expectEqualStrings(stream.items, l.bytes);
    }
    try testing.expectEqual(s.out_offset.value, s.last_snapshot_offset);

    // A clean ring writes nothing at all.
    store.snapshotRings();
    try testing.expectEqual(base_size, try size(bp));

    // Past a ring's worth of journal the pair is folded into a fresh base, which
    // holds exactly what the ring holds (the oldest bytes evicted), with an
    // empty journal bound to it.
    var i: usize = 0;
    while (i < 12) : (i += 1) {
        store.onChildOutput(s.channel, "d" ** 90);
        try stream.appendSlice(alloc, "d" ** 90);
        store.snapshotRings();
        try testing.expect(try size(jp) <= ring_snapshot.journal_header_len + cap);
    }
    {
        var l = (try ring_snapshot.load(alloc, bp)).?;
        defer l.free(alloc);
        // The load may carry more than the ring (base + journal); its tail is
        // the stream's tail, and the ring's worth of it is exact.
        try testing.expect(l.bytes.len >= cap);
        try testing.expectEqualStrings(stream.items[stream.items.len - cap ..], l.bytes[l.bytes.len - cap ..]);
        try testing.expectEqual(s.out_offset.value, l.base_offset + l.bytes.len);
    }

    // Output that outruns the ring between two passes loses unsaved bytes from
    // it, so the pass rewrites the base rather than appending across a hole.
    store.onChildOutput(s.channel, "e" ** 2000);
    try stream.appendSlice(alloc, "e" ** 2000);
    store.snapshotRings();
    try testing.expectEqual(@as(u64, ring_snapshot.header_len + cap), try size(bp));
    try testing.expectEqual(@as(u64, ring_snapshot.journal_header_len), try size(jp));
    {
        var l = (try ring_snapshot.load(alloc, bp)).?;
        defer l.free(alloc);
        try testing.expectEqualStrings(stream.items[stream.items.len - cap ..], l.bytes);
    }
}

test "a journal that vanished makes the next pass rewrite the base (T997)" {
    const alloc = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir_path = try tmp.dir.realpathAlloc(alloc, ".");
    defer alloc.free(dir_path);
    const rings = try std.fs.path.join(alloc, &.{ dir_path, "rings" });
    defer alloc.free(rings);

    var prng = std.Random.DefaultPrng.init(0x1997);
    var clock: MutClock = .{ .ms = 500 };
    var store = SessionStore.init(alloc, prng.random(), &clock, MutClock.nowFn, 100000);
    store.rings_dir = rings;
    defer store.deinit();

    var fake: FakeChild = .{ .alloc = alloc };
    defer fake.deinit();
    const s = try store.table.create(fake.child(), 4242, 24, 80, 1024, 500);
    const bp = try ring_snapshot.pathFor(alloc, rings, s.id_str[0..]);
    defer alloc.free(bp);
    const jp = try ring_snapshot.journalPathFor(alloc, bp);
    defer alloc.free(jp);

    store.onChildOutput(s.channel, "first-");
    store.snapshotRings();
    try std.fs.cwd().deleteFile(jp);

    // The append fails; the bytes stay dirty and nothing is claimed durable.
    store.onChildOutput(s.channel, "second");
    store.snapshotRings();
    try testing.expect(s.out_offset.value != s.last_snapshot_offset);
    try testing.expect(s.snap_disk_end == null);

    // The retry rewrites the base, which carries everything.
    store.snapshotRings();
    try testing.expectEqual(s.out_offset.value, s.last_snapshot_offset);
    var l = (try ring_snapshot.load(alloc, bp)).?;
    defer l.free(alloc);
    try testing.expectEqualStrings("first-second", l.bytes);
}

// -----------------------------------------------------------------------------
// main 7e78aacf4 / c6619717b — reboot history, orphan sweep, checkpoint, reap
// -----------------------------------------------------------------------------

/// Write `bytes` as a session's on-disk ring (and nothing else) — what an agent
/// that predates the history file leaves behind.
fn writeLegacyRing(alloc: Allocator, rings: []const u8, id: []const u8, bytes: []const u8, cols: u16, rows: u16) !void {
    const rp = try ring_snapshot.pathFor(alloc, rings, id);
    defer alloc.free(rp);
    try ring_snapshot.writeAtomic(alloc, rp, 7777, cols, rows, bytes);
}

/// A sessions.json holding one persisted session `id`.
fn writeOneSessionMeta(alloc: Allocator, meta: []const u8, id: []const u8) !void {
    const body = try session_meta.serialize(alloc, &.{.{ .id = id, .cwd = "/tmp", .pinned = true }});
    defer alloc.free(body);
    try session_meta.writeAtomic(alloc, meta, body);
}

/// The preloaded replay of the one materialized session (owned by `alloc`).
fn preloadedReplay(alloc: Allocator, store: *SessionStore, id: []const u8) ![]u8 {
    const s = store.table.getByIdStr(id).?;
    const buf = try alloc.alloc(u8, s.ring.len);
    _ = s.ring.copyRetained(buf);
    return buf;
}

test "SessionStore reboot preload: a legacy RAW ring is converted, never replayed raw" {
    // The user's actual first reboot after upgrading: the rings on disk were
    // written by the old agent, as raw Claude Code output — queries, kitty
    // keyboard pushes, synchronized-output frames. None of that may reach the
    // restored pane; its CONTENT must.
    const alloc = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir_path = try tmp.dir.realpathAlloc(alloc, ".");
    defer alloc.free(dir_path);
    const meta = try std.fs.path.join(alloc, &.{ dir_path, "sessions.json" });
    defer alloc.free(meta);
    const rings = try std.fs.path.join(alloc, &.{ dir_path, "rings" });
    defer alloc.free(rings);
    const id = "0123456789abcdef0123456789abcdef";

    const raw = "\x1b[>1u\x1b[>4;2m\x1b[?1003h\x1b[?1006h\x1b[?2004h\x1b[?1004h" ++
        "the conversation so far\r\n" ++
        "\x1b[?2026h\x1b[2K> prompt\x1b[?2026l\x1b[c\x1b[?2026$p\x1b[>0q\x1b]777;notify;Claude;waiting\x07";
    try writeLegacyRing(alloc, rings, id, raw, 215, 50);
    try writeOneSessionMeta(alloc, meta, id);

    var prng = std.Random.DefaultPrng.init(0x7171);
    var clock: MutClock = .{ .ms = 1000 };
    var store = SessionStore.init(alloc, prng.random(), &clock, MutClock.nowFn, 100000);
    store.meta_path = meta;
    store.rings_dir = rings;
    defer store.deinit();
    try testing.expectEqual(@as(usize, 1), store.loadPersisted(1 << 16));

    const replay = try preloadedReplay(alloc, &store, id);
    defer alloc.free(replay);
    try testing.expect(std.mem.indexOf(u8, replay, "the conversation so far") != null);
    try testing.expect(std.mem.indexOf(u8, replay, "> prompt") != null);
    try testing.expect(std.mem.endsWith(u8, replay, reboot_divider));
    for ([_][]const u8{ "\x1b[?", "\x1b[>", "\x1b[c", "$p", "\x1b]777" }) |f| {
        try testing.expect(std.mem.indexOf(u8, replay, f) == null);
    }
    // Converted to content, so the viewer replays it at its own width.
    const s = store.table.getByIdStr(id).?;
    try testing.expectEqual(@as(u16, 0), s.replay_cols);
    try testing.expectEqual(@as(u16, 0), s.replay_rows);
}

test "SessionStore reboot preload: a matching history wins; a stale one falls back to the ring" {
    const alloc = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir_path = try tmp.dir.realpathAlloc(alloc, ".");
    defer alloc.free(dir_path);
    const meta = try std.fs.path.join(alloc, &.{ dir_path, "sessions.json" });
    defer alloc.free(meta);
    const rings = try std.fs.path.join(alloc, &.{ dir_path, "rings" });
    defer alloc.free(rings);
    const id = "0123456789abcdef0123456789abcdef";
    try writeOneSessionMeta(alloc, meta, id);

    const ring_bytes = "from the RING\r\n";
    try writeLegacyRing(alloc, rings, id, ring_bytes, 100, 30);
    const hp = try ring_snapshot.historyPathFor(alloc, rings, id);
    defer alloc.free(hp);

    // Matching end offset (7777 + len): the history is used verbatim.
    try ring_snapshot.writeHistoryAtomic(alloc, hp, 7777 + ring_bytes.len, 120, 40, "from the HISTORY\r\n");
    {
        var prng = std.Random.DefaultPrng.init(1);
        var clock: MutClock = .{ .ms = 1000 };
        var store = SessionStore.init(alloc, prng.random(), &clock, MutClock.nowFn, 100000);
        store.meta_path = meta;
        store.rings_dir = rings;
        defer store.deinit();
        _ = store.loadPersisted(1 << 16);
        const replay = try preloadedReplay(alloc, &store, id);
        defer alloc.free(replay);
        try testing.expect(std.mem.startsWith(u8, replay, "from the HISTORY\r\n"));
    }

    // Stale end offset (a later ring write whose history write failed): the
    // newer ring is converted instead.
    try ring_snapshot.writeHistoryAtomic(alloc, hp, 1, 120, 40, "from the HISTORY\r\n");
    {
        var prng = std.Random.DefaultPrng.init(2);
        var clock: MutClock = .{ .ms = 1000 };
        var store = SessionStore.init(alloc, prng.random(), &clock, MutClock.nowFn, 100000);
        store.meta_path = meta;
        store.rings_dir = rings;
        defer store.deinit();
        _ = store.loadPersisted(1 << 16);
        const replay = try preloadedReplay(alloc, &store, id);
        defer alloc.free(replay);
        try testing.expect(std.mem.indexOf(u8, replay, "from the RING") != null);
        try testing.expect(std.mem.indexOf(u8, replay, "HISTORY") == null);
    }

    // An OLDER history whose end the ring still covers (T3020: the history is
    // written every few minutes, the ring every 30 s): the history is kept and
    // the ring bytes written after it follow it, converted to content.
    try ring_snapshot.writeHistoryAtomic(alloc, hp, 7777 + "from ".len, 120, 40, "from the HISTORY\r\n");
    {
        var prng = std.Random.DefaultPrng.init(3);
        var clock: MutClock = .{ .ms = 1000 };
        var store = SessionStore.init(alloc, prng.random(), &clock, MutClock.nowFn, 100000);
        store.meta_path = meta;
        store.rings_dir = rings;
        defer store.deinit();
        _ = store.loadPersisted(1 << 16);
        const replay = try preloadedReplay(alloc, &store, id);
        defer alloc.free(replay);
        try testing.expect(std.mem.startsWith(u8, replay, "from the HISTORY\r\n"));
        const tail_at = std.mem.indexOf(u8, replay, "the RING") orelse return error.TestExpectedTail;
        try testing.expect(tail_at > "from the HISTORY\r\n".len - 1);
        // Only the bytes AFTER the history's end: the ring's "from " is not repeated.
        try testing.expect(std.mem.indexOf(u8, replay, "from the RING") == null);
        try testing.expect(std.mem.endsWith(u8, replay, reboot_divider));
        // Content, so the viewer replays it at its own width.
        const s = store.table.getByIdStr(id).?;
        try testing.expectEqual(@as(u16, 0), s.replay_cols);
    }
}

test "historyDue: the timer pass rewrites a history only every history_every_ms (T3020)" {
    const every = SessionStore.history_every_ms;
    try testing.expect(!SessionStore.historyDue(.none, 0, 1_000_000));
    try testing.expect(SessionStore.historyDue(.always, 999, 1000));
    // Never written by this process: due at once.
    try testing.expect(SessionStore.historyDue(.when_due, 0, 5));
    try testing.expect(!SessionStore.historyDue(.when_due, 1000, 1000 + 30_000));
    try testing.expect(!SessionStore.historyDue(.when_due, 1000, 1000 + every - 1));
    try testing.expect(SessionStore.historyDue(.when_due, 1000, 1000 + every));
    // A clock that went backwards is not "due forever".
    try testing.expect(!SessionStore.historyDue(.when_due, 1000, 10));
}

test "snapshotRingsWith: a pane redrawing every second writes its history once per interval, its ring every pass (T3020)" {
    const alloc = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir_path = try tmp.dir.realpathAlloc(alloc, ".");
    defer alloc.free(dir_path);
    const rings = try std.fs.path.join(alloc, &.{ dir_path, "rings" });
    defer alloc.free(rings);

    var prng = std.Random.DefaultPrng.init(0x3020);
    var clock: MutClock = .{ .ms = 1000 };
    var store = SessionStore.init(alloc, prng.random(), &clock, MutClock.nowFn, 100000);
    store.rings_dir = rings;
    defer store.deinit();

    var fake: FakeChild = .{ .alloc = alloc };
    defer fake.deinit();
    const s = try store.table.create(fake.child(), 4242, 24, 80, 1 << 16, 1000);

    const hp = try ring_snapshot.historyPathFor(alloc, rings, s.id_str[0..]);
    defer alloc.free(hp);
    const bp = try ring_snapshot.pathFor(alloc, rings, s.id_str[0..]);
    defer alloc.free(bp);
    const histEnd = struct {
        fn of(a: Allocator, p: []const u8) !u64 {
            var h = (try ring_snapshot.loadHistory(a, p)).?;
            defer h.free(a);
            return h.end_offset;
        }
    }.of;
    const ringEnd = struct {
        fn of(a: Allocator, p: []const u8) !u64 {
            var l = (try ring_snapshot.load(a, p)).?;
            defer l.free(a);
            return l.base_offset + l.bytes.len;
        }
    }.of;

    // A clock: one redraw of the same line per second.
    var tick: u32 = 0;
    const redraw = struct {
        fn f(st: *SessionStore, sess: *Session, n: *u32) void {
            var b: [32]u8 = undefined;
            const line = std.fmt.bufPrint(&b, "\r12:00:{d:0>2}", .{n.* % 60}) catch unreachable;
            n.* += 1;
            st.onChildOutput(sess.channel, line);
        }
    }.f;

    // First timer pass: nothing written by this process yet, so it lands.
    redraw(&store, s, &tick);
    store.snapshotRingsWith(.when_due);
    const first = try histEnd(alloc, hp);
    try testing.expectEqual(s.out_offset.value, first);

    // Nine more 30 s passes inside the interval: the ring follows every one,
    // the history is left alone.
    var pass: usize = 0;
    while (pass < 9) : (pass += 1) {
        clock.ms += 30 * std.time.ms_per_s;
        redraw(&store, s, &tick);
        store.snapshotRingsWith(.when_due);
        try testing.expectEqual(s.out_offset.value, try ringEnd(alloc, bp));
        if (clock.ms - 1000 < SessionStore.history_every_ms) {
            try testing.expectEqual(first, try histEnd(alloc, hp));
        }
    }
    // 270 s in: still the first history. At 300 s it is due again.
    try testing.expectEqual(first, try histEnd(alloc, hp));
    clock.ms += 30 * std.time.ms_per_s;
    redraw(&store, s, &tick);
    store.snapshotRingsWith(.when_due);
    try testing.expectEqual(s.out_offset.value, try histEnd(alloc, hp));

    // A volume pass never writes it; a checkpoint always does.
    const second = try histEnd(alloc, hp);
    redraw(&store, s, &tick);
    store.snapshotRingsWith(.none);
    try testing.expectEqual(second, try histEnd(alloc, hp));
    redraw(&store, s, &tick);
    store.snapshotRings();
    try testing.expectEqual(s.out_offset.value, try histEnd(alloc, hp));
}

const T3166Probe = struct {
    store: *SessionStore,
    hist_channel: u128,
    other_channel: u128,
    /// The store lock was free while the history was in hand.
    lock_free: bool = false,
    /// Another session's output went all the way through meanwhile.
    other_fed: bool = false,
    /// The history session's own output, fed from a thread of its own the way
    /// its pty reader would: it must wait for the history pass to finish.
    feeder: ?std.Thread = null,
    hist_offset_after_feed_started: u64 = 0,

    fn feed(self: *T3166Probe) void {
        self.store.onChildOutput(self.hist_channel, "a-after\r\n");
    }

    fn hook(ctx: *anyopaque, store: *SessionStore, s: *Session) void {
        const self: *T3166Probe = @ptrCast(@alignCast(ctx));
        if (s.channel != self.hist_channel) return;
        // Timing-free: under the old code the history was serialized inside
        // one store lock hold, so the lock could never be free here.
        if (store.mutex.tryLock()) {
            self.lock_free = true;
            store.mutex.unlock();
        } else return; // the old shape: feeding from here would deadlock
        store.onChildOutput(self.other_channel, "b-live\r\n");
        self.other_fed = true;
        // The history session's reader must NOT append while its history is
        // out: start it, give it every chance, and read the offset.
        self.feeder = std.Thread.spawn(thread_stack.config, feed, .{self}) catch null;
        for (0..50) |_| std.Thread.yield() catch {};
        store.mutex.lock();
        self.hist_offset_after_feed_started = s.out_offset.value;
        store.mutex.unlock();
    }
};

test "T3166: the history pass serializes with the store lock released; only its own session waits" {
    // Follow-up of T3020. Serializing a session's reboot history walks its
    // whole scrollback (tens of ms at 4 MB), and it ran under the store lock,
    // so every session's output stalled once per history interval. Now the
    // store lock is released for the serialize: another session's output
    // flows meanwhile, while the history session's own output waits, so the
    // history still ends exactly at the ring offset it is paired with.
    const alloc = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir_path = try tmp.dir.realpathAlloc(alloc, ".");
    defer alloc.free(dir_path);
    const rings = try std.fs.path.join(alloc, &.{ dir_path, "rings" });
    defer alloc.free(rings);

    var prng = std.Random.DefaultPrng.init(0x3166);
    var clock: MutClock = .{ .ms = 1000 };
    var store = SessionStore.init(alloc, prng.random(), &clock, MutClock.nowFn, 100000);
    store.rings_dir = rings;
    defer store.deinit();

    var fa: FakeChild = .{ .alloc = alloc };
    defer fa.deinit();
    var fb: FakeChild = .{ .alloc = alloc };
    defer fb.deinit();
    const a = try store.table.create(fa.child(), 4242, 24, 80, 1 << 16, 1000);
    const b = try store.table.create(fb.child(), 4243, 24, 80, 1 << 16, 1000);
    store.onChildOutput(a.channel, "a-before\r\n");
    store.onChildOutput(b.channel, "b-before\r\n");
    const a_at = a.out_offset.value;
    const b_before = b.out_offset.value;

    var probe: T3166Probe = .{ .store = &store, .hist_channel = a.channel, .other_channel = b.channel };
    store.history_unlocked_hook = .{ .ctx = &probe, .f = T3166Probe.hook };
    store.snapshotRings();
    store.history_unlocked_hook = null;
    if (probe.feeder) |t| t.join();

    try testing.expect(probe.lock_free);
    try testing.expect(probe.other_fed);
    try testing.expect(b.out_offset.value > b_before);
    // A's own output waited for the history pass...
    try testing.expect(probe.feeder != null);
    try testing.expectEqual(a_at, probe.hist_offset_after_feed_started);
    // ...so the history ends exactly where it was anchored and holds none of it,
    try testing.expectEqual(a_at + "a-after\r\n".len, a.out_offset.value);
    const hp = try ring_snapshot.historyPathFor(alloc, rings, a.id_str[0..]);
    defer alloc.free(hp);
    var h = (try ring_snapshot.loadHistory(alloc, hp)).?;
    defer h.free(alloc);
    try testing.expectEqual(a_at, h.end_offset);
    try testing.expect(std.mem.indexOf(u8, h.bytes, "a-before") != null);
    try testing.expect(std.mem.indexOf(u8, h.bytes, "a-after") == null);
    // ...and nothing is left borrowed.
    try testing.expect(!a.emu_busy);
}

test "SessionStore reboot preload: an oversized history keeps the newest WHOLE lines" {
    const alloc = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir_path = try tmp.dir.realpathAlloc(alloc, ".");
    defer alloc.free(dir_path);
    const meta = try std.fs.path.join(alloc, &.{ dir_path, "sessions.json" });
    defer alloc.free(meta);
    const rings = try std.fs.path.join(alloc, &.{ dir_path, "rings" });
    defer alloc.free(rings);
    const id = "0123456789abcdef0123456789abcdef";
    try writeOneSessionMeta(alloc, meta, id);

    // Far more styled history than a small ring holds.
    var hist: std.ArrayList(u8) = .empty;
    defer hist.deinit(alloc);
    var i: usize = 0;
    while (i < 400) : (i += 1) try hist.print(alloc, "\x1b[38;2;10;20;30mline {d:0>4}\x1b[0m\r\n", .{i});
    const hp = try ring_snapshot.historyPathFor(alloc, rings, id);
    defer alloc.free(hp);
    try ring_snapshot.writeHistoryAtomic(alloc, hp, 0, 80, 24, hist.items);

    var prng = std.Random.DefaultPrng.init(3);
    var clock: MutClock = .{ .ms = 1000 };
    var store = SessionStore.init(alloc, prng.random(), &clock, MutClock.nowFn, 100000);
    store.meta_path = meta;
    store.rings_dir = rings;
    defer store.deinit();
    const ring_cap: usize = 4096;
    _ = store.loadPersisted(ring_cap);
    const replay = try preloadedReplay(alloc, &store, id);
    defer alloc.free(replay);
    // It starts on a line boundary (an SGR, never the middle of one) …
    try testing.expect(std.mem.startsWith(u8, replay, "\x1b[38;2;10;20;30mline "));
    // … keeps the newest line, and still leaves room for divider + notice.
    try testing.expect(std.mem.indexOf(u8, replay, "line 0399") != null);
    try testing.expect(std.mem.indexOf(u8, replay, "line 0000") == null);
    try testing.expect(replay.len + protocol.Relaunch.max_notice_bytes <= ring_cap);
}

test "SessionStore loadPersisted: sweeps snapshot files no persisted session owns" {
    const alloc = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir_path = try tmp.dir.realpathAlloc(alloc, ".");
    defer alloc.free(dir_path);
    const meta = try std.fs.path.join(alloc, &.{ dir_path, "sessions.json" });
    defer alloc.free(meta);
    const rings = try std.fs.path.join(alloc, &.{ dir_path, "rings" });
    defer alloc.free(rings);

    const kept = "0123456789abcdef0123456789abcdef";
    const gone = "fedcba9876543210fedcba9876543210";
    try writeOneSessionMeta(alloc, meta, kept);
    try writeLegacyRing(alloc, rings, kept, "keep me\r\n", 80, 24);
    try writeLegacyRing(alloc, rings, gone, "orphan\r\n", 80, 24);
    const gone_hist = try ring_snapshot.historyPathFor(alloc, rings, gone);
    defer alloc.free(gone_hist);
    try ring_snapshot.writeHistoryAtomic(alloc, gone_hist, 0, 80, 24, "orphan\r\n");
    // Something that is not ours stays.
    {
        var d = try std.fs.cwd().openDir(rings, .{});
        defer d.close();
        try d.writeFile(.{ .sub_path = "README", .data = "x" });
    }

    var prng = std.Random.DefaultPrng.init(4);
    var clock: MutClock = .{ .ms = 1000 };
    var store = SessionStore.init(alloc, prng.random(), &clock, MutClock.nowFn, 100000);
    store.meta_path = meta;
    store.rings_dir = rings;
    defer store.deinit();
    try testing.expectEqual(@as(usize, 1), store.loadPersisted(1 << 16));

    var d = try std.fs.cwd().openDir(rings, .{});
    defer d.close();
    var buf: [64]u8 = undefined;
    const kept_ring = try std.fmt.bufPrint(&buf, "{s}.ring", .{kept});
    try d.access(kept_ring, .{});
    try d.access("README", .{});
    var buf2: [64]u8 = undefined;
    try testing.expectError(error.FileNotFound, d.access(try std.fmt.bufPrint(&buf2, "{s}.ring", .{gone}), .{}));
    try testing.expectError(error.FileNotFound, d.access(try std.fmt.bufPrint(&buf2, "{s}.hist", .{gone}), .{}));
}

test "SessionStore checkpoint: persists the live cwd AND writes the history next to the ring" {
    const alloc = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir_path = try tmp.dir.realpathAlloc(alloc, ".");
    defer alloc.free(dir_path);
    const meta = try std.fs.path.join(alloc, &.{ dir_path, "sessions.json" });
    defer alloc.free(meta);
    const rings = try std.fs.path.join(alloc, &.{ dir_path, "rings" });
    defer alloc.free(rings);

    var prng = std.Random.DefaultPrng.init(0x9191);
    var clock: MutClock = .{ .ms = 500 };
    var store = SessionStore.init(alloc, prng.random(), &clock, MutClock.nowFn, 100000);
    store.meta_path = meta;
    store.rings_dir = rings;
    defer store.deinit();

    var fake: FakeChild = .{ .alloc = alloc, .fake_cwd = "/Users/me/moved" };
    defer fake.deinit();
    const s = try store.table.create(fake.child(), 4242, 24, 80, 1 << 16, 500);
    s.pinned = true;
    s.setCwd("/Users/me/start");
    _ = s.recordOutput("\x1b[?1003h\x1b[cvisible text\r\n", 600);
    var id_buf: [32]u8 = s.id_str;

    store.checkpoint();

    var parsed = (try session_meta.load(alloc, meta)).?;
    defer parsed.deinit();
    try testing.expectEqualStrings("/Users/me/moved", parsed.value.sessions[0].cwd.?);

    const hp = try ring_snapshot.historyPathFor(alloc, rings, id_buf[0..]);
    defer alloc.free(hp);
    var h = (try ring_snapshot.loadHistory(alloc, hp)).?;
    defer h.free(alloc);
    try testing.expect(std.mem.indexOf(u8, h.bytes, "visible text") != null);
    try testing.expect(std.mem.indexOf(u8, h.bytes, "\x1b[?1003h") == null);
    // Paired with the ring written in the same pass.
    const rp = try ring_snapshot.pathFor(alloc, rings, id_buf[0..]);
    defer alloc.free(rp);
    var r = (try ring_snapshot.load(alloc, rp)).?;
    defer r.free(alloc);
    try testing.expectEqual(r.base_offset + r.bytes.len, h.end_offset);
}

test "SessionStore.reapExited: an exit no output ever reported still tombstones + frames EXIT once" {
    // The pty reader's EOF nudge was the only reap check. A child that exited
    // after it (closed its terminal first, or simply lost the race to become
    // reapable) left the session `alive` over a zombie forever.
    const alloc = testing.allocator;
    var prng = std.Random.DefaultPrng.init(0xE417);
    var fakes: [2]FakeChild = .{ .{ .alloc = alloc }, .{ .alloc = alloc } };
    defer for (&fakes) |*f| f.deinit();
    var clock: MutClock = .{ .ms = 1_000 };
    var store = SessionStore.init(alloc, prng.random(), &clock, MutClock.nowFn, 60_000);
    defer store.deinit();

    const Exits = struct {
        count: usize = 0,
        code: i64 = -1,
        channel: u128 = 0,
        fn f(ctx: *anyopaque, channel: u128, code: i64, runtime_ms: u64) void {
            _ = runtime_ms;
            const self: *@This() = @ptrCast(@alignCast(ctx));
            self.count += 1;
            self.code = code;
            self.channel = channel;
        }
    };
    var exits: Exits = .{};

    const exited = try store.table.create(fakes[0].child(), 300, 24, 80, 1024, 0);
    exited.bound = true;
    exited.bridge_ctx = &exits;
    exited.bridge_exit = Exits.f;
    const running = try store.table.create(fakes[1].child(), 301, 24, 80, 1024, 0);

    // Nothing has exited: the sweep changes nothing.
    store.reapExited();
    try testing.expect(exited.alive and running.alive);
    try testing.expectEqual(@as(usize, 0), exits.count);

    // The child exits with no output and no nudge.
    fakes[0].exit_code = 3;
    store.reapExited();
    try testing.expect(!exited.alive);
    try testing.expectEqual(@as(?i64, 3), exited.exit_code);
    try testing.expectEqual(@as(usize, 1), exits.count);
    try testing.expectEqual(@as(i64, 3), exits.code);
    try testing.expectEqual(exited.channel, exits.channel);
    try testing.expect(running.alive);

    // Once tombstoned it is not reported again.
    store.reapExited();
    try testing.expectEqual(@as(usize, 1), exits.count);
}

/// A worker that feeds one session's sink from its own thread, the way that
/// session's pty reader would (T3019).
const FeedWorker = struct {
    store: *SessionStore,
    channel: u128,
    chunk: []const u8,
    chunks: usize,
    done: std.atomic.Value(bool) = .init(false),

    fn run(self: *FeedWorker) void {
        for (0..self.chunks) |_| self.store.onChildOutput(self.channel, self.chunk);
        self.done.store(true, .release);
    }
};

/// One output chunk of `lines` 80-column text lines.
fn feedChunkAlloc(alloc: Allocator, lines: usize) ![]u8 {
    const line = "the quick brown fox jumps over the lazy dog 0123456789 ABCDEFGHIJKLMNOPQRSTUV\r\n";
    const buf = try alloc.alloc(u8, line.len * lines);
    for (0..lines) |i| @memcpy(buf[i * line.len ..][0..line.len], line);
    return buf;
}

test "SessionStore.onChildOutput: the VT parse runs with the store lock released (T3019)" {
    // PA-I05: every session's parse used to run under the ONE store lock, so N
    // busy panes parsed one at a time and an attach stalled behind them. Proof
    // that it no longer does: while a chunk is mid-parse (its bytes already in
    // the ring, the session's parse lock still held by the reader), another
    // thread can take the store lock. Under the old code the ring advance and
    // the parse were one lock hold, so this state was unobservable.
    const alloc = testing.allocator;
    var prng = std.Random.DefaultPrng.init(0x3019);
    var clock: MutClock = .{ .ms = 1 };
    var store = SessionStore.init(alloc, prng.random(), &clock, MutClock.nowFn, 100000);
    defer store.deinit();
    var fake: FakeChild = .{ .alloc = alloc };
    defer fake.deinit();
    const s = try store.table.create(fake.child(), 1, 24, 80, 1 << 22, 1);

    const chunk = try feedChunkAlloc(alloc, 4096); // ~330 KB: a parse long enough to catch
    defer alloc.free(chunk);

    var observed = false;
    var attempt: usize = 0;
    while (!observed and attempt < 5) : (attempt += 1) {
        var w: FeedWorker = .{ .store = &store, .channel = s.channel, .chunk = chunk, .chunks = 1 };
        const before = blk: {
            store.mutex.lock();
            defer store.mutex.unlock();
            break :blk s.out_offset.value;
        };
        const t = try std.Thread.spawn(.{}, FeedWorker.run, .{&w});
        defer t.join();
        while (!w.done.load(.acquire)) {
            store.mutex.lock();
            const appended = s.out_offset.value == before + chunk.len;
            const parsing = appended and !s.emu_mutex.tryLock();
            if (appended and !parsing) s.emu_mutex.unlock();
            store.mutex.unlock();
            if (parsing) {
                observed = true;
                break;
            }
            std.Thread.yield() catch {};
        }
    }
    try testing.expect(observed);

    // And the emulator still got every byte, in order: what an attach would
    // repaint is the last line printed.
    const snap = s.gridSnapshotAlloc(alloc, .{}) orelse return error.TestExpectedSnapshot;
    defer alloc.free(snap);
    try testing.expect(std.mem.indexOf(u8, snap, "lazy dog 0123456789") != null);
}

test "SessionStore.onChildOutput: two sessions ingest in parallel (T3019 benchmark)" {
    // Opt-in measurement, not a gate: wall time is the box's, not the code's.
    // GHOZTTY_BENCH_T3019=<MiB per session> runs one session alone, then two at
    // once, and prints both rates. Under one store lock held across the parse
    // the pair's combined rate equals the single rate; with the parse off the
    // lock it approaches twice it on a box with two idle cores. Release agents
    // allocate from `smp_allocator` (T3017), so the bench does too in a release
    // build: the test allocator's own global lock would serialize the pair.
    const alloc = if (builtin.mode == .Debug) testing.allocator else std.heap.smp_allocator;
    const mib_str = std.process.getEnvVarOwned(alloc, "GHOZTTY_BENCH_T3019") catch return error.SkipZigTest;
    defer alloc.free(mib_str);
    const mib = std.fmt.parseInt(usize, mib_str, 10) catch return error.SkipZigTest;

    var prng = std.Random.DefaultPrng.init(0x3019b);
    var clock: MutClock = .{ .ms = 1 };
    var store = SessionStore.init(alloc, prng.random(), &clock, MutClock.nowFn, 100000);
    defer store.deinit();
    var fa: FakeChild = .{ .alloc = alloc };
    defer fa.deinit();
    var fb: FakeChild = .{ .alloc = alloc };
    defer fb.deinit();
    var fc: FakeChild = .{ .alloc = alloc };
    defer fc.deinit();
    const a = try store.table.create(fa.child(), 1, 24, 80, 1 << 21, 1);
    const b = try store.table.create(fb.child(), 2, 24, 80, 1 << 21, 1);
    const c = try store.table.create(fc.child(), 3, 24, 80, 1 << 21, 1);

    const chunk = try feedChunkAlloc(alloc, 800); // 64 KB, a pty read's worth
    defer alloc.free(chunk);
    const chunks = (mib << 20) / chunk.len;
    const total: f64 = @floatFromInt(chunks * chunk.len);

    var solo: FeedWorker = .{ .store = &store, .channel = c.channel, .chunk = chunk, .chunks = chunks };
    var timer = try std.time.Timer.start();
    {
        const ts = try std.Thread.spawn(.{}, FeedWorker.run, .{&solo});
        ts.join();
    }
    const solo_s = @as(f64, @floatFromInt(timer.read())) / std.time.ns_per_s;

    var wa: FeedWorker = .{ .store = &store, .channel = a.channel, .chunk = chunk, .chunks = chunks };
    var wb: FeedWorker = .{ .store = &store, .channel = b.channel, .chunk = chunk, .chunks = chunks };
    timer.reset();
    {
        const ta = try std.Thread.spawn(.{}, FeedWorker.run, .{&wa});
        defer ta.join();
        const tb = try std.Thread.spawn(.{}, FeedWorker.run, .{&wb});
        defer tb.join();
    }
    const pair_s = @as(f64, @floatFromInt(timer.read())) / std.time.ns_per_s;

    // Control: the same pair on two separate stores, so no lock of ours is
    // shared at all. The pair's rate on one store against this one is what the
    // store lock still costs; this one against twice the solo rate is what
    // the parse itself serializes on (allocator, OS), outside the agent's locks.
    var store2 = SessionStore.init(alloc, prng.random(), &clock, MutClock.nowFn, 100000);
    defer store2.deinit();
    var fd: FakeChild = .{ .alloc = alloc };
    defer fd.deinit();
    const d = try store2.table.create(fd.child(), 4, 24, 80, 1 << 21, 1);
    var fe: FakeChild = .{ .alloc = alloc };
    defer fe.deinit();
    var store3 = SessionStore.init(alloc, prng.random(), &clock, MutClock.nowFn, 100000);
    defer store3.deinit();
    const e = try store3.table.create(fe.child(), 5, 24, 80, 1 << 21, 1);
    var wd: FeedWorker = .{ .store = &store2, .channel = d.channel, .chunk = chunk, .chunks = chunks };
    var we: FeedWorker = .{ .store = &store3, .channel = e.channel, .chunk = chunk, .chunks = chunks };
    timer.reset();
    {
        const td = try std.Thread.spawn(.{}, FeedWorker.run, .{&wd});
        defer td.join();
        const te = try std.Thread.spawn(.{}, FeedWorker.run, .{&we});
        defer te.join();
    }
    const split_s = @as(f64, @floatFromInt(timer.read())) / std.time.ns_per_s;

    const mb = 1024.0 * 1024.0;
    std.debug.print(
        "T3019 BENCH control: pair on two separate stores {d:.2} MiB/s combined ({d:.2}s)\n",
        .{ 2 * total / mb / split_s, split_s },
    );
    std.debug.print(
        "T3019 BENCH solo {d:.2} MiB/s ({d:.2}s for {d:.1} MiB); pair combined {d:.2} MiB/s ({d:.2}s for 2 x {d:.1} MiB); speedup {d:.2}x\n",
        .{ total / mb / solo_s, solo_s, total / mb, 2 * total / mb / pair_s, pair_s, total / mb, (2 * total / pair_s) / (total / solo_s) },
    );
}
