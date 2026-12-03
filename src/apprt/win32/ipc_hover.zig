//! The `capture-hover` IPC action (T282): write a PNG of a window painted
//! WHILE A POINT OF IT IS HOVERED, to a caller-supplied path.
//!
//! ## What it is for
//!
//! Hover fills were unassertable in pixels off the input desktop, because a
//! posted `WM_MOUSEMOVE` cannot survive to the paint it dirties: the OS posts
//! `WM_MOUSELEAVE` within a frame (there is no real cursor for
//! `TrackMouseEvent` to watch) and `WM_PAINT` is the lowest-priority message
//! in the queue, so the leave is drained FIRST and the frame that gets painted
//! is the un-hovered one. `hover_capture.zig`'s header has the full statement
//! and the measurements; the short version is that it is an ordering problem,
//! not a race, so no faster capture wins it.
//!
//! ## The ordering guarantee, stated rather than hoped for
//!
//! Everything below happens on the GUI thread inside ONE handler call:
//!
//!   1. `WM_NCHITTEST` at the point (sent — a direct call to our own window
//!      procedure, since sender and target share a thread),
//!   2. the move — `WM_MOUSEMOVE` with client coordinates, or `WM_NCMOUSEMOVE`
//!      with the hit code and screen coordinates, routed exactly the way
//!      `Send-TestMouse` routes it (T263) — sent, so the hover state and its
//!      `InvalidateRect` happen on this stack,
//!   3. `RedrawWindow(RDW_UPDATENOW)`, which SENDS `WM_PAINT` on this stack
//!      for what the app invalidated - and ONLY that (T2896: it used to add
//!      `RDW_INVALIDATE` over the whole window, which repainted a hover whose
//!      handler never invalidated, so no fill assertion could fail on that),
//!   4. `PrintWindow` with no flags into a DIB section — the window repaints
//!      through `WM_PAINT` into PrintWindow's own surface, which is then copied
//!      into ours, so the captured frame is painted on this stack too (T1287
//!      measured that this path sends neither `WM_PRINT` nor `WM_PRINTCLIENT`).
//!
//! A posted message is only ever drained by the message loop, and the message
//! loop is not reached between (2) and (4) — the thread is inside this
//! function the whole time. So the `WM_MOUSELEAVE` that (2) arms cannot land
//! in the middle of the probe, whatever the box is doing. That is the
//! property, and it is about who is on the stack rather than about speed.
//!
//! (4) was `PW_RENDERFULLCONTENT` until T845, and that put a DWM copy of the
//! composited surface between the paint and the PNG — asynchronous, so about
//! one run in ten the picture predated the hover and `pane-banner.ps1` read the
//! rest frame as the hot one. `capture`'s own comment has the measurement.
//!
//! Nothing is un-done afterwards: the leave arrives on the next pump and
//! clears the hover exactly as it does today. The probe leaves no latched
//! state for the next assertion to trip over, which is why this is a capture
//! rather than a "suppress the leave while a debug flag is set" switch — that
//! one is product code whose failure mode is a hover stuck lit.
//!
//! ## Same gate, same reasons as `capture-pane`
//!
//! Debug/ReleaseSafe builds only, reachable over the IPC endpoint only, and
//! there is deliberately no `ghoztty +capture-hover` CLI verb — see
//! `ipc_capture.zig`'s header for the argument (a verb in
//! `src/cli/ghostty.zig`'s `Action` enum is a cross-platform CLI surface and a
//! Mac obligation, the T141 rule). The harness frames the request itself in
//! `test/win32/lib/HoverCapture.ps1`.
//!
//! ## The wire shape
//!
//! ```
//! {"action":"capture-hover","arguments":[
//!    "--hwnd=<decimal>","--x=<screen px>","--y=<screen px>",
//!    "--path=<file.png>","--client",
//!    "--retitle-target=<pane>","--retitle=<title>"]}
//! ```
//!
//! → `{"success":true,"data":{"path":…,"width":N,"height":N,"bytes":N,
//!      "hit":N,"nonclient":true|false,"changed":true|false,
//!      "changed_rect":null|{"left","top","right","bottom","pixels"},
//!      "masked_panes":N,
//!      "retitled":true|false,"left":N,"top":N}}`
//!
//! `--retitle-target`/`--retitle` (T1576, both or neither) change a pane's
//! title between the move and the paint, through `Surface.setTitle` — the
//! entry a terminal's OSC title takes. It is the other half of "state X
//! ARRIVES while the pointer is somewhere": a title change sent from outside
//! is asynchronous and lands on another stack, after the leave has already
//! cleared the hover, so without it the tab strip's freeze (T737) could only
//! ever be photographed with nothing arriving. Unlike the hover, the title
//! stays changed afterwards — it is a title, and the caller set it.
//!
//! `hit`/`nonclient` are reported because a probe that lands on the wrong
//! ROUTE and a probe that lands on an unlit control look identical in pixels —
//! the harness asserts the route it expected the same way `Get-TestMouseRoute`
//! lets a script assert "this point is the minimize button" before clicking.
//!
//! `changed` is the same idea for the MOMENT rather than the route (T845): the
//! window is photographed once before the move as well, and this says whether
//! the move altered a single pixel. A capture that comes back un-hovered is
//! this action's one failure that looks exactly like a success, and it is not
//! hypothetical — pane-banner.ps1 read a correct build as a dead button about
//! one run in twenty. A probe that expects a fill to light asserts
//! `changed == true` and gets a named failure instead of a picture of the wrong
//! moment; a probe deliberately hovering dead space asserts `changed == false`,
//! which is a sharper oracle than "these two pixels are similar".
//! `changed` compares COLOUR only and `changed_rect` boxes where it moved
//! (window-relative, right/bottom exclusive; T4005), so a dead-space probe that
//! reads `true` can name the region that moved instead of only the fact. A
//! `--composed` probe leaves the window's visible terminal panes out of both
//! (`masked_panes` says how many): DWM composes their GL frames as well, and a
//! caret blinking on the renderer thread is not the hover's paint.
//!
//! `honest` (T2896): the PNG and `changed` describe what the SCREEN would show
//! - the before-frame with only the region the app repainted for the move
//! replaced. Step (4)'s flags-0 `PrintWindow` repaints the whole window, so its
//! raw frame shows every hover state whether or not anything invalidated it;
//! the region is read by a `WH_CALLWNDPROC` hook (synchronous paints) plus a
//! sweep of the tree's pending update regions (`Repaint`). `repainted_rect`
//! boxes it, `paints` counts the synchronous paints, `repainted_whole` says it
//! could not be narrowed (a frame paint), and `unpainted_rect` boxes what the
//! full repaint showed that the app never repainted - a control lit outside
//! its own invalidate. `--composed` reads DWM, which already shows only what
//! was committed, so it is left raw (`honest` false).
//!
//! `left`/`top` are the window rect's screen origin, so a migrated probe keeps
//! its screen-coordinate math.
//!
//! `--composed` (T3981) swaps step (4) for `PW_RENDERFULLCONTENT`: what DWM
//! composes, which is the only capture that sees a window's composition desk
//! (the default chrome since T3954 - the stack strips live there). That copy
//! is asynchronous (T845, below), so the after-frame is re-read every
//! `composed_poll_ms` until it differs from the before-frame and holds for two
//! reads in a row (`hover_capture.composedStep`), capped at
//! `composed_max_polls`. The wait is `Sleep`, not a pump, so the ordering
//! guarantee above still holds: the leave stays queued throughout. `composed`
//! and `polls` come back in the reply.
const std = @import("std");
const Allocator = std.mem.Allocator;

