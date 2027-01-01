//! Surviving a lost graphics device (T1690).
//!
//! THE DEFECT this exists for: on 2026-09-20 Windows Update replaced the
//! NVIDIA display driver under a running Ghoztty. The renderer logged three
//! "software processing fallback" warnings and the whole process vanished,
//! every window with it, with no exception anybody could catch. A context made
//! by plain `wglCreateContext` has no contract at all for a device reset: what
//! happens next is whatever that driver does, and a driver swap is the case
//! drivers handle worst.
//!
//! THE FIX has two halves:
//!
//! 1. Ask for a ROBUST context (`WGL_ARB_create_context_robustness`, with
//!    `WGL_LOSE_CONTEXT_ON_RESET_ARB`). That turns a device reset from
//!    undefined behaviour into a reported state: GL calls on the dead context
//!    become harmless no-ops and `glGetGraphicsResetStatus` stops answering
//!    `GL_NO_ERROR`. A driver that does not offer the extension still gets a
//!    plain context, exactly as before.
//! 2. Check that status once per presented frame, and when it trips, throw the
//!    context away and build a new one on the same window, then rebuild every
//!    GPU resource the renderer owns. The terminal, its scrollback and its
//!    shell are CPU-side and never noticed.
//!
//! A new driver can take a while to arrive, so the rebuild is retried on a
//! backoff until it produces a context the renderer can use again.
//!
//! THE POLICY IS SEPARATE FROM THE SYSCALLS, the same way as `gl_loader`:
//! the attribute list, the extension-string match, the reset-status mapping and
//! the retry schedule are pure and tested in both lanes, including the
//! `-Dapp-runtime=none` lane that never touches a Windows API.

const std = @import("std");
const builtin = @import("builtin");
const gl_loader = @import("gl_loader.zig");
const gl_trace = @import("gl_trace.zig");

const log = std.log.scoped(.gl_robust);

// WGL_ARB_create_context / WGL_ARB_create_context_robustness.
pub const WGL_CONTEXT_FLAGS_ARB: i32 = 0x2094;
pub const WGL_CONTEXT_ROBUST_ACCESS_BIT_ARB: i32 = 0x0004;
pub const WGL_CONTEXT_RESET_NOTIFICATION_STRATEGY_ARB: i32 = 0x8256;
pub const WGL_LOSE_CONTEXT_ON_RESET_ARB: i32 = 0x8252;

// GL_KHR_robustness / GL 4.5 reset status values.
pub const GL_NO_ERROR: u32 = 0;
pub const GL_GUILTY_CONTEXT_RESET: u32 = 0x8253;
pub const GL_INNOCENT_CONTEXT_RESET: u32 = 0x8254;
pub const GL_UNKNOWN_CONTEXT_RESET: u32 = 0x8255;

pub const robustness_extension = "WGL_ARB_create_context_robustness";

/// The attributes a robust context is requested with. No version and no
/// profile on purpose: `wglCreateContextAttribsARB` with neither returns the
/// same newest compatibility context a plain `wglCreateContext` does, so the
/// only thing this request changes is what happens when the device goes away.
pub const robust_attribs = [_]i32{
    WGL_CONTEXT_FLAGS_ARB,                       WGL_CONTEXT_ROBUST_ACCESS_BIT_ARB,
    WGL_CONTEXT_RESET_NOTIFICATION_STRATEGY_ARB, WGL_LOSE_CONTEXT_ON_RESET_ARB,
    0,
};

/// Whether a space-separated extension string names `name` as a whole token.
/// A substring match is wrong: `WGL_ARB_create_context_robustness` contains
/// `WGL_ARB_create_context`, and the reverse question must not be answered yes.
pub fn hasExtension(list: []const u8, name: []const u8) bool {
    var it = std.mem.tokenizeAny(u8, list, " \t\r\n");
    while (it.next()) |tok| {
        if (std.mem.eql(u8, tok, name)) return true;
    }
    return false;
}

