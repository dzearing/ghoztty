//! The Remote Activity Monitor on GTK (T3818) - Mac's
//! `RemoteActivityMonitor.swift` + `RemoteActivityMonitorView.swift`, win32's
//! `ActivityMonitor.zig` (T285) and its planes.
//!
//! Opened by a click on a CONNECTED remote window's pill (`RemotePill.clicked`'s
//! `.activity` arm), on the connection that window already rides - Mac's
//! `presentReusing`, win32's `openReusing`. The panel BORROWS it: the link is
//! owned by its panes (`RemoteLink.zig`), so closing the panel frees nothing
//! but its own metrics subscription.
//!
//! What it shows: the far machine's CPU and memory (the pushed `METRICS`
//! stream for CPU - a snapshot's own host CPU has no baseline - and the
//! snapshot for memory, cores, uptime, load), and its process table from
//! `PROC_LIST` every 1.5 s: PID, Name, % CPU, Memory, Window / Pane, Path.
//! By default only Ghoztty's processes are listed (the agent's descendant
//! tree plus anything attributed to one of our panes on that machine);
//! "Show all" lists everything. A search narrows by name or pid, and a header
//! click sorts.
//!
//! Every rule is win32's pure module, imported, so the three seats say the
//! same thing: `activity_rows` (filter, spawned-only, sort, cell text, the
//! count), `activity_panes` (which pane a process belongs to, and its label),
//! `activity_actions` (empty state, badge), `activity_help` (every tooltip),
//! `trend_gauge.memoryPercent`. What is GTK's own is the widgets and the
//! threading.
//!
//! Threading: one sample in flight per panel, on its own short-lived thread
//! (`reusable_thread` is a plain thread off Windows), landing on the GTK main
//! thread through `g_idle_add` tagged with the panel's id and source
//! generation, so a sample that lands after the panel closed - or after a
//! reconnect swapped the link's transport - matches nothing and is dropped.
//! The metrics handler runs on the connection's control-reader thread and
//! only parks the newest reading under `metrics_mutex`.
//!
//! The reconnect swap (T614 on win32, `rebindBorrowed`): `RemoteReconnect`
//! calls `rebind` while the OLD transport is still up, so the subscription
//! moves to the fresh one and the panel says "Loading..." again rather than
//! sampling a retired transport forever. A link whose last pane closed
//! (`retire`) leaves the panel reading "Couldn't connect".
//!
//! Not yet on GTK (follow-ups): the trend charts and the machine carousel,
//! Kill and New Process, opening from the machine chooser / palette, and the
//! Local source.
const ActivityMonitor = @This();

const std = @import("std");
const Allocator = std.mem.Allocator;

const wk = @import("webkit.zig");
const build_config = @import("../../build_config.zig");
const connection = @import("../../remote/connection.zig");
const protocol = @import("../../remote/protocol.zig");
const remote_proc = @import("../../remote/agent/proc.zig");
const rows_mod = @import("../win32/activity_rows.zig");
const panes_mod = @import("../win32/activity_panes.zig");
const actions = @import("../win32/activity_actions.zig");
const activity_help = @import("../win32/activity_help.zig");
const gauge = @import("../win32/trend_gauge.zig");
const layout_mod = @import("../win32/activity_layout.zig");

const Application = @import("class/application.zig").Application;
const RemoteLink = @import("RemoteLink.zig");
const IpcHandlers = @import("IpcHandlers.zig");

const log = std.log.scoped(.gtk_activity);

/// Mac's poll cadence (`trend_gauge.sample_interval_ms`, 1.5 s).
pub const sample_interval_ms: u32 = @intCast(gauge.sample_interval_ms);
/// A sample that has not answered by then is a failed one (win32's value).
pub const rpc_timeout_ns: u64 = 5 * std.time.ns_per_s;
/// The agent's own cap on the table (`proc.default_limit`).
pub const max_rows: u32 = remote_proc.default_limit;

pub const column_count = layout_mod.column_specs.len;
const sort_keys = [column_count]rows_mod.SortKey{ .pid, .name, .cpu, .mem, .pane, .path };

const pango_ellipsize_end: c_int = 3;
const orientation_horizontal: c_int = 0;
const orientation_vertical: c_int = 1;

gpa: Allocator,
id: u64,
link: *RemoteLink.Link,

// Widgets.
window: *wk.GtkWidget,
title_label: *wk.GtkWidget,
subline: *wk.GtkWidget,
cpu_label: *wk.GtkWidget,
cpu_bar: *wk.GtkWidget,
mem_label: *wk.GtkWidget,
mem_bar: *wk.GtkWidget,
search: *wk.GtkWidget,
show_all_check: *wk.GtkWidget,
count_label: *wk.GtkWidget,
badge_label: *wk.GtkWidget,
empty_title: *wk.GtkWidget,
empty_sub: *wk.GtkWidget,
empty_box: *wk.GtkWidget,
scroller: *wk.GtkWidget,
grid: *wk.GtkWidget,
headers: [column_count]*wk.GtkWidget = undefined,
cells: std.ArrayListUnmanaged([column_count]*wk.GtkWidget) = .empty,

