//! What a viewer pane does when a process its page runs in dies (T3107, port of
//! Mac 6c854957d `ViewerView.webViewWebContentProcessDidTerminate`). No OS
//! imports, so its unit tests run in every app-runtime lane.
//!
//! WebView2 reports it as `ProcessFailed`. Before this nothing subscribed, so a
//! pane whose renderer was killed (memory pressure, a page that ran itself into
//! the ground, a crash) stayed blank with `page_loaded` still true, and every
//! later render went to a dead page until the user reloaded by hand.
//!
//! - The page's own renderer exited: reload it - at most `restart_limit`
//!   times in `restart_window_ms`, so a page that kills its renderer on every
//!   load does not respawn one forever. Past the cap the pane says so (its
//!   error card) rather than staying blank.
//! - The page's renderer is only UNRESPONSIVE (T3147): a long script, a big
//!   render, a slow site. That is not a death - the page is alive and usually
//!   comes back by itself - so it spends nothing and the page is left alone.
//!   Before T3147 each report spent a restart like a crash. Mac never sees
//!   this (WebKit reports only a process that terminated). Measured on the
//!   box: WebView2 reports a hang ONCE, about 15 s after the page last failed
//!   to take input, and never again for that hang, so the report cannot say
//!   whether the hang is still going. `HangWatch` asks the page instead (a
//!   one-line script runs only once the page is free again). Only a page that
//!   has still not answered `hang_reload_ms` after the report is ended - its
//!   renderer, since a reload queues behind the stuck thread - and the exit
//!   that follows is an ordinary dead renderer above.
//! - The browser process exited (T3115): the controller AND the environment
//!   are gone with it, and a reload has nothing to run in. The pane rebuilds
//!   its web view on a fresh environment, out of the same budget, so a browser
//!   that dies on every start is not relaunched forever. Past the cap the pane
//!   says so. Mac has no counterpart (WebKit has no browser process); this is
//!   the Windows half of the same promise: a dead process never leaves a
//!   blank pane behind.
//! - Anything else (an iframe's renderer, the GPU or a utility process): the
//!   runtime recovers those itself and the page is still alive. Ignored.

const std = @import("std");

/// `COREWEBVIEW2_PROCESS_FAILED_KIND`, by ordinal.
pub const Kind = enum(u32) {
    browser_process_exited = 0,
    render_process_exited = 1,
    render_process_unresponsive = 2,
    frame_render_process_exited = 3,
    utility_process_exited = 4,
    sandbox_helper_process_exited = 5,
    gpu_process_exited = 6,
    ppapi_plugin_process_crashed = 7,
    ppapi_broker_process_crashed = 8,
    unknown_process_exited = 9,
    _,
};

/// Mac's `contentProcessRestartLimit` / `contentProcessRestartWindow`.
pub const restart_limit = 3;
pub const restart_window_ms: i64 = 60 * std.time.ms_per_s;

/// How long a page reported unresponsive is left alone before it is
/// reloaded (T3147), counted from the report - itself about 15 s after the
/// page stopped taking input.
pub const hang_reload_ms: u32 = 30 * std.time.ms_per_s;

pub const Action = enum {
    /// Load the page again.
    reload,
    /// The renderer died again inside the window: stop, and say so.
    capped,
    /// The browser process is gone: rebuild the web view on a new
    /// environment (T3115).
    restart_browser,
    /// The browser died again inside the window: stop, and say so.
    browser_gone,
    /// Not the page's process; the runtime handles it.
    ignore,
    /// The page is slow, not dead (T3147): leave it alone.
    wait,
};