/// What `glGetGraphicsResetStatus` said, reduced to what the renderer acts on.
pub const ResetStatus = enum {
    none,
    guilty,
    innocent,
    unknown,

    pub fn fromGl(v: u32) ResetStatus {
        return switch (v) {
            GL_NO_ERROR => .none,
            GL_GUILTY_CONTEXT_RESET => .guilty,
            GL_INNOCENT_CONTEXT_RESET => .innocent,
            // Anything else non-zero is still "the context is gone": a status
            // this code does not recognise is not a reason to keep drawing
            // into a device that stopped answering.
            else => .unknown,
        };
    }

    pub fn lost(self: ResetStatus) bool {
        return self != .none;
    }
};

/// Whether a rebuild may start, given what the DEAD context's
/// `glGetGraphicsResetStatus` answers now (T2891).
///
/// THE DEFECT: on 2026-11-10 the driver blamed a pane's context for a GPU
/// hang (`guilty`), the renderer built a new context 14ms later, the driver -
/// still in the middle of its timeout-detection-and-recovery, which Windows
/// only finished logging six seconds after - answered the first buffer
/// allocation with GL_OUT_OF_MEMORY, and the next draw took an access
/// violation inside nvoglv64.dll that killed the installed release.
///
/// THE CONTRACT that was skipped (KHR_robustness, `GetGraphicsResetStatus`):
/// a status other than NO_ERROR that is returned REPEATEDLY means the reset is
/// still in progress; once the dead context answers NO_ERROR again the reset
/// has completed, and only then is a new context safe to make. So the rebuild
/// waits for that - but never forever: a driver being replaced may never
/// answer for the old context at all, and the ceiling hands that case to the
/// ordinary retry backoff below, exactly as before this existed.
///
/// THE FLOOR (T4040): on 2026-12-02 the same NVIDIA driver answered NO_ERROR
/// for the dead context 90ms after a `guilty` loss, so the contract above let
/// the rebuild run while Windows was still recovering the engine
/// (LiveKernelEvent 141, VIDEO_ENGINE_TIMEOUT_DETECTED). The new context came
/// up on a framebuffer the driver itself called "not a hardware accelerated
/// resource", its first frame's buffers came back GL_OUT_OF_MEMORY, and a
/// driver thread faulted 0.6s later. A dead context's NO_ERROR is evidence
/// the reset completed, not proof. So a loss the DRIVER reported (`loss`, the
/// status first seen) also waits out `reset_settle_floor_ms`, which is longer
/// than Windows' two-second timeout-detection window plus the engine reset
/// behind it. A loss nobody reported as a reset (`.none`: the window
/// presenter rebuilt, which already waited) has no floor.
pub const Settle = enum { wait, rebuild };

/// The longest a rebuild waits for the reset to report itself complete.
pub const reset_settle_cap_ms: i64 = 10_000;

/// The least a rebuild waits after a driver-reported loss, whatever the dead
/// context says (T4040).
pub const reset_settle_floor_ms: i64 = 4_000;

/// How often the dead context is asked again while it settles.
pub const reset_settle_poll_ms: u32 = 100;

/// `loss`: what the reset status said when the loss was seen (`.none` when
/// the loss was not a driver reset). `status`: what the dead context says now.
pub fn settle(loss: ResetStatus, status: ResetStatus, waited_ms: i64) Settle {
    if (waited_ms >= reset_settle_cap_ms) return .rebuild;
    if (status.lost()) return .wait;
    if (loss.lost() and waited_ms < reset_settle_floor_ms) return .wait;
    return .rebuild;
}

