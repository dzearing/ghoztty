//! The adopt's whole-window paint, one window at a time (T4658).
//!
//! `adoptWindow` paints the shared window under the host's commit hold, so
//! the desk, the bands and every pane's own pixels go up in the one commit the
//! release makes (T4607). It used to be a single `RedrawWindow` with
//! `RDW_ALLCHILDREN | RDW_UPDATENOW`, and that walks into windows this thread
//! does not own: WebView2's browser-process children under each viewer. An
//! `RDW_UPDATENOW` paint of another thread's window is a synchronous send, so
//! the switch waited on the browser's UI thread, and `a_redraw` read 46-67 ms
//! on a release build while every window of ours painted in a few.
//!
//! Here the top-level paints first, then each visible descendant on THIS
//! thread, each on its own (`RDW_NOCHILDREN`: the walk reaches every level).
//! Another thread's window is skipped: it draws itself, through its own
//! swap chain, and nothing of the adopt is in its pixels. The same reason the
//! drag burst names its viewers' bars instead of `RDW_ALLCHILDREN`
//! (`window_resize.zig`, "by name, not RDW_ALLCHILDREN").
//!
//! What each part cost is returned, so the `workspace hand-off redraw` line
//! says whether the step is the top-level's paint or a child's.
const std = @import("std");
const w32 = @import("win32.zig");
const prof = @import("handoff_profile.zig");

pub const Stats = struct {
    /// Descendants of this thread that were painted.
    own: u32 = 0,
    /// Descendants of another thread (or process) that were left alone.
    foreign: u32 = 0,
    /// Hidden descendants (nothing to paint).
    hidden: u32 = 0,
    top_us: u64 = 0,
    children_us: u64 = 0,
    /// The slowest descendant painted, and its window class.
    slowest_us: u64 = 0,
    slowest_class: [32]u8 = [_]u8{0} ** 32,
    slowest_len: usize = 0,

    pub fn slowestClass(self: *const Stats) []const u8 {
        return self.slowest_class[0..self.slowest_len];
    }
};

/// What the walk does with one descendant.
pub const Verdict = enum { paint, foreign, hidden };

/// Pure: a window on another thread is never painted from here, and a hidden
/// one has nothing to paint.
pub fn classify(child_tid: u32, own_tid: u32, visible: bool) Verdict {
    if (child_tid != own_tid) return .foreign;
    if (!visible) return .hidden;
    return .paint;
}

const flags = w32.RDW_INVALIDATE | w32.RDW_UPDATENOW | w32.RDW_NOCHILDREN;

const Walk = struct {
    tid: u32,
    stats: *Stats,
};

/// Paint `hwnd` and every visible descendant this thread owns, now.
pub fn redraw(hwnd: w32.HWND) Stats {
    var stats: Stats = .{};
    var t = std.time.Timer.start() catch null;
    // Its painters timed one by one (`workspace hand-off paint`).
    prof.paintBegin();
    _ = w32.RedrawWindow(hwnd, null, null, flags | w32.RDW_FRAME);
    prof.paintLap(.p_finish);
    prof.paintEnd();
    if (t) |*tm| stats.top_us = tm.lap() / std.time.ns_per_us;
    var walk: Walk = .{ .tid = w32.GetCurrentThreadId(), .stats = &stats };
    _ = w32.EnumChildWindows(hwnd, &visit, @bitCast(@intFromPtr(&walk)));
    if (t) |*tm| stats.children_us = tm.read() / std.time.ns_per_us;
    return stats;
}

fn visit(child: w32.HWND, lparam: isize) callconv(.winapi) i32 {
    const walk: *Walk = @ptrFromInt(@as(usize, @bitCast(lparam)));
    const s = walk.stats;
    switch (classify(w32.GetWindowThreadProcessId(child, null), walk.tid, w32.IsWindowVisible(child) != 0)) {
        .foreign => s.foreign += 1,
        .hidden => s.hidden += 1,
        .paint => {
            s.own += 1;
            var t = std.time.Timer.start() catch null;
            _ = w32.RedrawWindow(child, null, null, flags);
            const us = if (t) |*tm| tm.read() / std.time.ns_per_us else 0;
            if (us >= s.slowest_us) {
                s.slowest_us = us;
                var wide: [32]u16 = undefined;
                const n: usize = @intCast(@max(0, w32.GetClassNameW(child, &wide, 32)));
                for (wide[0..n], 0..) |c, i| s.slowest_class[i] = if (c < 0x80) @intCast(c) else '?';
                s.slowest_len = n;
            }
        },
    }
    return 1;
}

test "classify: another thread's window is never painted from the adopt (T4658)" {
    try std.testing.expectEqual(Verdict.foreign, classify(7, 3, true));
    try std.testing.expectEqual(Verdict.foreign, classify(7, 3, false));
    try std.testing.expectEqual(Verdict.hidden, classify(3, 3, false));
    try std.testing.expectEqual(Verdict.paint, classify(3, 3, true));
}
