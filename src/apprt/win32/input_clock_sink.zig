//! The idle clock the automatic install reads (T4566) - the OS half.
//!
//! `GetLastInputInfo` counts a program's keep-awake nudge as a person (Unreal
//! Editor sends a zero-distance mouse move every 50 s), so this adds a passive
//! raw-input listener beside it and lets `input_clock.humanIdle` discount the
//! nudge. The listener is a background thread with a message-only window
//! registered for mouse and keyboard raw input with RIDEV_INPUTSINK: it sits in
//! nobody's input chain, adds no latency to anyone's input, and leaves the
//! app's own window messages exactly as they were (no RIDEV_NOLEGACY).
//!
//! It starts only once an update is staged and allowed to install itself - the
//! one moment its answer is read - and then lives as long as the process,
//! which that install is about to end anyway. Until it runs, and if it cannot
//! (registration refused), the reading is `GetLastInputInfo`'s unchanged.
const std = @import("std");
const w32 = @import("win32.zig");
const build_config = @import("../../build_config.zig");
const thread_stack = @import("../../os/thread_stack.zig");
const input_clock = @import("input_clock.zig");
const orphanEnvMs = @import("app_notices.zig").orphanEnvMs;

const log = std.log.scoped(.input_clock);
const Allocator = std.mem.Allocator;

const RAWINPUTDEVICE = extern struct {
    usUsagePage: u16,
    usUsage: u16,
    dwFlags: u32,
    hwndTarget: ?w32.HWND,
};
const RAWINPUTHEADER = extern struct {
    dwType: u32,
    dwSize: u32,
    hDevice: ?*anyopaque,
    wParam: usize,
};
const RAWMOUSE = extern struct {
    usFlags: u16,
    _pad: u16,
    usButtonFlags: u16,
    usButtonData: u16,
    ulRawButtons: u32,
    lLastX: i32,
    lLastY: i32,
    ulExtraInformation: u32,
};
const RAWINPUT_MOUSE = extern struct {
    header: RAWINPUTHEADER,
    mouse: RAWMOUSE,
};

extern "user32" fn RegisterRawInputDevices(devs: [*]const RAWINPUTDEVICE, n: u32, size: u32) callconv(.winapi) i32;
extern "user32" fn GetRawInputData(raw: isize, cmd: u32, data: ?*anyopaque, size: *u32, header: u32) callconv(.winapi) u32;

const WM_INPUT: u32 = 0x00FF;
const RID_INPUT: u32 = 0x10000003;
const RIDEV_INPUTSINK: u32 = 0x00000100;

/// 0 = never started, 1 = starting, 2 = running, 3 = refused.
var state = std.atomic.Value(u8).init(0);
var last_human = std.atomic.Value(u32).init(0);
var last_machine = std.atomic.Value(u32).init(0);
var machine_count = std.atomic.Value(u32).init(0);
/// Whether the last answer discounted a nudge, so the log says so once per
/// change rather than every tick.
var logged_discount: bool = false;

/// Start the listener (idempotent, never blocks on it).
pub fn start() void {
    if (state.cmpxchgStrong(0, 1, .acq_rel, .acquire) != null) return;
    const t = thread_stack.spawn(run, .{}) catch |err| {
        log.warn("input clock: no listener ({t}); idle reads GetLastInputInfo alone", .{err});
        state.store(3, .release);
        return;
    };
    t.detach();
}

pub fn reading() input_clock.Reading {
    return .{
        .running = state.load(.acquire) == 2,
        .last_human = last_human.load(.acquire),
        .last_machine = last_machine.load(.acquire),
        .machine_count = machine_count.load(.acquire),
    };
}

fn run() void {
    const hinst = w32.GetModuleHandleW(null);
    const cls = std.unicode.utf8ToUtf16LeStringLiteral("GhozttyInputClock");
    const wc: w32.WNDCLASSEXW = .{
        .cbSize = @sizeOf(w32.WNDCLASSEXW),
        .style = 0,
        .lpfnWndProc = &w32.DefWindowProcW,
        .cbClsExtra = 0,
        .cbWndExtra = 0,
        .hInstance = hinst,
        .hIcon = null,
        .hCursor = null,
        .hbrBackground = null,
        .lpszMenuName = null,
        .lpszClassName = cls,
        .hIconSm = null,
    };
    _ = w32.RegisterClassExW(&wc);
    const hwnd = w32.CreateWindowExW(0, cls, std.unicode.utf8ToUtf16LeStringLiteral(""), 0, 0, 0, 0, 0, w32.HWND_MESSAGE, null, hinst, null) orelse {
        log.warn("input clock: no window; idle reads GetLastInputInfo alone", .{});
        state.store(3, .release);
        return;
    };
    const devs = [_]RAWINPUTDEVICE{
        .{ .usUsagePage = 1, .usUsage = 2, .dwFlags = RIDEV_INPUTSINK, .hwndTarget = hwnd }, // mouse
        .{ .usUsagePage = 1, .usUsage = 6, .dwFlags = RIDEV_INPUTSINK, .hwndTarget = hwnd }, // keyboard
    };
    if (RegisterRawInputDevices(&devs, devs.len, @sizeOf(RAWINPUTDEVICE)) == 0) {
        log.warn("input clock: raw input refused; idle reads GetLastInputInfo alone", .{});
        _ = w32.DestroyWindow(hwnd);
        state.store(3, .release);
        return;
    }
    // Until a person is seen, the last input before the listener started stands
    // in for one: never later than the truth, so never "away" over a person.
    var lii: w32.LASTINPUTINFO = .{};
    last_human.store(if (w32.GetLastInputInfo(&lii) != 0) lii.dwTime else w32.GetTickCount(), .release);
    state.store(2, .release);
    log.info("input clock: listening, so a {s} no longer counts as a person", .{input_clock.machine_shape});

    var msg: w32.MSG = undefined;
    while (w32.GetMessageW(&msg, null, 0, 0) > 0) {
        if (msg.message == WM_INPUT) onInput(msg.lParam, msg.time);
        // DefWindowProc does the raw-input cleanup WM_INPUT asks for.
        _ = w32.DispatchMessageW(&msg);
    }
}