// State, GTK main thread only unless noted.
timer: c_uint = 0,
/// Bumped whenever what a sample in flight would describe changed (a swap).
gen: u32 = 0,
sampling: bool = false,
loading: bool = true,
refresh_failed: bool = false,
logged_sample_error: bool = false,
/// The connection the metrics subscription is on (null: none).
bound: ?*connection.Connection = null,
snap: ?connection.OwnedProcSnapshot = null,
rows: []rows_mod.Row = &.{},
order: std.ArrayListUnmanaged(u32) = .empty,
spawned: std.ArrayListUnmanaged(bool) = .empty,
sort: rows_mod.Sort = rows_mod.default_sort,
needle: std.ArrayListUnmanaged(u8) = .empty,
show_all: bool = false,
/// Set while the panel itself writes a control, so its signal does not loop.
updating: bool = false,

/// The newest pushed reading; written on the control-reader thread.
metrics_mutex: std.Thread.Mutex = .{},
last_metrics: ?protocol.HostMetrics = null,
/// Pushed frames received, ever (under `metrics_mutex`). The seam reads it:
/// frames that keep arriving after a swap are what proves the subscription
/// followed the panes onto the fresh transport.
metrics_frames: u64 = 0,

// Pane attribution (activity_panes): labels and details live here, rows
// point into them, rebuilt on every adopted sample.
panes: [panes_mod.max_panes]panes_mod.Pane = undefined,
pane_count: usize = 0,
pane_labels: [panes_mod.label_arena_bytes]u8 = undefined,
pane_labels_len: usize = 0,
pane_details: [panes_mod.detail_arena_bytes]u8 = undefined,
pane_details_len: usize = 0,
attributed: usize = 0,

// For the seam and the log.
samples_adopted: u64 = 0,
sample_failures: u64 = 0,
rebinds: u64 = 0,
closing: bool = false,

/// Open panels, one per link (Mac's registry keyed by source).
var open_list: std.ArrayListUnmanaged(*ActivityMonitor) = .empty;
var next_id: u64 = 1;
var retire_hook_installed = false;

/// The open panels, for the seam.
pub fn all() []const *ActivityMonitor {
    return open_list.items;
}

/// The open panel on `link`, if any.
pub fn forLink(link: *const RemoteLink.Link) ?*ActivityMonitor {
    for (open_list.items) |m| if (m.link == link) return m;
    return null;
}

fn byId(id: u64) ?*ActivityMonitor {
    for (open_list.items) |m| if (m.id == id) return m;
    return null;
}

/// Open the monitor on `link`'s connection, or bring the open one forward
/// (Mac's `focusExisting`). The pill's `.activity` arm.
pub fn openFor(link: *RemoteLink.Link) void {
    if (forLink(link)) |m| {
        wk.gtk_window_present(m.window);
        log.info("activity monitor: already open for {s}; focused", .{link.machine.displayName()});
        return;
    }
    if (link.retired) {
        log.warn("activity monitor: {s}'s link is closed; not opening", .{link.machine.displayName()});
        return;
    }
    if (!retire_hook_installed) {
        RemoteLink.on_retire = &linkRetired;
        retire_hook_installed = true;
    }
    const gpa = Application.default().allocator();
    const self = gpa.create(ActivityMonitor) catch return;
    self.* = .{
        .gpa = gpa,
        .id = next_id,
        .link = link,
        .window = wk.gtk_window_new(),
        .title_label = wk.gtk_label_new(null),
        .subline = wk.gtk_label_new(null),
        .cpu_label = wk.gtk_label_new(null),
        .cpu_bar = wk.gtk_progress_bar_new(),
        .mem_label = wk.gtk_label_new(null),
        .mem_bar = wk.gtk_progress_bar_new(),
        .search = wk.gtk_search_entry_new(),
        .show_all_check = wk.gtk_check_button_new_with_label("Show all"),
        .count_label = wk.gtk_label_new(null),
        .badge_label = wk.gtk_label_new(null),
        .empty_title = wk.gtk_label_new(null),
        .empty_sub = wk.gtk_label_new(null),
        .empty_box = wk.gtk_box_new(orientation_vertical, 4),
        .scroller = wk.gtk_scrolled_window_new(),
        .grid = wk.gtk_grid_new(),
    };
    next_id += 1;
    open_list.append(gpa, self) catch {
        gpa.destroy(self);
        return;
    };
    self.buildChrome();
    self.subscribe(link.conn());
    self.refresh();
    wk.gtk_window_present(self.window);
    self.timer = wk.g_timeout_add(sample_interval_ms, &onTick, @ptrFromInt(self.id));
    self.kickSample();
    log.info("activity monitor: opened for {s} on the window's own connection", .{link.machine.displayName()});
}

/// Close the panel: its title-bar button, and the seam's `close`.
pub fn close(self: *ActivityMonitor) void {
    if (self.closing) return;
    self.closing = true;
    wk.gtk_window_destroy(self.window);
    self.destroy();
}

