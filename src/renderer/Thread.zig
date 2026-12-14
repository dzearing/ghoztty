//! Represents the renderer thread logic. The renderer thread is able to
//! be woken up to render.
pub const Thread = @This();

const std = @import("std");
const builtin = @import("builtin");
const xev = @import("../global.zig").xev;
const crash = @import("../crash/main.zig");
const internal_os = @import("../os/main.zig");
const rendererpkg = @import("../renderer.zig");
const low_power = @import("low_power.zig");
const pace_cap = @import("pace.zig");
const wake_coalesce = @import("wake_coalesce.zig");
const apprt = @import("../apprt.zig");
const configpkg = @import("../config.zig");
const BlockingQueue = @import("../datastruct/main.zig").BlockingQueue;
const App = @import("../App.zig");

const Allocator = std.mem.Allocator;
const log = std.log.scoped(.renderer_thread);

/// How soon to look again at a prompt redraw in progress (see
/// `renderCallback`).
const prompt_redraw_retry_ms = 8;

const DRAW_INTERVAL = 8; // 120 FPS
const CURSOR_BLINK_INTERVAL = 600;

/// Whether calls to `drawFrame` must be done from the app thread.
///
/// If this is `true` then we send a `redraw_surface` message to the apprt
/// whenever we need to draw instead of calling `drawFrame` directly.
const must_draw_from_app_thread =
    if (@hasDecl(apprt.App, "must_draw_from_app_thread"))
        apprt.App.must_draw_from_app_thread
    else
        false;

/// The type used for sending messages to the IO thread. For now this is
/// hardcoded with a capacity. We can make this a comptime parameter in
/// the future if we want it configurable.
pub const Mailbox = BlockingQueue(rendererpkg.Message, 64);

/// Allocator used for some state
alloc: std.mem.Allocator,

/// The main event loop for the application. The user data of this loop
/// is always the allocator used to create the loop. This is a convenience
/// so that users of the loop always have an allocator.
loop: xev.Loop,

/// This can be used to wake up the renderer and force a render safely from
/// any thread.
wakeup: xev.Async,
wakeup_c: xev.Completion = .{},

/// Set by the IO thread's output-driven render requests while a `wakeup` is
/// on its way, cleared at the top of `wakeupCallback` (T3061). Termio points
/// at this field, so like `wakeup` it must be reached through the owning
/// Surface's thread, never a copy.
wakeup_pending: wake_coalesce.Pending = .init(false),

/// This can be used to stop the renderer on the next loop iteration.
stop: xev.Async,
stop_c: xev.Completion = .{},

/// The timer used for rendering
render_h: xev.Timer,
render_c: xev.Completion = .{},

/// The timer used for draw calls. Draw calls don't update from the
/// terminal state so they're much cheaper. They're used for animation
/// and are paused when the terminal is not focused.
draw_h: xev.Timer,
draw_c: xev.Completion = .{},
draw_active: bool = false,

/// This async is used to force a draw immediately. This does not
/// coalesce like the wakeup does.
draw_now: xev.Async,
draw_now_c: xev.Completion = .{},

/// The timer that releases what the swap-chain frames hold once the
/// surface has stopped drawing (`Renderer.releaseIdleFrames`). Armed by
/// rendering, so a surface that is sitting still has no timer running.
idle_h: xev.Timer,
idle_c: xev.Completion = .{},

/// Notified by the renderer when a frame takes resources back after a
/// release, from whichever thread drew it, to start `idle_h`.
idle_arm: xev.Async,
idle_arm_c: xev.Completion = .{},

/// The timer used for cursor blinking
cursor_h: xev.Timer,
cursor_c: xev.Completion = .{},
cursor_c_cancel: xev.Completion = .{},

/// Retries the rebuild of a lost graphics device (T1690) on the backoff
/// the renderer asks for, so an idle pane whose device vanished comes back
/// without waiting for output or a keypress to trigger a draw.
recover_h: xev.Timer,
recover_c: xev.Completion = .{},
recover_armed: bool = false,

/// Comes back once a pane's size has held still to draw the frame that gives
/// back GPU storage a larger size left behind (T2974): an idle pane draws
/// nothing on its own, so without it a pane once maximized kept that memory
/// until its next output.
trim_h: xev.Timer,
trim_c: xev.Completion = .{},

/// Collects a Win32 pane thumbnail whose GPU readback a frame started
/// (T2930): the pixels arrive a millisecond or two after the frame, and an
/// idle pane draws no next frame to pick them up.
snap_h: xev.Timer,
snap_c: xev.Completion = .{},

/// The surface we're rendering to.
surface: *apprt.Surface,

/// The underlying renderer implementation.
renderer: *rendererpkg.Renderer,

/// Pointer to the shared state that is used to generate the final render.
state: *rendererpkg.State,

/// The mailbox that can be used to send this thread messages. Note
/// this is a blocking queue so if it is full you will get errors (or block).
mailbox: *Mailbox,

/// Mailbox to send messages to the app thread
app_mailbox: App.Mailbox,

/// Configuration we need derived from the main config.
config: DerivedConfig,

/// Set by anything that asks for a frame for a reason the render state cannot
/// see (T1935): a mailbox message (resize, focus, config, colors, ...), or an
/// apprt that knows its pixels are gone (WM_PAINT). While it is false, a
/// wakeup whose frame changed nothing is not presented.
force_frame: std.atomic.Value(bool) = .init(true),

/// When this thread last presented. Bounds how long an unchanged frame can be
/// skipped, so an input the change test does not know about can leave the
/// screen stale for at most `max_skip_ns` (`released_max_skip_ns` while the
/// frames are released, T3112), never until the next change.
last_present: ?std.time.Instant = null,

