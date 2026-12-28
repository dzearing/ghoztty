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

const n = @typeInfo(Step).@"enum".fields.len;

pub const Profile = struct {
    us: [n]u64 = [_]u64{0} ** n,
    last: ?std.time.Instant = null,

    pub fn begin(self: *Profile) void {
        self.* = .{};
        self.last = std.time.Instant.now() catch null;
    }

    pub fn lap(self: *Profile, step: Step) void {
        const was = self.last orelse return;
        const now = std.time.Instant.now() catch return;
        self.us[@intFromEnum(step)] += now.since(was) / std.time.ns_per_us;
        self.last = now;
    }

    pub fn get(self: *const Profile, step: Step) u64 {
        return self.us[@intFromEnum(step)];
    }

    /// `name=us` for every step, in order, space-separated.
    pub fn format(self: *const Profile, buf: []u8) []const u8 {
        var w: std.Io.Writer = .fixed(buf);
        inline for (@typeInfo(Step).@"enum".fields, 0..) |f, i| {
            if (i != 0) w.writeByte(' ') catch break;
            w.print("{s}={d}", .{ f.name, self.us[i] }) catch break;
        }
        return w.buffered();
    }
};

/// The hand-off in flight (or the last one).
pub var current: Profile = .{};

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
