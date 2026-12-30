//! Client-side `RemoteConnection` transport core (WP3, increments 1 + 2).
//!
//! Increment 2 layers **health & link-state tracking** on top of the increment-1
//! transport (§5.1/§5.2/§6.4): a heartbeat driver thread (PING/PONG with RTT
//! sampling per RFC 6298), a pure `LinkState` FSM that *decides* when to
//! reconnect (with full-jitter backoff), a pure `RttEstimator`, internal
//! handling of `.ping`/`.pong`/`.detached` control frames, a reader-exit
//! signal that drives the FSM on a non-deliberate EOF, and observability
//! (`state`/`latencyMs`/`setStateHandler`). It does NOT perform a real
//! reconnect (re-dialing streams + re-handshake + re-ATTACH) — that is the next
//! increment; the FSM only computes the decision and the backoff delay.
//!
//! This is the byte-pump that sits between the two SSH channels of one remote
//! connection (§4.3: a *control* channel and a *data* channel, each a separate
//! SSH-level lane riding the shared `ControlMaster` TCP connection) and the
//! per-pane inbound rings (`inbound_ring.zig`, §3.4). It owns the §3.4 thread
//! topology *minus* the per-pane IO threads:
//!
//!   - **One MPSC writer thread** owns both sockets. N pane IO threads (and the
//!     control plane) concurrently `enqueue` frames; the writer drains them,
//!     assigns the per-connection frame `seq` (§4.2), transfer-encodes via
//!     `protocol.writeFrame`, and writes each to its channel's stream. Preserves
//!     the §3.4 "mux thread owns the socket" invariant.
//!   - **Two reader threads**, one per SSH channel. Each owns its own
//!     `protocol.Reader` and scratch buffer. The *data* reader demuxes inbound
//!     `DATA` into the per-channel rings via `ring.ChannelTable.pushTo` (a
//!     non-blocking push under the table lock — the §3.4 use-after-free guard).
//!     The *control* reader performs the HELLO handshake first, then dispatches
//!     control frames to a registered handler.
//!
//! What this increment does NOT do (deferred to later increments, §5.1): the
//! reconnect/attach state machine, heartbeat/RTT tracking (PING/PONG timing),
//! the steal epoch, `FLOW{pause/resume}` emission on backpressure, and any
//! session/channel *ownership* validation. It is purely the transport: frames
//! in, frames out, demuxed correctly, with a clean handshake and a deadlock-free
//! shutdown.
//!
//! ## Transfer-encoding decision (§4.2)
//! The transfer encoding is **fixed at `create` from `local_hello.transfer_encoding`
//! and used for EVERY frame, including the HELLO itself**. The client picks the
//! encoding (it is the side that knows whether the hop is a CR/LF-mangling Windows
//! hop, §4.2); the agent echoes the same encoding in its HELLO. `protocol.negotiate`
//! therefore only *confirms* agreement — it never switches an in-flight stream to a
//! different encoding. Both `protocol.Reader`s and the writer use this one encoding.
//!
//! Standalone-testable: `zig test src/remote/connection.zig` drives the whole
//! transport over an in-memory loopback (no real ssh) with a mock agent thread.

const std = @import("std");
const thread_stack = @import("../os/thread_stack.zig");
pub const Allocator = std.mem.Allocator;
pub const assert = std.debug.assert;

const protocol = @import("protocol.zig");
const ring = @import("inbound_ring.zig");

// -------------------------------------------------------------------------
// Split modules (T1775)
// -------------------------------------------------------------------------
//
// The planes below used to live inline in connection.zig; each is
// imported back as aliases so every call site, `self.f(x)` included,
// reads as it always did. The aliases are the planes' public surface:
// a name this file uses from a plane is listed here, in one place.

const link_plane = @import("connection_link.zig");
pub const Heartbeat = link_plane.Heartbeat;
pub const RttEstimator = link_plane.RttEstimator;
pub const LinkState = link_plane.LinkState;
pub const Clock = link_plane.Clock;
pub const StateHandler = link_plane.StateHandler;

const types_plane = @import("connection_types.zig");
pub const PendingRpc = types_plane.PendingRpc;
pub const AbandonedRpc = types_plane.AbandonedRpc;
pub const abandoned_cap = types_plane.abandoned_cap;
pub const RpcCanceller = types_plane.RpcCanceller;
pub const default_rpc_open_timeout_ns = types_plane.default_rpc_open_timeout_ns;
pub const Pane = types_plane.Pane;
pub const InboundKind = types_plane.InboundKind;
pub const streamPosAfter = types_plane.streamPosAfter;
pub const AttachOutcome = types_plane.AttachOutcome;
pub const RelaunchOutcome = types_plane.RelaunchOutcome;
pub const OwnedProcSnapshot = types_plane.OwnedProcSnapshot;
pub const OwnedSession = types_plane.OwnedSession;
pub const OwnedSessions = types_plane.OwnedSessions;
pub const decodeSessions = types_plane.decodeSessions;
pub const ProcKillOutcome = types_plane.ProcKillOutcome;
pub const ProcSpawnOutcome = types_plane.ProcSpawnOutcome;

const push_plane = @import("connection_push.zig");
pub const pushEnter = push_plane.pushEnter;
pub const pushLeave = push_plane.pushLeave;
pub const drainPush = push_plane.drainPush;
pub const subscribeMetrics = push_plane.subscribeMetrics;
pub const unsubscribeMetrics = push_plane.unsubscribeMetrics;
pub const metricsSubscriberCount = push_plane.metricsSubscriberCount;
pub const metricsSubIndex = push_plane.metricsSubIndex;
pub const removeMetricsSub = push_plane.removeMetricsSub;
pub const metricsEffectiveInterval = push_plane.metricsEffectiveInterval;
pub const dispatchMetrics = push_plane.dispatchMetrics;
pub const enqueueMetricsSubLocked = push_plane.enqueueMetricsSubLocked;
pub const subscribeSessions = push_plane.subscribeSessions;
pub const unsubscribeSessions = push_plane.unsubscribeSessions;
pub const subscribeSessionCpu = push_plane.subscribeSessionCpu;
pub const unsubscribeSessionCpu = push_plane.unsubscribeSessionCpu;
pub const setStateHandler = push_plane.setStateHandler;
pub const clearStateHandler = push_plane.clearStateHandler;
pub const state = push_plane.state;
pub const latencyMs = push_plane.latencyMs;
pub const health = push_plane.health;
pub const isEvicted = push_plane.isEvicted;

const requests_plane = @import("connection_requests.zig");
pub const openChannel = requests_plane.openChannel;
pub const openChannelCancellable = requests_plane.openChannelCancellable;
pub const openChannelRefusable = requests_plane.openChannelRefusable;
pub const queryCwd = requests_plane.queryCwd;
pub const queryCwdTimeout = requests_plane.queryCwdTimeout;
pub const SessionProbe = requests_plane.SessionProbe;
pub const probeSessionTimeout = requests_plane.probeSessionTimeout;
pub const requestProcSnapshot = requests_plane.requestProcSnapshot;
pub const requestSessions = requests_plane.requestSessions;
pub const setLayout = requests_plane.setLayout;
pub const setLayoutNoWait = requests_plane.setLayoutNoWait;
pub const requestLayouts = requests_plane.requestLayouts;
pub const killProc = requests_plane.killProc;
pub const spawnProc = requests_plane.spawnProc;

