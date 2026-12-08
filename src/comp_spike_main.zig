//! `ghoztty-comp-spike`: T2360 step 1. One window, a sidebar blade that
//! collapses and expands, driven two ways so the frame cadence of each can be
//! measured on the same box:
//!
//!   --mode=gdi   today's shape: the blade and the card beside it are child
//!                HWNDs, hand-stepped by a 16 ms SetTimer on the UI thread.
//!   --mode=comp  Windows.UI.Composition: the blade and card are SpriteVisuals
//!                under a desktop window target, and each glide is ONE
//!                declaration (keyframe animations on Size/Offset) that DWM
//!                runs on its own clock.
//!   --mode=idle  the same schedule and the same blade, never moved: the
//!                noise floor.
//!
//! `--stall-ms=N` blocks the UI thread for N ms halfway through every glide
//! (the "motion never waits on the UI thread" criterion). `--thread=worker`
//! puts the Compositor on its own thread with its own DispatcherQueue, which
//! answers the design's open question: can a desktop window target be created
//! by a Compositor that does not live on the HWND's thread?
//!
//! Two oracles, both scored per glide by `apprt/win32/comp_spike_stats.zig`:
//!
//!   - `WGLIDE`/`WSUMMARY` (T2463), the one to read: Windows.Graphics.Capture
//!     of THIS window (`apprt/win32/wgc_capture.zig`). Every frame DWM produced
//!     for it is read back one row deep, and it counts only when the blade's
//!     right edge moved, stamped with the compose time of that frame.
//!   - `GLIDE`/`SUMMARY`: DWM's system-wide compose clock (DComp frame
//!     statistics). It also counts every other window's composes, so on a live
//!     desktop it scores idle the same as a glide (T2360 spike report). Kept for
//!     the refresh period and as the comparison.
//!
//! The report goes to `--out=<path>` (text lines). The window never activates
//! (WS_EX_NOACTIVATE, SW_SHOWNOACTIVATE), and the harness runs it on the
//! background test desktop unless told to run live.
const std = @import("std");
// thread-stack-audit-file: a measurement spike exe that never ships (T3075)
const w32 = @import("apprt/win32/win32.zig");
const rt = @import("apprt/win32/winrt_comp.zig");
const stats = @import("apprt/win32/comp_spike_stats.zig");
const wgc = @import("apprt/win32/wgc_capture.zig");
const surf = @import("apprt/win32/comp_surface.zig");

const Mode = enum { gdi, comp, idle };
const ThreadKind = enum { ui, worker };

const Opts = struct {
    mode: Mode = .comp,
    thread: ThreadKind = .ui,
    glides: u32 = 8,
    duration_ms: u32 = 300,
    gap_ms: u32 = 450,
    stall_ms: u32 = 0,
    out: []const u8 = "comp-spike.txt",
    /// Window position. A live run moves it off every monitor so it never
    /// shows over the user's work.
    x: i32 = 40,
    y: i32 = 40,
    /// Alpha 1/255, click-through, bottom of the z-order: on screen for DWM
    /// and capture, invisible to the person at the desk.
    ghost: bool = false,
    /// `--ghost-alpha=N`: the ghost's layered alpha (default 1 of 255).
    ghost_alpha: u8 = 1,
    /// `--grab-hwnd=<n>` (T2488): no spike window at all. Capture ONE whole
    /// frame of another process's window with WGC and write it to `--out` as
    /// a top-down 32-bit BMP - the on-screen picture of the app's ghost
    /// window, which the background test desktop cannot produce.
    grab_hwnd: usize = 0,
    /// How long to wait for the first frame of a grab.
    grab_wait_ms: u32 = 3000,
    /// `--film-hwnd=<n>` (T2516): like a grab, but EVERY frame DWM composes
    /// for `--film-ms`, each written to `--film-dir` as `fNNNN.bmp` cropped
    /// to the window's size in that frame, plus `frames.txt` (index, time,
    /// content size). `ready` appears in the directory once the first frame
    /// has arrived, so a driver knows when to start moving the window.
    film_hwnd: usize = 0,
    film_ms: u32 = 2000,
    film_dir: []const u8 = "film",
    /// The frame pool's size: the LARGEST the window gets while filmed.
    pool_w: i32 = 0,
    pool_h: i32 = 0,
    /// `--popups` (T2634): grabs and films include the window's secondary
    /// windows - its owned popups, and the same process's other windows over
    /// it. A fold's mid-glide card is an owned popup, so a grab without them
    /// shows the fold with no card at all.
    popups: bool = false,
    /// `--surface=auto|hardware|warp` (T2465): comp mode paints the blade
    /// into a CompositionDrawingSurface on a D3D11 device of that kind instead
    /// of wearing a colour brush, so the WARP path (Remote Desktop, no GPU) is
    /// exercised. Null = colour sprites, no device at all.
    surface: ?surf.DeviceKind = null,
    /// `--rebind-after-glide=N`: right after glide N is declared, swap a fresh
    /// D3D device in under the surface (`--rebind-to`), the way device-loss
    /// recovery does after a Remote Desktop connect. The oracle then shows
    /// whether that glide kept moving and the blade kept its content.
    rebind_after: ?u32 = null,
    rebind_to: surf.DeviceKind = .warp,
};

const HWND_BOTTOM: ?w32.HWND = @ptrFromInt(1);

const WS_VISIBLE: u32 = 0x10000000;
const WS_EX_NOREDIRECTIONBITMAP: u32 = 0x00200000;
const WS_EX_TOOLWINDOW: u32 = 0x00000080;
const TIMER_NEXT: usize = 1;
const TIMER_STEP: usize = 2;
const TIMER_STALL: usize = 3;
const TIMER_DEVICE: usize = 4;
const WM_WTSSESSION_CHANGE: u32 = 0x02B1;
const NOTIFY_FOR_THIS_SESSION: u32 = 0;
const WM_APP_GLIDE: u32 = w32.WM_APP + 1;
const WM_APP_QUIT: u32 = w32.WM_APP + 2;

const client_w: f32 = 1000;
const client_h: f32 = 640;
const blade_open: f32 = 280;
const blade_closed: f32 = 44;
const gutter: f32 = 10;
/// The glide curve, the same in both modes: CSS `ease`.
const ease_p1: rt.Vector2 = .{ .x = 0.25, .y = 0.1 };
const ease_p2: rt.Vector2 = .{ .x = 0.25, .y = 1.0 };

const Glide = struct { t0: i64 = 0, t1: i64 = 0, steps: u32 = 0, stalled_ms: u32 = 0 };

var opts: Opts = .{};
var qpf: i64 = 1;
var hwnd_main: ?w32.HWND = null;
var hwnd_blade: ?w32.HWND = null;
var hwnd_card: ?w32.HWND = null;
var glides: [64]Glide = [_]Glide{.{}} ** 64;
var glide_i: u32 = 0;
var running_glide: ?u32 = null;
var report_buf: [16 * 1024]u8 = undefined;
var report_len: usize = 0;