/// The restarts spent inside the window, oldest first.
pub const Budget = struct {
    stamps: [restart_limit]i64 = @splat(0),
    len: usize = 0,

    /// Decide what one `ProcessFailed` means at `now_ms`, spending a restart
    /// when the answer is `reload`. `kind` null (the runtime would not say) is
    /// treated as the renderer: reloading a live page is harmless, leaving a
    /// dead one blank is the defect.
    pub fn decide(self: *Budget, kind: ?Kind, now_ms: i64) Action {
        const k = kind orelse .render_process_exited;
        const browser = switch (k) {
            .browser_process_exited => true,
            .render_process_exited => false,
            .render_process_unresponsive => return .wait,
            else => return .ignore,
        };
        self.expire(now_ms);
        if (self.len >= restart_limit) return if (browser) .browser_gone else .capped;
        self.stamps[self.len] = now_ms;
        self.len += 1;
        return if (browser) .restart_browser else .reload;
    }

    fn expire(self: *Budget, now_ms: i64) void {
        var keep: usize = 0;
        for (self.stamps[0..self.len]) |t| {
            if (now_ms - t > restart_window_ms) continue;
            self.stamps[keep] = t;
            keep += 1;
        }
        self.len = keep;
    }
};

pub fn kindFrom(raw: ?u32) ?Kind {
    return @enumFromInt(raw orelse return null);
}

/// Is a page that was reported unresponsive still hung (T3147)? The report
/// arms the watch and the pane sends the page a no-op script; the script's
/// completion is the answer, since it can only run once the page is free.
/// When the grace timer fires, a watch still armed is a page that never came
/// back.
pub const HangWatch = struct {
    armed: bool = false,

    /// An unresponsive report. True: start the check (ping + timer). False:
    /// one is already running for this hang.
    pub fn reported(self: *HangWatch) bool {
        if (self.armed) return false;
        self.armed = true;
        return true;
    }

    /// The page ran the ping, or loaded again: it is not hung.
    pub fn answered(self: *HangWatch) void {
        self.armed = false;
    }

    /// The grace timer fired. True: the page never answered - end it.
    pub fn due(self: *HangWatch) bool {
        defer self.armed = false;
        return self.armed;
    }
};

/// When a `reload` actually runs (T3146, PA-V28). A pane nobody can see - a
/// background tab, a minimized window - whose renderer was killed (usually by
/// memory pressure) has no use for a new one until it is shown; reloading
/// straight away re-commits the very memory the kill reclaimed. So a hidden
/// pane OWES the reload and pays it on show, once, however many deaths landed
/// meanwhile. A page that loads by some other road first (a navigation, a
/// re-render that went through a full load) has paid the debt already.
pub const ReloadGate = struct {
    owed: bool = false,

    /// A `reload` was decided. True: reload now. False: owed until shown.
    pub fn failed(self: *ReloadGate, visible: bool) bool {
        if (visible) {
            self.owed = false;
            return true;
        }
        self.owed = true;
        return false;
    }

    /// The pane was shown. True: pay the owed reload now.
    pub fn shown(self: *ReloadGate) bool {
        defer self.owed = false;
        return self.owed;
    }

    /// A page finished loading: nothing is owed any more.
    pub fn loaded(self: *ReloadGate) void {
        self.owed = false;
    }
};

const testing = std.testing;

test "viewer_process: a visible pane reloads a dead renderer at once (T3146)" {
    var g: ReloadGate = .{};
    try testing.expect(g.failed(true));
    try testing.expect(!g.owed);
    try testing.expect(!g.shown());
}

test "viewer_process: a hidden pane owes the reload and pays it once on show (T3146)" {
    var g: ReloadGate = .{};
    try testing.expect(!g.failed(false));
    // A second death while still hidden is still the one reload.
    try testing.expect(!g.failed(false));
    try testing.expect(g.shown());
    // Shown again later: nothing left to pay.
    try testing.expect(!g.shown());
}

test "viewer_process: a page that loads while hidden clears the owed reload (T3146)" {
    var g: ReloadGate = .{};
    try testing.expect(!g.failed(false));
    g.loaded();
    try testing.expect(!g.shown());
}

test "viewer_process: a dead renderer reloads, up to the cap inside the window" {
    var b: Budget = .{};
    try testing.expectEqual(Action.reload, b.decide(.render_process_exited, 0));
    try testing.expectEqual(Action.reload, b.decide(.render_process_exited, 1_000));
    try testing.expectEqual(Action.reload, b.decide(.render_process_exited, 2_000));
    try testing.expectEqual(Action.capped, b.decide(.render_process_exited, 3_000));
    // Capped stays capped while the restarts are still inside the window...
    try testing.expectEqual(Action.capped, b.decide(.render_process_exited, 59_000));
}

