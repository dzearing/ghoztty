//! Represents the "writer" thread for terminal IO. The reader side is
//! handled by the Termio struct itself and dependent on the underlying
//! implementation (i.e. if its a pty, manual, etc.).
//!
//! The writer thread does handle writing bytes to the pty but also handles
//! different events such as starting synchronized output, changing some
//! modes (like linefeed), etc. The goal is to offload as much from the
//! reader thread as possible since it is the hot path in parsing VT
//! sequences and updating terminal state.
//!
//! This thread state can only be used by one thread at a time.
pub const Thread = @This();

const std = @import("std");
const ArenaAllocator = std.heap.ArenaAllocator;
const builtin = @import("builtin");
const xev = @import("../global.zig").xev;
const crash = @import("../crash/main.zig");
const internal_os = @import("../os/main.zig");
const termio = @import("../termio.zig");
const renderer = @import("../renderer.zig");
const conpty_sync_hold = @import("conpty_sync_hold.zig");

const Allocator = std.mem.Allocator;
const log = std.log.scoped(.io_thread);

/// This stores the information that is coalesced.
const Coalesce = struct {
    /// A resize is applied once resizes have stopped arriving for this long
    /// (a trailing debounce). Every resize that reaches the program is a
    /// SIGWINCH, on which a full-screen TUI (Claude Code, an editor) clears
    /// and repaints: applied every 25ms, a divider drag or window resize was
    /// ~35 repaints in 600ms — the flicker. A drag now reaches the program as
    /// a few.
    const settle_ms = 100;

    /// ...but a burst never holds a resize back longer than this, so a long,
    /// continuous drag still reflows the terminal as it goes.
    const max_ms = 350;

    resize: ?renderer.Size = null,

    /// When the oldest resize not yet applied arrived.
    pending_since: ?std.time.Instant = null,
};

/// The number of milliseconds before we reset the synchronized output flag
/// if the running program hasn't already.
const sync_reset_ms = 1000;

/// The longest a resize holds the last frame for the shell to redraw the
/// prompt it cleared (`Terminal.flags.awaiting_prompt_redraw`).
const prompt_redraw_ms = 250;

/// How often a resize waiting on a prompt redraw checks whether it has come.
const redraw_poll_ms = 4;

/// The number of milliseconds between each movement during selection scrolling.
const selection_scroll_ms = 15;

/// Allocator used for some state
alloc: std.mem.Allocator,

/// The main event loop for the thread. The user data of this loop
/// is always the allocator used to create the loop. This is a convenience
/// so that users of the loop always have an allocator.
loop: xev.Loop,

/// The completion to use for the wakeup async handle that is present
/// on the termio.Writer.
wakeup_c: xev.Completion = .{},

/// This can be used to stop the thread on the next loop iteration.
stop: xev.Async,
stop_c: xev.Completion = .{},

/// This is used for timer-based selection scrolling.
scroll: xev.Timer,
scroll_c: xev.Completion = .{},
scroll_active: bool = false,

/// This is used to coalesce resize events.
coalesce: xev.Timer,
coalesce_c: xev.Completion = .{},
coalesce_cancel_c: xev.Completion = .{},
coalesce_data: Coalesce = .{},

/// This timer is used to reset synchronized output modes so that
/// the terminal doesn't freeze with a bad actor.
sync_reset: xev.Timer,
sync_reset_c: xev.Completion = .{},
sync_reset_cancel_c: xev.Completion = .{},

/// Caps `Terminal.flags.awaiting_prompt_redraw` (see `prompt_redraw_ms`).
prompt_redraw: xev.Timer,
prompt_redraw_c: xev.Completion = .{},
prompt_redraw_cancel_c: xev.Completion = .{},

/// Sends a terminal title held for its interval (T2428, `title_pace`).
title: xev.Timer,
title_c: xev.Completion = .{},
title_cancel_c: xev.Completion = .{},

flags: packed struct {
    /// This is set to true only when an abnormal exit is detected. It
    /// tells our mailbox system to drain and ignore all messages.
    drain: bool = false,

    /// True if linefeed mode is enabled. This is duplicated here so that the
    /// write thread doesn't need to grab a lock to check this on every write.
    linefeed_mode: bool = false,

    /// This is true when the inspector is active.
    has_inspector: bool = false,
} = .{},