// ---- report -----------------------------------------------------------------

fn say(comptime fmt: []const u8, args: anytype) void {
    const s = std.fmt.bufPrint(report_buf[report_len..], fmt ++ "\n", args) catch return;
    report_len += s.len;
}

fn flushReport() void {
    const f = std.fs.cwd().createFile(opts.out, .{}) catch return;
    defer f.close();
    f.writeAll(report_buf[0..report_len]) catch {};
}

fn now() i64 {
    var t: i64 = 0;
    _ = w32.QueryPerformanceCounter(&t);
    return t;
}

fn qpcFromMs(v: u32) i64 {
    return @divTrunc(@as(i64, v) * qpf, 1000);
}

// ---- DWM compose sampler ---------------------------------------------------

/// The oracle is DirectComposition's frame statistics (Windows 11): every
/// frame DWM composes gets an id, and `DCompositionGetStatistics` names the
/// vblank it targeted. `DwmGetCompositionTimingInfo` cannot serve: measured on
/// this box (2026-10-29) its `cRefresh`/`cFrame` advance by one per CALL, not
/// per frame, so a poller counts its own polls.
const COMPOSITION_FRAME_ID_COMPLETED: u32 = 2;
const FrameStats = extern struct { start: u64, target: u64, period: u64 };
const GetFrameIdFn = *const fn (u32, *u64) callconv(.winapi) rt.HRESULT;
const GetStatsFn = *const fn (u64, *FrameStats, u32, ?*anyopaque, ?*u32) callconv(.winapi) rt.HRESULT;

const Sampler = struct {
    get_id: GetFrameIdFn,
    get_stats: GetStatsFn,
    stop: std.atomic.Value(bool) = .init(false),
    ts: [65536]i64 = undefined,
    n: usize = 0,
    period: f64 = 0,
    hz: f64 = 0,
    frames: u64 = 0,
    lost: u64 = 0,

    fn run(self: *Sampler) void {
        var last: u64 = 0;
        while (!self.stop.load(.acquire)) {
            var id: u64 = 0;
            if (!rt.failed(self.get_id(COMPOSITION_FRAME_ID_COMPLETED, &id)) and id != last) {
                // Every frame completed since the last poll, oldest first.
                var f = if (last == 0 or id - last > 64) id else last + 1;
                while (f <= id) : (f += 1) {
                    var st: FrameStats = undefined;
                    if (rt.failed(self.get_stats(f, &st, 0, null, null))) {
                        self.lost += 1;
                        continue;
                    }
                    if (self.period == 0 and st.period != 0) {
                        self.period = @floatFromInt(st.period);
                        self.hz = @as(f64, @floatFromInt(qpf)) / self.period;
                    }
                    if (last != 0 and self.n < self.ts.len) {
                        self.ts[self.n] = @intCast(st.target);
                        self.n += 1;
                        self.frames += 1;
                    }
                }
                last = id;
            }
            std.Thread.sleep(500 * std.time.ns_per_us);
        }
    }
};

var sampler: ?*Sampler = null;
var sampler_thread: ?std.Thread = null;

fn startSampler() void {
    const dcomp = rtLoad("dcomp.dll") orelse return;
    const get_id: GetFrameIdFn = @ptrCast(rtSym(dcomp, "DCompositionGetFrameId") orelse return);
    const get_stats: GetStatsFn = @ptrCast(rtSym(dcomp, "DCompositionGetStatistics") orelse return);
    const s = std.heap.page_allocator.create(Sampler) catch return;
    s.* = .{ .get_id = get_id, .get_stats = get_stats };
    sampler = s;
    sampler_thread = std.Thread.spawn(.{}, Sampler.run, .{s}) catch null;
}

// ---- per-window frame oracle (T2463) ---------------------------------------

/// The blade's colour in a BGRA readback (0x2b6cd8 as B, G, R).
const blade_bgr: [3]u8 = .{ 0xd8, 0x6c, 0x2b };

const WinSampler = struct {
    hwnd: w32.HWND,
    stop: std.atomic.Value(bool) = .init(false),
    ready: std.Thread.ResetEvent = .{},
    init_error: ?[]const u8 = null,
    init_hr: rt.HRESULT = 0,
    init_stage: []const u8 = "",
    item_w: i32 = 0,
    item_h: i32 = 0,
    borderless: bool = false,
    warp: bool = false,
    /// WGC's MinUpdateInterval before it was lowered, 100 ns ticks; -1 = n/a.
    default_min_interval: i64 = -1,
    /// QPC times of the frames whose blade edge moved.
    ts: [16384]i64 = undefined,
    n: usize = 0,
    frames: u64 = 0,
    /// Frames whose sampled row changed at all (edge or otherwise).
    row_changes: u64 = 0,
    first_edge: u32 = 0,
    last_edge: u32 = 0,
    min_edge: u32 = std.math.maxInt(u32),
    max_edge: u32 = 0,

    fn run(self: *WinSampler) void {
        var cap = wgc.Capture.init(std.heap.page_allocator, self.hwnd) catch |e| {
            self.init_error = @errorName(e);
            self.init_hr = wgc.lastHr();
            self.init_stage = wgc.stage;
            self.item_w = wgc.item_size.w;
            self.item_h = wgc.item_size.h;
            self.ready.set();
            return;
        };
        defer cap.deinit();
        self.borderless = cap.borderless;
        self.warp = cap.warp;
        self.default_min_interval = cap.default_min_interval orelse -1;
        self.ready.set();
        var have_prev = false;
        var prev_hash: u64 = 0;
        while (!self.stop.load(.acquire)) {
            const f = (cap.next(0.5) catch null) orelse {
                std.Thread.sleep(300 * std.time.ns_per_us);
                continue;
            };
            self.frames += 1;
            const edge = wgc.runLength(f.row, blade_bgr, 12);
            const hash = std.hash.Wyhash.hash(0, f.row);
            if (!have_prev) {
                self.first_edge = edge;
            } else {
                if (hash != prev_hash) self.row_changes += 1;
                if (edge != self.last_edge and self.n < self.ts.len) {
                    // SystemRelativeTime is QPC expressed in 100 ns units.
                    self.ts[self.n] = @intCast(@divTrunc(@as(i128, f.time_100ns) * qpf, 10_000_000));
                    self.n += 1;
                }
            }
            have_prev = true;
            prev_hash = hash;
            self.last_edge = edge;
            self.min_edge = @min(self.min_edge, edge);
            self.max_edge = @max(self.max_edge, edge);
        }
    }
};

var win_sampler: ?*WinSampler = null;
var win_sampler_thread: ?std.Thread = null;