fn onInput(hraw: isize, tick: u32) void {
    var buf: RAWINPUT_MOUSE align(8) = undefined;
    var size: u32 = @sizeOf(RAWINPUT_MOUSE);
    const got = GetRawInputData(hraw, RID_INPUT, &buf, &size, @sizeOf(RAWINPUTHEADER));
    // A keyboard record is shorter than a mouse one; anything that will not
    // fit (never registered here) is read as a person, the safe side.
    const ok = got != std.math.maxInt(u32) and got >= @sizeOf(RAWINPUTHEADER);
    const machine = ok and buf.header.dwType == input_clock.rim_type_mouse and
        got >= @sizeOf(RAWINPUT_MOUSE) and
        input_clock.isMachine(buf.header.dwType, buf.header.hDevice == null, buf.mouse.usFlags, buf.mouse.usButtonFlags, buf.mouse.lLastX, buf.mouse.lLastY);
    if (machine) {
        last_machine.store(tick, .release);
        _ = machine_count.fetchAdd(1, .acq_rel);
    } else {
        last_human.store(tick, .release);
    }
}

/// Milliseconds since a PERSON last touched the keyboard or mouse anywhere in
/// this session. `listen` starts the listener (an update is staged and may
/// install itself). Debug builds take GHOZTTY_UPDATE_IDLE_MS instead, because
/// the background test desktop shares the user's input clock, and
/// GHOZTTY_UPDATE_FAKE_INPUT=`<last input ago>,<machine ago>,<person ago>`
/// (ms, 0 = none) to drive the discount through this exact path.
pub fn sessionIdleMs(alloc: Allocator, listen: bool) u64 {
    const forced = orphanEnvMs(alloc, "GHOZTTY_UPDATE_IDLE_MS", -1);
    if (forced > 0) return @intCast(forced);
    if (listen) start();
    const now = w32.GetTickCount();
    if (comptime build_config.is_debug) {
        if (fakeReading(alloc, now)) |f| return report(input_clock.humanIdle(f.last_input, now, f.reading));
    }
    var lii: w32.LASTINPUTINFO = .{};
    if (w32.GetLastInputInfo(&lii) == 0) return 0;
    return report(input_clock.humanIdle(lii.dwTime, now, reading()));
}

fn report(idle: input_clock.Idle) u64 {
    if (idle.discounted != logged_discount) {
        logged_discount = idle.discounted;
        if (idle.discounted) {
            log.info("input clock: last input was a {s} (a program keeping the PC awake); idle counts from the last person, {d}ms ago", .{ input_clock.machine_shape, idle.ms });
        } else {
            log.info("input clock: a person is the last input again", .{});
        }
    }
    return idle.ms;
}

const Fake = struct { last_input: u32, reading: input_clock.Reading };

fn fakeReading(alloc: Allocator, now: u32) ?Fake {
    const v = std.process.getEnvVarOwned(alloc, "GHOZTTY_UPDATE_FAKE_INPUT") catch return null;
    defer alloc.free(v);
    var it = std.mem.splitScalar(u8, std.mem.trim(u8, v, " \t\r\n"), ',');
    var ago: [3]u32 = undefined;
    for (&ago) |*a| {
        const part = it.next() orelse return null;
        a.* = std.fmt.parseInt(u32, std.mem.trim(u8, part, " "), 10) catch return null;
    }
    const tick = struct {
        fn at(n: u32, a: u32) u32 {
            return if (a == 0) 0 else n -% a;
        }
    }.at;
    return .{ .last_input = tick(now, ago[0]), .reading = .{
        .running = true,
        .last_machine = tick(now, ago[1]),
        .last_human = tick(now, ago[2]),
    } };
}
