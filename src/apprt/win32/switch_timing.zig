//! What a single-window workspace switch costs from where the user stands
//! (T4634): from the sidebar click to the first compositor frame that can
//! carry the adopter's commit.
//!
//! `workspace hand-off ... total_us` measured only the surrender + adopt work;
//! the click was a loop turn earlier and the picture lands at a vblank after
//! the commit, so the number the user feels was never on the log. The click is
//! stamped in QPC ticks when the sidebar asks for the switch, and the hand-off
//! line now carries `click_to_commit_us` (the work, plus the loop turn) and
//! `click_to_present_us` (that, rounded up to the next vblank DWM reports).
const std = @import("std");
const w32 = @import("win32.zig");

/// Byte offsets into the packed `DWM_TIMING_INFO` (dwmapi.h is pshpack1).
const qpc_refresh_period_offset: usize = 12;
const qpc_vblank_offset: usize = 28;

pub fn nowQpc() u64 {
    return std.os.windows.QueryPerformanceCounter();
}

pub fn qpcToUs(ticks: u64) u64 {
    const freq = std.os.windows.QueryPerformanceFrequency();
    if (freq == 0) return 0;
    return @intCast((@as(u128, ticks) * std.time.us_per_s) / freq);
}

/// The first vblank at or after `at`, given one vblank `vblank` and the
/// refresh `period` (all QPC ticks). A vblank in the future already is one.
pub fn nextVblank(at: u64, vblank: u64, period: u64) u64 {
    if (period == 0 or vblank >= at) return @max(at, vblank);
    const behind = at - vblank;
    const n = (behind + period - 1) / period;
    return vblank + n * period;
}

/// DWM's last vblank and refresh period in QPC ticks, or null.
fn dwmVblank() ?struct { vblank: u64, period: u64 } {
    var info: [w32.DWM_TIMING_INFO_SIZE]u8 align(8) = [_]u8{0} ** w32.DWM_TIMING_INFO_SIZE;
    std.mem.writeInt(u32, info[0..4], w32.DWM_TIMING_INFO_SIZE, .little);
    if (w32.DwmGetCompositionTimingInfo(null, &info) < 0) return null;
    const period = std.mem.readInt(u64, info[qpc_refresh_period_offset..][0..8], .little);
    const vblank = std.mem.readInt(u64, info[qpc_vblank_offset..][0..8], .little);
    if (period == 0 or vblank == 0) return null;
    return .{ .vblank = vblank, .period = period };
}

pub const Measured = struct { click_to_commit_us: u64, click_to_present_us: u64 };

/// The click at `clicked_qpc`, the commit just made: both spans, in us.
pub fn measure(clicked_qpc: u64) Measured {
    const committed = nowQpc();
    const to_commit = if (committed > clicked_qpc) committed - clicked_qpc else 0;
    const present = if (dwmVblank()) |d| nextVblank(committed, d.vblank, d.period) else committed;
    const to_present = if (present > clicked_qpc) present - clicked_qpc else 0;
    return .{ .click_to_commit_us = qpcToUs(to_commit), .click_to_present_us = qpcToUs(to_present) };
}

test "T4634: the commit lands on the first vblank at or after it" {
    // On a vblank: that one.
    try std.testing.expectEqual(@as(u64, 1000), nextVblank(1000, 1000, 100));
    // Just after: the next.
    try std.testing.expectEqual(@as(u64, 1100), nextVblank(1001, 1000, 100));
    // Several periods on: rounded up, never down.
    try std.testing.expectEqual(@as(u64, 1500), nextVblank(1450, 1000, 100));
    try std.testing.expectEqual(@as(u64, 1500), nextVblank(1500, 1000, 100));
    // DWM's vblank already ahead of the commit: that one.
    try std.testing.expectEqual(@as(u64, 2000), nextVblank(1500, 2000, 100));
    // No period known: the commit itself.
    try std.testing.expectEqual(@as(u64, 1450), nextVblank(1450, 1000, 0));
}