const attach_plane = @import("connection_attach.zig");
pub const attachChannel = attach_plane.attachChannel;
pub const resumeOffset = attach_plane.resumeOffset;
pub const attachChannelCancellable = attach_plane.attachChannelCancellable;
pub const attachChannelRefusable = attach_plane.attachChannelRefusable;
pub const RelaunchFidelity = attach_plane.RelaunchFidelity;
pub const relaunchChannel = attach_plane.relaunchChannel;
pub const relaunchChannelCancellable = attach_plane.relaunchChannelCancellable;
pub const prepareRelaunchPane = attach_plane.prepareRelaunchPane;
pub const RelaunchResult = attach_plane.RelaunchResult;
pub const sendRelaunchOnPane = attach_plane.sendRelaunchOnPane;

const panes_plane = @import("connection_panes.zig");
pub const supportsCloseSession = panes_plane.supportsCloseSession;
pub const supportsRelaunchNotice = panes_plane.supportsRelaunchNotice;
pub const supportsHolderLost = panes_plane.supportsHolderLost;
pub const supportsReplyCorrelation = panes_plane.supportsReplyCorrelation;
pub const sessionTakenNegotiated = panes_plane.sessionTakenNegotiated;
pub const mintReqId = panes_plane.mintReqId;
pub const agentAnswersEvery = panes_plane.agentAnswersEvery;
pub const peerRepaintsOnAttach = panes_plane.peerRepaintsOnAttach;
pub const peerSendsScrollbackOnAttach = panes_plane.peerSendsScrollbackOnAttach;
pub const peerLabelsRepaints = panes_plane.peerLabelsRepaints;
pub const cpuUnitsCorrected = panes_plane.cpuUnitsCorrected;
pub const peerHandsOffItself = panes_plane.peerHandsOffItself;
pub const requestHandoff = panes_plane.requestHandoff;
pub const peerReconcilesSharing = panes_plane.peerReconcilesSharing;
pub const closeSession = panes_plane.closeSession;
pub const closeSessionNoWait = panes_plane.closeSessionNoWait;
pub const closeChannel = panes_plane.closeChannel;
pub const detachChannel = panes_plane.detachChannel;
pub const writeInput = panes_plane.writeInput;
pub const sendFlowResume = panes_plane.sendFlowResume;
pub const sendResize = panes_plane.sendResize;
pub const trackPane = panes_plane.trackPane;
pub const hasLivePaneFor = panes_plane.hasLivePaneFor;
pub const dropEarlyStreamPos = panes_plane.dropEarlyStreamPos;
pub const teardownPane = panes_plane.teardownPane;
pub const freePaneOwned = panes_plane.freePaneOwned;

const rpc_plane = @import("connection_rpc.zig");
pub const RpcResult = rpc_plane.RpcResult;
pub const rpcCall = rpc_plane.rpcCall;
pub const ByTypeCorrelation = rpc_plane.ByTypeCorrelation;
pub const rpcCallCorrelated = rpc_plane.rpcCallCorrelated;
pub const acceptsReply = rpc_plane.acceptsReply;
pub const deliverRpcReply = rpc_plane.deliverRpcReply;
pub const ReplyPeek = rpc_plane.ReplyPeek;
pub const fillSlotLocked = rpc_plane.fillSlotLocked;
pub const strayNeedsDetachLocked = rpc_plane.strayNeedsDetachLocked;
pub const abandonedIndex = rpc_plane.abandonedIndex;
pub const releaseByTypeSlotLocked = rpc_plane.releaseByTypeSlotLocked;
pub const takeAbandonedLocked = rpc_plane.takeAbandonedLocked;
pub const optEql = rpc_plane.optEql;
pub const cancelRpcsFor = rpc_plane.cancelRpcsFor;
pub const cancelSlot = rpc_plane.cancelSlot;
pub const failPendingRpcs = rpc_plane.failPendingRpcs;

const io_plane = @import("connection_io.zig");
pub const writerLoop = io_plane.writerLoop;
pub const controlReaderLoop = io_plane.controlReaderLoop;
pub const handleControlInternal = io_plane.handleControlInternal;
pub const onPong = io_plane.onPong;
pub const signalTransportError = io_plane.signalTransportError;
pub const negotiatePeerHello = io_plane.negotiatePeerHello;
pub const peerProtoVersion = io_plane.peerProtoVersion;
pub const peerHostname = io_plane.peerHostname;
pub const peerBuildVersion = io_plane.peerBuildVersion;
pub const peerPtyFlavor = io_plane.peerPtyFlavor;
pub const completeHandshake = io_plane.completeHandshake;
pub const routeInboundData = io_plane.routeInboundData;
pub const advanceStreamPos = io_plane.advanceStreamPos;
pub const deliverDataFrame = io_plane.deliverDataFrame;
pub const dataReaderLoop = io_plane.dataReaderLoop;
pub const heartbeatLoop = io_plane.heartbeatLoop;
pub const onMissed = io_plane.onMissed;
pub const isClosed = io_plane.isClosed;

// (end of split modules)

/// Scratch read buffer size for each reader thread's blocking `Stream.read`.
/// 16 KiB matches the small-DATA-chunk guidance (§4.3) so a single read rarely
/// holds more than a couple of frames.
pub const read_buf_size: usize = 16 * 1024;

// -----------------------------------------------------------------------------
// Stream — an abstract bidirectional byte stream for ONE SSH channel
// -----------------------------------------------------------------------------

/// A blocking, bidirectional byte stream abstracting one SSH channel. Modeling it
/// as a vtable keeps the `Connection` testable without a real ssh subprocess: the
/// production impl wraps the channel's pipe fds; the tests wrap an in-memory FIFO.
///
/// Threading: at most one reader thread calls `read` and at most one writer thread
/// calls `writeAll` per stream (the §3.4 topology guarantees this), so an impl need
/// not make `read`/`write` mutually thread-safe — only `close` must be safe to call
/// concurrently with a blocked `read` (it unblocks it) and idempotent.
pub const Stream = struct {
    ctx: *anyopaque,
    vtable: *const VTable,

    pub const VTable = struct {
        /// Blocking read of up to `buf.len` bytes; returns the count read. A
        /// return of `0` means EOF/closed. Any error is fatal to the connection.
        read: *const fn (ctx: *anyopaque, buf: []u8) anyerror!usize,
        /// Write some of `bytes`; returns the count written (writeAll loops over
        /// this). An impl may write all of `bytes` in one call.
        write: *const fn (ctx: *anyopaque, bytes: []const u8) anyerror!usize,
        /// Unblock any pending `read` and mark the stream EOF. Idempotent and safe
        /// to call concurrently with a blocked `read`.
        close: *const fn (ctx: *anyopaque) void,
    };

    pub fn read(self: Stream, buf: []u8) anyerror!usize {
        return self.vtable.read(self.ctx, buf);
    }

    /// Write the entirety of `bytes`, looping over partial writes.
    pub fn writeAll(self: Stream, bytes: []const u8) anyerror!void {
        var off: usize = 0;
        while (off < bytes.len) {
            const n = try self.vtable.write(self.ctx, bytes[off..]);
            if (n == 0) return error.WriteZero; // closed mid-write
            off += n;
        }
    }

    pub fn close(self: Stream) void {
        self.vtable.close(self.ctx);
    }
};

// -----------------------------------------------------------------------------
// Connection
// -----------------------------------------------------------------------------

/// Which of the two SSH channels a queued frame is destined for.
const StreamId = enum { control, data };

