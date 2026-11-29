//! `machine-chooser` (T3674): the DEBUG-ONLY seam the Linux acceptance test
//! drives the machine chooser through - the headless harness has no pointer
//! and no seat. Every op goes through the chooser's own code (a button op
//! emits that button's `clicked`), and every reply is the chooser as drawn.
//!
//!   --op=open                     open it over the front window (the menu)
//!   --op=chord --key=<chord>      the window's key classifier, as a real
//!                                 key would reach it (`ctrl+shift+n`,
//!                                 `ctrl+n`, `ctrl+alt+shift+n`)
//!   --op=state                    read it back (the default)
//!   --op=select --value=<id>      select a machine (`local` or a device id)
//!   --op=new-window               click New Window
//!   --op=resume --value=<session> click that session's Resume / Show
//!   --op=end --value=<session>    click that session's End
//!   --op=host-settings            click Host Settings...
//!   --op=sort --value=name|cpu    click a column
//!   --op=account                  click the account row's button (Sign in
//!                                 with Google... or Sign Out, T3575)
//!   --op=account-confirm --value=anyway|stay
//!                                 answer the "Sign Out Anyway" confirmation a
//!                                 sign-out that could not revoke this machine
//!                                 raises (T3676), as its button would
//!   --op=key --value=up|down|left|right|enter|escape
//!                                 the dialog's key routing (T3815), as a
//!                                 bare key press reaches it
//!   --op=filter --value=<text>    type into "Filter machines..." (T3815)
//!   --op=focus --value=filter|list|new-window
//!                                 park the keyboard focus there
//!   --op=close                    close it
const std = @import("std");
const Allocator = std.mem.Allocator;

const apprt = @import("../../apprt.zig");
const server = apprt.ipc.server;
const Request = server.Request;
const wk = @import("webkit.zig");
const MachineChooser = @import("MachineChooser.zig");
const MachinePool = @import("MachinePool.zig");
const rules = @import("machine_chooser_rules.zig");
const IpcHandlers = @import("IpcHandlers.zig");
const Application = @import("class/application.zig").Application;
const Window = @import("class/window.zig").Window;

const c_alloc = std.heap.c_allocator;

