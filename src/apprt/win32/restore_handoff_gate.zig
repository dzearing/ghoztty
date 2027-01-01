//! Cold Restore All reveal policy (T4664). The caller only counts terminals
//! actually on show whose first frame, current tree and scrollbar are ready.
//!
//! T4665 added the other wait: a switch to a workspace whose viewer's web view
//! is still being made (a click during launch) holds the same way, on any
//! switch, until the page can hang in the window's tree.
pub const timeout_ms: i64 = 2000;

/// How long a viewer may hold a reveal. Far shorter than a cold restore's: the
/// person clicked, and the old workspace stays on screen meanwhile. It covers
/// the 10-200 ms a controller takes once the browser runs; past it the page
/// comes in late, as it always did.
pub const viewer_timeout_ms: i64 = 500;

/// A window's part in it, held by value: the frame timer reads this, so no
/// pane pointer survives a close or another hand-off.
pub const State = struct {
    cold: bool = false,
    started_ms: ?i64 = null,
    /// The terminals on show are waited for too (a cold Restore All's front).
    /// Any other switch waits for its viewers only.
    terminals: bool = false,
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

/// `decide`, with `viewers` pages on show still being made. The terminals'
/// wait comes first; `closing` ends either.
pub fn decideAll(start_ms: i64, now_ms: i64, visible: usize, ready: usize, viewers: usize, refused: bool) Decision {
    const terminals = decide(start_ms, now_ms, visible, ready, refused);
    if (terminals != .ready or viewers == 0) return terminals;
    if (refused) return .refused;
    if (now_ms -| start_ms >= viewer_timeout_ms) return .timed_out;
    return .pending;
}