/// Bytes of frame payload the outbound queue may hold before it refuses more
/// (T3028, PA-I14). The writer drains it into the agent's pipe or socket; a
/// peer that stops reading (wedged, or the relay stalled) used to let every
/// keystroke, paste and ping pile up here with no limit. Past this the frame is
/// refused with `error.WriteQueueFull` - `writeInput` fails and the pane's
/// input offset does not advance, so nothing the agent later reads has a hole
/// in it. An empty queue always takes a frame, so one paste larger than the
/// limit still goes. Sized well above anything a healthy link queues: a
/// multi-megabyte paste over a slow relay is the largest legitimate backlog.
pub const write_queue_limit: usize = 16 * 1024 * 1024;

/// A control-frame handler invoked by the control reader for every inbound
/// control frame AFTER the handshake. `frame.payload` borrows the reader's buffer
/// and is valid ONLY for the duration of the call — copy it out to retain it.
pub const ControlHandler = *const fn (ctx: *anyopaque, conn: *Connection, frame: protocol.Frame) void;

/// A handler for the pushed host-metrics stream (§9.3). Registered by
/// `subscribeMetrics`, invoked by the control reader for every inbound `.metrics`
/// frame, and removed by `unsubscribeMetrics`. The stream is MULTIPLEXED
/// (T1632): several subscribers, keyed by their `ctx`, each receive every
/// pushed frame, so two Activity Monitor panels on one link no longer clobber
/// each other. It is separate from `ControlHandler` so a metrics subscriber
/// never clobbers an unrelated control handler (and vice versa).
///
/// IMPORTANT (threading): the handler fires on the connection's control-reader
/// thread, NOT the caller's thread. The caller MUST call `unsubscribeMetrics`
/// with the same `ctx` before freeing it, or the reader could invoke a dangling
/// pointer. `host` is a by-value snapshot (no borrowed storage), so it is safe
/// to copy out.
pub const MetricsHandler = *const fn (ctx: *anyopaque, host: protocol.HostMetrics) void;

/// Most metrics subscribers one connection carries at once. A subscriber is an
/// Activity Monitor panel (or a C-API handle), so this is far above anything a
/// user can open against one machine; past it `subscribeMetrics` fails loudly
/// rather than evicting someone.
pub const max_metrics_subscribers = 16;

/// One entry in a connection's metrics fan-out.
pub const MetricsSubscriber = struct {
    ctx: *anyopaque,
    handler: MetricsHandler,
    interval_ms: u32,
};

/// Callback for one pushed per-session CPU sample. `rows` BORROWS the decoded
/// arena and is valid only for the duration of the call — copy anything you keep.
/// `interval_ms` is the cadence the AGENT chose (it throttles itself under load),
/// not the one the client asked for. Fires on the control-reader thread.
pub const SessionCpuHandler = *const fn (
    ctx: *anyopaque,
    rows: []const protocol.SessionCpuRow,
    interval_ms: u32,
) void;

/// Callback for a pushed session roster. `json` is the raw `SESSIONS` payload,
/// borrowed for the duration of the call — the client decodes it with the same
/// path it uses for a `LIST_SESSIONS` reply, so pushed and polled rosters can
/// never diverge. Fires on the control-reader thread.
pub const SessionsHandler = *const fn (ctx: *anyopaque, json: []const u8) void;

/// The pushed-stream handler slots that `unsubscribeX` must DRAIN before it
/// returns (T814). One counter per kind so a drain waits for its own stream
/// only — a metrics unsubscribe has no business blocking on a roster push.
/// `control` is the post-handshake `ctrl_handler` slot (T1638): not a pushed
/// stream, but the same read-under-lock / call-unlocked shape, so it takes the
/// same in-flight accounting and drains the same way.
pub const PushKind = enum(usize) { metrics, session_cpu, sessions, control };
const push_kind_count = @typeInfo(PushKind).@"enum".fields.len;

/// One queued outbound frame, owned by the writer queue until the writer emits it.
/// `payload` is a private heap copy the queue owns and frees; the caller's slice is
/// not retained past `enqueue`.
pub const OutFrame = struct {
    stream: StreamId,
    ftype: protocol.FrameType,
    channel: u128,
    payload: []u8,
};

/// The client side of one remote connection's transport. Heap-allocated because
/// the writer and the two reader threads all reference it for their lifetime.
pub const Connection = @This();

alloc: Allocator,

/// The two SSH channels (§4.3). `control` carries HELLO/PING/PONG/SIGNAL/
/// FLOW/RPC/lifecycle; `data` carries the muxed per-channel DATA.
control: Stream,
data: Stream,

/// The local client HELLO; its `transfer_encoding` is the one encoding used
/// for every frame in both directions (see the module doc).
local_hello: protocol.Hello,
/// The encoding pinned at `create` from `local_hello`. Used by the writer and
/// both readers. Never changes for the life of the connection.
encoding: protocol.TransferEncoding,

/// The peer's self-reported hostname from its HELLO (null if the peer did not
/// send one). Written once by the control reader BEFORE the handshake gate is
/// set; readers must only look after `waitHandshake` returns (the gate's
/// set/wait pair orders the write). Sentinel-terminated so the C API can hand
/// it out directly. Owned by the connection, freed in `destroy`.
peer_hostname: ?[:0]u8 = null,

/// The peer's self-reported build stamp ("YYYYMMDD-<hash>") from its HELLO
/// (null if the peer — an older agent — did not send one). Same write/read
/// ordering and ownership as `peer_hostname`. The app compares it to the
/// build it bundles to detect a stale local agent and lazily refresh it.
peer_build_version: ?[:0]u8 = null,

/// The `proto_version` the peer advertised in its HELLO, or null when no
/// HELLO was ever parsed (dropped stream, garbage payload). Same write/read
/// ordering as `peer_hostname`, with one deliberate difference: this one is
/// captured so it survives a handshake that FAILED, because that is the only
/// case it exists for. `negotiate` reports an incompatible pair as a bare
/// `error.Incompatible`, which cannot say which side is behind — and killing
/// the local agent to "fix" a skew where the AGENT is the newer side would be
/// a silent downgrade (T125).
peer_proto_version: ?u16 = null,

/// The pty flavour the peer said its children run on (T471), or null when it
/// did not say / named one this build does not know. Same write/read
/// ordering as `peer_hostname`. A remote pane's terminal reads it to decide
/// whether its resizes need the ConPTY scrollback guard, which on a cross-OS
/// pane is not the same question as "am I running on Windows".
peer_pty_flavor: ?protocol.PtyFlavor = null,

/// Per-connection frame sequence (§4.2). Assigned by the writer thread at send
/// time so seq order matches wire order, single-writer (no atomics needed).
frame_seq: protocol.FrameSeq = .{},

/// Inbound DATA routing table (§3.4). The data reader pushes into it under its
/// lock; the caller registers/deregisters the per-pane channels.
channels: ring.ChannelTable,