fn destroy(self: *ActivityMonitor) void {
    self.closing = true;
    if (self.timer != 0) _ = wk.g_source_remove(self.timer);
    self.timer = 0;
    // No metrics callback can reach `self` once this returns (the
    // connection's unsubscribe drains a running handler).
    self.unsubscribe();
    for (open_list.items, 0..) |m, i| if (m == self) {
        _ = open_list.swapRemove(i);
        break;
    };
    const gpa = self.gpa;
    self.dropSnapshot();
    self.cells.deinit(gpa);
    self.order.deinit(gpa);
    self.spawned.deinit(gpa);
    self.needle.deinit(gpa);
    log.info("activity monitor: closed for {s} (samples={d} failures={d} rebinds={d})", .{
        self.link.machine.displayName(), self.samples_adopted, self.sample_failures, self.rebinds,
    });
    gpa.destroy(self);
}

// ---------------------------------------------------------------------
// The connection: metrics, the swap, the retire
// ---------------------------------------------------------------------

fn subscribe(self: *ActivityMonitor, conn: *connection.Connection) void {
    self.bound = conn;
    conn.subscribeMetrics(sample_interval_ms, self, onMetrics) catch |err| {
        // Not fatal: the table still refreshes; the CPU readout stays at the
        // snapshot's (win32 `beginMetrics`).
        log.warn("activity monitor: metrics subscribe failed err={}", .{err});
    };
}

fn unsubscribe(self: *ActivityMonitor) void {
    const c = self.bound orelse return;
    c.unsubscribeMetrics(self);
    self.bound = null;
    self.metrics_mutex.lock();
    self.last_metrics = null;
    self.metrics_mutex.unlock();
}

/// Control-reader thread: park the newest reading. Touches no widget.
fn onMetrics(ctx: *anyopaque, host: protocol.HostMetrics) void {
    const self: *ActivityMonitor = @ptrCast(@alignCast(ctx));
    self.metrics_mutex.lock();
    defer self.metrics_mutex.unlock();
    self.last_metrics = host;
    self.metrics_frames += 1;
}

/// `link` is about to ride `fresh` in place of `old` (the reconnect swap;
/// win32 `rebindBorrowed`). Called while `old` is still up.
pub fn rebind(link: *RemoteLink.Link, old: *connection.Connection, fresh: *connection.Connection) void {
    if (old == fresh) return;
    const self = forLink(link) orelse return;
    // The acceptance test's negative control (debug builds only): a panel
    // that does NOT follow the swap must read the retired transport's
    // failures, which is what test/linux/activity-monitor.sh A8 catches.
    if (comptime build_config.is_debug) if (std.posix.getenv("GHOZTTY_TEST_ACTIVITY_NO_REBIND") != null) {
        log.warn("test seam active: GHOZTTY_TEST_ACTIVITY_NO_REBIND (not following the swap)", .{});
        return;
    };
    log.info("activity monitor: {s}'s connection was swapped; following it", .{link.machine.displayName()});
    self.unsubscribe();
    // Anything a sample in flight brings back describes the retired one.
    self.gen +%= 1;
    self.subscribe(fresh);
    self.rebinds += 1;
    // Not broken any more, so stop saying it: back to Loading... until the
    // first sample over the new transport lands.
    self.refresh_failed = false;
    self.loading = true;
    self.logged_sample_error = false;
    self.refresh();
}

/// `RemoteLink.on_retire`: the last pane on `link` let go and its connection
/// is about to be shut down. The panel stays, saying it cannot reach it.
fn linkRetired(link: *RemoteLink.Link) void {
    const self = forLink(link) orelse return;
    self.unsubscribe();
    self.gen +%= 1;
    self.refresh_failed = true;
    self.loading = false;
    self.dropSnapshot();
    log.info("activity monitor: {s}'s link closed; the panel can no longer reach it", .{link.machine.displayName()});
    self.refresh();
}

// ---------------------------------------------------------------------
// Sampling
// ---------------------------------------------------------------------

const Job = struct {
    monitor_id: u64,
    gen: u32,
    conn: *connection.Connection,
    result: ?connection.OwnedProcSnapshot = null,
    err: ?anyerror = null,
};

fn onTick(data: ?*anyopaque) callconv(.c) c_int {
    const self = byId(@intFromPtr(data)) orelse return 0;
    self.kickSample();
    return 1;
}

fn kickSample(self: *ActivityMonitor) void {
    if (self.sampling or self.closing) return;
    if (self.link.retired) return;
    const job = self.gpa.create(Job) catch return;
    job.* = .{ .monitor_id = self.id, .gen = self.gen, .conn = self.link.conn() };
    const t = std.Thread.spawn(.{}, sampleThread, .{job}) catch |err| {
        log.warn("activity monitor: sample thread spawn failed err={}", .{err});
        self.gpa.destroy(job);
        return;
    };
    t.detach();
    self.sampling = true;
}

/// Worker thread. Links and their connections are never freed (the
/// `RemoteLink` module doc), so `job.conn` stays valid after a swap or a
/// retire; a request on a shut-down one fails.
fn sampleThread(job: *Job) void {
    job.result = job.conn.requestProcSnapshot(null, max_rows, rpc_timeout_ns) catch |err| blk: {
        job.err = err;
        break :blk null;
    };
    _ = wk.g_idle_add(&onSampled, job);
}

