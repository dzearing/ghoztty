const connection = @import("connection.zig");

const std = @import("std");
const protocol = @import("protocol.zig");

const Connection = connection.Connection;
const assert = connection.assert;

// -----------------------------------------------------------------------------
// Heartbeat payload (PING / PONG, §6.4)
// -----------------------------------------------------------------------------

/// The binary payload of a `.ping`/`.pong` control frame (§6.4 "control frames
/// carry dwell-adjusted timestamp/timestamp_reply + frame seq"). We keep a tiny
/// fixed binary form (no JSON) so heartbeats are cheap on the hot control lane:
///
///   `hb_seq u64 BE | send_ms u64 BE | reply_ms u64 BE`
///
/// - `hb_seq`   — a heartbeat sequence the heartbeat driver owns (NOT the wire
///   `frame_seq`, which is owned solely by the writer thread). PONGs echo it so
///   we can match a reply to its outstanding PING and ignore stale/duplicate ones.
/// - `send_ms`  — the client clock (ms) when the PING was stamped. Echoed in the
///   PONG so RTT = now − send_ms is computed without per-ping bookkeeping of the
///   send time (the agent reflects it back verbatim).
/// - `reply_ms` — set in a PONG to the responder's clock when it replied (unused
///   by the v1 one-way RTT calc; reserved for dwell adjustment, §6.4). 0 in a PING.
pub const Heartbeat = struct {
    hb_seq: u64,
    send_ms: u64,
    reply_ms: u64 = 0,

    pub const encoded_len = 8 + 8 + 8;

    pub fn encodeInto(self: Heartbeat, dst: []u8) []u8 {
        assert(dst.len >= encoded_len);
        std.mem.writeInt(u64, dst[0..8], self.hb_seq, .big);
        std.mem.writeInt(u64, dst[8..16], self.send_ms, .big);
        std.mem.writeInt(u64, dst[16..24], self.reply_ms, .big);
        return dst[0..encoded_len];
    }

    pub fn decode(payload: []const u8) protocol.ProtocolError!Heartbeat {
        if (payload.len < encoded_len) return error.MalformedPayload;
        return .{
            .hb_seq = std.mem.readInt(u64, payload[0..8], .big),
            .send_ms = std.mem.readInt(u64, payload[8..16], .big),
            .reply_ms = std.mem.readInt(u64, payload[16..24], .big),
        };
    }
};

// -----------------------------------------------------------------------------
// RttEstimator (RFC 6298, §6.4) — pure
// -----------------------------------------------------------------------------

/// Smoothed round-trip-time estimator per RFC 6298 (§6.4). Units are
/// **milliseconds** throughout (samples in, SRTT/RTTVAR/RTO out). Pure: no
/// threads, no clock — feed it measured RTT samples and read the smoothed values.
///
/// First sample seeds `SRTT = R`, `RTTVAR = R/2`. Subsequent samples apply the
/// standard α=1/8, β=1/4 EWMA updates; RTO = SRTT + K·RTTVAR with K=4, clamped
/// to a 1 ms floor (we have no 1 s minimum like TCP — this is an app heartbeat,
/// not a retransmit timer).
pub const RttEstimator = struct {
    /// α = 1/8, β = 1/4, K = 4 (RFC 6298 §2). Held as f64 for the EWMA math.
    const alpha: f64 = 1.0 / 8.0;
    const beta: f64 = 1.0 / 4.0;
    const k: f64 = 4.0;

    /// Health buckets (§6.4): green <~80 ms SRTT, yellow up to ~250 ms, red above.
    /// `unknown` until the first sample lands.
    pub const Health = enum { unknown, green, yellow, red };
    pub const green_max_ms: f64 = 80.0;
    const yellow_max_ms: f64 = 250.0;

    srtt: f64 = 0,
    rttvar: f64 = 0,
    /// False until the first `addSample`, so seeding vs. update is unambiguous.
    seeded: bool = false,

    /// Feed one measured RTT sample (ms). Applies the RFC 6298 seed-or-update.
    pub fn addSample(self: *RttEstimator, rtt_ms: f64) void {
        const r = if (rtt_ms < 0) 0 else rtt_ms;
        if (!self.seeded) {
            self.srtt = r;
            self.rttvar = r / 2.0;
            self.seeded = true;
            return;
        }
        // RTTVAR ← (1−β)·RTTVAR + β·|SRTT − R|   (uses the OLD SRTT, per RFC 6298)
        self.rttvar = (1.0 - beta) * self.rttvar + beta * @abs(self.srtt - r);
        // SRTT   ← (1−α)·SRTT + α·R
        self.srtt = (1.0 - alpha) * self.srtt + alpha * r;
    }

    /// Smoothed RTT (ms), rounded. 0 before the first sample.
    pub fn srttMs(self: RttEstimator) u32 {
        if (!self.seeded) return 0;
        return @intFromFloat(@round(self.srtt));
    }

    /// Retransmit-style timeout (ms) = SRTT + K·RTTVAR, floored at 1 ms. The
    /// heartbeat driver uses this only as an advisory; missed-ack counting is the
    /// authoritative loss signal.
    pub fn rtoMs(self: RttEstimator) u32 {
        if (!self.seeded) return 0;
        const rto = self.srtt + k * self.rttvar;
        return @intFromFloat(@round(@max(rto, 1.0)));
    }

    /// Health badge bucket from the current SRTT (§6.4).
    pub fn health(self: RttEstimator) Health {
        if (!self.seeded) return .unknown;
        if (self.srtt < green_max_ms) return .green;
        if (self.srtt < yellow_max_ms) return .yellow;
        return .red;
    }
};