// --- Channel/session lifecycle (increment 3) ------------------------------
/// `channel id → *Pane` for every pane this connection opened/attached. Guarded
/// by `panes_mutex`. The data reader consults it (separately from the channel
/// table) to apply the per-channel resync discard (§7.3) before routing; the
/// lifecycle methods insert/remove. Never locked while the channel-table lock is
/// held (and vice-versa) — the two locks are always taken independently, so
/// there is no lock-ordering inversion with the §3.4 push path.
panes_mutex: std.Thread.Mutex = .{},
panes: std.AutoHashMapUnmanaged(u128, *Pane) = .empty,
/// Stream position for bytes that arrived on a channel BEFORE its pane was
/// tracked — the same race `ChannelTable.pending` exists for, on the
/// accounting side (T804). The agent frames ATTACHED on the control lane and
/// the gap-fill replay + the injected repaint on the data lane, so those
/// frames routinely land before `trackPane` runs; `register` flushes their
/// bytes into the ring, the terminal applies them, and until this map existed
/// the position they imply was simply dropped and then overwritten by
/// `.stream_pos = .init(resume_at)`.
///
/// Measured (T804, a peer that does not repaint after an attach): the
/// injected repaint's 263 bytes never advanced `stream_pos` whether they were
/// LABELLED or not, so the 0x15 framing made no difference on that path at
/// all — the right answer arrived for the wrong reason, and the wrong one
/// would have too. The same drop applies to the gap-fill replay, which IS
/// real stream data: its position lost, the next attach asks to resume from
/// before it and the agent replays it again.
///
/// Only written for a `.buffered` push, so it is bounded by the channel
/// table's own pre-registration caps rather than by whatever channel ids
/// arrive. Guarded by `panes_mutex`; folded into the pane and removed by
/// `trackPane`, dropped for an attach that never completes by `teardownPane`
/// / `deregisterChannel`.
early_stream_pos: std.AutoHashMapUnmanaged(u128, u64) = .empty,

/// Pending control-channel RPCs awaiting their reply (OPEN→OPENED,
/// ATTACH→ATTACHED), keyed by request `Frame.channel`. Guarded by `rpc_mutex`.
/// The control reader fills + wakes the matching slot; `shutdown` fails them all.
rpc_mutex: std.Thread.Mutex = .{},
pending: std.AutoHashMapUnmanaged(u128, *PendingRpc) = .empty,
/// Secondary correlation for the **channel-authoritative** OPEN/ATTACH replies
/// (§4.2/§7.1). The agent mints its own session channel and sends OPENED/ATTACHED
/// on it, so the reply's `Frame.channel` does NOT match the channel the client
/// sent OPEN/ATTACH on — `pending` (keyed by request channel) can't find the
/// waiter. These two single slots (one per reply type, since a surface has at
/// most one OPEN and one ATTACH in flight) let `deliverRpcReply` rendezvous by
/// reply *type* when the channel lookup misses, and hand the caller the
/// agent-chosen channel via `PendingRpc.reply_channel`. Guarded by `rpc_mutex`.
pending_opened: ?*PendingRpc = null,
pending_attached: ?*PendingRpc = null,
/// Serializes by-type (OPEN→OPENED / ATTACH→ATTACHED) RPCs so the SINGLE
/// `pending_opened`/`pending_attached` slot is never contended. Each remote
/// pane runs on its OWN IO thread and opens a session on this SHARED
/// Connection; rapidly creating splits/tabs/windows fires several OPENs at
/// once. Without serialization the second concurrent OPEN found the slot
/// occupied and failed with `error.RpcInFlight`, leaving that pane dead (and,
/// downstream, crashing the GUI bring-up). A thread takes this lock for the
/// FULL duration of its by-type `rpcCall` (send → await reply → slot cleanup),
/// so concurrent OPENs queue and each completes in turn. Lock ordering: this
/// is acquired OUTSIDE `rpc_mutex` (never the reverse) — `deliverRpcReply`,
/// the writer, and shutdown only ever take `rpc_mutex`, so there is no
/// inversion. Same-channel RPCs (GET_CWD etc.) do NOT take this lock; they
/// already correlate by their own fresh request channel.
open_rpc_mutex: std.Thread.Mutex = .{},
/// By-type requests given up on while the agent still owed them an answer,
/// oldest first (T3254). Guarded by `rpc_mutex`. See `AbandonedRpc`.
abandoned: [abandoned_cap]AbandonedRpc = undefined,
abandoned_len: usize = 0,
/// Abandoned requests past `abandoned_cap`, per type (index 0 = OPEN,
/// 1 = ATTACH), that carried no `req_id` — kept as a count so the
/// discard-by-count fallback stays exact. Guarded by `rpc_mutex`.
abandoned_uncounted: [2]u32 = .{ 0, 0 },
/// The next `req_id` an OPEN/ATTACH carries (T3254). Unique per connection,
/// which is the only scope a reply can come back on.
next_req_id: std.atomic.Value(u64) = .{ .raw = 1 },
/// Late OPEN/ATTACH replies recognised as answering a request that had
/// already been given up on (T3254), and how many of those had their
/// session DETACHed again. Observability for tests and diagnostics.
stray_replies: std.atomic.Value(u32) = .{ .raw = 0 },
stray_detaches: std.atomic.Value(u32) = .{ .raw = 0 },
/// Set by `failPendingRpcs` (shutdown) under `rpc_mutex`. Once set, no new RPC
/// may park — `rpcCall` fails immediately — closing the register-then-shutdown
/// race where a slot is inserted just after `failPendingRpcs` already iterated.
rpc_closed: bool = false,

// --- MPSC writer queue ----------------------------------------------------
write_mutex: std.Thread.Mutex = .{},
write_cond: std.Thread.Condition = .{},
/// FIFO of frames awaiting the writer. Guarded by `write_mutex`.
write_queue: std.ArrayList(OutFrame) = .empty,
/// Payload bytes queued or held by the writer's in-flight batch, held to
/// `queue_limit_bytes` (T3028). Guarded by `write_mutex`.
queued_bytes: usize = 0,
/// The bound `queued_bytes` is held to. Always `write_queue_limit` in
/// production; a field so a test can reach it without queueing 16 MiB.
queue_limit_bytes: usize = write_queue_limit,
/// Set while frames are being refused, so the refusal is logged once per
/// episode rather than once per keystroke. Guarded by `write_mutex`.
queue_full_logged: bool = false,

// --- Handshake ------------------------------------------------------------
/// Set by the control reader once the peer HELLO has been read and negotiated.
handshake_done: std.Thread.ResetEvent = .{},
/// Negotiation outcome, valid once `handshake_done` is set. Either result.
negotiated: protocol.ProtocolError!protocol.Negotiated = error.Incompatible,

// --- Control dispatch -----------------------------------------------------
/// Registered post-handshake control-frame handler (optional). Both fields
/// are guarded by `write_mutex`: published by `setControlHandler`, read by
/// the control reader under the lock with `pushEnter(.control)`, and nulled
/// + drained by `clearControlHandler` (T1638).
ctrl_handler: ?ControlHandler = null,
ctrl_handler_ctx: *anyopaque = undefined,

/// Subscribers to the pushed host-metrics stream (§9.3), separate from
/// `ctrl_handler` so the two never clobber each other. A fan-out rather than
/// a slot (T1632): a single slot let a second panel on the same link
/// overwrite the first's handler, and the first to close stopped the stream
/// under the other. Added by `subscribeMetrics`, read on the control-reader
/// hot path, removed by `unsubscribeMetrics` — all guarded by `write_mutex`.
metrics_subs: [max_metrics_subscribers]MetricsSubscriber = undefined,
metrics_sub_count: usize = 0,
/// The interval the agent was last asked for (the smallest any subscriber
/// wants), or 0 when unsubscribed. Guarded by `write_mutex`.
metrics_sent_interval_ms: u32 = 0,
session_cpu_handler: ?SessionCpuHandler = null,
session_cpu_handler_ctx: *anyopaque = undefined,
sessions_handler: ?SessionsHandler = null,
sessions_handler_ctx: *anyopaque = undefined,