fn onSampled(data: ?*anyopaque) callconv(.c) c_int {
    const job: *Job = @ptrCast(@alignCast(data.?));
    const gpa = Application.default().allocator();
    defer gpa.destroy(job);
    const self = byId(job.monitor_id) orelse {
        if (job.result) |*r| r.deinit();
        return 0;
    };
    self.sampling = false;
    if (job.gen != self.gen or self.closing) {
        if (job.result) |*r| r.deinit();
        return 0;
    }
    if (job.result) |snap| {
        self.adopt(snap);
    } else {
        self.sample_failures += 1;
        if (!self.logged_sample_error) {
            log.warn("activity monitor: sample failed for {s} err={}", .{ self.link.machine.displayName(), job.err orelse error.Unknown });
            self.logged_sample_error = true;
        }
        // A failure is an answer: never sit on "Loading..." forever.
        self.refresh_failed = true;
        self.loading = false;
        self.refresh();
    }
    return 0;
}

fn dropSnapshot(self: *ActivityMonitor) void {
    if (self.snap) |*s| s.deinit();
    self.snap = null;
    self.gpa.free(self.rows);
    self.rows = &.{};
}

fn adopt(self: *ActivityMonitor, snap: connection.OwnedProcSnapshot) void {
    var owned = snap;
    const rows = self.gpa.alloc(rows_mod.Row, owned.procs.len) catch {
        owned.deinit();
        return;
    };
    for (owned.procs, 0..) |p, i| rows[i] = .{
        .pid = p.pid,
        .ppid = p.ppid,
        .cpu_pct = p.cpu_pct,
        .mem_bytes = p.mem_bytes,
        .name = p.name,
        .cmd = p.cmd orelse "",
    };
    self.dropSnapshot();
    self.snap = owned;
    self.rows = rows;
    self.loading = false;
    self.refresh_failed = false;
    if (self.samples_adopted == 0) {
        log.info("activity monitor: first sample from {s}: {d} process(es), agent pid {d}", .{
            self.link.machine.displayName(), rows.len, owned.agent_pid,
        });
    }
    self.samples_adopted += 1;
    self.logged_sample_error = false;
    self.refresh();
}

// ---------------------------------------------------------------------
// The model: attribution, filter, sort
// ---------------------------------------------------------------------

/// Name every pane on THIS link whose shell the far agent reported
/// (win32 `collectPanes`, its remote branch): grouped per (window, tab),
/// labelled as a group.
fn collectPanes(self: *ActivityMonitor) void {
    self.pane_count = 0;
    self.pane_labels_len = 0;
    self.pane_details_len = 0;
    var arena_state = std.heap.ArenaAllocator.init(self.gpa);
    defer arena_state.deinit();
    const groups = IpcHandlers.tabGroups(arena_state.allocator(), Application.default()) catch return;
    const max_tab_panes = 32;
    collect: for (groups) |g| {
        var pids: [max_tab_panes]i64 = undefined;
        var titles: [max_tab_panes][]const u8 = undefined;
        var cwds: [max_tab_panes][]const u8 = undefined;
        var n: usize = 0;
        for (g.surfaces) |s| {
            if (n == max_tab_panes) break;
            const l = s.remoteLink() orelse continue;
            if (l != self.link) continue;
            const pid = s.shellInfo().pid;
            if (pid <= 0) continue;
            pids[n] = pid;
            titles[n] = if (s.getTitle()) |t| t else "";
            cwds[n] = if (s.getPwd()) |p| p else "";
            n += 1;
        }
        if (n == 0) continue;
        const window_label = panes_mod.windowLabel(
            g.window.titleOverride() orelse "",
            g.window.ipcName() orelse "",
            g.tab_title,
            titles[0],
            cwds[0],
        );
        var group_buf: [panes_mod.max_label]u8 = undefined;
        const group = panes_mod.groupLabel(&group_buf, window_label, g.tab_title, g.tab_index, g.tab_count);
        for (0..n) |i| {
            if (self.pane_count == self.panes.len) break :collect;
            const room = self.pane_labels[self.pane_labels_len..];
            if (room.len < panes_mod.max_label) break :collect;
            const label = panes_mod.paneLabel(
                room[0..panes_mod.max_label],
                group,
                titles[i],
                i,
                n,
                panes_mod.titleDistinguishes(titles[0..n], i, group),
            );
            self.pane_labels_len += label.len;
            const droom = self.pane_details[self.pane_details_len..];
            const detail = panes_mod.paneDetail(droom[0..@min(droom.len, panes_mod.max_detail)], .{
                .window_label = window_label,
                .tab_title = g.tab_title,
                .tab_index = g.tab_index,
                .tab_count = g.tab_count,
                .pane_title = titles[i],
                .index = i,
                .count = n,
                .cwd = cwds[i],
                .shell_pid = pids[i],
            });
            self.pane_details_len += detail.len;
            self.panes[self.pane_count] = .{ .shell_pid = pids[i], .label = label, .detail = detail };
            self.pane_count += 1;
        }
    }
}

