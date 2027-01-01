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

test "T4665 a switch waits for the viewers on show, and only so long" {
    const t = gate.viewer_timeout_ms;
    // No terminal to wait for: the viewers alone decide.
    try std.testing.expectEqual(gate.Decision.pending, gate.decideAll(1000, 1001, 0, 0, 1, false));
    try std.testing.expectEqual(gate.Decision.ready, gate.decideAll(1000, 1001, 0, 0, 0, false));
    try std.testing.expectEqual(gate.Decision.pending, gate.decideAll(1000, 1000 + t - 1, 0, 0, 2, false));
    try std.testing.expectEqual(gate.Decision.timed_out, gate.decideAll(1000, 1000 + t, 0, 0, 1, false));
    try std.testing.expectEqual(gate.Decision.refused, gate.decideAll(1000, 1001, 0, 0, 1, true));
    // The person clicked: a page never holds as long as a cold restore may.
    try std.testing.expect(t < gate.timeout_ms);
}

test "T4665 a cold restore still waits its own limit for a terminal, viewers or not" {
    const t = gate.viewer_timeout_ms;
    try std.testing.expectEqual(gate.Decision.pending, gate.decideAll(1000, 1000 + t, 1, 0, 1, false));
    try std.testing.expectEqual(gate.Decision.timed_out, gate.decideAll(1000, 1000 + gate.timeout_ms, 1, 0, 0, false));
    // Its terminal came first: the page may still hold inside its own limit.
    try std.testing.expectEqual(gate.Decision.pending, gate.decideAll(1000, 1000 + t - 1, 1, 1, 1, false));
    try std.testing.expectEqual(gate.Decision.timed_out, gate.decideAll(1000, 1000 + t, 1, 1, 1, false));
}
