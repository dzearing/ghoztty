//! `activity-monitor [--target=<window|pane>] [--op=state|filter|show-all|
//! sort|close] [--value=<v>]` (T3818): the DEBUG-ONLY seam the Linux
//! acceptance test reads the Remote Activity Monitor through. The panel is
//! opened by the pill (`remote-pill --op=click`); this reads it as drawn.
//!
//! `--target` picks the panel on that window's link; without it, the only
//! open panel. Ops: `filter --value=<text>` types into the search, `show-all
//! --value=on|off` toggles the checkbox, `sort --value=pid|name|cpu|mem|pane|
//! path` clicks that header, `close` closes it. Every reply (`close` aside)
//! is the panel: `open`, `count` (panels open), `title`, `machine`, `empty`
//! (the overlay's state or null), `empty_title`, `cpu_label`, `mem_label`,
//! `subline`, `count_label`, `badge`, `show_all`, `show_all_sensitive`,
//! `sort`, `ascending`, `metrics_live`, `metrics_frames`, `samples`, `failures`, `rebinds`,
//! `attributed`, `total`, and `rows` (the visible ones, in order: pid, ppid,
//! name, cpu, mem, pane).
const std = @import("std");
const Allocator = std.mem.Allocator;

const apprt = @import("../../apprt.zig");
const server = apprt.ipc.server;
const Request = server.Request;
const target_lookup = @import("../ipc/target_lookup.zig");
const wk = @import("webkit.zig");
const ActivityMonitor = @import("ActivityMonitor.zig");
const IpcHandlers = @import("IpcHandlers.zig");
const rows_mod = @import("../win32/activity_rows.zig");
const Application = @import("class/application.zig").Application;

const c_alloc = std.heap.c_allocator;

pub fn seam(app: *Application, request: Request) Allocator.Error![]u8 {
    var op: []const u8 = "state";
    var value: []const u8 = "";
    var target_arg: ?[]const u8 = null;
    for (request.arguments orelse &.{}) |arg| {
        if (std.mem.startsWith(u8, arg, "--op=")) op = arg["--op=".len..];
        if (std.mem.startsWith(u8, arg, "--value=")) value = arg["--value=".len..];
        if (std.mem.startsWith(u8, arg, "--target=")) target_arg = arg["--target=".len..];
    }
    var arena_state = std.heap.ArenaAllocator.init(c_alloc);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var monitor: ?*ActivityMonitor = null;
    if (target_arg) |name| {
        const target = switch (try IpcHandlers.resolve(arena, app, name)) {
            .found => |t| t,
            .ambiguous => |windows| return server.errorResponse(c_alloc, "{s}", .{
                try target_lookup.ambiguityError(arena, name, windows),
            }),
            .not_found => return server.errorResponse(c_alloc, "'{s}' not found in registry", .{name}),
        };
        if (IpcHandlers.remoteLinkOf(target.window_())) |l| monitor = ActivityMonitor.forLink(l);
    } else if (ActivityMonitor.all().len == 1) {
        monitor = ActivityMonitor.all()[0];
    }

    if (monitor) |m| {
        if (std.mem.eql(u8, op, "filter")) {
            m.setNeedle(value);
        } else if (std.mem.eql(u8, op, "show-all")) {
            m.setShowAll(std.mem.eql(u8, value, "on"));
        } else if (std.mem.eql(u8, op, "sort")) {
            const key = std.meta.stringToEnum(rows_mod.SortKey, value) orelse
                return server.errorResponse(c_alloc, "activity-monitor: unknown sort key '{s}'", .{value});
            m.sortBy(key);
        } else if (std.mem.eql(u8, op, "close")) {
            m.close();
            monitor = null;
        } else if (!std.mem.eql(u8, op, "state")) {
            return server.errorResponse(c_alloc, "activity-monitor: unknown --op={s} (state|filter|show-all|sort|close)", .{op});
        }
    } else if (!std.mem.eql(u8, op, "state")) {
        return server.errorResponse(c_alloc, "activity-monitor: no panel is open", .{});
    }

    var out: std.Io.Writer.Allocating = .init(c_alloc);
    errdefer out.deinit();
    var j: std.json.Stringify = .{ .writer = &out.writer };
    write(&j, monitor) catch return error.OutOfMemory;
    return out.toOwnedSlice();
}

fn label(w: *wk.GtkWidget) []const u8 {
    return std.mem.sliceTo(wk.gtk_label_get_text(w), 0);
}

fn write(j: *std.json.Stringify, monitor: ?*ActivityMonitor) !void {
    try j.beginObject();
    try j.objectField("success");
    try j.write(true);
    try j.objectField("data");
    try j.beginObject();
    try j.objectField("open");
    try j.write(monitor != null);
    try j.objectField("count");
    try j.write(ActivityMonitor.all().len);
    if (monitor) |m| {
        var tb: [160]u8 = undefined;
        try j.objectField("title");
        try j.write(m.titleText(&tb));
        try j.objectField("machine");
        try j.write(m.link.machine.displayName());
        try j.objectField("empty");
        try j.write(if (m.emptyState()) |s| @tagName(s) else null);
        try j.objectField("empty_title");
        try j.write(if (wk.gtk_widget_get_visible(m.empty_box) != 0) label(m.empty_title) else null);
        try j.objectField("empty_sub");
        try j.write(if (wk.gtk_widget_get_visible(m.empty_box) != 0 and wk.gtk_widget_get_visible(m.empty_sub) != 0) label(m.empty_sub) else null);
        try j.objectField("subline");
        try j.write(label(m.subline));
        try j.objectField("cpu_label");
        try j.write(label(m.cpu_label));
        try j.objectField("mem_label");
        try j.write(label(m.mem_label));
        try j.objectField("count_label");
        try j.write(label(m.count_label));
        try j.objectField("count_tooltip");
        try j.write(if (wk.gtk_widget_get_tooltip_text(m.count_label)) |t| std.mem.sliceTo(t, 0) else null);
        try j.objectField("badge");
        try j.write(if (wk.gtk_widget_get_visible(m.badge_label) != 0) label(m.badge_label) else null);
        try j.objectField("show_all");
        try j.write(wk.gtk_check_button_get_active(m.show_all_check) != 0);
        try j.objectField("show_all_sensitive");
        try j.write(wk.gtk_widget_get_sensitive(m.show_all_check) != 0);
        try j.objectField("sort");
        try j.write(@tagName(m.currentSort().key));
        try j.objectField("ascending");
        try j.write(m.currentSort().ascending);
        try j.objectField("metrics_live");
        try j.write(m.metricsLive());
        try j.objectField("metrics_frames");
        try j.write(m.metricsFrames());
        try j.objectField("samples");
        try j.write(m.samples_adopted);
        try j.objectField("failures");
        try j.write(m.sample_failures);
        try j.objectField("rebinds");
        try j.write(m.rebinds);
        try j.objectField("attributed");
        try j.write(m.attributed);
        try j.objectField("total");
        try j.write(m.rows.len);
        try j.objectField("rows");
        try j.beginArray();
        for (m.visibleRows()) |i| {
            const r = m.rowAt(i);
            try j.beginObject();
            try j.objectField("pid");
            try j.write(r.pid);
            try j.objectField("ppid");
            try j.write(r.ppid);
            try j.objectField("name");
            try j.write(r.name);
            try j.objectField("cpu");
            try j.write(r.cpu_pct);
            try j.objectField("mem");
            try j.write(r.mem_bytes);
            try j.objectField("pane");
            try j.write(r.pane_label);
            try j.endObject();
        }
        try j.endArray();
    }
    try j.endObject();
    try j.endObject();
}
