//! How many GL interop opens one pooled D3D11 device takes (T4506).
//!
//! The composition path shares a small pool of D3D11 devices between every
//! pane's GL context (T2968, T3746), and each context opens its device with
//! `wglDXOpenDeviceNV`. The NVIDIA driver on the dev box refuses the 16th
//! open on one device. Before T4506 a pane asked device 0, then 1, ... until
//! one said yes, so with N full devices every new pane collected N refusals.
//! At about 40 windows of two panes (75 refusals for 55 panes in one probe)
//! the GPU hung, Windows reset the engine (nvlddmkm event 153), the pane's
//! context read the reset as guilty, and the driver's present worker then
//! faulted in `DrvPresentBuffers`, taking the whole app down.
//!
//! Capping each device below the driver's limit, and skipping a full device
//! without asking the driver, made that stop: pane-sidebar-scroll-cost's
//! 40-window setup went from 4 of 5 runs crashing (each after a GPU reset) to
//! 5 of 5 clean with no reset. A cap of 10 still met one reset in ten runs;
//! a cap of 5 met none, so 5 is the default. `GHOZTTY_COMP_POOL_OPENS=<n>` moves the cap;
//! `0` lifts it (open until the driver refuses, the pre-T4506 shape).

const std = @import("std");
const builtin = @import("builtin");

/// GL contexts per pooled device by default: a third of the 15 the NVIDIA
/// driver accepts. At 10 the 40-window setup still met one GPU reset in ten
/// runs; at 5 it met none in twenty (T4506).
pub const default_opens_per_device: u32 = 5;

/// The cap `GHOZTTY_COMP_POOL_OPENS` asks for: unset or unparsable is the
/// default, `0` is no cap (null).
pub fn opensCapFrom(raw: ?[]const u8) ?u32 {
    const text = std.mem.trim(u8, raw orelse return default_opens_per_device, " \t\r\n");
    const n = std.fmt.parseInt(u32, text, 10) catch return default_opens_per_device;
    return if (n == 0) null else n;
}

/// The process's cap, read from the environment (Windows only).
pub fn opensCap() ?u32 {
    if (comptime builtin.os.tag != .windows) return null;
    const raw = std.process.getEnvVarOwned(std.heap.page_allocator, "GHOZTTY_COMP_POOL_OPENS") catch return opensCapFrom(null);
    defer std.heap.page_allocator.free(raw);
    return opensCapFrom(raw);
}

/// Take one of a device's open slots. False when the device already holds
/// `cap` opens; then the caller moves to the next device without asking the
/// driver. Atomic, so two renderer threads cannot both take the last slot.
pub fn tryReserve(count: *std.atomic.Value(u32), cap: ?u32) bool {
    const limit = cap orelse {
        _ = count.fetchAdd(1, .monotonic);
        return true;
    };
    var cur = count.load(.monotonic);
    while (cur < limit) {
        cur = count.cmpxchgWeak(cur, cur + 1, .monotonic, .monotonic) orelse return true;
    }
    return false;
}

/// Give back a slot `tryReserve` took (the open failed, or the pane closed).
pub fn release(count: *std.atomic.Value(u32)) void {
    _ = count.fetchSub(1, .monotonic);
}

test "opensCapFrom: unset and junk are the default, 0 lifts the cap" {
    try std.testing.expectEqual(@as(?u32, default_opens_per_device), opensCapFrom(null));
    try std.testing.expectEqual(@as(?u32, default_opens_per_device), opensCapFrom("many"));
    try std.testing.expectEqual(@as(?u32, null), opensCapFrom("0"));
    try std.testing.expectEqual(@as(?u32, 4), opensCapFrom(" 4\r\n"));
}

test "tryReserve stops at the cap and release frees a slot" {
    var c = std.atomic.Value(u32).init(0);
    try std.testing.expect(tryReserve(&c, 2));
    try std.testing.expect(tryReserve(&c, 2));
    try std.testing.expect(!tryReserve(&c, 2));
    try std.testing.expectEqual(@as(u32, 2), c.load(.monotonic));
    release(&c);
    try std.testing.expect(tryReserve(&c, 2));
}

test "tryReserve with no cap always takes a slot" {
    var c = std.atomic.Value(u32).init(40);
    try std.testing.expect(tryReserve(&c, null));
    try std.testing.expectEqual(@as(u32, 41), c.load(.monotonic));
}
