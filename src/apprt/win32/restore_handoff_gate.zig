//! Cold Restore All reveal policy (T4664). The caller only counts terminals
//! actually on show whose first frame, current tree and scrollbar are ready.
pub const timeout_ms: i64 = 2000;

/// A window's part in it, held by value: only the front workspace of a cold
/// Restore All defers its first commit, and the frame timer reads this, so no
/// pane pointer survives a close or another hand-off.
pub const State = struct {
    cold: bool = false,
    started_ms: ?i64 = null,
    /// The host's whole-desk upload count when the adoption began.
    desk_full0: u32 = 0,
};

pub const Decision = enum { pending, ready, timed_out, refused };

pub fn decide(start_ms: i64, now_ms: i64, visible: usize, ready: usize, refused: bool) Decision {
    if (visible == 0 or ready == visible) return .ready;
    if (refused) return .refused;
    if (now_ms -| start_ms >= timeout_ms) return .timed_out;
    return .pending;
}