/// Process-wide WGL quarantine after a reported reset. All timestamps are
/// monotonic milliseconds. A poll from a dead context can extend the floor,
/// but never beyond the first report's cap; .none cannot start or shorten it.
/// The lock protects the episode across renderer and presenter threads.
pub const RecoveryGuard = struct {
    lock: std.Thread.Mutex = .{},
    start_ms: ?i64 = null,
    until_ms: i64 = 0,

    pub fn report(self: *RecoveryGuard, status: ResetStatus, now: i64) void {
        if (!status.lost()) return;
        self.lock.lock();
        defer self.lock.unlock();
        if (self.start_ms == null or now >= self.until_ms) {
            // A fresh report after the prior quarantine ended is a NEW reset,
            // even if the prior episode's ten-second cap has not passed.
            self.start_ms = now;
            self.until_ms = now + reset_settle_floor_ms;
        } else {
            self.until_ms = @max(self.until_ms, @min(now + reset_settle_floor_ms, self.start_ms.? + reset_settle_cap_ms));
        }
    }

    pub fn poll(self: *RecoveryGuard, status: ResetStatus, now: i64) void {
        if (!status.lost()) return;
        self.lock.lock();
        defer self.lock.unlock();
        if (self.start_ms) |start| {
            if (now < start + reset_settle_cap_ms) {
                self.until_ms = @max(self.until_ms, @min(now + reset_settle_poll_ms * 2, start + reset_settle_cap_ms));
            }
        }
    }

    pub fn blocked(self: *RecoveryGuard, now: i64) bool {
        self.lock.lock();
        defer self.lock.unlock();
        return now < self.until_ms;
    }
};

var process_recovery: RecoveryGuard = .{};
const recovery_clock = struct {
    var once = std.once(init);
    var origin: std.time.Instant = undefined;
    fn init() void {
        origin = std.time.Instant.now() catch unreachable;
    }
    fn nowMs() i64 {
        once.call();
        const now = std.time.Instant.now() catch unreachable;
        return @intCast(now.since(origin) / std.time.ns_per_ms);
    }
};

pub fn reportLoss(status: ResetStatus) void {
    if (comptime builtin.os.tag != .windows) return;
    process_recovery.report(status, recovery_clock.nowMs());
}

pub fn pollReset(status: ResetStatus) void {
    if (comptime builtin.os.tag != .windows) return;
    process_recovery.poll(status, recovery_clock.nowMs());
}

pub fn recovering() bool {
    if (comptime builtin.os.tag != .windows) return false;
    return process_recovery.blocked(recovery_clock.nowMs());
}

/// Whether a GL debug message says the driver cannot back the context it just
/// handed out (T4040) - the messages that preceded the 2026-12-02 crash, in
/// the order it logged them:
///
/// - `131173` (NVIDIA): "Software processing fallback in framebuffer pipeline.
///   The framebuffer is not a hardware accelerated resource."
/// - id `0`, an Error: "Unknown internal debug message. The NVIDIA OpenGL
///   driver has encountered ..." - the driver reporting its own failure.
/// - `1285` (GL_OUT_OF_MEMORY, which NVIDIA reports under the error's own
///   value): "Failed to allocate memory for buffer object."
///
/// GL_CONTEXT_LOST is in the set for the same reason. Ordinary API errors (an
/// invalid enum, an invalid operation) are not: they are our bugs, not the
/// device's state, and discarding a context for one would loop.
pub const nv_framebuffer_software_fallback: u32 = 131173;
pub const GL_OUT_OF_MEMORY: u32 = 0x0505;
pub const GL_CONTEXT_LOST: u32 = 0x0507;
pub const GL_DEBUG_TYPE_ERROR: u32 = 0x824C;

pub fn isDriverFault(id: u32, typ: u32) bool {
    return switch (id) {
        nv_framebuffer_software_fallback, GL_OUT_OF_MEMORY, GL_CONTEXT_LOST => true,
        0 => typ == GL_DEBUG_TYPE_ERROR,
        else => false,
    };
}

/// How long after a rebuild a driver fault (`isDriverFault`) discards the new
/// context rather than being logged and drawn through (T4040). The 12-02 OOM
/// arrived 10ms after the rebuild and the fault 0.6s after it; a fault this
/// long after is a different event.
pub const rebuild_probation_ms: i64 = 3_000;

/// How many rebuilt contexts in a row a driver fault may discard before the
/// next one is kept anyway. A driver that ALWAYS reports a framebuffer
/// fallback (some virtual displays might) must not leave the pane blank
/// forever; eight tries is half a minute of the floor and the backoff.
pub const max_fault_discards: u32 = 8;