pub fn seam(app: *Application, request: Request) Allocator.Error![]u8 {
    var op: []const u8 = "state";
    var value: ?[]const u8 = null;
    var key: ?[]const u8 = null;
    for (request.arguments orelse &.{}) |arg| {
        if (std.mem.startsWith(u8, arg, "--op=")) op = arg["--op=".len..];
        if (std.mem.startsWith(u8, arg, "--value=")) value = arg["--value=".len..];
        if (std.mem.startsWith(u8, arg, "--key=")) key = arg["--key=".len..];
    }
    var did: ?bool = null;
    if (std.mem.eql(u8, op, "open")) {
        const w = IpcHandlers.frontWindowOf(app) orelse
            return server.errorResponse(c_alloc, "machine-chooser: no window to open it over", .{});
        MachineChooser.open(app, w);
        did = true;
    } else if (std.mem.eql(u8, op, "chord")) {
        const w = IpcHandlers.frontWindowOf(app) orelse
            return server.errorResponse(c_alloc, "machine-chooser: no window", .{});
        const k = key orelse return server.errorResponse(c_alloc, "--key is required for --op=chord", .{});
        const n: c_uint = 'N';
        const shift: c_uint = 1 << 0;
        const ctrl: c_uint = 1 << 2;
        const alt: c_uint = 1 << 3;
        const state: c_uint = if (std.mem.eql(u8, k, "ctrl+shift+n"))
            ctrl | shift
        else if (std.mem.eql(u8, k, "ctrl+n"))
            ctrl
        else if (std.mem.eql(u8, k, "ctrl+alt+shift+n"))
            ctrl | alt | shift
        else
            return server.errorResponse(c_alloc, "--key '{s}' is not a chord this seam knows", .{k});
        did = w.chooserChord(if (state & shift != 0) n else 'n', state);
    } else if (std.mem.eql(u8, op, "account-confirm")) {
        // The confirmation outlives a closed chooser, so this needs none.
        const v = value orelse return server.errorResponse(c_alloc, "--value=anyway|stay is required for --op=account-confirm", .{});
        did = if (std.mem.eql(u8, v, "anyway"))
            MachineChooser.answerForced("anyway")
        else if (std.mem.eql(u8, v, "stay"))
            MachineChooser.answerForced("stay")
        else
            return server.errorResponse(c_alloc, "--value '{s}' is not anyway or stay", .{v});
    } else if (!std.mem.eql(u8, op, "state")) {
        const c = MachineChooser.current() orelse
            return server.errorResponse(c_alloc, "machine-chooser: the chooser is not open", .{});
        if (std.mem.eql(u8, op, "select")) {
            const id = value orelse return server.errorResponse(c_alloc, "--value is required for --op=select", .{});
            did = c.selectId(id);
        } else if (std.mem.eql(u8, op, "new-window")) {
            MachineChooser.click(c.newWindowButton());
            did = true;
        } else if (std.mem.eql(u8, op, "host-settings")) {
            const b = c.hostSettingsButton();
            did = wk.gtk_widget_get_visible(b) != 0;
            if (did.?) MachineChooser.click(b);
        } else if (std.mem.eql(u8, op, "resume") or std.mem.eql(u8, op, "end")) {
            const sid = value orelse return server.errorResponse(c_alloc, "--value is required for --op={s}", .{op});
            const row = c.sessionRow(sid) orelse
                return server.errorResponse(c_alloc, "machine-chooser: no session row '{s}'", .{sid});
            MachineChooser.click(if (std.mem.eql(u8, op, "end")) row.end else row.action);
            did = true;
        } else if (std.mem.eql(u8, op, "sort")) {
            // The header button's own `clicked` (T3812): a hidden CPU header
            // (no meter column) is not clickable by a person either.
            const v = value orelse "name";
            const b = c.headerButton(if (std.mem.eql(u8, v, "cpu")) .cpu else .name);
            did = wk.gtk_widget_get_visible(b) != 0;
            if (did.?) MachineChooser.click(b);
        } else if (std.mem.eql(u8, op, "account")) {
            // A hidden or insensitive button is not pressable by a person
            // either: `did` says whether the click could land.
            const b = c.accountButton();
            did = wk.gtk_widget_get_visible(b) != 0 and wk.gtk_widget_get_sensitive(b) != 0;
            if (did.?) MachineChooser.click(b);
        } else if (std.mem.eql(u8, op, "key")) {
            // T3815: the dialog's key routing, as a bare key press reaches it.
            const v = value orelse return server.errorResponse(c_alloc, "--value is required for --op=key", .{});
            const k = std.meta.stringToEnum(rules.Key, v) orelse
                return server.errorResponse(c_alloc, "--value '{s}' is not up|down|left|right|enter|escape", .{v});
            did = c.handleKey(k);
        } else if (std.mem.eql(u8, op, "filter")) {
            c.setFilter(value orelse "");
            did = true;
        } else if (std.mem.eql(u8, op, "focus")) {
            // Park the keyboard focus where a person's Tab or click would.
            const v = value orelse "filter";
            const w = if (std.mem.eql(u8, v, "filter")) c.filterEntry() else if (std.mem.eql(u8, v, "new-window")) c.newWindowButton() else if (std.mem.eql(u8, v, "list")) c.machineListBox() else return server.errorResponse(c_alloc, "--value '{s}' is not filter|list|new-window", .{v});
            did = wk.gtk_widget_grab_focus(w) != 0;
        } else if (std.mem.eql(u8, op, "close")) {
            c.close();
            did = true;
        } else return server.errorResponse(c_alloc, "machine-chooser: unknown --op '{s}'", .{op});
    }
    return writeState(did);
}

fn tip(w: *wk.GtkWidget) ?[]const u8 {
    const t = wk.gtk_widget_get_tooltip_text(w) orelse return null;
    return std.mem.sliceTo(t, 0);
}

