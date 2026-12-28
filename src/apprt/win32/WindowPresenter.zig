//! The window presenter (T2610 step 3b, T2614): one GL child per top-level
//! window that every terminal pane of that window reaches the screen through.
//!
//! Why one: a top-level that has had two plain WGL children swap into it
//! leaks a window's worth of video memory on every hide/show and
//! minimize/restore (T2599). Where it sits and why is
//! `docs/design/win32-window-presenter.md`; the parts with no HWND or GL in
//! them (the knob, the slot handoff, the compose plan, the z-order rule) are
//! `renderer/gl_window_presenter.zig`.
//!
//! Shape:
//!
//! - The HWND is created on the UI thread, like the panes, because
//!   `HTTRANSPARENT` only hands a hit to the window beneath on the SAME
//!   thread. It sits directly above the topmost terminal pane and below every
//!   other child, with `WS_CLIPSIBLINGS`, so chrome above it clips it for
//!   free. Its window region is the union of the terminal pane rectangles, so
//!   the parent keeps painting the dividers and gutters between them.
//! - NOT `WS_EX_TRANSPARENT`, against the design note's first draft: that
//!   style takes a window out of its lower siblings' clipping, so the panes
//!   under it would keep a visible region and keep painting into the
//!   presenter's pixels. Without it the panes are fully covered and get no
//!   `WM_PAINT` at all, which is the property the note relies on. No harness
//!   hit-tests with `ChildWindowFromPointEx`, which is all the style bought.
//! - The GL context and the compose loop live on the presenter's own thread.
//!   It wakes on an event: a layout pass that moved the panes, a `WM_PAINT`
//!   the presenter got, and (from step 3c) a renderer that published a frame.
//!
//! - From step 3c (T2615) each terminal pane's renderer stops swapping: its
//!   context is current on a hidden helper window (`createHelper`), shares
//!   this one's group, blits each frame into one of two slot textures and
//!   publishes it through the pane's `PaneLink`. The compose blits the newest
//!   frame of every visible pane into its rectangle and swaps once. The knob
//!   is off by default.
//! - A lost device (T2616) is lost for the whole share group: the presenter
//!   rebuilds its context first and bumps `generation`, and each renderer
//!   rebuilds into the new group when its link reads stale (`rebuild`,
//!   `PaneLink.rejoin`).
const WindowPresenter = @This();

const std = @import("std");
const thread_stack = @import("../../os/thread_stack.zig");
const builtin = @import("builtin");
const w32 = @import("win32.zig");
const gl_loader = @import("../../renderer/gl_loader.zig");
const gl_robust = @import("../../renderer/gl_robust.zig");
const core = @import("../../renderer/gl_window_presenter.zig");
const Surface = @import("Surface.zig");
const Window = @import("Window.zig");
const App = @import("App.zig");
const FrameClock = @import("FrameClock.zig");
const frame_clock = @import("frame_clock.zig");

const log = std.log.scoped(.win32_window_presenter);

pub const CLASS_NAME = std.unicode.utf8ToUtf16LeStringLiteral("GhozttyPresenter");

/// Terminal panes one presenter composes. A window with more panes than this
/// composes the first `MAX_PANES` and logs it once; the rest show background.
pub const MAX_PANES = 64;

hwnd: w32.HWND,
parent: w32.HWND,
/// Its workspace is parked (T4641): the presenter stays a hidden child of the
/// shared window, beside the workspace on show, and `sync` walks nothing - the
/// visible terminals in that window are the other workspace's, never this
/// presenter's to compose.
parked: bool = false,
/// Auto-reset: one wake per batch of reasons, however many arrived.
wake: w32.HANDLE,
/// Manual-reset: the thread has finished creating its context (or failed).
ready: w32.HANDLE,
/// The share handshake (`createSharedContext`). Auto-reset both: the thread
/// sets `share_paused` once its context is current nowhere, and waits on
/// `share_done` before making it current again.
share_req: std.atomic.Value(bool) = .init(false),
share_paused: w32.HANDLE,
share_done: w32.HANDLE,
thread: ?std.Thread = null,
stop: std.atomic.Value(bool) = .init(false),

/// The context, once the thread has made it. Pane renderers join its share
/// group from step 3c. Null when creation failed: the caller then keeps the
/// per-pane path. Written by the presenter thread only; read elsewhere only
/// while that thread is parked in the share handshake, or once at `create`.
context: ?gl_robust.Created = null,
/// Serializes `createSharedContext`: a pane being created on the UI thread
/// and a renderer rebuilding after a lost device can both ask at once, and
/// the handshake's events carry one request at a time.
share_lock: std.Thread.Mutex = .{},

/// The share group's generation (T2616). A lost device is lost for the whole
/// group, so the presenter rebuilds its own context first and bumps this; a
/// renderer whose link carries an older one rebuilds against the new context
/// (`PaneLink.stale`). Starts at 1, so 0 can mean "no report".
generation: std.atomic.Value(u32) = .init(1),
/// The generation a pane last reported lost (`PaneLink.reportLost`), or 0.
/// The presenter rebuilds only for a report on its CURRENT generation, so a
/// real reset seen by every pane at once costs one rebuild, not one per pane.
lost_gen: std.atomic.Value(u32) = .init(0),

/// What the thread composes, written by the UI thread's layout pass. Also
/// guards `links`, and the compose holds it throughout, so once `unlink`
/// returns the presenter never touches that pane's textures again.
mutex: std.Thread.Mutex = .{},
panes: [MAX_PANES]core.Rect = undefined,
pane_hwnds: [MAX_PANES]w32.HWND = undefined,
pane_len: usize = 0,
/// One per terminal pane whose renderer hands frames over (T2615).
links: std.ArrayListUnmanaged(*PaneLink) = .empty,
alloc: std.mem.Allocator,
client_w: u32 = 0,
client_h: u32 = 0,
bg: [4]f32,

/// Composes done, for the log and the acceptance oracle.
composes: std.atomic.Value(u64) = .init(0),
/// What the last debug self-check reported, so it logs on a change only.
last_check: [5]usize = .{ std.math.maxInt(usize), 0, 0, 0, 0 },
overflow_logged: bool = false,
/// Presenter thread only: the generation whose first compose that blitted a
/// pane frame has been logged (the acceptance oracle's line), or 0.
frame_logged_gen: u32 = 0,
/// Debug builds: `probeCenters` is on (`GHOZTTY_PRESENTER_PROBE`), and what it
/// last logged.
probe: bool = false,
/// Debug builds, `GHOZTTY_PRESENTER_UNCOMPOSED=last` (T2622): every layout
/// pass leaves the most recently linked pane out of the compose although its
/// window is shown and its renderer keeps drawing, so the acceptance harness
/// can drive a pane the presenter is not composing on demand. A hidden tab
/// cannot stand in: its renderer is told it is hidden and stops drawing.
uncompose_last: bool = false,
probe_last: [4]u32 = .{ 0, 0, 0, 0 },
probe_len: usize = std.math.maxInt(usize),

var class_atom: u16 = 0;

fn registerClass(hinstance: w32.HINSTANCE) bool {
    if (class_atom != 0) return true;
    const wc = w32.WNDCLASSEXW{
        .cbSize = @sizeOf(w32.WNDCLASSEXW),
        // A DC for life, which the thread's context is made current on.
        .style = w32.CS_OWNDC,
        .lpfnWndProc = &wndProc,
        .cbClsExtra = 0,
        .cbWndExtra = 0,
        .hInstance = hinstance,
        .hIcon = null,
        .hCursor = null,
        .hbrBackground = null,
        .lpszMenuName = null,
        .lpszClassName = CLASS_NAME,
        .hIconSm = null,
    };
    class_atom = w32.RegisterClassExW(&wc);
    return class_atom != 0;
}