fn startWinSampler(hwnd: w32.HWND) void {
    const s = std.heap.page_allocator.create(WinSampler) catch return;
    s.* = .{ .hwnd = hwnd };
    win_sampler_thread = std.Thread.spawn(.{}, WinSampler.run, .{s}) catch return;
    s.ready.wait();
    win_sampler = s;
}

extern "kernel32" fn LoadLibraryW([*:0]const u16) callconv(.winapi) ?*anyopaque;
extern "kernel32" fn GetProcAddress(*anyopaque, [*:0]const u8) callconv(.winapi) ?*anyopaque;
extern "kernel32" fn Sleep(u32) callconv(.winapi) void;
extern "kernel32" fn GetCurrentThreadId() callconv(.winapi) u32;
extern "user32" fn PostThreadMessageW(u32, u32, usize, isize) callconv(.winapi) i32;
extern "wtsapi32" fn WTSRegisterSessionNotification(w32.HWND, u32) callconv(.winapi) i32;
extern "kernel32" fn GetCurrentProcess() callconv(.winapi) std.os.windows.HANDLE;
extern "kernel32" fn GetProcessTimes(std.os.windows.HANDLE, *u64, *u64, *u64, *u64) callconv(.winapi) i32;

/// User + kernel CPU this process has used, in 100 ns ticks.
fn processCpu() u64 {
    var c: u64 = 0;
    var e: u64 = 0;
    var k: u64 = 0;
    var u: u64 = 0;
    if (GetProcessTimes(GetCurrentProcess(), &c, &e, &k, &u) == 0) return 0;
    return k + u;
}

extern "kernel32" fn GetCurrentThread() callconv(.winapi) std.os.windows.HANDLE;
extern "kernel32" fn GetThreadTimes(std.os.windows.HANDLE, *u64, *u64, *u64, *u64) callconv(.winapi) i32;

/// User + kernel CPU one thread has used, in 100 ns ticks (0 when unreadable).
fn threadCpu(h: std.os.windows.HANDLE) u64 {
    var c: u64 = 0;
    var e: u64 = 0;
    var k: u64 = 0;
    var u: u64 = 0;
    if (GetThreadTimes(h, &c, &e, &k, &u) == 0) return 0;
    return k + u;
}

/// The CPU the run's work costs, apart from the oracle's own (T2734). Both
/// samplers poll in a loop and the WGC one reads back every frame, so they
/// spend ~1.4 s a glide in every mode and drown the path being measured.
const CpuMark = struct {
    process: u64 = 0,
    /// The thread this is called on: the UI thread (startGlide / finish).
    ui: u64 = 0,
    /// Both sampler threads together.
    samplers: u64 = 0,
};

/// 100 ns ticks between two readings, in ms.
fn cpuMs(end: u64, start: u64) f64 {
    return @as(f64, @floatFromInt(end -| start)) / 10_000;
}

fn cpuMark() CpuMark {
    var m: CpuMark = .{ .process = processCpu(), .ui = threadCpu(GetCurrentThread()) };
    if (sampler_thread) |t| m.samplers += threadCpu(t.getHandle());
    if (win_sampler_thread) |t| m.samplers += threadCpu(t.getHandle());
    return m;
}

var cpu_at_first_glide: CpuMark = .{};

fn rtLoad(comptime name: []const u8) ?*anyopaque {
    return LoadLibraryW(std.unicode.utf8ToUtf16LeStringLiteral(name));
}

fn rtSym(lib: *anyopaque, name: [*:0]const u8) ?*anyopaque {
    return GetProcAddress(lib, name);
}

// ---- the scene, both ways ---------------------------------------------------

fn bladeTarget(i: u32) f32 {
    return if (i % 2 == 0) blade_closed else blade_open;
}

fn bladeStart(i: u32) f32 {
    return if (i % 2 == 0) blade_open else blade_closed;
}

/// CSS cubic-bezier evaluated the way the compositor does: solve x(t) = p
/// for t, return y(t).
fn bezier(p: f32) f32 {
    const ax = 3 * ease_p1.x - 3 * ease_p2.x + 1;
    const bx = 3 * ease_p2.x - 6 * ease_p1.x;
    const cx = 3 * ease_p1.x;
    const ay = 3 * ease_p1.y - 3 * ease_p2.y + 1;
    const by = 3 * ease_p2.y - 6 * ease_p1.y;
    const cy = 3 * ease_p1.y;
    var t = p;
    var k: u32 = 0;
    while (k < 8) : (k += 1) {
        const x = ((ax * t + bx) * t + cx) * t - p;
        const dx = (3 * ax * t + 2 * bx) * t + cx;
        if (@abs(dx) < 1e-6) break;
        t -= x / dx;
    }
    t = std.math.clamp(t, 0, 1);
    return ((ay * t + by) * t + cy) * t;
}

fn gdiLayout(blade_w: f32) void {
    const hdwp = w32.BeginDeferWindowPos(2) orelse return;
    const bw: i32 = @intFromFloat(blade_w);
    const cx: i32 = @intFromFloat(blade_w + gutter);
    const h: i32 = @intFromFloat(client_h);
    const flags = w32.SWP_NOZORDER | w32.SWP_NOACTIVATE;
    const a = w32.DeferWindowPos(hdwp, hwnd_blade.?, null, 0, 0, bw, h, flags) orelse return;
    const b = w32.DeferWindowPos(a, hwnd_card.?, null, cx, 0, @as(i32, @intFromFloat(client_w)) - cx, h, flags) orelse return;
    _ = w32.EndDeferWindowPos(b);
}