/// The filter as the table applies it right now.
pub fn filter(self: *const ActivityMonitor) rows_mod.Filter {
    return .{
        .needle = self.needle.items,
        .show_all = self.show_all,
        .root_pid = if (self.snap) |s| s.agent_pid else 0,
        .any_attributed = self.attributed > 0,
    };
}

/// Re-derive the visible rows: attribute, filter, sort.
fn rebuildOrder(self: *ActivityMonitor) void {
    self.collectPanes();
    self.attributed = panes_mod.attribute(self.rows, self.panes[0..self.pane_count]);
    const f = self.filter();
    self.spawned.resize(self.gpa, self.rows.len) catch return;
    rows_mod.markSpawned(self.rows, f.root_pid, self.spawned.items);
    self.order.resize(self.gpa, self.rows.len) catch return;
    const n = rows_mod.filterInto(self.rows, f, self.spawned.items, self.order.items);
    self.order.shrinkRetainingCapacity(n);
    const Ctx = struct {
        rows: []const rows_mod.Row,
        sort: rows_mod.Sort,
        fn lessThan(c: @This(), a: u32, b: u32) bool {
            return rows_mod.less(c.sort, c.rows[a], c.rows[b]);
        }
    };
    std.mem.sort(u32, self.order.items, Ctx{ .rows = self.rows, .sort = self.sort }, Ctx.lessThan);
}

/// The rows on screen, in order.
pub fn visibleRows(self: *const ActivityMonitor) []const u32 {
    return self.order.items;
}

pub fn rowAt(self: *const ActivityMonitor, index: u32) rows_mod.Row {
    return self.rows[index];
}

/// The overlay the table shows instead of rows, or null when it has rows.
pub fn emptyState(self: *const ActivityMonitor) ?actions.EmptyState {
    if (self.order.items.len > 0 and !self.loading) return null;
    return actions.emptyState(false, self.loading, self.refresh_failed, self.rows.len);
}

/// The host reading the header shows: the snapshot's, with the pushed CPU.
pub fn hostReading(self: *ActivityMonitor) ?protocol.HostMetrics {
    var h = (self.snap orelse return null).host;
    self.metrics_mutex.lock();
    defer self.metrics_mutex.unlock();
    if (self.last_metrics) |m| h.cpu_pct = m.cpu_pct;
    return h;
}

pub fn metricsFrames(self: *ActivityMonitor) u64 {
    self.metrics_mutex.lock();
    defer self.metrics_mutex.unlock();
    return self.metrics_frames;
}

pub fn metricsLive(self: *ActivityMonitor) bool {
    self.metrics_mutex.lock();
    defer self.metrics_mutex.unlock();
    return self.last_metrics != null;
}

pub fn setNeedle(self: *ActivityMonitor, text: []const u8) void {
    self.needle.clearRetainingCapacity();
    self.needle.appendSlice(self.gpa, text) catch {};
    if (!self.updating) {
        self.updating = true;
        defer self.updating = false;
        var z: [256]u8 = undefined;
        const n = @min(text.len, z.len - 1);
        @memcpy(z[0..n], text[0..n]);
        z[n] = 0;
        wk.gtk_editable_set_text(self.search, @ptrCast(z[0..n :0]));
    }
    self.refresh();
}

pub fn setShowAll(self: *ActivityMonitor, on: bool) void {
    self.show_all = on;
    if (!self.updating) {
        self.updating = true;
        defer self.updating = false;
        wk.gtk_check_button_set_active(self.show_all_check, @intFromBool(on));
    }
    self.refresh();
}

pub fn sortBy(self: *ActivityMonitor, key: rows_mod.SortKey) void {
    self.sort = rows_mod.toggleSort(self.sort, key);
    self.refresh();
}

pub fn currentSort(self: *const ActivityMonitor) rows_mod.Sort {
    return self.sort;
}

/// The window's title (Mac's `"Activity — \(machine.name)"`).
pub fn titleText(self: *const ActivityMonitor, buf: []u8) []const u8 {
    return std.fmt.bufPrint(buf, "Activity \u{2014} {s}", .{self.link.machine.displayName()}) catch "Activity";
}

// ---------------------------------------------------------------------
// Widgets
// ---------------------------------------------------------------------

