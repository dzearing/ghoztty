//! T4511: drop a composition frame whose pane was resized while it waited
//! for the swap chain's next slot, at the moment the resize lands.
//!
//! A pane on the composition path presents at most once per compose: before
//! drawing into the chain, `Presenter.begin` waits on the chain's frame
//! latency object (T2968). After every present the renderer usually draws
//! one more frame at the same size, and that frame sits in the wait for most
//! of a compose. When a held edge-drag step resizes the pane during that wait,
//! the frame is already stale - T2418's check drops it after the wait - but
//! the renderer cannot start the new-size frame until the wait ends, so the
//! new size misses the compose that the frame change (released into it by the
//! grow latch) takes. The window then composes the grown frame around the old
//! terminal: the 6 px page-short-of-its-bar strip on 2-6 frames of a grow film
//! (t4419-fix5-63580: wake 091039 -> comp-begin 096994 -> pane-size 101988 ->
//! comp-begun 254620, new size presented 262660).
//!
//! Here the wait is woken by the pane's resize as well (`Surface.resize_wake`,
//! set in the pane's `WM_SIZE`), and a frame the resize outran is dropped then,
//! so the renderer draws the new size during the wait and the new frame takes
//! the slot the stale one would have.
//!
//! At most one frame is dropped this way per present, so a drag that resizes
//! faster than a frame draws never leaves the pane without a present.
//! `GHOZTTY_RESIZE_STALE_DROP=1` turns it on until a night film shows grows
//! clean under it (the off-desktop test desktop does not throttle presents,
//! so it cannot tell).

const std = @import("std");
const builtin = @import("builtin");

const HANDLE = ?*anyopaque;
const WAIT_OBJECT_0: u32 = 0;
const WAIT_TIMEOUT: u32 = 258;
extern "kernel32" fn WaitForMultipleObjects(u32, [*]const HANDLE, i32, u32) callconv(.winapi) u32;

var on_state: ?bool = null;

/// `GHOZTTY_RESIZE_STALE_DROP=1`, read once.
pub fn on() bool {
    if (on_state) |v| return v;
    var buf: [8]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const raw = std.process.getEnvVarOwned(fba.allocator(), "GHOZTTY_RESIZE_STALE_DROP") catch null;
    const v = if (raw) |r| std.mem.eql(u8, r, "1") else false;
    on_state = v;
    return v;
}

/// What ended the wait.
pub const Woken = enum { token, resized, timeout, none };

/// The outcome of one `WaitForMultipleObjects` over [latency, wake].
pub fn classify(rc: u32) Woken {
    return switch (rc) {
        WAIT_OBJECT_0 => .token,
        WAIT_OBJECT_0 + 1 => .resized,
        else => .timeout,
    };
}

/// May a frame be dropped early? Only one drawn for a size the pane no longer
/// has (`outlived`, T2418's rule), and only once per present (`dropped`).
pub fn shouldDrop(woken: Woken, outlived: bool, dropped: bool) bool {
    return woken == .resized and outlived and !dropped;
}

/// Wait for the chain's slot the way `Presenter.begin` does, but wake on the
/// pane's resize too. `token` is the presenter's `latency_token`: set when
/// the slot is taken, and on a timeout as well, so `begin` draws at once
/// instead of waiting a second time (`end` clears it at the next present).
pub fn awaitToken(latency: HANDLE, token: *bool, wake: HANDLE, timeout_ms: u32) Woken {
    if (comptime builtin.os.tag != .windows) return .none;
    const l = latency orelse return .none;
    if (token.*) return .token;
    const hs = [2]HANDLE{ l, wake };
    const w = classify(WaitForMultipleObjects(2, &hs, 0, timeout_ms));
    if (w != .resized) token.* = true;
    return w;
}

test "only a resize that outran the frame drops it, once per present (T4511)" {
    try std.testing.expect(shouldDrop(.resized, true, false));
    // A resize to the size the frame was drawn at keeps it.
    try std.testing.expect(!shouldDrop(.resized, false, false));
    // A second resize before a present keeps the frame: the pane never starves.
    try std.testing.expect(!shouldDrop(.resized, true, true));
    // The slot or a timeout presents as before.
    try std.testing.expect(!shouldDrop(.token, true, false));
    try std.testing.expect(!shouldDrop(.timeout, true, false));
}

test "the wait's return codes map to what woke it (T4511)" {
    try std.testing.expectEqual(Woken.token, classify(0));
    try std.testing.expectEqual(Woken.resized, classify(1));
    try std.testing.expectEqual(Woken.timeout, classify(WAIT_TIMEOUT));
    try std.testing.expectEqual(Woken.timeout, classify(0xFFFF_FFFF));
}

test "a resize wakes the wait before the slot does, and leaves the token free (T4511)" {
    if (builtin.os.tag != .windows) return error.SkipZigTest;
    const k = struct {
        extern "kernel32" fn CreateEventW(?*anyopaque, i32, i32, ?[*:0]const u16) callconv(.winapi) HANDLE;
        extern "kernel32" fn SetEvent(HANDLE) callconv(.winapi) i32;
        extern "kernel32" fn CloseHandle(HANDLE) callconv(.winapi) i32;
    };
    const latency = k.CreateEventW(null, 0, 0, null);
    defer _ = k.CloseHandle(latency);
    const wake = k.CreateEventW(null, 0, 0, null);
    defer _ = k.CloseHandle(wake);
    var token = false;
    _ = k.SetEvent(wake);
    try std.testing.expectEqual(Woken.resized, awaitToken(latency, &token, wake, 1000));
    try std.testing.expect(!token);
    _ = k.SetEvent(latency);
    try std.testing.expectEqual(Woken.token, awaitToken(latency, &token, wake, 1000));
    try std.testing.expect(token);
    // Holding the slot already: no wait at all.
    try std.testing.expectEqual(Woken.token, awaitToken(latency, &token, wake, 0));
    // Nothing signals: a timeout, and `begin` is told not to wait again.
    token = false;
    try std.testing.expectEqual(Woken.timeout, awaitToken(latency, &token, wake, 1));
    try std.testing.expect(token);
}