const Comp = struct {
    dq: rt.Obj,
    compositor: rt.Compositor,
    target: rt.Obj,
    blade: rt.Obj,
    card: rt.Obj,
    easing: rt.Obj,
    /// The blade's drawn content when `--surface` asked for one.
    surface: ?surf.Surface = null,

    fn init(hwnd: w32.HWND) !Comp {
        const dq = try stage("dispatcher-queue", rt.initThread());
        const c = try stage("compositor", rt.Compositor.create());
        const target = try stage("desktop-window-target", c.createTarget(hwnd, false));
        const root = try stage("visuals", c.createContainerVisual());
        try stage("visuals", rt.targetSetRoot(target, root));
        const desk = try c.createSpriteVisual();
        const blade = try c.createSpriteVisual();
        const card = try c.createSpriteVisual();
        try sprite(c, root, desk, .{ .a = 255, .r = 0x16, .g = 0x18, .b = 0x1d }, .{ .x = 0, .y = 0, .z = 0 }, .{ .x = client_w, .y = client_h });
        try sprite(c, root, blade, .{ .a = 255, .r = 0x2b, .g = 0x6c, .b = 0xd8 }, .{ .x = 0, .y = 0, .z = 0 }, .{ .x = blade_open, .y = client_h });
        try sprite(c, root, card, .{ .a = 255, .r = 0x3a, .g = 0x3f, .b = 0x4a }, .{ .x = blade_open + gutter, .y = 0, .z = 0 }, .{ .x = client_w - blade_open - gutter, .y = client_h });
        var s: ?surf.Surface = null;
        if (opts.surface) |kind| {
            // Same colour as the sprite it replaces (BGRA), so the capture
            // oracle tracks the blade's edge exactly as before; a surface that
            // went blank after a rebind reads as a blade that vanished.
            s = try stage("drawing-surface", surf.Surface.init(std.heap.page_allocator, c, kind, @intFromFloat(blade_open), @intFromFloat(client_h), .{ blade_bgr[0], blade_bgr[1], blade_bgr[2], 0xff }));
            try stage("drawing-surface", rt.spriteSetBrush(blade, s.?.brush));
        }
        return .{
            .dq = dq,
            .compositor = c,
            .target = target,
            .blade = blade,
            .card = card,
            .easing = try c.createCubicBezier(ease_p1, ease_p2),
            .surface = s,
        };
    }

    fn sprite(c: rt.Compositor, root: rt.Obj, v: rt.Obj, color: rt.Color, off: rt.Vector3, size: rt.Vector2) !void {
        const brush = try c.createColorBrush(color);
        defer rt.release(brush);
        try rt.spriteSetBrush(v, brush);
        try rt.visualSetOffset(v, off);
        try rt.visualSetSize(v, size);
        try rt.containerAppend(root, v);
    }

    /// One glide is three declarations; DWM runs them from here on.
    fn glide(self: *Comp, i: u32) !void {
        const from = bladeStart(i);
        const to = bladeTarget(i);
        const d = rt.ms(opts.duration_ms);

        const bsize = try self.compositor.createVector2Animation();
        defer rt.release(bsize);
        try rt.vector2InsertKey(bsize, 0, .{ .x = from, .y = client_h }, self.easing);
        try rt.vector2InsertKey(bsize, 1, .{ .x = to, .y = client_h }, self.easing);
        try rt.animationSetDuration(bsize, d);

        const coff = try self.compositor.createVector3Animation();
        defer rt.release(coff);
        try rt.vector3InsertKey(coff, 0, .{ .x = from + gutter, .y = 0, .z = 0 }, self.easing);
        try rt.vector3InsertKey(coff, 1, .{ .x = to + gutter, .y = 0, .z = 0 }, self.easing);
        try rt.animationSetDuration(coff, d);

        const csize = try self.compositor.createVector2Animation();
        defer rt.release(csize);
        try rt.vector2InsertKey(csize, 0, .{ .x = client_w - from - gutter, .y = client_h }, self.easing);
        try rt.vector2InsertKey(csize, 1, .{ .x = client_w - to - gutter, .y = client_h }, self.easing);
        try rt.animationSetDuration(csize, d);

        try rt.startAnimation(self.blade, "Size", bsize);
        try rt.startAnimation(self.card, "Offset", coff);
        try rt.startAnimation(self.card, "Size", csize);
    }
};

var failed_stage: []const u8 = "";

fn stage(comptime name: []const u8, r: anytype) @TypeOf(r) {
    if (r) |_| {} else |_| failed_stage = name;
    return r;
}

var comp: ?Comp = null;

// ---- worker-thread compositor ---------------------------------------------

var worker_tid: std.atomic.Value(u32) = .init(0);
var worker_ready: std.Thread.ResetEvent = .{};
var worker_hr: rt.HRESULT = 0;
var worker_ok: bool = false;

fn workerMain(hwnd: w32.HWND) void {
    var msg: w32.MSG = undefined;
    _ = w32.PeekMessageW(&msg, null, 0, 0, 0); // create this thread's queue
    worker_tid.store(GetCurrentThreadId(), .release);
    var c = Comp.init(hwnd) catch {
        worker_hr = rt.last_hr;
        worker_ready.set();
        return;
    };
    worker_ok = true;
    worker_ready.set();
    while (w32.GetMessageW(&msg, null, 0, 0) > 0) {
        if (msg.message == WM_APP_GLIDE) {
            c.glide(@intCast(msg.wParam)) catch {};
            continue;
        }
        if (msg.message == WM_APP_QUIT) break;
        _ = w32.TranslateMessage(&msg);
        _ = w32.DispatchMessageW(&msg);
    }
}

// ---- schedule ---------------------------------------------------------------

fn startGlide(hwnd: w32.HWND) void {
    const i = glide_i;
    const t0 = now();
    glides[i] = .{ .t0 = t0, .t1 = t0 + qpcFromMs(opts.duration_ms) };
    running_glide = i;
    switch (opts.mode) {
        .gdi => _ = w32.SetTimer(hwnd, TIMER_STEP, 16, null),
        .comp => switch (opts.thread) {
            .ui => if (comp) |*c| c.glide(i) catch {
                say("GLIDE_ERROR i={d} hr=0x{x}", .{ i, @as(u32, @bitCast(rt.last_hr)) });
            },
            .worker => _ = PostThreadMessageW(worker_tid.load(.acquire), WM_APP_GLIDE, i, 0),
        },
        .idle => {},
    }
    if (i == 0) cpu_at_first_glide = cpuMark();
    if (opts.rebind_after) |n| if (n == i) rebindNow("glide", i);
    if (opts.stall_ms > 0) _ = w32.SetTimer(hwnd, TIMER_STALL, opts.duration_ms / 2, null);
    glide_i += 1;
    _ = w32.SetTimer(hwnd, TIMER_NEXT, opts.duration_ms + opts.gap_ms, null);
}

/// Swap a fresh device in under the blade's surface mid-glide (T2465): the
/// recovery path a Remote Desktop connect takes, driven on purpose.
fn rebindNow(why: []const u8, i: u32) void {
    const c = &(comp orelse return);
    const s = &(c.surface orelse {
        say("DEVICE rebind why={s} glide={d} skipped=no-surface", .{ why, i });
        return;
    });
    const t0 = now();
    const warp = s.rebind(opts.rebind_to) catch {
        say("DEVICE rebind why={s} glide={d} ok=false hr=0x{x}", .{ why, i, @as(u32, @bitCast(surf.lastHr())) });
        return;
    };
    const took_ms = @as(f64, @floatFromInt(now() - t0)) * 1000 / @as(f64, @floatFromInt(qpf));
    say("DEVICE rebind why={s} glide={d} ok=true warp={} took_ms={d:.2} draws={d}", .{ why, i, warp, took_ms, s.draws });
}

/// The device-loss check: on a session change, and on a slow timer for the
/// losses no message announces (driver update, TDR).
fn checkDevice(why: []const u8) void {
    const c = &(comp orelse return);
    const s = &(c.surface orelse return);
    const lost = s.recoverIfLost() catch {
        say("DEVICE lost why={s} recovered=false hr=0x{x}", .{ why, @as(u32, @bitCast(surf.lastHr())) });
        return;
    };
    if (lost) |reason| say("DEVICE lost why={s} reason=0x{x} recovered=true warp={} rebinds={d}", .{ why, @as(u32, @bitCast(reason)), s.device.warp, s.rebinds });
}

