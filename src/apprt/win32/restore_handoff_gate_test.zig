//! T4664: pure decision for a cold Restore All hand-off. Window walks its
//! visible terminals; no pane snapshots, allocations, or UI-thread wait.
const std = @import("std");
const gate = @import("restore_handoff_gate.zig");

test "T4664 cold restore waits for a presented current-tree picture and scrollbar" {
    try std.testing.expectEqual(gate.Decision.pending, gate.decide(1000, 1001, 1, 0, false));
    try std.testing.expectEqual(gate.Decision.ready, gate.decide(1000, 1002, 1, 1, false));
    try std.testing.expectEqual(gate.Decision.pending, gate.decide(1000, 1002, 2, 1, false));
    try std.testing.expectEqual(gate.Decision.ready, gate.decide(1000, 1003, 2, 2, false));
}

test "T4664 cold restore timeout and refused renderer release the hold" {
    try std.testing.expectEqual(gate.Decision.pending, gate.decide(1000, 1000 + gate.timeout_ms - 1, 1, 0, false));
    try std.testing.expectEqual(gate.Decision.timed_out, gate.decide(1000, 1000 + gate.timeout_ms, 1, 0, false));
    try std.testing.expectEqual(gate.Decision.refused, gate.decide(1000, 1001, 1, 0, true));
}

test "T4664 viewer-only restore has no visible terminals to wait for" {
    try std.testing.expectEqual(gate.Decision.ready, gate.decide(1000, 1000, 0, 0, false));
}