/// Create the presenter for top-level `parent` and wait (bounded) for its
/// thread to make the context. UI thread only. Null when any part of it
/// fails; the window then presents per pane, as before.
pub fn create(
    alloc: std.mem.Allocator,
    hinstance: w32.HINSTANCE,
    parent: w32.HWND,
    bg: [4]f32,
) ?*WindowPresenter {
    if (comptime builtin.os.tag != .windows) return null;
    if (!registerClass(hinstance)) {
        log.warn("window presenter: class registration failed", .{});
        return null;
    }
    var client: w32.RECT = undefined;
    if (w32.GetClientRect(parent, &client) == 0) return null;

    const hwnd = w32.CreateWindowExW(
        0,
        CLASS_NAME,
        std.unicode.utf8ToUtf16LeStringLiteral(""),
        w32.WS_CHILD | w32.WS_CLIPSIBLINGS | w32.WS_VISIBLE_STYLE,
        0,
        0,
        @max(client.right - client.left, 1),
        @max(client.bottom - client.top, 1),
        parent,
        null,
        hinstance,
        null,
    ) orelse {
        log.warn("window presenter: CreateWindowExW failed", .{});
        return null;
    };
    // An empty region until the first layout pass names the panes, so the
    // presenter never covers anything it has not composed.
    if (w32.CreateRectRgn(0, 0, 0, 0)) |rgn| _ = w32.SetWindowRgn(hwnd, rgn, 0);

    const wake = w32.CreateEventW(null, 0, 0, null) orelse {
        _ = w32.DestroyWindow(hwnd);
        return null;
    };
    const ready = w32.CreateEventW(null, 1, 0, null) orelse {
        _ = w32.CloseHandle(wake);
        _ = w32.DestroyWindow(hwnd);
        return null;
    };
    const share_paused = w32.CreateEventW(null, 0, 0, null) orelse {
        _ = w32.CloseHandle(ready);
        _ = w32.CloseHandle(wake);
        _ = w32.DestroyWindow(hwnd);
        return null;
    };
    const share_done = w32.CreateEventW(null, 0, 0, null) orelse {
        _ = w32.CloseHandle(share_paused);
        _ = w32.CloseHandle(ready);
        _ = w32.CloseHandle(wake);
        _ = w32.DestroyWindow(hwnd);
        return null;
    };

    const self = alloc.create(WindowPresenter) catch {
        _ = w32.CloseHandle(share_done);
        _ = w32.CloseHandle(share_paused);
        _ = w32.CloseHandle(ready);
        _ = w32.CloseHandle(wake);
        _ = w32.DestroyWindow(hwnd);
        return null;
    };
    self.* = .{
        .hwnd = hwnd,
        .parent = parent,
        .wake = wake,
        .ready = ready,
        .share_paused = share_paused,
        .share_done = share_done,
        .bg = bg,
        .alloc = alloc,
    };
    if (comptime builtin.mode == .Debug) {
        self.probe = probeEnabled();
        self.uncompose_last = uncomposeLastEnabled();
    }
    _ = w32.SetWindowLongPtrW(hwnd, w32.GWLP_USERDATA, @bitCast(@intFromPtr(self)));

    self.thread = std.Thread.spawn(thread_stack.config, threadMain, .{self}) catch |err| {
        log.warn("window presenter: thread spawn failed: {}", .{err});
        self.destroyHandles(alloc);
        return null;
    };
    // The pane that asked for the presenter is about to make its own
    // context, and from step 3c that context joins this one's group, so the
    // group has to exist first. Bounded: a driver that hangs here must not
    // hang the UI.
    _ = w32.WaitForSingleObject(ready, 5000);
    if (self.context == null) {
        log.warn("window presenter: no GL context; the window presents per pane", .{});
        self.destroy(alloc);
        return null;
    }
    log.info("window presenter created hwnd=0x{x} robust={}", .{ @intFromPtr(hwnd), self.context.?.robust });
    return self;
}

/// Stop the thread, then take the window down. UI thread only, and before
/// the parent's children are destroyed (the parent's `WM_DESTROY`): the
/// thread's context is current on this window's DC until it exits.
pub fn destroy(self: *WindowPresenter, alloc: std.mem.Allocator) void {
    self.stop.store(true, .release);
    _ = w32.SetEvent(self.wake);
    if (self.thread) |t| t.join();
    self.thread = null;
    self.detachLinks();
    self.destroyHandles(alloc);
}

/// The window goes before its panes' renderers stop (`Window` destroys the
/// presenter first), so every link forgets this presenter and every renderer
/// waiting on one is woken: from here its frames go nowhere, which is right
/// for a window that is being destroyed.
fn detachLinks(self: *WindowPresenter) void {
    self.mutex.lock();
    var links = self.links;
    self.links = .empty;
    self.mutex.unlock();
    for (links.items) |l| {
        // `unlink` holds the link's lock across its use of this presenter,
        // so taking it here is what makes freeing the presenter safe.
        l.mutex.lock();
        l.presenter = null;
        l.mutex.unlock();
        _ = w32.SetEvent(l.signal);
    }
    links.deinit(self.alloc);
}

// -------------------------------------------------------------------------
// Pane links (T2615): one per terminal pane renderer on this path.
// -------------------------------------------------------------------------