/// In-flight accounting for the pushed-stream handler slots above (T814).
///
/// Clearing a slot is NOT by itself the guarantee its callers rely on:
/// dispatch reads the handler + ctx under `write_mutex`, RELEASES the lock
/// and only then calls, so a handler already past the unlock runs while
/// `unsubscribeX` returns and the ctx it captures is freed. Every caller in
/// the app treats that return as "no callback can touch me any more"
/// (ActivityMonitor.close, dropProbeLink, SessionCpuProbe.stop), so the
/// unsubscribe has to DRAIN rather than merely clear.
///
/// `push_inflight[kind]` counts dispatches currently inside a handler;
/// `pushLeave` broadcasts `push_cond` when the last one leaves, and
/// `drainPush` (called with `write_mutex` held, after the slot is nulled)
/// waits for zero. All of it is guarded by `write_mutex` — the same lock
/// the slots' publish/observe is already ordered by, so no new lock order
/// is introduced.
push_cond: std.Thread.Condition = .{},
push_inflight: [push_kind_count]u32 = @splat(0),
/// The control-reader thread's id, latched when that loop starts. A handler
/// that unsubscribes ITSELF runs on this thread, and waiting for its own
/// return would hang forever — so `drainPush` returns immediately for it
/// (its ctx is alive by construction for the rest of that call). 0 = the
/// reader has not started.
reader_tid: std.atomic.Value(std.Thread.Id) = .{ .raw = 0 },

// --- Health & link state (increment 2) ------------------------------------
/// Injected millisecond clock (real by default, fake in tests).
clock: Clock = Clock.real(),
/// Heartbeat interval (ms). Injectable; default 3000 (§5.1 interactive).
heartbeat_interval_ms: u64 = 3000,
/// Timeout (ns) for a session-establishing RPC (OPEN/ATTACH). Injectable so
/// tests can use a tiny bound; production default is `default_rpc_open_timeout_ns`.
rpc_open_timeout_ns: u64 = default_rpc_open_timeout_ns,

/// The link-state FSM (§5.1) and the RTT estimator (§6.4). BOTH are guarded by
/// `state_mutex` — every read/write goes through it so transitions serialize and
/// the observer fires exactly once per change.
link: LinkState = undefined,
rtt: RttEstimator = .{},
/// Storage for the default-seeded PRNG when the caller doesn't inject one. Lives
/// inside the `Connection` so the `std.Random` interface stays valid for life.
default_prng: std.Random.DefaultPrng = undefined,
/// Cached SRTT (ms) published for the lock-free `latencyMs` read path. Stored
/// under `state_mutex`; read atomically (monotonic) without the lock. 0 = none.
latency_ms: std.atomic.Value(u32) = .{ .raw = 0 },

/// Set once a `.detached` (steal/eviction, §5.3) lands; surfaced to callers and
/// drives the FSM to DEAD. Read atomically.
evicted: std.atomic.Value(bool) = .{ .raw = false },

/// State-change observer (optional), invoked under `state_mutex` after a change.
state_handler: ?StateHandler = null,
state_handler_ctx: *anyopaque = undefined,

// --- Heartbeat driver (increment 2) ---------------------------------------
/// Heartbeat sequence the driver owns (NOT `frame_seq`; see `Heartbeat`).
hb_seq: u64 = 0,
/// The hb_seq of the most recent PING for which we are still awaiting a PONG,
/// and whether one is outstanding. Guarded by `hb_mutex`.
hb_mutex: std.Thread.Mutex = .{},
hb_outstanding: bool = false,
hb_pending_seq: u64 = 0,
hb_pending_send_ms: u64 = 0,
/// Consecutive missed heartbeat intervals (no PONG before the next tick).
/// Guarded by `hb_mutex`.
hb_missed: u32 = 0,
/// Wakes the heartbeat thread out of its interval sleep on shutdown.
hb_wake: std.Thread.ResetEvent = .{},
heartbeat_thread: ?std.Thread = null,

// --- Lifecycle ------------------------------------------------------------
/// Set by `shutdown`; observed by the writer to drain-and-exit. Guarded by
/// `write_mutex` for the writer's condition wait.
closed: bool = false,
/// Guards `started`/the thread handles so `shutdown` is idempotent.
state_mutex: std.Thread.Mutex = .{},
started: bool = false,
writer_thread: ?std.Thread = null,
control_thread: ?std.Thread = null,
data_thread: ?std.Thread = null,
/// True when the data lane is fed by `deliverDataFrame` instead of read off
/// `data` by a thread of our own (T3016). Fixed at `create`.
inline_data: bool = false,

/// Tunables for health/heartbeat behavior (increment 2). All have production
/// defaults; tests inject a fake clock, a tiny interval, and a seeded PRNG to
/// stay deterministic and fast.
pub const Options = struct {
    /// Millisecond clock (default: real monotonic).
    clock: Clock = Clock.real(),
    /// Heartbeat interval in ms (default 3000, §5.1).
    heartbeat_interval_ms: u64 = 3000,
    /// PRNG for the full-jitter reconnect backoff. Defaults to a seed derived
    /// from the real clock; tests pass a fixed-seed PRNG for determinism.
    rand: ?std.Random = null,
    /// OPEN/ATTACH RPC timeout in ns (default `default_rpc_open_timeout_ns`). Tests
    /// pass a tiny value to assert the no-deadlock-on-silent-agent path fast.
    rpc_open_timeout_ns: u64 = default_rpc_open_timeout_ns,
    /// Do not spawn a data-lane reader thread: whoever already parses the
    /// inbound stream hands each data-lane frame to `deliverDataFrame` (T3016).
    /// `ClientMux.createConnection` sets this, since its pump has already
    /// parsed every frame once; reading the data lane again would mean
    /// re-encoding each frame into a fifo and parsing it a second time on an
    /// extra thread. The data `Stream` is still used for writes and `close`.
    inline_data: bool = false,
};

/// Allocate and initialize a connection over the two given channel streams.
/// Does not spawn any thread or touch the wire — call `start` for that.
pub fn create(
    alloc: Allocator,
    control: Stream,
    data: Stream,
    local_hello: protocol.Hello,
) !*Connection {
    return createOpts(alloc, control, data, local_hello, .{});
}