/// Initialize the thread. This does not START the thread. This only sets
/// up all the internal state necessary prior to starting the thread. It
/// is up to the caller to start the thread with the threadMain entrypoint.
pub fn init(
    alloc: Allocator,
) !Thread {
    // Create our event loop.
    var loop = try xev.Loop.init(.{});
    errdefer loop.deinit();

    // This async handle is used to stop the loop and force the thread to end.
    var stop_h = try xev.Async.init();
    errdefer stop_h.deinit();

    // This timer is used for selection scrolling.
    var scroll_h = try xev.Timer.init();
    errdefer scroll_h.deinit();

    // This timer is used to coalesce resize events.
    var coalesce_h = try xev.Timer.init();
    errdefer coalesce_h.deinit();

    // This timer is used to reset synchronized output modes.
    var sync_reset_h = try xev.Timer.init();
    errdefer sync_reset_h.deinit();

    var prompt_redraw_h = try xev.Timer.init();
    errdefer prompt_redraw_h.deinit();

    var title_h = try xev.Timer.init();
    errdefer title_h.deinit();

    return Thread{
        .alloc = alloc,
        .loop = loop,
        .stop = stop_h,
        .scroll = scroll_h,
        .coalesce = coalesce_h,
        .sync_reset = sync_reset_h,
        .prompt_redraw = prompt_redraw_h,
        .title = title_h,
    };
}

/// Clean up the thread. This is only safe to call once the thread
/// completes executing; the caller must join prior to this.
pub fn deinit(self: *Thread) void {
    self.scroll.deinit();
    self.coalesce.deinit();
    self.sync_reset.deinit();
    self.prompt_redraw.deinit();
    self.title.deinit();
    self.stop.deinit();
    self.loop.deinit();
}

/// The main entrypoint for the thread.
pub fn threadMain(self: *Thread, io: *termio.Termio) void {
    // Call child function so we can use errors...
    self.threadMain_(io) catch |err| {
        log.warn("error in io thread err={}", .{err});

        // Use an arena to simplify memory management below
        var arena = ArenaAllocator.init(self.alloc);
        defer arena.deinit();
        const alloc = arena.allocator();

        // If there is an error, we replace our terminal screen with
        // the error message. It might be better in the future to send
        // the error to the surface thread and let the apprt deal with it
        // in some way but this works for now. Without this, the user would
        // just see a blank terminal window.
        io.renderer_state.mutex.lock();
        defer io.renderer_state.mutex.unlock();
        const t = io.renderer_state.terminal;

        // Hide the cursor
        t.modes.set(.cursor_visible, false);

        // If the backend knows WHY bring-up failed in words a user can act on,
        // that always beats anything we can say from the error value alone
        // (T469). Today that is a remote pane whose OPEN the agent refused: it
        // was told the reason on the wire, and the alternative below would tell
        // the user their pane is blank because of a timeout — naming the symptom
        // we produced rather than the cause we were handed.
        //
        // NOT an early `return`: the mailbox drain after this catch block is
        // what lets the surface be closed at all, so every path through here
        // must fall out the bottom.
        if (io.backend.bringUpNotice()) |notice| {
            t.eraseDisplay(.complete, false);
            t.printString(notice) catch {};
        } else {

            // This is weird but just ensures that no matter what our underlying
            // implementation we have the errors below. For example, Windows doesn't
            // have "OpenptyFailed".
            const Err = @TypeOf(err) || error{
                OpenptyFailed,
                InputNotFound,
                InputFailed,
            };

            switch (@as(Err, @errorCast(err))) {
                error.OpenptyFailed => {
                    const str =
                        \\Your system cannot allocate any more pty devices.
                        \\
                        \\Ghostty requires a pty device to launch a new terminal.
                        \\This error is usually due to having too many terminal
                        \\windows open or having another program that is using too
                        \\many pty devices.
                        \\
                        \\Please free up some pty devices and try again.
                    ;

                    t.eraseDisplay(.complete, false);
                    t.printString(str) catch {};
                },

                error.InputNotFound,
                error.InputFailed,
                => {
                    const str =
                        \\A configured `input` path was not found, was not readable,
                        \\was too large, or the underlying pty failed to accept
                        \\the write.
                        \\
                        \\Ghostty can't continue since it can't guarantee that
                        \\initial terminal state will be as desired. Please review
                        \\the value of `input` in your configuration file and
                        \\ensure that all the path values exist and are readable.
                    ;

                    t.eraseDisplay(.complete, false);
                    t.printString(str) catch {};
                },

                else => {
                    const str = std.fmt.allocPrint(
                        alloc,
                        \\error starting IO thread: {}
                        \\
                        \\The underlying shell or command was unable to be started.
                        \\This error is usually due to exhausting a system resource.
                        \\If this looks like a bug, please report it.
                        \\
                        \\This terminal is non-functional. Please close it and try again.
                    ,
                        .{err},
                    ) catch
                        \\Out of memory. This terminal is non-functional. Please close it and try again.
                    ;

                    t.eraseDisplay(.complete, false);
                    t.printString(str) catch {};
                },
            }
        }
    };

    // If our loop is not stopped, then we need to keep running so that
    // messages are drained and we can wait for the surface to send a stop
    // message.
    if (!self.loop.stopped()) {
        log.warn("abrupt io thread exit detected, starting xev to drain mailbox", .{});
        defer log.debug("io thread fully exiting after abnormal failure", .{});
        self.flags.drain = true;
        self.loop.run(.until_done) catch |err| {
            log.err("failed to start xev loop for draining err={}", .{err});
        };
    }
}