/// How long to wait before rebuild attempt number `attempt` (0-based). The
/// first try is immediate once the reset reports itself complete (`settle`)
/// — the rest back off to a five second
/// ceiling that is kept for as long as it takes: a driver being REPLACED can
/// leave the machine on the basic display adapter for a minute or more, and
/// giving up would leave a blank window over a live shell.
pub fn retryDelayMs(attempt: u32) u32 {
    const schedule = [_]u32{ 0, 250, 1000, 2000 };
    if (attempt < schedule.len) return schedule[attempt];
    return 5000;
}

/// Whether a failed attempt is worth a log line. The first few are, then one
/// in twelve (about a minute apart at the ceiling), so an outage that lasts
/// an hour leaves a readable log rather than seven hundred identical lines.
pub fn shouldLogAttempt(attempt: u32) bool {
    return attempt < 4 or attempt % 12 == 0;
}

// -------------------------------------------------------------------------
// The Windows half.
// -------------------------------------------------------------------------

const HDC = gl_loader.HDC;
const HGLRC = gl_loader.HGLRC;

const CreateContextAttribsFn = *const fn (HDC, HGLRC, [*]const i32) callconv(.winapi) HGLRC;
const GetExtensionsStringFn = *const fn (HDC) callconv(.winapi) ?[*:0]const u8;

pub const Created = struct {
    hglrc: HGLRC,
    robust: bool,
};

/// Create a context on `hdc`, robust when the driver offers it and plain when
/// it does not. Leaves NO context current on the calling thread — the callers
/// (surface creation on the UI thread, a rebuild on the renderer thread) each
/// make the result current themselves.
///
/// Asking for a robust context needs a context to already exist, because
/// `wglCreateContextAttribsARB` is itself reachable only through
/// `wglGetProcAddress` with some context current. So a plain one is made
/// first; if the robust request succeeds the plain one is deleted, and if it
/// does not the plain one IS the answer.
pub fn createContext(hdc: HDC) ?Created {
    if (comptime builtin.os.tag != .windows) return null;
    if (recovering()) return null;
    gl_trace.begin(0, .context);
    defer gl_trace.end(0, .context);

    const api = gl_loader.active();
    const plain = api.createContext(hdc) orelse return null;
    // Another pane may publish loss while the plain context is created.
    if (recovering()) {
        _ = api.deleteContext(plain);
        return null;
    }

    if (api.makeCurrent(hdc, plain) == 0) {
        // Cannot probe; the plain context is still perfectly usable unless
        // another pane reported a reset during creation.
        if (recovering()) {
            _ = api.deleteContext(plain);
            return null;
        }
        return .{ .hglrc = plain, .robust = false };
    }
    if (recovering()) {
        _ = api.makeCurrent(null, null);
        _ = api.deleteContext(plain);
        return null;
    }

    const robust = robust: {
        const ext_proc = api.proc("wglGetExtensionsStringARB") orelse break :robust null;
        const get_ext: GetExtensionsStringFn = @ptrCast(ext_proc);
        const exts = get_ext(hdc) orelse break :robust null;
        if (!hasExtension(std.mem.sliceTo(exts, 0), robustness_extension)) break :robust null;

        const create_proc = api.proc("wglCreateContextAttribsARB") orelse break :robust null;
        const create: CreateContextAttribsFn = @ptrCast(create_proc);
        break :robust create(hdc, null, &robust_attribs);
    };

    _ = api.makeCurrent(null, null);

    if (robust) |ctx| {
        _ = api.deleteContext(plain);
        return .{ .hglrc = ctx, .robust = true };
    }
    return .{ .hglrc = plain, .robust = false };
}

/// The attribute list for a context that joins `share`'s group (T2610). The
/// robustness attributes must MATCH the share context's: the
/// `WGL_ARB_create_context_robustness` spec fails the creation when the two
/// reset notification strategies differ. So a robust group gets
/// `robust_attribs` and a plain one gets the empty list.
pub fn shareAttribs(share_robust: bool) []const i32 {
    return if (share_robust) &robust_attribs else &plain_attribs;
}

const plain_attribs = [_]i32{0};