/// The handoff between one pane's renderer and its window's presenter. Made
/// by the surface on the UI thread (`link`), used by the renderer thread,
/// forgotten by the renderer thread as it exits (`unlink`) and freed by the
/// surface after that (`freeLink`).
pub const PaneLink = struct {
    hwnd: w32.HWND,
    /// The pane, for `kickRenderer` after a rebuild (T2616). Outlives the
    /// link: the surface frees the link in its own teardown.
    surface: *Surface,
    /// The renderer is running and has published (set at its first publish,
    /// cleared by `unlink`), so `surface.kickRenderer` is safe to call.
    armed: std.atomic.Value(bool) = .init(false),
    /// The presenter generation this link's context and textures belong to.
    /// Written under the presenter's lock (`rejoin`), so a compose never
    /// reads a texture name from a group the presenter has left.
    gen: u32,
    /// Whether the last layout pass put this pane in the compose (T2622).
    /// False for a pane hidden behind a tab, folded in a stack, or past
    /// `MAX_PANES`: nothing will take its frames, so its renderer draws over
    /// its untaken one (`SlotPair.reclaim`) instead of waiting for a take that
    /// never comes, and asks for no compose. Starts true, the pre-T2622
    /// behavior, until the first `sync` after the link is made says otherwise.
    /// `sync` stores it BEFORE it requests the compose, so a renderer that read
    /// false and skipped its own request has published before that compose,
    /// which then takes the frame.
    composed: std.atomic.Value(bool) = .init(true),
    /// T3092: the renderer's hidden release asked to give up a spare slot
    /// while this pane was still composed - the release runs as the pane is
    /// hidden, usually before the layout pass syncs the presenter. `sync`
    /// wakes the renderer once it marks the pane uncomposed, and the woken
    /// hidden renderer asks again (`OpenGL.hiddenWake`).
    drop_owed: std.atomic.Value(bool) = .init(false),
    slots: core.SlotPair = .{},
    /// The two slot textures, names in the window's share group. The renderer
    /// creates and sizes them; the presenter only samples the one it took.
    /// A slot's name is written before the slot is published, and the
    /// SlotPair's lock orders that write before the presenter's read.
    tex: [2]u32 = .{ 0, 0 },
    /// Guards `presenter`. Taken BEFORE the presenter's lock (`unlink`),
    /// never while holding it.
    mutex: std.Thread.Mutex = .{},
    presenter: ?*WindowPresenter,
    /// Guards `release`. A leaf: the compose takes it under the presenter's
    /// lock, and nothing is taken while holding it.
    rel_mutex: std.Thread.Mutex = .{},
    /// Fences the presenter set behind the composes that read a slot it has
    /// since let go of. The renderer waits on one before drawing into that
    /// slot again, and deletes it.
    release: [2]usize = .{ 0, 0 },
    /// Auto-reset: set when the presenter has taken a frame (so `acquire`
    /// can succeed) or has gone.
    signal: w32.HANDLE,

    /// The renderer published a frame: ask for a compose. False when the
    /// presenter is gone.
    pub fn notify(self: *PaneLink) bool {
        self.mutex.lock();
        defer self.mutex.unlock();
        const p = self.presenter orelse return false;
        p.requestCompose();
        return true;
    }

    pub fn attached(self: *PaneLink) bool {
        self.mutex.lock();
        defer self.mutex.unlock();
        return self.presenter != null;
    }

    /// Whether this link hands its frames to `p` (T3195: the `workspaces`
    /// seam asks whether a workspace's panes still reach its presenter).
    pub fn attachedTo(self: *PaneLink, p: *const WindowPresenter) bool {
        self.mutex.lock();
        defer self.mutex.unlock();
        return self.presenter == p;
    }

    /// The presenter has rebuilt its context since this link's was made
    /// (T2616): the renderer's context and slot textures are in a group the
    /// presenter has left, so it must rebuild too. False once detached.
    pub fn stale(self: *PaneLink) bool {
        self.mutex.lock();
        defer self.mutex.unlock();
        const p = self.presenter orelse return false;
        return p.generation.load(.acquire) != self.gen;
    }

    /// The renderer saw its device go: the whole group's is gone, so ask the
    /// presenter to rebuild first.
    pub fn reportLost(self: *PaneLink) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        const p = self.presenter orelse return;
        _ = p.lost_gen.fetchMax(self.gen, .acq_rel);
        p.requestCompose();
    }

    /// Whether a renderer that lost its context at generation `lost_at` may
    /// rebuild now: the presenter has a newer context to share with, or is
    /// gone (the window is going; any context will do).
    pub fn presenterPast(self: *PaneLink, lost_at: u32) bool {
        self.mutex.lock();
        defer self.mutex.unlock();
        const p = self.presenter orelse return true;
        return p.generation.load(.acquire) > lost_at;
    }

    /// A rebuilding renderer's new context, in the presenter's current group,
    /// and that group's generation. Null when detached or refused.
    pub fn sharedContext(self: *PaneLink, hdc: w32.HDC) ?Shared {
        self.mutex.lock();
        defer self.mutex.unlock();
        const p = self.presenter orelse return null;
        return p.createSharedContext(hdc);
    }

    /// Renderer thread, after its rebuild: every slot, fence and texture name
    /// the link carried belongs to the old group, so drop them (never
    /// delete: the names may already belong to the new group's objects) and
    /// join generation `gen`. Under the presenter's lock, so a compose sees
    /// either the old link (and skips it as stale) or the clean new one.
    pub fn rejoin(self: *PaneLink, gen: u32) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        const p = self.presenter;
        if (p) |pr| pr.mutex.lock();
        defer if (p) |pr| pr.mutex.unlock();
        self.rel_mutex.lock();
        self.release = .{ 0, 0 };
        self.rel_mutex.unlock();
        self.slots.reset();
        self.tex = .{ 0, 0 };
        self.gen = gen;
    }

    /// Hand the renderer the release fence for `slot`, if the presenter set
    /// one. The renderer owns it from here.
    pub fn takeRelease(self: *PaneLink, slot: u1) usize {
        self.rel_mutex.lock();
        defer self.rel_mutex.unlock();
        const f = self.release[slot];
        self.release[slot] = 0;
        return f;
    }

    /// Every fence and texture name the link still carries, for the
    /// renderer to delete as it exits, with its context current.
    pub const Leftovers = struct { fences: [4]usize, tex: [2]u32 };

    /// Renderer thread, after a hidden release (T3092): give up the slot a
    /// reveal would not show (`SlotPair.dropSpare`), with its texture name and
    /// both fences that named it, for the renderer to delete. Null, and
    /// nothing touched, while the presenter composes this pane (a minimized
    /// window's panes stay in its layout) or once it is gone. Under the
    /// presenter's lock, which `sync` stores `composed` under and `compose`
    /// holds throughout, so no compose is reading a slot this frees, and a
    /// reveal's compose sees the link after it.
    pub fn dropSpareSlots(self: *PaneLink) ?Leftovers {
        self.mutex.lock();
        defer self.mutex.unlock();
        const p = self.presenter orelse return null;
        p.mutex.lock();
        defer p.mutex.unlock();
        if (self.composed.load(.seq_cst)) {
            self.drop_owed.store(true, .release);
            return null;
        }
        self.drop_owed.store(false, .release);
        const d = self.slots.dropSpare();
        var out: Leftovers = .{ .fences = .{ 0, 0, d.fences[0], d.fences[1] }, .tex = .{ 0, 0 } };
        self.rel_mutex.lock();
        defer self.rel_mutex.unlock();
        for (0..2) |i| {
            if (!d.slots[i]) continue;
            out.fences[i] = self.release[i];
            self.release[i] = 0;
            out.tex[i] = self.tex[i];
            self.tex[i] = 0;
        }
        return out;
    }

    /// Renderer thread, as it exits: stop the presenter from composing this
    /// pane, and hand back what is left to delete. Once this returns the
    /// presenter never touches the link's textures again: the compose holds
    /// the presenter's lock throughout, and this takes it to drop the link.
    pub fn unlink(self: *PaneLink) Leftovers {
        self.mutex.lock();
        if (self.presenter) |p| {
            p.mutex.lock();
            for (p.links.items, 0..) |l, i| if (l == self) {
                _ = p.links.swapRemove(i);
                break;
            };
            // A rebuild kicks renderers under this lock: none after this.
            self.armed.store(false, .release);
            p.mutex.unlock();
            p.requestCompose();
        }
        self.presenter = null;
        self.mutex.unlock();
        self.rel_mutex.lock();
        var out: Leftovers = .{ .fences = .{ self.release[0], self.release[1], 0, 0 }, .tex = self.tex };
        self.release = .{ 0, 0 };
        self.rel_mutex.unlock();
        for (self.slots.frames, 0..) |f, i| {
            if (f) |fr| out.fences[2 + i] = fr.fence;
        }
        self.slots.reset();
        self.tex = .{ 0, 0 };
        return out;
    }
};

/// Make the link for terminal pane `hwnd`, whose context was made in
/// generation `gen` (`createSharedContext`). UI thread, at surface creation.
pub fn link(self: *WindowPresenter, hwnd: w32.HWND, surface: *Surface, gen: u32) ?*PaneLink {
    const signal = w32.CreateEventW(null, 0, 0, null) orelse return null;
    const l = self.alloc.create(PaneLink) catch {
        _ = w32.CloseHandle(signal);
        return null;
    };
    l.* = .{ .hwnd = hwnd, .surface = surface, .gen = gen, .presenter = self, .signal = signal };
    self.mutex.lock();
    defer self.mutex.unlock();
    self.links.append(self.alloc, l) catch {
        self.alloc.destroy(l);
        _ = w32.CloseHandle(signal);
        return null;
    };
    return l;
}

/// Free a link whose renderer has stopped (or never started). Unlinks it
/// first in case `unlink` never ran; the link's GL names are the renderer's
/// to delete, so anything still named here lives only as long as the share
/// group does.
pub fn freeLink(alloc: std.mem.Allocator, l: *PaneLink) void {
    _ = l.unlink();
    _ = w32.CloseHandle(l.signal);
    alloc.destroy(l);
}

/// A never-shown popup for a pane renderer's context to be current on, so
/// the pane window itself has no pixel format and no surface of its own
/// (the design note's `pres-helper` shape). The caller sets the pane pixel
/// format on its DC.
pub fn createHelper(hinstance: w32.HINSTANCE) ?w32.HWND {
    if (!registerClass(hinstance)) return null;
    return w32.CreateWindowExW(
        w32.WS_EX_TOOLWINDOW | w32.WS_EX_NOACTIVATE,
        CLASS_NAME,
        std.unicode.utf8ToUtf16LeStringLiteral(""),
        w32.WS_POPUP,
        0,
        0,
        1,
        1,
        null,
        null,
        hinstance,
        null,
    );
}

fn destroyHandles(self: *WindowPresenter, alloc: std.mem.Allocator) void {
    _ = w32.SetWindowLongPtrW(self.hwnd, w32.GWLP_USERDATA, 0);
    _ = w32.DestroyWindow(self.hwnd);
    _ = w32.CloseHandle(self.share_done);
    _ = w32.CloseHandle(self.share_paused);
    _ = w32.CloseHandle(self.ready);
    _ = w32.CloseHandle(self.wake);
    alloc.destroy(self);
}