const App = @import("App.zig");
const build_config = @import("../../build_config.zig");
const hover_capture = @import("hover_capture.zig");
const ipc_capture = @import("ipc_capture.zig");
const png_encode = @import("png_encode.zig");
const w32 = @import("win32.zig");

const log = std.log.scoped(.win32_ipc);

/// True when this build exposes the action at all. Callers dispatch on it so a
/// release build's answer is the ordinary "unknown action", not a special
/// refusal that would advertise the seam's existence and its spelling.
pub const enabled = build_config.is_debug;

/// Handle one `capture-hover` request on the GUI thread. Returns the response
/// JSON (allocated from `alloc`; the listener frees it).
pub fn handle(app: *App, alloc: Allocator, arguments: ?[]const []const u8) Allocator.Error![]u8 {
    const req = hover_capture.parse(arguments) catch |err| return switch (err) {
        error.BadHwnd => ipc_capture.errorResponse(alloc, "--hwnd must be a nonzero window handle", .{}),
        error.MissingPath => ipc_capture.errorResponse(alloc, "--path is required for capture-hover", .{}),
        error.BadCoord => ipc_capture.errorResponse(alloc, "--x and --y are required screen coordinates", .{}),
        error.BadRetitle => ipc_capture.errorResponse(alloc, "--retitle-target and --retitle go together", .{}),
    };

    // T1576: resolve the retitle's pane BEFORE the probe starts, so every
    // refusal it can produce happens with no message sent - a half-run probe
    // that moved the pointer and then refused would leave a hover for the
    // next assertion to trip over.
    const retitle_surface = if (req.retitle_target) |target| blk: {
        const entry = app.ipcLookup(target) orelse
            return ipc_capture.errorResponse(alloc, "pane '{s}' not found in registry", .{target});
        const pane = switch (entry) {
            .pane => |p| p,
            .window => |win| if (win.tab_count == 0)
                return ipc_capture.errorResponse(alloc, "pane '{s}' is no longer alive", .{target})
            else
                win.tab_active_pane[win.active_tab],
        };
        break :blk pane.surface() orelse
            return ipc_capture.errorResponse(alloc, "{s} is a viewer pane, not a terminal: it has no terminal title to change", .{target});
    } else null;
    const retitle_z: ?[:0]u8 = if (req.retitle) |t| try alloc.dupeZ(u8, t) else null;
    defer if (retitle_z) |z| alloc.free(z);

    // Every refusal below names a DIFFERENT state, for the reason T181 gave
    // `+read` the same treatment: a harness that cannot tell "that window is
    // gone" from "that window is somebody else's" from "the capture came back
    // empty" reports a product bug for a fixture mistake.
    const hwnd: w32.HWND = @ptrFromInt(req.hwnd);
    if (w32.IsWindow(hwnd) == 0)
        return ipc_capture.errorResponse(alloc, "hwnd {d} is not a window", .{req.hwnd});

    var pid: u32 = 0;
    const tid = w32.GetWindowThreadProcessId(hwnd, &pid);
    if (pid != w32.GetCurrentProcessId())
        return ipc_capture.errorResponse(
            alloc,
            "hwnd {d} belongs to process {d}, not to this app",
            .{ req.hwnd, pid },
        );
    // The ordering guarantee in this file's header is exactly "sender and
    // target share a thread", so a window on some other thread of ours is
    // refused rather than probed with the guarantee quietly gone. Nothing in
    // the app creates windows off the GUI thread today; if something ever
    // does, this says so instead of returning a picture that means nothing.
    if (tid != w32.GetCurrentThreadId())
        return ipc_capture.errorResponse(
            alloc,
            "hwnd {d} is owned by thread {d}, not by the GUI thread — the hover could not be held",
            .{ req.hwnd, tid },
        );

    var rect: w32.RECT = undefined;
    if (w32.GetWindowRect(hwnd, &rect) == 0)
        return ipc_capture.errorResponse(alloc, "hwnd {d} has no window rect", .{req.hwnd});
    const size = hover_capture.resolveSize(rect.right - rect.left, rect.bottom - rect.top) orelse
        return ipc_capture.errorResponse(
            alloc,
            "hwnd {d} is {d}x{d}: nothing to capture",
            .{ req.hwnd, rect.right - rect.left, rect.bottom - rect.top },
        );

    // T4005: a composed capture also sees the terminal panes' GL frames, and
    // their caret blinks on the renderer thread whatever this thread does - so
    // the before/after comparison skips them (`hover_capture.diffBoundsMasked`).
    var panes: PaneMask = .{ .origin = rect };
    if (req.composed) _ = w32.EnumChildWindows(hwnd, &PaneMask.visit, @bitCast(@intFromPtr(&panes)));
    const mask = panes.rects[0..panes.len];

    // ---- the probe: no message loop is reached from here to the capture ----
    var surface = Surface.init(hwnd, size) catch |err| return surfaceError(alloc, err, req.hwnd, size);
    defer surface.deinit();

    // The BEFORE frame (T845). A hovered capture that silently comes back
    // un-hovered is the one failure this action can have that looks exactly
    // like a success: the caller gets a valid PNG of the wrong moment, and what
    // notices is some other script's fill assertion going red on a correct
    // build. So the probe photographs the window as it stands FIRST, and
    // reports whether the move changed anything at all — a fact the caller can
    // assert on, rather than a difference it has to infer from two probes it
    // hoped were comparable. Cheap: one extra `PrintWindow`, no second encode.
    // T3981: `--composed` reads what DWM composes, so a window whose desk is a
    // composition visual (the default chrome since T3954) shows its strips.
    const print_flags: u32 = if (req.composed) w32.PW_RENDERFULLCONTENT else 0;
    // T2896: paint whatever was already pending FIRST, so the region read
    // below is the move's own and not some earlier invalidation the move
    // would otherwise be credited with.
    _ = w32.RedrawWindow(hwnd, null, null, w32.RDW_UPDATENOW | w32.RDW_ALLCHILDREN);
    surface.print(print_flags) catch |err| return surfaceError(alloc, err, req.hwnd, size);
    const before = alloc.dupe(u8, surface.dib) catch return error.OutOfMemory;
    defer alloc.free(before);

    // T2896: watch what the app repaints for the length of the move (and the
    // retitle). A thread hook, so it sees only this thread's sent messages,
    // and it is gone again before this function paints anything itself.
    var repaint = Repaint.init(hwnd, rect) orelse
        return ipc_capture.errorResponse(alloc, "could not make a region to record the repaint", .{});
    defer repaint.deinit();
    Repaint.active = &repaint;
    const hhook = w32.SetWindowsHookExW(w32.WH_CALLWNDPROC, &Repaint.hook, null, w32.GetCurrentThreadId());
    if (hhook == null) repaint.whole = true; // unwatched: never under-count

    const hit: i32 = @truncate(w32.SendMessageW(
        hwnd,
        w32.WM_NCHITTEST,
        0,
        hover_capture.packPoint(req.x, req.y),
    ));
    const nonclient = !req.client_only and hover_capture.isNonClient(hit);
    if (nonclient) {
        // The NC messages carry the hit code where the client ones carry the
        // MK_* flags, and their lparam is the SCREEN point.
        _ = w32.SendMessageW(
            hwnd,
            w32.WM_NCMOUSEMOVE,
            @intCast(@as(u32, @bitCast(hit))),
            hover_capture.packPoint(req.x, req.y),
        );
    } else {
        var p: w32.POINT = .{ .x = req.x, .y = req.y };
        _ = w32.ScreenToClient(hwnd, &p);
        _ = w32.SendMessageW(hwnd, w32.WM_MOUSEMOVE, 0, hover_capture.packPoint(p.x, p.y));
    }
    // T1576: the state change that must ARRIVE while the pointer is in place.
    // `Surface.setTitle` is the exact entry a terminal's OSC 0/2 title takes
    // (performAction(.set_title)), so what reaches the window is the real
    // title-change path rather than a write to the tab array; it is called
    // here, after the move and before the paint, so the frame below is the
    // one where both are true at once.
    if (retitle_surface) |s| s.setTitle(retitle_z.?);
    if (hhook) |h| _ = w32.UnhookWindowsHookEx(h);
    Repaint.active = null;
    repaint.sweep();
    // T2896: paint ONLY what the app invalidated - the update the message
    // loop would run next. This used to be `RDW_INVALIDATE` over the whole
    // window, which repainted every hover state whether or not its handler had
    // invalidated anything, so a build whose hover never invalidated still lit
    // up under test. Deliberately no RDW_ERASE either: erasing with the class
    // brush would flash a background under anything the paint does not cover.
    _ = w32.RedrawWindow(hwnd, null, null, w32.RDW_UPDATENOW | w32.RDW_ALLCHILDREN);

    surface.print(print_flags) catch |err| return surfaceError(alloc, err, req.hwnd, size);
    // T3981: the composed copy lags the commit the paint above made, so it is
    // re-read until it settles (`hover_capture.composedStep`). `Sleep` is not
    // a message pump: the posted WM_MOUSELEAVE stays queued, so the hover the
    // move set is still the window's state on every read.
    var polls: u32 = 1;
    if (req.composed) {
        const previous = alloc.dupe(u8, surface.dib) catch return error.OutOfMemory;
        defer alloc.free(previous);
        while (true) {
            w32.Sleep(hover_capture.composed_poll_ms);
            surface.print(print_flags) catch |err| return surfaceError(alloc, err, req.hwnd, size);
            polls += 1;
            const step = hover_capture.composedStep(
                hover_capture.diffBoundsMasked(before, surface.dib, size, mask) != null,
                hover_capture.diffBoundsMasked(previous, surface.dib, size, mask) == null,
                polls,
            );
            if (step != .keep_polling) break;
            @memcpy(previous, surface.dib);
        }
    }
    // T4005: a COLOUR change, boxed. Alpha is not compared (the PNG never
    // carries it), and the box lets a probe that hovered dead space say WHERE
    // the frame moved instead of only that it did.
    //
    // T2896: a flags-0 `PrintWindow` repaints the WHOLE window into its own
    // surface, so its frame shows the hover STATE everywhere, invalidated or
    // not. What the screen shows is the before-frame with only the repainted
    // region replaced - so that is what the PNG and `changed` now describe
    // (`honest`). `unpainted_rect` boxes what the full repaint showed and the
    // app never repainted: a control lit outside its own invalidate. The
    // composed path reads DWM, which already shows only what was committed,
    // and composition visuals change without any update region - so it is
    // left as captured (`honest` false).
    var rect_buf: [256]hover_capture.Rect = undefined;
    const repainted = repaint.rects(&rect_buf);
    var unpainted: ?hover_capture.Bounds = null;
    var honest = false;
    if (!req.composed) if (repainted) |rs| {
        const full = alloc.dupe(u8, surface.dib) catch return error.OutOfMemory;
        defer alloc.free(full);
        const scratch = alloc.alloc(u8, surface.dib.len) catch return error.OutOfMemory;
        defer alloc.free(scratch);
        honest = hover_capture.keepRepainted(surface.dib, before, scratch, size, rs);
        if (honest) unpainted = hover_capture.diffBounds(full, surface.dib, size);
    } else {
        honest = true; // the whole window repainted: the raw frame IS the screen
    };
    const diff = hover_capture.diffBoundsMasked(before, surface.dib, size, mask);
    const changed = diff != null;

    const png = surface.encode(alloc) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => |e| return surfaceError(alloc, e, req.hwnd, size),
    };
    defer alloc.free(png);

    ipc_capture.writeFile(req.path, png) catch |err| return ipc_capture.errorResponse(
        alloc,
        "could not write '{s}' ({s})",
        .{ req.path, @errorName(err) },
    );

    log.info("capture-hover hwnd={d} at {d},{d} hit={d} nc={} changed={} diff={?} masked_panes={d}{s} composed={} polls={d} honest={} paints={d} whole={} unpainted={?} {d}x{d} -> {s} ({d} bytes)", .{
        req.hwnd, req.x, req.y, hit, nonclient, changed, diff, panes.len, if (panes.dropped > 0) " (more panes than the mask holds: the rest compared)" else "", req.composed, polls, honest, repaint.paints, repaint.whole, unpainted, size.w, size.h, req.path, png.len,
    });

    var out: std.Io.Writer.Allocating = .init(alloc);
    errdefer out.deinit();
    var jws: std.json.Stringify = .{ .writer = &out.writer };
    write: {
        jws.beginObject() catch break :write;
        jws.objectField("success") catch break :write;
        jws.write(true) catch break :write;
        jws.objectField("data") catch break :write;
        jws.beginObject() catch break :write;
        jws.objectField("path") catch break :write;
        jws.write(req.path) catch break :write;
        jws.objectField("width") catch break :write;
        jws.write(size.w) catch break :write;
        jws.objectField("height") catch break :write;
        jws.write(size.h) catch break :write;
        jws.objectField("bytes") catch break :write;
        jws.write(png.len) catch break :write;
        jws.objectField("hit") catch break :write;
        jws.write(hit) catch break :write;
        jws.objectField("nonclient") catch break :write;
        jws.write(nonclient) catch break :write;
        jws.objectField("changed") catch break :write;
        jws.write(changed) catch break :write;
        jws.objectField("changed_rect") catch break :write;
        if (diff) |d| {
            jws.beginObject() catch break :write;
            jws.objectField("left") catch break :write;
            jws.write(d.left) catch break :write;
            jws.objectField("top") catch break :write;
            jws.write(d.top) catch break :write;
            jws.objectField("right") catch break :write;
            jws.write(d.right) catch break :write;
            jws.objectField("bottom") catch break :write;
            jws.write(d.bottom) catch break :write;
            jws.objectField("pixels") catch break :write;
            jws.write(d.pixels) catch break :write;
            jws.endObject() catch break :write;
        } else jws.write(null) catch break :write;
        // T2896: what the app itself repainted, and what the forced full
        // repaint would have shown that it did NOT (null when nothing).
        jws.objectField("honest") catch break :write;
        jws.write(honest) catch break :write;
        jws.objectField("paints") catch break :write;
        jws.write(repaint.paints) catch break :write;
        jws.objectField("repainted_whole") catch break :write;
        jws.write(repaint.whole) catch break :write;
        jws.objectField("repainted_rect") catch break :write;
        if (repaint.box()) |r| {
            jws.write(hover_capture.Rect{ .left = r.left, .top = r.top, .right = r.right, .bottom = r.bottom }) catch break :write;
        } else jws.write(null) catch break :write;
        jws.objectField("unpainted_rect") catch break :write;
        jws.write(unpainted) catch break :write;
        jws.objectField("masked_panes") catch break :write;
        jws.write(panes.len) catch break :write;
        jws.objectField("composed") catch break :write;
        jws.write(req.composed) catch break :write;
        jws.objectField("polls") catch break :write;
        jws.write(polls) catch break :write;
        jws.objectField("retitled") catch break :write;
        jws.write(retitle_surface != null) catch break :write;
        jws.objectField("left") catch break :write;
        jws.write(rect.left) catch break :write;
        jws.objectField("top") catch break :write;
        jws.write(rect.top) catch break :write;
        jws.endObject() catch break :write;
        jws.endObject() catch break :write;
        return try out.toOwnedSlice();
    }
    return error.OutOfMemory;
}