fn text(l: *wk.GtkWidget) []const u8 {
    return std.mem.sliceTo(wk.gtk_label_get_text(l), 0);
}

fn writeState(did: ?bool) Allocator.Error![]u8 {
    var out: std.Io.Writer.Allocating = .init(c_alloc);
    errdefer out.deinit();
    var jws: std.json.Stringify = .{ .writer = &out.writer };
    write(&jws, did) catch return error.OutOfMemory;
    return out.toOwnedSlice();
}

fn write(j: *std.json.Stringify, did: ?bool) !void {
    try j.beginObject();
    try j.objectField("success");
    try j.write(true);
    try j.objectField("data");
    try j.beginObject();
    if (did) |d| {
        try j.objectField("did");
        try j.write(d);
    }
    const c_opt = MachineChooser.current();
    try j.objectField("open");
    try j.write(c_opt != null);
    try j.objectField("last");
    try j.write(if (c_opt) |c| c.last() else MachineChooser.lastAction());
    try j.objectField("account_busy");
    try j.write(@tagName(MachineChooser.accountBusy()));
    try j.objectField("account_confirm");
    if (MachineChooser.forcedConfirm()) |d| {
        try j.beginObject();
        try j.objectField("heading");
        try j.write(std.mem.span(wk.adw_alert_dialog_get_heading(d) orelse ""));
        try j.objectField("body");
        try j.write(std.mem.span(wk.adw_alert_dialog_get_body(d) orelse ""));
        try j.endObject();
    } else try j.write(null);
    try j.objectField("account_confirm_answer");
    try j.write(MachineChooser.forcedAnswer());
    // T3811: the warm pooled connections the app holds - with or without a
    // chooser open, so "closing it drops the connection" is readable.
    try j.objectField("pool_warm");
    try j.write(MachinePool.shared.warmCount());
    if (c_opt) |c| {
        try j.objectField("account");
        try j.write(text(c.accountLabel()));
        try j.objectField("account_tooltip");
        try j.write(tip(c.accountLabel()));
        try j.objectField("account_visible");
        try j.write(wk.gtk_widget_get_visible(c.accountLabel()) != 0);
        const ab = c.accountButton();
        try j.objectField("account_button");
        if (wk.gtk_widget_get_visible(ab) != 0)
            try j.write(if (wk.gtk_button_get_label(ab)) |l| std.mem.sliceTo(l, 0) else "")
        else
            try j.write(null);
        try j.objectField("account_button_sensitive");
        try j.write(wk.gtk_widget_get_sensitive(ab) != 0);
        const sl = c.accountStoreLabel();
        try j.objectField("account_store_note");
        try j.write(if (wk.gtk_widget_get_visible(sl) != 0) text(sl) else null);
        const ml = c.accountMsgLabel();
        try j.objectField("account_message");
        try j.write(if (wk.gtk_widget_get_visible(ml) != 0) text(ml) else null);
        try j.objectField("machines");
        try j.beginArray();
        for (c.machineList()) |m| {
            const rt = m.rowText();
            try j.beginObject();
            try j.objectField("id");
            try j.write(m.id);
            try j.objectField("kind");
            try j.write(@tagName(m.kind));
            try j.objectField("title");
            try j.write(rt.title);
            try j.objectField("subtitle");
            try j.write(rt.subtitle);
            try j.objectField("presence");
            try j.write(@tagName(m.presence));
            try j.endObject();
        }
        try j.endArray();
        try j.objectField("selected");
        try j.write(if (c.selectedMachine()) |m| m.id else null);
        // T3815: the filter, what it leaves in the list, and the cursor.
        try j.objectField("filter");
        try j.write(std.mem.sliceTo(wk.gtk_editable_get_text(c.filterEntry()), 0));
        try j.objectField("filter_focused");
        try j.write(c.filterFocused());
        try j.objectField("visible");
        try j.beginArray();
        for (c.visibleMachines()) |mi| try j.write(c.machineList()[mi].id);
        try j.endArray();
        try j.objectField("no_machines");
        try j.write(c.noMachinesShown());
        try j.objectField("new_window");
        try j.write(wk.gtk_widget_get_visible(c.newWindowButton()) != 0);
        try j.objectField("cursor");
        try j.write(c.cursorSession());
        const d = c.detailLabels();
        try j.objectField("detail_title");
        try j.write(text(d[0]));
        try j.objectField("detail_subtitle");
        try j.write(text(d[1]));
        try j.objectField("new_window_tooltip");
        try j.write(tip(c.newWindowButton()));
        try j.objectField("host_settings");
        try j.write(wk.gtk_widget_get_visible(c.hostSettingsButton()) != 0);
        try j.objectField("roster_state");
        try j.write(@tagName(c.rosterState()));
        try j.objectField("roster_inflight");
        try j.write(c.rosterInflight());
        // T3811: whether the roster is pushed, and the chooser's lease.
        try j.objectField("push_live");
        try j.write(c.pushLive());
        try j.objectField("leased");
        try j.write(c.leased());
        // T3812: the sort, its headers and the CPU meter column.
        const order = c.sortOrder();
        try j.objectField("sort");
        try j.write(@tagName(order.key));
        try j.objectField("sort_ascending");
        try j.write(order.ascending);
        try j.objectField("headers");
        try j.beginArray();
        for (rules.header_keys) |k| {
            const b = c.headerButton(k);
            try j.beginObject();
            try j.objectField("key");
            try j.write(@tagName(k));
            try j.objectField("visible");
            try j.write(wk.gtk_widget_get_visible(b) != 0 and wk.gtk_widget_get_visible(wk.gtk_widget_get_parent(b).?) != 0);
            try j.objectField("chevron");
            try j.write(if (rules.headerIcon(order, k)) |icon| @as([]const u8, icon) else null);
            try j.objectField("tooltip");
            try j.write(tip(b));
            try j.endObject();
        }
        try j.endArray();
        try j.objectField("cpu_column");
        try j.write(c.cpuColumn());
        try j.objectField("cpu_frames");
        try j.write(c.cpuFrames());
        try j.objectField("cpu_interval_ms");
        try j.write(c.cpuInterval());
        try j.objectField("placeholder");
        try j.write(if (wk.gtk_widget_get_visible(d[2]) != 0) text(d[2]) else null);
        try j.objectField("sessions");
        try j.beginArray();
        for (c.shownSessions()) |i| {
            const e = c.entry(i);
            const row = c.sessionRow(e.session.id);
            try j.beginObject();
            try j.objectField("id");
            try j.write(e.session.id);
            try j.objectField("label");
            try j.write(c.labelOf(i));
            try j.objectField("pid");
            try j.write(e.session.pid);
            try j.objectField("attached");
            try j.write(e.session.attached);
            try j.objectField("open_locally");
            try j.write(e.open_locally);
            try j.objectField("action");
            try j.write(rules.actionLabel(e.open_locally));
            if (row) |r| {
                try j.objectField("cursor_drawn");
                try j.write(wk.gtk_widget_has_css_class(r.row, "gz-roster-cursor") != 0);
                try j.objectField("action_tooltip");
                try j.write(tip(r.action));
                try j.objectField("end_tooltip");
                try j.write(tip(r.end));
                if (r.value) |_| {
                    try j.objectField("cpu");
                    try j.write(c.meterText(e.session.id));
                    try j.objectField("cpu_fraction");
                    try j.write(wk.gtk_progress_bar_get_fraction(r.bar.?));
                    try j.objectField("cpu_tone");
                    try j.write(if (wk.gtk_widget_has_css_class(r.bar.?, "gz-cpu-danger") != 0)
                        "danger"
                    else if (wk.gtk_widget_has_css_class(r.bar.?, "gz-cpu-warn") != 0)
                        "warn"
                    else
                        "neutral");
                    try j.objectField("cpu_tooltip");
                    try j.write(tip(r.meter.?));
                }
            }
            try j.endObject();
        }
        try j.endArray();
    }
    try j.endObject();
    try j.endObject();
}