/// The capabilities this app-side client advertises in its HELLO. Injected in
/// `createOpts` when the caller left `local_hello.capabilities` empty (every
/// dial path today), so ALL client connections advertise them regardless of
/// transport. Additive: the agent negotiates the intersection and an older
/// agent that doesn't advertise `close_session` simply leaves it disabled.
/// `grid_snapshot` asks a modern agent to append a visible-screen repaint on
/// re-attach (FIX 2); an older agent that never advertises it just replays its
/// ring as before.
/// `grid_scrollback` says we would rather have that repaint carry the
/// session's scrollback than receive the raw ring for it — which is what makes
/// a from-nothing attach (a rebuilt pane, a session this viewer has never had
/// open) come up immediately, with history reflowed to OUR pane size. An older
/// agent leaves the flag false and sends today's screen-only repaint plus the
/// ring replay, so nothing is lost, only slower.
/// `session_cpu` asks a modern agent for the pushed per-session CPU roll-up
/// the chooser's meters render; an older agent never advertises it, the
/// negotiated flag stays false, and we never send the opcode (which that agent
/// would treat as a fatal framing error) — the meters just don't appear.
/// `cpu_units` says this client understands (and itself produces) corrected
/// `cpu_pct` units; the half that matters is the AGENT's matching string,
/// whose absence tells the Activity Monitor that a remote `% CPU` may be
/// ~24× low and must not be rendered as fact.
pub const client_capabilities = [_][]const u8{
    protocol.capability.close_session,
    protocol.capability.grid_snapshot,
    protocol.capability.grid_scrollback,
    protocol.capability.session_cpu,
    protocol.capability.sessions_push,
    protocol.capability.cpu_units,
    // We hand the agent a short prelude (`RELAUNCH.notice`) to splice into
    // the replay ahead of the respawned child's first byte, which is the only
    // slot where undoing the replay's re-armed VT modes cannot race that
    // child (T824). An older agent ignores it and we inject locally instead.
    protocol.capability.relaunch_notice,
    // We consume `META{has_descendants}` for the close confirmation (T356).
    // Advertising it is what tells the agent the sampling is worth doing.
    protocol.capability.session_busy,
    // We understand `OPEN_FAILED` (0x06), so a modern agent can refuse an
    // OPEN out loud instead of dropping it and leaving us to discover it as
    // `error.Timeout` ten seconds later (T469). An older agent never
    // advertises it, the negotiated flag stays false, and we keep the
    // timeout — the pane just takes the slow road to the same failure.
    protocol.capability.open_failed,
    // ...and `ATTACH_FAILED` (0x07), the same courtesy on the resume path
    // (T657). Same skew story: absent ⇒ the 10 s timeout we always had.
    protocol.capability.attach_failed,
    // We understand `DATA_REPAINT` (0x15), so a modern agent can tell us
    // which of the bytes it sends on ATTACH are its own repaint rather than
    // the session's stream (T739). An older agent sends them as plain DATA
    // and we count them, exactly as before — a resume point past the head,
    // which the T532 clamp then pulls back.
    protocol.capability.repaint_data,
    // We know that a handoff-capable agent replaces ITSELF when a newer
    // build lands beside it, carrying every holder-backed session across
    // (T907). Advertising it is what lets that agent's peer stand down
    // instead of restarting it destructively; an older agent never
    // advertises the other half, the negotiated flag stays false, and the
    // caller keeps its pre-T907 policy.
    protocol.capability.agent_handoff,
    // ...and we know that promise holds on a box updated IN-APP only when
    // the agent also says it can see the updater's renamed sideline
    // (T3253). An agent from before T3251 advertises `agent_handoff`
    // without this, and `peerHandsOffItself` then answers false.
    protocol.capability.agent_handoff_rename,
    protocol.capability.agent_handoff_request,
    // We judge the "Share this machine" toggle by whether the agent
    // RECONCILES `sharing.json` (T546). Advertising it is what lets a modern
    // agent say it does; an older one never advertises it, the negotiated
    // flag stays false, and the chooser tells the user sharing starts after
    // the agent's pending update instead of claiming the machine is served
    // (T889).
    protocol.capability.sharing_reconcile,
    // We respawn a pane whose session's HOST died in place, under a
    // "Session interrupted" notice, instead of closing it (T1793). An agent
    // that never advertises the other half keeps sending a plain EXIT, and
    // the pane closes the way it always did.
    protocol.capability.holder_lost,
    // We put a `req_id` on every OPEN/ATTACH and match the reply by it, so a
    // late answer to a request we gave up on can never be adopted by the
    // next pane's request (T3254). An agent that never advertises it gets
    // no ids (`req_id` is elided) and we discard late replies by count.
    protocol.capability.reply_correlation,
    // We read a `DETACHED` on a SESSION channel as "this one pane's session
    // was taken by another viewer" and say so in that pane only (T1506).
    // An agent that never advertises it never sends one, and an agent that
    // does sends it only to a client that advertised this.
    protocol.capability.session_taken,
};

/// `client_capabilities` for a connection to THIS machine's own agent (the
/// session-persistence pipe on Windows, the 0600 unix socket on macOS) —
/// everything except `session_busy` (T3243).
///
/// `META{has_descendants}` exists for a pane whose shell is in no process
/// table the app can walk. A local-agent pane is not one: its shell is a
/// real pid on this box, and the close path walks this box's own table at
/// close time, which is the exact answer and wins (`Surface.shellIsIdle`).
/// Advertising the capability anyway is what made the agent walk the whole
/// process table every second, all day, for an answer nobody read — at
/// idle that was the agent's largest cost (T3235). Withholding it is
/// skew-safe in both directions: an older agent never sampled without it,
/// and an older app keeps advertising it and keeps being sampled for.
///
/// Derived from `client_capabilities` rather than listed, so a capability
/// added there reaches the local agent too and the two lists cannot drift.
pub const local_client_capabilities = blk: {
    var out: [client_capabilities.len - 1][]const u8 = undefined;
    var n: usize = 0;
    for (client_capabilities) |cap| {
        if (std.mem.eql(u8, cap, protocol.capability.session_busy)) continue;
        out[n] = cap;
        n += 1;
    }
    if (n != out.len) @compileError("client_capabilities must list session_busy exactly once");
    const final = out;
    break :blk final;
};

/// `create` with explicit health/heartbeat tunables (increment 2).
///
/// THREAD-SAFETY INVARIANT: `alloc` MUST be thread-safe. `start` spawns the
/// writer + two reader + heartbeat threads, and all of them (plus the caller's
/// own RPC calls) allocate/free through this same allocator with no additional
/// serialization. The GUI passes the app's thread-safe GPA/`c_allocator`. A CLI
/// dialer must NOT pass a bare `ArenaAllocator`/`FixedBufferAllocator` — wrap it
/// in a `std.heap.ThreadSafeAllocator` first (see `cli/sessions.zig`), or the
/// arena's bookkeeping races corrupt the heap and crash in `rpcCall`.
pub fn createOpts(
    alloc: Allocator,
    control: Stream,
    data: Stream,
    local_hello: protocol.Hello,
    opts: Options,
) !*Connection {
    const self = try alloc.create(Connection);
    errdefer alloc.destroy(self);
    // Advertise the app-side capabilities. Preserve any the caller set
    // explicitly; otherwise inject the client default so every dial path
    // (tcp/ssh/relay/mux) negotiates `close_session` with a modern agent.
    var hello = local_hello;
    if (hello.capabilities.len == 0) hello.capabilities = &client_capabilities;
    // Say what kind of pty WE spawn children on (T471). The agent has no use
    // for it today — the flow that matters is the other direction, an agent
    // telling us about the child it owns — but the field means one thing in
    // both directions, and a future agent that wants it should not need a
    // second wire change to get it. Statically-known string; costs a few
    // bytes in a frame sent once per connection.
    if (hello.pty_flavor == null) hello.pty_flavor = protocol.PtyFlavor.local.toString();
    self.* = .{
        .alloc = alloc,
        .control = control,
        .data = data,
        .local_hello = hello,
        .encoding = hello.transfer_encoding,
        .channels = ring.ChannelTable.init(alloc),
        .clock = opts.clock,
        .heartbeat_interval_ms = opts.heartbeat_interval_ms,
        .rpc_open_timeout_ns = opts.rpc_open_timeout_ns,
        .inline_data = opts.inline_data,
    };
    // Seed the embedded PRNG (used only when no PRNG was injected).
    self.default_prng = std.Random.DefaultPrng.init(blk: {
        const t = std.time.milliTimestamp();
        break :blk @bitCast(t);
    });
    self.link = LinkState.init(opts.rand orelse self.default_prng.random());
    return self;
}