/// Create a context on `hdc` in the same share group as `share` (T2610: a pane
/// renderer's context shares the window presenter's, so the presenter can
/// sample the textures the renderer draws). Robust exactly when `share` is
/// (`shareAttribs`). Leaves NO context current, like `createContext`.
///
/// Through `wglCreateContextAttribsARB` and nothing else: `wglShareLists` on
/// a context that already exists is refused on this driver (T2599), so the
/// group has to be chosen at creation. A driver without the entry point
/// answers null, and the caller presents the old way.
pub fn createSharedContext(hdc: HDC, share: Created) ?Created {
    if (comptime builtin.os.tag != .windows) return null;
    if (recovering()) return null;

    const api = gl_loader.active();
    // The entry point is only reachable with SOME context current; a
    // throwaway plain one on the same DC is enough.
    const probe = api.createContext(hdc) orelse return null;
    defer _ = api.deleteContext(probe);
    if (recovering()) return null;
    if (api.makeCurrent(hdc, probe) == 0) return null;
    defer _ = api.makeCurrent(null, null);
    if (recovering()) return null;

    const create_proc = api.proc("wglCreateContextAttribsARB") orelse return null;
    const create: CreateContextAttribsFn = @ptrCast(create_proc);
    const ctx = create(hdc, share.hglrc, shareAttribs(share.robust).ptr) orelse return null;
    return .{ .hglrc = ctx, .robust = share.robust };
}

// -------------------------------------------------------------------------
// Tests. The syscall half is covered by `test\win32\gl-device-lost.ps1`,
// which drives a real rebuild through the debug-only simulation hooks.
// -------------------------------------------------------------------------

test "robust_attribs: flags and reset strategy, zero terminated, no version" {
    const testing = std.testing;
    try testing.expectEqual(@as(usize, 5), robust_attribs.len);
    try testing.expectEqual(@as(i32, 0), robust_attribs[robust_attribs.len - 1]);
    try testing.expectEqual(WGL_CONTEXT_FLAGS_ARB, robust_attribs[0]);
    try testing.expectEqual(WGL_CONTEXT_ROBUST_ACCESS_BIT_ARB, robust_attribs[1]);
    try testing.expectEqual(WGL_CONTEXT_RESET_NOTIFICATION_STRATEGY_ARB, robust_attribs[2]);
    try testing.expectEqual(WGL_LOSE_CONTEXT_ON_RESET_ARB, robust_attribs[3]);
}

test "shareAttribs: a shared context asks for exactly the group's robustness" {
    const testing = std.testing;
    try testing.expectEqualSlices(i32, &robust_attribs, shareAttribs(true));
    const plain = shareAttribs(false);
    try testing.expectEqual(@as(usize, 1), plain.len);
    try testing.expectEqual(@as(i32, 0), plain[0]);
}

test "hasExtension: whole tokens only" {
    const testing = std.testing;
    const list = "WGL_ARB_pixel_format WGL_ARB_create_context WGL_ARB_create_context_robustness";
    try testing.expect(hasExtension(list, robustness_extension));
    try testing.expect(hasExtension(list, "WGL_ARB_create_context"));
    try testing.expect(!hasExtension("WGL_ARB_create_context", robustness_extension));
    try testing.expect(!hasExtension("WGL_ARB_create_context_robustness_v2", robustness_extension));
    try testing.expect(!hasExtension("", robustness_extension));
    try testing.expect(hasExtension("  " ++ robustness_extension ++ "\n", robustness_extension));
}

test "ResetStatus: only GL_NO_ERROR means the context is alive" {
    const testing = std.testing;
    try testing.expect(!ResetStatus.fromGl(GL_NO_ERROR).lost());
    try testing.expectEqual(ResetStatus.guilty, ResetStatus.fromGl(GL_GUILTY_CONTEXT_RESET));
    try testing.expectEqual(ResetStatus.innocent, ResetStatus.fromGl(GL_INNOCENT_CONTEXT_RESET));
    try testing.expectEqual(ResetStatus.unknown, ResetStatus.fromGl(GL_UNKNOWN_CONTEXT_RESET));
    try testing.expect(ResetStatus.fromGl(GL_UNKNOWN_CONTEXT_RESET).lost());
    try testing.expect(ResetStatus.fromGl(0x1234).lost());
}