/// When this thread last built a frame (`updateFrame`), presented or not. The
/// low-power cap (T1951) is measured from here, so a pane whose output changes
/// nothing on screen - a title spinner - still builds at most at the cap.
last_build: ?std.time.Instant = null,

/// How much anybody is looking at this pane's window (T3761): output-driven
/// frames of a pane outside the window in use wait for `pace_cap.capMs`.
/// Full until the apprt says otherwise, so an apprt that never sends `.pace`
/// (macOS today) renders exactly as before.
pace: pace_cap.Pace = .full,

flags: packed struct {
    /// This is true when a blinking cursor should be visible and false
    /// when it should not be visible. This is toggled on a timer by the
    /// thread automatically.
    cursor_blink_visible: bool = false,

    /// This is true when the inspector is active.
    has_inspector: bool = false,

    /// This is true when the view is visible. This is used to determine
    /// if we should be rendering or not.
    visible: bool = true,

    /// True when the terminal changed while the view was hidden, so its
    /// frame data is out of date: the next time it shows, rebuild it once
    /// before drawing (see `renderCallback`).
    frame_stale: bool = false,

    /// This is true when the view is focused. This defaults to true
    /// and it is up to the apprt to set the correct value.
    focused: bool = true,
} = .{},

pub const DerivedConfig = struct {
    custom_shader_animation: configpkg.CustomShaderAnimation,

    pub fn init(config: *const configpkg.Config) DerivedConfig {
        return .{
            .custom_shader_animation = config.@"custom-shader-animation",
        };
    }
};

/// Initialize the thread. This does not START the thread. This only sets
/// up all the internal state necessary prior to starting the thread. It
/// is up to the caller to start the thread with the threadMain entrypoint.
pub fn init(
    alloc: Allocator,
    config: *const configpkg.Config,
    surface: *apprt.Surface,
    renderer_impl: *rendererpkg.Renderer,
    state: *rendererpkg.State,
    app_mailbox: App.Mailbox,
) !Thread {
    // Create our event loop.
    var loop = try xev.Loop.init(.{});
    errdefer loop.deinit();

    // This async handle is used to "wake up" the renderer and force a render.
    var wakeup_h = try xev.Async.init();
    errdefer wakeup_h.deinit();

    // This async handle is used to stop the loop and force the thread to end.
    var stop_h = try xev.Async.init();
    errdefer stop_h.deinit();

    // The primary timer for rendering.
    var render_h = try xev.Timer.init();
    errdefer render_h.deinit();

    // Draw timer, see comments.
    var draw_h = try xev.Timer.init();
    errdefer draw_h.deinit();

    // Draw now async, see comments.
    var draw_now = try xev.Async.init();
    errdefer draw_now.deinit();

    // Setup a timer for blinking the cursor
    var cursor_timer = try xev.Timer.init();
    errdefer cursor_timer.deinit();

    // Lost-device rebuild retries (T1690).
    var recover_h = try xev.Timer.init();
    errdefer recover_h.deinit();

    // Grow-only storage trims (T2974).
    var trim_h = try xev.Timer.init();
    errdefer trim_h.deinit();
    // Thumbnail readback collects (T2930).
    var snap_h = try xev.Timer.init();
    errdefer snap_h.deinit();
    // Timer for releasing idle frame resources, see comments.
    var idle_h = try xev.Timer.init();
    errdefer idle_h.deinit();
    var idle_arm = try xev.Async.init();
    errdefer idle_arm.deinit();

    // The mailbox for messaging this thread
    var mailbox = try Mailbox.create(alloc);
    errdefer mailbox.destroy(alloc);

    return .{
        .alloc = alloc,
        .config = .init(config),
        .loop = loop,
        .wakeup = wakeup_h,
        .stop = stop_h,
        .render_h = render_h,
        .draw_h = draw_h,
        .draw_now = draw_now,
        .cursor_h = cursor_timer,
        .recover_h = recover_h,
        .trim_h = trim_h,
        .snap_h = snap_h,
        .idle_h = idle_h,
        .idle_arm = idle_arm,
        .surface = surface,
        .renderer = renderer_impl,
        .state = state,
        .mailbox = mailbox,
        .app_mailbox = app_mailbox,
    };
}

/// Clean up the thread. This is only safe to call once the thread
/// completes executing; the caller must join prior to this.
pub fn deinit(self: *Thread) void {
    self.stop.deinit();
    self.wakeup.deinit();
    self.render_h.deinit();
    self.draw_h.deinit();
    self.draw_now.deinit();
    self.cursor_h.deinit();
    self.recover_h.deinit();
    self.trim_h.deinit();
    self.snap_h.deinit();
    self.idle_h.deinit();
    self.idle_arm.deinit();
    self.loop.deinit();

    // Nothing can possibly access the mailbox anymore, destroy it.
    destroyMailbox(self.mailbox, self.alloc);
}

/// Destroy a renderer mailbox nobody will drain again, freeing the payload
/// of every message still queued (a `change_config`, a `pane_backdrop`
/// slice) without acting on it. Destroying the queue alone frees only the
/// queue, so a message that landed after the last drain leaked (T3009).
fn destroyMailbox(mailbox: *Mailbox, alloc: Allocator) void {
    while (mailbox.pop()) |msg| msg.deinit();
    mailbox.destroy(alloc);
}

test "destroying the mailbox frees the payloads still queued in it" {
    const testing = std.testing;
    const alloc = testing.allocator;

    const mailbox = try Mailbox.create(alloc);
    const data = try alloc.alloc(u8, 4 * 2 * 2);
    @memset(data, 0);
    try testing.expect(mailbox.push(.{ .pane_backdrop = .{
        .alloc = alloc,
        .data = data,
        .width = 2,
        .height = 2,
        .opacity = 1,
    } }, .{ .instant = {} }) > 0);
    try testing.expect(mailbox.push(.{ .inspector = true }, .{ .instant = {} }) > 0);

    // std.testing.allocator fails the test if the backdrop slice leaked.
    destroyMailbox(mailbox, alloc);
}