// -----------------------------------------------------------------------------
// LinkState FSM (§5.1/§5.2) — pure
// -----------------------------------------------------------------------------

/// The connection-lifecycle state machine (§5.1), driven by explicit events. Pure
/// and side-effect-free: it owns no threads and reads no wall clock except through
/// the injected `nowMs` (defaults to real monotonic). It *decides* state and
/// computes the reconnect backoff; it does NOT actually reconnect (next increment).
///
/// Threading: `LinkState` is NOT internally synchronized. `Connection` owns one and
/// guards every access with `state_mutex` (the same lock that guards the thread
/// handles), so all transitions are serialized.
pub const LinkState = struct {
    /// §5.1 states. `reattaching` is entered only by `onResyncDone`'s precondition
    /// in the real flow; this increment exposes the transition but never drives a
    /// real resync (so `reconnecting → reattaching` is a future-increment edge that
    /// `markReattaching` makes available for tests/next increment).
    pub const State = enum { connected, degraded, reconnecting, reattaching, dead };

    /// §5.1 thresholds (missed heartbeat counts). ~2 missed → degraded; 3 missed
    /// (or any transport error) → reconnecting.
    pub const degraded_misses: u32 = 2;
    pub const reconnect_misses: u32 = 3;

    /// Full-jitter backoff schedule (§5.1): base 500 ms, cap 30 s, reset on success.
    pub const backoff_base_ms: u64 = 500;
    pub const backoff_cap_ms: u64 = 30_000;
    /// Attempts beyond which we give up and declare the session DEAD (§5.1 "backoff
    /// cap exceeded"). The delay caps well before this; this bounds total wall time.
    pub const max_attempts: u32 = 10;

    state: State = .connected,
    /// Reconnect attempt counter; index into the (capped) backoff schedule. Reset to
    /// 0 on any success (`onHeartbeatAck`/`onResyncDone`).
    attempt: u32 = 0,
    /// Injected PRNG for full-jitter backoff (deterministic in tests via a seed).
    rand: std.Random,

    pub fn init(rand: std.Random) LinkState {
        return .{ .rand = rand };
    }

    /// A heartbeat PONG (or any authentic packet) arrived: §5.1 "any authentic pkt
    /// → CONNECTED". Clears the reconnect attempt counter. No-op if already dead.
    pub fn onHeartbeatAck(self: *LinkState) void {
        if (self.state == .dead) return;
        self.state = .connected;
        self.attempt = 0;
    }

    /// `missed` heartbeats in a row with no ack (§5.1). 2 → degraded, 3+ → reconnecting.
    /// Monotonic w.r.t. the running count; never downgrades dead.
    pub fn onHeartbeatMissed(self: *LinkState, missed: u32) void {
        if (self.state == .dead) return;
        if (missed >= reconnect_misses) {
            self.toReconnecting();
        } else if (missed >= degraded_misses) {
            // Only slide *into* degraded from a healthier state; don't pull
            // reconnecting back to degraded on a still-missing tick.
            if (self.state == .connected) self.state = .degraded;
        }
    }

    /// A transport-level error (reader EOF / write failure, §5.2): jump straight to
    /// reconnecting regardless of the missed count.
    pub fn onTransportError(self: *LinkState) void {
        if (self.state == .dead) return;
        self.toReconnecting();
    }

    /// The sequence-anchored resync finished (§5.4/§7.3): REATTACHING → CONNECTED.
    /// Only meaningful from `reattaching`; clears the attempt counter on success.
    pub fn onResyncDone(self: *LinkState) void {
        if (self.state == .dead) return;
        self.state = .connected;
        self.attempt = 0;
    }

    /// The agent evicted us (DETACHED, §5.3) or the session is gone: terminal DEAD.
    pub fn onSessionGone(self: *LinkState) void {
        self.state = .dead;
    }

    /// Mark that the (future) reconnect succeeded in re-dialing and we are applying
    /// the snapshot. RECONNECTING → REATTACHING. Exposed for the next increment.
    pub fn markReattaching(self: *LinkState) void {
        if (self.state == .reconnecting) self.state = .reattaching;
    }

    fn toReconnecting(self: *LinkState) void {
        // Entering reconnecting from a live state starts a fresh backoff schedule.
        if (self.state == .connected or self.state == .degraded) self.attempt = 0;
        self.state = .reconnecting;
    }

    /// Compute the next full-jitter backoff delay (ms) and advance the attempt
    /// counter (§5.1). The uncapped ceiling is `base · 2^attempt`; we clamp it to
    /// `cap`, then pick a uniform random delay in `[0, ceiling]` (AWS "full jitter").
    /// When `attempt` exceeds `max_attempts` the caller should treat the link as
    /// DEAD; `nextBackoffMs` still returns the capped delay so callers that ignore
    /// the cap don't get UB. `onHeartbeatAck`/`onResyncDone` reset `attempt`.
    pub fn nextBackoffMs(self: *LinkState) u64 {
        const attempt = self.attempt;
        self.attempt +%= 1;
        // ceiling = base << attempt, saturating at the cap (avoid u64 shift UB).
        const shift: u6 = @intCast(@min(attempt, 40));
        const raw_ceiling = backoff_base_ms *| (@as(u64, 1) << shift);
        const ceiling = @min(raw_ceiling, backoff_cap_ms);
        return self.rand.intRangeAtMost(u64, 0, ceiling);
    }

    /// True once we've exhausted the reconnect budget (§5.1 "backoff cap exceeded").
    pub fn attemptsExhausted(self: LinkState) bool {
        return self.attempt >= max_attempts;
    }
};