fn gdiStep(hwnd: w32.HWND) void {
    const i = running_glide orelse return;
    const g = &glides[i];
    const p: f32 = @floatCast(@min(1.0, @as(f64, @floatFromInt(now() - g.t0)) /
        @as(f64, @floatFromInt(g.t1 - g.t0))));
    const from = bladeStart(i);
    gdiLayout(from + (bladeTarget(i) - from) * bezier(p));
    g.steps += 1;
    if (p >= 1) {
        _ = w32.KillTimer(hwnd, TIMER_STEP);
        running_glide = null;
    }
}

/// The refresh period in QPC ticks; 120 Hz when DComp statistics are missing.
fn periodQpc() f64 {
    if (sampler) |s| if (s.period > 0) return s.period;
    return @as(f64, @floatFromInt(qpf)) / 120.0;
}

fn finishWindow() void {
    const ws = win_sampler orelse {
        say("WSUMMARY mode={s} oracle=UNAVAILABLE", .{@tagName(opts.mode)});
        return;
    };
    ws.stop.store(true, .release);
    if (win_sampler_thread) |t| t.join();
    if (ws.init_error) |e| {
        say("WSUMMARY mode={s} oracle=UNAVAILABLE stage=capture-{s} error={s} hr=0x{x} item={d}x{d}", .{ @tagName(opts.mode), ws.init_stage, e, @as(u32, @bitCast(ws.init_hr)), ws.item_w, ws.item_h });
        return;
    }
    say("WCLOCK frames={d} edge_moves={d} row_changes={d} edge_first={d} edge_last={d} edge_min={d} edge_max={d} borderless={} warp={} default_min_interval_ms={d:.3}", .{
        ws.frames,
        ws.n,
        ws.row_changes,
        ws.first_edge,
        ws.last_edge,
        if (ws.frames == 0) 0 else ws.min_edge,
        ws.max_edge,
        ws.borderless,
        ws.warp,
        @as(f64, @floatFromInt(ws.default_min_interval)) / 10_000,
    });
    const period = periodQpc();
    var holds: stats.Holds = .{};
    for (glides[0..glide_i]) |g| holds.add(ws.ts[0..ws.n], g.t0, g.t1, period);
    say("WHOLDS refreshes_per_new_frame 1={d} 2={d} 3={d} 4={d} 5+={d}", .{ holds.n[0], holds.n[1], holds.n[2], holds.n[3], holds.n[4] });
    const to_ms = 1000 / @as(f64, @floatFromInt(qpf));
    var scratch: [4096]f64 = undefined;
    var adv_min: f64 = std.math.inf(f64);
    var adv_sum: f64 = 0;
    var skipped: u32 = 0;
    var gap_max: f64 = 0;
    var moves: u32 = 0;
    for (glides[0..glide_i], 0..) |g, i| {
        const sc = stats.score(ws.ts[0..ws.n], g.t0, g.t1, period, &scratch);
        say("WGLIDE i={d} dir={s} new_frames={d} refreshes={d:.1} advance={d:.3} skipped={d} max_gap_ms={d:.2} p95_gap_ms={d:.2} ui_steps={d} stalled_ms={d}", .{
            i,
            if (i % 2 == 0) "collapse" else "expand",
            sc.composes,
            sc.refreshes,
            sc.advance,
            sc.skipped,
            sc.max_gap * to_ms,
            sc.p95_gap * to_ms,
            g.steps,
            g.stalled_ms,
        });
        adv_min = @min(adv_min, sc.advance);
        adv_sum += sc.advance;
        skipped += sc.skipped;
        gap_max = @max(gap_max, sc.max_gap * to_ms);
        moves += sc.composes;
    }
    say("WSUMMARY mode={s} thread={s} stall_ms={d} glides={d} new_frames={d} advance_min={d:.3} advance_mean={d:.3} skipped_total={d} max_gap_ms={d:.2}", .{
        @tagName(opts.mode),
        @tagName(opts.thread),
        opts.stall_ms,
        glide_i,
        moves,
        if (glide_i == 0) 0 else adv_min,
        adv_sum / @as(f64, @floatFromInt(@max(1, glide_i))),
        skipped,
        gap_max,
    });
}

fn finish() void {
    // Read before either sampler is joined: a joined thread's handle is closed.
    const end = cpuMark();
    const n: f64 = @floatFromInt(@max(1, glide_i));
    const cpu_ms = cpuMs(end.process, cpu_at_first_glide.process);
    const samplers_ms = cpuMs(end.samplers, cpu_at_first_glide.samplers);
    const work_ms = @max(0, cpu_ms - samplers_ms);
    const ui_ms = cpuMs(end.ui, cpu_at_first_glide.ui);
    say("CPU mode={s} surface={s} process_ms={d:.1} per_glide_ms={d:.2} samplers_ms={d:.1} work_ms={d:.1} work_per_glide_ms={d:.2} ui_ms={d:.1} ui_per_glide_ms={d:.2}", .{
        @tagName(opts.mode),
        if (opts.surface) |k| @tagName(k) else "none",
        cpu_ms,
        cpu_ms / n,
        samplers_ms,
        work_ms,
        work_ms / n,
        ui_ms,
        ui_ms / n,
    });
    if (comp) |c| if (c.surface) |s| say("DEVICE final warp={} draws={d} rebinds={d} removed_reason=0x{x}", .{ s.device.warp, s.draws, s.rebinds, @as(u32, @bitCast(s.device.removedReason())) });
    finishWindow();
    const s = sampler orelse {
        say("SUMMARY mode={s} oracle=UNAVAILABLE (no DCompositionGetFrameId: needs Windows 11)", .{@tagName(opts.mode)});
        return;
    };
    s.stop.store(true, .release);
    if (sampler_thread) |t| t.join();
    say("CLOCK refresh_hz={d:.2} period_ms={d:.3} frames_seen={d} stats_lost={d}", .{
        s.hz,
        s.period * 1000 / @as(f64, @floatFromInt(qpf)),
        s.frames,
        s.lost,
    });
    var scratch: [4096]f64 = undefined;
    var adv_min: f64 = std.math.inf(f64);
    var adv_sum: f64 = 0;
    var skipped: u32 = 0;
    var gap_max: f64 = 0;
    const to_ms = 1000 / @as(f64, @floatFromInt(qpf));
    for (glides[0..glide_i], 0..) |g, i| {
        const sc = stats.score(s.ts[0..s.n], g.t0, g.t1, s.period, &scratch);
        say("GLIDE i={d} dir={s} composes={d} refreshes={d:.1} advance={d:.3} skipped={d} max_gap_ms={d:.2} p95_gap_ms={d:.2} ui_steps={d} stalled_ms={d}", .{
            i,
            if (i % 2 == 0) "collapse" else "expand",
            sc.composes,
            sc.refreshes,
            sc.advance,
            sc.skipped,
            sc.max_gap * to_ms,
            sc.p95_gap * to_ms,
            g.steps,
            g.stalled_ms,
        });
        adv_min = @min(adv_min, sc.advance);
        adv_sum += sc.advance;
        skipped += sc.skipped;
        gap_max = @max(gap_max, sc.max_gap * to_ms);
    }
    say("SUMMARY mode={s} thread={s} stall_ms={d} glides={d} advance_min={d:.3} advance_mean={d:.3} skipped_total={d} max_gap_ms={d:.2}", .{
        @tagName(opts.mode),
        @tagName(opts.thread),
        opts.stall_ms,
        glide_i,
        adv_min,
        adv_sum / @as(f64, @floatFromInt(@max(1, glide_i))),
        skipped,
        gap_max,
    });
}