test "settle: a reset still reporting itself is waited out, up to the cap (T2891)" {
    const testing = std.testing;
    // A loss the driver never reported (e.g. the window presenter rebuilt):
    // rebuild now.
    try testing.expectEqual(Settle.rebuild, settle(.none, .none, 0));
    // Still resetting: wait, whichever way the driver assigned blame.
    try testing.expectEqual(Settle.wait, settle(.guilty, .guilty, 0));
    try testing.expectEqual(Settle.wait, settle(.innocent, .innocent, 14));
    try testing.expectEqual(Settle.wait, settle(.unknown, .unknown, reset_settle_cap_ms - 1));
    try testing.expectEqual(Settle.wait, settle(.guilty, .guilty, reset_settle_floor_ms + 1));
    // A driver that never answers for the old context: hand over to the
    // retry backoff at the cap rather than leave the pane blank.
    try testing.expectEqual(Settle.rebuild, settle(.guilty, .guilty, reset_settle_cap_ms));
    try testing.expectEqual(Settle.rebuild, settle(.unknown, .unknown, reset_settle_cap_ms * 6));
    try testing.expect(reset_settle_poll_ms > 0 and reset_settle_poll_ms < reset_settle_cap_ms);
}

test "settle: a driver-reported loss waits out the floor even when the reset reads complete (T4040)" {
    const testing = std.testing;
    // The 2026-12-02 shape: `guilty`, then NO_ERROR 90ms later.
    try testing.expectEqual(Settle.wait, settle(.guilty, .none, 90));
    try testing.expectEqual(Settle.wait, settle(.unknown, .none, 0));
    try testing.expectEqual(Settle.wait, settle(.innocent, .none, reset_settle_floor_ms - 1));
    try testing.expectEqual(Settle.rebuild, settle(.guilty, .none, reset_settle_floor_ms));
    try testing.expectEqual(Settle.rebuild, settle(.unknown, .none, reset_settle_floor_ms + 500));
    // Longer than Windows' 2s timeout-detection window, shorter than the cap.
    try testing.expect(reset_settle_floor_ms > 2_000);
    try testing.expect(reset_settle_floor_ms < reset_settle_cap_ms);
    // No floor for a loss that was not a driver reset.
    try testing.expectEqual(Settle.rebuild, settle(.none, .none, 1));
}

test "isDriverFault: the 12-02 messages, not our own API errors (T4040)" {
    const testing = std.testing;
    const other: u32 = 0x8251; // GL_DEBUG_TYPE_OTHER
    try testing.expect(isDriverFault(131173, other));
    try testing.expect(isDriverFault(1285, GL_DEBUG_TYPE_ERROR));
    try testing.expect(isDriverFault(0, GL_DEBUG_TYPE_ERROR));
    try testing.expect(isDriverFault(GL_CONTEXT_LOST, GL_DEBUG_TYPE_ERROR));
    // Invalid enum / value / operation / framebuffer operation: our bugs.
    try testing.expect(!isDriverFault(0x0500, GL_DEBUG_TYPE_ERROR));
    try testing.expect(!isDriverFault(0x0501, GL_DEBUG_TYPE_ERROR));
    try testing.expect(!isDriverFault(0x0502, GL_DEBUG_TYPE_ERROR));
    try testing.expect(!isDriverFault(0x0506, GL_DEBUG_TYPE_ERROR));
    // An id-0 message that is not an error (a marker, a notification).
    try testing.expect(!isDriverFault(0, other));
    // NVIDIA's routine buffer-usage notification.
    try testing.expect(!isDriverFault(131185, other));
    try testing.expect(max_fault_discards > 0);
    try testing.expect(rebuild_probation_ms > 0);
}

test "retryDelayMs: immediate first, then backs off to a ceiling it keeps" {
    const testing = std.testing;
    try testing.expectEqual(@as(u32, 0), retryDelayMs(0));
    try testing.expectEqual(@as(u32, 250), retryDelayMs(1));
    try testing.expectEqual(@as(u32, 1000), retryDelayMs(2));
    try testing.expectEqual(@as(u32, 2000), retryDelayMs(3));
    try testing.expectEqual(@as(u32, 5000), retryDelayMs(4));
    try testing.expectEqual(@as(u32, 5000), retryDelayMs(10_000));
    var prev: u32 = 0;
    for (0..40) |i| {
        const d = retryDelayMs(@intCast(i));
        try testing.expect(d >= prev);
        prev = d;
    }
}