/// The main entrypoint for the thread.
pub fn threadMain(self: *Thread) void {
    // Call child function so we can use errors...
    self.threadMain_() catch |err| {
        // In the future, we should expose this on the thread struct.
        log.warn("error in renderer err={}", .{err});
    };
}

fn threadMain_(self: *Thread) !void {
    defer log.debug("renderer thread exited", .{});

    // Right now, on Darwin, `std.Thread.setName` can only name the current
    // thread, and we have no way to get the current thread from within it,
    // so instead we use this code to name the thread instead.
    if (builtin.os.tag.isDarwin()) {
        internal_os.macos.pthread_setname_np(&"renderer".*);
    }

    // Setup our crash metadata
    crash.sentry.thread_state = .{
        .type = .renderer,
        .surface = self.renderer.surface_mailbox.surface,
    };
    defer crash.sentry.thread_state = null;

    // Setup our thread QoS
    self.setQosClass();

    // Run our loop start/end callbacks if the renderer cares.
    const has_loop = @hasDecl(rendererpkg.Renderer, "loopEnter");
    if (has_loop) try self.renderer.loopEnter(self);
    defer if (has_loop) self.renderer.loopExit();

    // Run our thread start/end callbacks. This is important because some
    // renderers have to do per-thread setup. For example, OpenGL has to set
    // some thread-local state since that is how it works.
    try self.renderer.threadEnter(self.surface);
    defer self.renderer.threadExit();

    // Start the async handlers
    self.wakeup.wait(&self.loop, &self.wakeup_c, Thread, self, wakeupCallback);
    if (std.process.hasNonEmptyEnvVarConstant("GHOZTTY_PERF")) {
        log.info("perf wakeup waiter registered instance={*}", .{&self.wakeup});
    }
    self.stop.wait(&self.loop, &self.stop_c, Thread, self, stopCallback);
    self.draw_now.wait(&self.loop, &self.draw_now_c, Thread, self, drawNowCallback);
    self.idle_arm.wait(&self.loop, &self.idle_arm_c, Thread, self, idleArmCallback);

    // Send an initial wakeup message so that we render right away.
    try self.wakeup.notify();

    // Start blinking the cursor.
    self.cursor_h.run(
        &self.loop,
        &self.cursor_c,
        cursorBlinkInterval(),
        Thread,
        self,
        cursorTimerCallback,
    );

    // Start the draw timer
    self.syncDrawTimer();

    // Run
    log.debug("starting renderer thread", .{});
    defer log.debug("starting renderer thread shutdown", .{});
    _ = try self.loop.run(.until_done);
}

fn setQosClass(self: *const Thread) void {
    // Thread QoS classes are only relevant on macOS.
    if (comptime !builtin.target.os.tag.isDarwin()) return;

    const class: internal_os.macos.QosClass = class: {
        // If we aren't visible (our view is fully occluded) then we
        // always drop our rendering priority down because it's just
        // mostly wasted work.
        //
        // The renderer itself should be doing this as well (for example
        // Metal will stop our DisplayLink) but this also helps with
        // general forced updates and CPU usage i.e. a rebuild cells call.
        if (!self.flags.visible) break :class .utility;

        // If we're not focused, but we're visible, then we set a higher
        // than default priority because framerates still matter but it isn't
        // as important as when we're focused.
        if (!self.flags.focused) break :class .user_initiated;

        // We are focused and visible, we are the definition of user interactive.
        break :class .user_interactive;
    };

    if (internal_os.macos.setQosClass(class)) {
        log.debug("thread QoS class set class={}", .{class});
    } else |err| {
        log.warn("error setting QoS class err={}", .{err});
    }
}

fn syncDrawTimer(self: *Thread) void {
    skip: {
        // If our renderer supports animations and has them, then we
        // can apply draw timer based on custom shader animation configuration.
        if (@hasDecl(rendererpkg.Renderer, "hasAnimations") and
            self.renderer.hasAnimations())
        {
            // If our config says to always animate, we do so.
            switch (self.config.custom_shader_animation) {
                // Always animate
                .always => break :skip,
                // Only when focused
                .true => if (self.flags.focused) break :skip,
                // Never animate
                .false => {},
            }
        }

        // We're skipping the draw timer. Stop it on the next iteration.
        self.draw_active = false;
        return;
    }

    // Set our active state so it knows we're running. We set this before
    // even checking the active state in case we have a pending shutdown.
    self.draw_active = true;

    // If our draw timer is already active, then we don't have to do anything.
    if (self.draw_c.state() == .active) return;

    // Start the timer which loops
    self.draw_h.run(
        &self.loop,
        &self.draw_c,
        DRAW_INTERVAL,
        Thread,
        self,
        drawCallback,
    );
}