/// The visible terminal panes inside the probed window, window-relative
/// (T4005). Filled by `EnumChildWindows`; anything past `max_mask` is counted
/// in `dropped` and compared as ordinary pixels.
const PaneMask = struct {
    origin: w32.RECT,
    rects: [hover_capture.max_mask]hover_capture.Rect = undefined,
    len: usize = 0,
    dropped: usize = 0,

    fn visit(h: w32.HWND, lparam: isize) callconv(.winapi) i32 {
        const self: *PaneMask = @ptrFromInt(@as(usize, @bitCast(lparam)));
        if (w32.IsWindowVisible(h) == 0) return 1;
        var cls: [40]u16 = undefined;
        const n = w32.GetClassNameW(h, &cls, cls.len);
        if (n <= 0 or !std.mem.eql(u16, cls[0..@intCast(n)], App.TERMINAL_CLASS_NAME)) return 1;
        var r: w32.RECT = undefined;
        if (w32.GetWindowRect(h, &r) == 0) return 1;
        if (self.len == self.rects.len) {
            self.dropped += 1;
            return 1;
        }
        self.rects[self.len] = .{
            .left = r.left - self.origin.left,
            .top = r.top - self.origin.top,
            .right = r.right - self.origin.left,
            .bottom = r.bottom - self.origin.top,
        };
        self.len += 1;
        return 1;
    }
};