test "recovery guard: loss extends process-wide floor, never from none" {
    var guard: RecoveryGuard = .{};
    try std.testing.expect(!guard.blocked(100));
    guard.report(.none, 100);
    try std.testing.expect(!guard.blocked(101));
    guard.report(.guilty, 100);
    try std.testing.expect(guard.blocked(100 + reset_settle_floor_ms - 1));
    try std.testing.expect(!guard.blocked(100 + reset_settle_floor_ms));
    guard.report(.innocent, 200);
    try std.testing.expect(guard.blocked(200 + reset_settle_floor_ms - 1));
}

test "recovery guard: still resetting extends to cap, never forever" {
    var guard: RecoveryGuard = .{};
    guard.report(.guilty, 100);
    guard.poll(.guilty, 100 + reset_settle_floor_ms + 100);
    try std.testing.expect(guard.blocked(100 + reset_settle_floor_ms + 200));
    guard.poll(.guilty, 100 + reset_settle_cap_ms - 1);
    try std.testing.expect(!guard.blocked(100 + reset_settle_cap_ms));
    guard.poll(.guilty, 100 + reset_settle_cap_ms + 1);
    try std.testing.expect(!guard.blocked(100 + reset_settle_cap_ms + 2));
}

test "recovery guard: concurrent reports cannot shorten, expired reports start fresh" {
    var guard: RecoveryGuard = .{};
    guard.report(.unknown, 100);
    guard.report(.guilty, 300);
    guard.poll(.none, 200);
    try std.testing.expect(guard.blocked(300 + reset_settle_floor_ms - 1));
    guard.report(.guilty, 300 + reset_settle_cap_ms + 1);
    try std.testing.expect(guard.blocked(300 + reset_settle_cap_ms + 1));
}

test "recovery guard: an independent loss after expiry gets its own floor and cap" {
    var guard: RecoveryGuard = .{};
    guard.report(.guilty, 100);
    try std.testing.expect(!guard.blocked(4_100));
    // The old episode's cap has not elapsed, but the old guard expired.
    guard.report(.innocent, 9_000);
    try std.testing.expect(guard.blocked(12_999));
    guard.poll(.guilty, 13_000);
    try std.testing.expect(guard.blocked(13_100));
    try std.testing.expect(!guard.blocked(19_000));
}

test "recovery guard: simultaneous publishers share one bounded episode" {
    var guard: RecoveryGuard = .{};
    guard.report(.guilty, 100);
    const Worker = struct {
        fn run(g: *RecoveryGuard) void {
            for (0..100) |_| {
                g.report(.innocent, 200);
                g.poll(.guilty, 300);
                _ = g.blocked(400);
            }
        }
    };
    var threads: [4]std.Thread = undefined;
    var spawned: usize = 0;
    {
        // Join partial successes only when spawn itself fails; the normal
        // assertions below must not try to join already-joined threads.
        errdefer for (threads[0..spawned]) |thread| thread.join();
        for (&threads) |*thread| {
            thread.* = try std.Thread.spawn(.{}, Worker.run, .{&guard});
            spawned += 1;
        }
    }
    for (threads[0..spawned]) |thread| thread.join();
    try std.testing.expect(guard.blocked(200 + reset_settle_floor_ms - 1));
    try std.testing.expect(!guard.blocked(100 + reset_settle_cap_ms));
}

test "shouldLogAttempt: early attempts, then sparse" {
    const testing = std.testing;
    for (0..4) |i| try testing.expect(shouldLogAttempt(@intCast(i)));
    try testing.expect(!shouldLogAttempt(5));
    try testing.expect(shouldLogAttempt(12));
    try testing.expect(!shouldLogAttempt(13));
    try testing.expect(shouldLogAttempt(24));
}