/// Make a pane renderer's context on `hdc` in this presenter's share group
/// (T2615). UI thread, at surface creation.
///
/// The driver refuses to share with a context that is current on another
/// thread, and the presenter's is current on its own thread for life, so the
/// thread lets go of it for the moment the new context is made: it is asked
/// to (`share_req`), says it has (`share_paused`), and takes it back when
/// told (`share_done`). The T2599 spike never hit this because its presenter
/// context was current only while it presented. Bounded both ways: a thread
/// busy past the wait is answered with null, and the pane presents itself.
///
/// Any thread: the UI thread at surface creation, and a renderer thread
/// rebuilding after a lost device (T2616), which is why it is serialized.
pub fn createSharedContext(self: *WindowPresenter, hdc: w32.HDC) ?Shared {
    self.share_lock.lock();
    defer self.share_lock.unlock();
    // A previous request that timed out may have left either event set; a
    // stale `share_paused` would answer this one while the context is still
    // current over there.
    _ = w32.ResetEvent(self.share_paused);
    _ = w32.ResetEvent(self.share_done);
    self.share_req.store(true, .release);
    _ = w32.SetEvent(self.wake);
    const paused = w32.WaitForSingleObject(self.share_paused, 2000) == w32.WAIT_OBJECT_0;
    // Parked in the handshake, the thread cannot be rebuilding: its context
    // and generation hold still until `share_done`.
    var out: ?Shared = null;
    var err: u32 = 0;
    var no_context = false;
    if (paused) {
        if (self.context) |share| {
            if (gl_robust.createSharedContext(@ptrCast(hdc), share)) |c| {
                out = .{ .created = c, .gen = self.generation.load(.acquire) };
            } else err = w32.GetLastError();
        } else no_context = true;
    }
    // Set even on a timeout: a thread that pauses late finds it already set
    // and takes its context straight back.
    _ = w32.SetEvent(self.share_done);
    if (!paused) log.warn("window presenter: its thread did not release its context in time", .{});
    if (no_context) log.warn("window presenter: it has no context to share right now (rebuilding)", .{});
    if (paused and out == null and !no_context) log.warn("window presenter: wglCreateContextAttribsARB refused to share (error {d})", .{err});
    return out;
}

/// A context made in the presenter's share group, and the generation of
/// that group.
pub const Shared = struct { created: gl_robust.Created, gen: u32 };

/// Move the presenter to another top-level (T3195, single-window mode): it
/// belongs to the WORKSPACE, whose panes share its group, not to the shared
/// HWND. A surrendering workspace takes it under the park host with its
/// panes; the adopter brings it into the shared window. Its context and its
/// links are untouched - nothing rebuilds - and the next `sync` re-places it
/// against the new parent. UI thread only (`parent` is read by `sync`).
pub fn reparent(self: *WindowPresenter, parent: w32.HWND) void {
    if (self.parent == parent) return;
    if (w32.SetParent(self.hwnd, parent) == null) {
        log.warn("window presenter: re-parent failed", .{});
        return;
    }
    self.parent = parent;
    self.sync();
}

/// Its workspace parks without leaving the shared window (T4641): hidden in
/// place, with nothing to compose. Before, it was re-parented to the park
/// host and back on every switch, each move with a full `sync` (11-15 ms of a
/// hand-off).
pub fn park(self: *WindowPresenter) void {
    if (self.parked) return;
    self.parked = true;
    _ = w32.ShowWindow(self.hwnd, w32.SW_HIDE);
    // What `sync` would leave with no pane to compose, without its move,
    // region and Debug self-check: hidden, none of that is seen, and the
    // layout pass on show sets all three again.
    self.mutex.lock();
    self.pane_len = 0;
    for (self.links.items) |l| {
        l.composed.store(false, .seq_cst);
        if (l.drop_owed.load(.acquire) and l.armed.load(.acquire)) l.surface.wakeRenderer();
    }
    self.mutex.unlock();
    self.requestCompose();
}

/// Its workspace is on show in `parent` again (T4641). Re-parented only when
/// it was somewhere else (born parked under the park host, or evacuated
/// there); the layout pass that follows places and composes it.
pub fn unpark(self: *WindowPresenter, parent: w32.HWND) void {
    if (self.parent != parent) {
        if (w32.SetParent(self.hwnd, parent) == null) {
            log.warn("window presenter: re-parent failed", .{});
        } else self.parent = parent;
    }
    if (!self.parked) return;
    self.parked = false;
    _ = w32.ShowWindow(self.hwnd, w32.SW_SHOWNA);
}

/// Ask the thread for a compose.
pub fn requestCompose(self: *WindowPresenter) void {
    _ = w32.SetEvent(self.wake);
}

/// Follow a layout pass. UI thread only: walk the parent's children, put the
/// presenter directly above the topmost terminal pane (`presenterZFix`),
/// size it to the parent's client, set its region to the union of the
/// visible terminal panes, hand the thread their rectangles and ask it to
/// compose. Cheap enough for every pass: one walk of the children and one
/// region.
pub fn sync(self: *WindowPresenter) void {
    var client: w32.RECT = undefined;
    if (w32.GetClientRect(self.parent, &client) == 0) return;
    const cw = @max(client.right - client.left, 1);
    const ch = @max(client.bottom - client.top, 1);

    var walk: [MAX_PANES * 2]core.ZChild = undefined;
    var walk_hwnd: [MAX_PANES * 2]w32.HWND = undefined;
    var walk_len: usize = 0;
    var rects: [MAX_PANES]core.Rect = undefined;
    var pane_hwnds: [MAX_PANES]w32.HWND = undefined;
    var n: usize = 0;
    var overflow = false;

    // The debug hook's pane (`uncompose_last`), if any.
    const skip: ?w32.HWND = skip: {
        if (comptime builtin.mode != .Debug) break :skip null;
        if (!self.uncompose_last) break :skip null;
        self.mutex.lock();
        defer self.mutex.unlock();
        if (self.links.items.len < 2) break :skip null;
        break :skip self.links.items[self.links.items.len - 1].hwnd;
    };

    // Owned by the window once `SetWindowRgn` takes it, below.
    const rgn = w32.CreateRectRgn(0, 0, 0, 0);

    // Parked (T4641): its parent's children are the workspace on show's.
    var child = if (self.parked) null else w32.GetWindow(self.parent, w32.GW_CHILD);
    while (child) |c| : (child = w32.GetWindow(c, w32.GW_HWNDNEXT)) {
        const kind: core.ZChild = if (c == self.hwnd) .presenter else if (isTerminal(c)) .terminal else .other;
        if (walk_len < walk.len) {
            walk[walk_len] = kind;
            walk_hwnd[walk_len] = c;
            walk_len += 1;
        }
        if (kind != .terminal or w32.IsWindowVisible(c) == 0) continue;
        if (skip != null and skip.? == c) continue;
        var wr: w32.RECT = undefined;
        if (w32.GetWindowRect(c, &wr) == 0) continue;
        var pts = [2]w32.POINT{ .{ .x = wr.left, .y = wr.top }, .{ .x = wr.right, .y = wr.bottom } };
        _ = w32.MapWindowPoints(null, self.parent, &pts, 2);
        if (n == MAX_PANES) {
            overflow = true;
            continue;
        }
        rects[n] = .{ .left = pts[0].x, .top = pts[0].y, .right = pts[1].x, .bottom = pts[1].y };
        pane_hwnds[n] = c;
        if (rgn) |dst| if (w32.CreateRectRgn(pts[0].x, pts[0].y, pts[1].x, pts[1].y)) |one| {
            _ = w32.CombineRgn(dst, dst, one, w32.RGN_OR);
            _ = w32.DeleteObject(one);
        };
        n += 1;
    }
    if (overflow and !self.overflow_logged) {
        self.overflow_logged = true;
        log.warn("window presenter: more than {d} terminal panes; the rest show background", .{MAX_PANES});
    }

    var insert: ?w32.HWND = null; // HWND_TOP
    var zorder = true;
    switch (core.presenterZFix(walk[0..walk_len])) {
        .keep => zorder = false,
        .top => {},
        .after => |i| insert = walk_hwnd[i],
    }
    // A parked presenter is hidden and keeps its place in the z-order.
    if (self.parked) zorder = false;
    const flags: u32 = w32.SWP_NOACTIVATE | w32.SWP_NOOWNERZORDER | w32.SWP_NOREDRAW |
        (if (zorder) 0 else w32.SWP_NOZORDER);
    _ = w32.SetWindowPos(self.hwnd, insert, 0, 0, cw, ch, flags);
    // bRedraw FALSE: the compose below repaints it, and a redraw here would
    // be a GDI erase of a GL window.
    if (rgn) |r| {
        if (w32.SetWindowRgn(self.hwnd, r, 0) == 0) _ = w32.DeleteObject(r);
    }

    self.mutex.lock();
    // T2621: a pane this pass moved or resized has nothing shown at its new
    // rectangle until the next compose reports it, so a frame composed into
    // the OLD one cannot answer the layout pass's wait. Under the lock that
    // `compose` holds throughout, so every compose after this sees the new
    // rectangles and every one before it has already reported.
    var prev_ids: [MAX_PANES]usize = undefined;
    for (self.pane_hwnds[0..self.pane_len], 0..) |h, i| prev_ids[i] = @intFromPtr(h);
    for (rects[0..n], pane_hwnds[0..n]) |r, h| {
        if (!core.geometryChanged(prev_ids[0..self.pane_len], self.panes[0..self.pane_len], @intFromPtr(h), r)) continue;
        const l = self.findLink(h) orelse continue;
        // Zero: no size, so `resize_paint.presentIsStale` reads any awaited
        // size as still to come.
        l.surface.presented_size.store(0, .release);
    }
    @memcpy(self.panes[0..n], rects[0..n]);
    @memcpy(self.pane_hwnds[0..n], pane_hwnds[0..n]);
    self.pane_len = n;
    self.client_w = @intCast(cw);
    self.client_h = @intCast(ch);
    // T2622: which renderers' frames this compose and the next will take.
    // Before the request below (the ordering `PaneLink.composed` relies on).
    for (self.links.items) |l| {
        const in = for (pane_hwnds[0..n]) |h| {
            if (h == l.hwnd) break true;
        } else false;
        l.composed.store(in, .seq_cst);
        // T3092: a hidden release that found this pane still composed is
        // owed its spare slot now. Under this lock, like a rebuild's kick,
        // so the pane cannot unlink (and its surface go) under the wake.
        if (in) {
            l.drop_owed.store(false, .release);
        } else if (l.drop_owed.load(.acquire) and l.armed.load(.acquire)) {
            l.surface.wakeRenderer();
        }
    }
    self.mutex.unlock();
    self.requestCompose();

    if (comptime builtin.mode == .Debug) self.selfCheck(rects[0..n], pane_hwnds[0..n]);
}