fn wndProc(hwnd: w32.HWND, msg: u32, wp: usize, lp: isize) callconv(.winapi) isize {
    switch (msg) {
        w32.WM_TIMER => {
            switch (wp) {
                TIMER_NEXT => {
                    _ = w32.KillTimer(hwnd, TIMER_NEXT);
                    if (glide_i < opts.glides) {
                        startGlide(hwnd);
                    } else {
                        finish();
                        _ = w32.DestroyWindow(hwnd);
                    }
                },
                TIMER_STEP => gdiStep(hwnd),
                TIMER_STALL => {
                    _ = w32.KillTimer(hwnd, TIMER_STALL);
                    Sleep(opts.stall_ms);
                    if (glide_i > 0) glides[glide_i - 1].stalled_ms = opts.stall_ms;
                },
                TIMER_DEVICE => checkDevice("timer"),
                else => {},
            }
            return 0;
        },
        WM_WTSSESSION_CHANGE => {
            say("SESSION event={s} code={d}", .{ surf.sessionEventName(wp), wp });
            if (surf.sessionEventChecksDevice(wp)) checkDevice(surf.sessionEventName(wp));
            return 0;
        },
        w32.WM_DESTROY => {
            w32.PostQuitMessage(0);
            return 0;
        },
        else => return w32.DefWindowProcW(hwnd, msg, wp, lp),
    }
}

fn registerClass(name: [*:0]const u16, proc: anytype, color: ?u32) void {
    const wc: w32.WNDCLASSEXW = .{
        .cbSize = @sizeOf(w32.WNDCLASSEXW),
        .style = 0,
        .lpfnWndProc = proc,
        .cbClsExtra = 0,
        .cbWndExtra = 0,
        .hInstance = null,
        .hIcon = null,
        .hCursor = null,
        .hbrBackground = if (color) |c| w32.CreateSolidBrush(c) else null,
        .lpszMenuName = null,
        .lpszClassName = name,
        .hIconSm = null,
    };
    _ = w32.RegisterClassExW(&wc);
}

fn parseArgs(alloc: std.mem.Allocator) !void {
    const args = try std.process.argsAlloc(alloc);
    for (args[1..]) |a| {
        if (std.mem.startsWith(u8, a, "--mode=")) {
            opts.mode = std.meta.stringToEnum(Mode, a[7..]) orelse return error.BadMode;
        } else if (std.mem.startsWith(u8, a, "--thread=")) {
            opts.thread = std.meta.stringToEnum(ThreadKind, a[9..]) orelse return error.BadThread;
        } else if (std.mem.startsWith(u8, a, "--glides=")) {
            opts.glides = @min(64, try std.fmt.parseInt(u32, a[9..], 10));
        } else if (std.mem.startsWith(u8, a, "--duration-ms=")) {
            opts.duration_ms = try std.fmt.parseInt(u32, a[14..], 10);
        } else if (std.mem.startsWith(u8, a, "--gap-ms=")) {
            opts.gap_ms = try std.fmt.parseInt(u32, a[9..], 10);
        } else if (std.mem.startsWith(u8, a, "--stall-ms=")) {
            opts.stall_ms = try std.fmt.parseInt(u32, a[11..], 10);
        } else if (std.mem.startsWith(u8, a, "--ghost-alpha=")) {
            opts.ghost_alpha = try std.fmt.parseInt(u8, a[14..], 10);
        } else if (std.mem.eql(u8, a, "--ghost")) {
            opts.ghost = true;
        } else if (std.mem.startsWith(u8, a, "--x=")) {
            opts.x = try std.fmt.parseInt(i32, a[4..], 10);
        } else if (std.mem.startsWith(u8, a, "--y=")) {
            opts.y = try std.fmt.parseInt(i32, a[4..], 10);
        } else if (std.mem.startsWith(u8, a, "--grab-hwnd=")) {
            opts.grab_hwnd = try std.fmt.parseInt(usize, a[12..], 0);
        } else if (std.mem.startsWith(u8, a, "--grab-wait-ms=")) {
            opts.grab_wait_ms = try std.fmt.parseInt(u32, a[15..], 10);
        } else if (std.mem.startsWith(u8, a, "--film-hwnd=")) {
            opts.film_hwnd = try std.fmt.parseInt(usize, a[12..], 0);
        } else if (std.mem.startsWith(u8, a, "--film-ms=")) {
            opts.film_ms = try std.fmt.parseInt(u32, a[10..], 10);
        } else if (std.mem.startsWith(u8, a, "--film-dir=")) {
            opts.film_dir = a[11..];
        } else if (std.mem.startsWith(u8, a, "--pool-w=")) {
            opts.pool_w = try std.fmt.parseInt(i32, a[9..], 10);
        } else if (std.mem.startsWith(u8, a, "--pool-h=")) {
            opts.pool_h = try std.fmt.parseInt(i32, a[9..], 10);
        } else if (std.mem.eql(u8, a, "--popups")) {
            opts.popups = true;
        } else if (std.mem.startsWith(u8, a, "--surface=")) {
            opts.surface = std.meta.stringToEnum(surf.DeviceKind, a[10..]) orelse return error.BadSurface;
        } else if (std.mem.startsWith(u8, a, "--rebind-after-glide=")) {
            opts.rebind_after = try std.fmt.parseInt(u32, a[21..], 10);
        } else if (std.mem.startsWith(u8, a, "--rebind-to=")) {
            opts.rebind_to = std.meta.stringToEnum(surf.DeviceKind, a[12..]) orelse return error.BadSurface;
        } else if (std.mem.startsWith(u8, a, "--out=")) {
            opts.out = a[6..];
        } else return error.UnknownArg;
    }
}