/// Drain the mailbox.
fn drainMailbox(self: *Thread) !void {
    // There's probably a more elegant way to do this...
    //
    // This is effectively an @autoreleasepool{} block, which we need in
    // order to ensure that autoreleased objects are properly released.
    const pool = if (builtin.os.tag.isDarwin())
        @import("objc").AutoreleasePool.init()
    else
        void;
    defer if (builtin.os.tag.isDarwin()) pool.deinit();

    while (self.mailbox.pop()) |message| {
        // A pane backdrop carries its whole RGBA slice (T2232): formatting it
        // wrote ~200 KB per message, so a Debug build's renderer fell behind
        // a burst of focus changes, the 64-deep mailbox filled, and the GUI
        // thread blocked in `push(.forever)` with IPC queued behind it.
        switch (message) {
            .pane_backdrop => |v| if (v) |b|
                log.debug("mailbox message=pane_backdrop {d}x{d} opacity={d:.2}", .{ b.width, b.height, b.opacity })
            else
                log.debug("mailbox message=pane_backdrop null", .{}),
            else => log.debug("mailbox message={}", .{message}),
        }
        // Every message forces the next frame past the present caps - except
        // the cursor-blink reset, which the IO thread sends for OUTPUT (at
        // most every 500 ms while output flows, `Termio.processOutputLocked`).
        // It is the output's own frame, not a reason to skip the cap: forced,
        // it put two extra frames a second on every capped pane (T3761). The
        // cursor it shows is a pixel change, so that frame presents anyway.
        if (std.meta.activeTag(message) != .reset_cursor_blink) self.force_frame.store(true, .release);
        switch (message) {
            .crash => @panic("crash request, crashing intentionally"),

            .visible => |v| visible: {
                // If our state didn't change we do nothing.
                if (self.flags.visible == v) break :visible;

                // Set our visible state
                self.flags.visible = v;

                // Visibility affects our QoS class
                self.setQosClass();

                // Becoming visible does not draw here (T2046). Our only
                // caller, `wakeupCallback`, renders as soon as the mailbox is
                // drained, and every message forces that frame (above). A
                // draw from inside the drain presented the frame data the
                // pane had while hidden, before the `.resize` queued behind
                // this message: a tab shown after a window resize put one
                // frame at its OLD size on screen first, and the resize
                // wait was answered late by the real one.
                //
                // That same post-drain render is also what catches the frame
                // data up when `frame_stale` says the pane changed while
                // hidden (`renderCallback` skips building while hidden; Mac
                // 68a8344f0 rebuilt here instead, which would reintroduce the
                // T2046 old-size frame).

                // Notify the renderer so it can update any state. The
                // renderer itself draws nothing while it believes it is
                // hidden (6bd6fe7fb), so this comes before the post-drain
                // render that shows us again.
                self.renderer.setVisible(v);

                // Note that we're explicitly today not stopping any
                // cursor timers, draw timers, etc. These things have very
                // little resource cost and properly maintaining their active
                // state across different transitions is going to be bug-prone,
                // so its easier to just let them keep firing and have them
                // check the visible state themselves to control their behavior.
            },

            .focus => |v| focus: {
                // If our state didn't change we do nothing.
                if (self.flags.focused == v) break :focus;

                // Set our state
                self.flags.focused = v;

                // Focus affects our QoS class
                self.setQosClass();

                // Set it on the renderer
                try self.renderer.setFocus(v);

                // We always resync our draw timer (may disable it)
                self.syncDrawTimer();

                if (!v) {
                    // If we're not focused, then we stop the cursor blink
                    if (self.cursor_c.state() == .active and
                        self.cursor_c_cancel.state() == .dead)
                    {
                        self.cursor_h.cancel(
                            &self.loop,
                            &self.cursor_c,
                            &self.cursor_c_cancel,
                            void,
                            null,
                            cursorCancelCallback,
                        );
                    }
                } else {
                    // If we're focused, we immediately show the cursor again
                    // and then restart the timer.
                    if (self.cursor_c.state() != .active) {
                        self.flags.cursor_blink_visible = true;
                        self.cursor_h.run(
                            &self.loop,
                            &self.cursor_c,
                            cursorBlinkInterval(),
                            Thread,
                            self,
                            cursorTimerCallback,
                        );
                    }
                }
            },

            // The forced frame every message earns (above) is the catch-up
            // when the pace rises: output held for the old cap draws now.
            .pace => |p| self.pace = p,

            .reset_cursor_blink => {
                self.flags.cursor_blink_visible = true;
                if (self.cursor_c.state() == .active) {
                    self.cursor_h.reset(
                        &self.loop,
                        &self.cursor_c,
                        &self.cursor_c_cancel,
                        cursorBlinkInterval(),
                        Thread,
                        self,
                        cursorTimerCallback,
                    );
                }
            },

            .font_grid => |grid| {
                self.renderer.setFontGrid(grid.grid);
                grid.set.deref(grid.old_key);
            },

            .resize => |v| self.renderer.setScreenSize(v),

            .change_config => |config| {
                defer config.alloc.destroy(config.thread);
                defer config.alloc.destroy(config.impl);
                try self.changeConfig(config.thread);
                try self.renderer.changeConfig(config.impl);

                // Stop and start the draw timer to capture the new
                // hasAnimations value.
                self.syncDrawTimer();
            },

            .search_viewport_matches => |v| {
                // Note we don't free the new value because we expect our
                // allocators to match.
                if (self.renderer.search_matches) |*m| m.arena.deinit();
                self.renderer.search_matches = v;
                self.renderer.search_matches_dirty = true;
            },

            .search_selected_match => |v| {
                // Note we don't free the new value because we expect our
                // allocators to match.
                if (self.renderer.search_selected_match) |*m| m.arena.deinit();
                self.renderer.search_selected_match = v;
                self.renderer.search_matches_dirty = true;
            },

            .min_contrast => |v| self.renderer.setMinContrast(v),

            .pane_backdrop => |v| if (@hasDecl(rendererpkg.Renderer, "setPaneBackdrop")) {
                try self.renderer.setPaneBackdrop(v);
            } else if (v) |b| b.alloc.free(b.data),

            .inspector => |v| {
                self.flags.has_inspector = v;
            },

            .macos_display_id => |v| {
                if (@hasDecl(rendererpkg.Renderer, "setMacOSDisplayID")) {
                    try self.renderer.setMacOSDisplayID(v);
                }
            },
        }
    }
}

fn changeConfig(self: *Thread, config: *const DerivedConfig) !void {
    self.config = config.*;
}