/// Debug-build oracle for `test\win32\window-presenter.ps1`: where does a
/// hit at each pane's center land, and is each pane fully covered (an empty
/// visible region, so it never paints)? Asked here, on the UI thread, because
/// `HTTRANSPARENT` is honored for windows of the calling thread only, so the
/// question cannot be asked from another process. A hit is counted as
/// reaching the PANE, the PRESENTER (the defect: it took the input), or
/// another top-level that overlaps this one at that point (no verdict either
/// way). Logs on a change only.
fn selfCheck(self: *WindowPresenter, rects: []const core.Rect, hwnds: []const w32.HWND) void {
    var through: usize = 0;
    var on_presenter: usize = 0;
    var occluded: usize = 0;
    var covered: usize = 0;
    for (rects, hwnds) |r, h| {
        var pt = [1]w32.POINT{.{ .x = @divTrunc(r.left + r.right, 2), .y = @divTrunc(r.top + r.bottom, 2) }};
        _ = w32.MapWindowPoints(self.parent, null, &pt, 1);
        const hit = w32.WindowFromPoint(pt[0]);
        if (hit == h) {
            through += 1;
        } else if (hit == self.hwnd) {
            on_presenter += 1;
        } else if (hit) |other| {
            if (w32.GetAncestor(other, w32.GA_ROOT) != self.parent) occluded += 1;
        }
        if (w32.GetDCEx(h, null, w32.DCX_CACHE | w32.DCX_CLIPSIBLINGS)) |dc| {
            var box: w32.RECT = undefined;
            if (w32.GetClipBox(dc, &box) == NULLREGION) covered += 1;
            _ = w32.ReleaseDC(h, dc);
        }
    }
    const now = [5]usize{ rects.len, through, on_presenter, occluded, covered };
    if (std.mem.eql(usize, &now, &self.last_check)) return;
    self.last_check = now;
    log.info("window presenter check panes={d} hit_through={d} hit_presenter={d} occluded={d} covered={d}", .{ now[0], now[1], now[2], now[3], now[4] });
    // T2615: a pane that hands its frames over has no pixel format of its
    // own (its context is current on a helper), so it has no GL surface.
    var formatted: usize = 0;
    for (hwnds) |h| if (w32.GetDC(h)) |dc| {
        if (GetPixelFormat(dc) != 0) formatted += 1;
        _ = w32.ReleaseDC(h, dc);
    };
    log.info("window presenter panes={d} with_pixel_format={d}", .{ rects.len, formatted });
}

const NULLREGION: i32 = 1;

// Through GDI rather than the chosen GL implementation: the question is only
// whether the pane window carries a format at all, and a debug oracle.
extern "gdi32" fn GetPixelFormat(hdc: w32.HDC) callconv(.winapi) i32;

fn probeEnabled() bool {
    const raw = std.process.getEnvVarOwned(std.heap.page_allocator, "GHOZTTY_PRESENTER_PROBE") catch return false;
    defer std.heap.page_allocator.free(raw);
    return std.mem.eql(u8, raw, "1");
}

/// `GHOZTTY_PRESENTER_SWAP_INTERVAL=<n>` (T3970): the presenter's
/// `wglSwapIntervalEXT`, for measuring how much of a drag's stall is its swap
/// waiting on the vblank. Unset means the default below.
fn swapIntervalOverride() ?i32 {
    const raw = std.process.getEnvVarOwned(std.heap.page_allocator, "GHOZTTY_PRESENTER_SWAP_INTERVAL") catch return null;
    defer std.heap.page_allocator.free(raw);
    return std.fmt.parseInt(i32, std.mem.trim(u8, raw, " \t\r\n"), 10) catch null;
}

fn uncomposeLastEnabled() bool {
    const raw = std.process.getEnvVarOwned(std.heap.page_allocator, "GHOZTTY_PRESENTER_UNCOMPOSED") catch return false;
    defer std.heap.page_allocator.free(raw);
    return std.mem.eql(u8, raw, "last");
}

fn isTerminal(h: w32.HWND) bool {
    var cls: [32]u16 = undefined;
    const len = w32.GetClassNameW(h, &cls, cls.len);
    if (len <= 0) return false;
    return std.mem.eql(u16, cls[0..@intCast(len)], App.TERMINAL_CLASS_NAME);
}

fn wndProc(hwnd: w32.HWND, msg: u32, wparam: usize, lparam: isize) callconv(.winapi) isize {
    switch (msg) {
        // Every hit goes to the terminal pane beneath, on this (the UI)
        // thread: input, the cursor, mouse activation and drag-drop targets.
        w32.WM_NCHITTEST => return w32.HTTRANSPARENT,
        w32.WM_MOUSEACTIVATE => return w32.MA_NOACTIVATE,
        w32.WM_ERASEBKGND => return 1,
        w32.WM_PAINT => {
            // Validate and let the thread draw: GL, not GDI, owns these
            // pixels.
            var ps: w32.PAINTSTRUCT = undefined;
            _ = w32.BeginPaint(hwnd, &ps);
            _ = w32.EndPaint(hwnd, &ps);
            const ptr = w32.GetWindowLongPtrW(hwnd, w32.GWLP_USERDATA);
            if (ptr != 0) {
                const self: *WindowPresenter = @ptrFromInt(@as(usize, @bitCast(ptr)));
                self.requestCompose();
            }
            return 0;
        },
        else => return w32.DefWindowProcW(hwnd, msg, wparam, lparam),
    }
}

// -------------------------------------------------------------------------
// The presenter thread.
// -------------------------------------------------------------------------