pub fn main() !u8 {
    var gpa: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    defer gpa.deinit();
    parseArgs(gpa.allocator()) catch |e| {
        say("SPIKE init=FAILED stage=args error={s}", .{@errorName(e)});
        flushReport();
        return 2;
    };
    qpf = @intCast(std.os.windows.QueryPerformanceFrequency());
    if (opts.surface != null and (opts.mode != .comp or opts.thread != .ui)) {
        // The rebind and the session hook live on the UI thread's message loop.
        say("SPIKE init=FAILED stage=args error=SurfaceNeedsCompModeOnUiThread", .{});
        flushReport();
        return 2;
    }
    if (opts.grab_hwnd != 0) return grabMain(gpa.allocator());
    if (opts.film_hwnd != 0) return filmMain(gpa.allocator());

    const main_class = std.unicode.utf8ToUtf16LeStringLiteral("GhozttyCompSpike");
    const blade_class = std.unicode.utf8ToUtf16LeStringLiteral("GhozttyCompSpikeBlade");
    const card_class = std.unicode.utf8ToUtf16LeStringLiteral("GhozttyCompSpikeCard");
    // COLORREF is 0x00BBGGRR.
    registerClass(main_class, &wndProc, if (opts.mode == .comp) null else 0x001d1816);
    registerClass(blade_class, &w32.DefWindowProcW, 0x00d86c2b);
    registerClass(card_class, &w32.DefWindowProcW, 0x004a3f3a);

    const ex: u32 = w32.WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW |
        (if (opts.mode == .comp) WS_EX_NOREDIRECTIONBITMAP else 0) |
        (if (opts.ghost) w32.WS_EX_LAYERED | w32.WS_EX_TRANSPARENT else 0);
    // Window size for a 1000x640 client at 96 dpi; the scene is laid out in
    // client pixels, so exact chrome size does not matter to the oracle.
    const hwnd = w32.CreateWindowExW(
        ex,
        main_class,
        std.unicode.utf8ToUtf16LeStringLiteral("ghoztty comp spike"),
        w32.WS_OVERLAPPEDWINDOW | w32.WS_CLIPCHILDREN,
        opts.x,
        opts.y,
        1016,
        679,
        null,
        null,
        null,
        null,
    ) orelse {
        say("SPIKE init=FAILED stage=window", .{});
        flushReport();
        return 2;
    };
    hwnd_main = hwnd;
    if (opts.ghost) _ = w32.SetLayeredWindowAttributes(hwnd, 0, opts.ghost_alpha, w32.LWA_ALPHA);

    // idle builds the same child windows as gdi and never moves them, so the
    // noise floor shows the same picture as the gdi run.
    if (opts.mode == .gdi or opts.mode == .idle) {
        hwnd_blade = w32.CreateWindowExW(0, blade_class, std.unicode.utf8ToUtf16LeStringLiteral(""), w32.WS_CHILD | WS_VISIBLE, 0, 0, 1, 1, hwnd, null, null, null);
        hwnd_card = w32.CreateWindowExW(0, card_class, std.unicode.utf8ToUtf16LeStringLiteral(""), w32.WS_CHILD | WS_VISIBLE, 0, 0, 1, 1, hwnd, null, null, null);
        gdiLayout(blade_open);
    }

    var target_hr: rt.HRESULT = 0;
    if (opts.mode == .comp) switch (opts.thread) {
        .ui => {
            comp = Comp.init(hwnd) catch {
                say("SPIKE mode=comp thread=ui init=FAILED stage={s} hr=0x{x} surface_hr=0x{x}", .{ failed_stage, @as(u32, @bitCast(rt.last_hr)), @as(u32, @bitCast(surf.lastHr())) });
                flushReport();
                return 3;
            };
            if (comp.?.surface) |s| {
                const registered = WTSRegisterSessionNotification(hwnd, NOTIFY_FOR_THIS_SESSION) != 0;
                _ = w32.SetTimer(hwnd, TIMER_DEVICE, 250, null);
                say("DEVICE init kind={s} warp={} draws={d} session_notify={}", .{ @tagName(s.kind), s.device.warp, s.draws, registered });
            }
        },
        .worker => {
            _ = std.Thread.spawn(.{}, workerMain, .{hwnd}) catch return 2;
            worker_ready.wait();
            target_hr = worker_hr;
            if (!worker_ok) {
                say("SPIKE mode=comp thread=worker init=FAILED stage={s} hr=0x{x}", .{ failed_stage, @as(u32, @bitCast(worker_hr)) });
                flushReport();
                return 3;
            }
        },
    };

    _ = w32.ShowWindow(hwnd, w32.SW_SHOWNOACTIVATE);
    if (opts.ghost) _ = w32.SetWindowPos(hwnd, HWND_BOTTOM, 0, 0, 0, 0, w32.SWP_NOMOVE | w32.SWP_NOSIZE | w32.SWP_NOACTIVATE);
    say("SPIKE mode={s} thread={s} init=ok target_hr=0x{x} glides={d} duration_ms={d} stall_ms={d} ui_tid={d} worker_tid={d}", .{
        @tagName(opts.mode),
        @tagName(opts.thread),
        @as(u32, @bitCast(target_hr)),
        opts.glides,
        opts.duration_ms,
        opts.stall_ms,
        GetCurrentThreadId(),
        worker_tid.load(.acquire),
    });

    startSampler();
    startWinSampler(hwnd);
    // Warm-up before the first glide: the first composes after showing a
    // window are the window appearing, not the glide.
    _ = w32.SetTimer(hwnd, TIMER_NEXT, 800, null);

    var msg: w32.MSG = undefined;
    while (w32.GetMessageW(&msg, null, 0, 0) > 0) {
        _ = w32.TranslateMessage(&msg);
        _ = w32.DispatchMessageW(&msg);
    }
    if (opts.thread == .worker) _ = PostThreadMessageW(worker_tid.load(.acquire), WM_APP_QUIT, 0, 0);
    flushReport();
    return 0;
}

// ---- grab (T2488) ------------------------------------------------------------

/// Capture one whole frame of `--grab-hwnd` and write it to `--out` as a BMP.
/// The SECOND frame is the one written: the first a new capture session hands
/// back can be the picture from before the session started.
fn grabMain(alloc: std.mem.Allocator) u8 {
    const hwnd: w32.HWND = @ptrFromInt(opts.grab_hwnd);
    var cap = wgc.Capture.initWith(alloc, hwnd, .{ .secondary_windows = opts.popups }) catch |e| {
        std.debug.print("GRAB init=FAILED stage={s} error={s} hr=0x{x}\n", .{ wgc.stage, @errorName(e), @as(u32, @bitCast(wgc.lastHr())) });
        return 3;
    };
    defer cap.deinit();
    const deadline = std.time.milliTimestamp() + opts.grab_wait_ms;
    var seen: u32 = 0;
    var last: ?wgc.Image = null;
    while (std.time.milliTimestamp() < deadline) {
        const img = cap.grab(alloc) catch |e| {
            std.debug.print("GRAB frame=FAILED error={s} hr=0x{x}\n", .{ @errorName(e), @as(u32, @bitCast(wgc.lastHr())) });
            return 3;
        } orelse {
            std.Thread.sleep(5 * std.time.ns_per_ms);
            continue;
        };
        if (last) |old| alloc.free(old.pixels);
        last = img;
        seen += 1;
        if (seen >= 2) break;
    }
    const img = last orelse {
        std.debug.print("GRAB frame=NONE waited_ms={d}\n", .{opts.grab_wait_ms});
        return 4;
    };
    writeBmp(opts.out, img) catch |e| {
        std.debug.print("GRAB write=FAILED error={s}\n", .{@errorName(e)});
        return 3;
    };
    std.debug.print("GRAB ok width={d} height={d} frames={d} warp={} popups={} out={s}\n", .{ img.width, img.height, seen, cap.warp, cap.secondary, opts.out });
    return 0;
}