/// Trigger a draw. This will not update frame data or anything, it will
/// just trigger a draw/paint.
fn drawFrame(self: *Thread, now: bool) void {
    // If we're invisible, we do not draw.
    if (!self.flags.visible) return;

    // If the renderer is managing a vsync on its own, we only draw
    // when we're forced to via `now`.
    if (!now and self.renderer.hasVsync()) return;

    if (must_draw_from_app_thread) {
        _ = self.app_mailbox.push(
            .{ .redraw_surface = self.surface },
            .{ .instant = {} },
        );
    } else {
        self.renderer.drawFrame(false) catch |err|
            log.warn("error drawing err={}", .{err});
        self.recoverLostContext();
        self.armStorageTrim();
        self.armHeroSnapCollect();
    }
}

/// After a frame that started a thumbnail readback (T2930), come back for
/// the pixels. One timer at a time; a frame drawn before it fires collects
/// them itself, and the timer then finds nothing to do.
fn armHeroSnapCollect(self: *Thread) void {
    if (comptime !@hasDecl(rendererpkg.Renderer, "heroSnapCollectInMs")) return;
    if (self.snap_c.state() == .active) return;
    const ms = self.renderer.heroSnapCollectInMs() orelse return;
    self.snap_h.run(&self.loop, &self.snap_c, ms, Thread, self, heroSnapCallback);
}

fn heroSnapCallback(
    self_: ?*Thread,
    _: *xev.Loop,
    _: *xev.Completion,
    r: xev.Timer.RunError!void,
) xev.CallbackAction {
    _ = r catch return .disarm;
    const t = self_ orelse return .disarm;
    if (comptime !@hasDecl(rendererpkg.Renderer, "heroSnapCollect")) return .disarm;
    if (t.renderer.heroSnapCollect()) {
        // The capture was superseded or failed and the request is still
        // there: a frame starts it again.
        t.force_frame.store(true, .release);
        t.wakeup.notify() catch {};
        return .disarm;
    }
    // Not ready yet: look again. Rearming from inside the callback is the
    // libxev shape for a repeating timer.
    if (t.renderer.heroSnapCollectInMs()) |ms| {
        t.snap_h.run(&t.loop, &t.snap_c, ms, Thread, t, heroSnapCallback);
    }
    return .disarm;
}

/// After a frame, come back once the size has settled if the renderer says
/// some grow-only storage is bigger than the pane needs (T2974). One timer at
/// a time: a frame drawn before it fires changes nothing it depends on, and
/// the frame it forces re-arms it when a try is still owed.
fn armStorageTrim(self: *Thread) void {
    if (comptime !@hasDecl(rendererpkg.Renderer, "storageTrimInMs")) return;
    if (self.trim_c.state() == .active) return;
    const ms = self.renderer.storageTrimInMs() orelse return;
    self.trim_h.run(&self.loop, &self.trim_c, ms, Thread, self, trimCallback);
}

fn trimCallback(
    self_: ?*Thread,
    _: *xev.Loop,
    _: *xev.Completion,
    r: xev.Timer.RunError!void,
) xev.CallbackAction {
    _ = r catch return .disarm;
    const t = self_ orelse return .disarm;
    // A forced frame: nothing in the render state changed, and the trim is
    // the reason to present. `wakeup` so the frame is built first.
    t.force_frame.store(true, .release);
    t.wakeup.notify() catch {};
    return .disarm;
}

/// If the frame just drawn found the graphics device gone (T1690), rebuild
/// the renderer's GPU state now or arm the retry timer for when the backoff
/// allows. A no-op for a renderer that cannot report a lost device.
fn recoverLostContext(self: *Thread) void {
    if (comptime !@hasDecl(rendererpkg.Renderer, "recoverLostContext")) return;

    // A retry is already scheduled; it will come back on its own.
    if (self.recover_armed) return;

    switch (self.renderer.recoverLostContext()) {
        .none => {},

        // Draw the pane from scratch in the new context. `wakeup` rather
        // than a direct draw so the frame state is rebuilt first.
        .recovered => self.wakeup.notify() catch {},

        .pending => |ms| {
            self.recover_armed = true;
            self.recover_h.run(
                &self.loop,
                &self.recover_c,
                @max(ms, 1),
                Thread,
                self,
                recoverCallback,
            );
        },
    }
}

fn recoverCallback(
    self_: ?*Thread,
    _: *xev.Loop,
    _: *xev.Completion,
    r: xev.Timer.RunError!void,
) xev.CallbackAction {
    _ = r catch return .disarm;
    const t = self_ orelse return .disarm;
    t.recover_armed = false;
    t.recoverLostContext();
    return .disarm;
}

/// Env-gated telemetry (GHOZTTY_PERF): count wakeupCallback firings per
/// second so wakeup delivery problems (e.g. the win32 T40 lost-notify
/// bug) are visible next to the fps counter in OpenGL.drawFrameEnd.
const wakeup_telemetry = struct {
    threadlocal var enabled: ?bool = null;
    threadlocal var window_start: ?std.time.Instant = null;
    threadlocal var count: u32 = 0;

    fn hit() void {
        const on = enabled orelse on: {
            const on = std.process.hasNonEmptyEnvVarConstant("GHOZTTY_PERF");
            enabled = on;
            break :on on;
        };
        if (!on) return;
        count += 1;
        const now = std.time.Instant.now() catch return;
        const start = window_start orelse {
            window_start = now;
            return;
        };
        const elapsed = now.since(start);
        if (elapsed >= std.time.ns_per_s) {
            log.info("perf wakeups_per_s={d}", .{
                @as(u64, count) * std.time.ns_per_s / @max(elapsed, 1),
            });
            window_start = now;
            count = 0;
        }
    }
};