const GLenum = u32;
const GLbitfield = u32;
const GL_SCISSOR_TEST: GLenum = 0x0C11;
const GL_COLOR_BUFFER_BIT: GLbitfield = 0x00004000;
const GL_FRAMEBUFFER_SRGB: GLenum = 0x8DB9;
const GL_READ_FRAMEBUFFER: GLenum = 0x8CA8;
const GL_COLOR_ATTACHMENT0: GLenum = 0x8CE0;
const GL_TEXTURE_2D: GLenum = 0x0DE1;
const GL_NEAREST: GLenum = 0x2600;
const GL_SYNC_GPU_COMMANDS_COMPLETE: GLenum = 0x9117;
const GL_TIMEOUT_IGNORED: u64 = 0xFFFFFFFFFFFFFFFF;
const GL_RGBA: GLenum = 0x1908;
const GL_UNSIGNED_BYTE: GLenum = 0x1401;

const Gl = struct {
    viewport: *const fn (i32, i32, i32, i32) callconv(.winapi) void,
    scissor: *const fn (i32, i32, i32, i32) callconv(.winapi) void,
    enable: *const fn (GLenum) callconv(.winapi) void,
    disable: *const fn (GLenum) callconv(.winapi) void,
    clearColor: *const fn (f32, f32, f32, f32) callconv(.winapi) void,
    clear: *const fn (GLbitfield) callconv(.winapi) void,
    flush: *const fn () callconv(.winapi) void,
    readPixels: *const fn (i32, i32, i32, i32, GLenum, GLenum, *[4]u8) callconv(.winapi) void,
    swapInterval: ?*const fn (i32) callconv(.winapi) i32,
    /// `glGetGraphicsResetStatus` (T2616), absent on a context without
    /// robustness: such a context can only learn of a loss from a pane.
    resetStatus: ?*const fn () callconv(.winapi) u32,
    // Frame handoff (T2615). GL 3.2 entry points, reached through the
    // context: absent on a GDI 1.1 context, where no pane frame is composed
    // and every pane shows its background.
    frames: ?struct {
        genFramebuffers: *const fn (i32, *u32) callconv(.winapi) void,
        bindFramebuffer: *const fn (GLenum, u32) callconv(.winapi) void,
        framebufferTexture2D: *const fn (GLenum, GLenum, GLenum, u32, i32) callconv(.winapi) void,
        blitFramebuffer: *const fn (i32, i32, i32, i32, i32, i32, i32, i32, GLbitfield, GLenum) callconv(.winapi) void,
        fenceSync: *const fn (GLenum, GLbitfield) callconv(.winapi) usize,
        waitSync: *const fn (usize, GLbitfield, u64) callconv(.winapi) void,
        deleteSync: *const fn (usize) callconv(.winapi) void,
    },

    fn load() ?Gl {
        const api = gl_loader.active();
        return .{
            .viewport = @ptrCast(api.proc("glViewport") orelse return null),
            .scissor = @ptrCast(api.proc("glScissor") orelse return null),
            .enable = @ptrCast(api.proc("glEnable") orelse return null),
            .disable = @ptrCast(api.proc("glDisable") orelse return null),
            .clearColor = @ptrCast(api.proc("glClearColor") orelse return null),
            .clear = @ptrCast(api.proc("glClear") orelse return null),
            .flush = @ptrCast(api.proc("glFlush") orelse return null),
            .readPixels = @ptrCast(api.proc("glReadPixels") orelse return null),
            .swapInterval = if (api.proc("wglSwapIntervalEXT")) |p| @ptrCast(p) else null,
            .resetStatus = if (api.proc("glGetGraphicsResetStatus") orelse
                api.proc("glGetGraphicsResetStatusARB")) |p| @ptrCast(p) else null,
            .frames = frames: {
                break :frames .{
                    .genFramebuffers = @ptrCast(api.proc("glGenFramebuffers") orelse break :frames null),
                    .bindFramebuffer = @ptrCast(api.proc("glBindFramebuffer") orelse break :frames null),
                    .framebufferTexture2D = @ptrCast(api.proc("glFramebufferTexture2D") orelse break :frames null),
                    .blitFramebuffer = @ptrCast(api.proc("glBlitFramebuffer") orelse break :frames null),
                    .fenceSync = @ptrCast(api.proc("glFenceSync") orelse break :frames null),
                    .waitSync = @ptrCast(api.proc("glWaitSync") orelse break :frames null),
                    .deleteSync = @ptrCast(api.proc("glDeleteSync") orelse break :frames null),
                };
            },
        };
    }
};

/// The thread's GL state: its context, current on the presenter's DC, that
/// context's entry points, and its read framebuffer. A rebuild replaces it
/// whole (T2616).
const Live = struct { created: gl_robust.Created, gl: Gl, read_fbo: u32 };

/// Make the context on `hdc` and make it current. Null, with nothing left
/// current or allocated, on any failure.
fn makeLive(hdc: w32.HDC) ?Live {
    const api = gl_loader.active();
    const created = gl_robust.createContext(@ptrCast(hdc)) orelse {
        log.warn("window presenter: context creation failed", .{});
        return null;
    };
    if (api.makeCurrent(@ptrCast(hdc), created.hglrc) == 0) {
        log.warn("window presenter: makeCurrent failed", .{});
        _ = api.deleteContext(created.hglrc);
        return null;
    }
    const gl = Gl.load() orelse {
        log.warn("window presenter: GL 1.1 entry points missing", .{});
        _ = api.makeCurrent(null, null);
        _ = api.deleteContext(created.hglrc);
        return null;
    };
    // A swap that queues and returns (T3970, `core.swap_interval`); the
    // throttle each pane's own swap used to give its renderer (design note,
    // frame path 3) is the compose pacing in `threadMain` now.
    if (gl.swapInterval) |si| _ = si(swapIntervalOverride() orelse core.swap_interval);
    // The one read framebuffer every pane's slot texture is attached to in
    // turn. FBOs are per context; the textures are the group's.
    var read_fbo: u32 = 0;
    if (gl.frames) |f| f.genFramebuffers(1, &read_fbo);
    return .{ .created = created, .gl = gl, .read_fbo = read_fbo };
}

/// Lost-device state for the presenter's own context (T2616), the
/// presenter-thread twin of `OpenGL.DeviceState`. Same backoff
/// (`gl_robust.retryDelayMs`), same debug-only simulation pattern.
const Device = struct {
    /// The context is gone and a rebuild is owed.
    lost: bool = false,
    attempts: u32 = 0,
    /// Earliest moment the next attempt may run, or null for now.
    next_ms: ?i64 = null,
    /// Composes done on the current context, for the simulation hook.
    composes: u64 = 0,
    /// The simulation has fired (once per presenter).
    simulated: bool = false,
    rebuilds: u32 = 0,
    /// When the loss was seen, and whether the driver's reset has since
    /// reported itself complete (T2891, `gl_robust.settle`).
    lost_at_ms: i64 = 0,
    settled: bool = false,
    settle_logged: bool = false,
    /// What reported the loss; a driver reset waits out
    /// `gl_robust.reset_settle_floor_ms` (T4040).
    loss: gl_robust.ResetStatus = .none,

    fn markLost(self: *Device, why: []const u8, loss: gl_robust.ResetStatus) void {
        if (self.lost) return;
        self.lost = true;
        self.loss = loss;
        self.attempts = 0;
        self.next_ms = null;
        self.lost_at_ms = std.time.milliTimestamp();
        self.settled = false;
        self.settle_logged = false;
        log.warn("window presenter: graphics device lost ({s}); rebuilding the window's context first", .{why});
    }

    /// How long the thread may sleep: forever unless a rebuild is owed.
    fn waitMs(self: *const Device) u32 {
        if (!self.lost) return w32.INFINITE;
        const next = self.next_ms orelse return 0;
        const now = std.time.milliTimestamp();
        if (now >= next) return 0;
        return @intCast(@min(next - now, 60_000));
    }

    fn due(self: *const Device) bool {
        return self.lost and self.waitMs() == 0;
    }
};

