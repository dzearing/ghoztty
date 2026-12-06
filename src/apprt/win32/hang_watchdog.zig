//! The in-process freeze watchdog (T4104).
//!
//! A hang - the GUI thread stops pumping messages, the window goes white and
//! Windows paints "(Not Responding)" over it - used to leave evidence only on
//! this one box: the T48 freeze watchdog (`scripts\watchdog-ghoztty-windows.ps1`)
//! is a dev-box script that polls the installed app from outside and writes a
//! full-memory dump into the repo. On any other machine a hang left nothing,
//! and since the user ends a hang by killing the app, nothing at all.
//!
//! This thread asks the GUI thread a question once a second - a `WM_NULL`
//! sent to the app's message window with a 2 s timeout - and when the answers
//! stop for `hang_detect.default_threshold_ms`, writes a hang report through
//! the crash writer (`crash.windows.writeHangReport`): `<stamp>-<pid>.txt`
//! with `kind=hang`, a redacted minidump of every thread as it stands, and the
//! log tail, into the crash directory. From there it is a pending report like
//! any other - `+crash-report` lists it, `+crash-report --send` and the
//! launch-time send upload it - and the upload tags it `report_kind=hang`.
//!
//! One episode is one report; the thread logs when the GUI thread comes back.
//! The report is written before anything is logged, because a GUI thread
//! wedged while holding the log's lock would otherwise wedge this one too.
//!
//! Debug-build seams for `test\win32\crash-hang.ps1`:
//!   GHOZTTY_HANG_WATCHDOG_MS  the threshold in ms (0 turns the watchdog off)
//!   GHOZTTY_TEST_WEDGE_GUI_MS stall the GUI thread this long, once, shortly
//!                             after the message loop starts

const std = @import("std");
const build_config = @import("../../build_config.zig");
const crash = @import("../../crash/main.zig");
const w32 = @import("win32.zig");

const hang_detect = crash.hang_detect;
const log = std.log.scoped(.win32);

/// How often the GUI thread is asked, and how long one answer is waited for.
const poll_ms: u32 = 1_000;
const probe_timeout_ms: u32 = 2_000;

pub const threshold_env = "GHOZTTY_HANG_WATCHDOG_MS";
pub const wedge_env = "GHOZTTY_TEST_WEDGE_GUI_MS";

/// When the debug wedge fires after the loop starts: late enough that the
/// first window is up and the watchdog has had a good answer.
const wedge_delay_ms: u32 = 1_500;

var stop_flag = std.atomic.Value(bool).init(false);
var started = false;
var wedge_ms: u32 = 0;

const Probe = struct {
    hwnd: w32.HWND,
    gui_thread: u32,
    threshold_ms: u64,
};

/// Start watching the thread that owns `hwnd` (the app's message window).
/// Call from the GUI thread, once, as the message loop starts.
pub fn start(alloc: std.mem.Allocator, hwnd: w32.HWND) void {
    if (comptime @import("builtin").os.tag != .windows) return;
    if (started) return;
    started = true;

    var threshold: u64 = hang_detect.default_threshold_ms;
    if (comptime build_config.is_debug) {
        if (envMs(alloc, threshold_env)) |ms| threshold = ms;
        if (envMs(alloc, wedge_env)) |ms| armWedge(@intCast(@min(ms, std.math.maxInt(u32))));
    }
    if (threshold == 0) {
        log.info("hang-watchdog: off ({s}=0)", .{threshold_env});
        return;
    }

    const probe: Probe = .{
        .hwnd = hwnd,
        .gui_thread = w32.GetCurrentThreadId(),
        .threshold_ms = threshold,
    };
    const t = std.Thread.spawn(.{ .stack_size = 256 * 1024 }, run, .{probe}) catch |err| {
        log.warn("hang-watchdog: could not start err={}", .{err});
        return;
    };
    t.setName("hang-watchdog") catch {};
    t.detach();
    log.info("hang-watchdog: watching the GUI thread threshold_ms={d}", .{threshold});
}

/// Stop reporting: the message loop has ended, and teardown may block the
/// GUI thread in ways that are not a hang. The thread notices on its next
/// probe and exits.
pub fn stop() void {
    stop_flag.store(true, .release);
}

fn run(p: Probe) void {
    var d: hang_detect.Detector = .{ .threshold_ms = p.threshold_ms };
    while (!stop_flag.load(.acquire)) {
        w32.Sleep(poll_ms);
        if (stop_flag.load(.acquire)) break;

        const sent = w32.GetTickCount64();
        var result: usize = 0;
        const answered = w32.SendMessageTimeoutW(p.hwnd, w32.WM_NULL, 0, 0, 0, probe_timeout_ms, &result) != 0;
        const done = w32.GetTickCount64();
        if (!answered and w32.IsWindow(p.hwnd) == 0) break; // the message window is gone: shutting down
        if (stop_flag.load(.acquire)) break;

        // The first unanswered probe: load the dump writer now, seconds
        // before a report could be due, rather than at startup (a healthy
        // run never loads it) or at the report (when the stuck thread may
        // hold the loader lock). See `crash.windows.preloadDumpWriter`.
        if (!answered) crash.windows.preloadDumpWriter();

        switch (d.observe(answered, sent, done)) {
            .none => {},
            .hang => |ms| {
                const wrote = crash.windows.writeHangReport(.{ .thread = p.gui_thread, .hung_ms = ms });
                log.warn("hang-watchdog: GUI thread not answering for {d}ms; report written={}", .{ ms, wrote });
            },
            .recovered => |ms| log.info("hang-watchdog: GUI thread answering again after {d}ms", .{ms}),
        }
    }
}

fn envMs(alloc: std.mem.Allocator, name: []const u8) ?u64 {
    const v = std.process.getEnvVarOwned(alloc, name) catch return null;
    defer alloc.free(v);
    return std.fmt.parseInt(u64, std.mem.trim(u8, v, " \t\r\n"), 10) catch null;
}

fn armWedge(ms: u32) void {
    if (ms == 0) return;
    wedge_ms = ms;
    if (w32.SetTimer(null, 0, wedge_delay_ms, @ptrCast(&onWedgeTimer)) == 0) {
        log.warn("hang-watchdog: test wedge could not arm", .{});
        return;
    }
    log.warn("hang-watchdog: test wedge armed ms={d} (debug test hook)", .{ms});
}

fn onWedgeTimer(_: ?w32.HWND, _: u32, id: usize, _: u32) callconv(.winapi) void {
    _ = w32.KillTimer(null, id);
    const ms = wedge_ms;
    wedge_ms = 0;
    if (ms == 0) return;
    log.warn("hang-watchdog: test wedge stalling the GUI thread {d}ms", .{ms});
    w32.Sleep(ms);
    log.warn("hang-watchdog: test wedge released", .{});
}