/// Injected millisecond clock. Defaults to a real monotonic-ish source; tests
/// inject a fake so heartbeat/RTT logic is deterministic without wall-clock sleeps.
pub const Clock = struct {
    ctx: *anyopaque,
    nowMs: *const fn (ctx: *anyopaque) u64,

    pub fn now(self: Clock) u64 {
        return self.nowMs(self.ctx);
    }

    /// The default real clock: a monotonic millisecond counter. `ctx` is unused.
    pub fn real() Clock {
        return .{ .ctx = undefined, .nowMs = realNowMs };
    }
    fn realNowMs(_: *anyopaque) u64 {
        // Monotonic on darwin/linux (UPTIME_RAW / BOOTTIME); falls back to wall
        // clock only if the monotonic clock is unavailable.
        const inst = std.time.Instant.now() catch {
            return @intCast(@max(std.time.milliTimestamp(), 0));
        };
        // Convert the platform Instant to ms via its ns-since an epoch-ish zero.
        // `since` needs an earlier instant; use a process-lifetime anchor.
        return @intCast(@divFloor(instantNs(inst), std.time.ns_per_ms));
    }
    fn instantNs(inst: std.time.Instant) u128 {
        if (@TypeOf(inst.timestamp) == u64) return inst.timestamp;
        const ts = inst.timestamp;
        return @as(u128, @intCast(ts.sec)) * std.time.ns_per_s + @as(u128, @intCast(ts.nsec));
    }
};

/// State-change observer (§6.4 health badge / §5.x banners). Fired by the
/// `Connection` AFTER a transition, with the old and new state. Invoked while
/// holding `state_mutex` — the handler must NOT call back into `Connection`
/// methods that take `state_mutex` (it would deadlock); copy what it needs and
/// return promptly.
pub const StateHandler = *const fn (ctx: *anyopaque, conn: *Connection, old: LinkState.State, new: LinkState.State) void;