/// Debug builds: `GHOZTTY_GL_SIMULATE_PRESENTER_RESET_AFTER=<n>` reports the
/// presenter's context lost after its n-th compose, once - a loss seen
/// FIRST by the presenter, which the pane hook (`OpenGL.zig`,
/// `GHOZTTY_GL_SIMULATE_RESET_AFTER`) cannot stage. As there, only the
/// detection is simulated; the rebuild is the shipping one.
fn simResetAfter() ?u64 {
    if (comptime builtin.mode != .Debug) return null;
    const raw = std.process.getEnvVarOwned(std.heap.page_allocator, "GHOZTTY_GL_SIMULATE_PRESENTER_RESET_AFTER") catch return null;
    defer std.heap.page_allocator.free(raw);
    return std.fmt.parseInt(u64, std.mem.trim(u8, raw, " \t\r\n"), 10) catch null;
}

fn threadMain(self: *WindowPresenter) void {
    const api = gl_loader.active();
    const hdc = w32.GetDC(self.hwnd) orelse {
        log.warn("window presenter: GetDC failed", .{});
        _ = w32.SetEvent(self.ready);
        return;
    };
    defer _ = w32.ReleaseDC(self.hwnd, hdc);

    Surface.setupGlPixelFormat(hdc) catch {
        log.warn("window presenter: pixel format failed", .{});
        _ = w32.SetEvent(self.ready);
        return;
    };
    var live: ?Live = makeLive(hdc) orelse {
        _ = w32.SetEvent(self.ready);
        return;
    };
    defer if (live) |l| {
        _ = api.makeCurrent(null, null);
        _ = api.deleteContext(l.created.hglrc);
    };
    if (live.?.gl.frames == null) log.warn("window presenter: no GL 3.2 blit/sync entry points; panes show background only", .{});

    self.context = live.?.created;
    _ = w32.SetEvent(self.ready);

    var dev: Device = .{};
    const sim_after = simResetAfter();
    var pace: Pacer = .init();
    defer pace.deinit();
    while (true) {
        _ = w32.WaitForSingleObject(self.wake, dev.waitMs());
        if (self.stop.load(.acquire)) break;
        if (self.share_req.swap(false, .acq_rel)) {
            // A pane is joining the group (`createSharedContext`).
            _ = api.makeCurrent(null, null);
            _ = w32.SetEvent(self.share_paused);
            _ = w32.WaitForSingleObject(self.share_done, 5000);
            if (live) |l| if (api.makeCurrent(@ptrCast(hdc), l.created.hglrc) == 0)
                dev.markLost("could not take its context back after a share", .none);
        }
        // A pane saw the device go. Only a report on THIS generation: a pane
        // still on an older one is reporting the loss this rebuilt.
        const reported = self.lost_gen.swap(0, .acq_rel);
        if (reported != 0 and reported == self.generation.load(.acquire))
            // A pane reports a loss its driver reported (or a driver fault
            // after its rebuild): the same reset, so the same floor (T4040).
            dev.markLost("reported by a pane renderer", .unknown);

        if (dev.due()) self.rebuild(hdc, &live, &dev);
        const l = live orelse continue;
        if (dev.lost) continue;
        pace.hold();
        if (self.stop.load(.acquire)) break;
        self.compose(l.gl, hdc, l.read_fbo);
        pace.composed();

        // Once per compose, like the renderer's once per frame: is the
        // device still there?
        dev.composes +%= 1;
        if (sim_after) |n| if (!dev.simulated and dev.composes >= n) {
            dev.simulated = true;
            dev.markLost("simulated (debug test hook)", .none);
        };
        if (!dev.lost) if (l.gl.resetStatus) |get| {
            const status = gl_robust.ResetStatus.fromGl(get());
            if (status.lost()) dev.markLost(@tagName(status), status);
        };
    }
}

/// Presenter thread: at most two composes per display refresh (T3970,
/// `core.composeHoldNs`). The hold is a high-resolution waitable timer,
/// because `Sleep` rounds up to the ~15.6 ms system tick, which would be a
/// stall of its own. The refresh period is DWM's, re-read once a second so a
/// display change is followed.
const Pacer = struct {
    timer: ?w32.HANDLE,
    last: ?std.time.Instant = null,
    period_ns: u64 = frame_clock.default_period_ns,
    period_read: ?std.time.Instant = null,

    fn init() Pacer {
        return .{ .timer = w32.CreateWaitableTimerExW(
            null,
            null,
            w32.CREATE_WAITABLE_TIMER_HIGH_RESOLUTION,
            w32.TIMER_ALL_ACCESS,
        ) };
    }

    fn deinit(self: *Pacer) void {
        if (self.timer) |t| _ = w32.CloseHandle(t);
    }

    fn hold(self: *Pacer) void {
        const now = std.time.Instant.now() catch return;
        const stale = if (self.period_read) |r| now.since(r) >= std.time.ns_per_s else true;
        if (stale) {
            self.period_read = now;
            if (FrameClock.displayPeriodNs()) |p| self.period_ns = p;
        }
        const last = self.last orelse return;
        const ns = core.composeHoldNs(now.since(last), self.period_ns);
        if (ns == 0) return;
        const timer = self.timer orelse return std.Thread.sleep(ns);
        // Relative due time, in 100 ns units.
        const due: i64 = -@as(i64, @intCast(@max(ns / 100, 1)));
        if (w32.SetWaitableTimer(timer, &due, 0, null, null, 0) == 0) return std.Thread.sleep(ns);
        _ = w32.WaitForSingleObject(timer, w32.INFINITE);
    }

    fn composed(self: *Pacer) void {
        self.last = std.time.Instant.now() catch null;
    }
};

/// Throw the dead context away and make a new one on the same DC, bump the
/// generation, and wake every renderer so it rebuilds against it (T2616).
/// Presenter thread. On failure the next attempt waits on the backoff, and
/// `context` stays null meanwhile: a pane asking to share is refused and
/// retries.
fn rebuild(self: *WindowPresenter, hdc: w32.HDC, live: *?Live, dev: *Device) void {
    const api = gl_loader.active();

    // T2891: not while the driver is still resetting. Asked of the dead
    // context, which is still current on this thread; waiting spends no
    // attempt. Same contract as the pane renderer's `rebuildContext`.
    if (!dev.settled) {
        const now = std.time.milliTimestamp();
        const waited = now - dev.lost_at_ms;
        const status: gl_robust.ResetStatus = status: {
            const l = live.* orelse break :status .none;
            const get = l.gl.resetStatus orelse break :status .none;
            break :status gl_robust.ResetStatus.fromGl(get());
        };
        switch (gl_robust.settle(dev.loss, status, waited)) {
            .wait => {
                if (!dev.settle_logged) {
                    dev.settle_logged = true;
                    log.warn("window presenter: graphics device is still resetting ({s}); waiting for the driver to finish before rebuilding", .{@tagName(if (status.lost()) status else dev.loss)});
                }
                dev.next_ms = now + gl_robust.reset_settle_poll_ms;
                return;
            },
            .rebuild => {
                dev.settled = true;
                if (dev.settle_logged) log.warn("window presenter: graphics device reset {s} after {d}ms; rebuilding", .{
                    if (status.lost()) "never reported completion" else "completed", waited,
                });
            },
        }
    }

    _ = api.makeCurrent(null, null);
    // Its names (the read framebuffer) are dropped with it.
    if (live.*) |l| _ = api.deleteContext(l.created.hglrc);
    live.* = null;
    self.context = null;

    const attempt = dev.attempts;
    dev.attempts +|= 1;
    const made = makeLive(hdc) orelse {
        const delay = gl_robust.retryDelayMs(dev.attempts);
        dev.next_ms = std.time.milliTimestamp() + delay;
        if (gl_robust.shouldLogAttempt(attempt)) log.warn(
            "window presenter: rebuild attempt {d} failed; next try in {d}ms",
            .{ attempt + 1, delay },
        );
        return;
    };
    live.* = made;
    self.context = made.created;
    dev.lost = false;
    dev.next_ms = null;
    dev.composes = 0;
    dev.rebuilds += 1;
    const gen = self.generation.fetchAdd(1, .acq_rel) + 1;
    log.warn("window presenter rebuilt its context after {d} attempt(s) generation={d} robust={} rebuilds={d}", .{
        attempt + 1, gen, made.created.robust, dev.rebuilds,
    });

    // Every renderer's context is in the group just left. An idle pane would
    // not draw, and so not notice, until something else woke it.
    self.mutex.lock();
    defer self.mutex.unlock();
    for (self.links.items) |l| if (l.armed.load(.acquire)) l.surface.kickRenderer();
}