test "viewer_process: a page reported unresponsive spends nothing (T3147)" {
    var b: Budget = .{};
    for (0..10) |i| {
        try testing.expectEqual(Action.wait, b.decide(.render_process_unresponsive, @intCast(i * 1_000)));
    }
    try testing.expectEqual(@as(usize, 0), b.len);
    // ...so a crash after it still gets the whole budget.
    for (0..restart_limit) |_| try testing.expectEqual(Action.reload, b.decide(.render_process_exited, 20_000));
}

test "viewer_process: a page that answers before the timer is left alone (T3147)" {
    var w: HangWatch = .{};
    try testing.expect(w.reported());
    // A repeat report while the check runs starts no second one.
    try testing.expect(!w.reported());
    w.answered();
    try testing.expect(!w.due());
    // The next hang gets its own check.
    try testing.expect(w.reported());
}

test "viewer_process: a page that never answers is due once (T3147)" {
    var w: HangWatch = .{};
    try testing.expect(w.reported());
    try testing.expect(w.due());
    // The timer firing again (or late) ends nothing more.
    try testing.expect(!w.due());
}

test "viewer_process: restarts older than the window are forgiven" {
    var b: Budget = .{};
    _ = b.decide(.render_process_exited, 0);
    _ = b.decide(.render_process_exited, 10_000);
    _ = b.decide(.render_process_exited, 20_000);
    try testing.expectEqual(Action.capped, b.decide(.render_process_exited, 30_000));
    // The first restart (t=0) is now more than a minute old: one slot back.
    try testing.expectEqual(Action.reload, b.decide(.render_process_exited, 60_001));
    try testing.expectEqual(Action.capped, b.decide(.render_process_exited, 60_002));
}

test "viewer_process: the browser process exiting restarts the web view, up to the cap (T3115)" {
    var b: Budget = .{};
    try testing.expectEqual(Action.restart_browser, b.decide(.browser_process_exited, 0));
    try testing.expectEqual(@as(usize, 1), b.len);
    try testing.expectEqual(Action.restart_browser, b.decide(.browser_process_exited, 1_000));
    try testing.expectEqual(Action.restart_browser, b.decide(.browser_process_exited, 2_000));
    // A browser that dies on every start gives up with the card.
    try testing.expectEqual(Action.browser_gone, b.decide(.browser_process_exited, 3_000));
    // Forgiven a minute on, like a renderer.
    try testing.expectEqual(Action.restart_browser, b.decide(.browser_process_exited, 60_001));
}

test "viewer_process: renderer and browser deaths share one budget (T3115)" {
    var b: Budget = .{};
    _ = b.decide(.render_process_exited, 0);
    _ = b.decide(.browser_process_exited, 1_000);
    _ = b.decide(.render_process_exited, 2_000);
    // Whichever dies next past the cap names its own failure.
    try testing.expectEqual(Action.browser_gone, b.decide(.browser_process_exited, 3_000));
    try testing.expectEqual(Action.capped, b.decide(.render_process_exited, 3_000));
}

test "viewer_process: processes the page does not run in are ignored" {
    var b: Budget = .{};
    for ([_]Kind{ .frame_render_process_exited, .gpu_process_exited, .utility_process_exited, .unknown_process_exited, @enumFromInt(42) }) |k| {
        try testing.expectEqual(Action.ignore, b.decide(k, 0));
    }
    try testing.expectEqual(@as(usize, 0), b.len);
}

test "viewer_process: an unreadable kind is treated as the renderer" {
    var b: Budget = .{};
    try testing.expectEqual(Action.reload, b.decide(kindFrom(null), 0));
    try testing.expectEqual(Kind.render_process_exited, kindFrom(1).?);
    try testing.expectEqual(Kind.browser_process_exited, kindFrom(0).?);
}