fn buildChrome(self: *ActivityMonitor) void {
    const w = self.window;
    var tbuf: [160]u8 = undefined;
    wk.gtk_window_set_title(w, zstr(&tbuf, self.titleText(tbuf[0 .. tbuf.len - 1])));
    // Mac's panel opens at 900x600.
    wk.gtk_window_set_default_size(w, 900, 600);
    wk.gtk_widget_add_css_class(w, "ghoztty-activity-monitor");
    _ = wk.g_signal_connect_data(w, "close-request", @ptrCast(&onCloseRequest), self, null, 0);

    const column = wk.gtk_box_new(orientation_vertical, 8);
    wk.gtk_widget_set_margin_start(column, 16);
    wk.gtk_widget_set_margin_end(column, 16);
    wk.gtk_widget_set_margin_top(column, 12);
    wk.gtk_widget_set_margin_bottom(column, 12);

    // Header: the machine, its subline, and the two gauges.
    var nbuf: [128]u8 = undefined;
    wk.gtk_label_set_text(self.title_label, zstr(&nbuf, self.link.machine.displayName()));
    wk.gtk_widget_add_css_class(self.title_label, "title-3");
    wk.gtk_label_set_xalign(self.title_label, 0);
    wk.gtk_box_append(column, self.title_label);
    wk.gtk_widget_add_css_class(self.subline, "dim-label");
    wk.gtk_widget_add_css_class(self.subline, "caption");
    wk.gtk_label_set_xalign(self.subline, 0);
    wk.gtk_box_append(column, self.subline);

    const gauges = wk.gtk_box_new(orientation_horizontal, 24);
    inline for (.{ .{ self.cpu_label, self.cpu_bar }, .{ self.mem_label, self.mem_bar } }) |pair| {
        const g = wk.gtk_box_new(orientation_vertical, 4);
        wk.gtk_widget_set_hexpand(g, 1);
        wk.gtk_label_set_xalign(pair[0], 0);
        wk.gtk_box_append(g, pair[0]);
        wk.gtk_box_append(g, pair[1]);
        wk.gtk_box_append(gauges, g);
    }
    wk.gtk_box_append(column, gauges);

    // The control bar: search, Show all, the count, the badge.
    const bar = wk.gtk_box_new(orientation_horizontal, 12);
    wk.gtk_search_entry_set_placeholder_text(self.search, "Filter by name or PID");
    wk.gtk_search_entry_set_search_delay(self.search, 0);
    wk.gtk_widget_set_size_request(self.search, 240, -1);
    _ = wk.g_signal_connect_data(self.search, "search-changed", @ptrCast(&onSearchChanged), self, null, 0);
    wk.gtk_box_append(bar, self.search);
    _ = wk.g_signal_connect_data(self.show_all_check, "toggled", @ptrCast(&onShowAllToggled), self, null, 0);
    wk.gtk_box_append(bar, self.show_all_check);
    wk.gtk_widget_add_css_class(self.count_label, "dim-label");
    wk.gtk_label_set_xalign(self.count_label, 0);
    wk.gtk_widget_set_hexpand(self.count_label, 1);
    wk.gtk_box_append(bar, self.count_label);
    wk.gtk_widget_add_css_class(self.badge_label, "warning");
    wk.gtk_box_append(bar, self.badge_label);
    wk.gtk_box_append(column, bar);

    // The table: a header row of sort buttons over one grid row per process.
    wk.gtk_grid_set_column_spacing(self.grid, 12);
    wk.gtk_grid_set_row_spacing(self.grid, 2);
    inline for (layout_mod.column_specs, 0..) |spec, c| {
        var title_buf: [48]u8 = undefined;
        const b = wk.gtk_button_new_with_label(zstr(&title_buf, spec.title));
        wk.gtk_widget_add_css_class(b, "flat");
        wk.gtk_widget_add_css_class(b, "heading");
        wk.gtk_widget_set_halign(b, if (spec.right_align) 2 else 1); // END / START
        _ = wk.g_signal_connect_data(b, "clicked", @ptrCast(&onHeaderClicked), self, null, 0);
        wk.gtk_grid_attach(self.grid, b, c, 0, 1, 1);
        self.headers[c] = b;
    }
    wk.gtk_scrolled_window_set_policy(self.scroller, 1, 1); // automatic both
    wk.gtk_widget_set_vexpand(self.scroller, 1);
    wk.gtk_scrolled_window_set_child(self.scroller, self.grid);

    // The empty state sits over the table area, in its place.
    wk.gtk_widget_add_css_class(self.empty_title, "title-4");
    wk.gtk_widget_add_css_class(self.empty_sub, "dim-label");
    wk.gtk_box_append(self.empty_box, self.empty_title);
    wk.gtk_box_append(self.empty_box, self.empty_sub);
    wk.gtk_widget_set_valign(self.empty_box, 3); // CENTER
    wk.gtk_widget_set_vexpand(self.empty_box, 1);
    const stack = wk.gtk_box_new(orientation_vertical, 0);
    wk.gtk_widget_set_vexpand(stack, 1);
    wk.gtk_box_append(stack, self.scroller);
    wk.gtk_box_append(stack, self.empty_box);
    wk.gtk_box_append(column, stack);

    wk.gtk_window_set_child(w, column);
}

/// Repaint every widget from the model.
pub fn refresh(self: *ActivityMonitor) void {
    if (self.closing) return;
    self.rebuildOrder();
    self.paintHeader();
    self.paintControls();
    self.paintTable();
}

