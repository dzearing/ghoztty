//! Where a single-window workspace switch spends its time (T4635).
//!
//! `workspace hand-off surrender_us=... adopt_us=...` names the side that
//! grew; this names the step. `begin` starts a hand-off, every `lap` charges
//! the time since the last mark to one step, and `App.showWorkspace` logs the
//! whole table as one `workspace hand-off steps` line. UI thread only: a
//! hand-off runs start to end inside one message.
const std = @import("std");

pub const Step = enum {
    // surrenderWindow
    s_hold,
    s_transients,
    s_chrome_children,
    s_hold_pages,
    s_park_hidden,
    s_reparent,
    s_release_bound,
    s_presenter,
    // adoptWindow
    a_fields,
    a_host,
    a_tab_font,
    a_translucency,
    a_reparent,
    a_presenter,
    a_dpi,
    a_tab_bar,
    a_occlusion,
    a_show_tab,
    a_resync,
    a_sidebar,
    a_redraw,
    a_release,
    // App.showWorkspace, after the adopt
    after,
};

/// Inside `a_show_tab` (T4640): the adopt's `showTabIndex` and the layout
/// pass it runs, so the biggest step of the hand-off names its own part.
/// Logged as the `workspace hand-off show_tab` line.
pub const ShowStep = enum {
    /// showTabIndex up to the layout: rename, transients, the tab's hide.
    st_prep,
    /// layoutSplits' head: memo bypass, drag holds, wait batch, normalize.
    l_head,
    /// The stack grid's plan (`stackGrid`, `planStackSlide`).
    l_plan,
    /// Placing the panes into the deferred batch (grid, tabs, stash).
    l_place,
    /// A live batch's `EndDeferWindowPos`: the OS moving and showing every
    /// pane, and their `WM_SIZE` fills (`endPaneBatchFilled`).
    ed_batch,
    /// The card regions cut inside the batch.
    ed_cut,
    /// The held terminal resizes applied.
    ed_apply,
    /// The viewers' bounds synced.
    ed_viewers,
    /// What is left of the batch's close, and the whole of a batch that is
    /// not live (then the four above read 0).
    l_end_defer,
    /// The strip faces committed early.
    l_faces,
    /// The card regions cut.
    l_cut,
    /// The popups placed ahead of the bands, and the vacated strips cleared.
    l_overlays,
    /// The band paint.
    l_paint,
    /// The defers to the frame wait: strip faces retired, held banners, gate.
    l_tail,
    /// The frame-wait batch's close.
    l_wait,
    /// The overlay fallback and the drag holds' release.
    l_release_holds,
    /// The glide's move report and the landed tree panes' sync.
    l_landed,
    /// The presenter synced over the panes.
    l_presenter,
    /// A parked workspace's panes held hidden (none on show).
    l_park_hold,
    /// The pass report, the focus and the title.
    st_after,
    /// The viewers' warm park ended (T4636).
    st_warm,
};

/// Per-step microseconds for one run of `E`'s steps.
pub fn Laps(comptime E: type) type {
    const n = @typeInfo(E).@"enum".fields.len;
    return struct {
        const Self = @This();
        us: [n]u64 = [_]u64{0} ** n,
        last: ?std.time.Instant = null,

        pub fn begin(self: *Self) void {
            self.* = .{};
            self.last = std.time.Instant.now() catch null;
        }

        /// Stop charging: laps until the next `begin` are no-ops.
        pub fn end(self: *Self) void {
            self.last = null;
        }

        /// Charge nothing for the time since the last mark (an armed run
        /// only): the next lap starts here.
        pub fn mark(self: *Self) void {
            if (self.last == null) return;
            self.last = std.time.Instant.now() catch null;
        }

        pub fn lap(self: *Self, step: E) void {
            const was = self.last orelse return;
            const now = std.time.Instant.now() catch return;
            self.us[@intFromEnum(step)] += now.since(was) / std.time.ns_per_us;
            self.last = now;
        }

        pub fn get(self: *const Self, step: E) u64 {
            return self.us[@intFromEnum(step)];
        }

        /// `name=us` for every step, in order, space-separated.
        pub fn format(self: *const Self, buf: []u8) []const u8 {
            var w: std.Io.Writer = .fixed(buf);
            inline for (@typeInfo(E).@"enum".fields, 0..) |f, i| {
                if (i != 0) w.writeByte(' ') catch break;
                w.print("{s}={d}", .{ f.name, self.us[i] }) catch break;
            }
            return w.buffered();
        }
    };
}