fn wakeupCallback(
    self_: ?*Thread,
    _: *xev.Loop,
    _: *xev.Completion,
    r: xev.Async.WaitError!void,
) xev.CallbackAction {
    _ = r catch |err| {
        log.err("error in wakeup err={}", .{err});
        return .rearm;
    };

    const t = self_.?;
    // The coalescing flag (T3061) is NOT cleared here: `renderCallback`
    // clears it when a frame is actually built (T3298). A pane that is not
    // drawing - hidden, or holding output for its pace cap - leaves it set,
    // so the output it keeps parsing stops waking this thread once per batch
    // only to return without a frame. Every wakeup that is not output-driven
    // (visibility, resize, focus, the pace timer) still reaches us directly.
    wakeup_telemetry.hit();
    // T2788: when a woken frame starts, on the Win32 resize trace.
    if (comptime @hasField(rendererpkg.Renderer, "api")) {
        if (comptime @hasDecl(@FieldType(rendererpkg.Renderer, "api"), "traceStage")) t.renderer.api.traceStage("wake");
    }

    // When we wake up, we check the mailbox. Mailbox producers should
    // wake up our thread after publishing.
    t.drainMailbox() catch |err|
        log.err("error draining mailbox err={}", .{err});

    // A hidden pane draws nothing, but its hidden release may still owe work
    // that had to wait for another thread (Win32 window presenter, T3092).
    if (comptime @hasField(rendererpkg.Renderer, "api")) {
        if (comptime @hasDecl(@FieldType(rendererpkg.Renderer, "api"), "hiddenWake")) {
            if (!t.flags.visible) t.renderer.api.hiddenWake();
        }
    }

    // In low-power mode (T1951), and in a window nobody is using (T3761),
    // output inside the pane's present cap waits for the cap rather than
    // building a frame now: the timer below renders once with everything that
    // arrived in between. A forced frame (resize, focus, config, a repaint)
    // goes straight through.
    if (t.paceDelayMs()) |ms| {
        if (t.render_c.state() != .active) {
            t.render_h.run(&t.loop, &t.render_c, ms, Thread, t, renderCallback);
        }
        return .rearm;
    }

    // Render immediately
    _ = renderCallback(t, undefined, undefined, {});

    // The below is not used anymore but if we ever want to introduce
    // a configuration to introduce a delay to coalesce renders, we can
    // use this.
    //
    // // If the timer is already active then we don't have to do anything.
    // if (t.render_c.state() == .active) return .rearm;
    //
    // // Timer is not active, let's start it
    // t.render_h.run(
    //     &t.loop,
    //     &t.render_c,
    //     10,
    //     Thread,
    //     t,
    //     renderCallback,
    // );

    return .rearm;
}

fn drawNowCallback(
    self_: ?*Thread,
    _: *xev.Loop,
    _: *xev.Completion,
    r: xev.Async.WaitError!void,
) xev.CallbackAction {
    _ = r catch |err| {
        log.err("error in draw now err={}", .{err});
        return .rearm;
    };

    // Draw immediately
    const t = self_.?;
    t.drawFrame(true);

    return .rearm;
}

fn drawCallback(
    self_: ?*Thread,
    _: *xev.Loop,
    _: *xev.Completion,
    r: xev.Timer.RunError!void,
) xev.CallbackAction {
    _ = r catch unreachable;
    const t: *Thread = self_ orelse {
        // This shouldn't happen so we log it.
        log.warn("render callback fired without data set", .{});
        return .disarm;
    };

    // Draw
    t.drawFrame(false);

    // Only continue if we're still active
    if (t.draw_active) {
        t.draw_h.run(&t.loop, &t.draw_c, DRAW_INTERVAL, Thread, t, drawCallback);
    }

    return .disarm;
}

fn renderCallback(
    self_: ?*Thread,
    _: *xev.Loop,
    _: *xev.Completion,
    r: xev.Timer.RunError!void,
) xev.CallbackAction {
    _ = r catch unreachable;
    const t: *Thread = self_ orelse {
        // This shouldn't happen so we log it.
        log.warn("render callback fired without data set", .{});
        return .disarm;
    };

    // Hidden (window covered, minimized, on another Space, app hidden):
    // nothing draws, so building frame data nobody sees — cells, the link
    // scan of the whole screen — is wasted, and a busy program in a hidden
    // pane would pay it for every burst of output. Remember the frame is
    // out of date and catch up once, when the view shows (`.visible`).
    // The terminal itself (the IO thread) is unaffected. Checked before
    // `last_build` so a skipped build does not count as one for the
    // low-power cap (T1951).
    if (!t.flags.visible) {
        t.flags.frame_stale = true;
        return .disarm;
    }
    t.flags.frame_stale = false;

    // A frame is being built: clear the output-wakeup flag BEFORE the frame
    // reads the terminal (T3061's contract, moved here by T3298). Output
    // parsed from here on notifies again, so its frame is never lost. Left
    // set while hidden (above) and while a paced wakeup waits for its timer:
    // `.visible` and the timer each arrive by their own wakeup and come
    // through here, so the flag cannot outlive the pane's next frame.
    wake_coalesce.consume(&t.wakeup_pending);

    t.last_build = std.time.Instant.now() catch null;

    // Update our frame data
    t.renderer.updateFrame(
        t.state,
        t.flags.cursor_blink_visible,
    ) catch |err|
        log.warn("error rendering err={}", .{err});

    // The blink timer stops while the cursor cannot blink (T2970); this
    // frame may be the one where a program turned blinking (or the cursor)
    // back on.
    if (cursorBlinkWanted(blinkMattersOf(t), t.flags.focused)) t.startCursorBlink();

    // A prompt redraw held back until the shell's output goes quiet
    // (`Terminal.flags.awaiting_prompt_redraw`) needs another look once it
    // has, whether or not more output wakes us.
    const holding = holding: {
        t.state.mutex.lock();
        defer t.state.mutex.unlock();
        break :holding t.state.terminal.flags.awaiting_prompt_redraw and
            t.state.terminal.prompt_redraw_output != null;
    };
    if (holding and t.render_c.state() != .active) {
        t.render_h.run(&t.loop, &t.render_c, prompt_redraw_retry_ms, Thread, t, renderCallback);
    }

    // Present only what changed (T1935). Every chunk of output wakes this
    // thread, including a title change, and a frame for one put the same
    // pixels back on screen: twenty Claude panes animating their titles kept
    // their GL driver threads near half a core each.
    const now = std.time.Instant.now() catch null;
    if (!t.shouldPresent(now)) return .disarm;
    t.last_present = now;

    // Draw
    t.drawFrame(false);

    return .disarm;
}