/// A link a compose took a fresh frame from, and the slot that freed.
const Taken = struct { link: *PaneLink, released: ?u1 };

/// A pane a compose blitted, and the size of the frame it showed (T2621).
const Shown = struct { surface: *Surface, width: u32, height: u32 };

fn compose(self: *WindowPresenter, gl: Gl, hdc: w32.HDC, read_fbo: u32) void {
    const compose_began = Window.traceQpc();
    // Held throughout, so an `unlink` waits for this compose to finish with
    // the pane's textures (`PaneLink.unlink`).
    self.mutex.lock();
    defer self.mutex.unlock();
    const n = self.pane_len;
    const w = self.client_w;
    const h = self.client_h;
    const bg = self.bg;
    if (w == 0 or h == 0) return;

    var taken: [MAX_PANES]Taken = undefined;
    var taken_len: usize = 0;
    var shown: [MAX_PANES]Shown = undefined;
    var shown_len: usize = 0;
    var blitted: usize = 0;
    const gen = self.generation.load(.acquire);

    gl.viewport(0, 0, @intCast(w), @intCast(h));
    // The slot holds the renderer's sRGB-encoded values; copy them as they
    // are, the way the pane's own present did.
    gl.disable(GL_FRAMEBUFFER_SRGB);
    gl.clearColor(bg[0], bg[1], bg[2], bg[3]);
    for (self.panes[0..n], self.pane_hwnds[0..n]) |r, hwnd| {
        // A link from an older generation names textures in a group this
        // context is not in (T2616): its pane shows background until its
        // renderer has rebuilt and rejoined.
        const l = if (self.findLink(hwnd)) |found| (if (found.gen == gen) found else null) else null;
        const t: ?core.SlotPair.Take = if (l != null and gl.frames != null) l.?.slots.take() else null;
        const plan = core.planPane(r, if (t) |tk| .{ .width = tk.frame.width, .height = tk.frame.height } else null, h);

        gl.enable(GL_SCISSOR_TEST);
        for (plan.fills[0..plan.fill_len]) |f| {
            gl.scissor(f[0], f[1], f[2] - f[0], f[3] - f[1]);
            gl.clear(GL_COLOR_BUFFER_BIT);
        }
        // A blit is scissored too, and its rectangle is already exact.
        gl.disable(GL_SCISSOR_TEST);

        const tk = t orelse continue;
        const fx = gl.frames.?;
        if (tk.fresh) {
            if (tk.frame.fence != 0) fx.waitSync(tk.frame.fence, 0, GL_TIMEOUT_IGNORED);
            taken[taken_len] = .{ .link = l.?, .released = tk.released };
            taken_len += 1;
        }
        const b = plan.blit orelse continue;
        const tex = l.?.tex[tk.slot];
        if (tex == 0) continue;
        fx.bindFramebuffer(GL_READ_FRAMEBUFFER, read_fbo);
        fx.framebufferTexture2D(GL_READ_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, tex, 0);
        fx.blitFramebuffer(b.src[0], b.src[1], b.src[2], b.src[3], b.dst[0], b.dst[1], b.dst[2], b.dst[3], GL_COLOR_BUFFER_BIT, GL_NEAREST);
        // Detach, so this context holds no reference to a texture its
        // renderer may delete once it unlinks.
        fx.framebufferTexture2D(GL_READ_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, 0, 0);
        fx.bindFramebuffer(GL_READ_FRAMEBUFFER, 0);
        blitted += 1;
        shown[shown_len] = .{ .surface = l.?.surface, .width = tk.frame.width, .height = tk.frame.height };
        shown_len += 1;
    }
    if (comptime builtin.mode == .Debug) {
        if (self.probe) self.probeCenters(gl, n);
    }
    const swap_began = Window.traceQpc();
    _ = gl_loader.active().swapBuffers(@ptrCast(hdc));
    Window.traceCompose(compose_began, swap_began, taken_len, blitted, n);

    // Every slot this compose let go of may be drawn into again once the GPU
    // is past the composes that read it: fence it, and wake its renderer,
    // which is waiting for exactly this (`SlotPair.acquire`).
    if (gl.frames) |fx| {
        for (taken[0..taken_len]) |tk| {
            if (tk.released) |slot| {
                const fence = fx.fenceSync(GL_SYNC_GPU_COMMANDS_COMPLETE, 0);
                tk.link.rel_mutex.lock();
                const old = tk.link.release[slot];
                tk.link.release[slot] = fence;
                tk.link.rel_mutex.unlock();
                if (old != 0) fx.deleteSync(old);
            }
        }
        if (taken_len > 0) gl.flush();
    }
    for (taken[0..taken_len]) |tk| _ = w32.SetEvent(tk.link.signal);

    // T2621: this swap is what put each blitted pane's frame on screen, at
    // the rectangle this compose read, so it is what answers a layout pass
    // waiting for that pane at its new size. Re-composed frames count too:
    // a pane the pass moved without resizing is shown at its new place by a
    // compose of the frame it already had. Still under the lock, so a pane
    // cannot unlink (and its surface go) under the report.
    if (shown_len > 0) {
        // `GHOZTTY_PRESENT_LAG_MS` (T1035) once per compose, not per pane:
        // one swap stands in for one throttled present.
        var lag: u8 = 0;
        for (shown[0..shown_len]) |s| lag = @max(lag, s.surface.present_lag_ms);
        if (lag != 0) Surface.presentLagSleep(lag);
        for (shown[0..shown_len]) |s| {
            Window.tracePresenterShown(s.surface.hwnd, s.width, s.height);
            s.surface.markFrameShown(s.width, s.height);
        }
    }

    const done = self.composes.fetchAdd(1, .monotonic) + 1;
    if (done == 1) log.info("window presenter composed panes={d} client={d}x{d}", .{ n, w, h });
    if (blitted > 0 and self.frame_logged_gen != gen) {
        self.frame_logged_gen = gen;
        log.info("window presenter composed a pane frame panes={d} blitted={d} generation={d}", .{ n, blitted, gen });
    }
}

/// Debug builds, `GHOZTTY_PRESENTER_PROBE=1`: read back the composed pixel at
/// each pane's center (the first four) and log the list when it changes.
/// The oracle `test\win32\window-presenter.ps1` uses to see a pane's frame
/// arrive in the back buffer this window swaps, on a test desktop DWM never
/// composes: a planted magenta frame (T2383) can only get there through the
/// renderer's slot. Caller holds `mutex`. A readback stalls the pipeline,
/// which is why it is opt-in.
fn probeCenters(self: *WindowPresenter, gl: Gl, n: usize) void {
    var now: [4]u32 = .{ 0, 0, 0, 0 };
    const k = @min(n, now.len);
    for (self.panes[0..k], 0..) |r, i| {
        const g = core.toGl(r, self.client_h);
        var px: [4]u8 = .{ 0, 0, 0, 0 };
        gl.readPixels(@divTrunc(g[0] + g[2], 2), @divTrunc(g[1] + g[3], 2), 1, 1, GL_RGBA, GL_UNSIGNED_BYTE, &px);
        now[i] = (@as(u32, px[0]) << 16) | (@as(u32, px[1]) << 8) | px[2];
    }
    if (k == self.probe_len and std.mem.eql(u32, now[0..k], self.probe_last[0..k])) return;
    self.probe_last = now;
    self.probe_len = k;
    var buf: [64]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    for (now[0..k], 0..) |c, i| w.print("{s}{x:0>6}", .{ if (i == 0) "" else ",", c }) catch break;
    log.info("window presenter probe panes={d} centers={s}", .{ k, w.buffered() });
}

/// The link for pane `hwnd`, or null when its renderer does not hand frames
/// over. Caller holds `mutex`.
fn findLink(self: *WindowPresenter, hwnd: w32.HWND) ?*PaneLink {
    for (self.links.items) |l| if (l.hwnd == hwnd) return l;
    return null;
}