/// Film every frame of `--film-hwnd` for `--film-ms` (T2516). Frames are held
/// in memory until the film ends and only then written, so disk speed can never
/// be why a frame went missing.
fn filmMain(alloc: std.mem.Allocator) u8 {
    const hwnd: w32.HWND = @ptrFromInt(opts.film_hwnd);
    const pool: ?wgc.SizeInt32 = if (opts.pool_w > 0 and opts.pool_h > 0) .{ .w = opts.pool_w, .h = opts.pool_h } else null;
    var cap = wgc.Capture.initWith(alloc, hwnd, .{ .pool_size = pool, .secondary_windows = opts.popups }) catch |e| {
        std.debug.print("FILM init=FAILED stage={s} error={s} hr=0x{x}\n", .{ wgc.stage, @errorName(e), @as(u32, @bitCast(wgc.lastHr())) });
        return 3;
    };
    defer cap.deinit();
    std.fs.cwd().makePath(opts.film_dir) catch {};
    var dir = std.fs.cwd().openDir(opts.film_dir, .{}) catch |e| {
        std.debug.print("FILM dir=FAILED error={s}\n", .{@errorName(e)});
        return 3;
    };
    defer dir.close();

    var frames: std.ArrayList(wgc.Image) = .empty;
    // The first frame a session hands back can predate it; it only arms.
    const first_deadline = std.time.milliTimestamp() + opts.grab_wait_ms;
    var armed = false;
    while (!armed and std.time.milliTimestamp() < first_deadline) {
        const img = cap.grab(alloc) catch null orelse {
            std.Thread.sleep(2 * std.time.ns_per_ms);
            continue;
        };
        alloc.free(img.pixels);
        armed = true;
    }
    if (!armed) {
        std.debug.print("FILM frame=NONE waited_ms={d}\n", .{opts.grab_wait_ms});
        return 4;
    }
    if (dir.createFile("ready", .{})) |f| f.close() else |_| {}

    const deadline = std.time.milliTimestamp() + opts.film_ms;
    while (std.time.milliTimestamp() < deadline) {
        const img = cap.grab(alloc) catch |e| {
            std.debug.print("FILM frame=FAILED error={s} hr=0x{x}\n", .{ @errorName(e), @as(u32, @bitCast(wgc.lastHr())) });
            return 3;
        } orelse {
            std.Thread.sleep(1 * std.time.ns_per_ms);
            continue;
        };
        frames.append(alloc, img) catch return 3;
    }

    var list: std.ArrayList(u8) = .empty;
    for (frames.items, 0..) |img, i| {
        // Crop to the window as it was in this frame.
        var crop = img;
        const cw: u32 = if (img.content.w > 0) @min(img.width, @as(u32, @intCast(img.content.w))) else img.width;
        const ch: u32 = if (img.content.h > 0) @min(img.height, @as(u32, @intCast(img.content.h))) else img.height;
        if (cw != img.width or ch != img.height) {
            const px = alloc.alloc(u8, @as(usize, cw) * ch * 4) catch return 3;
            var y: usize = 0;
            while (y < ch) : (y += 1) @memcpy(px[y * cw * 4 ..][0 .. cw * 4], img.pixels[y * img.width * 4 ..][0 .. cw * 4]);
            crop = .{ .time_100ns = img.time_100ns, .width = cw, .height = ch, .pixels = px, .content = img.content };
        }
        var name_buf: [32]u8 = undefined;
        const name = std.fmt.bufPrint(&name_buf, "f{d:0>4}.bmp", .{i}) catch return 3;
        var path_buf: [1024]u8 = undefined;
        const path = std.fmt.bufPrint(&path_buf, "{s}/{s}", .{ opts.film_dir, name }) catch return 3;
        writeBmp(path, crop) catch |e| {
            std.debug.print("FILM write=FAILED error={s}\n", .{@errorName(e)});
            return 3;
        };
        list.print(alloc, "{d} {d} {d} {d}\n", .{ i, img.time_100ns, img.content.w, img.content.h }) catch return 3;
    }
    dir.writeFile(.{ .sub_path = "frames.txt", .data = list.items }) catch return 3;
    std.debug.print("FILM ok frames={d} warp={} popups={} dir={s}\n", .{ frames.items.len, cap.warp, cap.secondary, opts.film_dir });
    return 0;
}

/// A top-down (negative height) 32-bit BI_RGB bitmap of BGRA rows.
fn writeBmp(path: []const u8, img: wgc.Image) !void {
    const f = try std.fs.cwd().createFile(path, .{});
    defer f.close();
    const data_len: u32 = @intCast(img.pixels.len);
    var hdr: [54]u8 = @splat(0);
    hdr[0] = 'B';
    hdr[1] = 'M';
    std.mem.writeInt(u32, hdr[2..6], 54 + data_len, .little);
    std.mem.writeInt(u32, hdr[10..14], 54, .little);
    std.mem.writeInt(u32, hdr[14..18], 40, .little);
    std.mem.writeInt(i32, hdr[18..22], @intCast(img.width), .little);
    std.mem.writeInt(i32, hdr[22..26], -@as(i32, @intCast(img.height)), .little);
    std.mem.writeInt(u16, hdr[26..28], 1, .little);
    std.mem.writeInt(u16, hdr[28..30], 32, .little);
    std.mem.writeInt(u32, hdr[34..38], data_len, .little);
    try f.writeAll(&hdr);
    try f.writeAll(img.pixels);
}

test {
    _ = stats;
    _ = rt;
    _ = wgc;
    _ = surf;
}

test "the GDI curve matches the compositor's endpoints and is monotonic" {
    try std.testing.expectApproxEqAbs(@as(f32, 0), bezier(0), 1e-4);
    try std.testing.expectApproxEqAbs(@as(f32, 1), bezier(1), 1e-4);
    var prev: f32 = 0;
    var i: u32 = 1;
    while (i <= 20) : (i += 1) {
        const y = bezier(@as(f32, @floatFromInt(i)) / 20);
        try std.testing.expect(y >= prev);
        prev = y;
    }
}