/// What the app ITSELF repainted in response to the move (T2896): the union of
/// every update region in the window tree, read two ways - by a
/// `WH_CALLWNDPROC` hook as each synchronous `WM_PAINT` arrives (a handler that
/// calls `UpdateWindow` has validated its region by the time the move returns),
/// and by walking the tree once the move is over (a handler that only
/// `InvalidateRect`s leaves its region pending). Window-relative, so it lines
/// up with the capture's pixels.
///
/// A `WM_NCPAINT` of the top window counts as the whole window repainted: the
/// frame has no update region to read, and over-counting only makes a fill
/// assertion pass more often - never a false red.
const Repaint = struct {
    top: w32.HWND,
    origin: w32.RECT,
    rgn: *anyopaque,
    whole: bool = false,
    paints: u32 = 0,

    /// The hook has no context argument, and the probe runs on the GUI thread
    /// alone, so the one live collector sits here for the hook's length.
    threadlocal var active: ?*Repaint = null;

    fn init(top: w32.HWND, origin: w32.RECT) ?Repaint {
        const rgn = w32.CreateRectRgn(0, 0, 0, 0) orelse return null;
        return .{ .top = top, .origin = origin, .rgn = rgn };
    }

    fn deinit(self: *Repaint) void {
        _ = w32.DeleteObject(self.rgn);
    }

    fn inTree(self: *const Repaint, h: w32.HWND) bool {
        return h == self.top or w32.IsChild(self.top, h) != 0;
    }

    /// Fold `h`'s pending update region into the union.
    fn take(self: *Repaint, h: w32.HWND) void {
        const tmp = w32.CreateRectRgn(0, 0, 0, 0) orelse {
            self.whole = true; // cannot read it: count it all, never under-count
            return;
        };
        defer _ = w32.DeleteObject(tmp);
        if (w32.GetUpdateRgn(h, tmp, 0) <= 1) return; // ERROR or NULLREGION
        var pt: w32.POINT = .{ .x = 0, .y = 0 };
        _ = w32.ClientToScreen(h, &pt);
        _ = w32.OffsetRgn(tmp, pt.x - self.origin.left, pt.y - self.origin.top);
        _ = w32.CombineRgn(self.rgn, self.rgn, tmp, w32.RGN_OR);
    }

    fn hook(code: i32, wparam: usize, lparam: isize) callconv(.winapi) isize {
        if (code >= 0) if (active) |self| {
            const cwp: *const w32.CWPSTRUCT = @ptrFromInt(@as(usize, @bitCast(lparam)));
            // An observer, not a window procedure: written as ifs rather than
            // `WM_PAINT =>` switch arms, which printclient-audit reads as a
            // class that paints itself.
            if (self.inTree(cwp.hwnd)) {
                if (cwp.message == w32.WM_PAINT) {
                    self.paints += 1;
                    self.take(cwp.hwnd);
                } else if (cwp.message == w32.WM_NCPAINT and cwp.hwnd == self.top) {
                    self.paints += 1;
                    self.whole = true;
                }
            }
        };
        return w32.CallNextHookEx(null, code, wparam, lparam);
    }

    fn visit(h: w32.HWND, lparam: isize) callconv(.winapi) i32 {
        const self: *Repaint = @ptrFromInt(@as(usize, @bitCast(lparam)));
        self.take(h);
        return 1;
    }

    /// After the move: everything still pending, top window and descendants.
    fn sweep(self: *Repaint) void {
        self.take(self.top);
        _ = w32.EnumChildWindows(self.top, &visit, @bitCast(@intFromPtr(self)));
    }

    /// The union as rects, or null for "the whole window" (an NC paint, or a
    /// region too complex for the buffer - both over-count, never under).
    fn rects(self: *const Repaint, buf: []hover_capture.Rect) ?[]hover_capture.Rect {
        if (self.whole) return null;
        var data: [4096]u8 align(@alignOf(w32.RGNDATAHEADER)) = undefined;
        const need = w32.GetRegionData(self.rgn, 0, null);
        if (need == 0 or need > data.len) return null;
        if (w32.GetRegionData(self.rgn, data.len, &data) == 0) return null;
        const hdr: *const w32.RGNDATAHEADER = @ptrCast(&data);
        const raw: [*]const w32.RECT = @ptrCast(@alignCast(&data[hdr.dwSize]));
        const n = @min(hdr.nCount, buf.len);
        if (n < hdr.nCount) return null;
        for (raw[0..n], buf[0..n]) |r, *o| o.* = .{ .left = r.left, .top = r.top, .right = r.right, .bottom = r.bottom };
        return buf[0..n];
    }

    fn box(self: *const Repaint) ?w32.RECT {
        var r: w32.RECT = undefined;
        if (w32.GetRgnBox(self.rgn, &r) <= 1) return null;
        return r;
    }
};