fn threadMain_(self: *Thread, io: *termio.Termio) !void {
    defer log.debug("IO thread exited", .{});

    // Right now, on Darwin, `std.Thread.setName` can only name the current
    // thread, and we have no way to get the current thread from within it,
    // so instead we use this code to name the thread instead.
    if (builtin.os.tag.isDarwin()) {
        internal_os.macos.pthread_setname_np(&"io".*);
    }

    // Setup our crash metadata
    crash.sentry.thread_state = .{
        .type = .io,
        .surface = io.surface_mailbox.surface,
    };
    defer crash.sentry.thread_state = null;

    // Get the mailbox. This must be an SPSC mailbox for threading.
    const mailbox = switch (io.mailbox) {
        .spsc => |*v| v,
        // else => return error.TermioUnsupportedMailbox,
    };

    // This is the data sent to xev callbacks. We want a pointer to both
    // ourselves and the thread data so we can thread that through (pun intended).
    var cb: CallbackData = .{ .self = self, .io = io };

    // This thread drains the mailbox: what it sends to itself (a remote
    // backend parses output here, and the parse sends replies) must never
    // wait on a full queue only it can empty. Before `threadEnter`, which
    // may already parse.
    io.mailbox.claim();

    // Run our thread start/end callbacks. This allows the implementation
    // to hook into the event loop as needed. The thread data is created
    // on the stack here so that it has a stable pointer throughout the
    // lifetime of the thread.
    try io.threadEnter(self, &cb.data);
    defer cb.data.deinit();
    defer io.threadExit(&cb.data);

    // Start the async handlers.
    mailbox.wakeup.wait(&self.loop, &self.wakeup_c, CallbackData, &cb, wakeupCallback);
    self.stop.wait(&self.loop, &self.stop_c, CallbackData, &cb, stopCallback);

    // Run
    log.debug("starting IO thread", .{});
    defer log.debug("starting IO thread shutdown", .{});
    try self.loop.run(.until_done);
}

/// This is the data passed to xev callbacks on the thread.
const CallbackData = struct {
    self: *Thread,
    io: *termio.Termio,
    data: termio.Termio.ThreadData = undefined,
};