/// Enqueue the client HELLO and spawn the writer + two reader threads. The
/// control reader's first action is the handshake (read peer HELLO, negotiate,
/// signal `handshake_done`). Idempotent guard: calling twice is a programmer
/// error and asserts in debug.
pub fn start(self: *Connection) !void {
    self.state_mutex.lock();
    defer self.state_mutex.unlock();
    assert(!self.started);

    // Queue our HELLO before any reader/writer runs so it is the first frame
    // on the control wire (the §4.2 "HELLO first in each direction" rule).
    const hello_json = try self.local_hello.encode(self.alloc);
    defer self.alloc.free(hello_json);
    try self.enqueue(.control, .hello, protocol.control_channel, hello_json);

    // Spawn the writer first so the HELLO can flush even if a reader races.
    self.writer_thread = try std.Thread.spawn(thread_stack.config, writerLoop, .{self});
    errdefer {
        // If a later spawn fails, tear the writer down cleanly.
        self.signalClose();
        if (self.writer_thread) |t| t.join();
        self.writer_thread = null;
    }
    self.control_thread = try std.Thread.spawn(thread_stack.config, controlReaderLoop, .{self});
    errdefer {
        self.control.close();
        if (self.control_thread) |t| t.join();
        self.control_thread = null;
    }
    if (!self.inline_data) self.data_thread = try std.Thread.spawn(thread_stack.config, dataReaderLoop, .{self});
    errdefer {
        self.data.close();
        if (self.data_thread) |t| t.join();
        self.data_thread = null;
    }

    // The heartbeat driver (increment 2). It waits for the handshake itself, so
    // it can be spawned now; it ticks only once the link is up. Shutdown wakes it
    // via `hb_wake` and joins it in the same safe (claim-then-join-unlocked) path.
    self.heartbeat_thread = try std.Thread.spawn(thread_stack.config, heartbeatLoop, .{self});

    self.started = true;
}

/// Block until the handshake completes; return the negotiated parameters or
/// the negotiation error (version/encoding mismatch, or a malformed peer
/// HELLO / dropped control stream surfaced as `error.Incompatible`).
pub fn waitHandshake(self: *Connection) !protocol.Negotiated {
    self.handshake_done.wait();
    return self.negotiated;
}

/// Bounded `waitHandshake` (WP-D1 reconnect hardening): block at most
/// `timeout_ns` for the handshake, then fail with `error.HandshakeTimeout`.
///
/// Why this exists: a peer that TCP-accepts but never speaks (e.g. a
/// SIGSTOPped agent whose listener still completes connects from the
/// kernel backlog) would otherwise park the dialer FOREVER — the GUI's
/// reconnect attempt never fails, so its backoff/attempt counter freezes.
/// On timeout the connection is NOT torn down here; the caller owns the
/// teardown (`shutdown` unblocks the reader that is still waiting for the
/// HELLO and completes the handshake gate with an error).
pub fn waitHandshakeTimeout(
    self: *Connection,
    timeout_ns: u64,
) !protocol.Negotiated {
    self.handshake_done.timedWait(timeout_ns) catch
        return error.HandshakeTimeout;
    return self.negotiated;
}

// --- Channel registry (thin wrappers over the table, §3.4) ---------------

/// Register a pane's inbound channel. The caller owns `ch`'s storage and must
/// keep it alive until `deregisterChannel` returns (the §3.4 teardown order:
/// stop consumer → join pane IO thread → deregister → free ring).
pub fn registerChannel(self: *Connection, ch: *ring.Channel) !void {
    try self.channels.register(ch);
}

/// Deregister a pane's inbound channel by id. After this returns, no in-flight
/// `pushTo` can be touching it (both take the table lock), so the caller may
/// free its `ring.Channel` storage.
pub fn deregisterChannel(self: *Connection, id: u128) void {
    self.channels.deregister(id);
    // The channel's pre-registration buffer is dropped above; the position
    // those bytes implied goes with it (T804), or an attach that failed
    // after data raced in would leave an entry nothing ever claims.
    self.dropEarlyStreamPos(id);
}

// --- Outbound -------------------------------------------------------------

/// Enqueue a DATA frame for `channel` onto the data stream. The caller (a
/// future `Termio.Remote` pane) owns its outbound `protocol.ByteOffset` and
/// passes the offset in; the connection does NOT track outbound offsets.
pub fn writeData(
    self: *Connection,
    channel: u128,
    byte_offset: u64,
    bytes: []const u8,
) !void {
    // Build the DATA payload (8-byte byte_offset header + bytes) into a temp
    // buffer; `enqueue` dups it into queue-owned memory, so this is freed here.
    const payload = try self.alloc.alloc(u8, protocol.DataPayload.encodedLen(bytes.len));
    defer self.alloc.free(payload);
    const dp: protocol.DataPayload = .{ .byte_offset = byte_offset, .bytes = bytes };
    _ = dp.encodeInto(payload);
    try self.enqueue(.data, .data, channel, payload);
}

/// Enqueue a control frame (any non-DATA frame type) onto the control stream.
pub fn writeControl(
    self: *Connection,
    ftype: protocol.FrameType,
    channel: u128,
    payload: []const u8,
) !void {
    try self.enqueue(.control, ftype, channel, payload);
}

/// Register the post-handshake control-frame handler. Single-slot; the last
/// registration wins. `frame.payload` passed to the handler is valid only for
/// the duration of the call (it borrows the control reader's buffer).
///
/// Re-registering does NOT wait for a dispatch of the previous handler that
/// is already running. A caller that wants to free the ctx it registered
/// calls `clearControlHandler`, which does.
pub fn setControlHandler(self: *Connection, ctx: *anyopaque, handler: ControlHandler) void {
    // Handler and ctx are published together under the lock the reader
    // reads them under, so the reader never pairs one with the other's
    // predecessor.
    self.write_mutex.lock();
    defer self.write_mutex.unlock();
    self.ctrl_handler_ctx = ctx;
    self.ctrl_handler = handler;
}

/// Clear the control-frame handler and DRAIN any dispatch already inside it
/// (T1638): no call reaches the old handler, or is still running in it,
/// after this returns, so its ctx may be freed. A handler that clears
/// itself (on the control-reader thread) returns without waiting, exactly
/// like the push unsubscribes. Safe when nothing is registered.
pub fn clearControlHandler(self: *Connection) void {
    self.write_mutex.lock();
    defer self.write_mutex.unlock();
    self.ctrl_handler = null;
    self.drainPush(.control);
}


/// Apply `f` to `self.link` under `state_mutex`, then fire the observer if the
/// state changed and republish the cached SRTT. Centralizes the
/// "transition + notify" so every state-mutating event path is consistent.
/// `f` must take `*LinkState` and is given the lock-held FSM.
pub fn withLink(self: *Connection, comptime f: fn (*LinkState) void) void {
    self.state_mutex.lock();
    defer self.state_mutex.unlock();
    const old = self.link.state;
    f(&self.link);
    const new = self.link.state;
    if (new != old) {
        if (self.state_handler) |h| {
            // Fired UNDER `state_mutex` (see `StateHandler` doc) so notifications
            // are strictly serialized and ordered. The handler must not re-enter
            // a `state_mutex`-taking method.
            h(self.state_handler_ctx, self, old, new);
        }
    }
}

/// Copy `payload` into queue-owned memory, append the record, and wake the
/// writer. Safe to call from any thread (MPSC). On a closed connection the
/// frame is dropped (the writer is gone / draining).
fn enqueue(
    self: *Connection,
    stream: StreamId,
    ftype: protocol.FrameType,
    channel: u128,
    payload: []const u8,
) !void {
    const owned = try self.alloc.dupe(u8, payload);

    self.write_mutex.lock();
    defer self.write_mutex.unlock();
    try self.enqueueOwnedLocked(stream, ftype, channel, owned);
}