const CaptureError = error{ NoDc, PrintFailed, BadPixels, EncodeFailed };

/// One place that turns a capture failure into its own named refusal, so the
/// three call sites in `handle` cannot drift into describing the same error
/// differently (the T181 rule: a harness that cannot tell two failures apart
/// reports a product bug for a fixture mistake).
fn surfaceError(
    alloc: Allocator,
    err: CaptureError,
    hwnd_value: usize,
    size: hover_capture.Size,
) Allocator.Error![]u8 {
    return switch (err) {
        error.NoDc => ipc_capture.errorResponse(alloc, "could not make a capture surface for hwnd {d}", .{hwnd_value}),
        error.PrintFailed => ipc_capture.errorResponse(alloc, "PrintWindow failed for hwnd {d}", .{hwnd_value}),
        error.BadPixels => ipc_capture.errorResponse(alloc, "capture buffer did not match {d}x{d}", .{ size.w, size.h }),
        error.EncodeFailed => ipc_capture.errorResponse(alloc, "PNG encode failed for hwnd {d}", .{hwnd_value}),
    };
}

/// `PrintWindow` the window into a top-down 32-bit DIB and encode it.
///
/// ## Why this is the SYNCHRONOUS `PrintWindow`, with no flags (T845)
///
/// It used to pass `PW_RENDERFULLCONTENT`, matching what
/// `test/win32/lib/TestDesktop.ps1` called from outside — and that asks DWM for
/// a copy of the COMPOSITED surface, which is asynchronous. T835 measured what
/// that costs: three back-to-back captures of one unchanged banner overlay read
/// the same table row as ending at 1062, 1283 and 1179 px while the app's own
/// paint was byte-identical every time, and the harness moved to `-Sync` for
/// every pixel assertion because of it.
///
/// This probe inherited the same flaw in a nastier shape. The ordering
/// guarantee in this file's header is about MESSAGES, and it holds: the hover
/// is set and `WM_PAINT` does run, on this stack, before the capture. But a
/// DWM copy taken afterwards can still predate that paint, which is one way to
/// get the failure T845 was filed for: a PNG of the REST frame, reported as a
/// success, and `pane-banner.ps1` failing its two chevron-fill assertions with
/// the hovered numbers exactly equal to the un-hovered ones.
///
/// Flags of 0 makes the window repaint instead: its `WM_PAINT` runs into a
/// surface PrintWindow owns, which is copied whole into our DC before the call
/// returns. DWM is not in it at all, which also means the guarantee now covers
/// the pixels and not just the messages.
///
/// What it cannot report is a window that painted nothing: the copy overwrites
/// every pixel with PrintWindow's own blank (black), so no prefill survives to
/// be checked. This used to prefill a sentinel and refuse an untouched surface
/// as `DrewNothing`; T1287 measured that the branch could never fire (popup,
/// layered and child windows alike were sent neither `WM_PRINT` nor
/// `WM_PRINTCLIENT`) and removed it rather than keep a refusal that cannot
/// refuse. A blank frame is the caller's to catch — `TestDesktop.ps1`'s uniform
/// guard is the one that does.
///
/// Negative `biHeight` so the rows arrive in the order `png_encode` wants and
/// nothing has to flip.
const Surface = struct {
    hwnd: w32.HWND,
    win_dc: w32.HDC,
    mem_dc: w32.HDC,
    section: *anyopaque,
    old: ?*anyopaque,
    dib: []u8,
    size: hover_capture.Size,

    fn init(hwnd: w32.HWND, size: hover_capture.Size) CaptureError!Surface {
        const win_dc = w32.GetDC(hwnd) orelse return error.NoDc;
        errdefer _ = w32.ReleaseDC(hwnd, win_dc);

        var bits_ptr: ?*anyopaque = null;
        const bmi: w32.BITMAPINFO = .{ .bmiHeader = .{
            .biWidth = @intCast(size.w),
            .biHeight = -@as(i32, @intCast(size.h)),
            .biBitCount = 32,
        } };
        const section = w32.CreateDIBSection(
            win_dc,
            &bmi,
            w32.DIB_RGB_COLORS,
            &bits_ptr,
            null,
            0,
        ) orelse return error.NoDc;
        errdefer _ = w32.DeleteObject(section);
        const bits: [*]u8 = @ptrCast(bits_ptr orelse return error.NoDc);

        const mem_dc = w32.CreateCompatibleDC(win_dc) orelse return error.NoDc;
        errdefer _ = w32.DeleteDC(mem_dc);

        return .{
            .hwnd = hwnd,
            .win_dc = win_dc,
            .mem_dc = mem_dc,
            .section = section,
            .old = w32.SelectObject(mem_dc, section),
            .dib = bits[0..hover_capture.dibLen(size)],
            .size = size,
        };
    }

    fn deinit(self: *Surface) void {
        _ = w32.SelectObject(self.mem_dc, self.old);
        _ = w32.DeleteDC(self.mem_dc);
        _ = w32.DeleteObject(self.section);
        _ = w32.ReleaseDC(self.hwnd, self.win_dc);
    }

    /// Take one frame. Reusable, so the probe can photograph the window before
    /// AND after the move without building a second surface.
    fn print(self: *Surface, flags: u32) CaptureError!void {
        if (w32.PrintWindow(self.hwnd, self.mem_dc, flags) == 0) return error.PrintFailed;

        // GDI batches; the DIB bits are not guaranteed written until the batch
        // is flushed, and reading them straight after the call is exactly the
        // case `GdiFlush` exists for.
        _ = w32.GdiFlush();
    }

    fn encode(self: *const Surface, alloc: Allocator) (Allocator.Error || CaptureError)![]u8 {
        const rgb = hover_capture.allocRgb(alloc, self.dib, self.size) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.BadPixels => return error.BadPixels,
        };
        defer alloc.free(rgb);

        return png_encode.encode(alloc, .{
            .data = rgb,
            .width = self.size.w,
            .height = self.size.h,
            .channels = .rgb,
        }) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return error.EncodeFailed,
        };
    }
};