pub const Profile = Laps(Step);

/// The hand-off in flight (or the last one).
pub var current: Profile = .{};

/// The adopt's show-tab pass in flight (or the last one). Armed only between
/// `showBegin` and `showEnd`, so every other layout's laps are no-ops.
pub var show: Laps(ShowStep) = .{};

pub fn showBegin() void {
    show.begin();
}

pub fn showLap(step: ShowStep) void {
    show.lap(step);
}

pub fn showEnd() void {
    show.end();
}

/// Inside `a_redraw`'s top-level paint (T4658): which chrome painter of
/// `paintChromeRaw` the time went to. Logged as `workspace hand-off paint`.
pub const PaintStep = enum {
    /// The device poll, BeginPaint and the band-reach test.
    p_head,
    p_caption,
    p_tab_bar,
    /// The flat desk's bands, or the dividers.
    p_bands,
    /// The desk overlay (headers, carousel).
    p_overlay,
    p_headers,
    p_strips,
    p_hero,
    /// The caption band sent on to its visual, and EndPaint.
    p_finish,
};

/// The adopt's top-level paint in flight. Armed only between `paintBegin`
/// and `paintEnd`, so every other paint's laps are no-ops.
pub var paint: Laps(PaintStep) = .{};

/// Inside `p_bands` (T4658): the flat desk's own steps, logged as the
/// `workspace hand-off flat` line. Armed with `paint`.
pub const FlatStep = enum {
    /// The eligibility checks and taking the visual off the elevated desk.
    f_head,
    /// The mirror made or kept (`FlatDesk.ensure`).
    f_ensure,
    /// The desk visual placed.
    f_place,
    /// A whole mirror's background fill and band paint (none when kept).
    f_whole,
    /// The whole mirror uploaded, and the shadow taking it.
    f_upload,
    /// The painter over the clip, into a valid mirror.
    f_clip,
    /// The diff against the shadow and the changed rects uploaded.
    f_diff,
};

pub var flat: Laps(FlatStep) = .{};

/// Inside `p_bands` on the elevated style (T4658): `paintPaneDesk`'s steps,
/// logged as the `workspace hand-off desk` line. Armed with `paint`.
pub const DeskStep = enum {
    /// Slots, cards, glows, lights, strips, bar, the changed-only rects.
    d_pre,
    /// The desk put on the visual (or taken off it).
    d_visual,
    /// The overlay prepared and erased, the sink, the lights apart.
    d_overlay,
    /// The tree panes' card shadows (`syncTreeShadows`).
    d_shadows,
    /// The blades' shadow layers.
    d_blades,
    /// The desk composed (or the memo hit) and uploaded.
    d_compose,
    /// The desk edge and the glow layers.
    d_glow,
    /// The rest of the paint after the glow.
    d_rest,
};

pub var desk: Laps(DeskStep) = .{};

pub fn deskMark() void {
    desk.mark();
}

pub fn deskLap(step: DeskStep) void {
    desk.lap(step);
}

pub fn paintBegin() void {
    paint.begin();
    flat.begin();
    desk.begin();
}

pub fn paintLap(step: PaintStep) void {
    paint.lap(step);
}

pub fn flatMark() void {
    flat.mark();
}

pub fn flatLap(step: FlatStep) void {
    flat.lap(step);
}

pub fn paintEnd() void {
    paint.end();
    flat.end();
    desk.end();
}

/// What a switch made the viewer panes do (T4636): the work a retained
/// workspace must NOT redo when it comes back. Counted from `begin` to the
/// `workspace hand-off steps` line, and in `totals` for the app's life, so a
/// navigation that lands after the line still shows in the next one's total.
pub const Count = enum {
    /// A viewer's `NavigationStarting` fired (a load or reload of its page).
    navs,
    /// A viewer's page was hung in a composition container again.
    attaches,
    /// A viewer's renderer was woken from a trim or a suspend on show.
    wakes,
    /// A viewer's renderer was trimmed (and armed to suspend) on hide.
    trims,
    /// A parked workspace fell out of the retained set; its viewers slept.
    evictions,
};