/// Drain the mailbox, handling all the messages in our terminal implementation.
fn drainMailbox(
    self: *Thread,
    cb: *CallbackData,
) !void {
    const io = cb.io;
    const data = &cb.data;

    // If we're draining, we just drain the mailbox and return.
    if (self.flags.drain) {
        // Discarded unhandled, so free what each owns (T3009).
        while (io.mailbox.next()) |msg| msg.deinit();
        return;
    }

    // This holds the mailbox lock for the duration of the drain. The
    // expectation is that all our message handlers will be non-blocking
    // ENOUGH to not mess up throughput on producers.
    var redraw: bool = false;

    // Apply the latest coalesced resize BEFORE draining DATA. RESIZE bypasses
    // the bounded queue (queueMessage stores it in a latest-wins slot on the
    // Termio) precisely so a replay flood that fills the queue can't drop it;
    // consume it here on every wake, regardless of queue pressure, so the pty
    // winsize always tracks the window (fixes narrow/blank re-attached panes).
    if (io.takePendingResize()) |size| {
        redraw = true;
        self.handleResize(cb, size);
    }

    // A focus change whose queue marker could not be pushed (the queue was
    // full) is applied here; one with a marker waits for it, so the report
    // keeps its order against the writes around it (T2495, `FocusSlot`).
    if (io.focus_slot.takeUnmarked()) |v| {
        redraw = true;
        try io.focusGained(data, v);
    }

    // The queue, then anything this thread sent itself while it was full.
    while (io.mailbox.next()) |message| {
        // If we have a message we always redraw
        redraw = true;

        log.debug("mailbox message={s}", .{@tagName(message)});
        switch (message) {
            .color_scheme_report => |v| try io.colorSchemeReport(data, v.force),
            .crash => @panic("crash request, crashing intentionally"),
            .change_config => |config| {
                defer config.alloc.destroy(config.ptr);
                try io.changeConfig(data, config.ptr);
            },
            .inspector => |v| self.flags.has_inspector = v,
            .resize => |v| self.handleResize(cb, v),
            .resize_flush => self.flushResize(cb),
            .size_report => |v| try io.sizeReport(data, v),
            .clear_screen => |v| try io.clearScreen(data, v.history, v.command_running),
            .scroll_viewport => |v| io.scrollViewport(v),
            .selection_scroll => |v| {
                if (v) {
                    self.startScrollTimer(cb);
                } else {
                    self.stopScrollTimer();
                }
            },
            .jump_to_prompt => |v| try io.jumpToPrompt(v),
            .start_synchronized_output => self.startSynchronizedOutput(cb),
            .sync_hold => self.armSyncHold(cb, conpty_sync_hold.idle_ns),
            .title_flush => |ns| self.armTitle(cb, ns),
            .linefeed_mode => |v| self.flags.linefeed_mode = v,
            // A marker: the value is the slot's newest, not the payload.
            .focused => if (io.focus_slot.takeAtMarker()) |v| try io.focusGained(data, v),
            .write_small => |v| try io.queueWrite(
                data,
                v.data[0..v.len],
                self.flags.linefeed_mode,
            ),
            .write_stable => |v| try io.queueWrite(
                data,
                v,
                self.flags.linefeed_mode,
            ),
            .write_alloc => |v| {
                defer v.alloc.free(v.data);
                try io.queueWrite(
                    data,
                    v.data,
                    self.flags.linefeed_mode,
                );
            },
        }
    }

    // Trigger a redraw after we've drained so we don't waste cyces
    // messaging a redraw.
    if (redraw) {
        try io.renderer_wakeup.notify();
    }
}

fn startSynchronizedOutput(self: *Thread, cb: *CallbackData) void {
    self.sync_reset.reset(
        &self.loop,
        &self.sync_reset_c,
        &self.sync_reset_cancel_c,
        sync_reset_ms,
        CallbackData,
        cb,
        syncResetCallback,
    );
}

/// Poll a held ConPTY frame after `wait_ns` (T1763). Shares the sync-reset
/// timer: a hold and an open bracket are never live at once (a new bracket
/// ends the hold), and a hold is far shorter than the reset's safety limit.
fn armSyncHold(self: *Thread, cb: *CallbackData, wait_ns: u64) void {
    self.sync_reset.reset(
        &self.loop,
        &self.sync_reset_c,
        &self.sync_reset_cancel_c,
        @max(1, wait_ns / std.time.ns_per_ms),
        CallbackData,
        cb,
        syncHoldCallback,
    );
}

/// Refresh the loop's cached clock. A static backend (kqueue on macOS, iocp on
/// Windows) has `update_now` on its Loop; the Dynamic loop Linux runs
/// (io_uring or epoll, chosen at startup) does not forward it, so reach the
/// active backend's loop directly (T3330).
fn updateLoopNow(loop: *xev.Loop) void {
    if (comptime xev.dynamic) {
        switch (xev.backend) {
            inline else => |tag| @field(loop.backend, @tagName(tag)).update_now(),
        }
    } else {
        loop.update_now();
    }
}

fn armTitle(self: *Thread, cb: *CallbackData, wait_ns: u64) void {
    // The loop's clock is cached; after an idle stretch it is stale and the
    // timer, measured from it, would fire at once.
    updateLoopNow(&self.loop);
    self.title.reset(
        &self.loop,
        &self.title_c,
        &self.title_cancel_c,
        std.math.divCeil(u64, wait_ns, std.time.ns_per_ms) catch 1,
        CallbackData,
        cb,
        titleCallback,
    );
}