/// Queue a frame whose payload the queue now OWNS (freed by the writer, or
/// here on drop/failure). `write_mutex` held — for callers that must make a
/// state change and its frame one atomic step (the metrics fan-out).
pub fn enqueueOwnedLocked(
    self: *Connection,
    stream: StreamId,
    ftype: protocol.FrameType,
    channel: u128,
    owned: []u8,
) !void {
    if (self.closed) {
        // Drop: nothing will ever send it. Free here, not in the writer.
        self.alloc.free(owned);
        return;
    }
    errdefer self.alloc.free(owned);
    // Bounded (T3028): a peer that stops reading must not let this queue
    // grow without limit. An empty queue always has room, so one frame
    // larger than the limit still goes.
    if (self.queued_bytes > 0 and self.queued_bytes + owned.len > self.queue_limit_bytes) {
        if (!self.queue_full_logged) {
            self.queue_full_logged = true;
            std.log.scoped(.remote_conn).warn(
                "outbound queue full ({d} bytes queued, limit {d}): the agent is not reading; refusing frames until it drains",
                .{ self.queued_bytes, self.queue_limit_bytes },
            );
        }
        return error.WriteQueueFull;
    }
    try self.write_queue.append(self.alloc, .{
        .stream = stream,
        .ftype = ftype,
        .channel = channel,
        .payload = owned,
    });
    self.queued_bytes += owned.len;
    self.write_cond.signal();
}

/// Mark the connection closed and wake the writer so it drains and exits.
fn signalClose(self: *Connection) void {
    self.write_mutex.lock();
    defer self.write_mutex.unlock();
    self.closed = true;
    self.write_cond.signal();
}

/// Idempotent teardown: mark closed, close both streams (unblocking the
/// readers' blocking `read`s), wake the writer, and join all three threads.
/// Any frames still queued are dropped and freed (by the writer on its way
/// out, or here if the writer never started). Safe to call multiple times.
///
/// We must NOT hold `state_mutex` while joining: the control reader takes
/// `state_mutex` inside `completeHandshake`, so holding it across the join
/// would deadlock against a reader still finishing its handshake. Instead we
/// claim the threads under a brief lock, release it, then join unlocked.
pub fn shutdown(self: *Connection) void {
    self.state_mutex.lock();
    const writer = self.writer_thread;
    const control = self.control_thread;
    const data = self.data_thread;
    const heartbeat = self.heartbeat_thread;
    self.writer_thread = null;
    self.control_thread = null;
    self.data_thread = null;
    self.heartbeat_thread = null;
    self.state_mutex.unlock();

    // Wake the writer to drain-and-exit, unblock both reader reads, and wake the
    // heartbeat thread out of its interval sleep so it exits promptly.
    self.signalClose();
    self.control.close();
    self.data.close();
    self.hb_wake.set();

    // Unblock the heartbeat thread if it is still parked on the handshake event
    // (shutdown before the handshake completed): publish a failed handshake here
    // BEFORE joining, mirroring the post-join unblock below. (The post-join block
    // remains for the reader-completes-handshake race.)
    if (heartbeat != null and !self.handshake_done.isSet()) {
        self.completeHandshake(error.Incompatible);
    }

    // Fail every parked RPC caller BEFORE joining so an OPEN/ATTACH blocked on
    // `done.wait()` wakes promptly (its caller may be the thread joining nothing
    // here, but in general it is a separate caller thread). After the readers
    // join, no new slot can be filled, so do it once here; callers remove their
    // own slot, but mark+set unblocks them regardless. (Filling under the lock,
    // setting after — same claim-then-act discipline as the handshake unblock.)
    self.failPendingRpcs();

    if (writer) |t| t.join();
    if (control) |t| t.join();
    if (data) |t| t.join();
    if (heartbeat) |t| t.join();

    self.state_mutex.lock();
    defer self.state_mutex.unlock();

    // If the writer never ran (start failed before spawning it), free any
    // payloads it would have freed. After a normal run the queue is empty.
    for (self.write_queue.items) |f| self.alloc.free(f.payload);
    self.write_queue.clearRetainingCapacity();
    self.queued_bytes = 0;

    // Unblock anyone still waiting on the handshake (e.g. shutdown before the
    // peer HELLO arrived) so they don't hang. Leaves a prior result intact.
    if (!self.handshake_done.isSet()) {
        self.negotiated = error.Incompatible;
        self.handshake_done.set();
    }
}

/// True while any of this connection's own threads is still unjoined. Read
/// under `state_mutex` because `shutdown` claims the handles under it.
pub fn threadsLive(self: *Connection) bool {
    self.state_mutex.lock();
    defer self.state_mutex.unlock();
    return self.writer_thread != null or
        self.control_thread != null or
        self.data_thread != null or
        self.heartbeat_thread != null;
}

/// Free the connection. `shutdown` is the caller's job and normally ran
/// already; when it did not, `destroy` runs it here rather than asserting.
///
/// It used to assert instead, and an assert is the wrong instrument for
/// this: it fires only when a thread happens to still be live at teardown,
/// which makes it a crash in Debug and silence — a use-after-free, since
/// the reader keeps pushing into memory the caller is about to free — in
/// ReleaseFast. An error path that returns before `shutdown` is easy to
/// write and the failure surfaces far away from it (T693).
pub fn destroy(self: *Connection, alloc: Allocator) void {
    if (self.threadsLive()) self.shutdown();

    // Defensive: ensure no thread is still live and the queue is drained.
    assert(self.writer_thread == null);
    assert(self.control_thread == null);
    assert(self.data_thread == null);
    assert(self.heartbeat_thread == null);
    self.write_queue.deinit(alloc);
    self.channels.deinit();
    if (self.peer_hostname) |h| alloc.free(h);
    if (self.peer_build_version) |v| alloc.free(v);
    // Any panes still registered at destroy (the caller didn't close/detach
    // them) are freed here so the connection owns no leaks. Their channels were
    // already deregistered-or-irrelevant since all threads have joined.
    // Through the SAME helper `teardownPane` uses, deliberately: this loop was
    // a hand-copy of that free list and had already drifted from it — it never
    // freed `pane.tty`, so a connection dropped while an attached pane carried
    // an agent-side tty path leaked it (T811).
    var it = self.panes.iterator();
    while (it.next()) |entry| self.freePaneOwned(entry.value_ptr.*);
    self.panes.deinit(alloc);
    self.early_stream_pos.deinit(alloc);
    // The pending map must be empty after `shutdown` (it fails+removes all).
    assert(self.pending.count() == 0);
    self.pending.deinit(alloc);
    alloc.destroy(self);
}




// =============================================================================
// Tests
// =============================================================================

// Pull in the ssh Transport test suite (§4.1) so `zig test src/remote/connection.zig`
// exercises the real `connection.Stream`-over-ssh implementation alongside the
// in-memory loopback transport tests in the connection_test_*.zig planes.
test {
    _ = @import("ssh_transport.zig");
    _ = @import("connection_test_harness.zig");
    _ = @import("connection_test_transport.zig");
    _ = @import("connection_test_health.zig");
    _ = @import("connection_test_channels.zig");
    _ = @import("connection_test_push.zig");
    _ = @import("connection_test_rpc.zig");
    _ = @import("connection_test_attach.zig");
}