/// How long to hold a frame woken by output, or null to build it now: the
/// low-power cap (T1951) and the window's pace (T3761), whichever is stricter.
fn paceDelayMs(t: *Thread) ?u64 {
    const cap = pace_cap.capMs(low_power.active(), t.flags.focused, t.pace) orelse return null;
    const forced = t.force_frame.load(.acquire);
    const since: ?u64 = since: {
        const l = t.last_build orelse break :since null;
        const n = std.time.Instant.now() catch break :since null;
        break :since n.since(l);
    };
    return pace_cap.deferMs(cap, forced, since);
}

/// How long an unchanged frame may go unpresented (T1935).
const max_skip_ns: u64 = 500 * std.time.ns_per_ms;

/// The same bound while the renderer's frames are released and the next
/// present would draw in full (T3112). At 500 ms a pane whose only output is
/// title changes redrew in full on every bound after an idle release, then
/// released again 3 s later - a release/redraw cycle every ~3.5 s that bought
/// nothing, since a title is not in the pane's pixels. The bound still exists
/// (an input the change test misses is stale for at most this long, not until
/// the next change); it is just priced for what a present costs here.
const released_max_skip_ns: u64 = 30 * std.time.ns_per_s;

/// Whether the frame `updateFrame` just built should be presented: it changed,
/// something forced it, or the last present is old enough that the safety
/// bound says to present anyway.
fn shouldPresent(t: *Thread, now: ?std.time.Instant) bool {
    const forced = t.force_frame.swap(false, .acq_rel);
    if (comptime !@hasField(rendererpkg.Renderer, "frame_changed")) return true;
    // In low-power mode an unfocused pane presents only what changed or was
    // forced: the safety bound is a frame nobody asked for (T1951).
    const bounded = low_power.safetyBound(low_power.active(), t.flags.focused);
    const changed = t.renderer.frame_changed;
    // Only the bound needs to know; a change or a force presents regardless.
    const released = !changed and !forced and releasedOf(t);
    const since: ?u64 = since: {
        const l = t.last_present orelse break :since null;
        const n = now orelse break :since null;
        break :since n.since(l);
    };
    return presentDecision(changed, forced, since, bounded, released);
}

/// Whether the renderer's next present is a full draw over released frames
/// (T3112). A renderer without the accessor never releases that way.
fn releasedOf(t: *Thread) bool {
    if (comptime !@hasDecl(rendererpkg.Renderer, "presentRedrawsReleased")) return false;
    return t.renderer.presentRedrawsReleased();
}

/// The pure half of `shouldPresent`. `since` is how long ago the last present
/// was, or null when nothing has presented yet or there is no clock.
fn presentDecision(
    changed: bool,
    forced: bool,
    since: ?u64,
    bounded: bool,
    released: bool,
) bool {
    if (changed or forced) return true;
    if (!bounded) return false;
    const s = since orelse return true;
    const bound = if (released) released_max_skip_ns else max_skip_ns;
    return s >= bound;
}

test "presentDecision: an unchanged frame is skipped, within the bound" {
    const testing = std.testing;
    // No time has passed, so only a change or a force presents.
    try testing.expect(!presentDecision(false, false, 0, true, false));
    try testing.expect(presentDecision(true, false, 0, true, false));
    try testing.expect(presentDecision(false, true, 0, true, false));
    // The bound passed: present anyway.
    try testing.expect(!presentDecision(false, false, max_skip_ns - 1, true, false));
    try testing.expect(presentDecision(false, false, max_skip_ns, true, false));
    // Nothing presented yet, or no clock: always present.
    try testing.expect(presentDecision(false, false, null, true, false));
    // Unbounded (a low-power unfocused pane, T1951): only change or force.
    try testing.expect(!presentDecision(false, false, null, false, false));
    try testing.expect(presentDecision(true, false, null, false, false));
    try testing.expect(presentDecision(false, true, null, false, false));
}

test "presentDecision: released frames stretch the safety bound (T3112)" {
    const testing = std.testing;
    // A title-only pane after an idle release: the 500 ms bound no longer
    // turns into a full draw ...
    try testing.expect(!presentDecision(false, false, max_skip_ns, true, true));
    try testing.expect(!presentDecision(false, false, released_max_skip_ns - 1, true, true));
    // ... but the bound still exists, just priced for a full draw.
    try testing.expect(presentDecision(false, false, released_max_skip_ns, true, true));
    // A change or a force still presents at once, and a first frame always.
    try testing.expect(presentDecision(true, false, 0, true, true));
    try testing.expect(presentDecision(false, true, 0, true, true));
    try testing.expect(presentDecision(false, false, null, true, true));
    // Unbounded stays unbounded.
    try testing.expect(!presentDecision(false, false, released_max_skip_ns, false, true));
    // The stretched bound is longer than an idle release cycle, or it would
    // buy nothing.
    try testing.expect(released_max_skip_ns > max_skip_ns + rendererpkg.Renderer.idle_release_ns);
}

/// What the renderer's last frame said about the blink phase showing
/// (T2970). A renderer without the field keeps the old always-blink timer.
fn blinkMattersOf(t: *const Thread) bool {
    if (comptime !@hasField(rendererpkg.Renderer, "cursor_blink_matters")) return true;
    return t.renderer.cursor_blink_matters;
}