fn titleCallback(
    cb_: ?*CallbackData,
    _: *xev.Loop,
    _: *xev.Completion,
    r: xev.Timer.RunError!void,
) xev.CallbackAction {
    _ = r catch |err| switch (err) {
        error.Canceled => return .disarm,
        else => log.warn("error during title callback err={}", .{err}),
    };
    // Sent even on a timer error: a held title must not be stranded.
    const cb = cb_ orelse return .disarm;
    cb.io.titleDue();
    return .disarm;
}

fn syncHoldCallback(
    cb_: ?*CallbackData,
    _: *xev.Loop,
    _: *xev.Completion,
    r: xev.Timer.RunError!void,
) xev.CallbackAction {
    _ = r catch |err| switch (err) {
        // Replaced by a bracket's own reset timer: that path owns it now.
        error.Canceled => return .disarm,
        else => {
            log.warn("error during sync hold callback err={}", .{err});
            cb_.?.io.resetSynchronizedOutput();
            return .disarm;
        },
    };

    const cb = cb_ orelse return .disarm;
    if (cb.io.pollSyncHold()) |wait_ns| cb.self.armSyncHold(cb, wait_ns);
    return .disarm;
}

fn handleResize(self: *Thread, cb: *CallbackData, resize: renderer.Size) void {
    self.coalesce_data.resize = resize;

    // Held under a drag (T2459): pending until the hold's release flushes it.
    // Stated like the other paces (test/win32/prompt-reflow.ps1 reads them).
    if (cb.io.resize_held.load(.acquire)) {
        log.debug("resize pace=held", .{});
        return;
    }

    switch (cb.io.resizePaceReported()) {
        .debounce => {},
        .now => {
            self.applyResize(cb);
            return;
        },
        .after_redraw => {
            // Already waiting (a poll, or a debounce from before the prompt).
            if (self.coalesce_c.state() == .active) return;
            self.armResize(cb, redraw_poll_ms);
            return;
        },
    }

    // Trailing debounce, capped: each new resize pushes the deadline out to
    // `settle_ms` from now, but never past `max_ms` from the first pending one.
    const now = std.time.Instant.now() catch {
        // No clock: fall back to applying after the settle delay.
        self.armResize(cb, Coalesce.settle_ms);
        return;
    };
    const since = self.coalesce_data.pending_since orelse since: {
        self.coalesce_data.pending_since = now;
        break :since now;
    };
    const waited_ms = now.since(since) / std.time.ns_per_ms;
    if (waited_ms >= Coalesce.max_ms) {
        // Overdue: let an armed timer fire as scheduled (it is due within
        // the cap), or apply on the next tick.
        if (self.coalesce_c.state() == .active) return;
        self.armResize(cb, 0);
        return;
    }
    self.armResize(cb, @min(Coalesce.settle_ms, Coalesce.max_ms - waited_ms));
}

fn flushResize(self: *Thread, cb: *CallbackData) void {
    // The armed timer finds nothing pending and does nothing.
    self.applyResize(cb);
}

/// Apply the pending coalesced resize, if any.
fn applyResize(self: *Thread, cb: *CallbackData) void {
    const v = self.coalesce_data.resize orelse return;
    self.coalesce_data.resize = null;
    self.coalesce_data.pending_since = null;
    const grid = v.grid();
    log.debug("resize applied cols={d} rows={d}", .{ grid.columns, grid.rows });
    cb.io.resize(&cb.data, v) catch |err| {
        log.warn("error during resize err={}", .{err});
    };
    // Cap the hold on a cleared prompt (a no-op if it was not cleared). The
    // loop's clock is cached; after an idle stretch it is seconds stale and
    // the timer, measured from it, would fire at once.
    updateLoopNow(&self.loop);
    self.prompt_redraw.reset(
        &self.loop,
        &self.prompt_redraw_c,
        &self.prompt_redraw_cancel_c,
        prompt_redraw_ms,
        CallbackData,
        cb,
        promptRedrawCallback,
    );
}

fn promptRedrawCallback(
    cb_: ?*CallbackData,
    _: *xev.Loop,
    _: *xev.Completion,
    r: xev.Timer.RunError!void,
) xev.CallbackAction {
    _ = r catch |err| switch (err) {
        // Re-armed by a later resize: that one's timer releases it.
        error.Canceled => return .disarm,
        else => {
            log.warn("error during prompt redraw callback err={}", .{err});
            return .disarm;
        },
    };
    const cb = cb_ orelse return .disarm;
    cb.io.releasePromptRedraw();
    return .disarm;
}