const nc = @typeInfo(Count).@"enum".fields.len;

pub const Counts = struct {
    n: [nc]u32 = [_]u32{0} ** nc,

    pub fn get(self: *const Counts, c: Count) u32 {
        return self.n[@intFromEnum(c)];
    }

    /// `name=n` for every count, space-separated, each with its life total.
    pub fn format(self: *const Counts, life: *const Counts, buf: []u8) []const u8 {
        var w: std.Io.Writer = .fixed(buf);
        inline for (@typeInfo(Count).@"enum".fields, 0..) |f, i| {
            if (i != 0) w.writeByte(' ') catch break;
            w.print("{s}={d} {s}_total={d}", .{ f.name, self.n[i], f.name, life.n[i] }) catch break;
        }
        return w.buffered();
    }
};

/// Since the hand-off in flight began.
pub var counts: Counts = .{};
/// Since the app started.
pub var totals: Counts = .{};

pub fn count(c: Count) void {
    counts.n[@intFromEnum(c)] +|= 1;
    totals.n[@intFromEnum(c)] +|= 1;
}

/// Start a hand-off: the step clock and the per-switch counts both reset.
pub fn begin() void {
    current.begin();
    counts = .{};
}

pub fn lap(step: Step) void {
    current.lap(step);
}

test "T4636: counts reset per hand-off and accumulate for life" {
    const save_c = counts;
    const save_t = totals;
    defer {
        counts = save_c;
        totals = save_t;
    }
    totals = .{};
    begin();
    count(.navs);
    count(.attaches);
    try std.testing.expectEqual(@as(u32, 1), counts.get(.navs));
    begin();
    try std.testing.expectEqual(@as(u32, 0), counts.get(.navs));
    count(.navs);
    try std.testing.expectEqual(@as(u32, 1), counts.get(.navs));
    try std.testing.expectEqual(@as(u32, 2), totals.get(.navs));
    var buf: [256]u8 = undefined;
    const s = counts.format(&totals, &buf);
    try std.testing.expect(std.mem.startsWith(u8, s, "navs=1 navs_total=2 attaches=0 attaches_total=1"));
    try std.testing.expect(std.mem.endsWith(u8, s, "evictions=0 evictions_total=0"));
}

test "T4640: the show-tab laps charge only while armed" {
    const save = show;
    defer show = save;
    show = .{};
    showLap(.l_paint);
    try std.testing.expectEqual(@as(u64, 0), show.get(.l_paint));
    showBegin();
    std.Thread.sleep(2 * std.time.ns_per_ms);
    showLap(.l_paint);
    try std.testing.expect(show.get(.l_paint) >= 1500);
    showEnd();
    std.Thread.sleep(2 * std.time.ns_per_ms);
    showLap(.l_wait);
    try std.testing.expectEqual(@as(u64, 0), show.get(.l_wait));
    var buf: [768]u8 = undefined;
    const s = show.format(&buf);
    try std.testing.expect(std.mem.startsWith(u8, s, "st_prep=0 l_head=0"));
    try std.testing.expect(std.mem.endsWith(u8, s, "st_warm=0"));
}

test "T4635: a lap charges the time since the last mark to its step" {
    var p: Profile = .{};
    // Before begin nothing is charged.
    p.lap(.a_redraw);
    try std.testing.expectEqual(@as(u64, 0), p.get(.a_redraw));
    p.begin();
    std.Thread.sleep(2 * std.time.ns_per_ms);
    p.lap(.a_redraw);
    try std.testing.expect(p.get(.a_redraw) >= 1500);
    try std.testing.expectEqual(@as(u64, 0), p.get(.s_hold));
    var buf: [1024]u8 = undefined;
    const s = p.format(&buf);
    try std.testing.expect(std.mem.startsWith(u8, s, "s_hold=0 s_transients=0"));
    try std.testing.expect(std.mem.indexOf(u8, s, "a_redraw=") != null);
    try std.testing.expect(std.mem.endsWith(u8, s, "after=0"));
}