/// Whether the blink timer should be running (T2970): only for a focused
/// pane whose cursor's phase can change the pixels.
fn cursorBlinkWanted(matters: bool, focused: bool) bool {
    return matters and focused;
}

test "cursorBlinkWanted: the timer runs only for a focused, blinking cursor" {
    const testing = std.testing;
    try testing.expect(cursorBlinkWanted(true, true));
    try testing.expect(!cursorBlinkWanted(false, true));
    try testing.expect(!cursorBlinkWanted(true, false));
    try testing.expect(!cursorBlinkWanted(false, false));
}

/// Start the blink timer if it is not already running or being canceled,
/// showing the cursor first, the way a focus gain does.
fn startCursorBlink(self: *Thread) void {
    if (self.cursor_c.state() == .active) return;
    if (self.cursor_c_cancel.state() != .dead) return;
    self.flags.cursor_blink_visible = true;
    self.cursor_h.run(
        &self.loop,
        &self.cursor_c,
        cursorBlinkInterval(),
        Thread,
        self,
        cursorTimerCallback,
    );
}

fn idleArmCallback(
    self_: ?*Thread,
    _: *xev.Loop,
    _: *xev.Completion,
    r: xev.Async.WaitError!void,
) xev.CallbackAction {
    _ = r catch |err| {
        log.err("error in idle arm err={}", .{err});
        return .rearm;
    };

    self_.?.armIdleTimer(rendererpkg.Renderer.idle_release_ns);
    return .rearm;
}

/// Start the idle-release timer if it is not already counting down.
fn armIdleTimer(self: *Thread, delay_ns: u64) void {
    if (self.idle_c.state() == .active) return;
    self.idle_h.run(
        &self.loop,
        &self.idle_c,
        // Round up so the check never lands just short of the deadline.
        delay_ns / std.time.ns_per_ms + 1,
        Thread,
        self,
        idleCallback,
    );
}

fn idleCallback(
    self_: ?*Thread,
    _: *xev.Loop,
    _: *xev.Completion,
    r: xev.Timer.RunError!void,
) xev.CallbackAction {
    _ = r catch return .disarm;
    const t: *Thread = self_ orelse return .disarm;

    // Still drawing: look again when the remaining quiet time is up.
    // Otherwise the frames are released (or there is nothing to release)
    // and the next render re-arms us.
    if (t.renderer.releaseIdleFrames()) |remaining| {
        t.idle_h.run(
            &t.loop,
            &t.idle_c,
            remaining / std.time.ns_per_ms + 1,
            Thread,
            t,
            idleCallback,
        );
    }

    return .disarm;
}

fn cursorTimerCallback(
    self_: ?*Thread,
    _: *xev.Loop,
    _: *xev.Completion,
    r: xev.Timer.RunError!void,
) xev.CallbackAction {
    _ = r catch |err| switch (err) {
        // This is sent when our timer is canceled. That's fine.
        error.Canceled => return .disarm,

        else => {
            log.warn("error in cursor timer callback err={}", .{err});
            unreachable;
        },
    };

    const t: *Thread = self_ orelse {
        // This shouldn't happen so we log it.
        log.warn("render callback fired without data set", .{});
        return .disarm;
    };

    // A cursor whose phase cannot show (steady, hidden by the program, off
    // screen) needs no blink: stop the timer instead of waking a frame of
    // identical pixels 1.67 times a second (T2970). `renderCallback` restarts
    // it the moment a frame finds a blinking cursor again. The phase is left
    // visible so the restart begins on the "on" half, as a focus gain does.
    if (!cursorBlinkWanted(blinkMattersOf(t), t.flags.focused)) {
        t.flags.cursor_blink_visible = true;
        return .disarm;
    }

    t.flags.cursor_blink_visible = !t.flags.cursor_blink_visible;
    t.wakeup.notify() catch {};

    t.cursor_h.run(
        &t.loop,
        &t.cursor_c,
        cursorBlinkInterval(),
        Thread,
        t,
        cursorTimerCallback,
    );
    return .disarm;
}

fn cursorCancelCallback(
    _: ?*void,
    _: *xev.Loop,
    _: *xev.Completion,
    r: xev.Timer.CancelError!void,
) xev.CallbackAction {
    // This makes it easier to work across platforms where different platforms
    // support different sets of errors, so we just unify it.
    const CancelError = xev.Timer.CancelError || error{
        Canceled,
        NotFound,
        Unexpected,
    };

    _ = r catch |err| switch (@as(CancelError, @errorCast(err))) {
        error.Canceled => {}, // success
        error.NotFound => {}, // completed before it could cancel
        else => {
            log.warn("error in cursor cancel callback err={}", .{err});
            unreachable;
        },
    };

    return .disarm;
}

// fn prepFrameCallback(h: *libuv.Prepare) void {
//     _ = h;
//
//     tracy.frameMark();
// }

fn stopCallback(
    self_: ?*Thread,
    _: *xev.Loop,
    _: *xev.Completion,
    r: xev.Async.WaitError!void,
) xev.CallbackAction {
    _ = r catch unreachable;
    self_.?.loop.stop();
    return .disarm;
}

/// Returns the interval for the blinking cursor in milliseconds.
fn cursorBlinkInterval() u64 {
    if (std.valgrind.runningOnValgrind() > 0) {
        // If we're running under Valgrind, the cursor blink adds enough
        // churn that it makes some stalls annoying unless you're on a
        // super powerful computer, so we delay it.
        //
        // This is a hack, we should change some of our cursor timer
        // logic to be more efficient:
        // https://github.com/ghostty-org/ghostty/issues/8003
        return CURSOR_BLINK_INTERVAL * 5;
    }

    return CURSOR_BLINK_INTERVAL;
}