fn paintHeader(self: *ActivityMonitor) void {
    var buf: [256]u8 = undefined;
    const h = self.hostReading() orelse {
        wk.gtk_label_set_text(self.subline, "");
        wk.gtk_label_set_text(self.cpu_label, "CPU \u{2014}");
        wk.gtk_label_set_text(self.mem_label, "Memory \u{2014}");
        wk.gtk_progress_bar_set_fraction(self.cpu_bar, 0);
        wk.gtk_progress_bar_set_fraction(self.mem_bar, 0);
        return;
    };
    var ub: [32]u8 = undefined;
    const up = rows_mod.formatUptime(&ub, h.uptime_s orelse 0);
    const sub = std.fmt.bufPrint(buf[0 .. buf.len - 1], "{d} cores{s}{s}", .{
        h.ncpu, if (up.len > 0) " \u{00B7} " else "", up,
    }) catch "";
    wk.gtk_label_set_text(self.subline, zstr(&buf, sub));

    var cb: [16]u8 = undefined;
    var cpu_buf: [64]u8 = undefined;
    const cpu = std.fmt.bufPrint(cpu_buf[0 .. cpu_buf.len - 1], "CPU {s}", .{rows_mod.formatHostCpu(&cb, h.cpu_pct)}) catch "";
    wk.gtk_label_set_text(self.cpu_label, zstr(&cpu_buf, cpu));
    wk.gtk_progress_bar_set_fraction(self.cpu_bar, std.math.clamp(h.cpu_pct, 0, 100) / 100.0);

    var used_b: [24]u8 = undefined;
    var total_b: [24]u8 = undefined;
    const mem_pct = gauge.memoryPercent(h.mem_used, h.mem_total);
    var mem_buf: [96]u8 = undefined;
    const mem = std.fmt.bufPrint(mem_buf[0 .. mem_buf.len - 1], "Memory {d:.0}% \u{00B7} {s} of {s}", .{
        mem_pct, rows_mod.formatMemory(&used_b, h.mem_used), rows_mod.formatMemory(&total_b, h.mem_total),
    }) catch "";
    wk.gtk_label_set_text(self.mem_label, zstr(&mem_buf, mem));
    wk.gtk_progress_bar_set_fraction(self.mem_bar, mem_pct / 100.0);
}

fn paintControls(self: *ActivityMonitor) void {
    const f = self.filter();
    const shown = self.order.items.len;
    var buf: [128]u8 = undefined;
    const count = rows_mod.formatCount(buf[0 .. buf.len - 1], f, shown, self.rows.len);
    wk.gtk_label_set_text(self.count_label, zstr(&buf, count));
    var tip_buf: [160]u8 = undefined;
    const tip = activity_help.count(tip_buf[0 .. tip_buf.len - 1], f, shown, self.rows.len);
    wk.gtk_widget_set_tooltip_text(self.count_label, zstr(&tip_buf, tip));

    const can = activity_help.canFilterSpawned(f);
    wk.gtk_widget_set_sensitive(self.show_all_check, @intFromBool(can or self.rows.len == 0));
    var sa: [160]u8 = undefined;
    wk.gtk_widget_set_tooltip_text(self.show_all_check, zstr(&sa, activity_help.showAll(f)));

    const truncated = if (self.snap) |s| s.truncated else false;
    if (actions.badgeText(self.refresh_failed, truncated, self.rows.len)) |b| {
        var bb: [64]u8 = undefined;
        wk.gtk_label_set_text(self.badge_label, zstr(&bb, b));
        wk.gtk_widget_set_visible(self.badge_label, 1);
        if (activity_help.badge(self.refresh_failed, truncated, self.rows.len)) |t| {
            var bt: [128]u8 = undefined;
            wk.gtk_widget_set_tooltip_text(self.badge_label, zstr(&bt, t));
        } else wk.gtk_widget_set_tooltip_text(self.badge_label, null);
    } else wk.gtk_widget_set_visible(self.badge_label, 0);

    // The sorted column carries the arrow (SwiftUI's Table header).
    inline for (layout_mod.column_specs, 0..) |spec, c| {
        var hb: [48]u8 = undefined;
        const arrow = if (self.sort.key == sort_keys[c]) (if (self.sort.ascending) " \u{25B4}" else " \u{25BE}") else "";
        const t = std.fmt.bufPrint(hb[0 .. hb.len - 1], "{s}{s}", .{ spec.title, arrow }) catch spec.title;
        wk.gtk_button_set_label(self.headers[c], zstr(&hb, t));
    }
}