fn armResize(self: *Thread, cb: *CallbackData, delay_ms: u64) void {
    // `reset` cancels a timer that is already armed and re-arms it, measured
    // from the loop's cached clock.
    updateLoopNow(&self.loop);
    self.coalesce.reset(
        &self.loop,
        &self.coalesce_c,
        &self.coalesce_cancel_c,
        delay_ms,
        CallbackData,
        cb,
        coalesceCallback,
    );
}

fn syncResetCallback(
    cb_: ?*CallbackData,
    _: *xev.Loop,
    _: *xev.Completion,
    r: xev.Timer.RunError!void,
) xev.CallbackAction {
    _ = r catch |err| switch (err) {
        error.Canceled => {},
        else => {
            log.warn("error during sync reset callback err={}", .{err});
            return .disarm;
        },
    };

    const cb = cb_ orelse return .disarm;
    cb.io.resetSynchronizedOutput();
    return .disarm;
}

fn coalesceCallback(
    cb_: ?*CallbackData,
    _: *xev.Loop,
    _: *xev.Completion,
    r: xev.Timer.RunError!void,
) xev.CallbackAction {
    _ = r catch |err| switch (err) {
        error.Canceled => {},
        else => {
            log.warn("error during coalesce callback err={}", .{err});
            return .disarm;
        },
    };

    const cb = cb_ orelse return .disarm;

    // A debounce armed before a drag took hold (T2459) leaves the resize to
    // the hold's release.
    if (cb.io.resize_held.load(.acquire)) return .disarm;

    // Still waiting on the shell's redraw (released by the renderer once it
    // shows, or by the `prompt_redraw_ms` cap).
    if (cb.self.coalesce_data.resize != null and cb.io.resizePace() == .after_redraw) {
        cb.self.armResize(cb, redraw_poll_ms);
        return .disarm;
    }
    cb.self.applyResize(cb);
    return .disarm;
}

fn wakeupCallback(
    cb_: ?*CallbackData,
    _: *xev.Loop,
    _: *xev.Completion,
    r: xev.Async.WaitError!void,
) xev.CallbackAction {
    _ = r catch |err| {
        log.err("error in wakeup err={}", .{err});
        return .rearm;
    };

    // When we wake up, we check the mailbox. Mailbox producers should
    // wake up our thread after publishing.
    const cb = cb_ orelse return .rearm;
    cb.self.drainMailbox(cb) catch |err|
        log.err("error draining mailbox err={}", .{err});

    return .rearm;
}

fn stopCallback(
    cb_: ?*CallbackData,
    _: *xev.Loop,
    _: *xev.Completion,
    r: xev.Async.WaitError!void,
) xev.CallbackAction {
    _ = r catch unreachable;
    cb_.?.self.loop.stop();
    return .disarm;
}

fn startScrollTimer(self: *Thread, cb: *CallbackData) void {
    self.scroll_active = true;

    switch (self.scroll_c.state()) {
        // If it is already active, e.g. startScrollTimer is called multiple
        // times, then we just return. We can't simply check `scroll_active`
        // because its possible that `stopScrollTimer` was called but there
        // was no loop tick between then and now to halt out completion.
        .active => return,

        // If the completion is not active then we need to start it.
        .dead => self.scroll.run(
            &self.loop,
            &self.scroll_c,
            selection_scroll_ms,
            CallbackData,
            cb,
            selectionScrollCallback,
        ),
    }
}

fn stopScrollTimer(self: *Thread) void {
    // This will stop the scrolling on the next iteration.
    self.scroll_active = false;
}

fn selectionScrollCallback(
    cb_: ?*CallbackData,
    _: *xev.Loop,
    _: *xev.Completion,
    r: xev.Timer.RunError!void,
) xev.CallbackAction {
    _ = r catch |err| switch (err) {
        error.Canceled => {},
        else => {
            log.warn("error during selection scroll callback err={}", .{err});
            return .disarm;
        },
    };

    const cb = cb_ orelse return .disarm;
    const self = cb.self;

    // Send the tick to the main surface
    _ = cb.io.surface_mailbox.push(
        .{ .selection_scroll_tick = self.scroll_active },
        .{ .instant = {} },
    );

    if (self.scroll_active) self.scroll.run(
        &self.loop,
        &self.scroll_c,
        selection_scroll_ms,
        CallbackData,
        cb,
        selectionScrollCallback,
    );

    return .disarm;
}