fn paintTable(self: *ActivityMonitor) void {
    const rows = self.order.items;
    // Grow the pool of row widgets as needed; never shrink (rows past the
    // count are hidden), so the scroll position survives a poll.
    while (self.cells.items.len < rows.len) {
        const r: c_int = @intCast(self.cells.items.len + 1);
        var cells: [column_count]*wk.GtkWidget = undefined;
        inline for (layout_mod.column_specs, 0..) |spec, c| {
            const l = wk.gtk_label_new(null);
            wk.gtk_label_set_xalign(l, if (spec.right_align) 1 else 0);
            if (spec.max == 0) {
                wk.gtk_label_set_ellipsize(l, pango_ellipsize_end);
                wk.gtk_label_set_max_width_chars(l, 40);
                wk.gtk_widget_set_hexpand(l, 1);
            }
            if (c == 0 or c == 2 or c == 3) wk.gtk_widget_add_css_class(l, "numeric");
            wk.gtk_grid_attach(self.grid, l, c, r, 1, 1);
            cells[c] = l;
        }
        self.cells.append(self.gpa, cells) catch break;
    }
    for (self.cells.items, 0..) |cells, i| {
        const show = i < rows.len;
        for (cells) |l| wk.gtk_widget_set_visible(l, @intFromBool(show));
        if (!show) continue;
        const row = self.rows[rows[i]];
        var b: [512]u8 = undefined;
        setCell(cells[0], &b, std.fmt.bufPrint(b[0 .. b.len - 1], "{d}", .{row.pid}) catch "", null);
        var nb: [512]u8 = undefined;
        setCell(cells[1], &b, if (row.name.len > 0) row.name else rows_mod.empty_cell, activity_help.nameCell(nb[0 .. nb.len - 1], row.name, row.cmd));
        var cb: [16]u8 = undefined;
        setCell(cells[2], &b, rows_mod.formatCpu(&cb, row.cpu_pct), null);
        var mb: [24]u8 = undefined;
        setCell(cells[3], &b, rows_mod.formatMemory(&mb, row.mem_bytes), null);
        setCell(cells[4], &b, if (row.pane_label.len > 0) row.pane_label else rows_mod.empty_cell, activity_help.paneCell(row.pane_label, row.pane_detail));
        var pb: [512]u8 = undefined;
        setCell(cells[5], &b, if (row.cmd.len > 0) row.cmd else rows_mod.empty_cell, activity_help.pathCell(pb[0 .. pb.len - 1], row.cmd));
    }

    if (self.emptyState()) |state| {
        wk.gtk_widget_set_visible(self.scroller, 0);
        wk.gtk_widget_set_visible(self.empty_box, 1);
        var sb: [160]u8 = undefined;
        switch (state) {
            .unreachable_source => {
                wk.gtk_label_set_text(self.empty_title, "Couldn't connect");
                const sub = std.fmt.bufPrint(sb[0 .. sb.len - 1], "The {s} source is unreachable.", .{self.link.machine.displayName()}) catch "The source is unreachable.";
                wk.gtk_label_set_text(self.empty_sub, zstr(&sb, sub));
                wk.gtk_widget_set_visible(self.empty_sub, 1);
            },
            else => {
                wk.gtk_label_set_text(self.empty_title, emptyTitle(state));
                wk.gtk_widget_set_visible(self.empty_sub, 0);
            },
        }
    } else {
        wk.gtk_widget_set_visible(self.scroller, 1);
        wk.gtk_widget_set_visible(self.empty_box, 0);
    }
}

/// The one-line empty states' words (win32 `paintEmptyState`).
pub fn emptyTitle(state: actions.EmptyState) [*:0]const u8 {
    return switch (state) {
        .connecting => "Connecting\u{2026}",
        .loading => "Loading\u{2026}",
        .unreachable_source => "Couldn't connect",
        .no_match => "No processes match",
    };
}

fn setCell(l: *wk.GtkWidget, buf: *[512]u8, text: []const u8, tip: ?[]const u8) void {
    wk.gtk_label_set_text(l, zstr(buf, text));
    if (tip) |t| {
        var tb: [513]u8 = undefined;
        wk.gtk_widget_set_tooltip_text(l, zstr(&tb, t));
    } else wk.gtk_widget_set_tooltip_text(l, null);
}

fn zstr(buf: []u8, s: []const u8) [*:0]const u8 {
    const n = @min(s.len, buf.len - 1);
    if (s.ptr != buf.ptr) std.mem.copyForwards(u8, buf[0..n], s[0..n]);
    buf[n] = 0;
    return @ptrCast(buf[0..n :0]);
}

// ---------------------------------------------------------------------
// Signals
// ---------------------------------------------------------------------

fn onCloseRequest(_: *wk.GtkWidget, self: *ActivityMonitor) callconv(.c) c_int {
    self.destroy();
    return 0; // let GTK destroy the window
}

fn onSearchChanged(entry: *wk.GtkWidget, self: *ActivityMonitor) callconv(.c) void {
    if (self.updating) return;
    self.updating = true;
    defer self.updating = false;
    self.setNeedle(std.mem.span(wk.gtk_editable_get_text(entry)));
}

fn onShowAllToggled(check: *wk.GtkWidget, self: *ActivityMonitor) callconv(.c) void {
    if (self.updating) return;
    self.updating = true;
    defer self.updating = false;
    self.setShowAll(wk.gtk_check_button_get_active(check) != 0);
}

fn onHeaderClicked(button: *wk.GtkWidget, self: *ActivityMonitor) callconv(.c) void {
    for (self.headers, 0..) |h, c| if (h == button) {
        self.sortBy(sort_keys[c]);
        return;
    };
}

test "sort keys line up with the column specs" {
    try std.testing.expectEqualStrings("PID", layout_mod.column_specs[0].title);
    try std.testing.expectEqual(rows_mod.SortKey.cpu, sort_keys[2]);
    try std.testing.expectEqualStrings("Window / Pane", layout_mod.column_specs[4].title);
    try std.testing.expectEqual(rows_mod.SortKey.pane, sort_keys[4]);
}
